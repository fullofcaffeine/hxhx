package hxhxmacrointerp;

import haxe.ds.StringMap;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpTypedTools.member;
import hxhxmacrointerp.MacroInterpTypedTools.fields;
import hxhxmacrointerp.MacroInterpValue as Value;

/** The typer can inline only part of a List iterator. The explicit head and
	node records let that code share its cursor with ordinary method calls.
	Existing cursors keep their nodes across clear, remove and push. */
class MacroInterpList {
	public var head(default, null):Value = VNull;
	public var length(default, null) = 0;

	var tail:Value = VNull;

	public function new() {}

	public function add(item:Value) {
		final node = objectValue(["item" => item, "next" => VNull]);
		if (tail.match(VNull))
			head = node;
		else
			fields(tail).set("next", node);
		tail = node;
		length++;
	}

	public function push(item:Value) {
		head = objectValue(["item" => item, "next" => head]);
		if (tail.match(VNull))
			tail = head;
		length++;
	}

	public function first():Value
		return head.match(VNull) ? VNull : member(head, "item");

	public function last():Value
		return tail.match(VNull) ? VNull : member(tail, "item");

	public function pop():Value {
		final result = first();
		if (!head.match(VNull)) {
			head = member(head, "next");
			if (--length == 0)
				tail = VNull;
		}
		return result;
	}

	public function clear() {
		head = tail = VNull;
		length = 0;
	}

	public function remove(vm:MacroTypedExprInterp, value:Value):Bool {
		var prev = VNull;
		var node = head;
		while (!node.match(VNull)) {
			vm.spend(1);
			final next = member(node, "next");
			if (MacroInterpOps.equal(value, member(node, "item"))) {
				if (prev.match(VNull))
					head = next;
				else
					fields(prev).set("next", next);
				if (MacroInterpOps.equal(node, tail))
					tail = prev;
				length--;
				return true;
			}
			prev = node;
			node = next;
		}
		return false;
	}

	public function forEach(visit:Value->Void):Void {
		var node = head;
		while (node != VNull) {
			final item = member(node, "item");
			node = member(node, "next");
			visit(item);
		}
	}

	public function toArray():Array<Value> {
		final out:Array<Value> = [];
		forEach(item -> out.push(item));
		return out;
	}

	public static function cursor(head:Value):Value {
		final state:StringMap<Value> = ["head" => head];
		state.set("hasNext", VBuiltin("hasNext", _ -> VBool(!state.get("head").match(VNull))));
		state.set("next", VBuiltin("next", _ -> {
			final node = state.get("head");
			if (node.match(VNull))
				return VNull;
			state.set("head", member(node, "next"));
			return member(node, "item");
		}));
		return objectValue(state);
	}
}
