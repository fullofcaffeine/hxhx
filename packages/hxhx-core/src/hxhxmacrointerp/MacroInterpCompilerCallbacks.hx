package hxhxmacrointerp;

import haxe.io.Bytes;
import haxe.macro.Type;
import haxe.macro.Context.Message;
import haxe.macro.Expr;

/** Compiler-facing capabilities. Every argument and result is a compiler
	or standard-library type. A missing query is an unsupported operation.
	An omitted event registration selects session-driven dispatch for that
	event. A supplied registration delegates scheduling to the compiler. */
typedef MacroInterpCompilerCallbacks = {
	final ?getCallArguments:() -> Null<Array<Expr>>;
	final ?getMessages:() -> Array<Message>;
	final ?filterMessages:(Message->Bool)->Void;

	/** The adapter keeps the interpreted result and unwinds outside this scope. */
	final ?withImports:(Array<String>, Array<String>, () -> Void) -> Void;

	final ?getTypedExpr:Expr->TypedExpr;
	final ?typedToExpr:TypedExpr->Expr;
	final ?registerModuleReuseCall:(String, String) -> Void;
	final ?allowPackage:String->Void;
	final ?nullSafety:(String, haxe.macro.Compiler.NullSafetyMode, Bool) -> Void;
	final ?getConfiguration:() -> Null<MacroInterpCompilerContext.Configuration>;
	final ?defined:String->Bool;
	final ?definedValue:String->Null<String>;

	/** Omission grants no environment access. Called at most once per request. */
	final ?envSnapshot:() -> haxe.ds.StringMap<String>;

	/** Explicitly granted for this request only. */
	final ?fileReads:MacroInterpFileReads;

	final ?getDefines:() -> Map<String, String>;
	final ?define:(String, Null<String>) -> Void;
	final ?currentPos:() -> Position;
	final ?emitTrace:(String, Position) -> Void;
	final ?warning:(String, Position) -> Void;
	final ?info:(String, Position) -> Void;
	final ?error:(String, Position) -> Void;
	final ?fatalError:(String, Position) -> Void;
	final ?getClassPath:() -> Array<String>;
	final ?resolvePath:String->String;
	final ?addClassPath:String->Void;
	final ?getOutput:() -> String;
	final ?setOutput:String->Void;

	final ?getType:String->Null<Type>;
	final ?getModule:String->Null<Array<Type>>;
	final ?resolveType:(ComplexType, Position) -> Type;
	final ?complexTypeToType:ComplexType->Type;
	final ?typeof:Expr->Type;
	final ?typeExpr:Expr->TypedExpr;
	final ?follow:(Type, Bool) -> Type;
	final ?followWithAbstracts:(Type, Bool) -> Type;
	final ?unify:(Type, Type) -> Bool;
	final ?toComplexType:Type->Null<ComplexType>;
	final ?typeToString:Type->String;
	final ?getLocalClass:() -> Null<Ref<ClassType>>;
	final ?getLocalType:() -> Null<Type>;
	final ?getExpectedType:() -> Null<Type>;
	final ?getLocalModule:() -> String;
	final ?getLocalMethod:() -> Null<String>;
	final ?getLocalImports:() -> Array<ImportExpr>;
	final ?getLocalVars:() -> Map<String, Type>;
	final ?getBuildFields:() -> Null<Array<Field>>;
	final ?defineType:(TypeDefinition, Null<String>) -> Void;
	final ?defineModule:(String, Array<TypeDefinition>, Null<Array<ImportExpr>>, Null<Array<TypePath>>) -> Void;
	final ?parse:(String, Position) -> Expr;
	final ?parseInlineString:(String, Position) -> Expr;
	final ?storeTypedExpr:TypedExpr->Expr;
	final ?storeExpr:Expr->Expr;
	final ?makeMonomorph:() -> Type;

	final ?addResource:(String, Bytes) -> Void;
	final ?getResource:String->Null<Bytes>;
	final ?getResources:() -> Map<String, Bytes>;
	final ?keep:(Null<String>, Null<Array<String>>, Bool) -> Void;
	final ?exclude:(String, Bool) -> Void;
	final ?include:(String, Bool, Null<Array<String>>, Null<Array<String>>, Bool) -> Void;
	final ?addMetadata:(String, String, Null<String>, Bool) -> Void;
	final ?addGlobalMetadata:(String, String, Bool, Bool, Bool) -> Void;
	final ?registerModuleDependency:(String, String) -> Void;

	final ?onAfterInitMacros:(() -> Void)->Void;
	final ?onAfterTyping:(Array<ModuleType>->Void)->Void;
	final ?onGenerate:(Array<Type>->Void, Bool)->Void;
	final ?onAfterGenerate:(() -> Void)->Void;
	final ?onTypeNotFound:(String->Null<TypeDefinition>)->Void;
}
