package haxe.macro;

import haxe.macro.Expr;

/**
	hxhx's `haxe.macro.ComplexTypeTools` for native project-macro plugins.

	Why this file exists
	- Upstream `std/haxe/macro/ComplexTypeTools.hx` guards `toType` behind `#if macro`. Placing this
	  module in `packages/hxhx-core/macro_plugin_std` alongside `Context.hx` and `TypeTools.hx`
	  exposes the full macro-context `ComplexTypeTools` surface unconditionally for native plugin
	  builds and `--no-output` / `--interp` compile checks.

	What works
	- `toString(c)` delegates to `new Printer().printComplexType(c)`, matching upstream Haxe 4.3.7.
	- `toType(c)` returns `null` when `c == null` and otherwise delegates to
	  `Context.resolveType(c, Context.currentPos())`, matching upstream Haxe 4.3.7.
**/
class ComplexTypeTools {
	/**
		Convert syntax-level type `c` to a Haxe type string using `haxe.macro.Printer`.
	**/
	public static function toString(c:ComplexType):String {
		return new Printer().printComplexType(c);
	}

	/**
		Resolve syntax-level type `c` to a compiler `haxe.macro.Type` via
		`Context.resolveType(c, Context.currentPos())`, or return `null` when `c == null`.
	**/
	public static function toType(c:ComplexType):Null<Type> {
		return c == null ? null : Context.resolveType(c, Context.currentPos());
	}
}
