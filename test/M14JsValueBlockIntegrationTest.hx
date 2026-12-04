import backend.BackendContext;
import backend.js.JsBackend;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

/**
	Checks that comments after Haxe value blocks cannot become JavaScript syntax.

	The same authored fixture runs through upstream Haxe and the Haxe-authored
	parser, typer, and JavaScript backend. Node checks the generated program against
	an independent expected result, including static and local initialization.
**/
class M14JsValueBlockIntegrationTest {
	static function deleteRecursive(path:String):Void {
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	/** Check token boundaries independently of the backend's source rendering. **/
	static function checkParserBoundaries():Void {
		final block = '{ var value:String = "}"; /* } */ value; }';
		final original = TypedBodyFingerprint.exactExpression(HxParser.parseCompleteExprText(block));
		for (suffix in [
			"",
			" \n",
			" /** next field */",
			" // next field",
			" /* first */ // second\n /** third */"
		]) {
			final parsed = HxParser.parseCompleteExprText(block + suffix);
			switch parsed {
				case ESourceGroup([
					EVars([EVariableDeclaration("value", "String", EString("}"), _, false, false)]),
					EIdent("value")
				], position):
					if (position.getIndex() != 0 || TypedBodyFingerprint.exactExpression(parsed) != original)
						throw "trailing comments changed the source group's expressions or positions";
				case _:
					throw "typed source block must retain its local type annotation";
			}
		}
	}

	/** Both initializers must preserve the author's brace group and ordered declarations before lowering. **/
	static function checkTypedBlocks(program:MacroExpandedProgram):Void {
		var staticBlock = false;
		var localBlock = false;
		for (module in program.getTypedModules())
			for (cls in module.getTypedClasses()) {
				for (initializer in cls.getFieldInitializers())
					if (initializer.getField().getName() == "initial")
						staticBlock = initializer.getExpression().getTag() == TypedExpr.TypedExprTag.SourceGroup;
				for (fn in cls.getFunctions())
					for (statement in fn.getBody().getStatements())
						if (statement.getNames().length > 0 && statement.getNames()[0] == "local" && statement.getExpressions().length == 1)
							localBlock = statement.getExpressions()[0].getTag() == TypedExpr.TypedExprTag.SourceGroup;
			}
		if (!staticBlock || !localBlock)
			throw "static and local value blocks must retain source groups: static=" + staticBlock + ", local=" + localBlock;
	}

	static function run(command:String, args:Array<String>):String {
		final process = new sys.io.Process(command, args);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (code != 0)
			throw command + " exited " + code + ": " + stderr;
		return StringTools.trim(stdout);
	}

	/**
		Verify that value-block static initializers order after classes they eagerly read
		while deferred closures back-referencing earlier classes do not create false cycles.
	**/
	static function checkStaticInitDependencyOrdering():Void {
		final source = '@:native("console") extern class Console {
	public static function log(value:String):Void;
}

class SimpleMap {
	var keys:Array<String> = [];
	var vals:Array<String> = [];

	public function new() {}

	public function set(k:String, v:String):Void {
		keys.push(k);
		vals.push(v);
	}

	public function get(k:String):Null<String> {
		var i = 0;
		while (i < keys.length) {
			if (keys[i] == k)
				return vals[i];
			i++;
		}
		return null;
	}
}

class EarlyConsumer {
	public static var fromLate = {
		var m = new SimpleMap();
		m.set("seed", LateProvider.seed);
		m;
	}

	public static var fromBranch = {
		var flag = true;
		if (flag) LateProvider.make("ok") else "skip";
	}
}

class LateProvider {
	public static var lazyArrow:Void->String = () -> EarlyConsumer.fromLate.get("seed");
	public static var lazyFunction:Void->String = function():String {
		return EarlyConsumer.fromBranch;
	};
	public static var seed:String = "LATE_OK";

	public static function make(tag:String):String {
		return seed + ":" + tag;
	}
}

class Main {
	static function main():Void {
		Console.log(EarlyConsumer.fromLate.get("seed"));
		Console.log(EarlyConsumer.fromBranch);
		Console.log(LateProvider.lazyArrow());
		Console.log(LateProvider.lazyFunction());
	}
}
';
		final expected = "LATE_OK\nLATE_OK:ok\nLATE_OK\nLATE_OK:ok";
		final outDir = Path.normalize(".tmp/m14_js_value_block_static_order_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(outDir);
		final srcPath = Path.join([outDir, "Main.hx"]);
		File.saveContent(srcPath, source);
		final upstreamJs = Path.join([outDir, "upstream.js"]);
		final configuredHaxe = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		final haxeBin = configuredHaxe == null || configuredHaxe.length == 0 ? "haxe" : configuredHaxe;
		run(haxeBin, ["-cp", outDir, "-main", "Main", "-js", upstreamJs]);
		final upstreamOutput = run("node", [upstreamJs]);
		if (upstreamOutput != expected)
			throw "upstream static value-block ordering result differs: " + upstreamOutput;

		final parsed = ParserStage.parse(source, srcPath);
		final resolved = new ResolvedModule("Main", srcPath, parsed);
		final index = TyperIndex.build([resolved]);
		final program = MacroStage.expandProgram([TyperStage.typeResolvedModule(resolved, index)], []);
		final nativeJs = Path.join([outDir, "native.js"]);
		new JsBackend().emit(program, new BackendContext(outDir, nativeJs, "Main", false, HxDefineMap.fromRawDefines(["js=1", "js-es=5"])));
		run("node", ["--check", nativeJs]);
		final jsText = File.getContent(nativeJs);
		final lateInit = jsText.indexOf("__hx_cls_LateProvider.seed = \"LATE_OK\";");
		final earlyInit = jsText.indexOf("__hx_cls_EarlyConsumer.fromLate =");
		if (lateInit < 0 || earlyInit < 0 || lateInit > earlyInit)
			throw "LateProvider must initialize before EarlyConsumer's value-block static field";
		final nativeOutput = run("node", [nativeJs]);
		if (nativeOutput != expected)
			throw "native static value-block ordering result differs: " + nativeOutput;
		deleteRecursive(outDir);
	}

	static function main():Void {
		checkParserBoundaries();
		checkStaticInitDependencyOrdering();
		final fixtureDir = "test/fixtures/js_value_blocks";
		final fixturePath = Path.join([fixtureDir, "ValueBlocks.hx"]);
		final expected = "73\n42\n8\n4\n7342";
		final upstream = run("haxe", ["-cp", fixtureDir, "-main", "ValueBlocks", "--interp"]);
		if (upstream != expected)
			throw "upstream value-block result differs: " + upstream;

		final source = File.getContent(fixturePath);
		final parsed = ParserStage.parse(source, fixturePath);
		final resolved = new ResolvedModule("ValueBlocks", fixturePath, parsed);
		final index = TyperIndex.build([resolved]);
		final program = MacroStage.expandProgram([TyperStage.typeResolvedModule(resolved, index)], []);
		checkTypedBlocks(program);
		final outDir = Path.normalize(".tmp/m14_js_value_blocks_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(outDir);
		final artifactPath = Path.join([outDir, "main.js"]);
		new JsBackend().emit(program, new BackendContext(outDir, artifactPath, "ValueBlocks", false, HxDefineMap.fromRawDefines(["js=1", "js-es=5"])));
		run("node", ["--check", artifactPath]);
		final nativeOutput = run("node", [artifactPath]);
		if (nativeOutput != expected)
			throw "native value-block result differs: " + nativeOutput;
		deleteRecursive(outDir);
		Sys.println("JS_VALUE_BLOCK_RUNTIME:PASS");
	}
}
