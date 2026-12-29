package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpOps;

/** Eval's fixed-length storage never grows. A positive out-of-range
	store can be read back without changing length on 4.3.7. Keep these
	writes in a sparse side table instead of indexing outside the buffer.
	An unwritten out-of-range slot has no reliable native value. */
class MacroInterpVector {
	public final items:Array<Value>;

	final extra = new haxe.ds.IntMap<Value>();

	public function new(items:Array<Value>)
		this.items = items;

	public function get(i:Int):Value
		return i < 0 ? VNull : i < items.length ? items[i] : extra.get(i) ?? VNull;

	public function set(i:Int, value:Value):Value {
		if (i < 0)
			throw ThrowSignal(VString('Negative vector index: $i'));
		if (i < items.length)
			items[i] = value;
		else
			extra.set(i, value);
		return value;
	}

	public function copyInto(target:MacroInterpVector, copy:Value->Value) {
		for (item in items)
			target.items.push(copy(item));
		for (i => value in extra)
			target.extra.set(i, copy(value));
	}
}

/** The JS typer uses ordinary arrays and leaves a static blit call on
	the abstract implementation. */
private function data(v:Value):Array<Value>
	return switch v {
		case VVector(a): a.items;
		case VArray(a, _): a;
		default: throw new Unsupported("Expected vector data");
	}

function invoke(vm:MacroTypedExprInterp, name:String, args:Array<Value>):Value {
	switch args {
		case [VInt(n)] if (name == "_new" || name == "new"):
			final values = [];
			MacroInterpCollections.resize(vm, values, n);
			return VVector(new MacroInterpVector(values));
		case [VNull] if (name == "fromData"):
			return VNull;
		case [v = VVector(_) | VArray(_, _)] if (name == "toData" || name == "fromData"):
			return v;
		case [src, VInt(start), dest, VInt(pos), VInt(len)] if (name == "blit"):
			final a = data(src);
			final b = data(dest);
			if (len < 0 || start < 0 || pos < 0 || start > a.length - len || pos > b.length - len)
				throw ThrowSignal(VString("Invalid blit"));
			vm.spend(len);
			final buffer = a.slice(start, start + len);
			for (i in 0...len)
				b[pos + i] = buffer[i];
			return VNull;
		default:
	}
	final a = data(args[0]);
	return switch args {
		case [_] if (name == "length" || name == "get_length"): VInt(a.length);
		case [VVector(v), VInt(i)] if (name == "get"): v.get(i);
		case [VArray(_, _), VInt(i)] if (name == "get"): a[i] ?? VNull;
		case [VVector(v), VInt(i), value] if (name == "set"): v.set(i, value);
		case [VArray(_, _), VInt(i), value] if (name == "set"): vm.write(Index(a, i), value);
		case [_] if (name == "copy" || name == "fromArrayCopy"):
			vm.spend(a.length);
			VVector(new MacroInterpVector(a.copy()));
		case [_] if (name == "toArray"):
			vm.spend(a.length);
			arrayValue(a.copy());
		case [_, sep] if (name == "join"): MacroInterpCollections.array(vm, a, "join", [sep]);
		case [_, fn] if (name == "map"):
			vm.spend(a.length);
			VVector(new MacroInterpVector([for (i in 0...a.length) vm.call(fn, [a[i]])]));
		case [_] if (name == "iterator"):
			final it = a.iterator();
			MacroInterpCollections.cursor(() -> it.hasNext(), () -> it.next());
		default: throw new Unsupported('Unsupported Vector.$name');
	}
}
