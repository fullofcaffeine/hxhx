package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpEnv.MacroInterpCell;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpOps;

/** Resolve a write target once, before evaluating the right side of an assignment. */
enum MacroInterpAccess {
	Local(cell:MacroInterpCell);
	Index(items:Array<Value>, index:Int);
	Field(receiver:Value, name:String);
}

function read(target:MacroInterpAccess):Value {
	return switch target {
		case Local(cell): cell.value;
		case Index(items, index): items[index] ?? VNull;
		case Field(VObject(fields), name): fields.get(name) ?? VNull;
		case Field(VArray(items), "length"): VInt(items.length);
		case Field(VArray(items), name): arrayMethod(items, name);
		case Field(VString(s), "length"): VInt(s.length);
		case Field(VString(s), name): stringMethod(s, name);
		case Field(_, name): throw new Unsupported('Cannot read field $name');
	}
}

/** Both missing and typer-padded arguments mean omission. Use the shorter host
	call in that case because JavaScript can coerce an explicit null to zero. */
private function optionalInt(v:Null<Value>):Null<Int> {
	return v == null || v == VNull ? null : integer(v);
}

/** Bound methods retain the receiver even when stored in a local before the call. */
private function arrayMethod(items:Array<Value>, name:String):Value {
	return switch name {
		case "push": VBuiltin(name, a -> VInt(items.push(a[0])));
		case "pop": VBuiltin(name, _ -> items.pop() ?? VNull);
		case "join": VBuiltin(name, a -> VString(items.map(render).join(render(a[0]))));
		case "slice": VBuiltin(name, a -> {
				final start = integer(a[0]);
				final end = optionalInt(a[1]);
				return VArray(end == null ? items.slice(start) : items.slice(start, end));
			});
		default: throw new Unsupported('Unsupported Array.$name');
	}
}

/** The JavaScript typer can lower the bound method to a static helper. */
function substr(s:String, start:Value, length:Null<Value>):Value {
	final pos = integer(start);
	final len = optionalInt(length);
	return VString(len == null ? s.substr(pos) : s.substr(pos, len));
}

private function stringMethod(s:String, name:String):Value {
	return switch name {
		case "charAt": VBuiltin(name, a -> VString(s.charAt(integer(a[0]))));
		case "charCodeAt": VBuiltin(name, a -> {
				final code = s.charCodeAt(integer(a[0]));
				return code == null ? VNull : VInt(code);
			});
		case "indexOf": VBuiltin(name, a -> {
				final needle = render(a[0]);
				final start = optionalInt(a[1]);
				return VInt(start == null ? s.indexOf(needle) : s.indexOf(needle, start));
			});
		case "substr": VBuiltin(name, a -> substr(s, a[0], a[1]));
		case "substring": VBuiltin(name, a -> {
				final start = integer(a[0]);
				final end = optionalInt(a[1]);
				return VString(end == null ? s.substring(start) : s.substring(start, end));
			});
		case "toUpperCase": VBuiltin(name, _ -> VString(s.toUpperCase()));
		case "toLowerCase": VBuiltin(name, _ -> VString(s.toLowerCase()));
		case "split": VBuiltin(name, a -> VArray(s.split(render(a[0])).map(VString)));
		default: throw new Unsupported('Unsupported String.$name');
	}
}
