import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

class M8DuneErgonomicsIntegrationTest {
	static function assertContains(haystack:String, needle:String, label:String):Void {
		if (haystack.indexOf(needle) < 0) {
			throw label + ": expected to find '" + needle + "', got:\n" + haystack;
		}
	}

	static function assertNotContains(haystack:String, needle:String, label:String):Void {
		if (haystack.indexOf(needle) >= 0) {
			throw label + ": expected not to find '" + needle + "', got:\n" + haystack;
		}
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function runHaxeCapture(args:Array<String>, ?pathPrefix:String):{code:Int, output:String} {
		final previousPath = Sys.getEnv("PATH");
		if (pathPrefix != null) {
			final sep = Sys.systemName() == "Windows" ? ";" : ":";
			final nextPath = previousPath == null || previousPath.length == 0 ? pathPrefix : pathPrefix + sep + previousPath;
			Sys.putEnv("PATH", nextPath);
		}
		var result:{code:Int, output:String};
		try {
			final p = new Process("haxe", args);
			final out = p.stdout.readAll().toString();
			final err = p.stderr.readAll().toString();
			final code = p.exitCode();
			p.close();
			result = {code: code, output: out + err};
		} catch (error:haxe.Exception) {
			if (pathPrefix != null)
				Sys.putEnv("PATH", previousPath == null ? "" : previousPath);
			throw error;
		}
		if (pathPrefix != null)
			Sys.putEnv("PATH", previousPath == null ? "" : previousPath);
		return result;
	}

	static function runWithPathPrefix(args:Array<String>, ?pathPrefix:String):{code:Int, output:String} {
		return runHaxeCapture(args, pathPrefix);
	}

	static function commonArgs(cp:String, mainClass:String, outDir:String):Array<String> {
		return [
			"-cp",
			cp,
			"-main",
			mainClass,
			"--no-output",
			"-lib",
			"reflaxe.ocaml",
			"-D",
			"no-traces",
			"-D",
			"no_traces",
			"-D",
			"ocaml_output=" + outDir
		];
	}

	static function main() {
		final workRoot = Path.join([".tmp", "m8_dune_ergonomics_" + Std.string(Std.int(Date.now().getTime()))]);
		FileSystem.createDirectory(workRoot);

		try {
			// 1. Existing ergonomics check: -D ocaml_no_build skips dune and writes libraries + entry.
			final noBuildOut = Path.join([workRoot, "no_build_out"]);
			FileSystem.createDirectory(noBuildOut);
			final noBuildArgs = commonArgs("test", "pkg.M8DuneErgonomicsMain",
				noBuildOut).concat(["-D", "ocaml_no_build", "-D", "ocaml_dune_libraries=unix,extlib"]);
			final noBuildRes = runWithPathPrefix(noBuildArgs);
			if (noBuildRes.code != 0)
				throw "haxe compile with -D ocaml_no_build failed: " + noBuildRes.code + "\n" + noBuildRes.output;
			if (FileSystem.exists(Path.join([noBuildOut, "_build"])))
				throw "-D ocaml_no_build unexpectedly invoked dune";

			final dunePath = Path.join([noBuildOut, "dune"]);
			if (!FileSystem.exists(dunePath))
				throw "missing dune file: " + dunePath;
			final dune = File.getContent(dunePath);
			assertContains(dune, "(libraries hx_runtime unix extlib)", "dune libraries include extlib");

			final needle = "(name ";
			final start = dune.indexOf(needle);
			if (start < 0)
				throw "failed to find '(name ...)' in dune file";
			final end = dune.indexOf(")", start);
			if (end < 0)
				throw "failed to parse exe name from dune file";
			final exeName = StringTools.trim(dune.substr(start + needle.length, end - (start + needle.length)));
			final entryPath = Path.join([noBuildOut, exeName + ".ml"]);
			if (!FileSystem.exists(entryPath))
				throw "missing entry module: " + entryPath;
			final entry = File.getContent(entryPath);
			assertContains(entry, "Pkg_M8DuneErgonomicsMain.main ()", "entry calls main module");

			// 2. -D ocaml_emit_only skips dune even when the dune stanza names a missing library.
			final emitOnlyOut = Path.join([workRoot, "emit_only_out"]);
			FileSystem.createDirectory(emitOnlyOut);
			final emitOnlyRes = runWithPathPrefix(commonArgs("test", "pkg.M8DuneErgonomicsMain", emitOnlyOut).concat([
				"-D",
				"ocaml_emit_only",
				"-D",
				"ocaml_dune_libraries=hxhx_intentionally_missing_dune_library"
			]));
			if (emitOnlyRes.code != 0)
				throw "-D ocaml_emit_only failed unexpectedly: " + emitOnlyRes.code + "\n" + emitOnlyRes.output;
			if (FileSystem.exists(Path.join([emitOnlyOut, "_build"])))
				throw "-D ocaml_emit_only unexpectedly invoked dune";

			// 3. Default build (without -D ocaml_build) fails closed when dune build fails.
			final failBuildOut = Path.join([workRoot, "fail_build_out"]);
			FileSystem.createDirectory(failBuildOut);
			final failBuildRes = runWithPathPrefix(commonArgs("test", "pkg.M8DuneErgonomicsMain",
				failBuildOut).concat(["-D", "ocaml_dune_libraries=hxhx_intentionally_missing_dune_library"]));
			if (failBuildRes.code == 0)
				throw "default dune build failure unexpectedly exited 0:\n" + failBuildRes.output;
			assertContains(failBuildRes.output, "dune build failed", "default dune build failure diagnostic");
			assertContains(failBuildRes.output, "hxhx_intentionally_missing_dune_library", "default dune build failure preserves dune output");
			assertNotContains(failBuildRes.output, "(skipping)", "default dune build failure must not warn-and-skip");

			// 4. Default -D ocaml_run (without -D ocaml_build) fails closed when dune exec exits non-zero.
			final execFailSrc = Path.join([workRoot, "exec_fail_src"]);
			FileSystem.createDirectory(execFailSrc);
			File.saveContent(Path.join([execFailSrc, "ExecFailMain.hx"]), "class ExecFailMain {\n\tstatic function main() {\n\t\tSys.exit(7);\n\t}\n}\n");
			final failExecOut = Path.join([workRoot, "fail_exec_out"]);
			FileSystem.createDirectory(failExecOut);
			final failExecRes = runWithPathPrefix(commonArgs(execFailSrc, "ExecFailMain", failExecOut).concat(["-D", "ocaml_run"]));
			if (failExecRes.code == 0)
				throw "default dune exec failure unexpectedly exited 0:\n" + failExecRes.output;
			assertContains(failExecRes.output, "dune exec failed (exit 7)", "default dune exec failure diagnostic");
			assertNotContains(failExecRes.output, "(skipping)", "default dune exec failure must not warn-and-skip");

			// 5. Missing dune on PATH: default emits cleanly, explicit -D ocaml_build / -D ocaml_run fail closed.
			if (Sys.systemName() != "Windows") {
				final stubBin = Path.join([workRoot, "missing_dune_bin"]);
				FileSystem.createDirectory(stubBin);
				final stubDune = Path.join([stubBin, "dune"]);
				File.saveContent(stubDune, "#!/bin/sh\nexit 1\n");
				if (Sys.command("chmod", ["+x", stubDune]) != 0)
					throw "failed to mark stub dune executable";

				final missingDefaultOut = Path.join([workRoot, "missing_dune_default"]);
				FileSystem.createDirectory(missingDefaultOut);
				final missingDefaultRes = runWithPathPrefix(commonArgs("test", "pkg.M8DuneErgonomicsMain", missingDefaultOut), stubBin);
				if (missingDefaultRes.code != 0)
					throw "missing dune without -D ocaml_build failed unexpectedly: " + missingDefaultRes.code + "\n" + missingDefaultRes.output;
				if (!FileSystem.exists(Path.join([missingDefaultOut, "dune"])))
					throw "missing dune default compile did not emit dune file";
				if (FileSystem.exists(Path.join([missingDefaultOut, "_build"])))
					throw "missing dune default compile unexpectedly created _build";

				final missingStrictOut = Path.join([workRoot, "missing_dune_strict"]);
				FileSystem.createDirectory(missingStrictOut);
				final missingStrictRes = runWithPathPrefix(commonArgs("test", "pkg.M8DuneErgonomicsMain",
					missingStrictOut).concat(["-D", "ocaml_build=native"]), stubBin);
				if (missingStrictRes.code == 0)
					throw "missing dune with -D ocaml_build=native unexpectedly exited 0:\n" + missingStrictRes.output;
				assertContains(missingStrictRes.output, "dune/ocamlc not found on PATH", "missing dune with -D ocaml_build=native");

				final missingRunOut = Path.join([workRoot, "missing_dune_run"]);
				FileSystem.createDirectory(missingRunOut);
				final missingRunRes = runWithPathPrefix(commonArgs("test", "pkg.M8DuneErgonomicsMain", missingRunOut).concat(["-D", "ocaml_run"]), stubBin);
				if (missingRunRes.code == 0)
					throw "missing dune with -D ocaml_run unexpectedly exited 0:\n" + missingRunRes.output;
				assertContains(missingRunRes.output, "dune/ocamlc not found on PATH", "missing dune with -D ocaml_run");
			}
		} catch (error:haxe.Exception) {
			deleteRecursive(workRoot);
			throw error;
		}
		deleteRecursive(workRoot);
	}
}
