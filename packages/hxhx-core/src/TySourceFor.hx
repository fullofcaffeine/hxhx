/** A valid direct iterator takes precedence; otherwise select the iterable's factory, abstract `to Iterator<T>`, or abstract `length` + `@:arrayAccess`. */
function selectProtocol(source:HxExpr, resolve:HxExpr->TyType, owner:String, kind:TyIteratorProtocolSource.TyIteratorProtocolKind, ?iterableType:TyType,
		?index:TyperIndex, ?scope:TyFunctionEnv, ?resolveIn:(TyFunctionEnv, HxExpr) -> TyType):TyIteratorProtocolSource {
	final probeScope = scope == null || resolveIn == null || iterableType == null ? null : scope.copyForInference();
	final probe:HxExpr->TyType = probeScope == null ? resolve : expression -> probeScope.withProtocolSource(source, iterableType,
		() -> resolveIn(probeScope, expression));
	final hasNext = try {
		probe(EField(source, "hasNext"));
	} catch (_:TyperError) {
		TyType.unknown();
	};
	final next = try {
		probe(EField(source, "next"));
	} catch (_:TyperError) {
		TyType.unknown();
	};
	if (hasNext.isFunction()
		&& hasNext.getFunctionArguments().length == 0
		&& hasNext.getFunctionReturn().getSemanticKey() == "primitive:Bool"
		&& next.isFunction()
		&& next.getFunctionArguments().length == 0) {
		final direct = new TyIteratorProtocolSource(source, owner, kind, true);
		final directOk = try {
			(direct.key == null || !probe(direct.key).hasUnknownComponent()) && !probe(direct.value).hasUnknownComponent();
		} catch (_:TyperError) {
			false;
		};
		if (directOk)
			return direct;
	}
	final factoryProtocol = new TyIteratorProtocolSource(source, owner, kind);
	final factoryCondition = try {
		probe(factoryProtocol.condition);
	} catch (_:TyperError) {
		TyType.unknown();
	};
	final factoryValue = factoryCondition.getSemanticKey() == "primitive:Bool"?try {
		probe(factoryProtocol.value);
	} catch (_:TyperError) {
		TyType.unknown();
	} : TyType.unknown();
	final factoryKeyOk = factoryProtocol.key == null || try {
		!probe(factoryProtocol.key).hasUnknownComponent();
	} catch (_:TyperError) {
		false;
	};
	if (factoryCondition.getSemanticKey() == "primitive:Bool" && !factoryValue.hasUnknownComponent() && factoryKeyOk)
		return factoryProtocol;

	if (kind == Values && iterableType != null && index != null) {
		final revealed = TyAliasExpansion.revealNonNullable(iterableType);
		final identity = revealed.getNominalIdentity();
		final absInfo = identity == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
		if (absInfo != null) {
			final convertedTarget = selectAbstractIteratorTarget(absInfo, revealed, index);
			if (convertedTarget != null) {
				final converted = TyIteratorProtocolSource.convertedIterator(source, owner, convertedTarget);
				final resolveConverted = expression -> if (probeScope != null && resolveIn != null) {
					probeScope.withProtocolSource(converted.acquire, convertedTarget, () -> resolveIn(probeScope, expression));
				} else {
					probe(expression);
				};
				final convertedOk = try {
					resolveConverted(converted.condition).getSemanticKey() == "primitive:Bool" && !resolveConverted(converted.value).hasUnknownComponent();
				} catch (_:TyperError) {
					false;
				};
				if (convertedOk)
					return converted;
			}
			if (hasAbstractArrayAccess(absInfo)) {
				final indexed = TyIteratorProtocolSource.indexedLoop(source, owner);
				final lengthType = try {
					probe(indexed.lengthExpr);
				} catch (_:TyperError) {
					TyType.unknown();
				};
				if (lengthType.getSemanticKey() == "primitive:Int") {
					final elemType = try {
						probe(indexed.next);
					} catch (_:TyperError) {
						TyType.unknown();
					};
					if (!elemType.hasUnknownComponent() && !elemType.isVoid())
						return indexed;
				}
			}
		}
	}
	return factoryProtocol;
}

private function isDirectIteratorType(type:Null<TyType>, index:TyperIndex):Bool {
	if (type == null || type.hasUnknownComponent() || type.isDynamic())
		return false;
	final revealed = TyAliasExpansion.revealNonNullable(type);
	if (revealed.isAnonymous()) {
		var hasNextOk = false;
		var nextOk = false;
		for (field in revealed.getAnonymousFields()) {
			if (field.isOptional || field.visibility != Public || !field.type.isFunction() || field.type.hasUnknownComponent())
				continue;
			if (field.name == "hasNext"
				&& field.type.getFunctionArguments().length == 0
				&& field.type.getFunctionReturn().getSemanticKey() == "primitive:Bool")
				hasNextOk = true;
			if (field.name == "next"
				&& field.type.getFunctionArguments().length == 0
				&& !field.type.getFunctionReturn().hasUnknownComponent()
				&& !field.type.getFunctionReturn().isVoid())
				nextOk = true;
		}
		return hasNextOk && nextOk;
	}
	var hasNextOk = false;
	var nextOk = false;
	final queue:Array<TyType> = [revealed];
	final visited = new haxe.ds.StringMap<Bool>();
	var cursor = 0;
	while (cursor < queue.length && (!hasNextOk || !nextOk)) {
		final current = TyAliasExpansion.revealNonNullable(queue[cursor]);
		cursor++;
		final identity = current.getNominalIdentity();
		if (identity == null)
			continue;
		final key = current.getSemanticKey();
		if (visited.exists(key))
			continue;
		visited.set(key, true);
		final owner = index.getByFullName(identity.getCanonicalName());
		if (owner == null)
			continue;
		final bindings = ownerTypeBindings(owner, current);
		for (declaration in owner.getDeclarations()) {
			if (declaration.getIsStatic() || !declaration.getIsPublic() || declaration.getTypeParameterIds().length != 0)
				continue;
			final sig = declaration.getSignature();
			if (sig.getArgs().length != 0)
				continue;
			final ret = TyTypeSubstitution.apply(sig.getReturnType(), bindings);
			if (sig.getName() == "hasNext" && ret.getSemanticKey() == "primitive:Bool")
				hasNextOk = true;
			if (sig.getName() == "next" && !ret.hasUnknownComponent() && !ret.isVoid())
				nextOk = true;
		}
		if (!hasNextOk) {
			final f = owner.fieldInfo("hasNext");
			if (f != null && !f.getIsStatic() && f.getIsPublic()) {
				final ft = TyTypeSubstitution.apply(f.getType(), bindings);
				if (ft.isFunction()
					&& ft.getFunctionArguments().length == 0
					&& ft.getFunctionReturn().getSemanticKey() == "primitive:Bool")
					hasNextOk = true;
			}
		}
		if (!nextOk) {
			final f = owner.fieldInfo("next");
			if (f != null && !f.getIsStatic() && f.getIsPublic()) {
				final ft = TyTypeSubstitution.apply(f.getType(), bindings);
				if (ft.isFunction()
					&& ft.getFunctionArguments().length == 0
					&& !ft.getFunctionReturn().hasUnknownComponent()
					&& !ft.getFunctionReturn().isVoid())
					nextOk = true;
			}
		}
		if (Std.isOfType(owner, TyClassInfo)) {
			final cls:TyClassInfo = cast owner;
			final superType = cls.getSuperType();
			if (superType != null)
				queue.push(TyTypeSubstitution.apply(superType, bindings));
			for (iface in cls.getInterfaceTypes())
				queue.push(TyTypeSubstitution.apply(iface, bindings));
		}
	}
	return hasNextOk && nextOk;
}

private function ownerTypeBindings(owner:TyNominalInfo, applied:TyType):haxe.ds.StringMap<TyType> {
	final bindings = new haxe.ds.StringMap<TyType>();
	final params = TyNominalApplication.parameterIds(owner);
	final args = applied.getTypeArguments();
	if (params.length == args.length)
		for (index in 0...params.length)
			bindings.set(params[index].getCanonicalKey(), args[index]);
	return bindings;
}

private function selectAbstractIteratorTarget(absInfo:TyAbstractInfo, applied:TyType, index:TyperIndex):Null<TyType> {
	final bindings = ownerTypeBindings(absInfo, applied);
	var selected:Null<TyType> = null;
	function record(candidate:TyType):Bool {
		if (selected != null && selected.getSemanticKey() != candidate.getSemanticKey())
			return false;
		selected = candidate;
		return true;
	}
	for (target in absInfo.getImplicitToTypes()) {
		final instantiated = TyTypeSubstitution.apply(target, bindings);
		if (!isDirectIteratorType(instantiated, index))
			continue;
		final plan = TyImplicitConversionPlan.select(index, instantiated, applied);
		if (plan != null && plan.isRepresentationPreservingAbstractConversion())
			if (!record(instantiated))
				return null;
	}
	for (declaration in absInfo.getDeclarations()) {
		if (!TyAbstractMethodConversion.hasConversion(declaration.getMetadata(), "to"))
			continue;
		final signature = declaration.getSignature();
		final expectedArgCount = declaration.getIsStatic() ? 1 : 0;
		if (signature.getArgs().length != expectedArgCount)
			continue;
		final instantiated = TyTypeSubstitution.apply(signature.getReturnType(), bindings);
		if (instantiated.hasTypeParameter() || instantiated.isTypeParameter())
			continue;
		if (isDirectIteratorType(instantiated, index) && TyAbstractMethodConversion.select(index, instantiated, applied) != null)
			if (!record(instantiated))
				return null;
	}
	return selected;
}

private function hasAbstractArrayAccess(absInfo:TyAbstractInfo):Bool {
	return absInfo.isArrayAccessForwarded() || absInfo.getIndexedDeclarations().length > 0;
}

/** Report a missing factory only when its exact receiver and member query establish that absence. */
function protocolDiagnostic(type:TyType, protocol:Null<TyIteratorProtocolSource>, resolve:HxExpr->TyType, fallback:String):String {
	if (!type.hasUnknownComponent() && !type.isDynamic() && protocol != null && protocol.factory != null && resolve(protocol.factory).isUnknown())
		return type.getDisplay() + " has no field " + (protocol.kind == Values ? "iterator" : "keyValueIterator");
	return fallback;
}

/** Select concrete loop-local types from iterable facts shared by typing and replay. */
function bindingTypes(binding:HxForBinding, iterable:HxExpr, type:TyType, ?resolve:HxExpr->TyType, ?protocol:() -> TyIteratorProtocolSource,
		?scope:TyFunctionEnv, ?resolveUnwrapped:HxExpr->TyType):Null<Array<TyType>> {
	switch iterable {
		case ERange(_, _):
			return switch binding {
				case Value(_): [TyType.fromHintText("Int")];
				case KeyValue(_, _): null;
			};
		case _:
	}
	final receiver = TyAliasExpansion.revealNonNullable(type);
	final identity = receiver.getNominalIdentity();
	final path = identity == null ? receiver.getUnresolvedPath() : identity.getCanonicalName();
	final arguments = receiver.getTypeArguments();
	if ((path != "Array" && path != "haxe.Array") || arguments.length != 1 || arguments[0].hasUnknownComponent()) {
		if (resolve == null || protocol == null)
			return null;
		// Type queries select calls once; lowering later saves acquisition and
		// executes each next operation exactly once, including for plain values.
		final selected = protocol();
		final eval = if (selected.acquireTargetType != null && scope != null) {
			final evalBase = resolveUnwrapped != null ? resolveUnwrapped : resolve;
			expression -> scope.withProtocolSource(selected.acquire, selected.acquireTargetType, () -> evalBase(expression));
		} else {
			resolve;
		};
		final condition = selected.indexed ? (eval(selected.lengthExpr)
			.getSemanticKey() == "primitive:Int" ? TyType.fromHintText("Bool") : TyType.unknown()) : eval(selected.condition);
		final value = eval(selected.value);
		if (condition.getSemanticKey() != "primitive:Bool" || value.hasUnknownComponent())
			return null;
		return switch binding {
			case KeyValue(_, _):
				if (selected.kind != KeyValues || selected.key == null)
					throw "key/value loop lost its selected iterator protocol";
				final key = eval(selected.key);
				key.hasUnknownComponent() ? null : [key, value];
			case Value(_):
				if (selected.kind != Values)
					throw "value loop lost its selected iterator protocol";
				[value];
		};
	}
	return switch binding {
		case Value(_): [arguments[0]];
		case KeyValue(_, _): [TyType.fromHintText("Int"), arguments[0]];
	};
}

/**
	Type a loop under its exact source-owned binding and control scope. Ordinary
	loops discard the returned body type; comprehensions use it as yield evidence.
	Both callers therefore record the same declarations for typed-body replay.
 */
function infer(input:{
	expression:HxExpr,
	scope:TyFunctionEnv,
	filePath:String,
	typeExpression:HxExpr->TyType,
	typeBody:HxExpr->TyType,
	?index:TyperIndex,
	?probeExpression:(TyFunctionEnv, HxExpr) -> TyType
}):{iterableType:TyType, bodyType:TyType} {
	return switch input.expression {
		case ESourceFor(binding, iterable, body, position):
			final iterableType = input.typeExpression(iterable);
			final inferProtocol = expression -> input.scope.withProtocolSource(iterable, iterableType, () -> input.typeExpression(expression));
			final types = bindingTypes(binding, iterable, iterableType, inferProtocol,
				() -> input.scope.getInference()
					.iteratorProtocolSource(iterable,
						source -> selectProtocol(source, inferProtocol, input.scope.getOwnerIdentity(), binding.match(Value(_)) ? Values : KeyValues,
							iterableType, input.index, input.scope, input.probeExpression)),
				input.scope, input.typeExpression);
			if (types == null) {
				final fallback = "source for requires a resolved iterable protocol";
				final message = protocolDiagnostic(iterableType,
					iterable.match(ERange(_, _)) ? null : input.scope.getInference().iteratorProtocolSource(iterable), inferProtocol, fallback);
				throw new TyperError(input.filePath, position, message);
			}
			final controls = input.scope.requireControlScope();
			final target = controls.enter(Loop, TypedBodyFingerprint.forExpression(input.expression));
			input.scope.enterLexicalScope();
			final names = HxForBinding.names(binding);
			for (index in 0...names.length)
				input.scope.declareLocal(names[index], types[index], LoopVariable);
			final bodyType = input.typeBody(body);
			input.scope.exitLexicalScope();
			controls.exit(target);
			{iterableType: iterableType, bodyType: bodyType};
		case _: throw "source for inference requires an authored loop";
	};
}
