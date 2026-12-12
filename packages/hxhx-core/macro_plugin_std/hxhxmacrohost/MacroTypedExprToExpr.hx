package hxhxmacrohost;

import haxe.macro.Expr;
import haxe.macro.Type;

/**
	Pure-Haxe `TypedExpr -> Expr` converter backing `haxe.macro.Context.getTypedExpr`,
	`haxe.macro.Context.storeTypedExpr`, and `haxe.macro.Context.storeExpr` in native
	project-macro plugins.

	Why this runs inside `macro_plugin_std`
	- A macro plugin already holds the full decoded `haxe.macro.Type.TypedExpr` tree returned by
	  `Context.typeExpr` (or transformed locally via `TypedExprTools.map` / `mapWithType`).
	- Converting `TypedExpr` to syntax-level `Expr` inside the plugin produces plain `Expr` nodes
	  with qualified `ComplexType` annotations (via a caller-supplied `Type -> Null<ComplexType>`
	  callback, avoiding an OCaml module cycle back through `TypeTools` -> `Context`) and zero
	  compiler `Ref` handles, so `Context.storeTypedExpr` results stored in macro `static var`
	  fields remain valid across later macro calls and methods (`Issue3914`).
	- For `TConst(...)`, `storeTypedExpr` returns the bare unwrapped `EConst(...)` node so stored
	  constants remain valid `switch` case patterns (`Issue7359`).
**/
class MacroTypedExprToExpr {
	/** Convert any `TypedExpr` into an equivalent syntax-level `Expr`. */
	public static function toExpr(t:TypedExpr, toComplexType:Type->Null<ComplexType>):Expr {
		if (t == null)
			throw "Context.getTypedExpr: null TypedExpr";
		final pos = t.pos;
		final kind:TypedExprDef = t.expr;
		final primary = toPrimaryExpr(kind, pos, toComplexType);
		if (primary != null)
			return primary;
		final compound = toCompoundExpr(kind, pos, toComplexType);
		if (compound != null)
			return compound;
		return toControlExpr(kind, pos, toComplexType);
	}

	static function toPrimaryExpr(kind:TypedExprDef, pos:Position, toComplexType:Type->Null<ComplexType>):Null<Expr> {
		return switch kind {
			case TConst(c):
				constToExpr(c, pos);
			case TLocal(v):
				{expr: EConst(CIdent(v.name)), pos: pos};
			case TArray(e1, e2):
				{expr: EArray(toReceiverExpr(e1, false, toComplexType), toExpr(e2, toComplexType)), pos: pos};
			case TBinop(op, e1, e2):
				final parentPrec = binopPrecedence(op);
				final rightAssoc = isRightAssocBinop(op);
				{
					expr: EBinop(op, toBinopChildExpr(e1, parentPrec, false, rightAssoc, toComplexType),
						toBinopChildExpr(e2, parentPrec, true, rightAssoc, toComplexType)),
					pos: pos
				};
			case TField(e1, fa):
				{expr: EField(toReceiverExpr(e1, true, toComplexType), fieldAccessName(fa), Normal), pos: pos};
			case TTypeExpr(m):
				moduleTypeToExpr(m, pos);
			case TParenthesis(e1):
				{expr: EParenthesis(toExpr(e1, toComplexType)), pos: pos};
			case TUnop(op, postFix, e1):
				{expr: EUnop(op, postFix, toUnopChildExpr(e1, op, postFix, toComplexType)), pos: pos};
			case TIdent(s):
				{expr: EConst(CIdent(s)), pos: pos};
			case _:
				null;
		};
	}

	static function toCompoundExpr(kind:TypedExprDef, pos:Position, toComplexType:Type->Null<ComplexType>):Null<Expr> {
		return switch kind {
			case TObjectDecl(fields):
				toObjectDeclExpr(fields, pos, toComplexType);
			case TArrayDecl(el):
				{expr: EArrayDecl(toExprList(el, toComplexType)), pos: pos};
			case TCall(e1, el):
				{expr: ECall(toReceiverExpr(e1, false, toComplexType), toExprList(el, toComplexType)), pos: pos};
			case TNew(c, params, el):
				{expr: ENew(classTypeToTypePath(c.get(), params, toComplexType), toExprList(el, toComplexType)), pos: pos};
			case TFunction(fu):
				toFunctionExpr(fu, pos, toComplexType);
			case TVar(v, eo):
				final decl:Var = {
					name: v.name,
					type: toComplexTypeSafe(v.t, toComplexType),
					expr: eo == null ? null : toExpr(eo, toComplexType),
					isFinal: false,
					isStatic: v.isStatic,
					meta: []
				};
				{expr: EVars([decl]), pos: pos};
			case TBlock(el):
				{expr: EBlock(toExprList(el, toComplexType)), pos: pos};
			case TCast(e1, m):
				{expr: ECast(toExpr(e1, toComplexType), m == null ? null : moduleTypeToComplexType(m, toComplexType)), pos: pos};
			case TMeta(m, e1):
				{expr: EMeta(m, toExpr(e1, toComplexType)), pos: pos};
			case _:
				null;
		};
	}

	static function toObjectDeclExpr(fields:Array<{name:String, expr:TypedExpr}>, pos:Position, toComplexType:Type->Null<ComplexType>):Expr {
		final out:Array<ObjectField> = [];
		for (field in fields) {
			final quotes:QuoteStatus = MacroContextMakeExpr.needsObjectFieldQuotes(field.name) ? Quoted : Unquoted;
			final entry:ObjectField = {field: field.name, expr: toExpr(field.expr, toComplexType), quotes: quotes};
			out.push(entry);
		}
		return {expr: EObjectDecl(out), pos: pos};
	}

	static function toFunctionExpr(fu:TFunc, pos:Position, toComplexType:Type->Null<ComplexType>):Expr {
		final args:Array<FunctionArg> = [];
		for (arg in fu.args) {
			final isNullDefault = arg.value != null && switch arg.value.expr {
				case TConst(TNull): true;
				case _: false;
			};
			final entry:FunctionArg = {
				name: arg.v.name,
				opt: isNullDefault,
				type: toComplexTypeSafe(arg.v.t, toComplexType),
				value: arg.value == null || isNullDefault ? null : toExpr(arg.value, toComplexType),
				meta: []
			};
			args.push(entry);
		}
		final fn:Function = {
			args: args,
			ret: toComplexTypeSafe(fu.t, toComplexType),
			expr: toExpr(fu.expr, toComplexType),
			params: []
		};
		return {expr: EFunction(FAnonymous, fn), pos: pos};
	}

	static function toControlExpr(kind:TypedExprDef, pos:Position, toComplexType:Type->Null<ComplexType>):Expr {
		return switch kind {
			case TFor(v, e1, e2):
				final iterExpr:Expr = {
					expr: EBinop(OpIn, {expr: EConst(CIdent(v.name)), pos: pos}, toExpr(e1, toComplexType)),
					pos: pos
				};
				{expr: EFor(iterExpr, toExpr(e2, toComplexType)), pos: pos};
			case TIf(e1, e2, e3):
				{expr: EIf(toExpr(e1, toComplexType), toExpr(e2, toComplexType), e3 == null ? null : toExpr(e3, toComplexType)), pos: pos};
			case TWhile(e1, e2, normalWhile):
				{expr: EWhile(toExpr(e1, toComplexType), toExpr(e2, toComplexType), normalWhile), pos: pos};
			case TSwitch(e1, cases, edef):
				toSwitchExpr(e1, cases, edef, pos, toComplexType);
			case TTry(e1, catches):
				toTryExpr(e1, catches, pos, toComplexType);
			case TReturn(e1):
				{expr: EReturn(e1 == null ? null : toExpr(e1, toComplexType)), pos: pos};
			case TBreak:
				{expr: EBreak, pos: pos};
			case TContinue:
				{expr: EContinue, pos: pos};
			case TThrow(e1):
				{expr: EThrow(toExpr(e1, toComplexType)), pos: pos};
			case TEnumParameter(e1, _, index):
				final call:Expr = {
					expr: ECall({expr: EField({expr: EConst(CIdent("Type")), pos: pos}, "enumParameters", Normal), pos: pos}, [toExpr(e1, toComplexType)]),
					pos: pos
				};
				{expr: EArray(call, {expr: EConst(CInt(Std.string(index), null)), pos: pos}), pos: pos};
			case TEnumIndex(e1):
				{
					expr: ECall({expr: EField({expr: EConst(CIdent("Type")), pos: pos}, "enumIndex", Normal), pos: pos}, [toExpr(e1, toComplexType)]),
					pos: pos
				};
			case _:
				throw "Context.getTypedExpr: unexpected TypedExprDef";
		};
	}

	static function toSwitchExpr(e1:TypedExpr, cases:Array<{values:Array<TypedExpr>, expr:TypedExpr}>, edef:Null<TypedExpr>, pos:Position,
			toComplexType:Type->Null<ComplexType>):Expr {
		final outCases:Array<Case> = [];
		for (entry in cases) {
			final mapped:Case = {
				values: toExprList(entry.values, toComplexType),
				guard: null,
				expr: toExpr(entry.expr, toComplexType)
			};
			outCases.push(mapped);
		}
		return {expr: ESwitch(toExpr(e1, toComplexType), outCases, edef == null ? null : toExpr(edef, toComplexType)), pos: pos};
	}

	static function toTryExpr(e1:TypedExpr, catches:Array<{v:TVar, expr:TypedExpr}>, pos:Position, toComplexType:Type->Null<ComplexType>):Expr {
		final outCatches:Array<Catch> = [];
		for (entry in catches) {
			final mapped:Catch = {
				name: entry.v.name,
				type: toComplexTypeSafe(entry.v.t, toComplexType),
				expr: toExpr(entry.expr, toComplexType)
			};
			outCatches.push(mapped);
		}
		return {expr: ETry(toExpr(e1, toComplexType), outCatches), pos: pos};
	}

	/**
		Convert `t` into a self-contained syntax `Expr` for `Context.storeTypedExpr`.

		Constants (`TConst`) stay bare `EConst` nodes so they remain valid `switch` case patterns
		(`Issue7359`). Functions, blocks, and compound expressions convert via `toExpr` with
		qualified `ComplexType` annotations so they survive across methods and macro calls
		(`Issue3914`).
	**/
	public static function storeTypedExpr(t:TypedExpr, toComplexType:Type->Null<ComplexType>):Expr {
		if (t == null)
			throw "Context.storeTypedExpr: null TypedExpr";
		return switch t.expr {
			case TConst(c):
				constToExpr(c, t.pos);
			case _:
				toExpr(t, toComplexType);
		};
	}

	static function constToExpr(c:TConstant, pos:Position):Expr {
		return switch c {
			case TInt(i):
				{expr: EConst(CInt(Std.string(i), null)), pos: pos};
			case TFloat(s):
				{expr: EConst(CFloat(s, null)), pos: pos};
			case TString(s):
				{expr: EConst(CString(s, DoubleQuotes)), pos: pos};
			case TBool(true):
				{expr: EConst(CIdent("true")), pos: pos};
			case TBool(false):
				{expr: EConst(CIdent("false")), pos: pos};
			case TNull:
				{expr: EConst(CIdent("null")), pos: pos};
			case TThis:
				{expr: EConst(CIdent("this")), pos: pos};
			case TSuper:
				{expr: EConst(CIdent("super")), pos: pos};
		};
	}

	static function toReceiverExpr(t:TypedExpr, forField:Bool, toComplexType:Type->Null<ComplexType>):Expr {
		final converted = toExpr(t, toComplexType);
		final kind:TypedExprDef = t.expr;
		final needsParens = switch kind {
			case TCast(_, null) | TBinop(_, _, _) | TUnop(_, _, _) | TIf(_, _, _) | TFunction(_) | TWhile(_, _, _) | TFor(_, _, _) | TTry(_, _) | TThrow(_) |
				TReturn(_) | TVar(_, _) | TMeta(_, _):
				true;
			case TConst(TInt(_)) | TConst(TFloat(_)):
				forField;
			case _:
				false;
		};
		return needsParens ? {expr: EParenthesis(converted), pos: converted.pos} : converted;
	}

	static function toBinopChildExpr(child:TypedExpr, parentPrec:Int, isRight:Bool, rightAssoc:Bool, toComplexType:Type->Null<ComplexType>):Expr {
		final converted = toExpr(child, toComplexType);
		final kind:TypedExprDef = child.expr;
		final needsParens = switch kind {
			case TBinop(childOp, _, _):
				final childPrec = binopPrecedence(childOp);
				if (childPrec < parentPrec) true; else if (childPrec == parentPrec) (rightAssoc ? !isRight : isRight); else false;
			case TIf(_, _, _) | TFunction(_) | TWhile(_, _, _) | TFor(_, _, _) | TTry(_, _) | TThrow(_) | TReturn(_) | TVar(_, _) | TCast(_, null) |
				TMeta(_, _):
				true;
			case _:
				false;
		};
		return needsParens ? {expr: EParenthesis(converted), pos: converted.pos} : converted;
	}

	static function toUnopChildExpr(child:TypedExpr, op:Unop, postFix:Bool, toComplexType:Type->Null<ComplexType>):Expr {
		final converted = toExpr(child, toComplexType);
		final kind:TypedExprDef = child.expr;
		final needsParens = switch kind {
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
		return needsParens ? {expr: EParenthesis(converted), pos: converted.pos} : converted;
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

	static function toExprList(items:Array<TypedExpr>, toComplexType:Type->Null<ComplexType>):Array<Expr> {
		final out:Array<Expr> = [];
		for (item in items)
			out.push(toExpr(item, toComplexType));
		return out;
	}

	static function fieldAccessName(fa:FieldAccess):String {
		return switch fa {
			case FInstance(_, _, cf) | FStatic(_, cf) | FAnon(cf) | FClosure(_, cf): cf.get().name;
			case FDynamic(s): s;
			case FEnum(_, ef): ef.name;
		};
	}

	static function moduleTypeToExpr(m:ModuleType, pos:Position):Expr {
		final base = baseTypeOf(m);
		final segments = qualifiedExprSegments(base);
		var current:Expr = {expr: EConst(CIdent(segments[0])), pos: pos};
		var index = 1;
		while (index < segments.length) {
			current = {expr: EField(current, segments[index], Normal), pos: pos};
			index++;
		}
		return current;
	}

	static function moduleTypeToComplexType(m:ModuleType, toComplexType:Type->Null<ComplexType>):ComplexType {
		final base = baseTypeOf(m);
		return TPath(baseTypeToTypePath(base, [], toComplexType));
	}

	static function baseTypeOf(m:ModuleType):BaseType {
		return switch m {
			case TClassDecl(c): c.get();
			case TEnumDecl(e): e.get();
			case TTypeDecl(d): d.get();
			case TAbstract(a): a.get();
		};
	}

	static function qualifiedExprSegments(base:BaseType):Array<String> {
		if (base.isPrivate)
			return [base.name];
		final segments = base.pack.copy();
		final moduleName = lastDotSegment(base.module);
		if (moduleName.length > 0 && moduleName != base.name && moduleName != "StdTypes")
			segments.push(moduleName);
		segments.push(base.name);
		return segments;
	}

	static function classTypeToTypePath(cls:ClassType, params:Array<Type>, toComplexType:Type->Null<ComplexType>):TypePath {
		return baseTypeToTypePath(cls, params, toComplexType);
	}

	static function baseTypeToTypePath(base:BaseType, params:Array<Type>, toComplexType:Type->Null<ComplexType>):TypePath {
		final typeParams:Array<TypeParam> = [];
		var allParamsValid = true;
		for (param in params) {
			final ct = toComplexTypeSafe(param, toComplexType);
			if (ct == null) {
				allParamsValid = false;
				break;
			}
			typeParams.push(TPType(ct));
		}
		final finalParams = allParamsValid ? typeParams : [];
		if (base.isPrivate)
			return {
				pack: [],
				name: base.name,
				sub: null,
				params: finalParams
			};
		final moduleName = lastDotSegment(base.module);
		final useSub = moduleName.length > 0 && moduleName != base.name && moduleName != "StdTypes";
		return {
			pack: base.pack.copy(),
			name: useSub ? moduleName : base.name,
			sub: useSub ? base.name : null,
			params: finalParams
		};
	}

	static function lastDotSegment(path:String):String {
		if (path == null || path.length == 0)
			return "";
		final dot = path.lastIndexOf(".");
		return dot < 0 ? path : path.substr(dot + 1);
	}

	/**
		Convert `t` to a `ComplexType` via `toComplexType`, returning `null` for `null`
		or unbound monomorphs without making an unnecessary host RPC.
	**/
	static function toComplexTypeSafe(t:Null<Type>, toComplexType:Type->Null<ComplexType>):Null<ComplexType> {
		if (t == null)
			return null;
		final nonNull:Type = t;
		switch nonNull {
			case TMono(r):
				if (r == null || r.get() == null)
					return null;
			case _:
		}
		return toComplexType(nonNull);
	}
}
