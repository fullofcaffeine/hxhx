import haxe.ds.StringMap;

/**
	One pattern, including its alternatives, shares one set of constructor equations.
	The binding walk visits constructors in source order, so an extractor sees only
	the equations established before it. The solver is private to this case. Its
	variables must never specialize the enclosing declaration or a sibling case.
**/
class TyEnumCaseRefinement {
	final scope:TyFunctionEnv;
	final context:TyperContext;
	final position:HxPos;
	var solver:Null<TyInferenceSolver>;
	final variables = new StringMap<TyInferenceTerm>();
	final bindings = new StringMap<TyType>();

	public function new(scope:TyFunctionEnv, context:TyperContext, position:HxPos) {
		this.scope = scope;
		this.context = context;
		this.position = position;
	}

	/** Apply enum-owned arguments first. Only constructor-local parameters are fresh per occurrence. */
	public function match(input:TyType, pattern:HxSwitchPattern):Void {
		if (scope.isUntypedContext() || context.getIndex() == null || input == null)
			return;
		final subject = TyAliasExpansion.revealNonNullable(input);
		final identity = subject.getNominalIdentity();
		final arguments = subject.getTypeArguments();
		if (identity == null || arguments.length == 0)
			return;
		final owner = Std.downcast(context.getIndex().getByFullName(identity.getCanonicalName()), TyClassInfo);
		if (owner == null || !owner.getIsEnum())
			return;
		final selected = TyNamedPatternResolver.resolveSingle(subject, pattern, context, position);
		if (selected == null)
			return;
		final name = switch selected.getKind() {
			case Constructor(id, member, _, _) if (identity.equals(id)): member;
			case _: return;
		};
		final method = owner.staticMethod(name);
		final output = method == null ? owner.fieldInfo(name).getType() : method.getReturnType();
		final parameters = owner.getTypeParameterIds();
		final applied = TyTypeSubstitution.apply(output, TyTypeSubstitution.bind(parameters, arguments, identity.getCanonicalName()));
		if (applied.getSemanticKey() == subject.getSemanticKey())
			return;
		if (solver == null) {
			solver = new TyInferenceSolver("enum-case");
			for (parameter in scope.getTypeParameters())
				variables.set(parameter.getCanonicalKey(), solver.fresh());
			scope.refineCase(bindings);
		}
		final local = variables.copy();
		if (method != null)
			for (parameter in owner.declarationForSignature(method).getTypeParameterIds())
				if (!Lambda.exists(parameters, id -> id.equals(parameter)))
					local.set(parameter.getCanonicalKey(), solver.fresh());

		// Matching the complete application also checks concrete slots and rejects
		// recursive equations such as T = Crate<T> through the solver's occurs check.
		if (!unify(applied, subject, local))
			throw new TyperError(context.getFilePath(), position, "conflicting enum result " + applied.getDisplay() + " for " + subject.getDisplay());
		for (key in variables.keys()) {
			final solved = solver.preview(variables.get(key));
			if (!solved.hasUnknownComponent() && !solved.hasUnresolvedComponent() && !solved.isDynamic())
				bindings.set(key, solved);
		}
	}

	/** A header-only index can retain an unresolved type application. Match its
		exact path and recurse through its arguments without inventing a declaration. */
	function unify(result:TyType, input:TyType, local:StringMap<TyInferenceTerm>):Bool {
		if (input.isUnknown() || input.isDynamic() || result.isUnknown() || result.isDynamic())
			return true;
		if (TyMethodGenericBinding.sameTypeConstructor(result, input)) {
			final left = result.getTypeArguments();
			final right = input.getTypeArguments();
			if (left.length != right.length)
				return false;
			for (i in 0...left.length)
				if (!unify(left[i], right[i], local))
					return false;
			return true;
		}
		return solver.constrain(TyInferenceSubstitution.apply(result, local), TyInferenceSubstitution.apply(input, variables));
	}
}
