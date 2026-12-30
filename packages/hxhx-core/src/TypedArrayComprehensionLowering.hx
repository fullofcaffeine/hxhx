/**
	Turn each completing yield into an append while retaining authored control facts.
	The shared control lowerer still owns loop entry, scopes, abrupt exits, and
	sequencing. No new function or nested result array is introduced here.
 */
function appendYields(expression:TypedExpr, array:TypedExpr, element:TyType):TypedExpr {
	return transformYields(expression, value -> {
		if (!element.hasUnknownComponent() && value.getType().getSemanticKey() != element.getSemanticKey())
			throw "comprehension yield requires its selected element conversion";
		return TypedExpr.arrayAppend(array, value, value.getPosition());
	});
}

/** Both collections consume only the final, normally completing expression of each branch. */
function transformYields(expression:TypedExpr, emit:TypedExpr->TypedExpr):TypedExpr {
	final children = expression.getExpressions();
	return switch expression.getTag() {
		case Parenthesized:
			transformYields(children[0], emit);
		case SourceGroup if (children.length > 0):
			final last = children.length - 1;
			expression.withExpressions(children.slice(0, last).concat([transformYields(children[last], emit)]));
		case SourceFor:
			expression.withExpressions([children[0], transformYields(children[1], emit)].concat(children.slice(2)));
		case SourceIf:
			expression.withExpressions([children[0]].concat([for (index in 1...children.length) transformYields(children[index], emit)]));
		case _:
			expression.getType().isNoNormalCompletion() ? expression : emit(expression);
	};
}
