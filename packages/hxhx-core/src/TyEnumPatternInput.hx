/**
	Supply enum evidence for an omitted switch input before payload locals are typed.

	Only visible constructors of one exact, non-generic enum supply a complete
	context here. Generic enums still need inference variables for their arguments;
	their declaration binders must never become a caller's inferred arguments.
	Written input types and payload validation remain with the ordinary switch typer.
 */
function resolve(patterns:Array<HxSwitchPattern>, context:TyperContext, position:HxPos):Null<TyType> {
	if (patterns == null || context.getIndex() == null)
		return null;
	var selected:Null<TyType> = null;
	var literalSelected:Null<TyType> = null;
	var firstSelected:Null<TyType> = null;
	var sawNullBeforeFirst = false;
	var sawUnresolvedNamedPattern = false;

	function accept(type:Null<TyType>):Bool {
		if (type == null || type.hasUnknownComponent() || type.getTypeArguments().length != 0)
			return false;
		final identity = type.getNominalIdentity();
		final owner = identity == null ? null : context.getIndex().getByFullName(identity.getCanonicalName());
		if (owner == null || !owner.getIsEnum())
			return false;
		if (selected != null && selected.getSemanticKey() != type.getSemanticKey())
			throw new TyperError(context.getFilePath(), position, "switch patterns require different enum input types");
		selected = type;
		if (firstSelected == null)
			firstSelected = type;
		return true;
	}

	function acceptLiteral(hint:String):Void {
		if (literalSelected == null) {
			literalSelected = TyType.fromHintText(hint);
			if (firstSelected == null)
				firstSelected = literalSelected;
		}
	}

	function constructor(name:String, payload:Bool):Void {
		var resolved = false;
		final dot = name.lastIndexOf(".");
		if (dot >= 0) {
			final owner = context.resolveType(name.substr(0, dot));
			if (owner != null && owner.getIsEnum()) {
				final member = name.substr(dot + 1);
				if (payload) {
					final signature = owner.staticMethod(member);
					final declaration = signature == null ? null : owner.declarationForSignature(signature);
					if (declaration != null && declaration.getIsEnumConstructor())
						resolved = accept(signature.getReturnType());
				} else {
					final field = owner.fieldInfo(member);
					if (field != null && field.getIsStatic())
						resolved = accept(field.getType());
				}
			}
		} else if (payload) {
			final local = context.moduleEnumConstructorMethod(name);
			final method = local == null ? context.importedStaticMethod(name) : local;
			if (method != null && method.getProvider().getIsEnum())
				for (signature in method.getCandidates()) {
					final declaration = method.getProvider().declarationForSignature(signature);
					if (declaration != null && declaration.getIsEnumConstructor() && accept(signature.getReturnType()))
						resolved = true;
				}
		} else {
			final local = context.moduleEnumConstructorField(name);
			final field = local == null ? context.importedStaticField(name) : local;
			if (field != null)
				resolved = accept(field.getType());
		}
		if (!resolved)
			sawUnresolvedNamedPattern = true;
	}

	function visit(pattern:HxSwitchPattern):Void {
		switch (pattern) {
			case PEnumValue(name):
				constructor(name, false);
			case PEnumExtract(name, _):
				constructor(name, true);
			case PNull:
				if (firstSelected == null)
					sawNullBeforeFirst = true;
			case PBool(_):
				acceptLiteral("Bool");
			case PInt(_, _):
				acceptLiteral("Int");
			case PFloat(_):
				acceptLiteral("Float");
			case PString(_):
				acceptLiteral("String");
			case POr(alternatives):
				for (alternative in alternatives)
					visit(alternative);
			case PGuard(inner, _) | PCapture(_, inner) | PUnsupportedPattern(inner):
				visit(inner);
			case _:
				// Nested payload patterns describe the payload, not the switch input.
		}
	}
	for (pattern in patterns)
		visit(pattern);
	if (selected != null) {
		final chosen = literalSelected != null ? firstSelected : selected;
		return sawNullBeforeFirst && !chosen.isNullable() ? TyType.nullable(chosen) : chosen;
	}
	if (literalSelected == null || sawUnresolvedNamedPattern)
		return null;
	return sawNullBeforeFirst && !literalSelected.isNullable() ? TyType.nullable(literalSelected) : literalSelected;
}
