package hxhxmacrointerp;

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
		case VArray(a): a;
		default: throw new Unsupported("Expected vector data");
	}

function invoke(vm:MacroTypedExprInterp, name:String, args:Array<Value>):Value {
	switch [name, args] {
		case ["_new" | "new", [VInt(n)]]:
			final values = [];
			MacroInterpCollections.resize(vm, values, n);
			return VVector(new MacroInterpVector(values));
		case ["fromData", [VNull]]:
			return VNull;
		case ["toData" | "fromData", [v = VVector(_) | VArray(_)]]:
			return v;
		case ["blit", [src, VInt(start), dest, VInt(pos), VInt(len)]]:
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
	return switch [name, args] {
		case ["length" | "get_length", [_]]: VInt(a.length);
		case ["get", [VVector(v), VInt(i)]]: v.get(i);
		case ["get", [VArray(_), VInt(i)]]: a[i] ?? VNull;
		case ["set", [VVector(v), VInt(i), value]]: v.set(i, value);
		case ["set", [VArray(_), VInt(i), value]]: vm.write(Index(a, i), value);
		case ["copy" | "fromArrayCopy", [_]]:
			vm.spend(a.length);
			VVector(new MacroInterpVector(a.copy()));
		case ["toArray", [_]]:
			vm.spend(a.length);
			VArray(a.copy());
		case ["join", [_, sep]]: MacroInterpCollections.array(vm, a, "join", [sep]);
		case ["map", [_, fn]]:
			vm.spend(a.length);
			VVector(new MacroInterpVector([for (i in 0...a.length) vm.call(fn, [a[i]])]));
		case ["iterator", [_]]:
			final it = a.iterator();
			MacroInterpCollections.cursor(() -> it.hasNext(), () -> it.next());
		default: throw new Unsupported('Unsupported Vector.$name');
	}
}
