/** Only read process state. The construction probe must never run builds or redirect output. */
class Sys {
	public static function getCwd():String
		return Process.cwd();

	public static function getEnv(key:String):Null<String>
		return Process.env.get(key) ?? null;

	public static function setCwd(path:String):Void
		throw 'Unexpected host directory change to $path';

	public static function command(cmd:String, ?args:Array<String>):Int
		throw 'Unexpected host command $cmd';

	public static function systemName():String
		throw "Unexpected host build";

	public static function stderr():haxe.io.Output
		throw "Unexpected host telemetry";

	public static function println(message:String):Void
		throw message;
}

@:native("process")
private extern class Process {
	static function cwd():String;
	static final env:haxe.DynamicAccess<String>;
}
