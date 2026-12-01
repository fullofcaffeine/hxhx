import haxe.macro.Expr;
#if macro
import haxe.macro.Context;
import haxe.macro.Type;
import haxe.macro.TypeTools;
#end

/**
	A macro that reads the typed body of `Context.typeExpr`. Upstream gives the typed expression,
	so `describe` prints `typed body`. hxhx gives the type with a placeholder body
	(`TIdent("<hxhx:typed-expr-body-unsupported>")`), so the program prints that marker, and the
	compile counts each placeholder (`macro_typed_expr_body_placeholder`). `store` calls
	`storeTypedExpr`, which hxhx answers as unsupported and counts (`macro_context_unsupported`).
**/
class TypedBody {
	public static macro function describe(e:Expr):Expr {
		#if macro
		final typed = Context.typeExpr(e);
		final body = switch typed.expr {
			case TIdent(name): "TIdent(" + name + ")";
			case _: "typed body";
		}
		return macro $v{body + " : " + TypeTools.toString(typed.t)};
		#else
		return null;
		#end
	}

	/** `storeTypedExpr` needs the typed body too: hxhx answers it as an unsupported Context service. */
	public static macro function store(e:Expr):Expr {
		#if macro
		final result = try {
			Context.storeTypedExpr(Context.typeExpr(e));
			"stored";
		} catch (error:String) {
			"not stored: " + error;
		}
		return macro $v{result};
		#else
		return null;
		#end
	}
}
