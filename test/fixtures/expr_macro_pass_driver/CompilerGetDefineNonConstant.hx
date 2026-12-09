import haxe.macro.Compiler;

class CompilerGetDefineNonConstant {
	static function main():Void {
		final dynamicKey = "VAL_FLAG";
		Compiler.getDefine(dynamicKey);
	}
}
