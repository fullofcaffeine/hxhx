/** Abstract root class with no compiled concrete subclass in the program. */
abstract class LonelyBase {
	public final label:String;

	function new(code:Int) {
		label = "lonely:" + Std.string(code);
	}

	public abstract function describe():String;

	public static function accept(value:Null<LonelyBase>):String {
		return value == null ? "lonely:none" : value.describe();
	}
}
