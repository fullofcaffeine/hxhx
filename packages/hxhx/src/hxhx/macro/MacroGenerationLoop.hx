package hxhx.macro;

/**
	Cross generation exposes integer intervals and arrays as indexed loops.
	Bounds are evaluated once, array length is re-read, and a continue cannot
	bypass the increment. Keep the original loop binding and control target.
**/
function indexed(node:TypedExpr, temps:MacroEnumSwitch):Null<Array<TypedExpr>> {
	final parts = node.getExpressions();
	final locals = node.getLocalBindings();
	if (locals.length != 1 || parts.length != 2)
		return null;
	final source = parts[0];
	final range = source.getTag().match(Range | FixedRange);
	final applied = TyAliasExpansion.revealNonNullable(source.getType());
	final identity = applied.getNominalIdentity();
	if (!range && (identity == null || identity.getCanonicalName() != "Array"))
		return null;
	final pos = node.getPosition();
	final intType = TyType.fromHintText("Int");
	final voidType = TyType.fromHintText("Void");
	final variable = locals[0];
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
	final body = [
		TypedExpr.temporary(variable.getSourceName(), "", current, voidType, pos, variable)
	];
	if (!range)
		body.push(increment);
	body.push(parts[1]);
	return [
		TypedExpr.temporary("_g", "", start, voidType, pos, cursor),
		TypedExpr.temporary("_g1", "", end, voidType, pos, bound),
		TypedExpr.controlWhile(condition, TypedExpr.block(body, voidType, pos), pos, node.getControlTarget(), Normal)
	];
}
