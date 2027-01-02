/** Use the declared String members for structural checks while preserving the primitive operand in call bindings. */
function memberSource(index:TyperIndex, source:TyType):TyType {
	if (index != null && source.getSemanticKey() == "primitive:String")
		switch index.getByFullName("String") {
			case null:
			case provider:
				return TyType.nominal(provider.getIdentity(), []);
		}
	return source;
}

/**
	A stored structural value may contain additional fields. A fresh object literal
	uses its expected record shape, so extra literal fields are a source error.
	Keep this source rule separate from the shared member compatibility proof.
 */
function literalFits(expression:HxExpr, expected:TyType):Bool {
	final target = TyAliasExpansion.revealNonNullable(expected);
	if (!target.isAnonymous() || target.getAnonymousFieldNames().length == 0)
		return true;
	return switch expression {
		case EParenthesized(inner, _) | EPrivateAccess(inner, _): literalFits(inner, expected);
		case ETernary(_, a, b) | ESourceIf(_, a, b, _): literalFits(a, expected) && (b == null || literalFits(b, expected));
		case EAnon(names, values):
			final fields = target.getAnonymousFieldNames();
			final types = target.getAnonymousFieldTypes();
			for (index in 0...names.length) {
				final selected = fields.indexOf(names[index]);
				if (selected < 0 && !HxLexer.isIdentifierKey(names[index]))
					continue;
				if (selected < 0 || !literalFits(values[index], types[selected]))
					return false;
			}
			true;
		case _: true;
	};
}

/**
	Reuse the typed member relation for complete record/class operands in the
	caller's unchecked null policy. Nullable wrappers do not change the underlying
	field contract. Keep null literals and other categories with their normal checker.
	An abstract value is nominal: it reaches a record only through its declared
	`to` conversions, so its compatibility belongs to the conversion planner.
 */
function compatibility(index:TyperIndex, expected:TyType, actual:TyType, ?parameters:Array<TyTypeParameterId>):Null<TyCallArgumentCompatibility> {
	var target = TyAliasExpansion.revealNonNullable(expected);
	final actualValue = TyAliasExpansion.revealNonNullable(actual);
	final source = target.isAnonymous() ? memberSource(index, actualValue) : actualValue;
	if (source.isAnonymous() && TyImplicitConversionPlan.satisfiesParameterizedDynamic(index, target, source))
		return Compatible;
	final sourceIdentity = source.getNominalIdentity();
	final generic = parameters != null && parameters.length > 0;
	final isAbstract = sourceIdentity != null && index != null && index.getAbstractByFullName(sourceIdentity.getCanonicalName()) != null;
	// A record or nominal type whose fields/type arguments still hold open types (`{args: [], ret: null}`
	// stored in a local, `{iterator: function() return dynIter}` passed to `Lambda.array`, or
	// `Array<?>` / `Wrapped<Array<?>>` passed to `Lambda.count`) unifies like upstream's monomorphs:
	// each open leaf (`Unknown`, `Dynamic`, or `null`) binds to the parameter's field type
	// (`FFun(func)` in upstream tests/unit UnitBuilder.hx, haxe_ocaml-u5s68; `utest.Assert` iterable
	// checks, haxe_ocaml-9sj5p.8). Opening only those leaf holes is sound for generic calls as well:
	// `TyMethodGenericBinding.structuralArgument` already binds concrete method type parameters and
	// rejects conflicting concrete bindings first, while `openComponents` preserves outer
	// nominal/function/record shapes so `TyStructuralConstraint.constrain` still rejects missing
	// fields, wrong concrete types, wrong arities, and non-matching nominal classes.
	final openSource = (source.isAnonymous() || (sourceIdentity != null && !isAbstract)) && hasOpenComponent(source);
	// An abstract argument supplies a structure through a declared `to` type, which keeps the
	// storage: `Foo<Array<Int>>` declared `to T` is an `Iterable<Int>` (haxe_ocaml-uyvpx).
	if (target.isAnonymous() && isAbstract) {
		for (view in TyAbstractConversionViews.declaredOutputs(index, source))
			if (view.getSemanticKey() != source.getSemanticKey() && compatibility(index, expected, view, parameters) == Compatible)
				return Compatible;
	}
	// An open anonymous record (e.g. `Map<Int, {pack:Array<String>, params:Array<Unknown>, sub:Null}>`)
	// satisfies an identical parameter shape reflexively.
	if (target.isAnonymous()
		&& source.isAnonymous()
		&& !target.hasUnresolvedComponent()
		&& target.getSemanticKey() == source.getSemanticKey())
		return Compatible;
	if (!target.isAnonymous()
		|| target.hasUnknownComponent()
		|| (source.hasUnknownComponent() && !openSource)
		|| (!source.isAnonymous() && sourceIdentity == null)
		|| isAbstract)
		return null;
	if (generic) {
		final inferred = TyMethodGenericBinding.structuralArgument(target, source, parameters, index);
		if (inferred == null)
			return Incompatible;
		target = inferred;
	}
	final solver = new TyInferenceSolver('structural-call-argument');
	final sourceTerm = openSource ? openComponents(solver, source) : TyInferenceSolver.fromType(source);
	if (generic && (target.hasUnknownComponent() || hasMethodParameter(target, parameters))) {
		final targetTerm = openTarget(solver, expected.unwrapNull(), parameters, new haxe.ds.StringMap<TyInferenceTerm>());
		return TyStructuralConstraint.constrainTerm(index, solver, sourceTerm, targetTerm) ? Compatible : Incompatible;
	}
	return TyStructuralConstraint.constrain(index, solver, sourceTerm, target) ? Compatible : Incompatible;
}

/** During alignment the receiver's unknowns have no solver identity yet.
	Check the shape privately. The candidate must still solve the shared
	receiver variables and score the resulting signature before selection. */
function fitsOpenReceiver(index:TyperIndex, expected:TyType, actual:TyType):Bool {
	final target = TyAliasExpansion.revealNonNullable(expected);
	if (!target.isAnonymous() || !target.hasUnknownComponent())
		return false;
	final source = TyAliasExpansion.revealNonNullable(actual);
	if (!source.isAnonymous() && source.getNominalIdentity() == null)
		return false;
	final solver = new TyInferenceSolver("open-structural-receiver");
	final sourceTerm = hasOpenComponent(source) ? openComponents(solver, source) : TyInferenceSolver.fromType(source);
	// Keep recursive applications visible to the structural solver's cycle guard.
	return TyStructuralConstraint.constrainTerm(index, solver, sourceTerm, openComponents(solver, expected.unwrapNull()));
}

private function hasMethodParameter(type:TyType, parameters:Array<TyTypeParameterId>):Bool {
	for (identity in TyTypeSubstitution.parameterIdentities(type))
		for (owned in parameters)
			if (owned.equals(identity))
				return true;
	return false;
}

/**
	Build a solver-owned target term for a generic structural parameter whose bindings still contain
	open/unbound method parameters (e.g. `Node<T>` against `BoxNode<Unknown>` or `DynNode`), keeping
	parameterized typedef applications as `Alias` terms so coinductive proofs in `constrainTerm` work.
**/
private function openTarget(solver:TyInferenceSolver, type:TyType, parameters:Array<TyTypeParameterId>,
		bindings:haxe.ds.StringMap<TyInferenceTerm>):TyInferenceTerm {
	final parameter = type.getTypeParameterIdentity();
	if (parameter != null)
		for (owned in parameters)
			if (owned.equals(parameter)) {
				final key = owned.getCanonicalKey();
				var bound = bindings.get(key);
				if (bound == null) {
					bound = solver.fresh();
					bindings.set(key, bound);
				}
				return bound;
			}
	final alias = type.getAliasDefinition();
	if (alias != null && type.getTypeArguments().length > 0)
		return Alias(alias, type.getTypeArguments().map(arg -> openTarget(solver, arg, parameters, bindings)));
	if (type.isNullable())
		return Nullable(openTarget(solver, type.unwrapNull(), parameters, bindings));
	if (type.isFunction())
		return Function(type.getFunctionArguments().map(arg -> openTarget(solver, arg, parameters, bindings)),
			openTarget(solver, type.getFunctionReturn(), parameters, bindings), type);
	if (type.isAnonymous())
		return Structure(type.getAnonymousFieldTypes().map(field -> openTarget(solver, field, parameters, bindings)), type);
	final identity = type.getNominalIdentity();
	return identity == null ? Known(type) : Nominal(identity, type.getTypeArguments().map(arg -> openTarget(solver, arg, parameters, bindings)));
}

/** Whether `type` holds a component that `openComponents` opens: an unknown, `Dynamic`, or a `null` literal. */
private function hasOpenComponent(type:TyType):Bool {
	if (type.isUnknown() || type.isDynamic() || type.isNullLiteral())
		return true;
	if (type.getAliasDefinition() != null && type.getTypeArguments().length > 0)
		return type.getTypeArguments().filter(hasOpenComponent).length > 0;
	if (type.isNullable())
		return hasOpenComponent(type.unwrapNull());
	if (type.isFunction())
		return type.getFunctionArguments().filter(hasOpenComponent).length > 0 || hasOpenComponent(type.getFunctionReturn());
	if (type.isAnonymous())
		return type.getAnonymousFieldTypes().filter(hasOpenComponent).length > 0;
	return type.getNominalIdentity() != null && type.getTypeArguments().filter(hasOpenComponent).length > 0;
}

/**
	`TyInferenceSolver.fromType`, except that each unknown or `Dynamic` component becomes a fresh
	variable of this private solver, so the proof can bind it without touching the caller's inference.
 */
private function openComponents(solver:TyInferenceSolver, type:TyType):TyInferenceTerm {
	if (type.isUnknown() || type.isDynamic())
		return solver.fresh();
	// Upstream types a `null` field value as `Null<Unknown>`.
	if (type.isNullLiteral())
		return Nullable(solver.fresh());
	final alias = type.getAliasDefinition();
	if (alias != null && type.getTypeArguments().length > 0)
		return Alias(alias, type.getTypeArguments().map(argument -> openComponents(solver, argument)));
	if (type.isNullable())
		return Nullable(openComponents(solver, type.unwrapNull()));
	if (type.isFunction())
		return Function(type.getFunctionArguments().map(argument -> openComponents(solver, argument)), openComponents(solver, type.getFunctionReturn()), type);
	if (type.isAnonymous())
		return Structure(type.getAnonymousFieldTypes().map(field -> openComponents(solver, field)), type);
	final identity = type.getNominalIdentity();
	return identity == null ? Known(type) : Nominal(identity, type.getTypeArguments().map(argument -> openComponents(solver, argument)));
}
