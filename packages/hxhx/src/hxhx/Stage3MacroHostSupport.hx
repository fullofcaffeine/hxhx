package hxhx;

import haxe.io.Eof;
import haxe.io.Path;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.runtime.NullableRuntimeString;

typedef Stage3CliMacroRunResult = {
	final session:Null<MacroRuntimeSession>;
	final error:Null<String>;
}

/**
	Stage3 macro expression allowlist and macro-host auto-build helpers.

	Why
	- `Stage3Compiler` still owned parsing of `HXHX_EXPR_MACROS`, builtin macro
	  filtering, and the stage0-backed macro-host auto-build wrapper.
	- Those pieces are macro-host support glue, not core driver orchestration.

	What
	- Parses delimited macro expression lists from env-style strings.
	- Merges builtin expression macro allowlists.
	- Detects builtin macro expressions and whether auto-build is enabled.
	- Builds the external macro host via the repo script and returns the exe path.
	- Runs requested CLI/library macros through the selected macro runtime.

	How
	- Preserve the current env var names, script contract, and filtering rules.
	- Keep the helper surface intentionally narrow and Stage3-specific.
**/
class Stage3MacroHostSupport {
	static inline function trim(value:String):String {
		return NullableRuntimeString.trimToEmpty(value);
	}

	public static function parseDelimitedList(raw:String):Array<String> {
		final out = new Array<String>();
		final normalized = NullableRuntimeString.normalize(raw);
		if (normalized == null)
			return out;
		final value = StringTools.trim(normalized);
		if (value.length == 0)
			return out;

		final parts = value.indexOf(";") != -1 ? value.split(";") : value.split(",");
		for (part in parts) {
			if (part == null)
				continue;
			final trimmed = StringTools.trim(part);
			if (trimmed.length == 0)
				continue;
			if (out.indexOf(trimmed) == -1)
				out.push(trimmed);
		}
		return out;
	}

	static function builtinExprMacros():Array<String> {
		return ["unit.HelperMacros.getCompilationDate()", "HelperMacros.getCompilationDate()"];
	}

	static function isBuiltinExprMacro(expr:String):Bool {
		return builtinExprMacros().indexOf(trim(expr)) != -1;
	}

	public static function exprMacroAllowlistFromEnv():Array<String> {
		final out = new Array<String>();
		for (expr in builtinExprMacros())
			if (out.indexOf(expr) == -1)
				out.push(expr);
		for (expr in parseDelimitedList(Sys.getEnv("HXHX_EXPR_MACROS")))
			if (expr != null && expr.length > 0 && out.indexOf(expr) == -1)
				out.push(expr);
		return out;
	}

	public static function isBuiltinMacroExpr(expr:String):Bool {
		final value = trim(expr);
		return StringTools.startsWith(value, "BuiltinMacros.")
			|| StringTools.startsWith(value, "hxhxmacrohost.BuiltinMacros.")
			|| StringTools.startsWith(value, "hxhxmacrohost.BuiltinMacros")
			|| StringTools.startsWith(value, "nullSafety(")
			|| StringTools.startsWith(value, "Validator.register(");
	}

	public static function anyNonBuiltinMacro(exprs:Array<String>):Bool {
		for (expr in exprs)
			if (!isBuiltinMacroExpr(expr))
				return true;
		return false;
	}

	public static function shouldAutoBuildMacroHost():Bool {
		final value = trim(Sys.getEnv("HXHX_MACRO_HOST_AUTO_BUILD"));
		return value == "1" || value == "true" || value == "yes";
	}

	/**
		Select the project-owned expressions that must be compiled into an external macro host.

		Built-in CLI macros and expression macros already live in the macro runtime itself. Keeping
		them out of the generated entrypoint registry prevents an optional spelling alias from being
		compiled as a project type that may not exist. Explicit project and library macros remain in
		stable first-seen order.
	**/
	public static function macroHostEntrypoints(parsedMacros:Array<String>, exprMacros:Array<String>, runHaxelibMacros:Bool,
			libMacros:Array<String>):Array<String> {
		final entrypoints = new Array<String>();
		if (runHaxelibMacros) {
			for (expr in libMacros)
				if (!isBuiltinMacroExpr(expr) && entrypoints.indexOf(expr) == -1)
					entrypoints.push(expr);
		}
		for (expr in parsedMacros)
			if (!isBuiltinMacroExpr(expr) && entrypoints.indexOf(expr) == -1)
				entrypoints.push(expr);
		for (expr in exprMacros)
			if (!isBuiltinExprMacro(expr) && entrypoints.indexOf(expr) == -1)
				entrypoints.push(expr);
		return entrypoints;
	}

	public static function buildMacroHostExe(repoRoot:String, extraCp:Array<String>, entrypoints:Array<String>):String {
		final script = Path.join([repoRoot, "scripts", "hxhx", "build-hxhx-macro-host.sh"]);
		if (!sys.FileSystem.exists(script))
			throw "missing macro host build script: " + script;

		Sys.putEnv("HXHX_MACRO_HOST_EXTRA_CP", (extraCp != null && extraCp.length > 0) ? extraCp.join(":") : "");
		Sys.putEnv("HXHX_MACRO_HOST_ENTRYPOINTS", (entrypoints != null && entrypoints.length > 0) ? entrypoints.join(";") : "");

		// Merge stderr into stdout before creating the process. The build script deliberately writes
		// diagnostics to stderr and only prints the executable path to stdout. Reading just stdout used
		// to discard the useful compiler error and could block if the unread stderr pipe filled.
		final process = new sys.io.Process("bash", ["-c", 'exec bash "$1" 2>&1', "hxhx-macro-host-build", script]);
		final lines = new Array<String>();
		try {
			while (true) {
				lines.push(process.stdout.readLine());
				if (lines.length > 80)
					lines.shift();
			}
		} catch (_:Eof) {}

		final code = process.exitCode();
		process.close();
		if (code != 0) {
			final detail = lines.join("\n");
			throw "macro host build failed with exit code " + code + (detail.length > 0 ? ":\n" + detail : "");
		}

		var exe = "";
		for (line in lines) {
			final trimmed = trim(line);
			if (trimmed.length > 0)
				exe = trimmed;
		}
		if (exe.length == 0)
			throw "macro host build produced no executable path";
		return exe;
	}

	public static function runCliMacrosIfNeeded(macroRuntimeMode:String, typeOnly:Bool, hasConfiguredExternalMacroHostExe:Bool, parsedMacros:Array<String>,
			exprMacros:Array<String>, runHaxelibMacros:Bool, libMacros:Array<String>, macroHostClassPaths:Array<String>, ?output:CompilationRequestOutput,
			?cwd:String):Stage3CliMacroRunResult {
		if (typeOnly || !(parsedMacros.length > 0 || exprMacros.length > 0 || (runHaxelibMacros && libMacros.length > 0)))
			return {session: null, error: null};

		if (macroRuntimeMode == MacroRuntimeMode.EXTERNAL_HOST && !hasConfiguredExternalMacroHostExe && shouldAutoBuildMacroHost()) {
			final repoRoot = Stage3PathSupport.inferRepoRootForScripts();
			if (repoRoot.length == 0)
				return {session: null, error: "macro host auto-build enabled, but repo root could not be inferred (set HXHX_REPO_ROOT)"};

			try {
				final entrypoints = macroHostEntrypoints(parsedMacros, exprMacros, runHaxelibMacros, libMacros);
				final exe = buildMacroHostExe(repoRoot, macroHostClassPaths, entrypoints);
				Sys.putEnv("HXHX_MACRO_HOST_EXE", exe);
			} catch (e:String) {
				return {session: null, error: "macro host auto-build failed: " + e};
			}
		}

		final session = try {
			final macroSession = MacroRuntimeMode.openSession(macroRuntimeMode, macroHostClassPaths, cwd);
			if (runHaxelibMacros) {
				for (i in 0...libMacros.length)
					CompilationRequestOutput.writeStdoutLine(output, "lib_macro_run[" + i + "]=" + macroSession.run(libMacros[i]));
			}
			for (i in 0...parsedMacros.length)
				CompilationRequestOutput.writeStdoutLine(output, "macro_run[" + i + "]=" + macroSession.run(parsedMacros[i]));
			macroSession;
		} catch (e:String) {
			return {session: null, error: "macro failed: " + e};
		}

		Stage3DiagnosticsSupport.printHxMacroDefines("macro_define", output);
		return {session: session, error: null};
	}
}
