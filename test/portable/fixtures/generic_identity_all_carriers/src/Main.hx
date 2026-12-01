enum Color {
	Red;
	Green;
}

enum Shape {
	Circle(r:Int);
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
	}
}
