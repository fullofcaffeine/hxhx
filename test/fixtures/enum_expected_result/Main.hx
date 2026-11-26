/**
	An enum constructor call takes its type arguments from the expected enum type before its
	arguments are typed, as Haxe 4.3.7 does (haxe_ocaml-o7bp5, upstream issues/Issue6606):
	`Some(new Square(2))` passed for `Option<Shape>` is an `Option<Shape>`.
**/

import haxe.ds.Option;

interface Shape {
	function area():Int;
}

class Square implements Shape {
	final side:Int;

	public function new(side:Int)
		this.side = side;

	public function area():Int
		return side * side;
}

class Main {
	static function describe(shape:Option<Shape>):String {
		return switch shape {
			case Some(value): "area " + value.area();
			case None: "none";
		}
	}

	static function main() {
		function local(shape:Option<Shape>):String
			return describe(shape);
		final held:Option<Shape> = Some(new Square(4));
		Sys.println(describe(Some(new Square(2))) + " " + local(Some(new Square(3))) + " " + describe(held));
	}
}
