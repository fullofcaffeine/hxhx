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

/**
	Constrain a class value against a structural contract on a caller-owned fork.
	Member lookup uses declared owners and applied superclass types. The original
	allocation term remains nominal; its member views share the same variables.
	The caller commits only after every required member succeeds.
**/
function constrain(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType):Bool {
	return value(index, solver, actual, expected, Output, []);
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
	if (expected.getNominalIdentity() == null)
		return constrainExact(index, solver, actual, expected);
	return assignArguments(index, solver, actual, expected, []);
}

/**
	Whether a complete value assigns to the same nominal constructor through exact or
	structurally variant anonymous type arguments (see `assignArguments`).
 */
function assignsNominalArguments(index:TyperIndex, expected:TyType, actual:TyType):Bool {
	final target = expected.unwrapNull();
	final source = actual.unwrapNull();
	if (target.hasUnknownComponent()
		|| source.hasUnknownComponent()
		|| target.getTypeArguments().length == 0
		|| !TyMethodGenericBinding.sameTypeConstructor(target, source))
		return false;
	return assignArguments(index, new TyInferenceSolver("variant-type-arguments"), TyInferenceSolver.fromType(source), target, []);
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
	if (!constrainTerms(index, candidate, actual, context(expected))) {
		// Haxe 4.3.7 compares invariant type arguments with `type_eq`, which follows `Null`
		// (tUnification.ml:518-523; type arguments at :1085-1095): an `Array<Null<Int>>` is an
		// `Array<Int>`. Complete types bind nothing, so the exact binding may fall back to it.
		final concrete = solver.preview(actual);
		return !concrete.hasUnknownComponent() && !expected.hasUnknownComponent() && TyInferenceSolver.typeEqual(concrete, expected);
	}
	for (structure in structures) {
		// Compare the argument the variable received; a variable left open binds exactly.
		final received = switch candidate.follow(structure.term) {
			case Known(type) if (type.isAnonymous()): TyInferenceSolver.fromType(type);
			case term: term;
		};
		if (!value(index, candidate, received, structure.type, Output, proof))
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
		case _: null;
	};
}

private function value(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType, direction:StructuralDirection,
		proof:Array<StructuralComparison>):Bool {
	// Exact template equivalence is sufficient in either assignment direction.
	// Check before unfolding so growing applications retain their finite binders.
	switch actual {
		case Known(type) if (TyAliasEquivalence.equivalentApplications(expected, type)):
			return true;
		case _:
	}
	expected = TyAliasExpansion.reveal(expected);
	actual = switch actual {
		case Known(type) if (type.getAliasDefinition() != null): TyInferenceSolver.fromType(TyAliasExpansion.reveal(type));
		case _: actual;
	};
	// Haxe 4.3.7 `type_eq` follows `Null` on either side outside null safety, so `Null<T>` and a
	// known `T` are equal in invariant positions too: a writable `tag:Null<Int>` field matches
	// `tag:Int` and `?tag:Int` (haxe.macro.ExprTools.map passes such an array as `EObjectDecl`).
	// A variable on the actual side keeps the nullable type it would bind.
	if (direction == Exact) {
		final actualInner:Null<TyInferenceTerm> = switch solver.follow(actual) {
			case Nullable(inner): inner;
			case Known(type) if (type.isNullable()): TyInferenceSolver.fromType(type.unwrapNull());
			case _: null;
		};
		if (actualInner != null && !expected.isNullable())
			return value(index, solver, actualInner, expected, direction, proof);
		if (actualInner == null && expected.isNullable() && !solver.preview(actual).hasUnknownComponent())
			return value(index, solver, actual, expected.unwrapNull(), direction, proof);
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
	if (!preview.hasUnknownComponent() && !expected.hasUnknownComponent()) {
		final expectedKey = expected.getSemanticKey();
		final actualKey = preview.getSemanticKey();
		if (expectedKey == actualKey || TyAliasEquivalence.equivalentTypes(expected, preview))
			return true;
		for (ancestor in proof)
			if (ancestor.expected == expectedKey && ancestor.actual == actualKey && ancestor.direction == direction)
				return true;
		proof = proof.concat([{expected: expectedKey, actual: actualKey, direction: direction}]);
	}
	if (expected.isAnonymous() && direction != Input) {
		final wantedFields = expected.getAnonymousFields();
		if (!preview.hasUnknownComponent() && !expected.hasUnknownComponent())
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
					if (!value(index, solver, term(supplied.type, memberBindings), wanted.type, memberDirection(wanted), proof))
						return false;
				}
				true;
			case Structure(fields, signature):
				final supplied = signature.getAnonymousFields();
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
					if (!memberRules(wanted, supplied[found], false)
						|| !value(index, solver, fields[found], wanted.type, memberDirection(wanted), proof))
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
	// matching Haxe 4.3.7. A concrete output such as `Int` still falls through and binds it.
	if (expected.isDynamic() && direction == Output && switch solver.follow(actual) {
			case Variable(identity): identity.kind == OpenFunctionResult;
			case Known(type): type.isUnknown();
			case _: false;
		})
		return true;
	final concrete = solver.preview(actual);
	if (!concrete.hasUnknownComponent()) {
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

/** Mutable fields require exact value types; methods and read-only fields provide output values. */
private function memberDirection(field:TyAnonymousField):StructuralDirection {
	return switch field.kind {
		case Method(_): Output;
		case Variable(finalField, _, setter): finalField || setter == "never" || setter == "null" ? Output : Exact;
	};
}

private function access(mode:String):String
	return mode.length == 0 ? "default" : mode;

/**
	A writable function field is not a method, and nominal optional fields still require a real member.
	`instantiatesSupplied`: the caller gives a supplied class method's own type parameters fresh
	variables, so generic methods compare by type there; a structure's generic methods do not match yet.
**/
private function memberRules(wanted:TyAnonymousField, supplied:TyAnonymousField, instantiatesSupplied:Bool):Bool {
	if (supplied.visibility != Public)
		return false;
	return switch [wanted.kind, supplied.kind] {
		case [Method(first), Method(second)]: instantiatesSupplied || first.length == 0 && second.length == 0;
		// A public writable function value can supply a method contract. The
		// reverse direction cannot grant write access to an ordinary method.
		case [Method(parameters), Variable(false, getter, setter)]: parameters.length == 0 && supplied.type.isFunction() && access(getter) == "default" && access(setter) == "default";
		case [
			Variable(wantedFinal, wantedGet, wantedSet),
			Variable(suppliedFinal, suppliedGet, suppliedSet)
		]: access(wantedGet) == access(suppliedGet) && (wantedFinal
			|| wantedSet == "never"
			|| wantedSet == "null"
			|| !suppliedFinal
			&& access(wantedSet) == access(suppliedSet));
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

/** Substitute owner variables through nested records and callables without materializing unsolved values. */
private function term(type:TyType, bindings:StringMap<TyInferenceTerm>):TyInferenceTerm {
	final parameter = type.getTypeParameterIdentity();
	if (parameter != null && bindings.exists(parameter.getCanonicalKey()))
		return bindings.get(parameter.getCanonicalKey());
	if (type.isNullable())
		return Nullable(term(type.unwrapNull(), bindings));
	if (type.isFunction())
		return Function(type.getFunctionArguments().map(child -> term(child, bindings)), term(type.getFunctionReturn(), bindings), type);
	if (type.isAnonymous())
		return Structure(type.getAnonymousFieldTypes().map(child -> term(child, bindings)), type);
	final identity = type.getNominalIdentity();
	return identity == null ? Known(type) : Nominal(identity, type.getTypeArguments().map(child -> term(child, bindings)));
}
