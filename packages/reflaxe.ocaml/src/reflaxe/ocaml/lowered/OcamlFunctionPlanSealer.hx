package reflaxe.ocaml.lowered;

import reflaxe.ocaml.lowered.OcamlCallableReturnControl;
#if (macro || reflaxe_runtime)
import haxe.macro.Expr.Position;
import haxe.macro.Type;
import haxe.macro.Type.TypedExpr;
#if (macro || reflaxe_host)
import reflaxe.ocaml.util.OcamlTypeTools as TypeTools;
#else
import haxe.macro.TypeTools;
#end
import haxe.macro.TypedExprTools;
import reflaxe.data.ClassFuncData;
import reflaxe.lifecycle.LexicalLocalIdentityPlan;
import reflaxe.ocaml.CompilationContext;
import reflaxe.ocaml.lowered.OcamlArrayLiteralProducerPlan;
import reflaxe.ocaml.lowered.OcamlArrayLiteralProducerPlan.OcamlArrayLiteralProducerPlanner;
import reflaxe.ocaml.lowered.OcamlArrayReadPlan;
import reflaxe.ocaml.lowered.OcamlArrayReadPlan.OcamlArrayReadPlanner;
import reflaxe.ocaml.lowered.OcamlArrayIteratorPlan;
import reflaxe.ocaml.lowered.OcamlArrayIteratorPlan.OcamlArrayIteratorPlanner;
import reflaxe.ocaml.lowered.OcamlDynamicEqualityPlan.OcamlDynamicEqualityPlanner;
import reflaxe.ocaml.lowered.OcamlDynamicStringPlan.OcamlDynamicStringPlanner;
import reflaxe.ocaml.lowered.OcamlStaticStringPlan.OcamlStaticStringPlanner;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallableBoundaryPlan;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallPlanner;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallValuePlan;
import reflaxe.ocaml.lowered.OcamlContainerElementPlan;
import reflaxe.ocaml.lowered.OcamlContainerElementPlan.OcamlContainerElementPlanner;
import reflaxe.ocaml.lowered.OcamlBytesAccessPlan;
import reflaxe.ocaml.lowered.OcamlBytesAccessPlan.OcamlBytesAccessPlanner;
import reflaxe.ocaml.lowered.OcamlBytesMutationPlan;
import reflaxe.ocaml.lowered.OcamlBytesMutationPlan.OcamlBytesMutationPlanner;
import reflaxe.ocaml.lowered.OcamlBytesProducerPlan;
import reflaxe.ocaml.lowered.OcamlBytesProducerPlan.OcamlBytesProducerPlanner;
import reflaxe.ocaml.lowered.OcamlBytesReadPlan;
import reflaxe.ocaml.lowered.OcamlBytesReadPlan.OcamlBytesReadPlanner;
import reflaxe.ocaml.lowered.OcamlAnonymousStructurePlan;
import reflaxe.ocaml.lowered.OcamlAnonymousStructurePlan.OcamlAnonymousStructurePlanner;
import reflaxe.ocaml.lowered.OcamlStructuralFieldPlan;
import reflaxe.ocaml.lowered.OcamlStructuralFieldPlan.OcamlStructuralFieldPlanner;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlPlanner;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlPayloadConversion;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlTransferKind;
import reflaxe.ocaml.lowered.OcamlControlAdmission.OcamlControlAdmissionStatus;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry.OcamlNestedFunctionIdentity;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry.OcamlSealedNestedFunctionPlan;
import reflaxe.ocaml.lowered.OcamlFunctionPreparationTelemetry.OcamlFunctionPreparationTelemetrySession;
import reflaxe.ocaml.lowered.OcamlFunctionResultBoundary;
import reflaxe.ocaml.lowered.OcamlTypedFunctionResultBoundary;
import reflaxe.ocaml.lowered.OcamlLocalRepresentationPlan;
import reflaxe.ocaml.lowered.OcamlLocalRepresentationPlan.OcamlLocalCarrierConversion;
import reflaxe.ocaml.lowered.OcamlLocalRepresentationPlanner;
import reflaxe.ocaml.lowered.OcamlLocalStoragePlanner;
import reflaxe.ocaml.lowered.OcamlIMapInterfacePlan;
import reflaxe.ocaml.lowered.OcamlIMapInterfacePlan.OcamlIMapInterfacePlanner;
import reflaxe.ocaml.lowered.OcamlLoweredOrigin.OcamlLoweredSourceSpan;
import reflaxe.ocaml.lowered.OcamlLoweredPlace.OcamlLoweredPlaceOperation;
import reflaxe.ocaml.lowered.OcamlRepresentationModel.OcamlRepresentationDomain;
import reflaxe.ocaml.lowered.OcamlReflectComparePlan;
import reflaxe.ocaml.lowered.OcamlReflectComparePlan.OcamlReflectComparePlanner;
import reflaxe.ocaml.lowered.OcamlReflectRuntimeUsePlan.OcamlReflectRuntimeUsePlanner;
import reflaxe.ocaml.lowered.OcamlStdIsOfTypePlan.OcamlStdIsOfTypePlanner;
import reflaxe.ocaml.lowered.OcamlTypeOfPlan.OcamlTypeOfPlanner;
import reflaxe.ocaml.lowered.OcamlIntUnaryPlan.OcamlIntUnaryPlanner;
import reflaxe.ocaml.lowered.OcamlStringFromCharCodePlan.OcamlStringFromCharCodePlanner;
import reflaxe.ocaml.lowered.OcamlStringEqualityPlan.OcamlStringEqualityPlanner;
import reflaxe.ocaml.lowered.OcamlEnumIdentityPlan.OcamlEnumIdentityPlanner;
import reflaxe.ocaml.lowered.OcamlMapIdentityPlan.OcamlMapIdentityPlanner;
import reflaxe.ocaml.lowered.OcamlStringMethodPlan.OcamlStringMethodPlanner;
import reflaxe.ocaml.lowered.OcamlStringFieldPlan.OcamlStringFieldPlanner;

private typedef OcamlPlaceRuntimeFacts = {
	final decisionId:String;
	final originId:String;
	final source:OcamlLoweredSourceSpan;
	final semanticTypeId:String;
	final requirementIds:Array<String>;
}

typedef OcamlBodyFeatureMask = {
	final local:Int;
	final subtree:Int;
}

/**
	Builds every admitted lowered plan from the final preprocessed function body.

	This is the last source-semantic step for admitted place operations and local
	storage. It plans both from the same body revision, rejects an admitted
	operation that lost early protection, and seals one function record before
	syntax construction begins.
**/
class OcamlFunctionPlanSealer {
	static inline final F_ARRAY_DECL = 1 << 0;
	static inline final F_ARRAY_ACCESS = 1 << 1;
	static inline final F_EQ_OP = 1 << 2;
	static inline final F_SWITCH = 1 << 3;
	static inline final F_ADD_OP = 1 << 4;
	static inline final F_OBJECT_DECL = 1 << 5;
	static inline final F_NESTED_FUNCTION = 1 << 6;
	static inline final F_INT_UNOP = 1 << 7;
	static inline final F_CALL_OR_NEW = 1 << 8;
	static inline final F_ENUM_FIELD = 1 << 9;
	static inline final F_STRUCTURAL_FIELD = 1 << 10;
	static inline final F_REFLECT_STATIC = 1 << 11;
	static inline final F_REFLECT_COMPARE = 1 << 12;
	static inline final F_STD_STRING = 1 << 13;
	static inline final F_STD_IS_OF_TYPE = 1 << 14;
	static inline final F_TYPE_OF = 1 << 15;
	static inline final F_STRING_FROM_CHAR_CODE = 1 << 16;
	static inline final F_STRING_INSTANCE_METHOD = 1 << 17;
	static inline final F_STRING_LENGTH_FIELD = 1 << 18;
	static inline final F_BYTES_CLASS = 1 << 19;
	static inline final F_ARRAY_ITERATOR = 1 << 20;
	static inline final F_CONTROL = 1 << 21;

	/** Single-pass feature pre-scan splitting enclosing-body and whole-subtree triggers. */
	static function scanBodyFeatures(root:TypedExpr):OcamlBodyFeatureMask {
		var local = 0;
		var subtree = 0;
		var inNested = false;
		function visit(expression:TypedExpr):Void {
			var bits = 0;
			switch (expression.expr) {
				case TConst(_) | TLocal(_) | TTypeExpr(_) | TIdent(_):
					return;
				case TFunction(tfunc):
					subtree |= F_NESTED_FUNCTION;
					if (!inNested)
						local |= F_NESTED_FUNCTION;
					final previous = inNested;
					inNested = true;
					visit(tfunc.expr);
					inNested = previous;
					return;
				case TArrayDecl(_):
					bits = F_ARRAY_DECL;
				case TArray(_, _):
					bits = F_ARRAY_ACCESS;
				case TObjectDecl(_):
					bits = F_OBJECT_DECL | F_ARRAY_ITERATOR;
				case TSwitch(_, _, _):
					bits = F_SWITCH | F_CONTROL;
				case TIf(_, _, _) | TWhile(_, _, _) | TFor(_, _, _) | TTry(_, _) | TReturn(_) | TThrow(_) | TBreak | TContinue:
					bits = F_CONTROL;
				case TUnop(OpNeg | OpNegBits, _, _):
					bits = F_INT_UNOP;
				case TBinop(op, _, right):
					switch (op) {
						case OpEq | OpNotEq: bits = F_EQ_OP;
						case OpAdd | OpAssignOp(OpAdd): bits = F_ADD_OP;
						case OpAssign: if (mayBeArrayType(right.t)) bits = F_ARRAY_ITERATOR;
						case _:
					}
				case TVar(_, initializer) if (initializer != null && mayBeArrayType(initializer.t)):
					bits = F_ARRAY_ITERATOR;
				case TCall(_, arguments):
					bits = F_CALL_OR_NEW;
					for (argument in arguments)
						if (mayBeArrayType(argument.t)) {
							bits |= F_ARRAY_ITERATOR;
							break;
						}
				case TNew(classRef, _, _):
					bits = OcamlBytesProducerPlan.isBytesClass(classRef.get()) ? (F_CALL_OR_NEW | F_BYTES_CLASS) : F_CALL_OR_NEW;
				case TField(_, access):
					switch (access) {
						case FAnon(_): bits = F_STRUCTURAL_FIELD;
						case FEnum(_, _): bits = F_ENUM_FIELD;
						case FClosure(classData, fieldRef):
							if (classData == null)
								bits |= F_STRUCTURAL_FIELD;
							if (fieldRef.get().name == "iterator") bits |= F_ARRAY_ITERATOR;
						case FInstance(classRef, _, fieldRef):
							final classType = classRef.get();
							if (OcamlBytesProducerPlan.isBytesClass(classType)) bits = F_BYTES_CLASS; else if (classType.pack != null
								&& classType.pack.length == 0) {
								final field = fieldRef.get();
								if (classType.name == "String")
									bits = field.name == "length" ? F_STRING_LENGTH_FIELD : (field.kind.match(FMethod(_)) ? F_STRING_INSTANCE_METHOD : 0);
								else if (classType.name == "Array" && field.name == "iterator")
									bits = F_ARRAY_ITERATOR;
							}
						case FStatic(classRef, fieldRef):
							final classType = classRef.get();
							if (OcamlBytesProducerPlan.isBytesClass(classType)) bits = F_BYTES_CLASS; else if (classType.pack != null
								&& classType.pack.length == 0) {
								final fieldName = fieldRef.get().name;
								bits = switch (classType.name) {
									case "Reflect": fieldName == "compare" ? (F_REFLECT_STATIC | F_REFLECT_COMPARE) : F_REFLECT_STATIC;
									case "Std": fieldName == "string" ? F_STD_STRING : (fieldName == "isOfType" ? F_STD_IS_OF_TYPE : 0);
									case "Type": fieldName == "typeof" ? F_TYPE_OF : 0;
									case "String": fieldName == "fromCharCode" ? F_STRING_FROM_CHAR_CODE : 0;
									case _: 0;
								};
							}
						case FDynamic(_):
					}
				case _:
			}
			if (bits != 0) {
				subtree |= bits;
				if (!inNested)
					local |= bits;
			}
			TypedExprTools.iter(expression, visit);
		}
		visit(root);
		return {local: local, subtree: subtree};
	}

	static inline function has(mask:Int, flag:Int):Bool
		return (mask & flag) != 0;

	static function mayBeArrayType(type:Type):Bool {
		var current = type;
		var depth = 0;
		while (depth < 64) {
			switch (current) {
				case TInst(classRef, [_]):
					final classType = classRef.get();
					return classType.pack != null && classType.pack.length == 0 && classType.name == "Array";
				case TAbstract(abstractRef, [inner]) if (abstractRef.toString() == "Null"):
					current = inner;
					depth++;
				case TType(_, _) | TLazy(_) | TMono(_):
					return true;
				case _:
					return false;
			}
		}
		return true;
	}

	final context:CompilationContext;
	final registry:OcamlFunctionPlanRegistry;
	final representations:OcamlRepresentationRegistry;
	final staticStorage:OcamlStaticStoragePlan;
	final telemetry:Null<OcamlFunctionPreparationTelemetrySession>;

	public function new(context:CompilationContext, registry:OcamlFunctionPlanRegistry, representations:OcamlRepresentationRegistry,
			staticStorage:OcamlStaticStoragePlan, ?telemetry:OcamlFunctionPreparationTelemetrySession) {
		this.context = context;
		this.registry = registry;
		this.representations = representations;
		this.staticStorage = staticStorage;
		this.telemetry = telemetry;
	}

	inline function telemetryCheckpoint(name:String):Void {
		if (telemetry != null)
			telemetry.checkpoint(name);
	}

	/**
		Records the runtime modules and constructors required by one control plan.

		A deferred nested result can still have fully planned loops, throws, or catch
		chains. Recording each admitted family here keeps those uses available to the
		final runtime check without claiming that an unrepresented return is complete.
	**/
	function recordControlRuntimeRequirements(controls:OcamlControlPlan):Void {
		for (chain in controls.catchChains())
			context.recordCatchChainRuntimeRequirements(chain);
		for (target in controls.loopTargets()) {
			final transfers = controls.decisionsForTarget(target.id);
			if (transfers.length > 0)
				context.recordLoopRuntimeRequirements(target, transfers);
		}
		for (decision in controls.decisions())
			switch (decision.kind) {
				case OcamlControlTransferKind.Return:
					context.recordReturnRuntimeRequirement(decision);
				case OcamlControlTransferKind.Throw:
					context.recordThrowRuntimeRequirement(decision);
					final payload = decision.payload;
					if (payload != null && OcamlControlPlan.requiresEnumThrowRuntime(payload))
						context.recordEnumThrowRuntimeRequirement(decision);
				case Break, Continue:
			}
	}

	static function fail(message:String, position:Position):Dynamic {
		final diagnostic = "reflaxe.ocaml [ocaml-lowering:plan-seal]: " + message;
		#if (macro || reflaxe_host)
		haxe.macro.Context.error(diagnostic, position);
		#end
		throw diagnostic;
	}

	static function runtimeFacts(operation:OcamlLoweredPlaceOperation):OcamlPlaceRuntimeFacts {
		return switch (operation) {
			case Simple(plan): factsFromPlan(plan.id, plan.originId, plan.source, plan.semanticTypeId, plan.runtimeRequirementIds);
			case StaticSimple(plan): factsFromPlan(plan.id, plan.originId, plan.source, plan.semanticTypeId, plan.runtimeRequirementIds);
			case ArraySimple(plan): factsFromPlan(plan.id, plan.originId, plan.source, plan.semanticTypeId, plan.runtimeRequirementIds);
			case Compound(plan): factsFromPlan(plan.id, plan.originId, plan.source, plan.semanticTypeId, plan.runtimeRequirementIds);
			case StaticCompound(plan): factsFromPlan(plan.id, plan.originId, plan.source, plan.semanticTypeId, plan.runtimeRequirementIds);
			case ArrayCompound(plan): factsFromPlan(plan.id, plan.originId, plan.source, plan.semanticTypeId, plan.runtimeRequirementIds);
			case Update(plan): factsFromPlan(plan.id, plan.originId, plan.source, plan.semanticTypeId, plan.runtimeRequirementIds);
			case StaticUpdate(plan): factsFromPlan(plan.id, plan.originId, plan.source, plan.semanticTypeId, plan.runtimeRequirementIds);
			case ArrayUpdate(plan): factsFromPlan(plan.id, plan.originId, plan.source, plan.semanticTypeId, plan.runtimeRequirementIds);
		}
	}

	static function factsFromPlan(decisionId:String, originId:String, source:OcamlLoweredSourceSpan, semanticTypeId:String,
			requirementIds:Array<String>):OcamlPlaceRuntimeFacts {
		return {
			decisionId: decisionId,
			originId: originId,
			source: source,
			semanticTypeId: semanticTypeId,
			requirementIds: requirementIds
		};
	}

	/** Plans, validates, and seals one exact function-body revision. */
	public function seal(data:ClassFuncData):Void {
		final binding = registry.planningBindingFor(data);
		registry.requireFinalNativeEnumResult(data, context);
		final externalLocals = data.tfunc == null ? [] : data.tfunc.args.map(argument -> argument.v);
		final localIdentities = LexicalLocalIdentityPlan.build(binding.functionId, data.expr, externalLocals);
		registry.registerRootIdentityPlan(binding, localIdentities);
		final callPlanner = new OcamlCallPlanner(representations, binding, null, null, null, registry.callableDeclaration);
		final declaredBoundary = callPlanner.declarationBoundaryFor(data);
		final hasCallbackResult = declaredBoundary != null
			&& declaredBoundary.result != null
			&& declaredBoundary.result.callableView != null;
		// Callback returns need final local identities. Preserve the existing
		// planning order for ordinary results and their preliminary call probes.
		var callableBoundary = hasCallbackResult ? declaredBoundary : callPlanner.boundaryFor(data);
		final constructionBoundary = callPlanner.constructionBoundaryFor(data);
		telemetryCheckpoint("binding");
		final functionResultType = switch (TypeTools.follow(data.field.type)) {
			case TFun(_, result): result;
			case _: null;
		};
		if (data.expr == null) {
			if (hasCallbackResult)
				callableBoundary = callPlanner.boundaryFor(data);
			final anonymousStructures = new OcamlAnonymousStructurePlan([], []);
			final functionResultBoundary = OcamlFunctionResultBoundary.select(data, callableBoundary, representations, binding, anonymousStructures, context);
			final controls = OcamlControlPlan.notAdmitted(binding);
			final imapInterfaces = new OcamlIMapInterfacePlan(binding, new haxe.ds.ObjectMap(), new haxe.ds.ObjectMap());
			registry.sealFunction(binding, localIdentities, OcamlLocalStoragePlanner.planExpressions([], localIdentities),
				new OcamlLocalRepresentationPlan([]), new OcamlContainerElementPlan([]), new OcamlBytesAccessPlan([]), new OcamlBytesMutationPlan([]),
				new OcamlBytesProducerPlan([]), new OcamlBytesReadPlan([]), imapInterfaces, new OcamlCallPlan([]), controls, callableBoundary,
				functionResultBoundary, constructionBoundary, anonymousStructures, new OcamlStructuralFieldPlan([]), new OcamlArrayLiteralProducerPlan([]),
				new OcamlReflectComparePlan([]));
			telemetryCheckpoint("empty");
			return;
		}
		final localStorage = OcamlLocalStoragePlanner.planExpression(data.expr, localIdentities);
		var localRepresentations = OcamlLocalRepresentationPlanner.planExpression(data.expr, localIdentities, localStorage, representations, binding,
			callPlanner.preliminaryPreservesNullableBoolArgument, callPlanner.preliminaryProducesNullableBool, callPlanner.preliminaryProducesExactString,
			expression -> {
				final direct = OcamlNativeEnumRepresentation.selectDirectConstructor(expression, context);
				if (direct != null) {
					representations.selectNativeEnum(direct);
					return direct.semanticTypeId;
				}
				return callPlanner.preliminaryProducesNativeEnum(expression);
			},
			{parameters: externalLocals, boundary: declaredBoundary, declaration: registry.callableDeclaration});
		localRepresentations.requirePlanBinding(binding);
		telemetryCheckpoint("locals");
		final features = scanBodyFeatures(data.expr);
		final lm = features.local;
		final sm = features.subtree;
		final e = registry.emptyPlans;
		final hasArrayDeclSubtree = has(sm, F_ARRAY_DECL);
		final containerElements = hasArrayDeclSubtree ? OcamlContainerElementPlanner.planExpression(data.expr, binding) : e.containerElements;
		containerElements.requirePlanBinding(binding);
		if (hasArrayDeclSubtree)
			OcamlContainerElementPlanner.requireCompleteness(data.expr, binding, containerElements);
		final arrayLiteralProducers = has(lm,
			F_ARRAY_DECL) ? new OcamlArrayLiteralProducerPlanner(binding, representations).plan(data.expr) : e.arrayLiteralProducers;
		arrayLiteralProducers.requirePlanBinding(binding);
		arrayLiteralProducers.requireRepresentations(representations);
		for (decision in arrayLiteralProducers.decisions())
			context.recordArrayLiteralRuntimeRequirements(decision);
		final arrayReads = has(lm, F_ARRAY_ACCESS) ? new OcamlArrayReadPlanner(binding).plan(data.expr) : e.arrayReads;
		arrayReads.requirePlanBinding(binding);
		for (decision in arrayReads.decisions())
			context.recordArrayReadRuntimeRequirements(decision);
		for (decision in arrayReads.dynamicDecisions())
			context.recordDynamicBracketReadRuntimeRequirements(decision);
		final arrayIterators = has(lm, F_ARRAY_ITERATOR) ? new OcamlArrayIteratorPlanner(binding).plan(data.expr) : e.arrayIterators;
		arrayIterators.requirePlanBinding(binding);
		for (decision in arrayIterators.decisions())
			context.recordArrayIteratorRuntimeRequirements(decision);
		final dynamicEquality = has(lm, F_EQ_OP | F_SWITCH) ? new OcamlDynamicEqualityPlanner(binding).plan(data.expr) : e.dynamicEquality;
		dynamicEquality.requirePlanBinding(binding);
		for (decision in dynamicEquality.decisions())
			context.recordDynamicEqualityRuntimeRequirement(decision);
		final hasStr = has(lm, F_ADD_OP | F_STD_STRING | F_REFLECT_STATIC);
		final dynamicString = hasStr ? new OcamlDynamicStringPlanner(binding).plan(data.expr) : e.dynamicString;
		dynamicString.requirePlanBinding(binding);
		for (decision in dynamicString.decisions())
			context.recordDynamicStringRuntimeRequirement(decision);
		final staticString = hasStr ? new OcamlStaticStringPlanner(binding).plan(data.expr) : e.staticString;
		staticString.requirePlanBinding(binding);
		for (decision in staticString.decisions())
			context.recordStaticStringRuntimeRequirement(decision);
		telemetryCheckpoint("containers");
		final imapInterfaces = new OcamlIMapInterfacePlanner(context, binding, staticStorage, localIdentities).plan(data.expr, functionResultType);
		for (conversion in imapInterfaces.conversions())
			context.recordIMapInterfaceRuntimeRequirements(conversion);
		for (alias in imapInterfaces.storageAliases())
			context.recordIMapStorageAliasRuntimeRequirements(alias);
		// Seal nested callable results before calls in the enclosing body. A local
		// function can select a representation, such as Null<Enum>, that its later
		// call occurrence must consume from this same program revision.
		final hasNested = has(lm, F_NESTED_FUNCTION);
		if (hasNested)
			sealNestedFunctions(data.expr, binding, localIdentities, localRepresentations, localStorage);
		telemetryCheckpoint("nested");
		final nestedFunctionResults = hasNested ? representedNestedFunctionResults(data.expr) : null;
		final finalCallPlanner = new OcamlCallPlanner(representations, binding, localRepresentations, localIdentities, (callee, semanticTypeId) -> {
			if (nestedFunctionResults == null)
				return false;
			final local = switch (unwrapTransparent(callee).expr) {
				case TLocal(value): value;
				case _: null;
			};
			if (local == null)
				return false;
			// A later write can replace the literal, including through a closure.
			// The complete storage plan already records both forms of mutation.
			if (localStorage.decisionFor(localIdentities.requireHostId(local.id).id) != null)
				return false;
			final result = nestedFunctionResults.get(local.id);
			return result != null && result.outputSemanticTypeId == semanticTypeId;
		}, registry.callableDeclaration);
		final calls = has(sm, F_CALL_OR_NEW) ? finalCallPlanner.plan(data.expr, callPlanner) : new OcamlCallPlan([], localIdentities);
		if (hasCallbackResult)
			callableBoundary = finalCallPlanner.boundaryFor(data);
		final hasEq = has(lm, F_EQ_OP);
		if (hasEq) {
			final callbackExpressions = new OcamlCallableExpressionPlanner(representations, binding, localRepresentations, localIdentities,
				(owner, field) -> registry.callableDeclaration(OcamlCallPlanner.calleeId(owner, field)), calls.decisionFor);
			final comparisons = callbackExpressions.comparisons(data.expr);
			if (comparisons.length > 0) {
				localRepresentations = localRepresentations.withCallableComparisons(comparisons);
				localRepresentations.requirePlanBinding(binding);
			}
		}
		final reflectCompare = has(sm, F_REFLECT_COMPARE) ? new OcamlReflectComparePlanner(binding).plan(data.expr) : e.reflectCompare;
		for (decision in reflectCompare.decisions())
			context.recordReflectCompareRuntimeRequirements(decision);
		final reflectRuntimeUses = has(lm, F_REFLECT_STATIC) ? new OcamlReflectRuntimeUsePlanner(binding).plan(data.expr) : e.reflectRuntimeUses;
		for (decision in reflectRuntimeUses.decisions())
			context.recordReflectRuntimeUseRequirement(decision);
		final stdIsOfType = has(lm, F_STD_IS_OF_TYPE) ? new OcamlStdIsOfTypePlanner(binding).plan(data.expr) : e.stdIsOfType;
		for (decision in stdIsOfType.decisions())
			context.recordStdIsOfTypeRuntimeRequirement(decision);
		final typeOf = has(lm, F_TYPE_OF) ? new OcamlTypeOfPlanner(binding).plan(data.expr) : e.typeOf;
		for (decision in typeOf.decisions())
			context.recordTypeOfRuntimeRequirement(decision);
		final intUnary = has(lm, F_INT_UNOP) ? new OcamlIntUnaryPlanner(binding).plan(data.expr) : e.intUnary;
		for (decision in intUnary.decisions())
			context.recordIntUnaryRuntimeRequirement(decision);
		final stringFromCharCode = has(lm, F_STRING_FROM_CHAR_CODE) ? new OcamlStringFromCharCodePlanner(binding).plan(data.expr) : e.stringFromCharCode;
		for (decision in stringFromCharCode.decisions())
			context.recordStringFromCharCodeRuntimeRequirement(decision);
		final stringEquality = hasEq ? new OcamlStringEqualityPlanner(binding).plan(data.expr) : e.stringEquality;
		final enumIdentity = has(lm, F_EQ_OP | F_ENUM_FIELD) ? new OcamlEnumIdentityPlanner(binding).plan(data.expr) : e.enumIdentity;
		final mapIdentity = hasEq ? new OcamlMapIdentityPlanner(binding).plan(data.expr) : e.mapIdentity;
		enumIdentity.recordRequirements(context.runtimeRequirements);
		for (decision in stringEquality.decisions())
			context.recordStringEqualityRuntimeRequirement(decision);
		final stringMethods = has(lm, F_STRING_INSTANCE_METHOD) ? new OcamlStringMethodPlanner(binding).plan(data.expr) : e.stringMethods;
		for (decision in stringMethods.decisions())
			context.recordStringMethodRuntimeRequirement(decision);
		final stringFields = has(lm, F_STRING_LENGTH_FIELD) ? new OcamlStringFieldPlanner(binding).plan(data.expr) : e.stringFields;
		for (decision in stringFields.decisions())
			context.recordStringFieldRuntimeRequirement(decision);
		telemetryCheckpoint("calls_and_scalars");
		final anonymousStructures = has(sm,
			F_OBJECT_DECL) ? new OcamlAnonymousStructurePlanner(binding, representations).plan(data.expr) : e.anonymousStructures;
		var functionResultBoundary = OcamlFunctionResultBoundary.select(data, callableBoundary, representations, binding, anonymousStructures, context);
		final structuralFields = has(sm,
			F_STRUCTURAL_FIELD) ? new OcamlStructuralFieldPlanner(binding, calls, imapInterfaces, anonymousStructures, representations,
				localIdentities).plan(data.expr) : e.structuralFields;
		final hasBytes = has(sm, F_BYTES_CLASS);
		final bytesAccesses = hasBytes ? new OcamlBytesAccessPlanner(binding, representations).plan(data.expr) : e.bytesAccesses;
		final bytesMutations = hasBytes ? new OcamlBytesMutationPlanner(binding, representations).plan(data.expr) : e.bytesMutations;
		final bytesProducers = hasBytes ? new OcamlBytesProducerPlanner(binding, representations).plan(data.expr) : e.bytesProducers;
		final bytesReads = hasBytes ? new OcamlBytesReadPlanner(binding, representations).plan(data.expr) : e.bytesReads;
		final controls = new OcamlControlPlanner(representations, localRepresentations, binding, localIdentities, arrayLiteralProducers,
			localStorage).plan(data.expr, functionResultBoundary, OcamlTypedFunctionResultBoundary.fromDeclaration(data, binding),
				callableBoundary == null ? null : callableBoundary.callbackReturns, !has(lm, F_CONTROL));
		for (control in controls.decisions()) {
			final payload = control.payload;
			if (hasCallbackResult && control.kind == Return && (payload == null || payload.conversion != BoxAndRecoverCallableView))
				throw "reflaxe.ocaml [callback-return-control:missing-preparation]: callback return cannot use an ordinary function payload";
			if (payload != null && payload.conversion == BoxAndRecoverCallableView)
				OcamlCallableReturnControl.requireJoin({
					binding: binding,
					source: control.source,
					returnId: payload.callbackReturnId,
					returnRevision: payload.callbackReturnRevision,
					semanticTypeId: payload.outputSemanticTypeId,
					carrierTypeId: payload.outputCarrierTypeId,
					representationId: payload.outputRepresentationId
				}, callableBoundary == null || callableBoundary.callbackReturns == null ? [] : callableBoundary.callbackReturns);
		}
		requireCompleteCatchCoverage(controls, data.expr.pos);
		functionResultBoundary = OcamlFunctionResultBoundary.retainAfterControlPlanning(functionResultBoundary,
			Lambda.exists(controls.decisions(), decision -> decision.kind == OcamlControlTransferKind.Return));
		telemetryCheckpoint("structures_and_control");
		final moduleId = data.classType.module;
		final typeName = data.classType.name;
		final planner = new OcamlPlaceAssignmentPlanner(context, moduleId, typeName, representations, localRepresentations, localIdentities, staticStorage,
			binding);
		final seen:Map<String, Bool> = [];
		final markerOriginIds:Array<String> = [];

		function visit(expression:TypedExpr):Void {
			switch (expression.expr) {
				case TMeta(metadata, child) if (metadata.name == OcamlLoweredOrigin.PLACE_META):
					final originId = OcamlLoweredOrigin.readPlaceId(metadata);
					if (originId == null)
						fail("a final place marker has no valid stable identity", expression.pos);
					if (seen.exists(originId))
						fail('place origin "$originId" occurs more than once in function "${data.id}"', expression.pos);
					seen.set(originId, true);
					final operation = planner.plan(metadata, child);
					if (operation == null)
						fail('place origin "$originId" no longer wraps an operation admitted by the final typed planner', child.pos);
					final errors = OcamlPlaceAssignmentValidator.validate(operation);
					if (errors.length > 0)
						fail(errors.join("; ") + ' (origin "$originId")', child.pos);
					validateRepresentationReferences(operation, binding.programRevision, child.pos);
					final runtime = runtimeFacts(operation);
					context.recordPlaceRuntimeRequirements(runtime.decisionId, runtime.originId, runtime.source, runtime.semanticTypeId,
						runtime.requirementIds);
					registry.register(binding, operation);
					markerOriginIds.push(originId);
					// The wrapper owns this operation. Continue with its children so a
					// nested origin receives its own independently sealed plan.
					TypedExprTools.iter(child, visit);
				case _:
					if (OcamlPlaceInputPolicy.admitsExpression(expression, moduleId, typeName, staticStorage)) {
						fail("an admitted assignment or update reached final planning without its early protection marker", expression.pos);
					}
					TypedExprTools.iter(expression, visit);
			}
		}

		visit(data.expr);
		telemetryCheckpoint("places");
		validateLocalRepresentationReferences(localStorage, localRepresentations, binding.programRevision, data.expr.pos);
		for (conversion in localRepresentations.conversions()) {
			if (conversion.conversion == OcamlLocalCarrierConversion.BoxExactEnumToDynamic)
				context.recordEnumDynamicLocalRuntimeRequirement(conversion);
		}
		for (conversion in localRepresentations.callableViewConversions()) {
			reflaxe.ocaml.lowered.OcamlCallableViewLocalConversion.requireRegistry(conversion, representations, binding);
			for (requirement in reflaxe.ocaml.lowered.OcamlCallableViewRuntime.requirements(conversion))
				context.runtimeRequirements.record(requirement);
		}
		if (callableBoundary != null && callableBoundary.callbackReturns != null)
			for (returned in callableBoundary.callbackReturns)
				for (requirement in reflaxe.ocaml.lowered.OcamlCallableViewRuntime.valueRequirements(OcamlCallableReturnContract.operation(returned)))
					context.runtimeRequirements.record(requirement);
		for (conversion in containerElements.decisions())
			context.recordContainerRuntimeRequirement(conversion);
		validateCallRepresentationReferences(calls, callableBoundary, constructionBoundary, binding.programRevision, data.expr.pos);
		for (call in calls.decisions()) {
			for (argument in call.arguments)
				if (argument.callbackArgument != null)
					for (requirement in reflaxe.ocaml.lowered.OcamlCallableViewRuntime.valueRequirements(argument.callbackArgument.operation))
						context.runtimeRequirements.record(requirement);
			final runtimeUsePlan = calls.runtimeUsePlanFor(call.id);
			if (runtimeUsePlan != null)
				context.recordCallRuntimeRequirements(call, runtimeUsePlan);
			if (call.standardIMapTarget != null)
				context.recordStandardIMapRuntimeRequirements(call);
			if (call.structuralIteratorTarget != null)
				context.recordStructuralIteratorRuntimeRequirements(call);
		}
		validateControlRepresentationReferences(controls, binding.programRevision, data.expr.pos);
		recordControlRuntimeRequirements(controls);
		anonymousStructures.requirePlanBinding(binding);
		anonymousStructures.requireRepresentations(representations);
		validateFunctionResultRepresentationReferences(functionResultBoundary, anonymousStructures, binding.programRevision, data.expr.pos);
		for (decision in anonymousStructures.operations())
			context.recordAnonymousStructureRuntimeRequirement(decision);
		for (decision in structuralFields.decisions())
			context.recordStructuralFieldRuntimeRequirement(decision);
		bytesAccesses.requireRepresentations(representations);
		for (decision in bytesAccesses.decisions())
			context.recordBytesAccessRuntimeRequirements(decision);
		bytesMutations.requireRepresentations(representations);
		for (decision in bytesMutations.decisions())
			context.recordBytesMutationRuntimeRequirements(decision);
		bytesProducers.requireRepresentations(representations);
		for (decision in bytesProducers.decisions())
			context.recordBytesProducerRuntimeRequirements(decision);
		bytesReads.requireRepresentations(representations);
		for (decision in bytesReads.decisions())
			context.recordBytesReadRuntimeRequirements(decision);
		registry.sealFunction(binding, localIdentities, localStorage, localRepresentations, containerElements, bytesAccesses, bytesMutations, bytesProducers,
			bytesReads, imapInterfaces, calls, controls, callableBoundary, functionResultBoundary, constructionBoundary, anonymousStructures,
			structuralFields, arrayLiteralProducers, reflectCompare, arrayReads, arrayIterators, dynamicEquality, dynamicString, staticString,
			reflectRuntimeUses, stdIsOfType, typeOf, intUnary, stringFromCharCode, stringEquality, stringMethods, stringFields, enumIdentity, mapIdentity);
		final finalError = registry.validateBinding(binding, markerOriginIds);
		if (finalError != null)
			fail(finalError, data.expr.pos);
		telemetryCheckpoint("validation");
	}

	/**
		Seals completely represented nested control using the generic function occurrence.

		A function occurrence is the literal's deterministic structural position in
		the enclosing typed body. Generic Reflaxe records it during the same traversal
		that names lexical locals, so zero-argument and argument-taking functions share
		one identity model. The typed expression remains only a request-local lookup
		key; target plans retain the stable identity and never retain another host
		object for cross-request reuse. Every nested binding also keeps the exact
		ordinary-root body revision. The registry rechecks that complete root immediately
		before syntax, so a literal does not render and hash its overlapping subtree again.
		A nested function gets a complete behavior plan only when the planner represented every return, loop transfer, and throw.
		A blocked non-empty catch is never deferred: sealing fails before syntax so a
		nested function cannot reintroduce the removed catch compiler.
	**/
	function sealNestedFunctions(body:TypedExpr, parentBinding:OcamlFunctionPlanBinding, localIdentities:LexicalLocalIdentityPlan,
			localRepresentations:OcamlLocalRepresentationPlan, localStorage:OcamlLocalStoragePlan):Void {
		function visit(expression:TypedExpr, lexicalParentBinding:OcamlFunctionPlanBinding):Void {
			switch (expression.expr) {
				case TFunction(tfunc):
					final occurrence = try {
						localIdentities.requireFunctionOccurrence(expression);
					} catch (error:Dynamic) {
						fail(Std.string(error), expression.pos);
					}
					if (occurrence.ownerId != localIdentities.ownerId
						|| !LexicalLocalIdentityPlan.isReusableFunctionOccurrenceId(occurrence.id)) {
						fail("the generic function occurrence is malformed or belongs to another lexical plan", expression.pos);
					}
					final occurrenceId = occurrence.id;
					final nestedFunctionId = OcamlFunctionPlanRegistry.nestedFunctionId(lexicalParentBinding.functionId, occurrenceId);
					final nestedBinding:OcamlFunctionPlanBinding = {
						functionId: nestedFunctionId,
						programRevision: lexicalParentBinding.programRevision,
						bodyRevision: parentBinding.bodyRevision,
						pipelineRevision: OcamlFunctionPlanRegistry.NESTED_FUNCTION_PIPELINE_REVISION
					};
					final nestedIdentity:OcamlNestedFunctionIdentity = {
						occurrenceId: occurrenceId,
						parentBinding: lexicalParentBinding,
						binding: nestedBinding
					};
					final nestedResultType:Type = switch (TypeTools.follow(tfunc.t)) {
						case TFun(_, result): result;
						case result: result;
					};
					// IMap conversion and dispatch are independent of whether the nested
					// function's return/control behavior has moved to its typed plan. Plan
					// this exact body now so syntax never reuses the enclosing function's
					// conversions or guesses an adapter from a type name.
					final imapInterfaces = new OcamlIMapInterfacePlanner(context, nestedBinding, staticStorage,
						localIdentities).plan(tfunc.expr, nestedResultType);
					imapInterfaces.requirePlanBinding(nestedBinding);
					for (conversion in imapInterfaces.conversions())
						context.recordIMapInterfaceRuntimeRequirements(conversion);
					for (alias in imapInterfaces.storageAliases())
						context.recordIMapStorageAliasRuntimeRequirements(alias);
					// Array reads belong to the nested body even when its return and catch
					// behavior still uses the older path. Seal them independently so a simple
					// iterator closure cannot inherit its parent's decisions or reach syntax
					// without an exact HxArray.get owner.
					final m = scanBodyFeatures(tfunc.expr).local;
					final e = registry.emptyPlans;
					final arrayReads = has(m, F_ARRAY_ACCESS) ? new OcamlArrayReadPlanner(nestedBinding).plan(tfunc.expr) : e.arrayReads;
					arrayReads.requirePlanBinding(nestedBinding);
					for (decision in arrayReads.decisions())
						context.recordArrayReadRuntimeRequirements(decision);
					for (decision in arrayReads.dynamicDecisions())
						context.recordDynamicBracketReadRuntimeRequirements(decision);
					final arrayIterators = has(m, F_ARRAY_ITERATOR) ? new OcamlArrayIteratorPlanner(nestedBinding).plan(tfunc.expr) : e.arrayIterators;
					arrayIterators.requirePlanBinding(nestedBinding);
					for (decision in arrayIterators.decisions())
						context.recordArrayIteratorRuntimeRequirements(decision);
					final dynamicEquality = has(m, F_EQ_OP | F_SWITCH) ? new OcamlDynamicEqualityPlanner(nestedBinding).plan(tfunc.expr) : e.dynamicEquality;
					dynamicEquality.requirePlanBinding(nestedBinding);
					for (decision in dynamicEquality.decisions())
						context.recordDynamicEqualityRuntimeRequirement(decision);
					final hasStr = has(m, F_ADD_OP | F_STD_STRING | F_REFLECT_STATIC);
					final dynamicString = hasStr ? new OcamlDynamicStringPlanner(nestedBinding).plan(tfunc.expr) : e.dynamicString;
					dynamicString.requirePlanBinding(nestedBinding);
					for (decision in dynamicString.decisions())
						context.recordDynamicStringRuntimeRequirement(decision);
					final staticString = hasStr ? new OcamlStaticStringPlanner(nestedBinding).plan(tfunc.expr) : e.staticString;
					staticString.requirePlanBinding(nestedBinding);
					for (decision in staticString.decisions())
						context.recordStaticStringRuntimeRequirement(decision);
					final reflectRuntimeUses = has(m,
						F_REFLECT_STATIC) ? new OcamlReflectRuntimeUsePlanner(nestedBinding).plan(tfunc.expr) : e.reflectRuntimeUses;
					reflectRuntimeUses.requirePlanBinding(nestedBinding);
					for (decision in reflectRuntimeUses.decisions())
						context.recordReflectRuntimeUseRequirement(decision);
					final stdIsOfType = has(m, F_STD_IS_OF_TYPE) ? new OcamlStdIsOfTypePlanner(nestedBinding).plan(tfunc.expr) : e.stdIsOfType;
					stdIsOfType.requirePlanBinding(nestedBinding);
					for (decision in stdIsOfType.decisions())
						context.recordStdIsOfTypeRuntimeRequirement(decision);
					final typeOf = has(m, F_TYPE_OF) ? new OcamlTypeOfPlanner(nestedBinding).plan(tfunc.expr) : e.typeOf;
					typeOf.requirePlanBinding(nestedBinding);
					for (decision in typeOf.decisions())
						context.recordTypeOfRuntimeRequirement(decision);
					final intUnary = has(m, F_INT_UNOP) ? new OcamlIntUnaryPlanner(nestedBinding).plan(tfunc.expr) : e.intUnary;
					intUnary.requirePlanBinding(nestedBinding);
					for (decision in intUnary.decisions())
						context.recordIntUnaryRuntimeRequirement(decision);
					final stringFromCharCode = has(m,
						F_STRING_FROM_CHAR_CODE) ? new OcamlStringFromCharCodePlanner(nestedBinding).plan(tfunc.expr) : e.stringFromCharCode;
					stringFromCharCode.requirePlanBinding(nestedBinding);
					for (decision in stringFromCharCode.decisions())
						context.recordStringFromCharCodeRuntimeRequirement(decision);
					final hasEq = has(m, F_EQ_OP);
					final stringEquality = hasEq ? new OcamlStringEqualityPlanner(nestedBinding).plan(tfunc.expr) : e.stringEquality;
					final enumIdentity = has(m, F_EQ_OP | F_ENUM_FIELD) ? new OcamlEnumIdentityPlanner(nestedBinding).plan(tfunc.expr) : e.enumIdentity;
					final mapIdentity = hasEq ? new OcamlMapIdentityPlanner(nestedBinding).plan(tfunc.expr) : e.mapIdentity;
					enumIdentity.recordRequirements(context.runtimeRequirements);
					stringEquality.requirePlanBinding(nestedBinding);
					for (decision in stringEquality.decisions())
						context.recordStringEqualityRuntimeRequirement(decision);
					final stringMethods = has(m, F_STRING_INSTANCE_METHOD) ? new OcamlStringMethodPlanner(nestedBinding).plan(tfunc.expr) : e.stringMethods;
					stringMethods.requirePlanBinding(nestedBinding);
					for (decision in stringMethods.decisions())
						context.recordStringMethodRuntimeRequirement(decision);
					final stringFields = has(m, F_STRING_LENGTH_FIELD) ? new OcamlStringFieldPlanner(nestedBinding).plan(tfunc.expr) : e.stringFields;
					stringFields.requirePlanBinding(nestedBinding);
					for (decision in stringFields.decisions())
						context.recordStringFieldRuntimeRequirement(decision);
					// Every nested body becomes the parent of its own children, even when
					// this function still uses the older result or control syntax. The
					// optional behavior plan does not own the lexical parent relationship.
					final childParentBinding = nestedBinding;
					var boundary = new OcamlCallPlanner(representations, nestedBinding, null, null, null,
						registry.callableDeclaration).boundaryForNestedRepresentedResult(tfunc);
					if (boundary == null)
						boundary = OcamlFunctionResultBoundary.selectNestedNullableEnumCallable(tfunc, representations, nestedBinding, context);
					final functionResultBoundary = boundary == null ? OcamlFunctionResultBoundary.selectNestedNullableEnumResult(tfunc, representations,
						nestedBinding,
						context) : (boundary.result != null
							&& OcamlCallPlan.isExactEnumToNullableResult(boundary.result) ? OcamlFunctionResultBoundary.fromNestedNullableEnum(boundary,
								tfunc, context) : OcamlFunctionResultBoundary.fromCallable(boundary));
					// Loop and exception control does not depend on whether the closure's
					// result carrier is represented. Only return planning consumes this
					// literal-producer plan and the optional result boundary.
					final arrayLiteralProducers = functionResultBoundary != null
						&& has(m,
							F_ARRAY_DECL) ? new OcamlArrayLiteralProducerPlanner(nestedBinding, representations).plan(tfunc.expr) : e.arrayLiteralProducers;
					arrayLiteralProducers.requirePlanBinding(nestedBinding);
					arrayLiteralProducers.requireRepresentations(representations);
					final controls = new OcamlControlPlanner(representations, localRepresentations, nestedBinding, localIdentities, arrayLiteralProducers,
						localStorage).plan(tfunc.expr, functionResultBoundary, OcamlTypedFunctionResultBoundary.fromNestedFunction(tfunc, nestedBinding),
							null, !has(m, F_CONTROL));
					requireCompleteCatchCoverage(controls, expression.pos);
					validateControlRepresentationReferences(controls, lexicalParentBinding.programRevision, expression.pos);
					recordControlRuntimeRequirements(controls);
					// A represented signature alone cannot promise that every early
					// return already uses its carrier. When control chose a typed
					// conversion (e.g. Null<Bool> to Bool), retain that whole plan
					// without publishing a conflicting callable boundary.
					final payload = controls.returnBoundaryDecision()?.payload;
					final inferred = payload != null
						&& payload.outputSemanticTypeId == functionResultBoundary?.result?.outputSemanticTypeId
						&& OcamlControlPlan.isAdmittedTypedFunctionReturnPayload(payload, nestedBinding.functionId);
					if (functionResultBoundary == null || inferred) {
						registry.deferNestedFunction(expression, nestedIdentity, localIdentities, imapInterfaces, arrayReads, arrayIterators, dynamicEquality,
							controls, "The typed function literal is outside the existing represented-result callable boundary.", dynamicString, staticString,
							reflectRuntimeUses, stdIsOfType, typeOf, intUnary, stringFromCharCode, stringEquality, stringMethods, stringFields, enumIdentity,
							mapIdentity);
					} else {
						// A nested function can read a local declared by its enclosing function.
						// Reuse the enclosing function's sealed representation choices so an exact
						// captured value, such as a monomorphic class record, crosses an early
						// return with the same carrier. The nested planner still sees only locals
						// present in its typed body and validates every selected representation
						// against the current complete-program revision.
						// An unsupported transfer or catch is omitted from the admitted lists.
						// Compare both the family flags and the observed catch count so one valid
						// return cannot make a partly represented closure look complete.
						final allControlFamiliesAdmitted = controls.returnFamilyAdmitted && controls.loopFamilyAdmitted && controls.throwFamilyAdmitted;
						final allCatchOccurrencesAdmitted = controls.catchChains().length == controls.catchOccurrenceCount();
						if (!allControlFamiliesAdmitted
							|| !allCatchOccurrencesAdmitted
							|| (boundary != null && !controls.hasReturnTransfers())) {
							registry.deferNestedFunction(expression, nestedIdentity, localIdentities, imapInterfaces, arrayReads, arrayIterators,
								dynamicEquality, controls,
								"The typed function literal has a represented result, but at least one return, loop, throw, or catch occurrence is not represented by its nested control plan.",
								dynamicString, staticString, reflectRuntimeUses, stdIsOfType, typeOf, intUnary, stringFromCharCode, stringEquality,
								stringMethods, stringFields, enumIdentity, mapIdentity);
						} else {
							if (boundary != null)
								validateBoundaryRepresentationReferences(boundary, lexicalParentBinding.programRevision, expression.pos);
							validateFunctionResultRepresentationReferences(functionResultBoundary, new OcamlAnonymousStructurePlan([], []),
								lexicalParentBinding.programRevision, expression.pos);
							final plan:OcamlSealedNestedFunctionPlan = {
								occurrenceId: occurrenceId,
								parentBinding: lexicalParentBinding,
								binding: nestedBinding,
								callableBoundary: boundary,
								functionResultBoundary: functionResultBoundary,
								controls: controls,
								arrayLiteralProducers: arrayLiteralProducers,
								arrayReads: arrayReads,
								arrayIterators: arrayIterators,
								dynamicEquality: dynamicEquality,
								dynamicString: dynamicString,
								staticString: staticString,
								reflectRuntimeUses: reflectRuntimeUses,
								stdIsOfType: stdIsOfType,
								typeOf: typeOf,
								intUnary: intUnary,
								stringFromCharCode: stringFromCharCode,
								stringEquality: stringEquality,
								enumIdentity: enumIdentity,
								mapIdentity: mapIdentity,
								stringMethods: stringMethods,
								stringFields: stringFields,
								imapInterfaces: imapInterfaces
							};
							for (decision in arrayLiteralProducers.decisions())
								context.recordArrayLiteralRuntimeRequirements(decision);
							registry.sealNestedFunction(expression, plan, localIdentities);
						}
					}
					TypedExprTools.iter(tfunc.expr, child -> visit(child, childParentBinding));
				case _:
					TypedExprTools.iter(expression, child -> visit(child, lexicalParentBinding));
			}
		}
		visit(body, parentBinding);
	}

	/** Maps a local function value to the exact nested result sealed for its literal. */
	function representedNestedFunctionResults(body:TypedExpr):Map<Int, OcamlCallValuePlan> {
		final results:Map<Int, OcamlCallValuePlan> = [];
		function visit(expression:TypedExpr):Void {
			switch (expression.expr) {
				case TVar(local, initializer) if (initializer != null):
					final literal = functionLiteral(initializer);
					if (literal != null) {
						final result = registry.representedNestedFunctionResultFor(literal);
						if (result != null)
							results.set(local.id, result);
					}
				case _:
			}
			TypedExprTools.iter(expression, visit);
		}
		visit(body);
		return results;
	}

	/** Unwraps only source-transparent nodes around a nested function literal. */
	static function functionLiteral(expression:TypedExpr):Null<TypedExpr> {
		return switch (expression.expr) {
			case TFunction(_): expression;
			case TParenthesis(child), TMeta(_, child), TCast(child, null): functionLiteral(child);
			case _: null;
		};
	}

	/** Unwraps source-transparent nodes around a function-value callee. */
	static function unwrapTransparent(expression:TypedExpr):TypedExpr {
		return switch (expression.expr) {
			case TParenthesis(child), TMeta(_, child), TCast(child, null): unwrapTransparent(child);
			case _: expression;
		};
	}

	/**
		Rejects a non-empty source catch before OCaml syntax when no sealed chain exists.

		A sealed chain fixes source order, runtime tags, payload recovery, private
		control propagation, and unmatched rethrow behavior. Letting syntax rebuild
		any of those decisions would restore the duplicate catch compiler removed by
		the hard cut. An empty typed `try` has no source clause and needs no chain.
	**/
	static function requireCompleteCatchCoverage(controls:OcamlControlPlan, position:Position):Void {
		final admission = controls.admission;
		if (admission == null)
			fail("the control plan has no complete admission snapshot", position);
		for (catchAdmission in admission.catches) {
			if (catchAdmission.status != OcamlControlAdmissionStatus.Blocked)
				continue;
			final onlyEmpty = catchAdmission.blockers.length == 1 && catchAdmission.blockers[0].code == "catch-chain-empty";
			if (!onlyEmpty) {
				final blocker = catchAdmission.blockers.length == 0 ? "no blocker was recorded" : catchAdmission.blockers[0].message;
				fail('non-empty catch "${catchAdmission.occurrenceId}" reached the hard-cut boundary without a sealed chain: $blocker', position);
			}
		}
	}

	function validateControlRepresentationReferences(controls:OcamlControlPlan, programRevision:String, position:Position):Void {
		for (control in controls.decisions()) {
			final payload = control.payload;
			if (payload == null)
				continue;
			if (payload.conversion == OcamlControlPayloadConversion.BoxAndRecoverTypedFunctionResult
				|| payload.conversion == OcamlControlPayloadConversion.BoxBoolAndRecoverDynamicTypedFunctionResult) {
				if (!OcamlControlPlan.isAdmittedTypedFunctionReturnPayload(payload, control.functionId))
					fail('control "${control.id}" has an invalid typed-function result carrier', position);
				continue;
			}
			if (payload.inputSemanticTypeId == "Dynamic") {
				final validDynamic = switch (control.kind) {
					case Return: OcamlControlPlan.isAdmittedDynamicReturnPayload(payload);
					case Throw: OcamlControlPlan.isAdmittedDynamicThrowPayload(payload) || OcamlControlPlan.isAdmittedNullLiteralThrowPayload(payload);
					case _: false;
				}
				if (!validDynamic) {
					fail('control "${control.id}" has an invalid Dynamic carrier for ${control.kind}', position);
				}
				continue;
			}
			if (OcamlControlPlan.isAdmittedHaxeExceptionThrowPayload(payload))
				continue;
			if (OcamlControlPlan.isAdmittedEnumThrowFamily(payload))
				continue;
			if (OcamlControlPlan.isAdmittedRuntimeClassThrowPayload(payload))
				continue;
			if (control.kind == Throw && OcamlControlPlan.isAdmittedOpaqueAnonymousThrowPayload(payload))
				continue;
			if (payload.nullableEnumCarrier != null) {
				try {
					OcamlNullableEnumCarrier.requireCurrent(payload.nullableEnumCarrier, context, representations);
				} catch (error:Dynamic) {
					fail(Std.string(error), position);
				}
			}
			validateCallValueSide(payload.inputRepresentationId, payload.inputSemanticTypeId, payload.inputCarrierTypeId, programRevision,
				'control "${control.id}" input', position);
			validateCallValueSide(payload.outputRepresentationId, payload.outputSemanticTypeId, payload.outputCarrierTypeId, programRevision,
				'control "${control.id}" output', position);
			final nominal = payload.nominalRepresentation;
			if (nominal == null)
				continue;
			final representation = try {
				representations.require(payload.inputRepresentationId, programRevision);
			} catch (error:Dynamic) {
				fail(Std.string(error), position);
			}
			if (representation.nominalTargetModuleName != nominal.targetModuleName
				|| representation.nominalTargetTypeName != nominal.targetTypeName
				|| representation.nominalLayoutRevision != nominal.layoutRevision
				|| representation.proof.id != nominal.representationProofId) {
				fail('control "${control.id}" does not match its sealed nominal representation proof', position);
			}
		}
		for (chain in controls.catchChains()) {
			for (clause in chain.clauses) {
				if (clause.semanticTypeId == "Dynamic"
					|| OcamlControlPlan.isAdmittedHaxeExceptionCatchClause(clause)
					|| OcamlControlPlan.isAdmittedEnumCatchClause(clause)
					|| OcamlControlPlan.isAdmittedRuntimeClassCatchClause(clause))
					continue;
				validateCallValueSide(clause.outputRepresentationId, clause.semanticTypeId, clause.outputCarrierTypeId, programRevision,
					'control catch clause "${clause.id}" output', position);
				final nominal = clause.nominalRepresentation;
				if (nominal == null)
					continue;
				final representation = try {
					representations.require(clause.outputRepresentationId, programRevision);
				} catch (error:Dynamic) {
					fail(Std.string(error), position);
				}
				if (representation.nominalTargetModuleName != nominal.targetModuleName
					|| representation.nominalTargetTypeName != nominal.targetTypeName
					|| representation.nominalLayoutRevision != nominal.layoutRevision
					|| representation.proof.id != nominal.representationProofId) {
					fail('control catch clause "${clause.id}" does not match its sealed nominal representation proof', position);
				}
			}
		}
	}

	function validateCallRepresentationReferences(calls:OcamlCallPlan, callableBoundary:Null<OcamlCallableBoundaryPlan>,
			constructionBoundary:Null<OcamlCallableBoundaryPlan>, programRevision:String, position:Position):Void {
		for (call in calls.decisions()) {
			if (call.receiver != null)
				validateCallValue(call.receiver, programRevision, 'call "${call.id}" receiver', position);
			for (index in 0...call.arguments.length)
				validateCallValue(call.arguments[index], programRevision, 'call "${call.id}" argument $index', position);
			if (call.result != null)
				validateCallValue(call.result, programRevision, 'call "${call.id}" result', position);
		}
		if (callableBoundary != null) {
			validateBoundaryRepresentationReferences(callableBoundary, programRevision, position);
		}
		if (constructionBoundary != null)
			validateBoundaryRepresentationReferences(constructionBoundary, programRevision, position);
	}

	function validateBoundaryRepresentationReferences(boundary:OcamlCallableBoundaryPlan, programRevision:String, position:Position):Void {
		if (boundary.receiver != null)
			validateCallValue(boundary.receiver, programRevision, 'callable boundary "${boundary.id}" receiver', position);
		for (index in 0...boundary.arguments.length)
			validateCallValue(boundary.arguments[index], programRevision, 'callable boundary "${boundary.id}" argument $index', position);
		if (boundary.result != null)
			validateCallValue(boundary.result, programRevision, 'callable boundary "${boundary.id}" result', position);
	}

	/** Rechecks a result-only carrier and its exact anonymous-structure owner before sealing. */
	function validateFunctionResultRepresentationReferences(boundary:Null<OcamlFunctionResultBoundaryPlan>, anonymousStructures:OcamlAnonymousStructurePlan,
			programRevision:String, position:Position):Void {
		if (boundary == null)
			return;
		try {
			OcamlFunctionResultBoundary.require(boundary);
		} catch (error:Dynamic) {
			fail(Std.string(error), position);
		}
		if (boundary.result != null)
			validateCallValue(boundary.result, programRevision, 'function result boundary "${boundary.id}"', position);
		final proof = boundary.anonymousStructure;
		if (proof == null)
			return;
		final structure = Lambda.find(anonymousStructures.structures(), candidate -> candidate.id == proof.structureId);
		if (structure == null
			|| structure.semanticTypeId != proof.semanticTypeId
			|| structure.revision != proof.structureRevision
			|| structure.proofId != proof.structureProofId
			|| structure.representationId != proof.representationId
			|| structure.representationRevision != proof.representationRevision
			|| structure.programRevision != programRevision) {
			fail('function result boundary "${boundary.id}" does not match its sealed anonymous-object structure and representation revisions', position);
		}
	}

	function validateCallValue(value:OcamlCallValuePlan, programRevision:String, owner:String, position:Position):Void {
		if (value.callableView != null) {
			OcamlCallableDeclarationCarrier.requireValue(value);
			final representation = representations.require(value.outputRepresentationId, programRevision);
			final layout = representations.requireCallableView(representation.id, representation.revision, programRevision);
			if (!OcamlCallableDeclarationCarrier.same(layout, value.callableView))
				fail('callback layout disagrees with its registered carrier for $owner', position);
		}
		if (value.nullableEnumCarrier != null) {
			try {
				OcamlNullableEnumCarrier.requireCurrent(value.nullableEnumCarrier, context, representations);
			} catch (error:Dynamic) {
				fail(Std.string(error), position);
			}
		}
		validateCallValueSide(value.inputRepresentationId, value.inputSemanticTypeId, value.inputCarrierTypeId, programRevision, owner + " input", position);
		validateCallValueSide(value.outputRepresentationId, value.outputSemanticTypeId, value.outputCarrierTypeId, programRevision, owner + " output",
			position);
	}

	function validateCallValueSide(representationId:String, semanticTypeId:String, carrierTypeId:String, programRevision:String, owner:String,
			position:Position):Void {
		final decision = try {
			representations.require(representationId, programRevision);
		} catch (error:Dynamic) {
			fail(Std.string(error), position);
		}
		if (decision.semanticTypeId != semanticTypeId
			|| decision.carrierTypeId != carrierTypeId
			|| decision.domain != OcamlRepresentationDomain.InternalValue) {
			fail('$owner expects $semanticTypeId -> $carrierTypeId in ${OcamlRepresentationDomain.InternalValue}, but ${decision.id} selects ${decision.semanticTypeId} -> ${decision.carrierTypeId} in ${decision.domain}',
				position);
		}
	}

	function validateLocalRepresentationReferences(storage:OcamlLocalStoragePlan, plan:OcamlLocalRepresentationPlan, programRevision:String,
			position:Position):Void {
		for (reference in plan.references()) {
			final decision = try {
				representations.require(reference.representationId, programRevision);
			} catch (error:Dynamic) {
				fail(Std.string(error), position);
			}
			if (decision.semanticTypeId != reference.semanticTypeId || decision.domain != reference.domain) {
				fail('local ${reference.localId} expects ${reference.semanticTypeId} in representation domain ${reference.domain}, but ${decision.id} selects ${decision.semanticTypeId} in ${decision.domain}',
					position);
			}
			if (OcamlMonomorphicClassMaterializer.isNominalClass(decision)) {
				final storageDecision = storage.decisionFor(reference.localId);
				if (storageDecision == null) {
					if (decision.domain != OcamlRepresentationDomain.InternalValue) {
						fail('immutable nominal local ${reference.localId} must consume an internal-value representation, but ${decision.id} selects ${decision.domain}',
							position);
					}
				} else if (!storage.isCaptured(reference.localId)) {
					fail('mutable nominal local ${reference.localId} is not captured, so its ${storageDecision.storage} storage remains outside the admitted class carrier slice',
						position);
				} else if (!storage.requiresRef(reference.localId) || decision.domain != OcamlRepresentationDomain.CapturedLocalStorage) {
					fail('captured-and-reassigned nominal local ${reference.localId} must consume one captured-local-storage representation backed by a shared ref cell',
						position);
				}
			}
		}
	}

	function validateRepresentationReferences(operation:OcamlLoweredPlaceOperation, programRevision:String, position:Position):Void {
		switch (operation) {
			case Simple(plan):
				validateRepresentationReference(plan.place.representationId, plan.place.semanticTypeId, plan.place.carrierTypeId,
					OcamlRepresentationDomain.InstanceField, programRevision, position);
				validateAdmittedInstanceReceiver(plan.place.receiverRepresentationId, plan.place.receiverSemanticTypeId, plan.place.receiverCarrierTypeId,
					programRevision, position);
			case StaticSimple(plan):
				validateRepresentationReference(plan.place.representationId, plan.place.semanticTypeId, plan.place.carrierTypeId,
					OcamlRepresentationDomain.StaticField, programRevision, position);
			case ArraySimple(plan):
				validateArrayRepresentationReferences(plan.place.representationId, plan.place.semanticTypeId, plan.place.carrierTypeId,
					plan.place.receiverRepresentationId, plan.place.receiverSemanticTypeId, plan.place.receiverCarrierTypeId,
					plan.place.indexRepresentationId, plan.place.indexSemanticTypeId, plan.place.indexCarrierTypeId, programRevision, position);
			case Compound(plan):
				validateRepresentationReference(plan.place.representationId, plan.place.semanticTypeId, plan.place.carrierTypeId,
					OcamlRepresentationDomain.InstanceField, programRevision, position);
				validateAdmittedInstanceReceiver(plan.place.receiverRepresentationId, plan.place.receiverSemanticTypeId, plan.place.receiverCarrierTypeId,
					programRevision, position);
			case StaticCompound(plan):
				validateRepresentationReference(plan.place.representationId, plan.place.semanticTypeId, plan.place.carrierTypeId,
					OcamlRepresentationDomain.StaticField, programRevision, position);
			case ArrayCompound(plan):
				validateArrayRepresentationReferences(plan.place.representationId, plan.place.semanticTypeId, plan.place.carrierTypeId,
					plan.place.receiverRepresentationId, plan.place.receiverSemanticTypeId, plan.place.receiverCarrierTypeId,
					plan.place.indexRepresentationId, plan.place.indexSemanticTypeId, plan.place.indexCarrierTypeId, programRevision, position);
			case Update(plan):
				validateRepresentationReference(plan.place.representationId, plan.place.semanticTypeId, plan.place.carrierTypeId,
					OcamlRepresentationDomain.InstanceField, programRevision, position);
				validateAdmittedInstanceReceiver(plan.place.receiverRepresentationId, plan.place.receiverSemanticTypeId, plan.place.receiverCarrierTypeId,
					programRevision, position);
			case StaticUpdate(plan):
				validateRepresentationReference(plan.place.representationId, plan.place.semanticTypeId, plan.place.carrierTypeId,
					OcamlRepresentationDomain.StaticField, programRevision, position);
			case ArrayUpdate(plan):
				validateArrayRepresentationReferences(plan.place.representationId, plan.place.semanticTypeId, plan.place.carrierTypeId,
					plan.place.receiverRepresentationId, plan.place.receiverSemanticTypeId, plan.place.receiverCarrierTypeId,
					plan.place.indexRepresentationId, plan.place.indexSemanticTypeId, plan.place.indexCarrierTypeId, programRevision, position);
		}
	}

	function validateAdmittedInstanceReceiver(representationId:String, semanticTypeId:String, carrierTypeId:String, programRevision:String,
			position:Position):Void {
		if (!StringTools.startsWith(representationId, "representation:"))
			return;
		validateRepresentationReference(representationId, semanticTypeId, carrierTypeId, OcamlRepresentationDomain.InternalValue, programRevision, position);
	}

	function validateArrayRepresentationReferences(representationId:String, semanticTypeId:String, carrierTypeId:String, receiverRepresentationId:String,
			receiverSemanticTypeId:String, receiverCarrierTypeId:String, indexRepresentationId:String, indexSemanticTypeId:String, indexCarrierTypeId:String,
			programRevision:String, position:Position):Void {
		validateRepresentationReference(representationId, semanticTypeId, carrierTypeId, OcamlRepresentationDomain.ArrayElement, programRevision, position);
		validateRepresentationReference(receiverRepresentationId, receiverSemanticTypeId, receiverCarrierTypeId, OcamlRepresentationDomain.InternalValue,
			programRevision, position);
		validateRepresentationReference(indexRepresentationId, indexSemanticTypeId, indexCarrierTypeId, OcamlRepresentationDomain.InternalValue,
			programRevision, position);
	}

	function validateRepresentationReference(representationId:String, semanticTypeId:String, carrierTypeId:String, domain:OcamlRepresentationDomain,
			programRevision:String, position:Position):Void {
		final decision = try {
			representations.require(representationId, programRevision);
		} catch (error:Dynamic) {
			fail(Std.string(error), position);
		}
		if (decision.semanticTypeId != semanticTypeId || decision.carrierTypeId != carrierTypeId || decision.domain != domain) {
			fail('representation ${decision.id} selects ${decision.semanticTypeId} -> ${decision.carrierTypeId} in ${decision.domain}, but the place plan expects $semanticTypeId -> $carrierTypeId in $domain',
				position);
		}
	}
}
#end
