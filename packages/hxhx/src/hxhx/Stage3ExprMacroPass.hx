package hxhx;

import hxhx.ExprMacroExpander.ExprMacroUnexecutedCall;
import hxhx.ExprMacroLexicalScope.ExprMacroLexicalGap;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;

/** Everything the driver needs after the pre-typing expression macro pass. */
typedef Stage3ExprMacroPassResult = {
	/** Modules to type, in request order; lazily discovered modules follow the roots. */
	final modules:Array<ResolvedModule>;

	/**
		Modules the loader first loaded while calls were being selected, in discovery
		order; they are also the tail of `modules`. The loader already counts them as
		resolved, so it never yields them again: a driver that types only its roots
		(the no-emit lane) must add these itself, exactly as it would add a module the
		loader discovers during typing.
	**/
	final discovered:Array<ResolvedModule>;

	/** Header index bound to `modules`; rebuilt when a module was rewritten. */
	final index:TyperIndex;

	/** Request loader bound to `index`, with resolved modules already marked. */
	final loader:ModuleLoader;

	final expandedCount:Int;

	/** Selected macro calls no executor could run; they continue through ordinary typing. */
	final unexecuted:Array<ExprMacroUnexecutedCall>;

	/** Call sites whose visible names the walker could not prove; no selection happened there. */
	final lexicalGaps:Array<ExprMacroLexicalGap>;

	/** Project-macro declaration keys already loaded into the session's expression-macro plugin(s). */
	final providedDeclarations:Array<String>;
}

/** The header index and loader a request types with, before any expansion. */
typedef Stage3ExprMacroPassSetup = {
	final index:TyperIndex;
	final loader:ModuleLoader;
}

/**
	Run expression macro expansion with the request's own header index and loader.

	Why
	- Selecting a call by its `macro` declaration needs the same index and lazy
	  loader body typing uses, and the loader must already know the resolved
	  modules; otherwise a lookup re-prepares a root module and the index rejects
	  the duplicate registration.
	- Selection can load modules on demand, and a macro can define modules
	  (`Context.defineModule`, `MacroState.defineModule`). Those modules may contain macro
	  calls too, so the walk repeats over drained and defined modules until nothing new appears.
	- A rewrite replaces parsed source classes. The index binds declarations to
	  those classes, so after any rewrite the index and loader are rebuilt once
	  over the final module list; the rebuilt loader keeps the previous loader's
	  record of missing-type hooks already attempted.

	What
	- Returns the modules to type, the index and loader to type them with, and
	  the counts and records the driver prints.
**/
class Stage3ExprMacroPass {
	/**
		Build the request's header index and loader and mark `resolved` as already known.

		This is ordinary request setup, not macro expansion: a driver calls it outside
		its expansion error handling so an index failure keeps its own diagnostic.
	**/
	public static function prepare(resolved:Array<ResolvedModule>, openLoader:TyperIndex->ModuleLoader):Stage3ExprMacroPassSetup {
		final index = TyperIndex.buildHeaders(resolved);
		final loader = openLoader(index);
		loader.markResolvedAlready(resolved);
		return {index: index, loader: loader};
	}

	/** `prepare` followed by `expand`. */
	public static function run(resolved:Array<ResolvedModule>, session:Null<MacroRuntimeSession>, allowlist:Array<String>,
			openLoader:TyperIndex->ModuleLoader):Stage3ExprMacroPassResult {
		return expand(resolved, prepare(resolved, openLoader), session, allowlist, openLoader);
	}

	/** Expand over a `prepare`d index and loader; with no session the setup is returned unchanged. */
	public static function expand(resolved:Array<ResolvedModule>, setup:Stage3ExprMacroPassSetup, session:Null<MacroRuntimeSession>, allowlist:Array<String>,
			openLoader:TyperIndex->ModuleLoader):Stage3ExprMacroPassResult {
		var index = setup.index;
		var loader = setup.loader;
		final modules = refreshRegisteredModules(resolved, index);
		final unexecuted = new Array<ExprMacroUnexecutedCall>();
		final lexicalGaps = new Array<ExprMacroLexicalGap>();
		var expandedCount = 0;
		if (session == null)
			return {
				modules: modules,
				discovered: [],
				index: index,
				loader: loader,
				expandedCount: 0,
				unexecuted: unexecuted,
				lexicalGaps: lexicalGaps,
				providedDeclarations: []
			};

		// Modules a macro defines (`Context.defineModule`, `Context.defineType`) and the type
		// handles its Context requests receive belong to this pass.
		// Interpreted init and build callbacks can already have queued
		// definitions. There is no discarded recording round in that mode.
		if (session.interp == null)
			MacroState.clearDefinedModules();
		MacroState.clearContextRequests();
		var definedCount = 0;
		var work = modules.copy();
		var offset = 0;
		while (work.length > 0) {
			final pass = ExprMacroExpander.expandResolvedModules(work, session, allowlist, {index: index, loader: loader});
			for (position in 0...pass.modules.length)
				modules[offset + position] = pass.modules[position];
			expandedCount += pass.expandedCount;
			for (entry in pass.unexecuted)
				unexecuted.push(entry);
			for (gap in pass.lexicalGaps)
				lexicalGaps.push(gap);
			offset = modules.length;
			work = new Array<ResolvedModule>();
			for (module in refreshRegisteredModules(loader.drainNewModules(), index)) {
				final path = ResolvedModule.getModulePath(module);
				var alreadyPresent = false;
				for (existing in modules)
					if (ResolvedModule.getModulePath(existing) == path) {
						alreadyPresent = true;
						break;
					}
				if (!alreadyPresent) {
					work.push(module);
					modules.push(module);
				}
			}
			// A defined module is typed like a module the loader found; its own calls are visited too.
			final drainedDefined = MacroState.drainDefinedModules();
			if (drainedDefined.length > 0) {
				final toRegister = new Array<ResolvedModule>();
				for (module in drainedDefined) {
					final path = ResolvedModule.getModulePath(module);
					for (existing in modules)
						if (ResolvedModule.getModulePath(existing) == path)
							throw "a macro defined module `" + path + "`, which already exists; adding types to an existing module is not supported yet";
					final registered = index.getRegisteredModule(path);
					if (registered != null
						&& registered != module
						&& ResolvedModule.getFilePath(registered) != ResolvedModule.getFilePath(module))
						throw "a macro defined module `" + path + "`, which already exists; adding types to an existing module is not supported yet";
					if (registered == null)
						toRegister.push(module);
				}
				if (toRegister.length > 0)
					loader.markResolvedAlready(toRegister);
				for (module in drainedDefined) {
					final registered = index.getRegisteredModule(ResolvedModule.getModulePath(module));
					final effective = registered != null ? registered : module;
					work.push(effective);
					modules.push(effective);
					definedCount++;
				}
				for (extra in refreshRegisteredModules(loader.drainNewModules(), index)) {
					final extraPath = ResolvedModule.getModulePath(extra);
					var alreadyPresent = false;
					for (existing in modules)
						if (ResolvedModule.getModulePath(existing) == extraPath) {
							alreadyPresent = true;
							break;
						}
					if (!alreadyPresent) {
						work.push(extra);
						modules.push(extra);
					}
				}
			}
		}

		if (expandedCount > 0 || definedCount > 0) {
			index = TyperIndex.buildHeaders(modules);
			final rebuilt = openLoader(index);
			rebuilt.inheritTypeNotFoundAttempts(loader);
			rebuilt.markResolvedAlready(modules);
			loader = rebuilt;
			for (i in 0...modules.length) {
				final registered = index.getRegisteredModule(ResolvedModule.getModulePath(modules[i]));
				if (registered != null)
					modules[i] = registered;
			}
		}
		return {
			modules: modules,
			discovered: modules.slice(resolved.length),
			index: index,
			loader: loader,
			expandedCount: expandedCount,
			unexecuted: unexecuted,
			lexicalGaps: lexicalGaps,
			providedDeclarations: []
		};
	}

	static function refreshRegisteredModules(modules:Array<ResolvedModule>, index:TyperIndex):Array<ResolvedModule> {
		final out = new Array<ResolvedModule>();
		for (module in modules) {
			final registered = index.getRegisteredModule(ResolvedModule.getModulePath(module));
			out.push(registered != null ? registered : module);
		}
		return out;
	}
}
