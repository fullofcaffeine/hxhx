package backend.ocaml;

/**
	Target-owned representation and conversion helpers for function-typed enum payloads.

	Why
	- An enum variant stores every payload slot that can carry an arbitrary Haxe value (including
	  `Null<...>` and closures) as an `Obj.t` word. For example, `haxe.macro.Type.TLazy(f:Void->Type)`
	  stores its closure in an `Obj.t` slot.
	- When constructing such a variant, a callable argument may need signature adaptation (such as
	  discarding an extra return value into `Void` or boxing a `Bool` return into `Dynamic`) before
	  boxing via `Obj.repr`.
	- When extracting such a payload in a pattern binding (`case TLazy(f):` or `case Fn(f) if (...):`),
	  leaving `f` at bare `Obj.magic raw` would give `f` an unconstrained type variable and fail
	  OCaml typechecking or miscompile local calls; restoring the exact OCaml arrow type makes
	  subsequent calls apply `f` with the right arity and carriers.

	What
	- `unsupportedOptionalParameter`: checks that every optional parameter in a function payload can
	  hold the `HxRuntime.hx_null` sentinel (using `Stage3OcamlLocalCallOmissions.acceptsSentinel`),
	  so unsupported shapes such as `(?Bool)->Void` fail explicitly at construction or binding sites.
	- `adaptArgument`: adapts compatible function signatures across callable ABIs while preserving
	  `null` sentinels on nullable/optional function values before boxing with `Obj.repr`.
	- `ocamlArrowType`: formats the concrete OCaml arrow type (`int`, `float`, `bool`, `string`,
	  `unit`, `Obj.t`, `_ HxBootArray.t`, nested parenthesized arrows, or `renderType` fallback).
	- `bindingExpression`: produces the OCaml binding expression for any pattern-bound value,
	  unboxing `Bool` payloads, casting function payloads to their arrow type, and using `Obj.magic`
	  for remaining erased slots.
**/
/**
	Returns an explicit diagnostic if any optional parameter inside `signature` has no native null
	sentinel carrier (for example `(?b:Bool) -> Void`), or `null` when every optional parameter is
	safe to call with `HxRuntime.hx_null`.
**/
function unsupportedOptionalParameter(signature:TyType, isEnumBox:TyType->Bool, referenceCarrier:TyType->Null<String>):Null<String> {
	if (signature == null)
		return null;
	final slots:Stage3OcamlLocalCallOmissions.SentinelSlots = {
		isEnumBox: isEnumBox,
		referenceCarrier: referenceCarrier
	};
	for (parameter in signature.getFunctionParameters()) {
		if (parameter.isOptional && !Stage3OcamlLocalCallOmissions.acceptsSentinel(parameter, slots))
			return "OCaml enum function optional parameter has no native null slot: " + parameter.type.getDisplay();
	}
	return null;
}

/**
	Converts a constructor operand of type `actualType` to the closure expected by `expectedFn`,
	preserving `null` when the source expression has a nullable function type, then boxes the result
	into `Obj.t` for enum variant storage.
**/
function adaptArgument(expectedFn:TyType, actualType:TyType, rendered:String, names:Null<Stage3OcamlLocalNames>, ?runtimeEnumName:TyType->Null<String>,
		?renderType:TyType->String):String {
	if (actualType == null || TyAliasExpansion.reveal(actualType).isDynamic())
		return "Obj.repr (" + rendered + ")";
	final revealedActual = TyAliasExpansion.revealNonNullable(actualType);
	if (!revealedActual.isFunction())
		return "Obj.repr (" + rendered + ")";
	final actualArrow = ocamlArrowType(revealedActual, runtimeEnumName, renderType);
	if (TyAliasExpansion.reveal(actualType).isNullable()) {
		if (names == null)
			throw "OCaml callable enum argument requires its exact local naming owner";
		final bound = names.internalName("__hx_enum_fn");
		// Cast non-null values to their exact OCaml arrow type so null-initialized locals
		// (`Obj.magic HxRuntime.hx_null`, which carry a weak type variable) cannot trigger
		// OCaml Warning 20 or fail application when `Obj.repr` was used at storage boundaries.
		final coerced = "(Obj.magic " + bound + " : " + actualArrow + ")";
		final adapted = Stage3OcamlCallableConversion.adaptTypes(revealedActual, expectedFn, coerced, names);
		if (adapted == null)
			return "Obj.repr (" + rendered + ")";
		return "(let "
			+ bound
			+ " = (Obj.repr ("
			+ rendered
			+ ")) in if HxRuntime.is_null "
			+ bound
			+ " then "
			+ bound
			+ " else Obj.repr ("
			+ adapted
			+ "))";
	}
	final coerced = "(Obj.magic (" + rendered + ") : " + actualArrow + ")";
	final adapted = Stage3OcamlCallableConversion.adaptTypes(revealedActual, expectedFn, coerced, names);
	return "Obj.repr (" + (adapted == null ? rendered : adapted) + ")";
}

/**
	Formats the concrete OCaml arrow type for a function signature `signature` so extracted closure
	bindings have known parameter carriers, arity, and result type instead of an unconstrained `'a`.
**/
function ocamlArrowType(signature:TyType, runtimeEnumName:Null<TyType->Null<String>>, renderType:Null<TyType->String>):String {
	final revealedSig = signature == null ? null : TyAliasExpansion.revealNonNullable(signature);
	if (revealedSig == null || !revealedSig.isFunction())
		return renderType == null ? "_" : renderType(signature);
	final parameters = revealedSig.getFunctionParameters();
	final parts = new Array<String>();
	if (parameters.length == 0) {
		parts.push("unit");
	} else {
		for (parameter in parameters)
			parts.push(arrowComponentType(parameter.type, parameter.isOptional, runtimeEnumName, renderType, true));
	}
	final result = revealedSig.getFunctionReturn();
	parts.push(result == null ? "Obj.t" : arrowComponentType(result, false, runtimeEnumName, renderType, true));
	return parts.join(" -> ");
}

/**
	Renders the OCaml binding expression for a pattern-bound variable `captureValue` of Haxe type `type`.
	Unboxes `Bool` payloads, fixes `Null<Int>`/`Null<Float>` nullable-primitive bindings to `Obj.t`,
	fixes `Float` bindings to `float`, casts function values to their OCaml arrow type, and uses
	`Obj.magic` for remaining erased slots.
**/
function bindingExpression(type:TyType, captureValue:String, runtimeEnumName:Null<TyType->Null<String>>, renderType:Null<TyType->String>):String {
	final direct = TyAliasExpansion.reveal(type);
	if (direct.getSemanticKey() == "primitive:Bool")
		return "HxRuntime.unbox_bool_or_obj (Obj.repr (" + captureValue + "))";
	if (Stage3OcamlNullablePrimitive.innerPrimitive(direct) != null)
		return "(Obj.magic (" + captureValue + ") : Obj.t)";
	if (direct.getSemanticKey() == "primitive:Float")
		return "(Obj.magic (" + captureValue + ") : float)";
	final revealed = TyAliasExpansion.revealNonNullable(type);
	if (revealed.isFunction())
		return "(Obj.magic (" + captureValue + ") : " + ocamlArrowType(revealed, runtimeEnumName, renderType) + ")";
	return "Obj.magic (" + captureValue + ")";
}

private function arrowComponentType(type:TyType, isOptionalParameter:Bool, runtimeEnumName:Null<TyType->Null<String>>, renderType:Null<TyType->String>,
		wrapArrow:Bool):String {
	if (isOptionalParameter && Stage3OcamlNullablePrimitive.destinationCarrier(type, true) != null)
		return "Obj.t";
	final revealed = TyAliasExpansion.reveal(type);
	if (revealed.isVoid())
		return "unit";
	if (Stage3OcamlNullablePrimitive.innerPrimitive(revealed) != null)
		return "Obj.t";
	if (revealed.isFunction()) {
		final arrow = ocamlArrowType(revealed, runtimeEnumName, renderType);
		return wrapArrow ? "(" + arrow + ")" : arrow;
	}
	if (revealed.isDynamic() || OcamlDynamicOperatorLowering.carrierType(revealed) != null || revealed.isAnonymous())
		return "Obj.t";
	final nonNull = TyAliasExpansion.revealNonNullable(type);
	if (nonNull.isFunction()) {
		final arrow = ocamlArrowType(nonNull, runtimeEnumName, renderType);
		return wrapArrow ? "(" + arrow + ")" : arrow;
	}
	if (nonNull.isDynamic()
		|| OcamlDynamicOperatorLowering.carrierType(nonNull) != null
		|| nonNull.isAnonymous()
		|| TyFunctionConstraint.isFunctionConstraint(nonNull))
		return "Obj.t";
	if (runtimeEnumName != null && runtimeEnumName(nonNull) != null)
		return "Obj.t";
	final nominal = nonNull.getNominalIdentity();
	if (nominal != null) {
		final canonical = nominal.getCanonicalName();
		if (canonical == "Array" && nonNull.getTypeArguments().length == 1)
			return "_ HxBootArray.t";
		if ((canonical == "Class" || canonical == "Enum") && nonNull.getTypeArguments().length == 1)
			return "Obj.t";
		if (canonical == "haxe.macro.Expr.Position" && nonNull.getTypeArguments().length == 0)
			return "Obj.t";
	}
	switch nonNull.getSemanticKey() {
		case "primitive:Int":
			return "int";
		case "primitive:Float":
			return "float";
		case "primitive:Bool":
			if (!revealed.isNullable())
				return "bool";
		case "primitive:String":
			return "string";
		case _:
	}
	return renderType == null ? "_" : renderType(revealed);
}
