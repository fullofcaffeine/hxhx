enum Reading {
	Empty;
	Pair(left:Int, right:Int);
	Single(value:Int);
}

enum OnlyBox {
	Wrap(value:Int);
}

class Main {
	static var total:Int = 0;

	public function new() {}

	public function lower(input:Reading):Int {
		return switch (input) {
			case Pair(left, right): left - right;
			case Single(value): value;
			case Empty: 0;
		};
	}

	static function difference(left:Int, right:Int):Int
		return left - right;

	static function negative(input:Int):Void {
		final integer = -17;
		final decimal = -2.5;
		final minimum = -2147483648;
		final zero = -0.0;
		final expression = -input;
		final sum = -(input + input);
		final folded = -(17);
		final wrapped = -(-2147483648);
	}

	static function grouped(input:Int, a:Int, b:Int):Void {
		final local = -(input);
		final sum = -(a + b);
		final plain = -17;
		final folded = -(17);
		final wrapped = -(-2147483648);
	}

	static function lift(input:Int):Reading {
		var next = input + 1;
		return Pair(input, next);
	}

	static function shift(input:Int):Int->Int {
		var extra = input + 2;
		return (step:Int) -> input + extra + step;
	}

	static function shadow(input:Int):Int->Int
		return function(input:Int):Int return input + 3;

	static function main():Void {
		total += new Main().lower(lift(3));
		total += new Main().lower(Reading.Single(shift(4)(2)));
		total += new Main().lower(Pair(2, 1));
	}

	static function sample(input:Int):Int {
		return switch (lift(input)) {
			case Single(value): value;
			case Pair(_, value): value;
			case _: 0;
		}
	}

	static function first(input:Reading):Int {
		switch input {
			case Pair(value, _):
				return value;
			case Single(value):
				return value;
			case Empty:
				return 0;
		}
	}

	static function oneCaseDefault(input:Reading):Int {
		return switch (input) {
			case Single(value): value;
			case _: 0;
		};
	}

	static function oneCaseVoid(input:Reading):Void {
		switch (input) {
			case Single(value):
				total = value;
			case _:
		}
	}

	static function singleCtor(box:OnlyBox):Int {
		return switch (box) {
			case Wrap(value): value;
		};
	}

	static function allWithDefault(input:Reading):Int {
		return switch (input) {
			case Empty: 0;
			case Pair(left, right): left + right;
			case Single(value): value;
			case _: 9;
		};
	}

	static function duplicateArm(input:Reading):Int {
		return switch (input) {
			case Pair(left, right): left + right;
			case Pair(_, _): 0;
			case Single(value): value;
			case Empty: 1;
		};
	}

	static function pairMultiVar(input:Reading):Int {
		return switch (input) {
			case Pair(left, right):
				var a = left, b = right;
				a - b;
			case _:
				0;
		};
	}

	#if !eval
	static function rawUntyped():Int {
		return untyped __ocaml__("1");
	}
	#end

	static function guarded(input:Reading):Int {
		return switch (input) {
			case Single(value) if (value > 0): value;
			case _: 0;
		};
	}

	static function unbraced(c:Bool, n:Int):Void {
		if (c)
			for (i in 0...n)
				total += i;
	}

	static function guardedLocal(input:Int):Int {
		return switch input {
			case 3 if (total > 0): 1;
			case _:
				final saved = total;
				saved + 2;
		};
	}

	static function pairLocal(a:Reading, b:Reading):Int {
		return switch [a, b] {
			case [Empty, Empty]: 0;
			case _:
				final saved = total;
				saved + 1;
		};
	}
}
