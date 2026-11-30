import haxe.macro.Expr;

/**
	Negative compile-time fixture for the reduced plugin `TypeTools` surface (`haxe_ocaml-0r5ua`):
	calling an unimplemented `TypeTools` helper (`toComplexType`) must fail during plugin build
	with a missing-field error instead of silently returning null or failing at code emission.
**/
class UnsupportedTool {
	public static macro function complex(e:Expr):Expr {
		#if macro
		final typed = haxe.macro.Context.typeExpr(e);
		final ct = haxe.macro.TypeTools.toComplexType(typed.t);
		return macro $v{ct == null ? "null" : "ok"};
		#else
		return null;
		#end
	}
}
