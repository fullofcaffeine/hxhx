import haxe.macro.Expr;
import haxe.macro.Type;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroTypeWire;
import sys.io.File;

/**
	`Context.typeExpr` and `TypeTools.toString` (haxe_ocaml-0r5ua), both halves, in the interpreter.

	The compiler side (`MacroTypeServices.typeExpr`, `typeString`, and `MacroTypeText`) types the
	expressions of `test/fixtures/project-macro-type-string/src/Main.hx` at that file, and the plugin
	side (`hxhxmacrohost.MacroTypeWire`) decodes the answers, as the fixture's `TypeText.typeString`
	does in a plugin. Every line must equal what hxhx prints for the fixture (`hxhx.stdout`, which
	the native smoke compares too), and that file must equal what haxe 4.3.7 printed
	(`expected.stdout`) except on the known gaps listed in `KNOWN_GAPS`.

	It also checks the typed body: `expr` is the placeholder `TIdent`, `pos` is the expression's,
	each typed answer is counted (`macro_typed_expr_body_placeholder`), and a typing failure is a
	catchable `haxe.macro.Expr.Error` that is not counted. `getTypedExpr` and `storeTypedExpr` are
	`unsupported` answers, which are counted (`haxe_ocaml-2k0b2`).
**/
class M14MacroTypeStringTest {
	static inline final FIXTURE = "test/fixtures/project-macro-type-string";

	static function main():Void {
		final file = sys.FileSystem.absolutePath(FIXTURE + "/src/Main.hx");
		final typer = M14MacroContextTypeTest.typerAt(file);
		final services = MacroContextHostServices.forCall(file, null, typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));

		final expressions:Array<Expr> = [
			macro(null : Int),
			macro "text",
			macro 1 < 2,
			macro [1.5, 2.5],
			macro(null : Null<Int>),
			macro(null : Array<Null<String>>),
			macro(null : (Int, Int) -> Int),
			macro(null : (a:Int, Int) -> Int),
			macro(null : (a:Int) -> (Int->Int)),
			macro(null : Void->Void),
			macro(null : Int->Void),
			macro(null : (Int->Void)->Int),
			macro Main.scale,
			macro Math.max,
			macro {
				x: 1,
				y: "a"
			},
			macro(null : {}),
			macro Color.Red,
			macro(null : haxe.ds.StringMap<Int>),
			macro new haxe.Exception("x"),
			macro(null : Dynamic),
			macro(null : Hidden),
			macro new pack.Thing(),
			macro [],
			macro(null : Map<String, Int>),
			macro(null : (?a:String) -> Void)
		];
		final upstream = File.getContent(FIXTURE + "/expected.stdout").split("\n");
		final expected = File.getContent(FIXTURE + "/hxhx.stdout").split("\n");
		require(upstream.length == expected.length, "hxhx.stdout and expected.stdout must have the same lines");
		for (index in 0...upstream.length)
			require((upstream[index] == expected[index]) == (KNOWN_GAPS.indexOf(index + 1) < 0),
				"hxhx.stdout may differ from haxe 4.3.7 only on the known gaps; line " + (index + 1));
		final before = MacroState.getTypedExprBodyPlaceholders();
		for (index in 0...expressions.length) {
			final typed = wire.typeExpr(expressions[index]);
			switch typed.expr {
				case TIdent(name):
					require(name == MacroTypeWire.TYPED_EXPR_BODY_PLACEHOLDER, "the typed body must be the placeholder: " + name);
				case _:
					throw "the typed body must be the placeholder TIdent";
			}
			require(typed.pos == expressions[index].pos, "typeExpr must keep the expression's position");
			final actual = wire.toString(typed.t);
			require(actual == expected[index],
				"line "
				+ (index + 1)
				+ " differs from hxhx.stdout:\n  hxhx:     "
				+ actual
				+ "\n  expected: "
				+ expected[index]
				+ "\n  upstream: "
				+ upstream[index]);
		}
		require(MacroState.getTypedExprBodyPlaceholders() - before == expressions.length, "each typeExpr answer must be counted");

		// A typing failure is `haxe.macro.Expr.Error`, as with `typeof`, and gives no placeholder.
		final failure = try {
			wire.typeExpr(macro MissingType.value);
			null;
		} catch (error:haxe.macro.Expr.Error) {
			error;
		}
		require(failure != null
			&& failure.message == "Type not found : MissingType", "typeExpr of a missing type must throw haxe.macro.Expr.Error");
		require(MacroState.getTypedExprBodyPlaceholders() - before == expressions.length, "a failed typeExpr must not be counted");
		require(MacroState.getContextUnsupported() == 0, "no Context answer so far is unsupported");

		// `getTypedExpr` and `storeTypedExpr` need typed bodies: `unsupported`, and counted.
		for (name in [MacroContextWire.GET_TYPED_EXPR, MacroContextWire.STORE_TYPED_EXPR]) {
			final failure = MacroContextWire.failureOf(MacroContextHostServices.handle(services, MacroContextWire.request(name).toString()));
			require(failure.failed && failure.kind == MacroContextWire.UNSUPPORTED, name + " must be unsupported");
		}
		require(MacroState.getContextUnsupported() == 2, "each unsupported typed-body service must be counted");
		Sys.println("M14_MACRO_TYPE_STRING:PASS");
	}

	/**
		Lines (1-based) where hxhx prints something else than haxe 4.3.7 today (`hxhx.stdout`).
		- 24: the typer has already followed the typedef `Map` to `haxe.ds.Map`, so its name is gone
		  before the type reaches the macro (the known gap of followed typedef names).
		- 25: an optional argument of a written function type is `?a : String` upstream, but a
		  method's is `?times : Null<Int>` (line 13). hxhx's types store both arguments alike, and
		  the type encoding (`MacroTypeServices.writeType`) sends both as `Null<T>`.
	**/
	static final KNOWN_GAPS:Array<Int> = [24, 25];

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
