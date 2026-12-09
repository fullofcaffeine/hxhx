import haxe.macro.Compiler;

class CompilerGetDefineTooMany {
	static function main():Void {
		Compiler.getDefine("a", "b");
	}
}
