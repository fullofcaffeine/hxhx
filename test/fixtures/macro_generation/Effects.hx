abstract Pair(Int) from Int {
	public static inline function choose(first:Int, second:Int):Int
		return first;

	public inline function op(second:Int):Int
		return this;

	public static inline function f(value:Int = 7):Int
		return value;
}

abstract Label(String) from String {
	public static function toString(value:Label):String
		return "label";
}

abstract Tag(String) from String {
	public static function toString(code:Int):String
		return "wrong";
}

/** Keep the effectful arguments observable even when the helper ignores them. */
class Effects {
	public static function choose(x:Int):Int {
		return Pair.choose(x, {
			x = 10;
			2;
		});
	}

	public static function receiver(r:Pair, other:Pair):Int {
		return r.op({
			r = other;
			1;
		});
	}

	public static function defaults():Int
		return Pair.f(null);

	public static function render(label:Label, tag:Tag):String
		return "x=" + tag + "/" + label;

	public static function loop(c:Bool, n:Int):Int {
		var total = 0;
		if (c)
			for (i in 0...n)
				total += i;
		return total;
	}

	public static function main():Void {
		choose(3);
		receiver(4, 8);
		defaults();
		render("first", "second");
		loop(true, 4);
	}
}
