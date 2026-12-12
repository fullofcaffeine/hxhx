import pkg.Consts;

/** Negative control: referencing a nonexistent field on a class in a switch pattern fails closed. */
class MissingFieldPattern {
	static function check(s:String):Int {
		return switch (s) {
			case Consts.DOES_NOT_EXIST: 1;
			case _: 0;
		};
	}

	static function main():Void {
		check("a");
	}
}
