package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpCollections.cursor;

/** Use the linked Haxe tree for balancing. Compare payloads so the order is
	independent of enum tags and of the host representation of VM values. */
class MacroInterpTree extends haxe.ds.BalancedTree<Value, Value> {
	override function compare(a:Value, b:Value):Int {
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

	/** The linked iterators collect the whole tree before yielding. Charge
		each node before visiting it so a small budget also bounds allocation. */
	function walk(vm:Null<MacroTypedExprInterp>, visit:(Value, Value) -> Void) {
		function descend(node:Null<haxe.ds.BalancedTree.TreeNode<Value, Value>>) {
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
				cursor(items.iterator(), k -> name == "keyValueIterator" ? VObject(["key" => k, "value" => get(k) ?? VNull]) : k);
			case ["copy", []]:
				final result = new MacroInterpTree();
				walk(vm, result.set);
				VTree(result);
			case ["toString", []]: VString(render(VTree(this), vm));
			default: throw new Unsupported('Unsupported BalancedTree.$name');
		}
	}
}
