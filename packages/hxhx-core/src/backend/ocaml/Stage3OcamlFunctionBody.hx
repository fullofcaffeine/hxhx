package backend.ocaml;

/** A native function region owns its return exception and exact result carrier. */
typedef FunctionStatements = {
	final statements:Array<HxStmt>;
	final carrier:String;
	final isVoid:Bool;
	final returns:Array<{statement:HxStmt, fact:TypedBackendReturnOccurrence}>;
}

/** Rendering callbacks keep native syntax here and the caller's lexical environment in its owner. */
typedef FunctionRenderInput = {
	final facts:TypedBackendLambdaOccurrence;
	final body:HxExpr;
	final names:Stage3OcamlLocalNames;
	final renderType:TyType->String;
	final renderStatements:(Array<HxStmt>, (HxStmt, String) -> String) -> String;

	/** Answers whether a typed result is an enum value this request stores as an `Obj.t` box. */
	final ?isEnumBox:TyType->Bool;

	/**
		Answers the OCaml carrier of a reference result (an Array, a program class
		instance, an anonymous structure or a function value), or null for any other
		type. The value keeps its own representation inside the `Obj.t` payload.
	**/
	final ?referenceCarrier:TyType->Null<String>;

	/**
		The exact typed type of a `for` iterable in this body, or null when it is unknown. Only an
		Array loop has a native adapter here (`HxBootArray.iter`); see `validate`.
	**/
	final ?iterableType:HxExpr->Null<TyType>;

	/**
		Validates each lowered `ArrayAppend` inside this block function (for example from an
		inlined `Array.map` or array comprehension, `haxe_ocaml-hoxig`). Absent means any
		`ArrayAppend` fails closed in `TypedControlStatements`.
	**/
	final ?onArrayAppend:HxExpr->Void;
}

/** Each closure owns a return exception; the nearest invocation catches its own exit. */
function render(input:FunctionRenderInput):String {
	final selected = plan(input.facts, input.body, input.isEnumBox, input.referenceCarrier, input.iterableType, input.onArrayAppend);
	if (input.names == null)
		throw "OCaml block function requires its local naming owner";
	final arguments = switch input.facts.expression {
		case ELambda(names, _): names;
		case _: throw "OCaml block function lost its lambda occurrence";
	};
	final parameters = input.facts.callableType.getFunctionParameters();
	if (arguments.length != parameters.length)
		throw "OCaml block function lost its parameter mapping";
	final renderedArguments = new Array<String>();
	for (index in 0...arguments.length) {
		final parameter = parameters[index];
		if (parameter.type.hasUnknownComponent() || parameter.isRest)
			throw "OCaml block function requires complete fixed required parameters";
		// An omitted argument arrives as the null sentinel, so an optional or
		// defaulted parameter needs a slot that can hold it. Int and Float use the
		// nullable carrier.
		if (parameter.isOptional)
			Stage3OcamlLocalCallOmissions.requireSentinelSlot(parameter, {isEnumBox: input.isEnumBox, referenceCarrier: input.referenceCarrier});
		final carrier = Stage3OcamlNullablePrimitive.destinationCarrier(parameter.type, parameter.isOptional) != null;
		renderedArguments.push("(" + input.names.targetName(arguments[index]) + " : " + (carrier ? "Obj.t" : input.renderType(parameter.type)) + ")");
	}
	final rendered = input.renderStatements(selected.statements, (statement, value) -> {
		for (entry in selected.returns)
			if (entry.statement == statement) {
				final fact = input.facts.requireReturn(entry.fact.expression);
				final converted = Stage3OcamlCallableConversion.returnValue(fact.type, input.facts.callableType.getFunctionReturn(), value, input.names);
				return "Obj.repr (" + converted + ")";
			}
		throw "OCaml block return is absent from its exact statement plan";
	});
	final payload = input.names.internalName("__hx_block_result");
	final fallthrough = selected.isVoid ? "()" : "failwith \"native function reached its end without returning\"";
	// Every caught payload comes from this exact region and has its checked return
	// representation. For Dynamic, Obj.repr/Obj.obj preserve the existing Obj.t value;
	// they must not reinterpret a Boolean tag or allocate a new identity wrapper.
	return "(let exception HxBlockReturn of Obj.t in fun "
		+ (renderedArguments.length == 0 ? "()" : renderedArguments.join(" "))
		+ " -> try (let _ = ("
		+ rendered
		+ ") in "
		+ fallthrough
		+ ") with HxBlockReturn "
		+ payload
		+ " -> (Obj.obj "
		+ payload
		+ " : "
		+ selected.carrier
		+ "))";
}

/**
	Admit shared block-function control only where native statements preserve it.
	Each return operation retains its checked operand type through statement
	adaptation. Conversion happens before its value enters the return exception.
	Outer typedef aliases on the return type are revealed before choosing the
	native OCaml carrier: `String` and `Null<String>` (including typedef aliases
	such as `typedef MaybeText = Null<String>`) both use OCaml `string` (with
	`(Obj.magic HxRuntime.hx_null : string)` for `null`), nullable `Int`/`Float`
	use the `Obj.t` carrier owned by `Stage3OcamlNullablePrimitive`, an enum
	result uses the `Obj.t` box that its generated constructors return
	(`isEnumBox` must answer from the request's registered enum declarations),
	and a reference result uses the carrier `referenceCarrier` selects for it.
 */
function plan(facts:TypedBackendLambdaOccurrence, body:HxExpr, ?isEnumBox:TyType->Bool, ?referenceCarrier:TyType->Null<String>,
		?iterableType:HxExpr->Null<TyType>, ?onArrayAppend:HxExpr->Void):FunctionStatements {
	if (facts == null)
		throw "OCaml block function requires its exact lambda facts";
	switch facts.expression {
		case ELambda(_, selected) if (selected == body):
		case _:
			throw "OCaml block function body is not its exact projected occurrence";
	}
	final result = facts.callableType.getFunctionReturn();
	final revealed = TyAliasExpansion.reveal(result);
	final carrier = switch revealed.getSemanticKey() {
		case "primitive:Int": "int";
		// A Haxe Float is an unboxed OCaml float. Obj.repr/Obj.obj keep the boxed
		// double unchanged, so the value leaves the return exception bit for bit.
		case "primitive:Float": "float";
		case "primitive:Bool": "bool";
		case "primitive:String": "string";
		case "primitive:Void": "unit";
		case "dynamic": "Obj.t";
		// `Null<String>` (and typedef aliases to it) uses the OCaml `string` carrier
		// with `(Obj.magic HxRuntime.hx_null : string)` for `null`, matching the rest
		// of the Stage3 OCaml backend (`Stage3OcamlValueConversion`, `EmitterStage`).
		case _ if (Stage3OcamlValueConversion.isNullableString(result)): "string";
		// Nullable Int and Float values already use the `Obj.t` sentinel/boxed carrier
		// owned by `Stage3OcamlNullablePrimitive` (and validated in `Stage3OcamlCallableConversion`).
		case _ if (Stage3OcamlNullablePrimitive.innerPrimitive(result) != null): "Obj.t";
		case _ if (Stage3OcamlLocalGenericCalls.isLocalGenericParameter(result)): "Obj.t";
		case _ if (isEnumBox != null && isEnumBox(result)): "Obj.t";
		case _ if (referenceCarrier != null && referenceCarrier(result) != null): referenceCarrier(result);
		case _: throw "OCaml block function requires a supported concrete return carrier: " + result.getDisplay();
	};
	for (type in facts.getReturnTypes())
		Stage3OcamlCallableConversion.validateReturn(type, result);
	final mapped:Array<{statement:HxStmt, fact:TypedBackendReturnOccurrence}> = [];
	final statements = TypedControlStatements.functionBody(body, null, onArrayAppend, (expression, statement) -> {
		mapped.push({statement: statement, fact: facts.requireReturn(expression)});
	});
	var returns = 0;
	for (statement in statements)
		returns += validate(statement, iterableType);
	if (returns != facts.getReturnTypes().length || returns != mapped.length)
		throw "OCaml block function lost its typed return operands";
	return {
		statements: statements,
		carrier: carrier,
		isVoid: revealed.isVoid(),
		returns: mapped
	};
}

/**
	Keep unsupported native statement paths from becoming silent placeholder success.
	A `for` over an Array uses the statement emitter's `HxBootArray.iter` loop, whose body raises
	this region's return exception and the loop's own break and continue signals, as a range loop
	does. Any other iterable has no validated adapter here.
**/
private function validate(statement:HxStmt, iterableType:Null<HxExpr->Null<TyType>>):Int {
	return switch statement {
		case SBlock(entries, _):
			var count = 0;
			for (entry in entries)
				count += validate(entry, iterableType);
			count;
		case SIf(_, yes, no, _): validate(yes, iterableType) + (no == null ? 0 : validate(no, iterableType));
		case SWhile(_, body, _) | SDoWhile(body, _, _): validate(body, iterableType);
		case SForIn(_, ERange(_, _), body, _): validate(body, iterableType);
		case SForIn(_, iterable, body, _) if (iterableType != null && isArray(iterableType(iterable))): validate(body, iterableType);
		case SSwitch(_, _, branches, _) | SGuardedSwitch(_, _, _, branches, _):
			var count = 0;
			for (branch in branches)
				count += validate(branch, iterableType);
			count;
		case STry(body, catches, _):
			var count = validate(body, iterableType);
			for (handler in catches)
				count += validate(handler.body, iterableType);
			count;
		case SThrow(_, _): 0;
		// The shared projection already checked that these target the nearest loop
		// in this function. Native loop handlers catch only their own control signal.
		case SBreak(_) | SContinue(_): 0;
		case SReturn(_, _) | SReturnVoid(_): 1;
		case SVar(_, _, _, _, _) | SExpr(_, _): 0;
		case _: throw "OCaml block function requires a validated adapter for this control form";
	};
}

/** An exact, non-null `Array<T>`: the only iterable `HxBootArray.iter` loops over. */
private function isArray(type:Null<TyType>):Bool {
	if (type == null || type.isNullable() || type.hasUnknownComponent())
		return false;
	final revealed = TyAliasExpansion.reveal(type);
	final identity = revealed.getNominalIdentity();
	return identity != null && identity.getCanonicalName() == "Array" && revealed.getTypeArguments().length == 1;
}
