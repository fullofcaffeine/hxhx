package hxhxmacrointerp;

import haxe.Int32;
import haxe.macro.Expr.Binop;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Formatting a collection or running a user-defined toString is interpreted
	work. Bound recursion as well, since an array can contain itself. */
function render(value:Value, ?vm:MacroTypedExprInterp, depth:Int = 0):String {
	if (depth >= 32)
		return "...";
	function nested(v:Value) {
		if (vm != null)
			vm.spend(1);
		return render(v, vm, depth + 1);
	}
	return switch value {
		case VNull: "null";
		case VString(s): s;
		case VBool(b): Std.string(b);
		case VInt(i): Std.string(i);
		case VInt64(c): MacroInterpIntegerDivision.decimal(haxe.Int64.make(c.high, c.low));
		case VDate(t, _): MacroInterpDate.formatLocal(t);
		case VXmlError(e): MacroInterpXml.description(e);
		case VXml(x): MacroInterpXml.print(vm, x, false);
		case VCrc32(_): "haxe.crypto.Crc32";
		case VAdler32(a): a.toString();
		case VFloat(f): MacroInterpFloat.decimal(f, vm);
		case VMacroError(error): switch error.text {
				case VString(s): s;
				default: "null";
			}
		case VRef(ref): ref.toString();
		case VPosition({min: -1}): "#pos((unknown))";
		case VPosition({file: file, min: min, max: max}):
			// The portable host has offsets but no source line table. Use the
			// compiler's single-line display for a position without source text.
			final span = min == max ? 'character ${min + 1}' : 'characters ${min + 1}-${max + 1}';
			'#pos($file:1: $span)';
		case VClass(name): 'Class<$name>';
		case VEnumType(name): 'Enum<$name>';
		case VInstance(cls, _, _, _): final fn = cls.bind(value, "toString"); fn == null || vm == null ? cls.name : nested(vm.call(fn, []));
		case VStringBuf(buf, _): buf.toString();
		case VVector(vector): "[" + [for (item in vector.items) nested(item)].join(",") + "]";
		case VStack(s): s.format(nested);
		case VCell(_, _): "haxe.ds.GenericCell";
		case VTree(t): t.format(nested, vm);
		case VSerializer(s): s.toString();
		case VUnserializer(_): "haxe.Unserializer";
		case VEof(_): "Eof";
		case VInput(_) | VOutput(_): MacroInterpTypes.typeLabel(MacroInterpTypes.classOf(value));
		case VList(list): "{" + [for (v in list.toArray()) nested(v)].join(", ") + "}";
		case bytes = VBytes(_, _): MacroInterpBinary.wholeString(bytes, vm);
		case VEReg(r): MacroInterpRegex.describe(r);
		case VStringMap(_, _) | VIntMap(_, _) | VKeyMap(_) if (vm != null): nested(vm.call(MacroInterpAccess.read(vm, Field(value, "toString")), []));
		case VClosure(_, _, _, _) | VBoundMethod(_, _, _, _) | VBuiltin(_, _) | VNative(_, _): "#fun";
		case VArray(a, _) | VRest(a, _): "[" + [for (item in a) nested(item)].join(",") + "]";
		case VObject(fields, _):
			final names = MacroInterpSerializer.fieldNames(vm, fields);
			"{" + [for (k in names) k + ": " + nested(fields.get(k))].join(", ") + "}";
		case VEnum(_, name, _, args, _): args.length == 0 ? name : name + "(" + [for (arg in args) nested(arg)].join(",") + ")";
		default: throw new Unsupported("Cannot format " + value.getName());
	}
}

function isCallback(v:Value):Bool {
	return switch v {
		case VClosure(_, _, _, _) | VBoundMethod(_, _, _, _) | VNative(_, _) | VBuiltin(_, _): true;
		default: false;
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

/** Eval accepts an integral float as a character code or array index.
	Convert at the point of use so a catch binding keeps its original tag. */
function integerArgument(v:Value):Int {
	return switch v {
		case VFloat(f) if (MacroInterpTypes.compatible(v, VClass("Int"))): Std.int(f);
		default: integer(v);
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
		case [VNull, VNull]: true;
		case [VInt(_) | VFloat(_), VInt(_) | VFloat(_)]: number(a) == number(b);
		case [VClass(x), VClass(y)] | [VEnumType(x), VEnumType(y)] | [VString(x), VString(y)]: x == y;
		case [VBool(x), VBool(y)]: x == y;
		case [VInt64(x), VInt64(y)]: x == y;
		case [VXml(x), VXml(y)]: x == y;
		case [VXmlError(x), VXmlError(y)]: x == y;
		case [VCrc32(x), VCrc32(y)]: x == y;
		case [VAdler32(x), VAdler32(y)]: x == y;
		case [VPosition(x), VPosition(y)]: x == y;
		case [VMacroError(x), VMacroError(y)]: x == y;
		case [VRef(x), VRef(y)]: x == y;
		case [VMeta(x), VMeta(y)]: x == y;
		case [VEReg(x), VEReg(y)]: x == y;
		case [VList(x), VList(y)]: x == y;
		case [VVector(x), VVector(y)]: x == y;
		case [VStack(x), VStack(y)]: x == y;
		case [VTree(x), VTree(y)]: x == y;
		case [VSerializer(x), VSerializer(y)]: x == y;
		case [VUnserializer(x), VUnserializer(y)]: x == y;
		case [VInput(x), VInput(y)]: x == y;
		case [VOutput(x), VOutput(y)]: x == y;
		case [VEof(x), VEof(y)]: x == y;
		case [VKeyMap(x), VKeyMap(y)]: x == y;
		case [VDate(_, x), VDate(_, y)]: x == y;
		case [VArray(_, x) | VRest(_, x), VArray(_, y) | VRest(_, y)]: x == y;
		case [VInstance(_, _, x, _), VInstance(_, _, y, _)] | [VCell(_, x), VCell(_, y)] | [VObject(_, x), VObject(_, y)] |
			[VStringMap(_, x), VStringMap(_, y)]:
			x == y;
		case [VIntMap(_, x), VIntMap(_, y)]: x == y;
		case [VBytes(_, x), VBytes(_, y)]: x == y;
		case [VStringBuf(_, x), VStringBuf(_, y)]: x == y;
		case [VPrinter(_, x), VPrinter(_, y)]: x == y;
		case [VClosure(_, _, _, x), VClosure(_, _, _, y)]: x == y;
		case [VBoundMethod(_, _, _, x), VBoundMethod(_, _, _, y)] | [VSuper(_, _, x), VSuper(_, _, y)]: x == y;
		case [VBuiltin(x, f), VBuiltin(y, g)]: x == y && f == g;
		case [VNative(x, f), VNative(y, g)]: x == y && f == g;
		case [VEnum(t, _, i, xs, x), VEnum(u, _, j, ys, y)]: t == u && i == j && (x == y || (xs.length == 0 && ys.length == 0));
		case [VUnsupportedField(reason), _] | [_, VUnsupportedField(reason)]: throw new Unsupported(reason);
		default: false;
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
function binary(op:Binop, a:Value, b:Value, ?vm:MacroTypedExprInterp):Value {
	return switch [op, a, b] {
		// The macro frontend retains intervals. Loop consumers already
		// charge for each advance, including when a loop breaks early.
		case [OpInterval, VInt(start), VInt(end)]:
			final it = start...end;
			MacroInterpCollections.cursor(() -> it.hasNext(), () -> VInt(it.next()));
		case [OpAdd, VString(_), _] | [OpAdd, _, VString(_)]: VString(render(a, vm) + render(b, vm));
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
		// JS lowers integer conversion and the integral-number test to this operation.
		case [OpOr, VFloat(f), VInt(0)]: VInt(MacroInterpStdlib.word(f));
		case [OpOr, VInt(x), VInt(y)]: VInt(x | y);
		case [OpXor, VInt(x), VInt(y)]: VInt(x ^ y);
		case [OpShl, VInt(x), VInt(y)]: VInt(x << y);
		case [OpShl, VInt(_) | VFloat(_), VFloat(_)] | [OpShl, VFloat(_), VInt(_)]:
			throw MacroInterpControl.ThrowSignal(VString("Invalid operation: " + render(a) + " << " + render(b)));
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
