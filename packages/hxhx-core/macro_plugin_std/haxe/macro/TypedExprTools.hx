package haxe.macro;

import haxe.macro.Type;

/**
	hxhx's `haxe.macro.TypedExprTools` for native project-macro plugins.

	Why this file exists
	- Upstream `std/haxe/macro/TypedExprTools.hx` implements `toString` by calling
	  `@:privateAccess haxe.macro.Context.sExpr(t, pretty)`. Native project-macro plugins do not have
	  a compiler-backed `TypedExpr` stringifier yet (`haxe_ocaml-2k0b2`), so compiling upstream
	  `TypedExprTools` (for example transitively through `using haxe.macro.Tools;`) failed at plugin
	  compile time with a missing `Context.sExpr` field error.
	- Upstream `map` and `mapWithType` also construct anonymous-record results inside `Array.map`
	  closures, which can trip Stage3 OCaml closure-return restrictions. Explicit typed loops avoid
	  that emitter seam while keeping identical traversal order and output shapes.

	What works and what remains unfinished
	- `with(e, ?edef, ?t)` clones `e` while optionally replacing its `expr` node or `t` type.
	- `iter(e, f)`, `map(e, f)`, and `mapWithType(e, f, ft, fv)` traverse every `TypedExprDef`
	  constructor in pure Haxe without binding or constructing `TLazy`.
	- `toString(t, ?pretty)` fails explicitly at runtime with a clear message pointing to
	  `haxe_ocaml-2k0b2` rather than returning placeholder text or breaking plugin compilation.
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
		Format `t` as a compiler-style typed-expression string.

		Not supported yet in native project-macro plugins: compiler-backed `TypedExpr` bodies and
		`Context.sExpr` stringification await `haxe_ocaml-2k0b2`.
	**/
	public static function toString(t:TypedExpr, ?pretty:Bool = false):String {
		if (t == null && pretty == true) {}
		throw "TypedExprTools.toString is not supported in hxhx native macro plugins yet (awaits full TypedExpr stringification in haxe_ocaml-2k0b2)";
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
