package hxhxmacrohost;

import haxe.macro.Type;

/**
	A bound getter lets the native plugin return nullable typed syntax without
	a nullable closure or a dependency cycle between the two wire decoders.
	The compiler checks the handle's lifetime every time a macro forces it.
**/
class MacroFieldExpression {
	final read:Int->TypedExpr;
	final handle:Int;

	public function new(read:Int->TypedExpr, handle:Int) {
		this.read = read;
		this.handle = handle;
	}

	#if reflaxe_wire_host
	var loaded:Bool = false;
	var body:Null<TypedExpr>;
	#end

	public function get():Null<TypedExpr> {
		#if reflaxe_wire_host
		if (!loaded) {
			body = read(handle);
			loaded = true;
		}
		return body;
		#else
		return read(handle);
		#end
	}

	public static function absent():Null<TypedExpr>
		return null;
}
