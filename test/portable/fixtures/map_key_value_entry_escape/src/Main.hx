import haxe.Constraints.IMap;

private class ObjKey {
	public final id:Int;

	public function new(id:Int) {
		this.id = id;
	}
}

private enum Color {
	Red;
	Rgb(r:Int);
}

private class EntryBox {
	public var saved:Null<{key:String, value:Int}> = null;

	public function new() {}
}

private class MapHolder {
	final items = new haxe.ds.StringMap<Int>();

	public function new() {
		items.set("beta", 2);
		items.set("alpha", 1);
	}

	public function dumpEscaped():Array<{key:String, value:Int}> {
		final out:Array<{key:String, value:Int}> = [];
		for (entry in items.keyValueIterator())
			out.push(entry);
		return out;
	}

	public function passEscapedIterator():String {
		return Main.collectFromIterator(items.keyValueIterator());
	}

	public function sharedRelayMixed():String {
		var tmp:KeyValueIterator<String, Int>;
		tmp = items.keyValueIterator();
		final it1 = tmp;
		final first = it1.next();
		final firstVal:Int = first.value;
		final it2 = tmp;
		final rest:Array<{key:String, value:Int}> = [];
		while (it2.hasNext())
			rest.push(it2.next());
		var total = firstVal;
		for (item in rest)
			total += item.value;
		return total + ":" + rest.length;
	}
}

private class DelegatingUserMap implements IMap<String, Int> {
	final storage = new haxe.ds.StringMap<Int>();

	public function new() {
		storage.set("del_b", 20);
		storage.set("del_a", 10);
	}

	public function get(key:String):Null<Int>
		return storage.get(key);

	public function set(key:String, value:Int):Void
		storage.set(key, value);

	public function exists(key:String):Bool
		return storage.exists(key);

	public function remove(key:String):Bool
		return storage.remove(key);

	public function keys():Iterator<String>
		return storage.keys();

	public function iterator():Iterator<Int>
		return storage.iterator();

	public function keyValueIterator():KeyValueIterator<String, Int>
		return storage.keyValueIterator();

	public function copy():IMap<String, Int>
		return storage.copy();

	public function toString():String
		return storage.toString();

	public function clear():Void
		storage.clear();
}

private class AnonUserMap implements IMap<String, Int> {
	final pairs:Array<{key:String, value:Int}>;

	public function new() {
		pairs = [{key: "anon_b", value: 2}, {key: "anon_a", value: 1}];
	}

	public function get(key:String):Null<Int> {
		for (p in pairs)
			if (p.key == key)
				return p.value;
		return null;
	}

	public function set(key:String, value:Int):Void {
		pairs.push({key: key, value: value});
	}

	public function exists(key:String):Bool
		return get(key) != null;

	public function remove(key:String):Bool
		return false;

	public function keys():Iterator<String>
		return [for (p in pairs) p.key].iterator();

	public function iterator():Iterator<Int>
		return [for (p in pairs) p.value].iterator();

	public function keyValueIterator():KeyValueIterator<String, Int>
		return pairs.iterator();

	public function copy():IMap<String, Int>
		return new AnonUserMap();

	public function toString():String
		return "AnonUserMap";

	public function clear():Void {}
}

private class MixedUserMap implements IMap<String, Int> {
	final storage = new haxe.ds.StringMap<Int>();
	final useStorage:Bool;

	public function new(useStorage:Bool) {
		this.useStorage = useStorage;
		storage.set("mix_s2", 200);
		storage.set("mix_s1", 100);
	}

	public function get(key:String):Null<Int>
		return storage.get(key);

	public function set(key:String, value:Int):Void
		storage.set(key, value);

	public function exists(key:String):Bool
		return storage.exists(key);

	public function remove(key:String):Bool
		return storage.remove(key);

	public function keys():Iterator<String>
		return storage.keys();

	public function iterator():Iterator<Int>
		return storage.iterator();

	public function keyValueIterator():KeyValueIterator<String, Int> {
		return useStorage ? storage.keyValueIterator() : [{key: "mix_a2", value: 20}, {key: "mix_a1", value: 10}].iterator();
	}

	public function copy():IMap<String, Int>
		return new MixedUserMap(useStorage);

	public function toString():String
		return "MixedUserMap";

	public function clear():Void
		storage.clear();
}

private class EnumBoolUserMap implements IMap<Color, Bool> {
	final pairs:Array<{key:Color, value:Bool}>;

	public function new() {
		pairs = [{key: Red, value: true}, {key: Rgb(9), value: false}];
	}

	public function get(key:Color):Null<Bool>
		return null;

	public function set(key:Color, value:Bool):Void {}

	public function exists(key:Color):Bool
		return false;

	public function remove(key:Color):Bool
		return false;

	public function keys():Iterator<Color>
		return [for (p in pairs) p.key].iterator();

	public function iterator():Iterator<Bool>
		return [for (p in pairs) p.value].iterator();

	public function keyValueIterator():KeyValueIterator<Color, Bool>
		return pairs.iterator();

	public function copy():IMap<Color, Bool>
		return new EnumBoolUserMap();

	public function toString():String
		return "EnumBoolUserMap";

	public function clear():Void {}
}

private class NullBoolColorUserMap implements IMap<Null<Bool>, Null<Color>> {
	final pairs:Array<{key:Null<Bool>, value:Null<Color>}>;

	public function new() {
		pairs = [{key: true, value: Red}, {key: false, value: null}, {key: null, value: Rgb(3)}];
	}

	public function get(key:Null<Bool>):Null<Color>
		return null;

	public function set(key:Null<Bool>, value:Null<Color>):Void {}

	public function exists(key:Null<Bool>):Bool
		return false;

	public function remove(key:Null<Bool>):Bool
		return false;

	public function keys():Iterator<Null<Bool>>
		return [for (p in pairs) p.key].iterator();

	public function iterator():Iterator<Null<Color>>
		return [for (p in pairs) p.value].iterator();

	public function keyValueIterator():KeyValueIterator<Null<Bool>, Null<Color>>
		return pairs.iterator();

	public function copy():IMap<Null<Bool>, Null<Color>>
		return new NullBoolColorUserMap();

	public function toString():String
		return "NullBoolColorUserMap";

	public function clear():Void {}
}

class Main {
	static final TOP_ENTRIES:Array<{key:String, value:Int}> = {
		final m = new Map<String, Int>();
		m.set("top", 77);
		[for (entry in m.keyValueIterator()) entry];
	};

	static final TOP_ITER:KeyValueIterator<String, Int> = {
		final m = new Map<String, Int>();
		m.set("static_it", 88);
		m.keyValueIterator();
	};

	static function compareText(left:String, right:String):Int {
		return left < right ? -1 : (left > right ? 1 : 0);
	}

	static function describeColor(color:Null<Color>):String {
		if (color == null)
			return "null";
		return switch (color) {
			case Red: "red";
			case Rgb(r): "rgb:" + r;
		};
	}

	static function formatStringEntry(entry:{key:String, value:Int}):String {
		return entry.key + "=" + entry.value;
	}

	static function firstStringEntry(map:Map<String, Int>):Null<{key:String, value:Int}> {
		for (entry in map.keyValueIterator())
			return entry;
		return null;
	}

	static function getStringIterator(map:Map<String, Int>):KeyValueIterator<String, Int> {
		return map.keyValueIterator();
	}

	static function dumpGeneric<V>(map:Map<String, V>):Array<{key:String, value:V}> {
		final out:Array<{key:String, value:V}> = [];
		for (entry in map.keyValueIterator())
			out.push(entry);
		return out;
	}

	static function dumpGenericKV<K, V>(map:IMap<K, V>):Array<{key:K, value:V}> {
		final out:Array<{key:K, value:V}> = [];
		for (entry in map.keyValueIterator())
			out.push(entry);
		return out;
	}

	static function exerciseIMapDirectAndEscaped(map:IMap<String, Int>):String {
		var directSum = 0;
		final directKeys:Array<String> = [];
		for (k => v in map) {
			directKeys.push(k + "=" + v);
			directSum += v;
		}
		directKeys.sort(compareText);
		final escaped = collectFromIMap(map);
		final viaIter = collectFromIterator(map.keyValueIterator());
		return directSum + "|" + directKeys.join(",") + "|" + escaped + "|" + viaIter;
	}

	static function describeNullBool(v:Null<Bool>):String {
		return v == null ? "null" : (v == true ? "T" : (v == false ? "F" : "bad"));
	}

	static function exerciseEnumBoolIMap(map:IMap<Color, Bool>):String {
		final directParts:Array<String> = [];
		for (k => v in map)
			directParts.push(describeColor(k) + "=" + (v ? "T" : "F"));
		final entries:Array<{key:Color, value:Bool}> = [];
		for (entry in map.keyValueIterator())
			entries.push(entry);
		final escapedParts = [for (e in entries) describeColor(e.key) + "=" + (e.value ? "T" : "F")];
		final iter = map.keyValueIterator();
		final iterParts:Array<String> = [];
		for (e in iter)
			iterParts.push(describeColor(e.key) + "=" + (e.value ? "T" : "F"));
		return directParts.join(",") + "|" + escapedParts.join(",") + "|" + iterParts.join(",");
	}

	static function exerciseNullBoolColorIMap(map:IMap<Null<Bool>, Null<Color>>):String {
		final directParts:Array<String> = [];
		for (k => v in map)
			directParts.push(describeNullBool(k) + "=" + describeColor(v));
		final entries:Array<{key:Null<Bool>, value:Null<Color>}> = [];
		for (entry in map.keyValueIterator())
			entries.push(entry);
		final escapedParts = [for (e in entries) describeNullBool(e.key) + "=" + describeColor(e.value)];
		return directParts.join(",") + "|" + escapedParts.join(",");
	}

	static function collectFromIMap(map:IMap<String, Int>):String {
		final entries:Array<{key:String, value:Int}> = [];
		for (entry in map.keyValueIterator())
			entries.push(entry);
		entries.sort((left, right) -> compareText(left.key, right.key));
		return [for (entry in entries) entry.key + "=" + entry.value].join(",");
	}

	static function collectFromIMapInClosure(map:IMap<String, Int>):() -> String {
		return () -> {
			var directSum = 0;
			for (_ => value in map)
				directSum += value;
			final entries:Array<{key:String, value:Int}> = [];
			for (entry in map.keyValueIterator())
				entries.push(entry);
			entries.sort((left, right) -> compareText(left.key, right.key));
			return directSum + "|" + [for (entry in entries) entry.key + "=" + entry.value].join(",");
		};
	}

	public static function collectFromIterator(iterator:KeyValueIterator<String, Int>):String {
		final entries:Array<{key:String, value:Int}> = [];
		for (entry in iterator)
			entries.push(entry);
		entries.sort((left, right) -> compareText(left.key, right.key));
		return [for (entry in entries) entry.key + "=" + entry.value].join(",");
	}

	static function main():Void {
		// 1. Exact reproducer from haxe_ocaml-a2geo.
		final ticks = new Map<String, Int>();
		ticks.set("a", 1);
		final single = [];
		for (entry in ticks.keyValueIterator())
			single.push(entry);
		Sys.println("basic=" + single[0].key + "=" + single[0].value);

		// 2. Multiple StringMap entries stored in an Array, mixed with a literal, and sorted.
		final scores = new Map<String, Int>();
		scores.set("late", 30);
		scores.set("early", 10);
		scores.set("middle", 20);
		final entries:Array<{key:String, value:Int}> = [];
		for (entry in scores.keyValueIterator())
			entries.push(entry);
		entries.push({key: "zero", value: 0});
		entries.sort((left, right) -> left.value - right.value);
		Sys.println("string_sorted=" + [for (entry in entries) entry.key + "=" + entry.value].join(","));
		entries[0].value = 5;
		Sys.println("string_mutated=" + entries[0].key + "=" + entries[0].value);

		// 3. IntMap entries stored and sorted.
		final intMap = new Map<Int, String>();
		intMap.set(20, "twenty");
		intMap.set(5, "five");
		intMap.set(10, "ten");
		final intEntries = [];
		for (entry in intMap.keyValueIterator())
			intEntries.push(entry);
		intEntries.sort((left, right) -> left.key - right.key);
		Sys.println("int_sorted=" + [for (entry in intEntries) entry.key + ":" + entry.value].join(","));

		// 4. ObjectMap entries stored and sorted (both class keys and String keys).
		final objMap = new Map<ObjKey, Int>();
		objMap.set(new ObjKey(3), 300);
		objMap.set(new ObjKey(1), 100);
		objMap.set(new ObjKey(2), 200);
		final objEntries = [];
		for (entry in objMap.keyValueIterator())
			objEntries.push(entry);
		objEntries.sort((left, right) -> left.key.id - right.key.id);
		Sys.println("object_sorted=" + [for (entry in objEntries) entry.key.id + ":" + entry.value].join(","));

		final strObjMap = new haxe.ds.ObjectMap<String, Int>();
		final objStrKey = "obj_str";
		strObjMap.set(objStrKey, 42);
		final strObjEntries = [];
		for (entry in strObjMap.keyValueIterator())
			strObjEntries.push(entry);
		Sys.println("object_string_key=" + strObjEntries[0].key + "=" + strObjEntries[0].value);

		// 5. Special value carriers: Bool, Null<Bool>, Enum, Null<Enum>.
		final boolMap = new Map<String, Bool>();
		boolMap.set("yes", true);
		boolMap.set("no", false);
		final boolEntries = [];
		for (entry in boolMap.keyValueIterator())
			boolEntries.push(entry);
		boolEntries.sort((left, right) -> compareText(left.key, right.key));
		Sys.println("bool_entries=" + [for (entry in boolEntries) entry.key + "=" + (entry.value ? "T" : "F")].join(","));

		final nullBoolMap = new Map<String, Null<Bool>>();
		nullBoolMap.set("a_true", true);
		nullBoolMap.set("b_false", false);
		nullBoolMap.set("c_null", null);
		final nullBoolEntries = [];
		for (entry in nullBoolMap.keyValueIterator())
			nullBoolEntries.push(entry);
		nullBoolEntries.sort((left, right) -> compareText(left.key, right.key));
		Sys.println("null_bool_entries=" + [
			for (entry in nullBoolEntries) {final v:Null<Bool> = entry.value;
				entry.key
				+ "="
				+ (v == null ? "null" : (v == true ? "T" : (v == false ? "F" : "bad")))
				+ ":"
				+ Std.string(v);
			}
		].join(","));

		final enumValMap = new Map<String, Color>();
		enumValMap.set("a", Red);
		enumValMap.set("b", Rgb(42));
		final enumValEntries = [];
		for (entry in enumValMap.keyValueIterator())
			enumValEntries.push(entry);
		enumValEntries.sort((left, right) -> compareText(left.key, right.key));
		Sys.println("enum_val_entries=" + [for (entry in enumValEntries) entry.key + "=" + describeColor(entry.value)].join(","));

		final nullEnumValMap = new Map<String, Null<Color>>();
		nullEnumValMap.set("a", Red);
		nullEnumValMap.set("b", null);
		nullEnumValMap.set("c", Rgb(7));
		final nullEnumValEntries = [];
		for (entry in nullEnumValMap.keyValueIterator())
			nullEnumValEntries.push(entry);
		nullEnumValEntries.sort((left, right) -> compareText(left.key, right.key));
		Sys.println("null_enum_val_entries=" + [for (entry in nullEnumValEntries) entry.key + "=" + describeColor(entry.value)].join(","));

		// 6. Generic Map entry escape across Int, Bool, Null<Bool>, and Enum carriers.
		final genInt = dumpGeneric(ticks);
		final genBool = dumpGeneric(boolMap);
		genBool.sort((left, right) -> compareText(left.key, right.key));
		final genNullBool = dumpGeneric(nullBoolMap);
		genNullBool.sort((left, right) -> compareText(left.key, right.key));
		final genEnum = dumpGeneric(enumValMap);
		genEnum.sort((left, right) -> compareText(left.key, right.key));
		Sys.println("generic=" + genInt[0].key + ":" + genInt[0].value + "|" + [for (e in genBool) e.key + ":" + (e.value ? "T" : "F")].join(",") + "|" + [
			for (e in genNullBool)
				e.key + ":" + (e.value == true ? "T" : (e.value == false ? "F" : "null"))
		].join(",") + "|" + [for (e in genEnum) e.key + ":" + describeColor(e.value)].join(","));

		// 7. Helper call, return value, local alias, mutable local, field, literal, closure, identity & mutation, Reflect.
		final helperLines:Array<String> = [];
		final closures:Array<() -> String> = [];
		final box = new EntryBox();
		var savedMutable:Null<{key:String, value:Int}> = null;
		final wrapped:Array<{item:{key:String, value:Int}}> = [];
		for (entry in ticks.keyValueIterator()) {
			helperLines.push(formatStringEntry(entry));
			final alias = entry;
			helperLines.push("alias:" + alias.key + "=" + alias.value);
			savedMutable = entry;
			box.saved = entry;
			wrapped.push({item: entry});
			closures.push(() -> entry.key + "=" + entry.value);
		}
		final returned = firstStringEntry(ticks);
		Sys.println("helper=" + helperLines.join(","));
		Sys.println("returned=" + (returned == null ? "null" : returned.key + "=" + returned.value));
		Sys.println("mutable=" + (savedMutable == null ? "null" : savedMutable.key + "=" + savedMutable.value));
		Sys.println("field=" + (box.saved == null ? "null" : box.saved.key + "=" + box.saved.value));
		Sys.println("wrapped=" + wrapped[0].item.key + "=" + wrapped[0].item.value);
		Sys.println("identity=" + (box.saved == savedMutable) + ":" + (wrapped[0].item == box.saved));
		if (box.saved != null)
			box.saved.value = 55;
		Sys.println("shared_mutation=" + (savedMutable == null ? "null" : Std.string(savedMutable.value)) + ":" + closures[0]());
		Sys.println("reflect=" + Reflect.field(wrapped[0].item, "key") + "=" + Reflect.field(wrapped[0].item, "value"));

		// 8. Reassigned pair local, direct it.next(), mixed non-escaping + escaping on same iterator, and array comprehension.
		final reassignIt = ticks.keyValueIterator();
		var reassignedEntry = reassignIt.next();
		Sys.println("reassigned_before=" + reassignedEntry.key + "=" + reassignedEntry.value);
		reassignedEntry = {key: "replaced", value: 99};
		Sys.println("reassigned_after=" + reassignedEntry.key + "=" + reassignedEntry.value);

		final directIt = ticks.keyValueIterator();
		final directBucket = [];
		directBucket.push(directIt.next());
		Sys.println("direct_push=" + directBucket[0].key + "=" + directBucket[0].value);
		Sys.println("direct_field=" + ticks.keyValueIterator().next().key + "=" + ticks.keyValueIterator().next().value);

		final mixIt = scores.keyValueIterator();
		final mixFirst = mixIt.next();
		final mixSum = mixFirst.value;
		final mixEscaped:Array<{key:String, value:Int}> = [];
		while (mixIt.hasNext())
			mixEscaped.push(mixIt.next());
		var mixTotal = mixSum;
		for (item in mixEscaped)
			mixTotal += item.value;
		Sys.println("mixed_iter_total=" + mixTotal + ":" + mixEscaped.length);

		final compEntries = [for (entry in scores.keyValueIterator()) entry];
		compEntries.sort((left, right) -> left.value - right.value);
		Sys.println("comp=" + [for (entry in compEntries) entry.key + "=" + entry.value].join(","));

		// 9. Instance-field map (single-write relay), IMap escape, nested closure IMap, escaping iterators, conditional/reassigned iterators, captured next.
		final holder = new MapHolder();
		final holderEntries = holder.dumpEscaped();
		holderEntries.sort((left, right) -> compareText(left.key, right.key));
		Sys.println("holder_entries=" + [for (e in holderEntries) e.key + "=" + e.value].join(","));
		Sys.println("holder_iter=" + holder.passEscapedIterator());

		Sys.println("imap=" + collectFromIMap(scores));
		Sys.println("imap_closure=" + collectFromIMapInClosure(scores)());
		Sys.println("escaped_iter=" + collectFromIterator(scores.keyValueIterator()));
		Sys.println("returned_iter=" + collectFromIterator(getStringIterator(scores)));

		final condIt = scores.exists("early") ? ticks.keyValueIterator() : scores.keyValueIterator();
		final condEntries = [for (e in condIt) e];
		Sys.println("cond_iter=" + condEntries[0].key + "=" + condEntries[0].value);

		var reassignedIt = ticks.keyValueIterator();
		reassignedIt = scores.keyValueIterator();
		final reassignedItEntries = [for (e in reassignedIt) e];
		reassignedItEntries.sort((left, right) -> compareText(left.key, right.key));
		Sys.println("reassigned_iter=" + [for (e in reassignedItEntries) e.key + "=" + e.value].join(","));

		final capIt = ticks.keyValueIterator();
		final nextFn = capIt.next;
		final capEntry = nextFn();
		Sys.println("captured_next=" + capEntry.key + "=" + capEntry.value);

		Sys.println("top_static=" + TOP_ENTRIES[0].key + "=" + TOP_ENTRIES[0].value + "|" + collectFromIterator(TOP_ITER));

		// 10. Non-escaping direct loops (fast path) across Int, Bool, Null<Bool>, Enum, and Null<Enum> values.
		var directSum = 0;
		for (entry in scores.keyValueIterator())
			directSum += entry.value;
		var directKvSum = 0;
		for (k => v in scores)
			directKvSum += k.length + v;
		final directBoolParts:Array<String> = [];
		for (k => v in boolMap)
			directBoolParts.push(k + "=" + (v ? "T" : "F"));
		directBoolParts.sort(compareText);
		final directNullBoolParts:Array<String> = [];
		for (k => v in nullBoolMap)
			directNullBoolParts.push(k + "=" + describeNullBool(v));
		directNullBoolParts.sort(compareText);
		final directEnumParts:Array<String> = [];
		for (k => v in enumValMap)
			directEnumParts.push(k + "=" + describeColor(v));
		directEnumParts.sort(compareText);
		final directNullEnumParts:Array<String> = [];
		for (k => v in nullEnumValMap)
			directNullEnumParts.push(k + "=" + describeColor(v));
		directNullEnumParts.sort(compareText);
		Sys.println("non_escaping=" + directSum + ":" + directKvSum + "|" + directBoolParts.join(",") + "|" + directNullBoolParts.join(",") + "|"
			+ directEnumParts.join(",") + "|" + directNullEnumParts.join(","));

		// 11. User-authored IMap implementations: direct calls AND through IMap, delegating + anon + mixed + enum/Null<Bool> keys.
		final delegatingUser = new DelegatingUserMap();
		var delDirectSum = 0;
		for (k => v in delegatingUser)
			delDirectSum += k.length + v;
		final delDirectEscaped = [for (e in delegatingUser.keyValueIterator()) e];
		delDirectEscaped.sort((a, b) -> compareText(a.key, b.key));
		Sys.println("user_del_direct="
			+ delDirectSum
			+ "|"
			+ [for (e in delDirectEscaped) e.key + "=" + e.value].join(",") + "|" + collectFromIterator(delegatingUser.keyValueIterator()));
		Sys.println("user_del_imap=" + exerciseIMapDirectAndEscaped(delegatingUser));

		final anonUser = new AnonUserMap();
		var anonDirectSum = 0;
		for (k => v in anonUser)
			anonDirectSum += k.length + v;
		final anonDirectEscaped = [for (e in anonUser.keyValueIterator()) e];
		anonDirectEscaped.sort((a, b) -> compareText(a.key, b.key));
		Sys.println("user_anon_direct="
			+ anonDirectSum
			+ "|"
			+ [for (e in anonDirectEscaped) e.key + "=" + e.value].join(",") + "|" + collectFromIterator(anonUser.keyValueIterator()));
		Sys.println("user_anon_imap=" + exerciseIMapDirectAndEscaped(anonUser));

		final mixedStorage = new MixedUserMap(true);
		final mixedAnon = new MixedUserMap(false);
		final mixStorageDirect = [for (e in mixedStorage.keyValueIterator()) e];
		mixStorageDirect.sort((a, b) -> compareText(a.key, b.key));
		final mixAnonDirect = [for (e in mixedAnon.keyValueIterator()) e];
		mixAnonDirect.sort((a, b) -> compareText(a.key, b.key));
		Sys.println("user_mixed_direct="
			+ [for (e in mixStorageDirect) e.key + "=" + e.value].join(",") + "|" + [for (e in mixAnonDirect) e.key + "=" + e.value].join(","));
		Sys.println("user_mixed_imap_storage=" + exerciseIMapDirectAndEscaped(mixedStorage));
		Sys.println("user_mixed_imap_anon=" + exerciseIMapDirectAndEscaped(mixedAnon));

		Sys.println("user_enum_bool_imap=" + exerciseEnumBoolIMap(new EnumBoolUserMap()));
		Sys.println("user_null_bool_color_imap=" + exerciseNullBoolColorIMap(new NullBoolColorUserMap()));

		// 12. Shared single-write relay local feeding both tuple-projecting and escaping iterator aliases.
		final sharedRelay = scores.keyValueIterator();
		final relayIt1 = sharedRelay;
		final relayFirst = relayIt1.next();
		final relaySum:Int = relayFirst.value;
		final relayIt2 = sharedRelay;
		final relayEscaped:Array<{key:String, value:Int}> = [];
		while (relayIt2.hasNext())
			relayEscaped.push(relayIt2.next());
		var relayTotal = relaySum;
		for (item in relayEscaped)
			relayTotal += item.value;
		Sys.println("shared_relay_mixed=" + relayTotal + ":" + relayEscaped.length);

		final keyOnlyRelay = scores.keyValueIterator();
		final keyOnlyIt1 = keyOnlyRelay;
		final keyOnlyFirst = keyOnlyIt1.next();
		final keyOnlyLen:Int = keyOnlyFirst.key.length;
		final keyOnlyIt2 = keyOnlyRelay;
		final keyOnlyEscaped:Array<{key:String, value:Int}> = [];
		while (keyOnlyIt2.hasNext())
			keyOnlyEscaped.push(keyOnlyIt2.next());
		var keyOnlyTotalLen = keyOnlyLen;
		for (item in keyOnlyEscaped)
			keyOnlyTotalLen += item.key.length;
		Sys.println("shared_relay_key_only=" + keyOnlyTotalLen + ":" + keyOnlyEscaped.length);
		Sys.println("holder_shared_relay=" + holder.sharedRelayMixed());

		// 13. Generic IMap<K, V> escape, direct .hasNext() on producer, and closure capturing non-escaping/escaping pair.
		final imapScores:IMap<String, Int> = scores;
		final imapInts:IMap<Int, String> = intMap;
		final genKvStr = dumpGenericKV(imapScores);
		genKvStr.sort((a, b) -> a.value - b.value);
		final genKvInt = dumpGenericKV(imapInts);
		genKvInt.sort((a, b) -> a.key - b.key);
		Sys.println("generic_kv=" + [for (e in genKvStr) e.key + "=" + e.value].join(",") + "|" + [for (e in genKvInt) e.key + ":" + e.value].join(","));

		final emptyMap = new Map<String, Int>();
		Sys.println("direct_has_next=" + scores.keyValueIterator().hasNext() + ":" + emptyMap.keyValueIterator().hasNext());

		final tupleOnlyClosures:Array<() -> String> = [];
		final escapingEntryClosures:Array<() -> {key: String, value: Int}> = [];
		for (entry in ticks.keyValueIterator())
			tupleOnlyClosures.push(() -> entry.key + "=" + entry.value);
		for (entry in ticks.keyValueIterator())
			escapingEntryClosures.push(() -> entry);
		final capturedFromClosure = escapingEntryClosures[0]();
		Sys.println("closures_pair=" + tupleOnlyClosures[0]() + "|" + capturedFromClosure.key + "=" + capturedFromClosure.value);
	}
}
