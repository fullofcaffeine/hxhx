package hxhxmacrohost;

import haxe.macro.Type;

/**
	A bound getter lets the native plugin return nullable typed syntax without
	a nullable closure or a dependency cycle between the two wire decoders.
	MacroWireValue checks the lifetime before returning or fetching the body.
**/
class MacroFieldExpression {
	final read:Int->TypedExpr;
	final handle:Int;

	public function new(read:Int->TypedExpr, handle:Int) {
		this.read = read;
		this.handle = handle;
	}

	public function get():Null<TypedExpr>
		return read(handle);

	public static function absent():Null<TypedExpr>
		return null;
}
