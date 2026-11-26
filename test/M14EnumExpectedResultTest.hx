import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.io.File;

/**
	An enum constructor call takes its type arguments from the expected enum type before its
	arguments are typed, as in Haxe 4.3.7 (haxe_ocaml-o7bp5). Fixture:
	`test/fixtures/enum_expected_result`.

	Upstream unifies the constructor's result with the expected enum type first (typer.ml:71-124,
	maybe_type_against_enum), so `Some(new Square(2))` passed for `Option<Shape>` is an
	`Option<Shape>`, and `new Square(2)` is then checked against `Shape`. hxhx took the type
	argument from the argument (`Option<Square>`) and rejected the call (upstream
	issues/Issue6606). An enum constructor call now applies a complete expected type of its own
	enum to the constructor's binders before it types its arguments.

	- `Main`: the constructor call as a static call argument, a local function argument, and a
	  typed local's value. hxhx must type it, and the js-native build must print what upstream
	  prints.
	- `WrongArgument`: `Some(1)` for `Option<Shape>`; the argument must fit `Shape`.
	- `Wrong`: a value already typed `Option<Square>` is not an `Option<Shape>`. hxhx still rejects
	  it in call publication, with an internal error rather than a typed diagnostic, as on main.
**/
class M14EnumExpectedResultTest {
	static inline final ROOT = "test/fixtures/enum_expected_result";

	static function main():Void {
		final expected = run("node_modules/.bin/haxe", ["-cp", ROOT, "-main", "Main", "--interp"]);
		require(expected == File.getContent(ROOT + "/expected.stdout"), "the fixture's expected.stdout no longer matches upstream Haxe:\n" + expected);
		requireUpstreamError("WrongArgument", "WrongArgument.hx:7: characters 17-18 : Int should be Shape");
		requireUpstreamError("Wrong", "Wrong.hx:8: characters 12-16 : error: Square should be Shape");

		typeModule("Main");
		requireRejected("WrongArgument", "WrongArgument.hx:7:", "No compatible method signature for Some");
		requireAnyRejection("Wrong", "haxe.ds.Option<nominal:Main.Square>");

		final out = ".tmp/m14-enum-expected-result";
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
		require(run("node", [out + "/js/out.js"]) == expected, "js-native output differs from upstream");
		Sys.println("M14_ENUM_EXPECTED_RESULT:PASS");
	}

	static function requireAnyRejection(name:String, message:String):Void {
		try {
			typeModule(name);
		} catch (error:Dynamic) {
			final text = Std.string(error);
			require(text.indexOf(message) >= 0, name + " was rejected with another error: " + text);
			return;
		}
		throw name + " was accepted; upstream rejects it";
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

	static function requireUpstreamError(name:String, error:String):Void {
		final process = new sys.io.Process("node_modules/.bin/haxe", ["-cp", ROOT, "-main", name, "--interp"]);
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
