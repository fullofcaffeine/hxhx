import reflaxe.BaseCompiler.BaseCompilerOptions;
import reflaxe.ocaml.OcamlCompiler;
import reflaxe.ocaml.OcamlTargetDefinition;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry;

/** Exercise the factory through the definition, with a fresh lowering registry per request. */
function verifyTarget(enabled:Bool):Void {
	final previous = OcamlCompiler.instance;
	final target = OcamlTargetDefinition.create();
	final compiler:OcamlCompiler = target.compiler;
	final options:BaseCompilerOptions = target.options;
	if (!Std.isOfType(compiler, OcamlCompiler)
		|| compiler != OcamlCompiler.instance
		|| compiler == previous
		|| compiler.functionPlanRegistry == null
		|| (previous != null && compiler.functionPlanRegistry == previous.functionPlanRegistry))
		throw "Expected a fresh OCaml compiler and lowering registry";
	final lifecycle = options.semanticLifecycle;
	final passes = options.expressionPreprocessors;
	if (options.fileOutputExtension != ".ml"
		|| options.outputDirDefineName != "ocaml_output"
		|| options.fileOutputType != FilePerModule
		|| options.transactionalFileOutput != enabled
		|| lifecycle == null
		|| lifecycle.captureTrace != enabled
		|| lifecycle.pipelineRevision != OcamlFunctionPlanRegistry.PIPELINE_REVISION
		|| lifecycle.families.length != 2
		|| passes == null
		|| (enabled ? passes.length != 2 : passes.length <= 2))
		throw "Host target options did not follow request defines";
}
