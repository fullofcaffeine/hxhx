package reflaxe.ocaml;

/** Observe selection without loading the macro-only lowering and compiler graph. */
class OcamlTargetDefinition {
	public static var prepared = false;

	public static function prepareHost():Void
		prepared = true;

	public static function create()
		return {compiler: "probe", options: "probe"};
}
