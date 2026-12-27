package haxe.macro;

/** Native transport kept separate so standalone tests can supply the wire peer alone. */
@:native("HxHxMacroModuleHost")
@:allow(haxe.macro.Context)
extern class ContextHost {
	@:native("call_host")
	private static function call(request:String):String;
}
