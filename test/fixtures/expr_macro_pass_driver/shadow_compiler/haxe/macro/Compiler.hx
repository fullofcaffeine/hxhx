package haxe.macro;

import haxe.macro.Expr;

/**
	User project class shadowing `haxe.macro.Compiler`. Must be treated as a project macro, never
	intercepted by compiler-side `StdlibExprMacros`.
**/
class Compiler {
	public static macro function getDefine(key:String):Expr {
		return macro $v{"user:" + key};
	}
}
