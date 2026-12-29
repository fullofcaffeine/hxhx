import haxe.macro.Type;

typedef Application = hxhx.backend.StandaloneReflaxeOcamlHost.Application;

/** Exercise the production frontend without linking a target into the bridge check. */
function generate(input:Application, lower:Array<Type>->Void):Void {
	hxhx.backend.StandaloneReflaxeOcamlHost.generate(input, lower);
}
