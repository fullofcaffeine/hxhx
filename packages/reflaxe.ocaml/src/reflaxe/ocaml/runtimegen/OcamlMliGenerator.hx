package reflaxe.ocaml.runtimegen;

#if (macro || reflaxe_runtime)
import haxe.io.Path;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestBuilder;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestModel.OcamlArtifactKind;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestModel.OcamlArtifactOwner;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestModel.OcamlArtifactSourceKind;
import reflaxe.ocaml.artifacts.OcamlArtifactManifestModel.OcamlArtifactStability;
import reflaxe.ocaml.runtimegen.OcamlBuildRunner.BuildResult;

/**
	Generates OCaml `*.mli` interface files for emitted modules.

	Why this exists
	--------------
	When emitting OCaml, you often want interface files even if you don't intend to
	hand-write them:

	- A `.mli` makes OCaml's compilation model more explicit and tends to produce
	  clearer module-boundary error messages.
	- It provides a "starting point" if you later want to curate a stable public
	  API for a dune library (hide internals, keep types abstract, etc.).

	What we generate (and what we *don't*)
	--------------------------------------
	This generator intentionally does **not** attempt to derive signatures from
	Haxe types. Doing so correctly would require re-implementing OCaml's type
	inference rules (generalization/value restriction, hidden equalities, etc.) and
	would be easy to drift from the true emitted semantics.

	Instead we run the OCaml compiler's interface printer:

	- Build the emitted project with dune (so `*.cmi` exist in `_build/`).
	- Run `ocamlc -i` (via `ocamlfind`) on each selected `*.ml`.
	- Write the inferred interface to a sibling `*.mli` (skipping files that
	  already have a `*.mli`).

	How selection works
	-------------------
	We currently generate interfaces for `*.ml` under the output directory,
	excluding:

	- `_build/` artifacts
	- `runtime/` (this repo's runtime is already maintained manually and can
	  contain hand-authored `*.mli` files)

	If/when we ship a curated public-API mode, selection will likely become more
	explicit (e.g. only for certain modules, or emitting into a separate folder).
**/
typedef GeneratedMliEntry = {
	final mliRel:String;
	final sourceRel:String;
	final created:Bool;
}

enum MliInferenceOutcome {
	Inferred(entries:Array<GeneratedMliEntry>);
	Failed(message:String);
}

class OcamlMliGenerator {
	static inline final BUILD_DIR = "_build";
	static inline final RUNTIME_DIR = "runtime";

	static function normalizeCompiledBaseName(base:String):String {
		if (base == null || base.length == 0)
			return base;
		final c = base.charCodeAt(0);
		final isUpper = c >= 65 && c <= 90;
		return isUpper ? (String.fromCharCode(c + 32) + base.substr(1)) : base;
	}

	static function isHiddenOrBuildArtifact(pathRel:String):Bool {
		if (pathRel == null || pathRel.length == 0)
			return true;
		final parts = pathRel.split("/");
		return parts.indexOf(BUILD_DIR) != -1;
	}

	static function isRuntimePath(pathRel:String):Bool {
		final parts = pathRel.split("/");
		return parts.length > 0 && parts[0] == RUNTIME_DIR;
	}

	static function listMlFilesRecursive(root:String, currentRel:String, out:Array<String>):Void {
		final currentAbs = currentRel.length == 0 ? root : Path.join([root, currentRel]);
		if (!sys.FileSystem.exists(currentAbs) || !sys.FileSystem.isDirectory(currentAbs))
			return;

		for (name in sys.FileSystem.readDirectory(currentAbs)) {
			if (name == "." || name == "..")
				continue;
			final nextRel = currentRel.length == 0 ? name : (currentRel + "/" + name);
			if (isHiddenOrBuildArtifact(nextRel) || isRuntimePath(nextRel))
				continue;
			final nextAbs = Path.join([root, nextRel]);
			if (!sys.FileSystem.exists(nextAbs))
				continue;
			if (sys.FileSystem.isDirectory(nextAbs)) {
				listMlFilesRecursive(root, nextRel, out);
				continue;
			}
			if (StringTools.endsWith(name, ".ml"))
				out.push(nextRel);
		}
	}

	static function uniqueDirsContainingCmi(buildRoot:String):Array<String> {
		final dirs = new Map<String, Bool>();

		function walk(abs:String):Void {
			if (!sys.FileSystem.exists(abs) || !sys.FileSystem.isDirectory(abs))
				return;
			var hasCmi = false;
			for (name in sys.FileSystem.readDirectory(abs)) {
				if (name == "." || name == "..")
					continue;
				final child = Path.join([abs, name]);
				if (!sys.FileSystem.exists(child))
					continue;
				if (sys.FileSystem.isDirectory(child)) {
					walk(child);
				} else if (StringTools.endsWith(name, ".cmi")) {
					hasCmi = true;
				}
			}
			if (hasCmi)
				dirs.set(abs, true);
		}

		walk(buildRoot);

		final out:Array<String> = [];
		for (d in dirs.keys())
			out.push(d);
		out.sort(Reflect.compare);
		return out;
	}

	static function compiledCmiBaseNames(buildRoot:String):Map<String, Bool> {
		final bases = new Map<String, Bool>();

		function walk(abs:String):Void {
			if (!sys.FileSystem.exists(abs) || !sys.FileSystem.isDirectory(abs))
				return;
			for (name in sys.FileSystem.readDirectory(abs)) {
				if (name == "." || name == "..")
					continue;
				final child = Path.join([abs, name]);
				if (!sys.FileSystem.exists(child))
					continue;
				if (sys.FileSystem.isDirectory(child)) {
					walk(child);
					continue;
				}
				if (!StringTools.endsWith(name, ".cmi"))
					continue;
				final base = Path.withoutExtension(name);
				bases.set(normalizeCompiledBaseName(base), true);
			}
		}

		walk(buildRoot);
		return bases;
	}

	static function tryReadDuneLibraries(outDir:String):Array<String> {
		final dunePath = Path.join([outDir, "dune"]);
		if (!sys.FileSystem.exists(dunePath))
			return [];
		final content = sys.io.File.getContent(dunePath);

		// Minimal parse: look for `(libraries a b c)` in the generated dune stanza.
		// This is intentionally conservative: it only needs to cover our emitted
		// scaffold, not arbitrary dune syntax.
		final libs:Array<String> = [];
		final re = ~/\\(libraries\\s+([^\\)]+)\\)/g;
		if (re.match(content)) {
			final raw = re.matched(1);
			for (t in raw.split(" ")) {
				final s = StringTools.trim(t);
				if (s.length == 0)
					continue;
				// dune can include the local runtime library; ocamlfind won't know it.
				if (s == "hx_runtime")
					continue;
				libs.push(s);
			}
		}
		return libs;
	}

	static function runCapture(cmd:String, args:Array<String>):{code:Int, out:String, err:String} {
		final p = new sys.io.Process(cmd, args);
		try {
			final stdout = p.stdout.readAll().toString();
			final stderr = p.stderr.readAll().toString();
			final code = p.exitCode();
			p.close();
			return {code: code, out: stdout, err: stderr};
		} catch (e:Dynamic) {
			try
				p.close()
			catch (_:Dynamic) {}
			return {code: 1, out: "", err: "Process failed: " + Std.string(e)};
		}
	}

	public static function tryEnsureAllCmiBuilt(cfg:{outDir:String, exeName:String, mode:String}):BuildResult {
		final outDir = cfg.outDir;
		final exeName = cfg.exeName;
		final mode = cfg.mode != null ? cfg.mode : "native";
		final modeDir = (mode == "byte" || mode == "bytecode") ? "byte" : "native";

		// Collect all non-runtime `.ml` modules. We intentionally skip `runtime/`
		// because those interfaces are maintained manually in `std/runtime/`.
		final mlFiles:Array<String> = [];
		listMlFilesRecursive(outDir, "", mlFiles);
		if (mlFiles.length == 0)
			return Ok(null);

		// Dune stores compiled objects for executables under:
		//   _build/default/.<exeName>.eobjs/<modeDir>/
		final eobjsDir = Path.join([outDir, BUILD_DIR, "default", "." + exeName + ".eobjs", modeDir]);

		// Generate one cmi target per module. Dune normalizes compilation-unit file
		// names by lowercasing the first character (e.g. `Main` -> `main.cmi`).
		final targets:Array<String> = [];
		final seen:Map<String, Bool> = [];
		for (rel in mlFiles) {
			final base = Path.withoutExtension(Path.withoutDirectory(rel));
			if (base == null || base.length == 0)
				continue;
			final cmiBase = normalizeCompiledBaseName(base);
			if (seen.exists(cmiBase))
				continue;
			seen.set(cmiBase, true);
			final relTarget = Path.join([BUILD_DIR, "default", "." + exeName + ".eobjs", modeDir, cmiBase + ".cmi"]);
			targets.push(relTarget);
		}

		if (targets.length == 0)
			return Ok(null);

		// Build in batches to avoid exceeding command-line length on large outputs.
		final batchSize = 200;
		var i = 0;
		while (i < targets.length) {
			final batch = targets.slice(i, i + batchSize);
			i += batchSize;
			final exit = Sys.command("dune", ["build"].concat(batch));
			if (exit != 0) {
				return Err("Failed to build .cmi for ocaml_mli=all (dune exit " + exit + ").");
			}
		}

		// Best-effort sanity: ensure build artifacts exist where expected.
		if (!sys.FileSystem.exists(eobjsDir) || !sys.FileSystem.isDirectory(eobjsDir)) {
			// Dune might still succeed but place artifacts elsewhere if the stanza differs.
			// We don't fail here because `tryInferFromBuild` only needs `_build/default/`.
			return Ok("ocaml_mli=all: dune built .cmi targets, but expected eobjs dir missing: " + eobjsDir);
		}

		return Ok(null);
	}

	/**
		Attempts to infer `*.mli` files using build artifacts found in `_build/`,
		deferring artifact manifest recording until the caller validates the
		inferred interfaces with Dune. If inference fails partway through, any
		`.mli` files newly created during this pass are deleted before returning,
		while pre-existing hand-written `.mli` files are left untouched.
	**/
	public static function inferFromBuild(outDir:String, artifacts:OcamlArtifactManifestBuilder):MliInferenceOutcome {
		final buildDefault = Path.join([outDir, BUILD_DIR, "default"]);
		if (!sys.FileSystem.exists(buildDefault) || !sys.FileSystem.isDirectory(buildDefault)) {
			return Failed("ocaml_mli=infer requested but no dune build artifacts found at " + buildDefault);
		}

		// Dune only compiles the dependency closure needed for the requested target.
		// To keep inference robust (and to avoid requiring a "compile everything" pass),
		// we infer `.mli` only for modules that were actually compiled (i.e. have a `.cmi`).
		final compiledBases = compiledCmiBaseNames(buildDefault);

		final mlFiles:Array<String> = [];
		listMlFilesRecursive(outDir, "", mlFiles);
		if (mlFiles.length == 0)
			return Inferred([]);
		mlFiles.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));

		final includeDirs = uniqueDirsContainingCmi(buildDefault);
		final dunePkgs = tryReadDuneLibraries(outDir);
		final entries:Array<GeneratedMliEntry> = [];

		try {
			for (rel in mlFiles) {
				final base = normalizeCompiledBaseName(Path.withoutExtension(Path.withoutDirectory(rel)));
				if (!compiledBases.exists(base))
					continue;

				final abs = Path.join([outDir, rel]);
				final mliRel = rel.substr(0, rel.length - 3) + ".mli";
				final mliAbs = Path.join([outDir, mliRel]);
				if (sys.FileSystem.exists(mliAbs)) {
					final unchangedPrevious = artifacts.isUnchangedPrevious(mliRel);
					if (unchangedPrevious) {
						entries.push({mliRel: mliRel, sourceRel: rel, created: false});
					}
					continue;
				}

				final args:Array<String> = [];
				if (dunePkgs.length > 0) {
					args.push("-package");
					args.push(dunePkgs.join(","));
				}
				for (d in includeDirs) {
					args.push("-I");
					args.push(d);
				}
				// Also include source dirs so `#use`-style or local path lookups keep working
				// in early scaffolding (best-effort).
				args.push("-I");
				args.push(outDir);
				args.push("-I");
				args.push(Path.join([outDir, RUNTIME_DIR]));

				args.push("-i");
				args.push(abs);

				final res = runCapture("ocamlfind", ["ocamlc"].concat(args));
				if (res.code != 0) {
					rollbackCreated(outDir, entries);
					return Failed("Failed to infer .mli for " + rel + " (exit " + res.code + "):\n" + (res.err.length > 0 ? res.err : res.out));
				}

				final header = [
					"(* Generated by reflaxe.ocaml: inferred via `ocamlc -i` *)",
					"(* Source: " + rel + " *)",
					""
				].join("\n");
				entries.push({mliRel: mliRel, sourceRel: rel, created: true});
				sys.io.File.saveContent(mliAbs, header + res.out);
			}
		} catch (error:haxe.Exception) {
			rollbackCreated(outDir, entries);
			return Failed("Failed to infer .mli: " + error.message);
		}

		return Inferred(entries);
	}

	/** Records validated inferred `.mli` entries in the artifact manifest. **/
	public static function recordInferredInterfaces(artifacts:OcamlArtifactManifestBuilder, entries:Array<GeneratedMliEntry>):Void {
		for (entry in entries)
			recordInferredInterface(artifacts, entry.mliRel, entry.sourceRel);
	}

	/** Deletes `.mli` files newly created during a failed inference or validation pass. **/
	public static function rollbackCreated(outDir:String, entries:Array<GeneratedMliEntry>):Void {
		for (entry in entries) {
			if (!entry.created)
				continue;
			final mliAbs = Path.join([outDir, entry.mliRel]);
			if (sys.FileSystem.exists(mliAbs) && !sys.FileSystem.isDirectory(mliAbs))
				sys.FileSystem.deleteFile(mliAbs);
		}
	}

	/**
		Attempts to infer `*.mli` files using build artifacts found in `_build/`
		and immediately records them in the manifest on success.
	**/
	public static function tryInferFromBuild(outDir:String, artifacts:OcamlArtifactManifestBuilder):BuildResult {
		return switch (inferFromBuild(outDir, artifacts)) {
			case Inferred(entries):
				recordInferredInterfaces(artifacts, entries);
				Ok(null);
			case Failed(message):
				Err(message);
		};
	}

	static function recordInferredInterface(artifacts:OcamlArtifactManifestBuilder, mliPath:String, sourcePath:String):Void {
		artifacts.record({
			path: mliPath,
			kind: OcamlArtifactKind.InferredInterface,
			owner: OcamlArtifactOwner.MliInference,
			sourceKind: OcamlArtifactSourceKind.Inferred,
			sourcePath: sourcePath,
			license: "generated-output",
			profileEligibility: ["portable", "metal"],
			stability: OcamlArtifactStability.Stable,
			includeInSourceBundle: true
		});
	}
}
#end
