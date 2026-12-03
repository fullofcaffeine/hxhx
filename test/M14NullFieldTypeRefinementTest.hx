import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.io.File;

/**
	An unannotated field initialized to `null` (`static var CACHE = null;`) starts as `Null<?>`
	and refines to `Null<T>` on its first concrete write or typed read, matching Haxe 4.3.7
	(as in `haxe.zip.InflateImpl.FIXED_HUFFMAN` / `buildFixedHuffman`).

	This test verifies static fields (same-method, earlier/later methods, `Dynamic` and `null`
	writes, `Null<T>` writes, typed read contexts), instance fields (method and constructor),
	and generic class fields against live upstream Haxe 4.3.7 (`TypedOracleUpstream`) plus
	`js-native` runtime output.
**/
class M14NullFieldTypeRefinementTest {
	static inline final FIXTURE = "test/fixtures/null_field_type_refinement/src";
	static inline final DUMP = ".tmp/null_field_type_refinement/upstream.json";

	static final EXPECTED = [
		"probe.NullFields.GenericHolder.new" => "()->Void",
		"probe.NullFields.GenericHolder.set" => "(value:T)->Void",
		"probe.NullFields.GenericHolder.get" => "()->Null<T>",
		"probe.NullFields.NullFields.new" => "()->Void",
		"probe.NullFields.NullFields.buildCached" => "()->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.readBeforeAssign" => "()->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.assignAfterRead" => "()->Void",
		"probe.NullFields.NullFields.assignBeforeRead" => "()->Void",
		"probe.NullFields.NullFields.readAfterAssign" => "()->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.writeDynamicThenConcrete" => "(d:Dynamic)->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.writeNullDynamicThenConcrete" => "(nd:Null<Dynamic>)->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.writeNullThenInt" => "()->Null<Int>",
		"probe.NullFields.NullFields.writeNullable" => "(items:haxe.ds.List<probe.NullFields.Item>)->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.readTypedContext" => "()->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.readQualifiedStaticContext" => "()->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.buildInstance" => "()->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.readCtorField" => "()->Null<probe.NullFields.Item>",
		"probe.NullFields.NullFields.readThisFieldContext" => "()->Null<Int>",
		"probe.NullFields.NullFields.describe" => "(item:Null<probe.NullFields.Item>)->String",
		"probe.NullFields.NullFields.main" => "()->Void"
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
		final path = FIXTURE + "/probe/NullFields.hx";
		final module = new ResolvedModule("probe.NullFields", path,
			ParserStage.parse(HxConditionalCompilation.filterSource(File.getContent(path), defines), path));
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader([FIXTURE, std + "/eval/_std", std], defines, index);
		loader.markResolvedAlready([module]);
		final typed = TyperStage.typeResolvedModule(module, index, loader, true);
		final hxhx = new Map<String, String>();
		for (cls in typed.getTypedClasses()) {
			final className = HxClassDecl.getName(cls.getSourceDeclaration());
			if (className == "Item")
				continue;
			for (fn in cls.getFunctions())
				hxhx.set("probe.NullFields." + className + "." + HxFunctionDecl.getName(fn.getSourceDeclaration()),
					@:privateAccess TypedOracleHxhx.signature(fn));
		}
		expectRecords("hxhx", hxhx);

		final expectedStdout = run(haxeBin, ["-cp", FIXTURE, "-main", "probe.NullFields", "--interp"]);
		final out = ".tmp/null_field_type_refinement/js";
		compile([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			out,
			"-cp",
			FIXTURE,
			"-main",
			"probe.NullFields",
			"--js",
			out + "/out.js"
		]);
		require(run("node", [out + "/out.js"]) == expectedStdout, "js-native output differs from upstream");
		Sys.println("M14_NULL_FIELD_TYPE_REFINEMENT:PASS");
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
