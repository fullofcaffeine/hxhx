package hxhxmacrointerp;

import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import hxhxmacrointerp.MacroInterpValue as Value;

private inline final ISOLATED_LAZY_PREFIX = "isolated-lazy:";

private class IsolatedRef {
	final source:haxe.macro.Type.Ref<Value>;

	public function new(source:haxe.macro.Type.Ref<Value>)
		this.source = source;

	public function get():Value
		return snapshotValue(source.get());

	public function toString():String
		return source.toString();
}

/** Copy mutable host data once per consumer. Remember each container before
	copying its children so shared or recursive type references remain local
	to this snapshot. Each deferred host read starts a new snapshot without
	nesting wrappers across repeated host calls. Metadata handles stay live
	and copy their entries at the API boundary. */
function snapshot(values:Array<Value>, ?vm:MacroTypedExprInterp):Array<Value> {
	function remember<K:{}>(seen:ObjectMap<K, Value>, key:K, create:() -> Value):Value {
		final previous = seen.get(key);
		if (previous != null)
			return previous;
		final result = create();
		seen.set(key, result);
		return result;
	}

	// The mutable payloads, rather than their enum wrappers, are object keys.
	final wide = new ObjectMap<MacroInterpValue.MacroInterpInt64Cell, Value>();
	final arrays = new ObjectMap<Array<Value>, Value>();
	final rests = new ObjectMap<Array<Value>, Value>();
	final references = new ObjectMap<haxe.macro.Type.Ref<Value>, Value>();
	final enums = new ObjectMap<Array<Value>, Array<Value>>();
	final objects = new ObjectMap<StringMap<Value>, Value>();
	final instances = new ObjectMap<StringMap<Value>, Value>();
	final strings = new ObjectMap<StringMap<Value>, Value>();
	final ints = new ObjectMap<MacroInterpIntMap, Value>();
	final keyed = new ObjectMap<MacroInterpKeyMap, Value>();
	final lists = new ObjectMap<MacroInterpList, Value>();
	final stacks = new ObjectMap<MacroInterpStack, Value>();
	final cells = new ObjectMap<StringMap<Value>, Value>();
	final trees = new ObjectMap<MacroInterpTree, Value>();
	final vectors = new ObjectMap<MacroInterpVector, Value>();
	final writers = new ObjectMap<MacroInterpSerializer, Value>();
	final readers = new ObjectMap<MacroInterpUnserializer, Value>();
	final inputs = new ObjectMap<MacroInterpByteStreams.ByteReader, Value>();
	final outputs = new ObjectMap<MacroInterpByteStreams.ByteWriter, Value>();
	final xml = new ObjectMap<Xml, Xml>();
	final nodes = new ObjectMap<Xml, Value>();
	final crcs = new ObjectMap<haxe.crypto.Crc32, Value>();
	final adlers = new ObjectMap<haxe.crypto.Adler32, Value>();
	final bytes = new ObjectMap<haxe.io.Bytes, Value>();
	final regexes = new ObjectMap<MacroInterpRegex, Value>();
	final buffers = new ObjectMap<StringBuf, Value>();
	final pending:Array<() -> Void> = [];
	function copy(value:Value):Value {
		vm?.spend(1);
		if (value == null)
			throw new MacroInterpUnsupportedError("Missing interpreter value in host snapshot");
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
			case VInt64(c): remember(wide, c, () -> VInt64({high: c.high, low: c.low}));
			case VArray(a): remember(arrays, a, () -> VArray(items(a)));
			case VRest(a): remember(rests, a, () -> VRest(items(a)));
			case VVector(a): remember(vectors, a, () -> {
					final target = new MacroInterpVector([]);
					pending.push(() -> a.copyInto(target, copy));
					return VVector(target);
				});
			case VCell(m): remember(cells, m, () -> VCell(fields(m)));
			case VStack(s): remember(stacks, s, () -> {
					final target = new MacroInterpStack();
					pending.push(() -> target.head = copy(s.head));
					return VStack(target);
				});
			case VTree(t): remember(trees, t, () -> {
					final target = new MacroInterpTree();
					pending.push(() -> t.copyInto(target, copy));
					return VTree(target);
				});
			case VSerializer(s): remember(writers, s, () -> {
					final target = new MacroInterpSerializer();
					pending.push(() -> s.copyInto(target, copy));
					return VSerializer(target);
				});
			case VUnserializer(u): remember(readers, u, () -> {
					final target = new MacroInterpUnserializer(u.source);
					pending.push(() -> u.copyInto(target, copy));
					return VUnserializer(target);
				});
			case VRef(ref):
				if (Std.isOfType(ref, IsolatedRef)
					|| Std.isOfType(ref, MacroInterpCompilerRef)) value else remember(references, ref, () -> VRef(new IsolatedRef(ref)));
			case VEnum(owner, name, index, a):
				// Several constructors can share an argument array, especially [].
				var bucket = enums.get(a);
				if (bucket == null) {
					bucket = [];
					enums.set(a, bucket);
				}
				for (known in bucket)
					switch known {
						case VEnum(o, n, i, _) if (o == owner && n == name && i == index): return known;
						default:
					}
				final args = switch [owner, name, a] {
					case ["haxe.macro.Type", "TLazy", [VNative(label, fn)]]:
						if (StringTools.startsWith(label, ISOLATED_LAZY_PREFIX)) [VNative(label, fn)] else [
							VNative(ISOLATED_LAZY_PREFIX + label, (vm, args) -> snapshotValue(fn(vm, args), vm))
						];
					case ["haxe.macro.Type", "TLazy", [VBuiltin(label, fn)]]:
						if (StringTools.startsWith(label,
							ISOLATED_LAZY_PREFIX)) [VBuiltin(label, fn)] else [VBuiltin(ISOLATED_LAZY_PREFIX + label, args -> snapshotValue(fn(args)))];
					default: items(a);
				}
				final result = VEnum(owner, name, index, args);
				bucket.push(result);
				result;
			case VObject(m): remember(objects, m, () -> VObject(fields(m)));
			case VInstance(cls, m, caught): remember(instances, m, () -> VInstance(cls, fields(m), caught));
			case VStringMap(m): remember(strings, m, () -> VStringMap(fields(m)));
			case VKeyMap(map): remember(keyed, map, () -> {
					final target = new MacroInterpKeyMap(map.kind);
					pending.push(() -> map.copyInto(target, copy));
					return VKeyMap(target);
				});
			case VIntMap(map): remember(ints, map, () -> {
					final ks = map.keyList();
					if (vm != null)
						vm.spend(ks.length);
					final target = map.copy();
					pending.push(() -> {
						for (key in ks)
							target.set(key, copy(map.get(key)));
					});
					return VIntMap(target);
				});
			case VList(list): remember(lists, list, () -> {
					final target = new MacroInterpList();
					pending.push(() -> {
						for (item in list.toArray())
							target.add(copy(item));
					});
					return VList(target);
				});
			case VXml(x): remember(nodes, x, () -> VXml(MacroInterpXml.copy(x, xml, vm)));
			case VCrc32(c): remember(crcs, c, () -> VCrc32(MacroInterpChecksums.copyCrc(c)));
			case VAdler32(a): remember(adlers, a, () -> VAdler32(MacroInterpChecksums.copyAdler(a)));
			case VInput(input): remember(inputs, input, () -> switch copy(VBytes(input.bytes)) {
					case VBytes(b): VInput(input.copy(b));
					default: throw new MacroInterpUnsupportedError("Invalid input snapshot");
				});
			case VOutput(out): remember(outputs, out, () -> VOutput(out.copy()));
			case VBytes(b): remember(bytes, b, () -> {
					vm?.spend(b.length);
					return VBytes(b.sub(0, b.length));
				});
			case VEReg(r): remember(regexes, r, () -> VEReg(MacroInterpRegex.fresh(r)));
			case VStringBuf(buf): remember(buffers, buf, () -> {
					final target = new StringBuf();
					target.add(buf.toString());
					return VStringBuf(target);
				});
			default: value;
		}
	}
	final result = [for (v in values) copy(v)];
	while (pending.length > 0)
		pending.pop()();
	return result;
}

function snapshotValue(value:Value, ?vm:MacroTypedExprInterp):Value
	return snapshot([value], vm)[0];
