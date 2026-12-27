package hxhxmacrointerp;

import haxe.Int32;
import haxe.Int64;
import haxe.io.FPHelper;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Never retain the library's mutable Int64 temporary (notably FPHelper).
	Both words cross the VM boundary by value, even for inlined operators. */
function pack(x:Int64):Value
	return VInt64({high: x.high, low: x.low});

function unpack(v:Value):Int64
	return switch v {
		case VInt64(cell): Int64.make(cell.high, cell.low);
		case VInt(i): Int64.ofInt(i);
		default: throw new Unsupported("Expected Int64");
	}

/** Retain NaN payloads and signed zero when crossing the bit conversion boundary. */
function floating(name:String, args:Array<Value>):Value {
	return switch [name, args] {
		case ["i32ToFloat", [VInt(i)]]:
			VFloat(FPHelper.i32ToFloat(i));
		case ["floatToI32", [v]]:
			VInt(FPHelper.floatToI32(number(v)));
		case ["i64ToDouble", [VInt(l), VInt(h)]]:
			VFloat(FPHelper.i64ToDouble(l, h));
		case ["doubleToI64", [v]]:
			pack(FPHelper.doubleToI64(number(v)));
		default: throw new Unsupported('Invalid FPHelper.$name call');
	}
}

function invoke(vm:VM, name:String, args:Array<Value>):Value {
	try {
		switch [name, args] {
			case ["make", [VInt(h), VInt(l)]]:
				return VInt64({high: h | 0, low: l | 0});
			case [
				"preIncrement" | "postIncrement" | "preDecrement" | "postDecrement",
				[VInt64(cell)]
			]:
				final old = unpack(args[0]);
				final next = name == "preIncrement" || name == "postIncrement" ? old + 1 : old - 1;
				cell.high = next.high;
				cell.low = next.low;
				return name == "postIncrement" || name == "postDecrement" ? pack(old) : args[0];
			case ["is" | "isInt64", [x]]:
				return VBool(x.match(VInt64(_)));
			case ["parseString", [VString(s)]]:
				vm.spend(s.length);
				return pack(Int64.parseString(s));
			case ["fromFloat", [v]]:
				return pack(Int64.fromFloat(number(v)));
			default:
		}
		if (args.length != 1 && args.length != 2)
			throw new Unsupported("Expected one or two Int64 operands");
		final a = unpack(args[0]);
		if (args.length == 1)
			return switch name {
				case "copy" | "ofInt" | "_new": pack(a);
				case "toInt": VInt(Int64.toInt(a));
				case "toStr" | "toString": VString(Int64.toStr(a));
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
			case "div" | "divInt": pack(a / b);
			case "intDiv": pack(Int64.ofInt(Int64.toInt(a / b)));
			case "mod" | "modInt" | "intMod": pack(a % b);
			case "divMod":
				final result = Int64.divMod(a, b);
				VObject(["quotient" => pack(result.quotient), "modulus" => pack(result.modulus)]);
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
		case "toFloat": VFloat(a);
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
