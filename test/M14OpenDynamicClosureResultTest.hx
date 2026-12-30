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
		"probe.Closures.Closures.mixedDynamicAndOmitted" => "(flag:Bool,d:Dynamic)->Int",
		"probe.Closures.Closures.main" => "()->Void"
	];

	/** A read captured before the first assignment must keep the local's type variable. */
	static function delayedCapture():Void {
		for (reader in ["() -> ticket", "function() return ticket", "() -> @:someMeta ticket"])
			for (valid in [true, false]) {
				final assignment = valid ? "47" : '"abc"';
				final source = 'class Main {
					static function pair<P>(left:P, right:P):P return right;
					static function main() {
						var ticket;
						var inspect = $reader;
						ticket = $assignment;
						var found = pair(38, inspect());
						trace(found);
					}
				}';
				final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
				final typed = try {
					TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
				} catch (error:TyperError) {
					if (valid || error.getMessage().indexOf("No compatible") < 0)
						throw error;
					continue;
				}
				require(valid, "generic call accepted a captured String as Int");
				var observed = false;
				for (fn in typed.getTypedClasses()[0].getFunctions())
					for (local in fn.getEnvironment().getLocals())
						if (local.getName() == "inspect") {
							observed = true;
							require(local.getType().getFunctionReturn().getDisplay() == "Int", "captured return lost its type");
						}
				require(observed, "missing captured reader");
				JsRuntimeFixture.assertRuntime(typed, "Main", "47\n");
			}
	}

	static function main():Void {
		delayedCapture();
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

		// Regression: mixing `Dynamic` with an omitted parameter return must keep the parameter
		// unified with the return type, so assigning `f` to `Int->String` must be rejected.
		verifyMixedOmittedMismatchRejected(haxeBin, defines, std);

		final expectedStdout = run(haxeBin, ["-cp", FIXTURE, "-main", "probe.Closures", "--interp"]);
		final jsOut = ".tmp/open_dynamic_closure_result/js";
		compile([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			jsOut,
			"-cp",
			FIXTURE,
			"-main",
			"probe.Closures",
			"--js",
			jsOut + "/out.js"
		]);
		require(run("node", [jsOut + "/out.js"]) == expectedStdout, "js-native output differs from upstream");

		final ocamlOut = ".tmp/open_dynamic_closure_result/ocaml";
		compile([
			"--hxhx-no-run",
			"--hxhx-out",
			ocamlOut,
			"-cp",
			FIXTURE,
			"-main",
			"probe.Closures"
		]);
		require(run(ocamlOut + "/out.exe", []) == expectedStdout, "ocaml output differs from upstream");

		// Verify C++ managed closure ABI lowers ununified `()->?` closures and calls to Dynamic.
		final cppSrc = ".tmp/open_dynamic_closure_result/cpp-src";
		sys.FileSystem.createDirectory(cppSrc);
		File.saveContent(cppSrc + "/Main.hx", [
			"class Main {",
			"	static function takeDynFn(f:()->Dynamic):Dynamic return f();",
			"	static function wrapTryDynamic(e:()->Dynamic) {",
			"		return function() {",
			"			try {",
			"				return e();",
			"			} catch (exc:Dynamic) {",
			"				throw exc;",
			"			}",
			"		};",
			"	}",
			"	static function wrapArrowDynamic(e:()->Dynamic) return () -> e();",
			"	static function passToDynFn(e:()->Dynamic) {",
			"		var f = function() { return e(); };",
			"		takeDynFn(f);",
			"		return f;",
			"	}",
			"	static function callUnconstrained(e:()->Dynamic) {",
			"		var f = () -> e();",
			"		var value = f();",
			"		return f;",
			"	}",
			"	static function main() {",
			"		final num:()->Dynamic = () -> 7;",
			"		Sys.println(Std.string(takeDynFn(wrapTryDynamic(num))));",
			"		Sys.println(Std.string(wrapArrowDynamic(num)()));",
			"		Sys.println(Std.string(passToDynFn(num)()));",
			"		Sys.println(Std.string(callUnconstrained(num)()));",
			"	}",
			"}"
		].join("\n"));
		final cppOut = ".tmp/open_dynamic_closure_result/cpp";
		compile([
			"--hxhx-backend",
			"cpp-native",
			"--hxhx-no-run",
			"--hxhx-out",
			cppOut,
			"-cp",
			cppSrc,
			"-main",
			"Main",
			"--cpp",
			cppOut + "/out"
		]);
		require(run(cppOut + "/out/Main", []) == "7\n7\n7\n7\n", "cpp-native output differs from expected");
		Sys.println("M14_OPEN_DYNAMIC_CLOSURE_RESULT:PASS");
	}

	static function verifyMixedOmittedMismatchRejected(haxeBin:String, defines:haxe.ds.StringMap<String>, std:String):Void {
		final dir = ".tmp/open_dynamic_closure_result/bad";
		sys.FileSystem.createDirectory(dir);
		final source = [
			"class BadMixedOmitted {",
			"	static function main() {",
			"		var dyn:Dynamic = 1;",
			"		var c = true;",
			"		var f = function(x) {",
			"			if (c) return dyn;",
			"			return x;",
			"		};",
			"		var g:Int->String = f;",
			"	}",
			"}"
		].join("\n");
		final path = dir + "/BadMixedOmitted.hx";
		File.saveContent(path, source);

		final process = new sys.io.Process(haxeBin, ["-cp", dir, "-main", "BadMixedOmitted", "--no-output"]);
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code != 0, "upstream unexpectedly accepted mismatched Int->String assignment on mixed Dynamic/omitted closure:\n" + stderr);

		final module = new ResolvedModule("BadMixedOmitted", path, ParserStage.parse(HxConditionalCompilation.filterSource(source, defines), path));
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader([dir, std + "/eval/_std", std], defines, index);
		loader.markResolvedAlready([module]);
		var rejected = false;
		try {
			TyperStage.typeResolvedModule(module, index, loader, true);
		} catch (_:TyperError) {
			rejected = true;
		}
		require(rejected, "hxhx accepted mismatched Int->String assignment on mixed Dynamic/omitted closure");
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
