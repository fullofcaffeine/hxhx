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

	/** Type queries return independent snapshots with live metadata handles.
		A missing top-level type raises ThrowSignal(VString(...)) for catch
		(e:String); a missing type inside an existing module raises a nonfatal
		MacroInterpMacroError (haxe.macro.Error). Missing host capabilities
		must fail closed. */
	function getType(name:String):MacroInterpValue;

	/** A missing module raises a nonfatal MacroInterpMacroError, exposed to
		macro code as a positioned haxe.macro.Error. */
	function getModule(name:String):Array<MacroInterpValue>;

	function resolveType(ct:MacroInterpValue, pos:MacroInterpPosInfos):MacroInterpValue;
	function complexTypeToType(ct:MacroInterpValue):MacroInterpValue;
	function typeExpr(expr:MacroInterpValue):MacroInterpValue;
	function storeExpr(expr:MacroInterpValue):MacroInterpValue;
	function storeTypedExpr(typed:MacroInterpValue):MacroInterpValue;
	function makeMonomorph():MacroInterpValue;
	function typeof(expr:MacroInterpValue):MacroInterpValue;
	function follow(t:MacroInterpValue, once:Bool):MacroInterpValue;
	function followWithAbstracts(t:MacroInterpValue, once:Bool):MacroInterpValue;
	function unify(t1:MacroInterpValue, t2:MacroInterpValue):Bool;
	function toComplexType(t:MacroInterpValue):MacroInterpValue;
	function typeToString(t:MacroInterpValue):String;
	function getLocalClass():MacroInterpValue;
	function getLocalType():MacroInterpValue;
	function getExpectedType():MacroInterpValue;
	function getLocalImports():Array<MacroInterpValue>;
	function getLocalVars():StringMap<MacroInterpValue>;
	function defineType(td:MacroInterpValue, moduleDependency:Null<String>):Void;
	function defineModule(modulePath:String, types:Array<MacroInterpValue>, imports:Null<Array<MacroInterpValue>>, usings:Null<Array<MacroInterpValue>>):Void;

	/** Supply an independent syntax tree per call, or null outside a build macro. */
	function getBuildFields():Null<Array<MacroInterpValue>>;

	/** Install both build inputs together and restore the previous scope on exit. */
	function withBuildContext(fields:Array<MacroInterpValue>, localClass:MacroInterpValue, invoke:() -> MacroInterpValue):MacroInterpValue;

	/** A nonfatal MacroInterpMacroError here is a catchable syntax error. */
	function parse(expr:String, pos:MacroInterpPosInfos):MacroInterpValue;

	function parseInlineString(expr:String, pos:MacroInterpPosInfos):MacroInterpValue;
	function getClassPath():Array<String>;
	function resolvePath(file:String):String;
	function addResource(name:String, data:haxe.io.Bytes):Void;
	function getResources():StringMap<haxe.io.Bytes>;

	function keep(path:Null<String>, paths:Null<Array<String>>, recursive:Bool):Void;
	function exclude(pack:String, recursive:Bool):Void;
	function include(pack:String, recursive:Bool, ignore:Null<Array<String>>, classPaths:Null<Array<String>>, strict:Bool):Void;
	function addMetadata(meta:String, className:String, field:Null<String>, isStatic:Bool):Void;
	function addClassPath(path:String):Void;
	function getOutput():String;
	function setOutput(file:String):Void;

	function registerModuleDependency(modulePath:String, externFile:String):Void;

	function addGlobalMetadata(pathFilter:String, meta:String, recursive:Bool, toTypes:Bool, toFields:Bool):Void;

	function onTypeNotFound(cb:String->MacroInterpValue):Void;
	function fireTypeNotFound(name:String):MacroInterpValue;
	function onAfterInitMacros(cb:() -> Void):Void;
	function onAfterTyping(cb:Array<MacroInterpValue>->Void):Void;

	/** Each callback owns its own mutable copy of the generation data. */
	function onGenerate(cb:Array<MacroInterpValue>->Void, persistent:Bool):Void;

	function onAfterGenerate(cb:() -> Void):Void;

	function fireAfterInitMacros():Void;
	function fireAfterTyping(moduleTypes:Array<MacroInterpValue>):Void;
	function fireGenerate(types:Array<MacroInterpValue>):Void;
	function fireAfterGenerate():Void;
}
