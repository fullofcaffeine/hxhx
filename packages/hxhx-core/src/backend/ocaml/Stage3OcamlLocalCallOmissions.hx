package backend.ocaml;

/**
	Fill the omitted trailing optional arguments of a call through a local function.

	Why
	- A local function with `?x:Int` or `x:Int = 3` keeps every parameter in its
	  native OCaml signature. A Haxe call may leave such trailing arguments out,
	  but a native call must supply every parameter.

	What
	- Returns one null sentinel per omitted trailing parameter. The function entry
	  reads the sentinel as "absent" and applies the default, exactly as for a
	  call that passes `null`.

	How
	- The typed call gives the callee's checked function type. Each supplied
	  argument must align with the parameter at its own position. A call that
	  skipped an optional parameter by type, or that omits a required parameter,
	  stops emission instead of shifting arguments.
	- `localType` is the declared type of the local that names the callee. A
	  Dynamic local (such as a `load:Dynamic` parameter called as
	  `load("x", 2)`) has no declared parameter list, so the call applies its
	  arguments exactly as written and nothing is filled.
	- The typed tree records a checked call only when the callee's own type is a
	  function. A `Null<Int->Int>` local, which includes a `?g:Int->Int`
	  parameter, is called without such a record, so its declared type supplies
	  the parameter list. Any other callee type stops emission.
 */
function omitted(localType:Null<TyType>, call:Null<TypedExpr>, supplied:Array<Null<TypedBackendCallArgument>>, slots:SentinelSlots):Array<String> {
	if (localType != null && TyAliasExpansion.revealNonNullable(TyAliasExpansion.reveal(localType)).isDynamic())
		return [];
	final typedCallee = call == null
		|| call.getTag() != Call
		|| call.getExpressions().length == 0 ? null : call.getExpressions()[0].getType();
	if (typedCallee == null && localType == null)
		throw "OCaml local function call requires its exact typed call";
	// Supplied arguments are only inspected when some parameter is omitted.
	final calleeType = TyAliasExpansion.revealNonNullable(TyAliasExpansion.reveal(typedCallee != null ? typedCallee : localType));
	if (!calleeType.isFunction())
		throw "OCaml local function call requires a function-typed callee";
	final parameters = calleeType.getFunctionParameters();
	if (supplied.length == parameters.length)
		return [];
	if (supplied.length > parameters.length)
		throw "OCaml local function call supplies more arguments than its parameters";
	for (index in 0...supplied.length) {
		final argument = supplied[index];
		if (argument == null || argument.expectedType == null)
			throw "OCaml local function call requires typed arguments when it omits parameters";
		if (argument.expectedType.getSemanticKey() != parameters[index].type.getSemanticKey()
			|| argument.expectedIsOptional != parameters[index].isOptional)
			throw "OCaml local function call that skips an optional parameter is not supported";
	}
	final sentinels = new Array<String>();
	for (index in supplied.length...parameters.length) {
		final parameter = parameters[index];
		if (parameter.isRest || !parameter.isOptional)
			throw "OCaml local function call omits a required parameter";
		requireSentinelSlot(parameter, slots);
		sentinels.push("(Obj.magic HxRuntime.hx_null)");
	}
	return sentinels;
}

/** Request facts that say which native slots are pointers. */
typedef SentinelSlots = {
	/** Answers whether a type is an enum value stored as an `Obj.t` box. */
	final isEnumBox:TyType->Bool;

	/** Answers a carrier for an Array, program class instance, anonymous structure or function value, else null. */
	final referenceCarrier:TyType->Null<String>;
}

/**
	True when the native slot of an optional or defaulted parameter can hold the
	null sentinel. Int and Float use the nullable carrier. String, Dynamic, enum
	boxes and references are pointers, so null is a valid value there. A Bool is
	an unboxed OCaml `bool` and an abstract uses its backing value, so neither
	can tell null apart from a real value.
 */
function acceptsSentinel(parameter:TyFunctionParameter, slots:SentinelSlots):Bool {
	if (Stage3OcamlNullablePrimitive.destinationCarrier(parameter.type, parameter.isOptional) != null)
		return true;
	final value = TyAliasExpansion.revealNonNullable(TyAliasExpansion.reveal(parameter.type));
	if (value.isDynamic() || value.getSemanticKey() == "primitive:String" || Stage3OcamlReferenceCarrier.isOpaqueCoreReference(value))
		return true;
	if (slots == null)
		return false;
	return (slots.isEnumBox != null && slots.isEnumBox(value))
		|| (slots.referenceCarrier != null && slots.referenceCarrier(value) != null);
}

/** Stop emission for an optional or defaulted parameter whose slot cannot hold null. */
function requireSentinelSlot(parameter:TyFunctionParameter, slots:SentinelSlots):Void {
	if (!acceptsSentinel(parameter, slots))
		throw "OCaml local function optional parameter has no native null slot: " + parameter.type.getDisplay();
}
