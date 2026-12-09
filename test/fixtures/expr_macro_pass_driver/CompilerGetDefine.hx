import haxe.macro.Compiler;
import haxe.macro.Compiler.getDefine as aliasedGetDefine;

/**
	Positive cases for compiler-evaluated `haxe.macro.Compiler.getDefine`.
**/
class CompilerGetDefine {
	static function main():Void {
		final undef:Null<String> = Compiler.getDefine("MISSING_FLAG");
		final bare = Compiler.getDefine("BARE_FLAG");
		final empty = Compiler.getDefine("EMPTY_FLAG");
		final val = haxe.macro.Compiler.getDefine("VAL_FLAG");
		final dashFromDash = Compiler.getDefine("my-flag");
		final dashFromUnderscore = aliasedGetDefine("my_flag");
		final paren = Compiler.getDefine(("VAL_FLAG"));
		final dotDash = Compiler.getDefine("a-b.c-d");
		final initSmoke = Compiler.getDefine("HXHX_SMOKE");
		final pattern = Compiler.getDefine('UTEST_PATTERN');
		final matcher = pattern != null ? new EReg(pattern, '') : null;
		final Compiler = {
			getDefine: function(key:String):String return "shadowed:" + key
		};
		final shadowed = Compiler.getDefine("VAL_FLAG");
		if (undef != null || bare != "1" || empty != "" || val != "hello" || dashFromDash != "dashed" || dashFromUnderscore != "dashed" || paren != "hello"
			|| dotDash != "dotted" || initSmoke != "1" || matcher == null || !matcher.match("ok") || shadowed != "shadowed:VAL_FLAG")
			throw "unexpected define values";
	}
}
