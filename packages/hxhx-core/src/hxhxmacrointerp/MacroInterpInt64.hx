package hxhxmacrointerp;

import haxe.Int32;
import haxe.Int64;
import haxe.io.FPHelper;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpIntegerDivision;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Retain NaN payloads and signed zero when crossing the bit conversion boundary. */
function floating(name:String, args:Array<Value>):Value {
	return switch args {
		case [VInt(i)] if (name == "i32ToFloat"):
			VFloat(FPHelper.i32ToFloat(i));
		case [v] if (name == "floatToI32"):
			VInt(FPHelper.floatToI32(number(v)));
		case [VInt(l), VInt(h)] if (name == "i64ToDouble"):
			VFloat(FPHelper.i64ToDouble(l, h));
		case [v] if (name == "doubleToI64"):
			final bits = FPHelper.doubleToI64(number(v));
			VInt64({high: bits.high, low: bits.low});
		default: throw new Unsupported('Invalid FPHelper.$name call');
	}
}

function invoke(vm:VM, name:String, args:Array<Value>):Value {
	/** Copy both words so a later in-place operation cannot mutate an earlier result. */
	function pack(x:Int64):Value
		return VInt64({high: x.high, low: x.low});

	function unpack(v:Value):Int64
		return switch v {
			case VInt64(cell): Int64.make(cell.high, cell.low);
			case VInt(i): Int64.ofInt(i);
			default: throw new Unsupported("Expected Int64");
		}

	/** Eval trims the input, allows a leading minus and checks the sign after
		each decimal place. Accumulating signed terms also admits the minimum
		value, whose positive magnitude is not representable. */
	function parseInt64String(input:String):Int64 {
		final s = StringTools.trim(input);
		final negative = s.charAt(0) == "-";
		final start = negative ? 1 : 0;
		var value = Int64.ofInt(0);
		var place = Int64.ofInt(1);
		var i = s.length;
		while (i > start) {
			final digit = StringTools.fastCodeAt(s, --i) - "0".code;
			if (digit < 0 || digit > 9)
				throw "NumberFormatError";
			value += place * (negative ? -digit : digit);
			if (negative ? value > 0 : value < 0)
				throw negative ? "NumberFormatError: Underflow" : "NumberFormatError: Overflow";
			place *= 10;
		}
		return value;
	}

	/** Only integer magnitudes below 2^53 are convertible. Split the
		truncated magnitude into words before restoring its sign. */
	function fromFloat(f:Float):Int64 {
		if (!Math.isFinite(f))
			throw "Number is NaN or Infinite";
		if (Math.abs(f) >= 9007199254740992.0)
			throw f < 0 ? "Conversion underflow" : "Conversion overflow";
		final n = Math.ffloor(Math.abs(f));
		final low = n % 4294967296.0;
		final bits = Int64.make(Std.int(n / 4294967296.0), Std.int(low >= 2147483648.0 ? low - 4294967296.0 : low));
		return f < 0 ? -bits : bits;
	}
	try {
		switch args {
			case [VInt(h), VInt(l)] if (name == "make"):
				return VInt64({high: h | 0, low: l | 0});
			case [VInt64(cell)] if (name == "preIncrement" || name == "postIncrement" || name == "preDecrement" || name == "postDecrement"):
				final old = unpack(args[0]);
				final next = name == "preIncrement" || name == "postIncrement" ? old + 1 : old - 1;
				cell.high = next.high;
				cell.low = next.low;
				return name == "postIncrement" || name == "postDecrement" ? pack(old) : args[0];
			case [x] if (name == "is" || name == "isInt64"):
				return VBool(x.match(VInt64(_)));
			case [VString(s)] if (name == "parseString"):
				vm.spend(s.length);
				return pack(parseInt64String(s));
			case [v] if (name == "fromFloat"):
				return pack(fromFloat(number(v)));
			default:
		}
		if (args.length != 1 && args.length != 2)
			throw new Unsupported("Expected one or two Int64 operands");
		final a = unpack(args[0]);
		if (args.length == 1)
			return switch name {
				case "copy" | "ofInt" | "_new": pack(a);
				case "toInt": VInt(Int64.toInt(a));
				case "toStr" | "toString": VString(decimal(a));
				case "getHigh" | "get_high": VInt(a.high);
				case "getLow" | "get_low": VInt(a.low);
				case "isNeg": VBool(Int64.isNeg(a));
				case "isZero": VBool(Int64.isZero(a));
				case "neg": pack(-a);
				case "complement": pack(~a);
				default: throw new Unsupported('Unsupported Int64.$name');
			}
		final b = unpack(args[1]);
		return switch name {
			case "eq" | "eqInt": VBool(a == b);
			case "neq" | "neqInt": VBool(a != b);
			case "compare": VInt(Int64.compare(a, b));
			case "ucompare": VInt(Int64.ucompare(a, b));
			case "lt" | "ltInt" | "intLt": VBool(a < b);
			case "lte" | "lteInt" | "intLte": VBool(a <= b);
			case "gt" | "gtInt" | "intGt": VBool(a > b);
			case "gte" | "gteInt" | "intGte": VBool(a >= b);
			case "add" | "addInt": pack(a + b);
			case "sub" | "subInt" | "intSub": pack(a - b);
			case "mul" | "mulInt": pack(a * b);
			case "div" | "divInt": pack(divide(a, b).quotient);
			case "intDiv": pack(Int64.ofInt(Int64.toInt(divide(a, b).quotient)));
			case "mod" | "modInt" | "intMod": pack(divide(a, b).modulus);
			case "divMod":
				final result = divide(a, b);
				objectValue(["quotient" => pack(result.quotient), "modulus" => pack(result.modulus)]);
			case "and": pack(a & b);
			case "or": pack(a | b);
			case "xor": pack(a ^ b);
			case "shl": pack(a << b.low);
			case "shr": pack(a >> b.low);
			case "ushr": pack(a >>> b.low);
			default: throw new Unsupported('Unsupported Int64.$name');
		}
	} catch (s:String)
		throw MacroInterpControl.ThrowSignal(VString(s));
}

function word(name:String, args:Array<Value>):Value {
	final unary = switch name {
		case "ofInt" | "toInt" | "_new" | "clamp" | "toFloat" | "neg" | "negate" | "complement": true;
		default: false;
	}
	if (args.length != (unary ? 1 : 2))
		throw new Unsupported('Invalid Int32.$name call');
	final a:Int32 = integer(args[0]);
	final b:Int32 = args.length > 1 ? integer(args[1]) : 0;
	return switch name {
		case "ofInt" | "toInt" | "_new" | "clamp": VInt(a | 0);
		case "toFloat":
			final raw:Int = a;
			VFloat(raw + 0.0);
		case "ucompare": VInt(Int32.ucompare(a, b));
		case "add" | "addInt": VInt(a + b);
		case "sub" | "subInt" | "intSub": VInt(a - b);
		case "_mul" | "mul" | "mulInt": VInt(a * b);
		case "div" | "divInt" | "intDiv": VFloat(a / b);
		case "mod" | "modInt" | "intMod": VInt(a % b);
		case "neg" | "negate": VInt(-a);
		case "complement": VInt(~a);
		case "and" | "andInt": VInt(a & b);
		case "or" | "orInt": VInt(a | b);
		case "xor" | "xorInt": VInt(a ^ b);
		case "shl" | "shlInt" | "intShl": VInt(a << (b & 31));
		case "shr" | "shrInt" | "intShr": VInt(a >> (b & 31));
		case "ushr" | "ushrInt" | "intUshr": VInt((a >>> (b & 31)) | 0);
		default: throw new Unsupported('Unsupported Int32.$name');
	}
}
