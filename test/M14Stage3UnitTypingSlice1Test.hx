/**
	TDD regressions for Stage3 typer slice 1 (haxe_ocaml-9sj5p.9.1):
	1. Array and map literal `@:from` / `@:to` abstract method conversions (typing + JS runtime).
	2. Non-completing `while (true)` and `do-while` loop return flow (positive and negative).
	3. Local function / callback `@:from` / `@:to` abstract method argument conversions (typing + JS runtime).
	4. Partial nominal constraint propagation onto unbound monomorphs (`cast` paired with open container).
**/
class M14Stage3UnitTypingSlice1Test {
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

	static function testArrayAndMapAbstractConversions():Void {
		final arraySource = '
abstract BoxedLabel(String) {
	inline function new(value:String) this = value;
	@:from public static function fromText(s:String):BoxedLabel return new BoxedLabel("L:" + s);
	@:to public function toLen():Int return this.length;
	public function raw():String return this;
}
class Main {
	static function main() {
		var items:Array<BoxedLabel> = ["alpha", "beta"];
		var lengths:Array<Int> = [items[0], items[1]];
		var maybeText:Null<String> = "hi";
		var fromNullable:Array<BoxedLabel> = [maybeText];
		var nullableItems:Array<Null<BoxedLabel>> = ["ok", null];
		Sys.println(items[0].raw() + "," + items[1].raw() + "|" + lengths[0] + "," + lengths[1] + "|" + fromNullable[0].raw() + "|" + nullableItems[0].raw() + "|" + (nullableItems[1] == null));
	}
}
';
		assertJsRuntime(arraySource, "L:alpha,L:beta|7,6|L:hi|L:ok|true\n");

		final mapSource = '
abstract BoxedLabel(String) {
	inline function new(value:String) this = value;
	@:from public static function fromText(s:String):BoxedLabel return new BoxedLabel("L:" + s);
	public function raw():String return this;
}
class Main {
	static function main() {
		var table:Map<String, BoxedLabel> = ["k" => "val"];
		var item = table.get("k");
		Sys.println(item == null ? "null" : item.raw());
	}
}
';
		typeMain(mapSource);

		assertRejected("array literal rejects undeclared abstract conversion", '
abstract BoxedLabel(String) {
	inline function new(value:String) this = value;
	@:from public static function fromText(s:String):BoxedLabel return new BoxedLabel(s);
}
class Main {
	static function main() {
		var bad:Array<BoxedLabel> = [123];
	}
}
', "not compatible");
	}

	static function testLoopReturnFlow():Void {
		final source = '
class Main {
	static function whileTrueRet():String {
		while (true) {
			return "looped";
		}
	}
	static function whileTrueInnerBreak(flag:Bool):String {
		while (true) {
			while (flag) {
				break;
			}
			return "inner";
		}
	}
	static function doWhileFalseRet():String {
		do {
			return "doOnce";
		} while (false);
	}
	static function doWhileFlagRet(flag:Bool):String {
		do {
			return "doFlag";
		} while (flag);
	}
	static function whileTrueEmpty():String {
		while (true) {}
	}
	static function doWhileTrueEmpty():String {
		do {} while (true);
	}
	static function lambdaWhileTrue():String {
		var fn = function():String {
			while (true) {
				return "lam";
			}
		};
		return fn();
	}
	static function doWhileContinueExits():String {
		do {
			continue;
		} while (false);
		return "afterContinue";
	}
	static function doWhileBreakBeforeThrowCond(flag:Bool):String {
		do {
			if (flag)
				break;
			return "inLoop";
		} while (throw "boom");
		return "afterBreak";
	}
	static function main() {
		Sys.println(whileTrueRet() + "|" + whileTrueInnerBreak(true) + "|" + doWhileFalseRet() + "|" + doWhileFlagRet(false) + "|" + lambdaWhileTrue() + "|" + doWhileContinueExits() + "|" + doWhileBreakBeforeThrowCond(true));
	}
}
';
		assertJsRuntime(source, "looped|inner|doOnce|doFlag|lam|afterContinue|afterBreak\n");

		assertRejected("do-while(false) with bare continue needs return", '
class Main {
	static function f():String {
		var fn = function():String {
			do {
				continue;
			} while (false);
		};
		return fn();
	}
}
', "Missing return: String");

		assertRejected("while(true) with conditional break needs return", '
class Main {
	static function f(flag:Bool):String {
		var fn = function():String {
			while (true) {
				if (flag) break;
				return "no";
			}
		};
		return fn();
	}
}
', "Missing return: String");

		assertRejected("while(true) with trailing syntactic break needs return", '
class Main {
	static function f():String {
		var fn = function():String {
			while (true) {
				return "no";
				break;
			}
		};
		return fn();
	}
}
', "Missing return: String");

		assertRejected("while(true) with switch break needs return", '
class Main {
	static function f(n:Int):String {
		var fn = function():String {
			while (true) {
				switch (n) {
					case 0: break;
					case _: return "no";
				}
			}
		};
		return fn();
	}
}
', "Missing return: String");

		assertRejected("do-while(true) with break needs return", '
class Main {
	static function f(flag:Bool):String {
		var fn = function():String {
			do {
				if (flag) break;
				return "no";
			} while (true);
		};
		return fn();
	}
}
', "Missing return: String");

		assertRejected("while((true)) parenthesized literal needs return", '
class Main {
	static function f():String {
		var fn = function():String {
			while ((true)) {
				return "no";
			}
		};
		return fn();
	}
}
', "Missing return: String");
	}

	static function testCallbackAbstractConversions():Void {
		final source = '
abstract TagInt(Int) {
	inline function new(v:Int) this = v;
	@:from public static function fromInt(n:Int):TagInt return new TagInt(n * 10);
	@:to public function toText():String return "T" + this;
}
class Main {
	static function main() {
		inline function render(a:TagInt, suffix:String):String {
			return a.toText() + suffix;
		}
		function showText(s:String):String {
			return "[" + s + "]";
		}
		var t:TagInt = 4;
		var maybeTag:Null<TagInt> = 5;
		var texts:Array<String> = [maybeTag];
		Sys.println(render(7, "!") + "|" + showText(t) + "|" + showText(maybeTag) + "|" + texts[0]);
	}
}
';
		assertJsRuntime(source, "T70!|[T40]|[T50]|T50\n");

		assertRejected("callback rejects incompatible abstract argument", '
abstract TagInt(Int) {
	inline function new(v:Int) this = v;
	@:from public static function fromInt(n:Int):TagInt return new TagInt(n);
}
class Main {
	static function main() {
		function render(a:TagInt):Void {}
		render("nope");
	}
}
', "String to Main.TagInt");
	}

	static function testPartialNominalUncheckedCast():Void {
		final source = '
class Box<T> {
	public function new() {}
}
class Main {
	static function boxOf<T>(v:T):Box<T> return new Box<T>();
	static function pair<T>(a:T, b:T, ?tag:String) {
		if (a == null && b == null && tag != null)
			Sys.println(tag);
	}
	static function main() {
		pair(cast Array, Type.resolveClass("Array"));
		pair(cast Array, Type.getClass([]));
		pair(cast Array, Type.getClass([1]));
		pair(cast new Box<Int>(), boxOf([]));
		Sys.println("ok");
	}
}
';
		typeMain(source);
	}

	static function main():Void {
		var failures = 0;
		for (entry in [
			{name: "array/map abstract conversions", run: testArrayAndMapAbstractConversions},
			{name: "loop return flow", run: testLoopReturnFlow},
			{name: "callback abstract conversions", run: testCallbackAbstractConversions},
			{name: "partial nominal unchecked cast", run: testPartialNominalUncheckedCast}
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
			throw failures + " slice 1 test group(s) failed";
		Sys.println("STAGE3_UNIT_TYPING_SLICE1:PASS");
	}
}
