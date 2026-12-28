import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.Type.TypedExpr;
import haxe.macro.TypedExprTools;
import haxe.ds.ObjectMap;
import reflaxe.data.ClassFuncData;
import reflaxe.lifecycle.FunctionBodyRevision;
import reflaxe.lifecycle.LexicalLocalIdentityPlan;
import reflaxe.ocaml.OcamlCompiler;
import reflaxe.ocaml.CompilationContext;
import reflaxe.ocaml.ast.OcamlExpr;
import reflaxe.ocaml.lowered.OcamlCallPlan;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallCarrierConversion;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallDecision;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallEvaluationStep;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallEvaluationStepKind;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallKind;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallPlanner;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallResultKind;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallResultMaterialization;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallValuePlan;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallableBoundaryPlan;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallableDeclarationPlan;
import reflaxe.ocaml.lowered.OcamlCallRuntimeUseModel.OcamlCallRuntimeUseContract;
import reflaxe.ocaml.lowered.OcamlBytesAccessPlan;
import reflaxe.ocaml.lowered.OcamlBytesProducerPlan;
import reflaxe.ocaml.lowered.OcamlBytesReadPlan;
import reflaxe.ocaml.lowered.OcamlBytesMutationPlan;
import reflaxe.ocaml.lowered.OcamlControlPlan;
import reflaxe.ocaml.lowered.OcamlControlFlowFacts;
import reflaxe.ocaml.lowered.OcamlContainerElementPlan;
import reflaxe.ocaml.lowered.OcamlFunctionPlanBinding;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry;
import reflaxe.ocaml.lowered.OcamlIMapInterfacePlan;
import reflaxe.ocaml.lowered.OcamlLocalRepresentationPlan;
import reflaxe.ocaml.lowered.OcamlLocalStoragePlanner;
import reflaxe.ocaml.lowered.OcamlNativeEnumRepresentation;
import reflaxe.ocaml.lowered.OcamlRepresentationRegistry;
import reflaxe.ocaml.lowered.OcamlStandardArrayCallModel.OcamlStandardArrayCallContract;
import reflaxe.ocaml.lowered.OcamlStandardArrayCallModel.OcamlStandardArrayResultKind;
import reflaxe.ocaml.lowered.OcamlStandardArrayCallModel.OcamlStandardArrayCallTarget;
import reflaxe.ocaml.lowered.OcamlStandardArrayCallModel.OcamlStandardArrayOperation;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapCallContract;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapCallTarget;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapKeyKind;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapOperation;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapResultForm;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapStringifier;
import reflaxe.ocaml.lowered.OcamlStructuralIteratorCallModel.OcamlStructuralIteratorCallContract;
import reflaxe.ocaml.runtimegen.OcamlCallRuntimeRequirementRecorder;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseAuthority;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseModel.OcamlRuntimeUseDomain;

using reflaxe.helpers.ClassFieldHelper;

/**
	Checks typed-call registry invariants and the pre-write lifecycle boundary.

	The executable portable fixture covers real Haxe typing and runtime behavior;
	this fixture deliberately corrupts model records so missing, duplicate, stale,
	and conflicting plans are proven to fail closed. It also gives Reflaxe a
	sentinel output and proves incomplete whole-program facts are rejected before
	that file can be written.
**/
@:access(reflaxe.ocaml.OcamlCompiler)
class CallPlanFixture {
	static var expectedFailureIndex = 0;

	static inline final PROGRAM_REVISION = "program:call-plan-fixture";
	static inline final CALLEE_ID = "Arithmetic|Arithmetic::increment";
	static inline final CALL_ID = "call:fixture";
	static inline final TWO_CALLEE_ID = "Arithmetic|Arithmetic::add";
	static inline final TWO_CALL_ID = "call:two-argument-fixture";
	static inline final NULLABLE_CALLEE_ID = "NullableCalls|NullableCalls::identity";
	static inline final NULLABLE_PRESERVE_CALL_ID = "call:nullable-preserve-fixture";
	static inline final NULLABLE_BOX_CALL_ID = "call:nullable-box-fixture";
	static inline final BOOL_CALLEE_ID = "BoolCalls|BoolCalls::negate";
	static inline final BOOL_CALL_ID = "call:bool-fixture";
	static inline final NULLABLE_BOOL_CALLEE_ID = "BoolCalls|BoolCalls::identityNullable";
	static inline final NULLABLE_BOOL_PRESERVE_CALL_ID = "call:nullable-bool-preserve-fixture";
	static inline final NULLABLE_BOOL_BOX_CALL_ID = "call:nullable-bool-box-fixture";
	static inline final MIXED_CALLEE_ID = "MixedCalls|MixedCalls::choose";
	static inline final MIXED_PRESERVE_CALL_ID = "call:mixed-preserve-fixture";
	static inline final MIXED_BOX_CALL_ID = "call:mixed-box-fixture";
	static inline final ZERO_CALLEE_ID = "ZeroArgCalls|ZeroArgCalls::exactCount";
	static inline final ZERO_CALL_ID = "call:zero-argument-fixture";
	static inline final OPTIONAL_CALLEE_ID = "OptionalCalls|OptionalCalls::optionalInt";
	static inline final OPTIONAL_OMITTED_CALL_ID = "call:optional-omitted-fixture";
	static inline final OPTIONAL_SUPPLIED_CALL_ID = "call:optional-supplied-fixture";
	static inline final VOID_CALLEE_ID = "VoidCalls|VoidCalls::withArguments";
	static inline final VOID_CALL_ID = "call:void-fixture";
	static inline final FUNCTION_VALUE_CALLEE_ID = "function-value:fixture";
	static inline final FUNCTION_VALUE_CALL_ID = "call:function-value-fixture";
	static inline final OPTIONAL_STRING_FUNCTION_VALUE_CALLEE_ID = "function-value:optional-string-fixture";
	static inline final OPTIONAL_STRING_FUNCTION_VALUE_CALL_ID = "call:optional-string-function-value-fixture";
	static inline final CONSTRUCTOR_CALLEE_ID = "Counter|Counter::new";
	static inline final CONSTRUCTOR_CALL_ID = "call:constructor-fixture";
	static inline final STANDARD_ARRAY_CONCAT_CALL_ID = "call:standard-array-concat-fixture";
	static inline final STANDARD_ARRAY_COPY_CALL_ID = "call:standard-array-copy-fixture";
	static inline final STANDARD_IMAP_SET_CALL_ID = "call:standard-imap-set-fixture";
	static inline final STANDARD_IMAP_TO_STRING_CALL_ID = "call:standard-imap-to-string-fixture";
	static inline final GENERIC_IDENTITY_CALLEE_ID = "GenericIdentity|GenericIdentity::identity";
	static inline final GENERIC_IDENTITY_CALL_ID = "call:generic-identity-fixture";

	static function value(index:Int):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: "Int",
			inputCarrierTypeId: "int",
			inputRepresentationId: "representation:Int:internal-value",
			outputSemanticTypeId: "Int",
			outputCarrierTypeId: "int",
			outputRepresentationId: "representation:Int:internal-value",
			conversion: OcamlCallCarrierConversion.Identity,
			proofId: "identity-call-carrier-v1",
			proofClaim: "fixture identity"
		};
	}

	static function nominalCounterValue(index:Int):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: "Counter",
			inputCarrierTypeId: "counter_t",
			inputRepresentationId: "representation:Counter:internal-value",
			outputSemanticTypeId: "Counter",
			outputCarrierTypeId: "counter_t",
			outputRepresentationId: "representation:Counter:internal-value",
			conversion: OcamlCallCarrierConversion.Identity,
			proofId: "identity-call-carrier-v1",
			proofClaim: "fixture exact nominal Counter carrier"
		};
	}

	static function nullableValue(index:Int):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: "Null<Int>",
			inputCarrierTypeId: "Obj.t",
			inputRepresentationId: "representation:Null<Int>:internal-value",
			outputSemanticTypeId: "Null<Int>",
			outputCarrierTypeId: "Obj.t",
			outputRepresentationId: "representation:Null<Int>:internal-value",
			conversion: OcamlCallCarrierConversion.Identity,
			proofId: "identity-call-carrier-v1",
			proofClaim: "fixture nullable identity"
		};
	}

	static function optionalNullableValue(index:Int):OcamlCallValuePlan {
		final selected = nullableValue(index);
		return {
			index: selected.index,
			parameterOptional: true,
			inputSemanticTypeId: selected.inputSemanticTypeId,
			inputCarrierTypeId: selected.inputCarrierTypeId,
			inputRepresentationId: selected.inputRepresentationId,
			outputSemanticTypeId: selected.outputSemanticTypeId,
			outputCarrierTypeId: selected.outputCarrierTypeId,
			outputRepresentationId: selected.outputRepresentationId,
			conversion: selected.conversion,
			proofId: selected.proofId,
			proofClaim: selected.proofClaim
		};
	}

	static function omittedOptionalNullableValue(index:Int):OcamlCallValuePlan {
		final selected = optionalNullableValue(index);
		return {
			index: selected.index,
			parameterOptional: true,
			inputSemanticTypeId: selected.inputSemanticTypeId,
			inputCarrierTypeId: selected.inputCarrierTypeId,
			inputRepresentationId: selected.inputRepresentationId,
			outputSemanticTypeId: selected.outputSemanticTypeId,
			outputCarrierTypeId: selected.outputCarrierTypeId,
			outputRepresentationId: selected.outputRepresentationId,
			conversion: OcamlCallCarrierConversion.MaterializeOmittedNullableInt,
			proofId: "omitted-nullable-int-call-materialization-v1",
			proofClaim: "fixture omitted optional Null<Int>"
		};
	}

	static function suppliedOptionalNullableValue(index:Int):OcamlCallValuePlan {
		final selected = nullableArgument(index, OcamlCallCarrierConversion.PreserveNullableIntCarrier);
		return {
			index: selected.index,
			parameterOptional: true,
			inputSemanticTypeId: selected.inputSemanticTypeId,
			inputCarrierTypeId: selected.inputCarrierTypeId,
			inputRepresentationId: selected.inputRepresentationId,
			outputSemanticTypeId: selected.outputSemanticTypeId,
			outputCarrierTypeId: selected.outputCarrierTypeId,
			outputRepresentationId: selected.outputRepresentationId,
			conversion: selected.conversion,
			proofId: selected.proofId,
			proofClaim: selected.proofClaim
		};
	}

	static function boolValue(index:Int):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: "Bool",
			inputCarrierTypeId: "bool",
			inputRepresentationId: "representation:Bool:internal-value",
			outputSemanticTypeId: "Bool",
			outputCarrierTypeId: "bool",
			outputRepresentationId: "representation:Bool:internal-value",
			conversion: OcamlCallCarrierConversion.Identity,
			proofId: "identity-call-carrier-v1",
			proofClaim: "fixture Bool identity"
		};
	}

	static function stringValue(index:Int):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: "String",
			inputCarrierTypeId: "string",
			inputRepresentationId: "representation:String:internal-value",
			outputSemanticTypeId: "String",
			outputCarrierTypeId: "string",
			outputRepresentationId: "representation:String:internal-value",
			conversion: OcamlCallCarrierConversion.Identity,
			proofId: "identity-call-carrier-v1",
			proofClaim: "fixture String identity"
		};
	}

	static function dynamicValue(index:Int, conversion:OcamlCallCarrierConversion):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: "Dynamic",
			inputCarrierTypeId: "Obj.t",
			inputRepresentationId: "representation:Dynamic:internal-value",
			outputSemanticTypeId: "Dynamic",
			outputCarrierTypeId: "Obj.t",
			outputRepresentationId: "representation:Dynamic:internal-value",
			conversion: conversion,
			proofId: conversion == OcamlCallCarrierConversion.Identity ? "identity-call-carrier-v1" : "dynamic-call-carrier-preserve-v1",
			proofClaim: "fixture Dynamic carrier"
		};
	}

	/** Creates one closed concrete-to-Dynamic call-argument crossing. */
	static function dynamicBoxValue(index:Int, semanticTypeId:String, carrierTypeId:String, conversion:OcamlCallCarrierConversion):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: semanticTypeId,
			inputCarrierTypeId: carrierTypeId,
			inputRepresentationId: 'representation:$semanticTypeId:internal-value',
			outputSemanticTypeId: "Dynamic",
			outputCarrierTypeId: "Obj.t",
			outputRepresentationId: "representation:Dynamic:internal-value",
			conversion: conversion,
			proofId: conversion == OcamlCallCarrierConversion.BoxExactBoolToDynamic ? "dynamic-call-box-bool-v1" : "dynamic-call-box-concrete-v1",
			proofClaim: "fixture concrete-to-Dynamic call crossing"
		};
	}

	static function optionalStringValue(index:Int, omitted:Bool = false):OcamlCallValuePlan {
		final selected = stringValue(index);
		return {
			index: selected.index,
			parameterOptional: true,
			inputSemanticTypeId: selected.inputSemanticTypeId,
			inputCarrierTypeId: selected.inputCarrierTypeId,
			inputRepresentationId: selected.inputRepresentationId,
			outputSemanticTypeId: selected.outputSemanticTypeId,
			outputCarrierTypeId: selected.outputCarrierTypeId,
			outputRepresentationId: selected.outputRepresentationId,
			conversion: omitted ? OcamlCallCarrierConversion.MaterializeOmittedString : selected.conversion,
			proofId: omitted ? "omitted-string-call-materialization-v1" : selected.proofId,
			proofClaim: omitted ? "fixture omitted optional String" : selected.proofClaim
		};
	}

	static function explicitNullStringValue(index:Int):OcamlCallValuePlan {
		final selected = optionalStringValue(index);
		return {
			index: selected.index,
			parameterOptional: true,
			inputSemanticTypeId: selected.inputSemanticTypeId,
			inputCarrierTypeId: selected.inputCarrierTypeId,
			inputRepresentationId: selected.inputRepresentationId,
			outputSemanticTypeId: selected.outputSemanticTypeId,
			outputCarrierTypeId: selected.outputCarrierTypeId,
			outputRepresentationId: selected.outputRepresentationId,
			conversion: OcamlCallCarrierConversion.MaterializeExplicitNullString,
			proofId: "explicit-null-string-call-materialization-v1",
			proofClaim: "fixture explicitly supplied null String"
		};
	}

	/** Creates the supplied or omitted carrier for one optional Dynamic slot. */
	static function optionalDynamicValue(index:Int, omitted:Bool = false):OcamlCallValuePlan {
		final selected = dynamicValue(index, OcamlCallCarrierConversion.Identity);
		return {
			index: selected.index,
			parameterOptional: true,
			inputSemanticTypeId: selected.inputSemanticTypeId,
			inputCarrierTypeId: selected.inputCarrierTypeId,
			inputRepresentationId: selected.inputRepresentationId,
			outputSemanticTypeId: selected.outputSemanticTypeId,
			outputCarrierTypeId: selected.outputCarrierTypeId,
			outputRepresentationId: selected.outputRepresentationId,
			conversion: omitted ? OcamlCallCarrierConversion.MaterializeOmittedDynamic : selected.conversion,
			proofId: omitted ? "omitted-dynamic-call-materialization-v1" : selected.proofId,
			proofClaim: omitted ? "fixture omitted optional Dynamic" : selected.proofClaim
		};
	}

	/** Creates the carrier selected for an explicitly supplied null Dynamic. */
	static function explicitNullDynamicValue(index:Int):OcamlCallValuePlan {
		final selected = optionalDynamicValue(index);
		return {
			index: selected.index,
			parameterOptional: true,
			inputSemanticTypeId: selected.inputSemanticTypeId,
			inputCarrierTypeId: selected.inputCarrierTypeId,
			inputRepresentationId: selected.inputRepresentationId,
			outputSemanticTypeId: selected.outputSemanticTypeId,
			outputCarrierTypeId: selected.outputCarrierTypeId,
			outputRepresentationId: selected.outputRepresentationId,
			conversion: OcamlCallCarrierConversion.MaterializeExplicitNullDynamic,
			proofId: "explicit-null-dynamic-call-materialization-v1",
			proofClaim: "fixture explicitly supplied null Dynamic"
		};
	}

	static function nullableArgument(index:Int, conversion:OcamlCallCarrierConversion):OcamlCallValuePlan {
		return switch (conversion) {
			case PreserveNullableIntCarrier:
				{
					index: index,
					parameterOptional: false,
					inputSemanticTypeId: "Null<Int>",
					inputCarrierTypeId: "Obj.t",
					inputRepresentationId: "representation:Null<Int>:internal-value",
					outputSemanticTypeId: "Null<Int>",
					outputCarrierTypeId: "Obj.t",
					outputRepresentationId: "representation:Null<Int>:internal-value",
					conversion: conversion,
					proofId: "nullable-int-call-carrier-preserve-v1",
					proofClaim: "fixture nullable preserve"
				};
			case BoxExactIntToNullableInt:
				{
					index: index,
					parameterOptional: false,
					inputSemanticTypeId: "Int",
					inputCarrierTypeId: "int",
					inputRepresentationId: "representation:Int:internal-value",
					outputSemanticTypeId: "Null<Int>",
					outputCarrierTypeId: "Obj.t",
					outputRepresentationId: "representation:Null<Int>:internal-value",
					conversion: conversion,
					proofId: "nullable-int-call-box-v1",
					proofClaim: "fixture nullable box"
				};
			case Identity:
				throw "fixture nullable occurrence must select preserve or box";
			case UnboxNullableInt, PreserveNullableBoolCarrier, BoxExactBoolToNullableBool, UnboxNullableBool, MaterializeOmittedNullableInt,
				MaterializeOmittedNullableBool, MaterializeOmittedString, MaterializeOmittedDynamic, MaterializeExplicitNullString,
				MaterializeExplicitNullDynamic, PreserveDynamicCarrier, BoxConcreteToDynamic, BoxExactBoolToDynamic, BoxExactEnumToNullableEnum:
				throw "fixture nullable Int occurrence received a nullable Bool conversion";
		};
	}

	static function nullableBoolValue(index:Int):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: "Null<Bool>",
			inputCarrierTypeId: "Obj.t",
			inputRepresentationId: "representation:Null<Bool>:internal-value",
			outputSemanticTypeId: "Null<Bool>",
			outputCarrierTypeId: "Obj.t",
			outputRepresentationId: "representation:Null<Bool>:internal-value",
			conversion: OcamlCallCarrierConversion.Identity,
			proofId: "identity-call-carrier-v1",
			proofClaim: "fixture nullable Bool identity"
		};
	}

	static function nullableBoolArgument(index:Int, conversion:OcamlCallCarrierConversion):OcamlCallValuePlan {
		return switch (conversion) {
			case PreserveNullableBoolCarrier:
				{
					index: index,
					parameterOptional: false,
					inputSemanticTypeId: "Null<Bool>",
					inputCarrierTypeId: "Obj.t",
					inputRepresentationId: "representation:Null<Bool>:internal-value",
					outputSemanticTypeId: "Null<Bool>",
					outputCarrierTypeId: "Obj.t",
					outputRepresentationId: "representation:Null<Bool>:internal-value",
					conversion: conversion,
					proofId: "nullable-bool-call-carrier-preserve-v1",
					proofClaim: "fixture nullable Bool preserve"
				};
			case BoxExactBoolToNullableBool:
				{
					index: index,
					parameterOptional: false,
					inputSemanticTypeId: "Bool",
					inputCarrierTypeId: "bool",
					inputRepresentationId: "representation:Bool:internal-value",
					outputSemanticTypeId: "Null<Bool>",
					outputCarrierTypeId: "Obj.t",
					outputRepresentationId: "representation:Null<Bool>:internal-value",
					conversion: conversion,
					proofId: "nullable-bool-call-box-v1",
					proofClaim: "fixture nullable Bool box"
				};
			case Identity:
				throw "fixture nullable Bool occurrence must select preserve or box";
			case PreserveNullableIntCarrier, BoxExactIntToNullableInt, UnboxNullableInt, UnboxNullableBool, MaterializeOmittedNullableInt,
				MaterializeOmittedNullableBool, MaterializeOmittedString, MaterializeOmittedDynamic, MaterializeExplicitNullString,
				MaterializeExplicitNullDynamic, PreserveDynamicCarrier, BoxConcreteToDynamic, BoxExactBoolToDynamic, BoxExactEnumToNullableEnum:
				throw "fixture nullable Bool occurrence received a nullable Int conversion";
		};
	}

	static function unboxedNullableIntValue(index:Int):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: "Null<Int>",
			inputCarrierTypeId: "Obj.t",
			inputRepresentationId: "representation:Null<Int>:internal-value",
			outputSemanticTypeId: "Int",
			outputCarrierTypeId: "int",
			outputRepresentationId: "representation:Int:internal-value",
			conversion: OcamlCallCarrierConversion.UnboxNullableInt,
			proofId: "nullable-primitive-call-unbox-v1",
			proofClaim: "fixture unboxed nullable Int result"
		};
	}

	static function unboxedNullableBoolValue(index:Int):OcamlCallValuePlan {
		return {
			index: index,
			parameterOptional: false,
			inputSemanticTypeId: "Null<Bool>",
			inputCarrierTypeId: "Obj.t",
			inputRepresentationId: "representation:Null<Bool>:internal-value",
			outputSemanticTypeId: "Bool",
			outputCarrierTypeId: "bool",
			outputRepresentationId: "representation:Bool:internal-value",
			conversion: OcamlCallCarrierConversion.UnboxNullableBool,
			proofId: "nullable-primitive-call-unbox-v1",
			proofClaim: "fixture unboxed nullable Bool result"
		};
	}

	static function declaration():OcamlCallableDeclarationPlan {
		return {
			id: "callable-declaration:fixture",
			calleeId: CALLEE_ID,
			sourceModuleId: "Arithmetic",
			sourceTypeName: "Arithmetic",
			sourceFieldName: "increment",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function constructorDeclaration():OcamlCallableDeclarationPlan {
		return {
			id: "construction-declaration:fixture",
			calleeId: CONSTRUCTOR_CALLEE_ID,
			sourceModuleId: "Counter",
			sourceTypeName: "Counter",
			sourceFieldName: "new",
			kind: OcamlCallKind.DirectHaxeConstructor,
			receiver: null,
			arguments: [value(0)],
			resultKind: OcamlCallResultKind.Value,
			result: nominalCounterValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture exact one-argument construction",
			proofId: OcamlCallPlan.DIRECT_CONSTRUCTOR_SIGNATURE_PROOF_ID,
			proofClaim: "fixture exact one-argument construction",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function twoArgumentDeclaration():OcamlCallableDeclarationPlan {
		return {
			id: "callable-declaration:two-argument-fixture",
			calleeId: TWO_CALLEE_ID,
			sourceModuleId: "Arithmetic",
			sourceTypeName: "Arithmetic",
			sourceFieldName: "add",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0), value(1)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function zeroArgumentDeclaration():OcamlCallableDeclarationPlan {
		return {
			id: "callable-declaration:zero-argument-fixture",
			calleeId: ZERO_CALLEE_ID,
			sourceModuleId: "ZeroArgCalls",
			sourceTypeName: "ZeroArgCalls",
			sourceFieldName: "exactCount",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture zero-argument signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture zero-argument signature",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function nullableDeclaration():OcamlCallableDeclarationPlan {
		return {
			id: "callable-declaration:nullable-fixture",
			calleeId: NULLABLE_CALLEE_ID,
			sourceModuleId: "NullableCalls",
			sourceTypeName: "NullableCalls",
			sourceFieldName: "identity",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [nullableValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: nullableValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function boolDeclaration():OcamlCallableDeclarationPlan {
		return {
			id: "callable-declaration:bool-fixture",
			calleeId: BOOL_CALLEE_ID,
			sourceModuleId: "BoolCalls",
			sourceTypeName: "BoolCalls",
			sourceFieldName: "negate",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [boolValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: boolValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function nullableBoolDeclaration():OcamlCallableDeclarationPlan {
		return {
			id: "callable-declaration:nullable-bool-fixture",
			calleeId: NULLABLE_BOOL_CALLEE_ID,
			sourceModuleId: "BoolCalls",
			sourceTypeName: "BoolCalls",
			sourceFieldName: "identityNullable",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [nullableBoolValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: nullableBoolValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function mixedDeclaration():OcamlCallableDeclarationPlan {
		return {
			id: "callable-declaration:mixed-fixture",
			calleeId: MIXED_CALLEE_ID,
			sourceModuleId: "MixedCalls",
			sourceTypeName: "MixedCalls",
			sourceFieldName: "choose",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0), nullableBoolValue(1), boolValue(2), nullableValue(3)],
			resultKind: OcamlCallResultKind.Value,
			result: nullableValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture mixed signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture mixed signature",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function optionalDeclaration():OcamlCallableDeclarationPlan {
		return {
			id: "callable-declaration:optional-fixture",
			calleeId: OPTIONAL_CALLEE_ID,
			sourceModuleId: "OptionalCalls",
			sourceTypeName: "OptionalCalls",
			sourceFieldName: "optionalInt",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [optionalNullableValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture optional signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture optional signature",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function voidDeclaration():OcamlCallableDeclarationPlan {
		return {
			id: "callable-declaration:void-fixture",
			calleeId: VOID_CALLEE_ID,
			sourceModuleId: "VoidCalls",
			sourceTypeName: "VoidCalls",
			sourceFieldName: "withArguments",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0), boolValue(1), stringValue(2)],
			resultKind: OcamlCallResultKind.EffectOnlyVoid,
			result: null,
			profileEligibility: ["metal", "portable"],
			reason: "fixture effect-only Void signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture effect-only Void signature",
			programRevision: PROGRAM_REVISION,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function binding(functionId:String, bodyRevision:String):OcamlFunctionPlanBinding {
		return {
			functionId: functionId,
			programRevision: PROGRAM_REVISION,
			bodyRevision: bodyRevision,
			pipelineRevision: OcamlFunctionPlanRegistry.PIPELINE_REVISION
		};
	}

	static function call(caller:OcamlFunctionPlanBinding):OcamlCallDecision {
		return {
			id: CALL_ID,
			source: {file: "CallPlanFixture.hx", min: 0, max: 1},
			calleeId: CALLEE_ID,
			sourceModuleId: "Arithmetic",
			sourceTypeName: "Arithmetic",
			sourceFieldName: "increment",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(CALL_ID, 1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function genericIdentityCall(caller:OcamlFunctionPlanBinding):OcamlCallDecision {
		return {
			id: GENERIC_IDENTITY_CALL_ID,
			source: {file: "CallPlanFixture.hx", min: 60, max: 61},
			calleeId: GENERIC_IDENTITY_CALLEE_ID,
			sourceModuleId: "GenericIdentity",
			sourceTypeName: "GenericIdentity",
			sourceFieldName: "identity",
			kind: OcamlCallKind.DirectStaticGenericIdentity,
			receiver: null,
			arguments: [stringValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: stringValue(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(GENERIC_IDENTITY_CALL_ID, 1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture exact generic identity call",
			proofId: OcamlCallPlan.DIRECT_STATIC_GENERIC_IDENTITY_PROOF_ID,
			proofClaim: "fixture exact generic identity call",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function constructorCall(caller:OcamlFunctionPlanBinding):OcamlCallDecision {
		return {
			id: CONSTRUCTOR_CALL_ID,
			source: {file: "CallPlanFixture.hx", min: 50, max: 51},
			calleeId: CONSTRUCTOR_CALLEE_ID,
			sourceModuleId: "Counter",
			sourceTypeName: "Counter",
			sourceFieldName: "new",
			kind: OcamlCallKind.DirectHaxeConstructor,
			receiver: null,
			arguments: [value(0)],
			resultKind: OcamlCallResultKind.Value,
			result: nominalCounterValue(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(CONSTRUCTOR_CALL_ID, 1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture exact one-argument construction occurrence",
			proofId: OcamlCallPlan.DIRECT_CONSTRUCTOR_SIGNATURE_PROOF_ID,
			proofClaim: "fixture exact one-argument construction occurrence",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function functionValueCall(caller:OcamlFunctionPlanBinding):OcamlCallDecision {
		return {
			id: FUNCTION_VALUE_CALL_ID,
			source: {file: "CallPlanFixture.hx", min: 30, max: 31},
			calleeId: FUNCTION_VALUE_CALLEE_ID,
			sourceModuleId: "",
			sourceTypeName: "",
			sourceFieldName: "",
			kind: OcamlCallKind.TypedFunctionValue,
			receiver: null,
			arguments: [value(0)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(FUNCTION_VALUE_CALL_ID, 1, [], true),
			profileEligibility: ["metal", "portable"],
			reason: "fixture exact Int function-value call",
			proofId: OcamlCallPlan.FUNCTION_VALUE_SIGNATURE_PROOF_ID_PREFIX + "(Int)->Int",
			proofClaim: "fixture exact Int function-value signature",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function optionalStringFunctionValueCall(caller:OcamlFunctionPlanBinding, arguments:Array<OcamlCallValuePlan>,
			?omittedArgumentIndices:Array<Int>):OcamlCallDecision {
		return {
			id: OPTIONAL_STRING_FUNCTION_VALUE_CALL_ID,
			source: {file: "CallPlanFixture.hx", min: 32, max: 33},
			calleeId: OPTIONAL_STRING_FUNCTION_VALUE_CALLEE_ID,
			sourceModuleId: "",
			sourceTypeName: "",
			sourceFieldName: "",
			kind: OcamlCallKind.TypedFunctionValue,
			receiver: null,
			arguments: arguments,
			resultKind: OcamlCallResultKind.Value,
			result: stringValue(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(OPTIONAL_STRING_FUNCTION_VALUE_CALL_ID, arguments.length, omittedArgumentIndices ?? [], true),
			profileEligibility: ["metal", "portable"],
			reason: "fixture trailing optional String function-value call",
			proofId: OcamlCallPlan.functionValueProofId(arguments, OcamlCallResultKind.Value, stringValue(-1)),
			proofClaim: "fixture trailing optional String function-value signature",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function matrixFunctionValueCall(caller:OcamlFunctionPlanBinding, id:String, sourceMin:Int, arguments:Array<OcamlCallValuePlan>,
			resultKind:OcamlCallResultKind, result:Null<OcamlCallValuePlan>):OcamlCallDecision {
		final omittedArgumentIndices = [
			for (index in 0...arguments.length)
				if (OcamlCallPlan.isOmittedConversion(arguments[index].conversion)) index
		];
		return {
			id: id,
			source: {file: "CallPlanFixture.hx", min: sourceMin, max: sourceMin + 1},
			calleeId: "function-value:matrix:" + id,
			sourceModuleId: "",
			sourceTypeName: "",
			sourceFieldName: "",
			kind: OcamlCallKind.TypedFunctionValue,
			receiver: null,
			arguments: arguments,
			resultKind: resultKind,
			result: result,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, arguments.length, omittedArgumentIndices, true),
			profileEligibility: ["metal", "portable"],
			reason: "fixture represented function-value signature matrix",
			proofId: OcamlCallPlan.functionValueProofId(arguments, resultKind, result),
			proofClaim: "fixture represented function-value signature matrix",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function twoArgumentCall(caller:OcamlFunctionPlanBinding):OcamlCallDecision {
		return {
			id: TWO_CALL_ID,
			source: {file: "CallPlanFixture.hx", min: 2, max: 3},
			calleeId: TWO_CALLEE_ID,
			sourceModuleId: "Arithmetic",
			sourceTypeName: "Arithmetic",
			sourceFieldName: "add",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0), value(1)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(TWO_CALL_ID, 2),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function zeroArgumentCall(caller:OcamlFunctionPlanBinding):OcamlCallDecision {
		return {
			id: ZERO_CALL_ID,
			source: {file: "CallPlanFixture.hx", min: 18, max: 19},
			calleeId: ZERO_CALLEE_ID,
			sourceModuleId: "ZeroArgCalls",
			sourceTypeName: "ZeroArgCalls",
			sourceFieldName: "exactCount",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(ZERO_CALL_ID, 0),
			profileEligibility: ["metal", "portable"],
			reason: "fixture zero-argument signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture zero-argument signature",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function nullableCall(caller:OcamlFunctionPlanBinding, id:String, sourceMin:Int, conversion:OcamlCallCarrierConversion):OcamlCallDecision {
		return {
			id: id,
			source: {file: "CallPlanFixture.hx", min: sourceMin, max: sourceMin + 1},
			calleeId: NULLABLE_CALLEE_ID,
			sourceModuleId: "NullableCalls",
			sourceTypeName: "NullableCalls",
			sourceFieldName: "identity",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [nullableArgument(0, conversion)],
			resultKind: OcamlCallResultKind.Value,
			result: nullableValue(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, 1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function boolCall(caller:OcamlFunctionPlanBinding):OcamlCallDecision {
		return {
			id: BOOL_CALL_ID,
			source: {file: "CallPlanFixture.hx", min: 8, max: 9},
			calleeId: BOOL_CALLEE_ID,
			sourceModuleId: "BoolCalls",
			sourceTypeName: "BoolCalls",
			sourceFieldName: "negate",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [boolValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: boolValue(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(BOOL_CALL_ID, 1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function nullableBoolCall(caller:OcamlFunctionPlanBinding, id:String, sourceMin:Int, conversion:OcamlCallCarrierConversion):OcamlCallDecision {
		return {
			id: id,
			source: {file: "CallPlanFixture.hx", min: sourceMin, max: sourceMin + 1},
			calleeId: NULLABLE_BOOL_CALLEE_ID,
			sourceModuleId: "BoolCalls",
			sourceTypeName: "BoolCalls",
			sourceFieldName: "identityNullable",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [nullableBoolArgument(0, conversion)],
			resultKind: OcamlCallResultKind.Value,
			result: nullableBoolValue(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, 1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function mixedCall(caller:OcamlFunctionPlanBinding, id:String, sourceMin:Int, boolConversion:OcamlCallCarrierConversion,
			intConversion:OcamlCallCarrierConversion):OcamlCallDecision {
		return {
			id: id,
			source: {file: "CallPlanFixture.hx", min: sourceMin, max: sourceMin + 1},
			calleeId: MIXED_CALLEE_ID,
			sourceModuleId: "MixedCalls",
			sourceTypeName: "MixedCalls",
			sourceFieldName: "choose",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [
				value(0),
				nullableBoolArgument(1, boolConversion),
				boolValue(2),
				nullableArgument(3, intConversion)
			],
			resultKind: OcamlCallResultKind.Value,
			result: nullableValue(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, 4),
			profileEligibility: ["metal", "portable"],
			reason: "fixture mixed signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture mixed signature",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function optionalCall(caller:OcamlFunctionPlanBinding, omitted:Bool):OcamlCallDecision {
		final id = omitted ? OPTIONAL_OMITTED_CALL_ID : OPTIONAL_SUPPLIED_CALL_ID;
		return {
			id: id,
			source: {file: "CallPlanFixture.hx", min: omitted ? 20 : 22, max: omitted ? 21 : 23},
			calleeId: OPTIONAL_CALLEE_ID,
			sourceModuleId: "OptionalCalls",
			sourceTypeName: "OptionalCalls",
			sourceFieldName: "optionalInt",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [omitted ? omittedOptionalNullableValue(0) : suppliedOptionalNullableValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, 1, omitted ? [0] : []),
			profileEligibility: ["metal", "portable"],
			reason: "fixture optional call",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture optional call",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function voidCall(caller:OcamlFunctionPlanBinding):OcamlCallDecision {
		return {
			id: VOID_CALL_ID,
			source: {file: "CallPlanFixture.hx", min: 24, max: 25},
			calleeId: VOID_CALLEE_ID,
			sourceModuleId: "VoidCalls",
			sourceTypeName: "VoidCalls",
			sourceFieldName: "withArguments",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0), boolValue(1), stringValue(2)],
			resultKind: OcamlCallResultKind.EffectOnlyVoid,
			result: null,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(VOID_CALL_ID, 3),
			profileEligibility: ["metal", "portable"],
			reason: "fixture effect-only Void call",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture effect-only Void call",
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
	}

	static function standardIMapTarget(operation:OcamlStandardIMapOperation):OcamlStandardIMapCallTarget {
		final formatted = operation == OcamlStandardIMapOperation.ToString;
		return {
			operation: operation,
			keyKind: OcamlStandardIMapKeyKind.StringKey,
			receiverSemanticTypeId: "haxe.IMap<String, Int>",
			receiverCarrierId: "HxMap.string_map",
			keySemanticTypeId: "String",
			valueSemanticTypeId: "Int",
			argumentSemanticTypeIds: operation == OcamlStandardIMapOperation.Set ? ["String", "Int"] : [],
			resultSemanticTypeId: operation == OcamlStandardIMapOperation.Set ? "Void" : "String",
			runtimeModule: "HxMap",
			runtimeFunction: operation == OcamlStandardIMapOperation.Set ? "set_string" : "pairs_string",
			resultForm: formatted ? OcamlStandardIMapResultForm.FormattedEntries : OcamlStandardIMapResultForm.Direct,
			iteratorModule: formatted ? "HxIterator" : null,
			iteratorFunction: formatted ? "of_array" : null,
			keyStringifier: formatted ? OcamlStandardIMapStringifier.ExactString : null,
			valueStringifier: formatted ? OcamlStandardIMapStringifier.ExactInt : null,
			runtimeCapabilities: formatted ? ["haxe-map", "haxe-iterator", "haxe-array", "haxe-string-text"] : ["haxe-map"],
			proofId: OcamlStandardIMapCallContract.PROOF_ID,
			proofClaim: "fixture standard IMap typed target"
		};
	}

	static function standardArrayTarget(operation:OcamlStandardArrayOperation):OcamlStandardArrayCallTarget {
		final argumentSemanticTypeIds = switch (operation) {
			case Concat: ["Array<Int>"];
			case Push | Unshift | Remove | Contains: ["Int"];
			case Insert: ["Int", "Int"];
			case Resize: ["Int"];
			case Splice: ["Int", "Int"];
			case IndexOf | LastIndexOf: ["Int", "Null<Int>"];
			case IndexOfDefault | LastIndexOfDefault: ["Int"];
			case Slice: ["Int", "Null<Int>"];
			case SliceDefault: ["Int"];
			case Sort: ["(Int,Int)->Int"];
			case Map: ["(Int)->String"];
			case Filter: ["(Int)->Bool"];
			case Copy | Pop | Shift | Reverse: [];
			case _: throw 'Unsupported standard Array fixture operation "$operation".';
		};
		final resultSemanticTypeId = switch (operation) {
			case Concat | Copy: "Array<Int>";
			case Push: "Int";
			case Pop | Shift: "Null<Int>";
			case Unshift | Reverse | Insert: "Void";
			case Remove | Contains: "Bool";
			case Resize: "Void";
			case Splice: "Array<Int>";
			case IndexOf | IndexOfDefault | LastIndexOf | LastIndexOfDefault: "Int";
			case Slice | SliceDefault: "Array<Int>";
			case Sort: "Void";
			case Map: "Array<String>";
			case Filter: "Array<Int>";
			case _: throw 'Unsupported standard Array fixture operation "$operation".';
		};
		return {
			operation: operation,
			elementSemanticTypeId: "Int",
			receiverSemanticTypeId: "Array<Int>",
			parameterSemanticTypeIds: argumentSemanticTypeIds.copy(),
			argumentSemanticTypeIds: argumentSemanticTypeIds,
			argumentCompatibilityProofIds: argumentSemanticTypeIds.map(_ -> OcamlStandardArrayCallContract.ARGUMENT_COMPATIBILITY_PROOF_ID),
			resultElementSemanticTypeId: operation == OcamlStandardArrayOperation.Map ? "String" : null,
			resultSemanticTypeId: resultSemanticTypeId,
			resultKind: OcamlStandardArrayCallContract.resultKind(operation),
			runtimeModule: "HxArray",
			runtimeFunction: OcamlStandardArrayCallContract.runtimeFunction(operation),
			runtimeTakesUnitArgument: OcamlStandardArrayCallContract.runtimeTakesUnitArgument(operation),
			runtimeCapabilities: [OcamlStandardArrayCallContract.RUNTIME_CAPABILITY],
			proofId: OcamlStandardArrayCallContract.PROOF_ID,
			proofClaim: OcamlStandardArrayCallContract.PROOF_CLAIM
		};
	}

	static function standardArrayCall(caller:OcamlFunctionPlanBinding, operation:OcamlStandardArrayOperation):OcamlCallDecision {
		final target = standardArrayTarget(operation);
		final id = 'call:standard-array-${operation}-fixture';
		final sourceFieldName = OcamlStandardArrayCallContract.sourceFieldName(operation);
		return {
			id: id,
			source: {
				file: "CallPlanFixture.hx",
				min: 48,
				max: 49
			},
			calleeId: 'Array|Array::$sourceFieldName',
			sourceModuleId: "Array",
			sourceTypeName: "Array",
			sourceFieldName: sourceFieldName,
			kind: OcamlCallKind.StandardArrayMethod,
			receiver: null,
			arguments: [],
			resultKind: OcamlCallPlan.standardArrayCallResultKind(target.resultKind),
			result: null,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, target.argumentSemanticTypeIds.length, [], false, true),
			profileEligibility: ["metal", "portable"],
			reason: "fixture standard Array typed target",
			proofId: target.proofId,
			proofClaim: target.proofClaim,
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision,
			standardArrayTarget: target
		};
	}

	static function standardIMapCall(caller:OcamlFunctionPlanBinding, operation:OcamlStandardIMapOperation):OcamlCallDecision {
		final target = standardIMapTarget(operation);
		final id = operation == OcamlStandardIMapOperation.Set ? STANDARD_IMAP_SET_CALL_ID : STANDARD_IMAP_TO_STRING_CALL_ID;
		final sourceFieldName = OcamlStandardIMapCallContract.sourceFieldName(operation);
		return {
			id: id,
			source: {
				file: "CallPlanFixture.hx",
				min: operation == OcamlStandardIMapOperation.Set ? 52 : 54,
				max: operation == OcamlStandardIMapOperation.Set ? 53 : 55
			},
			calleeId: 'haxe.Constraints|haxe.IMap::$sourceFieldName',
			sourceModuleId: "haxe.Constraints",
			sourceTypeName: "IMap",
			sourceFieldName: sourceFieldName,
			kind: OcamlCallKind.StandardIMapMethod,
			receiver: null,
			arguments: [],
			resultKind: operation == OcamlStandardIMapOperation.Set ? OcamlCallResultKind.EffectOnlyVoid : OcamlCallResultKind.Value,
			result: null,
			evaluationSchedule: OcamlCallPlan.evaluationSchedule(id, target.argumentSemanticTypeIds.length, [], false, true),
			profileEligibility: ["metal", "portable"],
			reason: "fixture standard IMap typed target",
			proofId: OcamlStandardIMapCallContract.PROOF_ID,
			proofClaim: target.proofClaim,
			functionId: caller.functionId,
			programRevision: caller.programRevision,
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision,
			standardIMapTarget: target
		};
	}

	static function copyCall(source:OcamlCallDecision, ?calleeId:String, ?kind:OcamlCallKind, ?arguments:Array<OcamlCallValuePlan>,
			?result:OcamlCallValuePlan, ?bodyRevision:String, ?evaluationSchedule:Array<OcamlCallEvaluationStep>,
			?resultKind:OcamlCallResultKind):OcamlCallDecision {
		return {
			id: source.id,
			source: {file: source.source.file, min: source.source.min, max: source.source.max},
			calleeId: calleeId ?? source.calleeId,
			sourceModuleId: source.sourceModuleId,
			sourceTypeName: source.sourceTypeName,
			sourceFieldName: source.sourceFieldName,
			kind: kind ?? source.kind,
			receiver: null,
			arguments: arguments ?? source.arguments.map(OcamlCallPlan.copyValue),
			resultKind: resultKind ?? source.resultKind,
			result: result ?? OcamlCallPlan.copyOptionalValue(source.result),
			resultMaterialization: source.resultMaterialization,
			evaluationSchedule: (evaluationSchedule ?? source.evaluationSchedule).map(OcamlCallPlan.copyEvaluationStep),
			profileEligibility: source.profileEligibility.copy(),
			reason: source.reason,
			proofId: source.proofId,
			proofClaim: source.proofClaim,
			functionId: source.functionId,
			programRevision: source.programRevision,
			bodyRevision: bodyRevision ?? source.bodyRevision,
			pipelineRevision: source.pipelineRevision,
			standardArrayTarget: source.standardArrayTarget == null ? null : OcamlStandardArrayCallContract.copy(source.standardArrayTarget),
			standardIMapTarget: source.standardIMapTarget == null ? null : OcamlStandardIMapCallContract.copy(source.standardIMapTarget),
			structuralIteratorTarget: source.structuralIteratorTarget == null ? null : OcamlStructuralIteratorCallContract.copy(source.structuralIteratorTarget)
		};
	}

	static function boundary(callee:OcamlFunctionPlanBinding):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:fixture",
			calleeId: CALLEE_ID,
			sourceModuleId: "Arithmetic",
			sourceTypeName: "Arithmetic",
			sourceFieldName: "increment",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function constructorBoundary(callee:OcamlFunctionPlanBinding):OcamlCallableBoundaryPlan {
		return {
			id: "construction-boundary:fixture",
			calleeId: CONSTRUCTOR_CALLEE_ID,
			sourceModuleId: "Counter",
			sourceTypeName: "Counter",
			sourceFieldName: "new",
			kind: OcamlCallKind.DirectHaxeConstructor,
			receiver: null,
			arguments: [value(0)],
			resultKind: OcamlCallResultKind.Value,
			result: nominalCounterValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture allocation, exact constructor body, and nominal instance result",
			proofId: OcamlCallPlan.DIRECT_CONSTRUCTOR_SIGNATURE_PROOF_ID,
			proofClaim: "fixture allocation, exact constructor body, and nominal instance result",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function twoArgumentBoundary(callee:OcamlFunctionPlanBinding):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:two-argument-fixture",
			calleeId: TWO_CALLEE_ID,
			sourceModuleId: "Arithmetic",
			sourceTypeName: "Arithmetic",
			sourceFieldName: "add",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0), value(1)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function zeroArgumentBoundary(callee:OcamlFunctionPlanBinding):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:zero-argument-fixture",
			calleeId: ZERO_CALLEE_ID,
			sourceModuleId: "ZeroArgCalls",
			sourceTypeName: "ZeroArgCalls",
			sourceFieldName: "exactCount",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture zero-argument signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture zero-argument signature",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function nullableBoundary(callee:OcamlFunctionPlanBinding):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:nullable-fixture",
			calleeId: NULLABLE_CALLEE_ID,
			sourceModuleId: "NullableCalls",
			sourceTypeName: "NullableCalls",
			sourceFieldName: "identity",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [nullableValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: nullableValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function boolBoundary(callee:OcamlFunctionPlanBinding):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:bool-fixture",
			calleeId: BOOL_CALLEE_ID,
			sourceModuleId: "BoolCalls",
			sourceTypeName: "BoolCalls",
			sourceFieldName: "negate",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [boolValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: boolValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function nullableBoolBoundary(callee:OcamlFunctionPlanBinding, ?result:OcamlCallValuePlan):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:nullable-bool-fixture",
			calleeId: NULLABLE_BOOL_CALLEE_ID,
			sourceModuleId: "BoolCalls",
			sourceTypeName: "BoolCalls",
			sourceFieldName: "identityNullable",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [nullableBoolValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: result ?? nullableBoolValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function mixedBoundary(callee:OcamlFunctionPlanBinding):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:mixed-fixture",
			calleeId: MIXED_CALLEE_ID,
			sourceModuleId: "MixedCalls",
			sourceTypeName: "MixedCalls",
			sourceFieldName: "choose",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0), nullableBoolValue(1), boolValue(2), nullableValue(3)],
			resultKind: OcamlCallResultKind.Value,
			result: nullableValue(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture mixed signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture mixed signature",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function optionalBoundary(callee:OcamlFunctionPlanBinding):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:optional-fixture",
			calleeId: OPTIONAL_CALLEE_ID,
			sourceModuleId: "OptionalCalls",
			sourceTypeName: "OptionalCalls",
			sourceFieldName: "optionalInt",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [optionalNullableValue(0)],
			resultKind: OcamlCallResultKind.Value,
			result: value(-1),
			profileEligibility: ["metal", "portable"],
			reason: "fixture optional signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture optional signature",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function voidBoundary(callee:OcamlFunctionPlanBinding):OcamlCallableBoundaryPlan {
		return {
			id: "callable-boundary:void-fixture",
			calleeId: VOID_CALLEE_ID,
			sourceModuleId: "VoidCalls",
			sourceTypeName: "VoidCalls",
			sourceFieldName: "withArguments",
			kind: OcamlCallKind.DirectStaticHaxeMethod,
			receiver: null,
			arguments: [value(0), boolValue(1), stringValue(2)],
			resultKind: OcamlCallResultKind.EffectOnlyVoid,
			result: null,
			profileEligibility: ["metal", "portable"],
			reason: "fixture effect-only Void signature",
			proofId: OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID,
			proofClaim: "fixture effect-only Void signature",
			functionId: callee.functionId,
			programRevision: callee.programRevision,
			bodyRevision: callee.bodyRevision,
			pipelineRevision: callee.pipelineRevision
		};
	}

	static function seal(registry:OcamlFunctionPlanRegistry, owner:OcamlFunctionPlanBinding, calls:OcamlCallPlan, callable:Null<OcamlCallableBoundaryPlan>,
			?construction:Null<OcamlCallableBoundaryPlan>):Void {
		final localIdentities = LexicalLocalIdentityPlan.build(owner.functionId, null);
		registry.sealFunction(owner, localIdentities, OcamlLocalStoragePlanner.planExpressions([], localIdentities), new OcamlLocalRepresentationPlan([]),
			new OcamlContainerElementPlan([]), new OcamlBytesAccessPlan([]), new OcamlBytesMutationPlan([]), new OcamlBytesProducerPlan([]),
			new OcamlBytesReadPlan([]), new OcamlIMapInterfacePlan(owner, new ObjectMap(), new ObjectMap()), calls, OcamlControlPlan.notAdmitted(owner),
			callable, null, construction);
	}

	/** Returns one real typed method body for the syntax-handoff lifecycle test. */
	static function syntaxInputData():ClassFuncData {
		return switch (Context.getType("SyntaxInputFixture")) {
			case TInst(classReference, _):
				final classType = classReference.get();
				final field = Lambda.find(classType.fields.get(), candidate -> candidate.name == "calculate");
				if (field == null)
					Context.error("The syntax-input fixture has no calculate method.", Context.currentPos());
				final data = field.findFuncData(classType, false);
				if (data == null || data.expr == null)
					Context.error("The syntax-input fixture calculate method has no typed body.", Context.currentPos());
				data;
			case _:
				Context.error("The syntax-input fixture did not type as a class.", Context.currentPos());
		}
	}

	/**
		Proves the syntax handoff observes one final body exactly once.

		The same test then replaces the body after sealing and checks that the
		remaining observation still rejects the stale plan. This guards the
		performance cut without weakening the exact-body safety boundary.
	**/
	static function assertFunctionSyntaxInputUsesOneObservation():Void {
		final data = syntaxInputData();
		data.bindProgramRevision(PROGRAM_REVISION);
		final registry = new OcamlFunctionPlanRegistry();
		registry.beginProgram(PROGRAM_REVISION);
		final binding = registry.planningBindingFor(data);
		final externalLocals = data.tfunc == null ? [] : data.tfunc.args.map(argument -> argument.v);
		final localIdentities = LexicalLocalIdentityPlan.build(binding.functionId, data.expr, externalLocals);
		registry.sealFunction(binding, localIdentities, OcamlLocalStoragePlanner.planExpression(data.expr, localIdentities),
			new OcamlLocalRepresentationPlan([]), new OcamlContainerElementPlan([]), new OcamlBytesAccessPlan([]), new OcamlBytesMutationPlan([]),
			new OcamlBytesProducerPlan([]), new OcamlBytesReadPlan([]), new OcamlIMapInterfacePlan(binding, new ObjectMap(), new ObjectMap()),
			new OcamlCallPlan([]), OcamlControlPlan.notAdmitted(binding), null, null);

		FunctionBodyRevision.resetDigestCallCount();
		final syntaxInput = registry.functionSyntaxInputFor(data);
		if (FunctionBodyRevision.getDigestCallCount() != 1)
			Context.error("One syntax handoff observed the final typed body more than once.", Context.currentPos());
		if (syntaxInput.plan.binding.functionId != binding.functionId || syntaxInput.localIdentities.ownerId != binding.functionId)
			Context.error("The syntax handoff returned facts for a different function.", Context.currentPos());
		if (syntaxInput.constructionBoundary != null)
			Context.error("An ordinary method received a constructor boundary.", Context.currentPos());

		final sealedBody = data.expr;
		data.setExpr({
			expr: TBlock([sealedBody]),
			pos: sealedBody.pos,
			t: sealedBody.t
		});
		expectThrows("planned-body-revision-mismatch", () -> registry.functionSyntaxInputFor(data));
	}

	/** Proves preliminary carrier questions evaluate only the requested calls. */
	static function assertPreliminaryCallFactsAreLazy():Void {
		final representations = new OcamlRepresentationRegistry();
		representations.beginProgram(PROGRAM_REVISION);
		final caller = binding("PreliminaryCallFactsFixture|PreliminaryCallFactsFixture::caller", "body:preliminary-call-facts");
		final typed = Context.typeExpr(macro {
			PreliminaryCallFactsFixture.identity("first");
			PreliminaryCallFactsFixture.identity("second");
			PreliminaryCallFactsFixture.identity("third");
			final nested = function() {
				return PreliminaryCallFactsFixture.identity("nested");
			};
		});
		final expressions = switch (typed.expr) {
			case TBlock(children): children;
			case _: Context.error("The preliminary-call fixture did not type as a block.", typed.pos);
		}
		final complete = new OcamlCallPlanner(representations, caller).plan(typed);
		if (complete.decisions().length != 4)
			Context.error("The complete call planner must observe three direct calls and the call inside a nested function.", typed.pos);

		final preliminary = new OcamlCallPlanner(representations, caller);
		if (!preliminary.preliminaryProducesExactString(expressions[0])
			|| preliminary.preliminaryProducesNullableBool(expressions[0])
			|| preliminary.preliminaryPreservesNullableBoolArgument(expressions[0], 0)) {
			Context.error("The on-demand preliminary facts disagree with the complete exact-String call plan.", expressions[0].pos);
		}
		if (preliminary.getPreliminaryDecisionEvaluationCount() != 1)
			Context.error("Repeated facts for one call evaluated more than that one call occurrence.", expressions[0].pos);
		if (!preliminary.preliminaryProducesExactString(expressions[1]) || preliminary.getPreliminaryDecisionEvaluationCount() != 2)
			Context.error("Requesting a second preliminary call did not evaluate exactly one additional occurrence.", expressions[1].pos);

		final reused = new OcamlCallPlanner(representations, caller).plan(typed, preliminary);
		if (reused.revision != complete.revision || reused.decisions().length != complete.decisions().length)
			Context.error("Reusing on-demand preliminary decisions changed the complete final call plan.", typed.pos);
		final foreign = new OcamlCallPlanner(representations, binding("PreliminaryCallFactsFixture|foreign", "body:foreign"));
		expectThrows("invalid-preliminary-reuse", () -> new OcamlCallPlanner(representations, caller).plan(typed, foreign));
	}

	/** Proves an enum carrier cannot admit an unrelated function-value producer. */
	static function assertEnumFunctionValueRequiresProducer():Void {
		final typed = Context.typeExpr(macro {
			function parse(text:String):Null<PreliminaryCallFactsEnum> {
				return text.length == 0 ? null : PreliminaryCallFactsEnum.Ready;
			}
			final parsed = parse("ready");
		});
		var call:Null<TypedExpr> = null;
		var callee:Null<TypedExpr> = null;
		var arguments:Null<Array<TypedExpr>> = null;
		function visit(expression:TypedExpr):Void {
			switch (expression.expr) {
				case TCall(foundCallee = {expr: TLocal(local)}, foundArguments) if (local.name == "parse"):
					call = expression;
					callee = foundCallee;
					arguments = foundArguments;
				case _:
			}
			TypedExprTools.iter(expression, visit);
		}
		visit(typed);
		if (call == null || callee == null || arguments == null)
			Context.error("The enum function-value fixture has no typed call.", typed.pos);

		final representations = new OcamlRepresentationRegistry();
		representations.beginProgram(PROGRAM_REVISION);
		final descriptor = OcamlNativeEnumRepresentation.select(Context.getType("PreliminaryCallFactsEnum"), new CompilationContext());
		if (descriptor == null)
			Context.error("The enum function-value fixture has no native enum descriptor.", typed.pos);
		representations.selectNativeEnum(descriptor);
		representations.selectNullableNativeEnum(descriptor);
		final caller = binding("PreliminaryCallFactsFixture|PreliminaryCallFactsFixture::enumCaller", "body:enum-function-value");
		if (OcamlCallPlanner.isAdmittedFunctionValueCall(callee, arguments, call.t, representations))
			Context.error("A program-wide enum carrier was mistaken for occurrence-level function producer proof.", call.pos);
		final unproven = new OcamlCallPlanner(representations, caller).plan(typed);
		if (unproven.decisions().length != 0)
			Context.error("An enum-returning function value was planned without its exact producer.", call.pos);
		final proven = new OcamlCallPlanner(representations, caller, null, null,
			(_, semanticTypeId) -> semanticTypeId == 'Null<${descriptor.semanticTypeId}>').plan(typed);
		if (proven.decisions().length != 1
			|| proven.decisions()[0].result == null
			|| proven.decisions()[0].result.outputSemanticTypeId != 'Null<${descriptor.semanticTypeId}>'
			|| proven.decisionFor(call) == null) {
			Context.error("The exact nested-function producer did not authorize its enum result call.", call.pos);
		}
	}

	/** Proves a direct call uses its exact published declaration, not only a matching name. */
	static function assertEnumDirectCallRequiresDeclaration():Void {
		final typed = Context.typeExpr(macro PreliminaryCallFactsEnumProducer.select("ready"));
		final representations = new OcamlRepresentationRegistry();
		representations.beginProgram(PROGRAM_REVISION);
		final descriptor = OcamlNativeEnumRepresentation.select(Context.getType("PreliminaryCallFactsEnum"), new CompilationContext());
		if (descriptor == null)
			Context.error("The direct enum-call fixture has no native enum descriptor.", typed.pos);
		representations.selectNativeEnum(descriptor);
		final caller = binding("PreliminaryCallFactsFixture|PreliminaryCallFactsFixture::enumDirectCaller", "body:enum-direct-call");
		final unpublished = new OcamlCallPlanner(representations, caller, null, null, null, _ -> null).plan(typed);
		if (unpublished.decisions().length != 0)
			Context.error("A program-wide enum carrier invented an unpublished direct method declaration.", typed.pos);
		final declaration = switch (typed.expr) {
			case TCall({expr: TField(_, FStatic(owner, field))}, _):
				OcamlCallPlanner.declarationFor(owner.get(), field.get(), true, representations, caller.programRevision, caller.pipelineRevision);
			case _: null;
		};
		if (declaration == null)
			Context.error("The direct enum-call fixture did not produce its typed declaration.", typed.pos);
		final published = new OcamlCallPlanner(representations, caller, null, null, null, _ -> declaration).plan(typed);
		if (published.decisions().length != 1 || published.decisionFor(typed) == null)
			Context.error("A published direct enum method did not retain its exact call decision.", typed.pos);
		for (callerPipeline in [
			OcamlFunctionPlanRegistry.NESTED_FUNCTION_PIPELINE_REVISION,
			OcamlFunctionPlanRegistry.STANDALONE_PIPELINE_REVISION
		]) {
			final distinctCaller:OcamlFunctionPlanBinding = {
				functionId: caller.functionId,
				programRevision: caller.programRevision,
				bodyRevision: caller.bodyRevision,
				pipelineRevision: callerPipeline
			};
			final planned = new OcamlCallPlanner(representations, distinctCaller, null, null, null, _ -> declaration).plan(typed);
			if (planned.decisions().length != 1 || planned.decisions()[0].pipelineRevision != callerPipeline)
				Context.error("A nested or standalone caller lost its own pipeline when using an ordinary declaration.", typed.pos);
		}
		final incompatible = OcamlCallPlan.copyDeclaration(declaration);
		incompatible.arguments.pop();
		OcamlCallPlan.requireCallableDeclarationPlan(incompatible);
		expectThrows("catalog-mismatch", () -> new OcamlCallPlanner(representations, caller, null, null, null, _ -> incompatible).plan(typed));
		final wrongCarrier = OcamlCallPlan.copyDeclaration(declaration);
		wrongCarrier.arguments[0] = value(0);
		OcamlCallPlan.requireCallableDeclarationPlan(wrongCarrier);
		expectThrows("catalog-mismatch", () -> new OcamlCallPlanner(representations, caller, null, null, null, _ -> wrongCarrier).plan(typed));
		final otherRequest:OcamlFunctionPlanBinding = {
			functionId: caller.functionId,
			programRevision: "program:other-request",
			bodyRevision: caller.bodyRevision,
			pipelineRevision: caller.pipelineRevision
		};
		expectThrows("catalog-mismatch", () -> new OcamlCallPlanner(representations, otherRequest, null, null, null, _ -> declaration).plan(typed));
	}

	static function expectThrows(code:String, operation:Void->Void):Void {
		expectedFailureIndex += 1;
		var message:Null<String> = null;
		try {
			operation();
		} catch (error:Dynamic) {
			message = Std.string(error);
		}
		if (message == null || message.indexOf(code) < 0)
			Context.error('Expected failure $expectedFailureIndex containing "$code", received ${message == null ? "no failure" : message}.',
				Context.currentPos());
	}

	/**
		Proves that whole-program validation runs before Reflaxe writes files.

		The compiler is given an extra output file, then its target-owned call
		registry is deliberately left without the callee's final boundary. The
		expected validation error must occur before that sentinel file exists.
	**/
	static function expectPreWriteValidation(caller:OcamlFunctionPlanBinding, selectedCall:OcamlCallDecision):Void {
		final outputDirectory = ".tmp/reflaxe-ocaml-call-plan-prewrite";
		final sentinel = outputDirectory + "/must-not-exist.ml";
		if (sys.FileSystem.exists(sentinel))
			sys.FileSystem.deleteFile(sentinel);
		if (sys.FileSystem.exists(outputDirectory))
			sys.FileSystem.deleteDirectory(outputDirectory);

		final compiler = new OcamlCompiler();
		compiler.functionPlanRegistry.beginProgram(PROGRAM_REVISION);
		compiler.functionPlanRegistry.registerCallableDeclaration(declaration());
		seal(compiler.functionPlanRegistry, caller, new OcamlCallPlan([selectedCall]), null);
		compiler.setOutputDir(outputDirectory);
		compiler.setExtraFile("must-not-exist.ml", "must not be written");

		expectThrows("missing-callable", () -> compiler.generateFiles());
		if (sys.FileSystem.exists(sentinel))
			Context.error("Whole-program call validation ran after Reflaxe wrote the sentinel output file.", Context.currentPos());
		if (sys.FileSystem.exists(outputDirectory))
			sys.FileSystem.deleteDirectory(outputDirectory);
	}

	/** Extracts one typed anonymous-function body for structural control tests. */
	static function typedFunctionBody(expression:Expr):TypedExpr {
		final typed = Context.typeExpr(expression);
		return switch (typed.expr) {
			case TFunction(func):
				func.expr;
			case _:
				Context.error("Expected the control-flow fixture to type as an anonymous function.", expression.pos);
		}
	}

	public static macro function run():Expr {
		IntegerCallArgumentChecks.run();
		CallableInvocationCalleeChecks.run();
		EnumFunctionProducerFixture.checkMutation();
		EnumFunctionProducerFixture.checkDeclarationOrder();
		assertFunctionSyntaxInputUsesOneObservation();
		assertPreliminaryCallFactsAreLazy();
		assertEnumFunctionValueRequiresProducer();
		assertEnumDirectCallRequiresDeclaration();
		final exactArrayType = Context.typeExpr(macro([] : Array<Int>)).t;
		if (!OcamlStandardArrayCallContract.isArrayType(exactArrayType))
			Context.error("The standard Array call contract rejected an exact Array<Int> receiver.", Context.currentPos());

		final directReturn = typedFunctionBody(macro function():Int {
			return 1;
		});
		final bothIfBranchesReturn = typedFunctionBody(macro function(flag:Bool):Int {
			if (flag)
				return 1;
			else
				return 2;
		});
		final switchWithDefaultReturns = typedFunctionBody(macro function(value:Int):Int {
			switch (value) {
				case 0:
					return 1;
				default:
					return 2;
			}
		});
		final tryAndCatchReturn = typedFunctionBody(macro function():Int {
			try {
				return 1;
			} catch (_:Dynamic) {
				return 2;
			}
		});
		final partialReturn = typedFunctionBody(macro function(flag:Bool):Void {
			if (flag)
				return;
			final ignored = 0;
		});
		final loopReturn = typedFunctionBody(macro function():Void {
			while (true)
				return;
		});
		if (!OcamlControlFlowFacts.definitelyReturns(directReturn)
			|| !OcamlControlFlowFacts.definitelyReturns(bothIfBranchesReturn)
			|| !OcamlControlFlowFacts.definitelyReturns(switchWithDefaultReturns)
			|| !OcamlControlFlowFacts.definitelyReturns(tryAndCatchReturn)) {
			Context.error("A structurally complete explicit-return fixture was not recognized.", Context.currentPos());
		}
		if (OcamlControlFlowFacts.definitelyReturns(partialReturn) || OcamlControlFlowFacts.definitelyReturns(loopReturn)) {
			Context.error("A fall-through or loop-only fixture was incorrectly treated as an all-path explicit return.", Context.currentPos());
		}

		final stringArgument = stringValue(0);
		OcamlCallPlan.requireCallValue(stringArgument, 0, "exact String fixture");
		final wrongStringCarrier = OcamlCallPlan.copyValue(stringArgument);
		Reflect.setField(wrongStringCarrier, "outputCarrierTypeId", "Obj.t");
		expectThrows("invalid identity crossing", () -> OcamlCallPlan.requireCallValue(wrongStringCarrier, 0, "wrong String carrier fixture"));
		final wrongStringRepresentation = OcamlCallPlan.copyValue(stringArgument);
		Reflect.setField(wrongStringRepresentation, "inputRepresentationId", "representation:String:mutable-local-storage");
		expectThrows("invalid identity crossing", () -> OcamlCallPlan.requireCallValue(wrongStringRepresentation, 0, "wrong String representation fixture"));
		final missingStringProof = OcamlCallPlan.copyValue(stringArgument);
		Reflect.setField(missingStringProof, "proofId", "");
		expectThrows("invalid index or empty conversion proof", () -> OcamlCallPlan.requireCallValue(missingStringProof, 0, "missing String proof fixture"));
		final dynamicBoundaryValue = dynamicValue(0, OcamlCallCarrierConversion.Identity);
		OcamlCallPlan.requireCallValue(dynamicBoundaryValue, 0, "Dynamic boundary fixture");
		final dynamicCallValue = dynamicValue(0, OcamlCallCarrierConversion.PreserveDynamicCarrier);
		OcamlCallPlan.requireCallValue(dynamicCallValue, 0, "Dynamic call fixture");
		final wrongDynamicCarrier = OcamlCallPlan.copyValue(dynamicCallValue);
		Reflect.setField(wrongDynamicCarrier, "outputCarrierTypeId", "string");
		expectThrows("must preserve one exact Dynamic Obj.t carrier",
			() -> OcamlCallPlan.requireCallValue(wrongDynamicCarrier, 0, "wrong Dynamic carrier fixture"));
		final wrongDynamicProof = OcamlCallPlan.copyValue(dynamicCallValue);
		Reflect.setField(wrongDynamicProof, "proofId", "identity-call-carrier-v1");
		expectThrows("must preserve one exact Dynamic Obj.t carrier",
			() -> OcamlCallPlan.requireCallValue(wrongDynamicProof, 0, "wrong Dynamic proof fixture"));
		final boxedDynamicInt = dynamicBoxValue(0, "Int", "int", OcamlCallCarrierConversion.BoxConcreteToDynamic);
		final boxedDynamicString = dynamicBoxValue(0, "String", "string", OcamlCallCarrierConversion.BoxConcreteToDynamic);
		final boxedDynamicNominal = dynamicBoxValue(0, "Box", "box_t", OcamlCallCarrierConversion.BoxConcreteToDynamic);
		final boxedDynamicBool = dynamicBoxValue(0, "Bool", "bool", OcamlCallCarrierConversion.BoxExactBoolToDynamic);
		for (value in [boxedDynamicInt, boxedDynamicString, boxedDynamicNominal, boxedDynamicBool])
			OcamlCallPlan.requireCallValue(value, 0, "concrete-to-Dynamic fixture");
		final dynamicBoxAsResult = OcamlCallPlan.copyValue(boxedDynamicInt);
		Reflect.setField(dynamicBoxAsResult, "index", -1);
		expectThrows("must box one admitted non-Bool value",
			() -> OcamlCallPlan.requireCallValue(dynamicBoxAsResult, -1, "Dynamic box used as result fixture"));
		final dynamicBoolWrongProof = OcamlCallPlan.copyValue(boxedDynamicBool);
		Reflect.setField(dynamicBoolWrongProof, "proofId", "dynamic-call-box-concrete-v1");
		expectThrows("distinguishable runtime Bool carrier",
			() -> OcamlCallPlan.requireCallValue(dynamicBoolWrongProof, 0, "wrong Dynamic Bool proof fixture"));
		final unboxedIntResult = unboxedNullableIntValue(-1);
		OcamlCallPlan.requireCallValue(unboxedIntResult, -1, "unboxed nullable Int result fixture");
		final unboxedIntArgument = unboxedNullableIntValue(0);
		OcamlCallPlan.requireCallValue(unboxedIntArgument, 0, "unboxed nullable Int argument fixture");
		final unboxedIntWrongInputCarrier = OcamlCallPlan.copyValue(unboxedIntResult);
		Reflect.setField(unboxedIntWrongInputCarrier, "inputCarrierTypeId", "int");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(unboxedIntWrongInputCarrier, -1, "wrong unboxed Int input carrier fixture"));
		final unboxedIntWrongOutputSemantic = OcamlCallPlan.copyValue(unboxedIntResult);
		Reflect.setField(unboxedIntWrongOutputSemantic, "outputSemanticTypeId", "Null<Int>");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(unboxedIntWrongOutputSemantic, -1, "wrong unboxed Int output semantic fixture"));
		final unboxedIntWrongOutputCarrier = OcamlCallPlan.copyValue(unboxedIntResult);
		Reflect.setField(unboxedIntWrongOutputCarrier, "outputCarrierTypeId", "Obj.t");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(unboxedIntWrongOutputCarrier, -1, "wrong unboxed Int output carrier fixture"));
		final unboxedIntWrongProof = OcamlCallPlan.copyValue(unboxedIntResult);
		Reflect.setField(unboxedIntWrongProof, "proofId", "nullable-int-call-box-v1");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(unboxedIntWrongProof, -1, "wrong unboxed Int proof fixture"));
		final unboxedIntAsReceiver = OcamlCallPlan.copyValue(unboxedIntResult);
		Reflect.setField(unboxedIntAsReceiver, "index", -2);
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(unboxedIntAsReceiver, -2, "unboxed Int used as receiver fixture"));
		final unboxedIntAsOptional = OcamlCallPlan.copyValue(unboxedIntResult);
		Reflect.setField(unboxedIntAsOptional, "parameterOptional", true);
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(unboxedIntAsOptional, -1, "unboxed optional Int result fixture"));

		final unboxedBoolResult = unboxedNullableBoolValue(-1);
		OcamlCallPlan.requireCallValue(unboxedBoolResult, -1, "unboxed nullable Bool result fixture");
		final unboxedBoolArgument = unboxedNullableBoolValue(0);
		OcamlCallPlan.requireCallValue(unboxedBoolArgument, 0, "unboxed nullable Bool argument fixture");
		final unboxedBoolWrongOutput = OcamlCallPlan.copyValue(unboxedBoolResult);
		Reflect.setField(unboxedBoolWrongOutput, "outputSemanticTypeId", "Int");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(unboxedBoolWrongOutput, -1, "wrong unboxed Bool output semantic fixture"));
		final unboxedBoolWrongProof = OcamlCallPlan.copyValue(unboxedBoolResult);
		Reflect.setField(unboxedBoolWrongProof, "proofId", "nullable-bool-call-box-v1");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(unboxedBoolWrongProof, -1, "wrong unboxed Bool proof fixture"));
		final unboxedBoolAsOptional = OcamlCallPlan.copyValue(unboxedBoolResult);
		Reflect.setField(unboxedBoolAsOptional, "parameterOptional", true);
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(unboxedBoolAsOptional, -1, "unboxed optional Bool result fixture"));

		final caller = binding("Main|Main::main", "body:caller");
		final callee = binding("Arithmetic|Arithmetic::increment", "body:callee");
		final selectedGenericIdentityCall = genericIdentityCall(caller);
		OcamlCallPlan.requireCall(selectedGenericIdentityCall);
		final genericIdentityPlan = new OcamlCallPlan([selectedGenericIdentityCall]);
		if (genericIdentityPlan.runtimeUsePlanFor(selectedGenericIdentityCall.id) != null)
			Context.error("A concrete generic identity call unexpectedly owns a private runtime-use plan.", Context.currentPos());
		final genericIdentityRegistry = new OcamlFunctionPlanRegistry();
		genericIdentityRegistry.beginProgram(PROGRAM_REVISION);
		seal(genericIdentityRegistry, caller, genericIdentityPlan, null);
		genericIdentityRegistry.validateCallGraph();
		final wrongGenericIdentityResult = copyCall(selectedGenericIdentityCall, null, null, null, value(-1));
		expectThrows("does not preserve one exact generic identity carrier", () -> OcamlCallPlan.requireCall(wrongGenericIdentityResult));
		final wrongGenericIdentityProof = copyCall(selectedGenericIdentityCall);
		Reflect.setField(wrongGenericIdentityProof, "proofId", OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID);
		expectThrows("mismatched generic identity proof", () -> OcamlCallPlan.requireCall(wrongGenericIdentityProof));
		final boolRuntimeCall = copyCall(call(caller), null, null, [boxedDynamicBool]);
		final boolRuntimeCallPlan = new OcamlCallPlan([boolRuntimeCall]);
		final boolRuntimeUsePlan = boolRuntimeCallPlan.runtimeUsePlanFor(boolRuntimeCall.id);
		if (boolRuntimeUsePlan == null)
			Context.error("The sealed Bool-to-Dynamic call argument has no runtime-use plan.", Context.currentPos());
		OcamlCallRuntimeUseContract.requireForCall(boolRuntimeCall, boolRuntimeUsePlan);
		if (boolRuntimeUsePlan.runtimeRequirementIds.length != 1
			|| boolRuntimeUsePlan.runtimeUseOccurrences.length != 1
			|| boolRuntimeUsePlan.runtimeUseOccurrences[0].ownerId != boolRuntimeCall.id
			|| boolRuntimeUsePlan.runtimeUseOccurrences[0].exactSymbol != "HxRuntime.box_bool"
			|| boolRuntimeUsePlan.runtimeUseOccurrences[0].role != "box-dynamic-bool-argument:0") {
			Context.error("The Bool-to-Dynamic call argument does not own one exact HxRuntime.box_bool occurrence.", Context.currentPos());
		}
		final missingBoolRuntimeUse = OcamlCallRuntimeUseContract.copy(boolRuntimeUsePlan);
		Reflect.setField(missingBoolRuntimeUse, "runtimeUseOccurrences", []);
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(boolRuntimeCall, missingBoolRuntimeUse));
		final wrongBoolRuntimeSymbol = OcamlCallRuntimeUseContract.copy(boolRuntimeUsePlan);
		Reflect.setField(wrongBoolRuntimeSymbol.runtimeUseOccurrences[0], "exactSymbol", "HxRuntime.unbox_bool_or_obj");
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(boolRuntimeCall, wrongBoolRuntimeSymbol));
		final wrongBoolRuntimeSlot = OcamlCallRuntimeUseContract.copy(boolRuntimeUsePlan);
		Reflect.setField(wrongBoolRuntimeSlot.runtimeUseOccurrences[0], "role", "box-dynamic-bool-argument:1");
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(boolRuntimeCall, wrongBoolRuntimeSlot));
		final duplicateBoolRuntimeUse = OcamlCallRuntimeUseContract.copy(boolRuntimeUsePlan);
		Reflect.setField(duplicateBoolRuntimeUse, "runtimeUseOccurrences", [
			duplicateBoolRuntimeUse.runtimeUseOccurrences[0],
			duplicateBoolRuntimeUse.runtimeUseOccurrences[0]
		]);
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(boolRuntimeCall, duplicateBoolRuntimeUse));
		final staleBoolRuntimeUse = OcamlCallRuntimeUseContract.copy(boolRuntimeUsePlan);
		Reflect.setField(staleBoolRuntimeUse.runtimeUseOccurrences[0], "planRevision", "sha256:stale");
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(boolRuntimeCall, staleBoolRuntimeUse));
		final wrongBoolRuntimeOwner = OcamlCallRuntimeUseContract.copy(boolRuntimeUsePlan);
		Reflect.setField(wrongBoolRuntimeOwner.runtimeUseOccurrences[0], "ownerId", "call:other");
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(boolRuntimeCall, wrongBoolRuntimeOwner));
		final wrongBoolRuntimeProfile = OcamlCallRuntimeUseContract.copy(boolRuntimeUsePlan);
		Reflect.setField(wrongBoolRuntimeProfile.runtimeUseOccurrences[0], "profileEligibility", ["portable"]);
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(boolRuntimeCall, wrongBoolRuntimeProfile));
		final untypedVoidCall = copyCall(voidCall(caller));
		Reflect.setField(untypedVoidCall, "resultMaterialization", OcamlCallResultMaterialization.UntypedVoidAsDynamicNull);
		OcamlCallPlan.requireCall(untypedVoidCall);
		final untypedVoidCallPlan = new OcamlCallPlan([untypedVoidCall]);
		final untypedVoidRuntimeUse = untypedVoidCallPlan.runtimeUsePlanFor(untypedVoidCall.id);
		if (untypedVoidRuntimeUse == null
			|| untypedVoidRuntimeUse.runtimeRequirementIds.length != 1
			|| untypedVoidRuntimeUse.runtimeUseOccurrences.length != 1
			|| untypedVoidRuntimeUse.runtimeUseOccurrences[0].exactSymbol != "HxRuntime.hx_null"
			|| untypedVoidRuntimeUse.runtimeUseOccurrences[0].role != "untyped-void-result-null") {
			Context.error("An untyped Void call result does not own one exact Haxe null occurrence.", Context.currentPos());
		}
		final wrongUntypedVoidMaterialization = copyCall(untypedVoidCall);
		Reflect.setField(wrongUntypedVoidMaterialization, "resultMaterialization", "box-ocaml-unit");
		expectThrows("unsupported result materialization", () -> OcamlCallPlan.requireCall(wrongUntypedVoidMaterialization));
		final wrongBoolRuntimeCall = OcamlCallRuntimeUseContract.copy(boolRuntimeUsePlan);
		Reflect.setField(wrongBoolRuntimeCall, "callId", "call:other");
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(boolRuntimeCall, wrongBoolRuntimeCall));
		final plainReferenceAuthority = new OcamlRuntimeUseAuthority(boolRuntimeUsePlan.planRevision, "portable",
			OcamlCallRuntimeRequirementRecorder.requirements(boolRuntimeCall, boolRuntimeUsePlan), boolRuntimeUsePlan.runtimeUseOccurrences);
		expectThrows("plain private runtime reference",
			() -> plainReferenceAuthority.reconcileExpression(OcamlExpr.EField(OcamlExpr.EIdent("HxRuntime"), "box_bool")));
		final plainIntCallPlan = new OcamlCallPlan([call(caller)]);
		if (plainIntCallPlan.runtimeUsePlanFor(CALL_ID) != null)
			Context.error("An identity-only Int call unexpectedly owns a private runtime-use plan.", Context.currentPos());

		final selectedArrayConcat = standardArrayCall(caller, OcamlStandardArrayOperation.Concat);
		final selectedArrayCopy = standardArrayCall(caller, OcamlStandardArrayOperation.Copy);
		final selectedArrayPush = standardArrayCall(caller, OcamlStandardArrayOperation.Push);
		final selectedArrayPop = standardArrayCall(caller, OcamlStandardArrayOperation.Pop);
		final selectedArrayShift = standardArrayCall(caller, OcamlStandardArrayOperation.Shift);
		final selectedArrayUnshift = standardArrayCall(caller, OcamlStandardArrayOperation.Unshift);
		final selectedArrayReverse = standardArrayCall(caller, OcamlStandardArrayOperation.Reverse);
		final selectedArrayInsert = standardArrayCall(caller, OcamlStandardArrayOperation.Insert);
		final selectedArrayRemove = standardArrayCall(caller, OcamlStandardArrayOperation.Remove);
		final selectedArrayContains = standardArrayCall(caller, OcamlStandardArrayOperation.Contains);
		final selectedArrayResize = standardArrayCall(caller, OcamlStandardArrayOperation.Resize);
		final selectedArraySplice = standardArrayCall(caller, OcamlStandardArrayOperation.Splice);
		final selectedArrayIndexOf = standardArrayCall(caller, OcamlStandardArrayOperation.IndexOf);
		final selectedArrayLastIndexOf = standardArrayCall(caller, OcamlStandardArrayOperation.LastIndexOf);
		final selectedArrayIndexOfDefault = standardArrayCall(caller, OcamlStandardArrayOperation.IndexOfDefault);
		final selectedArrayLastIndexOfDefault = standardArrayCall(caller, OcamlStandardArrayOperation.LastIndexOfDefault);
		final selectedArraySlice = standardArrayCall(caller, OcamlStandardArrayOperation.Slice);
		final selectedArraySliceDefault = standardArrayCall(caller, OcamlStandardArrayOperation.SliceDefault);
		final selectedArraySort = standardArrayCall(caller, OcamlStandardArrayOperation.Sort);
		final selectedArrayMap = standardArrayCall(caller, OcamlStandardArrayOperation.Map);
		final selectedArrayFilter = standardArrayCall(caller, OcamlStandardArrayOperation.Filter);
		OcamlCallPlan.requireCall(selectedArrayConcat);
		OcamlCallPlan.requireCall(selectedArrayCopy);
		OcamlCallPlan.requireCall(selectedArrayPush);
		OcamlCallPlan.requireCall(selectedArrayPop);
		OcamlCallPlan.requireCall(selectedArrayShift);
		OcamlCallPlan.requireCall(selectedArrayUnshift);
		OcamlCallPlan.requireCall(selectedArrayReverse);
		OcamlCallPlan.requireCall(selectedArrayInsert);
		OcamlCallPlan.requireCall(selectedArrayRemove);
		OcamlCallPlan.requireCall(selectedArrayContains);
		OcamlCallPlan.requireCall(selectedArrayResize);
		OcamlCallPlan.requireCall(selectedArraySplice);
		OcamlCallPlan.requireCall(selectedArrayIndexOf);
		OcamlCallPlan.requireCall(selectedArrayLastIndexOf);
		OcamlCallPlan.requireCall(selectedArrayIndexOfDefault);
		OcamlCallPlan.requireCall(selectedArrayLastIndexOfDefault);
		OcamlCallPlan.requireCall(selectedArraySlice);
		OcamlCallPlan.requireCall(selectedArraySliceDefault);
		OcamlCallPlan.requireCall(selectedArraySort);
		OcamlCallPlan.requireCall(selectedArrayMap);
		OcamlCallPlan.requireCall(selectedArrayFilter);
		final standardArrayPlan = new OcamlCallPlan([
			selectedArrayConcat,
			selectedArrayCopy,
			selectedArrayPush,
			selectedArrayPop,
			selectedArrayShift,
			selectedArrayUnshift,
			selectedArrayReverse,
			selectedArrayInsert,
			selectedArrayRemove,
			selectedArrayContains,
			selectedArrayResize,
			selectedArraySplice,
			selectedArrayIndexOf,
			selectedArrayLastIndexOf,
			selectedArrayIndexOfDefault,
			selectedArrayLastIndexOfDefault,
			selectedArraySlice,
			selectedArraySliceDefault,
			selectedArraySort,
			selectedArrayMap,
			selectedArrayFilter
		]);
		final copiedArrayConcat = standardArrayPlan.decisions().filter(call -> call.id == STANDARD_ARRAY_CONCAT_CALL_ID)[0];
		if (copiedArrayConcat.standardArrayTarget == null)
			Context.error("The sealed call plan dropped its standard Array target.", Context.currentPos());
		Reflect.setField(selectedArrayConcat.standardArrayTarget, "runtimeFunction", "copy");
		if (copiedArrayConcat.standardArrayTarget.runtimeFunction != "concat")
			Context.error("The sealed call plan retained a mutable standard Array target.", Context.currentPos());
		final concatRuntimeUse = standardArrayPlan.runtimeUsePlanFor(STANDARD_ARRAY_CONCAT_CALL_ID);
		if (concatRuntimeUse == null)
			Context.error("The sealed Array.concat call has no runtime-use plan.", Context.currentPos());
		OcamlCallRuntimeUseContract.requireForCall(copiedArrayConcat, concatRuntimeUse);
		final concatOccurrence = OcamlCallRuntimeUseContract.occurrenceForStandardArray(concatRuntimeUse);
		if (concatOccurrence.exactSymbol != "HxArray.concat"
			|| concatOccurrence.ownerId != STANDARD_ARRAY_CONCAT_CALL_ID
			|| concatOccurrence.role != "standard-array-operation") {
			Context.error("Array.concat does not own one exact HxArray.concat occurrence.", Context.currentPos());
		}
		final concatRequirements = OcamlCallRuntimeRequirementRecorder.requirements(copiedArrayConcat, concatRuntimeUse);
		if (concatRequirements.length != 1
			|| concatRequirements[0].semanticCapability != OcamlStandardArrayCallContract.RUNTIME_CAPABILITY
			|| concatRequirements[0].rootModules.join(",") != "HxArray") {
			Context.error("Array.concat does not own its exact HxArray runtime requirement.", Context.currentPos());
		}
		final copiedArrayCopy = standardArrayPlan.decisions().filter(call -> call.id == STANDARD_ARRAY_COPY_CALL_ID)[0];
		final copyRuntimeUse = standardArrayPlan.runtimeUsePlanFor(STANDARD_ARRAY_COPY_CALL_ID);
		if (copyRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(copyRuntimeUse).exactSymbol != "HxArray.copy"
			|| OcamlCallRuntimeRequirementRecorder.requirements(copiedArrayCopy, copyRuntimeUse)[0].rootModules.join(",") != "HxArray") {
			Context.error("Array.copy does not own one exact HxArray.copy occurrence and runtime requirement.", Context.currentPos());
		}
		final copiedArrayPush = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-push-fixture")[0];
		final pushRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-push-fixture");
		if (copiedArrayPush.standardArrayTarget.parameterSemanticTypeIds.join(",") != "Int"
			|| copiedArrayPush.standardArrayTarget.argumentSemanticTypeIds.join(",") != "Int"
			|| copiedArrayPush.standardArrayTarget.resultSemanticTypeId != "Int"
			|| copiedArrayPush.resultKind != OcamlCallResultKind.Value
			|| pushRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(pushRuntimeUse).exactSymbol != "HxArray.push") {
			Context.error("Array.push did not seal its parameter, source argument, Int result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArrayPop = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-pop-fixture")[0];
		final popRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-pop-fixture");
		if (copiedArrayPop.standardArrayTarget.resultSemanticTypeId != "Null<Int>"
			|| !copiedArrayPop.standardArrayTarget.runtimeTakesUnitArgument
			|| copiedArrayPop.resultKind != OcamlCallResultKind.Value
			|| popRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(popRuntimeUse).exactSymbol != "HxArray.pop") {
			Context.error("Array.pop did not seal its nullable result and exact unit-taking runtime occurrence.", Context.currentPos());
		}
		final copiedArrayUnshift = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-unshift-fixture")[0];
		if (copiedArrayUnshift.standardArrayTarget.resultKind != OcamlStandardArrayResultKind.EffectOnlyVoid
			|| copiedArrayUnshift.resultKind != OcamlCallResultKind.EffectOnlyVoid
			|| copiedArrayUnshift.standardArrayTarget.runtimeTakesUnitArgument) {
			Context.error("Array.unshift did not seal its effect-only Void result and source argument calling convention.", Context.currentPos());
		}
		final copiedArrayInsert = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-insert-fixture")[0];
		final insertRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-insert-fixture");
		if (copiedArrayInsert.standardArrayTarget.parameterSemanticTypeIds.join(",") != "Int,Int"
			|| copiedArrayInsert.standardArrayTarget.argumentSemanticTypeIds.join(",") != "Int,Int"
			|| copiedArrayInsert.standardArrayTarget.resultSemanticTypeId != "Void"
			|| copiedArrayInsert.resultKind != OcamlCallResultKind.EffectOnlyVoid
			|| copiedArrayInsert.standardArrayTarget.runtimeTakesUnitArgument
			|| insertRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(insertRuntimeUse).exactSymbol != "HxArray.insert") {
			Context.error("Array.insert did not seal its position, value, Void result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArrayRemove = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-remove-fixture")[0];
		final removeRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-remove-fixture");
		if (copiedArrayRemove.standardArrayTarget.resultSemanticTypeId != "Bool"
			|| copiedArrayRemove.resultKind != OcamlCallResultKind.Value
			|| removeRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(removeRuntimeUse).exactSymbol != "HxArray.remove") {
			Context.error("Array.remove did not seal its element, Bool result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArrayContains = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-contains-fixture")[0];
		final containsRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-contains-fixture");
		if (copiedArrayContains.standardArrayTarget.resultSemanticTypeId != "Bool"
			|| copiedArrayContains.resultKind != OcamlCallResultKind.Value
			|| containsRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(containsRuntimeUse).exactSymbol != "HxArray.contains") {
			Context.error("Array.contains did not seal its element, Bool result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArrayResize = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-resize-fixture")[0];
		final resizeRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-resize-fixture");
		if (copiedArrayResize.standardArrayTarget.parameterSemanticTypeIds.join(",") != "Int"
			|| copiedArrayResize.standardArrayTarget.argumentSemanticTypeIds.join(",") != "Int"
			|| copiedArrayResize.standardArrayTarget.resultSemanticTypeId != "Void"
			|| copiedArrayResize.resultKind != OcamlCallResultKind.EffectOnlyVoid
			|| resizeRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(resizeRuntimeUse).exactSymbol != "HxArray.resize") {
			Context.error("Array.resize did not seal its Int length, Void result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArraySplice = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-splice-fixture")[0];
		final spliceRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-splice-fixture");
		if (copiedArraySplice.standardArrayTarget.parameterSemanticTypeIds.join(",") != "Int,Int"
			|| copiedArraySplice.standardArrayTarget.argumentSemanticTypeIds.join(",") != "Int,Int"
			|| copiedArraySplice.standardArrayTarget.resultSemanticTypeId != "Array<Int>"
			|| copiedArraySplice.resultKind != OcamlCallResultKind.Value
			|| spliceRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(spliceRuntimeUse).exactSymbol != "HxArray.splice") {
			Context.error("Array.splice did not seal its Int range, Array result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArrayIndexOf = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-indexOf-fixture")[0];
		final indexOfRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-indexOf-fixture");
		if (copiedArrayIndexOf.standardArrayTarget.parameterSemanticTypeIds.join(",") != "Int,Null<Int>"
			|| copiedArrayIndexOf.standardArrayTarget.argumentSemanticTypeIds.join(",") != "Int,Null<Int>"
			|| copiedArrayIndexOf.standardArrayTarget.resultSemanticTypeId != "Int"
			|| copiedArrayIndexOf.resultKind != OcamlCallResultKind.Value
			|| indexOfRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(indexOfRuntimeUse).exactSymbol != "HxArray.indexOf") {
			Context.error("Array.indexOf did not seal its element, optional start, Int result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArrayLastIndexOfDefault = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-lastIndexOfDefault-fixture")[0];
		final lastIndexOfDefaultRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-lastIndexOfDefault-fixture");
		if (copiedArrayLastIndexOfDefault.standardArrayTarget.parameterSemanticTypeIds.join(",") != "Int"
			|| copiedArrayLastIndexOfDefault.standardArrayTarget.argumentSemanticTypeIds.join(",") != "Int"
			|| copiedArrayLastIndexOfDefault.standardArrayTarget.runtimeFunction != "lastIndexOf_default"
			|| copiedArrayLastIndexOfDefault.standardArrayTarget.resultSemanticTypeId != "Int"
			|| copiedArrayLastIndexOfDefault.resultKind != OcamlCallResultKind.Value
			|| lastIndexOfDefaultRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(lastIndexOfDefaultRuntimeUse).exactSymbol != "HxArray.lastIndexOf_default") {
			Context.error("Defaulted Array.lastIndexOf did not seal its omitted-start runtime form and Int result.", Context.currentPos());
		}
		final copiedArraySlice = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-slice-fixture")[0];
		final sliceRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-slice-fixture");
		if (copiedArraySlice.standardArrayTarget.parameterSemanticTypeIds.join(",") != "Int,Null<Int>"
			|| copiedArraySlice.standardArrayTarget.argumentSemanticTypeIds.join(",") != "Int,Null<Int>"
			|| copiedArraySlice.standardArrayTarget.resultSemanticTypeId != "Array<Int>"
			|| copiedArraySlice.resultKind != OcamlCallResultKind.Value
			|| sliceRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(sliceRuntimeUse).exactSymbol != "HxArray.slice") {
			Context.error("Array.slice did not seal its position, optional end, Array result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArraySliceDefault = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-sliceDefault-fixture")[0];
		final sliceDefaultRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-sliceDefault-fixture");
		if (copiedArraySliceDefault.standardArrayTarget.parameterSemanticTypeIds.join(",") != "Int"
			|| copiedArraySliceDefault.standardArrayTarget.runtimeFunction != "slice_default"
			|| copiedArraySliceDefault.standardArrayTarget.resultSemanticTypeId != "Array<Int>"
			|| sliceDefaultRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(sliceDefaultRuntimeUse).exactSymbol != "HxArray.slice_default") {
			Context.error("Defaulted Array.slice did not seal its omitted-end runtime form and Array result.", Context.currentPos());
		}
		final copiedArraySort = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-sort-fixture")[0];
		final sortRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-sort-fixture");
		if (copiedArraySort.standardArrayTarget.parameterSemanticTypeIds.join(",") != "(Int,Int)->Int"
			|| copiedArraySort.standardArrayTarget.argumentSemanticTypeIds.join(",") != "(Int,Int)->Int"
			|| copiedArraySort.standardArrayTarget.resultSemanticTypeId != "Void"
			|| copiedArraySort.resultKind != OcamlCallResultKind.EffectOnlyVoid
			|| sortRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(sortRuntimeUse).exactSymbol != "HxArray.sort") {
			Context.error("Array.sort did not seal its comparator, Void result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArrayMap = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-map-fixture")[0];
		final mapRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-map-fixture");
		if (copiedArrayMap.standardArrayTarget.parameterSemanticTypeIds.join(",") != "(Int)->String"
			|| copiedArrayMap.standardArrayTarget.argumentSemanticTypeIds.join(",") != "(Int)->String"
			|| copiedArrayMap.standardArrayTarget.resultElementSemanticTypeId != "String"
			|| copiedArrayMap.standardArrayTarget.resultSemanticTypeId != "Array<String>"
			|| copiedArrayMap.resultKind != OcamlCallResultKind.Value
			|| mapRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(mapRuntimeUse).exactSymbol != "HxArray.map") {
			Context.error("Array.map did not seal its callback, changed result element, Array result, and exact runtime occurrence.", Context.currentPos());
		}
		final copiedArrayFilter = standardArrayPlan.decisions().filter(call -> call.id == "call:standard-array-filter-fixture")[0];
		final filterRuntimeUse = standardArrayPlan.runtimeUsePlanFor("call:standard-array-filter-fixture");
		if (copiedArrayFilter.standardArrayTarget.parameterSemanticTypeIds.join(",") != "(Int)->Bool"
			|| copiedArrayFilter.standardArrayTarget.argumentSemanticTypeIds.join(",") != "(Int)->Bool"
			|| copiedArrayFilter.standardArrayTarget.resultElementSemanticTypeId != null
			|| copiedArrayFilter.standardArrayTarget.resultSemanticTypeId != "Array<Int>"
			|| copiedArrayFilter.resultKind != OcamlCallResultKind.Value
			|| filterRuntimeUse == null
			|| OcamlCallRuntimeUseContract.occurrenceForStandardArray(filterRuntimeUse).exactSymbol != "HxArray.filter") {
			Context.error("Array.filter did not seal its Boolean callback, preserved Array result, and exact runtime occurrence.", Context.currentPos());
		}
		final wrongArrayRuntime = copyCall(copiedArrayConcat);
		Reflect.setField(wrongArrayRuntime.standardArrayTarget, "runtimeFunction", "copy");
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayRuntime));
		final wrongArrayArguments = copyCall(copiedArrayConcat);
		Reflect.setField(wrongArrayArguments.standardArrayTarget, "argumentSemanticTypeIds", []);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayArguments));
		final nullableStringArrayConcat = copyCall(copiedArrayConcat);
		Reflect.setField(nullableStringArrayConcat.standardArrayTarget, "elementSemanticTypeId", "Null<String>");
		Reflect.setField(nullableStringArrayConcat.standardArrayTarget, "receiverSemanticTypeId", "Array<Null<String>>");
		Reflect.setField(nullableStringArrayConcat.standardArrayTarget, "parameterSemanticTypeIds", ["Array<Null<String>>"]);
		Reflect.setField(nullableStringArrayConcat.standardArrayTarget, "argumentSemanticTypeIds", ["Array<String>"]);
		Reflect.setField(nullableStringArrayConcat.standardArrayTarget, "resultSemanticTypeId", "Array<Null<String>>");
		OcamlCallPlan.requireCall(nullableStringArrayConcat);
		final nullableIntArrayConcat = copyCall(copiedArrayConcat);
		Reflect.setField(nullableIntArrayConcat.standardArrayTarget, "argumentSemanticTypeIds", ["Null<Array<Int>>"]);
		OcamlCallPlan.requireCall(nullableIntArrayConcat);
		final nullableStringCarrierConcat = copyCall(nullableStringArrayConcat);
		Reflect.setField(nullableStringCarrierConcat.standardArrayTarget, "argumentSemanticTypeIds", ["Null<Array<String>>"]);
		OcamlCallPlan.requireCall(nullableStringCarrierConcat);
		final representationChangingArrayConcat = copyCall(copiedArrayConcat);
		Reflect.setField(representationChangingArrayConcat.standardArrayTarget, "elementSemanticTypeId", "Dynamic");
		Reflect.setField(representationChangingArrayConcat.standardArrayTarget, "receiverSemanticTypeId", "Array<Dynamic>");
		Reflect.setField(representationChangingArrayConcat.standardArrayTarget, "parameterSemanticTypeIds", ["Array<Dynamic>"]);
		Reflect.setField(representationChangingArrayConcat.standardArrayTarget, "argumentSemanticTypeIds", ["Array<Int>"]);
		Reflect.setField(representationChangingArrayConcat.standardArrayTarget, "resultSemanticTypeId", "Array<Dynamic>");
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(representationChangingArrayConcat));
		final nullableRepresentationChangingConcat = copyCall(representationChangingArrayConcat);
		Reflect.setField(nullableRepresentationChangingConcat.standardArrayTarget, "argumentSemanticTypeIds", ["Null<Array<Int>>"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(nullableRepresentationChangingConcat));
		final innerNullableElementConcat = copyCall(copiedArrayConcat);
		Reflect.setField(innerNullableElementConcat.standardArrayTarget, "argumentSemanticTypeIds", ["Null<Array<Null<Int>>>"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(innerNullableElementConcat));
		final wrongArrayOperation = copyCall(copiedArrayConcat);
		Reflect.setField(wrongArrayOperation.standardArrayTarget, "operation", OcamlStandardArrayOperation.Copy);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayOperation));
		final wrongArrayParameterType = copyCall(copiedArrayPush);
		Reflect.setField(wrongArrayParameterType.standardArrayTarget, "parameterSemanticTypeIds", ["String"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayParameterType));
		final emptyArraySourceType = copyCall(copiedArrayPush);
		Reflect.setField(emptyArraySourceType.standardArrayTarget, "argumentSemanticTypeIds", [""]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(emptyArraySourceType));
		final wrongArrayCompatibilityProof = copyCall(copiedArrayPush);
		Reflect.setField(wrongArrayCompatibilityProof.standardArrayTarget, "argumentCompatibilityProofIds", ["unchecked"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayCompatibilityProof));
		final wrongArrayResultType = copyCall(copiedArrayPop);
		Reflect.setField(wrongArrayResultType.standardArrayTarget, "resultSemanticTypeId", "Int");
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayResultType));
		final wrongArrayTargetResultKind = copyCall(copiedArrayPop);
		Reflect.setField(wrongArrayTargetResultKind.standardArrayTarget, "resultKind", OcamlStandardArrayResultKind.EffectOnlyVoid);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayTargetResultKind));
		final wrongArrayCallResultKind = copyCall(copiedArrayUnshift, null, null, null, null, null, null, OcamlCallResultKind.Value);
		expectThrows("incomplete or conflicting", () -> OcamlCallPlan.requireCall(wrongArrayCallResultKind));
		final wrongArrayRuntimeUnit = copyCall(copiedArrayPush);
		Reflect.setField(wrongArrayRuntimeUnit.standardArrayTarget, "runtimeTakesUnitArgument", true);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayRuntimeUnit));
		final wrongArrayInsertPosition = copyCall(copiedArrayInsert);
		Reflect.setField(wrongArrayInsertPosition.standardArrayTarget, "argumentSemanticTypeIds", ["Float", "Int"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayInsertPosition));
		final wrongArrayResizeLength = copyCall(copiedArrayResize);
		Reflect.setField(wrongArrayResizeLength.standardArrayTarget, "argumentSemanticTypeIds", ["Float"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayResizeLength));
		final wrongArraySpliceLength = copyCall(copiedArraySplice);
		Reflect.setField(wrongArraySpliceLength.standardArrayTarget, "parameterSemanticTypeIds", ["Int", "Float"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArraySpliceLength));
		final wrongArrayIndexStart = copyCall(copiedArrayIndexOf);
		Reflect.setField(wrongArrayIndexStart.standardArrayTarget, "argumentSemanticTypeIds", ["Int", "Float"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayIndexStart));
		final wrongArrayDefaultSearchRuntime = copyCall(copiedArrayLastIndexOfDefault);
		Reflect.setField(wrongArrayDefaultSearchRuntime.standardArrayTarget, "runtimeFunction", "lastIndexOf");
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayDefaultSearchRuntime));
		final wrongArraySliceEnd = copyCall(copiedArraySlice);
		Reflect.setField(wrongArraySliceEnd.standardArrayTarget, "argumentSemanticTypeIds", ["Int", "Float"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArraySliceEnd));
		final wrongArrayDefaultSliceRuntime = copyCall(copiedArraySliceDefault);
		Reflect.setField(wrongArrayDefaultSliceRuntime.standardArrayTarget, "runtimeFunction", "slice");
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayDefaultSliceRuntime));
		final wrongArraySortComparator = copyCall(copiedArraySort);
		Reflect.setField(wrongArraySortComparator.standardArrayTarget, "argumentSemanticTypeIds", ["(Int,Int)->Float"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArraySortComparator));
		final generalMap = standardArrayTarget(OcamlStandardArrayOperation.Map);
		generalMap.argumentSemanticTypeIds[0] = "(Dynamic)->String";
		OcamlStandardArrayCallContract.require(generalMap);
		for (invalid in ["(Bool)->String", "(Dynamic)->Bool"]) {
			generalMap.argumentSemanticTypeIds[0] = invalid;
			expectThrows("disagrees with its typed operation", () -> OcamlStandardArrayCallContract.require(generalMap));
		}
		final wrongArrayMapCallback = copyCall(copiedArrayMap);
		Reflect.setField(wrongArrayMapCallback.standardArrayTarget, "argumentSemanticTypeIds", ["(Int)->Bool"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayMapCallback));
		final wrongArrayMapResultElement = copyCall(copiedArrayMap);
		Reflect.setField(wrongArrayMapResultElement.standardArrayTarget, "resultElementSemanticTypeId", "Bool");
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayMapResultElement));
		final missingArrayMapResultElement = copyCall(copiedArrayMap);
		Reflect.setField(missingArrayMapResultElement.standardArrayTarget, "resultElementSemanticTypeId", null);
		expectThrows("needs one exact result element type", () -> OcamlCallPlan.requireCall(missingArrayMapResultElement));
		final wrongArrayFilterCallback = copyCall(copiedArrayFilter);
		Reflect.setField(wrongArrayFilterCallback.standardArrayTarget, "parameterSemanticTypeIds", ["(Int)->Int"]);
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(wrongArrayFilterCallback));
		final unexpectedArrayFilterResultElement = copyCall(copiedArrayFilter);
		Reflect.setField(unexpectedArrayFilterResultElement.standardArrayTarget, "resultElementSemanticTypeId", "Int");
		expectThrows("disagrees with its typed operation", () -> OcamlCallPlan.requireCall(unexpectedArrayFilterResultElement));
		final missingArrayReceiver = copyCall(copiedArrayConcat, null, null, null, null, null, copiedArrayConcat.evaluationSchedule.slice(1));
		expectThrows("invalid evaluation schedule", () -> OcamlCallPlan.requireCall(missingArrayReceiver));
		final missingArrayRuntimeUse = OcamlCallRuntimeUseContract.copy(concatRuntimeUse);
		Reflect.setField(missingArrayRuntimeUse, "runtimeUseOccurrences", []);
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(copiedArrayConcat, missingArrayRuntimeUse));
		final duplicateArrayRuntimeUse = OcamlCallRuntimeUseContract.copy(concatRuntimeUse);
		Reflect.setField(duplicateArrayRuntimeUse, "runtimeUseOccurrences", [
			duplicateArrayRuntimeUse.runtimeUseOccurrences[0],
			duplicateArrayRuntimeUse.runtimeUseOccurrences[0]
		]);
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(copiedArrayConcat, duplicateArrayRuntimeUse));
		final wrongArrayRuntimeSymbol = OcamlCallRuntimeUseContract.copy(concatRuntimeUse);
		Reflect.setField(wrongArrayRuntimeSymbol.runtimeUseOccurrences[0], "exactSymbol", "HxArray.copy");
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(copiedArrayConcat, wrongArrayRuntimeSymbol));
		final staleArrayRuntimeUse = OcamlCallRuntimeUseContract.copy(concatRuntimeUse);
		Reflect.setField(staleArrayRuntimeUse.runtimeUseOccurrences[0], "planRevision", "sha256:stale");
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(copiedArrayConcat, staleArrayRuntimeUse));
		final wrongArrayRuntimeOwner = OcamlCallRuntimeUseContract.copy(concatRuntimeUse);
		Reflect.setField(wrongArrayRuntimeOwner.runtimeUseOccurrences[0], "ownerId", "call:other");
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(copiedArrayConcat, wrongArrayRuntimeOwner));
		final wrongArrayRuntimeDomain = OcamlCallRuntimeUseContract.copy(concatRuntimeUse);
		Reflect.setField(wrongArrayRuntimeDomain.runtimeUseOccurrences[0], "domain", OcamlRuntimeUseDomain.TypeIdentifier);
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(copiedArrayConcat, wrongArrayRuntimeDomain));
		final wrongArrayRuntimeProfile = OcamlCallRuntimeUseContract.copy(concatRuntimeUse);
		Reflect.setField(wrongArrayRuntimeProfile.runtimeUseOccurrences[0], "profileEligibility", ["portable"]);
		expectThrows("invalid-runtime-use", () -> OcamlCallRuntimeUseContract.requireForCall(copiedArrayConcat, wrongArrayRuntimeProfile));
		final arrayPlainReferenceAuthority = new OcamlRuntimeUseAuthority(concatRuntimeUse.planRevision, "portable", concatRequirements,
			concatRuntimeUse.runtimeUseOccurrences);
		expectThrows("plain private runtime reference",
			() -> arrayPlainReferenceAuthority.reconcileExpression(OcamlExpr.EField(OcamlExpr.EIdent("HxArray"), "concat")));

		final genericClassKey = Context.typeExpr(macro([] : Array<Int>)).t;
		if (OcamlStandardIMapCallContract.keyKindForType(genericClassKey) != null)
			Context.error("The standard IMap target admitted a generic class key as object identity.", Context.currentPos());
		final exactObjectKey = Context.typeExpr(macro new StringBuf()).t;
		if (OcamlStandardIMapCallContract.keyKindForType(exactObjectKey) != OcamlStandardIMapKeyKind.ObjectIdentityKey)
			Context.error("The standard IMap target rejected a non-generic class key.", Context.currentPos());
		final selectedStandardIMapSet = standardIMapCall(caller, OcamlStandardIMapOperation.Set);
		final selectedStandardIMapToString = standardIMapCall(caller, OcamlStandardIMapOperation.ToString);
		OcamlCallPlan.requireCall(selectedStandardIMapSet);
		OcamlCallPlan.requireCall(selectedStandardIMapToString);
		final standardIMapPlan = new OcamlCallPlan([selectedStandardIMapSet, selectedStandardIMapToString]);
		final copiedStandardIMapSet = standardIMapPlan.decisions()[0];
		if (copiedStandardIMapSet.standardIMapTarget == null)
			Context.error("The sealed call plan dropped its standard IMap target.", Context.currentPos());
		Reflect.setField(selectedStandardIMapSet.standardIMapTarget, "runtimeFunction", "get_string");
		if (copiedStandardIMapSet.standardIMapTarget.runtimeFunction != "set_string")
			Context.error("The sealed call plan retained a mutable standard IMap target.", Context.currentPos());
		final standardIMapRegistry = new OcamlFunctionPlanRegistry();
		standardIMapRegistry.beginProgram(PROGRAM_REVISION);
		seal(standardIMapRegistry, caller, standardIMapPlan, null);
		standardIMapRegistry.validateCallGraph();

		final wrongStandardIMapRuntime = copyCall(copiedStandardIMapSet);
		Reflect.setField(wrongStandardIMapRuntime.standardIMapTarget, "runtimeFunction", "get_string");
		expectThrows("disagrees with its selected carrier", () -> OcamlCallPlan.requireCall(wrongStandardIMapRuntime));
		final wrongStandardIMapKeyType = copyCall(copiedStandardIMapSet);
		Reflect.setField(wrongStandardIMapKeyType.standardIMapTarget, "keySemanticTypeId", "Int");
		expectThrows("disagrees with its selected carrier", () -> OcamlCallPlan.requireCall(wrongStandardIMapKeyType));
		final wrongStandardIMapArguments = copyCall(copiedStandardIMapSet);
		Reflect.setField(wrongStandardIMapArguments.standardIMapTarget, "argumentSemanticTypeIds", ["Int", "String"]);
		expectThrows("disagrees with its selected carrier", () -> OcamlCallPlan.requireCall(wrongStandardIMapArguments));
		final wrongStandardIMapResultType = copyCall(copiedStandardIMapSet);
		Reflect.setField(wrongStandardIMapResultType.standardIMapTarget, "resultSemanticTypeId", "Bool");
		expectThrows("disagrees with its selected carrier", () -> OcamlCallPlan.requireCall(wrongStandardIMapResultType));
		final wrongStandardIMapSourceField = copyCall(copiedStandardIMapSet);
		Reflect.setField(wrongStandardIMapSourceField, "sourceFieldName", "get");
		expectThrows("incomplete or conflicting", () -> OcamlCallPlan.requireCall(wrongStandardIMapSourceField));
		final missingStandardIMapReceiverStep = copyCall(copiedStandardIMapSet, null, null, null, null, null,
			copiedStandardIMapSet.evaluationSchedule.slice(1));
		expectThrows("invalid evaluation schedule", () -> OcamlCallPlan.requireCall(missingStandardIMapReceiverStep));
		final wrongStandardIMapReceiverSlot = copyCall(copiedStandardIMapSet);
		Reflect.setField(wrongStandardIMapReceiverSlot.evaluationSchedule[0], "slotId", "call-receiver-slot:wrong");
		expectThrows("invalid receiver materialization", () -> OcamlCallPlan.requireCall(wrongStandardIMapReceiverSlot));
		final wrongStandardIMapResult = copyCall(copiedStandardIMapSet, null, null, null, null, null, null, OcamlCallResultKind.Value);
		expectThrows("disagrees with its typed result", () -> OcamlCallPlan.requireCall(wrongStandardIMapResult));
		final wrongStandardIMapCapabilities = copyCall(selectedStandardIMapToString);
		Reflect.setField(wrongStandardIMapCapabilities.standardIMapTarget, "runtimeCapabilities", ["haxe-map", "haxe-iterator", "haxe-array"]);
		expectThrows("runtime-capability inventory", () -> OcamlCallPlan.requireCall(wrongStandardIMapCapabilities));
		final wrongStandardIMapStringifier = copyCall(selectedStandardIMapToString);
		Reflect.setField(wrongStandardIMapStringifier.standardIMapTarget, "keyStringifier", OcamlStandardIMapStringifier.DynamicObject);
		expectThrows("stringifiers that disagree", () -> OcamlCallPlan.requireCall(wrongStandardIMapStringifier));
		final ordinaryCallWithStandardIMapTarget = call(caller);
		Reflect.setField(ordinaryCallWithStandardIMapTarget, "standardIMapTarget", standardIMapTarget(OcamlStandardIMapOperation.Set));
		expectThrows("non-IMap call", () -> OcamlCallPlan.requireCall(ordinaryCallWithStandardIMapTarget));

		final localBlock = Context.typeExpr(macro {
			final localIdentityValue = 1;
			localIdentityValue;
		});
		final localValue = switch (localBlock.expr) {
			case TBlock(expressions): expressions[expressions.length - 1];
			case _: Context.error("Expected the function-value identity fixture to type as a block.", Context.currentPos());
		}
		final callValue = Context.typeExpr(macro Std.string(1));
		final sharedIdentityPosition = Context.currentPos();
		final localAtSharedPosition = {
			expr: localValue.expr,
			pos: sharedIdentityPosition,
			t: localValue.t
		};
		final callAtSharedPosition = {
			expr: callValue.expr,
			pos: sharedIdentityPosition,
			t: callValue.t
		};
		final localIdentity = OcamlCallPlanner.functionValueCalleeId(localAtSharedPosition, caller, "(?String)->String");
		final callResultIdentity = OcamlCallPlanner.functionValueCalleeId(callAtSharedPosition, caller, "(?String)->String");
		if (localIdentity == callResultIdentity)
			Context.error("Local and call-produced function values shared one callee identity.", Context.currentPos());

		final selectedFunctionValueCall = functionValueCall(caller);
		OcamlCallPlan.requireCall(selectedFunctionValueCall);
		final functionValueRegistry = new OcamlFunctionPlanRegistry();
		functionValueRegistry.beginProgram(PROGRAM_REVISION);
		seal(functionValueRegistry, caller, new OcamlCallPlan([selectedFunctionValueCall]), null);
		functionValueRegistry.validateCallGraph();
		expectThrows("does not own a program-wide callable declaration", () -> functionValueRegistry.requireCallableDeclaration(selectedFunctionValueCall));

		final missingCalleeMaterialization = copyCall(selectedFunctionValueCall, null, null, null, null, null,
			selectedFunctionValueCall.evaluationSchedule.slice(1));
		expectThrows("invalid evaluation schedule", () -> OcamlCallPlan.requireCall(missingCalleeMaterialization));
		final wrongCalleeSlot = copyCall(selectedFunctionValueCall);
		Reflect.setField(wrongCalleeSlot.evaluationSchedule[0], "slotId", "call-callee-slot:wrong");
		expectThrows("invalid callee materialization", () -> OcamlCallPlan.requireCall(wrongCalleeSlot));
		final declarationOwnedFunctionValue = copyCall(selectedFunctionValueCall);
		Reflect.setField(declarationOwnedFunctionValue, "sourceModuleId", "Main");
		expectThrows("assigns declaration fields", () -> OcamlCallPlan.requireCall(declarationOwnedFunctionValue));
		final wrongFunctionValueProof = copyCall(selectedFunctionValueCall);
		Reflect.setField(wrongFunctionValueProof, "proofId", OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID);
		expectThrows("mismatched function-value signature proof", () -> OcamlCallPlan.requireCall(wrongFunctionValueProof));
		final wrongFunctionValueArgument = copyCall(selectedFunctionValueCall, null, null, [boolValue(0)]);
		expectThrows("wrong canonical function-value signature", () -> OcamlCallPlan.requireCall(wrongFunctionValueArgument));

		final omittedOptionalStringFunctionValueCall = optionalStringFunctionValueCall(caller, [optionalStringValue(0, true)], [0]);
		OcamlCallPlan.requireCall(omittedOptionalStringFunctionValueCall);
		final suppliedOptionalStringFunctionValueCall = optionalStringFunctionValueCall(caller, [optionalStringValue(0)]);
		OcamlCallPlan.requireCall(suppliedOptionalStringFunctionValueCall);
		final explicitNullOptionalStringFunctionValueCall = optionalStringFunctionValueCall(caller, [explicitNullStringValue(0)]);
		OcamlCallPlan.requireCall(explicitNullOptionalStringFunctionValueCall);
		final requiredThenOmittedStringFunctionValueCall = optionalStringFunctionValueCall(caller, [stringValue(0), optionalStringValue(1, true)], [1]);
		OcamlCallPlan.requireCall(requiredThenOmittedStringFunctionValueCall);
		final requiredThenSuppliedStringFunctionValueCall = optionalStringFunctionValueCall(caller, [stringValue(0), optionalStringValue(1)]);
		OcamlCallPlan.requireCall(requiredThenSuppliedStringFunctionValueCall);
		final mixedMatrixFunctionValueCall = matrixFunctionValueCall(caller, "call:function-value-mixed-matrix-fixture", 34, [boolValue(0), value(1)],
			OcamlCallResultKind.Value, stringValue(-1));
		OcamlCallPlan.requireCall(mixedMatrixFunctionValueCall);
		final zeroMatrixFunctionValueCall = matrixFunctionValueCall(caller, "call:function-value-zero-matrix-fixture", 36, [], OcamlCallResultKind.Value,
			boolValue(-1));
		OcamlCallPlan.requireCall(zeroMatrixFunctionValueCall);
		final nullableMatrixFunctionValueCall = matrixFunctionValueCall(caller, "call:function-value-nullable-matrix-fixture", 38,
			[nullableArgument(0, OcamlCallCarrierConversion.BoxExactIntToNullableInt)], OcamlCallResultKind.Value, nullableValue(-1));
		OcamlCallPlan.requireCall(nullableMatrixFunctionValueCall);
		final optionalNullableMatrixFunctionValueCall = matrixFunctionValueCall(caller, "call:function-value-optional-matrix-fixture", 40,
			[omittedOptionalNullableValue(0)], OcamlCallResultKind.Value, value(-1));
		OcamlCallPlan.requireCall(optionalNullableMatrixFunctionValueCall);
		final effectMatrixFunctionValueCall = matrixFunctionValueCall(caller, "call:function-value-effect-matrix-fixture", 42, [stringValue(0)],
			OcamlCallResultKind.EffectOnlyVoid, null);
		OcamlCallPlan.requireCall(effectMatrixFunctionValueCall);
		final nominalResultFunctionValueCall = matrixFunctionValueCall(caller, "call:function-value-nominal-result-fixture", 44, [boolValue(0)],
			OcamlCallResultKind.Value, nominalCounterValue(-1));
		OcamlCallPlan.requireCall(nominalResultFunctionValueCall);

		// This slice admits a represented class only as the result of a function
		// value. A class argument would need its own source-to-parameter conversion
		// contract, so changing the result into an argument must fail closed.
		final nominalArgumentFunctionValueCall = matrixFunctionValueCall(caller, "call:function-value-nominal-argument-fixture", 46, [nominalCounterValue(0)],
			OcamlCallResultKind.Value, value(-1));
		expectThrows("invalid identity crossing", () -> OcamlCallPlan.requireCall(nominalArgumentFunctionValueCall));
		final wrongNominalResultCarrier = copyCall(nominalResultFunctionValueCall);
		Reflect.setField(wrongNominalResultCarrier.result, "outputCarrierTypeId", "wrong_counter_t");
		expectThrows("invalid identity crossing", () -> OcamlCallPlan.requireCall(wrongNominalResultCarrier));

		final wrongOptionalStringProof = copyCall(omittedOptionalStringFunctionValueCall);
		Reflect.setField(wrongOptionalStringProof, "proofId", OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID);
		expectThrows("mismatched function-value signature proof", () -> OcamlCallPlan.requireCall(wrongOptionalStringProof));
		final requiredTrailingString = copyCall(requiredThenSuppliedStringFunctionValueCall, null, null, [stringValue(0), stringValue(1)]);
		expectThrows("wrong canonical function-value signature", () -> OcamlCallPlan.requireCall(requiredTrailingString));
		final optionalBoolArgument = boolValue(0);
		Reflect.setField(optionalBoolArgument, "parameterOptional", true);
		final optionalBoolClaimingStringProof = copyCall(suppliedOptionalStringFunctionValueCall, null, null, [optionalBoolArgument]);
		expectThrows("unsupported optional-parameter shape", () -> OcamlCallPlan.requireCall(optionalBoolClaimingStringProof));
		final wrongOptionalStringCarrier = copyCall(suppliedOptionalStringFunctionValueCall);
		Reflect.setField(wrongOptionalStringCarrier.arguments[0], "outputCarrierTypeId", "Obj.t");
		expectThrows("invalid identity crossing", () -> OcamlCallPlan.requireCall(wrongOptionalStringCarrier));
		final omittedStringWithSourceEvaluation = copyCall(omittedOptionalStringFunctionValueCall);
		Reflect.setField(omittedStringWithSourceEvaluation.evaluationSchedule[1], "sourceArgumentIndex", 0);
		expectThrows("invalid argument materialization", () -> OcamlCallPlan.requireCall(omittedStringWithSourceEvaluation));
		final wrongMixedMatrixProof = copyCall(mixedMatrixFunctionValueCall);
		Reflect.setField(wrongMixedMatrixProof, "proofId", OcamlCallPlan.FUNCTION_VALUE_SIGNATURE_PROOF_ID_PREFIX + "(Int,Int)->String");
		expectThrows("wrong canonical function-value signature", () -> OcamlCallPlan.requireCall(wrongMixedMatrixProof));
		final effectWithValueResult = copyCall(effectMatrixFunctionValueCall);
		Reflect.setField(effectWithValueResult, "resultKind", OcamlCallResultKind.Value);
		expectThrows("value result kind without a value crossing", () -> OcamlCallPlan.requireCall(effectWithValueResult));

		final selectedCall = call(caller);
		final registry = new OcamlFunctionPlanRegistry();
		registry.beginProgram(PROGRAM_REVISION);
		registry.registerCallableDeclaration(declaration());
		registry.requireCallableDeclaration(selectedCall);
		seal(registry, caller, new OcamlCallPlan([selectedCall]), null);
		seal(registry, callee, new OcamlCallPlan([]), boundary(callee));
		registry.validateCallGraph();

		final constructorCaller = binding("Main|Main::construct", "body:constructor-caller");
		final constructorDefinition = binding(CONSTRUCTOR_CALLEE_ID, "body:constructor-definition");
		final selectedConstructorCall = constructorCall(constructorCaller);
		final constructorRegistry = new OcamlFunctionPlanRegistry();
		constructorRegistry.beginProgram(PROGRAM_REVISION);
		if (constructorRegistry.hasConstructorDeclaration(CONSTRUCTOR_CALLEE_ID))
			Context.error("The constructor hard-cut guard reported an unregistered constructor.", Context.currentPos());
		constructorRegistry.registerCallableDeclaration(constructorDeclaration());
		if (!constructorRegistry.hasConstructorDeclaration(CONSTRUCTOR_CALLEE_ID))
			Context.error("The constructor hard-cut guard did not expose the registered constructor.", Context.currentPos());
		if (registry.hasConstructorDeclaration(CALLEE_ID))
			Context.error("The constructor hard-cut guard incorrectly selected an ordinary method.", Context.currentPos());
		constructorRegistry.requireCallableDeclaration(selectedConstructorCall);
		seal(constructorRegistry, constructorCaller, new OcamlCallPlan([selectedConstructorCall]), null);
		seal(constructorRegistry, constructorDefinition, new OcamlCallPlan([]), null, constructorBoundary(constructorDefinition));
		constructorRegistry.validateCallGraph();

		final primitiveConstructorResult = OcamlCallPlan.copyDeclaration(constructorDeclaration());
		Reflect.setField(primitiveConstructorResult, "result", value(-1));
		expectThrows("no sealed nominal constructor result", () -> OcamlCallPlan.requireCallableDeclarationPlan(primitiveConstructorResult));
		final optionalConstructorArgument = OcamlCallPlan.copyDeclaration(constructorDeclaration());
		Reflect.setField(optionalConstructorArgument.arguments[0], "parameterOptional", true);
		expectThrows("one-required-argument constructor slice", () -> OcamlCallPlan.requireCallableDeclarationPlan(optionalConstructorArgument));
		final boolConstructorArgument = OcamlCallPlan.copyDeclaration(constructorDeclaration());
		Reflect.setField(boolConstructorArgument, "arguments", [boolValue(0)]);
		expectThrows("first exact Int constructor-argument slice", () -> OcamlCallPlan.requireCallableDeclarationPlan(boolConstructorArgument));
		final wrongConstructorProof = OcamlCallPlan.copyDeclaration(constructorDeclaration());
		Reflect.setField(wrongConstructorProof, "proofId", OcamlCallPlan.DIRECT_STATIC_SIGNATURE_PROOF_ID);
		expectThrows("mismatched direct-constructor signature proof", () -> OcamlCallPlan.requireCallableDeclarationPlan(wrongConstructorProof));
		final reorderedConstructorSchedule = copyCall(selectedConstructorCall);
		reorderedConstructorSchedule.evaluationSchedule.reverse();
		expectThrows("invalid argument materialization", () -> constructorRegistry.requireCallableDeclaration(reorderedConstructorSchedule));
		final staleConstructorBoundary = constructorBoundary(constructorDefinition);
		Reflect.setField(staleConstructorBoundary, "bodyRevision", "body:stale-constructor-definition");
		final staleConstructorRegistry = new OcamlFunctionPlanRegistry();
		staleConstructorRegistry.beginProgram(PROGRAM_REVISION);
		staleConstructorRegistry.registerCallableDeclaration(constructorDeclaration());
		expectThrows("stale-callable-binding",
			() -> seal(staleConstructorRegistry, constructorDefinition, new OcamlCallPlan([]), null, staleConstructorBoundary));
		final missingConstructorBoundaryRegistry = new OcamlFunctionPlanRegistry();
		missingConstructorBoundaryRegistry.beginProgram(PROGRAM_REVISION);
		missingConstructorBoundaryRegistry.registerCallableDeclaration(constructorDeclaration());
		seal(missingConstructorBoundaryRegistry, constructorCaller, new OcamlCallPlan([selectedConstructorCall]), null);
		expectThrows("missing-callable", () -> missingConstructorBoundaryRegistry.validateCallGraph());

		final twoArgumentCallee = binding("Arithmetic|Arithmetic::add", "body:two-argument-callee");
		final selectedTwoArgumentCall = twoArgumentCall(caller);
		final twoArgumentRegistry = new OcamlFunctionPlanRegistry();
		twoArgumentRegistry.beginProgram(PROGRAM_REVISION);
		twoArgumentRegistry.registerCallableDeclaration(twoArgumentDeclaration());
		twoArgumentRegistry.requireCallableDeclaration(selectedTwoArgumentCall);
		seal(twoArgumentRegistry, caller, new OcamlCallPlan([selectedTwoArgumentCall]), null);
		seal(twoArgumentRegistry, twoArgumentCallee, new OcamlCallPlan([]), twoArgumentBoundary(twoArgumentCallee));
		twoArgumentRegistry.validateCallGraph();

		final nullableCaller = binding("Main|Main::nullableCalls", "body:nullable-caller");
		final nullableCallee = binding("NullableCalls|NullableCalls::identity", "body:nullable-callee");
		final preserveNullableCall = nullableCall(nullableCaller, NULLABLE_PRESERVE_CALL_ID, 4, OcamlCallCarrierConversion.PreserveNullableIntCarrier);
		final boxNullableCall = nullableCall(nullableCaller, NULLABLE_BOX_CALL_ID, 6, OcamlCallCarrierConversion.BoxExactIntToNullableInt);
		final nullableRegistry = new OcamlFunctionPlanRegistry();
		nullableRegistry.beginProgram(PROGRAM_REVISION);
		nullableRegistry.registerCallableDeclaration(nullableDeclaration());
		nullableRegistry.requireCallableDeclaration(preserveNullableCall);
		nullableRegistry.requireCallableDeclaration(boxNullableCall);
		seal(nullableRegistry, nullableCaller, new OcamlCallPlan([preserveNullableCall, boxNullableCall]), null);
		seal(nullableRegistry, nullableCallee, new OcamlCallPlan([]), nullableBoundary(nullableCallee));
		nullableRegistry.validateCallGraph();

		final boolCaller = binding("Main|Main::boolCall", "body:bool-caller");
		final boolCallee = binding("BoolCalls|BoolCalls::negate", "body:bool-callee");
		final selectedBoolCall = boolCall(boolCaller);
		final boolRegistry = new OcamlFunctionPlanRegistry();
		boolRegistry.beginProgram(PROGRAM_REVISION);
		boolRegistry.registerCallableDeclaration(boolDeclaration());
		boolRegistry.requireCallableDeclaration(selectedBoolCall);
		seal(boolRegistry, boolCaller, new OcamlCallPlan([selectedBoolCall]), null);
		seal(boolRegistry, boolCallee, new OcamlCallPlan([]), boolBoundary(boolCallee));
		boolRegistry.validateCallGraph();

		final nullableBoolCaller = binding("Main|Main::nullableBoolCalls", "body:nullable-bool-caller");
		final nullableBoolCallee = binding("BoolCalls|BoolCalls::identityNullable", "body:nullable-bool-callee");
		final preserveNullableBoolCall = nullableBoolCall(nullableBoolCaller, NULLABLE_BOOL_PRESERVE_CALL_ID, 10,
			OcamlCallCarrierConversion.PreserveNullableBoolCarrier);
		final boxNullableBoolCall = nullableBoolCall(nullableBoolCaller, NULLABLE_BOOL_BOX_CALL_ID, 12, OcamlCallCarrierConversion.BoxExactBoolToNullableBool);
		final nullableBoolRegistry = new OcamlFunctionPlanRegistry();
		nullableBoolRegistry.beginProgram(PROGRAM_REVISION);
		nullableBoolRegistry.registerCallableDeclaration(nullableBoolDeclaration());
		nullableBoolRegistry.requireCallableDeclaration(preserveNullableBoolCall);
		nullableBoolRegistry.requireCallableDeclaration(boxNullableBoolCall);
		seal(nullableBoolRegistry, nullableBoolCaller, new OcamlCallPlan([preserveNullableBoolCall, boxNullableBoolCall]), null);
		final boxedDefinitionResult = nullableBoolArgument(-1, OcamlCallCarrierConversion.BoxExactBoolToNullableBool);
		seal(nullableBoolRegistry, nullableBoolCallee, new OcamlCallPlan([]), nullableBoolBoundary(nullableBoolCallee, boxedDefinitionResult));
		nullableBoolRegistry.validateCallGraph();

		final mixedCaller = binding("Main|Main::mixedCalls", "body:mixed-caller");
		final mixedCallee = binding("MixedCalls|MixedCalls::choose", "body:mixed-callee");
		final preserveMixedCall = mixedCall(mixedCaller, MIXED_PRESERVE_CALL_ID, 14, OcamlCallCarrierConversion.PreserveNullableBoolCarrier,
			OcamlCallCarrierConversion.PreserveNullableIntCarrier);
		final boxMixedCall = mixedCall(mixedCaller, MIXED_BOX_CALL_ID, 16, OcamlCallCarrierConversion.BoxExactBoolToNullableBool,
			OcamlCallCarrierConversion.BoxExactIntToNullableInt);
		final mixedRegistry = new OcamlFunctionPlanRegistry();
		mixedRegistry.beginProgram(PROGRAM_REVISION);
		mixedRegistry.registerCallableDeclaration(mixedDeclaration());
		mixedRegistry.requireCallableDeclaration(preserveMixedCall);
		mixedRegistry.requireCallableDeclaration(boxMixedCall);
		seal(mixedRegistry, mixedCaller, new OcamlCallPlan([preserveMixedCall, boxMixedCall]), null);
		seal(mixedRegistry, mixedCallee, new OcamlCallPlan([]), mixedBoundary(mixedCallee));
		mixedRegistry.validateCallGraph();
		final mixedSchedule = preserveMixedCall.evaluationSchedule;
		final reorderedMixedArguments = copyCall(preserveMixedCall, null, null, null, null, null, [
			mixedSchedule[0],
			mixedSchedule[2],
			mixedSchedule[1],
			mixedSchedule[3],
			mixedSchedule[4]
		]);
		expectThrows("invalid-plan", () -> mixedRegistry.requireCallableDeclaration(reorderedMixedArguments));

		final zeroCaller = binding("Main|Main::zeroArgumentCalls", "body:zero-argument-caller");
		final zeroCallee = binding("ZeroArgCalls|ZeroArgCalls::exactCount", "body:zero-argument-callee");
		final selectedZeroArgumentCall = zeroArgumentCall(zeroCaller);
		final zeroArgumentRegistry = new OcamlFunctionPlanRegistry();
		zeroArgumentRegistry.beginProgram(PROGRAM_REVISION);
		zeroArgumentRegistry.registerCallableDeclaration(zeroArgumentDeclaration());
		zeroArgumentRegistry.requireCallableDeclaration(selectedZeroArgumentCall);
		seal(zeroArgumentRegistry, zeroCaller, new OcamlCallPlan([selectedZeroArgumentCall]), null);
		seal(zeroArgumentRegistry, zeroCallee, new OcamlCallPlan([]), zeroArgumentBoundary(zeroCallee));
		zeroArgumentRegistry.validateCallGraph();
		final zeroSchedule = selectedZeroArgumentCall.evaluationSchedule;
		if (zeroSchedule.length != 1
			|| zeroSchedule[0].kind != OcamlCallEvaluationStepKind.InvokeCallee
			|| zeroSchedule[0].argumentIndex != null
			|| zeroSchedule[0].sourceArgumentIndex != null
			|| zeroSchedule[0].slotId != null) {
			Context.error("The zero-argument call schedule must contain only one invocation step.", Context.currentPos());
		}
		expectThrows("invalid-plan", () -> OcamlCallPlan.evaluationSchedule(ZERO_CALL_ID, -1));
		final zeroMissingInvocation = copyCall(selectedZeroArgumentCall, null, null, null, null, null, []);
		expectThrows("invalid-plan", () -> zeroArgumentRegistry.requireCallableDeclaration(zeroMissingInvocation));
		final zeroUnexpectedMaterialization = copyCall(selectedZeroArgumentCall, null, null, null, null, null, [
			{
				kind: OcamlCallEvaluationStepKind.MaterializeArgument,
				argumentIndex: 0,
				sourceArgumentIndex: 0,
				slotId: OcamlCallPlan.argumentSlotId(ZERO_CALL_ID, 0)
			},
			zeroSchedule[0]
		]);
		expectThrows("invalid-plan", () -> zeroArgumentRegistry.requireCallableDeclaration(zeroUnexpectedMaterialization));

		final optionalCaller = binding("Main|Main::optionalCalls", "body:optional-caller");
		final optionalCallee = binding("OptionalCalls|OptionalCalls::optionalInt", "body:optional-callee");
		final omittedOptionalCall = optionalCall(optionalCaller, true);
		final suppliedOptionalCall = optionalCall(optionalCaller, false);
		final optionalRegistry = new OcamlFunctionPlanRegistry();
		optionalRegistry.beginProgram(PROGRAM_REVISION);
		if (optionalRegistry.hasCallableDeclaration(OPTIONAL_CALLEE_ID))
			Context.error("The optional declaration guard reported an unregistered callable.", Context.currentPos());
		if (optionalRegistry.hasOptionalCallableDeclaration(OPTIONAL_CALLEE_ID))
			Context.error("The optional hard-cut guard reported an unregistered callable.", Context.currentPos());
		optionalRegistry.registerCallableDeclaration(optionalDeclaration());
		final exportedDeclaration = optionalRegistry.callableDeclaration(OPTIONAL_CALLEE_ID);
		if (exportedDeclaration == null)
			Context.error("The catalog did not return its registered declaration.", Context.currentPos());
		exportedDeclaration.arguments.pop();
		exportedDeclaration.profileEligibility.pop();
		final retainedDeclaration = optionalRegistry.callableDeclaration(OPTIONAL_CALLEE_ID);
		if (retainedDeclaration == null || !OcamlCallPlan.sameDeclaration(retainedDeclaration, optionalDeclaration()))
			Context.error("A caller mutated the declaration retained by the request catalog.", Context.currentPos());
		if (optionalRegistry.callableDeclaration("absent:callee") != null)
			Context.error("The catalog invented a declaration for an absent callee.", Context.currentPos());
		if (!optionalRegistry.hasCallableDeclaration(OPTIONAL_CALLEE_ID))
			Context.error("The optional declaration guard did not expose the registered callable.", Context.currentPos());
		if (!optionalRegistry.hasOptionalCallableDeclaration(OPTIONAL_CALLEE_ID))
			Context.error("The optional hard-cut guard did not expose the registered optional callable.", Context.currentPos());
		if (registry.hasOptionalCallableDeclaration(CALLEE_ID))
			Context.error("The optional hard-cut guard incorrectly selected a required-argument callable.", Context.currentPos());
		optionalRegistry.requireCallableDeclaration(omittedOptionalCall);
		optionalRegistry.requireCallableDeclaration(suppliedOptionalCall);
		seal(optionalRegistry, optionalCaller, new OcamlCallPlan([omittedOptionalCall, suppliedOptionalCall]), null);
		seal(optionalRegistry, optionalCallee, new OcamlCallPlan([]), optionalBoundary(optionalCallee));
		optionalRegistry.validateCallGraph();

		final omittedSchedule = omittedOptionalCall.evaluationSchedule;
		if (omittedSchedule.length != 2
			|| omittedSchedule[0].kind != OcamlCallEvaluationStepKind.MaterializeOmittedArgument
			|| omittedSchedule[0].argumentIndex != 0
			|| omittedSchedule[0].sourceArgumentIndex != null
			|| omittedSchedule[0].slotId != OcamlCallPlan.argumentSlotId(OPTIONAL_OMITTED_CALL_ID, 0)
			|| omittedSchedule[1].kind != OcamlCallEvaluationStepKind.InvokeCallee
			|| omittedSchedule[1].sourceArgumentIndex != null) {
			Context.error("The omitted optional call did not retain one source-free carrier materialization before invocation.", Context.currentPos());
		}
		final suppliedSchedule = suppliedOptionalCall.evaluationSchedule;
		if (suppliedSchedule[0].kind != OcamlCallEvaluationStepKind.MaterializeArgument || suppliedSchedule[0].sourceArgumentIndex != 0) {
			Context.error("The supplied optional call did not retain source argument zero.", Context.currentPos());
		}
		expectThrows("invalid-plan", () -> OcamlCallPlan.evaluationSchedule(OPTIONAL_OMITTED_CALL_ID, 1, [1]));
		expectThrows("invalid-plan", () -> OcamlCallPlan.evaluationSchedule(OPTIONAL_OMITTED_CALL_ID, 1, [0, 0]));

		final omittedWithoutOptional = OcamlCallPlan.copyValue(omittedOptionalCall.arguments[0]);
		Reflect.setField(omittedWithoutOptional, "parameterOptional", false);
		expectThrows("invalid-plan", () -> optionalRegistry.requireCallableDeclaration(copyCall(omittedOptionalCall, null, null, [omittedWithoutOptional])));

		final omittedWithSourceStep = copyCall(omittedOptionalCall, null, null, null, null, null, [
			{
				kind: OcamlCallEvaluationStepKind.MaterializeArgument,
				argumentIndex: 0,
				sourceArgumentIndex: 0,
				slotId: OcamlCallPlan.argumentSlotId(OPTIONAL_OMITTED_CALL_ID, 0)
			},
			omittedSchedule[1]
		]);
		expectThrows("invalid-plan", () -> optionalRegistry.requireCallableDeclaration(omittedWithSourceStep));

		final suppliedWithoutSourceStep = copyCall(suppliedOptionalCall, null, null, null, null, null, [
			{
				kind: OcamlCallEvaluationStepKind.MaterializeArgument,
				argumentIndex: 0,
				sourceArgumentIndex: null,
				slotId: OcamlCallPlan.argumentSlotId(OPTIONAL_SUPPLIED_CALL_ID, 0)
			},
			suppliedSchedule[1]
		]);
		expectThrows("invalid-plan", () -> optionalRegistry.requireCallableDeclaration(suppliedWithoutSourceStep));

		final nonTrailingOptionalDeclaration = OcamlCallPlan.copyDeclaration(optionalDeclaration());
		Reflect.setField(nonTrailingOptionalDeclaration, "arguments", [optionalNullableValue(0), value(1)]);
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallableDeclarationPlan(nonTrailingOptionalDeclaration));

		final optionalStringDeclaration = OcamlCallPlan.copyDeclaration(optionalDeclaration());
		Reflect.setField(optionalStringDeclaration, "arguments", [optionalStringValue(0)]);
		Reflect.setField(optionalStringDeclaration, "result", stringValue(-1));
		OcamlCallPlan.requireCallableDeclarationPlan(optionalStringDeclaration);
		final omittedOptionalString = copyCall(omittedOptionalCall, null, null, [optionalStringValue(0, true)], stringValue(-1));
		OcamlCallPlan.requireCall(omittedOptionalString);
		final explicitNullOptionalString = copyCall(suppliedOptionalCall, null, null, [explicitNullStringValue(0)], stringValue(-1));
		OcamlCallPlan.requireCall(explicitNullOptionalString);
		final optionalStringBoundary = optionalBoundary(optionalCallee);
		Reflect.setField(optionalStringBoundary, "arguments", [optionalStringValue(0)]);
		Reflect.setField(optionalStringBoundary, "result", stringValue(-1));
		OcamlCallPlan.requireCallableBoundary(optionalStringBoundary);

		final omittedStringWithWrongProof = OcamlCallPlan.copyValue(optionalStringValue(0, true));
		Reflect.setField(omittedStringWithWrongProof, "proofId", "omitted-nullable-int-call-materialization-v1");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(omittedStringWithWrongProof, 0, "fixture omitted optional String"));
		final explicitNullStringWithWrongProof = OcamlCallPlan.copyValue(explicitNullStringValue(0));
		Reflect.setField(explicitNullStringWithWrongProof, "proofId", "identity-call-carrier-v1");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(explicitNullStringWithWrongProof, 0, "fixture explicit null String"));
		final nonTrailingOptionalStringDeclaration = OcamlCallPlan.copyDeclaration(optionalStringDeclaration);
		Reflect.setField(nonTrailingOptionalStringDeclaration, "arguments", [optionalStringValue(0), value(1)]);
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallableDeclarationPlan(nonTrailingOptionalStringDeclaration));

		final optionalDynamicDeclaration = OcamlCallPlan.copyDeclaration(optionalDeclaration());
		Reflect.setField(optionalDynamicDeclaration, "arguments", [optionalDynamicValue(0)]);
		OcamlCallPlan.requireCallableDeclarationPlan(optionalDynamicDeclaration);
		final omittedOptionalDynamic = copyCall(omittedOptionalCall, null, null, [optionalDynamicValue(0, true)]);
		OcamlCallPlan.requireCall(omittedOptionalDynamic);
		final explicitNullOptionalDynamic = copyCall(suppliedOptionalCall, null, null, [explicitNullDynamicValue(0)]);
		OcamlCallPlan.requireCall(explicitNullOptionalDynamic);
		final optionalDynamicBoundary = optionalBoundary(optionalCallee);
		Reflect.setField(optionalDynamicBoundary, "arguments", [optionalDynamicValue(0)]);
		OcamlCallPlan.requireCallableBoundary(optionalDynamicBoundary);
		final omittedDynamicWithWrongProof = OcamlCallPlan.copyValue(optionalDynamicValue(0, true));
		Reflect.setField(omittedDynamicWithWrongProof, "proofId", "dynamic-call-carrier-preserve-v1");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(omittedDynamicWithWrongProof, 0, "fixture omitted optional Dynamic"));
		final omittedDynamicWithoutOptional = OcamlCallPlan.copyValue(optionalDynamicValue(0, true));
		Reflect.setField(omittedDynamicWithoutOptional, "parameterOptional", false);
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(omittedDynamicWithoutOptional, 0, "fixture required Dynamic"));
		final explicitNullDynamicWithWrongProof = OcamlCallPlan.copyValue(explicitNullDynamicValue(0));
		Reflect.setField(explicitNullDynamicWithWrongProof, "proofId", "omitted-dynamic-call-materialization-v1");
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallValue(explicitNullDynamicWithWrongProof, 0, "fixture explicit null optional Dynamic"));

		final voidCaller = binding("Main|Main::voidCalls", "body:void-caller");
		final voidCallee = binding(VOID_CALLEE_ID, "body:void-callee");
		final selectedVoidCall = voidCall(voidCaller);
		final voidRegistry = new OcamlFunctionPlanRegistry();
		voidRegistry.beginProgram(PROGRAM_REVISION);
		voidRegistry.registerCallableDeclaration(voidDeclaration());
		if (!voidRegistry.hasEffectOnlyCallableDeclaration(VOID_CALLEE_ID))
			Context.error("The Void hard-cut guard did not expose the admitted effect-only callable.", Context.currentPos());
		if (registry.hasEffectOnlyCallableDeclaration(CALLEE_ID))
			Context.error("The Void hard-cut guard incorrectly selected a value-returning callable.", Context.currentPos());
		voidRegistry.requireCallableDeclaration(selectedVoidCall);
		seal(voidRegistry, voidCaller, new OcamlCallPlan([selectedVoidCall]), null);
		seal(voidRegistry, voidCallee, new OcamlCallPlan([]), voidBoundary(voidCallee));
		voidRegistry.validateCallGraph();

		final valueKindWithoutValue = OcamlCallPlan.copyDeclaration(voidDeclaration());
		Reflect.setField(valueKindWithoutValue, "resultKind", OcamlCallResultKind.Value);
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallableDeclarationPlan(valueKindWithoutValue));
		final effectKindWithValue = OcamlCallPlan.copyDeclaration(voidDeclaration());
		Reflect.setField(effectKindWithValue, "result", value(-1));
		expectThrows("invalid-plan", () -> OcamlCallPlan.requireCallableDeclarationPlan(effectKindWithValue));
		final valueReturningVoidCall = copyCall(selectedVoidCall, null, null, null, value(-1), null, null, OcamlCallResultKind.Value);
		expectThrows("declaration-mismatch", () -> voidRegistry.requireCallableDeclaration(valueReturningVoidCall));
		final valueReturningVoidBoundary = voidBoundary(voidCallee);
		Reflect.setField(valueReturningVoidBoundary, "resultKind", OcamlCallResultKind.Value);
		Reflect.setField(valueReturningVoidBoundary, "result", value(-1));
		final mismatchedVoidBoundaryRegistry = new OcamlFunctionPlanRegistry();
		mismatchedVoidBoundaryRegistry.beginProgram(PROGRAM_REVISION);
		mismatchedVoidBoundaryRegistry.registerCallableDeclaration(voidDeclaration());
		expectThrows("boundary-declaration-mismatch",
			() -> seal(mismatchedVoidBoundaryRegistry, voidCallee, new OcamlCallPlan([]), valueReturningVoidBoundary));

		expectThrows("duplicate-declaration", () -> registry.registerCallableDeclaration(declaration()));
		expectThrows("duplicate-function-seal", () -> seal(registry, caller, new OcamlCallPlan([]), null));

		final wrongCallee = copyCall(selectedCall, "Missing|Missing::increment");
		expectThrows("missing-declaration", () -> registry.requireCallableDeclaration(wrongCallee));

		final wrongKind = copyCall(selectedCall, null, cast "dynamic-call");
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(wrongKind));

		final wrongArity = copyCall(selectedCall, null, null, [value(0), value(1), value(2)]);
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(wrongArity));

		final materialization = selectedCall.evaluationSchedule[0];
		final invocation = selectedCall.evaluationSchedule[1];
		final missingMaterialization = copyCall(selectedCall, null, null, null, null, null, [invocation]);
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(missingMaterialization));
		final reorderedSchedule = copyCall(selectedCall, null, null, null, null, null, [invocation, materialization]);
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(reorderedSchedule));
		final repeatedMaterialization = copyCall(selectedCall, null, null, null, null, null, [materialization, materialization]);
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(repeatedMaterialization));
		final outOfRangeSchedule = copyCall(selectedCall, null, null, null, null, null, [
			{
				kind: OcamlCallEvaluationStepKind.MaterializeArgument,
				argumentIndex: 1,
				sourceArgumentIndex: 1,
				slotId: OcamlCallPlan.argumentSlotId(CALL_ID, 1)
			},
			invocation
		]);
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(outOfRangeSchedule));
		final wrongSlotSchedule = copyCall(selectedCall, null, null, null, null, null, [
			{
				kind: OcamlCallEvaluationStepKind.MaterializeArgument,
				argumentIndex: 0,
				sourceArgumentIndex: 0,
				slotId: "call-argument-slot:wrong"
			},
			invocation
		]);
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(wrongSlotSchedule));

		final twoSchedule = selectedTwoArgumentCall.evaluationSchedule;
		final reorderedArguments = copyCall(selectedTwoArgumentCall, null, null, null, null, null, [twoSchedule[1], twoSchedule[0], twoSchedule[2]]);
		expectThrows("invalid-plan", () -> twoArgumentRegistry.requireCallableDeclaration(reorderedArguments));
		final repeatedFirstArgument = copyCall(selectedTwoArgumentCall, null, null, null, null, null, [twoSchedule[0], twoSchedule[0], twoSchedule[2]]);
		expectThrows("invalid-plan", () -> twoArgumentRegistry.requireCallableDeclaration(repeatedFirstArgument));
		final skippedFirstArgument = copyCall(selectedTwoArgumentCall, null, null, null, null, null, [twoSchedule[1], twoSchedule[2]]);
		expectThrows("invalid-plan", () -> twoArgumentRegistry.requireCallableDeclaration(skippedFirstArgument));

		final missingRequiredArgument = copyCall(selectedCall, null, null, [], null, null, OcamlCallPlan.evaluationSchedule(CALL_ID, 0));
		expectThrows("declaration-mismatch", () -> registry.requireCallableDeclaration(missingRequiredArgument));

		final wrongSemanticType = copyCall(selectedCall, null, null, [
			{
				index: 0,
				parameterOptional: false,
				inputSemanticTypeId: "Float",
				inputCarrierTypeId: "int",
				inputRepresentationId: "representation:Int:internal-value",
				outputSemanticTypeId: "Int",
				outputCarrierTypeId: "int",
				outputRepresentationId: "representation:Int:internal-value",
				conversion: OcamlCallCarrierConversion.Identity,
				proofId: "identity-call-carrier-v1",
				proofClaim: "fixture"
			}
		]);
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(wrongSemanticType));

		final wrongCarrier = copyCall(selectedCall, null, null, [
			{
				index: 0,
				parameterOptional: false,
				inputSemanticTypeId: "Int",
				inputCarrierTypeId: "Obj.t",
				inputRepresentationId: "representation:Int:internal-value",
				outputSemanticTypeId: "Int",
				outputCarrierTypeId: "Obj.t",
				outputRepresentationId: "representation:Int:internal-value",
				conversion: OcamlCallCarrierConversion.Identity,
				proofId: "identity-call-carrier-v1",
				proofClaim: "fixture"
			}
		]);
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(wrongCarrier));

		final wrongConversion = copyCall(selectedCall, null, null, [
			{
				index: 0,
				parameterOptional: false,
				inputSemanticTypeId: "Int",
				inputCarrierTypeId: "int",
				inputRepresentationId: "representation:Int:internal-value",
				outputSemanticTypeId: "Int",
				outputCarrierTypeId: "int",
				outputRepresentationId: "representation:Int:internal-value",
				conversion: cast "box",
				proofId: "identity-call-carrier-v1",
				proofClaim: "fixture"
			}
		]);
		expectThrows("invalid-plan", () -> registry.requireCallableDeclaration(wrongConversion));

		final missingNullableConversionValue = OcamlCallPlan.copyValue(boxNullableCall.arguments[0]);
		Reflect.setField(missingNullableConversionValue, "conversion", "");
		final missingNullableConversion = copyCall(boxNullableCall, null, null, [missingNullableConversionValue]);
		expectThrows("invalid-plan", () -> nullableRegistry.requireCallableDeclaration(missingNullableConversion));

		final ambiguousNullableIdentity = copyCall(preserveNullableCall, null, null, [nullableValue(0)]);
		expectThrows("invalid-plan", () -> nullableRegistry.requireCallableDeclaration(ambiguousNullableIdentity));

		final wrongNullableProofValue = OcamlCallPlan.copyValue(boxNullableCall.arguments[0]);
		Reflect.setField(wrongNullableProofValue, "proofId", "wrong-proof");
		final wrongNullableProof = copyCall(boxNullableCall, null, null, [wrongNullableProofValue]);
		expectThrows("invalid-plan", () -> nullableRegistry.requireCallableDeclaration(wrongNullableProof));

		final doubleBoxValue = OcamlCallPlan.copyValue(boxNullableCall.arguments[0]);
		Reflect.setField(doubleBoxValue, "inputSemanticTypeId", "Null<Int>");
		Reflect.setField(doubleBoxValue, "inputCarrierTypeId", "Obj.t");
		Reflect.setField(doubleBoxValue, "inputRepresentationId", "representation:Null<Int>:internal-value");
		final doubleBoxCall = copyCall(boxNullableCall, null, null, [doubleBoxValue]);
		expectThrows("invalid-plan", () -> nullableRegistry.requireCallableDeclaration(doubleBoxCall));

		final wrongNullableDirectionValue = OcamlCallPlan.copyValue(preserveNullableCall.arguments[0]);
		Reflect.setField(wrongNullableDirectionValue, "outputSemanticTypeId", "Int");
		Reflect.setField(wrongNullableDirectionValue, "outputCarrierTypeId", "int");
		Reflect.setField(wrongNullableDirectionValue, "outputRepresentationId", "representation:Int:internal-value");
		final wrongNullableDirection = copyCall(preserveNullableCall, null, null, [wrongNullableDirectionValue]);
		expectThrows("invalid-plan", () -> nullableRegistry.requireCallableDeclaration(wrongNullableDirection));

		final conflictingNullableBoundary = nullableBoundary(nullableCallee);
		Reflect.setField(conflictingNullableBoundary.arguments[0], "outputCarrierTypeId", "int");
		final conflictingNullableRegistry = new OcamlFunctionPlanRegistry();
		conflictingNullableRegistry.beginProgram(PROGRAM_REVISION);
		conflictingNullableRegistry.registerCallableDeclaration(nullableDeclaration());
		expectThrows("invalid-plan", () -> seal(conflictingNullableRegistry, nullableCallee, new OcamlCallPlan([]), conflictingNullableBoundary));

		final wrongBoolCarrierValue = OcamlCallPlan.copyValue(selectedBoolCall.arguments[0]);
		Reflect.setField(wrongBoolCarrierValue, "inputCarrierTypeId", "int");
		Reflect.setField(wrongBoolCarrierValue, "outputCarrierTypeId", "int");
		final wrongBoolCarrier = copyCall(selectedBoolCall, null, null, [wrongBoolCarrierValue]);
		expectThrows("invalid-plan", () -> boolRegistry.requireCallableDeclaration(wrongBoolCarrier));

		final wrongBoolProofValue = OcamlCallPlan.copyValue(selectedBoolCall.arguments[0]);
		Reflect.setField(wrongBoolProofValue, "proofId", "wrong-proof");
		final wrongBoolProof = copyCall(selectedBoolCall, null, null, [wrongBoolProofValue]);
		expectThrows("invalid-plan", () -> boolRegistry.requireCallableDeclaration(wrongBoolProof));

		final wrongBoolFamilyProof = copyCall(selectedBoolCall);
		Reflect.setField(wrongBoolFamilyProof, "proofId", "wrong-signature-proof");
		expectThrows("invalid-plan", () -> boolRegistry.requireCallableDeclaration(wrongBoolFamilyProof));

		final conflictingBoolBoundary = boolBoundary(boolCallee);
		Reflect.setField(conflictingBoolBoundary.result, "outputRepresentationId", "representation:Int:internal-value");
		final conflictingBoolRegistry = new OcamlFunctionPlanRegistry();
		conflictingBoolRegistry.beginProgram(PROGRAM_REVISION);
		conflictingBoolRegistry.registerCallableDeclaration(boolDeclaration());
		expectThrows("invalid-plan", () -> seal(conflictingBoolRegistry, boolCallee, new OcamlCallPlan([]), conflictingBoolBoundary));

		final ambiguousNullableBoolIdentity = copyCall(preserveNullableBoolCall, null, null, [nullableBoolValue(0)]);
		expectThrows("invalid-plan", () -> nullableBoolRegistry.requireCallableDeclaration(ambiguousNullableBoolIdentity));

		final wrongNullableBoolProofValue = OcamlCallPlan.copyValue(boxNullableBoolCall.arguments[0]);
		Reflect.setField(wrongNullableBoolProofValue, "proofId", "wrong-proof");
		final wrongNullableBoolProof = copyCall(boxNullableBoolCall, null, null, [wrongNullableBoolProofValue]);
		expectThrows("invalid-plan", () -> nullableBoolRegistry.requireCallableDeclaration(wrongNullableBoolProof));

		final doubleBoolBoxValue = OcamlCallPlan.copyValue(boxNullableBoolCall.arguments[0]);
		Reflect.setField(doubleBoolBoxValue, "inputSemanticTypeId", "Null<Bool>");
		Reflect.setField(doubleBoolBoxValue, "inputCarrierTypeId", "Obj.t");
		Reflect.setField(doubleBoolBoxValue, "inputRepresentationId", "representation:Null<Bool>:internal-value");
		final doubleBoolBoxCall = copyCall(boxNullableBoolCall, null, null, [doubleBoolBoxValue]);
		expectThrows("invalid-plan", () -> nullableBoolRegistry.requireCallableDeclaration(doubleBoolBoxCall));

		final wrongNullableBoolDirectionValue = OcamlCallPlan.copyValue(preserveNullableBoolCall.arguments[0]);
		Reflect.setField(wrongNullableBoolDirectionValue, "outputSemanticTypeId", "Bool");
		Reflect.setField(wrongNullableBoolDirectionValue, "outputCarrierTypeId", "bool");
		Reflect.setField(wrongNullableBoolDirectionValue, "outputRepresentationId", "representation:Bool:internal-value");
		final wrongNullableBoolDirection = copyCall(preserveNullableBoolCall, null, null, [wrongNullableBoolDirectionValue]);
		expectThrows("invalid-plan", () -> nullableBoolRegistry.requireCallableDeclaration(wrongNullableBoolDirection));

		final conflictingNullableBoolBoundary = nullableBoolBoundary(nullableBoolCallee);
		Reflect.setField(conflictingNullableBoolBoundary.arguments[0], "outputCarrierTypeId", "bool");
		final conflictingNullableBoolRegistry = new OcamlFunctionPlanRegistry();
		conflictingNullableBoolRegistry.beginProgram(PROGRAM_REVISION);
		conflictingNullableBoolRegistry.registerCallableDeclaration(nullableBoolDeclaration());
		expectThrows("invalid-plan", () -> seal(conflictingNullableBoolRegistry, nullableBoolCallee, new OcamlCallPlan([]), conflictingNullableBoolBoundary));

		final wrongMixedArgument = copyCall(preserveMixedCall, null, null, [
			boolValue(0),
			nullableBoolArgument(1, OcamlCallCarrierConversion.PreserveNullableBoolCarrier),
			boolValue(2),
			nullableArgument(3, OcamlCallCarrierConversion.PreserveNullableIntCarrier)
		]);
		expectThrows("declaration-argument-mismatch", () -> mixedRegistry.requireCallableDeclaration(wrongMixedArgument));

		final wrongMixedResult = copyCall(preserveMixedCall, null, null, null, boolValue(-1));
		expectThrows("declaration-mismatch", () -> mixedRegistry.requireCallableDeclaration(wrongMixedResult));

		final conflictingMixedBoundary = mixedBoundary(mixedCallee);
		Reflect.setField(conflictingMixedBoundary.arguments[0], "outputCarrierTypeId", "bool");
		final conflictingMixedRegistry = new OcamlFunctionPlanRegistry();
		conflictingMixedRegistry.beginProgram(PROGRAM_REVISION);
		conflictingMixedRegistry.registerCallableDeclaration(mixedDeclaration());
		expectThrows("invalid-plan", () -> seal(conflictingMixedRegistry, mixedCallee, new OcamlCallPlan([]), conflictingMixedBoundary));

		final staleCaller = copyCall(selectedCall, null, null, null, null, "body:stale");
		final staleCallerRegistry = new OcamlFunctionPlanRegistry();
		staleCallerRegistry.beginProgram(PROGRAM_REVISION);
		staleCallerRegistry.registerCallableDeclaration(declaration());
		expectThrows("stale-caller-binding", () -> seal(staleCallerRegistry, caller, new OcamlCallPlan([staleCaller]), null));

		final missingBoundaryRegistry = new OcamlFunctionPlanRegistry();
		missingBoundaryRegistry.beginProgram(PROGRAM_REVISION);
		missingBoundaryRegistry.registerCallableDeclaration(declaration());
		seal(missingBoundaryRegistry, caller, new OcamlCallPlan([selectedCall]), null);
		expectThrows("missing-callable", () -> missingBoundaryRegistry.validateCallGraph());

		// Consumed function plans may be released after syntax construction while preserving
		// duplicate-seal guards and whole-program missing-callable validation.
		missingBoundaryRegistry.releaseConsumedFunctionPlan(caller.functionId);
		expectThrows("duplicate-function-seal", () -> seal(missingBoundaryRegistry, caller, new OcamlCallPlan([]), null));
		expectThrows("missing-callable", () -> missingBoundaryRegistry.validateCallGraph());

		for (sample in [
			"",
			"abc",
			"call-argument-slot:Main|Main::run|0",
			"reflaxe.ocaml:" + [for (i in 0...32) "0123456789abcdef"].join("")
		]) {
			final fastDigest = reflaxe.ocaml.util.OcamlSha256.encode(sample);
			final stdDigest = haxe.crypto.Sha256.encode(sample);
			if (fastDigest != stdDigest)
				throw 'OcamlSha256 mismatch for length=${sample.length}: $fastDigest != $stdDigest';
		}

		final rawBinary = haxe.io.Bytes.alloc(8);
		for (idx => byteVal in [0x00, 0xFF, 0x80, 0xFE, 0xC0, 0xAF, 0x00, 0x7F])
			rawBinary.set(idx, byteVal);
		final byteSamples:Array<haxe.io.Bytes> = [rawBinary];
		for (length in [0, 1, 55, 56, 63, 64, 65, 119, 120, 127, 128, 129, 256, 1025]) {
			final b = haxe.io.Bytes.alloc(length);
			for (index in 0...length)
				b.set(index, (index * 37 + 13) & 0xFF);
			byteSamples.push(b);
		}
		for (bytes in byteSamples) {
			final expected = haxe.crypto.Sha256.make(bytes).toHex();
			final fastBytes = reflaxe.ocaml.util.OcamlSha256.bytes(bytes);
			final reportBytes = reflaxe.ocaml.reports.OcamlReportJson.hashBytes(bytes);
			if (fastBytes != expected || reportBytes != expected)
				throw 'OcamlSha256.bytes mismatch for length=${bytes.length}: fast=$fastBytes report=$reportBytes expected=$expected';
		}

		// OcamlTypeTools.follow must match haxe.macro.TypeTools.follow on terminal,
		// nullable, zero-parameter typedef, and parameterized typedef types.
		for (complex in [
			macro :Int,
			macro :Null<Int>,
			macro :Null<String>,
			macro :Null<Bool>,
			macro :Null<Array<Int>>,
			macro :Null<haxe.PosInfos>,
			macro :String,
			macro :Array<Int>,
			macro :() -> Void,
			macro :{
				a:Int
			},
			macro :haxe.PosInfos,
			macro :haxe.ds.Map<String, Int>
		]) {
			final resolved = Context.resolveType(complex, Context.currentPos());
			final fast = haxe.macro.TypeTools.toString(reflaxe.ocaml.util.OcamlTypeTools.follow(resolved));
			final std = haxe.macro.TypeTools.toString(haxe.macro.TypeTools.follow(resolved));
			if (fast != std)
				throw 'OcamlTypeTools.follow mismatch: $fast != $std';
		}

		// OcamlLoweredOrigin.normalizeSourcePath cache must return identical normalized output.
		final firstNormalized = reflaxe.ocaml.lowered.OcamlLoweredOrigin.normalizeSourcePath("/tmp/example/src/Foo.hx");
		final secondNormalized = reflaxe.ocaml.lowered.OcamlLoweredOrigin.normalizeSourcePath("/tmp/example/src/Foo.hx");
		if (firstNormalized != secondNormalized || firstNormalized != "external-source/Foo.hx")
			throw 'OcamlLoweredOrigin.normalizeSourcePath cache mismatch: $firstNormalized vs $secondNormalized';

		expectPreWriteValidation(caller, selectedCall);

		StandaloneCallPlanChecks.run();
		Sys.println("REFLAXE_OCAML_CALL_PLAN_FIXTURE:PASS");
		return macro null;
	}
}
