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

private function typeParameterKey(type:Type):Null<String> {
	for (_ in 0...80) {
		switch type {
			case TLazy(f):
				type = f();
			case TMono(r):
				final bound = r.get();
				if (bound == null)
					return null;
				type = bound;
			case TInst(c, []):
				final cls = c.get();
				return cls.kind.match(KTypeParameter(_)) ? (cls.module + ":" + typeName(cls)) : null;
			default:
				return null;
		}
	}
	throw new Unsupported("Cyclic map key type");
}

private function applyParams(type:Type, params:Array<TypeParameter>, args:Array<Type>):Type {
	if (params.length == 0 || params.length != args.length)
		return type;
	final bindings = new haxe.ds.StringMap<Type>();
	for (i in 0...params.length) {
		final key = typeParameterKey(params[i].t);
		if (key != null)
			bindings.set(key, args[i]);
	}
	if (!bindings.keys().hasNext())
		return type;
	function replace(t:Type, depth:Int):Type {
		if (depth > 80)
			throw new Unsupported("Cyclic map key type");
		final key = typeParameterKey(t);
		if (key != null && bindings.exists(key)) {
			final bound = bindings.get(key);
			return bound != null ? bound : t;
		}
		return switch t {
			case TMono(r):
				final bound = r.get();
				bound == null ? t : replace(bound, depth + 1);
			case TLazy(f):
				replace(f(), depth + 1);
			case TEnum(r, ps):
				TEnum(r, [for (p in ps) replace(p, depth + 1)]);
			case TInst(r, ps):
				TInst(r, [for (p in ps) replace(p, depth + 1)]);
			case TType(r, ps):
				TType(r, [for (p in ps) replace(p, depth + 1)]);
			case TAbstract(r, ps):
				TAbstract(r, [for (p in ps) replace(p, depth + 1)]);
			default:
				t;
		}
	}
	return replace(type, 0);
}

private function storageRank(name:String):Int {
	return switch name {
		case "haxe.ds.StringMap": 1;
		case "haxe.ds.IntMap": 2;
		case "haxe.ds.EnumValueMap": 3;
		case "haxe.ds.ObjectMap": 4;
		default: 99;
	}
}

private function storageFromConstraints(name:String, constraints:Array<Type>, depth:Int):String {
	if (constraints.length == 0)
		throw new Unsupported("Unconstrained map key type parameter " + name);
	var chosen:Null<String> = null;
	var bestRank = 99;
	for (bound in constraints) {
		final candidate = try storage(bound, depth + 1) catch (_:Unsupported) null;
		if (candidate != null) {
			final rank = storageRank(candidate);
			if (rank < bestRank) {
				bestRank = rank;
				chosen = candidate;
			}
		}
	}
	if (chosen == null)
		throw new Unsupported("Unsupported map key type parameter " + name);
	return chosen;
}

/** The macro frontend retains array syntax for maps. Ask the declared
	key type for storage, including when there is no first entry to inspect.
	The loader also calls this while the compiler's type handles are live. */
function literalStorage(type:Type):Null<String> {
	for (_ in 0...80) {
		switch type {
			case TType(t, args):
				final def = t.get();
				type = applyParams(def.type, def.params, args);
			case TMono(r):
				final bound = r.get();
				if (bound == null)
					return null;
				type = bound;
			case TLazy(f):
				type = f();
			case TAbstract(owner, [inner]) if (typeName(owner.get()) == "Null"):
				type = inner;
			case TAbstract(owner, [key, _]) if (typeName(owner.get()) == "haxe.ds.Map"):
				return storage(key);
			default:
				return null;
		}
	}
	throw new Unsupported("Cyclic map type");
}

/** Before specialization, the typer represents a map literal as a generic
	constructor followed by ordinary set calls. Even empty maps need a kind. */
function storage(key:Type, depth:Int = 0):String {
	if (depth > 80)
		throw new Unsupported("Cyclic map key type");
	for (_ in 0...80) {
		switch key {
			case TType(t, args):
				final def = t.get();
				key = applyParams(def.type, def.params, args);
			case TMono(r):
				key = r.get() ?? throw new Unsupported("Unresolved map key");
			case TLazy(f):
				key = f();
			case TAbstract(t, [inner]) if (typeName(t.get()) == "Null"):
				key = inner;
			case TAbstract(t, args):
				final owner = t.get();
				switch typeName(owner) {
					case "Int" if (args.length == 0): return "haxe.ds.IntMap";
					case "EnumValue" if (args.length == 0): return EnumKeys;
					default: key = applyParams(owner.type, owner.params, args);
				}
			case TEnum(_, _):
				return EnumKeys;
			case TInst(c, _):
				final cls = c.get();
				if (typeName(cls) == "String")
					return "haxe.ds.StringMap";
				switch cls.kind {
					case KTypeParameter(constraints):
						return storageFromConstraints(cls.name, constraints, depth);
					case KExpr(_) | KAbstractImpl(_):
						throw new Unsupported("Unsupported map key " + cls.name);
					default:
						return ObjectKeys;
				}
			case TAnonymous(_):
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
