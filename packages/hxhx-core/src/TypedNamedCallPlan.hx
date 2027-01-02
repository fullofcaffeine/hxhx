/** Prepare source-aligned contexts from the winning method order, then validate converted operands exactly once. */
class TypedNamedCallPlan {
	final declaration:TyDeclarationInfo;
	final signature:TyFunSig;
	final order:TyMethodArgumentOrder;
	final parameterTypes:Array<TyType>;
	final sources:Array<HxExpr>;
	final index:TyperIndex;
	final extensionProvider:Null<TyNominalTypeId>;
	final staticClassSources:Null<Array<Bool>>;
	final staticTarget:Bool;

	public function new(input:{
		declaration:TyDeclarationInfo,
		signature:TyFunSig,
		order:TyMethodArgumentOrder,
		parameters:Array<TyType>,
		sources:Array<HxExpr>,
		index:TyperIndex,
		extensionProvider:Null<TyNominalTypeId>,
		?staticClassSources:Array<Bool>,
		?staticTarget:Bool
	}) {
		declaration = input.declaration;
		signature = input.signature;
		order = input.extensionProvider == null ? input.order : input.order.withoutReceiver();
		parameterTypes = input.extensionProvider == null ? input.parameters.copy() : input.parameters.slice(1);
		sources = input.sources.copy();
		index = input.index;
		extensionProvider = input.extensionProvider;
		staticClassSources = input.staticClassSources == null ? null : input.staticClassSources.copy();
		staticTarget = input.staticTarget ?? true;
	}

	/**
		At sealed replay, a still-open input forwarded to another omitted input
		uses the same invocation-only Dynamic view as stock Haxe. The declaration
		keeps its inference variable for later callers. An unknown type alone
		never authorizes the conversion in TypedOmittedInputContext.
	**/
	public function getExpectedArguments(?environment:TyFunctionEnv):Array<TyType> {
		final contexts = order.sourceContexts(parameterTypes);
		if (environment != null)
			for (i in 0...contexts.length)
				if (contexts[i].isUnknown() && environment.getInference().isUnresolvedInput(sources[i], environment)) {
					final slot = order.parameterIndex(i) + (extensionProvider == null ? 0 : 1);
					if (!signature.getArgRest()[slot]
						&& signature.getArgs()[slot].isUnknown()
						&& TyMethodInputState.omitted(declaration, slot))
						contexts[i] = TyType.fromHintText("Dynamic");
				}
		return contexts;
	}

	/**
		Close unbound method-generic parameters with `Dynamic` when a supplied operand carries
		`Dynamic` evidence (`Enum<Dynamic>`, `Array<Dynamic>`, `Wrapped<Array<Dynamic>>`), including
		for omitted optional parameters of the same generic declaration (`Lambda.count(w)` with
		omitted `pred`). Running this before `TypedNamedCallPlan` construction ensures argument
		conversion projection (such as abstract-to-structure views) sees the closed parameter type.
	**/
	public static function closeDynamicMethodParameters(declaration:TyDeclarationInfo, signature:TyFunSig, slots:Array<TyCallArgumentSlot>,
			actualTypes:Array<TyType>, parameters:Array<TyType>, index:TyperIndex, extensionOffset:Int = 0):Void {
		final owned = declaration.getTypeParameterIds();
		if (owned.length == 0)
			return;
		final declared = TyCallableSignature.fromDeclaration(declaration, signature).getParameters().slice(extensionOffset);
		if (declared.length != parameters.length || slots.length != declared.length)
			return;
		final ownedKeys = new haxe.ds.StringMap<Bool>();
		for (param in owned)
			ownedKeys.set(param.getCanonicalKey(), true);
		final ranked = [
			for (slot in 0...declared.length)
				switch slots[slot] {
					case Supplied(source) if (source < actualTypes.length):
						actualTypes[source];
					case _:
						TyType.unknown();
				}
		];
		final baseInferred = extensionOffset == 0 ? TyMethodGenericBinding.bindings(signature, ranked, ranked.length,
			TyMethodGenericBinding.inferableTypeParameters(declaration), index) : null;
		final inferred = new haxe.ds.StringMap<TyType>();
		if (baseInferred != null)
			for (key => value in baseInferred)
				inferred.set(key, value);
		if (extensionOffset == 0)
			TyMethodGenericBinding.closeWithDynamicEvidence(signature, ranked, owned, inferred);
		final dynamicType = TyType.fromHintText("Dynamic");
		var hasDynamicClosure = false;
		for (key => value in inferred)
			if (ownedKeys.exists(key) && value.isDynamic()) {
				hasDynamicClosure = true;
				break;
			}
		// An abstract or wrapper carrying Dynamic (`Wrapped<Array<Dynamic>>` matched against
		// `Iterable<T>`) supplies Dynamic evidence only for still-unbound owned parameters
		// in that slot, preserving any concretely bound parameter in composite slots.
		for (slot in 0...declared.length)
			if (parameters[slot].isUnknown() && !declared[slot].isRest)
				switch slots[slot] {
					case Supplied(source)
						if (source < actualTypes.length
							&& !actualTypes[source].hasUnknownComponent()
							&& mentionsDynamic(actualTypes[source])):
						for (param in TyTypeSubstitution.parameterIdentities(declared[slot].type)) {
							final key = param.getCanonicalKey();
							if (ownedKeys.exists(key) && !inferred.exists(key)) {
								inferred.set(key, dynamicType);
								hasDynamicClosure = true;
							}
						}
					case _:
				}
		if (!hasDynamicClosure)
			return;
		for (slot in 0...declared.length) {
			final source = declared[slot];
			if (!parameters[slot].isUnknown() || source.isRest)
				continue;
			final referenced = TyTypeSubstitution.parameterIdentities(source.type);
			if (referenced.length == 0)
				continue;
			var bindsOwned = false;
			var allOwnedBound = true;
			for (param in referenced) {
				final key = param.getCanonicalKey();
				if (ownedKeys.exists(key)) {
					if (inferred.exists(key))
						bindsOwned = true;
					else
						allOwnedBound = false;
				}
			}
			if (!bindsOwned || !allOwnedBound)
				continue;
			final shouldBind = switch slots[slot] {
				case Omitted: true;
				case Supplied(sourceIndex): sourceIndex < actualTypes.length && (actualTypes[sourceIndex].isNullLiteral()
						|| actualTypes[sourceIndex].isUnknown()
						|| (actualTypes[sourceIndex].isFunction() && actualTypes[sourceIndex].hasUnknownComponent())
						|| (!actualTypes[sourceIndex].hasUnknownComponent() && mentionsDynamic(actualTypes[sourceIndex])));
				case _: false;
			};
			if (shouldBind)
				parameters[slot] = TyTypeSubstitution.apply(source.type, inferred);
		}
	}

	/** The extension receiver remains in the callee and is supplied once before these explicit operands. */
	public function publish(values:Array<TypedExpr>, result:TyType):TypedNamedCallBinding {
		final offset = extensionProvider == null ? 0 : 1;
		final declared = TyCallableSignature.fromDeclaration(declaration, signature).getParameters().slice(offset);
		var slots = order.getSlots();
		if (declared.length != parameterTypes.length)
			throw "named call parameter contexts changed after selection";
		final closedParameters = parameterTypes.copy();
		closeDynamicMethodParameters(declaration, signature, slots, [for (value in values) value.getType()], closedParameters, index, offset);
		final parameters = [
			for (slot in 0...declared.length) {
				final source = declared[slot];
				var type = closedParameters[slot];
				// Only after concrete arguments and the result have constrained the
				// method, close remaining null or omitted inputs at this call site.
				final bareType = type.unwrapNull();
				if ((bareType.isUnknown() || bareType.isOpenMethodParameter())
					&& !source.isRest
					&& TyMethodGenericBinding.isInferableParameter(source.type.unwrapNull(), declaration.getTypeParameterIds())) switch slots[slot] {
						case Supplied(i) if (values[i].getType().isNullLiteral()):
							type = values[i].getType();
						case Omitted if (source.isOptional):
							type = TyType.fromHintText("Null");
						case _:
					}
				// Dynamic does not solve an omitted declaration parameter in Haxe.
				// Retain that unresolved declaration, but record this invocation's
				// explicit Dynamic transport type. No other Unknown is admitted.
				if (type.isUnknown() && !source.isRest && TyMethodInputState.omitted(declaration, slot + offset)) switch slots[slot] {
					case Supplied(index) if (index < values.length && values[index].getType().isDynamic()):
						type = values[index].getType();
					case _:
				}
				final elements = type.getTypeArguments();
				if (source.isRest && elements.length != 1) throw "named call rest context requires its declared container";
				TyFunctionParameter.withType(source, source.isRest ? elements[0] : type);
			}
		];
		final callable = TyCallableSignature.fromFunctionValue(TyType.functionSignature(parameters, result));
		final kinds = TypedExpr.operandKinds(values);
		final types = TypedExpr.operandTypes(values, kinds);
		// An indexer binds only its written operands during inference. Fill its
		// omitted final position without realigning any earlier argument.
		var written = sources;
		if (declaration.hasCallerPosition && values.length == sources.length + 1 && slots[slots.length - 1].match(Omitted)) {
			slots = slots.copy();
			slots[slots.length - 1] = Supplied(sources.length);
			written = sources.concat([TypedSourceSyntax.expression(values[sources.length])]);
		}
		return new TypedNamedCallBinding(declaration, extensionProvider,
			TyCallbackArgumentContext.publishSlots(callable, written, types, index, slots,
				staticClassSources == null ? null : source -> source < staticClassSources.length && staticClassSources[source]),
			extensionProvider == null ? TyMetadataOverloadOrder.callbackImplementation(declaration, index, result, staticTarget) : null);
	}

	static function mentionsDynamic(type:TyType):Bool {
		if (type.isDynamic())
			return true;
		if (type.isNullable())
			return mentionsDynamic(type.unwrapNull());
		for (argument in type.getTypeArguments())
			if (mentionsDynamic(argument))
				return true;
		if (type.isFunction()) {
			for (argument in type.getFunctionArguments())
				if (mentionsDynamic(argument))
					return true;
			return mentionsDynamic(type.getFunctionReturn());
		}
		return false;
	}
}
