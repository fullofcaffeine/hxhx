/**
 * Checks one normally completing result against a function's written return type.
 * The typer calls this before joining branch types, so a Void branch cannot be
 * hidden by a value-producing branch. Throwing paths impose no result obligation.
 */
function check(actual:TyType, expected:Null<TyType>, filePath:String, position:HxPos, strict:Bool):Void {
	if (expected == null || actual.isNoNormalCompletion())
		return;
	if (actual.isVoid() && !expected.isVoid())
		throw new TyperError(filePath, position, "Missing return: " + expected.getDisplay());
	if (strict && ((expected.isVoid() && !actual.isVoid() && !actual.isUnknown()) || TyType.unify(expected, actual) == null))
		throw new TyperError(filePath, position, "lambda result " + actual.getDisplay() + " is not compatible with " + expected.getDisplay());
}

/**
	A later callback can inherit its parameter and result from an earlier call.
	Before adopting that result for an unresolved read, verify that the closed
	parameter actually has the field. Check the returned value after lookup so
	method calls still have the opportunity to resolve extensions.
**/
function checkProjection(value:HxExpr, scope:TyFunctionEnv, filePath:String, position:HxPos):Void {
	if (scope.isUntypedContext())
		return;
	function read(expression:HxExpr):Null<TyType> {
		return switch expression {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _): read(inner);
			case EIdent(name): final parameter = scope.resolveSymbol(name); parameter != null && parameter.getKind() == LambdaParameter ? parameter.getType() : null;
			case EField(receiver, field):
				final owner = read(receiver);
				if (owner == null || !TyAliasExpansion.revealNonNullable(owner).isAnonymous())
					return null;
				final member = TyStructuralFieldRead.resolve(owner, field);
				if (member == null)
					throw new TyperError(filePath, position, "Unknown field " + field + " on " + owner.getDisplay());
				member;
			case _: null;
		};
	}
	read(value);
}
