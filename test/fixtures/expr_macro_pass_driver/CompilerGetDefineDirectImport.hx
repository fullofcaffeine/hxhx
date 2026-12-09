import haxe.macro.Compiler.getDefine;

class CompilerGetDefineDirectImport {
	static function main():Void {
		final val = getDefine("VAL_FLAG");
		if (val != "hello")
			throw "unexpected direct import getDefine";
	}
}
