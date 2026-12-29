package hxhxmacrointerp;

import haxe.ds.StringMap;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** JSON crosses directly between text and the closed set of VM values.
	Invalid input is catchable by the macro. Resource limits are not. */
function invoke(vm:VM, name:String, args:Array<Value>):Value {
	return switch args {
		case [VString(source)] if (name == "parse"):
			vm.spend(source.length);
			new JsonReader(source).parse();
		case [v] | [v, VNull] | [v, VNull, VNull] if (name == "stringify"):
			VString(new JsonWriter(vm, null).write(v));
		case [v, VNull, VString(space)] if (name == "stringify"):
			VString(new JsonWriter(vm, space).write(v));
		case _ if (name == "stringify"): throw new Unsupported("Json.stringify expects a null replacer and optional string indentation");
		default: throw new Unsupported('Invalid Json.$name call');
	}
}

private function checkDepth(depth:Int) {
	if (depth > 96)
		throw new Unsupported("Cyclic or deeply nested JSON");
}

private class JsonReader {
	final s:String;
	var i = 0;

	public function new(s:String)
		this.s = s;

	public function parse():Value {
		final v = value(0);
		space();
		if (i != s.length)
			invalid();
		return v;
	}

	function invalid() {
		throw ThrowSignal(VString('Invalid char ${s.charCodeAt(i)} at position $i'));
	}

	function space() {
		while (i < s.length && " \n\r\t".indexOf(s.charAt(i)) >= 0)
			i++;
	}

	function take(c:String):Bool {
		if (s.charAt(i) != c)
			return false;
		i++;
		return true;
	}

	function value(depth:Int):Value {
		checkDepth(depth);
		space();
		if (take("[")) {
			final items = [];
			space();
			if (!take("]")) {
				do {
					items.push(value(depth + 1));
					space();
				} while (take(","));
				if (!take("]"))
					invalid();
			}
			return arrayValue(items);
		}
		if (take("{")) {
			final fields = new StringMap<Value>();
			space();
			if (!take("}")) {
				do {
					space();
					if (!take('"'))
						invalid();
					final key = string();
					space();
					if (!take(":"))
						invalid();
					fields.set(key, value(depth + 1));
					space();
				} while (take(","));
				if (!take("}"))
					invalid();
			}
			return objectValue(fields);
		}
		if (take('"'))
			return VString(string());
		if (s.charAt(i) == "-" || digit())
			return number();
		for (literal in ["true", "false", "null"])
			if (s.substr(i, literal.length) == literal) {
				i += literal.length;
				return literal == "null" ? VNull : VBool(literal == "true");
			}
		invalid();
		return VNull;
	}

	function digit():Bool {
		final c = s.charAt(i);
		return c >= "0" && c <= "9";
	}

	function number():Value {
		final start = i;
		function bad() {
			throw ThrowSignal(VString('Invalid number at position $start: ${s.substring(start, i)}'));
		}
		var nonzero = false;
		function digits() {
			if (!digit())
				bad();
			while (digit()) {
				if (s.charAt(i) != "0")
					nonzero = true;
				i++;
			}
		}
		take("-");
		if (take("0")) {
			if (digit()) {
				i++;
				bad();
			}
		} else
			digits();
		final fraction = take(".");
		if (fraction)
			digits();
		if (take("e") || take("E")) {
			// Eval requires a nonzero mantissa before an exponent.
			if (!nonzero)
				bad();
			if (!take("-"))
				take("+");
			digits();
		}
		final n = Std.parseFloat(s.substring(start, i));
		return !fraction && n >= -2147483648.0 && n <= 2147483647.0 && n == Std.int(n) ? VInt(Std.int(n)) : VFloat(n);
	}

	function hexUnit():Int {
		var u = 0;
		for (_ in 0...4) {
			final d = "0123456789abcdef".indexOf(s.charAt(i).toLowerCase());
			if (i >= s.length || d < 0)
				invalid();
			u = (u << 4) | d;
			i++;
		}
		return u;
	}

	/** Combine escaped UTF-16 pairs before writing a scalar on eval. */
	function unicode(out:StringBuf) {
		var u = hexUnit();
		if (u >= 0xD800 && u <= 0xDBFF && s.substr(i, 2) == "\\u") {
			i += 2;
			final low = hexUnit();
			if (low >= 0xDC00 && low <= 0xDFFF)
				u = 0x10000 + ((u - 0xD800) << 10) + low - 0xDC00;
			else
				u = 0xFFFD; // Eval consumes the whole malformed pair.
		}
		if (u >= 0xD800 && u <= 0xDFFF)
			u = 0xFFFD;
		#if utf16
		if (u >= 0x10000) {
			out.addChar(0xD800 + ((u - 0x10000) >> 10));
			u = 0xDC00 + (u & 1023);
		}
		#end
		out.addChar(u);
	}

	function string():String {
		final out = new StringBuf();
		var start = i;
		while (i < s.length) {
			final c = s.charAt(i++);
			if (c != '"' && c != "\\")
				continue;
			out.add(s.substring(start, i - 1));
			if (c == '"')
				return out.toString();
			final esc = s.charAt(i++);
			switch esc {
				case '"', "\\", "/":
					out.add(esc);
				case "b":
					out.addChar(8);
				case "f":
					out.addChar(12);
				case "n":
					out.add("\n");
				case "r":
					out.add("\r");
				case "t":
					out.add("\t");
				case "u":
					unicode(out);
				default:
					throw ThrowSignal(VString('Invalid escape sequence \\$esc at position ${i - 1}'));
			}
			start = i;
		}
		throw ThrowSignal(VString("Unclosed string"));
	}
}

/** Field enumeration order varies by host. Use sorted keys for stable
	text across eval and JavaScript, including nested objects. */
private class JsonWriter {
	final vm:VM;
	final space:Null<String>;
	final out = new StringBuf();

	public function new(vm:VM, space:Null<String>) {
		this.vm = vm;
		this.space = space;
	}

	public function write(v:Value):String {
		emit(v, 0);
		return out.toString();
	}

	function quote(s:String) {
		vm.spend(s.length);
		out.add('"');
		for (i in 0...s.length) {
			final c = s.charAt(i);
			out.add(switch c {
				case '"', "\\": "\\" + c;
				case "\n": "\\n";
				case "\r": "\\r";
				case "\t": "\\t";
				case "\x08": "\\b";
				case "\x0c": "\\f";
				default: c;
			});
		}
		out.add('"');
	}

	function indent(depth:Int) {
		if (space != null) {
			out.add("\n");
			for (_ in 0...depth) {
				vm.spend(space.length);
				out.add(space);
			}
		}
	}

	function emit(v:Value, depth:Int) {
		checkDepth(depth);
		vm.spend(1);
		switch v {
			case VNull | VBool(_) | VInt(_):
				out.add(MacroInterpOps.render(v));
			case VEnum(_, _, index, _, _):
				out.add(index);
			case VDate(t, _):
				quote(MacroInterpDate.formatLocal(t));
			case VInt64({high: hi, low: lo}):
				emit(objectValue(["high" => VInt(hi), "low" => VInt(lo)]), depth);
			case VFloat(n):
				out.add(Math.isFinite(n) ? MacroInterpFloat.decimal(n, vm) : "null");
			case VString(s):
				quote(s);
			case VClosure(_, _, _, _) | VBoundMethod(_, _, _, _) | VNative(_, _) | VBuiltin(_, _):
				quote("<fun>");
			case VArray(items, _) | VRest(items, _):
				out.add("[");
				for (i => child in items) {
					if (i > 0)
						out.add(",");
					indent(depth + 1);
					emit(child, depth + 1);
				}
				if (items.length > 0)
					indent(depth);
				out.add("]");
			case VObject(fields, _) | VStringMap(fields, _):
				final keys = [
					for (k in MacroInterpSerializer.fieldNames(vm, fields))
						if (!switch (fields.get(k).getName()) {
								case "VClosure" | "VBoundMethod" | "VNative" | "VBuiltin": true;
								default: false;
							}) k
				];
				out.add("{");
				for (i => key in keys) {
					if (i > 0)
						out.add(",");
					indent(depth + 1);
					quote(key);
					out.add(space == null ? ":" : ": ");
					emit(fields.get(key), depth + 1);
				}
				if (keys.length > 0)
					indent(depth);
				out.add("}");
			default:
				throw new Unsupported("Cannot stringify " + v.getName());
		}
	}
}
