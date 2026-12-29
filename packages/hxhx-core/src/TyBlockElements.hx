/**
	Only direct block elements marked with compiler metadata lose a lexical
	boundary. Keep the syntax tree intact for quotation and share the original
	expression identities between inference and typed-body replay.
**/
private function merged(expression:HxExpr):Null<Array<HxExpr>> {
	return switch expression {
		case ECall(EIdent("__hxhx_expr_meta"), [EString(":mergeBlock"), EString(_), ESourceGroup(inner, _)]):
			elements(inner);
		default: null;
	};
}

/** Avoid copying the ordinary case, including blocks with unrelated metadata. */
function elements(children:Array<HxExpr>):Array<HxExpr> {
	var result:Null<Array<HxExpr>> = null;
	for (i in 0...children.length) {
		final nested = merged(children[i]);
		if (nested != null) {
			if (result == null)
				result = children.slice(0, i);
			for (child in nested)
				result.push(child);
		} else if (result != null)
			result.push(children[i]);
	}
	return result == null ? children : result;
}

/** A spliced declaration in a statement list uses the same representation
	as a local parsed directly there, including its storage modifiers. */
function statements(expression:HxExpr, position:HxPos):Null<Array<HxStmt>> {
	final children = merged(expression);
	if (children == null)
		return null;
	final result = new Array<HxStmt>();
	for (child in children)
		switch child {
			case EVars(declarations):
				for (declaration in declarations) {
					final metadata = HxExprVarDecl.getMetadata(declaration);
					final flags = metadata == null ? [] : metadata.copy();
					if (HxExprVarDecl.getIsStatic(declaration))
						flags.push("__hxhx_local_static");
					if (HxExprVarDecl.getIsFinal(declaration))
						flags.push("__hxhx_local_final");
					result.push(SVar(HxExprVarDecl.getName(declaration), HxExprVarDecl.getTypeHint(declaration), HxExprVarDecl.getInitializer(declaration),
						HxExprVarDecl.getPosition(declaration), flags));
				}
			default:
				result.push(SExpr(child, position));
		}
	return result;
}
