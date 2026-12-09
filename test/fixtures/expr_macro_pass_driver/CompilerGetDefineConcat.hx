import haxe.macro.Compiler;

class CompilerGetDefineConcat {
	static function main():Void {
		Compiler.getDefine("VAL_" + "FLAG");
	}
}
