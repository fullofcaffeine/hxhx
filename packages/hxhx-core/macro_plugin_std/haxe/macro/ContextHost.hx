package haxe.macro;

#if reflaxe_host
import haxe.macro.Type;

/** Keep compiler-owned references in the request that produced them. */
typedef StandaloneHooks = {
	final getClassPath:() -> Array<String>;
	final resolvePath:String->String;
	final getModule:String->Array<Type>;
	final typeToString:Type->String;
	final follow:(Type, Bool) -> Type;
	final followWithAbstracts:(Type, Bool) -> Type;
	final toComplexType:Null<Type>->Null<haxe.macro.Expr.ComplexType>;
	final getDefines:() -> Map<String, String>;
	final getMainExpr:() -> Null<TypedExpr>;
	final getResources:() -> Map<String, haxe.io.Bytes>;
}

/** A local graph may only be consulted during its own request, even on failure. */
@:allow(haxe.macro.Context)
@:allow(haxe.macro.TypeTools)
class ContextHost {
	static var transport:Null<String->String>;
	static var hooks:Null<StandaloneHooks>;

	/** Nested requests restore the enclosing transport and typed references together. */
	public static function withRequest(send:String->String, services:Null<StandaloneHooks>, run:() -> Void):Void {
		final previousTransport = transport;
		final previousHooks = hooks;
		transport = send;
		hooks = services;
		try {
			run();
		} catch (error:haxe.Exception) {
			transport = previousTransport;
			hooks = previousHooks;
			throw error;
		}
		transport = previousTransport;
		hooks = previousHooks;
	}

	static function call(request:String):String {
		final send = transport;
		if (send == null)
			throw "macro context: unsupported: no standalone transport";
		return send(request);
	}
}
#else

/** Native transport kept separate so standalone tests can supply the wire peer alone. */
@:native("HxHxMacroModuleHost")
@:allow(haxe.macro.Context)
extern class ContextHost {
	@:native("call_host")
	private static function call(request:String):String;
}
#end
