package reflaxe.ocaml.runtimegen;

#if (macro || reflaxe_runtime)
import haxe.io.Path;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestBuilder;
import reflaxe.ocaml.runtimegen.OcamlBuildTimingReport.OcamlBuildTimingPhase;
import reflaxe.ocaml.runtimegen.OcamlBuildTimingReport.OcamlBuildTimingReportWriter;

enum BuildResult {
	Ok(msg:Null<String>);
	Err(msg:String);
}

typedef BuildRunConfig = {
	final outDir:String;

	/**
		Optional Dune-owned build state outside the generated-source directory.

		Transactional source publication supplies a stable sibling path so replacing
		the generated tree does not make every native build cold.
	**/
	final buildDir:Null<String>;

	final exeName:String;
	final mode:String; // "native" | "byte"
	final duneLayout:Null<String>;
	final run:Bool;

	/**
		If true, missing native toolchain binaries (`dune`/`ocamlc`) on `PATH`
		fail compilation (set by `-D ocaml_build=...`, `-D ocaml_run`, or strict
		`-D ocaml_mli`). A failed target build or run always returns `Err(...)`.
		Only interface generation and its validation rebuild use `mliStrict`.
	**/
	final strict:Bool;

	/**
		If set, the backend will attempt to emit `*.mli` interface files after
		a successful dune build.

		Supported values:

		- `"infer"`: infer interfaces via `ocamlc -i` (recommended).

		Other values are reserved for future modes (e.g. curated public APIs).
	**/
	final mli:Null<String>;

	/**
		If true, failures in the `.mli` generation step are treated as hard errors.
	**/
	final mliStrict:Bool;

	/** Writes target-owned Dune phase timings tied to the current generated receipt. **/
	final timingReport:Bool;

	/** Current output transaction, used by post-build interface and report writers. **/
	final artifacts:OcamlArtifactManifestBuilder;
}

private typedef InterfaceFailure = {
	final message:String;
	final exitCode:Int;
}

/** Runs Dune and reports optional interface diagnostics alongside the target result. **/
class OcamlBuildRunner {
	static inline final MAX_ERROR_OUTPUT_CHARS = 16000;
	static inline final MAX_ERROR_OUTPUT_LINES = 250;

	static function hasCommand(cmd:String):Bool {
		try {
			final p = new sys.io.Process(cmd, ["--version"]);
			final code = p.exitCode();
			p.close();
			return code == 0;
		} catch (_) {
			return false;
		}
	}

	static function hasOcamlfind():Bool {
		try {
			final p = new sys.io.Process("ocamlfind", ["list"]);
			final code = p.exitCode();
			p.close();
			return code == 0;
		} catch (_) {
			return false;
		}
	}

	static function isLibraryLayout(duneLayout:Null<String>):Bool {
		return duneLayout == "lib" || duneLayout == "library";
	}

	static function duneTarget(exeName:String, mode:String, duneLayout:Null<String>):String {
		if (isLibraryLayout(duneLayout)) {
			return "@all";
		}
		final ext = (mode == "byte" || mode == "bytecode") ? "bc" : "exe";
		return "./" + exeName + "." + ext;
	}

	static function builtExePath(exeName:String, mode:String):String {
		final ext = (mode == "byte" || mode == "bytecode") ? "bc" : "exe";
		return Path.join(["_build", "default", exeName + "." + ext]);
	}

	static function shellQuote(s:String):String {
		if (s == null)
			return "''";
		// POSIX shell single-quote escaping: ' -> '\'' .
		return "'" + s.split("'").join("'\\''") + "'";
	}

	static function truncateOutput(out:String):String {
		if (out == null)
			return "";
		var s = out;
		final lines = s.split("\n");
		if (lines.length > MAX_ERROR_OUTPUT_LINES) {
			s = lines.slice(lines.length - MAX_ERROR_OUTPUT_LINES).join("\n");
		}
		if (s.length > MAX_ERROR_OUTPUT_CHARS) {
			s = s.substr(s.length - MAX_ERROR_OUTPUT_CHARS);
		}
		return s;
	}

	static function runCapture(cmd:String, args:Array<String>):{code:Int, output:String, elapsedMilliseconds:Int} {
		final started = haxe.Timer.stamp();
		final isWindows = Sys.systemName() == "Windows";
		if (isWindows) {
			// Best-effort on Windows: avoid complex quoting; fall back to no capture.
			final code = Sys.command(cmd, args);
			return {code: code, output: "", elapsedMilliseconds: elapsedMilliseconds(started)};
		}

		final full = ([cmd].concat(args)).map(shellQuote).join(" ");
		final p = new sys.io.Process("sh", ["-lc", full + " 2>&1"]);
		final output = p.stdout.readAll().toString();
		final code = p.exitCode();
		p.close();
		return {code: code, output: output, elapsedMilliseconds: elapsedMilliseconds(started)};
	}

	static function elapsedMilliseconds(started:Float):Int {
		return Math.round(Math.max(0.0, (haxe.Timer.stamp() - started) * 1000.0));
	}

	static function normalizedLayout(duneLayout:Null<String>):String {
		return isLibraryLayout(duneLayout) ? "library" : (duneLayout == "plugin" ? "plugin" : "executable");
	}

	/**
		Stop at the first failed interface step. Only the caller decides whether
		that failure also stops the requested build and run.
	**/
	static function generateInterfaces(cfg:BuildRunConfig, root:String, buildArgs:Array<String>, addPhase:(String, Int, Int) -> Void):Null<InterfaceFailure> {
		function measure(id:String, step:() -> Null<InterfaceFailure>):Null<InterfaceFailure> {
			final started = haxe.Timer.stamp();
			final failure:Null<InterfaceFailure> = try {
				step();
			} catch (error:haxe.Exception) {
				{message: "ocaml_mli step " + id + " failed: " + error.message, exitCode: 1};
			}
			addPhase(id, elapsedMilliseconds(started), failure == null ? 0 : failure.exitCode);
			return failure;
		}

		function generatorFailure(result:BuildResult):Null<InterfaceFailure> {
			return switch (result) {
				case Ok(_): null;
				case Err(message): {message: message, exitCode: 1};
			};
		}

		if (cfg.mli != "infer" && cfg.mli != "all") {
			addPhase("mli_infer", 0, 2);
			return {message: "Unknown ocaml_mli mode: " + cfg.mli + " (expected: infer|all)", exitCode: 2};
		}

		// A library @all build already compiles every library module.
		if (cfg.mli == "all" && !isLibraryLayout(cfg.duneLayout)) {
			final failure = measure("mli_ensure", () -> generatorFailure(OcamlMliGenerator.tryEnsureAllCmiBuilt({
				outDir: root,
				exeName: cfg.exeName,
				mode: cfg.mode
			})));
			if (failure != null)
				return failure;
		}

		var inferredEntries:Array<reflaxe.ocaml.runtimegen.OcamlMliGenerator.GeneratedMliEntry> = [];
		final failure = measure("mli_infer", () -> switch (OcamlMliGenerator.inferFromBuild(root, cfg.artifacts)) {
			case Inferred(entries):
				inferredEntries = entries;
				null;
			case Failed(message):
				{message: message, exitCode: 1};
		});
		if (failure != null)
			return failure;

		// Validate the new interfaces against the same target as the initial build.
		// Roll back any newly created `.mli` files if validation fails so subsequent
		// `dune exec` or follow-up builds never see rejected interfaces on disk or
		// in the artifact manifest.
		final rebuildFailure = measure("mli_rebuild", () -> {
			final rebuild = runCapture("dune", buildArgs);
			if (rebuild.code == 0)
				return null;
			return {
				message: "dune rebuild failed after generating .mli (exit " + rebuild.code + ")\n\n" + truncateOutput(rebuild.output),
				exitCode: rebuild.code
			};
		});
		if (rebuildFailure != null) {
			OcamlMliGenerator.rollbackCreated(root, inferredEntries);
			return rebuildFailure;
		}
		OcamlMliGenerator.recordInferredInterfaces(cfg.artifacts, inferredEntries);
		return null;
	}

	public static function tryBuildAndMaybeRun(cfg:BuildRunConfig):BuildResult {
		final mode = cfg.mode == null ? "native" : cfg.mode;
		final outDir = cfg.outDir;
		final libraryLayout = isLibraryLayout(cfg.duneLayout);
		final target = duneTarget(cfg.exeName, mode, cfg.duneLayout);
		final phases = new Array<OcamlBuildTimingPhase>();
		final notes:Array<String> = [];

		function addPhase(id:String, elapsed:Int, exitCode:Int):Void {
			phases.push({id: id, elapsedMilliseconds: elapsed, exitCode: exitCode});
		}

		function finish(result:BuildResult, status:String, exitCode:Int):BuildResult {
			if (notes.length > 0) {
				switch (result) {
					case Err(message):
						result = Err(message + "\n\n" + notes.join("\n"));
					case Ok(_):
				}
			}
			if (!cfg.timingReport) {
				return result;
			}

			var nativeBuildRan = false;
			var duneBuildMilliseconds = 0;
			var interfaceMilliseconds = 0;
			var targetRunMilliseconds:Null<Int> = null;
			for (phase in phases) {
				if (phase.id == "dune_build" || phase.id == "mli_rebuild") {
					nativeBuildRan = true;
					duneBuildMilliseconds += phase.elapsedMilliseconds;
				} else if (phase.id.indexOf("mli_") == 0) {
					interfaceMilliseconds += phase.elapsedMilliseconds;
				} else if (phase.id == "dune_exec") {
					targetRunMilliseconds = phase.elapsedMilliseconds;
				}
			}

			try {
				OcamlBuildTimingReportWriter.write(outDir, mode, normalizedLayout(cfg.duneLayout), target, cfg.strict, cfg.run, cfg.mli, phases, {
					status: status,
					exitCode: exitCode,
					nativeBuildRan: nativeBuildRan,
					duneBuildMilliseconds: nativeBuildRan ? duneBuildMilliseconds : null,
					interfaceMilliseconds: interfaceMilliseconds,
					targetRunMilliseconds: targetRunMilliseconds
				}, cfg.artifacts);
				return result;
			} catch (error:haxe.Exception) {
				final reportError = "Could not write OCaml native timing report: " + Std.string(error);
				return switch (result) {
					case Err(message): Err(message + "\n\n" + reportError);
					case Ok(_): Err(reportError);
				};
			}
		}

		if (libraryLayout && cfg.run) {
			return
				finish(Err("ocaml_run cannot execute a library-only Dune layout. Build the library without -D ocaml_run, then consume it from an OCaml executable."),
				"failed", 2);
		}
		if (cfg.buildDir != null && cfg.mli != null) {
			return
				finish(Err("External Dune build state does not yet support generated ocaml_mli interfaces. Generate interfaces before transactional publication or disable ocaml_mli."),
				"failed", 2);
		}

		final toolchainStarted = haxe.Timer.stamp();
		final hasNativeToolchain = hasCommand("dune") && hasCommand("ocamlc");
		addPhase("native_toolchain_probe", elapsedMilliseconds(toolchainStarted), hasNativeToolchain ? 0 : 127);
		if (!hasNativeToolchain) {
			return finish(cfg.strict ? Err("dune/ocamlc not found on PATH (required by ocaml_build/ocaml_run/ocaml_mli).") : Ok(null), "failed", 127);
		}
		var emitInterfaces = cfg.mli != null;
		if (emitInterfaces) {
			final interfaceProbeStarted = haxe.Timer.stamp();
			final hasInterfaceToolchain = hasOcamlfind();
			addPhase("mli_toolchain_probe", elapsedMilliseconds(interfaceProbeStarted), hasInterfaceToolchain ? 0 : 127);
			if (!hasInterfaceToolchain) {
				final message = "ocaml_mli requested but ocamlfind not found on PATH.";
				if (cfg.mliStrict)
					return finish(Err(message), "failed", 127);
				notes.push(message + " (skipping .mli generation)");
				emitInterfaces = false;
			}
		}

		final prev = Sys.getCwd();
		var changedDirectory = false;
		try {
			Sys.setCwd(outDir);
			changedDirectory = true;
			final outDirAbs = Sys.getCwd();
			// IMPORTANT:
			// When the OCaml output directory lives *inside* another dune workspace (e.g. inside the
			// upstream Haxe repo, which contains its own `dune-project` / `dune-workspace.*`),
			// dune will otherwise “walk up” and treat the outer workspace as the project root.
			//
			// Force the root to the generated output directory so Gate runners can nest outputs
			// without colliding with upstream's own dune config.
			final duneRoot = outDirAbs;
			final buildArgs = OcamlDuneBuildState.commandArguments(duneRoot, cfg.buildDir, target);
			buildArgs.unshift("build");
			final buildRes = runCapture("dune", buildArgs);
			addPhase("dune_build", buildRes.elapsedMilliseconds, buildRes.code);
			if (buildRes.code != 0) {
				final out = truncateOutput(buildRes.output);
				Sys.setCwd(prev);
				changedDirectory = false;
				return finish(Err("dune build failed (exit " + buildRes.code + ")\n\n" + out), "failed", buildRes.code);
			}

			if (emitInterfaces) {
				final failure = generateInterfaces(cfg, duneRoot, buildArgs, addPhase);
				if (failure != null) {
					if (cfg.mliStrict) {
						Sys.setCwd(prev);
						changedDirectory = false;
						return finish(Err(failure.message), "failed", failure.exitCode);
					}
					notes.push("Best-effort ocaml_mli failed: " + failure.message);
				}
			}

			if (cfg.run) {
				final runArgs = OcamlDuneBuildState.commandArguments(duneRoot, cfg.buildDir, target);
				runArgs.unshift("exec");
				final runRes = runCapture("dune", runArgs);
				addPhase("dune_exec", runRes.elapsedMilliseconds, runRes.code);
				if (runRes.code != 0) {
					final out = truncateOutput(runRes.output);
					Sys.setCwd(prev);
					changedDirectory = false;
					return finish(Err("dune exec failed (exit " + runRes.code + ")\n\n" + out), "failed", runRes.code);
				}
			}
			notes.push("Built OCaml output via dune: " + target + (cfg.run
				|| cfg.buildDir == null ? "" : " (build state: " + cfg.buildDir + ")"));
		} catch (e:haxe.Exception) {
			if (changedDirectory) {
				Sys.setCwd(prev);
				changedDirectory = false;
			}
			return finish(Err("OCaml build step failed: " + Std.string(e)), "failed", 1);
		}
		Sys.setCwd(prev);
		changedDirectory = false;
		return finish(Ok(notes.join("\n")), "passed", 0);
	}
}
#end
