package reflaxe.ocaml;

import reflaxe.ocaml.OcamlTargetDefinition.OcamlTargetSettings;

/** Stop at compiler construction. The lowering graph is tested independently. */
function createTarget(settings:OcamlTargetSettings):OcamlTargetInstance {
	return {compiler: "probe", options: settings};
}

typedef OcamlTargetInstance = {
	final compiler:String;
	final options:OcamlTargetSettings;
}
