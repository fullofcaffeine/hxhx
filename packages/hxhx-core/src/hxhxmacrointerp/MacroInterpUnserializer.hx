package hxhxmacrointerp;

import haxe.ds.StringMap;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Decode only in the current program's namespace. Add shells before
	reading their contents so references can close cycles. Counts are
	checked before expansion and every produced item consumes VM budget. */
class MacroInterpUnserializer {
	public final source:String;

	var pos = 0;
	final strings:Array<String> = [];
	final cache:Array<Value> = [];

	public function new(source:String)
		this.source = source;

	public static function create(args:Array<Value>):MacroInterpUnserializer
		return switch args {
			case [VString(s)]: new MacroInterpUnserializer(s);
			default: throw new Unsupported("Expected serialized text");
		}

	public function copyInto(target:MacroInterpUnserializer, copy:Value->Value) {
		target.pos = pos;
		for (s in strings)
			target.strings.push(s);
		for (v in cache)
			target.cache.push(copy(v));
	}

	function take(c:String):Bool {
		if (source.charAt(pos) != c)
			return false;
		pos++;
		return true;
	}

	function integer(vm:VM):Int {
		final negative = take("-");
		var n = 0.0;
		while (pos < source.length) {
			final d = source.charCodeAt(pos) - 48;
			if (d < 0 || d > 9)
				break;
			vm.spend(1);
			pos++;
			n = n * 10 + d;
			if (n > (negative ? 2147483648.0 : 2147483647.0))
				throw ThrowSignal(VString("Invalid integer"));
		}
		return Std.int(negative ? -n : n);
	}

	function block(vm:VM, bytes:Bool = false):String {
		final len = integer(vm);
		if (!take(":") || len < 0 || len > source.length - pos)
			throw ThrowSignal(VString(bytes ? "Invalid bytes length" : "Invalid string length"));
		vm.spend(len);
		final start = pos;
		pos += len;
		return source.substr(start, len);
	}

	function remember(v:Value):Value {
		cache.push(v);
		return v;
	}

	/** A short timestamp can be followed by negative integers at both
		separator offsets. Only a four-digit year starts a calendar value. */
	function calendarDate():Bool {
		if (source.charAt(pos + 4) != "-" || source.charAt(pos + 7) != "-")
			return false;
		for (i in 0...4) {
			final digit = source.charCodeAt(pos + i);
			if (digit < "0".code || digit > "9".code)
				return false;
		}
		return true;
	}

	public function read(vm:VM, depth:Int = 0):Value {
		vm.spend(1);
		if (depth > 80)
			throw new Unsupported("Deeply nested serialized data");
		function child()
			return read(vm, depth + 1);
		function text():String
			return switch child() {
				case VString(s): s;
				default: throw ThrowSignal(VString("Invalid object key"));
			}
		final tag = source.charAt(pos++);
		return switch tag {
			case "n": VNull;
			case "f" | "t": VBool(tag == "t");
			case "z": VInt(0);
			case "i": VInt(integer(vm));
			case "k": VFloat(Math.NaN);
			case "m": VFloat(Math.NEGATIVE_INFINITY);
			case "p": VFloat(Math.POSITIVE_INFINITY);
			case "v" if (calendarDate()):
				final date = MacroInterpDate.parse(source.substr(pos, 19));
				vm.spend(19);
				pos += 19;
				remember(date);
			case "d" | "v":
				final start = pos;
				while (pos < source.length && "0123456789.eE+-".indexOf(source.charAt(pos)) >= 0) {
					vm.spend(1);
					pos++;
				}
				final f = MacroInterpStdlib.parseFloat(vm, source.substring(start, pos));
				tag == "v" ? remember(MacroInterpDate.fromTime(f)) : VFloat(f);
			case "y":
				final encoded = block(vm);
				final s = try StringTools.urlDecode(encoded) catch (signal:MacroInterpControl) {
					throw signal;
				} catch (e:haxe.Exception)
					throw ThrowSignal(VString(e.message));
				strings.push(s);
				VString(s);
			case "A":
				final path = text();
				if (vm.program.find(path) == null && !MacroInterpReflection.isBuiltin(path))
					throw ThrowSignal(VString("Class not found " + path));
				VClass(path);
			case "B":
				final path = text();
				if (vm.program.findEnum(path) == null)
					throw ThrowSignal(VString("Enum not found " + path));
				VEnumType(path);
			case "s":
				final raw = block(vm, true);
				final alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789%:";
				for (i in 0...raw.length) {
					if (alphabet.indexOf(raw.charAt(i)) >= 0)
						continue;
					// Eval reports the failed bit operation for the offending sextet.
					final operation = switch i % 4 {
						case 0: "null << 2";
						case 1: "null >> 4";
						case 2: "null >> 2";
						default: (alphabet.indexOf(raw.charAt(i - 1)) << 6) + " | null";
					}
					throw ThrowSignal(VString("Invalid operation: " + operation));
				}
				final data = StringTools.replace(StringTools.replace(raw, "%", "+"), ":", "/");
				try remember(bytesValue(haxe.crypto.Base64.decode(data, false))) catch (e:String) throw ThrowSignal(VString(e));
			case "R":
				final i = integer(vm);
				if (i < 0 || i >= strings.length)
					throw ThrowSignal(VString("Invalid string reference"));
				VString(strings[i]);
			case "r":
				final i = integer(vm);
				if (i < 0 || i >= cache.length)
					throw ThrowSignal(VString("Invalid reference"));
				cache[i];
			case "a":
				final a = [];
				final result = remember(arrayValue(a));
				while (!take("h")) {
					if (take("u")) {
						final n = integer(vm);
						if (n < 1)
							throw ThrowSignal(VString("Invalid null count"));
						vm.spend(n);
						for (_ in 0...n)
							a.push(VNull);
					} else
						a.push(child());
				}
				result;
			case "l":
				final list = new MacroInterpList();
				final result = remember(VList(list));
				while (!take("h"))
					list.add(child());
				result;
			case "o" | "c" | "b":
				final fields = new StringMap<Value>();
				final v = if (tag == "c") {
					final path = text();
					if (path == "haxe._Int64.___Int64") {
						final slot = cache.length;
						remember(VNull);
						while (!take("g")) {
							final key = text();
							fields.set(key, child());
						}
						return switch [fields.get("high"), fields.get("low")] {
							case [VInt(hi), VInt(lo)]: cache[slot] = VInt64({high: hi, low: lo});
							default: throw ThrowSignal(VString("Invalid Int64"));
						}
					}
					final cls = vm.program.find(path) ?? throw ThrowSignal(VString("Class not found " + path));
					cls.empty(vm, fields);
				} else tag == "o" ? objectValue(fields) : stringMapValue(fields);
				remember(v);
				while (!take(tag == "b" ? "h" : "g")) {
					if (pos >= source.length && tag != "b")
						throw ThrowSignal(VString("Invalid object"));
					final key = text();
					fields.set(key, child());
				}
				v;
			case "q":
				final m = new MacroInterpIntMap();
				final result = remember(intMapValue(m));
				while (take(":")) {
					final k = integer(vm);
					m.set(k, child());
				}
				if (!take("h"))
					throw ThrowSignal(VString("Invalid IntMap format"));
				result;
			case "M":
				final m = new MacroInterpKeyMap(ObjectKeys);
				final result = remember(VKeyMap(m));
				while (!take("h")) {
					final key = child();
					m.call(vm, "set", [key, child()]);
				}
				result;
			case "j" | "w":
				final owner = text();
				final en = vm.program.findEnum(owner) ?? throw ThrowSignal(VString("Enum not found " + owner));
				final name = if (tag == "j") {
					if (!take(":"))
						throw ThrowSignal(VString("Invalid enum format"));
					final index = integer(vm);
					if (index < 0 || index >= en.names.length)
						throw ThrowSignal(VString("Unknown enum index " + owner + "@" + index));
					en.names[index];
				} else text();
				final field = name == null ? null : en.constructs.get(name);
				if (field == null || !take(":"))
					throw ThrowSignal(VString("Invalid enum constructor"));
				final count = integer(vm);
				if (count < 0 || count > source.length - pos)
					throw ThrowSignal(VString("Invalid enum format"));
				final arity = switch field.type {
					case TFun(params, _): params.length;
					default: 0;
				}
				if (count < arity)
					throw ThrowSignal(VString("Null Access"));
				final params = [for (_ in 0...count) child()];
				if (count > arity)
					throw ThrowSignal(VString("Unexpected value VArray(" + MacroInterpOps.render(arrayValue(params), vm) + "), expected array"));
				remember(enumInstance(owner, name, field.index, params));
			case "x": throw ThrowSignal(child());
			default: throw ThrowSignal(VString("Invalid char " + tag + " at position " + (pos - 1)));
		}
	}
}
