import backend.js.JsBackend;
import backend.js.JsEmitScope;
import backend.js.JsExprEmitter;
import backend.js.JsTargetCore;

/** Backend wiring, unlowered quotation rejection, and typed JS quotation emission. */
class M14JsTargetCoreWiringIntegrationTest {
	static function assertTrue(cond:Bool, message:String):Void {
		if (!cond)
			throw message;
	}

	static function assertThrows(action:Void->Void, expectedFragment:String, label:String):Void {
		var message = "";
		try {
			action();
		} catch (error:haxe.Exception) {
			message = error.message;
		}
		assertTrue(message.indexOf(expectedFragment) >= 0, label + " did not fail with `" + expectedFragment + "`: " + message);
	}

	static function main():Void {
		final core = new JsTargetCore();
		assertTrue(core.coreId() == JsTargetCore.CORE_ID, "unexpected JS target core id");

		final backend = new JsBackend();
		assertTrue(backend.id() == "js-native", "unexpected JS backend id");
		assertTrue(JsBackend.targetCore().coreId() == core.coreId(), "js backend is not wired to JS target core");

		final scope:JsEmitScope = {
			resolveLocal: _ -> null,
			resolveClassRef: _ -> null,
			resolveSuperClassRef: () -> null
		};
		final nullSafeCopy = JsExprEmitter.emit(ECall(ENullSafeField(EIdent("unexpectedStrings"), "copy"), []), scope);
		assertTrue(nullSafeCopy == "(unexpectedStrings)?.copy()", "JS null-safe call did not use optional chaining: " + nullSafeCopy);

		assertThrows(() -> JsExprEmitter.emit(EMacroExpr(ENullSafeField(EIdent("value"), "field"), []), scope),
			"[js-native:unsupported_expr] kind=EMacroExpr", "JS emitter must reject unlowered EMacroExpr");
		assertThrows(() -> JsExprEmitter.emit(EMacroType("X -> Y"), scope), "[js-native:unsupported_expr] kind=EMacroType",
			"JS emitter must reject unlowered EMacroType");

		// Quotations reach the JS backend only after MacroReificationLowering turns them into
		// ordinary haxe.macro.Expr constructions using the retained enum declarations.
		final program = JsSourceProgramFixture.build({
			sources: [
				{
					path: "Main.hx",
					source: [
						"import haxe.macro.Expr;",
						"class Main {",
						"  static function main():Void {",
						"    final quoted = macro value?.field;",
						"    switch quoted.expr {",
						"      case EField({expr: EConst(CIdent(\"value\"))}, \"field\", Safe):",
						"      case _:",
						"        throw \"null-safe field quotation lost Safe kind\";",
						"    }",
						"  }",
						"}"
					].join("\n")
				}
			],
			requiredModules: ["haxe.macro.Expr"],
			mode: "full"
		});
		JsRuntimeFixture.assertProgramRuntime(program, "Main", "", ["--use-strict"]);
	}
}
