import haxe.macro.Expr;

using StringTools;

/** The plugin runs the helper. Only the target program runs the instance method. */
class MixedOwner {
	public function new() {}

	public function result():Int {
		return MixedOwner.keep(37);
	}

	public function hasPrefix():Bool {
		return MixedOwner.keep("ink").startsWith("i");
	}

	public static function main():Void {
		if (new MixedOwner().result() != 37 || !new MixedOwner().hasPrefix())
			throw "wrong expansion";
	}

	public static macro function keep(value:Expr):Expr {
		return relay(value);
	}

	static function relay(value:Expr):Expr {
		return value;
	}
}
