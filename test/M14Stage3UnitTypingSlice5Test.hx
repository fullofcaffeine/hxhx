import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3SetupSupport;

/**
	TDD regressions for Stage3 typer slice 5 (haxe_ocaml-9sj5p.9.5):
	1. Abstract headers with anonymous-structure `from`/`to` conversions (`from {}`, `to {x:Int}`,
	   `from Base & {y:String}`, `from Int -> {z:Bool}`) keep their conversion clauses and body members.
	2. Inherited `overload` methods merge across class and interface hierarchies (child overrides
	   shadow matching ancestor signatures while non-overridden ancestor overloads stay available).
	3. `--hxhx-no-emit` frontend parity mode projects and validates declared abstract indexed updates
	   while emit mode for non-JS targets keeps its explicit `haxe_ocaml-rgmu4` gate.
**/
class M14Stage3UnitTypingSlice5Test {
	static function typeMain(source:String, path:String = "Main.hx"):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: "."});
	}

	static function typeMainNoEmit(source:String, path:String = "Main.hx"):TypedModule {
		final root = JsRuntimeFixture.reserveOutput();
		final fullPath = root + "/" + path;
		final module = new ResolvedModule("Main", fullPath, ParserStage.parse(source, fullPath));
		final arguments = Stage1Args.parse(["-cp", root, "-main", "Main"], true);
		final paths = Stage3SetupSupport.projectClassPaths({
			explicitPaths: [root],
			libraries: [],
			cwd: Sys.getCwd(),
			standardRoot: Stage1Args.getStandardLibraryRoot(arguments),
			targetDefine: "ocaml"
		});
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader(paths, Stage3SetupSupport.buildDefinesMap([], "ocaml", "ocaml"), index, null, false, null, null, null, null, true);
		loader.markResolvedAlready([module]);
		return TyperStage.typeResolvedModule(module, index, loader, true);
	}

	static function assertJsRuntime(source:String, expected:String):Void {
		final typed = typeMain(source);
		JsRuntimeFixture.assertRuntime(typed, "Main", expected);
	}

	static function assertRejected(label:String, fn:() -> Void, expectedSubstring:String):Void {
		try {
			fn();
		} catch (e:haxe.Exception) {
			if (e.message.indexOf(expectedSubstring) >= 0)
				return;
			throw label + ": wrong error: " + e.message;
		}
		throw label + ": expected rejection containing '" + expectedSubstring + "'";
	}

	static function testAbstractFromToAnonHeader():Void {
		// Secondary helper abstracts with `from {}`, `to { ... }`, intersection, and function-returning-anon headers.
		final source = '
typedef BaseRec = {a:Int};

abstract DynBag({}) from {} to {} {
	@:arrayAccess public inline function readKey(key:String):Dynamic {
		return Reflect.field(this, key);
	}

	@:arrayAccess public inline function writeKey<T>(key:String, value:T):T {
		Reflect.setField(this, key, value);
		return value;
	}
}

abstract NamedWrap({x:Int}) from {x:Int} to {x:Int} {
	public inline function getX():Int return this.x;
}

abstract IntersectWrap(Dynamic) from BaseRec & {y:String} {
	public inline function label():String return "ok";
}

abstract FnWrap(Dynamic) from Int->{z:Bool} {
	public inline function mark():Int return 7;
}

class Main {
	static function main() {
		var raw = {foo: 12, bar: "hi"};
		var bag:DynBag = raw;
		var a:Dynamic = bag["foo"];
		var b:String = bag["bar"];
		bag["foo"] = 34;
		var back:{} = bag;

		var w:NamedWrap = {x: 9};
		var rec:{x:Int} = w;
		var iw:IntersectWrap = {a: 1, y: "s"};
		var fw:FnWrap = function(n:Int) return {z: n > 0};
		Sys.println(a + "|" + b + "|" + w.getX() + "|" + rec.x + "|" + iw.label() + "|" + fw.mark() + "|" + (back != null));
	}
}
';
		typeMain(source);

		final runtimeSource = '
typedef BaseRec = {a:Int};

abstract AnonBox({items:Array<Int>}) from {items:Array<Int>} to {items:Array<Int>} {
	@:arrayAccess public inline function readAt(index:Int):Int return this.items[index];
	@:arrayAccess public inline function writeAt(index:Int, value:Int):Int return this.items[index] = value;
}

abstract NamedWrap({x:Int}) from {x:Int} to {x:Int} {
	public inline function getX():Int return this.x;
}

abstract IntersectWrap(Dynamic) from BaseRec & {y:String} {
	public inline function label():String return "ok";
}

abstract FnWrap(Dynamic) from Int->{z:Bool} {
	public inline function mark():Int return 7;
}

class Main {
	static function main() {
		var box:AnonBox = {items: [12, 20]};
		var a = box[0];
		box[1] = 34;
		var back:{items:Array<Int>} = box;
		var w:NamedWrap = {x: 9};
		var rec:{x:Int} = w;
		var iw:IntersectWrap = {a: 1, y: "s"};
		var fw:FnWrap = function(n:Int) return {z: n > 0};
		Sys.println(a + "|" + back.items[1] + "|" + w.getX() + "|" + rec.x + "|" + iw.label() + "|" + fw.mark());
	}
}
';
		assertJsRuntime(runtimeSource, "12|34|9|9|ok|7\n");

		// Main type in module is itself an abstract with `from {}`.
		final mainAbstractSrc = '
abstract Main({}) from {} {
	@:arrayAccess public inline function readKey(key:String):Dynamic return Reflect.field(this, key);
	static function main() {
		var m:Main = {k: 42};
		var v:Dynamic = m["k"];
		Sys.println(v);
	}
}
';
		typeMain(mainAbstractSrc);

		final mainAbstractRuntimeSrc = '
abstract Main({k:Int}) from {k:Int} {
	@:arrayAccess public inline function readKey(index:Int):Int return this.k + index;
	static function main() {
		var m:Main = {k: 40};
		Sys.println(m[2]);
	}
}
';
		assertJsRuntime(mainAbstractRuntimeSrc, "42\n");

		// Enum abstract with anonymous-structure `to` conversion still scans its enum values and methods.
		final enumAbstractSrc = '
enum abstract Tag(Int) from Int to {label:String} {
	var One = 1;
	public inline function doubled():Int return this * 2;
}
class Main {
	static function main() {
		var t:Tag = Tag.One;
		Sys.println(t.doubled());
	}
}
';
		assertJsRuntime(enumAbstractSrc, "2\n");

		// Named function-argument anonymous structs (`from a:{x:Int} -> b:{y:String} -> Void`)
		// must not open the abstract body at `{x:Int}` or `{y:String}`.
		final namedFnAnonSrc = '
abstract NamedFnWrap(Dynamic) from a:{x:Int} -> b:{y:String} -> Void {
	public inline function tag():String return "named";
}
class Main {
	static function main() {
		var w:NamedFnWrap = function(a:{x:Int}, b:{y:String}):Void {};
		Sys.println(w.tag());
	}
}
';
		assertJsRuntime(namedFnAnonSrc, "named\n");
	}

	static function testInheritedOverloadMerging():Void {
		final source = '
private interface Face0 {}

private interface Face1 extends Face0 {
	overload function act(obj:Dynamic):String;
}

private interface Face2 extends Face1 {
	overload function act(i:Int):Int;
}

private interface PlainFace {
	function handle(b:Bool):Bool;
}

private interface OverFace extends PlainFace {
	overload function handle(s:String):String;
	overload function handle(f:Float):Float;
}

private class FaceImpl implements Face2 implements OverFace {
	public function new() {}
	overload public function act(obj:Dynamic):String return "dyn";
	overload public function act(i:Int):Int return i + 1;
	overload public function handle(b:Bool):Bool return !b;
	overload public function handle(s:String):String return s;
	overload public function handle(f:Float):Float return f;
}

private class BaseArb {
	public function new() {}
	overload public function op(i:Int, f:Float):Int return 1;
	overload public function op(f:Float, i:Int):Float return 2.5;
	overload public function op(i:Int, d:Dynamic):String return "base";
	overload public function op(i:Null<Int>, d:Dynamic, ?b:Bool):Bool return true;
	overload public function op(i:Int, d:Dynamic, ?s:String):Array<Int> return [1];
}

private class ChildArb extends BaseArb {
	overload override public function op(i:Int, d:Dynamic):String return "child";
	overload public function op(i:Int, b:Bool):Array<String> return ["bool"];
	public function selfChecks():Int {
		var r1:Int = op(1, 1.0);
		var r2:Array<String> = op(1, true);
		return r1 + r2.length;
	}
}

private class GenBase<T> {
	public function new() {}
	overload public function pick(t:T):Int return 1;
	overload public function pick(s:String):String return s;
	overload public function tag(t:T):Int return 10;
}

private class GenMid<T:Face1> extends GenBase<T> {
	overload override public function pick(t:T):Int return 2;
}

private class GenLeaf extends GenMid<FaceImpl> {
	overload override public function pick(t:FaceImpl):Int return 3;
	overload public function pick(f:Face0):Bool return true;
	overload public function tag(f:Face0):Bool return false;
	overload public function tag(s:String):String return s;
}

private class GenSub extends GenLeaf {
	public function bareCheck(impl:FaceImpl):String {
		var a:Int = pick(impl);
		var b:String = pick("ok");
		var c:Int = tag(impl);
		return a + "|" + b + "|" + c;
	}
}

private class PlainParent {
	public function new() {}
	public function single(x:Dynamic):String return "p";
}

private class PlainChild extends PlainParent {
	override public function single(x:Dynamic):String return "c";
}

class Main {
	static function main() {
		var dyn:Dynamic = null;
		var ch = new ChildArb();
		var c1:Int = ch.op(1, 1.0);
		var c2:Float = ch.op(1.0, 1);
		var c3:String = ch.op(dyn, dyn);
		var c4:Float = ch.op(dyn, 1);
		var c5:Bool = ch.op(dyn, dyn, null);
		var c6:Bool = ch.op(dyn, 1, null);
		var c7:String = ch.op(1, {});
		var c8:Array<String> = ch.op(1, true);
		var nb:Null<Bool> = null;
		var c9:Array<String> = ch.op(1, nb);
		var up:BaseArb = ch;
		var u1:String = up.op(dyn, dyn);

		var impl = new FaceImpl();
		var f0:Face0 = impl;
		var f1:Face1 = impl;
		var f2:Face2 = impl;
		var i1:Int = f2.act(1);
		var i2:String = f2.act(dyn);
		var i3:String = f1.act(1);

		var of:OverFace = impl;
		var o1:String = of.handle("hi");
		var o2:Float = of.handle(1.5);
		var o3:Bool = of.handle(true);

		var sub = new GenSub();
		var g1:Int = sub.pick(impl);
		var g2:Bool = sub.pick(f0);
		var g3:String = sub.pick("hi");
		var g4:Int = sub.tag(impl);
		var g5:String = sub.tag("s");
		var g6:String = sub.bareCheck(impl);

		var pc = new PlainChild();
		var ps:String = pc.single(1);
		Sys.println(c1 + "|" + c2 + "|" + c3 + "|" + c4 + "|" + c5 + "|" + c6 + "|" + c7 + "|" + c8.length + "|" + c9.length + "|" + u1
			+ "|" + i1 + "|" + i2 + "|" + i3 + "|" + o1 + "|" + o2 + "|" + o3 + "|" + g1 + "|" + g2 + "|" + g3 + "|" + g4 + "|" + g5
			+ "|" + g6 + "|" + ps + "|" + ch.selfChecks());
	}
}
';
		typeMain(source);

		// Genuine ambiguity on inherited overloads stays rejected.
		assertRejected("inherited ambiguous overload rejected", () -> typeMain('
private class BaseArb {
	public function new() {}
	overload public function op(i:Int, f:Float):Int return 1;
	overload public function op(f:Float, i:Int):Float return 2.5;
}
private class ChildArb extends BaseArb {
	overload public function op(i:Int, b:Bool):String return "b";
}
class Main {
	static function main() {
		var ch = new ChildArb();
		ch.op(1, 1);
	}
}
'), "Ambiguous overload");

		// Sibling and diamond interface overload inheritance (`I3 extends I1 extends I2`, where I1/I2 extend I0)
		// plus `super.op(...)` and typedef-aliased override deduplication (`Array<IntAlias>` vs `Array<Int>`).
		typeMain('
typedef IntAlias = Int;
private interface DiamBase {
	overload function run(b:Bool):Bool;
}
private interface DiamLeft extends DiamBase {
	overload function run(i:Int):Int;
}
private interface DiamRight extends DiamBase {
	overload function run(s:String):String;
}
private interface DiamJoin extends DiamLeft extends DiamRight {}

private class SuperBase {
	public function new() {}
	overload public function call(a:Array<Int>):Int return a.length;
	overload public function call(s:String):String return s;
}
private class SuperChild extends SuperBase {
	overload override public function call(a:Array<IntAlias>):Int return super.call(a) + 1;
	public function callSuperStr():String return super.call("ok");
}

class Main {
	static function check(d:DiamJoin) {
		var a:Int = d.run(1);
		var b:String = d.run("s");
		var c:Bool = d.run(true);
		var sc = new SuperChild();
		var n:Int = sc.call([1, 2]);
		var s:String = sc.call("x");
		var ss:String = sc.callSuperStr();
		Sys.println(a + "|" + b + "|" + c + "|" + n + "|" + s + "|" + ss);
	}
	static function main() {}
}
');

		// Formal-parameter dedup: `Child<T> extends Base<T>` overriding `f(x:T)` must NOT shadow
		// `Base.f(x:String)` when instantiated as `Child<String>` (call becomes ambiguous).
		assertRejected("Child<String> preserves un-overridden Base.f(String)", () -> typeMain('
private class GBase<T> {
	public function new() {}
	overload public function f(x:T):Int return 1;
	overload public function f(x:String):String return x;
}
private class GChild<T> extends GBase<T> {
	overload override public function f(x:T):Int return 2;
}
class Main {
	static function main() {
		var c:GChild<String> = new GChild<String>();
		c.f("hi");
	}
}
'), "Ambiguous overload");

		// Ordinary non-overloaded override MUST stay single-owner (no parent merge, invalid-arity retains child declaration).
		final nonOverloadTyped = typeMain('
private class BaseSingle {
	public function new() {}
	public function f(a:Int, b:Int):Int return a + b;
}
private class ChildSingle extends BaseSingle {
	override public function f(a:Int, b:Int):Int return a * b;
}
class Main {
	static function main() {
		var c = new ChildSingle();
		c.f(1);
	}
}
');
		var retainedChildCall = false;
		function findCall(expr:TypedExpr):Void {
			if (expr.getTag() == Call
				&& expr.getDeclaration() != null
				&& expr.getDeclaration().getOwner().getCanonicalName() == "Main.ChildSingle")
				retainedChildCall = true;
			for (child in expr.getExpressions())
				findCall(child);
		}
		function findInStmt(stmt:TypedStmt):Void {
			for (expr in stmt.getExpressions())
				findCall(expr);
			for (child in stmt.getStatements())
				findInStmt(child);
		}
		for (owner in nonOverloadTyped.getTypedClasses())
			for (fn in owner.getFunctions())
				for (stmt in fn.getBody().getStatements())
					findInStmt(stmt);
		if (!retainedChildCall)
			throw "non-overloaded override lost retained child declaration on invalid arity";
	}

	static function testNoEmitIndexedUpdate():Void {
		final mapUpdateSrc = '
abstract DynBag({}) from {} {
	@:arrayAccess public inline function readKey(key:String):Dynamic return Reflect.field(this, key);
	@:arrayAccess public inline function writeKey<T>(key:String, value:T):T {
		Reflect.setField(this, key, value);
		return value;
	}
}
abstract Counter(Array<Int>) {
	public inline function new() this = [0];
	@:arrayAccess public inline function get(i:Int):Int return this[i];
	@:arrayAccess public inline function set(i:Int, v:Int):Int return this[i] = v;
}
class Main {
	static function main() {
		var m = new Map<Int, Int>();
		m[1] = 0;
		var x = 1;
		m[x++] += 4;
		var bag:DynBag = {foo: 11, bar: "test"};
		bag["foo"] += 99;
		bag["baz"] = bag["bar"] += bag["foo"];
		var c = new Counter();
		c[0]++;
		--c[0];
	}
}
';
		// Under emit mode with OCaml defines, the explicit JS-only emission gate MUST still fire.
		assertRejected("emit mode keeps JS-only gate", () -> typeMain(mapUpdateSrc), "JavaScript target only");

		// Under `--hxhx-no-emit` mode, no backend emits code, so full indexed-update typing & projection succeeds.
		typeMainNoEmit(mapUpdateSrc);

		// Real semantic diagnostics MUST STILL fire in `--hxhx-no-emit` mode.
		final coalescingSrc = '
abstract Counter(Array<Int>) {
	public inline function new() this = [0];
	@:arrayAccess public inline function get(i:Int):Int return this[i];
	@:arrayAccess public inline function set(i:Int, v:Int):Int return this[i] = v;
}
class Main {
	static function main() {
		var c = new Counter();
		c[0] ??= 1;
	}
}
';
		assertRejected("no-emit still rejects ??= indexed update", () -> typeMainNoEmit(coalescingSrc), "null-coalescing");

		final unrepeatableSrc = '
abstract Counter(Array<Int>) {
	public inline function new() this = [0];
	@:arrayAccess public inline function get(i:Int):Int return this[i];
	@:arrayAccess public inline function set(i:Int, v:Int):Int return this[i] = v;
}
class Main {
	static function main() {
		var c = new Counter();
		(function() { var r = c; return r; })()[0]++;
	}
}
';
		assertRejected("no-emit still rejects non-repeatable ++ receiver", () -> typeMainNoEmit(unrepeatableSrc), "cannot be evaluated twice");

		// Dynamic indexed updates still reject invalid non-numeric arithmetic/bitwise operands and concrete Int setter mismatch.
		assertRejected("no-emit rejects Dynamic -= String", () -> typeMainNoEmit('
abstract DynBag({}) from {} {
	@:arrayAccess public inline function readKey(key:String):Dynamic return Reflect.field(this, key);
	@:arrayAccess public inline function writeKey<T>(key:String, value:T):T { Reflect.setField(this, key, value); return value; }
}
class Main { static function main() { var b:DynBag = {a: 1}; b["a"] -= "bad"; } }
'), "complete numeric operands");

		assertRejected("no-emit rejects Dynamic &= String", () -> typeMainNoEmit('
abstract DynBag({}) from {} {
	@:arrayAccess public inline function readKey(key:String):Dynamic return Reflect.field(this, key);
	@:arrayAccess public inline function writeKey<T>(key:String, value:T):T { Reflect.setField(this, key, value); return value; }
}
class Main { static function main() { var b:DynBag = {a: 1}; b["a"] &= "bad"; } }
'), "Int operands");

		assertRejected("no-emit rejects Dynamic++ into concrete Int setter", () -> typeMainNoEmit('
abstract DynIntSetter({}) from {} {
	@:arrayAccess public inline function readKey(key:String):Dynamic return Reflect.field(this, key);
	@:arrayAccess public inline function writeKey(key:String, value:Int):Int { Reflect.setField(this, key, value); return value; }
}
class Main { static function main() { var b:DynIntSetter = {a: 1}; b["a"]++; } }
'), "Selected indexed setter has no checked parameter conversion");
	}

	static function main():Void {
		testAbstractFromToAnonHeader();
		Sys.println("PASS: abstract from/to anonymous headers");
		testInheritedOverloadMerging();
		Sys.println("PASS: inherited overload merging");
		testNoEmitIndexedUpdate();
		Sys.println("PASS: no-emit indexed updates");
		Sys.println("STAGE3_UNIT_TYPING_SLICE5:PASS");
	}
}
