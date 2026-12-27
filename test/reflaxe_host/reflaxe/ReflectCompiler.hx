package reflaxe;

/** The host entry probe stops at the external Reflaxe registration boundary. */
class ReflectCompiler {
	public static function AddCompiler(compiler:String, options:String):Void {
		if (compiler != "probe" || options != "probe")
			throw "Unexpected compiler registration";
	}
}
