package hxhx;

import hxhx.Stage3ExprMacroPass.Stage3ExprMacroPassResult;
import hxhx.Stage3ExprMacroPass.Stage3ExprMacroPassSetup;
import hxhx.macro.ExprMacroDispatch;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.ProjectMacroPluginCache;

/** What one request contributes to its project-macro plugin; the declarations come from the call sites. */
typedef Stage3ProjectMacroPluginInputs = {
	final macroClassPaths:Array<String>;
	final classPaths:Array<String>;
	final defines:Array<String>;
	final cwd:String;

	/** `--hxhx-macro-cache <dir>`, or empty for the default cache root. */
	final cacheRoot:String;

	/** The absolute standard-library root, or empty when the request has none (see `isStandardLibraryFile`). */
	final standardRoot:String;
}

/** Optional external per-request checkpoint captured after the recording pass and restored on rerun. */
typedef Stage3ProjectMacroRerunCheckpoint = {
	final capture:() -> Void;
	final restore:() -> Void;
}

/**
	Reusable dispatch handle for lazy-loaded module expression-macro expansion during typing.

	Wraps `ProjectMacroCallDispatch` in non-recording mode so compiler-evaluated standard-library
	macros (`StdlibExprMacros`) and already-loaded project macros execute immediately while newly
	encountered project declarations accumulate in `drainMissing()` for additive plugin loading.
**/
typedef Stage3ProjectMacroLazyDispatch = {
	final session:MacroRuntimeSession;
	final drainMissing:() -> Array<String>;
	final addProvided:(declarations:Array<String>) -> Void;
	final recordFailure:(declarations:Array<String>, reason:String) -> Void;
}

/**
	Runs the pre-typing expression macro pass so that selected project macros execute.

	Why
	- A call such as `Identity.preserve(function ... )` is selected by its `macro` declaration
	  before typing (`ExprMacroExpander`). This is where the runtime first knows which
	  macro classes the project needs.

	What
	- In `interp`, the request's interpreter loads each owner on demand and executes
	  calls as they are selected, including calls found during later typing.
	- In `inproc` mode of a one-shot compile, the pass records selected project macro
	  declarations first, builds or reuses a native plugin via `ProjectMacroPluginCache.ensure`,
	  loads it into a fresh self-spawned worker process (`InProcMacroSession`), and executes the
	  macros.
	- If a macro defines modules (`Context.defineModule`) that call project macros not yet in that
	  plugin, the driver restores request state (including `MacroState`, `ModuleLoader` missing-type
	  attempts, and `Stage3BuildMacroPreparer` snapshots), closes the previous worker, builds or
	  reuses one union plugin covering all discovered declarations, spawns a fresh worker, and
	  reruns the pass (up to `MAX_ROUNDS = 3` rounds, `haxe_ocaml-xc4n6`).
	  With no project macro call, only the first pass runs, at the old cost.
	- Every reason a selected call cannot run becomes that call's `Unavailable` reason, and the
	  driver reports it with the existing `expr_macro_unexecuted[...]` line: an unsupported
	  declaration shape, a plugin that cannot be built (including a missing `dune` or `ocamlopt`),
	  the external macro host, a compilation-server request, or a macro compilation itself.
	- Prints `project_macro_plugin=reused` or `project_macro_plugin=built` (with
	  `project_macro_plugin_reason=` for the rebuild cause), `project_macro_plugin_receipt=`,
	  `macro_plugin_round[<n>]=...`, and `macro_plugin_rounds=<n>`.

	Gotchas
	- The compilation server does not yet dispatch project-macro plugins here; server requests
	  continue to report calls as unexecuted until server plugin lifecycle is wired.
	- Macro calls inside macro classes (in a plugin compilation) are not executed.
**/
class Stage3ProjectMacroPlugins {
	/** The `Unavailable` reason of a recorded call in the recording pass; never reported. */
	public static inline final RECORDED_REASON:String = "recorded for the project macro plugin";

	public static function expand(resolved:Array<ResolvedModule>, setup:Stage3ExprMacroPassSetup, session:Null<MacroRuntimeSession>, allowlist:Array<String>,
			openLoader:TyperIndex->ModuleLoader, unavailableReason:Null<String>, inputs:Stage3ProjectMacroPluginInputs, output:CompilationRequestOutput,
			?rerunCheckpoint:Stage3ProjectMacroRerunCheckpoint, isMacroCompilation:Bool = false):Stage3ExprMacroPassResult {
		if (session == null)
			return Stage3ExprMacroPass.expand(resolved, setup, session, allowlist, openLoader);
		var index = setup.index;
		if (session.interp != null)
			session.interp.configure(() -> Stage3ClassBuildRunner.refreshPluginInputs(inputs), output);
		final dispatch = new ProjectMacroCallDispatch(session, unavailableReason, declaration -> {
			final owner = index.getRegisteredModule(declaration.getModulePath());
			return owner != null && isStandardLibraryFile(ResolvedModule.getFilePath(owner), inputs.standardRoot);
		}, isMacroCompilation);
		final first = Stage3ExprMacroPass.expand(resolved, setup, dispatch.session(), allowlist, openLoader);
		index = first.index;
		if (dispatch.recorded.length == 0)
			return first;

		// Every round starts from the request state captured right after the recording pass
		// (including missing-type hook attempts and build-macro preparer cache, before Round 1 runs).
		final start = MacroState.captureRequest();
		final initialTypeNotFoundAttempts = first.loader == null ? [] : first.loader.snapshotTypeNotFoundAttempts();
		if (rerunCheckpoint != null)
			rerunCheckpoint.capture();
		var declarations = dispatch.recorded.copy();
		var round = 1;
		while (true) {
			final failure = provide(declarations, session, inputs, output, round);
			dispatch.finishRecording(failure, failure == null ? declarations : []);
			final roundSetup:Stage3ExprMacroPassSetup = round == 1 ? {index: first.index, loader: first.loader} : freshSetup(first, openLoader,
				initialTypeNotFoundAttempts);
			index = roundSetup.index;
			final second = Stage3ExprMacroPass.expand(first.modules, roundSetup, dispatch.session(), allowlist, openLoader);
			if (failure != null || dispatch.missing.length == 0) {
				output.stdoutLine("macro_plugin_rounds=" + round);
				return {
					modules: second.modules,
					discovered: first.discovered.concat(second.discovered),
					index: second.index,
					loader: second.loader,
					expandedCount: first.expandedCount + second.expandedCount,
					unexecuted: second.unexecuted,
					lexicalGaps: second.lexicalGaps,
					providedDeclarations: failure == null ? declarations.copy() : []
				};
			}
			if (round == MAX_ROUNDS)
				throw "project macros: after " + round + " plugin rounds, the plugin still does not provide " + dispatch.missing.join(", ")
					+ ", which code defined by the earlier rounds calls";
			MacroState.restoreRequest(start);
			if (rerunCheckpoint != null)
				rerunCheckpoint.restore();
			for (key in dispatch.missing)
				if (declarations.indexOf(key) < 0)
					declarations.push(key);
			round++;
		}
	}

	/** Rounds before a rerun: at most this many plugin rounds per compile (haxe_ocaml-xc4n6). */
	public static inline final MAX_ROUNDS:Int = 3;

	/**
		The index and loader a rerun starts from: the recording pass's modules and its pre-round
		missing-type attempt snapshot, so nothing a discarded round loaded, attempted, or defined
		leaks into the rerun.
	**/
	static function freshSetup(first:Stage3ExprMacroPassResult, openLoader:TyperIndex->ModuleLoader,
			initialTypeNotFoundAttempts:Array<String>):Stage3ExprMacroPassSetup {
		final index = TyperIndex.buildHeaders(first.modules);
		final loader = openLoader(index);
		loader.restoreTypeNotFoundAttempts(initialTypeNotFoundAttempts);
		loader.markResolvedAlready(first.modules);
		return {index: index, loader: loader};
	}

	/**
		The classpaths a request contributes to its project-macro plugin, from its resolver list.

		- `keyClassPaths`: the lookup list without the per-output `_gen_hx` directory, which names this
		  compile's output directory and is never seen by the plugin compilation.
		- `macroClassPaths`: the key list without the standard-library roots (`standardRoot` and
		  anything under it, such as its target `_std`) and the bundled sources inside the compiler.
		  It keeps explicit `-cp` entries, libraries, macro-added classpaths, and the implicit working
		  directory, so `cd proj && hxhx --hxhx-stage3 -main Main` with `Macros.hx` beside `Main.hx`
		  compiles `Macros` in the macro context.
	**/
	public static function classPathsFor(classPaths:Array<String>, generatedHxDir:Null<String>,
			standardRoot:String):{keyClassPaths:Array<String>, macroClassPaths:Array<String>} {
		final generated = generatedHxDir == null || generatedHxDir.length == 0 ? null : haxe.io.Path.normalize(generatedHxDir);
		final standard = standardRoot.length == 0 ? null : haxe.io.Path.addTrailingSlash(haxe.io.Path.normalize(standardRoot));
		final keyClassPaths = [
			for (path in classPaths)
				if (generated == null || haxe.io.Path.normalize(path) != generated) path
		];
		final macroClassPaths = new Array<String>();
		for (path in keyClassPaths) {
			if (CompilerBundledSources.owns(path))
				continue;
			final normalized = haxe.io.Path.normalize(path);
			if (normalized == "_std" || StringTools.endsWith(normalized, "/_std"))
				continue;
			if (standard != null && StringTools.startsWith(haxe.io.Path.addTrailingSlash(normalized), standard))
				continue;
			macroClassPaths.push(path);
		}
		return {keyClassPaths: keyClassPaths, macroClassPaths: macroClassPaths};
	}

	/**
		Whether `filePath` is a standard-library source, so a macro declared there is not a project macro.

		Upstream runs standard-library macros such as `python.Syntax.arrayAccess(x, rest:Array<Expr>)`
		or `php.Syntax.customArrayDecl` in its own macro interpreter. hxhx does not compile them into project
		macro plugins (`classPathsFor` leaves these roots out); ordinary typing checks their calls by
		the macro call-site contract (`TyMacroCallSignature`) and the target backend lowers them. Such a
		call is reported as unexecuted but never fails the compile. A file counts when it lies under
		`standardRoot` (including its target `_std` overlays) or in the sources bundled into hxhx.
	**/
	public static function isStandardLibraryFile(filePath:String, standardRoot:String):Bool {
		if (filePath == null || filePath.length == 0)
			return false;
		if (CompilerBundledSources.owns(filePath))
			return true;
		if (standardRoot == null || standardRoot.length == 0)
			return false;
		final standard = haxe.io.Path.addTrailingSlash(haxe.io.Path.normalize(standardRoot));
		return StringTools.startsWith(haxe.io.Path.normalize(filePath), standard);
	}

	/**
		The one selected project macro that may stay unexecuted: hxhx's own `CompilerBundledSourcesMacro.files()`.

		It embeds standard-library sources when hxhx compiles itself and needs `haxe.macro.Context`
		and reification, which plugins cannot use yet (`haxe_ocaml-9sj5p.5`, `haxe_ocaml-9sj5p.6`).
		Until it runs through the plugin path it keeps the old behavior: reported, then typed as an
		ordinary call that later compiler stages approximate. The exception is matched by the
		declaration and by its owner file, `packages/hxhx-core/src/CompilerBundledSourcesMacro.hx`
		in the hxhx checkout (`HXHX_REPO_ROOT`, or found from the hxhx executable); a project class
		with the same name gets no exception.

		Known ways it can miss (the call then fails like any other):
		- the hxhx binary comes from a different checkout than the sources it compiles, and
		  `HXHX_REPO_ROOT` does not name the compiled checkout;
		- the unexecuted record has no `ownerFilePath`, because the request index did not know the
		  declaration's module.
	**/
	public static inline final UNEXECUTED_OPT_OUT:String = MacroCompilationContext.BUNDLED_SOURCES_MACRO;

	static function isUnexecutedOptOut(entry:hxhx.ExprMacroExpander.ExprMacroUnexecutedCall):Bool {
		if (entry.declaration != UNEXECUTED_OPT_OUT || entry.ownerFilePath.length == 0)
			return false;
		final repoRoot = Stage3PathSupport.inferRepoRootForScripts();
		if (repoRoot.length == 0)
			return false;
		final owner = haxe.io.Path.join([repoRoot, "packages", "hxhx-core", "src", "CompilerBundledSourcesMacro.hx"]);
		return sys.FileSystem.exists(owner)
			&& sys.FileSystem.exists(entry.ownerFilePath)
			&& haxe.io.Path.normalize(sys.FileSystem.fullPath(owner)) == haxe.io.Path.normalize(sys.FileSystem.fullPath(entry.ownerFilePath));
	}

	/**
		The compile error for selected macro calls that could not run, or `null` when every call ran.

		A selected project macro call is never typed as an ordinary call: upstream Haxe would run it,
		so an hxhx that cannot must stop. Each call is named with its file, declaration, and reason.
		Standard-library macros (`isStandardLibraryFile`, judged by the declaration's owner file under
		`standardRoot`) keep the call-site contract and the target lowering.
	**/
	static function isMacroInMacroReason(reason:Null<String>):Bool
		return reason != null && StringTools.startsWith(reason, "macro-in-macro:");

	public static function unexecutedError(unexecuted:Array<hxhx.ExprMacroExpander.ExprMacroUnexecutedCall>, standardRoot:String):Null<String> {
		final lines = [
			for (entry in unexecuted)
				if (!isUnexecutedOptOut(entry)
					&& (isMacroInMacroReason(entry.reason) || !isStandardLibraryFile(entry.ownerFilePath, standardRoot))) entry.filePath
					+ ": expression macro "
					+ entry.declaration
					+ " was not executed: "
					+ entry.reason];
		return lines.length == 0 ? null : lines.join("\n");
	}

	/** Why a request cannot build and load project macro plugins, or `null` when it can. */
	public static function unavailableReason(macroRuntimeMode:String, isServerRequest:Bool, isMacroCompilation:Bool):Null<String> {
		if (isMacroCompilation)
			// Standalone macro compilations have no plugin adapter to report nested
			// calls at execution. Keep those calls as compile errors.
			return "macro-in-macro: macro code cannot call another macro function (upstream Haxe rejects this too)";
		if (!hxhx.macro.MacroRuntimeMode.supportsProjectMacros(macroRuntimeMode))
			return "the external macro host has no structured dispatch method for project macro declarations yet";
		if (isServerRequest && macroRuntimeMode != hxhx.macro.MacroRuntimeMode.INTERP)
			return "the compilation server does not load project macro plugins yet; compile without --connect";
		return null;
	}

	/** Reuse or build the plugin and load it; returns `null` on success or the reason it failed. */
	static function provide(declarations:Array<String>, session:MacroRuntimeSession, inputs:Stage3ProjectMacroPluginInputs, output:CompilationRequestOutput,
			round:Int):Null<String> {
		final sorted = declarations.copy();
		sorted.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
		try {
			final result = ProjectMacroPluginCache.ensure(request(sorted, inputs, output));
			switch (result.outcome) {
				case Reused:
					output.stdoutLine("project_macro_plugin=reused");
				case Built(reason):
					output.stdoutLine("project_macro_plugin=built");
					output.stdoutLine("project_macro_plugin_reason=" + StringTools.replace(reason, "\n", " "));
			}
			// Round 2 and later rerun the macros of the earlier rounds (see `expand`).
			output.stdoutLine("macro_plugin_round[" + round + "]=declarations=" + sorted.length + " plugin="
				+ (result.outcome.match(Reused) ? "reused" : "built") + (round > 1 ? " rerun=true" : ""));
			output.stdoutLine("project_macro_plugin_receipt=" + result.receiptPath);
			final loaded = session.loadProjectMacroPlugin(result.activation.artifactPath, result.activation.pluginId);
			if (loaded.join(",") != sorted.join(","))
				return "the project macro plugin registered `" + loaded.join(",") + "` instead of `" + sorted.join(",") + "`";
			return null;
		} catch (error:String) {
			return error;
		} catch (error:haxe.Exception) {
			return error.message;
		}
	}

	/**
		Reuse or build an incremental project-macro plugin for declarations first discovered inside
		lazily loaded modules during typing, and load it additively without closing earlier
		expression-macro workers or dropping their registered hooks.

		Returns `null` on success or the reason the plugin could not be provided.
	**/
	public static function provideAdditional(declarations:Array<String>, session:MacroRuntimeSession, inputs:Stage3ProjectMacroPluginInputs,
			output:CompilationRequestOutput, label:String):Null<String> {
		final sorted = new Array<String>();
		for (key in declarations)
			if (key != null && key.length > 0 && sorted.indexOf(key) < 0)
				sorted.push(key);
		sorted.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
		try {
			final result = ProjectMacroPluginCache.ensure(request(sorted, inputs, output));
			switch (result.outcome) {
				case Reused:
					CompilationRequestOutput.writeStdoutLine(output, "project_macro_plugin=reused");
				case Built(reason):
					CompilationRequestOutput.writeStdoutLine(output, "project_macro_plugin=built");
					CompilationRequestOutput.writeStdoutLine(output, "project_macro_plugin_reason=" + StringTools.replace(reason, "\n", " "));
			}
			CompilationRequestOutput.writeStdoutLine(output,
				"macro_plugin_round["
				+ label
				+ "]=declarations="
				+ sorted.length
				+ " plugin="
				+ (result.outcome.match(Reused) ? "reused" : "built"));
			CompilationRequestOutput.writeStdoutLine(output, "project_macro_plugin_receipt=" + result.receiptPath);
			final loaded = session.loadAdditionalProjectMacroPlugin != null ? session.loadAdditionalProjectMacroPlugin(result.activation.artifactPath,
				result.activation.pluginId) : session.loadProjectMacroPlugin(result.activation.artifactPath, result.activation.pluginId);
			if (loaded.join(",") != sorted.join(","))
				return "the project macro plugin registered `" + loaded.join(",") + "` instead of `" + sorted.join(",") + "`";
			return null;
		} catch (error:String) {
			return error;
		} catch (error:haxe.Exception) {
			return error.message;
		}
	}

	/**
		Create a non-recording `ProjectMacroCallDispatch` seeded with declarations already provided
		by earlier plugins, for expanding expression macros inside lazily loaded modules during
		typing (`Stage3LazyExprMacroExpander`).
	**/
	public static function createLazyDispatch(session:MacroRuntimeSession, providedDeclarations:Array<String>, unavailableReason:Null<String>,
			isStandardLibraryDeclaration:TyDeclarationInfo->Bool, isMacroCompilation:Bool):Stage3ProjectMacroLazyDispatch {
		final dispatch = new ProjectMacroCallDispatch(session, unavailableReason, isStandardLibraryDeclaration, isMacroCompilation);
		dispatch.finishRecording(null, providedDeclarations == null ? [] : providedDeclarations);
		return {
			session: dispatch.session(),
			drainMissing: () -> {
				final out = dispatch.missing.copy();
				dispatch.missing.resize(0);
				return out;
			},
			addProvided: declarations -> dispatch.addProvided(declarations),
			recordFailure: (declarations, reason) -> dispatch.recordFailure(declarations, reason)
		};
	}

	/** Each plugin tool run's limit: `HXHX_MACRO_PLUGIN_BUILD_TIMEOUT` seconds, 1800 by default. */
	static function buildTimeoutSeconds():Float {
		final configured = Sys.getEnv("HXHX_MACRO_PLUGIN_BUILD_TIMEOUT");
		final parsed = configured == null ? null : Std.parseFloat(StringTools.trim(configured));
		return parsed == null || Math.isNaN(parsed) || parsed <= 0 ? 1800.0 : parsed;
	}

	static function request(declarations:Array<String>, inputs:Stage3ProjectMacroPluginInputs, output:CompilationRequestOutput):ProjectMacroPluginRequest {
		return buildPluginRequest(declarations, [], false, inputs, output);
	}

	/**
		Build a `ProjectMacroPluginRequest` shared by expression-macro, `--macro` init,
		`@:build` / `@:autoBuild`, and `@:genericBuild` plugins.

		Callers pass expression-macro keys in `declarations`, `--macro` init keys in
		`initDeclarations`, optional `@:build` / `@:autoBuild` keys in `buildDeclarations`,
		optional `@:genericBuild` keys in `genericBuildDeclarations`, and `hookRunner = true` when
		the plugin must register `MacroDeclarationPlugin.HOOK_DISPATCH_KEY` to execute
		`Context.onAfterTyping` / `onGenerate` / `onAfterGenerate` callbacks.
	**/
	public static function buildPluginRequest(declarations:Array<String>, initDeclarations:Array<String>, hookRunner:Bool,
			inputs:Stage3ProjectMacroPluginInputs, ?output:CompilationRequestOutput, ?buildDeclarations:Array<String>,
			?genericBuildDeclarations:Array<String>):ProjectMacroPluginRequest {
		final repoRoot = Stage3PathSupport.inferRepoRootForScripts();
		if (repoRoot.length == 0)
			throw "cannot locate the hxhx sources that project macro plugins are built with (set HXHX_REPO_ROOT)";
		final cacheRoot = inputs.cacheRoot.length > 0 ? inputs.cacheRoot : ProjectMacroPluginCache.defaultRoot();
		if (cacheRoot == null)
			throw "no cache directory for project macro plugins (set HOME or pass --hxhx-macro-cache <dir>)";
		return {
			declarations: declarations,
			initDeclarations: initDeclarations,
			buildDeclarations: buildDeclarations,
			genericBuildDeclarations: genericBuildDeclarations,
			hookRunner: hookRunner,
			macroClassPaths: inputs.macroClassPaths,
			classPaths: inputs.classPaths,
			defines: inputs.defines,
			cwd: inputs.cwd,
			supportClassPath: haxe.io.Path.join([repoRoot, "packages", "hxhx-core", "src"]),
			contextClassPath: haxe.io.Path.join([repoRoot, "packages", "hxhx-core", "macro_plugin_std"]),
			runtimeSourceDirectories: EmitterStage.stage3RuntimeSourceDirectories(),
			cacheRoot: cacheRoot,
			compilerIdentity: hxhxmacrohost.NativeMacroModuleHostIdentity.executableDigest(),
			ocamlVersion: hxhxmacrohost.NativeMacroModuleHostIdentity.ocamlVersion(),
			compiler: {
				program: Sys.programPath(),
				leadingArgs: ["--hxhx-stage3"]
			},
			dune: "dune",
			ocamlopt: "ocamlopt",
			artifactKind: hxhx.macro.InProcMacroRuntime.pluginArtifactKind(),
			lockTimeoutSeconds: 1900.0,
			buildTimeoutSeconds: buildTimeoutSeconds(),
			progress: line -> CompilationRequestOutput.writeStdoutLine(output, line)
		};
	}
}

/**
	The session the expression macro pass sees while project macros are recorded, then dispatched.

	While recording, a selected call with a supported declaration is recorded and left in place;
	every other request goes to the real session. After `finishRecording`, a declaration with an
	unsupported shape, or every recorded declaration when the plugin could not be provided, gets
	its reason; the rest reach the real session, which runs them through the loaded plugin.
	A standard-library declaration is never recorded: it gets its own reason in every pass.
**/
private class ProjectMacroCallDispatch {
	public final recorded = new Array<String>();

	/** Declarations a call needed in the last round that the loaded plugin does not provide. */
	public final missing = new Array<String>();

	var provided = new Array<String>();
	final failedByDeclaration = new haxe.ds.StringMap<String>();

	final target:MacroRuntimeSession;
	final unavailableReason:Null<String>;
	final isStandardLibraryDeclaration:TyDeclarationInfo->Bool;
	final isMacroCompilation:Bool;
	var recording = true;
	var failure:Null<String> = null;

	public function new(target:MacroRuntimeSession, unavailableReason:Null<String>, isStandardLibraryDeclaration:TyDeclarationInfo->Bool,
			isMacroCompilation:Bool) {
		this.target = target;
		this.unavailableReason = unavailableReason;
		this.isStandardLibraryDeclaration = isStandardLibraryDeclaration;
		this.isMacroCompilation = isMacroCompilation;
	}

	public function finishRecording(failure:Null<String>, provided:Array<String>):Void {
		this.provided = provided.copy();
		missing.resize(0);
		recording = false;
		this.failure = failure;
	}

	public function addProvided(declarations:Array<String>):Void {
		for (key in declarations) {
			if (key == null || key.length == 0)
				continue;
			if (provided.indexOf(key) < 0)
				provided.push(key);
			failedByDeclaration.remove(key);
		}
	}

	public function recordFailure(declarations:Array<String>, reason:String):Void {
		for (key in declarations)
			if (key != null && key.length > 0)
				failedByDeclaration.set(key, reason);
	}

	public function session():MacroRuntimeSession {
		return {
			run: target.run,
			interp: target.interp,
			runHook: target.runHook,
			runTypeNotFoundHook: target.runTypeNotFoundHook,
			expandExpr: target.expandExpr,
			expandSelected: expandSelected,
			loadProjectMacroPlugin: target.loadProjectMacroPlugin,
			loadAdditionalProjectMacroPlugin: (artifactPath, pluginId) -> {
				if (target.loadAdditionalProjectMacroPlugin != null)
					return target.loadAdditionalProjectMacroPlugin(artifactPath, pluginId);
				return target.loadProjectMacroPlugin(artifactPath, pluginId);
			},
			loadInitMacroPlugin: target.loadInitMacroPlugin,
			runInitDeclaration: target.runInitDeclaration,
			loadBuildMacroPlugin: target.loadBuildMacroPlugin,
			runBuildDeclaration: target.runBuildDeclaration,
			runGenericBuildDeclaration: target.runGenericBuildDeclaration,
			close: target.close
		};
	}

	function expandSelected(request:ExprMacroDispatchRequest):ExprMacroDispatchResult {
		final declaration = request.getDeclaration();
		final key = declaration.getOwner().getCanonicalName() + "." + declaration.getSignature().getName();
		if (isStandardLibraryDeclaration(declaration)) {
			final stdlibResult = hxhx.macro.StdlibExprMacros.tryExpand(key, request, isMacroCompilation);
			if (stdlibResult != null)
				return stdlibResult;
			return Unavailable("standard-library macro `"
				+ key
				+ "` is not a project macro; ordinary typing checks the call and the target backend lowers it");
		}
		final source = target.interp == null ? declaration.getSourceDeclaration() : hxhx.macro.HxhxMacroInterpRunner.bindingSource(request);
		final unsupported = source == null ? "project macro declaration `" + key +
			"` has no source declaration" : backend.ocaml.Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape(key, source);
		if (unsupported != null)
			return Unavailable(unsupported);
		// A wrong argument is a compile error at the call (as upstream), whether or not a plugin can run it.
		hxhx.macro.ProjectMacroArguments.bind(key, source, request.getArguments(), request.getFilePath());
		// The expression plugin compiles ordinary methods in the owner's module too.
		// Replace the call in that copy alone. Its syntax arguments must never execute as
		// runtime values, and a helper reached by a macro must still fail at the call.
		if (isMacroCompilation) {
			final typer = request.getTyper();
			if (typer != null
				&& typer.context.hasDefine("ocaml_plugin_register_macro")
				&& typer.context.hasDefine(backend.ocaml.Stage3OcamlMacroPluginEntry.DECLARATIONS_DEFINE)) {
				// Context.error has the same call-site result as an unexpanded macro
				// (TyMacroCallSignature). A fresh generic result would force the target
				// method to resolve fields on an unbound parameter while typing the plugin.
				final range = request.getCallRange();
				final pos = if (range == null || range.isUnknown()) {
					HxExpr.ECall(HxRootedPath.expression("haxe.macro.Context.currentPos"), []);
				} else {
					final facts = HxExpr.EAnon(["file", "min", "max"], [EString(range.getFile()), EInt(range.getMin()), EInt(range.getMax())]);
					HxExpr.ECall(HxRootedPath.expression("haxe.macro.Context.makePosition"), [facts]);
				};
				final message = HxExpr.EString("macro-in-macro: macro code cannot call " + key);
				return Expanded(ECall(HxRootedPath.expression("haxe.macro.Context.error"), [message, pos], range));
			}
		}
		if (unavailableReason != null)
			return Unavailable(unavailableReason);
		// Eager, generated and lazily discovered calls share this dispatch.
		// Interpreted calls execute once, without recording or replaying a pass.
		if (target.interp != null) {
			try {
				target.interp.ensure([key], "expr");
			} catch (error:String) {
				return Unavailable(error);
			} catch (error:haxe.Exception) {
				return Unavailable(error.message);
			}
			return target.expandSelected(request);
		}
		if (recording) {
			if (recorded.indexOf(key) < 0)
				recorded.push(key);
			return Unavailable(Stage3ProjectMacroPlugins.RECORDED_REASON);
		}
		if (failedByDeclaration.exists(key))
			return Unavailable("the project macro plugin is unavailable: " + failedByDeclaration.get(key));
		if (failure != null && recorded.indexOf(key) >= 0)
			return Unavailable("the project macro plugin is unavailable: " + failure);
		if (failure == null && provided.indexOf(key) < 0) {
			// A call in code defined by a macro of this round; the next round provides it.
			if (missing.indexOf(key) < 0)
				missing.push(key);
			return Unavailable("no loaded project macro plugin provides declaration " + key);
		}
		return target.expandSelected(request);
	}
}
