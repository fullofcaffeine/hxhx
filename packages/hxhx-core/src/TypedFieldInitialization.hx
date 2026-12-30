/**
	Enum constants select their initializer conversion from their owning declaration.
	Infer their source first: a literal has the backing type, while an alias already
	has the enum-abstract type. Ordinary fields retain their written expected type, or
	their usage-refined open-nominal type when unannotated (e.g. `static var m = new Map();`).
 */
function expectedType(field:TyFieldInfo, ?inferred:TyType):Null<TyType> {
	if (field.getConstant().isEnumValue())
		return null;
	return inferred != null && !inferred.isUnknown() ? inferred : field.getType();
}

/**
	Retain a declared abstract conversion before projecting a field initializer.
	An enum constant alone may introduce its abstract from the validated backing
	value without a public `from` conversion. The exact field and constant evidence
	bound this permission; ordinary assignments still use declared conversions.
 */
function adapt(index:TyperIndex, field:TyFieldInfo, expression:TypedExpr, filePath:String, resolve:TyDeclarationInfo->Null<TypedFunction>):TypedExpr {
	if (!field.getIsStatic() && instanceReceiver(expression) != null) {
		expression = TypedRequiredInlineLowering.initializer(expression, field, index, resolve);
		final receiver = instanceReceiver(expression);
		if (receiver != null)
			throw new TyperError(filePath, receiver.getPosition(), "Cannot access this or other member field in variable initialization");
	}
	if (field.getConstant().isEnumValue()) {
		final owner = index == null ? null : index.getAbstractByFullName(field.getOwner().getCanonicalName());
		if (owner == null || owner.getEnumDomain() == null || owner.fieldInfo(field.getName()) != field)
			throw "enum initializer requires its exact indexed constant declaration";
		switch (field.getConstant().getKind()) {
			case Unresolved(reason):
				throw new TyperError(filePath, expression.getPosition(), "Unresolved enum-abstract constant: " + reason);
			case _:
		}
		if (expression.getType().getSemanticKey() == field.getType().getSemanticKey())
			return expression;
		final declaredNull = field.getConstant().getKind().match(NullValue) && expression.getType().isNullLiteral();
		if (!declaredNull && expression.getType().getSemanticKey() != owner.getUnderlyingType().getSemanticKey()) {
			final backingConversion = TyImplicitConversionPlan.select(index, owner.getUnderlyingType(), expression.getType());
			final widensToFloat = owner.getUnderlyingType().getSemanticKey() == "primitive:Float"
				&& expression.getType().getSemanticKey() == "primitive:Int";
			final uintOwner = expression.getType().getSemanticKey() == "primitive:Int"
				&& index != null ? index.getAbstractByFullName("UInt") : null;
			final uintBacking = uintOwner == null ? null : TyImplicitConversionPlan.select(index, owner.getUnderlyingType(),
				TyType.nominal(uintOwner.getIdentity(), []));
			final viaUInt = uintBacking != null && uintBacking.isRepresentationPreservingAbstractConversion();
			if (!widensToFloat
				&& !viaUInt
				&& (backingConversion == null || !backingConversion.isRepresentationPreservingAbstractConversion()))
				throw new TyperError(filePath, expression.getPosition(), "Enum constant initializer does not match its backing type");
			if (backingConversion != null)
				expression = backingConversion.apply(expression);
			else if (viaUInt) {
				final toUInt = TyImplicitConversionPlan.select(index, TyType.nominal(uintOwner.getIdentity(), []), expression.getType());
				if (toUInt != null)
					expression = toUInt.apply(expression);
				expression = uintBacking.apply(expression);
			}
		}
		return TypedExpr.castValue(expression, field.getType().getDisplay(), field.getType(), expression.getPosition(), true);
	}
	final conversion = TyImplicitConversionPlan.select(index, field.getType(), expression.getType());
	return conversion != null && conversion.canConvertAbstractValue() ? conversion.apply(expression) : expression;
}

/** Typed identities distinguish an implicit receiver from a shadowing local or another object's field. */
private function instanceReceiver(expression:TypedExpr):Null<TypedExpr> {
	final field = expression.getFieldInfo();
	if (expression.getTag() == ThisValue
		|| expression.getTag() == SuperValue
		|| (expression.getTag() == NameRead && field != null && !field.getIsStatic()))
		return expression;
	// A bare overloaded name can lack field info. Its call still identifies the selected method.
	final children = expression.getExpressions();
	final method = expression.getDeclaration();
	if (expression.getTag() == Call
		&& method != null
		&& !method.getIsStatic()
		&& expression.getExtensionProvider() == null
		&& children.length > 0
		&& children[0].getTag() == NameRead)
		return expression;
	for (child in children) {
		final access = instanceReceiver(child);
		if (access != null)
			return access;
	}
	return null;
}
