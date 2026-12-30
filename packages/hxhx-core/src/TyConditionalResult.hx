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
	if (selected == null && expected != null && expected.isDynamic())
		return expected;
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

/** A failed join must not erase a known scalar/array or invariant element conflict. */
function checkArrayConflict(left:TyType, right:TyType, ctx:TyperContext, position:HxPos):Void {
	if (!TyAliasExpansion.reveal(left).isNullable() && !TyAliasExpansion.reveal(right).isNullable())
		return;
	final a = TyAliasExpansion.revealNonNullable(left);
	final b = TyAliasExpansion.revealNonNullable(right);
	function array(type:TyType):Bool {
		final id = type.getNominalIdentity();
		return id != null && id.getCanonicalName() == "Array";
	}
	final both = array(a) && array(b);
	final conflict = both ? TyType.isConcreteJoinPeer(a)
		&& TyType.isConcreteJoinPeer(b)
		&& TyAssignmentCompatibility.classify(a, b, Unchecked) != Compatible
		&& TyAssignmentCompatibility.classify(b, a,
			Unchecked) != Compatible : (array(a) && TyType.isConcreteJoinPeer(b)) || (array(b) && TyType.isConcreteJoinPeer(a));
	if (conflict)
		throw new TyperError(ctx.getFilePath(), position, right.getDisplay() + " is not compatible with " + left.getDisplay());
}

/**
	An empty case can make the running join Dynamic. Check the original cases
	against the nullable peer before that fallback can hide a later conflict.
**/
function checkSwitchArrayConflicts(types:Array<TyType>, ctx:TyperContext, position:HxPos):Void {
	for (peer in types)
		if (TyAliasExpansion.reveal(peer).isNullable() && TyType.isConcreteJoinPeer(peer)) {
			for (other in types)
				if (other != peer)
					checkArrayConflict(peer, other, ctx, position);
			return;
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
