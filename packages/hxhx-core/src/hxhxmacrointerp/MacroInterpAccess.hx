package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpEnv.MacroInterpCell;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpOps;

/** Resolve a write target once, before evaluating the right side of an assignment. */
enum MacroInterpAccess {
	Local(cell:MacroInterpCell);
	Byte(bytes:haxe.io.Bytes, index:Int);
	Index(items:Array<Value>, index:Int);
	Field(receiver:Value, name:String);
}

function read(vm:MacroTypedExprInterp, target:MacroInterpAccess):Value {
	return switch target {
		case Local(cell): cell.value;
		case Byte(b, i): MacroInterpBinary.readByte(b, i);
		case Index(items, index): items[index] ?? VNull;
		case Field(VClass(cls), name): vm.program.lookup(cls, name);
		case Field(receiver = VInstance(cls, fields), name): fields.get(name) ?? cls.bind(receiver, name) ?? VNull;
		case Field(VSuper(receiver, base), name): base.bind(receiver, name) ?? throw new Unsupported('Missing super method $name');
		case Field(VBytes(b), "length"): VInt(b.length);
		case Field(VBytes(b), name): VNative(name, (runtime, args) -> MacroInterpBinary.method(runtime, b, name, args));
		case Field(receiver = VEReg(r), name): VNative(name, (runtime, args) -> MacroInterpRegex.method(runtime, receiver, r, name, args));
		case Field(VStringBuf(buf), "length"): VInt(buf.length);
		case Field(receiver = VStringBuf(_) | VIntMap(_) | VStringMap(_), name):
			VNative(name, (runtime, args) -> MacroInterpCollections.container(runtime, receiver, name, args));
		case Field(VObject(fields), name): switch fields.get(name) {
				case null: VNull;
				case VUnsupportedField(reason): throw new Unsupported(reason);
				case value: value;
			}
		case Field(VRef(ref), "get"):
			VNative("Ref.get", (runtime, args) -> {
				if (args.length != 0)
					throw new Unsupported("Ref.get takes no arguments");
				runtime.spend(1);
				final value = ref.get();
				switch value {
					case VArray(items): runtime.spend(items.length);
					default:
				}
				return value;
			});
		case Field(VRef(ref), "toString"): VBuiltin("Ref.toString", _ -> VString(ref.toString()));
		case Field(VMeta(access), name): VNative(name, (runtime, args) -> MacroInterpTypeApi.metadata(runtime, access, name, args));
		// The JS typer can inline Type.enumIndex into this field read.
		case Field(VEnum(_, _, index, _), "_hx_index"): VInt(index);
		case Field(VMacroError(e), "message"): VString(e.message);
		// The eval typer lowers the inherited message property to a getter.
		case Field(VMacroError(e), name = "get_message" | "toString"): VBuiltin(name, _ -> VString(e.message));
		case Field(VMacroError(e), "pos"): VPosition(e.pos.file, e.pos.min, e.pos.max);
		case Field(VArray(items), "length"): VInt(items.length);
		case Field(VArray(items), name): VNative(name, (runtime, args) -> MacroInterpCollections.array(runtime, items, name, args));
		case Field(VString(s), "length"): VInt(s.length);
		case Field(VString(s), name): stringMethod(s, name);
		case Field(_, name): throw new Unsupported('Cannot read field $name');
	}
}

/** Both missing and typer-padded arguments mean omission. Use the shorter host
	call in that case because JavaScript can coerce an explicit null to zero. */
function optionalInt(v:Null<Value>):Null<Int> {
	return v == null || v == VNull ? null : integer(v);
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
