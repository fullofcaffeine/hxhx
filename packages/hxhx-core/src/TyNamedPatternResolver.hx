/**
	Select named cases from the switch input's declaration, an accessible class/abstract
	`static inline` constant, or an exact visible enum constructor.

	Why
	- Switch patterns can name enum constructors (`MyEnum.Ctor`), `enum abstract` values
	  (`Status.Ready`), or ordinary class/abstract `static inline` constants
	  (`AccessoryName.SETUP_NAME`, qualified or unqualified via same-class / static import).
	- Resolving all three forms in one shared owner attaches the exact `TyFieldInfo` or
	  enum constructor identity to `TypedSwitchPatterns`, enforces visibility and fail-closed
	  rules for non-inline / mutable / non-constant fields, and lets every backend lower
	  resolved constants without repeating name lookup.

	What
	- Unwraps `Null<...>` and reveals typedef aliases via `TyAliasExpansion.revealNonNullable`
	  so nullable and aliased scrutinees match their underlying enum or primitive type.
	- Nested enum payloads use substituted argument types. Structural fields, array items,
	  and typed extractors pass their resolved types to child patterns.
	- Dynamic inputs have no enum owner, so their patterns use ordinary module and import
	  lookup; generic payloads at that boundary retain Dynamic arguments.
**/
function resolve(input:TyType, patterns:Array<HxSwitchPattern>, context:TyperContext, position:HxPos,
		?extractorType:HxSwitchPattern->Null<TyType>):Null<TypedSwitchPatterns> {
	if (patterns == null || TypedSwitchPatterns.named(patterns).length == 0)
		return null;
	final selections = new Array<Null<TypedNamedPattern>>();
	function visit(pattern:HxSwitchPattern, type:TyType):Void {
		switch pattern {
			case PEnumValue(name, castWritten):
				selections.push(castWritten == true ? null : selectNamed(type, name, 0, false, context, position));
			case PEnumExtract(name, children, provenance):
				final suffix = TyEnumPatternArguments.hasWildcardSuffix(children, provenance);
				final selection = selectNamed(type, name, children.length, true, context, position, suffix);
				var payloadType = type;
				var payloadName = name;
				if (effective(type).isDynamic() && selection != null) {
					switch selection.getKind() {
						case Constructor(owner, member, _, _):
							final declaration = context.getIndex().getByFullName(owner.getCanonicalName());
							if (!Std.isOfType(declaration, TyClassInfo))
								throw "selected enum pattern has no enum declaration";
							final enumOwner:TyClassInfo = cast declaration;
							payloadType = TyType.nominal(owner, [for (_ in enumOwner.getTypeParameterIds()) TyType.fromHintText("Dynamic")]);
							payloadName = owner.getCanonicalName() + "." + member;
						case Constant(_):
					}
				}
				final arguments = TyEnumPatternArguments.resolve(payloadType, payloadName, children.length, context, position, suffix);
				selections.push(selection != null && arguments != null ? selection.withArgumentTypes(arguments) : selection);
				for (index in 0...children.length)
					visit(children[index], arguments == null ? TyType.unknown() : arguments[index]);
			case PObject(names, children):
				for (index in 0...children.length)
					visit(children[index], TyStructuralFieldRead.resolve(effective(type), names[index]));
			case PArray(children):
				final container = effective(type);
				final arguments = container.getTypeArguments();
				final identity = container.getNominalIdentity();
				final name = identity == null ? container.getUnresolvedPath() : identity.getCanonicalName();
				final item = (name == "Array" || name == "haxe.Array") && arguments.length == 1 ? arguments[0] : TyType.unknown();
				for (child in children)
					visit(child, item);
			case POr(children):
				for (child in children)
					visit(child, type);
			case PGuard(child, _) | PCapture(_, child) | PUnsupportedPattern(child):
				visit(child, type);
			case PExtractor(_, child):
				final extracted = extractorType == null ? null : extractorType(pattern);
				visit(child, extracted == null ? TyType.unknown() : extracted);
			case PNull | PWildcard | PBool(_) | PString(_) | PInt(_) | PFloat(_) | PBind(_):
		}
	}
	for (pattern in patterns)
		visit(pattern, input);
	return new TypedSwitchPatterns(input, patterns, selections);
}

/**
	Resolve one `PEnumValue` or `PEnumExtract` occurrence against its expected matched type.

	Used by `TySwitchConstantPatterns` during typing (including `--no-output`) so static-inline
	constant type mismatches, visibility errors, payload-on-constant errors, and non-inline /
	mutable field rejections fire during typing rather than waiting for backend projection.
**/
function resolveSingle(input:Null<TyType>, pattern:HxSwitchPattern, context:TyperContext, position:HxPos):Null<TypedNamedPattern> {
	if (pattern == null || context == null || context.getIndex() == null)
		return null;
	return switch pattern {
		case PEnumValue(name, castWritten):
			castWritten == true ? null : selectNamed(input, name, 0, false, context, position);
		case PEnumExtract(name, children, provenance):
			final count = children == null ? 0 : children.length;
			selectNamed(input, name, count, true, context, position, TyEnumPatternArguments.hasWildcardSuffix(children, provenance));
		case _:
			null;
	};
}

private function effective(type:Null<TyType>):TyType {
	if (type == null)
		return TyType.unknown();
	return TyAliasExpansion.revealNonNullable(type);
}

private function isEnumAbstractOwner(owner:Null<TyNominalInfo>):Bool
	return owner != null && Std.isOfType(owner, TyAbstractInfo) && (cast owner : TyAbstractInfo).getEnumDomain() != null;

private function selectEnumConstructor(owner:TyNominalInfo, member:String, name:String, arity:Int, payload:Bool, bareWildcardSuffix:Bool,
		context:TyperContext, position:HxPos):TypedNamedPattern {
	final identity = owner.getIdentity();
	final constructors = owner.getEnumDeclaration().getConstructors();
	for (index in 0...constructors.length) {
		final constructor = constructors[index];
		if (constructor.name != member)
			continue;
		if (constructor.arity != arity
			&& (!payload || !TyEnumPatternArguments.acceptsArity(owner.staticMethod(member), arity, bareWildcardSuffix)))
			throw new TyperError(context.getFilePath(), position, "Invalid enum pattern " + name + ": constructor or payload arity differs");
		return new TypedNamedPattern(Constructor(identity, member, index, constructor.arity));
	}
	throw new TyperError(context.getFilePath(), position, "Invalid enum pattern "
		+ name
		+ ": constructor does not belong to "
		+ identity.getCanonicalName());
}

/**
	Whether `current` may access private field `field` declared on `owner`.
	Matches Haxe 4.3.7 visibility: the owner itself, subclasses of `owner`
	(`context.classIsOrExtends`), and callers matched by `@:allow(...)` on either
	`owner` or `field` (exact canonical type path, module path, or package prefix).
**/
private function hasPrivateFieldAccess(current:Null<TyNominalInfo>, owner:TyNominalInfo, field:TyFieldInfo, context:TyperContext):Bool {
	if (field.getIsPublic())
		return true;
	if (current == null)
		return false;
	if (current.getIdentity().equals(owner.getIdentity()) || context.classIsOrExtends(current, owner))
		return true;
	return matchesAllowTargets(current, context, owner.getAllowTargets())
		|| matchesAllowTargets(current, context, field.getAllowTargets());
}

private function matchesAllowTargets(current:TyNominalInfo, context:TyperContext, targets:Array<String>):Bool {
	if (targets == null || targets.length == 0)
		return false;
	final fullName = current.getFullName();
	final modulePath = current.getModulePath();
	final packagePath = context.getPackagePath();
	for (target in targets) {
		if (target == fullName || target == modulePath || (packagePath.length > 0 && target == packagePath))
			return true;
		final prefix = target + ".";
		if (StringTools.startsWith(fullName, prefix)
			|| StringTools.startsWith(modulePath, prefix)
			|| (packagePath.length > 0 && StringTools.startsWith(packagePath, prefix)))
			return true;
	}
	return false;
}

/**
	Validate that a resolved class/abstract field is an accessible, compile-time switch constant.
	Fails closed on payload extraction, private cross-class access, mutable `static var` / getter
	properties, non-inline `static final` / read-only fields, and non-constant `static inline` fields.
**/
private function selectConstantField(field:TyFieldInfo, owner:TyNominalInfo, name:String, payload:Bool, context:TyperContext,
		position:HxPos):TypedNamedPattern {
	if (payload)
		throw new TyperError(context.getFilePath(), position, "Unrecognized pattern: " + name);
	if (!hasPrivateFieldAccess(context.currentClass(), owner, field, context))
		throw new TyperError(context.getFilePath(), position, "Cannot access private field " + field.getName());
	if (!field.getIsStatic())
		throw new TyperError(context.getFilePath(), position, "Only inline or read-only (default, never) fields can be used as a pattern");
	final constant = field.getConstant();
	if (constant.isEnumValue())
		return new TypedNamedPattern(Constant(field));
	if (field.getIsInline()) {
		if (constant.hasResolvedValue())
			return new TypedNamedPattern(Constant(field));
		throw new TyperError(context.getFilePath(), position, "Unrecognized pattern: " + name);
	}
	final resolvedType = if (!field.getType().isUnknown()) {
		field.getType();
	} else if (context.getIndex() != null) {
		context.getIndex().getFieldInitializerTypes().result(field);
	} else {
		field.getType();
	};
	if (field.getIsFinal())
		return new TypedNamedPattern(Constant(field), null, resolvedType);
	final getMode = field.getPropertyGet();
	final directReadNeverWrite = field.getPropertySet() == "never" && (getMode == "" || getMode == "default" || getMode == "null");
	if (directReadNeverWrite)
		return new TypedNamedPattern(Constant(field), null, resolvedType);
	throw new TyperError(context.getFilePath(), position, "Only inline or read-only (default, never) fields can be used as a pattern");
}

private function selectNamed(type:Null<TyType>, name:String, arity:Int, payload:Bool, context:TyperContext, position:HxPos,
		bareWildcardSuffix:Bool = false):Null<TypedNamedPattern> {
	final inputType = effective(type);
	final inputIdentity = inputType.getNominalIdentity();
	final inputOwner = inputIdentity == null ? null : context.getIndex().getByFullName(inputIdentity.getCanonicalName());
	final dot = name.lastIndexOf(".");
	final member = dot < 0 ? name : name.substr(dot + 1);
	if (dot >= 0) {
		// `case cast haxe.ds.StringMap:` on a class value names a type path, not a qualified
		// constructor or constant; like `case cast Array:` it stays a class-value pattern.
		if ((inputOwner == null || !inputOwner.getIsEnum()) && context.resolveType(name) != null)
			return null;
		final qualifier = context.resolveType(name.substr(0, dot));
		if (inputOwner != null && inputOwner.getIsEnum()) {
			if (qualifier == null || !qualifier.getIdentity().equals(inputIdentity))
				throw new TyperError(context.getFilePath(), position, "Invalid enum pattern " + name + ": constructor belongs to another enum");
			return selectEnumConstructor(inputOwner, member, name, arity, payload, bareWildcardSuffix, context, position);
		}
		if (qualifier == null) {
			if (isEnumAbstractOwner(inputOwner))
				throw new TyperError(context.getFilePath(), position, "Invalid enum pattern " + name + ": constructor belongs to another enum");
			return null;
		}
		if (qualifier.getIsEnum()) {
			if (inputType.isDynamic())
				return selectEnumConstructor(qualifier, member, name, arity, payload, bareWildcardSuffix, context, position);
			if (inputType.isUnknown()
				|| inputType.isTypeParameter()
				|| inputType.isOpenMethodParameter()
				|| inputType.isNullLiteral()
				|| (inputIdentity != null
					&& (inputIdentity.getCanonicalName() == "Any" || inputIdentity.getCanonicalName() == "EnumValue")))
				return null;
			throw new TyperError(context.getFilePath(), position, "Invalid enum pattern " + name + ": constructor belongs to another enum");
		}
		final field = qualifier.fieldInfo(member);
		if (field != null) {
			if (field.getConstant().isEnumValue() && isEnumAbstractOwner(inputOwner) && !qualifier.getIdentity().equals(inputIdentity))
				throw new TyperError(context.getFilePath(), position, "Invalid enum pattern " + name + ": constructor belongs to another enum");
			return selectConstantField(field, qualifier, name, payload, context, position);
		}
		if (isEnumAbstractOwner(inputOwner) && !qualifier.getIdentity().equals(inputIdentity))
			throw new TyperError(context.getFilePath(), position, "Invalid enum pattern " + name + ": constructor belongs to another enum");
		if (qualifier.staticMethod(member) != null || qualifier.instanceMethod(member) != null)
			throw new TyperError(context.getFilePath(), position, "Unrecognized pattern: " + name);
		throw new TyperError(context.getFilePath(), position, qualifier.getShortName() + " has no field " + member);
	}
	if (inputOwner != null && inputOwner.getIsEnum())
		return selectEnumConstructor(inputOwner, member, name, arity, payload, bareWildcardSuffix, context, position);
	if (inputOwner != null) {
		final ownField = inputOwner.fieldInfo(member);
		if (ownField != null && ownField.getIsStatic() && ownField.getConstant().isEnumValue())
			return selectConstantField(ownField, inputOwner, name, payload, context, position);
	}
	if (inputOwner == null && inputType.isDynamic()) {
		if (payload) {
			final local = context.moduleEnumConstructorMethod(name);
			final method = local == null ? context.importedStaticMethod(name) : local;
			if (method != null && method.getProvider().getIsEnum())
				return selectEnumConstructor(method.getProvider(), method.getMemberName(), name, arity, payload, bareWildcardSuffix, context, position);
		} else {
			final local = context.moduleEnumConstructorField(name);
			if (local != null) {
				final enumOwner = context.getIndex().getByFullName(local.getOwner().getCanonicalName());
				if (enumOwner != null && enumOwner.getIsEnum())
					return selectEnumConstructor(enumOwner, local.getName(), name, 0, false, false, context, position);
			}
		}
	}
	// Only the current class's own static fields resolve unqualified: in Haxe 4.3.7 subclasses
	// do NOT inherit static fields into unqualified scope (they must qualify `Base.TAG`).
	final current = context.currentClass();
	final currentField = current == null ? null : current.fieldInfo(member);
	if (currentField != null && currentField.getIsStatic()) {
		if (currentField.getConstant().isEnumValue() && isEnumAbstractOwner(inputOwner) && !current.getIdentity().equals(inputIdentity))
			throw new TyperError(context.getFilePath(), position, "Invalid enum pattern " + name + ": constructor belongs to another enum");
		return selectConstantField(currentField, current, name, payload, context, position);
	}
	final moduleAbstractField = context.moduleEnumAbstractValueField(member);
	if (moduleAbstractField != null) {
		final fieldOwner = context.getIndex().getByFullName(moduleAbstractField.getOwner().getCanonicalName());
		if (fieldOwner != null) {
			if (isEnumAbstractOwner(inputOwner) && !fieldOwner.getIdentity().equals(inputIdentity))
				throw new TyperError(context.getFilePath(), position, "Invalid enum pattern " + name + ": constructor belongs to another enum");
			return selectConstantField(moduleAbstractField, fieldOwner, name, payload, context, position);
		}
	}
	final importedField = context.importedStaticField(member);
	if (importedField != null) {
		final fieldOwner = context.getIndex().getByFullName(importedField.getOwner().getCanonicalName());
		if (fieldOwner != null && fieldOwner.getIsEnum()) {
			if (inputType.isDynamic())
				return selectEnumConstructor(fieldOwner, importedField.getName(), name, arity, payload, bareWildcardSuffix, context, position);
			return null;
		}
		if (fieldOwner != null) {
			if (importedField.getConstant().isEnumValue()
				&& isEnumAbstractOwner(inputOwner)
				&& !fieldOwner.getIdentity().equals(inputIdentity))
				throw new TyperError(context.getFilePath(), position, "Invalid enum pattern " + name + ": constructor belongs to another enum");
			return selectConstantField(importedField, fieldOwner, name, payload, context, position);
		}
	}
	return null;
}
