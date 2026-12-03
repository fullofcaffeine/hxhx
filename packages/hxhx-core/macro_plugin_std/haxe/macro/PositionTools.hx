package haxe.macro;

import haxe.display.Position.Location;
import haxe.macro.Expr;

/**
	hxhx's `haxe.macro.PositionTools` for native project-macro plugins.

	Why this file exists
	- A native project-macro plugin is compiled by hxhx's Stage3 OCaml backend rather than run inside
	  upstream Haxe's eval macro interpreter. Because `packages/hxhx-core/macro_plugin_std` is placed
	  ahead of the Haxe standard library on the plugin classpath, modules here shadow upstream
	  `std/haxe/macro/*` files that would otherwise fail plugin compilation.
	- Upstream `std/haxe/macro/PositionTools.hx` calls `Context.load("position_to_range", 1)` inside
	  `toLocation` and declares `here()` as a `macro` function. Native plugins have no `Context.load`
	  bridge and reject macro-in-macro execution (`Stage3ProjectMacroPlugins`), so compiling upstream
	  `PositionTools` (for example transitively through `using haxe.macro.Tools;`) failed plugin
	  builds.

	What works and what remains unfinished
	- `getInfos(p)` and `make(inf)` delegate directly to `Context.getPosInfos` and
	  `Context.makePosition`, preserving `{min, max, file}` position records.
	- `here(?infos:haxe.PosInfos)` accepts zero arguments at call sites (`PositionTools.here()`) and
	  returns a `Position` built from `infos.fileName` via `Context.makePosition` (`{min: 0, max: 0}`
	  byte offsets, because `haxe.PosInfos` carries file/line rather than exact byte offsets).
	- `toLocation(p)` throws an explicit unsupported error instead of calling `Context.load` or
	  fabricating line/column numbers without access to the compiler's lexer line-break table.
**/
class PositionTools {
	/**
		Return a `Position` for the caller location using Haxe's implicit `haxe.PosInfos`.

		Unlike upstream's `macro public static function here():ExprOf<Position>`, which expands at
		compile time to exact character offsets, this non-macro signature avoids macro-in-macro
		expansion inside native plugins while keeping call sites (`var p = PositionTools.here();`)
		source- and type-compatible.
	**/
	public static function here(?infos:haxe.PosInfos):Position {
		final file = infos == null || infos.fileName == null ? "" : infos.fileName;
		return Context.makePosition({min: 0, max: 0, file: file});
	}

	/** Return the `{min, max, file}` byte-offset record stored in `p`. */
	public static function getInfos(p:Position):{min:Int, max:Int, file:String} {
		return Context.getPosInfos(p);
	}

	/** Construct a `Position` from `{min, max, file}` byte-offset facts. */
	public static function make(inf:{min:Int, max:Int, file:String}):Position {
		return Context.makePosition(inf);
	}

	/**
		Convert `p` to a 1-based line/character `haxe.display.Position.Location`.

		Not supported yet in native project-macro plugins: computing line and character ranges
		requires the compiler's source-file line table (`position_to_range`), and plugins must not
		fabricate synthetic line numbers.
	**/
	public static function toLocation(p:Position):Location {
		if (p == null) {}
		throw "PositionTools.toLocation is not supported in hxhx native macro plugins yet";
	}
}
