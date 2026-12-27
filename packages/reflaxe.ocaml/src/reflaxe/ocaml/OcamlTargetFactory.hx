package reflaxe.ocaml;

#if (reflaxe_host && !reflaxe_runtime)
#error "reflaxe_host requires -D reflaxe_runtime"
#end
#if (macro || reflaxe_runtime)
import reflaxe.BaseCompiler.BaseCompilerOptions;
import reflaxe.lifecycle.SemanticLifecycleOptions;
import reflaxe.ocaml.lifecycle.OcamlPlaceLifecycleFamily;
import reflaxe.ocaml.lifecycle.OcamlTargetFunctionLifecycleFamily;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry;
import reflaxe.ocaml.OcamlTargetDefinition.OcamlTargetSettings;
import reflaxe.ocaml.preprocessor.FinalizePlaceAssignmentsImpl;
import reflaxe.ocaml.preprocessor.InlineSwitchTempImpl;
import reflaxe.ocaml.preprocessor.PreservePlaceAssignmentsImpl;
import reflaxe.preprocessors.ExpressionPreprocessor;
import reflaxe.preprocessors.ExpressionPreprocessor.ExpressionPreprocessorHelper;

/** Assemble the semantic compiler and lifecycle only after resolving this request's settings. */
function createTarget(settings:OcamlTargetSettings):OcamlTargetInstance {
	final prepasses:Array<ExpressionPreprocessor> = settings.disableExpressionPreprocessors ? [] : ExpressionPreprocessorHelper.defaults();

	// Run the presentation-only cleanup first when the generic passes are active.
	if (prepasses.length > 0)
		prepasses.unshift(ExpressionPreprocessor.Custom(new InlineSwitchTempImpl()));

	// Place ownership must survive every generic rewrite and be finalized last.
	final preserveIndex = prepasses.length > 0 ? 1 : 0;
	prepasses.insert(preserveIndex, ExpressionPreprocessor.Custom(new PreservePlaceAssignmentsImpl()));
	prepasses.push(ExpressionPreprocessor.Custom(new FinalizePlaceAssignmentsImpl()));

	final compiler = new OcamlCompiler();
	final options:BaseCompilerOptions = {
		fileOutputExtension: ".ml",
		outputDirDefineName: "ocaml_output",
		fileOutputType: FilePerModule,
		transactionalFileOutput: settings.transactionalFileOutput,
		ignoreTypes: [],
		reservedVarNames: settings.reservedVarNames,
		targetCodeInjectionName: "__ocaml__",
		ignoreBodilessFunctions: false,
		ignoreExterns: true,
		expressionPreprocessors: prepasses,
		semanticLifecycle: new SemanticLifecycleOptions([
			new OcamlPlaceLifecycleFamily(compiler.functionPlanRegistry),
			new OcamlTargetFunctionLifecycleFamily(compiler.targetFunctionCatalog)
		], OcamlFunctionPlanRegistry.PIPELINE_REVISION, settings.captureLifecycleTrace)
	};
	return {compiler: compiler, options: options};
}

/** A fresh semantic compiler paired with the exact options it requires. **/
typedef OcamlTargetInstance = {
	final compiler:OcamlCompiler;
	final options:BaseCompilerOptions;
}
#end
