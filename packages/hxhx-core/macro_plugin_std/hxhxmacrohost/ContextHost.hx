package hxhxmacrohost;

/** The native host call; `HxHxMacroModuleHost.call_host` passes the strings through unread. */
@:native("HxHxMacroModuleHost")
extern class ContextHost {
	@:native("call_host")
	public static function call(request:String):String;
}
