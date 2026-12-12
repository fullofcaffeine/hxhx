/**
	A function binding itself before its return type is known (`issues/Issue3280`) must not loop
	infinitely or publish an incomplete bind local.
**/
class SelfRecursive {
	static function step(n:Int) {
		if (n <= 0)
			return 0;
		final next = step.bind(n - 1);
		return n;
	}

	static function main() {
		step(2);
	}
}
