package hxhxmacrointerp;

import Type.ValueType;
import haxe.iterators.StringIteratorUnicode;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpTypes;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Eval orders strings by Unicode scalar, including across the surrogate
	range on UTF-16 hosts. Charge only the prefix we actually inspect. */
private function compareText(vm:VM, left:String, right:String):Int {
	final a = new StringIteratorUnicode(left);
	final b = new StringIteratorUnicode(right);
	while (a.hasNext() && b.hasNext()) {
		vm.spend(1);
		final x = a.next();
		final y = b.next();
		if (x != y)
			return x < y ? -1 : 1;
	}
	return a.hasNext() ? 1 : b.hasNext() ? -1 : 0;
}

/** This is eval's three-valued result, not a total ordering. Unordered
	pairs (including NaN) return -1 in either direction. Enum indices order
	different tags, but a tie still requires equality, never payload ordering. */
function compare(vm:VM, args:Array<Value>):Value {
	if (args.length != 2 || args[0] == null || args[1] == null)
		throw new Unsupported("Comparison requires two operands");
	final a = args[0];
	final b = args[1];
	final result = switch [a, b] {
		case [VUnsupportedField(reason), _] | [_, VUnsupportedField(reason)]: throw new Unsupported(reason);
		case [VString(x), VString(y)]: compareText(vm, x, y);
		case [VInt(_) | VFloat(_), VInt(_) | VFloat(_)]:
			final x = number(a);
			final y = number(b);
			x == y ? 0 : x > y ? 1 : -1;
		case [VBool(true), VBool(false)]: 1;
		case [VEnum(_, _, i, _, _), VEnum(_, _, j, _, _)] if (i > j): 1;
		// Unlike ordinary equality, reflection recognizes repeated bindings.
		case [VBoundMethod(x, owner, fn, _), VBoundMethod(y, other, method, _)]: owner == other && fn == method && equal(x, y) ? 0 : -1;
		// Two opaque callbacks may wrap the same bound receiver. Their
		// display names alone cannot establish or disprove that identity.
		case [VBuiltin(x, f), VBuiltin(y, g)]:
			x != y ? -1 : f == g ? 0 : throw new Unsupported("Opaque callback identity is unavailable");
		case [VNative(x, f), VNative(y, g)]:
			x != y ? -1 : f == g ? 0 : throw new Unsupported("Opaque callback identity is unavailable");
		default: equal(a, b) ? 0 : -1;
	}
	return VInt(result);
}

/** Constant object arguments use the same storage and delayed errors as
	direct field reads. Never consult host properties or invoke a getter. */
function field(vm:VM, args:Array<Value>):Value {
	return switch args {
		case [VNull, VNull | VString(_)]: VNull;
		case [_, VNull]: throw ThrowSignal(VString("Null Access"));
		case [VBool(_) | VInt(_) | VFloat(_), VString(_)]: VNull;
		case [receiver = VObject(_, _) | VInstance(_, _, _, _), VString(name)]:
			MacroInterpAccess.read(vm, Field(receiver, name));
		default: throw new Unsupported("Expected a record and a field name");
	}
}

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
			v.match(VNull) ? VNull : VString(typeLabel(v));
		case ["resolveClass", VString(path)]:
			if (program.find(path) != null || isBuiltin(path)) VClass(path) else if (program.findEnum(path) != null) VEnumType(path) else VNull;
		case ["resolveEnum", VString(path)]: program.findEnum(path) == null ? VNull : VEnumType(path);
		case ["createInstance", VClass(path)]:
			switch args[1] {
				case VArray(params, _): program.construct(vm, path, params);
				default: throw new Unsupported("Expected constructor arguments");
			}
		case ["createEmptyInstance", VClass(path)]:
			final cls = program.find(path) ?? throw new Unsupported('Missing class $path');
			cls.empty(vm);
		case ["getClassFields" | "getInstanceFields", VClass(path)] if (args.length == 1):
			final statics = name == "getClassFields";
			final cls = program.find(path);
			final fields = cls == null ? builtinFields(path, statics) : cls.names(statics);
			vm.spend(fields.length);
			MacroInterpSerializer.sortFieldNames(vm, fields);
			arrayValue([for (field in fields) VString(field)]);
		case ["getInstanceFields", VEnumType(path)]: throw new Unsupported('Missing instance prototype for enum $path');
		case ["getClassFields" | "getInstanceFields", _] if (args.length == 1): VNull;
		case ["enumEq", _]: VBool(MacroInterpStdlib.enumEq(vm, v, args[1]));
		case ["enumIndex", VEnum(_, _, index, _, _)]: VInt(index);
		case ["enumConstructor", VEnum(_, ctor, _, _, _)]: VString(ctor);
		case ["enumParameters", VEnum(_, _, _, params, _)]:
			vm.spend(params.length);
			arrayValue(params.copy());
		case ["getEnum", VEnum(path, _, _, _, _)]: VEnumType(path);
		case ["getEnum", _]: VNull;
		case [
			"allEnums" | "getEnumConstructs" | "createEnum" | "createEnumIndex",
			VEnumType(path)
		]:
			enumOperation(vm, name, path, args);
		default: throw new Unsupported('Unsupported Type.$name');
	}
}

/** Eval exposes a runtime prototype for these VM primitives. Its fields
	differ from the externs (for example, only strings expose length here).
	Describing a field never grants permission to call a host method. */
private function builtinFields(path:String, statics:Bool):Array<String> {
	return switch path {
		case "Int" | "Bool" | "Float": [];
		case "String": statics ? ["fromCharCode"] : [
				"cca",
				"charAt",
				"charCodeAt",
				"indexOf",
				"lastIndexOf",
				"length",
				"split",
				"substr",
				"substring",
				"toLowerCase",
				"toString",
				"toUpperCase"
			];
		case "Array": statics ? [] : [
				"concat",
				"contains",
				"copy",
				"filter",
				"indexOf",
				"insert",
				"iterator",
				"join",
				"keyValueIterator",
				"lastIndexOf",
				"map",
				"pop",
				"push",
				"remove",
				"resize",
				"reverse",
				"shift",
				"slice",
				"sort",
				"splice",
				"toString",
				"unshift"
			];
		case "Date": statics ? ["fromString", "fromTime", "now"] : [
				"getDate",
				"getDay",
				"getFullYear",
				"getHours",
				"getMinutes",
				"getMonth",
				"getSeconds",
				"getTime",
				"getTimezoneOffset",
				"getUTCDate",
				"getUTCDay",
				"getUTCFullYear",
				"getUTCHours",
				"getUTCMinutes",
				"getUTCMonth",
				"getUTCSeconds",
				"toString"
			];
		case "haxe.io.Bytes": statics ? ["alloc", "fastGet", "ofData", "ofHex", "ofString"] : [
				"blit",
				"compare",
				"fill",
				"get",
				"getData",
				"getDouble",
				"getFloat",
				"getInt32",
				"getInt64",
				"getString",
				"getUInt16",
				"set",
				"setDouble",
				"setFloat",
				"setInt32",
				"setInt64",
				"setUInt16",
				"sub",
				"toHex",
				"toString"
			];
		case "haxe.ds.StringMap": statics ? [] : [
				"clear",
				"copy",
				"exists",
				"get",
				"iterator",
				"keyValueIterator",
				"keys",
				"remove",
				"set",
				"toString"
			];
		default: throw new Unsupported('Missing class $path');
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
		case VClosure(_, _, _, _) | VBoundMethod(_, _, _, _) | VBuiltin(_, _) | VNative(_, _): TFunction;
		case VEnum(path, _, _, _, _):
			args.push(VEnumType(path));
			TEnum(null);
		default: switch classOf(v) {
				case c = VClass(_):
					args.push(c);
					TClass(null);
				default: TObject;
			}
	}
	return enumInstance(Type.getEnumName(ValueType), tag.getName(), tag.getIndex(), args);
}

/** Reflective creation in eval keeps exactly the supplied parameter vector,
	including an empty one. An omitted vector is valid only for constants. */
private function enumOperation(vm:VM, name:String, path:String, args:Array<Value>):Value {
	final en = vm.program.findEnum(path) ?? throw new Unsupported('Missing enum $path');
	if (name == "allEnums" || name == "getEnumConstructs") {
		vm.spend(en.names.length);
		if (name == "getEnumConstructs")
			return arrayValue(en.names.map(s -> VString(s)));
		return arrayValue([
			for (n in en.names) {
				final f = en.constructs[n];
				if (!f.type.match(TFun(_, _))) enumInstance(path, n, f.index, []);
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
		case VArray(a, _):
			vm.spend(a.length);
			a.copy();
		default: throw new Unsupported("Expected enum parameters");
	}
	final field = ctor == null ? null : en.constructs[ctor];
	if ((field == null || !field.type.match(TFun(_, _))) && params != null && params.length > 0)
		throw ThrowSignal(VString("Unexpected value VArray(" + render(arrayValue(params), vm) + "), expected array"));
	if (field == null || (params == null && field.type.match(TFun(_, _))))
		throw ThrowSignal(VString("Null Access"));
	return enumInstance(path, field.name, field.index, params ?? []);
}
