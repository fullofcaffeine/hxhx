/**
	Masks parser-recorded quoted `macro` spans when scanning Haxe source for implicit dependencies.

	Why
	- Heuristic dependency discovery (`ResolverStage` and `ModuleLoader`) scans filtered source
	  text for qualified type paths (such as `utest.Assert` or `js.Browser`) and same-package type
	  references so referenced modules are loaded without waiting for full typing.
	- Inside a `macro` quotation (`macro { ... }`, `macro :Type`, `macro class ... { ... }`, or
	  `case macro ...:`), those references describe AST syntax to emit for the target build, not
	  dependencies of the macro build itself. Loading them during a macro plugin compile pulls
	  target-only modules like `js.Browser` or `cpp.NativeGc` into the macro compile and breaks it.
	- Unquoted splices (`${...}`, `$e{...}`, `$v{...}`, `$i{...}`, `$b{...}`, `$a{...}`, `$p{...}`,
	  bare `$ident`, and `@:pos(...)`) execute in the surrounding macro code, so their payloads
	  must stay visible to dependency scanning, while any nested `macro` quotation inside a splice
	  is masked again.

	How
	- `HxParser` records exact host-string `[start, end)` index pairs for quoted macro spans while
	  parsing the module's filtered source (and sub-parsers for abstract bodies).
	- `maskSpans` replaces characters inside those spans with ASCII spaces while preserving `\n`
	  and `\r`, maintaining exact source length and line/column offsets just like
	  `HxLexer.maskComments` and `TyMacroTargetView.sourceWithoutOmittedMacroBodies`.
	- `collectClassQuoteSpans` token-scans the balanced body slice of `macro class` /
	  `macro interface` declarations with `HxLexer` so quoted headers and member bodies are
	  masked while unquoted splice payloads stay visible (and nested `macro` expressions inside
	  those splices are recursively collected via `HxParser`).

	Invariants
	- Stateless utility with zero mutable static state, safe under concurrent or reused native
	  compilation-server requests.
**/
class HxMacroQuotationMask {
	/**
		Replace every character in each host-index `[start, end)` pair in `spans` with `' '`,
		preserving `\n` and `\r` so source length and line structure remain unchanged.

		Spans are encoded as a flat array `[start0, end0, start1, end1, ...]`. Unsorted or
		overlapping pairs are normalized cleanly; out-of-range indices are clamped to
		`[0, source.length]`, empty/inverted pairs are ignored, and an odd trailing element is
		ignored.
	**/
	public static function maskSpans(source:String, spans:Null<Array<Int>>):String {
		if (source == null || source.length == 0 || spans == null || spans.length < 2)
			return source;

		final normalized = new Array<{start:Int, end:Int}>();
		var i = 0;
		while (i + 1 < spans.length) {
			var start = spans[i];
			var end = spans[i + 1];
			if (start < 0)
				start = 0;
			if (end > source.length)
				end = source.length;
			if (end > start)
				normalized.push({start: start, end: end});
			i += 2;
		}
		if (normalized.length == 0)
			return source;

		normalized.sort((left,
				right) -> left.start < right.start ? -1 : (left.start > right.start ? 1 : (left.end < right.end ? -1 : (left.end > right.end ? 1 : 0))));

		final out = new StringBuf();
		var cursor = 0;
		for (span in normalized) {
			final start = span.start < cursor ? cursor : span.start;
			final end = span.end;
			if (end <= start)
				continue;
			if (start > cursor)
				out.addSub(source, cursor, start - cursor);
			for (index in start...end) {
				final code = StringTools.fastCodeAt(source, index);
				out.addChar(code == "\n".code ? "\n".code : (code == "\r".code ? "\r".code : " ".code));
			}
			cursor = end;
		}
		if (cursor < source.length)
			out.addSub(source, cursor, source.length - cursor);
		return out.toString();
	}

	/**
		Append flat `[start, end)` host-index spans from `spans` into `dest`, shifting each bound
		by `offset` and clamping into `[clampMin, clampMax]`. Empty or inverted spans are dropped.
	**/
	public static function appendRebasedSpans(dest:Array<Int>, spans:Null<Array<Int>>, offset:Int, clampMin:Int, clampMax:Int):Void {
		if (dest == null || spans == null || spans.length < 2 || clampMax <= clampMin)
			return;
		var i = 0;
		while (i + 1 < spans.length) {
			var start = spans[i] + offset;
			var end = spans[i + 1] + offset;
			if (start < clampMin)
				start = clampMin;
			if (end > clampMax)
				end = clampMax;
			if (end > start) {
				dest.push(start);
				dest.push(end);
			}
			i += 2;
		}
	}

	/**
		Collect quoted `macro` spans from an unquoted expression payload (such as `@:pos(...)` or
		a braced splice inside `macro class ... { ... }`) and append them into `dest` rebased by
		`payloadHostStart`.
	**/
	public static function collectNestedExprQuoteSpans(payload:String, payloadHostStart:Int, dest:Array<Int>, authoredSyntax:Bool = false,
			?filePath:String):Void {
		if (dest == null || payload == null || payload.length == 0 || payload.indexOf("macro") < 0)
			return;
		final sub = new HxParser(payload, authoredSyntax, filePath);
		try {
			sub.parseExpr(() -> sub.cur.kind.match(TEof));
		} catch (_:HxParseError) {} catch (_:String) {}
		appendRebasedSpans(dest, sub.getMacroQuoteSpans(), payloadHostStart, payloadHostStart, payloadHostStart + payload.length);
	}

	/**
		Parse `source` once as a single expression, optionally appending any rebased quoted `macro`
		spans into `dest` when `dest != null` and `startHost >= 0`.
	**/
	public static function parseExprCollectingQuoteSpans(source:String, ?filePath:String, ?startHost:Int, ?dest:Array<Int>):HxExpr {
		final parser = new HxParser(source, false, filePath);
		final expr = parser.parseExpr(() -> parser.cur.kind.match(TEof));
		if (dest != null && startHost != null && startHost >= 0)
			appendRebasedSpans(dest, parser.getMacroQuoteSpans(), startHost, startHost, startHost + source.length);
		return expr;
	}

	/**
		Token-scan a `macro class ... { ... }` or `macro interface ... { ... }` slice (whose host
		offset in the enclosing source is `baseOffset`) and return flat `[start, end)` host-index
		spans covering every quoted region while leaving unquoted splices (`${...}`, `$e{...}`,
		`$v{...}`, `$i{...}`, `$b{...}`, `$a{...}`, `$p{...}`, bare `$ident`, and `@:pos(...)`)
		unmasked. Any nested `macro` quotation inside an unquoted splice payload is masked
		recursively.
	**/
	public static function collectClassQuoteSpans(slice:String, baseOffset:Int):Array<Int> {
		final out = new Array<Int>();
		if (slice == null || slice.length == 0)
			return out;

		final tokens = HxLexer.tokenize(slice);
		var maskedStart = 0;

		function flushMasked(until:Int):Void {
			if (until > maskedStart) {
				out.push(baseOffset + maskedStart);
				out.push(baseOffset + until);
			}
		}

		var idx = 0;
		while (idx < tokens.length) {
			final tok = tokens[idx];
			if (tok.kind.match(TEof))
				break;

			if (tok.kind.match(TOther("$".code)) && idx + 1 < tokens.length) {
				final next = tokens[idx + 1];
				if (next.kind.match(TLBrace)) {
					final closeIdx = findMatchingBrace(tokens, idx + 1);
					if (closeIdx > idx + 1) {
						final openEnd = tokenEnd(next);
						final closeStart = tokenStart(tokens[closeIdx]);
						flushMasked(openEnd);
						collectNestedExprQuoteSpans(slice.substring(openEnd, closeStart), baseOffset + openEnd, out);
						maskedStart = closeStart;
						idx = closeIdx + 1;
						continue;
					}
				} else {
					final tag = switch (next.kind) {
						case TIdent(name): name;
						case _: "";
					};
					final isBracedSplice = tag.length == 1
						&& isBracedSpliceTag(tag)
						&& idx + 2 < tokens.length
						&& tokens[idx + 2].kind.match(TLBrace)
						&& tokenEnd(next) == tokenStart(tokens[idx + 2])
						&& !precedesTypeOrHeaderSplice(tokens, idx);
					if (isBracedSplice) {
						final openBrace = tokens[idx + 2];
						final closeIdx = findMatchingBrace(tokens, idx + 2);
						if (closeIdx > idx + 2) {
							final openEnd = tokenEnd(openBrace);
							final closeStart = tokenStart(tokens[closeIdx]);
							flushMasked(openEnd);
							collectNestedExprQuoteSpans(slice.substring(openEnd, closeStart), baseOffset + openEnd, out);
							maskedStart = closeStart;
							idx = closeIdx + 1;
							continue;
						}
					}
					if (next.kind.match(TIdent(_)) || next.kind.match(TKeyword(_))) {
						final identStart = tokenStart(next);
						final identEnd = tokenEnd(next);
						flushMasked(identStart);
						maskedStart = identEnd;
						idx += 2;
						continue;
					}
				}
			} else if (tok.kind.match(TOther("@".code))
				&& idx + 3 < tokens.length
				&& tokens[idx + 1].kind.match(TColon)
				&& tokens[idx + 2].kind.match(TIdent("pos"))
				&& tokens[idx + 3].kind.match(TLParen)
				&& tokenStart(tokens[idx + 3]) == tokenEnd(tokens[idx + 2])) {
				final openParen = tokens[idx + 3];
				final closeIdx = findMatchingParen(tokens, idx + 3);
				if (closeIdx > idx + 3) {
					final openEnd = tokenEnd(openParen);
					final closeStart = tokenStart(tokens[closeIdx]);
					flushMasked(openEnd);
					collectNestedExprQuoteSpans(slice.substring(openEnd, closeStart), baseOffset + openEnd, out);
					maskedStart = closeStart;
					idx = closeIdx + 1;
					continue;
				}
			}

			idx += 1;
		}

		flushMasked(slice.length);
		return out;
	}

	static inline function tokenStart(token:HxToken):Int
		return token.pos.getIndex();

	static inline function tokenEnd(token:HxToken):Int
		return token.endIndex != null ? token.endIndex : token.pos.getIndex();

	static inline function isBracedSpliceTag(tag:String):Bool
		return tag == "e" || tag == "v" || tag == "i" || tag == "b" || tag == "a" || tag == "p";

	/**
		Avoid misreading a bare type/header splice immediately followed by a class or function body
		brace (such as `function f():$e{ ... }` or `class Foo extends $b{ ... }`) as a braced
		expression splice, while still allowing braced splices after colons in object literals
		(`{ label: $v{...} }`), ternaries (`cond ? a : $v{...}`), and switch cases
		(`case 0: $e{...}`).
	**/
	static function precedesTypeOrHeaderSplice(tokens:Array<HxToken>, dollarIdx:Int):Bool {
		if (dollarIdx <= 0)
			return false;
		return switch (tokens[dollarIdx - 1].kind) {
			case TColon:
				isFunctionReturnColon(tokens, dollarIdx - 1);
			case TKeyword(KClass):
				true;
			case TIdent(name): name == "interface" || name == "extends" || name == "implements";
			case _:
				false;
		};
	}

	/**
		Whether `tokens[colonIdx]` is the return-type colon of a function signature (`function f():`,
		`function f<T>():`, `function():`, `function new():`, or `function $name():`), as opposed to
		a ternary, object-literal, or switch-case colon (even when preceded by `)` like `ok ? f() :`
		or `case Foo(a):`).
	**/
	static function isFunctionReturnColon(tokens:Array<HxToken>, colonIdx:Int):Bool {
		if (colonIdx < 2 || !tokens[colonIdx - 1].kind.match(TRParen))
			return false;
		var depth = 0;
		var i = colonIdx - 1;
		while (i >= 0) {
			switch (tokens[i].kind) {
				case TRParen:
					depth += 1;
				case TLParen:
					depth -= 1;
					if (depth == 0)
						break;
				case _:
			}
			i -= 1;
		}
		if (i <= 0 || depth != 0)
			return false;
		var before = i - 1;
		if (tokens[before].kind.match(TOther(">".code))) {
			var angleDepth = 0;
			while (before >= 0) {
				if (tokens[before].kind.match(TOther(">".code))) {
					angleDepth += 1;
				} else if (tokens[before].kind.match(TOther("<".code))) {
					angleDepth -= 1;
					if (angleDepth == 0) {
						before -= 1;
						break;
					}
				}
				before -= 1;
			}
			if (before < 0 || angleDepth != 0)
				return false;
		}
		if (tokens[before].kind.match(TKeyword(KFunction)))
			return true;
		if (tokens[before].kind.match(TIdent(_)) || tokens[before].kind.match(TKeyword(KNew))) {
			var prev = before - 1;
			if (prev >= 0 && tokens[prev].kind.match(TOther("$".code)))
				prev -= 1;
			return prev >= 0 && tokens[prev].kind.match(TKeyword(KFunction));
		}
		return false;
	}

	static function findMatchingBrace(tokens:Array<HxToken>, openIdx:Int):Int {
		var depth = 0;
		var i = openIdx;
		while (i < tokens.length) {
			switch (tokens[i].kind) {
				case TLBrace:
					depth += 1;
				case TRBrace:
					depth -= 1;
					if (depth == 0)
						return i;
				case TEof:
					return -1;
				case _:
			}
			i += 1;
		}
		return -1;
	}

	static function findMatchingParen(tokens:Array<HxToken>, openIdx:Int):Int {
		var depth = 0;
		var i = openIdx;
		while (i < tokens.length) {
			switch (tokens[i].kind) {
				case TLParen:
					depth += 1;
				case TRParen:
					depth -= 1;
					if (depth == 0)
						return i;
				case TEof:
					return -1;
				case _:
			}
			i += 1;
		}
		return -1;
	}
}
