package reflaxe.ocaml.lowered;

#if (macro || reflaxe_runtime)
import haxe.macro.Type.TypedExpr;
import haxe.macro.Type.EnumType;

/**
	Conservative structural facts about function-local Haxe control flow.

	A switch without a default must cover the exact declared enum indices.
	These checks only recognize final typed-tree shapes whose every
	visible branch ends in an explicit source-level transfer. Call planning uses
	the narrower return-only fact; catch lowering also admits explicit throws
	because both transfers remain target-polymorphic in generated OCaml.
**/
class OcamlControlFlowFacts {
	/** Whether every structurally visible path ends in an explicit Haxe return. */
	public static function definitelyReturns(expression:TypedExpr):Bool {
		return definitelyTransfers(expression, false);
	}

	/** Whether every structurally visible path ends in an explicit return or throw. */
	public static function definitelyReturnsOrThrows(expression:TypedExpr):Bool {
		return definitelyTransfers(expression, true);
	}

	static function definitelyTransfers(expression:TypedExpr, allowThrow:Bool):Bool {
		return switch (expression.expr) {
			case TReturn(_):
				true;
			case TThrow(_):
				allowThrow;
			case TParenthesis(inner) | TMeta(_, inner) | TCast(inner, _):
				definitelyTransfers(inner, allowThrow);
			case TBlock(expressions): expressions.length > 0 && definitelyTransfers(expressions[expressions.length - 1], allowThrow);
			case TIf(_, thenExpression, elseExpression): elseExpression != null && definitelyTransfers(thenExpression,
					allowThrow) && definitelyTransfers(elseExpression, allowThrow);
			case TSwitch(subject, cases, defaultExpression): cases.length > 0 && Lambda.foreach(cases,
					entry -> definitelyTransfers(entry.expr,
						allowThrow)) && (defaultExpression != null ? definitelyTransfers(defaultExpression, allowThrow) : exhaustiveIndex(subject, cases));
			case TTry(tryExpression, catches): definitelyTransfers(tryExpression,
					allowThrow) && catches.length > 0 && Lambda.foreach(catches, entry -> definitelyTransfers(entry.expr, allowThrow));
			case _:
				false;
		}
	}

	static function exhaustiveIndex(subject:TypedExpr, cases:Array<{values:Array<TypedExpr>, expr:TypedExpr}>):Bool {
		return switch (subject.expr) {
			case TParenthesis(inner) | TMeta(_, inner): exhaustiveIndex(inner, cases);
			case TEnumIndex({t: TEnum(reference, _)}): coversEnum(reference.get(), cases);
			case _: false;
		};
	}

	/** Use the same index coverage for statement results and emitted match defaults. */
	public static function coversEnum(owner:EnumType, cases:Array<{values:Array<TypedExpr>, expr:TypedExpr}>):Bool {
		if (owner.names.length == 0)
			return false;
		final covered:Map<Int, Bool> = [];
		for (branch in cases)
			for (value in branch.values)
				switch (value.expr) {
					case TConst(TInt(index)):
						covered.set(index, true);
					case _:
						return false;
				}
		for (name in owner.names) {
			final field = owner.constructs.get(name);
			if (field == null || !covered.exists(field.index))
				return false;
		}
		return true;
	}
}
#end
