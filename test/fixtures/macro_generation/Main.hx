class Main {
	static function main():Void {
		final base = new Tally(2);
		final result = StaticOnlySub.f();
		final instance = new Child(3);
	}
}

class Tally {
	public function new(x:Int) {}
}

class DeadSub extends Tally {
	final y:Int = 9;
}

class StaticOnlySub extends Tally {
	public static function f():Int
		return 1;
}

extern class ExternBase {
	public function new(n:Int);
}

class Middle extends ExternBase {}
class Child extends Middle {}

class Hidden {
	private function new(x:Int) {}
}

class Restricted extends Hidden {}

class Initial {
	final x:Int = 4;
}

class Box<S> {
	@:marker public function new<U>(items:S, count:Int = 5, ?limit:Int, ?extra:U) {}
}

class Applied<T> extends Box<Array<T>> {}

class Features {
	@:ifFeature("Main.main") public static function first():Int
		return 1;

	@:ifFeature("Features.first") public static var value:Int = 2;
	@ifFeature("Main.main") public static var alternate:Int = 3;

	@:ifFeature("Main.main") public static function spaced():Int
		return 4;

	@:ifFeature("Missing.*") public static function unused():Int
		return 5;
}

@:ifFeature("Missing.*", "Features.value")
class Enabled {
	public var field:Int = 2;

	public function new() {}

	public static function method():Int
		return 6;
}

@:ifFeature("Missing.*")
class Disabled {
	public static var field:Int = 7;
}
