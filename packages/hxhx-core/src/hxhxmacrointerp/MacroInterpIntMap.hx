package hxhxmacrointerp;

import haxe.ds.IntMap;
import hxhxmacrointerp.MacroInterpValue as Value;

/** Eval breaks integer hash bucket ties by insertion order. Keep that
	history with each interpreted map, including across a copy or a snapshot.
	Replacing a value preserves its rank, removing and reinserting does not. */
class MacroInterpIntMap implements haxe.Constraints.IMap<Int, Value> {
	var values = new IntMap<Value>();
	var ranks = new IntMap<Int>();
	var next = 0;
	var size = 0;

	public var buckets(default, null) = 16;

	public function new() {}

	public function set(key:Int, value:Value) {
		if (!values.exists(key)) {
			ranks.set(key, next++);
			if (++size > 2 * buckets)
				buckets *= 2;
		}
		values.set(key, value);
	}

	public function get(key:Int):Null<Value>
		return values.get(key);

	public function exists(key:Int):Bool
		return values.exists(key);

	public function rank(key:Int):Int
		return ranks.get(key);

	public function remove(key:Int):Bool {
		if (!values.remove(key))
			return false;
		size--;
		return ranks.remove(key);
	}

	public function clear() {
		values.clear();
		ranks.clear();
		size = next = 0;
	}

	public function copy():MacroInterpIntMap {
		final result = new MacroInterpIntMap();
		result.values = values.copy();
		result.ranks = ranks.copy();
		result.next = next;
		result.size = size;
		result.buckets = buckets;
		return result;
	}

	// VM iteration orders a budgeted snapshot of these keys before exposing it.
	public function keys():Iterator<Int>
		return values.keys();

	public function iterator():Iterator<Value>
		return values.iterator();

	public function keyValueIterator():KeyValueIterator<Int, Value>
		return values.keyValueIterator();

	public function toString():String
		return values.toString();
}
