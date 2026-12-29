package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpEnv.MacroInterpCell;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpOps;

/** Resolve a write target once, before evaluating the right side of an assignment. */
enum MacroInterpAccess {
	Local(cell:MacroInterpCell);
	Byte(bytes:haxe.io.Bytes, index:Int);
	Index(items:Array<Value>, index:Int);
	RestIndex(items:Array<Value>, index:Int);
	VectorIndex(vector:MacroInterpVector, index:Int);
	MapIndex(map:Value, key:Value);
	Field(receiver:Value, name:String);
}

function prepend(head:Value, tail:Array<Value>):Array<Value> {
	final out:Array<Value> = [head];
	for (item in tail)
		out.push(item);
	return out;
}

function read(vm:MacroTypedExprInterp, target:MacroInterpAccess):Value {
	return switch target {
		case Local(cell): cell.value;
		case Byte(b, i): i < 0 || i >= b.length ? VNull : VInt(b.get(i));
		case Index(items, index) | RestIndex(items, index): items[index] ?? VNull;
		case VectorIndex(vector, index): vector.get(index);
		case MapIndex(map, key): MacroInterpCollections.container(vm, map, "get", [key]);
		case Field(VVector(vector), "length"): VInt(vector.items.length);
		case Field(receiver = VVector(_), name): VNative(name, (runtime, args) -> MacroInterpVector.invoke(runtime, name, prepend(receiver, args)));
		case Field(VStack(stack), "head"): stack.head;
		case Field(VStack(stack), name): VNative(name, (runtime, args) -> stack.invoke(runtime, name, args));
		case Field(VCell(fields, _), name): fields.get(name) ?? VNull;
		case Field(VTree(tree), name): VNative(name, (runtime, args) -> tree.invoke(runtime, name, args));
		case Field(VStringBuf(buf, _), "b"): VString(buf.toString());
		case Field(VSerializer(s), "useCache"): VBool(s.useCache);
		case Field(VSerializer(s), "useEnumIndex"): VBool(s.useEnumIndex);
		case Field(VSerializer(s), name): VNative(name, (runtime, args) -> s.invoke(runtime, name, args));
		case Field(VUnserializer(u), "unserialize"): VNative("unserialize", (runtime, args) -> u.read(runtime));
		case Field(VClass(cls), name):
			// A class passed as an argument need not have gone through TTypeExpr.
			vm.program.find(cls)?.initialize(vm);
			vm.program.lookup(cls, name);
		case Field(receiver = VInstance(cls, fields, _, _), name): fields.get(name) ?? cls.bind(receiver, name) ?? VNull;
		case Field(VSuper(receiver, base, _), name): base.bind(receiver, name) ?? throw new Unsupported('Missing super method $name');
		case Field(VList(list), "h"): list.head;
		case Field(VList(list), "length"): VInt(list.length);
		case Field(VList(list), name): VNative(name, (runtime, args) -> MacroInterpCollections.listMethod(runtime, list, name, args));
		case Field(VXmlError(e), name): MacroInterpXml.errorField(e, name);
		case Field(VXml(x), name): MacroInterpXml.field(vm, x, name);
		case Field(VDate(t, _), name): VNative(name, (runtime, args) -> MacroInterpDate.method(t, name, args));
		case Field(VInt64(c), "high"): VInt(c.high);
		case Field(VInt64(c), "low"): VInt(c.low);
		case Field(v = VInt64(_), name): VNative(name, (runtime, args) -> MacroInterpInt64.invoke(runtime, name, prepend(v, args)));
		case Field(VCrc32(c), "crc"): VInt(@:privateAccess c.crc);
		case Field(v = VCrc32(_) | VAdler32(_), name): VNative(name, (runtime, args) -> MacroInterpChecksums.method(runtime, v, name, args));
		case Field(VInput(input), "position" | "pos"): VInt(input.position);
		case Field(VInput(input), "length" | "totlen"): VInt(input.length);
		case Field(VInput(input), "bigEndian"): VBool(input.bigEndian);
		case Field(VInput(input), name): VNative(name, (runtime, args) -> MacroInterpStreams.read(runtime, input, name, args));
		// BytesOutput.length can be lowered to a read on its buffer.
		case Field(receiver = VOutput(out), "b") if (!out.buffer): receiver;
		case Field(VOutput(out), "length" | "pos"): VInt(out.data.length);
		case Field(VOutput(out), "bigEndian") if (!out.buffer): VBool(out.data.bigEndian);
		case Field(VOutput(out), name): VNative(name, (runtime, args) -> MacroInterpStreams.write(runtime, out, name, args));
		case Field(VEof(_), "toString"): VBuiltin("toString", _ -> VString("Eof"));
		case Field(VBytes(b, _), "length"): VInt(b.length);
		case Field(receiver = VBytes(_, _), name): VNative(name, (runtime, args) -> MacroInterpBinary.method(runtime, receiver, name, args));
		case Field(receiver = VEReg(r), name): VNative(name, (runtime, args) -> MacroInterpRegex.method(runtime, receiver, r, name, args));
		case Field(VPrinter(tab, _), name): VNative(name, (runtime, args) -> MacroInterpPrinter.print(runtime, tab, name, args));
		case Field(VStringBuf(buf, _), "length"): VInt(buf.length);
		case Field(receiver = VStringBuf(_, _) | VIntMap(_, _) | VStringMap(_, _) | VKeyMap(_), name):
			VNative(name, (runtime, args) -> MacroInterpCollections.container(runtime, receiver, name, args));
		case Field(VObject(fields, _), name): switch fields.get(name) {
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
					case VArray(items, _): runtime.spend(items.length);
					default:
				}
				return value;
			});
		case Field(VRef(ref), "toString"): VBuiltin("Ref.toString", _ -> VString(ref.toString()));
		case Field(VMeta(access), name): VNative(name, (runtime, args) -> MacroInterpTypeApi.metadata(runtime, access, name, args));
		// The JS typer maps over the constructor names for Type.getEnumConstructs.
		case Field(VEnumType(path), "__constructs__"):
			final en = vm.program.findEnum(path) ?? throw new Unsupported('Missing enum $path');
			vm.spend(en.names.length);
			arrayValue([for (n in en.names) objectValue(["_hx_name" => VString(n)])]);
		// The JS typer can inline Type.enumIndex into this field read.
		case Field(VEnum(_, _, index, _, _), "_hx_index"): VInt(index);
		case Field(VMacroError(e), "pos"): e.position;
		case Field(VMacroError(e), "childErrors"): e.childErrors;
		case Field(receiver = VMacroError(_), name): MacroInterpExceptions.member(receiver, name);
		case Field(VArray(items, _) | VRest(items, _), "length"): VInt(items.length);
		case Field(VRest(items, _), name): VNative(name, (runtime, args) -> MacroInterpCollections.rest(runtime, items, name, args));
		case Field(VArray(items, _), name): VNative(name, (runtime, args) -> MacroInterpCollections.array(runtime, items, name, args));
		case Field(VString(s), "length"): VInt((s : UnicodeString).length);
		case Field(VString(s), name): stringMethod(s, name);
		case Field(_, name): throw new Unsupported('Cannot read field $name');
	}
}

/** Both missing and typer-padded arguments mean omission. Use the shorter host
	call in that case because JavaScript can coerce an explicit null to zero. */
function optionalInt(v:Null<Value>):Null<Int> {
	return v == null || v.match(VNull) ? null : integer(v);
}

/** Eval indexes strings by code point. Its negative lengths count back
	from the end, including when the starting index is positive. */
function substr(s:UnicodeString, start:Value, length:Null<Value>):Value {
	final pos = integer(start);
	final len = optionalInt(length);
	if (len == null)
		return VString(s.substr(pos));
	if (len >= 0) {
		final lenValue:Int = len;
		return VString(s.substr(pos, lenValue));
	}
	final from = pos < 0 ? s.length + pos : pos;
	final end = s.length + len;
	return VString(from >= end ? "" : s.substring(from < 0 ? 0 : from, end));
}

function charCode(s:UnicodeString, index:Value):Value {
	final code = s.charCodeAt(integer(index));
	return code == null ? VNull : VInt(code);
}

/** Each candidate starts a fresh match, including prefixes inside a failed
	match. Eval counts negative forward offsets from the end, except for an
	empty needle. Reverse offsets bound the start of the match inclusively. */
private function search(vm:MacroTypedExprInterp, s:UnicodeString, needle:String, offset:Null<Int>, reverse:Bool):Int {
	final length = s.length;
	var start:Int = offset != null ? offset : (reverse ? length : 0);
	if (needle == "")
		return start < 0 ? 0 : start > length ? length : start;
	if (!reverse && start < 0) {
		start += length;
		if (start < 0)
			start = 0;
	}
	if (start < 0 || (!reverse && start >= length))
		return -1;
	vm.spend(length);
	vm.spend((needle : UnicodeString).length);
	final pattern = [for (code in new haxe.iterators.StringIteratorUnicode(needle)) code];
	final last = length - pattern.length;
	final text = [for (code in new haxe.iterators.StringIteratorUnicode(s)) code];
	var i = reverse && start > last ? last : start;
	while (i >= 0 && i <= last) {
		var j = 0;
		while (j < pattern.length) {
			vm.spend(1);
			if (text[i + j] != pattern[j])
				break;
			j++;
		}
		if (j == pattern.length)
			return i;
		i += reverse ? -1 : 1;
	}
	return -1;
}

private function stringMethod(s:UnicodeString, name:String):Value {
	return switch name {
		case "toString": VBuiltin(name, _ -> VString(s));
		case "charAt": VBuiltin(name, a -> VString(s.charAt(integer(a[0]))));
		case "charCodeAt": VBuiltin(name, a -> charCode(s, a[0]));
		case "indexOf" | "lastIndexOf":
			VNative(name, (vm, a) -> VInt(search(vm, s, render(a[0], vm), optionalInt(a[1]), name == "lastIndexOf")));
		case "substr": VBuiltin(name, a -> substr(s, a[0], a[1]));
		case "substring": VBuiltin(name, a -> {
				final start = integer(a[0]);
				final end = optionalInt(a[1]);
				return VString(if (end == null) {
					s.substring(start);
				} else {
					final endValue:Int = end;
					s.substring(start, endValue);
				});
			});
		case "toUpperCase" | "toLowerCase": VNative(name, (vm, _) -> {
				// Eval performs simple case conversion without multi-character expansions.
				vm.spend(s.length);
				final result = new StringBuf();
				for (code in new haxe.iterators.StringIteratorUnicode(s)) {
					final c = String.fromCharCode(code);
					final mapped = name == "toUpperCase" ? c.toUpperCase() : c.toLowerCase();
					result.add(mapped.length == c.length ? mapped : c);
				}
				return VString(result.toString());
			});
		case "split": VNative(name, (vm, a) -> {
				vm.spend(s.length);
				final delimiter = render(a[0]);
				return delimiter == "" ? arrayValue([
					for (code in new haxe.iterators.StringIteratorUnicode(s))
						VString(String.fromCharCode(code))
				]) : arrayValue(s.split(delimiter).map(part -> VString(part)));
			});
		default: throw new Unsupported('Unsupported String.$name');
	}
}
