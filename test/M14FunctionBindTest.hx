import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.io.File;

/**
	`f.bind(...)` on function values types and runs as in Haxe 4.3.7 (`haxe_ocaml-9sj5p.8`).
	Fixture: `test/fixtures/function_bind`.

	Why
	- Upstream Haxe's `type_bind` turns `f.bind(...)` into locals holding the callee/receiver and
	  each bound argument (evaluated once in source order at bind time), followed by a closure over
	  the remaining open parameters.
	- `TyFunctionBind` lowers immutable static/instance methods and local named functions directly,
	  evaluates explicit instance receivers once before bound arguments (`InstanceReceiver`), and
	  binds `dynamic` methods and arbitrary function values into a callee local (`ValueCallee`).
	  Hygienic monotonic ordinals on `TyFunctionInference` keep sibling, nested, and chained binds
	  collision-free and preserve sealed typed-body replay.

	What
	- `Main`: direct static/instance binds, explicit instance receivers (including optional params,
	  variable reassignment, and receiver-before-argument evaluation order), an unannotated
	  forward-declared instance method (`utest/Async.hx:78` shape), non-trailing optionals,
	  chained/nested/sibling binds, local named functions, function literals, loop capture, and
	  reassigned function-typed variables/fields. Compared against upstream Haxe 4.3.7 `--interp`
	  on both `js-native` and Stage3 OCaml native builds.
	- `DynamicMethod`: `dynamic` method and overridden-without-`dynamic` method reassignment after
	  `.bind(...)`, verified on upstream `--interp`, `hxhx` typer, and `js-native` (Stage3 OCaml
	  `Stage3OcamlMethodValue` rejects dynamic method values separately from `.bind`).
	- `Conversion`: abstract `@:from` bound argument (`issues/Issue5783`) stays on the older path
	  and types cleanly.
	- `SelfRecursive`, `InstanceSelfRecursive`, `MutualRecursive`: static/instance self-binding
	  and mutually recursive unannotated binds before return types settle type safely.
	- `WrongArgument`, `WrongLambdaArgument`, `WrongResult`, `TooManyArguments`, `SuperMethodBind`:
	  rejected with upstream's diagnostics during typing.
**/
class M14FunctionBindTest {
	static inline final ROOT = "test/fixtures/function_bind";

	static function main():Void {
		final expected = run("node_modules/.bin/haxe", ["-cp", ROOT, "-main", "Main", "--interp"]);
		require(expected == File.getContent(ROOT + "/expected.stdout"), "the fixture's expected.stdout no longer matches upstream Haxe:\n" + expected);
		final expectedDynamic = run("node_modules/.bin/haxe", ["-cp", ROOT, "-main", "DynamicMethod", "--interp"]);
		require(expectedDynamic == "7 10\n17 10\n", "upstream DynamicMethod output changed:\n" + expectedDynamic);
		requireUpstreamError("WrongArgument", "WrongArgument.hx:6: characters 22-25 : String should be Int");
		requireUpstreamError("WrongLambdaArgument", "WrongLambdaArgument.hx:3: characters 44-47 : String should be Int");
		requireUpstreamError("WrongResult", "WrongResult.hx:6: characters 3-38 : Int should be String");
		requireUpstreamError("TooManyArguments", "TooManyArguments.hx:6: characters 13-21 : Too many callback arguments");
		requireUpstreamError("SuperMethodBind", "Cannot create closure on super method");
		requireUpstreamTypes("Conversion");
		requireUpstreamTypes("SelfRecursive");
		requireUpstreamTypes("InstanceSelfRecursive");
		requireUpstreamTypes("MutualRecursive");

		typeModule("Main");
		typeModule("DynamicMethod");
		typeModule("Conversion");
		typeModule("SelfRecursive");
		typeModule("InstanceSelfRecursive");
		typeModule("MutualRecursive");
		requireRejected("WrongArgument", "WrongArgument.hx:6:", "String should be Int");
		requireRejected("WrongLambdaArgument", "WrongLambdaArgument.hx:3:", "String should be Int");
		requireRejected("WrongResult", "WrongResult.hx:6:", "Int should be String");
		requireRejected("TooManyArguments", "TooManyArguments.hx:6:", "Too many callback arguments");
		requireRejected("SuperMethodBind", "SuperMethodBind.hx:", "Cannot create closure on super method");

		final out = ".tmp/m14-function-bind";
		compile([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			out + "/js",
			"-cp",
			ROOT,
			"-main",
			"Main",
			"--js",
			out + "/js/out.js"
		]);
		final jsOut = run("node", [out + "/js/out.js"]);
		require(jsOut == expected, "js-native output differs from upstream:\nExpected:\n" + expected + "\nActual:\n" + jsOut);
		compile([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			out + "/js-dynamic",
			"-cp",
			ROOT,
			"-main",
			"DynamicMethod",
			"--js",
			out + "/js-dynamic/out.js"
		]);
		final jsDynOut = run("node", [out + "/js-dynamic/out.js"]);
		require(jsDynOut == expectedDynamic, "js-native DynamicMethod output differs from upstream:\n" + jsDynOut);
		compile(["--hxhx-no-run", "--hxhx-out", out + "/stage3", "-cp", ROOT, "-main", "Main"]);
		final nativeOut = run(out + "/stage3/out.exe", []);
		require(nativeOut == expected, "Stage3 native output differs from upstream:\nExpected:\n" + expected + "\nActual:\n" + nativeOut);
		Sys.println("M14_FUNCTION_BIND:PASS");
	}

	static function typeModule(name:String):Void {
		final std = stdRoot();
		final defines = new haxe.ds.StringMap<String>();
		for (define in ["eval", "interp", "sys", "haxe4"])
			defines.set(define, "1");
		final path = ROOT + "/" + name + ".hx";
		final module = new ResolvedModule(name, path, ParserStage.parse(HxConditionalCompilation.filterSource(File.getContent(path), defines), path));
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader([ROOT, std + "/eval/_std", std], defines, index);
		loader.markResolvedAlready([module]);
		TyperStage.typeResolvedModule(module, index, loader, true);
	}

	static function requireRejected(name:String, position:String, message:String):Void {
		try {
			typeModule(name);
		} catch (error:TyperError) {
			final text = error.toString();
			require(text.indexOf(position) >= 0 && text.indexOf(message) >= 0, name + " was rejected with another error: " + text);
			return;
		}
		throw name + " was accepted; upstream rejects it";
	}

	static function upstreamTypingArguments(name:String):Array<String>
		return ["-cp", ROOT, "-main", name, "-js", "out.js", "--no-output"];

	static function requireUpstreamTypes(name:String):Void {
		final process = new sys.io.Process("node_modules/.bin/haxe", upstreamTypingArguments(name));
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, "upstream no longer types " + name + ":\n" + stderr);
	}

	static function requireUpstreamError(name:String, error:String, typingOnly:Bool = false):Void {
		final process = new sys.io.Process("node_modules/.bin/haxe", typingOnly ? upstreamTypingArguments(name) : ["-cp", ROOT, "-main", name, "--interp"]);
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code != 0 && stderr.indexOf(error) >= 0, "upstream no longer rejects " + name + " with `" + error + "`:\n" + stderr);
	}

	static function compile(arguments:Array<String>):Void {
		final request = CompilationRequestContext.server(1);
		final code = Stage3Compiler.runRequest(arguments, request);
		final output = new StringBuf();
		for (event in request.output.events())
			output.add(event.text);
		request.close(code == 0);
		require(code == 0, "hxhx compile failed (" + arguments.join(" ") + "):\n" + output.toString());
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

	/** CI installs the pinned compiler through Lix; developers may set HAXE_STD_PATH. */
	static function stdRoot():String {
		final configured = Sys.getEnv("HAXE_STD_PATH");
		if (configured != null && configured != "" && sys.FileSystem.isDirectory(configured))
			return haxe.io.Path.removeTrailingSlashes(configured);
		final lixManaged = haxe.io.Path.join([Sys.getEnv("HOME"), "haxe", "versions", "4.3.7", "std"]);
		if (sys.FileSystem.isDirectory(lixManaged))
			return lixManaged;
		throw "Could not locate the Haxe 4.3.7 standard library. Set HAXE_STD_PATH or install that version through Lix.";
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
