enum abstract StrictEnumForStr(Int) {
	var A = 1;
}

/** Negative control: `enum abstract(Int)` without `to String` cannot match a `String` scrutinee. */
class EnumAbstractNoToString {
	static function check(s:String):Int {
		return switch (s) {
			case StrictEnumForStr.A: 1;
			case _: 0;
		};
	}

	static function main():Void {
		check("a");
	}
}
