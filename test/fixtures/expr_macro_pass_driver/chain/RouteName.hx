import haxe.macro.Expr;

/** A macro receives the abstract instance as syntax, even in a mixed plugin module. */
abstract RouteName<T>(String) {
	public function new(path:String)
		this = path;

	public macro function describe(site:Expr):Expr {
		final name = haxe.macro.TypeTools.toString(haxe.macro.Context.typeof(site));
		return macro $v{name};
	}
}

class Visit {
	static function requireName(actual:String):Void {
		if (actual.indexOf("Float") < 0)
			throw "receiver lost its parameter";
	}

	public static function check():Void {
		final path = new RouteName<Float>("a");
		requireName(path.describe());
	}
}
