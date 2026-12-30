package hxhx.macro;

/**
	Source comprehensions must go through the same loop lowering as statements.
	Each yield appends to one fresh array, including inside guards and nested loops.
	The final read shares its binding with the declaration and all appends.
**/
function comprehension(loop:TypedExpr, type:TyType, temps:MacroEnumSwitch):Array<TypedExpr> {
	// A still-open Array element has no conversion contract yet.
	final element = TypedArrayLiteral.elementType(type) ?? TyType.unknown();
	final pos = loop.getPosition();
	final binding = temps.temporary(type, "__hxhx_comp");
	final name = binding.getSourceName();
	final result = TypedExpr.localRead(name, type, pos, binding);
	return [
		TypedExpr.temporary(name, "", TypedExpr.arrayDecl([], type, pos), TyType.fromHintText("Void"), pos, binding),
		TypedArrayComprehensionLowering.appendYields(loop, result, element),
		result
	];
}

/**
	Cross generation exposes integer intervals and arrays as indexed loops.
	Bounds are evaluated once, array length is re-read, and a continue cannot
	bypass the increment. Other iterables use the selected protocol, saving
	each pair once before reading its key and value.
**/
function lower(node:TypedExpr, temps:MacroEnumSwitch):Null<Array<TypedExpr>> {
	final parts = node.getExpressions();
	final locals = node.getLocalBindings();
	// A nullable array can carry a third child describing its iterator fallback.
	if ((locals.length != 1 && locals.length != 2) || (parts.length != 2 && !(parts.length == 3 && parts[2].getTag() == IteratorProtocol)))
		return null;
	final source = parts[0];
	final range = source.getTag().match(Range | FixedRange);
	final applied = TyAliasExpansion.revealNonNullable(source.getType());
	final identity = applied.getNominalIdentity();
	if (!range && (identity == null || identity.getCanonicalName() != "Array")) {
		if (parts.length != 3)
			return null;
		final target:TyControlTarget = node.getControlTarget() ?? return null;
		return TypedIteratorProtocol.lowerExpression({
			protocol: parts[2],
			bindings: locals,
			body: parts[1],
			position: node.getPosition(),
			target: target,
			owner: target.getOwnerIdentity()
		}).getExpressions();
	}
	final pos = node.getPosition();
	final intType = TyType.fromHintText("Int");
	final voidType = TyType.fromHintText("Void");
	final variable = locals[locals.length - 1];
	final bounds = source.getExpressions();
	final start = range ? bounds[0] : TypedExpr.intLiteral(0, intType, pos);
	final end = range ? bounds[1] : source;
	final cursor = temps.payload(intType);
	final bound = temps.payload(end.getType(), 1);
	final i = TypedExpr.localRead("_g", intType, pos, cursor);
	final stop = TypedExpr.localRead("_g1", bound.getType(), pos, bound);
	final limit = range ? stop : TypedExpr.fieldRead(stop, "length", intType, pos);
	final condition = TypedExpr.binary("<", i, limit, TyType.fromHintText("Bool"), pos);
	final increment = TypedExpr.unary(Increment, range ? Postfix : Prefix, i, intType, pos);
	final current = range ? increment : TypedExpr.arrayAccess(stop, i, variable.getType(), pos);
	final body = new Array<TypedExpr>();
	if (locals.length == 2)
		body.push(TypedExpr.temporary(locals[0].getSourceName(), "", i, voidType, pos, locals[0]));
	body.push(TypedExpr.temporary(variable.getSourceName(), "", current, voidType, pos, variable));
	if (!range)
		body.push(increment);
	body.push(parts[1]);
	return [
		TypedExpr.temporary("_g", "", start, voidType, pos, cursor),
		TypedExpr.temporary("_g1", "", end, voidType, pos, bound),
		TypedExpr.controlWhile(condition, TypedExpr.block(body, voidType, pos), pos, node.getControlTarget(), Normal)
	];
}
