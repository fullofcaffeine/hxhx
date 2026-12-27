package reflaxe.ocaml.ast;

#if (macro || reflaxe_host)
import haxe.macro.Type.TypedExpr;
#end

/**
	Preserves Haxe left-to-right argument evaluation order on direct OCaml calls.

	Why this boundary exists:
	- Haxe specifies that call and constructor arguments evaluate strictly from
	  left to right (`arg0`, then `arg1`, then `arg2`).
	- OCaml native and bytecode compilers evaluate multi-argument applications
	  (`f a0 a1 a2`) right to left (`a2`, then `a1`, then `a0`).
	- Sealed calls lowered through `OcamlCallPlan` already bind every argument in
	  source order. Unplanned constructor (`TNew`), `super(...)`, and fallback
	  static/instance calls emit `OcamlExpr.EApp` directly; when an earlier
	  argument mutates state read by a later argument (for example
	  `new HxTypeSyntax(TypePath(segs, typeArguments()), pos, end)` where
	  `typeArguments()` advances `this.end`), right-to-left evaluation reads the
	  stale value before the mutation runs.
	- `apply` leaves pure calls untouched (avoiding noise in emitted OCaml) and
	  binds every argument with nested `let` bindings in source order whenever an
	  effectful argument can interact with another non-constant argument.
**/
class OcamlCallEvaluationOrder {
	#if (macro || reflaxe_host)
	static function unwrapPureWrappers(e:TypedExpr):TypedExpr {
		var cur = e;
		while (cur != null) {
			switch (cur.expr) {
				case TParenthesis(inner) | TMeta(_, inner):
					cur = inner;
				case TCast(inner, null):
					cur = inner;
				case _:
					return cur;
			}
		}
		return cur;
	}

	/** Reports whether `e` neither mutates state nor depends on mutable locals or fields. */
	static function isImmutableValueExpr(e:TypedExpr):Bool {
		if (e == null)
			return true;
		return switch (unwrapPureWrappers(e).expr) {
			case TConst(_) | TTypeExpr(_) | TFunction(_): true;
			case _: false;
		};
	}

	/** Reports whether `e` cannot mutate state (though it may still read mutable state). */
	static function isPureReadOnlyExpr(e:TypedExpr):Bool {
		if (e == null)
			return true;
		return switch (unwrapPureWrappers(e).expr) {
			case TConst(_) | TTypeExpr(_) | TFunction(_) | TLocal(_): true;
			case TField(target, _): isPureReadOnlyExpr(target);
			case TArray(target, index): isPureReadOnlyExpr(target) && isPureReadOnlyExpr(index);
			case _: false;
		};
	}

	/**
		Reports whether evaluating `sourceArgs` right-to-left can differ from Haxe's
		left-to-right order.

		Order is observable when at least one argument may have side effects and at
		least one other argument is not an immutable constant, type, or function
		expression.
	**/
	public static function needsLeftToRightSequencing(sourceArgs:Null<Array<TypedExpr>>):Bool {
		if (sourceArgs == null || sourceArgs.length < 2)
			return false;
		var effectfulCount = 0;
		var nonImmutableCount = 0;
		for (arg in sourceArgs) {
			if (!isImmutableValueExpr(arg))
				nonImmutableCount++;
			if (!isPureReadOnlyExpr(arg))
				effectfulCount++;
		}
		return effectfulCount >= 2 || (effectfulCount >= 1 && nonImmutableCount >= 2);
	}

	/**
		Builds `fn arg0 arg1 ...`, binding arguments left to right when
		`needsLeftToRightSequencing(sourceArgs)` holds.
	**/
	public static function apply(fn:OcamlExpr, sourceArgs:Null<Array<TypedExpr>>, builtArgs:Array<OcamlExpr>, freshTmp:String->String,
			prefix:String = "call_arg"):OcamlExpr {
		if (builtArgs.length <= 1 || !needsLeftToRightSequencing(sourceArgs))
			return OcamlExpr.EApp(fn, builtArgs);
		final names = [for (index in 0...builtArgs.length) freshTmp(prefix + "_" + index)];
		var result = OcamlExpr.EApp(fn, [for (name in names) OcamlExpr.EIdent(name)]);
		var index = names.length;
		while (index > 0) {
			index--;
			result = OcamlExpr.ELet(names[index], builtArgs[index], result, false);
		}
		return result;
	}
	#end
}
