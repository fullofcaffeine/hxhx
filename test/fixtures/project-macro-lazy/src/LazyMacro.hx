#if macro
import haxe.macro.Expr;
import haxe.macro.Type;
#end

/**
	A macro that constructs a `TLazy` type itself. Both upstream Haxe 4.3.7 and hxhx's native
	Stage3 OCaml plugin compiler represent `haxe.macro.Type.TLazy`'s function payload and expand
	this call identically.
**/
class LazyMacro {
	public static macro function lazyType():haxe.macro.Expr {
		#if macro
		final lazy:Type = TLazy(() -> TDynamic(null));
		return macro $v{lazy != null};
		#else
		return null;
		#end
	}
}
