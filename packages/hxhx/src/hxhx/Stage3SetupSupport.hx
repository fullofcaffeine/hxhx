package hxhx;

import haxe.io.Path;
import hxhx.Stage1Compiler.Stage1Args;
import hxhx.runtime.NullableRuntimeString;
import backend.OcamlProfile;

private typedef HaxelibSpec = LibraryResolver.LibrarySpec;

/** Separates user lookup priority from target-selected standard-library providers. */
typedef Stage3ProjectClassPathInput = {
	final explicitPaths:Array<String>;
	final libraries:Array<LibraryResolver.LibrarySpec>;
	final cwd:String;
	final standardRoot:String;
	final targetDefine:String;
}

/**
	Stage3 library, classpath, and define setup helpers.

	Why
	- `Stage3Compiler` needs to orchestrate parse/type/emit, but a large part of
	  `runOne` was request setup: library metadata, macro host classpaths, resolver
	  classpaths, and conditional-compilation defines.

	What
	- Resolves requested libraries through the repo resolver.
	- Collects library-provided defines and macro expressions.
	- Builds macro-host and project classpath lists.
	- Builds the effective define map consumed by resolver/typer/backend stages.

	How
	- Preserve the existing ordering and deduplication rules.
	- Keep macro-state reads explicit because macros may mutate classpaths, defines,
	  and included modules before resolver setup runs.
**/
class Stage3SetupSupport {
	static inline function trim(value:String):String {
		return NullableRuntimeString.trimToEmpty(value);
	}

	public static function resolveLibraries(parsedLibs:Array<String>, cwd:String, allowProcesses:Bool = true):Array<HaxelibSpec> {
		final seen = new Map<String, Bool>();
		final out = new Array<HaxelibSpec>();
		for (lib in parsedLibs)
			out.push(LibraryResolver.resolve(lib, cwd, seen, 0, allowProcesses));
		return out;
	}

	public static function collectLibraryDefines(libsResolved:Array<HaxelibSpec>):Array<String> {
		final out = new Array<String>();
		for (s in libsResolved)
			for (d in s.defines)
				if (out.indexOf(d) == -1)
					out.push(d);
		return out;
	}

	public static function collectLibraryMacros(libsResolved:Array<HaxelibSpec>):Array<String> {
		final out = new Array<String>();
		for (s in libsResolved)
			for (m in s.macros)
				if (out.indexOf(m) == -1)
					out.push(m);
		return out;
	}

	public static function collectNekoNdllPaths(libsResolved:Array<HaxelibSpec>, cwd:String):Array<String> {
		final platforms = nekoNdllHostPlatforms();
		final out = new Array<String>();
		for (s in libsResolved) {
			for (p in s.classPaths) {
				for (root in nekoCandidateLibraryRoots(Stage3PathSupport.absFromCwd(cwd, p))) {
					for (platform in platforms) {
						final ndll = trailingSlash(Path.normalize(Path.join([root, "ndll", platform])));
						if (sys.FileSystem.exists(ndll) && sys.FileSystem.isDirectory(ndll) && out.indexOf(ndll) == -1)
							out.push(ndll);
					}
				}
			}
			for (arg in s.unknownArgs) {
				final nativeRoot = nekoNativeLinkPath(arg);
				if (nativeRoot == null)
					continue;
				final nativeRootAbs = Stage3PathSupport.absFromCwd(cwd, nativeRoot);
				var addedNativeRoot = false;
				for (platform in platforms) {
					final ndll = trailingSlash(Path.normalize(Path.join([nativeRootAbs, platform])));
					if (sys.FileSystem.exists(ndll) && sys.FileSystem.isDirectory(ndll)) {
						addedNativeRoot = true;
						if (out.indexOf(ndll) == -1)
							out.push(ndll);
					}
				}
				final direct = trailingSlash(Path.normalize(nativeRootAbs));
				if (isNekoPlatformPath(direct, platforms) && sys.FileSystem.exists(direct) && sys.FileSystem.isDirectory(direct)) {
					addedNativeRoot = true;
					if (out.indexOf(direct) == -1)
						out.push(direct);
				}
				if (!addedNativeRoot
					&& !isNekoPlatformPath(direct, platforms)
					&& sys.FileSystem.exists(direct)
					&& sys.FileSystem.isDirectory(direct)
					&& platforms.length > 0) {
					final synthesized = trailingSlash(Path.normalize(Path.join([nativeRootAbs, platforms[0]])));
					if (out.indexOf(synthesized) == -1)
						out.push(synthesized);
				}
			}
		}
		return out;
	}

	public static function nekoNdllHostPlatform():String {
		return nekoNdllHostPlatforms()[0];
	}

	public static function nekoNdllHostPlatforms():Array<String> {
		final system = Sys.systemName();
		final out = new Array<String>();
		function push(value:String):Void {
			if (value != null && value.length > 0 && out.indexOf(value) == -1)
				out.push(value);
		}
		push(nekoNdllPlatformForHost(system, hostArchitecture()));
		push(system);
		return out;
	}

	/**
		Returns the first Neko native-library folder to try for a host.

		Neko package folders distinguish 64-bit ARM (`MacArm64`,
		`LinuxArm64`, and `WindowsArm64`) from ordinary 64-bit hosts such as
		`Mac64`. Unknown and 32-bit architecture strings keep the historical
		64-bit-first fallback; `nekoNdllHostPlatforms` still tries the unsuffixed
		platform immediately afterwards.
	**/
	public static function nekoNdllPlatformForHost(system:String, architecture:String):String {
		final normalizedSystem = trim(system);
		final suffix = nekoNdllHostSuffixForArchitecture(architecture);
		return normalizedSystem + (suffix.length > 0 ? suffix : "64");
	}

	static function nekoNdllHostSuffixForArchitecture(architecture:String):String {
		final arch = trim(architecture).toLowerCase();
		if (arch == "aarch64" || arch == "arm64")
			return "Arm64";
		if (arch.indexOf("64") >= 0)
			return "64";
		return "";
	}

	static function hostArchitecture():String {
		for (name in ["PROCESSOR_ARCHITECTURE", "PROCESSOR_ARCHITEW6432", "HOSTTYPE"]) {
			final value = trim(Sys.getEnv(name));
			if (value.length > 0)
				return value;
		}
		try {
			final p = new sys.io.Process("uname", ["-m"]);
			final stdout = try {
				trim(p.stdout.readLine());
			} catch (_:haxe.io.Eof) {
				"";
			};
			final code = p.exitCode();
			p.close();
			if (code == 0 && stdout.length > 0)
				return stdout;
		} catch (_:haxe.Exception) {} catch (_:String) {}
		return "";
	}

	static function nekoCandidateLibraryRoots(classPath:String):Array<String> {
		final out = new Array<String>();
		function push(path:String):Void {
			if (path == null || path.length == 0)
				return;
			final normalized = Path.normalize(stripTrailingSlashes(path));
			if (out.indexOf(normalized) == -1)
				out.push(normalized);
		}
		push(classPath);
		final parent = Path.directory(stripTrailingSlashes(classPath));
		if (parent != null && parent.length > 0)
			push(parent);
		return out;
	}

	static function nekoNativeLinkPath(arg:String):Null<String> {
		if (arg == null)
			return null;
		if (!StringTools.startsWith(arg, "-L "))
			return null;
		final path = trim(arg.substr(3));
		return path.length == 0 ? null : path;
	}

	static function isNekoPlatformPath(path:String, platforms:Array<String>):Bool {
		final normalized = stripTrailingSlashes(Path.normalize(path));
		final base = Path.withoutDirectory(normalized);
		return platforms.indexOf(base) != -1;
	}

	static function stripTrailingSlashes(path:String):String {
		if (path == null)
			return "";
		var out = path;
		while (out.length > 1 && (StringTools.endsWith(out, "/") || StringTools.endsWith(out, "\\")))
			out = out.substr(0, out.length - 1);
		return out;
	}

	static function trailingSlash(path:String):String {
		return StringTools.endsWith(path, "/") ? path : path + "/";
	}

	public static function collectMacroStdPaths(cwd:String):Array<String> {
		final out = new Array<String>();
		final envStd = trim(Sys.getEnv("HAXE_STD_PATH"));
		if (envStd.length > 0)
			out.push(Path.normalize(envStd));
		final inferredStd = Stage1Args.inferStdRootForCwd(cwd);
		if (inferredStd.length > 0) {
			final normalized = Path.normalize(inferredStd);
			var seen = false;
			for (cp in out) {
				if (Path.normalize(cp) == normalized) {
					seen = true;
					break;
				}
			}
			if (!seen)
				out.push(inferredStd);
		}
		return out;
	}

	public static function macroHostClassPaths(parsedClassPaths:Array<String>, libsResolved:Array<HaxelibSpec>, cwd:String):Array<String> {
		final base = parsedClassPaths.map(cp -> Stage3PathSupport.absFromCwd(cwd, cp));
		final libs = new Array<String>();
		for (s in libsResolved)
			for (p in s.classPaths)
				libs.push(Stage3PathSupport.absFromCwd(cwd, p));
		final outAll = base.concat(libs);

		final stdCp = trim(Sys.getEnv("HAXE_STD_PATH"));
		if (stdCp.length == 0)
			return outAll;

		final stdAbs = Path.normalize(stdCp);
		final filtered = new Array<String>();
		for (cp in outAll) {
			if (Path.normalize(cp) != stdAbs)
				filtered.push(cp);
		}
		return filtered;
	}

	/**
		Selects project sources before standard-library providers. C++ and OCaml use the authored
		providers embedded in this compiler. Neko, JavaScript, and Lua use
		their target _std implementations before common declarations; missing overrides fall
		through to the common root. Explicit user roots retain their original priority,
		including an explicitly supplied common standard-library directory. Macro-host
		classpath construction remains separate because it compiles for the host target.
	**/
	public static function projectClassPaths(input:Stage3ProjectClassPathInput):Array<String> {
		final cwd = input.cwd;
		final base = input.explicitPaths.map(cp -> Stage3PathSupport.absFromCwd(cwd, cp));
		final libs = new Array<String>();
		for (s in input.libraries)
			for (p in s.classPaths)
				libs.push(Stage3PathSupport.absFromCwd(cwd, p));
		final extra = hxhx.macro.MacroState.listClassPaths().map(cp -> Stage3PathSupport.absFromCwd(cwd, cp));
		final out = base.concat(libs).concat(extra);
		final generatedHxDir = hxhx.macro.MacroState.getGeneratedHxDir();
		if (generatedHxDir != null && generatedHxDir.length > 0) {
			final generatedNorm = Path.normalize(generatedHxDir);
			var hasGeneratedDir = false;
			for (cp in out) {
				if (Path.normalize(cp) == generatedNorm) {
					hasGeneratedDir = true;
					break;
				}
			}
			if (!hasGeneratedDir)
				out.push(generatedHxDir);
		}

		final withCwd = ResolverStage.withImplicitCwdClassPath(out, cwd);
		function appendUnique(path:String):Void {
			final normalized = Path.normalize(path);
			for (existing in withCwd)
				if (Path.normalize(existing) == normalized)
					return;
			withCwd.push(normalized);
		}
		final bundledRoot = CompilerBundledSources.targetRoot(input.targetDefine);
		if (bundledRoot != null)
			appendUnique(bundledRoot);
		if (input.standardRoot.length > 0) {
			final common = Stage3PathSupport.absFromCwd(cwd, input.standardRoot);
			// Other targets retain their existing providers until their own promotion proof.
			if (input.targetDefine == "neko" || input.targetDefine == "js" || input.targetDefine == "lua") {
				final target = Path.join([common, input.targetDefine, "_std"]);
				if (sys.FileSystem.exists(target) && sys.FileSystem.isDirectory(target))
					appendUnique(target);
			}
			appendUnique(common);
		}
		return withCwd;
	}

	/**
		The target platform defines (`target.*` and `utf16`) that upstream Haxe 4.3.7 sets for the
		same output, which the 4.3 standard library uses to select code (`haxe.Timer`,
		`sys.thread`, `haxe.io.Path`, `StringTools`, `UnicodeString`, and Unicode iterators). The
		values were observed from upstream Haxe 4.3.7 with `haxe.macro.Context.getDefines()`:
		`--js` for JavaScript, and stock Haxe `cross` / `-lib reflaxe.ocaml` for OCaml, so native
		hxhx and stock Haxe give the OCaml target the same defines. Other backends are frozen until
		milestone F2 and keep their current defines (`haxe_ocaml-ac5i9.12`).
	**/
	static function upstreamTargetDefines(backendTargetDefine:String):Map<String, String> {
		return switch (backendTargetDefine) {
			case "js": [
					"target.name" => "js",
					"target.unicode" => "1",
					"target.utf16" => "1",
					"utf16" => "1",
					"target.atomics" => "1"
				];
			case "ocaml": [
					"target.name" => "cross",
					"target.static" => "1",
					"target.sys" => "1",
					"target.threaded" => "1",
					"target.unicode" => "1",
					"target.utf16" => "1",
					"utf16" => "1"
				];
			case _: [];
		};
	}

	public static function buildDefinesMap(allDefines:Array<String>, backendTargetDefine:String, backendId:String):haxe.ds.StringMap<String> {
		final definesMap = HxDefineMap.fromRawDefines(allDefines);
		definesMap.set("sys", "1");
		definesMap.set(backendTargetDefine, "1");
		// An explicit -D keeps its value; otherwise the target gets upstream's platform defines.
		for (name => value in upstreamTargetDefines(backendTargetDefine))
			if (!definesMap.exists(name))
				definesMap.set(name, value);
		// Native OCaml uses the authored provider branch even without a CLI output path.
		// An explicit output value remains available to the normal routing owner.
		if (backendTargetDefine == "ocaml" && !definesMap.exists("ocaml_output"))
			definesMap.set("ocaml_output", "1");
		for (n in hxhx.macro.MacroState.listDefineNames()) {
			definesMap.set(n, hxhx.macro.MacroState.definedValue(n));
		}
		if (backendId == "ocaml-stage3" || backendId == "ocaml-native") {
			final profile = OcamlProfile.fromDefineValue(definesMap.get("ocaml_profile"));
			definesMap.set("ocaml_profile", OcamlProfile.toDefineValue(profile));
		}
		return definesMap;
	}
}
