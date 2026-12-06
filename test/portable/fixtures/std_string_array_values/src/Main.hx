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

abstract MyBool(Bool) {
	public inline function new(v:Bool)
		this = v;
}

abstract MyEnum(Color) {
	public inline function new(v:Color)
		this = v;
}

abstract MyArray(Array<Int>) {
	public inline function new(v:Array<Int>)
		this = v;
}

abstract MyBoolArray(Array<Bool>) {
	public inline function new(v:Array<Bool>)
		this = v;
}

abstract MyString(String) {
	public inline function new(v:String)
		this = v;
}

typedef Ints = Array<Int>;
typedef OptInts = Null<Array<Int>>;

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
		final stringsWithNull:Array<String> = ["a", null, "b"];
		final nullStrings:Array<Null<String>> = ["x", null];
		final singleNullString:Array<String> = [null];
		final nestedStringsWithNull:Array<Array<String>> = [["a", null], [null], null];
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
		final myBools:Array<MyBool> = [new MyBool(true), new MyBool(false)];
		final nullMyBools:Array<Null<MyBool>> = [new MyBool(true), null, new MyBool(false)];
		final myEnums:Array<MyEnum> = [new MyEnum(Red), new MyEnum(Green), new MyEnum(Rgb(5, 6))];
		final nullMyEnums:Array<Null<MyEnum>> = [new MyEnum(Red), null, new MyEnum(Rgb(7, 8))];
		final myStrings:Array<MyString> = [new MyString("m"), null];
		final myArr:MyArray = new MyArray([11, 12]);
		final myArrNull:Null<MyArray> = null;
		final myBoolArrOpt:Null<MyBoolArray> = new MyBoolArray([true, false]);
		final myArrays:Array<MyArray> = [new MyArray([1, 2]), null, new MyArray([3])];
		final doubleNullSome:Null<OptInts> = [13, 14];
		final doubleNullNone:Null<OptInts> = null;
		final nestedDoubleNull:Array<Null<OptInts>> = [[15], null];

		Sys.println("ints=" + Std.string(ints));
		Sys.println("empty=" + Std.string(empty));
		Sys.println("floats=" + Std.string(floats));
		Sys.println("bools=" + Std.string(bools));
		Sys.println("strings=" + Std.string(strings));
		Sys.println("stringsWithNull=" + Std.string(stringsWithNull));
		Sys.println("stringsWithNullJoin=" + stringsWithNull.join("|"));
		Sys.println("nullStrings=" + Std.string(nullStrings));
		Sys.println("singleNullString=" + Std.string(singleNullString));
		Sys.println("nestedStringsWithNull=" + Std.string(nestedStringsWithNull));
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
		Sys.println("myBools=" + Std.string(myBools));
		Sys.println("nullMyBools=" + Std.string(nullMyBools));
		Sys.println("myEnums=" + Std.string(myEnums));
		Sys.println("nullMyEnums=" + Std.string(nullMyEnums));
		Sys.println("myStrings=" + Std.string(myStrings));
		Sys.println("myArr=" + Std.string(myArr));
		Sys.println("myArrNull=" + Std.string(myArrNull));
		Sys.println("myBoolArrOpt=" + Std.string(myBoolArrOpt));
		Sys.println("myArrays=" + Std.string(myArrays));
		Sys.println("doubleNullSome=" + Std.string(doubleNullSome));
		Sys.println("doubleNullNone=" + Std.string(doubleNullNone));
		Sys.println("nestedDoubleNull=" + Std.string(nestedDoubleNull));
		Sys.println("concat=" + ints);
		Sys.println("once=" + Std.string(makeInts()) + ":" + calls);
	}
}
