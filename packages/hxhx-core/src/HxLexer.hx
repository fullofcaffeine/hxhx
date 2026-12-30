/**
	Haxe-in-Haxe lexer (very small subset).

	Why:
	- This is the first concrete step toward a real Haxe compiler implemented in
	  Haxe: stop treating parsing as a stub and start producing a structured
	  representation of source code.
		- The goal is incremental: support just enough syntax to parse a single
		  Haxe module with 'package', 'import', and a class containing a
		  'static function main'.

	What:
		- Produces HxToken values from a source string.
		- Skips whitespace and Haxe comments (line comments '//' and block comments).
	- Recognizes a small set of keywords + punctuation + identifiers + strings.

	How:
		- The lexer maintains a cursor (index, line, column) and exposes next()
		  to advance one token at a time.
		- Both quote forms share escape decoding through HxStringEscape. Single quotes
		  preserve interpolation payloads for the expression parser.
**/
class HxLexer {
	final src:String;
	var index:Int = 0;
	var line:Int = 1;
	var column:Int = 1;

	public function new(src:String) {
		this.src = src;
		skipByteOrderMarks();
	}

	/**
		Skip byte-order marks before the first token, as upstream's lexer does
		(`lexer.ml` `skip_header`). A mark is one code point (U+FEFF) where strings hold code points
		and three UTF-8 bytes (EF BB BF) where they hold bytes. Later marks stay ordinary characters.
	**/
	function skipByteOrderMarks():Void {
		if (src == null)
			return;
		while (true) {
			if (peek(0) == 0xFEFF) {
				bump();
			} else if (peek(0) == 0xEF && peek(1) == 0xBB && peek(2) == 0xBF) {
				bump();
				bump();
				bump();
			} else {
				return;
			}
		}
	}

	/** Capture the consumed spelling before lookahead skips trivia; allocate each token once. */
	inline function token(kind:HxTokenKind, start:HxPos, ?numericText:String, ?numericSuffix:String):HxToken {
		return new HxToken(kind, start, numericText, numericSuffix, index);
	}

	/** Lookahead shares immutable source bytes but advances its own token cursor. */
	public function fork():HxLexer {
		final copy = new HxLexer(src);
		copy.index = index;
		copy.line = line;
		copy.column = column;
		return copy;
	}

	/**
		Replace comments between tokens with spaces for source-based dependency discovery.

		The normal lexer owns comment boundaries, including the distinction between comments
		and comment-looking text inside strings or regular expressions. Copy token text exactly;
		preserve whitespace and source length so removal cannot join separate identifiers.
		String interpolation remains part of its original string token.
	**/
	public static function maskComments(source:String):String {
		final lexer = new HxLexer(source);
		final out = new StringBuf();
		var copied = 0;
		while (true) {
			final token = lexer.next();
			for (i in copied...token.pos.index) {
				final character = source.charAt(i);
				out.add(character == "\n" || character == "\r" || character == "\t" ? character : " ");
			}
			out.add(source.substring(token.pos.index, lexer.index));
			copied = lexer.index;
			if (token.kind == TEof)
				return out.toString();
		}
	}

	/** Every token of `source`, ending with `TEof`. Comments and whitespace are not tokens. **/
	public static function tokenize(source:String):Array<HxToken> {
		final lexer = new HxLexer(source);
		final tokens = new Array<HxToken>();
		while (true) {
			final token = lexer.next();
			tokens.push(token);
			if (token.kind == TEof)
				return tokens;
		}
	}

	inline function eof():Bool {
		return index >= src.length;
	}

	inline function peek(offset:Int = 0):Int {
		final i = index + offset;
		return i >= src.length ? -1 : (cast src.charCodeAt(i) : Int);
	}

	inline function bump():Int {
		final c = peek(0);
		index++;
		if (c == 10) { // \n
			line++;
			column = 1;
		} else if (c != 13) { // ignore \r for column accounting
			column++;
		}
		return c;
	}

	inline function pos():HxPos {
		return new HxPos(index, line, column);
	}

	static inline function isSpace(c:Int):Bool {
		return c == 9 || c == 10 || c == 13 || c == 32;
	}

	static inline function isIdentStart(c:Int):Bool {
		return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95; // A-Z a-z _
	}

	static inline function isIdentCont(c:Int):Bool {
		return isIdentStart(c) || (c >= 48 && c <= 57); // plus 0-9
	}

	static inline function isDigit(c:Int):Bool {
		return c >= 48 && c <= 57;
	}

	static inline function isHexDigit(c:Int):Bool {
		return isDigit(c) || (c >= "a".code && c <= "f".code) || (c >= "A".code && c <= "F".code);
	}

	static inline function isNumericSeparator(c:Int):Bool {
		return c == "_".code;
	}

	static inline function isNumericSuffixStart(c:Int):Bool {
		return c == "i".code || c == "I".code || c == "u".code || c == "U".code || c == "f".code || c == "F".code;
	}

	static function normalizeNumberText(text:String):String {
		return StringTools.replace(text == null ? "" : text, "_", "");
	}

	inline function isLeadingDotNumberStart():Bool {
		return isDigit(peek(1)) && (index == 0 || src.charCodeAt(index - 1) != ".".code);
	}

	function skipWhitespaceAndComments():Void {
		while (!eof()) {
			final c = peek(0);
			if (isSpace(c)) {
				bump();
				continue;
			}

			// Line comment: //
			if (c == 47 && peek(1) == 47) {
				bump();
				bump();
				while (!eof() && peek(0) != 10)
					bump();
				continue;
			}

			// Block comment: /* ... */
			if (c == 47 && peek(1) == 42) {
				bump();
				bump();
				while (!eof()) {
					final d = bump();
					if (d == 42 && peek(0) == 47) { // */
						bump();
						break;
					}
				}
				continue;
			}

			break;
		}
	}

	/** Object keys follow the language's reserved words. The parser also
		uses contextual tokens for as and super, and reads some keywords as names. */
	public static function isIdentifierKey(text:String):Bool {
		if (text.length == 0 || !isIdentStart(StringTools.fastCodeAt(text, 0)))
			return false;
		final lexer = new HxLexer(text);
		return switch lexer.readIdent(lexer.pos()).kind {
			case TKeyword(KAs | KSuper): lexer.eof();
			case TIdent("abstract" | "dynamic" | "enum" | "extends" | "extern" | "implements" | "interface" | "macro" | "operator" | "overload" | "override" | "typedef"): false;
			case TIdent(_): lexer.eof();
			default: false;
		};
	}

	function readIdent(startPos:HxPos):HxToken {
		final start = index;
		bump(); // first char
		while (!eof() && isIdentCont(peek(0)))
			bump();
		final text = src.substring(start, index);
		return switch (text) {
			case "package": token(TKeyword(KPackage), startPos);
			case "import": token(TKeyword(KImport), startPos);
			case "using": token(TKeyword(KUsing), startPos);
			case "as": token(TKeyword(KAs), startPos);
			case "class": token(TKeyword(KClass), startPos);
			case "public": token(TKeyword(KPublic), startPos);
			case "private": token(TKeyword(KPrivate), startPos);
			case "static": token(TKeyword(KStatic), startPos);
			case "inline": token(TKeyword(KInline), startPos);
			case "function": token(TKeyword(KFunction), startPos);
			case "return": token(TKeyword(KReturn), startPos);
			case "if": token(TKeyword(KIf), startPos);
			case "else": token(TKeyword(KElse), startPos);
			case "switch": token(TKeyword(KSwitch), startPos);
			case "case": token(TKeyword(KCase), startPos);
			case "default": token(TKeyword(KDefault), startPos);
			case "try": token(TKeyword(KTry), startPos);
			case "catch": token(TKeyword(KCatch), startPos);
			case "throw": token(TKeyword(KThrow), startPos);
			case "while": token(TKeyword(KWhile), startPos);
			case "do": token(TKeyword(KDo), startPos);
			case "for": token(TKeyword(KFor), startPos);
			case "in": token(TKeyword(KIn), startPos);
			case "break": token(TKeyword(KBreak), startPos);
			case "continue": token(TKeyword(KContinue), startPos);
			case "untyped": token(TKeyword(KUntyped), startPos);
			case "cast": token(TKeyword(KCast), startPos);
			case "var": token(TKeyword(KVar), startPos);
			case "final": token(TKeyword(KFinal), startPos);
			case "new": token(TKeyword(KNew), startPos);
			case "this": token(TKeyword(KThis), startPos);
			case "super": token(TKeyword(KSuper), startPos);
			case "true": token(TKeyword(KTrue), startPos);
			case "false": token(TKeyword(KFalse), startPos);
			case "null": token(TKeyword(KNull), startPos);
			case _: token(TIdent(text), startPos);
		}
	}

	function readNumber(startPos:HxPos):HxToken {
		final start = index;
		while (!eof() && (isDigit(peek(0)) || isNumericSeparator(peek(0))))
			bump();

		// Hex integer literals (Stage 3 expansion): `0xFF`, `0X7fffff`.
		//
		// Why
		// - The Haxe stdlib uses hex constants heavily (bit masks, float helpers).
		// - Without hex support we tokenize `0xFF` as `0` + `x` + `FF`, which quickly
		//   cascades into parse drift inside expressions.
		if (!eof() && index == start + 1 && src.charCodeAt(start) == "0".code && (peek(0) == "x".code || peek(0) == "X".code)) {
			bump(); // 'x' or 'X'
			while (!eof()) {
				final c = peek(0);
				if (!isHexDigit(c) && !isNumericSeparator(c))
					break;
				bump();
			}
			final numericEnd = index;
			final suffix = consumeNumericSuffix();
			final text = normalizeNumberText(src.substring(start, numericEnd));
			// A suffixed literal keeps its raw text for `HxParser.intLiteralExpr`.
			if (suffix.length > 0)
				return suffixedIntToken(text, suffix, startPos);
			// An invalid wide literal keeps its text; `HxParser` rejects it only where it
			// parses an expression or pattern, so skipped regions such as metadata
			// arguments stay tolerant, as upstream does.
			final value = HxIntegerLiteral.hexadecimal(text);
			return token(TInt(value == null ? 0 : value), startPos, text, suffix);
		}

		var isFloat = false;
		final dotExponent = (peek(1) == "e".code || peek(1) == "E".code)
			&& (isDigit(peek(2)) || ((peek(2) == "+".code || peek(2) == "-".code) && isDigit(peek(3))));
		if (!eof() && peek(0) == ".".code && peek(1) != ".".code && (isDigit(peek(1)) || dotExponent || !isIdentStart(peek(1)))) {
			isFloat = true;
			bump(); // '.'
			while (!eof() && (isDigit(peek(0)) || isNumericSeparator(peek(0))))
				bump();
		}

		// Scientific notation (Stage 3 expansion): `1e-5`, `1E10`, `3.14e+2`.
		//
		// Why
		// - Upstream-ish test suites (e.g. utest) use constants like `1e-5`.
		// - Without exponent support, we tokenize `1e-5` as `TInt(1)` then `TIdent("e")`..., which
		//   cascades into `EUnsupported` placeholders in bring-up rungs.
		if (!eof() && (peek(0) == "e".code || peek(0) == "E".code)) {
			var off = 1;
			final sign = peek(1);
			if (sign == "+".code || sign == "-".code)
				off = 2;
			if (isDigit(peek(off))) {
				isFloat = true;
				bump(); // 'e' or 'E'
				if (peek(0) == "+".code || peek(0) == "-".code)
					bump();
				while (!eof() && (isDigit(peek(0)) || isNumericSeparator(peek(0))))
					bump();
			}
		}

		final numericEnd = index;
		final suffix = consumeNumericSuffix();
		final text = normalizeNumberText(src.substring(start, numericEnd));
		if (isFloat || StringTools.startsWith(suffix.toLowerCase(), "f")) {
			final value = Std.parseFloat(text);
			return token(TFloat(value), startPos, text, suffix);
		}
		// A suffixed literal keeps its raw text for `HxParser.intLiteralExpr`.
		if (suffix.length > 0)
			return suffixedIntToken(text, suffix, startPos);
		// Upstream types a decimal literal outside the signed 32-bit range as Float.
		// Keep the raw text: the parser folds `-2147483648` back into the minimum Int.
		final value = HxIntegerLiteral.decimal(text);
		return value == null ? token(TFloat(Std.parseFloat(text)), startPos, text, suffix) : token(TInt(value), startPos, text, suffix);
	}

	/** A suffixed integer such as `10i64` keeps its raw text; the parser selects its type from the suffix. */
	function suffixedIntToken(text:String, suffix:String, startPos:HxPos):HxToken {
		final value = Std.parseInt(text);
		return token(TInt(value == null ? 0 : value), startPos, text, suffix);
	}

	function readLeadingDotNumber(startPos:HxPos):HxToken {
		final start = index;
		bump(); // '.'
		while (!eof() && (isDigit(peek(0)) || isNumericSeparator(peek(0))))
			bump();

		if (!eof() && (peek(0) == "e".code || peek(0) == "E".code)) {
			var off = 1;
			final sign = peek(1);
			if (sign == "+".code || sign == "-".code)
				off = 2;
			if (isDigit(peek(off))) {
				bump(); // 'e' or 'E'
				if (peek(0) == "+".code || peek(0) == "-".code)
					bump();
				while (!eof() && (isDigit(peek(0)) || isNumericSeparator(peek(0))))
					bump();
			}
		}

		final numericEnd = index;
		final suffix = consumeNumericSuffix();
		final text = normalizeNumberText(src.substring(start, numericEnd));
		return token(TFloat(Std.parseFloat(text)), startPos, text, suffix);
	}

	function consumeNumericSuffix():String {
		final start = index;
		if (!eof() && isNumericSuffixStart(peek(0))) {
			bump();
			while (!eof() && isIdentCont(peek(0)))
				bump();
		}
		return src.substring(start, index);
	}

	function copyQuotedInterpolationPart(buf:StringBuf, quote:Int):Void {
		// The opening quote has already been copied. Copy until the matching close,
		// preserving escaped characters so braces inside nested strings do not affect
		// the surrounding `${...}` depth.
		while (!eof()) {
			final c = bump();
			buf.addChar(c);
			if (c == "\\".code) {
				if (!eof())
					buf.addChar(bump());
				continue;
			}
			if (c == quote)
				return;
		}
	}

	function copyInterpolationBracePayload(buf:StringBuf):Void {
		// Called after `${` has been copied from inside an outer string.
		//
		// Why
		// - Interpolation payloads are expressions, so quotes inside them belong to
		//   the payload, not to the enclosing string literal.
		// - Without this, a string like `'value ${Config.read('key')}'` terminates at
		//   the inner `'key'` and leaves the body parser at a `body_parse_error`.
		var depth = 1;
		while (!eof() && depth > 0) {
			final c = bump();
			buf.addChar(c);
			switch (c) {
				case "'".code | "\"".code:
					copyQuotedInterpolationPart(buf, c);
				case "{".code:
					depth++;
				case "}".code:
					depth--;
				case "\\".code:
					if (!eof())
						buf.addChar(bump());
				case _:
			}
		}
	}

	function readString(startPos:HxPos):HxToken {
		// Opening quote
		bump();
		final buf = new StringBuf();

		while (!eof()) {
			final c = bump();
			if (c == 34) { // "
				return token(TString(buf.toString(), false), startPos);
			}
			if (c == 92) { // backslash
				final decoded = HxStringEscape.read({source: src, offset: index, position: pos()});
				while (index < decoded.nextIndex)
					bump();
				buf.add(decoded.value);
				continue;
			}
			buf.addChar(c);
		}
		throw new HxParseError("Unterminated string literal", startPos);
	}

	function readSingleQuotedString(startPos:HxPos):HxToken {
		// Opening quote
		bump();
		final buf = new StringBuf();

		while (!eof()) {
			final c = bump();
			if (c == "$".code && peek(0) == "{".code) {
				buf.addChar(c);
				buf.addChar(bump());
				copyInterpolationBracePayload(buf);
				continue;
			}
			if (c == "'".code) {
				return token(TString(buf.toString(), true), startPos);
			}
			if (c == 92) { // backslash
				final decoded = HxStringEscape.read({source: src, offset: index, position: pos()});
				while (index < decoded.nextIndex)
					bump();
				buf.add(decoded.value);
				continue;
			}
			buf.addChar(c);
		}
		throw new HxParseError("Unterminated string literal", startPos);
	}

	function readRegexLiteral(startPos:HxPos):HxToken {
		// Regex literal: `~/pattern/flags`.
		//
		// Why this lives in the lexer
		// - Regex bodies can contain `//` and escaped slashes. If the parser tries to
		//   consume those characters through normal tokenization, the lexer can classify
		//   part of the regex as a line comment.
		// - Returning a single token preserves the exact pattern text and keeps postfix
		//   parsing (`~/x/.match(...)`) in the normal expression parser.
		bump(); // '~'
		bump(); // '/'
		final pattern = new StringBuf();
		var escaped = false;
		while (!eof()) {
			final c = bump();
			if (escaped) {
				pattern.addChar(c);
				escaped = false;
				continue;
			}
			if (c == "\\".code) {
				pattern.addChar(c);
				escaped = true;
				continue;
			}
			if (c == "/".code) {
				final flags = new StringBuf();
				while (!eof()) {
					final f = peek(0);
					final isLower = f >= "a".code && f <= "z".code;
					final isUpper = f >= "A".code && f <= "Z".code;
					if (!isLower && !isUpper)
						break;
					flags.addChar(bump());
				}
				return token(TRegex(pattern.toString(), flags.toString()), startPos);
			}
			pattern.addChar(c);
		}
		throw new HxParseError("Unterminated regex literal", startPos);
	}

	/**
		Read the inline markup literal whose `<` is at `start`, move past it, and return its source
		text from `<` to the end of the literal.

		Haxe 4.3.7 reads the literal in its lexer (`lexer.ml` `lex_xml` and `not_xml`):
		- the tag name follows `<` directly and may be empty, which starts a fragment (`<>...</>`);
		- an opening tag with the same name nests; `</name>` closes one level and ends the literal at
		  the outermost level;
		- `/>` closes the opening tag that was read last when it has the literal's name, so `<br/>`
		  and `<a><a /></a>` end where upstream ends them; a fragment cannot close itself this way;
		- everything else, including quotes, `//`, `/*` and line breaks, is plain text.
		Non-ASCII characters count as name characters; upstream accepts most of them.
	**/
	public function readMarkupLiteral(start:Int):String {
		moveTo(start);
		final startPos = pos();
		bump(); // `<`
		final name = markupName();
		final openTag = "<" + name;
		final closeTag = "</" + name + ">";
		var depth = 0;
		var inOpenTag = name.length > 0;
		while (true) {
			if (eof())
				throw new HxParseError("Unterminated markup literal", startPos);
			final c = peek(0);
			if (c == "<".code) {
				final closing = markupClosingTagAt();
				if (closing != null) {
					for (_ in 0...closing.length)
						bump();
					if (closing == closeTag) {
						if (depth == 0)
							return src.substring(start, index);
						depth--;
					}
					inOpenTag = false;
				} else {
					bump();
					final tag = "<" + markupName();
					inOpenTag = tag == openTag;
					if (inOpenTag)
						depth++;
				}
			} else if (c == "/".code && peek(1) == ">".code) {
				bump();
				bump();
				if (inOpenTag)
					depth--;
				if (depth < 0)
					return src.substring(start, index);
				inOpenTag = false;
			} else {
				bump();
			}
		}
	}

	/** Move the cursor to `target`, keeping line and column right. */
	function moveTo(target:Int):Void {
		if (target < index) {
			index = 0;
			line = 1;
			column = 1;
		}
		while (index < target && !eof())
			bump();
	}

	static inline function isMarkupNameStart(c:Int):Bool {
		return isIdentStart(c) || c == "$".code || c == ":".code || c >= 0x80;
	}

	static inline function isMarkupNameChar(c:Int):Bool {
		return isMarkupNameStart(c) || isDigit(c) || c == "-".code || c == ".".code;
	}

	/** Length of the markup name at `offset` from the cursor; zero when no name starts there. */
	function markupNameLength(offset:Int):Int {
		if (!isMarkupNameStart(peek(offset)))
			return 0;
		var length = 1;
		while (isMarkupNameChar(peek(offset + length)))
			length++;
		return length;
	}

	function markupName():String {
		final length = markupNameLength(0);
		final name = src.substr(index, length);
		for (_ in 0...length)
			bump();
		return name;
	}

	/** `</name>` at the cursor, or null. */
	function markupClosingTagAt():Null<String> {
		if (peek(1) != "/".code)
			return null;
		final length = markupNameLength(2);
		if (peek(2 + length) != ">".code)
			return null;
		return src.substr(index, length + 3);
	}

	public function next():HxToken {
		skipWhitespaceAndComments();
		final p = pos();
		if (eof())
			return token(TEof, p);

		final c = peek(0);
		return switch (c) {
			case 123:
				bump();
				token(TLBrace, p); // {
			case 125:
				bump();
				token(TRBrace, p); // }
			case 40:
				bump();
				token(TLParen, p); // (
			case 41:
				bump();
				token(TRParen, p); // )
			case 59:
				bump();
				token(TSemicolon, p); // ;
			case 58:
				bump();
				token(TColon, p); // :
			case 46 if (isLeadingDotNumberStart()):
				readLeadingDotNumber(p);
			case 46:
				bump();
				token(TDot, p); // .
			case 44:
				bump();
				token(TComma, p); // ,
			case 34: readString(p); // "
			case 39: readSingleQuotedString(p); // '
			case _ if (isDigit(c)): readNumber(p);
			case _ if (isIdentStart(c)): readIdent(p);
			case 126 if (peek(1) == 47): readRegexLiteral(p); // ~/
			case _:
				// Bootstrap behavior: do not fail on unknown punctuation yet.
				// We only need enough tokenization to skip bodies and find top-level
				// declarations; full expression/type lexing comes later.
				bump();
				token(TOther(c), p);
		}
	}
}
