import reflaxe.ocaml.CompilationContext;
import reflaxe.ocaml.CompilerInit;
import reflaxe.ocaml.artifacts.OcamlArtifactConfigurationRevision as Revision;

/** Type-check the actual plugin API, then run two requests against a local define map. */
class HostRequest {
	static function main():Void {
		#if eval
		haxe.macro.Context.values = ["ocaml_output" => "out", "ocaml_module_prefix" => "unit-", "ocaml_strict" => "1"];
		#end
		CompilerInit.Start();
		#if eval
		HostPrepare.verify();
		if (reflaxe.ocaml.reuse.OcamlTargetImplementationRevision.current() != null)
			throw "Exact reuse must be blocked without an installed source root";
		#end
		final context = new CompilationContext();
		if (context.fileIdForModuleId("demo.Main") != "unit_demo_Main")
			throw "Host ignored module prefix";
		final expected = Revision.fromValues("pipeline", "demo", ["ocaml_module_prefix" => "unit-"]);
		if (Revision.fromMacroContext("pipeline", "demo") != expected)
			throw "Host ignored source settings";
		#if eval
		haxe.macro.Context.values.clear();
		haxe.macro.Context.requests.resize(0);
		CompilerInit.Start();
		if (haxe.macro.Context.requests.length != 0
			|| new CompilationContext().modulePrefix != null || Revision.fromMacroContext("pipeline", "demo") == expected)
			throw "Host retained settings across requests";
		for (cls in [
			"reflaxe.ocaml.CompilerInit",
			"reflaxe.ocaml.OcamlTargetDefinition",
			"reflaxe.ocaml.OcamlTargetFactory",
			"reflaxe.ocaml.OcamlCompiler",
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
		trace("HOST_NEGATIVE_OK");
		HostInspection.verifyInspection();
		#end
	}
}
