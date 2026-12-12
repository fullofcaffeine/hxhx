import haxe.macro.Expr;

/**
	Canonical encoding and macro-expression conversion for constant-expression type arguments
	such as `GenericBuildResult<"String_Int_Float">`, `Tuple<42>`, or `Flag<true>`.

	Why
	- In Haxe 4.3.7, a type parameter named `Const` (or `@:genericBuild` with `<Rest>`) can
	  receive a literal expression inside `<...>` instead of a nominal type. Both source-parsed
	  type hints (`HxTypedefParser` / `TyType.fromHintText`) and macro-returned `TPExpr(...)`
	  values (`MacroSyntaxImport` / `MacroDefinitionImport`) need to normalize to the exact same
	  canonical literal string so semantic keys, `Context.typeof`, `TypeTools.toString`, and
	  `KExpr(...)` round-trip identically.

	What
	- Supports string literals (double- or single-quoted, normalized to escaped double-quoted
	  form), integer literals, float literals, negated numeric literals, and `true`/`false`.
	- Fails closed (returns `null`) for non-literal expressions rather than guessing.
**/
class HxConstTypeParam {
	/** Format a decoded string value as a canonical double-quoted Haxe string literal. */
	public static function formatString(value:String):String {
		final out = new StringBuf();
		out.addChar("\"".code);
		if (value != null) {
			for (index in 0...value.length) {
				final ch = value.charAt(index);
				switch ch {
					case "\\":
						out.add("\\\\");
					case "\"":
						out.add("\\\"");
					case "\n":
						out.add("\\n");
					case "\r":
						out.add("\\r");
					case "\t":
						out.add("\\t");
					case _:
						out.add(ch);
				}
			}
		}
		out.addChar("\"".code);
		return out.toString();
	}

	/**
		Normalize a literal written inside type-hint text (such as `"foo"`, `'foo'`, `42`, `-3`,
		`1.5`, `true`, `false`) to its canonical `ConstExpr` string, or `null` if `text` is not a
		supported constant literal.
	**/
	public static function normalizeHintLiteral(text:Null<String>):Null<String> {
		if (text == null)
			return null;
		final trimmed = StringTools.trim(text);
		if (trimmed.length == 0)
			return null;
		if (trimmed == "true" || trimmed == "false")
			return trimmed;
		final first = trimmed.charCodeAt(0);
		if ((first == "\"".code || first == "'".code) && trimmed.length >= 2 && trimmed.charCodeAt(trimmed.length - 1) == first) {
			final decoded = decodeQuotedString(trimmed);
			return decoded == null ? null : formatString(decoded);
		}
		if (isNumericLiteral(trimmed))
			return trimmed;
		return null;
	}

	/**
		Convert a macro `TPExpr(expr)` expression into a canonical `ConstExpr` literal string, or
		`null` when `expr` is not one of the supported constant literal forms.
	**/
	public static function fromMacroExpr(expr:Null<Expr>):Null<String> {
		if (expr == null || expr.expr == null)
			return null;
		return switch expr.expr {
			case EParenthesis(inner):
				fromMacroExpr(inner);
			case EConst(CString(value, _)):
				formatString(value);
			case EConst(CInt(value, _)):
				final trimmed = StringTools.trim(value);
				isUnsignedInt(trimmed) ? trimmed : null;
			case EConst(CFloat(value, _)):
				final trimmed = StringTools.trim(value);
				isUnsignedFloat(trimmed) ? trimmed : null;
			case EConst(CIdent("true")):
				"true";
			case EConst(CIdent("false")):
				"false";
			case EUnop(OpNeg, false, inner):
				if (inner == null || inner.expr == null) {
					null;
				} else {
					switch inner.expr {
						case EConst(CInt(value, _)):
							final trimmed = StringTools.trim(value);
							isUnsignedInt(trimmed) ? "-" + trimmed : null;
						case EConst(CFloat(value, _)):
							final trimmed = StringTools.trim(value);
							isUnsignedFloat(trimmed) ? "-" + trimmed : null;
						case _:
							null;
					}
				}
			case _:
				null;
		};
	}

	/**
		Reconstruct a `haxe.macro.Expr` from a canonical `ConstExpr` literal string (used for
		`ClassKind.KExpr(e)` and `TypeParam.TPExpr(e)`).
	**/
	public static function toMacroExpr(rawLiteral:String, pos:Position):Expr {
		final trimmed = StringTools.trim(rawLiteral == null ? "" : rawLiteral);
		if (trimmed == "true" || trimmed == "false")
			return {expr: EConst(CIdent(trimmed)), pos: pos};
		if (trimmed.length >= 2 && trimmed.charCodeAt(0) == "\"".code && trimmed.charCodeAt(trimmed.length - 1) == "\"".code) {
			final decoded = decodeQuotedString(trimmed);
			return {expr: EConst(CString(decoded == null ? "" : decoded, DoubleQuotes)), pos: pos};
		}
		if (StringTools.startsWith(trimmed, "-")) {
			final unsigned = trimmed.substr(1);
			if (isUnsignedInt(unsigned))
				return {expr: EUnop(OpNeg, false, {expr: EConst(CInt(unsigned, null)), pos: pos}), pos: pos};
			if (isUnsignedFloat(unsigned))
				return {expr: EUnop(OpNeg, false, {expr: EConst(CFloat(unsigned, null)), pos: pos}), pos: pos};
		}
		if (isUnsignedInt(trimmed))
			return {expr: EConst(CInt(trimmed, null)), pos: pos};
		if (isUnsignedFloat(trimmed))
			return {expr: EConst(CFloat(trimmed, null)), pos: pos};
		return {expr: EConst(CString(trimmed, DoubleQuotes)), pos: pos};
	}

	/**
		Synthetic `ClassType.name` used by `MacroTypeServices` when exposing a `ConstExpr` type
		argument as `TInst` with `KExpr(...)` (matching Haxe 4.3.7's `S<text>`, `I<digits>`,
		`F<float>`, and `Expr` naming conventions).
	**/
	public static function syntheticClassName(rawLiteral:String):String {
		final trimmed = StringTools.trim(rawLiteral == null ? "" : rawLiteral);
		if (trimmed.length >= 2 && trimmed.charCodeAt(0) == "\"".code && trimmed.charCodeAt(trimmed.length - 1) == "\"".code) {
			final decoded = decodeQuotedString(trimmed);
			return "S" + (decoded == null ? "" : decoded);
		}
		if (isUnsignedInt(trimmed))
			return "I" + trimmed;
		if (isUnsignedFloat(trimmed))
			return "F" + trimmed;
		return "Expr";
	}

	static function decodeQuotedString(quoted:String):Null<String> {
		if (quoted.length < 2)
			return null;
		final quote = quoted.charCodeAt(0);
		if (quoted.charCodeAt(quoted.length - 1) != quote)
			return null;
		final out = new StringBuf();
		var index = 1;
		final limit = quoted.length - 1;
		while (index < limit) {
			final ch = quoted.charCodeAt(index);
			if (ch == "\\".code) {
				if (index + 1 >= limit)
					return null;
				final next = quoted.charCodeAt(index + 1);
				switch next {
					case "\\".code:
						out.addChar("\\".code);
					case "\"".code:
						out.addChar("\"".code);
					case "'".code:
						out.addChar("'".code);
					case "n".code:
						out.addChar("\n".code);
					case "r".code:
						out.addChar("\r".code);
					case "t".code:
						out.addChar("\t".code);
					case _:
						out.addChar(next);
				}
				index += 2;
				continue;
			}
			if (ch == quote)
				return null;
			out.addChar(ch);
			index++;
		}
		return out.toString();
	}

	static function isNumericLiteral(text:String):Bool {
		final unsigned = StringTools.startsWith(text, "-") ? text.substr(1) : text;
		return isUnsignedInt(unsigned) || isUnsignedFloat(unsigned);
	}

	static function isUnsignedInt(text:String):Bool {
		if (text.length == 0)
			return false;
		if (text.length > 2 && (StringTools.startsWith(text, "0x") || StringTools.startsWith(text, "0X"))) {
			for (index in 2...text.length) {
				final code = text.charCodeAt(index);
				final hex = (code >= "0".code && code <= "9".code)
					|| (code >= "a".code && code <= "f".code)
					|| (code >= "A".code && code <= "F".code);
				if (!hex)
					return false;
			}
			return true;
		}
		for (index in 0...text.length) {
			final code = text.charCodeAt(index);
			if (code < "0".code || code > "9".code)
				return false;
		}
		return true;
	}

	static function isUnsignedFloat(text:String):Bool {
		if (text.length == 0)
			return false;
		var seenDot = false;
		var seenExp = false;
		var seenDigit = false;
		var index = 0;
		while (index < text.length) {
			final code = text.charCodeAt(index);
			if (code >= "0".code && code <= "9".code) {
				seenDigit = true;
				index++;
			} else if (code == ".".code && !seenDot && !seenExp) {
				seenDot = true;
				index++;
			} else if ((code == "e".code || code == "E".code) && seenDigit && !seenExp) {
				seenExp = true;
				seenDigit = false;
				index++;
				if (index < text.length && (text.charCodeAt(index) == "+".code || text.charCodeAt(index) == "-".code))
					index++;
			} else {
				return false;
			}
		}
		return seenDigit && (seenDot || seenExp);
	}
}
