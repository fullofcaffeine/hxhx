package reflaxe.ocaml;

#if (reflaxe_host && !reflaxe_runtime)
#error "reflaxe_host requires -D reflaxe_runtime"
#end
#if (macro || reflaxe_runtime)
import reflaxe.ocaml.OcamlTargetFactory.createTarget;
import reflaxe.ocaml.macros.StrictModeEnforcer;

/**
	Prepares the host and reads OCaml target settings for each request.

	`OcamlTargetFactory.createTarget` uses those settings to construct a fresh
	compiler and configure preprocessing, lifecycle hooks and file output.
	`CompilerInit.Start` registers the compiler and its options with Reflaxe.
**/
class OcamlTargetDefinition {
	public static inline final TARGET_ID = "reflaxe.ocaml";
	public static inline final DEFINITION_REVISION = "reflaxe-ocaml-target-definition-v1";

	/** Frontends must type the same implicit runtime roots that the target requests during initialization. */
	public static final requiredTypes = [
		{path: "sys.io.Stdio", reason: "Sys stdio lowering"},
		{path: "haxe.ValueException", reason: "typed catch lowering"}
	];

	/**
		Prepare public compiler services required by the standalone target.

		The activation shell calls this only after selecting the OCaml target. The
		target definition owns these choices so another host cannot accidentally
		register the same compiler with different runtime reachability or strictness.
	**/
	public static function prepareHost():Void {
		#if (macro || reflaxe_host)
		if (!haxe.macro.Context.defined("target.threaded"))
			haxe.macro.Compiler.define("target.threaded", "1");
		StrictModeEnforcer.init(OcamlBuildContext.resolve());
		for (type in requiredTypes)
			requireType(type.path, type.reason);
		#end
	}

	/** Build a fresh request-local compiler and its matching Reflaxe options. **/
	public static function create():OcamlTargetDefinitionInstance {
		return createTarget({
			disableExpressionPreprocessors: enabled("reflaxe_ocaml_disable_expression_preprocessors"),
			captureLifecycleTrace: enabled("reflaxe_ocaml_semantic_lifecycle_trace"),
			transactionalFileOutput: enabled("reflaxe_output_transaction"),
			reservedVarNames: reservedVariableNames()
		});
	}

	static inline function enabled(name:String):Bool {
		#if (macro || reflaxe_host)
		return haxe.macro.Context.defined(name);
		#else
		return false;
		#end
	}

	static function reservedVariableNames():Array<String> {
		return [
			"and",
			"as",
			"assert",
			"asr",
			"begin",
			"class",
			"constraint",
			"do",
			"done",
			"downto",
			"else",
			"end",
			"exception",
			"external",
			"false",
			"for",
			"fun",
			"function",
			"functor",
			"if",
			"in",
			"include",
			"inherit",
			"initializer",
			"land",
			"lazy",
			"let",
			"lor",
			"lsl",
			"lsr",
			"lxor",
			"match",
			"method",
			"mod",
			"module",
			"mutable",
			"new",
			"nonrec",
			"object",
			"of",
			"open",
			"or",
			"private",
			"rec",
			"sig",
			"struct",
			"then",
			"to",
			"true",
			"try",
			"type",
			"val",
			"virtual",
			"when",
			"while",
			"with"
		];
	}

	#if (macro || reflaxe_host)
	static function requireType(typePath:String, reason:String):Void {
		try {
			haxe.macro.Context.getType(typePath);
		} catch (_:haxe.Exception) {
			haxe.macro.Context.error('reflaxe.ocaml: failed to load $typePath (required for $reason).', haxe.macro.Context.currentPos());
		}
	}
	#end
}

/** A fresh semantic compiler paired with the exact options it requires. **/
typedef OcamlTargetDefinitionInstance = OcamlTargetFactory.OcamlTargetInstance;

/** Request-local inputs for assembling the compiler and its preprocessing pipeline. */
typedef OcamlTargetSettings = {
	final disableExpressionPreprocessors:Bool;
	final captureLifecycleTrace:Bool;
	final transactionalFileOutput:Bool;
	final reservedVarNames:Array<String>;
}
#end
