/**
	TDD regressions for Stage3 typer slice 4 (haxe_ocaml-9sj5p.9.4):
	1. `String` satisfies `haxe.Constraints.Constructible<String -> Void>`.
	2. Equal-score overload tie-breaking: fewer unused optional arguments, then `Null<T>` over `T` for `Dynamic`.
	3. Bound instance method closures on open generic receivers (`var a = []; var f = a.push; f(12);`).
	4. Package-qualified secondary module types (`pkg.SubClass`) inside the same module and imported modules.
**/
class M14Stage3UnitTypingSlice4Test {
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

	static function testStringConstructibleBound():Void {
		final source = '
class Main {
	@:generic static function makeAndPush<A:haxe.Constraints.Constructible<String -> Void>, B:Array<A>>(seed:A, list:B):B {
		var clone = new A("built");
		list.push(clone);
		return list;
	}
	static function checkOnly<A:haxe.Constraints.Constructible<String -> Void>>(v:A):A return v;
	static function main() {
		var out = makeAndPush("a", ["b"]);
		Sys.println(checkOnly("ok") + "|" + out.length);
	}
}
';
		typeMain(source);

		final runtimeSource = '
class Main {
	static function checkOnly<A:haxe.Constraints.Constructible<String -> Void>>(v:A):A return v;
	static function main() {
		Sys.println(checkOnly("ok"));
	}
}
';
		assertJsRuntime(runtimeSource, "ok\n");

		assertRejected("String rejects incompatible Constructible<Int -> Void>", '
class Main {
	static function bad<A:haxe.Constraints.Constructible<Int -> Void>>(v:A):A return v;
	static function main() {
		bad("nope");
	}
}
', "Constraint check failure");
	}

	static function testOverloadTieBreaking():Void {
		final source = '
class Arb {
	public function new() {}
	overload public function pick(i:Int, f:Float):Int return 1;
	overload public function pick(f:Float, i:Int):Float return 2.5;
	overload public function pick(i:Int, d:Dynamic):String return "Int,Dynamic";
	overload public function pick(i:Null<Int>, d:Dynamic, ?a:Bool):Bool return true;
	overload public function pick(i:Int, d:Dynamic, ?a:String):Array<Int> return [1];
	overload public function optVsReq(a:Int, ?b:Int):Int return 1;
	overload public function optVsReq(a:Int, b:Int):String return "req";
}
class Main {
	static function main() {
		var a = new Arb();
		var dyn:Dynamic = null;
		var r1:String = a.pick(dyn, dyn);
		var r2:Float = a.pick(dyn, 1);
		var r3:Bool = a.pick(dyn, dyn, null);
		var r4:Bool = a.pick(dyn, 1, null);
		var r5:String = a.pick(1, {});
		var r6:Int = a.pick(1, 1.0);
		var r7:String = a.optVsReq(1, 2);
		Sys.println(r1 + "|" + r2 + "|" + r3 + "|" + r4 + "|" + r5 + "|" + r6 + "|" + r7);
	}
}
';
		typeMain(source);

		assertRejected("Null<Int> vs String for Dynamic stays ambiguous", '
class Arb {
	public function new() {}
	overload public function pick(x:Null<Int>):Int return 1;
	overload public function pick(x:String):String return "s";
}
class Main {
	static function main() {
		var a = new Arb();
		var dyn:Dynamic = null;
		a.pick(dyn);
	}
}
', "Ambiguous overload");

		assertRejected("Null<MyClass> vs MyClass for Dynamic stays ambiguous", '
class Box { public function new() {} }
class Arb {
	public function new() {}
	overload public function pick(x:Null<Box>):Int return 1;
	overload public function pick(x:Box):String return "b";
}
class Main {
	static function main() {
		var a = new Arb();
		var dyn:Dynamic = null;
		a.pick(dyn);
	}
}
', "Ambiguous overload");

		assertRejected("non-dominated multi-arg Dynamic penalty stays ambiguous", '
class Arb {
	public function new() {}
	overload public function pick(x:Null<Int>, y:Int, z:Int):Int return 1;
	overload public function pick(x:Int, y:Null<Int>, z:Null<Int>):String return "b";
}
class Main {
	static function main() {
		var a = new Arb();
		var dyn:Dynamic = null;
		a.pick(dyn, dyn, dyn);
	}
}
', "Ambiguous overload");

		assertRejected("genuinely ambiguous overload still rejected", '
class Arb {
	public function new() {}
	overload public function pick(i:Int, f:Float):String return "Int,Float";
	overload public function pick(f:Float, i:Int):String return "Float,Int";
}
class Main {
	static function main() {
		var a = new Arb();
		a.pick(1, 1);
	}
}
', "Ambiguous overload");

		// Rest parameters: `...args:Int` is penalized against `...args:String` for Dynamic,
		// while `...args:Array<Int>` must NOT be double-unwrapped into `Int` and stays ambiguous.
		typeMain('
extern class Arb {
	public function new();
	overload public function restPick(...args:Int):Int;
	overload public function restPick(...args:String):String;
}
class Main {
	static function main() {
		var a = new Arb();
		var dyn:Dynamic = null;
		var s:String = a.restPick(dyn);
		Sys.println(s);
	}
}
');

		assertRejected("rest Array<Int> vs String for Dynamic stays ambiguous", '
extern class Arb {
	public function new();
	overload public function restPick(...args:Array<Int>):Int;
	overload public function restPick(...args:String):String;
}
class Main {
	static function main() {
		var a = new Arb();
		var dyn:Dynamic = null;
		a.restPick(dyn);
	}
}
', "Ambiguous overload");
	}

	static function testOpenReceiverBoundMethodClosure():Void {
		final source = '
class Base<T> {
	public var last:Null<T> = null;
	public function new() {}
	public function put(v:T):T {
		last = v;
		return v;
	}
}
class Sub<T> extends Base<T> {
	public function new() {
		super();
	}
}
class Main {
	static function main() {
		var a = [];
		var f = a.push;
		f(12);
		(a.push)(10);
		var fp:Int->Int = (a.push);
		fp(20);
		var n:Int = a[0] + a[1] + a[2];
		var sub = new Sub();
		var putFn = sub.put;
		var v:Int = putFn(7);
		Sys.println(n + "|" + v + "|" + sub.last);
	}
}
';
		assertJsRuntime(source, "42|7|7\n");

		assertRejected("open receiver bound method closure rejects conflicting second call", '
class Main {
	static function main() {
		var a = [];
		var f = a.push;
		f(12);
		f("bad");
	}
}
', "conflicts with its inferred type");
	}

	static function testPackageQualifiedSecondaryType():Void {
		final modASource = '
package demo;
class ModA {
	public static var items:Array<Dynamic> = [null, demo.Secondary];
}
class Secondary {
	public function new() {}
}
class Sibling {
	public function new() {}
}
private class Hidden {
	public function new() {}
}
';
		final mainSource = '
import demo.ModA;
class Main {
	static function main() {
		var ref:Dynamic = demo.Secondary;
		Sys.println((ModA.items[0] == null) + "|" + (ModA.items[1] == ref));
	}
}
';
		final directSubtypeSource = '
import demo.ModA.Secondary;
class DirectMain {
	static function main() {
		var ref:Dynamic = demo.Secondary;
		Sys.println(ref != null);
	}
}
';
		final usingSource = '
using demo.ModA;
class UsingMain {
	static function main() {
		var ref:Dynamic = demo.Secondary;
		Sys.println(ref != null);
	}
}
';
		final modA = new ResolvedModule("demo.ModA", "demo/ModA.hx", ParserStage.parse(modASource, "demo/ModA.hx"));
		final mainMod = new ResolvedModule("Main", "Main.hx", ParserStage.parse(mainSource, "Main.hx"));
		final directMod = new ResolvedModule("DirectMain", "DirectMain.hx", ParserStage.parse(directSubtypeSource, "DirectMain.hx"));
		final usingMod = new ResolvedModule("UsingMain", "UsingMain.hx", ParserStage.parse(usingSource, "UsingMain.hx"));
		final index = TyperIndex.build([modA, mainMod, directMod, usingMod]);
		final typedA = TyperStage.typeResolvedModule(modA, index);
		final typedMain = TyperStage.typeResolvedModule(mainMod, index);
		final typedDirect = TyperStage.typeResolvedModule(directMod, index);
		final typedUsing = TyperStage.typeResolvedModule(usingMod, index);
		if (typedA.getTypedClasses().length != 4
			|| typedMain.getTypedClasses().length != 1
			|| typedDirect.getTypedClasses().length != 1
			|| typedUsing.getTypedClasses().length != 1)
			throw "expected demo.ModA (4 classes), Main, DirectMain, and UsingMain";

		final directCtx:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: "",
			modulePath: "DirectMain",
			directives: HxModuleDecl.getDirectives(ResolvedModule.getParsed(directMod).getDecl()),
			filePath: "DirectMain.hx",
			position: HxPos.unknown(),
			parameters: []
		};
		final directSecondary = index.resolveTypeDeclaration("demo.Secondary", directCtx);
		if (directSecondary == null || directSecondary.getCanonicalName() != "demo.ModA.Secondary")
			throw "direct subtype import should resolve demo.Secondary";
		if (index.resolveTypeDeclaration("demo.Sibling", directCtx) != null)
			throw "direct subtype import must not expose unimported sibling demo.Sibling";
		final mainCtx:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: "",
			modulePath: "Main",
			directives: HxModuleDecl.getDirectives(ResolvedModule.getParsed(mainMod).getDecl()),
			filePath: "Main.hx",
			position: HxPos.unknown(),
			parameters: []
		};
		if (index.resolveTypeDeclaration("demo.Hidden", mainCtx) != null)
			throw "private secondary type demo.Hidden must stay invisible across modules";
	}

	static function main():Void {
		var failures = 0;
		for (entry in [
			{name: "String Constructible bound", run: testStringConstructibleBound},
			{name: "overload tie-breaking", run: testOverloadTieBreaking},
			{name: "open receiver bound method closure", run: testOpenReceiverBoundMethodClosure},
			{name: "package-qualified secondary type", run: testPackageQualifiedSecondaryType}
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
			throw failures + " slice 4 test group(s) failed";
		Sys.println("STAGE3_UNIT_TYPING_SLICE4:PASS");
	}
}
