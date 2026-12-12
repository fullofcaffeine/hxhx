class UnqualifiedTypeMismatch {
	static inline var NUM = 1;

	static function main() {
		switch ("a") {
			case NUM:
			case _:
		}
	}
}
