package hxhxmacrohost;

import haxe.ds.StringMap;
import haxe.macro.Expr;
import haxe.macro.Type;

/**
	Compiler services available to a macro during one request. Both local and
	wire-backed hosts expose Haxe macro values here. The host owns the transport,
	the lifetime of type references and the execution of registered callbacks.
**/
interface IMacroHost {
	public function defined(name:String):Bool;
	public function definedValue(name:String):Null<String>;
	public function getDefines():StringMap<String>;
	public function define(flag:String, ?value:String):Void;

	public function getClassPath():Array<String>;
	public function addClassPath(path:String):Void;
	public function resolvePath(file:String):String;
	public function getOutput():String;
	public function setOutput(file:String):Void;

	public function currentPos():Position;
	public function getPosInfos(p:Position):{min:Int, max:Int, file:String};
	public function makePosition(inf:{min:Int, max:Int, file:String}):Position;
	public function error(msg:String, pos:Position):Void;
	public function fatalError(msg:String, pos:Position):Void;
	public function warning(msg:String, pos:Position):Void;
	public function info(msg:String, pos:Position):Void;

	public function getType(name:String):Type;
	public function getModule(name:String):Array<Type>;
	public function resolveType(t:ComplexType, p:Position):Type;
	public function typeof(e:Expr):Type;
	public function typeExpr(e:Expr):TypedExpr;
	public function follow(t:Type, ?once:Bool):Type;
	public function followWithAbstracts(t:Type, ?once:Bool):Type;
	public function unify(t1:Type, t2:Type):Bool;
	public function toComplexType(t:Null<Type>):Null<ComplexType>;
	public function typeToString(t:Type):String;

	public function getLocalClass():Null<Ref<ClassType>>;
	public function getLocalType():Null<Type>;
	public function getExpectedType():Null<Type>;
	public function getLocalModule():String;
	public function getLocalMethod():Null<String>;
	public function getLocalImports():Array<ImportExpr>;
	public function getLocalVars():StringMap<Type>;
	public function getBuildFields():Array<Field>;
	public function defineType(t:TypeDefinition, ?moduleDependency:String):Void;
	public function defineModule(modulePath:String, types:Array<TypeDefinition>, ?imports:Array<ImportExpr>, ?usings:Array<TypePath>):Void;
	public function parse(expr:String, pos:Position):Expr;
	public function parseInlineString(expr:String, pos:Position):Expr;

	public function include(pack:String, ?rec:Bool, ?ignore:Array<String>, ?classPaths:Array<String>, ?strict:Bool):Void;
	public function addGlobalMetadata(pathFilter:String, meta:String, ?recursive:Bool, ?toTypes:Bool, ?toFields:Bool):Void;
	public function registerModuleDependency(modulePath:String, externFile:String):Void;
	public function onAfterInitMacros(cb:Void->Void):Void;
	public function onAfterTyping(cb:Array<ModuleType>->Void):Void;
	public function onGenerate(cb:Array<Type>->Void, ?persistent:Bool):Void;
	public function onAfterGenerate(cb:Void->Void):Void;
	public function onTypeNotFound(cb:String->TypeDefinition):Void;

	/** Release request state and registrations at teardown, outside nested host scopes. */
	public function reset():Void;
}
