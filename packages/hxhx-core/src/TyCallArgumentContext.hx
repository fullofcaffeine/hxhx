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
function shared(signatures:Array<TyFunSig>, arity:Int, ?methodParameters:Array<Array<TyTypeParameterId>>, ?declarationIndex:TyperIndex):Array<Null<TyType>> {
	if (methodParameters != null && methodParameters.length != signatures.length)
		throw "call context requires method binders for each signature";
	final positional = sharedPositionalCount(signatures, arity);
	if (positional == 0)
		return [for (_ in 0...arity) null];
	final arguments = substitutedArguments(signatures, methodParameters);
	final contexts = agreed([for (types in arguments) types.slice(0, positional)], positional, declarationIndex);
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
	if (signatures.length == 0 || slot < 0 || slot >= sharedPositionalCount(signatures, arity))
		return null;
	if (methodParameters != null && methodParameters.length != signatures.length)
		throw "call context requires method binders for each signature";
	final isClosureLiteral = switch (unwrapParenthesized(argument)) {
		case ELambda(_, _, _) | ESourceFunction(_, _, _, _): true;
		case _: false;
	};
	var agreedExpected:Null<TyType> = null;
	for (candidateIndex in 0...signatures.length) {
		final signature = signatures[candidateIndex];
		final params = methodParameters == null ? [] : methodParameters[candidateIndex];
		final bindings = new haxe.ds.StringMap<TyType>();
		if (params.length > 0 && slot > 0) {
			final inferred = TyMethodGenericBinding.bindings(signature, prefixTypes, slot, params, declarationIndex);
			if (inferred == null)
				return null;
			for (parameter in params) {
				final key = parameter.getCanonicalKey();
				final bound = inferred.get(key);
				bindings.set(key, bound == null ? TyType.unknown() : bound);
			}
		} else {
			for (parameter in params)
				bindings.set(parameter.getCanonicalKey(), TyType.unknown());
		}
		final raw = TyTypeSubstitution.apply(signature.getArgs()[slot], bindings);
		final expected = argumentContext(raw);
		final admissible = if (expected.isFunction()) {
			isClosureLiteral
			&& expected.getFunctionArguments().filter(type -> !type.hasUnknownComponent()).length > 0;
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
	if (signature.getArgRest().indexOf(true) >= 0 || parameters.length < arity)
		return 0;
	if (parameters.length == arity)
		return arity;
	// An omitted required parameter makes the call invalid: it gets no early context.
	for (index in arity...parameters.length)
		if (optional[index] != true)
			return 0;
	var count = 0;
	while (count < arity && optional[count] != true)
		count++;
	return count;
}

/** A known function value supplies its existing parameter row; omission and rest selection stay with call alignment. */
function functionValue(signature:TyCallableSignature, arity:Int, declarationIndex:TyperIndex):Array<Null<TyType>> {
	final parameters = signature.getParameters();
	if (parameters.length != arity || parameters.filter(parameter -> parameter.isRest).length > 0)
		return [for (_ in 0...arity) null];
	return agreed([parameters.map(parameter -> parameter.type)], arity, declarationIndex);
}

/**
	A function literal is non-null even when its parameter also accepts null.
	Use the inner signature to type the body, including an arrow that always
	throws. Argument selection still checks the original nullable parameter.
**/
private function argumentContext(parameter:TyType):TyType {
	final callback = parameter.unwrapNull();
	if (!callback.isFunction())
		return parameter;
	return callback.getFunctionReturn().hasUnknownComponent() ? callback.withFunctionTypes(callback.getFunctionArguments(), TyType.unknown()) : callback;
}

/** Share the same admission and equality rules after each callable owner supplies its own binder view. */
private function agreed(arguments:Array<Array<TyType>>, arity:Int, declarationIndex:TyperIndex):Array<Null<TyType>> {
	final contexts:Array<Null<TyType>> = [for (_ in 0...arity) null];
	if (arguments.length == 0)
		return contexts;
	for (index in 0...arity) {
		final expected = argumentContext(arguments[0][index]);
		if (expected.isFunction()) {
			if (expected.getFunctionArguments().filter(type -> type.hasUnknownComponent()).length > 0)
				continue;
		} else if (TypedCollectionExpectation.context(expected) == null
			&& (expected.hasUnknownComponent()
				|| (TyperContext.expectedEnumOwner(declarationIndex, expected) == null
					&& TyperContext.expectedEnumAbstract(declarationIndex, expected) == null))) {
			continue;
		}
		var agreed = true;
		for (types in arguments) {
			final comparable = argumentContext(types[index]);
			if (comparable.getSemanticKey() != expected.getSemanticKey())
				agreed = false;
		}
		if (agreed)
			contexts[index] = expected;
	}
	return contexts;
}
