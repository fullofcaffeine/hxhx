package hxhxmacrointerp;

import haxe.ds.StringMap;

/** Capabilities provided by one macro compilation. Syntax and generation inputs
	stay in the interpreter value domain so a host need not load a compiler. */
abstract class MacroInterpHostApi {
	abstract public function getCallArguments(?vm:MacroTypedExprInterp):Null<Array<MacroInterpValue>>;

	abstract public function withCallArguments(args:Null<Array<MacroInterpValue>>, invoke:() -> MacroInterpValue):MacroInterpValue;

	abstract public function getMessages(?vm:MacroTypedExprInterp):Array<MacroInterpValue>;

	abstract public function filterMessages(predicate:MacroInterpValue->Bool, ?vm:MacroTypedExprInterp):Void;

	abstract public function withImports(imports:Array<String>, usings:Array<String>, invoke:() -> MacroInterpValue):MacroInterpValue;

	/** Reopen the request-local handle emitted by storeTypedExpr. */
	abstract public function getTypedExpr(expr:MacroInterpValue, ?vm:MacroTypedExprInterp):MacroInterpValue;

	/** Stock Haxe calls the reverse, potentially lossy conversion getTypedExpr. */
	abstract public function typedToExpr(typed:MacroInterpValue):MacroInterpValue;

	abstract public function registerModuleReuseCall(path:String, call:String):Void;

	abstract public function allowPackage(path:String):Void;

	abstract public function nullSafety(path:String, mode:haxe.macro.Compiler.NullSafetyMode, recursive:Bool):Void;

	abstract public function getConfiguration(?vm:MacroTypedExprInterp):MacroInterpValue;

	abstract public function defined(name:String):Bool;

	abstract public function definedValue(name:String):Null<String>;

	/** The request's read-only environment. Enumeration returns a detached copy. */
	abstract public function getEnv(name:String):Null<String>;

	abstract public function environment():StringMap<String>;

	abstract public function fileReads():MacroInterpFileReads;

	abstract public function getDefines():StringMap<String>;

	abstract public function define(flag:String, ?value:String):Void;

	abstract public function currentPos():MacroInterpPosInfos;

	/** Request output is independent of filterable compiler messages. */
	abstract public function emitTrace(msg:String, pos:MacroInterpPosInfos):Void;

	abstract public function warning(msg:String, pos:MacroInterpPosInfos):Void;

	abstract public function info(msg:String, pos:MacroInterpPosInfos):Void;

	abstract public function error(msg:String, pos:MacroInterpPosInfos):Void;

	abstract public function fatalError(msg:String, pos:MacroInterpPosInfos):Void;

	abstract public function getLocalModule():String;

	abstract public function getLocalMethod():Null<String>;

	/** Type queries return independent snapshots with live metadata handles.
		A missing top-level type raises ThrowSignal(VString(...)) for catch
		(e:String); a missing type inside an existing module raises a nonfatal
		MacroInterpMacroError (haxe.macro.Error). Missing host capabilities
		must fail closed. */
	abstract public function getType(name:String):MacroInterpValue;

	/** A missing module raises a nonfatal MacroInterpMacroError, exposed to
		macro code as a positioned haxe.macro.Error. */
	abstract public function getModule(name:String):Array<MacroInterpValue>;

	abstract public function resolveType(ct:MacroInterpValue, pos:MacroInterpPosInfos):MacroInterpValue;

	abstract public function complexTypeToType(ct:MacroInterpValue):MacroInterpValue;

	abstract public function typeExpr(expr:MacroInterpValue):MacroInterpValue;

	abstract public function storeExpr(expr:MacroInterpValue):MacroInterpValue;

	abstract public function storeTypedExpr(typed:MacroInterpValue, ?vm:MacroTypedExprInterp):MacroInterpValue;

	abstract public function makeMonomorph():MacroInterpValue;

	abstract public function typeof(expr:MacroInterpValue):MacroInterpValue;

	abstract public function follow(t:MacroInterpValue, once:Bool):MacroInterpValue;

	abstract public function followWithAbstracts(t:MacroInterpValue, once:Bool):MacroInterpValue;

	abstract public function unify(t1:MacroInterpValue, t2:MacroInterpValue):Bool;

	abstract public function toComplexType(t:MacroInterpValue):MacroInterpValue;

	abstract public function typeToString(t:MacroInterpValue):String;

	abstract public function getLocalClass():MacroInterpValue;

	abstract public function getLocalType():MacroInterpValue;

	abstract public function getExpectedType():MacroInterpValue;

	abstract public function getLocalImports():Array<MacroInterpValue>;

	abstract public function getLocalVars():StringMap<MacroInterpValue>;

	abstract public function defineType(td:MacroInterpValue, moduleDependency:Null<String>):Void;

	abstract public function defineModule(modulePath:String, types:Array<MacroInterpValue>, imports:Null<Array<MacroInterpValue>>,
		usings:Null<Array<MacroInterpValue>>):Void;

	/** Supply an independent syntax tree per call, or null outside a build macro. */
	abstract public function getBuildFields():Null<Array<MacroInterpValue>>;

	/** Install both build inputs together and restore the previous scope on exit. */
	abstract public function withBuildContext(fields:Array<MacroInterpValue>, localClass:MacroInterpValue, invoke:() -> MacroInterpValue):MacroInterpValue;

	/** A nonfatal MacroInterpMacroError here is a catchable syntax error. */
	abstract public function parse(expr:String, pos:MacroInterpPosInfos):MacroInterpValue;

	abstract public function parseInlineString(expr:String, pos:MacroInterpPosInfos):MacroInterpValue;

	abstract public function getClassPath():Array<String>;

	abstract public function resolvePath(file:String):String;

	abstract public function addResource(name:String, data:haxe.io.Bytes):Void;

	/** Copy only the requested entry, leaving unrelated resources untouched. */
	abstract public function getResource(name:String, ?vm:MacroTypedExprInterp):Null<haxe.io.Bytes>;

	/** Return a fresh byte buffer per entry, charged before allocation. */
	abstract public function getResources(?vm:MacroTypedExprInterp):StringMap<haxe.io.Bytes>;

	abstract public function keep(path:Null<String>, paths:Null<Array<String>>, recursive:Bool):Void;

	abstract public function exclude(pack:String, recursive:Bool):Void;

	abstract public function include(pack:String, recursive:Bool, ignored:Null<Array<String>>, classPaths:Null<Array<String>>, strict:Bool):Void;

	abstract public function addMetadata(meta:String, className:String, field:Null<String>, isStatic:Bool):Void;

	abstract public function addClassPath(path:String):Void;

	abstract public function getOutput():String;

	abstract public function setOutput(file:String):Void;

	abstract public function registerModuleDependency(modulePath:String, externFile:String):Void;

	abstract public function addGlobalMetadata(pathFilter:String, meta:String, recursive:Bool, toTypes:Bool, toFields:Bool):Void;

	abstract public function onTypeNotFound(cb:String->MacroInterpValue):Void;

	abstract public function fireTypeNotFound(name:String):MacroInterpValue;

	abstract public function onAfterInitMacros(cb:() -> Void):Void;

	abstract public function onAfterTyping(cb:Array<MacroInterpValue>->Void):Void;

	/** Each callback owns its own mutable copy of the generation data. */
	abstract public function onGenerate(cb:Array<MacroInterpValue>->Void, persistent:Bool):Void;

	abstract public function onAfterGenerate(cb:() -> Void):Void;

	abstract public function fireAfterInitMacros():Void;

	abstract public function fireAfterTyping(moduleTypes:Array<MacroInterpValue>):Void;

	abstract public function fireGenerate(types:Array<MacroInterpValue>):Void;

	abstract public function fireAfterGenerate():Void;
}
