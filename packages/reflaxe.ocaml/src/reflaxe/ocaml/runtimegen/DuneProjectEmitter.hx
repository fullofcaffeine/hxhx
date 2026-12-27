package reflaxe.ocaml.runtimegen;

#if (macro || reflaxe_runtime)
import haxe.io.Path;
import reflaxe.ocaml.runtimegen.OcamlCheckedGeneratedText.OcamlCheckedGeneratedTextRecord;
import reflaxe.ocaml.runtimegen.OcamlRuntimeRequirementModel.OcamlRuntimeRequirement;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseModel.OcamlRuntimeUseDomain;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestBuilder;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestModel.OcamlArtifactKind;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestModel.OcamlArtifactOwner;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestModel.OcamlArtifactSourceKind;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestModel.OcamlArtifactStability;
import reflaxe.output.OutputManager;

typedef DuneProjectConfig = {
	final projectName:String;
	final exeName:String;
	final entryName:String;
	final reservedModuleNames:Array<String>;
	final mainModuleId:Null<String>;

	/**
		Optional plugin entry module.

		Why
		- Plugin artifacts are usually loaded for side-effect registration and should keep a
		  no-op entrypoint by default.
		- Some host-adapter proofs need the generated plugin artifact to run its `main`
		  module at dynlink load time so Haxe-authored registration glue can execute.
	**/
	final pluginMainModuleId:Null<String>;

	/**
		Optional direct hxhx provider registration emitted into the plugin entry module.

		Why
		- Native plugin artifacts loaded by `hxhx` should not need to execute arbitrary generated
		  Haxe/std modules just to announce their backend provider.
		- Keeping provider registration in the Dune entry module avoids duplicate OCaml unit names
		  when the host already has compiler/runtime modules loaded.
	**/
	final pluginRegisterPluginId:Null<String>;

	final pluginRegisterProviderType:Null<String>;
	final pluginLoadMarker:Null<String>;

	final duneLibraries:Array<String>;

	/**
		Controls the dune layout emitted for the output directory.

		- `"exe"` (default): emit an executable project.
		- `"lib"`: emit a library-only project (no entry module).
		- `"plugin"`: emit a plugin-capable executable (`(modes (native plugin) (byte plugin))`)
		  with a no-op entry module when no explicit entrypoint is provided.

		Additional layouts can be added later (e.g. lib+bin split).
	**/
	final duneLayout:Null<String>;

	/**
		Optional multi-executable configuration.

		If set and non-empty, the emitter generates a single `(executables ...)` stanza
		and writes one entry module per `name` (`name.ml`).

		Each entry module calls `<mainModuleId>.main ()` if provided.
	**/
	final executables:Null<Array<{name:String, mainModuleId:Null<String>}>>;
}

private enum DuneLayoutKind {
	Executable;
	Library;
	Plugin;
}

class DuneProjectEmitter {
	static inline final RUNTIME_LIB_NAME = "hx_runtime";
	static inline final LINE_DIRECTIVE_DISABLE_DEFINE = "ocaml_no_line_directives";
	static inline final FALLBACK_ENTRY_NAME = "reflaxe_ocaml_entry";

	static function escapeLineDirectivePath(path:String):String {
		if (path == null)
			return "";
		return StringTools.replace(StringTools.replace(path, "\\", "\\\\"), "\"", "\\\"");
	}

	public static function ocamlModuleNameFromHaxeModuleId(id:String):String {
		if (id == null || id.length == 0)
			return "Main";
		// OCaml module name is derived from filename; ensure leading uppercase.
		final first = id.charCodeAt(0);
		final isLower = first >= 97 && first <= 122;
		return isLower ? (String.fromCharCode(first - 32) + id.substr(1)) : id;
	}

	public static function defaultProjectName(outDir:String):String {
		final base = Path.withoutDirectory(Path.normalize(outDir));
		return sanitizeName(base.length > 0 ? base : "ocaml_app");
	}

	public static function defaultExeName(outDir:String):String {
		// Keep executable name lowercase to match dune conventions.
		return sanitizeName(defaultProjectName(outDir)).toLowerCase();
	}

	/**
		Chooses the OCaml module that starts one default executable.

		Most projects use the requested executable name directly. If another
		producer already owns that case-equivalent `.ml` path, use a private driver
		name instead. Dune can then copy that built driver to the requested public
		executable filename without replacing source from the program or runtime.
	**/
	public static function defaultEntryName(exeName:String, artifacts:OcamlArtifactManifestBuilder, reservedModuleNames:Array<String>):String {
		function isOwned(name:String):Bool {
			if (artifacts.hasCaseEquivalentPath(name + ".ml"))
				return true;
			final normalized = name.toLowerCase();
			for (moduleName in reservedModuleNames) {
				if (moduleName.toLowerCase() == normalized)
					return true;
			}
			return false;
		}

		if (!isOwned(exeName))
			return exeName;

		var candidate = FALLBACK_ENTRY_NAME;
		var suffix = 2;
		while (isOwned(candidate)) {
			candidate = FALLBACK_ENTRY_NAME + "_" + suffix;
			suffix += 1;
		}
		return candidate;
	}

	static function sanitizeName(name:String):String {
		final out = new StringBuf();
		for (i in 0...name.length) {
			final c = name.charCodeAt(i);
			final isAlphaNum = (c >= 97 && c <= 122) // a-z
				|| (c >= 65 && c <= 90) // A-Z
				|| (c >= 48 && c <= 57); // 0-9
			out.add(isAlphaNum ? String.fromCharCode(c) : "_");
		}
		var s = out.toString();
		if (s.length == 0)
			s = "ocaml_app";
		if (s.charCodeAt(0) >= 48 && s.charCodeAt(0) <= 57) {
			s = "_" + s;
		}
		return s;
	}

	static function escapeOcamlString(value:String):String {
		final raw = value == null ? "" : value;
		final out = new StringBuf();
		for (i in 0...raw.length) {
			final code = raw.charCodeAt(i);
			switch (code) {
				case 34:
					out.add("\\\"");
				case 92:
					out.add("\\\\");
				case 10:
					out.add("\\n");
				case 13:
					out.add("\\r");
				case 9:
					out.add("\\t");
				case _:
					out.add(String.fromCharCode(code));
			}
		}
		return out.toString();
	}

	static function normalizeDuneLayout(duneLayout:Null<String>):DuneLayoutKind {
		final raw = duneLayout != null ? StringTools.trim(duneLayout).toLowerCase() : "exe";
		return switch (raw) {
			case "exe" | "executable": DuneLayoutKind.Executable;
			case "lib" | "library": DuneLayoutKind.Library;
			case "plugin": DuneLayoutKind.Plugin;
			case _:
				throw "invalid ocaml_dune_layout `" + raw + "` (expected exe|lib|plugin)";
		}
	}

	public static function emit(output:OutputManager, cfg:DuneProjectConfig, artifacts:OcamlArtifactManifestBuilder, programRevision:String,
			activeProfile:String, runtimeRequirements:Array<OcamlRuntimeRequirement>, finalOutputAuthority:OcamlFinalRuntimeUseAuthority):Void {
		final projectName = cfg.projectName;
		final exeName = cfg.exeName;
		final entryName = cfg.entryName;
		final duneLayout = normalizeDuneLayout(cfg.duneLayout);
		final duneLibs = cfg.duneLibraries != null ? cfg.duneLibraries.filter(s -> s != null && StringTools.trim(s).length > 0) : [];
		final duneLibLine = duneLibs.length > 0 ? (" (libraries " + duneLibs.join(" ") + ")") : null;

		function requireUnconflictedEntry(name:String, layout:String):Void {
			final selected = defaultEntryName(name, artifacts, cfg.reservedModuleNames);
			if (selected != name) {
				throw 'Cannot generate the $layout entry "$name.ml" because another current-program module owns the same case-equivalent filename. '
					+ 'Choose a different executable name; automatic public-name mapping currently applies only to the default executable layout.';
			}
		}

		if (duneLayout == DuneLayoutKind.Plugin)
			requireUnconflictedEntry(exeName, "plugin");
		if (duneLayout == DuneLayoutKind.Executable && cfg.executables != null) {
			for (executable in cfg.executables) {
				if (executable != null && executable.name != null && StringTools.trim(executable.name).length > 0)
					requireUnconflictedEntry(StringTools.trim(executable.name), "explicit executable");
			}
		}

		function saveGenerated(path:String, contents:String, kind:OcamlArtifactKind):Void {
			output.saveFile(path, contents);
			artifacts.record({
				path: path,
				kind: kind,
				owner: OcamlArtifactOwner.DuneScaffold,
				sourceKind: OcamlArtifactSourceKind.Generated,
				sourcePath: null,
				license: "generated-output",
				profileEligibility: ["portable", "metal"],
				stability: OcamlArtifactStability.Stable,
				includeInSourceBundle: true
			});
		}

		function saveCheckedGenerated(path:String, record:OcamlCheckedGeneratedTextRecord, kind:OcamlArtifactKind):Void {
			OcamlCheckedGeneratedText.verify(record);
			finalOutputAuthority.observeGeneratedText(record.runtimeReferences, "checked-generated-text:" + path);
			saveGenerated(path, record.content, kind);
		}

		saveGenerated(".gitignore", "_build/\n*.install\n", OcamlArtifactKind.GitIgnore);

		saveGenerated("dune-project", [
			// Keep language version conservative for distro-provided dune (e.g. Debian bookworm ships 2.9.x).
			"(lang dune 2.9)",
			"(name " + projectName + ")",
			// Disable dune's executable-wrapping so we can rely on record-label method dispatch
			// across compilation units without fighting `-open Dune__exe -no-alias-deps`.
			"(wrapped_executables false)",
			"",
			"; Generated by reflaxe.ocaml"
		].join("\n"), OcamlArtifactKind.DuneProject);

		// Runtime library (M6): built from sources copied into `runtime/`.
		final runtimeDuneLines = [
			"(library",
			" (name " + RUNTIME_LIB_NAME + ")",
			" (wrapped false)",
			" (modules :standard)"
		];
		if (duneLibLine != null)
			runtimeDuneLines.push(duneLibLine);
		runtimeDuneLines.push(")");
		runtimeDuneLines.push("");
		runtimeDuneLines.push("; Generated by reflaxe.ocaml");
		saveGenerated("runtime/dune", runtimeDuneLines.join("\n"), OcamlArtifactKind.DuneStanza);

		final exeLibs = [RUNTIME_LIB_NAME].concat(duneLibs);

		inline function emitEntry(name:String, mainModuleId:Null<String>):Void {
			// Entry module: dune expects `<name>.ml` to exist for `(name ...)`.
			final mainModuleName = mainModuleId != null ? ocamlModuleNameFromHaxeModuleId(mainModuleId) : null;
			final entryBody = if (mainModuleName != null) {
				[
					"let () =",
					"  HxType.set_registry_init_hook HxTypeRegistry.init;",
					"  ignore (" + mainModuleName + ".main ())",
					""
				].join("\n");
			} else {
				"let () = ()\n";
			}
			#if (macro || reflaxe_host)
			final useLineDirectives = !haxe.macro.Context.defined(LINE_DIRECTIVE_DISABLE_DEFINE);
			#else
			final useLineDirectives = false;
			#end
			final entryFile = name + ".ml";
			final content = (useLineDirectives ? ("# 1 \"" + escapeLineDirectivePath(entryFile) + "\"\n") : "") + entryBody;
			saveGenerated(entryFile, content, OcamlArtifactKind.EntrySource);
		}

		function executableStanza(name:String, publicName:String):Array<String> {
			final lines = [
				"(executable",
				" (name " + name + ")",
				" (modules :standard)",
				" (libraries " + exeLibs.join(" ") + ")",
				" (modes (native exe) (byte exe)))"
			];
			if (name != publicName) {
				lines.push("");
				lines.push("(rule");
				lines.push(" (target " + publicName + ".exe)");
				lines.push(" (deps " + name + ".exe)");
				lines.push(" (action (copy " + name + ".exe " + publicName + ".exe)))");
				lines.push("");
				lines.push("(rule");
				lines.push(" (target " + publicName + ".bc)");
				lines.push(" (deps " + name + ".bc)");
				lines.push(" (action (copy " + name + ".bc " + publicName + ".bc)))");
			}
			lines.push("");
			lines.push("; Generated by reflaxe.ocaml");
			return lines;
		}

		inline function emitPluginRegistrationEntry(name:String, pluginId:String, providerType:String, marker:Null<String>):Void {
			#if (macro || reflaxe_host)
			final useLineDirectives = !haxe.macro.Context.defined(LINE_DIRECTIVE_DISABLE_DEFINE);
			#else
			final useLineDirectives = false;
			#end
			final entryFile = name + ".ml";
			final ownerId = "compiler-generated:" + entryFile + ":backend-provider-registration";
			final planRevision = OcamlCheckedGeneratedText.revision(ownerId, [
				programRevision,
				activeProfile,
				entryFile,
				pluginId,
				providerType,
				marker == null ? "" : marker,
				Std.string(useLineDirectives)
			]);
			final requirement = OcamlRuntimeRequirementLedger.requirementForCompilerInfrastructure(OcamlRuntimeRequirementLedger.HXHX_BACKEND_PLUGIN_HOST);
			final runtimeUseId = ownerId + ":runtime-use:register-provider-type";
			final checked = new OcamlCheckedGeneratedText(ownerId, planRevision, activeProfile, runtimeRequirements, [
				{
					id: runtimeUseId,
					planRevision: planRevision,
					ownerId: ownerId,
					requirementId: requirement.id,
					domain: OcamlRuntimeUseDomain.GeneratedText,
					exactSymbol: "HxHxBackendPluginHost.register_provider_type",
					role: "backend-provider-registration",
					order: 0,
					source: {
						file: "compiler-generated/" + entryFile,
						min: 0,
						max: 0
					},
					profileEligibility: requirement.profileEligibility,
					cardinality: 1
				}
			], finalOutputAuthority);
			if (useLineDirectives)
				checked.addLiteral("# 1 \"" + escapeLineDirectivePath(entryFile) + "\"\n");
			checked.addLiteral("let () =\n");
			if (marker != null && StringTools.trim(marker).length > 0)
				checked.addLiteral("  print_endline \"" + escapeOcamlString(marker) + "\";\n");
			checked.addLiteral("  ");
			checked.addRuntimeUse(runtimeUseId, planRevision, "HxHxBackendPluginHost.register_provider_type");
			checked.addLiteral(" \"" + escapeOcamlString(pluginId) + "\" \"" + escapeOcamlString(providerType) + "\"\n");
			saveCheckedGenerated(entryFile, checked.seal(), OcamlArtifactKind.EntrySource);
		}

		switch (duneLayout) {
			case DuneLayoutKind.Library:
				saveGenerated("dune", [
					"(library",
					" (name " + projectName + ")",
					" (wrapped false)",
					" (modules :standard)",
					" (libraries " + exeLibs.join(" ") + "))",
					"",
					"; Generated by reflaxe.ocaml"
				].join("\n"), OcamlArtifactKind.DuneStanza);
			case DuneLayoutKind.Plugin:
				saveGenerated("dune", [
					"(executable",
					" (name " + exeName + ")",
					" (modules :standard)",
					" (libraries " + exeLibs.join(" ") + ")",
					" (modes (native plugin) (byte plugin)))",
					"",
					"; Generated by reflaxe.ocaml"
				].join("\n"), OcamlArtifactKind.DuneStanza);
				if (cfg.pluginRegisterPluginId != null && cfg.pluginRegisterProviderType != null) {
					emitPluginRegistrationEntry(exeName, cfg.pluginRegisterPluginId, cfg.pluginRegisterProviderType, cfg.pluginLoadMarker);
				} else {
					emitEntry(exeName, cfg.pluginMainModuleId);
				}
			// No entry module in library-only mode.
			case DuneLayoutKind.Executable:
				final exes = cfg.executables != null ? cfg.executables.filter(e -> e != null && e.name != null && StringTools.trim(e.name).length > 0) : [];
				if (exes.length > 0) {
					final names = exes.map(e -> StringTools.trim(e.name));
					saveGenerated("dune", [
						"(executables",
						" (names " + names.join(" ") + ")",
						" (modules :standard)",
						" (libraries " + exeLibs.join(" ") + ")",
						" (modes (native exe) (byte exe)))",
						"",
						"; Generated by reflaxe.ocaml"
					].join("\n"), OcamlArtifactKind.DuneStanza);
					for (e in exes)
						emitEntry(StringTools.trim(e.name), e.mainModuleId);
				} else {
					saveGenerated("dune", executableStanza(entryName, exeName).join("\n"), OcamlArtifactKind.DuneStanza);
					emitEntry(entryName, cfg.mainModuleId);
				}
		}
	}
}
#end
