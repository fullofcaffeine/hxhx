import haxe.ds.StringMap;

/** Project declared types through existing inference variables without allocating or solving them. */
function apply(type:TyType, bindings:StringMap<TyInferenceTerm>):TyInferenceTerm {
	return project(type, part -> {
		final parameter = part.getTypeParameterIdentity();
		return parameter == null ? null : bindings.get(parameter.getCanonicalKey());
	});
}

/** Preserve callable and structural metadata. Walk alias arguments without unfolding recursive definitions. */
function project(type:TyType, replace:TyType->Null<TyInferenceTerm>):TyInferenceTerm {
	function term(value:TyType):TyInferenceTerm {
		final replacement = replace(value);
		if (replacement != null)
			return replacement;
		final alias = value.getAliasDefinition();
		if (alias != null && value.getTypeArguments().length > 0)
			return Alias(alias, value.getTypeArguments().map(term));
		if (value.isNullable())
			return Nullable(term(value.unwrapNull()));
		if (value.isFunction())
			return Function(value.getFunctionArguments().map(term), term(value.getFunctionReturn()), value);
		if (value.isAnonymous())
			return Structure(value.getAnonymousFieldTypes().map(term), value);
		final owner = value.getNominalIdentity();
		return owner == null ? Known(value) : Nominal(owner, value.getTypeArguments().map(term));
	}
	return term(type);
}
