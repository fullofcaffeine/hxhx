/**
	Resolve extern indexing through the exact standard interface. Inherited edges
	substitute each declaration's own parameters before selecting the element.
	Abstract array-access operators are a separate contract.
 */
function element(index:TyperIndex, receiver:TyType):Null<TyType> {
	final actual = TyAliasExpansion.revealNonNullable(receiver);
	// A rigid parameter can inherit an element type from a bound just as it inherits methods.
	if (actual.isTypeParameter() && index != null)
		for (name in ["Array", "StdTypes.ArrayAccess"]) {
			final owner = index.getByFullName(name) ?? continue;
			final bindings = TyNominalApplication.receiverBindings(index, owner, actual) ?? continue;
			return bindings.get(TyNominalApplication.parameterIds(owner)[0].getCanonicalKey());
		}
	final contract = TyNominalAncestor.view(index, actual, new TyNominalTypeId("StdTypes.ArrayAccess"));
	if (contract == null)
		return null;
	final arguments = contract.getTypeArguments();
	return arguments.length == 1 ? arguments[0] : null;
}

/** Only dynamic storage and still-open inference variables can defer the array contract. */
function isOpen(receiver:TyType, expression:HxExpr, scope:TyFunctionEnv):Bool {
	final actual = TyAliasExpansion.revealNonNullable(receiver);
	return actual.isDynamic()
		|| TyImplicitConversionPlan.dynamicElementType(actual) != null
		|| actual.isUnknown()
		|| actual.isOpenMethodParameter()
		|| scope.getInference().isOpenStructuralVariable(expression, actual, scope);
}
