package pk;

/** Int-backed enum abstract with both explicit and implicit incrementing values. */
enum abstract MyKind(Int) {
	var Element = 0;
	var Text = 1;
	var Comment;
}

/** String-backed enum abstract with explicit and implicit member-name values. */
enum abstract MyTag(String) {
	var Alpha = "alpha";
	var Beta;
}

/** Int-backed enum abstract with ordering operators to exercise `<`, `<=`, `>`, `>=`. */
enum abstract Ordered(Int) {
	var Low = 1;
	var High = 10;

	@:op(A < B) static function lt(a:Ordered, b:Ordered):Bool;

	@:op(A <= B) static function lte(a:Ordered, b:Ordered):Bool;

	@:op(A > B) static function gt(a:Ordered, b:Ordered):Bool;

	@:op(A >= B) static function gte(a:Ordered, b:Ordered):Bool;
}

/** Enum abstract with a cross-type `@:op(A == B)` to prove comparison context does not reject valid overrides. */
enum abstract Flex(Int) {
	var Zero = 0;
	var One = 1;

	@:op(A == B) static function eqText(a:Flex, b:String):Bool
		return (cast a : Int) == Std.parseInt(b);
}

/** Ordinary enum in a separate module to exercise contextual singleton comparisons. */
enum Tone {
	Warm;
	Cool;
}
