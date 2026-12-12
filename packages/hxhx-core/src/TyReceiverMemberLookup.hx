/**
	Resolve ordinary receiver declarations before field or method lookup. Primitive
	values use their real core provider, so String members do not depend on another
	module having loaded String first. No member types or signatures live here.
 */
function owner(receiver:TyType, context:TyperContext, depth:Int = 0):Null<TyNominalInfo> {
	if (context.getIndex() == null)
		return null;
	final value = TyAliasExpansion.revealNonNullable(receiver);
	// A type parameter's members come from its constraints, as in Haxe 4.3.7 (fields.ml looks
	// through `KTypeParameter` bounds): `t.code()` with `T:Base` reads `Base.code`. The first
	// nominal bound owns the lookup; structural bounds are read by `TyStructuralFieldRead`.
	if (value.isTypeParameter()) {
		if (depth > 8)
			return null;
		for (bound in context.getIndex().getParameterBounds(value.getTypeParameterIdentity())) {
			final found = owner(bound, context, depth + 1);
			if (found != null)
				return found;
		}
		return null;
	}
	final identity = value.getNominalIdentity();
	if (identity != null)
		return context.getIndex().getByFullName(identity.getCanonicalName());
	return value.isPrimitive() ? context.resolvePrimitiveProvider(value) : null;
}

/**
	The bound of a type parameter receiver or underlying type of a `@:forward` abstract that
	exposes the structure field `name`, or the receiver itself. `k.hashCode()` with
	`K:{function hashCode():Int;}` (haxe.ds.HashMap), a typedef bound, or a `@:forward` abstract
	over a typedef/structure reads the structure's field as Haxe 4.3.7 does. A Dynamic bound or
	an abstract's own declared member takes precedence and supplies no forwarded structural view.
 */
function structuralView(receiver:TyType, name:String, context:TyperContext, depth:Int = 0):TyType {
	if (context.getIndex() == null || depth > 8)
		return receiver;
	final value = TyAliasExpansion.revealNonNullable(receiver);
	if (value.isTypeParameter()) {
		for (bound in context.getIndex().getParameterBounds(value.getTypeParameterIdentity())) {
			final view = structuralView(bound, name, context, depth + 1);
			if (!TyAliasExpansion.revealNonNullable(view).isDynamic() && TyStructuralFieldRead.resolve(view, name) != null)
				return view;
		}
		return receiver;
	}
	final identity = value.getNominalIdentity();
	if (identity != null) {
		final absInfo = context.getIndex().getAbstractByFullName(identity.getCanonicalName());
		if (absInfo != null && absInfo.forwardsField(name) && !absInfo.isCoreType() && !absInfo.hasDeclaredInstanceMember(name)) {
			final underlying = TyNominalApplication.applyType(context.getIndex(), absInfo, value, absInfo.getUnderlyingType());
			final view = structuralView(underlying, name, context, depth + 1);
			if (!TyAliasExpansion.revealNonNullable(view).isDynamic() && TyStructuralFieldRead.resolve(view, name) != null)
				return view;
		}
	}
	return receiver;
}

/**
	Reject an absent call after declared fields, methods and extensions failed.
	Dynamic, explicit untyped syntax and incomplete inference remain owned by
	their existing call paths. Abstract forwarding and compiler-provided enum
	operations are not closed class inventories and cannot prove absence here.
 */
function rejectAbsent(input:{
	receiver:TyType,
	member:String,
	provider:Null<TyNominalInfo>,
	hasValueField:Bool,
	unchecked:Bool,
	context:TyperContext,
	position:HxPos
}):Void {
	final value = TyAliasExpansion.revealNonNullable(input.receiver);
	if (input.unchecked || input.hasValueField || value.isDynamic() || value.hasUnknownComponent())
		return;
	if (!value.isAnonymous() && !classProvesAbsence(input.provider, input.member, input.context.getIndex(), []))
		return;
	if (TyNominalApplication.dynamicMemberType(input.context.getIndex(), value) != null)
		return;
	throw new TyperError(input.context.getFilePath(), input.position, value.getDisplay() + " has no field " + input.member);
}

/**
	Absence requires every inherited declaration, including interface parents.
	An unresolved edge or dynamic-member marker cannot prove a member is absent.
	This query does not select a method or infer its signature; existing call
	typing owns those operations. The path guard also rejects cyclic evidence.
 */
private function classProvesAbsence(provider:Null<TyNominalInfo>, member:String, index:TyperIndex, path:Array<String>):Bool {
	if (index == null || !Std.isOfType(provider, TyClassInfo))
		return false;
	// The declaration kind is checked before narrowing to class header facts.
	final declaration:TyClassInfo = cast provider;
	if (declaration.getIsEnum())
		return false;
	final name = declaration.getFullName();
	if (path.indexOf(name) >= 0
		|| declaration.hasField(member)
		|| declaration.propertyInfo(member) != null
		|| declaration.instanceMethodCandidates(member).length > 0
		|| declaration.getDynamicMemberType() != null)
		return false;
	path.push(name);
	final parents = declaration.getDeclaredInterfaceTypes();
	final superclass = declaration.getSuperType();
	if (superclass != null)
		parents.push(superclass);
	for (parent in parents) {
		final identity = parent.getNominalIdentity();
		if (identity == null || !classProvesAbsence(index.getByFullName(identity.getCanonicalName()), member, index, path))
			return false;
	}
	path.pop();
	return true;
}
