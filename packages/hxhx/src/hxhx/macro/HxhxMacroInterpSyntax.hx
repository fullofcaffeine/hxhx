package hxhx.macro;

import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrohost.MacroTypeWire;

/** Reconstruct source syntax in the current call, while type annotations and
	declarations still have live handles. Match the plugin's MacroTypedExprToExpr
	conventions without linking its replacement haxe.macro standard library. */
class HxhxMacroInterpSyntax {
	final wire:MacroTypeWire;

	public function new(wire:MacroTypeWire)
		this.wire = wire;

	function annotation(t:Type):Null<ComplexType>
		return switch t {
			case TMono(r) if (r.get() == null): null;
			default: wire.toComplexType(t);
		}

	static function declaration(m:ModuleType):BaseType
		return switch m {
			case TClassDecl(c): c.get();
			case TEnumDecl(e): e.get();
			case TTypeDecl(d): d.get();
			case TAbstract(a): a.get();
		}

	/** Secondary declarations need their module path, except for private
		names in the current module and the built-in StdTypes names. */
	function path(base:BaseType, args:Array<Type>):TypePath {
		final module = base.module.split(".").pop();
		final secondary = !base.isPrivate && module != "" && module != "StdTypes" && module != base.name;
		final params:Array<TypeParam> = [];
		for (arg in args) {
			final ct = annotation(arg);
			if (ct == null) {
				params.resize(0);
				break;
			}
			params.push(TPType(ct));
		}
		return {
			pack: base.isPrivate ? [] : base.pack.copy(),
			name: secondary ? module : base.name,
			sub: secondary ? base.name : null,
			params: params
		};
	}

	function typeExpr(m:ModuleType, pos:Position):ExprDef {
		final p = path(declaration(m), []);
		final parts = p.pack.concat([p.name]);
		if (p.sub != null)
			parts.push(p.sub);
		var def:ExprDef = EConst(CIdent(parts[0]));
		for (i in 1...parts.length)
			def = EField({pos: pos, expr: def}, parts[i], Normal);
		return def;
	}

	static function precedence(op:Binop):Int
		return switch op {
			case OpAssign | OpAssignOp(_): 1;
			case OpArrow: 2;
			case OpBoolOr: 3;
			case OpBoolAnd: 4;
			case OpNullCoal: 5;
			case OpEq | OpNotEq | OpLt | OpLte | OpGt | OpGte | OpIn: 6;
			case OpInterval: 7;
			case OpOr: 8;
			case OpXor: 9;
			case OpAnd: 10;
			case OpShl | OpShr | OpUShr: 11;
			case OpAdd | OpSub: 12;
			case OpMult | OpDiv | OpMod: 13;
		}

	/** Preserve the tree if a printer omits implicit parentheses. Equal
		precedence requires grouping on the side opposite associativity. */
	function operand(e:TypedExpr, ?parent:Binop, right:Bool = false, numeric:Bool = false):Expr {
		final group = switch e.expr {
			case TBinop(op, _, _) if (parent != null): final delta = precedence(op) - precedence(parent); delta < 0 || (delta == 0
					&& right != parent.match(OpAssign | OpAssignOp(_) | OpArrow | OpNullCoal));
			case TBinop(_, _, _) | TUnop(_, _, _): parent == null;
			case TIf(_, _, _) | TFunction(_) | TWhile(_, _, _) | TFor(_, _, _) | TTry(_, _) | TThrow(_) | TReturn(_) | TVar(_, _) | TCast(_, null) |
				TMeta(_, _): true;
			case TConst(TInt(_) | TFloat(_)): numeric;
			default: false;
		};
		final child = expr(e);
		return group ? {pos: e.pos, expr: EParenthesis(child)} : child;
	}

	function argument(v:TVar, value:Null<TypedExpr>):FunctionArg {
		final optional = value != null && value.expr.match(TConst(TNull));
		return {
			name: v.name,
			opt: optional,
			type: annotation(v.t),
			value: optional ? null : maybe(value),
			meta: []
		};
	}

	function maybe(e:Null<TypedExpr>):Null<Expr>
		return e == null ? null : expr(e);

	public function expr(t:TypedExpr):Expr {
		final pos = t.pos;
		function at(def:ExprDef):Expr
			return {pos: pos, expr: def};
		function enumCall(name:String, e:TypedExpr):ExprDef
			return ECall(at(EField(at(EConst(CIdent("Type"))), name, Normal)), [expr(e)]);
		final def:ExprDef = switch t.expr {
			case TConst(c): EConst(switch c {
					case TInt(n): CInt(Std.string(n));
					case TFloat(n): CFloat(n);
					case TString(s): CString(s, DoubleQuotes);
					case TBool(b): CIdent(Std.string(b));
					case TThis: CIdent("this");
					case TSuper: CIdent("super");
					case TNull: CIdent("null");
				});
			case TLocal(v): EConst(CIdent(v.name));
			case TIdent(name): EConst(CIdent(name));
			case TTypeExpr(m): typeExpr(m, pos);
			case TParenthesis(e): EParenthesis(expr(e));
			case TArray(a, i): EArray(operand(a), expr(i));
			case TArrayDecl(es): EArrayDecl([for (item in es) expr(item)]);
			case TObjectDecl(fields):
				EObjectDecl([
					for (f in fields)
						{field: f.name, expr: expr(f.expr), quotes: @:privateAccess hxhxmacrointerp.MacroInterpMacroApi.quotes(f.name)}
				]);
			case TBinop(op, a, b): EBinop(op, operand(a, op), operand(b, op, true));
			case TUnop(op, post, e):
				final negative = switch e.expr {
					case TConst(TInt(n)): n < 0;
					case TConst(TFloat(s)): StringTools.startsWith(s, "-");
					default: false;
				};
				EUnop(op, post, operand(e, null, false, op == OpNeg && !post && negative));
			case TField(e, kind):
				final name = switch kind {
					case FStatic(_, f) | FInstance(_, _, f) | FClosure(_, f) | FAnon(f): f.get().name;
					case FEnum(_, field): field.name;
					case FDynamic(field): field;
				};
				EField(operand(e, null, false, true), name, Normal);
			case TCall(e, args): ECall(operand(e), [for (arg in args) expr(arg)]);
			case TNew(c, params, args): ENew(path(c.get(), params), [for (arg in args) expr(arg)]);
			case TVar(v, init): EVars([
					{
						name: v.name,
						type: annotation(v.t),
						expr: maybe(init),
						isStatic: v.isStatic,
						isFinal: false,
						meta: []
					}
				]);
			case TFunction(fn): EFunction(FAnonymous, {
					args: [for (a in fn.args) argument(a.v, a.value)],
					expr: expr(fn.expr),
					ret: annotation(fn.t),
					params: []
				});
			case TBlock(es): EBlock([for (item in es) expr(item)]);
			case TReturn(e): EReturn(maybe(e));
			case TIf(c, yes, no): EIf(expr(c), expr(yes), maybe(no));
			case TWhile(c, body, normal): EWhile(expr(c), expr(body), normal);
			case TFor(v, items, body): EFor(at(EBinop(OpIn, at(EConst(CIdent(v.name))), expr(items))), expr(body));
			case TSwitch(subject, cases, otherwise): ESwitch(expr(subject), [
					for (c in cases)
						{values: [for (v in c.values) expr(v)], guard: null, expr: expr(c.expr)}
				], maybe(otherwise));
			case TTry(body, catches): ETry(expr(body), [for (c in catches) {name: c.v.name, type: annotation(c.v.t), expr: expr(c.expr)}]);
			case TBreak: EBreak;
			case TContinue: EContinue;
			case TThrow(e): EThrow(expr(e));
			case TCast(e, m): ECast(expr(e), m == null ? null : TPath(path(declaration(m), [])));
			case TEnumParameter(e, _, i): EArray(at(enumCall("enumParameters", e)), at(EConst(CInt(Std.string(i)))));
			case TEnumIndex(e): enumCall("enumIndex", e);
			case TMeta(m, e): EMeta(m, expr(e));
		};
		return at(def);
	}
}
