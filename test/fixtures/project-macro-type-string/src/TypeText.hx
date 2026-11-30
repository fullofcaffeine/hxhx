import haxe.macro.Expr;
#if macro
import haxe.macro.Context.*;
#end

/**
	`typeString` is upstream's `unit.HelperMacros.typeString` (tests/unit/src/unit/HelperMacros.hx
	in Haxe 4.3.7): `Context.typeExpr` through the `haxe.macro.Context.*` import, then
	`TypeTools.toString` of the typed expression's type.

	One change: upstream declares the parameter without a type (`typeString(e)`), which upstream
	types as `Expr`. Typing omitted macro parameter annotations in plugin builds is tracked
	separately (`haxe_ocaml-v9f07`), so the parameter here is `e:Expr`.
**/
class TypeText {
	static public macro function typeString(e:Expr) {
		#if macro
		var typed = typeExpr(e);
		var s = haxe.macro.TypeTools.toString(typed.t);
		return macro $v{s};
		#else
		return null;
		#end
	}

	static public macro function inspectTools(clsExpr:Expr, enumExpr:Expr, intExpr:Expr):Expr {
		#if macro
		// Verify `getClass` / `getEnum` follow `Null<T>` automatically and return `null` on `null`,
		// matching upstream Haxe 4.3.7 (`std/haxe/macro/TypeTools.hx`).
		final rawClsType = typeof(clsExpr);
		final followedClsName = haxe.macro.TypeTools.toString(haxe.macro.TypeTools.follow(rawClsType));
		final cls = haxe.macro.TypeTools.getClass(rawClsType);
		final en = haxe.macro.TypeTools.getEnum(typeof(enumExpr));
		final nullClass = haxe.macro.TypeTools.getClass(null) == null ? "null" : "nonnull";
		final nullEnum = haxe.macro.TypeTools.getEnum(null) == null ? "null" : "nonnull";
		final nonClass = try {
			haxe.macro.TypeTools.getClass(typeof(intExpr));
			"unexpected";
		} catch (error:String) {
			error;
		};
		final nonEnum = try {
			haxe.macro.TypeTools.getEnum(typeof(intExpr));
			"unexpected";
		} catch (error:String) {
			error;
		};
		final summary = followedClsName + "|" + cls.name + "|" + en.name + "|" + nullClass + "|" + nullEnum + "|" + nonClass + "|" + nonEnum;
		return macro $v{summary};
		#else
		return null;
		#end
	}
}
