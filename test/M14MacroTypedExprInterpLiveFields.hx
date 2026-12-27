/** Loaded by name so the compiler still owns an unforced field type. */
class M14MacroTypedExprInterpLiveFields<T> {
	public var box:{x:Array<T>, label:String};

	public static function twice(input:Int):Int {
		final local = input + input;
		return local;
	}
}
