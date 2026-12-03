package hxhx;

import hxhx.Stage3MacroHostSupport.Stage3CliMacroRunResult;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.macro.InProcGeneratedEntrypoints;
import hxhx.macro.InitMacroCallParser;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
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

		final unavailable = Stage3ProjectMacroPlugins.unavailableReason(macroRuntimeMode, isServerRequest, isMacroCompilation);
		if (unavailable != null) {
			if (macroRuntimeMode == MacroRuntimeMode.INPROC) {
				final rejected = validateUnavailableInprocCalls(activeLibMacros.concat(parsedMacros), unavailable);
				if (rejected != null)
					return {session: null, error: rejected};
			}
			return Stage3MacroHostSupport.runCliMacrosIfNeeded(macroRuntimeMode, typeOnly, hasConfiguredExternalMacroHostExe, parsedMacros, exprMacros,
				runHaxelibMacros, libMacros, macroHostClassPaths, output);
		}

		final orderedCalls = new Array<OrderedInitCall>();
		for (i in 0...activeLibMacros.length)
			orderedCalls.push({labelPrefix: "lib_macro_run", index: i, rawExpr: activeLibMacros[i]});
		for (i in 0...parsedMacros.length)
			orderedCalls.push({labelPrefix: "macro_run", index: i, rawExpr: parsedMacros[i]});

		final session = try {
			MacroRuntimeMode.openSession(macroRuntimeMode, inputs.classPaths);
		} catch (e:String) {
			return {session: null, error: "macro failed: " + e};
		};

		final loadedInitDecls = new haxe.ds.StringMap<Bool>();
		var idx = 0;
		while (idx < orderedCalls.length) {
			final entry = orderedCalls[idx];
			switch (InitMacroCallParser.parse(entry.rawExpr)) {
				case Builtin(expr):
					final runError = runOneInSession(session, expr, null, null, entry.labelPrefix, entry.index, output);
					if (runError != null) {
						session.close();
						return {session: null, error: runError};
					}
				case ProjectCall(key, args):
					final effectiveInputs = refreshInputs(inputs);
					if (!loadedInitDecls.exists(key)) {
						if (!canRunViaPlugin(key, effectiveInputs.macroClassPaths)) {
							if (InProcGeneratedEntrypoints.handles(entry.rawExpr)) {
								final runError = runOneInSession(session, entry.rawExpr, null, null, entry.labelPrefix, entry.index, output);
								if (runError != null) {
									session.close();
									return {session: null, error: runError};
								}
								idx++;
								continue;
							}
							session.close();
							return {session: null,
								error: "macro failed: init macro `"
								+ key
								+ "` owner `"
								+ InitMacroCallParser.ownerTypePath(key)
								+ "` was not found on macro classpaths"};
						}
						final batchDecls = collectReadyBatch(orderedCalls, idx, effectiveInputs.macroClassPaths, loadedInitDecls);
						final loadError = provideInitPlugin(batchDecls, session, effectiveInputs, output);
						if (loadError != null) {
							session.close();
							return {session: null, error: "project init macro plugin failed: " + loadError};
						}
						for (decl in batchDecls)
							loadedInitDecls.set(decl, true);
					}
					final runError = runOneInSession(session, entry.rawExpr, key, args, entry.labelPrefix, entry.index, output);
					if (runError != null) {
						session.close();
						return {session: null, error: runError};
					}
				case Unsupported(reason):
					if (InProcGeneratedEntrypoints.handles(entry.rawExpr)) {
						final runError = runOneInSession(session, entry.rawExpr, null, null, entry.labelPrefix, entry.index, output);
						if (runError != null) {
							session.close();
							return {session: null, error: runError};
						}
					} else {
						session.close();
						return {session: null, error: "macro failed: " + reason};
					}
			}
			idx++;
		}

		Stage3DiagnosticsSupport.printHxMacroDefines("macro_define", output);
		return {session: session, error: null};
	}

	/**
		Reject non-builtin `--macro` calls in `inproc` mode when project-macro plugins cannot load
		(compilation-server requests and macro plugin self-compilations), instead of falling back to
		placeholder `"ran:" + expr` output.
	**/
	static function validateUnavailableInprocCalls(exprs:Array<String>, unavailable:String):Null<String> {
		for (rawExpr in exprs) {
			switch (InitMacroCallParser.parse(rawExpr)) {
				case Builtin(_):
				case ProjectCall(key, _):
					if (!InProcGeneratedEntrypoints.handles(rawExpr))
						return "macro failed: init macro `" + key + "` cannot run: " + unavailable;
				case Unsupported(reason):
					if (!InProcGeneratedEntrypoints.handles(rawExpr))
						return "macro failed: " + reason;
			}
		}
		return null;
	}

	/**
		Merge classpaths and defines added by earlier `--macro` calls (`Compiler.addClassPath`,
		`BuiltinMacros.addCpFromEnv()`, `Compiler.define`) into `inputs` so subsequent chained
		`--macro` calls discover newly added macro owners.
	**/
	static function refreshInputs(base:Stage3ProjectMacroPluginInputs):Stage3ProjectMacroPluginInputs {
		final mergedClassPaths = new Array<String>();
		final seenNormalized = new Map<String, Bool>();
		function addPath(raw:String):Void {
			if (raw == null)
				return;
			final trimmed = StringTools.trim(raw);
			if (trimmed.length == 0)
				return;
			final normalized = haxe.io.Path.normalize(trimmed);
			if (seenNormalized.exists(normalized))
				return;
			seenNormalized.set(normalized, true);
			mergedClassPaths.push(trimmed);
		}
		// Prepend classpaths added dynamically via `Compiler.addClassPath(...)` ahead of implicit
		// `cwd` and standard roots so newly added macro sources take precedence.
		for (rawCp in MacroState.listClassPaths()) {
			if (rawCp == null)
				continue;
			final trimmed = StringTools.trim(rawCp);
			if (trimmed.length == 0)
				continue;
			final resolved = haxe.io.Path.isAbsolute(trimmed)
				|| base.cwd == null
				|| base.cwd.length == 0 ? trimmed : haxe.io.Path.join([base.cwd, trimmed]);
			addPath(resolved);
		}
		for (cp in base.classPaths)
			addPath(cp);
		final lists = Stage3ProjectMacroPlugins.classPathsFor(mergedClassPaths, MacroState.getGeneratedHxDir(), base.standardRoot);
		final mergedDefines = base.defines.copy();
		for (pair in MacroState.listDefinesPairsSorted()) {
			if (pair.length < 2)
				continue;
			final entry = pair[1] == "1" ? pair[0] : pair[0] + "=" + pair[1];
			if (mergedDefines.indexOf(entry) < 0)
				mergedDefines.push(entry);
		}
		return {
			macroClassPaths: lists.macroClassPaths,
			classPaths: lists.keyClassPaths,
			defines: mergedDefines,
			cwd: base.cwd,
			cacheRoot: base.cacheRoot,
			standardRoot: base.standardRoot
		};
	}

	/**
		Look ahead across consecutive `ProjectCall` entries starting at `startIndex` whose owners are
		already present on `macroClassPaths`, batching them into one init plugin build.

		Stops at the first non-`ProjectCall` or first `ProjectCall` whose owner does not yet exist on
		`macroClassPaths` so an earlier init macro can call `Compiler.addClassPath(...)` before the
		following call is classified and built.
	**/
	static function collectReadyBatch(orderedCalls:Array<OrderedInitCall>, startIndex:Int, macroClassPaths:Array<String>,
			loadedInitDecls:haxe.ds.StringMap<Bool>):Array<String> {
		final batch = new Array<String>();
		for (j in startIndex...orderedCalls.length) {
			switch (InitMacroCallParser.parse(orderedCalls[j].rawExpr)) {
				case ProjectCall(key, _):
					if (loadedInitDecls.exists(key))
						continue;
					if (!canRunViaPlugin(key, macroClassPaths))
						break;
					if (batch.indexOf(key) < 0)
						batch.push(key);
				case Builtin(_) | Unsupported(_):
					break;
			}
		}
		return batch;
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

	static function runOneInSession(session:MacroRuntimeSession, rawExpr:String, pluginKey:Null<String>, pluginArgs:Null<Array<haxe.macro.Expr.ExprDef>>,
			labelPrefix:String, index:Int, output:Null<CompilationRequestOutput>):Null<String> {
		final value = try {
			pluginKey != null ? session.runInitDeclaration(pluginKey, pluginArgs) : session.run(rawExpr);
		} catch (e:TyperError) {
			return formatMacroTyperError(e);
		} catch (e:String) {
			return "macro failed: " + e;
		} catch (e:haxe.Exception) {
			return "macro failed: " + e.message;
		};
		CompilationRequestOutput.writeStdoutLine(output, labelPrefix + "[" + index + "]=" + value);
		return null;
	}

	static function formatMacroTyperError(e:TyperError):String {
		final msg = e.getMessage();
		if (StringTools.startsWith(msg, TyperStage.RAW_DIAGNOSTIC_PREFIX))
			return msg.substr(TyperStage.RAW_DIAGNOSTIC_PREFIX.length);
		return "macro failed: " + e.toString();
	}
}

private typedef OrderedInitCall = {
	final labelPrefix:String;
	final index:Int;
	final rawExpr:String;
}
