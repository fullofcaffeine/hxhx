import haxe.ds.StringMap;
import TyInferenceTerm;
import TyMethodInputState.TyMethodInputBatch;
import TyIndexedUpdateSelection.TyIndexedUpdateQuery;

/** Already aligned source operands retain their inference identities across a member call. */
private typedef MemberInputSources = {
	final expressions:Array<HxExpr>;
	final order:TyMethodArgumentOrder;
}

/** One source occurrence retains its variables through later local constraints. */
private typedef InferredOccurrence = {
	final expression:HxExpr;
	final term:TyInferenceTerm;
	final ?methodSignature:TyFunSig;
	final ?sourceFingerprint:String;
	final ?callDeclarationKey:String;
	final ?isLocalGenericCapture:Bool;
}

/** Context belongs to one class-value use, while the local itself remains a reusable declaration scheme. */
private typedef InferredClassValueUse = {
	final expression:HxExpr;
	final term:TyInferenceTerm;
	final sourceFingerprint:String;
	final sourceKey:String;
	final schemeKey:String;
}

/** A direct call retains its callable parameters as well as the result shared with local uses. */
private typedef InferredDirectCall = {
	final expression:HxExpr;
	final declaration:TyDeclarationInfo;
	final callable:TyInferenceTerm;
}

/** Keep source and term identities until all calls through a stored generic value have constrained it. */
private typedef InferredCapturedCall = {
	final callee:HxExpr;
	final callable:TyInferenceTerm;
	final arguments:Array<HxExpr>;
	final terms:Array<Null<TyInferenceTerm>>;
	final types:Array<TyType>;
	final index:TyperIndex;
	final ?selectedSlots:Array<TyCallArgumentSlot>;
	final ?staticClassSources:Array<Bool>;
}

/** One selected `using` static function-valued field call (`5.twice()` -> `FnExt.twice(5)`), retained for replay. */
typedef TyExtensionFieldCallSelection = {
	final expression:HxExpr;
	final usingProvider:TyNominalTypeId;
	final isAbstractProvider:Bool;
	final field:TyFieldInfo;
	final fieldType:TyType;
	final binding:TyCallArgumentBinding;
	final staticClassSources:Array<Bool>;
}

/**
	Keep expression constraints in the function's mutable inference phase.
	Exact source objects identify allocations and method captures; lexical identities
	identify aliases. Replay reads solved snapshots from this same owner.
 */
class TyFunctionInference {
	final owner:String;
	var solver:TyInferenceSolver;
	var occurrences:Array<InferredOccurrence> = [];
	var enumInputs:Array<TyEnumDefault.TyEnumInput> = [];

	/** The result shared by the method's calls to itself, and whether a use bound it before the first return. */
	var selfResult:Null<TyInferenceTerm> = null;

	var selfResultBoundFirst:Null<Bool> = null;

	/** Return type bound on an enclosing active method frame by a mutually recursive callee before our first return. */
	var activeBoundBeforeReturn:Null<TyType> = null;

	/** Shared open result variables allocated for calls to enclosing active methods in mutual recursion. */
	var activeMethodResults:Array<{final declaration:TyDeclarationInfo; final term:TyInferenceTerm;}> = [];

	/** Inside a lowered `return if`, whose branch returns count as one return after the `if`. */
	var valueReturnDepth = 0;

	var classValueUses:Array<InferredClassValueUse> = [];
	var directCalls:Array<InferredDirectCall> = [];
	var receiverCalls:Array<TyReceiverCallContext> = [];
	var capturedCalls:Array<InferredCapturedCall> = [];
	var extensionFieldCalls:Array<TyExtensionFieldCallSelection> = [];
	var localGenericSchemes:StringMap<TyLocalGenericScheme> = new StringMap();
	var sourceGenericSchemes:Array<{final source:HxExpr; final scheme:TyLocalGenericScheme;}> = [];
	var localGenericCalls:Array<{final expression:HxExpr; final callable:TyType; final ?term:TyInferenceTerm;}> = [];
	var locals:StringMap<TyInferenceTerm> = new StringMap();
	var speculativeReplay:Bool = false;
	var backendRuntimeTypes:Bool = false;
	var iteratorProtocols:Array<TyIteratorProtocolSource> = [];

	inline function publishTerm(term:TyInferenceTerm):TyType
		return backendRuntimeTypes ? solver.publishedForBackend(term) : solver.published(term);

	/**
		Create a sealed replay view that materializes proven `OpenFunctionResult` monomorphs (`()->?`)
		as their erased runtime `Dynamic` carrier for backend projection, without mutating this owner.
	**/
	public function forBackendReplay():TyFunctionInference {
		if (!solver.isSealed())
			throw "backend inference replay requires a sealed owner";
		final view = fork();
		view.speculativeReplay = false;
		view.backendRuntimeTypes = true;
		view.callbackArguments = view.publishCapturedCallbacks();
		return view;
	}

	/**
		Create a sealed replay view that preserves unsolved semantic monomorphs (such as
		`Array<Unknown<0>>` or `()->Unknown<0>`) instead of erasing them to backend `Dynamic`
		carriers. Used by macro-visible `Context.typeExpr` body building.
	**/
	public function forSemanticReplay():TyFunctionInference {
		if (!solver.isSealed())
			throw "semantic inference replay requires a sealed owner";
		final view = fork();
		view.speculativeReplay = false;
		view.backendRuntimeTypes = false;
		view.callbackArguments = view.publishCapturedCallbacks();
		return view;
	}

	/**
		Parsed extractor expressions (`_.get()` in a pattern) keyed by exact `PExtractor`
		occurrence so typing and typed-body replay share the same syntax object identity.
	 */
	var extractorExpressions:Array<{
		final pattern:HxSwitchPattern;
		final expression:HxExpr;
	}> = [];

	/**
		Extractor results (`_.get()` in a pattern) by extractor text and matched type.
		A result depends only on its key, so forks share this map rather than copying it.
	 */
	var extractorResults = new StringMap<TyType>();

	/**
		Lowered function binds and abstract calls keyed by exact call occurrence so inference and
		sealed typed-body replay share the same expression identities. Only non-null rewrites
		are recorded; declined or unresolved calls are never cached.
	 */
	var loweredCalls:Array<{
		final call:HxExpr;
		final lowered:HxExpr;
	}> = [];

	/**
		Expanded `@:genericBuild` constructor target types keyed by exact `ENew` expression so
		typing and sealed typed-body replay (`constructorArgumentContexts`) reuse the exact type
		without re-running the `@:genericBuild` macro.
	 */
	var genericBuildConstructors:Array<{
		final expression:HxExpr;
		final type:TyType;
	}> = [];

	/** Monotonic counter for hygienic `__hxhx_bind_<ord>_*` temporaries inside this function. */
	var bindOrdinal:Int = 0;

	var indexedAccesses:Array<TyIndexedAccessBinding> = [];
	var indexedUpdates:Array<TyIndexedUpdateSelection> = [];
	var indexedUpdateOutcomes:Array<TyIndexedUpdateOutcome> = [];
	var localBindingRevision:Int = 0;

	static function unchangedArray<T>(read:() -> Array<T>):() -> Bool {
		final saved = read().copy();
		return function() {
			final current = read();
			if (current.length != saved.length)
				return false;
			for (index in 0...saved.length)
				if (saved[index] != current[index])
					return false;
			return true;
		};
	}

	/** Capture fact identity as well as solver lineage: known facts can change without solving a variable. */
	function unchangedFacts():() -> Bool {
		final arrays = [
			unchangedArray(() -> occurrences),
			unchangedArray(() -> enumInputs),
			unchangedArray(() -> classValueUses),
			unchangedArray(() -> directCalls),
			unchangedArray(() -> receiverCalls),
			unchangedArray(() -> capturedCalls),
			unchangedArray(() -> extensionFieldCalls),
			unchangedArray(() -> localGenericCalls),
			unchangedArray(() -> callbackArguments),
			unchangedArray(() -> sourceFunctions),
			unchangedArray(() -> iteratorProtocols),
			unchangedArray(() -> extractorExpressions),
			unchangedArray(() -> loweredCalls),
			unchangedArray(() -> genericBuildConstructors),
			unchangedArray(() -> indexedAccesses),
			unchangedArray(() -> indexedUpdates),
			unchangedArray(() -> indexedUpdateOutcomes),
			unchangedArray(() -> diagnosticProbes),
			unchangedArray(() -> activeMethodResults)
		];
		final savedLocals = new StringMap<TyInferenceTerm>();
		for (key => value in locals)
			savedLocals.set(key, value);
		final replay = speculativeReplay;
		final savedBindOrdinal = bindOrdinal;
		return function() {
			if (replay != speculativeReplay || savedBindOrdinal != bindOrdinal)
				return false;
			for (unchanged in arrays)
				if (!unchanged())
					return false;
			for (key => value in locals)
				if (!savedLocals.exists(key) || savedLocals.get(key) != value)
					return false;
			for (key in savedLocals.keys())
				if (!locals.exists(key))
					return false;
			return true;
		};
	}

	/**
		Start only after authored operands have been typed in their owning environment.
		The candidate receives retained facts, never permission to declare copied source locals.
		Only query identities exist here; getter, operator and setter selection runs
		inside this fork and supplies a completed selection to commitIndexedUpdate.
	 */
	public function beginIndexedUpdate(query:TyIndexedUpdateQuery):TyIndexedUpdateTrial {
		query.validate(owner);
		final unchanged = unchangedFacts();
		final candidate = fork();
		return new TyIndexedUpdateTrial(this, candidate, query, unchanged);
	}

	/** Only checked results inside their own candidate can create these synthetic occurrences. */
	@:allow(TyIndexedComputedResult)
	function recordIndexedComputed(trial:TyIndexedUpdateTrial, result:TyIndexedComputedResult, environment:TyFunctionEnv):Void {
		if (trial == null || trial.candidate != this || trial.committed || result.query != trial.query || environment.getInference() != this
			|| solver.isSealed())
			throw "indexed computed result belongs to another transaction";
		result.validate(environment);
		if (sourceTerm(result.source, environment) != null) {
			if (expressionType(result.source, result.type, environment).getSemanticKey() != result.type.getSemanticKey())
				throw "indexed result query already has another type";
			return;
		}
		occurrences.push({
			expression: result.source,
			term: TyInferenceSolver.fromType(result.type),
			sourceFingerprint: TypedBodyFingerprint.exactExpression(result.source)
		});
	}

	/** The checked outcome belongs to the same transaction as its final static result term. */
	@:allow(TyperStage)
	function recordIndexedOutcome(trial:TyIndexedUpdateTrial, outcome:TyIndexedUpdateOutcome, environment:TyFunctionEnv):Void {
		if (trial == null
			|| trial.candidate != this
			|| trial.committed
			|| outcome.selection.query != trial.query
			|| environment.getInference() != this
			|| solver.isSealed())
			throw "indexed outcome belongs to another transaction";
		outcome.validate(this);
		final term = sourceTerm(trial.query.setterSource, environment);
		if (term == null || sourceTerm(trial.query.source, environment) != null)
			throw "indexed outcome lost its distinct setter or original result query";
		occurrences.push({
			expression: trial.query.source,
			term: term,
			sourceFingerprint: TypedBodyFingerprint.exactExpression(trial.query.source)
		});
		indexedUpdateOutcomes.push(outcome);
	}

	/** Identity-only foundation selections are deliberately absent from this checked-result lookup. */
	public function indexedUpdateOutcome(source:HxExpr, environment:TyFunctionEnv):Null<TyIndexedUpdateOutcome> {
		for (outcome in indexedUpdateOutcomes)
			if (outcome.selection.query.authored == source) {
				outcome.selection.query.validate(environment.getOwnerIdentity());
				outcome.validate(this);
				return outcome;
			}
		return null;
	}

	/**
		Publish one fully checked selection after every owner validates its base.
		Synchronous publication contains no callbacks, so method inputs cannot change
		between validation and publication. A failed selection simply discards its trial.
	 */
	public function commitIndexedUpdate(trial:TyIndexedUpdateTrial, selection:TyIndexedUpdateSelection, inputs:TyMethodInputState,
			batch:TyMethodInputBatch):Void {
		if (trial == null || trial.parent != this || trial.committed || !trial.parentUnchanged())
			throw "indexed update inference facts are foreign or stale";
		if (selection == null || selection.query != trial.query)
			throw "indexed update selection belongs to another trial query";
		selection.validate(owner);
		for (unchanged in trial.environmentsUnchanged)
			if (!unchanged())
				throw "indexed update candidate changed authored lexical or control state";
		for (selection in trial.candidate.indexedUpdates)
			selection.validate(owner);
		for (outcome in trial.candidate.indexedUpdateOutcomes)
			outcome.validate(trial.candidate);
		solver.validateCandidate(trial.candidate.solver);
		inputs.validateBatch(batch);
		// Every check is complete before any participant publishes state.
		solver.commit(trial.candidate.solver);
		occurrences = trial.candidate.occurrences.copy();
		enumInputs = trial.candidate.enumInputs.copy();
		classValueUses = trial.candidate.classValueUses.copy();
		directCalls = trial.candidate.directCalls.copy();
		receiverCalls = trial.candidate.receiverCalls.copy();
		capturedCalls = trial.candidate.capturedCalls.copy();
		localGenericCalls = trial.candidate.localGenericCalls.copy();
		extensionFieldCalls = trial.candidate.extensionFieldCalls.copy();
		callbackArguments = trial.candidate.callbackArguments.copy();
		sourceFunctions = trial.candidate.sourceFunctions.copy();
		iteratorProtocols = trial.candidate.iteratorProtocols.copy();
		extractorExpressions = trial.candidate.extractorExpressions.copy();
		loweredCalls = trial.candidate.loweredCalls.copy();
		genericBuildConstructors = trial.candidate.genericBuildConstructors.copy();
		bindOrdinal = trial.candidate.bindOrdinal;
		indexedAccesses = trial.candidate.indexedAccesses.copy();
		indexedUpdates = trial.candidate.indexedUpdates.copy();
		indexedUpdates.push(selection);
		indexedUpdateOutcomes = trial.candidate.indexedUpdateOutcomes.copy();
		diagnosticProbes = trial.candidate.diagnosticProbes.copy();
		selfResult = trial.candidate.selfResult;
		selfResultBoundFirst = trial.candidate.selfResultBoundFirst;
		activeBoundBeforeReturn = trial.candidate.activeBoundBeforeReturn;
		activeMethodResults = trial.candidate.activeMethodResults.copy();
		valueReturnDepth = trial.candidate.valueReturnDepth;
		locals = new StringMap();
		for (key => value in trial.candidate.locals)
			locals.set(key, value);
		localBindingRevision = trial.candidate.localBindingRevision;
		inputs.publishBatch(batch);
		trial.committed = true;
	}

	/** A selected helper belongs to the original indexed occurrence, including after its receiver becomes more specific. */
	public function indexedAccess(source:HxExpr, ?select:() -> TyIndexedAccessBinding):Null<TyIndexedAccessBinding> {
		for (entry in indexedAccesses)
			if (entry.owns(source))
				return entry;
		if (select == null)
			return null;
		if (solver.isSealed())
			throw "indexed selection is absent from sealed inference";
		final entry = select();
		if (!entry.owns(source))
			throw "indexed selection belongs to another source occurrence";
		indexedAccesses.push(entry);
		return entry;
	}

	var diagnosticProbes:Array<{
		final expression:HxExpr;
		final fingerprint:String;
		final outcome:TyDiagnosticProbeOutcome;
	}> = [];

	/** Retain an isolated diagnostic result before sealing; replay cannot invent a new query. */
	public function diagnosticProbe(expression:HxExpr, evaluate:() -> TyDiagnosticProbeOutcome):TyDiagnosticProbeOutcome {
		if (solver.isSealed())
			return requireDiagnosticProbe(expression);
		final fingerprint = TypedBodyFingerprint.exactExpression(expression);
		for (index in 0...diagnosticProbes.length) {
			final entry = diagnosticProbes[index];
			if (entry.expression != expression)
				continue;
			if (entry.fingerprint != fingerprint)
				throw "diagnostic probe source changed during inference";
			final outcome = evaluate();
			diagnosticProbes[index] = {expression: expression, fingerprint: fingerprint, outcome: outcome};
			return outcome;
		}
		final outcome = evaluate();
		diagnosticProbes.push({expression: expression, fingerprint: fingerprint, outcome: outcome});
		return outcome;
	}

	/** Source object identity and its unchanged syntax belong to this function's inference owner. */
	public function requireDiagnosticProbe(expression:HxExpr):TyDiagnosticProbeOutcome {
		for (entry in diagnosticProbes)
			if (entry.expression == expression) {
				if (entry.fingerprint != TypedBodyFingerprint.exactExpression(expression))
					throw "diagnostic probe source changed after inference";
				return entry.outcome;
			}
		throw "diagnostic probe is absent from function inference: " + owner;
	}

	/** Parse each extractor occurrence once before sealing so inference facts replay on the exact syntax node. */
	public function extractorExpression(pattern:HxSwitchPattern, text:String):Null<HxExpr> {
		for (entry in extractorExpressions)
			if (entry.pattern == pattern)
				return entry.expression;
		if (solver.isSealed())
			return null;
		final parsed = try HxParser.parseCompleteExprText(text) catch (_:Dynamic) null;
		if (parsed == null)
			return null;
		extractorExpressions.push({pattern: pattern, expression: parsed});
		return parsed;
	}

	public function knownExtractorResult(key:String):Null<TyType>
		return extractorResults.get(key);

	public function recordExtractorResult(key:String, type:TyType):Void
		extractorResults.set(key, type);

	/** Return the recorded lowered tree for this exact call occurrence, or null. */
	public function findLoweredCall(call:HxExpr):Null<HxExpr> {
		for (entry in loweredCalls)
			if (entry.call == call)
				return entry.lowered;
		return null;
	}

	/**
		Record a non-null lowered call tree before sealing so typed-body replay uses
		the exact syntax nodes whose inference facts were collected during typing.
	 */
	public function recordLoweredCall(call:HxExpr, lowered:HxExpr):HxExpr {
		if (lowered == null)
			throw "lowered call requires a non-null syntax tree";
		if (solver.isSealed())
			throw "cannot record a new call rewrite after inference is sealed";
		for (entry in loweredCalls)
			if (entry.call == call)
				return entry.lowered;
		loweredCalls.push({call: call, lowered: lowered});
		return lowered;
	}

	/** Return the expanded `@:genericBuild` constructor type recorded for this exact `ENew` node, or `null`. */
	public function genericBuildConstructor(expression:HxExpr):Null<TyType> {
		for (entry in genericBuildConstructors)
			if (entry.expression == expression)
				return entry.type;
		return null;
	}

	/**
		Record an expanded `@:genericBuild` constructor type before sealing so typed-body replay
		(`constructorArgumentContexts`) reuses the exact constructed type without re-running the macro.
	**/
	public function recordGenericBuildConstructor(expression:HxExpr, type:TyType):Void {
		if (expression == null || type == null || solver.isSealed())
			return;
		for (entry in genericBuildConstructors)
			if (entry.expression == expression)
				return;
		genericBuildConstructors.push({expression: expression, type: type});
	}

	/** Allocate the next monotonic ordinal for hygienic bind temporaries in this function body. */
	public function nextBindOrdinal():Int {
		if (solver.isSealed())
			throw "cannot allocate a function bind ordinal after inference is sealed";
		return bindOrdinal++;
	}

	/** Allocate protocol query occurrences before sealing and retain them for exact replay. */
	public function iteratorProtocolSource(source:HxExpr, ?select:HxExpr->TyIteratorProtocolSource):TyIteratorProtocolSource {
		for (entry in iteratorProtocols)
			if (entry.owns(source)) {
				entry.assertOwner(owner);
				return entry;
			}
		if (solver.isSealed())
			throw "iterator protocol source is absent from sealed inference";
		if (select == null)
			throw "iterator protocol requires typed selection before replay";
		final entry = select(source);
		entry.assertOwner(owner);
		if (!entry.owns(source))
			throw "selected iterator protocol belongs to another source occurrence";
		iteratorProtocols.push(entry);
		return entry;
	}

	var callbackArguments:Array<{final callee:HxExpr; final binding:TyCallArgumentBinding;}> = [];
	var sourceFunctions:Array<{
		final source:HxExpr;
		final fingerprint:String;
		final type:TyType;
		final arguments:Array<TyInferenceTerm>;
		final result:TyInferenceTerm;
	}> = [];

	/** Preserve invocation-only evidence before later source uses solve the receiver. */
	public function recordReceiverCall(source:HxExpr, declaration:TyDeclarationInfo, parameters:Array<Null<TyType>>):Void {
		for (entry in receiverCalls)
			if (entry.owns(source))
				return;
		if (solver.isSealed())
			throw "receiver call context is absent from sealed inference";
		receiverCalls.push(new TyReceiverCallContext(source, declaration, parameters));
	}

	/** Nullable access views the original child without changing the receiver's retained wrapper or allocating a variable. */
	static function nonNullableReceiver(term:TyInferenceTerm):TyInferenceTerm
		return switch term {
			case Nullable(inner): nonNullableReceiver(inner);
			case _: term;
		};

	/** A member result shares the receiver's type variables even when it allocates a different runtime value. */
	public function recordReceiverResult(source:HxExpr, receiver:HxExpr, declaration:TyDeclarationInfo, environment:TyFunctionEnv, index:TyperIndex):Void {
		// A generic method can still return the receiver's own parameter.
		// Mixed results belong to direct-call inference.
		final result = declaration.getSignature().getReturnType();
		if (declaration.getIsStatic() || (declaration.getTypeParameterIds().length > 0 && !result.isTypeParameter()))
			return;
		for (entry in occurrences)
			if (entry.expression == source
				&& entry.callDeclarationKey != null
				&& entry.callDeclarationKey != declaration.getIdentity().getCanonicalKey())
				throw "receiver result changed its selected declaration";
		if (occurrence(source) != null)
			return;
		final original = sourceTerm(receiver, environment);
		final owner = index.getByFullName(declaration.getOwner().getCanonicalName());
		if (original == null || owner == null)
			return;
		final parameters = TyNominalApplication.parameterIds(owner);
		if (result.hasUnknownComponent()
			|| TyTypeSubstitution.parameterIdentities(result).filter(parameter -> parameters.filter(owned -> owned.equals(parameter)).length > 0).length == 0)
			return;
		final viewed = TyInferenceNominalContext.view(index, nonNullableReceiver(original), TyType.nominal(owner.getIdentity(), []));
		final arguments = switch viewed {
			case Nominal(identity, arguments) if (identity.equals(owner.getIdentity())): arguments;
			case _: return;
		};
		if (parameters.length != arguments.length)
			throw "receiver result lost its owner arguments";
		if (solver.isSealed())
			throw "receiver result is absent from sealed inference";
		final bindings = new StringMap<TyInferenceTerm>();
		for (i in 0...parameters.length)
			bindings.set(parameters[i].getCanonicalKey(), arguments[i]);
		occurrences.push({
			expression: source,
			term: TyInferenceSubstitution.apply(result, bindings),
			sourceFingerprint: TypedBodyFingerprint.exactExpression(source),
			callDeclarationKey: declaration.getIdentity().getCanonicalKey()
		});
	}

	/** Indexing retains the allocation's element variable; declared ancestry only supplies a view of that same child. */
	/**
		Bind omitted inputs from builtin array access, as in Haxe 4.3.7: an unresolved receiver
		becomes an Array whose element later uses bind, and an unresolved subscript becomes Int.
	**/
	public function constrainIndexedAccess(receiver:HxExpr, receiverType:TyType, subscript:HxExpr, subscriptType:TyType, environment:TyFunctionEnv,
			index:TyperIndex):Void {
		if (solver.isSealed())
			return;
		if (receiverType.isOpenValue() && canReceiveContext(receiver, environment)) {
			final term = sourceTerm(receiver, environment);
			if (term != null)
				solver.indexedElement(term, new TyNominalTypeId("Array"));
		}
		if (subscriptType.isOpenValue() && canReceiveContext(subscript, environment))
			constrain([subscript], [TyType.fromHintText("Int")], environment, index);
	}

	public function recordIndexedResult(source:HxExpr, receiver:HxExpr, environment:TyFunctionEnv, index:TyperIndex):Void {
		if (index == null || occurrence(source) != null)
			return;
		final original = sourceTerm(receiver, environment);
		if (original == null)
			return;
		// A receiver that array access made an Array is a solved variable; view its solution.
		final viewedReceiver = solver.follow(nonNullableReceiver(solver.follow(original)));
		final provider = switch viewedReceiver {
			case Nominal(identity, _): index.getByFullName(identity.getCanonicalName());
			case _: null;
		};
		// Abstract operators have their own declaration-selection contract. Their
		// backing storage alone does not authorize indexing or choose an element.
		if (!Std.isOfType(provider, TyClassInfo))
			return;
		for (path in ["Array", "StdTypes.ArrayAccess"]) {
			final identity = new TyNominalTypeId(path);
			final viewed = TyInferenceNominalContext.view(index, viewedReceiver, TyType.nominal(identity, []));
			final element = switch viewed {
				case Nominal(owner, [child]) if (owner.equals(identity)): child;
				case _: null;
			};
			if (element == null)
				continue;
			if (solver.isSealed())
				throw "indexed result is absent from sealed inference";
			occurrences.push({expression: source, term: element, sourceFingerprint: TypedBodyFingerprint.exactExpression(source)});
			return;
		}
	}

	/** A different occurrence receives no permission from an earlier call with the same spelling. */
	public function receiverCallParameters(source:HxExpr, declaration:TyDeclarationInfo, parameters:Array<TyType>):Array<TyType> {
		for (entry in receiverCalls)
			if (entry.owns(source))
				return entry.apply(source, declaration, parameters);
		return parameters;
	}

	/** Sealed replay reads the signature inferred for this exact authored function occurrence. */
	public function sourceFunctionType(source:HxExpr):Null<TyType> {
		if (!solver.isSealed())
			return null;
		for (entry in sourceFunctions)
			if (entry.source == source) {
				if (entry.fingerprint != TypedBodyFingerprint.forExpression(source))
					throw "source function changed after parameter inference";
				// Body parameters contain Rest<T>; the callable accepts individual T
				// operands. Reuse the source-signature owner to preserve that distinction.
				return switch source {
					case ESourceFunction(facts, _, _, _):
						TyCallableSignature.sourceFunctionType(facts.getArguments(), facts.getSignature(), entry.arguments.map(term -> publishTerm(term)),
							publishTerm(entry.result));
					case _: throw "source function signature requires its authored function occurrence";
				};
			}
		return null;
	}

	/**
		Keep a closure's return tied to the variable it reads. An uninitialized
		local has no initializer term yet, so share the open result with that
		exact symbol before a later assignment supplies its type.
	**/
	public function closureReturn(value:HxExpr, type:TyType, environment:TyFunctionEnv):Null<TyInferenceTerm> {
		final retained = sourceTerm(value, environment);
		if (retained != null || solver.isSealed())
			return retained;
		// A projected return shares the other branch's type even if its receiver is omitted.
		switch value {
			case ETernary(_, left, right) if (!type.isDynamic() && !type.isNullLiteral() && !type.isVoid()):
				final fields = new Array<TyInferenceTerm>();
				for (branch in [left, right])
					if (branch.match(EField(EIdent(_), _))) {
						final term = sourceTerm(branch, environment);
						if (term != null && solver.hasOmittedInputOrigin(term))
							fields.push(term);
					}
				if (fields.length == 2)
					return sourceFunctionResult(fields);
				if (fields.length == 1 && !type.hasUnknownComponent())
					bindReturnedInputs(fields, TyInferenceSolver.fromType(type));
			case _:
		}
		final literal = callbackLiteralTerm(value, type, environment);
		if (literal != null)
			return literal;
		if (!type.isUnknown())
			return null;
		switch value {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _) | ECall(EIdent("__hxhx_expr_meta"), [_, _, inner]):
				return closureReturn(inner, type, environment);
			case EIdent(name):
				final symbol = environment.resolveSymbol(name);
				if (symbol != null && symbol.getKind() == Variable && symbol.getType().isUnknown()) {
					final result = solver.freshOpenFunctionResult();
					recordLocal(symbol, result);
					return result;
				}
			default:
		}
		return null;
	}

	/**
		Unresolved returns share the function's result constraints. Keep each
		return's lexical term so a later callback annotation reaches every path.
		Commit together: a conflicting return must not partially bind its peers.
	 */
	public function sourceFunctionResult(returns:Array<TyInferenceTerm>):Null<TyInferenceTerm> {
		if (returns.length == 0)
			return null;
		final candidate = solver.fork();
		final result = returns[0];
		for (index in 1...returns.length)
			if (!candidate.constrain(result, returns[index]))
				throw "source function returns have incompatible inference constraints";
		solver.commit(candidate);
		return result;
	}

	/**
		Haxe 4.3.7 unifies every return value of a method with one result monomorph, so a returned
		value of still-unknown type, such as an omitted input, takes the type its peer returns
		choose: `if (flag) return first; return 5;` gives `first:Int`, and
		`if (second == null) return first; return second;` gives `first` the same `Null<?>` as
		`second`. `result` is the peers' result term. The inputs are bound together; on a conflict
		none is bound.
	**/
	public function bindReturnedInputs(inputs:Array<TyInferenceTerm>, result:TyInferenceTerm):Void {
		if (solver.isSealed() || inputs.length == 0)
			return;
		final candidate = solver.fork();
		for (input in inputs)
			if (!candidate.constrain(input, result))
				return;
		solver.commit(candidate);
	}

	/**
		A named local function can call itself before its body has chosen a result, as in
		`function loop(n:Int) { if (n > 0) loop(n - 1); }`. Give its symbol a callable term with a
		result variable while the body is typed, so recursive calls share that variable instead of
		freezing the temporary Unknown result. `settleNamedFunction` binds the variable to the
		selected result after the body. Sealed replay reuses the original term.
	 */
	public function declareNamedFunction(symbol:TySymbol, parameters:Array<TySymbol>):Void {
		if (solver.isSealed())
			return;
		final key = symbol.getIdentity().getCanonicalKey();
		if (locals.exists(key))
			throw "named local function was declared twice";
		final type = symbol.getType();
		if (!type.isFunction() || !type.getFunctionReturn().isUnknown())
			throw "named local function inference requires an unknown result";
		final inputs = type.getFunctionParameters();
		final arguments = [
			for (i in 0...parameters.length) {
				final parameter = parameters[i];
				final term = locals.get(parameter.getIdentity().getCanonicalKey());
				callableArgument(inputs[i], term == null ? TyInferenceSolver.fromType(parameter.getType()) : term);
			}
		];
		locals.set(key, Function(arguments, solver.freshOpenFunctionResult(), type));
	}

	/** Calls supply individual rest elements. Keep their inference variable shared with the body. */
	static function callableArgument(parameter:TyFunctionParameter, argument:TyInferenceTerm):TyInferenceTerm {
		if (!parameter.isRest)
			return argument;
		return switch argument {
			case Nominal(_, [element]): element;
			case _: throw "source rest parameter lost its inferred container";
		};
	}

	/** Bind a named local function's result variable to the result its body selected. */
	public function settleNamedFunction(symbol:TySymbol, result:TyType, ?resultTerm:TyInferenceTerm):Bool {
		if (solver.isSealed())
			return true;
		return switch locals.get(symbol.getIdentity().getCanonicalKey()) {
			case Function(arguments, pending, _):
				final candidate = solver.fork();
				final accepted = candidate.constrain(pending, resultTerm == null ? TyInferenceSolver.fromType(result) : resultTerm);
				if (accepted) {
					solver.commit(candidate);
					locals.set(symbol.getIdentity().getCanonicalKey(), Function(arguments, pending, symbol.getType()));
				}
				accepted;
			case _: throw "named local function result was not declared";
		};
	}

	/**
		Link an assigned value's own inference term into an inferred destination, as in
		`?path` followed by `path = new Array(); path.push("x");`. Type-based constraints skip a
		value whose type still has unknown parts (`Array<?>`), which left the constructor's element
		variable unconnected to the input. A nullable destination keeps its wrapper. Returns false
		on a conflict; without a value term there is nothing to link.
	 */
	public function linkAssignedTerm(destination:HxExpr, value:HxExpr, valueType:TyType, environment:TyFunctionEnv):Bool {
		if (solver.isSealed())
			return true;
		final target = sourceTerm(destination, environment);
		// As with a local initializer, an object literal can carry unsolved field
		// types even when the expression has no previously recorded term.
		final assigned = sourceTerm(value, environment) ?? literalTerm(value, valueType, environment);
		if (target == null || assigned == null)
			return true;
		return solver.constrainNullableInput(target, assigned);
	}

	/**
		Constrain a local reassignment in the true assignment direction (`value <: destination`) when
		the destination is an anonymous structure with open parts (such as `var x = {a: [], b: 1};`
		reassigned to `{a: [1], b: 2, extra: "hi"}`), so width subtyping accepts extra fields on the
		RHS while still binding open fields on the destination and rejecting conflicting types.
	**/
	public function assignStructuralLocal(destination:HxExpr, value:HxExpr, valueType:TyType, environment:TyFunctionEnv, index:TyperIndex):Bool {
		if (solver.isSealed())
			return true;
		final target = sourceTerm(destination, environment);
		if (target == null)
			return true;
		if (valueType.isNullLiteral())
			return true;
		if (valueType.isDynamic()) {
			solver.observeDynamicUse(target);
			return true;
		}
		var assigned = sourceTerm(value, environment);
		if (assigned == null && valueType.isAnonymous() && valueType.hasUnknownComponent())
			assigned = buildLiteralTerm(value, valueType, environment);
		if (assigned == null && !valueType.hasUnknownComponent())
			assigned = TyInferenceSolver.fromType(valueType);
		if (assigned == null)
			return true;
		return TyStructuralConstraint.constrainTerm(index, solver, assigned, target);
	}

	/** A write through an alias strengthens the same open receiver as a read. */
	public function requireWritableField(receiver:HxExpr, name:String, environment:TyFunctionEnv):Void {
		if (!solver.isSealed())
			switch sourceTerm(receiver, environment) {
				case null:
				case parent:
					solver.field(parent, name, null, true);
			}
	}

	/**
		An assignment to a field of a generic instance binds the instance's open type arguments
		through the declared field type, as Haxe 4.3.7 unifies the value with the field:
		`var box = new Box(); box.items = source.copy();` gives `Box<Int>` (haxe.ds.HashMap.copy).
		Only a conflict-free binding is kept; otherwise the existing assignment checks decide.
	**/
	public function constrainAssignedField(destination:HxExpr, value:HxExpr, valueType:TyType, environment:TyFunctionEnv, index:TyperIndex):Void {
		if (solver.isSealed() || index == null)
			return;
		switch destination {
			case EField(receiver, name):
				final parent:TyInferenceTerm = sourceTerm(receiver, environment) ?? return;
				if (!solver.follow(parent).match(Nominal(_, _)))
					return;
				final candidate = solver.fork();
				final projected:TyInferenceTerm = candidate.field(parent, name,
					(owner, member) -> TyStructuralConstraint.inferredMember(index, owner, member)) ?? return;
				final assigned = sourceTerm(value, environment);
				if (assigned == null && valueType.hasUnknownComponent())
					return;
				final term:TyInferenceTerm = assigned ?? TyInferenceSolver.fromType(valueType);
				if (candidate.constrain(projected, term)
					|| (!valueType.isNullLiteral()
						&& candidate.follow(projected).match(Nullable(_))
						&& candidate.constrainNullableInput(projected, term)))
					solver.commit(candidate);
			case _:
		}
	}

	/** Retain parameter and result terms so replay observes constraints supplied after an earlier body call. */
	public function recordSourceFunction(source:HxExpr, type:TyType, parameters:Array<TySymbol>, ?result:TyInferenceTerm):Void {
		if (solver.isSealed())
			throw "source function signature is absent from sealed inference";
		if (!type.isFunction())
			throw "source function inference requires a callable type";
		if (parameters.length != type.getFunctionArguments().length)
			throw "source function inference requires one binding per parameter";
		final fingerprint = TypedBodyFingerprint.forExpression(source);
		final arguments = [
			for (parameter in parameters) {
				final term = locals.get(parameter.getIdentity().getCanonicalKey());
				term == null ? TyInferenceSolver.fromType(parameter.getType()) : term;
			}
		];
		for (index in 0...sourceFunctions.length)
			if (sourceFunctions[index].source == source) {
				sourceFunctions[index] = {
					source: source,
					fingerprint: fingerprint,
					type: type,
					arguments: arguments,
					result: result == null ? TyInferenceSolver.fromType(type.getFunctionReturn()) : result
				};
				return;
			}
		sourceFunctions.push({
			source: source,
			fingerprint: fingerprint,
			type: type,
			arguments: arguments,
			result: result == null ? TyInferenceSolver.fromType(type.getFunctionReturn()) : result
		});
	}

	/** Exact source occurrence ownership keeps optional selection stable during typed-body replay. */
	public function callbackBinding(callee:HxExpr):Null<TyCallArgumentBinding> {
		for (entry in callbackArguments)
			if (entry.callee == callee)
				return entry.binding;
		return null;
	}

	/**
		Retain a selected callback's slots until all local constraints are complete.
		The contextual preview can include deferred Dynamic defaults, so its types
		are not a final binding. Publication reads the original terms after sealing
		and checks the same slots without repeating optional-argument selection.
	 */
	@:allow(TyCallbackArgumentContext)
	function recordCallbackAlignment(callee:HxExpr, signature:TyCallableSignature, arguments:Array<HxExpr>, types:Array<TyType>,
			slots:Array<TyCallArgumentSlot>, environment:TyFunctionEnv, index:TyperIndex, ?staticClassSources:Array<Bool>):Void {
		if (solver.isSealed())
			throw "callback alignment is absent from sealed inference";
		// A cast result or an open enum default can still be solved by later uses.
		// Rest alignment must not freeze the closure's temporary Unknown payload.
		final original = sourceTerm(callee, environment);
		// An optional argument can route a recursive local call through alignment.
		// Keep its pending return term so replay sees the result selected by the body.
		final pending = original == null ? null : solver.inferredCallResult(original);
		final callable = if (original != null
			&& (solver.isInferredCallableResult(original)
				|| (pending != null && solver.hasOpenFunctionResultOrigin(pending))
				|| Lambda.exists(signature.getParameters(), p -> p.isOptional && TyEnumDefault.isOpen(p.type, index)))) {
			original;
		} else {
			final fnType = signature.getFunctionType();
			fnType.isFunction()
			&& fnType.getFunctionReturn()
				.isUnknown() ? Function(fnType.getFunctionArguments().map(TyInferenceSolver.fromType), solver.freshOpenFunctionResult(),
					fnType) : TyInferenceSolver.fromType(fnType);
		};
		capturedCalls = capturedCalls.filter(call -> call.callee != callee);
		capturedCalls.push({
			callee: callee,
			callable: callable,
			arguments: arguments.copy(),
			terms: [
				for (argument in arguments)
					sourceTerm(switch argument {
						case ECall(EIdent("__hxhx_spread"), [container]): container;
						case _: argument;
					}, environment)
			],
			types: types.copy(),
			index: index,
			selectedSlots: [
				for (slot in slots)
					switch slot {
						case RestElements(sources):
							RestElements(sources.copy());
						case _:
							slot;
					}
			],
			staticClassSources: staticClassSources == null ? null : staticClassSources.copy()
		});
	}

	/** Record an exact selected `using` static function-valued field call so replay never hijacks own fields. */
	public function recordExtensionFieldCall(selection:TyExtensionFieldCallSelection):Void {
		if (solver.isSealed())
			return;
		extensionFieldCalls = extensionFieldCalls.filter(entry -> entry.expression != selection.expression);
		extensionFieldCalls.push(selection);
	}

	/** Retrieve the recorded `using` static function-valued field call for this exact `ECall` expression, if any. */
	public function extensionFieldCall(expression:HxExpr):Null<TyExtensionFieldCallSelection> {
		for (entry in extensionFieldCalls)
			if (entry.expression == expression)
				return entry;
		return null;
	}

	public function new(owner:String) {
		this.owner = owner;
		solver = new TyInferenceSolver(owner);
	}

	/** Sealed replay consumes retained facts and cannot introduce new argument context. */
	public function isSealed():Bool
		return solver.isSealed();

	/** Monotonic binding revision for detecting whether sibling expressions refined inference state. */
	public function solverRevision():Int
		return solver.getBindingRevision() + localBindingRevision;

	/** Record a direct local-symbol type refinement so sibling literal caches do not stay stale. */
	public function noteLocalBindingChange():Void
		localBindingRevision++;

	/** An open container field may need evidence from a method declared later in this class. */
	public var pendingFieldInput(default, null):Bool = false;

	public function notePendingFieldInput():Void
		pendingFieldInput = true;

	/** A returned enum parameter and its peers share one result, even across several returns. */
	public function returnedParameter(terms:Array<TyInferenceTerm>, parameters:Array<TySymbol>, index:TyperIndex):Null<TySymbol> {
		for (parameter in parameters) {
			final term = locals.get(parameter.getIdentity().getCanonicalKey());
			if (term == null || terms.indexOf(term) < 0 || !TyEnumDefault.isOpen(solver.preview(term), index))
				continue;
			bindReturnedInputs(terms, term);
			return parameter;
		}
		return null;
	}

	/** Candidate scoring and sealed publication use the same view of the selected inputs. */
	public function enumSignature(declaration:TyDeclarationInfo, signature:TyFunSig, index:TyperIndex):TyFunSig
		return TyEnumDefault.preview(declaration, signature, index, enumInputs, solver);

	function enumInput(declaration:TyDeclarationInfo, slot:Int, type:TyType):TyInferenceTerm {
		for (input in enumInputs)
			if (input.declaration == declaration && input.slot == slot)
				return input.term;
		final term = TyEnumDefault.reopen(solver, type);
		enumInputs.push({
			declaration: declaration,
			slot: slot,
			type: type,
			term: term
		});
		return term;
	}

	/** Only the selected call links supplied operands. Omitted slots still participate in returned values and captures. */
	public function constrainEnumInputs(declaration:TyDeclarationInfo, signature:TyFunSig, sources:MemberInputSources, actual:Array<TyType>,
			environment:TyFunctionEnv, index:TyperIndex):Bool {
		if (solver.isSealed())
			return true;
		final types = signature.getArgs();
		for (slot in TyEnumDefault.slots(declaration, types, index)) {
			final input = enumInput(declaration, slot, types[slot]);
			switch sources.order.getSlots()[slot] {
				case Supplied(at) if (!actual[at].isNullLiteral() && !actual[at].isDynamic()):
					final supplied = sourceTerm(sources.expressions[at], environment) ?? TyInferenceSolver.fromType(actual[at]);
					if (!solver.constrainNullableInput(input, supplied))
						return false;
				case _:
			}
		}
		return true;
	}

	/** Only a result with the same checked identity can feed its destination back into a default. */
	public function enumDefaultResult(expression:HxExpr, declaration:TyDeclarationInfo, result:TyType):TyType {
		for (input in enumInputs)
			if (input.declaration == declaration && input.type.unwrapNull().getSemanticKey() == result.unwrapNull().getSemanticKey()) {
				final term = result.isNullable() && !input.type.isNullable() ? Nullable(input.term) : input.term;
				if (!solver.isSealed() && occurrence(expression) == null)
					occurrences.push({expression: expression, term: term, sourceFingerprint: TypedBodyFingerprint.exactExpression(expression)});
				return termType(term);
			}
		return result;
	}

	public function publishEnumInputs(inputs:TyMethodInputState):Void {
		for (input in enumInputs)
			inputs.observeEnumInput(input, solver.published(input.term));
	}

	/** Context may have solved only some owner arguments. Substitute fresh variables at the remaining binders. */
	public function enumSingleton(source:HxExpr, field:TyFieldInfo, provider:TyNominalInfo, result:TyType):Void {
		if (occurrence(source) != null)
			return;
		final ids = TyNominalApplication.parameterIds(provider);
		final parts = result.getTypeArguments();
		final bindings = new StringMap<TyInferenceTerm>();
		for (i in 0...ids.length) {
			final id = ids[i];
			final part = i < parts.length ? parts[i] : TyType.unknown();
			bindings.set(id.getCanonicalKey(), TyInferenceSubstitution.project(part, child -> child.isUnknown() ? solver.freshMethodParameter(id) : null));
		}
		occurrences.push({expression: source, term: TyInferenceSubstitution.apply(field.getType(), bindings)});
	}

	/** Keep the default's variables alive when the unannotated input becomes a local binding. */
	public function bindEnumDefault(symbol:TySymbol, source:HxExpr, environment:TyFunctionEnv):Bool {
		final term = sourceTerm(source, environment);
		if (term == null)
			return false;
		final key = symbol.getIdentity().getCanonicalKey();
		final input = locals.get(key);
		if (input != null)
			return solver.constrainNullableInput(input, term);
		locals.set(key, symbol.getType().isNullable() ? Nullable(term) : term);
		return true;
	}

	/** A rest parameter has a known container. Only its omitted element needs a fresh variable. */
	public function registerSourceParameter(symbol:TySymbol, rest:Bool):Void {
		if (locals.exists(symbol.getIdentity().getCanonicalKey()))
			return;
		final fullType = symbol.getType();
		final type = fullType.unwrapNull();
		if (type.isUnknown())
			registerOmittedParameter(symbol);
		else if (rest && type.getNominalIdentity() != null && type.getTypeArguments().length == 1 && type.getTypeArguments()[0].isUnknown())
			locals.set(symbol.getIdentity().getCanonicalKey(), Nominal(type.getNominalIdentity(), [solver.freshOmittedParameter()]));
		else if (fullType.hasUnknownComponent())
			locals.set(symbol.getIdentity().getCanonicalKey(), liftOmittedParameterTerm(fullType));
	}

	function liftOmittedParameterTerm(type:TyType):TyInferenceTerm {
		if (type == null || !type.hasUnknownComponent())
			return TyInferenceSolver.fromType(type);
		if (type.isUnknown())
			return solver.freshOmittedParameter();
		if (type.isNullable())
			return Nullable(liftOmittedParameterTerm(type.unwrapNull()));
		if (type.isFunction())
			return Function(type.getFunctionArguments().map(liftOmittedParameterTerm), liftOmittedParameterTerm(type.getFunctionReturn()), type);
		if (type.isAnonymous())
			return Structure(type.getAnonymousFieldTypes().map(liftOmittedParameterTerm), type);
		final alias = type.getAliasDefinition();
		if (alias != null && type.getTypeArguments().length > 0)
			return Alias(alias, type.getTypeArguments().map(liftOmittedParameterTerm));
		final nominal = type.getNominalIdentity();
		return nominal == null ? Known(type) : Nominal(nominal, type.getTypeArguments().map(liftOmittedParameterTerm));
	}

	/** Register only source arguments whose annotation was omitted, before aliases can capture them. */
	public function registerOmittedParameter(symbol:TySymbol):Void {
		if ((symbol.getKind() != Parameter && symbol.getKind() != LambdaParameter) || !symbol.getType().unwrapNull().isUnknown())
			throw "omitted parameter registration requires an unknown declaration input";
		final key = symbol.getIdentity().getCanonicalKey();
		if (locals.exists(key))
			throw "omitted parameter was registered twice";
		final inferred = solver.freshOmittedParameter();
		locals.set(key, symbol.getType().isNullable() ? TyInferenceTerm.Nullable(inferred) : inferred);
	}

	/**
		Speculative replay shares sealed solutions but owns aliases for its temporary declarations.
		Retained records and nested term arrays are borrowed read-only, as in ordinary
		inference forks. Supported candidate methods replace records or constrain their
		own solver; callers must never edit a term obtained from sourceTerm in place.
	 */
	public function fork():TyFunctionInference {
		final candidate = new TyFunctionInference(owner);
		candidate.solver = solver.isSealed() ? solver : solver.fork();
		candidate.speculativeReplay = solver.isSealed();
		candidate.backendRuntimeTypes = backendRuntimeTypes;
		candidate.occurrences = occurrences.copy();
		candidate.enumInputs = enumInputs.copy();
		candidate.classValueUses = classValueUses.copy();
		candidate.directCalls = directCalls.copy();
		candidate.receiverCalls = receiverCalls.copy();
		candidate.capturedCalls = capturedCalls.copy();
		candidate.extensionFieldCalls = extensionFieldCalls.copy();
		candidate.localGenericCalls = localGenericCalls.copy();
		candidate.sourceGenericSchemes = sourceGenericSchemes.copy();
		for (key => value in localGenericSchemes)
			candidate.localGenericSchemes.set(key, value);
		candidate.callbackArguments = callbackArguments.copy();
		candidate.sourceFunctions = sourceFunctions.copy();
		candidate.iteratorProtocols = iteratorProtocols.copy();
		candidate.extractorExpressions = extractorExpressions.copy();
		candidate.extractorResults = extractorResults;
		candidate.loweredCalls = loweredCalls.copy();
		candidate.genericBuildConstructors = genericBuildConstructors.copy();
		candidate.bindOrdinal = bindOrdinal;
		candidate.indexedAccesses = indexedAccesses.copy();
		candidate.indexedUpdates = indexedUpdates.copy();
		candidate.indexedUpdateOutcomes = indexedUpdateOutcomes.copy();
		candidate.diagnosticProbes = diagnosticProbes.copy();
		candidate.selfResult = selfResult;
		candidate.selfResultBoundFirst = selfResultBoundFirst;
		candidate.activeBoundBeforeReturn = activeBoundBeforeReturn;
		candidate.activeMethodResults = activeMethodResults.copy();
		candidate.valueReturnDepth = valueReturnDepth;
		candidate.localBindingRevision = localBindingRevision;
		for (key => value in locals)
			candidate.locals.set(key, value);
		return candidate;
	}

	function occurrence(expression:HxExpr, ?callDeclarationKey:String):Null<TyInferenceTerm> {
		for (entry in occurrences)
			if (entry.expression == expression && (callDeclarationKey == null || entry.callDeclarationKey == callDeclarationKey)) {
				if (entry.sourceFingerprint != null && entry.sourceFingerprint != TypedBodyFingerprint.exactExpression(expression))
					throw "inferred result source changed during inference";
				return entry.term;
			}
		return null;
	}

	/**
		A call to the method being typed, while its result is still open, returns one result
		variable shared by every such call. Haxe 4.3.7 gives a method without a result annotation
		a monomorph result, and a recursive call returns it, so a use can bind it before any
		`return` does (haxe.ds.BalancedTree.removeLoop: `wrap(removeLoop(...))` with
		`wrap(n:Node)` binds it to Node; the later `return` of `Null<Node>` then unifies).
	 */
	public function selfCallResult(expression:HxExpr):TyType {
		var term = occurrence(expression);
		if (term == null) {
			if (solver.isSealed())
				throw "self-call result is absent from sealed inference";
			if (selfResult == null)
				selfResult = solver.freshSelfCallResult();
			term = selfResult;
			occurrences.push({expression: expression, term: term, sourceFingerprint: TypedBodyFingerprint.exactExpression(expression)});
		}
		return solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	/**
		Allocate an open result variable for a local function whose returns are all `Dynamic`.
		Unlike an unresolved missing fact, this variable may stay open (`?`) at seal unless a
		concrete destination constrains it or an explicit `Dynamic` boundary marks a dynamic use.
	**/
	public function openFunctionResult():TyInferenceTerm
		return solver.freshOpenFunctionResult();

	/** Whether every unsolved leaf in `term` is a settled open function result (`OpenFunctionResult`). */
	public function hasOnlyOpenFunctionResultUnknowns(term:TyInferenceTerm):Bool
		return solver.hasOnlyOpenFunctionResultUnknowns(term);

	/**
		Retain a settled open-function value returned by another method (`()->?`) as an
		`OpenFunctionResult` term so aliases and calls preserve `()->?` during typing while
		allowing backend replay to materialize its runtime `Dynamic` carrier.
	**/
	public function openFunctionValue(expression:HxExpr, type:TyType):TyType {
		var term = occurrence(expression);
		if (term == null) {
			if (solver.isSealed())
				return type;
			term = liftOpenFunctionTerm(type);
			occurrences.push({expression: expression, term: term, sourceFingerprint: TypedBodyFingerprint.exactExpression(expression)});
		}
		return solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	function liftOpenFunctionTerm(type:TyType):TyInferenceTerm {
		if (type == null || !type.hasUnknownComponent())
			return TyInferenceSolver.fromType(type);
		if (type.isUnknown())
			return solver.freshOpenFunctionResult();
		if (type.isNullable()) {
			final inner = type.getNullableInner();
			return inner == null ? TyInferenceSolver.fromType(type) : Nullable(liftOpenFunctionTerm(inner));
		}
		if (type.isFunction())
			return Function(type.getFunctionArguments().map(liftOpenFunctionTerm), liftOpenFunctionTerm(type.getFunctionReturn()), type);
		if (type.isAnonymous())
			return Structure(type.getAnonymousFieldTypes().map(liftOpenFunctionTerm), type);
		final nominal = type.getNominalIdentity();
		if (nominal != null && type.getAliasDefinition() == null && type.getTypeArguments().length > 0)
			return Nominal(nominal, type.getTypeArguments().map(liftOpenFunctionTerm));
		return TyInferenceSolver.fromType(type);
	}

	/**
		A call to an enclosing mutually recursive method whose return type is still open shares one
		result variable across every call to that method in this body. If uses here constrain it to
		a concrete type, the enclosing method observes that bound type before its own first return.
	**/
	public function activeMethodCallResult(expression:HxExpr, declaration:TyDeclarationInfo):TyType {
		var term = occurrence(expression);
		if (term == null) {
			if (solver.isSealed())
				throw "active method call result is absent from sealed inference";
			for (entry in activeMethodResults)
				if (entry.declaration == declaration) {
					term = entry.term;
					break;
				}
			if (term == null) {
				term = solver.freshSelfCallResult();
				activeMethodResults.push({declaration: declaration, term: term});
			}
			occurrences.push({expression: expression, term: term, sourceFingerprint: TypedBodyFingerprint.exactExpression(expression)});
		}
		return solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	/**
		Concrete return types inferred for enclosing active methods before sealing. Reading previews
		prior to `seal()` avoids mistaking a deferred `Dynamic` fallback (e.g. from an unconstrained
		empty container) for a genuine concrete constraint.
	**/
	public function solvedActiveMethodResults():Array<{final declaration:TyDeclarationInfo; final type:TyType;}> {
		final solved = new Array<{final declaration:TyDeclarationInfo; final type:TyType;}>();
		for (entry in activeMethodResults) {
			final preview = solver.preview(entry.term);
			if (!preview.isUnknown() && !preview.hasUnknownComponent())
				solved.push({declaration: entry.declaration, type: preview});
		}
		return solved;
	}

	/** Record, at the first return in typing order, whether a direct or mutually recursive use already bound the result. */
	public function noteReturn(?activeBound:Null<TyType>):Void {
		if (solver.isSealed() || selfResultBoundFirst != null || valueReturnDepth > 0)
			return;
		final selfReady = selfResult != null && !solver.preview(selfResult).hasUnknownComponent();
		final activeReady = activeBound != null && !activeBound.hasUnknownComponent();
		selfResultBoundFirst = selfReady || activeReady;
		if (!selfReady && activeReady)
			activeBoundBeforeReturn = activeBound;
	}

	public function beginValueReturn():Void {
		valueReturnDepth++;
	}

	public function endValueReturn(?activeBound:Null<TyType>):Void {
		if (valueReturnDepth == 0)
			throw "value return ended without a beginning";
		valueReturnDepth--;
		noteReturn(activeBound);
	}

	/** The self- or mutually-recursive result a use bound before the first return; null when a return came first. */
	public function selfBoundResult():Null<TyType> {
		if (selfResultBoundFirst != true)
			return null;
		if (selfResult != null && !solver.preview(selfResult).hasUnknownComponent())
			return solver.preview(selfResult);
		return activeBoundBeforeReturn;
	}

	/** Retain one untyped result across contextual typing, aliases, and sealed body replay. */
	public function untypedResult(expression:HxExpr):TyType {
		var term = occurrence(expression);
		if (term == null) {
			if (solver.isSealed())
				throw "untyped result is absent from sealed inference";
			term = solver.freshUntypedResult();
			occurrences.push({expression: expression, term: term});
		}
		return solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	/** Retain a cast's result through aliases and field requirements without constraining its operand. */
	public function uncheckedCastResult(expression:HxExpr):TyType {
		if (!expression.match(ECast(_, "")))
			throw "unchecked cast inference requires an authored hint-free cast";
		var term = occurrence(expression);
		if (term == null) {
			if (solver.isSealed())
				throw "unchecked cast result is absent from sealed inference";
			term = solver.freshUncheckedCastResult();
			occurrences.push({expression: expression, term: term, sourceFingerprint: TypedBodyFingerprint.exactExpression(expression)});
		}
		return solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	/** Resolve only a cast-owned field; ordinary missing fields gain no call permission. */
	public function isUncheckedCallable(expression:HxExpr, environment:TyFunctionEnv):Bool {
		final term = sourceTerm(expression, environment);
		return term != null && solver.isUncheckedCastResult(term);
	}

	/** Infer an untyped or hint-free cast callable from checked operands without revisiting their expressions. */
	public function constrainInferredCallable(expression:HxExpr, arguments:Array<HxExpr>, actual:Array<TyType>, environment:TyFunctionEnv):Void {
		// An unresolved host name under untyped has no declaration shared by its
		// call occurrences. A stored local or an explicit wrapper does have an
		// inference identity, so its calls must retain one consistent signature.
		function unresolvedHostName(value:HxExpr):Bool {
			return switch value {
				case EIdent(name): environment.resolveSymbol(name) == null;
				case EParenthesized(inner, _) | EPrivateAccess(inner, _): unresolvedHostName(inner);
				case _: false;
			};
		}
		if (unresolvedHostName(expression))
			return;
		final term = sourceTerm(expression, environment);
		if (solver.isSealed() || term == null || !solver.isInferredCallableResult(term) || !solver.preview(term).isUnknown())
			return;
		if (arguments.filter(argument -> argument.match(ECall(EIdent("__hxhx_spread"), [_]))).length > 0)
			return;
		final inputs = [
			for (index in 0...arguments.length) {
				final existing = sourceTerm(arguments[index], environment);
				existing == null ? TyInferenceSolver.fromType(actual[index]) : existing;
			}
		];
		final candidate = solver.fork();
		final result = solver.isUncheckedCastResult(term) ? candidate.freshUncheckedCastResult() : candidate.freshUntypedResult();
		if (!candidate.constrain(term, Function(inputs, result, TyType.functionType(actual, TyType.unknown()))))
			throw "unchecked callable conflicts with its inferred shape";
		solver.commit(candidate);
	}

	/**
		Record a method call on an open variable receiver (e.g. `var f = s -> s.toUpperCase()`),
		linking the receiver's field requirement to a callable term whose return variable owns this call's
		result. When a later call constrains `s` to `String`, the solver discharges `toUpperCase` and
		binds the return variable to `String`.
	**/
	public function inferOpenFieldCall(callExpr:HxExpr, callee:HxExpr, arguments:Array<HxExpr>, actual:Array<TyType>, environment:TyFunctionEnv):Null<TyType> {
		final existing = occurrence(callExpr);
		if (existing != null)
			return solver.isSealed() ? publishTerm(existing) : solver.preview(existing);
		if (solver.isSealed())
			return null;
		final fieldTerm = sourceTerm(callee, environment);
		if (fieldTerm == null || !solver.follow(fieldTerm).match(Variable(_)))
			return null;
		if (arguments.filter(argument -> argument.match(ECall(EIdent("__hxhx_spread"), [_]))).length > 0)
			return null;
		final inputs = [
			for (index in 0...arguments.length) {
				final argTerm = sourceTerm(arguments[index], environment);
				argTerm == null ? TyInferenceSolver.fromType(actual[index]) : argTerm;
			}
		];
		final candidate = solver.fork();
		final result = candidate.freshOpenFunctionResult();
		if (!candidate.constrain(fieldTerm, Function(inputs, result, TyType.functionType(actual, TyType.unknown()))))
			return null;
		solver.commit(candidate);
		occurrences.push({expression: callExpr, term: result});
		return solver.preview(result);
	}

	/** Query the sealed input origin, including retained aliases, without inventing evidence for an arbitrary Unknown value. */
	public function isUnresolvedInput(expression:HxExpr, environment:TyFunctionEnv):Bool {
		if (!solver.isSealed())
			return false;
		final term = sourceTerm(expression, environment);
		return term != null && solver.isUnresolvedInput(term);
	}

	/** Resolve initializer provenance before its new local becomes visible. */
	public function sourceTerm(expression:HxExpr, environment:TyFunctionEnv):Null<TyInferenceTerm> {
		for (entry in classValueUses)
			if (entry.expression == expression) {
				if (entry.sourceKey != classValueSourceKey(expression, environment))
					throw "class-value use changed its lexical declaration";
				if (entry.sourceFingerprint != TypedBodyFingerprint.exactExpression(expression))
					throw "class-value source changed during inference";
				return entry.term;
			}
		return switch expression {
			case ESourceFunction(_, _, _, _):
				var term:Null<TyInferenceTerm> = null;
				for (entry in sourceFunctions)
					if (entry.source == expression) {
						if (entry.fingerprint != TypedBodyFingerprint.forExpression(expression))
							throw "source function changed during inference";
						final parameters = entry.type.getFunctionParameters();
						final arguments = [
							for (index in 0...entry.arguments.length)
								callableArgument(parameters[index], entry.arguments[index])
						];
						term = Function(arguments, entry.result, entry.type);
						break;
					}
				term;
			case ECall(callee, _):
				final recorded = occurrence(expression);
				// A structural receiver can retain an earlier inference term.
				// Its method signature still contains the declaration's binders.
				// Keep the instantiated call result instead of projecting those binders.
				if (recorded != null || localGenericCallType(expression) != null)
					return recorded;
				final callable = sourceTerm(callee, environment);
				callable == null ? null : solver.inferredCallResult(callable);
			case EParenthesized(inner, _) | EPrivateAccess(inner, _): sourceTerm(inner, environment);
			case EIdent(name):
				final symbol = environment.resolveSymbol(name);
				if (symbol == null) {
					occurrence(expression);
				} else {
					final found = locals.get(symbol.getIdentity().getCanonicalKey());
					found != null ? found : localGenericScheme(symbol) != null ? occurrence(expression) : null;
				}
			case EField(receiver, name):
				final parent = sourceTerm(receiver, environment);
				final projected = parent == null ? null : solver.field(parent, name);
				projected == null ? occurrence(expression) : projected;
			case _: occurrence(expression);
		};
	}

	/**
		A bare null initializer gives its local a fresh nullable type. Returning that local from a
		closure shares the same variable, so a typed use of the call can refine both results.
		ENull is a singleton, so recording it as an expression would link unrelated declarations.

		An object literal's own term, built from its field values' terms: an omitted input keeps its
		variable, and an empty array keeps its element variable. Haxe 4.3.7 gives the literal's
		structure those same monomorphs, so a later use of the value binds them: after
		`var e = null; e = {b: p};`, `return e` as `Pair` gives the omitted `p` the type `String`
		(haxe.macro.MacroStringTools.toFieldExpr). The term is recorded once for the expression,
		so replay reads the same term. Null when no field value keeps a term: such a literal keeps
		its ordinary checks.
	**/
	public function literalTerm(expression:HxExpr, type:TyType, environment:TyFunctionEnv):Null<TyInferenceTerm> {
		return switch expression {
			case EParenthesized(inner, _): literalTerm(inner, type, environment);
			case ENull if (type.isNullLiteral() && !solver.isSealed()): Nullable(solver.freshNullLiteralValue());
			case EAnon(_, _) if (type.isAnonymous()):
				final recorded = occurrence(expression);
				if (recorded != null || solver.isSealed())
					return recorded;
				final term = buildLiteralTerm(expression, type, environment);
				if (term != null)
					occurrences.push({expression: expression, term: term});
				term;
			case _: null;
		};
	}

	/**
		An open callback result can refer to its input, as in x -> [x].
		Keep the element variable so each conversion can test both sides together.
	**/
	public function callbackLiteralTerm(expression:HxExpr, type:TyType, environment:TyFunctionEnv):Null<TyInferenceTerm> {
		if (type.isAnonymous())
			return literalTerm(expression, type, environment);
		return switch expression {
			case EParenthesized(inner, _): callbackLiteralTerm(inner, type, environment);
			case EArrayDecl(elements) if (type.hasUnknownComponent() && !solver.isSealed()):
				final array = type.getNominalIdentity() ?? return null;
				if (array.getCanonicalName() != "Array" || elements.length == 0)
					return null;
				final first = sourceTerm(elements[0], environment) ?? return null;
				if (elements.length > 1) {
					// Bind all open elements together or leave the literal unchanged.
					final candidate = solver.fork();
					for (i in 1...elements.length) {
						final term = sourceTerm(elements[i], environment) ?? return null;
						if (!candidate.constrain(first, term))
							return null;
					}
					solver.commit(candidate);
				}
				Nominal(array, [first]);
			case _: null;
		};
	}

	/** Build a structural term from an object literal's existing field terms without registering an occurrence. */
	function buildLiteralTerm(expression:HxExpr, type:TyType, environment:TyFunctionEnv, ?targetSolver:TyInferenceSolver):Null<TyInferenceTerm> {
		final activeSolver = targetSolver == null ? solver : targetSolver;
		return switch expression {
			case EParenthesized(inner, _): buildLiteralTerm(inner, type, environment, activeSolver);
			case EAnon(names, values) if (type.isAnonymous()):
				final fields = type.getAnonymousFields();
				final retained = [
					for (field in fields) {
						final at = names.indexOf(field.name);
						final value = at < 0 ? null : values[at];
						final term = value == null ? null : sourceTerm(value, environment);
						term != null
					|| value == null ? term : buildLiteralTerm(value, field.type.unwrapNull(), environment, activeSolver);
					}
				];
				if (retained.filter(term -> term != null).length == 0)
					return null;
				// Haxe 4.3.7 types a `null` field value as `Null<?>`, so it can still meet `Null<String>`.
				Structure([
					for (index in 0...fields.length)
						retained[index] != null ? retained[index] : fields[index].type.isNullLiteral() ? Nullable(activeSolver.freshNullLiteralValue()) : TyInferenceSolver.fromType(fields[index].type)
				], type);
			case _: null;
		};
	}

	/** Class aliases keep their declaration scheme; only this exact contextual use owns fresh variables. */
	function classValueTerm(expression:HxExpr, scheme:TyClassValueScheme, environment:TyFunctionEnv):TyInferenceTerm {
		for (entry in classValueUses)
			if (entry.expression == expression && entry.schemeKey != scheme.getSemanticKey())
				throw "class-value use changed its generic declaration";
		final existing = sourceTerm(expression, environment);
		if (existing != null)
			return existing;
		if (solver.isSealed())
			throw "class-value application is absent from sealed inference";
		final arguments = [for (_ in scheme.getParameters()) solver.freshClassValueArgument()];
		final term = Nominal(new TyNominalTypeId("Class"), [Nominal(scheme.getIdentity(), arguments)]);
		classValueUses.push({
			expression: expression,
			term: term,
			sourceFingerprint: TypedBodyFingerprint.exactExpression(expression),
			sourceKey: classValueSourceKey(expression, environment),
			schemeKey: scheme.getSemanticKey()
		});
		return term;
	}

	static function classValueSourceKey(expression:HxExpr, environment:TyFunctionEnv):String {
		return switch expression {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _): classValueSourceKey(inner, environment);
			case EIdent(name):
				final symbol = environment.resolveSymbol(name);
				symbol == null ? "literal" : symbol.getIdentity().getCanonicalKey() + ":" + symbol.getType().getSemanticKey();
			case _: "literal";
		};
	}

	/**
		Written type arguments remain authoritative; only genuinely omitted arguments allocate variables.
		A bare nominal path omits every owner argument. A bare generic alias such as
		`new Map()` instead names its own binders in `omittedAliasParameters`: the
		alias body may place them anywhere in the target, so each binder becomes one
		variable shared by all of its occurrences in this constructor term.
	 */
	public function construct(expression:HxExpr, type:TyType, arity:Int, ?omittedAliasParameters:Array<TyTypeParameterId>,
			?argumentBounds:Array<Null<TyType>>):TyType {
		final omittedAlias = omittedAliasParameters != null && omittedAliasParameters.length > 0;
		if (!omittedAlias && (arity == 0 || type.getTypeArguments().length > 0 || type.getNominalIdentity() == null))
			return type;
		var term = occurrence(expression);
		if (term == null) {
			if (solver.isSealed())
				throw "constructor occurrence is absent from sealed inference";
			term = omittedAlias ? instantiate(type, omittedAliasParameters, _ -> solver.freshConstructorArgument(null)) : Nominal(type.getNominalIdentity(), [
				for (slot in 0...arity)
					solver.freshConstructorArgument(argumentBounds != null && slot < argumentBounds.length ? argumentBounds[slot] : null)
			]);
			occurrences.push({expression: expression, term: term});
		}
		return solver.isSealed() ? solver.requireSolved(term) : solver.preview(term);
	}

	/** Retain a checked collection's complete context for replay that has no enclosing parameter.
		An existing occurrence stays authoritative; ordinary constraint typing must reconcile it. */
	public function contextualCollection(expression:HxExpr, type:TyType):TyType {
		var term = occurrence(expression);
		if (term == null) {
			if (solver.isSealed())
				throw "contextual collection occurrence is absent from sealed inference";
			term = TyInferenceSolver.fromType(type);
			occurrences.push({expression: expression, term: term});
		}
		return solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	/** Empty and null-only arrays retain an element variable shared by later aliases and uses. */
	public function inferredArray(expression:HxExpr, identity:TyNominalTypeId, nullableElement:Bool = false):TyType {
		var term = occurrence(expression);
		if (term == null) {
			if (solver.isSealed())
				throw "empty array occurrence is absent from sealed inference";
			final element = solver.freshEmptyArrayElement();
			term = Nominal(identity, [nullableElement ? Nullable(element) : element]);
			occurrences.push({expression: expression, term: term});
		}
		return solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	/**
		An expression block returns the last reachable value. Keep its open
		element variable while the block's locals still refer to their own
		declarations. Looking up an identifier after scope exit can select an
		unrelated outer local. Replay reads the recorded term without rebinding.
	 */
	public function retainBlockResult(block:HxExpr, value:HxExpr, type:TyType, environment:TyFunctionEnv):Void {
		if (solver.isSealed() || !type.hasUnknownComponent() || type.isNoNormalCompletion() || occurrence(block) != null)
			return;
		final term = sourceTerm(value, environment);
		if (term != null && solver.preview(term).getSemanticKey() == type.getSemanticKey())
			occurrences.push({expression: block, term: term, sourceFingerprint: TypedBodyFingerprint.exactExpression(block)});
	}

	/**
		An object literal can contain open elements, as in `{items: []}`.
		Only commit their solutions if every field agrees with the complete
		branch. A width join or incompatible sibling leaves the original terms
		for ordinary conditional typing.
	 */
	public function joinLiteralBranch(expression:HxExpr, type:TyType, peer:TyType, environment:TyFunctionEnv):Bool {
		if (solver.isSealed() || !type.isAnonymous() || type.isNullable() || !type.hasUnknownComponent() || !peer.isAnonymous() || peer.isNullable()
			|| peer.hasUnknownComponent())
			return false;
		final candidate = solver.fork();
		final existing = occurrence(expression);
		final term = existing == null ? buildLiteralTerm(expression, type, environment, candidate) : existing;
		if (term == null
			|| !candidate.constrain(term, TyInferenceSolver.fromType(peer))
			|| !TyAliasEquivalence.equivalentTypes(candidate.preview(term), peer))
			return false;
		solver.commit(candidate);
		if (existing == null)
			occurrences.push({expression: expression, term: term, sourceFingerprint: TypedBodyFingerprint.exactExpression(expression)});
		return true;
	}

	/**
		Join a retained incomplete Array with a checked complete Array branch.
		The conditional and its aliases keep the original element variable. A failed
		constraint changes neither branch; replay only reads an earlier occurrence.
	 */
	public function conditionalArrayResult(expression:HxExpr, leftType:TyType, leftTerm:Null<TyInferenceTerm>, rightType:TyType,
			rightTerm:Null<TyInferenceTerm>, index:TyperIndex):Null<TyType> {
		final retained = occurrence(expression);
		if (retained != null)
			return solver.isSealed() ? publishTerm(retained) : solver.preview(retained);
		if (solver.isSealed() || index == null)
			return null;
		final left = TyAliasExpansion.revealNonNullable(leftType);
		final right = TyAliasExpansion.revealNonNullable(rightType);
		final array = index.getByFullName("Array");
		if (!Std.isOfType(array, TyClassInfo)
			|| left.getNominalIdentity() == null
			|| right.getNominalIdentity() == null
			|| !left.getNominalIdentity().equals(array.getIdentity())
			|| !right.getNominalIdentity().equals(array.getIdentity())
			|| left.getTypeArguments().length != 1
			|| right.getTypeArguments().length != 1
			|| left.hasUnknownComponent() == right.hasUnknownComponent())
			return null;
		function agrees(type:TyType, term:Null<TyInferenceTerm>):Bool {
			if (term == null)
				return true;
			final preview = solver.preview(term);
			return type.getSemanticKey() == preview.getSemanticKey() || TyAliasEquivalence.equivalentTypes(type, preview);
		}
		if (!agrees(leftType, leftTerm) || !agrees(rightType, rightTerm))
			return null;
		final incomplete = left.hasUnknownComponent() ? leftTerm : rightTerm;
		final original = switch incomplete {
			case Nominal(identity, [_]) if (identity.equals(array.getIdentity())): incomplete;
			case _: return null;
		};
		final completeType = left.hasUnknownComponent() ? right : left;
		final peer = left.hasUnknownComponent() ? rightType : leftType;
		final nullable = TyAliasExpansion.reveal(peer).isNullable();
		final completeTerm = (left.hasUnknownComponent() ? rightTerm : leftTerm) ?? TyInferenceSolver.fromType(completeType);
		final fingerprint = TypedBodyFingerprint.exactExpression(expression);
		final candidate = solver.fork();
		final target = nonNullableReceiver(candidate.follow(completeTerm));
		if (!TyStructuralConstraint.constrainTerms(index, candidate, original, target))
			return null;
		final result = candidate.preview(original);
		if (result.hasUnknownComponent() || !TyAliasEquivalence.equivalentTypes(result, completeType))
			return null;
		solver.commit(candidate);
		// The empty literal is always non-null when evaluated.
		// Wrap only the joined occurrence so aliases of [] keep their original type.
		occurrences.push({expression: expression, term: nullable ? Nullable(original) : original, sourceFingerprint: fingerprint});
		return nullable ? TyType.nullable(result) : result;
	}

	/**
		A switch expression whose branches are arrays can mix complete arrays with empty literals,
		as in `switch (name) { case "a": ["x"]; default: []; }`. Haxe 4.3.7 gives the whole switch the
		complete element type. Constrain every incomplete branch's own array term to the one complete
		type all other branches agree on, and commit only when every branch accepts it. The solved
		literal terms keep the result for sealed replay. Returns null when this rule does not apply.
	 */
	public function completeArrayBranches(types:Array<TyType>, terms:Array<Null<TyInferenceTerm>>, index:TyperIndex):Null<TyType> {
		if (solver.isSealed() || index == null || types.length < 2 || types.length != terms.length)
			return null;
		final array = index.getByFullName("Array");
		if (!Std.isOfType(array, TyClassInfo))
			return null;
		var complete:Null<TyType> = null;
		var nullable = false;
		final incomplete = new Array<TyInferenceTerm>();
		for (branch in 0...types.length) {
			final type = TyAliasExpansion.revealNonNullable(types[branch]);
			if (type.isNoNormalCompletion())
				continue;
			nullable = nullable || TyAliasExpansion.reveal(types[branch]).isNullable();
			if (type.getNominalIdentity() == null
				|| !type.getNominalIdentity().equals(array.getIdentity())
				|| type.getTypeArguments().length != 1)
				return null;
			if (!type.hasUnknownComponent()) {
				if (complete == null)
					complete = type;
				else if (complete.getSemanticKey() != type.getSemanticKey() && !TyAliasEquivalence.equivalentTypes(complete, type))
					return null;
				continue;
			}
			switch terms[branch] {
				case Nominal(identity, [_]) if (identity.equals(array.getIdentity())):
					incomplete.push(terms[branch]);
				case _:
					return null;
			}
		}
		final completeType = complete ?? return null;
		if (incomplete.length == 0)
			return null;
		final candidate = solver.fork();
		for (term in incomplete) {
			if (!TyStructuralConstraint.constrainTerms(index, candidate, term, TyInferenceSolver.fromType(completeType)))
				return null;
			final result = candidate.preview(term);
			if (result.hasUnknownComponent() || !TyAliasEquivalence.equivalentTypes(result, completeType))
				return null;
		}
		solver.commit(candidate);
		return nullable ? TyType.nullable(completeType) : completeType;
	}

	/**
		A callback whose untyped inputs only carry field requirements, as in
		`Lambda.exists(headers, function(h) return h.name == "x")`, has no closed input type yet.
		For candidate scoring and generic binding, show those inputs as unknown, so the binding
		comes from the other arguments (Haxe 4.3.7; sys.Http). The selected parameter type later
		constrains the callback's own terms, where the solver checks the field requirements.
		Returns null when no input is open.
	 */
	public function openCallbackInputs(expression:HxExpr, type:TyType, ?environment:TyFunctionEnv):Null<TyType> {
		// Read-only: sealed replay must select the same candidate as the first traversal.
		if (type == null || !type.isFunction())
			return null;
		function openFromTerms(argumentTerms:Array<TyInferenceTerm>):Null<TyType> {
			final parameters = type.getFunctionArguments();
			if (parameters.length != argumentTerms.length)
				return null;
			var changed = false;
			final opened = new Array<TyType>();
			for (index in 0...parameters.length) {
				final open = switch solver.follow(argumentTerms[index]) {
					case Variable(_): true;
					case Nullable(inner): solver.follow(inner).match(Variable(_));
					case _: false;
				};
				changed = changed || open;
				opened.push(open ? TyType.unknown() : parameters[index]);
			}
			return changed ? type.withFunctionTypes(opened, type.getFunctionReturn()) : null;
		}
		for (entry in sourceFunctions)
			if (entry.source == expression)
				return openFromTerms(entry.arguments);
		if (environment != null) {
			final term = sourceTerm(expression, environment);
			if (term != null)
				switch solver.follow(term) {
					case Function(arguments, _, _):
						return openFromTerms(arguments);
					case _:
				}
		}
		return null;
	}

	/**
		True when `expression` is backed by an open inference variable whose current preview is an
		anonymous structure synthesized solely from field requirements (e.g. an unannotated recursive
		function parameter `e` after reading `e.expr`), rather than a closed structural literal.
	**/
	public function isOpenStructuralVariable(expression:HxExpr, type:TyType, environment:TyFunctionEnv):Bool {
		if (type == null || !type.unwrapNull().isAnonymous() || environment == null)
			return false;
		final term = sourceTerm(expression, environment);
		if (term == null)
			return false;
		return switch solver.follow(term) {
			case Variable(_): true;
			case Nullable(inner): solver.follow(inner).match(Variable(_));
			case _: false;
		};
	}

	/** Record a named generic local function's polymorphic scheme for per-call instantiation and replay. */
	public function setLocalGenericScheme(scheme:TyLocalGenericScheme, ?source:HxExpr):Void {
		if (solver.isSealed() || scheme == null)
			return;
		localGenericSchemes.set(scheme.getSymbolKey(), scheme);
		if (source != null) {
			for (index in 0...sourceGenericSchemes.length)
				if (sourceGenericSchemes[index].source == source) {
					sourceGenericSchemes[index] = {source: source, scheme: scheme};
					return;
				}
			sourceGenericSchemes.push({source: source, scheme: scheme});
		}
	}

	/**
		Bind a speculative/replay copy's re-declared `NamedFunction` symbol to the exact
		`TyLocalGenericScheme` recorded for `source`. Keeps shadowing exact even when
		`copyForInference()` assigns a fresh local ordinal to the re-declared symbol.
	**/
	public function bindReplayLocalGenericScheme(symbol:Null<TySymbol>, source:Null<HxExpr>):Void {
		if (symbol == null || source == null)
			return;
		for (entry in sourceGenericSchemes)
			if (entry.source == source) {
				localGenericSchemes.set(symbol.getIdentity().getCanonicalKey(), entry.scheme);
				return;
			}
	}

	/** Look up the polymorphic scheme of a lexical local symbol, or null for non-generic locals. */
	public function localGenericScheme(symbol:Null<TySymbol>):Null<TyLocalGenericScheme> {
		if (symbol == null)
			return null;
		return localGenericSchemes.get(symbol.getIdentity().getCanonicalKey());
	}

	/** Each open binder shares one variable with its result, including through local aliases. */
	public function recordLocalGenericCall(expression:HxExpr, callable:TyType, open:Array<TyTypeParameterId>, arguments:Array<HxExpr>, actual:Array<TyType>,
			scope:TyFunctionEnv, index:TyperIndex):TyType {
		if (solver.isSealed())
			return localResult(callable);
		for (index in 0...localGenericCalls.length) {
			final entry = localGenericCalls[index];
			if (entry.expression != expression)
				continue;
			if (entry.term != null)
				return localResult(solver.preview(entry.term ?? throw "missing local call term"));
			localGenericCalls[index] = {expression: expression, callable: callable};
			return localResult(callable);
		}
		if (open.length == 0) {
			localGenericCalls.push({expression: expression, callable: callable});
			return localResult(callable);
		}
		final term = instantiate(callable, open, solver.freshMethodParameter);
		localGenericCalls.push({expression: expression, callable: callable, term: term});
		return switch term {
			case Function(parameters, result, _):
				// A literal such as [null] owns its own element variable. Link it
				// before either the operand or the result is published.
				for (slot in 0...arguments.length) {
					if (slot >= parameters.length)
						continue;
					final wanted = solver.preview(parameters[slot]);
					if (!wanted.hasUnknownComponent())
						continue;
					final source:TyInferenceTerm = sourceTerm(arguments[slot], scope) ?? buildLiteralTerm(arguments[slot], actual[slot], scope) ?? continue;
					if (!solver.preview(source).hasUnknownComponent())
						continue;
					final expected = switch solver.follow(parameters[slot]) {
						case Nullable(inner) if (!solver.follow(source).match(Nullable(_))): inner;
						case other: other;
					};
					if (!TyDirectGenericCallConstraints.constrainOpen(index, solver, source, expected, wanted))
						throw "conflicting open local generic argument";
				}
				occurrences.push({expression: expression, term: result});
				solver.preview(result);
			case _: throw "generic local requires a callable";
		};
	}

	public static function localResult(callable:TyType):TyType {
		return callable.getFunctionReturn() ?? throw "generic local requires a result";
	}

	/** Look up the call-site instantiated callable type for a direct local generic function call. */
	public function localGenericCallType(expression:HxExpr):Null<TyType> {
		if (expression == null)
			return null;
		for (entry in localGenericCalls)
			if (entry.expression == expression) {
				final term:TyInferenceTerm = entry.term ?? return entry.callable;
				return solver.isSealed() ? publishTerm(term) : solver.preview(term);
			}
		return null;
	}

	/** Each generic method capture owns fresh variables; aliases keep the same function term. */
	public function captureMethod(expression:HxExpr, type:TyType, parameters:Array<TyTypeParameterId>, signature:TyFunSig, isLocalGenericCapture:Bool = false,
			?declaration:TyDeclarationInfo, ?index:TyperIndex):TyType {
		final arguments = type.getFunctionArguments();
		final slots = TyEnumDefault.slots(declaration, arguments, index);
		if (parameters.length == 0 && slots.length == 0)
			return type;
		var captured = occurrence(expression);
		if (captured == null) {
			if (solver.isSealed())
				throw "method capture is absent from sealed inference in " + owner + " for " + signature.getName();
			for (slot in slots)
				enumInput(declaration, slot, arguments[slot]);
			captured = slots.length == 0 ? instantiateMethod(type, parameters) : instantiate(type, parameters, solver.freshMethodParameter, true, true);
			occurrences.push({
				expression: expression,
				term: captured,
				methodSignature: signature,
				isLocalGenericCapture: isLocalGenericCapture
			});
		}
		return solver.isSealed() ? publishTerm(captured) : solver.preview(captured);
	}

	/**
		Bind an instance method closure read (`var f = a.push;`) to an open generic receiver's
		own inference variables (including through inheritance and parameterized typedef aliases)
		so calling `f(x)` constrains the receiver (e.g. `Array<Int>`, `Sub<Int>`). When the
		method also declares its own type parameters, allocate fresh method binders in the same
		pass so receiver and method variables stay coupled.
	**/
	public function captureReceiverMethod(expression:HxExpr, receiver:HxExpr, owner:TyNominalInfo, declaration:TyDeclarationInfo, environment:TyFunctionEnv,
			index:TyperIndex):Null<TyType> {
		var captured = occurrence(expression);
		if (captured != null)
			return solver.isSealed() ? publishTerm(captured) : solver.preview(captured);
		if (solver.isSealed())
			return null;
		final receiverTerm = sourceTerm(receiver, environment);
		if (receiverTerm == null)
			return null;
		final baseReceiver = unfoldReceiverTerm(receiverTerm);
		final ownerParameters = TyNominalApplication.parameterIds(owner);
		if (ownerParameters.length == 0)
			return null;
		final ownerTarget = TyType.nominal(owner.getIdentity(), ownerParameters.map(TyType.typeParameter));
		final projected = TyInferenceNominalContext.view(index, baseReceiver, ownerTarget);
		final receiverArgs = switch projected {
			case Nominal(identity, arguments) if (identity.equals(owner.getIdentity())): arguments;
			case _: null;
		};
		if (receiverArgs == null || receiverArgs.length != ownerParameters.length)
			return null;
		final bindings = new StringMap<TyInferenceTerm>();
		for (idx in 0...ownerParameters.length)
			bindings.set(ownerParameters[idx].getCanonicalKey(), receiverArgs[idx]);
		for (methodParam in declaration.getTypeParameterIds()) {
			final key = methodParam.getCanonicalKey();
			if (!bindings.exists(key))
				bindings.set(key, solver.freshMethodParameter(methodParam));
		}
		final signature = index == null ? declaration.getSignature() : index.getMethodBodyResults().signature(declaration);
		final callable = TyCallableSignature.fromDeclaration(declaration, signature).getFunctionType();
		function substituteTerm(type:TyType):TyInferenceTerm {
			if (type.isUnknown())
				return solver.freshOpenFunctionResult();
			return TyInferenceSubstitution.apply(type, bindings);
		}
		final arguments = [
			for (argumentType in callable.getFunctionArguments())
				substituteTerm(argumentType)
		];
		final result = substituteTerm(callable.getFunctionReturn());
		captured = Function(arguments, result, callable);
		occurrences.push({
			expression: expression,
			term: captured,
			methodSignature: signature
		});
		return solver.preview(captured);
	}

	function unfoldReceiverTerm(term:TyInferenceTerm, depth:Int = 0):TyInferenceTerm {
		if (depth > 8)
			return term;
		final current = solver.follow(nonNullableReceiver(solver.follow(term)));
		return switch current {
			case Alias(definition, arguments) if (definition.getParameterIds().length == arguments.length):
				final bindings = new StringMap<TyInferenceTerm>();
				final params = definition.getParameterIds();
				for (idx in 0...params.length)
					bindings.set(params[idx].getCanonicalKey(), arguments[idx]);
				unfoldReceiverTerm(TyInferenceSubstitution.apply(definition.getBody(), bindings), depth + 1);
			case _: current;
		};
	}

	/** Allocate only binders still present in the applied callable, sharing each binder inside this one occurrence. */
	function instantiateMethod(type:TyType, parameters:Array<TyTypeParameterId>):TyInferenceTerm
		return instantiate(type, parameters, solver.freshMethodParameter, true);

	/** Replace each listed binder with one allocated term shared by all of its occurrences in `type`. */
	function instantiate(type:TyType, parameters:Array<TyTypeParameterId>, allocate:TyTypeParameterId->TyInferenceTerm, liftUnknowns:Bool = false,
			reopenDefaults:Bool = false):TyInferenceTerm {
		final bindings = new StringMap<TyInferenceTerm>();
		return TyInferenceSubstitution.project(type, value -> {
			if (reopenDefaults && value.isOpenMethodParameter()) {
				final id = value.getOpenMethodParameterIdentity();
				return id == null ? null : solver.reopenParameter(id);
			}
			if (liftUnknowns && value.isUnknown())
				return solver.freshOpenFunctionResult();
			final identity = value.getTypeParameterIdentity();
			if (identity != null)
				for (parameter in parameters)
					if (parameter.equals(identity)) {
						final key = parameter.getCanonicalKey();
						if (!bindings.exists(key))
							bindings.set(key, allocate(parameter));
						return bindings.get(key);
					}
			return null;
		});
	}

	/** Register a selected call once; result annotations and later local uses constrain its same result term. */
	public function inferDirectCall(input:{
		expression:HxExpr,
		declaration:TyDeclarationInfo,
		callable:TyType,
		signature:TyFunSig,
		order:TyMethodArgumentOrder,
		arguments:Array<HxExpr>,
		actual:Array<TyType>,
		environment:TyFunctionEnv,
		index:TyperIndex,
		accepts:(TyType, TyType) -> Bool,
		?acceptsAt:(Int, TyType, TyType) -> Bool
	}):TyType {
		final expression = input.expression;
		final declaration = input.declaration;
		if (directCallType(expression, declaration) == null) {
			if (solver.isSealed())
				throw "direct generic call is absent from sealed inference";
			final candidate = fork();
			final instantiated = candidate.instantiateMethod(input.callable, declaration.getTypeParameterIds());
			if (input.arguments.length != input.actual.length)
				throw "direct generic call requires one type per source operand";
			final terms = [
				for (offset in 0...input.arguments.length) {
					final argument = input.arguments[offset];
					var term = candidate.sourceTerm(switch argument {
						case ECall(EIdent("__hxhx_spread"), [container]): container;
						case _: argument;
					}, input.environment);
					final actual = input.actual[offset];
					final scheme = actual.getClassValueScheme();
					final parameter = input.callable.getFunctionArguments()[input.order.parameterIndex(offset)].unwrapNull();
					final parameterIdentity = parameter.getTypeParameterIdentity();
					final expectsClass = (parameter.getNominalIdentity() != null
						&& parameter.getNominalIdentity().getCanonicalName() == "Class")
						|| (parameterIdentity != null && [
							for (i in 0...offset)
								if (input.actual[i].unwrapNull().getNominalIdentity() != null
									&& input.actual[i].unwrapNull().getNominalIdentity().getCanonicalName() == "Class") {
									final priorParameter = input.callable.getFunctionArguments()[input.order.parameterIndex(i)].unwrapNull();
									final priorIdentity = priorParameter.getTypeParameterIdentity();
									priorIdentity != null
									&& priorIdentity.equals(parameterIdentity);
								}].indexOf(true) >= 0);
					if (term == null && scheme != null && expectsClass) term = candidate.classValueTerm(argument, scheme, input.environment);
					if (term == null && actual.isAnonymous() && actual.hasUnknownComponent()) term = candidate.buildLiteralTerm(argument, actual,
						input.environment);
					// Ordinary written values need no inference occurrence, but their
					// known types still constrain the selected method's parameters.
					term == null
				&& !actual.hasUnknownComponent() ? TyInferenceSolver.fromType(actual) : term;
				}
			];
			if (!TyDirectGenericCallConstraints.constrain({
				solver: candidate.solver,
				callable: instantiated,
				signature: input.signature,
				order: input.order,
				arguments: input.arguments,
				terms: terms,
				index: input.index,
				accepts: input.accepts,
				acceptsAt: input.acceptsAt
			}))
				throw "selected direct generic call has conflicting operand constraints";
			switch instantiated {
				case Function(arguments, result, shape):
					solver.commit(candidate.solver);
					classValueUses = candidate.classValueUses;
					// A receiver-owned result must stay linked through generic call publication.
					final retained = declaration.getIsStatic() ? null : occurrence(expression, declaration.getIdentity().getCanonicalKey());
					final callable = retained == null ? instantiated : Function(arguments, retained, shape);
					directCalls.push({expression: expression, declaration: declaration, callable: callable});
					if (retained == null)
						occurrences.push({expression: expression, term: result});
				case _:
					throw "direct generic call requires a callable type";
			}
		}
		return directCallType(expression, declaration).getFunctionReturn();
	}

	/** Replay must read the exact selected declaration's solved callable rather than re-infer null arguments. */
	public function directCallType(expression:HxExpr, declaration:TyDeclarationInfo):Null<TyType> {
		for (entry in directCalls)
			if (entry.expression == expression) {
				if (entry.declaration.getIdentity().getCanonicalKey() != declaration.getIdentity().getCanonicalKey())
					throw "direct generic call changed its selected declaration";
				if (!solver.isSealed())
					return solver.preview(entry.callable);
				try {
					// The receiver can contribute an open input to a callback even
					// after every required variable has been solved at seal.
					return publishTerm(entry.callable);
				} catch (message:String) {
					throw message + " while replaying " + declaration.getIdentity().getCanonicalKey() + " in " + owner;
				}
			}
		return null;
	}

	/** Argument constraints apply to the captured function, so later calls and aliases see the same solution. */
	public function callCaptured(callee:HxExpr, arguments:Array<HxExpr>, actual:Array<TyType>, environment:TyFunctionEnv, ctx:TyperContext, pos:HxPos,
			accepts:(TyType, TyType) -> Bool):Null<TyType> {
		final index = ctx.getIndex();
		final captured = sourceTerm(callee, environment);
		if (captured == null)
			return null;
		// Aliases retain this exact term, including the selected declaration's
		// omission rules, even after inference has solved its parameter types.
		var signature:Null<TyFunSig> = null;
		var localGenericCapture = false;
		for (entry in occurrences)
			if (entry.term == captured && entry.methodSignature != null) {
				signature = entry.methodSignature;
				localGenericCapture = entry.isLocalGenericCapture == true;
				break;
			}
		final optional = signature == null ? [] : signature.getArgOptional();
		return switch solver.inferredCallable(captured) {
			case Function(parameters, result, shape):
				// Spread containers still need the ordinary callback conversion path.
				if (arguments.filter(argument -> argument.match(ECall(EIdent("__hxhx_spread"), [_]))).length > 0)
					return null;
				final shapeParams = shape.getFunctionParameters();
				// A supplied enum default can solve the closure's payload. Keep the
				// selected slots, including each operand of a trailing rest parameter.
				var selectedSlots:Null<Array<TyCallArgumentSlot>> = null;
				final positions = [for (i in 0...actual.length) i];
				function isOpenInput(term:TyInferenceTerm):Bool
					return switch solver.follow(term) {
						case Nullable(inner): solver.follow(inner).match(Variable(_));
						case other: other.match(Variable(_));
					};
				final openInputs = signature == null
					&& Lambda.exists(shapeParams, p -> p.isOptional || p.isRest)
					&& Lambda.exists(parameters, isOpenInput);
				// Keep literal field variables shared between the alignment trials and the selected call.
				final terms:Array<Null<TyInferenceTerm>> = [];
				if (!solver.isSealed())
					for (i in 0...arguments.length) {
						final term = sourceTerm(arguments[i], environment);
						terms.push(term == null && actual[i].isAnonymous() ? literalTerm(arguments[i], actual[i], environment) : term);
					}
				function operand(source:Int):TyInferenceTerm
					return switch terms[source] {
						case null: TyInferenceSolver.fromType(actual[source]);
						case term: term;
					};
				function fitsProjection(trial:TyInferenceSolver, term:TyInferenceTerm, supplied:TyType, view:TyInferenceTerm):Bool {
					final source = TyStructuralArgument.memberSource(index, supplied);
					return TyStructuralConstraint.constrainTerm(index, trial, source == supplied ? term : TyInferenceSolver.fromType(source), view);
				}
				if ((actual.length > 0 && Lambda.exists(shapeParams, p -> p.isOptional && TyEnumDefault.isOpen(p.type, index)))
					|| openInputs) {
					if (solver.isSealed())
						return callbackBinding(callee) == null ? null : publishTerm(result);
					function compatible(source:Int, slot:Int, _:Bool):TyCallArgumentCompatibility {
						if (shapeParams[slot].isOptional && actual[source].isNullLiteral())
							return Compatible;
						final parameter = parameters[slot];
						final expected = solver.preview(parameter);
						if (!TyStructuralArgument.literalFits(arguments[source], expected))
							return Incompatible;
						return switch solver.projectedInput(parameter) {
							case null: isOpenInput(parameter) || accepts(expected, actual[source]) ? Compatible : Incompatible;
							case view: fitsProjection(solver.fork(), operand(source), actual[source], view) ? Compatible : Incompatible;
						};
					}
					final kinds:Array<TyCallAlignment.TyCallOperandKind> = [for (_ in actual) Value];
					switch TyCallAlignment.align(shapeParams, kinds, compatible) {
						case Aligned(slots):
							selectedSlots = slots;
							for (slot in 0...slots.length)
								switch slots[slot] {
									case Supplied(source): positions[source] = slot;
									case RestElements(sources): for (source in sources)
											positions[source] = slot;
									case _:
								}
						case Rejected(failure):
							if (openInputs)
								throw TyCallValidation.describeFailure(failure, TyCallableSignature.fromFunctionValue(shape), actual, kinds);
							return null;
					}
				}
				final hasUnambiguousTrailingOptionals = signature == null
					&& actual.length <= shapeParams.length
					&& shapeParams.filter(parameter -> parameter.isRest).length == 0
					&& [for (i in 0...actual.length) shapeParams[i].isOptional].indexOf(true) < 0
					&& [for (i in actual.length...shapeParams.length) shapeParams[i].isOptional].indexOf(false) < 0;
				if (selectedSlots == null
					&& signature == null
					&& shapeParams.filter(parameter -> parameter.isOptional || parameter.isRest).length > 0
					&& !hasUnambiguousTrailingOptionals)
					return null;
				if ((selectedSlots == null && actual.length > parameters.length)
					|| (signature == null ? (selectedSlots == null && !hasUnambiguousTrailingOptionals && parameters.length != actual.length) : !signature.acceptsArity(actual.length)))
					throw "captured callback argument count differs";
				if (!solver.isSealed()) {
					final semanticIndex = index;
					final candidate = solver.fork();
					// Empty rest packs need the same deferred element default as [].
					final last = parameters.length - 1;
					if (openInputs
						&& shapeParams[last].isRest
						&& positions.indexOf(last) < 0
						&& candidate.hasOmittedInputOrigin(parameters[last]))
						candidate.observeDynamicUse(parameters[last]);
					for (argIndex in 0...actual.length) {
						final slot = positions[argIndex];
						final parameter = parameters[slot];
						if (((slot < optional.length && optional[slot]) || (selectedSlots != null && shapeParams[slot].isOptional))
							&& actual[argIndex].isNullLiteral())
							continue;
						final argument = terms[argIndex];
						if (argument == null && actual[argIndex].isDynamic()) {
							if (candidate.preview(parameter).hasUnknownComponent())
								candidate.observeDynamicUse(parameter, false);
							continue;
						}
						final expected = candidate.preview(parameter);
						if (!TyStructuralArgument.literalFits(arguments[argIndex], expected))
							throw "captured callback argument conflicts with its inferred type";
						if (argument == null && actual[argIndex].hasUnknownComponent())
							continue;
						if (actual[argIndex].isNullLiteral()) {
							final genericSlot = signature != null
								&& slot < signature.getArgs().length
								&& signature.getArgs()[slot].isTypeParameter();
							switch candidate.follow(parameter) {
								case Variable(_):
									candidate.constrain(parameter, Nullable(candidate.freshWithOrigin(parameter)));
									continue;
								case Nullable(inner) if (candidate.preview(inner).isUnknown()):
									continue;
								case _ if (TyBasicNullArgument.requiresValue(expected, false, index) || genericSlot):
									TyBasicNullArgument.check([expected], [false], [actual[argIndex]], ctx, pos, false);
									continue;
								case _:
							}
						}
						final suppliedTerm = operand(argIndex);
						final supplied = candidate.preview(suppliedTerm);
						// Only concrete operands can close an input over the fields its body uses.
						if (!candidate.follow(suppliedTerm).match(Variable(_)))
							switch candidate.projectedInput(parameter) {
								case null:
								case view:
									if (!fitsProjection(candidate, suppliedTerm, supplied, view)
										|| !candidate.constrainNullableInput(parameter, view))
										throw "captured callback argument conflicts with its inferred type";
									continue;
							}
						if (!candidate.follow(parameter).match(Variable(_))
							&& !expected.hasUnknownComponent()
							&& !supplied.hasUnknownComponent()) {
							if (!accepts(expected, supplied))
								throw localGenericCapture ? (supplied.getDisplay() + " should be " +
									expected.getDisplay()) : "captured callback argument conflicts with its inferred type";
							continue;
						}
						if (!TyStructuralConstraint.constrainTerms(semanticIndex, candidate, parameter, suppliedTerm)
							&& !candidate.constrainNullableInput(parameter, suppliedTerm))
							throw localGenericCapture ? (supplied.getDisplay() + " should be " +
								expected.getDisplay()) : "captured callback argument conflicts with its inferred type";
					}
					// Invoking an explicitly untyped or cast callable requires runtime
					// carriers for its remaining holes. Defer these defaults until seal
					// so later calls still constrain the same inputs and result.
					if (candidate.isInferredCallableResult(captured))
						candidate.observeDynamicUse(captured);
					solver.commit(candidate);
					// Publishing now would freeze a temporary type: a later alias use can
					// still solve shared variables. Keep the source-owned terms until seal.
					capturedCalls = capturedCalls.filter(call -> call.callee != callee);
					capturedCalls.push({
						callee: callee,
						callable: captured,
						selectedSlots: selectedSlots,
						arguments: arguments.copy(),
						terms: terms,
						types: actual.copy(),
						index: index
					});
				}
				solver.isSealed() ? publishTerm(result) : solver.preview(result);
			case _: null;
		};
	}

	/**
		Infer an allocation from its already-typed operands before local publication.
		Every explicit constructor gets isolated constraints and ordinary overload
		scoring. Commit only a unique best candidate; argument traversal is never
		repeated during selection. Explicit owner arguments need no inference here.
	 */
	public function constrainConstructor(input:{
		expression:HxExpr,
		provider:TyNominalInfo,
		argumentTypes:Array<TyType>,
		environment:TyFunctionEnv,
		index:TyperIndex,
		score:(TyFunSig, Array<TyTypeParameterId>) -> Int
	}):Bool {
		final term = occurrence(input.expression);
		if (solver.isSealed() || term == null || input.provider == null)
			return true;
		// A class without its own constructor uses the nearest inherited one, whose parameters name
		// the ancestor's type arguments as the class applies them (`SC2<T> extends C2<Array<T>>`).
		// Upstream applies the parent's arguments to the inherited constructor
		// (typeloadFunction.ml:183-232), so those parameters infer the class's own arguments.
		var owner = input.provider;
		var ownerArguments:Null<Array<TyInferenceTerm>> = null;
		if (owner.instanceMethodCandidates("new").length == 0) {
			final inherited = inheritedConstructorOwner(input.provider, term, input.index);
			if (inherited == null)
				return true;
			owner = inherited.owner;
			ownerArguments = inherited.arguments;
		}
		final ownerTerm = ownerArguments == null ? term : Nominal(owner.getIdentity(), ownerArguments);
		final candidates = owner.instanceMethodCandidates("new");
		if (candidates.length == 0)
			return true;
		var best:Null<TyFunctionInference> = null;
		final selectedGroups = new Array<TyDeclarationInfo>();
		var bestScore = -1;
		var tied = false;
		for (signature in candidates) {
			final declaration = owner.declarationForSignature(signature);
			if (declaration == null || declaration.getIsStatic() || !declaration.getOwner().equals(owner.getIdentity()))
				continue;
			// Omitted constructor annotations can still expose owner binders through
			// checked field assignments. Use those facts before solving the allocation.
			final checkedSignature = input.index.getMethodBodyResults().signature(declaration);
			final candidate = fork();
			if (!candidate.constrainMember(input.expression, owner, checkedSignature, input.argumentTypes, input.environment, input.index, null,
				ownerArguments, declaration))
				continue;
			final applied = TyNominalApplication.signature(input.index, owner, candidate.solver.preview(ownerTerm), signature);
			final score = input.score(candidate.enumSignature(declaration, applied, input.index), TyMethodGenericBinding.inferableTypeParameters(declaration));
			if (score < 0)
				continue;
			if (!TyMetadataOverloadOrder.accept(declaration, selectedGroups))
				continue;
			if (score > bestScore) {
				best = candidate;
				bestScore = score;
				tied = false;
			} else if (score == bestScore) {
				tied = true;
			}
		}
		if (best == null || tied)
			return false;
		solver.commit(best.solver);
		return true;
	}

	/** The nearest ancestor with a constructor, and its type arguments as terms over `term`'s own arguments. */
	function inheritedConstructorOwner(provider:TyNominalInfo, term:TyInferenceTerm,
			index:TyperIndex):Null<{owner:TyNominalInfo, arguments:Array<TyInferenceTerm>}> {
		final arguments = switch solver.follow(term) {
			case Nominal(identity, arguments) if (identity.equals(provider.getIdentity())): arguments;
			case _: return null;
		};
		final parameters = TyNominalApplication.parameterIds(provider);
		if (parameters.length != arguments.length)
			return null;
		final path = TypedConstructorPath.select(index,
			TyType.nominal(provider.getIdentity(), [for (parameter in parameters) TyType.typeParameter(parameter)]));
		if (path == null || path.getOwner() == provider)
			return null;
		final bindings = new StringMap<TyInferenceTerm>();
		for (slot in 0...parameters.length)
			bindings.set(parameters[slot].getCanonicalKey(), arguments[slot]);
		return {
			owner: path.getOwner(),
			arguments: [
				for (type in path.getOwnerType().getTypeArguments())
					TyInferenceSubstitution.apply(type, bindings)
			]
		};
	}

	/** Find an unannotated lexical parameter; explicit Dynamic and unresolved written names are not inference holes. */
	function contextParameter(expression:HxExpr, environment:TyFunctionEnv):Null<TySymbol> {
		return switch expression {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _): contextParameter(inner, environment);
			case EIdent(name): final symbol = environment.resolveSymbol(name); symbol != null && symbol.getKind() == LambdaParameter && symbol.getType()
					.isOpenValue() ? symbol : null;
			case _: null;
		};
	}

	/** A body use may supply the first concrete evidence for an unannotated parameter. */
	/**
		`value == null` on an unsolved input binds it to `Null<fresh>`, as Haxe 4.3.7 types a `null`
		literal against an unbound monomorph (typer.ml:329-345; `==` types its right side with the
		left side's type as expected, operators.ml:554-558). Later evidence solves the inner
		variable; an assignment already constrains the value inside a nullable term. The inner
		variable keeps the input's origin, so an input nothing else constrains falls back as before.
	**/
	public function bindNullComparison(expression:HxExpr, environment:TyFunctionEnv):Void {
		if (solver.isSealed())
			return;
		final term = sourceTerm(expression, environment);
		if (term == null)
			return;
		switch solver.follow(term) {
			case Variable(_):
				final candidate = solver.fork();
				final inner = candidate.freshWithOrigin(term);
				if (candidate.constrain(term, Nullable(inner)))
					solver.commit(candidate);
			case _:
		}
	}

	public function canReceiveContext(expression:HxExpr, environment:TyFunctionEnv):Bool {
		return sourceTerm(expression, environment) != null || contextParameter(expression, environment) != null;
	}

	/** Bind only a selected complete context; publish new parameter facts only after the entire transaction succeeds. */
	public function constrain(expressions:Array<HxExpr>, expected:Array<TyType>, environment:TyFunctionEnv, semanticIndex:TyperIndex):Bool {
		if (solver.isSealed())
			return true;
		final candidate = solver.fork();
		final parameters = new StringMap<TyInferenceTerm>();
		var collections:Null<haxe.ds.IntMap<TyInferenceTerm>> = null;
		final inputs = new Array<{expression:HxExpr, type:TyType}>();
		final partialNominals = new Array<{expression:HxExpr, type:TyType}>();
		final partialFunctions = new Array<{expression:HxExpr, type:TyType}>();
		function append(expression:HxExpr, type:TyType):Void {
			if (type.hasUnknownComponent()) {
				final unwrapped = type.unwrapNull();
				if (!type.isUnknown() && unwrapped.getNominalIdentity() != null && unwrapped.getTypeArguments().length > 0)
					partialNominals.push({expression: expression, type: type});
				else if (!type.isUnknown() && unwrapped.isFunction())
					partialFunctions.push({expression: expression, type: type});
				return;
			}
			inputs.push({expression: expression, type: type});
			switch expression {
				case EParenthesized(inner, _) | EPrivateAccess(inner, _):
					append(inner, type);
				case EAnon(names, values):
					// Candidate typing supplies field storage types, but the original
					// child occurrences still own empty-array inference and replay.
					final fields = TypedAnonymousLiteral.fieldTypes(names, type);
					for (index in 0...values.length)
						append(values[index], fields[index]);
				case EArrayDecl(items) if (items.length > 0):
					final revealed = TyAliasExpansion.revealNonNullable(type);
					final identity = revealed.getNominalIdentity();
					if (identity != null && identity.getCanonicalName() == "Array" && revealed.getTypeArguments().length == 1) {
						final element = revealed.getTypeArguments()[0];
						for (item in items)
							switch item {
								case EParenthesized(_, _) | EPrivateAccess(_, _) | EAnon(_, _) | EArrayDecl(_):
									append(item, element);
								case _:
							}
					}
				case _:
			}
		}
		for (index in 0...expressions.length)
			if (index < expected.length)
				append(expressions[index], expected[index]);
		for (input in inputs) {
			final expression = input.expression;
			final expectedType = input.type;
			var term = sourceTerm(expression, environment);
			final collection = TypedCollectionExpectation.select(expression, expectedType);
			if (collection != null
				&& term != null
				&& candidate.preview(term).hasUnknownComponent()
				&& !TyMethodGenericBinding.sameTypeConstructor(candidate.preview(term), collection)) {
				// Selection may give [] its first Map context after an initial Array
				// preview. Only the literal can change constructor; a local alias cannot.
				final occurrenceIndex = emptyLiteralOccurrence(expression);
				if (occurrenceIndex >= 0) {
					term = TyInferenceSolver.fromType(collection);
					if (collections == null)
						collections = new haxe.ds.IntMap();
					collections.set(occurrenceIndex, term);
				}
			}
			// Any function value unifies with haxe.Constraints.Function. The
			// destination supplies no argument or result types, and nothing else
			// can later: the callee only sees an untyped Function. An untyped
			// lambda's omitted inputs and its result therefore fall back to Dynamic.
			if (term != null && TyFunctionConstraint.accepts(expectedType.unwrapNull(), candidate.preview(term))) {
				candidate.observeDynamicUse(term, false);
				continue;
			}
			if (expectedType.isDynamic()) {
				// A Dynamic destination accepts the value without supplying a type
				// for an omitted parameter. Explicitly untyped results still need
				// their deferred carrier when consumed through a Dynamic boundary.
				if (term != null)
					candidate.observeDynamicUse(term, true);
				continue;
			}
			if (expectedType.isNullLiteral()) {
				// A bare `null` literal supplies nullability without naming an inner type.
				// Wrap an unbound variable in `Null<fresh>` (preserving its origin), and leave
				// existing `Nullable(?)` or nullable reference terms open instead of binding
				// their inner variable to `Null` (`Null<Null>`).
				if (term != null && candidate.follow(term).match(Variable(_)))
					candidate.constrain(term, Nullable(candidate.freshWithOrigin(term)));
				continue;
			}
			if (term == null) {
				final parameter = contextParameter(expression, environment);
				if (parameter != null) {
					final identity = parameter.getIdentity().getCanonicalKey();
					term = parameters.get(identity);
					if (term == null) {
						parameters.set(identity, TyInferenceSolver.fromType(expectedType));
						continue;
					}
				}
			}
			if (term != null && !constrainSingleTerm(candidate, term, expectedType, semanticIndex, expression))
				return false;
		}
		for (partial in partialNominals) {
			final term = sourceTerm(partial.expression, environment);
			if (term == null)
				continue;
			final unwrappedPartial = partial.type.unwrapNull();
			final expectedIdentity = unwrappedPartial.getNominalIdentity();
			final expectedArgs = unwrappedPartial.getTypeArguments();
			switch candidate.follow(nonNullableReceiver(candidate.follow(term))) {
				case Nominal(actualIdentity, actualArgs)
					if (expectedIdentity != null && actualIdentity.equals(expectedIdentity) && actualArgs.length == expectedArgs.length):
					for (argIndex in 0...actualArgs.length)
						if (!constrainPartialType(semanticIndex, candidate, actualArgs[argIndex], expectedArgs[argIndex]))
							return false;
				case Variable(_):
					if (!constrainPartialType(semanticIndex, candidate, term, partial.type))
						return false;
				case _:
			}
		}
		for (partial in partialFunctions) {
			final term = sourceTerm(partial.expression, environment);
			if (term == null)
				continue;
			final unwrappedPartial = partial.type.unwrapNull();
			final expectedArgs = unwrappedPartial.getFunctionArguments();
			final expectedRet = unwrappedPartial.getFunctionReturn();
			switch candidate.follow(nonNullableReceiver(candidate.follow(term))) {
				case Function(actualArgs, actualRet, _) if (actualArgs.length == expectedArgs.length):
					for (argIndex in 0...actualArgs.length)
						if (!constrainPartialType(semanticIndex, candidate, actualArgs[argIndex], expectedArgs[argIndex]))
							return false;
					if (expectedRet != null && !constrainPartialType(semanticIndex, candidate, actualRet, expectedRet))
						return false;
				case _:
			}
		}
		solver.commit(candidate);
		if (collections != null) {
			for (index => term in collections)
				occurrences[index] = {expression: occurrences[index].expression, term: term};
			localBindingRevision++;
		}
		var boundParameter = false;
		for (identity => term in parameters) {
			locals.set(identity, term);
			boundParameter = true;
		}
		if (boundParameter)
			localBindingRevision++;
		return true;
	}

	/** Constrain one already-resolved inference term against a complete destination without name re-lookup. */
	public function constrainTerm(term:Null<TyInferenceTerm>, expectedType:TyType, semanticIndex:TyperIndex):Bool {
		if (solver.isSealed() || term == null || expectedType == null || expectedType.hasUnknownComponent())
			return false;
		if (expectedType.isDynamic() || expectedType.isNullLiteral() || expectedType.isVoid() || expectedType.isNoNormalCompletion())
			return false;
		final candidate = solver.fork();
		if (!constrainSingleTerm(candidate, term, expectedType, semanticIndex))
			return false;
		solver.commit(candidate);
		return true;
	}

	static function constrainSingleTerm(candidate:TyInferenceSolver, term:TyInferenceTerm, expectedType:TyType, semanticIndex:TyperIndex,
			?expression:HxExpr):Bool {
		final context = expectedType.unwrapNull();
		// Haxe 4.3.7 `unify` binds an unbound monomorph to the whole destination, wrapper
		// included (tUnification.ml:637-644): `s.ext = ext` with `ext:Null<String>` gives the
		// untyped input `Null<String>` (haxe.io.Path.withExtension). An input that earlier
		// evidence already bound keeps its type.
		if (expectedType.isNullable()
			&& !context.isDynamic()
			&& candidate.hasOmittedInputOrigin(term)
			&& candidate.constrain(term, TyInferenceSolver.fromType(expectedType)))
			return true;
		// Assignment context constrains the value inside a nullable input. Keep
		// its wrapper on the stored term so body publication still admits null.
		// Follow first: an input bound to `Null<fresh>` by `value == null` is a variable here.
		final value = switch candidate.follow(term) {
			case Nullable(inner): inner;
			case _: term;
		};
		// A declared Dynamic result crosses an assignment boundary without
		// becoming the destination type, including through a solved variable.
		// Preview follows explicit solutions but leaves deferred fallback holes
		// unknown, so those variables still receive their concrete constraints.
		final previewValue = candidate.preview(value);
		if (previewValue.isDynamic())
			return true;
		if (previewValue.getClassValueScheme() != null && previewValue.getClassValueScheme().accepts(context))
			return true;
		final projected = TyInferenceNominalContext.view(semanticIndex, value, context);
		final revealedContext = TyAliasExpansion.reveal(context);
		// Callable assignment uses the existing parameter/result compatibility
		// rules, including optional inputs, rather than exact solver equality.
		final direct = revealedContext.isAnonymous()
			|| revealedContext.isFunction() ? TyStructuralConstraint.constrain(semanticIndex, candidate, value,
				context) : projected != null
				&& TyStructuralConstraint.constrainNominalAssignment(semanticIndex, candidate, projected, context);
		return direct
			|| TyInferenceAbstractDestination.constrain(semanticIndex, candidate, value, context, expression)
			|| TyAbstractMethodConversion.constrain(semanticIndex, candidate, value, context) != null;
	}

	/** Context can choose an empty literal's collection kind before it becomes a stored value. */
	function emptyLiteralOccurrence(expression:HxExpr):Int {
		return switch expression {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _): emptyLiteralOccurrence(inner);
			case EArrayDecl(values) if (values.length == 0):
				var found = -1;
				for (index in 0...occurrences.length)
					if (occurrences[index].expression == expression)
						found = index;
				found;
			case _: -1;
		};
	}

	/**
		Constrain a generic receiver from one candidate's supplied member arguments.
		The transaction changes nothing on failure. Call ranking uses a fork of this
		owner and repeats the successful constraint only for its selected declaration.
	 */
	public function constrainMember(receiver:HxExpr, provider:TyNominalInfo, signature:TyFunSig, actual:Array<TyType>, environment:TyFunctionEnv,
			index:TyperIndex, ?supplied:MemberInputSources, ?providerArguments:Array<TyInferenceTerm>, ?resolvedDeclaration:TyDeclarationInfo):Bool {
		if (solver.isSealed())
			return true;
		// An inherited constructor names its owner's arguments, already projected from the allocated class.
		final arguments = if (providerArguments != null) providerArguments else {
			final receiverTerm = sourceTerm(receiver, environment);
			if (receiverTerm == null)
				return true;
			// An inferred input can reach its container through a solved variable (`?path`
			// followed by `path = new Array()`), so follow it on both sides of the wrapper.
			// When a subclass allocation (`new EnumValueMap()`) invokes a method inherited from a
			// generic superclass (`BalancedTree.set`), project the receiver variables through the
			// declared inheritance edge so the superclass parameters constrain the subclass.
			final unwrappedReceiver = solver.follow(nonNullableReceiver(solver.follow(receiverTerm)));
			switch unwrappedReceiver {
				case Nominal(identity, arguments) if (identity.equals(provider.getIdentity())): arguments;
				case Nominal(_, _):
					final projected = TyInferenceNominalContext.view(index, unwrappedReceiver, TyType.nominal(provider.getIdentity(), []));
					switch projected {
						case Nominal(projectedIdentity, projectedArgs) if (projectedIdentity.equals(provider.getIdentity())): projectedArgs;
						case _: return true;
					};
				case _: return true;
			}
		};
		final parameters = TyNominalApplication.parameterIds(provider);
		if (parameters.length != arguments.length)
			throw "generic receiver inference has inconsistent owner arity";
		final bindings = new StringMap<TyInferenceTerm>();
		for (index in 0...parameters.length)
			bindings.set(parameters[index].getCanonicalKey(), arguments[index]);
		function term(type:TyType):TyInferenceTerm
			return TyInferenceSubstitution.apply(type, bindings);

		// A later receiver annotation must also solve an earlier open operand.
		// Preserve its original term instead of copying an incomplete type preview.
		// Resolve fields before forking because that lookup can add a requirement.
		final sourceTerms:Array<Null<TyInferenceTerm>> = supplied == null ? [] : [
			for (slot in supplied.order.getSlots())
				switch slot {
					case Supplied(source):
						sourceTerm(supplied.expressions[source], environment);
					case _:
						null;
				}
		];
		final candidate = solver.fork();
		final expected = signature.getArgs();
		for (argumentIndex in 0...actual.length) {
			if (argumentIndex >= expected.length || actual[argumentIndex].isDynamic())
				continue;
			if (actual[argumentIndex].isNullLiteral()) {
				// Optional and Null<T> slots already admit null without changing T.
				if (!signature.getArgOptional()[argumentIndex] && expected[argumentIndex].isTypeParameter()) {
					final input = term(expected[argumentIndex]);
					if (candidate.follow(input).match(Variable(_))
						&& !candidate.constrain(input, Nullable(candidate.freshWithOrigin(input))))
						return false;
				}
				continue;
			}
			final referenced = TyTypeSubstitution.parameterIdentities(expected[argumentIndex]);
			if (referenced.length == 0 || referenced.filter(parameter -> bindings.exists(parameter.getCanonicalKey())).length == 0)
				continue;
			// A method-local parameter needs the separate method-generic binding pass.
			if (referenced.filter(parameter -> !bindings.exists(parameter.getCanonicalKey())).length > 0)
				continue;
			final expectedTerm = term(expected[argumentIndex].unwrapNull());
			// A complete context is checked by ordinary overload compatibility. It
			// may accept a conversion such as Int to Float without rebinding T.
			if (!candidate.preview(expectedTerm).hasUnknownComponent())
				continue;
			final open = actual[argumentIndex].hasUnknownComponent();
			var original = argumentIndex < sourceTerms.length ? sourceTerms[argumentIndex] : null;
			if (open) {
				if (original == null && actual[argumentIndex].isAnonymous() && supplied != null) {
					final slots = supplied.order.getSlots();
					if (argumentIndex < slots.length)
						switch slots[argumentIndex] {
							case Supplied(source):
								original = buildLiteralTerm(supplied.expressions[source], actual[argumentIndex], environment, candidate);
							case _:
						}
				}
				if (original == null && !actual[argumentIndex].isUnknown())
					original = fromTypePreservingOpen(candidate, actual[argumentIndex]);
				if (original == null)
					continue;
			}
			// Structural inputs can be implemented by nominal members. Share
			// both sides' variables so later uses also constrain the source.
			if (TyAliasExpansion.revealNonNullable(expected[argumentIndex]).isAnonymous()
				&& TyStructuralConstraint.constrainTerm(index, candidate, open ? original : TyInferenceSolver.fromType(actual[argumentIndex]), expectedTerm))
				continue;
			if (open) {
				final projected = TyInferenceNominalContext.view(index, original, candidate.preview(expectedTerm));
				if (projected == null || !candidate.constrainNullableInput(expectedTerm, projected))
					return false;
				continue;
			}
			final actualType = actual[argumentIndex].unwrapNull();
			final expectedIdentity = expected[argumentIndex].unwrapNull().getNominalIdentity();
			final ancestor = expectedIdentity == null ? null : TyNominalAncestor.view(index, actualType, expectedIdentity);
			if (!candidate.constrainNullableInput(expectedTerm, TyInferenceSolver.fromType(ancestor == null ? actualType : ancestor))
				&& !TyInferenceAbstractInput.constrain({
					solver: candidate,
					expected: expected[argumentIndex].unwrapNull(),
					actual: actualType,
					term: term,
					index: index
				})
				&& !TyInferenceAbstractOutput.constrain({
					solver: candidate,
					expected: expected[argumentIndex].unwrapNull(),
					actual: actualType,
					term: term,
					index: index
				}))
				return false;
		}
		// Method-generic parameter constraints can reference the open receiver's owner
		// parameters (e.g. `class Holder<T> { function check<A:Array<T>>(a:A) {} }`).
		// Bind open receiver variables when the supplied argument matches the bound shape;
		// mismatches remain untouched so `TyMethodGenericBinding.constraintFailure` reports
		// the exact upstream constraint diagnostic.
		final declaration = resolvedDeclaration != null ? resolvedDeclaration : provider.declarationForSignature(signature);
		final methodParameters = declaration == null ? [] : declaration.getTypeParameterIds();
		if (declaration != null && methodParameters.length > 0) {
			final constraints = declaration.getResolvedTypeParameterConstraints();
			var referencesOwner = false;
			if (constraints != null)
				for (paramBounds in constraints)
					for (rawBound in paramBounds)
						if (TyTypeSubstitution.parameterIdentities(rawBound).filter(p -> bindings.exists(p.getCanonicalKey())).length > 0) {
							referencesOwner = true;
							break;
						}
			if (referencesOwner) {
				final methodBindings = TyMethodGenericBinding.bindings(signature, actual, actual.length,
					TyMethodGenericBinding.inferableTypeParameters(declaration), index);
				if (methodBindings != null) {
					for (methodParam in methodParameters) {
						final key = methodParam.getCanonicalKey();
						final suppliedType = methodBindings.get(key);
						final paramBounds = constraints.get(key);
						if (suppliedType == null || suppliedType.isUnknown() || suppliedType.isDynamic() || suppliedType.isNullLiteral() || paramBounds == null)
							continue;
						// Keep a direct argument's variable even when the callback has
						// already closed the receiver, or both previews are still open.
						var retained:Null<TyInferenceTerm> = null;
						if (suppliedType.hasUnknownComponent())
							for (slot in 0...sourceTerms.length)
								if (slot < expected.length
									&& methodParam.equals(expected[slot].unwrapNull().getTypeParameterIdentity())
									&& sourceTerms[slot] != null) {
									retained = sourceTerms[slot];
									break;
								}
						for (rawBound in paramBounds) {
							final rawReferenced = TyTypeSubstitution.parameterIdentities(rawBound);
							final structural = TyAliasExpansion.revealNonNullable(rawBound).isAnonymous();
							var linksOwner = false;
							var hasUnresolvedParam = false;
							for (param in rawReferenced) {
								final paramKey = param.getCanonicalKey();
								final ownerTerm = bindings.get(paramKey);
								if (ownerTerm != null) {
									if (candidate.preview(ownerTerm).hasUnknownComponent() || (structural && retained != null))
										linksOwner = true;
								} else {
									final boundType = methodBindings.get(paramKey);
									if (boundType == null || boundType.isUnknown() || boundType.isNullLiteral())
										hasUnresolvedParam = true;
								}
							}
							if (!linksOwner || hasUnresolvedParam)
								continue;
							// Substitute owner and method parameters in one pass so a method
							// parameter instantiated with an outer class's same-owner type
							// parameter cannot be captured by this receiver's open variables.
							final boundCandidate = candidate.fork();
							final combinedBindings = new StringMap<TyInferenceTerm>();
							for (ownerKey => ownerTerm in bindings)
								combinedBindings.set(ownerKey, ownerTerm);
							for (param in rawReferenced) {
								final paramKey = param.getCanonicalKey();
								if (!bindings.exists(paramKey))
									combinedBindings.set(paramKey, fromTypePreservingOpen(boundCandidate, methodBindings.get(paramKey)));
							}
							function boundTerm(type:TyType):TyInferenceTerm
								return TyInferenceSubstitution.apply(type, combinedBindings);
							final expectedTerm = boundTerm(rawBound.unwrapNull());
							// A nominal iterator supplies its element through next(), not
							// through an inheritance edge to the structural bound.
							final matched = if (structural) {
								final input = retained == null ? fromTypePreservingOpen(boundCandidate, suppliedType) : retained;
								TyStructuralConstraint.constrainTerm(index, boundCandidate, input, expectedTerm);
							} else if (suppliedType.hasUnknownComponent()) {
								final openTerm = fromTypePreservingOpen(boundCandidate, suppliedType);
								final projected = TyInferenceNominalContext.view(index, openTerm, boundCandidate.preview(expectedTerm));
								projected != null
								&& boundCandidate.constrainNullableInput(expectedTerm, projected);
							} else {
								final actualType = suppliedType.unwrapNull();
								final expectedIdentity = rawBound.unwrapNull().getNominalIdentity();
								final ancestor = expectedIdentity == null ? null : TyNominalAncestor.view(index, actualType, expectedIdentity);
								boundCandidate.constrainNullableInput(expectedTerm,
									TyInferenceSolver.fromType(ancestor == null ? actualType : ancestor)) || TyInferenceAbstractInput.constrain({
									solver: boundCandidate,
									expected: rawBound.unwrapNull(),
									actual: actualType,
									term: boundTerm,
									index: index
								}) || TyInferenceAbstractOutput.constrain({
									solver: boundCandidate,
									expected: rawBound.unwrapNull(),
									actual: actualType,
									term: boundTerm,
									index: index
								});
							};
							var ownerImproved = (structural && retained != null) || !suppliedType.hasUnknownComponent();
							if (matched && !ownerImproved) {
								for (param in rawReferenced) {
									final ownerTerm = bindings.get(param.getCanonicalKey());
									if (ownerTerm != null
										&& candidate.preview(ownerTerm).getSemanticKey() != boundCandidate.preview(ownerTerm).getSemanticKey()) {
										ownerImproved = true;
										break;
									}
								}
							}
							if (matched && ownerImproved)
								candidate.commit(boundCandidate);
						}
					}
				}
			}
		}
		solver.commit(candidate);
		return true;
	}

	/**
		Constrain one argument of a partially known nominal expectation (e.g. `Map<Int, Unknown>`
		or `Array<Null<Unknown>>`) against the corresponding solver term. Open leaves (`Unknown`
		and `Null<Unknown>`) impose no constraint, `Dynamic` records a deferred fallback, and
		already-matched containers recurse component-wise instead of forcing exact unification
		against fresh nullable variables (e.g. `Array<Dynamic>` passed to `Array<Null<Unknown>>`).
	**/
	static function constrainPartialType(semanticIndex:TyperIndex, candidate:TyInferenceSolver, actual:TyInferenceTerm, expected:TyType):Bool {
		if (expected.unwrapNull().isUnknown())
			return true;
		if (expected.unwrapNull().isDynamic()) {
			candidate.observeDynamicUse(actual);
			return true;
		}
		final actualFollowed = candidate.follow(actual);
		switch actualFollowed {
			case Variable(_):
				if (!expected.hasUnknownComponent())
					return constrainSingleTerm(candidate, actualFollowed, expected, semanticIndex);
				return candidate.constrain(actualFollowed, fromTypePreservingOpen(candidate, expected));
			case Nullable(actualInner):
				return constrainPartialType(semanticIndex, candidate, actualInner, expected.unwrapNull());
			case Nominal(actualIdentity, actualArgs):
				final unwrapped = expected.unwrapNull();
				final expectedIdentity = unwrapped.getNominalIdentity();
				final expectedArgs = unwrapped.getTypeArguments();
				if (expectedIdentity != null && actualIdentity.equals(expectedIdentity) && actualArgs.length == expectedArgs.length) {
					for (argIndex in 0...actualArgs.length)
						if (!constrainPartialType(semanticIndex, candidate, actualArgs[argIndex], expectedArgs[argIndex]))
							return false;
					return true;
				}
			case Structure(actualFields, actualSignature):
				final unwrapped = expected.unwrapNull();
				if (unwrapped.isAnonymous()) {
					final actualMeta = actualSignature.getAnonymousFields();
					final expectedMeta = unwrapped.getAnonymousFields();
					if (actualMeta.length == expectedMeta.length) {
						var sameShape = true;
						for (fieldIndex in 0...actualMeta.length)
							if (TyAnonymousField.semanticKey(TyAnonymousField.withType(actualMeta[fieldIndex],
								TyType.unknown())) != TyAnonymousField.semanticKey(TyAnonymousField.withType(expectedMeta[fieldIndex], TyType.unknown()))) {
								sameShape = false;
								break;
							}
						if (sameShape) {
							for (fieldIndex in 0...actualFields.length)
								if (!constrainPartialType(semanticIndex, candidate, actualFields[fieldIndex], expectedMeta[fieldIndex].type))
									return false;
							return true;
						}
					}
				}
			case _:
		}
		final target = expected.hasUnknownComponent() ? fromTypePreservingOpen(candidate, expected) : TyInferenceSolver.fromType(expected);
		if (candidate.constrain(actualFollowed, target))
			return true;
		final unwrapped = expected.unwrapNull();
		if (!expected.hasUnknownComponent() && TyAliasExpansion.reveal(unwrapped).isAnonymous())
			return TyStructuralConstraint.constrain(semanticIndex, candidate, actualFollowed, unwrapped);
		final actualPreview = candidate.preview(actualFollowed);
		return !actualPreview.hasUnknownComponent()
			&& !expected.hasUnknownComponent()
			&& TyInferenceSolver.typeEqual(actualPreview, expected);
	}

	/**
		Convert a `TyType` that may contain open `Unknown` or `Null` parts (such as an unannotated
		helper's return type `{name:String, params:Array<Unknown>, sub:Null}` or `Bag<Unknown>`) into
		a solver term where each open leaf becomes a fresh variable with deferred fallback instead of
		`Known(Unknown)` or a bare required variable that could crash `seal()` on non-dynamic targets.
	**/
	static function fromTypePreservingOpen(targetSolver:TyInferenceSolver, type:TyType):TyInferenceTerm {
		if (type.isUnknown())
			return targetSolver.freshClassValueArgument();
		if (type.isNullable())
			return Nullable(fromTypePreservingOpen(targetSolver, type.unwrapNull()));
		if (type.isFunction())
			return Function(type.getFunctionArguments().map(arg -> fromTypePreservingOpen(targetSolver, arg)),
				fromTypePreservingOpen(targetSolver, type.getFunctionReturn()), type);
		if (type.isAnonymous())
			return Structure(type.getAnonymousFieldTypes().map(field -> fromTypePreservingOpen(targetSolver, field)), type);
		final alias = type.getAliasDefinition();
		if (alias != null && type.getTypeArguments().length > 0)
			return Alias(alias, type.getTypeArguments().map(arg -> fromTypePreservingOpen(targetSolver, arg)));
		final identity = type.getNominalIdentity();
		return identity == null ? Known(type) : Nominal(identity, type.getTypeArguments().map(arg -> fromTypePreservingOpen(targetSolver, arg)));
	}

	/**
		Unannotated aliases share their initializer's inference variables. A complete
		written callable type instead owns the local's invocation contract, after
		initializer typing has applied its constraints. Retaining the source method's
		Int parameter here would erase an accepted Null<Int> callback view during
		calls and sealed replay. The source occurrence still owns its implementation.
	 */
	public function recordLocal(symbol:TySymbol, term:TyInferenceTerm, ?written:TyType):Void {
		final nullable = written != null && TyAliasExpansion.reveal(written).isNullable();
		if (nullable && TypedArrayLiteral.elementType(written) != null && term.match(Nominal(_, _)))
			term = Nullable(term);
		// Reading a nullable result into a written local constrains its content, but
		// the destination keeps its own type (for example String after a Null<String> call).
		if (written != null
			&& !written.hasUnknownComponent()
			&& (written.isFunction() || (solver.follow(term).match(Nullable(_)) && !nullable)))
			term = TyInferenceSolver.fromType(written);
		if (solver.isSealed()) {
			// A speculative resolver may allocate temporary declarations in its own
			// environment. Only that fork may add aliases to already sealed terms.
			final recorded = locals.get(symbol.getIdentity().getCanonicalKey());
			if (recorded == null && speculativeReplay) {
				publishTerm(term);
				locals.set(symbol.getIdentity().getCanonicalKey(), term);
				return;
			}
			if (recorded == null || publishTerm(recorded).getSemanticKey() != publishTerm(term).getSemanticKey())
				throw "local initializer differs from sealed function inference in "
					+ owner
					+ " at "
					+ symbol.getIdentity().getCanonicalKey()
					+ "; recorded="
					+ (recorded == null ? "absent" : publishTerm(recorded).getSemanticKey())
					+ "; replay="
					+ publishTerm(term).getSemanticKey();
			return;
		}
		if (term != null) {
			locals.set(symbol.getIdentity().getCanonicalKey(), term);
			localBindingRevision++;
		}
	}

	/** Re-read solved argument facts without evaluating its inference traversal again. */
	public function expressionType(expression:HxExpr, fallback:TyType, environment:TyFunctionEnv):TyType {
		final term = sourceTerm(expression, environment);
		return term == null ? fallback : solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	/** Candidate checking may observe deferred defaults, but source typing continues to use the unsolved term. */
	@:allow(TyCallbackArgumentContext)
	function callbackContextType(expression:HxExpr, fallback:TyType, environment:TyFunctionEnv, ?expected:TyType):TyType {
		final term = sourceTerm(expression, environment);
		final type = term == null ? fallback : solver.previewDynamicUses(term);
		return expected != null
			&& expected.isDynamic()
			&& type.isOpenValue()
			&& term != null
			&& solver.hasOmittedInputOrigin(term) ? expected : type;
	}

	/** Resolve a retained lexical term against this traversal's constraints, including in speculative forks. */
	public function termType(term:TyInferenceTerm):TyType {
		return solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	/**
		Inspect a retained return term after applying deferred defaults (Dynamic uses, constructor
		bounds, required-field defaults) without sealing the solver yet, so unannotated methods
		returning values like `Lambda.array(dynIter)` publish the same concrete type that `seal()`
		will assign to their body.
	**/
	public function previewDynamicUses(term:TyInferenceTerm):TyType {
		return solver.isSealed() ? publishTerm(term) : solver.previewDynamicUses(term);
	}

	public function localType(symbol:TySymbol):TyType {
		final term = locals.get(symbol.getIdentity().getCanonicalKey());
		return term == null ? symbol.getType() : solver.isSealed() ? publishTerm(term) : solver.preview(term);
	}

	function publishCapturedCallbacks():Array<{final callee:HxExpr; final binding:TyCallArgumentBinding;}> {
		final published = new Array<{final callee:HxExpr; final binding:TyCallArgumentBinding;}>();
		for (call in capturedCalls) {
			final types = [
				for (operand in 0...call.types.length)
					call.terms[operand] == null ? call.types[operand] : publishTerm(call.terms[operand])
			];
			final signature = TyCallableSignature.fromFunctionValue(publishTerm(call.callable));
			final converted = call.selectedSlots == null ? types : TyCallbackArgumentContext.dynamicInputTypes(signature, call.selectedSlots, types,
				operand -> call.terms[operand] != null && solver.isUnresolvedInput(call.terms[operand]));
			final isStaticClass = call.staticClassSources == null ? null : (source:Int) -> source < call.staticClassSources.length
				&& call.staticClassSources[source];
			final binding = call.selectedSlots == null ? TyCallbackArgumentContext.publish(signature, call.arguments, types, call.index,
				isStaticClass) : TyCallbackArgumentContext.publishSlots(signature, call.arguments, converted, call.index, call.selectedSlots, isStaticClass);
			published.push({callee: call.callee, binding: binding});
		}
		return published;
	}

	/** No incomplete inferred type may enter local bindings or typed-body revision keys. */
	public function seal(symbols:Array<TySymbol>):Void {
		solver.seal();
		callbackArguments = publishCapturedCallbacks();
		for (symbol in symbols)
			symbol.setType(localType(symbol));
	}
}
