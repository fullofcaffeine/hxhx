function isMetadataNameToken(kind:HxTokenKind):Bool {
	return switch kind {
		case TIdent(_) | TKeyword(_): true;
		case _: false;
	};
}

function tokenEnd(token:HxToken, fallback:Int):Int {
	return token.endIndex == null ? fallback : token.endIndex;
}

function writeMaskedSpan(out:StringBuf, source:String, from:Int, to:Int, emitSeparator:Bool):Void {
	var wroteSeparator = !emitSeparator;
	for (i in from...to) {
		final character = source.charAt(i);
		if (character == "\n" || character == "\r" || character == "\t") {
			out.add(character);
		} else if (!wroteSeparator) {
			out.add(";");
			wroteSeparator = true;
		} else {
			out.add(" ");
		}
	}
}

/**
	Only braced interpolation contains expressions. A bare $name ends at the
	identifier, so a following dot is literal text. Use token boundaries for
	nested braces and strings, and scan each payload as an independent expression.
**/
private function appendInterpolations(out:StringBuf, text:String):Void {
	var offset = 0;
	while (offset < text.length) {
		final dollar = text.indexOf("$", offset);
		if (dollar < 0)
			return;
		offset = dollar + 1;
		if (text.charAt(offset) == "$") {
			offset++;
			continue;
		}
		if (text.charAt(offset) != "{")
			continue;
		final payload = text.substr(offset + 1);
		final lexer = new HxLexer(payload);
		var depth = 1;
		while (depth > 0) {
			final token = lexer.next();
			switch token.kind {
				case TEof:
					return;
				case TLBrace:
					depth++;
				case TRBrace:
					depth--;
					if (depth == 0) {
						out.add(maskCommentsAndMetadata(payload.substr(0, token.pos.index)));
						out.add(";");
						offset += token.pos.index + 2;
					}
				default:
			}
		}
	}
}

/**
	Mask comments, literal text and `@:` metadata before heuristic dependency scanning.

	Macro-entrypoint metadata (`@:build(...)`, `@:autoBuild(...)`, `@:genericBuild(...)`) names
	compile-time macro classes that do not belong to the ordinary target compilation graph.
	Masking only the exact `@:name` (plus optional dotted segments and immediately adjacent
	`(...)` argument list) keeps same-line declarations intact — for example
	`@:keep class Child extends Base {}`, `@:genericBuild(M.b()) class Child extends Base {}`,
	`@:optional var m:haxe.ds.ObjectMap<String, Int>;`, and `@:privateAccess (Helper.run())` —
	while excluding single-line, midline, and multiline `@:build(...)` / `@:genericBuild(...)`
	arguments.
**/
function maskCommentsAndMetadata(source:String):String {
	if (source == null || source.length == 0)
		return "";
	final tokens = HxLexer.tokenize(source);
	final out = new StringBuf();
	var copied = 0;
	var idx = 0;
	while (idx < tokens.length) {
		final token = tokens[idx];
		final start = token.pos.index;
		final end = tokenEnd(token, start);
		writeMaskedSpan(out, source, copied, start, false);
		copied = start;
		if (token.kind == TEof)
			return out.toString();

		final isAtColon = switch token.kind {
			case TOther(code) if (code == "@".code): idx + 1 < tokens.length && tokens[idx + 1].kind == TColon && tokens[idx + 1].pos.index == end;
			case _: false;
		};
		if (isAtColon) {
			var cursor = idx + 2;
			var metaEnd = tokenEnd(tokens[idx + 1], tokens[idx + 1].pos.index);
			if (cursor < tokens.length && tokens[cursor].pos.index == metaEnd && isMetadataNameToken(tokens[cursor].kind)) {
				metaEnd = tokenEnd(tokens[cursor], tokens[cursor].pos.index);
				cursor++;
				while (cursor + 1 < tokens.length
					&& tokens[cursor].kind == TDot
					&& tokens[cursor].pos.index == metaEnd
					&& isMetadataNameToken(tokens[cursor + 1].kind)
					&& tokens[cursor + 1].pos.index == tokenEnd(tokens[cursor], tokens[cursor].pos.index)) {
					metaEnd = tokenEnd(tokens[cursor + 1], tokens[cursor + 1].pos.index);
					cursor += 2;
				}
				// Only consume `(...)` when `(` immediately follows the metadata name with no
				// intervening whitespace, so `@:privateAccess (Helper.run())` keeps `(Helper.run())`.
				if (cursor < tokens.length && tokens[cursor].kind == TLParen && tokens[cursor].pos.index == metaEnd) {
					var depth = 0;
					while (cursor < tokens.length && tokens[cursor].kind != TEof) {
						final curKind = tokens[cursor].kind;
						metaEnd = tokenEnd(tokens[cursor], tokens[cursor].pos.index);
						cursor++;
						if (curKind == TLParen) {
							depth++;
						} else if (curKind == TRParen) {
							depth--;
							if (depth == 0)
								break;
						}
					}
				}
			}
			writeMaskedSpan(out, source, start, metaEnd, true);
			copied = metaEnd;
			idx = cursor;
			continue;
		}

		switch token.kind {
			case TString(text, interpolate):
				out.add(";");
				if (interpolate)
					appendInterpolations(out, text);
			case TRegex(_, _):
				out.add(";");
			default:
				out.add(source.substring(start, end));
		}
		copied = end;
		idx++;
	}
	return out.toString();
}

/**
	Find qualified type candidates when module loading cannot yet rely on typed references.

	Eager and lazy loading share this scan. Whitespace between path tokens is allowed.
**/
function qualifiedTypePaths(source:String, ?defines:haxe.ds.StringMap<String>):Array<String> {
	if (source == null || source.length == 0)
		return [];

	final text = maskCommentsAndMetadata(source);
	final candidates = new haxe.ds.StringMap<Bool>();
	final paths = ~/\b(([A-Za-z_][A-Za-z0-9_]*\s*\.\s*)+[A-Z][A-Za-z0-9_]*)\b/g;
	final whitespace = ~/\s+/g;
	// Keep Unicode cursor advancement inside EReg. Mixing matchSub offsets with
	// matchedPos can repeat a match forever on the upstream eval host.
	paths.map(text, matched -> {
		final dep = whitespace.replace(matched.matched(1), "");
		if (!HxConditionalCompilation.isInactiveTargetQualifiedTypePath(dep, defines))
			candidates.set(dep, true);
		return matched.matched(0);
	});
	final out = [for (dep in candidates.keys()) dep];
	out.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));
	return out;
}
