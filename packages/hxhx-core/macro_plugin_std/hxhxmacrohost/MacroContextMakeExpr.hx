package hxhxmacrohost;

import haxe.macro.Expr;

/**
	Pure-Haxe value-to-`Expr` converter backing `haxe.macro.Context.makeExpr` in native project-macro
	plugins.

	Why this lives in a separate `hxhxmacrohost` module inside `macro_plugin_std`
	- A macro plugin's runtime `Dynamic` value lives inside the plugin process and cannot cross the
	  `MacroContextWire` string protocol to the compiler.
	- Inside `package haxe.macro` (where `Context.hx` lives), the unqualified identifier `Type`
	  refers to `haxe.macro.Type` instead of the standard runtime reflection class `Type`. Placing
	  this helper in `package hxhxmacrohost` keeps top-level `Type.typeof`, `Type.getClassName`,
	  `Type.getEnumName`, `Type.enumConstructor`, and `Type.enumParameters` unambiguous in both
	  stock Haxe and hxhx Stage3 plugin compilations.

	Supported runtime values (matching upstream Haxe 4.3.7 AST shapes)
	- `null` -> `EConst(CIdent("null"))`
	- `Bool` -> `EConst(CIdent("true" | "false"))`
	- `Int` (including negative values such as `-42` and `-2147483648`) -> `EConst(CInt(Std.string(v), null))`
	- `Float` -> `std.Math.NaN` / `std.Math.POSITIVE_INFINITY` / `std.Math.NEGATIVE_INFINITY` for
	  non-finite numbers, and `EConst(CFloat(text, null))` with a decimal point when `Std.string(v)`
	  omits both `.` and `e`/`E` (for example `0.0` -> `CFloat("0.", null)`).
	- `String` -> `EConst(CString(s, DoubleQuotes))`
	- `Array` (detected via `Std.downcast(v, Array)` so Stage3 OCaml uses its `HxArray.is_value`
	  predicate and unboxes `Obj.t` to `HxArray.t`) -> `EArrayDecl(...)`
	- `haxe.ds.StringMap` / `haxe.ds.IntMap` / `haxe.ds.ObjectMap` (detected before `Type.typeof`
	  via `HxMap`'s private identity markers on OCaml, or `Std.isOfType` under `--interp`):
	  - Non-empty maps emit `EArrayDecl` of `EBinop(OpArrow, makeExpr(k, pos), makeExpr(v, pos))`
		entries, with `String` and `Int` keys sorted deterministically.
	  - Empty maps emit `new haxe.ds.StringMap()` / `new haxe.ds.IntMap()` / `new haxe.ds.ObjectMap()`
		so the resulting expression keeps an unambiguous map type even without an expected type.
	  - Stage3 OCaml caveat: `Map<K, Bool>` currently stores unboxed `Bool` payloads inside `HxMap`,
		so dynamic `get_*_dyn` reads on `Map<K, Bool>` share Stage3's existing dynamic-map Bool
		boxing boundary (tracked separately from Batch 3A map tagging).
	- Anonymous object (`TObject`, excluding `Class<T>` and `Enum<T>` values) -> `EObjectDecl(...)`
	  with fields sorted deterministically by name and `Quoted` / `Unquoted` `QuoteStatus` matching
	  Haxe identifier and keyword rules.
	- Enum value (`TEnum`) -> qualified `EField` chain from `Type.getEnumName` + constructor name
	  for 0-argument constructors, or `ECall(ctorExpr, args)` for parameterized constructors.

	Unsupported boundary
	- Arbitrary class instances, functions, and `Class<T>` / `Enum<T>` values throw an explicit
	  unsupported error.
**/
class MacroContextMakeExpr {
	/**
		Convert runtime value `v` into an `Expr` whose nodes all carry `pos`, or throw an explicit
		unsupported error for values outside the supported scalar/Array/Map/anon/enum boundary.
	**/
	public static function makeExpr(v:Dynamic, pos:Position):Expr {
		if (v == null)
			return {expr: EConst(CIdent("null")), pos: pos};
		final mapExpr = tryMakeMapExpr(v, pos);
		if (mapExpr != null)
			return mapExpr;
		final arrayValue:Array<Dynamic> = Std.downcast(v, Array);
		if (arrayValue != null) {
			final elements:Array<Expr> = [];
			for (item in arrayValue)
				elements.push(makeExpr(item, pos));
			return {expr: EArrayDecl(elements), pos: pos};
		}
		final valueKind:Type.ValueType = Type.typeof(v);
		return switch valueKind {
			case TNull:
				{expr: EConst(CIdent("null")), pos: pos};
			case TBool:
				{expr: EConst(CIdent(v == true ? "true" : "false")), pos: pos};
			case TInt:
				{expr: EConst(CInt(Std.string(v), null)), pos: pos};
			case TFloat:
				makeFloatExpr(Std.string(v), pos);
			case TClass(cls):
				final className = Type.getClassName(cls);
				if (className == "String") {
					{expr: EConst(CString(Std.string(v), DoubleQuotes)), pos: pos};
				} else {
					final label = className == null ? Std.string(v) : className;
					throw "Context.makeExpr: unsupported class instance `"
						+ label
						+
						"` (only null, Bool, Int, Float, String, Array, StringMap/IntMap/ObjectMap, anonymous objects, and enums are supported in hxhx native macro plugins)";
				}
			case TObject:
				final classTypeName = Type.getClassName(cast v);
				if (classTypeName != null)
					throw "Context.makeExpr: unsupported value Class<" + classTypeName + ">";
				final enumTypeName = Type.getEnumName(cast v);
				if (enumTypeName != null)
					throw "Context.makeExpr: unsupported value Enum<" + enumTypeName + ">";
				makeObjectExpr(v, pos);
			case TEnum(enumType):
				makeEnumExpr(v, enumType, pos);
			case TFunction:
				throw "Context.makeExpr: unsupported function value (functions cannot be converted to an expression)";
			case TUnknown:
				throw "Context.makeExpr: unsupported runtime value (only null, Bool, Int, Float, String, Array, StringMap/IntMap/ObjectMap, anonymous objects, and enums are supported in hxhx native macro plugins)";
		};
	}

	/**
		Inspect `v` for `StringMap`, `IntMap`, or `ObjectMap` before `Type.typeof` runs.

		On OCaml plugins, map instances are `HxMap` 2-field records tagged with private identity
		markers (`is_string_map`, `is_int_map`, `is_object_map`). Under Haxe interpreter runs,
		standard `Std.isOfType` checks identify the same three map classes.
	**/
	static function tryMakeMapExpr(v:Dynamic, pos:Position):Null<Expr> {
		#if ocaml
		if (NativeHxMapProbe.is_string_map(v)) {
			final keys = NativeHxMapProbe.keys_string_dyn(v);
			if (keys.length == 0)
				return makeEmptyMapExpr("StringMap", pos);
			keys.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
			final entries:Array<Expr> = [];
			for (key in keys)
				entries.push(makeArrowEntry(makeExpr(key, pos), makeExpr(NativeHxMapProbe.get_string_dyn(v, key), pos), pos));
			return {expr: EArrayDecl(entries), pos: pos};
		}
		if (NativeHxMapProbe.is_int_map(v)) {
			final keys = NativeHxMapProbe.keys_int_dyn(v);
			if (keys.length == 0)
				return makeEmptyMapExpr("IntMap", pos);
			keys.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
			final entries:Array<Expr> = [];
			for (key in keys)
				entries.push(makeArrowEntry(makeExpr(key, pos), makeExpr(NativeHxMapProbe.get_int_dyn(v, key), pos), pos));
			return {expr: EArrayDecl(entries), pos: pos};
		}
		if (NativeHxMapProbe.is_object_map(v)) {
			final keys = NativeHxMapProbe.keys_object_dyn(v);
			if (keys.length == 0)
				return makeEmptyMapExpr("ObjectMap", pos);
			final entries:Array<Expr> = [];
			for (key in keys)
				entries.push(makeArrowEntry(makeExpr(key, pos), makeExpr(NativeHxMapProbe.get_object_dyn(v, key), pos), pos));
			return {expr: EArrayDecl(entries), pos: pos};
		}
		return null;
		#else
		if (Std.isOfType(v, haxe.ds.StringMap)) {
			final map:haxe.ds.StringMap<Dynamic> = cast v;
			final keys:Array<String> = [for (key in map.keys()) key];
			if (keys.length == 0)
				return makeEmptyMapExpr("StringMap", pos);
			keys.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
			final entries:Array<Expr> = [];
			for (key in keys)
				entries.push(makeArrowEntry(makeExpr(key, pos), makeExpr(map.get(key), pos), pos));
			return {expr: EArrayDecl(entries), pos: pos};
		}
		if (Std.isOfType(v, haxe.ds.IntMap)) {
			final map:haxe.ds.IntMap<Dynamic> = cast v;
			final keys:Array<Int> = [for (key in map.keys()) key];
			if (keys.length == 0)
				return makeEmptyMapExpr("IntMap", pos);
			keys.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
			final entries:Array<Expr> = [];
			for (key in keys)
				entries.push(makeArrowEntry(makeExpr(key, pos), makeExpr(map.get(key), pos), pos));
			return {expr: EArrayDecl(entries), pos: pos};
		}
		if (Std.isOfType(v, haxe.ds.ObjectMap)) {
			final map:haxe.ds.ObjectMap<Dynamic, Dynamic> = cast v;
			final keys:Array<Dynamic> = [for (key in map.keys()) key];
			if (keys.length == 0)
				return makeEmptyMapExpr("ObjectMap", pos);
			final entries:Array<Expr> = [];
			for (key in keys)
				entries.push(makeArrowEntry(makeExpr(key, pos), makeExpr(map.get(key), pos), pos));
			return {expr: EArrayDecl(entries), pos: pos};
		}
		return null;
		#end
	}

	static function makeArrowEntry(keyExpr:Expr, valueExpr:Expr, pos:Position):Expr
		return {expr: EBinop(OpArrow, keyExpr, valueExpr), pos: pos};

	static function makeEmptyMapExpr(className:String, pos:Position):Expr {
		final path:TypePath = {pack: ["haxe", "ds"], name: className, params: []};
		return {expr: ENew(path, []), pos: pos};
	}

	static function makeFloatExpr(text:String, pos:Position):Expr {
		if (text == "nan" || text == "NaN" || text == "-nan")
			return makeFieldChain(["std", "Math", "NaN"], pos);
		if (text == "infinity" || text == "inf" || text == "Infinity")
			return makeFieldChain(["std", "Math", "POSITIVE_INFINITY"], pos);
		if (text == "neg_infinity" || text == "-inf" || text == "-Infinity")
			return makeFieldChain(["std", "Math", "NEGATIVE_INFINITY"], pos);
		final hasDecimal = text.indexOf(".") >= 0 || text.indexOf("e") >= 0 || text.indexOf("E") >= 0;
		final floatText = hasDecimal ? text : text + ".";
		return {expr: EConst(CFloat(floatText, null)), pos: pos};
	}

	static function makeObjectExpr(v:Dynamic, pos:Position):Expr {
		final fieldNames = Reflect.fields(v);
		fieldNames.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
		final fields:Array<ObjectField> = [];
		for (fieldName in fieldNames) {
			final quotes:QuoteStatus = needsObjectFieldQuotes(fieldName) ? Quoted : Unquoted;
			final entry:ObjectField = {
				field: fieldName,
				expr: makeExpr(Reflect.field(v, fieldName), pos),
				quotes: quotes
			};
			fields.push(entry);
		}
		return {expr: EObjectDecl(fields), pos: pos};
	}

	static function makeEnumExpr(v:Dynamic, enumType:Enum<Dynamic>, pos:Position):Expr {
		final ctorName = Type.enumConstructor(v);
		if (ctorName == null || ctorName.length == 0)
			throw "Context.makeExpr: unable to determine enum constructor name for " + Std.string(v);
		final enumName = Type.getEnumName(enumType);
		final ctorExpr:Expr = if (enumName != null && enumName.length > 0) {
			final segments = enumName.split(".");
			segments.push(ctorName);
			makeFieldChain(segments, pos);
		} else {
			{expr: EConst(CIdent(ctorName)), pos: pos};
		};
		final params = Type.enumParameters(v);
		if (params.length == 0)
			return ctorExpr;
		final argExprs:Array<Expr> = [];
		for (param in params)
			argExprs.push(makeExpr(param, pos));
		return {expr: ECall(ctorExpr, argExprs), pos: pos};
	}

	static function makeFieldChain(segments:Array<String>, pos:Position):Expr {
		var current:Expr = {expr: EConst(CIdent(segments[0])), pos: pos};
		var index = 1;
		while (index < segments.length) {
			current = {expr: EField(current, segments[index], Normal), pos: pos};
			index++;
		}
		return current;
	}

	/**
		Return true when an anonymous-object field name cannot be written as an unquoted Haxe
		identifier (empty, non-identifier characters, or a reserved Haxe keyword).
	**/
	@:allow(hxhxmacrohost.MacroTypedExprToExpr)
	static function needsObjectFieldQuotes(name:String):Bool {
		if (name == null || name.length == 0)
			return true;
		final first = name.charCodeAt(0);
		final validFirst = (first >= "a".code && first <= "z".code) || (first >= "A".code && first <= "Z".code) || first == "_".code;
		if (!validFirst)
			return true;
		for (index in 1...name.length) {
			final code = name.charCodeAt(index);
			final validPart = (code >= "a".code && code <= "z".code)
				|| (code >= "A".code && code <= "Z".code)
				|| (code >= "0".code && code <= "9".code)
				|| code == "_".code;
			if (!validPart)
				return true;
		}
		return switch name {
			case "abstract" | "break" | "case" | "cast" | "catch" | "class" | "continue" | "default" | "do" | "dynamic" | "else" | "enum" | "extends" |
				"extern" | "false" | "final" | "for" | "function" | "if" | "implements" | "import" | "in" | "inline" | "interface" | "macro" | "new" |
				"null" | "operator" | "overload" | "override" | "package" | "private" | "public" | "return" | "static" | "switch" | "this" | "throw" |
				"true" | "try" | "typedef" | "untyped" | "using" | "var" | "while":
				true;
			case _:
				false;
		};
	}
}

#if ocaml
/**
	Bridge to `HxMap`'s identity-tagged runtime readers.

	Uses single-argument `untyped __ocaml__` expressions instead of a `Dynamic`
	`@:native` extern so `macro_plugin_std` compiles cleanly under both the
	committed bootstrap `hxhx` binary (pre-`Dynamic` extern ABI) and current
	Stage3 / Stage0 `reflaxe.ocaml` compilers.
**/
private class NativeHxMapProbe {
	public static function is_string_map(map_obj:Dynamic):Bool {
		final result = untyped __ocaml__("Obj.magic (HxMap.is_string_map (Obj.repr map_obj))");
		return cast result;
	}

	public static function is_int_map(map_obj:Dynamic):Bool {
		final result = untyped __ocaml__("Obj.magic (HxMap.is_int_map (Obj.repr map_obj))");
		return cast result;
	}

	public static function is_object_map(map_obj:Dynamic):Bool {
		final result = untyped __ocaml__("Obj.magic (HxMap.is_object_map (Obj.repr map_obj))");
		return cast result;
	}

	public static function keys_string_dyn(map_obj:Dynamic):Array<String> {
		final result = untyped __ocaml__("Obj.magic (HxMap.keys_string_dyn (Obj.repr map_obj))");
		return cast result;
	}

	public static function get_string_dyn(map_obj:Dynamic, map_key:String):Dynamic {
		final result = untyped __ocaml__("Obj.magic (HxMap.get_string_dyn (Obj.repr map_obj) map_key)");
		return cast result;
	}

	public static function keys_int_dyn(map_obj:Dynamic):Array<Int> {
		final result = untyped __ocaml__("Obj.magic (HxMap.keys_int_dyn (Obj.repr map_obj))");
		return cast result;
	}

	public static function get_int_dyn(map_obj:Dynamic, map_key:Int):Dynamic {
		final result = untyped __ocaml__("Obj.magic (HxMap.get_int_dyn (Obj.repr map_obj) map_key)");
		return cast result;
	}

	public static function keys_object_dyn(map_obj:Dynamic):Array<Dynamic> {
		final result = untyped __ocaml__("Obj.magic (HxMap.keys_object_dyn (Obj.repr map_obj))");
		return cast result;
	}

	public static function get_object_dyn(map_obj:Dynamic, map_key:Dynamic):Dynamic {
		final result = untyped __ocaml__("Obj.magic (HxMap.get_object_dyn (Obj.repr map_obj) (Obj.repr map_key))");
		return cast result;
	}
}
#end
