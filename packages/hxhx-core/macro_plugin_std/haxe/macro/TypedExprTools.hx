package haxe.macro;

import haxe.macro.Expr;
import haxe.macro.Type;

/**
	hxhx's `haxe.macro.TypedExprTools` for native project-macro plugins.

	Why this file exists
	- Upstream `std/haxe/macro/TypedExprTools.hx` implements `toString` by calling
	  `@:privateAccess haxe.macro.Context.sExpr(t, pretty)`, which only exists in upstream's eval
	  interpreter. Native project-macro plugins format `TypedExpr` trees directly in pure Haxe
	  without crossing `MacroContextWire` (zero wire RPC).
	- Upstream `map` and `mapWithType` also construct anonymous-record results inside `Array.map`
	  closures, which can trip Stage3 OCaml closure-return restrictions. Explicit typed loops avoid
	  that emitter seam while keeping identical traversal order and output shapes.

	What this provides
	- `with(e, ?edef, ?t)` clones `e` while optionally replacing its `expr` node or `t` type.
	- `iter(e, f)`, `map(e, f)`, and `mapWithType(e, f, ft, fv)` traverse every `TypedExprDef`
	  constructor in pure Haxe without binding or constructing `TLazy`.
	- `toString(t, ?pretty = false)` formats every `TypedExprDef` constructor recursively in pure
	  Haxe: when `pretty == false`, emits an indented typed-AST dump (matching upstream Haxe 4.3.7's
	  `s_expr_ast` structure); when `pretty == true`, emits readable indented Haxe-like source text
	  (matching upstream Haxe 4.3.7's `s_expr_pretty`).
**/
class TypedExprTools {
	/**
		Return a `TypedExpr` with `e.pos`, replacing `e.expr` when `edef != null` and `e.t` when
		`t != null`.
	**/
	public static function with(e:TypedExpr, ?edef:TypedExprDef, ?t:Type):TypedExpr {
		final nextExpr:TypedExprDef = edef == null ? e.expr : edef;
		final nextType:Type = t == null ? e.t : t;
		return {
			expr: nextExpr,
			pos: e.pos,
			t: nextType
		};
	}

	/**
		Transform the direct sub-expressions of `e` by calling `f` on each child expression in
		declaration order. Leaf nodes (`TConst`, `TLocal`, `TBreak`, `TContinue`, `TTypeExpr`,
		`TIdent`) return `e` unchanged.
	**/
	public static function map(e:TypedExpr, f:TypedExpr->TypedExpr):TypedExpr {
		final kind:TypedExprDef = e.expr;
		return switch kind {
			case TConst(_) | TLocal(_) | TBreak | TContinue | TTypeExpr(_) | TIdent(_):
				e;
			case TArray(e1, e2):
				with(e, TArray(f(e1), f(e2)));
			case TBinop(op, e1, e2):
				with(e, TBinop(op, f(e1), f(e2)));
			case TFor(v, e1, e2):
				with(e, TFor(v, f(e1), f(e2)));
			case TWhile(e1, e2, flag):
				with(e, TWhile(f(e1), f(e2), flag));
			case TThrow(e1):
				with(e, TThrow(f(e1)));
			case TEnumParameter(e1, ef, index):
				with(e, TEnumParameter(f(e1), ef, index));
			case TEnumIndex(e1):
				with(e, TEnumIndex(f(e1)));
			case TField(e1, fa):
				with(e, TField(f(e1), fa));
			case TParenthesis(e1):
				with(e, TParenthesis(f(e1)));
			case TUnop(op, postFix, e1):
				with(e, TUnop(op, postFix, f(e1)));
			case TArrayDecl(el):
				with(e, TArrayDecl(mapExprList(el, f)));
			case TNew(c, params, el):
				with(e, TNew(c, params, mapExprList(el, f)));
			case TBlock(el):
				with(e, TBlock(mapExprList(el, f)));
			case TObjectDecl(fl):
				with(e, TObjectDecl(mapObjectFields(fl, f)));
			case TCall(e1, el):
				with(e, TCall(f(e1), mapExprList(el, f)));
			case TVar(v, eo):
				with(e, TVar(v, eo == null ? null : f(eo)));
			case TFunction(fu):
				with(e, TFunction({t: fu.t, args: fu.args, expr: f(fu.expr)}));
			case TIf(e1, e2, e3):
				with(e, TIf(f(e1), f(e2), e3 == null ? null : f(e3)));
			case TSwitch(e1, cases, e2):
				with(e, TSwitch(f(e1), mapSwitchCases(cases, f), e2 == null ? null : f(e2)));
			case TTry(e1, catches):
				with(e, TTry(f(e1), mapTryCatches(catches, f)));
			case TReturn(e1):
				with(e, TReturn(e1 == null ? null : f(e1)));
			case TCast(e1, mt):
				with(e, TCast(f(e1), mt));
			case TMeta(m, e1):
				with(e, TMeta(m, f(e1)));
		};
	}

	/**
		Invoke `f` on each direct sub-expression of `e` in declaration order.
	**/
	public static function iter(e:TypedExpr, f:TypedExpr->Void):Void {
		final kind:TypedExprDef = e.expr;
		switch kind {
			case TConst(_) | TLocal(_) | TBreak | TContinue | TTypeExpr(_) | TIdent(_):
			case TArray(e1, e2) | TBinop(_, e1, e2) | TFor(_, e1, e2) | TWhile(e1, e2, _):
				f(e1);
				f(e2);
			case TThrow(e1) | TEnumParameter(e1, _, _) | TEnumIndex(e1) | TField(e1, _) | TParenthesis(e1) | TUnop(_, _, e1) | TCast(e1, _) | TMeta(_, e1):
				f(e1);
			case TArrayDecl(el) | TNew(_, _, el) | TBlock(el):
				for (entry in el)
					f(entry);
			case TObjectDecl(fl):
				for (field in fl)
					f(field.expr);
			case TCall(e1, el):
				f(e1);
				for (entry in el)
					f(entry);
			case TVar(_, e1) | TReturn(e1):
				if (e1 != null)
					f(e1);
			case TFunction(fu):
				f(fu.expr);
			case TIf(e1, e2, e3):
				f(e1);
				f(e2);
				if (e3 != null)
					f(e3);
			case TSwitch(e1, cases, e2):
				f(e1);
				for (entry in cases) {
					for (value in entry.values)
						f(value);
					f(entry.expr);
				}
				if (e2 != null)
					f(e2);
			case TTry(e1, catches):
				f(e1);
				for (entry in catches)
					f(entry.expr);
		}
	}

	/**
		Transform the direct sub-expressions of `e` with `f`, its type (and function return type)
		with `ft`, and any referenced `TVar` bindings with `fv`.
	**/
	public static function mapWithType(e:TypedExpr, f:TypedExpr->TypedExpr, ft:Type->Type, fv:TVar->TVar):TypedExpr {
		final kind:TypedExprDef = e.expr;
		return switch kind {
			case TConst(_) | TBreak | TContinue | TTypeExpr(_) | TIdent(_):
				with(e, null, ft(e.t));
			case TLocal(v):
				with(e, TLocal(fv(v)), ft(e.t));
			case TArray(e1, e2):
				with(e, TArray(f(e1), f(e2)), ft(e.t));
			case TBinop(op, e1, e2):
				with(e, TBinop(op, f(e1), f(e2)), ft(e.t));
			case TFor(v, e1, e2):
				with(e, TFor(fv(v), f(e1), f(e2)), ft(e.t));
			case TWhile(e1, e2, flag):
				with(e, TWhile(f(e1), f(e2), flag), ft(e.t));
			case TThrow(e1):
				with(e, TThrow(f(e1)), ft(e.t));
			case TEnumParameter(e1, ef, index):
				with(e, TEnumParameter(f(e1), ef, index), ft(e.t));
			case TEnumIndex(e1):
				with(e, TEnumIndex(f(e1)), ft(e.t));
			case TField(e1, fa):
				with(e, TField(f(e1), fa), ft(e.t));
			case TParenthesis(e1):
				with(e, TParenthesis(f(e1)), ft(e.t));
			case TUnop(op, postFix, e1):
				with(e, TUnop(op, postFix, f(e1)), ft(e.t));
			case TArrayDecl(el):
				with(e, TArrayDecl(mapExprList(el, f)), ft(e.t));
			case TNew(c, params, el):
				with(e, TNew(c, params, mapExprList(el, f)), ft(e.t));
			case TBlock(el):
				with(e, TBlock(mapExprList(el, f)), ft(e.t));
			case TObjectDecl(fl):
				with(e, TObjectDecl(mapObjectFields(fl, f)), ft(e.t));
			case TCall(e1, el):
				with(e, TCall(f(e1), mapExprList(el, f)), ft(e.t));
			case TVar(v, eo):
				with(e, TVar(fv(v), eo == null ? null : f(eo)), ft(e.t));
			case TFunction(fu):
				with(e, TFunction({t: ft(fu.t), args: mapFuncArgs(fu.args, fv), expr: f(fu.expr)}), ft(e.t));
			case TIf(e1, e2, e3):
				with(e, TIf(f(e1), f(e2), e3 == null ? null : f(e3)), ft(e.t));
			case TSwitch(e1, cases, e2):
				with(e, TSwitch(f(e1), mapSwitchCases(cases, f), e2 == null ? null : f(e2)), ft(e.t));
			case TTry(e1, catches):
				with(e, TTry(f(e1), mapTryCatchesWithVar(catches, f, fv)), ft(e.t));
			case TReturn(e1):
				with(e, TReturn(e1 == null ? null : f(e1)), ft(e.t));
			case TCast(e1, mt):
				with(e, TCast(f(e1), mt), ft(e.t));
			case TMeta(m, e1):
				with(e, TMeta(m, f(e1)), ft(e.t));
		};
	}

	/**
		Format `t` as a typed-expression string in pure Haxe (zero wire RPC).

		- When `pretty == false` (default), prints an indented typed-AST dump showing each node's
		  kind, `TVar` identity, `FieldAccess` variant, and type label (matching upstream Haxe 4.3.7).
		- When `pretty == true`, prints readable Haxe-like source code with tab indentation for
		  blocks, switches, functions, and control flow.
	**/
	public static function toString(t:TypedExpr, ?pretty:Bool = false):String {
		if (t == null)
			throw "TypedExprTools.toString: null TypedExpr";
		return pretty == true ? formatPretty(t, "") : formatAst(t, "");
	}

	static function formatPretty(e:TypedExpr, tabs:String):String {
		if (e == null)
			return "null";
		final kind:TypedExprDef = e.expr;
		return switch kind {
			case TConst(c):
				formatConst(c);
			case TLocal(v):
				v.name;
			case TArray(e1, e2):
				formatReceiverPretty(e1, tabs, false) + "[" + formatPretty(e2, tabs) + "]";
			case TBinop(op, e1, e2):
				final parentPrec = binopPrecedence(op);
				final rightAssoc = isRightAssocBinop(op);
				formatBinopChildPretty(e1, tabs, parentPrec, false, rightAssoc)
				+ " "
				+ formatBinop(op)
				+ " "
				+ formatBinopChildPretty(e2, tabs, parentPrec, true, rightAssoc);
			case TField(e1, fa):
				formatReceiverPretty(e1, tabs, true) + "." + formatFieldAccessName(fa);
			case TTypeExpr(m):
				formatModuleType(m);
			case TParenthesis(e1):
				"(" + formatPretty(e1, tabs) + ")";
			case TObjectDecl(fields):
				if (fields.length == 0) {
					"{}";
				} else {
					final parts:Array<String> = [];
					for (field in fields)
						parts.push(field.name + " : " + formatPretty(field.expr, tabs));
					"{ " + parts.join(", ") + " }";
				}
			case TArrayDecl(items):
				final parts:Array<String> = [];
				for (item in items)
					parts.push(formatPretty(item, tabs));
				"[" + parts.join(", ") + "]";
			case TCall(e1, args):
				final parts:Array<String> = [];
				for (arg in args)
					parts.push(formatPretty(arg, tabs));
				formatReceiverPretty(e1, tabs, false) + "(" + parts.join(", ") + ")";
			case TNew(c, params, args):
				final parts:Array<String> = [];
				for (arg in args)
					parts.push(formatPretty(arg, tabs));
				"new " + c.toString() + formatTypeParams(params) + "(" + parts.join(", ") + ")";
			case TUnop(op, postFix, e1):
				final rendered = formatUnopChildPretty(e1, tabs, op, postFix);
				final token = formatUnop(op);
				postFix ? rendered + token : token + rendered;
			case TFunction(fu):
				final argParts:Array<String> = [];
				for (arg in fu.args) {
					var part = arg.v.name;
					if (arg.v.t != null)
						part += ":" + formatType(arg.v.t);
					if (arg.value != null)
						part += " = " + formatPretty(arg.value, tabs);
					argParts.push(part);
				}
				"function(" + argParts.join(", ") + ") " + formatPretty(fu.expr, tabs);
			case TVar(v, eo):
				final prefix = v.isStatic ? "static var " : "var ";
				prefix + v.name + (eo == null ? "" : " = " + formatPretty(eo, tabs));
			case TBlock(el):
				if (el.length == 0) {
					"{}";
				} else {
					final innerTabs = tabs + "\t";
					final lines:Array<String> = [];
					for (item in el)
						lines.push(innerTabs + formatPretty(item, innerTabs) + ";");
					"{\n" + lines.join("\n") + "\n" + tabs + "}";
				}
			case TFor(v, e1, e2):
				"for (" + v.name + " in " + formatPretty(e1, tabs) + ") " + formatPretty(e2, tabs);
			case TIf(e1, e2, e3):
				"if ("
				+ formatPretty(e1, tabs)
				+ ") "
				+ formatPretty(e2, tabs)
				+ (e3 == null ? "" : " else " + formatPretty(e3, tabs));
			case TWhile(e1, e2, normalWhile):
				normalWhile ? "while (" + formatPretty(e1, tabs) + ") " + formatPretty(e2, tabs) : "do "
				+ formatPretty(e2, tabs)
				+ " while ("
				+ formatPretty(e1, tabs)
				+ ")";
			case TSwitch(e1, cases, edef):
				final innerTabs = tabs + "\t";
				final lines:Array<String> = [];
				for (entry in cases) {
					final vals:Array<String> = [];
					for (v in entry.values)
						vals.push(formatPretty(v, innerTabs));
					lines.push(innerTabs + "case " + vals.join(", ") + ": " + formatPretty(entry.expr, innerTabs) + ";");
				}
				if (edef != null)
					lines.push(innerTabs + "default: " + formatPretty(edef, innerTabs) + ";");
				"switch (" + formatPretty(e1, tabs) + ") {\n" + lines.join("\n") + "\n" + tabs + "}";
			case TTry(e1, catches):
				final buf = new StringBuf();
				buf.add("try ");
				buf.add(formatPretty(e1, tabs));
				for (entry in catches) {
					buf.add(" catch (");
					buf.add(entry.v.name);
					if (entry.v.t != null) {
						buf.add(":");
						buf.add(formatType(entry.v.t));
					}
					buf.add(") ");
					buf.add(formatPretty(entry.expr, tabs));
				}
				buf.toString();
			case TReturn(e1):
				e1 == null ? "return" : "return " + formatPretty(e1, tabs);
			case TBreak:
				"break";
			case TContinue:
				"continue";
			case TThrow(e1):
				"throw " + formatPretty(e1, tabs);
			case TCast(e1, m):
				m == null ? "cast " + formatPretty(e1, tabs) : "cast("
				+ formatPretty(e1, tabs)
				+ ", "
				+ formatModuleType(m)
				+ ")";
			case TMeta(m, e1):
				formatMetaEntry(m) + " " + formatPretty(e1, tabs);
			case TEnumParameter(e1, ef, index):
				formatPretty(e1, tabs) + "[" + index + " /*" + ef.name + "*/]";
			case TEnumIndex(e1):
				"enumIndex(" + formatPretty(e1, tabs) + ")";
			case TIdent(s):
				s;
		};
	}

	static function formatReceiverPretty(e:TypedExpr, tabs:String, forField:Bool):String {
		final rendered = formatPretty(e, tabs);
		return needsReceiverParens(e, forField) ? "(" + rendered + ")" : rendered;
	}

	static function formatBinopChildPretty(child:TypedExpr, tabs:String, parentPrec:Int, isRight:Bool, rightAssoc:Bool):String {
		final rendered = formatPretty(child, tabs);
		return needsBinopChildParens(child, parentPrec, isRight, rightAssoc) ? "(" + rendered + ")" : rendered;
	}

	static function formatUnopChildPretty(child:TypedExpr, tabs:String, op:Unop, postFix:Bool):String {
		final rendered = formatPretty(child, tabs);
		return needsUnopChildParens(child, op, postFix) ? "(" + rendered + ")" : rendered;
	}

	static function needsReceiverParens(e:TypedExpr, forField:Bool):Bool {
		if (e == null)
			return false;
		final kind:TypedExprDef = e.expr;
		return switch kind {
			case TCast(_, null) | TBinop(_, _, _) | TUnop(_, _, _) | TIf(_, _, _) | TFunction(_) | TWhile(_, _, _) | TFor(_, _, _) | TTry(_, _) | TThrow(_) |
				TReturn(_) | TVar(_, _) | TMeta(_, _):
				true;
			case TConst(TInt(_)) | TConst(TFloat(_)):
				forField;
			case _:
				false;
		};
	}

	static function needsBinopChildParens(child:TypedExpr, parentPrec:Int, isRight:Bool, rightAssoc:Bool):Bool {
		if (child == null)
			return false;
		final kind:TypedExprDef = child.expr;
		return switch kind {
			case TBinop(childOp, _, _):
				final childPrec = binopPrecedence(childOp);
				if (childPrec < parentPrec) true; else if (childPrec == parentPrec) (rightAssoc ? !isRight : isRight); else false;
			case TIf(_, _, _) | TFunction(_) | TWhile(_, _, _) | TFor(_, _, _) | TTry(_, _) | TThrow(_) | TReturn(_) | TVar(_, _) | TCast(_, null) |
				TMeta(_, _):
				true;
			case _:
				false;
		};
	}

	static function needsUnopChildParens(child:TypedExpr, op:Unop, postFix:Bool):Bool {
		if (child == null)
			return false;
		final kind:TypedExprDef = child.expr;
		return switch kind {
			case TBinop(_, _, _) | TUnop(_, _, _) | TIf(_, _, _) | TFunction(_) | TWhile(_, _, _) | TFor(_, _, _) | TTry(_, _) | TThrow(_) | TReturn(_) |
				TVar(_, _) | TCast(_, null) | TMeta(_, _):
				true;
			case TConst(TInt(n)) if (!postFix && op == OpNeg && n < 0):
				true;
			case TConst(TFloat(s)) if (!postFix && op == OpNeg && StringTools.startsWith(s, "-")):
				true;
			case _:
				false;
		};
	}

	static function binopPrecedence(op:Binop):Int {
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
		};
	}

	static function isRightAssocBinop(op:Binop):Bool {
		return switch op {
			case OpAssign | OpAssignOp(_) | OpArrow | OpNullCoal: true;
			case _: false;
		};
	}

	static function formatAst(e:TypedExpr, tabs:String):String {
		if (e == null)
			return "null";
		final nextTabs = tabs + "\t";
		final typeText = formatType(e.t);
		final kind:TypedExprDef = e.expr;
		return switch kind {
			case TConst(c):
				"[Const:" + typeText + "] " + formatConst(c);
			case TLocal(v):
				"[Local " + v.name + "(" + v.id + "):" + formatType(v.t) + ":" + typeText + "]";
			case TArray(e1, e2):
				"[Array:"
				+ typeText
				+ "]\n"
				+ nextTabs
				+ formatAst(e1, nextTabs)
				+ "\n"
				+ nextTabs
				+ formatAst(e2, nextTabs);
			case TBinop(op, e1, e2):
				"[Binop:"
				+ typeText
				+ "]\n"
				+ nextTabs
				+ formatAst(e1, nextTabs)
				+ "\n"
				+ nextTabs
				+ formatBinop(op)
				+ "\n"
				+ nextTabs
				+ formatAst(e2, nextTabs);
			case TField(e1, fa):
				"[Field:"
				+ typeText
				+ "]\n"
				+ nextTabs
				+ formatAst(e1, nextTabs)
				+ "\n"
				+ nextTabs
				+ formatFieldAccessAst(fa, typeText, nextTabs);
			case TTypeExpr(m):
				"[TypeExpr:" + typeText + "] " + formatModuleType(m);
			case TParenthesis(e1):
				"[Parenthesis:" + typeText + "]\n" + nextTabs + formatAst(e1, nextTabs);
			case TObjectDecl(fields):
				final lines:Array<String> = ["[ObjectDecl:" + typeText + "]"];
				for (field in fields)
					lines.push(nextTabs + field.name + ": " + formatAst(field.expr, nextTabs));
				lines.join("\n");
			case TArrayDecl(items):
				final lines:Array<String> = ["[ArrayDecl:" + typeText + "]"];
				for (item in items)
					lines.push(nextTabs + formatAst(item, nextTabs));
				lines.join("\n");
			case TCall(e1, args):
				final lines:Array<String> = ["[Call:" + typeText + "]", nextTabs + formatAst(e1, nextTabs)];
				for (arg in args)
					lines.push(nextTabs + formatAst(arg, nextTabs));
				lines.join("\n");
			case TNew(c, params, args):
				final lines:Array<String> = ["[New:" + typeText + "] " + c.toString() + formatTypeParams(params)];
				for (arg in args)
					lines.push(nextTabs + formatAst(arg, nextTabs));
				lines.join("\n");
			case TUnop(op, postFix, e1):
				"[Unop:"
				+ typeText
				+ "] "
				+ (postFix ? "postfix " : "prefix ")
				+ formatUnop(op)
				+ "\n"
				+ nextTabs
				+ formatAst(e1, nextTabs);
			case TFunction(fu):
				final lines:Array<String> = ["[Function:" + typeText + "]"];
				for (arg in fu.args) {
					var line = nextTabs + "[Arg:" + formatType(arg.v.t) + "] [Local " + arg.v.name + "(" + arg.v.id + "):" + formatType(arg.v.t) + "]";
					if (arg.value != null)
						line += " = " + formatAst(arg.value, nextTabs);
					lines.push(line);
				}
				lines.push(nextTabs + formatAst(fu.expr, nextTabs));
				lines.join("\n");
			case TVar(v, eo):
				final head = "[Var " + v.name + "(" + v.id + "):" + formatType(v.t) + "]";
				eo == null ? head : head + " " + formatAst(eo, nextTabs);
			case TBlock(el):
				final lines:Array<String> = ["[Block:" + typeText + "]"];
				for (item in el)
					lines.push(nextTabs + formatAst(item, nextTabs));
				lines.join("\n");
			case TFor(v, e1, e2):
				"[For:"
				+ typeText
				+ "]\n"
				+ nextTabs
				+ "[Local "
				+ v.name
				+ "("
				+ v.id
				+ "):"
				+ formatType(v.t)
				+ "]\n"
				+ nextTabs
				+ formatAst(e1, nextTabs)
				+ "\n"
				+ nextTabs
				+ formatAst(e2, nextTabs);
			case TIf(e1, e2, e3):
				final lines:Array<String> = [
					"[If:" + typeText + "]",
					nextTabs + formatAst(e1, nextTabs),
					nextTabs + formatAst(e2, nextTabs)
				];
				if (e3 != null)
					lines.push(nextTabs + formatAst(e3, nextTabs));
				lines.join("\n");
			case TWhile(e1, e2, normalWhile):
				"["
				+ (normalWhile ? "While" : "DoWhile")
				+ ":"
				+ typeText
				+ "]\n"
				+ nextTabs
				+ formatAst(e1, nextTabs)
				+ "\n"
				+ nextTabs
				+ formatAst(e2, nextTabs);
			case TSwitch(e1, cases, edef):
				final lines:Array<String> = ["[Switch:" + typeText + "]", nextTabs + formatAst(e1, nextTabs)];
				for (entry in cases) {
					lines.push(nextTabs + "[Case]");
					final caseTabs = nextTabs + "\t";
					for (v in entry.values)
						lines.push(caseTabs + formatAst(v, caseTabs));
					lines.push(caseTabs + formatAst(entry.expr, caseTabs));
				}
				if (edef != null)
					lines.push(nextTabs + "[Default]\n" + nextTabs + "\t" + formatAst(edef, nextTabs + "\t"));
				lines.join("\n");
			case TTry(e1, catches):
				final lines:Array<String> = ["[Try:" + typeText + "]", nextTabs + formatAst(e1, nextTabs)];
				for (entry in catches) {
					lines.push(nextTabs + "[Catch " + entry.v.name + "(" + entry.v.id + "):" + formatType(entry.v.t) + "]");
					lines.push(nextTabs + "\t" + formatAst(entry.expr, nextTabs + "\t"));
				}
				lines.join("\n");
			case TReturn(e1):
				e1 == null ? "[Return:" + typeText + "]" : "[Return:"
				+ typeText
				+ "]\n"
				+ nextTabs
				+ formatAst(e1, nextTabs);
			case TBreak:
				"[Break:" + typeText + "]";
			case TContinue:
				"[Continue:" + typeText + "]";
			case TThrow(e1):
				"[Throw:" + typeText + "]\n" + nextTabs + formatAst(e1, nextTabs);
			case TCast(e1, m):
				final target = m == null ? "" : " " + formatModuleType(m);
				"[Cast:" + typeText + "]" + target + " " + formatAst(e1, nextTabs);
			case TMeta(m, e1):
				"[Meta:" + typeText + "] " + formatMetaEntry(m) + "\n" + nextTabs + formatAst(e1, nextTabs);
			case TEnumParameter(e1, ef, index):
				"[EnumParameter:"
				+ typeText
				+ "] "
				+ ef.name
				+ "["
				+ index
				+ "]\n"
				+ nextTabs
				+ formatAst(e1, nextTabs);
			case TEnumIndex(e1):
				"[EnumIndex:" + typeText + "]\n" + nextTabs + formatAst(e1, nextTabs);
			case TIdent(s):
				"[Ident:" + typeText + "] " + s;
		};
	}

	static function formatFieldAccessAst(fa:FieldAccess, typeText:String, tabs:String):String {
		final inner = tabs + "\t";
		return switch fa {
			case FInstance(c, params, cf):
				"[FInstance:"
				+ typeText
				+ "]\n"
				+ inner
				+ c.toString()
				+ formatTypeParams(params)
				+ "\n"
				+ inner
				+ cf.toString()
				+ ":"
				+ typeText;
			case FStatic(c, cf):
				"[FStatic:" + typeText + "]\n" + inner + c.toString() + "\n" + inner + cf.toString() + ":" + typeText;
			case FAnon(cf):
				"[FAnon:" + typeText + "] " + cf.toString() + ":" + typeText;
			case FDynamic(s):
				"[FDynamic:" + typeText + "] " + s;
			case FClosure(c, cf):
				final owner = c == null ? "None" : c.c.toString() + formatTypeParams(c.params);
				"[FClosure:" + typeText + "]\n" + inner + owner + "\n" + inner + cf.toString() + ":" + typeText;
			case FEnum(e, ef):
				"[FEnum:" + typeText + "]\n" + inner + e.toString() + "\n" + inner + ef.name;
		};
	}

	static function formatFieldAccessName(fa:FieldAccess):String {
		return switch fa {
			case FInstance(_, _, cf) | FStatic(_, cf) | FAnon(cf) | FClosure(_, cf): cf.toString();
			case FDynamic(s): s;
			case FEnum(_, ef): ef.name;
		};
	}

	static function formatModuleType(m:ModuleType):String {
		return switch m {
			case TClassDecl(c): c.toString();
			case TEnumDecl(e): e.toString();
			case TTypeDecl(t): t.toString();
			case TAbstract(a): a.toString();
		};
	}

	static function formatConst(c:TConstant):String {
		return switch c {
			case TInt(i): Std.string(i);
			case TFloat(s): s;
			case TString(s): "\"" + escapeString(s) + "\"";
			case TBool(true): "true";
			case TBool(false): "false";
			case TNull: "null";
			case TThis: "this";
			case TSuper: "super";
		};
	}

	static function escapeString(s:String):String {
		if (s == null)
			return "";
		final buf = new StringBuf();
		for (index in 0...s.length) {
			final code = s.charCodeAt(index);
			switch code {
				case "\\".code:
					buf.add("\\\\");
				case "\"".code:
					buf.add("\\\"");
				case "\n".code:
					buf.add("\\n");
				case "\r".code:
					buf.add("\\r");
				case "\t".code:
					buf.add("\\t");
				case _:
					buf.add(s.charAt(index));
			}
		}
		return buf.toString();
	}

	static function formatMetaEntry(m:MetadataEntry):String {
		final prefix = "@" + m.name;
		if (m.params == null || m.params.length == 0)
			return prefix;
		return prefix + "(...)";
	}

	static function formatBinop(op:Binop):String {
		return switch op {
			case OpAdd: "+";
			case OpMult: "*";
			case OpDiv: "/";
			case OpSub: "-";
			case OpAssign: "=";
			case OpEq: "==";
			case OpNotEq: "!=";
			case OpGt: ">";
			case OpGte: ">=";
			case OpLt: "<";
			case OpLte: "<=";
			case OpAnd: "&";
			case OpOr: "|";
			case OpXor: "^";
			case OpBoolAnd: "&&";
			case OpBoolOr: "||";
			case OpShl: "<<";
			case OpShr: ">>";
			case OpUShr: ">>>";
			case OpMod: "%";
			case OpAssignOp(inner): formatBinop(inner) + "=";
			case OpInterval: "...";
			case OpArrow: "=>";
			case OpIn: "in";
			case OpNullCoal: "??";
		};
	}

	static function formatUnop(op:Unop):String {
		return switch op {
			case OpIncrement: "++";
			case OpDecrement: "--";
			case OpNot: "!";
			case OpNeg: "-";
			case OpNegBits: "~";
			case OpSpread: "...";
		};
	}

	static function formatTypeParams(params:Array<Type>):String {
		if (params == null || params.length == 0)
			return "";
		final parts:Array<String> = [];
		for (param in params)
			parts.push(formatType(param));
		return "<" + parts.join(", ") + ">";
	}

	static function formatType(t:Null<Type>, depth:Int = 0):String {
		if (t == null)
			return "Unknown";
		if (depth > 8)
			return "...";
		final value:Type = t;
		return switch value {
			case TMono(r):
				r == null ? "Unknown" : r.toString();
			case TEnum(e, params):
				e.toString() + formatTypeParams(params);
			case TInst(c, params):
				c.toString() + formatTypeParams(params);
			case TType(d, params):
				d.toString() + formatTypeParams(params);
			case TAbstract(a, params):
				a.toString() + formatTypeParams(params);
			case TFun(args, ret):
				final parts:Array<String> = [];
				for (arg in args) {
					final prefix = arg.opt ? "?" : "";
					final namePart = arg.name != null && arg.name.length > 0 ? arg.name + " : " : "";
					parts.push(prefix + namePart + formatType(arg.t, depth + 1));
				}
				"(" + parts.join(", ") + ") -> " + formatType(ret, depth + 1);
			case TAnonymous(a):
				a == null ? "{}" : a.toString();
			case TDynamic(inner):
				inner == null ? "Dynamic" : "Dynamic<" + formatType(inner, depth + 1) + ">";
			case TLazy(_):
				"<lazy>";
		};
	}

	static function mapExprList(entries:Array<TypedExpr>, f:TypedExpr->TypedExpr):Array<TypedExpr> {
		final out:Array<TypedExpr> = [];
		for (entry in entries)
			out.push(f(entry));
		return out;
	}

	static function mapObjectFields(fields:Array<{name:String, expr:TypedExpr}>, f:TypedExpr->TypedExpr):Array<{name:String, expr:TypedExpr}> {
		final out:Array<{name:String, expr:TypedExpr}> = [];
		for (field in fields) {
			final entry:{name:String, expr:TypedExpr} = {name: field.name, expr: f(field.expr)};
			out.push(entry);
		}
		return out;
	}

	static function mapSwitchCases(cases:Array<{values:Array<TypedExpr>, expr:TypedExpr}>,
			f:TypedExpr->TypedExpr):Array<{values:Array<TypedExpr>, expr:TypedExpr}> {
		final out:Array<{values:Array<TypedExpr>, expr:TypedExpr}> = [];
		for (entry in cases) {
			final mapped:{values:Array<TypedExpr>, expr:TypedExpr} = {
				values: mapExprList(entry.values, f),
				expr: f(entry.expr)
			};
			out.push(mapped);
		}
		return out;
	}

	static function mapTryCatches(catches:Array<{v:TVar, expr:TypedExpr}>, f:TypedExpr->TypedExpr):Array<{v:TVar, expr:TypedExpr}> {
		final out:Array<{v:TVar, expr:TypedExpr}> = [];
		for (entry in catches) {
			final mapped:{v:TVar, expr:TypedExpr} = {v: entry.v, expr: f(entry.expr)};
			out.push(mapped);
		}
		return out;
	}

	static function mapTryCatchesWithVar(catches:Array<{v:TVar, expr:TypedExpr}>, f:TypedExpr->TypedExpr, fv:TVar->TVar):Array<{v:TVar, expr:TypedExpr}> {
		final out:Array<{v:TVar, expr:TypedExpr}> = [];
		for (entry in catches) {
			final mapped:{v:TVar, expr:TypedExpr} = {v: fv(entry.v), expr: f(entry.expr)};
			out.push(mapped);
		}
		return out;
	}

	static function mapFuncArgs(args:Array<{v:TVar, value:Null<TypedExpr>}>, fv:TVar->TVar):Array<{v:TVar, value:Null<TypedExpr>}> {
		final out:Array<{v:TVar, value:Null<TypedExpr>}> = [];
		for (arg in args) {
			final mapped:{v:TVar, value:Null<TypedExpr>} = {v: fv(arg.v), value: arg.value};
			out.push(mapped);
		}
		return out;
	}
}
