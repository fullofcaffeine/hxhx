package hxhxmacrointerp;

import haxe.ds.IntMap;
import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import hxhxmacrointerp.MacroInterpValue as Value;

/** Copy mutable host data once per consumer. Remember each container before
	copying its children so shared or recursive type references remain local
	to this snapshot. Scalar values and callable handles retain their identity. */
function snapshot(values:Array<Value>):Array<Value> {
	// The mutable payloads, rather than their enum wrappers, are object keys.
	final arrays = new ObjectMap<Array<Value>, Value>();
	final enums = new ObjectMap<Array<Value>, Value>();
	final objects = new ObjectMap<StringMap<Value>, Value>();
	final instances = new ObjectMap<StringMap<Value>, Value>();
	final strings = new ObjectMap<StringMap<Value>, Value>();
	final ints = new ObjectMap<IntMap<Value>, Value>();
	final buffers = new ObjectMap<StringBuf, Value>();
	final pending:Array<() -> Void> = [];
	function copy(value:Value):Value {
		function items(source:Array<Value>):Array<Value> {
			final target:Array<Value> = [];
			pending.push(() -> {
				for (item in source)
					target.push(copy(item));
			});
			return target;
		}
		function fields(source:StringMap<Value>):StringMap<Value> {
			final target = new StringMap<Value>();
			pending.push(() -> {
				for (name => child in source)
					target.set(name, copy(child));
			});
			return target;
		}
		return switch value {
			case VArray(a): remember(arrays, a, () -> VArray(items(a)));
			case VEnum(owner, name, index, a): remember(enums, a, () -> VEnum(owner, name, index, items(a)));
			case VObject(m): remember(objects, m, () -> VObject(fields(m)));
			case VInstance(cls, m): remember(instances, m, () -> VInstance(cls, fields(m)));
			case VStringMap(m): remember(strings, m, () -> VStringMap(fields(m)));
			case VIntMap(map): remember(ints, map, () -> {
					final target = new IntMap<Value>();
					pending.push(() -> {
						for (key => child in map)
							target.set(key, copy(child));
					});
					return VIntMap(target);
				});
			case VStringBuf(buf): remember(buffers, buf, () -> {
					final target = new StringBuf();
					target.add(buf.toString());
					return VStringBuf(target);
				});
			default: value;
		}
	}
	final result = values.map(copy);
	while (pending.length > 0)
		pending.pop()();
	return result;
}

private inline function remember<K:{}>(seen:ObjectMap<K, Value>, key:K, create:() -> Value):Value {
	final previous = seen.get(key);
	if (previous != null)
		return previous;
	final result = create();
	seen.set(key, result);
	return result;
}
