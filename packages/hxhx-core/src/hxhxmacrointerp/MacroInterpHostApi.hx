package hxhxmacrointerp;

import haxe.ds.StringMap;

/** Capabilities provided by one macro compilation. Syntax and generation inputs
	stay in the interpreter value domain so a host need not load a compiler. */
interface MacroInterpHostApi {
	function defined(name:String):Bool;
	function definedValue(name:String):Null<String>;
	function getDefines():StringMap<String>;
	function define(flag:String, ?value:String):Void;
	function currentPos():MacroInterpPosInfos;
	function warning(msg:String, pos:MacroInterpPosInfos):Void;
	function info(msg:String, pos:MacroInterpPosInfos):Void;
	function error(msg:String, pos:MacroInterpPosInfos):Void;
	function fatalError(msg:String, pos:MacroInterpPosInfos):Void;
	function getLocalModule():String;
	function getLocalMethod():Null<String>;

	/** Supply an independent syntax tree per call, or null outside a build macro. */
	function getBuildFields():Null<Array<MacroInterpValue>>;

	/** A nonfatal MacroInterpMacroError here is a catchable syntax error. */
	function parse(expr:String, pos:MacroInterpPosInfos):MacroInterpValue;

	function addGlobalMetadata(pathFilter:String, meta:String, recursive:Bool, toTypes:Bool, toFields:Bool):Void;

	/** Each callback owns its own mutable copy of the generation data. */
	function onGenerate(cb:Array<MacroInterpValue>->Void, persistent:Bool):Void;

	function onAfterGenerate(cb:() -> Void):Void;
}
