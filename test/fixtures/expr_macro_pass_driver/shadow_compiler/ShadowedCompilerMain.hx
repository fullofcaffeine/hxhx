import haxe.macro.Compiler;

class ShadowedCompilerMain {
	static function main():Void {
		Compiler.getDefine("KEY");
	}
}
