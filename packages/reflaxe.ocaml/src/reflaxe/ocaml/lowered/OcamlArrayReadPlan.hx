package reflaxe.ocaml.lowered;

#if (macro || reflaxe_runtime)
import haxe.ds.ObjectMap;
import haxe.macro.Expr.Binop;
import haxe.macro.Expr.Unop;
import haxe.macro.Type;
import haxe.macro.Type.TypedExpr;
import haxe.macro.TypeTools;
import haxe.macro.TypedExprTools;
import reflaxe.ocaml.lowered.OcamlArrayReadModel.OcamlArrayReadContract;
import reflaxe.ocaml.lowered.OcamlArrayReadModel.OcamlArrayReadDecision;
import reflaxe.ocaml.lowered.OcamlArrayReadModel.OcamlArrayReadIndexCarrier;
import reflaxe.ocaml.lowered.OcamlArrayReadModel.OcamlArrayReadResultCarrier;
import reflaxe.ocaml.lowered.OcamlDynamicBracketReadModel.OcamlDynamicBracketReadContract;
import reflaxe.ocaml.lowered.OcamlDynamicBracketReadModel.OcamlDynamicBracketReadDecision;
import reflaxe.ocaml.lowered.OcamlStandardMapCarrierModel.OcamlStandardMapCarrierContract;

typedef OcamlArrayReadOccurrence = {
	final receiver:TypedExpr;
	final index:TypedExpr;
	final receiverSemanticTypeId:String;
	final elementSemanticTypeId:String;
	final indexSemanticTypeId:String;
	final indexCarrier:OcamlArrayReadIndexCarrier;
	final resultSemanticTypeId:String;
	final resultCarrier:OcamlArrayReadResultCarrier;
}

typedef OcamlDynamicBracketReadOccurrence = {
	final receiver:TypedExpr;
	final index:TypedExpr;
	final receiverSemanticTypeId:String;
	final indexSemanticTypeId:String;
	final resultSemanticTypeId:String;
}

/**
	Owns each standard Array bracket read in one final typed expression root.

	The persistent decisions contain plain values. The object-keyed map is only a
	request-local bridge from the active Haxe typed nodes to those decisions.
**/
class OcamlArrayReadPlan {
	final ordered:Array<OcamlArrayReadDecision>;
	final idByExpression:ObjectMap<TypedExpr, String>;
	final byId:Map<String, OcamlArrayReadDecision> = [];
	final orderedDynamic:Array<OcamlDynamicBracketReadDecision>;
	final dynamicIdByExpression:ObjectMap<TypedExpr, String>;
	final dynamicById:Map<String, OcamlDynamicBracketReadDecision> = [];

	public final revision:String;

	public function new(decisions:Array<OcamlArrayReadDecision>, ?idByExpression:ObjectMap<TypedExpr, String>,
			?dynamicDecisions:Array<OcamlDynamicBracketReadDecision>, ?dynamicIdByExpression:ObjectMap<TypedExpr, String>) {
		this.idByExpression = idByExpression == null ? new ObjectMap() : idByExpression;
		this.dynamicIdByExpression = dynamicIdByExpression == null ? new ObjectMap() : dynamicIdByExpression;
		ordered = decisions.map(copyDecision);
		ordered.sort((left, right) -> Reflect.compare(left.id, right.id));
		for (decision in ordered) {
			OcamlArrayReadContract.requireDecision(decision);
			if (byId.exists(decision.id))
				throw 'reflaxe.ocaml [ocaml-array-read:duplicate-decision]: Array read "${decision.id}" is sealed more than once';
			byId.set(decision.id, copyDecision(decision));
		}
		if (idByExpression != null)
			requireLookupCompleteness();
		orderedDynamic = dynamicDecisions == null ? [] : dynamicDecisions.map(copyDynamicDecision);
		orderedDynamic.sort((left, right) -> Reflect.compare(left.id, right.id));
		for (decision in orderedDynamic) {
			OcamlDynamicBracketReadContract.requireDecision(decision);
			if (dynamicById.exists(decision.id))
				throw 'reflaxe.ocaml [ocaml-dynamic-bracket-read:duplicate-decision]: bracket read "${decision.id}" is sealed more than once';
			dynamicById.set(decision.id, copyDynamicDecision(decision));
		}
		if (dynamicIdByExpression != null)
			requireDynamicLookupCompleteness();
		revision = OcamlArrayReadContract.planRevision(ordered) + ":" + OcamlDynamicBracketReadContract.planRevision(orderedDynamic);
	}

	/** Returns the sealed decision for one exact request-local typed read. */
	public function decisionFor(expression:TypedExpr):Null<OcamlArrayReadDecision> {
		if (!idByExpression.exists(expression))
			return null;
		final id = idByExpression.get(expression);
		final decision = byId.get(id);
		return decision == null ? null : copyDecision(decision);
	}

	/** Requires syntax to consume the decision selected for this typed read. */
	public function requireFor(expression:TypedExpr):OcamlArrayReadDecision {
		final occurrence = admittedOccurrence(expression);
		if (occurrence == null)
			throw "reflaxe.ocaml [ocaml-array-read:unadmitted-read]: syntax requested an Array read outside the sealed family";
		final decision = decisionFor(expression);
		if (decision == null)
			throw "reflaxe.ocaml [ocaml-array-read:missing-decision]: an admitted Array read reached syntax without its sealed decision";
		if (decision.receiverSemanticTypeId != occurrence.receiverSemanticTypeId
			|| decision.elementSemanticTypeId != occurrence.elementSemanticTypeId
			|| decision.indexSemanticTypeId != occurrence.indexSemanticTypeId
			|| decision.indexCarrier != occurrence.indexCarrier
			|| decision.resultSemanticTypeId != occurrence.resultSemanticTypeId
			|| decision.resultCarrier != occurrence.resultCarrier) {
			throw 'reflaxe.ocaml [ocaml-array-read:typed-mismatch]: Array read "${decision.id}" no longer matches its final typed occurrence';
		}
		OcamlArrayReadContract.requireDecision(decision);
		return decision;
	}

	/** Returns all read decisions in deterministic identity order. */
	public function decisions():Array<OcamlArrayReadDecision> {
		return ordered.map(copyDecision);
	}

	/** Returns all non-Array compatibility reads in deterministic identity order. */
	public function dynamicDecisions():Array<OcamlDynamicBracketReadDecision> {
		return orderedDynamic.map(copyDynamicDecision);
	}

	/** Requires the sealed compatibility decision for one exact typed read. */
	public function requireDynamicFor(expression:TypedExpr):OcamlDynamicBracketReadDecision {
		final occurrence = admittedDynamicOccurrence(expression);
		if (occurrence == null)
			throw "reflaxe.ocaml [ocaml-dynamic-bracket-read:unadmitted-read]: syntax requested a bracket read outside the compatibility family";
		if (!dynamicIdByExpression.exists(expression))
			throw "reflaxe.ocaml [ocaml-dynamic-bracket-read:missing-decision]: an admitted compatibility read reached syntax without its sealed decision";
		final decision = dynamicById.get(dynamicIdByExpression.get(expression));
		if (decision == null)
			throw "reflaxe.ocaml [ocaml-dynamic-bracket-read:missing-decision]: the typed compatibility read names no sealed decision";
		if (decision.receiverSemanticTypeId != occurrence.receiverSemanticTypeId
			|| decision.indexSemanticTypeId != occurrence.indexSemanticTypeId
			|| decision.resultSemanticTypeId != occurrence.resultSemanticTypeId) {
			throw 'reflaxe.ocaml [ocaml-dynamic-bracket-read:typed-mismatch]: bracket read "${decision.id}" no longer matches its final typed occurrence';
		}
		OcamlDynamicBracketReadContract.requireDecision(decision);
		return copyDynamicDecision(decision);
	}

	/** Rejects a plan retained for another function body or target pipeline. */
	public function requirePlanBinding(binding:OcamlFunctionPlanBinding):Void {
		for (decision in ordered) {
			if (decision.functionId != binding.functionId
				|| decision.programRevision != binding.programRevision
				|| decision.bodyRevision != binding.bodyRevision
				|| decision.pipelineRevision != binding.pipelineRevision) {
				throw 'reflaxe.ocaml [ocaml-array-read:stale-plan]: Array read "${decision.id}" does not belong to ${binding.functionId}/${binding.bodyRevision}/${binding.pipelineRevision}';
			}
		}
		for (decision in orderedDynamic) {
			if (decision.functionId != binding.functionId
				|| decision.programRevision != binding.programRevision
				|| decision.bodyRevision != binding.bodyRevision
				|| decision.pipelineRevision != binding.pipelineRevision) {
				throw 'reflaxe.ocaml [ocaml-dynamic-bracket-read:stale-plan]: bracket read "${decision.id}" does not belong to ${binding.functionId}/${binding.bodyRevision}/${binding.pipelineRevision}';
			}
		}
	}

	/** Returns the standard Array receiver and Int index for one admitted read. */
	public static function admittedOccurrence(expression:TypedExpr):Null<OcamlArrayReadOccurrence> {
		return switch (expression.expr) {
			case TArray(receiver, index):
				final element = arrayElementType(receiver.t);
				final elementSemanticTypeId = element == null ? null : TypeTools.toString(element);
				final defaultedPrimitive = defaultedPrimitiveResultCarrier(expression.t);
				final resultCarrier = defaultedPrimitive != null ? defaultedPrimitive : (isExactFunctionType(expression.t) ? OcamlArrayReadResultCarrier.ExactCallable : OcamlArrayReadResultCarrier.Inferred);
				final indexCarrier = if (OcamlRepresentationRegistry.isExactInt(index.t)) {
					OcamlArrayReadIndexCarrier.ExactInt;
				} else if (OcamlRepresentationRegistry.isExactNullInt(index.t)) {
					OcamlArrayReadIndexCarrier.CheckedNullableInt;
				} else {
					null;
				}
				if (element == null
					|| elementSemanticTypeId == null
					|| indexCarrier == null
					|| !matchesElement(element, elementSemanticTypeId, expression.t)) {
					null;
				} else {
					{
						receiver: receiver,
						index: index,
						receiverSemanticTypeId: 'Array<$elementSemanticTypeId>',
						elementSemanticTypeId: elementSemanticTypeId,
						indexSemanticTypeId: indexCarrier == OcamlArrayReadIndexCarrier.ExactInt ? "Int" : "Null<Int>",
						indexCarrier: indexCarrier,
						resultSemanticTypeId: elementSemanticTypeId,
						resultCarrier: resultCarrier
					};
				}
			case _:
				null;
		};
	}

	/** Returns true only when the receiver is statically a standard Haxe Array. */
	public static function hasStandardArrayReceiver(expression:TypedExpr):Bool {
		return switch (expression.expr) {
			case TArray(receiver, _): arrayElementType(receiver.t) != null;
			case _: false;
		};
	}

	/**
		Returns a compatibility read only for numeric-style brackets that are not
		standard Array, Bytes, or constant string-key access.
	**/
	public static function admittedDynamicOccurrence(expression:TypedExpr):Null<OcamlDynamicBracketReadOccurrence> {
		return switch (expression.expr) {
			case TArray(receiver, index) if (arrayElementType(receiver.t) == null
				&& !hasBytesReceiver(receiver.t)
				&& constantStringIndex(index) == null):
				{
					receiver: receiver,
					index: index,
					receiverSemanticTypeId: TypeTools.toString(receiver.t),
					indexSemanticTypeId: TypeTools.toString(index.t),
					resultSemanticTypeId: TypeTools.toString(expression.t)
				};
			case _:
				null;
		};
	}

	static function hasBytesReceiver(type:Type):Bool {
		return switch (TypeTools.follow(type)) {
			case TInst(classRef, _): OcamlBytesProducerPlan.isBytesClass(classRef.get());
			case _: false;
		};
	}

	static function constantStringIndex(expression:TypedExpr):Null<String> {
		return switch (expression.expr) {
			case TConst(TString(value)): value;
			case TParenthesis(inner) | TMeta(_, inner) | TCast(inner, _): constantStringIndex(inner);
			case _: null;
		};
	}

	/**
		Inlining Map methods can specialize the bracket result to e.g. IntMap<V>
		while the receiver remains Array<Map<Int, V>>. Keep the array's declared
		element identity when both types describe the same storage.
	**/
	static function matchesElement(element:Type, elementId:String, result:Type):Bool {
		if (TypeTools.toString(result) == elementId)
			return true;
		#if (macro || reflaxe_host)
		return OcamlStandardMapCarrierContract.sameStorage(element, result);
		#else
		return false;
		#end
	}

	static function arrayElementType(type:Type):Null<Type> {
		return switch (TypeTools.follow(type)) {
			case TInst(classRef, [elementType]): final classType = classRef.get(); classType.pack.length == 0 && classType.name == "Array" ? elementType : null;
			case _:
				null;
		};
	}

	static function isExactFunctionType(type:Type):Bool {
		return switch (TypeTools.follow(type)) {
			case TFun(_, _): true;
			case _: false;
		};
	}

	/**
		Classifies non-nullable native primitive element types (`Int`, `haxe.Int32`,
		`Float`, `Bool`, plus typedefs and non-core value abstracts over them) so
		typed array reads apply the Haxe static-target null-to-default rule instead
		of returning `hx_null` as a corrupted primitive. Stops before `Null<T>` so
		`Array<Null<Int>>` etc. continue returning `hx_null`.
	**/
	static function defaultedPrimitiveResultCarrier(type:Type):Null<OcamlArrayReadResultCarrier> {
		var current = type;
		var depth = 0;
		while (depth < 32) {
			depth += 1;
			switch (current) {
				case TLazy(resolve):
					current = resolve();
				case TMono(reference):
					final resolved = reference.get();
					if (resolved == null)
						return null;
					current = resolved;
				case TType(typeRef, parameters):
					final typedefType = typeRef.get();
					current = TypeTools.applyTypeParameters(typedefType.type, typedefType.params, parameters);
				case TAbstract(abstractRef, parameters):
					final abstractType = abstractRef.get();
					final pack = abstractType.pack == null ? "" : abstractType.pack.join(".");
					switch [pack, abstractType.name] {
						case ["", "Null"]:
							return null;
						case ["", "Int"] | ["haxe", "Int32"]:
							return OcamlArrayReadResultCarrier.DefaultedInt;
						case ["", "Float"]:
							return OcamlArrayReadResultCarrier.DefaultedFloat;
						case ["", "Bool"]:
							return OcamlArrayReadResultCarrier.DefaultedBool;
						case _:
							if (abstractType.meta.has(":coreType") || abstractType.meta.has(":ocamlNativeType"))
								return null;
							// Match `OcamlCompiler.ocamlTypeExprFromHaxeType`, which follows `abstractType.type`
							// without substituting `abstractType.params`: generic abstracts such as
							// `abstract Box<T>(T)` lower to `Obj.t HxArray.t`, so only abstracts whose uninstantiated
							// underlying type is already a native primitive use `HxArray.get_int/get_float/get_bool`.
							final underlying = abstractType.type;
							if (underlying == current)
								return null;
							current = underlying;
					}
				case _:
					return null;
			}
		}
		return null;
	}

	function requireLookupCompleteness():Void {
		final seen:Map<String, Bool> = [];
		for (expression => id in idByExpression) {
			if (seen.exists(id))
				throw 'reflaxe.ocaml [ocaml-array-read:duplicate-lookup]: Array read "$id" is bound to more than one typed expression';
			if (!byId.exists(id))
				throw 'reflaxe.ocaml [ocaml-array-read:missing-decision]: typed Array read "$id" has no sealed decision';
			if (admittedOccurrence(expression) == null)
				throw 'reflaxe.ocaml [ocaml-array-read:invalid-lookup]: Array read "$id" is bound to an unsupported typed expression';
			seen.set(id, true);
		}
		for (decision in ordered)
			if (!seen.exists(decision.id))
				throw 'reflaxe.ocaml [ocaml-array-read:unreachable-decision]: Array read "${decision.id}" has no request-local typed occurrence';
	}

	function requireDynamicLookupCompleteness():Void {
		final seen:Map<String, Bool> = [];
		for (expression => id in dynamicIdByExpression) {
			if (seen.exists(id))
				throw 'reflaxe.ocaml [ocaml-dynamic-bracket-read:duplicate-lookup]: bracket read "$id" is bound to more than one typed expression';
			if (!dynamicById.exists(id))
				throw 'reflaxe.ocaml [ocaml-dynamic-bracket-read:missing-decision]: typed bracket read "$id" has no sealed decision';
			if (admittedDynamicOccurrence(expression) == null)
				throw 'reflaxe.ocaml [ocaml-dynamic-bracket-read:invalid-lookup]: bracket read "$id" is bound to an unsupported typed expression';
			seen.set(id, true);
		}
		for (decision in orderedDynamic)
			if (!seen.exists(decision.id))
				throw 'reflaxe.ocaml [ocaml-dynamic-bracket-read:unreachable-decision]: bracket read "${decision.id}" has no request-local typed occurrence';
	}

	public static function copyDecision(decision:OcamlArrayReadDecision):OcamlArrayReadDecision {
		return {
			id: decision.id,
			source: {file: decision.source.file, min: decision.source.min, max: decision.source.max},
			readOrdinal: decision.readOrdinal,
			receiverSemanticTypeId: decision.receiverSemanticTypeId,
			elementSemanticTypeId: decision.elementSemanticTypeId,
			indexSemanticTypeId: decision.indexSemanticTypeId,
			indexCarrier: decision.indexCarrier,
			resultSemanticTypeId: decision.resultSemanticTypeId,
			resultCarrier: decision.resultCarrier,
			evaluationOrder: decision.evaluationOrder.copy(),
			profileEligibility: decision.profileEligibility.copy(),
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
			proofId: decision.proofId,
			proofClaim: decision.proofClaim,
			functionId: decision.functionId,
			programRevision: decision.programRevision,
			bodyRevision: decision.bodyRevision,
			pipelineRevision: decision.pipelineRevision
		};
	}

	public static function copyDynamicDecision(decision:OcamlDynamicBracketReadDecision):OcamlDynamicBracketReadDecision {
		return {
			id: decision.id,
			source: {file: decision.source.file, min: decision.source.min, max: decision.source.max},
			readOrdinal: decision.readOrdinal,
			receiverSemanticTypeId: decision.receiverSemanticTypeId,
			indexSemanticTypeId: decision.indexSemanticTypeId,
			resultSemanticTypeId: decision.resultSemanticTypeId,
			evaluationOrder: decision.evaluationOrder.copy(),
			profileEligibility: decision.profileEligibility.copy(),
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
			proofId: decision.proofId,
			proofClaim: decision.proofClaim,
			functionId: decision.functionId,
			programRevision: decision.programRevision,
			bodyRevision: decision.bodyRevision,
			pipelineRevision: decision.pipelineRevision
		};
	}
}

/** Finds value reads while it excludes assignment and update target roots. */
class OcamlArrayReadPlanner {
	final binding:OcamlFunctionPlanBinding;

	public function new(binding:OcamlFunctionPlanBinding) {
		this.binding = binding;
	}

	/** Builds the complete standard Array read inventory for one typed root. */
	public function plan(root:TypedExpr):OcamlArrayReadPlan {
		final decisions:Array<OcamlArrayReadDecision> = [];
		final idByExpression:ObjectMap<TypedExpr, String> = new ObjectMap();
		final dynamicDecisions:Array<OcamlDynamicBracketReadDecision> = [];
		final dynamicIdByExpression:ObjectMap<TypedExpr, String> = new ObjectMap();
		var readOrdinal = 0;
		var dynamicReadOrdinal = 0;

		function visit(expression:TypedExpr, admitSelf:Bool):Void {
			if (admitSelf) {
				final occurrence = OcamlArrayReadPlan.admittedOccurrence(expression);
				if (occurrence != null) {
					final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
					final id = OcamlArrayReadContract.idFor(binding, source, readOrdinal++, occurrence.receiverSemanticTypeId,
						occurrence.elementSemanticTypeId, occurrence.indexCarrier, occurrence.resultCarrier);
					final profileEligibility = ["metal", "portable"];
					final decision:OcamlArrayReadDecision = {
						id: id,
						source: source,
						readOrdinal: readOrdinal - 1,
						receiverSemanticTypeId: occurrence.receiverSemanticTypeId,
						elementSemanticTypeId: occurrence.elementSemanticTypeId,
						indexSemanticTypeId: occurrence.indexSemanticTypeId,
						indexCarrier: occurrence.indexCarrier,
						resultSemanticTypeId: occurrence.resultSemanticTypeId,
						resultCarrier: occurrence.resultCarrier,
						evaluationOrder: ["receiver", "index", "runtime-read"],
						profileEligibility: profileEligibility,
						runtimeRequirementIds: OcamlArrayReadContract.runtimeRequirementIdsFor(id, occurrence.indexCarrier),
						runtimeUseOccurrences: OcamlArrayReadContract.runtimeUseOccurrencesFor(binding, id, source, profileEligibility,
							occurrence.indexCarrier, occurrence.resultCarrier),
						proofId: OcamlArrayReadContract.PROOF_ID,
						proofClaim: OcamlArrayReadContract.PROOF_CLAIM,
						functionId: binding.functionId,
						programRevision: binding.programRevision,
						bodyRevision: binding.bodyRevision,
						pipelineRevision: binding.pipelineRevision
					};
					OcamlArrayReadContract.requireDecision(decision);
					decisions.push(decision);
					idByExpression.set(expression, id);
				} else {
					final dynamicOccurrence = OcamlArrayReadPlan.admittedDynamicOccurrence(expression);
					if (dynamicOccurrence != null) {
						final source = OcamlLoweredOrigin.sourceSpan(expression.pos);
						final id = OcamlDynamicBracketReadContract.idFor(binding, source, dynamicReadOrdinal++, dynamicOccurrence.receiverSemanticTypeId,
							dynamicOccurrence.indexSemanticTypeId, dynamicOccurrence.resultSemanticTypeId);
						final profileEligibility = ["metal", "portable"];
						final decision:OcamlDynamicBracketReadDecision = {
							id: id,
							source: source,
							readOrdinal: dynamicReadOrdinal - 1,
							receiverSemanticTypeId: dynamicOccurrence.receiverSemanticTypeId,
							indexSemanticTypeId: dynamicOccurrence.indexSemanticTypeId,
							resultSemanticTypeId: dynamicOccurrence.resultSemanticTypeId,
							evaluationOrder: ["receiver", "index", "runtime-read"],
							profileEligibility: profileEligibility,
							runtimeRequirementIds: [OcamlDynamicBracketReadContract.runtimeRequirementId(id)],
							runtimeUseOccurrences: [
								OcamlDynamicBracketReadContract.runtimeUse(binding, id, source, profileEligibility)
							],
							proofId: OcamlDynamicBracketReadContract.PROOF_ID,
							proofClaim: OcamlDynamicBracketReadContract.PROOF_CLAIM,
							functionId: binding.functionId,
							programRevision: binding.programRevision,
							bodyRevision: binding.bodyRevision,
							pipelineRevision: binding.pipelineRevision
						};
						OcamlDynamicBracketReadContract.requireDecision(decision);
						dynamicDecisions.push(decision);
						dynamicIdByExpression.set(expression, id);
					}
				}
			}

			switch (expression.expr) {
				case TFunction(_):
				case TBinop(OpAssign, left, right) | TBinop(OpAssignOp(_), left, right):
					visit(left, false);
					visit(right, true);
				case TUnop(OpIncrement | OpDecrement, _, target):
					visit(target, false);
				case _:
					TypedExprTools.iter(expression, child -> visit(child, true));
			}
		}

		visit(root, true);
		return new OcamlArrayReadPlan(decisions, idByExpression, dynamicDecisions, dynamicIdByExpression);
	}
}
#end
