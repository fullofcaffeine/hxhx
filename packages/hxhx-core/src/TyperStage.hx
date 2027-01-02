/** A constructor type parameter that an already supplied argument has fixed, for the "expected" list. */
private typedef TyBoundDisplayParameter = {
	final parameter:TyTypeParameterId;

	/** The fixed type; null when a `null` argument fixed only nullability, printed `Null<Unknown<0>>`. */
	final type:Null<TyType>;
};

private typedef TyMethodCallResolution = {
	final type:TyType;
	final declaration:Null<TyDeclarationInfo>;
	final ?order:TyMethodArgumentOrder;
	final ?actual:Array<TyType>;
	final ?receiverArguments:Array<Null<TyType>>;
	final ?signature:TyFunSig;
	final ?inputTrial:TyMethodInputState.TyMethodInputTrial;
};

/** One source-call traversal hands its selected declaration and operand types to generic inference. */
private typedef TyMethodCallCapture = {
	var selection:Null<TyMethodCallResolution>;
};

/** Reuse the typed receiver and, for allocations, operands whose inference traversal already ran. */
private typedef TyCallInferenceContext = {
	final expression:HxExpr;
	final type:TyType;
};

private typedef TyExtensionCallResolution = {
	final type:TyType;
	final declaration:TyDeclarationInfo;
	final usingProvider:TyNominalTypeId;
	final ?order:TyMethodArgumentOrder;
};

private typedef TypedClassBuildResult = {
	final classes:Array<TypedClass>;
	final mainFunctions:Array<TyFunctionEnv>;
	final resolvedDirectives:Array<TyModuleDirective>;
};

private typedef TypedClassHeaderTypes = {
	final extendsType:Null<TyType>;
	final implementsTypes:Array<TyType>;
	final interfaceExtendsTypes:Array<TyType>;
};

/**
	Stage 2 typer skeleton.

	Why:
	- The “typer” is the heart of the compiler and the largest bootstrapping
	  milestone.
	- Even as a stub, we keep the API shaped like the real thing: consume a parsed
	  module and return a typed module.
**/
@:allow(TyMacroCallSiteBuilder)
class TyperStage {
	static inline function isStrict():Bool {
		final v = Sys.getEnv("HXHX_TYPER_STRICT");
		return v == "1" || v == "true" || v == "yes";
	}

	/**
		Combine an assignment with the local's already-selected type.

		A complete local type is its storage contract. Assignment compatibility
		must not widen Int storage to Null<Int> merely because the incoming value
		needs conversion. Incomplete locals may still acquire missing facts;
		compatibility and mismatch decisions remain owned by `TyType.unify`.
	**/
	static function assignedLocalType(existing:TyType, incoming:TyType):Null<TyType> {
		if (existing != null && !existing.isUnknown() && !existing.isDynamic() && incoming != null && incoming.isDynamic())
			return existing;
		final compatible = TyType.unify(existing, incoming);
		// A local declared as bare `null` is a nullable monomorph in Haxe 4.3.7: a complete
		// assigned value binds it (`var t = null; t = xtype(c);` is a Null<CType>). A value with
		// unknown parts, or an object literal whose fields later uses still check, shares its
		// inference term instead (`var e = null; e = {expr: ..., pos: pos};` in MacroStringTools).
		final binds = existing.isNullLiteral() && incoming != null && !incoming.hasUnknownComponent() && !incoming.unwrapNull().isAnonymous();
		return compatible != null && !existing.hasUnknownComponent() && !binds ? existing : compatible;
	}

	static function arrayElementType(t:TyType):Null<TyType> {
		if (t == null)
			return null;
		t = TyAliasExpansion.revealNonNullable(t);
		final arguments = t.getTypeArguments();
		if (arguments.length == 1) {
			final identity = t.getNominalIdentity();
			final containerName = identity == null ? t.getUnresolvedPath() : identity.getCanonicalName();
			if (containerName == "Array" || containerName == "haxe.Array")
				return arguments[0];
		}
		final d = t.getDisplay();
		if (d == null)
			return null;
		if (!StringTools.startsWith(d, "Array<"))
			return null;
		if (!StringTools.endsWith(d, ">"))
			return null;
		final inner = StringTools.trim(d.substr("Array<".length, d.length - "Array<".length - 1));
		return inner.length == 0 ? TyType.unknown() : TyType.fromHintText(inner);
	}

	/** The body indexes a Rest container even when only its element type is inferred. */
	static function sourceParameterType(parameter:HxLambdaSignature.HxLambdaParameter, contextual:Null<TyType>, ctx:TyperContext, scope:TyFunctionEnv,
			pos:HxPos):TyType {
		final hint = parameter.typeHint;
		if (hint != null)
			return typeFromHintInContext(parameter.isRest ? "haxe.Rest<" + hint + ">" : hint, ctx, scope, pos);
		final element = contextual == null ? TyType.unknown() : contextual;
		return parameter.isRest ? resolveTypeInContext(TyType.unresolved("haxe.Rest", [element]), ctx, hintTypeParameters(ctx, scope), pos) : element;
	}

	static function typeFromHintInContext(hint:String, ctx:TyperContext, ?scope:TyFunctionEnv, ?position:HxPos):TyType {
		final raw = hint == null ? "" : StringTools.trim(hint);
		if (raw.length == 0)
			return TyType.unknown();
		// Keep primitive-like names stable.
		switch (raw) {
			case "Int", "Float", "Bool", "String", "Void", "Dynamic", "Null":
				return TyType.fromHintText(raw);
			case _:
		}
		return resolveTypeInContext(TyType.fromHintText(raw), ctx, hintTypeParameters(ctx, scope), position);
	}

	/**
		Resolve a written source type hint in `ctx` (using the enclosing class's type parameters,
		or explicit `typeParameters` when a call site also has method-level binders), returning
		`null` when the hint is blank or cannot yet be resolved before macro expansion.
	**/
	public static function resolveTypeHintInContext(hint:Null<String>, ctx:TyperContext, ?position:HxPos,
			?typeParameters:Array<TyTypeParameterId>):Null<TyType> {
		final raw = hint == null ? "" : StringTools.trim(hint);
		if (raw.length == 0 || ctx == null)
			return null;
		return try {
			final resolved = if (typeParameters == null) {
				typeFromHintInContext(raw, ctx, null, position);
			} else {
				switch (raw) {
					case "Int", "Float", "Bool", "String", "Void", "Dynamic", "Null":
						TyType.fromHintText(raw);
					case _:
						resolveTypeInContext(TyType.fromHintText(raw), ctx, typeParameters, position);
				}
			};
			resolved == null
			|| resolved.isUnknown() || resolved.hasUnresolvedComponent() ? null : resolved;
		} catch (_:TyperError) {
			null;
		};
	}

	/**
		Resolve a `new` path. A bare generic alias such as `new Map()` omits all of
		its arguments, as Haxe permits for constructor paths but not for value type
		uses. Apply the alias to its own required binders and report them, so the
		constructor occurrence allocates one inference variable per binder. The
		contextual view replaces those binders with Unknown, matching the view a
		bare nominal path gives constructor operands. Written arguments, nominal
		paths, and aliases without required parameters resolve as ordinary hints.
	 */
	static function constructorPathType(typePath:String, ctx:TyperContext, scope:TyFunctionEnv, ?position:HxPos, ?callArguments:Array<HxExpr>,
			?enewExpr:HxExpr):{
		written:TyType,
		contextual:TyType,
		omittedAliasParameters:Array<TyTypeParameterId>
	} {
		if (enewExpr != null && scope != null) {
			final cached = scope.getInference().genericBuildConstructor(enewExpr);
			if (cached != null)
				return {written: cached, contextual: cached, omittedAliasParameters: []};
		}
		final raw = StringTools.trim(typePath);
		final parsedHint = TyType.fromHintText(raw);
		if (ctx != null && ctx.getIndex() != null && parsedHint.isUnresolved()) {
			final basePath = parsedHint.getUnresolvedPath();
			final baseDecl = ctx.resolveTypeDeclaration(basePath, position);
			if (baseDecl != null) {
				switch baseDecl.getKind() {
					case Nominal(identity) if (ctx.getIndex().isGenericBuild(identity) && ctx.getIndex().hasGenericBuildExpander()):
						final hintParams = hintTypeParameters(ctx, scope);
						final resolvedArgs = [
							for (arg in parsedHint.getTypeArguments())
								resolveTypeInContext(arg, ctx, hintParams, position)
						];
						final arity = baseDecl.getNominalArity();
						if (arity != null && !arity.unbounded && resolvedArgs.length > arity.total)
							throw new TyperError(ctx.getFilePath(), position == null ? HxPos.unknown() : position,
								"Too many type parameters for " + baseDecl.getShortName());
						if (arity != null && resolvedArgs.length > 0 && resolvedArgs.length < arity.required)
							throw new TyperError(ctx.getFilePath(), position == null ? HxPos.unknown() : position,
								"Not enough type parameters for " + baseDecl.getShortName());
						final expanded = ctx.getIndex().expandGenericBuild(identity, resolvedArgs, callArguments, ctx, scope, position);
						if (expanded == null || expanded.isUnknown())
							throw new TyperError(ctx.getFilePath(), position == null ? HxPos.unknown() : position,
								"@:genericBuild macro for " + baseDecl.getCanonicalName() + " returned null where a constructible type is required");
						if (enewExpr != null && scope != null)
							scope.getInference().recordGenericBuildConstructor(enewExpr, expanded);
						return {written: expanded, contextual: expanded, omittedAliasParameters: []};
					case _:
				}
			}
		}
		final declaration = ctx == null || raw.indexOf("<") >= 0 ? null : ctx.resolveTypeDeclaration(raw, position);
		final required = declaration == null ? [] : switch declaration.getKind() {
			case Nominal(_): [];
			case Alias(source):
				final parameters = source.getParameters();
				var count = 0;
				for (index in 0...parameters.length)
					if (parameters[index].defaultType == null)
						count = index + 1;
				declaration.getParameterIds().slice(0, count);
		};
		if (required.length == 0) {
			final written = typeFromHintInContext(typePath, ctx, scope, position);
			return {written: written, contextual: written, omittedAliasParameters: []};
		}
		// Bounds are checked on the applied constructor result, once its binders are solved.
		final parameters = hintTypeParameters(ctx, scope);
		return {
			written: ctx.resolveTypeUse(TyType.unresolved(raw, required.map(TyType.typeParameter)), parameters, position).getType(),
			contextual: ctx.resolveTypeUse(TyType.unresolved(raw, [for (_ in required) TyType.unknown()]), parameters, position).getType(),
			omittedAliasParameters: required
		};
	}

	/** Collect the class, declaration, and function binders visible to a source type hint. */
	static function hintTypeParameters(ctx:TyperContext, scope:Null<TyFunctionEnv>):Array<TyTypeParameterId> {
		// Resolve binders from outermost to innermost through the shared type-use owner.
		final owner = ctx == null ? null : ctx.currentClass();
		// Nominal providers have a closed class/abstract boundary. Preserve their
		// indexed binders instead of creating parameters from local hint spelling.
		var parameters = if (Std.isOfType(owner, TyClassInfo)) {
			(cast owner : TyClassInfo).getTypeParameterIds();
		} else if (Std.isOfType(owner, TyAbstractInfo)) {
			(cast owner : TyAbstractInfo).getTypeParameterIds();
		} else {
			[];
		};
		if (owner != null && scope != null)
			for (declaration in owner.getDeclarations())
				if (declaration.getIdentity().getCanonicalKey() == scope.getOwnerIdentity())
					parameters = parameters.concat(declaration.getTypeParameterIds());
		if (scope != null)
			parameters = parameters.concat(scope.getTypeParameters());
		return parameters;
	}

	static function resolveTypeInContext(type:TyType, ctx:TyperContext, ?typeParameters:Array<TyTypeParameterId>, ?position:HxPos):TyType {
		if (type == null)
			return TyType.unknown();
		if (type.isNullable())
			return TyType.nullable(resolveTypeInContext(type.getNullableInner(), ctx, typeParameters, position), type.getDisplay());
		if (type.isFunction()) {
			final result = type.getFunctionReturn();
			return type.withFunctionTypes([
				for (argument in type.getFunctionArguments())
					resolveTypeInContext(argument, ctx, typeParameters, position)
			],
				result == null ? TyType.unknown() : resolveTypeInContext(result, ctx, typeParameters, position));
		}
		if (type.isAnonymous())
			return type.withAnonymousTypes([
				for (fieldType in type.getAnonymousFieldTypes())
					resolveTypeInContext(fieldType, ctx, typeParameters, position)
			]);
		if (!type.isUnresolved())
			return type;
		final arguments = [
			for (argument in type.getTypeArguments())
				resolveTypeInContext(argument, ctx, typeParameters, position)
		];
		// The shared resolver searches innermost binders first, including method
		// parameters that shadow an enclosing class parameter with the same name.
		final unresolved = TyType.unresolved(type.getUnresolvedPath(), arguments, type.getDisplay());
		final resolvedUse = ctx == null ? null : ctx.resolveTypeUse(unresolved, typeParameters, position);
		final resolved = resolvedUse == null ? unresolved : resolvedUse.getType();
		final effectivePosition = position == null ? HxPos.unknown() : position;
		validateClassArguments(resolved, ctx, effectivePosition);
		if (resolvedUse != null && ctx != null)
			TyClassArgumentBounds.validateAliasApplications(resolvedUse, ctx.getIndex(), ctx.getFilePath(), effectivePosition,
				(expected, supplied) -> constraintAccepts(expected, supplied, ctx.getIndex()));
		return resolved;
	}

	/** Validate annotations and finalized constructor applications with the same bound relation. */
	static function validateClassArguments(type:TyType, ctx:TyperContext, position:HxPos):Void {
		if (ctx != null)
			TyClassArgumentBounds.validate(type, ctx.getIndex(), ctx.getFilePath(), position,
				(expected, supplied) -> constraintAccepts(expected, supplied, ctx.getIndex()));
	}

	/**
		Use one bound relation during selection, publication, and class application.
		Ordinary enum values satisfy the core EnumValue abstract without a class
		inheritance edge. Other nominal bounds still require exact ancestry, and
		empty records retain their object-only meaning. The core `Any` abstract
		satisfies every bound, as in upstream Haxe: its generic `@:to` conversion
		promotes an `Any` value to whatever type the bound names. An `Any` bound,
		such as `S:T` after `T` was inferred from an `Any` argument, accepts every type.
		A parameter that this call's inference left open (`Open<S>`, for example from
		`Std.downcast(value, cast null)`) is upstream's unbound monomorph: it fixes no
		type, so it cannot violate a bound.
	 */
	static function constraintAccepts(expected:TyType, supplied:TyType, index:TyperIndex):Bool {
		if (supplied.isDynamic() || supplied.isOpenMethodParameter() || isCoreAny(expected, index))
			return true;
		return TyCallerConstraintProof.accepts(expected, supplied, index.getParameterBounds, (target, actual) -> {
			if (isCoreAny(actual, index))
				return true;
			if (TyEnumValueCompatibility.accepts(index, target, actual))
				return true;
			if (target.isAnonymous() && target.getAnonymousFieldNames().length == 0)
				return TyEmptyObjectConstraint.accepts(actual, index);
			final constructible = TyConstructibleBound.accepts(index, target, actual, (expected, constructor) -> constructorFits(expected, constructor, index));
			if (constructible != null)
				return constructible;
			final owner = target.getNominalIdentity();
			if (owner != null && actual.getNominalIdentity() != null) {
				final ancestor = TyNominalAncestor.view(index, actual, owner);
				return ancestor != null && ancestor.getSemanticKey() == target.getSemanticKey();
			}
			return overloadArgScore(target, actual, [], index) >= 0;
		});
	}

	/**
		Whether a constructor of type `constructor` can stand where a function of type `expected` is
		required: each of `expected`'s parameter types must be accepted by the constructor's
		parameter (contravariant), and a Void result accepts any constructor (tUnification.ml:824-838
		unifies the constructor field type with Constructible's argument).
	**/
	static function constructorFits(expected:TyType, constructor:TyType, index:TyperIndex):Bool {
		if (!expected.isFunction() || !constructor.isFunction())
			return expected.isDynamic();
		final want = expected.getFunctionArguments();
		final have = constructor.getFunctionArguments();
		if (want.length != have.length)
			return false;
		for (slot in 0...want.length)
			if (!constraintAccepts(have[slot], want[slot], index))
				return false;
		final result = expected.getFunctionReturn();
		return result == null || result.isVoid() || constraintAccepts(result, constructor.getFunctionReturn(), index);
	}

	/** The top-level `Any` abstract from the standard library, not a user type spelled `pkg.Any`. */
	static function isCoreAny(type:TyType, index:TyperIndex):Bool {
		final identity = type.getNominalIdentity();
		return identity != null && identity.getCanonicalName() == "Any" && index.getAbstractByFullName("Any") != null;
	}

	/**
		Kind errors for `place op= value` without a declared abstract operator.

		When the value is an abstract acting through its `to` primitive (`i |= FA` for
		`enum abstract Flags(Int) to Int`), the operation is typed as upstream types it.
		An abstract place without a declared operator is still rejected by the operator
		lookup: it would need a write-back through `from`, which is not lowered yet
		(haxe_ocaml-efodd). Otherwise the primitive Int/Float rules apply.
	**/
	static function compoundKindFailure(op:String, place:TyType, value:TyType, index:TyperIndex):Null<String> {
		final base = HxBinaryOperatorTools.baseOperator(op);
		// An abstract place reaches here only when its own operator lookup already
		// passed; the `to` rule covers an abstract value with a primitive place.
		final viewed = base == null
			|| TyAbstractPrimitiveOperation.view(index, place) != null ? null : TyAbstractPrimitiveOperation.operation(index, base, place, value);
		if (viewed == null)
			return TyCompoundAssignmentKinds.primitive(op, place, value);
		if (viewed.failure != null)
			return viewed.failure;
		return TyCompoundAssignmentKinds.primitive(op, place, viewed.result);
	}

	/**
		Check the number of `new` arguments against the nearest declared constructor.

		This follows Haxe 4.3.7's messages:
		- a class with no constructor of its own or inherited, an interface, or an abstract
		  without `new`: `NoCtor does not have a constructor`;
		- several overloads, none of which accepts the count: `Could not find a suitable
		  overload, reasons follow` (upstream then lists each overload's reason);
		- too few arguments: `Not enough arguments, expected y:Int`, listing every
		  parameter from the first missing one, with optional ones as `Null<T>` and a
		  rest parameter as `haxe.Rest<T>`;
		- too many arguments: `Too many arguments`.

		The nearest declaration owns the decision, as in `TypedConstructorPath`: a
		subclass without its own constructor uses its superclass constructor, and an
		inapplicable constructor never falls through to a more distant one. With
		overloaded constructors, any overload that accepts the count is enough. A
		spread argument (`...values`) has no fixed count, so it is left to selection.
		When the type arguments were omitted, the arguments that were supplied fix the
		parameters they mention (`new G(1)` for `new(v:T, w:T)` expects `w:Int`). A
		parameter nothing has fixed is shown as `Unknown<0>`, `Unknown<1>` and so on.
		`suppliedType` reads a supplied argument's type, or null when it has none on its own.
	**/
	static function constructorArityFailure(index:TyperIndex, owner:Null<TyNominalInfo>, written:TyType, args:Array<HxExpr>,
			suppliedType:Int->Null<TyType>):Null<String> {
		if (index == null || owner == null || owner.getIsEnum())
			return null;
		if (constructorMayComeFromBuildMacro(index, owner, new haxe.ds.StringMap()))
			return null;
		for (argument in args)
			if (argument.match(ECall(EIdent("__hxhx_spread"), [_])))
				return null;
		final parameters = TyNominalApplication.parameterIds(owner);
		var current:TyNominalInfo = owner;
		var currentParameters = parameters;
		var applied:Null<TyType> = written.getTypeArguments().length == parameters.length ? written : null;
		final visited = new haxe.ds.StringMap<Bool>();
		while (current.instanceMethodCandidates("new").length == 0) {
			// Interfaces and abstracts never inherit a constructor.
			if (!Std.isOfType(current, TyClassInfo) || (cast current : TyClassInfo).getIsInterface())
				return owner.getShortName() + " does not have a constructor";
			visited.set(current.getFullName(), true);
			final superType = (cast current : TyClassInfo).getSuperType();
			if (superType == null)
				return owner.getShortName() + " does not have a constructor";
			final superIdentity = superType.getNominalIdentity();
			final next = superIdentity == null ? null : index.getByFullName(superIdentity.getCanonicalName());
			if (next == null || visited.exists(next.getFullName()))
				return null;
			applied = applied == null ? null : TyTypeSubstitution.apply(superType,
				TyTypeSubstitution.bind(currentParameters, applied.getTypeArguments(), current.getFullName()));
			current = next;
			currentParameters = TyNominalApplication.parameterIds(current);
		}
		final candidates = current.instanceMethodCandidates("new");
		for (candidate in candidates)
			if (candidate.acceptsArity(args.length))
				return null;
		if (candidates.length > 1)
			return "Could not find a suitable overload, reasons follow";
		final signature = candidates[0];
		final types = signature.getArgs();
		final rest = signature.getArgRest();
		final optional = signature.getArgOptional();
		var required = 0;
		var hasRest = false;
		for (slot in 0...types.length) {
			if (slot < rest.length && rest[slot])
				hasRest = true;
			else if (!(slot < optional.length && optional[slot]))
				required = slot + 1;
		}
		if (args.length >= required)
			return hasRest ? null : "Too many arguments";
		final bindings = applied == null
			|| applied.getTypeArguments()
				.length != currentParameters.length ? null : TyTypeSubstitution.bind(currentParameters, applied.getTypeArguments(), current.getFullName());
		final names = signature.getArgNames();
		// Only `?y` is shown as `Null<T>`; a default value (`y:Int = 2`) keeps the written type.
		final declaration = current.declarationForSignature(signature);
		final source = declaration == null ? [] : HxFunctionDecl.getArgs(declaration.getSourceDeclaration());
		final open = new Array<TyTypeParameterId>();
		final bound = new Array<TyBoundDisplayParameter>();
		if (bindings == null)
			for (slot in 0...Std.int(Math.min(args.length, types.length))) {
				final supplied = suppliedType(slot);
				if (supplied != null)
					bindSuppliedParameter(types[slot], supplied, currentParameters, bound);
			}
		final missing = [
			for (slot in args.length...types.length) {
				final declared = bindings == null ? types[slot] : TyTypeSubstitution.apply(types[slot], bindings);
				final isRest = slot < rest.length && rest[slot];
				final isQuestion = source.length == types.length ? HxFunctionArg.getIsOptional(source[slot]) : slot < optional.length && optional[slot];
				final display = upstreamTypeDisplay(!isRest
					&& isQuestion
					&& !declared.isNullable() ? TyType.nullable(declared) : declared, open, bound);
				// A rest parameter may already be typed `haxe.Rest<T>`; otherwise upstream wraps its element type.
				final shown = isRest && !StringTools.startsWith(display, "haxe.Rest<") ? "haxe.Rest<"
					+ display
					+ ">" : display; (slot < names.length ? names[slot] : "arg" + slot)
					+ ":"
					+ shown;
			}
		];
		return "Not enough arguments, expected " + missing.join(", ");
	}

	/** The fixed parameter count of the nearest declared constructor, for placing "Too many arguments". **/
	static function constructorParameterLimit(index:TyperIndex, owner:TyNominalInfo):Int {
		var current = owner;
		final visited = new haxe.ds.StringMap<Bool>();
		while (current != null && current.instanceMethodCandidates("new").length == 0 && Std.isOfType(current, TyClassInfo)) {
			visited.set(current.getFullName(), true);
			final superType = (cast current : TyClassInfo).getSuperType();
			final identity = superType == null ? null : superType.getNominalIdentity();
			current = identity == null
				|| visited.exists(identity.getCanonicalName()) ? null : index.getByFullName(identity.getCanonicalName());
		}
		return current == null
			|| current.instanceMethodCandidates("new").length == 0 ? -1 : current.instanceMethodCandidates("new")[0].getArgs().length;
	}

	/** Place "Too many arguments" on the first argument that does not fit, when it can be identified. **/
	static function surplusArgumentPosition(ctx:TyperContext, pos:HxPos, typePath:String, argumentCount:Int, surplus:Int):HxPos {
		final module = ctx.getIndex() == null ? null : ctx.getIndex().getRegisteredModule(ctx.getModulePath());
		final parsed = module == null ? null : ResolvedModule.getParsed(module);
		return TySourceTokenPosition.surplusConstructorArgument(TySourceTokenPosition.tokens(parsed == null ? null : parsed.getSource()), pos, typePath,
			argumentCount, surplus);
	}

	/**
		Whether a build macro may add or replace `owner`'s constructor.

		`@:autoBuild` reaches a class through its superclasses and interfaces, so the whole
		ancestry counts. `--hxhx-type-only` skips build macros, and the typer cannot tell
		whether they ran, so the declared members of these classes do not prove anything
		about the count: the check stays silent for them, as it did before this diagnostic.
	**/
	static function constructorMayComeFromBuildMacro(index:TyperIndex, owner:TyNominalInfo, visited:haxe.ds.StringMap<Bool>):Bool {
		if (owner == null || visited.exists(owner.getFullName()))
			return false;
		visited.set(owner.getFullName(), true);
		if (index.declarationUsesBuildMacro(owner.getFullName()))
			return true;
		if (!Std.isOfType(owner, TyClassInfo))
			return false;
		final info:TyClassInfo = cast owner;
		final parents = info.getDeclaredInterfaceTypes();
		if (info.getSuperType() != null)
			parents.push(info.getSuperType());
		for (parent in parents) {
			final identity = parent.getNominalIdentity();
			if (identity != null && constructorMayComeFromBuildMacro(index, index.getByFullName(identity.getCanonicalName()), visited))
				return true;
		}
		return false;
	}

	/** Record what a supplied argument fixes in a still-open declared type: `v:T` given `1` fixes `T` to `Int`. **/
	static function bindSuppliedParameter(declared:TyType, supplied:TyType, parameters:Array<TyTypeParameterId>, bound:Array<TyBoundDisplayParameter>):Void {
		final suppliedNull = supplied.isNullLiteral();
		if (declared.isNullable()) {
			// `null` already fits `Null<T>`, so it says nothing about `T`.
			if (suppliedNull)
				return;
			declared = declared.unwrapNull();
		}
		final parameter = declared.getTypeParameterIdentity();
		if (parameter != null) {
			if (supplied.isUnknown() || parameters.filter(candidate -> candidate.equals(parameter)).length == 0)
				return;
			if (bound.filter(entry -> entry.parameter.equals(parameter)).length == 0)
				bound.push({parameter: parameter, type: suppliedNull ? null : supplied});
			return;
		}
		final declaredOwner = declared.getNominalIdentity();
		final suppliedOwner = supplied.getNominalIdentity();
		final declaredArguments = declared.getTypeArguments();
		final suppliedArguments = supplied.getTypeArguments();
		if (declaredOwner != null
			&& suppliedOwner != null
			&& declaredOwner.equals(suppliedOwner)
			&& declaredArguments.length == suppliedArguments.length)
			for (index in 0...declaredArguments.length)
				bindSuppliedParameter(declaredArguments[index], suppliedArguments[index], parameters, bound);
	}

	/**
		Print a type the way Haxe 4.3.7's diagnostics do.

		- Nominal types use their full path (`haxe.Exception`); an alias keeps its own name (`Map`).
		- A type parameter listed in `bound` prints as the type it was fixed to.
		- A type parameter that is still open prints as upstream's monomorph, `Unknown<0>`,
		  numbered by first appearance in one message.
		- Functions print as `Int -> Void`, `() -> Void` and `(Int, String) -> Bool`, with a
		  function argument in parentheses: `(Int -> Void) -> Int`.
		- Anonymous structures print as `{ b : String, a : Int }`, fields in descending
		  name order as upstream lists them, and an optional field as `?q : Null<Int>`.
	**/
	static function upstreamTypeDisplay(type:TyType, ?open:Array<TyTypeParameterId>, ?bound:Array<TyBoundDisplayParameter>):String {
		if (open == null)
			open = [];
		if (bound == null)
			bound = [];
		function show(type:TyType):String {
			final parameter = type.getTypeParameterIdentity();
			if (parameter != null) {
				function unknown():String {
					var position = -1;
					for (known in 0...open.length)
						if (open[known].equals(parameter))
							position = known;
					if (position < 0) {
						open.push(parameter);
						position = open.length - 1;
					}
					return "Unknown<" + position + ">";
				}
				for (entry in bound)
					if (entry.parameter.equals(parameter))
						return entry.type == null ? "Null<" + unknown() + ">" : show(entry.type);
				return unknown();
			}
			if (type.isNullable())
				return "Null<" + show(type.unwrapNull()) + ">";
			final alias = type.getAliasDefinition();
			if (alias != null) {
				final aliasArguments = type.getTypeArguments();
				return alias.getCanonicalName() + (aliasArguments.length == 0 ? "" : "<" + [for (argument in aliasArguments) show(argument)].join(", ") + ">");
			}
			if (type.isFunction()) {
				final inputs = type.getFunctionArguments();
				final result = type.getFunctionReturn() == null ? "Void" : show(type.getFunctionReturn());
				if (inputs.length == 1)
					return (inputs[0].isFunction() ? "(" + show(inputs[0]) + ")" : show(inputs[0])) + " -> " + result;
				return "(" + [for (input in inputs) show(input)].join(", ") + ") -> " + result;
			}
			if (type.isAnonymous()) {
				final fields = type.getAnonymousFields();
				if (fields.length == 0)
					return "{ }";
				fields.sort((left, right) -> left.name < right.name ? 1 : left.name > right.name ? -1 : 0);
				return "{ " + [
					for (field in fields)
						(field.isOptional ? "?" : "") + field.name + " : " + show(TyAnonymousField.valueType(field))
				].join(", ") + " }";
			}
			final identity = type.getNominalIdentity();
			if (identity == null)
				return type.getDisplay();
			final arguments = type.getTypeArguments();
			return identity.getCanonicalName() + (arguments.length == 0 ? "" : "<" + [for (argument in arguments) show(argument)].join(", ") + ">");
		}
		return show(type);
	}

	static function nominalInfoForType(index:TyperIndex, type:TyType):Null<TyNominalInfo> {
		if (index == null || type == null)
			return null;
		final nominal = TyAliasExpansion.revealNonNullable(type);
		final identity = nominal.getNominalIdentity();
		return identity == null ? index.getByFullName(nominal.getDisplay()) : index.getByFullName(identity.getCanonicalName());
	}

	/**
		Load and return one exact nominal path without accepting a same-short-name fallback.

		A directive path is already fully qualified source input. Accepting the ordinary
		short-name fallback here could misclassify `model.Api.PI` as an unrelated type
		named `PI`, which would recreate the backend spelling guess this layer removes.
	**/
	static function exactDirectiveProvider(path:String, packagePath:String, sourceDirectives:Array<HxModuleDirective>, index:TyperIndex, loader:ModuleLoader,
			?memberImport:String):Null<TyNominalInfo> {
		if (index == null || path == null || path.length == 0)
			return null;
		var provider = index.getByFullName(path);
		if (provider == null && loader != null) {
			if (memberImport != null)
				loader.ensureModuleAvailable(path);
			else
				loader.ensureTypeAvailable(path, packagePath, sourceDirectives);
			provider = index.getByFullName(path);
		}
		if (memberImport != null) {
			final holder = index.moduleFields(path);
			if (providerDefinesStaticMember(holder, memberImport))
				return holder;
		}
		return provider != null && provider.getVisibility() == HxVisibility.Public ? provider : null;
	}

	/**
		Resolve the single type or typedef alias named by one `using` directive.

		This handles direct type/alias paths such as `using mod.Tools.Alias;` and
		same-module secondary declarations (`using Main.Helper;` or `using Helper;`).
		Resolution goes through the shared `TyTypeDeclarationCatalog` and
		`TyperIndex.resolveNominalProvider`, enforcing declaration visibility and
		resolving typedef chains transitively without consulting `import` directives.
	**/
	static function usingDirectiveProvider(path:String, packagePath:String, modulePath:String, index:TyperIndex, loader:ModuleLoader):Null<TyNominalInfo> {
		if (index == null || path == null || path.length == 0)
			return null;
		final context:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: packagePath == null ? "" : packagePath,
			modulePath: modulePath == null ? "" : modulePath,
			directives: [],
			filePath: "<using directive>",
			position: HxPos.unknown(),
			parameters: []
		};
		if (loader != null)
			loader.ensureDeclarationAvailable(path, context);
		return index.resolveNominalProvider(path, context);
	}

	static function providerDefinesStaticMember(provider:TyNominalInfo, memberName:String):Bool {
		if (provider == null || memberName == null || memberName.length == 0)
			return false;
		final field = provider.fieldInfo(memberName);
		if (field != null && field.getIsStatic() && field.getIsPublic())
			return true;
		for (candidate in provider.staticMethodCandidates(memberName)) {
			final declaration = provider.declarationForSignature(candidate);
			if (declaration != null && declaration.getIsPublic())
				return true;
		}
		return false;
	}

	/** Load one module path and return every type that its current source declares. **/
	static function moduleDirectiveProviders(path:String, index:TyperIndex, loader:ModuleLoader):Array<TyNominalInfo> {
		if (path == null || path.length == 0 || index == null)
			return [];
		if (loader != null)
			loader.ensureModuleAvailable(path);
		final providers = index.getByModulePath(path);
		final holder = index.moduleFields(path);
		if (holder != null)
			providers.push(holder);
		return providers;
	}

	/**
		Load one module path (including typedef-only modules such as `haxe.macro.Tools`)
		and return every nominal static-extension provider it exposes in source order.
	**/
	static function moduleUsingProviders(path:String, index:TyperIndex, loader:ModuleLoader):Array<TyNominalInfo> {
		if (path == null || path.length == 0 || index == null)
			return [];
		if (loader != null)
			loader.ensureModuleAvailable(path);
		return index.resolveModuleUsingProviders(path);
	}

	/**
		Find a private declaration from another module named directly by `using`.

		Module-level `using M;` skips private declarations silently as Haxe 4.3.7 does,
		even when `M` contains a private declaration sharing the module's name. Direct
		subtype references (`using M.Priv;`) fail with `Cannot access private type`.
	**/
	static function inaccessibleUsingDeclaration(path:String, packagePath:String, modulePath:String, index:TyperIndex):Null<TyTypeDeclaration> {
		if (index == null || path == null || path.length == 0)
			return null;
		function check(candidate:String):Null<TyTypeDeclaration> {
			final exact = index.getTypeDeclaration(candidate);
			if (exact != null
				&& exact.getVisibility() != HxVisibility.Public
				&& exact.getModulePath() != candidate
				&& exact.getModulePath() != modulePath)
				return exact;
			return null;
		}
		final direct = check(path);
		if (direct != null)
			return direct;
		var enclosing = packagePath == null ? "" : StringTools.trim(packagePath);
		while (enclosing.length > 0) {
			final hit = check(enclosing + "." + path);
			if (hit != null)
				return hit;
			final dot = enclosing.lastIndexOf(".");
			enclosing = dot < 0 ? "" : enclosing.substr(0, dot);
		}
		return null;
	}

	static function providerIdentities(providers:Array<TyNominalInfo>):Array<TyNominalTypeId> {
		return providers == null ? [] : [for (provider in providers) provider.getIdentity()];
	}

	/**
		Reject an import or `using` directive that names nothing, as upstream does
		(haxe_ocaml-db83a). Upstream reports `import does.not.Exist;` as
		"Type not found : does.not.Exist", and a missing member of an existing
		class as "Class<haxe.Json> has no field nope". Package wildcards
		(`import pkg.*`) stay lenient: upstream accepts an empty package.
	**/
	static function requireResolvedDirectives(parsed:ParsedModule, resolved:Array<TyModuleDirective>, packagePath:String, modulePath:String, index:TyperIndex,
			loader:ModuleLoader):Void {
		final sourceDirectives = [for (directive in resolved) directive.getSource()];
		for (directive in resolved) {
			if (!directive.getKind().match(Unresolved))
				continue;
			final source = directive.getSource();
			final path = HxModuleDirective.getPath(source);
			if (HxModuleDirective.getKind(source).match(Using)) {
				final inaccessible = inaccessibleUsingDeclaration(path, packagePath, modulePath, index);
				if (inaccessible != null)
					throw new TyperError(parsed.getFilePath(), TyDirectivePosition.find(parsed.getSource(), path),
						"Cannot access private type "
						+ inaccessible.getShortName()
						+ " in module "
						+ inaccessible.getModulePath());
			}
			// Nominal resolution does not select type aliases, such as the
			// `haxe.macro.Type.TypedExpr` typedef that std `Context` imports.
			final context:TyTypeDeclaration.TyTypeResolutionContext = {
				packagePath: packagePath,
				modulePath: "",
				directives: [],
				filePath: parsed.getFilePath(),
				position: HxPos.unknown(),
				parameters: []
			};
			final separator = path.lastIndexOf(".");
			final member = separator > 0 ? path.substr(separator + 1) : "";
			final ownerPath = separator > 0 ? path.substr(0, separator) : "";
			// `import haxe.Json.nope`: a lowercase member of an existing class that declares no such field.
			if (member.length > 0 && !isUpperStartName(member) && !HxModuleDirective.getKind(source).match(Using)) {
				final owner = exactDirectiveProvider(ownerPath, packagePath, sourceDirectives, index, loader);
				if (owner != null && !owner.getIsEnum())
					throw new TyperError(parsed.getFilePath(), TyDirectivePosition.find(parsed.getSource(), path),
						"Class<"
						+ owner.getFullName()
						+ "> has no field "
						+ member);
			}
			if (loader.hasModuleSource(path)
				|| loader.ensureDeclarationAvailable(path, context) != null
				|| index.resolveTypeDeclaration(path, context) != null)
				continue;
			// A sub-type or member of a module that exists: leave its selection to typing.
			if (ownerPath.length > 0 && loader.hasModuleSource(ownerPath))
				continue;
			final message = "Type not found : " + path;
			throw new TyperError(parsed.getFilePath(), TyDirectivePosition.find(parsed.getSource(), path), message);
		}
	}

	/**
		Resolve parsed imports through the shared declaration owner before body typing.
		Pre-typing macro selection needs these same provider identities and precedence;
		this query never resolves a call's argument expressions.
	**/
	public static function resolveModuleDirectives(sourceDirectives:Array<HxModuleDirective>, packagePath:String, modulePath:String, index:TyperIndex,
			loader:ModuleLoader):Array<TyModuleDirective> {
		final out = new Array<TyModuleDirective>();
		for (source in sourceDirectives) {
			final path = HxModuleDirective.getPath(source);
			switch (HxModuleDirective.getKind(source)) {
				case Using:
					final moduleProviders = moduleUsingProviders(path, index, loader);
					if (moduleProviders.length > 0) {
						out.push(new TyModuleDirective(source, UsingType, providerIdentities(moduleProviders)));
					} else {
						final provider = usingDirectiveProvider(path, packagePath, modulePath, index, loader);
						out.push(provider == null ? new TyModuleDirective(source,
							Unresolved) : new TyModuleDirective(source, UsingType, [provider.getIdentity()]));
					}
				case ImportAll:
					final provider = exactDirectiveProvider(path, packagePath, sourceDirectives, index, loader);
					out.push(provider == null ? new TyModuleDirective(source,
						PackageWildcardImport) : new TyModuleDirective(source, StaticWildcardImport, [provider.getIdentity()]));
				case ImportNormal:
					final moduleProviders = moduleDirectiveProviders(path, index, loader);
					if (moduleProviders.length > 0) {
						out.push(new TyModuleDirective(source, TypeImport, providerIdentities(moduleProviders)));
						continue;
					}
					final exactType = exactDirectiveProvider(path, packagePath, sourceDirectives, index, loader);
					if (exactType != null) {
						out.push(new TyModuleDirective(source, TypeImport, [exactType.getIdentity()]));
						continue;
					}
					var separator = path.lastIndexOf(".");
					var resolved:Null<TyModuleDirective> = null;
					while (separator > 0 && resolved == null) {
						final ownerPath = path.substr(0, separator);
						final memberName = path.substr(separator + 1);
						final provider = exactDirectiveProvider(ownerPath, packagePath, sourceDirectives, index, loader, memberName);
						if (provider != null && memberName.indexOf(".") < 0 && providerDefinesStaticMember(provider, memberName))
							resolved = new TyModuleDirective(source, StaticMemberImport(memberName), [provider.getIdentity()]);
						separator = ownerPath.lastIndexOf(".");
					}
					out.push(resolved == null ? new TyModuleDirective(source, Unresolved) : resolved);
				case ImportAlias(_):
					final exactType = exactDirectiveProvider(path, packagePath, sourceDirectives, index, loader);
					if (exactType != null) {
						out.push(new TyModuleDirective(source, TypeImport, [exactType.getIdentity()]));
						continue;
					}
					var separator = path.lastIndexOf(".");
					var resolved:Null<TyModuleDirective> = null;
					while (separator > 0 && resolved == null) {
						final ownerPath = path.substr(0, separator);
						final memberName = path.substr(separator + 1);
						final provider = exactDirectiveProvider(ownerPath, packagePath, sourceDirectives, index, loader, memberName);
						if (provider != null && memberName.indexOf(".") < 0 && providerDefinesStaticMember(provider, memberName))
							resolved = new TyModuleDirective(source, StaticMemberImport(memberName), [provider.getIdentity()]);
						separator = ownerPath.lastIndexOf(".");
					}
					out.push(resolved == null ? new TyModuleDirective(source, Unresolved) : resolved);
			}
		}
		return out;
	}

	/**
		Resolve fields and unambiguous method values with their exact receiver type.
		Inherited storage substitutes through its declaring parent's application;
		static storage retains its shared declaration type. Method values use the
		same receiver substitution, while overloaded values still need selection.
	**/
	static function declaredMemberReadType(owner:TyNominalInfo, name:String, isStatic:Bool, ctx:TyperContext, ?receiver:TyType):Null<TyType> {
		if (owner == null)
			return null;
		final inheritedField = isStatic ? null : ctx.instanceField(name, owner);
		final selectedField = inheritedField == null ? owner.fieldInfo(name) : inheritedField;
		final fieldType = selectedField == null ? null : TyNominalApplication.fieldType(ctx.getIndex(), selectedField, receiver);
		if (fieldType != null)
			return fieldType;
		if (!isStatic) {
			owner = ctx.instanceMethodOwner(name, owner);
			if (owner == null)
				return TyNominalApplication.dynamicMemberType(ctx.getIndex(), receiver);
		}
		final candidates = isStatic ? owner.staticMethodCandidates(name) : owner.instanceMethodCandidates(name);
		if (candidates.length == 1)
			return refinedMethodReferenceType(owner, receiver, candidates[0], ctx);
		final method = isStatic ? owner.staticMethod(name) : owner.instanceMethod(name);
		if (isStatic && owner.staticMethodCandidates(name).length == 1) {
			final declaration = owner.declarationForSignature(method);
			if (declaration != null)
				return TyCallableSignature.fromDeclaration(declaration).getFunctionType();
		}
		return method == null ? null : TyType.unknown();
	}

	/**
		Select the property declaration before choosing an abstract update operator.
		A class value has type Class<T>; its resolved runtime target owns static
		properties, while an instance type owns instance properties.
	**/
	static function accessorPropertyForAccess(expression:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, position:HxPos):Null<TyPropertyInfo> {
		var receiver:Null<HxExpr> = null;
		var field = "";
		switch (expression) {
			case EField(exactReceiver, exactField):
				receiver = exactReceiver;
				field = exactField;
			case _:
		}
		if (receiver == null)
			return null;
		final runtimeTarget = TypedRuntimeTypeResolver.resolve(receiver, scope, ctx, ValueExpression);
		final runtimeOwner = runtimeTarget == null ? null : runtimeTarget.getDeclarationIdentity();
		final owner = runtimeTarget != null ? (runtimeOwner == null ? null : ctx.getIndex()
			.getByFullName(runtimeOwner.getCanonicalName())) : switch (receiver) {
				case EThis: nominalInfoForType(ctx.getIndex(), currentThisType(ctx));
				case _: nominalInfoForType(ctx.getIndex(), inferExprType(receiver, scope, ctx, position));
			};
		final property = owner == null ? null : owner.propertyInfo(field);
		return property != null && property.usesExplicitAccessors() ? property : null;
	}

	/**
		Explicit this denotes an abstract's storage type or the core String value
		type inside those bodies, and the applied class type otherwise. Member lookup
		uses this value type; the enclosing declaration can expose different methods
		with the same name.
	 */
	static function currentThisType(ctx:TyperContext):TyType {
		if (ctx == null)
			return TyType.unknown();
		final current = ctx.currentClass();
		if (current == null)
			return TyType.unknown();
		if (Std.isOfType(current, TyAbstractInfo))
			return (cast current : TyAbstractInfo).getUnderlyingType();
		// The core String declaration supplies members for the language value type.
		// A qualified class such as custom.String remains an ordinary class below.
		if (current.getIdentity().getCanonicalName() == "String")
			return TyType.fromHintText("String");
		return appliedReceiver(current);
	}

	/** The nominal view keeps the receiver's own type parameters for member lookup. */
	static function appliedReceiver(current:TyNominalInfo):TyType {
		return TyType.nominal(current.getIdentity(), [
			for (parameter in TyNominalApplication.parameterIds(current))
				TyType.typeParameter(parameter)
		], current.getFullName());
	}

	static function declarePatternBindings(scope:TyFunctionEnv, pattern:HxSwitchPattern, baseTy:TyType, ctx:TyperContext, pos:HxPos,
			?elements:Array<TyType>):Void {
		TySwitchPatternBindings.declare(scope, pattern, baseTy,
			(input, name, arity, suffix) -> TyEnumPatternArguments.resolve(input, name, arity, ctx, pos, suffix), elements,
			(extractorPattern, text,
					matched) -> TySwitchPatternBindings.typeExtractor(extractorPattern, text, matched, scope,
					(expression, env) -> inferExprType(expression, env, ctx, pos)),
			new TyEnumCaseRefinement(scope, ctx, pos));
	}

	/** Guards share ordinary expression inference, but must supply a Boolean condition. */
	static function inferSwitchGuard(guard:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Void {
		final expected = TyType.fromHintText("Bool");
		final actual = inferExprType(guard, scope, ctx, pos, expected);
		if (!scope.isUntypedContext()
			&& !TyFieldAssignment.explicitlyUntyped(guard)
			&& !actual.isNoNormalCompletion()
			&& (actual.isUnknown() || actual.isUnresolved() || overloadArgScore(expected, actual, [], ctx.getIndex()) < 0))
			throw new TyperError(ctx.getFilePath(), pos, actual.getDisplay() + " should be Bool in a switch guard");
	}

	/** Whether `owner` is an enum declaration that owns a constructor named `name` (ignoring synthetic metadata fields). */
	static function isDeclaredEnumConstructor(owner:Null<TyNominalInfo>, name:String):Bool {
		if (owner == null || !owner.getIsEnum() || owner.getEnumDeclaration() == null || name == null || name.length == 0)
			return false;
		for (ctor in owner.getEnumDeclaration().getConstructors())
			if (ctor.name == name)
				return true;
		return false;
	}

	/** Patterns constrain omitted inputs before either switch form declares payload locals. */
	static function inferSwitchInput(scrutinee:HxExpr, patterns:Array<HxSwitchPattern>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):TyType {
		final actual = inferExprType(scrutinee, scope, ctx, pos);
		if (!actual.isUnknown() || !scope.getInference().canReceiveContext(scrutinee, scope))
			return actual;
		final expected = TyEnumPatternInput.resolve(patterns, ctx, pos);
		return expected == null ? actual : inferExprType(scrutinee, scope, ctx, pos, expected);
	}

	static function buildTypedClasses(parsed:ParsedModule, index:TyperIndex, loader:ModuleLoader, modulePath:String,
			deferProgramLowering:Bool = false):TypedClassBuildResult {
		final inputRevision = index == null ? 0 : index.getInferenceRevision();
		if (index != null) {
			index.getMethodBodyResults().configure(declaration -> inferDeclaredMethodResult(declaration, index, loader));
			index.getFieldInitializerTypes().configure((field, source) -> inferDeclaredFieldType(field, source, index, loader));
		}
		final declaration = parsed.getDecl();
		final packagePath = HxModuleDecl.getPackagePath(declaration);
		final directives = HxModuleDecl.getDirectives(declaration);
		final resolvedDirectives = resolveModuleDirectives(directives, packagePath, modulePath, index, loader);
		// A root-only index, a loader without the standard library, a request with
		// `--macro` initializers, or a loaded build macro cannot prove that an import
		// names nothing; see TyperContext.hasDeclarationLoader.
		if (index != null && loader != null && loader.declarationsAreComplete() && !index.hasBuildMacro())
			requireResolvedDirectives(parsed, resolvedDirectives, packagePath, modulePath, index, loader);
		TyClassArgumentBounds.validateDeclarations(parsed, modulePath, index, (expected, supplied) -> constraintAccepts(expected, supplied, index));
		final mainClass = HxModuleDecl.getMainClass(declaration);
		final typedClasses = new Array<TypedClass>();
		var mainFunctions = new Array<TyFunctionEnv>();

		for (classDeclaration in HxModuleDecl.getClasses(declaration)) {
			final className = HxClassDecl.getName(classDeclaration);
			final semanticInfo = index == null ? null : index.getForSourceClass(classDeclaration);
			final classFullName = semanticInfo == null ? ((packagePath == null || packagePath.length == 0) ? className : packagePath
				+ "."
				+ className) : semanticInfo.getFullName();
			final context = new TyperContext(index, parsed.getFilePath(), modulePath, packagePath, directives, classFullName, loader, resolvedDirectives);
			// An abstract constructor must assign `this` on every completing path (haxe_ocaml-vitgz).
			if (index != null && index.getAbstractByFullName(classFullName) != null)
				for (fn in HxClassDecl.getFunctions(classDeclaration))
					if (HxFunctionDecl.getName(fn) == "new" && !HxFunctionDecl.getIsStatic(fn) && HxFunctionDecl.getHasBody(fn))
						// Parameters and the abstract's mutable static fields are run-time
						// values as range bounds; an inline constant is not.
						TyAbstractConstructorInitialization.require(HxFunctionDecl.getBody(fn), parsed.getFilePath(), HxFunctionDecl.getPos(fn),
							[for (argument in HxFunctionDecl.getArgs(fn)) HxFunctionArg.getName(argument)].concat([
								for (field in HxClassDecl.getFields(classDeclaration))
									if (HxFieldDecl.getIsStatic(field) && !HxFieldDecl.getIsFinal(field)) HxFieldDecl.getName(field)
							]));
			final headerTypes = resolveClassHeaderTypes(classDeclaration, context);
			final typedFunctions = new Array<TypedFunction>();
			final typedFieldInitializers = new Array<TypedFieldInitializer>();
			final functionEnvironments = new Array<TyFunctionEnv>();
			final resolvers = buildTypedBodyResolvers(context);
			final typeResolver = resolvers.typeResolver;
			final callResolver = resolvers.callResolver;
			final memberResolver = resolvers.memberResolver;
			for (field in HxClassDecl.getFields(classDeclaration)) {
				final initializer = HxFieldDecl.getInit(field);
				final fieldInfo = semanticInfo == null ? null : semanticInfo.fieldInfo(HxFieldDecl.getName(field));
				if (fieldInfo != null)
					validateClassArguments(fieldInfo.getType(), context, HxFieldDecl.getPos(field));
				if (initializer == null || fieldInfo == null)
					continue;
				final fieldType = index == null ? fieldInfo.getType() : index.getFieldInitializerTypes().initializerExpectedType(fieldInfo);
				final initializerType = TypedFieldInitialization.expectedType(fieldInfo, fieldType);
				final fieldControls = new TyControlScope(fieldInfo.getCanonicalKey(), TypedBodyFingerprint.forExpression(initializer), Initializer);
				final fieldEnvironment = new TyFunctionEnv(fieldInfo.getName(), [], [], fieldType, fieldType, fieldInfo.getCanonicalKey(), null, false, 0,
					fieldInfo.getIsStatic(), fieldControls);
				// Record declarations and control destinations before building immutable nodes.
				// The initializer owns this traversal; only nested source functions accept returns.
				final initial = inferExprType(initializer, fieldEnvironment, context, HxFieldDecl.getPos(field), initializerType);
				// Erased storage alone cannot authorize a primitive field projection.
				if (initializerType != null && initializerType.unwrapNull().isPrimitive() && !initial.hasUnknownComponent()) {
					final storage = TyAbstractConversionViews.underlyingStorage(index, initial.unwrapNull());
					if (storage != null
						&& storage.isDynamic()
						&& !TyFieldAssignment.explicitlyUntyped(initializer)
						&& !TyValueCompatibility.accepts(index, initializerType, initial, initializer))
						throw new TyperError(context.getFilePath(), HxFieldDecl.getPos(field),
							initial.getDisplay() + " should be " + initializerType.getDisplay());
				}
				fieldEnvironment.sealInference();
				if (index != null && inputRevision != index.getInferenceRevision())
					return {classes: [], mainFunctions: [], resolvedDirectives: resolvedDirectives};
				final fieldReplay = fieldEnvironment.createBodyReplay();
				final typedInitializer = TypedBodyBuilder.buildExpression(initializer, HxFieldDecl.getPos(field), fieldReplay, typeResolver, callResolver,
					memberResolver, initializerType);
				typedFieldInitializers.push(new TypedFieldInitializer(fieldInfo,
					TypedFieldInitialization.adapt(context.getIndex(),
						fieldInfo, initializerType == null || TyFieldAssignment.explicitlyUntyped(initializer) ? typedInitializer : typeResolver.convertValue(typedInitializer,
							initializerType, {
						source: null,
						environment: fieldReplay,
						fallback: HxFieldDecl.getPos(field)
					}), context.getFilePath(), method -> initializerBody(method, index, loader))));
				fieldReplay.assertReplayComplete();
			}
			final authoredFunctions = HxClassDecl.getFunctions(classDeclaration);
			// A macro function of a target compile is typed as its bodyless target view
			// (`omitsMacroBody`); the arrays below stay aligned with the authored functions.
			final sourceFunctions = new Array<HxFunctionDecl>();
			final omittedBodies = new Array<Bool>();
			final signatureOnlyFunctions = new Array<Bool>();
			final semanticDeclarations = new Array<Null<TyDeclarationInfo>>();
			final functionIdentities = new Array<String>();
			final seenFunctions = new haxe.ds.StringMap<Bool>();
			for (functionIndex in 0...authoredFunctions.length) {
				final authoredFunction = authoredFunctions[functionIndex];
				final semanticDeclaration = semanticInfo == null ? null : semanticInfo.declarationForSource(authoredFunction);
				if (semanticDeclaration != null
					&& !semanticDeclaration.getIsStatic()
					&& semanticDeclaration.getMetadata().contains("override"))
					context.requireOverridable(semanticDeclaration);
				// A secondary signature keeps its own argument types in the index for overload
				// lookup; omitting it from `typedFunctions` avoids duplicating the primary field.
				final key = (HxFunctionDecl.getIsStatic(authoredFunction) ? "static|" : "instance|") + HxFunctionDecl.getName(authoredFunction);
				final signatureOnly = seenFunctions.exists(key)
					&& !HxFunctionDecl.getHasBody(authoredFunction)
					&& HxFunctionDecl.getMetadata(authoredFunction).indexOf("overload") >= 0;
				seenFunctions.set(key, true);
				final macroBody = !signatureOnly && omitsMacroBody(authoredFunction, semanticDeclaration, className, context);
				final omitted = signatureOnly || macroBody;
				final sourceFunction = macroBody ? TyMacroTargetView.declaration(authoredFunction) : authoredFunction;
				final functionIdentity = TypedFunction.stableIdentityFor(className, functionIndex, sourceFunction, semanticDeclaration);
				var settledRecursive = false;
				var functionEnvironment = if (!omitted
					&& semanticDeclaration != null
					&& index != null
					&& semanticDeclaration.getSignature().getReturnType().isUnknown()
					&& !index.getMethodBodyResults().hasChecked(semanticDeclaration)
					&& !index.getMethodBodyResults().isActive(semanticDeclaration)) {
					index.getMethodBodyResults()
						.trackDirect(semanticDeclaration, onResult -> typeFunction(sourceFunction, context, functionIdentity, semanticDeclaration, onResult),
							() -> settledRecursive = true);
				} else {
					typeFunction(sourceFunction, context, functionIdentity, semanticDeclaration);
				};
				// When `trackDirect` discovered recursion while this method was still open and then
				// settled it into `checked`, re-type the body once against the settled signature so
				// retained call/callback constraints (e.g. `params.map(printComplexType)`) match
				// `TypedBodyBuilder` replay under the settled checked result.
				if (settledRecursive && index != null && inputRevision == index.getInferenceRevision())
					functionEnvironment = typeFunction(sourceFunction, context, functionIdentity, semanticDeclaration);
				sourceFunctions.push(sourceFunction);
				omittedBodies.push(omitted);
				signatureOnlyFunctions.push(signatureOnly);
				semanticDeclarations.push(semanticDeclaration);
				functionIdentities.push(functionIdentity);
				functionEnvironments.push(functionEnvironment);
				// A function with no value-returning statement still has its finalized
				// Void result; expression-only evidence would leave callers unresolved.
				// An omitted macro body proves no result.
				if (!omitted && semanticDeclaration != null && semanticDeclaration.getSignature().getReturnType().isUnknown())
					context.recordInferredReturnType(semanticDeclaration, functionEnvironment.getReturnType(),
						functionEnvironment.isSettledOpenFunctionReturn());
				// Stop a doomed module pass as soon as caller input or null-field refinement
				// advances the inference revision so later methods (such as `main`) do not populate
				// checked method results out of declaration order before the module restarts.
				if (index != null && inputRevision != index.getInferenceRevision())
					return {classes: [], mainFunctions: [], resolvedDirectives: resolvedDirectives};
			}

			// The declaration index is built before bodies are typed, so an unannotated
			// method initially has an Unknown result. Retry only unresolved callers after
			// every concrete body result in this class is available. This keeps method
			// order from changing inference without retyping already settled functions.
			var pendingReturnInference = [
				for (functionIndex in 0...sourceFunctions.length)
					if (!omittedBodies[functionIndex]
						&& semanticDeclarations[functionIndex] != null
						&& semanticDeclarations[functionIndex].getSignature().getReturnType().isUnknown()
						&& (functionEnvironments[functionIndex].getReturnExprType().isUnknown()
							|| functionEnvironments[functionIndex].getReturnExprType().isDynamic())) functionIndex
			];
			while (pendingReturnInference.length > 0) {
				var progress = false;
				final stillPending = new Array<Int>();
				for (functionIndex in pendingReturnInference) {
					final functionEnvironment = typeFunction(sourceFunctions[functionIndex], context, functionIdentities[functionIndex],
						semanticDeclarations[functionIndex]);
					functionEnvironments[functionIndex] = functionEnvironment;
					if (context.recordInferredReturnType(semanticDeclarations[functionIndex], functionEnvironment.getReturnType(),
						functionEnvironment.isSettledOpenFunctionReturn())) {
						progress = true;
					} else if (functionEnvironment.getReturnExprType().isUnknown()
						|| functionEnvironment.getReturnExprType().isDynamic()) {
						stillPending.push(functionIndex);
					}
				}
				if (!progress)
					break;
				pendingReturnInference = stillPending;
			}

			// A caller with a written return type can still depend on a later helper's
			// inferred result. Retry its open field writes once, before replay freezes
			// the selected setter. A successful refinement restarts the module as usual.
			for (functionIndex in 0...sourceFunctions.length) {
				if (index != null && inputRevision != index.getInferenceRevision())
					break;
				if (functionEnvironments[functionIndex].getInference().pendingFieldInput)
					functionEnvironments[functionIndex] = typeFunction(sourceFunctions[functionIndex], context, functionIdentities[functionIndex],
						semanticDeclarations[functionIndex]);
			}

			// A later call or field assignment may have solved an earlier input or field.
			// Restart before immutable replay validates operands retained under the earlier context.
			if (index != null && inputRevision != index.getInferenceRevision())
				return {classes: [], mainFunctions: [], resolvedDirectives: resolvedDirectives};
			for (functionIndex in 0...sourceFunctions.length) {
				if (signatureOnlyFunctions[functionIndex])
					continue;
				final built = TypedBodyBuilder.buildFunction(className, functionIndex, sourceFunctions[functionIndex], semanticDeclarations[functionIndex],
					functionEnvironments[functionIndex], typeResolver, callResolver, memberResolver);
				typedFunctions.push(omittedBodies[functionIndex] ? built.withOmittedBody(authoredFunctions[functionIndex]) : built);
			}
			if (classDeclaration == mainClass)
				mainFunctions = functionEnvironments;
			typedClasses.push(new TypedClass(classDeclaration, semanticInfo, typedFunctions, typedFieldInitializers, headerTypes.extendsType,
				headerTypes.implementsTypes, headerTypes.interfaceExtendsTypes,
				null, semanticInfo == null || index == null ? null : index.getFieldInitializerTypes()
				.publish(semanticInfo)));
		}

		// JavaScript uses authored Map providers. Resolve collection syntax while
		// declarations are indexed; other targets retain their physical-storage passes.
		if (index != null)
			index.undeclaredValueNames(parsed.getFilePath()).requireDeclared(index);
		final collections = index != null
			&& loader != null
			&& loader.hasDefine("js") ? TypedMapProviderLowering.lowerClasses(typedClasses, index) : typedClasses;
		final loweredClasses = index == null
			|| deferProgramLowering ? collections : TypedAbstractOperatorLowering.lowerClasses(collections, index, parsed.getFilePath());
		return {classes: loweredClasses, mainFunctions: mainFunctions, resolvedDirectives: resolvedDirectives};
	}

	/**
		Whether `fn` is a macro function whose body this compile does not type: a target compile
		(`TyperContext.omitsMacroBodies`). Upstream types a macro body only in its macro context,
		which for hxhx is the project-macro plugin build. The index decides this once per
		declaration, when it gives the function its target view (`TyMacroTargetView`); the rule
		below is for a function without an indexed declaration.
	**/
	static function omitsMacroBody(fn:HxFunctionDecl, declaration:Null<TyDeclarationInfo>, className:String, context:TyperContext):Bool {
		if (declaration != null)
			return declaration.hasMacroTargetView();
		return context.omitsMacroBodies() && TyMacroTargetView.applies(fn, className, context.getFilePath());
	}

	/**
		Make every type named by `extends` or `implements` available before typing the class body.

		Class headers are part of typing even when no method expression mentions the
		parent. Resolving them through the ordinary context lets the existing lazy
		loader find, prepare, and index the owning module without scanning unrelated
		source files. Parsing the header as a type also discovers generic arguments.
	**/
	static function resolveClassHeaderTypes(classDeclaration:HxClassDecl, context:TyperContext):TypedClassHeaderTypes {
		// Header loading can resolve a provider after the declaration index was
		// built. Keep the index's exact generic binders while selecting that provider.
		final owner = context.currentClass();
		final typeParameters = owner != null && Std.isOfType(owner, TyClassInfo) ? (cast owner : TyClassInfo).getTypeParameterIds() : [];
		final extendsPath = HxClassDecl.getExtendsPath(classDeclaration);
		final extendsType = extendsPath != null
			&& StringTools.trim(extendsPath).length > 0 ? resolveTypeInContext(TyType.fromHintText(extendsPath), context, typeParameters) : null;
		final implementsTypes = new Array<TyType>();
		for (implementedPath in HxClassDecl.getImplementsPaths(classDeclaration))
			if (implementedPath != null && StringTools.trim(implementedPath).length > 0)
				implementsTypes.push(resolveTypeInContext(TyType.fromHintText(implementedPath), context, typeParameters));
		final interfaceExtendsTypes = [
			for (path in HxClassDecl.getInterfaceExtendsPaths(classDeclaration))
				resolveTypeInContext(TyType.fromHintText(path), context, typeParameters)
		];
		return {extendsType: extendsType, implementsTypes: implementsTypes, interfaceExtendsTypes: interfaceExtendsTypes};
	}

	/**
		Type a parsed module into a minimal `TypedModule`.

		Why:
		- Later stages (macro expansion + backend codegen) need a stable typed
		  surface, even before we implement the full Haxe type system.
		- For `hih-compiler` acceptance, we care about determinism and basic type
		  inference for literals and simple `return` expressions.

		What:
		- Builds a `TyModuleEnv` containing:
		  - package/import summary
		  - a `TyClassEnv` with per-function environments

		How:
		- Stage 3: we build a real local scope per function (params + locals) and
		  infer return types when no explicit return hint exists.
	**/
	public static function typeModule(m:ParsedModule):TypedModule {
		final decl = m.getDecl();
		final pkg = HxModuleDecl.getPackagePath(decl);
		final directives = HxModuleDecl.getDirectives(decl);
		final cls = HxModuleDecl.getMainClass(decl);
		final built = buildTypedClasses(m, null, null, "");
		final classEnv = new TyClassEnv(HxClassDecl.getName(cls), built.mainFunctions);
		final env = new TyModuleEnv(pkg, directives, classEnv, built.resolvedDirectives);
		return new TypedModule(m, env, built.classes);
	}

	/**
		Type a resolved module using a shared program index.

		Why
		- Stage 3.3 needs cross-module knowledge (imports, class fields, statics)
		  to type `Util.ping()` and `this.x` in upstream-shaped code.
		- Lookup can queue a candidate after reading only its declarations. Complete
		  its signatures before retaining the exact semantic owner of each class.
	**/
	public static function typeResolvedModule(m:ResolvedModule, index:TyperIndex, ?loader:ModuleLoader, deferProgramLowering:Bool = false):TypedModule {
		if (loader != null)
			loader.prepareSignatureDependencies(m);
		final pm = ResolvedModule.getParsed(m);
		final decl = pm.getDecl();
		final pkg = HxModuleDecl.getPackagePath(decl);
		final directives = HxModuleDecl.getDirectives(decl);
		final cls = HxModuleDecl.getMainClass(decl);
		// Calls later in this module can solve an earlier method's omitted input.
		// Rebuild unpublished snapshots until the request-owned input evidence is stable.
		var built:TypedClassBuildResult;
		var beforeInputs:Int;
		do {
			beforeInputs = index.getInferenceRevision();
			built = buildTypedClasses(pm, index, loader, ResolvedModule.getModulePath(m), deferProgramLowering);
		} while (beforeInputs != index.getInferenceRevision());
		final classEnv = new TyClassEnv(HxClassDecl.getName(cls), built.mainFunctions);
		final env = new TyModuleEnv(pkg, directives, classEnv, built.resolvedDirectives);
		final typed = new TypedModule(pm, env, built.classes, 1, ResolvedModule.getSourceOrigin(m), ResolvedModule.getConditionalCompilation(m),
			ResolvedModule.getGeneratedDeclarations(m));
		index.recordTypedInputRevision(typed, m, deferProgramLowering);
		return typed;
	}

	/** Infer storage from its own initializer under the declaring module's names and binders. */
	static function inferDeclaredFieldType(field:TyFieldInfo, source:HxFieldDecl, index:TyperIndex, loader:ModuleLoader):TyType {
		final module = index.getRegisteredModule(field.getModulePath());
		if (module == null)
			return TyType.unknown();
		final parsed = ResolvedModule.getParsed(module);
		final declaration = parsed.getDecl();
		final packagePath = HxModuleDecl.getPackagePath(declaration);
		final directives = HxModuleDecl.getDirectives(declaration);
		final resolved = resolveModuleDirectives(directives, packagePath, field.getModulePath(), index, loader);
		final context = new TyperContext(index, parsed.getFilePath(), field.getModulePath(), packagePath, directives, field.getOwner().getCanonicalName(),
			loader, resolved);
		final initializer = HxFieldDecl.getInit(source);
		final owner = context.currentClass();
		final parameters = field.getIsStatic() || owner == null ? [] : TyNominalApplication.parameterIds(owner);
		final scope = new TyFunctionEnv(field.getName(), [], [], field.getType(), field.getType(), field.getCanonicalKey(), null, false, 0,
			field.getIsStatic(), new TyControlScope(field.getCanonicalKey(), TypedBodyFingerprint.forExpression(initializer), Initializer), null, parameters);
		final result = inferExprType(initializer, scope, context, HxFieldDecl.getPos(source));
		if (field.getType().isUnknown() && initializer != null) {
			final staticsOwner = classStaticsOwner(initializer, scope, context);
			if (staticsOwner != null)
				index.getFieldInitializerTypes().recordStaticsOwner(field, staticsOwner);
		}
		scope.sealInference();
		return result;
	}

	/** Bind on-demand inference of unannotated fields and method results onto `context`'s index. */
	static function configureLazyInference(context:TyperContext, loader:Null<ModuleLoader>):Void {
		final index = context == null ? null : context.getIndex();
		if (index == null)
			return;
		index.getMethodBodyResults().configure(declaration -> inferDeclaredMethodResult(declaration, index, loader));
		index.getFieldInitializerTypes().configure((field, source) -> inferDeclaredFieldType(field, source, index, loader));
	}

	/**
		The type of one expression in `context`'s module and class, outside any method body.

		`Context.typeof` in a project macro uses it when no enclosing call-site scope is available:
		the expression is typed at the macro call's module, with its imports and the class's
		statics, as `inferDeclaredFieldType` types a field initializer. A typing failure is thrown
		as `TyperError`. It runs before the request types its modules, so it binds the index's
		on-demand inference of unannotated fields and method results, as `buildTypedClasses` does.
	**/
	public static function typeStandaloneExpression(expression:HxExpr, context:TyperContext, loader:Null<ModuleLoader>, position:HxPos,
			?useScope:TyFunctionEnv):TyType {
		configureLazyInference(context, loader);
		final key = "<macro-typeof>";
		final scope = useScope != null ? useScope.copyForInference() : new TyFunctionEnv(key, [], [], TyType.unknown(), TyType.unknown(), key, null, false, 0,
			true, new TyControlScope(key, TypedBodyFingerprint.forExpression(expression), Initializer), null, []);
		scope.markSpeculative();
		final result = inferExprType(expression, scope, context, position);
		if (!scope.getInference().isSealed())
			scope.sealInference();
		return result;
	}

	/**
		Infer and build the full structural `TypedExpr` tree for one standalone expression in
		`context`'s module and class, returning both the built `TypedExpr` and its inferred `TyType`.

		Used by `MacroTypeServices.typeExpr` so `Context.typeExpr` returns real typed AST nodes.
		Accepts an optional pre-seeded `baseScope` so call-site local scopes can thread cleanly into
		expression typing without duplicating inference or typed-body construction.
		A field initializer supplies its expected type for both inference and replay.
	**/
	public static function typeAndBuildStandaloneExpression(expression:HxExpr, context:TyperContext, loader:Null<ModuleLoader>, position:HxPos,
			?baseScope:TyFunctionEnv, ?expected:TyType):{
		typed:TypedExpr,
		type:TyType
	} {
		configureLazyInference(context, loader);
		final key = "<macro-typeExpr>";
		final scope = baseScope != null ? baseScope.copyForStandaloneReplay(expression) : new TyFunctionEnv(key, [], [], TyType.unknown(), TyType.unknown(),
			key, null, false, 0, true, new TyControlScope(key, TypedBodyFingerprint.forExpression(expression), Initializer), null, []);
		return buildScopedExpression(expression, context, position, scope, expected);
	}

	/** A method with a written result can still constrain a field. Infer all
		bodies in the declaring context before the loader freezes any of them.
		An incomplete anonymous result can inform a sibling's write locally
		without becoming a checked method result in the shared index. */
	public static function prepareMacroFieldInference(context:TyperContext, loader:Null<ModuleLoader>):Void {
		final owner = context.currentClass();
		if (owner == null)
			return;
		configureLazyInference(context, loader);
		final index = context.getIndex();
		final fields = index.getFieldInitializerTypes();
		if (!Lambda.exists(owner.getFieldInfos(), fields.isOpenNominal))
			return;
		final declarations = owner.getDeclarations();
		var revision:Int;
		var learnedShape:Bool;
		do {
			revision = index.getInferenceRevision();
			learnedShape = false;
			for (declaration in declarations) {
				if (!declaration.getHasBody())
					continue;
				typeFunction(declaration.getSourceDeclaration(), context, declaration.getIdentity().getCanonicalKey(), declaration, result -> {
					if (declaration.getSignature().getReturnType().isUnknown()
						&& !result.complete
						&& result.type.isAnonymous()
						&& context.recordInferredReturnType(declaration, result.type))
						learnedShape = true;
				});
			}
		} while (learnedShape || revision != index.getInferenceRevision());
	}

	/** An executable wrapper owns its declaration's inference in the macro index.
		Unlike a speculative Context query, its member calls can constrain open
		field types before the selected argument slots are replayed. The wrapper
		itself declares the value parameters and their defaults. */
	public static function typeAndBuildMacroMethod(expression:HxExpr, context:TyperContext, loader:Null<ModuleLoader>, declaration:TyDeclarationInfo) {
		configureLazyInference(context, loader);
		final source = declaration.getSourceDeclaration();
		final scope = setupFunctionEnv(source, context, declaration.getIdentity()
			.getCanonicalKey(), declaration, HxFunctionDecl.getBody(source), false, false);
		return buildScopedExpression(expression, context, declaration.getPosition(), scope);
	}

	static function buildScopedExpression(expression:HxExpr, context:TyperContext, position:HxPos, scope:TyFunctionEnv,
			?expected:TyType):{typed:TypedExpr, type:TyType} {
		final result = inferExprType(expression, scope, context, position, expected);
		scope.sealInference();
		final replay = scope.createBodyReplay(true);
		final resolvers = buildTypedBodyResolvers(context);
		final typed = TypedBodyBuilder.buildExpression(expression, position, replay, resolvers.typeResolver, resolvers.callResolver, resolvers.memberResolver,
			expected);
		replay.assertReplayComplete();
		return {typed: typed, type: result};
	}

	/**
		Construct the shared `TypedBodyBuilder` type, call, and member resolvers bound to `context`.
		Shared by class-body typing (`buildTypedClasses`) and standalone macro expression typing
		(`typeAndBuildStandaloneExpression`).
	**/
	static function buildTypedBodyResolvers(context:TyperContext):{
		typeResolver:TypedExprTypeResolver,
		callResolver:TypedCallDeclarationResolver,
		memberResolver:TypedMemberDeclarationResolver
	} {
		final positionOf = TyConversionPosition.resolver(context);
		function caller(site:TyConversionPosition.Site):TypedExpr
			return TyConversionPosition.member(context.currentClass(), site.environment.getName(), positionOf(site.source, site.fallback));
		final typeResolver:TypedExprTypeResolver = {
			tracesDisabled: context.hasDefine("no-traces"),
			operationPosition: positionOf,
			isAbstractType: function(type) {
				final identity = TyAliasExpansion.revealNonNullable(type).getNominalIdentity();
				return identity != null
					&& context.getIndex() != null
					&& context.getIndex().getAbstractByFullName(identity.getCanonicalName()) != null;
			},
			callerPosition: caller,
			enumMatch: (expression, position, environment) -> enumMatchSwitch(expression, environment, context, position),
			callRewrite: (expression, position, environment) -> callRewrite(expression, environment, context, position),
			// Reads the receiver in a copied environment, so the typed-body replay is unchanged.
			abstractFieldReader: (object, field, position,
				environment) -> abstractFieldReader(object, inferExprType(object, environment.copyForInference(), context, position), field, context),
			callableTarget: type -> TyReceiverMemberLookup.callableTarget(type, context.getIndex()),
			lambdaType: function(names, body, argumentTypes, signature, position, lexicalEnvironment) {
				return inferLambdaType(names, body, argumentTypes, lexicalEnvironment.copyForInference(), context, position, signature);
			},
			expressionType: function(expression, position, lexicalEnvironment, expected) {
				final type = inferExprType(expression, lexicalEnvironment.copyForInference(), context, position, expected);
				// A contextual method conversion runs in the completing branch, at its own source line.
				if (expected != null
					&& !expected.isDynamic()
					&& (expression.match(ESourceIf(_, _, _, _)) || expression.match(ESourceTry(_, _, _)))
					&& TyAbstractMethodConversion.select(context.getIndex(), expected, type) != null)
					return expected;
				return type;
			},
			macroQuotation: function(quote, position, lexicalEnvironment) {
				return lowerMacroQuotation(quote, lexicalEnvironment.copyForInference(), context, position);
			},
			callTargetType: function(expression, position, lexicalEnvironment) {
				final scope = lexicalEnvironment.copyForInference();
				final method = resolveStaticMethodValue(expression, scope, context);
				return method != null
					|| resolveInstanceMethodValue(expression, scope, context,
						position) != null ? inferExprValueType(expression, scope, context, position, null) : inferExprType(expression, scope, context, position);
			},
			declaredType: function(hint, lexicalEnvironment) {
				return typeFromHintInContext(hint, context, lexicalEnvironment);
			},
			runtimeTypeTarget: function(expression, lexicalEnvironment, namespace) {
				return TypedRuntimeTypeResolver.resolve(expression, lexicalEnvironment, context, namespace);
			},
			catchUse: function(binding) {
				return context.hasDefine("neko")
					|| context.hasDefine("cpp")
					|| context.hasDefine("js") ? TypedCatchUse.resolve(binding, context) : null;
			},
			convertThrownValue: function(value) {
				return context.hasDefine("js") ? TypedCatchUse.wrapJsThrownValue(value, context) : value;
			},
			enumPatternArguments: function(input, name, arity, position, suffix) {
				return TyEnumPatternArguments.resolve(input, name, arity, context, position, suffix);
			},
			caseEquations: (scope, position) -> new TyEnumCaseRefinement(scope, context, position),
			switchPatterns: function(input, patterns, position, ?extractorType) {
				return TyNamedPatternResolver.resolve(input, patterns, context, position, extractorType);
			},
			enumSwitchCoverage: function(input, patterns, position, isCapture, ?extractorType) {
				return TyEnumSwitchCoverage.proves(input, patterns, context, position, isCapture, extractorType)
					|| TySwitchTyping.provesValueCoverage(input, patterns, context);
			},
			matchedTypeHasSwitchConstant: function(matchedType, name) {
				if (matchedType == null || name == null || name.length == 0 || context.getIndex() == null)
					return false;
				final revealed = TyAliasExpansion.revealNonNullable(matchedType);
				final identity = revealed.getNominalIdentity();
				if (identity == null)
					return false;
				final owner = context.getIndex().getByFullName(identity.getCanonicalName());
				if (owner == null)
					return false;
				if (isDeclaredEnumConstructor(owner, name))
					return true;
				final field = owner.fieldInfo(name);
				if (field == null)
					return false;
				final current = context.currentClass();
				final accessible = field.getIsPublic() || (current != null && current.getIdentity().equals(owner.getIdentity()));
				return accessible && TypedMemberResolution.isSwitchConstantField(field, false);
			},
			isDynamicMemberWrite: function(expression, position, environment) {
				return dynamicMemberWriteName(expression, environment, context, position) != null;
			},
			contextualEnumExpected: function(expression, peerType, environment) {
				return TyContextualEnumContext.comparisonRightExpected(expression, peerType, environment, context);
			},
			publishLocalCall: (callable, arguments,
				types) -> TyCallbackArgumentContext.publish(TyCallableSignature.fromFunctionValue(callable), arguments, types, context.getIndex()),
			publishConvertedCallback: function(binding, arguments, types) {
				final signature = TyCallableSignature.fromFunctionValue(binding.getFunctionType());
				return TyCallbackArgumentContext.publishSlots(signature, arguments, types, context.getIndex(), binding.getSlots());
			},
			convertValue: function(value, expected, ?site) {
				if (value.getTag() == RuntimeTypeValue && expected.getClassValueScheme() == null) {
					final scheme = TyClassValueScheme.select(value.getRuntimeTypeTarget(), context.getIndex());
					if (scheme != null && scheme.accepts(expected)) {
						final declared = TyClassValueScheme.convert(value, TyType.classValue(scheme));
						return TyClassValueScheme.convert(declared, expected);
					}
				}
				final schemeContext = TyClassValueScheme.convert(value, expected);
				if (schemeContext != null)
					return schemeContext;
				final classContext = TypedArrayClassContext.convert(value, expected);
				if (classContext != null)
					return classContext;
				final conversion = TyAbstractMethodConversion.select(context.getIndex(), expected, value.getType());
				if (conversion != null)
					return conversion.apply(value, site != null && conversion.getDeclaration().hasCallerPosition ? caller(site) : null);
				if (expected.unwrapNull().getSemanticKey() == value.getType().unwrapNull().getSemanticKey())
					return value;
				// Initializers and returns must materialize declared header conversions
				// too; accepting their type does not unwrap the target's stored value.
				// Nullable storage admits the converted non-null value; literal
				// null must retain its value and skip conversion effects.
				final storageType = expected.isNullable() && !value.getType().isNullLiteral() ? expected.unwrapNull() : expected;
				final storage = TyImplicitConversionPlan.select(context.getIndex(), storageType, value.getType());
				if (storage != null && storage.canConvertAbstractValue())
					return storage.apply(value);
				// A structure destination reads an abstract value through the declared `to` type
				// that supplies it (`Wrapped<Array<Int>>` as an `Iterable<Int>`); the view keeps the
				// storage and shows backends the members they retain (haxe_ocaml-uyvpx).
				if (TyAliasExpansion.reveal(storageType).isAnonymous() && !value.getType().isAnonymous())
					for (view in TyAbstractConversionViews.declaredOutputs(context.getIndex(), value.getType()))
						if (TyStructuralConstraint.constrain(context.getIndex(), new TyInferenceSolver("structural-view"), TyInferenceSolver.fromType(view),
							storageType)) {
							var castType = view;
							if (TyAliasExpansion.reveal(view).isAnonymous()) {
								final underlying = TyAbstractConversionViews.underlyingStorage(context.getIndex(), value.getType());
								if (underlying != null
									&& !TyAliasExpansion.reveal(underlying).isAnonymous()
									&& TyStructuralConstraint.constrain(context.getIndex(), new TyInferenceSolver("structural-view"),
										TyInferenceSolver.fromType(underlying), storageType))
									castType = underlying;
							}
							return TypedExpr.castValue(value, castType.getDisplay(), castType, value.getPosition(), true);
						}
				return value;
			},
			indexedUpdate: function(expression, position, environment) {
				final outcome = environment.getInference().indexedUpdateOutcome(expression, environment);
				if (outcome == null)
					return null;
				// Only the JavaScript backend has proven the projected schedule against
				// upstream. Every other target keeps an explicit diagnostic instead of
				// emitting a block it has never been checked on. In `--hxhx-no-emit` /
				// `--hxhx-type-only` mode, no backend emits code, so projecting the
				// typed schedule validates all semantic diagnostics without blocking
				// frontend parity checks.
				if (!context.hasDefine("js") && !context.isNoEmit())
					throw new TyperError(context.getFilePath(), position,
						"Abstract indexed updates are projected for the JavaScript target only (haxe_ocaml-rgmu4)");
				return outcome.projection(environment);
			},
			indexedAccess: function(expression, position, environment) {
				final binding = environment.getInference().indexedAccess(expression);
				if (binding == null)
					return null;
				if (binding.conversion != null)
					return {binding: binding, call: null};
				final declaration = binding.declaration;
				final replay = environment.copyForInference();
				// `(untyped b[i]) = v` replays in the untyped scope it was typed in.
				final untypedPlace = expression.match(EBinop("=", EUntyped(EArrayAccess(_, _)), _));
				final replayAccess = () -> {
					final receiverType = inferExprType(binding.receiver, replay, context, position);
					final indexed = switch expression {
						case EArrayAccess(receiver,
							subscript): resolveIndexedAccess(expression, receiver, subscript, null, receiverType, replay, context, position);
						case EBinop("=", EArrayAccess(receiver, subscript) | EUntyped(EArrayAccess(receiver, subscript)),
							value): resolveIndexedAccess(expression, receiver, subscript, value, receiverType, replay, context, position);
						case _: throw "indexed binding lost its source form";
					};
					return {receiverType: receiverType, indexed: indexed};
				};
				final replayed = untypedPlace ? replay.withUntyped(replayAccess) : replayAccess();
				final receiverType = replayed.receiverType;
				final indexed = replayed.indexed;
				final owner = context.getIndex().getByFullName(declaration.getOwner().getCanonicalName());
				final signature = TyNominalApplication.signature(context.getIndex(), owner, declaration.getIsStatic() ? null : receiverType,
					declaration.getSignature());
				final inferred = environment.getInference().directCallType(expression, declaration);
				final parameters = environment.getInference()
					.receiverCallParameters(expression, declaration,
						inferred == null ? TyMethodGenericBinding.specializeParameters(declaration, signature, indexed.order.rankedTypes(indexed.actual),
							context.getIndex()) : inferred.getFunctionArguments());
				final named = new TypedNamedCallPlan({
					declaration: declaration,
					signature: signature,
					order: indexed.order,
					parameters: parameters,
					sources: binding.getArguments(),
					index: context.getIndex(),
					extensionProvider: null
				});
				final expected = named.getExpectedArguments();
				final conversions = [
					for (i in 0...expected.length)
						TyImplicitConversionPlan.select(context.getIndex(), expected[i], indexed.actual[i])
				];
				return {
					binding: binding,
					call: new TypedCallResolution(declaration, declaration.getIsStatic(), null, conversions, expected, named),
					result: indexed.type
				};
			},
			constructorApplication: function(constructed, arguments, sources, environment, ?selected) {
				final inference = environment == null || arguments.length == 0 ? null : environment.getInference();
				if (selected != null) {
					final path = TypedConstructorPath.select(context.getIndex(), constructed);
					if (path == null)
						throw "converted constructor lost its owner";
					return new TypedConstructorApplication(path.getOwner(), selected.declaration, constructed, {
						index: context.getIndex(),
						arguments: sources,
						types: arguments,
						inference: inference,
						slots: selected.slots
					}, path);
				}
				return TypedConstructorSelection.select(context.getIndex(), constructed, arguments, sources,
					(signature, actual,
							parameters) -> overloadCandidateScore(signature, TyBasicNullArgument.scoringTypes(signature, actual, context), actual.length,
							parameters, context.getIndex()),
					inference);
			},
			constructorArgumentContexts: function(expression, path, sources, environment) {
				return constructorArgumentContexts(path, constructorPathType(path, context, environment, null, sources, expression).contextual, sources,
					environment, context).map(type -> type == null ? TyType.unknown() : type);
			}
		};
		final callResolver:TypedCallDeclarationResolver = function(callee, arguments, position, lexicalEnvironment, callExpression, resultContext) {
			final inferenceEnvironment = lexicalEnvironment.copyForInference();
			var selection = resolveCallSelection(callee, arguments, inferenceEnvironment, context, position, resultContext);
			var declaration = selection == null ? null : selection.declaration;
			var extensionProvider:Null<TyNominalTypeId> = null;
			if (declaration == null) {
				switch (callee) {
					case EField(receiver, field):
						final extension = resolveExtensionCall(receiver, field, arguments, inferenceEnvironment, context, position);
						if (extension != null) {
							declaration = extension.declaration;
							extensionProvider = extension.usingProvider;
							selection = {type: extension.type, declaration: extension.declaration, order: extension.order};
						}
					case _:
				}
			}
			final scope = TypedTargetScope.select(declaration, context.hasDefine("cs"));
			if (scope != null) {
				if (arguments.length != 1)
					throw new TyperError(context.getFilePath(), position, "C# syntax scope requires one body");
				return new TypedCallResolution(declaration, false, null, null, null, null, scope);
			}
			final current = context.currentClass();
			final inheritedInstanceCall = declaration != null
				&& !declaration.getIsStatic()
				&& current != null
				&& declaration.getOwner().getCanonicalName() != current.getIdentity().getCanonicalName();
			final requiresOwnerQualification = inheritedInstanceCall
				|| (declaration != null && declaration.getIsEnumConstructor())
				|| (declaration != null
					&& declaration.getIsModuleLevel()
					&& context.getIndex().moduleFields(declaration.getModulePath()) != null
					&& (callee.match(EField(_, _)) || current == null || !current.getIdentity().equals(declaration.getOwner())))
				|| switch (callee) {
					case EIdent(name) if (declaration != null
						&& declaration.getIsStatic()
						&& lexicalEnvironment.resolveSymbol(name) == null): (current == null
							|| current.staticMethodCandidates(name).length == 0) && context.importedStaticMethod(name) != null;
					case _: false;
				};
			final inferredCall = declaration == null ? null : lexicalEnvironment.getInference().directCallType(callExpression, declaration);
			var named:Null<TypedNamedCallPlan> = null;
			if (selection != null && selection.order != null && declaration != null) {
				final supplied = arguments.copy();
				if (extensionProvider != null)
					switch callee {
						case EField(receiver, _):
							supplied.unshift(receiver);
						case _:
							throw "selected extension lost its receiver";
					}
				var signature = appliedCallSignature(declaration, callee, inferenceEnvironment, context, position);
				signature = lexicalEnvironment.getInference().enumSignature(declaration, signature, context.getIndex());
				final replayParams = [declaration.getTypeParameterIds()];
				final replayShared = TyCallArgumentContext.shared([signature], supplied.length, replayParams, context.getIndex(), supplied);
				// Open callback inputs as selection did, so generic bindings come from the same evidence.
				// Reapply positional/prefix contexts so bare enum constructors (`eq(v, Ctor)`) and partial
				// callbacks resolve identically to Pass 1 during sealed replay.
				final actual = new Array<TyType>();
				for (index in 0...supplied.length) {
					final argument = supplied[index];
					var expected = index < replayShared.length ? replayShared[index] : null;
					if (expected == null)
						expected = TyCallArgumentContext.prefixSpecialized([signature], supplied.length, replayParams, actual, index, context.getIndex(),
							argument);
					if (expected != null
						&& TypedCollectionExpectation.context(expected) != null
						&& !TypedMapLiteral.isLiteral(argument)
						&& inferenceEnvironment.getInference().isSealed())
						expected = null;
					final type = inferExprType(argument, inferenceEnvironment, context, position, expected);
					final opened = lexicalEnvironment.getInference().openCallbackInputs(argument, type, lexicalEnvironment);
					actual.push(opened == null ? type : opened);
				}
				// Local callable inference can finish after its first use as an
				// argument. Publish that final evidence from the selected source
				// call, never from the speculative selection copy above.
				if (signature.getArgRest().indexOf(true) < 0) {
					final inputTrial = context.getIndex().getMethodInputs().trial(declaration, signature, selection.order.rankedTypes(actual));
					if (!lexicalEnvironment.isSpeculative())
						context.getIndex().getMethodInputs().commit(inputTrial);
					signature = inputTrial.getSignature();
				}
				final parameters = TyMethodGenericBinding.specializeParameters(declaration, signature, selection.order.rankedTypes(actual), context.getIndex());
				if (inferredCall != null) {
					// Later contexts must still satisfy bounds, including for Dynamic
					// arguments. Literal null supplies no such evidence: preserve it
					// instead of treating the solved result as a concrete argument.
					if (declaration.getResolvedTypeParameterConstraints().keys().hasNext()) {
						final boundOwner = context.getIndex().getByFullName(declaration.getOwner().getCanonicalName());
						final boundReceiver = callReceiverType(declaration, callee, inferenceEnvironment, context, position);
						final solvedArguments = inferredCall.getFunctionArguments();
						final evidence = [
							for (source in 0...actual.length)
								actual[source].isNullLiteral() ? actual[source] : solvedArguments[selection.order.parameterIndex(source)]
						];
						final failure = TyMethodGenericBinding.constraintFailure(declaration, signature, selection.order.rankedTypes(evidence),
							bound -> TyNominalApplication.applyType(context.getIndex(), boundOwner, boundReceiver, bound),
							(expected, actual) -> constraintAccepts(expected, actual, context.getIndex()), context.getIndex());
						if (failure != null)
							throw new TyperError(context.getFilePath(), position, failure);
					}
					final solved = inferredCall.getFunctionArguments();
					if (solved.length != parameters.length)
						throw "named call inference changed its parameter count";
					for (slot in 0...parameters.length)
						if (slot >= signature.getArgRest().length || !signature.getArgRest()[slot])
							parameters[slot] = solved[slot];
						else {
							final container = signature.getArgs()[slot];
							if (container.getTypeArguments().length != 1
								|| (container.getNominalIdentity() == null && !container.isUnresolved()))
								throw "named rest inference lost its declared container";
							parameters[slot] = container.isUnresolved() ? TyType.unresolved(container.getUnresolvedPath(),
								[solved[slot]]) : TyType.nominal(container.getNominalIdentity(), [solved[slot]]);
						}
				} else {
					TypedNamedCallPlan.closeDynamicMethodParameters(declaration, signature, selection.order.getSlots(), actual, parameters, context.getIndex());
				}
				named = new TypedNamedCallPlan({
					declaration: declaration,
					signature: signature,
					order: selection.order,
					parameters: lexicalEnvironment.getInference().receiverCallParameters(callExpression, declaration, parameters),
					sources: arguments,
					index: context.getIndex(),
					extensionProvider: extensionProvider,
					staticTarget: TyBasicNullArgument.isStaticTarget(context) || context.hasDefine("ocaml"),
					staticClassSources: [
						for (argument in arguments)
							staticClassValueOwner(argument, inferenceEnvironment, context) != null
					]
				});
			}
			final expectedArguments = named != null ? named.getExpectedArguments(lexicalEnvironment) : inferredCall == null ? callArgumentExpectedTypes(declaration,
				extensionProvider, callee, arguments, lexicalEnvironment.copyForInference(), context,
				position) : inferredCall.getFunctionArguments();
			final argumentConversions = callArgumentConversions(declaration, extensionProvider, arguments, lexicalEnvironment.copyForInference(), context,
				position, named == null ? null : expectedArguments);
			return new TypedCallResolution(declaration, requiresOwnerQualification, extensionProvider, argumentConversions, expectedArguments, named);
		};
		final memberResolver:TypedMemberDeclarationResolver = function(expression, position, lexicalEnvironment, expected) {
			final field = resolveFieldDeclaration(expression, lexicalEnvironment.copyForInference(), context, position, expected);
			if (field == null) {
				final method = resolveStaticMethodValue(expression, lexicalEnvironment, context, expected);
				if (method == null) {
					final instance = resolveInstanceMethodValue(expression, lexicalEnvironment, context, position);
					if (instance != null)
						return TypedMemberResolution.instanceMethod(instance, lexicalEnvironment.isStaticContext() ? null : currentThisType(context));
					// Only the typing index can distinguish an abstract from a class
					// with an equally unresolved member. Lowering must not guess.
					return switch (expression) {
						case EField(receiver, _): final identity = TyAliasExpansion.revealNonNullable(inferExprType(receiver,
								lexicalEnvironment.copyForInference(), context, position))
								.getNominalIdentity(); identity != null && context.getIndex()
								.getAbstractByFullName(identity.getCanonicalName()) != null ? TypedMemberResolution.unresolvedAbstractField() : null;
						case _: null;
					};
				}
				if (method.getIsEnumConstructor())
					return TypedMemberResolution.enumConstructorValue(method);
				// Instance bodies have no implicit static-method binding. Preserve
				// the selected class when a bare static method is used as a value.
				final qualifyBareMethod = switch (expression) {
					case EIdent(name) | EEnumValue(name): final current = context.currentClass(); !lexicalEnvironment.isStaticContext() || current == null || current.declarationForSignature(current.staticMethod(name)) != method;
					case _: false;
				};
				final nonRuntimeQualifier = switch (expression) {
					case EField(receiver, _): (method.getIsModuleLevel()
							&& context.getIndex()
								.moduleFields(method.getModulePath()) != null) || Std.isOfType(TypedRuntimeTypeResolver.resolveQualifier(receiver,
							lexicalEnvironment, context), TyAbstractInfo);
					case _: false;
				};
				return TypedMemberResolution.method(method, qualifyBareMethod, nonRuntimeQualifier);
			}
			final importedBareField = switch (expression) {
				case EIdent(name) | EEnumValue(name) if (lexicalEnvironment.resolveSymbol(name) == null): final current = context.currentClass(); (current == null
						|| current.fieldInfo(name) == null) && (field.getIsModuleLevel()
						|| context.importedStaticField(name) == field
						|| context.moduleEnumConstructorField(name) == field
						|| context.moduleEnumAbstractValueField(name) == field
						|| context.expectedEnumConstructorField(name, expected) == field
						|| context.expectedEnumAbstractValueField(name, expected) == field);
				case _: false;
			};
			final nonRuntimeQualifierField = switch (expression) {
				case EField(_, _) if (field.getIsModuleLevel() && context.getIndex().moduleFields(field.getModulePath()) != null): true;
				case EField(receiver, _) if (field.getIsStatic()): final owner = TypedRuntimeTypeResolver.resolveQualifier(receiver, lexicalEnvironment,
						context); Std.isOfType(owner, TyAbstractInfo) && !owner.getIdentity().equals(field.getOwner());
				case _: false;
			};
			final fieldOwner = context.getIndex() == null ? null : context.getIndex().getByFullName(field.getOwner().getCanonicalName());
			final isEnumConstructorField = isDeclaredEnumConstructor(fieldOwner, field.getName());
			return TypedMemberResolution.field(field, importedBareField, isEnumConstructorField, nonRuntimeQualifierField);
		};
		return {typeResolver: typeResolver, callResolver: callResolver, memberResolver: memberResolver};
	}

	/** Both inferred results and inline bodies need the declaring module's imports and binders. */
	static function methodContext(declaration:TyDeclarationInfo, index:TyperIndex, loader:ModuleLoader):Null<TyperContext> {
		final module = index.getRegisteredModule(declaration.getModulePath());
		if (module == null)
			return null;
		final parsed = ResolvedModule.getParsed(module);
		final owner = parsed.getDecl();
		final packagePath = HxModuleDecl.getPackagePath(owner);
		final directives = HxModuleDecl.getDirectives(owner);
		final resolved = resolveModuleDirectives(directives, packagePath, declaration.getModulePath(), index, loader);
		return new TyperContext(index, parsed.getFilePath(), declaration.getModulePath(), packagePath, directives, declaration.getOwner().getCanonicalName(),
			loader, resolved);
	}

	/** Initializers precede method replay, including when a helper belongs to a different module. */
	static function initializerBody(declaration:TyDeclarationInfo, index:TyperIndex, loader:ModuleLoader):Null<TypedFunction> {
		final context = methodContext(declaration, index, loader);
		if (context == null || declaration.hasMacroTargetView())
			return null;
		final source = declaration.getSourceDeclaration();
		final identity = declaration.getIdentity().getCanonicalKey();
		final priorRevision = index == null ? 0 : index.getInferenceRevision();
		var environment = typeFunction(source, context, identity, declaration);
		// A helper call can settle omitted inputs. Replay against the same revision as the index.
		if (index != null && priorRevision != index.getInferenceRevision())
			environment = typeFunction(source, context, identity, declaration);
		final resolvers = buildTypedBodyResolvers(context);
		return TypedBodyBuilder.buildFunction(declaration.getOwner().getCanonicalName(), 0, source, declaration, environment, resolvers.typeResolver,
			resolvers.callResolver, resolvers.memberResolver);
	}

	static function inferDeclaredMethodResult(declaration:TyDeclarationInfo, index:TyperIndex, loader:ModuleLoader):TyMethodBodyResults.TyMethodBodyResult {
		final context = methodContext(declaration, index, loader);
		if (context == null)
			return {type: TyType.unknown(), complete: false, parameters: declaration.getSignature().getArgs()};
		var result:TyMethodBodyResults.TyMethodBodyResult = {type: TyType.unknown(), complete: false, parameters: declaration.getSignature().getArgs()};
		typeFunction(declaration.getSourceDeclaration(), context, declaration.getIdentity().getCanonicalKey(), declaration, value -> result = value);
		return result;
	}

	/** Build one body scope; constructor completion is distinct from its allocation result. */
	/**
		A call to the method being typed, from its own body, sees the parameter types the body has
		bound so far. Haxe 4.3.7 types the body in order: a parameter monomorph that a `switch`
		already bound to `Item` is not widened by a later recursive call passing `Null<Item>`
		(haxe.CallStack.itemToString; unify follows `Null` once bound). Without this, the call's
		argument filled the still-open header input and won.
	**/
	static function selfCallInputs(declaration:TyDeclarationInfo, signature:TyFunSig, scope:TyFunctionEnv):TyFunSig {
		if (scope.getDeclaration() != declaration)
			return signature;
		final params = scope.getParams();
		final inputs = signature.getArgs().copy();
		if (params.length != inputs.length)
			return signature;
		var changed = false;
		for (index in 0...inputs.length) {
			if (!inputs[index].isUnknown())
				continue;
			// By symbol, not by name: a pattern may shadow the parameter (`case FilePos(s, ...)`).
			// Generic and callable inputs keep their own recursion rules (`rec<T>(x:T, f, i)`).
			final bound = scope.getInference().localType(params[index]);
			if (!bound.hasUnknownComponent() && !bound.hasTypeParameter() && !bound.isFunction()) {
				inputs[index] = bound;
				changed = true;
			}
		}
		return changed ? new TyFunSig(signature.getName(), signature.getIsStatic(), signature.getArgNames().copy(), inputs, signature.getArgOptional().copy(),
			signature.getArgRest().copy(), signature.getReturnType(), signature.getPos()) : signature;
	}

	/**
		Create the entry `TyFunctionEnv` for `fn`, binding its parameters, type parameters, return
		expectation, and default-value inference. Shared by full body typing (`typeFunction`) and
		speculative macro call-site prefix replay (`TyMacroCallSiteBuilder`).
	**/
	static function setupFunctionEnv(fn:HxFunctionDecl, ctx:TyperContext, functionIdentity:String, semanticDeclaration:Null<TyDeclarationInfo>,
			semanticBody:Array<HxStmt>, includeParameters:Bool, speculative:Bool):TyFunctionEnv {
		final params = new Array<TySymbol>();
		final functionArgs = HxFunctionDecl.getArgs(fn);
		final semanticArguments = semanticDeclaration == null ? [] : ctx.getIndex()
			.getMethodInputs()
			.signature(semanticDeclaration, semanticDeclaration.getSignature())
			.getArgs();
		if (includeParameters) {
			for (argumentIndex in 0...functionArgs.length) {
				final arg = functionArgs[argumentIndex];
				final name = HxFunctionArg.getName(arg);
				var ty = argumentIndex < semanticArguments.length ? semanticArguments[argumentIndex] : typeFromHintInContext(HxFunctionArg.getTypeHint(arg),
					ctx);
				// In macro context, an omitted or `ExprOf<T>` macro parameter maps to
				// `haxe.macro.Expr` (`TyperIndex`). If `haxe.macro.Expr` was not indexed before the
				// macro module (for example when the module omitted `import haxe.macro.Expr`), load
				// and resolve it lazily.
				if (ty.isUnresolved()
					&& ctx.hasLoader()
					&& semanticDeclaration != null
					&& TyMacroCallSignature.isMacro(semanticDeclaration)
					&& !semanticDeclaration.hasMacroTargetView())
					ty = resolveTypeInContext(ty, ctx, [], HxFunctionDecl.getPos(fn));
				validateClassArguments(ty, ctx, HxFunctionDecl.getPos(fn));
				params.push(new TySymbol(name, TyFunctionParameter.declarationBodyType(ty, arg),
					TyLocalId.forSourceDeclaration(functionIdentity, argumentIndex, Parameter, name), Parameter));
			}
		}

		final locals = new Array<TySymbol>();
		final isCompiledMacro = HxFunctionDecl.getMetadata(fn).indexOf("macro") >= 0
			&& HxFunctionDecl.getHasBody(fn)
			&& (semanticDeclaration == null || !semanticDeclaration.hasMacroTargetView());
		final effectiveStatic = HxFunctionDecl.getIsStatic(fn) || isCompiledMacro;
		final owner = ctx.currentClass();
		final typeParameters = effectiveStatic
			|| owner == null ? [] : Std.isOfType(owner,
				TyClassInfo) ? (cast owner : TyClassInfo).getTypeParameterIds() : Std.isOfType(owner,
				TyAbstractInfo) ? (cast owner : TyAbstractInfo).getTypeParameterIds() : [];
		if (semanticDeclaration != null)
			for (parameter in semanticDeclaration.getTypeParameterIds())
				typeParameters.push(parameter);
		final retHintText = HxFunctionDecl.getReturnTypeHint(fn);
		final constructorBody = HxFunctionDecl.getName(fn) == "new" && !effectiveStatic;
		final expectedReturn = constructorBody ? TyType.fromHintText("Void") : semanticDeclaration != null ? semanticDeclaration.getSignature()
			.getReturnType() : typeFromHintInContext(retHintText, ctx);
		validateClassArguments(expectedReturn, ctx, HxFunctionDecl.getPos(fn));
		final scope = new TyFunctionEnv(HxFunctionDecl.getName(fn), params, locals, expectedReturn, TyType.unknown(), functionIdentity, null, false, 0,
			effectiveStatic, new TyControlScope(functionIdentity, TypedBodyFingerprint.forStatements(semanticBody)), null, typeParameters);
		if (speculative)
			scope.markSpeculative();
		scope.setDeclaration(semanticDeclaration);
		if (!speculative)
			scope.retainFunctionBody(fn, semanticBody);
		if (includeParameters) {
			for (argumentIndex in 0...functionArgs.length) {
				final hint = HxFunctionArg.getTypeHint(functionArgs[argumentIndex]);
				if ((hint == null || StringTools.trim(hint).length == 0) && params[argumentIndex].getType().unwrapNull().isUnknown())
					scope.getInference().registerOmittedParameter(params[argumentIndex]);
			}

			// Defaults belong to declaration entry. Infer them before the body so an
			// omitted annotation has the same concrete input type at every body use.
			for (argumentIndex in 0...functionArgs.length) {
				switch HxFunctionArg.getDefaultValue(functionArgs[argumentIndex]) {
					case NoDefault:
					case Default(ENull) if (scope.getInference().localType(params[argumentIndex]).unwrapNull().isUnknown()):
						// A `null` default only makes an omitted input optional and nullable, as in
						// Haxe 4.3.7: later uses still choose its type (`?p = null; p = 5` gives Null<Int>).
					case Default(expression):
						final parameter = params[argumentIndex];
						final expected = scope.getInference().localType(parameter);
						final actual = inferExprType(expression, scope, ctx, HxFunctionDecl.getPos(fn), expected);
						if (expected.hasUnknownComponent()) {
							final accepted = TyEnumDefault.isOpen(actual,
								ctx.getIndex()) ? scope.getInference()
								.bindEnumDefault(parameter, expression,
									scope) : scope.getInference().constrain([EIdent(parameter.getName())], [actual], scope, ctx.getIndex());
							if (!accepted)
								throw new TyperError(ctx.getFilePath(), HxFunctionDecl.getPos(fn), "function default conflicts with parameter inference");
						} else if (isStrict() && overloadArgScore(expected, actual, [], ctx.getIndex()) < 0) {
							throw new TyperError(ctx.getFilePath(), HxFunctionDecl.getPos(fn), "function default is not compatible with its parameter");
						}
				}
			}
		}
		return scope;
	}

	static function typeFunction(fn:HxFunctionDecl, ctx:TyperContext, functionIdentity:String, ?semanticDeclaration:TyDeclarationInfo,
			?onResult:TyMethodBodyResults.TyMethodBodyResult->Void):TyFunctionEnv {
		final semanticBody = TypedBodyBuilder.expandStructuralStatements(HxFunctionDecl.getBody(fn));
		final retHintText = HxFunctionDecl.getReturnTypeHint(fn);
		final isCompiledMacro = HxFunctionDecl.getMetadata(fn).indexOf("macro") >= 0
			&& HxFunctionDecl.getHasBody(fn)
			&& (semanticDeclaration == null || !semanticDeclaration.hasMacroTargetView());
		final constructorBody = HxFunctionDecl.getName(fn) == "new" && !(HxFunctionDecl.getIsStatic(fn) || isCompiledMacro);
		final scope = setupFunctionEnv(fn, ctx, functionIdentity, semanticDeclaration, semanticBody, true, false);

		var completeReturnEvidence = true;
		var settledOpenFunctionReturn = false;
		var selfBound = false;
		var returnedParameter:Null<TySymbol> = null;
		var returnExprTy = inferReturnType(semanticBody, scope, ctx, complete ->
			completeReturnEvidence = complete, retHintText != null && retHintText.length > 0 ? null : () -> {
			final candidate = semanticDeclaration == null ? null : ctx.getIndex().getMethodBodyResults().selfBoundCandidate(semanticDeclaration);
			candidate != null ? candidate : scope.getInference().selfBoundResult();
		},
			() -> selfBound = true, () -> settledOpenFunctionReturn = true,
			terms -> returnedParameter = scope.getInference().returnedParameter(terms, scope.getParams(), ctx.getIndex()));
		var retTy = if (constructorBody && Std.isOfType(ctx.currentClass(), TyAbstractInfo)) {
			// An abstract constructor initializes its backing value and completes with
			// Void. Haxe permits a written result annotation, but that annotation does
			// not describe body completion. The indexed signature independently owns
			// the constructed abstract type. Retain any actual value-returning body
			// result so constructor validation still rejects it before publication.
			returnExprTy.isUnknown() ? TyType.fromHintText("Void") : returnExprTy;
		} else if (retHintText != null && retHintText.length > 0) {
			final hinted = semanticDeclaration == null
				|| constructorBody ? typeFromHintInContext(retHintText, ctx) : semanticDeclaration.getSignature().getReturnType();
			// If we couldn't infer a concrete return type (e.g. because the parser produced an
			// empty/unsupported body), keep bring-up moving by trusting the explicit hint.
			if (!returnExprTy.isUnknown()) {
				final unified = TyType.unify(hinted, returnExprTy);
				if (unified == null) {
					if (isStrict()) {
						throw new TyperError(ctx.getFilePath(), HxPos.unknown(),
							"return type hint " + hinted + " conflicts with inferred return " + returnExprTy);
					}
					// Bring-up default: trust the explicit hint and continue.
				}
			}
			hinted;
		} else {
			// No explicit hint:
			// - If we inferred a return type from `return` statements, use it.
			// - Otherwise, default to `Void` to match the common `function f() { ... }` / `static function main()` shape.
			//
			// Bring-up heuristic:
			// - The parsed declaration can retain a "first return string literal" even when
			//   best-effort body recovery cannot model a complex body (for example, a
			//   `switch` with returns in cases).
			// - If present, treat the function as returning `String` instead of collapsing to `Void`.
			if (!returnExprTy.isUnknown()) {
				returnExprTy;
			} else {
				final retStr = HxFunctionDecl.getReturnStringLiteral(fn);
				(retStr != null && retStr.length > 0) ? TyType.fromHintText("String") : TyType.fromHintText("Void");
			}
		}

		if (ctx.getIndex() != null && !scope.isSpeculative())
			for (entry in scope.getInference().solvedActiveMethodResults())
				ctx.getIndex().getMethodBodyResults().observeActiveResult(entry.declaration, entry.type);
		scope.sealInference();
		if (ctx.getIndex() != null && !scope.isSpeculative())
			scope.getInference().publishEnumInputs(ctx.getIndex().getMethodInputs());
		// The body's preview predates sealing. Only a returned parameter carries the
		// same proven binder from its default into the checked method result.
		if (returnedParameter != null && scope.getReturnType().isUnknown() && TyEnumDefault.isOpen(retTy, ctx.getIndex())) {
			final sealed = returnedParameter.getType();
			if (sealed.hasOpenMethodParameter() && !sealed.hasUnknownComponent()) {
				final published = retTy.isNullable() && !sealed.isNullable() ? TyType.nullable(sealed) : sealed;
				retTy = returnExprTy = published;
				completeReturnEvidence = true;
			}
		}
		final settledOpen = settledOpenFunctionReturn && retTy.hasUnknownComponent();
		if (onResult != null)
			onResult({
				type: retTy,
				complete: completeReturnEvidence && (!retTy.hasUnknownComponent() || settledOpen),
				parameters: scope.getParams().map(parameter -> parameter.getType()),
				selfBound: selfBound,
				openFunctionResult: settledOpen
			});
		return scope.withReturnTypes(retTy, returnExprTy, settledOpen);
	}

	static function activeBoundFor(scope:TyFunctionEnv, ctx:TyperContext):Null<TyType> {
		final declaration = scope.getDeclaration();
		return declaration == null || ctx.getIndex() == null ? null : ctx.getIndex().getMethodBodyResults().activeBoundResult(declaration);
	}

	/**
		Type one statement inside `scope`, updating lexical bindings, inference constraints, and
		active return evidence. Shared by `inferReturnType` and `TyMacroCallSiteBuilder`.
	**/
	static function typeStatementInScope(s:HxStmt, scope:TyFunctionEnv, ctx:TyperContext):Void {
		final controls = scope.requireControlScope();
		switch (s) {
			case SGuardedSwitch(_, _, _, _, _):
				throw "backend guarded switch cannot reach source statement analysis";
			case STargetScope(_, _, _):
				throw "native target scope is not valid in this source or target phase";
			case SBlock(stmts, _pos):
				scope.enterLexicalScope();
				for (ss in stmts)
					typeStatementInScope(ss, scope, ctx);
				scope.exitLexicalScope();
			case SSwitch(scrutinee, patterns, bodies, pos):
				// Check the finite source domain before accepting any case body.
				final scrutTy = inferSwitchInput(scrutinee, patterns, scope, ctx, pos);
				TySwitchTyping.check(scrutTy, patterns, bodies == null ? -1 : bodies.length, ctx, pos, scope.isUntypedContext());
				final subjectElements = TySwitchPatternBindings.literalElements(scrutinee, value -> inferExprType(value, scope, ctx, pos));
				if (patterns != null && bodies != null) {
					final count = patterns.length < bodies.length ? patterns.length : bodies.length;
					for (i in 0...count) {
						final pattern = patterns[i];
						final body = bodies[i];
						scope.enterLexicalScope();
						try {
							declarePatternBindings(scope, pattern, scrutTy, ctx, pos, subjectElements);
							final guard = TypedSwitchGuards.condition(pattern);
							if (guard != null)
								inferSwitchGuard(guard, scope, ctx, pos);
							typeStatementInScope(body, scope, ctx);
						} catch (error:Dynamic) {
							// Haxe permits any thrown value. This cleanup boundary neither
							// inspects nor converts it; callers receive the same failure.
							scope.exitLexicalScope();
							throw error;
						}
						scope.exitLexicalScope();
					}
				}
			case SIf(cond, thenBranch, elseBranch, pos, valueReturn):
				// A lowered `return if` returns once, after its whole `if` (see `HxStmt.SIf`).
				if (valueReturn == true)
					scope.getInference().beginValueReturn();
				// Best-effort: ensure the condition is at least type-checked for locals.
				inferExprType(cond, scope, ctx, pos);
				scope.enterLexicalScope();
				typeStatementInScope(thenBranch, scope, ctx);
				scope.exitLexicalScope();
				if (elseBranch != null) {
					scope.enterLexicalScope();
					typeStatementInScope(elseBranch, scope, ctx);
					scope.exitLexicalScope();
				}
				if (valueReturn == true)
					scope.getInference().endValueReturn(activeBoundFor(scope, ctx));
			case SWhile(cond, body, pos):
				inferExprType(cond, scope, ctx, pos);
				final target = controls.enter(Loop, TypedBodyFingerprint.forStatements([s]));
				scope.enterLexicalScope();
				typeStatementInScope(body, scope, ctx);
				scope.exitLexicalScope();
				controls.exit(target);
			case SDoWhile(body, cond, pos):
				final target = controls.enter(Loop, TypedBodyFingerprint.forStatements([s]));
				scope.enterLexicalScope();
				typeStatementInScope(body, scope, ctx);
				scope.exitLexicalScope();
				controls.exit(target);
				inferExprType(cond, scope, ctx, pos);
			case STry(tryBody, catches, _):
				scope.enterLexicalScope();
				typeStatementInScope(tryBody, scope, ctx);
				scope.exitLexicalScope();
				for (c in catches) {
					scope.enterLexicalScope();
					final writtenCatchType = StringTools.trim(c.typeHint == null ? "" : c.typeHint);
					final catchType = typeFromHintInContext(writtenCatchType.length == 0 ? "haxe.Exception" : writtenCatchType, ctx, scope);
					scope.declareLocal(c.name, catchType, CatchVariable);
					typeStatementInScope(c.body, scope, ctx);
					scope.exitLexicalScope();
				}
			case SBreak(_):
			case SContinue(_):
			case SForIn(name, iterable, body, pos):
				final iterableType = inferExprType(iterable, scope, ctx, pos);
				final inferProtocol = expression -> scope.withProtocolSource(iterable, iterableType, () -> inferExprType(expression, scope, ctx, pos));
				final bindingTypes = TySourceFor.bindingTypes(Value(name), iterable, iterableType, inferProtocol,
					() -> scope.getInference()
						.iteratorProtocolSource(iterable,
							source -> TySourceFor.selectProtocol(source, inferProtocol, scope.getOwnerIdentity(), Values, iterableType, ctx.getIndex(), scope,
								(probeScope, expr) -> inferExprType(expr, probeScope, ctx, pos))),
					scope, expression -> inferExprType(expression, scope, ctx, pos));
				if (bindingTypes == null)
					throw new TyperError(ctx.getFilePath(), pos,
						TySourceFor.protocolDiagnostic(iterableType,
							iterable.match(ERange(_, _)) ? null : scope.getInference().iteratorProtocolSource(iterable), inferProtocol,
							"value loop requires a resolved iterator protocol"));
				final target = controls.enter(Loop, TypedBodyFingerprint.forStatements([s]));
				scope.enterLexicalScope();
				scope.declareLocal(name, bindingTypes[0], LoopVariable);
				typeStatementInScope(body, scope, ctx);
				scope.exitLexicalScope();
				controls.exit(target);
			case SForKeyValue(keyName, valueName, iterable, body, pos):
				final iterableType = inferExprType(iterable, scope, ctx, pos);
				final inferProtocol = expression -> scope.withProtocolSource(iterable, iterableType, () -> inferExprType(expression, scope, ctx, pos));
				// Array statements use the same index and element contract as expression loops.
				final bindingTypes = TySourceFor.bindingTypes(KeyValue(keyName, valueName), iterable, iterableType, inferProtocol,
					() -> scope.getInference()
						.iteratorProtocolSource(iterable,
							source -> TySourceFor.selectProtocol(source, inferProtocol, scope.getOwnerIdentity(), KeyValues, iterableType, ctx.getIndex(),
								scope, (probeScope, expr) -> inferExprType(expr, probeScope, ctx, pos))),
					scope, expression -> inferExprType(expression, scope, ctx, pos));
				if (bindingTypes == null)
					throw new TyperError(ctx.getFilePath(), pos,
						TySourceFor.protocolDiagnostic(iterableType,
							iterable.match(ERange(_, _)) ? null : scope.getInference().iteratorProtocolSource(iterable), inferProtocol,
							"key/value loop requires a resolved iterator protocol"));
				final target = controls.enter(Loop, TypedBodyFingerprint.forStatements([s]));
				scope.enterLexicalScope();
				scope.declareLocal(keyName, bindingTypes == null ? TyType.fromHintText("String") : bindingTypes[0], LoopVariable);
				scope.declareLocal(valueName, bindingTypes == null ? TyType.fromHintText("Dynamic") : bindingTypes[1], LoopVariable);
				typeStatementInScope(body, scope, ctx);
				scope.exitLexicalScope();
				controls.exit(target);
			case SVar(name, typeHint, init, pos):
				final hinted = typeFromHintInContext(typeHint, ctx, scope, pos);
				// A `@:genericBuild` returning `null` resolves to `Unknown` (monomorph) so the
				// local infers its concrete type from `init`, matching Haxe 4.3.7.
				final hasWrittenType = StringTools.trim(typeHint == null ? "" : typeHint).length > 0 && !hinted.isUnknown();
				var initializerType:Null<TyType> = null;
				if (init != null) {
					// The new declaration is not visible in its own initializer.
					// A same-name read therefore selects the nearest outer local.
					initializerType = inferLocalInitializer(init, hasWrittenType ? hinted : null, scope, ctx, pos, typeHint);
				}
				final retainedTerm = init == null ? null : scope.getInference().sourceTerm(init, scope);
				final initializerTerm = retainedTerm != null
					|| init == null
					|| hasWrittenType
					|| initializerType == null ? retainedTerm : scope.getInference().literalTerm(init, initializerType, scope);
				final staticsOwner = hasWrittenType || init == null ? null : classStaticsOwner(init, scope, ctx);
				final sym = scope.declareLocal(name, hinted, Variable);
				if (staticsOwner != null)
					sym.markStaticsOwner(staticsOwner);
				if (initializerType != null) {
					final u = hasWrittenType && scope.isUntypedContext() ? hinted : assignedLocalType(sym.getType(), initializerType);
					if (u == null) {
						if (isStrict()) {
							throw new TyperError(ctx.getFilePath(), pos,
								"initializer type "
								+ initializerType
								+ " is not compatible with local "
								+ name
								+ ":"
								+ sym.getType());
						}
						// A written local type remains the semantic contract in permissive
						// bring-up mode. Conversion typing is incomplete, so replacing that
						// identity with Dynamic would erase the exact abstract needed by
						// later operator binding.
						return;
					}
					// The written local type is the static contract. Unification checks
					// whether the initializer can enter that slot; it must not replace
					// `Int` with `Null<Int>` or otherwise widen the declared identity.
					sym.setType(hasWrittenType ? hinted : u);
				}
				if (initializerTerm != null
					&& !(hasWrittenType
						&& (hinted.isDynamic()
							|| scope.isUntypedContext()
							&& initializerType != null
							&& hinted.getSemanticKey() != initializerType.getSemanticKey())))
					scope.getInference().recordLocal(sym, initializerTerm, hasWrittenType ? hinted : null);
			case SReturnVoid(pos):
				scope.getInference().noteReturn(activeBoundFor(scope, ctx));
				controls.currentReturns().record(Known(TyType.fromHintText("Void")), pos);
			case SReturn(e, pos):
				final declared = scope.getReturnType();
				final refined = scope.caseOverride(declared);
				final expected = refined ?? declared;
				final t = inferExprType(e, scope, ctx, pos, expected.isUnknown() ? null : expected);
				// A declared return type is an authored destination: `return x + y` must fit `String`.
				if (!expected.isUnknown())
					TyAuthoredAssignmentCheck.check(expected, t, scope.isUntypedContext() || TyFieldAssignment.explicitlyUntyped(e), ctx.getFilePath(), pos,
						null, () -> writtenReturnDisplay(expected, scope, ctx), ctx.getIndex());
				final term = scope.getInference().sourceTerm(e, scope);
				scope.getInference().noteReturn(activeBoundFor(scope, ctx));
				if (refined != null)
					controls.currentReturns().record(Known(caseResult(declared, refined, t, ctx, pos)), pos);
				else
					controls.currentReturns().record(term == null ? Known(t) : term, pos);
			case SExpr(e, pos):
				inferExprType(e, scope, ctx, pos, TyConditionalResult.discarded(e));
			case SThrow(expr, pos):
				inferExprType(expr, scope, ctx, pos);
		}
	}

	/**
		Check the body once, then resolve each return through its retained lexical term.
		Later uses can constrain an omitted input after an early return reads it. Joining
		final previews keeps those returns complete without rebinding names after scope
		exit. Missing evidence still prevents publication of a checked method result.
	 */
	static function inferReturnType(statements:Array<HxStmt>, scope:TyFunctionEnv, ctx:TyperContext, ?onEvidence:Bool->Void, ?boundResult:Void->Null<TyType>,
			?onBound:Void->Void, ?onSettledOpenFunction:Void->Void, ?onReturns:Array<TyInferenceTerm>->Void):TyType {
		var out:Null<TyType> = null;
		var sawUnresolvedValueReturn = false;
		var sawIncompleteReturnType = false;
		var sawSettledOpenFunction = false;
		// Expression-position returns belong to this same method, including inside value blocks.
		final controls = scope.requireControlScope();
		final rootTarget = controls.getRoot();
		controls.beginReturns(rootTarget, null);

		function unifyInto(t:TyType, pos:HxPos, settledOpen:Bool):Void {
			if (t.hasUnknownComponent()) {
				if (settledOpen)
					sawSettledOpenFunction = true;
				else
					sawIncompleteReturnType = true;
			}
			if (out == null) {
				out = t;
				return;
			}
			// Haxe 4.3.7 unifies a Dynamic value with the result monomorph without binding or
			// widening it: `return fail(c)` (`fail():Dynamic`) next to `return Leaf(c)` gives the
			// method `Tree`, in either order (haxe.rtti.XmlParser.processElement). Only returns that
			// are all Dynamic keep a Dynamic result (upstream leaves it an open monomorph), and so does
			// a lone `null` or an incomplete peer.
			if (t.isDynamic() && TyType.isConcreteJoinPeer(out))
				return;
			if (out.isDynamic() && TyType.isConcreteJoinPeer(t)) {
				out = t;
				return;
			}
			final u = TyType.unify(out, t);
			if (u == null) {
				if (isStrict()) {
					throw new TyperError(ctx.getFilePath(), pos, "incompatible return types: " + out + " vs " + t);
				}
				// Bring-up default: collapse to Dynamic to keep typing moving.
				out = TyType.fromHintText("Dynamic");
				return;
			}
			// The ordinary join discards a bare null. Keep that return path on
			// the enum result, including when a later pass has solved its payload.
			out = (out.isNullLiteral() || t.isNullLiteral())
				&& TyEnumValueCompatibility.isConcreteEnum(ctx.getIndex(), u) ? TyType.nullable(u) : u;
		}

		for (s in statements)
			typeStatementInScope(s, scope, ctx);
		final finished = controls.finishReturns(rootTarget);
		if (finished.length > 0 && onReturns != null && scope.getParams().length > 0)
			onReturns([for (returned in finished) returned.term]);
		// After a caller specializes the input, an empty constructor on another
		// return path still has to acquire the same payload before the join.
		if (finished.length > 1) {
			final types = [for (returned in finished) scope.getInference().termType(returned.term)];
			final known = Lambda.find(types, type -> !type.hasUnknownComponent()
				&& TyEnumValueCompatibility.isConcreteEnum(ctx.getIndex(), type));
			if (known != null)
				for (i in 0...types.length)
					if (TyEnumDefault.isOpen(types[i], ctx.getIndex()))
						scope.getInference().constrainTerm(finished[i].term, known, ctx.getIndex());
		}
		// A result the method's own call bound before any return is Haxe 4.3.7's bound result
		// monomorph: each return unifies with it, through `Null`, instead of joining.
		final bound = boundResult == null ? null : boundResult();
		if (bound != null && !bound.hasUnknownComponent() && !bound.isNullable() && finished.length > 0) {
			var accepted = true;
			final boundOpenReturns = new Array<TyInferenceTerm>();
			for (returned in finished) {
				final type = scope.getInference().termType(returned.term);
				if (type.isUnknown()) {
					boundOpenReturns.push(returned.term);
					continue;
				}
				if (type.isDynamic())
					continue;
				final unified = TyType.unify(bound, type);
				if (unified == null || unified.unwrapNull().getSemanticKey() != bound.getSemanticKey())
					accepted = false;
			}
			if (accepted) {
				if (boundOpenReturns.length > 0 && !bound.isDynamic() && !bound.isVoid())
					scope.getInference().bindReturnedInputs(boundOpenReturns, TyInferenceSolver.fromType(bound));
				if (onEvidence != null)
					onEvidence(true);
				if (onBound != null)
					onBound();
				return bound;
			}
		}
		// Every return unifies with one result monomorph in Haxe 4.3.7 (typer.ml type_return), so
		// a returned value of unknown type takes the type of its first typed peer.
		final openReturns = [
			for (returned in finished)
				if (scope.getInference().termType(returned.term).isUnknown()) returned.term
		];
		final peers = [
			for (returned in finished)
				if (!scope.getInference().termType(returned.term).isUnknown()) returned
		];
		if (openReturns.length > 0 && peers.length > 0) {
			final peerType = scope.getInference().termType(peers[0].term);
			if (!peerType.isDynamic() && !peerType.isVoid())
				scope.getInference().bindReturnedInputs(openReturns, peers[0].term);
		}
		for (returned in finished) {
			var type = scope.getInference().termType(returned.term);
			if (type.isUnknown())
				sawUnresolvedValueReturn = true;
			else {
				final settledOpen = type.hasUnknownComponent() && scope.getInference().hasOnlyOpenFunctionResultUnknowns(returned.term);
				if (type.hasUnknownComponent() && !settledOpen) {
					final defaulted = scope.getInference().previewDynamicUses(returned.term);
					if (!defaulted.hasUnknownComponent())
						type = defaulted;
				}
				unifyInto(type, returned.position, settledOpen);
			}
		}
		if (sawSettledOpenFunction && !sawUnresolvedValueReturn && !sawIncompleteReturnType && onSettledOpenFunction != null)
			onSettledOpenFunction();
		if (onEvidence != null)
			onEvidence(!sawUnresolvedValueReturn && !sawIncompleteReturnType);
		// If we saw no explicit returns, the true return type depends on surrounding typing rules.
		// For bootstrap bring-up we return `Unknown` here so `typeFunction` can:
		// - trust an explicit return type hint, or
		// - default to `Void` when no hint is provided.
		if (out == null)
			return sawUnresolvedValueReturn ? TyType.fromHintText("Dynamic") : TyType.unknown();
		// A value-returning path with no known value type cannot safely collapse to
		// Void merely because another branch uses a bare return.
		if (sawUnresolvedValueReturn && out.getDisplay() == "Void")
			return TyType.fromHintText("Dynamic");
		return out;
	}

	/**
		Best-effort: extract a dotted name from a field chain expression.

		Why
		- Stage3 must recognize fully-qualified type paths used directly in expressions, e.g.:
		  `runci.targets.Macro.run(args)` (no import for `runci.targets.Macro`).
		- The lazy ModuleLoader can load such modules on-demand, but only if we call
		  `ctx.resolveType(...)` with the dotted type path.

		What
		- Converts `EIdent("runci")`, `EField(_, "targets")`, `EField(_, "Macro")` into:
		  `"runci.targets.Macro"`.

		How
		- Conservative: only supports `EIdent` + `EField` chains.
		- Returns an empty string for non-chain expressions.
	**/
	static function dottedFieldPath(e:HxExpr):String {
		return switch (e) {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _): dottedFieldPath(inner);
			case EIdent(name):
				name == null ? "" : name;
			case EField(obj, field):
				final base = dottedFieldPath(obj);
				base.length == 0 ? "" : (base + "." + field);
			case _:
				"";
		}
	}

	/**
		Whether a dotted-path segment can name a type in a static-owner lookup.

		The typer only asks `TyperContext.resolveType` for a receiver path whose last
		segment starts with an uppercase letter; `Main.instance` is a value path and
		must not reach the module loader or missing-type hooks. Pre-typing expression
		macro selection uses the same rule so both phases ask the loader the same questions.
	**/
	public static function isUpperStartName(name:String):Bool {
		if (name == null)
			return false;
		final segment = HxRootedPath.unrooted(name);
		if (segment.length == 0)
			return false;
		final c = segment.charCodeAt(0);
		return c >= "A".code && c <= "Z".code;
	}

	static function helperCompileTimeProbeName(callee:HxExpr):Null<String> {
		final path = dottedFieldPath(callee);
		for (name in ["typeError", "typeErrorText", "getErrorMessage"])
			if (path == name || path == "HelperMacros." + name || StringTools.endsWith(path, ".HelperMacros." + name))
				return name;
		for (name in ["followWithAbstracts", "followWithAbstractsOnce"])
			if (path == name || path == "MyMacroHelper." + name || StringTools.endsWith(path, ".MyMacroHelper." + name))
				return name;
		return null;
	}

	/** Inspect a diagnostic argument in its own lexical and inference snapshot. **/
	static function typeErrorProbe(expression:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, position:HxPos):TyDiagnosticProbeOutcome {
		return try {
			Accepted(inferExprType(expression, scope.copyForInference(), ctx, position));
		} catch (error:TyperError) {
			Rejected(error.message);
		};
	}

	public static inline var RAW_DIAGNOSTIC_PREFIX:String = "__HXHX_RAW_DIAGNOSTIC__:";

	public static function extractRawDiagnostic(message:String):Null<String> {
		if (message == null || !StringTools.startsWith(message, RAW_DIAGNOSTIC_PREFIX))
			return null;
		return message.substr(RAW_DIAGNOSTIC_PREFIX.length);
	}

	static function sourceLine(filePath:String, line:Int):String {
		if (filePath == null || filePath.length == 0 || line <= 0 || !sys.FileSystem.exists(filePath))
			return "";
		final lines = sys.io.File.getContent(filePath).split("\n");
		return line <= lines.length ? lines[line - 1] : "";
	}

	static function diagnosticFileName(filePath:String):String {
		if (filePath == null || filePath.length == 0)
			return "<unknown>";
		return haxe.io.Path.withoutDirectory(filePath);
	}

	static function isRangeIdentCode(code:Int):Bool {
		return (code >= 65 && code <= 90) || (code >= 97 && code <= 122) || (code >= 48 && code <= 57) || code == 95;
	}

	static function callRange(filePath:String, pos:HxPos):{start:Int, end:Int} {
		final start = pos == null || pos.getColumn() <= 0 ? 0 : pos.getColumn() - 1;
		final line = sourceLine(filePath, pos == null ? 0 : pos.getLine());
		if (line.length == 0)
			return {start: start, end: start};
		var startIndex = start > 0 ? start : 0;
		if (startIndex > 0
			&& startIndex < line.length
			&& isRangeIdentCode(line.charCodeAt(startIndex - 1))
			&& isRangeIdentCode(line.charCodeAt(startIndex))) {
			startIndex -= 1;
		}
		final rest = startIndex < line.length ? line.substr(startIndex) : "";
		var end = line.length;
		final semicolon = rest.indexOf(";");
		if (semicolon >= 0)
			end = start + semicolon;
		return {start: start, end: end};
	}

	static function declarationLineRange(filePath:String, pos:HxPos):{start:Int, end:Int} {
		final start = pos == null || pos.getColumn() <= 0 ? 1 : pos.getColumn();
		final line = sourceLine(filePath, pos == null ? 0 : pos.getLine());
		if (line.length == 0)
			return {start: start, end: start};
		final end = line.length < start ? start : line.length;
		return {start: start, end: end};
	}

	static function functionNameRange(filePath:String, name:String, pos:HxPos):{start:Int, end:Int} {
		final line = sourceLine(filePath, pos == null ? 0 : pos.getLine());
		final idx = line.indexOf(name);
		final start = idx >= 0 ? idx + 1 : (pos == null || pos.getColumn() <= 0 ? 1 : pos.getColumn());
		return {start: start, end: start + name.length};
	}

	static function renderArgType(sig:TyFunSig, index:Int):String {
		final args = sig.getArgs();
		final optional = sig.getArgOptional();
		final raw = index < args.length ? args[index].getDisplay() : "Dynamic";
		if (index < optional.length && optional[index] && !StringTools.startsWith(raw, "Null<"))
			return "Null<" + raw + ">";
		return raw;
	}

	static function renderOverloadCandidate(filePath:String, sig:TyFunSig):String {
		final pos = sig.getPos();
		final range = functionNameRange(filePath, sig.getName(), pos);
		final names = sig.getArgNames();
		final optional = sig.getArgOptional();
		final args = sig.getArgs();
		final parts = new Array<String>();
		for (i in 0...args.length) {
			final argName = i < names.length ? names[i] : ("arg" + i);
			final prefix = (i < optional.length && optional[i]) ? "?" : "";
			parts.push(prefix + argName + " : " + renderArgType(sig, i));
		}
		return diagnosticFileName(filePath) + ":" + (pos == null ? 0 : pos.getLine()) + ": characters " + range.start + "-" + range.end + " : ... ("
			+ parts.join(", ") + ") -> " + sig.getReturnType().getDisplay();
	}

	static function normalizeOverloadTypeName(ty:TyType):String {
		if (ty == null)
			return "Unknown";
		var s = StringTools.trim(ty.getDisplay());
		while (StringTools.startsWith(s, "Null<") && StringTools.endsWith(s, ">"))
			s = StringTools.trim(s.substr(5, s.length - 6));
		return s;
	}

	static function flatOverloadTypeScore(exp:String, act:String):Int {
		if (exp == act)
			return 4;
		if (exp == "Unknown" || act == "Unknown" || exp == "Dynamic" || act == "Dynamic")
			return 0;
		if (exp == "Float" && act == "Int")
			return 2;
		if (exp == "Int" && act == "Float")
			return 1;
		return -1;
	}

	/**
		Score method-generic parameters as bounded wildcards while keeping exact
		concrete overloads more specific. Nested nominal and function shapes are
		compared structurally so `Array<T>` can accept `Array<String>` without
		turning the backend carrier into the binding key.
	**/
	static function overloadArgScore(expected:TyType, actual:TyType, methodTypeParameters:Array<TyTypeParameterId>, semanticIndex:TyperIndex,
			viewDepth:Int = 0, inTypeArgument:Bool = false):Int {
		if (expected == null || actual == null)
			return -1;
		if (actual.isNoNormalCompletion())
			return 0;
		final classScheme = actual.getClassValueScheme();
		if (classScheme != null
			&& expected.unwrapNull().getNominalIdentity() != null
			&& expected.unwrapNull().getNominalIdentity().getCanonicalName() == "Class")
			return overloadArgScore(expected, classScheme.preview(), methodTypeParameters, semanticIndex, viewDepth, inTypeArgument);
		if (TyMethodGenericBinding.isInferableParameter(expected, methodTypeParameters))
			return actual.isUnknown() || actual.isDynamic() || actual.isNullLiteral() ? 0 : 1;
		// An omitted input that is still unknown takes a generic parameter's type from the
		// binding that the other arguments choose, as in `apply(x, cmp)` with
		// `apply<T>(x:T, cmp:T->Int)` (haxe.ds.ArraySort passes its omitted `cmp` this way).
		if (actual.isUnknown()
			&& TyTypeSubstitution.parameterIdentities(expected)
				.filter(parameter -> methodTypeParameters.filter(owned -> owned.equals(parameter)).length > 0)
				.length > 0)
			return 0;
		if (expected != null && actual != null && expected.getSemanticKey() == actual.getSemanticKey())
			return 4;
		if (TyEnumValueCompatibility.accepts(semanticIndex, expected, actual))
			return 3;
		// Null supplies no preference between reference overloads. Scalar legality
		// still requires the target's rule or an explicit nullable parameter.
		if (actual.isNullLiteral())
			return TyNullArgument.acceptsLiteral(expected, semanticIndex) ? 0 : -1;
		final revealedExpected = TyAliasExpansion.reveal(expected);
		final revealedActual = TyAliasExpansion.reveal(actual);
		if (revealedExpected.isNullable() || revealedActual.isNullable()) {
			final expectedInner = revealedExpected.unwrapNull();
			final actualInner = revealedActual.unwrapNull();
			final unwrappedScore = overloadArgScore(expectedInner, actualInner, methodTypeParameters, semanticIndex, viewDepth, inTypeArgument);
			if (unwrappedScore < 0)
				return -1;
			// For basic unboxed value types (`Int`, `Float`, `Bool`, non-`Any` `@:coreType`),
			// `Null<T>` and `T` differ in boxing representation: an exact nullability match (`4`)
			// outranks a single boxing/unboxing mismatch (`2`, same conversion tier as `Int -> Float`
			// widening), and a combined nullability + widening step scores `1` (below either single
			// step, above `Dynamic` `0`). Reference types (`String`, classes) keep identical scores.
			if (revealedExpected.isNullable() != revealedActual.isNullable()
				&& isNonNullDynamicUnboxedParam(expectedInner, semanticIndex)) {
				if (unwrappedScore == 4)
					return 2;
				if (unwrappedScore == 2)
					return 1;
			}
			return unwrappedScore;
		}
		// A caller's T satisfies Null<T> through the existing nullable relation;
		// only a different underlying destination needs a bound proof.
		// An unknown receiver parameter is still awaiting inference, not a bound
		// the caller must prove before selection can constrain that receiver.
		if (actual.isTypeParameter() && !expected.isDynamic() && !expected.isUnknown() && semanticIndex != null)
			return TyCallerConstraintProof.accepts(expected, actual, semanticIndex.getParameterBounds,
				(target, bound) -> overloadArgScore(target, bound, methodTypeParameters, semanticIndex, viewDepth, inTypeArgument) >= 0) ? 1 : -1;
		// Executable abstract conversions are weaker than exact or header matches.
		// Selection owns a private solver; ranking must not mutate caller inference.
		// Inside invariant container type arguments (`Array<A>` -> `Array<B>`), an executable
		// `@:from`/`@:to` method cannot run elementwise and must not be admitted.
		if (!inTypeArgument && TyAbstractMethodConversion.select(semanticIndex, expected, actual) != null)
			return 1;
		// A parameter that names this method's own type parameters accepts a value that converts
		// to it through an abstract cast, as upstream unifies with those parameters still open
		// (haxe_ocaml-uyvpx). Selection specializes the parameter; the ordinary conversion then emits it.
		// Inside invariant container type arguments (`inTypeArgument`), executable abstract views
		// cannot run elementwise and must not be admitted.
		if (!inTypeArgument && viewDepth < 2 && namesMethodParameter(expected, methodTypeParameters)) {
			for (view in TyAbstractConversionViews.outputs(semanticIndex, actual))
				if (overloadArgScore(expected, view, methodTypeParameters, semanticIndex, viewDepth + 1, inTypeArgument) >= 0)
					return 1;
			for (view in TyAbstractConversionViews.inputs(semanticIndex, expected))
				if (overloadArgScore(view, actual, methodTypeParameters, semanticIndex, viewDepth + 1, inTypeArgument) >= 0)
					return 1;
		}
		final structural = TyStructuralArgument.compatibility(semanticIndex, expected, actual, methodTypeParameters);
		if (structural != null)
			return structural == Compatible ? 3 : -1;
		// Any function value unifies with haxe.Constraints.Function. It ranks like
		// an abstract conversion, below an exact or concrete signature match.
		if (TyFunctionConstraint.accepts(expected, actual))
			return 1;
		final expFn = TyAliasExpansion.reveal(expected);
		final actFn = TyAliasExpansion.reveal(actual);
		if (expFn.isFunction() || actFn.isFunction()) {
			// Explicit Dynamic or still-open inference variables admit callable values in either
			// direction without outranking concrete signatures or erasing argument facts.
			if (expFn.isDynamic() || actFn.isDynamic() || expFn.isUnknown() || actFn.isUnknown())
				return 0;
			if (!expFn.isFunction() || !actFn.isFunction()) {
				final implicitConversion = TyImplicitConversionPlan.select(semanticIndex, expected, actual);
				if (implicitConversion != null && implicitConversion.canConvertAbstractValue(inTypeArgument))
					return implicitConversion.getScore();
				return -1;
			}
			final expectedArguments = expFn.getFunctionArguments();
			final actualArguments = actFn.getFunctionArguments();
			if (expectedArguments.length != actualArguments.length)
				return -1;
			var score = 0;
			for (index in 0...expectedArguments.length) {
				final argumentScore = overloadArgScore(expectedArguments[index], actualArguments[index], methodTypeParameters, semanticIndex, viewDepth,
					inTypeArgument);
				if (argumentScore < 0)
					return -1;
				score += argumentScore;
			}
			final expectedReturn = expFn.getFunctionReturn();
			final actualReturn = actFn.getFunctionReturn();
			if (expectedReturn == null || actualReturn == null)
				return -1;
			if (expectedReturn.isVoid())
				return score + (actualReturn.isVoid() ? 4 : 1);
			// A Void callback supplies no value for a Dynamic result. Reject it before
			// the first applicable signature claims the metadata overload group.
			if (expectedReturn.isDynamic() && actualReturn.isVoid())
				return -1;
			final returnScore = overloadArgScore(expectedReturn, actualReturn, methodTypeParameters, semanticIndex, viewDepth, inTypeArgument);
			return returnScore < 0 ? -1 : score + returnScore;
		}
		final expectedArguments = expected.getTypeArguments();
		final actualArguments = actual.getTypeArguments();
		if (expectedArguments.length > 0
			&& expectedArguments.length == actualArguments.length
			&& TyMethodGenericBinding.sameTypeConstructor(expected, actual)) {
			var minScore = 4;
			for (index in 0...expectedArguments.length) {
				final argumentScore = overloadArgScore(expectedArguments[index], actualArguments[index], methodTypeParameters, semanticIndex, viewDepth, true);
				if (argumentScore < 0) {
					final plan = TyImplicitConversionPlan.select(semanticIndex, expected, actual);
					if (plan != null && plan.canConvertAbstractValue(inTypeArgument))
						return plan.getScore();
					return TyStructuralConstraint.assignsNominalArguments(semanticIndex, expected, actual) ? 3 : -1;
				}
				if (argumentScore < minScore)
					minScore = argumentScore;
			}
			// Keep non-exact same-constructor matches strictly below an exact semantic match (`4`),
			// while keeping concrete/type-parameter applications (`3`, e.g. `Child<T>`, `Array<NumB>`)
			// above inherited generic ancestors (`2`) and `Dynamic`-arg containers (`2` -> `1`).
			return minScore == 0 ? 2 : 3;
		}
		// A concrete ancestor application is less specific than an exact match.
		// Keep generic argument equality here: inheritance must not erase binders.
		final expectedIdentity = expected.getNominalIdentity();
		final ancestor = expectedIdentity == null ? null : TyNominalAncestor.view(semanticIndex, actual, expectedIdentity);
		if (ancestor != null && ancestor.getSemanticKey() == expected.getSemanticKey())
			return 3;
		if (ancestor != null && !TyMethodGenericBinding.sameTypeConstructor(expected, actual)) {
			final ancestorScore = overloadArgScore(expected, ancestor, methodTypeParameters, semanticIndex, viewDepth, inTypeArgument);
			// An exact generic shape outranks a match reached through inheritance.
			return ancestorScore < 0 ? -1 : ancestorScore > 2 ? 2 : (ancestorScore > 0 ? ancestorScore - 1 : 0);
		}
		final implicitConversion = TyImplicitConversionPlan.select(semanticIndex, expected, actual);
		if (implicitConversion != null && implicitConversion.canConvertAbstractValue(inTypeArgument))
			return implicitConversion.getScore();
		// Declared parameters compare by identity, never by a coincidentally equal
		// class or binder spelling. Preserve the existing incomplete-input policy.
		if (expected.isTypeParameter()
			|| actual.isTypeParameter()
			|| expected.hasOpenMethodParameter()
			|| actual.hasOpenMethodParameter())
			return expected.isUnknown() || actual.isUnknown() || expected.isDynamic() || actual.isDynamic() ? 0 : -1;
		final exp = normalizeOverloadTypeName(expected);
		final act = normalizeOverloadTypeName(actual);
		// Function types were compared structurally above. An arrow inside a
		// record or collection's display text does not make that value callable.
		return flatOverloadTypeScore(exp, act);
	}

	static function overloadCandidateScore(sig:TyFunSig, argTypes:Array<TyType>, suppliedArity:Int, methodTypeParameters:Array<TyTypeParameterId>,
			semanticIndex:TyperIndex, openReceiver:Bool = false):Int {
		if (!sig.acceptsArity(suppliedArity))
			return -1;
		var score = 0;
		for (i in 0...suppliedArity) {
			final parameter = TyCallableSignature.argumentParameter(sig, i);
			if (parameter == null)
				return -1;
			// Explicit null selects an optional argument's default just like an
			// omitted value. It supplies no type evidence for overload ranking.
			if (parameter.isOptional && i < argTypes.length && argTypes[i].isNullLiteral())
				continue;
			// Two linked variables can still be open after receiver inference.
			// A proven structural match gives no concrete overload preference.
			if (openReceiver && i < argTypes.length && TyStructuralArgument.fitsOpenReceiver(semanticIndex, parameter.type, argTypes[i]))
				continue;
			final argScore = overloadArgScore(parameter.type, i < argTypes.length ? argTypes[i] : TyType.unknown(), methodTypeParameters, semanticIndex);
			if (argScore < 0)
				return -1;
			score += argScore;
		}
		return TyMethodGenericBinding.argumentsAreConsistent(sig, argTypes, suppliedArity, methodTypeParameters, semanticIndex) ? score : -1;
	}

	static function namesMethodParameter(type:TyType, methodTypeParameters:Array<TyTypeParameterId>):Bool {
		if (methodTypeParameters.length == 0)
			return false;
		for (parameter in TyTypeSubstitution.parameterIdentities(type))
			if (methodTypeParameters.filter(owned -> owned.equals(parameter)).length > 0)
				return true;
		return false;
	}

	/** Align a candidate with the same structural and conversion rules used for its overload score. */
	static function methodArgumentOrder(signature:TyFunSig, sources:Array<HxExpr>, types:Array<TyType>, parameters:Array<TyTypeParameterId>, ctx:TyperContext,
			literalType:(Int, TyType) -> Null<TyType>, openReceiver:Bool, ?staticClassOwner:(Int) -> Null<TyNominalInfo>):Null<TyMethodArgumentOrder> {
		final index = ctx.getIndex();
		return TyMethodArgumentOrder.select(signature, sources, (source, slot, spread) -> {
			final parameter = TyCallableSignature.argumentParameter(signature, slot);
			if (spread)
				return TyAssignmentCompatibility.classifyRestSpread(parameter.type, types[source]);
			// Authored unchecked casts receive the selected destination later. Empty
			// collections likewise need the candidate's collection kind before ranking.
			if (TypedCastExpectation.isUnchecked(sources[source]))
				return Compatible;
			if (!TyStructuralArgument.literalFits(sources[source], parameter.type))
				return Incompatible;
			if (openReceiver && TyStructuralArgument.fitsOpenReceiver(index, parameter.type, types[source]))
				return Compatible;
			if ((TypedAnonymousLiteral.isLiteral(sources[source]) && TyAliasExpansion.revealNonNullable(parameter.type).isAnonymous())
				|| (TypedMapLiteral.isLiteral(sources[source]) && TypedMapLiteral.context(parameter.type, parameters) != null)) {
				// Infer from the original field values before a generic destination
				// supplies their storage types. Each candidate keeps its own context.
				final context = TypedAnonymousLiteral.isLiteral(sources[source])
					&& parameters.length > 0 ? TyMethodGenericBinding.structuralArgument(parameter.type, types[source], parameters, index) : parameter.type;
				if (context == null)
					return Incompatible;
				final literal = literalType(source, context);
				return literal != null && overloadArgScore(parameter.type, literal, parameters, index) >= 0 ? Compatible : Incompatible;
			}
			if ((parameter.isOptional || (openReceiver && parameter.type.isUnknown())) && types[source].isNullLiteral())
				return Compatible;
			// Admission is directional even when numeric overload ranking assigns
			// the same distance. The shared assignment owner rejects Float to Int.
			if (parameter.type.unwrapNull().isPrimitive() && types[source].unwrapNull().isPrimitive())
				return TyAssignmentCompatibility.classify(parameter.type, types[source], Unchecked);
			if (staticClassOwner != null && TyAliasExpansion.revealNonNullable(parameter.type).isAnonymous()) {
				final classOwner = staticClassOwner(source);
				if (classOwner != null && TyStructuralConstraint.staticClassSatisfies(index, classOwner, parameter.type))
					return Compatible;
			}
			final contextual = TypedCollectionExpectation.select(sources[source], parameter.type);
			return overloadArgScore(parameter.type, contextual == null ? types[source] : contextual, parameters, index) >= 0 ? Compatible : Incompatible;
		});
	}

	static function selectedMethodCallResolution(owner:TyNominalInfo, signature:TyFunSig, argTypes:Array<TyType>, ctx:TyperContext, ?applied:TyFunSig,
			?expectedResult:TyType, ?receiverType:TyType):TyMethodCallResolution {
		final declaration = owner.declarationForSignature(signature);
		if (declaration == null)
			return {type: signature.getReturnType(), declaration: null};
		final selected = applied == null ? signature : applied;
		final result = ctx.refinedMethodReturnType(declaration, selected.getReturnType());
		// Body results still contain their declaring method's binders. Refine before
		// specializing the selected call, and preserve an already-applied receiver result.
		final effective = new TyFunSig(selected.getName(), selected.getIsStatic(), selected.getArgNames(), selected.getArgs(), selected.getArgOptional(),
			selected.getArgRest(), result, selected.getPos());
		final specialized = TyMethodGenericBinding.specializeResult(declaration, effective, argTypes, ctx.getIndex(), expectedResult,
			bound -> TyNominalApplication.applyType(ctx.getIndex(), owner, receiverType, bound),
			(expected, supplied) -> constraintAccepts(expected, supplied, ctx.getIndex()));
		return {type: specialized, declaration: declaration};
	}

	/**
		Select representation-safe conversions for explicit call arguments.

		A declared input or output conversion proves that the call is legal. This
		helper emits a typed cast only when the selected conversion preserves the
		stored value. Custom conversion methods need a separate typed call model
		and must not be mistaken for storage casts here.
	**/
	static function callArgumentConversions(declaration:Null<TyDeclarationInfo>, extensionProvider:Null<TyNominalTypeId>, arguments:Array<HxExpr>,
			scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos, ?sourceContexts:Array<TyType>):Array<Null<TyImplicitConversionPlan>> {
		if (declaration == null || arguments.length == 0)
			return [];
		final signature = declaration.getSignature();
		final expectedTypes = sourceContexts == null ? signature.getArgs() : sourceContexts;
		final restArguments = signature.getArgRest();
		final parameterOffset = sourceContexts != null || extensionProvider == null ? 0 : 1;
		final conversions = new Array<Null<TyImplicitConversionPlan>>();
		var found = false;
		for (argumentIndex in 0...arguments.length) {
			final parameterIndex = argumentIndex + parameterOffset;
			if (parameterIndex >= expectedTypes.length
				|| (sourceContexts == null && parameterIndex < restArguments.length && restArguments[parameterIndex])
				|| TypedCastExpectation.isUnchecked(arguments[argumentIndex])) {
				conversions.push(null);
				continue;
			}
			final expectedType = expectedTypes[parameterIndex];
			// Keep enum and collection contexts when inspecting call arguments so
			// a shadowed enum constructor resolves against the selected parameter type.
			final inferExpected = !expectedType.hasTypeParameter()
				&& (TypedCollectionExpectation.context(expectedType) != null
					|| (!expectedType.hasUnknownComponent()
						&& (TyperContext.expectedEnumOwner(ctx.getIndex(), expectedType) != null
							|| TyperContext.expectedEnumAbstract(ctx.getIndex(), expectedType) != null))) ? expectedType : null;
			final actualType = inferExprType(arguments[argumentIndex], scope, ctx, pos,
				TypedAnonymousLiteral.isLiteral(arguments[argumentIndex]) ? expectedType : inferExpected);
			final conversion = TyImplicitConversionPlan.select(ctx.getIndex(), expectedType, actualType);
			final representationSafe = conversion != null && conversion.isRepresentationPreservingAbstractConversion();
			conversions.push(representationSafe ? conversion : null);
			if (representationSafe)
				found = true;
		}
		return found ? conversions : [];
	}

	/**
		Specialize parameter contexts from the complete call, including an extension
		receiver's generic evidence. Return contexts for explicit arguments only;
		the receiver already has its own expression and must not shift those contexts.
	 */
	static function callArgumentExpectedTypes(declaration:Null<TyDeclarationInfo>, extensionProvider:Null<TyNominalTypeId>, callee:HxExpr,
			arguments:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Array<TyType> {
		if (declaration == null)
			return [];
		final supplied = arguments.copy();
		if (extensionProvider != null)
			switch (callee) {
				case EField(receiver, _):
					supplied.unshift(receiver);
				case _:
					return [];
			}
		final signature = appliedCallSignature(declaration, callee, scope, ctx, pos);
		final sharedContexts = TyCallArgumentContext.shared([signature], supplied.length, [declaration.getTypeParameterIds()], ctx.getIndex());
		final actual = [
			for (index in 0...supplied.length)
				inferExprType(supplied[index], scope, ctx, pos, sharedContexts[index])
		];
		final expected = TyMethodGenericBinding.specializeParameters(declaration, signature, actual, ctx.getIndex());
		return extensionProvider == null ? expected : expected.slice(1);
	}

	/** Resolve receiver applications once at the shared call boundary, including inherited and implicit receivers. */
	static function appliedCallSignature(declaration:TyDeclarationInfo, callee:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):TyFunSig {
		final signature = TyMacroCallSignature.written(declaration, declaration.getSignature());
		if (declaration.getIsStatic())
			return macroCallSignature(declaration, TyMacroCallSignature.written(declaration, ctx.getIndex().getMethodBodyResults().signature(declaration)),
				ctx, scope, pos);
		final receiverType = callReceiverType(declaration, callee, scope, ctx, pos);
		final owner = ctx.getIndex().getByFullName(declaration.getOwner().getCanonicalName());
		return macroCallSignature(declaration, owner == null ? signature : TyNominalApplication.signature(ctx.getIndex(), owner, receiverType, signature),
			ctx, scope, pos);
	}

	/**
		Return the signature a call site satisfies for `declaration`.

		A `macro` declaration receives syntax at its `haxe.macro.Expr` positions and
		collects a trailing `Array<Expr>` as rest arguments (see
		`TyMacroCallSignature`). Selection and typed-call building must score the
		same contract, so both reach it through this one function. Every other
		declaration keeps its applied signature unchanged.
	**/
	static function macroCallSignature(declaration:Null<TyDeclarationInfo>, applied:TyFunSig, ctx:TyperContext, scope:TyFunctionEnv, pos:HxPos):TyFunSig {
		if (!TyMacroCallSignature.isMacro(declaration))
			return applied;
		return TyMacroCallSignature.callSite(applied, typeFromHintInContext("haxe.macro.Expr", ctx, scope, pos));
	}

	/** Apply the same declaring-owner receiver to method parameters and their post-inference bounds. */
	static function callReceiverType(declaration:TyDeclarationInfo, callee:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Null<TyType> {
		if (declaration.getIsStatic())
			return null;
		return switch callee {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _): callReceiverType(declaration, inner, scope, ctx, pos);
			case EField(receiver, _) | ENullSafeField(receiver, _): inferExprType(receiver, scope, ctx, pos);
			case _: currentThisType(ctx);
		};
	}

	/**
		True when `place` is a direct `a[i]` whose receiver is an abstract with declared
		indexed helpers (`@:arrayAccess` / `@:op([])` getters and setters, as `Map` has).

		What a user sees: `values["x"]++`, `--values["x"]` and `values["x"] += 2` on such
		an abstract now type through `selectIndexedUpdate`, which selects the exact
		getter, step and setter and owns the static type. Before, every such update
		stopped with "Abstract indexed updates are not yet supported". Ordinary arrays
		and conversion-only wrappers (an abstract with only `to Array<T>`) keep their
		existing path. A parenthesized place such as `(values["x"])++` never reaches this
		check: upstream and `assertWritableLocal` both reject it with "Invalid assign". A
		`@:privateAccess` wrapper around a declared place is writable but is not the direct
		`a[i]` occurrence the selected schedule is keyed on, so it stays an explicit
		diagnostic. `untyped values["x"] += 2` parses as `(untyped values["x"]) += 2`;
		that untyped place is a declared update place too, selected in the untyped scope.
	 */
	static function isDeclaredIndexedUpdatePlace(place:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Bool {
		if (ctx.getIndex() == null)
			return false;
		return switch place {
			case EPrivateAccess(inner, _):
				if (isDeclaredIndexedUpdatePlace(inner, scope, ctx, pos))
					throw new TyperError(ctx.getFilePath(), pos, "Private-access abstract indexed updates are not yet supported (haxe_ocaml-rgmu4)");
				false;
			case EUntyped(inner):
				scope.withUntyped(() -> inner.match(EArrayAccess(_, _)) && isDeclaredIndexedUpdatePlace(inner, scope, ctx, pos));
			case EArrayAccess(receiver, _): final type = TyAliasExpansion.revealNonNullable(inferExprType(receiver, scope.copyForInference(), ctx,
					pos)); final identity = type.getNominalIdentity(); final owner = identity == null ? null : ctx.getIndex()
					.getAbstractByFullName(identity.getCanonicalName()); owner != null && owner.getIndexedDeclarations().length > 0;
			case _:
				false;
		}
	}

	/**
		Check retained helper/result facts without changing public source admission.
		Authored operand traversal stays in the owning lexical catalog. The candidate
		selects helpers and conversions over those facts and publishes them atomically.
	 */
	static function selectIndexedUpdate(authored:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):TyIndexedUpdateOutcome {
		final existing = scope.getInference().indexedUpdateOutcome(authored, scope);
		if (existing != null)
			return existing;
		if (scope.getInference().isSealed())
			throw "indexed update outcome is absent from sealed inference";
		// `(untyped b[i]) op= v` gives its authored node the open untyped result, so the
		// setter-typed update result needs its own query identity over the same operands.
		final source = switch authored {
			case EBinop(op, left, right) if (left.match(EUntyped(_))): HxExpr.EBinop(op, left, right);
			case _: authored;
		};
		final operands = switch source {
			case EUnop(op, fixity, EArrayAccess(receiver, subscript)):
				{
					receiver: receiver,
					subscript: subscript,
					right: null,
					kind: TyIndexedUpdateSelection.TyIndexedUpdateKind.Unary(op, fixity)
				};
			case EBinop(op, EArrayAccess(receiver, subscript) | EUntyped(EArrayAccess(receiver, subscript)), right):
				{
					receiver: receiver,
					subscript: subscript,
					right: right,
					kind: TyIndexedUpdateSelection.TyIndexedUpdateKind.Compound(op)
				};
			case _: throw "indexed update requires a direct indexed source place";
		};
		function freshQuery():HxExpr
			return switch source {
				case EUnop(op, fixity, inner): EUnop(op, fixity, inner);
				case EBinop(op, left, right): EBinop(op, left, right);
				case _: throw "indexed query source changed";
			};
		final query = new TyIndexedUpdateSelection.TyIndexedUpdateQuery({
			owner: scope.getOwnerIdentity(),
			source: source,
			authored: authored,
			kind: operands.kind,
			getterSource: EArrayAccess(operands.receiver, operands.subscript),
			computedSource: freshQuery(),
			placeResultSource: freshQuery(),
			setterInputSource: freshQuery(),
			setterSource: freshQuery()
		});
		final receiverType = inferExprType(operands.receiver, scope, ctx, pos);
		final identity = TyAliasExpansion.revealNonNullable(receiverType).getNominalIdentity();
		final owner = identity == null ? null : ctx.getIndex().getAbstractByFullName(identity.getCanonicalName());
		if (owner == null || owner.getIndexedDeclarations().length == 0)
			throw new TyperError(ctx.getFilePath(), pos, "Indexed update requires declared getter and setter helpers (haxe_ocaml-rgmu4)");
		final getterCandidates = owner.getIndexedDeclarations()
			.filter(declaration -> declaration.explicitArgumentCount() == (declaration.getIsStatic() ? 2 : 1));
		final contexts = indexedArgumentContexts(getterCandidates, owner, TyAliasExpansion.revealNonNullable(receiverType), 1, ctx);
		final indexType = inferExprType(operands.subscript, scope, ctx, pos, contexts[0]);
		final rightType = operands.right == null ? null : inferExprType(operands.right, scope, ctx, pos);
		final trial = scope.getInference().beginIndexedUpdate(query);
		final candidate = scope.copyForIndexedSelection(trial);
		final inference = candidate.getInference();
		final getter = resolveIndexedAccess(query.getterSource, operands.receiver, operands.subscript, null, receiverType, candidate, ctx, pos, null,
			[indexType]);
		final operation = TyIndexedUpdateOperation.select({
			query: query,
			trial: trial,
			getterType: getter.type,
			right: operands.right,
			rightType: rightType,
			environment: candidate,
			index: ctx.getIndex(),
			filePath: ctx.getFilePath(),
			position: pos
		});
		final placeType = inference.expressionType(query.getterSource, getter.type, candidate);
		final computedType = operation.computed.getType(candidate);
		final selectedPlaceConversion = operation.binary == null ? null : operation.binary.getResultConversion();
		// A unary Int-storage step over a Null<A> getter must carry its derived result
		// permission into the place; every other result keeps the existing order.
		final place = if (selectedPlaceConversion == null && operation.computed.hasUnaryNullableAbstractStep()) {
			TyIndexedComputedResult.admittedUnaryAbstractPlace(operation.computed, placeType, candidate);
		} else if (selectedPlaceConversion == null && TyNullableIntegerResult.admits(placeType, computedType)) {
			TyIndexedComputedResult.admittedPlace(operation.computed, placeType);
		} else {
			final conversion = selectedPlaceConversion == null ? TyAbstractBinaryConversion.select(ctx.getIndex(), placeType,
				computedType) : selectedPlaceConversion;
			if (conversion == null && selectedPlaceConversion == null && operation.computed.admitsSelectedAbstractPlace(placeType)) {
				TyIndexedComputedResult.admittedSelectedAbstractPlace(operation.computed, placeType);
			} else {
				if (conversion == null || conversion.getExpectedType().getSemanticKey() != placeType.getSemanticKey())
					throw new TyperError(ctx.getFilePath(), pos, computedType.getDisplay() + " should be " + placeType.getDisplay() + " for an indexed update");
				TyIndexedComputedResult.converted(operation.computed, query.placeResultSource, conversion);
			}
		};
		place.register(trial, candidate);
		final setter = resolveIndexedAccess(query.setterSource, operands.receiver, operands.subscript, query.placeResultSource, receiverType, candidate, ctx,
			pos, null, [indexType, place.getType(candidate)], false);
		final rawSources = setter.declaration.getIsStatic() ? [operands.receiver, operands.subscript, query.placeResultSource] : [operands.subscript, query.placeResultSource];
		final parameters = setter.order.sourceContexts(TyMethodGenericBinding.specializeParameters(setter.declaration, setter.signature,
			setter.order.rankedTypes(setter.actual), ctx.getIndex()));
		final parameter = parameters[parameters.length - 1];
		// A compound update converts its key once, at the getter, and passes that saved
		// value to the setter without a second conversion (upstream: "key;convert;receiver;").
		// The setter's key parameter must therefore be the getter's; anything else stays explicit.
		if (operands.right != null) {
			final getterParameters = getter.order.sourceContexts(TyMethodGenericBinding.specializeParameters(getter.declaration, getter.signature,
				getter.order.rankedTypes(getter.actual), ctx.getIndex()));
			final getterKey = getterParameters[getterParameters.length - 1];
			final setterKey = parameters[parameters.length - 2];
			if (getterKey == null || setterKey == null || getterKey.getSemanticKey() != setterKey.getSemanticKey())
				throw new TyperError(ctx.getFilePath(), pos,
					"Indexed compound update requires the setter key parameter to match the getter key parameter (haxe_ocaml-rgmu4)");
		}
		final rawValueParam = TyCallableSignature.argumentParameter(setter.signature, setter.order.parameterIndex(rawSources.length - 1));
		final setterInput = if (parameter != null && TyNullableIntegerResult.admits(parameter, place.getType(candidate))) {
			TyIndexedComputedResult.admittedArgument(place, parameter);
		} else if (parameter != null && place.admitsUnaryAbstractArgument(parameter)) {
			TyIndexedComputedResult.admittedUnaryAbstractArgument(place, parameter, candidate);
		} else if (parameter != null
			&& parameter.isUnknown()
			&& place.getType(candidate).unwrapNull().isDynamic()
			&& rawValueParam != null
			&& TyMethodGenericBinding.isInferableParameter(rawValueParam.type, TyMethodGenericBinding.inferableTypeParameters(setter.declaration))) {
			TyIndexedComputedResult.admittedDynamicGenericArgument(place, parameter, setter.declaration, rawValueParam.type);
		} else {
			final conversion = parameter == null ? null : TyAbstractBinaryConversion.select(ctx.getIndex(), parameter, place.getType(candidate));
			if (conversion == null)
				throw new TyperError(ctx.getFilePath(), pos, "Selected indexed setter has no checked parameter conversion");
			TyIndexedComputedResult.converted(place, query.setterInputSource, conversion);
		};
		setterInput.register(trial, candidate);
		final finalSources = rawSources.slice(0, rawSources.length - 1).concat([query.setterInputSource]);
		final finalTypes = finalSources.map((argument) -> inference.expressionType(argument,
			argument == query.setterInputSource ? setterInput.getType(candidate) : argument == operands.receiver ? receiverType : indexType, candidate));
		final setterBinding = inference.indexedAccess(query.setterSource,
			() -> new TyIndexedAccessBinding(query.setterSource, operands.receiver, finalSources, setter.declaration));
		inference.recordReceiverResult(query.setterSource, operands.receiver, setter.declaration, candidate, ctx.getIndex());
		if (setter.receiverArguments != null)
			inference.recordReceiverCall(query.setterSource, setter.declaration, setter.receiverArguments);
		if (inference.sourceTerm(query.setterSource, candidate) == null || setter.declaration.getTypeParameterIds().length > 0)
			inference.inferDirectCall({
				expression: query.setterSource,
				declaration: setter.declaration,
				callable: TyMethodGenericBinding.inferenceCallable(setter.declaration, setter.signature, setter.order.rankedTypes(finalTypes), ctx.getIndex()),
				signature: setter.signature,
				order: setter.order,
				arguments: finalSources,
				actual: finalTypes,
				environment: candidate,
				index: ctx.getIndex(),
				accepts: (_, _) -> false,
				acceptsAt: (source, expected,
					actual) -> source < finalSources.length
						&& parameters[source].getSemanticKey() == expected.getSemanticKey()
						&& (TyValueCompatibility.accepts(ctx.getIndex(), expected, actual, finalSources[source])
							|| (source == finalSources.length - 1
								&& expected.isUnknown()
								&& actual.unwrapNull().isDynamic()
								&& setterInput.validatesDynamicGenericDeclaration(setter.declaration)))});
		final selection = new TyIndexedUpdateSelection({
			query: query,
			getter: inference.indexedAccess(query.getterSource),
			setter: setterBinding,
			binary: operation.binary
		});
		final outcome = new TyIndexedUpdateOutcome({
			selection: selection,
			computed: operation.computed,
			placeResult: place,
			setterInput: setterInput,
			admission: {
				declaration: setter.declaration,
				signature: setter.signature,
				order: setter.order,
				sources: rawSources,
				types: setter.actual,
				inputTrial: setter.inputTrial
			},
			environment: candidate,
			index: ctx.getIndex(),
			finalTypes: finalTypes
		});
		inference.recordIndexedOutcome(trial, outcome, candidate);
		final inputs = ctx.getIndex().getMethodInputs();
		final inputTrials = scope.isSpeculative() ? [] : [getter.inputTrial, setter.inputTrial].filter(input -> input != null);
		scope.getInference().commitIndexedUpdate(trial, selection, inputs, inputs.prepareBatch(inputTrials));
		return outcome;
	}

	/** Shared argument context is independent of the eventual source-ordered helper choice. */
	static function indexedArgumentContexts(candidates:Array<TyDeclarationInfo>, owner:TyAbstractInfo, revealed:TyType, count:Int,
			ctx:TyperContext):Array<Null<TyType>> {
		return TyCallArgumentContext.shared(candidates.map(declaration -> {
			final signature = TyNominalApplication.signature(ctx.getIndex(), owner, declaration.getIsStatic() ? null : revealed, declaration.getSignature());
			final offset = declaration.getIsStatic() ? 1 : 0;
			return new TyFunSig(signature.getName(), signature.getIsStatic(), signature.getArgNames().slice(offset), signature.getArgs().slice(offset),
				signature.getArgOptional().slice(offset), signature.getArgRest().slice(offset), signature.getReturnType(), signature.getPos());
		}), count,
			candidates.map(declaration -> declaration.getTypeParameterIds()), ctx.getIndex());
	}

	/** Select source-ordered indexed helpers through the existing method-call transaction. */
	static function resolveIndexedAccess(source:HxExpr, receiver:HxExpr, subscript:HxExpr, value:Null<HxExpr>, receiverType:TyType, scope:TyFunctionEnv,
			ctx:TyperContext, pos:HxPos, ?expectedResult:TyType, ?retained:Array<TyType>, retainBinding:Bool = true):Null<TyMethodCallResolution> {
		if (ctx.getIndex() == null)
			return null;
		final revealed = TyAliasExpansion.revealNonNullable(receiverType);
		final identity = revealed.getNominalIdentity();
		final owner = identity == null ? null : ctx.getIndex().getAbstractByFullName(identity.getCanonicalName());
		if (owner == null)
			return null;
		final inference = scope.getInference();
		final catalog = owner.getIndexedDeclarations();
		// Untyped source can index the runtime value directly. Real declared
		// indexers still select and validate their helpers in an untyped scope.
		if (catalog.length == 0 && scope.isUntypedContext())
			return null;
		final operands = value == null ? [subscript] : [subscript, value];
		var binding = inference.indexedAccess(source);
		if (catalog.length == 0) {
			if (binding == null) {
				var target:Null<TyType> = null;
				var underlyingForward = false;
				if (owner.isArrayAccessForwarded() && !owner.isCoreType()) {
					final underlying = TyNominalApplication.applyType(ctx.getIndex(), owner, revealed, owner.getUnderlyingType());
					if (arrayElementType(underlying) != null || TyDeclaredArrayAccess.element(ctx.getIndex(), underlying) != null) {
						target = underlying;
						underlyingForward = true;
					}
				}
				if (target == null)
					for (declared in owner.getImplicitToTypes()) {
						final applied = TyNominalApplication.applyType(ctx.getIndex(), owner, revealed, declared);
						if (arrayElementType(applied) == null && TyDeclaredArrayAccess.element(ctx.getIndex(), applied) == null)
							continue;
						if (TyImplicitConversionPlan.select(ctx.getIndex(), applied, revealed) == null)
							continue;
						if (target != null && target.getSemanticKey() != applied.getSemanticKey())
							throw new TyperError(ctx.getFilePath(), pos, "Ambiguous declared indexed conversion");
						target = applied;
					}
				if (target == null)
					throw new TyperError(ctx.getFilePath(), pos, "Array access is not allowed on " + receiverType.getDisplay());
				binding = inference.indexedAccess(source, () -> new TyIndexedAccessBinding(source, receiver, operands, null, target, underlyingForward));
			}
			final indexType = inferExprType(subscript, scope, ctx, pos, TyType.fromHintText("Int"));
			if (!TyValueCompatibility.accepts(ctx.getIndex(), TyType.fromHintText("Int"), indexType, subscript))
				throw new TyperError(ctx.getFilePath(), pos, indexType.getDisplay() + " should be Int for an array index");
			final element = arrayElementType(binding.conversion);
			final result = element == null ? TyDeclaredArrayAccess.element(ctx.getIndex(), binding.conversion) : element;
			if (value != null) {
				final actual = inferExprType(value, scope, ctx, pos, result);
				if (!TyValueCompatibility.accepts(ctx.getIndex(), result, actual, value))
					throw new TyperError(ctx.getFilePath(), pos, actual.getDisplay() + " should be " + result.getDisplay());
			}
			return {type: result, declaration: null};
		}
		final candidates = binding == null ? catalog.filter(declaration -> declaration.explicitArgumentCount() == operands.length
			+ (declaration.getIsStatic() ? 1 : 0)) : [binding.declaration];
		final contexts = indexedArgumentContexts(candidates, owner, revealed, operands.length, ctx);
		final actual = retained == null ? [
			for (i in 0...operands.length)
				inferExprType(operands[i], scope, ctx, pos, inference.isSealed() && TyperContext.expectedEnumOwner(ctx.getIndex(),
					contexts[i]) == null ? null : contexts[i])
		] : retained.copy();
		if (actual.length != operands.length)
			throw "indexed selection requires one retained type per operand";
		function select(declaration:TyDeclarationInfo, environment:TyFunctionEnv, probe:Bool):TyMethodCallResolution {
			final arguments = declaration.getIsStatic() ? [receiver].concat(operands) : operands;
			final supplied = declaration.getIsStatic() ? [receiverType].concat(actual) : actual.copy();
			if (value != null) {
				final signature = TyNominalApplication.signature(ctx.getIndex(), owner, declaration.getIsStatic() ? null : revealed,
					declaration.getSignature());
				final parameters = signature.getArgs();
				final last = supplied.length - 1;
				if (declaration.explicitArgumentCount() == supplied.length
					&& TyIndexedNullValue.admits(supplied[last], parameters[last], ctx.getIndex())) {
					supplied[last] = TyType.nullable(parameters[last]);
				}
			}
			return resolveMethodCall(owner, declaration.getSignature().getName(), declaration.getIsStatic(), arguments, environment, ctx, pos,
				[declaration.getSignature()], declaration.getIsStatic() ? null : {
					expression: receiver,
					type: revealed
				}, supplied, probe, retained != null);
		}
		if (binding == null) {
			for (candidate in candidates) {
				final probe = select(candidate, scope.copyForInference(), true);
				if (probe.declaration == null)
					continue;
				final selectedBinding = new TyIndexedAccessBinding(source, receiver, candidate.getIsStatic() ? [receiver].concat(operands) : operands,
					candidate);
				binding = retainBinding ? inference.indexedAccess(source, () -> selectedBinding) : selectedBinding;
				break;
			}
		}
		if (binding == null)
			throw new TyperError.TyIndexedAccessError(ctx.getFilePath(), pos, "No compatible declared indexed " + (value == null ? "getter" : "setter"));
		final declaration = binding.declaration;
		final selection = select(declaration, scope, false);
		if (selection.declaration != declaration)
			throw "indexed replay changed its selected declaration";
		if (!retainBinding)
			return selection;
		inference.recordReceiverResult(source, receiver, declaration, scope, ctx.getIndex());
		if (selection.receiverArguments != null)
			inference.recordReceiverCall(source, declaration, selection.receiverArguments);
		var result = inference.expressionType(source, selection.type, scope);
		final signature = TyNominalApplication.signature(ctx.getIndex(), owner,
			declaration.getIsStatic() ? null : inference.expressionType(receiver, revealed, scope), declaration.getSignature());
		final parameters = TyMethodGenericBinding.specializeParameters(declaration, signature, selection.order.rankedTypes(selection.actual), ctx.getIndex());
		if (value != null && parameters.length > 0) {
			final slot = selection.order.parameterIndex(selection.actual.length - 1);
			TyIndexedNullValue.checkTarget(actual[actual.length - 1], parameters[slot], TyBasicNullArgument.sourceHint(declaration, slot), ctx, pos);
		}
		if ((retained != null && inference.sourceTerm(source, scope) == null)
			|| declaration.getTypeParameterIds().length > 0
			&& (result.hasUnknownComponent() || parameters.filter(type -> type.hasUnknownComponent()).length > 0)) {
			result = inference.inferDirectCall({
				expression: source,
				declaration: declaration,
				callable: TyMethodGenericBinding.inferenceCallable(declaration, signature, selection.order.rankedTypes(selection.actual), ctx.getIndex()),
				signature: signature,
				order: selection.order,
				arguments: binding.getArguments(),
				actual: selection.actual,
				environment: scope,
				index: ctx.getIndex(),
				accepts: (expected, supplied) -> overloadArgScore(expected, supplied, [], ctx.getIndex()) >= 0
			});
		}
		if (expectedResult != null && !inference.constrain([source], [expectedResult], scope, ctx.getIndex()))
			throw new TyperError(ctx.getFilePath(), pos, "indexed call conflicts with its expected type");
		result = inference.expressionType(source, result, scope);
		if (expectedResult != null
			&& !expectedResult.hasUnknownComponent()
			&& !result.hasUnknownComponent()
			&& !TyValueCompatibility.accepts(ctx.getIndex(), expectedResult, result, source))
			throw new TyperError(ctx.getFilePath(), pos, result.getDisplay() + " should be " + expectedResult.getDisplay());
		return {
			type: inference.expressionType(source, result, scope),
			declaration: declaration,
			order: selection.order,
			actual: selection.actual,
			receiverArguments: selection.receiverArguments,
			signature: selection.signature,
			inputTrial: selection.inputTrial
		};
	}

	/** Reuse the inferred receiver: lexical declarations inside it must not be visited twice during indexed dispatch. */
	static function ordinaryIndexedElement(source:HxExpr, receiver:HxExpr, subscript:HxExpr, receiverType:TyType, scope:TyFunctionEnv, ctx:TyperContext,
			pos:HxPos):TyType {
		var indexType = inferExprType(subscript, scope, ctx, pos);
		// An explicitly untyped operand stays unresolved: it must not acquire inferred storage.
		if (!scope.isUntypedContext()
			&& !TyFieldAssignment.explicitlyUntyped(receiver)
			&& !TyFieldAssignment.explicitlyUntyped(subscript)
			&& (receiverType.isUnknown() || indexType.isUnknown())) {
			final inference = scope.getInference();
			inference.constrainIndexedAccess(receiver, receiverType, subscript, indexType, scope, ctx.getIndex());
			receiverType = inference.expressionType(receiver, receiverType, scope);
			indexType = inference.expressionType(subscript, indexType, scope);
		}
		var elementType = arrayElementType(receiverType.unwrapNull());
		if (elementType == null) {
			final ancestor = TyNominalAncestor.view(ctx.getIndex(), receiverType.unwrapNull(), new TyNominalTypeId("Array"));
			elementType = ancestor == null ? null : arrayElementType(ancestor);
		}
		if (elementType == null)
			elementType = TyDeclaredArrayAccess.element(ctx.getIndex(), receiverType);
		if (!scope.isUntypedContext()) {
			if (elementType == null && !TyDeclaredArrayAccess.isOpen(receiverType, receiver, scope)) {
				final shown = receiverType.isAnonymous()
					|| receiverType.isFunction() ? upstreamTypeDisplay(receiverType) : receiverType.getDisplay();
				throw new TyperError(ctx.getFilePath(), pos, "Array access is not allowed on " + shown);
			}
			if (elementType != null
				&& !indexType.hasUnknownComponent()
				&& !TyFieldAssignment.explicitlyUntyped(subscript)
				&& !TyValueCompatibility.accepts(ctx.getIndex(), TyType.fromHintText("Int"), indexType, subscript))
				throw new TyperError(ctx.getFilePath(), pos, indexType.getDisplay() + " should be Int");
		}
		scope.getInference().recordIndexedResult(source, receiver, scope, ctx.getIndex());
		return scope.getInference().expressionType(source, elementType == null ? TyType.fromHintText("Dynamic") : elementType, scope);
	}

	static function resolveMethodCall(c:TyNominalInfo, field:String, isStatic:Bool, args:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos,
			?admittedCandidates:Array<TyFunSig>, ?receiver:TyCallInferenceContext, ?retainedArgumentTypes:Array<TyType>, probe:Bool = false,
			retainedUpdateOperands:Bool = false, ?expectedEnum:TyType, ?expectedResult:TyType):TyMethodCallResolution {
		if (probe && !scope.isSpeculative())
			throw "method candidate probe requires an isolated inference scope";
		final startOwner = c;
		final overloadOwners = (!isStatic && admittedCandidates == null && field != "new") ? ctx.instanceMethodOverloadOwners(field, c) : [];
		if (overloadOwners.length > 0)
			c = overloadOwners[0];
		// Selection scores the contract callers satisfy. A macro receives syntax at
		// its Expr positions; every other declaration keeps its resolved signature.
		function callableFor(owner:TyNominalInfo, candidate:TyFunSig, receiverType:Null<TyType>, selected:Bool = false):TyFunSig {
			final declaration = owner.declarationForSignature(candidate);
			final applied = macroCallSignature(declaration,
				TyNominalApplication.signature(ctx.getIndex(), owner, receiverType, TyMacroCallSignature.written(declaration, candidate)), ctx, scope, pos);
			return selected ? applied : scope.getInference().enumSignature(declaration, applied, ctx.getIndex());
		}
		function inputTrial(declaration:TyDeclarationInfo, signature:TyFunSig, actual:Array<TyType>):Null<TyMethodInputState.TyMethodInputTrial> {
			// Positional evidence is unambiguous only after every fixed slot is supplied.
			// Optional/rest alignment retains its ordinary call-policy owner.
			return declaration == null
				|| signature.getArgs().length != actual.length
				|| signature.getArgRest()
					.indexOf(true) >= 0 ? null : ctx.getIndex()
					.getMethodInputs()
					.trial(declaration, selfCallInputs(declaration, signature, scope), actual);
		}
		var deferred = new Array<Int>();
		function select(owner:TyNominalInfo, signature:TyFunSig, actual:Array<TyType>, order:TyMethodArgumentOrder):TyMethodCallResolution {
			// Only the winner may allocate callback locals or constrain captured values.
			// Replay all arguments in source order so sibling closures retain their ordinals.
			if (deferred.length > 0)
				return resolveMethodCall(owner, field, isStatic, args, scope, ctx, pos, [signature], receiver, null, probe, false, expectedEnum,
					expectedResult);
			final inference = scope.getInference();
			final ranked = order.rankedTypes(actual);
			if (receiver != null
				&& !inference.constrainMember(receiver.expression, owner, signature, ranked, scope, ctx.getIndex(), {expressions: args, order: order})) {
				if (probe)
					return {type: TyType.unknown(), declaration: null};
				throw new TyperError(ctx.getFilePath(), pos, "selected member conflicts with generic constructor constraints");
			}
			var effectiveReceiverType = receiver == null ? null : inference.expressionType(receiver.expression, receiver.type, scope);
			if (receiver != null
				&& !probe
				&& !scope.isSpeculative()
				&& !scope.isUntypedContext()
				&& !inference.isSealed()
				&& effectiveReceiverType.hasUnknownComponent()) {
				final refinedReceiver = observeOpenNominalMemberCall(receiver.expression, owner, signature, ranked, scope, ctx, pos);
				if (refinedReceiver != null)
					effectiveReceiverType = refinedReceiver;
			}
			final boundReceiver = receiver == null ? (isStatic ? null : currentThisType(ctx)) : effectiveReceiverType;
			final checked = callableFor(owner, signature, receiver == null ? (isStatic ? expectedEnum : boundReceiver) : effectiveReceiverType, true);
			final declaration = owner.declarationForSignature(signature);
			if (!inference.constrainEnumInputs(declaration, checked, {expressions: args, order: order}, actual, scope, ctx.getIndex())) {
				if (probe)
					return {type: TyType.unknown(), declaration: null};
				throw new TyperError(ctx.getFilePath(), pos, "argument conflicts with inferred enum default");
			}
			var applied = inference.enumSignature(declaration, checked, ctx.getIndex());
			final trial = inputTrial(declaration, applied, ranked);
			if (trial != null) {
				applied = trial.getSignature();
			}
			if (declaration != null || applied.getArgs().length > 0) {
				final expected = order.sourceContexts(declaration != null ? TyMethodGenericBinding.specializeParameters(declaration, applied, ranked,
					ctx.getIndex(),
					bound -> boundReceiver == null ? bound : TyNominalApplication.applyType(ctx.getIndex(), owner, boundReceiver, bound)) : applied.getArgs());
				for (expectedType in expected)
					ensurePrimitiveProviders(expectedType, ctx);
				// A complete update result retains its source type until its selected
				// conversion runs. Exact solver equality must not turn Int into Float.
				final constrained = [
					for (offset in 0...args.length)
						if (!retainedUpdateOperands || actual[offset].hasUnknownComponent()) offset
				];
				if (!scope.getInference()
					.constrain(constrained.map(offset -> args[offset]), constrained.map(offset -> expected[offset]), scope, ctx.getIndex())) {
					if (probe)
						return {type: TyType.unknown(), declaration: null};
					throw new TyperError(ctx.getFilePath(), pos, "selected call conflicts with generic constructor constraints");
				}
			}
			final solved = [
				for (index in 0...args.length) {
					final type = scope.getInference().expressionType(args[index], actual[index], scope);
					final opened = scope.getInference().openCallbackInputs(args[index], type, scope);
					opened == null ? type : opened;
				}
			];
			if (trial != null && !scope.isSpeculative() && !inference.isSealed())
				ctx.getIndex().getMethodInputs().commit(trial);
			final selected = selectedMethodCallResolution(owner, signature, order.rankedTypes(solved), ctx, applied, expectedResult, boundReceiver);
			return {
				type: selected.type,
				declaration: selected.declaration,
				order: order,
				actual: solved,
				signature: applied,
				inputTrial: trial,
				receiverArguments: receiver != null
				&& declaration != null
				&& declaration.getTypeParameterIds().length == 0
				&& inference.sourceTerm(receiver.expression,
					scope) != null ? TyReceiverCallContext.select(signature, applied, TyNominalApplication.parameterIds(owner), solved, order) : null};
		}
		final initialReceiverType = receiver != null ? receiver.type : (isStatic ? expectedEnum : currentThisType(ctx));
		final candidates = new Array<TyFunSig>();
		final candidateOwners = new Array<TyNominalInfo>();
		final appliedCandidates = new Array<TyFunSig>();
		if (admittedCandidates == null && !isStatic && field != "new" && overloadOwners.length > 1) {
			// Merge inherited `overload` candidates child-first, deduplicating ancestor
			// signatures already overridden by a more-derived owner while keeping intra-class
			// duplicates intact. Always specialize against `startOwner`'s own formal type
			// parameters so concrete call-site instantiations (e.g. `Child<String>`) never
			// conflate `Child.f(T)` with an un-overridden `Base.f(String)`.
			final dedupReceiver = TyType.nominal(startOwner.getIdentity(), [
				for (parameter in TyNominalApplication.parameterIds(startOwner))
					TyType.typeParameter(parameter)
			]);
			final seenFromDerived = new haxe.ds.StringMap<Bool>();
			for (owner in overloadOwners) {
				final ownerKeys = new Array<String>();
				for (signature in owner.instanceMethodCandidates(field)) {
					final dedupApplied = callableFor(owner, signature, dedupReceiver);
					final key = overloadOverrideKey(owner, signature, dedupApplied);
					if (seenFromDerived.exists(key))
						continue;
					ownerKeys.push(key);
					candidates.push(signature);
					candidateOwners.push(owner);
					appliedCandidates.push(callableFor(owner, signature, initialReceiverType));
				}
				for (key in ownerKeys)
					seenFromDerived.set(key, true);
			}
		} else {
			final rawCandidates = admittedCandidates == null ? (isStatic ? c.staticMethodCandidates(field) : c.instanceMethodCandidates(field)) : admittedCandidates;
			for (signature in rawCandidates) {
				candidates.push(signature);
				candidateOwners.push(c);
				appliedCandidates.push(callableFor(c, signature, initialReceiverType));
			}
		}
		final candidateTypeParameters = [
			for (index in 0...candidates.length) {
				final declaration = candidateOwners[index].declarationForSignature(candidates[index]);
				declaration == null ? [] : declaration.getTypeParameterIds();
			}
		];
		final argumentContexts = TyCallArgumentContext.shared(appliedCandidates, args.length, candidateTypeParameters, ctx.getIndex(), args);
		final sharedAnonymousContexts = TyCallArgumentContext.sharedAnonymous(appliedCandidates, args.length, candidateTypeParameters);
		final usedArgumentContexts:Array<Null<TyType>> = [for (_ in 0...args.length) null];
		final argSolverRevisions:Array<Int> = [for (_ in 0...args.length) -1];
		final argIndexRevisions:Array<Int> = [for (_ in 0...args.length) -1];
		if (candidates.length > 1 && retainedArgumentTypes == null && !scope.getInference().isSealed())
			deferred = TyCallArgumentContext.deferredCallbacks(appliedCandidates, args, argumentContexts);
		var pass1Scope = deferred.length == 0 ? scope : scope.copyForInference();
		var literalCache:Null<haxe.ds.StringMap<TyType>> = null;
		var literalRejected:Null<haxe.ds.StringMap<Bool>> = null;
		function literalCacheKey(index:Int, expected:Null<TyType>):String {
			return index + "\n" + (expected == null ? "<none>" : expected.unwrapNull().getSemanticKey());
		}
		function recordLiteralResult(index:Int, expected:Null<TyType>, result:Null<TyType>):Void {
			final key = literalCacheKey(index, expected);
			if (result == null) {
				if (literalRejected == null)
					literalRejected = new haxe.ds.StringMap<Bool>();
				literalRejected.set(key, true);
			} else {
				if (literalCache == null)
					literalCache = new haxe.ds.StringMap<TyType>();
				literalCache.set(key, result);
			}
		}
		final semanticIndex = ctx.getIndex();
		final argTypes = if (retainedArgumentTypes != null) {
			retainedArgumentTypes.copy();
		} else {
			final built = new Array<TyType>();
			for (index in 0...args.length) {
				final inferredArg = switch (args[index]) {
					case _ if (deferred.indexOf(index) >= 0): TyType.unknown();
					case ECall(EIdent("__hxhx_spread"), [container]):
						inferExprType(container, pass1Scope, ctx, pos);
					case argument:
						var shared = argumentContexts[index];
						if (shared == null)
							shared = TyCallArgumentContext.prefixSpecialized(appliedCandidates, args.length, candidateTypeParameters, built, index,
								semanticIndex, argument);
						// A receiver can become more specific after this call. Collection
						// replay reads retained literals; selected-call validation owns
						// the original invocation context, not the receiver's final type.
						// Non-empty Map literals do not register collection occurrences, so
						// keeping their shared context during sealed replay avoids re-inferring
						// nested map literals during candidate trials.
						final context = shared != null
							&& TypedCollectionExpectation.context(shared) != null
							&& !TypedMapLiteral.isLiteral(argument)
							&& pass1Scope.getInference().isSealed() ? null : shared;
						if (context == null
							&& TypedAnonymousLiteral.isLiteral(argument)
							&& sharedAnonymousContexts[index] != null
							&& TyStructuralArgument.literalFits(argument, sharedAnonymousContexts[index])) {
							final anonymousContext = sharedAnonymousContexts[index];
							// Snapshot before speculative anonymous-context typing so a thrown
							// `TyperError` inside a nested block or lambda never leaks unclosed
							// lexical/control scopes into fallback or sibling arguments.
							final fallbackScope = pass1Scope.copyForInference();
							try {
								final inferred = inferExprType(argument, pass1Scope, ctx, pos, anonymousContext);
								usedArgumentContexts[index] = anonymousContext;
								inferred;
							} catch (_:TyperError) {
								// `argument` did not fit the one structural type every candidate
								// requires at this slot, so this call cannot select any candidate
								// (it will return unknown under `probe` or throw a rejection).
								// Switch to the clean fallback snapshot, cache the negative check,
								// and infer without structural context so inner errors surface and
								// `No compatible method signature` / `using` fallback remain exact.
								recordLiteralResult(index, anonymousContext, null);
								pass1Scope = fallbackScope;
								inferExprType(argument, pass1Scope, ctx, pos, null);
							}
						} else {
							usedArgumentContexts[index] = context;
							inferExprType(argument, pass1Scope, ctx, pos, context);
						}
				};
				argSolverRevisions[index] = pass1Scope.getInference().solverRevision();
				argIndexRevisions[index] = semanticIndex == null ? 0 : semanticIndex.getInferenceRevision();
				built.push(inferredArg);
			}
			built;
		};
		final postArgsSolverRevision = pass1Scope.getInference().solverRevision();
		final postArgsIndexRevision = semanticIndex == null ? 0 : semanticIndex.getInferenceRevision();
		// A later sibling argument can solve an open variable referenced by an earlier argument
		// (e.g. `ExprTools.iter(e, extract)` where `extract` receives `Expr -> Void` and binds `e`).
		// Refresh stale previews before candidate alignment and scoring.
		if (retainedArgumentTypes == null)
			for (index in 0...args.length)
				if (argSolverRevisions[index] != postArgsSolverRevision) {
					final refreshTarget = switch args[index] {
						case ECall(EIdent("__hxhx_spread"), [container]): container;
						case other: other;
					};
					argTypes[index] = pass1Scope.getInference().expressionType(refreshTarget, argTypes[index], pass1Scope);
				}
		if (argTypes.length != args.length)
			throw "call selection requires one retained type per source argument";
		// One declared candidate: apply the upstream per-target rule for null at a basic parameter.
		if (candidates.length == 1)
			TyBasicNullArgument.admit(appliedCandidates[0], candidateOwners[0].declarationForSignature(candidates[0]), argTypes, ctx, pos);
		function contextsEquivalent(used:Null<TyType>, expected:Null<TyType>):Bool {
			if (used == null && expected == null)
				return true;
			if (used == null || expected == null)
				return false;
			final left = used.unwrapNull();
			final right = expected.unwrapNull();
			return left.getSemanticKey() == right.getSemanticKey() || TyAliasEquivalence.equivalentTypes(left, right);
		}
		// Candidate trials must not commit context to the caller's inference state.
		// Reuse Pass 1 when the argument was already inferred with an equivalent
		// literal context, left no unsolved components, and no subsequent sibling
		// argument mutated solver or index inference state; otherwise memoize per
		// `(argument index, expected type)` across alignment, contextual refinement,
		// and overload candidates so nested literals stay O(N) instead of O(3^D).
		function literalType(sourceIndex:Int, expected:TyType):Null<TyType> {
			if (retainedUpdateOperands)
				return null;
			final source = args[sourceIndex];
			final effectiveExpected:Null<TyType> = if (TypedAnonymousLiteral.isLiteral(source)) {
				expected != null
				&& !expected.isVoid()
				&& TyAliasExpansion.revealNonNullable(expected).isAnonymous() ? expected : null;
			} else if (TypedMapLiteral.isLiteral(source)) {
				expected != null
				&& !expected.isVoid()
				&& TypedMapLiteral.context(expected) != null ? expected : null;
			} else {
				expected;
			};
			if (retainedArgumentTypes == null
				&& !argTypes[sourceIndex].hasUnknownComponent()
				&& argSolverRevisions[sourceIndex] == postArgsSolverRevision
				&& argIndexRevisions[sourceIndex] == postArgsIndexRevision
				&& contextsEquivalent(usedArgumentContexts[sourceIndex], effectiveExpected))
				return argTypes[sourceIndex];
			final key = literalCacheKey(sourceIndex, effectiveExpected);
			if (literalRejected != null && literalRejected.exists(key))
				return null;
			if (literalCache != null) {
				final cached = literalCache.get(key);
				if (cached != null)
					return cached;
			}
			final computed = try {
				inferExprType(source, pass1Scope.copyForInference(), ctx, pos, expected);
			} catch (error:TyperError) {
				if (deferred.indexOf(sourceIndex) >= 0
					&& Std.isOfType(error, TyperError.TyIndexedAccessError)
					&& TyCallArgumentContext.commitsIndexError(source))
					throw error;
				null;
			};
			recordLiteralResult(sourceIndex, effectiveExpected, computed);
			return computed;
		}

		if (candidates.length == 0)
			return {type: TyType.unknown(), declaration: null};
		final arityMatches = new Array<TyFunSig>();
		final selectedGroups = new Array<TyDeclarationInfo>();
		var bestScore = -1;
		final bestMatches = new Array<{
			final owner:TyNominalInfo;
			final candidate:TyFunSig;
			final applied:TyFunSig;
			final contextual:Array<TyType>;
			final order:TyMethodArgumentOrder;
		}>();
		var rejectedReceiverConstraint = false;
		var rejectedArgumentTypes = false;
		var rejectedMethodConstraint:Null<String> = null;
		for (candidateIndex in 0...candidates.length) {
			final candidate = candidates[candidateIndex];
			final candidateOwner = candidateOwners[candidateIndex];
			final declaration = candidateOwner.declarationForSignature(candidate);
			if (deferred.length > 0 && declaration != null && selectedGroups.indexOf(declaration.getImplementation()) >= 0)
				continue;
			final candidateInference = receiver == null ? pass1Scope.getInference() : pass1Scope.getInference().fork();
			final candidateReceiverType = receiver == null ? (isStatic ? expectedEnum : currentThisType(ctx)) : candidateInference.expressionType(receiver.expression,
				receiver.type, pass1Scope);
			var initial = callableFor(candidateOwner, candidate, candidateReceiverType);
			// An enum constructor is selected by its owner before argument checking.
			// An invalid arity must not escape as an unresolved function-value call.
			if (declaration != null && declaration.getIsEnumConstructor() && !initial.acceptsArity(args.length)) {
				rejectedArgumentTypes = true;
				continue;
			}
			final initialTrial = inputTrial(declaration, initial, argTypes);
			if (initialTrial != null)
				initial = initialTrial.getSignature();
			final methodTypeParameters = TyMethodGenericBinding.inferableTypeParameters(declaration);
			var orderTypes = argTypes;
			for (index in 0...args.length) {
				final opened = candidateInference.openCallbackInputs(args[index], orderTypes[index], pass1Scope);
				if (opened != null) {
					if (orderTypes == argTypes)
						orderTypes = argTypes.copy();
					orderTypes[index] = opened;
				} else if (candidateInference.isOpenStructuralVariable(args[index], orderTypes[index], pass1Scope)) {
					if (orderTypes == argTypes)
						orderTypes = argTypes.copy();
					orderTypes[index] = orderTypes[index].isNullable() ? TyType.nullable(TyType.unknown()) : TyType.unknown();
				}
			}
			final order = methodArgumentOrder(initial, args, orderTypes, methodTypeParameters, ctx,
				literalType, receiver != null && candidateReceiverType.hasUnknownComponent(), index -> staticClassValueOwner(args[index], pass1Scope, ctx));
			if (order == null) {
				if (initial.acceptsArity(args.length))
					rejectedArgumentTypes = true;
				continue;
			}
			final ranked = order.rankedTypes(argTypes);
			if (receiver != null
				&& !candidateInference.constrainMember(receiver.expression, candidateOwner, candidate, ranked, pass1Scope, ctx.getIndex(),
					{expressions: args, order: order})) {
				rejectedReceiverConstraint = true;
				continue;
			}
			final postConstraintReceiver = receiver == null ? (isStatic ? expectedEnum : currentThisType(ctx)) : candidateInference.expressionType(receiver.expression,
				receiver.type, pass1Scope);
			var applied = callableFor(candidateOwner, candidate, postConstraintReceiver);
			final rankedTrial = inputTrial(declaration, applied, ranked);
			if (rankedTrial != null)
				applied = rankedTrial.getSignature();
			// The receiver has been applied to the signature, but its method bounds
			// still belong to the declaration. Use the same view for every candidate check.
			final boundReceiver = receiver == null && isStatic ? null : postConstraintReceiver;
			function applyBound(bound:TyType):TyType
				return boundReceiver == null ? bound : TyNominalApplication.applyType(ctx.getIndex(), candidateOwner, boundReceiver, bound);
			final expected = order.sourceContexts(declaration == null ? applied.getArgs() : TyMethodGenericBinding.specializeParameters(declaration, applied,
				ranked, ctx.getIndex(), applyBound));
			// Each candidate supplies its own collection and unchecked-cast context. Keep normal
			// scoring and ambiguity checks when more than one accepts the literal.
			final contextual = argTypes.copy();
			var rejectedCallback = false;
			for (index in deferred) {
				final slot = order.parameterIndex(index);
				final context = expected[index].isUnknown() ? TyCallArgumentContext.prefixSpecialized([applied], ranked.length, [methodTypeParameters],
					ranked.slice(0, slot), slot, semanticIndex, args[index]) : null;
				final callback = literalType(index, context ?? expected[index]);
				if (callback == null) {
					rejectedCallback = true;
					break;
				}
				contextual[index] = callback;
			}
			if (rejectedCallback) {
				rejectedArgumentTypes = true;
				continue;
			}
			if (!retainedUpdateOperands
				&& (args.filter(TypedCollectionExpectation.isEmpty).length > 0
					|| args.filter(TypedCastExpectation.isUnchecked).length > 0
					|| args.filter(TypedMapLiteral.isLiteral).length > 0
					|| args.filter(TypedAnonymousLiteral.isLiteral).length > 0)) {
				final rest = candidate.getArgRest();
				for (index in 0...args.length)
					if (index < expected.length && !(order.parameterIndex(index) < rest.length && rest[order.parameterIndex(index)])) {
						final selected = TypedCastExpectation.isUnchecked(args[index]) ? expected[index] : (TypedAnonymousLiteral.isLiteral(args[index])
							|| TypedMapLiteral.isLiteral(args[index])) ? literalType(index,
								expected[index]) : TypedCollectionExpectation.select(args[index], expected[index]);
						if (selected != null)
							contextual[index] = selected;
					}
			}
			// An un-erased static class value (`C` or `var s = C`) satisfying an anonymous structural
			// parameter (`callApi(MathBox)`) adapts to that structural parameter for overload scoring.
			if (!retainedUpdateOperands && args.length > 0) {
				for (index in 0...args.length) {
					if (index < expected.length && TyAliasExpansion.revealNonNullable(expected[index]).isAnonymous()) {
						final classOwner = staticClassValueOwner(args[index], pass1Scope, ctx);
						if (classOwner != null && TyStructuralConstraint.staticClassSatisfies(ctx.getIndex(), classOwner, expected[index]))
							contextual[index] = expected[index];
					}
				}
			}
			// An untyped callback input or open variable that only carries field requirements
			// binds no type parameter. When multiple candidates or extension probing must
			// disambiguate overloads, verify open variables satisfy the candidate parameter;
			// a single direct candidate defers constraint checking to `selectCandidate` so
			// nominal member diagnostics stay exact.
			final candidateCheckInference = candidates.length > 1 || probe ? candidateInference.fork() : null;
			var openConstraintFailed = false;
			for (index in 0...args.length) {
				final opened = candidateInference.openCallbackInputs(args[index], contextual[index], pass1Scope);
				if (opened != null) {
					contextual[index] = opened;
				} else if (candidateInference.isOpenStructuralVariable(args[index], contextual[index], pass1Scope)) {
					if (candidateCheckInference != null
						&& index < expected.length
						&& !candidateCheckInference.constrain([args[index]], [expected[index]], pass1Scope, ctx.getIndex())) {
						openConstraintFailed = true;
						break;
					}
					contextual[index] = contextual[index].isNullable() ? TyType.nullable(TyType.unknown()) : TyType.unknown();
				}
			}
			if (openConstraintFailed) {
				rejectedArgumentTypes = true;
				continue;
			}
			final contextualRanked = order.rankedTypes(contextual);
			if (declaration != null && applied.acceptsArity(args.length)) {
				// An unchecked `cast null` whose slot names a still-open parameter fixes no
				// type, like upstream's fresh monomorph. Mark it instead of passing its
				// Unknown slot placeholder as unresolved evidence.
				final unconstrainedSlots = [
					for (source in order.rankedSources())
						source >= 0 && TypedCastExpectation.isUnchecked(args[source]) && contextual[source].isUnknown()
				];
				final failure = TyMethodGenericBinding.constraintFailure(declaration, applied, contextualRanked, applyBound,
					(expected, supplied) -> constraintAccepts(expected, supplied, ctx.getIndex()), ctx.getIndex(), unconstrainedSlots);
				if (failure != null) {
					rejectedMethodConstraint = failure;
					continue;
				}
			}
			var literalsFit = true;
			for (argumentIndex in 0...args.length) {
				final parameter = TyCallableSignature.argumentParameter(applied, order.parameterIndex(argumentIndex));
				if (parameter != null && !TyStructuralArgument.literalFits(args[argumentIndex], parameter.type))
					literalsFit = false;
			}
			final score = literalsFit ? overloadCandidateScore(applied, contextualRanked, contextualRanked.length, methodTypeParameters, ctx.getIndex(),
				receiver != null
				&& postConstraintReceiver.hasUnknownComponent()) : -1;
			if (score < 0 && applied.acceptsArity(args.length))
				rejectedArgumentTypes = true;
			if (score >= 0) {
				if (!TyMetadataOverloadOrder.accept(declaration, selectedGroups))
					continue;
				arityMatches.push(candidate);
				if (score > bestScore) {
					bestScore = score;
					bestMatches.resize(0);
					bestMatches.push({
						owner: candidateOwner,
						candidate: candidate,
						applied: applied,
						contextual: contextual,
						order: order
					});
				} else if (score == bestScore) {
					bestMatches.push({
						owner: candidateOwner,
						candidate: candidate,
						applied: applied,
						contextual: contextual,
						order: order
					});
				}
			}
		}
		var brokeOverloadTie = false;
		var winners = bestMatches;
		if (winners.length > 1) {
			// Haxe 4.3.7 overload tie-breaker 1: fewer omitted optional slots win, and among
			// remaining ties fewer declared optional parameters win (`(Int, Int)` over `(Int, ?Int)`).
			var minOmitted = -1;
			final omittedCounts = [
				for (entry in winners) {
					var count = 0;
					for (slot in entry.order.getSlots())
						if (slot.match(Omitted))
							count++;
					if (minOmitted < 0 || count < minOmitted) minOmitted = count;
					count;
				}
			];
			final byOmitted = [
				for (index in 0...winners.length)
					if (omittedCounts[index] == minOmitted) winners[index]
			];
			if (byOmitted.length < winners.length) {
				brokeOverloadTie = true;
				winners = byOmitted;
			}
		}
		if (winners.length > 1) {
			var minDeclaredOptional = -1;
			final declaredOptionalCounts = [
				for (entry in winners) {
					var count = 0;
					for (isOpt in entry.applied.getArgOptional())
						if (isOpt)
							count++;
					if (minDeclaredOptional < 0 || count < minDeclaredOptional) minDeclaredOptional = count;
					count;
				}
			];
			final byDeclaredOptional = [
				for (index in 0...winners.length)
					if (declaredOptionalCounts[index] == minDeclaredOptional) winners[index]
			];
			if (byDeclaredOptional.length < winners.length) {
				brokeOverloadTie = true;
				winners = byDeclaredOptional;
			}
		}
		if (winners.length > 1) {
			// Haxe 4.3.7 overload tie-breaker 2: per-argument Pareto dominance on the Dynamic ->
			// non-nullable basic/coreType unboxing penalty. Reference types (String, classes, etc.)
			// and Null<T> both have penalty 0, so only strictly dominated candidates are eliminated.
			final penalties = [
				for (entry in winners) {
					final perArg = [for (_ in 0...args.length) 0];
					final slots = entry.order.getSlots();
					for (slotIndex in 0...slots.length) {
						final param = TyCallableSignature.argumentParameter(entry.applied, slotIndex);
						if (param == null)
							continue;
						switch slots[slotIndex] {
							case Supplied(sourceIndex)
								if (sourceIndex < entry.contextual.length
									&& entry.contextual[sourceIndex].isDynamic()
									&& isNonNullDynamicUnboxedParam(param.type, ctx.getIndex())):
								perArg[sourceIndex] = 1;
							case RestElements(sources):
								if (isNonNullDynamicUnboxedParam(param.type, ctx.getIndex()))
									for (sourceIndex in sources)
										if (sourceIndex < entry.contextual.length && entry.contextual[sourceIndex].isDynamic())
											perArg[sourceIndex] = 1;
							case _:
						}
					}
					perArg;
				}
			];
			final nonDominated = [
				for (i in 0...winners.length) {
					var dominated = false;
					for (j in 0...winners.length) {
						if (i == j)
							continue;
						var allLeq = true;
						var anyLt = false;
						for (k in 0...args.length) {
							if (penalties[j][k] > penalties[i][k]) {
								allLeq = false;
								break;
							}
							if (penalties[j][k] < penalties[i][k])
								anyLt = true;
						}
						if (allLeq && anyLt) {
							dominated = true;
							break;
						}
					}
					if (!dominated) winners[i];
				}
			];
			if (nonDominated.length < winners.length) {
				brokeOverloadTie = true;
				winners = nonDominated;
			}
		}
		if (winners.length == 1 && (bestScore > 0 || arityMatches.length == 1 || brokeOverloadTie)) {
			final selected = winners[0];
			return select(selected.owner, selected.candidate, selected.contextual, selected.order);
		}
		if (arityMatches.length > 1) {
			final range = callRange(ctx.getFilePath(), pos);
			final lines = [diagnosticFileName(ctx.getFilePath())
				+ ":"
				+ (pos == null ? 0 : pos.getLine())
				+ ": characters "
				+ range.start
				+ "-"
				+ range.end
				+ " : Ambiguous overload, candidates follow"];
			for (candidate in arityMatches)
				lines.push(renderOverloadCandidate(ctx.getFilePath(), candidate));
			throw new TyperError(ctx.getFilePath(), pos, RAW_DIAGNOSTIC_PREFIX + lines.join("\n"));
		}
		if (arityMatches.length == 1 && bestMatches.length > 0) {
			final selected = bestMatches[0];
			return select(selected.owner, selected.candidate, selected.contextual, selected.order);
		}

		if (probe)
			return {type: TyType.unknown(), declaration: null};
		if (rejectedMethodConstraint != null)
			throw new TyperError(ctx.getFilePath(), pos, rejectedMethodConstraint);
		if (rejectedReceiverConstraint
			|| (receiver != null && pass1Scope.getInference().sourceTerm(receiver.expression, pass1Scope) != null))
			throw new TyperError(ctx.getFilePath(), pos, "member call conflicts with generic constructor constraints");
		if (rejectedArgumentTypes)
			throw new TyperError(ctx.getFilePath(), pos, "No compatible method signature for " + field);
		return {type: TyType.unknown(), declaration: null};
	}

	/**
		Resolve a receiver-style call through exact module `using` facts.

		The receiver becomes the first argument for ordinary overload selection.
		The result retains both the static declaration and the using provider, so
		backends do not repeat directive precedence or inheritance lookup.

		Resolution is speculative. Callers remain responsible for typing the receiver
		and arguments once in source order; this helper uses an isolated inference
		snapshot so a receiver-local declaration cannot enter the function catalog a
		second time while candidates are inspected. The owning traversal may apply
		the winning parameter contexts to its existing argument terms after selection.
	**/
	static function resolveExtensionCall(receiver:HxExpr, field:String, args:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos,
			applyContext:Bool = false, ?knownReceiverType:TyType):Null<TyExtensionCallResolution> {
		if (scope.isUntypedContext())
			return null;
		final inferenceScope = knownReceiverType == null ? scope.copyForInference() : scope;
		final receiverType = knownReceiverType != null ? knownReceiverType : inferExprType(receiver, inferenceScope, ctx, pos);
		final revealedReceiver = TyAliasExpansion.revealNonNullable(receiverType);
		if (revealedReceiver.isUnknown())
			return null;
		// Body replay can revisit a callable field without a method declaration.
		// Preserve the same member precedence as the original call.
		final owner = nominalInfoForType(ctx.getIndex(), receiverType);
		if (owner != null && (owner.instanceMethodCandidates(field).length > 0 || ctx.instanceField(field, owner) != null))
			return null;
		if (TyStructuralFieldRead.resolve(TyReceiverMemberLookup.structuralView(receiverType, field, ctx), field) != null)
			return null;
		final candidates = ctx.extensionMethods(field, receiverType);
		if (candidates.length == 0)
			return null;
		final extensionArguments = [receiver].concat(args == null ? [] : args);
		// Haxe 4.3.7 skips a `using` candidate whose receiver fails to unify, including a failed
		// type-parameter constraint, and tries the next one (haxe_ocaml-5l9ut). When every candidate
		// was skipped that way, the receiver has no such field.
		var rejected = false;
		for (extension in candidates) {
			// A callback can still be inferring its own result. Do not give it the
			// signature of a provider already ruled out by the concrete receiver.
			if (!receiverType.hasUnknownComponent() && !extensionAcceptsReceiver(extension, receiverType, ctx)) {
				rejected = true;
				continue;
			}
			final resolution = try {
				resolveMethodCall(extension.getDeclaringProvider(), extension.getMemberName(), true, extensionArguments, inferenceScope.copyForInference(),
					ctx, pos, extension.getCandidates());
			} catch (error:TyperError) {
				// Upstream also skips a candidate whose first parameter does not accept the receiver;
				// a candidate that accepts it is selected, and its argument errors are reported
				// (haxe_ocaml-cd3jc).
				final skipped = StringTools.startsWith(error.getMessage(), "Constraint check failure for ")
					|| ((StringTools.startsWith(error.getMessage(), "No compatible method signature for ")
						|| StringTools.startsWith(error.getMessage(), "inferred value "))
						&& !extensionAcceptsReceiver(extension, receiverType, ctx));
				if (!skipped)
					throw error;
				rejected = true;
				continue;
			}
			if (resolution.declaration != null) {
				if (applyContext && resolution.order != null && resolution.actual != null) {
					final expected = resolution.order.sourceContexts(TyMethodGenericBinding.specializeParameters(resolution.declaration,
						resolution.declaration.getSignature(), resolution.order.rankedTypes(resolution.actual), ctx.getIndex()));
					if (!scope.getInference().constrain(extensionArguments, expected, scope, ctx.getIndex()))
						throw new TyperError(ctx.getFilePath(), pos, "selected extension arguments conflict with their parameter types");
				}
				return {
					type: resolution.type,
					declaration: resolution.declaration,
					usingProvider: extension.getUsingProvider(),
					order: resolution.order
				};
			}
		}
		if (rejected && !revealedReceiver.isDynamic() && ctx.extensionFields(field, receiverType).length == 0)
			throw new TyperError(ctx.getFilePath(), pos, revealedReceiver.getDisplay() + " has no field " + field);
		return null;
	}

	/** Whether some candidate of `extension` takes `receiver` as its first argument. **/
	static function extensionAcceptsReceiver(extension:TyExtensionMethod, receiver:TyType, ctx:TyperContext):Bool {
		final dynamicReceiver = TyAliasExpansion.revealNonNullable(receiver).isDynamic();
		for (candidate in extension.getCandidates()) {
			final declaration = extension.getDeclaringProvider().declarationForSignature(candidate);
			final arguments = candidate.getArgs();
			if (arguments.length == 0)
				continue;
			if (dynamicReceiver) {
				if (TyAliasExpansion.reveal(arguments[0]).isDynamic())
					return true;
				continue;
			}
			if (overloadArgScore(arguments[0], receiver, TyMethodGenericBinding.inferableTypeParameters(declaration), ctx.getIndex()) >= 0)
				return true;
		}
		return false;
	}

	/**
		Match a static function-valued field exposed by active `using` / `@:using` providers
		so a field initialized with `(a:Int) -> a * 2` can be called as `5.foo()`.

		When `argsAlreadyInferred` is true, `args` were already inferred on `scope` by the caller;
		we constrain open callback inputs through `TyCallbackArgumentContext.resolve` without
		re-traversing `args` on the live `scope`, then record the exact selection on `scope`'s
		inference state so `TypedBodyBuilder` never hijacks own fields during replay.
	**/
	static function resolveExtensionFieldCall(callExpr:HxExpr, receiver:HxExpr, field:String, args:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext,
			pos:HxPos, expectedResult:Null<TyType>, argsAlreadyInferred:Bool, ?knownReceiverType:TyType):Null<TyType> {
		final inferenceScope = scope.copyForInference();
		final receiverType = knownReceiverType != null ? knownReceiverType : inferExprType(receiver, inferenceScope, ctx, pos);
		final candidates = ctx.extensionFields(field, receiverType);
		if (candidates.length == 0)
			return null;
		final suppliedArgs = args == null ? [] : args;
		final extensionArguments = [receiver].concat(suppliedArgs);
		final kinds:Array<TyCallAlignment.TyCallOperandKind> = [
			for (argument in extensionArguments)
				argument.match(ECall(EIdent("__hxhx_spread"), [_])) ? Spread : Value
		];
		final staticClassSources = [
			for (argument in extensionArguments)
				staticClassValueOwner(argument, scope, ctx) != null
		];
		final isStaticClass = (source:Int) -> source < staticClassSources.length && staticClassSources[source];
		var rejected = false;
		for (candidate in candidates) {
			final fnType = candidate.callableType;
			final fnParams = fnType.getFunctionArguments();
			if (fnParams.length == 0)
				continue;
			if (!receiverType.hasUnknownComponent() && overloadArgScore(fnParams[0], receiverType, [], ctx.getIndex()) < 0) {
				rejected = true;
				continue;
			}
			final signature = TyCallableSignature.fromFunctionValue(fnType);
			final probeTypes = [receiverType];
			for (arg in suppliedArgs)
				probeTypes.push(argsAlreadyInferred ? scope.getInference()
					.expressionType(arg, inferExprType(arg, inferenceScope.copyForInference(), ctx, pos),
						scope) : inferExprType(arg, inferenceScope.copyForInference(), ctx, pos));
			final probeScope = scope.copyForInference();
			final probe = TyCallbackArgumentContext.resolve(signature, extensionArguments, probeTypes.copy(), kinds, probeScope, ctx.getIndex(), null,
				isStaticClass);
			switch (probe) {
				case Rejected(_):
					rejected = true;
				case Aligned(_):
					final liveTypes = [receiverType];
					if (argsAlreadyInferred) {
						for (index in 0...suppliedArgs.length)
							liveTypes.push(probeTypes[index + 1]);
					} else {
						for (arg in suppliedArgs)
							liveTypes.push(inferExprType(arg, scope, ctx, pos));
					}
					final parameters = signature.getParameters().filter(parameter -> !parameter.isRest);
					TyBasicNullArgument.check(parameters.map(parameter -> parameter.type), parameters.map(parameter -> parameter.isOptional), liveTypes, ctx,
						pos, false);
					final resolved = TyCallbackArgumentContext.resolve(signature, extensionArguments, liveTypes, kinds, scope, ctx.getIndex(), null,
						isStaticClass);
					switch (resolved) {
						case Rejected(failure):
							throw new TyperError(ctx.getFilePath(), pos, TyCallValidation.describeFailure(failure, signature, liveTypes, kinds));
						case Aligned(slots):
							final binding = TyCallbackArgumentContext.publishSlots(signature, extensionArguments, liveTypes, ctx.getIndex(), slots,
								isStaticClass);
							if (callExpr != null && !scope.getInference().isSealed())
								scope.getInference().recordExtensionFieldCall({
									expression: callExpr,
									usingProvider: candidate.usingProvider,
									isAbstractProvider: candidate.isAbstractProvider,
									field: candidate.field,
									fieldType: fnType,
									binding: binding,
									staticClassSources: staticClassSources
								});
							return fnType.getFunctionReturn();
					}
			}
		}
		if (rejected)
			throw new TyperError(ctx.getFilePath(), pos, TyAliasExpansion.revealNonNullable(receiverType).getDisplay() + " has no field " + field);
		return null;
	}

	/** Un-erased static class owner for `C` or `var s = C` (excluding erased `Class<C>` variables). */
	static function staticClassValueOwner(expression:HxExpr, scope:TyFunctionEnv, ctx:TyperContext):Null<TyNominalInfo> {
		if (expression == null || ctx == null || ctx.getIndex() == null)
			return null;
		final alias = TypedRuntimeTypeResolver.staticsAlias(expression, scope, ctx);
		if (alias != null)
			return alias;
		final runtimeTarget = TypedRuntimeTypeResolver.resolve(expression, scope, ctx, ValueExpression);
		if (runtimeTarget == null)
			return null;
		return switch (runtimeTarget.getKind()) {
			case Nominal(identity): ctx.getIndex().getByFullName(identity.getCanonicalName());
			case _: null;
		};
	}

	/**
		Retain one unambiguous declaration when its call arity is invalid.

		The ordinary type result stays unresolved, but the structural typed call keeps
		the exact declaration. Backends can then reject a missing required argument
		instead of replacing the call with an unbound-expression fallback.
	**/
	static function resolveCallSelectionCandidate(owner:TyNominalInfo, field:String, isStatic:Bool, args:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext,
			pos:HxPos, ?admittedCandidates:Array<TyFunSig>, ?receiver:TyCallInferenceContext, ?expectedEnum:TyType,
			?expectedResult:TyType):Null<TyMethodCallResolution> {
		final resolved = resolveMethodCall(owner, field, isStatic, args, scope, ctx, pos, admittedCandidates, receiver, null, false, false, expectedEnum,
			expectedResult);
		if (resolved.declaration != null)
			return resolved;
		if (admittedCandidates == null && !isStatic && field != "new" && ctx.instanceMethodOverloadOwners(field, owner).length > 1)
			return null;
		final candidates = admittedCandidates == null ? (isStatic ? owner.staticMethodCandidates(field) : owner.instanceMethodCandidates(field)) : admittedCandidates;
		if (candidates.length != 1)
			return null;
		final candidate = candidates[0];
		final optional = candidate.getArgOptional();
		final rest = candidate.getArgRest();
		var required = 0;
		for (index in 0...candidate.getArgs().length)
			if (!(index < optional.length && optional[index]) && !(index < rest.length && rest[index]))
				required++;
		return args.length < required ? {type: TyType.unknown(), declaration: owner.declarationForSignature(candidate)} : null;
	}

	/** Keep the winning argument order with its declaration for typed-body publication. */
	/**
		The expected enum type that an enum constructor call takes its type arguments from before its
		arguments are typed. Haxe 4.3.7 unifies the constructor's result with the expected enum type
		first (typer.ml:71-124, maybe_type_against_enum), so `Some(new Square(2))` passed for
		`Option<Shape>` is an `Option<Shape>`, and its argument is then checked against `Shape`
		(haxe_ocaml-o7bp5). Only a complete application of the constructor's own enum applies, with
		no type parameter: a generic callee's argument context names that callee's binders, which
		mean nothing at the call site (upstream has fresh monomorphs there).
	**/
	static function expectedEnumApplication(constructor:Null<TyImportedStaticMethod>, expected:Null<TyType>, ?index:TyperIndex):Null<TyType>
		return constructor == null ? null : expectedEnumOfOwner(constructor.getProvider(), expected, index);

	static function expectedEnumOfOwner(owner:Null<TyNominalInfo>, expected:Null<TyType>, ?index:TyperIndex):Null<TyType>
		return owner != null && owner.getIsEnum() ? expectedEnumOf(owner.getIdentity().getCanonicalName(), expected, index) : null;

	static function expectedEnumOf(enumName:String, expected:Null<TyType>, ?index:TyperIndex):Null<TyType> {
		if (expected == null)
			return null;
		final enumExpected = index == null ? TyAliasExpansion.revealNonNullable(expected) : TyperContext.expectedEnumType(index, expected);
		final revealed = enumExpected == null ? TyAliasExpansion.revealNonNullable(expected) : enumExpected;
		final identity = revealed.getNominalIdentity();
		return identity != null
			&& identity.getCanonicalName() == enumName
			&& revealed.getTypeArguments().length > 0
			&& !revealed.hasUnknownComponent()
			&& !revealed.hasTypeParameter()
			&& !revealed.hasOpenMethodParameter() ? revealed : null;
	}

	static function resolveCallSelection(callee:HxExpr, args:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos,
			?expectedResult:TyType):Null<TyMethodCallResolution> {
		switch (callee) {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _):
				return resolveCallSelection(inner, args, scope, ctx, pos, expectedResult);
			case EIdent(name) | EEnumValue(name):
				if (scope.resolveSymbol(name) != null)
					return null;
				final owner = ctx.bareStaticOwner(name, scope);
				final instanceOwner = !scope.isStaticContext() ? ctx.instanceMethodOwner(name) : null;
				if (instanceOwner != null)
					return resolveCallSelectionCandidate(instanceOwner, name, false, args, scope, ctx, pos, null, null, null, expectedResult);
				if (owner != null && owner.staticMethodCandidates(name).length > 0)
					return resolveCallSelectionCandidate(owner, name, true, args, scope, ctx, pos, null, null, null, expectedResult);
				if (owner != null && owner.hasField(name))
					return null;
				final expectedConstructor = ctx.expectedEnumConstructorMethod(name, expectedResult);
				final moduleEnumConstructor = expectedConstructor == null ? ctx.moduleEnumConstructorMethod(name) : expectedConstructor;
				if (moduleEnumConstructor != null)
					return resolveCallSelectionCandidate(moduleEnumConstructor.getProvider(), moduleEnumConstructor.getMemberName(), true, args, scope, ctx,
						pos, moduleEnumConstructor.getCandidates(), null, expectedEnumApplication(expectedConstructor, expectedResult, ctx.getIndex()),
						expectedResult);
				final importedMethod = ctx.importedStaticMethod(name);
				return importedMethod == null ? null : resolveCallSelectionCandidate(importedMethod.getProvider(), importedMethod.getMemberName(), true, args,
					scope, ctx, pos, importedMethod.getCandidates(), null, expectedEnumApplication(importedMethod, expectedResult, ctx.getIndex()),
					expectedResult);
			case EField(object, field) | ENullSafeField(object, field):
				final callExpected = callee.match(ENullSafeField(_, _)) ? null : expectedResult;
				switch (object) {
					case EIdent(typeOrValue):
						// A local or unannotated field holding a class/enum statics (`var s = Something`) calls its static members.
						final alias = TypedRuntimeTypeResolver.staticsAlias(object, scope, ctx);
						final staticOwner = alias != null ? alias : scope.resolveSymbol(typeOrValue) == null
							&& isUpperStartName(typeOrValue) ? TypedRuntimeTypeResolver.resolveTypeQualifier(typeOrValue, scope, ctx, field, pos) : null;
						if (staticOwner != null) {
							final effectiveStaticOwner = TyReceiverMemberLookup.forwardedStaticOwner(staticOwner, field, ctx);
							return resolveCallSelectionCandidate(effectiveStaticOwner, field, true, args, scope, ctx, pos, null, null,
								expectedEnumOfOwner(effectiveStaticOwner, callExpected, ctx.getIndex()), callExpected);
						}
					case _:
						final dotted = dottedFieldPath(object);
						if (dotted.length > 0) {
							final parts = dotted.split(".");
							final last = parts.length == 0 ? "" : parts[parts.length - 1];
							if (scope.resolveSymbol(parts[0]) == null && isUpperStartName(last)) {
								final staticOwner = TypedRuntimeTypeResolver.resolveTypeQualifier(dotted, scope, ctx, field, pos);
								if (staticOwner != null) {
									final effectiveStaticOwner = TyReceiverMemberLookup.forwardedStaticOwner(staticOwner, field, ctx);
									return resolveCallSelectionCandidate(effectiveStaticOwner, field, true, args, scope, ctx, pos, null, null,
										expectedEnumOfOwner(effectiveStaticOwner, callExpected, ctx.getIndex()), callExpected);
								}
							}
						}
				}

				final receiverType = inferExprType(object, scope, ctx, pos);
				final effectiveReceiver = TyReceiverMemberLookup.forwardedReceiver(receiverType, field, ctx);
				final index = ctx.getIndex();
				final owner = nominalInfoForType(index, effectiveReceiver);
				return owner == null ? null : resolveCallSelectionCandidate(owner, field, false, args, scope, ctx, pos, null,
					{expression: object, type: effectiveReceiver}, null, callExpected);
			case _:
		}
		return null;
	}

	static function functionReferenceType(sig:TyFunSig):TyType {
		return TyType.functionSignature([
			for (index in 0...sig.getArgs().length)
				TyCallableSignature.argumentParameter(sig, index)
		], sig.getReturnType());
	}

	/**
		Named functions and ordinary typed class literals are not writable locals.
		Explicit untyped syntax may replace a runtime type binding, but it does not
		remove a named local function's write restriction.
		Resolve the nearest declaration so a writable shadow or copied callable
		does not inherit the original function name's write restriction.
	 */
	static function assertWritableLocal(expression:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Void {
		if (!scope.isUntypedContext()
			&& !expression.match(EUntyped(_))
			&& TypedRuntimeTypeResolver.resolve(expression, scope, ctx, ValueExpression) != null)
			throw new TyperError(ctx.getFilePath(), pos, "Invalid assign");
		switch (expression) {
			case EField(receiver, name) if (!scope.isUntypedContext()):
				scope.getInference().requireWritableField(receiver, name, scope);
			case EIdent("abstract") if (Std.isOfType(ctx.currentClass(), TyAbstractInfo)):
				// Only `this` names writable storage. Both views become ThisValue after typing.
				throw new TyperError(ctx.getFilePath(), pos, "Property 'abstract' is read-only");
			case EIdent(name):
				final symbol = scope.resolveSymbol(name);
				if (symbol != null && symbol.getKind() == NamedFunction)
					throw new TyperError(ctx.getFilePath(), pos, "Cannot access function " + name + " for writing");
			case EParenthesized(_, position):
				throw new TyperError(ctx.getFilePath(), position, "Invalid assign");
			case EPrivateAccess(inner, position):
				assertWritableLocal(inner, scope, ctx, position);
			case EUntyped(inner):
				scope.withUntyped(() -> {
					assertWritableLocal(inner, scope, ctx, pos);
					return true;
				});
			case _:
		}
	}

	/**
		Infer a function-value call without inventing a declaration identity.
		A selected structural callable reuses the already inferred receiver type;
		repeating receiver inference could allocate another generic occurrence.
	**/
	static function inferFunctionValueCall(callee:HxExpr, args:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos, ?expectedResult:TyType,
			?selectedCallable:TyType, ?sourceCall:HxExpr):TyType {
		switch (callee) {
			case ELambda(names, body, signature) if (names.length == args.length):
				final argumentTypes = [for (argument in args) inferExprType(argument, scope, ctx, pos)];
				return inferLambdaType(names, body, argumentTypes, scope, ctx, pos, signature, expectedResult).getFunctionReturn();
			case ESourceFunction(facts, body, defaults, sourcePosition) if (facts.getArguments().length == args.length):
				final argumentTypes = [for (argument in args) inferExprType(argument, scope, ctx, pos)];
				final context = TyType.functionType(argumentTypes, expectedResult == null ? TyType.unknown() : expectedResult);
				return inferSourceFunctionType(callee, facts, body, defaults, scope, ctx, sourcePosition, context).getFunctionReturn();
			case _:
		}
		var calleeType = selectedCallable == null ? inferExprType(callee, scope, ctx, pos) : selectedCallable;
		// Re-reading a captured inference term recovers its declaration type.
		// Use the case's callable view without binding that shared term globally.
		final local = scope.hasCaseEquations() && switch callee {
			case EIdent(name) | EEnumValue(name): scope.resolveSymbol(name) != null;
			case _: false;
		};
		final inferred = scope.getInference().expressionType(callee, calleeType, scope);
		final contextType = TyReceiverMemberLookup.callableTarget(local ? scope.caseType(inferred) : inferred, ctx.getIndex());
		// Calling an abstract value dispatches to its operator even if the
		// implementation method is private. Reuse the inferred receiver and
		// preserve the exact method syntax for typed-body replay.
		if (sourceCall != null && contextType.getNominalIdentity() != null && ctx.getIndex() != null) {
			final owner = ctx.getIndex().getAbstractByFullName(contextType.getNominalIdentity().getCanonicalName());
			final callOperator = owner == null ? null : owner.instanceCallOperator();
			if (callOperator != null) {
				final name = callOperator.getSignature().getName();
				final result = resolveMethodCall(owner, name, false, args, scope, ctx, pos, [callOperator.getSignature()],
					{expression: callee, type: contextType}, null, false, false, null, expectedResult);
				if (result.declaration == null)
					throw new TyperError(ctx.getFilePath(), pos,
						"No matching call operator for "
						+ contextType.getDisplay()
						+ " with "
						+ args.length
						+ " arguments");
				if (!scope.getInference().isSealed())
					scope.getInference().recordLoweredCall(sourceCall, ECall(EField(callee, name), args));
				return result.type;
			}
		}
		final hasSpread = args.filter(argument -> argument.match(ECall(EIdent("__hxhx_spread"), [_]))).length > 0;
		final contexts:Array<Null<TyType>> = contextType.isFunction()
			&& !hasSpread ? TyCallArgumentContext.functionValue(TyCallableSignature.fromFunctionValue(contextType), args.length, ctx.getIndex(),
				args) : [for (_ in args) null];
		final argumentTypes = [
			for (index in 0...args.length)
				switch (args[index]) {
					case ECall(EIdent("__hxhx_spread"), [container]):
						inferExprType(container, scope, ctx, pos);
					case argument:
						final shared = contexts[index];
						// Replay reads the original collection occurrence even if the
						// callable acquired a more concrete parameter type afterward.
						var context = shared != null
							&& TypedCollectionExpectation.context(shared) != null
							&& scope.getInference().isSealed() ? null : shared;
						if (context == null
							&& !hasSpread
							&& contextType.isFunction()
							&& contextType.getFunctionArguments().length == args.length
							&& TypedAnonymousLiteral.isLiteral(argument)) {
							final paramType = contextType.getFunctionArguments()[index];
							if (!paramType.hasUnknownComponent()
								&& TyAliasExpansion.revealNonNullable(paramType).isAnonymous()
								&& TyStructuralArgument.literalFits(argument, paramType))
								context = paramType;
						}
						inferExprType(argument, scope, ctx, pos, context);
				}
		];
		scope.getInference().constrainInferredCallable(callee, args, argumentTypes, scope);
		final original = scope.getInference().expressionType(callee, calleeType, scope);
		final refined = local ? scope.caseOverride(original) : null;
		final rawCalleeType = TyAliasExpansion.revealNonNullable(refined ?? original);
		calleeType = TyReceiverMemberLookup.callableTarget(rawCalleeType, ctx.getIndex());
		if (scope.getInference().isUncheckedCallable(callee, scope)
			&& !calleeType.isUnknown()
			&& !calleeType.isDynamic()
			&& !calleeType.isFunction())
			throw new TyperError(ctx.getFilePath(), pos, "Inferred cast value " + calleeType.getDisplay() + " cannot be called");
		rejectNonCallable(rawCalleeType, calleeType, callee, scope, ctx, pos);
		// The solver checks open field requirements against the real core declaration.
		if (!scope.getInference().isSealed()
			&& calleeType.isFunction()
			&& Lambda.exists(calleeType.getFunctionArguments(), input -> input.unwrapNull().isAnonymous()))
			for (argument in argumentTypes)
				if (argument.unwrapNull().isPrimitive())
					ensurePrimitiveProviders(argument, ctx);
		// Inference owns shared constraints; this source boundary supplies the
		// diagnostic location and preserves ordinary typed-error handling.
		final captured = refined != null ? null : try {
			scope.getInference()
				.callCaptured(callee, args, argumentTypes, scope, ctx, pos,
					(expected, supplied) -> overloadArgScore(expected, supplied, [], ctx.getIndex()) >= 0);
		} catch (message:String) {
			throw new TyperError(ctx.getFilePath(), pos, message);
		};
		if (captured != null)
			return captured;
		// A call through an explicitly Dynamic value also has a Dynamic result.
		// Unknown callees remain unproved; this permission must not fill missing facts.
		if (calleeType.isDynamic()) {
			// Record argument use without sealing its inference term. A later
			// concrete use can still constrain an unchecked value or its alias.
			if (!scope.getInference().constrain(args, [for (_ in args) calleeType], scope, ctx.getIndex()))
				throw new TyperError(ctx.getFilePath(), pos, "Dynamic call argument constraints are inconsistent");
			return calleeType;
		}
		if (!calleeType.isFunction())
			return TyType.unknown();
		final signature = TyCallableSignature.fromFunctionValue(calleeType);
		final parameters = signature.getParameters().filter(parameter -> !parameter.isRest);
		TyBasicNullArgument.check(parameters.map(parameter -> parameter.type), parameters.map(parameter -> parameter.isOptional), argumentTypes, ctx, pos,
			false);
		final kinds:Array<TyCallAlignment.TyCallOperandKind> = [
			for (argument in args)
				argument.match(ECall(EIdent("__hxhx_spread"), [_])) ? Spread : Value
		];
		switch (TyCallbackArgumentContext.resolve(signature, args, argumentTypes, kinds, scope, ctx.getIndex(), callee,
			source -> staticClassValueOwner(args[source], scope, ctx) != null)) {
			case Rejected(failure):
				throw new TyperError(ctx.getFilePath(), pos, TyCallValidation.describeFailure(failure, signature, argumentTypes, kinds));
			case Aligned(_):
		}
		return signature.getResultType();
	}

	/**
		Type an authored function while retaining its body and exact return destination.
		Full functions collect explicit returns. Only arrows use normal body completion
		as an implicit result. Defaults are checked separately from body completion.
	 */
	static function inferSourceFunctionType(source:HxExpr, facts:HxSourceFunction, body:HxExpr, defaults:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext,
			pos:HxPos, ?context:TyType):TyType {
		facts.assertDefaultCount(defaults.length);
		final genericParams = facts.getGenerics().getParameters();
		if (genericParams.length > 0) {
			if (facts.getDeclaredName() == null)
				throw new TyperError(ctx.getFilePath(), pos, "Type parameters not supported in unnamed local functions");
			if (facts.getPlacement() == Value)
				throw new TyperError(ctx.getFilePath(), pos, "Type parameters are not supported for rvalue functions");
			for (parameter in genericParams)
				if (parameter.defaultType != null)
					throw new TyperError(ctx.getFilePath(), parameter.pos, "Default type parameters are only supported on types");
		}
		final retained = scope.getInference().sourceFunctionType(source);
		if (retained != null) {
			// A speculative block traversal still needs the named declaration in
			// its current lexical scope. Reusing the solved signature without that
			// binding makes a later call in the same block appear unresolved.
			final name = facts.getDeclaredName();
			if (name != null) {
				final replayed = scope.declareLocal(name, retained, NamedFunction);
				scope.getInference().bindReplayLocalGenericScheme(replayed, source);
			}
			return retained;
		}
		final localTypeParams = new Array<TyTypeParameterId>();
		if (genericParams.length > 0) {
			final nestedId = new TyNestedFunctionId({
				ownerIdentity: scope.getOwnerIdentity(),
				sourceOrdinal: scope.nextLocalOrdinal(),
				form: facts.getKind() == Arrow ? Arrow : Ordinary,
				origin: Authored,
				kind: LocalDeclaration
			});
			for (index in 0...genericParams.length)
				localTypeParams.push(TyTypeParameterId.nestedFunction(nestedId, index, genericParams[index].name));
		}
		return scope.withTypeParameters(localTypeParams,
			() -> inferSourceFunctionTypeBody(source, facts, body, defaults, scope, ctx, pos, context, genericParams, localTypeParams));
	}

	static function inferSourceFunctionTypeBody(source:HxExpr, facts:HxSourceFunction, body:HxExpr, defaults:Array<HxExpr>, scope:TyFunctionEnv,
			ctx:TyperContext, pos:HxPos, context:Null<TyType>, genericParams:Array<HxTypeSyntax.HxTypeSyntaxParameter>,
			localTypeParams:Array<TyTypeParameterId>):TyType {
		final resolvedConstraints = new haxe.ds.StringMap<Array<TyType>>();
		if (genericParams.length > 0) {
			final visibleParams = hintTypeParameters(ctx, scope);
			for (index in 0...genericParams.length) {
				final paramId = localTypeParams[index];
				final key = paramId.getCanonicalKey();
				final bounds = [
					for (bound in HxTypeSyntax.constraintMembers(genericParams[index].constraints))
						ctx.resolveParsedTypeUse(bound, visibleParams, key).getType()
				];
				if (bounds.length > 0) {
					resolvedConstraints.set(key, bounds);
					if (ctx.getIndex() != null)
						ctx.getIndex().registerLocalParameterBounds(paramId, bounds);
				}
			}
		}
		final signature = facts.getSignature();
		final parameters = signature.getParameters();
		final names = facts.getArguments();
		final contextual = TyCallArgumentContext.callback(context, names, body, ctx.getIndex());
		final argumentTypes = new Array<TyType>();
		for (index in 0...parameters.length) {
			final parameter = parameters[index];
			final selected = sourceParameterType(parameter, contextual == null ? null : contextual.getFunctionArguments()[index], ctx, scope, pos);
			// Full functions apply concrete defaults before the body. Arrows retain
			// nullable defaulted inputs upstream; a question mark is nullable in either form.
			argumentTypes.push((parameter.isOptional || (parameter.hasDefault && facts.getKind() == Arrow))
				&& !selected.isNullable() ? TyType.nullable(selected) : selected);
		}
		final written = signature.getReturnTypeHint();
		final contextReturn = contextual == null ? null : contextual.getFunctionReturn();
		final expected = written == null ? (contextReturn == null
			|| contextReturn.isUnknown() ? null : contextReturn) : typeFromHintInContext(written, ctx, scope);
		final declaredName = facts.getDeclaredName();
		final initialCallable = TyCallableSignature.sourceFunctionType(names, signature, argumentTypes, expected == null ? TyType.unknown() : expected);
		final declared = declaredName == null ? null : scope.declareLocal(declaredName, initialCallable, NamedFunction);
		final initialGenericScheme = declared != null
			&& localTypeParams.length > 0 ? new TyLocalGenericScheme(declared.getIdentity().getCanonicalKey(), declaredName, localTypeParams,
				resolvedConstraints, initialCallable, pos) : null;
		if (initialGenericScheme != null)
			scope.getInference().setLocalGenericScheme(initialGenericScheme, source);
		final controls = scope.requireControlScope();
		final target = controls.enter(Function, TypedBodyFingerprint.forExpression(source));
		scope.enterLexicalScope();
		final parameterSymbols = [
			for (index in 0...names.length)
				scope.declareLocal(names[index], argumentTypes[index], LambdaParameter)
		];
		final defaultIndexes = facts.getDefaultParameterIndexes();
		for (index in 0...defaults.length) {
			final valueType = inferExprType(defaults[index], scope, ctx, pos);
			final parameterIndex = defaultIndexes[index];
			final parameterType = argumentTypes[parameterIndex];
			if (isStrict() && !parameterType.unwrapNull().isUnknown() && TyType.unify(parameterType, valueType) == null)
				throw new TyperError(ctx.getFilePath(), pos, "function default is not compatible with its parameter");
			if (parameterType.unwrapNull().isUnknown() && valueType.isNullLiteral()) {
				// A `null` default only makes an omitted input optional and nullable, as in Haxe
				// 4.3.7; later uses still choose its type, so it stays an inference variable.
				if (!parameterType.isNullable()) {
					argumentTypes[parameterIndex] = TyType.nullable(parameterType);
					parameterSymbols[parameterIndex].setType(argumentTypes[parameterIndex]);
				}
			} else if (parameterType.unwrapNull().isUnknown()) {
				final selected = parameterType.isNullable() && !valueType.isNullable() ? TyType.nullable(valueType) : valueType;
				argumentTypes[parameterIndex] = selected;
				parameterSymbols[parameterIndex].setType(selected);
				if (TyEnumDefault.isOpen(valueType, ctx.getIndex())
					&& !scope.getInference().bindEnumDefault(parameterSymbols[parameterIndex], defaults[index], scope))
					throw new TyperError(ctx.getFilePath(), pos, "function default conflicts with parameter inference");
			} else if (valueType.isNullLiteral() && !parameterType.isNullable()) {
				// An explicit null default supplies null even without question-mark syntax.
				final selected = TyType.nullable(parameterType);
				argumentTypes[parameterIndex] = selected;
				parameterSymbols[parameterIndex].setType(selected);
			}
		}
		// Omitted source-function inputs must share the same inference variables
		// as calls in their body, including generic results constrained later.
		for (index in 0...parameterSymbols.length)
			scope.getInference().registerSourceParameter(parameterSymbols[index], parameters[index].isRest);
		// Recursive calls in the body share the result that the body selects.
		// Generic local functions instantiate per call through their scheme instead of
		// freezing a single monomorphic callable term on the declaration symbol.
		final namedResult = declared != null && expected == null && initialGenericScheme == null;
		if (namedResult)
			scope.getInference().declareNamedFunction(declared, parameterSymbols);
		controls.beginReturns(target, expected);
		// A Void callback discards an arrow's implicit result. An explicit return
		// still belongs to the return target above and must satisfy its contract.
		final discardResult = expected != null && written == null && expected.isVoid();
		final implicitResult = facts.getKind() == Arrow && !discardResult ? expected : null;
		final bodyType = TyEmptySourceGroup.isEmpty(body) ? TyType.fromHintText("Void") : inferExprType(body, scope, ctx, pos, implicitResult);
		final returned = new Array<TyType>();
		final returnTerms = new Array<TyInferenceTerm>();
		for (evidence in controls.finishReturns(target)) {
			final type = scope.getInference().termType(evidence.term);
			TyLambdaResultContract.check(type, expected, ctx.getFilePath(), evidence.position, isStrict());
			returned.push(type);
			returnTerms.push(evidence.term);
		}
		if (facts.getKind() == Arrow && !discardResult && !bodyType.isNoNormalCompletion()) {
			TyLambdaResultContract.check(bodyType, implicitResult, ctx.getFilePath(), pos, isStrict());
			returned.push(bodyType);
			final bodyTerm = scope.getInference().closureReturn(body, bodyType, scope);
			returnTerms.push(bodyTerm == null ? TyInferenceSolver.fromType(bodyType) : bodyTerm);
		}
		var inferred = TyType.fromHintText("Void");
		var allDynamicReturns = false;
		final nonDynamicReturnTerms = new Array<TyInferenceTerm>();
		if (returned.length > 0) {
			final nonDynamicReturns = new Array<TyType>();
			for (index in 0...returned.length) {
				if (!returned[index].isDynamic()) {
					nonDynamicReturns.push(returned[index]);
					nonDynamicReturnTerms.push(returnTerms[index]);
				}
			}
			if (nonDynamicReturns.length == 0) {
				// Haxe 4.3.7 unifies a Dynamic return with an open function's return monomorph without
				// binding it, so a local function whose returns are all Dynamic keeps an open result
				// (`()->?`, as in `haxe.Template.parseExpr`) until a concrete destination binds it.
				allDynamicReturns = expected == null;
				inferred = allDynamicReturns ? TyType.unknown() : TyType.fromHintText("Dynamic");
			} else {
				inferred = nonDynamicReturns[0];
				for (index in 1...nonDynamicReturns.length) {
					final next = nonDynamicReturns[index];
					final unified = TyType.unify(inferred, next);
					if (unified == null && isStrict())
						throw new TyperError(ctx.getFilePath(), pos, "function returns have incompatible types");
					inferred = unified == null ? TyType.fromHintText("Dynamic") : unified;
				}
			}
		}
		// Adopt a contextual return type only when the body's inferred return is compatible
		// (or never completes normally, e.g. unconditional throw). Otherwise keep `inferred`
		// so non-strict call and record checks still observe and reject incompatible callbacks.
		final selected = if (expected == null) {
			inferred;
		} else if (written != null) {
			expected;
		} else {
			final compatible = inferred.isDynamic()
				|| inferred.hasUnknownComponent()
				|| expected.isVoid()
				|| expected.hasTypeParameter()
				|| (returned.length == 0 && bodyType.isNoNormalCompletion())
				|| switch TyAssignmentCompatibility.classify(expected, inferred, Unchecked) {
					case Compatible: true;
					case Incompatible: false;
					case Unknown: overloadArgScore(expected, inferred, [],
							ctx.getIndex()) >= 0 || (inferred.isNullLiteral() && TyNullArgument.acceptsLiteral(expected, ctx.getIndex()));
				};
			compatible ? expected : inferred;
		};
		if (facts.getKind() != Arrow && !bodyType.isNoNormalCompletion())
			TyLambdaResultContract.check(TyType.fromHintText("Void"), expected != null ? expected : selected, ctx.getFilePath(), pos, isStrict());
		for (index in 0...parameterSymbols.length)
			argumentTypes[index] = scope.getInference().localType(parameterSymbols[index]);
		scope.exitLexicalScope();
		controls.exit(target);
		final callableType = TyCallableSignature.sourceFunctionType(names, signature, argumentTypes, selected);
		if (declared != null)
			declared.setType(callableType);
		if (initialGenericScheme != null)
			scope.getInference().setLocalGenericScheme(initialGenericScheme.withCallableType(callableType), source);
		// Retain unresolved non-Dynamic return terms from every path. Dynamic returns never
		// constrain the return monomorph in Haxe 4.3.7, so keeping only non-Dynamic terms preserves
		// unification between omitted inputs and the closure's result (e.g. `if (c) return dyn; return x;`).
		final resultTerm = if (allDynamicReturns) {
			scope.getInference().openFunctionResult();
		} else if (expected == null && selected.hasUnknownComponent()) {
			scope.getInference().sourceFunctionResult(nonDynamicReturnTerms);
		} else {
			null;
		};
		if (namedResult && !scope.getInference().settleNamedFunction(declared, selected, resultTerm))
			throw new TyperError(ctx.getFilePath(), pos, "recursive call result conflicts with the function result");
		scope.getInference().recordSourceFunction(source, callableType, parameterSymbols, resultTerm);
		return callableType;
	}

	/**
		Type one direct call to a named generic local function independently of other calls.
	**/
	static function inferLocalGenericCall(callExpr:HxExpr, scheme:TyLocalGenericScheme, args:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext,
			pos:HxPos):TyType {
		final retained = scope.getInference().localGenericCallType(callExpr);
		if (scope.getInference().isSealed() && retained != null)
			return TyFunctionInference.localResult(retained ?? throw "missing local call");
		final argumentTypes = [for (argument in args) inferExprType(argument, scope, ctx, pos)];
		final bound = scheme.instantiateCall(argumentTypes, ctx.getIndex(), (expected, actual) -> constraintAccepts(expected, actual, ctx.getIndex()),
			(expected, actual) -> overloadArgScore(expected, actual, [], ctx.getIndex()) >= 0);
		return switch bound {
			case Rejected(message): throw new TyperError(ctx.getFilePath(), pos, message);
			case Bound(callable, open):
				if (TyBasicNullArgument.isStaticTarget(ctx))
					TyBasicNullArgument.check(callable.getFunctionArguments(), scheme.getSignature().getArgOptional(), argumentTypes, ctx, pos);
				scope.getInference().recordLocalGenericCall(callExpr, callable, open, args, argumentTypes, scope, ctx.getIndex());
		};
	}

	/**
		Type one direct call to a generic method declared on an anonymous structure type,
		such as `({function map<T>(f:Int -> T):Array<T>;})`, instantiating its binders per call.
	**/
	static function inferStructuralGenericMethodCall(callExpr:HxExpr, fieldName:String, methodParams:Array<TyTypeParameterId>, callableType:TyType,
			args:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):TyType {
		final retained = scope.getInference().localGenericCallType(callExpr);
		if (scope.getInference().isSealed() && retained != null)
			return TyFunctionInference.localResult(retained ?? throw "missing structural call");
		final callableSig = TyCallableSignature.fromFunctionValue(callableType);
		final params = callableSig.getParameters();
		final sig = new TyFunSig(fieldName, false, [for (p in params) p.name], [for (p in params) p.type], [for (p in params) p.isOptional],
			[for (p in params) p.isRest], callableSig.getResultType(), pos);
		final sharedContexts = TyCallArgumentContext.shared([sig], args.length, [methodParams], ctx.getIndex(), args);
		final argumentTypes = new Array<TyType>();
		for (index in 0...args.length) {
			var expected = sharedContexts[index];
			if (expected == null)
				expected = TyCallArgumentContext.prefixSpecialized([sig], args.length, [methodParams], argumentTypes, index, ctx.getIndex(), args[index]);
			argumentTypes.push(inferExprType(args[index], scope, ctx, pos, expected));
		}
		final constraints = new haxe.ds.StringMap<Array<TyType>>();
		if (ctx.getIndex() != null)
			for (param in methodParams) {
				final bounds = ctx.getIndex().getParameterBounds(param);
				if (bounds.length > 0)
					constraints.set(param.getCanonicalKey(), bounds);
			}
		final bound = TyMethodGenericBinding.bindLocalGenericCall({
			parameters: methodParams,
			constraints: constraints,
			signature: sig,
			callableType: callableType,
			actual: argumentTypes,
			index: ctx.getIndex(),
			acceptsConstraint: (expected, actual) -> constraintAccepts(expected, actual, ctx.getIndex()),
			acceptsArgument: (expected, actual) -> overloadArgScore(expected, actual, [], ctx.getIndex()) >= 0
		});
		return switch bound {
			case Rejected(message): throw new TyperError(ctx.getFilePath(), pos, message);
			case Bound(callable, open):
				if (TyBasicNullArgument.isStaticTarget(ctx))
					TyBasicNullArgument.check(callable.getFunctionArguments(), sig.getArgOptional(), argumentTypes, ctx, pos);
				scope.getInference().recordLocalGenericCall(callExpr, callable, open, args, argumentTypes, scope, ctx.getIndex());
		};
	}

	/** Ensure `String` core provider is loaded in `ctx`'s index before solver constraints discharge String member requirements. */
	static function ensurePrimitiveProviders(type:Null<TyType>, ctx:TyperContext):Void {
		if (type == null || ctx == null)
			return;
		final unwrapped = type.unwrapNull();
		if (unwrapped.getSemanticKey() == "primitive:String") {
			ctx.resolveCoreProvider("String");
			return;
		}
		if (unwrapped.isFunction()) {
			for (arg in unwrapped.getFunctionArguments())
				ensurePrimitiveProviders(arg, ctx);
			ensurePrimitiveProviders(unwrapped.getFunctionReturn(), ctx);
			return;
		}
		if (unwrapped.isAnonymous()) {
			for (fieldType in unwrapped.getAnonymousFieldTypes())
				ensurePrimitiveProviders(fieldType, ctx);
			return;
		}
		for (arg in unwrapped.getTypeArguments())
			ensurePrimitiveProviders(arg, ctx);
	}

	/** Type a lambda with the parameter contract supplied by its call or written signature. */
	static function inferLambdaType(names:Array<String>, body:HxExpr, argumentTypes:Array<TyType>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos,
			?signature:HxLambdaSignature, ?contextResult:TyType):TyType {
		final selectedArguments = argumentTypes.copy();
		if (signature != null) {
			final parameters = signature.getParameters();
			if (parameters.length != names.length)
				throw new TyperError(ctx.getFilePath(), pos, "lambda signature does not match its parameters");
			for (index in 0...parameters.length) {
				final parameter = parameters[index];
				if (parameter.typeHint != null) {
					var hint = parameter.typeHint;
					if (parameter.isRest && !StringTools.startsWith(hint, "haxe.Rest<") && !StringTools.startsWith(hint, "Rest<"))
						hint = "haxe.Rest<" + hint + ">";
					selectedArguments[index] = typeFromHintInContext(hint, ctx, scope);
				}
			}
		}
		scope.enterLexicalScope();
		final parameterSymbols = [
			for (index in 0...names.length)
				scope.declareLocal(names[index], selectedArguments[index], LambdaParameter)
		];
		final writtenResult = signature == null ? null : signature.getReturnTypeHint();
		final writtenType = writtenResult == null ? null : typeFromHintInContext(writtenResult, ctx, scope);
		final expected = writtenType == null ? contextResult : writtenType;
		final result = if (TyEmptySourceGroup.isEmpty(body)) {
			final empty = TyType.fromHintText("Void");
			TyLambdaResultContract.check(empty, expected, ctx.getFilePath(), pos, isStrict());
			empty;
		} else {
			inferExprType(body, scope, ctx, pos, expected);
		};
		for (index in 0...parameterSymbols.length)
			selectedArguments[index] = scope.getInference().localType(parameterSymbols[index]);
		scope.exitLexicalScope();
		// A contextual return contract does not change the Dynamic body's own type.
		// Targets must adapt that body value when returning through this callable.
		final contextualResult = result.isDynamic()
			&& contextResult != null
			&& !contextResult.hasUnknownComponent() ? contextResult : result;
		final selectedResult = writtenType == null ? contextualResult : writtenType;
		return TyCallableSignature.sourceFunctionType(names, signature, selectedArguments, selectedResult);
	}

	/**
		Select the value type produced by the parser's expression-level try sentinel.

		A normally completing concrete try branch remains authoritative when a
		`Dynamic` catch branch flows into it. This matches Haxe's typed expression:
		the catch expression itself stays Dynamic, while the complete try expression
		keeps the concrete successful result. Other branch combinations continue to
		use the typer's ordinary bounded unification.
	**/
	static function inferStructuralTryResult(args:Array<HxExpr>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos, ?expectedResult:TyType):Null<TyType> {
		final structure = switch (args) {
			case [ELambda(tryArguments, tryBody, signature), EArrayDecl(entries), tail] if (tryArguments.length == 0):
				final lambda:HxExpr = ELambda(tryArguments, tryBody, signature);
				{tryLambda: lambda, catches: entries, continuation: tail};
			case _: null;
		};
		if (structure == null)
			return null;

		final handlers = new Array<{name:String, typeHint:String, body:HxExpr}>();
		for (entry in structure.catches)
			switch (entry) {
				case EArrayDecl([EString(name), EString(typeHint), ELambda(handlerArguments, handlerBody)])
					if (handlerArguments.length == 1 && handlerArguments[0] == name):
					handlers.push({name: name, typeHint: typeHint, body: handlerBody});
				case _:
					return null;
			}

		var result = inferFunctionValueCall(structure.tryLambda, [], scope, ctx, pos, expectedResult);
		if (result == null)
			result = TyType.unknown();
		for (handler in handlers) {
			// The parser uses a lambda to carry the handler body, but its parameter
			// is a catch declaration with a source-owned type, not an untyped lambda argument.
			scope.enterLexicalScope();
			final hint = StringTools.trim(handler.typeHint);
			scope.declareLocal(handler.name, typeFromHintInContext(hint.length == 0 ? "haxe.Exception" : hint, ctx, scope), CatchVariable);
			final catchResult = inferExprType(handler.body, scope, ctx, pos, expectedResult);
			scope.exitLexicalScope();
			if (!result.isUnknown() && !result.isDynamic() && catchResult.isDynamic())
				continue;
			final unified = TyType.unify(result, catchResult);
			result = unified == null ? TyType.fromHintText("Dynamic") : unified;
		}
		inferExprType(structure.continuation, scope, ctx, pos);
		return result;
	}

	static function acceptsNullCoalesceFallbackContext(expr:HxExpr, leftContext:TyType, ctx:TyperContext):Bool {
		if (TyperContext.expectedEnumOwner(ctx.getIndex(), leftContext) != null
			|| TyperContext.expectedEnumAbstract(ctx.getIndex(), leftContext) != null)
			return true;
		var current = expr;
		while (true)
			switch current {
				case EParenthesized(inner, _) | EPrivateAccess(inner, _):
					current = inner;
				case _:
					break;
			}
		return switch current {
			case EArrayDecl(_) | ELambda(_, _, _) | ESourceFunction(_, _, _, _) | EAnon(_, _) | ENull:
				true;
			case _:
				false;
		};
	}

	static function commonNominalSupertype(left:TyType, right:TyType, index:Null<TyperIndex>):Null<TyType> {
		if (index == null || left == null || right == null)
			return null;
		final leftRevealed = TyAliasExpansion.revealNonNullable(left);
		final rightRevealed = TyAliasExpansion.revealNonNullable(right);
		final leftIdentity = leftRevealed.getNominalIdentity();
		final rightIdentity = rightRevealed.getNominalIdentity();
		if (leftIdentity == null || rightIdentity == null)
			return null;
		final leftAncestors = new haxe.ds.StringMap<TyType>();
		var cursor:Null<TyType> = leftRevealed;
		var depth = 0;
		while (cursor != null && depth++ < 32) {
			final identity = cursor.getNominalIdentity();
			if (identity == null || leftAncestors.exists(identity.getCanonicalName()))
				break;
			leftAncestors.set(identity.getCanonicalName(), cursor);
			final info = index.getByFullName(identity.getCanonicalName());
			cursor = Std.isOfType(info, TyClassInfo) ? (cast info : TyClassInfo).getSuperType() : null;
		}
		cursor = rightRevealed;
		depth = 0;
		while (cursor != null && depth++ < 32) {
			final identity = cursor.getNominalIdentity();
			if (identity == null)
				break;
			final matched = leftAncestors.get(identity.getCanonicalName());
			if (matched != null)
				return matched;
			final info = index.getByFullName(identity.getCanonicalName());
			cursor = Std.isOfType(info, TyClassInfo) ? (cast info : TyClassInfo).getSuperType() : null;
		}
		return null;
	}

	static function inferNullCoalesceType(left:TyType, right:TyType, ?expectedResult:TyType, ?index:TyperIndex):TyType {
		if (right != null && right.isNoNormalCompletion())
			return left == null || left.isUnknown() ? TyType.unknown() : (left.isNullWrapped() ? left.unwrapNull() : left);
		if (left != null && !left.isUnknown() && !left.isNullLiteral() && right != null && !right.isUnknown()) {
			final leftNonNull = left.isNullWrapped() ? left.unwrapNull() : left;
			final joined = TyConditionalResult.join(leftNonNull, right, expectedResult, index);
			if (joined != null)
				return joined;
			final common = commonNominalSupertype(leftNonNull, right, index);
			if (common != null)
				return right.isNullable() && !common.isNullable() ? TyType.nullable(common) : common;
		}
		if (right != null && !right.isUnknown())
			return right;
		if (left != null && !left.isUnknown())
			return left.isNullWrapped() ? left.unwrapNull() : left;
		return TyType.unknown();
	}

	static function observeExpectedMethodReferenceInputs(declaration:Null<TyDeclarationInfo>, member:TyFunSig, expectedResult:Null<TyType>,
			scope:Null<TyFunctionEnv>, ctx:TyperContext):Void {
		if (declaration == null
			|| expectedResult == null
			|| !expectedResult.isFunction()
			|| ctx.getIndex() == null
			|| (scope != null && (scope.isSpeculative() || scope.getInference().isSealed())))
			return;
		final expectedArgs = expectedResult.getFunctionArguments();
		if (member.getArgs().length != expectedArgs.length || member.getArgRest().indexOf(true) >= 0)
			return;
		var hasUnknownArg = false;
		for (arg in member.getArgs())
			if (arg.isUnknown()) {
				hasUnknownArg = true;
				break;
			}
		if (!hasUnknownArg)
			return;
		final trial = ctx.getIndex().getMethodInputs().trial(declaration, member, expectedArgs);
		if (trial != null)
			ctx.getIndex().getMethodInputs().commit(trial);
	}

	static function currentStaticMethodReferenceType(name:String, ctx:TyperContext, scope:TyFunctionEnv, ?expectedResult:TyType):Null<TyType> {
		final c = ctx.bareStaticOwner(name, scope);
		if (c == null)
			return null;
		final candidates = c.staticMethodCandidates(name);
		if (candidates.length != 1)
			return null;
		final declaration = c.declarationForSignature(candidates[0]);
		observeExpectedMethodReferenceInputs(declaration, candidates[0], expectedResult, scope, ctx);
		return TyCallableSignature.fromDeclaration(declaration, ctx.getIndex().getMethodBodyResults().signature(declaration)).getFunctionType();
	}

	/**
		Build a function reference type for an unambiguous declared method, refining omitted
		parameters and return types on demand via `TyMethodBodyResults` and local class inference
		(`ctx.refinedMethodReturnType`) while keeping active self-recursive methods safe.
	**/
	static function refinedMethodReferenceType(owner:TyNominalInfo, receiver:Null<TyType>, member:TyFunSig, ctx:TyperContext, ?scope:TyFunctionEnv,
			?expectedResult:TyType):TyType {
		final declaration = owner.declarationForSignature(member);
		observeExpectedMethodReferenceInputs(declaration, member, expectedResult, scope, ctx);
		final applied = TyNominalApplication.signature(ctx.getIndex(), owner, receiver, member);
		if (declaration == null || !applied.getReturnType().isUnknown())
			return functionReferenceType(applied);
		final refinedReturn = ctx.refinedMethodReturnType(declaration, applied.getReturnType());
		if (refinedReturn.isUnknown())
			return functionReferenceType(applied);
		final appliedReturn = TyNominalApplication.applyType(ctx.getIndex(), owner, receiver, refinedReturn);
		return functionReferenceType(new TyFunSig(applied.getName(), applied.getIsStatic(), applied.getArgNames(), applied.getArgs(),
			applied.getArgOptional(), applied.getArgRest(), appliedReturn, applied.getPos()));
	}

	/** Bare method values use the lexical instance and its first declaring ancestor. */
	static function currentInstanceMethodReferenceType(name:String, scope:TyFunctionEnv, ctx:TyperContext, ?expectedResult:TyType):Null<TyType> {
		final owner = scope.isStaticContext() ? null : ctx.instanceMethodOwner(name);
		if (owner == null)
			return null;
		final candidates = owner.instanceMethodCandidates(name);
		return candidates.length == 1 ? refinedMethodReferenceType(owner, currentThisType(ctx), candidates[0], ctx, scope, expectedResult) : null;
	}

	/**
		Select an unambiguous static method without inventing a call or its arguments.
		Lexical locals and data fields take precedence. Instance receivers and
		overloaded method values need separate contextual binding and remain outside
		this selection boundary.
	 */
	/**
		The class or enum whose statics an untyped local or field initializer names:
		for example, `var s = Something;` or an alias of that binding.
		Haxe 4.3.7 types that binding as the class/enum statics (`TySymbol.getStaticsOwner`
		or `TyFieldInitializerTypes.staticsOwnerOf`). Interfaces have no such statics.
	**/
	static function classStaticsOwner(initializer:HxExpr, scope:TyFunctionEnv, ctx:TyperContext):Null<TyNominalInfo> {
		final owner = TypedRuntimeTypeResolver.resolveQualifier(initializer, scope, ctx);
		if (owner == null || !Std.isOfType(owner, TyClassInfo))
			return null;
		final cls:TyClassInfo = cast owner;
		return cls.getIsInterface() ? null : owner;
	}

	/** Resolve an unambiguous payload enum constructor referenced as a bare function value (`list.map(A)`, `foo(Add, ...)`). */
	static function bareEnumConstructorDeclaration(name:String, ctx:TyperContext, ?expected:TyType):Null<TyDeclarationInfo> {
		final expectedCtor = ctx.expectedEnumConstructorMethod(name, expected);
		final selected = expectedCtor != null ? expectedCtor : ctx.moduleEnumConstructorMethod(name);
		if (selected != null && selected.getCandidates().length == 1)
			return selected.getProvider().declarationForSignature(selected.getCandidates()[0]);
		final imported = ctx.importedStaticMethod(name);
		if (imported != null && imported.getCandidates().length == 1) {
			final decl = imported.getProvider().declarationForSignature(imported.getCandidates()[0]);
			if (decl != null && decl.getIsEnumConstructor())
				return decl;
		}
		return null;
	}

	static function resolveStaticMethodValue(expression:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, ?expected:TyType):Null<TyDeclarationInfo> {
		function select(owner:TyNominalInfo, name:String):Null<TyDeclarationInfo> {
			if (owner == null || owner.fieldInfo(name) != null)
				return null;
			final candidates = owner.staticMethodCandidates(name);
			return candidates.length == 1 ? owner.declarationForSignature(candidates[0]) : null;
		}
		return switch (expression) {
			case EIdent(name) | EEnumValue(name):
				if (scope.resolveSymbol(name) != null
					|| currentFieldReferenceType(name, ctx) != null
					|| (!scope.isStaticContext() && ctx.instanceMethodOwner(name) != null))
					return null;
				final owner = ctx.bareStaticOwner(name, scope);
				if (owner != null)
					return select(owner, name);
				if (ctx.importedStaticField(name) != null)
					return null;
				final imported = ctx.importedStaticMethod(name);
				final importedDecl = imported != null
					&& imported.getCandidates().length == 1 ? imported.getProvider().declarationForSignature(imported.getCandidates()[0]) : null;
				bareEnumConstructorDeclaration(name, ctx, expected) ?? importedDecl;
			case EField(object, name):
				select(TyReceiverMemberLookup.forwardedStaticOwner(TypedRuntimeTypeResolver.resolveQualifier(object, scope, ctx, name), name, ctx), name);
			case _: null;
		};
	}

	static function importedStaticMethodReferenceType(name:String, ctx:TyperContext):Null<TyType> {
		final importedMethod = ctx.importedStaticMethod(name);
		if (importedMethod == null)
			return null;
		final candidates = importedMethod.getCandidates();
		if (candidates.length != 1)
			return null;
		final declaration = importedMethod.getProvider().declarationForSignature(candidates[0]);
		return TyCallableSignature.fromDeclaration(declaration, ctx.getIndex().getMethodBodyResults().signature(declaration)).getFunctionType();
	}

	/** Deep alias-expanded key for overload override comparison (`Array<MyInt>` matches `Array<Int>`). */
	static function overloadTypeKey(type:TyType, depth:Int = 0):String {
		if (type == null)
			return "<null>";
		if (depth > 16)
			return type.getSemanticKey();
		final revealed = TyAliasExpansion.reveal(type);
		if (revealed.isNullable())
			return "nullable:" + overloadTypeKey(revealed.unwrapNull(), depth + 1);
		if (revealed.isFunction()) {
			final args = [
				for (argument in revealed.getFunctionArguments())
					overloadTypeKey(argument, depth + 1)
			];
			return "fn:(" + args.join(",") + ")->" + overloadTypeKey(revealed.getFunctionReturn(), depth + 1);
		}
		final identity = revealed.getNominalIdentity();
		final typeArgs = revealed.getTypeArguments();
		if (identity != null && typeArgs.length > 0) {
			final args = [for (argument in typeArgs) overloadTypeKey(argument, depth + 1)];
			return "nom:" + identity.getCanonicalName() + "<" + args.join(",") + ">";
		}
		if (revealed.isAnonymous()) {
			final names = revealed.getAnonymousFieldNames();
			final types = revealed.getAnonymousFieldTypes();
			final fields = [
				for (index in 0...names.length)
					names[index] + ":" + (index < types.length ? overloadTypeKey(types[index], depth + 1) : "<null>")
			];
			return "anon:{" + fields.join(",") + "}";
		}
		return revealed.getSemanticKey();
	}

	/**
		Normalized parameter-signature key used to shadow overridden ancestor `overload`
		methods while preserving distinct overloads (including `Null<T>` vs `T`), deep
		typedef equivalence, and positional method-level generic parameters.
	**/
	static function overloadOverrideKey(owner:TyNominalInfo, raw:TyFunSig, applied:TyFunSig):String {
		final declaration = owner.declarationForSignature(raw);
		final methodParams = declaration == null ? [] : declaration.getTypeParameterIds();
		var methodBindings:Null<haxe.ds.StringMap<TyType>> = null;
		if (methodParams.length > 0) {
			methodBindings = new haxe.ds.StringMap<TyType>();
			for (index in 0...methodParams.length)
				methodBindings.set(methodParams[index].getCanonicalKey(),
					TyType.typeParameter(new TyTypeParameterId("__hxhx_overload_method_param__", index, "P" + index)));
		}
		final args = applied.getArgs();
		final optional = applied.getArgOptional();
		final rest = applied.getArgRest();
		final parts = [
			for (index in 0...args.length) {
				final normalized = methodBindings == null ? args[index] : TyTypeSubstitution.apply(args[index], methodBindings);
				final prefix = (index < optional.length && optional[index] ? "?" : "") + (index < rest.length && rest[index] ? "..." : "");
				prefix + overloadTypeKey(normalized);
			}
		];
		return args.length + "|" + parts.join(",");
	}

	/**
		Whether passing a `Dynamic` argument to `type` incurs Haxe 4.3.7's unboxing penalty in
		overload resolution (non-nullable basic value types and non-`Any` `@:coreType` abstracts).
	**/
	static function isNonNullDynamicUnboxedParam(type:TyType, index:Null<TyperIndex>):Bool {
		if (type == null || type.isNullable() || type.isDynamic() || type.isUnknown())
			return false;
		final revealed = TyAliasExpansion.reveal(type);
		if (revealed.isNullable() || revealed.isDynamic() || revealed.isUnknown())
			return false;
		if (revealed.isPrimitive() && revealed.getSemanticKey() != "primitive:String")
			return true;
		final identity = revealed.getNominalIdentity();
		if (identity != null && index != null) {
			final info = index.getAbstractByFullName(identity.getCanonicalName());
			if (info != null && info.isCoreType() && identity.getCanonicalName() != "Any")
				return true;
		}
		return false;
	}

	/** Select exact instance methods; bare reads require a lexical instance rather than a static context. */
	static function resolveInstanceMethodValue(expression:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, position:HxPos):Null<TyDeclarationInfo> {
		return switch (expression) {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _):
				resolveInstanceMethodValue(inner, scope, ctx, position);
			case EIdent(name) | EEnumValue(name):
				final owner = scope.isStaticContext()
					|| scope.resolveSymbol(name) != null
					|| currentFieldReferenceType(name, ctx) != null ? null : ctx.instanceMethodOwner(name);
				final candidates = owner == null ? [] : owner.instanceMethodCandidates(name);
				candidates.length == 1 ? owner.declarationForSignature(candidates[0]) : null;
			case EField(receiver, name):
				final target = TypedRuntimeTypeResolver.resolve(receiver, scope, ctx, ValueExpression);
				if (target != null) {
					null;
				} else {
					final rawReceiverType = switch (receiver) {
						case EThis: currentThisType(ctx);
						case _: inferExprType(receiver, scope.copyForInference(), ctx, position);
					};
					final receiverOwner = nominalInfoForType(ctx.getIndex(), TyReceiverMemberLookup.forwardedReceiver(rawReceiverType, name, ctx));
					final owner = receiverOwner == null
						|| receiverOwner.fieldInfo(name) != null ? null : ctx.instanceMethodOwner(name, receiverOwner);
					if (owner == null) {
						null;
					} else {
						final candidates = owner.instanceMethodCandidates(name);
						candidates.length == 1 ? owner.declarationForSignature(candidates[0]) : null;
					}
				}
			case _: null;
		};
	}

	/** Return the current class field selected by ordinary value lookup. **/
	static function currentFieldReferenceType(name:String, ctx:TyperContext):Null<TyType> {
		final current = ctx.currentClass();
		if (current == null)
			return null;
		final own = current.fieldInfo(name);
		final inherited = own == null ? ctx.instanceField(name, current) : null;
		final selected = inherited == null ? own : inherited;
		return selected == null ? null : TyNominalApplication.fieldType(ctx.getIndex(), selected, currentThisType(ctx));
	}

	/**
		Whether a bare name denotes a value in this scope: a local, a member, an
		enum constructor, an imported static, a method value, or a runtime type
		value. `TyUndeclaredName` uses this before it reports an unknown name.
	**/
	static function resolvesValueName(name:String, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Bool {
		final expression = HxExpr.EIdent(name);
		return scope.resolveSymbol(name) != null
			|| resolveFieldDeclaration(expression, scope, ctx, pos) != null
			|| currentInstanceMethodReferenceType(name, scope, ctx) != null
			|| currentStaticMethodReferenceType(name, ctx, scope) != null
			|| importedStaticMethodReferenceType(name, ctx) != null
			|| TypedRuntimeTypeResolver.resolve(expression, scope, ctx, ValueExpression) != null;
	}

	/**
		Resolve the exact field declaration selected by the current typed subset.

		This follows the same current-class, fully qualified static, and typed receiver
		paths as expression typing. The immutable field record then travels with the
		typed read so later analyses do not have to reconstruct the receiver path.
	**/
	static function resolveFieldDeclaration(expression:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos, ?expected:TyType):Null<TyFieldInfo> {
		return switch (expression) {
			case EIdent(name) | EEnumValue(name):
				if (scope.resolveSymbol(name) != null) {
					null;
				} else {
					final current = ctx.currentClass();
					final own = current == null ? null : current.fieldInfo(name);
					final localField = own != null || scope.isStaticContext() ? own : ctx.instanceField(name, current);
					final holder = localField == null ? ctx.moduleMember(name) : null;
					if (localField != null) {
						localField;
					} else if (holder != null) {
						final shadowed = (current != null && current.staticMethod(name) != null)
							|| (!scope.isStaticContext() && ctx.instanceMethodOwner(name) != null);
						shadowed ? null : holder.fieldInfo(name);
					} else if (currentMethodShadowsExpectedEnum(name, scope, ctx, expected)) {
						null;
					} else {
						final contextualEnum = ctx.expectedEnumConstructorField(name, expected);
						// An expected enum abstract from any module exposes its declared values too.
						final contextual = contextualEnum == null ? ctx.expectedEnumAbstractValueField(name, expected) : contextualEnum;
						final enumField = contextual == null ? ctx.moduleEnumConstructorField(name) : contextual;
						// A bare value of an enum abstract in this module, such as `T1` for
						// `enum abstract ET(Int) to Int { var T1 = 1; }`, is that abstract's field.
						// Like upstream, it comes before an imported static of the same name.
						final moduleValue = enumField != null ? enumField : ctx.moduleEnumAbstractValueField(name);
						moduleValue != null ? moduleValue : ctx.importedStaticField(name);
					}
				}
			case EField(object, field):
				final dotted = dottedFieldPath(object);
				final dottedParts = dotted.split(".");
				final dottedLast = dottedParts.length == 0 ? "" : dottedParts[dottedParts.length - 1];
				final alias = TypedRuntimeTypeResolver.staticsAlias(object, scope, ctx);
				final staticOwner = alias != null ? alias : dotted.length == 0
					|| scope.resolveSymbol(dottedParts[0]) != null
					|| !isUpperStartName(dottedLast) ? null : TypedRuntimeTypeResolver.resolveTypeQualifier(dotted, scope, ctx, field, pos);
				if (staticOwner != null) {
					final effectiveStatic = TyReceiverMemberLookup.forwardedStaticOwner(staticOwner, field, ctx);
					final selected = effectiveStatic == null ? null : effectiveStatic.fieldInfo(field);
					selected != null
					&& selected.getIsStatic() ? selected : null;
				} else {
					final rawReceiver = switch (object) {
						case EThis: currentThisType(ctx);
						case _: inferExprType(object, scope.copyForInference(), ctx, pos);
					};
					final owner = TyReceiverMemberLookup.owner(TyReceiverMemberLookup.forwardedReceiver(rawReceiver, field, ctx), ctx);
					owner == null ? null : ctx.instanceField(field, owner);
				}
			case ENullSafeField(object, field):
				resolveFieldDeclaration(EField(object, field), scope, ctx, pos);
			case _:
				null;
		};
	}

	/** Current callable declarations shadow implicit enum values even when overloaded. */
	static function currentMethodShadowsExpectedEnum(name:String, scope:TyFunctionEnv, ctx:TyperContext, expected:Null<TyType>):Bool {
		if (expected == null || expected.hasUnknownComponent() || TyperContext.expectedEnumOwner(ctx.getIndex(), expected) == null)
			return false;
		final current = ctx.currentClass();
		return (!scope.isStaticContext() && ctx.instanceMethodOwner(name) != null)
			|| (current != null && current.staticMethodCandidates(name).length > 0);
	}

	/** Apply only a selected enum singleton's owner arguments; ordinary static storage has no receiver. */
	static function selectedFieldType(field:TyFieldInfo, receiver:Null<TyType>, expected:Null<TyType>, ctx:TyperContext):TyType {
		// Lookup needs a complete context to disambiguate bare names. Once the
		// field is selected, even a partial application can fix some payloads.
		if (field.getIsStatic() && expected != null) {
			final owner = TyperContext.expectedEnumOwner(ctx.getIndex(), expected);
			if (owner != null && owner.fieldInfo(field.getName()) == field && isDeclaredEnumConstructor(owner, field.getName())) {
				final expectedEnum = TyperContext.expectedEnumType(ctx.getIndex(), expected);
				if (expectedEnum != null)
					return TyNominalApplication.applyType(ctx.getIndex(), owner, expectedEnum, field.getType());
			}
		}
		return TyNominalApplication.fieldType(ctx.getIndex(), field, receiver);
	}

	/**
		Refine an unannotated `= null` field from its first concrete write or typed read,
		matching Haxe 4.3.7 (`var x = null` starts as `Null<?>`).

		Instance fields on generic classes only accept evidence from the declaring class's own
		`this` / bare-name accesses so an instantiated receiver (such as `Box<Int>.item = 1`)
		cannot prematurely collapse a generic class field's type parameter.
	**/
	static function observeNullInitializedField(target:HxExpr, field:Null<TyFieldInfo>, valueType:Null<TyType>, scope:TyFunctionEnv, ctx:TyperContext,
			isReadContext:Bool):Null<TyType> {
		if (field == null || valueType == null || ctx.getIndex() == null || scope.isSpeculative() || scope.isUntypedContext() || !field.getType().isUnknown())
			return null;
		if (isReadContext && (isCoreAny(valueType.unwrapNull(), ctx.getIndex()) || TyFunctionConstraint.isFunctionConstraint(valueType)))
			return null;
		final ownParameters = openFieldOwnParameters(target, field, ctx);
		return ownParameters == null ? null : ctx.getIndex().getFieldInitializerTypes().observeNullInitialized(field, valueType, ownParameters);
	}

	/**
		Shared generic-owner check for unannotated field refinement: instance fields on generic
		classes only accept evidence from `this` / bare-name accesses inside their declaring class.
	**/
	static function openFieldOwnParameters(target:HxExpr, field:TyFieldInfo, ctx:TyperContext):Null<Array<TyTypeParameterId>> {
		if (field.getIsStatic())
			return [];
		final owner = ctx.getIndex().getByFullName(field.getOwner().getCanonicalName());
		final ownerParameters = owner == null ? [] : TyNominalApplication.parameterIds(owner);
		if (ownerParameters.length == 0)
			return [];
		final sameOwnerReceiver = ctx.currentClass() == owner && switch target {
			case EIdent(_) | EEnumValue(_): true;
			case EField(EThis, _): true;
			case _: false;
		};
		return sameOwnerReceiver ? ownerParameters : null;
	}

	/** Refine an unannotated container field such as `m = new Map()` from a selected member call or `@:arrayAccess`. */
	static function observeOpenNominalMemberCall(receiverExpr:HxExpr, provider:TyNominalInfo, signature:TyFunSig, ranked:Array<TyType>, scope:TyFunctionEnv,
			ctx:TyperContext, pos:HxPos):Null<TyType> {
		if (ctx.getIndex() == null || provider == null)
			return null;
		final field = resolveFieldDeclaration(receiverExpr, scope, ctx, pos);
		if (field == null || !ctx.getIndex().getFieldInitializerTypes().isOpenNominal(field))
			return null;
		final ownParameters = openFieldOwnParameters(receiverExpr, field, ctx);
		if (ownParameters == null)
			return null;
		final ownerParams = TyNominalApplication.parameterIds(provider);
		if (ownerParams.length == 0)
			return null;
		final bindings = new haxe.ds.StringMap<TyType>();
		final paramTypes = signature.getArgs();
		for (index in 0...ranked.length) {
			if (index >= paramTypes.length)
				break;
			if (ranked[index].isUnknown() && paramTypes[index].hasTypeParameter())
				scope.getInference().notePendingFieldInput();
			TyFieldInitializerTypes.matchOwnerTypeParameters(paramTypes[index], ranked[index], bindings);
		}
		final evidence = [for (param in ownerParams) bindings.get(param.getCanonicalKey())];
		return ctx.getIndex().getFieldInitializerTypes().observeOpenNominal(field, provider.getIdentity(), evidence, ownParameters);
	}

	/** Refine an unannotated generic-container field from a typed read context (`var m:Map<Int, String> = cache;`). */
	static function observeOpenNominalExpected(target:HxExpr, field:Null<TyFieldInfo>, expectedType:Null<TyType>, scope:TyFunctionEnv,
			ctx:TyperContext):Null<TyType> {
		if (field == null
			|| expectedType == null
			|| ctx.getIndex() == null
			|| scope.isSpeculative()
			|| scope.isUntypedContext()
			|| !ctx.getIndex().getFieldInitializerTypes().isOpenNominal(field))
			return null;
		final ownParameters = openFieldOwnParameters(target, field, ctx);
		if (ownParameters == null)
			return null;
		final unwrapped = TyAliasExpansion.revealNonNullable(expectedType);
		final identity = unwrapped.getNominalIdentity();
		if (identity == null || unwrapped.getTypeArguments().length == 0)
			return null;
		final evidence:Array<Null<TyType>> = [for (arg in unwrapped.getTypeArguments()) arg];
		return ctx.getIndex().getFieldInitializerTypes().observeOpenNominal(field, identity, evidence, ownParameters);
	}

	/** Refine an unannotated `Array<Unknown>` field from a plain indexed write (`items[0] = value`). */
	static function observeOpenNominalArrayWrite(receiverExpr:HxExpr, valueType:TyType, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Null<TyType> {
		if (ctx.getIndex() == null || scope.isSpeculative() || scope.isUntypedContext())
			return null;
		final field = resolveFieldDeclaration(receiverExpr, scope, ctx, pos);
		if (field == null || !ctx.getIndex().getFieldInitializerTypes().isOpenNominal(field))
			return null;
		final ownParameters = openFieldOwnParameters(receiverExpr, field, ctx);
		if (ownParameters == null)
			return null;
		final current = ctx.getIndex().getFieldInitializerTypes().result(field);
		final identity = current.getNominalIdentity();
		if (identity == null || identity.getCanonicalName() != "Array" || current.getTypeArguments().length != 1)
			return null;
		return ctx.getIndex().getFieldInitializerTypes().observeOpenNominal(field, identity, [valueType], ownParameters);
	}

	/** Name an undeclared extern member for write diagnostics without inventing field storage. */
	static function dynamicMemberWriteName(expression:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Null<String> {
		return switch expression {
			case EParenthesized(inner, _): dynamicMemberWriteName(inner, scope, ctx, pos);
			case EField(receiver, name):
				final type = inferExprType(receiver, scope.copyForInference(), ctx, pos);
				final owner = nominalInfoForType(ctx.getIndex(), type);
				if (owner == null
					|| ctx.instanceMethodOwner(name, owner) != null
					|| TyNominalApplication.dynamicMemberType(ctx.getIndex(), type) == null) null; else owner.getIdentity().getCanonicalName() + "." + name;
			case _: null;
		};
	}

	/** Untyped local annotations may reinterpret complete values, but still solve compatible omitted type arguments. */
	static function inferLocalInitializer(initializer:HxExpr, expected:Null<TyType>, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos,
			?writtenType:String):TyType {
		if (expected == null || !scope.isUntypedContext()) {
			final actual = inferExprType(initializer, scope, ctx, pos, expected);
			// A written local type is an authored destination: `var g:Float->Int = f` must fit.
			TyAuthoredAssignmentCheck.check(expected, actual, TyFieldAssignment.explicitlyUntyped(initializer), ctx.getFilePath(), pos, writtenType, null,
				ctx.getIndex());
			return actual;
		}
		final actual = inferExprType(initializer, scope, ctx, pos);
		// A rejected candidate leaves the initializer's original constraints intact.
		if (actual.hasUnknownComponent()
			&& scope.getInference().canReceiveContext(initializer, scope)
			&& scope.getInference().constrain([initializer], [expected], scope, ctx.getIndex()))
			return scope.getInference().expressionType(initializer, actual, scope);
		return actual;
	}

	/** Inference and typed publication share declaration-owned operand context without allocating constructor variables or selecting a call. */
	static function constructorArgumentContexts(typePath:String, written:TyType, args:Array<HxExpr>, scope:TyFunctionEnv,
			ctx:TyperContext):Array<Null<TyType>> {
		// An explicit but unresolved application is not evidence of omitted
		// arguments. Its later validation cannot authorize guessed operand context.
		if (typePath.indexOf("<") >= 0 && written.hasUnknownComponent())
			return [for (_ in args) null];
		final owner = nominalInfoForType(ctx.getIndex(), written);
		final arity = owner == null ? 0 : TyNominalApplication.parameterIds(owner).length;
		// Only genuinely omitted owner arguments are inference holes. This
		// temporary context view creates no variables and never repairs an
		// explicit application, including an empty or partial one.
		var contextOwner = TyAliasExpansion.revealNonNullable(written);
		if (written.getAliasDefinition() == null
			&& written.getNominalIdentity() != null
			&& written.getTypeArguments().length == 0
			&& arity > 0
			&& typePath.indexOf("<") < 0) {
			// Transparent aliases lose their wrapper in the normalized type.
			// Retained source declarations distinguish nominal omission from
			// an alias whose own target is missing required owner arguments.
			final declarations = ctx.resolveTypeUse(TyType.fromHintText(typePath)).getDeclarations();
			var exactNominal = false;
			var alias = false;
			for (declaration in declarations)
				switch declaration.getKind() {
					case Nominal(identity):
						if (identity.equals(written.getNominalIdentity()))
							exactNominal = true;
					case Alias(_):
						alias = true;
				}
			if (!exactNominal || alias)
				return [for (_ in args) null];
			contextOwner = TyType.nominal(written.getNominalIdentity(), [for (_ in 0...arity) TyType.unknown()]);
		}
		final contextPath = TypedConstructorPath.select(ctx.getIndex(), contextOwner);
		final candidates = contextPath == null ? [] : contextPath.getOwner().instanceMethodCandidates("new");
		final declarations = candidates.map(signature -> contextPath.getOwner().declarationForSignature(signature));
		final hasSpread = args.filter(argument -> argument.match(ECall(EIdent("__hxhx_spread"), [_]))).length > 0;
		if (hasSpread || declarations.indexOf(null) >= 0)
			return [for (_ in args) null];
		final signatures = candidates.map(signature -> scope.getInference()
			.enumSignature(contextPath.getOwner().declarationForSignature(signature),
				TyNominalApplication.signature(ctx.getIndex(), contextPath.getOwner(), contextPath.getOwnerType(), signature), ctx.getIndex()));
		final parameters = declarations.map(declaration -> declaration.getTypeParameterIds());
		final contexts = TyCallArgumentContext.shared(signatures, args.length, parameters, ctx.getIndex(), args);
		// Bare enum constructors inside fresh fields need the same agreed context in inference and replay.
		if (args.filter(TypedAnonymousLiteral.isLiteral).length > 0) {
			final records = TyCallArgumentContext.sharedAnonymous(signatures, args.length, parameters);
			for (i in 0...args.length)
				if (contexts[i] == null && TypedAnonymousLiteral.isLiteral(args[i]))
					contexts[i] = records[i];
		}
		return contexts.map(type -> type != null
			&& TypedCollectionExpectation.context(type) != null
			&& scope.getInference().isSealed() ? null : type);
	}

	/** Both new and super need the selected constructor's enum inputs before sealed body replay. */
	static function hasEnumConstructorDefault(path:TypedConstructorPath, index:TyperIndex):Bool {
		final owner = path.getOwner();
		return Lambda.exists(owner.instanceMethodCandidates("new"), candidate -> {
			final declaration = owner.declarationForSignature(candidate);
			return declaration != null
				&& candidate.getArgOptional().indexOf(true) >= 0
				&& TyEnumDefault.slots(declaration, index.getMethodBodyResults().signature(declaration).getArgs(), index, false).length > 0;
		});
	}

	/** Check the concrete arm before joining in the enclosing scope, where its equality no longer holds. */
	static function caseResult(declared:TyType, expected:TyType, actual:TyType, ctx:TyperContext, pos:HxPos):TyType {
		if (actual.isNoNormalCompletion())
			return actual;
		if (!functionValueFits(expected, actual, ctx.getIndex()))
			throw new TyperError(ctx.getFilePath(), pos, actual.getDisplay() + " should be " + expected.getDisplay());
		return declared;
	}

	/** Validate result-producing branches before their types are merged, without revisiting lexical declarations. */
	static function inferExprType(expr:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos, ?expectedResult:TyType):TyType {
		final protocolSourceType = scope.protocolSourceType(expr);
		if (protocolSourceType != null)
			return scope.getInference().expressionType(expr, protocolSourceType, scope);
		final capture:Null<TyMethodCallCapture> = expr.match(ECall(_, _)) ? {selection: null} : null;
		var result = inferExprValueType(expr, scope, ctx, pos, expectedResult, capture);
		if (result.getNominalIdentity() != null && !scope.getInference().isSealed() && result.hasUnknownComponent())
			switch expr {
				case EIdent(_) | EEnumValue(_) | EField(_, _):
					final owner = ctx.getIndex() == null ? null : ctx.getIndex().getByFullName(result.getNominalIdentity().getCanonicalName());
					if (owner != null && owner.getIsEnum()) {
						final field = resolveFieldDeclaration(expr, scope, ctx, pos, expectedResult);
						if (field != null
							&& field.getIsStatic()
							&& field.getOwner().equals(owner.getIdentity())
							&& isDeclaredEnumConstructor(owner, field.getName()))
							scope.getInference().enumSingleton(expr, field, owner, result);
					}
				default:
			}
		final classScheme = result.getClassValueScheme();
		if (classScheme != null
			&& expectedResult != null
			&& !expectedResult.hasUnknownComponent()
			&& classScheme.accepts(expectedResult)) {
			TyClassArgumentBounds.validate(expectedResult, ctx.getIndex(), ctx.getFilePath(), pos,
				(expected, supplied) -> constraintAccepts(expected, supplied, ctx.getIndex()));
			result = expectedResult;
		}
		// Unresolved calls and field values inside authored untyped syntax retain
		// contextual constraints. Known declarations keep their written types.
		if (result.isUnknown()
			&& scope.isUntypedContext()
			&& (expr.match(ECall(_, _)) || expr.match(EField(_, _)) || expr.match(ENullSafeField(_, _)))
			&& scope.getInference().sourceTerm(expr, scope) == null)
			result = scope.getInference().untypedResult(expr);
		final selfCall = capture == null || capture.selection == null ? null : capture.selection.declaration;
		if (result.isUnknown() && selfCall != null && selfCall.getSignature().getReturnType().isUnknown()) {
			if (selfCall == scope.getDeclaration())
				result = scope.getInference().selfCallResult(expr);
			else if (ctx.getIndex() != null && ctx.getIndex().getMethodBodyResults().isActiveOpen(selfCall))
				result = scope.getInference().activeMethodCallResult(expr, selfCall);
		}
		if (result.hasUnknownComponent()
			&& selfCall != null
			&& (ctx.isSettledOpenFunctionReturn(selfCall)
				|| (ctx.getIndex() != null && ctx.getIndex().getMethodBodyResults().isSettledOpenFunction(selfCall))))
			result = scope.getInference().openFunctionValue(expr, result);
		// Field requirements belong to the receiver's inference variable, including
		// reads through aliases. Resolve that shared fact before applying context.
		result = scope.getInference().expressionType(expr, result, scope);
		// A case specializes lexical values. The class receiver, including an
		// unqualified field read, keeps its declared parameters in Haxe 4.3.7.
		if (scope.hasCaseEquations())
			switch expr {
				case EIdent(name) | EEnumValue(name) if (scope.resolveSymbol(name) != null):
					result = scope.caseType(result);
				case _:
			}
		var selectedGenericResult = false;
		// A concrete result does not prove that a selected generic call's input
		// parameters are solved. Inspect the whole selected callable before seal.
		switch expr {
			case ECall(callee, arguments):
				final selection = capture.selection;
				final declaration = selection == null ? null : selection.declaration;
				if (declaration != null && result.hasOpenMethodParameter())
					result = scope.getInference().enumDefaultResult(expr, declaration, result);
				if (declaration != null)
					switch callee {
						case EField(receiver, _) | ENullSafeField(receiver, _):
							scope.getInference().recordReceiverResult(expr, receiver, declaration, scope, ctx.getIndex());
							result = scope.getInference().expressionType(expr, result, scope);
						case _:
					}
				if (declaration != null && selection.receiverArguments != null)
					scope.getInference().recordReceiverCall(expr, declaration, selection.receiverArguments);
				// An omitted result annotation belongs to body inference. Once body inference
				// refines that result to a type mentioning a method type parameter (e.g.
				// `Lambda.filter<A>` -> `Array<A>`), instantiate it through `inferDirectCall`
				// just like a written generic return type. Even a concrete result needs that
				// path when the operands share an open enum payload through a generic slot.
				final declaredReturn = declaration == null ? TyType.unknown() : declaration.getSignature().getReturnType();
				final refinedGenericReturn = declaration == null
					|| declaration.getTypeParameterIds().length == 0 ? TyType.unknown() : ctx.refinedMethodReturnType(declaration, declaredReturn);
				final refinedMentionsMethodParam = !refinedGenericReturn.isUnknown()
					&& declaration != null
					&& TyTypeSubstitution.parameterIdentities(refinedGenericReturn)
						.filter(id -> declaration.getTypeParameterIds().filter(owned -> owned.equals(id)).length > 0)
						.length > 0;
				final openEnumOperand = declaredReturn.isUnknown()
					&& !refinedGenericReturn.hasUnknownComponent()
					&& selection.actual != null
					&& Lambda.exists(selection.actual, type -> TyEnumDefault.containsOpen(type, ctx.getIndex()));
				final usesRefinedGenericReturn = (refinedMentionsMethodParam || openEnumOperand)
					&& (!scope.getInference().isSealed() || scope.getInference().directCallType(expr, declaration) != null);
				final generic = declaration != null && declaration.getTypeParameterIds().length > 0;
				selectedGenericResult = generic && (!declaredReturn.isUnknown() || usesRefinedGenericReturn);
				// Only a selected call checks basic null inputs, even when its result is inferred.
				final checkNull = generic && !scope.isUntypedContext() && TyBasicNullArgument.isStaticTarget(ctx);
				if (selectedGenericResult || checkNull) {
					if (selection.order == null)
						throw new TyperError(ctx.getFilePath(), pos, "generic call requires a complete selected argument mapping");
					// An enum constructor selected through its expected enum type already has its
					// binders applied (expectedEnumApplication). Inference records that exact
					// callable, so a replay without the context reads the same result. A sealed
					// replay that has the context when inference had none keeps the ordinary path.
					final contextualEnum = declaration.getIsEnumConstructor() ? expectedEnumOf(declaration.getOwner().getCanonicalName(), expectedResult,
						ctx.getIndex()) : null;
					final expectedEnum = contextualEnum != null
						&& (!scope.getInference().isSealed()
							|| scope.getInference().directCallType(expr, declaration) != null) ? contextualEnum : null;
					// Selection already applied the instance receiver. Inferring it again here
					// would append its callback locals after the outer arguments. Only ordinary
					// static calls need a fresh signature for body-inferred return types.
					final signature = declaration.getIsStatic()
						&& expectedEnum == null ? appliedCallSignature(declaration, callee, scope, ctx, pos) : selection.signature;
					if (signature == null)
						throw "selected generic call lost its applied signature";
					final actual = selection.actual;
					if (actual == null || actual.length != arguments.length)
						throw "selected generic call lost its typed source operands";
					final ranked = selection.order.rankedTypes(actual);
					final contexts = TyMethodGenericBinding.specializeParameters(declaration, signature, ranked, ctx.getIndex());
					if (checkNull)
						TyBasicNullArgument.check(contexts, signature.getArgOptional(), ranked, ctx, pos);
					if (selectedGenericResult
						&& (expectedEnum != null
							|| result.hasUnknownComponent()
							|| contexts.filter(type -> type.hasUnknownComponent()).length > 0)) {
						result = scope.getInference().inferDirectCall({
							expression: expr,
							declaration: declaration,
							callable: TyMethodGenericBinding.inferenceCallable(declaration, signature, ranked, ctx.getIndex()),
							signature: signature,
							order: selection.order,
							arguments: arguments,
							actual: actual,
							environment: scope,
							index: ctx.getIndex(),
							accepts: (expected, supplied) -> overloadArgScore(expected, supplied, [], ctx.getIndex()) >= 0
						});
						if (expectedResult != null && !scope.getInference().constrain([expr], [expectedResult], scope, ctx.getIndex()))
							throw new TyperError(ctx.getFilePath(), pos, "generic call conflicts with its expected type");
						result = scope.getInference().expressionType(expr, result, scope);
					}
				}
				var callTarget = callee;
				while (true)
					switch callTarget {
						case EParenthesized(inner, _) | EPrivateAccess(inner, _): callTarget = inner;
						case _: break;
					}
				if (callTarget.match(ENullSafeField(_, _)) && !result.isNullable())
					result = TyType.nullable(result);
			case _:
		}
		if (result.isFunction()) {
			final staticMethod = resolveStaticMethodValue(expr, scope, ctx);
			final method = staticMethod == null ? resolveInstanceMethodValue(expr, scope, ctx, pos) : staticMethod;
			if (method != null) {
				var unwrappedExpr = expr;
				while (true)
					switch unwrappedExpr {
						case EParenthesized(inner, _) | EPrivateAccess(inner, _):
							unwrappedExpr = inner;
						case _:
							break;
					}
				final receiverExpr = staticMethod != null ? null : switch unwrappedExpr {
					case EField(receiver, _): receiver;
					case _: null;
				};
				final receiverOwner = receiverExpr == null
					|| ctx.getIndex() == null ? null : ctx.getIndex().getByFullName(method.getOwner().getCanonicalName());
				final capturedReceiver = receiverExpr != null
					&& receiverOwner != null
					&& (result.hasUnknownComponent() || method.getTypeParameterIds().length > 0)
					&& scope.getInference()
						.sourceTerm(receiverExpr, scope) != null ? scope.getInference()
						.captureReceiverMethod(unwrappedExpr, receiverExpr, receiverOwner, method, scope, ctx.getIndex()) : null;
				if (capturedReceiver != null) {
					result = capturedReceiver;
					if (expectedResult != null
						&& !scope.getInference().constrain([unwrappedExpr], [expectedResult], scope, ctx.getIndex()))
						throw new TyperError(ctx.getFilePath(), pos, "callback conflicts with its expected type");
					result = scope.getInference().expressionType(unwrappedExpr, result, scope);
				} else if (method.getTypeParameterIds().length > 0 || result.hasOpenMethodParameter()) {
					result = scope.getInference()
						.captureMethod(unwrappedExpr, result, method.getTypeParameterIds(), method.getSignature(), false, method, ctx.getIndex());
					if (expectedResult != null
						&& !scope.getInference().constrain([unwrappedExpr], [expectedResult], scope, ctx.getIndex()))
						throw new TyperError(ctx.getFilePath(), pos, "generic callback conflicts with its expected type");
					result = scope.getInference().expressionType(unwrappedExpr, result, scope);
				}
			}
		}
		// A local or alias keeps its initializer's inference term. Written return
		// and local annotations constrain that same term without allocating again
		// or replaying the initializer. Complete values still use ordinary checks.
		if (expectedResult != null
			&& (result.hasUnknownComponent()
				|| scope.getInference().openCallbackInputs(expr, result, scope) != null
				|| scope.getInference().isOpenStructuralVariable(expr, result, scope))
			&& scope.getInference().canReceiveContext(expr, scope)) {
			ensurePrimitiveProviders(expectedResult, ctx);
			if (!scope.getInference().constrain([expr], [expectedResult], scope, ctx.getIndex()))
				throw new TyperError(ctx.getFilePath(), pos, "generic value conflicts with its expected type");
			result = scope.getInference().expressionType(expr, result, scope);
		}
		if (expectedResult != null
			&& !expectedResult.hasUnknownComponent()
			&& !result.hasUnknownComponent()
			&& (selectedGenericResult
				|| (scope.hasCaseEquations()
					&& (expectedResult.hasTypeParameter() || result.hasTypeParameter())
					&& !result.isNoNormalCompletion())
				|| scope.getInference().canReceiveContext(expr, scope)
				|| (capture != null
					&& result.hasTypeParameter()
					&& TyEnumValueCompatibility.isConcreteEnum(ctx.getIndex(), result.unwrapNull())))
			&& !functionValueFits(expectedResult, result, ctx.getIndex()))
			throw new TyperError(ctx.getFilePath(), pos, "inferred value "
				+ result.getDisplay()
				+ " is not compatible with "
				+ expectedResult.getDisplay());
		if (expectedResult != null
			&& expectedResult.unwrapNull().isAnonymous()
			&& result.unwrapNull().getNominalIdentity() != null
			&& !result.hasUnknownComponent()) {
			final validation = new TyInferenceSolver("structural-assignment");
			// A declared `to` type keeps the storage, so it may supply the structure:
			// `Foo<Array<Int>>` declared `to T` is an `Iterable<Int>` (haxe_ocaml-uyvpx).
			final throughDeclaredCast = TyAbstractConversionViews.declaredOutputs(ctx.getIndex(), result.unwrapNull())
				.filter(view -> TyStructuralConstraint.constrain(ctx.getIndex(), new TyInferenceSolver("structural-assignment"),
					TyInferenceSolver.fromType(view), expectedResult.unwrapNull()))
				.length > 0;
			final staticClassOwner = staticClassValueOwner(expr, scope, ctx);
			final throughStaticClass = staticClassOwner != null
				&& TyStructuralConstraint.staticClassSatisfies(ctx.getIndex(), staticClassOwner, expectedResult.unwrapNull());
			if (!TyStructuralConstraint.constrain(ctx.getIndex(), validation, TyInferenceSolver.fromType(result.unwrapNull()), expectedResult.unwrapNull())
				&& !throughDeclaredCast
				&& !throughStaticClass
				&& TyAbstractMethodConversion.select(ctx.getIndex(), expectedResult, result) == null)
				throw new TyperError(ctx.getFilePath(), pos, "class value does not satisfy its structural type");
		}
		if (expectedResult != null)
			if (!scope.isUntypedContext()
				&& !TyFieldAssignment.explicitlyUntyped(expr)
				&& (expectedResult.getClassValueScheme() != null
					|| TyMethodGenericBinding.sameTypeConstructor(TyAliasExpansion.revealNonNullable(expectedResult),
						TyAliasExpansion.revealNonNullable(result)))
				&& TyAssignmentCompatibility.classify(expectedResult, result, Unchecked) == Incompatible
				&& !TyStructuralConstraint.assignsNominalArguments(ctx.getIndex(), expectedResult, result)
				&& !TyValueCompatibility.convertsApplied(ctx.getIndex(), expectedResult, result))
				throw new TyperError(ctx.getFilePath(), pos, "value " + result.getDisplay() + " is not compatible with " + expectedResult.getDisplay());
		if (expectedResult != null)
			TyLambdaResultContract.check(result, expectedResult, ctx.getFilePath(), pos, isStrict());
		return result;
	}

	/**
		Whether a value of type `actual` can enter `expected`. Function values are
		compared by Haxe's variance: each expected argument must fit the supplied
		function's argument (`(Animal)->Void` can serve as `(Dog)->Void`), and the
		supplied result must fit the expected result unless that result is Void.
		Other values use the ordinary overload score.
	 */
	static function functionValueFits(expected:TyType, actual:TyType, index:TyperIndex):Bool
		return functionValueWalk(expected, actual, index, 0, new haxe.ds.StringMap<Int>());

	/**
		One step of `functionValueFits`. `visited` holds each (expected, actual) pair
		already entered and the shallowest depth it was entered at, so recursive
		function typedefs are walked at most once per pair and depth. A pair seen again
		at the same or a greater depth fits, because that visit had at least as much
		depth left and a mismatch would already have ended the walk. A pair seen nearer
		the top is compared again, since the earlier visit may have stopped at the
		limit. The limit hands growing generic typedefs to the ordinary score.
	 */
	static function functionValueWalk(expected:TyType, actual:TyType, index:TyperIndex, depth:Int, visited:haxe.ds.StringMap<Int>):Bool {
		if (depth > 16 || !expected.isFunction() || !actual.isFunction() || expected.isNullable() || actual.isNullable())
			return overloadArgScore(expected, actual, [], index) >= 0;
		final expectedKey = expected.getSemanticKey();
		final actualKey = actual.getSemanticKey();
		if (expectedKey == actualKey)
			return true;
		final pair = expectedKey + "\n" + actualKey;
		final enteredAt = visited.get(pair);
		if (enteredAt != null && enteredAt <= depth)
			return true;
		visited.set(pair, depth);
		final wanted = expected.getFunctionParameters();
		final supplied = actual.getFunctionParameters();
		if (wanted.length != supplied.length)
			return false;
		for (position in 0...wanted.length) {
			if (wanted[position].isRest || supplied[position].isRest)
				return overloadArgScore(expected, actual, [], index) >= 0;
			if (wanted[position].isOptional && !supplied[position].isOptional)
				return false;
			if (!functionValueWalk(supplied[position].type, wanted[position].type, index, depth + 1, visited))
				return false;
		}
		final wantedResult = expected.getFunctionReturn();
		final suppliedResult = actual.getFunctionReturn();
		return wantedResult == null
			|| suppliedResult == null
			|| wantedResult.isVoid()
			|| functionValueWalk(wantedResult, suppliedResult, index, depth + 1, visited);
	}

	/**
		The declared return type as written, for diagnostics that name it like upstream
		(`String should be R`), or null when this scope's written return type is not
		the type being checked (a lambda body, or no written return type).
	 */
	static function writtenReturnDisplay(expected:TyType, scope:TyFunctionEnv, ctx:TyperContext):Null<String> {
		final written = scope.writtenReturnTypeHint();
		if (written == null || StringTools.trim(written).length == 0)
			return null;
		try {
			final resolved = typeFromHintInContext(written, ctx, scope);
			return resolved != null
				&& TyAliasExpansion.reveal(resolved).getSemanticKey() == TyAliasExpansion.reveal(expected).getSemanticKey() ? written : null;
		} catch (_:Dynamic) {
			// The name is only for the message; an unresolvable hint keeps the checked type's name.
			return null;
		}
	}

	/** Retain an ephemeral selection from this traversal; this is not a cache or another overload query. */
	static function selectedCallType(selection:TyMethodCallResolution, capture:Null<TyMethodCallCapture>):TyType {
		if (capture != null)
			capture.selection = selection;
		return selection.type;
	}

	/**
		The ordinary syntax of a quotation node, lowered once per node (`TyperContext.loweredQuotation`)
		so inference and typed-body replay share it; `$v{}` payloads are typed in `scope`.
	**/
	static function lowerMacroQuotation(quote:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):HxExpr {
		return ctx.loweredQuotation(quote, () -> {
			// `isMacroModule()` is also true for `haxe.macro.*` in ordinary target compiles so
			// `Position` keeps its macro typedef; `!omitsMacroBodies()` ensures an actual macro
			// compilation (such as a project-macro plugin build) before admitting plugin-only
			// `$v{}` support helpers.
			final inMacroContext = ctx.isMacroModule() && !ctx.omitsMacroBodies();
			final lowered = try {
				switch quote {
					case EMacroExpr(inner, wrappers) if (inMacroContext && ctx.usesRuntimeReification()):
						// Inferred helpers use the same conversion as executable method bodies.
						final positions = new MacroSyntaxPositions(ctx.getFilePath());
						final at = MacroSyntaxPositions.isKnown(pos) ? positions.export(pos) : {file: ctx.getFilePath(), min: 0, max: 0};
						new MacroReificationLowering.RuntimeQuotation(positions, at).lower(inner, wrappers);
					case EMacroExpr(inner, wrappers):
						// A splice probe only selects the lowering. Its locals belong to the
						// later traversal of the generated expression, exactly once.
						MacroReificationLowering.lowerExpression(inner, wrappers, ctx.getFilePath(), pos,
							payload -> inferExprType(payload, scope.copyForInference(), ctx, pos), inMacroContext, ctx.hasLoader());
					case EMacroType(typeText):
						MacroReificationLowering.lowerType(typeText, ctx.getFilePath(), pos, ctx.hasLoader());
					case _:
						throw "macro reification: not a quotation";
				}
			} catch (message:String) {
				throw new TyperError(ctx.getFilePath(), pos, message);
			};
			if (ctx.hasLoader())
				requireRootedOwners(lowered, ctx, pos);
			// Upstream Haxe 4.3.7 reifies `macro class` / `macro interface` as an anonymous
			// record checked against `haxe.macro.Expr.TypeDefinition`. Applying that check-type
			// here (once `haxe.macro.Expr` is available) gives empty `pack`/`meta`/`params`
			// arrays and `null` optional fields their `TypeDefinition`/`Field` storage types
			// during both inference and typed-body replay.
			final isClassQuotation = switch quote {
				case EMacroExpr(_, wrappers): wrappers != null && wrappers.indexOf("class") >= 0;
				case _: false;
			};
			final typeDefinition = isClassQuotation
				&& !lowered.match(ECheckType(_, "haxe.macro.Expr.TypeDefinition"))
				&& ctx.hasLoader() ? typeFromHintInContext("haxe.macro.Expr.TypeDefinition", ctx, scope, pos) : null;
			typeDefinition != null
			&& !typeDefinition.isUnknown() ? ECheckType(lowered, "haxe.macro.Expr.TypeDefinition") : lowered;
		});
	}

	/**
		Every type a lowered quotation names through a rooted path (`HxRootedPath`) must resolve.

		An unresolved rooted path would otherwise stay a plain name in the typed body and reach a
		backend with its `::` prefix. Each owner (`haxe.macro.Expr.ExprDef`, `Std`,
		`hxhxmacrohost.MacroReificationValues`) is resolved once per quotation.
	**/
	static function requireRootedOwners(lowered:HxExpr, ctx:TyperContext, pos:HxPos):Void {
		// In `::haxe.macro.Expr.ExprDef.EConst` the owner is `::haxe.macro.Expr.ExprDef`: the receiver
		// of a field whose own access is not the receiver of another field.
		final receivers = new Array<String>();
		final inner = new Array<String>();
		TypedBackendSourceWalk.expression(lowered, node -> switch node {
			case EField(owner, _):
				final path = dottedFieldPath(owner);
				if (HxRootedPath.isRooted(path) && receivers.indexOf(path) < 0)
					receivers.push(path);
				switch owner {
					case EField(receiver, _):
						final prefix = dottedFieldPath(receiver);
						if (HxRootedPath.isRooted(prefix) && inner.indexOf(prefix) < 0) inner.push(prefix);
					case _:
				}
			case _:
		});
		for (owner in receivers)
			if (inner.indexOf(owner) < 0 && ctx.resolveType(owner) == null) {
				final name = HxRootedPath.unrooted(owner);
				throw new TyperError(ctx.getFilePath(), pos,
					StringTools.startsWith(name,
						"hxhxmacrohost.") ? "macro reification: the support module " + name +
						" is not on the classpath (a project-macro plugin build adds it)" : "macro reification: the lowered quotation needs `" + name +
						"`, which is not on the classpath");
			}
	}

	/**
		Constrain an open conditional branch to the other branch's complete type, as upstream
		Haxe 4.3.7 joins branches (`unify_min`). A null, Dynamic, Void or non-completing other
		branch fixes no type, and an incompatible pair keeps its ordinary join. Returns whether
		the open branch now has that type.
	**/
	static function joinOpenConditionalBranch(open:HxExpr, openType:TyType, other:TyType, scope:TyFunctionEnv, ctx:TyperContext):Bool {
		if (openType == null || other == null)
			return false;
		if (open.match(EAnon(_, _)))
			return scope.getInference().joinLiteralBranch(open, openType, other, scope);
		// Resolve only plain names here. Block results retain their own terms before scope exit.
		if (!open.match(EIdent(_)))
			return false;
		final isOpenBranch = openType.isUnknown() || scope.getInference().isOpenStructuralVariable(open, openType, scope);
		if (!isOpenBranch || other.hasUnknownComponent() || other.isDynamic() || other.isNullLiteral() || other.isNoNormalCompletion() || other.isVoid())
			return false;
		return scope.getInference().constrain([open], [other], scope, ctx.getIndex());
	}

	/**
		The `@:resolve` / `@:op(a.b)` call that reads `field` on a value of an abstract type, when
		`field` is no member: Haxe 4.3.7 reads `table.width` as `table.resolve("width")` for an
		instance reader, or `Table.resolve(table, "width")` for a static reader. Null otherwise.
	**/
	static function abstractFieldReader(receiver:HxExpr, receiverType:TyType, field:String, ctx:TyperContext):Null<HxExpr> {
		final owner = receiverType == null ? null : TyReceiverMemberLookup.owner(receiverType, ctx);
		if (!Std.isOfType(owner, TyAbstractInfo))
			return null;
		final abstractInfo:TyAbstractInfo = cast owner;
		final reader = abstractInfo.getFieldReader();
		if (reader == null || reader.getSignature().getName() == field)
			return null;
		final effectiveReceiver = TyReceiverMemberLookup.forwardedReceiver(receiverType, field, ctx);
		final effectiveOwner = TyReceiverMemberLookup.owner(effectiveReceiver, ctx);
		if (effectiveOwner != null && declaredMemberReadType(effectiveOwner, field, false, ctx, effectiveReceiver) != null)
			return null;
		if (TyStructuralFieldRead.resolve(TyReceiverMemberLookup.structuralView(receiverType, field, ctx), field) != null)
			return null;
		if (TyNominalApplication.dynamicMemberType(ctx.getIndex(), effectiveReceiver) != null)
			return null;
		final methodName = reader.getSignature().getName();
		if (reader.getSignature().getIsStatic()) {
			final ownerPath = HxRootedPath.expression(abstractInfo.getFullName(), false);
			return ECall(EField(ownerPath, methodName), [receiver, EString(field)]);
		}
		return ECall(EField(receiver, methodName), [EString(field)]);
	}

	/**
		The switch that `subject.match(pattern)` stands for when `subject` is an enum value
		(`TyEnumMatch`), or null for an ordinary call. The subject is typed in a copied environment,
		so inference sees it once, as the switch's scrutinee.
	**/
	static function enumMatchSwitch(expr:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Null<HxExpr> {
		// The field name and argument count are compared in the body, not matched as literals
		// (haxe_ocaml-yuymr: the OCaml backend generator loses such payload bindings in the self-compile).
		switch expr {
			case ECall(EField(subject, field), arguments):
				if (field != "match" || arguments.length != 1 || HxMatchPattern.fromExpr(arguments[0]) == null)
					return null;
				return TyEnumMatch.switchFor(subject, arguments[0], inferExprType(subject, scope.copyForInference(), ctx, pos), ctx, pos);
			case _:
				return null;
		}
	}

	/**
		Reuse a recorded abstract operator call or lower a function bind.

		Rewrites are recorded per exact call occurrence on `TyFunctionInference` before sealing;
		during sealed typed-body replay, only already-recorded rewrites are returned so replay never
		re-infers or allocates fresh syntax nodes. Field-name matching stays in the case body to
		preserve OCaml self-compile payload bindings (`haxe_ocaml-yuymr`).
	**/
	static function callRewrite(expr:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Null<HxExpr> {
		final inference = scope.getInference();
		final existing = inference.findLoweredCall(expr);
		if (existing != null || inference.isSealed())
			return existing;
		switch expr {
			case ECall(EField(callee, field), arguments):
				if (field != "bind")
					return null;
				if (isSuperMethodCallee(callee))
					throw new TyperError(ctx.getFilePath(), pos, "Cannot create closure on super method");
				final calleeType = inferExprType(callee, scope.copyForInference(), ctx, pos);
				final revealed = calleeType == null ? null : TyAliasExpansion.revealNonNullable(calleeType);
				if (revealed == null || !revealed.isFunction())
					return null;
				final classified = classifyBindCallee(callee, scope, ctx, pos);
				final lowered = TyFunctionBind.rewrite(classified, arguments, revealed, pos, inference.nextBindOrdinal(),
					(argument, parameter) -> checkBindArgument(argument, parameter, scope, ctx, pos), () -> {
						throw new TyperError(ctx.getFilePath(), pos, "Too many callback arguments");
					});
				return lowered == null ? null : inference.recordLoweredCall(expr, lowered);
			case _:
				return null;
		}
	}

	/**
		Classify a `.bind(...)` callee so immutable direct callables avoid method-value closures,
		explicit instance receivers evaluate once before bound arguments, and `dynamic` methods or
		arbitrary function values bind their callee expression into a local.

		Function literals (`ELambda`/`ESourceFunction`) stay in `ValueCallee` so the closure is
		allocated once at bind time and open bind parameters receive constraints through the
		function-value call path rather than the immediately-invoked lambda shortcut.
	**/
	static function classifyBindCallee(callee:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):TyFunctionBind.TyFunctionBindCallee {
		var unwrapped = callee;
		while (true)
			switch unwrapped {
				case EParenthesized(inner, _):
					unwrapped = inner;
				case _:
					break;
			}
		final staticMethod = resolveStaticMethodValue(unwrapped, scope, ctx);
		if (staticMethod != null && !staticMethod.getIsDynamic())
			return TyFunctionBind.TyFunctionBindCallee.DirectCallee(unwrapped);
		final instanceMethod = resolveInstanceMethodValue(unwrapped, scope, ctx, pos);
		if (instanceMethod != null && !isDynamicMethodInHierarchy(instanceMethod, ctx)) {
			return switch unwrapped {
				case EIdent(_) | EEnumValue(_):
					TyFunctionBind.TyFunctionBindCallee.DirectCallee(unwrapped);
				case EField(receiver, field):
					isDirectReceiver(receiver) ? TyFunctionBind.TyFunctionBindCallee.DirectCallee(unwrapped) : TyFunctionBind.TyFunctionBindCallee.InstanceReceiver(receiver,
						field);
				case _:
					TyFunctionBind.TyFunctionBindCallee.ValueCallee(callee);
			};
		}
		switch unwrapped {
			case EIdent(name):
				final symbol = scope.resolveSymbol(name);
				if (symbol != null && symbol.getKind() == NamedFunction)
					return TyFunctionBind.TyFunctionBindCallee.DirectCallee(unwrapped);
			case _:
		}
		return TyFunctionBind.TyFunctionBindCallee.ValueCallee(callee);
	}

	/**
		Whether `declaration` or an overridden ancestor method in its class hierarchy is `dynamic`.
		In Haxe, overriding a `dynamic` method without repeating `dynamic` keeps the slot
		reassignable per instance, so `.bind(...)` must still bind the callee value at bind time.
	**/
	static function isDynamicMethodInHierarchy(declaration:TyDeclarationInfo, ctx:TyperContext):Bool {
		if (declaration == null)
			return false;
		if (declaration.getIsDynamic())
			return true;
		if (declaration.getIsStatic() || ctx == null || ctx.getIndex() == null)
			return false;
		final index = ctx.getIndex();
		final methodName = declaration.getSignature().getName();
		final seen = new haxe.ds.StringMap<Bool>();
		var current = index.getByFullName(declaration.getOwner().getCanonicalName());
		while (current != null && Std.isOfType(current, TyClassInfo)) {
			final cls:TyClassInfo = cast current;
			final fullName = cls.getFullName();
			if (seen.exists(fullName))
				break;
			seen.set(fullName, true);
			final superType = cls.getSuperType();
			final superIdentity = superType == null ? null : TyAliasExpansion.revealNonNullable(superType).getNominalIdentity();
			if (superIdentity == null)
				break;
			final parent = index.getByFullName(superIdentity.getCanonicalName());
			if (parent == null)
				break;
			for (candidate in parent.instanceMethodCandidates(methodName)) {
				final parentDecl = parent.declarationForSignature(candidate);
				if (parentDecl != null && parentDecl.getIsDynamic())
					return true;
			}
			current = parent;
		}
		return false;
	}

	/** Whether `callee` is `super.method`, which Haxe 4.3.7 rejects as a closure/bind target. */
	static function isSuperMethodCallee(callee:HxExpr):Bool {
		var current = callee;
		while (true)
			switch current {
				case EParenthesized(inner, _):
					current = inner;
				case EField(receiver, _):
					var base = receiver;
					while (true)
						switch base {
							case EParenthesized(inner, _):
								base = inner;
							case ESuper:
								return true;
							case _:
								return false;
						}
				case _:
					return false;
			}
	}

	/** Receivers (`this` and `super`) that cannot be bound into a synthetic temporary local. */
	static function isDirectReceiver(expression:HxExpr):Bool {
		var current = expression;
		while (true)
			switch current {
				case EParenthesized(inner, _):
					current = inner;
				case EThis | ESuper:
					return true;
				case _:
					return false;
			}
	}

	/**
		Inspect one bound argument before lowering `f.bind(...)`:
		- Returns `true` when the argument reaches `parameter.type` only through an abstract
		  `@:from`/`@:to` conversion method so `TyFunctionBind` declines and keeps the older path
		  (`issues/Issue5783`).
		- Throws `TyperError("<actual> should be <expected>")` when the argument is provably
		  incompatible with `parameter.type`, matching upstream's bind-site diagnostic even when
		  `DirectCallee`/`InstanceReceiver` lowers the inner call to a direct method invocation.
	**/
	static function checkBindArgument(argument:HxExpr, parameter:TyFunctionParameter, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Bool {
		switch argument {
			case ESourceFunction(_, _, _, _) | ELambda(_, _, _):
				return false;
			case _:
		}
		final target = parameter.type.unwrapNull();
		if (target.hasUnknownComponent() || target.hasTypeParameter() || target.isDynamic())
			return false;
		final actual = inferExprType(argument, scope.copyForInference(), ctx, pos);
		if (actual == null || actual.hasUnknownComponent() || actual.isDynamic() || actual.isNullLiteral())
			return false;
		final compatibility = TyAssignmentCompatibility.classify(parameter.type, actual, Unchecked);
		if (compatibility == Compatible)
			return false;
		if (TyAbstractMethodConversion.select(ctx.getIndex(), target, actual.unwrapNull()) != null)
			return true;
		if (compatibility == Incompatible
			&& !scope.isUntypedContext()
			&& !TyFieldAssignment.explicitlyUntyped(argument)
			&& overloadArgScore(parameter.type, actual, [], ctx.getIndex()) < 0)
			throw new TyperError(ctx.getFilePath(), pos, actual.getCanonicalDisplay() + " should be " + parameter.type.getCanonicalDisplay());
		return false;
	}

	static function inferFieldReadType(expr:HxExpr, obj:HxExpr, _field:String, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos,
			expectedResult:Null<TyType>):TyType {
		// Add an open input's field requirement before strict lookup examines
		// its current structural snapshot. Written records cannot grow here.
		scope.getInference().sourceTerm(expr, scope);
		// Stage 3 bring-up: type a tiny set of `Math` constants used in upstream unit tests.
		switch ({
			obj:obj, field:_field
		}) {
			case {obj: EIdent("Math"), field: "NaN" | "POSITIVE_INFINITY" | "NEGATIVE_INFINITY" | "PI"}:
				return TyType.fromHintText("Float");
			case _:
		}

		// A local or field that names a class or enum can read its static members.
		final staticsAlias = TypedRuntimeTypeResolver.staticsAlias(obj, scope, ctx);
		if (staticsAlias != null) {
			inferExprType(obj, scope, ctx, pos);
			final effectiveAlias = TyReceiverMemberLookup.forwardedStaticOwner(staticsAlias, _field, ctx);
			var memberType = declaredMemberReadType(effectiveAlias, _field, true, ctx);
			if (memberType != null && memberType.isUnknown() && expectedResult != null) {
				final field = effectiveAlias == null ? null : effectiveAlias.fieldInfo(_field);
				final refined = field != null
					&& field.getIsStatic() ? observeNullInitializedField(expr, field, expectedResult, scope, ctx, true) : null;
				if (refined != null)
					memberType = refined;
				else if (expectedResult.unwrapNull().isDynamic()
					&& field != null
					&& field.getIsStatic()
					&& ctx.getIndex() != null
					&& ctx.getIndex().getFieldInitializerTypes().isNullInitialized(field))
					memberType = expectedResult;
			} else if (memberType != null && memberType.hasUnknownComponent() && expectedResult != null) {
				final field = effectiveAlias == null ? null : effectiveAlias.fieldInfo(_field);
				final refined = field != null
					&& field.getIsStatic() ? observeOpenNominalExpected(expr, field, expectedResult, scope, ctx) : null;
				if (refined != null)
					memberType = refined;
			}
			if (memberType != null)
				return memberType;
		}
		final dotted = dottedFieldPath(obj);
		if (dotted.length > 0) {
			final parts = dotted.split(".");
			final last = parts.length == 0 ? "" : parts[parts.length - 1];
			if (scope.resolveSymbol(parts[0]) == null && isUpperStartName(last)) {
				final rawStatic = TypedRuntimeTypeResolver.resolveTypeQualifier(dotted, scope, ctx, _field, pos);
				final c = TyReceiverMemberLookup.forwardedStaticOwner(rawStatic, _field, ctx);
				if (c != null) {
					final field = c.fieldInfo(_field);
					if (field != null && field.getIsStatic() && ctx.expectedEnumConstructorField(_field, expectedResult) == field)
						return selectedFieldType(field, null, expectedResult, ctx);
					var memberType = declaredMemberReadType(c, _field, true, ctx);
					if (memberType != null && memberType.isUnknown() && expectedResult != null && field != null && field.getIsStatic()) {
						final refined = observeNullInitializedField(expr, field, expectedResult, scope, ctx, true);
						if (refined != null)
							memberType = refined;
						else if (expectedResult.unwrapNull().isDynamic()
							&& ctx.getIndex() != null
							&& ctx.getIndex().getFieldInitializerTypes().isNullInitialized(field))
							memberType = expectedResult;
					} else if (memberType != null && memberType.hasUnknownComponent() && expectedResult != null && field != null && field.getIsStatic()) {
						final refined = observeOpenNominalExpected(expr, field, expectedResult, scope, ctx);
						if (refined != null)
							memberType = refined;
					}
					if (memberType != null)
						return memberType;
					// Bring-up default: static fields without hints are treated as dynamic.
					return TyType.fromHintText("Dynamic");
				}
			}
		}
		TyUndeclaredName.requireStaticReceiver(obj, scope, ctx, pos, resolvesValueName);
		final objTy = inferExprType(obj, scope, ctx, pos);
		final nativeString = TyNekoNativeStringRead.resolve(objTy, _field, ctx);
		if (nativeString != null)
			return nativeString;
		final structuralField = TyStructuralFieldRead.resolve(TyReceiverMemberLookup.structuralView(objTy, _field, ctx), _field);
		if (structuralField != null)
			return structuralField;
		if (!scope.isUntypedContext()
			&& TyAliasExpansion.revealNonNullable(objTy).isAnonymous()
			&& !scope.getInference().isOpenStructuralVariable(obj, objTy, scope))
			throw new TyperError(ctx.getFilePath(), pos, "Unknown field " + _field + " on " + objTy.getDisplay());
		if (_field == "code" && objTy.getSemanticKey() == "primitive:String")
			throw new TyperError(ctx.getFilePath(), pos, "String has no field code");
		final effectiveObjTy = TyReceiverMemberLookup.forwardedReceiver(objTy, _field, ctx);
		final c = TyReceiverMemberLookup.owner(effectiveObjTy, ctx);
		final readerCall = abstractFieldReader(obj, objTy, _field, ctx);
		if (readerCall != null)
			return inferExprType(readerCall, scope, ctx, pos, expectedResult);
		if (c != null) {
			var memberType = declaredMemberReadType(c, _field, false, ctx, effectiveObjTy);
			if (memberType != null && memberType.isUnknown() && expectedResult != null) {
				final inheritedField = ctx.instanceField(_field, c);
				final field = inheritedField == null ? c.fieldInfo(_field) : inheritedField;
				final refined = field != null
					&& !field.getIsStatic() ? observeNullInitializedField(expr, field, expectedResult, scope, ctx, true) : null;
				if (refined != null)
					memberType = refined;
				else if (expectedResult.unwrapNull().isDynamic()
					&& field != null
					&& !field.getIsStatic()
					&& ctx.getIndex() != null
					&& ctx.getIndex().getFieldInitializerTypes().isNullInitialized(field))
					memberType = expectedResult;
			} else if (memberType != null && memberType.hasUnknownComponent() && expectedResult != null) {
				final inheritedField = ctx.instanceField(_field, c);
				final field = inheritedField == null ? c.fieldInfo(_field) : inheritedField;
				final refined = field != null
					&& !field.getIsStatic() ? observeOpenNominalExpected(expr, field, expectedResult, scope, ctx) : null;
				if (refined != null)
					memberType = refined;
			}
			if (memberType != null)
				return memberType;
			if (!scope.isUntypedContext() && c.getIdentity().getCanonicalName() == "Enum")
				throw new TyperError(ctx.getFilePath(), pos, TyAliasExpansion.revealNonNullable(effectiveObjTy).getDisplay() + " has no field " + _field);
			if (isStrict())
				throw new TyperError(ctx.getFilePath(), pos, "Unknown field " + _field + " on " + objTy.getDisplay());
			return TyType.unknown();
		}
		final dynamicMember = TyNominalApplication.dynamicMemberType(ctx.getIndex(), effectiveObjTy);
		if (dynamicMember != null)
			return dynamicMember;
		if (!scope.isUntypedContext() && effectiveObjTy != null) {
			final erasedId = TyAliasExpansion.revealNonNullable(effectiveObjTy).getNominalIdentity();
			if (erasedId != null && erasedId.getCanonicalName() == "Enum")
				throw new TyperError(ctx.getFilePath(), pos, TyAliasExpansion.revealNonNullable(effectiveObjTy).getDisplay() + " has no field " + _field);
		}
		return TyType.unknown();
	}

	/** A value can gain a concrete type during argument inference. Check the resolved
		target after abstract dispatch, regardless of how the caller obtained it. */
	static function rejectNonCallable(original:TyType, target:TyType, callee:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos):Void {
		if (scope.isUntypedContext() || isCallableField(target, callee, ctx, pos))
			return;
		// An unresolved enum constructor temporarily carries the legacy String
		// tag. Only a resolved value proves that the caller has a real String.
		switch callee {
			case EEnumValue(name) if (target.getSemanticKey() == "primitive:String" && !resolvesValueName(name, scope, ctx, pos)):
				return;
			case _:
		}
		final concrete = switch target.getNominalIdentity() {
			case null: target.isPrimitive() || target.isAnonymous();
			case id: id.getCanonicalName() != "Class" && !TyFunctionConstraint.isFunctionConstraint(target) && !isCoreAny(target, ctx.getIndex());
		};
		if (concrete)
			throw new TyperError(ctx.getFilePath(), pos, original.getDisplay() + " cannot be called");
	}

	/** A call operator uses the field value as its receiver. Rewriting a null-safe
		field to an ordinary method call would lose the guard, even through parentheses. */
	static function isCallableField(type:TyType, callee:HxExpr, ctx:TyperContext, pos:HxPos):Bool {
		if (type.isFunction() || type.isDynamic())
			return true;
		final identity = type.getNominalIdentity();
		final index = ctx.getIndex();
		final owner = identity == null || index == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
		if (owner == null || owner.instanceCallOperator() == null)
			return false;
		if (callee.match(ENullSafeField(_, _)))
			throw new TyperError(ctx.getFilePath(), pos, type.getDisplay() + " cannot be called through a null-safe field");
		return true;
	}

	static function inferFieldCallType(callExpr:HxExpr, callee:HxExpr, sourceCallee:HxExpr, obj:HxExpr, field:String, args:Array<HxExpr>, scope:TyFunctionEnv,
			ctx:TyperContext, pos:HxPos, expectedResult:Null<TyType>, ?capture:TyMethodCallCapture):TyType {
		// Static call through a type name, qualified path, or statics-alias local
		// (`Util.ping()`, `pack.sub.Type.method()`, `var s = Type; s.ping()`).
		// Resolve static qualifiers before typing `obj` as a value expression so
		// chained instance calls (`a.b().c()...`) infer each receiver once instead
		// of re-traversing it inside a speculative field lookup.
		final dotted = dottedFieldPath(obj);
		final dottedParts = dotted.split(".");
		final dottedLast = dottedParts.length == 0 ? "" : dottedParts[dottedParts.length - 1];
		final alias = TypedRuntimeTypeResolver.staticsAlias(obj, scope, ctx);
		final rawStaticOwner = alias != null ? alias : dotted.length == 0
			|| scope.resolveSymbol(dottedParts[0]) != null
			|| !isUpperStartName(dottedLast) ? null : TypedRuntimeTypeResolver.resolveTypeQualifier(dotted, scope, ctx, field, pos);
		final staticOwner = TyReceiverMemberLookup.forwardedStaticOwner(rawStaticOwner, field, ctx);
		if (staticOwner != null) {
			final staticField = staticOwner.fieldInfo(field);
			if (staticField != null && staticField.getIsStatic()) {
				final candidate = TyReceiverMemberLookup.callableTarget(inferExprType(callee, scope.copyForInference(), ctx, pos), ctx.getIndex());
				if (isCallableField(candidate, callee, ctx, pos)) {
					final callable = TyReceiverMemberLookup.callableTarget(inferExprType(callee, scope, ctx, pos), ctx.getIndex());
					return inferFunctionValueCall(sourceCallee, args, scope, ctx, pos, expectedResult, callable, callExpr);
				}
				rejectNonCallable(candidate, candidate, callee, scope, ctx, pos);
			}
			// `@:using` / `using` extensions on `Class<T>` / `Enum<T>` static receivers
			// (`Maker.fromLabel(...)`, `Kind.fromCode(...)`) when the type declares no static member.
			if ((staticField == null || !staticField.getIsStatic()) && staticOwner.staticMethodCandidates(field).length == 0) {
				final staticObjTy = inferExprType(obj, scope.copyForInference(), ctx, pos);
				final staticExt = resolveExtensionCall(obj, field, args, scope, ctx, pos, true, staticObjTy.hasUnknownComponent() ? null : staticObjTy);
				if (staticExt != null)
					return staticExt.type;
				final staticExtField = resolveExtensionFieldCall(callExpr, obj, field, args, scope, ctx, pos, expectedResult, false,
					staticObjTy.hasUnknownComponent() ? null : staticObjTy);
				if (staticExtField != null)
					return staticExtField;
			}
			return selectedCallType(resolveMethodCall(staticOwner, field, true, args, scope, ctx, pos, null, null, false, false,
				expectedEnumOfOwner(staticOwner, expectedResult, ctx.getIndex()), expectedResult),
				capture);
		}
		// `obj` is a value expression, not a static type qualifier.
		final objTy = inferExprType(obj, scope, ctx, pos);
		final effectiveObjTy = TyReceiverMemberLookup.forwardedReceiver(objTy, field, ctx);
		final c2 = TyReceiverMemberLookup.owner(effectiveObjTy, ctx);
		final declaredField = c2 == null ? null : ctx.instanceField(field, c2);
		final structuralView = TyReceiverMemberLookup.structuralView(objTy, field, ctx);
		final structuralField = TyStructuralFieldRead.resolveField(structuralView, field);
		final structural = TyStructuralFieldRead.resolve(structuralView, field);
		// A declared data field can hold a function or an abstract with a call operator.
		var valueField = structural;
		if (declaredField != null) {
			final memberType = switch c2 {
				case null: structural;
				case owner: structural != null ? structural : declaredMemberReadType(owner, field, false, ctx, effectiveObjTy);
			};
			switch memberType {
				case null:
				case type:
					final callable = TyReceiverMemberLookup.callableTarget(scope.getInference().expressionType(callee, type, scope), ctx.getIndex());
					if (isCallableField(callable, callee, ctx, pos))
						return inferFunctionValueCall(sourceCallee, args, scope, ctx, pos, expectedResult, callable, callExpr);
					valueField = callable;
			}
		}
		if (scope.getInference().isUncheckedCallable(callee, scope))
			return inferFunctionValueCall(callee, args, scope, ctx, pos, expectedResult, structural == null ? TyType.unknown() : structural);
		if (structuralField != null) {
			switch (structuralField.kind) {
				case Method(methodParams) if (methodParams.length > 0 && structuralField.type.isFunction()):
					return inferStructuralGenericMethodCall(callExpr, field, methodParams, structuralField.type, args, scope, ctx, pos);
				case _:
			}
		}
		if (structural != null) {
			final structuralCallable = TyReceiverMemberLookup.callableTarget(structural, ctx.getIndex());
			if (isCallableField(structuralCallable, callee, ctx, pos))
				return inferFunctionValueCall(callee, args, scope, ctx, pos, expectedResult, structuralCallable, callExpr);
		}
		if (c2 != null && ctx.instanceMethodOwner(field, c2) != null)
			return selectedCallType(resolveMethodCall(c2, field, false, args, scope, ctx, pos, null, {expression: obj, type: effectiveObjTy}, null, false,
				false, null, expectedResult),
				capture);
		final dynamicMember = TyNominalApplication.dynamicMemberType(ctx.getIndex(), effectiveObjTy);
		final dynamicCallable = dynamicMember == null ? null : TyReceiverMemberLookup.callableTarget(dynamicMember, ctx.getIndex());
		if (dynamicCallable != null && (dynamicCallable.isFunction() || dynamicCallable.isDynamic()))
			return inferFunctionValueCall(sourceCallee, args, scope, ctx, pos, expectedResult, dynamicCallable);
		final readerCall = abstractFieldReader(obj, objTy, field, ctx);
		if (readerCall != null) {
			// In Haxe 4.3.7, `using` static extensions (both methods and static function fields)
			// take precedence over `@:resolve` / `@:op(a.b)`.
			final maybeExtensions = ctx.extensionMethods(field, objTy);
			final maybeExtFields = ctx.extensionFields(field, objTy);
			final hasMethodExt = maybeExtensions.length > 0
				&& (try resolveExtensionCall(obj, field, args, scope.copyForInference(), ctx, pos, false,
					objTy.hasUnknownComponent() ? null : objTy) catch (_:TyperError) null) != null;
			final hasFieldExt = !hasMethodExt
				&& maybeExtFields.length > 0
				&& (try resolveExtensionFieldCall(null, obj, field, args, scope.copyForInference(), ctx, pos, expectedResult, false,
					objTy.hasUnknownComponent() ? null : objTy) catch (_:TyperError) null) != null;
			if (!hasMethodExt && !hasFieldExt) {
				final resolvedCallable = TyReceiverMemberLookup.callableTarget(inferExprType(readerCall, scope, ctx, pos), ctx.getIndex());
				if (!resolvedCallable.isFunction() && !resolvedCallable.isDynamic() && !resolvedCallable.isUnknown())
					throw new TyperError(ctx.getFilePath(), pos, resolvedCallable.getDisplay() + " cannot be called");
				return inferFunctionValueCall(sourceCallee, args, scope, ctx, pos, expectedResult, resolvedCallable);
			}
		}
		final fallbackArgTypes = [for (a in args) inferExprType(a, scope, ctx, pos)];
		final refreshedObjTy = args.length == 0 ? objTy : scope.getInference().expressionType(obj, objTy, scope);
		final extension = resolveExtensionCall(obj, field, args, scope, ctx, pos, true, refreshedObjTy.hasUnknownComponent() ? null : refreshedObjTy);
		if (extension == null) {
			final extensionField = resolveExtensionFieldCall(callExpr, obj, field, args, scope, ctx, pos, expectedResult, true,
				refreshedObjTy.hasUnknownComponent() ? null : refreshedObjTy);
			if (extensionField != null)
				return extensionField;
			if (dynamicCallable != null && !dynamicCallable.isUnknown())
				throw new TyperError(ctx.getFilePath(), pos, dynamicCallable.getDisplay() + " cannot be called");
			switch valueField {
				case null:
				case type:
					rejectNonCallable(type, TyReceiverMemberLookup.callableTarget(type, ctx.getIndex()), callee, scope, ctx, pos);
			}
			TyReceiverMemberLookup.rejectAbsent({
				receiver: objTy,
				member: field,
				provider: c2,
				hasValueField: declaredField != null || structural != null,
				unchecked: scope.isUntypedContext(),
				context: ctx,
				position: pos
			});
			// Replay also visits the callee field. Retain that occurrence
			// without traversing the receiver or arguments a second time.
			// A prior read can already own an unresolved structural slot.
			if (scope.isUntypedContext() && declaredField == null && (structural == null || structural.isUnknown())) {
				scope.getInference().untypedResult(callee);
				// Retain any field requirement on the now-inferred receiver.
				scope.getInference().sourceTerm(callee, scope);
			} else if (!scope.isUntypedContext() && objTy.isUnknown() && declaredField == null && structural == null) {
				final inferredOpen = scope.getInference().inferOpenFieldCall(callExpr, callee, args, fallbackArgTypes, scope);
				if (inferredOpen != null)
					return inferredOpen;
			}
			return TyType.unknown();
		}
		return extension.type;
	}

	static function inferExprValueType(expr:HxExpr, scope:TyFunctionEnv, ctx:TyperContext, pos:HxPos, expectedResult:Null<TyType>,
			?capture:TyMethodCallCapture):TyType {
		switch HxLiteralCharacterCode.resolve(expr) {
			case Character(_):
				return TyType.fromHintText("Int");
			case InvalidLiteral:
				throw new TyperError(ctx.getFilePath(), pos, "String must be a single UTF8 char");
			case NotApplicable:
		}
		final runtimeTarget = TypedRuntimeTypeResolver.resolve(expr, scope, ctx, ValueExpression);
		if (runtimeTarget != null) {
			// Inferred Class<T>/Enum<T> values need the same real provider closure
			// as annotated values. Keep the selected runtime target and type intact.
			final provider = runtimeTarget.getValueType().getNominalIdentity();
			if (provider != null)
				ctx.resolveType(provider.getCanonicalName());
			final scheme = TyClassValueScheme.select(runtimeTarget, ctx.getIndex());
			return scheme == null ? runtimeTarget.getValueType() : TyType.classValue(scheme);
		}
		return switch (expr) {
			case ERegexLiteral(_, _):
				// Only authored parsing (the parse oracle) keeps the literal; ordinary parsing lowers it to `new EReg`.
				throw "regex literal syntax must be lowered before this stage";
			case EPrivateAccess(inner, sourcePosition):
				scope.withPrivateAccess(() -> inferExprType(inner, scope, ctx, sourcePosition, expectedResult));
			case EParenthesized(inner, sourcePosition):
				inferExprType(inner, scope, ctx, sourcePosition, expectedResult);
			case ECall(EIdent("__hxhx_expr_meta"), [EString(_), EString(_), inner]):
				inferExprType(inner, scope, ctx, pos, expectedResult);
			case ESourceFunction(facts, body, defaults, sourcePosition):
				inferSourceFunctionType(expr, facts, body, defaults, scope, ctx, sourcePosition, expectedResult);
			case ESourceTry(catches, bodies, sourcePosition):
				if (bodies.length != catches.length + 1)
					throw "source try requires one body and ordered handlers";
				function branchValue(body:HxExpr):HxExpr {
					return switch body {
						case ESourceGroup(values, _) if (values.length > 0): branchValue(values[values.length - 1]);
						case EParenthesized(inner, _) | EPrivateAccess(inner, _): branchValue(inner);
						case _: body;
					};
				}
				final branchTypes = new Array<TyType>();
				final openBranches = new Array<{index:Int, term:TyInferenceTerm}>();
				scope.enterLexicalScope();
				var result = inferExprType(bodies[0], scope, ctx, sourcePosition, expectedResult);
				final tryTerm = scope.getInference().sourceTerm(branchValue(bodies[0]), scope);
				scope.exitLexicalScope();
				branchTypes.push(result);
				if (tryTerm != null && result.hasUnknownComponent())
					openBranches.push({index: 0, term: tryTerm});
				for (index in 0...catches.length) {
					final entry = catches[index];
					scope.enterLexicalScope();
					final hint = StringTools.trim(entry.getTypeHint());
					final type = typeFromHintInContext(hint.length == 0 ? "haxe.Exception" : hint, ctx, scope);
					scope.declareLocal(entry.getName(), type, CatchVariable);
					var handler = inferExprType(bodies[index + 1], scope, ctx, entry.getPosition(), expectedResult);
					final handlerTerm = scope.getInference().sourceTerm(branchValue(bodies[index + 1]), scope);
					scope.exitLexicalScope();
					final branchIndex = index + 1;
					branchTypes.push(handler);
					if (!scope.getInference().isSealed()) {
						if (handlerTerm != null && handler.hasUnknownComponent()) {
							if (!result.hasUnknownComponent() && scope.getInference().constrainTerm(handlerTerm, result, ctx.getIndex())) {
								handler = scope.getInference().termType(handlerTerm);
								branchTypes[branchIndex] = handler;
							} else {
								openBranches.push({index: branchIndex, term: handlerTerm});
							}
						} else if (openBranches.length > 0 && !handler.hasUnknownComponent()) {
							var remaining = new Array<{index:Int, term:TyInferenceTerm}>();
							var updatedAny = false;
							for (open in openBranches) {
								if (scope.getInference().constrainTerm(open.term, handler, ctx.getIndex())) {
									branchTypes[open.index] = scope.getInference().termType(open.term);
									updatedAny = true;
								} else {
									remaining.push(open);
								}
							}
							openBranches.resize(0);
							for (item in remaining)
								openBranches.push(item);
							if (updatedAny) {
								result = branchTypes[0];
								for (prior in 1...branchIndex)
									result = TySourceTryResult.select(result, branchTypes[prior], expectedResult, ctx.getIndex());
							}
						}
					}
					result = TySourceTryResult.select(result, handler, expectedResult, ctx.getIndex());
				}
				// TypedBodyBuilder converts every branch directly to the final nodeType; ensure
				// chained catch clauses never select a result that an earlier branch cannot convert to.
				if (branchTypes.length > 2 && !result.isDynamic() && !result.isUnknown() && !result.isNoNormalCompletion()) {
					for (branchType in branchTypes)
						if (!TySourceTryResult.branchDirectlyFits(branchType, result, ctx.getIndex())) {
							result = TyType.fromHintText("Dynamic");
							break;
						}
				}
				result;
			case ELoweredControl(_, _, _, _):
				throw "executable control cannot re-enter source typing";
			case ESourceFor(binding, iterable, body, sourcePosition):
				final loop = TySourceFor.infer({
					expression: expr,
					scope: scope,
					filePath: ctx.getFilePath(),
					typeExpression: value -> inferExprType(value, scope, ctx, sourcePosition),
					typeBody: value -> inferExprType(value, scope, ctx, sourcePosition),
					index: ctx.getIndex(),
					probeExpression: (probeScope, value) -> inferExprType(value, probeScope, ctx, sourcePosition)
				});
				loop.iterableType.isNoNormalCompletion() ? TyType.noNormalCompletion() : TyType.fromHintText("Void");
			case ESourceIf(condition, whenTrue, whenFalse, sourcePosition):
				final conditionType = inferExprType(condition, scope, ctx, sourcePosition, TyType.fromHintText("Bool"));
				scope.enterLexicalScope();
				var trueType = inferExprType(whenTrue, scope, ctx, sourcePosition, whenFalse == null ? null : expectedResult);
				final trueTerm = scope.getInference().sourceTerm(whenTrue, scope);
				scope.exitLexicalScope();
				var falseType = TyType.fromHintText("Void");
				var falseTerm:Null<TyInferenceTerm> = null;
				if (whenFalse != null) {
					scope.enterLexicalScope();
					falseType = inferExprType(whenFalse, scope, ctx, sourcePosition, expectedResult);
					falseTerm = scope.getInference().sourceTerm(whenFalse, scope);
					scope.exitLexicalScope();
				}
				if (whenFalse != null) {
					if (joinOpenConditionalBranch(whenFalse, falseType, trueType, scope, ctx))
						falseType = trueType;
					else if (joinOpenConditionalBranch(whenTrue, trueType, falseType, scope, ctx))
						trueType = falseType;
				}
				if (conditionType.isNoNormalCompletion()) {
					TyType.noNormalCompletion();
				} else if (whenFalse == null) {
					TyType.fromHintText("Void");
				} else {
					final inferred = scope.getInference().conditionalArrayResult(expr, trueType, trueTerm, falseType, falseTerm, ctx.getIndex());
					final joined = inferred == null ? TyConditionalResult.join(trueType, falseType, expectedResult,
						ctx.getIndex(), TypedAnonymousLiteral.isAllLiterals(whenTrue) && TypedAnonymousLiteral.isAllLiterals(whenFalse)) : inferred;
					if (joined == null && (expectedResult == null || !expectedResult.isVoid()))
						TyConditionalResult.checkArrayConflict(trueType, falseType, ctx, sourcePosition);
					joined == null ? TyType.fromHintText("Dynamic") : joined;
				}
			case EThrow(value, sourcePosition):
				inferExprType(value, scope, ctx, sourcePosition);
				TyType.noNormalCompletion();
			case ESourceGroup(entries, sourcePosition):
				var result = entries.length == 0 ? TyType.anonymous([], []) : TyType.fromHintText("Void");
				final children = TyBlockElements.elements(entries);
				scope.enterLexicalScope();
				for (index in 0...children.length) {
					// Only the reachable final value inherits the block's destination.
					// Discarded effects and dead expressions keep their own types.
					final expected = index == children.length - 1
						&& !result.isNoNormalCompletion() ? expectedResult : TyConditionalResult.discarded(children[index]);
					final childType = inferExprType(children[index], scope, ctx, sourcePosition, expected);
					if (!result.isNoNormalCompletion())
						result = childType;
				}
				if (children.length > 0)
					scope.getInference().retainBlockResult(expr, children[children.length - 1], result, scope);
				scope.exitLexicalScope();
				result;
			case ENull:
				TyType.fromHintText("Null");
			case EDiscardThen(effect, continuation):
				final effectType = inferExprType(effect, scope, ctx, pos, TyConditionalResult.discarded(effect));
				final resultType = inferExprType(continuation, scope, ctx, pos, effectType.isNoNormalCompletion() ? null : expectedResult);
				effectType.isNoNormalCompletion() ? effectType : resultType;
			case EBool(_):
				TyType.fromHintText("Bool");
			case EString(_):
				TyType.fromHintText("String");
			case EInt(_):
				TyType.fromHintText("Int");
			case EFloat(_):
				TyType.fromHintText("Float");
			case EThis:
				currentThisType(ctx);
			case EIdent("abstract"):
				final current = ctx.currentClass();
				if (current == null || !Std.isOfType(current, TyAbstractInfo))
					throw new TyperError(ctx.getFilePath(), pos, "Property 'abstract' is reserved and only available in abstracts");
				if (scope.isStaticContext())
					throw new TyperError(ctx.getFilePath(), pos, "Cannot access this from a static function");
				appliedReceiver(current);
			case ESuper:
				TySuperType.resolve(ctx.currentClass(), scope.isStaticContext());
			case EIdent(name) | EEnumValue(name):
				final sym = scope.resolveSymbol(name);
				if (sym != null) {
					final localScheme = scope.getInference().localGenericScheme(sym);
					if (localScheme != null) {
						scope.getInference()
							.captureMethod(expr, localScheme.getCallableType(), localScheme.getTypeParameters(), localScheme.getSignature(), true);
					} else {
						scope.getInference().localType(sym);
					}
				} else {
					final field = resolveFieldDeclaration(expr, scope, ctx, pos, expectedResult);
					var fieldType = field == null ? null : selectedFieldType(field, currentThisType(ctx), expectedResult, ctx);
					if (fieldType != null && fieldType.isUnknown() && expectedResult != null) {
						final refined = observeNullInitializedField(expr, field, expectedResult, scope, ctx, true);
						if (refined != null)
							fieldType = refined;
						else if (expectedResult.unwrapNull().isDynamic()
							&& field != null
							&& ctx.getIndex() != null
							&& ctx.getIndex().getFieldInitializerTypes().isNullInitialized(field))
							fieldType = expectedResult;
					} else if (fieldType != null && fieldType.hasUnknownComponent() && expectedResult != null) {
						final refined = observeOpenNominalExpected(expr, field, expectedResult, scope, ctx);
						if (refined != null)
							fieldType = refined;
					}
					final instanceMethod = fieldType == null ? currentInstanceMethodReferenceType(name, scope, ctx, expectedResult) : null;
					final currentMethod = instanceMethod != null ? instanceMethod : fieldType == null ? currentStaticMethodReferenceType(name, ctx, scope,
						expectedResult) : null;
					final methodRef = currentMethod == null
						&& fieldType == null
						&& !currentMethodShadowsExpectedEnum(name, scope, ctx, expectedResult) ? importedStaticMethodReferenceType(name, ctx) : currentMethod;
					final enumCtorDecl = fieldType == null
						&& methodRef == null
						&& !currentMethodShadowsExpectedEnum(name, scope, ctx,
							expectedResult) ? bareEnumConstructorDeclaration(name, ctx, expectedResult) : null;
					if (fieldType != null) {
						fieldType;
					} else if (methodRef != null) {
						methodRef;
					} else if (enumCtorDecl != null) {
						final fnType = TyCallableSignature.fromDeclaration(enumCtorDecl).getFunctionType();
						final ctorOwner = ctx.getIndex() == null ? null : ctx.getIndex().getByFullName(enumCtorDecl.getOwner().getCanonicalName());
						final ownerParams = ctorOwner == null ? [] : TyNominalApplication.parameterIds(ctorOwner);
						if (ownerParams.length > 0) {
							scope.getInference().captureMethod(expr, fnType, ownerParams, enumCtorDecl.getSignature());
							if (expectedResult != null && !scope.getInference().constrain([expr], [expectedResult], scope, ctx.getIndex()))
								throw new TyperError(ctx.getFilePath(), pos, "generic callback conflicts with its expected type");
							scope.getInference().expressionType(expr, fnType, scope);
						} else {
							fnType;
						}
					} else {
						// Runtime class values were resolved above. Preserve the existing enum
						// constructor path until its separate typed-enum owner replaces it.
						switch (expr) {
							case EEnumValue(name):
								// Upstream rejects a name that is no local, member, enum
								// constructor, import or type (haxe_ocaml-ikrmd). This
								// occurrence may still be resolved from an expected type
								// elsewhere, so the module decides after typing.
								TyUndeclaredName.recordValueName(name, scope, ctx, pos);
								TyType.fromHintText("String");
							// Only an unresolved host name under authored untyped syntax
							// gets a retained inference occurrence. Known lexical/member
							// bindings were resolved above and keep their own constraints.
							case EIdent(_) if (scope.isUntypedContext()): scope.getInference().untypedResult(expr);
							case _: TyType.unknown();
						}
					}
				}
			case EField(obj, _field):
				inferFieldReadType(expr, obj, _field, scope, ctx, pos, expectedResult);
			case ENullSafeField(obj, field):
				final fieldType = inferFieldReadType(expr, obj, field, scope, ctx, pos, null);
				fieldType.isNullable() ? fieldType : TyType.nullable(fieldType);
			case ECall(sourceCallee, args):
				final matchSwitch = enumMatchSwitch(expr, scope, ctx, pos);
				if (matchSwitch != null)
					return inferExprType(matchSwitch, scope, ctx, pos, TyType.fromHintText("Bool"));
				final bound = callRewrite(expr, scope, ctx, pos);
				if (bound != null)
					return inferExprType(bound, scope, ctx, pos, expectedResult);
				if (TyTraceCall.isDisabled(expr, ctx.hasDefine("no-traces")))
					return TyType.fromHintText("Void");
				if (TyTraceCall.isLanguageCall(expr)) {
					for (argument in args)
						inferExprType(argument, scope, ctx, pos);
					return TyType.fromHintText("Void");
				}
				var callee = sourceCallee;
				while (true)
					switch callee {
						case EParenthesized(inner, _) | EPrivateAccess(inner, _): callee = inner;
						case _: break;
					}
				final compileTimeProbe = helperCompileTimeProbeName(callee);
				if (args.length == 1 && compileTimeProbe != null) {
					if (compileTimeProbe == "typeError" || compileTimeProbe == "typeErrorText") {
						// Retain the query outcome, not its temporary inference state.
						// Projection later reads this exact call's result without typing
						// invalid input inside the sealed enclosing function.
						scope.getInference().diagnosticProbe(expr, () -> typeErrorProbe(args[0], scope, ctx, pos));
						return compileTimeProbe == "typeError" ? TyType.fromHintText("Bool") : TyType.nullable(TyType.fromHintText("String"));
					}
					// These helpers inspect intentionally invalid syntax and turn
					// its diagnostic into text. Their argument belongs to the
					// compile-time probe and must not mutate or fail the enclosing
					// function's ordinary typing scope.
					return TyType.fromHintText("String");
				}
				switch (callee) {
					case ESuper:
						// Parent construction completes with Void; it never produces a new receiver.
						final actual = [for (argument in args) inferExprType(argument, scope, ctx, pos)];
						final parent = TypedConstructorPath.select(ctx.getIndex(), TySuperType.resolve(ctx.currentClass(), scope.isStaticContext()));
						if (parent != null && args.length > 0 && hasEnumConstructorDefault(parent, ctx.getIndex()))
							resolveMethodCall(parent.getOwner(), "new", false, args, scope, ctx, pos, null, {
								expression: callee,
								type: parent.getOwnerType()
							}, actual);
						return TyType.fromHintText("Void");
					case EIdent("__hxhx_throw") if (args.length == 1):
						inferExprType(args[0], scope, ctx, pos);
						return TyType.noNormalCompletion();
					case EIdent("__hxhx_int_literal") if (args.length == 2):
						// The parser's suffixed integer literal (`7i32`). Haxe 4.3.7 types it by its
						// suffix (typer.ml:1867-1888): i32 is Int, u32 is UInt and i64 is haxe.Int64.
						return switch args[1] {
							case EString("i32"): TyType.fromHintText("Int");
							case EString("u32"): typeFromHintInContext("UInt", ctx, scope, pos);
							case EString("i64"): typeFromHintInContext("haxe.Int64", ctx, scope, pos);
							case EString(suffix): throw new TyperError(ctx.getFilePath(), pos, suffix + " is not a valid integer suffix");
							case _: throw new TyperError(ctx.getFilePath(), pos, "integer literal suffix is not a string");
						};
					case EIdent(name) if (name == "__hxhx_float_literal" && args.length == 2):
						// The parser's suffixed float literal (`7.0f64`). Haxe 4.3.7 accepts `f64`
						// as Float and rejects any other float suffix (typer.ml:1890-1893).
						return switch args[1] {
							case EString(suffix):
								if (suffix == "f64") TyType.fromHintText("Float") else throw new TyperError(ctx.getFilePath(), pos,
									suffix + " is not a valid float suffix");
							case _: throw new TyperError(ctx.getFilePath(), pos, "float literal suffix is not a string");
						};
					case EIdent("__unprotect__") if (sourceCallee.match(EIdent("__unprotect__"))
						&& args.length == 1
						&& args[0].match(EString(_))):
						// Upstream Haxe 4.3.7 treats bare single-string-literal `__unprotect__("...")`
						// as a built-in String literal expression on non-Flash targets.
						return TyType.fromHintText("String");
					case EIdent("__hxhx_optional_lambda") | EIdent("__hxhx_rest_lambda") if (args.length == 2):
						// These parser wrappers describe argument omission; they return the same callable.
						final callable = inferExprType(args[0], scope, ctx, pos);
						inferExprType(args[1], scope, ctx, pos);
						return callable;
					case EIdent("__hxhx_try"):
						final tryResult = inferStructuralTryResult(args, scope, ctx, pos, expectedResult);
						if (tryResult != null) return tryResult;
					case _:
				}

				// Stage 3 bring-up: type a small set of `Sys.*` primitives explicitly.
				//
				// Why
				// - Gate2/Stage3 emit-runner harnesses rely on `Sys.command` for spawning sub-invocations.
				// - Without recognizing these return types, simple code like:
				//     `var code = Sys.command("haxe", ["-version"]); trace(code);`
				//   loses the `Int` type for `code` and degrades into `<unsupported>` printing.
				//
				// What
				// - This is *not* a complete stdlib typing story.
				// - It is a targeted bring-up bridge so the bootstrap emitter can produce runnable OCaml.
				switch (callee) {
					// An available declaration supplies the argument types before
					// inference seals an empty argument list. Only bootstrap inputs
					// without the module need a synthetic return type.
					case EField(EIdent("Sys"), "command") if (ctx.resolveType("Sys") == null):
						for (a in args)
							inferExprType(a, scope, ctx, pos);
						return TyType.fromHintText("Int");
					case EField(EIdent("Sys"), "getEnv"):
						for (a in args)
							inferExprType(a, scope, ctx, pos);
						return TyType.fromHintText("String");
					case EField(EIdent("Sys"), "putEnv"), EField(EIdent("Sys"), "setCwd"):
						for (a in args)
							inferExprType(a, scope, ctx, pos);
						return TyType.fromHintText("Void");
					case EField(EIdent("Sys"), "getCwd"), EField(EIdent("Sys"), "systemName"):
						for (a in args)
							inferExprType(a, scope, ctx, pos);
						return TyType.fromHintText("String");
					case EField(EIdent("Sys"), "programPath"):
						for (a in args)
							inferExprType(a, scope, ctx, pos);
						return TyType.fromHintText("String");
					case EField(EIdent("Timer"), "stamp"):
						// Gate2 bring-up: RunCi uses `Timer.stamp()` for timing logs.
						// We map it to a float so `Math.round(Timer.stamp() - t)` can type.
						for (a in args)
							inferExprType(a, scope, ctx, pos);
						return TyType.fromHintText("Float");
					case EField(EIdent("Math"), "round"):
						// Gate2 bring-up: RunCi computes `final dt = Math.round(Timer.stamp() - t);`.
						// If this stays unknown, string interpolation of `${dt}s` degrades to `<unsupported>`.
						for (a in args)
							inferExprType(a, scope, ctx, pos);
						return TyType.fromHintText("Int");
					case _:
				}

				// Best-effort: type children for local inference, and use the index when we can.
				switch (callee) {
					case EIdent(name) | EEnumValue(name):
						// A bare call inside a class can name one of that class's static
						// methods. Keep local function values authoritative, then use the
						// same declaration lookup as the structural typed-call builder so
						// the expression result retains its nominal semantic type.
						final local = scope.resolveSymbol(name);
						final owner = local == null ? ctx.bareStaticOwner(name, scope) : null;
						final instanceOwner = local == null && !scope.isStaticContext() ? ctx.instanceMethodOwner(name) : null;
						if (instanceOwner != null) {
							selectedCallType(resolveMethodCall(instanceOwner, name, false, args, scope, ctx, pos, null, null, null, false, false, null,
								expectedResult),
								capture);
						} else if (owner != null && owner.staticMethodCandidates(name).length > 0) {
							selectedCallType(resolveMethodCall(owner, name, true, args, scope, ctx, pos, null, null, null, false, false, null,
								expectedResult), capture);
						} else if (owner != null && owner.hasField(name)) {
							inferFunctionValueCall(callee, args, scope, ctx, pos, null, null, expr);
						} else {
							final expectedConstructor = scope.resolveSymbol(name) == null ? ctx.expectedEnumConstructorMethod(name, expectedResult) : null;
							final moduleEnumConstructor = expectedConstructor != null ? expectedConstructor : scope.resolveSymbol(name) == null ? ctx.moduleEnumConstructorMethod(name) : null;
							if (moduleEnumConstructor != null) {
								selectedCallType(resolveMethodCall(moduleEnumConstructor.getProvider(), moduleEnumConstructor.getMemberName(), true, args,
									scope, ctx, pos, moduleEnumConstructor.getCandidates(), null, null, false, false,
									expectedEnumApplication(expectedConstructor, expectedResult, ctx.getIndex()), expectedResult),
									capture);
							} else {
								final importedMethod = scope.resolveSymbol(name) == null ? ctx.importedStaticMethod(name) : null;
								if (importedMethod != null) {
									selectedCallType(resolveMethodCall(importedMethod.getProvider(), importedMethod.getMemberName(), true, args, scope, ctx,
										pos, importedMethod.getCandidates(), null, null, false, false,
										expectedEnumApplication(importedMethod, expectedResult, ctx.getIndex()), expectedResult),
										capture);
								} else {
									final localSymbol = scope.resolveSymbol(name);
									final localScheme = localSymbol == null ? null : scope.getInference().localGenericScheme(localSymbol);
									if (localScheme != null) {
										inferLocalGenericCall(expr, localScheme, args, scope, ctx, pos);
									} else {
										inferFunctionValueCall(callee, args, scope, ctx, pos, null, null, expr);
									}
								}
							}
						}
					case EField(obj, field):
						inferFieldCallType(expr, callee, sourceCallee, obj, field, args, scope, ctx, pos, expectedResult, capture);
					case ENullSafeField(obj, field):
						final callResult = inferFieldCallType(expr, callee, sourceCallee, obj, field, args, scope, ctx, pos, null, capture);
						callResult.isNullable() ? callResult : TyType.nullable(callResult);
					case _:
						inferFunctionValueCall(callee, args, scope, ctx, pos, expectedResult, null, expr);
				}
			case EReturn(value):
				if (scope.getRootControlTarget() != null)
					scope.requireControlScope().returnTarget();
				final returns = scope.currentSourceReturns();
				final declared = scope.getReturnType();
				final refined = returns != null && returns.target == scope.getRootControlTarget() ? scope.caseOverride(declared) : null;
				final expectedReturn = refined != null ? refined : !scope.isUntypedContext()
					&& returns != null
					&& returns.expected != null
					&& !returns.expected.isUnknown() ? returns.expected : null;
				final valueType = value == null ? TyType.fromHintText("Void") : inferExprType(value, scope, ctx, pos, expectedReturn);
				if (returns != null) {
					if (refined == null)
						TyLambdaResultContract.check(valueType, returns.expected, ctx.getFilePath(), pos, isStrict());
					if (!valueType.isNoNormalCompletion()) {
						// Root-method returns seal independently. A nested function
						// shares the enclosing method's local and literal variables.
						function returnTerm():Null<TyInferenceTerm> {
							final expression = value ?? return null;
							if (returns.target == scope.getRootControlTarget())
								return scope.getInference().sourceTerm(expression, scope);
							return scope.getInference().closureReturn(expression, valueType, scope);
						}
						final term = returnTerm();
						if (returns.target == scope.getRootControlTarget())
							scope.getInference().noteReturn(activeBoundFor(scope, ctx));
						if (refined != null)
							returns.record(Known(caseResult(declared, refined, valueType, ctx, pos)), pos);
						else
							returns.record(term == null ? Known(valueType) : term, pos);
					}
					TyType.noNormalCompletion();
				} else {
					TyType.fromHintText("Void");
				}
			case EVars(declarations):
				var completesNormally = true;
				for (declaration in declarations) {
					final initializer = HxExprVarDecl.getInitializer(declaration);
					final writtenType = StringTools.trim(HxExprVarDecl.getTypeHint(declaration));
					final rawHinted = writtenType.length == 0 ? null : typeFromHintInContext(writtenType, ctx, scope, pos);
					final hinted = rawHinted != null && !rawHinted.isUnknown() ? rawHinted : null;
					final initializerType = initializer == null ? TyType.unknown() : inferLocalInitializer(initializer, hinted, scope, ctx,
						HxExprVarDecl.getPosition(declaration), writtenType);
					final retainedTerm = initializer == null ? null : scope.getInference().sourceTerm(initializer, scope);
					final initializerTerm = retainedTerm != null
						|| initializer == null
						|| hinted != null ? retainedTerm : scope.getInference().literalTerm(initializer, initializerType, scope);
					if (initializerType.isNoNormalCompletion())
						completesNormally = false;
					final localType = hinted == null ? initializerType : hinted;
					final symbol = scope.declareLocal(HxExprVarDecl.getName(declaration), localType, Variable);
					if (initializerTerm != null
						&& (hinted == null
							|| !hinted.isDynamic()
							&& (!scope.isUntypedContext() || hinted.getSemanticKey() == initializerType.getSemanticKey())))
						scope.getInference().recordLocal(symbol, initializerTerm, hinted);
				}
				completesNormally ? TyType.fromHintText("Void") : TyType.noNormalCompletion();
			case EVariableDeclaration(_, _, _, _, _, _):
				throw new TyperError(ctx.getFilePath(), pos, "expression-level variable declaration must be nested inside EVars");
			case EWhile(condition, body, bodyIsBlock, loopPosition, loopKind):
				final conditionType = inferExprType(condition, scope, ctx, loopPosition);
				final controls = scope.requireControlScope();
				final target = controls.enter(Loop, TypedBodyFingerprint.forExpression(expr));
				scope.enterLexicalScope();
				var bodyResult = TyType.fromHintText("Void");
				for (entry in (bodyIsBlock ? TyBlockElements.elements(body) : body)) {
					final entryType = inferExprType(entry, scope, ctx, loopPosition);
					if (!bodyResult.isNoNormalCompletion())
						bodyResult = entryType;
				}
				scope.exitLexicalScope();
				final brokeOut = controls.hasBreak(target);
				final continuedOut = controls.hasContinue(target);
				controls.exit(target);
				final constantTrue = condition.match(EBool(true));
				final neverCompletes = ((loopKind == Normal || !brokeOut)
					&& conditionType.isNoNormalCompletion())
					|| (constantTrue && !brokeOut)
					|| (loopKind == DoWhile && bodyResult.isNoNormalCompletion() && !brokeOut && !continuedOut);
				neverCompletes ? TyType.noNormalCompletion() : TyType.fromHintText("Void");
			case EBreak(controlPosition):
				final controls = scope.requireControlScope();
				final loopTarget = controls.loopTarget();
				if (loopTarget == null)
					throw new TyperError(ctx.getFilePath(), controlPosition, "loop control requires an enclosing loop in the same function");
				controls.noteBreak(loopTarget);
				TyType.noNormalCompletion();
			case EContinue(controlPosition):
				final controls = scope.requireControlScope();
				final loopTarget = controls.loopTarget();
				if (loopTarget == null)
					throw new TyperError(ctx.getFilePath(), controlPosition, "loop control requires an enclosing loop in the same function");
				controls.noteContinue(loopTarget);
				TyType.noNormalCompletion();
			case ELambda(argNames, body, signature):
				// Lambda parameters shadow outer names while unresolved reads still
				// select the captured declaration from the enclosing scope.
				final context = TyCallArgumentContext.callback(expectedResult, argNames, body, ctx.getIndex());
				inferLambdaType(argNames, body, context == null ? [for (_ in argNames) TyType.unknown()] : context.getFunctionArguments(), scope, ctx, pos,
					signature, context == null ? null : context.getFunctionReturn());
			case EMacroExpr(_, _) | EMacroType(_):
				// A quotation is sugar for the expression that builds its `haxe.macro.Expr`;
				// type that expression, so splice payloads are checked in this scope.
				inferExprValueType(lowerMacroQuotation(expr, scope, ctx, pos), scope, ctx, pos, expectedResult, capture);
			case ETryCatchRaw(raw):
				final recovered = TypedBodyBuilder.recoveredOpaqueBlockStatements(raw);
				if (recovered == null) {
					final structural = TypedBodyBuilder.recoveredStructuralExpression(raw);
					if (structural == null) {
						// Stage 3 bring-up: richer try/catch expressions remain an
						// explicitly dynamic structural leaf until their typed control
						// model is available.
						TyType.fromHintText("Dynamic");
					} else {
						inferExprType(structural, scope, ctx, pos);
					}
				} else {
					scope.enterLexicalScope();
					var resultType = TyType.fromHintText("Void");
					for (statement in recovered)
						switch (statement) {
							case SVar(name, typeHint, initializer, declarationPosition, _):
								final initializerType = initializer == null ? TyType.unknown() : inferExprType(initializer, scope, ctx, declarationPosition);
								final writtenType = StringTools.trim(typeHint == null ? "" : typeHint);
								final rawLocalHint = writtenType.length == 0 ? null : typeFromHintInContext(writtenType, ctx, scope, declarationPosition);
								final effectiveHint = rawLocalHint != null && !rawLocalHint.isUnknown() ? rawLocalHint : null;
								final localType = effectiveHint == null ? initializerType : effectiveHint;
								final staticsOwner = effectiveHint != null
									|| initializer == null ? null : classStaticsOwner(initializer, scope, ctx);
								final local = scope.declareLocal(name, localType, Variable);
								if (staticsOwner != null)
									local.markStaticsOwner(staticsOwner);
								resultType = TyType.fromHintText("Void");
							case SExpr(value, expressionPosition):
								resultType = inferExprType(value, scope, ctx, expressionPosition);
							case _:
						}
					scope.exitLexicalScope();
					resultType;
				}
			case ESwitchRaw(_raw):
				// Stage 3 bring-up: we only preserve the shape of `switch` expressions so parsing/typing
				// can proceed deterministically through upstream-shaped code (notably runci).
				// Correct semantics (pattern matching + guards + value typing) are Stage 4+ work.
				TyType.fromHintText("Dynamic");
			case ESwitch(scrutinee, patterns, exprs):
				// Bring-up: type the scrutinee and unify case-expression types best-effort.
				// This is intentionally permissive; if unification fails we widen to Dynamic.
				final scrutTy = inferSwitchInput(scrutinee, patterns, scope, ctx, pos);
				TySwitchTyping.check(scrutTy, patterns, exprs == null ? -1 : exprs.length, ctx, pos, scope.isUntypedContext());
				final subjectElements = TySwitchPatternBindings.literalElements(scrutinee, value -> inferExprType(value, scope, ctx, pos));
				var out:TyType = TyType.unknown();
				var joinFailed = false;
				final branchTypes = new Array<TyType>();
				final branchTerms = new Array<Null<TyInferenceTerm>>();
				final pendingOpenBranches = new Array<TyInferenceTerm>();
				var outFromOpenBranch = false;
				var fresh = true;
				final open = expectedResult == null || expectedResult.isUnknown();
				if (patterns != null && exprs != null) {
					final count = patterns.length < exprs.length ? patterns.length : exprs.length;
					for (i in 0...count) {
						final pattern = patterns[i];
						final branchExpr = exprs[i];
						var branchTy:TyType = TyType.unknown();
						// A case body is a source group; its value is the last expression.
						final branchValue = switch branchExpr {
							case ESourceGroup(values, _) if (values.length > 0): values[values.length - 1];
							case _: branchExpr;
						};
						var branchTerm:Null<TyInferenceTerm> = null;
						var branchIsOpen = false;
						scope.enterLexicalScope();
						try {
							declarePatternBindings(scope, pattern, scrutTy, ctx, pos, subjectElements);
							final guard = TypedSwitchGuards.condition(pattern);
							if (guard != null)
								inferSwitchGuard(guard, scope, ctx, pos);
							final refined = expectedResult == null ? null : scope.caseOverride(expectedResult);
							branchTy = inferExprType(branchExpr, scope, ctx, pos, refined ?? expectedResult);
							if (refined != null && expectedResult != null)
								branchTy = caseResult(expectedResult, refined, branchTy, ctx, pos);
							else
								branchTerm = scope.getInference().sourceTerm(branchValue, scope);
							branchIsOpen = branchTerm != null
								&& branchValue.match(EIdent(_))
								&& (branchTy.isUnknown() || scope.getInference().isOpenStructuralVariable(branchValue, branchTy, scope));
						} catch (error:Dynamic) {
							// Opaque rethrow is required to restore scope for every Haxe failure.
							scope.exitLexicalScope();
							throw error;
						}
						scope.exitLexicalScope();
						if (branchIsOpen) {
							if (!out.isUnknown()
								&& !outFromOpenBranch
								&& scope.getInference().constrainTerm(branchTerm, out, ctx.getIndex())) {
								branchTy = out;
								branchIsOpen = false;
							} else {
								pendingOpenBranches.push(branchTerm);
							}
						} else if (pendingOpenBranches.length > 0 && TyType.isConcreteJoinPeer(branchTy) && !branchTy.hasUnknownComponent()) {
							var constrainedAll = true;
							for (pending in pendingOpenBranches)
								if (!scope.getInference().constrainTerm(pending, branchTy, ctx.getIndex()))
									constrainedAll = false;
							pendingOpenBranches.resize(0);
							if (constrainedAll && outFromOpenBranch) {
								out = branchTy;
								outFromOpenBranch = false;
							}
						}
						fresh = fresh && TypedAnonymousLiteral.isAllLiterals(branchValue);
						branchTypes.push(branchTy);
						branchTerms.push(branchTerm);

						if (out.isUnknown()) {
							out = branchTy;
							outFromOpenBranch = branchIsOpen;
						} else if (open && branchTy.isDynamic() && TyType.isConcreteJoinPeer(out)) {
							// A Dynamic case value does not widen the switch, as for returns (see
							// `inferReturnType`): Haxe 4.3.7 gives `switch` with a `default: fail()` arm
							// (`fail():Dynamic`) the other arms' type. A written expected type instead
							// casts each arm to it (`binary(...):Dynamic` keeps Dynamic).
						} else if (open && !joinFailed && out.isDynamic() && TyType.isConcreteJoinPeer(branchTy))
							out = branchTy;
						else {
							final u = TyConditionalResult.minimum(out, branchTy, ctx.getIndex(), fresh);
							if (u == null && open)
								TyConditionalResult.checkRecordConflict(out, branchTy, ctx, pos);
							if (u != null)
								out = u;
							else {
								joinFailed = true;
								if (!isStrict())
									out = TyType.fromHintText("Dynamic");
							}
						}
					}
				}
				// A written Dynamic destination admits unrelated case values. An
				// inferred Dynamic fallback still needs the original conflict checks.
				if (joinFailed
					&& expectedResult != null
					&& (expectedResult.isDynamic() || expectedResult.isVoid() || expectedResult.getSemanticKey() == "nominal:Any"))
					return expectedResult;
				// Empty array branches take the element type the complete branches share.
				if (joinFailed || out.hasUnknownComponent()) {
					final arrays = scope.getInference().completeArrayBranches(branchTypes, branchTerms, ctx.getIndex());
					if (arrays != null)
						out = arrays;
					else if (joinFailed)
						TyConditionalResult.checkSwitchArrayConflicts(branchTypes, ctx, pos);
				}
				out.isUnknown() ? TyType.fromHintText("Dynamic") : out;
			case ENew(_typePath, args):
				// The parsed constructor path may be an applied type such as
				// `Box<Int->Int>`. Resolve the structural hint so the exact
				// nominal identity and its arguments reach local facts together.
				final path = constructorPathType(_typePath, ctx, scope, pos, args, expr);
				final written = path.written;
				final owner = nominalInfoForType(ctx.getIndex(), written);
				final arity = owner == null ? 0 : TyNominalApplication.parameterIds(owner).length;
				final arityFailure = constructorArityFailure(ctx.getIndex(), owner, written, args, slot -> {
					// Only for the message; an argument that needs an expected type has none here.
					try
						inferExprType(args[slot], scope, ctx, pos, null)
					catch (_:TyperError)
						null;
				});
				if (arityFailure != null)
					throw new TyperError(ctx.getFilePath(),
						arityFailure == "Too many arguments" ? surplusArgumentPosition(ctx, pos, _typePath, args.length,
							constructorParameterLimit(ctx.getIndex(), owner)) : pos,
						arityFailure);
				final contexts = constructorArgumentContexts(_typePath, path.contextual, args, scope, ctx);
				final argumentTypes = [
					for (index in 0...args.length) {
						inferExprType(args[index], scope, ctx, pos, contexts[index]);
					}
				];
				final constructed = scope.getInference()
					.construct(expr, written, arity, path.omittedAliasParameters, TyConstructorArgumentDefaults.bounds(ctx.getIndex(), owner));
				if (!scope.getInference().constrainConstructor({
					expression: expr,
					provider: owner,
					argumentTypes: argumentTypes,
					environment: scope,
					index: ctx.getIndex(),
					score: (signature, parameters) -> overloadCandidateScore(signature, argumentTypes, args.length, parameters, ctx.getIndex())
				}))
					throw new TyperError(ctx.getFilePath(), pos, "generic constructor has no unique applicable declaration");
				// Constructor operands fix omitted arguments before an enclosing context
				// checks the result: Box<Float> = new Box(1) must not rewrite Box<Int>.
				if (expectedResult != null && !scope.getInference().constrain([expr], [expectedResult], scope, ctx.getIndex()))
					throw new TyperError(ctx.getFilePath(), pos, "generic constructor conflicts with its expected type");
				final applied = scope.getInference().expressionType(expr, constructed, scope);
				// Constructor parameters constrain omitted inputs just like ordinary
				// method parameters. Reuse the nearest declared owner's selection and
				// optional/rest alignment without traversing operand declarations again.
				final selectedConstructor = TypedConstructorPath.select(ctx.getIndex(), applied);
				final constructors = selectedConstructor == null ? [] : selectedConstructor.getOwner().instanceMethodCandidates("new");
				if (selectedConstructor != null
					&& ((args.length > 0 && hasEnumConstructorDefault(selectedConstructor, ctx.getIndex()))
						|| Lambda.exists(args, argument -> scope.getInference().canReceiveContext(argument, scope))))
					resolveMethodCall(selectedConstructor.getOwner(), "new", false, args, scope, ctx, pos, null, {
						expression: expr,
						type: selectedConstructor.getOwnerType()
					}, argumentTypes);
				validateClassArguments(applied, ctx, pos);
				// Later uses can still constrain omitted specialization arguments.
				// Check complete applications immediately, including macro type queries.
				if (ctx.getIndex() != null && (!applied.hasUnknownComponent() || scope.getInference().isSealed()))
					switch TyMultiTypeSelection.construction(ctx.getIndex(), applied, args, argumentTypes) {
						case Rejected(reason): throw new TyperError(ctx.getFilePath(), pos, reason);
						case Ordinary | Selected(_):
					}
				if (constructors.length == 1) {
					final signature = TyNominalApplication.signature(ctx.getIndex(), selectedConstructor.getOwner(), selectedConstructor.getOwnerType(),
						constructors[0]);
					TyBasicNullArgument.check(signature.getArgs(), signature.getArgOptional(), argumentTypes, ctx, pos);
				}
				applied;
			case EUnop(_op, _fixity, e):
				if (_op == Increment || _op == Decrement) {
					function hasApplicableValueUnaryOp(candidateType:TyType):Bool {
						if (ctx.getIndex() == null || candidateType == null)
							return false;
						final revealed = TyAliasExpansion.reveal(candidateType);
						if (revealed.isNullable())
							return false;
						final identity = revealed.getNominalIdentity();
						if (identity == null || ctx.getIndex().getAbstractByFullName(identity.getCanonicalName()) == null)
							return false;
						final selected = try {
							TyAbstractUnaryBinding.select(ctx.getIndex(), revealed, _op, _fixity, ctx.getFilePath(), pos);
						} catch (_:TyperError) {
							null;
						};
						if (selected == null)
							return false;
						final decl = selected.getDeclaration();
						return decl.getHasBody() && (decl.getIsStatic() || !decl.getIsInline());
					}
					// A parenthesized expression `(expr)++` is normally "Invalid assign",
					// except when `expr` evaluates to a non-null abstract with an applicable
					// static or non-inline unary `@:op(A++)`/`@:op(A--)` (invoked on the value
					// without writeback in Haxe 4.3.7).
					final parenthesizedAbstractOp = e.match(EParenthesized(_, _))
						&& ctx.getIndex() != null
						&& hasApplicableValueUnaryOp(inferExprType(e, scope.copyForInference(), ctx, pos));
					if (!parenthesizedAbstractOp)
						assertWritableLocal(e, scope, ctx, pos);
					// A declared indexed place follows the measured getter/step/setter schedule;
					// the completed outcome owns the static type (the setter's return type).
					// Exception: when a getter-only `@:arrayAccess` abstract has no indexed setter
					// and its read value is a non-null abstract with an applicable static or
					// non-inline unary `@:op(A++)`/`@:op(A--)`, Haxe 4.3.7 invokes that unary `@:op`
					// directly on the read expression.
					if (isDeclaredIndexedUpdatePlace(e, scope, ctx, pos)) {
						var getterOnlyUnaryOp = false;
						switch (e) {
							case EArrayAccess(idxReceiver, _) if (ctx.getIndex() != null):
								final recvType = TyAliasExpansion.revealNonNullable(inferExprType(idxReceiver, scope.copyForInference(), ctx, pos));
								final recvId = recvType.getNominalIdentity();
								final recvAbs = recvId == null ? null : ctx.getIndex().getAbstractByFullName(recvId.getCanonicalName());
								final hasSetter = recvAbs != null && recvAbs.getIndexedDeclarations().filter(d -> {
									final sig = d.getSignature();
									final arity = d.getIsStatic() ? 3 : 2;
									final opt = sig.getArgOptional();
									d.explicitArgumentCount() == arity
									&& (opt.length < arity || !opt[arity - 1]);
								}).length > 0;
								if (recvAbs != null && !hasSetter) getterOnlyUnaryOp = hasApplicableValueUnaryOp(inferExprType(e, scope.copyForInference(),
									ctx, pos));
							case _:
						}
						if (!getterOnlyUnaryOp) {
							// `++untyped b[i]` parses as an update of an untyped place. Upstream
							// increments the inlined getter place without a setter call, which
							// the declared update schedule does not model.
							if (e.match(EUntyped(_)))
								throw new TyperError(ctx.getFilePath(), pos,
									"Untyped prefix indexed increment/decrement is not yet supported (haxe_ocaml-9f5qd)");
							// The receiver is evaluated once for the getter and once for the setter.
							switch e {
								case EArrayAccess(receiver, _) if (!TypedIndexedUpdateLowering.repeatableReceiver(receiver)):
									throw new TyperError(ctx.getFilePath(), pos,
										"Indexed increment/decrement receiver declares locals or functions and cannot be evaluated twice (haxe_ocaml-rgmu4)");
								case _:
							}
							return selectIndexedUpdate(expr, scope, ctx, pos).getStaticType(scope);
						}
					}
				}
				final inner = inferExprType(e, scope, ctx, pos);
				final semanticIndex = ctx.getIndex();
				final isPropertyUpdate = (_op == Increment || _op == Decrement)
					&& semanticIndex != null
					&& inner.getNominalIdentity() != null
					&& semanticIndex.getAbstractByFullName(inner.getNominalIdentity().getCanonicalName()) != null
					&& accessorPropertyForAccess(e, scope, ctx, pos) != null;
				// Haxe 4.3.7 updates explicit properties through their getter/setter
				// contract; it does not select the abstract value's increment helper.
				final bound = isPropertyUpdate ? null : TyAbstractUnaryBinding.select(semanticIndex, inner, _op, _fixity, ctx.getFilePath(), pos);
				// Without a declared operator, `-` and `~` act through a `to Int` conversion.
				final viewedUnary = bound == null
					&& (_op == Negate || _op == BitwiseNot) ? TyAbstractPrimitiveOperation.unary(semanticIndex, inner) : null;
				if (viewedUnary != null && viewedUnary.failure != null)
					throw new TyperError(ctx.getFilePath(), pos, viewedUnary.failure);
				if (bound != null) {
					bound.getResultType();
				} else if (viewedUnary != null) {
					viewedUnary.result;
				} else {
					if (_op == LogicalNot) {
						if (_fixity == Postfix)
							throw new TyperError(ctx.getFilePath(), pos, "Invalid operator !");
						TyType.fromHintText("Bool");
					} else if (_op == Negate)
						inner.isNumeric() ? inner : TyType.unknown();
					else {
						// Haxe 4.3.7 accepts updates of `Null<Int>` and `Null<Float>` values,
						// including nested `Null<Null<Int>>` declarations, and types the update
						// itself as the underlying number: `var old = n++` gives `old:Int`.
						// Strict null-safety reports unsafe access later.
						final isUpdate = _op == Increment || _op == Decrement;
						final updatedNumber = isUpdate && inner.isNullable() ? TyAliasExpansion.revealNonNullable(inner) : null;
						final nullableNumber = updatedNumber != null && updatedNumber.isNumeric();
						if (isUpdate
							&& !isPropertyUpdate // Stage3 still models an abstract backing carrier as
							// `this` in a small compatibility subset. Its explicit
							// write-back is validated by the typed abstract lowering.
							&& !e.match(EThis)
							&& !inner.isNumeric()
							&& !nullableNumber
							&& !inner.isDynamic()
							&& !inner.isUnknown()
							&& !inner.isUnresolved())
							throw new TyperError(ctx.getFilePath(), pos, inner.getDisplay() + " should be Int");
						// Bitwise-not and other accepted increment/decrement operations keep
						// the operand type when no abstract operator overrides it.
						nullableNumber ? updatedNumber : inner;
					}
				}
			case EBinop(op, a, b):
				if (op == "??=") {
					assertWritableLocal(a, scope, ctx, pos);
					if (isDeclaredIndexedUpdatePlace(a, scope, ctx, pos))
						throw new TyperError(ctx.getFilePath(), pos, "Abstract indexed null-coalescing assignment is not yet supported (haxe_ocaml-rgmu4)");
				}
				switch (op) {
					case "is":
						inferExprType(a, scope, ctx, pos);
						if (TypedRuntimeTypeResolver.resolve(b, scope, ctx, TypeOperand) == null)
							throw new TyperError(ctx.getFilePath(), pos, "runtime type test requires a resolved target");
						TyType.fromHintText("Bool");
					case "??":
						final ta = inferExprType(a, scope, ctx, pos);
						// Supply the non-null left value as fallback context for contextual
						// literals (`[]`, `{}`, lambdas, enum/enum-abstract values), without
						// forcing sibling nominal fallbacks (`b ?? c`) against `B`.
						final leftContext = ta.isUnknown() || ta.isNullLiteral() ? null : ta.unwrapNull();
						final rightExpected = expectedResult != null ? expectedResult : (leftContext != null
							&& acceptsNullCoalesceFallbackContext(b, leftContext, ctx) ? leftContext : null);
						final tb = inferExprType(b, scope, ctx, pos, rightExpected);
						if (rightExpected == null
							&& leftContext != null
							&& !leftContext.isUnknown()
							&& !leftContext.isDynamic()
							&& !tb.isUnknown()
							&& !tb.isDynamic()
							&& !tb.isNullLiteral()
							&& !tb.isNoNormalCompletion()
							&& !scope.isUntypedContext()
							&& !TyFieldAssignment.explicitlyUntyped(b)
							&& TyConditionalResult.join(leftContext, tb, expectedResult, ctx.getIndex()) == null
							&& commonNominalSupertype(leftContext, tb, ctx.getIndex()) == null
							&& overloadArgScore(leftContext, tb, [], ctx.getIndex()) < 0
							&& overloadArgScore(tb, leftContext, [], ctx.getIndex()) < 0)
							throw new TyperError(ctx.getFilePath(), pos, "value " + tb.getDisplay() + " is not compatible with " + leftContext.getDisplay());
						inferNullCoalesceType(ta, tb, expectedResult, ctx.getIndex());
					case "??=":
						final ta = inferExprType(a, scope, ctx, pos);
						final leftContext = ta.isUnknown() || ta.isNullLiteral() ? null : ta.unwrapNull();
						final rightExpected = if (leftContext != null && acceptsNullCoalesceFallbackContext(b, leftContext, ctx)) {
							leftContext;
						} else if (expectedResult != null
							&& (leftContext == null || overloadArgScore(leftContext, expectedResult, [], ctx.getIndex()) >= 0)) {
							expectedResult;
						} else {
							null;
						};
						final tb = inferExprType(b, scope, ctx, pos, rightExpected);
						if (!scope.isUntypedContext()
							&& !TyFieldAssignment.explicitlyUntyped(b)
							&& leftContext != null
							&& !leftContext.isUnknown()
							&& !leftContext.isDynamic()
							&& !tb.isUnknown()
							&& !tb.isDynamic()
							&& !tb.isNoNormalCompletion()) {
							if (tb.isNullLiteral()) {
								if (TyBasicNullArgument.isStaticTarget(ctx)
									&& TyBasicNullArgument.requiresValue(ta, false, ctx.getIndex()))
									throw TyBasicNullArgument.staticPlatformError(ta, ctx, pos);
							} else if (!TyValueCompatibility.accepts(ctx.getIndex(), leftContext, tb, b)
								&& overloadArgScore(leftContext, tb, [], ctx.getIndex()) < 0) {
								throw new TyperError(ctx.getFilePath(), pos, "value " + tb.getDisplay() + " is not compatible with " + ta.getDisplay());
							}
						}
						switch (a) {
							case EIdent(name) if (!tb.isUnknown() && !tb.isNullLiteral() && !tb.isNoNormalCompletion()):
								final sym = scope.resolveSymbol(name);
								if (sym != null) {
									if ((sym.getType().isUnknown() || sym.getType().isNullLiteral())
										&& scope.getInference().sourceTerm(a, scope) == null) {
										final retainedTerm = scope.getInference().sourceTerm(b, scope);
										final assignedTerm = retainedTerm != null ? retainedTerm : scope.getInference().literalTerm(b, tb, scope);
										if (assignedTerm != null)
											scope.getInference().recordLocal(sym, assignedTerm);
									}
									if (scope.getInference().sourceTerm(a, scope) != null) {
										final inferred = scope.getInference().expressionType(a, sym.getType(), scope);
										if (inferred.hasUnknownComponent()) {
											final constrained = TyAliasExpansion.revealNonNullable(inferred)
												.isAnonymous() ? scope.getInference()
												.assignStructuralLocal(a, b, tb, scope,
													ctx.getIndex()) : (tb.hasUnknownComponent() ? scope.getInference()
														.linkAssignedTerm(a, b, tb, scope) : scope.getInference().constrain([a], [tb], scope, ctx.getIndex()));
											if (!constrained)
												throw new TyperError(ctx.getFilePath(), pos, "assignment conflicts with inferred generic result");
										}
									}
									if (ta.isNullLiteral()) {
										final updated = assignedLocalType(sym.getType(), tb);
										if (updated != null) {
											if (updated.getSemanticKey() != sym.getType().getSemanticKey())
												scope.getInference().noteLocalBindingChange();
											sym.setType(updated);
										}
									}
								}
							case _:
						}
						inferNullCoalesceType(ta, tb, expectedResult, ctx.getIndex());
					case "=":
						assertWritableLocal(a, scope, ctx, pos);
						var indexedDestination:Null<TyType> = null;
						switch a {
							case EArrayAccess(receiver, subscript):
								final receiverType = inferExprType(receiver, scope, ctx, pos);
								final indexed = resolveIndexedAccess(expr, receiver, subscript, b, receiverType, scope, ctx, pos, expectedResult);
								if (indexed != null)
									return indexed.type;
								indexedDestination = ordinaryIndexedElement(a, receiver, subscript, receiverType, scope, ctx, pos);
							case EUntyped(place = EArrayAccess(receiver, subscript)):
								// HxParser binds `untyped b[i] = v` as `(untyped b[i]) = v`; upstream
								// applies `untyped` to the whole assignment. Either way the write
								// selects the declared setter, and only the result is unconstrained.
								final indexed = scope.withUntyped(() -> {
									final receiverType = inferExprType(receiver, scope, ctx, pos);
									final selected = resolveIndexedAccess(expr, receiver, subscript, b, receiverType, scope, ctx, pos);
									if (selected == null)
										ordinaryIndexedElement(place, receiver, subscript, receiverType, scope, ctx, pos);
									return selected;
								});
								// The setter-selected result is keyed on the whole assignment, so
								// a call argument, local or outer assignment that consumes it reads
								// this term. Without a declared setter the place is the raw wrapper.
								if (indexed != null)
									return scope.getInference().untypedResult(expr);
								indexedDestination = scope.getInference().untypedResult(a);
							case _:
						}
						// Assignment as expression.
						final destination = indexedDestination == null ? inferExprType(a, scope, ctx, pos) : indexedDestination;
						// A local declared as bare `null` is a nullable monomorph in Haxe 4.3.7: it
						// gives the value no context (`var args = null; args = new Array();`,
						// haxe.rtti.XmlParser). The value then supplies the local's type.
						final rhs = inferExprType(b, scope, ctx, pos, destination.isNullLiteral() ? null : destination);
						if (a.match(EArrayAccess(_, _))
							&& destination.hasUnknownComponent()
							&& scope.getInference().canReceiveContext(a, scope)
							&& !scope.isUntypedContext()
							&& !TyFieldAssignment.explicitlyUntyped(b)
							&& !scope.getInference().constrain([a], [rhs], scope, ctx.getIndex()))
							throw new TyperError(ctx.getFilePath(), pos, "indexed assignment conflicts with inferred element type");
						if (a.match(EArrayAccess(_, _))
							&& !scope.isUntypedContext()
							&& !TyFieldAssignment.explicitlyUntyped(b)
							&& !destination.hasUnknownComponent()
							&& !rhs.hasUnknownComponent()
							&& !TyValueCompatibility.accepts(ctx.getIndex(), destination, rhs, b))
							throw new TyperError(ctx.getFilePath(), pos,
								"assigned type "
								+ rhs.getDisplay()
								+ " is not compatible with indexed element "
								+ destination.getDisplay());
						switch a {
							case EArrayAccess(arrayReceiver, _)
								if (destination.hasUnknownComponent() && !scope.isUntypedContext() && !TyFieldAssignment.explicitlyUntyped(b)):
								observeOpenNominalArrayWrite(arrayReceiver, rhs, scope, ctx, pos);
							case _:
						}
						if (a.match(EField(_, _)) && destination.hasUnknownComponent() && !scope.isUntypedContext())
							scope.getInference().constrainAssignedField(a, b, rhs, scope, ctx.getIndex());
						final assignedField = resolveFieldDeclaration(a, scope, ctx, pos);
						var effectiveDestination = destination;
						if (assignedField != null && effectiveDestination.isUnknown() && !TyFieldAssignment.explicitlyUntyped(b)) {
							final refined = observeNullInitializedField(a, assignedField, rhs, scope, ctx, false);
							if (refined != null)
								effectiveDestination = refined;
						}
						final fieldName = assignedField == null ? dynamicMemberWriteName(a, scope, ctx, pos) : assignedField.getCanonicalKey();
						TyFieldAssignment.check({
							fieldName: fieldName,
							expected: effectiveDestination,
							actual: rhs,
							expression: b,
							index: ctx.getIndex(),
							filePath: ctx.getFilePath(),
							position: pos,
							unchecked: scope.isUntypedContext()
						});
						if (fieldName != null)
							return effectiveDestination;
						switch (a) {
							case EIdent(name):
								final sym = scope.resolveSymbol(name);
								if (sym != null) {
									final refined = scope.caseOverride(sym.getType());
									final storage = refined ?? sym.getType();
									// The first assignment to an unannotated local that is
									// uninitialized or only `null` must retain the RHS inference
									// identity, just as an initializer does. Later uses constrain
									// that same term.
									if ((storage.isUnknown() || storage.isNullLiteral())
										&& scope.getInference().sourceTerm(a, scope) == null) {
										final retainedTerm = scope.getInference().sourceTerm(b, scope);
										final assignedTerm = retainedTerm != null ? retainedTerm : scope.getInference().literalTerm(b, rhs, scope);
										if (assignedTerm != null)
											scope.getInference().recordLocal(sym, assignedTerm);
									}
									if (scope.getInference().sourceTerm(a, scope) != null) {
										final inferred = scope.caseType(scope.getInference().expressionType(a, storage, scope));
										// A value that still has unknown parts shares its own term, so its
										// variables (such as `new Array()`'s element) reach the destination.
										// For an anonymous-record local (`var x = {a: [], b: 1}`), constrain
										// in the true assignment direction (`rhs <: x`) so width subtyping
										// accepts extra fields on `rhs` while binding `x`'s open fields.
										final compatible = if (inferred.hasUnknownComponent()) {
											TyAliasExpansion.revealNonNullable(inferred)
												.isAnonymous() ? scope.getInference()
												.assignStructuralLocal(a, b, rhs, scope,
													ctx.getIndex()) : (rhs.hasUnknownComponent() ? scope.getInference()
														.linkAssignedTerm(a, b, rhs,
															scope) : scope.getInference().constrain([a], [rhs], scope, ctx.getIndex()));
										} else {
											overloadArgScore(inferred, rhs, [], ctx.getIndex()) >= 0;
										};
										if (!compatible)
											throw new TyperError(ctx.getFilePath(), pos, "assignment conflicts with inferred generic result");
									}
									final u = assignedLocalType(storage, rhs);
									if (u == null) {
										if (refined != null || isStrict()) {
											throw new TyperError(ctx.getFilePath(), pos,
												"assigned type " + rhs + " is not compatible with local " + name + ":" + storage);
										}
										// An already-known local type remains the semantic contract
										// in permissive bring-up mode. Conversion typing is incomplete,
										// so widening it to Dynamic here would erase exact written or
										// inferred facts before a backend can apply the required
										// assignment conversion.
										//
										// Haxe types `local = value` as the local's type (after the
										// value's conversion), not the value's: `(ratio = 5)` with
										// `ratio:Float` is a Float. A local whose type is still unknown, or
										// only the type of a bare `null` initializer, keeps the value's type.
										(storage.isUnknown() || storage.isNullLiteral()) ? rhs : storage;
									} else {
										// An assignment used as a value has the local's type, as in Haxe.
										if (refined == null) {
											if (u.getSemanticKey() != storage.getSemanticKey())
												scope.getInference().noteLocalBindingChange();
											sym.setType(u);
										}
										(u.isUnknown() || u.isNullLiteral()) ? rhs : u;
									}
								} else {
									rhs;
								}
							// An element or other place: the assignment has the place's type.
							case _:
								destination.hasUnknownComponent() ? rhs : destination;
						}
					case _ if (HxBinaryOperatorTools.isCompoundAssignment(op)):
						assertWritableLocal(a, scope, ctx, pos);
						if (isDeclaredIndexedUpdatePlace(a, scope, ctx, pos)) {
							if (!a.match(EUntyped(_)))
								return selectIndexedUpdate(expr, scope, ctx, pos).getStaticType(scope);
							// `untyped b[i] += v` parses as `(untyped b[i]) += v`; upstream applies
							// `untyped` to the whole update. The getter, step and setter are still
							// selected and checked, in the untyped scope; only the result is open.
							scope.withUntyped(() -> selectIndexedUpdate(expr, scope, ctx, pos).getStaticType(scope));
							return scope.getInference().untypedResult(expr);
						}
						final leftType = inferExprType(a, scope, ctx, pos);
						final rightType = inferExprType(b, scope, ctx, pos);
						final bound = try TyAbstractBinaryBinding.select(ctx.getIndex(), leftType, rightType, op, ctx.getFilePath(),
							pos) catch (error:TyperError) {
							// Report a failed abstract lookup with a numeric value as upstream does.
							final reworded = !scope.isUntypedContext()
								&& StringTools.startsWith(error.getMessage(),
									"No applicable abstract binary operator ") ? TyCompoundAssignmentKinds.abstractFailure(op, leftType, rightType,
									ctx.getIndex()) : null;
							throw reworded == null ? error : new TyperError(ctx.getFilePath(), pos, reworded);
						};
						// Inside `untyped`, upstream does not report these kind errors.
						final kindFailure = bound == null
							&& !scope.isUntypedContext() ? compoundKindFailure(op, leftType, rightType, ctx.getIndex()) : null;
						if (kindFailure != null)
							throw new TyperError(ctx.getFilePath(), pos, kindFailure);
						if (bound != null) {
							bound.getRequiresWriteback() ? leftType : bound.getOperatorInfo().getResultType();
						} else {
							// `count += 1.5` and `count /= 2` would store a Float into an Int place.
							// Inside `untyped`, upstream accepts them, as for the kind errors above.
							if (!scope.isUntypedContext()
								&& leftType.unwrapNull().getSemanticKey() == "primitive:Int"
								&& (op == "/="
									|| ((op == "+=" || op == "-=" || op == "*=" || op == "%=")
										&& rightType.unwrapNull().getSemanticKey() == "primitive:Float")))
								throw new TyperError(ctx.getFilePath(), pos, "Float should be Int");
							switch (a) {
								case EIdent(name):
									final symbol = scope.resolveSymbol(name);
									if (symbol != null) {
										final unified = assignedLocalType(symbol.getType(), rightType);
										if (unified != null) {
											if (unified.getSemanticKey() != symbol.getType().getSemanticKey())
												scope.getInference().noteLocalBindingChange();
											symbol.setType(unified);
										}
									}
								case _:
							}
							leftType;
						}
					case "==" | "!=" | "<" | "<=" | ">" | ">=":
						final leftType = inferExprType(a, scope, ctx, pos);
						final rightExpected = TyContextualEnumContext.comparisonRightExpected(b, leftType, scope, ctx);
						final rightType = inferExprType(b, scope, ctx, pos, rightExpected);
						final bound = TyAbstractBinaryBinding.select(ctx.getIndex(), leftType, rightType, op, ctx.getFilePath(), pos);
						// A result annotation may expose a scalar even though the call
						// accepted null while its generic input was still open.
						if (bound == null
							&& (op == "==" || op == "!=")
							&& leftType.isNullLiteral() != rightType.isNullLiteral()
							&& TyBasicNullArgument.isStaticTarget(ctx)) {
							final other = leftType.isNullLiteral() ? rightType : leftType;
							if (TyBasicNullArgument.requiresValue(other, false, ctx.getIndex()))
								throw TyBasicNullArgument.staticPlatformError(other, ctx, pos);
						}
						// Builtin comparison binds unresolved inputs, as in Haxe 4.3.7, including the inner
						// type of an input that `value == null` made `Null<fresh>` (`x < 3` gives Null<Int>).
						if (bound == null && (leftType.isOpenValue() || rightType.isOpenValue()))
							TyComparisonOperandInference.constrain({
								left: a,
								right: b,
								leftType: leftType,
								rightType: rightType,
								ordering: op != "==" && op != "!=",
								scope: scope,
								index: ctx.getIndex(),
								filePath: ctx.getFilePath(),
								position: pos
							});
						bound == null ? TyType.fromHintText("Bool") : bound.getOperatorInfo().getResultType();
					case "&&" | "||":
						inferExprType(a, scope, ctx, pos);
						inferExprType(b, scope, ctx, pos);
						TyType.fromHintText("Bool");
					case "&" | "|" | "^" | "<<" | ">>" | ">>>":
						final ta = inferExprType(a, scope, ctx, pos);
						final tb = inferExprType(b, scope, ctx, pos);
						final bound = TyAbstractBinaryBinding.select(ctx.getIndex(), ta, tb, op, ctx.getFilePath(), pos);
						// Without a declared operator, one abstract operand may act through its `to` primitive.
						final viewed = bound == null ? TyAbstractPrimitiveOperation.operation(ctx.getIndex(), op, ta, tb) : null;
						if (viewed != null && viewed.failure != null)
							throw new TyperError(ctx.getFilePath(), pos, viewed.failure);
						if (bound != null) {
							bound.getOperatorInfo().getResultType();
						} else {
							TyBitwiseOperandInference.constrain({
								sources: [a, b],
								types: [ta, tb],
								scope: scope,
								index: ctx.getIndex(),
								filePath: ctx.getFilePath(),
								position: pos
							});
							viewed != null ? viewed.result : (ta.getDisplay() == "Bool" && tb.getDisplay() == "Bool") ? TyType.fromHintText("Bool") : TyType.fromHintText("Int");
						}
					case "+":
						final operands = TyAdditionOperandInference.constrain({
							left: a,
							right: b,
							leftType: inferExprType(a, scope, ctx, pos),
							rightType: inferExprType(b, scope, ctx, pos),
							scope: scope,
							index: ctx.getIndex(),
							filePath: ctx.getFilePath(),
							position: pos
						});
						final ta = operands.left;
						final tb = operands.right;
						final bound = TyAbstractBinaryBinding.select(ctx.getIndex(), ta, tb, op, ctx.getFilePath(), pos);
						// Without a declared operator, one abstract operand may act through its `to` primitive.
						final viewed = bound == null ? TyAbstractPrimitiveOperation.operation(ctx.getIndex(), op, ta, tb) : null;
						if (viewed != null && viewed.failure != null)
							throw new TyperError(ctx.getFilePath(), pos, viewed.failure);
						if (bound != null) {
							bound.getOperatorInfo().getResultType();
						} else if (viewed != null) {
							viewed.result;
						} else if (ta.getDisplay() == "String" || tb.getDisplay() == "String") {
							TyType.fromHintText("String");
						} else if (ta.isDynamic() || tb.isDynamic()) {
							// Dynamic addition keeps a runtime-selected result category. It is
							// not an unresolved type hole that a callback may silently erase.
							TyType.fromHintText("Dynamic");
						} else {
							final integer = TyNullableIntegerResult.result(ta, tb);
							// Arithmetic reads a nullable operand's value: `Null<Float> + 1` is Float.
							final u = integer == null ? TyType.unify(ta.unwrapNull(), tb.unwrapNull()) : integer;
							u != null
							&& u.isNumeric() ? u : TyType.unknown();
						}
					case "-" | "*" | "/" | "%":
						final inferredLeft = inferExprType(a, scope, ctx, pos);
						final inferredRight = inferExprType(b, scope, ctx, pos);
						final bound = TyAbstractBinaryBinding.select(ctx.getIndex(), inferredLeft, inferredRight, op, ctx.getFilePath(), pos);
						// Without a declared operator, one abstract operand may act through its `to` primitive.
						final viewed = bound == null ? TyAbstractPrimitiveOperation.operation(ctx.getIndex(), op, inferredLeft, inferredRight) : null;
						if (viewed != null && viewed.failure != null)
							throw new TyperError(ctx.getFilePath(), pos, viewed.failure);
						// Builtin arithmetic binds unresolved inputs to Int, as in Haxe 4.3.7.
						final operands = bound != null
							|| viewed != null ? {left: inferredLeft, right: inferredRight} : TyArithmeticOperandInference.constrain({
								left: a,
								right: b,
								leftType: inferredLeft,
								rightType: inferredRight,
								scope: scope,
								index: ctx.getIndex(),
								filePath: ctx.getFilePath(),
								position: pos
							});
						final ta = operands.left;
						final tb = operands.right;
						if (bound != null) bound.getOperatorInfo().getResultType(); else if (viewed != null) viewed.result; else {
							final integer = op == "/" ? null : TyNullableIntegerResult.result(ta, tb);
							final unified = integer == null ? TyType.unify(ta.unwrapNull(), tb.unwrapNull()) : integer;
							// A Dynamic operand of `- * / %` gives Float in Haxe (`boxed * 2` is a
							// Float), unlike `+`, which stays Dynamic because it may concatenate.
							final dynamicOperand = (ta.unwrapNull().isDynamic()
								&& (tb.unwrapNull().isDynamic() || tb.unwrapNull().isNumeric()))
								|| (tb.unwrapNull().isDynamic() && ta.unwrapNull().isNumeric());
							// Haxe division always produces Float, also for two Int operands (`7 / 2` is 3.5).
							if (dynamicOperand)
								TyType.fromHintText("Float"); else unified != null && unified.isNumeric() ? (op == "/" ? TyType.fromHintText("Float") : unified) : TyType.unknown();
						}
					case "in":
						final leftType = inferExprType(a, scope, ctx, pos);
						final rightType = inferExprType(b, scope, ctx, pos);
						final bound = TyAbstractBinaryBinding.select(ctx.getIndex(), leftType, rightType, op, ctx.getFilePath(), pos);
						if (bound != null) bound.getOperatorInfo()
							.getResultType(); else if (ctx.getIndex() != null) throw new TyperError(ctx.getFilePath(), pos,
							"Unexpected in"); else TyType.fromHintText("Bool");
					case _:
						inferExprType(a, scope, ctx, pos);
						inferExprType(b, scope, ctx, pos);
						TyType.unknown();
				}
			case ETernary(cond, thenExpr, elseExpr):
				inferExprType(cond, scope, ctx, pos);
				var t1 = inferExprType(thenExpr, scope, ctx, pos, expectedResult);
				final term1 = scope.getInference().sourceTerm(thenExpr, scope);
				var t2 = inferExprType(elseExpr, scope, ctx, pos, expectedResult);
				final term2 = scope.getInference().sourceTerm(elseExpr, scope);
				// Upstream joins the branches (`unify_min`), so an open branch takes the
				// other branch's type: `flag ? "a" : fallback` makes `fallback` a String.
				if (joinOpenConditionalBranch(elseExpr, t2, t1, scope, ctx))
					t2 = t1;
				else if (joinOpenConditionalBranch(thenExpr, t1, t2, scope, ctx))
					t1 = t2;
				final inferred = scope.getInference().conditionalArrayResult(expr, t1, term1, t2, term2, ctx.getIndex());
				final u = inferred == null ? TyConditionalResult.join(t1, t2, expectedResult,
					ctx.getIndex(), TypedAnonymousLiteral.isAllLiterals(thenExpr) && TypedAnonymousLiteral.isAllLiterals(elseExpr)) : inferred;
				if (u == null && (expectedResult == null || !expectedResult.isVoid()))
					TyConditionalResult.checkArrayConflict(t1, t2, ctx, pos);
				u == null ? TyType.fromHintText("Dynamic") : u;
			case EAnon(names, values):
				TypedAnonymousLiteral.infer({
					names: names,
					values: values,
					expected: TyImplicitConversionPlan.recordContext(ctx.getIndex(), expectedResult),
					typeExpression: (value, expected) -> inferExprType(value, scope, ctx, pos, expected),
					// Assignment has a direction: overload ranking alone permits
					// numeric narrowing that a written field type must reject.
					accepts: (expected, actual) -> switch TyAssignmentCompatibility.classify(expected, actual, Unchecked) {
						case Compatible: true;
						case Incompatible: false;
						case Unknown: overloadArgScore(expected, actual, [],
								ctx.getIndex()) >= 0 || (actual.isNullLiteral() && TyNullArgument.acceptsLiteral(expected, ctx.getIndex()));
					},
					filePath: ctx.getFilePath(),
					position: pos
				});
			case EArrayComprehension(name, iterable, guardExpr, yieldExpr):
				// Bring-up: type the iterable and bind the loop variable for the yield expression.
				final itTy = inferExprType(iterable, scope, ctx, pos);
				final elemTy = arrayElementType(itTy);
				scope.enterLexicalScope();
				scope.declareLocal(name, (elemTy != null && !elemTy.isUnknown()) ? elemTy : TyType.fromHintText("Dynamic"), ComprehensionVariable);
				if (guardExpr != null)
					inferExprType(guardExpr, scope, ctx, pos);
				inferExprType(yieldExpr, scope, ctx, pos);
				scope.exitLexicalScope();
				TyType.fromHintText("Array<Dynamic>");
			case EArrayDecl(values):
				// An enum constructor's payload literal (`[items]`) can see a recursive
				// typedef expanded on one side and as its alias on the other.
				// A subclass or implementing element fits a class or interface element type, as
				// upstream unifies an instance with its declared ancestors (haxe_ocaml-h9hun).
				final acceptsAncestor = (expected:TyType, actual:TyType) -> {
					final target = expected.unwrapNull();
					final identity = target.getNominalIdentity();
					final ancestor = identity == null ? null : TyNominalAncestor.view(ctx.getIndex(), actual.unwrapNull(), identity);
					ancestor != null
					&& ancestor.getSemanticKey() == target.getSemanticKey();
				};
				final acceptsArrayElement = (expected:TyType,
					actual:TyType) -> actual.isDynamic()
						|| TyAssignmentCompatibility.sameType(expected, actual)
						|| acceptsAncestor(expected, actual)
						|| TyFunctionConstraint.accepts(expected.unwrapNull(), actual)
						|| TyStructuralArgument.compatibility(ctx.getIndex(), expected, actual) == Compatible
						|| TyImplicitConversionPlan.select(ctx.getIndex(), expected.unwrapNull(), actual.unwrapNull()) != null
						|| TyAbstractMethodConversion.select(ctx.getIndex(), expected, actual) != null
						|| (actual.isNullLiteral() && TyNullArgument.acceptsLiteral(expected, ctx.getIndex()));
				// As with repeated Map.set calls, the first yield fixes the key and value slots.
				var mapYield:Null<TyType> = null;
				final comprehension = TyArrayComprehension.infer({
					values: values,
					expected: expectedResult,
					scope: scope,
					filePath: ctx.getFilePath(),
					position: pos,
					index: ctx.getIndex(),
					probeExpression: (probeScope, value) -> inferExprType(value, probeScope, ctx, pos),
					typeExpression: (value, expected) -> inferExprType(value, scope, ctx, pos, expected),
					accepts: acceptsArrayElement,
					typeMapEntry: entry -> {
						final map = TypedMapLiteral.infer({
							values: [entry],
							expected: mapYield,
							typeExpression: (value, expected) -> inferExprType(value, scope, ctx, pos, expected),
							accepts: (expected,
								actual) -> actual.isDynamic()
									|| TyImplicitConversionPlan.select(ctx.getIndex(), expected.unwrapNull(), actual.unwrapNull()) != null
									|| TyAbstractMethodConversion.select(ctx.getIndex(), expected, actual) != null
									|| (actual.isNullLiteral() && TyNullArgument.acceptsLiteral(expected, ctx.getIndex())),
							resolveProvider: () -> ctx.resolveType("haxe.ds.Map"),
							filePath: ctx.getFilePath(),
							position: pos
						});
						if (map == null)
							throw "map comprehension requires an authored arrow entry";
						mapYield = map;
						return map;
					},
					resolveArray: element -> resolveTypeInContext(TyType.unresolved("Array", [element]), ctx)
				});
				if (comprehension != null) {
					// A destination type cannot retroactively convert the keys already inserted.
					final target = mapYield == null ? null : TypedMapLiteral.context(expectedResult);
					final yielded = target == null ? null : TypedMapLiteral.context(comprehension);
					if (target != null
						&& yielded != null
						&& TyAbstractMethodConversion.select(ctx.getIndex(), target.key, yielded.key) != null)
						throw new TyperError(ctx.getFilePath(), pos, yielded.key.getDisplay() + " should be " + target.key.getDisplay());
					if (TypedArrayLiteral.elementType(expectedResult) != null && TypedArrayLiteral.elementType(comprehension) != null)
						return scope.getInference()
							.isSealed() ? scope.getInference()
							.expressionType(expr, expectedResult.unwrapNull(), scope) : scope.getInference()
							.contextualCollection(expr, expectedResult.unwrapNull());
					return comprehension;
				}
				final contextual = TypedCollectionExpectation.select(expr, expectedResult);
				if (contextual != null)
					return scope.getInference().contextualCollection(expr, contextual);
				if (values.length == 0) {
					final array = ctx.resolveType("Array");
					if (array != null)
						return scope.getInference().inferredArray(expr, array.getIdentity());
				}
				final mapType = TypedMapLiteral.infer({
					values: values,
					expected: expectedResult,
					typeExpression: (value, expected) -> inferExprType(value, scope, ctx, pos, expected),
					accepts: (expected,
						actual) -> actual.isDynamic()
							|| TyFunctionConstraint.accepts(expected, actual)
							|| TyImplicitConversionPlan.select(ctx.getIndex(), expected.unwrapNull(), actual.unwrapNull()) != null
							|| TyAbstractMethodConversion.select(ctx.getIndex(), expected, actual) != null
							|| (actual.isNullLiteral() && TyNullArgument.acceptsLiteral(expected, ctx.getIndex())),
					resolveProvider: () -> ctx.resolveType("haxe.ds.Map"),
					filePath: ctx.getFilePath(),
					position: pos
				});
				if (mapType != null)
					return mapType;
				final contextualArray = TypedArrayLiteral.infer({
					values: values,
					expected: expectedResult,
					typeExpression: (value, expected) -> inferExprType(value, scope, ctx, pos, expected),
					accepts: acceptsArrayElement,
					filePath: ctx.getFilePath(),
					position: pos
				});
				if (contextualArray != null) {
					// Replayed calls no longer have their initial parameter context.
					// Checked children cannot reconstruct optional storage fields or
					// reference types supplied by the selected parameter context.
					// Generated enum payload arrays first receive context during sealed
					// body construction; validate them without publishing new facts.
					return scope.getInference()
						.isSealed() ? scope.getInference()
						.expressionType(expr, contextualArray, scope) : scope.getInference()
						.contextualCollection(expr, contextualArray);
				}
				if (TypedArrayLiteral.isNullOnly(values)) {
					final array = ctx.resolveType("Array");
					if (array != null)
						return scope.getInference().inferredArray(expr, array.getIdentity(), true);
				}
				var elem:TyType = TyType.unknown();
				var saw = false;
				var fresh = true;
				for (v in values) {
					fresh = fresh && TypedAnonymousLiteral.isAllLiterals(v);
					final vt = inferExprType(v, scope, ctx, pos);
					if (!saw) {
						saw = true;
						elem = vt;
						continue;
					}
					final u = TyConditionalResult.minimum(elem, vt, ctx.getIndex(), fresh);
					if (u == null) {
						// Synthetic enum bodies pack unrelated constructor arguments into one array.
						if ((expectedResult == null || expectedResult.isUnknown()) && ctx.currentClass()?.getIsEnum() != true)
							TyConditionalResult.checkRecordConflict(elem, vt, ctx, pos);
						elem = TyType.fromHintText("Dynamic");
						break;
					}
					elem = u;
				}
				if (!saw)
					elem = TyType.fromHintText("Dynamic");
				// Preserve the inferred element object: display text cannot carry
				// structural fields or exact generic binder identity. Resolve the
				// Array provider without reparsing those already-typed facts.
				resolveTypeInContext(TyType.unresolved("Array", [elem]), ctx);
			case EArrayAccess(array, index):
				final arrayType = inferExprType(array, scope, ctx, pos);
				final indexed = resolveIndexedAccess(expr, array, index, null, arrayType, scope, ctx, pos, expectedResult);
				if (indexed != null)
					return indexed.type;
				ordinaryIndexedElement(expr, array, index, arrayType, scope, ctx, pos);
			case ERange(start, end):
				for (bound in [start, end]) {
					final actual = inferExprType(bound, scope, ctx, pos, TyType.fromHintText("Int"));
					if (TyAssignmentCompatibility.classify(TyType.fromHintText("Int"), actual, Unchecked) == Incompatible)
						throw new TyperError(ctx.getFilePath(), pos, actual.getDisplay() + " should be Int for a range bound");
				}
				final provider = ctx.resolveCoreProvider("IntIterator");
				if (provider == null)
					throw new TyperError(ctx.getFilePath(), pos, "interval requires its core IntIterator declaration");
				TyType.nominal(new TyNominalTypeId(provider.getFullName()), []);
			case ECheckType(operand, typeHint):
				final hinted = typeFromHintInContext(typeHint, ctx, scope, pos);
				final inner = inferExprType(operand, scope, ctx, pos, hinted);
				// A type annotation can name Void on a null literal or a call with no
				// result. Neither expression supplies a value for an assignment.
				final voidAnnotation = hinted.isVoid() && (inner.isNullLiteral() || inner.isVoid());
				if (!scope.isUntypedContext()
					&& !voidAnnotation
					&& !TyFieldAssignment.explicitlyUntyped(operand)
					&& !hinted.hasUnknownComponent()
					&& !inner.hasUnknownComponent()
					&& !TyValueCompatibility.accepts(ctx.getIndex(), hinted, inner, operand))
					throw new TyperError(ctx.getFilePath(), pos, inner.getDisplay() + " should be " + hinted.getDisplay());
				hinted;
			case ECast(operand, typeHint):
				final hinted = typeFromHintInContext(typeHint, ctx, scope, pos);
				final inner = switch (operand) {
					case ELambda(names, body, signature) if (hinted.isFunction() && hinted.getFunctionArguments().length == names.length):
						inferLambdaType(names, body, hinted.getFunctionArguments(), scope, ctx, pos, signature);
					case ESourceFunction(facts, body, defaults, sourcePosition):
						inferSourceFunctionType(operand, facts, body, defaults, scope, ctx, sourcePosition, hinted);
					case _: inferExprType(operand, scope, ctx, pos);
				}; // An unchecked cast changes the result's contextual type, never the operand's type.
				// Written cast hints retain their own contract, independently of the destination.
				typeHint.length == 0 ? scope.getInference().uncheckedCastResult(expr) : hinted.isUnknown() ? inner : hinted;
			case EUntyped(inner):
				scope.withUntyped(() -> inferExprType(inner, scope, ctx, pos));
				// The wrapper has its own result variable, even when its operand has
				// a known type. Upstream permits the surrounding use to constrain it.
				scope.getInference().untypedResult(expr);
			case EUnsupported(_):
				TyType.unknown();
		}
	}
}
