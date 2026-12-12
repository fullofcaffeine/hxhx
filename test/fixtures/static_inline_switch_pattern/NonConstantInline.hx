class NonConstProvider {
	static function compute():String
		return "dyn";

	public static inline var NON_CONST = compute();
}

class NonConstantInline {
	static function main() {
		switch ("dyn") {
			case NonConstProvider.NON_CONST:
			case _:
		}
	}
}
