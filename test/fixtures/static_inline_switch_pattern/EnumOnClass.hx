enum SampleKind {
	Alpha;
	Beta;
}

class HolderObj {
	public function new() {}
}

/** Negative control: qualified enum constructor on a non-enum class instance fails closed. */
class EnumOnClass {
	static function check(obj:HolderObj):Int {
		return switch (obj) {
			case SampleKind.Alpha: 1;
			case _: 0;
		};
	}

	static function main():Void {
		check(new HolderObj());
	}
}
