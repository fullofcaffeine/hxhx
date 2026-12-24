import haxe.ds.StringMap;
import TypedExpr.TypedExprTag;
import TypedAbstractUnaryInlinePlace.TypedUnaryPlace;
import TypedAbstractUnaryInlinePlace.TypedInlineUnaryPlace;

private typedef TypedInlineBodyState = {
	final expressions:Array<TypedExpr>;
	var returned:Bool;
	var returnedValue:Bool;
};

/**
	Eliminates bound abstract unary operations from shared typed function bodies.

	Static helpers become exact calls without writeback. Non-inline instance
	helpers remain exact instance-semantic calls. Inline instance helpers are
	expanded into explicit reads, writes, temporaries, and ordered expression
	blocks. Backends therefore receive behavior that is already decided and never
	infer mutation or prefix/postfix results from spelling.
	Static and instance properties use exact getter/setter calls instead of the
	abstract operator. Only instance properties need a saved receiver value.

	The first supported inline subset covers local, field, and indexed places plus
	straight-line variables, expressions, assignments, and returns. Unsupported
	helper control flow fails in this shared pass instead of falling back to a
	target carrier operator.
**/
class TypedAbstractUnaryLowering {
	static function voidType():TyType
		return TyType.fromHintText("Void");

	static function helperKey(declaration:TyDeclarationInfo):String
		return declaration.getIdentity().getCanonicalKey();

	static function directPlace(target:TypedExpr):TypedUnaryPlace {
		return {
			prefix: [],
			read: function(type:TyType) return target.withType(type),
			write: function(value:TypedExpr) return TypedExpr.assign(target, value, value.getType(), target.getPosition())
		};
	}

	static function accessorDeclaration(owner:TyNominalInfo, name:String, arity:Int, isStatic:Bool):Null<TyDeclarationInfo> {
		var selected:Null<TyDeclarationInfo> = null;
		final candidates = isStatic ? owner.staticMethodCandidates(name) : owner.instanceMethodCandidates(name);
		for (signature in candidates) {
			if (signature.getArgs().length != arity)
				continue;
			final declaration = owner.declarationForSignature(signature);
			if (declaration == null || selected != null)
				return null;
			selected = declaration;
		}
		return selected;
	}

	/** Class-valued receivers select static accessors; instance receivers are evaluated once before either accessor runs. */
	static function propertyPlaceFor(target:TypedExpr, index:TyperIndex, filePath:String, position:HxPos,
			allocator:TyCompilerTemporaryAllocator):Null<TypedUnaryPlace> {
		if (target.getTag() != TypedExprTag.FieldRead)
			return null;
		final texts = target.getTexts();
		final children = target.getExpressions();
		if (texts.length != 1 || children.length != 1)
			return null;
		final receiver = children[0];
		final runtimeTarget = receiver.getRuntimeTypeTarget();
		final receiverIdentity = runtimeTarget == null ? receiver.getType().getNominalIdentity() : runtimeTarget.getDeclarationIdentity();
		final owner = receiverIdentity == null ? null : index.getByFullName(receiverIdentity.getCanonicalName());
		final property = owner == null ? null : owner.propertyInfo(texts[0]);
		if (property == null || !property.usesExplicitAccessors())
			return null;
		if (property.getIsStatic() != (runtimeTarget != null))
			throw new TyperError(filePath, position,
				"Property update receiver does not match its static or instance declaration: "
				+ owner.getFullName()
				+ "."
				+ texts[0]);
		if (!property.hasExplicitGetter() || !property.hasExplicitSetter())
			throw new TyperError(filePath, position,
				"Abstract property increment/decrement requires explicit get and set accessors: "
				+ owner.getFullName()
				+ "."
				+ texts[0]);
		final getter = accessorDeclaration(owner, property.getGetterName(), 0, property.getIsStatic());
		final setter = accessorDeclaration(owner, property.getSetterName(), 1, property.getIsStatic());
		if (getter == null || setter == null)
			throw new TyperError(filePath, position,
				"Property update requires one exact getter and setter declaration: "
				+ owner.getFullName()
				+ "."
				+ texts[0]);

		final prefix = new Array<TypedExpr>();
		var accessorReceiver = receiver;
		if (!property.getIsStatic()) {
			final temporaryBinding = allocator.allocate("property_receiver", receiver.getType());
			final temporaryName = temporaryBinding.getSourceName();
			prefix.push(TypedExpr.temporary(temporaryName, receiver.getType().getDisplay(), receiver, voidType(), receiver.getPosition(), temporaryBinding));
			accessorReceiver = TypedExpr.localRead(temporaryName, receiver.getType(), receiver.getPosition(), temporaryBinding);
		}
		function accessorCall(declaration:TyDeclarationInfo, arguments:Array<TypedExpr>, resultType:TyType):TypedExpr {
			final callee = TypedExpr.fieldRead(accessorReceiver, declaration.getSignature().getName(), TyType.unknown(), target.getPosition());
			return TypedExpr.call(callee, arguments, declaration, resultType, target.getPosition());
		}
		return {
			prefix: prefix,
			read: function(type:TyType) {
				final call = accessorCall(getter, [], getter.getSignature().getReturnType());
				return call.getType()
					.getSemanticKey() == type.getSemanticKey() ? call : TypedExpr.castValue(call, type.getDisplay(), type, call.getPosition());
			},
			write: function(value:TypedExpr) return accessorCall(setter, [value], setter.getSignature().getReturnType())
		};
	}

	static function placeFor(target:TypedExpr, filePath:String, position:HxPos, allocator:TyCompilerTemporaryAllocator):TypedUnaryPlace {
		final tag = target.getTag();
		if (tag == TypedExprTag.LocalRead || tag == TypedExprTag.NameRead)
			return directPlace(target);
		return switch (target.getTag()) {
			case FieldRead:
				final texts = target.getTexts();
				final children = target.getExpressions();
				final receiver = children[0];
				final temporaryBinding = allocator.allocate("receiver", receiver.getType());
				final temporaryName = temporaryBinding.getSourceName();
				final temporary = TypedExpr.temporary(temporaryName, receiver.getType().getDisplay(), receiver, voidType(), receiver.getPosition(),
					temporaryBinding);
				function field(type:TyType):TypedExpr {
					final receiverRead = TypedExpr.localRead(temporaryName, receiver.getType(), receiver.getPosition(), temporaryBinding);
					return TypedExpr.fieldRead(receiverRead, texts[0], type, target.getPosition(), target.getFieldInfo());
				}
				{
					prefix: [temporary],
					read: field,
					write: function(value:TypedExpr) return TypedExpr.assign(field(target.getType()), value, value.getType(), target.getPosition())
				};
			case ArrayAccess:
				final children = target.getExpressions();
				function access(type:TyType):TypedExpr
					return TypedExpr.arrayAccess(children[0], children[1], type, target.getPosition());
				{
					// Compatibility note: do not memoize the array/index. Haxe 4.3.7
					// observably evaluates an overloaded indexed read and write separately.
					prefix: [],
					read: access,
					write: function(value:TypedExpr) return TypedExpr.assign(access(target.getType()), value, value.getType(), target.getPosition())
				};
			case _:
				throw new TyperError(filePath, position, "Inline abstract unary operator requires an assignable local, field, or array element");
		};
	}

	static function substituteExpression(expression:TypedExpr, place:TypedInlineUnaryPlace, renamedLocals:StringMap<TyLocalBinding>):TypedExpr {
		final children = expression.getExpressions();
		return switch (expression.getTag()) {
			case ThisValue:
				place.read(expression.getType());
			case Call
				if (expression.getDeclaration() != null
					&& !expression.getDeclaration().getIsStatic()
					&& (children[0].getTag() == NameRead
						|| (children[0].getTag() == FieldRead
							&& children[0].getExpressions().length == 1
							&& children[0].getExpressions()[0].getTag() == ThisValue
							&& expression.getDeclaration().getOwner().equals(place.receiverType.getNominalIdentity())))):
				final declaration = expression.getDeclaration();
				// A call on the same abstract needs its original writable place. The
				// backing-value view is for value reads, not nested method receivers.
				final receiverType = declaration.getOwner()
					.equals(place.receiverType.getNominalIdentity()) ? place.receiverType : TyType.nominal(declaration.getOwner(), [],
						declaration.getOwner().getCanonicalName());
				final receiver = place.read(receiverType);
				final callee = TypedExpr.fieldRead(receiver, declaration.getSignature().getName(), children[0].getType(), expression.getPosition());
				expression.withExpressions([callee].concat([
					for (child in children.slice(1))
						substituteExpression(child, place, renamedLocals)
				]));
			case LocalRead:
				final sourceBindings = expression.getLocalBindings();
				if (sourceBindings.length != 1)
					throw "inline abstract unary helper local read lost its exact source binding";
				final renamed = renamedLocals.get(sourceBindings[0].getIdentity().getCanonicalKey());
				renamed == null ? expression : TypedExpr.localRead(renamed.getSourceName(), expression.getType(), expression.getPosition(), renamed);
			case Assign if (children.length == 2 && children[0].getTag() == TypedExprTag.ThisValue):
				place.write(substituteExpression(children[1], place, renamedLocals));
			case Unary
				if (children.length == 1
					&& children[0].getTag() == ThisValue
					&& (expression.getUnaryOperator() == HxUnaryOperator.Increment
						|| expression.getUnaryOperator() == HxUnaryOperator.Decrement)):
				place.update(expression.getUnaryOperator(), expression.getUnaryFixity(), children[0].getType(), expression.getPosition());
			case CompoundAssign if (children.length == 2 && children[0].getTag() == TypedExprTag.ThisValue):
				final texts = expression.getTexts();
				final compound = texts[0];
				final right = substituteExpression(children[1], place, renamedLocals);
				final carrierType = children[0].getType();
				// The compound lvalue is one observable occurrence. A separate helper
				// result read remains a second occurrence, matching measured Haxe 4.3.7
				// indexed prefix/postfix behavior without target-side memoization.
				place.compound(compound, right, carrierType, expression.getPosition());
			case _:
				expression.withExpressions([for (child in children) substituteExpression(child, place, renamedLocals)]);
		};
	}

	static function lowerInlineStatements(statements:Array<TypedStmt>, place:TypedInlineUnaryPlace, renamedLocals:StringMap<TyLocalBinding>,
			state:TypedInlineBodyState, helpers:StringMap<TypedFunction>, index:TyperIndex, filePath:String, allocator:TyCompilerTemporaryAllocator,
			declaration:TyDeclarationInfo):Void {
		for (statement in statements) {
			if (state.returned)
				return;
			final expressions = statement.getExpressions();
			switch (statement.getTag()) {
				case Block:
					lowerInlineStatements(statement.getStatements(), place, renamedLocals, state, helpers, index, filePath, allocator, declaration);
				case Var:
					final names = statement.getNames();
					final sourceBindings = statement.getLocalBindings();
					if (sourceBindings.length != 1)
						throw "inline abstract unary helper declaration lost its exact source binding";
					final initializer = expressions.length == 0 ? TypedExpr.nullValue(TyType.unknown(),
						statement.getPosition()) : lowerExpression(substituteExpression(expressions[0], place, renamedLocals), helpers, index, filePath,
							allocator);
					final renamed = allocator.allocate(names[0], initializer.getType());
					renamedLocals.set(sourceBindings[0].getIdentity().getCanonicalKey(), renamed);
					state.expressions.push(TypedExpr.temporary(renamed.getSourceName(), names.length > 1 ? names[1] : "", initializer, voidType(),
						statement.getPosition(), renamed));
				case Expression:
					state.expressions.push(lowerExpression(substituteExpression(expressions[0], place, renamedLocals), helpers, index, filePath, allocator));
				case Return:
					state.expressions.push(lowerExpression(substituteExpression(expressions[0], place, renamedLocals), helpers, index, filePath, allocator));
					state.returned = true;
					state.returnedValue = true;
				case ReturnVoid:
					state.returned = true;
				case _:
					throw new TyperError(filePath, declaration.getPosition(),
						"Inline abstract unary helper contains unsupported typed statement "
						+ Std.string(statement.getTag())
						+ ": "
						+ declaration.getIdentity().getCanonicalKey());
			}
		}
	}

	static function staticCall(binding:TyAbstractOperatorInfo, operand:TypedExpr, index:TyperIndex):TypedExpr {
		final declaration = binding.getDeclaration();
		final owner = index.getByFullName(declaration.getOwner().getCanonicalName());
		final ownerName = owner == null ? declaration.getOwner().getCanonicalName() : owner.getShortName();
		final calleeOwner = TypedExpr.nameRead(ownerName, TyType.nominal(declaration.getOwner(), [], ownerName), operand.getPosition());
		final callee = TypedExpr.fieldRead(calleeOwner, declaration.getSignature().getName(), TyType.unknown(), operand.getPosition());
		final call = TypedExpr.call(callee, [operand], declaration, binding.getResultType(), operand.getPosition());
		// The selected call already returns this exact type; its wrapper changes no storage.
		return binding.getResultType()
			.getNominalIdentity() == null ? call : TypedExpr.castValue(call, binding.getResultType().getDisplay(), binding.getResultType(),
			operand.getPosition(), true);
	}

	static function instanceCall(binding:TyAbstractOperatorInfo, operand:TypedExpr):TypedExpr {
		final declaration = binding.getDeclaration();
		final callee = TypedExpr.fieldRead(operand, declaration.getSignature().getName(), TyType.unknown(), operand.getPosition());
		final call = TypedExpr.call(callee, [], declaration, binding.getResultType(), operand.getPosition());
		// The same identity guarantee applies to an exact instance helper result.
		return binding.getResultType()
			.getNominalIdentity() == null ? call : TypedExpr.castValue(call, binding.getResultType().getDisplay(), binding.getResultType(),
			operand.getPosition(), true);
	}

	/**
		Lower an explicitly bodyless abstract declaration to the ordinary carrier
		operation authorized by that declaration. The semantic abstract remains the
		outer result type; only this operation's operand/result view uses the primitive
		carrier. This is deliberately narrower than a carrier fallback: a missing or
		body-bearing declaration never reaches this path.
	**/
	static function nativeBodylessOperation(binding:TyAbstractOperatorInfo, operand:TypedExpr, abstractInfo:TyAbstractInfo, filePath:String):TypedExpr {
		final declaration = binding.getDeclaration();
		final carrierType = abstractInfo.getUnderlyingType();
		final op = binding.getOperator();
		final supported = if (op == HxUnaryOperator.Negate || op == HxUnaryOperator.Increment || op == HxUnaryOperator.Decrement) carrierType.isNumeric() else
			if (op == HxUnaryOperator.LogicalNot) carrierType.getDisplay() == "Bool" else carrierType.getDisplay() == "Int";
		if (!supported)
			throw new TyperError(filePath, operand.getPosition(),
				"Bodyless abstract unary operator requires a compatible primitive carrier: "
				+ declaration.getIdentity().getCanonicalKey()
				+ " uses "
				+ carrierType.getDisplay());
		final resultType = binding.getResultType();
		if (resultType.isUnknown() || resultType.isVoid())
			throw new TyperError(filePath, declaration.getPosition(),
				"Bodyless abstract unary operator requires an explicit value result: " + declaration.getIdentity().getCanonicalKey());

		// The exact bodyless declaration authorizes this Int/Bool storage view
		// without a public from/to header. Other result types and numeric storage
		// changes still require their own conversion plan.
		final preservesCarrier = carrierType.getSemanticKey() == "primitive:Int" || carrierType.getSemanticKey() == "primitive:Bool";
		final carrierOperand = op == HxUnaryOperator.Increment
			|| op == HxUnaryOperator.Decrement ? operand.withType(carrierType) : TypedExpr.castValue(operand, carrierType.getDisplay(), carrierType,
				operand.getPosition(), preservesCarrier);
		final carrierResult = TypedExpr.unary(op, binding.getFixity(), carrierOperand, carrierType, operand.getPosition());
		return resultType.getSemanticKey() == carrierType.getSemanticKey() ? carrierResult : TypedExpr.castValue(carrierResult, resultType.getDisplay(),
			resultType, operand.getPosition(), preservesCarrier && resultType.getSemanticKey() == operand.getType().getSemanticKey());
	}

	static function inlineCall(binding:TyAbstractOperatorInfo, operand:TypedExpr, helpers:StringMap<TypedFunction>, index:TyperIndex, filePath:String,
			allocator:TyCompilerTemporaryAllocator):TypedExpr {
		final declaration = binding.getDeclaration();
		final helper = helpers.get(helperKey(declaration));
		if (helper == null)
			throw new TyperError(filePath, operand.getPosition(),
				"Inline abstract unary helper body is outside the typed program: " + declaration.getIdentity().getCanonicalKey());
		var resultType = binding.getResultType();
		final helperEnvironment = helper.getEnvironment();
		final inferredResult = helperEnvironment == null ? TyType.unknown() : helperEnvironment.getReturnType();
		if (resultType.isUnknown()) {
			if (inferredResult.isUnknown())
				throw new TyperError(filePath, declaration.getPosition(),
					"Inline abstract unary helper result could not be inferred: " + declaration.getIdentity().getCanonicalKey());
			resultType = inferredResult;
		} else if (!inferredResult.isUnknown() && TyType.unify(resultType, inferredResult) == null) {
			throw new TyperError(filePath, declaration.getPosition(),
				"Inline abstract unary helper result conflicts with its declaration: " + declaration.getIdentity().getCanonicalKey());
		}
		final place = TypedAbstractUnaryInlinePlace.prepare({
			place: placeFor(operand, filePath, operand.getPosition(), allocator),
			receiver: operand.getType(),
			abstractInfo: index.getAbstractByFullName(declaration.getOwner().getCanonicalName()),
			declaration: declaration,
			allocator: allocator
		});
		final state:TypedInlineBodyState = {expressions: place.prefix.copy(), returned: false, returnedValue: false};
		lowerInlineStatements(helper.getBody().getStatements(), place, new StringMap<TyLocalBinding>(), state, helpers, index, filePath, allocator,
			declaration);
		if (!resultType.isVoid() && !state.returnedValue)
			throw new TyperError(filePath, declaration.getPosition(),
				"Inline abstract unary helper did not produce its declared result: " + declaration.getIdentity().getCanonicalKey());
		if (state.expressions.length == 0)
			state.expressions.push(TypedExpr.nullValue(resultType, operand.getPosition()));
		final block = TypedExpr.block(state.expressions, resultType, operand.getPosition());
		// This wrapper preserves the block's already selected result type. Storage
		// conversions inside the body have their own exact declaration proof.
		return resultType.getNominalIdentity() == null ? block : TypedExpr.castValue(block, resultType.getDisplay(), resultType, operand.getPosition(), true);
	}

	/** Lower Haxe's getter/setter prefix/postfix contract without selecting the value abstract's helper. **/
	static function propertyUpdate(expression:TypedExpr, operand:TypedExpr, abstractInfo:TyAbstractInfo, place:TypedUnaryPlace, op:HxUnaryOperator,
			fixity:HxUnaryFixity, allocator:TyCompilerTemporaryAllocator, filePath:String):TypedExpr {
		final resultType = operand.getType();
		final carrierType = abstractInfo.getUnderlyingType();
		if (resultType.getNominalIdentity() == null || !resultType.getNominalIdentity().equals(abstractInfo.getIdentity()))
			throw "abstract property update requires its selected abstract owner";
		if (!carrierType.isNumeric())
			throw new TyperError(filePath, expression.getPosition(),
				"Abstract property increment/decrement requires an Int or Float underlying carrier: " + resultType.getDisplay());
		final binaryOperator = op == HxUnaryOperator.Increment ? "+" : "-";
		final one = TypedExpr.intLiteral(1, TyType.fromHintText("Int"), expression.getPosition());
		final expressions = place.prefix.copy();
		// Property updates use this exact abstract's Int storage instead of its
		// overloaded operator. These compiler-created views do not authorize
		// authored casts or Float representation changes.
		function storageView(value:TypedExpr, expected:TyType):TypedExpr {
			final actual = value.getType().getSemanticKey();
			final target = expected.getSemanticKey();
			final abstractKey = resultType.getSemanticKey();
			final carrierKey = carrierType.getSemanticKey();
			if (!((actual == abstractKey && target == carrierKey) || (actual == carrierKey && target == abstractKey)))
				throw "abstract property storage view differs from its selected backing type";
			return TypedExpr.castValue(value, expected.getDisplay(), expected, value.getPosition(), carrierKey == "primitive:Int");
		}
		if (fixity == HxUnaryFixity.Prefix) {
			final current = storageView(place.read(resultType), carrierType);
			final updatedCarrier = TypedExpr.binary(binaryOperator, current, one, carrierType, expression.getPosition());
			final updated = storageView(updatedCarrier, resultType);
			expressions.push(place.write(updated));
		} else {
			final oldValue = place.read(resultType);
			final oldBinding = allocator.allocate("property_old", resultType);
			final oldName = oldBinding.getSourceName();
			expressions.push(TypedExpr.temporary(oldName, resultType.getDisplay(), oldValue, voidType(), expression.getPosition(), oldBinding));
			final oldRead = TypedExpr.localRead(oldName, resultType, expression.getPosition(), oldBinding);
			final carrierRead = storageView(oldRead, carrierType);
			final updatedCarrier = TypedExpr.binary(binaryOperator, carrierRead, one, carrierType, expression.getPosition());
			final updated = storageView(updatedCarrier, resultType);
			expressions.push(place.write(updated));
			expressions.push(oldRead);
		}
		final block = TypedExpr.block(expressions, resultType, expression.getPosition());
		return TypedExpr.castValue(block, resultType.getDisplay(), resultType, expression.getPosition(), true);
	}

	static function lowerExpression(expression:TypedExpr, helpers:StringMap<TypedFunction>, index:TyperIndex, filePath:String,
			allocator:TyCompilerTemporaryAllocator):TypedExpr {
		final loweredChildren = [
			for (child in expression.getExpressions())
				lowerExpression(child, helpers, index, filePath, allocator)
		];
		final rebuilt = expression.withExpressions(loweredChildren);
		if (rebuilt.getTag() != TypedExprTag.Unary)
			return rebuilt;
		final op = rebuilt.getUnaryOperator();
		final fixity = rebuilt.getUnaryFixity();
		if (op == null || fixity == null || loweredChildren.length != 1)
			throw "typed unary expression has an invalid structural payload";
		final operand = loweredChildren[0];
		final operandIdentity = operand.getType().getNominalIdentity();
		final abstractInfo = operandIdentity == null ? null : index.getAbstractByFullName(operandIdentity.getCanonicalName());
		if (abstractInfo != null && (op == HxUnaryOperator.Increment || op == HxUnaryOperator.Decrement)) {
			final propertyPlace = propertyPlaceFor(operand, index, filePath, rebuilt.getPosition() == null ? HxPos.unknown() : rebuilt.getPosition(),
				allocator);
			if (propertyPlace != null)
				return propertyUpdate(rebuilt, operand, abstractInfo, propertyPlace, op, fixity, allocator, filePath);
		}
		final selected = TyAbstractUnaryBinding.select(index, operand.getType(), op, fixity, filePath,
			rebuilt.getPosition() == null ? HxPos.unknown() : rebuilt.getPosition());
		if (selected == null) {
			// `-T1` on a `to Int` (or `to UInt`) abstract: make the conversion explicit for backends.
			final target = TyAbstractPrimitiveOperation.view(index, operand.getType());
			final conversion = target == null ? null : TyImplicitConversionPlan.select(index, target, operand.getType());
			if (conversion != null && conversion.isAbstractTo() && conversion.isRepresentationPreservingAbstractConversion())
				return rebuilt.withExpressions([conversion.apply(operand)]);
			return target != null
				&& TyAbstractPrimitiveOperation.preservesStorageToView(index, operand.getType(), target) ? rebuilt.withExpressions([
					TypedExpr.castValue(operand, target.getDisplay(), target, operand.getPosition(), true)
				]) : rebuilt;
		}
		final declaration = selected.getDeclaration();
		if (!declaration.getHasBody())
			return nativeBodylessOperation(selected, operand, abstractInfo, filePath);
		if (declaration.getIsStatic())
			return staticCall(selected, operand, index);
		if (!declaration.getIsInline())
			return instanceCall(selected, operand);
		return inlineCall(selected, operand, helpers, index, filePath, allocator);
	}

	static function lowerStatement(statement:TypedStmt, helpers:StringMap<TypedFunction>, index:TyperIndex, filePath:String,
			allocator:TyCompilerTemporaryAllocator):TypedStmt {
		final expressions = [
			for (expression in statement.getExpressions())
				lowerExpression(expression, helpers, index, filePath, allocator)
		];
		final statements = [
			for (child in statement.getStatements())
				lowerStatement(child, helpers, index, filePath, allocator)
		];
		return statement.withChildren(expressions, statements);
	}

	static function assertNoAbstractUnaryExpression(expression:TypedExpr, index:TyperIndex, owner:String):Void {
		for (child in expression.getExpressions())
			assertNoAbstractUnaryExpression(child, index, owner);
		if (expression.getTag() != TypedExprTag.Unary)
			return;
		final children = expression.getExpressions();
		if (children.length != 1)
			throw "lowered typed unary expression has an invalid structural payload in " + owner;
		final identity = children[0].getType().getNominalIdentity();
		if (identity != null && index.getAbstractByFullName(identity.getCanonicalName()) != null)
			throw "abstract unary operation survived shared typed lowering in " + owner + ": " + identity.getCanonicalName();
	}

	static function assertNoAbstractUnary(classes:Array<TypedClass>, index:TyperIndex):Void {
		for (typedClass in classes)
			for (typedFunction in typedClass.getFunctions()) {
				final owner = typedFunction.getStableIdentity();
				for (value in typedFunction.getDefaults())
					assertNoAbstractUnaryExpression(value.getExpression(), index, owner);
				for (statement in typedFunction.getBody().getStatements()) {
					for (expression in statement.getExpressions())
						assertNoAbstractUnaryExpression(expression, index, owner);
					assertNoAbstractUnaryStatements(statement.getStatements(), index, owner);
				}
			}
	}

	static function assertNoAbstractUnaryStatements(statements:Array<TypedStmt>, index:TyperIndex, owner:String):Void {
		for (statement in statements) {
			for (expression in statement.getExpressions())
				assertNoAbstractUnaryExpression(expression, index, owner);
			assertNoAbstractUnaryStatements(statement.getStatements(), index, owner);
		}
	}

	static function collectHelpers(classes:Array<TypedClass>, helpers:StringMap<TypedFunction>):Void {
		if (classes == null)
			return;
		for (typedClass in classes)
			for (typedFunction in typedClass.getFunctions()) {
				final declaration = typedFunction.getDeclaration();
				if (declaration != null)
					helpers.set(helperKey(declaration), typedFunction);
			}
	}

	static function lowerClassesWithHelpers(classes:Array<TypedClass>, index:TyperIndex, filePath:String, helpers:StringMap<TypedFunction>):Array<TypedClass> {
		if (classes == null || index == null)
			return classes == null ? [] : classes.copy();

		final lowered = [
			for (typedClass in classes)
				typedClass.withFunctions([
					for (typedFunction in typedClass.getFunctions()) {
						final body = typedFunction.getBody();
						final allocator = new TyCompilerTemporaryAllocator(typedFunction.getStableIdentity(), "typed-abstract-unary-v3", "__hxhx_abstract_");
						final statements = [
							for (statement in body.getStatements())
								lowerStatement(statement, helpers, index, filePath, allocator)
						];
						typedFunction.withBody(new TypedFunctionBody(statements, body.getSourceFingerprint()), [
							for (value in typedFunction.getDefaults())
								new TypedFunctionDefault(value.getParameterIndex(), lowerExpression(value.getExpression(), helpers, index, filePath, allocator))
						]);
					}
				])
		];
		assertNoAbstractUnary(lowered, index);
		return lowered;
	}

	/** Lower every function in one typed module after all local helper bodies exist. **/
	public static function lowerClasses(classes:Array<TypedClass>, index:TyperIndex, filePath:String):Array<TypedClass> {
		final helpers = new StringMap<TypedFunction>();
		collectHelpers(classes, helpers);
		return lowerClassesWithHelpers(classes, index, filePath, helpers);
	}

	/**
		Seal a complete typed program using one transient helper-body catalog.

		The catalog is derived from structural typed declarations and discarded after
		lowering; it is not a semantic side table. This program boundary lets an
		operator use in one module inline the exact helper declared in another before
		any backend can observe the body.
	**/
	public static function lowerModules(modules:Array<TypedModule>, index:TyperIndex):Array<TypedModule> {
		if (modules == null || index == null)
			return modules == null ? [] : modules.copy();
		final helpers = new StringMap<TypedFunction>();
		for (typedModule in modules)
			collectHelpers(typedModule.getTypedClasses(), helpers);
		return [
			for (typedModule in modules)
				typedModule.withTypedClasses(lowerClassesWithHelpers(typedModule.getTypedClasses(), index, typedModule.getParsed().getFilePath(), helpers))
		];
	}
}
