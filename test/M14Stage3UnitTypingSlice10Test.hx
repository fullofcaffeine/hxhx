/**
	TDD regressions for Stage3 typer slice 10 (haxe_ocaml-9sj5p.9.10):
	1. Inherited `@:using` along class/interface ancestor chains, `@:using` on `Class<T>`/`Enum<T>`
	   static receivers, and `using` static function-valued fields.
	2. Same-module enum constructor shadowing (later enum wins without expected type), contextual
	   enum constructors via expected abstract `from` headers, unannotated `static var e = MyEnum`
	   constructor reads/calls, and enum constructors as first-class function values.
	3. Structural satisfaction of read-only `(default, never)` / `(default, null)` function fields by
	   class instance methods (rejecting `final` and writable fields), and static class values
	   satisfying structural records (rejecting erased `Class<C>` values).
**/
class M14Stage3UnitTypingSlice10Test {
	static function typeMain(source:String, path:String = "Main.hx"):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: "."});
	}

	static function assertJsRuntime(source:String, expected:String):Void {
		final program = M14Stage3RuntimeFixture.prepareProgram({source: source, path: "Main.hx", root: "."});
		JsRuntimeFixture.assertProgramRuntime(MacroStage.expandProgram(program, []), "Main", expected);
	}

	static function assertRejected(label:String, source:String, expectedSubstrings:Array<String>):Void {
		try {
			typeMain(source);
		} catch (e:haxe.Exception) {
			for (expectedSubstring in expectedSubstrings)
				if (e.message.indexOf(expectedSubstring) >= 0)
					return;
			throw label + ": wrong error: " + e.message;
		}
		throw label + ": expected rejection containing one of " + expectedSubstrings.join(" | ");
	}

	static function testUsingInheritanceStaticReceiversAndFunctionFields():Void {
		final source = '
using Main.StrExt;
using Main.FnExt;

class StrExt {
	public static function twice(s:String):String return s + s;
}

class FnExt {
	public static final twice = (n:Int) -> n * 2;
	public static final apply = (n:Int, fn:Int->Int) -> fn(n);
	public static var notCallable:Int = 9;
}

class OwnTwice {
	public var twice:Void->String;
	public function new() twice = () -> "own";
}

class BaseTools {
	public static function baseTag(b:BaseNode):String return "base:" + b.name;
}

@:using(Main.BaseTools)
class BaseNode {
	public final name:String;
	public function new(name:String) this.name = name;
}

class SubNode extends BaseNode {
	public function new(name:String) super(name);
}

class IfaceTools {
	public static function ifaceTag(i:RootIface):String return "iface:" + i.id();
}

@:using(Main.IfaceTools)
interface RootIface {
	function id():Int;
}

interface SubIface extends RootIface {}

class ImplNode implements SubIface {
	public function new() {}
	public function id():Int return 7;
}

class MakerExt {
	public static function fromLabel(cls:Class<Maker>, label:String):Maker return new Maker(label);
}

@:using(Main.MakerExt)
class Maker {
	public final label:String;
	public function new(label:String) this.label = label;
}

class KindExt {
	public static function fromCode(en:Enum<Kind>, code:Int):Kind return code == 1 ? One : Two;
}

@:using(Main.KindExt)
enum Kind {
	One;
	Two;
}

class Main {
	static function main() {
		var sub = new SubNode("ok");
		var impl = new ImplNode();
		var mk = Maker.fromLabel("hi");
		var kd = Kind.fromCode(1);
		var kStr = switch (kd) {
			case One: "one";
			case Two: "two";
		};
		var own = new OwnTwice();
		Sys.println(sub.baseTag() + "|" + impl.ifaceTag() + "|" + mk.label + "|" + kStr + "|" + 7.twice() + "|" + own.twice() + "|"
			+ 7.apply(n -> n + 3));
	}
}
';
		assertJsRuntime(source, "base:ok|iface:7|hi|one|14|own|10\n");

		// Negative: non-function static field on a `using` provider cannot be called as an extension.
		assertRejected("non-function static field is not a using extension", '
using Main.FnExt;
class FnExt {
	public static var notCallable:Int = 9;
}
class Box {
	public function new() {}
}
class Main {
	static function main() {
		Sys.println(new Box().notCallable());
	}
}
', ["has no field"]);

		// Negative: `@:using` on an unrelated class does not leak to another class.
		assertRejected("@:using does not leak to unrelated class", '
class Tools {
	public static function ping(x:Other):String return "ok";
}
@:using(Main.Tools)
class Other {
	public function new() {}
}
class Unrelated {
	public function new() {}
}
class Main {
	static function main() {
		Sys.println(new Unrelated().ping());
	}
}
', ["has no field"]);
	}

	static function testEnumConstructorShadowingContextualFromAndFirstClassValues():Void {
		final source = '
import haxe.ds.List;
import haxe.ds.Option;

enum FirstE {
	Pair(n:Int);
	Tag;
}

enum SecondE {
	Pair(s:String);
	Tag;
}

private abstract Maybe<T>(Option<T>) from Option<T> {
	public function unwrapOr(fallback:T):T {
		return switch (this) {
			case Some(v): v;
			case None: fallback;
		};
	}
}

private enum Palette {
	Red;
	Mix(r:Int, g:Int);
}

private enum BoxE {
	Wrap(s:String);
}

private enum ExprE {
	Num(n:Int);
	Sum(a:ExprE, b:ExprE);
}

class Main {
	static var pal = Palette;

	static function takeMaybe(v:Maybe<Int>):Maybe<Int> return v;

	static function eval(e:ExprE):Int {
		return switch (e) {
			case Num(n): n;
			case Sum(a, b): eval(a) + eval(b);
		};
	}

	static function main() {
		var a:FirstE = Pair(1);
		var b = Pair("hi");
		var c:FirstE = Tag;
		var d = Tag;
		var sA = switch (a) {
			case Pair(n): "f1:" + n;
			case Tag: "f1:tag";
		};
		var sB = switch (b) {
			case Pair(s): "f2:" + s;
			case Tag: "f2:tag";
		};
		var sC = switch (c) {
			case Pair(n): "f1:" + n;
			case Tag: "f1:tag";
		};
		var sD = switch (d) {
			case Pair(s): "f2:" + s;
			case Tag: "f2:tag";
		};
		var m1 = takeMaybe(Some(42));
		var m2 = takeMaybe(None);
		var p1 = switch (pal.Red) {
			case Red: "red";
			case Mix(r, g): r + ":" + g;
		};
		var p2 = switch (pal.Mix(3, 4)) {
			case Red: "red";
			case Mix(r, g): r + ":" + g;
		};
		var list = new List();
		list.push("ok");
		var mapped = switch (list.map(Wrap).first()) {
			case Wrap(s): s;
			case _: "bad";
		};
		inline function combine(fn, x, y) return eval(fn(x, y));
		var sumVal = combine(Sum, Num(3), Num(4));
		var sumVal2 = combine(Sum, Num(1), Num(2));
		var mk = ExprE.Num;
		var numVal = eval(mk(9));
		var mkOpt = Option.Some;
		var optVal = switch (mkOpt(5)) {
			case Some(v): v;
			case None: 0;
		};
		Sys.println(sA + "|" + sB + "|" + sC + "|" + sD + "|" + m1.unwrapOr(0) + "|" + m2.unwrapOr(99) + "|" + p1 + "|" + p2 + "|" + mapped + "|"
			+ sumVal + "|" + sumVal2 + "|" + numVal + "|" + optVal);
	}
}
';
		assertJsRuntime(source, "f1:1|f2:hi|f1:tag|f2:tag|42|99|red|3:4|ok|7|3|9|5\n");

		// Negative: instance `var pal = Palette` cannot be accessed as an enum alias inside a static method.
		assertRejected("instance enum alias rejected in static context", '
private enum Palette {
	Red;
}
class Main {
	var pal = Palette;
	static function main() {
		var p:Palette = pal.Red;
		Sys.println(p);
	}
}
', ["Cannot access", "has no field", "Unknown", "unknown ->"]);

		// Negative: explicitly typed `Enum<Palette>` erases constructor access.
		assertRejected("erased Enum<Palette> rejects direct constructor field access", '
private enum Palette {
	Red;
}
class Main {
	static var pal:Enum<Palette> = Palette;
	static function main() {
		var p:Palette = pal.Red;
		Sys.println(p);
	}
}
', ["has no field", "Unknown field", "should be", "unknown ->"]);
	}

	static function testClassMethodAndStaticClassStructuralSatisfaction():Void {
		final source = '
private class Greeter {
	public final name:String;
	public function new(name:String) this.name = name;
	public function greet():String return "hello:" + name;
}

private class MathBox {
	public static var base:Int = 10;
	public static function add(a:Int, b:Int):Int return a + b;
}

private typedef ApiStruct = {
	var base:Int;
	function add(x:Int, y:Int):Int;
}

class Main {
	static function callApi(api:ApiStruct):Int return api.add(api.base, 5);

	static function main() {
		var g1:{var greet(default, never):() -> String;} = new Greeter("a");
		var g2:{var greet(default, null):() -> String;} = new Greeter("b");
		var api:ApiStruct = MathBox;
		var alias = MathBox;
		var api2:ApiStruct = alias;
		var fn:(ApiStruct) -> Int = callApi;
		Sys.println(g1.greet() + "|" + g2.greet() + "|" + api.add(2, 3) + "|" + callApi(MathBox) + "|" + callApi(api2) + "|" + fn(MathBox));
	}
}
';
		assertJsRuntime(source, "hello:a|hello:b|5|15|15|15\n");

		// Negative 1: class method must NOT satisfy mutable structural function field.
		assertRejected("class method rejected for mutable structural function field", '
private class Greeter {
	public function new() {}
	public function greet():String return "hi";
}
class Main {
	static function main() {
		var g:{var greet:() -> String;} = new Greeter();
		Sys.println(g.greet());
	}
}
', ["class value does not satisfy its structural type"]);

		// Negative 2: class method must NOT satisfy `final` structural function field (upstream Haxe 4.3.7).
		assertRejected("class method rejected for final structural function field", '
private class Greeter {
	public function new() {}
	public function greet():String return "hi";
}
class Main {
	static function main() {
		var g:{final greet:() -> String;} = new Greeter();
		Sys.println(g.greet());
	}
}
', ["class value does not satisfy its structural type"]);

		// Negative 3: erased `Class<MathBox>` must NOT satisfy structural record in assignment or call.
		assertRejected("erased Class<MathBox> rejected for structural assignment", '
private class MathBox {
	public static function add(a:Int, b:Int):Int return a + b;
}
private typedef Api = {
	function add(x:Int, y:Int):Int;
}
class Main {
	static function main() {
		var c:Class<MathBox> = MathBox;
		var api:Api = c;
		Sys.println(api.add(1, 2));
	}
}
', ["class value does not satisfy its structural type"]);

		assertRejected("erased Class<MathBox> rejected for structural call argument", '
private class MathBox {
	public static function add(a:Int, b:Int):Int return a + b;
}
private typedef Api = {
	function add(x:Int, y:Int):Int;
}
class Main {
	static function callApi(api:Api):Int return api.add(1, 2);
	static function main() {
		var c:Class<MathBox> = MathBox;
		Sys.println(callApi(c));
	}
}
', ["No compatible method signature", "class value does not satisfy"]);

		// Negative 4: erased `Class<MathBox>` rejected in function-value call `fn(c)` and constructor `new UsesApi(c)`.
		assertRejected("erased Class<MathBox> rejected for structural function-value call", '
private class MathBox {
	public static function add(a:Int, b:Int):Int return a + b;
}
private typedef Api = {
	function add(x:Int, y:Int):Int;
}
class Main {
	static function callApi(api:Api):Int return api.add(1, 2);
	static function main() {
		var fn:(Api) -> Int = callApi;
		var c:Class<MathBox> = MathBox;
		Sys.println(fn(c));
	}
}
',
			["class value does not satisfy", "Call argument compatibility", "Incompatible"]);

		// Negative 4b: erased `Class<MathBox>` must not be admitted by `TypedConstructorSelection.select` (`new UsesApi(c)`).
		final ctorMod = typeMain('
private class MathBox {
	public static function add(a:Int, b:Int):Int return a + b;
}
private typedef Api = {
	function add(x:Int, y:Int):Int;
}
private class UsesApi {
	public function new(api:Api) {}
}
class Main {
	static function main() {
		var c:Class<MathBox> = MathBox;
		var u = new UsesApi(c);
		Sys.println(u);
	}
}
');
		for (cls in ctorMod.getTypedClasses())
			for (fn in cls.getFunctions()) {
				function checkExpr(e:TypedExpr):Void {
					if (e.getTag() == NewValue && e.getConstructorApplication() != null)
						throw "erased Class<MathBox> was admitted by TypedConstructorSelection";
					for (child in e.getExpressions())
						checkExpr(child);
				}
				function checkStmt(s:TypedStmt):Void {
					for (e in s.getExpressions())
						checkExpr(e);
					for (child in s.getStatements())
						checkStmt(child);
				}
				for (stmt in fn.getBody().getStatements())
					checkStmt(stmt);
			}
	}

	static function main():Void {
		testUsingInheritanceStaticReceiversAndFunctionFields();
		Sys.println("PASS: @:using inheritance, static receivers, and function fields");
		testEnumConstructorShadowingContextualFromAndFirstClassValues();
		Sys.println("PASS: enum shadowing, contextual abstract from, Enum<T> alias, and first-class constructors");
		testClassMethodAndStaticClassStructuralSatisfaction();
		Sys.println("PASS: class method and static class structural satisfaction");
		Sys.println("STAGE3_UNIT_TYPING_SLICE10:PASS");
	}
}
