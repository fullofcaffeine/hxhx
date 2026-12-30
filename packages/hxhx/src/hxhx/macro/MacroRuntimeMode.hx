package hxhx.macro;

import hxhx.runtime.NullableRuntimeString;
import hxhx.CompilationRequestOutput;
// The standalone frontend bridge can be built without threads. Only the external RPC client requires them.
#if (!hxhx_stage0_no_external_macro_host && (!reflaxe_host || target.threaded))
import hxhx.macro.MacroHostClient;
#end

/**
	Macro runtime mode selector and factory.

	Supported modes:
	- `external-host`: existing out-of-process macro host RPC model.
	- `inproc`: in-process bring-up runtime (no spawned macro host process).
	- `interp`: request-local typed expression interpreter for project macros.
**/
class MacroRuntimeMode {
	public static inline var EXTERNAL_HOST:String = "external-host";
	public static inline var INPROC:String = "inproc";
	public static inline var INTERP:String = "interp";
	public static inline var DEFAULT:String = INPROC;

	public static function supportsProjectMacros(mode:String):Bool
		return mode == INPROC || mode == INTERP;

	public static function resolve(explicitMode:Null<String>):String {
		final fromFlag = normalize(explicitMode);
		if (fromFlag != null)
			return fromFlag;
		final fromEnv = normalize(Sys.getEnv("HXHX_MACRO_RUNTIME_MODE"));
		return fromEnv == null ? DEFAULT : fromEnv;
	}

	/** Resolve relative reads against the request without changing the process
		directory. Let the OS handle symlinks and parent components in order. */
	public static function fileReads(cwd:String):hxhxmacrointerp.MacroInterpFileReads {
		final base = haxe.io.Path.addTrailingSlash(cwd);
		function path(p:String):String
			return p == "" || haxe.io.Path.isAbsolute(p) ? p : base + p;
		return {
			exists: p -> sys.FileSystem.exists(path(p)),
			isDirectory: p -> sys.FileSystem.isDirectory(path(p)),
			fullPath: p -> {
				// Canonicalization alone can succeed when a permission-limited
				// host denies access. Check both names before exposing the result.
				final input = path(p);
				if (!sys.FileSystem.exists(input))
					throw "Path unavailable";
				final resolved = sys.FileSystem.fullPath(input);
				if (resolved == null || !sys.FileSystem.exists(resolved))
					throw "Path unavailable";
				return resolved;
			},
			readDirectory: p -> sys.FileSystem.readDirectory(path(p)),
			getContent: p -> sys.io.File.getContent(path(p)),
			getBytes: p -> sys.io.File.getBytes(path(p))
		};
	}

	public static function openSession(mode:String, ?baseClassPaths:Array<String>, ?cwd:String):MacroRuntimeSession {
		switch (mode) {
			case INPROC:
				return InProcMacroRuntime.openSession(baseClassPaths);
			case INTERP:
				return HxhxMacroInterpRuntime.openSession(baseClassPaths, () -> Sys.environment(), fileReads(cwd ?? Sys.getCwd()));
			case EXTERNAL_HOST:
				#if (hxhx_stage0_no_external_macro_host || (reflaxe_host && !target.threaded))
				throw "invalid macro runtime mode `" + mode + "` (external-host unavailable in this build; expected inproc|interp)";
				#else
				final impl = MacroHostClient.openSession();
				return {
					run: impl.run,
					runHook: impl.runHook,
					runTypeNotFoundHook: impl.runTypeNotFoundHook,
					expandExpr: impl.expandExpr,
					expandSelected: impl.expandSelected,
					loadProjectMacroPlugin: externalHostCannotLoadProjectMacroPlugin,
					loadAdditionalProjectMacroPlugin: externalHostCannotLoadProjectMacroPlugin,
					loadInitMacroPlugin: externalHostCannotLoadProjectMacroPlugin,
					runInitDeclaration: externalHostCannotRunInitDeclaration,
					loadBuildMacroPlugin: externalHostCannotLoadProjectMacroPlugin,
					runBuildDeclaration: externalHostCannotRunBuildDeclaration,
					close: impl.close
				};
				#end
			case _:
				throw "invalid macro runtime mode `" + mode + "` (expected inproc|interp|external-host)";
		}
	}

	/** The external host protocol has no structured dispatch method, so it never loads project plugins. */
	static function externalHostCannotLoadProjectMacroPlugin(artifactPath:String, pluginId:String):Array<String> {
		throw "the external macro host cannot run project macro declarations yet (it has no structured dispatch method); refusing to load `"
			+ artifactPath
			+ "` ("
			+ pluginId
			+ ")";
	}

	static function externalHostCannotRunInitDeclaration(declarationKey:String, arguments:Array<haxe.macro.Expr.ExprDef>):String {
		throw "the external macro host cannot run project init macro declaration `"
			+ declarationKey
			+ "` ("
			+ (arguments == null ? 0 : arguments.length)
			+ " args)";
	}

	static function externalHostCannotRunBuildDeclaration(declarationKey:String, arguments:Array<HxExpr>,
			callSiteContext:MacroRuntimeSession.BuildMacroCallContext):Null<Array<haxe.macro.Expr.Field>> {
		throw "the external macro host cannot run project build macro declaration `"
			+ declarationKey
			+ "` ("
			+ (arguments == null ? 0 : arguments.length)
			+ " args)";
	}

	public static function emitMarker(mode:String, ?output:CompilationRequestOutput):Void {
		CompilationRequestOutput.writeStdoutLine(output, "hxhx_macro_runtime_mode=" + mode);
	}

	static function normalize(raw:Null<String>):Null<String> {
		final normalized = NullableRuntimeString.normalize(raw);
		if (normalized == null)
			return null;
		final trimmed = StringTools.trim(normalized);
		if (trimmed.length == 0)
			return null;
		final lower = trimmed.toLowerCase();
		return switch (lower) {
			case INPROC:
				INPROC;
			case INTERP:
				INTERP;
			case EXTERNAL_HOST:
				#if (hxhx_stage0_no_external_macro_host || (reflaxe_host && !target.threaded))
				throw "invalid macro runtime mode `" + raw + "` (external-host unavailable in this build; expected inproc|interp)";
				#else
				EXTERNAL_HOST;
				#end
			case _:
				throw "invalid macro runtime mode `" + raw + "` (expected inproc|interp|external-host)";
		};
	}
}
