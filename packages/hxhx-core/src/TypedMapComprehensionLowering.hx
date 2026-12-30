/** Replace completing arrow yields with insertions while preserving loop and branch ownership. */
function insertYields(expression:TypedExpr, map:TypedExpr):TypedExpr {
	return TypedArrayComprehensionLowering.transformYields(expression, entry -> {
		final children = entry.getExpressions();
		if (entry.getTag() != Binary || entry.getTexts()[0] != "=>" || children.length != 2)
			throw "map comprehension requires a typed arrow yield";
		return TypedExpr.mapInsert(map, children[0], children[1], entry.getPosition());
	});
}
