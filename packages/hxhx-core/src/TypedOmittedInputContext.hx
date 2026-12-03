/**
	Convert a proven unresolved input or open-function-result call value for a Dynamic consumer
	without changing its declaration. Sealed inference follows local aliases and field projections,
	and a direct call to a proven `(...)->?` function produces an open result; an arbitrary
	Unknown expression or missing compiler fact supplies no such proof.
 */
function convert(source:HxExpr, value:TypedExpr, expected:Null<TyType>, environment:Null<TyFunctionEnv>):TypedExpr {
	if (expected == null || !expected.isDynamic() || !value.getType().isUnknown() || environment == null)
		return value;
	final openFunctionCall = value.getTag() == Call
		&& value.getExpressions().length > 0
		&& value.getExpressions()[0].getType().isFunction()
		&& value.getExpressions()[0].getType().getFunctionReturn().isUnknown();
	if (!openFunctionCall && !environment.getInference().isUnresolvedInput(source, environment))
		return value;
	return TypedExpr.castValue(value, expected.getDisplay(), expected, value.getPosition());
}
