enum abstract Code(Int) {
	var A = 1;

	@:to
	public function toString():String
		return "A";
}

/**
	Negative control: `@:to` conversion methods must NOT admit an `enum abstract` pattern against
	a mismatched scrutinee (`Code should be String`).
**/
class EnumAbstractToMethod {
	static function check(s:String):Int {
		return switch (s) {
			case Code.A: 1;
			case _: 0;
		};
	}

	static function main():Void {
		check("A");
	}
}
