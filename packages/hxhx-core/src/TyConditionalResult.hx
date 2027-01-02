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
function join(left:TyType, right:TyType, ?expected:TyType, ?index:TyperIndex, fresh:Bool = false):Null<TyType> {
	var selected = minimum(left, right, index, fresh);
	if (selected == null && expected != null && expected.isDynamic())
		return expected;
	if ((selected == null || selected.isDynamic()) && fitsDeclaredResult(left, right, expected, index))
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

/** An optional value of the declared type needs no conversion when the other arm uses a conversion method. */
private function fitsDeclaredResult(left:TyType, right:TyType, destination:Null<TyType>, context:Null<TyperIndex>):Bool {
	final expected = destination ?? return false;
	final index = context ?? return false;
	if (expected.isUnknown() || expected.isDynamic() || expected.isVoid())
		return false;
	function fits(source:TyType):Bool {
		return (source.isNullable() && TyAssignmentCompatibility.sameType(source.unwrapNull(), expected))
			|| TyStructuralArgument.compatibility(index, expected, source) == Compatible
			|| converts(source, expected, index);
	}
	return fits(left) && fits(right);
}

/** A compatible property or method may provide a common view even when the field kinds differ. */
function minimum(left:TyType, right:TyType, index:TyperIndex, fresh:Bool):Null<TyType> {
	final joined = TyType.unifyMin(left, right, fresh);
	if (joined != null || index == null)
		return joined;
	final a = TyAliasExpansion.revealNonNullable(left);
	final b = TyAliasExpansion.revealNonNullable(right);
	if (!a.isAnonymous() || !b.isAnonymous())
		return null;
	for (field in a.getAnonymousFields()) {
		final peer = TyStructuralFieldRead.resolveField(b, field.name) ?? continue;
		if (field.kind.match(Variable(true, _, _)) != peer.kind.match(Variable(true, _, _)))
			return null;
	}
	final leftNullable = TyAliasExpansion.reveal(left).isNullable();
	final rightNullable = TyAliasExpansion.reveal(right).isNullable();
	final nullable = leftNullable || rightNullable;
	if (TyStructuralArgument.compatibility(index, a, b) == Compatible)
		return nullable && !leftNullable ? TyType.nullable(left) : left;
	return TyStructuralArgument.compatibility(index, b, a) == Compatible ? (nullable
		&& !rightNullable ? TyType.nullable(right) : right) : null;
}

function checkRecordConflict(left:TyType, right:TyType, ctx:TyperContext, position:HxPos):Void {
	if (TyAliasExpansion.revealNonNullable(left).isAnonymous() && TyAliasExpansion.revealNonNullable(right).isAnonymous())
		throw new TyperError(ctx.getFilePath(), position, right.getDisplay() + " is not compatible with " + left.getDisplay());
}

/** A failed join must not erase a known scalar/array or invariant element conflict. */
function checkArrayConflict(left:TyType, right:TyType, ctx:TyperContext, position:HxPos):Void {
	checkRecordConflict(left, right, ctx, position);
	if (!TyAliasExpansion.reveal(left).isNullable() && !TyAliasExpansion.reveal(right).isNullable())
		return;
	final a = TyAliasExpansion.revealNonNullable(left);
	final b = TyAliasExpansion.revealNonNullable(right);
	function array(type:TyType):Bool {
		final id = type.getNominalIdentity();
		return id != null && id.getCanonicalName() == "Array";
	}
	final index = ctx.getIndex();
	final conflict = if (array(a) && array(b)) {
		TyType.isConcreteJoinPeer(a)
		&& TyType.isConcreteJoinPeer(b)
		&& TyAssignmentCompatibility.classify(a, b, Unchecked) != Compatible
		&& TyAssignmentCompatibility.classify(b, a, Unchecked) != Compatible
		&& !TyStructuralConstraint.assignsNominalArguments(index, a, b)
		&& !TyStructuralConstraint.assignsNominalArguments(index, b, a);
	} else {
		(array(a) && conflictsWithArray(a, b, index)) || (array(b) && conflictsWithArray(b, a, index));
	};
	if (conflict)
		throw new TyperError(ctx.getFilePath(), position, right.getDisplay() + " is not compatible with " + left.getDisplay());
}

/**
	A failed minimum join alone cannot rule out a structural match or an abstract conversion.
	Probe an empty literal with a private element variable so checking a case never binds the source.
**/
private function conflictsWithArray(array:TyType, other:TyType, index:TyperIndex):Bool {
	if (!TyType.isConcreteJoinPeer(other))
		return false;
	final probe = new TyInferenceSolver("conditional-array-peer");
	final identity = array.getNominalIdentity() ?? return false;
	final term = TyType.isConcreteJoinPeer(array) ? TyInferenceSolver.fromType(array) : TyInferenceTerm.Nominal(identity, [probe.fresh()]);
	if (other.isTypeParameter()) {
		final parameter = other.getTypeParameterIdentity() ?? return false;
		for (bound in index.getParameterBounds(parameter))
			if (TyStructuralConstraint.constrainExact(index, probe, term, TyAliasExpansion.revealNonNullable(bound)))
				return false;
		return true;
	}
	if (other.isAnonymous())
		return !TyStructuralConstraint.constrain(index, probe, term, other);
	// Inferred branches can share declared storage. Only a written destination selects a conversion method.
	return !TyInferenceAbstractDestination.constrain(index, probe, term, other) && !TyInferenceAbstractOutput.constrain({
		index: index,
		solver: probe,
		actual: other,
		expected: array,
		term: _ -> term
	});
}

/**
	An empty case can make the running join Dynamic. Check the original cases
	against every nullable peer, visiting each pair only once.
**/
function checkSwitchArrayConflicts(types:Array<TyType>, ctx:TyperContext, position:HxPos):Void {
	final peers = [
		for (type in types)
			TyAliasExpansion.reveal(type).isNullable() && TyType.isConcreteJoinPeer(type)
	];
	for (i in 0...types.length)
		if (peers[i])
			for (j in 0...types.length)
				if (types[i] != types[j] && (j > i || !peers[j]))
					checkArrayConflict(types[i], types[j], ctx, position);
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

/** Only control expressions need to know that their branch values are discarded. */
function discarded(expr:HxExpr):Null<TyType> {
	return switch expr {
		case EParenthesized(inner, _) | EPrivateAccess(inner, _): discarded(inner);
		case ESourceIf(_, _, _, _) | ETernary(_, _, _) | ESwitch(_, _, _) | ESourceGroup(_, _): TyType.fromHintText("Void");
		case _: null;
	};
}
