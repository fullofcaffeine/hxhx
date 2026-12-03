enum Color {
	Red;
	Green;
}

enum Shape {
	Circle(r:Int);
}

class Base {
	public var a:Int;

	public function new(a:Int) {
		this.a = a;
	}
}

class Child extends Base {
	public var b:Int;

	public function new(a:Int, b:Int) {
		super(a);
		this.b = b;
	}
}

class Box {
	public var n:Int;

	public function new(n:Int) {
		this.n = n;
	}
}

class Main {
	static function same<T>(x:T):T {
		return x;
	}

	static function callCallback(f:(Int->Int)->(Int->Int), x:Int->Int):Int->Int {
		return f(x);
	}

	static function makeAdder(delta:Int):Int->Int {
		return (n:Int) -> n + delta;
	}

	static function parenStaticAdder(delta:Int):Int->Int {
		return (makeAdder)(delta);
	}

	static function takeDyn(x:Dynamic):Dynamic
		return x;

	static function takeAny(x:Any):Any
		return x;

	static function takeFloat(x:Float):Float
		return x;

	static function takeNullFloat(x:Null<Float>):Null<Float>
		return x;

	static function takeBase(x:Base):Base
		return x;

	static function takeStruct(x:{n:Int}):{n:Int}
		return x;

	static function takeNullFn(x:Null<Int->Int>):Null<Int->Int>
		return x;

	static function takeFn(x:Int->Int):Int->Int
		return x;

	static function showColor(c:Null<Color>):String {
		return switch (c) {
			case null: "null";
			case Red: "Red";
			case Green: "Green";
		}
	}

	static function showShape(s:Shape):String {
		return switch (s) {
			case Circle(r): "Circle(" + r + ")";
		}
	}

	static function main():Void {
		Sys.println("int=" + same(7));
		Sys.println("bool=" + same(true));
		Sys.println("string=" + same("hi"));
		Sys.println("float=" + same(1.5));

		final ni:Null<Int> = 9;
		final niNull:Null<Int> = null;
		Sys.println("null_int=" + same(ni) + "|" + same(niNull));

		final nf:Null<Float> = 2.5;
		final nfNull:Null<Float> = null;
		Sys.println("null_float=" + same(nf) + "|" + same(nfNull));

		final nb:Null<Bool> = true;
		final nbNull:Null<Bool> = null;
		Sys.println("null_bool=" + same(nb) + "|" + same(nbNull));

		final nc:Null<Color> = Red;
		final ncNull:Null<Color> = null;
		Sys.println("enum="
			+ showColor(same(Green))
			+ "|"
			+ showShape(same(Circle(3)))
			+ "|"
			+ showColor(same(nc))
			+ "|"
			+ showColor(same(ncNull)));

		final b = same(new Box(42));
		Sys.println("class=" + b.n);

		final o = same({a: 11});
		Sys.println("anon=" + o.a);

		final xs = same([1, 2, 3]);
		Sys.println("array=" + xs.join(","));

		final f = same((n:Int) -> n + 10);
		Sys.println("fn=" + f(5));

		final d1:Dynamic = "ok";
		final d2:Dynamic = 99;
		Sys.println("dyn=" + Std.string(same(d1)) + "|" + Std.string(same(d2)));

		final wrapped = callCallback(g -> g, n -> n + 1);
		Sys.println("ho_cb=" + wrapped(4));

		// Mixed source/result generic instantiations (Dynamic/Any boxing, widening, upcast, structural, Null<Fn>).
		final dynBool = takeDyn(same(true));
		final anyBool = takeAny(same(true));
		final dynInt = takeDyn(same(7));
		final dynEnum = takeDyn(same(Red));
		final dynNullEnum = takeDyn(same(nc));
		final dynBox = takeDyn(same(new Box(55)));
		final dynFn = takeDyn(same(f));
		final boxFromDyn:Box = dynBox;
		Sys.println("mixed_dyn=" + Std.string(dynBool) + "|" + Std.string(anyBool) + "|" + Std.string(dynInt) + "|" + Std.string(dynEnum) + "|"
			+ Std.string(dynNullEnum) + "|" + Std.string(boxFromDyn.n) + "|" + Std.string(Reflect.callMethod(null, dynFn, [6])));

		final wideFloat = takeFloat(same(7));
		final wideNullFloat = takeNullFloat(same(ni));
		final wideNullFloatNull = takeNullFloat(same(niNull));
		Sys.println("widen=" + (wideFloat + 0.5) + "|" + wideNullFloat + "|" + wideNullFloatNull);

		final asBase = takeBase(same(new Child(3, 4)));
		final asStruct = takeStruct(same(new Box(77)));
		Sys.println("upcast_struct=" + asBase.a + "|" + asStruct.n);

		final nfCb = takeNullFn(same((n:Int) -> n + 2));
		final unboxedCb = takeFn(same(nfCb));
		final parenCb = parenStaticAdder(8);
		Sys.println("cb_extra=" + unboxedCb(10) + "|" + parenCb(3));
	}
}
