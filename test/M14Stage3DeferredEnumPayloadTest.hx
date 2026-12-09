import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	Regression coverage for `TLazy` (`haxe.macro.Type`) and still-unsupported enum function payloads.

	- `TLazy(f:Void->Type)` now compiles and runs cleanly across construction, wildcard matching
	  (`case TLazy(_):`), and payload extraction/invocation (`case TLazy(f): f()`), matching upstream
	  Haxe `--interp` output.
	- Enum constructors whose function payload has rest parameters (`(...Int)->Void`) or
	  non-nullable-slot optional parameters (`(?b:Bool)->Void`), or `haxe.Constraints.Function`,
	  still fail cleanly only at constructor/pattern-binding use sites while declarations and wildcard
	  (`_`) matches build (`haxe_ocaml-fmiag`).

	Each case is compiled through the real Stage3 request pipeline (the OCaml backend and `dune`).
**/
class M14Stage3DeferredEnumPayloadTest {
	static inline final REST_FAILURE = "OCaml enum rest-parameter function payload is not implemented";
	static inline final OPT_BOOL_FAILURE = "OCaml enum function optional parameter has no native null slot";
	static inline final FN_CONSTRAINT_FAILURE = "OCaml enum payload representation is not implemented";

	static final shell = [
		"import haxe.macro.Type;",
		"",
		"class Main {",
		"\tstatic function kind(t:Type):String {",
		"\t\treturn switch t {",
		"\t\t\tcase TLazy(_): \"lazy\";",
		"\t\t\tcase TDynamic(_): \"dynamic\";",
		"\t\t\tcase TInst(c, params): \"inst \" + c.toString() + \" \" + params.length;",
		"\t\t\tcase _: \"other\";",
		"\t\t};",
		"\t}",
		"",
		"\tstatic function resolvedKind(t:Type):String {",
		"\t\treturn switch t {",
		"\t\t\tcase TLazy(f): \"resolved:\" + resolvedKind(f());",
		"\t\t\tcase _: kind(t);",
		"\t\t};",
		"\t}",
		"",
		"\tstatic function main() {",
		"\t\tfinal ref:Ref<ClassType> = {get: () -> throw \"not loaded\", toString: () -> \"Probe\"};",
		"\t\tSys.println(kind(TDynamic(null)));",
		"\t\tSys.println(kind(TInst(ref, [])));",
		"\t\tSys.println(kind(TFun([], TDynamic(null))));",
		"\t\tSys.println(kind(TLazy(() -> TDynamic(null))));",
		"\t\tSys.println(resolvedKind(TLazy(() -> TDynamic(null))));",
		"\t\tSys.println(resolvedKind(TLazy(() -> TLazy(() -> TInst(ref, [])))));",
		"\t\tswitch TLazy(() -> TInst(ref, [])) {",
		"\t\t\tcase TLazy(f): Sys.println(kind(f()));",
		"\t\t\tcase _:",
		"\t\t}",
		"\t}",
		"}"
	].join("\n");

	static final unsupportedShell = [
		"enum UnsupportedFn {",
		"\tNone;",
		"\tRest(f:(...Int)->Void);",
		"\tOptBool(f:(?b:Bool)->Void);",
		"\tRaw(f:haxe.Constraints.Function);",
		"}",
		"",
		"class Main {",
		"\tstatic function unsupportedWildcard(u:UnsupportedFn):String {",
		"\t\treturn switch u {",
		"\t\t\tcase None: \"none\";",
		"\t\t\tcase Rest(_): \"rest\";",
		"\t\t\tcase OptBool(_): \"optbool\";",
		"\t\t\tcase Raw(_): \"raw\";",
		"\t\t};",
		"\t}",
		"",
		"\tstatic function main() {",
		"\t\tfinal kept = unsupportedWildcard(None);",
		"\t\tif (kept != \"none\") throw kept;",
		"\t\tUSE",
		"\t}",
		"}"
	].join("\n");

	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_stage3_deferred_enum_payload_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(root);
		try {
			final built = compileSource(root, "lazy", shell);
			require(built.code == 0, "a program that constructs, matches, and invokes haxe.macro.Type.TLazy must build:\n" + built.output);
			final expected = runUpstream(root + "/lazy/src");
			final actual = run(root + "/lazy/out/out.exe");
			require(actual == expected, "TLazy runtime output mismatch:\nactual:\n" + actual + "\nexpected:\n" + expected);

			final unsupportedWild = compileSource(root, "unsupported_wild", StringTools.replace(unsupportedShell, "USE", ""));
			require(unsupportedWild.code == 0 && run(root + "/unsupported_wild/out/out.exe") == "",
				"declaring and wildcard-matching unsupported function payloads must still build:\n" + unsupportedWild.output);

			final restConstruct = compileSource(root, "rest_construct", StringTools.replace(unsupportedShell, "USE", "Rest(function(...xs:Int) {});"));
			require(restConstruct.code != 0 && restConstruct.output.indexOf(REST_FAILURE) >= 0,
				"constructing rest-param function enum must fail closed:\n" + restConstruct.output);

			final restBind = compileSource(root, "rest_bind",
				StringTools.replace(unsupportedShell, "USE", "switch (null : UnsupportedFn) { case Rest(f): f(1); case _: }"));
			require(restBind.code != 0
				&& restBind.output.indexOf(REST_FAILURE) >= 0, "binding rest-param function enum must fail closed:\n"
				+ restBind.output);

			final optBoolConstruct = compileSource(root, "opt_bool_construct", StringTools.replace(unsupportedShell, "USE", "OptBool((?b:Bool) -> {});"));
			require(optBoolConstruct.code != 0 && optBoolConstruct.output.indexOf(OPT_BOOL_FAILURE) >= 0,
				"constructing ?Bool function enum must fail closed:\n" + optBoolConstruct.output);

			final optBoolBind = compileSource(root, "opt_bool_bind",
				StringTools.replace(unsupportedShell, "USE", "switch (null : UnsupportedFn) { case OptBool(f): f(true); case _: }"));
			require(optBoolBind.code != 0 && optBoolBind.output.indexOf(OPT_BOOL_FAILURE) >= 0,
				"binding ?Bool function enum must fail closed:\n" + optBoolBind.output);

			final rawConstruct = compileSource(root, "raw_construct", StringTools.replace(unsupportedShell, "USE", "Raw(() -> {});"));
			require(rawConstruct.code != 0 && rawConstruct.output.indexOf(FN_CONSTRAINT_FAILURE) >= 0,
				"constructing haxe.Constraints.Function enum must fail closed:\n" + rawConstruct.output);

			final target = compileProgram(root + "/target", "test/fixtures/target_macro_context_import/src");
			require(target.output.indexOf("TLazy") < 0, "an emitting compile that imports haxe.macro.Context must not fail on TLazy:\n" + target.output);
			if (target.code == 0)
				require(run(root + "/target/out/out.exe") == File.getContent("test/fixtures/target_macro_context_import/expected.stdout"),
					"the target_macro_context_import program must print upstream's output");
		} catch (error:haxe.Exception) {
			deleteRecursive(root);
			throw error;
		}
		deleteRecursive(root);
		Sys.println("M14_STAGE3_DEFERRED_ENUM_PAYLOAD:PASS");
	}

	static function haxeBin():String {
		return FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function runUpstream(sourceDir:String):String {
		final process = new sys.io.Process(haxeBin(), ["-cp", sourceDir, "--run", "Main"]);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, "upstream haxe --run Main failed in " + sourceDir + " (" + code + "): " + errors);
		return output;
	}

	static function compileProgram(out:String, source:String):{code:Int, output:String} {
		final context = new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest(["--hxhx-no-run", "--hxhx-out", out + "/out", "-cp", source, "-main", "Main"], context);
		final text = context.output.events().map(event -> event.text).join("");
		context.close(code == 0);
		return {code: code, output: text};
	}

	static function compileSource(root:String, name:String, sourceCode:String):{code:Int, output:String} {
		final source = root + "/" + name + "/src";
		FileSystem.createDirectory(source);
		File.saveContent(source + "/Main.hx", sourceCode);
		final context = new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest([
			"--hxhx-no-run",
			"--hxhx-out",
			root + "/" + name + "/out",
			"-cp",
			source,
			"-main",
			"Main"
		], context);
		final text = context.output.events().map(event -> event.text).join("");
		context.close(code == 0);
		return {code: code, output: text};
	}

	static function run(command:String):String {
		final process = new sys.io.Process(command, []);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, command + " exited " + code + ": " + errors);
		return output;
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(path + "/" + entry);
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}
}
