import pkg.Consts;

class PrivateCrossClass {
	static function main() {
		switch ("secret") {
			case Consts.SECRET:
			case _:
		}
	}
}
