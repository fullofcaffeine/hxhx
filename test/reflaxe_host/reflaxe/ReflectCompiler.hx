package reflaxe;

/** The host entry probe stops at the external Reflaxe registration boundary. */
class ReflectCompiler {
	public static function AddCompiler(compiler:String, options:reflaxe.ocaml.OcamlTargetDefinition.OcamlTargetSettings):Void {
		if (compiler != "probe" || options == null)
			throw "Unexpected compiler registration";
	}
}
