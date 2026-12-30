/** A generic method with a two-argument callback, independent of Array's API. */
class Pair {
	final first:Int;
	final second:Int;

	public function new(first:Int, second:Int) {
		this.first = first;
		this.second = second;
	}

	public function transform(f:Int->Int):Pair {
		return new Pair(f(first), f(second));
	}

	public function fold<T>(f:(Int, Int) -> T):T {
		return f(first, second);
	}
}

/** Each receiver, argument and initializer must contribute its bindings exactly once. */
class Main {
	static function main():Void {
		final xs = [1, 2];
		final key = xs.filter(n -> n > 0).map(n -> n + 1);
		Sys.println(key.join(","));
		final ys:Array<Int> = xs.map(a -> a * 2).filter(b -> b > 2).map(c -> c + 3);
		Sys.println(ys.join(","));
		var both = xs.filter(left -> left == 1).concat(ys.map(right -> right - 2));
		Sys.println(both.join(","));
		final blocks = xs.filter(function(n) {
			var keep = n > 0;
			return keep;
		}).map(function(n) {
			final t = n + 1;
			return t;
		});
		Sys.println(blocks.join(","));
		final nested = xs.map(outer -> {
			final inner:Array<Int> = ys.filter(x -> x > outer).map(x -> x + outer);
			var labels = inner.filter(y -> y > 0).map(y -> "v" + y);
			labels[0];
		}).map(value -> value + "!");
		Sys.println(nested.join(","));
		final total = new Pair(2, 5).transform(n -> n + 2).fold((a, b) -> a * 10 + b);
		Sys.println(total);
	}
}
