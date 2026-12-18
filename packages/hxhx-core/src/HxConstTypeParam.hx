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
	  form), integer literals, float literals, negated numeric literals, `true`/`false`, regex
	  literals (`~/pattern/flags`), and constant-literal arrays (`[...]`).
	- Fails closed (returns `null`) for non-literal expressions rather than guessing.
**/
class HxConstTypeParam {
	/** Format a decoded regex pattern and ASCII option flags as a canonical `~/pattern/flags` literal. */
	public static function formatRegex(pattern:Null<String>, options:Null<String>):Null<String> {
		if (pattern == null)
			return null;
		final opts = options == null ? "" : options;
		if (!isRegexOptions(opts))
			return null;
		final escaped = escapeRegexPattern(pattern);
		return escaped == null ? null : "~/" + escaped + "/" + opts;
	}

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
		final regex = parseRegexLiteral(trimmed);
		if (regex != null)
			return formatRegex(regex.pattern, regex.options);
		if (first == "[".code && trimmed.charCodeAt(trimmed.length - 1) == "]".code) {
			final items = splitArrayLiteral(trimmed.substring(1, trimmed.length - 1));
			if (items == null)
				return null;
			final normalized = new Array<String>();
			for (item in items) {
				final value = normalizeHintLiteral(item);
				if (value == null)
					return null;
				normalized.push(value);
			}
			return "[" + normalized.join(",") + "]";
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
			case EConst(CRegexp(pattern, options)):
				formatRegex(pattern, options);
			case EArrayDecl(items):
				if (items == null) {
					null;
				} else {
					final normalized = new Array<String>();
					for (item in items) {
						final value = fromMacroExpr(item);
						if (value == null)
							return null;
						normalized.push(value);
					}
					"[" + normalized.join(",") + "]";
				}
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
		final regex = parseRegexLiteral(trimmed);
		if (regex != null)
			return {expr: EConst(CRegexp(regex.pattern, regex.options)), pos: pos};
		if (trimmed.length >= 2 && trimmed.charCodeAt(0) == "[".code && trimmed.charCodeAt(trimmed.length - 1) == "]".code) {
			final items = splitArrayLiteral(trimmed.substring(1, trimmed.length - 1));
			if (items != null)
				return {expr: EArrayDecl([for (item in items) toMacroExpr(item, pos)]), pos: pos};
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

	static function isRegexOptions(options:String):Bool {
		for (i in 0...options.length) {
			final code = options.charCodeAt(i);
			final isLetter = (code >= "a".code && code <= "z".code) || (code >= "A".code && code <= "Z".code);
			if (!isLetter)
				return false;
		}
		return true;
	}

	static function escapeRegexPattern(pattern:String):Null<String> {
		final out = new StringBuf();
		var backslashes = 0;
		for (index in 0...pattern.length) {
			final ch = pattern.charAt(index);
			if (ch == "\\") {
				backslashes++;
				out.add(ch);
			} else if (ch == "/") {
				if (backslashes % 2 == 1)
					return null;
				backslashes = 0;
				out.add("\\/");
			} else {
				backslashes = 0;
				out.add(ch == "\n" ? "\\n" : ch == "\r" ? "\\r" : ch == "\t" ? "\\t" : ch);
			}
		}
		return backslashes % 2 == 1 ? null : out.toString();
	}

	/** Parse `~/pattern/flags` and decode `\/`, `\r`, `\n`, `\t` like Haxe 4.3.7's regex lexer. */
	static function parseRegexLiteral(text:String):Null<{pattern:String, options:String}> {
		if (text == null || text.length < 3 || !StringTools.startsWith(text, "~/"))
			return null;
		final decoded = new StringBuf();
		var index = 2;
		var closeSlash = -1;
		while (index < text.length) {
			final ch = text.charCodeAt(index);
			if (ch == "\\".code && index + 1 < text.length) {
				final next = text.charCodeAt(index + 1);
				switch next {
					case "/".code:
						decoded.addChar("/".code);
					case "r".code:
						decoded.addChar("\r".code);
					case "n".code:
						decoded.addChar("\n".code);
					case "t".code:
						decoded.addChar("\t".code);
					case _:
						decoded.addChar(ch);
						decoded.addChar(next);
				}
				index += 2;
				continue;
			}
			if (ch == "/".code) {
				closeSlash = index;
				break;
			}
			decoded.addChar(ch);
			index++;
		}
		if (closeSlash < 0)
			return null;
		final options = text.substr(closeSlash + 1);
		return isRegexOptions(options) ? {pattern: decoded.toString(), options: options} : null;
	}

	static function splitArrayLiteral(inner:String):Null<Array<String>> {
		final trimmed = StringTools.trim(inner);
		if (trimmed.length == 0)
			return [];
		final out = new Array<String>();
		var depth = 0;
		var delimiter = 0;
		var escaped = false;
		var start = 0;
		var index = 0;
		while (index < inner.length) {
			final ch = inner.charCodeAt(index);
			if (delimiter != 0) {
				if (escaped)
					escaped = false;
				else if (ch == "\\".code)
					escaped = true;
				else if (ch == delimiter)
					delimiter = 0;
				index++;
				continue;
			}
			if (ch == "\"".code || ch == "'".code) {
				delimiter = ch;
			} else if (ch == "~".code && index + 1 < inner.length && inner.charCodeAt(index + 1) == "/".code) {
				delimiter = "/".code;
				index += 2;
				continue;
			} else if (ch == "[".code) {
				depth++;
			} else if (ch == "]".code) {
				if (depth == 0)
					return null;
				depth--;
			} else if (ch == ",".code && depth == 0) {
				final part = StringTools.trim(inner.substring(start, index));
				if (part.length == 0)
					return null;
				out.push(part);
				start = index + 1;
			}
			index++;
		}
		if (delimiter != 0 || depth != 0)
			return null;
		final tail = StringTools.trim(inner.substr(start));
		if (tail.length > 0)
			out.push(tail);
		return out;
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
