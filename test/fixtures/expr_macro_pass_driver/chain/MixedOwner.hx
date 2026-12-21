import haxe.macro.Expr;

/** The plugin runs the helper. Only the target program runs the instance method. */
class MixedOwner {
	public function new() {}

	public function result():Int {
		return MixedOwner.keep(37);
	}

	public static function main():Void {
		if (new MixedOwner().result() != 37)
			throw "wrong expansion";
	}

	public static macro function keep(value:Expr):Expr {
		return relay(value);
	}

	static function relay(value:Expr):Expr {
		return value;
	}
}
