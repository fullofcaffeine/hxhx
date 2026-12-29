package hxhxmacrointerp;

import Type.ValueType;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpTypes;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Class and enum operations resolve against the request's declarations.
	No name supplied by a macro can cause a lookup in the host runtime. */
function invoke(vm:VM, name:String, args:Array<Value>):Value {
	final program = vm.program;
	final v = args[0];
	return switch [name, v] {
		case ["typeof", _]: kind(v);
		case ["getClass", _]: classOf(v);
		case ["getSuperClass", VClass(path)]:
			final cls = program.find(path);
			if (cls != null)
				return cls.base == null ? VNull : VClass(cls.base.name);
			if (!isBuiltin(path))
				throw new Unsupported('Type.getSuperClass requires a registered class: $path');
			switch path {
				case "haxe.ds.EnumValueMap": VClass("haxe.ds.BalancedTree");
				case "haxe.macro.Error": VClass("haxe.Exception");
				case "haxe.io.StringInput": VClass("haxe.io.BytesInput");
				case "haxe.io.BytesInput": VClass("haxe.io.Input");
				case "haxe.io.BytesOutput": VClass("haxe.io.Output");
				default: VNull;
			}
		case ["getSuperClass", _]: VNull;
		case ["getClassName" | "getEnumName", _]:
			v == VNull ? VNull : VString(typeLabel(v));
		case ["resolveClass", VString(path)]:
			if (program.find(path) != null || isBuiltin(path)) VClass(path) else if (program.findEnum(path) != null) VEnumType(path) else VNull;
		case ["resolveEnum", VString(path)]: program.findEnum(path) == null ? VNull : VEnumType(path);
		case ["createInstance", VClass(path)]:
			switch args[1] {
				case VArray(params): program.construct(vm, path, params);
				default: throw new Unsupported("Expected constructor arguments");
			}
		case ["createEmptyInstance", VClass(path)]:
			final cls = program.find(path) ?? throw new Unsupported('Missing class $path');
			cls.empty(vm);
		case ["getClassFields" | "getInstanceFields", VClass(path)]:
			final cls = program.find(path) ?? throw new Unsupported('Missing class $path');
			final fields = cls.names(name == "getClassFields");
			vm.spend(fields.length);
			VArray(fields.map(s -> VString(s)));
		case ["enumEq", _]: VBool(MacroInterpStdlib.enumEq(vm, v, args[1]));
		case ["enumIndex", VEnum(_, _, index, _)]: VInt(index);
		case ["enumConstructor", VEnum(_, ctor, _, _)]: VString(ctor);
		case ["enumParameters", VEnum(_, _, _, params)]:
			vm.spend(params.length);
			VArray(params.copy());
		case ["getEnum", VEnum(path, _, _, _)]: VEnumType(path);
		case ["getEnum", _]: VNull;
		case [
			"allEnums" | "getEnumConstructs" | "createEnum" | "createEnumIndex",
			VEnumType(path)
		]:
			enumOperation(vm, name, path, args);
		default: throw new Unsupported('Unsupported Type.$name');
	}
}

function isBuiltin(path:String):Bool {
	return switch path {
		case "haxe.xml.XmlParserException" | "Date" | "DateTools" | "Xml" | "haxe._Int64.___Int64" | "haxe.io.StringInput" | "haxe.crypto.Adler32" |
			"haxe.crypto.Crc32" | "haxe.crypto.Sha1": true;
		case "haxe.io.Input" | "haxe.io.Output": true;
		case "haxe.crypto.Base64" | "haxe.ds.GenericStack" | "haxe.ds.GenericCell" | "haxe.ds.BalancedTree" | "haxe.Serializer" | "haxe.Unserializer" |
			"eval.Vector" | "haxe.ds.Vector" | "haxe.IMap" | "haxe.Constraints.IMap": true;
		case "Int" | "Bool" | "Float" | "String" | "Array" | "Class" | "Enum" | "Std" | "Type" | "Math" | "StringTools" | "Lambda" | "StringBuf" | "EReg" |
			"haxe.io.Bytes" | "haxe.io.BytesBuffer" | "haxe.io.BytesInput" | "haxe.io.BytesOutput" | "haxe.io.Eof" | "haxe.ds.List" | "haxe.ds.StringMap" |
			"haxe.ds.IntMap" | "haxe.ds.ObjectMap" | "haxe.ds.EnumValueMap" | "haxe.macro.Printer" | "haxe.macro.Error": true;
		default: false;
	}
}

/** Eval distinguishes integral floats from integers here even though both
	can pass the Int predicate. Use the linked ValueType tags and VM payloads. */
private function kind(v:Value):Value {
	final args:Array<Value> = [];
	final tag:ValueType = switch v {
		case VNull: TNull;
		case VInt(_): TInt;
		case VFloat(_): TFloat;
		case VBool(_): TBool;
		case VClosure(_, _, _) | VBoundMethod(_, _, _) | VBuiltin(_, _) | VNative(_, _): TFunction;
		case VEnum(path, _, _, _):
			args.push(VEnumType(path));
			TEnum(null);
		default: switch classOf(v) {
				case c = VClass(_):
					args.push(c);
					TClass(null);
				default: TObject;
			}
	}
	return VEnum(Type.getEnumName(ValueType), tag.getName(), tag.getIndex(), args);
}

/** Reflective creation in eval keeps exactly the supplied parameter vector,
	including an empty one. An omitted vector is valid only for constants. */
private function enumOperation(vm:VM, name:String, path:String, args:Array<Value>):Value {
	final en = vm.program.findEnum(path) ?? throw new Unsupported('Missing enum $path');
	if (name == "allEnums" || name == "getEnumConstructs") {
		vm.spend(en.names.length);
		if (name == "getEnumConstructs")
			return VArray(en.names.map(s -> VString(s)));
		return VArray([
			for (n in en.names) {
				final f = en.constructs[n];
				if (!f.type.match(TFun(_, _))) VEnum(path, n, f.index, []);
			}
		]);
	}
	final ctor = switch [name, args[1]] {
		case ["createEnum", VString(n)]: n;
		case ["createEnumIndex", VInt(i)]: en.names[i];
		default: throw new Unsupported("Expected enum constructor or index");
	}
	final params = switch (args[2] ?? VNull) {
		case VNull: null;
		case VArray(a):
			vm.spend(a.length);
			a.copy();
		default: throw new Unsupported("Expected enum parameters");
	}
	final field = ctor == null ? null : en.constructs[ctor];
	if ((field == null || !field.type.match(TFun(_, _))) && params != null && params.length > 0)
		throw ThrowSignal(VString("Unexpected value VArray(" + render(VArray(params), vm) + "), expected array"));
	if (field == null || (params == null && field.type.match(TFun(_, _))))
		throw ThrowSignal(VString("Null Access"));
	return VEnum(path, field.name, field.index, params ?? []);
}
