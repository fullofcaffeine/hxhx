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
		case VKeyMap(m): VClass(m.kind);
		default: VNull;
	}
}

private function inherits(current:Null<MacroInterpClass>, name:String):Bool {
	while (current != null) {
		if (name == current.name)
			return true;
		current = current.base;
	}
	return false;
}

function compatible(v:Value, t:Value):Bool {
	return switch [v, t] {
		case [VMacroError(_), VClass("haxe.Exception")]: true;
		case [VEnum(n, _, _, _), VEnumType(name)]: n == name;
		case [VInstance(cls, _), VClass(name)]: inherits(cls, name);
		case [VInt(_), VClass("Int" | "Float")] | [VFloat(_), VClass("Float")] | [VBool(_), VClass("Bool")]: true;
		case [VFloat(f), VClass("Int")]: f >= -2147483648. && f <= 2147483647. && f == Std.int(f);
		case [_, VClass(_)]: MacroInterpOps.equal(classOf(v), t);
		default: false;
	}
}

/** Once an integral float passes the Int check, integer-only operations
	must see the same representation as an integer literal. */
function normalize(value:Value, target:Value):Value {
	return switch [value, target] {
		case [VFloat(f), VClass("Int")]: VInt(Std.int(f));
		default: value;
	}
}

function typeLabel(t:Value):String {
	return switch t {
		case VClass(n) | VEnumType(n): n;
		default: throw new Unsupported("Invalid target type");
	}
}

private function catchType(t:Type):Type {
	for (_ in 0...80) {
		switch t {
			case TType(alias, _):
				t = alias.get().type;
			case TAbstract(a, [inner]) if (typeName(a.get()) == "Null"):
				t = inner;
			default:
				return t;
		}
	}
	throw new Unsupported("Cyclic catch type");
}

/** A missing match is host null. VNull is an ordinary thrown value.
	Exception handlers inspect the wrapper itself. Only payload handlers
	may unwrap it, so an exception nested inside cannot match a subclass. */
function catchValue(vm:MacroTypedExprInterp, t:Type, thrown:Value):Null<Value> {
	t = catchType(t);
	switch t {
		case TDynamic(_):
			return thrown;
		case TInst(c, _):
			final name = typeName(c.get());
			if (compatible(thrown, VClass(name)))
				return thrown;
			if (name == "haxe.Exception" || (name == "haxe.ValueException" && !compatible(thrown, VClass("haxe.Exception"))))
				return MacroInterpExceptions.box(vm, thrown);
			final cls = vm.program.find(name);
			if (name == "haxe.macro.Error" || inherits(cls, "haxe.Exception"))
				return null;
			if (name != "String" && name != "Array" && cls == null)
				throw new Unsupported('Unsupported catch type $name');
		default:
	}
	final value = MacroInterpExceptions.payload(vm, thrown);
	final matches = switch t {
		case TEnum(owner, _): compatible(value, VEnumType(typeName(owner.get())));
		case TInst(c, _): compatible(value, VClass(typeName(c.get())));
		case TAbstract(a, _):
			final target = typeValue(TAbstract(a));
			return compatible(value, target) ? normalize(value, target) : null;
		case TAnonymous(_): value.match(VObject(_));
		case TFun(_, _): value.match(VClosure(_, _, _) | VBuiltin(_, _) | VNative(_, _) | VBoundMethod(_, _, _));
		default: throw new Unsupported("Unsupported catch type " + t.getName());
	}
	return matches ? value : null;
}
