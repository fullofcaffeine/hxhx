/**
	Two mutually recursive unannotated instance methods binding each other must converge safely
	without infinite recursion or publishing incomplete bind locals.
**/
class MutualRecursive {
	public function new() {}

	function ping(n:Int) {
		if (n <= 0)
			return 0;
		final cb = pong.bind(n - 1);
		return cb();
	}

	function pong(n:Int) {
		if (n <= 0)
			return 1;
		final cb = ping.bind(n - 1);
		return cb();
	}

	static function main() {
		new MutualRecursive().ping(2);
	}
}
