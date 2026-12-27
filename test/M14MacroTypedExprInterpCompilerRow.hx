@:build(M14MacroTypedExprInterpLiveCompiler.inject())
class M14MacroTypedExprInterpCompilerRow {
	public static function expanded():String {
		var base = 40;
		return M14MacroTypedExprInterpLiveCompiler.expand(base + Bytes.ofString(" ab ".trim()).length);
	}

	public static function twice(n:Int):Int
		return n * 2;
}
