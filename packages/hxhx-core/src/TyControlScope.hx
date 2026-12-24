import TyControlTarget.TyControlTargetKind;

/**
	Records and replays the exact function and loop destinations selected by typing.

	The root function remains active throughout its body. Lexical brace scopes do
	not enter this stack. A nested function hides enclosing loops from break and
	continue, while returns select the nearest active function.
	Speculative inference receives copied mutable state and cannot consume replay.
	A field initializer has its own root identity but cannot receive a return.
 */
class TyControlScope {
	final ownerIdentity:String;
	final sourceRevision:String;
	final targets:Array<TyControlTarget>;
	final active:Array<TyControlTarget>;
	var baseDepth:Int;
	var replay:Bool;
	var cursor:Int;
	final returnStates:Array<TyFunctionReturnState>;
	final baseReturnStates:Array<TyFunctionReturnState>;
	final brokenTargets:Array<TyControlTarget>;
	final continuedTargets:Array<TyControlTarget>;

	public function new(ownerIdentity:String, sourceRevision:String, rootKind:TyControlTargetKind = Function) {
		if (rootKind == Loop)
			throw "control scope root must be a function or initializer";
		this.ownerIdentity = ownerIdentity;
		this.sourceRevision = sourceRevision;
		this.targets = [
			new TyControlTarget({
				ownerIdentity: ownerIdentity,
				sourceRevision: sourceRevision,
				ordinal: 0,
				kind: rootKind,
				sourceIdentity: "root"
			})
		];
		this.active = [targets[0]];
		this.baseDepth = 1;
		this.replay = false;
		this.cursor = 1;
		this.returnStates = [];
		this.baseReturnStates = [];
		this.brokenTargets = [];
		this.continuedTargets = [];
	}

	/** Internal copies preserve immutable target objects and isolate each mutable traversal. */
	static function copyState(source:TyControlScope, replay:Bool, reset:Bool):TyControlScope {
		final result = new TyControlScope(source.ownerIdentity, source.sourceRevision, source.getRoot().getKind());
		result.targets.resize(0);
		for (target in source.targets)
			result.targets.push(target);
		result.active.resize(0);
		if (reset) {
			for (index in 0...source.baseDepth)
				result.active.push(source.targets[index]);
		} else {
			for (target in source.active)
				result.active.push(target);
		}
		result.baseDepth = source.baseDepth;
		result.cursor = reset ? source.baseDepth : source.cursor;
		result.replay = replay;
		for (state in source.baseReturnStates)
			result.baseReturnStates.push(new TyFunctionReturnState(state.target, state.expected));
		if (reset) {
			for (state in source.baseReturnStates)
				result.returnStates.push(new TyFunctionReturnState(state.target, state.expected));
		} else {
			for (state in source.returnStates)
				result.returnStates.push(state.copy());
			for (broken in source.brokenTargets)
				result.brokenTargets.push(broken);
			for (continued in source.continuedTargets)
				result.continuedTargets.push(continued);
		}
		return result;
	}

	/**
		Derive a fresh control scope for standalone expression typing/replay (such as `Context.typeExpr`
		at a macro call site) that preserves the currently active enclosing function/loop control stack
		and active return states without retaining targets from sibling prefix statements.
	**/
	public function forStandaloneReplay(newSourceRevision:String):TyControlScope {
		final result = new TyControlScope(ownerIdentity, newSourceRevision, active[0].getKind());
		result.targets.resize(0);
		result.active.resize(0);
		for (index in 0...active.length) {
			final cloned = new TyControlTarget({
				ownerIdentity: ownerIdentity,
				sourceRevision: newSourceRevision,
				ordinal: index,
				kind: active[index].getKind(),
				sourceIdentity: index == 0 ? "root" : "enclosing:" + index,
				parent: index == 0 ? null : result.targets[index - 1]
			});
			result.targets.push(cloned);
			result.active.push(cloned);
		}
		result.baseDepth = result.targets.length;
		result.cursor = result.targets.length;
		for (state in returnStates) {
			var matched = -1;
			for (index in 0...active.length)
				if (active[index] == state.target)
					matched = index;
			if (matched >= 0) {
				final target = result.targets[matched];
				result.baseReturnStates.push(new TyFunctionReturnState(target, state.expected));
				result.returnStates.push(new TyFunctionReturnState(target, state.expected));
			}
		}
		return result;
	}

	public function copy():TyControlScope
		return copyState(this, replay, false);

	public function createReplay():TyControlScope
		return copyState(this, true, true);

	public function copyForInference():TyControlScope
		return copyState(this, false, false);

	/** Indexed helper selection consumes retained operands; it cannot add source control destinations or returns. */
	@:allow(TyFunctionEnv)
	function unchangedForIndexedSelection():() -> Bool {
		final savedTargets = targets.copy();
		final savedActive = active.copy();
		final savedStates = returnStates.copy();
		final savedValues = savedStates.map(state -> state.getValues());
		final savedBroken = brokenTargets.copy();
		final savedContinued = continuedTargets.copy();
		final savedCursor = cursor;
		final savedReplay = replay;
		return function() {
			if (cursor != savedCursor
				|| replay != savedReplay
				|| targets.length != savedTargets.length
				|| active.length != savedActive.length
				|| returnStates.length != savedStates.length
				|| brokenTargets.length != savedBroken.length
				|| continuedTargets.length != savedContinued.length)
				return false;
			for (index in 0...targets.length)
				if (targets[index] != savedTargets[index])
					return false;
			for (index in 0...active.length)
				if (active[index] != savedActive[index])
					return false;
			for (index in 0...brokenTargets.length)
				if (brokenTargets[index] != savedBroken[index])
					return false;
			for (index in 0...continuedTargets.length)
				if (continuedTargets[index] != savedContinued[index])
					return false;
			for (index in 0...returnStates.length) {
				if (returnStates[index] != savedStates[index])
					return false;
				final values = returnStates[index].getValues();
				if (values.length != savedValues[index].length)
					return false;
				for (ordinal in 0...values.length)
					if (values[ordinal].term != savedValues[index][ordinal].term
						|| values[ordinal].position != savedValues[index][ordinal].position)
						return false;
			}
			return true;
		};
	}

	public function getRoot():TyControlTarget
		return targets[0];

	/** Start return collection only after entering its exact source function. */
	public function beginReturns(target:TyControlTarget, expected:Null<TyType>):Void {
		if (returnTarget() != target)
			throw "return collection requires the active function target";
		returnStates.push(new TyFunctionReturnState(target, expected));
	}

	public function currentReturns():Null<TyFunctionReturnState> {
		if (returnStates.length == 0)
			return null;
		final state = returnStates[returnStates.length - 1];
		return state.target == returnTarget() ? state : null;
	}

	public function finishReturns(target:TyControlTarget):Array<TyFunctionReturnState.TyReturnEvidence> {
		final state = currentReturns();
		if (state == null || state.target != target)
			throw "return collection ended outside its function";
		returnStates.pop();
		return state.getValues();
	}

	/** Enter a source function or loop in the same preorder used by typed-body replay. */
	public function enter(kind:TyControlTargetKind, sourceIdentity:String):TyControlTarget {
		if (kind == Initializer)
			throw "initializer control identity must be a traversal root";
		final target = if (replay) {
			if (cursor >= targets.length)
				throw "control target replay produced more targets than typing";
			final recorded = targets[cursor++];
			if (recorded.getKind() != kind
				|| recorded.getSourceIdentity() != sourceIdentity
				|| recorded.getParent() != active[active.length - 1])
				throw "control target replay differs from source traversal";
			recorded;
		} else {
			final allocated = new TyControlTarget({
				ownerIdentity: ownerIdentity,
				sourceRevision: sourceRevision,
				ordinal: targets.length,
				kind: kind,
				sourceIdentity: sourceIdentity,
				parent: active[active.length - 1]
			});
			targets.push(allocated);
			allocated;
		};
		active.push(target);
		return target;
	}

	public function exit(target:TyControlTarget):Void {
		if (active.length <= baseDepth || active[active.length - 1] != target)
			throw "control scope exit does not match its active target";
		active.pop();
	}

	public function returnTarget():TyControlTarget {
		var index = active.length;
		while (index > 0) {
			final target = active[--index];
			if (target.getKind() == Function)
				return target;
		}
		throw "return has no enclosing function";
	}

	public function loopTarget():Null<TyControlTarget> {
		var index = active.length;
		while (index > 0) {
			final target = active[--index];
			switch target.getKind() {
				case Loop:
					return target;
				case Function | Initializer:
					return null;
			}
		}
		return null;
	}

	/** Record that a syntactic `break` targeted `target`, so infinite loops know they can exit normally. */
	public function noteBreak(target:TyControlTarget):Void {
		if (target == null)
			return;
		if (brokenTargets.indexOf(target) < 0)
			brokenTargets.push(target);
	}

	public function hasBreak(target:TyControlTarget):Bool {
		return target != null && brokenTargets.indexOf(target) >= 0;
	}

	/** Record that a syntactic `continue` targeted `target`, so do-while loops know control can reach the loop condition. */
	public function noteContinue(target:TyControlTarget):Void {
		if (target == null)
			return;
		if (continuedTargets.indexOf(target) < 0)
			continuedTargets.push(target);
	}

	public function hasContinue(target:TyControlTarget):Bool {
		return target != null && continuedTargets.indexOf(target) >= 0;
	}

	public function assertReplayComplete():Void {
		if (!replay || cursor != targets.length || active.length != baseDepth || returnStates.length != baseReturnStates.length)
			throw "control target replay did not consume the exact source traversal";
	}
}
