import reflaxe.ocaml.CompilationContext;
import reflaxe.ocaml.CompilerInit;
import reflaxe.ocaml.OcamlTargetDefinition;
import reflaxe.ocaml.artifacts.OcamlArtifactConfigurationRevision as Revision;

/** Type-check the actual plugin API, then run two requests against a local define map. */
class HostRequest {
	static function main():Void {
		#if eval
		haxe.macro.Context.values = ["ocaml_output" => "out", "ocaml_module_prefix" => "unit-"];
		#end
		CompilerInit.Start();
		if (!OcamlTargetDefinition.prepared)
			throw "Host did not prepare the selected OCaml target";
		final context = new CompilationContext();
		if (context.fileIdForModuleId("demo.Main") != "unit_demo_Main")
			throw "Host ignored module prefix";
		final expected = Revision.fromValues("pipeline", "demo", ["ocaml_module_prefix" => "unit-"]);
		if (Revision.fromMacroContext("pipeline", "demo") != expected)
			throw "Host ignored source settings";
		#if eval
		haxe.macro.Context.values.clear();
		OcamlTargetDefinition.prepared = false;
		CompilerInit.Start();
		if (OcamlTargetDefinition.prepared
			|| new CompilationContext().modulePrefix != null || Revision.fromMacroContext("pipeline", "demo") == expected)
			throw "Host retained settings across requests";
		for (cls in [
			"reflaxe.ocaml.CompilerInit",
			"reflaxe.ocaml.CompilationContext",
			"reflaxe.ocaml.artifacts.OcamlArtifactConfigurationRevision"
		]) {
			final proc = new sys.io.Process("haxe", ["-cp", "packages/reflaxe.ocaml/src", "-D", "reflaxe_host", "--no-output", cls]);
			final err = proc.stderr.readAll().toString();
			final code = proc.exitCode();
			proc.close();
			if (code == 0 || err.indexOf("reflaxe_host requires -D reflaxe_runtime") < 0)
				throw 'Expected host-only compile error for $cls, got exit=$code stderr=$err';
		}
		#end
	}
}
