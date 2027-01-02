/**
	Retain the first applicable signature from one authored metadata-overload
	group. The primary declaration comes first, followed by its metadata order.
	Separate overload declarations have separate implementation owners and still
	participate in ordinary specificity and ambiguity checks. Call this only after
	a candidate passes its argument and constraint checks; rejected candidates
	must not prevent later alternatives from being considered.
 */
function accept(declaration:Null<TyDeclarationInfo>, selected:Array<TyDeclarationInfo>):Bool {
	if (declaration == null)
		return true;
	final owner = declaration.getImplementation();
	if (selected.indexOf(owner) >= 0)
		return false;
	selected.push(owner);
	return true;
}

/**
	A direct metadata call may pass a callback to a Haxe body when only the
	callback's view of its inputs changes. The primary supplies those values,
	so the selected callback must read the same storage or an erased abstract
	view. No packing, result conversion or method-value adapter is implied.
**/
function callbackImplementation(declaration:TyDeclarationInfo, index:TyperIndex, result:TyType, staticTarget:Bool):Null<TyDeclarationInfo> {
	final primary = declaration.getImplementation();
	if (primary == declaration || !primary.getHasBody())
		return null;
	final selected = declaration.getSignature();
	final body = primary.getSignature();
	if (index == null
		|| primary.getIsDynamic()
		|| primary.getIsInline()
		|| primary.getTypeParameterIds().length != 0
		|| declaration.getTypeParameterIds().length != 0
		|| body.getArgs().length != selected.getArgs().length
		|| result.hasUnknownComponent()
		|| selected.getReturnType().getSemanticKey() != result.getSemanticKey()
		|| index.getMethodBodyResults().result(primary).getSemanticKey() != result.getSemanticKey())
		return null;
	var changed = false;
	for (slot in 0...body.getArgs().length) {
		if (body.getArgOptional()[slot] || selected.getArgOptional()[slot] || body.getArgRest()[slot] || selected.getArgRest()[slot])
			return null;
		final from = body.getArgs()[slot];
		final to = selected.getArgs()[slot];
		if (from.hasUnknownComponent() || to.hasUnknownComponent() || from.hasTypeParameter() || to.hasTypeParameter())
			return null;
		if (from.getSemanticKey() == to.getSemanticKey())
			continue;
		if (from.isDynamic() && to.isFunction()) {
			changed = true;
			continue;
		}
		if (!from.isFunction() || !to.isFunction())
			return null;
		final originalResult:TyType = from.getFunctionReturn() ?? return null;
		final callbackResult:TyType = to.getFunctionReturn() ?? return null;
		if (originalResult.getSemanticKey() != callbackResult.getSemanticKey())
			return null;
		final supplied = from.getFunctionParameters();
		final received = to.getFunctionParameters();
		if (supplied.length != received.length)
			return null;
		for (i in 0...supplied.length) {
			final source = supplied[i];
			final destination = received[i];
			if (source.isOptional || destination.isOptional || source.isRest || destination.isRest)
				return null;
			if (source.type.getSemanticKey() == destination.type.getSemanticKey())
				continue;
			final storage:TyType = TyAbstractConversionViews.underlyingStorage(index, destination.type) ?? return null;
			// A Dynamic<T> view cannot box a basic value supplied by a static callback.
			if (storage.getSemanticKey() != source.type.getSemanticKey()
				&& (TyImplicitConversionPlan.dynamicElementType(storage) == null
					|| (staticTarget && TyBasicNullArgument.requiresValue(source.type, false, index))))
				return null;
			changed = true;
		}
	}
	return changed ? primary : null;
}
