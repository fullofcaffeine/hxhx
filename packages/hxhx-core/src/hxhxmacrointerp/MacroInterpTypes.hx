package hxhxmacrointerp;

import haxe.macro.Type;
import haxe.ds.StringMap;
import hxhxmacrointerp.MacroInterpProgram.typeName;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Follow aliases while the loader can still read their declaration handles.
	The bound also covers recursive lazy and monomorphic references. */
function isRest(t:Type):Bool {
	for (_ in 0...80)
		switch t {
			case TType(def, _):
				t = def.get().type;
			case TMono(ref):
				t = ref.get();
				if (t == null)
					return false;
			case TLazy(force):
				t = force();
			case TAbstract(owner, [_]):
				return typeName(owner.get()) == "haxe.Rest";
			default:
				return false;
		}
	throw new Unsupported("Cyclic rest type");
}

private function catchAbstract(name:String):Bool
	return switch name {
		case "Int" | "Float" | "Bool" | "Class" | "Enum": true;
		default: false;
	}

/** EnumValue supports a runtime predicate but cannot select a catch handler. */
private function runtimeAbstract(name:String):Bool
	return name == "EnumValue" || catchAbstract(name);

/** Interface tests use the nominal links supplied by the typer. */
function typeValue(m:ModuleType):Value {
	return switch m {
		case TClassDecl(c): VClass(typeName(c.get()));
		case TEnumDecl(e): VEnumType(typeName(e.get()));
		case TAbstract(a) if (runtimeAbstract(typeName(a.get()))): VClass(typeName(a.get()));
		default: throw new Unsupported("Unsupported runtime type " + m.getName());
	}
}

function classOf(v:Value):Value {
	return switch v {
		case VInstance(cls, _, _, _): VClass(cls.name);
		case VMacroError(_): VClass("haxe.macro.Error");
		case VString(_): VClass("String");
		case VArray(_, _) | VRest(_, _): VClass("Array");
		case VList(_): VClass("haxe.ds.List");
		case VVector(_): VClass("eval.Vector");
		case VStack(_): VClass("haxe.ds.GenericStack");
		case VCell(_, _): VClass("haxe.ds.GenericCell");
		case VTree(_): VClass("haxe.ds.BalancedTree");
		case VSerializer(_): VClass("haxe.Serializer");
		case VUnserializer(_): VClass("haxe.Unserializer");
		case VInput(i): VClass(i.stringInput ? "haxe.io.StringInput" : "haxe.io.BytesInput");
		case VInt64(_): VClass("haxe._Int64.___Int64");
		case VDate(_, _): VClass("Date");
		case VXmlError(_): VClass("haxe.xml.XmlParserException");
		case VXml(_): VClass("Xml");
		case VCrc32(_): VClass("haxe.crypto.Crc32");
		case VAdler32(_): VClass("haxe.crypto.Adler32");
		case VOutput(out): VClass(out.buffer ? "haxe.io.BytesBuffer" : "haxe.io.BytesOutput");
		case VEof(_): VClass("haxe.io.Eof");
		case VBytes(_, _): VClass("haxe.io.Bytes");
		case VEReg(_): VClass("EReg");
		case VPrinter(_, _): VClass("haxe.macro.Printer");
		case VStringBuf(_, _): VClass("StringBuf");
		case VIntMap(_, _): VClass("haxe.ds.IntMap");
		case VStringMap(_, _): VClass("haxe.ds.StringMap");
		case VKeyMap(m): VClass(m.kind);
		default: VNull;
	}
}

private function inherits(current:Null<MacroInterpClass>, name:String):Bool {
	while (current != null) {
		if (name == current.name || current.implementsType(name))
			return true;
		current = current.base;
	}
	return false;
}

function compatible(v:Value, t:Value):Bool {
	return switch [v, t] {
		case [VKeyMap(m), VClass("haxe.ds.BalancedTree")]: m.kind == EnumKeys;
		case [VInput(_), VClass("haxe.io.Input" | "haxe.io.BytesInput")]: true;
		case [VOutput(out), VClass("haxe.io.Output")]: !out.buffer;
		case [VMacroError(_), VClass("haxe.Exception")]: true;
		// The typer drops the Constraints module from the runtime interface name.
		case [
			VStringMap(_, _) | VIntMap(_, _) | VKeyMap(_) | VTree(_),
			VClass("haxe.IMap" | "haxe.Constraints.IMap")
		]: true;
		case [VEnum(_, _, _, _, _), VClass("EnumValue")] | [VClass(_), VClass("Class")] | [VEnumType(_), VClass("Enum")]: true;
		case [VEnum(n, _, _, _, _), VEnumType(name)]: n == name;
		case [VInstance(cls, _, _, _), VClass(name)]: inherits(cls, name);
		case [VInt(_), VClass("Int" | "Float")] | [VFloat(_), VClass("Float")] | [VBool(_), VClass("Bool")]: true;
		case [VFloat(f), VClass("Int")]: f >= -2147483648. && f <= 2147483647. && f == Std.int(f);
		case [_, VClass(_)]: MacroInterpOps.equal(classOf(v), t);
		default: false;
	}
}

/** Typed conversions and their JS lowering share eval's catchable error
	and preserve null even though it fails the runtime type predicate. */
function checked(value:Value, target:Value):Value {
	if (!value.match(VNull) && !compatible(value, target)) {
		final action = TCast(null, null).getName().substr(1).toLowerCase();
		throw MacroInterpControl.ThrowSignal(VString('Class $action error'));
	}
	return normalize(value, target);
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
	throw new Unsupported("Cyclic type parameter");
}

/** Substitute declaration parameters before following the underlying type of
	an alias or abstract. Handles for the same parameter can differ by reference. */
function applyParams(type:Type, params:Array<TypeParameter>, args:Array<Type>):Type {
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
			throw new Unsupported("Cyclic type parameter");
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

/** Catch filters use the erased type, including a top type underneath an
	abstract. Core abstracts retain their nominal predicate. Resolve the same
	chain while loading and executing, before and after the handle scope closes. */
function catchType(t:Type, depth:Int = 0):Type {
	for (i in depth...80) {
		switch t {
			case TLazy(force):
				t = force();
			case TMono(ref):
				t = ref.get() ?? throw new Unsupported("Unresolved catch type");
			case TType(alias, args):
				final def = alias.get();
				if (def.params.length != args.length)
					throw new Unsupported("Incorrect catch alias arity");
				t = applyParams(def.type, def.params, args);
			case TAbstract(a, [inner]) if (typeName(a.get()) == "Null"):
				t = inner;
			case TAbstract(a, args) if (!runtimeAbstract(typeName(a.get()))):
				final owner = a.get();
				final name = typeName(owner);
				if (owner.meta == null || owner.meta.has(":coreType") || owner.meta.has(":multiType") || owner.params.length != args.length)
					throw new Unsupported('Unsupported catch type $name');
				t = applyParams(owner.type, owner.params, args);
			case TAbstract(a, _) if (!catchAbstract(typeName(a.get()))):
				throw new Unsupported("Unsupported catch type " + typeName(a.get()));
			case TInst(c, _) if (c.get().kind.match(KTypeParameter(_))):
				// A parameter's path can coincide with a real exception class.
				throw new Unsupported("Unsupported catch type parameter " + c.get().name);
			case TInst(_, args) | TEnum(_, args) | TAbstract(_, args):
				for (arg in args)
					if (!catchType(arg, i + 1).match(TDynamic(null)))
						throw new Unsupported("Unsupported catch type parameter");
				return t;
			case TDynamic(_):
				return t;
			default:
				throw new Unsupported("Unsupported catch type " + t.getName());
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
			if (cls == null && !MacroInterpReflection.isBuiltin(name))
				throw new Unsupported('Unsupported catch type $name');
		default:
	}
	final value = MacroInterpExceptions.payload(vm, thrown);
	final matches = switch t {
		case TEnum(owner, _): compatible(value, VEnumType(typeName(owner.get())));
		case TInst(c, _): compatible(value, VClass(typeName(c.get())));
		case TAbstract(a, _): compatible(value, typeValue(TAbstract(a)));
		default: throw new Unsupported("Unsupported catch type " + t.getName());
	}
	return matches ? value : null;
}
