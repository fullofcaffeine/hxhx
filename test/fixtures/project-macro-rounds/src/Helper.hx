/** The macro that only the module `Builder.generate` defines calls. */
class Helper {
	public static macro function twice(value:Int):haxe.macro.Expr {
		#if macro
		final text = Std.string(value * 2) + ":gen=" + Std.string(RoundState.generation);
		return macro $v{text};
		#else
		return null;
		#end
	}
}
