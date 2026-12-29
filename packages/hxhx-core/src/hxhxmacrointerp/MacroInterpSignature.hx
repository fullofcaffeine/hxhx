package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import hxhxmacrointerp.MacroInterpTree.MacroInterpTreeNode;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Eval signs an EnumValueMap's balanced tree, including node heights.
	Build the tree with MacroInterpTree and an interpreted enum comparator
	so signatures stay identical without pulling `haxe.ds.BalancedTree`'s
	generic comparison. */
private function buildSignatureEnumTree(vm:MacroTypedExprInterp, map:MacroInterpKeyMap):MacroInterpTree {
	function order(a:Value, b:Value, depth:Int):Int {
		vm.spend(1);
		if (depth > 80)
			throw new Unsupported("Cyclic or deeply nested signature key");
		if (MacroInterpOps.equal(a, b))
			return 0;
		return switch [a, b] {
			case [VEnum(_, _, i, _), VEnum(_, _, j, _)] if (i != j): i < j ? -1 : 1;
			case [VEnum(_, _, _, xs), VEnum(_, _, _, ys)] | [VArray(xs) | VRest(xs), VArray(ys) | VRest(ys)]:
				if (xs.length != ys.length)
					return xs.length - ys.length;
				for (i in 0...xs.length) {
					final diff = order(xs[i], ys[i], depth + 1);
					if (diff != 0)
						return diff;
				}
				0;
			case [VNull, _] | [VBool(false), VBool(true)]: -1;
			case [_, VNull] | [VBool(true), VBool(false)]: 1;
			default: MacroInterpOps.boolean(MacroInterpOps.binary(OpLt, a, b)) ? -1 : 1;
		}
	}
	final tree = new MacroInterpTree((a, b) -> order(a, b, 0));
	for (entry in map.entries)
		tree.set(entry.key, entry.value);
	return tree;
}

/** A signature is an MD5 of data, never a rendering of executable values.
	Use Haxe serialization tags, indexed enum constructors and a shared string
	table. Sort field and map keys to remove host iteration order. Opaque
	positions do not encode a source location in the macro runtime. */
function signature(vm:MacroTypedExprInterp, root:Value):String {
	final output = new StringBuf();
	final strings = new StringMap<Int>();
	final arrays = new ObjectMap<Array<Value>, Int>();
	final objects = new ObjectMap<StringMap<Value>, Int>();
	final lists = new ObjectMap<MacroInterpList, Int>();
	final ints = new ObjectMap<MacroInterpIntMap, Int>();
	final keyMaps = new ObjectMap<MacroInterpKeyMap, Int>();
	final refs = new ObjectMap<haxe.macro.Type.Ref<Value>, Int>();
	final singletons = new StringMap<Int>();
	final enums = new ObjectMap<Array<Value>, Array<{instance:Value, id:Int}>>();
	final scalars:Array<{value:Value, id:Int}> = [];
	final wideSeen = new ObjectMap<MacroInterpValue.MacroInterpInt64Cell, Int>();
	final bytesSeen = new ObjectMap<Bytes, Int>();
	var referenceCount = 0;
	var next = 0;
	function backReference(id:Int) {
		if (id < 0)
			throw new Unsupported("Cyclic macro signature");
		output.add("r" + id);
	}
	function text(s:String) {
		final index = strings.get(s);
		if (index != null) {
			output.add("R" + index);
			return;
		}
		strings.set(s, next++);
		vm.spend(s.length);
		output.add(MacroInterpSerializer.encodedString(s));
	}
	function write(value:Value, depth:Int) {
		vm.spend(1);
		if (depth > 80)
			throw new Unsupported("Cyclic or deeply nested macro signature");
		// Reference numbers follow first visits. Cache by payload so wrapping
		// the same mutable storage twice does not change its signature.
		var finish:Null<() -> Void> = null;
		function recordReference(id:Null<Int>, writeId:Int->Void):Bool {
			if (id != null) {
				backReference(id);
				return true;
			}
			final assigned = referenceCount++;
			writeId(-1);
			finish = () -> writeId(assigned);
			return false;
		}
		function stringReference(table:StringMap<Int>, key:String):Bool
			return recordReference(table.get(key), assigned -> table.set(key, assigned));
		function reference<K:{}>(table:ObjectMap<K, Int>, key:K):Bool
			return recordReference(table.get(key), assigned -> table.set(key, assigned));
		// The argument vector narrows the search but two constructors can
		// share it. Only a repeated instance is a back-reference.
		function enumReference(owner:String, index:Int, args:Array<Value>):Bool {
			if (args.length == 0)
				return stringReference(singletons, owner + ":" + index);
			var bucket = enums.get(args);
			if (bucket == null) {
				bucket = [];
				enums.set(args, bucket);
			}
			for (entry in bucket) {
				vm.spend(1);
				if (entry.instance == value) {
					backReference(entry.id);
					return true;
				}
			}
			final entry = {instance: value, id: -1};
			final assigned = referenceCount++;
			bucket.push(entry);
			finish = () -> entry.id = assigned;
			return false;
		}
		function scalarReference():Bool {
			for (entry in scalars) {
				vm.spend(1);
				if (entry.value == value) {
					backReference(entry.id);
					return true;
				}
			}
			scalars.push({value: value, id: referenceCount++});
			return false;
		}
		function child(v:Value)
			write(v, depth + 1);
		function entries(fields:StringMap<Value>) {
			final keys = [
				for (key in fields.keys()) {
					vm.spend(1);
					key;
				}
			];
			// The macro runtime serializes an Expr's opaque position first.
			final syntax = fields.get("pos") != null
				&& fields.get("expr") != null
				&& fields.get("expr").match(VEnum("haxe.macro.ExprDef", _, _, _));
			keys.sort((a, b) -> a == b ? 0 : syntax && a == "pos" ? -1 : syntax && b == "pos" ? 1 : a < b ? -1 : 1);
			for (key in keys) {
				text(key);
				child(fields.get(key));
			}
		}
		switch value {
			case VNull:
				output.add("n");
			case VBool(b):
				output.add(b ? "t" : "f");
			case VInt(i):
				output.add(i == 0 ? "z" : "i" + i);
			case VFloat(f):
				output.add(Math.isNaN(f) ? "k" : !Math.isFinite(f) ? (f < 0 ? "m" : "p") : "d" + MacroInterpFloat.decimal(f, vm));
			case VString(s):
				text(s);
			case VDate(t):
				if (scalarReference())
					return;
				output.add("v" + MacroInterpDate.formatLocal(t));
			case VInt64(c):
				if (reference(wideSeen, c))
					return;
				output.add("c");
				text("haxe._Int64.___Int64");
				text("high");
				child(VInt(c.high));
				text("low");
				child(VInt(c.low));
				output.add("g");
			case VBytes(b):
				if (reference(bytesSeen, b))
					return;
				vm.spend(b.length);
				final data = StringTools.replace(StringTools.replace(haxe.crypto.Base64.encode(b, false), "+", "%"), "/", ":");
				output.add("s" + data.length + ":" + data);
			case VArray(values) | VRest(values):
				if (reference(arrays, values))
					return;
				output.add("a");
				var i = 0;
				while (i < values.length) {
					if (values[i] != VNull) {
						child(values[i++]);
						continue;
					}
					final start = i;
					while (i < values.length && values[i] == VNull) {
						vm.spend(1);
						i++;
					}
					output.add("u" + (i - start));
				}
				output.add("h");
			case VList(list):
				if (reference(lists, list))
					return;
				output.add("l");
				for (v in list.toArray())
					child(v);
				output.add("h");
			case VObject(fields) | VStringMap(fields):
				if (reference(objects, fields))
					return;
				final object = value.match(VObject(_));
				output.add(object ? "o" : "b");
				entries(fields);
				output.add(object ? "g" : "h");
			case VIntMap(map):
				if (reference(ints, map))
					return;
				output.add("q");
				final keys = [
					for (key in map.keyList()) {
						vm.spend(1);
						key;
					}
				];
				keys.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
				for (key in keys) {
					output.add(":" + key);
					child(map.get(key));
				}
				output.add("h");
			case VKeyMap(map):
				if (reference(keyMaps, map))
					return;
				vm.spend(map.entries.length);
				if (map.kind == ObjectKeys) {
					// Eval signs object keys newest first, unlike its keys() iterator.
					output.add("M");
					var i = map.entries.length;
					while (i > 0) {
						final entry = map.entries[--i];
						child(entry.key);
						child(entry.value);
					}
					output.add("h");
				} else {
					final tree = buildSignatureEnumTree(vm, map);
					function node(n:Null<MacroInterpTreeNode>, level:Int) {
						vm.spend(1);
						if (n == null) {
							output.add("n");
							return;
						}
						referenceCount++;
						output.add("c");
						text("haxe.ds.TreeNode");
						text("left");
						node(n.left, level + 1);
						text("right");
						node(n.right, level + 1);
						text("key");
						write(n.key, level + 1);
						text("_height");
						write(VInt(n.height()), level + 1);
						text("value");
						write(n.value, level + 1);
						output.add("g");
					}
					output.add("c");
					text(map.kind);
					text("root");
					node(tree.top(), depth + 1);
					output.add("g");
				}
			case VEnum(owner, _, index, args):
				if (enumReference(owner, index, args))
					return;
				output.add("j");
				text(owner);
				output.add(":" + index + ":" + args.length);
				for (arg in args)
					child(arg);
			case VInstance(cls, fields, _):
				if (reference(objects, fields))
					return;
				output.add("c");
				text(cls.name);
				for (key in MacroInterpSerializer.fieldNames(vm, fields)) {
					text(key);
					child(fields.get(key));
				}
				output.add("g");
			case VPosition(_, _, _):
				referenceCount++;
				output.add("c");
				text("haxe.macro.Position");
				output.add("g");
			case VClass(name) | VEnumType(name):
				output.add(value.match(VClass(_)) ? "A" : "B");
				text(name);
			case VRef(ref):
				if (reference(refs, ref))
					return;
				// Both opaque method slots refer to the root in eval. Signing
				// a ref must never ask the compiler to load its declaration.
				output.add("c");
				text("haxe.macro.Ref");
				text("toString");
				output.add("r0");
				text("get");
				output.add("r0");
				output.add("g");
			default:
				throw new Unsupported("Cannot sign " + value.getName());
		}
		if (finish != null)
			finish();
	}
	write(root, 0);
	vm.spend(output.length);
	return haxe.crypto.Md5.make(Bytes.ofString(output.toString())).toHex();
}
