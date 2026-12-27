package hxhxmacrointerp;

import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpProgram.typeName;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Interfaces and user abstracts have no runtime representation in this registry.
	Reject them before a failed check can be mistaken for a normal mismatch. */
function typeValue(m:ModuleType):Value {
	return switch m {
		case TClassDecl(c) if (!c.get().isInterface): VClass(typeName(c.get()));
		case TEnumDecl(e): VEnumType(typeName(e.get()));
		case TAbstract(a) if (["Int", "Float", "Bool"].contains(typeName(a.get()))): VClass(typeName(a.get()));
		default: throw new Unsupported("Unsupported runtime type " + m.getName());
	}
}

function classOf(v:Value):Value {
	return switch v {
		case VInstance(cls, _): VClass(cls.name);
		case VMacroError(_): VClass("haxe.macro.Error");
		case VString(_): VClass("String");
		case VArray(_): VClass("Array");
		case VBytes(_): VClass("haxe.io.Bytes");
		case VEReg(_): VClass("EReg");
		case VStringBuf(_): VClass("StringBuf");
		case VIntMap(_): VClass("haxe.ds.IntMap");
		case VStringMap(_): VClass("haxe.ds.StringMap");
		default: VNull;
	}
}

function compatible(v:Value, t:Value):Bool {
	return switch [v, t] {
		case [VMacroError(_), VClass("haxe.Exception")]: true;
		case [VEnum(n, _, _, _), VEnumType(name)]: n == name;
		case [VInstance(cls, _), VClass(name)]:
			var current = cls;
			while (current != null) {
				if (name == current.name)
					return true;
				current = current.base;
			}
			false;
		case [VInt(_), VClass("Int" | "Float")] | [VFloat(_), VClass("Float")] | [VBool(_), VClass("Bool")]: true;
		case [VFloat(f), VClass("Int")]: f >= -2147483648. && f <= 2147483647. && f == Std.int(f);
		case [_, VClass(_)]: MacroInterpOps.equal(classOf(v), t);
		default: false;
	}
}

function typeLabel(t:Value):String {
	return switch t {
		case VClass(n) | VEnumType(n): n;
		default: throw new Unsupported("Invalid target type");
	}
}

/** Positioned macro errors already carry their exception identity. Other
	payloads require boxing for exception filters, so those filters must fail
	before binding a raw value or evaluating the handler. */
function matches(program:MacroInterpProgram, t:Type, value:Value):Bool {
	return switch t {
		case TDynamic(_): true;
		case TType(alias, _): matches(program, alias.get().type, value);
		case TEnum(owner, _): compatible(value, VEnumType(typeName(owner.get())));
		case TInst(c, _):
			final name = typeName(c.get());
			if (name == "haxe.macro.Error" || value.match(VMacroError(_)))
				return compatible(value, VClass(name));
			if (name != "String" && name != "Array" && program.find(name) == null)
				throw new Unsupported('Unsupported catch type $name');
			compatible(value, VClass(name));
		case TAbstract(a, _): compatible(value, typeValue(TAbstract(a)));
		case TAnonymous(_): value.match(VObject(_));
		case TFun(_, _): value.match(VClosure(_, _, _) | VBuiltin(_, _) | VNative(_, _) | VBoundMethod(_, _, _));
		default: throw new Unsupported("Unsupported catch type " + t.getName());
	}
}
