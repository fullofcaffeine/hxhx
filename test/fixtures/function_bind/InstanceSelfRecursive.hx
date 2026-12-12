/**
	An unannotated instance method binding itself before its return type is known must not loop
	infinitely inside `refinedMethodReferenceType` or publish an incomplete bind local.
**/
class InstanceSelfRecursive {
	public function new() {}

	function step(n:Int) {
		if (n <= 0)
			return 0;
		final next = step.bind(n - 1);
		final viaThis = this.step.bind(n - 1);
		return n;
	}

	static function main() {
		new InstanceSelfRecursive().step(2);
	}
}
