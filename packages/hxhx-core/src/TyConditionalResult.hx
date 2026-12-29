/**
	Join alternative expression values without losing a branch that produces null.
	Ordinary unification also serves assignment compatibility and can accept a
	null literal for a non-null branch type. A conditional needs storage for
	either actual value, so it retains nullable presence in its selected result.
	When unrelated branch identities prevent a join, a declared result can select
	existing abstract conversions for both branches. Dynamic values do not gain a
	conversion from that context. Typed branch construction materializes the selected
	conversions; this function introduces no target operation or numeric rule.
 */
function join(left:TyType, right:TyType, ?expected:TyType, ?index:TyperIndex):Null<TyType> {
	var selected = TyType.unifyMin(left, right);
	if ((selected == null || selected.isDynamic())
		&& expected != null
		&& index != null
		&& !expected.isUnknown()
		&& !expected.isDynamic()
		&& !expected.isVoid()
		&& converts(left, expected, index)
		&& converts(right, expected, index))
		selected = expected;
	// Unification has no rule for a `Function` branch beside a plain function
	// value. A declared `Function` result holds either, so it stays the result.
	if ((selected == null || selected.isDynamic())
		&& TyFunctionConstraint.isFunctionConstraint(expected)
		&& isFunctionBranch(left)
		&& isFunctionBranch(right))
		selected = expected;
	if (selected == null || selected.isNullLiteral() || selected.isNullable() || selected.isDynamic() || selected.isVoid() || selected.isNoNormalCompletion())
		return selected;
	return left.isNullLiteral() || right.isNullLiteral() ? TyType.nullable(selected) : selected;
}

/**
	The non-null arm of a direct null test can supply an empty literal's element
	type. Only a stored field of the same local is stable across the two reads.
	A getter or repeated call could return a different array on its second read.
**/
function arrayPeer(condition:HxExpr, branch:HxExpr, type:TyType, whenTrue:Bool, scope:TyFunctionEnv):TyType {
	if (!type.isNullable() || TypedArrayLiteral.elementType(type) == null)
		return type;
	return switch [condition, branch] {
		case [EBinop(op, EField(EIdent(owner), field), ENull), EField(EIdent(other), read)]
			if (op == (whenTrue ? "!=" : "==") && owner == other && field == read):
			final resolved = TyStructuralFieldRead.resolveField(scope.resolveLocal(owner), field);
			if (resolved == null)
				return type;
			switch resolved.kind {
				case Variable(_, "" | "default", _): type.unwrapNull();
				case _: type;
			}
		case _: type;
	}
}

private function isFunctionBranch(type:TyType):Bool
	return TyFunctionConstraint.isFunctionConstraint(type) || TyFunctionConstraint.isFunctionValue(type);

/** Equal backing storage is insufficient: an abstract must declare the selected conversion. */
function converts(source:TyType, target:TyType, index:TyperIndex):Bool {
	if (source.isUnknown() || source.isDynamic() || source.isVoid())
		return false;
	if (source.getSemanticKey() == target.getSemanticKey())
		return true;
	final storage = TyImplicitConversionPlan.select(index, target, source);
	return (storage != null && storage.isRepresentationPreservingAbstractConversion())
		|| TyAbstractMethodConversion.select(index, target, source) != null;
}
