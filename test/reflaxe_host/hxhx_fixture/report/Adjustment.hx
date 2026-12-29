package report;

import haxe.ds.StringMap;

typedef Entry = {
	final name:String;
	final amount:Int;
}

class Box<T> {
	public final value:T;

	public function new(value:T) {
		this.value = value;
	}
}

class Missing {
	public final fallback:Int;

	public function new(fallback:Int) {
		this.fallback = fallback;
	}
}

interface Offset {
	function apply(value:Int):Int;
}

class Base {
	final shift:Int;

	public function new(shift:Int) {
		this.shift = shift;
	}

	public function apply(value:Int):Int {
		return value + shift;
	}
}

class Adjustment extends Base implements Offset {
	public function new(shift:Int) {
		super(shift);
	}

	override public function apply(value:Int):Int {
		return super.apply(value) * 2;
	}

	static function lookup(table:StringMap<Int>, name:String):Int {
		try {
			if (!table.exists(name))
				throw new Missing(1);
			return table.get(name);
		} catch (error:Missing) {
			return error.fallback;
		}
	}

	public static function initial(offset:Offset, entry:Entry):Int {
		final box = new Box<Int>(entry.amount);
		final table = new StringMap<Int>();
		final key = entry.name;
		final value = box.value;
		table.set(key, value);
		final extra = lookup(table, "extra");
		final adjust = (value:Int) -> value - extra;
		return adjust(offset.apply(lookup(table, entry.name)));
	}
}
