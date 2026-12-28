import haxe.crypto.Sha256;
import haxe.io.Path;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestBuilder;
import reflaxe.ocaml.runtimegen.OcamlBuildRunner;
import reflaxe.ocaml.runtimegen.OcamlBuildTimingReport.OcamlBuildTimingReportWriter;
import reflaxe.ocaml.runtimegen.OcamlBuildTimingReport.OcamlBuildTimingPhase;
import reflaxe.ocaml.tooling.OcamlBuildTimingInspection;
import sys.FileSystem;
import sys.io.File;

/** Exercise the runner and its timing reader without a native toolchain on PATH. **/
class OcamlBuildRunnerTest {
	static function removeTree(path:String):Void {
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				removeTree(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function check(root:String, name:String, options:{
		final ?mli:String;
		final ?mliStrict:Bool;
		final ?findExit:Int;
		final ?failFindOn:String;
		final ?throwOnReadOnlyDir:Bool;
		final ?failDune:String;
		final ?buildOnly:Bool;
		final ?expectGeneratedMli:Bool;
		final commands:String;
		final diagnostic:String;
		final exitCode:Int;
		final ?failedPhase:String;
	}):Void {
		final out = Path.join([root, name]);
		final bin = Path.join([out, "bin"]);
		FileSystem.createDirectory(bin);
		final tools = ["+x"];
		function tool(name:String, body:String):Void {
			final path = Path.join([bin, name]);
			File.saveContent(path, "#!/bin/sh\n" + body + "\n");
			tools.push(path);
		}

		// Keep login shell profiles from restoring the host toolchain.
		tool("sh", 'exec /bin/sh -c "$$2"');
		tool("ocamlc", "exit 0");
		final rejectStaleMli = options.failDune == "rebuild" || options.failFindOn != null || options.throwOnReadOnlyDir == true;
		tool("dune", [
			'[ "$$1" = --version ] && exit 0',
			'step=$$1',
			'case "$$2" in *.cmi) step=ensure ;; esac',
			'if [ "$$step" = build ] && [ -f Main.mli ]; then step=rebuild; fi',
			'echo "$$step $$4" >> commands',
			rejectStaleMli ? 'if [ "$$step" = exec ] && { [ -f Main.mli ] || [ -f Other.mli ] || [ -f sub/Other.mli ]; }; then echo "stale rejected .mli remained on disk" >&2; exit 9; fi' : ':',
			'[ "$$step" = "${options.failDune}" ] && exit 7',
			'exit 0'
		].join("\n"));
		if (options.findExit != null) {
			final findLines = ['[ "$$1" = list ] && exit 0'];
			if (options.failFindOn != null) {
				findLines.push('for arg in "$$@"; do case "$$arg" in */${options.failFindOn}|${options.failFindOn}) exit ${options.findExit} ;; esac; done');
				findLines.push('echo "val x : int"');
				findLines.push('exit 0');
			} else {
				findLines.push('echo "val x : int"');
				findLines.push('exit ${options.findExit}');
			}
			tool("ocamlfind", findLines.join("\n"));
		}

		if (Sys.command("chmod", tools) != 0)
			throw "Could not make test tools executable";
		FileSystem.createDirectory(Path.join([out, "_build/default"]));
		File.saveContent(Path.join([out, "_build/default/main.cmi"]), "");
		File.saveContent(Path.join([out, "_build/default/keep.cmi"]), "");
		File.saveContent(Path.join([out, "Main.ml"]), "");
		File.saveContent(Path.join([out, "Keep.ml"]), "");
		final handwrittenKeepMli = "(* handwritten interface must survive rollback *)\nval keep : unit -> unit\n";
		File.saveContent(Path.join([out, "Keep.mli"]), handwrittenKeepMli);
		if (options.failFindOn != null) {
			File.saveContent(Path.join([out, "_build/default/other.cmi"]), "");
			File.saveContent(Path.join([out, "Other.ml"]), "");
		}
		final readOnlySub = options.throwOnReadOnlyDir == true ? Path.join([out, "sub"]) : null;
		if (readOnlySub != null) {
			FileSystem.createDirectory(readOnlySub);
			File.saveContent(Path.join([out, "_build/default/other.cmi"]), "");
			File.saveContent(Path.join([readOnlySub, "Other.ml"]), "");
			if (Sys.command("chmod", ["555", readOnlySub]) != 0)
				throw "Could not mark test subdirectory read-only";
		}
		File.saveContent(Path.join([out, "_GeneratedFiles.json"]), '{"version":1,"id":7}');
		final revision = "sha256:" + Sha256.encode("runner");
		final buildOnly = options.buildOnly == true;
		final artifacts = new OcamlArtifactManifestBuilder(out, revision, revision, "portable");
		final oldPath = Sys.getEnv("PATH");
		Sys.putEnv("PATH", bin);
		final result = try {
			OcamlBuildRunner.tryBuildAndMaybeRun({
				outDir: out,
				buildDir: null,
				exeName: "main",
				mode: buildOnly ? "native" : "byte",
				duneLayout: null,
				run: !buildOnly,
				strict: true,
				mli: options.mli ?? "infer",
				mliStrict: options.mliStrict == true,
				timingReport: true,
				artifacts: artifacts
			});
		} catch (e:haxe.Exception) {
			Sys.putEnv("PATH", oldPath);
			if (readOnlySub != null)
				Sys.command("chmod", ["755", readOnlySub]);
			throw e;
		}
		Sys.putEnv("PATH", oldPath);
		if (readOnlySub != null)
			Sys.command("chmod", ["755", readOnlySub]);
		final log = Path.join([out, "commands"]);
		final commands = FileSystem.exists(log) ? File.getContent(log) : "";
		final timing = OcamlBuildTimingInspection.inspectOutput(out);
		if (commands != options.commands)
			throw '$name: expected "${options.commands}", got "$commands" ($result, timing ${timing.buildStatus}/${timing.buildExitCode})';
		final success = options.exitCode == 0;
		switch (result) {
			case Ok(msg) if (success && msg != null && msg.indexOf(options.diagnostic) >= 0):
			case Err(msg) if (!success && msg.indexOf(options.diagnostic) >= 0):
			case _:
				throw '$name: unexpected result $result';
		}
		if (timing.status != "present"
			|| timing.buildStatus != (success ? "passed" : "failed")
			|| timing.buildExitCode != options.exitCode
			|| timing.nativeBuildRan != (commands.length > 0)
			|| (timing.targetRunMilliseconds != null) != (commands.indexOf("exec") >= 0))
			throw '$name: invalid timing $timing';
		if (options.failedPhase != null && !Lambda.exists(timing.phases, phase -> phase.id == options.failedPhase && phase.exitCode != 0))
			throw '$name: missing failed phase ${options.failedPhase}';
		if (!FileSystem.exists(Path.join([out, "Keep.mli"])) || File.getContent(Path.join([out, "Keep.mli"])) != handwrittenKeepMli)
			throw '$name: pre-existing hand-written Keep.mli was modified or deleted';
		final expectMli = options.expectGeneratedMli == true;
		if (FileSystem.exists(Path.join([out, "Main.mli"])) != expectMli)
			throw '$name: expected Main.mli exists=$expectMli';
		if (options.failFindOn != null && FileSystem.exists(Path.join([out, "Other.mli"])))
			throw '$name: rejected Other.mli remained on disk';
		if (artifacts.isRecorded("Main.mli") != expectMli)
			throw '$name: expected manifest Main.mli=$expectMli';
		if (options.failFindOn != null && artifacts.isRecorded("Other.mli"))
			throw '$name: rejected Other.mli remained in manifest';
	}

	/** An interface request must never let a failed Dune command count as a pass. **/
	static function rejectFalsePass(root:String, failed:String):Void {
		final out = Path.join([root, failed]);
		FileSystem.createDirectory(out);
		File.saveContent(Path.join([out, "_GeneratedFiles.json"]), '{"version":1,"id":7}');
		final revision = "sha256:" + Sha256.encode("runner");
		final artifacts = new OcamlArtifactManifestBuilder(out, revision, revision, "portable");
		final phases:Array<OcamlBuildTimingPhase> = [
			for (id in ["dune_build", "dune_exec"])
				{id: id, elapsedMilliseconds: 1, exitCode: id == failed ? 7 : 0}
		];
		OcamlBuildTimingReportWriter.write(out, "native", "executable", "./main.exe", true, true, "infer", phases, {
			status: "passed",
			exitCode: 0,
			nativeBuildRan: true,
			duneBuildMilliseconds: 1,
			interfaceMilliseconds: 0,
			targetRunMilliseconds: 1
		}, artifacts);
		if (OcamlBuildTimingInspection.inspectOutput(out).status != "invalid")
			throw 'Accepted a passed timing report with a failed $failed';
	}

	static function main():Void {
		if (Sys.systemName() == "Windows")
			return;
		final root = FileSystem.absolutePath(".tmp/ocaml_build_runner_" + Std.random(1000000000));
		final build = "build ./main.bc\n";
		final exec = "exec ./main.bc\n";
		final rebuild = "rebuild ./main.bc\n";
		try {
			check(root, "missing ocamlfind", {
				commands: build + exec,
				diagnostic: "ocamlfind",
				exitCode: 0,
				failedPhase: "mli_toolchain_probe"
			});
			check(root, "native build", {
				buildOnly: true,
				commands: "build ./main.exe\n",
				diagnostic: "ocamlfind",
				exitCode: 0,
				failedPhase: "mli_toolchain_probe"
			});
			check(root, "strict probe", {
				mliStrict: true,
				commands: "",
				diagnostic: "ocamlfind",
				exitCode: 127
			});
			check(root, "build failure", {
				buildOnly: true,
				failDune: "build",
				commands: "build ./main.exe\n",
				diagnostic: "dune build failed",
				exitCode: 7
			});
			check(root, "inference", {
				findExit: 13,
				commands: build + exec,
				diagnostic: "Failed to infer",
				exitCode: 0,
				failedPhase: "mli_infer"
			});
			check(root, "partial inference rollback", {
				findExit: 13,
				failFindOn: "Other.ml",
				commands: build + exec,
				diagnostic: "Failed to infer",
				exitCode: 0,
				failedPhase: "mli_infer"
			});
			check(root, "inference exception rollback", {
				findExit: 0,
				throwOnReadOnlyDir: true,
				commands: build + exec,
				diagnostic: "Failed to infer .mli:",
				exitCode: 0,
				failedPhase: "mli_infer"
			});
			check(root, "strict inference", {
				findExit: 13,
				mliStrict: true,
				commands: build,
				diagnostic: "Failed to infer",
				exitCode: 1
			});
			check(root, "run failure", {
				findExit: 13,
				failDune: "exec",
				commands: build + exec,
				diagnostic: "dune exec failed",
				exitCode: 7
			});
			check(root, "all", {
				mli: "all",
				findExit: 0,
				failDune: "ensure",
				commands: build + "ensure \n" + exec,
				diagnostic: "Failed to build .cmi",
				exitCode: 0,
				failedPhase: "mli_ensure"
			});
			check(root, "strict all ensure", {
				mli: "all",
				mliStrict: true,
				findExit: 0,
				failDune: "ensure",
				commands: build + "ensure \n",
				diagnostic: "Failed to build .cmi",
				exitCode: 1,
				failedPhase: "mli_ensure"
			});
			check(root, "validation", {
				findExit: 0,
				failDune: "rebuild",
				commands: build + rebuild + exec,
				diagnostic: "dune rebuild failed",
				exitCode: 0,
				failedPhase: "mli_rebuild"
			});
			check(root, "validation build-only rollback", {
				buildOnly: true,
				findExit: 0,
				failDune: "rebuild",
				commands: "build ./main.exe\nrebuild ./main.exe\n",
				diagnostic: "dune rebuild failed",
				exitCode: 0,
				failedPhase: "mli_rebuild"
			});
			check(root, "strict validation", {
				mliStrict: true,
				findExit: 0,
				failDune: "rebuild",
				commands: build + rebuild,
				diagnostic: "dune rebuild failed",
				exitCode: 7
			});
			check(root, "all success", {
				mli: "all",
				mliStrict: true,
				findExit: 0,
				expectGeneratedMli: true,
				commands: build + "ensure \n" + rebuild + exec,
				diagnostic: "Built OCaml",
				exitCode: 0
			});
			check(root, "unknown", {
				mli: "unknown",
				findExit: 0,
				commands: build + exec,
				diagnostic: "Unknown ocaml_mli mode",
				exitCode: 0,
				failedPhase: "mli_infer"
			});
			check(root, "strict unknown", {
				mli: "unknown",
				mliStrict: true,
				findExit: 0,
				commands: build,
				diagnostic: "Unknown ocaml_mli mode",
				exitCode: 2,
				failedPhase: "mli_infer"
			});
			rejectFalsePass(root, "dune_build");
			rejectFalsePass(root, "dune_exec");
		} catch (error:haxe.Exception) {
			removeTree(root);
			throw error;
		}
		removeTree(root);
	}
}
