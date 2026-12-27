import haxe.macro.Context;
import haxe.macro.ContextHost;
import reflaxe.ocaml.OcamlTargetDefinition;
import reflaxe.ocaml.macros.StrictModeEnforcer;
import reflaxe.ocaml.util.OcamlTypeTools;

/** Exercise preparation and repeat it with a different request. */
class HostPrepare {
	public static function verify():Void {
		if (Context.definedValue("target.threaded") != "1" || ContextHost.requests.join(",") != "sys.io.Stdio,haxe.ValueException")
			throw "Host preparation did not set threading and load both required types";
		StrictModeEnforcer.enforceRegisteredTypes([]);
		if (StrictModeEnforcer.snapshot().strictScope != "global_strict")
			throw "Strict mode did not use this request's configuration";
		final terminal = haxe.macro.Type.TFun([], haxe.macro.Type.TDynamic(null));
		if (OcamlTypeTools.follow(TLazy(() -> terminal)) != terminal)
			throw "Host type following lost the resolved type";

		ContextHost.values.set("target.threaded", "0");
		ContextHost.values.remove("ocaml_strict");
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
					ContextHost.values.set(key, "1");
				else
					ContextHost.values.remove(key);
			HostTarget.verifyTarget(enabled);
		}
		trace("HOST_TARGET_OK");
		ContextHost.unavailable = "haxe.ValueException";
		final problem = try {
			OcamlTargetDefinition.prepareHost();
			"";
		} catch (error:hxhxmacrohost.MacroContextAbort) {
			error.message;
		}
		ContextHost.unavailable = null;
		if (!StringTools.contains(problem, "failed to load haxe.ValueException (required for typed catch lowering)"))
			throw 'Missing host type was not diagnosed: $problem';
		trace("HOST_PREPARE_OK");
	}
}
