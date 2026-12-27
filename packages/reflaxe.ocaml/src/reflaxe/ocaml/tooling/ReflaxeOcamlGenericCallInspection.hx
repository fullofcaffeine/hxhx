package reflaxe.ocaml.tooling;

import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.PROOF_CLAIM as genericCallProofClaim;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.PROOF_ID as genericCallProofId;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.fingerprint as genericCallFingerprint;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.require as genericCallRequire;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.nominalProofs as genericCallNominalProofs;
import reflaxe.ocaml.lowered.OcamlGenericInstanceCallContract.OcamlGenericNominalKind;
import reflaxe.ocaml.util.OcamlSha256 as Sha256;
import reflaxe.ocaml.tooling.InspectionReport.InspectionCall;
import reflaxe.ocaml.tooling.InspectionReport.InspectionRepresentationDecision;
import reflaxe.ocaml.lowered.OcamlGenericCallConversion.OcamlGenericValueShape;
import reflaxe.ocaml.reports.OcamlGenericCallReport.targetFromReport;

/** Validates decoded generic call reports against their exact receiver and caller identities. */
function validate(call:InspectionCall, representations:Map<String, InspectionRepresentationDecision>):Void {
	if (call.genericInstanceTarget == null)
		throw 'Generic call "${call.id}" has no decoded target.';
	final target = targetFromReport(call.genericInstanceTarget);
	genericCallRequire(target);
	final receiver = representations.get(target.receiverRepresentationId);
	if (receiver == null
		|| receiver.semanticTypeId != target.receiverTypeId
		|| receiver.boxingPolicy != "nullable-nominal-call-carrier"
		|| receiver.domain != "generic-call-value"
		|| receiver.programRevision != call.programRevision)
		throw 'Generic call "${call.id}" has no matching direct-record receiver proof.';
	for (proof in genericCallNominalProofs(target)) {
		final value = representations.get(proof.representationId);
		final enumArgument = proof.kind == OcamlGenericNominalKind.EnumArgument;
		if (value == null
			|| value.semanticTypeId != proof.typeId
			|| value.boxingPolicy != (enumArgument ? "direct-native-enum-carrier" : "nullable-nominal-call-carrier")
			|| value.programRevision != call.programRevision
			|| value.domain != (enumArgument ? "internal-value" : "generic-call-value"))
			throw 'Generic call "${call.id}" has no matching ${enumArgument ? "enum-argument" : "class-value"} representation proof.';
	}
	final expectedId = "call:" + Sha256.encode([
		call.functionId,
		call.programRevision,
		call.bodyRevision,
		call.pipelineRevision,
		'${call.sourceFile}:${call.sourceMin}:${call.sourceMax}',
		genericCallFingerprint(target)
	].join("|")).substr(0, 24);
	if (call.kind != "generic-instance-haxe-method"
		|| call.id != expectedId
		|| call.calleeId != '${target.moduleId}|${target.typeName}::${target.fieldName}'
		|| call.sourceModuleId != target.moduleId
		|| call.sourceTypeName != target.typeName
		|| call.sourceFieldName != target.fieldName
		|| call.receiver != null
		|| call.arguments.length != 0
		|| call.result != null
		|| call.resultMaterialization != null
		|| call.resultKind != (target.resultShape == EffectOnly ? "effect-only-void" : "value")
		|| call.dynamicFunctionTarget != null
		|| call.standardArrayTarget != null
		|| call.standardIMapTarget != null
		|| call.structuralIteratorTarget != null
		|| call.proofId != genericCallProofId
		|| call.proofClaim != genericCallProofClaim
		|| call.reason.length == 0
		|| call.functionId.length == 0
		|| call.programRevision.length == 0
		|| call.bodyRevision.length == 0
		|| call.pipelineRevision.length == 0
		|| call.sourceFile.length == 0
		|| call.profileEligibility.join(",") != "metal,portable")
		throw 'Generic call "${call.id}" has stale or conflicting method, result, proof, or caller facts.';
}
