import pkg.Consts;

/**
	Negative control: a `Null<String>` static inline null constant cannot match an `Int` scrutinee
	(`Null<String> should be Int`).
**/
class NullTypedOnInt {
	static function check(n:Int):Int {
		return switch (n) {
			case Consts.NULL_STR: 1;
			case _: 0;
		};
	}

	static function main():Void {
		check(42);
	}
}
