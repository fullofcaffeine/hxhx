package reflaxe.ocaml.lowered;

#if (macro || reflaxe_runtime || eval)
import reflaxe.ocaml.util.OcamlSha256 as Sha256;
#if (macro || reflaxe_host)
import haxe.ds.ObjectMap;
import haxe.macro.Type;
import haxe.macro.Type.ClassField;
import haxe.macro.Type.TypedExpr;
import reflaxe.ocaml.util.OcamlTypeTools as TypeTools;
import haxe.macro.TypedExprTools;
import reflaxe.lifecycle.LexicalLocalIdentityPlan;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallKind;
import reflaxe.ocaml.lowered.OcamlIMapInterfacePlan;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapOperation;
import reflaxe.ocaml.lowered.OcamlStandardMapCarrierModel.OcamlStandardMapCarrierContract;
import reflaxe.ocaml.lowered.OcamlStructuralIteratorCallModel.OcamlStructuralIteratorOperation;
#end
import reflaxe.ocaml.lowered.OcamlLoweredOrigin.OcamlLoweredSourceSpan;
import reflaxe.ocaml.lowered.OcamlStructuralIteratorCallModel.OcamlStructuralIteratorCallContract;
import reflaxe.ocaml.lowered.OcamlStructuralIteratorCallModel.OcamlStructuralIteratorCallTarget;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseModel;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseModel.OcamlRuntimeUseDomain;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseModel.OcamlRuntimeUseOccurrence;

/** The caller-visible meaning selected for one field that overlaps a target protocol. */
enum abstract OcamlStructuralFieldOperation(String) from String to String {
	/** Read an ordinary stored field from the portable anonymous-object carrier. */
	final ReadStoredField = "read-stored-field";

	/** Replace an ordinary stored field and return the assigned Haxe value. */
	final WriteStoredField = "write-stored-field";

	/** Capture a genuine structural Iterator method as a `Void -> T` value. */
	final CaptureIteratorMethod = "capture-iterator-method";

	/** Read `key` from a pair produced by the target's standard map iterator. */
	final ProjectTupleKey = "project-tuple-key";

	/** Read `value` from a pair produced by the target's standard map iterator. */
	final ProjectTupleValue = "project-tuple-value";
}

/** How a stored `HxAnon` value becomes the field's typed Haxe result. */
enum abstract OcamlStructuralFieldLoadConversion(String) from String to String {
	final ObjObj = "obj-obj";
	final UnboxBool = "unbox-bool";
	final UnboxEnum = "unbox-enum";
}

/** Exact ordinary enum recovered from universal field storage; null retains its sentinel. */
typedef OcamlStructuralEnumLoadTarget = {
	final semanticTypeId:String;
	final carrierTypeId:String;
	final nullable:Bool;
}

/** How an assigned Haxe value enters the universal `HxAnon` field slot. */
enum abstract OcamlStructuralFieldStoreConversion(String) from String to String {
	final ObjRepr = "obj-repr";
	final BoxBool = "box-bool";
}

/**
	Proof that one anonymous `{key, value}` receiver uses the OCaml tuple carrier.

	Haxe erases the pair's `KeyValueIterator<K,V>` typedef after `next()` returns,
	so the field receiver alone looks like any other anonymous object. These facts
	retain the producer identity, the typed `next()` call, and stable locals that
	connect the pair back to either a standard `IMap.keyValueIterator()` call or
	the target's exact standard-Map pair helper. Syntax may use `fst` or `snd` only
	when this complete chain was sealed from the final typed body.
**/
typedef OcamlKeyValueTupleProjectionTarget = {
	final projection:String;
	final iteratorProducerKind:String;
	final iteratorProducerId:String;
	final iteratorProducerSourceId:String;
	final pairProducerCallId:String;
	final iteratorLocalId:String;
	final pairLocalId:String;
	final iteratorSemanticTypeId:String;
	final pairSemanticTypeId:String;
	final keySemanticTypeId:String;
	final valueSemanticTypeId:String;
	final proofId:String;
	final proofClaim:String;
}

/**
	One immutable decision for a field whose spelling overlaps a target protocol.

	The decision makes the important distinction before OCaml syntax: `q.next`
	can be an ordinary linked-node value, while `iterator.next` can be a captured
	Iterator method. It also distinguishes ordinary stored `key` and `value`
	fields from pair projections produced by the standard map iterator. The
	renderer receives the selected operation and is not allowed to infer any of
	these meanings from the spelling of the field.
**/
typedef OcamlStructuralFieldDecision = {
	final id:String;
	final occurrenceOrdinal:Int;
	final source:OcamlLoweredSourceSpan;
	final operation:OcamlStructuralFieldOperation;
	final fieldName:String;
	final receiverSemanticTypeId:String;
	final receiverCarrierTypeId:String;
	final fieldSemanticTypeId:String;
	final resultSemanticTypeId:String;
	final loadConversion:Null<OcamlStructuralFieldLoadConversion>;
	final enumLoadTarget:Null<OcamlStructuralEnumLoadTarget>;
	final storeConversion:Null<OcamlStructuralFieldStoreConversion>;
	final runtimeModule:String;
	final runtimeOperation:String;
	final runtimeRequirementIds:Array<String>;
	final runtimeUseOccurrences:Array<OcamlRuntimeUseOccurrence>;
	final evaluationSchedule:Array<String>;
	final iteratorTarget:Null<OcamlStructuralIteratorCallTarget>;
	final keyValueTupleTarget:Null<OcamlKeyValueTupleProjectionTarget>;
	final proofId:String;
	final proofClaim:String;
	final functionId:String;
	final programRevision:String;
	final bodyRevision:String;
	final pipelineRevision:String;
}

/** Pure identity and validation rules shared by planning, syntax, and reports. */
class OcamlStructuralFieldContract {
	public static inline final MODEL = "typed-structural-field-overlap-v5";
	public static inline final HAXE_ANON_CAPABILITY = "haxe-structural-field";
	public static inline final HAXE_BOOL_CARRIER_CAPABILITY = "haxe-structural-bool-carrier";
	public static inline final HAXE_ENUM_CARRIER_CAPABILITY = "haxe-structural-enum-carrier";
	public static inline final HAXE_ITERATOR_CAPABILITY = "haxe-iterator";
	public static inline final STORED_PROOF_ID = "structural-stored-field-v1";
	public static inline final ITERATOR_PROOF_ID = "structural-iterator-method-value-v1";
	public static inline final KEY_VALUE_TUPLE_PROOF_ID = "standard-map-key-value-tuple-projection-v3";
	public static inline final TARGET_NATIVE_MAP_PAIR_PRODUCER_PROOF_ID = "target-native-standard-map-pair-producer-v1";

	public static inline final STORED_PROOF_CLAIM = "The final typed FAnon occurrence names an ordinary stored next, hasNext, key, or value field, not a complete structural Iterator method or a pair produced by the standard IMap keyValueIterator path. The portable carrier is one HxAnon object. Reads evaluate the receiver once and recover the stored field value. Writes evaluate the receiver before the assigned value, replace that exact field, and return the assigned Haxe value.";
	public static inline final ITERATOR_PROOF_CLAIM = "The final typed field occurrence captures hasNext or next from a complete structural Iterator value. The target evaluates the receiver once and returns a zero-argument closure over the exact HxIterator operation. Immediate invocation remains owned by the separate structural Iterator call plan.";
	public static inline final KEY_VALUE_TUPLE_PROOF_CLAIM = "The final typed key or value read receives a pair from structural Iterator.next, whose unchanged iterator local receives either a sealed IMap interface keyValueIterator call, the earlier standard-IMap call form, or the exact target-authored NativeHxMapIterator.of_array call around a typed NativeHxMap pair helper. Stable lexical locals, the typed producer identity, and the sealed next-call identity connect the anonymous pair back to that producer before syntax. No field name or anonymous shape authorizes the tuple projection.";

	/** Returns whether this bounded model owns a potentially ambiguous field. */
	public static function ownsFieldName(name:String):Bool {
		return name == "next" || name == "hasNext" || name == "key" || name == "value";
	}

	/** Returns the one runtime requirement selected by a structural field decision. */
	public static function runtimeRequirementId(decisionId:String, operation:OcamlStructuralFieldOperation):String {
		return decisionId + ":runtime:" + (operation == CaptureIteratorMethod ? HAXE_ITERATOR_CAPABILITY : HAXE_ANON_CAPABILITY);
	}

	/** Returns the extra direct-root requirement for a stored Boolean conversion. */
	public static function boolCarrierRuntimeRequirementId(decisionId:String):String {
		return decisionId + ":runtime:" + HAXE_BOOL_CARRIER_CAPABILITY;
	}

	/** The enum recovery helper belongs to this exact stored-field read. */
	public static function enumCarrierRuntimeRequirementId(decisionId:String):String {
		return decisionId + ":runtime:" + HAXE_ENUM_CARRIER_CAPABILITY;
	}

	/** Returns every direct runtime root selected by one structural-field decision. */
	public static function runtimeRequirementIdsFor(decision:OcamlStructuralFieldDecision):Array<String> {
		if (isTupleProjection(decision.operation))
			return [];
		final result = [runtimeRequirementId(decision.id, decision.operation)];
		if (decision.loadConversion == UnboxBool || decision.storeConversion == BoxBool)
			result.push(boolCarrierRuntimeRequirementId(decision.id));
		if (decision.loadConversion == UnboxEnum)
			result.push(enumCarrierRuntimeRequirementId(decision.id));
		return result;
	}

	/**
		Builds the private runtime names that target syntax must consume.

		Order follows traversal of the completed target expression. This lets the
		caller inspect the actual field-owned syntax without entering receiver or
		assigned-value expressions, which can have independent plan owners.
	**/
	public static function runtimeUseOccurrencesFor(decision:OcamlStructuralFieldDecision):Array<OcamlRuntimeUseOccurrence> {
		if (isTupleProjection(decision.operation))
			return [];
		final binding:OcamlFunctionPlanBinding = {
			functionId: decision.functionId,
			programRevision: decision.programRevision,
			bodyRevision: decision.bodyRevision,
			pipelineRevision: decision.pipelineRevision
		};
		final planRevision = OcamlRuntimeUseModel.planRevision(binding);
		final result = new Array<OcamlRuntimeUseOccurrence>();

		function add(requirementId:String, exactSymbol:String, role:String):Void {
			result.push({
				id: decision.id + ":runtime-use:" + role,
				planRevision: planRevision,
				ownerId: decision.id,
				requirementId: requirementId,
				domain: OcamlRuntimeUseDomain.ExpressionIdentifier,
				exactSymbol: exactSymbol,
				role: role,
				order: result.length,
				source: {
					file: decision.source.file,
					min: decision.source.min,
					max: decision.source.max
				},
				profileEligibility: ["metal", "portable"],
				cardinality: 1
			});
		}

		final operationRequirement = runtimeRequirementId(decision.id, decision.operation);
		switch (decision.operation) {
			case ReadStoredField:
				if (decision.loadConversion == UnboxBool)
					add(boolCarrierRuntimeRequirementId(decision.id), "HxRuntime.unbox_bool_or_obj", "unbox-bool");
				if (decision.loadConversion == UnboxEnum)
					add(enumCarrierRuntimeRequirementId(decision.id), "HxEnum.unbox_or_obj", "unbox-enum");
				add(operationRequirement, decision.runtimeModule + "." + decision.runtimeOperation, "read-field");
			case WriteStoredField:
				add(operationRequirement, decision.runtimeModule + "." + decision.runtimeOperation, "write-field");
				if (decision.storeConversion == BoxBool)
					add(boolCarrierRuntimeRequirementId(decision.id), "HxRuntime.box_bool", "box-bool");
			case CaptureIteratorMethod:
				add(operationRequirement, decision.runtimeModule + "." + decision.runtimeOperation, "capture-iterator-method");
			case ProjectTupleKey, ProjectTupleValue:
		}
		return result;
	}

	/** Returns whether the decision uses only an OCaml Stdlib tuple projection. */
	public static function isTupleProjection(operation:OcamlStructuralFieldOperation):Bool {
		return operation == ProjectTupleKey || operation == ProjectTupleValue;
	}

	/** Builds the content identity after every behavior-bearing field is known. */
	public static function decisionId(decision:OcamlStructuralFieldDecision):String {
		return "structural-field:" + Sha256.encode(semanticFingerprint(decision)).substr(0, 24);
	}

	/** Rejects missing, contradictory, or stale plain decision data. */
	public static function require(decision:OcamlStructuralFieldDecision):Void {
		if (decision == null)
			throw "reflaxe.ocaml [ocaml-structural-field:missing]: structural field decision is missing";
		if (!ownsFieldName(decision.fieldName)
			|| decision.occurrenceOrdinal < 0
			|| decision.source.file.length == 0
			|| decision.source.min < 0
			|| decision.source.max < decision.source.min
			|| decision.receiverSemanticTypeId.length == 0
			|| decision.receiverCarrierTypeId.length == 0
			|| decision.fieldSemanticTypeId.length == 0
			|| decision.resultSemanticTypeId.length == 0
			|| decision.functionId.length == 0
			|| decision.programRevision.length == 0
			|| decision.bodyRevision.length == 0
			|| decision.pipelineRevision.length == 0) {
			throw 'reflaxe.ocaml [ocaml-structural-field:invalid]: structural field decision "${decision.id}" has incomplete source, type, or revision facts';
		}

		if (decision.enumLoadTarget != null) {
			final target = decision.enumLoadTarget;
			if (decision.operation != ReadStoredField
				|| decision.loadConversion != UnboxEnum
				|| target.semanticTypeId.length == 0
				|| target.carrierTypeId != "haxe-enum-native-variant-carrier-v1:" + target.semanticTypeId)
				throw 'reflaxe.ocaml [ocaml-structural-field:invalid-enum]: field "${decision.id}" has conflicting enum recovery facts';
		} else if (decision.loadConversion == UnboxEnum) {
			throw 'reflaxe.ocaml [ocaml-structural-field:missing-enum]: field "${decision.id}" has no exact enum recovery target';
		}
		switch (decision.operation) {
			case ReadStoredField:
				requireStored(decision, "get", ["materialize-receiver", "read-field"], true);
			case WriteStoredField:
				requireStored(decision, "set", ["materialize-receiver", "materialize-value", "write-field"], false);
			case CaptureIteratorMethod:
				final target = decision.iteratorTarget;
				if (target == null)
					throw 'reflaxe.ocaml [ocaml-structural-field:invalid-iterator]: Iterator method decision "${decision.id}" has no target';
				OcamlStructuralIteratorCallContract.require(target);
				if (decision.receiverSemanticTypeId != target.receiverSemanticTypeId
					|| decision.receiverCarrierTypeId != OcamlStructuralIteratorCallContract.RECEIVER_CARRIER
					|| decision.fieldName != OcamlStructuralIteratorCallContract.sourceFieldName(target.operation)
					|| decision.resultSemanticTypeId != decision.fieldSemanticTypeId
					|| decision.runtimeModule != target.runtimeModule
					|| decision.runtimeOperation != target.runtimeFunction
					|| target.proofId != OcamlStructuralIteratorCallContract.METHOD_VALUE_PROOF_ID
					|| target.proofClaim != OcamlStructuralIteratorCallContract.METHOD_VALUE_PROOF_CLAIM
					|| decision.loadConversion != null
					|| decision.storeConversion != null
					|| decision.keyValueTupleTarget != null
					|| decision.evaluationSchedule.join(",") != "materialize-receiver,capture-method"
					|| decision.proofId != ITERATOR_PROOF_ID
					|| decision.proofClaim != ITERATOR_PROOF_CLAIM) {
					throw 'reflaxe.ocaml [ocaml-structural-field:invalid-iterator]: Iterator method decision "${decision.id}" disagrees with its target';
				}
			case ProjectTupleKey, ProjectTupleValue:
				requireTupleProjection(decision);
		}
		final expectedRequirements = runtimeRequirementIdsFor(decision);
		if (decision.runtimeRequirementIds.join(",") != expectedRequirements.join(","))
			throw 'reflaxe.ocaml [ocaml-structural-field:invalid-runtime]: structural field decision "${decision.id}" does not own its exact direct-root runtime requirements';
		final expectedUses = runtimeUseOccurrencesFor(decision);
		if (decision.runtimeUseOccurrences.length != expectedUses.length)
			throw 'reflaxe.ocaml [ocaml-structural-field:invalid-runtime-use]: structural field decision "${decision.id}" does not own every target runtime use';
		for (index in 0...expectedUses.length)
			requireRuntimeUse(decision.id, index, decision.runtimeUseOccurrences[index], expectedUses[index]);
		if (decision.id != decisionId(decision))
			throw 'reflaxe.ocaml [ocaml-structural-field:stale]: structural field decision "${decision.id}" does not match its canonical facts';
	}

	static function requireRuntimeUse(ownerId:String, index:Int, actual:OcamlRuntimeUseOccurrence, expected:OcamlRuntimeUseOccurrence):Void {
		if (actual == null
			|| actual.id != expected.id
			|| actual.planRevision != expected.planRevision
			|| actual.ownerId != expected.ownerId
			|| actual.requirementId != expected.requirementId
			|| actual.domain != expected.domain
			|| actual.exactSymbol != expected.exactSymbol
			|| actual.role != expected.role
			|| actual.order != expected.order
			|| actual.source.file != expected.source.file
			|| actual.source.min != expected.source.min
			|| actual.source.max != expected.source.max
			|| actual.profileEligibility.join(",") != expected.profileEligibility.join(",")
			|| actual.cardinality != expected.cardinality) {
			throw 'reflaxe.ocaml [ocaml-structural-field:invalid-runtime-use]: structural field decision "$ownerId" has a stale, missing, reordered, or conflicting runtime use at index $index';
		}
	}

	static function requireStored(decision:OcamlStructuralFieldDecision, operation:String, schedule:Array<String>, read:Bool):Void {
		final boolField = decision.fieldSemanticTypeId == "Bool";
		if (decision.receiverCarrierTypeId != "Obj.t"
			|| decision.resultSemanticTypeId != decision.fieldSemanticTypeId
			|| decision.runtimeModule != "HxAnon"
			|| decision.runtimeOperation != operation
			|| decision.evaluationSchedule.join(",") != schedule.join(",")
			|| decision.iteratorTarget != null
			|| decision.keyValueTupleTarget != null
			|| decision.proofId != STORED_PROOF_ID
			|| decision.proofClaim != STORED_PROOF_CLAIM
			|| (read && decision.storeConversion != null)
			|| (!read && decision.loadConversion != null)
			|| (read && decision.loadConversion != (decision.enumLoadTarget != null ? UnboxEnum : boolField ? UnboxBool : ObjObj))
			|| (!read && decision.storeConversion != (boolField ? BoxBool : ObjRepr))) {
			throw 'reflaxe.ocaml [ocaml-structural-field:invalid-stored]: stored field decision "${decision.id}" disagrees with its HxAnon operation';
		}
	}

	static function requireTupleProjection(decision:OcamlStructuralFieldDecision):Void {
		final target = decision.keyValueTupleTarget;
		if (target == null)
			throw 'reflaxe.ocaml [ocaml-structural-field:missing-key-value-proof]: tuple projection "${decision.id}" has no typed producer chain';
		final expectedProjection = decision.operation == ProjectTupleKey ? "fst" : "snd";
		final expectedField = decision.operation == ProjectTupleKey ? "key" : "value";
		final expectedFieldType = decision.operation == ProjectTupleKey ? target.keySemanticTypeId : target.valueSemanticTypeId;
		if ((target.projection != "fst" && target.projection != "snd")
			|| target.projection != expectedProjection
			|| decision.fieldName != expectedField
			|| decision.receiverSemanticTypeId != target.pairSemanticTypeId
			|| decision.receiverCarrierTypeId != 'tuple<${target.keySemanticTypeId},${target.valueSemanticTypeId}>'
			|| decision.fieldSemanticTypeId != expectedFieldType
			|| decision.resultSemanticTypeId != expectedFieldType
			|| decision.loadConversion != null
			|| decision.storeConversion != null
			|| decision.iteratorTarget != null
			|| decision.runtimeModule != "Stdlib"
			|| decision.runtimeOperation != expectedProjection
			|| decision.evaluationSchedule.join(",") != "materialize-receiver,project-field"
			|| decision.proofId != KEY_VALUE_TUPLE_PROOF_ID
			|| decision.proofClaim != KEY_VALUE_TUPLE_PROOF_CLAIM
			|| target.proofId != KEY_VALUE_TUPLE_PROOF_ID
			|| target.proofClaim != KEY_VALUE_TUPLE_PROOF_CLAIM
			|| !validIteratorProducer(target)
			|| target.pairProducerCallId.length == 0
			|| target.iteratorSemanticTypeId.length == 0
			|| target.pairSemanticTypeId.length == 0
			|| target.keySemanticTypeId.length == 0
			|| target.valueSemanticTypeId.length == 0
			|| !isReusableLocalId(target.iteratorLocalId)
			|| !isReusableLocalId(target.pairLocalId)) {
			throw 'reflaxe.ocaml [ocaml-structural-field:invalid-key-value-proof]: tuple projection "${decision.id}" disagrees with its typed producer chain';
		}
	}

	static function validIteratorProducer(target:OcamlKeyValueTupleProjectionTarget):Bool {
		return switch (target.iteratorProducerKind) {
			case "imap-interface-call": StringTools.startsWith(target.iteratorProducerId,
					"imap-interface-call:") && target.iteratorProducerSourceId == "haxe.Constraints.IMap.keyValueIterator";
			case "standard-imap-call": StringTools.startsWith(target.iteratorProducerId,
					"call:") && target.iteratorProducerSourceId == "haxe.Constraints.IMap.keyValueIterator";
			case "target-native-standard-map-call": final sourceMatchesKey = switch (target.iteratorProducerSourceId) {
					case "haxe.ds.NativeHxMapIterator.of_array(haxe.ds.NativeHxMap.pairs_string)": target.keySemanticTypeId == "String";
					case "haxe.ds.NativeHxMapIterator.of_array(haxe.ds.NativeHxMap.pairs_int)": target.keySemanticTypeId == "Int";
					case "haxe.ds.NativeHxMapIterator.of_array(haxe.ds.NativeHxMap.pairs_object)": target.keySemanticTypeId != "String" && target.keySemanticTypeId != "Int";
					case _: false;
				} target.iteratorProducerId == TARGET_NATIVE_MAP_PAIR_PRODUCER_PROOF_ID && sourceMatchesKey;
			case _:
				false;
		}
	}

	static function isReusableLocalId(localId:String):Bool {
		return ~/^lexical-local-v1:[0-9a-f]{64}$/.match(localId);
	}

	/** Returns a detached copy suitable for reports and sealed-plan storage. */
	public static function copy(decision:OcamlStructuralFieldDecision, ?id:String):OcamlStructuralFieldDecision {
		return {
			id: id ?? decision.id,
			occurrenceOrdinal: decision.occurrenceOrdinal,
			source: {file: decision.source.file, min: decision.source.min, max: decision.source.max},
			operation: decision.operation,
			fieldName: decision.fieldName,
			receiverSemanticTypeId: decision.receiverSemanticTypeId,
			receiverCarrierTypeId: decision.receiverCarrierTypeId,
			fieldSemanticTypeId: decision.fieldSemanticTypeId,
			resultSemanticTypeId: decision.resultSemanticTypeId,
			loadConversion: decision.loadConversion,
			enumLoadTarget: copyEnumLoadTarget(decision.enumLoadTarget),
			storeConversion: decision.storeConversion,
			runtimeModule: decision.runtimeModule,
			runtimeOperation: decision.runtimeOperation,
			runtimeRequirementIds: decision.runtimeRequirementIds.copy(),
			runtimeUseOccurrences: decision.runtimeUseOccurrences.map(use -> {
				id: use.id,
				planRevision: use.planRevision,
				ownerId: use.ownerId,
				requirementId: use.requirementId,
				domain: use.domain,
				exactSymbol: use.exactSymbol,
				role: use.role,
				order: use.order,
				source: {
					file: use.source.file,
					min: use.source.min,
					max: use.source.max
				},
				profileEligibility: use.profileEligibility.copy(),
				cardinality: use.cardinality
			}),
			evaluationSchedule: decision.evaluationSchedule.copy(),
			iteratorTarget: decision.iteratorTarget == null ? null : OcamlStructuralIteratorCallContract.copy(decision.iteratorTarget),
			keyValueTupleTarget: decision.keyValueTupleTarget == null ? null : copyKeyValueTupleTarget(decision.keyValueTupleTarget),
			proofId: decision.proofId,
			proofClaim: decision.proofClaim,
			functionId: decision.functionId,
			programRevision: decision.programRevision,
			bodyRevision: decision.bodyRevision,
			pipelineRevision: decision.pipelineRevision
		};
	}

	/** Detaches the enum proof when a plan or report crosses ownership boundaries. */
	public static function copyEnumLoadTarget(target:Null<OcamlStructuralEnumLoadTarget>):Null<OcamlStructuralEnumLoadTarget> {
		return target == null ? null : {semanticTypeId: target.semanticTypeId, carrierTypeId: target.carrierTypeId, nullable: target.nullable};
	}

	/** Includes both native identity and null storage in stale-plan detection. */
	public static function enumLoadFingerprint(target:Null<OcamlStructuralEnumLoadTarget>):String {
		return target == null ? "" : [target.semanticTypeId, target.carrierTypeId, Std.string(target.nullable)].join("|");
	}

	/** Returns a detached copy of a tuple-projection producer proof. */
	public static function copyKeyValueTupleTarget(target:OcamlKeyValueTupleProjectionTarget):OcamlKeyValueTupleProjectionTarget {
		return {
			projection: target.projection,
			iteratorProducerKind: target.iteratorProducerKind,
			iteratorProducerId: target.iteratorProducerId,
			iteratorProducerSourceId: target.iteratorProducerSourceId,
			pairProducerCallId: target.pairProducerCallId,
			iteratorLocalId: target.iteratorLocalId,
			pairLocalId: target.pairLocalId,
			iteratorSemanticTypeId: target.iteratorSemanticTypeId,
			pairSemanticTypeId: target.pairSemanticTypeId,
			keySemanticTypeId: target.keySemanticTypeId,
			valueSemanticTypeId: target.valueSemanticTypeId,
			proofId: target.proofId,
			proofClaim: target.proofClaim
		};
	}

	/** Canonical text for the typed producer chain behind one tuple projection. */
	public static function keyValueTupleFingerprint(target:OcamlKeyValueTupleProjectionTarget):String {
		return [
			target.projection,
			target.iteratorProducerKind,
			target.iteratorProducerId,
			target.iteratorProducerSourceId,
			target.pairProducerCallId,
			target.iteratorLocalId,
			target.pairLocalId,
			target.iteratorSemanticTypeId,
			target.pairSemanticTypeId,
			target.keySemanticTypeId,
			target.valueSemanticTypeId,
			target.proofId,
			target.proofClaim
		].join("|");
	}

	/** Canonical semantic text used by decision IDs before derived runtime facts exist. */
	static function semanticFingerprint(decision:OcamlStructuralFieldDecision):String {
		return [
			Std.string(decision.occurrenceOrdinal),
			decision.source.file,
			Std.string(decision.source.min),
			Std.string(decision.source.max),
			(decision.operation : String),
			decision.fieldName,
			decision.receiverSemanticTypeId,
			decision.receiverCarrierTypeId,
			decision.fieldSemanticTypeId,
			decision.resultSemanticTypeId,
			decision.loadConversion == null ? "" : (decision.loadConversion : String),
			enumLoadFingerprint(decision.enumLoadTarget),
			decision.storeConversion == null ? "" : (decision.storeConversion : String),
			decision.runtimeModule + "." + decision.runtimeOperation,
			decision.evaluationSchedule.join(","),
			decision.iteratorTarget == null ? "" : OcamlStructuralIteratorCallContract.fingerprint(decision.iteratorTarget),
			decision.keyValueTupleTarget == null ? "" : keyValueTupleFingerprint(decision.keyValueTupleTarget),
			decision.proofId,
			decision.proofClaim,
			decision.functionId,
			decision.programRevision,
			decision.bodyRevision,
			decision.pipelineRevision
		].join("|");
	}

	/** Canonical text used by complete-plan revisions after runtime uses are sealed. */
	public static function fingerprint(decision:OcamlStructuralFieldDecision):String {
		final runtimeUses = decision.runtimeUseOccurrences.map(use -> [
			use.id,
			use.planRevision,
			use.ownerId,
			use.requirementId,
			(use.domain : String),
			use.exactSymbol,
			use.role,
			Std.string(use.order),
			use.source.file,
			Std.string(use.source.min),
			Std.string(use.source.max),
			use.profileEligibility.join(","),
			Std.string(use.cardinality)
		].join("|")).join("\u001e");
		return [
			semanticFingerprint(decision),
			decision.runtimeRequirementIds.join(","),
			runtimeUses
		].join("|");
	}
}

#if (macro || reflaxe_host)
/** How an escaping `next()` call on a raw Map tuple iterator materializes its pair. */
enum OcamlTuplePairMaterializationMode {
	/** Iterator also feeds tuple projections, so OCaml unifies the concrete tuple type. */
	PolymorphicPair;

	/** Iterator feeds no tuple projections; annotate `(Obj.t * Obj.t)` to avoid weak type vars. */
	ConcreteObjPair;
}

private enum OcamlLocalReadRole {
	IteratorCallReceiver(callExpr:TypedExpr, operation:OcamlStructuralIteratorOperation);
	RelayToLocal(targetLocalId:Int);
	PairFieldRead;
	PairFieldWrite;
	Other;
}

private typedef OcamlTupleIteratorCandidate = {
	final proof:OcamlTupleIteratorLocalProof;
	final producerExpression:TypedExpr;
}

private typedef OcamlTuplePairFlowAnalysis = {
	final pairs:Map<Int, OcamlTuplePairLocalProof>;
	final rawTupleIterators:ObjectMap<TypedExpr, Bool>;
	final materializedNextCalls:ObjectMap<TypedExpr, OcamlTuplePairMaterializationMode>;
}

private typedef OcamlStructuralFieldOccurrence = {
	final expression:TypedExpr;
	final decisionId:String;
}

private typedef OcamlTupleIteratorLocalProof = {
	final producerKind:String;
	final producerId:String;
	final producerSourceId:String;
	final iteratorLocalId:String;
	final iteratorSemanticTypeId:String;
	final keySemanticTypeId:String;
	final valueSemanticTypeId:String;
}

private typedef OcamlTuplePairLocalProof = {
	final iterator:OcamlTupleIteratorLocalProof;
	final pairProducerCallId:String;
	final pairLocalId:String;
	final pairSemanticTypeId:String;
}

private typedef OcamlLocalInitializer = {
	final hostLocalId:Int;
	final semanticTypeId:String;
	final resolvedSemanticTypeId:String;
	final expression:TypedExpr;
}

/** Request-local lookup from final typed occurrences to immutable field decisions. */
class OcamlStructuralFieldPlan {
	final decisionsById:Map<String, OcamlStructuralFieldDecision> = [];
	final decisionIdByExpression:ObjectMap<TypedExpr, String> = new ObjectMap();
	final rawTupleIterators:ObjectMap<TypedExpr, Bool>;
	final materializedNextCalls:ObjectMap<TypedExpr, OcamlTuplePairMaterializationMode>;
	final ordered:Array<OcamlStructuralFieldDecision>;

	public final revision:String;

	public function new(decisions:Array<OcamlStructuralFieldDecision>, ?occurrences:Array<OcamlStructuralFieldOccurrence>,
			?rawTupleIterators:ObjectMap<TypedExpr, Bool>, ?materializedNextCalls:ObjectMap<TypedExpr, OcamlTuplePairMaterializationMode>) {
		this.rawTupleIterators = rawTupleIterators ?? new ObjectMap();
		this.materializedNextCalls = materializedNextCalls ?? new ObjectMap();
		ordered = decisions.map(decision -> OcamlStructuralFieldContract.copy(decision));
		ordered.sort((left, right) -> Reflect.compare(left.id, right.id));
		for (decision in ordered) {
			OcamlStructuralFieldContract.require(decision);
			if (decisionsById.exists(decision.id))
				throw 'reflaxe.ocaml [ocaml-structural-field:duplicate]: decision "${decision.id}" appears more than once';
			decisionsById.set(decision.id, OcamlStructuralFieldContract.copy(decision));
		}
		final seen:Map<String, Bool> = [];
		for (occurrence in occurrences ?? []) {
			if (decisionIdByExpression.exists(occurrence.expression)
				|| seen.exists(occurrence.decisionId)
				|| !decisionsById.exists(occurrence.decisionId))
				throw 'reflaxe.ocaml [ocaml-structural-field:occurrence]: structural field occurrence has a duplicate or missing decision "${occurrence.decisionId}"';
			decisionIdByExpression.set(occurrence.expression, occurrence.decisionId);
			seen.set(occurrence.decisionId, true);
		}
		if (occurrences != null)
			for (decision in ordered)
				if (!seen.exists(decision.id))
					throw 'reflaxe.ocaml [ocaml-structural-field:occurrence]: decision "${decision.id}" has no exact typed occurrence';
		revision = "sha256:" + Sha256.encode(ordered.map(OcamlStructuralFieldContract.fingerprint).join("\n"));
	}

	/** Returns and rechecks the decision for one exact final typed expression. */
	public function decisionFor(expression:TypedExpr):Null<OcamlStructuralFieldDecision> {
		final id = decisionIdByExpression.get(expression);
		if (id == null)
			return null;
		final decision = decisionsById.get(id);
		if (decision == null)
			throw 'reflaxe.ocaml [ocaml-structural-field:stale]: decision "$id" is missing from its sealed plan';
		final mismatch = OcamlStructuralFieldPlanner.mismatchReason(decision, expression);
		if (mismatch != null)
			throw 'reflaxe.ocaml [ocaml-structural-field:stale]: decision "$id" no longer matches its final typed occurrence at ${decision.source.file}:${decision.source.min}-${decision.source.max}: $mismatch';
		return OcamlStructuralFieldContract.copy(decision);
	}

	/** Revalidates every decision against the function revision that owns it. */
	public function requirePlanBinding(binding:OcamlFunctionPlanBinding):Void {
		for (decision in ordered)
			if (decision.functionId != binding.functionId
				|| decision.programRevision != binding.programRevision
				|| decision.bodyRevision != binding.bodyRevision
				|| decision.pipelineRevision != binding.pipelineRevision) {
				throw 'reflaxe.ocaml [ocaml-structural-field:stale]: decision "${decision.id}" does not belong to ${binding.functionId}/${binding.bodyRevision}/${binding.pipelineRevision}';
			}
	}

	/** Returns report-safe copies in stable identity order. */
	public function decisions():Array<OcamlStructuralFieldDecision> {
		return ordered.map(decision -> OcamlStructuralFieldContract.copy(decision));
	}

	/** Reports whether one Map pair-iterator producer stays on its raw OCaml tuple carrier. */
	public function keepsRawTupleIterator(expression:TypedExpr):Bool {
		return rawTupleIterators.exists(expression);
	}

	/** Returns how a `next()` call on a raw Map tuple iterator must materialize an `HxAnon` entry. */
	public function tuplePairMaterializationFor(expression:TypedExpr):Null<OcamlTuplePairMaterializationMode> {
		return materializedNextCalls.get(expression);
	}
}

/** Selects overlapping structural fields from one exact final typed body. */
class OcamlStructuralFieldPlanner {
	final binding:OcamlFunctionPlanBinding;
	final calls:OcamlCallPlan;
	final iMapInterfaces:OcamlIMapInterfacePlan;
	final anonymousStructures:OcamlAnonymousStructurePlan;
	final representations:OcamlRepresentationRegistry;
	final localIdentities:LexicalLocalIdentityPlan;
	var tuplePairsByHostLocalId:Map<Int, OcamlTuplePairLocalProof> = [];
	var ordinal = 0;

	public function new(binding:OcamlFunctionPlanBinding, calls:OcamlCallPlan, iMapInterfaces:OcamlIMapInterfacePlan,
			anonymousStructures:OcamlAnonymousStructurePlan, representations:OcamlRepresentationRegistry, localIdentities:LexicalLocalIdentityPlan) {
		this.binding = binding;
		this.calls = calls;
		this.iMapInterfaces = iMapInterfaces;
		this.anonymousStructures = anonymousStructures;
		this.representations = representations;
		this.localIdentities = localIdentities;
	}

	/**
		Plans stored fields, Iterator method values, and proven Map-pair fields.

		A Map pair stays on the OCaml tuple fast path only when its iterator and
		pair locals stay non-escaping within the function body. Any escaping
		iterator or pair local materializes as a genuine `HxAnon` `{key, value}`
		record before leaving its tuple-proven scope.
	**/
	public function plan(root:TypedExpr):OcamlStructuralFieldPlan {
		final flow = analyzeTuplePairFlow(root);
		tuplePairsByHostLocalId = flow.pairs;
		final decisions:Array<OcamlStructuralFieldDecision> = [];
		final occurrences:Array<OcamlStructuralFieldOccurrence> = [];

		function record(expression:TypedExpr, decision:Null<OcamlStructuralFieldDecision>):Void {
			if (decision == null)
				return;
			if (anonymousStructures.operationFor(expression, representations) != null)
				return;
			decisions.push(decision);
			occurrences.push({expression: expression, decisionId: decision.id});
		}

		function visit(expression:TypedExpr):Void {
			final currentOrdinal = ordinal++;
			switch (expression.expr) {
				case TCall({expr: TField(receiver, _)}, arguments):
					final call = calls.decisionFor(expression);
					if (call != null && call.kind == OcamlCallKind.StructuralIteratorMethod) {
						visit(receiver);
						for (argument in arguments)
							visit(argument);
					} else {
						TypedExprTools.iter(expression, visit);
					}
				case TUnop(OpIncrement | OpDecrement, _, operand = {expr: TField(receiver, FAnon(fieldRef))}):
					if (isStoredIntUpdate(receiver, fieldRef.get(), operand.t))
						record(expression, selectWrite(expression, receiver, fieldRef.get(), currentOrdinal));
					visit(operand);
				case TBinop(OpAssign, {expr: TField(receiver, FAnon(fieldRef))}, value):
					record(expression, selectWrite(expression, receiver, fieldRef.get(), currentOrdinal));
					visit(receiver);
					visit(value);
				case TField(receiver, FAnon(fieldRef)):
					record(expression, selectRead(expression, receiver, fieldRef.get(), currentOrdinal, true));
					visit(receiver);
				case TField(receiver, FClosure(null, fieldRef)):
					record(expression, selectRead(expression, receiver, fieldRef.get(), currentOrdinal, false));
					visit(receiver);
				case _:
					TypedExprTools.iter(expression, visit);
			}
		}

		visit(root);
		return new OcamlStructuralFieldPlan(decisions, occurrences, flow.rawTupleIterators, flow.materializedNextCalls);
	}

	/** Tuples and Iterator records cannot be updated through anonymous table storage. */
	public static function isStoredIntUpdate(receiver:TypedExpr, field:ClassField, type:Type):Bool {
		return field.kind.match(FVar(AccNormal, AccNormal))
			&& !field.isFinal
			&& OcamlRepresentationRegistry.isExactInt(type)
			&& OcamlRepresentationRegistry.isExactInt(field.type)
			&& TypeTools.follow(receiver.t).match(TAnonymous(_))
			&& OcamlDynamicEqualityPlan.OcamlDynamicCarrierModel.anonymousUsesHxAnon(receiver.t);
	}

	/** Returns whether syntax must demand a decision for this expression. */
	public static function isCandidate(expression:TypedExpr):Bool {
		return switch (expression.expr) {
			case TField(_, FAnon(fieldRef)):
				OcamlStructuralFieldContract.ownsFieldName(fieldRef.get().name);
			case TField(receiver, FClosure(null, fieldRef)):
				OcamlStructuralIteratorCallContract.selectMethodValue(receiver, fieldRef.get()) != null;
			case TBinop(OpAssign, {expr: TField(_, FAnon(fieldRef))}, _) | TUnop(OpIncrement | OpDecrement, _, {expr: TField(_, FAnon(fieldRef))}):
				OcamlStructuralFieldContract.ownsFieldName(fieldRef.get().name);
			case _:
				false;
		}
	}

	/** Rechecks plain decision facts against their request-local typed occurrence. */
	public static function matches(decision:OcamlStructuralFieldDecision, expression:TypedExpr):Bool {
		return mismatchReason(decision, expression) == null;
	}

	/**
		Explains why a previously typed field decision can no longer be consumed.

		A non-null result means some behavior-bearing typed fact changed between
		planning and code generation. Naming the exact fact keeps this fail-closed
		check useful: a maintainer sees whether the source occurrence, receiver,
		field type, result type, or Iterator classification drifted instead of
		being tempted to remove the check merely to let generation continue.
	**/
	public static function mismatchReason(decision:OcamlStructuralFieldDecision, expression:TypedExpr):Null<String> {
		final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
		if (source.file != decision.source.file || source.min != decision.source.min || source.max != decision.source.max)
			return 'source expected=${decision.source.file}:${decision.source.min}-${decision.source.max} actual=${source.file}:${source.min}-${source.max}';
		return switch (expression.expr) {
			case TField(receiver, FAnon(fieldRef)):
				readMismatch(decision, receiver, fieldRef.get(), expression.t, true);
			case TField(receiver, FClosure(null, fieldRef)):
				readMismatch(decision, receiver, fieldRef.get(), expression.t, false);
			case TUnop(OpIncrement | OpDecrement, _, operand = {expr: TField(receiver, FAnon(fieldRef))})
				if (isStoredIntUpdate(receiver, fieldRef.get(), operand.t)):
				writeMismatch(decision, receiver, fieldRef.get(), expression.t);
			case TBinop(OpAssign, {expr: TField(receiver, FAnon(fieldRef))}, _):
				writeMismatch(decision, receiver, fieldRef.get(), expression.t);
			case _:
				"expression shape is no longer an owned structural field read, method capture, or write";
		}
	}

	function selectRead(expression:TypedExpr, receiver:TypedExpr, field:ClassField, occurrenceOrdinal:Int,
			storedFieldAllowed:Bool):Null<OcamlStructuralFieldDecision> {
		if (!OcamlStructuralFieldContract.ownsFieldName(field.name))
			return null;
		final iteratorTarget = OcamlStructuralIteratorCallContract.selectMethodValue(receiver, field);
		if (iteratorTarget == null && !storedFieldAllowed)
			return null;
		final fieldSemanticTypeId = TypeTools.toString(field.type);
		final tupleTarget = iteratorTarget == null ? tupleProjectionTarget(receiver, field.name) : null;
		final operation = iteratorTarget != null ? CaptureIteratorMethod : tupleTarget == null ? ReadStoredField : field.name == "key" ? ProjectTupleKey : ProjectTupleValue;
		final decision = baseDecision(expression, receiver, field, occurrenceOrdinal, operation, fieldSemanticTypeId);
		if (tupleTarget != null) {
			decision.receiverCarrierTypeId = 'tuple<${tupleTarget.keySemanticTypeId},${tupleTarget.valueSemanticTypeId}>';
			decision.runtimeModule = "Stdlib";
			decision.runtimeOperation = tupleTarget.projection;
			decision.evaluationSchedule = ["materialize-receiver", "project-field"];
			decision.keyValueTupleTarget = tupleTarget;
			decision.proofId = OcamlStructuralFieldContract.KEY_VALUE_TUPLE_PROOF_ID;
			decision.proofClaim = OcamlStructuralFieldContract.KEY_VALUE_TUPLE_PROOF_CLAIM;
		} else if (iteratorTarget == null) {
			decision.receiverCarrierTypeId = "Obj.t";
			decision.enumLoadTarget = enumLoadTarget(field.type);
			decision.loadConversion = decision.enumLoadTarget != null ? UnboxEnum : fieldSemanticTypeId == "Bool" ? UnboxBool : ObjObj;
			decision.runtimeModule = "HxAnon";
			decision.runtimeOperation = "get";
			decision.evaluationSchedule = ["materialize-receiver", "read-field"];
			decision.proofId = OcamlStructuralFieldContract.STORED_PROOF_ID;
			decision.proofClaim = OcamlStructuralFieldContract.STORED_PROOF_CLAIM;
		} else {
			decision.receiverCarrierTypeId = iteratorTarget.receiverCarrierTypeId;
			decision.runtimeModule = iteratorTarget.runtimeModule;
			decision.runtimeOperation = iteratorTarget.runtimeFunction;
			decision.evaluationSchedule = ["materialize-receiver", "capture-method"];
			decision.iteratorTarget = iteratorTarget;
			decision.proofId = OcamlStructuralFieldContract.ITERATOR_PROOF_ID;
			decision.proofClaim = OcamlStructuralFieldContract.ITERATOR_PROOF_CLAIM;
		}
		return finalize(decision);
	}

	function selectWrite(expression:TypedExpr, receiver:TypedExpr, field:ClassField, occurrenceOrdinal:Int):Null<OcamlStructuralFieldDecision> {
		if (!OcamlStructuralFieldContract.ownsFieldName(field.name))
			return null;
		if (tupleProjectionTarget(receiver, field.name) != null)
			throw 'reflaxe.ocaml [ocaml-structural-field:unsupported-tuple-write]: the ${field.name} field belongs to an immutable pair produced by Map.keyValueIterator(); assign to an ordinary object field or construct a new pair instead';
		final fieldSemanticTypeId = TypeTools.toString(field.type);
		final decision = baseDecision(expression, receiver, field, occurrenceOrdinal, WriteStoredField, fieldSemanticTypeId);
		decision.receiverCarrierTypeId = "Obj.t";
		decision.storeConversion = fieldSemanticTypeId == "Bool" ? BoxBool : ObjRepr;
		decision.runtimeModule = "HxAnon";
		decision.runtimeOperation = "set";
		decision.evaluationSchedule = ["materialize-receiver", "materialize-value", "write-field"];
		decision.proofId = OcamlStructuralFieldContract.STORED_PROOF_ID;
		decision.proofClaim = OcamlStructuralFieldContract.STORED_PROOF_CLAIM;
		return finalize(decision);
	}

	function baseDecision(expression:TypedExpr, receiver:TypedExpr, field:ClassField, occurrenceOrdinal:Int, operation:OcamlStructuralFieldOperation,
			resultSemanticTypeId:String):Dynamic {
		return {
			id: "",
			occurrenceOrdinal: occurrenceOrdinal,
			source: OcamlLoweredOrigin.sourceSpan(expression.pos),
			operation: operation,
			fieldName: field.name,
			receiverSemanticTypeId: TypeTools.toString(receiver.t),
			receiverCarrierTypeId: "",
			fieldSemanticTypeId: TypeTools.toString(field.type),
			resultSemanticTypeId: resultSemanticTypeId,
			loadConversion: null,
			enumLoadTarget: null,
			storeConversion: null,
			runtimeModule: "",
			runtimeOperation: "",
			runtimeRequirementIds: [],
			runtimeUseOccurrences: [],
			evaluationSchedule: [],
			iteratorTarget: null,
			keyValueTupleTarget: null,
			proofId: "",
			proofClaim: "",
			functionId: binding.functionId,
			programRevision: binding.programRevision,
			bodyRevision: binding.bodyRevision,
			pipelineRevision: binding.pipelineRevision
		};
	}

	function finalize(raw:Dynamic):OcamlStructuralFieldDecision {
		final provisional:OcamlStructuralFieldDecision = cast raw;
		final id = OcamlStructuralFieldContract.decisionId(provisional);
		Reflect.setField(raw, "id", id);
		final identified:OcamlStructuralFieldDecision = cast raw;
		Reflect.setField(raw, "runtimeRequirementIds", OcamlStructuralFieldContract.runtimeRequirementIdsFor(identified));
		Reflect.setField(raw, "runtimeUseOccurrences", OcamlStructuralFieldContract.runtimeUseOccurrencesFor(identified));
		final decision:OcamlStructuralFieldDecision = cast raw;
		OcamlStructuralFieldContract.require(decision);
		return decision;
	}

	/**
		Finds pair locals whose tuple representation is proven by existing calls
		and tracks which Map pair iterators and `next()` calls must materialize
		into `HxAnon` records because the iterator or pair escapes.

		A tuple-yielding iterator producer stays raw only when:
		- it is consumed exclusively through direct `hasNext()`/`next()` calls on
		  a single-write non-escaping local (optionally via a single-write relay
		  local proven by `OcamlSingleWriteSource`), or
		- it is the direct receiver of `.hasNext()` (no pair escapes).

		A pair local stays a tuple only when it is never reassigned and every read
		of the local is an admitted `.key`/`.value` structural field read or write.
		Every other `next()` call on a raw tuple iterator materializes its pair
		into `HxAnon` at the call site.
	**/
	function analyzeTuplePairFlow(root:TypedExpr):OcamlTuplePairFlowAnalysis {
		final initializers:Array<OcamlLocalInitializer> = [];
		final writes:Map<Int, Int> = [];
		final reads:Map<Int, Array<OcamlLocalReadRole>> = [];
		final producerWriteTarget:ObjectMap<TypedExpr, Int> = new ObjectMap();
		final directHasNextProducers:ObjectMap<TypedExpr, Bool> = new ObjectMap();
		final localSources = OcamlSingleWriteSource.localInitializerSources(root);

		function addWrite(localId:Int, count:Int):Void {
			final current = writes.get(localId);
			writes.set(localId, (current == null ? 0 : current) + count);
		}

		function addRead(localId:Int, role:OcamlLocalReadRole):Void {
			var list = reads.get(localId);
			if (list == null) {
				list = [];
				reads.set(localId, list);
			}
			list.push(role);
		}

		function isTupleIteratorProducerExpr(expression:TypedExpr):Bool {
			final interfaceCall = iMapInterfaces.callFor(expression);
			if (interfaceCall != null && interfaceCall.operation == OcamlStandardIMapOperation.Pairs)
				return true;
			final call = calls.decisionFor(expression);
			if (call != null
				&& call.kind == OcamlCallKind.StandardIMapMethod
				&& call.standardIMapTarget != null
				&& call.standardIMapTarget.operation == OcamlStandardIMapOperation.Pairs)
				return true;
			return OcamlStandardMapCarrierContract.pairProducerForExpression(expression) != null;
		}

		function visit(expression:TypedExpr, statementPosition:Bool):Void {
			switch (expression.expr) {
				case TBlock(statements):
					for (index in 0...statements.length) {
						final isStatement = statementPosition || index < statements.length - 1;
						visit(statements[index], isStatement);
					}
				case TFunction(tfunc):
					visit(tfunc.expr, true);
				case TVar(local, initializer):
					if (initializer != null) {
						addWrite(local.id, 1);
						initializers.push({
							hostLocalId: local.id,
							semanticTypeId: TypeTools.toString(local.t),
							resolvedSemanticTypeId: resolvedSemanticTypeId(local.t),
							expression: initializer
						});
						final innerInit = transparentExpression(initializer);
						if (localSources.exists(initializer)) {
							switch (innerInit.expr) {
								case TLocal(sourceLocal):
									addRead(sourceLocal.id, RelayToLocal(local.id));
								case _:
									visit(initializer, false);
							}
						} else {
							if (isTupleIteratorProducerExpr(innerInit))
								producerWriteTarget.set(innerInit, local.id);
							visit(initializer, false);
						}
					}
				case TBinop(OpAssign, lhs, value):
					final innerLhs = transparentExpression(lhs);
					switch (innerLhs.expr) {
						case TLocal(local):
							addWrite(local.id, 1);
							final innerValue = transparentExpression(value);
							if (statementPosition && isTupleIteratorProducerExpr(innerValue))
								producerWriteTarget.set(innerValue, local.id);
							visit(value, false);
						case TField(receiver, FAnon(fieldRef)) if (fieldRef.get().name == "key" || fieldRef.get().name == "value"):
							final receiverLocal = localExpressionVar(receiver);
							if (receiverLocal != null
								&& TypeTools.toString(receiver.t) == TypeTools.toString(receiverLocal.t)
								&& anonymousStructures.operationFor(expression, representations) == null) {
								addRead(receiverLocal.id, PairFieldWrite);
							} else {
								visit(receiver, false);
							}
							visit(value, false);
						case _:
							visit(lhs, false);
							visit(value, false);
					}
				case TBinop(OpAssignOp(_), lhs, value):
					switch (transparentExpression(lhs).expr) {
						case TLocal(local):
							addWrite(local.id, 2);
						case TField(receiver, FAnon(_)):
							visit(receiver, false);
						case _:
							visit(lhs, false);
					}
					visit(value, false);
				case TUnop(OpIncrement | OpDecrement, _, operand):
					switch (transparentExpression(operand).expr) {
						case TLocal(local):
							addWrite(local.id, 2);
						case TField(receiver, FAnon(_)):
							visit(receiver, false);
						case _:
							visit(operand, false);
					}
				case TCall({expr: TField(receiver, FAnon(_))}, []):
					final call = calls.decisionFor(expression);
					final target = call == null ? null : call.structuralIteratorTarget;
					if (call != null && call.kind == OcamlCallKind.StructuralIteratorMethod && target != null) {
						final receiverLocal = localExpressionVar(receiver);
						if (receiverLocal != null && target.receiverSemanticTypeId == TypeTools.toString(receiverLocal.t)) {
							addRead(receiverLocal.id, IteratorCallReceiver(expression, target.operation));
							return;
						}
						final innerReceiver = transparentExpression(receiver);
						if (target.operation == OcamlStructuralIteratorOperation.HasNext && isTupleIteratorProducerExpr(innerReceiver)) {
							directHasNextProducers.set(innerReceiver, true);
							visit(innerReceiver, false);
							return;
						}
					}
					visit(receiver, false);
				case TField(receiver, FAnon(fieldRef)) if (fieldRef.get().name == "key" || fieldRef.get().name == "value"):
					final field = fieldRef.get();
					final receiverLocal = localExpressionVar(receiver);
					if (receiverLocal != null
						&& TypeTools.toString(receiver.t) == TypeTools.toString(receiverLocal.t)
						&& OcamlStructuralIteratorCallContract.selectMethodValue(receiver, field) == null
						&& anonymousStructures.operationFor(expression, representations) == null) {
						addRead(receiverLocal.id, PairFieldRead);
					} else {
						visit(receiver, false);
					}
				case TLocal(local):
					addRead(local.id, Other);
				case TWhile(condition, body, _):
					visit(condition, false);
					visit(body, true);
				case TIf(condition, thenBranch, elseBranch):
					visit(condition, false);
					visit(thenBranch, statementPosition);
					if (elseBranch != null)
						visit(elseBranch, statementPosition);
				case _:
					TypedExprTools.iter(expression, child -> visit(child, false));
			}
		}

		visit(root, true);

		function localReads(localId:Int):Array<OcamlLocalReadRole> {
			final list = reads.get(localId);
			return list == null ? [] : list;
		}

		function hasOnlyIteratorCallReads(localId:Int):Bool {
			for (role in localReads(localId)) {
				switch (role) {
					case IteratorCallReceiver(_, _):
					case _:
						return false;
				}
			}
			return true;
		}

		function hasOnlyPairFieldReads(localId:Int):Bool {
			for (role in localReads(localId)) {
				switch (role) {
					case PairFieldRead | PairFieldWrite:
					case _:
						return false;
				}
			}
			return true;
		}

		final candidateIterators:Map<Int, OcamlTupleIteratorCandidate> = [];
		for (initializer in initializers) {
			if (writes.get(initializer.hostLocalId) != 1 || !hasOnlyIteratorCallReads(initializer.hostLocalId))
				continue;
			final expression = transparentExpression(provenLocalSource(localSources, initializer.expression));
			final interfaceCall = iMapInterfaces.callFor(expression);
			final call = calls.decisionFor(expression);
			final target = call == null ? null : call.standardIMapTarget;
			var proof:Null<OcamlTupleIteratorLocalProof> = null;
			if (interfaceCall != null
				&& interfaceCall.operation == OcamlStandardIMapOperation.Pairs
				&& interfaceCall.resultSemanticTypeId == initializer.semanticTypeId) {
				proof = {
					producerKind: "imap-interface-call",
					producerId: interfaceCall.id,
					producerSourceId: "haxe.Constraints.IMap.keyValueIterator",
					iteratorLocalId: localIdentities.requireHostId(initializer.hostLocalId).id,
					iteratorSemanticTypeId: interfaceCall.resultSemanticTypeId,
					keySemanticTypeId: interfaceCall.keySemanticTypeId,
					valueSemanticTypeId: interfaceCall.valueSemanticTypeId
				};
			} else if (call != null
				&& call.kind == OcamlCallKind.StandardIMapMethod
				&& target != null
				&& target.operation == OcamlStandardIMapOperation.Pairs
				&& target.resultSemanticTypeId == initializer.semanticTypeId) {
				proof = {
					producerKind: "standard-imap-call",
					producerId: call.id,
					producerSourceId: "haxe.Constraints.IMap.keyValueIterator",
					iteratorLocalId: localIdentities.requireHostId(initializer.hostLocalId).id,
					iteratorSemanticTypeId: target.resultSemanticTypeId,
					keySemanticTypeId: target.keySemanticTypeId,
					valueSemanticTypeId: target.valueSemanticTypeId
				};
			} else {
				final targetNative = OcamlStandardMapCarrierContract.pairProducerForExpression(expression);
				if (targetNative != null && initializer.resolvedSemanticTypeId == resolvedSemanticTypeId(expression.t))
					proof = {
						producerKind: "target-native-standard-map-call",
						producerId: targetNative.proofId,
						producerSourceId: targetNative.sourceDeclarationId,
						iteratorLocalId: localIdentities.requireHostId(initializer.hostLocalId).id,
						iteratorSemanticTypeId: initializer.semanticTypeId,
						keySemanticTypeId: targetNative.keySemanticTypeId,
						valueSemanticTypeId: targetNative.valueSemanticTypeId
					};
			}
			if (proof == null)
				continue;
			candidateIterators.set(initializer.hostLocalId, {proof: proof, producerExpression: expression});
		}

		final rawTupleIterators:ObjectMap<TypedExpr, Bool> = new ObjectMap();
		for (producer in directHasNextProducers.keys())
			rawTupleIterators.set(producer, true);

		function isValidRelayLocal(relayId:Int):Bool {
			if (writes.get(relayId) != 1)
				return false;
			for (role in localReads(relayId)) {
				switch (role) {
					case IteratorCallReceiver(_, _):
						if (!candidateIterators.exists(relayId))
							return false;
					case RelayToLocal(targetLocalId):
						if (!candidateIterators.exists(targetLocalId))
							return false;
					case _:
						return false;
				}
			}
			return true;
		}

		// Verify that every relay local backing a candidate iterator also stays non-escaping.
		final iterators:Map<Int, OcamlTupleIteratorLocalProof> = [];
		final iteratorProducers:Map<Int, TypedExpr> = [];
		for (localId => candidate in candidateIterators) {
			final writeTarget = producerWriteTarget.get(candidate.producerExpression);
			if (writeTarget == null)
				continue;
			if (writeTarget == localId || isValidRelayLocal(writeTarget)) {
				iterators.set(localId, candidate.proof);
				iteratorProducers.set(localId, candidate.producerExpression);
				rawTupleIterators.set(candidate.producerExpression, true);
			}
		}

		final pairs:Map<Int, OcamlTuplePairLocalProof> = [];
		final nonEscapingNextCalls:ObjectMap<TypedExpr, Bool> = new ObjectMap();
		final producersWithTuplePairUse:ObjectMap<TypedExpr, Bool> = new ObjectMap();
		for (initializer in initializers) {
			if (writes.get(initializer.hostLocalId) != 1 || !hasOnlyPairFieldReads(initializer.hostLocalId))
				continue;
			final expression = transparentExpression(initializer.expression);
			final call = calls.decisionFor(expression);
			final target = call == null ? null : call.structuralIteratorTarget;
			if (call == null
				|| call.kind != OcamlCallKind.StructuralIteratorMethod
				|| target == null
				|| target.operation != OcamlStructuralIteratorOperation.Next
				|| target.resultSemanticTypeId != initializer.semanticTypeId)
				continue;
			final receiverHostId = structuralCallReceiverLocalId(expression);
			final iterator = receiverHostId == null ? null : iterators.get(receiverHostId);
			if (iterator == null || target.receiverSemanticTypeId != iterator.iteratorSemanticTypeId)
				continue;
			pairs.set(initializer.hostLocalId, {
				iterator: iterator,
				pairProducerCallId: call.id,
				pairLocalId: localIdentities.requireHostId(initializer.hostLocalId).id,
				pairSemanticTypeId: initializer.semanticTypeId
			});
			nonEscapingNextCalls.set(expression, true);
			final producer = receiverHostId == null ? null : iteratorProducers.get(receiverHostId);
			if (producer != null)
				producersWithTuplePairUse.set(producer, true);
		}

		final materializedNextCalls:ObjectMap<TypedExpr, OcamlTuplePairMaterializationMode> = new ObjectMap();
		for (iteratorLocalId in iterators.keys()) {
			final producer = iteratorProducers.get(iteratorLocalId);
			final mode = (producer != null && producersWithTuplePairUse.exists(producer)) ? PolymorphicPair : ConcreteObjPair;
			for (role in localReads(iteratorLocalId)) {
				switch (role) {
					case IteratorCallReceiver(callExpr, operation) if (operation == OcamlStructuralIteratorOperation.Next):
						if (!nonEscapingNextCalls.exists(callExpr))
							materializedNextCalls.set(callExpr, mode);
					case _:
				}
			}
		}

		return {
			pairs: pairs,
			rawTupleIterators: rawTupleIterators,
			materializedNextCalls: materializedNextCalls
		};
	}

	/** Returns the tuple proof only for a `key` or `value` read on its exact pair local. */
	function tupleProjectionTarget(receiver:TypedExpr, fieldName:String):Null<OcamlKeyValueTupleProjectionTarget> {
		if (fieldName != "key" && fieldName != "value")
			return null;
		final hostLocalId = localExpressionId(receiver);
		final pair = hostLocalId == null ? null : tuplePairsByHostLocalId.get(hostLocalId);
		if (pair == null || TypeTools.toString(receiver.t) != pair.pairSemanticTypeId)
			return null;
		return {
			projection: fieldName == "key" ? "fst" : "snd",
			iteratorProducerKind: pair.iterator.producerKind,
			iteratorProducerId: pair.iterator.producerId,
			iteratorProducerSourceId: pair.iterator.producerSourceId,
			pairProducerCallId: pair.pairProducerCallId,
			iteratorLocalId: pair.iterator.iteratorLocalId,
			pairLocalId: pair.pairLocalId,
			iteratorSemanticTypeId: pair.iterator.iteratorSemanticTypeId,
			pairSemanticTypeId: pair.pairSemanticTypeId,
			keySemanticTypeId: pair.iterator.keySemanticTypeId,
			valueSemanticTypeId: pair.iterator.valueSemanticTypeId,
			proofId: OcamlStructuralFieldContract.KEY_VALUE_TUPLE_PROOF_ID,
			proofClaim: OcamlStructuralFieldContract.KEY_VALUE_TUPLE_PROOF_CLAIM
		};
	}

	/**
		Uses the proven producer for this exact read, or retains the original expression.
		Keep the nullable lookup outside the discovery loop: combining its branch
		with the loop's proof checks makes Haxe 4.3.7 null-safety analysis grow sharply.
	**/
	static function provenLocalSource(sources:ObjectMap<TypedExpr, TypedExpr>, expression:TypedExpr):TypedExpr {
		final source = sources.get(expression);
		if (source == null)
			return expression;
		return source;
	}

	static function transparentExpression(expression:TypedExpr):TypedExpr {
		return switch (expression.expr) {
			case TParenthesis(inner), TMeta(_, inner): transparentExpression(inner);
			case TCast(inner, null): transparentExpression(inner);
			case _: expression;
		}
	}

	/**
		Checks whether a local typedef and its inlined initializer describe one
		resolved structural type without mutating compiler unification state.

		`Map.keyValueIterator()` keeps the public `KeyValueIterator<K,V>` typedef on
		the local, while its exact native helper has the equivalent `Iterator<{key,
		value}>` type. The producer proof retains the public local type so the later
		`next()` receiver can match it exactly.
	**/
	static function resolvedSemanticTypeId(type:Type):String {
		return TypeTools.toString(TypeTools.follow(type));
	}

	static function localExpressionVar(expression:TypedExpr):Null<TVar> {
		return switch (transparentExpression(expression).expr) {
			case TLocal(local): local;
			case _: null;
		}
	}

	static function localExpressionId(expression:TypedExpr):Null<Int> {
		final local = localExpressionVar(expression);
		return local == null ? null : local.id;
	}

	static function structuralCallReceiverLocalId(expression:TypedExpr):Null<Int> {
		return switch (transparentExpression(expression).expr) {
			case TCall({expr: TField(receiver, FAnon(_))}, []): localExpressionId(receiver);
			case _: null;
		}
	}

	static function readMismatch(decision:OcamlStructuralFieldDecision, receiver:TypedExpr, field:ClassField, resultType:Type,
			storedFieldAllowed:Bool):Null<String> {
		if (decision.operation == WriteStoredField)
			return "operation changed from a write to a read";
		if (decision.fieldName != field.name)
			return 'field name expected=${decision.fieldName} actual=${field.name}';
		final receiverType = TypeTools.toString(receiver.t);
		if (decision.receiverSemanticTypeId != receiverType)
			return 'receiver type expected=${decision.receiverSemanticTypeId} actual=$receiverType';
		final fieldType = TypeTools.toString(field.type);
		if (decision.fieldSemanticTypeId != fieldType)
			return 'field type expected=${decision.fieldSemanticTypeId} actual=$fieldType';
		final actualResultType = TypeTools.toString(resultType);
		if (decision.resultSemanticTypeId != actualResultType)
			return 'result type expected=${decision.resultSemanticTypeId} actual=$actualResultType';
		final iteratorTarget = OcamlStructuralIteratorCallContract.selectMethodValue(receiver, field);
		if (decision.operation == CaptureIteratorMethod) {
			if (iteratorTarget == null || decision.iteratorTarget == null)
				return "Iterator method ownership is no longer present";
			if (OcamlStructuralIteratorCallContract.fingerprint(iteratorTarget) != OcamlStructuralIteratorCallContract.fingerprint(decision.iteratorTarget))
				return "Iterator method target facts changed";
			return null;
		}
		if (!storedFieldAllowed)
			return "the final field shape no longer permits a stored anonymous field";
		if (decision.operation == ReadStoredField
			&& OcamlStructuralFieldContract.enumLoadFingerprint(decision.enumLoadTarget) != OcamlStructuralFieldContract.enumLoadFingerprint(enumLoadTarget(field.type)))
			return "the exact stored enum recovery target changed";
		return iteratorTarget == null ? null : "the stored field is now classified as an Iterator method";
	}

	/** Follows aliases while retaining Null and excluding target-native interop enums. */
	static function enumLoadTarget(type:Type, nullable:Bool = false):Null<OcamlStructuralEnumLoadTarget> {
		return switch (type) {
			case TLazy(resolve): enumLoadTarget(resolve(), nullable);
			case TMono(reference):
				final resolved = reference.get();
				resolved == null ? null : enumLoadTarget(resolved, nullable);
			case TType(reference, parameters):
				final declaration = reference.get();
				enumLoadTarget(TypeTools.applyTypeParameters(declaration.type, declaration.params, parameters), nullable);
			case TAbstract(reference, [inner]) if (reference.get().pack.length == 0 && reference.get().name == "Null"):
				enumLoadTarget(inner, true);
			case TEnum(_, _):
				final identity = OcamlEnumDynamicCarrier.fromType(type);
				identity == null ? null : {semanticTypeId: identity.semanticTypeId, carrierTypeId: identity.carrierTypeId, nullable: nullable};
			case _: null;
		}
	}

	static function writeMismatch(decision:OcamlStructuralFieldDecision, receiver:TypedExpr, field:ClassField, resultType:Type):Null<String> {
		if (decision.operation != WriteStoredField)
			return "operation changed from a read or method capture to a write";
		if (decision.fieldName != field.name)
			return 'field name expected=${decision.fieldName} actual=${field.name}';
		final receiverType = TypeTools.toString(receiver.t);
		if (decision.receiverSemanticTypeId != receiverType)
			return 'receiver type expected=${decision.receiverSemanticTypeId} actual=$receiverType';
		final fieldType = TypeTools.toString(field.type);
		if (decision.fieldSemanticTypeId != fieldType)
			return 'field type expected=${decision.fieldSemanticTypeId} actual=$fieldType';
		final actualResultType = TypeTools.toString(resultType);
		return decision.resultSemanticTypeId == actualResultType ? null : 'result type expected=${decision.resultSemanticTypeId} actual=$actualResultType';
	}
}
#end

#end
