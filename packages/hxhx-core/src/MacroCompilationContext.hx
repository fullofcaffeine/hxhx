import haxe.io.Path;

/**
	Decides which modules of one compilation request are compiled as macro code.

	Why
	- Upstream Haxe types macro code in a separate *macro context*: a compilation in which `macro`
	  and `eval` are defined, so `#if macro` and `#if eval` branches are active. Code typed for the
	  program being compiled (the *target context*) does not see those defines.
	- hxhx runs a project's expression macros from a native plugin that its own OCaml emitter
	  builds. That plugin compilation must see the macro classes the way upstream's macro context
	  sees them, while the standard library it links against keeps its ordinary OCaml-target
	  branches (the eval-only branches of the standard library have no OCaml implementation).
	- Before this owner existed, the resolver and the lazy loader each carried a copy of one fixed
	  rule (`haxe.macro.*` modules get `macro` and `eval`). The rule now lives here, and a request
	  can widen it to its own macro classpaths.

	What
	- The standard-library rule uses the `haxe.macro.` module prefix. Only callers without
	  a module name fall back to the source path. An ordinary package can itself contain
	  `haxe/macro/`, including in a generated file. Explicit macro classpaths also apply.
	- When classpaths are nested, the longest containing classpath decides. For example, with the
	  macro classpath `/work` and the ordinary classpath `/work/std`, `/work/std/Map.hx` stays in the
	  target context.
	- `definesFor` adds `macro=1` and `eval=1` to a copy for macro modules. The target
	  view of `haxe.macro.Expr` keeps the request defines so Position stays a record.

	How
	- `standardMacroModulesOnly()` is the context of every ordinary compile.
	- `forMacroClassPaths(macroRoots, allClassPaths)` is the context of a macro compilation, such as
	  a project-macro plugin build (`--hxhx-macro-classpath <dir>`). Both lists hold the absolute
	  classpaths the request resolves modules through.
	- Paths are compared after `Path.normalize`, with `/` and `\` treated alike.

	Gotchas
	- The `ocaml` target define stays defined for macro modules, because the plugin is compiled to
	  OCaml. Upstream's eval macro context does not define the program's target, so `#if ocaml`
	  inside a macro class can differ from upstream (recorded in
	  `docs/00-project/EXPRESSION_MACRO_ARGUMENT_PLAN.md`).
**/
class MacroCompilationContext {
	final roots:Array<MacroClassPathRoot>;

	/** An interpreter expands project macros separately, including the bootstrap source bundle. */
	public final interpretsMacros:Bool;

	function new(roots:Array<MacroClassPathRoot>, interpretsMacros:Bool = false) {
		this.interpretsMacros = interpretsMacros;
		this.roots = roots;
	}

	/** The context of an ordinary compile: only `haxe.macro.*` modules are macro modules. */
	public static function standardMacroModulesOnly(interpretsMacros:Bool = false):MacroCompilationContext {
		return new MacroCompilationContext([], interpretsMacros);
	}

	/**
		The context of a macro compilation.

		`macroRoots` are the classpaths whose modules are macro code. `allClassPaths` are every
		classpath the request resolves through; listing them lets a nested ordinary classpath keep
		its own modules out of the macro context. A macro root that is missing from `allClassPaths`
		still counts.
	**/
	public static function forMacroClassPaths(macroRoots:Array<String>, allClassPaths:Array<String>):MacroCompilationContext {
		final macroKeys = [for (root in macroRoots) directoryKey(root)];
		final roots = new Array<MacroClassPathRoot>();
		function add(path:String):Void {
			final key = directoryKey(path);
			for (existing in roots)
				if (existing.key == key)
					return;
			roots.push({key: key, isMacro: macroKeys.indexOf(key) >= 0});
		}
		for (path in macroRoots)
			add(path);
		for (path in allClassPaths)
			add(path);
		return new MacroCompilationContext(roots);
	}

	/** Whether any configured classpath compiles macro code (`forMacroClassPaths`). */
	public function hasMacroRoots():Bool {
		for (root in roots)
			if (root.isMacro)
				return true;
		return false;
	}

	/**
		Whether `modulePath` / `filePath` must stay out of macro defines (`macro`/`eval`) during
		an ordinary target compile (`!hasMacroRoots()`). `haxe.macro.Compiler` selects target-facing
		`macro` functions like `getDefine` and `includeFile` under `#if !macro` and guards internal
		eval/neko bindings under `#if (neko || (macro && hl) || (macro && eval))`.
	**/
	static function isTargetCompileExcludedMacroModule(modulePath:Null<String>, filePath:Null<String>):Bool {
		if (modulePath != null && modulePath.length > 0)
			return modulePath == "haxe.macro.Compiler" || StringTools.startsWith(modulePath, "haxe.macro.Compiler.");
		if (filePath != null && filePath.length > 0) {
			final file = slashes(Path.normalize(filePath));
			if (file == "haxe/macro/Compiler.hx" || StringTools.endsWith(file, "/haxe/macro/Compiler.hx"))
				return true;
		}
		return false;
	}

	/** Whether the module in `filePath` (`modulePath` may be empty) is compiled as macro code. */
	public function isMacroModule(modulePath:Null<String>, filePath:Null<String>):Bool {
		if (!hasMacroRoots() && isTargetCompileExcludedMacroModule(modulePath, filePath))
			return false;
		if (modulePath != null && StringTools.startsWith(modulePath, "haxe.macro."))
			return true;
		if (filePath == null || filePath.length == 0)
			return false;
		final file = slashes(Path.normalize(filePath));
		if ((modulePath == null || modulePath.length == 0)
			&& (StringTools.startsWith(file, "haxe/macro/") || file.indexOf("/haxe/macro/") != -1))
			return true;
		var best:Null<MacroClassPathRoot> = null;
		for (root in roots)
			if (StringTools.startsWith(file, root.key) && (best == null || root.key.length > best.key.length))
				best = root;
		return best != null && best.isMacro;
	}

	/**
		Whether macro functions in this module have their bodies typed and emitted.

		Upstream types a macro function's body only in its macro context; the program's (target)
		context sees the function without a body (`typeloadFields.ml`, lines 1298-1345 in Haxe 4.3.7).
		hxhx's macro context is the project-macro plugin build, a compilation with a macro classpath
		(`forMacroClassPaths`). So this is true only there, and only for a macro module. In every other
		compile, `TyperStage` types a macro function as its declaration only
		(`TypedFunction.isBodyOmitted`), except hxhx's own `isBundledSourcesMacro`.
	**/
	public function typesMacroBodies(modulePath:Null<String>, filePath:Null<String>):Bool
		return hasMacroRoots() && isMacroModule(modulePath, filePath);

	/**
		hxhx's own `CompilerBundledSourcesMacro.files()`, which embeds standard-library sources when
		hxhx compiles itself. It cannot run through a plugin yet, so it stays typed and emitted as an
		ordinary function (`hxhx.Stage3ProjectMacroPlugins.UNEXECUTED_OPT_OUT`).
	**/
	public static inline final BUNDLED_SOURCES_MACRO:String = "CompilerBundledSourcesMacro.files";

	/** Whether `declaration` (`Owner.method`) in `filePath` is `BUNDLED_SOURCES_MACRO` in hxhx's own sources. */
	public static function isBundledSourcesMacro(declaration:String, filePath:Null<String>):Bool {
		return declaration == BUNDLED_SOURCES_MACRO
			&& filePath != null
			&& StringTools.endsWith(slashes(Path.normalize(filePath)), "/packages/hxhx-core/src/CompilerBundledSourcesMacro.hx");
	}

	/**
		Expr belongs to the macro API in both contexts. Only the interpreter and
		plugin compilations need its opaque Position. Target code reads the SDK
		record, including when the lazy loader resolves a nested type import.
	**/
	static function isExpressionModule(modulePath:Null<String>, filePath:Null<String>):Bool {
		if (modulePath != null && modulePath.length > 0)
			return modulePath == "haxe.macro.Expr" || StringTools.startsWith(modulePath, "haxe.macro.Expr.");
		return filePath != null && StringTools.endsWith("/" + slashes(Path.normalize(filePath)), "/haxe/macro/Expr.hx");
	}

	/** The defines the module's source is filtered with before parsing. */
	public function definesFor(modulePath:Null<String>, filePath:Null<String>, base:haxe.ds.StringMap<String>):haxe.ds.StringMap<String> {
		if (!isMacroModule(modulePath, filePath) || (!hasMacroRoots() && isExpressionModule(modulePath, filePath)))
			return base;
		final out = new haxe.ds.StringMap<String>();
		if (base != null)
			for (name in base.keys())
				out.set(name, base.get(name));
		if (!out.exists("macro"))
			out.set("macro", "1");
		if (!out.exists("eval"))
			out.set("eval", "1");
		return out;
	}

	static function slashes(path:String):String
		return StringTools.replace(path, "\\", "/");

	/** A normalized directory path with one trailing `/`, so prefix tests match whole segments. */
	static function directoryKey(path:String):String {
		final normalized = slashes(Path.normalize(path == null ? "" : path));
		return StringTools.endsWith(normalized, "/") ? normalized : normalized + "/";
	}
}

private typedef MacroClassPathRoot = {
	final key:String;
	final isMacro:Bool;
}
