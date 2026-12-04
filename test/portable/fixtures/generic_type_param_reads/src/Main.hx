enum Color {
	Red;
	Green;
	Rgb(r:Int, g:Int, b:Int);
}

abstract MyInt(Int) from Int to Int {
	public inline function new(v:Int)
		this = v;

	public inline function addOne():Int
		return this + 1;
}

abstract MyLabel(String) from String to String {
	public inline function new(v:String)
		this = v;
}

class Holder<T> {
	public var value:T;

	public function new(value:T)
		this.value = value;
}

class PropHolder<T> {
	var stored:T;

	public var value(get, never):T;

	public function new(value:T)
		this.stored = value;

	function get_value():T
		return stored;

	public function peek():T
		return stored;
}

class NumBox<T:Float> {
	public var value:T;

	public function new(value:T)
		this.value = value;

	public function half():Float
		return value / 2;

	public function plusOne():Float
		return value + 1;

	public function neg():Float
		return -value;

	public function gt(limit:Float):Bool
		return value > limit;

	public function branchOrZero(flag:Bool):Float
		return if (flag) value else 0.0;

	public function ternaryPlusOne(flag:Bool):Float
		return (flag ? value : 0.0) + 1.0;

	public function earlyOrZero(flag:Bool):Float {
		if (flag) {
			return value;
		}
		return 0.0;
	}

	public function ltDyn(dyn:Dynamic):Bool
		return value < dyn;

	public function dynLt(dyn:Dynamic):Bool
		return dyn < value;

	public function addDyn(dyn:Dynamic):Float
		return value + dyn;

	public function dynAdd(dyn:Dynamic):Float
		return dyn + value;
}

class IntBox<T:Int> {
	public var value:T;

	public function new(value:T)
		this.value = value;

	public function bump():Int
		return value + 5;

	public function neg():Int
		return -value;

	public function branchOrZero(flag:Bool):Int
		return if (flag) value else 0;

	public function earlyOrZero(flag:Bool):Int {
		if (flag) {
			return value;
		}
		return 0;
	}

	public function ltDyn(dyn:Dynamic):Bool
		return value < dyn;

	public function addDyn(dyn:Dynamic):Int
		return value + dyn;
}

class Main {
	static function describeColor(color:Color):String {
		return switch (color) {
			case Red: "red";
			case Green: "green";
			case Rgb(r, g, b): 'rgb($r,$g,$b)';
		};
	}

	static function pickSecond<T>(first:T, second:T):T
		return second;

	static function unwrapHolder<T>(holder:Holder<T>):T
		return holder.value;

	static function passNullLabel(label:Null<MyLabel>):Null<MyLabel>
		return label;

	static function unwrapNullLabel(label:Null<MyLabel>):String {
		if (label == null)
			return "none";
		final direct:MyLabel = label;
		final asString:String = (label : String);
		return direct + "/" + asString;
	}

	static function main() {
		final m:Map<String, Int> = ["a" => 10, "b" => 20];
		final hm = new Holder<Map<String, Int>>(m);
		Sys.println("map=" + hm.value.get("a") + "," + hm.value.get("b"));

		final hi = new Holder<MyInt>(new MyInt(41));
		Sys.println("abstract_int=" + hi.value.addOne() + "," + (hi.value + 1));

		final hs = new Holder<MyLabel>(new MyLabel("hi"));
		Sys.println("abstract_str=" + hs.value + "!");

		final hni = new Holder<Null<MyInt>>(null);
		final hniSet = new Holder<Null<MyInt>>(new MyInt(7));
		Sys.println("abstract_null=" + Std.string(hni.value) + "," + Std.string(hniSet.value));

		final pi = new PropHolder<Int>(9);
		final pf = new PropHolder<Float>(2.5);
		final pfFromInt = new PropHolder<Float>(3);
		final pb = new PropHolder<Bool>(true);
		final ps = new PropHolder<String>("ok");
		final pa = new PropHolder<MyInt>(new MyInt(12));
		final pm = new PropHolder<Map<String, Int>>(m);
		Sys.println("prop=" + (pi.value + 1) + "," + (pf.value * 2) + "," + (pfFromInt.value * 2) + "," + pb.value + "," + ps.value + ","
			+ pa.value.addOne() + "," + pm.value.get("b"));
		Sys.println("peek=" + (pi.peek() + 2) + "," + (pf.peek() + 0.5) + "," + pb.peek() + "," + ps.peek());

		final nf = new NumBox<Float>(5.0);
		final ni = new NumBox<Int>(4);
		final dFloat:Dynamic = 4.5;
		final dInt:Dynamic = 6;
		Sys.println("num_float=" + nf.half() + "," + nf.plusOne() + "," + nf.neg() + "," + nf.gt(4.5) + "," + nf.gt(5.5));
		Sys.println("num_int=" + ni.half() + "," + ni.plusOne() + "," + ni.neg() + "," + ni.gt(3.5) + "," + ni.gt(4.5));
		Sys.println("num_branch=" + nf.branchOrZero(true) + "," + nf.branchOrZero(false) + "," + ni.branchOrZero(true) + "," + ni.branchOrZero(false) + ","
			+ nf.ternaryPlusOne(true) + "," + ni.ternaryPlusOne(true) + "," + ni.ternaryPlusOne(false));
		Sys.println("num_early="
			+ nf.earlyOrZero(true)
			+ ","
			+ nf.earlyOrZero(false)
			+ ","
			+ ni.earlyOrZero(true)
			+ ","
			+ ni.earlyOrZero(false));
		Sys.println("num_dyn=" + nf.ltDyn(dFloat) + "," + nf.ltDyn(dInt) + "," + nf.dynLt(dFloat) + "," + nf.addDyn(dFloat) + "," + nf.addDyn(dInt) + ","
			+ nf.dynAdd(dFloat) + "," + ni.ltDyn(dFloat) + "," + ni.addDyn(dFloat) + "," + ni.addDyn(dInt) + "," + ni.dynAdd(dInt));

		final ib = new IntBox<Int>(7);
		final ibNeg = new IntBox<Int>(-3);
		Sys.println("int_box=" + ib.bump() + "," + ib.neg() + "," + ibNeg.neg() + "," + ib.branchOrZero(true) + "," + ib.branchOrZero(false) + ","
			+ ib.earlyOrZero(true) + "," + ib.earlyOrZero(false) + "," + ib.ltDyn(dInt) + "," + ib.addDyn(dInt));

		final hcRed = new Holder<Color>(Red);
		final hcRgb = new Holder<Color>(Rgb(1, 2, 3));
		final dColor:Dynamic = Rgb(9, 8, 7);
		final hcDyn = new Holder<Color>(dColor);
		final pcGreen = new PropHolder<Color>(Green);
		final pcRgb = new PropHolder<Color>(Rgb(4, 5, 6));
		final directSwitch = switch (hcRed.value) {
			case Red: "R";
			case Green: "G";
			case Rgb(r, g, b): 'C($r,$g,$b)';
		};
		final propSwitch = switch (pcRgb.value) {
			case Red: "R";
			case Green: "G";
			case Rgb(r, g, b): 'C($r,$g,$b)';
		};
		Sys.println("enum_generic=" + describeColor(hcRed.value) + "," + describeColor(hcRgb.value) + "," + describeColor(hcDyn.value) + ","
			+ describeColor(pcGreen.value) + "," + describeColor(pcRgb.value) + "," + directSwitch + "," + propSwitch);

		Sys.println("static_generic=" + (pickSecond(10, 20) + 1) + "," + (pickSecond(1.5, 2.5) * 2) + "," + pickSecond(false, true) + ","
			+ pickSecond("a", "b") + "," + describeColor(pickSecond(Red, Rgb(7, 8, 9))) + "," + (unwrapHolder(hi).addOne()) + ","
			+ describeColor(unwrapHolder(hcRgb)) + "," + unwrapHolder(hs));

		final hnlNull = new Holder<Null<MyLabel>>(null);
		final hnlSet = new Holder<Null<MyLabel>>(new MyLabel("hi"));
		final pnlSet = new PropHolder<Null<MyLabel>>(new MyLabel("yo"));
		final passedNull:Null<MyLabel> = passNullLabel(hnlNull.value);
		final passedSet:Null<MyLabel> = passNullLabel(hnlSet.value);
		Sys.println("null_label=" + Std.string(passedNull) + "," + Std.string(passedSet) + "," + unwrapNullLabel(passedNull) + ","
			+ unwrapNullLabel(passedSet) + "," + unwrapNullLabel(pnlSet.value));
	}
}
