import haxe.io.Bytes;
import reflaxe.ocaml.lifecycle.OcamlSemanticLifecycleTraceWriter;
import reflaxe.ocaml.lowered.OcamlDynamicStringPlan;
import reflaxe.ocaml.lowered.OcamlFunctionPlanBinding;
import reflaxe.ocaml.lowered.OcamlLoweredOrigin.OcamlLoweredSourceSpan;
import reflaxe.ocaml.lowered.OcamlNativeEnumRepresentation;
import reflaxe.ocaml.lowered.OcamlNullableEnumCarrier;
import reflaxe.ocaml.lowered.OcamlRepresentationRegistry;
import reflaxe.ocaml.lowered.OcamlStringDefaultPlan;
import reflaxe.ocaml.lowered.OcamlUnrepresentedFieldDefaultPlan;
import reflaxe.ocaml.reuse.OcamlTargetReuseContract;
import reflaxe.ocaml.runtimegen.OcamlRuntimeRequirementLedger;
import reflaxe.ocaml.runtimegen.OcamlRuntimeRequirementReportWriter;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseModel;
import reflaxe.ocaml.runtimegen.RuntimeSelectionShadowReportWriter;
import reflaxe.ocaml.runtimegen.RuntimeSourceManifest;
import reflaxe.ocaml.runtimegen.RuntimeSourceManifestModel.RuntimeSourceManifestSnapshot;
import reflaxe.ocaml.util.OcamlSha256;

/** Fixed FIPS 180-4 UTF-8 SHA-256 vectors verified across macro and standalone hosts. */
class HostDigest {
	static function check(value:String, expected:String):Void {
		if (OcamlSha256.encode(value) != expected || OcamlSha256.bytes(Bytes.ofString(value)) != expected)
			throw "Host digest mismatch for " + value;
	}

	/** Node's independent report encoder and SHA-256 give these fixed UTF-8 expectations. */
	static function checkRuntimeReports(ledger:OcamlRuntimeRequirementLedger):Void {
		final manifest:RuntimeSourceManifestSnapshot = {
			schemaVersion: RuntimeSourceManifest.SCHEMA_VERSION,
			model: RuntimeSourceManifest.MODEL,
			runtimeVersion: "fixture-v1",
			revision: "sha256:" + StringTools.lpad("", "a", 64),
			modules: [
				{
					module: "HxRuntime",
					scope: RuntimeSourceManifest.APPLICATION_SCOPE,
					files: [
						{path: "café/日本語🚀.ml", sha256: "sha256:" + StringTools.lpad("", "b", 64), bytes: 7}
					],
					dependencies: [],
					duneLibraries: [],
					profiles: ["portable"],
					license: "MIT"
				}
			]
		};
		final requirements = ledger.requirementsSorted();
		final roots = ["HxRuntime"];
		final shadow = RuntimeSelectionShadowReportWriter.build("portable", "selective", "requirements", ledger.revision(), false, manifest, requirements,
			roots, manifest.modules, [
			{
				module: "HxRuntime",
				reasons: ["requirement:" + requirements[0].id]
			}
		]);
		final expected = "sha256:cea416969b46bf5b3ba1da3cfc60803582c755d30b865449360d3b015de11ebe";
		if (shadow.currentSelection.revision != expected || shadow.requirementsOnlySelection.revision != expected)
			throw 'Wrong selection revisions ${shadow.currentSelection.revision}, ${shadow.requirementsOnlySelection.revision}';
		if (shadow.reportRevision != "sha256:586b5fadd8d7d8321a5474449bacf3f2b46a3e7b7e233c0039fcb2ab8ba9469d")
			throw 'Wrong shadow report revision ${shadow.reportRevision}';
		final report = @:privateAccess OcamlRuntimeRequirementReportWriter.build("portable", false, Selective, "requirements", manifest, requirements,
			ledger.revision(), roots, manifest.modules);
		if (report.reportRevision != "sha256:81115bacdc6b291b3fb06f9b684e2377c49f9c448821f2e42f24b1badc971f1f")
			throw 'Wrong requirement report revision ${report.reportRevision}';
	}

	/** Fixed Node SHA-256 vectors, with field lengths measured in Unicode code points. */
	static function checkLowering():Void {
		final label = "café.日本語🚀";
		final source:OcamlLoweredSourceSpan = {file: label + ".hx", min: 1, max: 9};
		final descriptor = @:privateAccess OcamlNativeEnumRepresentation.withRevision({
			semanticTypeId: label,
			sourceModuleId: "café.Main",
			sourceTypeName: "日本語🚀",
			targetModuleName: "Main",
			targetTypeName: "t",
			revision: ""
		});
		if (descriptor.revision != "sha256:ded45d003d28f441316f6d62fb01e987b172234a47511b820e3a4152e42311dd")
			throw 'Wrong native enum revision ${descriptor.revision}';
		final crossing = @:privateAccess OcamlNullableEnumCarrier.crossingFingerprint(descriptor, label, "in", "out", "v", "p");
		if (crossing != "sha256:417b6ee745b6107e1e4c2af791e9deff4d5180d54b0cefb37989f94dc55ee9c6")
			throw 'Wrong nullable enum revision $crossing';
		final binding:OcamlFunctionPlanBinding = {
			functionId: label,
			programRevision: "p",
			bodyRevision: "b",
			pipelineRevision: "v"
		};
		final conversion = OcamlDynamicStringPlan.sealRevision("id", source, source, StdString, DirectCarrier, "T", "Obj.t", 0, binding, "req", "std-string");
		if (conversion != "sha256:a2398fa03196f85aaba59721bb174a6303533b0b044f7ab2a584548c7f01a1bb")
			throw 'Wrong dynamic string revision $conversion';
		final registry = new OcamlRepresentationRegistry();
		registry.beginProgram("p");
		final plan = OcamlStringDefaultPlan.seal(registry.selectExactString(InstanceField), label, "v", source);
		if (plan.revision != "sha256:d993a95ebbc1881459fbf47cef85404e2a944c00d86f5dabbf4dcf9852ae39e8")
			throw 'Wrong string default revision ${plan.revision}';
		// The nested requirement must use canonical report JSON before framing.
		final requirement = OcamlRuntimeRequirementLedger.requirementForCompilerInfrastructure(OcamlRuntimeRequirementLedger.CORE_RUNTIME);
		final field = @:privateAccess OcamlUnrepresentedFieldDefaultPlan.revisionFor("unrepresented-field-default:" + label, label, "v", source, "T",
			RuntimeNull, ["metal", "portable"], requirement);
		if (field != "sha256:a80afba728a7352a4b7add8335650f3d2f33a7e7d9149b9a1ca9ddbc46d34b3a")
			throw 'Wrong field default revision $field';
	}

	static function checkAll():Void {
		checkLowering();
		// Independent UTF-8 vectors for the target's JSON reuse key and runtime inventory.
		final candidate = @:privateAccess OcamlTargetReuseContract.revision(OcamlTargetReuseContract.IMPLEMENTATION_MODEL, ["café", "日本語🚀"]);
		if (candidate != "sha256:3212fdc652c577625e9ad8dc59db7c7d30a5d2b5412891bde6140609ac1c5eaa")
			throw 'Wrong target implementation revision $candidate';
		final ledger = new OcamlRuntimeRequirementLedger();
		ledger.beginProgram("café/日本語🚀");
		if (ledger.revision() != "sha256:8d0c3df32985ad93de16f0727e4121031a5b028a8b12e48d8778d7db331e8668")
			throw "Wrong runtime requirement revision";
		ledger.recordCompilerInfrastructure(OcamlRuntimeRequirementLedger.CORE_RUNTIME);
		if (ledger.revision() != "sha256:4b47aa808c293a988d92380012427eb39c147ef4f33ad62738357bca0006b22d")
			throw 'Host-dependent runtime requirement revision ${ledger.revision()}';
		checkRuntimeReports(ledger);
		// Exercise the exact revision used by OcamlMethodDispatchUseSyntax.
		final dispatch = OcamlRuntimeUseModel.methodDispatchUseRevision({
			functionId: "fn",
			programRevision: "p",
			bodyRevision: "b",
			pipelineRevision: "v"
		}, "café", "日本語🚀");
		if (dispatch != "sha256:b3b9005b8c926c8cc6918dce395ae0899b3b28ebe06d5564a9490193a4f0fb69")
			throw 'Wrong method dispatch revision $dispatch';
		final report = @:privateAccess OcamlSemanticLifecycleTraceWriter.renderTrace("p", "v", [
			{
				functionId: "café",
				programRevision: "p",
				pipelineRevision: "v",
				preprocessorId: "pre",
				phase: "after",
				bodyRevision: "b",
				familyId: "f",
				action: "keep",
				artifactIds: ["日本語🚀"]
			}
		], null);
		if (!StringTools.contains(report, "sha256:4ee58d01ce000f05a7cef90c6164c696a9ab5a51df9232273821fab95f388bf2"))
			throw 'Wrong lifecycle event revision $report';
		check("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
		check("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
		check("é", "4a99557e4033c3539de2eb65472017cad5f9557f7a0625a09f1c3f6e2ba69c4c");
		check("日本語", "77710aedc74ecfa33685e33a6c7df5cc83004da1bdcef7fb280f5c2b2e97e0a5");
		check("é🚀", "5db4d7b036b83313f6bf71b894e20df431c6641a66b76a9a34f09025568468d2");
		check(StringTools.lpad("", "a", 55), "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318");
		check(StringTools.lpad("", "a", 56), "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a");
		check(StringTools.lpad("", "a", 64), "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb");
		if (OcamlSha256.bytes(Bytes.ofHex("00ff8001")) != "6509423fd9da5c225d2f8619ffae394b40f9f7686fee55a38c54b1424ac65f46")
			throw "Host binary digest mismatch";
	}

	#if macro
	public static function verifyMacro():Void {
		checkAll();
		trace("MACRO_DIGEST_OK");
	}
	#end

	#if !macro
	public static function main():Void {
		#if (!reflaxe_host || !reflaxe_runtime)
		#error "Expected a standalone Reflaxe host"
		#end
		checkAll();
		trace("HOST_DIGEST_OK");
	}
	#end
}
