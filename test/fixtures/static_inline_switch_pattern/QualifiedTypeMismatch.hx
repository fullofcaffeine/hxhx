import pkg.Consts;

class QualifiedTypeMismatch {
	static function main() {
		switch ("a") {
			case Consts.FORTY_TWO:
			case _:
		}
	}
}
