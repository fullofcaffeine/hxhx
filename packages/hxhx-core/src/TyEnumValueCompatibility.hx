/** Only a resolved enum declaration proves the value is an enum. An enum abstract can have conversions. */
function isConcreteEnum(index:TyperIndex, type:TyType):Bool {
	final identity = type.getNominalIdentity();
	final provider = index == null || identity == null ? null : index.getByFullName(identity.getCanonicalName());
	return provider != null && provider.getIsEnum();
}

/** A concrete enum value can supply EnumValue without changing its stored representation. */
function accepts(index:TyperIndex, expected:TyType, actual:TyType):Bool {
	if (index == null || expected == null || actual == null)
		return false;
	final target = expected.unwrapNull();
	final source = actual.unwrapNull();
	final targetIdentity = target.getNominalIdentity();
	if (targetIdentity == null
		|| targetIdentity.getCanonicalName() != "EnumValue"
		|| target.getTypeArguments().length != 0
		|| index.getAbstractByFullName("EnumValue") == null)
		return false;
	return TyCallerConstraintProof.accepts(target, source, index.getParameterBounds, (_, concrete) -> isConcreteEnum(index, concrete));
}
