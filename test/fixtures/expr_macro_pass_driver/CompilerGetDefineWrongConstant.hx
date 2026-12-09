import haxe.macro.Compiler;

class CompilerGetDefineWrongConstant {
	static function main():Void {
		Compiler.getDefine(123);
	}
}
