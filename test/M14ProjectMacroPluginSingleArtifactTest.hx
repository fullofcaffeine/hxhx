import haxe.io.Path;
import hxhx.macro.ProjectMacroPluginCache;
import hxhx.macro.ProjectMacroPluginCache.ProjectMacroPluginRequest;
import hxhxmacrohost.NativeMacroModuleReceipt;
import sys.FileSystem;
import sys.io.File;

/** Verifies `ProjectMacroPluginCache.ensure` builds only the requested artifact (`.cmxs` or `.cma`), writes single-artifact receipts, and retains prior `build-*` dirs across kind switches. **/
class M14ProjectMacroPluginSingleArtifactTest {
	static function require(condition:Bool, message:String):Void
		if (!condition)
			throw message;

	static function expectFailure(label:String, fn:Void->Void, expected:String):Void {
		var message = "";
		try
			fn()
		catch (error:String)
			message = error
		catch (error:haxe.Exception)
			message = error.message;
		require(message.indexOf(expected) >= 0, '$label: expected `$expected`, got `$message`');
	}

	static function writeExec(path:String, body:String):Void {
		File.saveContent(path, body);
		final p = new sys.io.Process("chmod", ["+x", path]);
		require(p.exitCode() == 0, "chmod failed: " + path);
		p.close();
	}

	static function ensureDirectory(path:String):Void {
		try {
			FileSystem.createDirectory(path);
		} catch (error:haxe.Exception) {
			if (!FileSystem.exists(path) || !FileSystem.isDirectory(path))
				throw error;
		}
	}

	static function main():Void {
		ensureDirectory(".tmp");
		final root = Path.normalize(FileSystem.fullPath(".tmp") + "/m14-plugin-single-artifact-" + Std.string(Std.int(haxe.Timer.stamp() * 1000000)));
		try {
			final srcDir = root + "/src", runtimeDir = root + "/runtime", cacheRoot = root + "/cache";
			final sourceFile = srcDir + "/SampleMacro.hx", duneLog = root + "/dune-targets.log";
			final stubCompiler = root + "/stub-compiler.sh", stubDune = root + "/stub-dune.sh", stubOcamlopt = root + "/stub-ocamlopt.sh";
			FileSystem.createDirectory(srcDir);
			FileSystem.createDirectory(runtimeDir);
			File.saveContent(sourceFile, "class SampleMacro {}\n");
			File.saveContent(runtimeDir + "/HxRuntime.ml", "let v = 1\n");

			writeExec(stubOcamlopt, "#!/bin/sh\nset -eu\ncase \"$1\" in -version) echo 5.4.0;; -config) echo \"version: 5.4.0\";; *) exit 1;; esac\n");
			writeExec(stubCompiler,
				"#!/bin/sh\nset -eu\nout_dir=\"\"; plugin_id=\"\"\nwhile [ \"$#\" -gt 0 ]; do case \"$1\" in\n"
				+ "  --hxhx-out) out_dir=\"$2\"; shift 2;;\n"
				+ "  -D) case \"$2\" in ocaml_plugin_register_macro=*) plugin_id=\"${2#ocaml_plugin_register_macro=}\";; esac; shift 2;;\n"
				+ "  *) shift;; esac; done\n"
				+ "lib=\"hxhx_macro_plugin_$(printf \"%s\" \"$plugin_id\" | tr \"[:upper:]\" \"[:lower:]\" | sed \"s/[^a-z0-9]/_/g\")\"\n"
				+ "echo \"exe=${out_dir}/${lib}.cma\"\necho \"macro_context_source[0]="
				+ sourceFile
				+ "\"\n");
			writeExec(stubDune,
				"#!/bin/sh\nset -eu\nif [ \"${1:-}\" = \"--version\" ]; then echo 3.21.0; exit 0; fi\n"
				+ "root_dir=\"\"; targets=\"\"; shift\nwhile [ \"$#\" -gt 0 ]; do case \"$1\" in\n"
				+
				"  --root) root_dir=\"$2\"; shift 2;; --display) shift 2;; --cache=*|--cache-storage-mode=*) shift;; *) targets=\"$targets $1\"; shift;; esac; done\n"
				+ "printf \"%s\\n\" \"${targets# }\" >> \""
				+ duneLog
				+ "\"\nmkdir -p \"${root_dir}/_build/default\"\n"
				+ "for t in $targets; do printf \"stub\\n\" > \"${root_dir}/_build/default/${t#./}\"; done\n");

			function makeRequest(artifactKind:String, compilerIdentity:String):ProjectMacroPluginRequest {
				return {
					declarations: ["SampleMacro.expand"],
					macroClassPaths: [srcDir],
					classPaths: [srcDir],
					defines: [],
					cwd: root,
					supportClassPath: srcDir,
					contextClassPath: srcDir,
					runtimeSourceDirectories: [runtimeDir],
					cacheRoot: cacheRoot,
					compilerIdentity: compilerIdentity,
					ocamlVersion: "5.4.0",
					compiler: {
						program: "/bin/sh",
						leadingArgs: [stubCompiler]
					},
					dune: stubDune,
					ocamlopt: stubOcamlopt,
					artifactKind: artifactKind,
					lockTimeoutSeconds: 30,
					buildTimeoutSeconds: 60,
					progress: _ -> {}
				};
			}

			// Dune shared cache defaults on when DUNE_CACHE is unset, and honors explicit overrides.
			final defaultDuneArgs = ProjectMacroPluginCache.duneBuildArgs("/tmp/plugin", "demo_lib", ".cmxs", "", "");
			require(defaultDuneArgs.contains("--cache=enabled") && defaultDuneArgs.contains("--cache-storage-mode=copy"),
				"unset DUNE_CACHE must enable shared cache with copy storage: " + defaultDuneArgs.join(" "));
			final disabledDuneArgs = ProjectMacroPluginCache.duneBuildArgs("/tmp/plugin", "demo_lib", ".cmxs", "disabled", "");
			require(!disabledDuneArgs.contains("--cache=enabled") && !disabledDuneArgs.contains("--cache-storage-mode=copy"),
				"explicit DUNE_CACHE=disabled must not force --cache=enabled: " + disabledDuneArgs.join(" "));
			final explicitEnabledArgs = ProjectMacroPluginCache.duneBuildArgs("/tmp/plugin", "demo_lib", ".cmxs", "enabled", "");
			require(!explicitEnabledArgs.contains("--cache=enabled") && explicitEnabledArgs.contains("--cache-storage-mode=copy"),
				"explicit DUNE_CACHE=enabled must defer cache flag while defaulting copy storage: " + explicitEnabledArgs.join(" "));
			final explicitModeArgs = ProjectMacroPluginCache.duneBuildArgs("/tmp/plugin", "demo_lib", ".cmxs", "", "hardlink");
			require(explicitModeArgs.contains("--cache=enabled") && !explicitModeArgs.contains("--cache-storage-mode=copy"),
				"explicit DUNE_CACHE_STORAGE_MODE must be honored: " + explicitModeArgs.join(" "));

			expectFailure("invalid artifactKind", () -> ProjectMacroPluginCache.ensure(makeRequest("both", "id-invalid")), "unsupported artifactKind");
			require(!FileSystem.exists(duneLog), "invalid artifactKind should not invoke dune");

			final nativeBuilt = ProjectMacroPluginCache.ensure(makeRequest(NativeMacroModuleReceipt.NATIVE_ARTIFACT, "id-native"));
			require(nativeBuilt.outcome.match(Built(_))
				&& StringTools.endsWith(nativeBuilt.activation.artifactPath, ".cmxs"), "expected cold .cmxs build");
			require(!FileSystem.exists(nativeBuilt.activation.artifactPath.substr(0, nativeBuilt.activation.artifactPath.length - 5) + ".cma"),
				"native build must not produce sibling .cma");
			final nativeReceipt = File.getContent(nativeBuilt.receiptPath);
			require(nativeReceipt.indexOf('"native"') >= 0
				&& nativeReceipt.indexOf('"bytecode"') == -1, "native receipt must omit bytecode");
			require(ProjectMacroPluginCache.ensure(makeRequest(NativeMacroModuleReceipt.NATIVE_ARTIFACT, "id-native")).outcome.match(Reused),
				"expected warm native cache hit");

			final byteBuilt = ProjectMacroPluginCache.ensure(makeRequest(NativeMacroModuleReceipt.BYTECODE_ARTIFACT, "id-byte"));
			require(byteBuilt.outcome.match(Built(_))
				&& StringTools.endsWith(byteBuilt.activation.artifactPath, ".cma"), "expected cold .cma build");
			require(!FileSystem.exists(byteBuilt.activation.artifactPath.substr(0, byteBuilt.activation.artifactPath.length - 4) + ".cmxs"),
				"bytecode build must not produce sibling .cmxs");
			final byteReceipt = File.getContent(byteBuilt.receiptPath);
			require(byteReceipt.indexOf('"bytecode"') >= 0 && byteReceipt.indexOf('"native"') == -1, "bytecode receipt must omit native");
			require(ProjectMacroPluginCache.ensure(makeRequest(NativeMacroModuleReceipt.BYTECODE_ARTIFACT, "id-byte")).outcome.match(Reused),
				"expected warm bytecode cache hit");

			final switched = ProjectMacroPluginCache.ensure(makeRequest(NativeMacroModuleReceipt.BYTECODE_ARTIFACT, "id-native"));
			switch (switched.outcome) {
				case Built(reason):
					require(reason.indexOf("bytecode is required") >= 0, "unexpected switch rebuild reason: " + reason);
				case Reused:
					throw "switching from native to bytecode reused incompatible receipt";
			}
			require(StringTools.endsWith(switched.activation.artifactPath, ".cma"), "switched activation must be .cma");

			// Switching back from a bytecode-only receipt to native must retain the prior bytecode build-* dir.
			final switchedBack = ProjectMacroPluginCache.ensure(makeRequest(NativeMacroModuleReceipt.NATIVE_ARTIFACT, "id-native"));
			require(switchedBack.outcome.match(Built(_)) && StringTools.endsWith(switchedBack.activation.artifactPath, ".cmxs"),
				"bytecode->native switch must rebuild .cmxs");
			require(FileSystem.exists(switched.activation.artifactPath), "prior bytecode build-* dir must be kept for concurrent readers");
			require(!FileSystem.exists(nativeBuilt.activation.artifactPath), "builds older than the previous receipt must be pruned");

			final duneLines = File.getContent(duneLog)
				.split("\n")
				.map(StringTools.trim)
				.filter(line -> line.length > 0);
			final expectedExts = [".cmxs", ".cma", ".cma", ".cmxs"];
			require(duneLines.length == expectedExts.length, "unexpected dune invocations: " + duneLines.join(" | "));
			for (i in 0...expectedExts.length) {
				final other = expectedExts[i] == ".cmxs" ? ".cma" : ".cmxs";
				require(StringTools.endsWith(duneLines[i], expectedExts[i])
					&& duneLines[i].indexOf(other) == -1, "dune target mismatch: " + duneLines[i]);
			}

			Sys.println("PROJECT_MACRO_PLUGIN_SINGLE_ARTIFACT:PASS");
			@:privateAccess ProjectMacroPluginCache.deleteTree(root);
		} catch (error:String) {
			@:privateAccess ProjectMacroPluginCache.deleteTree(root);
			throw error;
		} catch (error:haxe.Exception) {
			@:privateAccess ProjectMacroPluginCache.deleteTree(root);
			throw error;
		}
	}
}
