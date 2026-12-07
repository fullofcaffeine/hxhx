package;

/** Typed source cases used by the array-read planning contract. */
class ArrayReadCases {
	static var events:Array<String> = [];

	static function makeValues():Array<Int> {
		events.push("receiver");
		return [10, 20, 30];
	}

	static function makeIndex():Int {
		events.push("index");
		return 1;
	}

	public static function ordered():Int {
		return makeValues()[makeIndex()];
	}

	public static function assignmentTarget():Int {
		final values = [1, 2];
		values[0] = 4;
		return values[0];
	}

	public static function updateTarget():Int {
		final values = [1, 2];
		values[0]++;
		return values[0];
	}

	public static function dynamicRead():Dynamic {
		final values:Dynamic = [10, 20];
		return values[1];
	}

	public static function callableRead(callbacks:Array<String->Int>):Int {
		return callbacks[0]("hxhx");
	}

	public static function guardedNullableIndex(values:Array<Int>, index:Null<Int>):Int {
		if (index != null)
			return values[index];
		return -1;
	}

	public static function floatRead(values:Array<Float>):Float {
		return values[2];
	}

	public static function boolRead(values:Array<Bool>):Bool {
		return values[2];
	}

	public static function nullableIntRead(values:Array<Null<Int>>):Null<Int> {
		return values[2];
	}

	public static function stringRead(values:Array<String>):String {
		return values[2];
	}
}
