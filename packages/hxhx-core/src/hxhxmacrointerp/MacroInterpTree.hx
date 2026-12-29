package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpCollections.cursor;

/** Immutable node of the interpreter's typed AVL tree. Matches the height-2
	rebalancing rule so `Context.signature` preserves identical tree heights
	without pulling `haxe.ds.BalancedTree`'s generic `Reflect.compare`. */
class MacroInterpTreeNode {
	public final left:Null<MacroInterpTreeNode>;
	public final right:Null<MacroInterpTreeNode>;
	public final key:Value;
	public final value:Value;

	final heightValue:Int;

	public function new(left:Null<MacroInterpTreeNode>, key:Value, value:Value, right:Null<MacroInterpTreeNode>, height:Int = -1) {
		this.left = left;
		this.key = key;
		this.value = value;
		this.right = right;
		if (height == -1) {
			final lh = heightOf(left);
			final rh = heightOf(right);
			heightValue = (lh > rh ? lh : rh) + 1;
		} else {
			heightValue = height;
		}
	}

	public inline function height():Int
		return heightValue;

	public static inline function heightOf(node:Null<MacroInterpTreeNode>):Int
		return node == null ? 0 : node.heightValue;
}

/** Pure-Haxe typed AVL tree for interpreted `BalancedTree` values and
	`EnumValueMap` signatures. Compares payloads with a typed comparator so
	order is independent of host representation and compiles cleanly through
	`reflaxe.ocaml` without generic `Reflect.compare`. */
class MacroInterpTree {
	var root:Null<MacroInterpTreeNode>;
	final comparator:(Value, Value) -> Int;

	public function new(?comparator:(Value, Value) -> Int) {
		root = null;
		this.comparator = comparator != null ? comparator : defaultCompare;
	}

	public function top():Null<MacroInterpTreeNode>
		return root;

	public function set(key:Value, value:Value):Void {
		root = setLoop(key, value, root);
	}

	public function get(key:Value):Null<Value> {
		var node = root;
		while (node != null) {
			final c = comparator(key, node.key);
			if (c == 0)
				return node.value;
			node = c < 0 ? node.left : node.right;
		}
		return null;
	}

	public function exists(key:Value):Bool {
		var node = root;
		while (node != null) {
			final c = comparator(key, node.key);
			if (c == 0)
				return true;
			node = c < 0 ? node.left : node.right;
		}
		return false;
	}

	public function remove(key:Value):Bool {
		var removed = false;
		function loop(node:Null<MacroInterpTreeNode>):Null<MacroInterpTreeNode> {
			if (node == null)
				return null;
			final c = comparator(key, node.key);
			if (c == 0) {
				removed = true;
				return merge(node.left, node.right);
			}
			return if (c < 0) balance(loop(node.left), node.key, node.value, node.right) else balance(node.left, node.key, node.value, loop(node.right));
		}
		final next = loop(root);
		if (removed)
			root = next;
		return removed;
	}

	public function clear():Void {
		root = null;
	}

	function setLoop(key:Value, value:Value, node:Null<MacroInterpTreeNode>):MacroInterpTreeNode {
		if (node == null)
			return new MacroInterpTreeNode(null, key, value, null);
		final c = comparator(key, node.key);
		return if (c == 0) new MacroInterpTreeNode(node.left, key, value, node.right,
			node.height()) else if (c < 0) balance(setLoop(key, value, node.left), node.key, node.value,
			node.right) else balance(node.left, node.key, node.value, setLoop(key, value, node.right));
	}

	static function balance(l:Null<MacroInterpTreeNode>, k:Value, v:Value, r:Null<MacroInterpTreeNode>):MacroInterpTreeNode {
		final hl = MacroInterpTreeNode.heightOf(l);
		final hr = MacroInterpTreeNode.heightOf(r);
		if (hl > hr + 2) {
			if (MacroInterpTreeNode.heightOf(l.left) >= MacroInterpTreeNode.heightOf(l.right))
				return new MacroInterpTreeNode(l.left, l.key, l.value, new MacroInterpTreeNode(l.right, k, v, r));
			return new MacroInterpTreeNode(new MacroInterpTreeNode(l.left, l.key, l.value, l.right.left), l.right.key, l.right.value,
				new MacroInterpTreeNode(l.right.right, k, v, r));
		}
		if (hr > hl + 2) {
			if (MacroInterpTreeNode.heightOf(r.right) > MacroInterpTreeNode.heightOf(r.left))
				return new MacroInterpTreeNode(new MacroInterpTreeNode(l, k, v, r.left), r.key, r.value, r.right);
			return new MacroInterpTreeNode(new MacroInterpTreeNode(l, k, v, r.left.left), r.left.key, r.left.value,
				new MacroInterpTreeNode(r.left.right, r.key, r.value, r.right));
		}
		return new MacroInterpTreeNode(l, k, v, r, (hl > hr ? hl : hr) + 1);
	}

	static function merge(t1:Null<MacroInterpTreeNode>, t2:Null<MacroInterpTreeNode>):Null<MacroInterpTreeNode> {
		if (t1 == null)
			return t2;
		if (t2 == null)
			return t1;
		final min = minBinding(t2);
		return balance(t1, min.key, min.value, removeMinBinding(t2));
	}

	static function minBinding(node:MacroInterpTreeNode):MacroInterpTreeNode {
		var cur = node;
		while (cur.left != null)
			cur = cur.left;
		return cur;
	}

	static function removeMinBinding(node:MacroInterpTreeNode):Null<MacroInterpTreeNode> {
		return node.left == null ? node.right : balance(removeMinBinding(node.left), node.key, node.value, node.right);
	}

	static function defaultCompare(a:Value, b:Value):Int {
		if (equal(a, b))
			return 0;
		return switch [a, b] {
			case [VNull, _] | [VBool(false), VBool(true)]: -1;
			case [_, VNull] | [VBool(true), VBool(false)]: 1;
			case [VString(x), VString(y)]: x < y ? -1 : 1;
			case [VInt(_) | VFloat(_), VInt(_) | VFloat(_)]: number(a) < number(b) ? -1 : 1;
			default: throw new Unsupported("Incomparable tree keys");
		}
	}

	/** Charge each node before visiting it so a small budget also bounds
		allocation during in-order iteration and formatting. */
	function walk(vm:Null<MacroTypedExprInterp>, visit:(Value, Value) -> Void) {
		function descend(node:Null<MacroInterpTreeNode>) {
			if (node == null)
				return;
			vm?.spend(1);
			descend(node.left);
			visit(node.key, node.value);
			descend(node.right);
		}
		descend(root);
	}

	public function copyInto(other:MacroInterpTree, clone:Value->Value)
		walk(null, (k, v) -> other.set(clone(k), clone(v)));

	public function format(text:Value->String, vm:Null<MacroTypedExprInterp>):String {
		final parts = [];
		walk(vm, (k, v) -> parts.push(text(k) + " => " + text(v)));
		return "[" + parts.join(", ") + "]";
	}

	public function invoke(vm:MacroTypedExprInterp, name:String, args:Array<Value>):Value {
		return switch [name, args] {
			case ["set", [k, v]]:
				set(k, v);
				VNull;
			case ["get", [k]]: get(k) ?? VNull;
			case ["exists", [k]]: VBool(exists(k));
			case ["remove", [k]]: VBool(remove(k));
			case ["clear", []]:
				clear();
				VNull;
			case ["keys" | "iterator" | "keyValueIterator", []]:
				final items = [];
				walk(vm, (k, v) -> items.push(name == "iterator" ? v : k));
				final it = items.iterator();
				cursor(() -> it.hasNext(), () -> {
					final k = it.next();
					return name == "keyValueIterator" ? objectValue(["key" => k, "value" => get(k) ?? VNull]) : k;
				});
			case ["copy", []]:
				final result = new MacroInterpTree();
				walk(vm, result.set);
				VTree(result);
			case ["toString", []]: VString(render(VTree(this), vm));
			default: throw new Unsupported('Unsupported BalancedTree.$name');
		}
	}
}
