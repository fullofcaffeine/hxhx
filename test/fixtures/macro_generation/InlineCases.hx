/** Distinct expansions of the same helper must not share locals or leak a return. */
class InlineCases {
	static function offset(value:Int):Int
		return value + 2;

	static inline function step(value:Int, delta:Int = 3):Int {
		final adjusted = offset(value);
		return adjusted + delta;
	}

	static inline function pair(value:Int):Int
		return step(value) + step(value, 1);

	static inline function select(first:Int, second:Int):Int
		return first;

	static inline function next(value:Int):Int {
		value++;
		return value;
	}

	static inline function identity(value:Int):Int
		return value;

	// Only the generation test inspects these bodies. Neither should be a root.
	static inline function left(value:Int):Int
		return right(value);

	static inline function right(value:Int):Int
		return left(value);

	public static function ordered(value:Int):Int
		return select(value, value = 8);

	public static function repeated(value:Int):Int {
		step(value);
		final kept = identity;
		return kept(pair(value) + next(value) + value);
	}

	public static function main():Void {
		ordered(2);
		repeated(2);
	}
}
