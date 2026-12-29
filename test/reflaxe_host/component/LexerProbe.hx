/** Observe lookahead, rejected guards, fallback punctuation and both Unicode escape forms. */
class LexerProbe {
	static function main():Void {
		final lexer = new HxLexer('pear. 42 @ .5 ~/ab/i ~ "\\u0041\\u{42}\\103"');
		while (true) {
			final token = lexer.next();
			final kind = token.getKind();
			final text = switch kind {
				case TString(value, interpolate): "string=" + value + (interpolate ? " single" : " double");
				case _: Std.string(kind);
			};
			Sys.println(token.getPos().toString() + " " + text);
			if (kind == TEof)
				break;
		}
	}
}
