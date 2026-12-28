package hxhxmacrointerp;

import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpCollections.cursor;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpProgram.typeName;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

enum abstract KeyKind(String) to String {
	var ObjectKeys = "haxe.ds.ObjectMap";
	var EnumKeys = "haxe.ds.EnumValueMap";
}

/** The macro frontend retains array syntax for maps. Ask the declared
	key type for storage, including when there is no first entry to inspect.
	The loader also calls this while the compiler's type handles are live. */
function literalStorage(type:Type):Null<String> {
	return switch type {
		case TAbstract(owner, [key, _]) if (typeName(owner.get()) == "haxe.ds.Map"): storage(key);
		default: null;
	}
}

/** Before specialization, the typer represents a map literal as a generic
	constructor followed by ordinary set calls. Even empty maps need a kind. */
function storage(key:Type):String {
	for (_ in 0...80) {
		switch key {
			case TType(t, _):
				key = t.get().type;
			case TMono(r):
				key = r.get() ?? throw new Unsupported("Unresolved map key");
			case TLazy(f):
				key = f();
			case TInst(t, _) if (typeName(t.get()) == "String"):
				return "haxe.ds.StringMap";
			case TAbstract(t, [inner]) if (typeName(t.get()) == "Null"):
				key = inner;
			case TAbstract(t, []):
				final owner = t.get();
				switch typeName(owner) {
					case "Int": return "haxe.ds.IntMap";
					case "EnumValue": return EnumKeys;
					default: key = owner.type;
				}
			case TEnum(_, _):
				return EnumKeys;
			case TInst(_, _) | TAnonymous(_):
				return ObjectKeys;
			default:
				throw new Unsupported("Unsupported map key " + key.getName());
		}
	}
	throw new Unsupported("Cyclic map key type");
}

/** Object keys retain identity. Enum keys compare their argument trees.
	Use a budgeted scan for small macro tables so host object hashing and
	enum representation cannot change membership between targets. */
class MacroInterpKeyMap {
	public final kind:KeyKind;

	@:allow(hxhxmacrointerp.MacroInterpSignature)
	@:allow(hxhxmacrointerp.MacroInterpSerializer)
	@:allow(hxhxmacrointerp.MacroInterpMacroApi)
	final entries:Array<{key:Value, value:Value}> = [];

	public function new(kind:KeyKind)
		this.kind = kind;

	public function copyInto(target:MacroInterpKeyMap, copy:Value->Value) {
		for (entry in entries)
			target.entries.push({key: copy(entry.key), value: copy(entry.value)});
	}

	function index(vm:MacroTypedExprInterp, key:Value):Int {
		for (i => entry in entries) {
			vm.spend(1);
			if (kind == EnumKeys ? MacroInterpStdlib.enumEq(vm, key, entry.key, true) : equal(key, entry.key))
				return i;
		}
		return -1;
	}

	public function call(vm:MacroTypedExprInterp, name:String, args:Array<Value>):Value {
		switch name {
			case "get" | "set" | "exists" | "remove":
				final key = args[0] ?? VNull;
				final i = index(vm, key);
				switch name {
					case "get": return i < 0 ? VNull : entries[i].value;
					case "exists": return VBool(i >= 0);
					case "remove":
						if (i >= 0)
							entries.splice(i, 1);
						return VBool(i >= 0);
					default:
						final value = args[1] ?? VNull;
						if (i < 0)
							entries.push({key: key, value: value});
						else
							entries[i].value = value;
						return VNull;
				}
			default:
		}
		vm.spend(entries.length);
		return switch name {
			case "copy":
				final map = new MacroInterpKeyMap(kind);
				copyInto(map, x -> x);
				VKeyMap(map);
			case "clear":
				entries.resize(0);
				VNull;
			case "keys" | "keyValueIterator" | "iterator":
				final it = entries.copy().iterator();
				cursor(() -> it.hasNext(), () -> {
					final e = it.next();
					return switch name {
						case "keys": e.key;
						case "keyValueIterator": VObject(["key" => e.key, "value" => e.value]);
						default: e.value;
					}
				});
			case "toString": VString("[" + [for (e in entries) render(e.key, vm) + " => " + render(e.value, vm)].join(", ") + "]");
			default: throw new Unsupported('Unsupported map method $name');
		}
	}
}
