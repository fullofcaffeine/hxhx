package reflaxe.ocaml.lowered;

#if (macro || reflaxe_runtime || eval)
#if (macro || reflaxe_host)
import haxe.macro.Type;
import haxe.macro.Type.ClassField;
import haxe.macro.Type.TypedExpr;
import haxe.macro.TypeTools;
#end

/** The structural `Iterator<T>` operation selected before OCaml syntax. */
enum abstract OcamlStructuralIteratorOperation(String) from String to String {
	final HasNext = "has-next";
	final Next = "next";
}

/**
	The exact runtime operation for one direct structural Iterator call.

	The target records the Haxe receiver and result types for inspection while
	keeping the runtime carrier explicit. `OcamlBuilder` only materializes the
	receiver once and invokes the recorded `HxIterator` function; it does not
	re-discover whether the source field means `hasNext` or `next`.
**/
typedef OcamlStructuralIteratorCallTarget = {
	final operation:OcamlStructuralIteratorOperation;
	final receiverSemanticTypeId:String;
	final receiverCarrierTypeId:String;
	final resultSemanticTypeId:String;
	final runtimeModule:String;
	final runtimeFunction:String;
	final runtimeCapabilities:Array<String>;
	final proofId:String;
	final proofClaim:String;
}

/**
	Selects direct `hasNext()` and `next()` calls on structural Iterator values.

	Direct invocation and method-value capture use separate proof identities even
	though both select the same runtime carrier. Iterator construction,
	array-to-iterator conversion, and class adaptation remain separate work.
**/
class OcamlStructuralIteratorCallContract {
	public static inline final MODEL = "typed-structural-iterator-consumer-v1";
	public static inline final PROOF_ID = "structural-iterator-runtime-call-v1";
	public static inline final METHOD_VALUE_PROOF_ID = "structural-iterator-runtime-method-value-v1";
	public static inline final RUNTIME_CAPABILITY = "haxe-iterator";
	public static inline final RECEIVER_CARRIER = "HxIterator.t";
	public static inline final DIRECT_PROOF_CLAIM = "The final typed Haxe call invokes hasNext or next on a structural Iterator value with no source arguments. The target materializes that receiver once, calls the matching HxIterator operation, and preserves the typed result selected by the existing call boundary. This proof does not cover iterator construction, adaptation, or a method value used without immediate invocation.";
	public static inline final METHOD_VALUE_PROOF_CLAIM = "The final typed Haxe field occurrence captures hasNext or next from a complete structural Iterator value. The target records the exact HxIterator operation and result used by the separate structural-field plan; it does not authorize direct invocation, Iterator construction, or nominal adaptation.";

	#if (macro || reflaxe_host)
	/** Selects one supported direct structural Iterator call. */
	public static function select(receiver:TypedExpr, field:ClassField, arguments:Array<TypedExpr>, resultType:Type):Null<OcamlStructuralIteratorCallTarget> {
		if (arguments.length != 0 || !isIteratorType(receiver.t))
			return null;
		return selectTarget(receiver, field, resultType, PROOF_ID, DIRECT_PROOF_CLAIM);
	}

	static function selectTarget(receiver:TypedExpr, field:ClassField, resultType:Type, proofId:String,
			proofClaim:String):Null<OcamlStructuralIteratorCallTarget> {
		final operation = operationFor(field.name);
		if (operation == null || !fieldMatchesOperation(field, operation, resultType))
			return null;
		final target:OcamlStructuralIteratorCallTarget = {
			operation: operation,
			receiverSemanticTypeId: TypeTools.toString(receiver.t),
			receiverCarrierTypeId: RECEIVER_CARRIER,
			resultSemanticTypeId: TypeTools.toString(resultType),
			runtimeModule: "HxIterator",
			runtimeFunction: runtimeFunction(operation),
			runtimeCapabilities: [RUNTIME_CAPABILITY],
			proofId: proofId,
			proofClaim: proofClaim
		};
		require(target);
		return target;
	}

	/** Selects the same Iterator operation when the method is used as a value. */
	public static function selectMethodValue(receiver:TypedExpr, field:ClassField):Null<OcamlStructuralIteratorCallTarget> {
		return switch (TypeTools.follow(field.type)) {
			case TFun(arguments, result) if (arguments.length == 0):
				isIteratorType(receiver.t) ? selectTarget(receiver, field, result, METHOD_VALUE_PROOF_ID, METHOD_VALUE_PROOF_CLAIM) : null;
			case _:
				null;
		}
	}

	/** Rechecks a sealed target against its final typed call occurrence. */
	public static function matches(target:OcamlStructuralIteratorCallTarget, receiver:TypedExpr, field:ClassField, arguments:Array<TypedExpr>,
			resultType:Type):Bool {
		final selected = select(receiver, field, arguments, resultType);
		return selected != null && fingerprint(selected) == fingerprint(target);
	}

	static function isIteratorType(type:Type):Bool {
		return switch (TypeTools.follow(type)) {
			case TAnonymous(anonymousRef): final fields = anonymousRef.get()
					.fields; final hasNext = Lambda.find(fields,
					field -> field.name == "hasNext"); final next = Lambda.find(fields,
					field -> field.name == "next"); hasNext != null && next != null && fieldReturnsExactBool(hasNext) && isZeroArgumentFunction(next.type);
			case _:
				false;
		}
	}

	static function fieldMatchesOperation(field:ClassField, operation:OcamlStructuralIteratorOperation, resultType:Type):Bool {
		if (!isZeroArgumentFunction(field.type))
			return false;
		final declaredResult = switch (TypeTools.follow(field.type)) {
			case TFun(_, result): TypeTools.toString(result);
			case _: return false;
		}
		if (operation == OcamlStructuralIteratorOperation.HasNext)
			return declaredResult == "Bool" && TypeTools.toString(resultType) == "Bool";

		/*
			The generated `next()` call is already tied to a complete `Iterator<T>`
			receiver. Haxe can represent that call's result as `Unknown<n>` while the
			member declaration still says `Dynamic`, particularly for generic
			iterators such as `ObjectMap.keys()`. Those strings describe different
			views of the same typed call, so equality would incorrectly reject the
			direct call and let it fall into method-value handling. The target records
			the call occurrence's actual result type in the selected target instead.
		 */
		return true;
	}

	static function fieldReturnsExactBool(field:ClassField):Bool {
		return switch (TypeTools.follow(field.type)) {
			case TFun(arguments, result): arguments.length == 0 && TypeTools.toString(result) == "Bool";
			case _: false;
		}
	}

	static function isZeroArgumentFunction(type:Type):Bool {
		return switch (TypeTools.follow(type)) {
			case TFun(arguments, _): arguments.length == 0;
			case _: false;
		}
	}
	#end

	/** Rejects a corrupted or incomplete structural Iterator target. */
	public static function require(target:OcamlStructuralIteratorCallTarget):Void {
		if (target == null)
			throw "reflaxe.ocaml [ocaml-iterator:invalid-plan]: structural Iterator target must not be null";
		if (target.receiverSemanticTypeId.length == 0
			|| target.resultSemanticTypeId.length == 0
			|| target.receiverCarrierTypeId != RECEIVER_CARRIER
			|| target.runtimeModule != "HxIterator"
			|| target.runtimeFunction != runtimeFunction(target.operation)
			|| target.runtimeCapabilities.length != 1
			|| target.runtimeCapabilities[0] != RUNTIME_CAPABILITY
			|| !validProof(target.proofId, target.proofClaim)
			|| (target.operation == OcamlStructuralIteratorOperation.HasNext && target.resultSemanticTypeId != "Bool")) {
			throw "reflaxe.ocaml [ocaml-iterator:invalid-plan]: structural Iterator target disagrees with its receiver, operation, result, runtime, or proof";
		}
	}

	static function validProof(proofId:String, proofClaim:String):Bool {
		return (proofId == PROOF_ID && proofClaim == DIRECT_PROOF_CLAIM)
			|| (proofId == METHOD_VALUE_PROOF_ID && proofClaim == METHOD_VALUE_PROOF_CLAIM);
	}

	/** Copies the immutable target out of request-owned planning state. */
	public static function copy(target:OcamlStructuralIteratorCallTarget):OcamlStructuralIteratorCallTarget {
		return {
			operation: target.operation,
			receiverSemanticTypeId: target.receiverSemanticTypeId,
			receiverCarrierTypeId: target.receiverCarrierTypeId,
			resultSemanticTypeId: target.resultSemanticTypeId,
			runtimeModule: target.runtimeModule,
			runtimeFunction: target.runtimeFunction,
			runtimeCapabilities: target.runtimeCapabilities.copy(),
			proofId: target.proofId,
			proofClaim: target.proofClaim
		};
	}

	/** Canonical target form used by call identities and deterministic reports. */
	public static function fingerprint(target:OcamlStructuralIteratorCallTarget):String {
		require(target);
		return [
			(target.operation : String),
			target.receiverSemanticTypeId,
			target.receiverCarrierTypeId,
			target.resultSemanticTypeId,
			target.runtimeModule + "." + target.runtimeFunction,
			target.runtimeCapabilities.join(","),
			target.proofId,
			target.proofClaim
		].join("|");
	}

	/** Returns the source field represented by one structural operation. */
	public static function sourceFieldName(operation:OcamlStructuralIteratorOperation):String {
		return switch (operation) {
			case HasNext: "hasNext";
			case Next: "next";
			case _: throw 'reflaxe.ocaml [ocaml-iterator:invalid-operation]: unsupported structural Iterator operation "$operation"';
		}
	}

	/** Returns the runtime function selected by one structural operation. */
	public static function runtimeFunction(operation:OcamlStructuralIteratorOperation):String {
		return sourceFieldName(operation);
	}

	/** Stable requirement identities owned by one exact call occurrence. */
	public static function runtimeRequirementIds(callId:String, target:OcamlStructuralIteratorCallTarget):Array<String> {
		require(target);
		return [callId + ":runtime:" + RUNTIME_CAPABILITY];
	}

	static function operationFor(fieldName:String):Null<OcamlStructuralIteratorOperation> {
		return switch (fieldName) {
			case "hasNext": OcamlStructuralIteratorOperation.HasNext;
			case "next": OcamlStructuralIteratorOperation.Next;
			case _: null;
		}
	}
}
#end
