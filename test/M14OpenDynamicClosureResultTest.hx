import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.io.File;

/**
	An unannotated local function or arrow whose returns are all `Dynamic` keeps an open return
	monomorph (`()->?`) instead of binding it to `Dynamic`, matching Haxe 4.3.7 (as in
	`haxe.Template.parseExpr`).

	A concrete peer return (`Dynamic` + `String` -> `String`) or a concrete destination
	(`Void->Int` or `var v:Int = f()`) binds that monomorph normally, while passing to
	`Void->Dynamic` leaves it open and satisfies call-argument publication cleanly.
**/
class M14OpenDynamicClosureResultTest {
	static inline final FIXTURE = "test/fixtures/open_dynamic_closure_result/src";
	static inline final DUMP = ".tmp/open_dynamic_closure_result/upstream.json";

	static final EXPECTED = [
		"probe.Closures.Closures.takeDynFn" => "(f:()->Dynamic)->Dynamic",
		"probe.Closures.Closures.takeIntFn" => "(f:()->Int)->Int",
		"probe.Closures.Closures.wrapTryDynamic" => "(e:()->Dynamic)->()->?",
		"probe.Closures.Closures.wrapArrowDynamic" => "(e:()->Dynamic)->()->?",
		"probe.Closures.Closures.passToDynFn" => "(e:()->Dynamic)->()->?",
		"probe.Closures.Closures.passToIntFn" => "(e:()->Dynamic)->()->Int",
		"probe.Closures.Closures.callUnconstrained" => "(e:()->Dynamic)->()->?",
		"probe.Closures.Closures.callConstrained" => "(e:()->Dynamic)->()->Int",
		"probe.Closures.Closures.mixedDynamicAndString" => "(flag:Bool,d:Dynamic)->()->String",
		"probe.Closures.Closures.writtenDynamic" => "(d:Dynamic)->()->Dynamic",
		"probe.Closures.Closures.writtenString" => "(d:Dynamic)->()->String",
		"probe.Closures.Closures.passAcrossMethod" => "(e:()->Dynamic)->Dynamic",
		"probe.Closures.Closures.main" => "()->Void"
	];

	static function main():Void {
		sys.FileSystem.createDirectory(haxe.io.Path.directory(DUMP));
		final haxeBin = haxeBinary();
		run(haxeBin, [
			"-cp",
			"scripts/oracle/upstream",
			"-cp",
			FIXTURE,
			"--macro",
			"TypedOracleUpstream.install('" + sys.FileSystem.absolutePath(DUMP) + "')",
			"--macro",
			"include('probe', true)",
			"--interp",
			"--no-output"
		]);
		final dump:{defines:Array<{name:String, value:String}>, records:Array<{key:String, signature:String}>} = haxe.Json.parse(File.getContent(DUMP));
		final upstream = new Map<String, String>();
		for (record in dump.records)
			if (StringTools.startsWith(record.key, "probe."))
				upstream.set(record.key, record.signature);
		expectRecords("upstream", upstream);

		final defines = new haxe.ds.StringMap<String>();
		for (entry in dump.defines)
			defines.set(entry.name, entry.value);
		final std = stdRoot();
		final path = FIXTURE + "/probe/Closures.hx";
		final module = new ResolvedModule("probe.Closures", path,
			ParserStage.parse(HxConditionalCompilation.filterSource(File.getContent(path), defines), path));
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader([FIXTURE, std + "/eval/_std", std], defines, index);
		loader.markResolvedAlready([module]);
		final typed = TyperStage.typeResolvedModule(module, index, loader, true);
		final hxhx = new Map<String, String>();
		for (cls in typed.getTypedClasses())
			for (fn in cls.getFunctions())
				hxhx.set("probe.Closures." + HxClassDecl.getName(cls.getSourceDeclaration()) + "." + HxFunctionDecl.getName(fn.getSourceDeclaration()),
					@:privateAccess
					TypedOracleHxhx.signature(fn));
		expectRecords("hxhx", hxhx);

		final expectedStdout = run(haxeBin, ["-cp", FIXTURE, "-main", "probe.Closures", "--interp"]);
		final out = ".tmp/open_dynamic_closure_result/js";
		compile([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			out,
			"-cp",
			FIXTURE,
			"-main",
			"probe.Closures",
			"--js",
			out + "/out.js"
		]);
		require(run("node", [out + "/out.js"]) == expectedStdout, "js-native output differs from upstream");
		Sys.println("M14_OPEN_DYNAMIC_CLOSURE_RESULT:PASS");
	}

	static function expectRecords(side:String, actual:Map<String, String>):Void {
		for (key => signature in EXPECTED) {
			final found = actual.get(key);
			require(found == signature, side + " " + key + ":\nexpected " + signature + "\nactual   " + found);
		}
		for (key in actual.keys())
			require(EXPECTED.exists(key), side + " recorded an unexpected method " + key);
	}

	static function compile(arguments:Array<String>):Void {
		final request = CompilationRequestContext.server(1);
		final code = Stage3Compiler.runRequest(arguments, request);
		final output = new StringBuf();
		for (event in request.output.events())
			output.add(event.text);
		request.close(code == 0);
		require(code == 0, "hxhx compile failed:\n" + output.toString());
	}

	static function run(command:String, arguments:Array<String>):String {
		final process = new sys.io.Process(command, arguments);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, command + " exited " + code + ": " + stderr);
		return stdout;
	}

	static function haxeBinary():String {
		final configured = Sys.getEnv("HAXE_BIN");
		if (configured != null && configured != "")
			return configured;
		return sys.FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function stdRoot():String {
		final configured = Sys.getEnv("HAXE_STD_PATH");
		if (configured != null && configured != "" && sys.FileSystem.isDirectory(configured))
			return haxe.io.Path.removeTrailingSlashes(configured);
		final lixManaged = haxe.io.Path.join([Sys.getEnv("HOME"), "haxe", "versions", "4.3.7", "std"]);
		if (sys.FileSystem.isDirectory(lixManaged))
			return lixManaged;
		throw "Could not locate the Haxe 4.3.7 standard library.";
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
