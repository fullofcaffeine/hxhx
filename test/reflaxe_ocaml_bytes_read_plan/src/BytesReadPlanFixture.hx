package;

import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type.ClassField;
import haxe.macro.Type.TypedExpr;
import haxe.macro.TypedExprTools;
import reflaxe.ocaml.lowered.OcamlBytesProducerModel.OcamlBytesEncodingKind;
import reflaxe.ocaml.lowered.OcamlBytesReadModel.OcamlBytesReadContract;
import reflaxe.ocaml.lowered.OcamlBytesReadModel.OcamlBytesReadDecision;
import reflaxe.ocaml.lowered.OcamlBytesReadModel.OcamlBytesReadKind;
import reflaxe.ocaml.lowered.OcamlBytesReadModel.OcamlBytesReadReceiverConversion;
import reflaxe.ocaml.lowered.OcamlBytesReadModel.OcamlBytesReadResultKind;
import reflaxe.ocaml.lowered.OcamlBytesReadPlan;
import reflaxe.ocaml.lowered.OcamlBytesReadPlan.OcamlBytesReadPlanner;
import reflaxe.ocaml.lowered.OcamlBytesRepresentationModel.OcamlBytesRepresentationContract;
import reflaxe.ocaml.lowered.OcamlFunctionPlanBinding;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry;
import reflaxe.ocaml.lowered.OcamlFunctionPlanRegistry.OcamlSealedStandaloneExpressionPlan;
import reflaxe.ocaml.lowered.OcamlRepresentationModel.OcamlRepresentationDomain;
import reflaxe.ocaml.lowered.OcamlRepresentationRegistry;
import reflaxe.ocaml.runtimegen.OcamlBytesRuntimeRequirementRecorder;
import reflaxe.ocaml.runtimegen.OcamlRuntimeRequirementLedger;

/**
	Checks the revision-bound contract for exact read-only Bytes operations.

	The fixture uses real typed standard-library calls, verifies source-order
	evaluation and result carriers, then corrupts sealed facts so incomplete or
	stale records fail before OCaml syntax can be constructed.
**/
class BytesReadPlanFixture {
	static inline final PROGRAM_REVISION = "program:bytes-read-fixture";
	static inline final BODY_REVISION = "body:bytes-read-fixture";
	static inline final PIPELINE_REVISION = "pipeline:bytes-read-fixture";
	static var expectedFailureIndex = 0;

	public static macro function run():Expr {
		final representations = new OcamlRepresentationRegistry();
		representations.beginProgram(PROGRAM_REVISION);
		final cases = caseFields();
		final expected = [
			"length" => contract(OcamlBytesReadKind.Length, OcamlBytesEncodingKind.NotApplicable, OcamlBytesReadResultKind.IntValue, 0),
			"nullableLength" => contract(OcamlBytesReadKind.Length, OcamlBytesEncodingKind.NotApplicable, OcamlBytesReadResultKind.IntValue, 0,
				OcamlBytesReadReceiverConversion.RequireNonNullBytes),
			"sub" => contract(OcamlBytesReadKind.Sub, OcamlBytesEncodingKind.NotApplicable, OcamlBytesReadResultKind.BytesValue, 2),
			"compare" => contract(OcamlBytesReadKind.Compare, OcamlBytesEncodingKind.NotApplicable, OcamlBytesReadResultKind.IntValue, 1),
			"getStringDefault" => contract(OcamlBytesReadKind.GetString, OcamlBytesEncodingKind.Omitted, OcamlBytesReadResultKind.StringValue, 2),
			"getStringExplicitNull" => contract(OcamlBytesReadKind.GetString, OcamlBytesEncodingKind.ExplicitNull, OcamlBytesReadResultKind.StringValue, 3),
			"getStringUtf8" => contract(OcamlBytesReadKind.GetString, OcamlBytesEncodingKind.UTF8, OcamlBytesReadResultKind.StringValue, 3),
			"getStringRawNative" => contract(OcamlBytesReadKind.GetString, OcamlBytesEncodingKind.RawNative, OcamlBytesReadResultKind.StringValue, 3),
			"toString" => contract(OcamlBytesReadKind.ToString, OcamlBytesEncodingKind.NotApplicable, OcamlBytesReadResultKind.StringValue, 0),
			"toHex" => contract(OcamlBytesReadKind.ToHex, OcamlBytesEncodingKind.NotApplicable, OcamlBytesReadResultKind.StringValue, 0),
			"receiverAndArgumentsInSourceOrder" => contract(OcamlBytesReadKind.Sub, OcamlBytesEncodingKind.NotApplicable, OcamlBytesReadResultKind.BytesValue,
				2),
			"nullableReceiverAndArgumentsInSourceOrder" => contract(OcamlBytesReadKind.Sub, OcamlBytesEncodingKind.NotApplicable,
				OcamlBytesReadResultKind.BytesValue, 2, OcamlBytesReadReceiverConversion.RequireNonNullBytes)
		];

		final allDecisions:Array<OcamlBytesReadDecision> = [];
		for (name => expectedContract in expected) {
			final field = requireField(cases, name);
			final body = requireBody(field);
			final binding = binding(name);
			final first = new OcamlBytesReadPlanner(binding, representations).plan(body);
			final second = new OcamlBytesReadPlanner(binding, representations).plan(body);
			if (first.revision != second.revision)
				Context.error('Bytes read case "$name" has a non-deterministic plan revision.', field.pos);
			final decisions = first.decisions();
			if (decisions.length != 1)
				Context.error('Bytes read case "$name" expected one decision, received ${decisions.length}.', field.pos);
			final decision = decisions[0];
			final expectedOrder = decision.hasReceiver ? [-1].concat([for (index in 0...decision.argumentCount) index]) : [
				for (index in 0...decision.argumentCount)
					index
			];
			if (decision.kind != expectedContract.kind
				|| decision.encoding != expectedContract.encoding
				|| decision.resultKind != expectedContract.resultKind
				|| decision.argumentCount != expectedContract.argumentCount
				|| decision.receiverConversion != expectedContract.receiverConversion
				|| decision.evaluationOrder.join(",") != expectedOrder.join(",")
				|| !decision.hasReceiver
				|| decision.functionId != binding.functionId
				|| decision.programRevision != binding.programRevision
				|| decision.bodyRevision != binding.bodyRevision
				|| decision.pipelineRevision != binding.pipelineRevision) {
				Context.error('Bytes read case "$name" disagrees with its typed read contract.', field.pos);
			}
			final expectedRuntimeSymbols = decision.receiverConversion == OcamlBytesReadReceiverConversion.RequireNonNullBytes ? [
				"HxRuntime.is_null",
				"HxRuntime.hx_throw_typed",
				"HxBytes." + OcamlBytesReadContract.fieldName(decision.kind)
			] : ["HxBytes." + OcamlBytesReadContract.fieldName(decision.kind)];
			final actualRuntimeSymbols = decision.runtimeUseOccurrences.map(occurrence -> occurrence.exactSymbol);
			if (actualRuntimeSymbols.join(",") != expectedRuntimeSymbols.join(","))
				Context.error('Bytes read case "$name" does not own its exact private runtime names in evaluation order.', field.pos);
			final occurrence = readOccurrence(body);
			if (occurrence == null || first.requireFor(occurrence, representations).id != decision.id)
				Context.error('Bytes read case "$name" did not resolve its exact sealed occurrence.', field.pos);
			if (name == "toHex") {
				// Inlining can retain the original call span on distinct typed nodes.
				function clone():TypedExpr
					return {expr: occurrence.expr, pos: occurrence.pos, t: occurrence.t};
				final other = clone();
				final root:TypedExpr = {expr: TBlock([occurrence, other]), pos: occurrence.pos, t: occurrence.t};
				final planner = new OcamlBytesReadPlanner(binding, representations);
				final copies = planner.plan(root);
				if (copies.decisions().length != 2
					|| copies.revision != planner.plan(root).revision
					|| copies.requireFor(other, representations).id == copies.requireFor(occurrence, representations).id
					|| copies.decisionFor(clone()) != null)
					Context.error("Inlined Bytes reads need stable, distinct decisions", field.pos);
				expectThrows("conflicting-read", () -> new OcamlBytesReadPlan(copies.decisions()));
				expectThrows("duplicate-occurrence", () -> planner.plan({expr: TBlock([occurrence, occurrence]), pos: root.pos, t: root.t}));
				expectThrows("invalid-read", () -> new OcamlBytesReadPlan([copy(decision, {ordinal: 1})]));
			}
			allDecisions.push(decision);
		}

		for (name in [
			"fastGet",
			"get",
			"getUInt16",
			"getInt32",
			"getData",
			"deferredFloat",
			"deferredDouble",
			"deferredInt64"
		]) {
			final body = requireBody(requireField(cases, name));
			if (readOccurrence(body) != null)
				Context.error('Inline-expanded or deferred Bytes operation "$name" was admitted as a surviving call.', Context.currentPos());
		}

		final ledger = new OcamlRuntimeRequirementLedger();
		ledger.beginProgram(PROGRAM_REVISION);
		for (decision in allDecisions)
			OcamlBytesRuntimeRequirementRecorder.recordRead(ledger, decision);
		final requirements = ledger.requirementsSorted();
		final nullableDecisionCount = allDecisions.filter(decision -> decision.receiverConversion == OcamlBytesReadReceiverConversion.RequireNonNullBytes)
			.length;
		final expectedRequirementCount = allDecisions.length + nullableDecisionCount;
		if (requirements.length != expectedRequirementCount)
			Context.error('Expected $expectedRequirementCount Bytes read requirements, received ${requirements.length}.', Context.currentPos());
		for (requirement in requirements) {
			final validRead = requirement.semanticCapability == OcamlBytesRuntimeRequirementRecorder.HAXE_BYTES_READ
				&& requirement.subject.id == OcamlBytesRepresentationContract.DIRECT_SEMANTIC_TYPE_ID
				&& requirement.rootModules.length == 1
				&& requirement.rootModules[0] == "HxBytes";
			final validNullableReceiver = requirement.semanticCapability == OcamlBytesRuntimeRequirementRecorder.HAXE_BYTES_READ_NULLABLE_RECEIVER
				&& requirement.subject.id == OcamlBytesRepresentationContract.EXPLICIT_NULL_SEMANTIC_TYPE_ID
				&& requirement.rootModules.length == 1
				&& requirement.rootModules[0] == "HxRuntime";
			if (!validRead && !validNullableReceiver) {
				Context.error('Runtime requirement "${requirement.id}" does not select the exact HxBytes read contract.', Context.currentPos());
			}
		}

		final sample = Lambda.find(allDecisions,
			decision -> decision.kind == OcamlBytesReadKind.Length
				&& decision.receiverConversion == OcamlBytesReadReceiverConversion.Identity);
		if (sample == null)
			Context.error("The Bytes read fixture has no length decision.", Context.currentPos());
		expectThrows("duplicate-read", () -> new OcamlBytesReadPlan([sample, sample]));
		expectThrows("conflicting-read", () -> new OcamlBytesReadPlan([sample, reseal(sample, {bodyRevision: sample.bodyRevision + ":conflict"})]));
		expectThrows("invalid-read", () -> new OcamlBytesReadPlan([copy(sample, {kind: OcamlBytesReadKind.Sub})]));
		expectThrows("invalid-read", () -> new OcamlBytesReadPlan([copy(sample, {argumentCount: sample.argumentCount + 1})]));
		expectThrows("invalid-read-runtime-use", () -> new OcamlBytesReadPlan([copy(sample, {runtimeUseOccurrences: []})]));
		expectThrows("invalid-read-runtime-use", () -> new OcamlBytesReadPlan([
			copy(sample, {runtimeUseOccurrences: [sample.runtimeUseOccurrences[0], sample.runtimeUseOccurrences[0]]})
		]));
		final wrongReadUse:Dynamic = Reflect.copy(sample.runtimeUseOccurrences[0]);
		Reflect.setField(wrongReadUse, "exactSymbol", "HxBytes.sub");
		expectThrows("invalid-read-runtime-use", () -> new OcamlBytesReadPlan([copy(sample, {runtimeUseOccurrences: [wrongReadUse]})]));
		final staleReadUse:Dynamic = Reflect.copy(sample.runtimeUseOccurrences[0]);
		Reflect.setField(staleReadUse, "planRevision", "sha256:stale-read-runtime-use");
		expectThrows("invalid-read-runtime-use", () -> new OcamlBytesReadPlan([copy(sample, {runtimeUseOccurrences: [staleReadUse]})]));
		final wrongProfileReadUse:Dynamic = Reflect.copy(sample.runtimeUseOccurrences[0]);
		Reflect.setField(wrongProfileReadUse, "profileEligibility", ["metal"]);
		expectThrows("invalid-read-runtime-use", () -> new OcamlBytesReadPlan([copy(sample, {runtimeUseOccurrences: [wrongProfileReadUse]})]));
		expectThrows("invalid-read-receiver", () -> new OcamlBytesReadPlan([
			reseal(sample, {receiverRepresentationId: "representation:Dynamic:internal-value"})
		]));
		expectThrows("invalid-read-receiver-conversion", () -> new OcamlBytesReadPlan([
			reseal(sample, {receiverConversion: OcamlBytesReadReceiverConversion.RequireNonNullBytes})
		]));
		final nullableSample = Lambda.find(allDecisions,
			decision -> decision.kind == OcamlBytesReadKind.Length
				&& decision.receiverConversion == OcamlBytesReadReceiverConversion.RequireNonNullBytes);
		if (nullableSample == null)
			Context.error("The Bytes read fixture has no nullable receiver decision.", Context.currentPos());
		final reorderedNullableUses = nullableSample.runtimeUseOccurrences.copy();
		reorderedNullableUses.reverse();
		expectThrows("invalid-read-runtime-use", () -> new OcamlBytesReadPlan([copy(nullableSample, {runtimeUseOccurrences: reorderedNullableUses})]));
		expectThrows("invalid-read-receiver-conversion", () -> new OcamlBytesReadPlan([
			reseal(nullableSample, {receiverInputRepresentationId: sample.receiverInputRepresentationId})
		]));
		final nullableBody = requireBody(requireField(cases, "nullableLength"));
		final nullableOccurrence = readOccurrence(nullableBody);
		final missingNullableRepresentations = new OcamlRepresentationRegistry();
		missingNullableRepresentations.beginProgram(PROGRAM_REVISION);
		missingNullableRepresentations.selectExactBytes(OcamlRepresentationDomain.InternalValue);
		expectThrows("missing-decision", () -> new OcamlBytesReadPlan([nullableSample]).requireFor(nullableOccurrence, missingNullableRepresentations));
		expectThrows("null-representation-mismatch", () -> new OcamlBytesReadPlan([
			reseal(nullableSample, {receiverInputRepresentationRevision: "sha256:stale-null-bytes"})
		]).requireFor(nullableOccurrence, representations));
		expectThrows("invalid-read-result", () -> new OcamlBytesReadPlan([reseal(sample, {resultCarrierTypeId: "Obj.t"})]));
		expectThrows("invalid-read-encoding", () -> new OcamlBytesReadPlan([reseal(sample, {encoding: OcamlBytesEncodingKind.UTF8})]));
		expectThrows("invalid-read", () -> OcamlBytesRuntimeRequirementRecorder.recordRead(ledger, copy(sample, {calleeId: sample.calleeId + ":tampered"})));
		expectThrows("stale-read", () -> new OcamlBytesReadPlan([sample]).requirePlanBinding({
			functionId: sample.functionId,
			programRevision: sample.programRevision,
			bodyRevision: sample.bodyRevision + ":changed",
			pipelineRevision: sample.pipelineRevision
		}));

		final lengthBody = requireBody(requireField(cases, "length"));
		final lengthOccurrence = readOccurrence(lengthBody);
		final lengthDecision = sample;
		expectThrows("missing-read", () -> new OcamlBytesReadPlan([]).requireFor(lengthOccurrence, representations));
		final missingRepresentations = new OcamlRepresentationRegistry();
		missingRepresentations.beginProgram(PROGRAM_REVISION);
		expectThrows("missing-decision", () -> new OcamlBytesReadPlan([lengthDecision]).requireFor(lengthOccurrence, missingRepresentations));

		final standaloneRegistry = new OcamlFunctionPlanRegistry();
		standaloneRegistry.beginProgram(PROGRAM_REVISION);
		final standaloneOwner = "field-initializer:static:BytesReadCases::length";
		final firstStandalone = standaloneRegistry.sealStandaloneExpression(standaloneOwner, lengthBody, representations);
		final secondStandalone = standaloneRegistry.sealStandaloneExpression(standaloneOwner, lengthBody, representations);
		standaloneRegistry.requireStandaloneExpressionPlan(lengthBody, firstStandalone, representations);
		if (firstStandalone.binding.functionId != "standalone:" + standaloneOwner
			|| firstStandalone.binding.bodyRevision != secondStandalone.binding.bodyRevision
			|| firstStandalone.bytesReads.revision != secondStandalone.bytesReads.revision
			|| firstStandalone.bytesReads.decisions().length != 1) {
			Context.error("Standalone Bytes read planning did not preserve the exact deterministic expression binding.", Context.currentPos());
		}
		final staleStandalone:OcamlSealedStandaloneExpressionPlan = {
			binding: {
				functionId: firstStandalone.binding.functionId,
				programRevision: firstStandalone.binding.programRevision,
				bodyRevision: firstStandalone.binding.bodyRevision + ":changed",
				pipelineRevision: firstStandalone.binding.pipelineRevision
			},
			controls: firstStandalone.controls,
			calls: firstStandalone.calls,
			containerElements: firstStandalone.containerElements,
			anonymousStructures: firstStandalone.anonymousStructures,
			structuralFields: firstStandalone.structuralFields,
			bytesAccesses: firstStandalone.bytesAccesses,
			bytesMutations: firstStandalone.bytesMutations,
			bytesProducers: firstStandalone.bytesProducers,
			bytesReads: firstStandalone.bytesReads,
			arrayReads: firstStandalone.arrayReads,
			arrayIterators: firstStandalone.arrayIterators,
			dynamicEquality: firstStandalone.dynamicEquality,
			dynamicString: firstStandalone.dynamicString,
			reflectCompare: firstStandalone.reflectCompare,
			reflectRuntimeUses: firstStandalone.reflectRuntimeUses,
			stdIsOfType: firstStandalone.stdIsOfType,
			typeOf: firstStandalone.typeOf,
			intUnary: firstStandalone.intUnary,
			stringFromCharCode: firstStandalone.stringFromCharCode,
			stringEquality: firstStandalone.stringEquality,
			enumIdentity: firstStandalone.enumIdentity,
			mapIdentity: firstStandalone.mapIdentity,
			stringMethods: firstStandalone.stringMethods,
			stringFields: firstStandalone.stringFields,
			staticString: firstStandalone.staticString
		};
		expectThrows("stale-standalone-plan", () -> standaloneRegistry.requireStandaloneExpressionPlan(lengthBody, staleStandalone, representations));

		Sys.println("REFLAXE_OCAML_BYTES_READ_PLAN_FIXTURE:PASS");
		return macro null;
	}

	static function contract(kind:OcamlBytesReadKind, encoding:OcamlBytesEncodingKind, resultKind:OcamlBytesReadResultKind, argumentCount:Int,
			receiverConversion:OcamlBytesReadReceiverConversion = OcamlBytesReadReceiverConversion.Identity):{
		kind:OcamlBytesReadKind,
		encoding:OcamlBytesEncodingKind,
		resultKind:OcamlBytesReadResultKind,
		argumentCount:Int,
		receiverConversion:OcamlBytesReadReceiverConversion
	} {
		return {
			kind: kind,
			encoding: encoding,
			resultKind: resultKind,
			argumentCount: argumentCount,
			receiverConversion: receiverConversion
		};
	}

	static function binding(name:String):OcamlFunctionPlanBinding {
		return {
			functionId: "BytesReadCases." + name,
			programRevision: PROGRAM_REVISION,
			bodyRevision: BODY_REVISION + ":" + name,
			pipelineRevision: PIPELINE_REVISION
		};
	}

	static function caseFields():Map<String, ClassField> {
		return switch (Context.getType("BytesReadCases")) {
			case TInst(classRef, _):
				[for (field in classRef.get().statics.get()) field.name => field];
			case _:
				Context.error("BytesReadCases did not resolve to a class.", Context.currentPos());
		}
	}

	static function requireField(fields:Map<String, ClassField>, name:String):ClassField {
		final field = fields.get(name);
		if (field == null)
			Context.error('Missing typed Bytes read case "$name".', Context.currentPos());
		return field;
	}

	static function requireBody(field:ClassField):TypedExpr {
		final body = field.expr();
		if (body == null)
			Context.error('Bytes read case "${field.name}" has no typed body.', field.pos);
		return body;
	}

	static function readOccurrence(body:TypedExpr):Null<TypedExpr> {
		var found:Null<TypedExpr> = null;
		function visit(expression:TypedExpr):Void {
			if (found != null)
				return;
			if (OcamlBytesReadPlan.admittedKind(expression) != null) {
				found = expression;
				return;
			}
			TypedExprTools.iter(expression, visit);
		}
		visit(body);
		return found;
	}

	static function copy(decision:OcamlBytesReadDecision, changes:Dynamic):OcamlBytesReadDecision {
		final value:Dynamic = {};
		for (field in Reflect.fields(decision))
			Reflect.setField(value, field, Reflect.field(decision, field));
		for (field in Reflect.fields(changes))
			Reflect.setField(value, field, Reflect.field(changes, field));
		return cast value;
	}

	static function reseal(decision:OcamlBytesReadDecision, changes:Dynamic):OcamlBytesReadDecision {
		final value:Dynamic = copy(decision, changes);
		final changed:OcamlBytesReadDecision = cast value;
		final id = OcamlBytesReadContract.idFor(changed);
		Reflect.setField(value, "id", id);
		Reflect.setField(value, "runtimeRequirementIds", OcamlBytesReadContract.runtimeRequirementIdsFor(cast value));
		Reflect.setField(value, "runtimeUseOccurrences", OcamlBytesReadContract.runtimeUseOccurrencesFor(cast value));
		return cast value;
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
}
