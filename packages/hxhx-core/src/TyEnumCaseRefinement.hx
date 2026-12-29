import haxe.ds.StringMap;

/** Nullary constructors are stored as fields. Payload constructors have a callable signature. */
private function constructorResult(owner:TyNominalInfo, selected:TypedNamedPattern):Null<TyType> {
	return switch selected.getKind() {
		case Constructor(id, name, _, _) if (owner.getIdentity().equals(id)):
			final method = owner.staticMethod(name);
			if (method != null)
				return method.getReturnType();
			final field = owner.fieldInfo(name);
			field == null ? null : field.getType();
		case _: null;
	};
}

/**
	Match a constructor's written result against the subject. Only a closed
	result argument opposite a visible binder proves an equality. In particular,
	an enum's own parameter inside a recursive result is not a fresh variable.
	Alternatives share only the equalities that every path proves.
**/
function enter(scope:TyFunctionEnv, input:TyType, pattern:HxSwitchPattern, context:TyperContext, position:HxPos):Void {
	if (scope.isUntypedContext() || context.getIndex() == null || !input.hasTypeParameter())
		return;
	final subject = TyAliasExpansion.revealNonNullable(input);
	final identity = subject.getNominalIdentity();
	if (identity == null)
		return;
	final owner = context.getIndex().getByFullName(identity.getCanonicalName());
	if (owner == null || !owner.getIsEnum())
		return;
	final arguments = subject.getTypeArguments();
	final visible = scope.getTypeParameters();
	function facts(item:HxSwitchPattern):StringMap<TyType> {
		final result = new StringMap<TyType>();
		switch item {
			case PGuard(inner, _) | PCapture(_, inner):
				return facts(inner);
			case POr(items) if (items.length > 0):
				final common = facts(items[0]);
				for (i in 1...items.length) {
					final next = facts(items[i]);
					for (key in [for (key in common.keys()) key]) {
						final left = common.get(key);
						final right = next.get(key);
						if (left == null || right == null)
							common.remove(key);
						else if (left.getSemanticKey() != right.getSemanticKey())
							throw new TyperError(context.getFilePath(), position, "conflicting enum results in alternative patterns");
					}
				}
				return common;
			case PEnumValue(_) | PEnumExtract(_, _):
				final selected = TyNamedPatternResolver.resolveSingle(subject, item, context, position);
				if (selected == null)
					return result;
				final output = constructorResult(owner, selected);
				if (output == null)
					return result;
				final outputIdentity = output.getNominalIdentity();
				if (outputIdentity == null || !identity.equals(outputIdentity))
					return result;
				final fixed = output.getTypeArguments();
				if (fixed.length != arguments.length)
					return result;
				for (i in 0...arguments.length) {
					final binder = arguments[i].getTypeParameterIdentity();
					final value = fixed[i];
					if (binder == null || value.hasTypeParameter() || value.hasOpenMethodParameter() || value.hasUnknownComponent()
						|| value.hasUnresolvedComponent() || value.isDynamic())
						continue;
					if (!Lambda.exists(visible, id -> id.equals(binder)))
						continue;
					final key = binder.getCanonicalKey();
					final previous = result.get(key);
					if (previous != null && previous.getSemanticKey() != value.getSemanticKey())
						throw new TyperError(context.getFilePath(), position, "conflicting enum result arguments");
					result.set(key, value);
				}
			case _:
		}
		return result;
	}
	final bindings = facts(pattern);
	if (bindings.keys().hasNext())
		scope.refineCase(bindings);
}
