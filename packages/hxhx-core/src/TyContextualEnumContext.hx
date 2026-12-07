/**
	Select when a peer type supplies contextual lookup for bare enum or enum-abstract values.

	Why
	- In Haxe 4.3.7, `parent.nodeType != Element` resolves unqualified `Element` from the
	  left operand's `XmlType` (`enum abstract XmlType(Int)`), even when the current module
	  does not import `XmlType`. The same contextual lookup applies to ordering comparisons
	  (`<`, `<=`, `>`, `>=`), assignments (`k = Two`), null-coalescing (`nk ?? Zero`), and
	  ordinary enums (`color == Red`, `option == None`).
	- Without that context, `Element` stayed unresolved, fell back to the legacy string tag
	  path, and caused JavaScript output to emit `"Element"` (or an unrelated global class
	  reference such as `HTMLElement`) instead of the underlying integer value `0`.
	- Passing `leftType` unconditionally as a hard expected type on every comparison would
	  reject custom `@:op` comparisons whose right operand has a different type (such as
	  `kind == id("0")` where `@:op(A == B)` accepts `String`).

	What / How
	- `comparisonRightExpected` returns `leftType` only when `leftType` resolves to an enum
	  abstract or ordinary enum and `right` contains an unshadowed bare member name declared
	  by that owner (directly or inside grouping, conditionals, blocks, switches, or `??`).
	- Both `TyperStage` (during inference) and `TypedBodyBuilder` (when building the typed
	  tree) call this helper so inference and typed-tree publication select the same member.
**/
class TyContextualEnumContext {
	/**
		Fast structural check for expressions that could contain a bare member name.
		Used to skip extra left-operand type queries on simple literals during assignment.
	**/
	public static function mayContainBareName(expression:HxExpr):Bool {
		if (expression == null)
			return false;
		return switch (expression) {
			case EIdent(_) | EEnumValue(_):
				true;
			case EParenthesized(inner, _) | EPrivateAccess(inner, _) | EDiscardThen(_, inner):
				mayContainBareName(inner);
			case ECall(EIdent("__hxhx_expr_meta"), [_, _, inner]):
				mayContainBareName(inner);
			case ECall(EIdent(_) | EEnumValue(_), _):
				true;
			case ETernary(_, whenTrue, whenFalse): mayContainBareName(whenTrue) || mayContainBareName(whenFalse);
			case ESourceIf(_, whenTrue, whenFalse, _): whenFalse != null && (mayContainBareName(whenTrue) || mayContainBareName(whenFalse));
			case ESourceGroup(children, _): children != null && children.length > 0 && mayContainBareName(children[children.length - 1]);
			case EBinop("??", _, fallback):
				mayContainBareName(fallback);
			case ESwitch(_, _, bodies):
				if (bodies == null) false else {
					var found = false;
					for (body in bodies)
						if (mayContainBareName(body)) {
							found = true;
							break;
						}
					found;
				}
			case ESourceTry(_, bodies, _):
				if (bodies == null) false else {
					var found = false;
					for (body in bodies)
						if (mayContainBareName(body)) {
							found = true;
							break;
						}
					found;
				}
			case _:
				false;
		};
	}

	/**
		Return `peerType` when it resolves to an enum abstract or ordinary enum and `operand`
		contains an unshadowed bare member declared by that owner; otherwise return null.
	**/
	public static function comparisonRightExpected(operand:HxExpr, peerType:Null<TyType>, scope:TyFunctionEnv, context:TyperContext):Null<TyType> {
		if (operand == null || peerType == null || context == null || scope == null)
			return null;
		final index = context.getIndex();
		if (index == null)
			return null;
		final enumAbstract = TyperContext.expectedEnumAbstract(index, peerType);
		final enumOwner = enumAbstract == null ? TyperContext.expectedEnumOwner(index, peerType) : null;
		if (enumAbstract == null && enumOwner == null)
			return null;
		return referencesDeclaredMember(operand, enumAbstract, enumOwner, scope, context) ? peerType : null;
	}

	static function referencesDeclaredMember(expression:HxExpr, enumAbstract:Null<TyAbstractInfo>, enumOwner:Null<TyNominalInfo>, scope:TyFunctionEnv,
			context:TyperContext):Bool {
		if (expression == null)
			return false;
		return switch (expression) {
			case EIdent(name) | EEnumValue(name):
				isUnshadowedMemberValue(name, enumAbstract, enumOwner, scope, context);
			case EParenthesized(inner, _) | EPrivateAccess(inner, _) | EDiscardThen(_, inner):
				referencesDeclaredMember(inner, enumAbstract, enumOwner, scope, context);
			case ECall(EIdent("__hxhx_expr_meta"), [_, _, inner]):
				referencesDeclaredMember(inner, enumAbstract, enumOwner, scope, context);
			case ECall(callee, _):
				if (enumOwner == null) false else switch (callee) {
					case EIdent(name) | EEnumValue(name):
						isUnshadowedEnumConstructorCall(name, enumOwner, scope, context);
					case _:
						false;
				};
			case ETernary(_, whenTrue, whenFalse): referencesDeclaredMember(whenTrue, enumAbstract, enumOwner, scope,
					context) || referencesDeclaredMember(whenFalse, enumAbstract, enumOwner, scope, context);
			case ESourceIf(_, whenTrue, whenFalse, _): whenFalse != null && (referencesDeclaredMember(whenTrue, enumAbstract, enumOwner, scope, context)
					|| referencesDeclaredMember(whenFalse, enumAbstract, enumOwner, scope, context));
			case ESourceGroup(children, _): children != null && children.length > 0 && referencesDeclaredMember(children[children.length - 1], enumAbstract,
					enumOwner, scope, context);
			case EBinop("??", _, fallback):
				referencesDeclaredMember(fallback, enumAbstract, enumOwner, scope, context);
			case ESwitch(_, _, bodies):
				if (bodies == null) false else {
					var found = false;
					for (body in bodies)
						if (referencesDeclaredMember(body, enumAbstract, enumOwner, scope, context)) {
							found = true;
							break;
						}
					found;
				}
			case ESourceTry(_, bodies, _):
				if (bodies == null) false else {
					var found = false;
					for (body in bodies)
						if (referencesDeclaredMember(body, enumAbstract, enumOwner, scope, context)) {
							found = true;
							break;
						}
					found;
				}
			case _:
				false;
		};
	}

	static function isShadowedLocally(name:String, scope:TyFunctionEnv, context:TyperContext):Bool {
		if (name == null || name.length == 0 || scope.resolveSymbol(name) != null)
			return true;
		final current = context.currentClass();
		if (current != null
			&& (current.fieldInfo(name) != null || (!scope.isStaticContext() && context.instanceField(name, current) != null)))
			return true;
		return (!scope.isStaticContext() && context.instanceMethodOwner(name) != null)
			|| (current != null && current.staticMethodCandidates(name).length > 0);
	}

	static function isUnshadowedMemberValue(name:String, enumAbstract:Null<TyAbstractInfo>, enumOwner:Null<TyNominalInfo>, scope:TyFunctionEnv,
			context:TyperContext):Bool {
		if (isShadowedLocally(name, scope, context))
			return false;
		if (enumAbstract != null) {
			final field = enumAbstract.fieldInfo(name);
			return field != null && field.getIsStatic() && field.getConstant().isEnumValue();
		}
		if (enumOwner != null) {
			final field = enumOwner.fieldInfo(name);
			final identity = field == null ? null : field.getType().getNominalIdentity();
			return field != null
				&& field.getIsStatic()
				&& field.getIsPublic()
				&& identity != null
				&& identity.getCanonicalName() == enumOwner.getIdentity().getCanonicalName();
		}
		return false;
	}

	static function isUnshadowedEnumConstructorCall(name:String, enumOwner:TyNominalInfo, scope:TyFunctionEnv, context:TyperContext):Bool {
		if (isShadowedLocally(name, scope, context))
			return false;
		for (candidate in enumOwner.staticMethodCandidates(name)) {
			final declaration = enumOwner.declarationForSignature(candidate);
			if (declaration != null && declaration.getIsEnumConstructor())
				return true;
		}
		return false;
	}
}
