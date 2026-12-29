package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpTypedTools;
import hxhxmacrointerp.MacroInterpTypeCodec.requireType;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Immediate children only. A bound monomorph exposes its binding and a
	lazy type exposes the forced type. The null parameter of TDynamic is a
	real callback argument, unlike an unbound monomorph. */
function visit(vm:VM, t:Value, fn:Value, map:Bool):Value {
	MacroInterpMacroApi.requireCallback(fn);
	final result = children(vm, t, map, child -> {
		final value = vm.call(fn, [child]);
		return map ? value : child;
	});
	return map ? result : VNull;
}

private function children(vm:VM, t:Value, map:Bool, transform:Value->Value):Value {
	function child(v:Value):Value {
		vm.spend(1);
		requireType(v);
		final mapped:Value = transform(v);
		return requireType(mapped);
	}
	function record(v:Value, key:String):Value {
		final next = child(member(v, key));
		if (!map)
			return v;
		final data = fields(v).copy();
		data.set(key, next);
		return objectValue(data);
	}
	requireType(t);
	return switch t {
		case VEnum(owner, name, index, [ref, VArray(params, _)], _):
			if (params.length == 0 && name != "TAbstract")
				return t;
			final next = [for (p in params) child(p)];
			enumInstance(owner, name, index, [ref, arrayValue(next)]);
		case VEnum(owner, "TFun", index, [VArray(args, _), ret], _):
			final next = [for (arg in args) record(arg, "t")];
			enumInstance(owner, "TFun", index, [arrayValue(next), child(ret)]);
		case VEnum(owner, "TDynamic", index, [inner], _):
			if (MacroInterpOps.equal(inner, t))
				return t;
			if (!inner.match(VNull))
				return enumInstance(owner, "TDynamic", index, [child(inner)]);
			vm.spend(1);
			final result:Value = transform(VNull);
			enumInstance(owner, "TDynamic", index, [result.match(VNull) ? VNull : requireType(result)]);
		case VEnum(_, "TMono", _, [VRef(r)], _):
			final bound = r.get();
			bound.match(VNull) ? t : child(bound);
		case VEnum(_, "TLazy", _, [fn], _):
			final forced:Value = requireType(vm.call(fn, []));
			final result:Value = child(forced);
			MacroInterpOps.equal(forced, result) ? t : result;
		case VEnum(owner, "TAnonymous", index, [VRef(r)], _):
			final source = Std.downcast(r, MacroInterpCompilerRef);
			if (map && source?.mapFields != null)
				return source.mapFields(child);
			final original = r.get();
			final fs = items(member(original, "fields"));
			if (!map) {
				for (field in fs)
					record(field, "type");
				return t;
			}
			// Standalone records have no compiler visitor. Keep their slots
			// stable while applying the standalone traversal order.
			vm.spend(fs.length);
			final mapped = fs.copy();
			var i = fs.length;
			while (i > 0) {
				i--;
				mapped[i] = record(fs[i], "type");
			}
			final data = fields(original).copy();
			data.set("fields", arrayValue(mapped));
			final ref = if (source == null) {
				final isolated = MacroInterpSnapshot.snapshotValue(objectValue(data));
				VRef({get: () -> MacroInterpSnapshot.snapshotValue(isolated), toString: () -> r.toString()});
			} else source.mappedAnonymous(objectValue(data));
			enumInstance(owner, "TAnonymous", index, [ref]);
		default: throw new Unsupported("Malformed type traversal");
	}
}

/** A parameter is a nominal class with KTypeParameter. Projections can
	create different Ref wrappers for the same declaration. Use its qualified
	declaration path so another owner's T cannot capture this substitution. */
private function parameter(vm:VM, t:Value):Null<String> {
	// Constrained declarations can arrive through more than one deferred
	// layer. Bound the walk independently of the VM's callback budget.
	for (_ in 0...80) {
		switch t {
			case VEnum(_, "TLazy", _, [fn], _):
				t = requireType(vm.call(fn, []));
			case VEnum(_, "TMono", _, [VRef(r)], _):
				vm.spend(1);
				final bound = r.get();
				if (bound.match(VNull))
					return null;
				t = requireType(bound);
			default:
				return nominalParameter(vm, t);
		}
	}
	throw new Unsupported("Cyclic or deeply nested type parameter");
}

private function nominalParameter(vm:VM, t:Value):Null<String> {
	return switch t {
		case VEnum(_, "TInst", _, [VRef(r), VArray([], _)], _):
			vm.spend(1);
			final info = r.get();
			if (!member(info, "kind").match(VEnum(_, "KTypeParameter", _, _, _)))
				return null;
			function text(v:Value):String
				return switch v {
					case VString(s): s;
					default: throw new Unsupported("Invalid type parameter path");
				}
			final pack = items(member(info, "pack"));
			vm.spend(pack.length);
			final parts = [for (p in pack) text(p)];
			parts.push(text(member(info, "name")));
			text(member(info, "module")) + ":" + parts.join(".");
		default: null;
	}
}

/** Substitute simultaneously. Never descend into a replacement, which
	can itself mention the parameter or another parameter of the same owner. */
function apply(vm:VM, t:Value, params:Array<Value>, types:Array<Value>):Value {
	if (params.length != types.length)
		throw MacroInterpControl.ThrowSignal(VString('Incompatible arguments: ${params.length} type parameters and ${types.length} concrete types'));
	requireType(t);
	if (params.length == 0)
		return t;
	vm.spend(params.length);
	final bindings = new haxe.ds.StringMap<Value>();
	for (i in 0...params.length) {
		final type:Value = requireType(member(params[i], "t"));
		final key = parameter(vm, type);
		final replacement:Value = requireType(types[i]);
		if (key != null)
			bindings.set(key, replacement);
	}
	function replace(v:Value, depth:Int):Value {
		if (depth > 80)
			throw new Unsupported("Cyclic or deeply nested type substitution");
		if (v.match(VNull))
			return v;
		// The traversal itself follows deferred uses. Forcing them here as
		// well would run a lazy callback twice for an unrelated parameter.
		final key = nominalParameter(vm, v);
		if (key != null && bindings.exists(key))
			return bindings.get(key);
		return children(vm, v, true, inner -> replace(inner, depth + 1));
	}
	return replace(t, 0);
}
