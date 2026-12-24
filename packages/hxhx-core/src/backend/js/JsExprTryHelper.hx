package backend.js;

/**
	Shared helpers for `JsExprEmitter` type tests, expression-position `try/catch`
	conditions, and string/comment-aware raw block scanning.

	Why
	- Keeps `JsExprEmitter.hx` focused on expression dispatch while giving raw-block
	  splitting, `is` checks, and `__hxhx_try` catches one consistent set of rules.
	- Delegates nominal class and interface checks exclusively to `__hx_is_nominal(...)`
	  (owned by `JsRuntimeTypeSupport.hx`) without reading `.__hx_interfaces` or
	  `.__interfaces__` directly here, so any runtime interface-metadata update in
	  `JsRuntimeTypeSupport.hx` automatically applies to these checks.
**/
class JsExprTryHelper {
	/**
		Skip a JavaScript string literal (`"..."`, `'...'`, or `` `...` `` with nested
		`${...}` expressions) or comment (`//...` or `/*...*\/`) starting at `index`.

		Returns the index immediately after the skipped construct, or `index` unchanged
		if `source` does not start a string or comment there.
	**/
	public static function skipStringOrComment(source:String, index:Int):Int {
		if (source == null || index < 0 || index >= source.length)
			return index;
		final code = source.charCodeAt(index);
		if (code == "\"".code || code == "'".code)
			return skipQuoted(source, index, code);
		if (code == "`".code)
			return skipTemplateLiteral(source, index);
		if (code == "/".code && index + 1 < source.length) {
			final next = source.charCodeAt(index + 1);
			if (next == "/".code) {
				var i = index + 2;
				while (i < source.length && !isLineTerminator(source.charCodeAt(i)))
					i++;
				return i;
			}
			if (next == "*".code) {
				var i = index + 2;
				while (i < source.length) {
					if (source.charCodeAt(i) == "*".code && i + 1 < source.length && source.charCodeAt(i + 1) == "/".code)
						return i + 2;
					i++;
				}
				return source.length;
			}
		}
		return index;
	}

	/** Copy a string literal or comment starting at `index` into `out` and return the next index. **/
	public static function copyStringOrComment(source:String, index:Int, out:StringBuf):Int {
		final end = skipStringOrComment(source, index);
		if (end > index)
			out.add(source.substring(index, end));
		return end;
	}

	/**
		Advance past leading ASCII whitespace and comments (`//...` and `/*...*\/`)
		starting at `start`. Used before prepending `return ` in raw value blocks so
		a leading line or multiline comment cannot trigger JS automatic semicolon insertion.
	**/
	public static function skipLeadingWhitespaceAndComments(source:String, start:Int):Int {
		if (source == null)
			return 0;
		var i = start < 0 ? 0 : start;
		while (i < source.length) {
			final code = source.charCodeAt(i);
			if (isAsciiWhitespace(code)) {
				i++;
				continue;
			}
			if (isCommentStart(source, i)) {
				i = skipStringOrComment(source, i);
				continue;
			}
			break;
		}
		return i;
	}

	/**
		Advance past leading whitespace, comments, and empty statement semicolons (`;`).
		Used after leading `if (...) { ... }` / `while (...) { ... }` blocks so a trailing
		expression preceded by comments or `;` is returned without triggering JS ASI.
	**/
	public static function skipLeadingWhitespaceCommentsAndSemis(source:String, start:Int):Int {
		if (source == null)
			return 0;
		var i = start < 0 ? 0 : start;
		while (i < source.length) {
			final after = skipLeadingWhitespaceAndComments(source, i);
			if (after > i) {
				i = after;
				continue;
			}
			if (source.charCodeAt(i) == ";".code) {
				i++;
				continue;
			}
			break;
		}
		return i;
	}

	/**
		Strip trailing whitespace and comments while scanning forward so comment-like
		sequences inside string or template literals (for example `"http://a;b"`) are preserved.
	**/
	public static function trimTrailingWhitespaceAndComments(source:String):String {
		if (source == null || source.length == 0)
			return "";
		var i = 0;
		var lastCodeEnd = 0;
		while (i < source.length) {
			final code = source.charCodeAt(i);
			if (isAsciiWhitespace(code)) {
				i++;
				continue;
			}
			if (isCommentStart(source, i)) {
				i = skipStringOrComment(source, i);
				continue;
			}
			final skipped = skipStringOrComment(source, i);
			if (skipped > i) {
				i = skipped;
				lastCodeEnd = i;
				continue;
			}
			i++;
			lastCodeEnd = i;
		}
		return source.substring(0, lastCodeEnd);
	}

	/**
		Return true if `source` starts with `keyword` (`return` or `throw`) followed by
		end-of-string, `;`, whitespace, or a comment start (`//` or `/*`).
	**/
	public static function startsWithControlStatement(source:String, keyword:String):Bool {
		if (source == null || keyword == null || !StringTools.startsWith(source, keyword))
			return false;
		if (source.length == keyword.length)
			return true;
		final next = source.charCodeAt(keyword.length);
		return next == ";".code || isAsciiWhitespace(next) || isCommentStart(source, keyword.length);
	}

	static function isAsciiWhitespace(code:Int):Bool {
		return code == 9 || code == 10 || code == 11 || code == 12 || code == 13 || code == 32;
	}

	static function isLineTerminator(code:Int):Bool {
		return code == "\n".code || code == "\r".code || code == 0x2028 || code == 0x2029;
	}

	static function isCommentStart(source:String, index:Int):Bool {
		if (index + 1 >= source.length || source.charCodeAt(index) != "/".code)
			return false;
		final next = source.charCodeAt(index + 1);
		return next == "/".code || next == "*".code;
	}

	static function skipQuoted(source:String, start:Int, quote:Int):Int {
		var i = start + 1;
		while (i < source.length) {
			final code = source.charCodeAt(i);
			if (code == "\\".code) {
				i += 2;
				if (i > source.length)
					return source.length;
				continue;
			}
			i++;
			if (code == quote)
				return i;
		}
		return source.length;
	}

	static function skipTemplateLiteral(source:String, start:Int):Int {
		var i = start + 1;
		while (i < source.length) {
			final code = source.charCodeAt(i);
			if (code == "\\".code) {
				i += 2;
				if (i > source.length)
					return source.length;
				continue;
			}
			if (code == "`".code)
				return i + 1;
			if (code == "$".code && i + 1 < source.length && source.charCodeAt(i + 1) == "{".code) {
				i += 2;
				var braceDepth = 1;
				while (i < source.length && braceDepth > 0) {
					final skipped = skipStringOrComment(source, i);
					if (skipped > i) {
						i = skipped;
						continue;
					}
					final innerCode = source.charCodeAt(i);
					if (innerCode == "{".code)
						braceDepth++;
					else if (innerCode == "}".code)
						braceDepth--;
					i++;
				}
				continue;
			}
			i++;
		}
		return source.length;
	}

	/**
		Find the closing delimiter matching `source.charCodeAt(openIndex)` while skipping
		quoted strings, template literals, and comments.
	**/
	public static function findMatching(source:String, openIndex:Int, openCode:Int, closeCode:Int):Int {
		if (source == null || openIndex < 0 || openIndex >= source.length || source.charCodeAt(openIndex) != openCode)
			return -1;
		var depth = 1;
		var i = openIndex + 1;
		while (i < source.length) {
			final skipped = skipStringOrComment(source, i);
			if (skipped > i) {
				i = skipped;
				continue;
			}
			final code = source.charCodeAt(i);
			if (code == openCode) {
				depth++;
			} else if (code == closeCode) {
				depth--;
				if (depth == 0)
					return i;
			}
			i++;
		}
		return -1;
	}

	/**
		Find the index of the last top-level semicolon outside parentheses, braces,
		brackets, string/template literals, and comments.
	**/
	public static function findLastTopLevelSemicolon(source:String):Int {
		if (source == null)
			return -1;
		var parenDepth = 0;
		var braceDepth = 0;
		var bracketDepth = 0;
		var last = -1;
		var i = 0;
		while (i < source.length) {
			final skipped = skipStringOrComment(source, i);
			if (skipped > i) {
				i = skipped;
				continue;
			}
			switch (source.charCodeAt(i)) {
				case "(".code:
					parenDepth++;
				case ")".code:
					if (parenDepth > 0)
						parenDepth--;
				case "{".code:
					braceDepth++;
				case "}".code:
					if (braceDepth > 0)
						braceDepth--;
				case "[".code:
					bracketDepth++;
				case "]".code:
					if (bracketDepth > 0)
						bracketDepth--;
				case ";".code:
					if (parenDepth == 0 && braceDepth == 0 && bracketDepth == 0)
						last = i;
				case _:
			}
			i++;
		}
		return last;
	}

	/**
		Normalize a catch or type-test hint by stripping whitespace, root prefix, balanced
		`Null<...>` / `StdTypes.Null<...>` wrappers, and trailing type arguments `<...>`.
	**/
	public static function normalizeTypeName(typeHint:Null<String>):String {
		if (typeHint == null)
			return "";
		var hint = StringTools.trim(typeHint);
		if (hint.length == 0)
			return "";
		hint = StringTools.replace(hint, " ", "");
		hint = StringTools.replace(hint, "\t", "");
		hint = StringTools.replace(hint, "\n", "");
		hint = StringTools.replace(hint, "\r", "");
		hint = HxRootedPath.unrooted(hint);
		while (true) {
			final openIndex = if (StringTools.startsWith(hint, "Null<")) {
				4;
			} else if (StringTools.startsWith(hint, "StdTypes.Null<")) {
				13;
			} else {
				-1;
			};
			if (openIndex < 0)
				break;
			final closeIndex = findMatching(hint, openIndex, "<".code, ">".code);
			if (closeIndex != hint.length - 1)
				break;
			hint = HxRootedPath.unrooted(hint.substring(openIndex + 1, closeIndex));
		}
		final genericAt = hint.indexOf("<");
		if (genericAt >= 0 && findMatching(hint, genericAt, "<".code, ">".code) == hint.length - 1)
			hint = hint.substr(0, genericAt);
		return HxRootedPath.unrooted(hint);
	}

	/**
		Resolve a nominal class, interface, or enum runtime identifier from `scope`.
		Never falls back from a package-qualified path to an unqualified simple name, so
		an absent `other.Foo` cannot silently bind to an unrelated `pkg.Foo`.
	**/
	public static function resolveTypeRef(typeName:String, scope:Null<JsEmitScope>):Null<String> {
		if (scope == null || typeName == null || typeName.length == 0)
			return null;
		return scope.resolveClassRef(typeName);
	}

	/**
		Emit a runtime membership test against a resolved class, interface, or enum
		descriptor `typeRef`.

		Classes and interfaces are functions and delegate to `__hx_is_nominal(...)`.
		Enum descriptors are plain objects registered in `$hxEnums` and match enum
		values whose `__enum__` entry resolves to `typeRef`, matching upstream Haxe 4.3.7 JS.
	**/
	public static function emitNominalOrEnumCheck(valueExpr:String, typeRef:String):String {
		return "(typeof "
			+ typeRef
			+ " === \"function\" ? __hx_is_nominal("
			+ valueExpr
			+ ", "
			+ typeRef
			+ ") : ("
			+ typeRef
			+ " != null && "
			+ valueExpr
			+ " != null && typeof "
			+ valueExpr
			+ " === \"object\" && "
			+ valueExpr
			+ ".__enum__ != null && typeof $hxEnums !== \"undefined\" && $hxEnums["
			+ valueExpr
			+ ".__enum__] === "
			+ typeRef
			+ "))";
	}

	static function emitGuardedRuntimeLookup(normalized:String):String {
		final quoted = JsNameMangler.quoteString(normalized);
		return "(typeof __hx_classes !== \"undefined\" && Object.prototype.hasOwnProperty.call(__hx_classes, "
			+ quoted
			+ ")) ? __hx_classes["
			+ quoted
			+ "] : "
			+ "(typeof $hxEnums !== \"undefined\" && Object.prototype.hasOwnProperty.call($hxEnums, "
			+ quoted
			+ ")) ? $hxEnums["
			+ quoted
			+ "] : null";
	}

	/**
		Emit the boolean test body for `valueVar is typeName` matching upstream Haxe 4.3.7 JS.

		- `Int` requires a JS number equal to its 32-bit signed integer truncation
		  (`(v | 0) === v`), rejecting fractions, `NaN`, `Infinity`, and out-of-Int32 floats
		  while accepting `2.0` and `-0.0`.
		- `Float` accepts any JS `number`.
		- `String` accepts primitive JS strings only (rejecting boxed `new String(...)`).
		- `Array` uses prototype identity (`instanceof Array`).
		- `Dynamic` / `Any` matches any non-null value (`v != null`).
		- Nominal classes, interfaces, and enums delegate to `emitNominalOrEnumCheck`,
		  and unresolved type names use guarded `__hx_classes`/`$hxEnums` lookup returning
		  `false` when absent so an undeclared name never throws `ReferenceError`.
	**/
	public static function emitIsTypeTestCondition(typeName:Null<String>, valueVar:String, scope:Null<JsEmitScope>):String {
		final normalized = normalizeTypeName(typeName);
		if (normalized.length == 0)
			return "false";
		return switch (normalized) {
			case "Int" | "StdTypes.Int":
				'typeof ' + valueVar + ' === "number" && ((' + valueVar + ' | 0) === ' + valueVar + ')';
			case "Float" | "StdTypes.Float":
				'typeof ' + valueVar + ' === "number"';
			case "Bool" | "StdTypes.Bool":
				'typeof ' + valueVar + ' === "boolean"';
			case "String" | "StdTypes.String":
				'typeof ' + valueVar + ' === "string"';
			case "Array" | "StdTypes.Array":
				'((' + valueVar + ') instanceof Array)';
			case "Dynamic" | "StdTypes.Dynamic" | "Any":
				valueVar + " != null";
			case _:
				final resolved = resolveTypeRef(normalized, scope);
				if (resolved != null)
					return emitNominalOrEnumCheck(valueVar, resolved);
				"(function(__hx_t) { return __hx_t != null && "
				+ emitNominalOrEnumCheck(valueVar, "__hx_t")
				+ "; })("
				+ emitGuardedRuntimeLookup(normalized)
				+ ")";
		};
	}

	/**
		Emit the catch guard condition for an expression-position `try/catch` clause
		(`__hxhx_try`), matching upstream Haxe 4.3.7 JS semantics.

		Unlike `null is Dynamic` (which is `false`), `catch (e:Dynamic)` catches every
		thrown value including `null`. Nominal class, interface, and enum catches route
		through `emitNominalOrEnumCheck` when resolved in `scope`, and fall back safely
		to runtime `__hx_classes`/`$hxEnums` lookup when the type was not bound in `scope`.
	**/
	public static function emitCatchCondition(typeHint:String, errRef:String, scope:Null<JsEmitScope>):String {
		final normalized = normalizeTypeName(typeHint);
		if (normalized.length == 0 || normalized == "Dynamic" || normalized == "StdTypes.Dynamic" || normalized == "Any")
			return "true";

		return switch (normalized) {
			case "String" | "StdTypes.String":
				'(typeof ' + errRef + ' === "string")';
			case "Bool" | "StdTypes.Bool":
				'(typeof ' + errRef + ' === "boolean")';
			case "Int" | "StdTypes.Int":
				'(typeof ' + errRef + ' === "number" && ((' + errRef + ' | 0) === ' + errRef + '))';
			case "Float" | "StdTypes.Float":
				'(typeof ' + errRef + ' === "number")';
			case "Array" | "StdTypes.Array":
				'((' + errRef + ') instanceof Array)';
			default:
				final resolved = resolveTypeRef(normalized, scope);
				if (resolved != null)
					return emitNominalOrEnumCheck(errRef, resolved);
				emitUnresolvedCatchCondition(normalized, errRef);
		};
	}

	static function emitUnresolvedCatchCondition(normalized:String, errRef:String):String {
		final normalizedQuoted = JsNameMangler.quoteString(normalized);
		final legacyFallback = "(" + errRef + " != null && typeof " + errRef + " === \"object\" && (" + errRef + ".__hx_name === " + normalizedQuoted
			+ " || (" + errRef + ".constructor != null && " + errRef + ".constructor.__hx_name === " + normalizedQuoted + ")))";
		return "(function(__hx_t) { return __hx_t != null ? " + emitNominalOrEnumCheck(errRef, "__hx_t") + " : " + legacyFallback + "; })("
			+ emitGuardedRuntimeLookup(normalized) + ")";
	}
}
