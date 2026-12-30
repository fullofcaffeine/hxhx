/**
	Infers the bounded, unconstrained method-generic relationships that shared
	call typing can currently prove.

	Method parameters are bound from semantic argument types, including public
	structural members and nested nominal and function shapes. Indexed superclass and interface substitutions
	let a derived argument constrain the corresponding base-type parameters
	without changing the argument's own type. A conflicting binding makes the candidate
	inapplicable. A parameter that is still open in the selected return type
	produces `Unknown` instead of escaping into a caller-local type hint where a
	backend could mistake it for an unrelated class.

	Constrained parameters use declaration-resolved semantic bounds. Call selection
	must validate those bounds before accepting a candidate. Target carriers and
	rendered type names are never binding evidence.
**/
class TyMethodGenericBinding {
	static function parameterIdentity(type:TyType, methodTypeParameters:Array<TyTypeParameterId>):Null<TyTypeParameterId> {
		if (type == null || !type.isTypeParameter() || methodTypeParameters == null)
			return null;
		final identity = type.getTypeParameterIdentity();
		if (identity == null)
			return null;
		for (parameter in methodTypeParameters)
			if (parameter.equals(identity))
				return parameter;
		return null;
	}

	/** Return parameters with representable bounds; candidate selection still proves their constraints. **/
	public static function inferableTypeParameters(declaration:Null<TyDeclarationInfo>):Array<TyTypeParameterId> {
		if (declaration == null)
			return [];
		return inferableTypeParametersFor(declaration.getTypeParameterIds(), declaration.getResolvedTypeParameterConstraints());
	}

	static function inferableTypeParametersFor(parameters:Array<TyTypeParameterId>, constraints:haxe.ds.StringMap<Array<TyType>>):Array<TyTypeParameterId> {
		if (parameters == null)
			return [];
		return parameters.filter(parameter -> {
			final bounds = constraints == null ? null : constraints.get(parameter.getCanonicalKey());
			if (bounds != null)
				for (bound in bounds)
					if (bound.hasUnknownComponent() || bound.isUnresolved())
						return false;
			return true;
		});
	}

	/**
		Validate inferred direct-call arguments against bounds resolved at their declaration, never caller spellings.

		A bound can name another method parameter, as in `Std.downcast<T:{}, S:T>(value:T, c:Class<S>)`.
		Upstream Haxe types such a parameter as a monomorph (an inference variable). When the
		arguments do not fix it, the dependent check `S:T` binds it instead of failing:

		- Dynamic or an unchecked `cast null` leaves `T` open, so `S:T` closes `T` to `S` and
		  `T`'s own bounds are then checked against that type. `Std.downcast(dynamicValue, Sub)`
		  closes `T` to `Sub` and passes `T:{}`; `pick<T:String, S:T>(dynamicValue, 5)` closes
		  `T` to `Int` and fails on `pick.T`.
		- A `null` literal makes `T` a nullable monomorph whose own bounds upstream has already
		  accepted, so `T`'s own bounds pass. A bound on another parameter that names `T` still
		  needs the right shape: `T` acts as a wildcard inside it. `Std.downcast(null, Sub)` and
		  `pick(null, 5)` pass, `f<T, S:Array<T>>(null, [5])` passes with `T` read as Int, and
		  `f<T, S:Array<T>>(null, 5)` fails on `f.S`.

		An argument whose type is a call-local open parameter (`Open<T>`), or a slot that
		`unconstrainedSlots` marks (an unchecked `cast null` with no expected type yet), fixes
		no type. It counts like Dynamic: it binds nothing and leaves its parameter open.
		`unconstrainedSlots` uses the same ranked order as `actual`.
	**/
	public static function constraintFailure(declaration:TyDeclarationInfo, signature:TyFunSig, actual:Array<TyType>, applyBound:TyType->TyType,
			accepts:(TyType, TyType) -> Bool, index:TyperIndex, ?unconstrainedSlots:Array<Bool>):Null<String> {
		return constraintFailureForParameters(declaration.getTypeParameterIds(), declaration.getResolvedTypeParameterConstraints(), signature, actual,
			applyBound, accepts, index, unconstrainedSlots);
	}

	/**
		Shared constraint-check core used by both class/static generic declarations and
		named generic local functions (`TyLocalGenericScheme`).
	**/
	public static function constraintFailureForParameters(parameters:Array<TyTypeParameterId>, constraints:haxe.ds.StringMap<Array<TyType>>,
			signature:TyFunSig, actual:Array<TyType>, applyBound:TyType->TyType, accepts:(TyType, TyType) -> Bool, index:TyperIndex,
			?unconstrainedSlots:Array<Bool>):Null<String> {
		final open = [
			for (slot in 0...actual.length)
				actual[slot].isOpenMethodParameter() || (unconstrainedSlots != null && slot < unconstrainedSlots.length && unconstrainedSlots[slot])
		];
		// Unknown binds nothing in `collect`; `open` keeps these slots from counting as unresolved evidence.
		// A nested call-local open parameter (a lambda's untyped parameter, `Open<T>`) fixes no type either.
		final arguments = new TyBoundArguments([
			for (slot in 0...actual.length)
				open[slot] ? TyType.unknown() : openPartsUnknown(actual[slot])
		], open);
		final found = bindings(signature, arguments.types, arguments.types.length, inferableTypeParametersFor(parameters, constraints), index);
		// Conflicting evidence binds nothing; each bound then depends on its own arguments.
		final inferred:haxe.ds.StringMap<TyType> = found == null ? new haxe.ds.StringMap<TyType>() : found;
		if (found != null) {
			closeFromDependentBoundsForParameters(parameters, constraints, signature, arguments, applyBound, inferred, index);
			closeUnreachedForParameters(parameters, constraints, signature, arguments, applyBound, inferred);
		}
		final nullOpen = parameters.filter(parameter -> !inferred.exists(parameter.getCanonicalKey())
			&& evidence(signature, arguments, parameter).match(NullOnly));
		final wildcards = new haxe.ds.StringMap<TyType>();
		for (parameter in parameters) {
			final key = parameter.getCanonicalKey();
			if (constraints == null || !constraints.exists(key))
				continue;
			final supplied = inferred.get(key);
			for (constraint in constraints.get(key)) {
				final bound = applyBound(constraint);
				// A structural bound can share a still-open receiver variable with
				// a supplied member. Check its shape before later uses close it.
				if (supplied != null
					&& bound.hasUnknownComponent()
					&& !constraint.hasUnknownComponent()
					&& !bound.hasUnresolvedComponent()
					&& !hasUnbound(bound, parameters, inferred)
					&& TyStructuralArgument.fitsOpenReceiver(index, substitute(bound, parameters, inferred), supplied))
					continue;
				if (bound.hasUnknownComponent() || bound.isUnresolved())
					return failure(signature, parameter);
				if (supplied == null) {
					if (evidence(signature, arguments, parameter).match(Constraining)
						&& !reachesOnlyOpenPositions(signature, arguments, parameter))
						return failure(signature, parameter);
					continue;
				}
				var expected = substitute(bound, parameters, inferred);
				var shown = supplied;
				if (hasUnbound(bound, nullOpen, inferred)) {
					// Match null-open parameters structurally. Bindings are shared by every
					// bound, so `S:Array<T>, U:Array<T>` cannot read `T` as Int and as String.
					if (!collect(bound, supplied, nullOpen, wildcards, index))
						return failure(signature, parameter);
					final proof = new haxe.ds.StringMap<TyType>();
					for (known in inferred.keys())
						proof.set(known, inferred.get(known));
					// A position that matched nothing concrete (`[]`, `[null]`) stays a wildcard
					// on both sides, so only the shape that `collect` matched is compared.
					final wild = nullOpen.filter(open -> {
						final found = wildcards.get(open.getCanonicalKey());
						if (found == null || found.hasUnknownComponent())
							return true;
						proof.set(open.getCanonicalKey(), found);
						return false;
					});
					expected = substitute(bound, parameters, proof, true);
					shown = maskWildcards(bound, supplied, wild);
				}
				// Open parts on either side unify, as upstream's monomorphs do.
				final filled = fillOpen(expected, shown);
				if (!accepts(fillOpen(filled, expected), filled))
					return failure(signature, parameter);
			}
		}
		return null;
	}

	/**
		Copy `actual`, putting the wildcard parameter itself wherever `expected` names one.

		For `S:Array<T>` with a null-open `T`, `[]` has type `Array<Unknown>`. Masking gives
		`Array<T>`, which equals the bound with `T` left open. A shape that does not line up
		(`Int` against `Array<T>`) is returned unchanged, so the bound check still fails.
	**/
	static function maskWildcards(expected:TyType, actual:TyType, wild:Array<TyTypeParameterId>):TyType {
		if (expected == null || actual == null || wild.length == 0)
			return actual;
		if (parameterIdentity(expected, wild) != null)
			return expected;
		expected = TyAliasExpansion.reveal(expected);
		if (expected.isNullable() || actual.isNullable())
			return expected.isNullable()
				&& actual.isNullable() ? TyType.nullable(maskWildcards(expected.unwrapNull(), actual.unwrapNull(), wild)) : actual;
		if (expected.isFunction() || actual.isFunction()) {
			if (!expected.isFunction() || !actual.isFunction())
				return actual;
			final expectedArguments = expected.getFunctionArguments();
			final actualArguments = actual.getFunctionArguments();
			if (expectedArguments.length != actualArguments.length)
				return actual;
			return actual.withFunctionTypes([
				for (slot in 0...actualArguments.length)
					maskWildcards(expectedArguments[slot], actualArguments[slot], wild)
			], maskWildcards(expected.getFunctionReturn(), actual.getFunctionReturn(), wild));
		}
		if (expected.isAnonymous() || actual.isAnonymous()) {
			if (!expected.isAnonymous() || !actual.isAnonymous())
				return actual;
			final names = expected.getAnonymousFieldNames();
			final types = expected.getAnonymousFieldTypes();
			final actualTypes = actual.getAnonymousFieldTypes();
			final actualNames = actual.getAnonymousFieldNames();
			return actual.withAnonymousTypes([
				for (slot in 0...actualNames.length) {
					final match = names.indexOf(actualNames[slot]);
					match < 0 ? actualTypes[slot] : maskWildcards(types[match], actualTypes[slot], wild);
				}
			]);
		}
		final expectedArguments = expected.getTypeArguments();
		final actualArguments = actual.getTypeArguments();
		if (expectedArguments.length == 0 || !sameTypeConstructor(expected, actual) || expectedArguments.length != actualArguments.length)
			return actual;
		final masked = [
			for (slot in 0...actualArguments.length)
				maskWildcards(expectedArguments[slot], actualArguments[slot], wild)
		];
		final identity = actual.getNominalIdentity();
		if (identity != null)
			return TyType.nominal(identity, masked, substitutedGenericDisplay(actual, masked));
		if (actual.isUnresolved())
			return TyType.unresolved(actual.getUnresolvedPath(), masked, substitutedGenericDisplay(actual, masked));
		return actual;
	}

	/**
		Give each unreached parameter its bound once the bound is known, in place.

		Upstream types a constrained parameter that no argument mentions as a monomorph carrying
		its bounds (TestConstrainedMonomorphs), so `merge<A:{}, B:{}, C:A & B>(a, b):C` returns a
		value with A's and B's fields. hxhx uses the bound itself: a single bound as written, and an
		intersection of structures as one structure with every field. A bound that still names an
		unbound parameter, or an intersection hxhx cannot represent (nominal parts, or one field
		with two types), leaves the parameter open. The narrowing that upstream's monomorph still
		allows is haxe_ocaml-2darh. Repeat while a newly closed parameter closes another (`D:C`).
	**/
	static function closeUnreached(declaration:TyDeclarationInfo, signature:TyFunSig, arguments:TyBoundArguments, applyBound:TyType->TyType,
			inferred:haxe.ds.StringMap<TyType>):Void {
		closeUnreachedForParameters(declaration.getTypeParameterIds(), declaration.getResolvedTypeParameterConstraints(), signature, arguments, applyBound,
			inferred);
	}

	static function closeUnreachedForParameters(parameters:Array<TyTypeParameterId>, constraints:haxe.ds.StringMap<Array<TyType>>, signature:TyFunSig,
			arguments:TyBoundArguments, applyBound:TyType->TyType, inferred:haxe.ds.StringMap<TyType>):Void {
		if (constraints == null)
			return;
		var changed = true;
		while (changed) {
			changed = false;
			for (parameter in parameters) {
				final key = parameter.getCanonicalKey();
				final bounds = constraints.get(key);
				if (inferred.exists(key)
					|| bounds == null
					|| bounds.length == 0
					|| !evidence(signature, arguments, parameter).match(Unreached))
					continue;
				final known = new Array<TyType>();
				for (constraint in bounds) {
					final bound = applyBound(constraint);
					if (bound.isUnresolved() || hasUnbound(bound, parameters, inferred))
						break;
					known.push(substitute(bound, parameters, inferred));
				}
				final closed = known.length == bounds.length ? boundIntersection(known) : null;
				if (closed != null) {
					inferred.set(key, closed);
					changed = true;
				}
			}
		}
	}

	/** Replace each nested call-local open parameter (`Open<T>`) with Unknown. **/
	@:allow(TyEnumDefault)
	static function openPartsUnknown(type:TyType):TyType {
		if (type == null || type.isOpenMethodParameter())
			return TyType.unknown();
		if (type.isNullable())
			return TyType.nullable(openPartsUnknown(type.unwrapNull()));
		if (type.isFunction())
			return type.withFunctionTypes([for (argument in type.getFunctionArguments()) openPartsUnknown(argument)],
				openPartsUnknown(type.getFunctionReturn()));
		if (type.isAnonymous())
			return type.withAnonymousTypes([for (field in type.getAnonymousFieldTypes()) openPartsUnknown(field)]);
		final arguments = type.getTypeArguments();
		if (arguments.length == 0)
			return type;
		final replaced = [for (argument in arguments) openPartsUnknown(argument)];
		if (type.getAliasDefinition() != null)
			return TyType.aliasApplication(type.getAliasDefinition(), replaced);
		final identity = type.getNominalIdentity();
		if (identity != null)
			return TyType.nominal(identity, replaced, substitutedGenericDisplay(type, replaced));
		return type;
	}

	/** One bound as written; several structural bounds as one structure; otherwise null. **/
	static function boundIntersection(bounds:Array<TyType>):Null<TyType> {
		if (bounds.length == 1)
			return bounds[0].hasUnknownComponent() ? null : bounds[0];
		final fields = new Array<TyAnonymousField>();
		for (bound in bounds) {
			final structure = TyAliasExpansion.reveal(bound);
			if (!structure.isAnonymous() || structure.hasUnknownComponent())
				return null;
			for (field in structure.getAnonymousFields()) {
				final existing = Lambda.find(fields, other -> other.name == field.name);
				if (existing == null)
					fields.push(field);
				else if (existing.type.getSemanticKey() != field.type.getSemanticKey())
					return null;
			}
		}
		return TyType.declaredAnonymous(fields);
	}

	/**
		Whether every argument position that names `parameter` holds an open type, such as the
		untyped parameter of a lambda (`foo<T:{}>(cb:T->Void)` called with `function(res) ...`).
		Upstream binds the parameter to that open type, which its bound accepts later; it fixes no
		type here.
	**/
	static function reachesOnlyOpenPositions(signature:TyFunSig, arguments:TyBoundArguments, parameter:TyTypeParameterId):Bool {
		var reached = false;
		var concrete = false;
		function visit(expected:TyType, actual:TyType):Void {
			if (expected == null || actual == null || concrete)
				return;
			final identity = expected.getTypeParameterIdentity();
			if (identity != null && identity.equals(parameter)) {
				reached = true;
				if (!actual.isUnknown())
					concrete = true;
				return;
			}
			if (expected.isNullable() || actual.isNullable()) {
				visit(expected.unwrapNull(), actual.unwrapNull());
				return;
			}
			if (expected.isFunction() && actual.isFunction()) {
				final expectedArguments = expected.getFunctionArguments();
				final actualArguments = actual.getFunctionArguments();
				if (expectedArguments.length != actualArguments.length) {
					concrete = true;
					return;
				}
				for (slot in 0...expectedArguments.length)
					visit(expectedArguments[slot], actualArguments[slot]);
				visit(expected.getFunctionReturn(), actual.getFunctionReturn());
				return;
			}
			final expectedArguments = expected.getTypeArguments();
			final actualArguments = actual.getTypeArguments();
			if (expectedArguments.length > 0
				&& expectedArguments.length == actualArguments.length
				&& sameTypeConstructor(expected, actual)) {
				for (slot in 0...expectedArguments.length)
					visit(expectedArguments[slot], actualArguments[slot]);
				return;
			}
			if (hasParameter(expected, parameter))
				concrete = true;
		}
		final expected = signature.getArgs();
		for (slot in 0...arguments.types.length)
			if (slot < expected.length)
				visit(expected[slot], arguments.types[slot]);
		return reached && !concrete;
	}

	static function hasParameter(type:TyType, parameter:TyTypeParameterId):Bool {
		final identity = type.getTypeParameterIdentity();
		if (identity != null && identity.equals(parameter))
			return true;
		if (type.isNullable())
			return hasParameter(type.unwrapNull(), parameter);
		for (child in type.getTypeArguments().concat(type.getFunctionArguments()).concat(type.getAnonymousFieldTypes()))
			if (hasParameter(child, parameter))
				return true;
		return type.isFunction() && hasParameter(type.getFunctionReturn(), parameter);
	}

	/**
		Read an open (unknown) part of a supplied type as upstream's monomorph would unify with the
		bound (haxe_ocaml-rhbp9).

		Where `expected` has the same constructor around the open part, the part takes `expected`'s
		component: `Std.downcast([1, 2, 3], Array)` supplies `Array<Unknown>` for the bound
		`Array<Int>`, which reads as `Array<Int>`. Any other open part reads as Dynamic, which fits
		whatever the bound asks of it: `BadGadt<Unknown>` still satisfies `EnumValue`. The outer
		constructors still have to match, so `StringMap<Unknown>` fails the bound `Array<Int>`.
		The bound's own open parts read from the filled supplied type the same way:
		`Std.downcast(dynamicValue, Array)` compares `Array<Unknown>` with `Array<Unknown>`.
	**/
	static function fillOpen(expected:TyType, actual:TyType):TyType {
		if (actual == null || !actual.hasUnknownComponent() && !hasNestedDynamic(actual))
			return actual;
		if (actual.isUnknown())
			return expected == null || expected.hasUnknownComponent() ? TyType.fromHintText("Dynamic") : expected;
		return fillParts(expected, actual);
	}

	/** Nested Dynamic unifies with any component in Haxe (`Array<Dynamic>` with `Array<Int>`). **/
	static function fillPart(expected:Null<TyType>, actual:TyType):TyType {
		if (actual.isDynamic() && expected != null && !expected.hasUnknownComponent())
			return expected;
		return fillOpen(expected, actual);
	}

	static function hasNestedDynamic(type:TyType):Bool {
		for (child in type.getTypeArguments().concat(type.getFunctionArguments()).concat(type.getAnonymousFieldTypes()))
			if (child.isDynamic() || hasNestedDynamic(child))
				return true;
		return type.isFunction() && type.getFunctionReturn() != null && hasNestedDynamic(type.getFunctionReturn());
	}

	static function fillParts(expected:Null<TyType>, actual:TyType):TyType {
		if (actual.isNullable())
			return TyType.nullable(fillOpen(expected != null
				&& expected.isNullable() ? expected.unwrapNull() : expected, actual.unwrapNull()));
		final lined = expected != null && sameTypeConstructor(expected, actual);
		if (actual.isFunction()) {
			final actualArguments = actual.getFunctionArguments();
			final expectedArguments = lined && expected.isFunction() ? expected.getFunctionArguments() : [];
			final same = expectedArguments.length == actualArguments.length;
			return actual.withFunctionTypes([
				for (slot in 0...actualArguments.length)
					fillPart(same ? expectedArguments[slot] : null, actualArguments[slot])
			],
				fillPart(same && expected.isFunction() ? expected.getFunctionReturn() : null, actual.getFunctionReturn()));
		}
		if (actual.isAnonymous()) {
			final names = actual.getAnonymousFieldNames();
			final types = actual.getAnonymousFieldTypes();
			final expectedNames = expected != null && expected.isAnonymous() ? expected.getAnonymousFieldNames() : [];
			final expectedTypes = expected != null && expected.isAnonymous() ? expected.getAnonymousFieldTypes() : [];
			return actual.withAnonymousTypes([
				for (slot in 0...names.length) {
					final match = expectedNames.indexOf(names[slot]);
					fillPart(match < 0 ? null : expectedTypes[match], types[slot]);
				}
			]);
		}
		final actualArguments = actual.getTypeArguments();
		final expectedArguments = lined ? expected.getTypeArguments() : [];
		final same = expectedArguments.length == actualArguments.length;
		final filled = [
			for (slot in 0...actualArguments.length)
				fillPart(same ? expectedArguments[slot] : null, actualArguments[slot])
		];
		final identity = actual.getNominalIdentity();
		if (identity != null)
			return TyType.nominal(identity, filled, substitutedGenericDisplay(actual, filled));
		if (actual.isUnresolved())
			return TyType.unresolved(actual.getUnresolvedPath(), filled, substitutedGenericDisplay(actual, filled));
		return actual;
	}

	static function failure(signature:TyFunSig, parameter:TyTypeParameterId):String
		return "Constraint check failure for " + signature.getName() + "." + parameter.getName();

	/**
		Bind each method parameter left open by Dynamic or an unchecked cast from the bounds that name it, in place.

		A parameter with no argument, with unresolved evidence, or with a `null` literal is not
		closed here; `constraintFailure` handles those cases. A newly closed parameter can close
		a further one (`U:T, T:S`), so repeat until no binding changes. Each repeated pass has
		bound at least one more parameter, so the loop runs at most once per parameter.
	**/
	static function closeFromDependentBounds(declaration:TyDeclarationInfo, signature:TyFunSig, arguments:TyBoundArguments, applyBound:TyType->TyType,
			inferred:haxe.ds.StringMap<TyType>, index:TyperIndex):Void {
		closeFromDependentBoundsForParameters(declaration.getTypeParameterIds(), declaration.getResolvedTypeParameterConstraints(), signature, arguments,
			applyBound, inferred, index);
	}

	static function closeFromDependentBoundsForParameters(parameters:Array<TyTypeParameterId>, constraints:haxe.ds.StringMap<Array<TyType>>,
			signature:TyFunSig, arguments:TyBoundArguments, applyBound:TyType->TyType, inferred:haxe.ds.StringMap<TyType>, index:TyperIndex):Void {
		if (constraints == null)
			return;
		var changed = true;
		while (changed) {
			changed = false;
			final open = parameters.filter(parameter -> !inferred.exists(parameter.getCanonicalKey())
				&& switch evidence(signature, arguments, parameter) {
					case DynamicOnly | Unreached: true;
					case Constraining: reachesOnlyOpenPositions(signature, arguments, parameter);
					case NullOnly: false;
				});
			if (open.length == 0)
				return;
			for (parameter in parameters) {
				final supplied = inferred.get(parameter.getCanonicalKey());
				final bounds = constraints.get(parameter.getCanonicalKey());
				if (supplied == null || bounds == null)
					continue;
				for (constraint in bounds) {
					final bound = applyBound(constraint);
					if (!hasUnbound(bound, open, inferred))
						continue;
					// A previous bound in this pass may have fixed the first input
					// of an abstract. Let the next bound infer a different input
					// instead of discarding evidence for an already fixed parameter.
					final remaining = open.filter(id -> !inferred.exists(id.getCanonicalKey()));
					final closed = new haxe.ds.StringMap<TyType>();
					// A conflict adds nothing; the ordinary bound check reports it.
					if (!collect(bound, supplied, remaining, closed, index))
						continue;
					for (key in closed.keys())
						if (!inferred.exists(key)) {
							inferred.set(key, closed.get(key));
							changed = true;
						}
				}
			}
		}
	}

	/**
		Classify the arguments that reach an unbound method parameter.

		Null, explicit Dynamic, and open slots leave method variables open; unresolved types, or
		no argument at all, do not authorize a bound. Any `null` literal makes the parameter `NullOnly`.
	**/
	static function evidence(signature:TyFunSig, arguments:TyBoundArguments, parameter:TyTypeParameterId):TyParameterEvidence {
		function contains(type:TyType):Bool {
			final identity = type.getTypeParameterIdentity();
			if (identity != null && identity.equals(parameter))
				return true;
			if (type.isNullable())
				return contains(type.unwrapNull());
			for (child in type.getTypeArguments().concat(type.getFunctionArguments()))
				if (contains(child))
					return true;
			return type.isFunction() && contains(type.getFunctionReturn());
		}
		var found = false;
		var sawNull = false;
		final expected = signature.getArgs();
		final actual = arguments.types;
		for (index in 0...actual.length)
			if (index < expected.length && contains(expected[index])) {
				if (actual[index].isNullLiteral())
					sawNull = true;
				else if (!arguments.open[index] && !actual[index].isDynamic())
					return Constraining;
				found = true;
			}
		return !found ? Unreached : sawNull ? NullOnly : DynamicOnly;
	}

	/** Whether this exact semantic type is one of the inferable method parameters. **/
	public static function isInferableParameter(type:TyType, methodTypeParameters:Array<TyTypeParameterId>):Bool {
		return parameterIdentity(type, methodTypeParameters) != null;
	}

	/** Compare the semantic constructors around nested generic arguments. **/
	public static function sameTypeConstructor(left:TyType, right:TyType):Bool {
		if (left == null || right == null)
			return false;
		if (left.isAbstractMeta() || right.isAbstractMeta())
			return left.isAbstractMeta() && right.isAbstractMeta();
		final leftIdentity = left.getNominalIdentity();
		final rightIdentity = right.getNominalIdentity();
		if (leftIdentity != null || rightIdentity != null)
			return leftIdentity != null && rightIdentity != null && leftIdentity.getCanonicalName() == rightIdentity.getCanonicalName();
		return left.isUnresolved() && right.isUnresolved() && left.getUnresolvedPath() == right.getUnresolvedPath();
	}

	/**
		Gather evidence in a candidate-owned map. A recursive visit can stop discovery,
		but callers must still prove the complete substituted structural contract.
	 */
	static function collect(expected:TyType, actual:TyType, methodTypeParameters:Array<TyTypeParameterId>, bindings:haxe.ds.StringMap<TyType>,
			index:TyperIndex, selectedSignature:Bool = false, ?activeAliases:Array<String>):Bool {
		if (expected == null || actual == null || methodTypeParameters.length == 0)
			return true;
		if (activeAliases == null)
			activeAliases = [];
		final alias = expected.getAliasDefinition();
		if (alias != null) {
			// Revisit a recursive definition when new bindings can expose another
			// parameter, as in Link<A,B,C> whose next field is Link<B,C,A>.
			// An unchanged set ends discovery, never the complete compatibility proof.
			final sourceAlias = actual.getAliasDefinition();
			final owner = actual.getNominalIdentity();
			final key = alias.getDeclaration().getCanonicalName()
				+ "|"
				+ (sourceAlias != null ? sourceAlias.getDeclaration().getCanonicalName() : owner != null ? owner.getCanonicalName() : actual.getSemanticKey())
				+ "|"
				+ methodTypeParameters.filter(parameter -> !bindings.exists(parameter.getCanonicalKey()))
					.map(parameter -> parameter.getCanonicalKey())
					.join(";");
			if (activeAliases.indexOf(key) >= 0)
				return true;
			activeAliases = activeAliases.concat([key]);
		}
		expected = TyAliasExpansion.reveal(expected);
		actual = TyAliasExpansion.reveal(actual);
		final scheme = actual.getClassValueScheme();
		final context = expected.unwrapNull().getNominalIdentity();
		if (scheme != null && context != null && context.getCanonicalName() == "Class")
			return collect(expected, scheme.preview(), methodTypeParameters, bindings, index, selectedSignature, activeAliases);
		// Null carries no concrete type evidence, even for a bare T parameter.
		// Candidate legality is checked separately by overload selection.
		if (actual.isNullLiteral())
			return true;
		final parameter = parameterIdentity(expected, methodTypeParameters);
		if (parameter != null) {
			if (actual.isUnknown() || (actual.isDynamic() && !selectedSignature))
				return true;
			final parameterKey = parameter.getCanonicalKey();
			final previous = bindings.get(parameterKey);
			if (previous == null) {
				bindings.set(parameterKey, actual);
				return true;
			}
			if (selectedSignature)
				return previous.getSemanticKey() == actual.getSemanticKey();
			final previousScheme = previous.getClassValueScheme();
			final actualScheme = actual.getClassValueScheme();
			if (actualScheme != null && previousScheme == null && actualScheme.accepts(previous)) {
				final unifiedScheme = unifyBinding(previous, actualScheme.preview());
				if (unifiedScheme != null)
					bindings.set(parameterKey, unifiedScheme);
				return true;
			}
			final unified = unifyBinding(previous, actual);
			if (unified == null)
				return assignsToBinding(index, previous, actual);
			bindings.set(parameterKey, unified);
			return true;
		}
		if (expected.isNullable() || actual.isNullable())
			return collect(expected.unwrapNull(), actual.unwrapNull(), methodTypeParameters, bindings, index, selectedSignature, activeAliases);
		if (expected.isAnonymous() && methodTypeParameters.length > 0) {
			final fields = expected.getAnonymousFields();
			// Payloads must contribute evidence before a recursive edge can stop.
			fields.sort((left, right) -> {
				final a = TyAliasExpansion.containsApplication(left.type);
				final b = TyAliasExpansion.containsApplication(right.type);
				return a != b ? (a ? 1 : -1) : left.name < right.name ? -1 : left.name > right.name ? 1 : 0;
			});
			var reached = false;
			for (field in fields) {
				final supplied = TyStructuralConstraint.argumentMember(index, actual, field);
				if (supplied != null) {
					reached = true;
					if (!collect(field.type, supplied, methodTypeParameters, bindings, index, selectedSignature, activeAliases))
						return false;
				}
			}
			if (!reached && fields.length > 0) {
				final converted = collectThroughConversion(expected, actual, methodTypeParameters, bindings, index, selectedSignature, activeAliases);
				if (converted != null)
					return converted;
			}
			return true;
		}
		if (expected.isFunction() || actual.isFunction()) {
			if (!expected.isFunction() || !actual.isFunction())
				return true;
			final expectedArguments = expected.getFunctionArguments();
			final actualArguments = actual.getFunctionArguments();
			if (expectedArguments.length != actualArguments.length)
				return true;
			for (argumentIndex in 0...expectedArguments.length)
				if (!collect(expectedArguments[argumentIndex], actualArguments[argumentIndex], methodTypeParameters, bindings, index, selectedSignature,
					activeAliases))
					return false;
			final expectedReturn = expected.getFunctionReturn();
			final actualReturn = actual.getFunctionReturn();
			return expectedReturn == null
				|| actualReturn == null
				|| collect(expectedReturn, actualReturn, methodTypeParameters, bindings, index, selectedSignature, activeAliases);
		}
		final expectedArguments = expected.getTypeArguments();
		// Inherited arguments are evidence from the declared edge, not a change
		// to the operand's concrete type or the shared method signature.
		final owner = expected.getNominalIdentity();
		final ancestor = owner == null || sameTypeConstructor(expected, actual) ? null : TyNominalAncestor.view(index, actual, owner);
		final selected = ancestor == null ? actual : ancestor;
		final actualArguments = selected.getTypeArguments();
		if (!sameTypeConstructor(expected, selected) || expectedArguments.length != actualArguments.length) {
			final converted = collectThroughConversion(expected, actual, methodTypeParameters, bindings, index, selectedSignature, activeAliases);
			return converted == null ? true : converted;
		}
		for (argumentIndex in 0...expectedArguments.length)
			if (!collect(expectedArguments[argumentIndex], actualArguments[argumentIndex], methodTypeParameters, bindings, index, selectedSignature,
				activeAliases))
				return false;
		return true;
	}

	/**
		Bind method parameters through an abstract cast when the argument's own type does not line up
		with the parameter (haxe_ocaml-uyvpx): a declared `to` type or `@:to` result of the argument
		(`CustomArray to Array<Int>` for `Array<T>`, `Foo<Array<Int>> to T` for `Iterable<A>`), or the
		input of a `from` / `@:from` conversion of the parameter (`2` for `Lazy<A>` through
		`ofConst<T>(c:T):Lazy<T>`). Null when no conversion view lines up.
	**/
	static function collectThroughConversion(expected:TyType, actual:TyType, methodTypeParameters:Array<TyTypeParameterId>,
			bindings:haxe.ds.StringMap<TyType>, index:TyperIndex, selectedSignature:Bool, activeAliases:Array<String>):Null<Bool> {
		for (view in TyAbstractConversionViews.outputs(index, actual))
			if (sameTypeConstructor(expected, view) || (expected.isAnonymous() && view.getSemanticKey() != actual.getSemanticKey()))
				return collect(expected, view, methodTypeParameters, bindings, index, selectedSignature, activeAliases);
		for (view in TyAbstractConversionViews.inputs(index, expected))
			if (parameterIdentity(view, methodTypeParameters) != null || sameTypeConstructor(view, actual))
				return collect(view, actual, methodTypeParameters, bindings, index, selectedSignature, activeAliases);
		return null;
	}

	/**
		Haxe 4.3.7 binds a method type parameter to the first argument that gives it a type, then
		unifies each later argument with that type (`unify` in `tUnification.ml`). That accepts an
		abstract's declared casts, `Any`, a subclass and a Dynamic type argument, so `same(1, kind)`
		with `enum abstract Kind(Int) to Int` binds T to Int; the earlier binding stays. The reverse,
		`same(kind, 1)`, still fails: Int does not cast to Kind.
	**/
	static function assignsToBinding(index:TyperIndex, previous:TyType, actual:TyType):Bool {
		if (TyAssignmentCompatibility.classify(previous, actual, Unchecked) == Compatible)
			return true;
		final target = previous.unwrapNull();
		final value = actual.unwrapNull();
		if (isAny(target) || isAny(value))
			return true;
		if (TyImplicitConversionPlan.select(index, target, value) != null)
			return true;
		// A cast method also unifies (`@:from static function fromFloat(v:Float):R`), haxe_ocaml-uyvpx.
		if (TyAbstractMethodConversion.select(index, target, value) != null)
			return true;
		final identity = target.getNominalIdentity();
		final ancestor = identity == null || index == null ? null : TyNominalAncestor.view(index, value, identity);
		return ancestor != null && TyAssignmentCompatibility.classify(target, ancestor, Unchecked) == Compatible;
	}

	/**
		Join two generic-binding candidates for the same method type parameter, allowing open
		`Unknown` leaves inside matching nominal applications (e.g. `Array<Unknown>` + `Array<Int>`
		when collecting recursive `Node<T>` evidence from `{ value: [], next: { value: [44], next: null } }`).
		Concrete mismatched arguments still fail (`Array<Int>` vs `Array<String>` returns `null`).
	**/
	static function unifyBinding(left:TyType, right:TyType):Null<TyType> {
		final unified = TyType.unify(left, right);
		if (unified != null)
			return unified;
		if (left == null || right == null || (!left.hasUnknownComponent() && !right.hasUnknownComponent()))
			return null;
		if (left.isNullable() || right.isNullable()) {
			final inner = unifyBinding(left.unwrapNull(), right.unwrapNull());
			return inner == null ? null : TyType.nullable(inner);
		}
		// Repeated generic arguments may be records with an open payload on only
		// one side. Join leaves only when names, access and optionality agree.
		if (left.isAnonymous() && right.isAnonymous()) {
			final a = left.getAnonymousFieldTypes();
			final b = right.getAnonymousFieldTypes();
			final holes = [for (_ in a) TyType.unknown()];
			if (a.length != b.length
				|| left.withAnonymousTypes(holes).getSemanticKey() != right.withAnonymousTypes(holes).getSemanticKey())
				return null;
			final fields:Array<TyType> = [];
			for (i in 0...a.length) {
				final field = unifyBinding(a[i], b[i]);
				if (field == null)
					return null;
				fields.push(field);
			}
			return left.withAnonymousTypes(fields);
		}
		final leftId = left.getNominalIdentity();
		final rightId = right.getNominalIdentity();
		if (leftId != null && rightId != null && left.getAliasDefinition() == null && right.getAliasDefinition() == null && leftId.equals(rightId)) {
			final leftArgs = left.getTypeArguments();
			final rightArgs = right.getTypeArguments();
			if (leftArgs.length > 0 && leftArgs.length == rightArgs.length) {
				final joined = new Array<TyType>();
				for (i in 0...leftArgs.length) {
					final arg = unifyBinding(leftArgs[i], rightArgs[i]);
					if (arg == null)
						return null;
					joined.push(arg);
				}
				return TyType.nominal(leftId, joined);
			}
		}
		return null;
	}

	/** `Any` casts to and from every type through its `@:to` and `@:from` functions. */
	static function isAny(type:TyType):Bool {
		final identity = type.getNominalIdentity();
		return identity != null && identity.getCanonicalName() == "Any";
	}

	@:allow(TyCallArgumentContext)
	@:allow(TyFunctionInference)
	@:allow(TypedNamedCallPlan)
	static function bindings(sig:TyFunSig, argTypes:Array<TyType>, suppliedArity:Int, methodTypeParameters:Array<TyTypeParameterId>,
			index:TyperIndex):Null<haxe.ds.StringMap<TyType>> {
		final result = new haxe.ds.StringMap<TyType>();
		for (argumentIndex in 0...suppliedArity) {
			final parameter = TyCallableSignature.argumentParameter(sig, argumentIndex);
			if (parameter == null || argumentIndex >= argTypes.length)
				continue;
			// An optional null argument requests the default; it must not bind a
			// method type parameter to the null-literal type.
			if (parameter.isOptional && argTypes[argumentIndex].isNullLiteral())
				continue;
			if (!collect(parameter.type, argTypes[argumentIndex], methodTypeParameters, result, index))
				return null;
		}
		retainLeadingNull(sig, argTypes, suppliedArity, methodTypeParameters, result, index);
		return result;
	}

	/** A later scalar fills the content of a leading null. Reference types already carry null. */
	static function retainLeadingNull(signature:TyFunSig, actual:Array<TyType>, arity:Int, parameters:Array<TyTypeParameterId>,
			inferred:haxe.ds.StringMap<TyType>, index:TyperIndex):Void {
		if (parameters.length == 0
			|| arity < 2
			|| !Lambda.exists(actual, t -> t.isNullLiteral() || t.isAnonymous() || t.getAliasDefinition() != null))
			return;
		final seen = new haxe.ds.StringMap<Bool>();
		function visit(expected:TyType, supplied:TyType, path:Array<TyAliasDefinition>):Void {
			// Follow recursive field declarations once, but still descend through Box<Box<T>>.
			final alias = expected.getAliasDefinition();
			if (alias != null && TyAliasExpansion.containsApplication(alias.getBody())) {
				if (path.indexOf(alias) >= 0)
					return;
				path = path.concat([alias]);
			}
			expected = TyAliasExpansion.reveal(expected);
			supplied = TyAliasExpansion.reveal(supplied);
			if (expected.isAnonymous() && supplied.isAnonymous()) {
				for (field in expected.getAnonymousFields()) {
					final member:TyType = TyStructuralConstraint.argumentMember(index, supplied, field) ?? continue;
					visit(field.type, member, path);
				}
				return;
			}
			if (supplied.isNullLiteral() || (supplied.isNullable() && supplied.unwrapNull().isUnknown())) {
				final id:TyTypeParameterId = parameterIdentity(expected, parameters) ?? return;
				final key = id.getCanonicalKey();
				final type:TyType = inferred.get(key) ?? return;
				if (!seen.exists(key) && TyBasicNullArgument.requiresValue(type, false, index))
					inferred.set(key, TyType.nullable(type));
			}
			for (id in TyTypeSubstitution.parameterIdentities(expected))
				seen.set(id.getCanonicalKey(), true);
		}
		for (i in 0...arity) {
			if (i >= actual.length)
				break;
			final input:TyFunctionParameter = TyCallableSignature.argumentParameter(signature, i) ?? continue;
			if (!input.isOptional || !actual[i].isNullLiteral())
				visit(input.type, actual[i], []);
		}
	}

	/** Reject a candidate when repeated method parameters infer incompatible types. **/
	public static function argumentsAreConsistent(sig:TyFunSig, argTypes:Array<TyType>, suppliedArity:Int, methodTypeParameters:Array<TyTypeParameterId>,
			index:TyperIndex):Bool {
		if (methodTypeParameters.length == 0)
			return true;
		final inferred = bindings(sig, argTypes, suppliedArity, methodTypeParameters, index);
		if (inferred == null)
			return false;
		// Each slot was ranked independently. Recheck structural slots using the
		// shared bindings so two arguments cannot infer different values for T,
		// while keeping genuinely unbound parameters (such as Dynamic-only slots) open.
		final remaining = methodTypeParameters.filter(parameter -> !inferred.exists(parameter.getCanonicalKey()));
		for (slot in 0...suppliedArity) {
			final parameter = TyCallableSignature.argumentParameter(sig, slot);
			if (parameter != null
				&& slot < argTypes.length
				&& TyStructuralArgument.compatibility(index, substitute(parameter.type, methodTypeParameters, inferred, true), argTypes[slot],
					remaining) == Incompatible)
				return false;
		}
		return true;
	}

	/** Infer a provisional structural slot without mutating the declaration or another candidate's bindings. */
	public static function structuralArgument(expected:TyType, actual:TyType, parameters:Array<TyTypeParameterId>, index:TyperIndex):Null<TyType> {
		final inferred = new haxe.ds.StringMap<TyType>();
		return collect(expected, actual, parameters, inferred, index) ? substitute(expected, parameters, inferred, true) : null;
	}

	/**
		Recover binders from an already-selected signature without repeating inference.
		An explicitly selected Dynamic is a complete type here. Repeated occurrences
		must agree exactly; raw Dynamic arguments remain non-evidence during inference.
	 */
	@:allow(TypedRequiredInlineLowering)
	static function inlineBindings(declaration:TyDeclarationInfo, selectedParameters:Array<TyType>, result:TyType, index:TyperIndex):haxe.ds.StringMap<TyType> {
		final parameters = declaration.getTypeParameterIds();
		final bound = new haxe.ds.StringMap<TyType>();
		final signature = declaration.getSignature();
		final declared = signature.getArgs();
		if (declared.length != selectedParameters.length)
			throw "inline specialization requires an exact selected parameter list";
		for (slot in 0...declared.length)
			if (!collect(declared[slot], selectedParameters[slot], parameters, bound, index, true))
				throw "inline specialization has conflicting parameter evidence";
		if (!collect(signature.getReturnType(), result, parameters, bound, index, true))
			throw "inline specialization has conflicting result evidence";
		for (parameter in parameters)
			if (!bound.exists(parameter.getCanonicalKey()))
				throw "inline specialization lacks type parameter " + parameter.getName();
		return bound;
	}

	static function hasUnbound(type:TyType, methodTypeParameters:Array<TyTypeParameterId>, inferred:haxe.ds.StringMap<TyType>):Bool {
		if (type == null)
			return false;
		final parameter = parameterIdentity(type, methodTypeParameters);
		if (parameter != null)
			return !inferred.exists(parameter.getCanonicalKey());
		if (type.isTypeParameter())
			return false;
		if (type.isNullable())
			return hasUnbound(type.unwrapNull(), methodTypeParameters, inferred);
		if (type.isFunction()) {
			for (argument in type.getFunctionArguments())
				if (hasUnbound(argument, methodTypeParameters, inferred))
					return true;
			final result = type.getFunctionReturn();
			return result != null && hasUnbound(result, methodTypeParameters, inferred);
		}
		for (argument in type.getTypeArguments().concat(type.getAnonymousFieldTypes()))
			if (hasUnbound(argument, methodTypeParameters, inferred))
				return true;
		return false;
	}

	static function substitutedGenericDisplay(source:TyType, arguments:Array<TyType>):String {
		var base = StringTools.trim(source.getDisplay());
		final open = base.indexOf("<");
		if (open >= 0)
			base = StringTools.trim(base.substr(0, open));
		return base.length == 0 ? "" : base + "<" + [for (argument in arguments) argument.getDisplay()].join(",") + ">";
	}

	static function substitute(type:TyType, methodTypeParameters:Array<TyTypeParameterId>, inferred:haxe.ds.StringMap<TyType>, retainOpen:Bool = false):TyType {
		if (type == null)
			return TyType.unknown();
		final parameter = parameterIdentity(type, methodTypeParameters);
		if (parameter != null) {
			final bound = inferred.get(parameter.getCanonicalKey());
			return bound == null ? (retainOpen ? type : TyType.unknown()) : bound;
		}
		if (type.isNullable())
			return TyType.nullable(substitute(type.unwrapNull(), methodTypeParameters, inferred, retainOpen));
		if (type.isFunction()) {
			final result = type.getFunctionReturn();
			// Replacing T must keep whether callers may omit or spread each
			// parameter, along with its name and metadata.
			return type.withFunctionTypes([
				for (argument in type.getFunctionArguments())
					substitute(argument, methodTypeParameters, inferred, retainOpen)
			],
				result == null ? TyType.unknown() : substitute(result, methodTypeParameters, inferred, retainOpen));
		}
		if (type.isAnonymous())
			return type.withAnonymousTypes([
				for (field in type.getAnonymousFieldTypes())
					substitute(field, methodTypeParameters, inferred, retainOpen)
			]);
		final arguments = type.getTypeArguments();
		if (arguments.length == 0)
			return type;
		final substituted = [
			for (argument in arguments)
				substitute(argument, methodTypeParameters, inferred, retainOpen)
		];
		final alias = type.getAliasDefinition();
		if (alias != null)
			return TyType.aliasApplication(alias, substituted);
		if (type.isAbstractMeta())
			return TyType.abstractMeta(substituted[0]);
		final identity = type.getNominalIdentity();
		if (identity != null)
			return TyType.nominal(identity, substituted, substitutedGenericDisplay(type, substituted));
		if (type.isUnresolved())
			return TyType.unresolved(type.getUnresolvedPath(), substituted, substitutedGenericDisplay(type, substituted));
		return type;
	}

	/** Keep unsolved method binders for the owning call's inference variables, while retaining concrete argument evidence. */
	public static function inferenceCallable(declaration:TyDeclarationInfo, signature:TyFunSig, actual:Array<TyType>, index:TyperIndex):TyType {
		final parameters = declaration.getTypeParameterIds();
		final inferred = bindings(signature, actual, actual.length, inferableTypeParameters(declaration), index);
		if (inferred == null)
			throw "selected generic call has inconsistent arguments";
		closeFromBounds(declaration, signature, actual, inferred, index);
		// A preview such as Array<Unknown> is not a concrete binding. Preserve
		// this method binder so direct-call inference links it to the argument's
		// existing variables instead of freezing Unknown inside a copied type.
		for (parameter in parameters) {
			final key = parameter.getCanonicalKey();
			final type = inferred.get(key);
			if (type != null && (type.hasUnknownComponent() || type.isUnresolved()))
				inferred.remove(key);
		}
		final callable = TyCallableSignature.fromDeclaration(declaration, signature).getFunctionType();
		return callable.withFunctionTypes([
			for (type in callable.getFunctionArguments())
				substitute(type, parameters, inferred, true)
		], substitute(callable.getFunctionReturn(), parameters, inferred, true));
	}

	/**
		Specialize a selected declaration's return type, or return `Unknown` when
		argument evidence cannot close every method parameter used by that result.
	**/
	public static function specializeResult(declaration:TyDeclarationInfo, signature:TyFunSig, argTypes:Array<TyType>, index:TyperIndex,
			?expectedResult:TyType, ?applyBound:TyType->TyType, ?acceptsBound:(TyType, TyType) -> Bool):TyType {
		final methodTypeParameters = declaration.getTypeParameterIds();
		if (methodTypeParameters.length == 0)
			return signature.getReturnType();
		final inferred = bindings(signature, argTypes, argTypes.length, inferableTypeParameters(declaration), index);
		if (inferred != null && hasUnbound(signature.getReturnType(), methodTypeParameters, inferred))
			closeWithDynamicEvidence(signature, argTypes, methodTypeParameters, inferred);
		if (inferred != null
			&& hasUnbound(signature.getReturnType(), methodTypeParameters, inferred)
			&& expectedResult != null
			&& !expectedResult.isUnknown()
			&& !expectedResult.hasUnknownComponent()
			&& !expectedResult.isDynamic()
			&& !expectedResult.isVoid()
			&& !expectedResult.isNullLiteral()
			&& !expectedResult.isNoNormalCompletion())
			bindFromExpectedResult(declaration, signature, expectedResult, methodTypeParameters, inferred, index, applyBound, acceptsBound);
		if (inferred != null && hasUnbound(signature.getReturnType(), methodTypeParameters, inferred))
			closeFromBounds(declaration, signature, argTypes, inferred, index, applyBound);
		if (inferred == null || hasUnbound(signature.getReturnType(), methodTypeParameters, inferred))
			return TyType.unknown();
		return substitute(signature.getReturnType(), methodTypeParameters, inferred);
	}

	/**
		Bind return-only method parameters from the caller's expected result type before
		falling back to bound defaults, validating every declared constraint on each newly
		bound parameter.
	**/
	static function bindFromExpectedResult(declaration:TyDeclarationInfo, signature:TyFunSig, expectedResult:TyType,
			methodTypeParameters:Array<TyTypeParameterId>, inferred:haxe.ds.StringMap<TyType>, index:TyperIndex, applyBound:Null<TyType->TyType>,
			acceptsBound:Null<(TyType, TyType) -> Bool>):Void {
		final trial = new haxe.ds.StringMap<TyType>();
		for (key => value in inferred)
			trial.set(key, value);
		if (!collect(signature.getReturnType(), expectedResult, methodTypeParameters, trial, index))
			return;
		final constraints = declaration.getResolvedTypeParameterConstraints();
		if (constraints == null)
			return;
		final argParams = new haxe.ds.StringMap<Bool>();
		for (arg in signature.getArgs())
			for (id in TyTypeSubstitution.parameterIdentities(arg))
				argParams.set(id.getCanonicalKey(), true);
		final added = new Array<String>();
		for (parameter in methodTypeParameters) {
			final key = parameter.getCanonicalKey();
			if (inferred.exists(key) || !trial.exists(key))
				continue;
			// Only specialize parameters absent from parameter positions so `specializeParameters`
			// and `specializeResult` never disagree on a call's expected argument types.
			if (argParams.exists(key))
				continue;
			final bounds = constraints.get(key);
			// Leave unconstrained return-only parameters for `TyFunctionInference.inferDirectCall`,
			// which retains a solver variable across sealed replay. Only override constrained
			// parameters that `closeUnreachedForParameters` would otherwise collapse to their bound.
			if (bounds == null || bounds.length == 0)
				continue;
			final supplied = trial.get(key);
			if (supplied == null || supplied.isUnknown() || supplied.hasUnknownComponent() || supplied.isDynamic() || supplied.isVoid()
				|| supplied.isNullLiteral() || supplied.isNoNormalCompletion())
				return;
			if (acceptsBound == null)
				return;
			for (rawBound in bounds) {
				if (hasUnbound(rawBound, methodTypeParameters, trial))
					return;
				var bound = substitute(rawBound, methodTypeParameters, trial);
				if (applyBound != null)
					bound = applyBound(bound);
				if (bound.hasUnknownComponent() || !acceptsBound(bound, supplied))
					return;
			}
			added.push(key);
		}
		for (key in added)
			inferred.set(key, trial.get(key));
	}

	/**
		Close parameters from bounds as the bound check does (`closeFromDependentBounds`, then
		`closeUnreached`), so a call's parameter and result types agree with the check.
	**/
	static function closeFromBounds(declaration:TyDeclarationInfo, signature:TyFunSig, argTypes:Array<TyType>, inferred:haxe.ds.StringMap<TyType>,
			index:TyperIndex, ?applyBound:TyType->TyType):Void {
		closeFromBoundsForParameters(declaration.getTypeParameterIds(), declaration.getResolvedTypeParameterConstraints(), signature, argTypes, inferred,
			index, applyBound);
	}

	static function closeFromBoundsForParameters(parameters:Array<TyTypeParameterId>, constraints:haxe.ds.StringMap<Array<TyType>>, signature:TyFunSig,
			argTypes:Array<TyType>, inferred:haxe.ds.StringMap<TyType>, index:TyperIndex, ?applyBound:TyType->TyType):Void {
		final open = [for (type in argTypes) type.isOpenMethodParameter()];
		final arguments = new TyBoundArguments([
			for (slot in 0...argTypes.length)
				open[slot] ? TyType.unknown() : openPartsUnknown(argTypes[slot])
		], open);
		// Bounds live on the declaration, even when the signature already has its receiver applied.
		final apply = applyBound == null ? bound->bound : applyBound;
		closeFromDependentBoundsForParameters(parameters, constraints, signature, arguments, apply, inferred, index);
		closeUnreachedForParameters(parameters, constraints, signature, arguments, apply, inferred);
		fillOpenBindingsForParameters(parameters, constraints, inferred, apply);
	}

	static function fillOpenBindings(declaration:TyDeclarationInfo, inferred:haxe.ds.StringMap<TyType>):Void {
		fillOpenBindingsForParameters(declaration.getTypeParameterIds(), declaration.getResolvedTypeParameterConstraints(), inferred);
	}

	static function fillOpenBindingsForParameters(parameters:Array<TyTypeParameterId>, constraints:haxe.ds.StringMap<Array<TyType>>,
			inferred:haxe.ds.StringMap<TyType>, ?applyBound:TyType->TyType):Void {
		if (constraints == null)
			return;
		for (parameter in parameters) {
			final key = parameter.getCanonicalKey();
			final supplied = inferred.get(key);
			final bounds = constraints.get(key);
			if (supplied == null || !supplied.hasUnknownComponent() || bounds == null)
				continue;
			for (constraint in bounds) {
				final applied = applyBound == null ? constraint : applyBound(constraint);
				if (hasUnbound(applied, parameters, inferred))
					continue;
				final bound = substitute(applied, parameters, inferred);
				if (bound.hasUnknownComponent() || !sameTypeConstructor(bound, supplied))
					continue;
				final filled = fillOpen(bound, supplied);
				if (!filled.hasUnknownComponent() && !hasNestedDynamic(filled)) {
					inferred.set(key, filled);
					break;
				}
			}
		}
	}

	/**
		Bind one direct call to a named generic local function independently of other calls.

		Walks call arguments left-to-right against the local function's generic parameters using the
		same unification, abstract conversion (`from T` / `to T`), and constraint-proof engine as
		class/static generic methods. Returns either the call-site instantiated callable type and
		expected argument types, or an upstream-style diagnostic (`<actual> should be <expected>` or
		`Constraint check failure for <name>.<param>`).
	**/
	public static function bindLocalGenericCall(input:{
		parameters:Array<TyTypeParameterId>,
		constraints:haxe.ds.StringMap<Array<TyType>>,
		signature:TyFunSig,
		callableType:TyType,
		actual:Array<TyType>,
		index:TyperIndex,
		acceptsConstraint:(TyType, TyType) -> Bool,
		acceptsArgument:(TyType, TyType) -> Bool
	}):TyLocalGenericBinding {
		final parameters = input.parameters;
		final constraints = input.constraints;
		final signature = input.signature;
		final actual = input.actual;
		final inferable = inferableTypeParametersFor(parameters, constraints);
		final inferred = new haxe.ds.StringMap<TyType>();
		for (slot in 0...actual.length) {
			final parameter = TyCallableSignature.argumentParameter(signature, slot);
			if (parameter == null)
				continue;
			if (parameter.isOptional && actual[slot].isNullLiteral())
				continue;
			if (!collect(parameter.type, actual[slot], inferable, inferred, input.index)) {
				final expected = substitute(parameter.type, parameters, inferred, true);
				return Rejected(actual[slot].getDisplay() + " should be " + expected.getDisplay());
			}
		}
		final boundError = constraintFailureForParameters(parameters, constraints, signature, actual, bound -> bound, input.acceptsConstraint, input.index);
		if (boundError != null)
			return Rejected(boundError ?? throw "missing constraint failure");
		closeWithDynamicEvidence(signature, actual, parameters, inferred);
		closeFromBoundsForParameters(parameters, constraints, signature, actual, inferred, input.index);
		retainLeadingNull(signature, actual, actual.length, inferable, inferred, input.index);
		final open = new Array<TyTypeParameterId>();
		// Keep the binder itself until the caller allocates a variable for this
		// invocation. Substituting Unknown here loses the link from T to Array<T>.
		for (id in parameters) {
			final key = id.getCanonicalKey();
			final bound = inferred.get(key);
			if (bound != null && !bound.unwrapNull().isUnknown())
				continue;
			open.push(id);
			final binder = TyType.typeParameter(id);
			final nullable = (bound != null && bound.isNullable()) || receivesBareNull(signature, actual, id);
			inferred.set(key, nullable ? TyType.nullable(binder) : binder);
		}
		final expectedArguments = [
			for (argType in input.callableType.getFunctionArguments())
				substitute(argType, parameters, inferred)
		];
		for (slot in 0...actual.length) {
			if (slot >= expectedArguments.length)
				break;
			final expected = expectedArguments[slot];
			if (expected.isUnknown() || expected.isDynamic() || actual[slot].isUnknown() || actual[slot].isDynamic())
				continue;
			if (actual[slot].isNullLiteral() && isInferableParameter(signature.getArgs()[slot], inferable))
				continue;
			if (!input.acceptsArgument(expected, actual[slot]))
				return Rejected(actual[slot].getDisplay() + " should be " + expected.getDisplay());
		}
		final result:TyType = input.callableType.getFunctionReturn() ?? throw "generic call requires a result";
		final resultType = substitute(result, parameters, inferred);
		final instantiatedCallable = input.callableType.withFunctionTypes(expectedArguments, resultType);
		return Bound(instantiatedCallable, open);
	}

	/** A null at a required T, unlike Null<T> or ?x:T, changes every use of this open binder. */
	public static function receivesBareNull(signature:TyFunSig, actual:Array<TyType>, id:TyTypeParameterId):Bool {
		for (slot in 0...actual.length) {
			if (!actual[slot].isNullLiteral())
				continue;
			final parameter:TyFunctionParameter = TyCallableSignature.argumentParameter(signature, slot) ?? continue;
			if (!parameter.isOptional && isInferableParameter(parameter.type, [id]))
				return true;
		}
		return false;
	}

	/**
		Dynamic arguments are not binding evidence, so `make<T>(e:Enum<T>, ...)` called with
		`Enum<Dynamic>` leaves `T` unbound (haxe.Unserializer's `unserializeEnum`). A result that
		uses such a `T` would stay Unknown and could not reach a Dynamic destination. Close a
		parameter that is still unbound, and that appears exactly where an argument supplies
		Dynamic, as Dynamic. Parameters with real evidence keep their binding.
	 */
	@:allow(TypedNamedCallPlan)
	static function closeWithDynamicEvidence(signature:TyFunSig, argTypes:Array<TyType>, methodTypeParameters:Array<TyTypeParameterId>,
			inferred:haxe.ds.StringMap<TyType>):Void {
		function visit(expected:TyType, actual:TyType):Void {
			if (expected == null || actual == null)
				return;
			expected = TyAliasExpansion.reveal(expected);
			actual = TyAliasExpansion.reveal(actual);
			final parameter = parameterIdentity(expected, methodTypeParameters);
			if (parameter != null) {
				if (actual.isDynamic() && !inferred.exists(parameter.getCanonicalKey()))
					inferred.set(parameter.getCanonicalKey(), actual);
				return;
			}
			if (expected.isNullable() || actual.isNullable()) {
				visit(expected.unwrapNull(), actual.unwrapNull());
				return;
			}
			final expectedArguments = expected.getTypeArguments();
			final actualArguments = actual.getTypeArguments();
			if (expectedArguments.length > 0
				&& expectedArguments.length == actualArguments.length
				&& sameTypeConstructor(expected, actual))
				for (position in 0...expectedArguments.length)
					visit(expectedArguments[position], actualArguments[position]);
		}
		for (argumentIndex in 0...argTypes.length) {
			final parameter = TyCallableSignature.argumentParameter(signature, argumentIndex);
			if (parameter != null)
				visit(parameter.type, argTypes[argumentIndex]);
		}
	}

	/**
		Close method parameters from the same evidence used for result specialization.
		The caller has already applied receiver arguments. Keep any remaining owner
		parameter identity: a method inside Box<T> can consume that exact T without
		turning it into an unconstrained Unknown context.
	 */
	public static function specializeParameters(declaration:TyDeclarationInfo, signature:TyFunSig, argTypes:Array<TyType>, index:TyperIndex,
			?applyBound:TyType->TyType):Array<TyType> {
		final parameters = declaration.getTypeParameterIds();
		final inferred = bindings(signature, argTypes, argTypes.length, inferableTypeParameters(declaration), index);
		if (inferred != null)
			closeFromBounds(declaration, signature, argTypes, inferred, index, applyBound);
		return [
			for (type in signature.getArgs())
				inferred == null || hasUnbound(type, parameters, inferred) ? TyType.unknown() : substitute(type, parameters, inferred)
		];
	}
}

/** Ranked call arguments for one bound check, with the slots that fix no type. **/
private class TyBoundArguments {
	public final types:Array<TyType>;

	/** `open[slot]` is true for an argument that fixes no type, such as `Open<T>` or an unchecked `cast null`. **/
	public final open:Array<Bool>;

	public function new(types:Array<TyType>, open:Array<Bool>) {
		this.types = types;
		this.open = open;
	}
}

/** What the arguments that reach one unbound method parameter say about its type. **/
private enum TyParameterEvidence {
	/** A concrete or unresolved argument: the parameter must be bound to pass its bounds. **/
	Constraining;

	/**
		No argument mentions it: it appears only in the result or in another parameter's bound.
		Upstream keeps it as a monomorph carrying its bounds; `closeUnreached` gives it those
		bounds where they are known (haxe_ocaml-lizyw).
	**/
	Unreached;

	/** Only Dynamic or open slots reach it: a dependent bound may close it. **/
	DynamicOnly;

	/** A `null` literal reaches it: upstream's nullable monomorph has already accepted its bounds. **/
	NullOnly;
}

/** A checked local call still needs fresh variables for its unbound parameters. */
enum TyLocalGenericBinding {
	Bound(callable:TyType, open:Array<TyTypeParameterId>);
	Rejected(message:String);
}
