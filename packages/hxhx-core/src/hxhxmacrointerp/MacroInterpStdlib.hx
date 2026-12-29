package hxhxmacrointerp;

import haxe.io.Path;
import haxe.iterators.StringIteratorUnicode;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpTypes;

/** The typer selects the concrete storage factory. Only the single null
	backing argument denotes construction of a fresh map. */
private function mapConstructor(key:String, storage:String):Value {
	return VNative(key, (vm, args) -> switch args {
		case [VNull]: vm.program.construct(vm, storage, []);
		default: throw new Unsupported('Invalid $storage constructor');
	});
}

/** Static access binds only known host operations. Callback-taking operations
	receive the invoking evaluator, including its current step and depth limits. */
function lookup(owner:String, field:String):Value {
	final key = owner + "." + field;
	return switch key {
		case "haxe.ds._Map.Map_Impl_.toStringMap": mapConstructor(key, "haxe.ds.StringMap");
		case "haxe.ds._Map.Map_Impl_.toIntMap": mapConstructor(key, "haxe.ds.IntMap");
		case "haxe.ds._Map.Map_Impl_.toObjectMap": mapConstructor(key, "haxe.ds.ObjectMap");
		// The 4.3.7 factory name ends in MapMap.
		case "haxe.ds._Map.Map_Impl_.toEnumValueMapMap": mapConstructor(key, "haxe.ds.EnumValueMap");
		case "haxe.crypto.Base64.CHARS": VString(haxe.crypto.Base64.CHARS);
		case "haxe.crypto.Base64.URL_CHARS": VString(haxe.crypto.Base64.URL_CHARS);
		case "haxe.crypto.Base64.BYTES": bytesValue(haxe.io.Bytes.ofString(haxe.crypto.Base64.CHARS));
		case "haxe.crypto.Base64.URL_BYTES": bytesValue(haxe.io.Bytes.ofString(haxe.crypto.Base64.URL_CHARS));
		case "haxe.Serializer.run": VNative(key, (vm, a) -> new MacroInterpSerializer(vm.program).run(vm, a[0]));
		case "haxe.Unserializer.run": VNative(key, (vm, a) -> MacroInterpUnserializer.create(a).read(vm));
		case "String.fromCharCode": VBuiltin(key, a -> VString(String.fromCharCode(integerArgument(a[0]))));
		case "haxe.Exception.caught": VNative(key, (vm, a) -> MacroInterpExceptions.box(vm, a[0]));
		case "haxe.Exception.thrown": VNative(key, (vm, a) -> MacroInterpExceptions.thrown(vm, a[0]));
		case "EReg.escape": VNative(key, MacroInterpRegex.escapeString);
		case "haxe.format.JsonPrinter.print": VNative(key, (vm, a) -> MacroInterpJson.invoke(vm, "stringify", a));
		case "Math.PI": VFloat(Math.PI);
		// The eval constant has a low payload bit. Other NaNs retain their own bits.
		case "Math.NaN": VFloat(haxe.io.FPHelper.i64ToDouble(1, 0x7ff80000));
		case "Math.POSITIVE_INFINITY": VFloat(Math.POSITIVE_INFINITY);
		case "Math.NEGATIVE_INFINITY": VFloat(Math.NEGATIVE_INFINITY);
		default: switch owner {
				case "haxe._Rest.Rest_Impl_" | "haxe.Rest_Impl_"
					if (field == "of" || field == "get" || field == "get_length" || field == "append" || field == "prepend" || field == "iterator"
						|| field == "keyValueIterator" || field == "toArray" || field == "toString"):
					VNative(key, (vm, a) -> MacroInterpCollections.restStatic(vm, field, a));
				case path if (StringTools.startsWith(path, "sys.")): MacroInterpFileReads.lookup(path, field);
				case "Sys" if (field == "environment" || field == "getEnv"):
					VNative(key, (vm, a) -> MacroInterpMacroApi.invoke(vm, owner, field, a));
				case "js.Boot" | "js.Syntax": VNative(key, (vm, a) -> MacroInterpJsIntrinsics.invoke(vm, key, a));
				case "haxe.Resource": VNative(key, (vm, a) -> MacroInterpBinary.resource(vm, field, a));
				case "haxe.io.FPHelper": VBuiltin(key, a -> MacroInterpInt64.floating(field, a));
				case "haxe.Int64" | "haxe.Int64Helper" | "haxe._Int64.Int64_Impl_" | "haxe._Int64.___Int64":
					VNative(key, (vm, a) -> MacroInterpInt64.invoke(vm, field, a));
				case "haxe.Int32" | "haxe._Int32.Int32_Impl_": VBuiltin(key, a -> MacroInterpInt64.word(field, a));
				case "haxe.crypto.Crc32" | "haxe.crypto.Adler32" | "haxe.crypto.Sha1": VNative(key, (vm, a) -> MacroInterpChecksums.invoke(vm, key, a));
				case "Date" | "DateTools": VNative(key, (vm, a) -> MacroInterpDate.invoke(vm, field, a));
				case "Xml" | "haxe.xml.Parser" | "haxe.xml.Printer" | "_Xml.XmlType_Impl_": MacroInterpXml.lookup(owner, field);
				case "haxe.io.Path": VNative(key, (vm, a) -> path(vm, field, a));
				case "haxe.macro.Context" | "haxe.macro.Compiler" | "haxe.macro.PositionTools" | "haxe.macro.ExprTools" | "haxe.macro.TypeTools" |
					"haxe.macro.TypedExprTools" | "haxe.macro.MacroStringTools" | "haxe.macro.ComplexTypeTools":
					VNative(key, (vm, a) -> MacroInterpMacroApi.invoke(vm, owner, field, a));
				case "eval.Vector" | "haxe.ds.Vector" | "haxe.ds._Vector.Vector_Impl_": VNative(key, (vm, a) -> MacroInterpVector.invoke(vm, field, a));
				case "haxe.io.Bytes" | "haxe.crypto.Base64" | "haxe.crypto.Md5" | "haxe.crypto.Sha256": VNative(key,
						(vm, a) -> MacroInterpBinary.invoke(vm, key, a));
				case "haxe.Json": VNative(key, (vm, a) -> MacroInterpJson.invoke(vm, field, a));
				case "Lambda": VNative(key, (vm, a) -> MacroInterpCollections.lambda(vm, field, a));
				case "Math": VBuiltin(key, a -> math(field, a));
				case "StringTools": VNative(key, (vm, a) -> strings(vm, field, a));
				case "Type": VNative(key, (vm, a) -> MacroInterpReflection.invoke(vm, field, a));
				case "Reflect" if (field == "compare"): VNative(key, MacroInterpReflection.compare);
				case "Reflect" if (field == "field"): VNative(key, MacroInterpReflection.field);
				case "Std" | "HxOverrides": VNative(key, (vm, a) -> standard(vm, key, a));
				default: throw new Unsupported('Unregistered static $key');
			}
	}
}

/** These paths are compiler inputs, never filesystem operations. */
private function path(vm:VM, field:String, args:Array<Value>):Value {
	function text(v:Value):String {
		return switch v {
			case VString(s):
				vm.spend(s.length);
				s;
			default: throw new Unsupported("Expected a path string");
		}
	}
	return switch args {
		case [VArray(parts, _)] if (field == "join"):
			vm.spend(parts.length);
			VString(Path.join([for (part in parts) if (!part.match(VNull | VString(""))) text(part)]));
		case [p] if (field == "directory"): VString(Path.directory(text(p)));
		case [p] if (field == "withoutDirectory"): VString(Path.withoutDirectory(text(p)));
		case [p] if (field == "withoutExtension"): VString(Path.withoutExtension(text(p)));
		case [p] if (field == "extension"): VString(Path.extension(text(p)));
		case [p, ext] if (field == "withExtension"): VString(Path.withExtension(text(p), text(ext)));
		case [p] if (field == "addTrailingSlash"): VString(Path.addTrailingSlash(text(p)));
		case [p] if (field == "removeTrailingSlash" || field == "removeTrailingSlashes"): VString(Path.removeTrailingSlashes(text(p)));
		case [p] if (field == "normalize"): VString(Path.normalize(text(p)));
		case [p] if (field == "isAbsolute"): VBool(Path.isAbsolute(text(p)));
		default: throw new Unsupported('Unsupported Path.$field call');
	}
}

/** Decimal input is signed, while hexadecimal input can supply all 32 bits.
	Stop at the first non-digit and reject a sign or prefix without a digit. */
function parseInt(vm:VM, s:String):Value {
	vm.spend(s.length);
	final text = StringTools.ltrim(s);
	final negative = text.charAt(0) == "-";
	var i = negative || text.charAt(0) == "+" ? 1 : 0;
	final hex = text.substr(i, 2).toLowerCase() == "0x";
	if (hex)
		i += 2;
	final start = i;
	final limit = hex ? 4294967295.0 : negative ? 2147483648.0 : 2147483647.0;
	var n = 0.0;
	while (i < text.length) {
		final digit = "0123456789abcdef".indexOf(text.charAt(i).toLowerCase());
		if (digit < 0 || (!hex && digit >= 10))
			break;
		n = n * (hex ? 16 : 10) + digit;
		if (n > limit)
			return VNull;
		i++;
	}
	return i == start ? VNull : VInt(word(negative ? -n : n));
}

/** Eval rejects malformed numeric prefixes such as 1e even when the host
	would accept their leading digits. Validate the prefix before conversion. */
function parseFloat(vm:VM, input:String):Float {
	vm.spend(input.length);
	final s = StringTools.ltrim(input);
	var i = 0;
	function take(chars:String):Bool {
		if (i == s.length || chars.indexOf(s.charAt(i)) < 0)
			return false;
		i++;
		return true;
	}
	function digits() {
		final start = i;
		while (take("0123456789")) {}
		return i > start;
	}
	take("+-");
	var valid = digits();
	if (take("."))
		valid = digits() || valid;
	if (take("eE")) {
		take("+-");
		valid = digits() && valid;
	}
	return !valid || take("eE+-.") ? Math.NaN : Std.parseFloat(s.substring(0, i));
}

function word(n:Float):Int {
	if (!Math.isFinite(n))
		return n == Math.POSITIVE_INFINITY ? -1 : 0;
	final truncated = (n < 0 ? Math.fceil(n) : Math.ffloor(n)) % 4294967296.0;
	if (truncated > 2147483647.0)
		return Std.int(truncated - 4294967296.0);
	if (truncated < -2147483648.0)
		return Std.int(truncated + 4294967296.0);
	return Std.int(truncated);
}

private function standard(vm:VM, key:String, a:Array<Value>):Value {
	final v = a[0];
	return switch key {
		case "HxOverrides.substr": MacroInterpAccess.substr(render(v), a[1], a[2]);
		case "HxOverrides.cca": MacroInterpAccess.charCode(render(v), a[1]);
		case "HxOverrides.remove": switch v {
				case VArray(items, _): MacroInterpCollections.array(vm, items, "remove", [a[1]]);
				default: throw new Unsupported("Expected Array");
			}
		case "Std.string": VString(render(v, vm));
		case "Std.int": VInt(word(number(v)));
		case "Std.parseInt": v.match(VNull) ? VNull : parseInt(vm, render(v));
		case "Std.parseFloat": VFloat(parseFloat(vm, render(v)));
		case "Std.is" | "Std.isOfType": VBool(compatible(v, a[1]));
		case "Std.instance" | "Std.downcast": compatible(v, a[1]) ? v : VNull;
		default: throw new Unsupported('Unsupported $key');
	}
}

/** Enum maps descend into array arguments. Type.enumEq keeps array identity.
	Bound both traversals independently of the remaining instruction budget. */
function enumEq(vm:VM, x:Value, y:Value, arrayKeys:Bool = false, depth:Int = 0):Bool {
	if (depth >= 80)
		throw new MacroInterpStepLimitError("Exceeded enum comparison depth");
	vm.spend(1);
	function sameItems(a:Array<Value>, b:Array<Value>):Bool {
		if (a.length != b.length)
			return false;
		for (k in 0...a.length)
			if (!enumEq(vm, a[k], b[k], arrayKeys, depth + 1))
				return false;
		return true;
	}
	return switch [x, y] {
		case [VEnum(t, _, i, a, _), VEnum(u, _, j, b, _)]: t == u && i == j && sameItems(a, b);
		case [VArray(a, _), VArray(b, _)] if (arrayKeys): sameItems(a, b);
		default: equal(x, y);
	}
}

/** Eval repeats whole padding strings, including the final partial width. */
private function pad(vm:VM, s:UnicodeString, padding:UnicodeString, length:Int, left:Bool):Value {
	final size = s.length;
	if (padding == "" || length <= size)
		return VString(s);
	final width = padding.length;
	var missing = length - size;
	vm.spend(missing);
	final fill = new StringBuf();
	while (missing > 0) {
		fill.add(padding);
		missing -= width;
	}
	final text = fill.toString();
	return VString(left ? text + s : s + text);
}

/** An empty delimiter separates code points. Literal nonempty delimiters
	already split at complete matches on both hosts. Bound expansion before joining. */
private function replace(vm:VM, s:String, needle:String, sub:String):Value {
	final parts = needle == "" ? [for (code in new StringIteratorUnicode(s)) String.fromCharCode(code)] : s.split(needle);
	for (_ in 1...parts.length)
		vm.spend(sub.length);
	return VString(parts.join(sub));
}

private function strings(vm:VM, name:String, a:Array<Value>):Value {
	if (name == "hex") {
		final digits:Null<Int> = MacroInterpAccess.optionalInt(a[1]);
		if (digits != null && digits > 0)
			vm.spend(digits);
		return VString(digits == null ? StringTools.hex(integer(a[0])) : StringTools.hex(integer(a[0]), digits));
	}
	if (name == "isEof")
		return VBool(a[0].match(VNull) || (a[0].match(VFloat(_)) && Math.isNaN(number(a[0]))));
	final s = render(a[0]);
	return switch name {
		case "startsWith": VBool(StringTools.startsWith(s, render(a[1])));
		case "endsWith": VBool(StringTools.endsWith(s, render(a[1])));
		case "isSpace":
			final character:Value = MacroInterpAccess.charCode(s, a[1]);
			VBool(switch character {
				case VInt(code): code == 32 || (code >= 9 && code <= 13);
				default: false;
			});
		case "fastCodeAt": MacroInterpAccess.charCode(s, a[1]);
		default:
			vm.spend(s.length);
			switch name {
				case "htmlEscape": VString(StringTools.htmlEscape(s, a[1] == null || a[1].match(VNull) ? false : boolean(a[1])));
				case "htmlUnescape": VString(StringTools.htmlUnescape(s));
				case "urlEncode": VString(StringTools.urlEncode(s));
				case "urlDecode": VString(StringTools.urlDecode(s));
				case "lpad" | "rpad": pad(vm, s, render(a[1]), integer(a[2]), name == "lpad");
				case "contains": VBool(StringTools.contains(s, render(a[1])));
				case "trim": VString(StringTools.trim(s));
				case "ltrim": VString(StringTools.ltrim(s));
				case "rtrim": VString(StringTools.rtrim(s));
				case "replace": replace(vm, s, render(a[1]), render(a[2]));
				default: throw new Unsupported('Unsupported StringTools.$name');
			}
	}
}

/** Round ties toward positive infinity and discard the host's negative zero.
	At 2^52 every representable value is integral and adding 0.5 can change it. */
private function evalRound(f:Float):Float {
	if (!Math.isFinite(f) || Math.abs(f) >= 4503599627370496.0)
		return f;
	final r = Math.ffloor(f + 0.5);
	return r == 0 ? 0.0 : r;
}

private function math(name:String, a:Array<Value>):Value {
	final f = number(a[0]);
	return switch name {
		case "abs": VFloat(Math.abs(f));
		case "floor": VInt(word(Math.ffloor(f)));
		case "ceil": VInt(word(Math.fceil(f)));
		case "round": VInt(Math.isFinite(f) ? word(evalRound(f)) : 0);
		case "min": VFloat(Math.min(f, number(a[1])));
		case "max": VFloat(Math.max(f, number(a[1])));
		case "ffloor": VFloat(Math.ffloor(f));
		case "fceil": VFloat(Math.fceil(f));
		case "fround": VFloat(evalRound(f));
		case "sin": VFloat(Math.sin(f));
		case "cos": VFloat(Math.cos(f));
		case "tan": VFloat(Math.tan(f));
		case "asin": VFloat(Math.asin(f));
		case "acos": VFloat(Math.acos(f));
		case "atan": VFloat(Math.atan(f));
		case "atan2": VFloat(Math.atan2(f, number(a[1])));
		case "log": VFloat(Math.log(f));
		case "exp": VFloat(Math.exp(f));
		case "sqrt": VFloat(Math.sqrt(f));
		case "pow": VFloat(Math.pow(f, number(a[1])));
		case "isNaN": VBool(Math.isNaN(f));
		case "isFinite": VBool(Math.isFinite(f));
		default: throw new Unsupported('Unsupported Math.$name');
	}
}
