/**
	A written abstract destination can constrain an unfinished source value through
	its declared input headers. Keep the source's own inference variables and try
	headers in declaration order. Each attempt owns a fork, and the existing
	conversion planner must prove that the selected route preserves representation.
	A Dynamic input records a deferred fallback, so later concrete uses still win.
 */
function constrain(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, destination:TyType, ?expression:HxExpr):Bool {
	final expected = TyAliasExpansion.revealNonNullable(destination);
	final identity = expected.getNominalIdentity();
	final owner = identity == null || index == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
	if (owner == null || owner.getTypeParameterIds().length != expected.getTypeArguments().length)
		return false;
	final bindings = TyTypeSubstitution.bind(owner.getTypeParameterIds(), expected.getTypeArguments(), identity.getCanonicalName());
	for (header in owner.getImplicitFromTypes()) {
		final candidate = solver.fork();
		final declared = TyTypeSubstitution.apply(header, bindings);
		final callback = TyAliasExpansion.revealNonNullable(declared);
		if (declared.isDynamic()) {
			candidate.observeDynamicUse(actual, true);
		} else if (callback.isFunction() && isFunctionLiteral(expression)) {
			// Omitted parameters enter the literal's body as nullable values.
			final signature = TyImplicitConversionPlan.callbackStorage(callback);
			if (!candidate.constrain(actual, TyInferenceSolver.fromType(signature),
				(receiver, name) -> callbackMember(index, candidate, callback, receiver, name)))
				continue;
		} else {
			final projected = TyInferenceNominalContext.view(index, actual, declared);
			if (projected == null
				|| !(declared.isAnonymous() ? TyStructuralConstraint.constrain(index, candidate, projected,
					declared) : TyStructuralConstraint.constrainNominalAssignment(index, candidate, projected, declared)))
				continue;
		}
		final source = candidate.previewDynamicUses(actual);
		if (source.hasUnknownComponent())
			continue;
		final conversion = TyImplicitConversionPlan.select(index, expected, source);
		if (conversion == null || !conversion.isRepresentationPreservingAbstractConversion())
			continue;
		solver.commit(candidate);
		return true;
	}
	return false;
}

private function isFunctionLiteral(expression:Null<HxExpr>):Bool {
	if (expression == null)
		return false;
	return switch expression {
		case ESourceFunction(_, _, _, _) | ELambda(_, _, _): true;
		case EParenthesized(inner, _) | EPrivateAccess(inner, _): isFunctionLiteral(inner);
		default: false;
	};
}

/**
	A function literal can read a property of its contextual parameter even when that
	parameter is an abstract. Resolve the read against the applied parameter while
	checking this header on its own fork. A stored function has no such context, and
	the abstract still cannot satisfy an arbitrary anonymous record by its fields.
 */
private function callbackMember(index:TyperIndex, solver:TyInferenceSolver, callback:TyType, receiver:TyInferenceTerm, name:String):Null<TyInferenceTerm> {
	final ordinary = TyStructuralConstraint.inferredMember(index, receiver, name);
	if (ordinary != null)
		return ordinary;
	final type = solver.preview(receiver);
	final identity = type.getNominalIdentity();
	final owner = identity == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
	if (owner == null || type.hasUnknownComponent())
		return null;
	final field = owner.fieldInfo(name);
	if (field == null || field.getIsStatic() || !field.getIsPublic() || field.getPropertyGet() == "never" || field.getPropertyGet() == "null")
		return null;
	for (parameter in callback.getFunctionArguments())
		if (parameter.unwrapNull().getSemanticKey() == type.getSemanticKey())
			return TyInferenceSolver.fromType(TyNominalApplication.fieldType(index, field, type));
	return null;
}
