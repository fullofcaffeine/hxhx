/** Field initialization and an ordinary write must both widen integer values. */
class Gauge {
	public var level:Float = 2;

	public function new() {}
}

class Main {
	static function main() {
		Sys.println("div=" + (1 / 2));

		final mixAdd:Float = 1.5 + 2;
		Sys.println("mix_add=" + mixAdd);

		final mul = 1.5 * 2;
		Sys.println("mul=" + mul);

		final rem = 5.5 % 2;
		Sys.println("mod=" + rem);

		var x:Float = 1;
		x += 2;
		Sys.println("addAssign=" + x);

		x /= 2;
		Sys.println("divAssign=" + x);

		final gauge = new Gauge();
		Sys.println("initial=" + (gauge.level + 0.25));
		final next:Int = 7;
		gauge.level = next;
		Sys.println("assigned=" + (gauge.level + 0.5));

		Sys.println("OK float_ops");
	}
}
