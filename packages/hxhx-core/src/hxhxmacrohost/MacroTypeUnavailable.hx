package hxhxmacrohost;

import haxe.macro.Type;

/** Preserve an explicit failure for initializers and hidden macro implementations. */
class MacroTypeUnavailable {
	public static function typedExpression():Null<TypedExpr> {
		throw "macro context: unsupported: ClassField.expr cannot inspect this initializer or macro implementation";
	}
}
