import haxe.ds.StringMap;

/**
	A selected abstract conversion is an executable method call.
	Typed header conversions precede methods; source output methods precede
	destination input methods. Output calls retain the source as their receiver.
	A Dynamic destination tries an authored output method before plain erasure,
	including when the abstract explicitly declares `to Dynamic` in its header.
	Selection follows declaration order, as upstream does. Each attempted method
	gets an inference fork; rejected input, result, or bounds cannot change the
	caller's variables. The retained plan contains only complete semantic types.
 */
class TyAbstractMethodConversion {
	final declaration:TyDeclarationInfo;
	final actual:TyType;
	final callable:TyType;
	final index:TyperIndex;

	/**
		A static `@:to` method of a `@:multiType` abstract (Map's `toStringMap`) is a plain cast:
		upstream marks it MultiType (typeloadFields.ml:1105-1107) and casts the value instead of
		calling the method (abstractCast.ml:48-49). The method itself builds a new, empty map.
	**/
	final castOnly:Bool;

	function new(declaration:TyDeclarationInfo, actual:TyType, callable:TyType, index:TyperIndex, castOnly:Bool = false) {
		this.declaration = declaration;
		this.actual = actual;
		this.callable = callable;
		this.index = index;
		this.castOnly = castOnly;
	}

	public function getDeclaration():TyDeclarationInfo
		return declaration;

	public function getInputType():TyType
		return declaration.getIsStatic() ? callable.getFunctionArguments()[0] : actual;

	public function getResultType():TyType
		return callable.getFunctionReturn();

	/** Preserve the exact source operand once, and make the selected method visible to every backend. */
	public function apply(expression:TypedExpr, ?caller:TypedExpr):TypedExpr {
		if (expression.getType().getSemanticKey() != actual.getSemanticKey())
			throw "abstract method conversion received a different source type";
		final position = expression.getPosition();
		if (castOnly)
			return TypedExpr.castValue(expression, getResultType().getDisplay(), getResultType(), position, true);
		// Conversion selection already solved the callable. Publish its exact
		// argument proof so inline expansion never has to guess generic inputs.
		// A static `@:to` method reads the abstract's underlying value; that view keeps the storage.
		final input = declaration.getIsStatic()
			&& hasConversion(declaration.getMetadata(),
				"to") ? TypedExpr.castValue(expression, getInputType().getDisplay(), getInputType(), position, true) : expression;
		final values = declaration.getIsStatic() ? [input] : [];
		if (declaration.hasCallerPosition) {
			if (caller == null)
				throw "abstract conversion requires the caller position";
			values.push(caller);
		}
		final binding = new TypedNamedCallBinding(declaration, null,
			TyCallbackArgumentContext.publish(TyCallableSignature.fromFunctionValue(callable), values.map(TypedSourceSyntax.expression),
				values.map(value -> value.getType()), index));
		if (!declaration.getIsStatic()) {
			final receiver = TypedExpr.instanceMethodRead(expression, declaration.getSignature().getName(), declaration, callable, position);
			return TypedExpr.call(receiver, values, declaration, getResultType(), position).withNamedArguments(binding);
		}
		final callee = TypedExpr.staticMethodRead(declaration.getSignature().getName(), declaration, callable, position, true);
		return TypedExpr.call(callee, values, declaration, getResultType(), position, true).withNamedArguments(binding);
	}

	/** Select an already concrete conversion without borrowing any caller inference variables. */
	public static function select(index:TyperIndex, expected:TyType, actual:TyType):Null<TyAbstractMethodConversion> {
		// A nullable or null-accepting destination admits literal null directly and
		// must not invoke `@:from` conversion methods (e.g. `Map.fromIntMap(null)`).
		if (expected != null
			&& actual != null
			&& actual.isNullLiteral()
			&& (expected.isNullable() || TyNullArgument.acceptsLiteral(expected, index)))
			return null;
		if (!complete(expected)
			|| !complete(actual)
			|| expected.getSemanticKey() == actual.getSemanticKey()
			|| expected.unwrapNull().getSemanticKey() == actual.unwrapNull().getSemanticKey())
			return null;
		if (expected.isNullable())
			return select(index, expected.unwrapNull(), actual);
		// Dynamic erasure has no computation and must not suppress an authored
		// output method. Other header conversions retain their normal priority.
		if (!expected.isDynamic() && TyImplicitConversionPlan.select(index, expected, actual) != null)
			return null;
		return constrain(index, new TyInferenceSolver("abstract-input-method"), TyInferenceSolver.fromType(actual), expected);
	}

	/** Resolve output methods or infer missing input arguments, committing only the first proven candidate in conversion priority order. */
	public static function constrain(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType):Null<TyAbstractMethodConversion> {
		if (!complete(expected))
			return null;
		final source = solver.preview(actual);
		if (complete(source) && expected.unwrapNull().getSemanticKey() == source.unwrapNull().getSemanticKey())
			return null;
		if (!expected.isDynamic() && complete(source) && TyImplicitConversionPlan.select(index, expected, source) != null)
			return null;
		final output = choose(index, solver, actual, expected, true);
		return output == null ? choose(index, solver, actual, expected, false) : output;
	}

	/** Each direction binds the abstract that owns the method, using isolated candidate variables. */
	static function choose(index:TyperIndex, solver:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType, output:Bool):Null<TyAbstractMethodConversion> {
		final sourceType = solver.preview(actual);
		if (output && sourceType.isNullLiteral())
			return null;
		final ownerType = output ? sourceType.unwrapNull() : TyAliasExpansion.revealNonNullable(expected);
		final identity = ownerType.getNominalIdentity();
		final owner = identity == null || index == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
		if (owner == null || owner.getTypeParameterIds().length != ownerType.getTypeArguments().length)
			return null;
		final sourceComplete = complete(sourceType);
		final destination = output ? expected : ownerType;
		final ownerBindings = TyTypeSubstitution.bind(owner.getTypeParameterIds(), ownerType.getTypeArguments(), identity.getCanonicalName());
		if (sourceComplete) {
			if (!destination.isDynamic() && TyImplicitConversionPlan.select(index, destination, sourceType) != null)
				return null;
		} else if (!output) {
			// A header has priority only while it can still accept the open source.
			// Probe on a fork so a rejected header cannot constrain a later method.
			for (header in owner.getImplicitFromTypes()) {
				final input = TyAliasExpansion.revealNonNullable(TyTypeSubstitution.apply(header, ownerBindings));
				if (solver.fork().constrain(actual, TyInferenceSolver.fromType(input)))
					return null;
			}
		}
		final openOutput = output && (!sourceComplete || sourceType.hasOpenMethodParameter());
		for (declaration in owner.getDeclarations()) {
			// A macro must have replaced the operand before body typing. It has
			// no runtime method, even when ExprOf gives it a concrete target view.
			if (TyMacroCallSignature.isMacro(declaration))
				continue;
			final signature = effectiveCallable(index, declaration);
			final parameters = signature.getFunctionParameters();
			// A static `@:to` method takes the underlying value as its only argument, as
			// Map's `@:to static function toStringMap<K:String, V>(t:IMap<K, V>):StringMap<V>`.
			final staticOutput = output && declaration.getIsStatic();
			if (!hasConversion(declaration.getMetadata(), output ? "to" : "from")
				|| (!output && !declaration.getIsStatic())
				|| !acceptsOperands(declaration))
				continue;
			final candidate = solver.fork();
			final variables = new StringMap<TyInferenceTerm>();
			final bounds = declaration.getResolvedTypeParameterConstraints();
			var bindsReceiver = false;
			final needed = TyTypeSubstitution.parameterIdentities(signature).map(parameter -> parameter.getCanonicalKey());
			for (key => constraints in bounds)
				for (bound in constraints) {
					needed.push(key);
					for (parameter in TyTypeSubstitution.parameterIdentities(bound)) {
						needed.push(parameter.getCanonicalKey());
						final binding = ownerBindings.get(parameter.getCanonicalKey());
						if (openOutput && binding != null && (binding.isOpenMethodParameter() || !complete(binding)))
							bindsReceiver = true;
					}
				}
			// Unused, unconstrained method parameters supply no value contract and
			// must not leave phantom unsolved variables in the caller's solver.
			for (parameter in declaration.getTypeParameterIds())
				if (needed.indexOf(parameter.getCanonicalKey()) >= 0)
					variables.set(parameter.getCanonicalKey(), candidate.fresh());
			if (bindsReceiver && !staticOutput) {
				final solved = inferReceiver(index, candidate, actual, owner, variables,
					{method: declaration, result: signature.getFunctionReturn(), expected: expected});
				if (solved == null)
					continue;
				// Replay ordinary selection with a closed receiver. A header or an
				// earlier method must never be displaced by a speculative binding.
				final selected = select(index, expected, solved);
				if (selected == null || selected.getDeclaration() != declaration)
					continue;
				final plan = new TyAbstractMethodConversion(declaration, candidate.requireSolved(actual), selected.callable, index);
				solver.commit(candidate);
				return plan;
			}
			if (output && !sourceComplete)
				continue;
			function applied(type:TyType):TyInferenceTerm
				return term(TyTypeSubstitution.apply(type, ownerBindings), variables);
			if (staticOutput) {
				// The static `@:to` method reads the source's underlying value with the owner's
				// arguments applied. Upstream Haxe 4.3.7 unifies this parameter invariantly against
				// `underlying` (rejecting non-parameterized widening such as `Int` -> `Float`, while
				// admitting constrained type parameters like `<V:Float>(x:V)` or `Map.toIntMap<K:Int, V>`).
				// Binding it first resolves generic `@:to` return types before structural matching.
				final underlying = TyTypeSubstitution.apply(owner.getUnderlyingType(), ownerBindings);
				if (!candidate.constrain(applied(parameters[0].type), TyInferenceSolver.fromType(underlying)))
					continue;
			}
			final appliedReturn = applied(signature.getFunctionReturn());
			// Under ordinary null handling an output method returning Null<T>
			// can supply T. Match the outer value only. Keep the original
			// callable so the emitted call still returns its declared Null<T>.
			final result = switch appliedReturn {
				case Nullable(inner) if (output && !destination.isNullable()): inner;
				default: appliedReturn;
			};
			if (!candidate.constrain(result, TyInferenceSolver.fromType(destination))) {
				final revealedExpected = TyAliasExpansion.revealNonNullable(destination);
				if (!revealedExpected.isAnonymous() || !TyStructuralConstraint.constrain(index, candidate, appliedReturn, destination))
					continue;
			}
			final input = output ? TyInferenceSolver.fromType(sourceType) : applied(parameters[0].type);
			final projected = TyInferenceNominalContext.view(index, actual, candidate.preview(input));
			if (projected == null || !candidate.constrain(input, projected)) {
				// An explicitly declared Dynamic input accepts a known source value;
				// this provides no evidence for an unknown source type argument.
				// A complete source that assigns to a complete input, such as Int to a
				// `fromFloat(v:Float)` input, unifies upstream as well (haxe_ocaml-uyvpx).
				final inputType = candidate.preview(input);
				final sourceType = candidate.preview(actual);
				final assigns = complete(inputType)
					&& complete(sourceType)
					&& !inputType.isDynamic()
					&& !sourceType.isDynamic()
					&& !sourceType.isNullLiteral()
					&& TyAssignmentCompatibility.classify(inputType, sourceType, Unchecked) == Compatible;
				if (!assigns && (!inputType.isDynamic() || !complete(sourceType)))
					continue;
			}
			if (!complete(candidate.preview(actual)) || !complete(candidate.preview(input)))
				continue;
			var valid = true;
			for (parameter in declaration.getTypeParameterIds()) {
				final key = parameter.getCanonicalKey();
				if (!variables.exists(key))
					continue;
				final supplied = candidate.preview(variables.get(key));
				if (!complete(supplied)) {
					valid = false;
					break;
				}
				if (bounds.exists(key))
					for (bound in bounds.get(key)) {
						if (!acceptsBound(index, candidate.preview(applied(bound)), supplied)) {
							valid = false;
							break;
						}
					}
				if (!valid)
					break;
			}
			if (!valid)
				continue;
			final callable = candidate.requireSolved(applied(signature));
			final plan = new TyAbstractMethodConversion(declaration, candidate.requireSolved(actual), callable, index, staticOutput && Std.isOfType(owner,
				TyAbstractInfo) && (cast owner : TyAbstractInfo).getMultiTypePolicy() != null);
			solver.commit(candidate);
			return plan;
		}
		return null;
	}

	/**
		Match the method result first. Its supplied record can then constrain a
		receiver variable through a callback in the method bound. Live arguments
		remain linked to the caller on this fork. Published open arguments get
		local variables keyed by identity, leaving the original operand intact.
	**/
	static function inferReceiver(index:TyperIndex, candidate:TyInferenceSolver, actual:TyInferenceTerm, owner:TyAbstractInfo,
			variables:StringMap<TyInferenceTerm>, conversion:{
			method:TyDeclarationInfo,
			result:TyType,
			expected:TyType
		}):Null<TyType> {
		final arguments = switch candidate.follow(actual) {
			case Nominal(_, args): args.copy();
			default: return null;
		};
		final parameters = owner.getTypeParameterIds();
		if (parameters.length != arguments.length)
			return null;
		final opened = new StringMap<TyInferenceTerm>();
		for (i in 0...parameters.length) {
			final argument = candidate.preview(arguments[i]);
			if (argument.isOpenMethodParameter()) {
				final key = argument.getSemanticKey();
				if (!opened.exists(key))
					opened.set(key, candidate.fresh());
				arguments[i] = opened.get(key);
			}
			variables.set(parameters[i].getCanonicalKey(), arguments[i]);
		}
		function applied(type:TyType):TyInferenceTerm
			return TyInferenceSubstitution.apply(type, variables);
		if (!candidate.constrain(applied(conversion.result), TyInferenceSolver.fromType(conversion.expected)))
			return null;
		final declaration = conversion.method;
		final bounds = declaration.getResolvedTypeParameterConstraints();
		for (parameter in declaration.getTypeParameterIds()) {
			final key = parameter.getCanonicalKey();
			if (!variables.exists(key))
				continue;
			final supplied = variables.get(key);
			if (!complete(candidate.preview(supplied)))
				return null;
			if (bounds.exists(key))
				for (bound in bounds.get(key)) {
					final required = applied(bound);
					if (!complete(candidate.preview(required))
						&& !TyStructuralConstraint.constrainTerm(index, candidate, supplied, required))
						return null;
				}
		}
		final solved = candidate.preview(Nominal(owner.getIdentity(), arguments));
		if (!complete(solved) || solved.hasOpenMethodParameter())
			return null;
		for (parameter in parameters)
			for (bound in index.getParameterBounds(parameter))
				if (!acceptsBound(index, candidate.preview(applied(bound)), candidate.preview(variables.get(parameter.getCanonicalKey()))))
					return null;
		return solved;
		}

	/**
		A cast method without a written return type, such as
		`@:from static function ofString(s:String) return new B(s.length)`, returns what its body
		infers, as in Haxe 4.3.7; the declared signature alone leaves that result unknown
		(haxe_ocaml-eonvh).
	**/
	static function effectiveCallable(index:TyperIndex, declaration:TyDeclarationInfo):TyType {
		final callable = TyCallableSignature.fromDeclaration(declaration).getFunctionType();
		if (!callable.getFunctionReturn().hasUnknownComponent())
			return callable;
		final inferred = index.getMethodBodyResults().signature(declaration).getReturnType();
		return inferred.hasUnknownComponent() ? callable : callable.withFunctionTypes(callable.getFunctionArguments(), inferred);
	}

	/** The receiver supplies the operand for an instance method. An optional static input is still supplied. */
	public static function acceptsOperands(declaration:TyDeclarationInfo):Bool {
		final signature = declaration.getSignature();
		final count = declaration.explicitArgumentCount();
		return signature.getIsStatic() ? count == 1 && !signature.getArgRest()[0] : count == 0;
	}

	/** Bounds require semantic proof; equal display names and an abstract's backing storage are insufficient. */
	public static function acceptsBound(index:TyperIndex, expected:TyType, actual:TyType):Bool {
		if (!complete(expected) || !complete(actual))
			return false;
		if (expected.isAnonymous() && expected.getAnonymousFields().length == 0)
			return TyEmptyObjectConstraint.accepts(actual, index);
		if (TyAssignmentCompatibility.classify(expected, actual, Unchecked) == Compatible)
			return true;
		// A method bound can use a declared input without recursively
		// invoking the very conversion method whose bounds we are checking.
		final header = TyImplicitConversionPlan.select(index, expected, actual);
		if (header != null && header.isAbstractFrom() && header.isRepresentationPreservingAbstractConversion())
			return true;
		if (expected.isAnonymous() && actual.isAnonymous())
			return TyStructuralConstraint.constrain(index, new TyInferenceSolver("abstract-bound"), TyInferenceSolver.fromType(actual), expected);
		final identity = expected.getNominalIdentity();
		final ancestor = identity == null ? null : TyNominalAncestor.view(index, actual, identity);
		return ancestor != null && ancestor.getSemanticKey() == expected.getSemanticKey();
	}

	@:allow(TyMultiTypeSelection)
	public static function hasConversion(metadata:Array<String>, direction:String):Bool {
		for (entry in metadata) {
			var name = StringTools.trim(entry);
			while (StringTools.startsWith(name, "@") || StringTools.startsWith(name, ":"))
				name = name.substr(1);
			if (name == direction)
				return true;
		}
		return false;
	}

	/** Substitute exact method variables through all type constructors without parsing rendered types. */
	@:allow(TyMultiTypeSelection)
	static function term(type:TyType, variables:StringMap<TyInferenceTerm>):TyInferenceTerm {
		final parameter = type.getTypeParameterIdentity();
		if (parameter != null && variables.exists(parameter.getCanonicalKey()))
			return variables.get(parameter.getCanonicalKey());
		if (type.isNullable())
			return Nullable(term(type.unwrapNull(), variables));
		if (type.isFunction())
			return Function(type.getFunctionArguments().map(child -> term(child, variables)), term(type.getFunctionReturn(), variables), type);
		if (type.isAnonymous())
			return Structure(type.getAnonymousFieldTypes().map(child -> term(child, variables)), type);
		final identity = type.getNominalIdentity();
		return identity == null ? Known(type) : Nominal(identity, type.getTypeArguments().map(child -> term(child, variables)));
	}

	@:allow(TyMultiTypeSelection)
	static function complete(type:TyType):Bool {
		if (type == null || type.isUnknown() || type.isUnresolved())
			return false;
		if (type.isNullable() && !complete(type.unwrapNull()))
			return false;
		for (child in type.getTypeArguments().concat(type.getFunctionArguments()).concat(type.getAnonymousFieldTypes()))
			if (!complete(child))
				return false;
		return !type.isFunction() || complete(type.getFunctionReturn());
	}
}
