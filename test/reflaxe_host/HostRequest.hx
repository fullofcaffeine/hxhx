import haxe.macro.ContextHost;
import haxe.macro.Context;
import haxe.macro.Type;
import haxe.macro.TypeTools;
import reflaxe.ocaml.CompilationContext;
import reflaxe.ocaml.CompilerInit;
import reflaxe.ocaml.artifacts.OcamlArtifactConfigurationRevision as Revision;

/** Run two requests with the real plugin API and pinned framework on eval and Node. */
class HostRequest {
	/** A missing wire operation must never look like an empty classpath or module. */
	static function requireUnsupported(method:String, call:() -> Void):Void {
		try {
			call();
		} catch (problem:String) {
			if (problem == 'macro context: unsupported: Context.$method')
				return;
			throw problem;
		}
		throw 'Context.$method returned unverified host facts';
	}

	static function checkPluginApi():Void {
		requireUnsupported("getClassPath", () -> Context.getClassPath());
		requireUnsupported("resolvePath", () -> Context.resolvePath("Main.hx"));
		requireUnsupported("getModule", () -> Context.getModule("Main"));
		final argument = TDynamic(null);
		final result = TFun([], argument);
		final children:Array<Type> = [];
		TypeTools.iter(TFun([{name: "item", opt: false, t: argument}], result), child -> children.push(child));
		if (children.length != 2 || children[0] != argument || children[1] != result)
			throw "TypeTools.iter must visit immediate argument and result types in order";
	}

	static function main():Void {
		checkPluginApi();
		ContextHost.values = ["ocaml_output" => "out", "ocaml_module_prefix" => "unit-", "ocaml_strict" => "1"];
		if (haxe.macro.Compiler.getDefine("ocaml_module_prefix") != "unit-")
			throw "Compiler.getDefine missed the active request";
		CompilerInit.Start();
		if (!reflaxe.ReflectCompiler.Compilers.contains(reflaxe.ocaml.OcamlCompiler.instance)
			|| reflaxe.ocaml.OcamlCompiler.instance.options.fileOutputExtension != ".ml")
			throw "CompilerInit did not register the OCaml compiler and options";
		HostPrepare.verify();
		if (reflaxe.ocaml.reuse.OcamlTargetImplementationRevision.current() != null)
			throw "Exact reuse must be blocked without an installed source root";
		final context = new CompilationContext();
		if (context.fileIdForModuleId("demo.Main") != "unit_demo_Main")
			throw "Host ignored module prefix";
		final expected = Revision.fromValues("pipeline", "demo", ["ocaml_module_prefix" => "unit-"]);
		if (Revision.fromMacroContext("pipeline", "demo") != expected)
			throw "Host ignored source settings";
		ContextHost.values.clear();
		ContextHost.requests.resize(0);
		CompilerInit.Start();
		if (ContextHost.requests.length != 0
			|| haxe.macro.Compiler.getDefine("ocaml_module_prefix") != null
			|| new CompilationContext().modulePrefix != null || Revision.fromMacroContext("pipeline", "demo") == expected)
			throw "Host retained settings across requests";
		HostInspection.verifyInspection();
		HostDigest.main();
	}
}
