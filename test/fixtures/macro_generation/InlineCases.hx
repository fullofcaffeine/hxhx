/** Distinct expansions of the same helper must not share locals or leak a return. */
class InlineCases {
	static function offset(value:Int):Int
		return value + 2;

	static inline function step(value:Int, delta:Int = 3):Int {
		final adjusted = offset(value);
		return adjusted + delta;
	}

	static inline function pair(value:Int):Int
		return step(value) + step(value, 1);

	static inline function select(first:Int, second:Int):Int
		return first;

	static inline function next(value:Int):Int {
		value++;
		return value;
	}

	static inline function identity(value:Int):Int
		return value;

	// Only the generation test inspects these bodies. Neither should be a root.
	static inline function left(value:Int):Int
		return right(value);

	static inline function right(value:Int):Int
		return left(value);

	static inline function countdown(n:Int):Int
		return n == 0 ? 0 : countdown(n - 1);

	public static function rebound():Int {
		var worker = new Worker(1);
		final replace = function():Void {
			worker = new Worker(999);
		};
		return worker.runAfter(replace);
	}

	static inline function maybeBox():Null<Box>
		return new Box();

	static inline function make():Base
		return new Sub();

	static inline function create(b:Base):Box
		return new Box(b);

	static inline function invoke(fn:Void->Int):Null<Int>
		return fn();

	static inline function fail(msg:String):Int
		throw msg;

	public static function constructions():Void {
		final optional = maybeBox();
		final parent = make();
		final child = new Sub();
		final explicit = child.self();
		final inherited = child.implicit();
		final boxed = create(new Sub());
		final empty = create(null);
	}

	public static function result(localFn:Void->Int):Null<Int>
		return invoke(localFn);

	public static function failure(msg:String):Int
		return fail(msg);

	static inline function pick(?label:String, code:Int):String
		return label;

	public static function omitted():String
		return pick(42);

	// Haxe 4.3.7 requires a binding for the assignment expression in this call.
	public static function assigned(code:Int):String
		return pick(code = 42);

	static var total:Int = 0;

	static inline function addIf(enabled:Bool):Void {
		if (enabled)
			total += 1;
	}

	static inline function addOdd(limit:Int):Void {
		for (i in 0...limit)
			if (i % 2 == 1)
				total += i;
	}

	public static function conditional(enabled:Bool, limit:Int):Int {
		addIf(enabled);
		addOdd(limit);
		return total;
	}

	public static function ordered(value:Int):Int
		return select(value, value = 8);

	public static function repeated(value:Int):Int {
		step(value);
		final kept = identity;
		return kept(pair(value) + next(value) + value);
	}

	public static function main():Void {
		ordered(2);
		repeated(2);
		countdown(2);
		rebound();
		constructions();
		result(() -> 6);
		omitted();
		assigned(0);
		conditional(true, 4);
		try {
			failure("stop");
		} catch (message:String) {}
	}
}

class Worker {
	final id:Int;

	public function new(id:Int)
		this.id = id;

	function getId():Int
		return id;

	public inline function runAfter(cb:Void->Void):Int {
		cb();
		return getId();
	}
}

class Box {
	public function new(?value:Base) {}
}

class Base {
	public function new() {}

	public inline function self():Base
		return this;
}

class Sub extends Base {
	public function new()
		super();

	public function implicit():Base
		return self();
}
