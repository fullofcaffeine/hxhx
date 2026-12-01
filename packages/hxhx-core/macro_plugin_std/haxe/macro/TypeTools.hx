package haxe.macro;

import haxe.macro.Type;

/**
	hxhx's `haxe.macro.TypeTools` for project-macro plugins (`haxe_ocaml-0r5ua`).

	Why
	- Upstream's `TypeTools` depends on `Context.load(...)` for `toString` and `unify`
	  (`std/haxe/macro/TypeTools.hx`), which only exists in the macro interpreter, and pulls in
	  `Lambda` helpers that are outside the native plugin surface.
	- Putting this reduced, repo-authored class in `packages/hxhx-core/macro_plugin_std` ahead of
	  the standard library matches `Context.hx` and `MacroStringTools.hx`: every method declared
	  here compiles natively and matches upstream Haxe 4.3.7 behavior, while any macro calling an
	  unimplemented `TypeTools` helper fails at plugin compile time instead of falling through to
	  the interpreter-only stdlib implementation or returning `null`.

	What
	- `toString(t)`: asks the compiler host (`type.toString` via `Context.types`) to format `t`
	  using upstream's `s_type` layout (`hxhx.macro.MacroTypeText`).
	- `toComplexType(t)`: delegates to `Context.toComplexType` (`type.toComplexType`).
	- `follow(t, ?once)`: delegates to `Context.follow`.
	- `getClass(t)` / `getEnum(t)`: extracts the referenced `ClassType` / `EnumType`, or throws
	  upstream's `"Class instance expected"` / `"Enum instance expected"` message.
**/
class TypeTools {
	/** Format `t` using the compiler's type printer (`type.toString` host request). */
	public static function toString(t:Type):String
		return Context.types.toString(t);

	/** Convert `t` into a `ComplexType` via `Context.toComplexType`. */
	public static function toComplexType(t:Null<Type>):Null<haxe.macro.Expr.ComplexType>
		return Context.toComplexType(t);

	/** Resolve monomorphs, typedefs, and `Null<T>` via `Context.follow`. */
	public static function follow(t:Type, ?once:Bool):Type
		return Context.follow(t, once);

	/**
		Follow `t` and return the `ClassType` of a `TInst`, `null` when `t == null`, or throw
		`"Class instance expected"`.
	**/
	public static function getClass(t:Type):ClassType {
		if (t == null)
			return null;
		final followed = Context.follow(t, false);
		return switch followed {
			case TInst(c, _): c.get();
			case _: throw "Class instance expected";
		};
	}

	/**
		Follow `t` and return the `EnumType` of a `TEnum`, `null` when `t == null`, or throw
		`"Enum instance expected"`.
	**/
	public static function getEnum(t:Type):EnumType {
		if (t == null)
			return null;
		final followed = Context.follow(t, false);
		return switch followed {
			case TEnum(e, _): e.get();
			case _: throw "Enum instance expected";
		};
	}
}
