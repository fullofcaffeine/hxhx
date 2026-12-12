enum SampleColor {
	Red;
	Blue;
}

/** Negative control: qualified enum constructor on a non-enum `String` scrutinee fails closed. */
class EnumOnString {
	static function check(s:String):Int {
		return switch (s) {
			case SampleColor.Red: 1;
			case _: 0;
		};
	}

	static function main():Void {
		check("red");
	}
}
