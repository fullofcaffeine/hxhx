import haxe.io.Path;

/**
	Stage 2 module resolver skeleton (classpath + transitive import closure).

	Why:
	- A real compiler never sees a single file: it sees a module graph rooted at `-main`.
	- For Haxe-in-Haxe bootstrapping, we need a deterministic, minimal resolver early so
	  typing work has a stable input boundary.
	- This mirrors the same “module closure” idea we validate in `packages/hxhx` Stage 1,
	  but lives *inside* the compiler pipeline we’re incrementally reimplementing in Haxe.

	What:
	- Resolves a `mainModule` (e.g. `demo.A`) to a `.hx` file by searching a list of
	  classpaths (`-cp` roots).
	- Parses the root module and recursively parses its reachable, explicit imports.
	- Ignores wildcard imports (`import a.b.*`) for now (they’re not resolvable without
	  a directory scan + symbol table).
	- Treats missing non-wildcard imports as a hard error (fails fast).

	How:
	- Resolution strategy:
	  1. Try `<cp>/<modulePathWithSlashes>.hx`
	  2. If the import looks like a “subtype in module” (`pack.Mod.SubType`), fall back
		 to `<cp>/pack/Mod.hx` when `<cp>/pack/Mod/SubType.hx` does not exist.
	- Parsing uses `ParserStage.parse`, the single Haxe-authored frontend entry point.
**/
class ResolverStage {
	/**
		Return classpaths with the compiler working directory available as the last lookup root.

		Why:
		- Upstream Haxe can still resolve root-level modules from the active working directory
		  even when a project passes explicit `-cp` entries.
		- Several upstream runci projects rely on that compatibility shape: helper sources sit
		  beside the hxml while the hxml also includes a narrower classpath.

		How:
		- Preserve caller order so explicit `-cp`, library, macro, generated, and std roots keep
		  priority.
		- Append `cwd` only when it is not already represented after path normalization.
	**/
	public static function withImplicitCwdClassPath(classPaths:Array<String>, cwd:String):Array<String> {
		final out = classPaths == null ? [] : classPaths.copy();
		if (cwd == null || cwd.length == 0)
			return out;
		final cwdNorm = Path.normalize(cwd);
		for (cp in out) {
			if (Path.normalize(cp) == cwdNorm)
				return out;
		}
		out.push(cwd);
		return out;
	}

	static function traceResolverDepsEnabled():Bool {
		final v = Sys.getEnv("HXHX_TRACE_RESOLVER_DEPS");
		if (v == null)
			return false;
		final s = StringTools.trim(v).toLowerCase();
		return s == "1" || s == "true" || s == "yes";
	}

	static function resolveImplicitSamePackageTypesEnabled():Bool {
		final v = Sys.getEnv("HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES");
		// Default-on during bootstrapping.
		//
		// Why
		// - Real Haxe resolves same-package types without explicit imports.
		// - Our resolver is currently syntax-driven (not type-driven), so without this heuristic
		//   we miss dependencies like `Linux.requireAptPackages(...)` in `package runci.targets;`
		//   when `Linux` is referenced without an `import`.
		//
		// Opt-out
		// - Set `HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES=0` (or "false"/"no") to disable if it causes
		//   unwanted graph widening.
		if (v == null || StringTools.trim(v).length == 0)
			return true;
		final s = StringTools.trim(v).toLowerCase();
		if (s == "0" || s == "false" || s == "no")
			return false;
		return s == "1" || s == "true" || s == "yes";
	}

	static function implicitSamePackageDeps(source:String, modulePath:String, decl:HxModuleDecl):Array<String> {
		source = HxImplicitDependencies.maskCommentsAndMetadata(source);
		final pkg = HxModuleDecl.getPackagePath(decl);
		final moduleName = modulePath == null ? "" : modulePath.split(".").pop();

		final candidates = new Map<String, Bool>();
		function addMatches(re:EReg):Void {
			// Let EReg advance its own cursor. Eval's substring offsets and
			// matchedPos coordinates disagree after multibyte source text.
			re.map(source, matched -> {
				final name = matched.matched(1);
				if (name != null && name.length > 0)
					candidates.set(name, true);
				return matched.matched(0);
			});
		}
		function addTypeListMatches(re:EReg):Void {
			re.map(source, matched -> {
				final list = matched.matched(1);
				if (list != null) {
					for (raw in list.split(",")) {
						final name = StringTools.trim(raw);
						if (~/^[A-Z][A-Za-z0-9_]*$/.match(name))
							candidates.set(name, true);
					}
				}
				return matched.matched(0);
			});
		}

		// Note: this is intentionally heuristic. It exists as a bootstrap bridge toward
		// "real typing drives module loading" semantics.
		addMatches(~/\bnew\s+([A-Z][A-Za-z0-9_]*)\b/g);
		addMatches(~/\b([A-Z][A-Za-z0-9_]*)\s*\./g);
		addMatches(~/\bextends\s+([A-Z][A-Za-z0-9_]*)\b/g);
		addTypeListMatches(~/\bimplements\s+([A-Z][A-Za-z0-9_]*(?:\s*,\s*[A-Z][A-Za-z0-9_]*)*)/g);

		final names = new Array<String>();
		for (name in candidates.keys())
			names.push(name);
		names.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));

		final outSet = new Map<String, Bool>();
		for (name in names) {
			if (name == moduleName)
				continue;
			// Real Haxe lookup for unqualified type names walks the current package and then
			// parent packages, then the root package (e.g. `package a.b; Util` can resolve to
			// `a.Util`, and compiler-owned package code can still reference root helpers).
			//
			// Emit every candidate path here; parseProjectRoots filters by actual file existence.
			var cur = pkg == null ? "" : pkg;
			while (cur.length > 0) {
				outSet.set(cur + "." + name, true);
				final lastDot = cur.lastIndexOf(".");
				cur = lastDot < 0 ? "" : cur.substr(0, lastDot);
			}
			outSet.set(name, true);
		}
		final out = new Array<String>();
		for (dep in outSet.keys())
			out.push(dep);
		out.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));
		return out;
	}

	/**
		Best-effort extractor for fully-qualified type paths referenced directly in expressions.

		Why
		- The bootstrap resolver is still mostly import-driven.
		- Real Haxe code frequently references types without an import, e.g.
		  `haxeserver.HaxeServerSync.launch(...)`.
		- During native compilation, those references must still pull in the target
		  module, otherwise OCaml link fails with `Unbound module ...`.

		What
		- Scans filtered source for dotted identifiers whose last segment looks like a type name
		  (uppercase-leading), then returns stable-sorted unique candidates.

		Gotchas
		- This is intentionally heuristic and may over-approximate.
		- We only enqueue dependencies that actually resolve on classpaths, which keeps false
		  positives low enough for bring-up.
	**/
	static function implicitQualifiedTypeDeps(source:String, ?defines:haxe.ds.StringMap<String>):Array<String> {
		return HxImplicitDependencies.qualifiedTypePaths(source, defines);
	}

	/**
		Discover modules selected by utest's `Runner.addCases("pack")` macro surface.

		Why:
		- Upstream utest discovers package test classes at macro time, so those classes can be
		  registered even when `Main` does not import them.
		- Stage3 does not yet run that macro generically, but Neko Full1 needs the same modules in
		  the typed/emitted graph before backend lowering can turn `addCases` into real `addCase`
		  registrations.

		What:
		- Handles only string-literal package names.
		- Includes existing `Test*.hx` modules directly under that package directory.
		- Does not act like a broad package wildcard import.
	**/
	static function implicitUtestAddCasesDeps(source:String, classPaths:Array<String>, sourceProvider:CompilerSourceProvider):Array<String> {
		final outSet = new Map<String, Bool>();
		if (source == null || source.length == 0 || classPaths == null || classPaths.length == 0)
			return [];

		final re = ~/\baddCases\s*\(\s*["']([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)["']/g;
		re.map(source, matched -> {
			final packageName = matched.matched(1);
			if (packageName != null && packageName.length > 0) {
				final relDir = packageName.split(".").join("/");
				for (cp in classPaths) {
					final dir = Path.join([cp, relDir]);
					for (name in sourceProvider.readDirectory(dir)) {
						if (!StringTools.startsWith(name, "Test") || !StringTools.endsWith(name, ".hx"))
							continue;
						final moduleName = name.substr(0, name.length - ".hx".length);
						if (moduleName.length > 0)
							outSet.set(packageName + "." + moduleName, true);
					}
				}
			}
			return matched.matched(0);
		});

		final out = new Array<String>();
		for (dep in outSet.keys())
			out.push(dep);
		out.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));
		return out;
	}

	public static function parseProject(classPaths:Array<String>, mainModule:String, ?sourceProvider:CompilerSourceProvider):Array<ResolvedModule> {
		return parseProjectRoots(classPaths, [mainModule], null, sourceProvider);
	}

	/**
		Return the resolved module for the first requested root.

		What: callers that need "the program's root module" (its typed summary, its
		entry point) must look it up by module path.

		Why: resolution also adds implicit standard declarations (`StdTypes`, `Class`)
		as roots, and the dependency walk does not keep requested roots first in its
		result. Taking `resolved[0]` then picks a standard module instead of the
		requested one.

		How: match the first non-empty requested root by module path. When no root was
		requested (for example display inference), the first resolved module is used.
		A requested root that resolution did not return is reported as an error.
	**/
	public static function requestedRoot(resolved:Array<ResolvedModule>, roots:Array<String>):ResolvedModule {
		var requested:Null<String> = null;
		if (roots != null)
			for (root in roots) {
				final modulePath = root == null ? "" : StringTools.trim(root);
				if (modulePath.length > 0) {
					requested = modulePath;
					break;
				}
			}
		if (requested == null) {
			if (resolved.length == 0)
				throw "resolution returned no modules";
			return resolved[0];
		}
		for (module in resolved)
			if (ResolvedModule.getModulePath(module) == requested)
				return module;
		throw "requested root module was not resolved: " + requested;
	}

	/**
		Include the installed standard declarations before callers build type signatures.

		Haxe implicitly exposes public types from `StdTypes`, such as `ArrayAccess`.
		The `Class` declaration gives class values their parameterized `Class<T>` type.
		Resolve that source through the request's normal provider so class-path selection
		and source observations apply equally to implicit and explicit modules. Small
		isolated projects with no standard-library path retain their supplied roots.
	**/
	static function withStandardTypesRoots(classPaths:Array<String>, roots:Array<String>, sources:CompilerSourceProvider):Array<String> {
		final selected = roots == null ? [] : roots.copy();
		if (selected.length == 0)
			return selected;
		for (modulePath in ["StdTypes", "Class"])
			if (selected.indexOf(modulePath) < 0 && sources.resolveModule(classPaths, modulePath).filePath != null)
				selected.push(modulePath);
		return selected;
	}

	static function isPredefinedModulePath(modulePath:String, predefinedPaths:Map<String, Bool>):Bool {
		if (modulePath == null || modulePath.length == 0)
			return false;
		if (predefinedPaths.exists(modulePath))
			return true;
		final dot = modulePath.lastIndexOf(".");
		return dot > 0 && predefinedPaths.exists(modulePath.substr(0, dot));
	}

	static function collectDirectiveDeps(decl:HxModuleDecl, modulePkg:Null<String>, classPaths:Array<String>, definesMap:haxe.ds.StringMap<String>,
			sources:CompilerSourceProvider, predefinedPaths:Map<String, Bool>, deps:Array<String>):Void {
		for (directive in HxModuleDecl.getDirectives(decl)) {
			final imp = HxModuleDirective.getPath(directive);
			if (imp.length == 0)
				continue;

			// Haxe import paths can be relative to the current package. In upstream code it's common
			// to write `import MyType` (or `import MyMod.SubType`) inside `package unit;`, which
			// resolves to `unit.MyType` / `unit.MyMod.SubType` if present.
			//
			// Bootstrap rule: try the raw import first, then fall back to a same-package prefix.
			final existsDirect = isPredefinedModulePath(imp, predefinedPaths) || sources.resolveModuleFile(classPaths, imp) != null;
			if (!existsDirect
				&& (HxConditionalCompilation.isActiveTargetNativeExternPath(imp, definesMap)
					|| HxConditionalCompilation.isActiveNativeLibraryExternPath(imp, definesMap)))
				continue;

			final resolvedImp = {
				if (existsDirect)
					imp
				else {
					// Only consider a same-package prefix when the import path begins with an uppercase
					// identifier (module/type). Lowercase-leading paths are typically absolute packages
					// (e.g. `haxe.ds.List`) and should not be rewritten.
					final dot = imp.indexOf(".");
					final head = dot == -1 ? imp : imp.substr(0, dot);
					final head0 = head.length == 0 ? 0 : head.charCodeAt(0);
					final headIsUpper = head0 >= "A".code && head0 <= "Z".code;
					if (headIsUpper && modulePkg != null && modulePkg.length > 0 && !StringTools.startsWith(imp, modulePkg + "."))
						modulePkg + "." + imp
					else
						imp;
				}
			}

			if (HxModuleDirective.getKind(directive).match(ImportAll)) {
				// If the base module doesn't exist as a file, treat this as a package-wildcard import
				// (`import pack.*`) and ignore it for graph traversal.
				if (isPredefinedModulePath(resolvedImp, predefinedPaths) || sources.resolveModuleFile(classPaths, resolvedImp) != null)
					deps.push(resolvedImp);
				continue;
			}

			deps.push(resolvedImp);
		}
	}

	/**
		Resolve the explicit roots and standard declarations, without walking their dependencies.

		Why
		- Stage3 `--hxhx-no-emit` is a no-output compiler-latency lane. It should behave closer to
		  upstream `--no-output`, where dependency loading is driven by typing and macro needs rather
		  than by preparing an emission-safe whole-program module set.
		- The exhaustive import-closure path remains the default for emit and `--hxhx-type-only`.

		How
		- Parse/filter each root exactly as `parseProjectRoots` does.
		- Do not enqueue imports, same-package heuristics, or qualified type-path heuristics.
		- `ModuleLoader` can still load dependencies on demand while typing the root surface.
		- Modules already defined by CLI `--macro` initializers (`predefinedModules`) satisfy matching
		  roots/imports before disk lookup and are included in the returned resolved module list.
	**/
	public static function parseProjectRootsShallow(classPaths:Array<String>, roots:Array<String>, ?defines:haxe.ds.StringMap<String>,
			?sourceProvider:CompilerSourceProvider, ?macroContext:MacroCompilationContext, ?predefinedModules:Array<ResolvedModule>):Array<ResolvedModule> {
		final out = new Array<ResolvedModule>();
		final visited = new Map<String, Bool>();
		final visitedSourceFiles = new Map<String, Bool>();
		final predefinedPaths = new Map<String, Bool>();
		final definesMap = defines == null ? new haxe.ds.StringMap<String>() : defines;
		final sources = sourceProvider == null ? new CompilerSourceProvider() : sourceProvider;

		final macroDefines = macroContext == null ? MacroCompilationContext.standardMacroModulesOnly() : macroContext;

		if (predefinedModules != null) {
			for (predef in predefinedModules) {
				final canonical = ResolvedModule.getModulePath(predef);
				if (canonical == null || canonical.length == 0)
					continue;
				if (sources.resolveModuleFile(classPaths, canonical) != null)
					throw "init macro defined module `" + canonical + "`, which already exists; adding types to an existing module is not supported yet";
				predefinedPaths.set(canonical, true);
				visited.set(canonical, true);
			}
		}

		for (root in withStandardTypesRoots(classPaths, roots, sources)) {
			if (root == null)
				continue;
			final modulePath = StringTools.trim(root);
			if (modulePath.length == 0 || visited.exists(modulePath) || isPredefinedModulePath(modulePath, predefinedPaths))
				continue;
			visited.set(modulePath, true);

			final resolution = sources.resolveModule(classPaths, modulePath);
			final filePath = resolution.filePath;
			if (filePath == null)
				throw "import_missing " + modulePath;
			final selectedFileKey = Path.normalize(filePath);
			if (visitedSourceFiles.exists(selectedFileKey))
				continue;
			visitedSourceFiles.set(selectedFileKey, true);

			final source = sources.readSource(filePath);
			if (source == null)
				throw "import_unreadable " + filePath;

			final effectiveDefines = macroDefines.definesFor(modulePath, filePath, definesMap);
			final conditional = HxConditionalCompilation.filterSourceObserved(source, effectiveDefines);
			final filteredSource = conditional.getFilteredSource();
			final parsed = try {
				sources.parseFilteredSource({originalSource: source, filteredSource: filteredSource, filePath: filePath});
			} catch (e:HxParseError) {
				throw "parse_failed " + filePath + ": " + e.message;
			} catch (e:String) {
				throw "parse_failed " + filePath + ": " + e;
			}
			final decl = parsed.getDecl();
			final modulePkg = HxModuleDecl.getPackagePath(decl);
			final moduleName = Path.withoutExtension(Path.withoutDirectory(filePath));
			final canonicalModulePath = modulePkg == null || modulePkg.length == 0 ? moduleName : modulePkg + "." + moduleName;
			visited.set(canonicalModulePath, true);
			out.push(new ResolvedModule(canonicalModulePath, filePath, parsed, resolution.toOrigin(modulePath), conditional.getObservation()));
		}
		if (predefinedModules != null) {
			for (predef in predefinedModules)
				out.push(predef);
		}
		return out;
	}

	/**
		Resolve a project from multiple root modules.

		Why
		- Some macro-time directives (e.g. `--macro include("pack.Mod")`) force additional modules
		  into the compilation universe even when nothing imports them directly.
		- Stage3 bring-up models this as "additional resolver roots" so we can validate that
		  macros can affect the module graph without implementing full DCE/analyzer semantics yet.
		- Modules defined during CLI `--macro` initialization (`Context.defineModule` /
		  `Context.defineType`) are registered in `predefinedModules` before disk lookup so explicit
		  `import pack.Generated;` statements in project sources resolve cleanly instead of failing
		  with `import_missing`, and imports declared by those generated modules are walked too.
	**/
	public static function parseProjectRoots(classPaths:Array<String>, roots:Array<String>, ?defines:haxe.ds.StringMap<String>,
			?sourceProvider:CompilerSourceProvider, ?macroContext:MacroCompilationContext, ?predefinedModules:Array<ResolvedModule>):Array<ResolvedModule> {
		final out = new Array<ResolvedModule>();
		final visited = new Map<String, Bool>();
		final visitedSourceFiles = new Map<String, Bool>();
		final predefinedPaths = new Map<String, Bool>();
		final definesMap = defines == null ? new haxe.ds.StringMap<String>() : defines;
		final sources = sourceProvider == null ? new CompilerSourceProvider() : sourceProvider;

		final macroDefines = macroContext == null ? MacroCompilationContext.standardMacroModulesOnly() : macroContext;

		final stack = new Array<String>();
		if (predefinedModules != null) {
			for (predef in predefinedModules) {
				final canonical = ResolvedModule.getModulePath(predef);
				if (canonical == null || canonical.length == 0)
					continue;
				if (sources.resolveModuleFile(classPaths, canonical) != null)
					throw "init macro defined module `" + canonical + "`, which already exists; adding types to an existing module is not supported yet";
				predefinedPaths.set(canonical, true);
				visited.set(canonical, true);
			}
			for (predef in predefinedModules) {
				final decl = ResolvedModule.getParsed(predef).getDecl();
				final predefDeps = new Array<String>();
				collectDirectiveDeps(decl, HxModuleDecl.getPackagePath(decl), classPaths, definesMap, sources, predefinedPaths, predefDeps);
				var j = predefDeps.length - 1;
				while (j >= 0) {
					final dep = predefDeps[j];
					if (dep != null && dep.length > 0 && !visited.exists(dep) && !isPredefinedModulePath(dep, predefinedPaths))
						stack.push(dep);
					j -= 1;
				}
			}
		}
		for (r in withStandardTypesRoots(classPaths, roots, sources)) {
			if (r == null)
				continue;
			final m = StringTools.trim(r);
			if (m.length == 0)
				continue;
			stack.push(m);
		}

		// Use an explicit worklist instead of recursion so widening the module graph (e.g. upstream suites)
		// doesn't risk blowing the OCaml stack during bring-up.
		while (stack.length > 0) {
			final modulePath = stack.pop();
			if (modulePath == null || modulePath.length == 0)
				continue;
			if (visited.exists(modulePath))
				continue;
			if (isPredefinedModulePath(modulePath, predefinedPaths)) {
				visited.set(modulePath, true);
				continue;
			}
			visited.set(modulePath, true);

			final resolution = sources.resolveModule(classPaths, modulePath);
			final filePath = resolution.filePath;
			if (filePath == null)
				throw "import_missing " + modulePath;
			final selectedFileKey = Path.normalize(filePath);
			if (visitedSourceFiles.exists(selectedFileKey))
				continue;
			visitedSourceFiles.set(selectedFileKey, true);

			final source = sources.readSource(filePath);
			if (source == null)
				throw "import_unreadable " + filePath;

			// Apply conditional compilation filtering so inactive `#if` branches don't affect
			// the resolver's module graph during bootstrapping.
			//
			// Macro context note
			// - Haxe's `haxe.macro.*` APIs are only available when compiling the macro context, where
			//   the compiler defines `macro` and `eval`. The main compilation does not.
			// - `MacroCompilationContext` owns which modules see those defines: `haxe.macro.*` in every
			//   request, plus the request's macro classpaths in a macro compilation (plugin builds).
			final effectiveDefines = macroDefines.definesFor(modulePath, filePath, definesMap);
			final conditional = HxConditionalCompilation.filterSourceObserved(source, effectiveDefines);
			final filteredSource = conditional.getFilteredSource();

			final parsed = try {
				sources.parseFilteredSource({originalSource: source, filteredSource: filteredSource, filePath: filePath});
			} catch (e:HxParseError) {
				throw "parse_failed " + filePath + ": " + e.message;
			} catch (e:String) {
				throw "parse_failed " + filePath + ": " + e;
			}
			final decl = parsed.getDecl();
			final modulePkg = HxModuleDecl.getPackagePath(decl);
			final moduleName = Path.withoutExtension(Path.withoutDirectory(filePath));
			final canonicalModulePath = modulePkg == null || modulePkg.length == 0 ? moduleName : modulePkg + "." + moduleName;
			visited.set(canonicalModulePath, true);
			out.push(new ResolvedModule(canonicalModulePath, filePath, parsed, resolution.toOrigin(modulePath), conditional.getObservation()));

			final deps = new Array<String>();
			collectDirectiveDeps(decl, modulePkg, classPaths, definesMap, sources, predefinedPaths, deps);

			// Bootstrap extension: approximate "same-package type resolution" used by the real compiler.
			//
			// IMPORTANT: run the heuristic on the *filtered* source so inactive `#if` branches
			// do not widen the module graph (and accidentally pull in platform-only modules
			// like `unit.TestJava` during `--interp` bring-up).
			final traceDeps = traceResolverDepsEnabled();
			final depSource = TyMacroTargetView.sourceForImplicitDependencies(parsed, macroDefines, canonicalModulePath);
			if (resolveImplicitSamePackageTypesEnabled()) {
				for (dep in implicitSamePackageDeps(depSource, canonicalModulePath, decl)) {
					final exists = sources.resolveModuleFile(classPaths, dep) != null;
					if (traceDeps)
						Sys.println("resolver_samepkg_dep module=" + canonicalModulePath + " dep=" + dep + " exists=" + (exists ? "1" : "0"));
					if (exists)
						deps.push(dep);
				}
			}

			for (dep in implicitQualifiedTypeDeps(depSource, effectiveDefines)) {
				final exists = sources.resolveModuleFile(classPaths, dep) != null;
				if (traceDeps)
					Sys.println("resolver_qualified_dep module=" + canonicalModulePath + " dep=" + dep + " exists=" + (exists ? "1" : "0"));
				if (exists)
					deps.push(dep);
			}

			for (dep in implicitUtestAddCasesDeps(depSource, classPaths, sources)) {
				final exists = sources.resolveModuleFile(classPaths, dep) != null;
				if (traceDeps)
					Sys.println("resolver_utest_addcases_dep module=" + canonicalModulePath + " dep=" + dep + " exists=" + (exists ? "1" : "0"));
				if (exists)
					deps.push(dep);
			}

			// Preserve the old DFS-ish order by pushing dependencies in reverse.
			var i = deps.length - 1;
			while (i >= 0) {
				final dep = deps[i];
				if (dep != null && dep.length > 0 && !visited.exists(dep))
					stack.push(dep);
				i -= 1;
			}
		}
		if (predefinedModules != null) {
			for (predef in predefinedModules)
				out.push(predef);
		}
		return out;
	}
}
