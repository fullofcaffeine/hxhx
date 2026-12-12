package backend.ocaml;

import backend.ocaml.Stage3OcamlValueConversion.convert;

/**
	Adapt a checked Haxe callback assignment across OCaml's concrete/Dynamic ABI.
	The source closure keeps its own parameter types. The wrapper boxes incoming
	values and unwraps its result according to the exact destination callable.
	Dynamic-to-concrete extraction checks the runtime category before Obj.obj.
	These checks protect the native representation; shared assignment checking
	still owns whether the callable types are compatible.
 */
function adapt(argument:TypedBackendCallArgument, value:String, names:Stage3OcamlLocalNames):Null<String> {
	if (argument == null || argument.expectedType == null)
		return null;
	return adaptTypes(argument.type, argument.expectedType, value, names);
}

/**
	Adapt a function expression of `actualType` to `expectedType`, revealing typedef aliases and
	skipping recursive-typedef representations already proved identical by `TyAliasEquivalence`.
**/
function adaptTypes(actualType:TyType, expectedType:TyType, value:String, names:Null<Stage3OcamlLocalNames>):Null<String> {
	if (actualType == null || expectedType == null)
		return null;
	final actual = TyAliasExpansion.reveal(actualType);
	final expected = TyAliasExpansion.reveal(expectedType);
	if (!actual.isFunction()
		|| !expected.isFunction()
		|| actual.getSemanticKey() == expected.getSemanticKey()
		|| TyAliasEquivalence.equivalentTypes(actual, expected))
		return null;
	if (actual.hasUnknownComponent()
		|| expected.hasUnknownComponent()
		|| TyAssignmentCompatibility.classify(revealSignature(expected), revealSignature(actual), Unchecked) != Compatible)
		throw "OCaml callable conversion requires complete compatible signatures";
	final source = actual.getFunctionParameters();
	final target = expected.getFunctionParameters();
	if (source.length != target.length || names == null)
		throw "OCaml callable conversion requires exact arity and local ownership";
	for (index in 0...source.length)
		if (source[index].isRest || target[index].isRest || source[index].isOptional || target[index].isOptional)
			throw "OCaml callable conversion needs an optional/rest storage plan";
	final closure = names.internalName("__hx_callable");
	// internalName avoids authored locals; each parameter also needs its own base.
	final parameters = [
		for (index in 0...source.length)
			names.internalName("__hx_callback_arg_" + index)
	];
	final arguments = [
		for (index in 0...source.length)
			convert(target[index].type, source[index].type, parameters[index], names)
	];
	final called = closure + (arguments.length == 0 ? " ()" : " " + arguments.map(argument -> "(" + argument + ")").join(" "));
	final returned = TyAliasExpansion.reveal(expected.getFunctionReturn()).isVoid() ? "ignore ("
		+ called
		+ ")" : convert(actual.getFunctionReturn(), expected.getFunctionReturn(), called, names);
	return "(let "
		+ closure
		+ " = ("
		+ value
		+ ") in fun "
		+ (parameters.length == 0 ? "()" : parameters.join(" "))
		+ " -> "
		+ returned
		+ ")";
}

/** Convert an expression body's value at its exact callable return boundary. */
function lambdaResult(facts:TypedBackendLambdaOccurrence, value:String, names:Stage3OcamlLocalNames):String {
	if (facts == null || facts.bodyType.isNoNormalCompletion())
		return value;
	final expected = facts.callableType.getFunctionReturn();
	return returnValue(facts.bodyType, expected, value, names);
}

/**
	Both expression bodies and exact block returns use the same checked conversion.
	A type and its alias-equivalent form (a recursive typedef unfolded to another depth, such as
	`haxe.macro.Type.ClassField` inside its own `overloads`) are one storage type: no conversion.
**/
function returnValue(actual:TyType, expected:TyType, value:String, names:Stage3OcamlLocalNames):String {
	if (actual.getSemanticKey() == expected.getSemanticKey() || TyAliasEquivalence.equivalentTypes(actual, expected))
		return value;
	if (TyAliasExpansion.reveal(expected).isVoid())
		return "ignore (" + value + ")";
	validateReturn(actual, expected);
	// Haxe widens an Int result to a declared Float result (`return 1;`).
	if (Stage3OcamlNumericWidening.needsPromotion(actual, expected))
		return Stage3OcamlNumericWidening.promote(value);
	return convert(actual, expected, value, names);
}

/**
	Reject unsupported carriers before the native statement adapter admits a function.

	Why
	- A block-bodied closure or expression lambda must only emit return conversions
	  whose runtime representation change is explicitly implemented by
	  `Stage3OcamlValueConversion`, `Stage3OcamlNullablePrimitive`, or
	  `Stage3OcamlNumericWidening`.

	What
	- Admits exact or alias-equivalent types, `Void`, `Int -> Float` widening,
	  nullable `Int`/`Float` carriers, `String`/`Null<String>` (including typedef
	  aliases and `null` literals targeting either), `Dynamic` <-> anonymous
	  records (which share Stage3 OCaml's `Obj.t` carrier), and `Dynamic` <->
	  `Bool`/`Int`/`String`/`Null<String>` boundaries. Rejects everything else
	  fail-closed before OCaml emission.
**/
function validateReturn(actual:TyType, expected:TyType):Void {
	if (actual.hasUnknownComponent() || expected.hasUnknownComponent())
		throw "OCaml lambda return conversion requires complete types";
	if (actual.getSemanticKey() == expected.getSemanticKey()
		|| TyAliasExpansion.reveal(expected).isVoid()
		|| Stage3OcamlNumericWidening.needsPromotion(actual, expected)
		|| TyAliasEquivalence.equivalentTypes(actual, expected))
		return;
	final revealedActual = revealShallow(actual);
	final revealedExpected = revealShallow(expected);
	if (TyAssignmentCompatibility.classify(revealedExpected, revealedActual, Unchecked) != Compatible)
		throw "OCaml lambda body does not satisfy its return contract";
	// Nullable Int and Float carriers convert through Stage3OcamlNullablePrimitive,
	// which rejects every pair it does not own.
	if (Stage3OcamlNullablePrimitive.innerPrimitive(actual) != null || Stage3OcamlNullablePrimitive.innerPrimitive(expected) != null)
		return;
	// String, Null<String>, and null literals targeting either share OCaml's `string`
	// carrier (with `(Obj.magic HxRuntime.hx_null : string)` for `null`).
	if (Stage3OcamlValueConversion.isStringCarrier(revealedExpected)
		&& (Stage3OcamlValueConversion.isStringCarrier(revealedActual) || revealedActual.isNullLiteral()))
		return;
	final scalar = revealedActual.isDynamic() ? revealedExpected : revealedActual;
	// Anonymous records share the Obj.t carrier with Dynamic in Stage3 OCaml.
	if ((revealedActual.isDynamic() || revealedExpected.isDynamic()) && TyAliasExpansion.revealNonNullable(scalar).isAnonymous())
		return;
	if (!(revealedActual.isDynamic() || revealedExpected.isDynamic())
		|| (!["primitive:Bool", "primitive:Int", "primitive:String"].contains(scalar.getSemanticKey())
			&& !Stage3OcamlValueConversion.isNullableString(scalar)))
		throw "unsupported OCaml block return representation conversion: " + actual.getDisplay() + " to " + expected.getDisplay();
}

/**
	Reveal one typedef layer on a type (and inside `Null<...>` wrappers) without unfolding
	recursive child structures, so `TyAssignmentCompatibility.classify` recognizes aliases
	such as `typedef MaybeText = Null<String>` and `Null<Text>`.
**/
private function revealShallow(type:TyType):TyType {
	final revealed = TyAliasExpansion.reveal(type);
	if (!revealed.isNullable())
		return revealed;
	return TyType.nullable(TyAliasExpansion.revealNonNullable(revealed));
}

/** Apply `revealShallow` to each parameter and the return type of a function signature. */
private function revealSignature(fn:TyType):TyType {
	return fn.withFunctionTypes([
		for (parameter in fn.getFunctionParameters())
			revealShallow(parameter.type)
	], revealShallow(fn.getFunctionReturn()));
}
