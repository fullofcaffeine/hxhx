import TyTypeDeclaration.TyTypeResolutionContext;

/** Dependency recursion may observe headers; only Ready permits completed signature use. */
private enum SignaturePreparationState {
	Preparing;
	Ready;
	Failed;
}

private typedef MissingTypeHook = {
	function invoke(modulePath:String):Bool;
}

private typedef ModulePreparationHook = {
	function invoke(module:ResolvedModule):ResolvedModule;
}

private typedef BeforePublishHook = {
	function invoke(module:ResolvedModule, index:TyperIndex, loader:ModuleLoader):ResolvedModule;
}

/**
	Stage3 module loader: type-driven, on-demand module parsing and indexing.

	Why
	- Stage2/Stage3 resolution currently builds a module graph by following explicit imports.
	  That is insufficient for real-world Haxe, where unimported types can still be resolved via:
	  - same-package lookup (`package p; class Main { static function main() new Util(); }`)
	  - fully-qualified type paths used directly (`new p.Util()`)
	- Upstream’s compiler loads modules lazily: typing drives which modules enter the cache.
	- For Gate1 bring-up, we want to replace brittle “same package scan” heuristics with a
	  deterministic, type-driven loader that can be exercised via tests.

	What
	- Given:
	  - a set of classpaths,
	  - a `defines` map (for conditional compilation filtering),
	  - and a shared `TyperIndex`,
	  this loader can:
	  - resolve a *module path* to a `.hx` file,
	  - parse it (via `ParserStage`),
	  - insert its class signature into the `TyperIndex`,
	  - and expose newly-loaded `ResolvedModule` values to the Stage3 driver.

	How
	- This loader is intentionally conservative:
	  - It only attempts candidate module paths that are derivable from the current typing context
		(fully-qualified, explicit imports, same-package).
	  - It tracks requested paths and selected source files separately. Secondary
		types and static members cannot cause the same source to enter typing twice.
	  - It applies `HxConditionalCompilation.filterSource` before parsing so inactive branches
		don’t spuriously pull modules into the compilation.

	Gotchas
	- Stage3 indexes every type surfaced by the bootstrap parser/scanners, but it
	  still does not model the complete upstream module/type-resolution contract.
**/
class ModuleLoader extends LazyTypeLoader {
	final classPaths:Array<String>;
	final defines:haxe.ds.StringMap<String>;
	final index:TyperIndex;
	final onMissingType:Null<MissingTypeHook>;
	final prepareModule:Null<ModulePreparationHook>;
	var beforePublish:Null<BeforePublishHook>;
	final sourceProvider:CompilerSourceProvider;

	/** Which modules this request compiles as macro code (`macro` and `eval` defined). */
	final macroContext:MacroCompilationContext;

	/**
		Whether lazily loaded modules should recursively pull their direct dependencies.

		Why
		- Real emit lanes need dependency expansion so generated OCaml has every referenced unit.
		- No-emit parity lanes only need the modules demanded by typing, so recursive link-safety
		  expansion is avoidable compiler latency.
	**/
	final expandDependencies:Bool;

	/** Whether this compilation emits no backend output (`--hxhx-no-emit` / `--hxhx-type-only`). */
	final noEmit:Bool;

	// Module-path based cycle/dup guard.
	final visited:haxe.ds.StringMap<Bool>;
	final visitedSourceFiles = new haxe.ds.StringMap<Bool>();
	final typeNotFoundTried:haxe.ds.StringMap<Bool>;

	/**
		The compile error of each source file that failed to parse, by source file key.

		Why
		- Upstream Haxe 4.3.7 reports a parse error when typing loads the module. Dropping
		  the module instead made the typer fail later at the use site with an unrelated
		  message (haxe_ocaml-kq23l).
		- Dependency expansion follows source-text heuristics that can reach a module
		  upstream never loads, so only a typing demand reports the error.
	**/
	final parseFailures = new haxe.ds.StringMap<String>();

	// Newly loaded modules (drained by the Stage3 driver).
	final pending:Array<ResolvedModule>;
	final signatureStates = new haxe.ds.StringMap<SignaturePreparationState>();
	final publishingModules = new haxe.ds.StringMap<Bool>();

	public function new(classPaths:Array<String>, defines:haxe.ds.StringMap<String>, index:TyperIndex, ?onMissingType:String->Bool,
			?expandDependencies:Bool = true, ?sourceProvider:CompilerSourceProvider, ?prepareModule:ResolvedModule->ResolvedModule,
			?macroContext:MacroCompilationContext, ?beforePublish:(ResolvedModule, TyperIndex, ModuleLoader) -> ResolvedModule, noEmit:Bool = false) {
		super();
		this.classPaths = classPaths == null ? [] : classPaths;
		this.defines = defines == null ? new haxe.ds.StringMap<String>() : defines;
		this.index = index;
		this.onMissingType = onMissingType == null ? null : {invoke: onMissingType};
		this.prepareModule = prepareModule == null ? null : {invoke: prepareModule};
		this.beforePublish = beforePublish == null ? null : {invoke: beforePublish};
		this.expandDependencies = expandDependencies;
		this.noEmit = noEmit;
		this.sourceProvider = sourceProvider == null ? new CompilerSourceProvider() : sourceProvider;
		this.macroContext = macroContext == null ? MacroCompilationContext.standardMacroModulesOnly() : macroContext;
		this.visited = new haxe.ds.StringMap<Bool>();
		this.typeNotFoundTried = new haxe.ds.StringMap<Bool>();
		this.pending = [];
	}

	/**
		Install or clear the optional pre-publish transformation hook.

		The hook runs after declaration headers for the current signature wave are registered and
		ordered parent-before-child, right before `TyperIndex.publishResolvedModule` indexes each
		module's final signatures. `ModuleLoader` remains unaware of macro semantics.
	**/
	public function setBeforePublish(hook:Null<(ResolvedModule, TyperIndex, ModuleLoader) -> ResolvedModule>):Void {
		beforePublish = hook == null ? null : {invoke: hook};
	}

	/**
		Run the optional request-owned preparation step before a module becomes visible to typing.

		A preparer may replace parsed declarations, for example after a compiler extension adds
		members, but it must preserve the module's logical identity. The loader itself remains
		unaware of macro or target semantics.
	**/
	function prepareResolvedModule(module:ResolvedModule):ResolvedModule {
		if (prepareModule == null)
			return module;
		final prepared = prepareModule.invoke(module);
		if (prepared == null)
			throw "module preparation returned no module for " + ResolvedModule.getModulePath(module);
		final originalPath = ResolvedModule.getModulePath(module);
		if (ResolvedModule.getModulePath(prepared) != originalPath)
			throw "module preparation changed the module path from " + originalPath + " to " + ResolvedModule.getModulePath(prepared);
		if (ResolvedModule.getFilePath(prepared) != ResolvedModule.getFilePath(module))
			throw "module preparation changed the source file for " + originalPath;
		return prepared;
	}

	inline function invokeOnMissingType(mp:String):Bool {
		return onMissingType == null ? false : onMissingType.invoke(mp);
	}

	/** Register prepared roots, then finish their signatures before body typing starts. */
	/** Whether `modulePath` has already been loaded or marked resolved on this loader. */
	public function hasResolvedModule(modulePath:Null<String>):Bool
		return modulePath != null && modulePath.length > 0 && visited.exists(modulePath);

	public function markResolvedAlready(resolved:Array<ResolvedModule>):Void {
		if (resolved == null)
			return;
		index.registerResolvedModules(resolved);
		for (m in resolved) {
			final mp = ResolvedModule.getModulePath(m);
			if (mp != null && mp.length > 0)
				visited.set(mp, true);
			visitedSourceFiles.set(CompilerSourceResolver.sourceFileKey(ResolvedModule.getFilePath(m)), true);
		}
		for (module in resolved)
			prepareSignatureDependencies(module);
	}

	/**
		Register macro-defined modules (`Context.defineModule` / `Context.defineType`), enqueue them
		for `drainNewModules()` so compilation drivers always type and emit them, and complete
		their signatures (including any inherited `@:autoBuild` / `@:build` macros).
	**/
	public function registerDefinedModules(defined:Array<ResolvedModule>):Void {
		if (defined == null || defined.length == 0)
			return;
		final newlyAdded = new Array<ResolvedModule>();
		for (m in defined) {
			if (m == null)
				continue;
			final mp = ResolvedModule.getModulePath(m);
			if (mp != null && mp.length > 0 && visited.exists(mp)) {
				// `MacroTypeServices.syncPendingDefinedModules` may have already marked `mp`
				// resolved via `markResolvedAlready` when a macro called `Context.getType` right
				// after `Context.defineModule`; still enqueue the effective registered module into
				// `pending` so compilation drivers drain, type, and emit it.
				final registered = index != null ? index.getRegisteredModule(mp) : null;
				final effective = registered != null ? registered : m;
				var inPending = false;
				for (existing in pending)
					if (ResolvedModule.getModulePath(existing) == mp) {
						inPending = true;
						break;
					}
				if (!inPending)
					pending.push(effective);
				continue;
			}
			newlyAdded.push(m);
		}
		if (newlyAdded.length == 0)
			return;
		index.registerResolvedModules(newlyAdded);
		for (m in newlyAdded) {
			final mp = ResolvedModule.getModulePath(m);
			if (mp != null && mp.length > 0)
				visited.set(mp, true);
			visitedSourceFiles.set(CompilerSourceResolver.sourceFileKey(ResolvedModule.getFilePath(m)), true);
			pending.push(m);
		}
		for (module in newlyAdded)
			prepareSignatureDependencies(module);
	}

	/**
		Load declaration-only dependencies through ordinary contextual lookup.

		Discover headers breadth first in declaration order. This preserves request
		preparation order while ordinary class cycles see only header identities.
		Publish signatures after every reachable declaration header is available.

		Body typing also calls this for lookup candidates that supplied no selected
		declaration. Their headers can be queued without any completed signatures.
	**/
	public function prepareSignatureDependencies(module:ResolvedModule):Void {
		if (index == null)
			return;
		final modulePath = ResolvedModule.getModulePath(module);
		if (signatureStates.exists(modulePath)) {
			switch (signatureStates.get(modulePath)) {
				case Preparing | Ready:
					return;
				case Failed:
					throw "signature preparation previously failed for " + modulePath;
			}
		}
		final work = [module];
		final queued = new haxe.ds.StringMap<Bool>();
		final waveOwned = new haxe.ds.StringMap<Bool>();
		final directSignatureDeps = new haxe.ds.StringMap<Array<String>>();
		queued.set(modulePath, true);
		function failPreparation():Void {
			for (entry in work)
				if (waveOwned.exists(entry.modulePath) && signatureStates.get(entry.modulePath) == Preparing)
					signatureStates.set(entry.modulePath, Failed);
		}
		var ordered = work;
		try {
			var cursor = 0;
			while (cursor < work.length) {
				final current = work[cursor++];
				final currentState = signatureStates.get(current.modulePath);
				if (currentState == Ready)
					continue;
				if (currentState == Failed)
					throw "signature preparation previously failed for " + current.modulePath;
				if (currentState == Preparing && !waveOwned.exists(current.modulePath))
					continue;
				signatureStates.set(current.modulePath, Preparing);
				waveOwned.set(current.modulePath, true);
				final declaration = current.parsed.getDecl();
				final context:TyTypeResolutionContext = {
					packagePath: HxModuleDecl.getPackagePath(declaration),
					modulePath: current.modulePath,
					directives: HxModuleDecl.getDirectives(declaration),
					filePath: current.filePath,
					position: HxPos.unknown(),
					parameters: []
				};
				final typesMacroBody = macroContext != null && macroContext.typesMacroBodies(current.modulePath, current.filePath);
				final depPaths = new Array<String>();
				for (path in TySignatureDependencies.declared(declaration, current.filePath, typesMacroBody)) {
					final dependency = declarationHeadersAvailable(path, context);
					if (dependency == null)
						continue;
					final depModulePath = dependency.getModulePath();
					final depState = signatureStates.get(depModulePath);
					if (depState == Failed)
						throw "signature preparation previously failed for " + depModulePath;
					if (depState == Ready)
						continue;
					// Never pull an outer wave's already-`Preparing` module into a re-entrant inner
					// wave (for example when a `@:build` macro calls `Context.getType` on a helper
					// that references the class currently being built).
					if (depState == Preparing && !waveOwned.exists(depModulePath))
						continue;
					if (depModulePath != current.modulePath && depPaths.indexOf(depModulePath) < 0)
						depPaths.push(depModulePath);
					if (queued.exists(depModulePath))
						continue;
					final owner = index.getRegisteredModule(depModulePath);
					if (owner != null) {
						queued.set(owner.modulePath, true);
						work.push(owner);
					}
				}
				directSignatureDeps.set(current.modulePath, depPaths);
			}
			ordered = orderSignatureWave(work, directSignatureDeps);
			for (entryIndex in 0...ordered.length) {
				final entry = ordered[entryIndex];
				if (signatureStates.get(entry.modulePath) == Ready || !waveOwned.exists(entry.modulePath))
					continue;
				ordered[entryIndex] = publishWaveEntry(entry);
			}
		} catch (error:TyperError) {
			failPreparation();
			throw error;
		} catch (error:String) {
			failPreparation();
			throw error;
		} catch (error:haxe.Exception) {
			failPreparation();
			throw error;
		}
		// Body-only link dependencies are independent of the now-final signatures.
		if (expandDependencies)
			for (entry in ordered) {
				final currentEntry = index.getRegisteredModule(entry.modulePath);
				if (currentEntry != null && pending.indexOf(currentEntry) >= 0) {
					final depSource = TyMacroTargetView.sourceForImplicitDependencies(currentEntry.parsed, macroContext, currentEntry.modulePath);
					for (dependency in depsForParsedModule(depSource, currentEntry.parsed.getDecl(),
						moduleDefines(currentEntry.modulePath, currentEntry.filePath)))
						if (resolveModuleFile(dependency) != null)
							loadModuleByPath(dependency);
				}
			}
	}

	function publishWaveEntry(entry:ResolvedModule):ResolvedModule {
		final mp = entry.modulePath;
		if (signatureStates.get(mp) == Ready || publishingModules.exists(mp))
			return entry;
		publishingModules.set(mp, true);
		try {
			var current = entry;
			if (beforePublish != null) {
				final updated = invokeBeforePublish(current);
				if (updated != current) {
					index.replaceBuiltModule(updated);
					replacePendingModule(mp, updated);
					current = updated;
					prepareGeneratedSignatureDependencies(current);
				}
			}
			index.publishResolvedModule(current, macroContext);
			signatureStates.set(mp, Ready);
			publishingModules.remove(mp);
			return current;
		} catch (error:TyperError) {
			publishingModules.remove(mp);
			throw error;
		} catch (error:String) {
			publishingModules.remove(mp);
			throw error;
		} catch (error:haxe.Exception) {
			publishingModules.remove(mp);
			throw error;
		}
	}

	function publishPreparingModuleNow(owner:ResolvedModule, ?visited:haxe.ds.StringMap<Bool>):Void {
		if (owner == null)
			return;
		final mp = owner.modulePath;
		if (signatureStates.get(mp) != Preparing || publishingModules.exists(mp))
			return;
		final seen = visited == null ? new haxe.ds.StringMap<Bool>() : visited;
		if (seen.exists(mp))
			return;
		seen.set(mp, true);
		final decl = owner.parsed.getDecl();
		final context:TyTypeResolutionContext = {
			packagePath: HxModuleDecl.getPackagePath(decl),
			modulePath: mp,
			directives: HxModuleDecl.getDirectives(decl),
			filePath: owner.filePath,
			position: HxPos.unknown(),
			parameters: []
		};
		for (classDecl in HxModuleDecl.getClasses(decl)) {
			final parentHints = new Array<String>();
			final extendsPath = HxClassDecl.getExtendsPath(classDecl);
			if (extendsPath != null && StringTools.trim(extendsPath).length > 0)
				parentHints.push(extendsPath);
			for (path in HxClassDecl.getImplementsPaths(classDecl))
				parentHints.push(path);
			for (path in HxClassDecl.getInterfaceExtendsPaths(classDecl))
				parentHints.push(path);
			for (hint in parentHints) {
				final parentModule = resolveInheritanceParentModulePath(hint, context);
				if (parentModule == null || parentModule == mp)
					continue;
				if (signatureStates.get(parentModule) == Preparing && !publishingModules.exists(parentModule)) {
					final parentOwner = index.getRegisteredModule(parentModule);
					if (parentOwner != null)
						publishPreparingModuleNow(parentOwner, seen);
				}
			}
		}
		publishWaveEntry(owner);
	}

	function invokeBeforePublish(module:ResolvedModule):ResolvedModule {
		final updated = beforePublish.invoke(module, index, this);
		if (updated == null)
			throw "before-publish hook returned no module for " + ResolvedModule.getModulePath(module);
		final originalPath = ResolvedModule.getModulePath(module);
		if (ResolvedModule.getModulePath(updated) != originalPath)
			throw "before-publish hook changed the module path from " + originalPath + " to " + ResolvedModule.getModulePath(updated);
		if (ResolvedModule.getFilePath(updated) != ResolvedModule.getFilePath(module))
			throw "before-publish hook changed the source file for " + originalPath;
		return updated;
	}

	function replacePendingModule(modulePath:String, updated:ResolvedModule):Void {
		for (i in 0...pending.length)
			if (ResolvedModule.getModulePath(pending[i]) == modulePath)
				pending[i] = updated;
	}

	/**
		After `beforePublish` rewrites a module, discover and prepare any newly introduced signature
		dependencies (such as return or field types generated by a build macro) before final signature
		publication runs on `entry`.

		Already-`Preparing` modules stay guarded against recursion so cyclic references cannot loop.
	**/
	public function prepareGeneratedSignatureDependencies(entry:ResolvedModule):Void {
		final declaration = entry.parsed.getDecl();
		final context:TyTypeResolutionContext = {
			packagePath: HxModuleDecl.getPackagePath(declaration),
			modulePath: entry.modulePath,
			directives: HxModuleDecl.getDirectives(declaration),
			filePath: entry.filePath,
			position: HxPos.unknown(),
			parameters: []
		};
		final typesMacroBody = macroContext != null && macroContext.typesMacroBodies(entry.modulePath, entry.filePath);
		for (path in TySignatureDependencies.declared(declaration, entry.filePath, typesMacroBody)) {
			final dependency = declarationHeadersAvailable(path, context);
			if (dependency == null)
				continue;
			final depModulePath = dependency.getModulePath();
			if (depModulePath == entry.modulePath)
				continue;
			final state = signatureStates.get(depModulePath);
			if (state == Failed)
				throw "signature preparation previously failed for " + depModulePath;
			if (state == Preparing || state == Ready)
				continue;
			final owner = index.getRegisteredModule(depModulePath);
			if (owner != null)
				prepareSignatureDependencies(owner);
		}
	}

	/**
		Order one signature-preparation wave so inheritance parents (`extends`, `implements`,
		`interfaceExtends`) always publish before children, and other signature dependencies publish
		before dependents whenever acyclic.

		Cycles break deterministically in discovery order (inheritance priority first, then lowest
		unemitted dependency count, then discovery index).
	**/
	function orderSignatureWave(work:Array<ResolvedModule>, directSignatureDeps:haxe.ds.StringMap<Array<String>>):Array<ResolvedModule> {
		final count = work.length;
		if (count <= 1)
			return work.copy();
		final indexByPath = new haxe.ds.StringMap<Int>();
		for (i in 0...count)
			indexByPath.set(work[i].modulePath, i);

		final primaryChildren = new Array<Array<Int>>();
		final depChildren = new Array<Array<Int>>();
		final primaryInDegree = new Array<Int>();
		final depInDegree = new Array<Int>();
		for (_ in 0...count) {
			primaryChildren.push([]);
			depChildren.push([]);
			primaryInDegree.push(0);
			depInDegree.push(0);
		}

		function addEdge(children:Array<Array<Int>>, inDegree:Array<Int>, parentIdx:Int, childIdx:Int):Void {
			if (parentIdx == childIdx)
				return;
			if (children[parentIdx].indexOf(childIdx) >= 0)
				return;
			children[parentIdx].push(childIdx);
			inDegree[childIdx] += 1;
		}

		for (i in 0...count) {
			final entry = work[i];
			final decl = entry.parsed.getDecl();
			final context:TyTypeResolutionContext = {
				packagePath: HxModuleDecl.getPackagePath(decl),
				modulePath: entry.modulePath,
				directives: HxModuleDecl.getDirectives(decl),
				filePath: entry.filePath,
				position: HxPos.unknown(),
				parameters: []
			};
			for (classDecl in HxModuleDecl.getClasses(decl)) {
				final parentHints = new Array<String>();
				final extendsPath = HxClassDecl.getExtendsPath(classDecl);
				if (extendsPath != null && StringTools.trim(extendsPath).length > 0)
					parentHints.push(extendsPath);
				for (path in HxClassDecl.getImplementsPaths(classDecl))
					parentHints.push(path);
				for (path in HxClassDecl.getInterfaceExtendsPaths(classDecl))
					parentHints.push(path);
				for (hint in parentHints) {
					final parentModule = resolveInheritanceParentModulePath(hint, context);
					if (parentModule == null || !indexByPath.exists(parentModule))
						continue;
					final parentIdx = indexByPath.get(parentModule);
					addEdge(primaryChildren, primaryInDegree, parentIdx, i);
					addEdge(depChildren, depInDegree, parentIdx, i);
				}
			}
			final sigDeps = directSignatureDeps.get(entry.modulePath);
			if (sigDeps != null) {
				for (depModule in sigDeps) {
					if (!indexByPath.exists(depModule))
						continue;
					addEdge(depChildren, depInDegree, indexByPath.get(depModule), i);
				}
			}
		}

		// Compute SCCs of `depChildren` (iterative Tarjan) so cyclic source SCCs such as
		// `{Array, ArrayIterator, ArrayKeyValueIterator}` always publish before downstream
		// dependents (`Parent`, `Child`) that are outside the cycle.
		final disc = [for (_ in 0...count) -1];
		final low = [for (_ in 0...count) 0];
		final onStack = [for (_ in 0...count) false];
		final compOf = [for (_ in 0...count) -1];
		final tarjanStack = new Array<Int>();
		final framesNode = new Array<Int>();
		final framesEdge = new Array<Int>();
		final compNodes = new Array<Array<Int>>();
		final compMinIndex = new Array<Int>();
		var nextDisc = 0;
		for (start in 0...count) {
			if (disc[start] >= 0)
				continue;
			disc[start] = nextDisc;
			low[start] = nextDisc;
			nextDisc += 1;
			tarjanStack.push(start);
			onStack[start] = true;
			framesNode.push(start);
			framesEdge.push(0);
			while (framesNode.length > 0) {
				final top = framesNode.length - 1;
				final v = framesNode[top];
				final edgeIdx = framesEdge[top];
				final neighbors = depChildren[v];
				if (edgeIdx < neighbors.length) {
					framesEdge[top] = edgeIdx + 1;
					final w = neighbors[edgeIdx];
					if (disc[w] < 0) {
						disc[w] = nextDisc;
						low[w] = nextDisc;
						nextDisc += 1;
						tarjanStack.push(w);
						onStack[w] = true;
						framesNode.push(w);
						framesEdge.push(0);
					} else if (onStack[w] && disc[w] < low[v]) {
						low[v] = disc[w];
					}
				} else {
					framesNode.pop();
					framesEdge.pop();
					if (framesNode.length > 0) {
						final parent = framesNode[framesNode.length - 1];
						if (low[v] < low[parent])
							low[parent] = low[v];
					}
					if (low[v] == disc[v]) {
						final compId = compNodes.length;
						final members = new Array<Int>();
						var minIdx = count;
						while (true) {
							final w = tarjanStack.pop();
							onStack[w] = false;
							compOf[w] = compId;
							members.push(w);
							if (w < minIdx)
								minIdx = w;
							if (w == v)
								break;
						}
						members.sort((left, right) -> left - right);
						compNodes.push(members);
						compMinIndex.push(minIdx);
					}
				}
			}
		}

		final compCount = compNodes.length;
		final compChildren = [for (_ in 0...compCount) new Array<Int>()];
		final compInDegree = [for (_ in 0...compCount) 0];
		final compEmitted = [for (_ in 0...compCount) false];
		for (u in 0...count) {
			final cu = compOf[u];
			for (v in depChildren[u]) {
				final cv = compOf[v];
				if (cu != cv && compChildren[cu].indexOf(cv) < 0) {
					compChildren[cu].push(cv);
					compInDegree[cv] += 1;
				}
			}
		}

		final emitted = [for (_ in 0...count) false];
		final ordered = new Array<ResolvedModule>();
		for (_ in 0...compCount) {
			var chosenComp = -1;
			var bestMinIdx = count;
			for (c in 0...compCount) {
				if (!compEmitted[c] && compInDegree[c] == 0 && (chosenComp < 0 || compMinIndex[c] < bestMinIdx)) {
					chosenComp = c;
					bestMinIdx = compMinIndex[c];
				}
			}
			if (chosenComp < 0) {
				for (c in 0...compCount) {
					if (!compEmitted[c]) {
						chosenComp = c;
						break;
					}
				}
			}
			compEmitted[chosenComp] = true;
			final members = compNodes[chosenComp];
			for (_ in 0...members.length) {
				var chosen = -1;
				// Tier 1: no unemitted inheritance parents and no unemitted signature dependencies.
				for (i in members) {
					if (!emitted[i] && primaryInDegree[i] == 0 && depInDegree[i] == 0) {
						chosen = i;
						break;
					}
				}
				// Tier 2: break non-inheritance signature cycles within this SCC while keeping inheritance parents first.
				if (chosen < 0) {
					var bestDep = -1;
					for (i in members) {
						if (!emitted[i] && primaryInDegree[i] == 0) {
							if (chosen < 0 || depInDegree[i] < bestDep) {
								chosen = i;
								bestDep = depInDegree[i];
							}
						}
					}
				}
				// Tier 3: break illegal inheritance cycles within this SCC deterministically in discovery order.
				if (chosen < 0) {
					for (i in members) {
						if (!emitted[i]) {
							chosen = i;
							break;
						}
					}
				}
				emitted[chosen] = true;
				ordered.push(work[chosen]);
				for (child in primaryChildren[chosen])
					primaryInDegree[child] -= 1;
				for (child in depChildren[chosen])
					depInDegree[child] -= 1;
			}
			for (nextComp in compChildren[chosenComp])
				compInDegree[nextComp] -= 1;
		}
		return ordered;
	}

	function resolveInheritanceParentModulePath(hint:String, context:TyTypeResolutionContext):Null<String> {
		if (hint == null || StringTools.trim(hint).length == 0)
			return null;
		final parsedType = TyType.fromHintText(hint);
		if (parsedType == null || !parsedType.isUnresolved())
			return null;
		final declaration = index.resolveTypeDeclaration(parsedType.getUnresolvedPath(), context);
		if (declaration == null)
			return null;
		return switch (declaration.getKind()) {
			case Nominal(_):
				declaration.getModulePath();
			case Alias(_):
				final targetModule = try {
					final resolved = index.resolveTypeUse(parsedType, context).getType();
					final identity = TyAliasExpansion.revealNonNullable(resolved).getNominalIdentity();
					final targetDecl = identity == null ? null : index.getTypeDeclaration(identity.getCanonicalName());
					targetDecl == null ? declaration.getModulePath() : targetDecl.getModulePath();
				} catch (_:TyperError) {
					declaration.getModulePath();
				} catch (_:String) {
					declaration.getModulePath();
				};
				targetModule;
		};
	}

	/** Load aliases and nominal declarations through the same contextual search. */
	override public function ensureDeclarationAvailable(path:String, context:TyTypeResolutionContext):Null<TyTypeDeclaration> {
		final declaration = declarationHeadersAvailable(path, context);
		if (declaration != null) {
			final owner = index.getRegisteredModule(declaration.getModulePath());
			if (owner != null)
				prepareSignatureDependencies(owner);
		}
		return declaration;
	}

	/**
		Ensure canonical nominal type `canonicalName` (top-level stdlib type, packaged type, or
		module sub-type) is loaded and published into `index`, including when its owning module is
		already queued (`Preparing`) in an outer signature-preparation wave and not currently inside
		its own `beforePublish` hook.
	**/
	public function ensureNominalAvailable(canonicalName:String):Null<TyNominalInfo> {
		if (index == null || canonicalName == null)
			return null;
		final raw = StringTools.trim(canonicalName);
		if (raw.length == 0)
			return null;
		final existing = index.getByFullName(raw);
		if (existing != null)
			return existing;
		var declaration = index.getTypeDeclaration(raw);
		if (declaration == null) {
			final rootContext:TyTypeResolutionContext = {
				packagePath: "",
				modulePath: "",
				directives: [],
				filePath: "<nominal lookup>",
				position: HxPos.unknown(),
				parameters: []
			};
			// Root-qualify (`std.<canonical>`) so active package/import scope cannot shadow a
			// canonical nominal identity. `loadModuleHeadersByPath` still registers private
			// secondary types into `typeDeclarations` even when `resolve` filters by visibility.
			declaration = declarationHeadersAvailable("std." + raw, rootContext);
			if (declaration == null)
				declaration = index.getTypeDeclaration(raw);
			if (declaration == null && raw.indexOf(".") >= 0) {
				final segments = raw.split(".");
				if (segments.length >= 2 && segments[segments.length - 1] == segments[segments.length - 2]) {
					final shortened = segments.slice(0, segments.length - 1).join(".");
					declaration = declarationHeadersAvailable("std." + shortened, rootContext);
					if (declaration == null)
						declaration = index.getTypeDeclaration(shortened);
				}
			}
		}
		if (declaration == null)
			return index.getByFullName(raw);
		final ownerModulePath = declaration.getModulePath();
		final owner = index.getRegisteredModule(ownerModulePath);
		if (owner != null) {
			final state = signatureStates.get(ownerModulePath);
			if (state == Preparing) {
				if (!publishingModules.exists(ownerModulePath))
					publishPreparingModuleNow(owner);
			} else {
				prepareSignatureDependencies(owner);
			}
		}
		return index.getByFullName(raw);
	}

	/**
		Load one module by its exact module path and prepare its declaration dependencies
		and signatures. Returns true when `modulePath` names a loaded module; secondary-type
		fallbacks still prepare their owning module so a subsequent declaration lookup finds
		ready targets without treating the subtype path as a module.
	**/
	override public function ensureModuleAvailable(modulePath:String):Bool {
		if (modulePath == null)
			return false;
		final raw = StringTools.trim(modulePath);
		if (raw.length == 0)
			return false;
		var module = loadModuleHeadersByPath(raw, true);
		if (module == null && index != null)
			module = index.getRegisteredModule(raw);
		if (module == null)
			return false;
		prepareSignatureDependencies(module);
		return ResolvedModule.getModulePath(module) == raw;
	}

	/** Discover source headers without recursively publishing another module's signatures. */
	function declarationHeadersAvailable(path:String, context:TyTypeResolutionContext):Null<TyTypeDeclaration> {
		var hit = index.resolveTypeDeclaration(path, context, module -> {
			loadModuleHeadersByPath(module, true);
		});
		if (hit != null)
			return hit;
		final candidates = candidateModulePaths(path, context.packagePath, context.directives);
		if (onMissingType != null)
			for (candidate in candidates) {
				if (typeNotFoundTried.exists(candidate))
					continue;
				typeNotFoundTried.set(candidate, true);
				if (invokeOnMissingType(candidate)) {
					loadModuleHeadersByPath(candidate, true);
					hit = index.resolveTypeDeclaration(path, context);
					if (hit != null)
						return hit;
				}
			}
		return null;
	}

	override public function hasDefine(name:String):Bool
		return defines.exists(name);

	override public function isNoEmit():Bool
		return noEmit;

	override public function isMacroModule(modulePath:String, filePath:String):Bool
		return macroContext.isMacroModule(modulePath, filePath);

	override public function typesMacroBodies(modulePath:String, filePath:String):Bool
		return macroContext.typesMacroBodies(modulePath, filePath);

	/**
		Whether the class path includes the standard library (it can find
		`StdTypes`). Asked once per loader, because each module query is also
		recorded as a dependency observation.
	**/
	override public function hasStandardLibrary():Bool {
		if (standardLibrary == null)
			standardLibrary = hasModuleSource("StdTypes");
		return standardLibrary;
	}

	var standardLibrary:Null<Bool> = null;

	/**
		Record that this request runs `--macro` initializers (its own or a
		library's). Such a macro can define a type or attach build metadata, and
		those declarations do not reach this typer's index yet, so a missing name
		proves nothing for the whole request.
	**/
	public function noteInitializationMacros():Void
		initializationMacros = true;

	var initializationMacros = false;

	/** See `LazyTypeLoader.declarationsAreComplete`. */
	override public function declarationsAreComplete():Bool
		return !initializationMacros && hasStandardLibrary();

	/**
		Whether a module source exists on the class path. A module can exist
		without a type of its own name, for example `StdTypes`, or define no type
		under the current defines, as `haxe.http.HttpJs` does outside JS.
		Upstream accepts an import of such a module.
	**/
	override public function hasModuleSource(modulePath:String):Bool
		return sourceProvider.resolveModuleFile(classPaths, modulePath) != null;

	public function drainNewModules():Array<ResolvedModule> {
		if (pending.length == 0)
			return [];
		final out = pending.copy();
		pending.resize(0);
		return out;
	}

	/**
		Carry another loader's record of missing-type hooks already attempted.

		A request may replace its loader after a source rewrite. The hooks are
		request-level effects (a macro may define the missing module once), so the
		replacement must not ask them again for the same candidate paths.
	**/
	public function inheritTypeNotFoundAttempts(previous:ModuleLoader):Void {
		if (previous == null)
			return;
		for (candidate in previous.typeNotFoundTried.keys())
			typeNotFoundTried.set(candidate, true);
	}

	/** Snapshot missing-type hook attempts before a potentially discarded macro round runs. */
	public function snapshotTypeNotFoundAttempts():Array<String> {
		final out = new Array<String>();
		for (candidate in typeNotFoundTried.keys())
			out.push(candidate);
		return out;
	}

	/** Restore a previously captured snapshot of missing-type hook attempts. */
	public function restoreTypeNotFoundAttempts(attempts:Array<String>):Void {
		typeNotFoundTried.clear();
		if (attempts == null)
			return;
		for (candidate in attempts)
			typeNotFoundTried.set(candidate, true);
	}

	/**
		Ensure that a type path can be resolved against the shared `TyperIndex`, loading a module
		on-demand if needed.

		Returns the resolved nominal semantic surface or `null` if it still cannot be resolved.
	**/
	override public function ensureTypeAvailable(typePath:String, packagePath:String, directives:Array<HxModuleDirective>,
			?resolvedDirectives:Array<TyModuleDirective>):Null<TyNominalInfo> {
		if (typePath == null)
			return null;
		final raw = StringTools.trim(typePath);
		if (raw.length == 0)
			return null;
		final context:TyTypeResolutionContext = {
			packagePath: packagePath == null ? "" : packagePath,
			modulePath: "",
			directives: directives == null ? [] : directives,
			filePath: "<type lookup>",
			position: HxPos.unknown(),
			parameters: []
		};
		if (ensureDeclarationAvailable(raw, context) == null)
			return null;
		return index.resolveNominalProvider(raw, context);
	}

	function candidateModulePaths(typePath:String, packagePath:String, directives:Array<HxModuleDirective>,
			?resolvedDirectives:Array<TyModuleDirective>):Array<String> {
		final out = new Array<String>();
		final raw = typePath == null ? "" : StringTools.trim(typePath);
		if (raw.length == 0)
			return out;
		final rootPath = TyTypeDeclarationCatalog.rootQualifiedPath(raw);
		if (rootPath != null)
			return [rootPath];

		// Fully-qualified candidate first.
		if (raw.indexOf(".") >= 0)
			out.push(raw);

		// Imported candidates (match by last segment).
		if (resolvedDirectives != null) {
			for (offset in 0...resolvedDirectives.length) {
				final directive = resolvedDirectives[resolvedDirectives.length - 1 - offset];
				final source = directive.getSource();
				switch (directive.getKind()) {
					case TypeImport:
						if (HxModuleDirective.getImportedLocalName(source) == raw)
							out.push(HxModuleDirective.getPath(source));
						if (HxModuleDirective.getKind(source).match(ImportNormal) && index != null)
							for (provider in directive.getProviders()) {
								final providerInfo = index.getByFullName(provider.getCanonicalName());
								if (providerInfo != null && providerInfo.getShortName() == raw)
									out.push(providerInfo.getModulePath());
							}
					case PackageWildcardImport:
						out.push(HxModuleDirective.getPath(source) + "." + raw);
					case StaticMemberImport(_) | StaticWildcardImport | UsingType | Unresolved:
				}
			}
		} else if (directives != null) {
			for (offset in 0...directives.length) {
				final directive = directives[directives.length - 1 - offset];
				switch (HxModuleDirective.getKind(directive)) {
					case ImportNormal:
						if (HxModuleDirective.getImportedLocalName(directive) == raw)
							out.push(HxModuleDirective.getPath(directive));
						final importPath = HxModuleDirective.getPath(directive);
						// Loading this module can reveal a secondary declaration even
						// when no same-named main type exists yet.
						out.push(importPath);
					case ImportAlias(_):
						if (HxModuleDirective.getImportedLocalName(directive) == raw)
							out.push(HxModuleDirective.getPath(directive));
					case ImportAll:
						final importPath = HxModuleDirective.getPath(directive);
						// An exact type wildcard exposes static members only. When
						// the provider is already known, do not turn a secondary type
						// in the same module into a package-style import.
						if (index == null || index.getByFullName(importPath) == null)
							out.push(importPath + "." + raw);
					case Using:
				}
			}
		}

		// Same-package / parent-package candidates.
		//
		// Why
		// - Upstream resolves unqualified type names by searching the current package and then
		//   walking up parent packages, then root. This means code in `a.b` can refer to `Util`
		//   and have it resolve to `a.Util` or root `Util` without an explicit import, as long
		//   as that module exists.
		//
		// Example
		// - `package runci.targets; ... Linux.requireAptPackages(...)` resolves to `runci.Linux`
		//   even without `import runci.Linux;`.
		final pkg = packagePath == null ? "" : StringTools.trim(packagePath);
		if (pkg.length > 0 && raw.indexOf(".") == -1) {
			var cur = pkg;
			while (true) {
				out.push(cur + "." + raw);
				final lastDot = cur.lastIndexOf(".");
				if (lastDot < 0)
					break;
				cur = cur.substr(0, lastDot);
			}
			out.push(raw);
		}

		// Root-package candidate.
		//
		// Why
		// - In the default package (`packagePath == ""`), unqualified type references like
		//   `Macro.getCases(...)` must still resolve lazily to `Macro.hx`.
		// - Without this candidate, `ensureTypeAvailable("Macro", "", imports)` has no module
		//   path to try, so Stage3 emit can fail later with `Unbound module Macro`.
		if (pkg.length == 0 && raw.indexOf(".") == -1) {
			out.push(raw);
		}

		// Dedupe while preserving order.
		final seen = new haxe.ds.StringMap<Bool>();
		final uniq = new Array<String>();
		for (m in out) {
			if (m == null || m.length == 0)
				continue;
			if (seen.exists(m))
				continue;
			seen.set(m, true);
			uniq.push(m);
		}
		return uniq;
	}

	/** The defines one module's source is filtered with; `MacroCompilationContext` owns the macro rule. */
	inline function moduleDefines(modulePath:String, filePath:String):haxe.ds.StringMap<String> {
		return macroContext.definesFor(modulePath, filePath, defines);
	}

	/** Complete one source module after its declaration headers have been discovered. */
	function loadModuleByPath(modulePath:String):Void {
		final module = loadModuleHeadersByPath(modulePath);
		if (module != null)
			prepareSignatureDependencies(module);
	}

	/**
		Load one module's headers. When `demanded` (typing asked for this module), a parse
		failure of its source is thrown as a compile error; otherwise the module is skipped.
	**/
	function loadModuleHeadersByPath(modulePath:String, demanded = false):Null<ResolvedModule> {
		if (modulePath == null || modulePath.length == 0)
			return null;
		if (visited.exists(modulePath))
			return index.getRegisteredModule(modulePath);
		final trace = Sys.getEnv("HXHX_TRACE_MODULE_LOADER") == "1";

		final resolution = sourceProvider.resolveModule(classPaths, modulePath);
		final filePath = resolution.filePath;
		if (filePath == null) {
			if (trace)
				Sys.println("loader_load miss module=" + modulePath);
			return null;
		}
		// Resolve every new lookup before checking the source. Its observation must
		// still record whether a direct file shadows a secondary-type fallback.
		final selectedFileKey = CompilerSourceResolver.sourceFileKey(filePath);
		final failure = parseFailures.get(selectedFileKey);
		if (failure != null) {
			if (demanded)
				throw failure;
			return null;
		}
		if (visitedSourceFiles.exists(selectedFileKey)) {
			visited.set(modulePath, true);
			return null;
		}

		final source = sourceProvider.readSource(filePath);
		if (source == null) {
			if (trace)
				Sys.println("loader_load read_failed module=" + modulePath + " file=" + filePath);
			return null;
		}
		visited.set(modulePath, true);

		final effectiveDefines = moduleDefines(modulePath, filePath);
		final conditional = HxConditionalCompilation.filterSourceObserved(source, effectiveDefines);
		final filtered = conditional.getFilteredSource();
		var parseError:Null<String> = null;
		final parsed = try {
			sourceProvider.parseFilteredSource({originalSource: source, filteredSource: filtered, filePath: filePath});
		} catch (error:HxParseError) {
			parseError = error.message + " (" + error.pos.toString() + ")";
			null;
		} catch (error:String) {
			parseError = error;
			null;
		}
		if (parsed == null) {
			if (trace)
				Sys.println("loader_load parse_failed module=" + modulePath + " file=" + filePath);
			// The eager resolver reports the same failure as `parse_failed <file>: <message>`.
			final failure = "parse_failed " + filePath + ": " + (parseError == null ? "the parser returned no module" : parseError);
			parseFailures.set(selectedFileKey, failure);
			// A later lookup of this module must reach the recorded failure.
			visited.remove(modulePath);
			if (demanded)
				throw failure;
			return null;
		}

		// Match eager resolution: declarations belong to the source module, while
		// the origin retains the exact lookup that selected that source.
		final packagePath = HxModuleDecl.getPackagePath(parsed.getDecl());
		final moduleName = haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(filePath));
		final canonicalModulePath = packagePath == null || packagePath.length == 0 ? moduleName : packagePath + "." + moduleName;
		visited.set(canonicalModulePath, true);
		visitedSourceFiles.set(selectedFileKey, true);
		final parsedModule = new ResolvedModule(canonicalModulePath, filePath, parsed, resolution.toOrigin(modulePath), conditional.getObservation());
		final rm = prepareResolvedModule(parsedModule);
		pending.push(rm);
		if (trace)
			Sys.println("loader_load ok module=" + modulePath + " file=" + filePath);

		if (index != null)
			index.registerResolvedModules([rm]);
		return rm;
	}

	static function implicitQualifiedTypeDeps(source:String, ?defines:haxe.ds.StringMap<String>):Array<String> {
		return HxImplicitDependencies.qualifiedTypePaths(source, defines);
	}

	function depsForParsedModule(filteredSource:String, decl:HxModuleDecl, ?defines:haxe.ds.StringMap<String>):Array<String> {
		final out = new Array<String>();
		final seen = new haxe.ds.StringMap<Bool>();

		inline function push(dep:String):Void {
			if (dep == null || dep.length == 0)
				return;
			if (seen.exists(dep))
				return;
			seen.set(dep, true);
			out.push(dep);
		}

		final modulePkg = HxModuleDecl.getPackagePath(decl);
		for (directive in HxModuleDecl.getDirectives(decl)) {
			final imp = HxModuleDirective.getPath(directive);
			if (imp.length == 0)
				continue;

			final resolvedImp = {
				final existsDirect = resolveModuleFile(imp) != null;
				if (existsDirect)
					imp
				else {
					final dot = imp.indexOf(".");
					final head = dot == -1 ? imp : imp.substr(0, dot);
					final head0 = head.length == 0 ? 0 : head.charCodeAt(0);
					final headIsUpper = head0 >= "A".code && head0 <= "Z".code;
					if (headIsUpper && modulePkg != null && modulePkg.length > 0 && !StringTools.startsWith(imp, modulePkg + "."))
						modulePkg + "." + imp
					else
						imp;
				}
			}

			if (HxModuleDirective.getKind(directive).match(ImportAll)) {
				if (resolveModuleFile(resolvedImp) != null)
					push(resolvedImp);
				continue;
			}

			push(resolvedImp);
		}

		for (dep in implicitQualifiedTypeDeps(filteredSource, defines))
			push(dep);
		return out;
	}

	function resolveModuleFile(modulePath:String):Null<String> {
		return sourceProvider.resolveModuleFile(classPaths, modulePath);
	}
}
