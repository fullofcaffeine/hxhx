enum abstract StrictIntEnum(Int) {
	var A = 1;
}

/** Negative control: `enum abstract(Int)` without `to Int` cannot match an `Int` scrutinee. */
class EnumAbstractNoToInt {
	static function check(n:Int):Int {
		return switch (n) {
			case StrictIntEnum.A: 1;
			case _: 0;
		};
	}

	static function main():Void {
		check(1);
	}
}
