/** Checked body facts retain inputs; an inferred result also requires evidence on every value-returning path. */
typedef TyMethodBodyResult = {
	final type:TyType;
	final complete:Bool;
	final parameters:Array<TyType>;

	/** The result came from the method's own recursive call, bound by a use before any return. */
	@:optional final selfBound:Bool;

	/** Every unsolved leaf in `type` is a settled open function return (`()->?`), not a missing fact. */
	@:optional final openFunctionResult:Bool;
}

private typedef CheckedMethodResult = {
	final declaration:TyDeclarationInfo;
	final fingerprint:String;
	final type:TyType;
	final parameters:Array<TyType>;
	final assumptions:Array<String>;
	final selfBound:Bool;
	final openFunctionResult:Bool;
}

/** Recursive reads can use a candidate only while its owning body is being rechecked. */
private typedef MethodResultFrame = {
	final type:TyType;
	final parameters:Array<TyType>;
	final assumptions:haxe.ds.StringMap<Bool>;
	var recursive:Bool;
	final selfBound:Bool;
	var boundResult:Null<TyType>;
}

/**
	Request-owned checked body inputs and results, separate from immutable declaration headers.
	The shared typer supplies the declaring-module computation. Targets and structural
	checks can consume its result without rewriting source annotations or binder owners.
	Recursive candidates come only from body evidence and must survive another pass.
	Incomplete cycles remain unresolved rather than publishing a guessed type.
 */
class TyMethodBodyResults {
	final checked = new haxe.ds.StringMap<CheckedMethodResult>();
	final active = new haxe.ds.StringMap<MethodResultFrame>();
	var infer:Null<TyDeclarationInfo->TyMethodBodyResult>;

	final methodInputs:TyMethodInputState;
	final fieldInitializerTypes:Null<TyFieldInitializerTypes>;
	var inputRevision:Int = -1;
	var rebindRevision:Int = 0;

	public function new(?methodInputs:TyMethodInputState, ?fieldInitializerTypes:TyFieldInitializerTypes) {
		this.methodInputs = methodInputs == null ? new TyMethodInputState() : methodInputs;
		this.fieldInitializerTypes = fieldInitializerTypes;
	}

	/** Monotonic counter bumped whenever lazy expression-macro expansion rebinds a module's AST. */
	public function getRebindRevision():Int
		return rebindRevision;

	/**
		Invalidate cached body-inference results after lazy expression-macro expansion replaces a
		module's parsed declarations in place, forcing callers to re-check against the expanded AST.
	**/
	public function noteSourceRebind():Void {
		rebindRevision++;
		checked.clear();
		inputRevision = currentRevision();
	}

	function currentRevision():Int
		return methodInputs.getRevision() + (fieldInitializerTypes == null ? 0 : fieldInitializerTypes.getRevision()) + rebindRevision;

	/** The typing request supplies its current loader; inference itself stays in the shared typer. */
	public function configure(infer:TyDeclarationInfo->TyMethodBodyResult):Void {
		this.infer = infer;
	}

	public function result(declaration:TyDeclarationInfo):TyType {
		return checkedResult(declaration, false);
	}

	/** Whether `declaration` already has a settled checked result in this revision. */
	public function hasChecked(declaration:TyDeclarationInfo):Bool {
		if (declaration == null)
			return false;
		if (inputRevision != currentRevision()) {
			checked.clear();
			inputRevision = currentRevision();
		}
		return checked.exists(declaration.getIdentity().getCanonicalKey());
	}

	/** Whether `declaration` settled with an open function-return monomorph (`()->?`) rather than a missing fact. */
	public function isSettledOpenFunction(declaration:TyDeclarationInfo):Bool {
		if (declaration == null)
			return false;
		if (inputRevision != currentRevision()) {
			checked.clear();
			inputRevision = currentRevision();
		}
		final existing = checked.get(declaration.getIdentity().getCanonicalKey());
		return existing != null && existing.openFunctionResult;
	}

	/** Snapshot every active frame's `boundResult` so unconverged or aborted nested passes cannot latch outer frames. */
	function snapshotActiveBounds():haxe.ds.StringMap<Null<TyType>> {
		final snapshot = new haxe.ds.StringMap<Null<TyType>>();
		for (name => frame in active)
			snapshot.set(name, frame.boundResult);
		return snapshot;
	}

	/** Restore outer active frames' `boundResult` values captured before an unconverged or aborted pass. */
	function restoreActiveBounds(snapshot:haxe.ds.StringMap<Null<TyType>>):Void {
		for (name => bound in snapshot) {
			final frame = active.get(name);
			if (frame != null)
				frame.boundResult = bound;
		}
	}

	/** Whether `declaration` is currently being typed on the call stack. */
	public function isActive(declaration:TyDeclarationInfo):Bool
		return declaration != null && active.exists(declaration.getIdentity().getCanonicalKey());

	/** Whether `declaration` is currently active on the call stack with an open (not yet fixed) return type. */
	public function isActiveOpen(declaration:TyDeclarationInfo):Bool {
		if (declaration == null || !declaration.getSignature().getReturnType().isUnknown())
			return false;
		final frame = active.get(declaration.getIdentity().getCanonicalKey());
		return frame != null && frame.type.isUnknown();
	}

	/**
		Record the first concrete return type that a mutually recursive callee inferred for an
		enclosing active method whose own return is still open. In Haxe 4.3.7, `A` calling `B`
		which passes `A()` to a typed destination binds `A`'s return monomorph before `A`'s own
		`return` statements run (e.g. `haxe.Template.parseBlock` -> `parse` -> `parseBlock`).
	**/
	public function observeActiveResult(declaration:TyDeclarationInfo, type:TyType):Void {
		if (declaration == null || type == null)
			return;
		final frame = active.get(declaration.getIdentity().getCanonicalKey());
		if (frame == null || !frame.type.isUnknown() || frame.boundResult != null)
			return;
		if (type.isUnknown() || type.hasUnknownComponent() || type.isDynamic() || type.isNullLiteral() || type.isVoid() || type.isNoNormalCompletion()
			|| type.hasTypeParameter() || type.hasOpenMethodParameter())
			return;
		frame.boundResult = type;
	}

	/** The return type a mutually recursive callee already bound onto `declaration`'s active frame, if any. */
	public function activeBoundResult(declaration:TyDeclarationInfo):Null<TyType> {
		if (declaration == null)
			return null;
		final frame = active.get(declaration.getIdentity().getCanonicalKey());
		return frame == null ? null : frame.boundResult;
	}

	/**
		Track a direct top-level `typeFunction` call on the active stack so a mutually recursive
		callee can observe and constrain this method's open return just as when typed on demand.
		Because `trackDirect` runs only for open-return declarations (`frame.type == Unknown`), any
		dependent cached during a mutual cycle assumed `Unknown` for this method and is discarded
		on exit (matching `checkedResult`) before caching this method's own settled result.
	**/
	public function trackDirect(declaration:TyDeclarationInfo, run:(TyMethodBodyResult->Void)->TyFunctionEnv, ?onSettledRecursive:Void->Void):TyFunctionEnv {
		final key = declaration.getIdentity().getCanonicalKey();
		final beforeRevision = currentRevision();
		final prior = [for (name in checked.keys()) name];
		final savedBounds = snapshotActiveBounds();
		function discardDependents():Void {
			for (name in [for (entry in checked.keys()) entry])
				if (prior.indexOf(name) < 0 && checked.get(name).assumptions.indexOf(key) >= 0)
					checked.remove(name);
		}
		final frame:MethodResultFrame = {
			type: declaration.getSignature().getReturnType(),
			parameters: methodInputs.signature(declaration, declaration.getSignature()).getArgs(),
			assumptions: new haxe.ds.StringMap(),
			recursive: false,
			selfBound: false,
			boundResult: null
		};
		var captured:Null<TyMethodBodyResult> = null;
		active.set(key, frame);
		final value = try {
			run(result -> captured = result);
		} catch (error:haxe.Exception) {
			active.remove(key);
			restoreActiveBounds(savedBounds);
			discardDependents();
			throw error;
		}
		active.remove(key);
		if (beforeRevision != currentRevision()) {
			// A nested call or field write advanced the inference revision; clear any tentative
			// entries populated under the new revision before the enclosing module restarts.
			checked.clear();
			inputRevision = currentRevision();
			return value;
		}
		if (frame.recursive) {
			final source = declaration.getSourceDeclaration();
			final settled = captured != null && !captured.type.isUnknown() && captured.complete;
			discardDependents();
			if (settled && source != null && HxFunctionDecl.getHasBody(source)) {
				final fingerprint = sourceFingerprint(source);
				checked.set(key, {
					declaration: declaration,
					fingerprint: fingerprint,
					type: captured.type,
					parameters: parameters(declaration, captured.parameters),
					assumptions: [for (name in frame.assumptions.keys()) if (active.exists(name)) name],
					selfBound: captured.selfBound == true,
					openFunctionResult: captured.openFunctionResult == true
				});
				if (onSettledRecursive != null)
					onSettledRecursive();
			}
		}
		return value;
	}

	/**
		Propagate reads of unfinished candidates to every enclosing computation.
		A checked child can still depend on an outer candidate, so cache hits must
		carry those assumptions too. Completed candidates no longer constrain reuse.
	 */
	function recordAssumptions(assumptions:Array<String>):Void {
		for (key in assumptions)
			if (active.exists(key))
				for (frame in active)
					frame.assumptions.set(key, true);
	}

	/** Written input annotations remain authoritative; only omitted slots consume checked body facts. */
	function parameters(declaration:TyDeclarationInfo, inferred:Array<TyType>):Array<TyType> {
		final original = declaration.getSignature().getArgs();
		if (inferred.length != original.length)
			throw "method body input count differs from its declaration";
		final source = declaration.getSourceDeclaration();
		final arguments = source == null ? [] : HxFunctionDecl.getArgs(source);
		return [
			for (index in 0...original.length) {
				final hint = index < arguments.length ? HxFunctionArg.getTypeHint(arguments[index]) : "written";
				original[index].isUnknown()
			&& (hint == null || StringTools.trim(hint).length == 0) ? inferred[index] : original[index];
			}
		];
	}

	function checkedResult(declaration:TyDeclarationInfo, includeInputs:Bool):TyType {
		// New caller or field-assignment evidence can change a callee result and its transitive users.
		// Discard cached computations, never mutate a previously returned type.
		if (inputRevision != currentRevision()) {
			checked.clear();
			inputRevision = currentRevision();
		}
		final written = declaration.getSignature().getReturnType();
		if (!written.isUnknown() && !includeInputs)
			return written;
		final source = declaration.getSourceDeclaration();
		if (source == null || !HxFunctionDecl.getHasBody(source))
			return written;
		final key = declaration.getIdentity().getCanonicalKey();
		final fingerprint = sourceFingerprint(source);
		final existing = checked.get(key);
		if (existing != null) {
			if (existing.declaration != declaration || existing.fingerprint != fingerprint)
				throw "method body result belongs to a changed declaration";
			recordAssumptions(existing.assumptions);
			return existing.type;
		}
		final pending = active.get(key);
		if (pending != null) {
			pending.recursive = true;
			recordAssumptions([key]);
			return pending.type;
		}
		if (infer == null)
			return written;
		final prior = [for (name in checked.keys()) name];
		function discardCandidateDependents():Void {
			for (name in [for (entry in checked.keys()) entry])
				if (prior.indexOf(name) < 0 && checked.get(name).assumptions.indexOf(key) >= 0)
					checked.remove(name);
		}
		var candidate = written;
		var candidateParameters = methodInputs.signature(declaration, declaration.getSignature()).getArgs();
		var candidateSelfBound = false;
		function identity(type:TyType, arguments:Array<TyType>):String {
			return CompilerCacheIdentity.encode([type.getSemanticKey()].concat(arguments.map(argument -> argument.getSemanticKey())));
		}
		final seen = new haxe.ds.StringMap<Bool>();
		while (true) {
			final savedBounds = snapshotActiveBounds();
			final frame:MethodResultFrame = {
				type: candidate,
				parameters: candidateParameters,
				assumptions: new haxe.ds.StringMap(),
				recursive: false,
				selfBound: candidateSelfBound,
				boundResult: candidateSelfBound ? candidate : null
			};
			active.set(key, frame);
			final beforeInputs = currentRevision();
			final selected = try {
				infer(declaration);
			} catch (error:haxe.Exception) {
				active.remove(key);
				restoreActiveBounds(savedBounds);
				discardCandidateDependents();
				throw error;
			}
			active.remove(key);
			if (beforeInputs != currentRevision()) {
				restoreActiveBounds(savedBounds);
				discardCandidateDependents();
				candidateParameters = methodInputs.signature(declaration, declaration.getSignature()).getArgs();
				continue;
			}
			final selectedType = written.isUnknown() ? selected.type : written;
			final selectedParameters = parameters(declaration, selected.parameters);
			final selectedIdentity = identity(selectedType, selectedParameters);
			final settled = !selectedType.isUnknown() && (written.isUnknown() ? selected.complete : !selectedType.hasUnknownComponent());
			if (settled && (!frame.recursive || selectedIdentity == identity(candidate, candidateParameters))) {
				checked.set(key, {
					declaration: declaration,
					fingerprint: fingerprint,
					type: selectedType,
					parameters: selectedParameters,
					// This candidate converged and has left active. Retain only unfinished outer assumptions.
					assumptions: [for (name in frame.assumptions.keys()) if (active.exists(name)) name],
					selfBound: selected.selfBound == true,
					openFunctionResult: selected.openFunctionResult == true
				});
				return selectedType;
			}
			// Reject facts and tentative outer-frame bindings that consumed this unconverged candidate;
			// unrelated completed helpers remain valid.
			restoreActiveBounds(savedBounds);
			discardCandidateDependents();
			if ((!settled && selectedType.hasUnknownComponent())
				|| (!selected.complete && selectedType.isDynamic())
				|| seen.exists(selectedIdentity))
				return TyType.unknown();
			seen.set(selectedIdentity, true);
			candidate = selectedType;
			candidateParameters = selectedParameters;
			candidateSelfBound = selected.selfBound == true;
		}
	}

	/**
		Recompute exact source identity on every lookup because parsed arrays remain mutable.
		Compact hashes can collide after an edit and must not authorize checked body facts.
		Input hints and omission rules belong to the identity alongside the executable body.
	 */
	static function sourceFingerprint(source:HxFunctionDecl):String {
		return CompilerCacheIdentity.encode([
			TypedBodyFingerprint.exactStatements(HxFunctionDecl.getBody(source)),
			HxFunctionDecl.getReturnTypeHint(source),
			CompilerCacheIdentity.encode(HxFunctionDecl.getMetadata(source)),
			TypedFunctionDefault.sourceIdentity(HxFunctionDecl.getArgs(source))
		]);
	}

	/**
		The candidate a recursive pass types with, when the previous pass took it from the
		method's own call bound by a use. Haxe 4.3.7's result monomorph is already bound then,
		so later returns unify with it rather than join (`Null<Node>` returns into `Node`).
	 */
	public function selfBoundCandidate(declaration:TyDeclarationInfo):Null<TyType> {
		final key = declaration.getIdentity().getCanonicalKey();
		final frame = active.get(key);
		if (frame != null)
			return frame.selfBound ? frame.type : null;
		// Publication types the body again with the checked result; it must select the same result.
		final existing = checked.get(key);
		return existing != null && existing.declaration == declaration && existing.selfBound ? existing.type : null;
	}

	/** Copy checked inputs and result; the original signature remains the declaration lookup key. */
	public function signature(declaration:TyDeclarationInfo):TyFunSig {
		final source = declaration.getSignature();
		final selected = checkedResult(declaration, source.getArgs().filter(argument -> argument.isUnknown()).length > 0);
		final key = declaration.getIdentity().getCanonicalKey();
		final existing = checked.get(key);
		final pending = active.get(key);
		final inputs = existing != null ? existing.parameters : pending != null ? pending.parameters : source.getArgs();
		if (selected.getSemanticKey() == source.getReturnType().getSemanticKey()
			&& CompilerCacheIdentity.encode(inputs.map(argument -> argument.getSemanticKey())) == CompilerCacheIdentity.encode(source.getArgs()
				.map(argument -> argument.getSemanticKey())))
			return methodInputs.signature(declaration, source);
		return methodInputs.signature(declaration,
			new TyFunSig(source.getName(), source.getIsStatic(), source.getArgNames(), inputs.copy(), source.getArgOptional(), source.getArgRest(), selected,
				source.getPos()));
	}
}
