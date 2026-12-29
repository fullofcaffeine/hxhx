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

	static function checkUnification():Void {
		final mono = Context.makeMonomorph();
		switch [mono, Context.getType("report.Tally")] {
			case [TMono(ref), TInst(owner, [])]:
				if (ref.get() != null || !Context.unify(TInst(owner, []), mono))
					throw "Expected a fresh, bindable monomorph";
				switch ref.get() {
					case TInst(bound, []) if (owner == bound):
					case _: throw "Monomorph did not observe unification";
				}
			case _:
				throw "Missing monomorph or Tally";
		}
	}

	static function main():Void {
		#if ocaml
		// The same native executable exercises both the request lifecycle and the real CLI.
		if (Sys.args().length > 0) {
			@:privateAccess hxhx.Main.main();
			return;
		}
		#end
		final output = Sys.getEnv("HOST_EMIT_OUTPUT");
		final main = Sys.getEnv("HOST_MAIN");
		final sdk = Stage1Args.inferStdRootForCwd(Sys.getCwd());
		final paths = [Sys.getEnv("HOST_SOURCE")].concat(hxhx.backend.StandaloneReflaxeOcamlHost.targetPaths(sdk));
		final filtered = Sys.getEnv("HOST_FILTERED") == "1";
		final flags = ["ocaml_output=" + output, "ocaml_no_build", "retain-untyped-meta"];
		final defines = Stage3SetupSupport.buildDefinesMap(filtered ? flags : flags.concat(["dce=" + (Sys.getEnv("HOST_DCE") ?? "full"), "no-inline"]),
			"ocaml", "ocaml");
		final request:HxhxStandaloneHost.Application = {
			paths: paths,
			standardRoot: paths[paths.length - 1],
			projectPaths: 1,
			defines: defines,
			main: main,
			applicationOnly: filtered,
			roots: filtered ? [] : [for (type in reflaxe.ocaml.OcamlTargetDefinition.requiredTypes) type.path]
		};
		if (filtered)
			reject("Unknown module Missing", () -> HxhxStandaloneHost.generate(request, _ -> Context.getModule("Missing")));
		unbound();
		final retained = new Array<() -> Void>();
		HxhxStandaloneHost.generate(request, program -> {
			checkUnification();
			switch Context.getType("report.Inherited") {
				case TInst(child, _):
					final ctor = child.get().constructor.get();
					switch [ctor.type, ctor.expr().expr] {
						case [
							TFun([{name: "offset", opt: false, t: TAbstract(t, [])}], TAbstract(ret, [])),
							TFunction({
								args: [{v: arg}],
								expr: {
									expr: TBlock([
										{expr: TBinop(OpAssign, _, {expr: TConst(TInt(-1))})},
										{expr: TCall({expr: TConst(TSuper), t: TInst(parent, [])}, [{expr: TLocal(read)}])}
									])
								}
							})
						] if (ctor.isPublic && t.get()
							.name == "Int" && ret.get().name == "Void" && arg.id == read.id && parent == child.get().superClass.t):
						case _: throw "Expected initializer followed by super(offset)";
					}
				case _: throw "Missing inherited constructor";
			}
			final declarations = Context.getModule("report.Tally");
			if (declarations.length != 3 || !declarations.exists(t -> t.match(TEnum(_, _))))
				throw "Missing secondary type";
			for (type in declarations)
				switch type {
					case TInst(ref, _):
						final cls = ref.get();
						final fields = cls.fields;
						final variable = fields.get().find(f -> f.name == (cls.name == "Tally" ? "bonus" : "amount"));
						if (variable == null || variable.expr() != null)
							throw "Instance initializer remained on " + cls.name;
						if (cls.constructor == null || cls.constructor.get().expr() == null)
							throw "Missing constructor for " + cls.name;
						final field = cls.constructor.get();
						retained.push(() -> ref.get());
						retained.push(() -> fields.get());
						retained.push(() -> cls.constructor.get());
						retained.push(() -> variable.expr());
						retained.push(() -> field.expr());
					case _:
				}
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
		for (read in retained)
			reject("macro context: invalid: stale type reference", read);
		Sys.println("HXHX_HOST_TEARDOWN_OK");
	}
}
