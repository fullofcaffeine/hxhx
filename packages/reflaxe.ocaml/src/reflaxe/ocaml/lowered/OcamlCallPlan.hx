package reflaxe.ocaml.lowered;

#if (macro || reflaxe_runtime)
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.copy as genericCallCopy;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.decision as genericCallDecision;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.fingerprint as genericCallFingerprint;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.matches as genericCallMatches;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.requireCall as genericCallRequireCall;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.select as genericCallSelect;
import reflaxe.ocaml.util.OcamlSha256 as Sha256;
import haxe.ds.ObjectMap;
import haxe.macro.Type;
import haxe.macro.Type.ClassField;
import haxe.macro.Type.ClassType;
import haxe.macro.Type.TypedExpr;
import reflaxe.ocaml.util.OcamlTypeTools as TypeTools;
import haxe.macro.TypedExprTools;
import reflaxe.data.ClassFuncData;
import reflaxe.lifecycle.LexicalLocalIdentityPlan;
import reflaxe.ocaml.lowered.OcamlCallRuntimeUseModel.OcamlCallRuntimeUseContract;
import reflaxe.ocaml.lowered.OcamlCallRuntimeUseModel.OcamlCallRuntimeUsePlan;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.OcamlGenericInstanceCallTarget;
import reflaxe.ocaml.lowered.OcamlLoweredOrigin.OcamlLoweredSourceSpan;
import reflaxe.ocaml.lowered.OcamlGenericCallConversion.OcamlGenericValueShape;
import reflaxe.ocaml.lowered.OcamlNullableEnumCarrier.OcamlNullableEnumCarrierReference;
import reflaxe.ocaml.lowered.OcamlRepresentationModel.OcamlRepresentationDecision;
import reflaxe.ocaml.lowered.OcamlRepresentationModel.OcamlRepresentationDomain;
import reflaxe.ocaml.lowered.OcamlStandardArrayCallModel.OcamlStandardArrayCallContract;
import reflaxe.ocaml.lowered.OcamlStandardArrayCallModel.OcamlStandardArrayResultKind;
import reflaxe.ocaml.lowered.OcamlStandardArrayCallModel.OcamlStandardArrayCallTarget;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapCallContract;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapCallTarget;
import reflaxe.ocaml.lowered.OcamlStructuralIteratorCallModel.OcamlStructuralIteratorCallContract;
import reflaxe.ocaml.lowered.OcamlStructuralIteratorCallModel.OcamlStructuralIteratorCallTarget;
import reflaxe.ocaml.lowered.OcamlValueConversion;
import reflaxe.ocaml.lowered.OcamlValueConversion.OcamlValueConversionKind;

/** The source-language dispatch selected before OCaml syntax is constructed. */
enum abstract OcamlCallKind(String) from String to String {
	final DirectStaticHaxeMethod = "direct-static-haxe-method";
	final DirectStaticGenericIdentity = "direct-static-generic-identity";
	final DirectInstanceHaxeMethod = "direct-instance-haxe-method";
	final GenericInstanceHaxeMethod = "generic-instance-haxe-method";
	final DirectHaxeConstructor = "direct-haxe-constructor";
	final TypedFunctionValue = "typed-function-value";
	final DynamicFunctionValue = "dynamic-function-value";
	final StandardArrayMethod = "standard-array-method";
	final StandardIMapMethod = "standard-imap-method";
	final StructuralIteratorMethod = "structural-iterator-method";
}

/**
	Whether an admitted call produces a represented Haxe value.

	`EffectOnlyVoid` is an explicit absence of a value. It never owns a carrier,
	representation identity, or conversion record.
**/
enum abstract OcamlCallResultKind(String) from String to String {
	final Value = "value";
	final EffectOnlyVoid = "effect-only-void";
}

/** How syntax materializes a call result after invoking its sealed target. */
enum abstract OcamlCallResultMaterialization(String) from String to String {
	/**
		An `untyped` use can leave a resolved Void call typed as `Unknown<n>`.

		Haxe exposes that value as Dynamic null. The target must therefore run the
		Void call for its effects and then produce the canonical Haxe null carrier.
	**/
	final UntypedVoidAsDynamicNull = "untyped-void-as-dynamic-null";
}

/** How one represented value crosses an admitted call boundary. */
enum abstract OcamlCallCarrierConversion(String) from String to String {
	final Identity = "identity";
	final PreserveNullableIntCarrier = "preserve-nullable-int-carrier";
	final BoxExactIntToNullableInt = "box-exact-int-to-nullable-int";
	final UnboxNullableInt = "unbox-nullable-int";
	final PreserveNullableBoolCarrier = "preserve-nullable-bool-carrier";
	final BoxExactBoolToNullableBool = "box-exact-bool-to-nullable-bool";
	final UnboxNullableBool = "unbox-nullable-bool";
	final BoxExactEnumToNullableEnum = "box-exact-enum-to-nullable-enum";
	final PreserveDynamicCarrier = "preserve-dynamic-carrier";
	final BoxConcreteToDynamic = "box-concrete-to-dynamic";
	final BoxExactBoolToDynamic = "box-exact-bool-to-dynamic";
	final MaterializeOmittedNullableInt = "materialize-omitted-nullable-int";
	final MaterializeOmittedNullableBool = "materialize-omitted-nullable-bool";
	final MaterializeOmittedString = "materialize-omitted-string";
	final MaterializeOmittedDynamic = "materialize-omitted-dynamic";
	final MaterializeExplicitNullString = "materialize-explicit-null-string";
	final MaterializeExplicitNullDynamic = "materialize-explicit-null-dynamic";
}

/** The only runtime actions admitted in a sealed typed-call schedule. */
enum abstract OcamlCallEvaluationStepKind(String) from String to String {
	final MaterializeCallee = "materialize-callee";
	final MaterializeReceiver = "materialize-receiver";
	final MaterializeArgument = "materialize-argument";
	final MaterializeOmittedArgument = "materialize-omitted-argument";
	final InvokeCallee = "invoke-callee";
}

/**
	One typed source-order step that must complete before the call can run.

	A supplied materialization step names both the callable parameter and the
	source argument. An omitted optional parameter has no source argument, but
	still owns one stable plan-local carrier slot. The final invocation step
	deliberately owns neither.
**/
typedef OcamlCallEvaluationStep = {
	final kind:OcamlCallEvaluationStepKind;
	final argumentIndex:Null<Int>;
	final sourceArgumentIndex:Null<Int>;
	final slotId:Null<String>;
}

/**
	One directional argument or result crossing fixed by the typed call contract.

	Arguments flow from the source-expression representation into the callable
	boundary. Results flow from the callable boundary into the call-expression
	representation. A callable definition's result instead flows from its final
	straight-line body value into the exported callable carrier. Program-wide
	declarations use identical sides because they describe only that carrier.
**/
typedef OcamlCallValuePlan = {
	final index:Int;
	final parameterOptional:Bool;
	final inputSemanticTypeId:String;
	final inputCarrierTypeId:String;
	final inputRepresentationId:String;
	final outputSemanticTypeId:String;
	final outputCarrierTypeId:String;
	final outputRepresentationId:String;
	final conversion:OcamlCallCarrierConversion;
	final proofId:String;
	final proofClaim:String;
	final ?nullableEnumCarrier:OcamlNullableEnumCarrierReference;
	final ?callableView:OcamlCallableViewRepresentation.OcamlCallableViewDescriptor;

	/** The source expression prepares this callback before the ordinary call consumes its carrier. */
	final ?callbackArgument:OcamlCallableArgumentPlan;
}

/**
	The host-neutral facts for one call whose callee has Haxe type `Dynamic`.

	The target stores type names, not compiler objects. Syntax uses these facts to
	validate the final occurrence before it invokes the shared reflection runtime.
**/
typedef OcamlDynamicFunctionCallTarget = {
	final calleeSemanticTypeId:String;
	final calleeCarrierTypeId:String;
	final argumentSemanticTypeIds:Array<String>;
	final resultSemanticTypeId:String;
	final resultKind:OcamlCallResultKind;
	final proofId:String;
	final proofClaim:String;
}

/**
	The program-wide typed declaration shape available before module emission.

	It deliberately excludes body identity. A later callable boundary must match
	this declaration and also prove which final function body implements it.
**/
typedef OcamlCallableDeclarationPlan = {
	final id:String;
	final calleeId:String;
	final sourceModuleId:String;
	final sourceTypeName:String;
	final sourceFieldName:String;
	final kind:OcamlCallKind;
	final receiver:Null<OcamlCallValuePlan>;
	final arguments:Array<OcamlCallValuePlan>;
	final resultKind:OcamlCallResultKind;
	final result:Null<OcamlCallValuePlan>;
	final profileEligibility:Array<String>;
	final reason:String;
	final proofId:String;
	final proofClaim:String;
	final programRevision:String;
	final pipelineRevision:String;
}

/**
	The callable shape exported by one exact final Haxe function body.

	This boundary deliberately admits ordinary static methods whose required
	arguments independently use the closed exact `Int`, `Bool`, `Null<Int>`,
	`Null<Bool>`, `String`, or `Dynamic` representation matrix. A result either
	uses the same represented matrix or explicitly records effect-only Haxe
	`Void`, which has no carrier. `Dynamic` always crosses as its already-sealed
	`Obj.t`; concrete-to-Dynamic boxing belongs to the local occurrence that
	created that carrier. The argument vector may be empty; OCaml's synthetic
	unit parameter is added mechanically at the syntax boundary and is not
	represented as a Haxe argument. Later call kinds extend the planner rather
	than teaching the syntax builder new rules.
**/
typedef OcamlCallableBoundaryPlan = {
	final id:String;
	final calleeId:String;
	final sourceModuleId:String;
	final sourceTypeName:String;
	final sourceFieldName:String;
	final kind:OcamlCallKind;
	final receiver:Null<OcamlCallValuePlan>;
	final arguments:Array<OcamlCallValuePlan>;
	final resultKind:OcamlCallResultKind;
	final result:Null<OcamlCallValuePlan>;
	final profileEligibility:Array<String>;
	final reason:String;
	final proofId:String;
	final proofClaim:String;
	final functionId:String;
	final programRevision:String;
	final bodyRevision:String;
	final pipelineRevision:String;

	/** Count sealed from the final typed body; zero differs from an unplanned result. */
	final ?callbackReturnCount:Int;

	final ?callbackReturns:Array<OcamlCallableReturnContract.OcamlCallableReturnDecision>;
}

/** One typed call occurrence sealed against its exact caller body. */
typedef OcamlCallDecision = {
	final id:String;
	final source:OcamlLoweredSourceSpan;
	final calleeId:String;
	final sourceModuleId:String;
	final sourceTypeName:String;
	final sourceFieldName:String;
	final kind:OcamlCallKind;
	final receiver:Null<OcamlCallValuePlan>;
	final arguments:Array<OcamlCallValuePlan>;
	final resultKind:OcamlCallResultKind;
	final result:Null<OcamlCallValuePlan>;
	final ?resultMaterialization:OcamlCallResultMaterialization;
	final evaluationSchedule:Array<OcamlCallEvaluationStep>;
	final profileEligibility:Array<String>;
	final reason:String;
	final proofId:String;
	final proofClaim:String;
	final functionId:String;
	final programRevision:String;
	final bodyRevision:String;
	final pipelineRevision:String;
	final ?dynamicFunctionTarget:OcamlDynamicFunctionCallTarget;
	final ?standardArrayTarget:OcamlStandardArrayCallTarget;
	final ?standardIMapTarget:OcamlStandardIMapCallTarget;
	final ?structuralIteratorTarget:OcamlStructuralIteratorCallTarget;
	final ?genericInstanceTarget:OcamlGenericInstanceCallTarget;
	final ?callbackInvocation:OcamlCallableInvocationContract.OcamlCallableInvocationPlan;
}

/**
	Immutable call inventory for one final function body.

	The syntax builder can resolve an admitted occurrence by its normalized source
	span and exact typed callee shape, but it cannot add, replace, or infer a
	decision. The callee check matters because Haxe can assign the same source
	span to a nested call and its enclosing call. A source-only lookup could
	therefore apply a zero-argument plan to a different call that has arguments.
	Distinct typed callees may share a source span; two plans that could match the
	same typed occurrence are rejected during construction.
**/
class OcamlCallPlan {
	public static inline final DIRECT_STATIC_SIGNATURE_PROOF_ID = "direct-static-representation-signature-v3";
	public static inline final DIRECT_STATIC_GENERIC_IDENTITY_PROOF_ID = "direct-static-generic-identity-v1";
	public static inline final DIRECT_INSTANCE_SIGNATURE_PROOF_ID = "direct-instance-receiver-signature-v1";
	public static inline final DIRECT_CONSTRUCTOR_SIGNATURE_PROOF_ID = "direct-constructor-nominal-result-v1";
	public static inline final FUNCTION_VALUE_SIGNATURE_PROOF_ID_PREFIX = "typed-function-value-signature-matrix-v1:";
	public static inline final DYNAMIC_FUNCTION_CALL_PROOF_ID = "dynamic-function-call-v1";

	final ordered:Array<OcamlCallDecision>;
	final bySourceKey:Map<String, Array<OcamlCallDecision>> = [];
	final runtimeUsesByCallId:Map<String, OcamlCallRuntimeUsePlan> = [];

	public final revision:String;

	/**
		The lexical local identities of the function body these calls belong to,
		or null for a plan built without one (for example, an empty plan).

		Matching uses it to tell apart emitted copies of one source call that call
		different locals (see `OcamlCallableInvocationContract.calleeId`). Like the
		rest of a sealed function plan, it is request-local.
	**/
	final localIdentities:Null<LexicalLocalIdentityPlan>;

	public function new(decisions:Array<OcamlCallDecision>, ?localIdentities:LexicalLocalIdentityPlan) {
		this.localIdentities = localIdentities;
		final sorted = decisions.map(copyDecision);
		sorted.sort((left, right) -> Reflect.compare(left.id, right.id));
		final normalized:Array<OcamlCallDecision> = [];
		for (decision in sorted) {
			final key = sourceKey(decision.source);
			final candidates = bySourceKey.get(key) ?? [];
			final exact = Lambda.find(candidates, existing -> existing.id == decision.id);
			if (exact != null) {
				if (decisionFingerprint(exact) != decisionFingerprint(decision))
					throw conflictingSourceOccurrence(key, exact, decision);
				continue;
			}
			if (Lambda.exists(candidates,
				existing -> existing.kind == decision.kind
					&& existing.calleeId == decision.calleeId
					&& suppliedArgumentCountForDecision(existing) == suppliedArgumentCountForDecision(decision))) {
				throw 'reflaxe.ocaml [ocaml-call:duplicate-source-occurrence]: more than one admitted call can match ${decision.kind}/${decision.calleeId} at source occurrence "$key"';
			}
			candidates.push(copyDecision(decision));
			bySourceKey.set(key, candidates);
			normalized.push(copyDecision(decision));
			final runtimeUsePlan = OcamlCallRuntimeUseContract.forCall(decision);
			if (runtimeUsePlan != null)
				runtimeUsesByCallId.set(decision.id, OcamlCallRuntimeUseContract.copy(runtimeUsePlan));
		}
		ordered = normalized;
		revision = "sha256:" + Sha256.encode(ordered.map(decisionFingerprint).join("\n"));
	}

	/** Returns one admitted call by its exact final-body source occurrence. */
	public function decisionFor(expression:TypedExpr):Null<OcamlCallDecision> {
		final candidates = bySourceKey.get(sourceKey(OcamlLoweredOrigin.sourceSpan(expression.pos))) ?? [];
		final lookup = localIdentities == null ? null : stableLocalId;
		final matching = candidates.filter(decision -> matchesTypedOccurrence(decision, expression, lookup));
		if (matching.length > 1)
			throw 'reflaxe.ocaml [ocaml-call:ambiguous-source-occurrence]: ${matching.length} sealed calls match one typed occurrence at ${sourceKey(OcamlLoweredOrigin.sourceSpan(expression.pos))}';
		return matching.length == 0 ? null : copyDecision(matching[0]);
	}

	/** The stable lexical identity of one host local in this body, or null when the body does not declare or capture it. */
	function stableLocalId(hostLocalId:Int):Null<String> {
		final identities = localIdentities;
		if (identities == null)
			return null;
		return try identities.requireHostId(hostLocalId).id catch (_:haxe.Exception) null;
	}

	static function matchesTypedOccurrence(decision:OcamlCallDecision, expression:TypedExpr, stableLocalId:Null<(hostLocalId:Int) -> Null<String>>):Bool {
		if (decision.kind == OcamlCallKind.GenericInstanceHaxeMethod)
			return decision.genericInstanceTarget != null && genericCallMatches(decision.genericInstanceTarget, expression);
		return switch (expression.expr) {
			case TCall(callee, arguments) if (decision.kind == OcamlCallKind.DynamicFunctionValue
				&& decision.dynamicFunctionTarget != null): OcamlCallPlanner.matchesDynamicFunctionTarget(decision.dynamicFunctionTarget, callee, arguments,
					expression.t) && OcamlCallPlanner.dynamicFunctionCalleeId(callee, {
					functionId: decision.functionId,
					programRevision: decision.programRevision,
					bodyRevision: decision.bodyRevision,
					pipelineRevision: decision.pipelineRevision
				}, decision.dynamicFunctionTarget) == decision.calleeId;
			case TNew(classRef, parameters, arguments) if (decision.kind == OcamlCallKind.DirectHaxeConstructor):
				parameters.length == 0
				&& arguments.length == suppliedArgumentCount(decision.arguments)
				&& classRef.get().constructor != null
				&& OcamlCallPlanner.calleeId(classRef.get(), classRef.get().constructor.get()) == decision.calleeId;
			case TCall({expr: TField(_, FStatic(classRef, fieldRef))}, arguments) if (decision.kind == OcamlCallKind.DirectStaticGenericIdentity):
				OcamlCallPlanner.matchesDirectStaticGenericIdentity(decision, classRef.get(), fieldRef.get(), arguments, expression.t);
			case TCall({expr: TField(_, FStatic(classRef, fieldRef))}, arguments) if (decision.kind == OcamlCallKind.DirectStaticHaxeMethod):
				arguments.length == suppliedArgumentCount(decision.arguments)
				&& OcamlCallPlanner.calleeId(classRef.get(), fieldRef.get()) == decision.calleeId
				&& matchesResultMaterialization(decision, expression.t);
			case TCall({expr: TField(_, FInstance(classRef, _, fieldRef))}, arguments) if (decision.kind == OcamlCallKind.DirectInstanceHaxeMethod):
				arguments.length == suppliedArgumentCount(decision.arguments)
				&& OcamlCallPlanner.calleeId(classRef.get(), fieldRef.get()) == decision.calleeId;
			case TCall({expr: TField(receiver, FInstance(classRef, parameters, fieldRef))}, arguments)
				if (decision.kind == OcamlCallKind.StandardArrayMethod && decision.standardArrayTarget != null): OcamlStandardArrayCallContract.matches(decision.standardArrayTarget,
					classRef.get(), parameters, fieldRef.get(), receiver, arguments,
					expression.t) && OcamlCallPlanner.calleeId(classRef.get(), fieldRef.get()) == decision.calleeId;
			case TCall({expr: TField(receiver, FInstance(classRef, parameters, fieldRef))}, arguments)
				if (decision.kind == OcamlCallKind.StandardIMapMethod && decision.standardIMapTarget != null): OcamlStandardIMapCallContract.matches(decision.standardIMapTarget,
					classRef.get(), parameters, fieldRef.get(), receiver, arguments,
					expression.t) && OcamlCallPlanner.calleeId(classRef.get(), fieldRef.get()) == decision.calleeId;
			case TCall({expr: TField(receiver, FAnon(fieldRef))}, arguments)
				if (decision.kind == OcamlCallKind.StructuralIteratorMethod
					&& decision.structuralIteratorTarget != null): OcamlStructuralIteratorCallContract.matches(decision.structuralIteratorTarget, receiver,
					fieldRef.get(), arguments, expression.t);
			case TCall(callee, arguments) if (decision.kind == OcamlCallKind.TypedFunctionValue):
				final binding:OcamlFunctionPlanBinding = {
					functionId: decision.functionId,
					programRevision: decision.programRevision,
					bodyRevision: decision.bodyRevision,
					pipelineRevision: decision.pipelineRevision
				};
				final invocation = decision.callbackInvocation;
				if (invocation == null) {
					final signatureId = OcamlCallPlanner.functionValueSignatureIdForDecision(callee, arguments, expression.t, decision.result);
					signatureId != null
					&& OcamlCallPlanner.functionValueCalleeId(callee, binding, signatureId) == decision.calleeId;
				} else {
					final shape = reflaxe.ocaml.lowered.OcamlGenericCallConversion.callableShape(callee.t);
					shape != null
					&& reflaxe.ocaml.lowered.OcamlGenericCallConversion.shapeId(shape) == invocation.layout.semanticTypeId
					&& arguments.length == decision.arguments.length
					&& OcamlCallableInvocationContract.matchesCallee(invocation, callee, stableLocalId)
					&& OcamlCallableInvocationContract.calleeId(invocation, binding) == decision.calleeId
					;
				}
			case _:
				false;
		}
	}

	static function matchesResultMaterialization(decision:OcamlCallDecision, resultType:Type):Bool {
		if (decision.resultKind != OcamlCallResultKind.EffectOnlyVoid)
			return decision.resultMaterialization == null;
		return
			OcamlCallPlanner.isUnresolvedMonomorph(resultType) ? decision.resultMaterialization == OcamlCallResultMaterialization.UntypedVoidAsDynamicNull : decision.resultMaterialization == null;
	}

	static function suppliedArgumentCount(arguments:Array<OcamlCallValuePlan>):Int {
		var count = 0;
		for (argument in arguments) {
			if (!isOmittedConversion(argument.conversion)) {
				count += 1;
			}
		}
		return count;
	}

	static function suppliedArgumentCountForDecision(decision:OcamlCallDecision):Int {
		if (decision.genericInstanceTarget != null)
			return decision.genericInstanceTarget.arguments.length;
		if (decision.dynamicFunctionTarget != null)
			return decision.dynamicFunctionTarget.argumentSemanticTypeIds.length;
		if (decision.standardArrayTarget != null)
			return decision.standardArrayTarget.argumentSemanticTypeIds.length;
		if (decision.standardIMapTarget != null)
			return decision.standardIMapTarget.argumentSemanticTypeIds.length;
		return decision.structuralIteratorTarget != null ? 0 : suppliedArgumentCount(decision.arguments);
	}

	/** Returns whether a crossing materializes an omitted source argument. */
	public static function isOmittedConversion(conversion:OcamlCallCarrierConversion):Bool {
		return conversion == OcamlCallCarrierConversion.MaterializeOmittedNullableInt
			|| conversion == OcamlCallCarrierConversion.MaterializeOmittedNullableBool
			|| conversion == OcamlCallCarrierConversion.MaterializeOmittedString
			|| conversion == OcamlCallCarrierConversion.MaterializeOmittedDynamic;
	}

	/**
		Maps a planned call boundary crossing onto the shared value-conversion kind.

		`Materialize*` entries are call-plan facts for omitted or explicit-null optional
		arguments, not carrier conversions, so they return `null`. `UnboxNullableInt`
		and `UnboxNullableBool` apply the default-value unbox rule (`null -> 0`/`false`)
		through `OcamlValueConversionKind.UnboxNullablePrimitive`.
	**/
	public static function valueConversionOf(conversion:OcamlCallCarrierConversion):Null<OcamlValueConversionKind> {
		return switch (conversion) {
			case Identity, PreserveNullableIntCarrier, PreserveNullableBoolCarrier, PreserveDynamicCarrier:
				SameCarrier;
			case BoxExactIntToNullableInt, BoxExactBoolToNullableBool, BoxExactEnumToNullableEnum:
				BoxNullable;
			case UnboxNullableInt:
				UnboxNullablePrimitive(IntCarrier);
			case UnboxNullableBool:
				UnboxNullablePrimitive(BoolCarrier);
			case BoxConcreteToDynamic:
				BoxIntoDynamic;
			case BoxExactBoolToDynamic:
				BoxBoolIntoDynamic;
			case MaterializeOmittedNullableInt, MaterializeOmittedNullableBool, MaterializeOmittedString, MaterializeOmittedDynamic,
				MaterializeExplicitNullString, MaterializeExplicitNullDynamic:
				null;
		}
	}

	/** Returns whether one exact argument preserves the sealed `Null<Bool>` carrier. */
	public function preservesNullableBoolArgument(expression:TypedExpr, argumentIndex:Int):Bool {
		return decisionPreservesNullableBoolArgument(decisionFor(expression), argumentIndex);
	}

	/** Checks one already-selected call for an exact preserved `Null<Bool>` argument. */
	public static function decisionPreservesNullableBoolArgument(decision:Null<OcamlCallDecision>, argumentIndex:Int):Bool {
		if (decision == null || argumentIndex < 0 || argumentIndex >= decision.arguments.length)
			return false;
		final argument = decision.arguments[argumentIndex];
		return argument.inputSemanticTypeId == "Null<Bool>"
			&& argument.inputCarrierTypeId == "Obj.t"
			&& argument.outputSemanticTypeId == "Null<Bool>"
			&& argument.outputCarrierTypeId == "Obj.t"
			&& argument.conversion == OcamlCallCarrierConversion.PreserveNullableBoolCarrier;
	}

	/** Returns whether one exact call produces the sealed `Null<Bool>` carrier. */
	public function producesNullableBool(expression:TypedExpr):Bool {
		return decisionProducesNullableBool(decisionFor(expression));
	}

	/** Checks one already-selected call for an exact `Null<Bool>` result. */
	public static function decisionProducesNullableBool(decision:Null<OcamlCallDecision>):Bool {
		if (decision != null && decision.genericInstanceTarget != null)
			return switch (decision.genericInstanceTarget.resultShape) {
				case NullableBoolean: true;
				case _: false;
			};
		if (decision != null && decision.standardIMapTarget != null)
			return decision.standardIMapTarget.resultSemanticTypeId == "Null<Bool>";
		return decision != null
			&& decision.resultKind == OcamlCallResultKind.Value
			&& decision.result != null
			&& decision.result.inputSemanticTypeId == "Null<Bool>"
			&& decision.result.inputCarrierTypeId == "Obj.t"
			&& decision.result.outputSemanticTypeId == "Null<Bool>"
			&& decision.result.outputCarrierTypeId == "Obj.t"
			&& decision.result.conversion == OcamlCallCarrierConversion.Identity;
	}

	/** Returns whether one exact call produces the sealed core String carrier. */
	public function producesExactString(expression:TypedExpr):Bool {
		return decisionProducesExactString(decisionFor(expression));
	}

	/** Checks one already-selected call for the exact core String result carrier. */
	public static function decisionProducesExactString(decision:Null<OcamlCallDecision>):Bool {
		if (decision != null && decision.genericInstanceTarget != null)
			return switch (decision.genericInstanceTarget.resultShape) {
				case Text(false): true;
				case _: false;
			};
		if (decision != null && decision.standardIMapTarget != null)
			return decision.standardIMapTarget.resultSemanticTypeId == "String";
		return decision != null
			&& decision.resultKind == OcamlCallResultKind.Value
			&& decision.result != null
			&& decision.result.inputSemanticTypeId == "String"
			&& decision.result.inputCarrierTypeId == "string"
			&& decision.result.inputRepresentationId == "representation:String:internal-value"
			&& decision.result.outputSemanticTypeId == "String"
			&& decision.result.outputCarrierTypeId == "string"
			&& decision.result.outputRepresentationId == "representation:String:internal-value"
			&& decision.result.conversion == OcamlCallCarrierConversion.Identity;
	}

	/** Returns every admitted call in deterministic identity order. */
	public function decisions():Array<OcamlCallDecision> {
		return ordered.map(copyDecision);
	}

	/**
		Returns the private runtime uses owned by one exact call occurrence.

		`null` means that the call uses direct OCaml carriers only. It is not
		permission for syntax to infer a helper from a value type.
	**/
	public function runtimeUsePlanFor(callId:String):Null<OcamlCallRuntimeUsePlan> {
		final plan = runtimeUsesByCallId.get(callId);
		return plan == null ? null : OcamlCallRuntimeUseContract.copy(plan);
	}

	/**
		Describes two sealed plans that claim one call identity.

		A call identity hashes the caller body, the source span, and the callee.
		Two plans with that identity mean that one source span reached the
		planner twice with different typed facts, for example when Haxe inlines
		the same function body twice into one caller. The message names the
		source span, the caller, the callee, and the first plan field that
		differs, so a maintainer can find the call without rerunning the build.
	**/
	static function conflictingSourceOccurrence(key:String, existing:OcamlCallDecision, decision:OcamlCallDecision):String {
		final left = decisionFingerprint(existing).split("|");
		final right = decisionFingerprint(decision).split("|");
		var index = 0;
		while (index < left.length && index < right.length && left[index] == right[index])
			index++;
		final differs = index < left.length
			|| index < right.length ? 'first differing plan field ${index}: "${index < left.length ? left[index] : ""}" vs "${index < right.length ? right[index] : ""}"' : "plans differ";
		return
			'reflaxe.ocaml [ocaml-call:conflicting-source-occurrence]: call identity "${decision.id}" selects two different plans at source occurrence "$key" in function "${decision.functionId}" for ${decision.kind}/${decision.calleeId}; $differs';
	}

	public static function sourceKey(source:OcamlLoweredSourceSpan):String {
		return source.file + ":" + source.min + ":" + source.max;
	}

	static function decisionFingerprint(decision:OcamlCallDecision):String {
		return [
			decision.id,
			decision.calleeId,
			(decision.kind : String),
			decision.receiver == null ? "" : valueFingerprint(decision.receiver),
			decision.arguments.map(valueFingerprint).join(","),
			resultFingerprint(decision.resultKind, decision.result),
			decision.resultMaterialization == null ? "" : (decision.resultMaterialization : String),
			decision.evaluationSchedule.map(evaluationStepFingerprint).join(","),
			decision.dynamicFunctionTarget == null ? "" : dynamicFunctionTargetFingerprint(decision.dynamicFunctionTarget),
			decision.standardArrayTarget == null ? "" : OcamlStandardArrayCallContract.fingerprint(decision.standardArrayTarget),
			decision.standardIMapTarget == null ? "" : OcamlStandardIMapCallContract.fingerprint(decision.standardIMapTarget),
			decision.structuralIteratorTarget == null ? "" : OcamlStructuralIteratorCallContract.fingerprint(decision.structuralIteratorTarget),
			decision.genericInstanceTarget == null ? "" : genericCallFingerprint(decision.genericInstanceTarget),
			decision.callbackInvocation == null ? "" : OcamlCallableInvocationContract.fingerprint(decision.callbackInvocation),
			decision.functionId,
			decision.programRevision,
			decision.bodyRevision,
			decision.pipelineRevision
		].join("|");
	}

	/** Returns the deterministic identity of one detached Dynamic-call target. */
	public static function dynamicFunctionTargetFingerprint(target:OcamlDynamicFunctionCallTarget):String {
		return [
			target.calleeSemanticTypeId,
			target.calleeCarrierTypeId,
			target.argumentSemanticTypeIds.join(","),
			target.resultSemanticTypeId,
			(target.resultKind : String),
			target.proofId,
			target.proofClaim
		].join(":");
	}

	static function resultFingerprint(kind:OcamlCallResultKind, value:Null<OcamlCallValuePlan>):String {
		return (kind : String) + ":" + (value == null ? "" : valueFingerprint(value));
	}

	static function valueFingerprint(value:OcamlCallValuePlan):String {
		return [
			Std.string(value.index),
			Std.string(value.parameterOptional),
			value.inputSemanticTypeId,
			value.inputCarrierTypeId,
			value.inputRepresentationId,
			value.outputSemanticTypeId,
			value.outputCarrierTypeId,
			value.outputRepresentationId,
			(value.conversion : String),
			value.proofId,
			value.proofClaim,
			value.nullableEnumCarrier == null ? "" : OcamlNullableEnumCarrier.fingerprint(value.nullableEnumCarrier),
			value.callableView == null ? "" : value.callableView.revision,
			value.callbackArgument == null ? "" : OcamlCallableArgumentPlan.fingerprint(value.callbackArgument)
		].join(":");
	}

	static function evaluationStepFingerprint(step:OcamlCallEvaluationStep):String {
		return [
			(step.kind : String),
			step.argumentIndex == null ? "" : Std.string(step.argumentIndex),
			step.sourceArgumentIndex == null ? "" : Std.string(step.sourceArgumentIndex),
			step.slotId ?? ""
		].join(":");
	}

	static function copyDecision(decision:OcamlCallDecision):OcamlCallDecision {
		return {
			id: decision.id,
			source: copySource(decision.source),
			calleeId: decision.calleeId,
			sourceModuleId: decision.sourceModuleId,
			sourceTypeName: decision.sourceTypeName,
			sourceFieldName: decision.sourceFieldName,
			kind: decision.kind,
			receiver: copyOptionalValue(decision.receiver),
			arguments: decision.arguments.map(copyValue),
			resultKind: decision.resultKind,
			result: copyOptionalValue(decision.result),
			resultMaterialization: decision.resultMaterialization,
			evaluationSchedule: decision.evaluationSchedule.map(copyEvaluationStep),
			profileEligibility: decision.profileEligibility.copy(),
			reason: decision.reason,
			proofId: decision.proofId,
			proofClaim: decision.proofClaim,
			functionId: decision.functionId,
			programRevision: decision.programRevision,
			bodyRevision: decision.bodyRevision,
			pipelineRevision: decision.pipelineRevision,
			dynamicFunctionTarget: decision.dynamicFunctionTarget == null ? null : copyDynamicFunctionTarget(decision.dynamicFunctionTarget),
			genericInstanceTarget: decision.genericInstanceTarget == null ? null : genericCallCopy(decision.genericInstanceTarget),
			callbackInvocation: decision.callbackInvocation == null ? null : OcamlCallableInvocationContract.copy(decision.callbackInvocation),
			standardArrayTarget: decision.standardArrayTarget == null ? null : OcamlStandardArrayCallContract.copy(decision.standardArrayTarget),
			standardIMapTarget: decision.standardIMapTarget == null ? null : OcamlStandardIMapCallContract.copy(decision.standardIMapTarget),
			structuralIteratorTarget: decision.structuralIteratorTarget == null ? null : OcamlStructuralIteratorCallContract.copy(decision.structuralIteratorTarget)
		};
	}

	/** Returns a detached copy of one Dynamic-call target. */
	public static function copyDynamicFunctionTarget(target:OcamlDynamicFunctionCallTarget):OcamlDynamicFunctionCallTarget {
		return {
			calleeSemanticTypeId: target.calleeSemanticTypeId,
			calleeCarrierTypeId: target.calleeCarrierTypeId,
			argumentSemanticTypeIds: target.argumentSemanticTypeIds.copy(),
			resultSemanticTypeId: target.resultSemanticTypeId,
			resultKind: target.resultKind,
			proofId: target.proofId,
			proofClaim: target.proofClaim
		};
	}

	public static function copyBoundary(boundary:OcamlCallableBoundaryPlan):OcamlCallableBoundaryPlan {
		return {
			id: boundary.id,
			calleeId: boundary.calleeId,
			sourceModuleId: boundary.sourceModuleId,
			sourceTypeName: boundary.sourceTypeName,
			sourceFieldName: boundary.sourceFieldName,
			kind: boundary.kind,
			receiver: copyOptionalValue(boundary.receiver),
			arguments: boundary.arguments.map(copyValue),
			resultKind: boundary.resultKind,
			result: copyOptionalValue(boundary.result),
			profileEligibility: boundary.profileEligibility.copy(),
			reason: boundary.reason,
			proofId: boundary.proofId,
			proofClaim: boundary.proofClaim,
			functionId: boundary.functionId,
			programRevision: boundary.programRevision,
			bodyRevision: boundary.bodyRevision,
			pipelineRevision: boundary.pipelineRevision,
			callbackReturnCount: boundary.callbackReturnCount,
			callbackReturns: boundary.callbackReturns == null ? null : boundary.callbackReturns.map(OcamlCallableReturnContract.copy)
		};
	}

	public static function copyDeclaration(declaration:OcamlCallableDeclarationPlan):OcamlCallableDeclarationPlan {
		return {
			id: declaration.id,
			calleeId: declaration.calleeId,
			sourceModuleId: declaration.sourceModuleId,
			sourceTypeName: declaration.sourceTypeName,
			sourceFieldName: declaration.sourceFieldName,
			kind: declaration.kind,
			receiver: copyOptionalValue(declaration.receiver),
			arguments: declaration.arguments.map(copyValue),
			resultKind: declaration.resultKind,
			result: copyOptionalValue(declaration.result),
			profileEligibility: declaration.profileEligibility.copy(),
			reason: declaration.reason,
			proofId: declaration.proofId,
			proofClaim: declaration.proofClaim,
			programRevision: declaration.programRevision,
			pipelineRevision: declaration.pipelineRevision
		};
	}

	public static function copyOptionalValue(value:Null<OcamlCallValuePlan>):Null<OcamlCallValuePlan> {
		return value == null ? null : copyValue(value);
	}

	/** Compares the complete published calling convention, including its revision and proof. */
	public static function sameDeclaration(left:OcamlCallableDeclarationPlan, right:OcamlCallableDeclarationPlan):Bool {
		if (left.id != right.id
			|| left.calleeId != right.calleeId
			|| left.kind != right.kind
			|| left.sourceModuleId != right.sourceModuleId
			|| left.sourceTypeName != right.sourceTypeName
			|| left.sourceFieldName != right.sourceFieldName
			|| left.programRevision != right.programRevision
			|| left.pipelineRevision != right.pipelineRevision
			|| left.proofId != right.proofId
			|| left.proofClaim != right.proofClaim
			|| left.reason != right.reason
			|| left.resultKind != right.resultKind
			|| left.arguments.length != right.arguments.length
			|| left.profileEligibility.length != right.profileEligibility.length)
			return false;
		for (index in 0...left.profileEligibility.length)
			if (left.profileEligibility[index] != right.profileEligibility[index])
				return false;
		if (left.receiver == null || right.receiver == null) {
			if (left.receiver != null || right.receiver != null)
				return false;
		} else if (!sameValue(left.receiver, right.receiver))
			return false;
		if (left.result == null || right.result == null) {
			if (left.result != null || right.result != null)
				return false;
		} else if (!sameValue(left.result, right.result))
			return false;
		for (index in 0...left.arguments.length)
			if (!sameValue(left.arguments[index], right.arguments[index]))
				return false;
		return true;
	}

	public static function copyValue(value:OcamlCallValuePlan):OcamlCallValuePlan {
		return copyValueWithCallbackArgument(value, value.callbackArgument);
	}

	/** Attach the source preparation separately from the declared argument's calling convention. */
	public static function copyValueWithCallbackArgument(value:OcamlCallValuePlan, prepared:Null<OcamlCallableArgumentPlan>):OcamlCallValuePlan {
		return {
			index: value.index,
			parameterOptional: value.parameterOptional,
			inputSemanticTypeId: value.inputSemanticTypeId,
			inputCarrierTypeId: value.inputCarrierTypeId,
			inputRepresentationId: value.inputRepresentationId,
			outputSemanticTypeId: value.outputSemanticTypeId,
			outputCarrierTypeId: value.outputCarrierTypeId,
			outputRepresentationId: value.outputRepresentationId,
			conversion: value.conversion,
			proofId: value.proofId,
			proofClaim: value.proofClaim,
			nullableEnumCarrier: value.nullableEnumCarrier == null ? null : OcamlNullableEnumCarrier.copy(value.nullableEnumCarrier),
			callableView: value.callableView == null ? null : copyCallableView(value.callableView),
			callbackArgument: prepared == null ? null : OcamlCallableArgumentPlan.copy(prepared)
		};
	}

	/** Validate before copying so a mutated descriptor cannot acquire a new valid revision. */
	static function copyCallableView(value:OcamlCallableViewRepresentation.OcamlCallableViewDescriptor):OcamlCallableViewRepresentation.OcamlCallableViewDescriptor {
		OcamlCallableViewRepresentation.validate(value);
		return OcamlCallableViewRepresentation.describe(value.shape);
	}

	public static function copyEvaluationStep(step:OcamlCallEvaluationStep):OcamlCallEvaluationStep {
		return {
			kind: step.kind,
			argumentIndex: step.argumentIndex,
			sourceArgumentIndex: step.sourceArgumentIndex,
			slotId: step.slotId
		};
	}

	/** Returns whether two values describe the same complete sealed crossing. */
	public static function sameValue(left:OcamlCallValuePlan, right:OcamlCallValuePlan):Bool {
		return left.index == right.index
			&& left.parameterOptional == right.parameterOptional
			&& left.inputSemanticTypeId == right.inputSemanticTypeId
			&& left.inputCarrierTypeId == right.inputCarrierTypeId
			&& left.inputRepresentationId == right.inputRepresentationId
			&& left.outputSemanticTypeId == right.outputSemanticTypeId
			&& left.outputCarrierTypeId == right.outputCarrierTypeId
			&& left.outputRepresentationId == right.outputRepresentationId
			&& left.conversion == right.conversion
			&& left.proofId == right.proofId
			&& left.proofClaim == right.proofClaim
			&& sameNullableEnumCarrier(left.nullableEnumCarrier, right.nullableEnumCarrier)
			&& OcamlCallableDeclarationCarrier.same(left.callableView, right.callableView)
			&& (left.callbackArgument == null
				|| right.callbackArgument == null ? left.callbackArgument == null && right.callbackArgument == null : OcamlCallableArgumentPlan.fingerprint(left.callbackArgument) == OcamlCallableArgumentPlan.fingerprint(right.callbackArgument));
	}

	static function sameNullableEnumCarrier(left:Null<OcamlNullableEnumCarrierReference>, right:Null<OcamlNullableEnumCarrierReference>):Bool {
		if (left == null || right == null)
			return left == null && right == null;
		return OcamlNullableEnumCarrier.same(left, right);
	}

	/**
		Returns whether a call occurrence agrees with one callable carrier.

		For an argument, the call's output is the value entering the function. For
		a result, the callable boundary's output is the value entering the call
		occurrence.
	**/
	public static function sameCallableBoundary(callValue:OcamlCallValuePlan, boundaryValue:OcamlCallValuePlan, isResult:Bool):Bool {
		return callValue.index == boundaryValue.index
			&& OcamlCallableDeclarationCarrier.same(callValue.callableView, boundaryValue.callableView)
			&& callValue.parameterOptional == boundaryValue.parameterOptional
			&& (isResult ? (callValue.inputSemanticTypeId == boundaryValue.outputSemanticTypeId
				&& callValue.inputCarrierTypeId == boundaryValue.outputCarrierTypeId
				&& callValue.inputRepresentationId == boundaryValue.outputRepresentationId) : (callValue.outputSemanticTypeId == boundaryValue.inputSemanticTypeId
					&& callValue.outputCarrierTypeId == boundaryValue.inputCarrierTypeId
					&& callValue.outputRepresentationId == boundaryValue.inputRepresentationId));
	}

	/** Returns whether a call and callable agree on value versus effect-only result. */
	public static function sameCallResult(callKind:OcamlCallResultKind, callValue:Null<OcamlCallValuePlan>, boundaryKind:OcamlCallResultKind,
			boundaryValue:Null<OcamlCallValuePlan>):Bool {
		if (callKind != boundaryKind)
			return false;
		return switch (callKind) {
			case Value: callValue != null && boundaryValue != null && sameCallableBoundary(callValue, boundaryValue, true);
			case EffectOnlyVoid: callValue == null && boundaryValue == null;
			case _:
				false;
		}
	}

	/** Returns whether a callable definition exports its declared result carrier. */
	public static function sameBoundaryDeclaration(boundaryValue:OcamlCallValuePlan, declarationValue:OcamlCallValuePlan):Bool {
		return boundaryValue.index == declarationValue.index
			&& OcamlCallableDeclarationCarrier.same(boundaryValue.callableView, declarationValue.callableView)
			&& boundaryValue.parameterOptional == declarationValue.parameterOptional
			&& boundaryValue.outputSemanticTypeId == declarationValue.inputSemanticTypeId
			&& boundaryValue.outputCarrierTypeId == declarationValue.inputCarrierTypeId
			&& boundaryValue.outputRepresentationId == declarationValue.inputRepresentationId;
	}

	/** Returns whether a callable definition and declaration agree on result shape. */
	public static function sameDeclaredResult(boundaryKind:OcamlCallResultKind, boundaryValue:Null<OcamlCallValuePlan>, declarationKind:OcamlCallResultKind,
			declarationValue:Null<OcamlCallValuePlan>):Bool {
		if (boundaryKind != declarationKind)
			return false;
		return switch (boundaryKind) {
			case Value: boundaryValue != null && declarationValue != null && sameBoundaryDeclaration(boundaryValue, declarationValue);
			case EffectOnlyVoid: boundaryValue == null && declarationValue == null;
			case _:
				false;
		}
	}

	/** Rejects a corrupted value outside the closed typed-call carrier families. */
	public static function requireCallValue(value:OcamlCallValuePlan, expectedIndex:Int, owner:String):Void {
		if (value.index != expectedIndex || value.proofId.length == 0 || value.proofClaim.length == 0)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an invalid index or empty conversion proof';
		if ((value.conversion == OcamlCallCarrierConversion.BoxExactEnumToNullableEnum) != (value.nullableEnumCarrier != null))
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has missing or unrelated nullable-enum carrier evidence';
		if (value.callableView != null || value.proofId == OcamlCallableDeclarationCarrier.VALUE_PROOF) {
			OcamlCallableDeclarationCarrier.requireValue(value);
			if (value.callbackArgument != null) {
				OcamlCallableArgumentPlan.requireArgument(value.callbackArgument);
				if (expectedIndex < 0
					|| !OcamlCallableDeclarationCarrier.same(value.callableView, value.callbackArgument.operation.outputLayout))
					throw "reflaxe.ocaml [ocaml-call:invalid-plan]: callback preparation disagrees with its argument slot";
			}
			return;
		}
		if (value.callbackArgument != null)
			throw "reflaxe.ocaml [ocaml-call:invalid-plan]: scalar carrier cannot own callback preparation";
		switch (value.conversion) {
			case Identity:
				if (!sameRepresentationSides(value)
					|| (!isExactIntSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
						&& !isExactBoolSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
						&& !isExactNullIntSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
						&& !isExactNullBoolSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
						&& !isExactStringSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
						&& !isExactDynamicSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
						&& !(expectedIndex < 0
							&& (isNominalInternalSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
								|| isNullableNativeEnumSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId))))
					|| value.proofId != "identity-call-carrier-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an invalid identity crossing';
				}
			case PreserveNullableIntCarrier:
				if (!sameRepresentationSides(value)
					|| !isExactNullIntSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| value.proofId != "nullable-int-call-carrier-preserve-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must preserve one exact Null<Int> Obj.t carrier';
				}
			case BoxExactIntToNullableInt:
				if (!isExactIntSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| !isExactNullIntSide(value.outputSemanticTypeId, value.outputCarrierTypeId, value.outputRepresentationId)
					|| value.proofId != "nullable-int-call-box-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must box exact Int -> int once into exact Null<Int> -> Obj.t';
				}
			case UnboxNullableInt:
				if (expectedIndex < -1
					|| value.parameterOptional
					|| !isExactNullIntSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| !isExactIntSide(value.outputSemanticTypeId, value.outputCarrierTypeId, value.outputRepresentationId)
					|| value.proofId != "nullable-primitive-call-unbox-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must unbox exact Null<Int> -> Obj.t once into exact Int -> int at a required argument or callable result';
				}
			case UnboxNullableBool:
				if (expectedIndex < -1
					|| value.parameterOptional
					|| !isExactNullBoolSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| !isExactBoolSide(value.outputSemanticTypeId, value.outputCarrierTypeId, value.outputRepresentationId)
					|| value.proofId != "nullable-primitive-call-unbox-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must unbox exact Null<Bool> -> Obj.t once into exact Bool -> bool at a required argument or callable result';
				}
			case PreserveNullableBoolCarrier:
				if (!sameRepresentationSides(value)
					|| !isExactNullBoolSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| value.proofId != "nullable-bool-call-carrier-preserve-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must preserve one exact Null<Bool> Obj.t carrier';
				}
			case PreserveDynamicCarrier:
				if (!sameRepresentationSides(value)
					|| !isExactDynamicSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| value.proofId != "dynamic-call-carrier-preserve-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must preserve one exact Dynamic Obj.t carrier';
				}
			case BoxConcreteToDynamic:
				if (expectedIndex < 0
					|| !isConcreteDynamicInputSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| !isExactDynamicSide(value.outputSemanticTypeId, value.outputCarrierTypeId, value.outputRepresentationId)
					|| value.proofId != "dynamic-call-box-concrete-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must box one admitted non-Bool value into the exact Dynamic Obj.t carrier';
				}
			case BoxExactBoolToDynamic:
				if (expectedIndex < 0
					|| !isExactBoolSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| !isExactDynamicSide(value.outputSemanticTypeId, value.outputCarrierTypeId, value.outputRepresentationId)
					|| value.proofId != "dynamic-call-box-bool-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must box exact Bool through the distinguishable runtime Bool carrier before Dynamic';
				}
			case BoxExactBoolToNullableBool:
				if (!isExactBoolSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| !isExactNullBoolSide(value.outputSemanticTypeId, value.outputCarrierTypeId, value.outputRepresentationId)
					|| value.proofId != "nullable-bool-call-box-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must box exact Bool -> bool once into exact Null<Bool> -> Obj.t';
				}
			case BoxExactEnumToNullableEnum:
				if (expectedIndex != -1 || !isExactEnumToNullableResult(value)) {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must box one exact enum result into its matching nullable-enum result carrier';
				}
			case MaterializeOmittedNullableInt:
				if (!value.parameterOptional
					|| !sameRepresentationSides(value)
					|| !isExactNullIntSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| value.proofId != "omitted-nullable-int-call-materialization-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must materialize one omitted optional Null<Int> carrier';
				}
			case MaterializeOmittedNullableBool:
				if (!value.parameterOptional
					|| !sameRepresentationSides(value)
					|| !isExactNullBoolSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| value.proofId != "omitted-nullable-bool-call-materialization-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must materialize one omitted optional Null<Bool> carrier';
				}
			case MaterializeOmittedString:
				if (!value.parameterOptional
					|| !sameRepresentationSides(value)
					|| !isExactStringSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| value.proofId != "omitted-string-call-materialization-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must materialize one omitted optional String carrier';
				}
			case MaterializeOmittedDynamic:
				if (!value.parameterOptional
					|| !sameRepresentationSides(value)
					|| !isExactDynamicSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| value.proofId != "omitted-dynamic-call-materialization-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must materialize one omitted optional Dynamic carrier';
				}
			case MaterializeExplicitNullString:
				if (!value.parameterOptional
					|| !sameRepresentationSides(value)
					|| !isExactStringSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| value.proofId != "explicit-null-string-call-materialization-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must materialize one explicitly supplied null String carrier';
				}
			case MaterializeExplicitNullDynamic:
				if (!value.parameterOptional
					|| !sameRepresentationSides(value)
					|| !isExactDynamicSide(value.inputSemanticTypeId, value.inputCarrierTypeId, value.inputRepresentationId)
					|| value.proofId != "explicit-null-dynamic-call-materialization-v1") {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner must materialize one explicitly supplied null Dynamic carrier';
				}
			case _:
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has unsupported conversion "${value.conversion}"';
		}
	}

	/**
		Returns whether one function body value enters its exact `Null<Enum>` carrier.

		The input is one native OCaml variant. The output is `Obj.t`, which can also
		store the Haxe null sentinel. This check does not authorize an enum call or a
		general `Dynamic` conversion; it validates only a function-result crossing
		whose two semantic type names agree.
	**/
	public static function isExactEnumToNullableResult(value:OcamlCallValuePlan):Bool {
		final reference = value.nullableEnumCarrier;
		if (reference == null)
			return false;
		OcamlNullableEnumCarrier.requireShape(reference);
		final descriptor = reference.descriptor;
		final nullableSemanticTypeId = 'Null<${descriptor.semanticTypeId}>';
		return !value.parameterOptional
			&& value.inputSemanticTypeId == descriptor.semanticTypeId
			&& value.inputCarrierTypeId == descriptor.targetTypeName
			&& value.inputRepresentationId == reference.inputRepresentationId
			&& value.outputSemanticTypeId == nullableSemanticTypeId
			&& value.outputCarrierTypeId == "Obj.t"
			&& value.outputRepresentationId == reference.outputRepresentationId
			&& value.conversion == OcamlCallCarrierConversion.BoxExactEnumToNullableEnum
			&& value.proofId == "nullable-enum-function-result-box-v1";
	}

	/** Rejects a corrupted program-wide declaration before it enters the catalog. */
	public static function requireCallableDeclarationPlan(declaration:OcamlCallableDeclarationPlan):Void {
		if (declaration.kind != OcamlCallKind.DirectStaticHaxeMethod
			&& declaration.kind != OcamlCallKind.DirectInstanceHaxeMethod
			&& declaration.kind != OcamlCallKind.DirectHaxeConstructor)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: callable declaration "${declaration.id}" cannot describe a computed function value';
		requireCallCommon(declaration.calleeId, declaration.sourceModuleId, declaration.sourceTypeName, declaration.sourceFieldName, declaration.kind,
			declaration.arguments, declaration.resultKind, declaration.result, declaration.profileEligibility, declaration.reason, declaration.proofId,
			declaration.proofClaim, declaration.programRevision, declaration.pipelineRevision, 'callable declaration "${declaration.id}"',
			declaration.receiver);
		if (declaration.receiver != null)
			requireCallValue(declaration.receiver, -2, 'callable declaration "${declaration.id}" receiver');
		if (!Lambda.foreach(declaration.arguments, value -> value.conversion == OcamlCallCarrierConversion.Identity
			&& value.callbackArgument == null)
			|| (declaration.receiver != null && declaration.receiver.conversion != OcamlCallCarrierConversion.Identity)
			|| (declaration.result != null && declaration.result.conversion != OcamlCallCarrierConversion.Identity)) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: callable declaration "${declaration.id}" must use identity carrier records';
		}
	}

	/** Rejects a corrupted call occurrence before syntax can consume it. */
	public static function requireCall(call:OcamlCallDecision):Void {
		if (call.callbackInvocation != null) {
			if (call.kind != OcamlCallKind.TypedFunctionValue || call.proofId != OcamlCallableDeclarationCarrier.INVOCATION_PROOF)
				throw "reflaxe.ocaml [ocaml-call:invalid-plan]: view invocation requires its exact computed-call proof";
			OcamlCallableInvocationContract.requireInvocation(call.callbackInvocation);
			if (OcamlCallableInvocationContract.calleeId(call.callbackInvocation, {
				functionId: call.functionId,
				programRevision: call.programRevision,
				bodyRevision: call.bodyRevision,
				pipelineRevision: call.pipelineRevision
			}) != call.calleeId)
				throw "reflaxe.ocaml [ocaml-call:invalid-plan]: callback invocation belongs to another callee occurrence";
			OcamlCallableDeclarationCarrier.requireSignature(call.callbackInvocation.layout, call.arguments, call.result);
		} else if (call.proofId == OcamlCallableDeclarationCarrier.INVOCATION_PROOF)
			throw "reflaxe.ocaml [ocaml-call:invalid-plan]: view invocation lost its recursive signature";
		for (argument in call.arguments)
			if (argument.callbackArgument != null) {
				final operation = argument.callbackArgument.operation;
				if (operation.id != call.id + ":callback-argument:" + argument.index
					|| operation.binding.functionId != call.functionId
					|| operation.binding.programRevision != call.programRevision
					|| operation.binding.bodyRevision != call.bodyRevision
					|| operation.binding.pipelineRevision != call.pipelineRevision)
					throw "reflaxe.ocaml [ocaml-call:invalid-plan]: callback argument belongs to another caller body";
			}
		if (call.kind == OcamlCallKind.GenericInstanceHaxeMethod) {
			genericCallRequireCall(call);
			return;
		}
		if (call.genericInstanceTarget != null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: ordinary call "${call.id}" owns a generic instance target';
		if (call.kind == OcamlCallKind.DynamicFunctionValue) {
			requireDynamicFunctionCall(call);
			return;
		}
		if (call.kind == OcamlCallKind.StandardArrayMethod) {
			requireStandardArrayCall(call);
			return;
		}
		if (call.kind == OcamlCallKind.StandardIMapMethod) {
			requireStandardIMapCall(call);
			return;
		}
		if (call.kind == OcamlCallKind.StructuralIteratorMethod) {
			requireStructuralIteratorCall(call);
			return;
		}
		if (call.standardArrayTarget != null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: non-Array call "${call.id}" owns a standard Array target';
		if (call.standardIMapTarget != null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: non-IMap call "${call.id}" owns a standard IMap target';
		if (call.structuralIteratorTarget != null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: ordinary call "${call.id}" owns a structural Iterator target';
		if (call.dynamicFunctionTarget != null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: ordinary call "${call.id}" owns a Dynamic function target';
		requireCallCommon(call.calleeId, call.sourceModuleId, call.sourceTypeName, call.sourceFieldName, call.kind, call.arguments, call.resultKind,
			call.result, call.profileEligibility, call.reason, call.proofId, call.proofClaim, call.programRevision, call.pipelineRevision,
			'call "${call.id}"', call.receiver);
		if (call.receiver != null) {
			requireCallValue(call.receiver, -2, 'call "${call.id}" receiver');
			if (call.receiver.conversion != OcamlCallCarrierConversion.Identity)
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" must preserve its exact receiver carrier';
		}
		if (call.result != null && call.result.conversion != OcamlCallCarrierConversion.Identity)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" must preserve its exact declared result carrier';
		if (call.resultMaterialization != null
			&& (call.resultMaterialization != OcamlCallResultMaterialization.UntypedVoidAsDynamicNull
				|| call.kind != OcamlCallKind.DirectStaticHaxeMethod
				|| call.resultKind != OcamlCallResultKind.EffectOnlyVoid
				|| call.result != null)) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" has an unsupported result materialization';
		}
		for (argument in call.arguments) {
			if ((isNullableSemanticType(argument.outputSemanticTypeId) || argument.outputSemanticTypeId == "Dynamic")
				&& argument.conversion == OcamlCallCarrierConversion.Identity) {
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" must explicitly preserve an existing ${argument.outputSemanticTypeId} carrier or box its exact primitive';
			}
		}
		if (call.functionId.length == 0 || call.bodyRevision.length == 0)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" has an empty caller or body revision';
		if (call.source.file.length == 0 || call.source.min < 0 || call.source.max < call.source.min)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" has an invalid source occurrence';
		final hasMaterializedCallee = call.kind == OcamlCallKind.TypedFunctionValue;
		final hasMaterializedReceiver = call.kind == OcamlCallKind.DirectInstanceHaxeMethod;
		final scheduleOffset = (hasMaterializedCallee ? 1 : 0) + (hasMaterializedReceiver ? 1 : 0);
		if (call.evaluationSchedule.length != call.arguments.length + scheduleOffset + 1)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" has an invalid evaluation schedule';
		if (hasMaterializedCallee) {
			final callee = call.evaluationSchedule[0];
			if (callee.kind != OcamlCallEvaluationStepKind.MaterializeCallee
				|| callee.argumentIndex != null
				|| callee.sourceArgumentIndex != null
				|| callee.slotId != calleeSlotId(call.id)) {
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" has an invalid callee materialization';
			}
		}
		if (hasMaterializedReceiver) {
			final receiver = call.evaluationSchedule[0];
			if (call.receiver == null
				|| receiver.kind != OcamlCallEvaluationStepKind.MaterializeReceiver
				|| receiver.argumentIndex != null
				|| receiver.sourceArgumentIndex != null
				|| receiver.slotId != receiverSlotId(call.id)) {
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" has an invalid receiver materialization';
			}
		}
		var sourceArgumentIndex = 0;
		for (index in 0...call.arguments.length) {
			final argument = call.arguments[index];
			final step = call.evaluationSchedule[index + scheduleOffset];
			final omitted = isOmittedConversion(argument.conversion);
			final expectedKind = omitted ? OcamlCallEvaluationStepKind.MaterializeOmittedArgument : OcamlCallEvaluationStepKind.MaterializeArgument;
			final expectedSourceIndex:Null<Int> = omitted ? null : sourceArgumentIndex++;
			if (step.kind != expectedKind
				|| step.argumentIndex != index
				|| step.sourceArgumentIndex != expectedSourceIndex
				|| step.slotId != argumentSlotId(call.id, index)) {
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" has an invalid argument materialization at schedule index $index';
			}
		}
		final invocation = call.evaluationSchedule[call.evaluationSchedule.length - 1];
		if (invocation.kind != OcamlCallEvaluationStepKind.InvokeCallee
			|| invocation.argumentIndex != null
			|| invocation.sourceArgumentIndex != null
			|| invocation.slotId != null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "${call.id}" has an invalid invocation step';
	}

	/** Rejects a corrupted Dynamic function call before syntax can consume it. */
	static function requireDynamicFunctionCall(call:OcamlCallDecision):Void {
		final target = call.dynamicFunctionTarget;
		if (target == null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function call "${call.id}" has no typed target';
		requireDynamicFunctionTarget(target);
		if (call.calleeId.length == 0
			|| call.sourceModuleId.length != 0
			|| call.sourceTypeName.length != 0
			|| call.sourceFieldName.length != 0
			|| call.receiver != null
			|| call.arguments.length != 0
			|| call.resultKind != target.resultKind
			|| call.result != null
			|| call.standardArrayTarget != null
			|| call.standardIMapTarget != null
			|| call.structuralIteratorTarget != null
			|| call.proofId != target.proofId
			|| call.proofClaim != target.proofClaim
			|| call.reason.length == 0
			|| call.functionId.length == 0
			|| call.programRevision.length == 0
			|| call.bodyRevision.length == 0
			|| call.pipelineRevision.length == 0
			|| call.source.file.length == 0
			|| call.source.min < 0
			|| call.source.max < call.source.min
			|| call.profileEligibility.length != 2
			|| call.profileEligibility[0] != "metal"
			|| call.profileEligibility[1] != "portable") {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function call "${call.id}" has incomplete or conflicting source, proof, profile, or revision facts';
		}
		final argumentCount = target.argumentSemanticTypeIds.length;
		if (call.evaluationSchedule.length != argumentCount + 2)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function call "${call.id}" has an invalid evaluation schedule';
		final callee = call.evaluationSchedule[0];
		if (callee.kind != OcamlCallEvaluationStepKind.MaterializeCallee
			|| callee.argumentIndex != null
			|| callee.sourceArgumentIndex != null
			|| callee.slotId != calleeSlotId(call.id)) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function call "${call.id}" has an invalid callee materialization';
		}
		for (index in 0...argumentCount) {
			final step = call.evaluationSchedule[index + 1];
			if (step.kind != OcamlCallEvaluationStepKind.MaterializeArgument
				|| step.argumentIndex != index
				|| step.sourceArgumentIndex != index
				|| step.slotId != argumentSlotId(call.id, index)) {
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function call "${call.id}" has an invalid argument materialization at index $index';
			}
		}
		final invocation = call.evaluationSchedule[call.evaluationSchedule.length - 1];
		if (invocation.kind != OcamlCallEvaluationStepKind.InvokeCallee
			|| invocation.argumentIndex != null
			|| invocation.sourceArgumentIndex != null
			|| invocation.slotId != null) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function call "${call.id}" has an invalid invocation step';
		}
	}

	/** Rejects invalid or incomplete plain-data facts for a Dynamic call. */
	public static function requireDynamicFunctionTarget(target:OcamlDynamicFunctionCallTarget):Void {
		if (target.calleeSemanticTypeId != "Dynamic"
			|| target.calleeCarrierTypeId != "Obj.t"
			|| Lambda.exists(target.argumentSemanticTypeIds, semanticTypeId -> semanticTypeId.length == 0)
			|| target.resultSemanticTypeId.length == 0
			|| target.proofId != DYNAMIC_FUNCTION_CALL_PROOF_ID
			|| target.proofClaim.length == 0) {
			throw "reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function target has incomplete or conflicting carrier and proof facts";
		}
		switch (target.resultKind) {
			case Value if (target.resultSemanticTypeId == "Void"):
				throw "reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function target records Void as a value result";
			case EffectOnlyVoid if (target.resultSemanticTypeId != "Void"):
				throw "reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function target records a non-Void effect-only result";
			case Value, EffectOnlyVoid:
			case _:
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: Dynamic function target has unsupported result kind ${target.resultKind}';
		}
	}

	/** Rejects a corrupted standard Array call before syntax can consume it. */
	static function requireStandardArrayCall(call:OcamlCallDecision):Void {
		final target = call.standardArrayTarget;
		if (target == null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard Array call "${call.id}" has no typed target operation';
		OcamlStandardArrayCallContract.require(target);
		final expectedField = OcamlStandardArrayCallContract.sourceFieldName(target.operation);
		if (call.calleeId != 'Array|Array::$expectedField'
			|| call.sourceModuleId != "Array"
			|| call.sourceTypeName != "Array"
			|| call.sourceFieldName != expectedField
			|| call.receiver != null
			|| call.arguments.length != 0
			|| call.resultKind != standardArrayCallResultKind(target.resultKind)
			|| call.result != null
			|| call.standardIMapTarget != null
			|| call.structuralIteratorTarget != null
			|| call.proofId != OcamlStandardArrayCallContract.PROOF_ID
			|| call.proofClaim != target.proofClaim
			|| call.reason.length == 0
			|| call.functionId.length == 0
			|| call.programRevision.length == 0
			|| call.bodyRevision.length == 0
			|| call.pipelineRevision.length == 0
			|| call.source.file.length == 0
			|| call.source.min < 0
			|| call.source.max < call.source.min
			|| call.profileEligibility.length != 2
			|| call.profileEligibility[0] != "metal"
			|| call.profileEligibility[1] != "portable") {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard Array call "${call.id}" has incomplete or conflicting source, proof, profile, or revision facts';
		}
		final argumentCount = target.argumentSemanticTypeIds.length;
		if (call.evaluationSchedule.length != argumentCount + 2)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard Array call "${call.id}" has an invalid evaluation schedule';
		final receiver = call.evaluationSchedule[0];
		if (receiver.kind != OcamlCallEvaluationStepKind.MaterializeReceiver
			|| receiver.argumentIndex != null
			|| receiver.sourceArgumentIndex != null
			|| receiver.slotId != receiverSlotId(call.id)) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard Array call "${call.id}" has an invalid receiver materialization';
		}
		for (index in 0...argumentCount) {
			final step = call.evaluationSchedule[index + 1];
			if (step.kind != OcamlCallEvaluationStepKind.MaterializeArgument
				|| step.argumentIndex != index
				|| step.sourceArgumentIndex != index
				|| step.slotId != argumentSlotId(call.id, index)) {
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard Array call "${call.id}" has an invalid argument materialization at index $index';
			}
		}
		final invocation = call.evaluationSchedule[call.evaluationSchedule.length - 1];
		if (invocation.kind != OcamlCallEvaluationStepKind.InvokeCallee
			|| invocation.argumentIndex != null
			|| invocation.sourceArgumentIndex != null
			|| invocation.slotId != null) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard Array call "${call.id}" has an invalid invocation step';
		}
	}

	/** Converts the Array-specific result fact into the shared call result kind. */
	public static function standardArrayCallResultKind(resultKind:OcamlStandardArrayResultKind):OcamlCallResultKind {
		return switch (resultKind) {
			case Value: OcamlCallResultKind.Value;
			case EffectOnlyVoid: OcamlCallResultKind.EffectOnlyVoid;
			case _: throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: unsupported standard Array result kind "$resultKind"';
		}
	}

	/**
		Rejects a corrupted standard `IMap` call before syntax can consume it.

		This call kind owns its generic carrier and result facts inside the
		specialized target plan, so it deliberately has no ordinary callable
		declaration or closed primitive `OcamlCallValuePlan` records.
	**/
	static function requireStandardIMapCall(call:OcamlCallDecision):Void {
		final target = call.standardIMapTarget;
		if (target == null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard IMap call "${call.id}" has no typed target operation';
		OcamlStandardIMapCallContract.require(target);
		final expectedField = OcamlStandardIMapCallContract.sourceFieldName(target.operation);
		if (call.calleeId != 'haxe.Constraints|haxe.IMap::$expectedField'
			|| call.sourceModuleId != "haxe.Constraints"
			|| call.sourceTypeName != "IMap"
			|| call.sourceFieldName != expectedField
			|| call.receiver != null
			|| call.arguments.length != 0
			|| call.result != null
			|| call.standardArrayTarget != null
			|| call.structuralIteratorTarget != null
			|| call.proofId != OcamlStandardIMapCallContract.PROOF_ID
			|| call.proofClaim != target.proofClaim
			|| call.reason.length == 0
			|| call.functionId.length == 0
			|| call.programRevision.length == 0
			|| call.bodyRevision.length == 0
			|| call.pipelineRevision.length == 0
			|| call.source.file.length == 0
			|| call.source.min < 0
			|| call.source.max < call.source.min
			|| call.profileEligibility.length != 2
			|| call.profileEligibility[0] != "metal"
			|| call.profileEligibility[1] != "portable") {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard IMap call "${call.id}" has incomplete or conflicting source, proof, profile, or revision facts';
		}
		final effectOnly = target.resultSemanticTypeId == "Void";
		if ((effectOnly && call.resultKind != OcamlCallResultKind.EffectOnlyVoid)
			|| (!effectOnly && call.resultKind != OcamlCallResultKind.Value)) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard IMap call "${call.id}" disagrees with its typed result';
		}
		final argumentCount = target.argumentSemanticTypeIds.length;
		if (call.evaluationSchedule.length != argumentCount + 2)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard IMap call "${call.id}" has an invalid evaluation schedule';
		final receiver = call.evaluationSchedule[0];
		if (receiver.kind != OcamlCallEvaluationStepKind.MaterializeReceiver
			|| receiver.argumentIndex != null
			|| receiver.sourceArgumentIndex != null
			|| receiver.slotId != receiverSlotId(call.id)) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard IMap call "${call.id}" has an invalid receiver materialization';
		}
		for (index in 0...argumentCount) {
			final step = call.evaluationSchedule[index + 1];
			if (step.kind != OcamlCallEvaluationStepKind.MaterializeArgument
				|| step.argumentIndex != index
				|| step.sourceArgumentIndex != index
				|| step.slotId != argumentSlotId(call.id, index)) {
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard IMap call "${call.id}" has an invalid argument materialization at index $index';
			}
		}
		final invocation = call.evaluationSchedule[call.evaluationSchedule.length - 1];
		if (invocation.kind != OcamlCallEvaluationStepKind.InvokeCallee
			|| invocation.argumentIndex != null
			|| invocation.sourceArgumentIndex != null
			|| invocation.slotId != null) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: standard IMap call "${call.id}" has an invalid invocation step';
		}
	}

	/**
		Rejects a corrupted direct structural Iterator call before syntax runs.

		A structural Iterator is a Haxe value with zero-argument `hasNext` and
		`next` functions, regardless of the concrete class that produced it. The
		sealed target records which `HxIterator` operation implements the direct
		call, while the evaluation schedule guarantees that the receiver is
		evaluated exactly once.
	**/
	static function requireStructuralIteratorCall(call:OcamlCallDecision):Void {
		final target = call.structuralIteratorTarget;
		if (target == null)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: structural Iterator call "${call.id}" has no typed target operation';
		OcamlStructuralIteratorCallContract.require(target);
		final expectedField = OcamlStructuralIteratorCallContract.sourceFieldName(target.operation);
		if (call.calleeId != 'haxe.Iterator|Iterator::$expectedField'
			|| call.sourceModuleId != "haxe.Iterator"
			|| call.sourceTypeName != "Iterator"
			|| call.sourceFieldName != expectedField
			|| call.receiver != null
			|| call.arguments.length != 0
			|| call.resultKind != OcamlCallResultKind.Value
			|| call.result != null
			|| call.standardArrayTarget != null
			|| call.standardIMapTarget != null
			|| call.proofId != OcamlStructuralIteratorCallContract.PROOF_ID
			|| call.proofClaim != target.proofClaim
			|| call.reason.length == 0
			|| call.functionId.length == 0
			|| call.programRevision.length == 0
			|| call.bodyRevision.length == 0
			|| call.pipelineRevision.length == 0
			|| call.source.file.length == 0
			|| call.source.min < 0
			|| call.source.max < call.source.min
			|| call.profileEligibility.length != 2
			|| call.profileEligibility[0] != "metal"
			|| call.profileEligibility[1] != "portable") {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: structural Iterator call "${call.id}" has incomplete or conflicting source, proof, profile, or revision facts';
		}
		if (call.evaluationSchedule.length != 2)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: structural Iterator call "${call.id}" has an invalid evaluation schedule';
		final receiver = call.evaluationSchedule[0];
		if (receiver.kind != OcamlCallEvaluationStepKind.MaterializeReceiver
			|| receiver.argumentIndex != null
			|| receiver.sourceArgumentIndex != null
			|| receiver.slotId != receiverSlotId(call.id)) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: structural Iterator call "${call.id}" has an invalid receiver materialization';
		}
		final invocation = call.evaluationSchedule[1];
		if (invocation.kind != OcamlCallEvaluationStepKind.InvokeCallee
			|| invocation.argumentIndex != null
			|| invocation.sourceArgumentIndex != null
			|| invocation.slotId != null) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: structural Iterator call "${call.id}" has an invalid invocation step';
		}
	}

	/**
		Rejects a corrupted final callable boundary before publication.

		A callable boundary records the parameter and result carriers that one
		function definition accepts. Ordinary methods use a declaration identity;
		a nested function literal instead uses its parent-scoped lexical identity.
		Both forms are validated here so syntax never has to infer the signature.
	**/
	public static function requireCallableBoundary(boundary:OcamlCallableBoundaryPlan):Void {
		if (boundary.kind != OcamlCallKind.DirectStaticHaxeMethod
			&& boundary.kind != OcamlCallKind.DirectInstanceHaxeMethod
			&& boundary.kind != OcamlCallKind.DirectHaxeConstructor
			&& boundary.kind != OcamlCallKind.TypedFunctionValue)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: callable boundary "${boundary.id}" has unsupported kind ${boundary.kind}';
		requireCallCommon(boundary.calleeId, boundary.sourceModuleId, boundary.sourceTypeName, boundary.sourceFieldName, boundary.kind, boundary.arguments,
			boundary.resultKind, boundary.result, boundary.profileEligibility, boundary.reason, boundary.proofId, boundary.proofClaim,
			boundary.programRevision, boundary.pipelineRevision, 'callable boundary "${boundary.id}"', boundary.receiver);
		if (boundary.receiver != null)
			requireCallValue(boundary.receiver, -2, 'callable boundary "${boundary.id}" receiver');
		if (!Lambda.foreach(boundary.arguments, value -> value.conversion == OcamlCallCarrierConversion.Identity
			&& value.callbackArgument == null))
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: callable boundary "${boundary.id}" arguments must use identity carrier records';
		if (boundary.functionId.length == 0 || boundary.bodyRevision.length == 0)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: callable boundary "${boundary.id}" has an empty function or body revision';
		if (boundary.callbackReturns != null) {
			if (boundary.result == null
				|| boundary.result.callableView == null
				|| boundary.callbackReturnCount == null
				|| boundary.callbackReturnCount != boundary.callbackReturns.length)
				throw "reflaxe.ocaml [ocaml-call:invalid-plan]: callback returns require a declared view result";
			final binding:OcamlFunctionPlanBinding = {
				functionId: boundary.functionId,
				programRevision: boundary.programRevision,
				bodyRevision: boundary.bodyRevision,
				pipelineRevision: boundary.pipelineRevision
			};
			for (returned in boundary.callbackReturns) {
				OcamlCallableReturnContract.requireBinding(returned, binding);
				OcamlCallableDeclarationCarrier.requireSignature(returned.boundary.layout, boundary.arguments, boundary.result);
				if (returned.boundary.calleeId != boundary.calleeId
					|| !OcamlCallableDeclarationCarrier.same(OcamlCallableReturnContract.operation(returned).outputLayout, boundary.result.callableView))
					throw "reflaxe.ocaml [ocaml-call:invalid-plan]: callback return disagrees with its declaration";
			}
		} else if (boundary.callbackReturnCount != null || (boundary.result != null && boundary.result.callableView != null))
			throw "reflaxe.ocaml [ocaml-call:invalid-plan]: callback result has no sealed return occurrences";
	}

	static function requireCallCommon(calleeId:String, sourceModuleId:String, sourceTypeName:String, sourceFieldName:String, kind:OcamlCallKind,
			arguments:Array<OcamlCallValuePlan>, resultKind:OcamlCallResultKind, result:Null<OcamlCallValuePlan>, profileEligibility:Array<String>,
			reason:String, proofId:String, proofClaim:String, programRevision:String, pipelineRevision:String, owner:String,
			?receiver:Null<OcamlCallValuePlan>):Void {
		if (calleeId.length == 0)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an empty typed callee identity';
		switch (kind) {
			case DirectStaticHaxeMethod:
				if (receiver != null)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner assigns a receiver to a static method';
				if (sourceModuleId.length == 0 || sourceTypeName.length == 0 || sourceFieldName.length == 0)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an incomplete Haxe declaration identity';
				if (proofId != DIRECT_STATIC_SIGNATURE_PROOF_ID && proofId != OcamlCallableDeclarationCarrier.SIGNATURE_PROOF)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has a mismatched direct-static signature proof';
			case DirectStaticGenericIdentity:
				if (receiver != null)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner assigns a receiver to a static generic identity';
				if (sourceModuleId.length == 0 || sourceTypeName.length == 0 || sourceFieldName.length == 0)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an incomplete generic identity declaration';
				if (proofId != DIRECT_STATIC_GENERIC_IDENTITY_PROOF_ID)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has a mismatched generic identity proof';
				if (arguments.length != 1
					|| arguments[0].parameterOptional
					|| arguments[0].conversion != OcamlCallCarrierConversion.Identity
					|| !sameRepresentationSides(arguments[0])
					|| resultKind != OcamlCallResultKind.Value
					|| result == null
					|| result.conversion != OcamlCallCarrierConversion.Identity
					|| !sameRepresentationSides(result)
					|| arguments[0].outputSemanticTypeId != result.outputSemanticTypeId
					|| arguments[0].outputCarrierTypeId != result.outputCarrierTypeId
					|| arguments[0].outputRepresentationId != result.outputRepresentationId) {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner does not preserve one exact generic identity carrier';
				}
			case DirectInstanceHaxeMethod:
				if (receiver == null)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has no sealed instance receiver';
				if (!isNominalInternalSide(receiver.inputSemanticTypeId, receiver.inputCarrierTypeId, receiver.inputRepresentationId)
					|| !isNominalInternalSide(receiver.outputSemanticTypeId, receiver.outputCarrierTypeId, receiver.outputRepresentationId)) {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an instance receiver outside the sealed nominal carrier family';
				}
				if (sourceModuleId.length == 0 || sourceTypeName.length == 0 || sourceFieldName.length == 0)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an incomplete Haxe declaration identity';
				if (proofId != DIRECT_INSTANCE_SIGNATURE_PROOF_ID)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has a mismatched direct-instance signature proof';
			case DirectHaxeConstructor:
				if (receiver != null)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner assigns a receiver to a constructor';
				if (sourceModuleId.length == 0 || sourceTypeName.length == 0 || sourceFieldName != "new")
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an incomplete Haxe constructor identity';
				if (proofId != DIRECT_CONSTRUCTOR_SIGNATURE_PROOF_ID)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has a mismatched direct-constructor signature proof';
				if (arguments.length != 1 || arguments[0].parameterOptional)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner is outside the one-required-argument constructor slice';
				if (!isExactIntSide(arguments[0].inputSemanticTypeId, arguments[0].inputCarrierTypeId, arguments[0].inputRepresentationId)
					|| !isExactIntSide(arguments[0].outputSemanticTypeId, arguments[0].outputCarrierTypeId, arguments[0].outputRepresentationId)) {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner is outside the first exact Int constructor-argument slice';
				}
				if (resultKind != OcamlCallResultKind.Value
					|| result == null
					|| !isNominalInternalSide(result.inputSemanticTypeId, result.inputCarrierTypeId, result.inputRepresentationId)
					|| !isNominalInternalSide(result.outputSemanticTypeId, result.outputCarrierTypeId, result.outputRepresentationId)) {
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has no sealed nominal constructor result';
				}
			case TypedFunctionValue:
				if (receiver != null)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner assigns a receiver to a function value';
				if (sourceModuleId.length != 0 || sourceTypeName.length != 0 || sourceFieldName.length != 0)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner assigns declaration fields to a first-class function value';
				if (proofId.indexOf(FUNCTION_VALUE_SIGNATURE_PROOF_ID_PREFIX) != 0
					&& proofId != OcamlCallableDeclarationCarrier.INVOCATION_PROOF)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has a mismatched function-value signature proof';
			case _:
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has unsupported kind $kind';
		}
		final hasCallback = Lambda.exists(arguments, value -> value.callableView != null)
			|| (result != null && result.callableView != null);
		if (hasCallback
			&& !(kind == OcamlCallKind.DirectStaticHaxeMethod && proofId == OcamlCallableDeclarationCarrier.SIGNATURE_PROOF)
			&& !(kind == OcamlCallKind.TypedFunctionValue && proofId == OcamlCallableDeclarationCarrier.INVOCATION_PROOF))
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has callback carriers without a selected callback declaration';
		for (index in 0...arguments.length)
			requireCallValue(arguments[index], index, '$owner argument $index');
		var optionalSeen = false;
		for (index in 0...arguments.length) {
			final argument = arguments[index];
			if (argument.parameterOptional) {
				if (optionalSeen || index != arguments.length - 1 || !isOptionalSemanticType(argument.outputSemanticTypeId))
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an unsupported optional-parameter shape';
				optionalSeen = true;
			}
		}
		switch (resultKind) {
			case Value:
				if (result == null)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has a value result kind without a value crossing';
				if (result.parameterOptional)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner result cannot be an optional parameter';
				requireCallValue(result, -1, '$owner result');
			case EffectOnlyVoid:
				if (result != null)
					throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner effect-only Void result cannot carry a representation or conversion';
			case _:
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has unsupported result kind $resultKind';
		}
		if (profileEligibility.length != 2 || profileEligibility[0] != "metal" || profileEligibility[1] != "portable")
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an unsupported profile inventory';
		if (reason.length == 0 || proofClaim.length == 0)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an incomplete typed-call proof';
		if (programRevision.length == 0 || pipelineRevision.length == 0)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner has an empty program or pipeline revision';
		if (kind == OcamlCallKind.TypedFunctionValue && proofId != OcamlCallableDeclarationCarrier.INVOCATION_PROOF) {
			requireFunctionValueSignatureMatrix(arguments, resultKind, result, proofId, owner);
		}
	}

	/**
		Validates every computed callback against the same representation matrix.

		The occurrence has no program-wide declaration, so its sealed argument
		and result records are the complete boundary. Signature-specific branches
		would let validation drift each time another callback type is admitted.
	**/
	static function requireFunctionValueSignatureMatrix(arguments:Array<OcamlCallValuePlan>, resultKind:OcamlCallResultKind, result:Null<OcamlCallValuePlan>,
			proofId:String, owner:String):Void {
		for (argument in arguments) {
			if (!isAdmittedInternalSide(argument.inputSemanticTypeId, argument.inputCarrierTypeId, argument.inputRepresentationId)
				|| !isAdmittedInternalSide(argument.outputSemanticTypeId, argument.outputCarrierTypeId, argument.outputRepresentationId)) {
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner contains an argument outside the function-value signature matrix';
			}
		}
		final directionalNullableEnumResult = result != null && isExactEnumToNullableResult(result);
		final preservedNullableEnumResult = result != null
			&& isNullableNativeEnumSide(result.inputSemanticTypeId, result.inputCarrierTypeId, result.inputRepresentationId)
			&& isNullableNativeEnumSide(result.outputSemanticTypeId, result.outputCarrierTypeId, result.outputRepresentationId);
		if (resultKind == OcamlCallResultKind.Value
			&& (result == null
				|| (!isAdmittedInternalSide(result.inputSemanticTypeId, result.inputCarrierTypeId, result.inputRepresentationId)
					&& !isNominalInternalSide(result.inputSemanticTypeId, result.inputCarrierTypeId, result.inputRepresentationId)
					&& !preservedNullableEnumResult
					&& !directionalNullableEnumResult)
				|| (!isAdmittedInternalSide(result.outputSemanticTypeId, result.outputCarrierTypeId, result.outputRepresentationId)
					&& !isNominalInternalSide(result.outputSemanticTypeId, result.outputCarrierTypeId, result.outputRepresentationId)
					&& !preservedNullableEnumResult
					&& !directionalNullableEnumResult)
				|| (!directionalNullableEnumResult
					&& (!sameRepresentationSides(result) || result.conversion != OcamlCallCarrierConversion.Identity)))) {
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner contains a result outside the function-value signature matrix';
		}
		final expectedProofId = functionValueProofId(arguments, resultKind, result);
		if (proofId != expectedProofId)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: $owner binds proof "$proofId" to the wrong canonical function-value signature; expected "$expectedProofId"';
	}

	/** Reconstructs the versioned proof identity from one sealed callback boundary. */
	public static function functionValueProofId(arguments:Array<OcamlCallValuePlan>, resultKind:OcamlCallResultKind, result:Null<OcamlCallValuePlan>):String {
		final parameterIds = arguments.map(argument -> (argument.parameterOptional ? "?" : "") + argument.outputSemanticTypeId);
		final resultId = switch (resultKind) {
			case Value:
				if (result == null)
					throw "reflaxe.ocaml [ocaml-call:invalid-plan]: cannot identify a value-returning function signature without a result";
				result.outputSemanticTypeId;
			case EffectOnlyVoid:
				if (result != null)
					throw "reflaxe.ocaml [ocaml-call:invalid-plan]: cannot identify an effect-only function signature with a result carrier";
				"Void";
			case _:
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: cannot identify unsupported function result kind "$resultKind"';
		}
		return FUNCTION_VALUE_SIGNATURE_PROOF_ID_PREFIX + '(${parameterIds.join(",")})->$resultId';
	}

	static function sameRepresentationSides(value:OcamlCallValuePlan):Bool {
		return value.inputSemanticTypeId == value.outputSemanticTypeId
			&& value.inputCarrierTypeId == value.outputCarrierTypeId
			&& value.inputRepresentationId == value.outputRepresentationId;
	}

	static function isExactIntSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		return semanticTypeId == "Int" && carrierTypeId == "int" && representationId == "representation:Int:internal-value";
	}

	static function isExactBoolSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		return semanticTypeId == "Bool" && carrierTypeId == "bool" && representationId == "representation:Bool:internal-value";
	}

	static function isExactNullIntSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		return semanticTypeId == "Null<Int>" && carrierTypeId == "Obj.t" && representationId == "representation:Null<Int>:internal-value";
	}

	static function isExactNullBoolSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		return semanticTypeId == "Null<Bool>"
			&& carrierTypeId == "Obj.t"
			&& representationId == "representation:Null<Bool>:internal-value";
	}

	static function isExactStringSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		return semanticTypeId == "String" && carrierTypeId == "string" && representationId == "representation:String:internal-value";
	}

	static function isExactDynamicSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		return semanticTypeId == "Dynamic" && carrierTypeId == "Obj.t" && representationId == "representation:Dynamic:internal-value";
	}

	/** Reports whether one closed non-Bool carrier can enter Dynamic via `Obj.repr`. */
	public static function isConcreteDynamicInputSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		return isExactIntSide(semanticTypeId, carrierTypeId, representationId)
			|| isExactStringSide(semanticTypeId, carrierTypeId, representationId)
			|| isNominalInternalSide(semanticTypeId, carrierTypeId, representationId);
	}

	static function isAdmittedInternalSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		return isExactIntSide(semanticTypeId, carrierTypeId, representationId)
			|| isExactBoolSide(semanticTypeId, carrierTypeId, representationId)
			|| isExactNullIntSide(semanticTypeId, carrierTypeId, representationId)
			|| isExactNullBoolSide(semanticTypeId, carrierTypeId, representationId)
			|| isExactStringSide(semanticTypeId, carrierTypeId, representationId)
			|| isExactDynamicSide(semanticTypeId, carrierTypeId, representationId);
	}

	static function isNullableSemanticType(semanticTypeId:String):Bool {
		return semanticTypeId == "Null<Int>" || semanticTypeId == "Null<Bool>";
	}

	static function isOptionalSemanticType(semanticTypeId:String):Bool {
		return isNullableSemanticType(semanticTypeId) || semanticTypeId == "String" || semanticTypeId == "Dynamic";
	}

	/** Recognizes the identity shape used by a sealed program-owned class record. */
	public static function isNominalInternalSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		return semanticTypeId.length > 0
			&& semanticTypeId.indexOf("<") < 0
			&& carrierTypeId.length > 0
			&& !isAdmittedInternalSide(semanticTypeId, carrierTypeId, representationId)
			&& representationId == 'representation:$semanticTypeId:internal-value';
	}

	/** Recognizes one already-boxed nullable carrier paired with a native enum. */
	public static function isNullableNativeEnumSide(semanticTypeId:String, carrierTypeId:String, representationId:String):Bool {
		if (!StringTools.startsWith(semanticTypeId, "Null<") || !StringTools.endsWith(semanticTypeId, ">"))
			return false;
		final nativeSemanticTypeId = semanticTypeId.substr(5, semanticTypeId.length - 6);
		return nativeSemanticTypeId.length > 0
			&& nativeSemanticTypeId.indexOf("<") < 0
			&& carrierTypeId == "Obj.t"
			&& representationId == 'representation:$semanticTypeId:internal-value';
	}

	/** Returns whether the typed source occurrence is the explicit null literal. */
	public static function isExplicitNullExpression(expression:TypedExpr):Bool {
		return switch (expression.expr) {
			case TConst(TNull): true;
			case _: false;
		}
	}

	/** Returns the stable plan-local carrier slot for one source argument. */
	public static function argumentSlotId(callId:String, argumentIndex:Int):String {
		if (callId.length == 0 || argumentIndex < 0)
			throw "reflaxe.ocaml [ocaml-call:invalid-plan]: cannot identify a call argument slot without a call identity and non-negative index";
		return "call-argument-slot:" + Sha256.encode(callId + "|" + argumentIndex).substr(0, 24);
	}

	/** Returns the stable plan-local carrier slot for a computed callee value. */
	public static function calleeSlotId(callId:String):String {
		if (callId.length == 0)
			throw "reflaxe.ocaml [ocaml-call:invalid-plan]: cannot identify a function-value slot without a call identity";
		return "call-callee-slot:" + Sha256.encode(callId).substr(0, 24);
	}

	/** Returns the stable plan-local carrier slot for one instance receiver. */
	public static function receiverSlotId(callId:String):String {
		if (callId.length == 0)
			throw "reflaxe.ocaml [ocaml-call:invalid-plan]: cannot identify an instance receiver slot without a call identity";
		return "call-receiver-slot:" + Sha256.encode(callId).substr(0, 24);
	}

	/** Builds the complete closed schedule for one admitted typed call. */
	public static function evaluationSchedule(callId:String, argumentCount:Int, ?omittedArgumentIndices:Array<Int>, materializeCallee:Bool = false,
			materializeReceiver:Bool = false):Array<OcamlCallEvaluationStep> {
		if (argumentCount < 0)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: cannot schedule unsupported typed-call arity $argumentCount';
		if (materializeCallee && materializeReceiver)
			throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "$callId" cannot materialize both a function value and an instance receiver';
		final omitted = omittedArgumentIndices ?? [];
		final omittedByIndex:Map<Int, Bool> = [];
		for (index in omitted) {
			if (index < 0 || index >= argumentCount || omittedByIndex.exists(index))
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: call "$callId" has an invalid omitted argument index $index';
			omittedByIndex.set(index, true);
		}
		final schedule:Array<OcamlCallEvaluationStep> = [];
		if (materializeCallee) {
			schedule.push({
				kind: OcamlCallEvaluationStepKind.MaterializeCallee,
				argumentIndex: null,
				sourceArgumentIndex: null,
				slotId: calleeSlotId(callId)
			});
		}
		if (materializeReceiver) {
			schedule.push({
				kind: OcamlCallEvaluationStepKind.MaterializeReceiver,
				argumentIndex: null,
				sourceArgumentIndex: null,
				slotId: receiverSlotId(callId)
			});
		}
		var sourceArgumentIndex = 0;
		for (index in 0...argumentCount) {
			final isOmitted = omittedByIndex.exists(index);
			schedule.push({
				kind: isOmitted ? OcamlCallEvaluationStepKind.MaterializeOmittedArgument : OcamlCallEvaluationStepKind.MaterializeArgument,
				argumentIndex: index,
				sourceArgumentIndex: isOmitted ? null : sourceArgumentIndex++,
				slotId: argumentSlotId(callId, index)
			});
		}
		schedule.push({
			kind: OcamlCallEvaluationStepKind.InvokeCallee,
			argumentIndex: null,
			sourceArgumentIndex: null,
			slotId: null
		});
		return schedule;
	}

	static function copySource(source:OcamlLoweredSourceSpan):OcamlLoweredSourceSpan {
		return {file: source.file, min: source.min, max: source.max};
	}
}

/** One Haxe parameter admitted by the common represented-call signature matrix. */
private typedef OcamlAdmittedCallSignatureArgument = {
	final type:Type;
	final semanticTypeId:String;
	final optional:Bool;
}

/**
	The target-neutral callable shape selected before an occurrence is planned.

	The canonical ID contains semantic parameter/result facts only. Whether the
	function value came from a local or another call belongs to the occurrence
	identity because it changes evaluation, not the callable signature.
**/
private typedef OcamlAdmittedCallSignature = {
	final id:String;
	final arguments:Array<OcamlAdmittedCallSignatureArgument>;
	final resultKind:OcamlCallResultKind;
	final resultType:Null<Type>;
	final resultSemanticTypeId:Null<String>;
}

/** Distinguishes a reusable negative preliminary result from an unobserved call. */
private typedef OcamlPreliminaryCallReuse = {
	final decision:Null<OcamlCallDecision>;
}

/**
	Selects the first closed typed-call kinds from final Haxe expressions.

	Ordinary methods use a program-wide callable boundary. A direct generic
	identity function instead stays OCaml-polymorphic and records one concrete
	carrier at each call. Local and call-produced function values use the same
	closed representation matrix. Every other computed-call shape remains on the
	older syntax path until a later slice gives it an equally complete identity,
	conversion plan, evaluation schedule, and fail-closed validator.
**/
class OcamlCallPlanner {
	final representations:OcamlRepresentationRegistry;
	final binding:OcamlFunctionPlanBinding;
	final localRepresentations:Null<OcamlLocalRepresentationPlan>;
	final localIdentities:Null<LexicalLocalIdentityPlan>;
	final provesFunctionValueResult:Null<(TypedExpr, String) -> Bool>;
	final callableDeclaration:Null<String->Null<OcamlCallableDeclarationPlan>>;
	final preliminaryDecisionsByExpression:ObjectMap<TypedExpr, OcamlCallDecision> = new ObjectMap();
	final observedPreliminaryExpressions:ObjectMap<TypedExpr, Bool> = new ObjectMap();
	#if reflaxe_lifecycle_test
	var preliminaryDecisionEvaluationCount = 0;
	#end

	public function new(representations:OcamlRepresentationRegistry, binding:OcamlFunctionPlanBinding, ?localRepresentations:OcamlLocalRepresentationPlan,
			?localIdentities:LexicalLocalIdentityPlan, ?provesFunctionValueResult:(TypedExpr, String) -> Bool,
			?callableDeclaration:String->Null<OcamlCallableDeclarationPlan>) {
		this.representations = representations;
		this.binding = binding;
		this.localRepresentations = localRepresentations;
		this.localIdentities = localIdentities;
		this.provesFunctionValueResult = provesFunctionValueResult;
		this.callableDeclaration = callableDeclaration;
	}

	/**
		Checks one local-representation dependency without scanning the function.

		Local representation planning asks about only the calls that can feed its
		closed nullable-Bool or exact-String carrier families. The final call plan
		still visits and seals every admitted call after local representations exist.
	**/
	public function preliminaryPreservesNullableBoolArgument(expression:TypedExpr, argumentIndex:Int):Bool {
		return OcamlCallPlan.decisionPreservesNullableBoolArgument(preliminaryDecisionFor(expression), argumentIndex);
	}

	/** Checks one requested call for an exact `Null<Bool>` result without a whole-body scan. */
	public function preliminaryProducesNullableBool(expression:TypedExpr):Bool {
		return OcamlCallPlan.decisionProducesNullableBool(preliminaryDecisionFor(expression));
	}

	/** Checks one requested call for an exact core String result without a whole-body scan. */
	public function preliminaryProducesExactString(expression:TypedExpr):Bool {
		return OcamlCallPlan.decisionProducesExactString(preliminaryDecisionFor(expression));
	}

	/** Returns the native enum semantic identity produced by one sealed call. */
	public function preliminaryProducesNativeEnum(expression:TypedExpr):Null<String> {
		final decision = preliminaryDecisionFor(expression);
		final result = decision == null ? null : decision.result;
		if (result == null || result.conversion != OcamlCallCarrierConversion.Identity)
			return null;
		final representation = representations.nativeEnumValue(result.outputSemanticTypeId);
		return representation != null
			&& representation.id == result.outputRepresentationId
			&& representation.carrierTypeId == result.outputCarrierTypeId ? representation.semanticTypeId : null;
	}

	function preliminaryDecisionFor(expression:TypedExpr):Null<OcamlCallDecision> {
		if (observedPreliminaryExpressions.exists(expression))
			return preliminaryDecisionsByExpression.get(expression);
		observedPreliminaryExpressions.set(expression, true);
		#if reflaxe_lifecycle_test
		preliminaryDecisionEvaluationCount += 1;
		#end
		final decision = decisionFor(expression);
		if (decision != null)
			preliminaryDecisionsByExpression.set(expression, decision);
		return decision;
	}

	#if reflaxe_lifecycle_test
	/** Returns how many distinct call expressions an on-demand fixture evaluated. */
	public function getPreliminaryDecisionEvaluationCount():Int {
		return preliminaryDecisionEvaluationCount;
	}
	#end

	/** Selects the callable boundary exported by this function, if admitted. */
	public function boundaryFor(data:ClassFuncData):Null<OcamlCallableBoundaryPlan> {
		final declaration = publishedMethodDeclaration(data.classType, data.field, data.isStatic);
		if (declaration == null)
			return null;
		var result = OcamlCallPlan.copyOptionalValue(declaration.result);
		var resultReason = "";
		final callbackReturns = result != null
			&& result.callableView != null ? OcamlCallableReturnPlanner.plan(data, declaration, binding, expression -> decisionFor(expression),
				callableDeclaration, callbackExpressions().source) : null;
		if (callbackReturns == null && data.expr != null && declaration.resultKind == OcamlCallResultKind.Value) {
			if (result == null)
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: callable "${declaration.calleeId}" has a value result kind without a value crossing';
			var resultExpression = straightLineResultExpression(data.expr);
			final returnExpressions = functionReturnExpressions(data.expr);
			var directionalReturnCount = 0;
			for (returnExpression in returnExpressions) {
				final returnValue = definitionResultValue(returnExpression, declaration.result, representations);
				if (returnValue == null) {
					throw 'reflaxe.ocaml [ocaml-call:unsupported-definition-result]: callable "${declaration.calleeId}" returns a value outside the sealed ${declaration.result.outputSemanticTypeId} result-conversion matrix';
				}
				if (returnValue.conversion != OcamlCallCarrierConversion.Identity)
					directionalReturnCount += 1;
			}
			if (directionalReturnCount > 0 && (resultExpression == null || returnExpressions.length != 1)) {
				final directResult = directRootResultExpression(data.expr);
				if (!supportsDirectionalResultControl(data.expr, directResult, returnExpressions, declaration.result, representations)) {
					throw 'reflaxe.ocaml [ocaml-call:result-control-unsealed]: callable "${declaration.calleeId}" requires $directionalReturnCount result conversion${directionalReturnCount == 1 ? "" : "s"} across early or nested return control; haxe_ocaml-w32h3 must seal those transfers before OCaml syntax';
				}
				resultExpression = directResult;
				if (directResult == null) {
					resultReason = ' Every path in its final typed body exits through sealed return control, so the declared ${result.outputSemanticTypeId} carrier remains the only callable result boundary.';
				}
			}
			if (resultExpression != null) {
				final plannedResult = definitionResultValue(resultExpression, declaration.result, representations);
				if (plannedResult == null)
					return null;
				result = plannedResult;
				resultReason = ' Its final straight-line ${result.inputSemanticTypeId} body value crosses into the exported ${result.outputSemanticTypeId} carrier via ${result.conversion}.';
			}
		}
		return definitionBoundary(declaration, result, resultReason, callbackReturns);
	}

	/**
		Exposes declared parameter/result layouts while local storage is planned.
		This provisional boundary must never be registered or emitted. boundaryFor
		joins the final return occurrences after local representations exist.
	**/
	public function declarationBoundaryFor(data:ClassFuncData):Null<OcamlCallableBoundaryPlan> {
		final declaration = publishedMethodDeclaration(data.classType, data.field, data.isStatic);
		return declaration == null ? null : definitionBoundary(declaration, OcamlCallPlan.copyOptionalValue(declaration.result), "", null);
	}

	function definitionBoundary(declaration:OcamlCallableDeclarationPlan, result:Null<OcamlCallValuePlan>, resultReason:String,
			callbackReturns:Null<Array<OcamlCallableReturnContract.OcamlCallableReturnDecision>>):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:" + Sha256.encode(declaration.calleeId).substr(0, 24),
			calleeId: declaration.calleeId,
			sourceModuleId: declaration.sourceModuleId,
			sourceTypeName: declaration.sourceTypeName,
			sourceFieldName: declaration.sourceFieldName,
			kind: declaration.kind,
			receiver: OcamlCallPlan.copyOptionalValue(declaration.receiver),
			arguments: declaration.arguments.map(OcamlCallPlan.copyValue),
			resultKind: declaration.resultKind,
			result: result,
			profileEligibility: declaration.profileEligibility.copy(),
			reason: declaration.reason + resultReason,
			proofId: declaration.proofId,
			proofClaim: declaration.proofClaim,
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision,
			callbackReturnCount: callbackReturns == null ? null : callbackReturns.length,
			callbackReturns: callbackReturns
		};
	}

	/**
		Selects the independently typed boundary for one represented function literal.

		The function literal already has a stable lexical occurrence owned by its
		enclosing root function. Its result must use a carrier already owned by the
		existing first-class function-value matrix: exact Bool/Int/String, nullable
		Int/Bool, Dynamic, or one program-owned monomorphic class record. Dynamic
		already has one closed `Obj.t` carrier. A nominal result is admitted only when
		the representation registry supplies its exact record and layout proof; generic,
		inherited, interface, extern, and otherwise unrepresented classes remain
		deferred. Zero-argument literals use the same represented result proof with an
		empty argument list.
	**/
	public function boundaryForNestedRepresentedResult(tfunc:haxe.macro.Type.TFunc):Null<OcamlCallableBoundaryPlan> {
		final functionType:Type = switch (TypeTools.follow(tfunc.t)) {
			case TFun(_, _): tfunc.t;
			case _:
				TFun([
					for (argument in tfunc.args)
						{name: argument.v.name, opt: argument.value != null, t: argument.v.t}
				], tfunc.t);
		};
		final signature = selectAdmittedSignature(functionType, null, representations);
		if (signature == null || signature.resultKind != OcamlCallResultKind.Value)
			return null;
		final argumentRepresentations:Array<OcamlRepresentationDecision> = [];
		for (argument in signature.arguments) {
			final representation = representationForSemanticType(argument.semanticTypeId, representations);
			if (representation == null)
				return null;
			argumentRepresentations.push(representation);
		}
		final resultRepresentation = signature.resultType == null ? null : representationFor(signature.resultType, representations);
		if (resultRepresentation == null)
			return null;
		switch (resultRepresentation.semanticTypeId) {
			case "Int", "Bool", "String", "Null<Int>", "Null<Bool>", "Dynamic":
			case _:
				if (representations.monomorphicClassValue(resultRepresentation.semanticTypeId) == null)
					return null;
		}
		final proof = functionValueProof(signature);
		return {
			id: "nested-callable-boundary:" + Sha256.encode(binding.functionId).substr(0, 24),
			calleeId: binding.functionId,
			sourceModuleId: "",
			sourceTypeName: "",
			sourceFieldName: "",
			kind: OcamlCallKind.TypedFunctionValue,
			receiver: null,
			arguments: [
				for (index in 0...argumentRepresentations.length)
					identityValue(index, argumentRepresentations[index], signature.arguments[index].optional)
			],
			resultKind: OcamlCallResultKind.Value,
			result: identityValue(-1, resultRepresentation),
			profileEligibility: ["metal", "portable"],
			reason: 'The final typed function literal has a parent-scoped lexical identity, represented parameters, and one existing ${resultRepresentation.semanticTypeId} result carrier. Its nested return plan and generated closure consume this same boundary.',
			proofId: proof.id,
			proofClaim: proof.claim,
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision
		};
	}

	/**
		Selects the generated instance-producing boundary owned by one constructor body.

		The Haxe `new` function itself remains effect-only. This separate boundary
		describes the target `create` operation that allocates the sealed class
		layout, executes that exact body, and then returns the allocated instance.
	**/
	public function constructionBoundaryFor(data:ClassFuncData):Null<OcamlCallableBoundaryPlan> {
		if (data.field.name != "new" || data.isStatic)
			return null;
		final declaration = publishedConstructorDeclaration(data.classType, data.field);
		if (declaration == null)
			return null;
		return {
			id: "construction-boundary:" + Sha256.encode(declaration.calleeId).substr(0, 24),
			calleeId: declaration.calleeId,
			sourceModuleId: declaration.sourceModuleId,
			sourceTypeName: declaration.sourceTypeName,
			sourceFieldName: declaration.sourceFieldName,
			kind: declaration.kind,
			receiver: null,
			arguments: declaration.arguments.map(OcamlCallPlan.copyValue),
			resultKind: declaration.resultKind,
			result: OcamlCallPlan.copyOptionalValue(declaration.result),
			profileEligibility: declaration.profileEligibility.copy(),
			reason: declaration.reason +
			" This revision-bound definition proves which final Haxe constructor body the generated create operation executes before returning its allocation.",
			proofId: declaration.proofId,
			proofClaim: declaration.proofClaim,
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision
		};
	}

	/** Collects value-return expressions owned by this function, excluding nested callables. */
	static function functionReturnExpressions(body:TypedExpr):Array<TypedExpr> {
		final expressions:Array<TypedExpr> = [];
		function visit(expression:TypedExpr):Void {
			switch (expression.expr) {
				case TReturn(value):
					if (value != null)
						expressions.push(value);
				case TFunction(_):
					// A nested function owns its own callable result.
				case _:
					TypedExprTools.iter(expression, visit);
			}
		}
		visit(body);
		return expressions;
	}

	/**
		Finds one result expression whose conversion does not require control flow.

		A root return, or the final return in an otherwise straight-line root block,
		can be converted around the complete generated body. Any earlier or nested
		return remains for the explicit control-effects model.
	**/
	static function straightLineResultExpression(body:TypedExpr):Null<TypedExpr> {
		return switch (body.expr) {
			case TMeta(_, child):
				straightLineResultExpression(child);
			case TReturn(value):
				value;
			case TBlock(expressions) if (expressions.length > 0):
				var hasEarlierReturn = false;
				for (index in 0...expressions.length - 1) {
					if (containsReturn(expressions[index])) {
						hasEarlierReturn = true;
						break;
					}
				}
				hasEarlierReturn ? null : directReturnValue(expressions[expressions.length - 1]);
			case _:
				null;
		};
	}

	/**
		Returns the direct root result even when an earlier nested return exists.

		This is not independently safe to lower. It is exposed only to the
		exact-nullable result-control check below, which requires every earlier
		return to preserve the already selected nullable carrier.
	**/
	static function directRootResultExpression(body:TypedExpr):Null<TypedExpr> {
		return switch (body.expr) {
			case TMeta(_, child):
				directRootResultExpression(child);
			case TReturn(value):
				value;
			case TBlock(expressions) if (expressions.length > 0):
				directReturnValue(expressions[expressions.length - 1]);
			case _:
				null;
		};
	}

	/** Unwraps metadata around one direct return without searching nested control flow. */
	static function directReturnValue(expression:TypedExpr):Null<TypedExpr> {
		return switch (expression.expr) {
			case TMeta(_, child): directReturnValue(child);
			case TReturn(value): value;
			case _: null;
		};
	}

	/** Reports whether this expression contains return control owned by this function. */
	static function containsReturn(expression:TypedExpr):Bool {
		return switch (expression.expr) {
			case TReturn(_):
				true;
			case TFunction(_):
				false;
			case _:
				var found = false;
				TypedExprTools.iter(expression, child -> {
					if (!found && containsReturn(child))
						found = true;
				});
				found;
		};
	}

	/**
		Haxe can leave an inferred local or its unchecked return cast unbound.
		A null check can also wrap that unbound type in core Null. The declared
		Obj.t result constrains these local reads directly in OCaml. A resolved
		primitive still needs its own conversion, even inside a nullable type.
	**/
	static function isUnresolvedNullableMonomorph(type:Type):Bool {
		return switch (type) {
			case TAbstract(wrapper, [inner]) if (isUnresolvedMonomorph(inner)): final decl = wrapper.get(); decl.pack.length == 0 && decl.name == "Null";
			case _:
				false;
		};
	}

	static function isErasedLocalResult(expression:TypedExpr):Bool {
		return switch [expression.expr, expression.t] {
			case [TCast({expr: TLocal(local)}, null), TMono(ref)] if (ref.get() == null): isUnresolvedMonomorph(local.t) || isUnresolvedNullableMonomorph(local.t) || OcamlRepresentationRegistry.isExactDynamic(local.t);
			case [TLocal(local), TMono(ref)]: ref.get() == null && (isUnresolvedMonomorph(local.t) || isUnresolvedNullableMonomorph(local.t));
			case [TLocal(local), _] if (isUnresolvedNullableMonomorph(expression.t)): isUnresolvedMonomorph(local.t) || isUnresolvedNullableMonomorph(local.t);
			case _:
				false;
		};
	}

	/** Selects the closed body-value to callable-carrier crossing, or rejects the pair. */
	static function definitionResultValue(expression:TypedExpr, boundaryValue:OcamlCallValuePlan,
			representations:OcamlRepresentationRegistry):Null<OcamlCallValuePlan> {
		final input = if (boundaryValue.outputSemanticTypeId == "Dynamic"
			&& (OcamlRepresentationRegistry.isExactNullDynamic(expression.t) || isErasedLocalResult(expression))) {
			representations.selectExactDynamic(OcamlRepresentationDomain.InternalValue);
		} else {
			representationFor(expression.t, representations);
		}
		final output = representationForSemanticType(boundaryValue.outputSemanticTypeId, representations);
		if (input == null || output == null)
			return null;
		final conversion = OcamlValueConversion.between(OcamlValueConversion.carrierOfRepresentation(input),
			OcamlValueConversion.carrierOfRepresentation(output));
		if (conversion == null)
			return null;
		if (input.semanticTypeId == output.semanticTypeId && conversion == SameCarrier)
			return identityValue(-1, output);
		return switch (conversion) {
			case BoxNullable if (input.semanticTypeId == "Int" && output.semanticTypeId == "Null<Int>"):
				crossingValue(-1, input, output, OcamlCallCarrierConversion.BoxExactIntToNullableInt);
			case UnboxNullablePrimitive(IntCarrier) if (input.semanticTypeId == "Null<Int>" && output.semanticTypeId == "Int"):
				crossingValue(-1, input, output, OcamlCallCarrierConversion.UnboxNullableInt);
			case BoxNullable if (input.semanticTypeId == "Bool" && output.semanticTypeId == "Null<Bool>"):
				crossingValue(-1, input, output, OcamlCallCarrierConversion.BoxExactBoolToNullableBool);
			case UnboxNullablePrimitive(BoolCarrier) if (input.semanticTypeId == "Null<Bool>" && output.semanticTypeId == "Bool"):
				crossingValue(-1, input, output, OcamlCallCarrierConversion.UnboxNullableBool);
			case _:
				null;
		}
	}

	/**
		Admits directional result conversions only when control owns every
		non-direct crossing.

		Nullable output retains the existing box-or-preserve family. Exact `Int`
		or `Bool` output admits one nullable direct result unboxed to its Haxe
		default value while every earlier return already produces the exact
		primitive. A `Null<Int>` body with no direct result is also admitted when
		the conservative control-flow facts prove that every path returns and
		every return uses the existing identity-or-box matrix. The control plan
		must still seal every occurrence; this check only keeps the callable
		boundary available for that independent owner.
	**/
	static function supportsDirectionalResultControl(body:TypedExpr, directResult:Null<TypedExpr>, returnExpressions:Array<TypedExpr>,
			boundaryValue:OcamlCallValuePlan, representations:OcamlRepresentationRegistry):Bool {
		if (directResult == null) {
			if (!OcamlControlFlowFacts.definitelyReturns(body)
				|| boundaryValue.outputSemanticTypeId != "Null<Int>"
				|| boundaryValue.outputCarrierTypeId != "Obj.t"
				|| returnExpressions.length == 0) {
				return false;
			}
			for (returnExpression in returnExpressions) {
				final crossing = definitionResultValue(returnExpression, boundaryValue, representations);
				if (crossing == null
					|| (crossing.conversion != OcamlCallCarrierConversion.Identity
						&& crossing.conversion != OcamlCallCarrierConversion.BoxExactIntToNullableInt)) {
					return false;
				}
			}
			return true;
		}
		final directCrossing = definitionResultValue(directResult, boundaryValue, representations);
		if (directCrossing == null)
			return false;
		final nullableOutput = boundaryValue.outputCarrierTypeId == "Obj.t"
			&& (boundaryValue.outputSemanticTypeId == "Null<Int>" || boundaryValue.outputSemanticTypeId == "Null<Bool>");
		final unboxedIntOutput = boundaryValue.outputSemanticTypeId == "Int"
			&& boundaryValue.outputCarrierTypeId == "int"
			&& directCrossing.conversion == OcamlCallCarrierConversion.UnboxNullableInt;
		final unboxedBoolOutput = boundaryValue.outputSemanticTypeId == "Bool"
			&& boundaryValue.outputCarrierTypeId == "bool"
			&& directCrossing.conversion == OcamlCallCarrierConversion.UnboxNullableBool;
		final unboxedPrimitiveOutput = unboxedIntOutput || unboxedBoolOutput;
		if (!nullableOutput && !unboxedPrimitiveOutput)
			return false;
		final nullableConversion = boundaryValue.outputSemanticTypeId == "Null<Int>" ? OcamlCallCarrierConversion.BoxExactIntToNullableInt : OcamlCallCarrierConversion.BoxExactBoolToNullableBool;
		final expectedDirectUnbox = unboxedIntOutput ? OcamlCallCarrierConversion.UnboxNullableInt : OcamlCallCarrierConversion.UnboxNullableBool;
		if (nullableOutput
			&& directCrossing.conversion != OcamlCallCarrierConversion.Identity
			&& directCrossing.conversion != nullableConversion) {
			return false;
		}
		var foundDirect = false;
		for (returnExpression in returnExpressions) {
			final crossing = definitionResultValue(returnExpression, boundaryValue, representations);
			if (crossing == null)
				return false;
			if (returnExpression == directResult) {
				foundDirect = true;
				if (unboxedPrimitiveOutput && crossing.conversion != expectedDirectUnbox)
					return false;
			} else if (unboxedPrimitiveOutput && crossing.conversion != OcamlCallCarrierConversion.Identity) {
				return false;
			}
			if (nullableOutput
				&& crossing.conversion != OcamlCallCarrierConversion.Identity
				&& crossing.conversion != nullableConversion) {
				return false;
			}
		}
		return foundDirect;
	}

	/**
		Plans every admitted call occurrence in one exact final function body.

		A preliminary planner may supply decisions it already evaluated for local
		representation questions. A negative decision is reused only when local
		planning cannot admit the call. Computed function calls must also be checked
		again after a positive probe: selecting callback storage changes the callee
		from a raw arrow to a view with its own invocation source evidence.

		Only calls and constructors can have decisions. Restrict preliminary-map
		lookups to those shapes: querying every non-call node in a large body can
		cost more than computing the calls. Child traversal still visits every
		expression, including calls inside blocks, arguments, and nested functions.
	**/
	public function plan(expression:TypedExpr, ?preliminary:OcamlCallPlanner):OcamlCallPlan {
		if (preliminary != null)
			requireReusablePreliminaryPlanner(preliminary);
		final decisions:Array<OcamlCallDecision> = [];
		function visit(current:TypedExpr):Void {
			switch (current.expr) {
				case TCall(_, _), TNew(_, _, _):
					final reuse = preliminary == null ? null : preliminary.reusablePreliminaryDecisionFor(current);
					final decision = reuse == null ? decisionFor(current) : reuse.decision;
					if (decision != null)
						decisions.push(decision);
				case _:
			}
			TypedExprTools.iter(current, visit);
		}
		visit(expression);
		return new OcamlCallPlan(decisions, localIdentities);
	}

	function requireReusablePreliminaryPlanner(preliminary:OcamlCallPlanner):Void {
		if (preliminary == this
			|| preliminary.representations != representations
			|| preliminary.localRepresentations != null
			|| preliminary.localIdentities != null
			|| preliminary.binding.functionId != binding.functionId
			|| preliminary.binding.programRevision != binding.programRevision
			|| preliminary.binding.bodyRevision != binding.bodyRevision
			|| preliminary.binding.pipelineRevision != binding.pipelineRevision) {
			throw "reflaxe.ocaml [ocaml-call:invalid-preliminary-reuse]: final call planning requires the matching local-free planner from the same function and representation request";
		}
	}

	function reusablePreliminaryDecisionFor(expression:TypedExpr):Null<OcamlPreliminaryCallReuse> {
		if (!observedPreliminaryExpressions.exists(expression))
			return null;
		final decision = preliminaryDecisionsByExpression.get(expression);
		if ((decision == null || decision.kind == OcamlCallKind.TypedFunctionValue) && mayBecomeAdmittedAfterLocalPlanning(expression))
			return null;
		return {decision: decision};
	}

	function mayBecomeAdmittedAfterLocalPlanning(expression:TypedExpr):Bool {
		return switch (expression.expr) {
			case TCall({expr: TField(_, FStatic(owner, field))}, _): final declaration = publishedMethodDeclaration(owner.get(), field.get(),
					true); declaration != null && Lambda.exists(declaration.arguments, argument -> argument.callableView != null);
			case TCall({expr: TField(receiver, FInstance(_, _, _))}, _):
				switch (unwrapTransparent(receiver).expr) {
					case TLocal(_): true;
					case _: false;
				}
			case TCall(callee, _):
				// Local planning can select a concrete carrier produced by a nested
				// function body. Reevaluate the enclosing call after that selection;
				// otherwise an earlier negative probe can hide a now-represented result.
				functionValueCalleeForm(callee) != null;
			case _: false;
		}
	}

	function decisionFor(expression:TypedExpr):Null<OcamlCallDecision> {
		final genericTarget = genericCallSelect(expression, representations);
		if (genericTarget != null)
			return genericCallDecision(expression, genericTarget, binding);
		return switch (expression.expr) {
			case TCall(callee, arguments) if (OcamlRepresentationRegistry.isExactDynamic(callee.t)):
				dynamicFunctionCallDecision(expression, callee, arguments);
			case TNew(classRef, parameters, arguments):
				final classType = classRef.get();
				final constructor = classType.constructor == null ? null : classType.constructor.get();
				final declaration = parameters.length == 0
					&& constructor != null ? publishedConstructorDeclaration(classType, constructor) : null;
				final plannedArguments = declaration == null ? null : callArgumentValues(arguments, declaration.arguments, representations);
				if (declaration == null
					|| plannedArguments == null
					|| !sameResultExpressionType(expression.t, declaration.resultKind, declaration.result, representations)) {
					null;
				} else {
					final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
					final id = "call:" + Sha256.encode([
						binding.functionId,
						binding.programRevision,
						binding.bodyRevision,
						binding.pipelineRevision,
						OcamlCallPlan.sourceKey(source),
						declaration.calleeId
					].join("|")).substr(0, 24);
					{
						id: id,
						source: source,
						calleeId: declaration.calleeId,
						sourceModuleId: declaration.sourceModuleId,
						sourceTypeName: declaration.sourceTypeName,
						sourceFieldName: declaration.sourceFieldName,
						kind: declaration.kind,
						receiver: null,
						arguments: plannedArguments,
						resultKind: declaration.resultKind,
						result: OcamlCallPlan.copyOptionalValue(declaration.result),
						evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, plannedArguments.length),
						profileEligibility: ["metal", "portable"],
						reason: constructorCallReason(plannedArguments, declaration.result),
						proofId: declaration.proofId,
						proofClaim: declaration.proofClaim,
						functionId: binding.functionId,
						programRevision: binding.programRevision,
						bodyRevision: binding.bodyRevision,
						pipelineRevision: binding.pipelineRevision
					};
				}
			case TCall({expr: TField(_, FStatic(classRef, fieldRef))}, arguments):
				final classType = classRef.get();
				final field = fieldRef.get();
				final genericIdentity = directStaticGenericIdentityDecision(expression, classType, field, arguments);
				if (genericIdentity != null)
					return genericIdentity;
				final declaration = publishedMethodDeclaration(classType, field, true);
				final plannedArguments = declaration == null ? null : callArgumentValues(arguments, declaration.arguments, representations,
					(argument, boundary,
							index) -> callbackExpressions().argument(callOccurrenceId(expression, declaration.calleeId), argument, boundary, index));
				final resultMaterialization = plannedArguments == null ? null : directStaticResultMaterialization(expression.t, declaration);
				if (declaration == null
					|| plannedArguments == null
					|| (!sameResultExpressionType(expression.t, declaration.resultKind, declaration.result, representations)
						&& resultMaterialization == null)) {
					null;
				} else {
					final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
					final id = "call:" + Sha256.encode([
						binding.functionId,
						binding.programRevision,
						binding.bodyRevision,
						binding.pipelineRevision,
						OcamlCallPlan.sourceKey(source),
						declaration.calleeId
					].join("|")).substr(0, 24);
					{
						id: id,
						source: source,
						calleeId: declaration.calleeId,
						sourceModuleId: declaration.sourceModuleId,
						sourceTypeName: declaration.sourceTypeName,
						sourceFieldName: declaration.sourceFieldName,
						kind: declaration.kind,
						receiver: null,
						arguments: plannedArguments,
						resultKind: declaration.resultKind,
						result: OcamlCallPlan.copyOptionalValue(declaration.result),
						resultMaterialization: resultMaterialization,
						evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, plannedArguments.length, omittedArgumentIndices(plannedArguments)),
						profileEligibility: ["metal", "portable"],
						reason: callReason(plannedArguments, declaration.resultKind, declaration.result),
						proofId: declaration.proofId,
						proofClaim: declaration.proofClaim,
						functionId: binding.functionId,
						programRevision: binding.programRevision,
						bodyRevision: binding.bodyRevision,
						pipelineRevision: binding.pipelineRevision
					};
				}
			case TCall({expr: TField(receiverExpression, FInstance(classRef, parameters, fieldRef))}, arguments):
				final classType = classRef.get();
				final field = fieldRef.get();
				final standardArrayTarget = OcamlStandardArrayCallContract.select(classType, parameters, field, receiverExpression, arguments, expression.t);
				if (standardArrayTarget != null)
					return standardArrayCallDecision(expression, classType, field, standardArrayTarget);
				if (OcamlStandardIMapCallContract.isIMapClass(classType))
					return null;
				final standardIMapTarget = OcamlStandardIMapCallContract.select(classType, parameters, field, receiverExpression, arguments, expression.t);
				if (standardIMapTarget != null)
					return standardIMapCallDecision(expression, classType, field, standardIMapTarget);
				final declaration = parameters.length == 0 ? publishedMethodDeclaration(classType, field, false) : null;
				final receiver = declaration == null ? null : instanceReceiverValue(receiverExpression, declaration);
				final plannedArguments = receiver == null ? null : callArgumentValues(arguments, declaration.arguments, representations);
				if (declaration == null
					|| receiver == null
					|| plannedArguments == null
					|| !sameResultExpressionType(expression.t, declaration.resultKind, declaration.result, representations)) {
					null;
				} else {
					final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
					final id = "call:" + Sha256.encode([
						binding.functionId,
						binding.programRevision,
						binding.bodyRevision,
						binding.pipelineRevision,
						OcamlCallPlan.sourceKey(source),
						declaration.calleeId
					].join("|")).substr(0, 24);
					{
						id: id,
						source: source,
						calleeId: declaration.calleeId,
						sourceModuleId: declaration.sourceModuleId,
						sourceTypeName: declaration.sourceTypeName,
						sourceFieldName: declaration.sourceFieldName,
						kind: declaration.kind,
						receiver: receiver,
						arguments: plannedArguments,
						resultKind: declaration.resultKind,
						result: OcamlCallPlan.copyOptionalValue(declaration.result),
						evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, plannedArguments.length, omittedArgumentIndices(plannedArguments), false,
							true),
						profileEligibility: ["metal", "portable"],
						reason: instanceCallReason(receiver, plannedArguments, declaration.resultKind, declaration.result),
						proofId: declaration.proofId,
						proofClaim: declaration.proofClaim,
						functionId: binding.functionId,
						programRevision: binding.programRevision,
						bodyRevision: binding.bodyRevision,
						pipelineRevision: binding.pipelineRevision
					};
				}
			case TCall({expr: TField(receiverExpression, FAnon(fieldRef))}, arguments):
				final field = fieldRef.get();
				final target = OcamlStructuralIteratorCallContract.select(receiverExpression, field, arguments, expression.t);
				target == null ? null : structuralIteratorCallDecision(expression, field, target);
			case TCall(callee, arguments):
				final callbackInvocation = callbackExpressions().invocation(callee);
				if (callbackInvocation != null)
					return callbackInvocationDecision(expression, callee, arguments, callbackInvocation);
				var signature = functionValueSignature(callee, arguments, expression.t, representations);
				if (signature != null
					&& requiresFunctionValueResultProducer(signature, representations)
					&& (signature.resultSemanticTypeId == null
						|| provesFunctionValueResult == null
						|| !provesFunctionValueResult(callee, signature.resultSemanticTypeId))) {
					signature = null;
				}
				final plannedArguments = signature == null ? null : functionValueArguments(signature, arguments, representations);
				final plannedResult = signature == null ? null : functionValueResult(signature, representations);
				if (signature == null
					|| plannedArguments == null
					|| (signature.resultKind == OcamlCallResultKind.Value && plannedResult == null)
					|| (signature.resultKind == OcamlCallResultKind.EffectOnlyVoid && plannedResult != null)) {
					null;
				} else {
					final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
					final selectedCalleeId = functionValueCalleeId(callee, binding, signature.id);
					final id = "call:" + Sha256.encode([
						binding.functionId,
						binding.programRevision,
						binding.bodyRevision,
						binding.pipelineRevision,
						OcamlCallPlan.sourceKey(source),
						selectedCalleeId
					].join("|")).substr(0, 24);
					final proof = functionValueProof(signature);
					{
						id: id,
						source: source,
						calleeId: selectedCalleeId,
						sourceModuleId: "",
						sourceTypeName: "",
						sourceFieldName: "",
						kind: OcamlCallKind.TypedFunctionValue,
						receiver: null,
						arguments: plannedArguments,
						resultKind: signature.resultKind,
						result: plannedResult,
						evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, plannedArguments.length, omittedArgumentIndices(plannedArguments), true),
						profileEligibility: ["metal", "portable"],
						reason: proof.reason,
						proofId: proof.id,
						proofClaim: proof.claim,
						functionId: binding.functionId,
						programRevision: binding.programRevision,
						bodyRevision: binding.bodyRevision,
						pipelineRevision: binding.pipelineRevision
					};
				}
			case _:
				null;
		}
	}

	/**
		Selects one call to a source-level identity function before syntax starts.

		The Haxe function must have the exact shape `static function <T>(value:T):T`
		and must return that parameter directly. OCaml can keep this definition
		polymorphic. Each call still records its concrete `Int`, `Bool`, or `String`
		carrier, so the syntax builder never guesses whether it must use `Obj.t`.
	**/
	function directStaticGenericIdentityDecision(expression:TypedExpr, classType:ClassType, field:ClassField,
			arguments:Array<TypedExpr>):Null<OcamlCallDecision> {
		if (!isDirectStaticGenericIdentity(classType, field))
			return null;
		if (arguments.length != 1)
			throw 'reflaxe.ocaml [ocaml-call:generic-identity-substitution]: ${calleeId(classType, field)} does not have one concrete call argument';
		final argumentRepresentation = directGenericIdentityRepresentation(arguments[0].t, representations);
		final resultRepresentation = directGenericIdentityRepresentation(expression.t, representations);
		if (argumentRepresentation == null
			|| resultRepresentation == null
			|| argumentRepresentation.semanticTypeId != resultRepresentation.semanticTypeId
			|| argumentRepresentation.carrierTypeId != resultRepresentation.carrierTypeId
			|| argumentRepresentation.id != resultRepresentation.id) {
			// Only exact Int/Bool/String identity calls enter the sealed DirectStaticGenericIdentity
			// plan; all other concrete carriers (Float, Null<T>, enums, classes, arrays, functions,
			// Dynamic, and mixed conversions) lower in OcamlBuilder through OcamlValueConversion
			// while keeping the OCaml definition polymorphic (`'a -> 'a`).
			return null;
		}
		final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
		final selectedCalleeId = calleeId(classType, field);
		final id = "call:" + Sha256.encode([
			binding.functionId,
			binding.programRevision,
			binding.bodyRevision,
			binding.pipelineRevision,
			OcamlCallPlan.sourceKey(source),
			selectedCalleeId,
			argumentRepresentation.id
		].join("|")).substr(0, 24);
		final argument = identityValue(0, argumentRepresentation);
		final result = identityValue(-1, resultRepresentation);
		return {
			id: id,
			source: source,
			calleeId: selectedCalleeId,
			sourceModuleId: classType.module,
			sourceTypeName: classType.name,
			sourceFieldName: field.name,
			kind: OcamlCallKind.DirectStaticGenericIdentity,
			receiver: null,
			arguments: [argument],
			resultKind: OcamlCallResultKind.Value,
			result: result,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, 1),
			profileEligibility: ["metal", "portable"],
			reason: 'The final Haxe declaration returns its only generic parameter directly. This call preserves the concrete ${argumentRepresentation.semanticTypeId} value in its ${argumentRepresentation.carrierTypeId} carrier.',
			proofId: OcamlCallPlan.DIRECT_STATIC_GENERIC_IDENTITY_PROOF_ID,
			proofClaim: "The final typed declaration is exactly one static generic identity function. The call argument and result select the same concrete representation, so OCaml type inference preserves that carrier without Obj boxing.",
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision
		};
	}

	/** Returns whether a final Haxe declaration is the exact generic identity slice. */
	public static function isDirectStaticGenericIdentity(classType:ClassType, field:ClassField):Bool {
		if (!ordinaryOwner(classType) || field.name == "new" || field.isExtern || classType.params.length > 0 || field.params.length != 1
			|| field.overloads.get().length > 0 || !ordinaryMethod(field)) {
			return false;
		}
		final parameterType = field.params[0].t;
		final signatureMatches = switch (field.type) {
			case TFun(arguments, result):
				arguments.length == 1
				&& !arguments[0].opt
				&& sameTypeParameter(arguments[0].t, parameterType)
				&& sameTypeParameter(result, parameterType);
			case _:
				false;
		};
		if (!signatureMatches)
			return false;
		final definition = field.expr();
		return switch (definition == null ? null : definition.expr) {
			case TFunction(fn): fn.args.length == 1 && directReturnedLocalId(fn.expr) == fn.args[0].v.id;
			case _:
				false;
		};
	}

	/** Returns whether a fresh typed call still matches its sealed identity carrier. */
	public static function matchesDirectStaticGenericIdentity(decision:OcamlCallDecision, classType:ClassType, field:ClassField, arguments:Array<TypedExpr>,
			resultType:Type):Bool {
		if (!isDirectStaticGenericIdentity(classType, field)
			|| arguments.length != 1
			|| decision.arguments.length != 1
			|| decision.result == null
			|| calleeId(classType, field) != decision.calleeId) {
			return false;
		}
		final argumentSemanticType = directGenericIdentitySemanticType(arguments[0].t);
		final resultSemanticType = directGenericIdentitySemanticType(resultType);
		return argumentSemanticType != null
			&& argumentSemanticType == resultSemanticType
			&& decision.arguments[0].inputSemanticTypeId == argumentSemanticType
			&& decision.arguments[0].outputSemanticTypeId == argumentSemanticType
			&& decision.result.inputSemanticTypeId == resultSemanticType
			&& decision.result.outputSemanticTypeId == resultSemanticType;
	}

	/** Returns whether syntax must find a sealed plan for this exact call family. */
	public static function isDirectStaticGenericIdentityCall(expression:TypedExpr):Bool {
		return switch (expression.expr) {
			case TCall({expr: TField(_, FStatic(classRef, fieldRef))}, _):
				isDirectStaticGenericIdentity(classRef.get(), fieldRef.get());
			case _:
				false;
		};
	}

	static function sameTypeParameter(left:Type, right:Type):Bool {
		final leftId = typeParameterId(left);
		return leftId != null && leftId == typeParameterId(right);
	}

	static function typeParameterId(type:Type):Null<String> {
		return switch (type) {
			case TInst(classRef, []):
				final classType = classRef.get();
				switch (classType.kind) {
					case KTypeParameter(_):
						classType.module + "|" + classType.pack.join(".") + "|" + classType.name;
					case _:
						null;
				}
			case _:
				null;
		};
	}

	static function directReturnedLocalId(expression:TypedExpr):Null<Int> {
		return switch (expression.expr) {
			case TMeta(_, child), TParenthesis(child), TCast(child, null):
				directReturnedLocalId(child);
			case TBlock([child]):
				directReturnedLocalId(child);
			case TReturn({expr: TLocal(local)}):
				local.id;
			case _:
				null;
		};
	}

	public static function directGenericIdentitySemanticType(type:Type):Null<String> {
		if (OcamlRepresentationRegistry.isExactInt(type))
			return "Int";
		if (OcamlRepresentationRegistry.isExactBool(type))
			return "Bool";
		return OcamlRepresentationRegistry.isExactString(type) ? "String" : null;
	}

	static function directGenericIdentityRepresentation(type:Type, representations:OcamlRepresentationRegistry):Null<OcamlRepresentationDecision> {
		final semanticType = directGenericIdentitySemanticType(type);
		return semanticType == null ? null : representationForSemanticType(semanticType, representations);
	}

	/** Builds the sealed occurrence for a call through a Haxe `Dynamic` value. */
	function dynamicFunctionCallDecision(expression:TypedExpr, callee:TypedExpr, arguments:Array<TypedExpr>):OcamlCallDecision {
		final target:OcamlDynamicFunctionCallTarget = {
			calleeSemanticTypeId: "Dynamic",
			calleeCarrierTypeId: "Obj.t",
			argumentSemanticTypeIds: arguments.map(argument -> stableTypeId(argument.t)),
			resultSemanticTypeId: isVoidType(expression.t) ? "Void" : stableTypeId(expression.t),
			resultKind: isVoidType(expression.t) ? OcamlCallResultKind.EffectOnlyVoid : OcamlCallResultKind.Value,
			proofId: OcamlCallPlan.DYNAMIC_FUNCTION_CALL_PROOF_ID,
			proofClaim: "The final typed callee is Haxe Dynamic. The target evaluates it once before every source argument, then invokes it through the shared reflection runtime."
		};
		OcamlCallPlan.requireDynamicFunctionTarget(target);
		final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
		final selectedCalleeId = dynamicFunctionCalleeId(callee, binding, target);
		final id = "call:" + Sha256.encode([
			binding.functionId,
			binding.programRevision,
			binding.bodyRevision,
			binding.pipelineRevision,
			OcamlCallPlan.sourceKey(source),
			selectedCalleeId,
			OcamlCallPlan.dynamicFunctionTargetFingerprint(target)
		].join("|")).substr(0, 24);
		return {
			id: id,
			source: source,
			calleeId: selectedCalleeId,
			sourceModuleId: "",
			sourceTypeName: "",
			sourceFieldName: "",
			kind: OcamlCallKind.DynamicFunctionValue,
			receiver: null,
			arguments: [],
			resultKind: target.resultKind,
			result: null,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, arguments.length, [], true),
			profileEligibility: ["metal", "portable"],
			reason: target.proofClaim,
			proofId: target.proofId,
			proofClaim: target.proofClaim,
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision,
			dynamicFunctionTarget: OcamlCallPlan.copyDynamicFunctionTarget(target)
		};
	}

	/** Returns whether fresh typed call data still matches one sealed Dynamic target. */
	public static function matchesDynamicFunctionTarget(target:OcamlDynamicFunctionCallTarget, callee:TypedExpr, arguments:Array<TypedExpr>,
			resultType:Type):Bool {
		return matchesDynamicFunctionInputs(target, callee, arguments)
			&& target.resultSemanticTypeId == (isVoidType(resultType) ? "Void" : stableTypeId(resultType))
			&& target.resultKind == (isVoidType(resultType) ? OcamlCallResultKind.EffectOnlyVoid : OcamlCallResultKind.Value);
	}

	/** Returns whether the callee and source arguments still match a sealed target. */
	public static function matchesDynamicFunctionInputs(target:OcamlDynamicFunctionCallTarget, callee:TypedExpr, arguments:Array<TypedExpr>):Bool {
		return OcamlRepresentationRegistry.isExactDynamic(callee.t)
			&& target.calleeSemanticTypeId == "Dynamic"
			&& target.calleeCarrierTypeId == "Obj.t"
			&& target.argumentSemanticTypeIds.join(",") == arguments.map(argument -> stableTypeId(argument.t)).join(",");
	}

	/** Returns the stable callee identity for one request-local Dynamic occurrence. */
	public static function dynamicFunctionCalleeId(callee:TypedExpr, binding:OcamlFunctionPlanBinding, target:OcamlDynamicFunctionCallTarget):String {
		return "dynamic-function:" + Sha256.encode([
			binding.functionId,
			binding.programRevision,
			binding.bodyRevision,
			binding.pipelineRevision,
			OcamlCallPlan.sourceKey(OcamlLoweredOrigin.sourceSpan(callee.pos)),
			OcamlCallPlan.dynamicFunctionTargetFingerprint(target)
		].join("|")).substr(0, 24);
	}

	/** Returns a deterministic plain-text identity for one final Haxe type. */
	static function stableTypeId(type:Type):String {
		return TypeTools.toString(type);
	}

	static function isVoidType(type:Type):Bool {
		return switch (TypeTools.follow(type)) {
			case TAbstract(abstractRef, _): final abstractType = abstractRef.get(); abstractType.pack.length == 0 && abstractType.name == "Void";
			case _:
				false;
		}
	}

	function standardArrayCallDecision(expression:TypedExpr, classType:ClassType, field:ClassField, target:OcamlStandardArrayCallTarget):OcamlCallDecision {
		OcamlStandardArrayCallContract.require(target);
		final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
		final selectedCalleeId = calleeId(classType, field);
		final id = "call:" + Sha256.encode([
			binding.functionId,
			binding.programRevision,
			binding.bodyRevision,
			binding.pipelineRevision,
			OcamlCallPlan.sourceKey(source),
			selectedCalleeId,
			OcamlStandardArrayCallContract.fingerprint(target)
		].join("|")).substr(0, 24);
		return {
			id: id,
			source: source,
			calleeId: selectedCalleeId,
			sourceModuleId: classType.module,
			sourceTypeName: classType.name,
			sourceFieldName: field.name,
			kind: OcamlCallKind.StandardArrayMethod,
			receiver: null,
			arguments: [],
			resultKind: OcamlCallPlan.standardArrayCallResultKind(target.resultKind),
			result: null,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, target.argumentSemanticTypeIds.length, [], false, true),
			profileEligibility: ["metal", "portable"],
			reason: 'The final typed Haxe expression calls standard ${target.receiverSemanticTypeId}.${field.name}. Its sealed target selects ${target.runtimeModule}.${target.runtimeFunction} before syntax while preserving receiver-first and source-order argument evaluation.',
			proofId: target.proofId,
			proofClaim: target.proofClaim,
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision,
			standardArrayTarget: OcamlStandardArrayCallContract.copy(target)
		};
	}

	function structuralIteratorCallDecision(expression:TypedExpr, field:ClassField, target:OcamlStructuralIteratorCallTarget):OcamlCallDecision {
		OcamlStructuralIteratorCallContract.require(target);
		final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
		final selectedCalleeId = 'haxe.Iterator|Iterator::${field.name}';
		final id = "call:" + Sha256.encode([
			binding.functionId,
			binding.programRevision,
			binding.bodyRevision,
			binding.pipelineRevision,
			OcamlCallPlan.sourceKey(source),
			selectedCalleeId,
			OcamlStructuralIteratorCallContract.fingerprint(target)
		].join("|")).substr(0, 24);
		return {
			id: id,
			source: source,
			calleeId: selectedCalleeId,
			sourceModuleId: "haxe.Iterator",
			sourceTypeName: "Iterator",
			sourceFieldName: field.name,
			kind: OcamlCallKind.StructuralIteratorMethod,
			receiver: null,
			arguments: [],
			resultKind: OcamlCallResultKind.Value,
			result: null,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, 0, [], false, true),
			profileEligibility: ["metal", "portable"],
			reason: 'The final typed Haxe expression calls structural Iterator.${field.name}. Its sealed target selects ${target.receiverCarrierTypeId} and ${target.runtimeModule}.${target.runtimeFunction} before syntax while preserving receiver-first evaluation.',
			proofId: target.proofId,
			proofClaim: target.proofClaim,
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision,
			structuralIteratorTarget: OcamlStructuralIteratorCallContract.copy(target)
		};
	}

	function standardIMapCallDecision(expression:TypedExpr, classType:ClassType, field:ClassField, target:OcamlStandardIMapCallTarget):OcamlCallDecision {
		OcamlStandardIMapCallContract.require(target);
		final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
		final selectedCalleeId = calleeId(classType, field);
		final id = "call:" + Sha256.encode([
			binding.functionId,
			binding.programRevision,
			binding.bodyRevision,
			binding.pipelineRevision,
			OcamlCallPlan.sourceKey(source),
			selectedCalleeId,
			OcamlStandardIMapCallContract.fingerprint(target)
		].join("|")).substr(0, 24);
		return {
			id: id,
			source: source,
			calleeId: selectedCalleeId,
			sourceModuleId: classType.module,
			sourceTypeName: classType.name,
			sourceFieldName: field.name,
			kind: OcamlCallKind.StandardIMapMethod,
			receiver: null,
			arguments: [],
			resultKind: target.resultSemanticTypeId == "Void" ? OcamlCallResultKind.EffectOnlyVoid : OcamlCallResultKind.Value,
			result: null,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, target.argumentSemanticTypeIds.length, [], false, true),
			profileEligibility: ["metal", "portable"],
			reason: 'The final typed Haxe expression calls standard ${target.receiverSemanticTypeId}.${field.name}. Its sealed target operation selects ${target.receiverCarrierId}, ${target.runtimeModule}.${target.runtimeFunction}, and ${target.resultForm} before syntax while preserving receiver-first and source-order argument evaluation.',
			proofId: target.proofId,
			proofClaim: target.proofClaim,
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision,
			standardIMapTarget: OcamlStandardIMapCallContract.copy(target)
		};
	}

	/**
		Returns whether one callee and argument list fit a builder-owned
		function-value family.

		Enum result carriers require request-local producer evidence, which this
		static builder guard cannot supply. Those calls are admitted only by the
		final planner and consumed through their sealed occurrence decisions.
	**/
	public static function isAdmittedFunctionValueCall(callee:TypedExpr, arguments:Array<TypedExpr>, resultType:Type,
			?representations:OcamlRepresentationRegistry):Bool {
		final signature = functionValueSignature(callee, arguments, resultType, representations);
		return signature != null && (representations == null || !requiresFunctionValueResultProducer(signature, representations));
	}

	/**
		Uses the catalog's exact declaration after checking the typed source agrees.

		A matching name alone cannot authorize argument or result representations.
		Production callers supply the request-local catalog; isolated planner tests
		can omit it when they exercise selection before catalog publication.
	**/
	function publishedDeclaration(candidate:Null<OcamlCallableDeclarationPlan>):Null<OcamlCallableDeclarationPlan> {
		if (candidate == null || callableDeclaration == null)
			return candidate;
		final published = callableDeclaration(candidate.calleeId);
		if (published == null)
			return null;
		OcamlCallPlan.requireCallableDeclarationPlan(published);
		if (!OcamlCallPlan.sameDeclaration(candidate, published))
			throw 'reflaxe.ocaml [ocaml-call:catalog-mismatch]: typed callable "${candidate.calleeId}" does not match its published declaration';
		return OcamlCallPlan.copyDeclaration(published);
	}

	/**
		Checks the callee against the ordinary function pipeline that publishes it.

		Nested functions and static initializers have different caller pipelines.
		Their call occurrences retain those revisions; the referenced declaration
		still belongs to the ordinary function pipeline, not the caller's pipeline.
	**/
	function publishedMethodDeclaration(owner:ClassType, field:ClassField, isStatic:Bool):Null<OcamlCallableDeclarationPlan> {
		final published = callableDeclaration == null ? null : callableDeclaration(calleeId(owner, field));
		if (published != null && published.proofId == OcamlCallableDeclarationCarrier.SIGNATURE_PROOF) {
			final shape = reflaxe.ocaml.lowered.OcamlGenericCallConversion.callableShape(field.type);
			if (!isStatic || shape == null)
				throw "reflaxe.ocaml [ocaml-call:catalog-mismatch]: callback declaration lost its static typed signature";
			return publishedDeclaration(OcamlCallableDeclarationCarrier.declaration(owner, field,
				{calleeId: published.calleeId, fieldName: field.name, signature: shape}, representations, binding.programRevision,
				OcamlFunctionPlanRegistry.PIPELINE_REVISION));
		}
		return publishedDeclaration(declarationFor(owner, field, isStatic, representations, binding.programRevision,
			OcamlFunctionPlanRegistry.PIPELINE_REVISION));
	}

	/** Constructors share the ordinary declaration pipeline, independently of their callers. */
	function publishedConstructorDeclaration(owner:ClassType, field:ClassField):Null<OcamlCallableDeclarationPlan> {
		return publishedDeclaration(constructorDeclarationFor(owner, field, representations, binding.programRevision,
			OcamlFunctionPlanRegistry.PIPELINE_REVISION));
	}

	/**
		Reports whether a function-value result needs proof from its exact producer.

		A registry entry identifies an enum carrier for the program. It does not prove
		that an arbitrary local or call-produced function returns that carrier. The
		final planner therefore admits these results only through its producer callback;
		the builder consumes a sealed occurrence and never repeats this global check.
	**/
	static function requiresFunctionValueResultProducer(signature:OcamlAdmittedCallSignature, representations:OcamlRepresentationRegistry):Bool {
		final semanticTypeId = signature.resultSemanticTypeId;
		return semanticTypeId != null
			&& (representations.nativeEnumValue(semanticTypeId) != null
				|| representations.nullableNativeEnumValue(semanticTypeId) != null);
	}

	/**
		Returns the canonical admitted signature for one computed function call.

		The ID depends only on semantic parameter/result types and optionality.
		Local versus call-produced form is deliberately excluded here and retained
		by `functionValueCalleeId`, so equivalent callback signatures compare equal
		while different source occurrences cannot collide.
	**/
	public static function functionValueSignatureId(callee:TypedExpr, arguments:Array<TypedExpr>, resultType:Type):Null<String> {
		final signature = functionValueSignature(callee, arguments, resultType);
		return signature == null ? null : signature.id;
	}

	/** Rebuilds the typed signature needed to authenticate one stored call decision. */
	public static function functionValueSignatureIdForDecision(callee:TypedExpr, arguments:Array<TypedExpr>, resultType:Type,
			result:Null<OcamlCallValuePlan>):Null<String> {
		final expectedNominalResult = result != null
			&& (OcamlCallPlan.isNominalInternalSide(result.outputSemanticTypeId, result.outputCarrierTypeId, result.outputRepresentationId)
				|| OcamlCallPlan.isNullableNativeEnumSide(result.outputSemanticTypeId, result.outputCarrierTypeId,
					result.outputRepresentationId)) ? result.outputSemanticTypeId : null;
		final signature = functionValueSignature(callee, arguments, resultType, null, expectedNominalResult);
		return signature == null ? null : signature.id;
	}

	static function functionValueSignature(callee:TypedExpr, arguments:Array<TypedExpr>, resultType:Type, ?representations:OcamlRepresentationRegistry,
			?expectedNominalResult:String):Null<OcamlAdmittedCallSignature> {
		final calleeForm = functionValueCalleeForm(callee);
		if (calleeForm == null)
			return null;
		final signature = selectAdmittedSignature(callee.t, calleeForm, representations, expectedNominalResult);
		if (signature == null || !functionValueArgumentsMatch(signature, arguments))
			return null;
		return switch (signature.resultKind) {
			case Value: final actualResult = admittedFunctionResultSemanticTypeId(resultType, calleeForm, representations,
					expectedNominalResult); signature.resultSemanticTypeId != null && actualResult == signature.resultSemanticTypeId ? signature : null;
			case EffectOnlyVoid:
				isExactVoid(resultType) ? signature : null;
			case _:
				null;
		}
	}

	static function functionValueCalleeForm(callee:TypedExpr):Null<String> {
		return switch (callee.expr) {
			case TLocal(_): "local";
			case TCall(_, _): "call-result";
			case _: null;
		}
	}

	static function functionValueArgumentsMatch(signature:OcamlAdmittedCallSignature, arguments:Array<TypedExpr>):Bool {
		final omittedTrailingOptional = arguments.length + 1 == signature.arguments.length
			&& signature.arguments.length > 0
			&& signature.arguments[signature.arguments.length - 1].optional;
		if (arguments.length != signature.arguments.length && !omittedTrailingOptional)
			return false;
		for (index in 0...arguments.length) {
			final expected = signature.arguments[index];
			final actualSemanticType = semanticTypeId(arguments[index].t);
			// The later call-value planner already owns concrete-to-Dynamic boxing.
			// Admit the same primitive matrix here, so computed functions cannot
			// bypass the sealed call before those conversions are selected.
			if (actualSemanticType == expected.semanticTypeId
				|| (actualSemanticType == "Int" && expected.semanticTypeId == "Null<Int>")
				|| (actualSemanticType == "Null<Int>" && expected.semanticTypeId == "Int")
				|| (actualSemanticType == "Bool" && expected.semanticTypeId == "Null<Bool>")
				|| ((actualSemanticType == "Bool" || actualSemanticType == "Int" || actualSemanticType == "String")
					&& expected.semanticTypeId == "Dynamic")
				|| (expected.optional
					&& (expected.semanticTypeId == "String" || expected.semanticTypeId == "Dynamic")
					&& OcamlCallPlan.isExplicitNullExpression(arguments[index]))) {
				continue;
			}
			return false;
		}
		return true;
	}

	/**
		Builds the stable identity for a computed function used at one call site.

		The sealed caller/body identity and producer occurrence distinguish each
		admitted use without depending on Haxe's process-local variable numbers,
		rendered target names, or object addresses.
	**/
	public static function functionValueCalleeId(callee:TypedExpr, binding:OcamlFunctionPlanBinding, signatureId:String):String {
		if (signatureId.length == 0)
			throw "reflaxe.ocaml [ocaml-call:invalid-plan]: cannot identify a function value without its canonical signature";
		final source = OcamlLoweredOrigin.sourceSpan(callee.pos);
		final form = switch (callee.expr) {
			case TLocal(_): "local-function-value";
			case TCall(_, _): "call-result";
			case _: throw "reflaxe.ocaml [ocaml-call:invalid-plan]: unsupported function-value callee shape reached identity construction";
		}
		return "function-value:" + Sha256.encode([
			binding.functionId,
			binding.programRevision,
			binding.bodyRevision,
			binding.pipelineRevision,
			form,
			OcamlCallPlan.sourceKey(source),
			signatureId
		].join("|")).substr(0, 32);
	}

	static function functionValueArguments(signature:OcamlAdmittedCallSignature, arguments:Array<TypedExpr>,
			representations:OcamlRepresentationRegistry):Null<Array<OcamlCallValuePlan>> {
		final boundaryValues:Array<OcamlCallValuePlan> = [];
		for (index in 0...signature.arguments.length) {
			final argument = signature.arguments[index];
			final representation = representationForSemanticType(argument.semanticTypeId, representations);
			if (representation == null)
				return null;
			boundaryValues.push(identityValue(index, representation, argument.optional));
		}
		return callArgumentValues(arguments, boundaryValues, representations);
	}

	static function functionValueResult(signature:OcamlAdmittedCallSignature, representations:OcamlRepresentationRegistry):Null<OcamlCallValuePlan> {
		if (signature.resultKind == OcamlCallResultKind.EffectOnlyVoid)
			return null;
		final semanticType = signature.resultSemanticTypeId;
		if (semanticType == null)
			return null;
		final representation = representationForSemanticType(semanticType, representations);
		return representation == null ? null : identityValue(-1, representation);
	}

	static function functionValueProof(signature:OcamlAdmittedCallSignature):{id:String, reason:String, claim:String} {
		final resultDescription = signature.resultKind == OcamlCallResultKind.EffectOnlyVoid ? "effect-only Void" : signature.resultSemanticTypeId;
		return {
			id: OcamlCallPlan.FUNCTION_VALUE_SIGNATURE_PROOF_ID_PREFIX + signature.id,
			reason: 'The typed Haxe expression invokes one local or call-produced function value with canonical signature ${signature.id}. The sealed schedule binds the callee first, materializes each supplied or omitted argument in parameter order, invokes the function once, and preserves its $resultDescription result contract.',
			claim: "The followed Haxe function type selects every parameter and result from the closed internal representation matrix. Every call occurrence must materialize its computed callee before arguments, distinguish supplied and omitted values before syntax, and apply only the recorded carrier conversions."
		};
	}

	/** Resolve callback source values through the same final local and declaration owners. */
	function callbackExpressions():OcamlCallableExpressionPlanner {
		return new OcamlCallableExpressionPlanner(representations, binding, localRepresentations, localIdentities,
			(owner, field) -> publishedMethodDeclaration(owner, field, true), expression -> decisionFor(expression));
	}

	function callOccurrenceId(expression:TypedExpr, calleeId:String):String {
		return "call:" + Sha256.encode([
			binding.functionId,
			binding.programRevision,
			binding.bodyRevision,
			binding.pipelineRevision,
			OcamlCallPlan.sourceKey(OcamlLoweredOrigin.sourceSpan(expression.pos)),
			calleeId
		].join("|")).substr(0, 24);
	}

	/** A selected higher-order view invokes its recursive parameter/result convention. */
	function callbackInvocationDecision(expression:TypedExpr, callee:TypedExpr, arguments:Array<TypedExpr>,
			invocation:OcamlCallableInvocationContract.OcamlCallableInvocationPlan):Null<OcamlCallDecision> {
		final layout = invocation.layout;
		final signature = switch (layout.shape) {
			case FunctionValue(parameters, result): {parameters: parameters, result: result};
			case _: throw "reflaxe.ocaml [callback-call:missing-signature]: view invocation is not callable";
		};
		if (signature.parameters.length != arguments.length)
			return null;
		final calleeId = OcamlCallableInvocationContract.calleeId(invocation, binding);
		final id = callOccurrenceId(expression, calleeId);
		final parameters = [
			for (index in 0...signature.parameters.length)
				OcamlCallableDeclarationCarrier.value(index, signature.parameters[index], representations)
		];
		final planned = callArgumentValues(arguments, parameters, representations,
			(argument, boundary, index) -> callbackExpressions().argument(id, argument, boundary, index));
		if (planned == null)
			return null;
		final result = signature.result == EffectOnly ? null : OcamlCallableDeclarationCarrier.value(-1, signature.result, representations);
		final kind:OcamlCallResultKind = result == null ? EffectOnlyVoid : Value;
		if (!sameResultExpressionType(expression.t, kind, result, representations))
			return null;
		return {
			id: id,
			source: OcamlLoweredOrigin.sourceSpan(expression.pos),
			calleeId: calleeId,
			sourceModuleId: "",
			sourceTypeName: "",
			sourceFieldName: "",
			kind: TypedFunctionValue,
			receiver: null,
			arguments: planned,
			resultKind: kind,
			result: result,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, arguments.length, [], true),
			profileEligibility: ["metal", "portable"],
			reason: "The selected callback view owns a recursive invocation signature. Evaluate the callee once, prepare each source argument once in order, and preserve its result carrier.",
			proofId: OcamlCallableDeclarationCarrier.INVOCATION_PROOF,
			proofClaim: "The exact local or call-result view supplies this invocation layout; every callback argument owns its producer and directional conversion.",
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision,
			callbackInvocation: OcamlCallableInvocationContract.copy(invocation)
		};
	}

	static function callArgumentValues(arguments:Array<TypedExpr>, boundaryValues:Array<OcamlCallValuePlan>, representations:OcamlRepresentationRegistry,
			?prepareCallback:(TypedExpr, OcamlCallValuePlan, Int) -> Null<OcamlCallValuePlan>):Null<Array<OcamlCallValuePlan>> {
		final omittedTrailingOptional = arguments.length + 1 == boundaryValues.length
			&& boundaryValues.length > 0
			&& boundaryValues[boundaryValues.length - 1].parameterOptional;
		if (arguments.length != boundaryValues.length && !omittedTrailingOptional)
			return null;
		final planned:Array<OcamlCallValuePlan> = [];
		for (index in 0...arguments.length) {
			final boundary = boundaryValues[index];
			if (boundary.callableView != null) {
				final prepared = prepareCallback == null ? null : prepareCallback(arguments[index], boundary, index);
				if (prepared == null)
					return null;
				planned.push(prepared);
				continue;
			}
			final output = representationForSemanticType(boundary.outputSemanticTypeId, representations);
			if (output == null)
				return null;
			if (boundary.parameterOptional
				&& output.semanticTypeId == "String"
				&& OcamlCallPlan.isExplicitNullExpression(arguments[index])) {
				planned.push(crossingValue(index, output, output, OcamlCallCarrierConversion.MaterializeExplicitNullString, true));
				continue;
			}
			if (boundary.parameterOptional
				&& output.semanticTypeId == "Dynamic"
				&& OcamlCallPlan.isExplicitNullExpression(arguments[index])) {
				planned.push(crossingValue(index, output, output, OcamlCallCarrierConversion.MaterializeExplicitNullDynamic, true));
				continue;
			}
			final input = OcamlCallIntegerArgument.select(arguments[index].t, output.semanticTypeId,
				representations) ?? representationFor(arguments[index].t, representations) ?? stringArgument(arguments[index].t, output, representations);
			if (input == null)
				return null;
			final fromCarrier = OcamlValueConversion.carrierOfRepresentation(input);
			final toCarrier = OcamlValueConversion.carrierOfRepresentation(output);
			final tableConversion = toCarrier == DynamicObj ? OcamlValueConversion.boxIntoDynamic(fromCarrier) : OcamlValueConversion.between(fromCarrier,
				toCarrier);
			if (tableConversion == null)
				return null;
			if (input.semanticTypeId == output.semanticTypeId && tableConversion == SameCarrier) {
				if (output.semanticTypeId == "Null<Int>") {
					planned.push(crossingValue(index, input, output, OcamlCallCarrierConversion.PreserveNullableIntCarrier, boundary.parameterOptional));
				} else if (output.semanticTypeId == "Null<Bool>") {
					planned.push(crossingValue(index, input, output, OcamlCallCarrierConversion.PreserveNullableBoolCarrier, boundary.parameterOptional));
				} else if (output.semanticTypeId == "Dynamic") {
					planned.push(crossingValue(index, input, output, OcamlCallCarrierConversion.PreserveDynamicCarrier, boundary.parameterOptional));
				} else {
					if (boundary.inputRepresentationId != input.id || boundary.outputRepresentationId != output.id)
						return null;
					final identity = OcamlCallPlan.copyValue(boundary);
					planned.push(identity);
				}
			} else {
				switch (tableConversion) {
					case BoxNullable if (input.semanticTypeId == "Int" && output.semanticTypeId == "Null<Int>"):
						planned.push(crossingValue(index, input, output, OcamlCallCarrierConversion.BoxExactIntToNullableInt, boundary.parameterOptional));
					case UnboxNullablePrimitive(IntCarrier)
						if (input.semanticTypeId == "Null<Int>" && output.semanticTypeId == "Int" && !boundary.parameterOptional):
						planned.push(crossingValue(index, input, output, OcamlCallCarrierConversion.UnboxNullableInt));
					case BoxNullable if (input.semanticTypeId == "Bool" && output.semanticTypeId == "Null<Bool>"):
						planned.push(crossingValue(index, input, output, OcamlCallCarrierConversion.BoxExactBoolToNullableBool, boundary.parameterOptional));
					case UnboxNullablePrimitive(BoolCarrier)
						if (input.semanticTypeId == "Null<Bool>" && output.semanticTypeId == "Bool" && !boundary.parameterOptional):
						planned.push(crossingValue(index, input, output, OcamlCallCarrierConversion.UnboxNullableBool));
					case BoxBoolIntoDynamic if (input.semanticTypeId == "Bool" && output.semanticTypeId == "Dynamic"):
						planned.push(crossingValue(index, input, output, OcamlCallCarrierConversion.BoxExactBoolToDynamic, boundary.parameterOptional));
					case BoxIntoDynamic
						if (output.semanticTypeId == "Dynamic"
							&& OcamlCallPlan.isConcreteDynamicInputSide(input.semanticTypeId, input.carrierTypeId, input.id)):
						planned.push(crossingValue(index, input, output, OcamlCallCarrierConversion.BoxConcreteToDynamic, boundary.parameterOptional));
					case _:
						return null;
				}
			}
		}
		if (omittedTrailingOptional) {
			final boundary = boundaryValues[boundaryValues.length - 1];
			final representation = representationForSemanticType(boundary.outputSemanticTypeId, representations);
			if (representation == null)
				return null;
			final conversion = switch (boundary.outputSemanticTypeId) {
				case "Null<Int>": OcamlCallCarrierConversion.MaterializeOmittedNullableInt;
				case "Null<Bool>": OcamlCallCarrierConversion.MaterializeOmittedNullableBool;
				case "String": OcamlCallCarrierConversion.MaterializeOmittedString;
				case "Dynamic": OcamlCallCarrierConversion.MaterializeOmittedDynamic;
				case _: return null;
			}
			planned.push(crossingValue(boundary.index, representation, representation, conversion, true));
		}
		return planned;
	}

	/**
		Haxe retains string-backed abstracts and nested nullable strings on
		arguments even after accepting a String parameter. Only the existing
		string classifier can prove that no unboxing or user conversion remains.
	**/
	static function stringArgument(type:Type, output:OcamlRepresentationDecision,
			representations:OcamlRepresentationRegistry):Null<OcamlRepresentationDecision> {
		#if (macro || reflaxe_host)
		if (output.semanticTypeId == "String") {
			return switch (reflaxe.ocaml.lowered.OcamlStaticStringPlan.OcamlStaticStringPlanner.semanticTypeId(type)) {
				case "String" | "Null<String>": representations.selectExactString(OcamlRepresentationDomain.InternalValue);
				case _: null;
			};
		}
		#end
		return null;
	}

	static function omittedArgumentIndices(arguments:Array<OcamlCallValuePlan>):Array<Int> {
		return [
			for (argument in arguments)
				if (OcamlCallPlan.isOmittedConversion(argument.conversion)) argument.index
		];
	}

	static function directStaticResultMaterialization(type:Type, declaration:OcamlCallableDeclarationPlan):Null<OcamlCallResultMaterialization> {
		return declaration.resultKind == OcamlCallResultKind.EffectOnlyVoid
			&& declaration.result == null
			&& isUnresolvedMonomorph(type) ? OcamlCallResultMaterialization.UntypedVoidAsDynamicNull : null;
	}

	/** True when Haxe left an `untyped` expression at its unresolved `Unknown<n>` type. */
	public static function isUnresolvedMonomorph(type:Type):Bool {
		return switch (type) {
			case TMono(reference): reference.get() == null;
			case _: false;
		};
	}

	static function sameResultExpressionType(type:Type, resultKind:OcamlCallResultKind, result:Null<OcamlCallValuePlan>,
			representations:OcamlRepresentationRegistry):Bool {
		if (resultKind == OcamlCallResultKind.Value && result != null && result.callableView != null) {
			OcamlCallableDeclarationCarrier.requireValue(result);
			final shape = reflaxe.ocaml.lowered.OcamlGenericCallConversion.callableShape(type);
			return shape != null && reflaxe.ocaml.lowered.OcamlGenericCallConversion.shapeId(shape) == result.callableView.semanticTypeId;
		}
		return switch (resultKind) {
			case Value: final representation = representationFor(type,
					representations); result != null && representation != null && representation.semanticTypeId == result.outputSemanticTypeId;
			case EffectOnlyVoid: result == null && isExactVoid(type);
			case _:
				false;
		}
	}

	function instanceReceiverValue(expression:TypedExpr, declaration:OcamlCallableDeclarationPlan):Null<OcamlCallValuePlan> {
		final boundary = declaration.receiver;
		if (boundary == null)
			return null;
		final input = representationFor(expression.t, representations);
		if (input == null
			|| input.id != boundary.inputRepresentationId
			|| input.semanticTypeId != boundary.inputSemanticTypeId
			|| input.carrierTypeId != boundary.inputCarrierTypeId) {
			return null;
		}
		final unwrapped = unwrapTransparent(expression);
		final exactProducer = switch (unwrapped.expr) {
			case TNew(classRef, parameters, _): parameters.length == 0 && representations.monomorphicClassForType(unwrapped.t) != null;
			case TCall({expr: TField(_, FStatic(classRef, fieldRef))}, arguments):
				final producer = publishedMethodDeclaration(classRef.get(), fieldRef.get(), true);
				producer != null
				&& producer.result != null
				&& arguments.length == producer.arguments.filter(argument -> !OcamlCallPlan.isOmittedConversion(argument.conversion)).length
				&& producer.result.outputRepresentationId == boundary.inputRepresentationId;
			case TLocal(local):
				final reference = localRepresentations == null
					|| localIdentities == null ? null : localRepresentations.referenceFor(localIdentities.requireHostId(local.id).id);
				reference != null
				&& reference.domain == OcamlRepresentationDomain.InternalValue
				&& reference.representationId == boundary.inputRepresentationId
				&& reference.semanticTypeId == boundary.inputSemanticTypeId;
			case TConst(TThis):
				true;
			case _:
				false;
		}
		return exactProducer ? OcamlCallPlan.copyValue(boundary) : null;
	}

	static function unwrapTransparent(expression:TypedExpr):TypedExpr {
		return switch (expression.expr) {
			case TParenthesis(child), TMeta(_, child), TCast(child, null):
				unwrapTransparent(child);
			case _:
				expression;
		}
	}

	static function instanceCallReason(receiver:OcamlCallValuePlan, arguments:Array<OcamlCallValuePlan>, resultKind:OcamlCallResultKind,
			result:Null<OcamlCallValuePlan>):String {
		return
			'The typed Haxe expression resolves to one ordinary instance method on exact ${receiver.outputSemanticTypeId}. Its sealed schedule materializes that ${receiver.outputCarrierTypeId} receiver once before every source-order argument, then invokes the method with already evaluated values. '
			+ callReason(arguments, resultKind, result);
	}

	static function constructorCallReason(arguments:Array<OcamlCallValuePlan>, result:Null<OcamlCallValuePlan>):String {
		if (result == null)
			throw "reflaxe.ocaml [ocaml-call:invalid-plan]: a constructor call has no nominal result crossing";
		final conversions = arguments.map(argument -> '${argument.inputSemanticTypeId} -> ${argument.outputSemanticTypeId} via ${argument.conversion}');
		return
			'The typed Haxe expression constructs one exact ${result.outputSemanticTypeId} value. Its sealed schedule materializes required arguments [${conversions.join(", ")}] before the generated create boundary allocates the nominal ${result.outputCarrierTypeId} carrier, executes the revision-bound constructor body, and returns that allocation.';
	}

	static function callReason(arguments:Array<OcamlCallValuePlan>, resultKind:OcamlCallResultKind, result:Null<OcamlCallValuePlan>):String {
		final conversions = arguments.map(argument ->
			OcamlCallPlan.isOmittedConversion(argument.conversion) ? 'omitted optional ${argument.outputSemanticTypeId} via ${argument.conversion}' : '${argument.inputSemanticTypeId} -> ${argument.outputSemanticTypeId} via ${argument.conversion}');
		final resultDescription = switch (resultKind) {
			case Value:
				if (result == null)
					throw "reflaxe.ocaml [ocaml-call:invalid-plan]: a value-result call has no value crossing";
				'its exact ${result.outputSemanticTypeId} result carrier is preserved';
			case EffectOnlyVoid:
				"its effect-only Void result produces no Haxe value or representation";
			case _:
				throw 'reflaxe.ocaml [ocaml-call:invalid-plan]: unsupported call result kind $resultKind';
		}
		return
			'The typed Haxe expression resolves to one ordinary static method. Its sealed argument crossings are [${conversions.join(", ")}], and $resultDescription.';
	}

	/** Selects one program-wide callable declaration before module syntax starts. */
	public static function declarationFor(classType:ClassType, field:ClassField, isStatic:Bool, representations:OcamlRepresentationRegistry,
			programRevision:String, pipelineRevision:String):Null<OcamlCallableDeclarationPlan> {
		if (!ordinaryOwner(classType) || field.name == "new" || field.isExtern || classType.params.length > 0 || field.params.length > 0
			|| field.overloads.get().length > 0 || !ordinaryMethod(field)) {
			return null;
		}
		final signature = admittedSignature(field, representations);
		if (signature == null)
			return null;
		final receiverRepresentation = isStatic ? null : representations.monomorphicClassValue(classSemanticTypeId(classType));
		if (!isStatic && receiverRepresentation == null)
			return null;
		final argumentRepresentations:Array<OcamlRepresentationDecision> = [];
		for (argument in signature.arguments) {
			final representation = representationForSemanticType(argument.semanticTypeId, representations);
			if (representation == null)
				return null;
			argumentRepresentations.push(representation);
		}
		final resultRepresentation = signature.resultType == null ? null : representationFor(signature.resultType, representations);
		if (signature.resultKind == OcamlCallResultKind.Value && resultRepresentation == null)
			return null;
		final selectedCalleeId = calleeId(classType, field);
		final semanticSignature = argumentRepresentations.map(representation -> representation.semanticTypeId).join(", ");
		final resultDescription = signature.resultKind == OcamlCallResultKind.EffectOnlyVoid ? "effect-only Void" : resultRepresentation.semanticTypeId;
		return {
			id: "callable-declaration:" + Sha256.encode(selectedCalleeId).substr(0, 24),
			calleeId: selectedCalleeId,
			sourceModuleId: classType.module,
			sourceTypeName: classType.name,
			sourceFieldName: field.name,
			kind: isStatic ? OcamlCallKind.DirectStaticHaxeMethod : OcamlCallKind.DirectInstanceHaxeMethod,
			receiver: receiverRepresentation == null ? null : identityValue(-2, receiverRepresentation),
			arguments: [
				for (index in 0...argumentRepresentations.length)
					identityValue(index, argumentRepresentations[index], signature.arguments[index].optional)
			],
			resultKind: signature.resultKind,
			result: resultRepresentation == null ? null : identityValue(-1, resultRepresentation),
			profileEligibility: ["metal", "portable"],
			reason: isStatic ? 'An ordinary static Haxe method with arguments [$semanticSignature] and result $resultDescription independently selects one sealed internal carrier for each represented boundary value. Effect-only Void owns no result carrier. At most one trailing Null<Int>, Null<Bool>, exact String, or Dynamic parameter may be optional.' : 'An ordinary instance method on exact ${receiverRepresentation.semanticTypeId} uses the sealed ${receiverRepresentation.carrierTypeId} nominal receiver plus arguments [$semanticSignature] and result $resultDescription.',
			proofId: isStatic ? OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID : OcamlCallPlan.DIRECT_INSTANCE_SIGNATURE_PROOF_ID,
			proofClaim: isStatic ? "The closed direct-static signature matrix independently selects each declared argument representation and either a represented result or explicit effect-only Void. Every call occurrence must match that result shape and those callable carriers, then materialize its source arguments in index order before invocation." : "The complete typed program selects one exact monomorphic receiver carrier and a closed method signature. Every admitted occurrence must preserve that carrier, materialize the receiver once before all source-order arguments, and invoke only the matching sealed instance definition.",
			programRevision: programRevision,
			pipelineRevision: pipelineRevision
		};
	}

	/** Selects the first exact instance-producing constructor declaration. */
	public static function constructorDeclarationFor(classType:ClassType, field:ClassField, representations:OcamlRepresentationRegistry,
			programRevision:String, pipelineRevision:String):Null<OcamlCallableDeclarationPlan> {
		if (!ordinaryOwner(classType) || field.name != "new" || field.isExtern || classType.params.length > 0 || field.params.length > 0
			|| field.overloads.get().length > 0 || !ordinaryMethod(field)) {
			return null;
		}
		final signature = admittedSignature(field, representations);
		if (signature == null
			|| signature.resultKind != OcamlCallResultKind.EffectOnlyVoid
			|| signature.arguments.length != 1
			|| signature.arguments[0].optional) {
			return null;
		}
		final resultRepresentation = representations.monomorphicClassValue(classSemanticTypeId(classType));
		final argumentRepresentation = representationForSemanticType(signature.arguments[0].semanticTypeId, representations);
		if (resultRepresentation == null || argumentRepresentation == null || argumentRepresentation.semanticTypeId != "Int")
			return null;
		final selectedCalleeId = calleeId(classType, field);
		return {
			id: "construction-declaration:" + Sha256.encode(selectedCalleeId).substr(0, 24),
			calleeId: selectedCalleeId,
			sourceModuleId: classType.module,
			sourceTypeName: classType.name,
			sourceFieldName: field.name,
			kind: OcamlCallKind.DirectHaxeConstructor,
			receiver: null,
			arguments: [identityValue(0, argumentRepresentation)],
			resultKind: OcamlCallResultKind.Value,
			result: identityValue(-1, resultRepresentation),
			profileEligibility: ["metal", "portable"],
			reason: 'An exact whole-program-monomorphic ${resultRepresentation.semanticTypeId} constructor takes one required Int carrier. The generated create boundary owns record allocation, execution of the sealed Haxe constructor body, and the exact ${resultRepresentation.carrierTypeId} instance result.',
			proofId: OcamlCallPlan.DIRECT_CONSTRUCTOR_SIGNATURE_PROOF_ID,
			proofClaim: "The complete typed program selects one exact monomorphic class layout and one ordinary one-argument constructor. Every admitted construction must preserve the declared argument carrier, execute the exact sealed constructor body once, and return the same nominal allocation without target-side signature recovery.",
			programRevision: programRevision,
			pipelineRevision: pipelineRevision
		};
	}

	static function admittedSignature(field:ClassField, representations:OcamlRepresentationRegistry):Null<OcamlAdmittedCallSignature> {
		return selectAdmittedSignature(field.type, null, representations);
	}

	/**
		Selects one canonical callable signature over already-sealed representations.

		Haxe 4.3.7 preserves the optional flag on call-produced function typedefs
		but exposes optional primitive, String, and Dynamic parameters through
		different exact or core `Null` shapes.
		Local method values retain the nullable parameter type. This selector
		normalizes both forms to one semantic signature while refusing exact
		optional locals that do not have that observed typed-API shape.
	**/
	static function selectAdmittedSignature(type:Type, calleeForm:Null<String>, ?representations:OcamlRepresentationRegistry,
			?expectedNominalResult:String):Null<OcamlAdmittedCallSignature> {
		return switch (TypeTools.follow(type)) {
			case TFun(arguments, result)
				if (admittedFunctionResultSemanticTypeId(result, calleeForm, representations, expectedNominalResult) != null
					|| isExactVoid(result)):
				var optionalCount = 0;
				var valid = true;
				final selectedArguments:Array<OcamlAdmittedCallSignatureArgument> = [];
				for (index in 0...arguments.length) {
					final argument = arguments[index];
					final semanticType = if (argument.opt && OcamlRepresentationRegistry.isExactNullDynamic(argument.t)) {
						"Dynamic";
					} else if (argument.opt && OcamlRepresentationRegistry.isExactNullString(argument.t)) {
						"String";
					} else if (argument.opt && calleeForm == "call-result" && OcamlRepresentationRegistry.isExactInt(argument.t)) {
						"Null<Int>";
					} else if (argument.opt && calleeForm == "call-result" && OcamlRepresentationRegistry.isExactBool(argument.t)) {
						"Null<Bool>";
					} else if (argument.opt
						&& OcamlRepresentationRegistry.isExactString(argument.t)
						&& (calleeForm == null || calleeForm == "call-result")) {
						"String";
					} else {
						semanticTypeId(argument.t);
					}
					if (semanticType == null) {
						valid = false;
						break;
					}
					if (argument.opt) {
						optionalCount += 1;
						if (optionalCount > 1
							|| index != arguments.length - 1
							|| (semanticType != "Null<Int>" && semanticType != "Null<Bool>" && semanticType != "String" && semanticType != "Dynamic")) {
							valid = false;
							break;
						}
					}
					selectedArguments.push({
						type: argument.t,
						semanticTypeId: semanticType,
						optional: argument.opt
					});
				}
				if (!valid) {
					null;
				} else {
					final resultKind = isExactVoid(result) ? OcamlCallResultKind.EffectOnlyVoid : OcamlCallResultKind.Value;
					final resultSemanticTypeId = resultKind == OcamlCallResultKind.Value ? admittedFunctionResultSemanticTypeId(result, calleeForm,
						representations, expectedNominalResult) : null;
					final parameterIds = selectedArguments.map(argument -> (argument.optional ? "?" : "") + argument.semanticTypeId);
					final resultId = resultKind == OcamlCallResultKind.EffectOnlyVoid ? "Void" : resultSemanticTypeId;
					{
						id: '(${parameterIds.join(",")})->$resultId',
						arguments: selectedArguments,
						resultKind: resultKind,
						resultType: resultKind == OcamlCallResultKind.EffectOnlyVoid ? null : result,
						resultSemanticTypeId: resultSemanticTypeId
					};
				}
			case _:
				null;
		}
	}

	/**
		Selects the extra result family allowed only at a computed-call occurrence.

		A registry-wide nullable enum decision proves a carrier, not a direct method
		declaration. Local and call-produced function values already carry their own
		sealed occurrence proof, so they may join that carrier here. Program methods
		must still enter through the request-wide callable declaration catalog.
	**/
	static function admittedFunctionResultSemanticTypeId(type:Type, calleeForm:Null<String>, representations:Null<OcamlRepresentationRegistry>,
			expectedNominalResult:Null<String>):Null<String> {
		if (calleeForm != null) {
			final nullableNativeEnum = nullableNativeEnumSemanticTypeId(type);
			if (nullableNativeEnum != null
				&& (representations != null
					&& representations.nullableNativeEnumValue(nullableNativeEnum) != null
					|| nullableNativeEnum == expectedNominalResult)) {
				return nullableNativeEnum;
			}
		}
		return semanticTypeIdWithExpectedNominal(type, representations, expectedNominalResult);
	}

	/**
		Selects the representation identity used by the closed call matrix.

		Haxe's direct `String` and core `Null<String>` types share the same
		nullable string carrier. Keeping one semantic identity lets a value that
		remains typed as `Null<String>` after a source-level null check cross an
		ordinary Haxe String call boundary without target-side recovery.
	**/
	static function semanticTypeId(type:Type):Null<String> {
		if (OcamlRepresentationRegistry.isExactInt(type))
			return "Int";
		if (OcamlRepresentationRegistry.isExactBool(type))
			return "Bool";
		if (OcamlRepresentationRegistry.isExactNullInt(type))
			return "Null<Int>";
		if (OcamlRepresentationRegistry.isExactNullBool(type))
			return "Null<Bool>";
		if (OcamlRepresentationRegistry.isExactString(type) || OcamlRepresentationRegistry.isExactNullString(type))
			return "String";
		if (OcamlRepresentationRegistry.isExactDynamic(type))
			return "Dynamic";
		return null;
	}

	static function semanticTypeIdWithRegistry(type:Type, representations:Null<OcamlRepresentationRegistry>):Null<String> {
		final primitive = semanticTypeId(type);
		if (primitive != null || representations == null)
			return primitive;
		// Preserve the declared wrapper boundary. Following `Null<Enum>` here would
		// erase nullability and make an unrelated direct method look like it exports
		// the native enum carrier merely because that enum is registered elsewhere.
		final nativeEnum = switch (type) {
			case TEnum(reference, parameters) if (parameters.length == 0):
				final declaration = reference.get();
				final semanticTypeId = declaration.pack.concat([declaration.name]).join(".");
				representations.nativeEnumValue(semanticTypeId);
			case _:
				null;
		}
		if (nativeEnum != null)
			return nativeEnum.semanticTypeId;
		final layout = representations.monomorphicClassForType(type);
		return layout == null ? null : layout.semanticTypeId;
	}

	/**
		Authenticates a nominal result while replaying a stored decision.

		Planning still requires the live representation registry. Replay receives the
		already-sealed semantic class name and accepts it only when the current typed
		result names that same non-generic class. This lets call lookup verify the
		original occurrence without turning every class-shaped function into an
		admitted callback.
	**/
	static function semanticTypeIdWithExpectedNominal(type:Type, representations:Null<OcamlRepresentationRegistry>,
			expectedNominalResult:Null<String>):Null<String> {
		final selected = semanticTypeIdWithRegistry(type, representations);
		if (selected != null)
			return selected;
		if (expectedNominalResult == null)
			return null;
		final observed = OcamlRepresentationRegistry.monomorphicClassSemanticTypeId(type);
		return observed == expectedNominalResult ? observed : null;
	}

	/** Returns the stable semantic ID only for direct core `Null<Enum>` syntax. */
	static function nullableNativeEnumSemanticTypeId(type:Type):Null<String> {
		return switch (type) {
			case TAbstract(abstractRef, [inner]):
				final abstractType = abstractRef.get();
				if (abstractType.pack.length != 0 || abstractType.name != "Null") {
					null;
				} else {
					switch (TypeTools.follow(inner)) {
						case TEnum(enumRef, parameters) if (parameters.length == 0):
							final declaration = enumRef.get();
							'Null<${declaration.pack.concat([declaration.name]).join(".")}>';
						case _:
							null;
					}
				}
			case _:
				null;
		};
	}

	static function classSemanticTypeId(classType:ClassType):String {
		return (classType.pack ?? []).concat([classType.name]).join(".");
	}

	/** Returns whether a type is the exact built-in `Void` result. */
	public static function isExactVoid(type:Type):Bool {
		return switch (TypeTools.follow(type)) {
			case TAbstract(abstractRef, _): final abstractType = abstractRef.get(); abstractType.pack.length == 0 && abstractType.name == "Void";
			case _:
				false;
		}
	}

	static function representationFor(type:Type, representations:OcamlRepresentationRegistry):Null<OcamlRepresentationDecision> {
		final semanticType = semanticTypeIdWithRegistry(type, representations);
		return semanticType == null ? null : representationForSemanticType(semanticType, representations);
	}

	static function representationForSemanticType(semanticType:String, representations:OcamlRepresentationRegistry):Null<OcamlRepresentationDecision> {
		return switch (semanticType) {
			case "Int": representations.selectExactInt(OcamlRepresentationDomain.InternalValue);
			case "Bool": representations.selectExactBool(OcamlRepresentationDomain.InternalValue);
			case "Null<Int>": representations.selectExactNullInt(OcamlRepresentationDomain.InternalValue);
			case "Null<Bool>": representations.selectExactNullBool(OcamlRepresentationDomain.InternalValue);
			case "String": representations.selectExactString(OcamlRepresentationDomain.InternalValue);
			case "Dynamic": representations.selectExactDynamic(OcamlRepresentationDomain.InternalValue);
			case _:
				final nullableNativeEnum = representations.nullableNativeEnumValue(semanticType);
				if (nullableNativeEnum != null) {
					nullableNativeEnum;
				} else {
					final nativeEnum = representations.nativeEnumValue(semanticType);
					nativeEnum == null ? representations.monomorphicClassValue(semanticType) : nativeEnum;
				}
		}
	}

	static function ordinaryMethod(field:ClassField):Bool {
		return switch (field.kind) {
			case FMethod(MethNormal): true;
			case _: false;
		}
	}

	static function ordinaryOwner(classType:ClassType):Bool {
		if (classType.isExtern || classType.isInterface)
			return false;
		return switch (classType.kind) {
			case KNormal: true;
			case _: false;
		}
	}

	public static function calleeId(classType:ClassType, field:ClassField):String {
		final packagePath = classType.pack.length == 0 ? "" : classType.pack.join(".") + ".";
		return classType.module + "|" + packagePath + classType.name + "::" + field.name;
	}

	static function identityValue(index:Int, representation:OcamlRepresentationDecision, parameterOptional:Bool = false):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: parameterOptional,
			inputSemanticTypeId: representation.semanticTypeId,
			inputCarrierTypeId: representation.carrierTypeId,
			inputRepresentationId: representation.id,
			outputSemanticTypeId: representation.semanticTypeId,
			outputCarrierTypeId: representation.carrierTypeId,
			outputRepresentationId: representation.id,
			conversion: OcamlCallCarrierConversion.Identity,
			proofId: "identity-call-carrier-v1",
			proofClaim: "The typed value already uses the callable boundary representation, so syntax preserves its carrier without a target conversion."
		};
	}

	static function crossingValue(index:Int, input:OcamlRepresentationDecision, output:OcamlRepresentationDecision, conversion:OcamlCallCarrierConversion,
			parameterOptional:Bool = false):OcamlCallValuePlan {
		final proof = switch (conversion) {
			case PreserveNullableIntCarrier: {
					id: "nullable-int-call-carrier-preserve-v1",
					claim: "The source value already produces the selected exact Null<Int> Obj.t carrier, so the boundary preserves it without another box."
				};
			case BoxExactIntToNullableInt: {
					id: "nullable-int-call-box-v1",
					claim: "The source value produces exact Int in OCaml int; one Obj.repr operation stores that value in the selected exact Null<Int> Obj.t boundary carrier."
				};
			case UnboxNullableInt: {
					id: "nullable-primitive-call-unbox-v1",
					claim: "The typed value produces exact Null<Int> in its Obj.t carrier; unboxing maps the Haxe null sentinel to default 0 and any boxed int to its exact OCaml int value."
				};
			case UnboxNullableBool: {
					id: "nullable-primitive-call-unbox-v1",
					claim: "The typed value produces exact Null<Bool> in its Obj.t carrier; unboxing maps the Haxe null sentinel to default false and any boxed bool to its exact OCaml bool value."
				};
			case PreserveNullableBoolCarrier: {
					id: "nullable-bool-call-carrier-preserve-v1",
					claim: "The source value already produces the selected exact Null<Bool> Obj.t carrier, so the boundary preserves it without another box."
				};
			case PreserveDynamicCarrier: {
					id: "dynamic-call-carrier-preserve-v1",
					claim: "The source value already produces the selected Dynamic Obj.t carrier, so the call boundary preserves its null, primitive, or reference-bearing payload without another box."
				};
			case BoxConcreteToDynamic: {
					id: "dynamic-call-box-concrete-v1",
					claim: "The source value produces one admitted non-Bool concrete carrier; one Obj.repr operation preserves that value or reference identity in the selected Dynamic Obj.t boundary carrier."
				};
			case BoxExactBoolToDynamic: {
					id: "dynamic-call-box-bool-v1",
					claim: "The source value produces exact Bool in OCaml bool; the runtime's distinguishable Bool box preserves true and false without colliding with immediate Int values in Dynamic."
				};
			case BoxExactBoolToNullableBool: {
					id: "nullable-bool-call-box-v1",
					claim: "The source value produces exact Bool in OCaml bool; one Obj.repr operation stores that value in the selected exact Null<Bool> Obj.t boundary carrier."
				};
			case BoxExactEnumToNullableEnum: {
					id: "nullable-enum-function-result-box-v1",
					claim: "The source value produces one exact native Haxe enum variant; one Obj.repr operation stores it in the matching Null<Enum> Obj.t function-result carrier."
				};
			case MaterializeOmittedNullableInt: {
					id: "omitted-nullable-int-call-materialization-v1",
					claim: "The Haxe call omits one trailing optional Null<Int> parameter, so the sealed schedule materializes the selected null Obj.t carrier without evaluating a source expression."
				};
			case MaterializeOmittedNullableBool: {
					id: "omitted-nullable-bool-call-materialization-v1",
					claim: "The Haxe call omits one trailing optional Null<Bool> parameter, so the sealed schedule materializes the selected null Obj.t carrier without evaluating a source expression."
				};
			case MaterializeOmittedString: {
					id: "omitted-string-call-materialization-v1",
					claim: "The Haxe call omits one trailing optional String parameter, so the sealed schedule materializes the selected Haxe String null sentinel without evaluating a source expression."
				};
			case MaterializeOmittedDynamic: {
					id: "omitted-dynamic-call-materialization-v1",
					claim: "The Haxe call omits one trailing optional Dynamic parameter, so the sealed schedule materializes Dynamic's existing null Obj.t carrier without evaluating a source expression."
				};
			case MaterializeExplicitNullString: {
					id: "explicit-null-string-call-materialization-v1",
					claim: "The Haxe call explicitly supplies the null literal to one trailing optional String parameter, so the sealed supplied-argument step materializes the selected Haxe String null sentinel."
				};
			case MaterializeExplicitNullDynamic: {
					id: "explicit-null-dynamic-call-materialization-v1",
					claim: "The Haxe call explicitly supplies the null literal to one trailing optional Dynamic parameter, so the sealed supplied-argument step materializes Dynamic's existing null Obj.t carrier."
				};
			case Identity:
				throw "reflaxe.ocaml [ocaml-call:invalid-plan]: a directional call crossing cannot use the identity helper";
		}
		return {
			index: index,
			parameterOptional: parameterOptional,
			inputSemanticTypeId: input.semanticTypeId,
			inputCarrierTypeId: input.carrierTypeId,
			inputRepresentationId: input.id,
			outputSemanticTypeId: output.semanticTypeId,
			outputCarrierTypeId: output.carrierTypeId,
			outputRepresentationId: output.id,
			conversion: conversion,
			proofId: proof.id,
			proofClaim: proof.claim
		};
	}
}
#end
