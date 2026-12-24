/**
	TDD regressions for Stage3 typer slice 2 (haxe_ocaml-9sj5p.9.2):
	1. Function values in open/unknown overload argument positions (`new Array().push(function() ...)`).
	2. Literal switch pattern scrutinee inference (`Bool`, `Int`, `Float`, `String`, `Null<T>`).
	3. Expected-return specialization for return-only generic method parameters (`C:{foo:Int}`).
	4. Constraining open receiver type parameters through method-generic parameter bounds (`<A:Array<T>>`).
**/
class M14Stage3UnitTypingSlice2Test {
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

	static function testOpenReceiverFunctionArgs():Void {
		final source = '
class Main {
	static function run(fn:Int->Int):Int return fn(5);
	static function apply(fn) return run(fn);
	static function main() {
		var funs = new Array();
		for (i in 0...4)
			funs.push(function() return i);
		Sys.println(funs[0]() + "," + funs[3]() + "|" + apply(x -> x * 2));
	}
}
';
		assertJsRuntime(source, "0,3|10\n");

		assertRejected("array bound to ()->Int rejects ()->String", '
class Main {
	static function main() {
		var funs = new Array();
		funs.push(function() return 1);
		funs.push(function() return "bad");
	}
}
', "()->String is not compatible with ()->Int");
	}

	static function testLiteralSwitchScrutineeInference():Void {
		final source = '
enum Color { Red; Blue; }
enum Maybe<T> { None; Some(v:T); }
class Main {
	static function main() {
		function switchBool(b):String {
			return switch (b) {
				case true: "yes";
				default: "no";
			}
		}
		function switchStrNull(s):Int {
			return switch (s) {
				case null: 0;
				case "ok": 1;
				default: 2;
			}
		}
		function switchColorNull(c):Int {
			return switch (c) {
				case null: 0;
				case Red: 1;
				case Blue: 2;
			}
		}
		function switchInt(n):String {
			return switch (n) {
				case 1 | 2: "small";
				default: "big";
			}
		}
		function switchGeneric(m:Maybe<Int>):Int {
			return switch (m) {
				case Some(v): v;
				case None: 0;
			}
		}
		Sys.println(switchBool(true) + "," + switchBool(false) + "|" + switchStrNull(null) + "," + switchStrNull("ok") + "," + switchStrNull("x") + "|" + switchColorNull(null) + "," + switchColorNull(Red) + "|" + switchInt(2) + "|" + switchGeneric(Some(7)));
	}
}
';
		assertJsRuntime(source, "yes,no|0,1,2|0,1|small|7\n");

		assertRejected("switch-inferred Bool rejects Int argument", '
class Main {
	static function main() {
		function switchBool(b):String {
			return switch (b) {
				case true: "yes";
				default: "no";
			}
		}
		switchBool(123);
	}
}
', "Int should be Bool");

		assertRejected("switch Int literal first rejects Float literal pattern", '
class Main {
	static function main() {
		function switchNum(n):String {
			return switch (n) {
				case 1: "a";
				case 1.5: "b";
				default: "c";
			}
		}
		switchNum(1);
	}
}
', "Float");
	}

	static function testReturnOnlyGenericSpecialization():Void {
		final source = '
class Helper {
	public function new() {}
	public static function makeStatic<C:{foo:Int}>():C return null;
	public function makeInstance<C:{foo:Int}>():C return null;
}
class Main {
	static function makeLocal<C:{foo:Int}>():C return null;
	static function forwardLocal<C:{foo:Int}>():C return makeLocal();
	static function forwardStatic<C:{foo:Int}>():C return Helper.makeStatic();
	static function forwardInstance<C:{foo:Int}>(h:Helper):C return h.makeInstance();
	static function concreteSub():{foo:Int, bar:String} return makeLocal();
	static function main() {
		var h = new Helper();
		var a:{foo:Int, extra:Bool} = forwardLocal();
		var b:{foo:Int, extra:Bool} = forwardStatic();
		var c:{foo:Int, extra:Bool} = forwardInstance(h);
		var d = concreteSub();
		var localFn = function():{foo:Int, extra:Bool} {
			return makeLocal();
		};
		var e = localFn();
		Sys.println((a == null) + "|" + (b == null) + "|" + (c == null) + "|" + (d == null) + "|" + (e == null));
	}
}
';
		assertJsRuntime(source, "true|true|true|true|true\n");

		assertRejected("return-only generic rejects incompatible caller constraint", '
class Main {
	static function makeLocal<C:{foo:Int}>():C return null;
	static function badForward<D:{bar:String}>():D return makeLocal();
}
', "not compatible");
	}

	static function testMethodBoundReceiverInference():Void {
		final source = '
class Pair<A, B> {
	public var first:A;
	public var second:B;
	public function new(a:A, b:B) {
		first = a;
		second = b;
	}
}
class Holder<T> {
	public function new() {}
	public function bind(v:T):Void {}
	public function check<A:Array<T>>(a:A):Int return a.length;
	public function checkPair<A, B:Pair<A, T>>(a:A, p:B):B return p;
	public function crossBind(x:T, p:Pair<T, Int>):Int {
		var other = new Holder();
		other.checkPair(x, p);
		other.bind(99);
		return p.second;
	}
}
class Main {
	static function main() {
		var h1 = new Holder();
		var n1 = h1.check([1, 2]);
		h1.bind(3);
		var h2 = new Holder();
		h2.bind("hi");
		var n2 = h2.check(["a", "b", "c"]);
		var n3 = h2.crossBind("ok", new Pair("ok", 42));
		Sys.println(n1 + "|" + n2 + "|" + n3);
	}
}
';
		assertJsRuntime(source, "2|3|42\n");

		assertRejected("receiver bound via method constraint rejects conflicting second call", '
class Holder<T> {
	public function new() {}
	public function check<A:Array<T>>(a:A):Int return a.length;
}
class Main {
	static function main() {
		var h = new Holder();
		h.check([1]);
		h.check(["nope"]);
	}
}
', "Constraint check failure");

		assertRejected("open receiver rejects non-matching method bound shape with constraint failure", '
class Holder<T> {
	public function new() {}
	public function check<A:Array<T>>(a:A):Int return a.length;
}
class Main {
	static function main() {
		var h = new Holder();
		h.check(42);
	}
}
', "Constraint check failure");
	}

	static function main():Void {
		var failures = 0;
		for (entry in [
			{name: "open-receiver function args", run: testOpenReceiverFunctionArgs},
			{name: "literal switch scrutinee inference", run: testLiteralSwitchScrutineeInference},
			{name: "return-only generic specialization", run: testReturnOnlyGenericSpecialization},
			{name: "method-bound receiver inference", run: testMethodBoundReceiverInference}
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
			throw failures + " slice 2 test group(s) failed";
		Sys.println("STAGE3_UNIT_TYPING_SLICE2:PASS");
	}
}
