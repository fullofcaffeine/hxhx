import reflaxe.ocaml.lowered.OcamlLocalConversionIdentity.occurrenceId;
import reflaxe.ocaml.lowered.OcamlLocalConversionModel.OcamlLocalConversionRole;
import reflaxe.ocaml.tooling.ReflaxeOcamlInspection;

/** Keep the inspector in its tooling classpath, independent of framework registration. */
function verifyInspection():Void {
	final expectedId = occurrenceId({
		functionId: "Main::run",
		programRevision: "sha256:prog",
		bodyRevision: "sha256:body",
		pipelineRevision: "v1"
	}, "v1", OcamlLocalConversionRole.Read, {
		file: "café/src/Main.hx",
		min: 1,
		max: 12
	});
	final inspectedId = @:privateAccess ReflaxeOcamlInspection.localConversionOccurrenceId({
		id: expectedId,
		localId: "v1",
		role: "read",
		sourceFile: "café/src/Main.hx",
		sourceMin: 1,
		sourceMax: 12,
		inputSemanticTypeId: "Int",
		inputCarrierTypeId: "int",
		outputSemanticTypeId: "Null<Int>",
		outputCarrierTypeId: "int option",
		conversion: "box",
		reason: "test",
		proofId: "proof",
		proofClaim: "claim",
		profileEligibility: ["portable"],
		functionId: "Main::run",
		programRevision: "sha256:prog",
		bodyRevision: "sha256:body",
		pipelineRevision: "v1",
		unsafeOperationId: null
	});
	if (expectedId != inspectedId)
		throw 'Non-ASCII inspection occurrence mismatch: $expectedId != $inspectedId';
}
