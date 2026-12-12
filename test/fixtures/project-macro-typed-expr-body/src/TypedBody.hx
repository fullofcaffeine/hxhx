import haxe.macro.Expr;
#if macro
import haxe.macro.Context;
import haxe.macro.Type;
import haxe.macro.TypeTools;
#end

/**
	A macro that reads the typed body of `Context.typeExpr` and calls `Context.storeTypedExpr`.
	Both upstream Haxe 4.3.7 and hxhx return real typed expressions and support `storeTypedExpr`.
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
