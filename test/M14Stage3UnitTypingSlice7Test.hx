/**
	TDD regressions for Stage3 typer slice 7 (haxe_ocaml-9sj5p.9.7):
	1. Generic ancestor compatibility during call-argument publication
	   (`LeafNode<Int, Bool, SubNode<Dynamic, Dynamic>>` passed to a parameter expecting
	   `SubNode<Dynamic, Dynamic>`, where the ancestor view `SubNode<Bool, SubNode<Dynamic, Dynamic>>`
	   assigns to `SubNode<Dynamic, Dynamic>`), while rejecting `Dynamic` source args into
	   concrete superclass type parameters (`SubBox<Int, Dynamic, Dynamic>` -> `BaseBox<Int, String>`).
	2. Representation-preserving abstract container variance during inference and call-argument
	   publication (`Array<NumA>` -> `Array<NumB>`, nested `Array<Array<NumA>>`, `ChildHolder<NumA>`
	   -> `Holder<NumB>`, typedef aliases, nullable elements, `Pair<NumA, Int>` -> `Pair<NumB, Dynamic>`,
	   and direct variable assignment), while keeping executable `@:from` methods, `@:coreType`
	   abstracts, mismatched underlying storage, `Dynamic`/`Null<Dynamic>` source arguments, and
	   numeric widening (`Array<Int>` -> `Array<Float>`) rejected.
**/
class M14Stage3UnitTypingSlice7Test {
	static function typeMain(source:String, path:String = "Main.hx"):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: "."});
	}

	static function assertJsRuntime(source:String, expected:String):Void {
		final typed = typeMain(source);
		JsRuntimeFixture.assertRuntime(typed, "Main", expected);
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

	static function testGenericAncestorCallArgument():Void {
		final source = '
private class BaseNode {
	public function new() {}
}
private class MidNode<T> extends BaseNode {
	public function new() super();
	overload public function handle(t:T):T return t;
	overload public function handle(s:String):Int return s.length;
}
private class SubNode<A, T:BaseNode> extends MidNode<T> {
	public function new() super();
	overload override public function handle(t:T):T return t;
}
private class LeafNode<X, Y, Z:MidNode<Dynamic>> extends SubNode<Y, Z> {
	public function new() super();
}
typedef LeafAlias = LeafNode<Int, Bool, SubNode<Dynamic, Dynamic>>;
class Main {
	static function takeSub(node:SubNode<Dynamic, Dynamic>):Bool return node != null;
	static function main() {
		var leaf:LeafNode<Int, Bool, SubNode<Dynamic, Dynamic>> = new LeafNode();
		var leafAlias:LeafAlias = leaf;
		var same = leaf.handle(leaf);
		var ok = takeSub(leaf);
		var okAlias = takeSub(leafAlias);
		Sys.println((same != null) + "|" + ok + "|" + okAlias);
	}
}
';
		typeMain(source);

		// Non-overloaded JS runtime verification of generic ancestor -> Dynamic-arg superclass call.
		final runtimeSource = '
class BaseBox<A, B> {
	public var label:String;
	public function new(l:String) this.label = l;
}
class SubBox<X, Y, Z> extends BaseBox<Y, Z> {
	public function new(l:String) super(l);
}
class Main {
	static function readLabel(b:BaseBox<Dynamic, Dynamic>):String return b.label;
	static function main() {
		var s:SubBox<Int, Bool, BaseBox<Dynamic, Dynamic>> = new SubBox("ok");
		Sys.println(readLabel(s));
	}
}
';
		assertJsRuntime(runtimeSource, "ok\n");

		// Negative: Dynamic ancestor type arguments must not satisfy concrete superclass parameters.
		assertRejected("SubBox<Int, Dynamic, Dynamic> to BaseBox<Int, String> rejected", '
class BaseBox<A, B> {
	public function new() {}
}
class SubBox<X, Y, Z> extends BaseBox<Y, Z> {
	public function new() super();
}
class Main {
	static function take(b:BaseBox<Int, String>):Bool return b != null;
	static function main() {
		var s:SubBox<Int, Dynamic, Dynamic> = new SubBox();
		take(s);
	}
}
', ["selected call conversion does not satisfy its retained parameter"]);

		// Negative: Dynamic ancestor type argument must not satisfy anonymous-struct superclass parameter.
		assertRejected("SubBox<Int, Int, Dynamic> to BaseBox<Int, {a:Int}> rejected", '
class BaseBox<A, B> {
	public function new() {}
}
class SubBox<X, Y, Z> extends BaseBox<Y, Z> {
	public function new() super();
}
class Main {
	static function take(b:BaseBox<Int, {a:Int}>):Bool return b != null;
	static function main() {
		var s:SubBox<Int, Int, Dynamic> = new SubBox();
		take(s);
	}
}
', [
			"selected call conversion does not satisfy its retained parameter",
			"is not compatible with"
		]);
	}

	static function testAbstractContainerCallArgument():Void {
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
abstract DynWrap(Dynamic) from Dynamic to Dynamic {
	public inline function new(v:Dynamic) this = v;
}
typedef ArrB = Array<NumB>;
class Holder<T> {
	public var item:T;
	public function new(v:T) this.item = v;
}
class ChildHolder<T> extends Holder<T> {
	public function new(v:T) super(v);
}
class Pair<A, B> {
	public var first:A;
	public var second:B;
	public function new(a:A, b:B) {
		this.first = a;
		this.second = b;
	}
}
class Main {
	static function sumB(xs:Array<NumB>):Int return xs.length + xs[0].get();
	static function takeAlias(xs:ArrB):Int return xs[0].get();
	static function takeNested(xs:Array<Array<NumB>>):Int return xs[0][0].get();
	static function takeA(xs:Array<NumA>):Int return xs.length;
	static function takeHolder(h:Holder<NumB>):Int return h.item.get();
	static function takePair(p:Pair<NumB, Dynamic>):Int return p.first.get();
	static function takeNullElem(xs:Array<Null<NumB>>):Int return xs.length;
	static function takeNonNullElem(xs:Array<NumB>):Int return xs.length;
	static function takeDynWrap(xs:Array<DynWrap>):Int return xs.length;
	static function main() {
		var a:Array<NumA> = [4, 5];
		var assigned:Array<NumB> = a;
		var nested:Array<Array<NumA>> = [[7]];
		var c:Array<NumC> = [new NumC(9)];
		var ch:ChildHolder<NumA> = new ChildHolder(new NumA(6));
		var pair:Pair<NumA, Int> = new Pair(new NumA(8), 3);
		var na:Array<Null<NumA>> = [new NumA(2)];
		var dynArr:Array<Dynamic> = [1, 2, 3];
		var cb:Array<NumB>->Int = sumB;
		Sys.println(sumB(a) + "|" + assigned[1].get() + "|" + takeAlias(a) + "|" + takeNested(nested) + "|" + takeA(c) + "|" + takeHolder(ch) + "|"
			+ takePair(pair) + "|" + takeNullElem(a) + "|" + takeNonNullElem(na) + "|" + takeDynWrap(dynArr) + "|" + cb(a));
	}
}
';
		typeMain(source);
		assertJsRuntime(source, "6|5|4|7|1|6|8|2|1|3|6\n");

		// Negative 1: `@:from` method inside container argument stays rejected on calls.
		assertRejected("@:from method inside Array<T> call argument rejected", '
abstract NumA(Int) from Int to Int { public inline function new(v:Int) this = v; }
abstract NumMethod(Int) {
	public inline function new(v:Int) this = v;
	@:from static public function fromA(v:NumA):NumMethod return new NumMethod(v);
}
class Main {
	static function take(xs:Array<NumMethod>):Int return xs.length;
	static function main() {
		var a:Array<NumA> = [1];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		// Negative 2: mismatched underlying storage (`Float` vs `Int`) stays rejected on calls.
		assertRejected("mismatched underlying storage inside Array<T> call argument rejected", '
abstract NumA(Int) from Int to Int { public inline function new(v:Int) this = v; }
abstract FloatFromA(Float) from NumA { public inline function new(v:Float) this = v; }
class Main {
	static function take(xs:Array<FloatFromA>):Int return xs.length;
	static function main() {
		var a:Array<NumA> = [1];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		// Negative 3: `@:coreType` abstract header conversion inside Array<T> stays rejected.
		assertRejected("@:coreType abstract inside Array<T> call argument rejected", '
@:coreType abstract MyCore from Int {}
class Main {
	static function take(xs:Array<MyCore>):Int return xs.length;
	static function main() {
		var a:Array<Int> = [1];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		// Negative 4: `Array<Int>` passed to `Array<Float>` stays rejected on calls (no numeric widening in containers).
		assertRejected("Array<Int> to Array<Float> call argument rejected", '
class Main {
	static function take(xs:Array<Float>):Int return xs.length;
	static function main() {
		var a:Array<Int> = [1];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		// Negative 5: `Array<Dynamic>` and `Array<Null<Dynamic>>` must not satisfy concrete containers.
		assertRejected("Array<Dynamic> to Array<Int> rejected", '
class Main {
	static function take(xs:Array<Int>):Int return xs.length;
	static function main() {
		var a:Array<Dynamic> = [1];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		assertRejected("Array<Null<Dynamic>> to Array<Null<Int>> rejected", '
class Main {
	static function take(xs:Array<Null<Int>>):Int return xs.length;
	static function main() {
		var a:Array<Null<Dynamic>> = [1];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		// Negative 6: multi-parameter container still rejects Dynamic source alongside valid abstract arg.
		assertRejected("Pair<NumA, Dynamic> to Pair<NumB, Int> rejected", '
abstract NumA(Int) from Int to Int { public inline function new(v:Int) this = v; }
abstract NumB(Int) from NumA { public inline function new(v:Int) this = v; }
class Pair<A, B> { public function new() {} }
class Main {
	static function take(p:Pair<NumB, Int>):Bool return p != null;
	static function main() {
		var p:Pair<NumA, Dynamic> = new Pair();
		take(p);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		// Negative 7: `Array<DynWrap>` (backing Dynamic, `to Dynamic`) must not satisfy `Array<Int>`.
		assertRejected("Array<DynWrap> to Array<Int> rejected", '
abstract DynWrap(Dynamic) from Dynamic to Dynamic { public inline function new(v:Dynamic) this = v; }
class Main {
	static function take(xs:Array<Int>):Int return xs.length;
	static function main() {
		var a:Array<DynWrap> = [1];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		// Negative 8: `Array<Dynamic>` must not satisfy anonymous/typedef-struct container parameters or assignments.
		assertRejected("Array<Dynamic> to Array<{a:Int}> call rejected", '
class Main {
	static function take(xs:Array<{a:Int}>):Int return xs.length;
	static function main() {
		var xs:Array<Dynamic> = [1];
		take(xs);
	}
}
', [
			"is not compatible with",
			"selected call conversion does not satisfy its retained parameter"
		]);

		assertRejected("Array<Dynamic> to Array<TypedefAnon> call rejected", '
typedef S = {a:Int};
class Main {
	static function take(xs:Array<S>):Int return xs.length;
	static function main() {
		var xs:Array<Dynamic> = [1];
		take(xs);
	}
}
', [
			"is not compatible with",
			"selected call conversion does not satisfy its retained parameter"
		]);

		assertRejected("Array<Dynamic> to Array<{a:Int}> direct assignment rejected", '
class Main {
	static function main() {
		var xs:Array<Dynamic> = [1];
		var ys:Array<{a:Int}> = xs;
		Sys.println(ys.length);
	}
}
', ["is not compatible with"]);

		assertRejected("Array<Array<Dynamic>> to Array<Array<{a:Int}>> rejected", '
class Main {
	static function take(xs:Array<Array<{a:Int}>>):Int return xs.length;
	static function main() {
		var xs:Array<Array<Dynamic>> = [];
		take(xs);
	}
}
', [
			"is not compatible with",
			"selected call conversion does not satisfy its retained parameter"
		]);

		assertRejected("Pair<Dynamic, String> to Pair<{a:Int}, String> rejected", '
class Pair<A, B> { public function new() {} }
class Main {
	static function take(p:Pair<{a:Int}, String>):Bool return p != null;
	static function main() {
		var p:Pair<Dynamic, String> = new Pair();
		take(p);
	}
}
', [
			"is not compatible with",
			"selected call conversion does not satisfy its retained parameter"
		]);

		// Negative 9: `@:to` method, 2-hop abstract conversion, and covariant class/Class<T> containers stay rejected.
		assertRejected("@:to method inside Array<T> rejected", '
abstract NumA(Int) from Int {
	public inline function new(v:Int) this = v;
	@:to public function toInt():Int return this;
}
class Main {
	static function take(xs:Array<Int>):Int return xs.length;
	static function main() {
		var a:Array<NumA> = [1];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		assertRejected("2-hop abstract conversion inside Array<T> rejected", '
abstract NumA(Int) to Int { public inline function new(v:Int) this = v; }
abstract NumB(Int) from Int { public inline function new(v:Int) this = v; }
class Main {
	static function take(xs:Array<NumB>):Int return xs.length;
	static function main() {
		var a:Array<NumA> = [new NumA(1)];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		assertRejected("Array<Child> to Array<Parent> rejected", '
class Parent {}
class Child extends Parent {}
class Main {
	static function take(xs:Array<Parent>):Int return xs.length;
	static function main() {
		var a:Array<Child> = [];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);

		assertRejected("Array<Class<Child>> to Array<Class<Parent>> rejected", '
class Parent {}
class Child extends Parent {}
class Main {
	static function take(xs:Array<Class<Parent>>):Int return xs.length;
	static function main() {
		var a:Array<Class<Child>> = [Child];
		take(a);
	}
}
', [
			"is not compatible with",
			"selected call conflicts with generic constructor constraints",
			"selected call conversion does not satisfy its retained parameter"
		]);
	}

	static function main():Void {
		testGenericAncestorCallArgument();
		Sys.println("PASS: generic ancestor call arguments");
		testAbstractContainerCallArgument();
		Sys.println("PASS: abstract container call arguments");
		Sys.println("STAGE3_UNIT_TYPING_SLICE7:PASS");
	}
}
