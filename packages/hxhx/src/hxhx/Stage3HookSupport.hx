package hxhx;

import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;

/**
	Shared Stage3 macro-hook execution helpers.

	Why
	- `Stage3Compiler` runs the same macro hook phases in both the type-only and
	  full emit lanes.
	- Keeping that sequencing inline duplicates the failure handling and logging
	  contracts that tests already rely on.

	What
	- Executes the standard Stage3 hook phases in order:
	  - `afterTyping`
	  - `onGenerate`
	  - `afterGenerate`
	- Preserves the existing `hook_<phase>[i]=ok` logging.

	How
	- Reads the hook IDs from `MacroState`.
	- Returns the exact Stage3 error string on failure so callers can keep their
	  existing close-and-return behavior.
**/
typedef Stage3HookDiscoveredResult = {
	final modules:Array<TypedModule>;
	final added:Array<TypedModule>;
	final ?error:String;
	final ?cancelled:Bool;
}

typedef Stage3HookDiscoveredPipeline = {
	final index:TyperIndex;
	final loader:ModuleLoader;
	final checkpoint:() -> Bool;
	final ?expandBatch:(Array<ResolvedModule>) -> Array<ResolvedModule>;
	final ?onResolved:(ResolvedModule) -> Void;
	final ?onTypedSource:(ResolvedModule) -> Void;
	final ?isQueued:(String) -> Bool;
	final ?markQueued:(String) -> Void;
	final ?lowerAfterFinish:Bool;
	final ?getUnlowered:() -> Array<TypedModule>;
	final ?setUnlowered:(Array<TypedModule>) -> Void;
}

typedef Stage3HookBeforeResult = {
	final error:Null<String>;
	final cancelled:Bool;
	final modules:Array<TypedModule>;
}

class Stage3HookSupport {
	static function runHookPhase(session:MacroRuntimeSession, phase:String, hookIds:Array<Int>, output:Null<CompilationRequestOutput>,
			offset:Int = 0):Null<String> {
		for (i in 0...hookIds.length) {
			try {
				session.runHook(phase, hookIds[i]);
			} catch (e:TyperError) {
				final msg = e.getMessage();
				if (StringTools.startsWith(msg, TyperStage.RAW_DIAGNOSTIC_PREFIX))
					return msg.substr(TyperStage.RAW_DIAGNOSTIC_PREFIX.length);
				return phase + " hook failed: " + e.toString();
			} catch (e:String) {
				return phase + " hook failed: " + e;
			} catch (e:haxe.Exception) {
				return phase + " hook failed: " + e.message;
			}
			CompilationRequestOutput.writeStdoutLine(output, "hook_" + phase + "[" + (offset + i) + "]=ok");
		}
		return null;
	}

	static function formatHookTypingError(prefix:String, e:TyperError):String {
		final msg = e.getMessage();
		if (StringTools.startsWith(msg, TyperStage.RAW_DIAGNOSTIC_PREFIX))
			return msg.substr(TyperStage.RAW_DIAGNOSTIC_PREFIX.length);
		return prefix + e.toString();
	}

	/**
		Expand, type (with deferred program lowering), finalize omitted method inputs, and
		optionally apply shared abstract-operator lowering for modules discovered during
		`onAfterTyping` callbacks.
	**/
	public static function finalizeDiscoveredModules(discovered:Array<ResolvedModule>, currentModules:Array<TypedModule>,
			pipeline:Stage3HookDiscoveredPipeline):Stage3HookDiscoveredResult {
		function expandBatch(batch:Array<ResolvedModule>):Array<ResolvedModule> {
			if (pipeline.expandBatch != null)
				return pipeline.expandBatch(batch);
			final refreshed = new Array<ResolvedModule>();
			for (nm in batch) {
				final reg = pipeline.index.getRegisteredModule(ResolvedModule.getModulePath(nm));
				refreshed.push(reg != null ? reg : nm);
			}
			return refreshed;
		}
		final localQueued = new haxe.ds.StringMap<Bool>();
		final baseModules = pipeline.getUnlowered != null ? pipeline.getUnlowered() : currentModules;
		for (m in baseModules)
			localQueued.set(m.getSourceOrigin().sourceModulePath, true);
		function enqueueExpanded(expanded:Array<ResolvedModule>, pending:Array<ResolvedModule>):Void {
			for (nm in expanded) {
				final nmPath = ResolvedModule.getModulePath(nm);
				if (pipeline.onResolved != null)
					pipeline.onResolved(nm);
				final alreadyQueued = pipeline.isQueued != null ? pipeline.isQueued(nmPath) : localQueued.exists(nmPath);
				if (!alreadyQueued) {
					localQueued.set(nmPath, true);
					if (pipeline.markQueued != null)
						pipeline.markQueued(nmPath);
					pending.push(nm);
				}
			}
		}
		final pending = new Array<ResolvedModule>();
		final initialExpanded = try {
			expandBatch(discovered);
		} catch (failure:Stage3BuildMacroPreparationError) {
			return {
				modules: currentModules,
				added: [],
				error: failure.message,
				cancelled: failure.cancelled
			};
		} catch (e:TyperError) {
			return {modules: currentModules, added: [], error: formatHookTypingError("expression macro expansion failed: ", e)};
		} catch (e:String) {
			return {modules: currentModules, added: [], error: "expression macro expansion failed: " + e};
		} catch (e:haxe.Exception) {
			return {modules: currentModules, added: [], error: "expression macro expansion failed: " + e.message};
		}
		enqueueExpanded(initialExpanded, pending);
		final prevCount = baseModules.length;
		final working = baseModules.copy();
		var cursor = 0;
		while (cursor < pending.length) {
			if (!pipeline.checkpoint())
				return {modules: currentModules, added: [], cancelled: true};
			final m = pending[cursor++];
			if (pipeline.onTypedSource != null)
				pipeline.onTypedSource(m);
			try {
				working.push(TyperStage.typeResolvedModule(m, pipeline.index, pipeline.loader, true));
			} catch (failure:Stage3BuildMacroPreparationError) {
				return {
					modules: currentModules,
					added: [],
					error: failure.message,
					cancelled: failure.cancelled
				};
			} catch (e:TyperError) {
				return {modules: currentModules, added: [], error: formatHookTypingError("type failed: " + ResolvedModule.getFilePath(m) + ": ", e)};
			} catch (e:String) {
				return {modules: currentModules, added: [], error: "type failed: " + ResolvedModule.getFilePath(m) + ": " + e};
			} catch (e:haxe.Exception) {
				return {modules: currentModules, added: [], error: "type failed: " + ResolvedModule.getFilePath(m) + ": " + e.message};
			}
			final drained = pipeline.loader.drainNewModules();
			if (drained.length > 0) {
				final expanded = try {
					expandBatch(drained);
				} catch (failure:Stage3BuildMacroPreparationError) {
					return {
						modules: currentModules,
						added: [],
						error: failure.message,
						cancelled: failure.cancelled
					};
				} catch (e:TyperError) {
					return {modules: currentModules, added: [], error: formatHookTypingError("expression macro expansion failed: ", e)};
				} catch (e:String) {
					return {modules: currentModules, added: [], error: "expression macro expansion failed: " + e};
				} catch (e:haxe.Exception) {
					return {modules: currentModules, added: [], error: "expression macro expansion failed: " + e.message};
				}
				enqueueExpanded(expanded, pending);
			}
		}
		try {
			final finalized = TyMethodInputPublication.finish({
				modules: working,
				index: pipeline.index,
				loader: pipeline.loader,
				beforeModule: () -> {
					if (!pipeline.checkpoint())
						throw new Stage3BuildMacroPreparationError("typing cancelled", true);
				},
				expandDiscovered: pipeline.expandBatch,
				onDiscovered: source -> {
					final sPath = ResolvedModule.getModulePath(source);
					localQueued.set(sPath, true);
					if (pipeline.markQueued != null)
						pipeline.markQueued(sPath);
					if (pipeline.onResolved != null)
						pipeline.onResolved(source);
					if (pipeline.onTypedSource != null)
						pipeline.onTypedSource(source);
				}
			});
			if (pipeline.setUnlowered != null)
				pipeline.setUnlowered(finalized);
			final resultModules = pipeline.lowerAfterFinish == true ? TypedAbstractOperatorLowering.lowerModules(finalized, pipeline.index) : finalized;
			final added = new Array<TypedModule>();
			for (i in prevCount...resultModules.length)
				added.push(resultModules[i]);
			return {modules: resultModules, added: added};
		} catch (failure:Stage3BuildMacroPreparationError) {
			return {
				modules: currentModules,
				added: [],
				error: failure.message,
				cancelled: failure.cancelled
			};
		} catch (e:TyperError) {
			return {modules: currentModules, added: [], error: formatHookTypingError("type failed during method input finalization: ", e)};
		} catch (e:String) {
			return {modules: currentModules, added: [], error: "type failed during method input finalization: " + e};
		} catch (e:haxe.Exception) {
			return {modules: currentModules, added: [], error: "type failed during method input finalization: " + e.message};
		}
	}

	static function defaultFinalizeDiscovered(discovered:Array<ResolvedModule>, modules:Array<TypedModule>, index:TyperIndex,
			loader:ModuleLoader):Stage3HookDiscoveredResult {
		return finalizeDiscoveredModules(discovered, modules, {
			index: index,
			loader: loader,
			checkpoint: () -> true
		});
	}

	/** Haxe runs typing hooks newest first (re-running on newly loaded modules), then drains each generation queue in insertion order. */
	public static function runBeforeGeneration(session:Null<MacroRuntimeSession>, modules:Array<TypedModule>, index:TyperIndex, loader:ModuleLoader,
			?output:CompilationRequestOutput,
			?finalizeDiscovered:(Array<ResolvedModule>, Array<TypedModule>) -> Stage3HookDiscoveredResult):Stage3HookBeforeResult {
		if (session == null)
			return {error: null, cancelled: false, modules: modules};
		var allModules = modules;
		var batch = allModules.copy();
		var typingOffset = 0;
		var passes = 0;
		while (true) {
			if (passes >= 64)
				return {error: "afterTyping hook loop exceeded 64 passes", cancelled: false, modules: allModules};
			passes++;
			if (session.bindHookProgram != null)
				session.bindHookProgram(batch, index, loader);
			final typing = MacroState.listAfterTypingHookIds();
			typing.reverse();
			final failure = runHookPhase(session, "afterTyping", typing, output, typingOffset);
			if (failure != null)
				return {error: failure, cancelled: false, modules: allModules};
			typingOffset += typing.length;
			final discovered = loader == null ? [] : loader.drainNewModules();
			if (discovered.length == 0)
				break;
			final resolvedBatch = finalizeDiscovered != null ? finalizeDiscovered(discovered,
				allModules) : defaultFinalizeDiscovered(discovered, allModules, index, loader);
			allModules = resolvedBatch.modules;
			if (resolvedBatch.cancelled == true)
				return {error: resolvedBatch.error, cancelled: true, modules: allModules};
			if (resolvedBatch.error != null)
				return {error: resolvedBatch.error, cancelled: false, modules: allModules};
			batch = resolvedBatch.added;
			if (batch.length == 0)
				break;
		}
		if (session.bindHookProgram != null)
			session.bindHookProgram(allModules, index, loader);

		// Hooks may append to the active or a future queue. Never reopen a completed queue.
		var offset = 0;
		for (persistent in [true, false]) {
			var consumed = 0;
			while (true) {
				final pending = MacroState.listOnGenerateHookIds(persistent).slice(consumed);
				if (pending.length == 0)
					break;
				final error = runHookPhase(session, "onGenerate", pending, output, offset);
				if (error != null)
					return {error: error, cancelled: false, modules: allModules};
				consumed += pending.length;
				offset += pending.length;
			}
		}
		return {error: null, cancelled: false, modules: allModules};
	}

	/** The driver calls this after successful emission, or at the end of a non-emitting lane. */
	public static function runAfterGeneration(session:Null<MacroRuntimeSession>, ?output:CompilationRequestOutput):Null<String> {
		if (session == null)
			return null;
		var consumed = 0;
		while (true) {
			final pending = MacroState.listAfterGenerateHookIds().slice(consumed);
			if (pending.length == 0)
				break;
			final error = runHookPhase(session, "afterGenerate", pending, output, consumed);
			if (error != null)
				return error;
			consumed += pending.length;
		}
		return null;
	}
}
