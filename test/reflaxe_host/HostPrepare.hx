import haxe.macro.Context;
import reflaxe.ocaml.OcamlTargetDefinition;
import reflaxe.ocaml.macros.StrictModeEnforcer;
import reflaxe.ocaml.util.OcamlTypeTools;

/** Exercise real activation on Node and through CompilerInit on eval. */
class HostPrepare {
	static function main():Void {
		Context.values = ["ocaml_output" => "out", "ocaml_strict" => "1"];
		OcamlTargetDefinition.prepareHost();
		verify();
	}

	public static function verify():Void {
		if (Context.definedValue("target.threaded") != "1" || Context.requests.join(",") != "sys.io.Stdio,haxe.ValueException")
			throw "Host preparation did not set threading and load both required types";
		StrictModeEnforcer.enforceRegisteredTypes([]);
		if (StrictModeEnforcer.snapshot().strictScope != "global_strict")
			throw "Strict mode did not use this request's configuration";
		final terminal = haxe.macro.Type.TFun([], haxe.macro.Type.TDynamic(null));
		if (OcamlTypeTools.follow(TLazy(() -> terminal)) != terminal)
			throw "Host type following lost the resolved type";

		Context.values.set("target.threaded", "0");
		Context.values.remove("ocaml_strict");
		OcamlTargetDefinition.prepareHost();
		StrictModeEnforcer.enforceRegisteredTypes([]);
		if (Context.definedValue("target.threaded") != "0" || StrictModeEnforcer.snapshot().strictScope != "disabled")
			throw "Host overwrote threading or kept strict mode across requests";
		for (enabled in [true, false]) {
			for (key in [
				"reflaxe_ocaml_disable_expression_preprocessors",
				"reflaxe_ocaml_semantic_lifecycle_trace",
				"reflaxe_output_transaction"
			])
				if (enabled)
					Context.values.set(key, "1");
				else
					Context.values.remove(key);
			final settings = OcamlTargetDefinition.create().options;
			if (settings.disableExpressionPreprocessors != enabled
				|| settings.captureLifecycleTrace != enabled
				|| settings.transactionalFileOutput != enabled)
				throw "Host target options did not follow request defines";
		}
		Context.unavailable = "haxe.ValueException";
		final problem = try {
			OcamlTargetDefinition.prepareHost();
			"";
		} catch (message:String) {
			message;
		}
		Context.unavailable = null;
		if (!StringTools.contains(problem, "failed to load haxe.ValueException (required for typed catch lowering)"))
			throw 'Missing host type was not diagnosed: $problem';
		trace("HOST_PREPARE_OK");
	}
}
