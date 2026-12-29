package hxhxmacrointerp;

import haxe.Int32;
import haxe.ds.StringMap;
import haxe.io.Bytes;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpOps.equal;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** One stream owns two independent dictionaries. Container references are
	assigned on entry, enum references after their arguments are complete.
	Never hand program objects to the target's object serializer. */
class MacroInterpSerializer {
	public var useCache = false;
	public var useEnumIndex = false;

	final buffer = new StringBuf();
	final strings = new StringMap<Int>();
	var nextString = 0;
	final cache:Array<Value> = [];

	public function new(?program:MacroInterpProgram) {
		if (program != null) {
			useCache = program.serializerCache;
			useEnumIndex = program.serializerEnumIndex;
		}
	}

	public function copyInto(target:MacroInterpSerializer, copy:Value->Value) {
		target.useCache = useCache;
		target.useEnumIndex = useEnumIndex;
		target.buffer.add(toString());
		target.nextString = nextString;
		for (k => i in strings)
			target.strings.set(k, i);
		for (v in cache)
			target.cache.push(copy(v));
	}

	public function toString():String
		return buffer.toString();

	public function run(vm:VM, value:Value):Value {
		write(vm, value, 0);
		return VString(toString());
	}

	public function invoke(vm:VM, name:String, args:Array<Value>):Value {
		return switch [name, args] {
			case ["serialize" | "serializeException", [v]]:
				if (name == "serializeException")
					buffer.add("x");
				write(vm, v, 0);
				VNull;
			case ["toString", []]:
				vm.spend(buffer.length);
				VString(toString());
			default: throw new Unsupported('Unsupported Serializer.$name');
		}
	}

	function text(vm:VM, s:String) {
		final index = strings.get(s);
		if (index != null) {
			buffer.add("R" + index);
			return;
		}
		strings.set(s, nextString++);
		vm.spend(s.length);
		buffer.add(encodedString(s));
	}

	function fields(vm:VM, m:StringMap<Value>, depth:Int) {
		for (k in fieldNames(vm, m)) {
			text(vm, k);
			write(vm, m.get(k), depth + 1);
		}
		buffer.add("g");
	}

	function write(vm:VM, v:Value, depth:Int) {
		vm.spend(1);
		if (depth > 80)
			throw new Unsupported("Cyclic or deeply nested serialization");
		switch v {
			case VNull:
				buffer.add("n");
				return;
			case VBool(b):
				buffer.add(b ? "t" : "f");
				return;
			case VInt(i):
				buffer.add(i == 0 ? "z" : "i" + i);
				return;
			case VFloat(f):
				buffer.add(Math.isNaN(f) ? "k" : !Math.isFinite(f) ? (f < 0 ? "m" : "p") : "d" + MacroInterpFloat.decimal(f, vm));
				return;
			case VClass(path) | VEnumType(path):
				buffer.add(v.match(VClass(_)) ? "A" : "B");
				text(vm, path);
				return;
			case VString(s):
				text(vm, s);
				return;
			default:
		}
		if (useCache) {
			for (i => entry in cache) {
				vm.spend(1);
				if (equal(entry, v)) {
					buffer.add("r" + i);
					return;
				}
			}
			if (!v.match(VEnum(_, _, _, _, _)))
				cache.push(v);
		}
		function child(item:Value)
			write(vm, item, depth + 1);
		switch v {
			case VDate(t, _):
				buffer.add("v" + MacroInterpFloat.decimal(t, vm));
			case VInt64({high: hi, low: lo}):
				buffer.add("c");
				text(vm, "haxe._Int64.___Int64");
				text(vm, "high");
				child(VInt(hi));
				text(vm, "low");
				child(VInt(lo));
				buffer.add("g");
			case VBytes(b, _):
				vm.spend(b.length);
				final data = StringTools.replace(StringTools.replace(haxe.crypto.Base64.encode(b, false), "+", "%"), "/", ":");
				buffer.add("s" + data.length + ":" + data);
			case VArray(a, _) | VRest(a, _):
				buffer.add("a");
				var i = 0;
				while (i < a.length) {
					if (!a[i].match(VNull)) {
						child(a[i++]);
						continue;
					}
					final start = i;
					while (i < a.length && a[i].match(VNull)) {
						vm.spend(1);
						i++;
					}
					buffer.add(i - start == 1 ? "n" : "u" + (i - start));
				}
				buffer.add("h");
			case VList(list):
				buffer.add("l");
				for (item in list.toArray())
					child(item);
				buffer.add("h");
			case VObject(m, _):
				buffer.add("o");
				fields(vm, m, depth);
			case VInstance(cls, m, _, _):
				buffer.add("c");
				text(vm, cls.name);
				fields(vm, m, depth);
			case VStringMap(m, _):
				buffer.add("b");
				for (key in stringKeys(vm, m)) {
					text(vm, key);
					child(m.get(key));
				}
				buffer.add("h");
			case VIntMap(m, _):
				buffer.add("q");
				for (key in integerKeys(vm, m)) {
					buffer.add(":" + key);
					child(m.get(key));
				}
				buffer.add("h");
			case VKeyMap(m) if (m.kind == ObjectKeys):
				buffer.add("M");
				for (e in m.entries) {
					child(e.key);
					child(e.value);
				}
				buffer.add("h");
			case VEnum(owner, name, index, args, _):
				buffer.add(useEnumIndex ? "j" : "w");
				text(vm, owner);
				if (useEnumIndex)
					buffer.add(":" + index);
				else
					text(vm, name);
				buffer.add(":" + args.length);
				for (arg in args)
					child(arg);
				if (useCache)
					cache.push(v);
			default:
				throw new Unsupported("Cannot serialize " + v.getName());
		}
	}
}

/** Map iterators and the wire format both visit strings in descending order. */
function sortStrings(vm:Null<VM>, keys:Array<String>) {
	// UTF-8 preserves scalar order across hosts, including supplementary characters.
	final bytes = new StringMap<Bytes>();
	for (k in keys) {
		vm?.spend(1 + k.length);
		bytes.set(k, Bytes.ofString(k));
	}
	haxe.ds.ArraySort.sort(keys, (a, b) -> {
		vm?.spend(1);
		final rawRight = bytes.get(b);
		final rawLeft = bytes.get(a);
		if (rawRight == null || rawLeft == null)
			return 0;
		final right:Bytes = rawRight;
		final left:Bytes = rawLeft;
		return right.compare(left);
	});
}

function stringKeys(vm:VM, map:StringMap<Value>):Array<String> {
	final keys = [
		for (k in map.keys()) {
			vm.spend(1);
			k;
		}
	];
	sortStrings(vm, keys);
	return keys;
}

/** Eval enumerates integer hash buckets from high to low, starting at
	sixteen buckets. Only VM-created maps have insertion history. */
function integerKeys(vm:VM, map:MacroInterpIntMap):Array<Int> {
	final keys = [
		for (k in map.keyList()) {
			vm.spend(1);
			k;
		}
	];
	var buckets = map.buckets;
	while (keys.length > 2 * buckets) {
		vm.spend(1);
		buckets *= 2;
	}
	function bucket(k:Int)
		return finish(mix(0, (k << 1) | 1)) & (buckets - 1);
	haxe.ds.ArraySort.sort(keys, (a, b) -> {
		vm.spend(1);
		final diff = bucket(b) - bucket(a);
		if (diff == 0)
			return map.rank(a) - map.rank(b);
		return diff;
	});
	return keys;
}

/** Eval uses the same enumeration order for serialization and instance signatures. */
function fieldNames(vm:Null<VM>, m:StringMap<Value>):Array<String> {
	final names = [
		for (k in m.keys()) {
			vm?.spend(1);
			k;
		}
	];
	sortFieldNames(vm, names);
	return names;
}

/** Class reflection uses the same field order as object serialization. */
function sortFieldNames(vm:Null<VM>, names:Array<String>):Void {
	final ranks = new StringMap<Int>();
	for (k in names) {
		vm?.spend(k.length);
		ranks.set(k, fieldRank(k));
	}
	haxe.ds.ArraySort.sort(names, (a, b) -> {
		vm?.spend(1);
		final diff = ranks.get(a) - ranks.get(b);
		return diff != 0 ? diff : a < b ? -1 : a > b ? 1 : 0;
	});
}

/** Serializer and signatures share eval's UTF-8 alphabet, including its
	escaped tilde. The length counts encoded ASCII characters. */
function encodedString(s:String):String {
	final bytes = Bytes.ofString(s);
	final encoded = new StringBuf();
	for (i in 0...bytes.length) {
		final b = bytes.get(i);
		if ((b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 45 || b == 46 || b == 95)
			encoded.addChar(b);
		else
			encoded.add("%" + StringTools.hex(b, 2));
	}
	return "y" + encoded.length + ":" + encoded.toString();
}

private function mix(hash:Int32, word:Int32):Int32 {
	word *= 0xcc9e2d51;
	word = (word << 15) | (word >>> 17);
	hash ^= word * 0x1b873593;
	hash = (hash << 13) | (hash >>> 19);
	return hash * 5 + 0xe6546b64;
}

private function finish(hash:Int32):Int32 {
	hash = (hash ^ (hash >>> 16)) * 0x85ebca6b;
	hash = (hash ^ (hash >>> 13)) * 0xc2b2ae35;
	return hash ^ (hash >>> 16);
}

/** Eval object fields follow the low bits of the runtime's string hash
	first. Compute the standard OCaml string hash (Murmur3 mixing), reversing
	its 30 result bits for an ordinary ascending sort. */
private function fieldRank(name:String):Int {
	final b = Bytes.ofString(name);
	var hash:Int32 = 0;
	var i = 0;
	while (i < b.length) {
		var word:Int32 = 0;
		for (j in 0...4)
			if (i < b.length)
				word |= b.get(i++) << (j * 8);
		hash = mix(hash, word);
	}
	hash = finish(hash ^ b.length);
	var rank = 0;
	for (bit in 0...30)
		rank = (rank << 1) | ((hash >>> bit) & 1);
	return rank;
}
