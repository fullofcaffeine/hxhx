/**
	Prints what `TypedBody.describe` sees in the typed body of `Context.typeExpr`.
	`upstream.stdout` is haxe 4.3.7's output; `expected.stdout` is hxhx's, with the placeholder.
**/
class Main {
	static function main():Void {
		// Parenthesized until `haxe_ocaml-9sj5p.2` records root positions on binary expressions.
		Sys.println(TypedBody.describe((1 + 2)));
		Sys.println(TypedBody.describe(("a" + "b")));
		Sys.println(TypedBody.store((1 + 2)));
	}
}
