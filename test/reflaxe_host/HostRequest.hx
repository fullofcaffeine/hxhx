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
		requireUnsupported("getMainExpr", () -> Context.getMainExpr());
		requireUnsupported("getMainExpr", () -> reflaxe.helpers.Context.getMainExpr());
		requireUnsupported("getResources", () -> Context.getResources());
		requireUnsupported("getDefines", () -> Context.getDefines());
		final argument = TDynamic(null);
		final result = TFun([], argument);
		final children:Array<Type> = [];
		TypeTools.iter(TFun([{name: "item", opt: false, t: argument}], result), child -> children.push(child));
		if (children.length != 2 || children[0] != argument || children[1] != result)
			throw "TypeTools.iter must visit immediate argument and result types in order";
	}

	static function definesHooks(values:Map<String, String>):haxe.macro.ContextHost.StandaloneHooks {
		return {
			getClassPath: () -> [],
			resolvePath: file -> throw 'unused resolvePath $file',
			getModule: name -> throw 'unused getModule $name',
			typeToString: _ -> "Dynamic",
			follow: (t, _) -> t,
			followWithAbstracts: (t, _) -> t,
			toComplexType: _ -> null,
			getDefines: () -> values.copy(),
			getMainExpr: () -> null,
			getResources: () -> []
		};
	}

	static function checkWithRequestRestore():Void {
		// Verify nested requests restore the outer request and thrown errors restore cleanly.
		var outerSeen = false;
		ContextHost.withRequest(HostPeer.call, definesHooks(["outer" => "1"]), () -> {
			if (Context.getDefines().get("outer") != "1")
				throw "Outer ContextHost request define missing";
			ContextHost.withRequest(HostPeer.call, definesHooks(["inner" => "2"]), () -> {
				if (Context.getDefines().get("inner") != "2" || Context.getDefines().exists("outer"))
					throw "Nested ContextHost request did not shadow outer request";
			});
			if (Context.getDefines().get("outer") != "1" || Context.getDefines().exists("inner"))
				throw "Nested ContextHost request did not restore outer request";
			var caught = false;
			try {
				ContextHost.withRequest(HostPeer.call, definesHooks(["failing" => "3"]), () -> {
					throw "expected-nested-failure";
				});
			} catch (err:String) {
				caught = err == "expected-nested-failure";
			}
			if (!caught)
				throw "Nested failing ContextHost request did not propagate error";
			if (Context.getDefines().get("outer") != "1" || Context.getDefines().exists("failing"))
				throw "Failed nested ContextHost request did not restore outer request";
			outerSeen = true;
		});
		if (!outerSeen)
			throw "Outer ContextHost request body did not execute";
		checkPluginApi();
	}

	static function main():Void {
		checkPluginApi();
		checkWithRequestRestore();
		ContextHost.withRequest(HostPeer.call, null, checkRequests);
		HostEmit.main();
		checkPluginApi();
	}

	static function checkRequests():Void {
		HostPeer.values = ["ocaml_output" => "out", "ocaml_module_prefix" => "unit-", "ocaml_strict" => "1"];
		if (haxe.macro.Compiler.getDefine("ocaml_module_prefix") != "unit-")
			throw "Compiler.getDefine missed the active request";
		CompilerInit.Start();
		if (!reflaxe.ReflectCompiler.Compilers.contains(reflaxe.ocaml.OcamlCompiler.instance)
			|| reflaxe.ocaml.OcamlCompiler.instance.options.fileOutputExtension != ".ml")
			throw "CompilerInit did not register the OCaml compiler and options";
		HostPrepare.verify();
		requireUnsupported("resolvePath", () -> reflaxe.ocaml.reuse.OcamlTargetImplementationRevision.current());
		final context = new CompilationContext();
		if (context.fileIdForModuleId("demo.Main") != "unit_demo_Main")
			throw "Host ignored module prefix";
		final expected = Revision.fromValues("pipeline", "demo", ["ocaml_module_prefix" => "unit-"]);
		if (Revision.fromMacroContext("pipeline", "demo") != expected)
			throw "Host ignored source settings";
		HostPeer.values.clear();
		HostPeer.requests.resize(0);
		CompilerInit.Start();
		if (HostPeer.requests.length != 0
			|| haxe.macro.Compiler.getDefine("ocaml_module_prefix") != null
			|| new CompilationContext().modulePrefix != null || Revision.fromMacroContext("pipeline", "demo") == expected)
			throw "Host retained settings across requests";
		HostInspection.verifyInspection();
		HostDigest.main();
	}
}
