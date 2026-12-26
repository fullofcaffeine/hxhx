package hxhxmacrohost;

import haxe.ds.StringMap;
import haxe.macro.Expr;
import haxe.macro.Type;

/**
	Base for partial hosts. Override the services the host implements. An unsupported
	query must be distinguishable from a valid empty result, even for nullable types.
**/
class UnsupportedMacroHost implements IMacroHost {
	final hostName:String;

	public function new(hostName:String) {
		this.hostName = hostName;
	}

	function unsupported(method:String):String
		return 'IMacroHost.$method is not supported by $hostName';

	public function defined(name:String):Bool
		throw unsupported("defined");

	public function definedValue(name:String):Null<String>
		throw unsupported("definedValue");

	public function getDefines():StringMap<String>
		throw unsupported("getDefines");

	public function define(flag:String, ?value:String):Void
		throw unsupported("define");

	public function getClassPath():Array<String>
		throw unsupported("getClassPath");

	public function addClassPath(path:String):Void
		throw unsupported("addClassPath");

	public function resolvePath(file:String):String
		throw unsupported("resolvePath");

	public function getOutput():String
		throw unsupported("getOutput");

	public function setOutput(file:String):Void
		throw unsupported("setOutput");

	public function currentPos():Position
		throw unsupported("currentPos");

	public function getPosInfos(p:Position):{min:Int, max:Int, file:String}
		throw unsupported("getPosInfos");

	public function makePosition(inf:{min:Int, max:Int, file:String}):Position
		throw unsupported("makePosition");

	public function error(msg:String, pos:Position):Void
		throw unsupported("error");

	public function fatalError(msg:String, pos:Position):Void
		throw unsupported("fatalError");

	public function warning(msg:String, pos:Position):Void
		throw unsupported("warning");

	public function info(msg:String, pos:Position):Void
		throw unsupported("info");

	public function getType(name:String):Type
		throw unsupported("getType");

	public function getModule(name:String):Array<Type>
		throw unsupported("getModule");

	public function resolveType(t:ComplexType, p:Position):Type
		throw unsupported("resolveType");

	public function typeof(e:Expr):Type
		throw unsupported("typeof");

	public function typeExpr(e:Expr):TypedExpr
		throw unsupported("typeExpr");

	public function follow(t:Type, ?once:Bool):Type
		throw unsupported("follow");

	public function followWithAbstracts(t:Type, ?once:Bool):Type
		throw unsupported("followWithAbstracts");

	public function unify(t1:Type, t2:Type):Bool
		throw unsupported("unify");

	public function toComplexType(t:Null<Type>):Null<ComplexType>
		throw unsupported("toComplexType");

	public function typeToString(t:Type):String
		throw unsupported("typeToString");

	public function getLocalClass():Null<Ref<ClassType>>
		throw unsupported("getLocalClass");

	public function getLocalType():Null<Type>
		throw unsupported("getLocalType");

	public function getExpectedType():Null<Type>
		throw unsupported("getExpectedType");

	public function getLocalModule():String
		throw unsupported("getLocalModule");

	public function getLocalMethod():Null<String>
		throw unsupported("getLocalMethod");

	public function getLocalImports():Array<ImportExpr>
		throw unsupported("getLocalImports");

	public function getLocalVars():StringMap<Type>
		throw unsupported("getLocalVars");

	public function getBuildFields():Array<Field>
		throw unsupported("getBuildFields");

	public function defineType(t:TypeDefinition, ?moduleDependency:String):Void
		throw unsupported("defineType");

	public function defineModule(modulePath:String, types:Array<TypeDefinition>, ?imports:Array<ImportExpr>, ?usings:Array<TypePath>):Void
		throw unsupported("defineModule");

	public function parse(expr:String, pos:Position):Expr
		throw unsupported("parse");

	public function parseInlineString(expr:String, pos:Position):Expr
		throw unsupported("parseInlineString");

	// Keep the implementation parameter clear of OCaml's ignore function.
	public function include(pack:String, ?rec:Bool, ?ignoredPackages:Array<String>, ?classPaths:Array<String>, ?strict:Bool):Void
		throw unsupported("include");

	public function addGlobalMetadata(pathFilter:String, meta:String, ?recursive:Bool, ?toTypes:Bool, ?toFields:Bool):Void
		throw unsupported("addGlobalMetadata");

	public function registerModuleDependency(modulePath:String, externFile:String):Void
		throw unsupported("registerModuleDependency");

	public function onAfterInitMacros(cb:Void->Void):Void
		throw unsupported("onAfterInitMacros");

	public function onAfterTyping(cb:Array<ModuleType>->Void):Void
		throw unsupported("onAfterTyping");

	public function onGenerate(cb:Array<Type>->Void, ?persistent:Bool):Void
		throw unsupported("onGenerate");

	public function onAfterGenerate(cb:Void->Void):Void
		throw unsupported("onAfterGenerate");

	public function onTypeNotFound(cb:String->TypeDefinition):Void
		throw unsupported("onTypeNotFound");

	public function reset():Void
		throw unsupported("reset");
}
