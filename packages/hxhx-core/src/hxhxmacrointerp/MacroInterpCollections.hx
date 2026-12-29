package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpAccess;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Iterators are ordinary records, so explicit next calls and loops observe the same cursor. */
function cursor(hasNext:() -> Bool, next:() -> Value):Value {
	final fields = new haxe.ds.StringMap<Value>();
	fields.set("hasNext", VBuiltin("hasNext", _ -> VBool(hasNext())));
	fields.set("next", VBuiltin("next", _ -> hasNext() ? next() : VNull));
	return objectValue(fields);
}

/** All consumers charge per element, even with a host-provided infinite iterator.
	Resolve iterator() only once and never materialize input before short-circuiting. */
function iterate(vm:VM, source:Value):ValueIterator {
	final factory = switch source {
		case VObject(fields, _): fields.get("iterator");
		case VInstance(cls, fields, _, _): fields.get("iterator") ?? cls.bind(source, "iterator");
		case VXml(_) | VVector(_) | VStack(_) | VTree(_) | VList(_) | VIntMap(_, _) | VStringMap(_, _) | VKeyMap(_): read(vm, Field(source, "iterator"));
		default: null;
	}
	final it = factory == null ? source : vm.call(factory, []);
	final input:Iterator<Value> = switch it {
		case VArray(items, _) | VRest(items, _): items.iterator();
		default:
			final has:Value = read(vm, Field(it, "hasNext"));
			final next:Value = read(vm, Field(it, "next"));
			{hasNext: () -> boolean(vm.call(has, [])), next: () -> vm.call(next, [])};
	}
	return new ValueIterator(() -> input.hasNext(), () -> {
		vm.spend(1);
		return input.next();
	});
}

/** One shared cursor lets host loops and VM loops charge the same budget. */
class ValueIterator {
	final available:() -> Bool;
	final advance:() -> Value;

	public function new(hasNext:() -> Bool, next:() -> Value) {
		available = hasNext;
		advance = next;
	}

	public function hasNext():Bool
		return available();

	public function next():Value
		return advance();
}

/** Keep linked-list cursors live across mutations. Membership uses
	VM equality so two separately boxed copies of an integer still match. */
function listMethod(vm:VM, list:MacroInterpList, name:String, args:Array<Value>):Value {
	return switch args {
		case [x] if (name == "add"):
			list.add(x);
			VNull;
		case [x] if (name == "push"):
			list.push(x);
			VNull;
		case [] if (name == "first"): list.first() ?? VNull;
		case [] if (name == "last"): list.last() ?? VNull;
		case [] if (name == "pop"): list.pop() ?? VNull;
		case [] if (name == "clear"):
			list.clear();
			VNull;
		case [] if (name == "isEmpty"): VBool(list.length == 0);
		case [x] if (name == "remove"):
			VBool(list.remove(vm, x));
		case [] if (name == "iterator"): MacroInterpList.cursor(list.head);
		case [] if (name == "toString"): VString(render(VList(list), vm));
		case [VString(_) | VNull] if (name == "join"):
			vm.spend(list.length);
			VString([for (item in list.toArray()) render(item, vm)].join(render(args[0], vm)));
		case [fn] if (name == "filter" || name == "map"):
			MacroInterpMacroApi.requireCallback(fn);
			final result = new MacroInterpList();
			list.forEach(item -> {
				vm.spend(1);
				final value = vm.call(fn, [item]);
				if (name == "map")
					result.add(value);
				else if (boolean(value))
					result.add(item);
			});
			VList(result);
		default: throw new Unsupported('Invalid List.$name call');
	}
}

function lambda(vm:VM, name:String, args:Array<Value>):Value {
	final fn = args[1] ?? VNull;
	final input = iterate(vm, args[0]);
	function test(x:Value)
		return boolean(vm.call(fn, [x]));
	return switch name {
		case "mapi":
			var index = 0;
			arrayValue([for (x in input) vm.call(fn, [VInt(index++), x])]);
		case "iter":
			for (x in input)
				vm.call(fn, [x]);
			VNull;
		case "flatten": arrayValue([for (row in input) for (x in iterate(vm, row)) x]);
		case "indexOf" | "find" | "findIndex":
			var index = 0;
			for (x in input) {
				if (name == "indexOf" ? equal(x, fn) : test(x))
					return name == "find" ? x : VInt(index);
				index++;
			}
			name == "find" ? VNull : VInt(-1);
		case "map": arrayValue([for (x in input) vm.call(fn, [x])]);
		case "filter": arrayValue([for (x in input) if (test(x)) x]);
		case "exists" | "foreach" | "has":
			final all = name == "foreach";
			for (x in input) {
				final hit = name == "has" ? equal(x, fn) : test(x);
				if (hit != all)
					return VBool(hit);
			}
			VBool(all);
		case "fold" | "foldi":
			var acc = args.length > 2 ? args[2] : VNull;
			var index = 0;
			for (x in input)
				acc = vm.call(fn, name == "fold" ? [x, acc] : [x, acc, VInt(index++)]);
			acc;
		case "count":
			var n = 0;
			for (x in input)
				if (fn.match(VNull) || test(x))
					n++;
			VInt(n);
		case "array" | "concat":
			final result = [for (x in input) x];
			if (name == "concat")
				for (x in iterate(vm, fn))
					result.push(x);
			arrayValue(result);
		default: throw new Unsupported('Unsupported Lambda.$name');
	}
}

/** Avoid host holes, which would bypass VNull equality and rendering. */
function resize(vm:VM, items:Array<Value>, length:Int):Void {
	if (length < 0)
		throw new Unsupported("Negative array length");
	if (length < items.length) {
		vm.spend(items.length - length);
		items.resize(length);
	} else {
		vm.spend(length - items.length);
		while (items.length < length)
			items.push(VNull);
	}
}

/** The inliner reads args/current directly. Calls that survive inlining
	share the same cursor, including when the two forms are interleaved. */
function restIterator(items:Array<Value>, pairs:Bool):Value {
	final fields = ["args" => restValue(items), "current" => VInt(0)];
	function index()
		return integer(fields.get("current"));
	fields.set("hasNext", VBuiltin("hasNext", _ -> VBool(index() < items.length)));
	fields.set("next", VBuiltin("next", _ -> {
		final i = index();
		fields.set("current", VInt(i + 1));
		final value = items[i] ?? VNull;
		return pairs ? objectValue(["key" => VInt(i), "value" => value]) : value;
	}));
	return objectValue(fields);
}

/** Static abstract implementation methods take their receiver as argument zero. */
function restStatic(vm:VM, name:String, args:Array<Value>):Value {
	return switch args {
		case [VArray(items, id)] if (name == "of"): VRest(items, id);
		case _ if (args.length == 1 || args.length == 2):
			switch args[0] {
				case VRest(items, _): rest(vm, items, name, args.slice(1));
				default: throw new Unsupported('Invalid Rest.$name receiver');
			}
		default: throw new Unsupported('Invalid Rest.$name call');
	}
}

/** Expose only the read-only Rest surface. Charge for every copied slot
	before allocating, and never lend the backing array to interpreted code. */
function rest(vm:VM, items:Array<Value>, name:String, args:Array<Value>):Value {
	return switch args {
		// The project typer lowers indexed reads through the abstract getter.
		case [VInt(index)] if (name == "get"): items[index] ?? VNull;
		case [] if (name == "get_length"): VInt(items.length);
		case [] if (name == "iterator" || name == "keyValueIterator"): restIterator(items, name == "keyValueIterator");
		case [] if (name == "toString"): VString(render(restValue(items), vm));
		// Eval uses Array.copy and JS lowers it to a zero-argument slice.
		case [] if (name == "toArray" || name == "copy" || name == "slice"):
			vm.spend(items.length);
			arrayValue(items.copy());
		case [item] if (name == "append" || name == "prepend"):
			vm.spend(items.length + 1);
			final next = items.copy();
			if (name == "append")
				next.push(item);
			else
				next.unshift(item);
			restValue(next);
		default: throw new Unsupported('Invalid Rest.$name call');
	}
}

function array(vm:VM, items:Array<Value>, name:String, a:Array<Value>):Value {
	switch name {
		case "resize":
			resize(vm, items, integer(a[0]));
			return VNull;
		case "push":
			return VInt(items.push(a[0] ?? VNull));
		case "pop":
			return items.pop() ?? VNull;
		case "iterator":
			final it = items.iterator();
			return cursor(() -> it.hasNext(), () -> it.next());
		case "map" | "filter":
			return lambda(vm, name, [arrayValue(items), a[0]]);
		case "indexOf" | "lastIndexOf" | "contains" | "remove":
			final reverse = name == "lastIndexOf";
			final len = items.length;
			final rawStart = optionalInt(a[1]);
			var i:Int = rawStart != null ? rawStart : (reverse ? len - 1 : 0);
			if (i < 0)
				i += len;
			if (i < 0)
				i = 0;
			if (reverse && i >= len)
				i = len - 1;
			while (i >= 0 && i < len) {
				vm.spend(1);
				if (equal(items[i], a[0])) {
					if (name == "remove")
						items.splice(i, 1);
					return name == "remove" || name == "contains" ? VBool(true) : VInt(i);
				}
				i += reverse ? -1 : 1;
			}
			return name == "remove" || name == "contains" ? VBool(false) : VInt(-1);
		default:
	}
	vm.spend(items.length);
	switch name {
		case "toString":
			return VString(render(arrayValue(items), vm));
		case "join":
			return VString(items.map(v -> render(v, vm)).join(render(a[0])));
		case "slice":
			final start = integer(a[0]);
			final end = optionalInt(a[1]);
			return arrayValue(if (end == null) {
				items.slice(start);
			} else {
				final endIndex:Int = end;
				items.slice(start, endIndex);
			});
		case "copy":
			return arrayValue(items.copy());
		case "concat":
			final other = switch a[0] {
				case VArray(values, _): values;
				default: throw new Unsupported("Expected Array");
			}
			vm.spend(other.length);
			final joined = items.copy();
			for (item in other)
				joined.push(item);
			return arrayValue(joined);
		case "shift":
			return items.shift() ?? VNull;
		case "unshift":
			items.unshift(a[0] ?? VNull);
		case "reverse":
			items.reverse();
		case "insert":
			items.insert(integer(a[0]), a[1] ?? VNull);
		case "splice":
			return arrayValue(items.splice(integer(a[0]), integer(a[1])));
		case "sort":
			// The comparator can shrink the receiver, even during a comparison.
			// Isolate the sort and publish dense values through the original array.
			final sorted = items.copy();
			haxe.ds.ArraySort.sort(sorted, (x, y) -> {
				vm.spend(1);
				return integer(vm.call(a[0], [x, y]));
			});
			items.resize(0);
			for (item in sorted)
				items.push(item);
		default:
			throw new Unsupported('Unsupported Array.$name');
	}
	return VNull;
}

function container(vm:VM, v:Value, name:String, a:Array<Value>):Value {
	// The abstract index setter returns the assigned value. Its backing
	// map's set method is void, and both operands have already run.
	if (name == "arrayWrite" && a.length == 2 && v.match(VStringMap(_, _) | VIntMap(_, _) | VKeyMap(_))) {
		container(vm, v, "set", a);
		return a[1];
	}
	return switch v {
		case VStringBuf(b, _):
			switch name {
				case "get_length": return VInt(b.length);
				case "toString": return VString(b.toString());
				case "add": b.add(render(a[0], vm));
				case "addChar": b.addChar(integer(a[0]));
				case "addSub":
					final s = render(a[0]);
					final pos = integer(a[1]);
					if (a[2] == null || a[2].match(VNull)) b.addSub(s, pos); else b.addSub(s, pos, integer(a[2]));
				default: throw new Unsupported('Unsupported StringBuf.$name');
			}
			VNull;
		case VStringMap(m,
			_): mapCall(vm, name, a, v -> render(v), s -> VString(s), k -> m.get(k), (k, val) -> m.set(k, val), k -> m.exists(k), k -> m.remove(k), () -> {
				for (_ in m.keys())
					vm.spend(1);
			}, () -> m.clear(),
				() -> MacroInterpSerializer.stringKeys(vm, m), () -> stringMapValue(m.copy()));
		case VIntMap(m, _): mapCall(vm, name, a, integer, i -> VInt(i), k -> m.get(k), (k, val) -> m.set(k, val), k -> m.exists(k), k -> m.remove(k), () -> {
				for (_ in m.keyList())
					vm.spend(1);
			}, () -> m.clear(), () -> MacroInterpSerializer.integerKeys(vm, m),
				() -> intMapValue(m.copy()));
		case VKeyMap(m): m.call(vm, name, a);
		default: throw new Unsupported('Unsupported container $name');
	}
}

/** Sort a snapshot of the keys for reproducible iteration and printing.
	Host map traversal order is unspecified and differs across targets. */
private extern inline function mapCall<K>(vm:VM, name:String, a:Array<Value>, key:Value->K, wrap:K->Value, get:K->Null<Value>, set:(K, Value) -> Void,
		exists:K->Bool, remove:K->Bool, spendKeys:() -> Void, clear:() -> Void, orderedKeys:() -> Array<K>, copy:() -> Value):Value {
	return switch name {
		case "set":
			set(key(a[0]), a[1] ?? VNull);
			VNull;
		case "get": get(key(a[0])) ?? VNull;
		case "exists": VBool(exists(key(a[0])));
		case "remove": VBool(remove(key(a[0])));
		case "copy":
			spendKeys();
			copy();
		case "clear":
			spendKeys();
			clear();
			VNull;
		case "keys" | "iterator" | "keyValueIterator":
			final it = orderedKeys().iterator();
			cursor(() -> it.hasNext(), () -> {
				final k = it.next();
				return switch name {
					case "keys": wrap(k);
					case "keyValueIterator": objectValue(["key" => wrap(k), "value" => get(k) ?? VNull]);
					default: get(k) ?? VNull;
				}
			});
		case "toString":
			VString("[" + [for (k in orderedKeys()) render(wrap(k)) + " => " + render(get(k), vm)].join(",") + "]");
		default: throw new Unsupported('Unsupported map method $name');
	}
}
