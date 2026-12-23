import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;

/**
	Drive the pre-typing expression macro pass through the real `Stage3Compiler`
	request path, with the default in-process macro session every non-type-only
	compile opens. Fixture: `test/fixtures/expr_macro_pass_driver`.

	- A module first loaded while the pass selects calls must still have its
	  method bodies typed under `--hxhx-no-emit` (the `--no-output` lane), so a
	  body error there fails the request exactly as it does without the pass.
	- A selected macro that cannot run is reported on stdout and fails the compile, except
	  hxhx's own `CompilerBundledSourcesMacro.files()` (matched by its owner file in the hxhx
	  checkout), which stays reported but non-fatal.
	- A standard-library target-syntax macro with rest arguments (`python.Syntax.arrayAccess`,
	  `python.Syntax.tuple`) is not a project macro: it is reported, never recorded for the plugin,
	  and compiles; a project macro with the same shape still fails.
	- In a macro compilation, macro code calling another macro function is reported as
	  "macro-in-macro", the error upstream Haxe 4.3.7 gives.
	- A module-level `main` (fixture `suite/`) selects both a package-qualified macro used as a
	  `for` iterable and a same-package macro statement, as upstream `tests/unit` `TestMain` does.
**/
class M14Stage3ExprMacroPassDriverTest {
	static final root = "test/fixtures/expr_macro_pass_driver";

	static function require(value:Bool, message:String):Void {
		if (!value)
			throw message;
	}

	static function compile(main:String, ?classPathFlag:String, ?classPath:String, ?extra:Array<String>):{code:Int, stdout:String, stderr:String} {
		final request = CompilationRequestContext.server(1);
		final code = Stage3Compiler.runRequest([
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"--hxhx-out",
			".tmp/m14-expr-macro-pass-driver/" + main,
			classPathFlag == null ? "-cp" : classPathFlag,
			classPath == null ? root : classPath,
			"-main",
			main
		].concat(extra == null ? [] : extra), request);
		final stdout = new StringBuf();
		final stderr = new StringBuf();
		for (event in request.output.events())
			(event.isErrorStream ? stderr : stdout).add(event.text);
		request.close(code == 0);
		return {code: code, stdout: stdout.toString(), stderr: stderr.toString()};
	}

	static function main():Void {
		M14MacroPluginReachabilityTest.run();
		final bodyError = compile("BodyError");
		require(bodyError.code != 0, "a body error in a module the macro pass loaded was not typed under no-emit:\n" + bodyError.stdout + bodyError.stderr);
		require((bodyError.stdout + bodyError.stderr).indexOf("project/Util.hx") >= 0,
			"body error was not attributed to the discovered module:\n" + bodyError.stdout + bodyError.stderr);

		// A selected macro that cannot run is a compile error at the call; it is never typed as an ordinary call.
		final unexecuted = compile("Unexecuted");
		require(unexecuted.code != 0, "a selected macro that could not run did not fail the compile:\n" + unexecuted.stdout + unexecuted.stderr);
		require(unexecuted.stdout.indexOf("expr_macro_unexecuted[0]=") >= 0
			&& unexecuted.stdout.indexOf("expression macro macros.Macros.items was not executed: ") >= 0
			&& unexecuted.stdout.indexOf("Unexecuted.hx") >= 0,
			"the unexecuted macro error does not name the call and its reason:\n"
			+ unexecuted.stdout
			+ unexecuted.stderr);
		require(unexecuted.stdout.indexOf("stage3=no_emit_ok") < 0, "the compile continued after an unexecuted macro:\n" + unexecuted.stdout);

		// Standard-library target-syntax macros (`python.Syntax.arrayAccess(x, rest:Array<Expr>)`) are not
		// project macros: the call-site contract types them and the target backend lowers them, as before
		// the selected-macro error existed. The same rest-argument shape in a project macro still fails.
		final targetSyntax = compile("TargetSyntax", null, null, ["-D", "python"]);
		require(targetSyntax.code == 0
			&& targetSyntax.stdout.indexOf("was not executed") < 0
			&& targetSyntax.stdout.indexOf("standard-library macro `python.Syntax.arrayAccess` is not a project macro") >= 0
			&& targetSyntax.stdout.indexOf("standard-library macro `python.Syntax.tuple` is not a project macro") >= 0,
			"a standard-library target-syntax macro call failed the compile:\n"
			+ targetSyntax.stdout
			+ targetSyntax.stderr);
		require(targetSyntax.stdout.indexOf("recorded for the project macro plugin") < 0
			&& targetSyntax.stdout.indexOf("project_macro_plugin=") < 0,
			"a standard-library macro was recorded for the project macro plugin:\n" + targetSyntax.stdout);
		final projectRest = compile("ProjectRest");
		require(projectRest.code != 0 && projectRest.stdout.indexOf("expression macro macros.Macros.access was not executed: ") >= 0,
			"a project macro with rest arguments did not fail the compile:\n" + projectRest.stdout + projectRest.stderr);

		// The upstream unit-suite shape: a module-level `main` calls a package-qualified macro as a `for`
		// iterable and a same-package macro as a statement; their owner loads only when the pass selects
		// them, and their parameters are String constants. Both calls must be selected, never typed as
		// ordinary calls (which reports "value loop requires a resolved iterator protocol"), and both
		// declarations and arguments must be accepted for the plugin. Upstream Haxe 4.3.7 runs both
		// macros: `haxe -cp test/fixtures/expr_macro_pass_driver -main suite.SuiteMain --interp` prints
		// `specs` and `issues:suite.issues`. A compilation-server request (this test) does not load
		// plugins, so here the calls stop at that reason; `npm run test:macro-runtime:project-module`
		// runs them with a native hxhx and compares the program output with upstream.
		final suite = compile("suite.SuiteMain");
		final suiteOutput = suite.stdout + suite.stderr;
		require(suite.code != 0 && suiteOutput.indexOf("resolved iterator protocol") < 0,
			"the upstream-shaped macro calls were typed as ordinary calls:\n" + suiteOutput);
		for (declaration in ["suite.SpecBuilder.names", "suite.SpecBuilder.register"])
			require(suite.stdout.indexOf("expression macro "
				+ declaration
				+ " was not executed: the compilation server does not load project macro plugins yet") >= 0,
				"the String-parameter macro "
				+ declaration
				+ " did not reach the project macro plugin:\n"
				+ suiteOutput);

		// A wrong argument for a constant parameter fails the compile with upstream's message, whether or not
		// a plugin could run the macro (upstream lines carry `line: characters a-b`, which hxhx cannot give yet).
		for (entry in [
			{main: "suite.NonConstant", lines: ["haxe.macro.Expr should be String", "... For function argument 'basePath'"]},
			{main: "suite.WrongConstant", lines: ["Int should be String", "... For function argument 'basePath'"]},
			{main: "suite.MissingArgument", lines: ["Not enough arguments, expected pack:String"]}
		]) {
			final result = compile(entry.main);
			final output = result.stdout + result.stderr;
			require(result.code != 0 && output.indexOf("was not executed") < 0, entry.main + " did not fail at its macro arguments:\n" + output);
			for (line in entry.lines)
				require(output.indexOf(line) >= 0, entry.main + " did not report `" + line + "`:\n" + output);
		}

		// hxhx's own bundled-source macro (its file in this checkout) is the one scoped project-macro exception until it
		// runs through the plugin path. A project class with the same name gets no exception.
		Sys.putEnv("HXHX_REPO_ROOT", Sys.getCwd());
		final bundled = compile("BundledSources", "-cp", root + "/bundled", ["-cp", "packages/hxhx-core/src"]);
		require(bundled.stdout.indexOf("CompilerBundledSourcesMacro.files") >= 0 && bundled.stdout.indexOf("was not executed") < 0,
			"the bundled-source macro of the hxhx checkout was not exempt:\n" + bundled.stdout + bundled.stderr);
		final impostor = compile("BundledSources");
		require(impostor.code != 0 && impostor.stdout.indexOf("expression macro CompilerBundledSourcesMacro.files was not executed") >= 0,
			"a project class named CompilerBundledSourcesMacro got the bundled-source exception:\n" + impostor.stdout + impostor.stderr);

		final mixed = compile("hxhxmacrohost.MacroDeclarationPlugin", "--hxhx-macro-classpath", root + "/chain", [
			"-cp",                              "packages/hxhx-core/macro_plugin_std",
			"-cp",                                           "packages/hxhx-core/src",
			 "-D",                              "ocaml_plugin_register_macro=example",
			 "-D", "ocaml_plugin_macro_declarations=MixedOwner.keep,RouteName.describe"
		]);
		require(mixed.code == 0 && mixed.stdout.indexOf("expr_macros_expanded=3\n") >= 0 && mixed.stdout.indexOf("stage3=no_emit_ok") >= 0,
			"a target method was compiled as a macro helper:\n" + mixed.stdout + mixed.stderr);
		final failurePosition = (macro 37).pos;
		final nested = MacroDeclarationPlugin.invoke(MacroSyntaxWire.encodeArguments([]), 0,
			_ -> throw new hxhxmacrohost.MacroContextAbort("macro-in-macro: macro code cannot call MixedOwner.keep", failurePosition));
		require(MacroSyntaxWire.isFailure(nested)
			&& MacroSyntaxWire.decodeFailure(nested) == "macro-in-macro: macro code cannot call MixedOwner.keep"
			&& MacroSyntaxWire.decodeFailureDetails(nested).position != null,
			"the plugin did not report a nested call at execution:\n"
			+ nested);
		final target = compile("MixedOwner", "-cp", root + "/chain");
		require(target.code != 0 && target.stdout.indexOf("expression macro MixedOwner.keep was not executed") >= 0,
			"target compilation lost the macro call:\n" + target.stdout + target.stderr);

		// In a macro compilation, macro code that calls another macro function is "macro-in-macro",
		// which upstream Haxe 4.3.7 rejects; the call is reported with that reason.
		final chain = compile("MacroChain", "--hxhx-macro-classpath", root + "/chain");
		require(chain.stdout.indexOf("MacroChain.inner: macro-in-macro") >= 0,
			"a macro-to-macro call was not reported as macro-in-macro:\n" + chain.stdout + chain.stderr);

		// Calling `haxe.macro.Compiler.getDefine` inside a macro compilation must ALSO fail as
		// macro-in-macro (never exempted just because Compiler.hx lives under stdlib).
		final chainGetDefine = compile("MacroChainGetDefine", "--hxhx-macro-classpath", root + "/chain");
		require(chainGetDefine.code != 0
			&& chainGetDefine.stdout.indexOf("expression macro haxe.macro.Compiler.getDefine was not executed: macro-in-macro:") >= 0,
			"macro-in-macro Compiler.getDefine was exempted or succeeded:\n"
			+ chainGetDefine.stdout
			+ chainGetDefine.stderr);

		// Compiler-evaluated stdlib expression macro: `haxe.macro.Compiler.getDefine` expands
		// compiler-side without building a plugin, across aliased/qualified/dashed/dotted/init
		// defines, while local shadowing stays ordinary and utest-shaped EReg patterns type cleanly.
		final getDefine = compile("CompilerGetDefine", null, null, [
			"-D",
			"BARE_FLAG",
			"-D",
			"EMPTY_FLAG=",
			"-D",
			"VAL_FLAG=hello",
			"-D",
			"my-flag=dashed",
			"-D",
			"a-b.c-d=dotted",
			"-D",
			"UTEST_PATTERN=^ok",
			"--macro",
			"BuiltinMacros.smoke()"
		]);
		require(getDefine.code == 0
			&& getDefine.stdout.indexOf("was not executed") < 0
			&& getDefine.stdout.indexOf("expr_macro_unexecuted") < 0
			&& getDefine.stdout.indexOf("project_macro_plugin=") < 0
			&& getDefine.stdout.indexOf("recorded for the project macro plugin") < 0
			&& getDefine.stdout.indexOf("expr_macros_expanded=10\n") >= 0,
			"Compiler.getDefine did not expand cleanly without plugins:\n"
			+ getDefine.stdout
			+ getDefine.stderr);

		final directGetDefine = compile("CompilerGetDefineDirectImport", null, null, ["-D", "VAL_FLAG=hello"]);
		require(directGetDefine.code == 0
			&& directGetDefine.stdout.indexOf("expr_macros_expanded=1\n") >= 0
			&& directGetDefine.stdout.indexOf("was not executed") < 0,
			"imported Compiler.getDefine did not expand cleanly:\n"
			+ directGetDefine.stdout
			+ directGetDefine.stderr);

		// Negative diagnostics for `Compiler.getDefine` match upstream Haxe 4.3.7 error messages.
		for (entry in [
			{main: "CompilerGetDefineNonConstant", lines: ["haxe.macro.Expr should be String", "... For function argument 'key'"]},
			{main: "CompilerGetDefineConcat", lines: ["haxe.macro.Expr should be String", "... For function argument 'key'"]},
			{main: "CompilerGetDefineWrongConstant", lines: ["Int should be String", "... For function argument 'key'"]},
			{main: "CompilerGetDefineTooFew", lines: ["Not enough arguments, expected key:String"]},
			{main: "CompilerGetDefineTooMany", lines: ["Too many arguments"]},
			{main: "CompilerGetDefineNull", lines: ["Uncaught exception Null Access"]},
			{main: "CompilerGetDefineParenNull", lines: ["Uncaught exception Null Access"]}
		]) {
			final result = compile(entry.main);
			final output = result.stdout + result.stderr;
			require(result.code != 0 && output.indexOf("was not executed") < 0,
				entry.main + " did not fail directly at Compiler.getDefine arguments:\n" + output);
			for (line in entry.lines)
				require(output.indexOf(line) >= 0, entry.main + " did not report `" + line + "`:\n" + output);
		}

		// User class shadowing `haxe.macro.Compiler` is never hijacked as a stdlib macro.
		final shadowedCompiler = compile("ShadowedCompilerMain", "-cp", root + "/shadow_compiler");
		require(shadowedCompiler.code != 0
			&& shadowedCompiler.stdout.indexOf("expression macro haxe.macro.Compiler.getDefine was not executed: the compilation server does not load project macro plugins yet") >= 0,
			"user-shadowed haxe.macro.Compiler was treated as stdlib:\n"
			+ shadowedCompiler.stdout
			+ shadowedCompiler.stderr);

		// A compile with no project macros still runs the pass (the built-in date macros are always
		// allowlisted) and walks standard-library switch scopes it cannot prove. That coverage count is a
		// trace diagnostic: ordinary output must not change, and HXHX_TRACE_EXPR_MACROS=1 still shows it.
		final ordinary = compile("Ordinary");
		require(ordinary.code == 0, "ordinary compile failed:\n" + ordinary.stdout + ordinary.stderr);
		require(ordinary.stdout.indexOf("expr_macro_scope_gaps=") < 0 && ordinary.stdout.indexOf("expr_macros_unexecuted=") < 0,
			"ordinary compile printed macro selection diagnostics:\n" + ordinary.stdout + ordinary.stderr);
		Sys.putEnv("HXHX_TRACE_EXPR_MACROS", "1");
		final traced = compile("Ordinary");
		Sys.putEnv("HXHX_TRACE_EXPR_MACROS", "");
		require(traced.stdout.indexOf("expr_macro_scope_gaps=") >= 0, "traced compile did not report scope gaps:\n" + traced.stdout + traced.stderr);

		Sys.println("M14_STAGE3_EXPR_MACRO_PASS_DRIVER:PASS");
	}
}
