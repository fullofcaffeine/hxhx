import haxe.crypto.Sha256;
import haxe.macro.Expr;
import haxe.macro.Context;
import haxe.macro.Type.TypedExpr;
import haxe.macro.TypedExprTools;
import reflaxe.lifecycle.LexicalLocalIdentityPlan;
import reflaxe.ocaml.lowered.OcamlCallPlan;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallCarrierConversion;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallKind;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallPlanner;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallResultKind;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallValuePlan;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallableBoundaryPlan;
import reflaxe.ocaml.lowered.OcamlArrayLiteralProducerPlan;
import reflaxe.ocaml.lowered.OcamlArrayReadPlan;
import reflaxe.ocaml.lowered.OcamlArrayIteratorPlan;
import reflaxe.ocaml.lowered.OcamlDynamicEqualityPlan;
import reflaxe.ocaml.lowered.OcamlControlAdmission.OcamlControlAdmissionContract;
import reflaxe.ocaml.lowered.OcamlControlAdmission.OcamlControlAdmissionFamily;
import reflaxe.ocaml.lowered.OcamlControlAdmission.OcamlControlAdmissionStatus;
import reflaxe.ocaml.lowered.OcamlControlPlan;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchBranchResultPolicy;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchChainDecision;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchChainOccurrence;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchClauseDecision;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchEffect;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchInputChannel;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchMatchPolicy;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchPayloadConversion;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchPrivateControlPolicy;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlCatchUnmatchedPolicy;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlDecision;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlEffect;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlLoopKind;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlPlanner;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlLoopTarget;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlPayloadPlan;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlPayloadConversion;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlRuntimeTagPolicy;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlTargetKind;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlTargetMechanism;
import reflaxe.ocaml.lowered.OcamlControlPlan.OcamlControlTransferKind;
import reflaxe.ocaml.lowered.OcamlEnumDynamicCarrier;
import reflaxe.ocaml.lowered.OcamlFunctionResultBoundary;
import reflaxe.ocaml.lowered.OcamlFunctionPlanBinding;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry.OcamlNestedFunctionIdentity;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry.OcamlSealedNestedFunctionPlan;
import reflaxe.ocaml.lowered.OcamlIMapInterfacePlan;
import reflaxe.ocaml.lowered.OcamlLocalRepresentationPlan;
import reflaxe.ocaml.lowered.OcamlLoweredOrigin;
import reflaxe.ocaml.lowered.OcamlLoweredOrigin.OcamlLoweredSourceSpan;
import reflaxe.ocaml.lowered.OcamlRepresentationRegistry;
import reflaxe.ocaml.lowered.OcamlTypedFunctionResultBoundary;
import reflaxe.ocaml.lowered.OcamlTypedFunctionResultModel;
import reflaxe.ocaml.runtimegen.OcamlEnumRuntimeRequirementRecorder;
import reflaxe.ocaml.runtimegen.OcamlRuntimeRequirementLedger;

private typedef NestedReturnOnlyFixture = {
	final expression:TypedExpr;
	final binding:OcamlFunctionPlanBinding;
	final plan:OcamlSealedNestedFunctionPlan;
}

/**
	Checks control-family independence, immutability, and fail-closed validation.

	The portable fixture proves behavior from a real typed Haxe program. This
	macro fixture deliberately corrupts return payloads, loop targets, and
	transfer records so an invalid family combination or stale root revision
	cannot reach OCaml syntax.
**/
class ControlPlanFixture {
	static inline final FUNCTION_ID = "Main|Main|static|function|value|generics:0|required:Int->Int";

	/** Builds one structurally valid occurrence ID for registry corruption tests. **/
	static function nestedOccurrenceId(label:String):String {
		return LexicalLocalIdentityPlan.FUNCTION_OCCURRENCE_ID_PREFIX + Sha256.encode(label);
	}

	/** Builds the exact nested binding that the registry will accept for a typed literal. **/
	static function nestedFunctionBinding(parent:OcamlFunctionPlanBinding, expression:TypedExpr, identities:LexicalLocalIdentityPlan):OcamlFunctionPlanBinding {
		final occurrence = identities.requireFunctionOccurrence(expression);
		return {
			functionId: OcamlFunctionPlanRegistry.nestedFunctionId(parent.functionId, occurrence.id),
			programRevision: parent.programRevision,
			bodyRevision: parent.bodyRevision,
			pipelineRevision: OcamlFunctionPlanRegistry.NESTED_FUNCTION_PIPELINE_REVISION
		};
	}

	/** Combines one typed function occurrence with its exact immediate parent. */
	static function nestedFunctionIdentity(parent:OcamlFunctionPlanBinding, binding:OcamlFunctionPlanBinding, expression:TypedExpr,
			identities:LexicalLocalIdentityPlan):OcamlNestedFunctionIdentity {
		return {
			occurrenceId: identities.requireFunctionOccurrence(expression).id,
			parentBinding: parent,
			binding: binding
		};
	}

	/** Builds an explicit empty IMap plan for a nested ownership fixture. */
	static function emptyIMapInterfacePlan(planBinding:OcamlFunctionPlanBinding):OcamlIMapInterfacePlan {
		return new OcamlIMapInterfacePlan(planBinding, new haxe.ds.ObjectMap(), new haxe.ds.ObjectMap());
	}

	static function binding(?bodyRevision:String = "body:control-fixture"):OcamlFunctionPlanBinding {
		return {
			functionId: FUNCTION_ID,
			programRevision: "program:control-fixture",
			bodyRevision: bodyRevision,
			pipelineRevision: "typed-ocaml-function-plan-v33"
		};
	}

	static function returnDecision(id:String, min:Int, ?targetId:String, ?conversion:OcamlControlPayloadConversion, ?mechanism:OcamlControlTargetMechanism,
			?semanticTypeId:String, ?outputSemanticTypeId:String, ?proofId:String, ?decisionBinding:OcamlFunctionPlanBinding,
			?decisionSource:OcamlLoweredSourceSpan):OcamlControlDecision {
		final selectedBinding = decisionBinding ?? binding();
		final target = targetId ?? selectedBinding.functionId;
		final selectedMechanism = mechanism ?? OcamlControlTargetMechanism.RuntimeReturnSignal;
		final semanticType = semanticTypeId ?? "Int";
		final outputSemanticType = outputSemanticTypeId ?? semanticType;
		final nullableCarrier = semanticType == "Null<Int>" || semanticType == "Null<Bool>";
		final dynamicCarrier = semanticType == "Dynamic";
		final selectedConversion = conversion ?? (nullableCarrier ? OcamlControlPayloadConversion.PreserveNullableCarrier : (dynamicCarrier ? OcamlControlPayloadConversion.PreserveDynamicReturnCarrier : OcamlControlPayloadConversion.BoxAndRecoverExactValue));
		final selectedProofId = proofId ?? switch (selectedConversion) {
			case PreserveNullableCarrier: OcamlControlPlan.NULLABLE_CARRIER_RETURN_PROOF_ID;
			case PreserveDynamicReturnCarrier: OcamlControlPlan.DYNAMIC_RETURN_PROOF_ID;
			case BoxExactIntToNullableCarrier: OcamlControlPlan.NULLABLE_INT_CONVERSION_RETURN_PROOF_ID;
			case BoxExactBoolToNullableCarrier: OcamlControlPlan.NULLABLE_BOOL_CONVERSION_RETURN_PROOF_ID;
			case BoxExactEnumToNullableCarrier: OcamlControlPlan.NULLABLE_ENUM_CONVERSION_RETURN_PROOF_ID;
			case BoxAndRecoverTypedFunctionResult, BoxBoolAndRecoverDynamicTypedFunctionResult: OcamlTypedFunctionResultModel.PROOF_ID;
			case _: OcamlControlPlan.EXACT_VALUE_RETURN_PROOF_ID;
		}
		final typedFunctionResult = selectedConversion == OcamlControlPayloadConversion.BoxAndRecoverTypedFunctionResult
			|| selectedConversion == OcamlControlPayloadConversion.BoxBoolAndRecoverDynamicTypedFunctionResult;
		final carrierType = if (typedFunctionResult) {
			OcamlTypedFunctionResultModel.INFERRED_CARRIER_TYPE_ID;
		} else switch (semanticType) {
			case "Int": "int";
			case "Bool": "bool";
			case "Null<Int>", "Null<Bool>", "Dynamic": "Obj.t";
			case "String": "string";
			case _: "unsupported";
		}
		final outputCarrierType = if (typedFunctionResult) {
			OcamlTypedFunctionResultModel.INFERRED_CARRIER_TYPE_ID;
		} else switch (outputSemanticType) {
			case "Int": "int";
			case "Bool": "bool";
			case "Null<Int>", "Null<Bool>", "Dynamic": "Obj.t";
			case "String": "string";
			case _: "unsupported";
		}
		final representationId = typedFunctionResult ? OcamlTypedFunctionResultModel.representationId(selectedBinding.functionId, "input",
			semanticType) : 'representation:$semanticType:internal-value';
		final outputRepresentationId = typedFunctionResult ? OcamlTypedFunctionResultModel.representationId(selectedBinding.functionId, "output",
			outputSemanticType) : 'representation:$outputSemanticType:internal-value';
		final proof = 'fixture exact-$semanticType early-return crossing';
		return {
			id: id,
			source: decisionSource ?? {
				file: "test/oracle/control/Main.hx",
				min: min,
				max: min + 8
			},
			kind: OcamlControlTransferKind.Return,
			effect: OcamlControlEffect.ExitFunction,
			targetKind: OcamlControlTargetKind.Function,
			targetId: target,
			payload: {
				inputSemanticTypeId: semanticType,
				inputCarrierTypeId: carrierType,
				inputRepresentationId: representationId,
				signalCarrierTypeId: "Obj.t",
				outputSemanticTypeId: outputSemanticType,
				outputCarrierTypeId: outputCarrierType,
				outputRepresentationId: outputRepresentationId,
				conversion: selectedConversion,
				proofId: selectedProofId,
				proofClaim: proof,
				nominalRepresentation: null
			},
			runtimeTags: [],
			runtimeTagPolicy: OcamlControlRuntimeTagPolicy.NoRuntimeTags,
			mechanism: selectedMechanism,
			runtimeCapabilityId: OcamlControlPlan.RETURN_SIGNAL_CAPABILITY_ID,
			profileEligibility: ["metal", "portable"],
			reason: 'fixture nested return exits its owning exact-$semanticType function',
			proofId: selectedProofId,
			proofClaim: proof,
			functionId: selectedBinding.functionId,
			programRevision: selectedBinding.programRevision,
			bodyRevision: selectedBinding.bodyRevision,
			pipelineRevision: selectedBinding.pipelineRevision
		};
	}

	static function voidReturnDecision(id:String, min:Int, ?targetId:String, ?mechanism:OcamlControlTargetMechanism, ?runtimeCapabilityId:String,
			?proofId:String, ?payload:OcamlControlPayloadPlan):OcamlControlDecision {
		final proof = "fixture effect-only Void early-return crossing";
		return {
			id: id,
			source: {
				file: "test/oracle/control/Main.hx",
				min: min,
				max: min + 8
			},
			kind: OcamlControlTransferKind.Return,
			effect: OcamlControlEffect.ExitFunction,
			targetKind: OcamlControlTargetKind.Function,
			targetId: targetId ?? FUNCTION_ID,
			payload: payload,
			runtimeTags: [],
			runtimeTagPolicy: OcamlControlRuntimeTagPolicy.NoRuntimeTags,
			mechanism: mechanism ?? OcamlControlTargetMechanism.RuntimeVoidReturnSignal,
			runtimeCapabilityId: runtimeCapabilityId ?? OcamlControlPlan.VOID_RETURN_SIGNAL_CAPABILITY_ID,
			profileEligibility: ["metal", "portable"],
			reason: "fixture payloadless return exits its owning effect-only Void function",
			proofId: proofId ?? OcamlControlPlan.EFFECT_ONLY_VOID_RETURN_PROOF_ID,
			proofClaim: proof,
			functionId: FUNCTION_ID,
			programRevision: "program:control-fixture",
			bodyRevision: "body:control-fixture",
			pipelineRevision: "typed-ocaml-function-plan-v33"
		};
	}

	static function loopTarget(id:String, min:Int, ?kind:OcamlControlLoopKind, ?bodyRevision:String):OcamlControlLoopTarget {
		return {
			id: id,
			source: {
				file: "test/oracle/control/Main.hx",
				min: min,
				max: min + 20
			},
			kind: kind ?? OcamlControlLoopKind.While,
			functionId: FUNCTION_ID,
			programRevision: "program:control-fixture",
			bodyRevision: bodyRevision ?? "body:control-fixture",
			pipelineRevision: "typed-ocaml-function-plan-v33",
			proofId: OcamlControlPlan.LEXICAL_LOOP_CONTROL_PROOF_ID,
			proofClaim: "fixture lexical loop target"
		};
	}

	static function loopDecision(id:String, min:Int, targetId:String, kind:OcamlControlTransferKind, ?targetKind:OcamlControlTargetKind,
			?payload:OcamlControlPayloadPlan):OcamlControlDecision {
		final isBreak = kind == OcamlControlTransferKind.Break;
		return {
			id: id,
			source: {
				file: "test/oracle/control/Main.hx",
				min: min,
				max: min + 8
			},
			kind: kind,
			effect: isBreak ? OcamlControlEffect.ExitLoop : OcamlControlEffect.NextLoopIteration,
			targetKind: targetKind ?? OcamlControlTargetKind.Loop,
			targetId: targetId,
			payload: payload,
			runtimeTags: [],
			runtimeTagPolicy: OcamlControlRuntimeTagPolicy.NoRuntimeTags,
			mechanism: isBreak ? OcamlControlTargetMechanism.RuntimeBreakSignal : OcamlControlTargetMechanism.RuntimeContinueSignal,
			runtimeCapabilityId: isBreak ? OcamlControlPlan.BREAK_SIGNAL_CAPABILITY_ID : OcamlControlPlan.CONTINUE_SIGNAL_CAPABILITY_ID,
			profileEligibility: ["metal", "portable"],
			reason: "fixture lexical loop transfer",
			proofId: OcamlControlPlan.LEXICAL_LOOP_CONTROL_PROOF_ID,
			proofClaim: "fixture lexical loop transfer",
			functionId: FUNCTION_ID,
			programRevision: "program:control-fixture",
			bodyRevision: "body:control-fixture",
			pipelineRevision: "typed-ocaml-function-plan-v33"
		};
	}

	static function throwDecision(id:String, min:Int, semanticTypeId:String, ?conversion:OcamlControlPayloadConversion, ?runtimeTags:Array<String>,
			?targetId:String, ?targetKind:OcamlControlTargetKind, ?mechanism:OcamlControlTargetMechanism, ?outputSemanticTypeId:String,
			?runtimeTagPolicy:OcamlControlRuntimeTagPolicy, directEnum:Bool = false):OcamlControlDecision {
		final carrierTypeId = switch (semanticTypeId) {
			case "Int": "int";
			case "Bool": "bool";
			case "Null<Int>", "Null<Bool>", "Dynamic": "Obj.t";
			case "String": "string";
			case "Array<Int>": "int HxArray.t";
			case "Array<String>": "string HxArray.t";
			case "haxe.Exception": "Haxe_Exception.t";
			case "haxe.ValueException": "Haxe_ValueException.t";
			case _: directEnum ? OcamlEnumDynamicCarrier.CARRIER_MODEL + ":" + semanticTypeId : "unsupported";
		};
		final outputSemanticType = outputSemanticTypeId ?? semanticTypeId;
		final outputCarrierTypeId = switch (outputSemanticType) {
			case "Int": "int";
			case "Bool": "bool";
			case "Null<Int>", "Null<Bool>", "Dynamic": "Obj.t";
			case "String": "string";
			case "Array<Int>": "int HxArray.t";
			case "Array<String>": "string HxArray.t";
			case "haxe.Exception": "Haxe_Exception.t";
			case "haxe.ValueException": "Haxe_ValueException.t";
			case _: directEnum ? OcamlEnumDynamicCarrier.CARRIER_MODEL + ":" + outputSemanticType : "unsupported";
		};
		final representedArray = semanticTypeId == "Array<Int>" || semanticTypeId == "Array<String>";
		var selectedConversion = conversion ?? OcamlControlPlan.expectedThrowConversion(semanticTypeId, false, directEnum, false, representedArray);
		if (selectedConversion == null)
			selectedConversion = cast "unsupported";
		var selectedProofId = OcamlControlPlan.expectedThrowProofId(semanticTypeId, false, directEnum, false, representedArray);
		if (selectedProofId == null)
			selectedProofId = OcamlControlPlan.EXACT_VALUE_THROW_PROOF_ID;
		final representationId = switch (semanticTypeId) {
			case "Dynamic": OcamlControlPlan.DYNAMIC_CONTROL_REPRESENTATION_ID;
			case "haxe.Exception": OcamlControlPlan.HAXE_EXCEPTION_CONTROL_REPRESENTATION_ID;
			case "haxe.ValueException": OcamlControlPlan.HAXE_VALUE_EXCEPTION_CONTROL_REPRESENTATION_ID;
			case _: directEnum ? OcamlControlPlan.enumThrowRepresentationId(semanticTypeId) : 'representation:$semanticTypeId:internal-value';
		}
		final outputRepresentationId = switch (outputSemanticType) {
			case "Dynamic": OcamlControlPlan.DYNAMIC_CONTROL_REPRESENTATION_ID;
			case "haxe.Exception": OcamlControlPlan.HAXE_EXCEPTION_CONTROL_REPRESENTATION_ID;
			case "haxe.ValueException": OcamlControlPlan.HAXE_VALUE_EXCEPTION_CONTROL_REPRESENTATION_ID;
			case _: directEnum ? OcamlControlPlan.enumThrowRepresentationId(outputSemanticType) : 'representation:$outputSemanticType:internal-value';
		}
		final proof = 'fixture exact-$semanticTypeId Haxe exception crossing';
		return {
			id: id,
			source: {
				file: "test/oracle/control/Main.hx",
				min: min,
				max: min + 8
			},
			kind: OcamlControlTransferKind.Throw,
			effect: OcamlControlEffect.RaiseHaxeValue,
			targetKind: targetKind ?? OcamlControlTargetKind.HaxeExceptionChannel,
			targetId: targetId ?? OcamlControlPlan.HAXE_EXCEPTION_CHANNEL_ID,
			payload: {
				inputSemanticTypeId: semanticTypeId,
				inputCarrierTypeId: carrierTypeId,
				inputRepresentationId: representationId,
				signalCarrierTypeId: "Obj.t",
				outputSemanticTypeId: outputSemanticType,
				outputCarrierTypeId: outputCarrierTypeId,
				outputRepresentationId: outputRepresentationId,
				representationRevision: representedArray ? "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" : null,
				arrayDescriptorId: representedArray ? 'represented-array:$semanticTypeId' : null,
				arrayDescriptorRevision: representedArray ? "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" : null,
				conversion: selectedConversion,
				proofId: selectedProofId,
				proofClaim: proof,
				nominalRepresentation: null
			},
			runtimeTags: runtimeTags ?? OcamlControlPlan.expectedThrowTags(semanticTypeId, false, directEnum, false, representedArray),
			runtimeTagPolicy: runtimeTagPolicy ?? OcamlControlRuntimeTagPolicy.MergeDynamicWithExactRuntimeValue,
			mechanism: mechanism ?? OcamlControlTargetMechanism.RuntimeTypedHaxeExceptionSignal,
			runtimeCapabilityId: OcamlControlPlan.THROW_SIGNAL_CAPABILITY_ID,
			profileEligibility: ["metal", "portable"],
			reason: 'fixture exact-$semanticTypeId value enters the Haxe exception channel',
			proofId: selectedProofId,
			proofClaim: proof,
			functionId: FUNCTION_ID,
			programRevision: "program:control-fixture",
			bodyRevision: "body:control-fixture",
			pipelineRevision: "typed-ocaml-function-plan-v33"
		};
	}

	static function catchClause(id:String, min:Int, order:Int, variableName:String, semanticTypeId:String, ?runtimeTag:String,
			?conversion:OcamlCatchPayloadConversion, ?bodyResultPolicy:OcamlCatchBranchResultPolicy):OcamlCatchClauseDecision {
		final exact = semanticTypeId != "Dynamic";
		final carrier = switch (semanticTypeId) {
			case "Int": "int";
			case "Float": "float";
			case "Bool": "bool";
			case "String": "string";
			case "Dynamic": "Obj.t";
			case _: "unsupported";
		}
		final representation = semanticTypeId == "Dynamic" ? OcamlControlPlan.DYNAMIC_CONTROL_REPRESENTATION_ID : 'representation:$semanticTypeId:internal-value';
		final selectedConversion = conversion ?? switch (semanticTypeId) {
			case "Bool": OcamlCatchPayloadConversion.RecoverCheckedBool;
			case "Dynamic": OcamlCatchPayloadConversion.PreserveDynamicCarrier;
			case _: OcamlCatchPayloadConversion.RecoverExactValue;
		}
		return {
			id: id,
			source: {
				file: "test/oracle/control/Main.hx",
				min: min,
				max: min + 8
			},
			order: order,
			variableName: variableName,
			localId: LexicalLocalIdentityPlan.ID_PREFIX + Sha256.encode(id),
			semanticTypeId: semanticTypeId,
			signalCarrierTypeId: "Obj.t",
			outputCarrierTypeId: carrier,
			outputRepresentationId: representation,
			matchPolicy: exact ? OcamlCatchMatchPolicy.ExactRuntimeTag : OcamlCatchMatchPolicy.MatchAll,
			runtimeTag: exact ? (runtimeTag ?? semanticTypeId) : runtimeTag,
			conversion: selectedConversion,
			nominalRepresentation: null,
			bodyResultPolicy: bodyResultPolicy ?? OcamlCatchBranchResultPolicy.PreserveTypedResult,
			effects: [
				OcamlCatchEffect.SelectFirstMatchingClause,
				OcamlCatchEffect.BindCatchVariable,
				OcamlCatchEffect.ExecuteCatchBody
			],
			proofId: OcamlControlPlan.REPRESENTED_VALUE_CATCH_PROOF_ID,
			proofClaim: 'fixture exact-$semanticTypeId catch clause',
			functionId: FUNCTION_ID,
			programRevision: "program:control-fixture",
			bodyRevision: "body:control-fixture",
			pipelineRevision: "typed-ocaml-function-plan-v33"
		};
	}

	/** Builds the sealed native-variant contract used by an ordinary Haxe enum catch. */
	static function enumCatchClause(id:String, min:Int, order:Int, variableName:String, semanticTypeId:String):OcamlCatchClauseDecision {
		final clause = catchClause(id, min, order, variableName, semanticTypeId);
		Reflect.setField(clause, "outputCarrierTypeId", OcamlEnumDynamicCarrier.CARRIER_MODEL + ":" + semanticTypeId);
		Reflect.setField(clause, "outputRepresentationId", OcamlControlPlan.enumCatchRepresentationId(semanticTypeId));
		Reflect.setField(clause, "conversion", OcamlCatchPayloadConversion.RecoverEnumValue);
		return clause;
	}

	/** Builds the private exception carrier for one generated class hierarchy. */
	static function runtimeClassThrowDecision(id:String, min:Int, semanticTypeId:String):OcamlControlDecision {
		final decision = throwDecision(id, min, semanticTypeId);
		final payload = decision.payload;
		if (payload == null)
			throw "The runtime-class throw fixture lost its payload";
		final carrierTypeId = OcamlControlPlan.RUNTIME_CLASS_CARRIER_PREFIX + semanticTypeId;
		final representationId = OcamlControlPlan.RUNTIME_CLASS_THROW_CONTROL_REPRESENTATION_PREFIX + semanticTypeId;
		Reflect.setField(payload, "inputCarrierTypeId", carrierTypeId);
		Reflect.setField(payload, "outputCarrierTypeId", carrierTypeId);
		Reflect.setField(payload, "inputRepresentationId", representationId);
		Reflect.setField(payload, "outputRepresentationId", representationId);
		Reflect.setField(payload, "conversion", OcamlControlPayloadConversion.BoxRuntimeClassThrowCarrier);
		Reflect.setField(payload, "proofId", OcamlControlPlan.RUNTIME_CLASS_THROW_PROOF_ID);
		Reflect.setField(decision, "runtimeTags", ["Dynamic"]);
		Reflect.setField(decision, "proofId", OcamlControlPlan.RUNTIME_CLASS_THROW_PROOF_ID);
		return decision;
	}

	/** Builds the checked catch-side carrier for one generated class hierarchy. */
	static function runtimeClassCatchClause(id:String, min:Int, order:Int, variableName:String, semanticTypeId:String):OcamlCatchClauseDecision {
		final clause = catchClause(id, min, order, variableName, semanticTypeId);
		Reflect.setField(clause, "outputCarrierTypeId", OcamlControlPlan.RUNTIME_CLASS_CARRIER_PREFIX + semanticTypeId);
		Reflect.setField(clause, "outputRepresentationId", OcamlControlPlan.RUNTIME_CLASS_CATCH_CONTROL_REPRESENTATION_PREFIX + semanticTypeId);
		Reflect.setField(clause, "conversion", OcamlCatchPayloadConversion.RecoverRuntimeClassValue);
		return clause;
	}

	/**
		Builds a class catch whose target record layout was fixed by whole-program planning.

		This is the focused equivalent of `haxe.io.Eof` in the portable fixture. The
		layout digest makes a stale module or target type fail before syntax can bind
		the catch variable.
	**/
	static function nominalCatchClause(id:String, min:Int, order:Int, variableName:String, semanticTypeId:String):OcamlCatchClauseDecision {
		final clause = catchClause(id, min, order, variableName, semanticTypeId);
		final layoutRevision = "sha256:" + StringTools.lpad("", "e", 64);
		Reflect.setField(clause, "outputCarrierTypeId", "t");
		Reflect.setField(clause, "outputRepresentationId", 'representation:$semanticTypeId:internal-value');
		Reflect.setField(clause, "conversion", OcamlCatchPayloadConversion.RecoverNominalValue);
		Reflect.setField(clause, "nominalRepresentation", {
			targetModuleName: "Fixture_Eof",
			targetTypeName: "t",
			layoutRevision: layoutRevision,
			representationProofId: "whole-program-monomorphic-nominal-record-v1:" + layoutRevision
		});
		return clause;
	}

	/**
		Builds the dedicated control-only contract for Haxe exception wrappers.

		This intentionally does not claim that the program-wide representation
		model knows either class layout. The catch boundary only promises how an
		existing wrapper is preserved or a non-wrapper payload is wrapped once.
	**/
	static function haxeExceptionCatchClause(id:String, min:Int, order:Int, variableName:String, valueException:Bool):OcamlCatchClauseDecision {
		final semanticTypeId = valueException ? "haxe.ValueException" : "haxe.Exception";
		return {
			id: id,
			source: {
				file: "test/oracle/control/Main.hx",
				min: min,
				max: min + 8
			},
			order: order,
			variableName: variableName,
			localId: LexicalLocalIdentityPlan.ID_PREFIX + Sha256.encode(id),
			semanticTypeId: semanticTypeId,
			signalCarrierTypeId: "Obj.t",
			outputCarrierTypeId: valueException ? "Haxe_ValueException.t" : "Haxe_Exception.t",
			outputRepresentationId: valueException ? OcamlControlPlan.HAXE_VALUE_EXCEPTION_CONTROL_REPRESENTATION_ID : OcamlControlPlan.HAXE_EXCEPTION_CONTROL_REPRESENTATION_ID,
			matchPolicy: valueException ? OcamlCatchMatchPolicy.MatchHaxeValueException : OcamlCatchMatchPolicy.MatchHaxeException,
			runtimeTag: null,
			conversion: valueException ? OcamlCatchPayloadConversion.PreserveOrWrapHaxeValueException : OcamlCatchPayloadConversion.PreserveOrWrapHaxeException,
			nominalRepresentation: null,
			bodyResultPolicy: OcamlCatchBranchResultPolicy.PreserveTypedResult,
			effects: [
				OcamlCatchEffect.SelectFirstMatchingClause,
				OcamlCatchEffect.BindCatchVariable,
				OcamlCatchEffect.ExecuteCatchBody
			],
			proofId: OcamlControlPlan.REPRESENTED_VALUE_CATCH_PROOF_ID,
			proofClaim: 'fixture $semanticTypeId catch-wrapper control contract',
			functionId: FUNCTION_ID,
			programRevision: "program:control-fixture",
			bodyRevision: "body:control-fixture",
			pipelineRevision: "typed-ocaml-function-plan-v33"
		};
	}

	static function catchChain(id:String, clauses:Array<OcamlCatchClauseDecision>, ?bodyRevision:String,
			?tryBodyResultPolicy:OcamlCatchBranchResultPolicy):OcamlCatchChainDecision {
		return {
			id: id,
			source: {
				file: "test/oracle/control/Main.hx",
				min: 300,
				max: 380
			},
			clauses: clauses,
			tryBodyResultPolicy: tryBodyResultPolicy ?? OcamlCatchBranchResultPolicy.PreserveTypedResult,
			inputChannels: [
				OcamlCatchInputChannel.HaxeExceptionSignal,
				OcamlCatchInputChannel.TargetNativeException
			],
			targetNativeRuntimeTags: ["OcamlExn"],
			haxeUnmatchedPolicy: OcamlCatchUnmatchedPolicy.RethrowHaxeExceptionSignal,
			targetNativeUnmatchedPolicy: OcamlCatchUnmatchedPolicy.ReraiseTargetNativeException,
			privateControlPolicy: OcamlCatchPrivateControlPolicy.PropagatePrivateControlSignals,
			runtimeCapabilityId: OcamlControlPlan.CATCH_SIGNAL_CAPABILITY_ID,
			profileEligibility: ["metal", "portable"],
			reason: "fixture exact primitive catch chain",
			proofId: OcamlControlPlan.REPRESENTED_VALUE_CATCH_PROOF_ID,
			proofClaim: "fixture exact primitive catch chain",
			functionId: FUNCTION_ID,
			programRevision: "program:control-fixture",
			bodyRevision: bodyRevision ?? "body:control-fixture",
			pipelineRevision: "typed-ocaml-function-plan-v33"
		};
	}

	/** Builds one exact typed-try occurrence with detached branch-result rules. */
	static function catchOccurrence(expression:TypedExpr, occurrenceId:String, source:OcamlLoweredSourceSpan, chainId:Null<String>,
			?tryBodyResultPolicy:OcamlCatchBranchResultPolicy, ?clauseBodyResultPolicies:Array<OcamlCatchBranchResultPolicy>):OcamlCatchChainOccurrence {
		final catchCount = switch (expression.expr) {
			case TTry(_, catches): catches.length;
			case _: throw "The catch occurrence fixture requires a typed try expression";
		};
		return {
			expression: expression,
			occurrenceId: occurrenceId,
			source: source,
			chainId: chainId,
			tryBodyResultPolicy: tryBodyResultPolicy ?? OcamlCatchBranchResultPolicy.PreserveTypedResult,
			clauseBodyResultPolicies: clauseBodyResultPolicies ?? [for (_ in 0...catchCount) OcamlCatchBranchResultPolicy.PreserveTypedResult]
		};
	}

	static function expectThrows(marker:String, operation:Void->Void):Void {
		try {
			operation();
		} catch (error:Dynamic) {
			final message = Std.string(error);
			if (message.indexOf(marker) < 0)
				throw 'Expected failure containing "$marker", got "$message"';
			return;
		}
		throw 'Expected failure containing "$marker"';
	}

	/** Returns one admitted exact carrier used on both sides of a fixture callable boundary. */
	static function nestedCallValue(index:Int, semanticTypeId:String = "Int"):OcamlCallValuePlan {
		final carrierTypeId = switch (semanticTypeId) {
			case "Int": "int";
			case "Bool": "bool";
			case _: throw 'The nested callable fixture does not support $semanticTypeId';
		}
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: semanticTypeId,
			inputCarrierTypeId: carrierTypeId,
			inputRepresentationId: 'representation:$semanticTypeId:internal-value',
			outputSemanticTypeId: semanticTypeId,
			outputCarrierTypeId: carrierTypeId,
			outputRepresentationId: 'representation:$semanticTypeId:internal-value',
			conversion: OcamlCallCarrierConversion.Identity,
			proofId: "identity-call-carrier-v1",
			proofClaim: 'fixture exact $semanticTypeId carrier'
		};
	}

	/** Builds a valid represented function-value boundary for registry corruption tests. */
	static function nestedBoundary(planBinding:OcamlFunctionPlanBinding, resultSemanticTypeId:String = "Int"):OcamlCallableBoundaryPlan {
		final arguments = [nestedCallValue(0)];
		final result = nestedCallValue(-1, resultSemanticTypeId);
		final proofId = OcamlCallPlan.functionValueProofId(arguments, OcamlCallResultKind.Value, result);
		return {
			id: "callable:" + planBinding.functionId,
			calleeId: "function-value:" + planBinding.functionId,
			sourceModuleId: "",
			sourceTypeName: "",
			sourceFieldName: "",
			kind: OcamlCallKind.TypedFunctionValue,
			receiver: null,
			arguments: arguments,
			resultKind: OcamlCallResultKind.Value,
			result: result,
			profileEligibility: ["metal", "portable"],
			reason: 'fixture exact $resultSemanticTypeId nested function boundary',
			proofId: proofId,
			proofClaim: 'fixture exact $resultSemanticTypeId nested function boundary',
			functionId: planBinding.functionId,
			programRevision: planBinding.programRevision,
			bodyRevision: planBinding.bodyRevision,
			pipelineRevision: planBinding.pipelineRevision
		};
	}

	/** Finds the first early return owned by a fixture function body. */
	static function firstReturn(expression:TypedExpr):TypedExpr {
		var result:Null<TypedExpr> = null;
		function visit(current:TypedExpr):Void {
			if (result != null)
				return;
			switch (current.expr) {
				case TReturn(_):
					result = current;
				case TFunction(_):
				case _:
					TypedExprTools.iter(current, visit);
			}
		}
		visit(expression);
		if (result == null)
			throw "The admitted nested-function fixture requires an early return";
		return result;
	}

	/** Finds the first nested function literal inside a typed owner body. */
	static function firstFunctionLiteral(expression:TypedExpr):TypedExpr {
		var result:Null<TypedExpr> = null;
		function visit(current:TypedExpr):Void {
			if (result != null)
				return;
			switch (current.expr) {
				case TFunction(_):
					result = current;
				case _:
					TypedExprTools.iter(current, visit);
			}
		}
		visit(expression);
		if (result == null)
			throw "The fixture owner body contains no nested function literal";
		return result;
	}

	/** Returns nested function literals in the typed tree's structural order. */
	static function functionLiterals(expression:TypedExpr):Array<TypedExpr> {
		final result:Array<TypedExpr> = [];
		function visit(current:TypedExpr):Void {
			switch (current.expr) {
				case TFunction(_):
					result.push(current);
				case _:
			}
			TypedExprTools.iter(current, visit);
		}
		visit(expression);
		return result;
	}

	/** Builds one internally consistent return-only nested plan for ownership corruption tests. */
	static function nestedReturnOnlyFixture(parent:OcamlFunctionPlanBinding, expression:TypedExpr, identities:LexicalLocalIdentityPlan,
			decisionId:String):NestedReturnOnlyFixture {
		final nestedFunction = switch (expression.expr) {
			case TFunction(tfunc): tfunc;
			case _: throw "The return-only nested fixture requires a typed function literal";
		};
		final planBinding = nestedFunctionBinding(parent, expression, identities);
		final returned = firstReturn(nestedFunction.expr);
		final source = OcamlLoweredOrigin.sourceSpan(returned.pos);
		final decision = returnDecision(decisionId, source.min, planBinding.functionId, null, null, "Int", null, null, planBinding, source);
		final controls = new OcamlControlPlan(true, true, true, planBinding, [], [decision], [], [{expression: returned, decisionId: decision.id}], [], []);
		return {
			expression: expression,
			binding: planBinding,
			plan: {
				occurrenceId: identities.requireFunctionOccurrence(expression).id,
				parentBinding: parent,
				binding: planBinding,
				callableBoundary: nestedBoundary(planBinding),
				controls: controls,
				arrayLiteralProducers: new OcamlArrayLiteralProducerPlan([]),
				arrayReads: new OcamlArrayReadPlan([]),
				arrayIterators: new OcamlArrayIteratorPlan([]),
				dynamicEquality: new OcamlDynamicEqualityPlan([]),
				imapInterfaces: emptyIMapInterfacePlan(planBinding)
			}
		};
	}

	/** Finds the first `try` node so an unadmitted catch occurrence can be indexed exactly. */
	static function firstTry(expression:TypedExpr):TypedExpr {
		var result:Null<TypedExpr> = null;
		function visit(current:TypedExpr):Void {
			if (result != null)
				return;
			switch (current.expr) {
				case TTry(_, _):
					result = current;
				case TFunction(_):
				case _:
					TypedExprTools.iter(current, visit);
			}
		}
		visit(expression);
		if (result == null)
			throw "The catch-exclusion fixture requires a typed try expression";
		return result;
	}

	public static macro function run():Expr {
		ControlRootFixture.checkAll();
		final first = returnDecision("control:return:first", 10);
		final second = returnDecision("control:return:second", 30);
		final loop = loopTarget("control-target:loop:first", 100);
		final loopBreak = loopDecision("control:break:first", 110, loop.id, OcamlControlTransferKind.Break);
		final loopContinue = loopDecision("control:continue:first", 120, loop.id, OcamlControlTransferKind.Continue);
		final forward = new OcamlControlPlan(true, true, false, binding(), [loop], [first, second, loopBreak, loopContinue]);
		final reverse = new OcamlControlPlan(true, true, false, binding(), [loop], [loopContinue, second, loopBreak, first]);
		if (forward.revision != reverse.revision)
			throw "Control-plan revision changed with input ordering";
		if (!forward.returnFamilyAdmitted
			|| !forward.loopFamilyAdmitted
			|| forward.throwFamilyAdmitted
			|| !forward.hasReturnTransfers()
			|| !forward.hasTransfersForTarget(loop.id)
			|| forward.loopTargets().length != 1
			|| forward.decisions().length != 4) {
			throw "Admitted control plan lost its sealed transfers";
		}
		if (forward.returnBoundaryDecision() == null)
			throw "Admitted control plan lost its return boundary";
		if (OcamlControlPlan.isExactNullableEnumSide("Null<Int>", "Obj.t", "representation:Null<Int>:internal-value")
			|| OcamlControlPlan.isExactNullableEnumSide("Null<Bool>", "Obj.t", "representation:Null<Bool>:internal-value")
			|| !OcamlControlPlan.isExactNullableEnumSide("Null<fixture.Signal>", "Obj.t", "representation:Null<fixture.Signal>:internal-value")) {
			throw "Nullable primitive carriers were confused with an exact nullable enum";
		}

		final copied = forward.decisions();
		copied[0].profileEligibility.push("corrupted");
		if (forward.decisions()[0].profileEligibility.length != 2)
			throw "Control decisions leaked mutable profile arrays";

		final empty = new OcamlControlPlan(true, true, true, binding(), [], []);
		if (!empty.returnFamilyAdmitted || !empty.loopFamilyAdmitted || !empty.throwFamilyAdmitted || empty.hasReturnTransfers()
			|| empty.returnBoundaryDecision() != null)
			throw "An admitted straight-line function did not retain independent empty families";
		expectThrows("control-admission:missing", () -> empty.admissionSnapshot());
		final loopOnly = new OcamlControlPlan(false, true, false, binding(), [loop], [loopBreak, loopContinue]);
		if (loopOnly.returnFamilyAdmitted
			|| !loopOnly.loopFamilyAdmitted
			|| loopOnly.throwFamilyAdmitted
			|| loopOnly.hasReturnTransfers())
			throw "Loop-family admission accidentally claimed the return family";
		final returnOnly = new OcamlControlPlan(true, false, false, binding(), [], [first, second]);
		if (!returnOnly.returnFamilyAdmitted || returnOnly.loopFamilyAdmitted || returnOnly.throwFamilyAdmitted || !returnOnly.hasReturnTransfers())
			throw "Return-family admission accidentally claimed the loop family";
		final intThrow = throwDecision("control:throw:int", 170, "Int");
		final throwOnly = new OcamlControlPlan(false, false, true, binding(), [], [intThrow]);
		if (throwOnly.returnFamilyAdmitted || throwOnly.loopFamilyAdmitted || !throwOnly.throwFamilyAdmitted || throwOnly.hasReturnTransfers()
			|| throwOnly.decisions().length != 1) {
			throw "Throw-family admission accidentally claimed or discarded another control family";
		}
		final intCatch = catchClause("control-catch-clause:int", 310, 0, "asInt", "Int");
		final floatCatch = catchClause("control-catch-clause:float", 320, 1, "asFloat", "Float");
		final boolCatch = catchClause("control-catch-clause:bool", 330, 2, "asBool", "Bool");
		final stringCatch = catchClause("control-catch-clause:string", 340, 3, "asString", "String");
		final dynamicCatch = catchClause("control-catch-clause:dynamic", 350, 4, "asDynamic", "Dynamic");
		final exactCatchChain = catchChain("control-catch-chain:exact", [intCatch, floatCatch, boolCatch, stringCatch, dynamicCatch]);
		final enumCatch = enumCatchClause("control-catch-clause:enum", 355, 0, "asSignal", "fixture.Signal");
		final nominalCatch = nominalCatchClause("control-catch-clause:nominal", 356, 0, "asEof", "fixture.Eof");
		final valueExceptionCatch = haxeExceptionCatchClause("control-catch-clause:value-exception", 350, 0, "asValueException", true);
		final exceptionCatch = haxeExceptionCatchClause("control-catch-clause:exception", 360, 1, "asException", false);
		final haxeExceptionCatchChain = catchChain("control-catch-chain:haxe-exception", [valueExceptionCatch, exceptionCatch]);
		final catchOnly = new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [exactCatchChain]);
		if (catchOnly.catchChains().length != 1 || catchOnly.catchChains()[0].clauses.length != 5)
			throw "Exact catch-chain admission lost its source-ordered clauses";
		final copiedCatchChains = catchOnly.catchChains();
		copiedCatchChains[0].clauses[0].effects.push(cast "corrupted");
		if (catchOnly.catchChains()[0].clauses[0].effects.length != 3)
			throw "Catch decisions leaked mutable clause effects";
		final legacy = OcamlControlPlan.notAdmitted(binding());
		if (legacy.returnFamilyAdmitted || legacy.loopFamilyAdmitted || legacy.throwFamilyAdmitted || legacy.hasReturnTransfers()
			|| legacy.catchChains().length != 0)
			throw "A legacy function became control-plan admitted";
		final blockedSource:OcamlLoweredSourceSpan = {file: "fixture/Main.hx", min: 400, max: 420};
		final returnBlocker = OcamlControlAdmissionContract.blocker("return-boundary-unrepresented", "control-admission:return:fixture", blockedSource,
			"anonymous{file:String,line:Int}");
		final catchBlocker = OcamlControlAdmissionContract.blocker("catch-clause-unrepresented", "control-admission:catch:fixture:clause:0", blockedSource,
			"Array<String>");
		final admission = OcamlControlAdmissionContract.create(binding(), [
			OcamlControlAdmissionContract.family(OcamlControlAdmissionFamily.Return, 2, 0, false, [returnBlocker]),
			OcamlControlAdmissionContract.family(OcamlControlAdmissionFamily.Loop, 0, 0, true, []),
			OcamlControlAdmissionContract.family(OcamlControlAdmissionFamily.Throw, 1, 1, true, [])
		], [
			{
				occurrenceId: "control-catch-occurrence:fixture",
				source: blockedSource,
				status: OcamlControlAdmissionStatus.Blocked,
				chainId: null,
				blockers: [catchBlocker]
			}
		]);
		if (OcamlControlAdmissionContract.requireFamilyByKind(admission, OcamlControlAdmissionFamily.Return).status != OcamlControlAdmissionStatus.Blocked
			|| OcamlControlAdmissionContract.requireFamilyByKind(admission, OcamlControlAdmissionFamily.Loop).status != OcamlControlAdmissionStatus.NotNeeded
			|| admission.catches.length != 1) {
			throw "Control-admission snapshot did not distinguish blocked, admitted, and unused families";
		}
		final editedBlocker = OcamlControlAdmissionContract.copySnapshot(admission);
		Reflect.setField(cast editedBlocker.families[1].blockers[0], "message", "edited explanation");
		expectThrows("invalid-blocker", () -> OcamlControlAdmissionContract.requireSnapshot(editedBlocker));
		final missingFamily = OcamlControlAdmissionContract.copySnapshot(admission);
		missingFamily.families.pop();
		expectThrows("incomplete-families", () -> OcamlControlAdmissionContract.requireSnapshot(missingFamily));
		final staleAdmission = OcamlControlAdmissionContract.copySnapshot(admission);
		Reflect.setField(cast staleAdmission, "revision", "sha256:" + StringTools.rpad("", "0", 64));
		expectThrows("stale-revision", () -> OcamlControlAdmissionContract.requireSnapshot(staleAdmission));

		OcamlControlPlan.requireDecision(returnDecision("control:return:bool", 40, null, null, null, "Bool"));
		OcamlControlPlan.requireDecision(returnDecision("control:return:string", 45, null, null, null, "String"));
		final nullableIntReturn = returnDecision("control:return:nullable-int", 46, null, null, null, "Null<Int>");
		final nullableBoolReturn = returnDecision("control:return:nullable-bool", 47, null, null, null, "Null<Bool>");
		final dynamicReturn = returnDecision("control:return:dynamic", 47, null, null, null, "Dynamic");
		OcamlControlPlan.requireDecision(nullableIntReturn);
		OcamlControlPlan.requireDecision(nullableBoolReturn);
		OcamlControlPlan.requireDecision(dynamicReturn);
		if (dynamicReturn.payload == null || !OcamlControlPlan.isAdmittedDynamicReturnPayload(dynamicReturn.payload))
			throw "Exact Dynamic return lost its carrier-preserving function boundary";
		final typedFunctionReturn = returnDecision("control:return:typed-function-result", 47, null,
			OcamlControlPayloadConversion.BoxAndRecoverTypedFunctionResult, null, "fixture.Node", "fixture.Node");
		OcamlControlPlan.requireDecision(typedFunctionReturn);
		if (typedFunctionReturn.payload == null
			|| !OcamlControlPlan.isAdmittedTypedFunctionReturnPayload(typedFunctionReturn.payload, typedFunctionReturn.functionId)) {
			throw "Typed function result return lost its exact owner-bound private crossing";
		}
		final typedDynamicBoolReturn = returnDecision("control:return:typed-dynamic-bool", 47, null,
			OcamlControlPayloadConversion.BoxBoolAndRecoverDynamicTypedFunctionResult, null, "Bool", "Dynamic");
		OcamlControlPlan.requireDecision(typedDynamicBoolReturn);
		if (typedDynamicBoolReturn.payload == null
			|| !OcamlControlPlan.isAdmittedTypedFunctionReturnPayload(typedDynamicBoolReturn.payload, typedDynamicBoolReturn.functionId)) {
			throw "Typed Dynamic function result lost its distinct Boolean carrier";
		}
		final untaggedDynamicBoolReturn = returnDecision("control:return:typed-dynamic-bool-untagged", 47, null,
			OcamlControlPayloadConversion.BoxAndRecoverTypedFunctionResult, null, "Bool", "Dynamic");
		expectThrows("incomplete typed-function", () -> OcamlControlPlan.requireDecision(untaggedDynamicBoolReturn));
		final wrongTypedInput = returnDecision("control:return:typed-wrong-input", 47, null, OcamlControlPayloadConversion.BoxAndRecoverTypedFunctionResult,
			null, "fixture.Node", "fixture.Node");
		Reflect.setField(cast wrongTypedInput.payload, "inputRepresentationId", "control-representation:typed-function-result-v1:borrowed");
		expectThrows("incomplete typed-function", () -> OcamlControlPlan.requireDecision(wrongTypedInput));
		final wrongTypedOutputCarrier = returnDecision("control:return:typed-wrong-output", 47, null,
			OcamlControlPayloadConversion.BoxAndRecoverTypedFunctionResult, null, "fixture.Node", "fixture.Node");
		Reflect.setField(cast wrongTypedOutputCarrier.payload, "outputCarrierTypeId", "Obj.t");
		expectThrows("incomplete typed-function", () -> OcamlControlPlan.requireDecision(wrongTypedOutputCarrier));
		final wrongTypedProof = returnDecision("control:return:typed-wrong-proof", 47, null, OcamlControlPayloadConversion.BoxAndRecoverTypedFunctionResult,
			null, "fixture.Node", "fixture.Node");
		Reflect.setField(cast wrongTypedProof.payload, "proofId", OcamlControlPlan.EXACT_VALUE_RETURN_PROOF_ID);
		expectThrows("incomplete typed-function", () -> OcamlControlPlan.requireDecision(wrongTypedProof));
		final nullableReturnOnly = new OcamlControlPlan(true, false, false, binding(), [], [nullableIntReturn]);
		if (nullableReturnOnly.returnBoundaryDecision()?.payload?.conversion != OcamlControlPayloadConversion.PreserveNullableCarrier)
			throw "Exact nullable return lost its carrier-preserving function boundary";
		final nullableIntConversion = returnDecision("control:return:int-to-nullable", 48, null, OcamlControlPayloadConversion.BoxExactIntToNullableCarrier,
			null, "Int", "Null<Int>");
		final nullableBoolConversion = returnDecision("control:return:bool-to-nullable", 49, null,
			OcamlControlPayloadConversion.BoxExactBoolToNullableCarrier, null, "Bool", "Null<Bool>");
		OcamlControlPlan.requireDecision(nullableIntConversion);
		OcamlControlPlan.requireDecision(nullableBoolConversion);
		final mixedNullableIntBoundary = new OcamlControlPlan(true, false, false, binding(), [], [nullableIntReturn, nullableIntConversion]);
		if (mixedNullableIntBoundary.returnBoundaryDecision()?.payload?.outputSemanticTypeId != "Null<Int>")
			throw "Compatible nullable identity and Int conversion lost their shared function boundary";
		final voidReturn = voidReturnDecision("control:return:void", 47);
		OcamlControlPlan.requireDecision(voidReturn);
		final voidReturnOnly = new OcamlControlPlan(true, false, false, binding(), [], [voidReturn]);
		if (voidReturnOnly.returnBoundaryDecision()?.mechanism != OcamlControlTargetMechanism.RuntimeVoidReturnSignal
			|| voidReturnOnly.returnBoundaryDecision()?.payload != null) {
			throw "Effect-only Void return lost its payloadless function boundary";
		}
		OcamlControlPlan.requireDecision(loopBreak);
		OcamlControlPlan.requireDecision(loopContinue);
		OcamlControlPlan.requireDecision(intThrow);
		OcamlControlPlan.requireDecision(throwDecision("control:throw:bool", 180, "Bool"));
		OcamlControlPlan.requireDecision(throwDecision("control:throw:string", 190, "String"));
		OcamlControlPlan.requireDecision(throwDecision("control:throw:nullable-int", 192, "Null<Int>"));
		OcamlControlPlan.requireDecision(throwDecision("control:throw:nullable-bool", 194, "Null<Bool>"));
		final arrayIntThrow = throwDecision("control:throw:array-int", 195, "Array<Int>");
		OcamlControlPlan.requireDecision(arrayIntThrow);
		if (arrayIntThrow.payload == null
			|| !OcamlControlPlan.isAdmittedRepresentedArrayThrowPayload(arrayIntThrow.payload)
			|| arrayIntThrow.runtimeTags.join(",") != "Dynamic,Array") {
			throw "The exact Array<Int> throw lost its sealed carrier, identity, or runtime tags";
		}
		final literalArrayThrow = throwDecision("control:throw:array-int-literal", 195, "Array<Int>");
		Reflect.setField(literalArrayThrow.payload, "arrayLiteralProducerId", "array-literal-producer:0123456789abcdef0123456789abcdef");
		Reflect.setField(literalArrayThrow.payload, "arrayLiteralProducerPlanRevision",
			"sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc");
		OcamlControlPlan.requireDecision(literalArrayThrow);
		if (literalArrayThrow.payload == null || !OcamlControlPlan.isAdmittedRepresentedArrayThrowPayload(literalArrayThrow.payload))
			throw "The direct Array<Int> literal throw lost its paired producer identity and plan revision";
		final literalStringArrayThrow = throwDecision("control:throw:array-string-literal", 195, "Array<String>");
		Reflect.setField(literalStringArrayThrow.payload, "arrayLiteralProducerId", "array-literal-producer:fedcba9876543210fedcba9876543210");
		Reflect.setField(literalStringArrayThrow.payload, "arrayLiteralProducerPlanRevision",
			"sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd");
		OcamlControlPlan.requireDecision(literalStringArrayThrow);
		if (literalStringArrayThrow.payload == null
			|| !OcamlControlPlan.isAdmittedRepresentedArrayThrowPayload(literalStringArrayThrow.payload)
			|| literalStringArrayThrow.runtimeTags.join(",") != "Dynamic,Array") {
			throw "The direct Array<String> literal throw lost its mandatory producer or represented-array tags";
		}
		OcamlControlPlan.requireDecision(throwDecision("control:throw:dynamic", 196, "Dynamic"));
		OcamlControlPlan.requireDecision(throwDecision("control:throw:haxe-exception", 197, "haxe.Exception"));
		OcamlControlPlan.requireDecision(throwDecision("control:throw:haxe-value-exception", 198, "haxe.ValueException"));
		final enumThrow = throwDecision("control:throw:enum", 199, "fixture.Signal", null, null, null, null, null, null, null, true);
		OcamlControlPlan.requireDecision(enumThrow);
		if (enumThrow.payload == null
			|| !OcamlControlPlan.isAdmittedEnumThrowPayload(enumThrow.payload)
			|| enumThrow.runtimeTags.join(",") != "Dynamic,fixture.Signal") {
			throw "The direct enum throw lost its sealed carrier or exact runtime tags";
		}
		final enumRuntimeLedger = new OcamlRuntimeRequirementLedger();
		enumRuntimeLedger.beginProgram(enumThrow.programRevision);
		OcamlEnumRuntimeRequirementRecorder.recordThrow(enumRuntimeLedger, enumThrow);
		final enumRequirements = enumRuntimeLedger.requirementsSorted();
		if (enumRequirements.length != 1
			|| enumRequirements[0].sourceId != enumThrow.id
			|| enumRequirements[0].subject.id != "fixture.Signal"
			|| enumRequirements[0].rootModules.join(",") != "HxEnum") {
			throw "The direct enum throw lost its exact source-to-HxEnum runtime requirement";
		}
		OcamlControlPlan.requireLoopTarget(loop);
		OcamlControlPlan.requireCatchChain(exactCatchChain);
		for (clause in exactCatchChain.clauses)
			OcamlControlPlan.requireCatchClause(clause);
		OcamlControlPlan.requireCatchChain(haxeExceptionCatchChain);
		for (clause in haxeExceptionCatchChain.clauses)
			OcamlControlPlan.requireCatchClause(clause);
		OcamlControlPlan.requireCatchClause(enumCatch);
		OcamlControlPlan.requireCatchClause(nominalCatch);
		final enumCatchChain = catchChain("control-catch-chain:enum", [enumCatch]);
		final enumCatchRuntimeLedger = new OcamlRuntimeRequirementLedger();
		enumCatchRuntimeLedger.beginProgram(enumCatchChain.programRevision);
		enumCatchRuntimeLedger.recordCatchChain(enumCatchChain);
		final enumCatchRequirements = enumCatchRuntimeLedger.requirementsSorted();
		final enumRecoveryRequirements = enumCatchRequirements.filter(requirement ->
			requirement.semanticCapability == OcamlEnumRuntimeRequirementRecorder.CATCH_RUNTIME_CAPABILITY);
		if (enumCatchRequirements.length != 2
			|| enumRecoveryRequirements.length != 1
			|| enumRecoveryRequirements[0].subject.id != "fixture.Signal"
			|| enumRecoveryRequirements[0].rootModules.join(",") != "HxEnum") {
			throw "An enum-only catch did not publish its exact HxEnum payload-recovery requirement";
		}

		final missingId = returnDecision("", 50);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [missingId]));

		final staleReturnTarget = returnDecision("control:return:stale-target", 60, "Other|Other::value");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [staleReturnTarget]));

		final badConversion = returnDecision("control:return:bad-conversion", 70, null, cast "identity");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [badConversion]));

		final badMechanism = returnDecision("control:return:bad-mechanism", 80, null, null, cast "catch-all");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [badMechanism]));

		final unsupportedPayload = returnDecision("control:return:unsupported-payload", 85, null, null, null, "Float");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [unsupportedPayload]));

		final mismatchedPayload = returnDecision("control:return:mismatched-payload", 87, null, null, null, "Int", "Bool");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [mismatchedPayload]));
		final boxedNullablePayload = returnDecision("control:return:boxed-nullable", 88, null, OcamlControlPayloadConversion.BoxAndRecoverExactValue, null,
			"Null<Int>");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [boxedNullablePayload]));
		final wrongNullableProof = returnDecision("control:return:nullable-proof", 89, null, null, null, "Null<Bool>", null,
			OcamlControlPlan.EXACT_VALUE_RETURN_PROOF_ID);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [wrongNullableProof]));
		final mismatchedNullablePayload = returnDecision("control:return:mismatched-nullable", 90, null, null, null, "Null<Int>", "Int");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [mismatchedNullablePayload]));
		final boxedDynamicReturn = returnDecision("control:return:boxed-dynamic", 90, null, OcamlControlPayloadConversion.BoxAndRecoverExactValue, null,
			"Dynamic");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [boxedDynamicReturn]));
		final dynamicReturnWithWrongCarrier = returnDecision("control:return:dynamic-wrong-carrier", 90, null, null, null, "Dynamic");
		Reflect.setField(dynamicReturnWithWrongCarrier.payload, "inputCarrierTypeId", "int");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [dynamicReturnWithWrongCarrier]));
		final dynamicReturnWithWrongRepresentation = returnDecision("control:return:dynamic-wrong-representation", 90, null, null, null, "Dynamic");
		Reflect.setField(dynamicReturnWithWrongRepresentation.payload, "outputRepresentationId", "representation:Dynamic:other");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [dynamicReturnWithWrongRepresentation]));
		final foreignDynamicBinding = binding("body:foreign-dynamic-return");
		final dynamicReturnWithWrongBinding = returnDecision("control:return:dynamic-wrong-binding", 90, null, null, null, "Dynamic", null, null,
			foreignDynamicBinding);
		expectThrows("stale-binding", () -> new OcamlControlPlan(true, false, false, binding(), [], [dynamicReturnWithWrongBinding]));
		final wrongDirectionalConversion = returnDecision("control:return:wrong-directional-conversion", 91, null,
			OcamlControlPayloadConversion.BoxExactBoolToNullableCarrier, null, "Int", "Null<Int>");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [wrongDirectionalConversion]));
		final wrongDirectionalOutput = returnDecision("control:return:wrong-directional-output", 92, null,
			OcamlControlPayloadConversion.BoxExactIntToNullableCarrier, null, "Int", "Null<Bool>");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [wrongDirectionalOutput]));
		final wrongDirectionalProof = returnDecision("control:return:wrong-directional-proof", 93, null,
			OcamlControlPayloadConversion.BoxExactIntToNullableCarrier, null, "Int", "Null<Int>", OcamlControlPlan.NULLABLE_CARRIER_RETURN_PROOF_ID);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [wrongDirectionalProof]));
		final payloadBearingVoid = voidReturnDecision("control:return:void-payload", 88, null, null, null, null, first.payload);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [payloadBearingVoid]));
		final wrongVoidCapability = voidReturnDecision("control:return:void-capability", 89, null, null, OcamlControlPlan.RETURN_SIGNAL_CAPABILITY_ID);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [wrongVoidCapability]));
		final wrongVoidProof = voidReturnDecision("control:return:void-proof", 90, null, null, null, OcamlControlPlan.EXACT_VALUE_RETURN_PROOF_ID);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [wrongVoidProof]));
		final wrongVoidMechanism = voidReturnDecision("control:return:void-mechanism", 91, null, OcamlControlTargetMechanism.RuntimeReturnSignal);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(true, false, false, binding(), [], [wrongVoidMechanism]));
		final mixedReturnBoundary = new OcamlControlPlan(true, false, false, binding(), [], [first, voidReturn]);
		expectThrows("conflicting-return-boundary", () -> mixedReturnBoundary.returnBoundaryDecision());
		final mixedCarrierBoundary = new OcamlControlPlan(true, false, false, binding(), [], [first, nullableIntReturn]);
		expectThrows("conflicting-return-boundary", () -> mixedCarrierBoundary.returnBoundaryDecision());
		final mixedNullableCarrierBoundary = new OcamlControlPlan(true, false, false, binding(), [], [nullableBoolReturn, nullableIntConversion]);
		expectThrows("conflicting-return-boundary", () -> mixedNullableCarrierBoundary.returnBoundaryDecision());

		final badThrowConversion = throwDecision("control:throw:bad-conversion", 200, "Int", cast "identity");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [badThrowConversion]));
		final badThrowTags = throwDecision("control:throw:bad-tags", 210, "Int", null, ["Int"]);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [badThrowTags]));
		final badThrowTagPolicy = throwDecision("control:throw:bad-tag-policy", 215, "Int", null, null, null, null, null, null,
			OcamlControlRuntimeTagPolicy.NoRuntimeTags);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [badThrowTagPolicy]));
		final badThrowTarget = throwDecision("control:throw:bad-target", 220, "Int", null, null, FUNCTION_ID, OcamlControlTargetKind.Function);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [badThrowTarget]));
		final badThrowMechanism = throwDecision("control:throw:bad-mechanism", 230, "Int", null, null, null, null, cast "catch-all");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [badThrowMechanism]));
		final unsupportedThrow = throwDecision("control:throw:unsupported", 240, "Float");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [unsupportedThrow]));
		final mismatchedThrow = throwDecision("control:throw:mismatched", 250, "Int", null, null, null, null, null, "Bool");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [mismatchedThrow]));
		final boxedNullableIntThrow = throwDecision("control:throw:boxed-nullable-int", 252, "Null<Int>",
			OcamlControlPayloadConversion.ReprAndRecoverExactValue);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [boxedNullableIntThrow]));
		final preservedNullableBoolThrow = throwDecision("control:throw:preserved-nullable-bool", 254, "Null<Bool>",
			OcamlControlPayloadConversion.PreserveNullableIntThrowCarrier);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [preservedNullableBoolThrow]));
		final boxedDynamicThrow = throwDecision("control:throw:boxed-dynamic", 255, "Dynamic", OcamlControlPayloadConversion.ReprAndRecoverExactValue);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [boxedDynamicThrow]));
		final arrayThrowWithWrongCarrier = throwDecision("control:throw:array-wrong-carrier", 255, "Array<Int>");
		Reflect.setField(arrayThrowWithWrongCarrier.payload, "inputCarrierTypeId", "Obj.t");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [arrayThrowWithWrongCarrier]));
		final arrayThrowWithWrongRepresentation = throwDecision("control:throw:array-wrong-representation", 255, "Array<Int>");
		Reflect.setField(arrayThrowWithWrongRepresentation.payload, "outputRepresentationId", "representation:Array<Int>:captured-local-storage");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [arrayThrowWithWrongRepresentation]));
		final arrayThrowWithWrongConversion = throwDecision("control:throw:array-wrong-conversion", 255, "Array<Int>",
			OcamlControlPayloadConversion.BoxNominalThrowCarrier);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [arrayThrowWithWrongConversion]));
		final arrayThrowWithWrongTags = throwDecision("control:throw:array-wrong-tags", 255, "Array<Int>", null, ["Dynamic"]);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [arrayThrowWithWrongTags]));
		final arrayThrowWithWrongProof = throwDecision("control:throw:array-wrong-proof", 255, "Array<Int>");
		Reflect.setField(arrayThrowWithWrongProof.payload, "proofId", OcamlControlPlan.EXACT_VALUE_THROW_PROOF_ID);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [arrayThrowWithWrongProof]));
		final arrayThrowWithHalfProducer = throwDecision("control:throw:array-half-producer", 255, "Array<Int>");
		Reflect.setField(arrayThrowWithHalfProducer.payload, "arrayLiteralProducerId", "array-literal-producer:0123456789abcdef0123456789abcdef");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [arrayThrowWithHalfProducer]));
		final intThrowWithArrayProducer = throwDecision("control:throw:int-array-producer", 255, "Int");
		Reflect.setField(intThrowWithArrayProducer.payload, "arrayLiteralProducerId", "array-literal-producer:0123456789abcdef0123456789abcdef");
		Reflect.setField(intThrowWithArrayProducer.payload, "arrayLiteralProducerPlanRevision",
			"sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [intThrowWithArrayProducer]));
		final stringArrayThrowWithoutProducer = throwDecision("control:throw:string-array-without-producer", 255, "Array<String>");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [stringArrayThrowWithoutProducer]));
		final stringArrayThrowWithHalfProducer = throwDecision("control:throw:string-array-half-producer", 255, "Array<String>");
		Reflect.setField(stringArrayThrowWithHalfProducer.payload, "arrayLiteralProducerId", "array-literal-producer:fedcba9876543210fedcba9876543210");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [stringArrayThrowWithHalfProducer]));
		final unsupportedBoolArrayThrow = throwDecision("control:throw:bool-array", 255, "Array<Bool>");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [unsupportedBoolArrayThrow]));
		final dynamicThrowWithProgramRepresentation = throwDecision("control:throw:dynamic-program-representation", 256, "Dynamic");
		if (dynamicThrowWithProgramRepresentation.payload == null)
			throw "The Dynamic representation-corruption fixture lost its payload";
		Reflect.setField(dynamicThrowWithProgramRepresentation.payload, "inputRepresentationId", "representation:Dynamic:internal-value");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [dynamicThrowWithProgramRepresentation]));
		final wrapperThrowWithProgramRepresentation = throwDecision("control:throw:wrapper-program-representation", 256, "haxe.ValueException");
		if (wrapperThrowWithProgramRepresentation.payload == null)
			throw "The Haxe exception-wrapper representation-corruption fixture lost its payload";
		Reflect.setField(wrapperThrowWithProgramRepresentation.payload, "inputRepresentationId", "representation:haxe.ValueException:internal-value");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [wrapperThrowWithProgramRepresentation]));
		final wrapperThrowWithNominalConversion = throwDecision("control:throw:wrapper-nominal-conversion", 256, "haxe.Exception",
			OcamlControlPayloadConversion.BoxNominalThrowCarrier);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [wrapperThrowWithNominalConversion]));
		final enumThrowWithWrongCarrier = throwDecision("control:throw:enum-wrong-carrier", 256, "fixture.Signal", null, null, null, null, null, null, null,
			true);
		Reflect.setField(enumThrowWithWrongCarrier.payload, "inputCarrierTypeId", OcamlEnumDynamicCarrier.CARRIER_MODEL + ":fixture.OtherSignal");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [enumThrowWithWrongCarrier]));
		final enumThrowWithWrongRepresentation = throwDecision("control:throw:enum-wrong-representation", 256, "fixture.Signal", null, null, null, null, null,
			null, null, true);
		Reflect.setField(enumThrowWithWrongRepresentation.payload, "inputRepresentationId", OcamlControlPlan.enumThrowRepresentationId("fixture.OtherSignal"));
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [enumThrowWithWrongRepresentation]));
		final enumThrowWithWrongTags = throwDecision("control:throw:enum-wrong-tags", 256, "fixture.Signal", null, ["Dynamic"], null, null, null, null, null,
			true);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [enumThrowWithWrongTags]));
		final enumThrowWithWrongProof = throwDecision("control:throw:enum-wrong-proof", 256, "fixture.Signal", null, null, null, null, null, null, null, true);
		Reflect.setField(enumThrowWithWrongProof.payload, "proofId", OcamlControlPlan.EXACT_VALUE_THROW_PROOF_ID);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [enumThrowWithWrongProof]));
		final enumThrowFromOtherFunction = throwDecision("control:throw:enum-other-function", 256, "fixture.Signal", null, null, null, null, null, null, null,
			true);
		Reflect.setField(enumThrowFromOtherFunction, "functionId", "Other|Other|static|function|value|generics:0|required:Int->Int");
		expectThrows("stale-binding", () -> new OcamlControlPlan(false, false, true, binding(), [], [enumThrowFromOtherFunction]));
		final enumThrowFromOtherRevision = throwDecision("control:throw:enum-other-revision", 256, "fixture.Signal", null, null, null, null, null, null, null,
			true);
		Reflect.setField(enumThrowFromOtherRevision, "pipelineRevision", "typed-ocaml-function-plan-v32");
		expectThrows("stale-binding", () -> new OcamlControlPlan(false, false, true, binding(), [], [enumThrowFromOtherRevision]));
		final runtimeClassThrow = runtimeClassThrowDecision("control:throw:runtime-class", 256, "fixture.Child");
		OcamlControlPlan.requireDecision(runtimeClassThrow);
		final runtimeClassThrowWithWrongCarrier = runtimeClassThrowDecision("control:throw:runtime-class-wrong-carrier", 256, "fixture.Child");
		Reflect.setField(runtimeClassThrowWithWrongCarrier.payload, "inputCarrierTypeId", "Obj.t");
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [runtimeClassThrowWithWrongCarrier]));
		final runtimeClassThrowWithWrongTags = runtimeClassThrowDecision("control:throw:runtime-class-wrong-tags", 256, "fixture.Child");
		Reflect.setField(runtimeClassThrowWithWrongTags, "runtimeTags", ["Dynamic", "fixture.Child"]);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, true, binding(), [], [runtimeClassThrowWithWrongTags]));
		final primitiveWithNominalProof = throwDecision("control:throw:primitive-with-nominal-proof", 257, "Int");
		final primitivePayload = primitiveWithNominalProof.payload;
		if (primitivePayload == null)
			throw "The primitive nominal-corruption fixture lost its payload";
		final fakeLayoutRevision = "sha256:" + StringTools.lpad("", "0", 64);
		Reflect.setField(primitivePayload, "nominalRepresentation", {
			targetModuleName: "Main",
			targetTypeName: "box_t",
			layoutRevision: fakeLayoutRevision,
			representationProofId: "whole-program-monomorphic-nominal-record-v1:" + fakeLayoutRevision
		});
		expectThrows("invalid proof", () -> new OcamlControlPlan(false, false, true, binding(), [], [primitiveWithNominalProof]));
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, false, false, binding(), [], [intThrow]));

		final badCatchOrder = catchChain("control-catch-chain:bad-order", [
			catchClause("control-catch-clause:bad-order:dynamic", 350, 0, "asDynamic", "Dynamic"),
			catchClause("control-catch-clause:bad-order:int", 360, 1, "asInt", "Int")
		]);
		expectThrows("invalid-catch-order", () -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [badCatchOrder]));
		final badCatchTag = catchChain("control-catch-chain:bad-tag", [catchClause("control-catch-clause:bad-tag", 350, 0, "asInt", "Int", "Bool")]);
		expectThrows("invalid-catch-clause", () -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [badCatchTag]));
		final badFloatCarrier = catchClause("control-catch-clause:bad-float-carrier", 350, 0, "asFloat", "Float");
		Reflect.setField(badFloatCarrier, "outputCarrierTypeId", "int");
		expectThrows("invalid-catch-clause",
			() -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null,
				[catchChain("control-catch-chain:bad-float-carrier", [badFloatCarrier])]));
		final badEnumCarrier = enumCatchClause("control-catch-clause:bad-enum-carrier", 351, 0, "asSignal", "fixture.Signal");
		Reflect.setField(badEnumCarrier, "outputCarrierTypeId", "Obj.t");
		expectThrows("invalid-catch-clause",
			() -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null,
				[catchChain("control-catch-chain:bad-enum-carrier", [badEnumCarrier])]));
		final badNominalLayout = nominalCatchClause("control-catch-clause:bad-nominal-layout", 352, 0, "asEof", "fixture.Eof");
		Reflect.setField(badNominalLayout.nominalRepresentation, "targetTypeName", "stale_t");
		expectThrows("invalid-catch-clause",
			() -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null,
				[catchChain("control-catch-chain:bad-nominal-layout", [badNominalLayout])]));
		final runtimeClassCatch = runtimeClassCatchClause("control-catch-clause:runtime-class", 353, 0, "asChild", "fixture.Child");
		OcamlControlPlan.requireCatchClause(runtimeClassCatch);
		final runtimeClassCatchWithWrongConversion = runtimeClassCatchClause("control-catch-clause:runtime-class-wrong-conversion", 354, 0, "asChild",
			"fixture.Child");
		Reflect.setField(runtimeClassCatchWithWrongConversion, "conversion", OcamlCatchPayloadConversion.RecoverNominalValue);
		expectThrows("invalid-catch-clause", () -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [
			catchChain("control-catch-chain:runtime-class-wrong-conversion", [runtimeClassCatchWithWrongConversion])
		]));
		final badCatchConversion = catchChain("control-catch-chain:bad-conversion", [
			catchClause("control-catch-clause:bad-conversion", 350, 0, "asBool", "Bool", null, OcamlCatchPayloadConversion.RecoverExactValue)
		]);
		expectThrows("invalid-catch-clause", () -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [badCatchConversion]));
		final badCatchBodyResult = catchChain("control-catch-chain:bad-body-result", [
			catchClause("control-catch-clause:bad-body-result", 350, 0, "asInt", "Int", null, null, cast "infer-in-printer")
		]);
		expectThrows("invalid-catch-clause", () -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [badCatchBodyResult]));
		final badTryBodyResult = catchChain("control-catch-chain:bad-try-result", [intCatch], null, cast "infer-in-printer");
		expectThrows("invalid-catch-chain", () -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [badTryBodyResult]));
		final staleCatch = catchChain("control-catch-chain:stale", [intCatch], "body:other");
		expectThrows("stale-catch-clause", () -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [staleCatch]));
		final duplicateCatchClause = catchChain("control-catch-chain:duplicate-clause", [intCatch, intCatch]);
		expectThrows("duplicate-catch-clause", () -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [duplicateCatchClause]));
		final wrongValueExceptionConversion = haxeExceptionCatchClause("control-catch-clause:value-exception-wrong-conversion", 370, 0, "asValueException",
			true);
		Reflect.setField(wrongValueExceptionConversion, "conversion", OcamlCatchPayloadConversion.PreserveOrWrapHaxeException);
		expectThrows("invalid-catch-clause", () -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null, [
			catchChain("control-catch-chain:value-exception-wrong-conversion", [wrongValueExceptionConversion])
		]));
		final taggedExceptionCatch = haxeExceptionCatchClause("control-catch-clause:exception-with-tag", 380, 0, "asException", false);
		Reflect.setField(taggedExceptionCatch, "runtimeTag", "Exception");
		expectThrows("invalid-catch-clause",
			() -> new OcamlControlPlan(false, false, false, binding(), [], [], null, null,
				[catchChain("control-catch-chain:exception-with-tag", [taggedExceptionCatch])]));
		final exceptionFirstCatch = haxeExceptionCatchClause("control-catch-clause:exception-first", 390, 0, "asException", false);
		final laterIntCatch = catchClause("control-catch-clause:int-after-exception", 400, 1, "asInt", "Int");
		OcamlControlPlan.requireCatchChain(catchChain("control-catch-chain:exception-before-int", [exceptionFirstCatch, laterIntCatch]));

		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, true, false, binding(), [loop], [first, loopBreak]));
		expectThrows("duplicate-decision", () -> new OcamlControlPlan(true, false, false, binding(), [], [first, first]));

		final sameSource = returnDecision("control:return:same-source", 10);
		expectThrows("duplicate-source-occurrence", () -> new OcamlControlPlan(true, false, false, binding(), [], [first, sameSource]));

		final typedLoop = Context.typeExpr(macro {
			while (true) {
				if (true)
					break;
				break;
			}
		});
		final typedLoops:Array<TypedExpr> = [];
		final typedBreaks:Array<TypedExpr> = [];
		function collectControlNodes(expression:TypedExpr):Void {
			switch (expression.expr) {
				case TWhile(_, _, _):
					typedLoops.push(expression);
				case TBreak:
					typedBreaks.push(expression);
				case _:
			}
			TypedExprTools.iter(expression, collectControlNodes);
		}
		collectControlNodes(typedLoop);
		if (typedLoops.length != 1 || typedBreaks.length != 2)
			throw "The same-span occurrence fixture did not produce one loop and two break nodes";
		final sameSourceBreakA = loopDecision("control:break:same-source:a", 110, loop.id, OcamlControlTransferKind.Break);
		final sameSourceBreakB = loopDecision("control:break:same-source:b", 110, loop.id, OcamlControlTransferKind.Break);
		Reflect.setField(sameSourceBreakA, "source", OcamlLoweredOrigin.sourceSpan(typedBreaks[0].pos));
		Reflect.setField(sameSourceBreakB, "source", OcamlLoweredOrigin.sourceSpan(typedBreaks[1].pos));
		final indexedSameSource = new OcamlControlPlan(false, true, false, binding(), [loop], [sameSourceBreakA, sameSourceBreakB],
			[{expression: typedLoops[0], targetId: loop.id}], [
			{expression: typedBreaks[0], decisionId: sameSourceBreakA.id},
			{expression: typedBreaks[1], decisionId: sameSourceBreakB.id}
		]);
		if (indexedSameSource.decisionFor(typedBreaks[0])?.id != sameSourceBreakA.id
			|| indexedSameSource.decisionFor(typedBreaks[1])?.id != sameSourceBreakB.id) {
			throw "The typed occurrence index collapsed distinct same-span break nodes";
		}
		expectThrows("incomplete-occurrence-index",
			() -> new OcamlControlPlan(false, true, false, binding(), [loop], [sameSourceBreakA], [{expression: typedLoops[0], targetId: loop.id}], null));
		expectThrows("missing-target-occurrence",
			() -> new OcamlControlPlan(false, true, false, binding(), [loop], [sameSourceBreakA], [],
				[{expression: typedBreaks[0], decisionId: sameSourceBreakA.id}]));
		expectThrows("missing-decision-occurrence",
			() -> new OcamlControlPlan(false, true, false, binding(), [loop], [sameSourceBreakA], [{expression: typedLoops[0], targetId: loop.id}], []));
		expectThrows("duplicate-target-occurrence", () -> new OcamlControlPlan(false, true, false, binding(), [loop], [sameSourceBreakA], [
			{expression: typedLoops[0], targetId: loop.id},
			{expression: typedLoops[0], targetId: loop.id}
		], [{expression: typedBreaks[0], decisionId: sameSourceBreakA.id}]));
		expectThrows("duplicate-decision-occurrence",
			() -> new OcamlControlPlan(false, true, false, binding(), [loop], [sameSourceBreakA], [{expression: typedLoops[0], targetId: loop.id}], [
				{expression: typedBreaks[0], decisionId: sameSourceBreakA.id},
				{expression: typedBreaks[0], decisionId: sameSourceBreakA.id}
			]));
		final ambiguousSourceBreakB = loopDecision("control:break:ambiguous-source:b", 110, loop.id, OcamlControlTransferKind.Break);
		Reflect.setField(ambiguousSourceBreakB, "source", OcamlLoweredOrigin.sourceSpan(typedBreaks[0].pos));
		expectThrows("ambiguous-decision-occurrence",
			() -> new OcamlControlPlan(false, true, false, binding(), [loop], [sameSourceBreakA, ambiguousSourceBreakB], [
				{
					expression: typedLoops[0],
					targetId: loop.id
				}
			], [
				{expression: typedBreaks[0], decisionId: sameSourceBreakA.id},
				{expression: typedBreaks[0], decisionId: ambiguousSourceBreakB.id}
			]));

		final typedReturnsRoot = Context.typeExpr(macro function():Int {
			if (true)
				return 1;
			return 2;
		});
		final typedReturns:Array<TypedExpr> = [];
		function collectReturnNodes(expression:TypedExpr):Void {
			switch (expression.expr) {
				case TReturn(_):
					typedReturns.push(expression);
				case _:
			}
			TypedExprTools.iter(expression, collectReturnNodes);
		}
		collectReturnNodes(typedReturnsRoot);
		if (typedReturns.length != 2)
			throw "The exact return occurrence fixture did not produce two return nodes";
		final sameSourceReturnA = returnDecision("control:return:same-source:a", 210);
		final sameSourceReturnB = returnDecision("control:return:same-source:b", 210);
		Reflect.setField(sameSourceReturnA, "source", OcamlLoweredOrigin.sourceSpan(typedReturns[0].pos));
		Reflect.setField(sameSourceReturnB, "source", OcamlLoweredOrigin.sourceSpan(typedReturns[1].pos));
		final indexedReturns = new OcamlControlPlan(true, false, false, binding(), [], [sameSourceReturnA, sameSourceReturnB], [], [
			{expression: typedReturns[0], decisionId: sameSourceReturnA.id},
			{expression: typedReturns[1], decisionId: sameSourceReturnB.id}
		]);
		if (indexedReturns.decisionFor(typedReturns[0])?.id != sameSourceReturnA.id
			|| indexedReturns.decisionFor(typedReturns[1])?.id != sameSourceReturnB.id) {
			throw "The typed occurrence index collapsed distinct same-span return nodes";
		}

		final typedThrowsRoot = Context.typeExpr(macro {
			if (true)
				throw 1;
			throw 2;
		});
		final typedThrows:Array<TypedExpr> = [];
		function collectThrowNodes(expression:TypedExpr):Void {
			switch (expression.expr) {
				case TThrow(_):
					typedThrows.push(expression);
				case _:
			}
			TypedExprTools.iter(expression, collectThrowNodes);
		}
		collectThrowNodes(typedThrowsRoot);
		if (typedThrows.length != 2)
			throw "The exact throw occurrence fixture did not produce two throw nodes";
		final sameSourceThrowA = throwDecision("control:throw:same-source:a", 260, "Int");
		final sameSourceThrowB = throwDecision("control:throw:same-source:b", 260, "Int");
		Reflect.setField(sameSourceThrowA, "source", OcamlLoweredOrigin.sourceSpan(typedThrows[0].pos));
		Reflect.setField(sameSourceThrowB, "source", OcamlLoweredOrigin.sourceSpan(typedThrows[1].pos));
		final indexedThrows = new OcamlControlPlan(false, false, true, binding(), [], [sameSourceThrowA, sameSourceThrowB], [], [
			{expression: typedThrows[0], decisionId: sameSourceThrowA.id},
			{expression: typedThrows[1], decisionId: sameSourceThrowB.id}
		]);
		if (indexedThrows.decisionFor(typedThrows[0])?.id != sameSourceThrowA.id
			|| indexedThrows.decisionFor(typedThrows[1])?.id != sameSourceThrowB.id) {
			throw "The typed occurrence index collapsed distinct same-span throw nodes";
		}

		// The Haxe type remains nullable while the target uses its sentinel-aware
		// String carrier. Source lookup must accept that exact type and reject an
		// unrelated operand even when the source location and decision are reused.
		final nullableThrowRoot = Context.typeExpr(macro {
			final value:Null<String> = "message";
			throw value;
		});
		final nullableThrowBinding = binding("body:nullable-string-throw");
		final nullableThrowRepresentations = new OcamlRepresentationRegistry();
		nullableThrowRepresentations.beginProgram(nullableThrowBinding.programRevision);
		final nullableThrowIdentities = LexicalLocalIdentityPlan.build(nullableThrowBinding.functionId, nullableThrowRoot);
		final nullableThrowPlan = new OcamlControlPlanner(nullableThrowRepresentations, new OcamlLocalRepresentationPlan([]), nullableThrowBinding,
			nullableThrowIdentities).plan(nullableThrowRoot, null);
		final nullableThrow = switch (nullableThrowRoot.expr) {
			case TBlock(expressions): expressions[expressions.length - 1];
			case _: throw "Expected a nullable-string throw block";
		};
		final nullableDecision = nullableThrowPlan.decisionFor(nullableThrow);
		if (!nullableThrowPlan.throwFamilyAdmitted
			|| nullableDecision == null
			|| nullableDecision.payload == null
			|| nullableDecision.payload.inputSemanticTypeId != "String"
			|| nullableDecision.payload.inputCarrierTypeId != "string"
			|| nullableDecision.payload.conversion != OcamlControlPayloadConversion.ReprAndRecoverExactValue
			|| nullableDecision.runtimeTags.join(",") != "Dynamic") {
			throw "Nullable-string throws did not select the existing value-sensitive String crossing";
		}
		final nullableOperand = switch (nullableThrow.expr) {
			case TThrow(value): value;
			case _: throw "Expected a nullable-string throw";
		};
		if (!OcamlRepresentationRegistry.isExactNullString(nullableOperand.t))
			throw "The nullable-string throw fixture lost its Haxe type";
		final wrongOperand:TypedExpr = {expr: nullableOperand.expr, t: Context.getType("Int"), pos: nullableOperand.pos};
		final wrongThrow:TypedExpr = {expr: TThrow(wrongOperand), t: nullableThrow.t, pos: nullableThrow.pos};
		final wrongSourcePlan = new OcamlControlPlan(false, true, true, nullableThrowBinding, [], [nullableDecision], [],
			[{expression: wrongThrow, decisionId: nullableDecision.id}]);
		if (wrongSourcePlan.decisionFor(wrongThrow) != null)
			throw "A String throw decision accepted an Int operand at the same location";
		final missingThrowPlan = new OcamlControlPlan(false, true, true, nullableThrowBinding, [], [], [], []);
		if (missingThrowPlan.decisionFor(nullableThrow) != null)
			throw "A nullable-string throw fabricated a missing decision";
		expectThrows("binding", () -> new OcamlControlPlan(false, true, true, binding("body:stale-nullable-string"), [], [nullableDecision]));
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, true, true, binding(), [], [
			throwDecision("control:throw:nullable-wrong-tags", 260, "String", null, ["Dynamic", "String"])
		]));
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, true, true, binding(), [], [
			throwDecision("control:throw:nullable-wrong-carrier", 260, "String", null, null, null, null, null, "Dynamic")
		]));

		final typedAnonymousThrowRoot = Context.typeExpr(macro {
			final value:{p:String, s:Bool} = {p: "token", s: true};
			throw value;
		});
		final anonymousThrowBinding = binding("body:anonymous-throw");
		final anonymousThrowRepresentations = new OcamlRepresentationRegistry();
		anonymousThrowRepresentations.beginProgram(anonymousThrowBinding.programRevision);
		final anonymousThrowIdentities = LexicalLocalIdentityPlan.build(anonymousThrowBinding.functionId, typedAnonymousThrowRoot);
		final anonymousThrowPlan = new OcamlControlPlanner(anonymousThrowRepresentations, new OcamlLocalRepresentationPlan([]), anonymousThrowBinding,
			anonymousThrowIdentities).plan(typedAnonymousThrowRoot, null);
		final anonymousThrowDecision = Lambda.find(anonymousThrowPlan.decisions(), decision -> decision.kind == OcamlControlTransferKind.Throw);
		if (!anonymousThrowPlan.throwFamilyAdmitted
			|| anonymousThrowDecision == null
			|| anonymousThrowDecision.payload == null
			|| anonymousThrowDecision.payload.inputSemanticTypeId != "anonymous{p:String,s:Bool}"
			|| anonymousThrowDecision.payload.conversion != OcamlControlPayloadConversion.PreserveAnonymousThrowCarrier
			|| anonymousThrowDecision.payload.proofId != OcamlControlPlan.ANONYMOUS_CARRIER_THROW_PROOF_ID
			|| !OcamlControlPlan.isAdmittedAnonymousThrowPayload(anonymousThrowDecision.payload)) {
			throw "The typed anonymous-object throw lost its sealed Obj.t exception crossing";
		}

		final typedNullThrowRoot = Context.typeExpr(macro throw null);
		final nestedThrowRoot = Context.typeExpr(macro throw {message: "failure", detail: {code: 7}});
		final nestedThrowBinding = binding("body:opaque-anonymous-throw");
		final nestedThrowRepresentations = new OcamlRepresentationRegistry();
		nestedThrowRepresentations.beginProgram(nestedThrowBinding.programRevision);
		final nestedThrowIdentities = LexicalLocalIdentityPlan.build(nestedThrowBinding.functionId, nestedThrowRoot);
		final nestedThrowPlan = new OcamlControlPlanner(nestedThrowRepresentations, new OcamlLocalRepresentationPlan([]), nestedThrowBinding,
			nestedThrowIdentities).plan(nestedThrowRoot, null);
		final nestedThrowDecision = nestedThrowPlan.decisionFor(nestedThrowRoot);
		if (!nestedThrowPlan.throwFamilyAdmitted
			|| nestedThrowDecision == null
			|| nestedThrowDecision.payload == null
			|| !OcamlControlPlan.isAdmittedOpaqueAnonymousThrowPayload(nestedThrowDecision.payload))
			throw "Nested objects require their own opaque exception proof";
		expectThrows("binding", () -> new OcamlControlPlan(false, true, true, binding("body:stale-opaque"), [], [nestedThrowDecision]));
		// Changing the final typed input must invalidate its occurrence-bound proof.
		switch (nestedThrowRoot.expr) {
			case TThrow(value):
				final originalType = value.t;
				value.t = Context.typeof(macro {other: {code: 8}});
				if (nestedThrowPlan.decisionFor(nestedThrowRoot) != null)
					throw "An opaque throw proof survived a changed source type";
				value.t = originalType;
				if (nestedThrowPlan.decisionFor(nestedThrowRoot) == null)
					throw "The restored throw input lost its original proof";
			case _:
				throw "Expected a typed throw fixture";
		}
		// Deliberately corrupt immutable evidence at the adversarial test boundary.
		Reflect.setField(nestedThrowDecision.payload, "inputCarrierTypeId", "int");
		expectThrows("invalid-plan", () -> OcamlControlPlan.requireDecision(nestedThrowDecision));
		Reflect.setField(nestedThrowDecision.payload, "inputCarrierTypeId", "Obj.t");
		Reflect.setField(nestedThrowDecision.payload, "conversion", OcamlControlPayloadConversion.PreserveDynamicThrowCarrier);
		expectThrows("invalid-plan", () -> OcamlControlPlan.requireDecision(nestedThrowDecision));
		Reflect.setField(nestedThrowDecision.payload, "conversion", OcamlControlPayloadConversion.PreserveOpaqueAnonymousThrowCarrier);
		Reflect.setField(nestedThrowDecision.payload, "proofId", OcamlControlPlan.DYNAMIC_THROW_PROOF_ID);
		expectThrows("invalid proof", () -> OcamlControlPlan.requireDecision(nestedThrowDecision));
		for (excluded in [
			Context.typeof(macro 7),
			Context.getType("sys.FileStat"),
			Context.typeof(macro {key: "a", value: 7}),
			Context.typeof(macro {
				hasNext: function() return true,
				next: function() return 7
			})
		]) {
			if (reflaxe.ocaml.lowered.OcamlAnonymousThrowCarrier.semanticTypeId(excluded) != null)
				throw "Opaque exception transport admitted a non-container representation";
		}
		final nullThrowBinding = binding("body:null-literal-throw");
		final nullThrowRepresentations = new OcamlRepresentationRegistry();
		nullThrowRepresentations.beginProgram(nullThrowBinding.programRevision);
		final nullThrowIdentities = LexicalLocalIdentityPlan.build(nullThrowBinding.functionId, typedNullThrowRoot);
		final nullThrowPlan = new OcamlControlPlanner(nullThrowRepresentations, new OcamlLocalRepresentationPlan([]), nullThrowBinding,
			nullThrowIdentities).plan(typedNullThrowRoot, null);
		final nullThrowDecision = Lambda.find(nullThrowPlan.decisions(), decision -> decision.kind == OcamlControlTransferKind.Throw);
		if (!nullThrowPlan.throwFamilyAdmitted
			|| nullThrowDecision == null
			|| nullThrowDecision.payload == null
			|| nullThrowDecision.payload.inputSemanticTypeId != "Dynamic"
			|| nullThrowDecision.payload.inputRepresentationId != OcamlControlPlan.NULL_LITERAL_THROW_CONTROL_REPRESENTATION_ID
			|| nullThrowDecision.payload.conversion != OcamlControlPayloadConversion.PreserveNullLiteralThrowCarrier
			|| nullThrowDecision.payload.proofId != OcamlControlPlan.NULL_LITERAL_THROW_PROOF_ID
			|| !OcamlControlPlan.isAdmittedNullLiteralThrowPayload(nullThrowDecision.payload)
			|| OcamlControlPlan.isAdmittedDynamicThrowPayload(nullThrowDecision.payload)) {
			throw "The direct null literal lost its distinct sealed Dynamic-only exception crossing";
		}

		final typedEnumThrowRoot = Context.typeExpr(macro throw haxe.io.Error.Blocked);
		final typedEnumThrows:Array<TypedExpr> = [];
		function collectEnumThrowNodes(expression:TypedExpr):Void {
			switch (expression.expr) {
				case TThrow(_):
					typedEnumThrows.push(expression);
				case _:
			}
			TypedExprTools.iter(expression, collectEnumThrowNodes);
		}
		collectEnumThrowNodes(typedEnumThrowRoot);
		if (typedEnumThrows.length != 1)
			throw "The direct enum throw occurrence fixture did not produce one throw node";
		final sourceBoundEnumThrow = throwDecision("control:throw:enum-source-bound", 270, "haxe.io.Error", null, null, null, null, null, null, null, true);
		Reflect.setField(sourceBoundEnumThrow, "source", OcamlLoweredOrigin.sourceSpan(typedEnumThrows[0].pos));
		final indexedEnumThrow = new OcamlControlPlan(false, false, true, binding(), [], [sourceBoundEnumThrow], [],
			[{expression: typedEnumThrows[0], decisionId: sourceBoundEnumThrow.id}]);
		if (indexedEnumThrow.decisionFor(typedEnumThrows[0])?.id != sourceBoundEnumThrow.id)
			throw "The direct enum throw lost its exact source-bound typed occurrence";
		final wrongEnumThrow = throwDecision("control:throw:enum-wrong-type", 275, "fixture.Signal", null, null, null, null, null, null, null, true);
		Reflect.setField(wrongEnumThrow, "source", OcamlLoweredOrigin.sourceSpan(typedEnumThrows[0].pos));
		final wrongEnumPlan = new OcamlControlPlan(false, false, true, binding(), [], [wrongEnumThrow], [],
			[{expression: typedEnumThrows[0], decisionId: wrongEnumThrow.id}]);
		if (wrongEnumPlan.decisionFor(typedEnumThrows[0]) != null)
			throw "A direct enum throw accepted a sealed decision for another enum type";
		final wrongSourceEnumThrow = throwDecision("control:throw:enum-wrong-source", 280, "haxe.io.Error", null, null, null, null, null, null, null, true);
		final actualEnumSource = OcamlLoweredOrigin.sourceSpan(typedEnumThrows[0].pos);
		Reflect.setField(wrongSourceEnumThrow, "source", {
			file: actualEnumSource.file,
			min: actualEnumSource.min + 1,
			max: actualEnumSource.max + 1
		});
		expectThrows("stale-decision-source",
			() -> new OcamlControlPlan(false, false, true, binding(), [], [wrongSourceEnumThrow], [],
				[{expression: typedEnumThrows[0], decisionId: wrongSourceEnumThrow.id}]));

		final typedCatchRoot = Context.typeExpr(macro try {
			throw true;
		} catch (asInt:Int) {
			Sys.println(Std.string(asInt));
		} catch (asFloat:Float) {
			Sys.println(Std.string(asFloat));
		} catch (asBool:Bool) {
			Sys.println(Std.string(asBool));
		} catch (asString:String) {
			Sys.println(Std.string(asString));
		} catch (asDynamic:Dynamic) {
			Sys.println(Std.string(asDynamic));
		});
		final typedTries:Array<TypedExpr> = [];
		function collectTryNodes(expression:TypedExpr):Void {
			switch (expression.expr) {
				case TTry(_, _):
					typedTries.push(expression);
				case _:
			}
			TypedExprTools.iter(expression, collectTryNodes);
		}
		collectTryNodes(typedCatchRoot);
		if (typedTries.length != 1)
			throw "The exact catch occurrence fixture did not produce one typed try";
		final typedCatchSource:OcamlLoweredSourceSpan = {
			file: "test/oracle/control/Main.hx",
			min: 300,
			max: 380
		};
		final exactCatchPolicies = exactCatchChain.clauses.map(clause -> clause.bodyResultPolicy);
		final indexedCatch = new OcamlControlPlan(false, false, false, binding(), [], [], [], [], [exactCatchChain], [
			catchOccurrence(typedTries[0], "control-catch-occurrence:exact", typedCatchSource, exactCatchChain.id, exactCatchChain.tryBodyResultPolicy,
				exactCatchPolicies)
		]);
		if (!indexedCatch.hasCatchDispositionFor(typedTries[0]) || indexedCatch.catchChainFor(typedTries[0])?.id != exactCatchChain.id)
			throw "The typed catch occurrence did not resolve its exact source-ordered chain";
		final exactResults = indexedCatch.catchBranchResultDispositionFor(typedTries[0]);
		if (exactResults.clauseBodyResultPolicies.length != exactCatchChain.clauses.length
			|| exactResults.tryBodyResultPolicy != exactCatchChain.tryBodyResultPolicy)
			throw "The typed catch occurrence lost its branch-result policies";
		expectThrows("stale-catch-result-policy", () -> new OcamlControlPlan(false, false, false, binding(), [], [], [], [], [exactCatchChain], [
			catchOccurrence(typedTries[0], "control-catch-occurrence:stale-results", typedCatchSource, exactCatchChain.id,
				OcamlCatchBranchResultPolicy.DiscardCompletedValueToUnit, exactCatchPolicies)
		]));
		expectThrows("invalid-catch-occurrence", () -> new OcamlControlPlan(false, false, false, binding(), [], [], [], [], [], [
			catchOccurrence(typedTries[0], "control-catch-occurrence:missing-results", typedCatchSource, null,
				OcamlCatchBranchResultPolicy.PreserveTypedResult, [])
		]));
		final indexedUnadmittedCatch = new OcamlControlPlan(false, false, false, binding(), [], [], [], [], [], [
			catchOccurrence(typedTries[0], "control-catch-occurrence:unadmitted", typedCatchSource, null,
				OcamlCatchBranchResultPolicy.DiscardCompletedValueToUnit, [
					for (_ in 0...exactCatchChain.clauses.length)
						OcamlCatchBranchResultPolicy.DiscardCompletedValueToUnit
				])
		]);
		if (!indexedUnadmittedCatch.hasCatchDispositionFor(typedTries[0]) || indexedUnadmittedCatch.catchChainFor(typedTries[0]) != null)
			throw "An explicitly unadmitted catch occurrence became an admitted chain";
		final unadmittedResults = indexedUnadmittedCatch.catchBranchResultDispositionFor(typedTries[0]);
		if (unadmittedResults.tryBodyResultPolicy != OcamlCatchBranchResultPolicy.DiscardCompletedValueToUnit
			|| Lambda.exists(unadmittedResults.clauseBodyResultPolicies, policy -> policy != OcamlCatchBranchResultPolicy.DiscardCompletedValueToUnit))
			throw "An explicitly unadmitted catch occurrence lost its typed Void result policies";
		expectThrows("missing-catch-occurrence", () -> new OcamlControlPlan(false, false, false, binding(), [], [], [], [], [exactCatchChain], [
			catchOccurrence(typedTries[0], "control-catch-occurrence:unadmitted-only", typedCatchSource, null)
		]));
		expectThrows("duplicate-catch-occurrence", () -> new OcamlControlPlan(false, false, false, binding(), [], [], [], [], [exactCatchChain], [
			catchOccurrence(typedTries[0], "control-catch-occurrence:duplicate", typedCatchSource, exactCatchChain.id, exactCatchChain.tryBodyResultPolicy,
				exactCatchPolicies),
			catchOccurrence(typedTries[0], "control-catch-occurrence:duplicate", typedCatchSource, exactCatchChain.id, exactCatchChain.tryBodyResultPolicy,
				exactCatchPolicies)
		]));
		expectThrows("missing-catch-occurrence", () -> new OcamlControlPlan(false, false, false, binding(), [], [], [], [], [], [
			catchOccurrence(typedTries[0], "control-catch-occurrence:missing-chain", typedCatchSource, "control-catch-chain:missing")
		]));

		expectThrows("missing-target", () -> new OcamlControlPlan(false, true, false, binding(), [], [loopBreak]));
		final wrongTargetKind = loopDecision("control:break:wrong-kind", 130, loop.id, OcamlControlTransferKind.Break, OcamlControlTargetKind.Function);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, true, false, binding(), [loop], [wrongTargetKind]));
		final payloadBearingLoop = loopDecision("control:break:payload", 140, loop.id, OcamlControlTransferKind.Break, null, first.payload);
		expectThrows("invalid-plan", () -> new OcamlControlPlan(false, true, false, binding(), [loop], [payloadBearingLoop]));
		final staleLoop = loopTarget("control-target:loop:stale", 150, null, "body:other");
		expectThrows("stale-target", () -> new OcamlControlPlan(false, true, false, binding(), [staleLoop], []));
		final duplicateLoop = loopTarget(loop.id, 160);
		expectThrows("duplicate-target", () -> new OcamlControlPlan(false, true, false, binding(), [loop, duplicateLoop], []));
		final sameLoopSource = loopTarget("control-target:loop:same-source", 100);
		expectThrows("duplicate-target-source", () -> new OcamlControlPlan(false, true, false, binding(), [loop, sameLoopSource], []));

		expectThrows("stale-plan", () -> forward.requirePlanBinding(binding("body:other")));

		final nestedRegistry = new OcamlFunctionPlanRegistry();
		nestedRegistry.beginProgram("program:nested-catalog-fixture");
		final nestedParent:OcamlFunctionPlanBinding = {
			functionId: "Main|Main|static|function|nestedOwner|generics:0|->Int",
			programRevision: "program:nested-catalog-fixture",
			bodyRevision: "0:nested-parent-body",
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
		final otherParent:OcamlFunctionPlanBinding = {
			functionId: "Main|Main|static|function|otherOwner|generics:0|->Int",
			programRevision: nestedParent.programRevision,
			bodyRevision: nestedParent.bodyRevision,
			pipelineRevision: nestedParent.pipelineRevision
		};
		final nestedExpression = Context.typeExpr(macro function(flag:Bool):Int {
			if (flag)
				return 6;
			return 0;
		});
		final missingExpression = Context.typeExpr(macro function(flag:Bool):Int {
			return flag ? 1 : 0;
		});
		final deferredRegistry = new OcamlFunctionPlanRegistry();
		deferredRegistry.beginProgram(nestedParent.programRevision);
		final deferredIdentities = LexicalLocalIdentityPlan.build(nestedParent.functionId, nestedExpression);
		deferredRegistry.registerRootIdentityPlan(nestedParent, deferredIdentities);
		final deferredBinding = nestedFunctionBinding(nestedParent, nestedExpression, deferredIdentities);
		final deferredIdentity = nestedFunctionIdentity(nestedParent, deferredBinding, nestedExpression, deferredIdentities);
		final deferredControls = new OcamlControlPlan(false, true, true, deferredBinding, [], []);
		deferredRegistry.deferNestedFunction(nestedExpression, deferredIdentity, deferredIdentities, emptyIMapInterfacePlan(deferredBinding),
			new OcamlArrayReadPlan([]), new OcamlArrayIteratorPlan([]), new OcamlDynamicEqualityPlan([]), deferredControls,
			"fixture explicitly defers one observed literal");
		if (deferredRegistry.nestedFunctionPlanFor(nestedExpression, nestedParent, nestedParent) != null)
			throw "An explicitly deferred nested function unexpectedly returned an admitted plan";
		final deferredDisposition = deferredRegistry.nestedFunctionSyntaxDispositionFor(nestedExpression, nestedParent, nestedParent);
		deferredDisposition.controls.requirePlanBinding(deferredBinding);
		if (!deferredDisposition.controls.loopFamilyAdmitted)
			throw "An explicitly deferred nested function discarded its admitted loop-control family";
		expectThrows("duplicate-occurrence",
			() -> deferredRegistry.deferNestedFunction(nestedExpression, deferredIdentity, deferredIdentities, emptyIMapInterfacePlan(deferredBinding),
				new OcamlArrayReadPlan([]), new OcamlArrayIteratorPlan([]), new OcamlDynamicEqualityPlan([]), deferredControls, "fixture duplicate"));
		expectThrows("unobserved-occurrence", () -> deferredRegistry.nestedFunctionPlanFor(missingExpression, nestedParent, nestedParent));
		expectThrows("parent-mismatch", () -> deferredRegistry.nestedFunctionPlanFor(nestedExpression, otherParent, nestedParent));
		final staleParent:OcamlFunctionPlanBinding = {
			functionId: nestedParent.functionId,
			programRevision: "program:stale",
			bodyRevision: nestedParent.bodyRevision,
			pipelineRevision: nestedParent.pipelineRevision
		};
		expectThrows("stale-parent", () -> deferredRegistry.nestedFunctionPlanFor(nestedExpression, staleParent, nestedParent));

		final admittedOwnerBody = Context.typeExpr(macro {
			final local = function(value:Int):Int {
				if (value > 0)
					return 6;
				return 0;
			};
			local(1);
		});
		final admittedExpression = firstFunctionLiteral(admittedOwnerBody);
		final admittedFunction = switch (admittedExpression.expr) {
			case TFunction(tfunc): tfunc;
			case _: throw "The admitted nested-function fixture did not type as a function literal";
		};
		final admittedIdentities = LexicalLocalIdentityPlan.build(nestedParent.functionId, admittedOwnerBody);
		nestedRegistry.registerRootIdentityPlan(nestedParent, admittedIdentities);
		final admittedOccurrence = admittedIdentities.requireFunctionOccurrence(admittedExpression);
		final admittedBinding = nestedFunctionBinding(nestedParent, admittedExpression, admittedIdentities);
		final admittedReturn = firstReturn(admittedFunction.expr);
		final admittedReturnSource = OcamlLoweredOrigin.sourceSpan(admittedReturn.pos);
		final admittedDecision = returnDecision("control:return:nested-admitted", admittedReturnSource.min, admittedBinding.functionId, null, null, "Int",
			null, null, admittedBinding, admittedReturnSource);
		final admittedControls = new OcamlControlPlan(true, true, true, admittedBinding, [], [admittedDecision], [],
			[{expression: admittedReturn, decisionId: admittedDecision.id}], [], []);
		final noArrayLiteralProducers = new OcamlArrayLiteralProducerPlan([]);
		final admittedPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: admittedOccurrence.id,
			parentBinding: nestedParent,
			binding: admittedBinding,
			callableBoundary: nestedBoundary(admittedBinding),
			controls: admittedControls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(admittedBinding)
		};
		final noncanonicalIdentities = LexicalLocalIdentityPlan.build(nestedParent.functionId, admittedExpression);
		final noncanonicalOccurrence = noncanonicalIdentities.requireFunctionOccurrence(admittedExpression);
		if (noncanonicalOccurrence.id == admittedOccurrence.id)
			throw "The noncanonical identity fixture did not move the literal to a different structural path";
		final noncanonicalBinding = nestedFunctionBinding(nestedParent, admittedExpression, noncanonicalIdentities);
		final noncanonicalDecision = returnDecision("control:return:nested-noncanonical", admittedReturnSource.min, noncanonicalBinding.functionId, null,
			null, "Int", null, null, noncanonicalBinding, admittedReturnSource);
		final noncanonicalControls = new OcamlControlPlan(true, true, true, noncanonicalBinding, [], [noncanonicalDecision], [],
			[{expression: admittedReturn, decisionId: noncanonicalDecision.id}], [], []);
		final noncanonicalPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: noncanonicalOccurrence.id,
			parentBinding: nestedParent,
			binding: noncanonicalBinding,
			callableBoundary: nestedBoundary(noncanonicalBinding),
			controls: noncanonicalControls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(noncanonicalBinding)
		};
		expectThrows("foreign-root-identities", () -> nestedRegistry.sealNestedFunction(admittedExpression, noncanonicalPlan, noncanonicalIdentities));
		final wrongNestedBinding:OcamlFunctionPlanBinding = {
			functionId: nestedParent.functionId + "|nested-function|plausible-but-wrong",
			programRevision: admittedBinding.programRevision,
			bodyRevision: admittedBinding.bodyRevision,
			pipelineRevision: admittedBinding.pipelineRevision
		};
		final wrongNestedBindingPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: admittedOccurrence.id,
			parentBinding: nestedParent,
			binding: wrongNestedBinding,
			callableBoundary: admittedPlan.callableBoundary,
			controls: admittedPlan.controls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(wrongNestedBinding)
		};
		expectThrows("binding-mismatch", () -> nestedRegistry.sealNestedFunction(admittedExpression, wrongNestedBindingPlan, admittedIdentities));
		final staleRootParent:OcamlFunctionPlanBinding = {
			functionId: nestedParent.functionId,
			programRevision: nestedParent.programRevision,
			bodyRevision: "0:stale-root-body",
			pipelineRevision: nestedParent.pipelineRevision
		};
		final staleRootPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: admittedPlan.occurrenceId,
			parentBinding: staleRootParent,
			binding: admittedPlan.binding,
			callableBoundary: admittedPlan.callableBoundary,
			controls: admittedPlan.controls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: admittedPlan.imapInterfaces
		};
		expectThrows("stale-root-binding", () -> nestedRegistry.sealNestedFunction(admittedExpression, staleRootPlan, admittedIdentities));
		expectThrows("conflicting-root-binding", () -> nestedRegistry.registerRootIdentityPlan(staleRootParent, admittedIdentities));
		final rootIMapSubstitution:OcamlSealedNestedFunctionPlan = {
			occurrenceId: admittedPlan.occurrenceId,
			parentBinding: admittedPlan.parentBinding,
			binding: admittedPlan.binding,
			callableBoundary: admittedPlan.callableBoundary,
			controls: admittedPlan.controls,
			arrayLiteralProducers: admittedPlan.arrayLiteralProducers,
			arrayReads: admittedPlan.arrayReads,
			arrayIterators: admittedPlan.arrayIterators,
			dynamicEquality: admittedPlan.dynamicEquality,
			imapInterfaces: emptyIMapInterfacePlan(nestedParent)
		};
		expectThrows("ocaml-imap-interface:stale-plan", () -> nestedRegistry.sealNestedFunction(admittedExpression, rootIMapSubstitution, admittedIdentities));
		nestedRegistry.sealNestedFunction(admittedExpression, admittedPlan, admittedIdentities);
		final sealedAdmittedPlan = nestedRegistry.nestedFunctionPlanFor(admittedExpression, nestedParent, nestedParent);
		if (sealedAdmittedPlan == null)
			throw "An admitted nested function did not return its sealed plan";
		if (sealedAdmittedPlan.arrayLiteralProducers.decisions().length != 0)
			throw "A nested function without array literals did not preserve its explicit empty producer plan";
		final malformedOccurrenceExpression = Context.typeExpr(macro function(value:Int):Int {
			if (value > 0)
				return 6;
			return 0;
		});
		final malformedOccurrenceIdentities = LexicalLocalIdentityPlan.build(nestedParent.functionId, malformedOccurrenceExpression);
		final malformedOccurrencePlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: "nested-function-occurrence:not-a-generic-identity",
			parentBinding: admittedPlan.parentBinding,
			binding: admittedPlan.binding,
			callableBoundary: admittedPlan.callableBoundary,
			controls: admittedPlan.controls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: admittedPlan.imapInterfaces
		};
		expectThrows("missing-identity",
			() -> nestedRegistry.sealNestedFunction(malformedOccurrenceExpression, malformedOccurrencePlan, malformedOccurrenceIdentities));
		final foreignOccurrencePlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: nestedOccurrenceId("valid-but-foreign"),
			parentBinding: admittedPlan.parentBinding,
			binding: admittedPlan.binding,
			callableBoundary: admittedPlan.callableBoundary,
			controls: admittedPlan.controls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: admittedPlan.imapInterfaces
		};
		expectThrows("foreign-occurrence", () -> nestedRegistry.sealNestedFunction(malformedOccurrenceExpression, foreignOccurrencePlan, admittedIdentities));
		final crossRootOwnerId = "Main|Main|static|function|crossRootOwner|generics:0|->Int";
		final ordinaryImpostorParent:OcamlFunctionPlanBinding = {
			functionId: crossRootOwnerId + "|nested-function|ordinary-impostor",
			programRevision: nestedParent.programRevision,
			bodyRevision: nestedParent.bodyRevision,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
		final ordinaryImpostorBinding:OcamlFunctionPlanBinding = {
			functionId: OcamlFunctionPlanRegistry.nestedFunctionId(ordinaryImpostorParent.functionId,
				malformedOccurrenceIdentities.requireFunctionOccurrence(malformedOccurrenceExpression).id),
			programRevision: admittedBinding.programRevision,
			bodyRevision: admittedBinding.bodyRevision,
			pipelineRevision: admittedBinding.pipelineRevision
		};
		final ordinaryImpostorPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: malformedOccurrenceIdentities.requireFunctionOccurrence(malformedOccurrenceExpression).id,
			parentBinding: ordinaryImpostorParent,
			binding: ordinaryImpostorBinding,
			callableBoundary: admittedPlan.callableBoundary,
			controls: admittedPlan.controls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(ordinaryImpostorBinding)
		};
		expectThrows("foreign-root-identities",
			() -> nestedRegistry.sealNestedFunction(malformedOccurrenceExpression, ordinaryImpostorPlan, malformedOccurrenceIdentities));

		// A function ID is text, so an ordinary function can legitimately contain
		// the nested-function separator in its own name. Register a child below that
		// root, then prove a second root cannot claim a deeper child merely because
		// its shorter ID is a textual prefix of the registered parent's ID.
		final impostorRootExpression = Context.typeExpr(macro function(value:Int):Int {
			if (value > 0)
				return 9;
			return 0;
		});
		final impostorRootFunction = switch (impostorRootExpression.expr) {
			case TFunction(tfunc): tfunc;
			case _: throw "The impostor-root fixture did not type as a function literal";
		};
		final impostorRootIdentities = LexicalLocalIdentityPlan.build(ordinaryImpostorParent.functionId, impostorRootExpression);
		nestedRegistry.registerRootIdentityPlan(ordinaryImpostorParent, impostorRootIdentities);
		final impostorRootBinding = nestedFunctionBinding(ordinaryImpostorParent, impostorRootExpression, impostorRootIdentities);
		final impostorRootReturn = firstReturn(impostorRootFunction.expr);
		final impostorRootReturnSource = OcamlLoweredOrigin.sourceSpan(impostorRootReturn.pos);
		final impostorRootDecision = returnDecision("control:return:nested-impostor-root", impostorRootReturnSource.min, impostorRootBinding.functionId, null,
			null, "Int", null, null, impostorRootBinding, impostorRootReturnSource);
		final impostorRootControls = new OcamlControlPlan(true, true, true, impostorRootBinding, [], [impostorRootDecision], [],
			[{expression: impostorRootReturn, decisionId: impostorRootDecision.id}], [], []);
		final impostorRootPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: impostorRootIdentities.requireFunctionOccurrence(impostorRootExpression).id,
			parentBinding: ordinaryImpostorParent,
			binding: impostorRootBinding,
			callableBoundary: nestedBoundary(impostorRootBinding),
			controls: impostorRootControls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(impostorRootBinding)
		};
		nestedRegistry.sealNestedFunction(impostorRootExpression, impostorRootPlan, impostorRootIdentities);

		final crossRootChildExpression = Context.typeExpr(macro function(value:Int):Int {
			if (value > 0)
				return 10;
			return 0;
		});
		final crossRootChildFunction = switch (crossRootChildExpression.expr) {
			case TFunction(tfunc): tfunc;
			case _: throw "The cross-root child fixture did not type as a function literal";
		};
		final crossRootChildIdentities = LexicalLocalIdentityPlan.build(crossRootOwnerId, crossRootChildExpression);
		final crossRootOwnerBinding:OcamlFunctionPlanBinding = {
			functionId: crossRootOwnerId,
			programRevision: nestedParent.programRevision,
			bodyRevision: nestedParent.bodyRevision,
			pipelineRevision: nestedParent.pipelineRevision
		};
		nestedRegistry.registerRootIdentityPlan(crossRootOwnerBinding, crossRootChildIdentities);
		final crossRootChildBinding = nestedFunctionBinding(impostorRootBinding, crossRootChildExpression, crossRootChildIdentities);
		final crossRootChildReturn = firstReturn(crossRootChildFunction.expr);
		final crossRootChildReturnSource = OcamlLoweredOrigin.sourceSpan(crossRootChildReturn.pos);
		final crossRootChildDecision = returnDecision("control:return:nested-cross-root", crossRootChildReturnSource.min, crossRootChildBinding.functionId,
			null, null, "Int", null, null, crossRootChildBinding, crossRootChildReturnSource);
		final crossRootChildControls = new OcamlControlPlan(true, true, true, crossRootChildBinding, [], [crossRootChildDecision], [],
			[{expression: crossRootChildReturn, decisionId: crossRootChildDecision.id}], [], []);
		final crossRootChildPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: crossRootChildIdentities.requireFunctionOccurrence(crossRootChildExpression).id,
			parentBinding: impostorRootBinding,
			binding: crossRootChildBinding,
			callableBoundary: nestedBoundary(crossRootChildBinding),
			controls: crossRootChildControls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(crossRootChildBinding)
		};
		expectThrows("foreign-parent-occurrence",
			() -> nestedRegistry.sealNestedFunction(crossRootChildExpression, crossRootChildPlan, crossRootChildIdentities));

		final siblingRegistry = new OcamlFunctionPlanRegistry();
		siblingRegistry.beginProgram("program:same-root-parent-fixture");
		final siblingRoot:OcamlFunctionPlanBinding = {
			functionId: "Main|Main|static|function|siblingRoot|generics:0|->Int",
			programRevision: "program:same-root-parent-fixture",
			bodyRevision: "0:sibling-root-body",
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
		final siblingOwnerBody = Context.typeExpr(macro {
			final siblingA = function(value:Int):Int {
				if (value > 0)
					return 1;
				return 0;
			};
			final siblingB = function(value:Int):Int {
				final child = function(childValue:Int):Int {
					if (childValue > 0)
						return 2;
					return 0;
				};
				if (value > 0)
					return child(value);
				return 0;
			};
			siblingA(1) + siblingB(1);
		});
		final siblingExpressions = functionLiterals(siblingOwnerBody);
		if (siblingExpressions.length != 3)
			throw 'The same-root parent fixture expected three function literals, got ${siblingExpressions.length}';
		final siblingIdentities = LexicalLocalIdentityPlan.build(siblingRoot.functionId, siblingOwnerBody);
		siblingRegistry.registerRootIdentityPlan(siblingRoot, siblingIdentities);
		final siblingA = nestedReturnOnlyFixture(siblingRoot, siblingExpressions[0], siblingIdentities, "control:return:sibling-a");
		final siblingB = nestedReturnOnlyFixture(siblingRoot, siblingExpressions[1], siblingIdentities, "control:return:sibling-b");
		siblingRegistry.sealNestedFunction(siblingA.expression, siblingA.plan, siblingIdentities);
		siblingRegistry.sealNestedFunction(siblingB.expression, siblingB.plan, siblingIdentities);
		final wrongSiblingChild = nestedReturnOnlyFixture(siblingA.binding, siblingExpressions[2], siblingIdentities, "control:return:wrong-sibling-child");
		expectThrows("foreign-parent-occurrence",
			() -> siblingRegistry.sealNestedFunction(wrongSiblingChild.expression, wrongSiblingChild.plan, siblingIdentities));
		final siblingChild = nestedReturnOnlyFixture(siblingB.binding, siblingExpressions[2], siblingIdentities, "control:return:sibling-child");
		siblingRegistry.sealNestedFunction(siblingChild.expression, siblingChild.plan, siblingIdentities);
		if (siblingRegistry.nestedFunctionPlanFor(siblingChild.expression, siblingB.binding, siblingRoot) == null)
			throw "The exact same-root nested parent did not retain its child plan";
		final deferredChildRegistry = new OcamlFunctionPlanRegistry();
		deferredChildRegistry.beginProgram(siblingRoot.programRevision);
		deferredChildRegistry.registerRootIdentityPlan(siblingRoot, siblingIdentities);
		deferredChildRegistry.sealNestedFunction(siblingB.expression, siblingB.plan, siblingIdentities);
		final deferredChildIdentity = nestedFunctionIdentity(siblingB.binding, siblingChild.binding, siblingChild.expression, siblingIdentities);
		deferredChildRegistry.deferNestedFunction(siblingChild.expression, deferredChildIdentity, siblingIdentities,
			emptyIMapInterfacePlan(siblingChild.binding), new OcamlArrayReadPlan([]), new OcamlArrayIteratorPlan([]), new OcamlDynamicEqualityPlan([]),
			siblingChild.plan.controls, "fixture child uses the older result path");
		if (deferredChildRegistry.nestedFunctionPlanFor(siblingChild.expression, siblingB.binding, siblingRoot) != null)
			throw "A deliberately deferred child of an admitted nested function unexpectedly returned a plan";

		// The outer function returns another function, so its result behavior stays
		// on the older syntax path. Its inner Int function is independently
		// representable. The child must still name the outer function as its exact
		// parent, even though the outer function has no represented behavior plan.
		final deferredParentRegistry = new OcamlFunctionPlanRegistry();
		deferredParentRegistry.beginProgram("program:deferred-parent-fixture");
		final deferredParentRoot:OcamlFunctionPlanBinding = {
			functionId: "Main|Main|static|function|deferredParentOwner|generics:0|->Int",
			programRevision: "program:deferred-parent-fixture",
			bodyRevision: "0:deferred-parent-root-body",
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
		final deferredParentOwnerBody = Context.typeExpr(macro {
			final make = function() {
				return function(value:Int):Int {
					if (value > 0)
						return value;
					return 0;
				};
			};
			make();
		});
		final deferredParentExpressions = functionLiterals(deferredParentOwnerBody);
		if (deferredParentExpressions.length != 2)
			throw 'The deferred-parent fixture expected two function literals, got ${deferredParentExpressions.length}';
		final deferredParentIdentities = LexicalLocalIdentityPlan.build(deferredParentRoot.functionId, deferredParentOwnerBody);
		deferredParentRegistry.registerRootIdentityPlan(deferredParentRoot, deferredParentIdentities);
		final deferredParentExpression = deferredParentExpressions[0];
		final deferredParentBinding = nestedFunctionBinding(deferredParentRoot, deferredParentExpression, deferredParentIdentities);
		final deferredParentIdentity = nestedFunctionIdentity(deferredParentRoot, deferredParentBinding, deferredParentExpression, deferredParentIdentities);
		final deferredParentControls = new OcamlControlPlan(false, true, true, deferredParentBinding, [], []);
		deferredParentRegistry.deferNestedFunction(deferredParentExpression, deferredParentIdentity, deferredParentIdentities,
			emptyIMapInterfacePlan(deferredParentBinding), new OcamlArrayReadPlan([]), new OcamlArrayIteratorPlan([]), new OcamlDynamicEqualityPlan([]),
			deferredParentControls, "fixture outer function uses the older result path");
		final representedChild = nestedReturnOnlyFixture(deferredParentBinding, deferredParentExpressions[1], deferredParentIdentities,
			"control:return:deferred-parent-child");
		deferredParentRegistry.sealNestedFunction(representedChild.expression, representedChild.plan, deferredParentIdentities);
		if (deferredParentRegistry.nestedFunctionPlanFor(representedChild.expression, deferredParentBinding, deferredParentRoot) == null)
			throw "A represented child of a deferred parent did not retain its plan";

		// Starting another request with the same program name must still discard all
		// request-local identity and parent records. Re-registering a freshly built
		// lookup and sealing the same literals proves the old expression, occurrence,
		// nested-parent, and root records cannot authorize the new request.
		siblingRegistry.beginProgram(siblingRoot.programRevision);
		expectThrows("stale-parent", () -> siblingRegistry.nestedFunctionPlanFor(siblingChild.expression, siblingB.binding, siblingRoot));
		expectThrows("foreign-root-identities", () -> siblingRegistry.sealNestedFunction(siblingA.expression, siblingA.plan, siblingIdentities));
		final refreshedSiblingIdentities = LexicalLocalIdentityPlan.build(siblingRoot.functionId, siblingOwnerBody);
		siblingRegistry.registerRootIdentityPlan(siblingRoot, refreshedSiblingIdentities);
		siblingRegistry.sealNestedFunction(siblingA.expression, siblingA.plan, refreshedSiblingIdentities);
		siblingRegistry.sealNestedFunction(siblingB.expression, siblingB.plan, refreshedSiblingIdentities);
		siblingRegistry.sealNestedFunction(siblingChild.expression, siblingChild.plan, refreshedSiblingIdentities);
		if (siblingRegistry.nestedFunctionPlanFor(siblingChild.expression, siblingB.binding, siblingRoot) == null)
			throw "The same-program reset did not rebuild the exact nested-parent plan";

		// `Null<String>` keeps its Haxe type at the typed boundary, but the OCaml
		// target represents it with the same sentinel-aware string carrier as
		// `String`. Exercise the real call and control planners together so an early
		// return cannot silently create a second, incompatible result carrier.
		final nullableStringOwnerBody = Context.typeExpr(macro {
			final resolve = function(flag:Bool, value:Null<String>):Null<String> {
				if (flag)
					return value;
				return null;
			};
			resolve(false, null);
		});
		final nullableStringExpression = firstFunctionLiteral(nullableStringOwnerBody);
		final nullableStringFunction = switch (nullableStringExpression.expr) {
			case TFunction(tfunc): tfunc;
			case _: throw "The nullable-String fixture did not type as a function literal";
		};
		final nullableStringParent:OcamlFunctionPlanBinding = {
			functionId: "Main|Main|static|function|nullableStringOwner|generics:0|->String",
			programRevision: "program:nullable-string-control-fixture",
			bodyRevision: "0:nullable-string-parent-body",
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
		final nullableStringIdentities = LexicalLocalIdentityPlan.build(nullableStringParent.functionId, nullableStringOwnerBody);
		final nullableStringBinding = nestedFunctionBinding(nullableStringParent, nullableStringExpression, nullableStringIdentities);
		final nullableStringRepresentations = new OcamlRepresentationRegistry();
		nullableStringRepresentations.beginProgram(nullableStringParent.programRevision);
		final nullableStringCallable = new OcamlCallPlanner(nullableStringRepresentations,
			nullableStringBinding).boundaryForNestedRepresentedResult(nullableStringFunction);
		if (nullableStringCallable == null || nullableStringCallable.result == null)
			throw "The nullable-String fixture did not receive a represented callable result";
		final nullableStringResultBoundary = OcamlFunctionResultBoundary.fromCallable(nullableStringCallable);
		final nullableStringTypedBoundary = OcamlTypedFunctionResultBoundary.fromNestedFunction(nullableStringFunction, nullableStringBinding);
		if (nullableStringTypedBoundary.semanticTypeId != "Null<String>")
			throw "The nullable-String fixture lost its Haxe-level result type";
		final nullableStringControls = new OcamlControlPlanner(nullableStringRepresentations, new OcamlLocalRepresentationPlan([]), nullableStringBinding,
			nullableStringIdentities).plan(nullableStringFunction.expr, nullableStringResultBoundary, nullableStringTypedBoundary);
		if (nullableStringControls.decisionFor(firstReturn(nullableStringFunction.expr)) == null)
			throw "The nullable-String early return lost its exact sealed control decision";
		final nullableStringRegistry = new OcamlFunctionPlanRegistry();
		nullableStringRegistry.beginProgram(nullableStringParent.programRevision);
		nullableStringRegistry.registerRootIdentityPlan(nullableStringParent, nullableStringIdentities);
		final nullableStringPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: nullableStringIdentities.requireFunctionOccurrence(nullableStringExpression).id,
			parentBinding: nullableStringParent,
			binding: nullableStringBinding,
			callableBoundary: nullableStringCallable,
			functionResultBoundary: nullableStringResultBoundary,
			controls: nullableStringControls,
			arrayLiteralProducers: new OcamlArrayLiteralProducerPlan([]),
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(nullableStringBinding)
		};
		nullableStringRegistry.sealNestedFunction(nullableStringExpression, nullableStringPlan, nullableStringIdentities);
		final nullableStringControlResult = nullableStringControls.returnBoundaryDecision();
		if (nullableStringControlResult == null
			|| nullableStringControlResult.payload == null
			|| nullableStringControlResult.payload.outputSemanticTypeId != "String"
			|| nullableStringControlResult.payload.outputCarrierTypeId != "string"
			|| nullableStringCallable.result.outputSemanticTypeId != "String"
			|| nullableStringCallable.result.outputCarrierTypeId != "string") {
			throw "Nullable-String early returns did not reuse the sentinel-aware String result carrier";
		}

		expectThrows("duplicate-occurrence", () -> nestedRegistry.sealNestedFunction(admittedExpression, admittedPlan, admittedIdentities));

		final mismatchedExpression = Context.typeExpr(macro function(value:Int):Int {
			if (value > 0)
				return 7;
			return 0;
		});
		final mismatchedFunction = switch (mismatchedExpression.expr) {
			case TFunction(tfunc): tfunc;
			case _: throw "The nested result-mismatch fixture did not type as a function literal";
		};
		final mismatchedIdentities = LexicalLocalIdentityPlan.build(otherParent.functionId, mismatchedExpression);
		nestedRegistry.registerRootIdentityPlan(otherParent, mismatchedIdentities);
		final mismatchedBinding = nestedFunctionBinding(otherParent, mismatchedExpression, mismatchedIdentities);
		final mismatchedReturn = firstReturn(mismatchedFunction.expr);
		final mismatchedReturnSource = OcamlLoweredOrigin.sourceSpan(mismatchedReturn.pos);
		final mismatchedDecision = returnDecision("control:return:nested-result-mismatch", mismatchedReturnSource.min, mismatchedBinding.functionId, null,
			null, "Int", null, null, mismatchedBinding, mismatchedReturnSource);
		final mismatchedControls = new OcamlControlPlan(true, true, true, mismatchedBinding, [], [mismatchedDecision], [],
			[{expression: mismatchedReturn, decisionId: mismatchedDecision.id}], [], []);
		final mismatchedPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: mismatchedIdentities.requireFunctionOccurrence(mismatchedExpression).id,
			parentBinding: otherParent,
			binding: mismatchedBinding,
			callableBoundary: nestedBoundary(mismatchedBinding, "Bool"),
			controls: mismatchedControls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(mismatchedBinding)
		};
		expectThrows("return-boundary-mismatch", () -> nestedRegistry.sealNestedFunction(mismatchedExpression, mismatchedPlan, mismatchedIdentities));

		// An unsupported throw is removed from the planner's decision list. This
		// deliberately corrupt plan proves the catalog checks the family flag and
		// cannot mistake the surviving return for a return-only closure.
		final unadmittedThrowControls = new OcamlControlPlan(true, true, false, mismatchedBinding, [], [mismatchedDecision], [],
			[{expression: mismatchedReturn, decisionId: mismatchedDecision.id}], [], []);
		final unadmittedThrowPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: mismatchedPlan.occurrenceId,
			parentBinding: otherParent,
			binding: mismatchedBinding,
			callableBoundary: nestedBoundary(mismatchedBinding),
			controls: unadmittedThrowControls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(mismatchedBinding)
		};
		expectThrows("unsupported-control", () -> nestedRegistry.sealNestedFunction(mismatchedExpression, unadmittedThrowPlan, mismatchedIdentities));

		final unadmittedLoopControls = new OcamlControlPlan(true, false, true, mismatchedBinding, [], [mismatchedDecision], [],
			[{expression: mismatchedReturn, decisionId: mismatchedDecision.id}], [], []);
		final unadmittedLoopPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: mismatchedPlan.occurrenceId,
			parentBinding: otherParent,
			binding: mismatchedBinding,
			callableBoundary: nestedBoundary(mismatchedBinding),
			controls: unadmittedLoopControls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(mismatchedBinding)
		};
		expectThrows("unsupported-control", () -> nestedRegistry.sealNestedFunction(mismatchedExpression, unadmittedLoopPlan, mismatchedIdentities));

		// A loop target or transfer sealed for an ordinary function must not become
		// valid merely because a nested plan has the same control kind. These records
		// deliberately retain the fixture's ordinary binding and must fail before the
		// nested catalog or OCaml syntax can observe them.
		final foreignNestedLoopTarget = loopTarget("control-target:loop:nested-foreign", 520);
		expectThrows("stale-target", () -> new OcamlControlPlan(true, true, true, mismatchedBinding, [foreignNestedLoopTarget], [mismatchedDecision]));
		final foreignNestedBreak = loopDecision("control:break:nested-foreign", 530, foreignNestedLoopTarget.id, OcamlControlTransferKind.Break);
		expectThrows("stale-binding", () -> new OcamlControlPlan(true, true, true, mismatchedBinding, [], [foreignNestedBreak]));

		final caughtExpression = Context.typeExpr(macro function(value:Int):Int {
			try {
				if (value > 0)
					return 6;
			} catch (_:Dynamic) {}
			return 0;
		});
		final caughtFunction = switch (caughtExpression.expr) {
			case TFunction(tfunc): tfunc;
			case _: throw "The nested catch-completeness fixture did not type as a function literal";
		};
		final caughtParent:OcamlFunctionPlanBinding = {
			functionId: "Main|Main|static|function|caughtOwner|generics:0|->Int",
			programRevision: nestedParent.programRevision,
			bodyRevision: nestedParent.bodyRevision,
			pipelineRevision: nestedParent.pipelineRevision
		};
		final caughtIdentities = LexicalLocalIdentityPlan.build(caughtParent.functionId, caughtExpression);
		nestedRegistry.registerRootIdentityPlan(caughtParent, caughtIdentities);
		final caughtBinding = nestedFunctionBinding(caughtParent, caughtExpression, caughtIdentities);
		final caughtReturn = firstReturn(caughtFunction.expr);
		final caughtReturnSource = OcamlLoweredOrigin.sourceSpan(caughtReturn.pos);
		final caughtDecision = returnDecision("control:return:nested-caught", caughtReturnSource.min, caughtBinding.functionId, null, null, "Int", null, null,
			caughtBinding, caughtReturnSource);
		final caughtTry = firstTry(caughtFunction.expr);
		// A catch chain from an ordinary function cannot be attached to a nested
		// function merely because its source shape looks compatible. Construction
		// must reject the foreign function and revision before the catalog or target
		// syntax can observe it.
		final foreignCaughtChain = catchChain("control-catch-chain:nested-foreign", [
			catchClause("control-catch-clause:nested-foreign", caughtReturnSource.min, 0, "_", "Dynamic")
		]);
		expectThrows("stale-catch-chain",
			() -> new OcamlControlPlan(true, true, true, caughtBinding, [], [caughtDecision], [], [{expression: caughtReturn, decisionId: caughtDecision.id}],
				[foreignCaughtChain], [
					catchOccurrence(caughtTry, "catch-occurrence:nested-foreign", OcamlLoweredOrigin.sourceSpan(caughtTry.pos), foreignCaughtChain.id,
						foreignCaughtChain.tryBodyResultPolicy, foreignCaughtChain.clauses.map(clause -> clause.bodyResultPolicy))
				]));
		// An observed nested try with no admitted chain is a deliberate legacy
		// disposition. The registry must reject it now that nested catches are
		// allowed, rather than confusing "observed" with "fully represented".
		final caughtControls = new OcamlControlPlan(true, true, true, caughtBinding, [], [caughtDecision], [],
			[{expression: caughtReturn, decisionId: caughtDecision.id}], [], [
				catchOccurrence(caughtTry, "catch-occurrence:nested-caught", OcamlLoweredOrigin.sourceSpan(caughtTry.pos), null)
			]);
		final caughtPlan:OcamlSealedNestedFunctionPlan = {
			occurrenceId: caughtIdentities.requireFunctionOccurrence(caughtExpression).id,
			parentBinding: caughtParent,
			binding: caughtBinding,
			callableBoundary: nestedBoundary(caughtBinding),
			controls: caughtControls,
			arrayLiteralProducers: noArrayLiteralProducers,
			arrayReads: new OcamlArrayReadPlan([]),
			arrayIterators: new OcamlArrayIteratorPlan([]),
			dynamicEquality: new OcamlDynamicEqualityPlan([]),
			imapInterfaces: emptyIMapInterfacePlan(caughtBinding)
		};
		expectThrows("unsupported-control", () -> nestedRegistry.sealNestedFunction(caughtExpression, caughtPlan, caughtIdentities));

		final staleSyntaxRoot:OcamlFunctionPlanBinding = {
			functionId: nestedParent.functionId,
			programRevision: nestedParent.programRevision,
			bodyRevision: nestedParent.bodyRevision + ":stale",
			pipelineRevision: nestedParent.pipelineRevision
		};
		expectThrows("stale-root-binding", () -> nestedRegistry.nestedFunctionPlanFor(admittedExpression, nestedParent, staleSyntaxRoot));

		// Strict subclasses of haxe.Exception select ExactExceptionRuntimeTag so they
		// never unwrap a thrown haxe.ValueException, whereas ordinary classes and
		// primitives keep ExactRuntimeTag.
		final subExnClause = runtimeClassCatchClause("control-catch-clause:pos-exception", 540, 0, "err", "haxe.exceptions.PosException");
		Reflect.setField(subExnClause, "matchPolicy", OcamlCatchMatchPolicy.ExactExceptionRuntimeTag);
		OcamlControlPlan.requireCatchClause(subExnClause);
		final badIntSubExnClause = catchClause("control-catch-clause:bad-int-exn-policy", 545, 0, "n", "Int");
		Reflect.setField(badIntSubExnClause, "matchPolicy", OcamlCatchMatchPolicy.ExactExceptionRuntimeTag);
		expectThrows("invalid-catch-clause", () -> OcamlControlPlan.requireCatchClause(badIntSubExnClause));
		if (!OcamlControlPlan.isHaxeExceptionSubclass(Context.getType("haxe.exceptions.PosException")))
			throw "Expected haxe.exceptions.PosException to classify as a haxe.Exception subclass";
		if (OcamlControlPlan.isHaxeExceptionSubclass(Context.getType("haxe.Exception"))
			|| OcamlControlPlan.isHaxeExceptionSubclass(Context.getType("haxe.ValueException"))
			|| OcamlControlPlan.isHaxeExceptionSubclass(Context.getType("haxe.io.Eof"))) {
			throw "haxe.Exception, haxe.ValueException, and haxe.io.Eof must not classify as strict haxe.Exception subclasses";
		}

		Sys.println("REFLAXE_OCAML_CONTROL_PLAN_FIXTURE:PASS");
		return macro null;
	}
}
