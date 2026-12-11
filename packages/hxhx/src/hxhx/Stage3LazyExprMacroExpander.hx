package hxhx;

import hxhx.ExprMacroExpander.ExprMacroUnexecutedCall;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroLazyDispatch;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;

/**
	Expand expression macros inside modules discovered lazily during Stage3 typing.

	Why
	- Before typing starts, `Stage3ProjectMacroPlugins.expand` expands expression macros in the
	  initially resolved module graph.
	- During typing (`Stage3Compiler`'s typing worklist and `TyMethodInputPublication.finish`),
	  `ModuleLoader` lazily loads additional modules on demand (for example via `import pack.*;`,
	  no-emit shallow resolution, transitive type references, or `utest` / upstream test suites).
	- Without a post-discovery expansion step, calls such as `Compiler.getDefine("utest_timeout")`
	  or project macros (`HelperMacros.*`) inside those lazily loaded modules would enter
	  `TyperStage.typeResolvedModule` unexpanded.

	What
	- Runs one request-scoped, instance-owned expansion coordinator (zero static mutable state).
	- Given a batch of newly discovered `ResolvedModule`s:
	  1. Ensures each module's signatures are prepared in `typerIndex` via `moduleLoader`.
	  2. Expands expression macros with `ExprMacroExpander.expandResolvedModules` using a
		 non-recording `ProjectMacroCallDispatch` seeded with the declarations already loaded in
		 the session's expression-macro plugin(s). Compiler-evaluated standard-library macros
		 (`StdlibExprMacros`, such as `Compiler.getDefine`) and already-built project macros expand
		 immediately with zero plugin rebuilds.
	  3. Rebinds every rewritten module in place via `typerIndex.rebindExpandedModule`, preserving
		 every `TyNominalInfo`, `TyNominalTypeId`, `TyDeclarationId`, `TyFunSig`,
		 `TyMethodInputState`, and already-typed `TypedModule` without rebuilding `TyperIndex`.
	  4. If any call needs a project macro declaration not yet loaded in this session, builds and
		 loads an incremental additive plugin (`Stage3ProjectMacroPlugins.provideAdditional`, up to
		 `MAX_LAZY_PLUGIN_ROUNDS` rounds per batch) without closing earlier expression-macro or
		 init-macro workers or dropping their registered hooks, then re-expands only the affected
		 modules in the batch.
	  5. Drains any modules loaded by `moduleLoader` or created via `Context.defineModule` /
		 `Context.defineType` during expansion, registers defined modules into `typerIndex` and
		 `moduleLoader`, and repeats until fixpoint.
	  6. Fails closed if any selected project macro (or macro-in-macro call) remained unexecuted.
**/
class Stage3LazyExprMacroExpander {
	/** Maximum incremental additive plugin builds permitted inside a single lazy expansion batch. */
	public static inline final MAX_LAZY_PLUGIN_ROUNDS:Int = 3;

	final typerIndex:TyperIndex;
	final moduleLoader:ModuleLoader;
	final session:Null<MacroRuntimeSession>;
	final allowlist:Array<String>;
	final inputs:Stage3ProjectMacroPluginInputs;
	final output:CompilationRequestOutput;
	final dispatch:Null<Stage3ProjectMacroLazyDispatch>;
	final provideAdditionalOverride:Null<(Array<String>, String) -> Null<String>>;

	var lazyPluginBuildCount:Int = 0;
	var totalExpandedCount:Int = 0;

	public function new(typerIndex:TyperIndex, moduleLoader:ModuleLoader, session:Null<MacroRuntimeSession>, allowlist:Array<String>,
			providedDeclarations:Array<String>, unavailableReason:Null<String>, inputs:Stage3ProjectMacroPluginInputs, output:CompilationRequestOutput,
			isMacroCompilation:Bool = false, ?provideAdditionalOverride:(Array<String>, String) -> Null<String>) {
		this.typerIndex = typerIndex;
		this.moduleLoader = moduleLoader;
		this.session = session;
		this.allowlist = allowlist == null ? [] : allowlist.copy();
		this.inputs = inputs;
		this.output = output;
		this.provideAdditionalOverride = provideAdditionalOverride;
		this.dispatch = session == null ? null : Stage3ProjectMacroPlugins.createLazyDispatch(session, providedDeclarations, unavailableReason,
			declaration -> {
				final owner = typerIndex.getRegisteredModule(declaration.getModulePath());
				return owner != null
					&& Stage3ProjectMacroPlugins.isStandardLibraryFile(ResolvedModule.getFilePath(owner), inputs.standardRoot);
			}, isMacroCompilation);
	}

	/** Total expression macro call sites expanded across all lazy batches in this request. */
	public function getTotalExpandedCount():Int
		return totalExpandedCount;

	/** Total incremental additive plugin loads performed across all lazy batches in this request. */
	public function getLazyPluginBuildCount():Int
		return lazyPluginBuildCount;

	/**
		Expand all expression macros across `initial` and any modules transitively discovered or
		defined while expanding them, rebinding rewritten ASTs into `typerIndex` in place.

		Returns the complete batch of modules (in discovery order) ready for `TyperStage`.
	**/
	public function expandBatch(initial:Array<ResolvedModule>):Array<ResolvedModule> {
		if (session == null || dispatch == null || initial == null || initial.length == 0)
			return initial == null ? [] : initial;

		final batch = new Array<ResolvedModule>();
		final originals = new Array<ResolvedModule>();
		final batchPaths = new haxe.ds.StringMap<Bool>();
		var workIndices = new Array<Int>();
		for (module in initial) {
			final path = ResolvedModule.getModulePath(module);
			if (batchPaths.exists(path))
				continue;
			final registered = typerIndex.getRegisteredModule(path);
			final effective = registered != null ? registered : module;
			batchPaths.set(path, true);
			final slot = batch.length;
			batch.push(effective);
			originals.push(effective);
			workIndices.push(slot);
		}

		final batchUnexecuted = new Array<ExprMacroUnexecutedCall>();
		var batchPluginRounds = 0;

		function appendDrained(targetIndices:Array<Int>):Void {
			for (module in moduleLoader.drainNewModules()) {
				final path = ResolvedModule.getModulePath(module);
				if (batchPaths.exists(path))
					continue;
				final registered = typerIndex.getRegisteredModule(path);
				final effective = registered != null ? registered : module;
				batchPaths.set(path, true);
				final slot = batch.length;
				batch.push(effective);
				originals.push(effective);
				targetIndices.push(slot);
			}
		}

		function appendDefined(targetIndices:Array<Int>):Void {
			final drainedDefined = MacroState.drainDefinedModules();
			if (drainedDefined.length == 0)
				return;
			final toRegister = new Array<ResolvedModule>();
			for (module in drainedDefined) {
				final path = ResolvedModule.getModulePath(module);
				if (batchPaths.exists(path))
					throw "a macro defined module `" + path + "`, which already exists; adding types to an existing module is not supported yet";
				final registered = typerIndex.getRegisteredModule(path);
				if (registered != null
					&& registered != module
					&& ResolvedModule.getFilePath(registered) != ResolvedModule.getFilePath(module))
					throw "a macro defined module `" + path + "`, which already exists; adding types to an existing module is not supported yet";
				if (registered == null)
					toRegister.push(module);
			}
			if (toRegister.length > 0)
				moduleLoader.markResolvedAlready(toRegister);
			for (module in drainedDefined) {
				final path = ResolvedModule.getModulePath(module);
				final registered = typerIndex.getRegisteredModule(path);
				final effective = registered != null ? registered : module;
				batchPaths.set(path, true);
				final slot = batch.length;
				batch.push(effective);
				originals.push(effective);
				targetIndices.push(slot);
			}
		}

		while (workIndices.length > 0) {
			final workModules = new Array<ResolvedModule>();
			for (slot in workIndices) {
				final module = batch[slot];
				moduleLoader.prepareSignatureDependencies(module);
				final registered = typerIndex.getRegisteredModule(ResolvedModule.getModulePath(module));
				final effective = registered != null ? registered : module;
				batch[slot] = effective;
				originals[slot] = effective;
				workModules.push(effective);
			}

			final pass = ExprMacroExpander.expandResolvedModules(workModules, dispatch.session, allowlist, {
				index: typerIndex,
				loader: moduleLoader
			});
			totalExpandedCount += pass.expandedCount;

			for (position in 0...pass.modules.length) {
				final slot = workIndices[position];
				final expanded = pass.modules[position];
				if (expanded != originals[slot]) {
					typerIndex.rebindExpandedModule(originals[slot], expanded);
					originals[slot] = expanded;
				}
				batch[slot] = expanded;
			}

			final missing = dispatch.drainMissing();
			final nextIndices = new Array<Int>();
			if (missing.length > 0) {
				final missingSet = new haxe.ds.StringMap<Bool>();
				for (key in missing)
					missingSet.set(key, true);
				final retryFiles = new haxe.ds.StringMap<Bool>();
				for (entry in pass.unexecuted)
					if (missingSet.exists(entry.declaration))
						retryFiles.set(entry.filePath, true);
				for (entry in pass.unexecuted)
					if (!retryFiles.exists(entry.filePath))
						batchUnexecuted.push(entry);

				if (batchPluginRounds >= MAX_LAZY_PLUGIN_ROUNDS)
					throw "project macros: after " + batchPluginRounds + " lazy plugin rounds, no loaded plugin provides " + missing.join(", ");
				batchPluginRounds++;
				lazyPluginBuildCount++;
				final label = "lazy-" + lazyPluginBuildCount;
				final failure = provideAdditionalOverride != null ? provideAdditionalOverride(missing,
					label) : Stage3ProjectMacroPlugins.provideAdditional(missing, session, inputs, output, label);
				if (failure == null)
					dispatch.addProvided(missing);
				else
					dispatch.recordFailure(missing, failure);

				for (slot in workIndices) {
					final filePath = ResolvedModule.getParsed(batch[slot]).getFilePath();
					if (retryFiles.exists(filePath))
						nextIndices.push(slot);
				}
			} else {
				for (entry in pass.unexecuted)
					batchUnexecuted.push(entry);
			}

			appendDrained(nextIndices);
			appendDefined(nextIndices);
			// `markResolvedAlready` inside `appendDefined` can discover signature dependencies.
			appendDrained(nextIndices);

			workIndices = nextIndices;
		}

		final unexecutedError = Stage3ProjectMacroPlugins.unexecutedError(batchUnexecuted, inputs.standardRoot);
		if (unexecutedError != null)
			throw unexecutedError;

		return batch;
	}
}
