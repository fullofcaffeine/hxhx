/**
	A read of an unknown field on an abstract with an `@:op(a.b)` method calls that method with the
	field name, as in Haxe 4.3.7: `table.width` is `table.resolve("width")`. haxe.xml.Access reads
	`x.nodes.m` this way. The operations live in their own class, declared before `Main`, so that
	calls from `main` cannot supply the evidence.
**/
abstract Table(Map<String, Int>) {
	public inline function new()
		this = ["width" => 3, "height" => 4];

	@:op(a.b)
	public function resolve(name:String):Int
		return this.exists(name) ? this.get(name) : 0;
}

abstract StaticTable(Map<String, Int>) from Map<String, Int> {
	public inline function new()
		this = ["width" => 5, "height" => 6];

	@:resolve
	static function resolve2(lhs:StaticTable, name:String):Int
		return lhs.get().exists(name) ? lhs.get().get(name) : 0;

	function get():Map<String, Int>
		return this;
}

class Ops {
	/** `scale` is an Int only when `table.width` reads as the resolver's Int. **/
	public static function area(table:Table, scale)
		return table.width * table.height + scale;

	public static function missing(table:Table, fallback)
		return table.depth == 0 ? fallback : "deep";

	public static function staticArea(table:StaticTable, delta)
		return table.width * table.height + delta;
}

class Main {
	static function main() {
		final table = new Table();
		Sys.println(Ops.area(table, 1));
		Sys.println(Ops.missing(table, "flat"));
		final staticTable = new StaticTable();
		Sys.println(Ops.staticArea(staticTable, 2));
	}
}
