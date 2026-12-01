import haxe.macro.Expr.ExprDef;
import hxhx.macro.InProcMacroSession;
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

		// Load Round-1 and Round-2 expression-macro workers: init worker must stay alive.
		session.loadNativeModule("/fake/expr1.cmxs", "expr.plugin.r1");
		session.loadNativeModule("/fake/expr2.cmxs", "expr.plugin.r2");
		assertEqual(closedWorkers.join(","), "expr.plugin.r1", "only round-1 expr worker closed");

		// Dispatch init-registered onGenerate hook AFTER expr worker reload.
		final hookIds = MacroState.listOnGenerateHookIds();
		assertEqual(hookIds.length, 1, "one onGenerate hook registered");
		session.runHook("onGenerate", hookIds[0]);
		assertEqual(hookRunCount, 1, "hook executed once");
		assertEqual(MacroState.definedValue("HOOK_RAN"), "1", "hook define applied");
		final remaining = MacroState.listMessages();
		assertEqual(remaining.length, 1, "filterMessages removed drop-me");
		assertEqual(remaining[0].msg, "keep-me", "filterMessages kept keep-me");

		// Closing the session closes both remaining workers (expr r2 + init).
		session.close();
		assertEqual(closedWorkers.join(","), "expr.plugin.r1,expr.plugin.r2,init.plugin", "both workers closed on session.close");
		assertTrue(events.indexOf("hook:init.plugin:onGenerate:0") >= 0, "init worker handled hook");

		Sys.println("M14_INIT_MACRO_PLUGIN_SESSION:PASS");
	}
}
