import Main.Route;

class WrongResult {
	static function count<K>(route:Route<K, Int>, key:K):Int
		return 0;

	static function main() {
		count(Preview, "west");
	}
}
