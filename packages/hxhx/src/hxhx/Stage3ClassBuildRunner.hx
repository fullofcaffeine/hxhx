package hxhx;

import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.io.Path;
import hxhx.BuildMacroPlanner.ClassBuildPlan;
import hxhx.BuildMacroPlanner.PlannedBuildMacroCall;
import hxhx.Stage3BuildMacroSupport.BuiltClassReplacement;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.macro.MacroCallTyper;
import hxhx.macro.MacroDefinitionImport;
import hxhx.macro.MacroDefinitionImport.MacroDefinitionError;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeMetadataOverlay;
import hxhx.macro.MacroTypeServices;
import hxhx.macro.ProjectMacroPluginCache;
import hxhxmacrohost.MacroContextWire;

/** Configuration for one request-owned `Stage3ClassBuildRunner`. */
typedef Stage3ClassBuildRunnerConfig = {
	final runtimeMode:String;
	final typeOnly:Bool;
	final isServerRequest:Bool;
	final isMacroCompilation:Bool;
	final macroContext:MacroCompilationContext;
	final requestContext:CompilationRequestContext;
	final pluginInputs:Stage3ProjectMacroPluginInputs;
	final ensureSession:() -> MacroRuntimeSession;

	/**
		Optional test override for compiling/loading missing build-macro declarations into
		`session`. Production callers omit this to use `Stage3BuildMacroPlugins.ensureAndLoad`.
	**/
	final ?ensureBuildDeclarations:(declarations:Array<String>, session:MacroRuntimeSession) -> Null<String>;
}

/** Snapshot of request-local class-build state for multi-round expression-macro rollback. */
typedef Stage3ClassBuildRunnerSnapshot = {
	final modulePaths:Array<String>;
	final metadataOverlay:MacroTypeMetadataOverlay;
}

private typedef CachedBuiltModule = {
	final original:ResolvedModule;
	final built:ResolvedModule;
}

/**
	Request-owned coordinator that runs project `@:build` and inherited `@:autoBuild` macros
	right before `ModuleLoader` publishes each module's final signatures into `TyperIndex`.

	Why
	- Real Haxe build macros (`utest.utils.TestBuilder.build()`, `Issue12030Macro.build()`,
	  `Issue6873.build()`) run after parent classes/interfaces are published, inspect
	  `Context.getLocalClass()` (including `cls.superClass.t.get().fields.get()`, `cls.isInterface`,
	  `cls.meta`, `cls.interfaces`), read `Context.getBuildFields()`, mutate type metadata via
	  `cls.meta.add`/`remove`, and return either `null` (unchanged) or replacement `Array<Field>`.
	- Executing them in `ModuleLoader`'s `beforePublish` callback automatically covers eager roots,
	  lazily loaded dependencies, and `Context.defineModule`-created modules in parent-before-child
	  order without adding macro knowledge to `hxhx-core`.

	Request isolation
	- Every cache (`builtByPath`, `loadedBuildDecls`, `resolvedMacroFnDecls`, `metadataOverlay`)
	  lives on this per-request instance (zero static state).
	- `snapshotPreparedModules` and `restorePreparedModules` support multi-round expression-macro
	  reruns (`Stage3ProjectMacroPlugins`), reusing pre-Round-1 built modules without double-running
	  build macros while evicting modules lazily built inside a discarded round.
**/
class Stage3ClassBuildRunner {
	final config:Stage3ClassBuildRunnerConfig;
	final output:CompilationRequestOutput;
	final builtByPath:StringMap<CachedBuiltModule>;
	final loadedBuildDecls:StringMap<Bool>;
	final resolvedMacroFnDecls:StringMap<Null<HxFunctionDecl>>;
	final metadataOverlay:MacroTypeMetadataOverlay;

	public function new(config:Stage3ClassBuildRunnerConfig) {
		this.config = config;
		this.output = config.requestContext.output;
		this.builtByPath = new StringMap<CachedBuiltModule>();
		this.loadedBuildDecls = new StringMap<Bool>();
		this.resolvedMacroFnDecls = new StringMap<Null<HxFunctionDecl>>();
		this.metadataOverlay = new MacroTypeMetadataOverlay();
	}

	/** Snapshot built module paths and pending metadata overlay before a potentially discarded round. */
	public function snapshotPreparedModules():Stage3ClassBuildRunnerSnapshot {
		final out = new Array<String>();
		for (modulePath in builtByPath.keys())
			out.push(modulePath);
		return {
			modulePaths: out,
			metadataOverlay: metadataOverlay.clone()
		};
	}

	/** Restore built module cache and metadata overlay captured in `snapshot` for a macro rerun. */
	public function restorePreparedModules(snapshot:Null<Stage3ClassBuildRunnerSnapshot>):Void {
		final retained = new StringMap<Bool>();
		if (snapshot != null && snapshot.modulePaths != null)
			for (modulePath in snapshot.modulePaths)
				retained.set(modulePath, true);
		final stale = new Array<String>();
		for (modulePath in builtByPath.keys())
			if (!retained.exists(modulePath))
				stale.push(modulePath);
		for (modulePath in stale)
			builtByPath.remove(modulePath);
		metadataOverlay.restoreFrom(snapshot == null ? null : snapshot.metadataOverlay);
	}

	/**
		`ModuleLoader` pre-publish hook: plan and execute project `@:build` / inherited `@:autoBuild`
		macros across every class and interface in `module`, returning either `module` unchanged or
		the rebuilt post-build `ResolvedModule`.
	**/
	public function beforePublish(module:ResolvedModule, index:TyperIndex, loader:ModuleLoader):ResolvedModule {
		if (module == null)
			return module;
		if (config.typeOnly || !MacroRuntimeMode.supportsProjectMacros(config.runtimeMode))
			return module;

		final modulePath = ResolvedModule.getModulePath(module);
		final filePath = ResolvedModule.getFilePath(module);
		if (config.macroContext != null && config.macroContext.isMacroModule(modulePath, filePath))
			return module;

		final cached = builtByPath.get(modulePath);
		if (cached != null) {
			// When `Stage3ExprMacroPass` rebuilds `TyperIndex` after expanding expression macros,
			// it passes the already-built (and possibly expression-expanded) `ResolvedModule`,
			// which differs from `cached.original`. Keep `module` untouched so we neither re-run
			// build macros nor clobber expression-macro rewrites.
			return module == cached.original ? cached.built : module;
		}

		final orderedOriginalClasses = BuildMacroPlanner.orderClassesInModule(module, index);
		if (orderedOriginalClasses.length == 0) {
			builtByPath.set(modulePath, {original: module, built: module});
			return module;
		}

		final initialInputs = refreshedPluginInputs();
		final initialPlans = new Array<ClassBuildPlan>();
		var hasAnyWork = false;
		final initialNeededDecls = new Array<String>();
		for (origCls in orderedOriginalClasses) {
			final plan = planClassSafe(module, origCls, index, initialInputs.macroClassPaths);
			initialPlans.push(plan);
			if (plan.addedAutoBuildMetadata.length > 0)
				hasAnyWork = true;
			for (call in plan.buildCalls) {
				if (call.isBuiltin)
					continue;
				hasAnyWork = true;
				if (!loadedBuildDecls.exists(call.declarationKey) && initialNeededDecls.indexOf(call.declarationKey) < 0)
					initialNeededDecls.push(call.declarationKey);
			}
		}

		if (!hasAnyWork) {
			builtByPath.set(modulePath, {original: module, built: module});
			return module;
		}

		var currentModule = module;
		final currentClassByOriginal = new ObjectMap<HxClassDecl, HxClassDecl>();
		for (origCls in orderedOriginalClasses) {
			currentClassByOriginal.set(origCls, origCls);
			// Publish pre-build headers for every class/interface/abstract in `module` first so
			// `Context.getLocalClass()` and sibling references resolve cleanly in `index`.
			index.publishPreBuildClassHeader(currentModule, origCls);
		}

		// Batch-load all initially discovered project build declarations for this module once.
		var session:Null<MacroRuntimeSession> = null;
		if (initialNeededDecls.length > 0) {
			ensureRequestMayRunMacros();
			session = config.ensureSession();
			ensureDeclarationsLoaded(initialNeededDecls, session, modulePath);
		}

		final finalReplacements = new ObjectMap<HxClassDecl, BuiltClassReplacement>();
		final extraSingleQuotedStrings = new haxe.ds.StringMap<String>();
		final digestParts = new Array<String>();
		var anyReplacement = false;
		var earlierClassChanged = false;

		for (classIndex in 0...orderedOriginalClasses.length) {
			final origCls = orderedOriginalClasses[classIndex];
			var currentCls = currentClassByOriginal.get(origCls);
			if (currentCls == null)
				currentCls = origCls;
			final currentInputs = earlierClassChanged ? refreshedPluginInputs() : initialInputs;
			// Only re-plan when an earlier class in the same module changed (for example by
			// propagating `@:autoBuild` or mutating metadata), avoiding redundant upfront re-plans.
			final plan = !earlierClassChanged ? initialPlans[classIndex] : planClassSafe(currentModule, currentCls, index, currentInputs.macroClassPaths);
			final projectCalls = new Array<PlannedBuildMacroCall>();
			for (call in plan.buildCalls)
				if (!call.isBuiltin)
					projectCalls.push(call);

			final preBuildMeta = prependUniqueMetadata(HxClassDecl.getMetadata(currentCls), plan.addedAutoBuildMetadata);
			if (projectCalls.length == 0 && plan.addedAutoBuildMetadata.length == 0) {
				if (classIndex + 1 < orderedOriginalClasses.length)
					index.publishPreBuildClassSignatures(currentModule, currentCls, config.macroContext);
				continue;
			}

			if (plan.addedAutoBuildMetadata.length > 0) {
				final metaOnlyMap = new ObjectMap<HxClassDecl, BuiltClassReplacement>();
				metaOnlyMap.set(currentCls, {
					functions: null,
					fields: null,
					metadata: preBuildMeta
				});
				currentModule = Stage3BuildMacroSupport.applyBuiltClasses(currentModule, metaOnlyMap, plan.fullName + ":prebuild-meta");
				final updatedCls = findClassByName(currentModule, HxClassDecl.getName(origCls));
				if (updatedCls != null) {
					currentCls = updatedCls;
					currentClassByOriginal.set(origCls, updatedCls);
				}
				index.replaceBuiltModule(currentModule);
				index.publishPreBuildClassHeader(currentModule, currentCls);
				earlierClassChanged = true;
			}

			if (projectCalls.length == 0) {
				finalReplacements.set(origCls, {
					functions: null,
					fields: null,
					metadata: preBuildMeta
				});
				digestParts.push(classDigestEntry(plan.fullName, preBuildMeta, null));
				anyReplacement = true;
				if (classIndex + 1 < orderedOriginalClasses.length)
					index.publishPreBuildClassSignatures(currentModule, currentCls, config.macroContext);
				continue;
			}

			if (HxClassDecl.getEnumDeclaration(origCls) != null)
				throw new Stage3BuildMacroPreparationError("@:build on enum declarations is not supported yet: " + plan.fullName);

			ensureRequestMayRunMacros();
			if (session == null)
				session = config.ensureSession();
			final missingDecls = new Array<String>();
			for (call in projectCalls)
				if (!loadedBuildDecls.exists(call.declarationKey) && missingDecls.indexOf(call.declarationKey) < 0)
					missingDecls.push(call.declarationKey);
			if (missingDecls.length > 0)
				ensureDeclarationsLoaded(missingDecls, session, plan.fullName);

			if (session.runBuildDeclaration == null)
				throw new Stage3BuildMacroPreparationError("build macro failed: "
					+ plan.fullName
					+ ": macro runtime session does not support project build macro execution");

			final moduleDecl = ResolvedModule.getParsed(currentModule).getDecl();
			final typerContext = new TyperContext(index, filePath, modulePath, HxModuleDecl.getPackagePath(moduleDecl),
				HxModuleDecl.getDirectives(moduleDecl), plan.fullName, loader);
			final classInfo = index.getByFullName(plan.fullName);
			final localType:Null<TyType> = classInfo == null ? null : MacroTypeServices.nominalTypeOf(classInfo);
			final sourceRange = HxClassDecl.getSourceRange(origCls);
			final anchor = sourceRange == null ? HxPos.unknown() : new HxPos(sourceRange.start, 1, 1);

			var currentBuildFields:Null<Array<haxe.macro.Expr.Field>> = null;
			var fieldsReplaced = false;
			var finalMeta = preBuildMeta;
			var metaMutated = false;
			var nextFunctions:Null<Array<HxFunctionDecl>> = null;
			var nextFields:Null<Array<HxFieldDecl>> = null;
			try {
				for (call in projectCalls) {
					ensureRequestMayRunMacros();
					final callTyper:MacroCallTyper = {
						context: typerContext,
						loader: loader,
						localType: localType,
						buildTargetClass: currentCls,
						buildFields: currentBuildFields,
						metadataOverlay: metadataOverlay
					};
					final macroFnDecl = resolveBuildMacroFunctionDecl(call.declarationKey, index, currentInputs);
					final returnedFields = try {
						session.runBuildDeclaration(call.declarationKey, call.arguments, {
							filePath: filePath,
							anchor: anchor,
							typer: callTyper,
							declaration: macroFnDecl
						});
					} catch (error:TyperError) {
						throw error;
					} catch (error:Stage3BuildMacroPreparationError) {
						throw error;
					} catch (error:String) {
						throw new Stage3BuildMacroPreparationError("build macro failed: " + plan.fullName + ": " + error);
					} catch (error:haxe.Exception) {
						throw new Stage3BuildMacroPreparationError("build macro failed: " + plan.fullName + ": " + error.message);
					};
					if (returnedFields != null) {
						currentBuildFields = returnedFields;
						fieldsReplaced = true;
					}
					syncPendingDefinedModules(index, loader);
				}

				metaMutated = metadataOverlay.hasMutations(plan.fullName);
				finalMeta = metaMutated ? metadataOverlay.applyToRawMetadata(plan.fullName, preBuildMeta, "type `" + plan.fullName + "`") : preBuildMeta;
				if (metaMutated)
					metadataOverlay.clearType(plan.fullName);

				if (fieldsReplaced && currentBuildFields != null) {
					final isEnumAbstract = preBuildMeta.indexOf("__hxhx_enum_abstract") >= 0;
					final defaultVis = HxClassDecl.getIsExtern(origCls)
						|| HxClassDecl.getIsInterface(origCls) ? HxVisibility.Public : HxVisibility.Private;
					final imported = try {
						MacroDefinitionImport.importBuildFields(currentBuildFields, HxClassDecl.getName(origCls), filePath, isEnumAbstract, defaultVis,
							extraSingleQuotedStrings);
					} catch (error:MacroDefinitionError) {
						throw new Stage3BuildMacroPreparationError("build fields import failed: " + plan.fullName + ": " + error.message);
					} catch (error:String) {
						throw new Stage3BuildMacroPreparationError("build fields import failed: " + plan.fullName + ": " + error);
					};
					nextFunctions = imported.functions;
					nextFields = imported.fields;
				}
			} catch (error:TyperError) {
				metadataOverlay.clearType(plan.fullName);
				throw error;
			} catch (error:Stage3BuildMacroPreparationError) {
				metadataOverlay.clearType(plan.fullName);
				throw error;
			} catch (error:String) {
				metadataOverlay.clearType(plan.fullName);
				throw new Stage3BuildMacroPreparationError("build macro failed: " + plan.fullName + ": " + error);
			} catch (error:haxe.Exception) {
				metadataOverlay.clearType(plan.fullName);
				throw new Stage3BuildMacroPreparationError("build macro failed: " + plan.fullName + ": " + error.message);
			}

			if (fieldsReplaced || metaMutated || plan.addedAutoBuildMetadata.length > 0) {
				final replacement:BuiltClassReplacement = {
					functions: nextFunctions,
					fields: nextFields,
					metadata: finalMeta
				};
				finalReplacements.set(origCls, replacement);
				digestParts.push(classDigestEntry(plan.fullName, finalMeta, fieldsReplaced ? currentBuildFields : null));
				anyReplacement = true;
				earlierClassChanged = true;

				if (classIndex + 1 < orderedOriginalClasses.length) {
					final stepMap = new ObjectMap<HxClassDecl, BuiltClassReplacement>();
					stepMap.set(currentCls, replacement);
					currentModule = Stage3BuildMacroSupport.applyBuiltClasses(currentModule, stepMap, plan.fullName + ":step", extraSingleQuotedStrings);
					final updatedCls = findClassByName(currentModule, HxClassDecl.getName(origCls));
					if (updatedCls != null) {
						currentCls = updatedCls;
						currentClassByOriginal.set(origCls, updatedCls);
						index.replaceBuiltModule(currentModule);
					}
					if (fieldsReplaced)
						loader.prepareGeneratedSignatureDependencies(currentModule);
				}
			}

			if (classIndex + 1 < orderedOriginalClasses.length)
				index.publishPreBuildClassSignatures(currentModule, currentCls, config.macroContext);
		}

		if (!anyReplacement) {
			builtByPath.set(modulePath, {original: module, built: module});
			return module;
		}

		final builtModule = Stage3BuildMacroSupport.applyBuiltClasses(module, finalReplacements, digestParts.join("\n"), extraSingleQuotedStrings);
		builtByPath.set(modulePath, {original: module, built: builtModule});
		return builtModule;
	}

	function planClassSafe(module:ResolvedModule, classDecl:HxClassDecl, index:TyperIndex, macroClassPaths:Array<String>):ClassBuildPlan {
		return try {
			BuildMacroPlanner.planClass(module, classDecl, index, config.macroContext, metadataOverlay, macroClassPaths);
		} catch (error:Stage3BuildMacroPreparationError) {
			throw error;
		} catch (error:TyperError) {
			throw error;
		} catch (error:String) {
			throw new Stage3BuildMacroPreparationError("build macro planning failed: " + error);
		} catch (error:haxe.Exception) {
			throw new Stage3BuildMacroPreparationError("build macro planning failed: " + error.message);
		};
	}

	function ensureRequestMayRunMacros():Void {
		if (!config.requestContext.checkpoint("macros"))
			throw new Stage3BuildMacroPreparationError("build-macro execution was cancelled", true);
	}

	function ensureDeclarationsLoaded(missing:Array<String>, session:MacroRuntimeSession, label:String):Void {
		if (missing.length == 0)
			return;
		if (config.ensureBuildDeclarations != null) {
			final err = config.ensureBuildDeclarations(missing, session);
			if (err != null)
				throw new Stage3BuildMacroPreparationError("build macro failed: " + label + ": " + err);
			for (key in missing)
				loadedBuildDecls.set(key, true);
			return;
		}
		final loaded = Stage3BuildMacroPlugins.ensureAndLoad(missing, session, config.runtimeMode, config.isServerRequest, config.isMacroCompilation,
			refreshedPluginInputs(), output, true);
		if (loaded.error != null)
			throw new Stage3BuildMacroPreparationError("build macro failed: " + label + ": " + loaded.error);
		for (key in missing)
			loadedBuildDecls.set(key, true);
		for (key in loaded.loaded)
			loadedBuildDecls.set(key, true);
	}

	/**
		Merge classpaths and defines added dynamically via `Compiler.addClassPath` / `Compiler.define`
		into `base` so macro plugin builds discover newly added macro owners.
	**/
	public static function refreshPluginInputs(base:Stage3ProjectMacroPluginInputs):Stage3ProjectMacroPluginInputs {
		final mergedClassPaths = new Array<String>();
		final seenNormalized = new StringMap<Bool>();
		function addPath(raw:Null<String>):Void {
			if (raw == null)
				return;
			final trimmed = StringTools.trim(raw);
			if (trimmed.length == 0)
				return;
			final normalized = Path.normalize(trimmed);
			if (seenNormalized.exists(normalized))
				return;
			seenNormalized.set(normalized, true);
			mergedClassPaths.push(trimmed);
		}
		for (rawCp in MacroState.listClassPaths()) {
			if (rawCp == null)
				continue;
			final trimmed = StringTools.trim(rawCp);
			if (trimmed.length == 0)
				continue;
			final resolved = Path.isAbsolute(trimmed)
				|| base.cwd == null
				|| base.cwd.length == 0 ? trimmed : Path.join([base.cwd, trimmed]);
			addPath(resolved);
		}
		for (cp in base.classPaths)
			addPath(cp);
		final lists = Stage3ProjectMacroPlugins.classPathsFor(mergedClassPaths, MacroState.getGeneratedHxDir(), base.standardRoot);
		final defineOrder = new Array<String>();
		final defineByKey = new StringMap<String>();
		function putDefine(raw:String):Void {
			final eq = raw.indexOf("=");
			final key = eq < 0 ? raw : StringTools.trim(raw.substr(0, eq));
			if (key.length == 0)
				return;
			if (!defineByKey.exists(key))
				defineOrder.push(key);
			defineByKey.set(key, raw);
		}
		for (entry in ProjectMacroPluginCache.pluginDefines(base.defines))
			putDefine(entry);
		final macroDefineEntries = new Array<String>();
		for (pair in MacroState.listDefinesPairsSorted()) {
			if (pair.length < 2)
				continue;
			macroDefineEntries.push(pair[1] == "1" ? pair[0] : pair[0] + "=" + pair[1]);
		}
		for (entry in ProjectMacroPluginCache.pluginDefines(macroDefineEntries))
			putDefine(entry);
		final mergedDefines = new Array<String>();
		for (key in defineOrder) {
			final value = defineByKey.get(key);
			if (value != null)
				mergedDefines.push(value);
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

	function refreshedPluginInputs():Stage3ProjectMacroPluginInputs
		return refreshPluginInputs(config.pluginInputs);

	/**
		Resolve the macro-context `HxFunctionDecl` for `declarationKey` (`<pack.>Owner.method`) so
		build and genericBuild macro calls can bind constant vs `Expr` parameters accurately.

		Reads from `macroClassPaths` with `macro` and `eval` defines active so `#if macro` build
		methods (such as `utest.utils.TestBuilder.build`) are discovered even when target-context
		parsing stripped `#if macro` branches.
	**/
	public static function resolveMacroFunctionDecl(cache:StringMap<Null<HxFunctionDecl>>, declarationKey:String, index:TyperIndex,
			macroClassPaths:Array<String>):Null<HxFunctionDecl> {
		if (cache.exists(declarationKey))
			return cache.get(declarationKey);
		final dot = declarationKey.lastIndexOf(".");
		if (dot <= 0) {
			cache.set(declarationKey, null);
			return null;
		}
		final ownerPath = declarationKey.substr(0, dot);
		final methodName = declarationKey.substr(dot + 1);
		final ownerSegments = ownerPath.split(".");
		final ownerShortName = ownerSegments[ownerSegments.length - 1];

		var found:Null<HxFunctionDecl> = resolveFunctionFromMacroClassPaths(ownerPath, ownerShortName, methodName, macroClassPaths);
		if (found == null && ownerSegments.length >= 2) {
			// Secondary class inside a module (`pkg.Mod.SubMacro` -> `pkg/Mod.hx`).
			final modulePath = ownerSegments.slice(0, ownerSegments.length - 1).join(".");
			found = resolveFunctionFromMacroClassPaths(modulePath, ownerShortName, methodName, macroClassPaths);
		}
		if (found == null && index != null) {
			final registered = index.getRegisteredModule(ownerPath);
			if (registered != null)
				found = findStaticMethodInParsed(ResolvedModule.getParsed(registered), ownerShortName, methodName);
		}
		cache.set(declarationKey, found);
		return found;
	}

	function resolveBuildMacroFunctionDecl(declarationKey:String, index:TyperIndex, inputs:Stage3ProjectMacroPluginInputs):Null<HxFunctionDecl>
		return resolveMacroFunctionDecl(resolvedMacroFnDecls, declarationKey, index, inputs.macroClassPaths);

	static function resolveFunctionFromMacroClassPaths(modulePath:String, classShortName:String, methodName:String,
			macroClassPaths:Array<String>):Null<HxFunctionDecl> {
		if (macroClassPaths == null || macroClassPaths.length == 0 || modulePath.length == 0)
			return null;
		final relativeHx = modulePath.split(".").join("/") + ".hx";
		for (cp in macroClassPaths) {
			if (cp == null || cp.length == 0)
				continue;
			final candidate = Path.join([cp, relativeHx]);
			if (!sys.FileSystem.exists(candidate) || sys.FileSystem.isDirectory(candidate))
				continue;
			final rawDefines = new Array<String>();
			final ctxDefines = MacroState.contextDefines();
			for (key in ctxDefines.keys()) {
				final value = ctxDefines.get(key);
				rawDefines.push(value == null || value == "1" ? key : key + "=" + value);
			}
			final macroDefines = new StringMap<String>();
			for (entry in ProjectMacroPluginCache.pluginDefines(rawDefines)) {
				final eq = entry.indexOf("=");
				if (eq < 0)
					macroDefines.set(entry, "1");
				else
					macroDefines.set(StringTools.trim(entry.substr(0, eq)), entry.substr(eq + 1));
			}
			macroDefines.set("macro", "1");
			macroDefines.set("eval", "1");
			final parsed = try {
				final source = sys.io.File.getContent(candidate);
				final filtered = HxConditionalCompilation.filterSource(source, macroDefines);
				ParserStage.parse(filtered, candidate);
			} catch (_:HxParseError) {
				null;
			} catch (_:String) {
				null;
			};
			if (parsed == null)
				continue;
			final hit = findStaticMethodInParsed(parsed, classShortName, methodName);
			if (hit != null)
				return hit;
		}
		return null;
	}

	static function findStaticMethodInParsed(parsed:ParsedModule, classShortName:String, methodName:String):Null<HxFunctionDecl> {
		if (parsed == null)
			return null;
		for (cls in HxModuleDecl.getClasses(parsed.getDecl())) {
			if (HxClassDecl.getName(cls) != classShortName)
				continue;
			for (fn in HxClassDecl.getFunctions(cls))
				if (HxFunctionDecl.getIsStatic(fn) && HxFunctionDecl.getName(fn) == methodName)
					return fn;
		}
		return null;
	}

	static function syncPendingDefinedModules(index:TyperIndex, loader:ModuleLoader):Void {
		if (index == null || loader == null)
			return;
		final drained = MacroState.drainDefinedModules();
		if (drained.length == 0)
			return;
		final toRegister = new Array<ResolvedModule>();
		for (module in drained) {
			final path = ResolvedModule.getModulePath(module);
			final registered = index.getRegisteredModule(path);
			if (registered != null && registered != module && ResolvedModule.getFilePath(registered) != ResolvedModule.getFilePath(module))
				throw new Stage3BuildMacroPreparationError("a build macro defined module `"
					+ path
					+ "`, which already exists; adding types to an existing module is not supported yet");
			toRegister.push(registered != null ? registered : module);
		}
		if (toRegister.length > 0)
			loader.registerDefinedModules(toRegister);
	}

	static function findClassByName(module:ResolvedModule, shortName:String):Null<HxClassDecl> {
		for (cls in HxModuleDecl.getClasses(ResolvedModule.getParsed(module).getDecl()))
			if (HxClassDecl.getName(cls) == shortName)
				return cls;
		return null;
	}

	static function prependUniqueMetadata(existing:Array<String>, toPrepend:Array<String>):Array<String> {
		if (toPrepend == null || toPrepend.length == 0)
			return existing == null ? [] : existing.copy();
		final out = new Array<String>();
		for (entry in toPrepend)
			if (entry != null && out.indexOf(entry) < 0 && (existing == null || existing.indexOf(entry) < 0))
				out.push(entry);
		if (existing != null)
			for (entry in existing)
				out.push(entry);
		return out;
	}

	static function classDigestEntry(fullName:String, metadata:Array<String>, buildFields:Null<Array<haxe.macro.Expr.Field>>):String {
		final buf = new StringBuf();
		buf.add("class:");
		buf.add(fullName);
		buf.add("|meta=");
		buf.add(metadata == null ? "" : metadata.join(","));
		if (buildFields != null) {
			buf.add("|fields=");
			buf.add(MacroContextWire.respondOptionalFields(buildFields));
		}
		return buf.toString();
	}
}
