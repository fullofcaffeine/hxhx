package sample;

/** Keep both arithmetic and string operations in reachable method bodies. */
class Main {
	static final rows = [[1, 2], [3]];

	static function next(value:Int):Int {
		return value + 1;
	}

	static function label(text:String):String {
		return text + "!";
	}

	static function main():Void {
		final count = next(41);
		final message = label("hello");
		final result = Result.Ready(count, message);
	}
}
