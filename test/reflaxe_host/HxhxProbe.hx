import haxe.macro.Context;
import haxe.macro.Type;
import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3SetupSupport;

using Lambda;

/** Run the same standalone target as WireHost with a filesystem application visible only to hxhx. */
class HxhxProbe {
	static function reject(expected:String, run:() -> Void):Void {
		try {
			run();
		} catch (error:String) {
			if (error == expected)
				return;
			throw error;
		}
		throw "Expected failure " + expected;
	}

	static function unbound():Void {
		reject("macro context: unsupported: Context.getMainExpr", () -> Context.getMainExpr());
		reject("macro context: unsupported: no standalone transport", () -> Context.defined("ocaml"));
	}

	static function main():Void {
		final output = Sys.getEnv("HOST_EMIT_OUTPUT");
		final main = Sys.getEnv("HOST_MAIN");
		final paths = [
			Sys.getEnv("HOST_SOURCE"),
			"packages/reflaxe.ocaml/std/ocaml/_std",
			"packages/reflaxe.ocaml/std",
			"packages/reflaxe.ocaml/src",
			Stage1Args.inferStdRootForCwd(Sys.getCwd())
		];
		final defines = Stage3SetupSupport.buildDefinesMap(["ocaml_output=" + output, "ocaml_no_build", "retain-untyped-meta"], "ocaml", "ocaml");
		final request:HxhxStandaloneHost.Application = {paths: paths, defines: defines, main: main};
		reject("Unknown module Missing", () -> HxhxStandaloneHost.generate(request, _ -> Context.getModule("Missing")));
		unbound();
		HxhxStandaloneHost.generate(request, program -> {
			final declarations = Context.getModule("report.Tally");
			if (declarations.length != 2 || !declarations.exists(t -> t.match(TEnum(_, _))))
				throw "Missing secondary type";
			switch [Context.getMainExpr().expr, Context.getType(main)] {
				case [TCall({expr: TField(_, FStatic(owner, field))}, []), TInst(cls, _)] if (owner == cls && field.get().name == "main"):
				case _: throw "Entry point lost its declaration identity";
			}
			try {
				HostLower.emit(output, program);
			} catch (error:hxhxmacrohost.MacroContextAbort) {
				throw error.message;
			}
		});
		unbound();
		Sys.println("HXHX_HOST_TEARDOWN_OK");
	}
}
