enum Color {
	Red;
	Green;
	Blue(code:Int);
}

class Holder<T> {
	public var value:T;

	public function new(value:T)
		this.value = value;

	public function describe():String
		return Std.string(this.value);

	public function isBool():Bool
		return Std.isOfType(this.value, Bool);

	public function isInt():Bool
		return Std.isOfType(this.value, Int);

	public function isColor():Bool
		return Std.isOfType(this.value, Color);

	public function enumCtor():String
		return Type.enumConstructor(cast this.value);

	public function enumIsColor():Bool
		return Type.getEnum(cast this.value) == Color;

	public function equalsDyn(other:Dynamic):Bool
		return (this.value : Dynamic) == other;
}

class IntBox<T:Int> {
	public var value:T;

	public function new(value:T)
		this.value = value;

	public function preInc():Int
		return ++this.value;

	public function postInc():Int
		return this.value++;

	public function preDec():Int
		return --this.value;

	public function postDec():Int
		return this.value--;

	public function addInt(delta:Int):Int
		return this.value += delta;

	public function addT(delta:T):Int
		return this.value += delta;

	public function preIncT():T
		return ++this.value;

	public function postIncT():T
		return this.value++;

	public function describeIncT():String {
		final post = this.postIncT();
		final pre = this.preIncT();
		return Std.string(post) + "," + Std.string(pre) + "," + Std.string(this.value);
	}
}

class NumBox<T:Float> {
	public var value:T;

	public function new(value:T)
		this.value = value;

	public function preInc():Float
		return ++this.value;

	public function postInc():Float
		return this.value++;

	public function preDec():Float
		return --this.value;

	public function postDec():Float
		return this.value--;

	public function addT(delta:T):Float
		return this.value += delta;

	public function preIncT():T
		return ++this.value;

	public function postIncT():T
		return this.value++;

	public function describeIncT():String {
		final post = this.postIncT();
		final pre = this.preIncT();
		return Std.string(post) + "," + Std.string(pre) + "," + Std.string(this.value);
	}
}

class Box {
	public var size:Int;

	public function new(size:Int)
		this.size = size;
}

/**
	Verifies simple assignments, expression-value assignments, compound
	assignments (`+=`, `-=`, `*=`), prefix/postfix `++`/`--` (including on
	constrained `T:Int`/`T:Float` fields and nullable/Dynamic holders),
	generic-body runtime inspection for enums and `Null<Bool>`, and
	receiver-before-RHS evaluation order on class type-parameter fields
	(haxe_ocaml-9cqxj.1).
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

	static function showColor(c:Color):String {
		return switch (c) {
			case Red: "Red";
			case Green: "Green";
			case Blue(code): "Blue(" + code + ")";
		}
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
		Sys.println("enum_ctor=" + color.describe() + "," + color.isColor() + "," + color.enumCtor() + "," + color.enumIsColor() + ","
			+ color.equalsDyn(Red) + "," + color.equalsDyn(Green) + "," + showColor(color.value));
		color.value = Green;
		Sys.println("enum=" + (color.value == Green) + "," + color.describe() + "," + color.isColor() + "," + color.enumCtor() + "," + color.enumIsColor()
			+ "," + color.equalsDyn(Green) + "," + color.equalsDyn(Red) + "," + showColor(color.value));
		color.value = Blue(7);
		Sys.println("enum_payload=" + color.describe() + "," + color.isColor() + "," + color.enumCtor() + "," + showColor(color.value));

		final initNullBool:Null<Bool> = true;
		final maybeBool = new Holder<Null<Bool>>(initNullBool);
		Sys.println("null_bool_true=" + maybeBool.describe() + "," + maybeBool.isBool() + "," + maybeBool.isInt() + "," + maybeBool.equalsDyn(true) + ","
			+ maybeBool.equalsDyn(1));
		maybeBool.value = false;
		final rFalse = maybeBool.value;
		Sys.println("null_bool_false=" + (rFalse == false) + "," + maybeBool.describe() + "," + maybeBool.isBool() + "," + maybeBool.isInt() + ","
			+ maybeBool.equalsDyn(false) + "," + maybeBool.equalsDyn(0));
		maybeBool.value = null;
		Sys.println("null_bool_null=" + (maybeBool.value == null) + "," + maybeBool.describe() + "," + maybeBool.isBool() + "," + maybeBool.isInt() + ","
			+ maybeBool.equalsDyn(null) + "," + maybeBool.equalsDyn(false));

		final initNullColor:Null<Color> = Red;
		final maybeColor = new Holder<Null<Color>>(initNullColor);
		final cRedDesc = maybeColor.describe() + "," + maybeColor.isColor() + "," + maybeColor.enumCtor();
		maybeColor.value = Green;
		final cGreen = maybeColor.value;
		final cGreenDesc = maybeColor.describe() + "," + maybeColor.isColor() + "," + maybeColor.enumCtor();
		maybeColor.value = null;
		Sys.println("null_enum=" + cRedDesc + "|" + (cGreen == Green) + "," + showColor(cGreen) + "," + cGreenDesc + "|" + (maybeColor.value == null) + ","
			+ maybeColor.describe());

		final ib = new IntBox<Int>(10);
		final ibPreInc = ib.preInc();
		final ibPostInc = ib.postInc();
		final ibPreDec = ib.preDec();
		final ibPostDec = ib.postDec();
		final ibAddInt = ib.addInt(5);
		final ibAddT = ib.addT(2);
		final ibIncT = ib.describeIncT();
		Sys.println("int_box=" + ibPreInc + "," + ibPostInc + "," + ibPreDec + "," + ibPostDec + "," + ibAddInt + "," + ibAddT + "|" + ibIncT + "," + ib.value);

		final nb = new NumBox<Float>(1.5);
		final nbPreInc = nb.preInc();
		final nbPostInc = nb.postInc();
		final nbPreDec = nb.preDec();
		final nbPostDec = nb.postDec();
		final nbAddT = nb.addT(2.25);
		final nbIncT = nb.describeIncT();
		Sys.println("num_box="
			+ nbPreInc
			+ ","
			+ nbPostInc
			+ ","
			+ nbPreDec
			+ ","
			+ nbPostDec
			+ ","
			+ nbAddT
			+ "|"
			+ nbIncT
			+ ","
			+ nb.value);

		final nullInt = new Holder<Null<Int>>(10);
		nullInt.value += 1;
		final nullIntRet:Null<Int> = (nullInt.value += 2);
		nullInt.value -= 3;
		final nullIntPost = nullInt.value++;
		final nullIntPre = ++nullInt.value;
		Sys.println("null_int_compound=" + nullIntRet + "," + nullIntPost + "," + nullIntPre + "," + nullInt.value);

		final nullFloat = new Holder<Null<Float>>(1.5);
		nullFloat.value += 1.5;
		final nullFloatRet:Null<Float> = (nullFloat.value += 0.5);
		nullFloat.value *= 2.0;
		final nullFloatPost = nullFloat.value++;
		final nullFloatPre = ++nullFloat.value;
		Sys.println("null_float_compound=" + nullFloatRet + "," + nullFloatPost + "," + nullFloatPre + "," + nullFloat.value);

		final dynInt = new Holder<Dynamic>(10);
		dynInt.value += 2;
		final dynIntRet:Dynamic = (dynInt.value += 3);
		final dynFloat = new Holder<Dynamic>(1.25);
		dynFloat.value += 2;
		dynFloat.value += 0.5;
		final dynMixed = new Holder<Dynamic>(10);
		dynMixed.value += 1.5;
		Sys.println("dyn_compound="
			+ dynIntRet
			+ ","
			+ dynInt.value
			+ ","
			+ Std.isOfType(dynInt.value, Int)
			+ "|"
			+ dynFloat.value
			+ "|"
			+ dynMixed.value);

		pick("recv", number).value = rhsInt("rhs", 99);
		Sys.println("order=" + order.join(">") + ":" + number.value);
	}
}
