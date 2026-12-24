/**
	Apply a receiver's exact nominal arguments to its declared member signature.
	For example, Box<String>.get returns String even though the declaration uses T.
	The original signature remains the declaration lookup key; this copy is only
	for argument checking and result typing.
 */
function signature(index:TyperIndex, owner:TyNominalInfo, receiver:TyType, member:TyFunSig):TyFunSig {
	final declaration = owner.declarationForSignature(member);
	final effective = declaration == null || index == null ? member : index.getMethodBodyResults().signature(declaration);
	final bindings = receiverBindings(index, owner, receiver);
	if (bindings == null)
		return effective;
	return new TyFunSig(effective.getName(), effective.getIsStatic(), effective.getArgNames(), [
		for (argument in effective.getArgs())
			TyTypeSubstitution.apply(argument, bindings)
	],
		effective.getArgOptional(), effective.getArgRest(), TyTypeSubstitution.apply(effective.getReturnType(), bindings), effective.getPos());
}

/** Bounds and signatures must substitute the same exact receiver and ancestor application. */
function applyType(index:TyperIndex, owner:TyNominalInfo, receiver:TyType, type:TyType):TyType {
	final bindings = receiverBindings(index, owner, receiver);
	return bindings == null ? type : TyTypeSubstitution.apply(type, bindings);
}

/**
	Apply an instance field through its declaring owner, preserving the shared declaration.
	A Child<String> may inherit Parent<Int, String>.right: the parent's binder
	must become String even when lookup began at the child. Ordinary static storage
	keeps its declaration type. Enum singletons can specialize separately at each use.
 */
function fieldType(index:TyperIndex, field:TyFieldInfo, receiver:TyType):TyType {
	final effective = index == null ? field.getType() : index.getFieldInitializerTypes().result(field);
	if (index == null)
		return effective;
	if (field.getIsStatic()) {
		final result = effective.getNominalIdentity();
		if (result == null || !result.equals(field.getOwner()) || !effective.hasTypeParameter())
			return effective;
		final owner = index.getByFullName(result.getCanonicalName());
		if (owner == null || !owner.getIsEnum())
			return effective;
		// A nullary constructor can fix some result arguments and leave others
		// free. Give each read its own inference holes without changing the
		// declaration or discarding constraints on bounded parameters.
		final bindings = new haxe.ds.StringMap<TyType>();
		for (parameter in parameterIds(owner))
			if (index.getParameterBounds(parameter).length == 0)
				bindings.set(parameter.getCanonicalKey(), TyType.unknown());
		return TyTypeSubstitution.apply(effective, bindings);
	}
	final owner = index.getByFullName(field.getOwner().getCanonicalName());
	return owner == null ? effective : applyType(index, owner, receiver, effective);
}

/** Shared signature checking and inline expansion use the same declaring-owner view of an applied receiver. */
function receiverBindings(index:TyperIndex, owner:TyNominalInfo, receiver:TyType, depth:Int = 0,
		?visited:haxe.ds.StringMap<Bool>):Null<haxe.ds.StringMap<TyType>> {
	final parameters = parameterIds(owner);
	if (receiver == null || parameters.length == 0 || depth > 8)
		return null;
	final actual = TyAliasExpansion.revealNonNullable(receiver);
	// A bounded type parameter (`B:Array<A>`) inherits member lookup from its nominal bound;
	// apply that bound's exact type arguments too so `b.push(a)` sees `Array<A>`, not `Array<T>`.
	// First matching bound wins, matching `TyReceiverMemberLookup.owner`.
	if (actual.isTypeParameter() && index != null) {
		final paramId = actual.getTypeParameterIdentity();
		if (paramId == null)
			return null;
		final seen = visited == null ? new haxe.ds.StringMap<Bool>() : visited;
		final paramKey = paramId.getCanonicalKey();
		if (seen.exists(paramKey))
			return null;
		seen.set(paramKey, true);
		for (bound in index.getParameterBounds(paramId)) {
			final found = receiverBindings(index, owner, bound, depth + 1, seen);
			if (found != null)
				return found;
		}
		return null;
	}
	final originalIdentity = actual.getNominalIdentity();
	final applied = originalIdentity != null
		&& originalIdentity.equals(owner.getIdentity()) ? actual : TyNominalAncestor.view(index, actual, owner.getIdentity());
	if (applied == null && originalIdentity != null && index != null) {
		final absInfo = index.getAbstractByFullName(originalIdentity.getCanonicalName());
		if (absInfo != null && absInfo.isForwarding() && !absInfo.isCoreType()) {
			final underlying = applyType(index, absInfo, actual, absInfo.getUnderlyingType());
			return receiverBindings(index, owner, underlying, depth + 1, visited);
		}
	}
	final identity = applied == null ? null : applied.getNominalIdentity();
	if (identity == null || applied.getTypeArguments().length != parameters.length)
		return null;
	return TyTypeSubstitution.bind(parameters, applied.getTypeArguments(), identity.getCanonicalName());
}

/**
	Find the nearest extern dynamic-member contract through applied superclasses.
	Each edge substitutes its exact owner binders. A child marker overrides its
	parent's marker, while declared fields and methods must be checked first.
	Missing providers, malformed applications, and cycles cannot supply a type.
 */
function dynamicMemberType(index:TyperIndex, receiver:TyType):Null<TyType> {
	if (index == null || receiver == null)
		return null;
	var current:Null<TyType> = TyAliasExpansion.revealNonNullable(receiver);
	// Parameterized `Dynamic<T>` (canonical `StdTypes.Dynamic`) exposes every field read with type `T`.
	final directIdentity = current.getNominalIdentity();
	if (directIdentity != null && directIdentity.getCanonicalName() == "StdTypes.Dynamic") {
		final args = current.getTypeArguments();
		return args.length == 1 ? args[0] : TyType.fromHintText("Dynamic");
	}
	final visited = new Array<String>();
	while (current != null) {
		final identity = current.getNominalIdentity();
		if (identity == null || visited.indexOf(identity.getCanonicalName()) >= 0)
			return null;
		visited.push(identity.getCanonicalName());
		final provider = index.getByFullName(identity.getCanonicalName());
		if (!Std.isOfType(provider, TyClassInfo))
			return null;
		// Only a validated class declaration can own a superclass or member marker.
		final owner:TyClassInfo = cast provider;
		if (owner.getTypeParameterIds().length != current.getTypeArguments().length)
			return null;
		final bindings = TyTypeSubstitution.bind(owner.getTypeParameterIds(), current.getTypeArguments(), identity.getCanonicalName());
		final member = owner.getDynamicMemberType();
		if (member != null)
			return TyTypeSubstitution.apply(member, bindings);
		final parent = owner.getSuperType();
		current = parent == null ? null : TyTypeSubstitution.apply(parent, bindings);
	}
	return null;
}

/** Nominal providers expose owner binders through their validated declaration kind. */
function parameterIds(owner:TyNominalInfo):Array<TyTypeParameterId> {
	// The index contains distinct declaration kinds. Narrow only after checking
	// the provider kind; no spelling or target representation is binding evidence.
	if (Std.isOfType(owner, TyClassInfo))
		return (cast owner : TyClassInfo).getTypeParameterIds();
	if (Std.isOfType(owner, TyAbstractInfo))
		return (cast owner : TyAbstractInfo).getTypeParameterIds();
	return [];
}
