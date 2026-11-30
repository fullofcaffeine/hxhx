enum Color {
	Red;
	Green;
}

class Holder<T> {
	public var value:T;

	public function new(value:T)
		this.value = value;
}

class Box {
	public var size:Int;

	public function new(size:Int)
		this.size = size;
}

/**
	Verifies simple assignments, expression-value assignments, compound
	assignments (`+=`, `-=`, `*=`), prefix/postfix `++`/`--`, and receiver-before-RHS
	evaluation order on class type-parameter fields at concrete types (haxe_ocaml-9cqxj.1).
**/
class Main {
	static var order:Array<String> = [];

	static function pick<T>(label:String, h:Holder<T>):Holder<T> {
		order.push(label);
		return h;
	}

	static function rhsInt(label:String, v:Int):Int {
		order.push(label);
		return v;
	}

	static function main() {
		final number = new Holder<Int>(42);
		number.value = 5;
		final retInt:Int = (number.value = 10);
		final compInt:Int = (number.value += 3);
		final subInt:Int = (number.value -= 2);
		final postInc:Int = number.value++;
		final preInc:Int = ++number.value;
		final postDec:Int = number.value--;
		final preDec:Int = --number.value;
		Sys.println("int="
			+ retInt
			+ ","
			+ compInt
			+ ","
			+ subInt
			+ ","
			+ postInc
			+ ","
			+ preInc
			+ ","
			+ postDec
			+ ","
			+ preDec
			+ ","
			+ number.value);

		final ratio = new Holder<Float>(1.5);
		final retFloat:Float = (ratio.value = 2.5);
		ratio.value += 1.25;
		ratio.value *= 2.0;
		Sys.println("float=" + retFloat + "," + ratio.value);

		final flag = new Holder<Bool>(true);
		final retBool:Bool = (flag.value = false);
		Sys.println("bool=" + retBool + "," + flag.value);
		final asDyn:Dynamic = flag.value;
		Sys.println("bool_dyn=" + Std.string(asDyn) + "," + Std.isOfType(asDyn, Bool));

		final text = new Holder<String>("hello");
		final retStr:String = (text.value = "world");
		text.value += "!";
		Sys.println("string=" + retStr + "," + text.value + "," + text.value.length);

		final items = new Holder<Array<Int>>([1, 2]);
		items.value = [10, 20];
		items.value.push(30);
		Sys.println("array=" + items.value.join(","));

		final fn = new Holder<Int->Int>(x -> x + 1);
		fn.value = x -> x * 7;
		Sys.println("fn=" + fn.value(6));

		final box = new Holder<Box>(new Box(1));
		box.value = new Box(9);
		Sys.println("box=" + box.value.size);

		final color = new Holder<Color>(Red);
		color.value = Green;
		Sys.println("enum=" + (color.value == Green));

		final maybeBool = new Holder<Null<Bool>>(true);
		maybeBool.value = false;
		final rFalse = maybeBool.value;
		maybeBool.value = null;
		Sys.println("null_bool=" + (rFalse == false) + "," + (maybeBool.value == null));

		final maybeColor = new Holder<Null<Color>>(Red);
		maybeColor.value = Green;
		final cGreen = maybeColor.value;
		maybeColor.value = null;
		Sys.println("null_enum=" + (cGreen == Green) + "," + (maybeColor.value == null));

		pick("recv", number).value = rhsInt("rhs", 99);
		Sys.println("order=" + order.join(">") + ":" + number.value);
	}
}
