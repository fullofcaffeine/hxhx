import haxe.ds.StringMap;
import TyLocalDeclarationKind.TyLocalDeclarationKindTools;

/** Resolved signature inputs; the environment allocates each binding under the supplied function identity. */
typedef TyNestedFunctionEnvInput = {
	final identity:TyNestedFunctionId;
	final name:String;
	final parameters:Array<{final name:String; final type:TyType;}>;
	final typeParameterNames:Array<String>;
	final returnType:TyType;
	final returnExprType:TyType;
}

/**
	Function-local inference environment with deterministic lexical identities.

	`locals` is the declaration catalog in source traversal order. `scopes`
	contains only declarations currently visible at the traversal point, so a
	read selects the nearest active declaration instead of the first matching
	name anywhere in the function.

	The typer records the catalog once. Typed-body construction uses
	`createBodyReplay()` to traverse the same source structure, consume the
	recorded declarations in order, and freeze each selected symbol as an
	immutable `TyLocalBinding`.
**/
class TyFunctionEnv {
	final name:String;
	final ownerIdentity:String;
	final params:Array<TySymbol>;
	final locals:Array<TySymbol>;
	final scopes:Array<Array<TySymbol>>;
	final caseBindings:Array<{final depth:Int; final bindings:StringMap<TyType>;}> = [];
	final returnType:TyType;
	final returnExprType:TyType;
	final settledOpenFunctionReturn:Bool;
	final staticContext:Bool;
	final typeParameters:Array<TyTypeParameterId>;
	final enclosingSymbols:Array<TySymbol> = [];
	final replayMode:Bool;
	var replayCursor:Int;
	final controlScope:Null<TyControlScope>;
	final inference:TyFunctionInference;
	var untypedContext:Bool = false;

	public var privateAccess(default, null):Bool = false;

	var speculative:Bool = false;
	var indexedUpdateAllocator:Null<TyCompilerTemporaryAllocator> = null;
	var enumEtaOrdinal:Int = 0;
	var enumEtaControlOrdinal:Int = 0;

	/** Allocate a deterministic lambda parameter binding for an eta-expanded enum constructor value without disturbing replay. */
	public function allocateEnumEtaParameter(type:TyType):TyLocalBinding {
		final ordinal = enumEtaOrdinal++;
		final generatedName = "__hxhx_enum_arg_" + ordinal;
		return new TyLocalBinding(TyLocalId.forLoweredDeclaration(ownerIdentity, "enum-ctor-eta-v1", ordinal, generatedName, LambdaParameter), generatedName,
			type, LambdaParameter);
	}

	/** Allocate a deterministic function control target for an eta-expanded enum constructor value without disturbing replay. */
	public function allocateEnumEtaControlTarget(sourceIdentity:String):TyControlTarget {
		return new TyControlTarget({
			ownerIdentity: ownerIdentity,
			sourceRevision: "enum-ctor-eta-control-v1",
			ordinal: enumEtaControlOrdinal++,
			kind: Function,
			sourceIdentity: sourceIdentity
		});
	}

	/**
		The one allocator for every declared indexed update projected while this
		function body is built. Sharing it keeps temporary identities unique when an
		update is nested inside another update's receiver (a `++`/`--` receiver is built
		twice, so `arr[m["i"]++]["a"]++` projects the inner update twice) and keeps the
		generated names unique inside the function for name-keyed backends.
	 */
	public function indexedUpdateTemporaries():TyCompilerTemporaryAllocator {
		if (indexedUpdateAllocator == null)
			indexedUpdateAllocator = new TyCompilerTemporaryAllocator(ownerIdentity, "indexed-update-v1", "__hxhx_indexed_");
		return indexedUpdateAllocator;
	}

	/** A copied candidate must not publish request-wide method input evidence. */
	public function isSpeculative():Bool
		return speculative;

	/**
		Mark this environment speculative so prefix replay for macro `Context.typeof` or receiver
		selection never publishes partial method-input or field-initializer refinements into the
		request index before ordinary module typing runs.
	**/
	public function markSpeculative():Void
		speculative = true;

	var protocolSources:Array<{
		final source:HxExpr;
		final fingerprint:String;
		final type:TyType;
		final typed:Null<TypedExpr>;
	}> = [];

	static function makeProtocolSourceEntry(source:HxExpr, type:TyType, ?typed:TypedExpr):{
		final source:HxExpr;
		final fingerprint:String;
		final type:TyType;
		final typed:Null<TypedExpr>;
	} {
		if (typed != null && typed.getType().getSemanticKey() != type.getSemanticKey())
			throw "protocol source reference changed its checked type";
		return {
			source: source,
			fingerprint: TypedBodyFingerprint.exactExpression(source),
			type: type,
			typed: typed
		};
	}

	/**
		Protocol queries refer to an iterable (or compiler-owned protocol placeholder) that this
		traversal already checked. Do not visit its nested declarations again. A nested query
		replaces the active frame so an inner query can never reuse an enclosing iterable's
		occurrence, and restores the previous frame on exit.
	 */
	public function withProtocolSource<T>(source:HxExpr, type:TyType, action:() -> T, ?typed:TypedExpr):T {
		return withProtocolSourceEntries([makeProtocolSourceEntry(source, type, typed)], action);
	}

	/**
		Bind an explicit set of companion protocol placeholders for a single query (for example,
		the saved receiver and index placeholder of an indexed `length`/`@:arrayAccess` loop),
		still replacing any enclosing protocol frame so foreign occurrences cannot leak in.
	 */
	public function withProtocolSources<T>(entries:Array<{
		final source:HxExpr;
		final type:TyType;
		final typed:Null<TypedExpr>;
	}>, action:() -> T):T {
		final built = [
			for (entry in entries)
				makeProtocolSourceEntry(entry.source, entry.type, entry.typed)
		];
		return withProtocolSourceEntries(built, action);
	}

	function withProtocolSourceEntries<T>(nextEntries:Array<{
		final source:HxExpr;
		final fingerprint:String;
		final type:TyType;
		final typed:Null<TypedExpr>;
	}>, action:() -> T):T {
		final previous = protocolSources;
		protocolSources = nextEntries;
		try {
			final result = action();
			protocolSources = previous;
			return result;
		} catch (error:TyperError) {
			protocolSources = previous;
			throw error;
		} catch (error:String) {
			protocolSources = previous;
			throw error;
		} catch (error:haxe.Exception) {
			protocolSources = previous;
			throw error;
		}
	}

	function findProtocolSource(source:HxExpr):Null<{
		final source:HxExpr;
		final fingerprint:String;
		final type:TyType;
		final typed:Null<TypedExpr>;
	}> {
		var index = protocolSources.length - 1;
		while (index >= 0) {
			final entry = protocolSources[index];
			if (entry.source == source) {
				if (entry.fingerprint != TypedBodyFingerprint.exactExpression(source))
					throw "protocol source changed during its checked query";
				return entry;
			}
			index--;
		}
		return null;
	}

	public function protocolSourceType(source:HxExpr):Null<TyType> {
		final entry = findProtocolSource(source);
		return entry == null ? null : entry.type;
	}

	public function protocolSourceExpression(source:HxExpr):Null<TypedExpr> {
		final entry = findProtocolSource(source);
		return entry == null ? null : entry.typed;
	}

	var retainedBody:Null<{
		final declaration:HxFunctionDecl;
		final sourceIdentity:String;
		final statements:Array<HxStmt>;
	}>;

	/** Keep the expanded occurrences that inference visits; rebuilding them would allocate unrelated untyped expressions. */
	public function retainFunctionBody(declaration:HxFunctionDecl, statements:Array<HxStmt>):Void {
		if (retainedBody != null || replayMode)
			throw "function body can only be retained before inference";
		retainedBody = {
			declaration: declaration,
			sourceIdentity: TypedBodyFingerprint.exactStatements(HxFunctionDecl.getBody(declaration)),
			statements: statements.copy()
		};
	}

	/** The return type as the author wrote it on the retained declaration, or null. */
	public function writtenReturnTypeHint():Null<String>
		return retainedBody == null ? null : HxFunctionDecl.getReturnTypeHint(retainedBody.declaration);

	/** Replay consumes the compiler-owned expansion only while its authored declaration remains unchanged. */
	public function functionBodyForReplay(declaration:HxFunctionDecl):Array<HxStmt> {
		if (retainedBody == null
			|| retainedBody.declaration != declaration
			|| retainedBody.sourceIdentity != TypedBodyFingerprint.exactStatements(HxFunctionDecl.getBody(declaration)))
			throw "function body replay requires unchanged inferred source";
		return retainedBody.statements.copy();
	}

	/** Untyped permission belongs to the current expression traversal, not the whole function. */
	public function isUntypedContext():Bool
		return untypedContext;

	/** Restore lexical permission on success and on every compiler diagnostic. */
	public function withUntyped<T>(action:() -> T):T
		return withAccess(action, true, privateAccess);

	/** @:privateAccess changes visibility only. It must not relax type checking. */
	public function withPrivateAccess<T>(action:() -> T):T
		return withAccess(action, untypedContext, true);

	function withAccess<T>(action:() -> T, unchecked:Bool, allowPrivate:Bool):T {
		final previous = untypedContext;
		final previousAccess = privateAccess;
		untypedContext = unchecked;
		privateAccess = allowPrivate;
		try {
			final result = action();
			untypedContext = previous;
			privateAccess = previousAccess;
			return result;
		} catch (error:Dynamic) {
			// Haxe can throw values of any type. This cleanup boundary does not
			// inspect or convert the payload; it restores state and rethrows it.
			untypedContext = previous;
			privateAccess = previousAccess;
			throw error;
		}
	}

	public function new(name:String, params:Array<TySymbol>, locals:Array<TySymbol>, returnType:TyType, returnExprType:TyType, ?ownerIdentity:String,
			?activeScopes:Array<Array<TySymbol>>, replayMode:Bool = false, replayCursor:Int = 0, staticContext:Bool = false, ?controlScope:TyControlScope,
			?inference:TyFunctionInference, ?typeParameters:Array<TyTypeParameterId>, settledOpenFunctionReturn:Bool = false) {
		this.name = name == null ? "" : name;
		this.ownerIdentity = ownerIdentity == null || ownerIdentity.length == 0 ? this.name : ownerIdentity;
		this.params = params == null ? [] : params.copy();
		this.locals = locals == null ? [] : locals.copy();
		this.returnType = returnType == null ? TyType.unknown() : returnType;
		this.returnExprType = returnExprType == null ? TyType.unknown() : returnExprType;
		this.settledOpenFunctionReturn = settledOpenFunctionReturn;
		this.staticContext = staticContext;
		this.typeParameters = typeParameters == null ? [] : typeParameters.copy();
		this.replayMode = replayMode;
		this.replayCursor = replayCursor;
		this.controlScope = controlScope;
		this.inference = inference == null ? new TyFunctionInference(this.ownerIdentity) : inference;
		this.scopes = new Array<Array<TySymbol>>();
		if (activeScopes == null) {
			this.scopes.push(this.locals.copy());
		} else {
			for (scope in activeScopes)
				this.scopes.push(scope == null ? [] : scope.copy());
		}
		if (this.scopes.length == 0)
			this.scopes.push([]);
	}

	public function getName():String
		return name;

	public function getOwnerIdentity():String
		return ownerIdentity;

	/** The method this environment types, when it types one; a self-call compares against it. */
	var declaration:Null<TyDeclarationInfo> = null;

	public function getDeclaration():Null<TyDeclarationInfo>
		return declaration;

	public function setDeclaration(value:Null<TyDeclarationInfo>):Void
		declaration = value;

	public function getInference():TyFunctionInference
		return inference;

	public function sealInference():Void
		inference.seal(params.concat(locals));

	public function getParams():Array<TySymbol>
		return params.copy();

	/**
		Parameters materialized for executable backend projection. Replaces only proven ununified
		`OpenFunctionResult` monomorphs (`()->?`) with `Dynamic`, leaving `getParams()` untouched
		for typing and the typed signature oracle.
	**/
	public function getBackendParams():Array<TySymbol> {
		if (!inference.isSealed())
			return params.copy();
		final backend = inference.forBackendReplay();
		return [
			for (parameter in params) {
				final copied = new TySymbol(parameter.getName(), backend.localType(parameter), parameter.getIdentity(), parameter.getKind());
				final staticsOwner = parameter.getStaticsOwner();
				if (staticsOwner != null) copied.markStaticsOwner(staticsOwner);
				copied;
			}
		];
	}

	/** Every non-parameter declaration, including nested lambda and pattern bindings. **/
	public function getLocals():Array<TySymbol>
		return locals.copy();

	/**
		Locals materialized for executable backend projection, matching `createBodyReplay()`.
		Replaces only proven ununified `OpenFunctionResult` monomorphs (`()->?`) with `Dynamic`.
	**/
	public function getBackendLocals():Array<TySymbol> {
		if (!inference.isSealed())
			return locals.copy();
		final backend = inference.forBackendReplay();
		return [
			for (local in locals) {
				final copied = new TySymbol(local.getName(), backend.localType(local), local.getIdentity(), local.getKind());
				final staticsOwner = local.getStaticsOwner();
				if (staticsOwner != null) copied.markStaticsOwner(staticsOwner);
				copied;
			}
		];
	}

	public function getReturnType():TyType
		return returnType;

	/** Whether every unsolved leaf in `returnType` is a settled open function return (`()->?`). */
	public function isSettledOpenFunctionReturn():Bool
		return settledOpenFunctionReturn;

	/**
		Return type for executable backend projection. When `settledOpenFunctionReturn` proves that
		every remaining unknown leaf in `returnType` is an ununified `OpenFunctionResult` (`()->?`),
		erase those leaves to `Dynamic` so static targets select their erased runtime carrier while
		`getReturnType()` preserves `()->?` for typing and the oracle.
	**/
	public function getBackendReturnType():TyType
		return settledOpenFunctionReturn && returnType.hasUnknownComponent() ? eraseOpenFunctionReturn(returnType) : returnType;

	static function eraseOpenFunctionReturn(type:TyType):TyType {
		if (type == null || !type.hasUnknownComponent())
			return type;
		if (type.isUnknown())
			return TyType.fromHintText("Dynamic");
		if (type.isNullable()) {
			final inner = type.getNullableInner();
			return inner == null ? type : TyType.nullable(eraseOpenFunctionReturn(inner));
		}
		if (type.isFunction())
			return type.withFunctionTypes(type.getFunctionArguments().map(eraseOpenFunctionReturn), eraseOpenFunctionReturn(type.getFunctionReturn()));
		if (type.isAnonymous())
			return type.withAnonymousTypes(type.getAnonymousFieldTypes().map(eraseOpenFunctionReturn));
		final alias = type.getAliasDefinition();
		if (alias != null)
			return TyType.aliasApplication(alias, type.getTypeArguments().map(eraseOpenFunctionReturn));
		final nominal = type.getNominalIdentity();
		if (nominal != null && type.getTypeArguments().length > 0)
			return TyType.nominal(nominal, type.getTypeArguments().map(eraseOpenFunctionReturn));
		return type;
	}

	public function getReturnExprType():TyType
		return returnExprType;

	/** Report whether an unqualified member read occurs without an instance receiver. **/
	public function isStaticContext():Bool
		return staticContext;

	/** Generic declarations visible to local annotations, with nearer method parameters last. */
	public function getTypeParameters():Array<TyTypeParameterId>
		return typeParameters.copy();

	/**
		Next deterministic local declaration ordinal in this function's source traversal.
		Used to assign stable `TyNestedFunctionId` identities before the local function's
		own `NamedFunction` symbol is declared.
	**/
	public function nextLocalOrdinal():Int
		return params.length + locals.length;

	/**
		Temporarily expose inner local-function type parameters while typing or replaying
		that local function's signature, constraints, defaults, and body. Appending places
		inner binders last so `resolveTypeUse` resolves shadowed names innermost-first.
	**/
	public function withTypeParameters<T>(additional:Array<TyTypeParameterId>, action:() -> T):T {
		if (additional == null || additional.length == 0)
			return action();
		for (parameter in additional)
			typeParameters.push(parameter);
		try {
			final result = action();
			for (_ in additional)
				typeParameters.pop();
			return result;
		} catch (error:Dynamic) {
			for (_ in additional)
				typeParameters.pop();
			throw error;
		}
	}

	/**
		Start a separate function at the current lexical declaration point.

		Copy visibility, not inference slots: later outer declarations stay hidden,
		but refinements to an already visible symbol remain shared. Parameters and
		locals belong to the new function and shadow enclosing bindings. The visible
		set is not a capture-use list; typed body construction must record actual reads.
		A permitted recursive self declaration must already exist in the outer scope.
	**/
	public function createNestedFunction(input:TyNestedFunctionEnvInput):TyFunctionEnv {
		if (input.identity == null || input.identity.getOwnerIdentity() != ownerIdentity)
			throw "nested function identity does not belong to the enclosing function";
		final nestedOwner = input.identity.getCanonicalKey();
		final nestedParams = new Array<TySymbol>();
		for (index in 0...input.parameters.length) {
			final parameter = input.parameters[index];
			nestedParams.push(new TySymbol(parameter.name, parameter.type, TyLocalId.forSourceDeclaration(nestedOwner, index, Parameter, parameter.name),
				Parameter));
		}
		final generics = typeParameters.copy();
		for (index in 0...input.typeParameterNames.length)
			generics.push(TyTypeParameterId.nestedFunction(input.identity, index, input.typeParameterNames[index]));
		final nested = new TyFunctionEnv(input.name, nestedParams, [], input.returnType, input.returnExprType, nestedOwner, null, false, 0, staticContext,
			null, null, generics);
		nested.untypedContext = untypedContext;
		nested.privateAccess = privateAccess;
		nested.speculative = speculative;
		for (symbol in enclosingSymbols)
			nested.enclosingSymbols.push(symbol);
		for (parameter in params)
			nested.enclosingSymbols.push(parameter);
		for (scope in scopes)
			for (symbol in scope)
				nested.enclosingSymbols.push(symbol);
		return nested;
	}

	/** Preserve definition-time visibility when deriving a replay or sealed return environment. */
	function withEnclosingSymbolsFrom(source:TyFunctionEnv):TyFunctionEnv {
		untypedContext = source.untypedContext;
		privateAccess = source.privateAccess;
		speculative = source.speculative;
		retainedBody = source.retainedBody;
		for (symbol in source.enclosingSymbols)
			enclosingSymbols.push(symbol);
		return this;
	}

	/** Preserve the exact symbol catalog and active scopes while sealing return facts. **/
	public function withReturnTypes(finalReturnType:TyType, finalReturnExprType:TyType, settledOpenFunction:Bool = false):TyFunctionEnv
		return new TyFunctionEnv(name, params, locals, finalReturnType, finalReturnExprType, ownerIdentity, scopes, replayMode, replayCursor, staticContext,
			controlScope == null ? null : controlScope.copy(), inference, typeParameters, settledOpenFunction).withEnclosingSymbolsFrom(this);

	/**
		Derive an immutable environment view with declarations removed from the frozen local
		catalog (for example, locals declared exclusively inside pruned inactive `__feature__`
		branches). Preserves exact identities, declaration order, parameter catalog, scopes,
		control scope, and sealed inference facts without mutating the source environment.
	**/
	public function withoutLocals(prunedKeys:StringMap<Bool>):TyFunctionEnv {
		if (replayMode)
			throw "cannot prune locals from an active replay environment";
		if (prunedKeys == null)
			return this;
		final retainedLocals = new Array<TySymbol>();
		var removed = false;
		for (local in locals) {
			if (prunedKeys.exists(local.getIdentity().getCanonicalKey())) {
				removed = true;
			} else {
				retainedLocals.push(local);
			}
		}
		if (!removed)
			return this;
		final retainedScopes = [
			for (scope in scopes) [
				for (symbol in scope)
					if (!prunedKeys.exists(symbol.getIdentity().getCanonicalKey())) symbol
			]
		];
		final derived = new TyFunctionEnv(name, params, retainedLocals, returnType, returnExprType, ownerIdentity, retainedScopes, false, 0, staticContext,
			controlScope == null ? null : controlScope.copy(), inference, typeParameters, settledOpenFunctionReturn).withEnclosingSymbolsFrom(this);
		derived.setDeclaration(declaration);
		return derived;
	}

	/** Source control requires a catalog tied to the current owning function revision. */
	public function requireControlScope():TyControlScope {
		if (controlScope == null)
			throw "source control requires a revision-owned function environment";
		return controlScope;
	}

	/** Synthetic declaration-only environments do not establish an executing source function. */
	public function getRootControlTarget():Null<TyControlTarget>
		return controlScope == null ? null : controlScope.getRoot();

	/** Expression-syntax probes can lack an executing source function. */
	public function currentSourceReturns():Null<TyFunctionReturnState>
		return controlScope == null ? null : controlScope.currentReturns();

	/** Begin a nested source scope. **/
	public function enterLexicalScope():Void
		scopes.push([]);

	/** Keep the method signature immutable. Nested blocks inherit these facts until the case exits. */
	public function refineCase(bindings:StringMap<TyType>):Void
		caseBindings.push({depth: scopes.length, bindings: bindings});

	/** Two linked parameters can still be open. They remain rigid until a constructor fixes them. */
	public function hasCaseEquations():Bool
		return caseBindings.length != 0;

	/** A changed destination needs a local check before the enclosing join can use its declared type. */
	public function caseOverride(type:TyType):Null<TyType> {
		if (caseBindings.length == 0 || !type.hasTypeParameter())
			return null;
		var result = type;
		for (entry in caseBindings)
			result = TyTypeSubstitution.apply(result, entry.bindings);
		return result.getSemanticKey() == type.getSemanticKey() ? null : result;
	}

	public function caseType(type:TyType):TyType
		return caseOverride(type) ?? type;

	/** End the nearest source scope without removing its declarations from the catalog. **/
	public function exitLexicalScope():Void {
		if (scopes.length <= 1)
			throw "cannot exit the root function-local scope";
		if (caseBindings.length > 0 && caseBindings[caseBindings.length - 1].depth == scopes.length)
			caseBindings.pop();
		scopes.pop();
	}

	/**
		Declare or replay one local in deterministic source traversal order.

		In the typer pass this allocates the identity and appends it to the
		function catalog. In typed-body replay it consumes the corresponding
		already-typed symbol and fails if the two traversals disagree.
	**/
	public function declareLocal(name:String, ty:TyType, kind:TyLocalDeclarationKind = Variable):TySymbol {
		if (replayMode)
			return replayLocal(name, kind);
		final symbol = new TySymbol(name, ty, TyLocalId.forSourceDeclaration(ownerIdentity, params.length + locals.length, kind, name), kind);
		locals.push(symbol);
		scopes[scopes.length - 1].push(symbol);
		return symbol;
	}

	function replayLocal(name:String, kind:TyLocalDeclarationKind):TySymbol {
		if (replayCursor >= locals.length)
			throw "typed local declaration replay produced more declarations than typing for " + ownerIdentity;
		final symbol = locals[replayCursor++];
		if (symbol.getName() != (name == null ? "" : name) || symbol.getKind() != kind)
			throw "typed local declaration replay mismatch for "
				+ ownerIdentity
				+ ": expected "
				+ TyLocalDeclarationKindTools.canonicalName(kind)
				+ " "
				+ name
				+ " but typing recorded "
				+ TyLocalDeclarationKindTools.canonicalName(symbol.getKind())
				+ " "
				+ symbol.getName();
		scopes[scopes.length - 1].push(symbol);
		return symbol;
	}

	/** Resolve locals, then parameters, then the enclosing bindings visible at definition time. **/
	public function resolveSymbol(name:String):Null<TySymbol> {
		var scopeIndex = scopes.length;
		while (scopeIndex > 0) {
			scopeIndex--;
			final scope = scopes[scopeIndex];
			var symbolIndex = scope.length;
			while (symbolIndex > 0) {
				symbolIndex--;
				final symbol = scope[symbolIndex];
				if (symbol.getName() == name)
					return symbol;
			}
		}
		var parameterIndex = params.length;
		while (parameterIndex > 0) {
			parameterIndex--;
			final parameter = params[parameterIndex];
			if (parameter.getName() == name)
				return parameter;
		}
		var enclosingIndex = enclosingSymbols.length;
		while (enclosingIndex > 0) {
			final symbol = enclosingSymbols[--enclosingIndex];
			if (symbol.getName() == name)
				return symbol;
		}
		return null;
	}

	public function resolveLocal(name:String):TyType {
		final symbol = resolveSymbol(name);
		return symbol == null ? TyType.unknown() : symbol.getType();
	}

	/**
		Create the lexical replay used to build immutable typed nodes.

		Parameters begin visible; ordinary locals become visible only when their
		source declaration is encountered during the second traversal. Pass
		`semanticTypes = true` when building macro-visible `Context.typeExpr` trees so
		unconstrained monomorphs stay `Unknown` instead of erasing to backend `Dynamic`.
	**/
	public function createBodyReplay(semanticTypes:Bool = false):TyFunctionEnv {
		final replayInference = if (!inference.isSealed()) inference else semanticTypes ? inference.forSemanticReplay() : inference.forBackendReplay();
		function replaySymbol(symbol:TySymbol):TySymbol {
			final type = inference.isSealed() ? replayInference.localType(symbol) : symbol.getType();
			final copied = new TySymbol(symbol.getName(), type, symbol.getIdentity(), symbol.getKind());
			final staticsOwner = symbol.getStaticsOwner();
			if (staticsOwner != null)
				copied.markStaticsOwner(staticsOwner);
			return copied;
		}
		final replayParams = [for (parameter in params) replaySymbol(parameter)];
		final replayLocals = [for (local in locals) replaySymbol(local)];
		return new TyFunctionEnv(name, replayParams, replayLocals, semanticTypes ? returnType : getBackendReturnType(), returnExprType, ownerIdentity, [[]],
			true, 0, staticContext, controlScope == null ? null : controlScope.createReplay(), replayInference, typeParameters,
			settledOpenFunctionReturn).withEnclosingSymbolsFrom(this);
	}

	/** Reject a builder traversal that silently skipped typed declarations. **/
	public function assertReplayComplete():Void {
		if (!replayMode)
			throw "typed local replay completion checked outside replay mode";
		if (replayCursor != locals.length)
			throw "typed local declaration replay consumed "
				+ replayCursor
				+ " of "
				+ locals.length
				+ " declarations for "
				+ ownerIdentity;
		if (scopes.length != 1)
			throw "typed local declaration replay left nested scopes open for " + ownerIdentity;
		if (controlScope != null)
			controlScope.assertReplayComplete();
	}

	/**
		Create an isolated snapshot for speculative expression inference.

		The copy preserves exact identities, active lexical scopes, and replay
		position while giving every symbol its own mutable type slot.
	**/
	public function copyForInference():TyFunctionEnv
		return copyWithInference(inference.fork());

	/**
		Derive an isolated speculative environment for standalone expression typing and
		`TypedBodyBuilder` replay (for example `Context.typeExpr` inside a call-site prefix scope).

		Every currently visible enclosing symbol, parameter, and prefix local is cloned into
		`enclosingSymbols` in outer-to-inner order so lexical shadowing and `this`/type-parameter
		visibility match the call site, while `locals`, `controlScope`, and `TyFunctionInference`
		start empty so `assertReplayComplete()` checks only the standalone expression itself.
	**/
	public function copyForStandaloneReplay(expression:HxExpr):TyFunctionEnv {
		final copies = new StringMap<TySymbol>();
		function copySymbol(symbol:TySymbol):TySymbol {
			final key = symbol.getIdentity().getCanonicalKey();
			final existing = copies.get(key);
			if (existing != null)
				return existing;
			final symbolType = inference != null ? inference.localType(symbol) : symbol.getType();
			final copied = new TySymbol(symbol.getName(), symbolType, symbol.getIdentity(), symbol.getKind());
			final staticsOwner = symbol.getStaticsOwner();
			if (staticsOwner != null)
				copied.markStaticsOwner(staticsOwner);
			copies.set(key, copied);
			return copied;
		}
		final expressionRevision = TypedBodyFingerprint.forExpression(expression);
		final standaloneControls = controlScope != null ? controlScope.forStandaloneReplay(expressionRevision) : new TyControlScope(ownerIdentity,
			expressionRevision, Initializer);
		final standalone = new TyFunctionEnv(name, [], [], returnType, returnExprType, ownerIdentity, [[]], false, 0, staticContext, standaloneControls,
			new TyFunctionInference(ownerIdentity), typeParameters, settledOpenFunctionReturn);
		standalone.untypedContext = untypedContext;
		standalone.privateAccess = privateAccess;
		standalone.speculative = true;
		for (entry in protocolSources)
			standalone.protocolSources.push(entry);
		standalone.retainedBody = retainedBody;
		for (symbol in enclosingSymbols)
			standalone.enclosingSymbols.push(copySymbol(symbol));
		for (parameter in params)
			standalone.enclosingSymbols.push(copySymbol(parameter));
		for (scope in scopes)
			for (symbol in scope)
				standalone.enclosingSymbols.push(copySymbol(symbol));
		return standalone;
	}

	/**
		Select indexed helpers over operands already traversed in this environment.
		Both lexical catalogs stay unchanged: committing copied declarations would
		otherwise lose the source identities required by typed-body replay.
	 */
	public function copyForIndexedSelection(trial:TyIndexedUpdateTrial):TyFunctionEnv {
		if (trial == null || trial.parent != inference || trial.committed)
			throw "indexed selection belongs to another lexical environment";
		final copied = copyWithInference(trial.candidate);
		trial.environmentsUnchanged.push(unchangedForIndexedSelection());
		trial.environmentsUnchanged.push(copied.unchangedForIndexedSelection());
		return copied;
	}

	function unchangedForIndexedSelection():() -> Bool {
		final symbols = params.concat(locals).concat(enclosingSymbols);
		final types = symbols.map(symbol -> symbol.getType());
		final savedLocals = locals.copy();
		final savedEnclosing = enclosingSymbols.copy();
		final savedScopes = scopes.map(scope -> scope.copy());
		final savedCursor = replayCursor;
		final savedUntyped = untypedContext;
		final savedProtocol = protocolSources.copy();
		final savedBody = retainedBody;
		final controlUnchanged = controlScope == null ? () -> true : controlScope.unchangedForIndexedSelection();
		return function() {
			if (replayCursor != savedCursor
				|| untypedContext != savedUntyped
				|| protocolSources.length != savedProtocol.length
				|| retainedBody != savedBody
				|| locals.length != savedLocals.length
				|| enclosingSymbols.length != savedEnclosing.length
				|| scopes.length != savedScopes.length
				|| !controlUnchanged())
				return false;
			for (index in 0...protocolSources.length)
				if (protocolSources[index] != savedProtocol[index])
					return false;
			for (index in 0...symbols.length)
				if (symbols[index].getType() != types[index])
					return false;
			for (index in 0...locals.length)
				if (locals[index] != savedLocals[index])
					return false;
			for (index in 0...enclosingSymbols.length)
				if (enclosingSymbols[index] != savedEnclosing[index])
					return false;
			for (index in 0...scopes.length) {
				if (scopes[index].length != savedScopes[index].length)
					return false;
				for (ordinal in 0...scopes[index].length)
					if (scopes[index][ordinal] != savedScopes[index][ordinal])
						return false;
			}
			return true;
		};
	}

	function copyWithInference(selectedInference:TyFunctionInference):TyFunctionEnv {
		final copies = new StringMap<TySymbol>();
		function copySymbol(symbol:TySymbol):TySymbol {
			final key = symbol.getIdentity().getCanonicalKey();
			final existing = copies.get(key);
			if (existing != null)
				return existing;
			final copied = new TySymbol(symbol.getName(), symbol.getType(), symbol.getIdentity(), symbol.getKind());
			// A copy is the same declaration, so it keeps the class statics the local holds.
			final staticsOwner = symbol.getStaticsOwner();
			if (staticsOwner != null)
				copied.markStaticsOwner(staticsOwner);
			copies.set(key, copied);
			return copied;
		}
		final copiedParams = [for (parameter in params) copySymbol(parameter)];
		final copiedLocals = [for (local in locals) copySymbol(local)];
		final copiedScopes = [for (scope in scopes) [for (symbol in scope) copySymbol(symbol)]];
		// Speculative resolvers may introduce desugared lambda temporaries that are
		// not declarations in the sealed source traversal. They must allocate only
		// inside this copy instead of consuming the typed-body replay catalog.
		final copied = new TyFunctionEnv(name, copiedParams, copiedLocals, returnType, returnExprType, ownerIdentity, copiedScopes, false, 0, staticContext,
			controlScope == null ? null : controlScope.copyForInference(), selectedInference, typeParameters, settledOpenFunctionReturn);
		copied.untypedContext = untypedContext;
		copied.privateAccess = privateAccess;
		for (entry in caseBindings)
			copied.caseBindings.push(entry);
		copied.speculative = true;
		for (entry in protocolSources)
			copied.protocolSources.push(entry);
		copied.retainedBody = retainedBody;
		for (symbol in enclosingSymbols)
			copied.enclosingSymbols.push(copySymbol(symbol));
		return copied;
	}
}
