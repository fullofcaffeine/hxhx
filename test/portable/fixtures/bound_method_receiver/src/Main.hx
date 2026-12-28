class Counter {
	var value:Int;

	public function new(value:Int) {
		this.value = value;
		Sys.println("created " + value);
	}

	public function next():Int {
		return ++value;
	}
}

class Main {
	static function main():Void {
		var seed = 10;
		final step = new Counter(seed++).next;
		Sys.println("bound " + seed);
		Sys.println(step());
		Sys.println(step());
		Sys.println("after " + seed);
	}
}
