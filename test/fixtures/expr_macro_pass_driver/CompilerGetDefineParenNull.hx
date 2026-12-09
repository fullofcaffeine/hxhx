import haxe.macro.Compiler;

class CompilerGetDefineParenNull {
	static function main():Void {
		Compiler.getDefine((null));
	}
}
