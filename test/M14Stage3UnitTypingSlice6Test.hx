/**
	TDD regressions for Stage3 typer slice 6 (haxe_ocaml-9sj5p.9.6):
	1. Representation-preserving abstract header conversions (`from`/`to`) between abstracts
	   sharing the same underlying storage type (`Array<A1>` -> `Array<A2>` where `A1(Int)` and
	   `A2(Int) from A1`, plus `to` chains and `Dynamic` backing/target) preserve container type
	   parameter variance while rejecting `@:from` methods, reverse un-declared conversions, and
	   mismatched underlying storage types (`Int` vs `Float`).
	2. Nullable overload specificity for basic unboxed value types (`Null<Int>` vs `Int`,
	   `Null<Float>` vs `Float`) prefers exact nullability matches over boxing/unboxing
	   mismatches while keeping `Null<String>` vs `String`, `Int` vs `Null<Float>`, and
	   `Float` vs `Null<Int>` ties ambiguous, matching upstream Haxe 4.3.7.
**/
class M14Stage3UnitTypingSlice6Test {
	static function typeMain(source:String, path:String = "Main.hx"):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: "."});
	}

	static function assertJsRuntime(source:String, expected:String):Void {
		final typed = typeMain(source);
		JsRuntimeFixture.assertRuntime(typed, "Main", expected);
	}

	static function assertRejected(label:String, source:String, expectedSubstring:String):Void {
		try {
			typeMain(source);
		} catch (e:haxe.Exception) {
			if (e.message.indexOf(expectedSubstring) >= 0)
				return;
			throw label + ": wrong error: " + e.message;
		}
		throw label + ": expected rejection containing '" + expectedSubstring + "'";
	}

	static function testAbstractTypeParameterVariance():Void {
		final source = '
abstract NumA(Int) from Int to Int {
	public inline function new(v:Int) this = v;
}
abstract NumB(Int) from NumA {
	public inline function new(v:Int) this = v;
	public inline function get():Int return this;
}
abstract NumC(Int) to NumA {
	public inline function new(v:Int) this = v;
}
abstract DynBox(Dynamic) from Int {
	public inline function new(v:Dynamic) this = v;
}
abstract ToDyn(Int) to Dynamic {
	public inline function new(v:Int) this = v;
}
class Box<T> {
	public var value:T;
	public function new(v:T) this.value = v;
}
class Main {
	static function main() {
		var a:Array<NumA> = [1, 2, 3];
		var b:Array<NumB> = a;
		var c:Array<NumC> = [new NumC(7)];
		var aFromC:Array<NumA> = c;
		var ints:Array<Int> = a;
		var backA:Array<NumA> = ints;
		var dynBoxes:Array<DynBox> = ints;
		var toDyns:Array<ToDyn> = [new ToDyn(9)];
		var dyns:Array<Dynamic> = toDyns;
		var boxA:Box<NumA> = new Box(new NumA(5));
		var boxB:Box<NumB> = boxA;
		Sys.println(b.length + "|" + b[1].get() + "|" + aFromC.length + "|" + backA.length + "|" + dynBoxes.length + "|" + dyns.length + "|" + boxB.value.get());
	}
}
';
		typeMain(source);
		assertJsRuntime(source, "3|2|1|3|3|1|5\n");

		// Negative 1: executable `@:from` method is NOT a representation-preserving header conversion.
		assertRejected("@:from method rejected in Array<T>", '
abstract NumA(Int) from Int to Int { public inline function new(v:Int) this = v; }
abstract NumMethod(Int) {
	public inline function new(v:Int) this = v;
	@:from static public function fromA(v:NumA):NumMethod return new NumMethod(v);
}
class Main {
	static function main() {
		var a:Array<NumA> = [1];
		var m:Array<NumMethod> = a;
	}
}
', "not compatible");

		// Negative 2: missing reverse `to` conversion stays rejected.
		assertRejected("missing reverse conversion rejected in Array<T>", '
abstract NumA(Int) from Int to Int { public inline function new(v:Int) this = v; }
abstract NumB(Int) from NumA { public inline function new(v:Int) this = v; }
class Main {
	static function main() {
		var b:Array<NumB> = [new NumB(1)];
		var a:Array<NumA> = b;
	}
}
', "not compatible");

		// Negative 3: mismatched underlying storage (`Float` vs `Int`) stays rejected.
		assertRejected("mismatched underlying Float vs Int rejected in Array<T>", '
abstract NumA(Int) from Int to Int { public inline function new(v:Int) this = v; }
abstract FloatFromA(Float) from NumA { public inline function new(v:Float) this = v; }
class Main {
	static function main() {
		var a:Array<NumA> = [1];
		var f:Array<FloatFromA> = a;
	}
}
', "not compatible");

		// Negative 4: `abstract A(Int) to Float` does not make `Array<A>` compatible with `Array<Float>`.
		assertRejected("Int-backed abstract to Float rejected in Array<T>", '
abstract IntToFloat(Int) to Float { public inline function new(v:Int) this = v; }
class Main {
	static function main() {
		var a:Array<IntToFloat> = [new IntToFloat(1)];
		var f:Array<Float> = a;
	}
}
', "not compatible");

		// Negative 5: executable `@:from` method is also rejected inside `Array<Void -> T>`,
		// bounded type parameters (`<T:NumA>`), and generic abstract views (`Array<Lazy<T>>`).
		assertRejected("@:from method rejected inside Array<Void -> T>", '
abstract NumA(Int) from Int to Int { public inline function new(v:Int) this = v; }
abstract NumMethod(Int) {
	public inline function new(v:Int) this = v;
	@:from static public function fromA(v:NumA):NumMethod return new NumMethod(v);
}
class Main {
	static function main() {
		var a:Array<Void->NumA> = [];
		var m:Array<Void->NumMethod> = a;
	}
}
', "not compatible");

		assertRejected("@:from method rejected via type parameter bound inside Array<T>", '
abstract NumA(Int) from Int to Int { public inline function new(v:Int) this = v; }
abstract NumMethod(Int) {
	public inline function new(v:Int) this = v;
	@:from static public function fromA(v:NumA):NumMethod return new NumMethod(v);
}
class Main {
	static function take(m:Array<NumMethod>):Void {}
	static function check<T:NumA>(x:Array<T>) {
		take(x);
	}
	static function main() {}
}
', "No compatible method signature");

		assertRejected("@:from method rejected via generic abstract view inside Array<Lazy<T>>", '
abstract Lazy<T>(T) {
	public inline function new(v:T) this = v;
	@:from static public function ofConst<A>(c:A):Lazy<A> return new Lazy(c);
}
class Main {
	static function take<T>(a:Array<Lazy<T>>):Int return a.length;
	static function main() {
		var ints:Array<Int> = [1];
		take(ints);
	}
}
', "No compatible method signature");

		// Authored `@:to` method targeting `Dynamic` MUST still run on both local init and call args
		// even when the abstract header also declares `to Dynamic` (matches upstream Haxe 4.3.7).
		final toDynMethodSrc = '
abstract ToDynMethod(Int) to Dynamic {
	public inline function new(v:Int) this = v;
	@:to public function custom():Dynamic return "CUSTOM:" + this;
}
class Main {
	static function take(d:Dynamic):String return Std.string(d);
	static function main() {
		var x = new ToDynMethod(7);
		var d:Dynamic = x;
		Sys.println(Std.string(d) + "|" + take(x));
	}
}
';
		assertJsRuntime(toDynMethodSrc, "CUSTOM:7|CUSTOM:7\n");
	}

	static function testNullableOverloadSpecificity():Void {
		final source = '
private class Prim {
	overload public static function pick(v:Dynamic):String return "Dynamic";
	overload public static function pick(v:Dynamic, ?n:Dynamic):Array<String> return ["Dynamic,?"];
	overload public static function pick(v:Null<Float>, ?n:String):Float return 1.5;
	overload public static function pick(v:Float, ?n:Dynamic):Array<Float> return [1.5];
	overload public static function pick(v:Float):Bool return false;
	overload public static function pick(v:Int):Int return 1;
	overload public static function pick(v:Int, ?n:Dynamic):Array<Int> return [1];
	overload public static function pick(v:Null<Int>, ?n:haxe.io.Bytes):Null<Int> return 2;
}
class Main {
	static function main() {
		var r1:Int = Prim.pick(1);
		var r2:Bool = Prim.pick(1.0);
		var ni:Null<Int> = null;
		var r3:Null<Int> = Prim.pick(ni, null);
		var nf:Null<Float> = null;
		var r4:Float = Prim.pick(nf, null);
		var dyn:Dynamic = null;
		var r5:String = Prim.pick(dyn);
		var r6:Array<Int> = Prim.pick(1, null);
		Sys.println(r1 + "|" + r2 + "|" + r3 + "|" + r4 + "|" + r5 + "|" + r6.length);
	}
}
';
		typeMain(source);

		// Reference types (`Null<String>` vs `String`) stay ambiguous, matching upstream Haxe 4.3.7.
		assertRejected("Null<String> vs String stays ambiguous for Null<String>", '
extern class E {
	public function new();
	overload public function f(x:Null<String>, ?a:Int):Int;
	overload public function f(x:String, ?b:Bool):String;
}
class Main {
	static function main() {
		var e = new E();
		var ns:Null<String> = null;
		e.f(ns, null);
	}
}
', "Ambiguous overload");

		assertRejected("Null<String> vs String stays ambiguous for String", '
extern class E {
	public function new();
	overload public function f(x:Null<String>, ?a:Int):Int;
	overload public function f(x:String, ?b:Bool):String;
}
class Main {
	static function main() {
		var e = new E();
		e.f("hi", null);
	}
}
', "Ambiguous overload");

		// `Int` vs `Null<Float>` for `Null<Int>` stays ambiguous (both score 2).
		assertRejected("Int vs Null<Float> stays ambiguous for Null<Int>", '
extern class E {
	public function new();
	overload public function f(x:Int):Int;
	overload public function f(x:Null<Float>):String;
}
class Main {
	static function main() {
		var e = new E();
		var ni:Null<Int> = 1;
		e.f(ni);
	}
}
', "Ambiguous overload");

		// `Float` vs `Null<Int>` for `Int` stays ambiguous (both score 2).
		assertRejected("Float vs Null<Int> stays ambiguous for Int", '
extern class E {
	public function new();
	overload public function f(x:Float):Int;
	overload public function f(x:Null<Int>):String;
}
class Main {
	static function main() {
		var e = new E();
		e.f(1);
	}
}
', "Ambiguous overload");

		// `Null<Int>` against `Int` (1 step: unbox) vs `Float` (2 steps: unbox + widen) selects `Int`.
		typeMain('
extern class E {
	public function new();
	overload public function f(x:Int):Int;
	overload public function f(x:Float):String;
}
class Main {
	static function main() {
		var e = new E();
		var ni:Null<Int> = 1;
		var x:Int = e.f(ni);
		Sys.println(x);
	}
}
');

		// Exact container overloads strictly beat widened, nullable, abstract-converted,
		// nested, and multi-parameter container overloads.
		typeMain('
abstract NumA(Int) from Int to Int { public inline function new(v:Int) this = v; }
abstract NumB(Int) from NumA { public inline function new(v:Int) this = v; }
typedef NInt = Null<Int>;
extern class ContainerOverloads {
	public function new();
	overload public function arrNum(a:Array<Int>):Int;
	overload public function arrNum(a:Array<Float>):String;
	overload public function arrAbs(a:Array<NumA>):Int;
	overload public function arrAbs(a:Array<NumB>):String;
	overload public function arrNull(a:Array<Int>):Int;
	overload public function arrNull(a:Array<Null<Int>>):String;
	overload public function nested(a:Array<Array<NumA>>):Int;
	overload public function nested(a:Array<Array<NumB>>):String;
	overload public function pair(m:Map<NumA, NumA>):Int;
	overload public function pair(m:Map<NumB, NumB>):String;
	overload public function mapNum(m:Map<Int, Int>):Int;
	overload public function mapNum(m:Map<Float, Float>):String;
	overload public function nullAlias(x:NInt):Int;
	overload public function nullAlias(x:Int):String;
	overload public function nullBool(x:Bool):Int;
	overload public function nullBool(x:Dynamic):String;
	overload public function floatNull(x:Null<Float>):Int;
	overload public function floatNull(x:Int):String;
}
class Main {
	static function main() {
		var c = new ContainerOverloads();
		var ai:Array<Int> = [1];
		var r1:Int = c.arrNum(ai);
		var aa:Array<NumA> = [1];
		var r2:Int = c.arrAbs(aa);
		var r3:Int = c.arrNull(ai);
		var na:Array<Array<NumA>> = [[1]];
		var r4:Int = c.nested(na);
		var ma:Map<NumA, NumA> = new Map();
		var r5:Int = c.pair(ma);
		var mi:Map<Int, Int> = new Map();
		var r6:Int = c.mapNum(mi);
		var ni:NInt = 1;
		var r7:Int = c.nullAlias(ni);
		var r8:String = c.nullAlias(1);
		var nb:Null<Bool> = true;
		var r9:Int = c.nullBool(nb);
		var r10:Int = c.floatNull(1.5);
		Sys.println(r1 + "|" + r2 + "|" + r3 + "|" + r4 + "|" + r5 + "|" + r6 + "|" + r7 + "|" + r8 + "|" + r9 + "|" + r10);
	}
}
');
	}

	static function main():Void {
		testAbstractTypeParameterVariance();
		Sys.println("PASS: abstract type-parameter variance");
		testNullableOverloadSpecificity();
		Sys.println("PASS: nullable overload specificity");
		Sys.println("STAGE3_UNIT_TYPING_SLICE6:PASS");
	}
}
