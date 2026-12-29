package hxhx.backend;

#if reflaxe_host
import haxe.macro.Type;
import reflaxe.ReflectCompiler;
import reflaxe.lifecycle.CompleteProgramTypeCapture;
import reflaxe.ocaml.OcamlTargetDefinition;

/** Use the same target registration, preparation and publication on every standalone host. */
function emit(output:String, program:Array<Type>):Void {
	OcamlTargetDefinition.prepareHost();
	final target = OcamlTargetDefinition.create();
	target.compiler.setOptions(target.options);
	target.compiler.setOutputDir(output);
	final capture = new CompleteProgramTypeCapture();
	capture.replace(program);
	// The pinned framework's public registration only dispatches under the macro VM.
	// Enter the same driver after selection, retaining all preparation and output hooks.
	@:privateAccess ReflectCompiler.useCompiler(target.compiler, capture.take());
	if (target.compiler.targetReuseProbe.eligible || target.compiler.targetReuseProbe.requestRevision != null)
		throw "Standalone compilation unexpectedly enabled exact replay";
}
#end
