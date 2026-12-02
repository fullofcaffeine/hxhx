import haxe.macro.Expr.ExprDef;
import hxhx.macro.InitMacroCallParser;

class M14InitMacroCallParserTest {
	static function assertEqual<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw label + ": expected `" + Std.string(expected) + "`, got `" + Std.string(actual) + "`";
	}

	static function assertTrue(condition:Bool, label:String):Void {
		if (!condition)
			throw label + ": expected true";
	}

	static function main():Void {
		// Built-in CLI forms stay Builtin.
		for (expr in [
			"BuiltinMacros.smoke()",
			"hxhxmacrohost.BuiltinMacros.registerHooks()",
			"include(\"Extra\")",
			"nullSafety(\"reflaxe.ocaml\")",
			"Validator.register()",
			"0",
			"\"ok\"",
			"true"
		]) {
			switch (InitMacroCallParser.parse(expr)) {
				case Builtin(actual):
					assertEqual(actual, expr, "builtin " + expr);
				case other:
					throw "expected Builtin for `" + expr + "`, got " + Std.string(other);
			}
		}

		// Gate 1 Lite: `--macro Macro.init()`
		switch (InitMacroCallParser.parse("Macro.init()")) {
			case ProjectCall(key, args):
				assertEqual(key, "Macro.init", "Macro.init key");
				assertEqual(args.length, 0, "Macro.init arg count");
				assertEqual(InitMacroCallParser.ownerTypePath(key), "Macro", "Macro.init owner");
			case other:
				throw "expected ProjectCall for Macro.init(), got " + Std.string(other);
		}

		// Qualified package + constant arguments (String, negative Int, Float, Bool)
		switch (InitMacroCallParser.parse("hxhxmacros.ArgsMacros.setArg(\"hello\", -7, 2.5, false)")) {
			case ProjectCall(key, args):
				assertEqual(key, "hxhxmacros.ArgsMacros.setArg", "qualified key");
				assertEqual(InitMacroCallParser.ownerTypePath(key), "hxhxmacros.ArgsMacros", "qualified owner");
				assertEqual(args.length, 4, "qualified arg count");
				assertTrue(args[0].match(EConst(CString("hello", _))), "arg0 string");
				assertTrue(args[1].match(EConst(CInt("-7", null))), "arg1 neg int");
				assertTrue(args[2].match(EConst(CFloat("2.5", null))), "arg2 float");
				assertTrue(args[3].match(EConst(CIdent("false"))), "arg3 bool");
			case other:
				throw "expected ProjectCall for qualified call, got " + Std.string(other);
		}

		// Unsupported forms fail closed with clear reasons, including malformed include(...) forms.
		for (bad in [
			"",
			"Macro.init(",
			"justAnIdent",
			"haxe.macro.Compiler.define(\"X\")",
			"Macro.init(notAConstant)",
			"Macro.init(null)",
			"Macro.init([1, 2])",
			"include(\"A\") + foo()",
			"include(123)",
			"include(\"\")",
			"include()"
		]) {
			switch (InitMacroCallParser.parse(bad)) {
				case Unsupported(reason):
					assertTrue(reason.length > 0, "reason non-empty for " + bad);
				case other:
					throw "expected Unsupported for `" + bad + "`, got " + Std.string(other);
			}
		}

		Sys.println("M14_INIT_MACRO_CALL_PARSER:PASS");
	}
}
