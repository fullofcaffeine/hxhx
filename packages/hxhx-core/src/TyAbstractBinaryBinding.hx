private typedef TyBinaryCandidateMatch = {
	final info:TyAbstractBinaryOperatorInfo;
	final reverseArguments:Bool;
	final sourceLeftArgument:TyAbstractBinaryArgument;
	final sourceRightArgument:TyAbstractBinaryArgument;
	final resultConversion:Null<TyAbstractBinaryConversion>;
};

/**
	Selects one exact abstract binary declaration in the shared typer.

	Declarations are tried in source order, with the left abstract before the right.
	The first applicable declaration wins; conversion scores only choose argument
	orientation within one commutative declaration. The selected operand and compound-result
	conversion plans travel with the binding, so shared lowering does not repeat
	overload logic and backends never infer conversions from target carriers.
	Explicit compound declarations are calls without invented writeback. Only a
	missing explicit compound declaration may reuse the matching base operator and
	request shared place/writeback lowering.
**/
class TyAbstractBinaryBinding {
	static function validateBodyless(index:TyperIndex, binding:TyBoundAbstractBinaryOperator, filePath:String):TyBoundAbstractBinaryOperator {
		final info = binding.getOperatorInfo();
		if (!info.getDeclaration().getHasBody())
			TyAbstractNativeBinaryOperation.validate(info, index, filePath);
		return binding;
	}

	static function containsTypeParameter(type:TyType):Bool {
		if (type == null)
			return false;
		if (type.isTypeParameter())
			return true;
		if (type.isNullable())
			return containsTypeParameter(type.getNullableInner());
		if (type.isFunction()) {
			for (argument in type.getFunctionArguments())
				if (containsTypeParameter(argument))
					return true;
			return containsTypeParameter(type.getFunctionReturn());
		}
		for (argument in type.getTypeArguments())
			if (containsTypeParameter(argument))
				return true;
		return false;
	}

	static function collect(index:TyperIndex, leftType:TyType, rightType:TyType, op:String):Array<TyAbstractBinaryOperatorInfo> {
		final out = new Array<TyAbstractBinaryOperatorInfo>();
		final seen = new haxe.ds.StringMap<Bool>();
		for (operandType in [leftType, rightType]) {
			final identity = operandType == null ? null : operandType.getNominalIdentity();
			final info = identity == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
			if (info == null)
				continue;
			for (candidate in info.getBinaryOperators(op)) {
				final key = candidate.getDeclaration().getIdentity().getCanonicalKey();
				if (!seen.exists(key)) {
					seen.set(key, true);
					out.push(candidate);
				}
			}
		}
		return out;
	}

	static function hasAbstractOperand(index:TyperIndex, leftType:TyType, rightType:TyType):Bool {
		for (operandType in [leftType, rightType]) {
			final identity = operandType == null ? null : operandType.getNominalIdentity();
			if (identity != null && index.getAbstractByFullName(identity.getCanonicalName()) != null)
				return true;
		}
		return false;
	}

	static function ensureNonGeneric(candidate:TyAbstractBinaryOperatorInfo, filePath:String, position:HxPos):Void {
		final declaration = candidate.getDeclaration();
		final owner = declaration.getOwner();
		if (declaration.getTypeParameters().length > 0
			|| containsTypeParameter(candidate.getLeftType())
			|| containsTypeParameter(candidate.getRightType())
			|| containsTypeParameter(candidate.getResultType()))
			throw new TyperError(filePath, position,
				"Generic abstract binary operator is not supported yet: "
				+ owner.getCanonicalName()
				+ " via "
				+ declaration.getIdentity().getCanonicalKey());
	}

	static function isOwnedParameter(parameter:TyTypeParameterId, owned:Array<TyTypeParameterId>):Bool {
		for (item in owned)
			if (item.equals(parameter))
				return true;
		return false;
	}

	static function containsUnboundOwnedParameter(type:TyType, owned:Array<TyTypeParameterId>, bindings:haxe.ds.StringMap<TyType>):Bool {
		if (type == null)
			return false;
		final parameter = type.getTypeParameterIdentity();
		if (parameter != null)
			return isOwnedParameter(parameter, owned) && !bindings.exists(parameter.getCanonicalKey());
		if (type.isNullable())
			return containsUnboundOwnedParameter(type.getNullableInner(), owned, bindings);
		if (type.isFunction()) {
			for (argument in type.getFunctionArguments())
				if (containsUnboundOwnedParameter(argument, owned, bindings))
					return true;
			return containsUnboundOwnedParameter(type.getFunctionReturn(), owned, bindings);
		}
		for (argument in type.getTypeArguments())
			if (containsUnboundOwnedParameter(argument, owned, bindings))
				return true;
		return false;
	}

	/**
		Recursively match declared parameter syntax against an actual operand to bind
		still-unbound owned type parameters (`Pointer<T>` <-> `Pointer<Int>`,
		`MyType<U, D>` <-> `MyType<Int, Array<Int>>`). Already-bound parameters and
		parameters owned by another binder are skipped so final argument/conversion
		checking decides compatibility (including contravariant callbacks and widening).
	**/
	public static function bindParameters(declared:TyType, actual:TyType, owned:Array<TyTypeParameterId>, bindings:haxe.ds.StringMap<TyType>,
			depth:Int = 0):Bool {
		if (declared == null || !containsUnboundOwnedParameter(declared, owned, bindings))
			return true;
		if (depth > 8 || actual == null)
			return false;
		final parameter = declared.getTypeParameterIdentity();
		if (parameter != null) {
			if (!isOwnedParameter(parameter, owned))
				return true;
			final key = parameter.getCanonicalKey();
			if (bindings.exists(key))
				return true;
			if (actual.hasUnknownComponent())
				return false;
			bindings.set(key, actual);
			return true;
		}
		final revealedDeclared = TyAliasExpansion.reveal(declared);
		final revealedActual = TyAliasExpansion.reveal(actual);
		if (revealedDeclared.isNullable())
			return bindParameters(revealedDeclared.unwrapNull(), revealedActual.unwrapNull(), owned, bindings, depth + 1);
		if (revealedDeclared.isFunction() && revealedActual.isFunction()) {
			final dArgs = revealedDeclared.getFunctionArguments();
			final aArgs = revealedActual.getFunctionArguments();
			if (dArgs.length != aArgs.length)
				return false;
			for (i in 0...dArgs.length)
				if (!bindParameters(dArgs[i], aArgs[i], owned, bindings, depth + 1))
					return false;
			return bindParameters(revealedDeclared.getFunctionReturn(), revealedActual.getFunctionReturn(), owned, bindings, depth + 1);
		}
		final dId = revealedDeclared.getNominalIdentity();
		final aId = revealedActual.getNominalIdentity();
		if (dId != null && aId != null && dId.equals(aId)) {
			final dArgs = revealedDeclared.getTypeArguments();
			final aArgs = revealedActual.getTypeArguments();
			if (dArgs.length != aArgs.length)
				return false;
			for (i in 0...dArgs.length)
				if (!bindParameters(dArgs[i], aArgs[i], owned, bindings, depth + 1))
					return false;
			return true;
		}
		return false;
	}

	/** Whether concrete `boundArg` satisfies a substituted parameter constraint `resolvedBound`. **/
	public static function satisfiesConstraint(index:TyperIndex, resolvedBound:TyType, boundArg:TyType):Bool {
		if (resolvedBound == null || boundArg == null || boundArg.hasUnknownComponent())
			return false;
		if (TyAbstractBinaryConversion.select(index, resolvedBound, boundArg) != null)
			return true;
		final basic = TyAssignmentCompatibility.classify(resolvedBound, boundArg, Unchecked);
		if (basic == Compatible)
			return true;
		return TyStructuralConstraint.constrain(index, new TyInferenceSolver("op-constraint"), TyInferenceSolver.fromType(boundArg), resolvedBound);
	}

	/**
		The operator with enclosing-abstract and method-level type parameters bound to the operands
		that its first and second parameters receive. Haxe 4.3.7 gives each parameter a constrained
		monomorph and unifies the operands with the mapped argument types (`operators.ml`). Returns
		null when an operand fails to match or breaks a substituted constraint.
	**/
	static function instantiate(index:TyperIndex, candidate:TyAbstractBinaryOperatorInfo, firstOperand:TyType, secondOperand:TyType, filePath:String,
			position:HxPos):Null<TyAbstractBinaryOperatorInfo> {
		final declaration = candidate.getDeclaration();
		final methodParams = declaration.getTypeParameterIds();
		final ownerAbstract = declaration.getIsStatic() ? null : index.getAbstractByFullName(declaration.getOwner().getCanonicalName());
		final ownerParams = ownerAbstract == null ? [] : ownerAbstract.getTypeParameterIds();
		if (methodParams.length == 0 && ownerParams.length == 0) {
			ensureNonGeneric(candidate, filePath, position);
			return candidate;
		}
		final bindings = new haxe.ds.StringMap<TyType>();
		if (ownerParams.length > 0) {
			final ownerIdentity = ownerAbstract.getIdentity();
			// For instance operators, bind enclosing abstract type parameters only from
			// parameter positions whose declared type is the owning abstract (normally the
			// receiver `leftType`), never from arbitrary parameter positions such as `x:T`
			// or contravariant callbacks `Handler<T>`.
			final declaredLeftId = TyAliasExpansion.revealNonNullable(candidate.getLeftType()).getNominalIdentity();
			final declaredRightId = TyAliasExpansion.revealNonNullable(candidate.getRightType()).getNominalIdentity();
			final leftRevealed = firstOperand == null ? null : TyAliasExpansion.revealNonNullable(firstOperand);
			final rightRevealed = secondOperand == null ? null : TyAliasExpansion.revealNonNullable(secondOperand);
			if (declaredLeftId != null
				&& declaredLeftId.equals(ownerIdentity)
				&& leftRevealed != null
				&& leftRevealed.getNominalIdentity() != null
				&& leftRevealed.getNominalIdentity().equals(ownerIdentity)
				&& !bindParameters(candidate.getLeftType(), leftRevealed, ownerParams, bindings))
				return null;
			if (declaredRightId != null
				&& declaredRightId.equals(ownerIdentity)
				&& rightRevealed != null
				&& rightRevealed.getNominalIdentity() != null
				&& rightRevealed.getNominalIdentity().equals(ownerIdentity)
				&& !bindParameters(candidate.getRightType(), rightRevealed, ownerParams, bindings))
				return null;
		}
		if (methodParams.length > 0) {
			if (!bindParameters(candidate.getLeftType(), firstOperand, methodParams, bindings)
				|| !bindParameters(candidate.getRightType(), secondOperand, methodParams, bindings))
				return null;
		}
		final constraints = declaration.getResolvedTypeParameterConstraints();
		for (parameter in methodParams) {
			final key = parameter.getCanonicalKey();
			if (!bindings.exists(key))
				return null;
			final boundArg = bindings.get(key);
			final bounds = constraints.exists(key) ? constraints.get(key) : [];
			for (bound in bounds) {
				final resolvedBound = TyTypeSubstitution.apply(bound, bindings);
				if (!satisfiesConstraint(index, resolvedBound, boundArg))
					return null;
			}
		}
		for (parameter in ownerParams) {
			final key = parameter.getCanonicalKey();
			if (!bindings.exists(key))
				continue;
			final boundArg = bindings.get(key);
			for (bound in index.getParameterBounds(parameter)) {
				final resolvedBound = TyTypeSubstitution.apply(bound, bindings);
				if (!satisfiesConstraint(index, resolvedBound, boundArg))
					return null;
			}
		}
		final effective = withEffectiveResult(index, candidate);
		final left = TyTypeSubstitution.apply(effective.getLeftType(), bindings);
		final right = TyTypeSubstitution.apply(effective.getRightType(), bindings);
		final result = TyTypeSubstitution.apply(effective.getResultType(), bindings);
		if (containsTypeParameter(left) || containsTypeParameter(right) || containsTypeParameter(result))
			return null;
		return new TyAbstractBinaryOperatorInfo(effective.getOperator(), declaration, left, right, result, effective.getIsCommutative());
	}

	/** Keep declaration order; conversion quality only chooses one declaration's orientation. */
	static function firstMatch(index:TyperIndex, candidates:Array<TyAbstractBinaryOperatorInfo>, leftType:TyType, rightType:TyType, filePath:String,
			position:HxPos, ?indexedLeft:TyIndexedNullableAbstractOperand):Null<TyBinaryCandidateMatch> {
		for (generic in candidates) {
			final equality = generic.getOperator() == "==" || generic.getOperator() == "!=";
			// Each orientation binds the operator's own type parameters from its operands.
			final candidate = instantiate(index, generic, leftType, rightType, filePath, position);
			final directLeft = candidate == null ? null : argument(index, candidate.getLeftType(), leftType, equality, indexedLeft);
			final directRight = candidate == null ? null : argument(index, candidate.getRightType(), rightType, equality);
			final directScore = directLeft == null || directRight == null ? -1 : directLeft.getScore() + directRight.getScore();
			if (generic.getIsCommutative()) {
				final reversed = instantiate(index, generic, rightType, leftType, filePath, position);
				final reverseLeft = reversed == null ? null : argument(index, reversed.getRightType(), leftType, equality, indexedLeft);
				final reverseRight = reversed == null ? null : argument(index, reversed.getLeftType(), rightType, equality);
				final reverseScore = reverseLeft == null || reverseRight == null ? -1 : reverseLeft.getScore() + reverseRight.getScore();
				if (reverseScore > directScore)
					return {
						info: reversed,
						reverseArguments: true,
						sourceLeftArgument: reverseLeft,
						sourceRightArgument: reverseRight,
						resultConversion: null
					};
			}
			if (directScore >= 0)
				return {
					info: candidate,
					reverseArguments: false,
					sourceLeftArgument: directLeft,
					sourceRightArgument: directRight,
					resultConversion: null
				};
		}
		return null;
	}

	/**
		Match one operand to one declared parameter. Existing executable conversions are
		tried first against the raw actual type, so every ordinary result is unchanged.
		Only when none applies may the checked indexed getter be admitted, and only to
		its exact applied abstract. Callers pass `operand` for the source-left getter
		position only, whichever declaration parameter that position is oriented to.
	 */
	static function argument(index:TyperIndex, expected:TyType, actual:TyType, equality:Bool,
			?operand:TyIndexedNullableAbstractOperand):Null<TyAbstractBinaryArgument> {
		final plan = equality ? TyAbstractBinaryConversion.comparison(index, expected, actual) : TyAbstractBinaryConversion.select(index, expected, actual);
		if (plan != null)
			return TyAbstractBinaryArgument.converted(plan);
		return operand != null && operand.admits(expected, actual) ? TyAbstractBinaryArgument.indexed(operand, expected) : null;
	}

	/**
		The operator with its effective result type. The catalog keeps the declared signature, whose
		result is unknown for an operator without a written return type; the method's body supplies
		it (`TyMethodBodyResults`), as Haxe 4.3.7 types the call `a + b` that `a += b` stands for.
		A compound assignment needs that result to fit its destination.
	**/
	static function withEffectiveResult(index:TyperIndex, info:TyAbstractBinaryOperatorInfo):TyAbstractBinaryOperatorInfo {
		if (!info.getResultType().hasUnknownComponent())
			return info;
		final effective = index.getMethodBodyResults().signature(info.getDeclaration()).getReturnType();
		return effective.hasUnknownComponent() ? info : new TyAbstractBinaryOperatorInfo(info.getOperator(), info.getDeclaration(), info.getLeftType(),
			info.getRightType(), effective, info.getIsCommutative());
	}

	static function bind(match:TyBinaryCandidateMatch, op:String, requiresWriteback:Bool):TyBoundAbstractBinaryOperator {
		return new TyBoundAbstractBinaryOperator(op, match.info, match.reverseArguments, requiresWriteback, match.sourceLeftArgument,
			match.sourceRightArgument, match.resultConversion);
	}

	static function noApplicable(op:String, leftType:TyType, rightType:TyType, candidates:Array<TyAbstractBinaryOperatorInfo>, filePath:String,
			position:HxPos):TyperError {
		var detail = "";
		if (candidates.length == 1) {
			final candidate = candidates[0];
			detail = "; candidate "
				+ candidate.getDeclaration().getIdentity().getCanonicalKey()
				+ " requires "
				+ candidate.getLeftType().getDisplay()
				+ " and "
				+ candidate.getRightType().getDisplay();
		}
		return new TyperError(filePath, position,
			"No applicable abstract binary operator "
			+ op
			+ " for "
			+ leftType.getDisplay()
			+ " and "
			+ rightType.getDisplay()
			+ detail);
	}

	/**
		Whether an abstract operand declares an operator for `op` or for its base operator
		(`+` for `+=`). A compound failure on such an abstract comes from that declaration,
		as for `haxe.Int32`; an abstract without one fails for another reason.
	**/
	public static function declaresOperator(index:TyperIndex, leftType:TyType, rightType:TyType, op:String):Bool {
		if (index == null || leftType == null || rightType == null)
			return false;
		final baseOperator = HxBinaryOperatorTools.baseOperator(op);
		return collect(index, leftType, rightType, op).length > 0
			|| (baseOperator != null && collect(index, leftType, rightType, baseOperator).length > 0);
	}

	/** Ordinary Haxe operations that remain legal after overload lookup misses. **/
	public static function permitsOrdinaryFallback(op:String, leftType:TyType, rightType:TyType):Bool {
		if (HxBinaryOperatorTools.permitsOrdinaryAbstractFallback(op))
			return true;
		if (op == "+=" && leftType != null && leftType.getSemanticKey() == "primitive:String")
			return true;
		return op == "+"
			&& ((leftType != null && leftType.getDisplay() == "String") || (rightType != null && rightType.getDisplay() == "String"));
	}

	/** Select an exact declaration, or return null when neither operand is an abstract. **/
	public static function select(index:TyperIndex, leftType:TyType, rightType:TyType, op:String, filePath:String,
			position:HxPos):Null<TyBoundAbstractBinaryOperator>
		return selectWithOperand(index, leftType, rightType, op, filePath, position);

	/**
		Indexed-update entry over the same catalog, declaration order, orientation and
		generic rejection as `select`.

		`leftType` is the raw source-left getter type. When `operand` is present it must
		describe exactly that type; its applied abstract is then visible to declaration
		lookup, and it may be admitted unchanged to a parameter of that same applied
		abstract. The right-hand operand never receives this permission.
	 */
	public static function selectIndexed(index:TyperIndex, leftType:TyType, rightType:TyType, op:String, filePath:String, position:HxPos,
			operand:Null<TyIndexedNullableAbstractOperand>):Null<TyBoundAbstractBinaryOperator> {
		if (operand != null && operand.originalType.getSemanticKey() != leftType.getSemanticKey())
			throw "indexed binary lookup has another original getter type";
		return selectWithOperand(index, leftType, rightType, op, filePath, position, operand);
	}

	static function selectWithOperand(index:TyperIndex, leftType:TyType, rightType:TyType, op:String, filePath:String, position:HxPos,
			?indexedLeft:TyIndexedNullableAbstractOperand):Null<TyBoundAbstractBinaryOperator> {
		if (index == null || leftType == null || rightType == null || !HxBinaryOperatorTools.isAbstractOverloadable(op))
			return null;
		final equality = op == "==" || op == "!=";
		final lookupLeft = indexedLeft != null ? indexedLeft.applied : equality ? leftType.unwrapNull() : leftType;
		final lookupRight = equality ? rightType.unwrapNull() : rightType;
		if (!hasAbstractOperand(index, lookupLeft, lookupRight))
			return null;

		final explicitCandidates = collect(index, lookupLeft, lookupRight, op);
		final explicit = firstMatch(index, explicitCandidates, leftType, rightType, filePath, position, indexedLeft);
		if (explicit != null) {
			final info = withEffectiveResult(index, explicit.info);
			return validateBodyless(index, bind({
				info: info,
				reverseArguments: explicit.reverseArguments,
				sourceLeftArgument: explicit.sourceLeftArgument,
				sourceRightArgument: explicit.sourceRightArgument,
				resultConversion: explicit.resultConversion
			}, op, false), filePath);
		}

		final baseOperator = HxBinaryOperatorTools.baseOperator(op);
		if (baseOperator != null) {
			final baseCandidates = collect(index, lookupLeft, rightType, baseOperator);
			final match = firstMatch(index, baseCandidates, leftType, rightType, filePath, position, indexedLeft);
			if (match != null) {
				final info = withEffectiveResult(index, match.info);
				final resultConversion = TyAbstractBinaryConversion.select(index, leftType, info.getResultType());
				// A selected base operator must fit the destination. Do not silently
				// select a later declaration merely because its result would fit.
				if (resultConversion == null)
					throw noApplicable(op, leftType, rightType, [info], filePath, position);
				return validateBodyless(index, bind({
					info: info,
					reverseArguments: match.reverseArguments,
					sourceLeftArgument: match.sourceLeftArgument,
					sourceRightArgument: match.sourceRightArgument,
					resultConversion: resultConversion
				}, op, true), filePath);
			}
			// Inapplicable numeric overloads on the right do not forbid appending
			// that value to a String. Applicable authored operators still win above.
			if (permitsOrdinaryFallback(op, leftType, rightType))
				return null;
			if (explicitCandidates.length > 0)
				throw noApplicable(op, leftType, rightType, explicitCandidates, filePath, position);
			if (baseCandidates.length > 0)
				throw noApplicable(op, leftType, rightType, baseCandidates, filePath, position);
		}

		if (permitsOrdinaryFallback(op, leftType, rightType))
			return null;
		// No declared operator at all: one abstract operand may act through its `to`
		// primitive, as upstream allows; the caller then types the operation.
		// A compound whose place is the abstract would also need a write-back through
		// `from`; that is not lowered yet, so only a value operand may use this rule.
		final base = baseOperator == null ? op : baseOperator;
		final abstractPlace = baseOperator != null && TyAbstractPrimitiveOperation.view(index, lookupLeft) != null;
		if (explicitCandidates.length == 0
			&& !abstractPlace
			&& TyAbstractPrimitiveOperation.operation(index, base, lookupLeft, rightType) != null)
			return null;
		throw noApplicable(op, leftType, rightType, explicitCandidates, filePath, position);
	}
}
