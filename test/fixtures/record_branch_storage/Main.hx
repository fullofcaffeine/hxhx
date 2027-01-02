import haxe.macro.Expr;

typedef Sample = {
	final size:Int;
	final ?unit:String;
}

typedef Point = {file:String, min:Int, max:Int};

/** Exercise the same fields after inline expansion, branch selection and typedef resolution. */
class Main {
	static extern inline function read(row:{final size:Int;}):Int
		return row.size;

	static extern inline function nested(row:{final data:Sample;}):Int
		return row.data.size;

	static function count(xs:Array<Int>)
		Sys.println(xs.length);

	static function point():Point
		return {file: "a", min: 2, max: 3};

	static function choose(flag:Bool) {
		final row = flag ? {x: 1, y: null} : {x: 2, y: 3};
		final xs = [row.x, 4];
		count(xs);
		Sys.println(row.y);
		final other = if (flag) {x: 3, y: "yes"} else {x: 4, y: null};
		final item = switch flag {
			case true: {x: 5, y: null};
			default: {x: 6, y: {id: 2}};
		};
		final rows = [{x: 7, y: null}, {x: 8, y: 9}];
		count([other.x, item.x, rows[0].x]);
	}

	static function main() {
		Sys.println(read({size: 7}));
		Sys.println(nested({data: {size: 8}}));
		choose(true);
		choose(false);
		final e:Expr = {expr: EConst(CInt("7")), pos: point()};
		Sys.println(e.pos.min);
	}
}
