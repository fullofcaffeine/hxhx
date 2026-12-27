package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpOps;

/** Compiled add/pop write head directly. Keep the same cells visible to
	non-inlined methods, outstanding iterators and explicit field reads. */
class MacroInterpStack {
	public var head:Value = VNull;

	public function new() {}

	public static function cell(elt:Value, next:Value):Value
		return VCell(["elt" => elt, "next" => next]);

	static function fields(v:Value)
		return switch v {
			case VCell(m): m;
			default: throw new Unsupported("Invalid stack cell");
		}

	function iterator():Iterator<Value> {
		var node = head;
		return {
			hasNext: () -> node != VNull,
			next: () -> {
				final m = fields(node);
				node = m.get("next");
				return m.get("elt");
			}
		};
	}

	public function format(text:Value->String):String {
		final seen = new haxe.ds.ObjectMap<haxe.ds.StringMap<Value>, Bool>();
		final parts = [];
		var node = head;
		while (node != VNull) {
			final m = fields(node);
			if (seen.exists(m))
				throw new Unsupported("Cyclic stack");
			seen.set(m, true);
			parts.push(text(m.get("elt")));
			node = m.get("next");
		}
		return "{" + parts.join(",") + "}";
	}

	public function invoke(vm:MacroTypedExprInterp, name:String, args:Array<Value>):Value {
		return switch [name, args] {
			case ["add", [v]]:
				head = cell(v, head);
				VNull;
			case ["pop" | "first", []]:
				if (head == VNull)
					return VNull;
				final m = fields(head);
				if (name == "pop")
					head = m.get("next");
				m.get("elt");
			case ["isEmpty", []]: VBool(head == VNull);
			case ["remove", [v]]:
				var node = head;
				var prev = VNull;
				while (node != VNull) {
					vm.spend(1);
					final current = fields(node);
					final next = current.get("next");
					if (equal(current.get("elt"), v)) {
						if (prev == VNull)
							head = next;
						else
							fields(prev).set("next", next);
						return VBool(true);
					}
					prev = node;
					node = next;
				}
				VBool(false);
			case ["iterator", []]: MacroInterpCollections.cursor(iterator(), x -> x);
			case ["toString", []]: VString(render(VStack(this), vm));
			default: throw new Unsupported('Unsupported GenericStack.$name');
		}
	}
}
