/** Preserve the element type of a parser's optional token buffer across a branch. */
class TokenProbe {
	static function collect(enabled:Bool):Array<HxToken> {
		final tokens = if (enabled) {
			[new HxToken(TIdent("Pear"), new HxPos(6, 1, 7))];
		} else {
			[];
		};
		final result = new Array<HxToken>();
		for (token in tokens)
			result.push(token);
		return result;
	}

	static function main():Void {
		final tokens = collect(true);
		Sys.println(tokens[0].getPos().toString());
		Sys.println(collect(false).length);
	}
}
