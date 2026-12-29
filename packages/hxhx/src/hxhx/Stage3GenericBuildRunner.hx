package hxhx;

import TyTypeDeclaration.TyTypeResolutionContext;
import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.macro.Expr.ComplexType;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.macro.MacroCallTyper;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeMetadataOverlay;

/** Configuration for one request-owned `Stage3GenericBuildRunner`. */
typedef Stage3GenericBuildRunnerConfig = {
	final runtimeMode:String;
	final typeOnly:Bool;
	final isServerRequest:Bool;
	final isMacroCompilation:Bool;
	final macroContext:MacroCompilationContext;
	final requestContext:CompilationRequestContext;
	final pluginInputs:Stage3ProjectMacroPluginInputs;
	final ensureSession:() -> MacroRuntimeSession;

	/**
		Optional test override for compiling/loading missing `@:genericBuild` declarations into
		`session`. Production callers omit this to use `Stage3BuildMacroPlugins.ensureAndLoadGenericBuild`.
	**/
	final ?ensureGenericBuildDeclarations:(declarations:Array<String>, session:MacroRuntimeSession) -> Null<String>;
}

private typedef CachedGenericBuildResult = {
	final complexType:Null<ComplexType>;
	final definedModules:Array<ResolvedModule>;
}

/**
	Snapshot of `Stage3GenericBuildRunner` state captured before a potentially discarded
	multi-round expression-macro pass (`Stage3ProjectMacroPlugins`), so Round-2 reruns cannot
	observe stale Round-1 cache entries, defined modules, or metadata overlays.
**/
typedef Stage3GenericBuildRunnerSnapshot = {
	final resultCacheKeys:Array<String>;
	final allDefinedModules:Array<ResolvedModule>;
	final metadataOverlay:MacroTypeMetadataOverlay;
}

/**
	Request-owned coordinator that executes `@:genericBuild(...)` macros through native
	project-macro plugins whenever typing encounters a `@:genericBuild` nominal in a type hint,
	typedef RHS, `new GenericType(...)` constructor call, or class-value expression read.

	Why
	- Upstream Haxe 4.3.7 runs `@:genericBuild` lazily at each use site so the macro observes the
	  applied type arguments (`Context.getLocalType()`), target class fields
	  (`Context.getBuildFields()`), and—for `new GenericType(...)`—the constructor call arguments
	  (`Context.getCallArguments()`) and active local variable types (`Context.typeof(...)`).
	- Keeping this runner in `packages/hxhx` and attaching it through `TyperIndex.setGenericBuildExpander`
	  preserves the clean boundary between `hxhx-core` (parsing/typing) and native macro plugins.

	Caching & request isolation
	- Type-hint and class-value expansions (`callArguments == null`) are cached per
	  `(targetCanonicalName, typeArgSemanticKeys)` on this request instance, storing both the
	  returned `Null<ComplexType>` and any modules the macro defined. Re-resolving the cached
	  `ComplexType` in each use site's `TyperContext` preserves private-type visibility and fresh
	  monomorphs (`null` -> `TyType.unknown()`) while avoiding redundant macro invocations.
	- Constructor expansions (`callArguments != null`) are NEVER cached because their result can
	  depend on constructor argument expressions and local variable types.
	- Every module defined via `Context.defineType`/`defineModule` during `@:genericBuild` is
	  registered immediately into the active `ModuleLoader` before resolving the returned
	  `ComplexType`, and also retained on this runner so multi-round expression-macro reruns that
	  rebuild `TyperIndex` still see modules already defined by a stateful build worker.
**/
class Stage3GenericBuildRunner {
	final config:Stage3GenericBuildRunnerConfig;
	final output:CompilationRequestOutput;
	final loadedDecls:StringMap<Bool>;
	final resolvedMacroFnDecls:StringMap<Null<HxFunctionDecl>>;
	final resultCache:StringMap<CachedGenericBuildResult>;
	final allDefinedModules:Array<ResolvedModule>;
	final allDefinedByPath:StringMap<ResolvedModule>;
	var enqueuedByLoader:ObjectMap<ModuleLoader, StringMap<Bool>>;
	final metadataOverlay:MacroTypeMetadataOverlay;

	public function new(config:Stage3GenericBuildRunnerConfig) {
		this.config = config;
		this.output = config.requestContext.output;
		this.loadedDecls = new StringMap<Bool>();
		this.resolvedMacroFnDecls = new StringMap<Null<HxFunctionDecl>>();
		this.resultCache = new StringMap<CachedGenericBuildResult>();
		this.allDefinedModules = new Array<ResolvedModule>();
		this.allDefinedByPath = new StringMap<ResolvedModule>();
		this.enqueuedByLoader = new ObjectMap<ModuleLoader, StringMap<Bool>>();
		this.metadataOverlay = new MacroTypeMetadataOverlay();
	}

	/** Install this runner as `index`'s `@:genericBuild` expander bound to `loader`. */
	public function bindToIndex(index:TyperIndex, loader:ModuleLoader):Void {
		if (index == null)
			return;
		index.setGenericBuildExpander(request -> expand(request, index, loader));
	}

	/** Snapshot cached expansions, defined modules, and metadata overlay before a potentially discarded macro round. */
	public function snapshotState():Stage3GenericBuildRunnerSnapshot {
		final keys = new Array<String>();
		for (key in resultCache.keys())
			keys.push(key);
		return {
			resultCacheKeys: keys,
			allDefinedModules: allDefinedModules.copy(),
			metadataOverlay: metadataOverlay.clone()
		};
	}

	/** Restore runner state to `snapshot`, discarding cache entries and defined modules from an aborted macro round. */
	public function restoreState(snapshot:Null<Stage3GenericBuildRunnerSnapshot>):Void {
		final retained = new StringMap<Bool>();
		if (snapshot != null && snapshot.resultCacheKeys != null)
			for (key in snapshot.resultCacheKeys)
				retained.set(key, true);
		final stale = new Array<String>();
		for (key in resultCache.keys())
			if (!retained.exists(key))
				stale.push(key);
		for (key in stale)
			resultCache.remove(key);

		allDefinedModules.resize(0);
		allDefinedByPath.clear();
		if (snapshot != null && snapshot.allDefinedModules != null)
			for (module in snapshot.allDefinedModules) {
				if (module == null)
					continue;
				final path = ResolvedModule.getModulePath(module);
				if (!allDefinedByPath.exists(path)) {
					allDefinedByPath.set(path, module);
					allDefinedModules.push(module);
				}
			}
		enqueuedByLoader = new ObjectMap<ModuleLoader, StringMap<Bool>>();
		metadataOverlay.restoreFrom(snapshot == null ? null : snapshot.metadataOverlay);
	}

	/** Expand one `@:genericBuild` use site and resolve its returned `Null<ComplexType>` in `useContext`. */
	public function expand(request:TyGenericBuildRequest, index:TyperIndex, loader:Null<ModuleLoader>):Null<TyType> {
		if (request == null || index == null)
			return null;
		if (config.typeOnly || !MacroRuntimeMode.supportsProjectMacros(config.runtimeMode))
			return null;

		final targetModulePath = ResolvedModule.getModulePath(request.targetModule);
		final targetFilePath = ResolvedModule.getFilePath(request.targetModule);
		if (config.macroContext != null && config.macroContext.isMacroModule(targetModulePath, targetFilePath))
			return null;

		final canonical = request.targetIdentity.getCanonicalName();
		final rawExpr = index.getGenericBuildExpr(canonical);
		if (rawExpr == null || StringTools.trim(rawExpr).length == 0)
			return null;

		final cacheKey = request.callArguments != null ? null : buildCacheKey(canonical, request.typeArguments);
		if (cacheKey != null && resultCache.exists(cacheKey)) {
			final cached = resultCache.get(cacheKey);
			ensureModulesRegistered(cached.definedModules, index, loader, false);
			ensureModulesRegistered(allDefinedModules, index, loader, false);
			return resolveReturnedComplexType(cached.complexType, request, index, loader);
		}

		// Ensure the target class header is indexed in `index.byFullName` before the macro runs so
		// `Context.getLocalType()` succeeds even during early typedef validation before the target
		// module itself has finished final publication.
		if (index.getByFullName(canonical) == null)
			index.publishPreBuildClassHeader(request.targetModule, request.targetClass);

		final inputs = Stage3ClassBuildRunner.refreshPluginInputs(config.pluginInputs);
		final planned = try {
			BuildMacroPlanner.parseBuildCallExpr(rawExpr, request.targetModule, canonical, index, inputs.macroClassPaths, false);
		} catch (error:String) {
			throw new Stage3BuildMacroPreparationError("genericBuild macro planning failed on " + canonical + ": " + error);
		} catch (error:haxe.Exception) {
			throw new Stage3BuildMacroPreparationError("genericBuild macro planning failed on " + canonical + ": " + error.message);
		};
		if (planned.isBuiltin)
			throw new Stage3BuildMacroPreparationError("builtin macro expressions are not supported in @:genericBuild on " + canonical + ": " + rawExpr);

		ensureRequestMayRunMacros();
		final session = config.ensureSession();
		ensureDeclarationLoaded(planned.declarationKey, session, canonical);
		if (session.runGenericBuildDeclaration == null)
			throw new Stage3BuildMacroPreparationError("genericBuild macro failed: "
				+ canonical
				+ ": macro runtime session does not support @:genericBuild execution");

		final useContext = request.useContext != null
			&& request.useContext.hasLoader() ? request.useContext : new TyperContext(index,
				request.useContext == null ? targetFilePath : request.useContext.getFilePath(),
				request.useContext == null ? targetModulePath : request.useContext.getModulePath(),
				request.useContext == null ? "" : request.useContext.getPackagePath(), request.useContext == null ? [] : request.useContext.getDirectives(),
				request.useContext != null
				&& request.useContext.currentClass() != null ? request.useContext.currentClass().getFullName() : "", loader);

		final fnDecl = Stage3ClassBuildRunner.resolveMacroFunctionDecl(resolvedMacroFnDecls, planned.declarationKey, index, inputs.macroClassPaths);
		final typer:MacroCallTyper = {
			context: useContext,
			loader: loader,
			localType: TyType.nominal(request.targetIdentity, request.typeArguments),
			buildTargetClass: request.targetClass,
			callArguments: request.callArguments,
			metadataOverlay: metadataOverlay,
			useScope: request.useScope
		};
		final callFile = useContext.getFilePath();
		final definedOffset = MacroState.pendingDefinedModuleCount();
		final returned:Null<ComplexType> = try {
			session.runGenericBuildDeclaration(planned.declarationKey, planned.arguments, {
				filePath: callFile,
				anchor: request.position,
				typer: typer,
				declaration: fnDecl
			});
		} catch (error:TyperError) {
			throw error;
		} catch (error:Stage3BuildMacroPreparationError) {
			throw error;
		} catch (error:String) {
			throw new Stage3BuildMacroPreparationError("genericBuild macro failed: " + canonical + ": " + error);
		} catch (error:haxe.Exception) {
			throw new Stage3BuildMacroPreparationError("genericBuild macro failed: " + canonical + ": " + error.message);
		};

		// Drain only the modules defined by THIS `@:genericBuild` call (leaving any modules queued
		// earlier by an enclosing macro intact) and register them before resolving `returned`.
		final newlyDefined = drainAndRegisterDefinedModulesSince(definedOffset, index, loader);
		ensureModulesRegistered(allDefinedModules, index, loader, false);
		if (cacheKey != null) {
			resultCache.set(cacheKey, {
				complexType: returned,
				definedModules: newlyDefined
			});
		}
		return resolveReturnedComplexType(returned, request, index, loader);
	}

	function resolveReturnedComplexType(complexType:Null<ComplexType>, request:TyGenericBuildRequest, index:TyperIndex, loader:Null<ModuleLoader>):TyType {
		if (complexType == null)
			return TyType.unknown();
		final filePath = request.useContext == null ? "<genericBuild>" : request.useContext.getFilePath();
		final pos = request.position == null ? HxPos.unknown() : request.position;
		final topModifierError = rejectTopLevelModifier(complexType);
		if (topModifierError != null)
			throw new TyperError(filePath, pos, topModifierError);
		final text = try {
			MacroSyntaxImport.typeText(complexType);
		} catch (error:String) {
			throw new TyperError(filePath, pos, "invalid @:genericBuild return type for " + request.targetIdentity.getCanonicalName() + ": " + error);
		};
		final syntax = try {
			HxTypedefParser.parseTypeHint(text);
		} catch (error:HxParseError) {
			throw new TyperError(filePath, pos, "invalid @:genericBuild return type `" + text + "`: " + error.message);
		} catch (error:String) {
			throw new TyperError(filePath, pos, "invalid @:genericBuild return type `" + text + "`: " + error);
		};
		final resolutionContext:TyTypeResolutionContext = {
			packagePath: request.useContext == null ? "" : request.useContext.getPackagePath(),
			modulePath: request.useContext == null ? "" : request.useContext.getModulePath(),
			directives: request.useContext == null ? [] : request.useContext.getDirectives(),
			filePath: filePath,
			position: pos,
			parameters: visibleTypeParameters(request.useContext, request.useScope, request.useTypeParameters)
		};
		preloadTypeSyntax(syntax, resolutionContext, loader);
		return index.resolveParsedTypeUse(syntax, resolutionContext, "genericBuild:" + request.targetIdentity.getCanonicalName()).getType();
	}

	static function visibleTypeParameters(context:Null<TyperContext>, scope:Null<TyFunctionEnv>,
			?extraParameters:Array<TyTypeParameterId>):Array<TyTypeParameterId> {
		final parameters = new Array<TyTypeParameterId>();
		final seen = new StringMap<Bool>();
		function addParam(param:Null<TyTypeParameterId>):Void {
			if (param == null)
				return;
			final key = param.getCanonicalKey();
			if (seen.exists(key))
				return;
			seen.set(key, true);
			parameters.push(param);
		}
		final owner = context == null ? null : context.currentClass();
		if (Std.isOfType(owner, TyClassInfo))
			for (param in (cast owner : TyClassInfo).getTypeParameterIds())
				addParam(param);
		else if (Std.isOfType(owner, TyAbstractInfo))
			for (param in (cast owner : TyAbstractInfo).getTypeParameterIds())
				addParam(param);
		if (owner != null && scope != null)
			for (declaration in owner.getDeclarations())
				if (declaration.getIdentity().getCanonicalKey() == scope.getOwnerIdentity())
					for (param in declaration.getTypeParameterIds())
						addParam(param);
		if (scope != null)
			for (param in scope.getTypeParameters())
				addParam(param);
		if (extraParameters != null)
			for (param in extraParameters)
				addParam(param);
		return parameters;
	}

	static function rejectTopLevelModifier(complex:ComplexType):Null<String> {
		return switch complex {
			case TParent(inner): rejectTopLevelModifier(inner);
			case TOptional(_): "Optional type not allowed here";
			case TNamed(_, _): "Unexpected named type";
			case _: null;
		};
	}

	static function preloadTypeSyntax(syntax:HxTypeSyntax, resolutionContext:TyTypeResolutionContext, loader:Null<ModuleLoader>):Void {
		if (loader == null || syntax == null)
			return;
		switch syntax.getKind() {
			case GroupedType(inner) | OptionalType(inner) | NamedType(_, inner):
				preloadTypeSyntax(inner, resolutionContext, loader);
			case IntersectionType(members):
				for (member in members)
					preloadTypeSyntax(member, resolutionContext, loader);
			case TypePath(segments, arguments):
				for (argument in arguments)
					preloadTypeSyntax(argument, resolutionContext, loader);
				final path = segments.join(".");
				if (arguments.length > 0 || (path != "Int" && path != "Float" && path != "Bool" && path != "Void" && path != "Null")) {
					final direct = loader.ensureDeclarationAvailable(path, resolutionContext);
					if (direct == null && segments.length >= 2 && segments[segments.length - 1] == segments[segments.length - 2])
						loader.ensureDeclarationAvailable(segments.slice(0, segments.length - 1).join("."), resolutionContext);
				}
				if (path == "StdTypes.Null"
					|| path == "Null"
					|| path == "Dynamic"
					|| path == "StdTypes.Dynamic"
					|| (arguments.length > 0 && (path == "Int" || path == "Float" || path == "Bool" || path == "Void")))
					loader.ensureDeclarationAvailable("Dynamic", resolutionContext);
			case FunctionType(arguments, result):
				for (argument in arguments)
					preloadTypeSyntax(argument.type, resolutionContext, loader);
				preloadTypeSyntax(result, resolutionContext, loader);
			case ArrowType(argument, result):
				preloadTypeSyntax(argument, resolutionContext, loader);
				preloadTypeSyntax(result, resolutionContext, loader);
			case AnonymousType(fields, extensions):
				for (extension in extensions)
					preloadTypeSyntax(extension, resolutionContext, loader);
				for (field in fields)
					switch field.kind {
						case Variable(type, _, _, _):
							preloadTypeSyntax(type, resolutionContext, loader);
						case Method(_, arguments, result):
							for (argument in arguments)
								preloadTypeSyntax(argument.type, resolutionContext, loader);
							preloadTypeSyntax(result, resolutionContext, loader);
					}
			case ConstExprType(_):
		}
	}

	function drainAndRegisterDefinedModulesSince(definedOffset:Int, index:TyperIndex, loader:Null<ModuleLoader>):Array<ResolvedModule> {
		final drained = MacroState.drainDefinedModulesSince(definedOffset);
		if (drained.length == 0)
			return [];
		final recorded = new Array<ResolvedModule>();
		for (module in drained) {
			if (module == null)
				continue;
			final path = ResolvedModule.getModulePath(module);
			final registered = index.getRegisteredModule(path);
			if (registered != null && registered != module && ResolvedModule.getFilePath(registered) != ResolvedModule.getFilePath(module))
				throw new Stage3BuildMacroPreparationError("a @:genericBuild macro defined module `"
					+ path
					+ "`, which already exists; adding types to an existing module is not supported yet");
			final effective = registered != null ? registered : module;
			recorded.push(effective);
			if (!allDefinedByPath.exists(path)) {
				allDefinedByPath.set(path, effective);
				allDefinedModules.push(effective);
			}
		}
		ensureModulesRegistered(recorded, index, loader, true);
		return recorded;
	}

	function ensureModulesRegistered(modules:Array<ResolvedModule>, index:TyperIndex, loader:Null<ModuleLoader>, forceEnqueuePending:Bool):Void {
		if (modules == null || modules.length == 0 || index == null)
			return;
		var enqueued:Null<StringMap<Bool>> = null;
		if (loader != null) {
			enqueued = enqueuedByLoader.get(loader);
			if (enqueued == null) {
				enqueued = new StringMap<Bool>();
				enqueuedByLoader.set(loader, enqueued);
			}
		}
		final toRegister = new Array<ResolvedModule>();
		for (module in modules) {
			if (module == null)
				continue;
			final path = ResolvedModule.getModulePath(module);
			final registered = index.getRegisteredModule(path);
			if (loader != null) {
				if (enqueued.exists(path) && registered != null)
					continue;
				// When replaying cached defined modules onto a rebuilt Round-2 loader whose
				// `markResolvedAlready(modules)` already owns `path`, do not re-enqueue it into
				// `loader.pending` (which would cause drivers to type the module twice).
				if (!forceEnqueuePending && registered != null && loader.hasResolvedModule(path)) {
					enqueued.set(path, true);
					continue;
				}
				enqueued.set(path, true);
				toRegister.push(registered != null ? registered : module);
			} else if (registered == null) {
				toRegister.push(module);
			}
		}
		if (toRegister.length == 0)
			return;
		if (loader != null) {
			loader.registerDefinedModules(toRegister);
		} else {
			index.registerResolvedModules(toRegister);
			for (module in toRegister)
				index.publishResolvedModule(module);
		}
	}

	function ensureRequestMayRunMacros():Void {
		if (!config.requestContext.checkpoint("macros"))
			throw new Stage3BuildMacroPreparationError("genericBuild macro execution was cancelled", true);
	}

	function ensureDeclarationLoaded(declarationKey:String, session:MacroRuntimeSession, label:String):Void {
		if (loadedDecls.exists(declarationKey))
			return;
		if (config.ensureGenericBuildDeclarations != null) {
			final err = config.ensureGenericBuildDeclarations([declarationKey], session);
			if (err != null)
				throw new Stage3BuildMacroPreparationError("genericBuild macro failed: " + label + ": " + err);
			loadedDecls.set(declarationKey, true);
			return;
		}
		final loaded = Stage3BuildMacroPlugins.ensureAndLoadGenericBuild([declarationKey], session, config.runtimeMode, config.isServerRequest,
			config.isMacroCompilation, Stage3ClassBuildRunner.refreshPluginInputs(config.pluginInputs), output, true);
		if (loaded.error != null)
			throw new Stage3BuildMacroPreparationError("genericBuild macro failed: " + label + ": " + loaded.error);
		loadedDecls.set(declarationKey, true);
		for (key in loaded.loaded)
			loadedDecls.set(key, true);
	}

	static function buildCacheKey(canonical:String, typeArguments:Array<TyType>):String {
		if (typeArguments == null || typeArguments.length == 0)
			return canonical + "|";
		return canonical + "|" + [for (arg in typeArguments) arg.getSemanticKey()].join(",");
	}
}
