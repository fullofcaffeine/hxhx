package backend.ocaml;

/**
	Convert exact scalar types at native value boundaries.

	Why
	- Haxe's `Dynamic` values travel as OCaml `Obj.t`, whereas concrete scalars use
	  native OCaml carriers (`int`, `bool`, `string`). Callbacks, block-function
	  returns, and `untyped` expressions cross these boundaries and must neither
	  corrupt runtime tags nor evaluate an operand twice.

	What
	- `String` and `Null<String>` (including typedef aliases such as
	  `typedef MaybeText = Null<String>`) share the OCaml `string` carrier, with
	  `(Obj.magic HxRuntime.hx_null : string)` representing `null`.
	- Converting between `String` and `Null<String>` is therefore a no-op; a `null`
	  literal targeting either is ascribed `: string` via `Obj.magic` while still
	  evaluating the operand once (preserving side effects in `{ log(); null; }`).
	- `Dynamic -> String` rejects `null` and non-string values with a typed runtime
	  error; `Dynamic -> Null<String>` preserves `HxRuntime.hx_null` as a null
	  `string` carrier and rejects non-null, non-string values with the same error.
	- Anonymous records (including nullable or aliased anonymous records) already
	  share the `Obj.t` carrier with `Dynamic`, so `Dynamic <-> anonymous record`
	  passes the rendered value through unchanged.
	- Boolean boxing remains distinct from integers (`HxRuntime.box_bool`), and
	  nullable `Int` and `Float` values use the `Obj.t` carrier owned by
	  `Stage3OcamlNullablePrimitive`. Unsupported conversions fail closed at emit time.
 */
/**
	True when `type` (after revealing any outer typedef aliases) is a nullable
	`String`, including aliases such as `typedef MaybeText = Null<String>`,
	`Null<Text>` (where `typedef Text = String`), and nested `Null<Null<String>>`.
	Nominal abstracts over `String` return `false`.
**/
function isNullableString(type:Null<TyType>):Bool {
	if (type == null)
		return false;
	final revealed = TyAliasExpansion.reveal(type);
	return revealed.isNullable() && TyAliasExpansion.revealNonNullable(revealed).getSemanticKey() == "primitive:String";
}

/**
	True when `type` (after revealing typedef aliases) is either `String` or
	`Null<String>`. Both share the native OCaml `string` carrier, using
	`(Obj.magic HxRuntime.hx_null : string)` for `null`.
**/
function isStringCarrier(type:Null<TyType>):Bool {
	if (type == null)
		return false;
	final revealed = TyAliasExpansion.reveal(type);
	return revealed.getSemanticKey() == "primitive:String" || isNullableString(revealed);
}

/** Convert one rendered value of exact type `actual` into the native carrier of `expected`. */
function convert(actual:TyType, expected:TyType, value:String, names:Null<Stage3OcamlLocalNames>):String {
	if (actual.getSemanticKey() == expected.getSemanticKey() || TyAliasEquivalence.equivalentTypes(actual, expected))
		return value;
	final nullableDestination = Stage3OcamlNullablePrimitive.innerPrimitive(expected);
	if (nullableDestination != null)
		return Stage3OcamlNullablePrimitive.store(actual, nullableDestination, value);
	final nullableSource = Stage3OcamlNullablePrimitive.innerPrimitive(actual);
	if (nullableSource != null)
		return Stage3OcamlNullablePrimitive.load(nullableSource, expected, value);
	final revealedActual = TyAliasExpansion.reveal(actual);
	final revealedExpected = TyAliasExpansion.reveal(expected);
	final source = revealedActual.getSemanticKey();
	final destination = revealedExpected.getSemanticKey();
	final sourceIsStringCarrier = isStringCarrier(revealedActual);
	final destinationIsStringCarrier = isStringCarrier(revealedExpected);
	// `String` and `Null<String>` share OCaml's `string` carrier (with `HxRuntime.hx_null`
	// cast to `string` for `null`), so converting between them is a no-op.
	if (sourceIsStringCarrier && destinationIsStringCarrier)
		return value;
	// A `null` literal (including an effectful block ending in `null`, such as `{ log(); null; }`)
	// may render as `Obj.t` or `'a`. Evaluate it once and ascribe `string` so callers expecting
	// OCaml `string` typecheck cleanly without dropping side effects.
	if (revealedActual.isNullLiteral() && destinationIsStringCarrier)
		return "(Obj.magic (" + value + ") : string)";
	if (revealedExpected.isDynamic()) {
		// Anonymous records share the Obj.t carrier with Dynamic in Stage3 OCaml.
		if (TyAliasExpansion.revealNonNullable(revealedActual).isAnonymous())
			return value;
		if (isNullableString(revealedActual))
			return dynamicValue(actual, value, "OCaml value input");
		return switch source {
			case "primitive:Bool" | "primitive:Int" | "primitive:String": dynamicValue(actual, value, "OCaml value input");
			case _: throw "unsupported OCaml value input carrier: " + source;
		};
	}
	if (revealedActual.isDynamic()) {
		if (TyAliasExpansion.revealNonNullable(revealedExpected).isAnonymous())
			return value;
		if (isNullableString(revealedExpected))
			return checkedExtraction(value, "String", "string", names, true);
		return switch destination {
			case "primitive:Bool": "HxDynamic.booleanValue (" + value + ")";
			case "primitive:Int": checkedExtraction(value, "Int", "int", names);
			case "primitive:String": checkedExtraction(value, "String", "string", names);
			case _: throw "unsupported OCaml value result carrier: " + destination;
		};
	}
	throw "unsupported OCaml value representation change: " + source + " to " + destination;
}

/**
	Pass one Stage3 value of the exact type `type` where the runtime expects
	`Obj.t`. A Bool needs the runtime Bool box, because a raw OCaml `true` has
	the same bits as the integer 1. Every other Stage3 carrier is already a
	valid `Obj.t` and only needs `Obj.repr`, which does not change its bits.
	`Null<Bool>` has no settled carrier yet, so `context` names the operation
	in the emit-time error.
 */
function dynamicValue(type:TyType, value:String, context:String):String {
	final revealed = TyAliasExpansion.reveal(type);
	if (TyAliasExpansion.revealNonNullable(revealed).getSemanticKey() == "primitive:Bool") {
		if (revealed.isNullable())
			throw context + " does not support a Null<Bool> value yet";
		return "HxRuntime.box_bool (" + value + ")";
	}
	return "Obj.repr (" + value + ")";
}

/**
	Evaluate `value` once and reject a foreign runtime category before reading native bits.
	When `allowNull` is true (used for `Dynamic -> Null<String>`), the `HxRuntime.hx_null`
	sentinel passes through as `(Obj.magic HxRuntime.hx_null : <carrier>)` instead of throwing.
**/
private function checkedExtraction(value:String, category:String, carrier:String, names:Null<Stage3OcamlLocalNames>, allowNull:Bool = false):String {
	if (allowNull && category != "String")
		throw "OCaml checkedExtraction null preservation is only defined for String";
	if (names == null)
		throw "OCaml Dynamic extraction requires its local-name owner";
	final local = names.internalName("__hx_callback_result");
	final check = category == "Int" ? "Obj.is_int " + local + " && not (HxRuntime.is_null " + local + ")" : "not (Obj.is_int "
		+ local
		+ ") && Obj.tag "
		+ local
		+ " = Obj.string_tag";
	final nullBranch = allowNull ? "if HxRuntime.is_null " + local + " then (Obj.magic HxRuntime.hx_null : " + carrier + ") else " : "";
	return "(let "
		+ local
		+ " = ("
		+ value
		+ ") in "
		+ nullBranch
		+ "if "
		+ check
		+ " then (Obj.obj "
		+ local
		+ " : "
		+ carrier
		+ ") else HxRuntime.hx_throw_typed (Obj.repr \"Invalid Dynamic value; expected "
		+ category
		+ "\") [\"String\"; \"Dynamic\"])";
}

/** Checking can be bypassed without erasing the storage required by the destination. */
function untypedValue(facts:Null<TypedBackendCastOccurrence>, value:String, names:Null<Stage3OcamlLocalNames>):String {
	if (facts == null || !facts.getExpression().match(EUntyped(_)))
		throw "OCaml untyped value requires its exact typed occurrence";
	// An unconstrained unchecked result requests no destination representation.
	// Its producer keeps the original carrier, as in an unchecked condition.
	if (facts.getTargetType().isUnknown())
		return value;
	return convert(facts.getSourceType(), facts.getTargetType(), value, names);
}
