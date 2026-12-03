import haxe.macro.Expr.ExprDef;
import hxhx.Stage3InitMacroPlugins;
import hxhx.Stage3ProjectMacroPlugins;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroState;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginSessionClient;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;

/**
	Unit tests for `InProcMacroSession` init-macro plugin worker lifecycle and hook dispatch.

	Uses an injected fake `ProjectMacroPluginClientStarter` (matching `M14ProjectMacroPluginWorkerTest`)
	so `--interp` verifies:
	1. `loadInitNativeModule` + `runInitDeclaration` (Void `"ok"` and `String` returns, constant args).
	2. `Context.onAfterTyping` / `onGenerate` / `onAfterGenerate` hook registration and dispatch
	   through `MacroDeclarationPlugin.HOOK_DISPATCH_KEY` + `MacroContextHostServices`, including
	   `Context.warning` + `Context.filterMessages` (`getMessages` / `replaceMessages`) inside hooks.
	3. Reloading an expression-macro worker via `loadNativeModule` closes only the prior expr worker
	   and preserves `initPluginClient` and all init-registered hooks.
	4. `session.close()` closes both `initPluginClient` and `exprPluginClient`.
**/
class M14InitMacroPluginSessionTest {
	static function assertEqual<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw label + ": expected `" + Std.string(expected) + "`, got `" + Std.string(actual) + "`";
	}

	static function assertTrue(condition:Bool, label:String):Void {
		if (!condition)
			throw label + ": expected true";
	}

	static function main():Void {
		MacroState.reset();
		final events = new Array<String>();
		final closedWorkers = new Array<String>();
		var hookRunCount = 0;

		final starter = (modulePath:String, pluginId:String) -> {
			events.push("start:" + pluginId);
			final declarations = switch (pluginId) {
				case "init.plugin":
					[
						"InitMacros.init",
						"InitMacros.describe",
						MacroDeclarationPlugin.HOOK_DISPATCH_KEY
					];
				case "init.plugin.2":
					["ChainedMacros.second", MacroDeclarationPlugin.HOOK_DISPATCH_KEY];
				case "include.plugin":
					["IncludeMacros.includeAll", MacroDeclarationPlugin.HOOK_DISPATCH_KEY];
				case "expr.plugin.r1":
					["ExprMacros.r1"];
				case "expr.plugin.r2":
					["ExprMacros.r1", "ExprMacros.r2"];
				case _:
					throw "unexpected pluginId: " + pluginId;
			};
			final client:ProjectMacroPluginSessionClient = {
				declarations: declarations,
				runDeclaration: (declaration:String, payload:String, hostService:String->String) -> {
					events.push("run:" + pluginId + ":" + declaration);
					if (declaration == "InitMacros.init") {
						final args = MacroSyntaxWire.decodeArguments(payload);
						assertEqual(args.length, 2, "init arg count");
						// Set a define, record two warnings, and register onGenerate hook via host RPC.
						final defRes = hostService(MacroContextWire.requestCompilerDefine("INIT_SEEN", "yes"));
						MacroContextWire.readUnit(defRes);
						final pos:haxe.macro.Expr.Position = {file: "InitMacros.hx", min: 0, max: 1};
						MacroContextWire.readUnit(hostService(MacroContextWire.requestWarning("drop-me", pos)));
						MacroContextWire.readUnit(hostService(MacroContextWire.requestWarning("keep-me", pos)));
						final hookId = MacroContextWire.readInt(hostService(MacroContextWire.requestRegisterHook("onGenerate")));
						events.push("registered:onGenerate:" + hookId);
						return MacroSyntaxWire.encodeInitResult("ok");
					}
					if (declaration == "InitMacros.describe") {
						return MacroSyntaxWire.encodeInitResult("described=ok");
					}
					if (declaration == "ChainedMacros.second") {
						return MacroSyntaxWire.encodeInitResult("chained=ok");
					}
					if (declaration == MacroDeclarationPlugin.HOOK_DISPATCH_KEY) {
						final hook = MacroSyntaxWire.decodeHookCall(payload);
						events.push("hook:" + pluginId + ":" + hook.kind + ":" + hook.id);
						hookRunCount++;
						// Filter out "drop-me" warning through getMessages + replaceMessages.
						final current = MacroContextWire.readMessages(hostService(MacroContextWire.requestGetMessages()));
						final kept = [
							for (msg in current)
								if (msg.msg != "drop-me") msg
						];
						MacroContextWire.readUnit(hostService(MacroContextWire.requestReplaceMessages(kept)));
						MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerDefine("HOOK_RAN", "1")));
						return MacroSyntaxWire.encodeInitResult("ok");
					}
					if (declaration == "IncludeMacros.includeAll") {
						MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerInclude("incpkg", true, null, null, true)));
						return MacroSyntaxWire.encodeInitResult("ok");
					}
					throw "unexpected declaration: " + declaration;
				},
				close: () -> {
					closedWorkers.push(pluginId);
				}
			};
			return client;
		};

		final session = new InProcMacroSession(starter);
		final initLoaded = session.loadInitNativeModule("/fake/init.cmxs", "init.plugin");
		assertEqual(initLoaded.join(","), "InitMacros.init,InitMacros.describe," + MacroDeclarationPlugin.HOOK_DISPATCH_KEY, "init loaded");

		final initOut = session.runInitDeclaration("InitMacros.init", [EConst(CString("alpha", DoubleQuotes)), EConst(CInt("7", null))]);
		assertEqual(initOut, "ok", "void init return");
		assertEqual(MacroState.definedValue("INIT_SEEN"), "yes", "init define applied");
		assertEqual(MacroState.listMessages().length, 2, "two warnings recorded before filter");

		final stringOut = session.runInitDeclaration("InitMacros.describe", []);
		assertEqual(stringOut, "described=ok", "string init return");

		// Load a second chained init plugin (e.g. after Compiler.addClassPath): first init worker
		// and its registered hook must stay alive until session.close().
		final secondLoaded = session.loadInitNativeModule("/fake/init2.cmxs", "init.plugin.2");
		assertEqual(secondLoaded.join(","), "ChainedMacros.second," + MacroDeclarationPlugin.HOOK_DISPATCH_KEY, "second init loaded");
		assertEqual(session.runInitDeclaration("ChainedMacros.second", []), "chained=ok", "chained init return");
		assertEqual(closedWorkers.length, 0, "loading chained init plugin does not close earlier init worker");

		// Load Round-1 and Round-2 expression-macro workers: both init workers must stay alive.
		session.loadNativeModule("/fake/expr1.cmxs", "expr.plugin.r1");
		session.loadNativeModule("/fake/expr2.cmxs", "expr.plugin.r2");
		assertEqual(closedWorkers.join(","), "expr.plugin.r1", "only round-1 expr worker closed");

		// Dispatch init-registered onGenerate hook AFTER chained init + expr worker reload.
		final hookIds = MacroState.listOnGenerateHookIds();
		assertEqual(hookIds.length, 1, "one onGenerate hook registered");
		session.runHook("onGenerate", hookIds[0]);
		assertEqual(hookRunCount, 1, "hook executed once");
		assertEqual(MacroState.definedValue("HOOK_RAN"), "1", "hook define applied");
		final remaining = MacroState.listMessages();
		assertEqual(remaining.length, 1, "filterMessages removed drop-me");
		assertEqual(remaining[0].msg, "keep-me", "filterMessages kept keep-me");

		// Closing the session closes all remaining workers (expr r2 + init 1 + init 2).
		session.close();
		assertEqual(closedWorkers.join(","), "expr.plugin.r1,expr.plugin.r2,init.plugin,init.plugin.2", "all workers closed on session.close");
		assertTrue(events.indexOf("hook:init.plugin:onGenerate:0") >= 0, "init worker handled hook");

		// Predefined modules from init macros (`Context.defineModule`) must satisfy explicit
		// `import pack.Generated;` and `import pack.Generated.SubType;` during ResolverStage, and
		// pull in imports declared by the generated module itself.
		final tmpRoot = ".tmp/m14-predefined-resolver-" + Std.string(Std.int(haxe.Timer.stamp() * 1000.0));
		final srcDir = haxe.io.Path.join([tmpRoot, "src"]);
		sys.FileSystem.createDirectory(haxe.io.Path.join([srcDir, "pack"]));
		try {
			sys.io.File.saveContent(haxe.io.Path.join([srcDir, "pack", "Helper.hx"]), "package pack;\nclass Helper {}\n");
			sys.io.File.saveContent(haxe.io.Path.join([srcDir, "Main.hx"]),
				"import pack.Generated;\nimport pack.Generated.SubType;\nclass Main { static function main() {} }\n");
			final predefParsed = ParserStage.parse("package pack;\nimport pack.Helper;\nclass Generated {}\nclass SubType {}\n",
				"<defineModule:pack.Generated>");
			final predef = new ResolvedModule("pack.Generated", "<defineModule:pack.Generated>", predefParsed);
			final resolved = ResolverStage.parseProjectRoots([srcDir], ["Main"], null, null, null, [predef]);
			final paths = [for (m in resolved) ResolvedModule.getModulePath(m)];
			assertTrue(paths.indexOf("Main") >= 0, "Main resolved");
			assertTrue(paths.indexOf("pack.Generated") >= 0, "predefined pack.Generated included");
			assertTrue(paths.indexOf("pack.Helper") >= 0, "predefined module's import pack.Helper resolved");
			// Duplicate predefined module colliding with an existing file on disk must fail closed.
			final dupParsed = ParserStage.parse("package pack;\nclass Helper {}\n", "<defineModule:pack.Helper>");
			final dup = new ResolvedModule("pack.Helper", "<defineModule:pack.Helper>", dupParsed);
			var dupRejected = false;
			try {
				ResolverStage.parseProjectRoots([srcDir], ["Main"], null, null, null, [dup]);
			} catch (err:String) {
				dupRejected = err.indexOf("already exists") >= 0;
			}
			assertTrue(dupRejected, "duplicate predefined module colliding with disk file fails closed");
		} catch (e) {
			deleteDirRec(tmpRoot);
			throw e;
		}
		deleteDirRec(tmpRoot);

		// Target `_std` overlays (such as `--library reflaxe.ocaml`'s `std/ocaml/_std`) must never
		// leak into `macroClassPaths` where they would shadow macro/eval stdlib modules like Bytes.
		final filtered = Stage3ProjectMacroPlugins.classPathsFor([
			"src",
			"packages/reflaxe.ocaml/src",
			"packages/reflaxe.ocaml/std/ocaml/_std",
			"vendor/other/js/_std/",
			"_std",
			"out/_gen_hx"
		], "out/_gen_hx", "");
		assertEqual(filtered.macroClassPaths.join(","), "src,packages/reflaxe.ocaml/src", "target _std overlays excluded from macroClassPaths");
		assertEqual(filtered.keyClassPaths.indexOf("out/_gen_hx"), -1, "_gen_hx excluded from keyClassPaths");

		// Compilation-server requests in `inproc` mode must fail closed for non-builtin `--macro`
		// calls instead of silently succeeding with placeholder `"ran:..."` output.
		final serverInputs:Stage3ProjectMacroPluginInputs = {
			macroClassPaths: ["src"],
			classPaths: ["src"],
			defines: [],
			cwd: ".",
			cacheRoot: "",
			standardRoot: ""
		};
		final serverRejected = Stage3InitMacroPlugins.runCliMacrosIfNeeded(MacroRuntimeMode.INPROC, false, false, true, false, ["SomeProject.init()"], [],
			false, [], [], serverInputs);
		assertTrue(serverRejected.error != null && serverRejected.error.indexOf("compilation server") >= 0,
			"server request fails closed for project init macro");
		assertTrue(serverRejected.session == null, "rejected server request returns null session");

		// InProcMacroSession passes its resolved baseClassPaths (representing .hxml/-lib/cwd
		// classpaths) to MacroContextHostServices so `Compiler.include("incpkg")` with default
		// `classPaths == null` enumerates modules even when raw CLI args had no `-cp`.
		final incRoot = ".tmp/m14-include-session-" + Std.string(Std.int(haxe.Timer.stamp() * 1000.0));
		final incSrc = haxe.io.Path.join([incRoot, "hxml_cp"]);
		sys.FileSystem.createDirectory(haxe.io.Path.join([incSrc, "incpkg"]));
		try {
			sys.io.File.saveContent(haxe.io.Path.join([incSrc, "incpkg", "Included.hx"]), "package incpkg;\nclass Included {}\n");
			MacroState.reset();
			MacroState.seedCompilerConfiguration(["build.hxml"], [], "ocaml");
			final incSession = new InProcMacroSession(starter, [incSrc]);
			incSession.loadInitNativeModule("/fake/include.cmxs", "include.plugin");
			assertEqual(incSession.runInitDeclaration("IncludeMacros.includeAll", []), "ok", "include init return");
			assertEqual(MacroState.listIncludedModules().join(","), "incpkg.Included", "Compiler.include discovers modules via session baseClassPaths");
			incSession.close();
		} catch (e) {
			deleteDirRec(incRoot);
			throw e;
		}
		deleteDirRec(incRoot);

		Sys.println("M14_INIT_MACRO_PLUGIN_SESSION:PASS");
	}

	static function deleteDirRec(path:String):Void {
		if (!sys.FileSystem.exists(path))
			return;
		if (sys.FileSystem.isDirectory(path)) {
			for (entry in sys.FileSystem.readDirectory(path))
				deleteDirRec(haxe.io.Path.join([path, entry]));
			sys.FileSystem.deleteDirectory(path);
		} else {
			sys.FileSystem.deleteFile(path);
		}
	}
}
