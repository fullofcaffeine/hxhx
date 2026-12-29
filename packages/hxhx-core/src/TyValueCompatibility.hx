/**
	Prove a written value boundary without changing its source type or caller inference.
	Fields and source annotations share directional assignment, declared conversions,
	caller bounds, and structural compatibility. The caller owns untyped permissions
	and unresolved-input handling; this query does not execute a selected conversion.
 */
function accepts(index:TyperIndex, expected:TyType, actual:TyType, expression:HxExpr):Bool {
	if (!TyStructuralArgument.literalFits(expression, expected))
		return false;
	final basic = TyAssignmentCompatibility.classify(expected, actual, Unchecked);
	if (basic != Unknown)
		return basic == Compatible || convertsApplied(index, expected, actual);
	if (expected.isNullable() || actual.isNullable())
		return accepts(index, expected.unwrapNull(), actual.unwrapNull(), expression);
	if (actual.isAnonymous() && TyImplicitConversionPlan.satisfiesParameterizedDynamic(index, expected, actual))
		return true;
	if (TyAbstractMethodConversion.select(index, expected, actual) != null)
		return true;
	final conversion = TyImplicitConversionPlan.select(index, expected, actual);
	if (conversion != null && conversion.canConvertAbstractValue()) {
		final via = conversion.getViaType();
		if (via != null && !TyStructuralArgument.literalFits(expression, via))
			return false;
		return true;
	}
	if (actual.isTypeParameter() && index != null)
		return TyCallerConstraintProof.accepts(expected, actual, index.getParameterBounds, (target, bound) -> accepts(index, target, bound, expression));
	final proof = new TyInferenceSolver("value-assignment");
	return TyStructuralConstraint.constrain(index, proof, TyInferenceSolver.fromType(actual), expected);
}

/** Invariant arguments can disagree even though the abstract explicitly
	converts the whole application. No conversion runs inside a container. */
function convertsApplied(index:TyperIndex, expected:TyType, actual:TyType):Bool {
	final target = TyAliasExpansion.revealNonNullable(expected);
	final source = TyAliasExpansion.revealNonNullable(actual);
	if (target.getTypeArguments().length == 0 || !TyMethodGenericBinding.sameTypeConstructor(target, source))
		return false;
	final plan = TyImplicitConversionPlan.select(index, target, source);
	return (plan != null && plan.canConvertAbstractValue()) || TyAbstractMethodConversion.select(index, target, source) != null;
}
