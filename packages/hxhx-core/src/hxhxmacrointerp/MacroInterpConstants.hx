package hxhxmacrointerp;

import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** ExprTools.getValue evaluates syntax without resolving identifiers or
	executing a program. Both binary operands are constants, even for boolean
	operators. Only the chosen conditional branch needs a value. */
function evaluate(vm:VM, e:Expr, depth:Int = 0):Value {
	vm.spend(1);
	if (depth > 80)
		throw new Unsupported("Constant expression depth exceeded");
	function child(x:Expr):Value
		return evaluate(vm, x, depth + 1);
	function unsupported():Value
		throw ThrowSignal(VString("Unsupported expression: " + Std.string(e)));
	return switch e.expr {
		case EConst(CInt(s, _)): MacroInterpStdlib.parseInt(vm, s);
		case EConst(CFloat(s, _)): VFloat(MacroInterpStdlib.parseFloat(vm, s));
		case EConst(CString(s, _)): VString(s);
		case EConst(CIdent("true")): VBool(true);
		case EConst(CIdent("false")): VBool(false);
		case EConst(CIdent("null")): VNull;
		case EParenthesis(x) | EMeta(_, x) | EUntyped(x): child(x);
		case EArrayDecl(xs): arrayValue([for (x in xs) child(x)]);
		case EObjectDecl(fields): objectValue([for (field in fields) field.field => child(field.expr)]);
		case EIf(_, _, null):
			throw ThrowSignal(VString("If statements only have a value if the else clause is defined"));
		case EIf(cond, yes, no) | ETernary(cond, yes, no):
			child(child(cond).match(VBool(true)) ? yes : no);
		case EUnop(op, false, x):
			final v = child(x);
			switch op {
				case OpNeg | OpNegBits if (!v.match(VInt(_) | VFloat(_))): throw ThrowSignal(VString("Invalid operation"));
				case OpNeg: negate(v);
				case OpNot: VBool(v.match(VBool(false) | VNull));
				case OpNegBits: binary(OpSub, negate(v), VInt(1), vm);
				default: unsupported();
			}
		case EBinop(op, left, right):
			final a = child(left);
			final b = child(right);
			switch op {
				case OpBoolAnd: VBool(a.match(VBool(true)) && b.match(VBool(true)));
				case OpBoolOr: VBool(a.match(VBool(true)) || b.match(VBool(true)));
				case OpMod if (b.match(VInt(0))): VFloat(Math.NaN);
				case OpAdd | OpSub | OpMult | OpDiv | OpMod | OpAnd | OpOr | OpXor | OpShl | OpShr | OpUShr | OpEq | OpNotEq | OpLt | OpLte | OpGt | OpGte:
					try binary(op, a, b, vm) catch (_:Unsupported) {
						final symbol = new haxe.macro.Printer().printBinop(op);
						throw ThrowSignal(VString("Invalid operation: " + render(a, vm) + " " + symbol + " " + render(b, vm)));
					}
				default: unsupported();
			}
		default: unsupported();
	}
}
