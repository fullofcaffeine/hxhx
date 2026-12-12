enum FirstEnum {
	Alpha;
}

enum SecondEnum {
	Beta;
}

class CrossEnumMismatch {
	static function main() {
		final value:FirstEnum = Alpha;
		switch (value) {
			case SecondEnum.Beta:
			case _:
		}
	}
}
