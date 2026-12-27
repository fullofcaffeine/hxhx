package haxe.macro;

/** Eval-only request input. The separate no-output build uses the real plugin Context. */
class Context {
	public static var values:Map<String, String> = [];

	public static function defined(name:String):Bool
		return values.exists(name);

	public static function definedValue(name:String):Null<String>
		return values.get(name);

	public static function currentPos():String
		return "host probe";

	public static function warning(message:String, pos:String):Void
		throw message;
}
