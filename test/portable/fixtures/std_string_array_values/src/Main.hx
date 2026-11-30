enum Color {
	Red;
	Green;
	Rgb(r:Int, g:Int);
}

class Item {
	final label:String;

	public function new(label:String) {
		this.label = label;
	}

	public function toString():String {
		return "Item(" + label + ")";
	}
}

typedef Ints = Array<Int>;

class Main {
	static var calls = 0;

	static function makeInts():Array<Int> {
		calls += 1;
		return [calls, calls + 1];
	}

	static function main() {
		final ints:Array<Int> = [1, 2];
		final empty:Array<Int> = [];
		final floats:Array<Float> = [1.0, 2.5];
		final bools:Array<Bool> = [true, false];
		final strings:Array<String> = ["a", "b"];
		final nullInts:Array<Null<Int>> = [1, null, 2];
		final nullBools:Array<Null<Bool>> = [true, null, false];
		final colors:Array<Color> = [Red, Green, Rgb(1, 2)];
		final nullColors:Array<Null<Color>> = [Red, null, Rgb(3, 4)];
		final nestedInts:Array<Array<Int>> = [[1, 2], [], [3]];
		final nestedBools:Array<Array<Bool>> = [[true, false], null];
		final dyn:Array<Dynamic> = [1, true, "hi", null];
		final items:Array<Item> = [new Item("x"), new Item("y")];
		final nullArr:Array<Int> = null;
		final optSome:Null<Array<Int>> = [7, 8];
		final optNull:Null<Array<Int>> = null;
		final alias:Ints = [9, 10];

		Sys.println("ints=" + Std.string(ints));
		Sys.println("empty=" + Std.string(empty));
		Sys.println("floats=" + Std.string(floats));
		Sys.println("bools=" + Std.string(bools));
		Sys.println("strings=" + Std.string(strings));
		Sys.println("nullInts=" + Std.string(nullInts));
		Sys.println("nullBools=" + Std.string(nullBools));
		Sys.println("colors=" + Std.string(colors));
		Sys.println("nullColors=" + Std.string(nullColors));
		Sys.println("nestedInts=" + Std.string(nestedInts));
		Sys.println("nestedBools=" + Std.string(nestedBools));
		Sys.println("dyn=" + Std.string(dyn));
		Sys.println("items=" + Std.string(items));
		Sys.println("nullArr=" + Std.string(nullArr));
		Sys.println("optSome=" + Std.string(optSome));
		Sys.println("optNull=" + Std.string(optNull));
		Sys.println("alias=" + Std.string(alias));
		Sys.println("concat=" + ints);
		Sys.println("once=" + Std.string(makeInts()) + ":" + calls);
	}
}
