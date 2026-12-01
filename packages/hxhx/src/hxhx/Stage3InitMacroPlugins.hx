package hxhx;

import hxhx.Stage3MacroHostSupport.Stage3CliMacroRunResult;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.macro.InProcGeneratedEntrypoints;
import hxhx.macro.InitMacroCallParser;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.ProjectMacroPluginCache;
import hxhxmacrohost.MacroDeclarationPlugin;

/**
	Builds and runs native project-macro plugins for CLI `--macro` and haxelib initialization calls.

	Why
	- Before `haxe_ocaml-9sj5p.7` (PR 5b), `--macro <expr>` in `inproc` mode matched a hardcoded
	  bring-up table (`InProcGeneratedEntrypoints`) and silently returned `"ran:" + expr` for every
	  other expression. Upstream Gate 1 Lite (`--macro Macro.init()`) therefore ran a no-op stub
	  instead of `vendor/haxe/tests/unit/src/Macro.hx`.
	- Real Haxe projects pass arbitrary `--macro pack.Type.method(constArgs...)` initializers that
	  call `Context.onAfterTyping`, `Context.onGenerate`, `Context.onAfterGenerate`,
	  `Context.warning`, `Context.filterMessages`, `Compiler.define`, and `Compiler.addClassPath`.

	What
	- Parses every active CLI and library `--macro` expression with `InitMacroCallParser`.
	- Keeps built-in CLI forms (`BuiltinMacros.*`, `include(...)`, `nullSafety(...)`, bare
	  constants such as `--macro 0`) fast and in-session with zero plugin build overhead.
	- When one or more project init calls exist in a one-shot `inproc` compile, builds or reuses
	  one cached native init plugin (`ProjectMacroPluginCache.ensure` with `initDeclarations` and
	  `hookRunner = true`), loads it into `session.loadInitMacroPlugin(...)`, and executes every
	  CLI and library macro in exact command-line order.
	- Fails closed on unsupported or missing non-builtin `--macro` expressions rather than printing
	  a placeholder `"ran:" + expr` result.
**/
class Stage3InitMacroPlugins {
	/**
		Execute active CLI and library `--macro` calls, using a native init plugin for real project
		initializers in one-shot `inproc` compilations.
	**/
	public static function runCliMacrosIfNeeded(macroRuntimeMode:String, typeOnly:Bool, hasConfiguredExternalMacroHostExe:Bool, isServerRequest:Bool,
			isMacroCompilation:Bool, parsedMacros:Array<String>, exprMacros:Array<String>, runHaxelibMacros:Bool, libMacros:Array<String>,
			macroHostClassPaths:Array<String>, inputs:Stage3ProjectMacroPluginInputs, ?output:CompilationRequestOutput):Stage3CliMacroRunResult {
		final activeLibMacros = runHaxelibMacros ? libMacros : [];
		if (typeOnly || !(parsedMacros.length > 0 || exprMacros.length > 0 || activeLibMacros.length > 0))
			return {session: null, error: null};

		// External-host, server requests, and plugin self-compilations keep the existing runner.
		if (Stage3ProjectMacroPlugins.unavailableReason(macroRuntimeMode, isServerRequest, isMacroCompilation) != null) {
			return Stage3MacroHostSupport.runCliMacrosIfNeeded(macroRuntimeMode, typeOnly, hasConfiguredExternalMacroHostExe, parsedMacros, exprMacros,
				runHaxelibMacros, libMacros, macroHostClassPaths, output);
		}

		final libCalls = new Array<ClassifiedInitMacro>();
		final cliCalls = new Array<ClassifiedInitMacro>();
		final initDeclarations = new Array<String>();

		for (expr in activeLibMacros) {
			final classified = classify(expr, inputs.macroClassPaths, initDeclarations);
			if (classified.error != null)
				return {session: null, error: classified.error};
			libCalls.push(classified);
		}
		for (expr in parsedMacros) {
			final classified = classify(expr, inputs.macroClassPaths, initDeclarations);
			if (classified.error != null)
				return {session: null, error: classified.error};
			cliCalls.push(classified);
		}

		final session = try {
			MacroRuntimeMode.openSession(macroRuntimeMode);
		} catch (e:String) {
			return {session: null, error: "macro failed: " + e};
		};

		if (initDeclarations.length > 0) {
			final loadError = provideInitPlugin(initDeclarations, session, inputs, output);
			if (loadError != null) {
				session.close();
				return {session: null, error: "project init macro plugin failed: " + loadError};
			}
		}

		final execError = executeClassified(session, libCalls, "lib_macro_run", output);
		if (execError != null) {
			session.close();
			return {session: null, error: execError};
		}
		final cliError = executeClassified(session, cliCalls, "macro_run", output);
		if (cliError != null) {
			session.close();
			return {session: null, error: cliError};
		}

		Stage3DiagnosticsSupport.printHxMacroDefines("macro_define", output);
		return {session: session, error: null};
	}

	static function classify(rawExpr:String, macroClassPaths:Array<String>, initDeclarations:Array<String>):ClassifiedInitMacro {
		return switch (InitMacroCallParser.parse(rawExpr)) {
			case Builtin(expr):
				{
					rawExpr: expr,
					pluginKey: null,
					pluginArgs: null,
					error: null
				};
			case ProjectCall(key, args):
				if (canRunViaPlugin(key, macroClassPaths)) {
					if (initDeclarations.indexOf(key) < 0)
						initDeclarations.push(key);
					{
						rawExpr: rawExpr,
						pluginKey: key,
						pluginArgs: args,
						error: null
					};
				} else if (InProcGeneratedEntrypoints.handles(rawExpr)) {
					// Temporary PR 5b bridge for legacy fixture invocations that omit `-cp` or still
					// import `hxhxmacrohost.api.*` (`ExternalMacros.hx`); deleted in PR 5c.
					{
						rawExpr: rawExpr,
						pluginKey: null,
						pluginArgs: null,
						error: null
					};
				} else {
					{rawExpr: rawExpr,
						pluginKey: null,
						pluginArgs: null,
						error: "macro failed: init macro `"
						+ key
						+ "` owner `"
						+ InitMacroCallParser.ownerTypePath(key)
						+ "` was not found on macro classpaths"};
				}
			case Unsupported(reason):
				if (InProcGeneratedEntrypoints.handles(rawExpr)) {
					{
						rawExpr: rawExpr,
						pluginKey: null,
						pluginArgs: null,
						error: null
					};
				} else {
					{
						rawExpr: rawExpr,
						pluginKey: null,
						pluginArgs: null,
						error: "macro failed: " + reason
					};
				}
		};
	}

	/**
		Whether `key` has a compilable Haxe source file on `macroClassPaths`.

		`hxhxmacros.ExternalMacros` still imports `hxhxmacrohost.api.{Compiler,Context}` until PR 5c
		migrates it to `haxe.macro.{Compiler,Context}` and deletes `InProcGeneratedEntrypoints`.
	**/
	static function canRunViaPlugin(key:String, macroClassPaths:Array<String>):Bool {
		if (key == "hxhxmacros.ExternalMacros.external")
			return false;
		return InitMacroCallParser.ownerExistsOnClassPaths(key, macroClassPaths);
	}

	static function provideInitPlugin(declarations:Array<String>, session:MacroRuntimeSession, inputs:Stage3ProjectMacroPluginInputs,
			output:Null<CompilationRequestOutput>):Null<String> {
		final sorted = declarations.copy();
		sorted.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
		final expected = sorted.concat([MacroDeclarationPlugin.HOOK_DISPATCH_KEY]);
		try {
			final result = ProjectMacroPluginCache.ensure(Stage3ProjectMacroPlugins.buildPluginRequest([], sorted, true, inputs, output));
			switch (result.outcome) {
				case Reused:
					CompilationRequestOutput.writeStdoutLine(output, "project_macro_init_plugin=reused");
				case Built(reason):
					CompilationRequestOutput.writeStdoutLine(output, "project_macro_init_plugin=built");
					CompilationRequestOutput.writeStdoutLine(output, "project_macro_init_plugin_reason=" + StringTools.replace(reason, "\n", " "));
			}
			CompilationRequestOutput.writeStdoutLine(output, "project_macro_init_plugin_receipt=" + result.receiptPath);
			final loaded = session.loadInitMacroPlugin(result.activation.artifactPath, result.activation.pluginId);
			if (loaded.join(",") != expected.join(","))
				return "the project init macro plugin registered `" + loaded.join(",") + "` instead of `" + expected.join(",") + "`";
			return null;
		} catch (error:String) {
			return error;
		} catch (error:haxe.Exception) {
			return error.message;
		}
	}

	static function executeClassified(session:MacroRuntimeSession, calls:Array<ClassifiedInitMacro>, labelPrefix:String,
			output:Null<CompilationRequestOutput>):Null<String> {
		for (i in 0...calls.length) {
			final call = calls[i];
			final value = try {
				call.pluginKey != null ? session.runInitDeclaration(call.pluginKey, call.pluginArgs) : session.run(call.rawExpr);
			} catch (e:TyperError) {
				return formatMacroTyperError(e);
			} catch (e:String) {
				return "macro failed: " + e;
			} catch (e:haxe.Exception) {
				return "macro failed: " + e.message;
			};
			CompilationRequestOutput.writeStdoutLine(output, labelPrefix + "[" + i + "]=" + value);
		}
		return null;
	}

	static function formatMacroTyperError(e:TyperError):String {
		final msg = e.getMessage();
		if (StringTools.startsWith(msg, TyperStage.RAW_DIAGNOSTIC_PREFIX))
			return msg.substr(TyperStage.RAW_DIAGNOSTIC_PREFIX.length);
		return "macro failed: " + e.toString();
	}
}

private typedef ClassifiedInitMacro = {
	final rawExpr:String;
	final pluginKey:Null<String>;
	final pluginArgs:Null<Array<haxe.macro.Expr.ExprDef>>;
	final error:Null<String>;
}
