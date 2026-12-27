package reflaxe.ocaml.lowered;

#if (macro || reflaxe_runtime || eval)
import reflaxe.ocaml.util.OcamlSha256 as Sha256;
import reflaxe.ocaml.lowered.OcamlBytesRepresentationModel.OcamlBytesRepresentationContract;
import reflaxe.ocaml.lowered.OcamlFloatRepresentationModel.OcamlFloatRepresentationContract;
import reflaxe.ocaml.lowered.OcamlInt64RepresentationModel.OcamlInt64RepresentationContract;
import reflaxe.ocaml.lowered.OcamlLoweredOrigin.OcamlLoweredSourceSpan;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseModel;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseModel.OcamlRuntimeUseDomain;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseModel.OcamlRuntimeUseOccurrence;

/** Exact byte, integer, IEEE-754 Float, and data-alias operations admitted from the target Bytes override. */
enum abstract OcamlBytesAccessKind(String) from String to String {
	final Get = "get";
	final Set = "set";
	final GetUInt16 = "get-uint16";
	final SetUInt16 = "set-uint16";
	final GetInt32 = "get-int32";
	final SetInt32 = "set-int32";
	final GetInt64 = "get-int64";
	final SetInt64 = "set-int64";
	final GetFloat32 = "get-float32";
	final SetFloat32 = "set-float32";
	final GetFloat64 = "get-float64";
	final SetFloat64 = "set-float64";
	final GetData = "get-data";
	final FastGet = "fast-get";
}

/** Whether the target-selected declaration is an instance or static call. */
enum abstract OcamlBytesAccessInvocationKind(String) from String to String {
	final Instance = "instance";
	final Static = "static";
}

/** The exact carrier conversion performed before an access argument reaches `HxBytes`. */
enum abstract OcamlBytesAccessArgumentConversion(String) from String to String {
	final Identity = "identity";
	final RequireNonNullInt = "require-non-null-int";
	final RequireMultiByteIntOrOutsideBounds = "require-multi-byte-int-or-outside-bounds";
}

/** Range semantics fixed before target syntax. */
enum abstract OcamlBytesAccessBoundsPolicy(String) from String to String {
	final DeclaredBytesChecked = "declared-bytes-checked";
	final NativeDataChecked = "native-data-checked";
	final NotApplicable = "not-applicable";
}

/** Multi-byte ordering fixed before target syntax. */
enum abstract OcamlBytesAccessByteOrderPolicy(String) from String to String {
	final LittleEndian = "little-endian";
	final NotApplicable = "not-applicable";
}

/** Byte, represented-integer, Float, and native-data value semantics fixed before target syntax. */
enum abstract OcamlBytesAccessValuePolicy(String) from String to String {
	final UnsignedByteRead = "unsigned-byte-read";
	final MaskLowEightBits = "mask-low-eight-bits";
	final UnsignedSixteenBitRead = "unsigned-sixteen-bit-read";
	final MaskLowSixteenBits = "mask-low-sixteen-bits";
	final SignedThirtyTwoBitRead = "signed-thirty-two-bit-read";
	final PreserveLowThirtyTwoBits = "preserve-low-thirty-two-bits";
	final SignedSixtyFourBitRead = "signed-sixty-four-bit-read";
	final PreserveSixtyFourBits = "preserve-sixty-four-bits";
	final Ieee754Binary32 = "ieee-754-binary32";
	final Ieee754Binary64 = "ieee-754-binary64";
	final PreserveNativeData = "preserve-native-data";
}

/** Mutation behavior owned by one exact access decision. */
enum abstract OcamlBytesAccessMutationPolicy(String) from String to String {
	final ReadOnly = "read-only";
	final MutateReceiverByte = "mutate-receiver-byte";
	final MutateReceiverBytes = "mutate-receiver-bytes";
	final ReturnMutableAlias = "return-mutable-alias";
}

/** Aliasing behavior owned by one exact access decision. */
enum abstract OcamlBytesAccessAliasPolicy(String) from String to String {
	final NoNewAlias = "no-new-alias";
	final SharedNativeDataAlias = "shared-native-data-alias";
}

/** Result shape fixed before target syntax. */
enum abstract OcamlBytesAccessResultKind(String) from String to String {
	final ExactInt = "exact-int";
	final ExactInt64 = "exact-int64";
	final ExactFloat = "exact-float";
	final EffectOnlyVoid = "effect-only-void";
	final ExactBytesData = "exact-bytes-data";
}

/**
	One immutable exact Bytes access selected before OCaml syntax is built.

	The decision records the target-owned declaration, receiver/argument
	evaluation, every input and result carrier, bounds, access width, byte order,
	represented-value behavior, mutation/aliasing semantics, runtime operation,
	and enclosing revisions.
**/
typedef OcamlBytesAccessDecision = {
	final id:String;
	final occurrenceId:String;
	final source:OcamlLoweredSourceSpan;
	final kind:OcamlBytesAccessKind;
	final invocationKind:OcamlBytesAccessInvocationKind;
	final calleeId:String;
	final sourceModuleId:String;
	final sourceTypeName:String;
	final sourceFieldName:String;
	final receiverSemanticTypeId:String;
	final receiverCarrierTypeId:String;
	final receiverRepresentationId:String;
	final receiverRepresentationRevision:String;
	final argumentCount:Int;
	final evaluationOrder:Array<Int>;
	final argumentInputSemanticTypeIds:Array<String>;
	final argumentInputCarrierTypeIds:Array<String>;
	final argumentInputRepresentationIds:Array<String>;
	final argumentInputRepresentationRevisions:Array<String>;
	final argumentSemanticTypeIds:Array<String>;
	final argumentCarrierTypeIds:Array<String>;
	final argumentRepresentationIds:Array<String>;
	final argumentRepresentationRevisions:Array<String>;
	final argumentConversions:Array<OcamlBytesAccessArgumentConversion>;
	final boundsPolicy:OcamlBytesAccessBoundsPolicy;
	final accessWidthBytes:Int;
	final byteOrderPolicy:OcamlBytesAccessByteOrderPolicy;
	final valuePolicy:OcamlBytesAccessValuePolicy;
	final mutationPolicy:OcamlBytesAccessMutationPolicy;
	final aliasPolicy:OcamlBytesAccessAliasPolicy;
	final resultKind:OcamlBytesAccessResultKind;
	final resultSemanticTypeId:String;
	final resultCarrierTypeId:String;
	final resultRepresentationId:String;
	final resultRepresentationRevision:String;
	final runtimeOperation:String;
	final runtimeRequirementIds:Array<String>;
	final runtimeUseOccurrences:Array<OcamlRuntimeUseOccurrence>;
	final proofId:String;
	final proofClaim:String;
	final functionId:String;
	final programRevision:String;
	final bodyRevision:String;
	final pipelineRevision:String;
}

/** Closed facts shared by exact Bytes-access planning, syntax, and reporting. */
class OcamlBytesAccessContract {
	public static inline final RUNTIME_CAPABILITY = "haxe-bytes-access";
	public static inline final NULLABLE_INT_RUNTIME_CAPABILITY = "haxe-bytes-access-nullable-int";
	public static inline final VOID_SEMANTIC_TYPE_ID = "Void";
	public static inline final OCCURRENCE_ID_PREFIX = "bytes-access-occurrence:";
	public static inline final PROOF_ID = "exact-haxe-bytes-access-v5";
	public static inline final PROOF_CLAIM = "This exact call from the reflaxe.ocaml haxe.io.Bytes override evaluates its receiver, when present, and every raw argument once in Haxe source order before applying argument conversions in index order. Before syntax, the decision fixes exact Bytes, BytesData, Int, Null<Int>, Int64, and narrowly admitted non-null Float carriers; the OCaml target's deterministic checked declared-Bytes or native-data bounds policy; access width and little-endian ordering where applicable; unsigned byte or UInt16 reads; signed Int32 or Int64 reads; low-eight-, low-sixteen-, low-thirty-two-, or exact-sixty-four-bit writes; IEEE-754 binary32 rounding/readback or binary64 preservation; result shape; shared getData aliasing; and the selected HxBytes operation. A present nullable Int used by a multi-byte UInt16, Int32, Int64, Float32, or Float64 operation is unboxed exactly once. Null fails without mutation through the target-qualified OutsideBounds policy because Haxe 4.3.7 Eval and Neko agree that the invalid call fails before mutation but expose different target errors. Single-byte nullable Int conversion retains Null Access. For Int64, HxBytes owns bounds and word order while syntax only adapts the exact generated nominal record without making a semantic choice. Haxe 4.3.7 leaves invalid Int64 and Float bounds behavior unspecified across targets. Float NaN classification is preserved without promising one cross-target payload. This proof does not reconstruct vanilla inline bodies, admit arbitrary BytesData indexing, promise unsafe invalid fastGet behavior, or cover nullable Float or Int64 values, general Float storage/arithmetic/formatting, nullable Bytes or BytesData materialization, or user-defined lookalikes.";

	/** Computes the deterministic identity shared by planning and validation. */
	public static function idFor(decision:OcamlBytesAccessDecision):String {
		return "bytes-access:" + Sha256.encode([
			decision.functionId,
			decision.programRevision,
			decision.bodyRevision,
			decision.pipelineRevision,
			decision.occurrenceId,
			decision.source.file,
			Std.string(decision.source.min),
			Std.string(decision.source.max),
			(decision.kind : String),
			(decision.invocationKind : String),
			decision.calleeId,
			decision.receiverRepresentationId,
			decision.receiverRepresentationRevision,
			Std.string(decision.argumentCount),
			decision.evaluationOrder.join(","),
			decision.argumentInputSemanticTypeIds.join(","),
			decision.argumentInputCarrierTypeIds.join(","),
			decision.argumentInputRepresentationIds.join(","),
			decision.argumentInputRepresentationRevisions.join(","),
			decision.argumentSemanticTypeIds.join(","),
			decision.argumentCarrierTypeIds.join(","),
			decision.argumentRepresentationIds.join(","),
			decision.argumentRepresentationRevisions.join(","),
			decision.argumentConversions.join(","),
			(decision.boundsPolicy : String),
			Std.string(decision.accessWidthBytes),
			(decision.byteOrderPolicy : String),
			(decision.valuePolicy : String),
			(decision.mutationPolicy : String),
			(decision.aliasPolicy : String),
			(decision.resultKind : String),
			decision.resultRepresentationId,
			decision.resultRepresentationRevision,
			decision.runtimeOperation
		].join("\n")).substr(0, 24);
	}

	public static function fieldName(kind:OcamlBytesAccessKind):String {
		return switch (kind) {
			case Get: "get";
			case Set: "set";
			case GetUInt16: "getUInt16";
			case SetUInt16: "setUInt16";
			case GetInt32: "getInt32";
			case SetInt32: "setInt32";
			case GetInt64: "getInt64";
			case SetInt64: "setInt64";
			case GetFloat32: "getFloat";
			case SetFloat32: "setFloat";
			case GetFloat64: "getDouble";
			case SetFloat64: "setDouble";
			case GetData: "getData";
			case FastGet: "fastGet";
		}
	}

	public static function invocationKind(kind:OcamlBytesAccessKind):OcamlBytesAccessInvocationKind {
		return kind == OcamlBytesAccessKind.FastGet ? OcamlBytesAccessInvocationKind.Static : OcamlBytesAccessInvocationKind.Instance;
	}

	public static function expectedArgumentCount(kind:OcamlBytesAccessKind):Int {
		return switch (kind) {
			case Get, GetUInt16, GetInt32, GetInt64, GetFloat32, GetFloat64: 1;
			case Set, SetUInt16, SetInt32, SetInt64, SetFloat32, SetFloat64, FastGet: 2;
			case GetData: 0;
		}
	}

	/**
		Reports whether an argument is one of the exact `Int` inputs consumed by
		a multi-byte operation.

		The `Int64` value of `setInt64` is deliberately excluded. Nullable
		`Int64` values remain a separate, unsupported representation decision.
	**/
	public static function isMultiByteIntArgument(kind:OcamlBytesAccessKind, index:Int):Bool {
		return switch (kind) {
			case GetUInt16, GetInt32, GetInt64, GetFloat32, GetFloat64: index == 0;
			case SetUInt16, SetInt32: index == 0 || index == 1;
			case SetInt64, SetFloat32, SetFloat64: index == 0;
			case Get, Set, GetData, FastGet: false;
		}
	}

	public static function boundsPolicy(kind:OcamlBytesAccessKind):OcamlBytesAccessBoundsPolicy {
		return switch (kind) {
			case Get, Set, GetUInt16, SetUInt16, GetInt32, SetInt32, GetInt64, SetInt64, GetFloat32, SetFloat32, GetFloat64, SetFloat64:
				DeclaredBytesChecked;
			case FastGet: NativeDataChecked;
			case GetData: NotApplicable;
		}
	}

	public static function accessWidthBytes(kind:OcamlBytesAccessKind):Int {
		return switch (kind) {
			case Get, Set, FastGet: 1;
			case GetUInt16, SetUInt16: 2;
			case GetInt32, SetInt32, GetFloat32, SetFloat32: 4;
			case GetInt64, SetInt64, GetFloat64, SetFloat64: 8;
			case GetData: 0;
		}
	}

	public static function byteOrderPolicy(kind:OcamlBytesAccessKind):OcamlBytesAccessByteOrderPolicy {
		return switch (kind) {
			case GetUInt16, SetUInt16, GetInt32, SetInt32, GetInt64, SetInt64, GetFloat32, SetFloat32, GetFloat64, SetFloat64: LittleEndian;
			case Get, Set, GetData, FastGet: NotApplicable;
		}
	}

	public static function valuePolicy(kind:OcamlBytesAccessKind):OcamlBytesAccessValuePolicy {
		return switch (kind) {
			case Get, FastGet: UnsignedByteRead;
			case Set: MaskLowEightBits;
			case GetUInt16: UnsignedSixteenBitRead;
			case SetUInt16: MaskLowSixteenBits;
			case GetInt32: SignedThirtyTwoBitRead;
			case SetInt32: PreserveLowThirtyTwoBits;
			case GetInt64: SignedSixtyFourBitRead;
			case SetInt64: PreserveSixtyFourBits;
			case GetFloat32, SetFloat32: Ieee754Binary32;
			case GetFloat64, SetFloat64: Ieee754Binary64;
			case GetData: PreserveNativeData;
		}
	}

	public static function mutationPolicy(kind:OcamlBytesAccessKind):OcamlBytesAccessMutationPolicy {
		return switch (kind) {
			case Get, GetUInt16, GetInt32, GetInt64, GetFloat32, GetFloat64, FastGet: ReadOnly;
			case Set: MutateReceiverByte;
			case SetUInt16, SetInt32, SetInt64, SetFloat32, SetFloat64: MutateReceiverBytes;
			case GetData: ReturnMutableAlias;
		}
	}

	public static function aliasPolicy(kind:OcamlBytesAccessKind):OcamlBytesAccessAliasPolicy {
		return kind == OcamlBytesAccessKind.GetData ? SharedNativeDataAlias : NoNewAlias;
	}

	public static function resultKind(kind:OcamlBytesAccessKind):OcamlBytesAccessResultKind {
		return switch (kind) {
			case Get, GetUInt16, GetInt32, FastGet: ExactInt;
			case GetInt64: ExactInt64;
			case GetFloat32, GetFloat64: ExactFloat;
			case Set, SetUInt16, SetInt32, SetInt64, SetFloat32, SetFloat64: EffectOnlyVoid;
			case GetData: ExactBytesData;
		}
	}

	/** Returns the direct HxBytes requirement for one access decision. */
	public static function runtimeRequirementId(decisionId:String):String {
		return decisionId + ":runtime:" + RUNTIME_CAPABILITY;
	}

	/** Returns the direct HxRuntime requirement for single-byte nullable inputs. */
	public static function nullableIntRuntimeRequirementId(decisionId:String):String {
		return decisionId + ":runtime:" + NULLABLE_INT_RUNTIME_CAPABILITY;
	}

	/** Returns every direct runtime root selected by one access decision. */
	public static function runtimeRequirementIdsFor(decision:OcamlBytesAccessDecision):Array<String> {
		final result = [runtimeRequirementId(decision.id)];
		if (Lambda.exists(decision.argumentConversions, conversion -> conversion == OcamlBytesAccessArgumentConversion.RequireNonNullInt))
			result.push(nullableIntRuntimeRequirementId(decision.id));
		return result;
	}

	/**
		Builds the exact private helper calls target syntax must consume.

		Raw inputs are evaluated before this list is used. Argument conversions then
		run in argument order, followed by the final selected HxBytes operation.
	**/
	public static function runtimeUseOccurrencesFor(decision:OcamlBytesAccessDecision):Array<OcamlRuntimeUseOccurrence> {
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

		for (index in 0...decision.argumentConversions.length)
			switch (decision.argumentConversions[index]) {
				case Identity:
				case RequireNonNullInt:
					add(nullableIntRuntimeRequirementId(decision.id), "HxRuntime.nullable_int_unwrap", 'convert-argument:$index');
				case RequireMultiByteIntOrOutsideBounds:
					add(runtimeRequirementId(decision.id), "HxBytes.requireMultiByteInt", 'convert-argument:$index');
			}
		add(runtimeRequirementId(decision.id), "HxBytes." + decision.runtimeOperation, "access-bytes");
		return result;
	}

	/** Rejects incomplete, stale-shaped, or internally conflicting access facts. */
	public static function requireDecision(decision:OcamlBytesAccessDecision):Void {
		if (decision == null)
			throw "reflaxe.ocaml [ocaml-bytes:invalid-access]: Bytes access decision is null";
		final expectedField = fieldName(decision.kind);
		final expectedInvocation = invocationKind(decision.kind);
		final expectedArgumentCount = expectedArgumentCount(decision.kind);
		final expectedOrder = expectedInvocation == OcamlBytesAccessInvocationKind.Instance ? [-1].concat([
			for (index in 0...expectedArgumentCount)
				index
		]) : [for (index in 0...expectedArgumentCount) index];
		final hasReceiver = expectedInvocation == OcamlBytesAccessInvocationKind.Instance;
		final expectedCalleeId = "haxe.io.Bytes|haxe.io.Bytes::" + expectedField;
		// Group related checks to bound Haxe 4.3.7 null-safety traversal of long Boolean chains.
		if ((decision.id != idFor(decision)
			|| !isOccurrenceId(decision.occurrenceId)
			|| decision.source.file.length == 0
			|| decision.source.min < 0
			|| decision.source.max < decision.source.min
			|| decision.invocationKind != expectedInvocation
			|| decision.sourceModuleId != "haxe.io.Bytes"
			|| decision.sourceTypeName != "Bytes"
			|| decision.sourceFieldName != expectedField
			|| decision.calleeId != expectedCalleeId)
			|| (decision.argumentCount != expectedArgumentCount
				|| decision.evaluationOrder.join(",") != expectedOrder.join(",")
				|| decision.argumentInputSemanticTypeIds.length != expectedArgumentCount
				|| decision.argumentInputCarrierTypeIds.length != expectedArgumentCount
				|| decision.argumentInputRepresentationIds.length != expectedArgumentCount
				|| decision.argumentInputRepresentationRevisions.length != expectedArgumentCount
				|| decision.argumentSemanticTypeIds.length != expectedArgumentCount
				|| decision.argumentCarrierTypeIds.length != expectedArgumentCount
				|| decision.argumentRepresentationIds.length != expectedArgumentCount
				|| decision.argumentRepresentationRevisions.length != expectedArgumentCount
				|| decision.argumentConversions.length != expectedArgumentCount)
			|| (decision.boundsPolicy != boundsPolicy(decision.kind)
				|| decision.accessWidthBytes != accessWidthBytes(decision.kind)
				|| decision.byteOrderPolicy != byteOrderPolicy(decision.kind)
				|| decision.valuePolicy != valuePolicy(decision.kind)
				|| decision.mutationPolicy != mutationPolicy(decision.kind)
				|| decision.aliasPolicy != aliasPolicy(decision.kind)
				|| decision.resultKind != resultKind(decision.kind)
				|| decision.runtimeOperation != expectedField)
			|| (decision.runtimeRequirementIds.join(",") != runtimeRequirementIdsFor(decision).join(",")
				|| decision.proofId != PROOF_ID
				|| decision.proofClaim != PROOF_CLAIM
				|| decision.functionId.length == 0
				|| decision.programRevision.length == 0
				|| decision.bodyRevision.length == 0
				|| decision.pipelineRevision.length == 0)) {
			throw 'reflaxe.ocaml [ocaml-bytes:invalid-access]: access "${decision.id}" does not match the sealed Bytes access contract';
		}
		requireReceiver(decision, hasReceiver);
		requireArguments(decision);
		requireResult(decision);
		final expectedUses = runtimeUseOccurrencesFor(decision);
		if (decision.runtimeUseOccurrences.length != expectedUses.length)
			throw 'reflaxe.ocaml [ocaml-bytes:invalid-access-runtime-use]: access "${decision.id}" does not own every private runtime use';
		for (index in 0...expectedUses.length)
			requireRuntimeUse(decision.id, index, decision.runtimeUseOccurrences[index], expectedUses[index]);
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
			throw 'reflaxe.ocaml [ocaml-bytes:invalid-access-runtime-use]: access "$ownerId" has a stale, missing, reordered, or conflicting runtime use at index $index';
		}
	}

	static function isOccurrenceId(value:String):Bool {
		if (!StringTools.startsWith(value, OCCURRENCE_ID_PREFIX) || value.length != OCCURRENCE_ID_PREFIX.length + 24)
			return false;
		for (index in OCCURRENCE_ID_PREFIX.length...value.length) {
			final code = value.charCodeAt(index);
			if (code == null || !((code >= "0".code && code <= "9".code) || (code >= "a".code && code <= "f".code)))
				return false;
		}
		return true;
	}

	static function requireReceiver(decision:OcamlBytesAccessDecision, present:Bool):Void {
		final valid = if (present) {
			decision.receiverSemanticTypeId == OcamlBytesRepresentationContract.DIRECT_SEMANTIC_TYPE_ID
			&& decision.receiverCarrierTypeId == OcamlBytesRepresentationContract.CARRIER_TYPE_ID
			&& decision.receiverRepresentationId == OcamlBytesRepresentationContract.DIRECT_INTERNAL_REPRESENTATION_ID
			&& StringTools.startsWith(decision.receiverRepresentationRevision, "sha256:");
		} else {
			decision.receiverSemanticTypeId.length == 0
			&& decision.receiverCarrierTypeId.length == 0
			&& decision.receiverRepresentationId.length == 0
			&& decision.receiverRepresentationRevision.length == 0;
		}
		if (!valid)
			throw 'reflaxe.ocaml [ocaml-bytes:invalid-access-receiver]: access "${decision.id}" has an incompatible receiver';
	}

	static function requireArguments(decision:OcamlBytesAccessDecision):Void {
		for (index in 0...decision.argumentCount) {
			final expectsData = decision.kind == OcamlBytesAccessKind.FastGet && index == 0;
			final expectsInt64 = decision.kind == OcamlBytesAccessKind.SetInt64 && index == 1;
			final expectsFloat = (decision.kind == OcamlBytesAccessKind.SetFloat32 || decision.kind == OcamlBytesAccessKind.SetFloat64)
				&& index == 1;
			final expectsMultiByteInt = isMultiByteIntArgument(decision.kind, index);
			final inputSemantic = decision.argumentInputSemanticTypeIds[index];
			final inputCarrier = decision.argumentInputCarrierTypeIds[index];
			final outputSemantic = decision.argumentSemanticTypeIds[index];
			final outputCarrier = decision.argumentCarrierTypeIds[index];
			final conversion = decision.argumentConversions[index];
			final valid = if (expectsData) {
				inputSemantic == OcamlBytesRepresentationContract.DATA_SEMANTIC_TYPE_ID
				&& inputCarrier == OcamlBytesRepresentationContract.DATA_CARRIER_TYPE_ID
				&& outputSemantic == inputSemantic
				&& outputCarrier == inputCarrier
				&& conversion == OcamlBytesAccessArgumentConversion.Identity;
			} else if (expectsInt64) {
				inputSemantic == OcamlInt64RepresentationContract.SEMANTIC_TYPE_ID
				&& inputCarrier == OcamlInt64RepresentationContract.TARGET_TYPE_NAME
				&& outputSemantic == inputSemantic
				&& outputCarrier == inputCarrier
				&& conversion == OcamlBytesAccessArgumentConversion.Identity;
			} else if (expectsFloat) {
				inputSemantic == OcamlFloatRepresentationContract.SEMANTIC_TYPE_ID
				&& inputCarrier == OcamlFloatRepresentationContract.CARRIER_TYPE_ID
				&& outputSemantic == inputSemantic
				&& outputCarrier == inputCarrier
				&& conversion == OcamlBytesAccessArgumentConversion.Identity;
			} else if (expectsMultiByteInt) {
				outputSemantic == "Int"
				&& outputCarrier == "int"
				&& ((inputSemantic == "Int" && inputCarrier == "int" && conversion == OcamlBytesAccessArgumentConversion.Identity)
					|| (inputSemantic == "Null<Int>"
						&& inputCarrier == "Obj.t"
						&& conversion == OcamlBytesAccessArgumentConversion.RequireMultiByteIntOrOutsideBounds));
			} else {
				outputSemantic == "Int" && outputCarrier == "int" && ((inputSemantic == "Int"
					&& inputCarrier == "int"
					&& conversion == OcamlBytesAccessArgumentConversion.Identity)
					|| (inputSemantic == "Null<Int>"
						&& inputCarrier == "Obj.t"
						&& conversion == OcamlBytesAccessArgumentConversion.RequireNonNullInt));
			}
			if (!valid
				|| decision.argumentInputRepresentationIds[index].length == 0
				|| !StringTools.startsWith(decision.argumentInputRepresentationRevisions[index], "sha256:")
				|| decision.argumentRepresentationIds[index].length == 0
				|| !StringTools.startsWith(decision.argumentRepresentationRevisions[index], "sha256:")) {
				throw 'reflaxe.ocaml [ocaml-bytes:invalid-access-argument]: access "${decision.id}" has an incompatible argument $index';
			}
		}
	}

	static function requireResult(decision:OcamlBytesAccessDecision):Void {
		final valid = switch (decision.resultKind) {
			case ExactInt:
				decision.resultSemanticTypeId == "Int"
				&& decision.resultCarrierTypeId == "int"
				&& decision.resultRepresentationId.length > 0
				&& StringTools.startsWith(decision.resultRepresentationRevision, "sha256:");
			case ExactInt64:
				decision.resultSemanticTypeId == OcamlInt64RepresentationContract.SEMANTIC_TYPE_ID
				&& decision.resultCarrierTypeId == OcamlInt64RepresentationContract.TARGET_TYPE_NAME
				&& decision.resultRepresentationId == OcamlInt64RepresentationContract.INTERNAL_REPRESENTATION_ID
				&& StringTools.startsWith(decision.resultRepresentationRevision, "sha256:");
			case ExactFloat:
				decision.resultSemanticTypeId == OcamlFloatRepresentationContract.SEMANTIC_TYPE_ID
				&& decision.resultCarrierTypeId == OcamlFloatRepresentationContract.CARRIER_TYPE_ID
				&& decision.resultRepresentationId == OcamlFloatRepresentationContract.INTERNAL_REPRESENTATION_ID
				&& StringTools.startsWith(decision.resultRepresentationRevision, "sha256:");
			case EffectOnlyVoid:
				decision.resultSemanticTypeId == VOID_SEMANTIC_TYPE_ID
				&& decision.resultCarrierTypeId.length == 0
				&& decision.resultRepresentationId.length == 0
				&& decision.resultRepresentationRevision.length == 0;
			case ExactBytesData:
				decision.resultSemanticTypeId == OcamlBytesRepresentationContract.DATA_SEMANTIC_TYPE_ID
				&& decision.resultCarrierTypeId == OcamlBytesRepresentationContract.DATA_CARRIER_TYPE_ID
				&& decision.resultRepresentationId == OcamlBytesRepresentationContract.DATA_INTERNAL_REPRESENTATION_ID
				&& StringTools.startsWith(decision.resultRepresentationRevision, "sha256:");
		}
		if (!valid)
			throw 'reflaxe.ocaml [ocaml-bytes:invalid-access-result]: access "${decision.id}" has an incompatible result';
	}
}
#end
