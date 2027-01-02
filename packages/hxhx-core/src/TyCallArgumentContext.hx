/**
	Find callback, collection, enum or enum-abstract context shared by admitted callable
	parameters. An enum-abstract parameter lets a bare value such as `Fast` resolve through
	its expected type before candidate scoring, as an enum parameter does.
	Collection context reaches empty literals inside branches before inference seals
	them as Array<Dynamic>. Existing declared values keep their own types.
	Only arguments with an unambiguous source position get a context before operand
	typing: every argument of a fully supplied fixed list, and otherwise each argument
	whose parameter and all earlier parameters are required. `t.start(() -> trace(1), 1000)`
	for `start(callback:() -> Void, ms:Int, ?repeat:Int)` gives the callback its context,
	as upstream Haxe 4.3.7 does. Rest and optional-argument skipping keep their own owner.
 */
function shared(signatures:Array<TyFunSig>, arity:Int, ?methodParameters:Array<Array<TyTypeParameterId>>, ?declarationIndex:TyperIndex,
		?operands:Array<HxExpr>):Array<Null<TyType>> {
	if (methodParameters != null && methodParameters.length != signatures.length)
		throw "call context requires method binders for each signature";
	final positional = sharedPositionalCount(signatures, arity);
	if (positional == 0)
		return [for (_ in 0...arity) null];
	final arguments = substitutedArguments(signatures, methodParameters);
	final contexts = agreed(arguments, positional, declarationIndex, operands);
	return [for (index in 0...arity) index < positional ? contexts[index] : null];
}

/**
	Specialize one positional argument's expected context using method type-parameter bindings
	already collected from earlier arguments (`0...slot`), matching Haxe 4.3.7 left-to-right call
	argument typing (`Lambda.fold(["b","c"], (s, acc) -> s + acc, "a")` and `eq(enumVal, Ctor)`).
	Returns null when candidates disagree, any candidate's prefix conflicts, or the specialized
	parameter supplies no concrete callback input, collection, enum, or enum-abstract context.
**/
function prefixSpecialized(signatures:Array<TyFunSig>, arity:Int, methodParameters:Array<Array<TyTypeParameterId>>, prefixTypes:Array<TyType>, slot:Int,
		declarationIndex:TyperIndex, argument:HxExpr):Null<TyType> {
	// Give literal branches their field modifiers before joining them, even across optional slots.
	if (signatures.length == 1 && argument.match(ETernary(_, _, _) | ESourceIf(_, _, _, _)) && TypedAnonymousLiteral.isLiteral(argument)) {
		final sig = signatures[0];
		final args = sig.getArgs();
		final end = slot + args.length - arity + 1;
		if (sig.getArgRest().indexOf(true) < 0 && slot >= 0 && slot < args.length && end > slot && end <= args.length) {
			final opt = sig.getArgOptional();
			var stop = slot + 1;
			while (stop < end && stop - 1 < opt.length && opt[stop - 1])
				stop++;
			final rows = args.slice(slot, stop).filter(t -> TyAliasExpansion.revealNonNullable(t).isAnonymous());
			if (rows.length == 1 && !rows[0].hasUnknownComponent() && TyStructuralArgument.literalFits(argument, rows[0])) {
				final bindings = new haxe.ds.StringMap<TyType>();
				if (methodParameters != null && methodParameters.length == 1)
					for (parameter in methodParameters[0])
						bindings.set(parameter.getCanonicalKey(), TyType.unknown());
				return TyTypeSubstitution.apply(rows[0], bindings);
			}
		}
	}
	if (signatures.length == 0 || slot < 0 || slot >= sharedPositionalCount(signatures, arity))
		return null;
	if (methodParameters != null && methodParameters.length != signatures.length)
		throw "call context requires method binders for each signature";
	final literalArity = callbackArity(argument);
	var agreedExpected:Null<TyType> = null;
	for (candidateIndex in 0...signatures.length) {
		final signature = signatures[candidateIndex];
		final params = methodParameters == null ? [] : methodParameters[candidateIndex];
		final bindings = new haxe.ds.StringMap<TyType>();
		var nullableInput = false;
		if (params.length > 0 && slot > 0) {
			final inferred = TyMethodGenericBinding.bindings(signature, prefixTypes, slot, params, declarationIndex);
			if (inferred == null)
				return null;
			for (parameter in params) {
				final key = parameter.getCanonicalKey();
				var bound:TyType = inferred.get(key) ?? TyType.unknown();
				// A null seed gives a callback input a shape such as Array<Null<?>>.
				// Its body can then infer the content before the call is selected.
				if (literalArity >= 0 && bound.isUnknown() && TyMethodGenericBinding.receivesBareNull(signature, prefixTypes, parameter)) {
					bound = TyType.nullable(bound);
					for (input in signature.getArgs()[slot].getFunctionArguments())
						if (Lambda.exists(TyTypeSubstitution.parameterIdentities(input), parameter.equals))
							nullableInput = true;
				}
				bindings.set(key, bound);
			}
		} else {
			for (parameter in params)
				bindings.set(parameter.getCanonicalKey(), TyType.unknown());
		}
		final raw = TyTypeSubstitution.apply(signature.getArgs()[slot], bindings);
		final expected = argumentContext(raw);
		final admissible = if (literalArity >= 0) {
			if (!acceptsCallback(expected, literalArity, declarationIndex))
				continue;
			expected.isFunction() ? (nullableInput
				|| expected.getFunctionArguments().filter(type -> !type.hasUnknownComponent()).length > 0) : concreteDestination(expected);
		} else {
			TypedCollectionExpectation.context(expected) != null || (!expected.hasUnknownComponent()
				&& (TyperContext.expectedEnumOwner(declarationIndex, expected) != null
					|| TyperContext.expectedEnumAbstract(declarationIndex, expected) != null));
		};
		if (!admissible)
			return null;
		if (agreedExpected == null)
			agreedExpected = expected;
		else if (agreedExpected.getSemanticKey() != expected.getSemanticKey())
			return null;
	}
	return agreedExpected;
}

/** A nullable callback argument can choose between a literal and null. */
private function callbackArity(argument:HxExpr):Int {
	return switch unwrapParenthesized(argument) {
		case ELambda(names, _, _): names.length;
		case ESourceFunction(facts, _, _, _): facts.getArguments().length;
		case ESourceGroup([inner], _): callbackArity(inner);
		case ETernary(_, ENull, value) | ETernary(_, value, ENull) | ESourceIf(_, ENull, value, _) | ESourceIf(_, value, ENull, _):
			final branch = value ?? return -1;
			callbackArity(branch);
		case _: -1;
	};
}

/** Open and catch-all overloads remain contenders, but supply no signature of their own. */
private function concreteDestination(expected:TyType):Bool {
	final type = TyAliasExpansion.revealNonNullable(expected);
	return !type.hasUnknownComponent()
		&& !type.isDynamic()
		&& !type.isTypeParameter()
		&& !TyFunctionConstraint.isFunctionConstraint(type);
}

private function acceptsCallback(expected:TyType, arity:Int, index:TyperIndex):Bool {
	return expected.isFunction() || !concreteDestination(expected) || callbackInputs(expected, arity, index).length > 0;
}

/** Keep the abstract as the destination. Its conversion still has to accept the inferred function. */
private function callbackInputs(destination:TyType, arity:Int, index:TyperIndex):Array<TyType> {
	final matches = new Array<TyType>();
	for (input in TyAbstractConversionViews.inputs(index, TyAliasExpansion.revealNonNullable(destination))) {
		final candidate = TyAliasExpansion.revealNonNullable(input);
		if (candidate.isFunction() && candidate.getFunctionArguments().length == arity)
			matches.push(candidate);
	}
	return matches;
}

/**
	Only a declared conversion can supply a callback signature. A shared backing
	type alone gives no permission to pass a function. If two inputs disagree,
	leave inference open and let ordinary conversion selection check the value.
**/
function callback(destination:Null<TyType>, names:Array<String>, body:HxExpr, index:TyperIndex):Null<TyType> {
	final raw = destination ?? return null;
	final target = TyAliasExpansion.revealNonNullable(raw);
	if (target.isFunction())
		return target.getFunctionArguments().length == names.length ? target : null;
	final candidates = callbackInputs(target, names.length, index);
	final selected = candidates.shift() ?? return null;
	for (candidate in candidates)
		if (!TyAssignmentCompatibility.sameType(selected, candidate))
			return null;
	// A header's property requirements must be checked on its inference fork.
	// Method calls and forwarded members need the concrete receiver immediately.
	final parameters = selected.getFunctionArguments();
	for (slot in 0...parameters.length) {
		final id = TyAliasExpansion.revealNonNullable(parameters[slot]).getNominalIdentity();
		final owner = id == null ? null : index.getAbstractByFullName(id.getCanonicalName());
		if (owner == null || owner.isCoreType())
			continue;
		var property = false;
		TypedBackendSourceWalk.expression(body, expr -> switch expr {
			case EField(EIdent(receiver), field) if (receiver == names[slot] && owner.instanceMethod(field) == null && !owner.forwardsField(field)):
				property = true;
			case _:
		});
		if (property)
			return null;
	}
	return selected;
}

/**
	An omitted input can acquire an irreversible constraint from its body. For example,
	indexing an open input makes it an Array before a keyed abstract can offer its getter.
	Trial conflicting callback contracts on inference forks. A non-function sibling
	cannot supply a shared context, but must not prevent another candidate doing so.
**/
function deferredCallbacks(signatures:Array<TyFunSig>, args:Array<HxExpr>, sharedContexts:Array<Null<TyType>>):Array<Int> {
	final deferred = new Array<Int>();
	for (slot in 0...args.length) {
		if (sharedContexts[slot] != null)
			continue;
		final signature = switch unwrapParenthesized(args[slot]) {
			case ESourceFunction(facts, _, _, _): facts.getSignature();
			case ELambda(_, _, hint): hint;
			case _: continue;
		};
		if (signature != null && !Lambda.exists(signature.getParameters(), parameter -> parameter.typeHint == null))
			continue;
		for (candidate in signatures) {
			if (!candidate.acceptsArity(args.length))
				continue;
			final parameter = TyCallableSignature.argumentParameter(candidate, slot) ?? continue;
			if (TyAliasExpansion.revealNonNullable(parameter.type).isFunction()) {
				deferred.push(slot);
				break;
			}
		}
	}
	return deferred;
}

/** A bare anonymous expression can fall through to a later overload, unlike a block or return. */
function commitsIndexError(source:HxExpr):Bool {
	return switch unwrapParenthesized(source) {
		case ESourceFunction(facts, body, _, _) if (facts.getKind() == Anonymous): body.match(ESourceGroup(_, _) | EReturn(_));
		case _: true;
	};
}

private function unwrapParenthesized(expr:HxExpr):HxExpr {
	var current = expr;
	while (true)
		switch (current) {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _):
				current = inner;
			case _:
				return current;
		}
}

/**
	Find a concrete anonymous-structure parameter type agreed upon by every
	admitted candidate at each unambiguous positional slot.

	`shared` intentionally omits structural parameters because non-literal
	arguments (such as class instances or values needing overload/extension
	fallback) must not fail eager structural checks before candidate selection.
	Fresh anonymous literals (`{ ... }`), however, only consume this context
	during `TypedAnonymousLiteral.infer`; supplying it on the initial pass lets
	deeply nested anonymous-literal call trees (such as lowered `macro`
	reification `ExprDef.*({expr: ..., pos: ...})` calls) type once per level
	instead of re-inferring exponentially across candidate trials.
**/
function sharedAnonymous(signatures:Array<TyFunSig>, arity:Int, ?methodParameters:Array<Array<TyTypeParameterId>>):Array<Null<TyType>> {
	if (methodParameters != null && methodParameters.length != signatures.length)
		throw "call context requires method binders for each signature";
	final contexts:Array<Null<TyType>> = [for (_ in 0...arity) null];
	if (signatures.length == 0)
		return contexts;
	final positional = sharedPositionalCount(signatures, arity);
	if (positional == 0)
		return contexts;
	final arguments = substitutedArguments(signatures, methodParameters);
	for (index in 0...positional) {
		final expected = arguments[0][index];
		if (expected.hasUnknownComponent() || !TyAliasExpansion.revealNonNullable(expected).isAnonymous())
			continue;
		final key = expected.getSemanticKey();
		var same = true;
		for (candidateIndex in 1...arguments.length) {
			if (arguments[candidateIndex][index].getSemanticKey() != key) {
				same = false;
				break;
			}
		}
		if (same)
			contexts[index] = expected;
	}
	return contexts;
}

private function sharedPositionalCount(signatures:Array<TyFunSig>, arity:Int):Int {
	var positional = arity;
	for (signature in signatures) {
		final count = positionalArguments(signature, arity);
		if (count < positional)
			positional = count;
	}
	return positional;
}

/**
	Replace only method-owned binders with inference holes. Receiver and caller
	binders retain their exact identities so a generic result cannot become a
	rigid annotation on a callback body before that body supplies evidence.
**/
private function substitutedArguments(signatures:Array<TyFunSig>, methodParameters:Null<Array<Array<TyTypeParameterId>>>):Array<Array<TyType>> {
	return [
		for (index in 0...signatures.length) {
			final bindings = new haxe.ds.StringMap<TyType>();
			if (methodParameters != null) for (parameter in methodParameters[index])
				bindings.set(parameter.getCanonicalKey(), TyType.unknown());
			[
				for (type in signatures[index].getArgs())
					TyTypeSubstitution.apply(type, bindings)
			];
		}
	];
}

/**
	The number of leading arguments that must fill the parameter at their own index.
	A fully supplied fixed list places all of them. Omitted arguments must all be optional,
	and an optional parameter can be skipped, so placement stops at the first optional one.
**/
private function positionalArguments(signature:TyFunSig, arity:Int):Int {
	final parameters = signature.getArgs();
	final optional = signature.getArgOptional();
	final rest = signature.getArgRest().indexOf(true);
	if (!signature.acceptsArity(arity))
		return 0;
	if (rest < 0 && parameters.length == arity)
		return arity;
	var count = 0;
	while (count < arity && count != rest && optional[count] != true)
		count++;
	return count;
}

/** A known function value supplies its existing parameter row; omission and rest selection stay with call alignment. */
function functionValue(signature:TyCallableSignature, arity:Int, declarationIndex:TyperIndex, ?operands:Array<HxExpr>):Array<Null<TyType>> {
	final parameters = signature.getParameters();
	if (parameters.length != arity || parameters.filter(parameter -> parameter.isRest).length > 0)
		return [for (_ in 0...arity) null];
	return agreed([parameters.map(parameter -> parameter.type)], arity, declarationIndex, operands);
}

/**
	A function literal is non-null even when its parameter also accepts null.
	Use the inner signature to type the body, including an arrow that always
	throws. Argument selection still checks the original nullable parameter.
**/
private function argumentContext(parameter:TyType):TyType {
	final callback = TyAliasExpansion.revealNonNullable(parameter);
	if (!callback.isFunction())
		return parameter;
	return callback.getFunctionReturn().hasUnknownComponent() ? callback.withFunctionTypes(callback.getFunctionArguments(), TyType.unknown()) : callback;
}

/** Share the same admission and equality rules after each callable owner supplies its own binder view. */
private function agreed(arguments:Array<Array<TyType>>, arity:Int, declarationIndex:TyperIndex, operands:Null<Array<HxExpr>>):Array<Null<TyType>> {
	final contexts:Array<Null<TyType>> = [for (_ in 0...arity) null];
	if (arguments.length == 0)
		return contexts;
	for (index in 0...arity) {
		final literalArity = operands == null ? -1 : callbackArity(operands[index]);
		final candidates = literalArity < 0 ? arguments : arguments.filter(types -> acceptsCallback(argumentContext(types[index]), literalArity,
			declarationIndex));
		if (candidates.length == 0)
			continue;
		final expected = argumentContext(candidates[0][index]);
		if (expected.isFunction()) {
			if (expected.getFunctionArguments().filter(type -> type.hasUnknownComponent()).length > 0)
				continue;
		} else if (literalArity >= 0) {
			if (!concreteDestination(expected))
				continue;
		} else if (TypedCollectionExpectation.context(expected) == null
			&& (expected.hasUnknownComponent()
				|| (TyperContext.expectedEnumOwner(declarationIndex, expected) == null
					&& TyperContext.expectedEnumAbstract(declarationIndex, expected) == null))) {
			continue;
		}
		var agreed = true;
		for (types in candidates) {
			final comparable = argumentContext(types[index]);
			if (comparable.getSemanticKey() != expected.getSemanticKey())
				agreed = false;
		}
		if (agreed)
			contexts[index] = expected;
	}
	return contexts;
}
