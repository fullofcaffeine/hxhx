/**
	TDD regressions for Stage3 typer slice 8 (haxe_ocaml-9sj5p.9.8):
	1. Dot-exponent float literals (`123.e12`, `123.E12`, `123.e-2`, `123.e+2`).
	2. Multi-extends interface field/property inheritance (`interface IChild extends IP1 extends IP2`).
	3. `Dynamic<T>` direct field read and callable field invocation (`Dynamic<Dynamic>`,
	   `Dynamic<String>`, `Dynamic<Null<Int>>`, `Dynamic<()->String>`).
	4. Nominal `@:forward` (all & selective, plus `.bind()` and own-member shadowing),
	   `@:forwardStatics` (all & selective, methods & fields, plus own-static shadowing),
	   `@:callable` abstracts (including `haxe.Constraints.Function` and generic `@:callable`),
	   and `@:resolve` field calls (`a.field()`).
**/
class M14Stage3UnitTypingSlice8Test {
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

	static function testDotExponentFloatLiterals():Void {
		final source = '
class Main {
	static var a = 123.e2;
	static var b = 123.E2;
	static var c = 123.e-2;
	static var d = 123.e+1;
	static function takeFloat(v:Float):Float return v;
	static function main() {
		Sys.println((takeFloat(a) == takeFloat(b)) + "|" + c + "|" + d);
	}
}
';
		assertJsRuntime(source, "true|1.23|1230\n");
	}

	static function testMultiExtendsInterfaceFieldInheritance():Void {
		// Property inheritance through multi-extends generic interface (`IChild extends IParent1<Int> extends IParent2`).
		final propSource = '
private interface IParent1<T> {
	var first(get, never):T;
}
private interface IParent2 {
	var second(get, never):String;
}
private interface IChild extends IParent1<Int> extends IParent2 {}
private class Impl implements IChild {
	public var first(get, never):Int;
	public var second(get, never):String;
	function get_first():Int return 42;
	function get_second():String return "ok";
	public function new() {}
}
class Main {
	static function takeInt(v:Int):Int return v;
	static function takeStr(v:String):String return v;
	static function main() {
		var obj:IChild = new Impl();
		Sys.println(takeInt(obj.first) + "|" + takeStr(obj.second));
	}
}
';
		typeMain(propSource);

		// JS runtime verification for multi-extends generic interface field reads.
		final fieldSource = '
private interface IParent1<T> {
	var first:T;
}
private interface IParent2 {
	var second:String;
}
private interface IChild extends IParent1<Int> extends IParent2 {}
private class Impl implements IChild {
	public var first:Int;
	public var second:String;
	public function new() {
		this.first = 42;
		this.second = "ok";
	}
}
class Main {
	static function takeInt(v:Int):Int return v;
	static function takeStr(v:String):String return v;
	static function main() {
		var obj:IChild = new Impl();
		Sys.println(takeInt(obj.first) + "|" + takeStr(obj.second));
	}
}
';
		assertJsRuntime(fieldSource, "42|ok\n");
	}

	static function testDynamicTypeParameterMembers():Void {
		final source = '
class Main {
	static function takeStr(v:String):String return v;
	static function takeNullInt(v:Null<Int>):String return v == null ? "null" : Std.string(v);
	static function main() {
		var dynAny:Dynamic<Dynamic> = {day: "numeric"};
		var dynStr:Dynamic<String> = {label: "hello"};
		var dynNull:Dynamic<Null<Int>> = {count: 7};
		var dynFn:Dynamic<()->String> = {greet: () -> "hi"};
		Sys.println(takeStr(dynAny.day) + "|" + takeStr(dynStr.label) + "|" + takeNullInt(dynNull.count) + "|" + takeStr(dynFn.greet()));
	}
}
';
		assertJsRuntime(source, "numeric|hello|7|hi\n");

		// Negative: Dynamic<String> field passed to Int parameter rejected.
		assertRejected("Dynamic<String> field passed to Int parameter rejected", '
class Main {
	static function takeInt(v:Int):Int return v;
	static function main() {
		var dynStr:Dynamic<String> = {label: "hello"};
		takeInt(dynStr.label);
	}
}
', [
			"No compatible method signature",
			"is not compatible with",
			"selected call conversion does not satisfy its retained parameter"
		]);

		// Negative: calling a non-callable Dynamic<Int> member rejects cleanly.
		assertRejected("Dynamic<Int> member call rejected", '
class Main {
	static function main() {
		var d:Dynamic<Int> = {foo: 1};
		d.foo();
	}
}
', ["cannot be called"]);

		// Positive: `using` static extension still works on `Dynamic<Int>`.
		assertJsRuntime('
using Main;
class Main {
	static function bump(d:Dynamic<Int>):Int return 42;
	static function main() {
		var d:Dynamic<Int> = {bar: 1};
		Sys.println(d.bump());
	}
}
', "42\n");
	}

	static function testAbstractForwardAndForwardStatics():Void {
		final source = '
private interface IFlag {
	function enabled():Bool;
}
private class FlagImpl implements IFlag {
	public function new() {}
	public function enabled():Bool return true;
}
@:forward
private abstract FlagWrap(IFlag) from IFlag to IFlag {}

private class PointCore {
	public var x:Int;
	public var y:Int;
	public function new(x:Int, y:Int) {
		this.x = x;
		this.y = y;
	}
	public function sum():Int return x + y;
}
@:forward(x, sum)
private abstract PointView(PointCore) from PointCore to PointCore {
	public inline function new(x:Int, y:Int) this = new PointCore(x, y);
	public inline function sum():Int return this.x * 10 + this.y;
}

private class StaticCore {
	public static var seed:Int = 9;
	public static function twice(n:Int):Int return n * 2;
	public static function label():String return "core";
}
@:forwardStatics
private abstract StaticAll(StaticCore) {
	public static function label():String return "shadow";
}
@:forwardStatics(twice)
private abstract StaticPick(StaticCore) {}

class Main {
	static function takeBool(b:Bool):Bool return b;
	static function takeInt(n:Int):Int return n;
	static function takeStr(s:String):String return s;
	static function main() {
		var fw:FlagWrap = new FlagImpl();
		var pv = new PointView(3, 4);
		StaticAll.seed = 10;
		Sys.println(takeBool(fw.enabled.bind()()) + "|" + takeInt(pv.x) + "|" + takeInt(pv.sum()) + "|" + takeInt(StaticAll.twice(6)) + "|"
			+ takeInt(StaticAll.seed) + "|" + takeStr(StaticAll.label()) + "|" + takeInt(StaticPick.twice(7)));
	}
}
';
		assertJsRuntime(source, "true|3|34|12|10|shadow|14\n");

		// `@:forward` over a class property (`(get, never)`) lowers through `TypedPropertyLowering` cleanly.
		final forwardedPropSource = '
private class BoxCore {
	public var val(get, never):Int;
	var inner:Int;
	public function new(v:Int) this.inner = v;
	function get_val():Int return inner * 2;
}
@:forward
private abstract BoxView(BoxCore) from BoxCore {
	public inline function new(v:Int) this = new BoxCore(v);
}
class Main {
	static function main() {
		var bv = new BoxView(21);
		Sys.println(bv.val);
	}
}
';
		final propProgram = M14Stage3RuntimeFixture.prepareProgram({source: forwardedPropSource, path: "Main.hx", root: "."});
		final propMain = propProgram.filter(m -> m.getSourceOrigin().sourceModulePath == "Main")[0];
		JsRuntimeFixture.assertRuntime(propMain, "Main", "42\n");

		// `@:forward` + `@:resolve` over a structural typedef and `Dynamic<T>` must forward, not mis-lower to `@:resolve`.
		assertJsRuntime('
typedef NamedFn = {greet:()->String};
@:forward
private abstract StructForwardResolve(NamedFn) from NamedFn {
	@:resolve function resolve(n:String):Int return 99;
}
@:forward
private abstract DynForwardResolve(Dynamic<()->String>) from Dynamic<()->String> {
	@:resolve function resolve(n:String):Int return 88;
}
class Main {
	static function takeStr(s:String):String return s;
	static function takeInt(n:Int):Int return n;
	static function main() {
		var sf:StructForwardResolve = {greet: () -> "struct-ok"};
		var df:DynForwardResolve = {ping: () -> "dyn-ok"};
		Sys.println(takeStr(sf.greet()) + "|" + takeInt(sf.other) + "|" + takeStr(df.ping()));
	}
}
', "struct-ok|99|dyn-ok\n");

		// `@:forward` over generic `Map<String, Dynamic>` (mirrors Issue6291).
		typeMain('
@:forward
private abstract DictWrap(Map<String, Dynamic>) {
	public inline function new() this = new Map<String, Dynamic>();
}
class Main {
	static function takeInt(n:Int):Int return n;
	static function main() {
		var d = new DictWrap();
		d.set("a", 1);
		takeInt(d.get("a"));
	}
}
');

		// Negative: selective `@:forward(x)` must not forward `y`.
		assertRejected("selective @:forward blocks unlisted field", '
private class Core {
	public var x:Int = 1;
	public var y:Int = 2;
	public function new() {}
}
@:forward(x)
private abstract View(Core) from Core {}
class Main {
	static function takeInt(n:Int):Int return n;
	static function main() {
		var v:View = new Core();
		takeInt(v.y);
	}
}
', [
			"has no field",
			"selected call conversion does not satisfy",
			"Unknown field",
			"is not compatible with"
		]);

		// Negative: selective `@:forwardStatics(twice)` must not forward `other`.
		assertRejected("selective @:forwardStatics blocks unlisted static method", '
private class Core {
	public static function twice(n:Int):Int return n * 2;
	public static function other():Int return 9;
}
@:forwardStatics(twice)
private abstract Pick(Core) {}
class Main {
	static function takeInt(n:Int):Int return n;
	static function main() {
		takeInt(Pick.other());
	}
}
', [
			"has no field",
			"No compatible method signature",
			"selected call conversion does not satisfy",
			"Unknown field",
			"is not compatible with"
		]);
	}

	static function testCallableAndResolveCall():Void {
		final source = '
@:callable
private abstract CallableBox<T>(T) from T {}

@:callable
private abstract Maker(()->String) {
	public function new() {
		this = null;
		this = make;
	}
	function make():String return "made";
}

private abstract Resolver(String) from String {
	@:resolve function resolve(name:String) {
		return () -> this + ":" + name;
	}
}
typedef ResolverAlias = Resolver;

class Main {
	static function takeInt(n:Int):Int return n;
	static function takeFloat(n:Float):Float return n;
	static function takeStr(s:String):String return s;
	static function main() {
		var cb:CallableBox<Int->Int> = function(x) return x * 3;
		var cbFloat:CallableBox<Float->Float> = function(x) return x + 0.5;
		var cbLambda:CallableBox<(String->String)->String> = function(f:String->String) return f("ok");
		var fn:haxe.Constraints.Function = function() return 11;
		var res:Resolver = "tag";
		var resAlias:ResolverAlias = "alias";
		Sys.println(takeInt(cb(4)) + "|" + takeFloat(cbFloat(2)) + "|" + takeStr(cbLambda(s -> s.toUpperCase())) + "|" + takeInt(fn()) + "|"
			+ takeStr(new Maker()()) + "|" + takeStr(res.item()) + "|" + takeStr(resAlias.other()));
	}
}
';
		assertJsRuntime(source, "12|2.5|OK|11|made|tag:item|alias:other\n");

		// Positive: `@:using` static extension takes precedence over `@:resolve` / `@:op(a.b)` on calls.
		assertJsRuntime('
class ToolExt {
	public static function ext(v:ExtAbstract):String return "using";
}
@:using(ToolExt)
private abstract ExtAbstract(Int) from Int to Int {
	@:op(a.b) function resolve(name:String):String return "resolve:" + name;
}
class Main {
	static function takeStr(s:String):String return s;
	static function main() {
		var x:ExtAbstract = 1;
		Sys.println(takeStr(x.ext()) + "|" + takeStr(x.other));
	}
}
', "using|resolve:other\n");

		// Negative: non-@:callable abstract over a function type must not be directly callable.
		assertRejected("non-@:callable abstract over function stays non-callable", '
private abstract PlainBox<T>(T) from T {}
class Main {
	static function takeInt(n:Int):Int return n;
	static function main() {
		var b:PlainBox<Int->Int> = function(x) return x + 1;
		takeInt(b(4));
	}
}
', [
			"cannot be called",
			"selected call conversion does not satisfy",
			"is not compatible with"
		]);

		// Negative: `@:callable` over non-callable concrete type (`Int`) rejects cleanly.
		assertRejected("@:callable over Int rejects call", '
@:callable
private abstract CallableBox<T>(T) from T {}
class Main {
	static function main() {
		var b:CallableBox<Int> = 1;
		b();
	}
}
', ["cannot be called"]);

		// Negative: calling a `@:resolve` field whose resolver returns non-callable `Int` rejects cleanly.
		assertRejected("non-callable @:resolve call rejected", '
private abstract IntResolver(String) from String {
	@:resolve function resolve(n:String):Int return 1;
}
class Main {
	static function main() {
		var r:IntResolver = "x";
		r.item();
	}
}
', ["cannot be called"]);
	}

	static function main():Void {
		testDotExponentFloatLiterals();
		Sys.println("PASS: dot-exponent float literals");
		testMultiExtendsInterfaceFieldInheritance();
		Sys.println("PASS: multi-extends interface field inheritance");
		testDynamicTypeParameterMembers();
		Sys.println("PASS: Dynamic<T> members");
		testAbstractForwardAndForwardStatics();
		Sys.println("PASS: @:forward and @:forwardStatics");
		testCallableAndResolveCall();
		Sys.println("PASS: @:callable and @:resolve calls");
		Sys.println("STAGE3_UNIT_TYPING_SLICE8:PASS");
	}
}
