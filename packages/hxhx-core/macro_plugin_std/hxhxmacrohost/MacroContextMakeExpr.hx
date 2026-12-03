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
	- Anonymous object (`TObject`, excluding `Class<T>` and `Enum<T>` values) -> `EObjectDecl(...)`
	  with fields sorted deterministically by name and `Quoted` / `Unquoted` `QuoteStatus` matching
	  Haxe identifier and keyword rules.
	- Enum value (`TEnum`) -> qualified `EField` chain from `Type.getEnumName` + constructor name
	  for 0-argument constructors, or `ECall(ctorExpr, args)` for parameterized constructors. Note
	  that secondary enums declared inside another module file carry `Type.getEnumName`'s runtime
	  name (without the enclosing module file prefix unless `Type.getEnumName` includes it).

	Unsupported boundary (`Stage3OcamlRuntimeTypes` / `HxMap`)
	- Arbitrary class instances, functions, `Class<T>` / `Enum<T>` values, and extern native
	  collections (`haxe.ds.IntMap`, `haxe.ds.StringMap`, `haxe.ds.ObjectMap`) throw an explicit
	  unsupported error. In Stage3 OCaml plugins, those map types are `@:native("HxMap") extern`
	  wrappers over OCaml `Hashtbl.t`, and `Stage3OcamlRuntimeTypes` forbids `Std.isOfType` on
	  extern classes without generated class descriptors.
**/
class MacroContextMakeExpr {
	/**
		Convert runtime value `v` into an `Expr` whose nodes all carry `pos`, or throw an explicit
		unsupported error for values outside the supported scalar/Array/anon/enum boundary.
	**/
	public static function makeExpr(v:Dynamic, pos:Position):Expr {
		if (v == null)
			return {expr: EConst(CIdent("null")), pos: pos};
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
						"` (only null, Bool, Int, Float, String, Array, anonymous objects, and enums are supported in hxhx native macro plugins; map types such as IntMap/StringMap/ObjectMap await Stage3OcamlRuntimeTypes HxMap support)";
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
				throw "Context.makeExpr: unsupported runtime value (only null, Bool, Int, Float, String, Array, anonymous objects, and enums are supported in hxhx native macro plugins; extern HxMap values cannot be inspected across the Stage3OcamlRuntimeTypes boundary)";
		};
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
