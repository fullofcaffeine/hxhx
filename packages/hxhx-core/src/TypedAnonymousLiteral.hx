/** Context supplies storage types for fresh fields without changing their child expressions. */
function isLiteral(expression:HxExpr):Bool {
	return switch expression {
		case EAnon(_, _): true;
		case ETernary(_, a, b) | ESourceIf(_, a, b, _): isLiteral(a) || (b != null && isLiteral(b));
		case EParenthesized(inner, _) | EPrivateAccess(inner, _): isLiteral(inner);
		case _: false;
	};
}

/** True when every branch of `expression` is a fresh anonymous literal (safe for numeric widening). */
function isAllLiterals(expression:HxExpr):Bool {
	return switch expression {
		case EAnon(_, _): true;
		case ETernary(_, a, b) | ESourceIf(_, a, b, _): isAllLiterals(a) && b != null && isAllLiterals(b);
		case EParenthesized(inner, _) | EPrivateAccess(inner, _): isAllLiterals(inner);
		case _: false;
	};
}

/** Match by authored name after revealing recursive aliases; structural fields use a canonical sorted order. */
function fieldTypes(names:Array<String>, expected:Null<TyType>):Array<TyType> {
	final type = expected == null ? null : TyAliasExpansion.revealNonNullable(expected);
	final fields = type == null || !type.isAnonymous() ? [] : type.getAnonymousFieldNames();
	final types = type == null || !type.isAnonymous() ? [] : type.getAnonymousFieldTypes();
	return [
		for (name in names) {
			final index = fields.indexOf(name);
			index < 0 ? TyType.unknown() : types[index];
		}
	];
}

/**
	Check each written field against its destination before selecting storage.
	Only identifier keys enter the structural type. All values still participate
	in element checking and remain in source order for evaluation.
 */
function infer(input:{
	names:Array<String>,
	values:Array<HxExpr>,
	expected:Null<TyType>,
	typeExpression:(HxExpr, Null<TyType>) -> TyType,
	accepts:(TyType, TyType) -> Bool,
	filePath:String,
	position:HxPos
}):TyType {
	if (input.names.length != input.values.length)
		throw "anonymous literal names do not cover its values";
	final context = input.expected == null ? null : TyAliasExpansion.revealNonNullable(input.expected);
	final fields = context == null || !context.isAnonymous() ? [] : context.getAnonymousFields();
	final element = TyImplicitConversionPlan.dynamicElementType(context);
	final contexts = fieldTypes(input.names, context);
	final literal = new Array<TyAnonymousField>();
	for (index in 0...input.names.length) {
		final name = input.names[index];
		if (input.names.indexOf(name) != index)
			throw new TyperError(input.filePath, input.position, "duplicate object literal field " + name);
		final identifier = HxLexer.isIdentifierKey(name);
		final field = fields.length == 0 ? null : TyStructuralFieldRead.resolveField(context, name);
		if (identifier && fields.length > 0 && field == null)
			throw new TyperError(input.filePath, input.position, "unexpected object literal field " + name);
		final expected = contexts[index].isUnknown() ? element : contexts[index];
		final actual = input.typeExpression(input.values[index], expected);
		if (expected != null && !expected.hasUnknownComponent() && !actual.hasUnknownComponent() && !input.accepts(expected, actual))
			throw new TyperError(input.filePath, input.position,
				"object literal field "
				+ name
				+ ": "
				+ actual.getDisplay()
				+ " is not compatible with "
				+ expected.getDisplay());
		if (identifier) {
			final type = expected == null || expected.hasUnknownComponent() ? actual : expected;
			literal.push(TyAnonymousField.inferred(name, type, field != null && field.kind.match(Variable(true, _, _))));
		}
	}
	for (field in fields)
		if (!field.isOptional && input.names.indexOf(field.name) < 0)
			throw new TyperError(input.filePath, input.position, "missing object literal field " + field.name);
	return TyType.declaredAnonymous(literal);
}
