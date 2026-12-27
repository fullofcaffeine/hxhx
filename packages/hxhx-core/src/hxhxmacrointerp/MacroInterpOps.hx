package hxhxmacrointerp;

import haxe.Int32;
import haxe.macro.Expr.Binop;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** The host only formats scalar payloads. Never stringify the interpreter's enum wrappers. */
function render(value:Value):String {
	return switch value {
		case VNull: "null";
		case VString(s): s;
		case VBool(b): Std.string(b);
		case VInt(i): Std.string(i);
		case VFloat(f): Std.string(f);
		case VArray(a): "[" + a.map(render).join(",") + "]";
		case VEnum(_, name, _, args): args.length == 0 ? name : name + "(" + args.map(render).join(",") + ")";
		default: throw new Unsupported("Cannot format " + value.getName());
	}
}

function boolean(v:Value):Bool {
	return switch v {
		case VBool(b): b;
		default: throw new Unsupported("Expected Bool");
	}
}

function integer(v:Value):Int {
	return switch v {
		case VInt(i): i;
		default: throw new Unsupported("Expected Int");
	}
}

function number(v:Value):Float {
	return switch v {
		case VInt(i): i;
		case VFloat(f): f;
		default: throw new Unsupported("Expected number");
	}
}

/** Scalars compare by payload. Reference values retain identity, except for
	argument-free enum constructors which denote a single value per enum. */
function equal(a:Value, b:Value):Bool {
	return switch [a, b] {
		case [VInt(_) | VFloat(_), VInt(_) | VFloat(_)]: number(a) == number(b);
		case [VString(x), VString(y)]: x == y;
		case [VBool(x), VBool(y)]: x == y;
		case [VEnum(t, _, i, []), VEnum(u, _, j, [])]: t == u && i == j;
		default: a == b;
	}
}

/** Unary Float negation preserves the sign change at zero. Integer negation
	wraps even at the minimum signed value. */
function negate(value:Value):Value {
	return switch value {
		case VInt(i): VInt(-(i : Int32));
		case VFloat(f): VFloat(-f);
		default: throw new Unsupported("Expected number");
	}
}

/** Int32 arithmetic preserves the low bits even for large products on JS.
	Bitwise operations already produce signed words except for the logical
	right shift, whose result must be reinterpreted as signed at shift zero. */
function binary(op:Binop, a:Value, b:Value):Value {
	return switch [op, a, b] {
		case [OpAdd, VString(_), _] | [OpAdd, _, VString(_)]: VString(render(a) + render(b));
		case [OpAdd, VNull, _] | [OpAdd, _, VNull]:
			throw MacroInterpControl.ThrowSignal(VString("Invalid operation: " + render(a) + " + " + render(b)));
		case [OpAdd, VInt(x), VInt(y)]: VInt((x : Int32) + y);
		case [OpSub, VInt(x), VInt(y)]: VInt((x : Int32) - y);
		case [OpMult, VInt(x), VInt(y)]: VInt((x : Int32) * y);
		case [OpMod, VInt(x), VInt(y)]: VInt(x % y);
		case [OpAdd, _, _]: VFloat(number(a) + number(b));
		case [OpSub, _, _]: VFloat(number(a) - number(b));
		case [OpMult, _, _]: VFloat(number(a) * number(b));
		case [OpDiv, _, _]: VFloat(number(a) / number(b));
		case [OpMod, _, _]: VFloat(number(a) % number(b));
		case [OpAnd, VInt(x), VInt(y)]: VInt(x & y);
		case [OpOr, VInt(x), VInt(y)]: VInt(x | y);
		case [OpXor, VInt(x), VInt(y)]: VInt(x ^ y);
		case [OpShl, VInt(x), VInt(y)]: VInt(x << y);
		case [OpShr, VInt(x), VInt(y)]: VInt(x >> y);
		case [OpUShr, VInt(x), VInt(y)]: VInt((x >>> y) | 0);
		case [OpEq, _, _]: VBool(equal(a, b));
		case [OpNotEq, _, _]: VBool(!equal(a, b));
		case [OpLt, VString(x), VString(y)]: VBool(x < y);
		case [OpLte, VString(x), VString(y)]: VBool(x <= y);
		case [OpGt, VString(x), VString(y)]: VBool(x > y);
		case [OpGte, VString(x), VString(y)]: VBool(x >= y);
		case [OpLt, _, _]: VBool(number(a) < number(b));
		case [OpLte, _, _]: VBool(number(a) <= number(b));
		case [OpGt, _, _]: VBool(number(a) > number(b));
		case [OpGte, _, _]: VBool(number(a) >= number(b));
		default: throw new Unsupported("Unsupported binary operator " + op.getName());
	}
}
