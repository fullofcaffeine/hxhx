import haxe.ds.StringMap;

/** Assignment direction is distinct from the solver's exact unification relation. */
private enum StructuralDirection {
	Output;
	Input;
	Exact;
}

/** Only complete, directed comparisons can close a recursive proof already on this path. */
private typedef StructuralComparison = {
	final expected:String;
	final actual:String;
	final direction:StructuralDirection;
};

/** Coinductive cycle guard for `termValue` when unfolding a parameterized alias against a nominal or alias head. */
private typedef TermAliasComparison = {
	final expected:TyAliasDefinition;
	final actualKey:String;
	final direction:StructuralDirection;
};

/**
	Constrain a class value against a structural contract on a caller-owned fork.
	Member lookup uses declared owners and applied superclass types. The original
	allocation term remains nominal; its member views share the same variables.
	The caller commits only after every required member succeeds.
**/
function constrain(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType):Bool {
	return value(index, solver, actual, expected, Output, []);
}

/**
	Constrain `actual` against a structural `expected` term that may itself contain open solver
	variables (such as `Iterable<Open<A>>` instantiated for a direct generic call like
	`Lambda.array({ iterator: function() return dynIter })` or `Lambda.array(new DynIter())`).
	Commits bindings to `solver` only when every required member satisfies the contract.
**/
function constrainTerm(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyInferenceTerm):Bool {
	final candidate = solver.fork();
	if (!termValue(index, candidate, actual, expected, Output, [], [], []))
		return false;
	solver.commit(candidate);
	return true;
}

private function termCycleHeadKey(actual:TyInferenceTerm):Null<String> {
	return switch actual {
		case Nominal(identity, _): "nominal:" + identity.getCanonicalName();
		case Alias(definition, _): "alias:" + definition.getCanonicalName();
		case Known(type):
			final alias = type.getAliasDefinition();
			if (alias != null) {
				"alias:" + alias.getCanonicalName();
			} else {
				final identity = type.getNominalIdentity();
				identity == null ? null : "nominal:" + identity.getCanonicalName();
			}
		case _: null;
	};
}

/** Visit non-alias payload fields before recursive alias-bearing fields so payload variables bind first. */
private function sortedFieldIndices(wantedFields:Array<TyAnonymousField>):Array<Int> {
	final indices = [for (i in 0...wantedFields.length) i];
	indices.sort((left, right) -> {
		final a = TyAliasExpansion.containsApplication(wantedFields[left].type);
		final b = TyAliasExpansion.containsApplication(wantedFields[right].type);
		return a != b ? (a ? 1 : -1) : left - right;
	});
	return indices;
}

private function revealAliasTerm(definition:TyAliasDefinition, arguments:Array<TyInferenceTerm>):TyInferenceTerm {
	final parameters = definition.getParameterIds();
	final bindings = new StringMap<TyInferenceTerm>();
	for (i in 0...parameters.length)
		if (i < arguments.length)
			bindings.set(parameters[i].getCanonicalKey(), arguments[i]);
	return term(definition.getBody(), bindings);
}

private function revealTerm(input:TyInferenceTerm, solver:TyInferenceSolver):TyInferenceTerm {
	var current = solver.follow(input);
	final seen = new Array<TyAliasDefinition>();
	while (true) {
		switch current {
			case Known(type) if (type.getAliasDefinition() != null):
				final alias = type.getAliasDefinition();
				if (seen.indexOf(alias) >= 0)
					return current;
				seen.push(alias);
				current = TyInferenceSolver.fromType(TyAliasExpansion.reveal(type));
			case Alias(definition, arguments):
				if (seen.indexOf(definition) >= 0)
					return current;
				seen.push(definition);
				current = solver.follow(revealAliasTerm(definition, arguments));
			case _:
				return current;
		}
	}
}

private function termValue(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyInferenceTerm, direction:StructuralDirection,
		proof:Array<StructuralComparison>, seenAbstracts:Array<String>, termProof:Array<TermAliasComparison>, ?field:TyAnonymousField):Bool {
	actual = solver.follow(actual);
	expected = solver.follow(expected);
	// Same parameterized alias on both sides (including recursive aliases like `Node<T>`):
	// try direct argument unification before unfolding so recursive terms terminate cleanly.
	switch [actual, expected] {
		case [Alias(firstDef, firstArgs), Alias(secondDef, secondArgs)] if (firstDef == secondDef && firstArgs.length == secondArgs.length):
			if (constrainTerms(index, solver, actual, expected))
				return true;
		case [Known(actualType), Alias(expectedDef, expectedArgs)]
			if (actualType.getAliasDefinition() == expectedDef && actualType.getTypeArguments().length == expectedArgs.length):
			if (constrainTerms(index, solver, actual, expected))
				return true;
		case _:
	}
	// Coinductive cycle guard for unfolding a parameterized alias against a nominal class or a
	// distinct recursive typedef (`DynNode`, `BoxNode<T>`, `A2<Dynamic> <-> B2<Dynamic>`). Object
	// literals (`Structure`) return a null head key so every nested literal level is still checked.
	var nextTermProof = termProof;
	switch expected {
		case Alias(expectedDef, _):
			final actualKey = termCycleHeadKey(actual);
			if (actualKey != null) {
				for (entry in termProof)
					if (entry.expected == expectedDef && entry.actualKey == actualKey && entry.direction == direction)
						return true;
				nextTermProof = termProof.copy();
				nextTermProof.push({expected: expectedDef, actualKey: actualKey, direction: direction});
			}
		case _:
	}
	actual = revealTerm(actual, solver);
	expected = revealTerm(expected, solver);
	final expectedPreview = solver.preview(expected);
	if (!expectedPreview.hasUnknownComponent())
		return value(index, solver, actual, expectedPreview, direction, proof, field);
	switch expected {
		case Nullable(expectedInner):
			if (solver.preview(actual).isNullLiteral())
				return true;
			return switch actual {
				case Nullable(actualInner): termValue(index, solver, actualInner, expectedInner, direction, proof, seenAbstracts, nextTermProof, field);
				default: termValue(index, solver, actual, expectedInner, direction, proof, seenAbstracts, nextTermProof, field);
			};
		case _:
	}
	// When an iterator supplies Null<T> to an open method binder, keep the
	// wrapper on the binder. Binding just T would let another null wrap T twice.
	if (direction != Input && !expected.match(Variable(_)))
		switch actual {
			case Nullable(actualInner):
				return termValue(index, solver, actualInner, expected, direction, proof, seenAbstracts, nextTermProof, field);
			case _:
		}
	switch expected {
		case Variable(_):
			final actualPreview = solver.preview(actual);
			if (actualPreview.isDynamic()) {
				solver.observeDynamicUse(expected);
				return true;
			}
			if (actualPreview.isNullLiteral())
				return true;
			return constrainTerms(index, solver, actual, expected);
		case _:
	}
	switch actual {
		case Variable(_):
			return constrainTerms(index, solver, actual, expected);
		case _:
	}
	switch expected {
		case Structure(expectedFields, expectedSignature) if (direction != Input):
			if (solver.preview(actual).isDynamic()) {
				solver.observeDynamicUse(expected);
				return true;
			}
			final wantedFields = expectedSignature.getAnonymousFields();
			final fieldOrder = sortedFieldIndices(wantedFields);
			return switch actual {
				case Nominal(identity, arguments):
					final canonical = identity.getCanonicalName();
					final owner = index.getByFullName(canonical);
					if (owner == null)
						return false;
					final parameters = TyNominalApplication.parameterIds(owner);
					if (parameters.length != arguments.length)
						return false;
					final symbolic = TyType.nominal(identity, parameters.map(TyType.typeParameter));
					final bindings = new StringMap<TyInferenceTerm>();
					for (i in 0...parameters.length)
						bindings.set(parameters[i].getCanonicalKey(), arguments[i]);
					// Abstracts supply structures through declared `to` / `@:to` conversion views
					// (e.g. `ReadOnlyArray<T>` -> `Iterable<T>`, `Wrapped<T>` -> `T`).
					if (index.getAbstractByFullName(canonical) != null) {
						if (seenAbstracts.indexOf(canonical) >= 0)
							return false;
						final nextSeen = seenAbstracts.copy();
						nextSeen.push(canonical);
						for (view in TyAbstractConversionViews.outputs(index, symbolic)) {
							final viewCandidate = solver.fork();
							if (termValue(index, viewCandidate, term(view, bindings), expected, direction, proof, nextSeen, nextTermProof)) {
								solver.commit(viewCandidate);
								return true;
							}
						}
						return false;
					}
					for (wantedIndex in fieldOrder) {
						final wanted = wantedFields[wantedIndex];
						final supplied = member(index, symbolic, wanted.name, []);
						if (supplied == null || !memberRules(wanted, supplied, true))
							return false;
						var memberBindings = bindings;
						switch supplied.kind {
							case Method(methodParameters) if (methodParameters.length > 0):
								memberBindings = new StringMap<TyInferenceTerm>();
								for (key => bound in bindings)
									memberBindings.set(key, bound);
								for (parameter in methodParameters)
									memberBindings.set(parameter.getCanonicalKey(), solver.freshMethodParameter(parameter));
							case _:
						}
						if (!termValue(index, solver, term(supplied.type, memberBindings), expectedFields[wantedIndex], memberDirection(wanted), proof,
							seenAbstracts, nextTermProof, wanted))
							return false;
					}
					true;
				case Structure(actualFields, actualSignature):
					final supplied = actualSignature.getAnonymousFields();
					for (wantedIndex in fieldOrder) {
						final wanted = wantedFields[wantedIndex];
						var found = -1;
						for (i in 0...supplied.length)
							if (supplied[i].name == wanted.name)
								found = i;
						if (found < 0) {
							if (wanted.isOptional)
								continue;
							return false;
						}
						if (!memberRules(wanted, supplied[found], false)
							|| !termValue(index, solver, actualFields[found], expectedFields[wantedIndex], memberDirection(wanted), proof, seenAbstracts,
								nextTermProof, wanted))
							return false;
					}
					true;
				case _: constrainTerms(index, solver, actual, expected);
			};
		case Function(expectedArgs, expectedRet, expectedSignature):
			return switch actual {
				case Function(actualArgs, actualRet, actualSignature): final wanted = expectedSignature.getFunctionParameters(); final supplied = actualSignature.getFunctionParameters(); if (wanted.length != supplied.length) return false; for (i in 0...wanted.length) {
						if (wanted[i].isRest != supplied[i].isRest || (wanted[i].isOptional && !supplied[i].isOptional))
							return false;
						final argumentDirection = direction == Exact || wanted[i].isRest ? Exact : direction == Output ? Input : Output;
						if (!termValue(index, solver, actualArgs[i], expectedArgs[i], argumentDirection, proof, seenAbstracts, nextTermProof))
							return false;
					} expectedSignature.getFunctionReturn()
						.isVoid() && direction == Output || termValue(index, solver, actualRet, expectedRet, direction, proof, seenAbstracts, nextTermProof);
				case _:
					constrainTerms(index, solver, actual, expected);
			};
		case _:
	}
	final projected = direction == Input ? actual : TyInferenceNominalContext.view(index, actual, expectedPreview);
	return projected != null && constrainTerms(index, solver, projected, expected);
}

/** Exact binding discharges earlier field reads against real class members, without replacing the nominal identity with a record. */
function constrainExact(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType):Bool {
	return constrainTerms(index, solver, actual, TyInferenceSolver.fromType(expected));
}

/**
	Assign an inferred value to a nominal destination on a caller-owned fork, with the
	type-argument rules of `assignArguments` (Dynamic and anonymous arguments). Accepts an
	inferred Box<Array<T>> at Box<Dynamic> without erasing its Array shape.
 */
function constrainNominalAssignment(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType):Bool {
	if (expected.getNominalIdentity() != null)
		return assignArguments(index, solver, actual, expected, []);
	final revealed = TyAliasExpansion.revealNonNullable(expected);
	if (revealed.getNominalIdentity() != null)
		return constrainExact(index, solver, actual, expected) || assignArguments(index, solver, actual, revealed, []);
	return constrainExact(index, solver, actual, expected);
}

/**
	Whether a complete value assigns to the same nominal constructor through exact,
	structurally variant anonymous, or representation-preserving abstract type arguments
	(see `assignArguments`).
 */
function assignsNominalArguments(index:TyperIndex, expected:TyType, actual:TyType):Bool {
	final target = TyAliasExpansion.revealNonNullable(expected);
	final source = TyAliasExpansion.revealNonNullable(actual);
	if (target.hasUnknownComponent()
		|| source.hasUnknownComponent()
		|| target.getClassValueScheme() != null
		|| source.getClassValueScheme() != null
		|| target.getTypeArguments().length == 0
		|| !TyMethodGenericBinding.sameTypeConstructor(target, source))
		return false;
	return assignArguments(index, new TyInferenceSolver("variant-type-arguments"), TyInferenceSolver.fromType(source), target, []);
}

/**
	Whether two same-constructor nominal applications match elementwise through exact
	equality, `Dynamic`/`Null` destination admission, nested containers, or
	representation-preserving abstract header conversions (never executable `@:from`/`@:to`
	methods, `@:coreType` casts without underlying storage, or numeric widening).
 */
private function nominalArgumentsPreserveStorage(index:TyperIndex, target:TyType, source:TyType, depth:Int = 0, field:Bool = false):Bool {
	if (depth > 8 || target == null || source == null || index == null)
		return false;
	final revealedTarget = TyAliasExpansion.revealNonNullable(target);
	final revealedSource = TyAliasExpansion.revealNonNullable(source);
	final wanted = revealedTarget.getNominalIdentity();
	final supplied = revealedSource.getNominalIdentity();
	if (wanted == null || supplied == null || wanted.getCanonicalName() != supplied.getCanonicalName())
		return false;
	final targetArgs = revealedTarget.getTypeArguments();
	final sourceArgs = revealedSource.getTypeArguments();
	if (targetArgs.length == 0 || targetArgs.length != sourceArgs.length)
		return false;
	for (offset in 0...targetArgs.length) {
		final te = targetArgs[offset];
		final se = sourceArgs[offset];
		if (te.hasUnknownComponent() || se.hasUnknownComponent())
			return false;
		final teUnwrapped = TyAliasExpansion.revealNonNullable(te);
		final seUnwrapped = TyAliasExpansion.revealNonNullable(se);
		if (teUnwrapped.isDynamic())
			continue;
		if (!seUnwrapped.isDynamic()
			&& (TyAssignmentCompatibility.sameType(teUnwrapped, seUnwrapped) || TyInferenceSolver.typeEqual(te, se)))
			continue;
		if (field) {
			if (TyImplicitConversionPlan.storedHeader(index, teUnwrapped, seUnwrapped, false))
				continue;
		} else {
			final conversion = TyImplicitConversionPlan.select(index, teUnwrapped, seUnwrapped);
			if (conversion != null && conversion.isRepresentationPreservingAbstractConversion() && !conversion.isCoreTypeCast())
				continue;
		}
		if (!seUnwrapped.isDynamic() && nominalArgumentsPreserveStorage(index, teUnwrapped, seUnwrapped, depth + 1, field))
			continue;
		return false;
	}
	return true;
}

/**
	Bind a nominal value to `expected` with the type-argument rules of Haxe 4.3.7.

	- A Dynamic argument receives the original argument shape through a fresh variable. Its
	  Dynamic fallback applies only to holes left at seal, so later concrete evidence still wins
	  (`Box<Array<T>>` at `Box<Dynamic>`).
	- An anonymous argument is also a fresh variable during exact binding. The argument it
	  receives must then assign to the structure: upstream tries `type_eq` and then
	  `unify_with_variance`, which checks two structures as an assignment. So an array of
	  `{name:String}` literals is an `Array<{name:String, ?meta:Metadata}>`
	  (haxe.macro.ExprTools.map). Field types still compare exactly.
	- Other arguments, numeric ones included, keep exact unification.

	A failed assignment discards every new variable and fallback with its bindings.
 */
private function assignArguments(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType, proof:Array<StructuralComparison>):Bool {
	final candidate = solver.fork();
	final structures = new Array<{term:TyInferenceTerm, type:TyType}>();
	function context(type:TyType):TyInferenceTerm {
		if (type.isDynamic()) {
			final destination = candidate.fresh();
			candidate.observeDynamicUse(destination);
			return destination;
		}
		if (!type.hasUnknownComponent() && TyAliasExpansion.reveal(type).isAnonymous()) {
			final destination = candidate.fresh();
			structures.push({term: destination, type: type});
			return destination;
		}
		final identity = type.getNominalIdentity();
		return identity == null ? TyInferenceSolver.fromType(type) : Nominal(identity, type.getTypeArguments().map(context));
	}
	final target = context(expected);
	// An open nullable element can learn its content from a concrete
	// destination. Require the same invariant equality after binding.
	if (!constrainTerms(index, candidate, actual, target)
		&& !(candidate.preview(actual).hasUnknownComponent()
			&& candidate.constrainNullableInput(actual, target)
			&& TyInferenceSolver.typeEqual(candidate.preview(actual), expected))) {
		// Haxe 4.3.7 compares invariant type arguments with `type_eq`, which follows `Null`
		// (tUnification.ml:518-523; type arguments at :1085-1095): an `Array<Null<Int>>` is an
		// `Array<Int>`. Complete types bind nothing, so the exact binding may fall back to it,
		// or to elementwise representation-preserving abstract header conversions.
		final concrete = solver.preview(actual);
		return !concrete.hasUnknownComponent()
			&& !expected.hasUnknownComponent()
			&& (TyInferenceSolver.typeEqual(concrete, expected) || nominalArgumentsPreserveStorage(index, expected, concrete));
	}
	for (structure in structures) {
		// Compare the argument the variable received; a variable left open binds exactly.
		final received = switch candidate.follow(structure.term) {
			case Known(type) if (type.isAnonymous()): TyInferenceSolver.fromType(type);
			case term: term;
		};
		// Invariant type arguments reject Dynamic on the source side even when the destination
		// element is an anonymous structure (`Array<Dynamic>` must not assign to `Array<{a:Int}>`).
		if (TyAliasExpansion.revealNonNullable(candidate.preview(received)).isDynamic())
			return false;
		if (!value(index, candidate, received, structure.type, Exact, proof))
			return false;
	}
	solver.commit(candidate);
	return true;
}

/** Whether `expected` names a constructor with an anonymous type argument at any depth. */
private function hasStructuralArgument(expected:TyType):Bool {
	for (argument in expected.getTypeArguments())
		if (TyAliasExpansion.reveal(argument).isAnonymous() || hasStructuralArgument(argument))
			return true;
	return false;
}

/** Link existing inference terms while checking any nominal member requirements against their declarations. */
function constrainTerms(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyInferenceTerm):Bool {
	return solver.constrain(actual, expected, (receiver, name) -> inferredMember(index, receiver, name));
}

/**
	Expose a real member as generic-call evidence under the same access rules as assignment.
	This view does not prove compatibility. The caller must check the complete structure after inference.
 */
function argumentMember(index:TyperIndex, receiver:TyType, wanted:TyAnonymousField):Null<TyType> {
	final source = TyAliasExpansion.revealNonNullable(receiver);
	var supplied:Null<TyAnonymousField> = null;
	if (source.isAnonymous()) {
		for (field in source.getAnonymousFields())
			if (field.name == wanted.name)
				supplied = field;
	} else if (index != null)
		supplied = member(index, source, wanted.name, []);
	return supplied != null && memberRules(wanted, supplied, false) ? supplied.type : null;
}

/** Project declared member types through the receiver's existing variables, including inherited owner substitutions. */
function inferredMember(index:TyperIndex, receiver:TyInferenceTerm, name:String):Null<TyInferenceTerm> {
	if (index == null)
		return null;
	return switch receiver {
		case Nominal(identity, arguments):
			final owner = index.getByFullName(identity.getCanonicalName());
			if (owner == null)
				return null;
			final parameters = TyNominalApplication.parameterIds(owner);
			if (parameters.length != arguments.length)
				return null;
			final supplied = member(index, TyType.nominal(identity, parameters.map(TyType.typeParameter)), name, []);
			if (supplied == null)
				return null;
			switch supplied.kind {
				case Variable(_, getter, _) if (getter == "never" || getter == "null"): return null;
				case Method(binders) if (binders.length != 0): return null;
				case _:
			}
			final bindings = new StringMap<TyInferenceTerm>();
			for (i in 0...parameters.length)
				bindings.set(parameters[i].getCanonicalKey(), arguments[i]);
			term(supplied.type, bindings);
		case Known(type):
			final revealed = TyAliasExpansion.revealNonNullable(type);
			if (revealed.isAnonymous()) {
				final field = TyStructuralFieldRead.resolveField(revealed, name);
				if (field == null)
					return null;
				switch field.kind {
					case Variable(_, getter, _) if (getter == "never" || getter == "null"): return null;
					case Method(binders) if (binders.length != 0): return null;
					case _:
				}
				return TyInferenceSolver.fromType(TyStructuralFieldRead.readType(field));
			}
			if (revealed.getSemanticKey() == "primitive:String") {
				final stringOwner = index.getByFullName("String");
				if (stringOwner == null)
					return null;
				final supplied = member(index, TyType.nominal(stringOwner.getIdentity(), []), name, []);
				if (supplied == null)
					return null;
				switch supplied.kind {
					case Variable(_, getter, _) if (getter == "never" || getter == "null"): return null;
					case Method(binders) if (binders.length != 0): return null;
					case _:
				}
				return TyInferenceSolver.fromType(supplied.type);
			}
			null;
		case _: null;
	};
}

private function value(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType, direction:StructuralDirection,
		proof:Array<StructuralComparison>, ?field:TyAnonymousField):Bool {
	// Exact template equivalence is sufficient in either assignment direction.
	// Check before unfolding so growing applications retain their finite binders.
	switch actual {
		case Known(type) if (TyAliasEquivalence.equivalentApplications(expected, type)):
			return true;
		case Alias(actualDef, actualArgs) if (expected.getAliasDefinition() == actualDef
			&& actualArgs.length == expected.getTypeArguments().length):
			if (constrainTerms(index, solver, actual, TyInferenceSolver.fromType(expected)))
				return true;
		case _:
	}
	final preRevealActualHead = termCycleHeadKey(actual);
	expected = TyAliasExpansion.reveal(expected);
	actual = revealTerm(actual, solver);
	// Haxe 4.3.7 `type_eq` follows `Null` on either side outside null safety, so `Null<T>` and a
	// known `T` are equal in invariant positions too: a writable `tag:Null<Int>` field matches
	// `tag:Int` and `?tag:Int` (haxe.macro.ExprTools.map passes such an array as `EObjectDecl`).
	// A variable on the actual side keeps the nullable type it would bind.
	if (direction == Exact || (direction == Output && !expected.isDynamic() && solver.follow(actual).match(Nullable(_)))) {
		final actualInner:Null<TyInferenceTerm> = switch solver.follow(actual) {
			case Nullable(inner): inner;
			case Known(type) if (type.isNullable()): TyInferenceSolver.fromType(type.unwrapNull());
			case _: null;
		};
		if (actualInner != null && expected.isNullable())
			return value(index, solver, actualInner, expected.unwrapNull(), direction, proof, field);
		if (actualInner != null && !expected.isNullable())
			return value(index, solver, actualInner, expected, direction, proof, field);
		if (actualInner == null && expected.isNullable() && !solver.preview(actual).hasUnknownComponent())
			return value(index, solver, actual, expected.unwrapNull(), direction, proof, field);
	}
	// An omitted callback input that is still a variable (it may carry field requirements, as in
	// `function(h) return h.name == "x"`) takes the type the selected parameter supplies, as a
	// Haxe 4.3.7 monomorph does; the solver checks the requirements (sys.Http's Lambda.exists).
	if (direction == Input && !expected.hasUnknownComponent())
		switch solver.follow(actual) {
			case Variable(_):
				final candidate = solver.fork();
				if (constrainExact(index, candidate, actual, expected)) {
					solver.commit(candidate);
					return true;
				}
			case _:
		}
	final preview = solver.preview(actual);
	if (!expected.hasUnknownComponent()) {
		final expectedKey = expected.getSemanticKey();
		if (!preview.hasUnknownComponent()) {
			final actualKey = preview.getSemanticKey();
			if (expectedKey == actualKey || TyAliasEquivalence.equivalentTypes(expected, preview))
				return true;
			if (field != null && field.kind.match(Variable(_, _, _))) {
				final target = TyAliasExpansion.revealNonNullable(direction == Input ? preview : expected);
				final source = TyAliasExpansion.revealNonNullable(direction == Input ? expected : preview);
				if (TyImplicitConversionPlan.storedHeader(index, target, source, direction != Exact)
					|| nominalArgumentsPreserveStorage(index, target, source, 0, true))
					return true;
			}
			for (ancestor in proof)
				if (ancestor.expected == expectedKey && ancestor.actual == actualKey && ancestor.direction == direction)
					return true;
			final nextProof = proof.copy();
			nextProof.push({expected: expectedKey, actual: actualKey, direction: direction});
			proof = nextProof;
		} else if (preRevealActualHead != null) {
			for (ancestor in proof)
				if (ancestor.expected == expectedKey && ancestor.actual == preRevealActualHead && ancestor.direction == direction)
					return true;
			final nextProof = proof.copy();
			nextProof.push({expected: expectedKey, actual: preRevealActualHead, direction: direction});
			proof = nextProof;
		}
	}
	if (expected.isAnonymous() && direction != Input) {
		// In Haxe 4.3.7, `Dynamic` satisfies any anonymous structure contract in both output
		// (assigning/returning a structure) and exact (mutable field) positions, including
		// explicit `():Dynamic` return fields and nominal classes whose method returns `Dynamic`
		// (for example `class DynIterable { public function iterator():Dynamic ... }`).
		if (preview.isDynamic())
			return true;
		final wantedFields = expected.getAnonymousFields();
		wantedFields.sort((left, right) -> {
			final a = TyAliasExpansion.containsApplication(left.type);
			final b = TyAliasExpansion.containsApplication(right.type);
			return a != b ? (a ? 1 : -1) : left.name < right.name ? -1 : left.name > right.name ? 1 : 0;
		});
		return switch actual {
			case Nominal(identity, arguments):
				final owner = index.getByFullName(identity.getCanonicalName());
				if (owner == null)
					return false;
				final parameters = TyNominalApplication.parameterIds(owner);
				if (parameters.length != arguments.length)
					return false;
				final symbolic = TyType.nominal(identity, parameters.map(TyType.typeParameter));
				final bindings = new StringMap<TyInferenceTerm>();
				for (i in 0...parameters.length)
					bindings.set(parameters[i].getCanonicalKey(), arguments[i]);
				for (wanted in wantedFields) {
					final supplied = member(index, symbolic, wanted.name, []);
					if (supplied == null || !memberRules(wanted, supplied, true))
						return false;
					// Haxe 4.3.7 gives the class method's own type parameters fresh monomorphs and keeps
					// the structure method's parameters rigid (tUnification.ml, lines 737-745), so
					// `[1]` satisfies `{function map<T>(s:Int->T):Array<T>;}`.
					var memberBindings = bindings;
					switch supplied.kind {
						case Method(parameters) if (parameters.length > 0):
							memberBindings = new StringMap<TyInferenceTerm>();
							for (key => bound in bindings)
								memberBindings.set(key, bound);
							for (parameter in parameters)
								memberBindings.set(parameter.getCanonicalKey(), solver.freshMethodParameter(parameter));
						case _:
					}
					if (!value(index, solver, term(supplied.type, memberBindings), wanted.type, memberDirection(wanted), proof, wanted))
						return false;
				}
				true;
			case Structure(fields, signature):
				final supplied = signature.getAnonymousFields();
				var exact = direction == Exact && wantedFields.length == supplied.length;
				if (exact)
					for (item in supplied)
						if (wantedFields.filter(w -> w.name == item.name).length == 0)
							exact = false;
				for (wanted in wantedFields) {
					var found = -1;
					for (i in 0...supplied.length)
						if (supplied[i].name == wanted.name)
							found = i;
					if (found < 0) {
						if (wanted.isOptional)
							continue;
						return false;
					}
					// Invariant arguments compare equal shapes by accessor, treating final as a never setter.
					if (!memberRules(wanted, supplied[found], false, exact)
						|| !value(index, solver, fields[found], wanted.type, exact ? Exact : memberDirection(wanted), proof, wanted))
						return false;
				}
				true;
			case _: constrainExact(index, solver, actual, expected);
		};
	}
	if (expected.isFunction())
		switch actual {
			case Function(arguments, result, signature):
				final wanted = expected.getFunctionParameters();
				final supplied = signature.getFunctionParameters();
				if (wanted.length != supplied.length)
					return false;
				for (i in 0...wanted.length) {
					if (wanted[i].isRest != supplied[i].isRest || (wanted[i].isOptional && !supplied[i].isOptional))
						return false;
					final argumentDirection = direction == Exact || wanted[i].isRest ? Exact : direction == Output ? Input : Output;
					if (!value(index, solver, arguments[i], wanted[i].type, argumentDirection, proof))
						return false;
				}
				return expected.getFunctionReturn().isVoid()
					&& direction == Output
					|| value(index, solver, result, expected.getFunctionReturn(), direction, proof);
			case _:
		}
	// Unifying an open function-return monomorph (or a published `?` return from another method,
	// such as `()->?`) with a `Dynamic` output succeeds without binding that monomorph to `Dynamic`,
	// matching Haxe 4.3.7. A nullable result can also contain an open variable shared
	// with a captured local. A later concrete use must still be able to bind it.
	if (expected.isDynamic() && direction == Output && switch solver.follow(actual) {
			case Variable(identity): identity.kind == OpenFunctionResult;
			case Known(type): type.isUnknown();
			case Nullable(_): TyAssignmentCompatibility.classify(expected, preview, Unchecked) == Compatible;
			case _: false;
		})
		return true;
	final concrete = solver.preview(actual);
	if (!concrete.hasUnknownComponent()) {
		// These field values supply no binding of their own when another
		// use has fixed the receiver's element type.
		if (direction == Exact && field != null && (concrete.isDynamic() || concrete.isNullLiteral()))
			return true;
		if (direction == Exact)
			return TyAliasEquivalence.equivalentTypes(concrete, expected)
				|| (hasStructuralArgument(expected) && assignArguments(index, solver, actual, expected, proof));
		final compatibility = direction == Output ? TyAssignmentCompatibility.classify(expected, concrete,
			Unchecked) : TyAssignmentCompatibility.classify(concrete, expected, Unchecked);
		if (compatibility != Unknown)
			return compatibility == Compatible;
		// Callback inputs reverse nominal assignment as well as primitive
		// assignment: a function accepting Base can serve a Child caller.
		if (direction == Input && !expected.hasUnknownComponent())
			return value(index, solver, TyInferenceSolver.fromType(expected), concrete, Output, proof);
	}
	final projected = direction == Input ? actual : TyInferenceNominalContext.view(index, actual, expected);
	return projected != null
		&& (constrainExact(index, solver, projected, expected)
			|| (direction != Input && hasStructuralArgument(expected) && assignArguments(index, solver, projected, expected, proof)));
}

/** Mutable fields require matching storage. A write-only field reverses the value direction. */
private function memberDirection(field:TyAnonymousField):StructuralDirection {
	return switch field.kind {
		case Variable(finalField, getter, setter):
			if (finalField || setter == "never" || setter == "null") Output; else if (getter == "never" || getter == "null") Input; else Exact;
		default: Output;
	};
}

private function access(mode:String):String
	return mode.length == 0 ? "default" : mode;

/**
	A writable function field is not a method, and nominal optional fields still require a real member.
	`instantiatesSupplied`: the caller gives a supplied class method's own type parameters fresh
	variables, so generic methods compare by type there; a structure's generic methods do not match yet.
**/
private function memberRules(wanted:TyAnonymousField, supplied:TyAnonymousField, instantiatesSupplied:Bool, exact:Bool = false):Bool {
	if (supplied.visibility != Public)
		return false;
	return switch [wanted.kind, supplied.kind] {
		case [Method(first), Method(second)]: instantiatesSupplied || first.length == 0 && second.length == 0;
		// A public writable function value can supply a method contract. The
		// reverse direction cannot grant write access to an ordinary method,
		// while a read-only `(default, never)` / `(default, null)` field accepts one
		// (matching Haxe 4.3.7; `final` fields remain rejected for methods).
		case [Method(parameters), Variable(false, getter, setter)]: parameters.length == 0 && supplied.type.isFunction() && access(getter) == "default" && access(setter) == "default";
		case [Variable(false, wantedGet, wantedSet), Method(second)]
			if ((wantedSet == "never" || wantedSet == "null") && (access(wantedGet) == "default" || access(wantedGet) == "dynamic")): instantiatesSupplied || second.length == 0;
		case [
			Variable(wantedFinal, wantedGet, wantedSet),
			Variable(suppliedFinal, suppliedGet, suppliedSet)
		]: (wantedGet == "never" || wantedGet == "null" || access(wantedGet) == access(suppliedGet)) && switch wantedSet {
			case _ if (wantedFinal): exact || suppliedFinal || suppliedSet == "never";
			case "never": true;
			case "null": !suppliedFinal;
			case _: !suppliedFinal && access(wantedSet) == access(suppliedSet);
			};
		case _: false;
	};
}

/** Resolve and substitute one real member; inherited class binders remain tied to the original receiver. */
private function member(index:TyperIndex, receiver:TyType, name:String, seen:Array<String>):Null<TyAnonymousField> {
	final identity = receiver.getNominalIdentity();
	if (identity == null || seen.indexOf(identity.getCanonicalName()) >= 0)
		return null;
	final provider = index.getByFullName(identity.getCanonicalName());
	// Only class declarations own these superclass and instance-member contracts.
	if (provider == null || !Std.isOfType(provider, TyClassInfo))
		return null;
	final owner:TyClassInfo = cast provider;
	if (owner.getTypeParameterIds().length != receiver.getTypeArguments().length)
		return null;
	final bindings = TyTypeSubstitution.bind(owner.getTypeParameterIds(), receiver.getTypeArguments(), owner.getFullName());
	final methods = owner.instanceMethodCandidates(name);
	if (methods.length > 0) {
		if (methods.length != 1 || name == "new")
			return null;
		final declaration = owner.declarationForSignature(methods[0]);
		if (declaration == null || !declaration.getIsPublic())
			return null;
		final signature = index.getMethodBodyResults().signature(declaration);
		final effective = TyCallableSignature.fromDeclaration(declaration, signature).getFunctionType();
		return {
			name: name,
			type: TyTypeSubstitution.apply(effective, bindings),
			kind: Method(declaration.getTypeParameterIds()),
			isOptional: false,
			visibility: Public,
			metadata: declaration.getMetadata(),
			position: declaration.getPosition()
		};
	}
	final field = owner.fieldInfo(name);
	if (field != null) {
		if (field.getIsStatic() || !field.getIsPublic())
			return null;
		return {
			name: name,
			type: TyTypeSubstitution.apply(index.getFieldInitializerTypes().result(field), bindings),
			kind: Variable(field.getIsFinal(), field.getPropertyGet(), field.getPropertySet()),
			isOptional: false,
			visibility: Public,
			metadata: [],
			position: HxPos.unknown()
		};
	}
	final parent = owner.getSuperType();
	return parent == null ? null : member(index, TyTypeSubstitution.apply(parent, bindings), name, seen.concat([owner.getFullName()]));
}

/** Resolve one public static member of a concrete class declaration for `Class` structural assignment (`var t:TD = C`). */
private function staticMember(index:TyperIndex, owner:TyClassInfo, name:String):Null<TyAnonymousField> {
	final methods = owner.staticMethodCandidates(name);
	if (methods.length > 0) {
		if (methods.length != 1)
			return null;
		final declaration = owner.declarationForSignature(methods[0]);
		if (declaration == null || !declaration.getIsPublic() || declaration.getIsEnumConstructor())
			return null;
		final signature = index.getMethodBodyResults().signature(declaration);
		final effective = TyCallableSignature.fromDeclaration(declaration, signature).getFunctionType();
		return {
			name: name,
			type: effective,
			kind: Method(declaration.getTypeParameterIds()),
			isOptional: false,
			visibility: Public,
			metadata: declaration.getMetadata(),
			position: declaration.getPosition()
		};
	}
	final field = owner.fieldInfo(name);
	if (field != null && field.getIsStatic() && field.getIsPublic()) {
		return {
			name: name,
			type: index.getFieldInitializerTypes().result(field),
			kind: Variable(field.getIsFinal(), field.getPropertyGet(), field.getPropertySet()),
			isOptional: false,
			visibility: Public,
			metadata: [],
			position: HxPos.unknown()
		};
	}
	return null;
}

/**
	Whether an un-erased class value `C` (or statics alias `var s = C`) satisfies an anonymous
	structural type via its public static methods and fields (`var t:{function f(v:Int):String;} = C`).
	Erased `Class<C>` values do not carry this permission in Haxe 4.3.7.
**/
function staticClassSatisfies(index:TyperIndex, owner:Null<TyNominalInfo>, expected:TyType):Bool {
	if (index == null || owner == null || expected == null || !Std.isOfType(owner, TyClassInfo))
		return false;
	final cls:TyClassInfo = cast owner;
	if (cls.getIsInterface() || cls.getIsEnum())
		return false;
	final target = TyAliasExpansion.revealNonNullable(expected);
	if (!target.isAnonymous() || target.hasUnknownComponent())
		return false;
	final solver = new TyInferenceSolver("static-class-structural");
	final wantedFields = target.getAnonymousFields();
	for (wanted in wantedFields) {
		final supplied = staticMember(index, cls, wanted.name);
		if (supplied == null) {
			if (wanted.isOptional)
				continue;
			return false;
		}
		if (!memberRules(wanted, supplied, true))
			return false;
		final memberBindings = new StringMap<TyInferenceTerm>();
		switch supplied.kind {
			case Method(parameters) if (parameters.length > 0):
				for (parameter in parameters)
					memberBindings.set(parameter.getCanonicalKey(), solver.freshMethodParameter(parameter));
			case _:
		}
		if (!value(index, solver, term(supplied.type, memberBindings), wanted.type, memberDirection(wanted), [], wanted))
			return false;
	}
	return true;
}

/** Substitute owner variables through nested records and callables without materializing unsolved values. */
private function term(type:TyType, bindings:StringMap<TyInferenceTerm>):TyInferenceTerm {
	final parameter = type.getTypeParameterIdentity();
	if (parameter != null && bindings.exists(parameter.getCanonicalKey()))
		return bindings.get(parameter.getCanonicalKey());
	final alias = type.getAliasDefinition();
	if (alias != null && type.getTypeArguments().length > 0)
		return Alias(alias, type.getTypeArguments().map(child -> term(child, bindings)));
	if (type.isNullable())
		return Nullable(term(type.unwrapNull(), bindings));
	if (type.isFunction())
		return Function(type.getFunctionArguments().map(child -> term(child, bindings)), term(type.getFunctionReturn(), bindings), type);
	if (type.isAnonymous())
		return Structure(type.getAnonymousFieldTypes().map(child -> term(child, bindings)), type);
	final identity = type.getNominalIdentity();
	return identity == null ? Known(type) : Nominal(identity, type.getTypeArguments().map(child -> term(child, bindings)));
}
