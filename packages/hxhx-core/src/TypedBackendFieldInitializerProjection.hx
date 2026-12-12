/**
	A source-shaped field initializer paired with its exact typed catalogs.

	Field initializers execute outside ordinary methods, but a lambda or block
	inside one can still declare locals and read current-class fields. Keeping
	the projected declaration, stable initializer revision, exact local
	bindings, and exact field reads together lets a backend render that
	executable unit without borrowing mutable state from an unrelated function.
**/
class TypedBackendFieldInitializerProjection {
	final stableIdentity:String;
	final bodyRevision:String;
	final field:TyFieldInfo;
	final declaration:HxFieldDecl;
	final localCatalog:TypedBackendLocalCatalog;
	final fieldReadCatalog:TypedBackendFieldReadCatalog;
	final runtimeTypeCatalog:TypedBackendRuntimeTypeCatalog;
	final constructorCatalog:TypedBackendConstructorCatalog;
	final fields:Array<TypedBackendFieldOccurrence>;
	final methods:Array<TypedBackendMethodOccurrence>;
	final instanceCalls:Array<TypedBackendInstanceCallOccurrence>;
	final aggregates:Array<TypedBackendAggregateOccurrence>;
	final casts:Array<TypedBackendCastOccurrence>;
	final objectAccesses:Array<TypedBackendObjectAccess>;
	final arrayAccesses:Array<TypedBackendArrayAccess>;
	final collectionControls:Array<TypedBackendCollectionControl>;
	final equalities:Array<TypedBackendEqualityOccurrence>;
	final stringConcats:Array<TypedBackendStringConcatOccurrence>;
	final traces:Array<TypedBackendTraceOccurrence>;
	final verifiedStringConcats:Array<Bool>;
	final functionConstraintFlows:Array<TypedBackendFunctionConstraintFlow>;
	final bitwiseOperations:Array<TypedBackendBitwiseOccurrence>;
	final arithmeticOperations:Array<TypedBackendArithmeticOccurrence>;
	final verifiedArithmetic:Array<Bool>;
	final conditions:Array<TypedBackendCondition>;
	final namedPatterns:Array<TypedBackendNamedPattern>;
	final localWrites:Array<TypedBackendLocalWrite>;
	final callArguments:Array<TypedBackendCallArgument>;
	final lambdas:Array<TypedBackendLambdaOccurrence>;
	final fingerprint:String;
	final source:TypedFieldInitializer;
	final lowered:TypedControlLowering.LoweredFieldInitializer;
	var captureCatalog:Null<TypedBackendCaptureCatalog> = null;

	public function new(source:TypedFieldInitializer, lowered:TypedControlLowering.LoweredFieldInitializer, stableIdentity:String, bodyRevision:String,
			field:TyFieldInfo, declaration:HxFieldDecl, localCatalog:TypedBackendLocalCatalog, ?fieldReadCatalog:TypedBackendFieldReadCatalog,
			?runtimeTypeCatalog:TypedBackendRuntimeTypeCatalog, ?constructorCatalog:TypedBackendConstructorCatalog,
			?fields:Array<TypedBackendFieldOccurrence>, ?aggregates:Array<TypedBackendAggregateOccurrence>, ?casts:Array<TypedBackendCastOccurrence>,
			?objectAccesses:Array<TypedBackendObjectAccess>, ?localWrites:Array<TypedBackendLocalWrite>, ?callArguments:Array<TypedBackendCallArgument>,
			?methods:Array<TypedBackendMethodOccurrence>, ?lambdas:Array<TypedBackendLambdaOccurrence>,
			?instanceCalls:Array<TypedBackendInstanceCallOccurrence>, ?indexedAccesses:{
			arrays:Array<TypedBackendArrayAccess>,
			?collectionControls:Array<TypedBackendCollectionControl>,
			?equalities:Array<TypedBackendEqualityOccurrence>,
			?stringConcats:Array<TypedBackendStringConcatOccurrence>,
			?traces:Array<TypedBackendTraceOccurrence>,
			?functionConstraintFlows:Array<TypedBackendFunctionConstraintFlow>,
			?bitwiseOperations:Array<TypedBackendBitwiseOccurrence>,
			?arithmeticOperations:Array<TypedBackendArithmeticOccurrence>,
			?conditions:Array<TypedBackendCondition>,
			?namedPatterns:Array<TypedBackendNamedPattern>
		}) {
		if (stableIdentity == null || stableIdentity.length == 0)
			throw "typed backend field initializer projection requires a stable identity";
		if (bodyRevision == null || bodyRevision.length == 0)
			throw "typed backend field initializer projection requires an exact body revision";
		if (field == null || declaration == null || localCatalog == null)
			throw "typed backend field initializer projection requires complete typed facts";
		if (field.getName() != HxFieldDecl.getName(declaration))
			throw "typed backend field initializer projection received a declaration for a different field";
		if (HxFieldDecl.getInit(declaration) == null)
			throw "typed backend field initializer projection requires a projected initializer";
		switch HxFieldDecl.getInit(declaration) {
			case ELoweredControl(Initializer(hasValue), owner, entries, _):
				if (owner != stableIdentity || (hasValue && entries.length == 0))
					throw "typed backend initializer body has an invalid owner or final value";
			case _:
		}
		this.source = source;
		this.lowered = lowered;
		this.stableIdentity = stableIdentity;
		this.bodyRevision = bodyRevision;
		this.field = field;
		this.fields = fields == null ? [] : fields.copy();
		this.methods = methods == null ? [] : methods.copy();
		this.instanceCalls = instanceCalls == null ? [] : instanceCalls.copy();
		for (entry in this.instanceCalls)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.methods)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.fields)
			entry.assertCurrent(stableIdentity, bodyRevision);
		this.declaration = declaration;
		this.aggregates = aggregates == null ? [] : aggregates.copy();
		this.casts = casts == null ? [] : casts.copy();
		this.objectAccesses = objectAccesses == null ? [] : objectAccesses.copy();
		this.arrayAccesses = indexedAccesses == null ? [] : indexedAccesses.arrays.copy();
		this.collectionControls = indexedAccesses == null
			|| indexedAccesses.collectionControls == null ? [] : indexedAccesses.collectionControls.copy();
		for (entry in this.collectionControls)
			entry.assertCurrent(stableIdentity, bodyRevision);
		this.equalities = indexedAccesses == null || indexedAccesses.equalities == null ? [] : indexedAccesses.equalities.copy();
		this.stringConcats = indexedAccesses == null || indexedAccesses.stringConcats == null ? [] : indexedAccesses.stringConcats.copy();
		for (entry in this.stringConcats)
			entry.assertCurrent(stableIdentity, bodyRevision);
		this.verifiedStringConcats = [for (_ in this.stringConcats) false];
		this.traces = indexedAccesses == null || indexedAccesses.traces == null ? [] : indexedAccesses.traces.copy();
		for (entry in this.traces)
			entry.assertCurrent(stableIdentity, bodyRevision);
		this.functionConstraintFlows = indexedAccesses == null
			|| indexedAccesses.functionConstraintFlows == null ? [] : indexedAccesses.functionConstraintFlows.copy();
		this.bitwiseOperations = indexedAccesses == null
			|| indexedAccesses.bitwiseOperations == null ? [] : indexedAccesses.bitwiseOperations.copy();
		for (entry in this.bitwiseOperations)
			entry.assertCurrent(stableIdentity, bodyRevision);
		this.arithmeticOperations = indexedAccesses == null
			|| indexedAccesses.arithmeticOperations == null ? [] : indexedAccesses.arithmeticOperations.copy();
		for (entry in this.arithmeticOperations)
			entry.assertCurrent(stableIdentity, bodyRevision);
		this.verifiedArithmetic = [for (_ in this.arithmeticOperations) false];
		this.conditions = indexedAccesses == null || indexedAccesses.conditions == null ? [] : indexedAccesses.conditions.copy();
		this.namedPatterns = indexedAccesses == null || indexedAccesses.namedPatterns == null ? [] : indexedAccesses.namedPatterns.copy();
		for (entry in this.namedPatterns)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.conditions)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.equalities)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.arrayAccesses)
			entry.assertCurrent(stableIdentity, bodyRevision);
		this.localWrites = localWrites == null ? [] : localWrites.copy();
		this.callArguments = callArguments == null ? [] : callArguments.copy();
		this.lambdas = lambdas == null ? [] : lambdas.copy();
		for (entry in this.lambdas)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.callArguments)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.localWrites)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.objectAccesses)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.casts)
			entry.assertCurrent(stableIdentity, bodyRevision);
		for (entry in this.aggregates)
			entry.assertCurrent(stableIdentity, bodyRevision);
		fingerprint = TypedBodyFingerprint.exactExpression(HxFieldDecl.getInit(declaration));
		this.localCatalog = localCatalog;
		this.fieldReadCatalog = fieldReadCatalog == null ? new TypedBackendFieldReadCatalog([]) : fieldReadCatalog;
		this.runtimeTypeCatalog = runtimeTypeCatalog == null ? new TypedBackendRuntimeTypeCatalog(stableIdentity, bodyRevision, []) : runtimeTypeCatalog;
		this.runtimeTypeCatalog.assertOwner(stableIdentity, bodyRevision);
		this.runtimeTypeCatalog.assertMarkers(TypedRuntimeTypeSource.inExpression(HxFieldDecl.getInit(declaration)));
		this.constructorCatalog = constructorCatalog == null ? new TypedBackendConstructorCatalog(stableIdentity, bodyRevision, []) : constructorCatalog;
		this.constructorCatalog.assertOwner(stableIdentity, bodyRevision);
		this.constructorCatalog.assertExpressions(TypedConstructorSource.inExpression(HxFieldDecl.getInit(declaration)));
		}

	/** Capture facts belong to this exact field body and its lowered closure occurrences. */
	public function requireCaptureCatalog():TypedBackendCaptureCatalog {
		final catalog = captureCatalogForLookup();
		catalog.assertCurrent();
		return catalog;
	}

	/** Query an exact callable occurrence without validating the entire initializer twice. */
	public function findCallableExpression(expression:HxExpr):Null<TypedExpr> {
		return captureCatalogForLookup().findCallableExpression(expression);
	}

	/** Keep lazy construction and owner checks shared while each public query validates freshness. */
	function captureCatalogForLookup():TypedBackendCaptureCatalog {
		if (captureCatalog == null)
			captureCatalog = new TypedBackendCaptureCatalog(FieldInitializer(source, lowered, declaration), localCatalog);
		captureCatalog.assertOwner(stableIdentity, bodyRevision);
		return captureCatalog;
	}

	public function getStableIdentity():String
		return stableIdentity;

	/** Authorize an unassigned local only when its original declaration has no initializer. */
	public function assertUninitializedLocal(binding:TyLocalBinding):Void {
		assertCurrent();
		if (binding == null || binding.getKind() != Variable)
			throw "uninitialized initializer local requires an ordinary source binding";
		final name = localCatalog.projectedName(binding);
		var matches = 0;
		var uninitialized = false;
		TypedBackendSourceWalk.expression(getExpression(), expression -> {
			switch expression {
				case EVariableDeclaration(target, _, value, _, _, isStatic) if (target == name):
					matches++;
					uninitialized = value == null && !isStatic;
				case _:
			}
		});
		if (matches != 1 || !uninitialized)
			throw "explicit initializer local initialization cannot be omitted";
	}

	/** Initializer lambdas cannot borrow a method's return conversion facts. */
	public function findLambda(expression:HxExpr):Null<TypedBackendLambdaOccurrence> {
		for (entry in lambdas)
			if (entry.expression == expression) {
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/** Field initializers retain their own method-value selections, including receiver effects. */
	public function findMethodUse(expression:HxExpr):Null<TypedBackendMethodOccurrence> {
		for (entry in methods)
			if (entry.getExpression() == expression) {
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/** Only the original live call object can supply a selected native binding. */
	public function findInstanceCall(expression:HxExpr):Null<TypedBackendInstanceCallOccurrence> {
		for (entry in instanceCalls)
			if (entry.getExpression() == expression) {
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	public function getRuntimeTypeCatalog():TypedBackendRuntimeTypeCatalog
		return runtimeTypeCatalog;

	public function getConstructorCatalog():TypedBackendConstructorCatalog
		return constructorCatalog;

	/** Static and instance initializers own their call conversions independently of methods. */
	public function findCallArgumentType(expression:HxExpr):Null<TyType> {
		final argument = findCallArgument(expression);
		return argument == null ? null : argument.type;
	}

	/** Initializer-owned callable adaptation uses the same occurrence checks as scalar conversion. */
	public function findCallArgument(expression:HxExpr):Null<TypedBackendCallArgument> {
		for (entry in callArguments)
			if (entry.expression == expression) {
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/** An initializer remains its own executable; it never borrows a method's local or aggregate facts. */
	public function assertCurrent():Void {
		if (fingerprint != TypedBodyFingerprint.exactExpression(getExpression()))
			throw "field initializer projection was mutated";
	}

	public function requireExpression(expression:HxExpr):Void {
		assertCurrent();
		var found = false;
		TypedBackendSourceWalk.expression(getExpression(), value -> {
			if (value == expression)
				found = true;
		});
		if (!found)
			throw "expression is absent from the current initializer projection";
	}

	/** Initializer collection operations retain their own types and executable ownership. */
	public function requireCollectionControl(expression:HxExpr):TypedBackendCollectionControl {
		requireExpression(expression);
		for (entry in collectionControls)
			if (entry.expression == expression) {
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		throw "collection control is absent from this exact initializer projection";
	}

	/** Initializer locals use their own storage facts and exact destination occurrences. */
	public function requireLocalWrite(name:String, expression:HxExpr):TypedBackendLocalWrite {
		assertCurrent();
		var present = false;
		TypedBackendSourceWalk.expression(getExpression(), node -> {
			if (TypedBackendLocalWrite.matchesExpression(node, name, expression))
				present = true;
		});
		if (present)
			for (entry in localWrites)
				if (entry.projectedName == name && entry.expression == expression) {
					entry.assertCurrent(stableIdentity, bodyRevision);
					if (localCatalog.projectedName(entry.binding) != name)
						throw "initializer local write destination changed after projection";
					return entry;
				}
		throw "local write is absent from this exact initializer projection";
	}

	public function requireAggregate(expression:HxExpr):TypedBackendAggregateOccurrence {
		requireExpression(expression);
		for (entry in aggregates)
			if (entry.getExpression() == expression) {
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		throw "aggregate is not an exact occurrence in this initializer projection";
	}

	/** Structural accesses retain initializer ownership instead of borrowing a method's facts. */
	public function findObjectAccess(expression:HxExpr):Null<TypedBackendObjectAccess> {
		for (entry in objectAccesses)
			if (entry.expression == expression) {
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/** Initializer array accesses cannot borrow a function's element storage facts. */
	public function findArrayAccess(expression:HxExpr):Null<TypedBackendArrayAccess> {
		for (entry in arrayAccesses)
			if (entry.expression == expression) {
				requireCaptureCatalog();
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/** Conditions retain their checked type only in the original executable revision. */
	public function findCondition(expression:HxExpr):Null<TypedBackendCondition> {
		for (entry in conditions)
			if (entry.expression == expression) {
				requireCaptureCatalog();
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/** Field initializers retain their own case selections, including those inside closures. */
	public function findNamedPattern(pattern:HxSwitchPattern):Null<TypedNamedPattern> {
		for (entry in namedPatterns)
			if (entry.pattern == pattern) {
				assertCurrent();
				entry.assertCurrent(stableIdentity, bodyRevision);
				var present = false;
				TypedBackendSourceWalk.expression(HxFieldDecl.getInit(declaration),
					expression -> TypedBackendNamedPattern.inExpression(expression, candidate -> {
						if (candidate == pattern)
							present = true;
					}));
				if (!present)
					throw "named pattern is absent from its executable initializer";
				return entry.selection;
			}
		return null;
	}

	/** Initializer bitwise operations cannot borrow facts from a method or another field. */
	public function findBitwise(expression:HxExpr):Null<TypedBackendBitwiseOccurrence> {
		for (entry in bitwiseOperations)
			if (entry.expression == expression) {
				requireCaptureCatalog();
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/** Initializer arithmetic cannot borrow facts from a method or another field. */
	public function findArithmetic(expression:HxExpr):Null<TypedBackendArithmeticOccurrence> {
		for (index in 0...arithmeticOperations.length) {
			final entry = arithmeticOperations[index];
			if (entry.expression == expression) {
				// The emitter asks for the same operator many times while it classifies
				// nested operands. The projected body cannot change, so walking it once
				// per entry proves membership; later lookups reuse that proof.
				if (!verifiedArithmetic[index]) {
					requireCaptureCatalog();
					requireExpression(expression);
					entry.assertCurrent(stableIdentity, bodyRevision);
					verifiedArithmetic[index] = true;
				}
				return entry;
			}
		}
		return null;
	}

	/** The line and argument facts of this exact `trace(...)` call in this executable, or null. */
	public function findTrace(expression:HxExpr):Null<TypedBackendTraceOccurrence> {
		for (entry in traces)
			if (entry.expression == expression) {
				requireCaptureCatalog();
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/**
		The checked type of `operand` when it is one side of a String
		concatenation in this executable, or null. Only the original operand
		object qualifies; an equal copy cannot borrow its type.
	**/
	public function findStringConcatOperandType(operand:HxExpr):Null<TyType> {
		for (index in 0...stringConcats.length) {
			final entry = stringConcats[index];
			final type = entry.operandType(operand);
			if (type != null) {
				// The emitter asks for every operand of long chains. The projected
				// body cannot change, so one membership walk per entry suffices.
				if (!verifiedStringConcats[index]) {
					requireCaptureCatalog();
					requireExpression(entry.expression);
					entry.assertCurrent(stableIdentity, bodyRevision);
					verifiedStringConcats[index] = true;
				}
				return type;
			}
		}
		return null;
	}

	/** Every place typing let a function value enter a `Function` slot other than a call argument or a plain local. */
	public function getFunctionConstraintFlows():Array<TypedBackendFunctionConstraintFlow>
		return functionConstraintFlows.copy();

	/** The local writes of this executable, including generated result locals, that store a function value in a `Function` slot. */
	public function getFunctionConstraintLocalWrites():Array<TypedBackendLocalWrite>
		return localWrites.filter(write -> TyFunctionConstraint.reaches(write.binding.getType(), write.sourceType));

	/** The call arguments of this executable that pass a function value to a `Function` slot. */
	public function getFunctionConstraintArguments():Array<TypedBackendCallArgument>
		return callArguments.filter(argument -> TyFunctionConstraint.reaches(argument.expectedType, argument.type));

	/** The unchecked casts of this executable that convert a function value directly to `Function`. */
	public function getFunctionConstraintCasts():Array<TypedBackendCastOccurrence>
		return casts.filter(castOccurrence -> castOccurrence.isUnchecked()
			&& TyFunctionConstraint.isFunctionConstraint(castOccurrence.getTargetType())
			&& TyFunctionConstraint.isFunctionValue(castOccurrence.getSourceType()));

	/** Initializer equality cannot borrow facts from a method or another field. */
	public function findEquality(expression:HxExpr):Null<TypedBackendEqualityOccurrence> {
		for (entry in equalities)
			if (entry.expression == expression) {
				requireCaptureCatalog();
				requireExpression(expression);
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/** Retained casts carry exact types only while their original expression belongs to this initializer. */
	public function findCast(expression:HxExpr):Null<TypedBackendCastOccurrence> {
		if (expression.match(EUntyped(_))) {
			requireExpression(expression);
			return null;
		}
		return findConversion(expression);
	}

	/** An unchecked initializer still needs its exact source and destination representations. */
	public function findUntyped(expression:HxExpr):Null<TypedBackendCastOccurrence> {
		return expression.match(EUntyped(_)) ? findConversion(expression) : null;
	}

	function findConversion(expression:HxExpr):Null<TypedBackendCastOccurrence> {
		requireExpression(expression);
		for (entry in casts)
			if (entry.getExpression() == expression) {
				entry.assertCurrent(stableIdentity, bodyRevision);
				return entry;
			}
		return null;
	}

	/** Initializer dependencies use resolved fields, never a qualifier's source spelling. */
	public function findField(expression:HxExpr):Null<TypedBackendFieldOccurrence> {
		for (entry in fields)
			if (entry.getExpression() == expression) {
				entry.assertCurrent(stableIdentity, bodyRevision);
				var found = false;
				TypedBackendSourceWalk.expression(getExpression(), value -> {
					if (value == expression)
						found = true;
				});
				if (!found)
					throw "field occurrence is absent from the current initializer projection";
				return entry;
			}
		return null;
	}

	/** Initializers own their constructor facts even when their body contains lowered statements. */
	public function requireConstructor(expression:HxExpr):TypedBackendConstructorOccurrence {
		if (TypedConstructorSource.inExpression(getExpression()).indexOf(expression) < 0)
			throw "constructor is absent from the current initializer projection";
		return constructorCatalog.require(expression, stableIdentity, bodyRevision);
	}

	/** Select an operand only from this exact initializer projection and revision. */
	public function requireRuntimeType(expression:HxExpr):TypedBackendRuntimeTypeOccurrence {
		if (TypedRuntimeTypeSource.inExpression(getExpression()).indexOf(expression) < 0)
			throw "runtime type operand is absent from the current initializer projection";
		return runtimeTypeCatalog.require(expression, stableIdentity, bodyRevision);
	}

	public function getBodyRevision():String
		return bodyRevision;

	public function getField():TyFieldInfo
		return field;

	/** Preserve the checked value type for target storage conversions, including Bool into Dynamic. */
	public function getResultType():TyType {
		assertCurrent();
		return source.getExpression().getType();
	}

	public function getDeclaration():HxFieldDecl
		return declaration;

	public function getExpression():HxExpr
		return HxFieldDecl.getInit(declaration);

	public function getLocalCatalog():TypedBackendLocalCatalog
		return localCatalog;

	public function getFieldReadCatalog():TypedBackendFieldReadCatalog
		return fieldReadCatalog;
}
