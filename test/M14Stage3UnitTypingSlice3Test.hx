/**
	TDD regressions for Stage3 typer slice 3 (haxe_ocaml-9sj5p.9.3):
	1. Generic method calls mixing Dynamic and null literal arguments (`eq<T>(dyn, null)`).
	2. Member calls and field reads on receivers with parameterized type-parameter bounds (`B:Array<A>` -> `b.push(a)`).
	3. Calling an indexed array element whose open lambda element type is constrained at the call site (`funs[k](55)`).
	4. Constraining open `try`/`catch` branches against concrete peer branches (including abstract `from` destinations).
	5. Unrefined `= null` fields are admitted at explicit `Dynamic` read destinations via `isNullInitialized` without mutating their open refinement state.
**/
class M14Stage3UnitTypingSlice3Test {
	static function typeMain(source:String):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: "Main.hx", root: "."});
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

	static function testDynamicAndNullGenericSlots():Void {
		final source = '
class Base {
	public static var count = 0;
	public function new() {}
	static function checkDyn(a:Dynamic, b:Dynamic):Void {
		if (a == b)
			count++;
	}
	function eq<T>(a:T, b:T, ?pos:haxe.PosInfos) {
		checkDyn(a, b);
	}
	function pair<T, U>(a:T, b:T, c:U, ?pos:haxe.PosInfos) {
		if (a == b && c != null)
			count++;
	}
	function mapOne<T, U>(cb:T->U, a:T, b:U, ?pos:haxe.PosInfos) {
		if (cb(a) == b)
			count++;
	}
}
class Main extends Base {
	function run() {
		var dyn:Dynamic = null;
		eq(dyn, null);
		eq(null, dyn);
		pair(dyn, null, 7);
		mapOne(function(s:String):Dynamic return dyn, "ok", null);
		Sys.println(Base.count);
	}
	static function main() {
		new Main().run();
	}
}
';
		assertJsRuntime(source, "4\n");

		assertRejected("concrete generic slot rejects incompatible second argument", '
class Main {
	static function eq<T>(a:T, b:T):Bool return a == b;
	static function main() {
		eq(1, "nope");
	}
}
', "No compatible method signature for eq");
	}

	static function testBoundedReceiverMethodApplication():Void {
		final runtimeSource = '
class Box<T> {
	public var value:T;
	public function new(value:T) {
		this.value = value;
	}
	public function replace(next:T):T {
		value = next;
		return value;
	}
}
class Main {
	static function appendExisting<A, B:Array<A>>(item:A, list:B):B {
		list.push(item);
		return list;
	}
	static function swapBox<A, B:Box<A>>(box:B, next:A):A {
		return box.replace(next);
	}
	static function main() {
		var items = appendExisting("added", ["zero"]);
		var box = new Box("old");
		var swapped = swapBox(box, "new");
		Sys.println(items.length + ":" + items[1] + "|" + swapped + ":" + box.value);
	}
}
';
		assertJsRuntime(runtimeSource, "2:added|new:new\n");

		final constructibleSource = '
class Item {
	public var label:String;
	public function new(label:String) {
		this.label = label;
	}
}
class Main {
	@:generic static function appendConstructed<A:haxe.Constraints.Constructible<String -> Void>, B:Array<A>>(seed:A, list:B):B {
		var created = new A("added");
		list.push(created);
		return list;
	}
	static function main() {
		var items = appendConstructed(new Item("first"), [new Item("zero")]);
		Sys.println(items.length);
	}
}
';
		typeMain(constructibleSource);

		assertRejected("bounded receiver rejects wrong element type", '
class Main {
	static function pushBad<A, B:Array<A>>(list:B):Void {
		list.push(123);
	}
}
', "No compatible method signature for push");
	}

	static function testIndexedOpenLambdaCalls():Void {
		final source = '
class Main {
	static function main() {
		var funs = new Array();
		for (i in 0...3)
			funs.push(function(x) return x);
		var out = funs[0](10) + "," + funs[1](20) + "," + funs[2](30);
		var nullableFuns = new Array();
		nullableFuns.push(function(x) return x);
		var n0 = nullableFuns[0](null);
		var n0b = nullableFuns[0](null);
		var n1 = nullableFuns[0](55);
		var dynFuns = new Array();
		dynFuns.push(function(x) return x);
		var dyn:Dynamic = "ok";
		var d0 = dynFuns[0](dyn);
		Sys.println(out + "|" + (n0 == null && n0b == null) + "," + n1 + "|" + d0);
	}
}
';
		assertJsRuntime(source, "10,20,30|true,55|ok\n");

		assertRejected("indexed lambda call fixes element type and rejects mismatched second call", '
class Main {
	static function main() {
		var funs = new Array();
		funs.push(function(x) return x);
		funs[0](55);
		funs[0]("bad");
	}
}
', "conflicts with its inferred type");
	}

	static function testTryCatchOpenBranchAndAbstractJoin():Void {
		final source = '
class MyErr {
	public function new() {}
}
abstract Bag(Array<Int>) from Array<Int> to Array<Int> {
	public inline function count():Int return this.length;
}
class Main {
	static function maybeFail(shouldThrow:Bool):Int {
		if (shouldThrow)
			throw new MyErr();
		return 0;
	}
	static function runPush(shouldThrow:Bool):Array<Bag> {
		function wrapEmpty(_) return [];
		var fallback:Bag = [1, 2];
		var out:Array<Bag> = [];
		out.push(try wrapEmpty(maybeFail(shouldThrow)) catch (e:MyErr) fallback);
		return out;
	}
	static function runReversed(shouldThrow:Bool):Bag {
		function wrapEmpty(_) return [];
		var fallback:Bag = [1, 2];
		return try {
			maybeFail(shouldThrow);
			fallback;
		} catch (e:MyErr) wrapEmpty(1);
	}
	static function runUnannotatedOrder(flip:Bool):String {
		var arr:Array<Int> = [1];
		var bag:Bag = [2, 3];
		var a = try {
			if (flip)
				throw new MyErr();
			arr;
		} catch (e:MyErr) bag;
		var b = try {
			if (flip)
				throw new MyErr();
			bag;
		} catch (e:MyErr) arr;
		return a.count() + ":" + b.length;
	}
	static function main() {
		var ok0 = runPush(false)[0];
		var ok1 = runReversed(false);
		var err0 = runPush(true)[0];
		var err1 = runReversed(true);
		Sys.println(ok0.count() + "," + ok1.count() + "|" + err0.count() + "," + err1.count() + "|" + runUnannotatedOrder(false) + ","
			+ runUnannotatedOrder(true));
	}
}
';
		assertJsRuntime(source, "0,2|2,0|1:2,2:1\n");

		assertRejected("incompatible try branch still rejected for abstract destination", '
class MyErr {
	public function new() {}
}
abstract Bag(Array<Int>) from Array<Int> to Array<Int> {}
class Main {
	static function main() {
		function wrapStrings() return ["a"];
		var fallback:Bag = [1];
		var out:Array<Bag> = [];
		out.push(try wrapStrings() catch (e:MyErr) fallback);
	}
}
', "not compatible");
	}

	static function testNullInitializedFieldToDynamic():Void {
		final source = '
class Holder {
	public static var unrefinedNull = null;
	public static var refinedNull = null;
	public static var lazyCache = null;
}
class Main {
	static function takeDyn(a:Dynamic, b:Dynamic):Bool return a == b;
	static function eq<T>(a:T, b:T, ?pos:haxe.PosInfos) {
		takeDyn(a, b);
	}
	static function main() {
		var a = takeDyn(Holder.unrefinedNull, null);
		var dyn:Dynamic = null;
		eq(dyn, Holder.unrefinedNull);
		var localFromNull = Holder.unrefinedNull;
		localFromNull = dyn;
		Holder.refinedNull = "ok";
		var s:Null<String> = Holder.refinedNull;
		var cache = Holder.lazyCache;
		if (cache == null) {
			cache = new Array();
			cache.push(42);
			Holder.lazyCache = cache;
		}
		Sys.println(a + "|" + (localFromNull == null) + "|" + s + "|" + cache[0]);
	}
}
';
		assertJsRuntime(source, "true|true|ok|42\n");

		assertRejected("refined null-initialized field still rejects wrong write", '
class Holder {
	public static var refinedNull = null;
}
class Main {
	static function main() {
		Holder.refinedNull = "ok";
		Holder.refinedNull = 123;
	}
}
', "is not compatible with field");
	}

	static function main():Void {
		var failures = 0;
		for (entry in [
			{name: "dynamic and null generic slots", run: testDynamicAndNullGenericSlots},
			{name: "bounded receiver method application", run: testBoundedReceiverMethodApplication},
			{name: "indexed open lambda calls", run: testIndexedOpenLambdaCalls},
			{name: "try/catch open branch and abstract join", run: testTryCatchOpenBranchAndAbstractJoin},
			{name: "null-initialized field to Dynamic", run: testNullInitializedFieldToDynamic}
		]) {
			try {
				entry.run();
				Sys.println("PASS: " + entry.name);
			} catch (e:haxe.Exception) {
				failures++;
				Sys.println("FAIL: " + entry.name + " => " + e.message);
			}
		}
		if (failures > 0)
			throw failures + " slice 3 test group(s) failed";
		Sys.println("STAGE3_UNIT_TYPING_SLICE3:PASS");
	}
}
