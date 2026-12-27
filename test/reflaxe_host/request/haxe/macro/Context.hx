package haxe.macro;

import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrohost.MacroContextWire;

/** Local request input. The separate no-output build uses the real plugin Context. */
class Context {
	public static var values:Map<String, String> = [];
	public static final requests:Array<String> = [];
	public static var unavailable:Null<String>;

	/** The actual plugin Compiler must send exactly one define, only when absent. */
	public static function callHost(request:String):String {
		if (request != MacroContextWire.requestCompilerDefine("target.threaded", "1") || defined("target.threaded"))
			throw "Unexpected host mutation";
		values.set("target.threaded", "1");
		return MacroContextWire.respondUnit();
	}

	public static function getType(name:String):Type {
		requests.push(name);
		if (name == unavailable)
			throw "Type not found";
		return TDynamic(null);
	}

	public static function defined(name:String):Bool
		return values.exists(name);

	public static function definedValue(name:String):Null<String>
		return values.get(name);

	public static function currentPos():Position
		return {file: "host probe", min: 0, max: 0};

	public static function getPosInfos(pos:Position)
		return pos;

	public static function warning(message:String, pos:Position):Void
		throw message;

	public static function error(message:String, pos:Position):Void
		throw message;

	// Empty-module enforcement and terminal type following must not request typing.
	public static function parse(source:String, pos:Position):Expr
		throw "Unexpected parse";

	public static final types = new hxhxmacrohost.MacroTypeWire(callHost, hxhxmacrohost.MacroTypedExprWire.method);

	public static function follow(t:Type, ?once:Bool):Type
		throw "Unexpected follow";

	public static function followWithAbstracts(t:Type, ?once:Bool):Type
		throw "Unexpected followWithAbstracts";

	public static function toComplexType(t:Null<Type>):Null<ComplexType>
		throw "Unexpected toComplexType";

	public static function unify(left:Type, right:Type):Bool
		throw "Unexpected unify";
}
