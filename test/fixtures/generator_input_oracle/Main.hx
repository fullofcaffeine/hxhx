abstract class Base {
	public function new() {}

	public function cost():Int {
		return 0;
	}
}

enum Parcel {
	Letter;
	Box(units:Int);
}

abstract Weight(Int) from Int to Int {
	@:op(A + B)
	public static function plus(left:Weight, right:Weight):Weight {
		return (left : Int) + (right : Int);
	}

	@:op(-A)
	public static function negate(value:Weight):Weight {
		return -(value : Int);
	}
}

@:enum abstract Tint(Int) {
	var Amber = 1;
	var Blue = 2;
}

final class Main extends Base {
	@:keep public static var total:Int = 7;
	public static final batch:Int = 3;

	@:native("box_count") public var count:Int = 2;
	public final fee:Int = 4;
	@:isVar public var label(get, set):Int = 5;

	static function __init__():Void {
		total++;
	}

	public function new() {
		super();
	}

	function get_label():Int {
		return label;
	}

	function set_label(value:Int):Int {
		return label = value;
	}

	override public function cost():Int {
		return count + fee;
	}

	static function unpack(item:Parcel):Int {
		return switch item {
			case Letter: 1;
			case Box(units): units;
		}
	}

	static function lift(value:Int):Int->Int {
		final offset = value + 1;
		return delta -> offset + delta;
	}

	static function lower(value:Int):Int {
		final offset = value - 1;
		return offset;
	}

	static function main():Void {
		final shade = Tint.Amber;
		final weight:Weight = 2;
		final sum:Weight = weight + weight;
		total += new Main().cost() + lift(sum)(lower(unpack(Box(6))));
	}
}
