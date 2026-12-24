/**
	Choose storage for an authored try expression from its completing branches.

	A Dynamic branch can flow into a concrete branch's type. Keep that concrete
	type and record its conversion in the typed tree, before target generation.
	An abrupt branch contributes no value; two Dynamic branches stay Dynamic.
 */
function select(current:TyType, handler:TyType, ?expected:TyType, ?index:TyperIndex):TyType {
	if (!current.isNoNormalCompletion() && !handler.isNoNormalCompletion()) {
		if (current.isDynamic() && !handler.isUnknown())
			return handler;
		if (handler.isDynamic() && !current.isUnknown())
			return current;
	}
	var joined = TyConditionalResult.join(current, handler, expected, index);
	// Upstream Haxe 4.3.7 checks `unify(current, handler)` before `unify(handler, current)`
	// when joining try/catch branches without an expected type (so `try arr catch bag` yields
	// `Bag`, while `try bag catch arr` yields `Array<Int>`). Preserve nullability if the
	// converted branch was nullable.
	if ((joined == null || joined.isDynamic())
		&& index != null
		&& !current.isNoNormalCompletion()
		&& !handler.isNoNormalCompletion()) {
		if (!handler.isUnknown()
			&& !handler.isDynamic()
			&& !handler.isVoid()
			&& TyConditionalResult.converts(current, handler, index)) {
			joined = (current.isNullable() || current.isNullLiteral()) && !handler.isNullable() ? TyType.nullable(handler) : handler;
		} else if (!current.isUnknown()
			&& !current.isDynamic()
			&& !current.isVoid()
			&& TyConditionalResult.converts(handler, current, index)) {
			joined = (handler.isNullable() || handler.isNullLiteral()) && !current.isNullable() ? TyType.nullable(current) : current;
		}
	}
	return joined == null ? TyType.fromHintText("Dynamic") : joined;
}

/** Whether one try/catch branch directly fits the final joined storage type without chained conversions. */
function branchDirectlyFits(branch:TyType, result:TyType, index:Null<TyperIndex>):Bool {
	if (branch.isNoNormalCompletion() || branch.isDynamic() || branch.isUnknown() || result.isDynamic() || result.isUnknown() || result.isVoid())
		return true;
	if (TyType.unifyMin(branch, result) != null)
		return true;
	return index != null && TyConditionalResult.converts(branch, result, index);
}

/** Preserve the selected operand once, adding only the required concrete result conversion. */
function convertBranch(value:TypedExpr, result:TyType):TypedExpr {
	if (!value.getType().isDynamic()
		|| result.isUnknown()
		|| result.isDynamic()
		|| result.isNoNormalCompletion()
		|| result.isVoid())
		return value;
	return TypedExpr.castValue(value, result.getCanonicalDisplay(), result, value.getPosition());
}
