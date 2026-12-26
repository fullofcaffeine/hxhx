package hxhx.macro;

import hxhx.Stage3BuildMacroPreparationError;
import hxhx.macro.ExprMacroDispatch;
import hxhx.macro.MacroRuntimeSession.BuildMacroCallContext;
import hxhx.macro.ProjectMacroPluginWorkerClient;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginClientStarter;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginSessionClient;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;

/**
	In-process macro runtime session implementation.

	Why
	- `InProcMacroRuntime.openSession` needs a concrete object whose bound
	  methods back the structural `MacroRuntimeSession` callbacks.
	- Keeping this as a module-local private class forced Stage3 full-emit to
	  route it through the lightweight helper-stub path, which is meant for
	  simple module-local providers and not for a stateful macro-session class
	  with callback arrays and side-effect methods.

	What
	- Stores the callback hooks registered during one in-process macro session.
	- Implements the current bring-up macro effect surface by forwarding effects
	  into `MacroState`.
	- Provides exact-string builtin macro behavior used by Stage4 fixtures.
	- Runs declaration-selected project macros through a loaded project-macro plugin
	  (`expandSelected`).

	How
	- The class remains in the same package as `InProcMacroRuntime`, so existing
	  call sites still use `new InProcMacroSession()` without imports.
	- Moving it into its own module lets Stage3 emit it as a normal typed module
	  instead of synthesizing a placeholder module-local stub.
**/
class InProcMacroSession {
	final afterTypingHooks:Array<Void->Void>;
	final onGenerateHooks:Array<Void->Void>;
	final afterGenerateHooks:Array<Void->Void>;
	final exprPluginClients:Array<ProjectMacroPluginSessionClient>;
	final declarationWorkers:haxe.ds.StringMap<ProjectMacroPluginSessionClient>;
	final initPluginClients:Array<ProjectMacroPluginSessionClient>;
	final initDeclarationWorkers:haxe.ds.StringMap<ProjectMacroPluginSessionClient>;
	final buildPluginClients:Array<ProjectMacroPluginSessionClient>;
	final buildPluginById:haxe.ds.StringMap<ProjectMacroPluginSessionClient>;
	final buildDeclarationWorkers:haxe.ds.StringMap<ProjectMacroPluginSessionClient>;
	final hookWorkers:haxe.ds.StringMap<ProjectMacroPluginSessionClient>;
	final pluginStarter:ProjectMacroPluginClientStarter;
	final baseClassPaths:Null<Array<String>>;

	public function new(?pluginStarter:ProjectMacroPluginClientStarter, ?baseClassPaths:Array<String>) {
		afterTypingHooks = [];
		onGenerateHooks = [];
		afterGenerateHooks = [];
		exprPluginClients = [];
		declarationWorkers = new haxe.ds.StringMap();
		initPluginClients = [];
		initDeclarationWorkers = new haxe.ds.StringMap();
		buildPluginClients = [];
		buildPluginById = new haxe.ds.StringMap();
		buildDeclarationWorkers = new haxe.ds.StringMap();
		hookWorkers = new haxe.ds.StringMap();
		this.pluginStarter = pluginStarter != null ? pluginStarter : ProjectMacroPluginWorkerClient.start;
		this.baseClassPaths = baseClassPaths == null ? null : baseClassPaths.copy();
	}

	public function run(expr:String):String {
		final e = StringTools.trim(expr == null ? "" : expr);
		if (e.length == 0)
			throw "macro.run: missing expr";

		if (StringTools.startsWith(e, "include(") && StringTools.endsWith(e, ")")) {
			final inside = StringTools.trim(e.substr("include(".length, e.length - "include(".length - 1));
			final moduleName = parseIncludeStringLiteralArg(inside);
			if (moduleName != null && moduleName.length > 0) {
				MacroState.includeModule(moduleName);
				return "include=ok";
			}
		}

		if (!isBuiltinExpr(e))
			return "ran:" + e;

		final builtin = withoutBuiltinPrefixExpr(e);
		return switch (builtin) {
			case "smoke()":
				MacroState.setDefine("HXHX_SMOKE", "1");
				"smoke:type=" + builtinTypeDescExpr("String") + ";define=" + (MacroState.defined("HXHX_SMOKE") ? "yes" : "no");
			case "genModule()":
				MacroState.emitOcamlModule("HxHxGen", "let generated : string = \"" + builtinTypeDescExpr("String") + "\"");
				MacroState.setDefine("HXHX_GEN", "1");
				"genModule=ok";
			case "addCpFromEnv()":
				final cp = Sys.getEnv("HXHX_ADD_CP");
				if (cp != null && StringTools.trim(cp).length > 0) {
					MacroState.addClassPath(cp);
					"addCp=ok";
				} else {
					"addCp=skip";
				}
			case "genHxModule()":
				MacroState.emitHxModule("Gen", "class Gen {}");
				MacroState.setDefine("HXHX_HXGEN", "1");
				"genHx=ok";
			case "readFlag()":
				"flag=" + MacroState.definedValue("HXHX_FLAG");
			case "dumpDefines()":
				MacroState.setDefine("HXHX_ENUM", "1");
				final defs = MacroState.listDefinesPairsSorted();
				final map:Map<String, String> = [];
				for (kv in defs)
					map.set(kv[0], kv[1]);
				final flagMap = map.exists("HXHX_FLAG") ? map.get("HXHX_FLAG") : null;
				final enumMap = map.exists("HXHX_ENUM") ? map.get("HXHX_ENUM") : null;
				final flagGet = map.exists("HXHX_FLAG") ? map.get("HXHX_FLAG") : null;
				final enumGet = map.exists("HXHX_ENUM") ? map.get("HXHX_ENUM") : null;
				"defines:flag_map="
				+ Std.string(flagMap)
				+ ";flag_get="
				+ Std.string(flagGet)
				+ ";enum_map="
				+ Std.string(enumMap)
				+ ";enum_get="
				+ Std.string(enumGet);
			case "registerHooks()":
				final afterTypingId = afterTypingHooks.length;
				afterTypingHooks.push(() -> MacroState.setDefine("HXHX_AFTER_TYPING", "1"));
				MacroState.registerHook("afterTyping", afterTypingId);

				final onGenerateId = onGenerateHooks.length;
				onGenerateHooks.push(() -> {
					MacroState.emitOcamlModule("HxHxHook", "let hook_generated : int = 1");
					MacroState.setDefine("HXHX_ON_GENERATE", "1");
				});
				MacroState.registerHook("onGenerate", onGenerateId);
				"hooks=ok";
			case "emitBuildFixture()":
				final modulePath = MacroState.definedValue("HXHX_BUILD_MODULE");
				if (modulePath.length == 0) {
					MacroState.setDefine("HXHX_BUILD_ERROR", "missing_module_path");
				} else {
					MacroState.setDefine("HXHX_BUILD_RAN", "1");
					final variant = MacroState.definedValue("HXHX_BUILD_VARIANT");
					final generated = switch (variant) {
						case "int": "public static function generated_answer():Int return 42;";
						case "int-body": "public static function generated_answer():Int return 43;";
						case "string": 'public static function generated_answer():String return "private-generated-value";';
						case _:
							[
								"public static function generated():Void {",
								'  trace("from_hxhx_build_macro");',
								"}"
							].join("\n");
					};
					MacroState.emitBuildFields(modulePath, generated);
				}
				"ok";
			case "fail()":
				throw "intentional macro host failure (for position payload tests)";
			case _:
				"ran:" + e;
		}
	}

	var hookTypes:Null<MacroTypeServices>;

	/** The whole lifecycle shares one handle generation. Nested macros still save and restore it. */
	public function bindHookProgram(modules:Array<TypedModule>, index:TyperIndex, loader:ModuleLoader):Void {
		if (hookTypes == null) {
			MacroTypeHandles.beginHookScope();
			hookTypes = MacroTypeServices.forHooks(modules, index, loader);
		} else {
			hookTypes.setHookModules(modules);
		}
	}

	public function runHook(kind:String, id:Int):Void {
		final normalizedKind = kind == null ? "" : kind;
		final hookKey = normalizedKind + ":" + id;
		if (hookWorkers.exists(hookKey)) {
			final worker = hookWorkers.get(hookKey);
			if (worker == null)
				throw "macro.runHook: plugin worker closed for " + normalizedKind + " hook id: " + id;
			final payload = MacroSyntaxWire.encodeHookCall(normalizedKind, id);
			final hookFile = "<hook:" + normalizedKind + ">";
			// Bound hooks already share an outer scope. Direct dispatch has no program binding.
			final handleScope = hookTypes == null ? MacroTypeHandles.enterCallScope() : null;
			var scopeExited = false;
			function releaseScope():Void {
				if (hookTypes == null && !scopeExited) {
					scopeExited = true;
					MacroTypeHandles.exitCallScope(handleScope);
				}
			}
			try {
				if (hookTypes != null)
					hookTypes.setGenerationPhase(normalizedKind == "onGenerate" || normalizedKind == "afterGenerate");
				final services = MacroContextHostServices.forCall(hookFile, null, null, baseClassPaths, (nestedKind, nestedId) -> {
					hookWorkers.set(nestedKind + ":" + nestedId, worker);
				}, null, hookTypes);
				final response = worker.runDeclaration(MacroDeclarationPlugin.HOOK_DISPATCH_KEY, payload,
					contextRequest -> MacroContextHostServices.handle(services, contextRequest));
				releaseScope();
				if (MacroSyntaxWire.isFailure(response)) {
					final failure = MacroSyntaxWire.decodeFailureDetails(response);
					if (failure.position != null)
						throw reportedAt(failure.message, failure.position, hookFile);
					throw failure.message;
				}
				MacroSyntaxWire.decodeInitResult(response);
				return;
			} catch (error:Stage3BuildMacroPreparationError) {
				releaseScope();
				throw error;
			} catch (error:TyperError) {
				releaseScope();
				throw error;
			} catch (error:String) {
				releaseScope();
				throw error;
			} catch (error:haxe.Exception) {
				releaseScope();
				throw error;
			}
		}
		switch (normalizedKind) {
			case "afterTyping":
				if (id < 0 || id >= afterTypingHooks.length)
					throw "macro.runHook: unknown afterTyping hook id: " + id;
				afterTypingHooks[id]();
			case "onGenerate":
				if (id < 0 || id >= onGenerateHooks.length)
					throw "macro.runHook: unknown onGenerate hook id: " + id;
				onGenerateHooks[id]();
			case "afterGenerate":
				if (id < 0 || id >= afterGenerateHooks.length)
					throw "macro.runHook: unknown afterGenerate hook id: " + id;
				afterGenerateHooks[id]();
			case _:
				throw "macro.runHook: unknown kind: " + kind;
		}
	}

	public function runTypeNotFoundHook(id:Int, typePath:String):Bool {
		if (id != -1 || typePath == "__hxhx_never__")
			return false;
		return false;
	}

	public function expandExpr(expr:String):String {
		final e = StringTools.trim(expr == null ? "" : expr);
		if (e.length == 0)
			throw "macro.expandExpr: empty expr";
		return switch (e) {
			case "unit.HelperMacros.getCompilationDate()", "HelperMacros.getCompilationDate()":
				"\"<compilation-date>\"";
			case _:
				throw "macro.expandExpr: expr not registered: " + e;
		}
	}

	/**
		Answer a declaration-selected macro call by running the project's own macro body.

		The declaration key is `<owner canonical name>.<method>`, for example `Identity.preserve`.
		When no loaded project-macro plugin registered that key, the call stays `Unavailable` and the
		caller reports it as unexecuted. Otherwise:

		0. install this call's macro Context services (`MacroContextHostServices`), which the
		   plugin's `haxe.macro.Context` reaches through the native host while the macro runs,
		1. export each authored argument of an `Expr` parameter to `haxe.macro.Expr` (`MacroSyntaxExport`);
		   send the checked constant of a `String`, `Int`, `Float`, or `Bool` parameter as `EConst`
		   (`ProjectMacroArguments`), which the plugin adapter turns into the value,
		2. encode them (`MacroSyntaxWire`) and call the plugin's generated adapter, which runs the
		   real macro method compiled into the plugin,
		3. decode the returned expression and import it as parser syntax (`MacroSyntaxImport`).

		Any failure in these steps (an argument without a source position, a macro exception, a
		returned shape the importer rejects, a malformed payload) is thrown as a compile error that
		names the call file and the declaration. A failure with a position (`Context.error`) is
		reported at that position, as upstream does. It never falls back to ordinary typing.
	**/
	public function expandSelected(request:ExprMacroDispatchRequest):ExprMacroDispatchResult {
		final declaration = request.getDeclaration();
		final key = declaration.getOwner().getCanonicalName() + "." + declaration.getSignature().getName();
		final activeClient = declarationWorkers.get(key);
		if (activeClient == null)
			return Unavailable("no loaded project macro plugin provides declaration " + key);
		final callSite = request.getFilePath() + ": expression macro " + key + ": ";
		final handleScope = MacroTypeHandles.enterCallScope();
		var scopeExited = false;
		function releaseScope():Void {
			if (!scopeExited) {
				scopeExited = true;
				MacroTypeHandles.exitCallScope(handleScope);
			}
		}
		try {
			final positions = new MacroSyntaxPositions(request.getFilePath());
			final exporter = new MacroSyntaxExport(positions);
			final source = declaration.getSourceDeclaration();
			if (source == null)
				throw "the declaration has no source declaration";
			final bound = ProjectMacroArguments.bind(key, source, request.getArguments(), request.getFilePath());
			// The macro receives a constant's value, never its syntax, so the position is only a valid placeholder.
			final constantPosition:haxe.macro.Expr.Position = {file: request.getFilePath(), min: 0, max: 0};
			final callRange = request.getCallRange();
			final arguments:Array<haxe.macro.Expr> = [
				for (index in 0...bound.length)
					switch bound[index] {
						case Syntax(expression):
							exporter.argument(expression, index, callRange);
						case SyntaxArray(expressions):
							final packed:Array<haxe.macro.Expr> = [
								for (offset in 0...expressions.length)
									exporter.argument(expressions[offset], index + offset, callRange)
							];
							{expr: EArrayDecl(packed), pos: constantPosition};
						case Constant(value):
							{expr: value, pos: constantPosition};
					}
			];
			final payload = MacroSyntaxWire.encodeArguments(arguments);
			// The plugin worker forwards `haxe.macro.Context.*` host requests synchronously back to
			// this call's `MacroContextHostServices`.
			final onHookRegistered:(String, Int) -> Void = function(kind:String, id:Int):Void {
				hookWorkers.set(kind + ":" + id, activeClient);
			};
			var anchor = positions.getAnchor();
			if (anchor == null && callRange != null && !callRange.isUnknown()) {
				positions.exportRange(callRange);
				anchor = positions.getAnchor();
			}
			final services = MacroContextHostServices.forCall(request.getFilePath(), anchor, request.getTyper(), baseClassPaths, onHookRegistered,
				request.getArguments());
			final response = activeClient.runDeclaration(key, payload, contextRequest -> MacroContextHostServices.handle(services, contextRequest));
			releaseScope();
			if (MacroSyntaxWire.isFailure(response)) {
				final failure = MacroSyntaxWire.decodeFailureDetails(response);
				if (failure.position != null)
					throw reportedAt(failure.message, failure.position, request.getFilePath());
				throw "the macro failed: " + failure.message;
			}
			return Expanded(new MacroSyntaxImport(positions).result(MacroSyntaxWire.decodeResult(response)));
		} catch (error:Stage3BuildMacroPreparationError) {
			releaseScope();
			throw error;
		} catch (error:TyperError) {
			releaseScope();
			// A positioned macro error (`reportedAt`) is already the final diagnostic. Haxe wraps any
			// thrown value for a `haxe.Exception` catch, so it must be rethrown before that catch.
			throw error;
		} catch (error:String) {
			releaseScope();
			throw callSite + error;
		} catch (error:haxe.Exception) {
			releaseScope();
			throw callSite + error.message;
		}
	}

	/**
		A macro error at a position (`Context.error`), printed as upstream Haxe 4.3.7 prints it:
		`<file>:<line>: characters <a>-<b> : <message>` (`src/syntax/lexer.ml`, `get_error_pos`).
		The file is the one the position names, read relative to the working directory.
	**/
	public static function reportedAt(message:String, position:haxe.macro.Expr.Position, callFile:String):TyperError {
		final range = new HxSourceRange(position.file, position.min, position.max);
		final text = HxLineTable.forFile(position.file).describe(range) + " : " + message;
		return new TyperError(callFile, HxPos.unknown(), TyperStage.RAW_DIAGNOSTIC_PREFIX + text);
	}

	/**
		Load one validated project-macro plugin for CLI `--macro` initialization into its own
		worker process, independent of the expression-macro worker.

		Keeping init workers separate from `pluginClient` ensures that loading or reloading an
		expression-macro plugin during multi-round expansion never kills an init worker or discards
		hooks (such as `Context.onGenerate`) registered by `--macro Macro.init()`. Earlier init
		workers also stay alive when a chained `--macro` loads a second plugin after
		`Compiler.addClassPath`, and all init workers close together on `session.close()`.
	**/
	public function loadInitNativeModule(modulePath:String, pluginId:String):Array<String> {
		final started = pluginStarter(modulePath, pluginId);
		initPluginClients.push(started);
		for (declaration in started.declarations)
			initDeclarationWorkers.set(declaration, started);
		return started.declarations.copy();
	}

	/**
		Invoke one `--macro` initialization declaration registered by a loaded init plugin.

		Constant arguments travel as `haxe.macro.Expr` payloads (matching `Stage3OcamlMacroPluginEntry`'s
		generated init adapter), and any `haxe.macro.Context.*` / `Compiler.*` calls made during
		execution route synchronously back through `MacroContextHostServices`.
	**/
	public function runInitDeclaration(key:String, arguments:Array<haxe.macro.Expr.ExprDef>):String {
		final activeClient = initDeclarationWorkers.get(key);
		if (activeClient == null)
			throw "no loaded project init macro plugin provides declaration `" + key + "`";
		final callSite = "<--macro>: init macro " + key + ": ";
		final onHookRegistered:(String, Int) -> Void = function(kind:String, id:Int):Void {
			hookWorkers.set(kind + ":" + id, activeClient);
		};
		final handleScope = MacroTypeHandles.enterCallScope();
		var scopeExited = false;
		function releaseScope():Void {
			if (!scopeExited) {
				scopeExited = true;
				MacroTypeHandles.exitCallScope(handleScope);
			}
		}
		try {
			final constantPosition:haxe.macro.Expr.Position = {file: "<--macro>", min: 0, max: 0};
			final wireArguments:Array<haxe.macro.Expr> = arguments == null ? [] : [
				for (arg in arguments)
					{expr: arg, pos: constantPosition}
			];
			final payload = MacroSyntaxWire.encodeArguments(wireArguments);
			final services = MacroContextHostServices.forCall("<--macro>", null, null, baseClassPaths, onHookRegistered);
			final response = activeClient.runDeclaration(key, payload, contextRequest -> MacroContextHostServices.handle(services, contextRequest));
			releaseScope();
			if (MacroSyntaxWire.isFailure(response)) {
				final failure = MacroSyntaxWire.decodeFailureDetails(response);
				if (failure.position != null)
					throw reportedAt(failure.message, failure.position, "<--macro>");
				throw "the macro failed: " + failure.message;
			}
			return MacroSyntaxWire.decodeInitResult(response);
		} catch (error:Stage3BuildMacroPreparationError) {
			releaseScope();
			throw error;
		} catch (error:TyperError) {
			releaseScope();
			throw error;
		} catch (error:String) {
			releaseScope();
			throw callSite + error;
		} catch (error:haxe.Exception) {
			releaseScope();
			throw callSite + error.message;
		}
	}

	/**
		Load one validated project-macro plugin for `@:build` / `@:autoBuild` macros into its own
		additive worker pool, completely separate from `exprPluginClients` and `initPluginClients`.

		Keeping build workers in a dedicated pool ensures that `closePluginClient()` during
		multi-round expression-macro reloads never terminates live build workers or discards hooks
		registered by build macros, while `close()` tears down every pool cleanly.
	**/
	public function loadBuildNativeModule(modulePath:String, pluginId:String):Array<String> {
		final existing = buildPluginById.get(pluginId);
		if (existing != null)
			return existing.declarations.copy();
		final started = pluginStarter(modulePath, pluginId);
		buildPluginClients.push(started);
		buildPluginById.set(pluginId, started);
		for (declaration in started.declarations)
			buildDeclarationWorkers.set(declaration, started);
		return started.declarations.copy();
	}

	/** Whether a loaded build-macro worker currently provides `declarationKey`. */
	public function hasBuildDeclaration(declarationKey:String):Bool
		return declarationKey != null && buildDeclarationWorkers.exists(declarationKey);

	/**
		Invoke one `@:build` / `@:autoBuild` declaration registered by a loaded build-macro plugin.

		Exports authored call-site arguments (binding against `callSiteContext.declaration` when
		supplied so constant vs `Expr` parameters follow upstream rules), wires
		`MacroContextHostServices` with `callSiteContext.typer` (providing `getLocalClass`,
		`getLocalType`, `getBuildFields`, `MetaAccess.add`/`remove`, etc.), and decodes the
		`Null<Array<Field>>` build result (`null` preserves fields unchanged).
	**/
	public function runBuildDeclaration(key:String, arguments:Array<HxExpr>, callSiteContext:BuildMacroCallContext):Null<Array<haxe.macro.Expr.Field>> {
		final activeClient = buildDeclarationWorkers.get(key);
		if (activeClient == null)
			throw "no loaded project build macro plugin provides declaration `" + key + "`";
		final filePath = callSiteContext != null
			&& callSiteContext.filePath != null
			&& callSiteContext.filePath.length > 0 ? callSiteContext.filePath : "<build>";
		final anchor = callSiteContext == null ? null : callSiteContext.anchor;
		final typer = callSiteContext == null ? null : callSiteContext.typer;
		final callSite = filePath + ": build macro " + key + ": ";
		final onHookRegistered:(String, Int) -> Void = function(kind:String, id:Int):Void {
			hookWorkers.set(kind + ":" + id, activeClient);
		};
		final handleScope = MacroTypeHandles.enterCallScope();
		var scopeExited = false;
		function releaseScope():Void {
			if (!scopeExited) {
				scopeExited = true;
				MacroTypeHandles.exitCallScope(handleScope);
			}
		}
		try {
			final rawArgs = arguments == null ? [] : arguments;
			final anchorStart = anchor == null || !MacroSyntaxPositions.isKnown(anchor) ? 0 : anchor.getIndex();
			final fallbackPos:haxe.macro.Expr.Position = {file: filePath, min: anchorStart, max: anchorStart};
			final wireArguments:Array<haxe.macro.Expr> = if (callSiteContext != null && callSiteContext.declaration != null) {
				final positions = new MacroSyntaxPositions(filePath);
				final exporter = new MacroSyntaxExport(positions);
				final bound = ProjectMacroArguments.bindBuild(key, callSiteContext.declaration, rawArgs, filePath);
				[
					for (entry in bound)
						switch entry {
							case Syntax(expression):
								exporter.quotation(expression, fallbackPos);
							case SyntaxArray(expressions):
								final packed:Array<haxe.macro.Expr> = [
									for (expression in expressions)
										exporter.quotation(expression, fallbackPos)
								];
								{expr: EArrayDecl(packed), pos: fallbackPos};
							case Constant(value):
								{expr: value, pos: fallbackPos};
						}
				];
			} else {
				MacroBuildFieldsExport.exportCallArguments(rawArgs, filePath, anchor);
			};
			final payload = MacroSyntaxWire.encodeArguments(wireArguments);
			// Pass `null` for callArguments so `@:build` / `@:autoBuild` calls observe `null` from
			// `Context.getCallArguments()` (matching Haxe 4.3.7), while `@:genericBuild` still
			// surfaces `typer.callArguments` when supplied by the typer.
			final services = MacroContextHostServices.forCall(filePath, anchor, typer, baseClassPaths, onHookRegistered, null);
			final response = activeClient.runDeclaration(key, payload, contextRequest -> MacroContextHostServices.handle(services, contextRequest));
			releaseScope();
			if (MacroSyntaxWire.isFailure(response)) {
				final failure = MacroSyntaxWire.decodeFailureDetails(response);
				if (failure.position != null)
					throw reportedAt(failure.message, failure.position, filePath);
				throw "the macro failed: " + failure.message;
			}
			return MacroSyntaxWire.decodeBuildResult(response);
		} catch (error:Stage3BuildMacroPreparationError) {
			releaseScope();
			throw error;
		} catch (error:TyperError) {
			releaseScope();
			throw error;
		} catch (error:String) {
			releaseScope();
			throw StringTools.startsWith(error, callSite) ? error : callSite + error;
		} catch (error:haxe.Exception) {
			releaseScope();
			throw StringTools.startsWith(error.message, callSite) ? error.message : callSite + error.message;
		}
	}

	/**
		Invoke one `@:genericBuild` declaration registered by a loaded build-macro plugin.

		Unlike `runBuildDeclaration`, this forwards `callSiteContext.typer.callArguments` into
		`MacroContextHostServices.forCall` so constructor invocations (`new MyTuple("foo", 12)`)
		expose their argument expressions via `Context.getCallArguments()`, and decodes the
		`Null<ComplexType>` result (`null` requests a fresh monomorph at the type-use site).
	**/
	public function runGenericBuildDeclaration(key:String, arguments:Array<HxExpr>, callSiteContext:BuildMacroCallContext):Null<haxe.macro.Expr.ComplexType> {
		final activeClient = buildDeclarationWorkers.get(key);
		if (activeClient == null)
			throw "no loaded project genericBuild macro plugin provides declaration `" + key + "`";
		final filePath = callSiteContext != null
			&& callSiteContext.filePath != null
			&& callSiteContext.filePath.length > 0 ? callSiteContext.filePath : "<genericBuild>";
		final anchor = callSiteContext == null ? null : callSiteContext.anchor;
		final typer = callSiteContext == null ? null : callSiteContext.typer;
		final callSite = filePath + ": genericBuild macro " + key + ": ";
		final onHookRegistered:(String, Int) -> Void = function(kind:String, id:Int):Void {
			hookWorkers.set(kind + ":" + id, activeClient);
		};
		final handleScope = MacroTypeHandles.enterCallScope();
		var scopeExited = false;
		function releaseScope():Void {
			if (!scopeExited) {
				scopeExited = true;
				MacroTypeHandles.exitCallScope(handleScope);
			}
		}
		try {
			final rawArgs = arguments == null ? [] : arguments;
			final anchorStart = anchor == null || !MacroSyntaxPositions.isKnown(anchor) ? 0 : anchor.getIndex();
			final fallbackPos:haxe.macro.Expr.Position = {file: filePath, min: anchorStart, max: anchorStart};
			final wireArguments:Array<haxe.macro.Expr> = if (callSiteContext != null && callSiteContext.declaration != null) {
				final positions = new MacroSyntaxPositions(filePath);
				final exporter = new MacroSyntaxExport(positions);
				final bound = ProjectMacroArguments.bindGenericBuild(key, callSiteContext.declaration, rawArgs, filePath);
				[
					for (entry in bound)
						switch entry {
							case Syntax(expression):
								exporter.quotation(expression, fallbackPos);
							case SyntaxArray(expressions):
								final packed:Array<haxe.macro.Expr> = [
									for (expression in expressions)
										exporter.quotation(expression, fallbackPos)
								];
								{expr: EArrayDecl(packed), pos: fallbackPos};
							case Constant(value):
								{expr: value, pos: fallbackPos};
						}
				];
			} else {
				MacroBuildFieldsExport.exportCallArguments(rawArgs, filePath, anchor);
			};
			final payload = MacroSyntaxWire.encodeArguments(wireArguments);
			final callArgs = typer == null ? null : typer.callArguments;
			final services = MacroContextHostServices.forCall(filePath, anchor, typer, baseClassPaths, onHookRegistered, callArgs);
			final response = activeClient.runDeclaration(key, payload, contextRequest -> MacroContextHostServices.handle(services, contextRequest));
			releaseScope();
			if (MacroSyntaxWire.isFailure(response)) {
				final failure = MacroSyntaxWire.decodeFailureDetails(response);
				if (failure.position != null)
					throw reportedAt(failure.message, failure.position, filePath);
				throw "the macro failed: " + failure.message;
			}
			return MacroSyntaxWire.decodeGenericBuildResult(response);
		} catch (error:Stage3BuildMacroPreparationError) {
			releaseScope();
			throw error;
		} catch (error:TyperError) {
			releaseScope();
			throw error;
		} catch (error:String) {
			releaseScope();
			throw StringTools.startsWith(error, callSite) ? error : callSite + error;
		} catch (error:haxe.Exception) {
			releaseScope();
			throw StringTools.startsWith(error.message, callSite) ? error.message : callSite + error.message;
		}
	}

	/**
		Load one validated project-macro plugin into a fresh self-spawned `hxhx` worker process,
		closing any earlier expression-macro workers first (`haxe_ocaml-xc4n6`).

		When a pre-typing multi-round macro pass discovers declarations called by generated modules,
		`Stage3ProjectMacroPlugins` builds one union plugin for all discovered declarations and
		replaces the Round-1 worker here without closing `initPluginClients` or discarding hooks
		registered by CLI `--macro` init calls.
	**/
	public function loadNativeModule(modulePath:String, pluginId:String):Array<String> {
		closePluginClient();
		final started = pluginStarter(modulePath, pluginId);
		exprPluginClients.push(started);
		for (declaration in started.declarations)
			declarationWorkers.set(declaration, started);
		return started.declarations.copy();
	}

	/**
		Load one additional validated project-macro plugin for expression macros discovered lazily
		during typing, keeping all previously loaded expression-macro workers, init workers, and
		registered hooks alive until `close()`.
	**/
	public function loadAdditionalNativeModule(modulePath:String, pluginId:String):Array<String> {
		final started = pluginStarter(modulePath, pluginId);
		exprPluginClients.push(started);
		for (declaration in started.declarations)
			declarationWorkers.set(declaration, started);
		return started.declarations.copy();
	}

	function removeHooksOwnedBy(worker:ProjectMacroPluginSessionClient):Void {
		final toRemove = new Array<String>();
		for (key => owner in hookWorkers)
			if (owner == worker)
				toRemove.push(key);
		for (key in toRemove)
			hookWorkers.remove(key);
	}

	function closePluginClient():Void {
		for (active in exprPluginClients) {
			removeHooksOwnedBy(active);
			active.close();
		}
		exprPluginClients.resize(0);
		declarationWorkers.clear();
	}

	function closeInitPluginClients():Void {
		for (active in initPluginClients) {
			removeHooksOwnedBy(active);
			active.close();
		}
		initPluginClients.resize(0);
		initDeclarationWorkers.clear();
	}

	function closeBuildPluginClients():Void {
		for (active in buildPluginClients) {
			removeHooksOwnedBy(active);
			active.close();
		}
		buildPluginClients.resize(0);
		buildPluginById.clear();
		buildDeclarationWorkers.clear();
	}

	public function close():Void {
		if (hookTypes != null) {
			hookTypes = null;
			MacroTypeHandles.reset();
		}
		closePluginClient();
		closeInitPluginClients();
		closeBuildPluginClients();
		hookWorkers.clear();
	}

	static function parseIncludeStringLiteralArg(s:String):Null<String> {
		if (s == null)
			return null;
		final t = StringTools.trim(s);
		if (t.length < 2)
			return null;
		final q = t.charCodeAt(0);
		if (q != "\"".code && q != "'".code)
			return null;
		if (t.charCodeAt(t.length - 1) != q)
			return null;
		var body = t.substr(1, t.length - 2);
		body = StringTools.replace(body, "\\\\", "\\");
		body = StringTools.replace(body, "\\\"", "\"");
		body = StringTools.replace(body, "\\'", "'");
		return body;
	}

	static function isBuiltinExpr(expr:String):Bool {
		return StringTools.startsWith(expr, "BuiltinMacros.") || StringTools.startsWith(expr, "hxhxmacrohost.BuiltinMacros.");
	}

	static function withoutBuiltinPrefixExpr(expr:String):String {
		if (StringTools.startsWith(expr, "BuiltinMacros."))
			return expr.substr("BuiltinMacros.".length);
		if (StringTools.startsWith(expr, "hxhxmacrohost.BuiltinMacros."))
			return expr.substr("hxhxmacrohost.BuiltinMacros.".length);
		return expr;
	}

	static function builtinTypeDescExpr(name:String):String {
		return switch (name) {
			case "Int", "Float", "Bool", "String", "Void":
				"builtin:" + name;
			case _:
				"unknown:" + name;
		}
	}
}
