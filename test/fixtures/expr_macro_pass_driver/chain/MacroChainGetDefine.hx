import haxe.macro.Compiler;
import haxe.macro.Expr;

/**
	Inside a macro compilation (`--hxhx-macro-classpath`), calling `haxe.macro.Compiler.getDefine`
	from a helper function is macro-in-macro and must fail rather than being exempted as
	standard-library target syntax.
**/
class MacroChainGetDefine {
	public static function main():Void {}

	public static macro function outer():Expr {
		final value = helper();
		return macro $v{value};
	}

	static function helper():Null<String> {
		return Compiler.getDefine("CHAIN_FLAG");
	}
}
