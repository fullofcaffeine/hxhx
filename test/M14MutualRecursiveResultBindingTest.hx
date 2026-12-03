import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.io.File;

/**
	A mutually recursive callee that constrains an enclosing active method's open return before
	that method reaches its first `return` binds the result monomorph, matching Haxe 4.3.7
	(as in `haxe.Template.parseBlock` -> `parse` -> `parseBlock`).

	This test verifies every ordering case (caller-driven, direct top-level, 3-way cycle,
	reversed declaration order, return-before-call, and non-recursive baseline) against live
	upstream Haxe 4.3.7 (`TypedOracleUpstream`) and confirms `js-native` runtime output matches.
**/
class M14MutualRecursiveResultBindingTest {
	static inline final FIXTURE = "test/fixtures/mutual_recursive_result_binding/src";
	static inline final DUMP = ".tmp/mutual_recursive_result_binding/upstream.json";

	static final EXPECTED = [
		"probe.Mutual.Mutual.new" => "()->Void",
		"probe.Mutual.Mutual.viaCallerA" => "(stop:Bool)->probe.Mutual.Node",
		"probe.Mutual.Mutual.viaCallerB" => "(stop:Bool)->probe.Mutual.Node",
		"probe.Mutual.Mutual.directA" => "(stop:Bool)->probe.Mutual.Node",
		"probe.Mutual.Mutual.directB" => "(stop:Bool)->probe.Mutual.Node",
		"probe.Mutual.Mutual.triA" => "(stop:Bool)->probe.Mutual.Node",
		"probe.Mutual.Mutual.triB" => "(stop:Bool)->probe.Mutual.Node",
		"probe.Mutual.Mutual.triC" => "(stop:Bool)->probe.Mutual.Node",
		"probe.Mutual.Mutual.revB" => "(stop:Bool)->probe.Mutual.Node",
		"probe.Mutual.Mutual.revA" => "(stop:Bool)->Null<probe.Mutual.Node>",
		"probe.Mutual.Mutual.earlyReturnA" => "(stop:Bool)->Null<probe.Mutual.Node>",
		"probe.Mutual.Mutual.earlyReturnB" => "(stop:Bool)->probe.Mutual.Node",
		"probe.Mutual.Mutual.nonRecursive" => "(l:haxe.ds.List<probe.Mutual.Node>)->Null<probe.Mutual.Node>",
		"probe.Mutual.Mutual.floatAfterReturn" => "(flag:Bool)->Float",
		"probe.Mutual.Mutual.readFloatJoin" => "(flag:Bool)->Float",
		"probe.Mutual.Mutual.floatJoin" => "(flag:Bool)->Float",
		"probe.Mutual.Mutual.boundWithParamAndDyn" => "(step:Int,fallback:probe.Mutual.Node,dyn:Dynamic)->probe.Mutual.Node",
		"probe.Mutual.Mutual.bindParamCycle" => "(step:Int)->probe.Mutual.Node",
		"probe.Mutual.Mutual.multiA" => "(depth:Int)->probe.Mutual.Node",
		"probe.Mutual.Mutual.multiB" => "(depth:Int)->probe.Mutual.Node",
		"probe.Mutual.Mutual.multiC" => "(depth:Int)->probe.Mutual.Node",
		"probe.Mutual.Mutual.describe" => "(n:Null<probe.Mutual.Node>)->String",
		"probe.Mutual.Mutual.main" => "()->Void"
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
		final path = FIXTURE + "/probe/Mutual.hx";
		final module = new ResolvedModule("probe.Mutual", path, ParserStage.parse(HxConditionalCompilation.filterSource(File.getContent(path), defines), path));
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader([FIXTURE, std + "/eval/_std", std], defines, index);
		loader.markResolvedAlready([module]);
		final typed = TyperStage.typeResolvedModule(module, index, loader, true);
		final hxhx = new Map<String, String>();
		for (cls in typed.getTypedClasses()) {
			final className = HxClassDecl.getName(cls.getSourceDeclaration());
			if (className == "Node")
				continue;
			for (fn in cls.getFunctions())
				hxhx.set("probe.Mutual." + className + "." + HxFunctionDecl.getName(fn.getSourceDeclaration()), @:privateAccess TypedOracleHxhx.signature(fn));
		}
		expectRecords("hxhx", hxhx);

		final expectedStdout = run(haxeBin, ["-cp", FIXTURE, "-main", "probe.Mutual", "--interp"]);
		final out = ".tmp/mutual_recursive_result_binding/js";
		compile([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			out,
			"-cp",
			FIXTURE,
			"-main",
			"probe.Mutual",
			"--js",
			out + "/out.js"
		]);
		require(run("node", [out + "/out.js"]) == expectedStdout, "js-native output differs from upstream");
		Sys.println("M14_MUTUAL_RECURSIVE_RESULT_BINDING:PASS");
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
