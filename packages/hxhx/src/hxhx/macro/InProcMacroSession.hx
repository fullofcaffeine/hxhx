package hxhx.macro;

import hxhx.macro.ExprMacroDispatch;
import hxhx.macro.ProjectMacroPluginWorkerClient;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginClientStarter;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginSessionClient;
import hxhxmacrohost.MacroSyntaxWire;

/**
	In-process macro runtime session implementation.

	Why
	- `InProcMacroRuntime.openSession` needs a concrete object whose bound
	  methods back the structural `MacroRuntimeSession` callbacks.
	- Keeping this as a module-local private class forced Stage3 full-emit to
	  route it through the lightweight helper-stub path, which is meant for
	  simple module-local providers and not for a stateful macro-session class
	  with callback arrays and side-effect methods.

	What
	- Stores the callback hooks registered during one in-process macro session.
	- Implements the current bring-up macro effect surface by forwarding effects
	  into `MacroState`.
	- Provides exact-string builtin macro behavior used by Stage4 fixtures.
	- Runs declaration-selected project macros through a loaded project-macro plugin
	  (`expandSelected`).

	How
	- The class remains in the same package as `InProcMacroRuntime`, so existing
	  call sites still use `new InProcMacroSession()` without imports.
	- Moving it into its own module lets Stage3 emit it as a normal typed module
	  instead of synthesizing a placeholder module-local stub.
**/
class InProcMacroSession {
	final afterTypingHooks:Array<Void->Void>;
	final onGenerateHooks:Array<Void->Void>;
	final afterGenerateHooks:Array<Void->Void>;
	final effectSink:InProcMacroEffectSink;
	final nativeDeclarations:haxe.ds.StringMap<Bool>;
	final pluginStarter:ProjectMacroPluginClientStarter;
	var pluginClient:Null<ProjectMacroPluginSessionClient>;

	public function new(?pluginStarter:ProjectMacroPluginClientStarter) {
		afterTypingHooks = [];
		onGenerateHooks = [];
		afterGenerateHooks = [];
		nativeDeclarations = new haxe.ds.StringMap();
		this.pluginStarter = pluginStarter != null ? pluginStarter : ProjectMacroPluginWorkerClient.start;
		pluginClient = null;
		effectSink = {
			setDefine: setDefine,
			definedValue: definedValue,
			addClassPath: addClassPath,
			emitOcamlModule: emitOcamlModule,
			emitBuildFields: emitBuildFields,
			registerAfterTypingHook: registerAfterTypingHook,
			registerOnGenerateHook: registerOnGenerateHook,
			registerAfterGenerateHook: registerAfterGenerateHook
		};
	}

	public function run(expr:String):String {
		final e = StringTools.trim(expr == null ? "" : expr);
		if (e.length == 0)
			throw "macro.run: missing expr";

		if (StringTools.startsWith(e, "include(") && StringTools.endsWith(e, ")")) {
			final inside = StringTools.trim(e.substr("include(".length, e.length - "include(".length - 1));
			final moduleName = parseIncludeStringLiteralArg(inside);
			if (moduleName != null && moduleName.length > 0) {
				MacroState.includeModule(moduleName);
				return "include=ok";
			}
		}

		final generated = InProcGeneratedEntrypoints.run(e, effectSink);
		if (generated != null)
			return generated;

		if (!isBuiltinExpr(e))
			return "ran:" + e;

		final builtin = withoutBuiltinPrefixExpr(e);
		return switch (builtin) {
			case "smoke()":
				MacroState.setDefine("HXHX_SMOKE", "1");
				"smoke:type=" + builtinTypeDescExpr("String") + ";define=" + (MacroState.defined("HXHX_SMOKE") ? "yes" : "no");
			case "genModule()":
				MacroState.emitOcamlModule("HxHxGen", "let generated : string = \"" + builtinTypeDescExpr("String") + "\"");
				MacroState.setDefine("HXHX_GEN", "1");
				"genModule=ok";
			case "addCpFromEnv()":
				final cp = Sys.getEnv("HXHX_ADD_CP");
				if (cp != null && StringTools.trim(cp).length > 0) {
					MacroState.addClassPath(cp);
					"addCp=ok";
				} else {
					"addCp=skip";
				}
			case "genHxModule()":
				MacroState.emitHxModule("Gen", "class Gen {}");
				MacroState.setDefine("HXHX_HXGEN", "1");
				"genHx=ok";
			case "readFlag()":
				"flag=" + MacroState.definedValue("HXHX_FLAG");
			case "dumpDefines()":
				MacroState.setDefine("HXHX_ENUM", "1");
				final defs = MacroState.listDefinesPairsSorted();
				final map:Map<String, String> = [];
				for (kv in defs)
					map.set(kv[0], kv[1]);
				final flagMap = map.exists("HXHX_FLAG") ? map.get("HXHX_FLAG") : null;
				final enumMap = map.exists("HXHX_ENUM") ? map.get("HXHX_ENUM") : null;
				final flagGet = map.exists("HXHX_FLAG") ? map.get("HXHX_FLAG") : null;
				final enumGet = map.exists("HXHX_ENUM") ? map.get("HXHX_ENUM") : null;
				"defines:flag_map="
				+ Std.string(flagMap)
				+ ";flag_get="
				+ Std.string(flagGet)
				+ ";enum_map="
				+ Std.string(enumMap)
				+ ";enum_get="
				+ Std.string(enumGet);
			case "registerHooks()":
				final afterTypingId = afterTypingHooks.length;
				afterTypingHooks.push(() -> MacroState.setDefine("HXHX_AFTER_TYPING", "1"));
				MacroState.registerHook("afterTyping", afterTypingId);

				final onGenerateId = onGenerateHooks.length;
				onGenerateHooks.push(() -> {
					MacroState.emitOcamlModule("HxHxHook", "let hook_generated : int = 1");
					MacroState.setDefine("HXHX_ON_GENERATE", "1");
				});
				MacroState.registerHook("onGenerate", onGenerateId);
				"hooks=ok";
			case "fail()":
				throw "intentional macro host failure (for position payload tests)";
			case _:
				"ran:" + e;
		}
	}

	public function runHook(kind:String, id:Int):Void {
		switch (kind == null ? "" : kind) {
			case "afterTyping":
				if (id < 0 || id >= afterTypingHooks.length)
					throw "macro.runHook: unknown afterTyping hook id: " + id;
				afterTypingHooks[id]();
			case "onGenerate":
				if (id < 0 || id >= onGenerateHooks.length)
					throw "macro.runHook: unknown onGenerate hook id: " + id;
				onGenerateHooks[id]();
			case "afterGenerate":
				if (id < 0 || id >= afterGenerateHooks.length)
					throw "macro.runHook: unknown afterGenerate hook id: " + id;
				afterGenerateHooks[id]();
			case _:
				throw "macro.runHook: unknown kind: " + kind;
		}
	}

	public function runTypeNotFoundHook(id:Int, typePath:String):Bool {
		if (id != -1 || typePath == "__hxhx_never__")
			return false;
		return false;
	}

	public function expandExpr(expr:String):String {
		final e = StringTools.trim(expr == null ? "" : expr);
		if (e.length == 0)
			throw "macro.expandExpr: empty expr";
		final generated = InProcGeneratedEntrypoints.expandExpr(e);
		if (generated != null)
			return generated;
		return switch (e) {
			case "unit.HelperMacros.getCompilationDate()", "HelperMacros.getCompilationDate()":
				"\"<compilation-date>\"";
			case _:
				throw "macro.expandExpr: expr not registered: " + e;
		}
	}

	/**
		Answer a declaration-selected macro call by running the project's own macro body.

		The declaration key is `<owner canonical name>.<method>`, for example `Identity.preserve`.
		When no loaded project-macro plugin registered that key, the call stays `Unavailable` and the
		caller reports it as unexecuted. Otherwise:

		0. install this call's macro Context services (`MacroContextHostServices`), which the
		   plugin's `haxe.macro.Context` reaches through the native host while the macro runs,
		1. export each authored argument of an `Expr` parameter to `haxe.macro.Expr` (`MacroSyntaxExport`);
		   send the checked constant of a `String`, `Int`, `Float`, or `Bool` parameter as `EConst`
		   (`ProjectMacroArguments`), which the plugin adapter turns into the value,
		2. encode them (`MacroSyntaxWire`) and call the plugin's generated adapter, which runs the
		   real macro method compiled into the plugin,
		3. decode the returned expression and import it as parser syntax (`MacroSyntaxImport`).

		Any failure in these steps (an argument without a source position, a macro exception, a
		returned shape the importer rejects, a malformed payload) is thrown as a compile error that
		names the call file and the declaration. A failure with a position (`Context.error`) is
		reported at that position, as upstream does. It never falls back to ordinary typing.
	**/
	public function expandSelected(request:ExprMacroDispatchRequest):ExprMacroDispatchResult {
		final declaration = request.getDeclaration();
		final key = declaration.getOwner().getCanonicalName() + "." + declaration.getSignature().getName();
		if (pluginClient == null || !nativeDeclarations.exists(key))
			return Unavailable("no loaded project macro plugin provides declaration " + key);
		final callSite = request.getFilePath() + ": expression macro " + key + ": ";
		try {
			final positions = new MacroSyntaxPositions(request.getFilePath());
			final exporter = new MacroSyntaxExport(positions);
			final source = declaration.getSourceDeclaration();
			if (source == null)
				throw "the declaration has no source declaration";
			final bound = ProjectMacroArguments.bind(key, source, request.getArguments(), request.getFilePath());
			// The macro receives a constant's value, never its syntax, so the position is only a valid placeholder.
			final constantPosition:haxe.macro.Expr.Position = {file: request.getFilePath(), min: 0, max: 0};
			final arguments:Array<haxe.macro.Expr> = [
				for (index in 0...bound.length)
					switch bound[index] {
						case Syntax(expression):
							exporter.argument(expression, index);
						case Constant(value):
							{expr: value, pos: constantPosition};
					}
			];
			final payload = MacroSyntaxWire.encodeArguments(arguments);
			// The plugin worker forwards `haxe.macro.Context.*` host requests synchronously back to
			// this call's `MacroContextHostServices`.
			final services = MacroContextHostServices.forCall(request.getFilePath(), positions.getAnchor(), request.getTyper());
			final response = pluginClient.runDeclaration(key, payload, contextRequest -> MacroContextHostServices.handle(services, contextRequest));
			if (MacroSyntaxWire.isFailure(response)) {
				final failure = MacroSyntaxWire.decodeFailureDetails(response);
				if (failure.position != null)
					throw reportedAt(failure.message, failure.position, request.getFilePath());
				throw "the macro failed: " + failure.message;
			}
			return Expanded(new MacroSyntaxImport(positions).result(MacroSyntaxWire.decodeResult(response)));
		} catch (error:TyperError) {
			// A positioned macro error (`reportedAt`) is already the final diagnostic. Haxe wraps any
			// thrown value for a `haxe.Exception` catch, so it must be rethrown before that catch.
			throw error;
		} catch (error:String) {
			throw callSite + error;
		} catch (error:haxe.Exception) {
			throw callSite + error.message;
		}
	}

	/**
		A macro error at a position (`Context.error`), printed as upstream Haxe 4.3.7 prints it:
		`<file>:<line>: characters <a>-<b> : <message>` (`src/syntax/lexer.ml`, `get_error_pos`).
		The file is the one the position names, read relative to the working directory.
	**/
	public static function reportedAt(message:String, position:haxe.macro.Expr.Position, callFile:String):TyperError {
		final range = new HxSourceRange(position.file, position.min, position.max);
		final text = HxLineTable.forFile(position.file).describe(range) + " : " + message;
		return new TyperError(callFile, HxPos.unknown(), TyperStage.RAW_DIAGNOSTIC_PREFIX + text);
	}

	/**
		Load one validated project-macro plugin into a fresh self-spawned `hxhx` worker process,
		closing any earlier worker first (`haxe_ocaml-xc4n6`).

		A session keeps at most one active plugin worker. When a multi-round macro pass discovers
		declarations called by generated modules, `Stage3ProjectMacroPlugins` builds one union plugin
		for all discovered declarations and replaces the Round-1 worker here. Because Dynlink runs
		exclusively inside the worker child process, the parent compiler's global runtime tables are
		never mutated, and every macro call within a round shares one clean macro-VM static state.
	**/
	public function loadNativeModule(modulePath:String, pluginId:String):Array<String> {
		closePluginClient();
		nativeDeclarations.clear();
		final started = pluginStarter(modulePath, pluginId);
		pluginClient = started;
		for (declaration in started.declarations)
			nativeDeclarations.set(declaration, true);
		return started.declarations.copy();
	}

	function closePluginClient():Void {
		if (pluginClient != null) {
			final active = pluginClient;
			pluginClient = null;
			active.close();
		}
	}

	public function setDefine(name:String, value:String):Void {
		MacroState.setDefine(name, value);
	}

	public function definedValue(name:String):String {
		return MacroState.definedValue(name);
	}

	public function addClassPath(path:String):Void {
		MacroState.addClassPath(path);
	}

	public function emitOcamlModule(name:String, source:String):Void {
		MacroState.emitOcamlModule(name, source);
	}

	public function emitBuildFields(modulePath:String, membersSource:String):Void {
		MacroState.emitBuildFields(modulePath, membersSource);
	}

	public function registerAfterTypingHook(cb:Void->Void):Void {
		final id = afterTypingHooks.length;
		afterTypingHooks.push(cb);
		MacroState.registerHook("afterTyping", id);
	}

	public function registerOnGenerateHook(cb:Void->Void):Void {
		final id = onGenerateHooks.length;
		onGenerateHooks.push(cb);
		MacroState.registerHook("onGenerate", id);
	}

	public function registerAfterGenerateHook(cb:Void->Void):Void {
		final id = afterGenerateHooks.length;
		afterGenerateHooks.push(cb);
		MacroState.registerHook("afterGenerate", id);
	}

	public function close():Void {
		closePluginClient();
		nativeDeclarations.clear();
	}

	static function parseIncludeStringLiteralArg(s:String):Null<String> {
		if (s == null)
			return null;
		final t = StringTools.trim(s);
		if (t.length < 2)
			return null;
		final q = t.charCodeAt(0);
		if (q != "\"".code && q != "'".code)
			return null;
		if (t.charCodeAt(t.length - 1) != q)
			return null;
		var body = t.substr(1, t.length - 2);
		body = StringTools.replace(body, "\\\\", "\\");
		body = StringTools.replace(body, "\\\"", "\"");
		body = StringTools.replace(body, "\\'", "'");
		return body;
	}

	static function isBuiltinExpr(expr:String):Bool {
		return StringTools.startsWith(expr, "BuiltinMacros.") || StringTools.startsWith(expr, "hxhxmacrohost.BuiltinMacros.");
	}

	static function withoutBuiltinPrefixExpr(expr:String):String {
		if (StringTools.startsWith(expr, "BuiltinMacros."))
			return expr.substr("BuiltinMacros.".length);
		if (StringTools.startsWith(expr, "hxhxmacrohost.BuiltinMacros."))
			return expr.substr("hxhxmacrohost.BuiltinMacros.".length);
		return expr;
	}

	static function builtinTypeDescExpr(name:String):String {
		return switch (name) {
			case "Int", "Float", "Bool", "String", "Void":
				"builtin:" + name;
			case _:
				"unknown:" + name;
		}
	}
}
