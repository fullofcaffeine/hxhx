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
}

class IntBox<T:Int> {
	public var value:T;

	public function new(value:T)
		this.value = value;

	public function bump():Int
		return value + 5;
}

class Main {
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
		Sys.println("num_float=" + nf.half() + "," + nf.plusOne() + "," + nf.neg() + "," + nf.gt(4.5) + "," + nf.gt(5.5));
		Sys.println("num_int=" + ni.half() + "," + ni.plusOne() + "," + ni.neg() + "," + ni.gt(3.5) + "," + ni.gt(4.5));

		final ib = new IntBox<Int>(7);
		Sys.println("int_box=" + ib.bump());
	}
}
