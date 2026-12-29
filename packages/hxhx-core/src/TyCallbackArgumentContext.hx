import TyCallAlignment.TyCallAlignmentResult;
import TyCallAlignment.TyCallOperandKind;

/**
	A checked source function can retain an unconstrained, omitted input without
	making arbitrary Unknown values assignable. Both callable shapes must match;
	only whole input slots with no written annotation may remain unknown.
 */
private function sourceOmittedInputsMatch(expression:HxExpr, expected:TyType, actual:TyType):Bool {
	if (!expected.isFunction() || !actual.isFunction())
		return false;
	final expectedInputs = expected.getFunctionArguments();
	final inputs = actual.getFunctionArguments();
	if (expectedInputs.length != inputs.length)
		return false;
	final expectedReturn = expected.getFunctionReturn();
	final actualReturn = actual.getFunctionReturn();
	if (expectedReturn == null || actualReturn == null || actualReturn.hasUnknownComponent())
		return false;
	if (expectedReturn.isDynamic() && actualReturn.isVoid())
		return false;
	if (!expectedReturn.isDynamic() && !expectedReturn.isVoid() && expectedReturn.getSemanticKey() != actualReturn.getSemanticKey())
		return false;
	final source = switch expression {
		case EParenthesized(inner, _) | EPrivateAccess(inner, _): return sourceOmittedInputsMatch(inner, expected, actual);
		case ESourceFunction(facts, _, _, _): facts;
		case _: null;
	};
	if (source == null)
		return false;
	final parameters = source.getSignature().getParameters();
	if (parameters.length != inputs.length)
		return false;
	var found = false;
	for (index in 0...inputs.length) {
		if (inputs[index].isUnknown()) {
			final hint = parameters[index].typeHint;
			if (parameters[index].isRest || (hint != null && StringTools.trim(hint).length > 0))
				return false;
			if (!expectedInputs[index].isUnknown() && !expectedInputs[index].isDynamic())
				return false;
			found = true;
		} else if (inputs[index].hasUnknownComponent() || expectedInputs[index].getSemanticKey() != inputs[index].getSemanticKey())
			return false;
	}
	return found;
}

/** Query source-aware assignment without changing inference or emitting conversions. */
private function compatible(index:TyperIndex, expression:HxExpr, expected:TyType, actual:TyType, spread:Bool,
		allowStaticClass:Bool = false):TyCallArgumentCompatibility {
	if (spread)
		return TyAssignmentCompatibility.classifyRestSpread(expected, actual);
	if (!TyStructuralArgument.literalFits(expression, expected))
		return Incompatible;
	// A function value, even one with omitted inputs, satisfies haxe.Constraints.Function.
	if (TyFunctionConstraint.accepts(expected.unwrapNull(), actual))
		return Compatible;
	final structural = TyStructuralArgument.compatibility(index, expected, actual);
	if (structural == Compatible)
		return Compatible;
	if (allowStaticClass && index != null && TyAliasExpansion.revealNonNullable(expected).isAnonymous()) {
		final actualRevealed = TyAliasExpansion.revealNonNullable(actual);
		final actualId = actualRevealed.getNominalIdentity();
		final actualArgs = actualRevealed.getTypeArguments();
		if (actualId != null && actualId.getCanonicalName() == "Class" && actualArgs.length == 1) {
			final classId = actualArgs[0].unwrapNull().getNominalIdentity();
			final classOwner = classId == null ? null : index.getByFullName(classId.getCanonicalName());
			if (TyStructuralConstraint.staticClassSatisfies(index, classOwner, expected))
				return Compatible;
		}
	}
	if (structural != null)
		return structural;
	final basic = TyAssignmentCompatibility.classify(expected, actual, Unchecked);
	if (basic == Unknown && sourceOmittedInputsMatch(expression, expected, actual))
		return Compatible;
	// Anonymous type arguments assign structurally when exact equality fails, as Haxe 4.3.7's
	// unify_with_variance does (an Array of `{name:String}` literals is an `Array<FunctionArg>`),
	// and representation-preserving abstract elements (including `from Dynamic`) also assign.
	if (basic != Compatible
		&& (TyStructuralConstraint.assignsNominalArguments(index, expected, actual)
			|| TyValueCompatibility.convertsApplied(index, expected, actual)))
		return Compatible;
	if (basic != Unknown || expected.hasUnknownComponent() || actual.hasUnknownComponent())
		return basic;
	// Selection can prove a caller's declared bound without erasing its type
	// parameter. Publication must retain that proof for the original operand.
	if (index != null
		&& actual.unwrapNull().isTypeParameter()
		&& TyCallerConstraintProof.accepts(expected, actual, index.getParameterBounds,
			(target, bound) -> compatible(index, expression, target, bound, false) == Compatible))
		return Compatible;
	if (TyEnumValueCompatibility.accepts(index, expected, actual))
		return Compatible;
	final target = expected.unwrapNull();
	// A declared enum cannot fill a primitive slot. Proving the mismatch lets
	// alignment skip an optional parameter without guessing for unknown types.
	if (target.isPrimitive() && TyEnumValueCompatibility.isConcreteEnum(index, actual.unwrapNull()))
		return Incompatible;
	final revealedTarget = TyAliasExpansion.revealNonNullable(target);
	final identity = revealedTarget.getNominalIdentity();
	final revealedActual = TyAliasExpansion.revealNonNullable(actual);
	final ancestor = identity == null ? null : TyNominalAncestor.view(index, revealedActual, identity);
	if (ancestor != null
		&& (ancestor.getSemanticKey() == revealedTarget.getSemanticKey()
			|| TyAssignmentCompatibility.classify(revealedTarget, ancestor, Unchecked) == Compatible
			|| TyStructuralConstraint.assignsNominalArguments(index, revealedTarget, ancestor)))
		return Compatible;
	// A declared abstract header or executable `@:from`/`@:to` conversion method can
	// admit this argument; TypedBodyBuilder materializes executable conversions at the
	// call site and re-validates the retained slots on the converted operand types.
	final conversion = TyImplicitConversionPlan.select(index, revealedTarget, revealedActual);
	if (conversion != null && conversion.canConvertAbstractValue())
		return Compatible;
	return TyAbstractMethodConversion.select(index, expected, actual) != null ? Compatible : Unknown;
}

/** Check a selected signature without publishing a binding or changing the source operands. */
function align(signature:TyCallableSignature, arguments:Array<HxExpr>, types:Array<TyType>, index:TyperIndex,
		?isStaticClass:(Int) -> Bool):TyCallAlignmentResult {
	if (arguments.length != types.length)
		throw "call alignment requires one type per operand";
	final kinds:Array<TyCallOperandKind> = [
		for (argument in arguments)
			argument.match(ECall(EIdent("__hxhx_spread"), [_])) ? Spread : Value
	];
	final parameters = signature.getParameters();
	return TyCallAlignment.align(parameters, kinds,
		(source, parameter,
				spread) -> compatible(index, arguments[source], parameters[parameter].type, types[source],
				spread, isStaticClass != null && isStaticClass(source)));
}

/** Freeze a captured call only after its shared variables have their final types. */
function publish(signature:TyCallableSignature, arguments:Array<HxExpr>, types:Array<TyType>, index:TyperIndex,
		?isStaticClass:(Int) -> Bool):TyCallArgumentBinding {
	final kinds:Array<TyCallOperandKind> = [
		for (argument in arguments)
			argument.match(ECall(EIdent("__hxhx_spread"), [_])) ? Spread : Value
	];
	return switch align(signature, arguments, types, index, isStaticClass) {
		case Aligned(slots): new TyCallArgumentBinding(signature, types, kinds, slots, Unchecked);
		case Rejected(failure): throw "cannot publish captured callback arguments: " + TyCallValidation.describeFailure(failure, signature, types, kinds);
	};
}

/** Validate converted operands against the already selected slots; conversions must never reselect an optional parameter. */
function publishSelected(signature:TyCallableSignature, arguments:Array<HxExpr>, types:Array<TyType>, index:TyperIndex, order:TyMethodArgumentOrder,
		?isStaticClass:(Int) -> Bool):TyCallArgumentBinding {
	return publishSlots(signature, arguments, types, index, order.getSlots(), isStaticClass);
}

/** Final callback publication checks retained slots after inference, without selecting a different optional argument. */
function publishSlots(signature:TyCallableSignature, arguments:Array<HxExpr>, types:Array<TyType>, index:TyperIndex, slots:Array<TyCallArgumentSlot>,
		?isStaticClass:(Int) -> Bool):TyCallArgumentBinding {
	if (arguments.length != types.length)
		throw "selected call requires one final type per source operand";
	final parameters = signature.getParameters();
	if (slots.length != parameters.length)
		throw "selected call order differs from its final signature";
	final kinds:Array<TyCallOperandKind> = [
		for (argument in arguments)
			argument.match(ECall(EIdent("__hxhx_spread"), [_])) ? Spread : Value
	];
	var next = 0;
	function check(source:Int, parameter:Int, spread:Bool):Void {
		if (source != next || source >= types.length || (kinds[source] == Spread) != spread)
			throw "selected call changed source order or spread shape";
		next++;
		if (compatible(index, arguments[source], parameters[parameter].type, types[source],
			spread, isStaticClass != null && isStaticClass(source)) != Compatible)
			throw "selected call conversion does not satisfy its retained parameter: "
				+ types[source].getSemanticKey() + " -> " + parameters[parameter].type.getSemanticKey();
	}
	for (parameter in 0...slots.length)
		switch slots[parameter] {
			case Omitted:
				if (!parameters[parameter].isOptional || parameters[parameter].isRest)
					throw "selected call omitted a required parameter";
			case Supplied(source):
				if (parameters[parameter].isRest)
					throw "selected call lost its rest shape";
				check(source, parameter, false);
			case RestElements(sources):
				if (!parameters[parameter].isRest)
					throw "selected call invented a rest parameter";
				for (source in sources)
					check(source, parameter, false);
			case RestSpread(source):
				if (!parameters[parameter].isRest)
					throw "selected call invented a spread parameter";
				check(source, parameter, true);
		}
	if (next != types.length)
		throw "selected call omitted a supplied operand";
	return new TyCallArgumentBinding(signature, types, kinds, slots, Unchecked);
}

/** Project planned Dynamic value conversions at the retained plain-operand slots; spread containers need their own proof. */
function dynamicInputTypes(signature:TyCallableSignature, slots:Array<TyCallArgumentSlot>, types:Array<TyType>, ownsInput:(Int) -> Bool):Array<TyType> {
	final parameters = signature.getParameters();
	if (parameters.length != slots.length)
		throw "callback conversion contexts differ from selected parameters";
	final result = types.copy();
	function convert(source:Int, parameter:Int):Void {
		if (source < 0 || source >= result.length)
			throw "callback conversion has a foreign source index";
		if (parameters[parameter].type.isDynamic() && result[source].isUnknown() && ownsInput(source))
			result[source] = parameters[parameter].type;
	}
	for (parameter in 0...slots.length)
		switch slots[parameter] {
			case Supplied(source):
				convert(source, parameter);
			case RestElements(sources):
				for (source in sources)
					convert(source, parameter);
			case Omitted | RestSpread(_):
		}
	return result;
}

/**
	Use a selected callback's parameters to finish existing argument inference.
	Optional alignment probes isolated solver forks. Only the complete selected
	alignment may commit; source expressions are never inferred a second time.
 */
function resolve(signature:TyCallableSignature, arguments:Array<HxExpr>, types:Array<TyType>, kinds:Array<TyCallOperandKind>, environment:TyFunctionEnv,
		index:TyperIndex, ?callee:HxExpr, ?isStaticClass:(Int) -> Bool):TyCallAlignmentResult {
	final inference = environment.getInference();
	final retained = callee == null ? null : inference.callbackBinding(callee);
	if (retained != null) {
		final converted = dynamicInputTypes(signature, retained.getSlots(), types, source -> inference.isUnresolvedInput(arguments[source], environment));
		retained.assertCurrent(signature.getFunctionType(), converted, kinds);
		return Aligned(retained.getSlots());
	}
	final parameters = signature.getParameters();
	final sources = [
		for (argument in arguments)
			switch argument {
				case ECall(EIdent("__hxhx_spread"), [container]):
					container;
				case _:
					argument;
			}
	];
	function context(source:Int, parameter:Int, spread:Bool):Null<TyType> {
		final expected = parameters[parameter].type;
		if (!spread)
			return expected;
		final identity = types[source].getNominalIdentity();
		if (identity == null
			|| types[source].getTypeArguments().length != 1
			|| (identity.getCanonicalName() != "Array" && identity.getCanonicalName() != "haxe.Rest"))
			return null;
		return TyType.nominal(identity, [expected]);
	}
	final aligned = TyCallAlignment.align(parameters, kinds, (source, parameter, spread) -> {
		final contextual = !spread
			&& types[source].isUnknown()
			&& parameters[parameter].type.isDynamic() ? inference.callbackContextType(sources[source], types[source], environment,
				parameters[parameter].type) : types[source];
		final allowStatic = isStaticClass != null && isStaticClass(source);
		final original = compatible(index, sources[source], parameters[parameter].type, contextual, spread, allowStatic);
		if (!types[source].hasUnknownComponent() || !inference.canReceiveContext(sources[source], environment))
			return original;
		final expected = context(source, parameter, spread);
		if (expected == null || expected.isDynamic() || expected.hasUnknownComponent())
			return original;
		final trial = inference.fork();
		if (!trial.constrain([sources[source]], [expected], environment, index))
			return Incompatible;
		return compatible(index, sources[source], parameters[parameter].type, trial.callbackContextType(sources[source], types[source], environment), spread,
			allowStatic);
	});
	return switch aligned {
		case Rejected(_): aligned;
		case Aligned(slots):
			final selectedSources = new Array<HxExpr>();
			final selectedTypes = new Array<TyType>();
			final trial = inference.fork();
			var failure:Null<TyCallAlignment.TyCallAlignmentFailure> = null;
			function select(source:Int, parameter:Int, spread:Bool):Void {
				if (failure != null || !types[source].hasUnknownComponent())
					return;
				final expected = context(source, parameter, spread);
				if (expected == null)
					return;
				if (!trial.constrain([sources[source]], [expected], environment, index)) {
					failure = IncompatibleArgument(source, parameter);
					return;
				}
				selectedSources.push(sources[source]);
				selectedTypes.push(expected);
			}
			for (parameter in 0...slots.length)
				switch slots[parameter] {
					case Omitted:
					case Supplied(source): select(source, parameter, false);
					case RestElements(sources): for (source in sources)
							select(source, parameter, false);
					case RestSpread(source): select(source, parameter, true);
				}
			if (failure != null) {
				Rejected(failure);
			} else {
				final solved = [
					for (source in 0...sources.length)
						trial.callbackContextType(sources[source], types[source], environment)
				];
				// Validate the selected slots, without repeating optional selection under a different policy.
				function check(source:Int, parameter:Int, spread:Bool):Void {
					final contextual = !spread
						&& solved[source].isUnknown()
						&& parameters[parameter].type.isDynamic() ? trial.callbackContextType(sources[source], solved[source], environment,
							parameters[parameter].type) : solved[source];
					if (failure == null)
						switch compatible(index, sources[source], parameters[parameter].type, contextual,
							spread, isStaticClass != null && isStaticClass(source)) {
							case Compatible:
							case Incompatible:
								failure = IncompatibleArgument(source, parameter);
							case Unknown:
								failure = UnprovedArgument(source, parameter);
						}
				}
				for (parameter in 0...slots.length)
					switch slots[parameter] {
						case Omitted:
						case Supplied(source): check(source, parameter, false);
						case RestElements(sources): for (source in sources)
								check(source, parameter, false);
						case RestSpread(source): check(source, parameter, true);
					}
				final checked:TyCallAlignmentResult = failure == null ? Aligned(slots) : Rejected(failure);
				switch checked {
					case Rejected(_): checked;
					case Aligned(_):
						if (!inference.constrain(selectedSources, selectedTypes, environment, index))
							throw "callback argument constraints changed after isolated validation";
						if (callee != null)
							inference.recordCallbackAlignment(callee, signature, arguments, types, slots, environment, index,
								isStaticClass == null ? null : [for (source in 0...sources.length) isStaticClass(source)]);
						for (source in 0...sources.length)
							types[source] = trial.expressionType(sources[source], types[source], environment);
						checked;
				}
			}
	};
}
