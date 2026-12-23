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

	It also checks the typed body: every expression returns a real `TypedExpr` node (not the
	retired placeholder `TIdent`), `pos` is the expression's, zero placeholders are counted
	(`macro_typed_expr_body_placeholder == 0`), and a typing failure is a catchable
	`haxe.macro.Expr.Error`.
**/
class M14MacroTypeStringTest {
	static inline final FIXTURE = "test/fixtures/project-macro-type-string";

	static function main():Void {
		final file = sys.FileSystem.absolutePath(FIXTURE + "/src/Main.hx");
		final typer = M14MacroContextTypeTest.typerAt(file);
		final services = MacroContextHostServices.forCall(file, null, typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));

		// Grouping affects the written syntax, but only arrow boundaries affect the type.
		// These independent spellings and displays were checked with Haxe 4.3.7.
		function checkGroup(expression:Expr, expected:String):Void {
			final typed = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, expression);
			final actual = wire.toString(typed.t);
			require(actual == expected, "type grouping: " + actual + " should be " + expected);
		}
		checkGroup(macro(null : ((Bool))), "Bool");
		checkGroup(macro(null : Array<(String)>), "Array<String>");
		checkGroup(macro(null : ((scale:Float, ?debug:Bool) -> (String))), "(scale : Float, ?debug : Bool) -> String");
		checkGroup(macro(null : (rule:(Float->Bool), ?label:String)->(Int->String)), "(rule : (Float -> Bool), ?label : String) -> (Int -> String)");
		checkGroup(macro(null : (Float, ?Bool->Void, ?scale:(Int->Float)) -> String), "(Float, (?Bool -> Void), ?scale : (Int -> Float)) -> String");

		checkGroup(macro(null : (?x:Null<Bool>) -> Void), "(?x : Null<Bool>) -> Void");
		checkNullSafeCalls(wire);
		final mismatch = try {
			hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro("paper" : (Bool)));
			null;
		} catch (error:haxe.macro.Expr.Error) {
			error;
		}
		require(mismatch != null && mismatch.message == "String should be Bool", "grouping must retain the checked type in a mismatch");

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
			final typed = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, expressions[index]);
			switch typed.expr {
				case TIdent(name) if (name == MacroTypeWire.TYPED_EXPR_BODY_PLACEHOLDER):
					throw "line " + (index + 1) + " returned placeholder TypedExpr body";
				case _:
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
		require(MacroState.getTypedExprBodyPlaceholders() - before == 0, "real typeExpr answers must not count placeholders");

		// Spot-check real TypedExpr shapes across representative expressions.
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro "text").expr {
			case TConst(TString("text")):
			case other:
				throw "expected TConst(TString(\"text\")), got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro 1 < 2).expr {
			case TBinop(OpLt, {expr: TConst(TInt(1))}, {expr: TConst(TInt(2))}):
			case other:
				throw "expected TBinop(OpLt, 1, 2), got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.scale).expr {
			case TField(_, FStatic(c, cf)):
				require(c.get().name == "Main" && cf.get().name == "scale", "expected FStatic(Main, scale)");
			case other:
				throw "expected FStatic(Main, scale), got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Color.Red).expr {
			case TField(_, FEnum(e, ef)):
				require(e.get().name == "Color" && ef.name == "Red", "expected FEnum(Color, Red)");
			case other:
				throw "expected FEnum(Color, Red), got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro new haxe.Exception("x")).expr {
			case TNew(c, _, [{expr: TConst(TString("x"))}]):
				require(c.get().name == "Exception", "expected TNew(Exception)");
			case other:
				throw "expected TNew(Exception), got " + other;
		}

		// A typing failure is `haxe.macro.Expr.Error`, as with `typeof`, and gives no placeholder.
		final failure = try {
			hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro MissingType.value);
			null;
		} catch (error:haxe.macro.Expr.Error) {
			error;
		}
		require(failure != null
			&& failure.message == "Type not found : MissingType", "typeExpr of a missing type must throw haxe.macro.Expr.Error");
		require(MacroState.getTypedExprBodyPlaceholders() - before == 0, "a failed typeExpr must not be counted");
		require(MacroState.getContextUnsupported() == 0, "no Context answer so far is unsupported");
		Sys.println("M14_MACRO_TYPE_STRING:PASS");
	}

	/**
		Lines (1-based) where hxhx prints something else than haxe 4.3.7 today (`hxhx.stdout`).
		- 24: the typer has already followed the typedef `Map` to `haxe.ds.Map`, so its name is gone
		  before the type reaches the macro (the known gap of followed typedef names).
	**/
	static final KNOWN_GAPS:Array<Int> = [24];

	static function checkNullSafeCalls(wire:MacroTypeWire):Void {
		final cases:Array<{label:String, expr:Expr, expected:String}> = [
			{
				label: "null-safe function field call",
				expr: macro {
					final o:Null<{produce:() -> Array<{leaf:Null<Int>}>}> = null;
					o?.produce();
				},
				expected: "Null<Array<{ leaf : Null<Int> }>>"
			},
			{
				label: "null-safe function field call indexed field read",
				expr: macro {
					final o:Null<{produce:() -> Array<{leaf:Null<Int>}>}> = null;
					o?.produce()[0].leaf;
				},
				expected: "Null<Int>"
			},
			{
				label: "null-safe function field call with argument",
				expr: macro {
					final o:Null<{apply:Int->String}> = null;
					o?.apply(1);
				},
				expected: "Null<String>"
			},
			{
				label: "null-safe void function field call",
				expr: macro {
					final o:Null<{noop:() -> Void}> = null;
					o?.noop();
				},
				expected: "Null<Void>"
			},
			{
				label: "null-safe instance method call",
				expr: macro {
					final s:Null<String> = null;
					s?.substr(0, 1);
				},
				expected: "Null<String>"
			},
			{
				label: "null-safe instance method call with omitted optional arg",
				expr: macro {
					final s:Null<String> = null;
					s?.substr(0);
				},
				expected: "Null<String>"
			},
			{
				label: "null-safe field read",
				expr: macro {
					final o:Null<{count:Int}> = null;
					o?.count;
				},
				expected: "Null<Int>"
			}
		];
		for (item in cases) {
			final typed = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, item.expr);
			final actual = wire.toString(typed.t);
			require(actual == item.expected, item.label + ": expected " + item.expected + ", got " + actual);
		}
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
