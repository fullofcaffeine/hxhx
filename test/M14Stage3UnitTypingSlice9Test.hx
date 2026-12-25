/**
	TDD regressions for Stage3 typer slice 9 (haxe_ocaml-9sj5p.9.9):
	1. Class-level `@:arrayAccess` forwarding on generic abstracts (`@:arrayAccess abstract MyVec<T>(Array<T>)`).
	2. `@:op(a in b)` binary operator and inferred (omitted) return types on explicit binary & unary `@:op` declarations
	   (including abstracts declared below their callers and `@:commutative`).
	3. Generic abstract binary & unary operators (enclosing abstract type parameters and method-level generic
	   type parameters with bounds, plus duplicate-binding mismatch rejection).
	4. `Int -> Float` widening and structural assignment into unique abstract `from` declarations on binary `@:op`.
	5. `to UInt` primitive numeric view for unary `-`/`~` and binary arithmetic (while rejecting arbitrary 2-hop abstracts).
	6. Getter-only `@:arrayAccess` value with `@:op(A++)` (`e[2]++` invokes `@:op(A++)` on read value when no indexed setter exists,
	   while getter-only `@:arrayAccess` returning `Int` still rejects `e[2]++`).
**/
class M14Stage3UnitTypingSlice9Test {
	static function typeMain(source:String, path:String = "Main.hx"):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: "."});
	}

	static function assertJsRuntime(source:String, expected:String):Void {
		final program = M14Stage3RuntimeFixture.prepareProgram({source: source, path: "Main.hx", root: "."});
		final main = program.filter(m -> m.getSourceOrigin().sourceModulePath == "Main")[0];
		JsRuntimeFixture.assertRuntime(main, "Main", expected);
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

	static function testClassLevelArrayAccess():Void {
		final source = '
@:arrayAccess
private abstract VecWrap<T>(Array<T>) from Array<T> {
	public inline function new(a:Array<T>) this = a;
}
class Main {
	static function takeInt(n:Int):Int return n;
	static function main() {
		var v:VecWrap<Int> = [10, 20, 30];
		v[1] = 25;
		Sys.println(takeInt(v[0]) + "|" + takeInt(v[1]) + "|" + takeInt(v[2]));
	}
}
';
		assertJsRuntime(source, "10|25|30\n");

		// Negative: without class-level `@:arrayAccess` or `to Array<T>`, array access stays rejected.
		assertRejected("abstract without @:arrayAccess rejects indexing", '
private abstract PlainVec<T>(Array<T>) from Array<T> {}
class Main {
	static function main() {
		var v:PlainVec<Int> = [1, 2];
		Sys.println(v[0]);
	}
}
', ["Array access is not allowed"]);
	}

	static function testInOperatorAndInferredOpReturnTypes():Void {
		final source = '
private abstract Clamped(Float) to Float {
	public inline function new(v:Float) this = v;
	@:from public static inline function fromFloat(v:Float) return new Clamped(v);
	@:op(A * B) @:commutative public static inline function mulF(l:Clamped, r:Float) return (l : Float) * r;
}

private abstract WordSet(String) from String {
	inline function raw() return this;
	@:op(a in b) inline static function contains(a:WordSet, b:WordSet) return b.raw().indexOf(a.raw()) >= 0;
}

class Main {
	static function takeFloat(v:Float):Float return v;
	static function takeBool(b:Bool):Bool return b;
	static function takeInt(n:Int):Int return n;
	static function main() {
		var c:Clamped = 0.5;
		var factor:Float = 10.0;
		var s:WordSet = "hello";
		var box = {sig: new LaterSignal(9)};
		Sys.println(takeFloat(factor * c) + "|" + takeBool("ell" in s) + "|" + takeBool("xyz" in s) + "|" + takeInt(box.sig -= 4));
	}
}

private abstract LaterSignal(Int) {
	public function new(i:Int) this = i;
	@:op(A -= B)
	public function opSub(i:Int) return this - i;
}
';
		assertJsRuntime(source, "5|true|false|5\n");

		// Negative: non-abstract `in` binary operator is rejected with `Unexpected in`.
		assertRejected("non-abstract in binary operator is rejected", '
class Main {
	static function main() {
		var x = 1 in 2;
		Sys.println(x);
	}
}
', ["Unexpected in"]);

		// Negative: wrong left operand for `@:op(a in b)` is rejected.
		assertRejected("wrong operand for abstract in operator is rejected", '
private abstract WordSet(String) from String {
	@:op(a in b) inline static function contains(a:WordSet, b:WordSet) return true;
}
class Main {
	static function main() {
		var s:WordSet = "hi";
		Sys.println(123 in s);
	}
}
', ["No applicable abstract binary operator"]);
	}

	static function testGenericAbstractOperators():Void {
		final source = '
private abstract Ptr<T>(Int) from Int {
	@:op(A - B)
	public static function diff<T>(lhs:Ptr<T>, rhs:Ptr<T>):Ptr<T> {
		return lhs.val() - rhs.val();
	}
	public inline function val():Int return this;
}

private typedef Tagged<T, C> = {item:T, items:C, tag:String};
@:forward
private abstract TaggedView<T, C:Iterable<T>>(Tagged<T, C>) from Tagged<T, C> {
	@:op(a < b)
	public static inline function less<U, D:Iterable<U>>(a:TaggedView<U, D>, b:TaggedView<U, D>):Bool {
		return a.tag < b.tag;
	}
}

private typedef Handler<T> = T->Void;
private abstract EventHub<T>(Int) from Int {
	@:op(x += y)
	public function add(fn:Handler<T>) return this;
}

private abstract BoxArr<T>(Array<T>) from Array<T> {
	@:op(++A)
	public function pre() return "pre:" + this.length;
}

class Base {}
class Derived extends Base {}

class Main {
	static function takeInt(n:Int):Int return n;
	static function takeBool(b:Bool):Bool return b;
	static function takeStr(s:String):String return s;
	static function main() {
		var p1:Ptr<Int> = 12;
		var p2:Ptr<Int> = 5;
		var t1:TaggedView<Int, Array<Int>> = {item: 1, items: [1], tag: "a"};
		var t2:TaggedView<Int, Array<Int>> = {item: 2, items: [2], tag: "b"};
		var hub:EventHub<Derived> = 1;
		var fn:Handler<Base> = _ -> {};
		hub += fn;
		var ba:BoxArr<Int> = [10, 20];
		Sys.println(takeInt((p1 - p2).val()) + "|" + takeBool(t1 < t2) + "|" + takeStr(++ba));
	}
}
';
		assertJsRuntime(source, "7|true|pre:2\n");

		// Negative 1: duplicate method type-parameter binding mismatch (`Ptr<Int> - Ptr<String>`).
		assertRejected("generic abstract binary op rejects conflicting type-parameter bindings", '
private abstract Ptr<T>(Int) from Int {
	@:op(A - B)
	public static function diff<T>(lhs:Ptr<T>, rhs:Ptr<T>):Ptr<T> return lhs;
}
class Main {
	static function main() {
		var a:Ptr<Int> = 1;
		var b:Ptr<String> = 2;
		var c = a - b;
		Sys.println(c);
	}
}
', ["No applicable abstract binary operator"]);

		// Negative 2: method type-parameter constraint failure (`D:Iterable<U>` violated by `Int`).
		assertRejected("generic abstract binary op enforces substituted parameter bounds", '
private abstract PairView<T, C>(Int) from Int {
	@:op(a < b)
	public static function less<U, D:Iterable<U>>(a:PairView<U, D>, b:PairView<U, D>):Bool return true;
}
class Main {
	static function main() {
		var a:PairView<Int, Int> = 1;
		var b:PairView<Int, Int> = 2;
		Sys.println(a < b);
	}
}
', ["No applicable abstract binary operator"]);

		// Negative 3: non-commutative instance `@:op(A + B) function add(x:T)` must not bind `T` from RHS `Foo<Int>` in `1 + foo`.
		assertRejected("non-commutative instance op does not bind owner T from non-owner parameter position", '
private abstract Foo<T>(Int) from Int {
	@:op(A + B)
	public function add(x:T):Foo<T> return this;
}
class Main {
	static function main() {
		var foo:Foo<Int> = 1;
		var c = 1 + foo;
		Sys.println(c);
	}
}
', ["No applicable abstract binary operator"]);
	}

	static function testWideningAndStructuralOpConversions():Void {
		final source = '
private abstract Meters(Float) from Float {
	@:op(A + B) static function add(lhs:Meters, rhs:Meters):Meters return lhs.raw() + rhs.raw();
	public inline function raw():Float return this;
}

private typedef NumRec = {
	final i:Int;
}
private abstract RecBox(NumRec) from NumRec {
	@:op(A > B) function gt(other:RecBox) return this.i > other.raw();
	public inline function raw():Int return this.i;
}

class Main {
	static function main() {
		var acc:Meters = 0.0;
		acc += 10;
		acc += 5;
		var b:RecBox = {i: 4};
		Sys.println(acc.raw() + "|" + (b > {i: 2}) + "|" + (b > {i: 9}));
	}
}
';
		assertJsRuntime(source, "15|true|false\n");

		// Negative: `Null<Int>` must not widen into non-null `from Float` on `Meters`.
		assertRejected("Null<Int> does not widen into non-null abstract from Float", '
private abstract Meters(Float) from Float {
	@:op(A + B) static function add(lhs:Meters, rhs:Meters):Meters return lhs;
}
class Main {
	static function main() {
		var m:Meters = 0.0;
		var n:Null<Int> = 5;
		Sys.println(m + n);
	}
}
', ["No applicable abstract binary operator"]);
	}

	static function testUIntPrimitiveView():Void {
		final source = '
enum abstract UIntCode(UInt) from UInt to UInt {
	var Neg = -1;
}
enum abstract FloatCode(Float) to Float {
	var Whole = 1;
	var NegFloat = -1.0;
}
enum abstract UIntSeq(UInt) to UInt {
	var First;
	var Second;
}
class Main {
	static function takeInt(n:Int):Int return n;
	static function takeUInt(n:UInt):UInt return n;
	static function takeFloat(v:Float):Float return v;
	static function main() {
		Sys.println(takeInt(-Neg) + "|" + takeInt(1 - Neg) + "|" + takeFloat(FloatCode.Whole) + "|" + takeFloat(FloatCode.NegFloat) + "|"
			+ takeUInt(UIntSeq.First) + "|" + takeUInt(UIntSeq.Second));
	}
}
';
		assertJsRuntime(source, "1|2|1|-1|0|1\n");

		// Negative: arbitrary 2-hop abstract (`B(A) to A` where `A(Int) to Int`) must stay rejected for `-b`.
		assertRejected("arbitrary 2-hop abstract unary negation stays rejected", '
abstract A(Int) from Int to Int {}
abstract B(A) from A to A {}
class Main {
	static function main() {
		var a:A = 5;
		var b:B = a;
		Sys.println(-b);
	}
}
', ["No applicable abstract unary operator", "should be Int"]);

		// Negative: non-representation-preserving `abstract Weird(Float) to UInt` must not bypass lowering.
		assertRejected("non-preserving Float-backed to UInt abstract rejects unary negation", '
abstract Weird(Float) from Float to UInt {}
class Main {
	static function main() {
		var w:Weird = 1.5;
		Sys.println(-w);
	}
}
', ["No applicable abstract unary operator", "should be Int"]);

		// Negative: nullable `abstract NU(Null<UInt>) to Null<UInt>` must not certify non-null Int view.
		assertRejected("nullable Null<UInt>-backed abstract rejects unary negation", '
abstract NU(Null<UInt>) from Null<UInt> to Null<UInt> {}
class Main {
	static function main() {
		var n:NU = 1;
		Sys.println(-n);
	}
}
', ["No applicable abstract unary operator", "should be Int"]);
	}

	static function testGetterOnlyIndexedUnaryOp():Void {
		final source = '
private abstract Counter(Int) from Int to Int {
	@:arrayAccess public function getAt(k:Int):Counter return this + k;
	@:op(A++) public function bump():Counter return this + 1;
}
class Main {
	static function takeInt(n:Int):Int return n;
	static function main() {
		var c:Counter = 1;
		Sys.println(takeInt(c[2]++) + "|" + takeInt((c[3])++));
	}
}
';
		assertJsRuntime(source, "4|5\n");

		// Negative: getter-only `@:arrayAccess` returning `Int` (no `@:op(A++)`) must still reject `c[2]++`.
		assertRejected("getter-only @:arrayAccess returning Int rejects postfix ++", '
private abstract IntLookup(Int) from Int {
	@:arrayAccess public function getAt(k:Int):Int return this + k;
}
class Main {
	static function main() {
		var c:IntLookup = 1;
		Sys.println(c[2]++);
	}
}
', ["No compatible declared indexed setter", "Invalid assign"]);

		// Negative: parenthesized nullable abstract `(nc)++` must keep `"Invalid assign"`.
		assertRejected("parenthesized Null<Counter> keeps Invalid assign", '
private abstract Counter(Int) from Int to Int {
	@:op(A++) public function bump():Counter return this + 1;
}
class Main {
	static function main() {
		var nc:Null<Counter> = 1;
		Sys.println((nc)++);
	}
}
', ["Invalid assign"]);

		// Negative: getter-only `@:arrayAccess` returning an abstract with `inline @:op(A++)` stays rejected (unlowerable place).
		assertRejected("getter-only @:arrayAccess returning inline @:op(A++) stays rejected", '
private abstract InlineCounter(Int) from Int to Int {
	@:arrayAccess public function getAt(k:Int):InlineCounter return this + k;
	@:op(A++) public inline function bump():InlineCounter return ++this;
}
class Main {
	static function main() {
		var c:InlineCounter = 1;
		Sys.println(c[2]++);
	}
}
', ["No compatible declared indexed setter", "Invalid assign"]);
	}

	static function main():Void {
		testClassLevelArrayAccess();
		Sys.println("PASS: class-level @:arrayAccess");
		testInOperatorAndInferredOpReturnTypes();
		Sys.println("PASS: in operator and inferred @:op return types");
		testGenericAbstractOperators();
		Sys.println("PASS: generic abstract operators");
		testWideningAndStructuralOpConversions();
		Sys.println("PASS: widening and structural @:op conversions");
		testUIntPrimitiveView();
		Sys.println("PASS: UInt primitive numeric view");
		testGetterOnlyIndexedUnaryOp();
		Sys.println("PASS: getter-only indexed unary @:op");
		Sys.println("STAGE3_UNIT_TYPING_SLICE9:PASS");
	}
}
