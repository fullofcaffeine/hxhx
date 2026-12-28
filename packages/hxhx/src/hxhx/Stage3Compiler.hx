package hxhx;

import hxhx.runtime.NullableRuntimeString;
import haxe.io.Eof;
import hxhx.Stage1Compiler.Stage1Args;
#if !hxhx_stage0_no_external_macro_host
import hxhx.macro.MacroHostClient;
#end
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;

/**
	Stage 3 native compiler lane (`--hxhx-stage3`).

	Last audited: 2026-03-03.

	Why
	- Stage 1 proves we can parse and resolve modules without delegating to Stage0 `haxe`,
	  but it intentionally stops at `--no-output`.
	- Stage 3 is the first rung where `hxhx` behaves like a *real compiler*:
	  parse → resolve → type → emit target code → build an executable.
	- This lane is the native orchestration entrypoint for builtin backends and
	  plugin-backed backend dispatch during Stage3 workflows.

	What (today)
	- Supports the Stage3 CLI surface:
	  - `-cp <dir>` / `-p <dir>` (repeatable)
	  - `-main <Dotted.TypeName>`
	  - `-C / --cwd` (affects relative `-cp` and `--hxhx-out`)
	  - `.hxml` expansion (via `Stage1Args`)
	  - Stage3 control flags (`--hxhx-backend`, `--hxhx-no-emit`, `--hxhx-no-run`, etc.)
	- Adds one Stage3 output flag:
	  - `--hxhx-out <dir>`: where emitted `.ml` and the built executable are written
	- Runs the Stage 2/3 pipeline from `packages/hxhx-core`:
	  - `ResolverStage.parseProject` (transitive import closure)
	  - `TyperStage.typeModule` (native typing lane)
	  - backend selection + dispatch (`BackendRegistry`, provider/manifest resolution)
	  - `EmitterStage.emitToDir` when using the bootstrap OCaml emitter lane

	Runtime integration boundary
	- Stage3 orchestration does not own portable/metal runtime-plan reporting.
	- Reflaxe runtime planning/report artifacts are generated in the backend/runtime
	  pipeline (`RuntimeCopier`/`OcamlCompiler`), while Stage3 bootstrap OCaml output
	  owns only the local emit/copy/link behavior in `EmitterStage.emitToDir`.

	Non-goals
	- Full macro integration (`@:build`, typed AST transforms, etc.) is Stage 4.
	- Full Haxe typing is beyond this bring-up rung.

	Gotchas
	- This is an internal bootstrap flag: it must never be forwarded to stage0 `haxe`.
	- Backend availability depends on the selected lane (builtin registry and/or
	  plugin manifest/provider inputs).
**/
class Stage3Compiler {
	static function error(msg:String):Int {
		Sys.println("hxhx(stage3): " + msg);
		return 2;
	}

	static function haxeDiagnosticError(msg:String):Int {
		Sys.stderr().writeString(msg + "\n");
		Sys.stderr().flush();
		return 1;
	}

	static function hasFlag(args:Array<String>, flag:String):Bool {
		return Stage3Args.hasFlag(args, flag);
	}

	static function parseGlobalStage3Flags(args:Array<String>) {
		return Stage3Args.parseGlobalStage3Flags(args);
	}

	static inline function hasConfiguredExternalMacroHostExe():Bool {
		#if hxhx_stage0_no_external_macro_host
		return false;
		#else
		return MacroHostClient.resolveMacroHostExePath().length > 0;
		#end
	}

	/**
		Extract `--wait <mode>` from raw Stage3 args.

		Why
		- Upstream display clients (`haxeserver`) launch a long-lived compiler process
		  with `--wait stdio` and send framed requests over stdin.
		- Stage3 must peel this flag *before* `.hxml` expansion so it can switch from
		  "single compile invocation" mode into "request server" mode.

		What
		- Returns one optional wait mode plus all remaining args.
		- Multiple `--wait` flags are rejected as invalid.
	**/
	static function parseWaitMode(args:Array<String>) {
		return Stage3WaitServer.parseWaitMode(args);
	}

	/**
		Extract `--connect <mode>` from raw Stage3 args.

		Why
		- Upstream compiler-server clients can issue one-shot requests with `--connect`.
		- Stage3 needs a non-delegating path for that request flow, especially for display-style
		  requests that are issued against a long-lived `--wait <host:port>` server.

		What
		- Returns one optional connect mode plus all remaining args.
		- Multiple `--connect` flags are rejected as invalid.
	**/
	static function parseConnectMode(args:Array<String>) {
		return Stage3WaitServer.parseConnectMode(args);
	}

	static function targetDefineForBackend(backendId:String):String {
		return Stage3Args.targetDefineForBackend(backendId);
	}

	static function findTargetOutputFileHint(args:Array<String>, backendId:String):Null<String> {
		return Stage3Args.findTargetOutputFileHint(args, backendId);
	}

	static function findTargetOutputDirectoryHint(args:Array<String>, backendId:String):Null<String> {
		return Stage3Args.findTargetOutputDirectoryHint(args, backendId);
	}

	static function runWaitStdio(baseArgs:Array<String>):Int {
		return Stage3WaitServer.runWaitStdio(baseArgs, runRequest, error);
	}

	/**
		Run Stage3 as a persistent `--wait <host:port>` socket server.

		Implementation note
		- This path uses a small OCaml runtime bridge (`HxHxCompilerServer`) because the current
		  bootstrap codegen does not yet support `sys.net.Socket` property access (`input`/`output`)
		  from Stage3 Haxe code.
		- The bridge only accepts socket frames and returns response bytes. Haxe decodes every
		  ordinary compile or display request and sends it through the shared dispatcher.
	**/
	static function runWaitSocket(mode:String, baseArgs:Array<String>):Int {
		return Stage3WaitServer.runWaitSocket(mode, baseArgs, runRequest, error);
	}

	/**
		Execute a one-shot Stage3 `--connect <host:port>` request.

		Implementation note
		- The socket transport itself is handled by `HxHxCompilerServer.connect`.
		- Stage3 prepares the request payload and preserves existing response formatting behavior.
	**/
	static function runConnect(connectMode:String, requestArgs:Array<String>):Int {
		return Stage3WaitServer.runConnect(connectMode, requestArgs, error);
	}

	static function isTrueEnv(name:String):Bool {
		final v = trim(Sys.getEnv(name));
		return v == "1" || v == "true" || v == "yes";
	}

	static function formatException(e:TyperError):String {
		return Stage3DiagnosticsSupport.formatException(e);
	}

	static function rawTyperDiagnostic(e:TyperError):Null<String> {
		return Stage3DiagnosticsSupport.rawTyperDiagnostic(e);
	}

	static function formatDynamicException(e:Dynamic):String {
		return Stage3DiagnosticsSupport.formatDynamicException(e);
	}

	/**
		Seal explicit macro-file registrations before publishing dependency facts.

		Raw paths remain request-owned in `MacroState`; the observer passed to core
		contains only path/content revisions.
	**/
	static function recordDependencySnapshot(requestContext:CompilationRequestContext, modules:Array<TypedModule>, typerIndex:TyperIndex, backendId:String,
			definesMap:haxe.ds.StringMap<String>, cwd:String):Null<String> {
		if (!requestContext.dependencyObservationEnabled())
			return null;
		try {
			requestContext.recordDependencySnapshot(modules, typerIndex, backendId, definesMap, Stage3MacroFileDependencySupport.collect(cwd));
			return null;
		} catch (e:String) {
			return e;
		} catch (e:haxe.Exception) {
			return e.message;
		}
	}

	static function absFromCwd(cwd:String, path:String):String {
		return Stage3PathSupport.absFromCwd(cwd, path);
	}

	static function collectBackendResources(specs:Array<String>, cwd:String):Array<backend.BackendResource> {
		final out = new Array<backend.BackendResource>();
		for (spec in specs) {
			if (spec == null || spec.length == 0)
				continue;
			final separator = spec.lastIndexOf("@");
			final filePart = separator >= 0 ? spec.substr(0, separator) : spec;
			final namePart = separator >= 0 ? spec.substr(separator + 1) : haxe.io.Path.withoutDirectory(filePart);
			if (filePart.length == 0 || namePart.length == 0)
				throw "invalid --resource spec: " + spec;
			final path = absFromCwd(cwd, filePart);
			if (!sys.FileSystem.exists(path))
				throw "resource file not found: " + path;
			out.push({name: namePart, data: sys.io.File.getBytes(path)});
		}
		return out;
	}

	/**
		Infer a module/type root from a `--display <path@mode>` request.

		Why
		- Upstream display server calls often omit `-main` and rely on `--display <file@...>`.
		- Stage3 previously treated those invocations as "missing -main", which blocked display
		  fixture execution under non-delegating `hxhx` paths.

		How
		- Parse the file part before `@`.
		- Resolve it against classpaths to derive a dotted module path (`src/a/b/Main.hx` -> `a.b.Main`).
		- Fallback to file basename when classpath matching is not possible.
	**/
	#if !hxhx_stage0_no_display
	static function inferMainFromDisplayRequest(displayRequest:String, classPaths:Array<String>, cwd:String):String {
		return Stage3PathSupport.inferMainFromDisplayRequest(displayRequest, classPaths, cwd);
	}
	#end

	static function trim(s:String):String {
		return NullableRuntimeString.trimToEmpty(s);
	}

	static function parseDelimitedList(raw:String):Array<String> {
		return Stage3MacroHostSupport.parseDelimitedList(raw);
	}

	static function dispatchOnTypeNotFoundHooks(macroSession:Null<MacroRuntimeSession>, typePath:String, ?output:CompilationRequestOutput):Bool {
		return Stage3BuildMacroSupport.dispatchOnTypeNotFoundHooks(macroSession, typePath, output);
	}

	static function runOne(args:Array<String>, requestContext:CompilationRequestContext):Int {
		final requestOutput = requestContext.output;
		requestContext.registerCleanup("compiler-static-state", CompilerRequestStaticState.reset);
		CompilerRequestStaticState.reset();
		requestContext.registerCleanup("macro-state", hxhx.macro.MacroState.reset);
		hxhx.macro.MacroState.reset();
		requestContext.registerCleanup("backend-plugin-state", Stage3BackendPluginSupport.resetRequestState);
		Stage3BackendPluginSupport.resetRequestState();
		inline function error(msg:String):Int {
			requestOutput.stdoutLine("hxhx(stage3): " + msg);
			return 2;
		}
		inline function haxeDiagnosticError(msg:String):Int {
			requestOutput.stderrLine(msg);
			return 1;
		}

		// Extract stage3-only flags before passing the remainder to `Stage1Args`.
		final g = try {
			parseGlobalStage3Flags(args);
		} catch (e:String) {
			return error(e);
		}
		final outDir = g.outDir;
		final backendId = g.backendId;
		final macroRuntimeMode = try {
			MacroRuntimeMode.resolve(g.macroRuntimeMode);
		} catch (e:String) {
			return error(e);
		}
		var typeOnly = g.typeOnly;
		var noEmit = g.noEmit;
		var noRun = g.noRun;
		if (requestContext.isServerRequest && !noRun)
			return error("server compile requests must currently include --hxhx-no-run so target program output cannot escape the client response");
		final customizations = try {
			Stage3CustomizationSupport.normalize(g.customizations);
		} catch (e:String) {
			return error(e);
		}
		final rest = g.rest;
		if (!requestContext.checkpoint("setup"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		MacroRuntimeMode.emitMarker(macroRuntimeMode, requestOutput);
		final targetOutputHintRaw = findTargetOutputFileHint(rest, backendId);
		final targetOutputDirHintRaw = findTargetOutputDirectoryHint(rest, backendId);

		// Stage3 bring-up is intentionally stricter than a full `haxe` CLI, but it needs to be able to
		// *attempt* upstream-ish hxmls (e.g. Gate1 `compile-macro.hxml`) without failing immediately on
		// non-essential flags. We therefore use Stage1Args in a small permissive mode that ignores
		// a curated set of known upstream flags (e.g. `--interp`, `--debug`, `--dce`, `--resource`).
		final parsed = Stage1Args.parse(rest, true);
		if (parsed == null)
			return 2;
		final parsedDefines = Stage1Args.getDefines(parsed);
		final parsedNoOutput = Stage1Args.getNoOutput(parsed);
		final parsedMain = Stage1Args.getMain(parsed);
		final parsedRoots = Stage1Args.getRoots(parsed);
		final parsedMacros = Stage1Args.getMacros(parsed);
		final parsedResourceSpecs = Stage1Args.getResourceSpecs(parsed);
		final parsedCwd = Stage1Args.getCwd(parsed);
		final parsedClassPaths = Stage1Args.getClassPaths(parsed);
		final parsedLibs = Stage1Args.getLibs(parsed);
		final parsedHadCmd = Stage1Args.getHadCmd(parsed);
		final parsedCmdCommands = Stage1Args.getCmdCommands(parsed);
		final parsedHadRun = Stage1Args.getHadRun(parsed);
		final parsedRunArgs = Stage1Args.getRunArgs(parsed);

		// Respect upstream `--no-output` by treating it as “no emit” in bring-up.
		//
		// Override rule
		// - If the caller explicitly provides `--hxhx-out <dir>`, treat that as an explicit request
		//   to emit/build even if the `.hxml` contains `--no-output` (some Stage3 examples share
		//   `.hxml` files with stage0 paths where `--no-output` is desirable).
		if (outDir.length == 0)
			noEmit = noEmit || parsedNoOutput;

		// Upstream allows invocations without `-main`:
		// - "macro-only" compilation (`--macro ...`) and/or
		// - compile-time suites that pass "dot paths" as positional args (type/module roots).
		//
		// Stage3 bring-up supports this by deriving resolver roots in this priority order:
		// 1) explicit `-main`
		// 2) positional roots (`<pack.TypeName>` args)
		// 3) first `--macro` entrypoint's type path (before the final `.method(...)`)
		final initialRoots = Stage3Args.initialRoots(parsedMain, parsedRoots, parsedMacros);
		if (initialRoots.missingMainFromMacro)
			return error("missing -main <TypeName>");
		final roots0 = initialRoots.roots;
		final displayRequest = Stage1Args.getDisplayRequest(parsed);

		// Type-only mode is intended to answer “how far does the typer get?” without requiring a
		// working macro host. Upstream-ish workloads (e.g. `tests/unit/compile-macro.hxml`) often
		// include `--macro` directives which are essential for *real* compilation, but are not
		// necessary to diagnose missing parser/typer coverage.
		//
		// We therefore skip macros entirely when `--hxhx-type-only` is enabled.
		//
		// Note: This is a bring-up behavior. The Gate1 “non-delegating” acceptance run will
		// require real macro execution; type-only is only for diagnostics.
		if (typeOnly && parsedMacros.length > 0) {
			for (i in 0...parsedMacros.length) {
				requestOutput.stdoutLine("macro_skipped[" + i + "]=" + parsedMacros[i]);
			}
		}

		// Stage4 bring-up: expression macro allowlist.
		//
		// These are call sites in *normal code* (not CLI `--macro`) that we will attempt to expand
		// before typing by asking the macro host for a replacement expression snippet.
		final exprMacros = Stage3MacroHostSupport.exprMacroAllowlistFromEnv();

		var macroSession:Null<MacroRuntimeSession> = null;

		final hostCwd = try Sys.getCwd() catch (_:String) ".";
		final cwd = absFromCwd(hostCwd, parsedCwd);
		if (!sys.FileSystem.exists(cwd) || !sys.FileSystem.isDirectory(cwd)) {
			return error("cwd is not a directory: " + cwd);
		}

		if (roots0.length == 0 && displayRequest != null && displayRequest.length > 0) {
			#if hxhx_stage0_no_display
			return error("display requests unavailable in stage0 no-display profiling lane");
			#else
			final inferred = inferMainFromDisplayRequest(displayRequest, parsedClassPaths, cwd);
			if (inferred.length > 0)
				roots0.push(inferred);
			#end
		}

		if (roots0.length == 0) {
			// Some upstream `.hxml` units are "command only" (e.g. Flash's `-cmd compc ...`) and do
			// not invoke the Haxe compiler in a way that produces a `-main`.
			//
			// For Stage3 bring-up we do not execute `-cmd`/`--cmd`; treat these units as skipped so
			// diagnostic runners can still traverse the rest of the multi-unit file.
			final commandOnlyError = Stage3RunSupport.runCommandOnlyUnit(parsedHadCmd, parsedCmdCommands, cwd, requestOutput);
			if (commandOnlyError != null)
				return error(commandOnlyError);
			return 0;
		}
		// This request has selected compiler roots and will enter shared typing.
		// Command-only, display, and server-control requests never make this promise.
		requestContext.requireDependencySnapshot();

		final outAbs = absFromCwd(cwd, (outDir.length > 0 ? outDir : "out_stage3"));
		final finalOutputFileHint = if (targetOutputHintRaw != null && targetOutputHintRaw.length > 0) {
			haxe.io.Path.isAbsolute(targetOutputHintRaw) ? haxe.io.Path.normalize(targetOutputHintRaw) : absFromCwd(cwd, targetOutputHintRaw);
		} else {
			null;
		}
		final finalBackendOutputDir = if (targetOutputDirHintRaw != null && targetOutputDirHintRaw.length > 0) {
			haxe.io.Path.isAbsolute(targetOutputDirHintRaw) ? haxe.io.Path.normalize(targetOutputDirHintRaw) : absFromCwd(cwd, targetOutputDirHintRaw);
		} else {
			outAbs;
		}
		final outputPaths = try {
			requestContext.prepareOutput(outAbs, finalBackendOutputDir, finalOutputFileHint);
		} catch (e:haxe.io.Error) {
			return error("could not prepare request output: " + Std.string(e));
		} catch (e:String) {
			return error("could not prepare request output: " + e);
		} catch (e:haxe.Exception) {
			return error("could not prepare request output: " + formatDynamicException(e));
		}
		final backendResources = try {
			collectBackendResources(parsedResourceSpecs, cwd);
		} catch (e:String) {
			return error(e);
		}

		// Macro state exists even in non-macro runs; it is a no-op unless the macro host calls back.
		final libsResolved = try {
			Stage3SetupSupport.resolveLibraries(parsedLibs, cwd, macroRuntimeMode != MacroRuntimeMode.INTERP);
		} catch (e:String) {
			if (macroRuntimeMode != MacroRuntimeMode.INTERP)
				throw e;
			return error(e);
		};
		if (isTrueEnv("HXHX_TRACE_STAGE3_DRIVER")) {
			requestOutput.stdoutLine("stage3_driver=libs_resolved count=" + libsResolved.length);
			for (i in 0...libsResolved.length) {
				final spec = libsResolved[i];
				requestOutput.stdoutLine("stage3_driver=lib[" + i + "].class_paths=" + spec.classPaths.join("|"));
				requestOutput.stdoutLine("stage3_driver=lib[" + i + "].unknown_args=" + spec.unknownArgs.join("|"));
			}
		}
		final libDefines = Stage3SetupSupport.collectLibraryDefines(libsResolved);
		final allDefines = parsedDefines.concat(libDefines);
		hxhx.macro.MacroState.seedFromCliDefines(allDefines);
		final macroStdPaths = Stage3SetupSupport.collectMacroStdPaths(cwd);
		final backendTargetDefine = targetDefineForBackend(backendId);
		hxhx.macro.MacroState.seedCompilerConfiguration(args, macroStdPaths, backendTargetDefine);
		hxhx.macro.MacroState.setGeneratedHxDir(haxe.io.Path.join([outputPaths.workingOutDir, "_gen_hx"]));

		final libMacros = Stage3SetupSupport.collectLibraryMacros(libsResolved);
		final runHaxelibMacros = isTrueEnv("HXHX_RUN_HAXELIB_MACROS");

		final macroHostClassPaths = Stage3SetupSupport.macroHostClassPaths(parsedClassPaths, libsResolved, cwd);
		final macroStandardRoot = Stage1Args.getStandardLibraryRoot(parsed).length == 0 ? "" : absFromCwd(cwd, Stage1Args.getStandardLibraryRoot(parsed));

		if (!requestContext.checkpoint("macros"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		final hadConfiguredExternalMacroHost = hasConfiguredExternalMacroHostExe();
		#if hxhx_stage0_no_expr_macros
		final cliMacroRun = Stage3MacroHostSupport.runCliMacrosIfNeeded(macroRuntimeMode, typeOnly, hadConfiguredExternalMacroHost, parsedMacros, exprMacros,
			runHaxelibMacros, libMacros, macroHostClassPaths, requestOutput, cwd);
		#else
		final preMacroClassPaths = Stage3SetupSupport.projectClassPaths({
			explicitPaths: Stage1Args.getExplicitClassPaths(parsed),
			libraries: libsResolved,
			cwd: cwd,
			standardRoot: Stage1Args.getStandardLibraryRoot(parsed),
			targetDefine: backendTargetDefine
		});
		final preMacroDefines = try {
			Stage3SetupSupport.buildDefinesMap(allDefines, backendTargetDefine, backendId);
		} catch (e:String) {
			return error(e);
		}
		hxhx.macro.MacroState.setCompilationDefines(preMacroDefines);
		final preMacroClassPathLists = Stage3ProjectMacroPlugins.classPathsFor(preMacroClassPaths, hxhx.macro.MacroState.getGeneratedHxDir(),
			macroStandardRoot);
		final initMacroInputs:Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs = {
			macroClassPaths: preMacroClassPathLists.macroClassPaths,
			classPaths: preMacroClassPathLists.keyClassPaths,
			defines: allDefines,
			cwd: cwd,
			cacheRoot: g.macroCacheRoot.length == 0 ? "" : absFromCwd(cwd, g.macroCacheRoot),
			standardRoot: macroStandardRoot
		};
		final cliMacroRun = Stage3InitMacroPlugins.runCliMacrosIfNeeded(macroRuntimeMode, typeOnly, hadConfiguredExternalMacroHost,
			requestContext.isServerRequest, g.macroClassPaths.length > 0, parsedMacros, exprMacros, runHaxelibMacros, libMacros, macroHostClassPaths,
			initMacroInputs, requestOutput);
		#end
		if (cliMacroRun.error != null) {
			return error(cliMacroRun.error);
		}
		macroSession = cliMacroRun.session;
		final deferProjectBuildMacros = #if hxhx_stage0_no_expr_macros false #else (!typeOnly
			&& MacroRuntimeMode.supportsProjectMacros(macroRuntimeMode)) #end;
		final buildMacroPreparer = new Stage3BuildMacroPreparer(macroRuntimeMode, typeOnly, hadConfiguredExternalMacroHost, macroHostClassPaths,
			requestContext, macroSession, deferProjectBuildMacros, cwd);
		function closeMacroSession():Void {
			buildMacroPreparer.close();
			macroSession = null;
		}
		requestContext.registerCleanup("macro-session", closeMacroSession);

		final classPaths = Stage3SetupSupport.projectClassPaths({
			explicitPaths: Stage1Args.getExplicitClassPaths(parsed),
			libraries: libsResolved,
			cwd: cwd,
			standardRoot: Stage1Args.getStandardLibraryRoot(parsed),
			targetDefine: backendTargetDefine
		});
		// A macro compilation (`--hxhx-macro-classpath`, used for project-macro plugin builds) compiles
		// those classpaths' modules with `macro` and `eval` defined; every request compiles
		// `haxe.macro.*` that way.
		final macroContext = g.macroClassPaths.length == 0 ? MacroCompilationContext.standardMacroModulesOnly() : MacroCompilationContext.forMacroClassPaths([
			for (path in g.macroClassPaths)
				absFromCwd(cwd, path)
		], classPaths);

		// Defines available for conditional compilation filtering.
		//
		// Notes
		// - CLI `-D` defines were seeded into MacroState at the start of the run.
		// - Macro-time `Compiler.define(...)` calls (reverse RPC) also populate MacroState.
		// - ResolverStage will use this map to strip inactive `#if` branches before parsing.
		final definesMap = try {
			Stage3SetupSupport.buildDefinesMap(allDefines, backendTargetDefine, backendId);
		} catch (e:String) {
			closeMacroSession();
			return error(e);
		}
		// Project macros see these defines through haxe.macro.Context (defined, parse).
		hxhx.macro.MacroState.setCompilationDefines(definesMap);

		// A project-macro plugin build compiles the classes that declare its listed expression/init macros
		// (plus `haxe.macro.Context` when hook dispatch is enabled).
		final roots = roots0.concat(hxhx.macro.MacroState.listIncludedModules())
			.concat(backend.ocaml.Stage3OcamlMacroPluginEntry.ownerTypePathsFor(definesMap.get(backend.ocaml.Stage3OcamlMacroPluginEntry.DECLARATIONS_DEFINE),
				definesMap.get(backend.ocaml.Stage3OcamlMacroPluginEntry.INIT_DECLARATIONS_DEFINE),
				backend.ocaml.Stage3OcamlMacroPluginEntry.hookRunnerEnabled(definesMap.get(backend.ocaml.Stage3OcamlMacroPluginEntry.HOOK_RUNNER_DEFINE)),
				definesMap.get(backend.ocaml.Stage3OcamlMacroPluginEntry.BUILD_DECLARATIONS_DEFINE),
				definesMap.get(backend.ocaml.Stage3OcamlMacroPluginEntry.GENERIC_BUILD_DECLARATIONS_DEFINE)));
		if (!requestContext.checkpoint("resolution"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		// Drain modules defined by `--macro` initialization (`Context.defineModule` / `defineType`)
		// before resolution so explicit `import pack.Generated;` statements resolve cleanly and
		// generated modules' own imports are included in the module graph.
		final initDefinedModules = hxhx.macro.MacroState.drainDefinedModules();
		final resolved = try {
			if (noEmit && !typeOnly)
				ResolverStage.parseProjectRootsShallow(classPaths, roots, definesMap, requestContext.sourceProvider, macroContext, initDefinedModules)
			else
				ResolverStage.parseProjectRoots(classPaths, roots, definesMap, requestContext.sourceProvider, macroContext, initDefinedModules);
		} catch (e:TyperError) {
			closeMacroSession();
			return error("resolve failed: " + formatException(e));
		} catch (e:String) {
			closeMacroSession();
			return error("resolve failed: " + e);
		}
		if (resolved.length == 0)
			return error("resolver returned an empty module graph");
		if (!requestContext.checkpoint("typing"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		requestOutput.stdoutLine("resolved_modules=" + resolved.length);
		if (backendId == "java-native") {
			final overloadDiagnostic = JavaNoEmitDiagnostics.overloadCollisionDiagnosticForResolved(resolved);
			if (overloadDiagnostic != null) {
				closeMacroSession();
				return haxeDiagnosticError(overloadDiagnostic);
			}
		}
		if (backendId == "cs-native") {
			final csDiagnostic = CSharpNoEmitDiagnostics.diagnosticForResolved(resolved);
			if (csDiagnostic != null) {
				closeMacroSession();
				return haxeDiagnosticError(csDiagnostic);
			}
		}

		// Build macros must prepare roots and later lazy modules through the same request-owned owner.
		// A module becomes visible to typing only after any generated members have been merged.
		var resolvedForTyping:Array<ResolvedModule>;
		try {
			resolvedForTyping = buildMacroPreparer.prepareAll(resolved);
		} catch (failure:Stage3BuildMacroPreparationError) {
			closeMacroSession();
			if (failure.cancelled)
				return CompilationRequestContext.CANCELLED_EXIT_CODE;
			return error(failure.message);
		}

		// Expression macro expansion pass (pre-typing), owned by Stage3ExprMacroPass.
		//
		// The request's header index and loader are built first (marking the resolved modules) and
		// stay outside the expansion error handling, as before the pass existed. The pass then serves
		// registered exact-text expressions, selects other calls by their `macro` declaration, and
		// reports selected calls no executor can run; such a call fails the compile unless its declaration is in the
		// standard library (see Stage3ProjectMacroPlugins).
		//
		// Every non-type-only compile runs the pass, because the built-in date macros are always
		// allowlisted. The scope-gap count describes the walker's coverage (standard-library switch
		// scopes produce gaps in every program), so it is printed only under HXHX_TRACE_EXPR_MACROS.
		#if !hxhx_stage0_no_expr_macros
		final projectMacroClassPathLists = Stage3ProjectMacroPlugins.classPathsFor(classPaths, hxhx.macro.MacroState.getGeneratedHxDir(), macroStandardRoot);
		final projectMacroInputs:Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs = {
			macroClassPaths: projectMacroClassPathLists.macroClassPaths,
			classPaths: projectMacroClassPathLists.keyClassPaths,
			defines: hxhx.macro.ProjectMacroPluginCache.pluginDefines(allDefines),
			cwd: cwd,
			cacheRoot: g.macroCacheRoot.length == 0 ? "" : absFromCwd(cwd, g.macroCacheRoot),
			standardRoot: macroStandardRoot
		};
		final projectMacroPluginsUnavailable = Stage3ProjectMacroPlugins.unavailableReason(macroRuntimeMode, requestContext.isServerRequest,
			g.macroClassPaths.length > 0);
		final classBuildRunner = new Stage3ClassBuildRunner({
			runtimeMode: macroRuntimeMode,
			typeOnly: typeOnly,
			isServerRequest: requestContext.isServerRequest,
			isMacroCompilation: g.macroClassPaths.length > 0,
			macroContext: macroContext,
			requestContext: requestContext,
			pluginInputs: projectMacroInputs,
			ensureSession: buildMacroPreparer.ensureRuntimeSession
		});
		final genericBuildRunner = new Stage3GenericBuildRunner({
			runtimeMode: macroRuntimeMode,
			typeOnly: typeOnly,
			isServerRequest: requestContext.isServerRequest,
			isMacroCompilation: g.macroClassPaths.length > 0,
			macroContext: macroContext,
			requestContext: requestContext,
			pluginInputs: projectMacroInputs,
			ensureSession: buildMacroPreparer.ensureRuntimeSession
		});
		#end
		function openModuleLoader(index:TyperIndex):ModuleLoader {
			final loader = new ModuleLoader(classPaths, definesMap, index, function(typePath:String):Bool {
				return dispatchOnTypeNotFoundHooks(buildMacroPreparer.getSession(), typePath, requestOutput);
			},
				!noEmit, requestContext.sourceProvider, buildMacroPreparer.prepare, macroContext,
				#if hxhx_stage0_no_expr_macros null #else classBuildRunner.beforePublish #end, noEmit || typeOnly);
			#if !hxhx_stage0_no_expr_macros
			genericBuildRunner.bindToIndex(index, loader);
			buildMacroPreparer.getSession()?.interp?.bindProject(index, loader);
			#end
			if (parsedMacros.length > 0 || libMacros.length > 0)
				loader.noteInitializationMacros();
			return loader;
		}
		final expansionRequested = !typeOnly && exprMacros.length > 0;
		final expressionMacroSession = expansionRequested ? buildMacroPreparer.getSession() : null;
		if (expansionRequested && expressionMacroSession == null) {
			closeMacroSession();
			return error("expression macro expansion requested (HXHX_EXPR_MACROS), but no macro host session is available");
		}
		#if hxhx_stage0_no_expr_macros
		if (expressionMacroSession != null) {
			closeMacroSession();
			return error("expression macro expansion unavailable in stage0 profiling lane");
		}
		final macroPass = Stage3ExprMacroPass.expand(resolvedForTyping, Stage3ExprMacroPass.prepare(resolvedForTyping, openModuleLoader), null, exprMacros,
			openModuleLoader);
		#else
		final macroSetup = try {
			Stage3ExprMacroPass.prepare(resolvedForTyping, openModuleLoader);
		} catch (failure:Stage3BuildMacroPreparationError) {
			closeMacroSession();
			if (failure.cancelled)
				return CompilationRequestContext.CANCELLED_EXIT_CODE;
			return error(failure.message);
		} catch (e:TyperError) {
			final rawDiagnostic = rawTyperDiagnostic(e);
			if (rawDiagnostic != null) {
				closeMacroSession();
				return haxeDiagnosticError(rawDiagnostic);
			}
			throw e;
		}
		// Only the native plugin path needs to replay this pass. Interpreted
		// declarations load at the call site and keep their request's state.
		var preparedAfterRecording:Array<String> = [];
		var builtAfterRecording:Null<Stage3ClassBuildRunner.Stage3ClassBuildRunnerSnapshot> = null;
		var genericBuiltAfterRecording:Null<Stage3GenericBuildRunner.Stage3GenericBuildRunnerSnapshot> = null;
		final macroRerunCheckpoint:Stage3ProjectMacroPlugins.Stage3ProjectMacroRerunCheckpoint = {
			capture: function():Void {
				preparedAfterRecording = buildMacroPreparer.snapshotPreparedModules();
				builtAfterRecording = classBuildRunner.snapshotPreparedModules();
				genericBuiltAfterRecording = genericBuildRunner.snapshotState();
			},
			restore: function():Void {
				buildMacroPreparer.restorePreparedModules(preparedAfterRecording);
				classBuildRunner.restorePreparedModules(builtAfterRecording);
				genericBuildRunner.restoreState(genericBuiltAfterRecording);
			}
		};
		final macroPass = try {
			Stage3ProjectMacroPlugins.expand(resolvedForTyping, macroSetup, expressionMacroSession, exprMacros, openModuleLoader,
				projectMacroPluginsUnavailable, projectMacroInputs, requestOutput, macroRerunCheckpoint, g.macroClassPaths.length > 0);
		} catch (failure:Stage3BuildMacroPreparationError) {
			closeMacroSession();
			if (failure.cancelled)
				return CompilationRequestContext.CANCELLED_EXIT_CODE;
			return error(failure.message);
		} catch (e:TyperError) {
			closeMacroSession();
			final rawDiagnostic = rawTyperDiagnostic(e);
			if (rawDiagnostic != null)
				return haxeDiagnosticError(rawDiagnostic);
			return error("expression macro expansion failed: " + formatException(e));
		} catch (e:String) {
			closeMacroSession();
			return error("expression macro expansion failed: " + e);
		} catch (e:haxe.Exception) {
			closeMacroSession();
			return error("expression macro expansion failed: " + formatDynamicException(e));
		}
		#end
		resolvedForTyping = macroPass.modules;
		final typerIndex = macroPass.index;
		final moduleLoader = macroPass.loader;
		// Every production compile types with the request's module loader. Quotation lowering
		// depends on it: without a loader (`TyperContext.hasLoader`) it cannot resolve rooted paths
		// and falls back to plain identifier chains, which user names can capture.
		if (moduleLoader == null)
			return error("internal: Stage3 typing requires the request's module loader");
		if (expressionMacroSession != null) {
			requestOutput.stdoutLine("expr_macros_expanded=" + macroPass.expandedCount);
			if (hxhx.macro.MacroState.getContextUnsupported() > 0)
				requestOutput.stdoutLine("macro_context_unsupported=" + hxhx.macro.MacroState.getContextUnsupported());
			if (hxhx.macro.MacroState.getTypedExprBodyPlaceholders() > 0)
				requestOutput.stdoutLine("macro_typed_expr_body_placeholder=" + hxhx.macro.MacroState.getTypedExprBodyPlaceholders());
			if (macroPass.unexecuted.length > 0) {
				requestOutput.stdoutLine("expr_macros_unexecuted=" + macroPass.unexecuted.length);
				for (position in 0...macroPass.unexecuted.length) {
					final entry = macroPass.unexecuted[position];
					requestOutput.stdoutLine("expr_macro_unexecuted[" + position + "]=" + entry.filePath + ": " + entry.declaration + ": " + entry.reason);
				}
			}
			if (macroPass.lexicalGaps.length > 0 && isTrueEnv("HXHX_TRACE_EXPR_MACROS"))
				requestOutput.stdoutLine("expr_macro_scope_gaps=" + macroPass.lexicalGaps.length);
		}
		final unexecutedError = Stage3ProjectMacroPlugins.unexecutedError(macroPass.unexecuted, macroStandardRoot);
		if (unexecutedError != null) {
			closeMacroSession();
			return error(unexecutedError);
		}
		#if hxhx_stage0_no_expr_macros
		final lazyExpander:Null<Stage3LazyExprMacroExpander> = null;
		#else
		final lazyExpander = expressionMacroSession == null ? null : new Stage3LazyExprMacroExpander(typerIndex, moduleLoader, expressionMacroSession,
			exprMacros, macroPass.providedDeclarations, projectMacroPluginsUnavailable, projectMacroInputs, requestOutput, g.macroClassPaths.length > 0);
		#end

		// Stage3 diagnostic mode: type the full resolved graph (best-effort), then stop.
		//
		// Why
		// - Upstream-ish workloads can look like they "pass" if we only type the root module.
		// - Gate1 bring-up needs failures to move from "frontend seam" to "missing typer features".
		//
		// What
		// - Runs `TyperStage.typeModule` for every resolved module.
		// - Does not emit OCaml or build an executable.
		// - Still executes macro hooks (when present) so macro-side failures surface deterministically.
		if (typeOnly) {
			var typedCount = 0;
			final typedModulesForProgram = new Array<TypedModule>();
			var headerOnlyCount = 0;
			var parsedMethodsTotal = 0;
			var unsupportedExprsTotal = 0;
			var unsupportedFilesCount = 0;
			final traceUnsupported = isTrueEnv("HXHX_TRACE_UNSUPPORTED");
			final unsupportedTraceCounters = Stage3DiagnosticsSupport.newUnsupportedTraceCounters();
			final rootFilePath = ResolvedModule.getFilePath(ResolverStage.requestedRoot(resolved, roots));
			var rootTyped:Null<TypedModule> = null;
			// Worklist so the typer can lazily load modules on demand without typing duplicates.
			final toType = resolvedForTyping.copy();
			final typeOnlyResolvedPaths = new haxe.ds.StringMap<Bool>();
			for (existing in resolvedForTyping)
				typeOnlyResolvedPaths.set(ResolvedModule.getModulePath(existing), true);
			final typeOnlyQueuedPaths = new haxe.ds.StringMap<Bool>();
			for (existing in toType)
				typeOnlyQueuedPaths.set(ResolvedModule.getModulePath(existing), true);
			var cursor = 0;
			while (cursor < toType.length) {
				if (!requestContext.checkpoint("typing"))
					return CompilationRequestContext.CANCELLED_EXIT_CODE;
				final m = toType[cursor];
				cursor += 1;
				try {
					final pm = ResolvedModule.getParsed(m);
					final unsupportedInFile = Stage3DiagnosticsSupport.reportUnsupportedForParsedModule(pm, ResolvedModule.getFilePath(m),
						unsupportedFilesCount, traceUnsupported, unsupportedTraceCounters, requestOutput);
					unsupportedExprsTotal += unsupportedInFile;
					if (unsupportedInFile > 0)
						unsupportedFilesCount += 1;
					if (HxModuleDecl.getHeaderOnly(pm.getDecl())) {
						requestOutput.stdoutLine("header_only_file[" + headerOnlyCount + "]=" + ResolvedModule.getFilePath(m));
						headerOnlyCount += 1;
					}
					parsedMethodsTotal += Stage3DiagnosticsSupport.parsedMethodCount(pm);
					final typed = TyperStage.typeResolvedModule(m, typerIndex, moduleLoader, true);
					typedModulesForProgram.push(typed);
					if (ResolvedModule.getFilePath(m) == rootFilePath)
						rootTyped = typed;
					typedCount += 1;
				} catch (failure:Stage3BuildMacroPreparationError) {
					closeMacroSession();
					if (failure.cancelled)
						return CompilationRequestContext.CANCELLED_EXIT_CODE;
					return error(failure.message);
				} catch (e:TyperError) {
					closeMacroSession();
					final rawDiagnostic = rawTyperDiagnostic(e);
					if (rawDiagnostic != null)
						return haxeDiagnosticError(rawDiagnostic);
					return error("type failed: " + ResolvedModule.getFilePath(m) + ": " + formatException(e));
				} catch (e:String) {
					closeMacroSession();
					return error("type failed: " + ResolvedModule.getFilePath(m) + ": " + e);
				} catch (e:haxe.Exception) {
					// Any other thrown value, such as a macro service's haxe.macro.Error, still ends the
					// request with its message instead of escaping it (haxe_ocaml-rb8ow).
					closeMacroSession();
					return error("type failed: " + ResolvedModule.getFilePath(m) + ": " + formatDynamicException(e));
				}
				// Incorporate any newly loaded modules into the worklist, deduplicating by module path.
				for (nm in moduleLoader.drainNewModules()) {
					final nmPath = ResolvedModule.getModulePath(nm);
					if (!typeOnlyResolvedPaths.exists(nmPath)) {
						typeOnlyResolvedPaths.set(nmPath, true);
						resolvedForTyping.push(nm);
					}
					if (!typeOnlyQueuedPaths.exists(nmPath)) {
						typeOnlyQueuedPaths.set(nmPath, true);
						toType.push(nm);
					}
				}
			}
			var typeOnlyUnloweredModules = typedModulesForProgram;
			var sealedTypedModules = try {
				final finalized = TyMethodInputPublication.finish({
					modules: typeOnlyUnloweredModules,
					index: typerIndex,
					loader: moduleLoader,
					beforeModule: () -> {
						if (!requestContext.checkpoint("typing"))
							throw new Stage3BuildMacroPreparationError("typing cancelled", true);
					},
					onDiscovered: source -> {
						resolvedForTyping.push(source);
						final parsed = ResolvedModule.getParsed(source);
						parsedMethodsTotal += Stage3DiagnosticsSupport.parsedMethodCount(parsed);
						if (HxModuleDecl.getHeaderOnly(parsed.getDecl()))
							headerOnlyCount++;
						final unsupported = Stage3DiagnosticsSupport.reportUnsupportedForParsedModule(parsed, ResolvedModule.getFilePath(source),
							unsupportedFilesCount, traceUnsupported, unsupportedTraceCounters, requestOutput);
						unsupportedExprsTotal += unsupported;
						if (unsupported > 0)
							unsupportedFilesCount++;
					}
				});
				typeOnlyUnloweredModules = finalized;
				typedCount = finalized.length;
				TypedAbstractOperatorLowering.lowerModules(finalized, typerIndex);
			} catch (failure:Stage3BuildMacroPreparationError) {
				closeMacroSession();
				if (failure.cancelled)
					return CompilationRequestContext.CANCELLED_EXIT_CODE;
				return error(failure.message);
			} catch (e:TyperError) {
				closeMacroSession();
				final rawDiagnostic = rawTyperDiagnostic(e);
				if (rawDiagnostic != null)
					return haxeDiagnosticError(rawDiagnostic);
				return error("type failed during shared operator lowering: " + formatException(e));
			} catch (e:String) {
				closeMacroSession();
				return error("type failed during shared operator lowering: " + e);
			} catch (e:haxe.Exception) {
				closeMacroSession();
				return error("type failed during shared operator lowering: " + formatDynamicException(e));
			}
			rootTyped = null;
			for (typed in sealedTypedModules)
				if (typed.getParsed().getFilePath() == rootFilePath) {
					rootTyped = typed;
					break;
				}

			// Deterministic typer summary for the root module (bring-up diagnostics).
			if (rootTyped != null)
				Stage3DiagnosticsSupport.printTypedFunctionSummary(rootTyped, requestOutput);

			if (!requestContext.checkpoint("hooks"))
				return CompilationRequestContext.CANCELLED_EXIT_CODE;
			final typeOnlyBefore = Stage3HookSupport.runBeforeGeneration(buildMacroPreparer.getSession(), sealedTypedModules, typerIndex, moduleLoader,
				requestOutput, (discovered, currentSealed) -> Stage3HookSupport.finalizeDiscoveredModules(discovered, currentSealed, {
					index: typerIndex,
					loader: moduleLoader,
					checkpoint: () -> requestContext.checkpoint("typing"),
					expandBatch: lazyExpander == null ? null : batch -> lazyExpander.expandBatch(batch),
					onResolved: source -> {
						final sPath = ResolvedModule.getModulePath(source);
						if (!typeOnlyResolvedPaths.exists(sPath)) {
							typeOnlyResolvedPaths.set(sPath, true);
							resolvedForTyping.push(source);
						}
					},
					onTypedSource: source -> {
						final parsed = ResolvedModule.getParsed(source);
						parsedMethodsTotal += Stage3DiagnosticsSupport.parsedMethodCount(parsed);
						if (HxModuleDecl.getHeaderOnly(parsed.getDecl()))
							headerOnlyCount++;
						final unsupported = Stage3DiagnosticsSupport.reportUnsupportedForParsedModule(parsed, ResolvedModule.getFilePath(source),
							unsupportedFilesCount, traceUnsupported, unsupportedTraceCounters, requestOutput);
						unsupportedExprsTotal += unsupported;
						if (unsupported > 0)
							unsupportedFilesCount++;
					},
					isQueued: p -> typeOnlyQueuedPaths.exists(p),
					markQueued: p -> typeOnlyQueuedPaths.set(p, true),
					lowerAfterFinish: true,
					getUnlowered: () -> typeOnlyUnloweredModules,
					setUnlowered: updated -> {
						typeOnlyUnloweredModules = updated;
						typedCount = updated.length;
					}
				}));
			sealedTypedModules = typeOnlyBefore.modules;
			if (typeOnlyBefore.cancelled) {
				closeMacroSession();
				return CompilationRequestContext.CANCELLED_EXIT_CODE;
			}
			var typeOnlyHookError = typeOnlyBefore.error;
			if (typeOnlyHookError == null)
				typeOnlyHookError = Stage3HookSupport.runAfterGeneration(buildMacroPreparer.getSession(), requestOutput);
			if (typeOnlyHookError != null) {
				closeMacroSession();
				return error(typeOnlyHookError);
			}
			final typeOnlyDependencyError = recordDependencySnapshot(requestContext, sealedTypedModules, typerIndex, backendId, definesMap, cwd);
			if (typeOnlyDependencyError != null) {
				closeMacroSession();
				return error("dependency observation failed: " + typeOnlyDependencyError);
			}

			closeMacroSession();
			requestOutput.stdoutLine("typed_modules=" + typedCount);
			requestOutput.stdoutLine("header_only_modules=" + headerOnlyCount);
			requestOutput.stdoutLine("parsed_methods_total=" + parsedMethodsTotal);
			requestOutput.stdoutLine("unsupported_exprs_total=" + unsupportedExprsTotal);
			requestOutput.stdoutLine("unsupported_files=" + unsupportedFilesCount);
			Stage3CustomizationSupport.emitTypedSummaryReport(customizations, "type_only", backendId, typedCount, headerOnlyCount, unsupportedExprsTotal,
				unsupportedFilesCount, requestOutput);
			requestOutput.stdoutLine("stage3=type_only_ok");
			return 0;
		}

		// Stage3 "real compiler" rung: type the full resolved graph (best-effort),
		// then emit/build an executable from the typed program.
		//
		// No-emit is a compiler-latency and semantic marker lane, not an emission preparation lane:
		// keep it closer to upstream `--no-output` by typing explicit roots plus anything the lazy
		// loader discovers. `--hxhx-type-only` remains the exhaustive full-graph diagnostic rung.
		final initialModulesToType = if (noEmit) {
			final rootSet = new Map<String, Bool>();
			for (root in roots)
				if (root != null && root.length > 0)
					rootSet.set(root, true);
			final rootModules = new Array<ResolvedModule>();
			for (m in resolvedForTyping) {
				final modulePath = ResolvedModule.getModulePath(m);
				if (rootSet.exists(modulePath))
					rootModules.push(m);
			}
			if (rootModules.length == 0)
				rootModules.push(resolvedForTyping[0]);
			// Modules the macro pass loaded are already marked resolved, so the loader will not yield
			// them during typing; type them here as if typing had discovered them.
			for (m in macroPass.discovered)
				if (rootModules.indexOf(m) == -1)
					rootModules.push(m);
			rootModules;
		} else {
			resolvedForTyping.copy();
		}
		var typedModules = new Array<TypedModule>();
		// Worklist so the typer can lazily load modules on demand. Newly loaded modules are typed and
		// included in the emitted program so `dune build` does not fail on missing modules.
		final toType = initialModulesToType.copy();
		final resolvedPaths = new haxe.ds.StringMap<Bool>();
		for (existing in resolvedForTyping)
			resolvedPaths.set(ResolvedModule.getModulePath(existing), true);
		final queuedPaths = new haxe.ds.StringMap<Bool>();
		for (existing in toType)
			queuedPaths.set(ResolvedModule.getModulePath(existing), true);
		var cursor = 0;
		while (cursor < toType.length) {
			if (!requestContext.checkpoint("typing"))
				return CompilationRequestContext.CANCELLED_EXIT_CODE;
			final m = toType[cursor];
			cursor += 1;
			try {
				typedModules.push(TyperStage.typeResolvedModule(m, typerIndex, moduleLoader, true));
			} catch (failure:Stage3BuildMacroPreparationError) {
				closeMacroSession();
				if (failure.cancelled)
					return CompilationRequestContext.CANCELLED_EXIT_CODE;
				return error(failure.message);
			} catch (e:TyperError) {
				closeMacroSession();
				final rawDiagnostic = rawTyperDiagnostic(e);
				if (rawDiagnostic != null)
					return haxeDiagnosticError(rawDiagnostic);
				return error("type failed: " + ResolvedModule.getFilePath(m) + ": " + formatException(e));
			} catch (e:String) {
				closeMacroSession();
				return error("type failed: " + ResolvedModule.getFilePath(m) + ": " + e);
			} catch (e:haxe.Exception) {
				closeMacroSession();
				return error("type failed: " + ResolvedModule.getFilePath(m) + ": " + formatDynamicException(e));
			}
			final drained = moduleLoader.drainNewModules();
			if (drained.length > 0) {
				final expanded = try {
					if (lazyExpander != null) {
						lazyExpander.expandBatch(drained);
					} else {
						final refreshed = new Array<ResolvedModule>();
						for (nm in drained) {
							final reg = typerIndex.getRegisteredModule(ResolvedModule.getModulePath(nm));
							refreshed.push(reg != null ? reg : nm);
						}
						refreshed;
					}
				} catch (failure:Stage3BuildMacroPreparationError) {
					closeMacroSession();
					if (failure.cancelled)
						return CompilationRequestContext.CANCELLED_EXIT_CODE;
					return error(failure.message);
				} catch (e:TyperError) {
					closeMacroSession();
					final rawDiagnostic = rawTyperDiagnostic(e);
					if (rawDiagnostic != null)
						return haxeDiagnosticError(rawDiagnostic);
					return error("expression macro expansion failed: " + formatException(e));
				} catch (e:String) {
					closeMacroSession();
					return error("expression macro expansion failed: " + e);
				} catch (e:haxe.Exception) {
					closeMacroSession();
					return error("expression macro expansion failed: " + formatDynamicException(e));
				}
				for (nm in expanded) {
					final nmPath = ResolvedModule.getModulePath(nm);
					if (!resolvedPaths.exists(nmPath)) {
						resolvedPaths.set(nmPath, true);
						resolvedForTyping.push(nm);
					}
					if (!queuedPaths.exists(nmPath)) {
						queuedPaths.set(nmPath, true);
						toType.push(nm);
					}
				}
			}
		}
		// Caller inference is request-owned; refresh earlier modules before hooks
		// and target lowering consume their immutable parameter and result facts.
		typedModules = try {
			TyMethodInputPublication.finish({
				modules: typedModules,
				index: typerIndex,
				loader: moduleLoader,
				beforeModule: () -> {
					if (!requestContext.checkpoint("typing"))
						throw new Stage3BuildMacroPreparationError("typing cancelled", true);
				},
				expandDiscovered: lazyExpander == null ? null : modules -> lazyExpander.expandBatch(modules),
				onDiscovered: source -> resolvedForTyping.push(source)
			});
		} catch (failure:Stage3BuildMacroPreparationError) {
			closeMacroSession();
			if (failure.cancelled)
				return CompilationRequestContext.CANCELLED_EXIT_CODE;
			return error(failure.message);
		} catch (e:TyperError) {
			closeMacroSession();
			final rawDiagnostic = rawTyperDiagnostic(e);
			if (rawDiagnostic != null)
				return haxeDiagnosticError(rawDiagnostic);
			return error("type failed during method input finalization: " + formatException(e));
		} catch (e:String) {
			closeMacroSession();
			return error("type failed during method input finalization: " + e);
		} catch (e:haxe.Exception) {
			closeMacroSession();
			return error("type failed during method input finalization: " + formatDynamicException(e));
		}
		if (!requestContext.checkpoint("hooks"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		final hookBefore = Stage3HookSupport.runBeforeGeneration(buildMacroPreparer.getSession(), typedModules, typerIndex, moduleLoader, requestOutput,
			(discovered, currentModules) -> Stage3HookSupport.finalizeDiscoveredModules(discovered, currentModules, {
				index: typerIndex,
				loader: moduleLoader,
				checkpoint: () -> requestContext.checkpoint("typing"),
				expandBatch: lazyExpander == null ? null : batch -> lazyExpander.expandBatch(batch),
				onResolved: source -> {
					final sPath = ResolvedModule.getModulePath(source);
					if (!resolvedPaths.exists(sPath)) {
						resolvedPaths.set(sPath, true);
						resolvedForTyping.push(source);
					}
				},
				isQueued: p -> queuedPaths.exists(p),
				markQueued: p -> queuedPaths.set(p, true)
			}));
		typedModules = hookBefore.modules;
		if (hookBefore.cancelled) {
			closeMacroSession();
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		}
		if (hookBefore.error != null) {
			closeMacroSession();
			return error(hookBefore.error);
		}
		final providerDefines = Stage3BackendPluginSupport.buildProviderDefines(allDefines);
		final backendSelection = try {
			Stage3BackendPluginSupport.selectBackend(backendId, providerDefines, requestOutput);
		} catch (e:String) {
			closeMacroSession();
			return error(e);
		}
		final backend = backendSelection.backend;
		final backendCaps = backendSelection.descriptor.capabilities;
		final supportsCustomOutputFile = backendSelection.supportsCustomOutputFile;
		final supportsBuildExecutable = backendSelection.supportsBuildExecutable;

		// Hooks can change provider selection. Expand required bodies only after
		// the winning backend supplies its exact native-operation contract.
		typedModules = try {
			TypedAbstractOperatorLowering.lowerModules(typedModules, typerIndex, backendSelection.retainNativeCall);
		} catch (e:TyperError) {
			closeMacroSession();
			final rawDiagnostic = rawTyperDiagnostic(e);
			if (rawDiagnostic != null)
				return haxeDiagnosticError(rawDiagnostic);
			return error("type failed during shared operator lowering: " + formatException(e));
		} catch (e:String) {
			closeMacroSession();
			return error("type failed during shared operator lowering: " + e);
		}
		// After-generation callbacks can still register dependencies and set diagnostic defines.
		function finishGeneration():Null<String> {
			final failure = Stage3HookSupport.runAfterGeneration(buildMacroPreparer.getSession(), requestOutput);
			if (failure != null)
				return failure;
			final dependencyError = recordDependencySnapshot(requestContext, typedModules, typerIndex, backendId, definesMap, cwd);
			if (dependencyError != null)
				return "dependency observation failed: " + dependencyError;
			Stage3DiagnosticsSupport.printHxMacroDefines("macro_define2", requestOutput);
			return null;
		}

		// Diagnostic rung: stop after macros, typing, and backend selection so we can iterate Stage4
		// macro model and Stage3 typer coverage without paying IR expansion or backend emit costs.
		if (noEmit) {
			if (backendCaps.supportsNoEmit != true) {
				closeMacroSession();
				return error("backend does not support --hxhx-no-emit: " + backendId);
			}
			if (backendId == "java-native") {
				final metadataDiagnostic = JavaNoEmitDiagnostics.jvmAnnotationMetadataDiagnostic(typedModules);
				if (metadataDiagnostic != null) {
					closeMacroSession();
					return haxeDiagnosticError(metadataDiagnostic);
				}
				final abstractDiagnostic = JavaNoEmitDiagnostics.abstractOverloadImplementationDiagnostic(typedModules);
				if (abstractDiagnostic != null) {
					closeMacroSession();
					return haxeDiagnosticError(abstractDiagnostic);
				}
				final overloadDiagnostic = JavaNoEmitDiagnostics.overloadCollisionDiagnostic(typedModules);
				if (overloadDiagnostic != null) {
					closeMacroSession();
					return haxeDiagnosticError(overloadDiagnostic);
				}
			}

			final afterGenerateError = finishGeneration();
			if (afterGenerateError != null) {
				closeMacroSession();
				return error(afterGenerateError);
			}
			var headerOnlyCount = 0;
			var unsupportedExprsTotal = 0;
			var unsupportedFilesCount = 0;
			final traceUnsupported = isTrueEnv("HXHX_TRACE_UNSUPPORTED");
			final unsupportedTraceCounters = Stage3DiagnosticsSupport.newUnsupportedTraceCounters();
			var unsupportedFileIndex = 0;
			for (typed in typedModules) {
				final pm = typed.getParsed();
				if (HxModuleDecl.getHeaderOnly(pm.getDecl()))
					headerOnlyCount += 1;
				final unsupportedInFile = Stage3DiagnosticsSupport.reportUnsupportedForParsedModule(pm, pm.getFilePath(), unsupportedFileIndex,
					traceUnsupported, unsupportedTraceCounters, requestOutput);
				unsupportedExprsTotal += unsupportedInFile;
				if (unsupportedInFile > 0) {
					unsupportedFilesCount += 1;
					unsupportedFileIndex += 1;
				}
			}
			closeMacroSession();
			requestOutput.stdoutLine("typed_modules=" + typedModules.length);
			requestOutput.stdoutLine("header_only_modules=" + headerOnlyCount);
			requestOutput.stdoutLine("unsupported_exprs_total=" + unsupportedExprsTotal);
			requestOutput.stdoutLine("unsupported_files=" + unsupportedFilesCount);
			Stage3CustomizationSupport.emitTypedSummaryReport(customizations, "no_emit", backendId, typedModules.length, headerOnlyCount,
				unsupportedExprsTotal, unsupportedFilesCount, requestOutput);
			requestOutput.stdoutLine("stage3=no_emit_ok");
			return 0;
		}

		// Collect generated modules after hooks.
		final generated = new Array<MacroExpandedModule.GeneratedOcamlModule>();
		for (name in hxhx.macro.MacroState.listOcamlModuleNames()) {
			generated.push({name: name, source: hxhx.macro.MacroState.getOcamlModuleSource(name)});
		}
		if (isTrueEnv("HXHX_TRACE_STAGE3_DRIVER")) {
			requestOutput.stdoutLine("stage3_driver=before_expand typed_modules=" + typedModules.length + " generated_modules=" + generated.length);
		}
		if (!requestContext.checkpoint("normalization"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		final expanded = MacroStage.expandProgram(typedModules, generated);
		if (isTrueEnv("HXHX_TRACE_STAGE3_DRIVER")) {
			requestOutput.stdoutLine("stage3_driver=after_expand");
		}

		final nekoNdllPaths = backendId == "neko-native" ? Stage3SetupSupport.collectNekoNdllPaths(libsResolved, cwd) : [];
		if (isTrueEnv("HXHX_TRACE_STAGE3_DRIVER")) {
			requestOutput.stdoutLine("stage3_driver=neko_ndll_paths count=" + nekoNdllPaths.length);
			for (i in 0...nekoNdllPaths.length)
				requestOutput.stdoutLine("stage3_driver=neko_ndll_path[" + i + "]=" + nekoNdllPaths[i]);
		}
		if (!requestContext.checkpoint("emission"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		final stagedEmitted = try {
			final prepared = backendTargetDefine == "js" ? Stage3JsPreparation.prepare({
				program: expanded,
				classPaths: classPaths,
				standardRoot: Stage1Args.getStandardLibraryRoot(parsed)
					.length == 0 ? "" : Stage3PathSupport.absFromCwd(cwd, Stage1Args.getStandardLibraryRoot(parsed)),
				main: parsedMain,
				defines: definesMap
			}) : backendTargetDefine == "ocaml" ? Stage3MacroPluginPreparation.prepare(expanded, definesMap) : expanded;
			Stage3EmitSupport.emitWithBackend(backend, prepared, backendId, typedModules.length, outputPaths.workingBackendOutputDir,
				outputPaths.workingOutputFileHint, outputPaths.finalBackendOutputDir, parsedMain, supportsCustomOutputFile, supportsBuildExecutable,
				definesMap, backendResources, nekoNdllPaths, requestOutput);
		} catch (e:String) {
			closeMacroSession();
			return error("emit failed: " + e);
		} catch (e:haxe.Exception) {
			closeMacroSession();
			return error("emit failed: " + formatDynamicException(e));
		} catch (e:Dynamic) {
			// Exception boundary: target backends may throw haxe.Exception or other non-string
			// values. Keep Stage3 diagnostics structured instead of leaking an OCaml runtime fatal.
			closeMacroSession();
			return error("emit failed: " + formatDynamicException(e));
		}
		if (!requestContext.checkpoint("output-seal"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		final emitted = try {
			requestContext.sealOutput(stagedEmitted);
		} catch (e:haxe.io.Error) {
			closeMacroSession();
			return error("output sealing failed: " + Std.string(e));
		} catch (e:String) {
			closeMacroSession();
			return error("output sealing failed: " + e);
		} catch (e:haxe.Exception) {
			closeMacroSession();
			return error("output sealing failed: " + formatDynamicException(e));
		}

		final afterGenerateError = finishGeneration();
		if (afterGenerateError != null) {
			closeMacroSession();
			return error(afterGenerateError);
		}
		requestOutput.stdoutLine("stage3=ok");
		requestOutput.stdoutLine("outDir=" + outAbs);
		if (emitted.builtExecutable) {
			requestOutput.stdoutLine("exe=" + emitted.entryPath);
		} else {
			requestOutput.stdoutLine("artifact=" + emitted.entryPath);
		}
		// A macro compilation (a project-macro plugin build) reports every source file it read, so the
		// plugin cache can bind the plugin to their contents (ProjectMacroPluginCache).
		if (g.macroClassPaths.length > 0) {
			for (position in 0...typedModules.length)
				requestOutput.stdoutLine("macro_context_source[" + position + "]=" + typedModules[position].getParsed().getFilePath());
		}

		closeMacroSession();

		if (!requestContext.checkpoint("execution"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		final runError = Stage3RunSupport.runEmittedArtifact(backendId, parsedHadCmd, parsedCmdCommands, parsedHadRun, parsedRunArgs, cwd, emitted, noRun,
			nekoNdllPaths, requestOutput);
		if (runError != null)
			return error(runError);
		return 0;
	}

	/**
		Compile one already-decoded request using state owned by that request.

		Server transports and focused lifecycle tests use this boundary. It does not
		retain compiler results between requests; later incremental slices may read
		immutable reusable facts through the context after their identities and
		invalidation rules are proven.
	**/
	public static function runRequest(args:Array<String>, requestContext:CompilationRequestContext):Int {
		if (requestContext == null || requestContext.isClosed())
			throw "compiler request context must be open";
		if (!requestContext.checkpoint("compiler-start"))
			return CompilationRequestContext.CANCELLED_EXIT_CODE;
		return runOne(args, requestContext);
	}

	static function finishRequest(code:Int, context:CompilationRequestContext):Int {
		final cleanupSucceeded = context.close(code == 0);
		return code == 0 && !cleanupSucceeded ? 2 : code;
	}

	public static function run(args:Array<String>):Int {
		final wait = try {
			parseWaitMode(args);
		} catch (e:String) {
			return error(e);
		}

		if (wait.waitMode != null) {
			if (wait.waitMode == "stdio")
				return runWaitStdio(wait.rest);
			return runWaitSocket(wait.waitMode, wait.rest);
		}

		final connect = try {
			parseConnectMode(wait.rest);
		} catch (e:String) {
			return error(e);
		}

		if (connect.connectMode != null) {
			return runConnect(connect.connectMode, connect.rest);
		}

		final global = try {
			parseGlobalStage3Flags(connect.rest);
		} catch (e:String) {
			return error(e);
		}

		final units = Hxml.expandArgsToUnits(global.rest);
		if (units == null)
			return error("failed to expand .hxml args (multi-unit)");

		// Single-unit fast path: keep logs identical for the common bring-up case.
		if (units.length <= 1) {
			final context = CompilationRequestContext.direct();
			if (global.serverReport)
				context.enableBaselineReport();
			final code = runRequest(connect.rest, context);
			return finishRequest(code, context);
		}

		// Multi-unit `.hxml` support: run each unit sequentially.
		//
		// Bootstrap behavior:
		// - Global stage3-only flags (`--hxhx-no-run`, `--hxhx-type-only`, etc.) apply to every unit.
		// - If a global `--hxhx-out <dir>` is provided, we suffix it per-unit to avoid collisions.
		for (idx in 0...units.length) {
			final u = units[idx];
			if (global.backendId == "js-native" && CliRouting.isJsNativeHelperUnit(u)) {
				Sys.println("hxhx(stage3): unit_skipped idx=" + idx + " reason=js_native_neko_cmd_helper args=" + Stage3Args.summarizeArgs(u));
				continue;
			}
			final unitArgs = new Array<String>();
			if (global.backendId != null && global.backendId.length > 0) {
				unitArgs.push("--hxhx-backend");
				unitArgs.push(global.backendId);
			}
			if (global.macroRuntimeMode != null && global.macroRuntimeMode.length > 0) {
				unitArgs.push("--hxhx-macro-runtime");
				unitArgs.push(global.macroRuntimeMode);
			}
			for (customization in global.customizations) {
				unitArgs.push("--hxhx-customization");
				unitArgs.push(customization);
			}
			if (global.typeOnly)
				unitArgs.push("--hxhx-type-only");
			if (global.noEmit)
				unitArgs.push("--hxhx-no-emit");
			if (global.noRun)
				unitArgs.push("--hxhx-no-run");
			if (global.serverReport)
				unitArgs.push("--hxhx-server-report");

			if (global.outDir != null && global.outDir.length > 0 && !hasFlag(u, "--hxhx-out")) {
				unitArgs.push("--hxhx-out");
				unitArgs.push(global.outDir + "_u" + idx);
			}
			for (a in u)
				unitArgs.push(a);

			if (Sys.getEnv("HXHX_TRACE_UNITS") == "1") {
				final main = Stage3Args.findFlagValue(u, "-main", "--main");
				final cp = Stage3Args.findManyFlagValues(u, "-cp", "--class-path", "-p");
				Sys.println("hxhx(stage3): unit_begin idx=" + idx + " main=" + (main == null ? "<none>" : main) + " cp=" + cp.join(",") + " args="
					+ Stage3Args.summarizeArgs(u));
			}

			final context = CompilationRequestContext.direct();
			if (global.serverReport)
				context.enableBaselineReport();
			final code = runRequest(unitArgs, context);
			final finishedCode = finishRequest(code, context);
			if (finishedCode != 0)
				return finishedCode;
		}
		return 0;
	}
}
