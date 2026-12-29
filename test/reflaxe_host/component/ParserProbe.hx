/** Observe declarations and a parsed method body from the compiler's normal parser entry point. */
class ParserProbe {
	static function main():Void {
		final source = "package orchard; class Pear { public function count(n:Int):Int { final next = n + 1; return next; } }";
		final parsed = ParserStage.parse(source, "Pear.hx");
		final decl = parsed.getDecl();
		final cls = HxModuleDecl.getMainClass(decl);
		final method = HxClassDecl.getFunctions(cls)[0];
		Sys.println(HxModuleDecl.getPackagePath(decl) + "." + HxClassDecl.getName(cls) + "." + HxFunctionDecl.getName(method));
		Sys.println("args=" + HxFunctionDecl.getArgs(method).length + " statements=" + HxFunctionDecl.getBody(method).length);
	}
}
