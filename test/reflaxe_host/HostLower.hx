import haxe.macro.Type;

/** Exercise the same target lifecycle as the production CLI. */
function emit(output:String, program:Array<Type>):Void {
	hxhx.backend.StandaloneOcamlTarget.emit(output, program);
}
