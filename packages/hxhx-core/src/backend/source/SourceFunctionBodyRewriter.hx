package backend.source;

/**
	Rebuild one source-shaped function body and apply a post-order expression
	transform.

	Target-specific lowerings use this shared structural walk while their own
	callback decides which already-typed expression needs a target marker. The
	rewriter preserves statement positions, declaration metadata, and expression
	evaluation order; it owns no semantic lookup or mutable request state.
**/
class SourceFunctionBodyRewriter {
	public static function body(statements:Array<HxStmt>, transform:HxExpr->HxExpr):Array<HxStmt> {
		if (transform == null)
			throw "source function body rewriter requires an expression transform";
		return bodyWithOriginal(statements, (_, rebuilt) -> transform(rebuilt));
	}

	/** Validate occurrence-owned facts against the original node while transforming rebuilt children. */
	public static function bodyWithOriginal(statements:Array<HxStmt>, transform:(HxExpr, HxExpr) -> HxExpr):Array<HxStmt> {
		if (transform == null)
			throw "source function body rewriter requires an expression transform";
		return statements == null ? [] : [for (statement in statements) statementNode(statement, transform)];
	}

	/** Apply the same original-node contract to a typed field initializer. */
	public static function expressionWithOriginal(value:HxExpr, transform:(HxExpr, HxExpr) -> HxExpr):HxExpr
		return expressionNode(value, transform);

	static function nullableExpression(value:Null<HxExpr>, transform:(HxExpr, HxExpr) -> HxExpr):Null<HxExpr>
		return value == null ? null : expressionNode(value, transform);

	static function statementNode(statement:HxStmt, transform:(HxExpr, HxExpr) -> HxExpr):HxStmt {
		return switch (statement) {
			case SGuardedSwitch(value, enabled, plan, bodies, position):
				SGuardedSwitch(expressionNode(value, transform), expressionNode(enabled, transform), plan,
					[for (body in bodies) statementNode(body, transform)], position);
			case STargetScope(kind, body, position): STargetScope(kind, statementNode(body, transform), position);
			case SBlock(statements, position):
				SBlock([for (child in statements) statementNode(child, transform)], position);
			case SVar(name, typeHint, initializer, position, metadata):
				SVar(name, typeHint, nullableExpression(initializer, transform), position, metadata == null ? [] : metadata.copy());
			case SIf(condition, thenBranch, elseBranch, position):
				SIf(expressionNode(condition, transform), statementNode(thenBranch, transform),
					elseBranch == null ? null : statementNode(elseBranch, transform), position);
			case SForIn(name, iterable, loopBody, position):
				SForIn(name, expressionNode(iterable, transform), statementNode(loopBody, transform), position);
			case SForKeyValue(keyName, valueName, iterable, loopBody, position):
				SForKeyValue(keyName, valueName, expressionNode(iterable, transform), statementNode(loopBody, transform), position);
			case SWhile(condition, loopBody, position):
				SWhile(expressionNode(condition, transform), statementNode(loopBody, transform), position);
			case SDoWhile(loopBody, condition, position):
				SDoWhile(statementNode(loopBody, transform), expressionNode(condition, transform), position);
			case SSwitch(scrutinee, patterns, bodies, position, exhaustive):
				SSwitch(expressionNode(scrutinee, transform), patterns == null ? [] : patterns.copy(),
					bodies == null ? [] : [for (body in bodies) statementNode(body, transform)], position, exhaustive);
			case STry(tryBody, catches, position):
				STry(statementNode(tryBody, transform), [
					for (item in catches)
						{
							name: item.name,
							typeHint: item.typeHint,
							body: statementNode(item.body, transform)
						}
				], position);
			case SThrow(value, position):
				SThrow(expressionNode(value, transform), position);
			case SReturn(value, position):
				SReturn(expressionNode(value, transform), position);
			case SExpr(value, position):
				SExpr(expressionNode(value, transform), position);
			case SBreak(_) | SContinue(_) | SReturnVoid(_):
				statement;
		};
	}

	static function expressionNode(value:HxExpr, transform:(HxExpr, HxExpr) -> HxExpr):HxExpr {
		final rebuilt:HxExpr = switch (value) {
			case ESourceIf(condition, whenTrue, whenFalse, position):
				ESourceIf(expressionNode(condition, transform), expressionNode(whenTrue, transform), nullableExpression(whenFalse, transform), position);
			case ESourceTry(catches, bodies, position):
				ESourceTry(catches.copy(), [for (body in bodies) expressionNode(body, transform)], position);
			case ESourceFor(binding, iterable, body, position):
				ESourceFor(binding, expressionNode(iterable, transform), expressionNode(body, transform), position);
			case EThrow(thrown, position):
				EThrow(expressionNode(thrown, transform), position);
			case ESourceGroup(children, position):
				ESourceGroup([for (child in children) expressionNode(child, transform)], position);
			case ESourceFunction(facts, body, defaults, position):
				ESourceFunction(facts, expressionNode(body, transform), [for (entry in defaults) expressionNode(entry, transform)], position);
			case ELoweredControl(kind, target, children, position):
				ELoweredControl(kind, target, [for (child in children) expressionNode(child, transform)], position);
			case EField(receiver, field):
				EField(expressionNode(receiver, transform), field);
			case ENullSafeField(receiver, field):
				ENullSafeField(expressionNode(receiver, transform), field);
			case ECall(callee, arguments, range):
				ECall(expressionNode(callee, transform), [for (argument in arguments) expressionNode(argument, transform)], range);
			case EMacroExpr(inner, wrappers):
				EMacroExpr(expressionNode(inner, transform), wrappers == null ? [] : wrappers.copy());
			case ELambda(arguments, lambdaBody, signature):
				ELambda(arguments == null ? [] : arguments.copy(), expressionNode(lambdaBody, transform), signature);
			case ESwitch(scrutinee, patterns, expressions):
				ESwitch(expressionNode(scrutinee, transform), patterns == null ? [] : patterns.copy(),
					expressions == null ? [] : [for (item in expressions) expressionNode(item, transform)]);
			case ENew(typePath, arguments):
				ENew(typePath, [for (argument in arguments) expressionNode(argument, transform)]);
			case EUnop(op, fixity, inner):
				EUnop(op, fixity, expressionNode(inner, transform));
			case EBinop(op, left, right):
				EBinop(op, expressionNode(left, transform), expressionNode(right, transform));
			case ETernary(condition, thenExpression, elseExpression):
				ETernary(expressionNode(condition, transform), expressionNode(thenExpression, transform), expressionNode(elseExpression, transform));
			case EAnon(fieldNames, fieldValues):
				EAnon(fieldNames == null ? [] : fieldNames.copy(),
					fieldValues == null ? [] : [for (fieldValue in fieldValues) expressionNode(fieldValue, transform)]);
			case EArrayComprehension(name, iterable, guardExpression, yieldExpression):
				EArrayComprehension(name, expressionNode(iterable, transform), nullableExpression(guardExpression, transform),
					expressionNode(yieldExpression, transform));
			case EArrayDecl(values, range):
				EArrayDecl([for (item in values) expressionNode(item, transform)], range);
			case EArrayAccess(array, index):
				EArrayAccess(expressionNode(array, transform), expressionNode(index, transform));
			case ERange(start, end):
				ERange(expressionNode(start, transform), expressionNode(end, transform));
			case EDiscardThen(effect, continuation):
				EDiscardThen(expressionNode(effect, transform), expressionNode(continuation, transform));
			case ECast(inner, typeHint):
				ECast(expressionNode(inner, transform), typeHint);
			case ECheckType(inner, typeHint):
				ECheckType(expressionNode(inner, transform), typeHint);
			case EUntyped(inner):
				EUntyped(expressionNode(inner, transform));
			case EParenthesized(inner, position):
				EParenthesized(expressionNode(inner, transform), position);
			case EReturn(inner):
				EReturn(nullableExpression(inner, transform));
			case EVars(declarations):
				EVars([for (declaration in declarations) expressionNode(declaration, transform)]);
			case EVariableDeclaration(name, typeHint, initializer, position, isFinal, isStatic):
				EVariableDeclaration(name, typeHint, nullableExpression(initializer, transform), position, isFinal, isStatic);
			case EWhile(condition, body, bodyIsBlock, position, loopKind):
				EWhile(expressionNode(condition, transform), [for (item in body) expressionNode(item, transform)], bodyIsBlock, position, loopKind);
			case _:
				value;
		};
		return transform(value, rebuilt);
	}
}
