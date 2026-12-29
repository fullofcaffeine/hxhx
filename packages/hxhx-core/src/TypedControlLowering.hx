import TypedExpr.TypedExprTag;

/** The statements evaluated before an optional value, with abrupt completion kept explicit. */
private typedef ControlValue = {
	final steps:Array<TypedExpr>;
	final value:Null<TypedExpr>;
	final completes:Bool;
}

/**
	An initializer executes these statements once before reading its final value.
	The statements and value share one local scope. Abrupt completion has no value
	and must not assign the field. This is an executable unit, not a new callable;
	functions authored inside it retain their own return destinations and captures.
 */
typedef LoweredFieldInitializer = {
	final steps:Array<TypedExpr>;
	final value:Null<TypedExpr>;
	final completes:Bool;
}

/**
	Lower source groups after typing has selected exact locals and return targets.

	The source tree stays immutable for macros and revision checks. The derived tree
	uses statement regions and declaration-owned temporaries, so a return in a value
	group still exits its authored function. Unsupported control combinations fail
	here instead of being hidden inside a newly created closure.
 */
class TypedControlLowering {
	static final passIdentity = "source-control-v40";

	final owner:String;
	var nextTemporary:Int = 0;
	var didLower:Bool = false;
	var activeLoop:Null<TyControlTarget> = null;
	var untypedContext:Bool = false;
	var hasTargetScope:Bool = false;
	final patternLoopTargets = new Array<TyControlTarget>();

	final rootTarget:Null<TyControlTarget>;

	/**
		Whether a control-valued right side may write `this` here: only in an
		instance constructor. See `requireThisDestination`.
	**/
	final constructorBody:Bool;

	function new(owner:String, rootTarget:Null<TyControlTarget>, constructorBody:Bool) {
		this.owner = owner;
		this.rootTarget = rootTarget;
		this.constructorBody = constructorBody;
	}

	public static function functionBody(fn:TypedFunction):TypedFunction {
		final environment = fn.getEnvironment();
		final declaration = fn.getSourceDeclaration();
		final constructorBody = HxFunctionDecl.getName(declaration) == "new" && !HxFunctionDecl.getIsStatic(declaration);
		final lowerer = new TypedControlLowering(fn.getStableIdentity(), environment == null ? null : environment.getRootControlTarget(), constructorBody);
		final defaults = [
			for (value in fn.getDefaults()) {
				final expression = value.getExpression();
				final plan = lowerer.value(expression, null);
				if (!plan.completes || plan.value == null) throw "named parameter default must produce a value";
				new TypedFunctionDefault(value.getParameterIndex(),
					plan.steps.length == 0 ? plan.value : TypedExpr.block(plan.steps.concat([plan.value]), expression.getType(), expression.getPosition()));
			}
		];
		var statements = lowerer.statements(fn.getBody().getStatements());
		if (!lowerer.didLower)
			return fn;
		if (lowerer.hasTargetScope) {
			if (lowerer.rootTarget == null)
				throw "native syntax scopes require an exact enclosing function";
			final region = TypedStatementControl.region(statements, lowerer.rootTarget, null).withControlTarget(lowerer.rootTarget);
			statements = [TypedStmt.expressionStmt(region, null)];
		}
		final result = fn.withBody(new TypedFunctionBody(statements, fn.getBody().getSourceFingerprint()), defaults);
		TypedBodyInvariant.assertFunction(result);
		return result;
	}

	/** Lower under the exact field owner without introducing a function return target. */
	public static function fieldInitializer(initializer:TypedFieldInitializer):LoweredFieldInitializer {
		final lowerer = new TypedControlLowering(initializer.getField().getCanonicalKey(), null, false);
		final plan = lowerer.value(initializer.getExpression(), null);
		return {steps: plan.steps, value: plan.value, completes: plan.completes};
	}

	function statements(inputs:Array<TypedStmt>):Array<TypedStmt> {
		final output = new Array<TypedStmt>();
		for (index in 0...inputs.length) {
			final loweredStatements = statement(inputs[index]);
			for (lowered in loweredStatements)
				output.push(lowered);
			if (loweredStatements.length != 0 && !statementCompletes(loweredStatements[loweredStatements.length - 1])) {
				if (index + 1 < inputs.length)
					didLower = true;
				break;
			}
		}
		return output;
	}

	/** Remove later siblings only after an unconditional exit from this lexical statement list. */
	static function statementCompletes(statement:TypedStmt):Bool {
		final children = statement.getStatements();
		return switch statement.getTag() {
			case Return | ReturnVoid | Throw | Break | Continue: false;
			case Expression: final expressions = statement.getExpressions(); expressions.length == 0 || !expressions[0].getType().isNoNormalCompletion();
			case Block: children.length == 0 || statementCompletes(children[children.length - 1]);
			case If: children.length != 2 || statementCompletes(children[0]) || statementCompletes(children[1]);
			case _: true;
		};
	}

	/** Lift group evaluation into its enclosing statement list, preserving local visibility. */
	function statement(input:TypedStmt):Array<TypedStmt> {
		if (input.getTag() == Switch
			&& (input.getSwitchGuards().length != 0
				|| input.getSwitchExtractors().length != 0
				|| TypedGuardedSwitch.hasRuntimeFieldPatterns(input.getSwitchPatterns()))) {
			final branches = [
				for (body in input.getStatements())
					TypedStatementControl.region(statement(body), rootTarget, body.getPosition())
			];
			final expression = TypedExpr.switchExpr(input.getExpressions()[0], input.getPatterns(), branches, TyType.fromHintText("Void"),
				input.getPosition(), input.getLocalBindings(), input.getSwitchHasExhaustiveCoverage(), input.getSwitchGuards(), input.getSwitchExtractors())
				.withSwitchPatterns(input.getSwitchPatterns());
			final result = new Array<TypedStmt>();
			for (step in switchValue(expression, rootTarget, false).steps)
				for (lowered in stepStatements(step))
					result.push(lowered);
			return result;
		}
		if ((input.getTag() == ForIn || input.getTag() == ForKeyValue) && input.getExpressions().length == 2) {
			didLower = true;
			return statement(TypedIteratorProtocol.lower({
				protocol: input.getExpressions()[1],
				body: input.getStatements()[0],
				bindings: input.getLocalBindings(),
				target: input.getControlTarget(),
				position: input.getPosition(),
				owner: owner
			}));
		}
		final values = new Array<TypedExpr>();
		final prefix = new Array<TypedStmt>();
		for (expression in input.getExpressions()) {
			final plan = switch input.getTag() {
				case ForIn: forIterable(expression, rootTarget);
				// A previously lowered function body retains its exact return target.
				// It is already a statement region, not a source value to discard again.
				// Its no-normal-completion type describes exits inside that container;
				// do not move the whole function region into the surrounding steps.
				case Expression if (rootTarget != null
					&& expression.getTag() == ControlRegion
					&& expression.getControlTarget() == rootTarget):
					plain(expression);
				case Expression: discard(expression, rootTarget);
				case _: value(expression, rootTarget);
			};
			if ((input.getTag() == While || input.getTag() == DoWhile) && (plan.steps.length != 0 || !plan.completes))
				return repeatedStatement(input, plan);
			if (plan.steps.length != 0) {
				if (values.length != 0)
					throw "multi-operand statement control requires dedicated shared lowering";
				for (step in plan.steps)
					for (lowered in stepStatements(step))
						prefix.push(lowered);
			}
			if (!plan.completes)
				return prefix;
			if (plan.value == null) {
				if (input.getTag() != Expression)
					throw "statement control lowering requires an operand value";
				return prefix;
			}
			values.push(plan.value);
		}
		final previousLoop = activeLoop;
		switch input.getTag() {
			case While | DoWhile | ForIn | ForKeyValue:
				activeLoop = input.getControlTarget();
			case _:
		}
		final children = input.getTag() == Block ? statements(input.getStatements()) : [
			for (child in input.getStatements()) {
				final lowered = statement(child);
				lowered.length == 1 ? lowered[0] : TypedStmt.block(lowered, child.getPosition());
			}
		];
		activeLoop = previousLoop;
		final updated = input.withChildren(values, children);
		if (input.getControlTarget() != null
			&& patternLoopTargets.indexOf(input.getControlTarget()) >= 0
			&& (input.getTag() == While || input.getTag() == DoWhile || input.getTag() == ForIn || input.getTag() == ForKeyValue)) {
			// Match attempts retain authored exits until statement adaptation. Keep
			// their enclosing loop in that same region so its destination is visible.
			prefix.push(TypedStmt.expressionStmt(TypedStatementControl.region([updated], rootTarget, input.getPosition()), input.getPosition()));
		} else {
			prefix.push(updated);
		}
		return prefix;
	}

	/** Evaluate a condition on every loop edge while preserving the original body and jump destination. */
	function repeatedStatement(input:TypedStmt, condition:ControlValue):Array<TypedStmt> {
		final loopTarget = input.getControlTarget();
		if (loopTarget == null || loopTarget.getOwnerIdentity() != owner || input.getStatements().length != 1)
			throw "repeated statement loop requires its exact destination and body";
		final kind:HxWhileKind = input.getTag() == DoWhile ? DoWhile : Normal;
		final plan = repeatedCondition(condition, kind, loopTarget, input.getPosition());
		final previousLoop = activeLoop;
		activeLoop = loopTarget;
		final body = statement(input.getStatements()[0]);
		activeLoop = previousLoop;
		final result = new Array<TypedStmt>();
		for (step in plan.prefix)
			for (item in stepStatements(step))
				result.push(item);
		final region = TypedExpr.controlRegion(plan.head.concat([TypedStatementControl.region(body, rootTarget, input.getPosition())]),
			TyType.fromHintText("Void"), input.getPosition());
		result.push(TypedStmt.expressionStmt(TypedExpr.controlWhile(TypedExpr.boolLiteral(true, TyType.fromHintText("Bool"), input.getPosition()), region,
			input.getPosition(), loopTarget, Normal),
			input.getPosition()));
		didLower = true;
		return result;
	}

	function repeatedCondition(condition:ControlValue, kind:HxWhileKind, loopTarget:TyControlTarget,
			position:Null<HxPos>):TypedRepeatedCondition.TypedRepeatedConditionPlan {
		return TypedRepeatedCondition.build({
			steps: condition.steps,
			value: condition.value,
			completes: condition.completes,
			kind: kind,
			target: loopTarget,
			first: kind == DoWhile ? temporary(TyType.fromHintText("Bool")) : null,
			position: position
		});
	}

	/** Convert only scope and declaration instructions into the existing statement view. */
	function stepStatements(step:TypedExpr):Array<TypedStmt> {
		return switch step.getTag() {
			case ControlTry:
				final bodies = [
					for (child in step.getExpressions()) {
						final statements = stepStatements(child);
						if (statements.length != 1) throw "lowered try requires lexical bodies";
						statements[0];
					}
				];
				final catches = step.getSourceCatches();
				[
					TypedStmt.tryStmt(bodies[0], [for (entry in catches) entry.getName()], [for (entry in catches) entry.getTypeHint()], bodies.slice(1),
						step.getPosition(), step.getLocalBindings())
						.withCatchUses(step.getCatchUses())];
			case ControlSwitch:
				final children = step.getExpressions();
				final bodies = [
					for (index in 1...children.length) {
						final statements = stepStatements(children[index]);
						if (statements.length != 1) throw "lowered switch requires lexical arm bodies";
						statements[0];
					}
				];
				[
					TypedStmt.switchStmt(children[0], step.getPatterns(), bodies, step.getPosition(), step.getLocalBindings(),
						step.getSwitchHasExhaustiveCoverage())
						.withSwitchPatterns(step.getSwitchPatterns())];
			case ControlFor | ControlWhile | ControlPatternAttempts:
				// Keep the selected loop destination through backend projection. Rebuilding
				// source-shaped statements here discards the destination used by exits.
				[TypedStmt.expressionStmt(step, step.getPosition())];
			case BreakExpr:
				[
					TypedStmt.breakStmt(step.getPosition()).withControlTarget(step.getControlTarget())
				];
			case ContinueExpr:
				[
					TypedStmt.continueStmt(step.getPosition()).withControlTarget(step.getControlTarget())
				];
			case ControlBranch:
				final children = step.getExpressions();
				final whenTrue = stepStatements(children[1]);
				final whenFalse = children.length == 3 ? stepStatements(children[2]) : [];
				if (whenTrue.length != 1 || (children.length == 3 && whenFalse.length != 1))
					throw "lowered conditional branches must each be one lexical region";
				[
					TypedStmt.ifStmt(children[0], whenTrue[0], whenFalse.length == 0 ? null : whenFalse[0], step.getPosition())
				];
			case ThrowExpr:
				[TypedStmt.throwStmt(step.getExpressions()[0], step.getPosition())];
			case ControlRegion:
				if (step.getControlTarget() != null)
					throw "a function region must remain inside its callable value";
				final body = new Array<TypedStmt>();
				for (entry in step.getExpressions())
					for (statement in stepStatements(entry))
						body.push(statement);
				[TypedStmt.block(body, step.getPosition())];
			case VariableDeclarations:
				[
					for (entry in step.getExpressions()) {
						final bindings = entry.getLocalBindings();
						if (bindings.length != 1 || entry.getVariableIsStatic()) throw "lowered local declaration requires one ordinary binding";
						final initializers = entry.getExpressions();
						TypedStmt.variable(entry.getTexts()[0], entry.getTexts()[1], initializers.length == 0 ? null : initializers[0], entry.getPosition(),
							[], bindings[0])
							.withControlTarget(entry.getControlTarget());
					}
				];
			case ReturnExpr:
				if (rootTarget == null || step.getControlTarget() != rootTarget)
					throw "ordinary method return differs from its exact root destination";
				final values = step.getExpressions();
				[
					values.length == 0 ? TypedStmt.returnVoid(step.getPosition()) : TypedStmt.returnValue(values[0], step.getPosition())
				];
			case _:
				[TypedStmt.expressionStmt(step, step.getPosition())];
		};
	}

	function temporary(type:TyType):TyLocalBinding {
		final ordinal = nextTemporary++;
		final name = "result";
		return new TyLocalBinding(TyLocalId.forCompilerTemporary(owner, passIdentity, ordinal, name), name, type, CompilerTemporary);
	}

	/** Allocate a uniquely-named compiler temporary when several slots can appear in one pattern. */
	function namedTemporary(prefix:String, type:TyType):TyLocalBinding {
		final ordinal = nextTemporary++;
		final name = prefix + "_" + ordinal;
		return new TyLocalBinding(TyLocalId.forCompilerTemporary(owner, passIdentity, ordinal, name), name, type, CompilerTemporary);
	}

	/**
		Allocate a uniquely-named lowered pattern slot (`PatternVariable`) so backends
		with strict pattern-capture checks (C++ managed, C# pattern extraction) treat
		peeled extractor slots identically to authored pattern bindings.
	**/
	function namedPatternTemporary(prefix:String, type:TyType):TyLocalBinding {
		final ordinal = nextTemporary++;
		final name = prefix + "_" + ordinal;
		return new TyLocalBinding(TyLocalId.forLoweredDeclaration(owner, passIdentity, ordinal, name, PatternVariable), name, type, PatternVariable);
	}

	function declaration(binding:TyLocalBinding, initial:Null<TypedExpr>, position:Null<HxPos>):TypedExpr {
		return TypedExpr.variableDeclarations([
			TypedExpr.variableDeclaration(binding.getSourceName(), binding.getType().getCanonicalDisplay(), initial, false, false, binding.getType(),
				position, binding)
		], TyType.fromHintText("Void"), position);
	}

	function plain(expression:TypedExpr):ControlValue
		return {steps: [], value: expression, completes: true};

	/** Discard only the value; all observable work and abrupt control remains ordered. */
	function discard(expression:TypedExpr, target:Null<TyControlTarget>):ControlValue {
		// These wrappers do not consume a result. Keep the checking context while
		// lowering their child, so a statement block never invents a result slot.
		if (expression.getTag() == Untyped) {
			final previousUntyped = untypedContext;
			untypedContext = true;
			final plan = discard(expression.getExpressions()[0], target);
			untypedContext = previousUntyped;
			return plan;
		}
		if (expression.getTag() == Parenthesized)
			return discard(expression.getExpressions()[0], target);
		if (expression.getTag() == SourceTry)
			return tryValue(expression, target, false);
		if (expression.getTag() == SourceGroup || expression.getTag() == Block)
			return group(expression, target, false);
		if (expression.getTag() == SourceIf)
			return conditional(expression, target, false);
		if (expression.getTag() == SwitchExpr)
			return switchValue(expression, target, false);
		final plan = value(expression, target);
		if (plan.value != null)
			plan.steps.push(plan.value);
		return {steps: plan.steps, value: null, completes: plan.completes};
	}

	/**
		Evaluate the condition once and keep each branch's work inside that branch.
		Only branches that complete assign the selected result temporary. A throwing
		or returning branch never manufactures a value or executes its later effects.
	**/
	function conditional(expression:TypedExpr, target:Null<TyControlTarget>, needsValue:Bool):ControlValue {
		final children = expression.getExpressions();
		final condition = value(children[0], target);
		if (!condition.completes) {
			didLower = true;
			return {steps: condition.steps, value: null, completes: false};
		}
		if (condition.value == null)
			throw "lowered conditional requires a condition value";
		final whenTrue = needsValue ? value(children[1], target) : discard(children[1], target);
		final whenFalse:ControlValue = children.length == 3 ? (needsValue ? value(children[2], target) : discard(children[2], target)) : {
			steps: [],
			value: null,
			completes: true
		};
		// Keep a pure ternary only when both branches already have the selected
		// result type. Otherwise the typed result slot preserves nullable or other
		// widened results without asking each target to infer a common branch type.
		if (expression.getTag() == Ternary
			&& needsValue
			&& condition.steps.length == 0
			&& whenTrue.steps.length == 0
			&& whenFalse.steps.length == 0
			&& whenTrue.completes
			&& whenFalse.completes
			&& whenTrue.value != null
			&& whenFalse.value != null
			&& whenTrue.value.getType().getSemanticKey() == expression.getType().getSemanticKey()
			&& whenFalse.value.getType().getSemanticKey() == expression.getType().getSemanticKey())
			return plain(expression.withExpressions([condition.value, whenTrue.value, whenFalse.value]));
		didLower = true;
		final completes = whenTrue.completes || whenFalse.completes;
		var result:Null<TypedExpr> = null;
		final position = expression.getPosition();
		if (needsValue && completes && !expression.getType().isVoid()) {
			final binding = temporary(expression.getType());
			condition.steps.push(declaration(binding, null, position));
			result = TypedExpr.localRead(binding.getSourceName(), binding.getType(), position, binding);
			for (branch in [whenTrue, whenFalse]) {
				if (!branch.completes)
					continue;
				if (branch.value == null)
					throw "a completing value branch must provide its selected result";
				branch.steps.push(TypedExpr.assign(result, branch.value, binding.getType(), position));
			}
		} else {
			for (branch in [whenTrue, whenFalse])
				if (branch.value != null)
					branch.steps.push(branch.value);
		}
		final trueRegion = TypedExpr.controlRegion(whenTrue.steps, whenTrue.completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(),
			children[1].getPosition());
		final falseRegion = children.length == 3 ? TypedExpr.controlRegion(whenFalse.steps,
			whenFalse.completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(), children[2].getPosition()) : null;
		condition.steps.push(TypedExpr.controlBranch(condition.value, trueRegion, falseRegion,
			completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(), position));
		return {steps: condition.steps, value: result, completes: completes};
	}

	/** Keep arm effects conditional and assign a result only on normally completing paths. */
	function switchValue(expression:TypedExpr, target:Null<TyControlTarget>, needsValue:Bool):ControlValue {
		didLower = true;
		final children = expression.getExpressions();
		final scrutinee = value(children[0], target);
		if (!scrutinee.completes)
			return scrutinee;
		if (scrutinee.value == null)
			throw "switch lowering requires a scrutinee value";
		final patterns = expression.getPatterns();
		var coversInput = expression.getSwitchHasExhaustiveCoverage();
		for (pattern in patterns)
			if (pattern.match(PWildcard))
				coversInput = true;
		final bodies = expression.getSwitchBranches();
		final branches = [for (body in bodies) needsValue ? value(body, target) : discard(body, target)];
		var completes = !coversInput;
		for (branch in branches)
			completes = completes || branch.completes;
		final rawGuards = expression.getSwitchGuards();
		final rawExtractors = expression.getSwitchExtractors();
		final hasRuntimeFields = TypedGuardedSwitch.hasRuntimeFieldPatterns(expression.getSwitchPatterns());
		var result:Null<TypedExpr> = null;
		if (needsValue && completes && !expression.getType().isVoid()) {
			if (!coversInput)
				throw "value switch lowering requires exact exhaustive coverage before result storage in "
					+ owner
					+ (expression.getPosition() == null ? "" : " at " + expression.getPosition().toString());
			final binding = temporary(expression.getType());
			final initialResult = rawExtractors.length == 0
				&& !hasRuntimeFields ? null : TypedGuardedSwitch.defaultSlotInitializer(expression.getType(), expression.getPosition());
			scrutinee.steps.push(declaration(binding, initialResult, expression.getPosition()));
			result = TypedExpr.localRead(binding.getSourceName(), binding.getType(), expression.getPosition(), binding);
			for (branch in branches)
				if (branch.completes) {
					if (branch.value == null)
						throw "completing switch arm must provide its selected result";
					branch.steps.push(TypedExpr.assign(result, branch.value, binding.getType(), expression.getPosition()));
				}
		} else {
			for (branch in branches)
				if (branch.value != null)
					branch.steps.push(branch.value);
		}
		final completionType = completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion();
		final regions = [
			for (index in 0...branches.length)
				TypedExpr.controlRegion(branches[index].steps, branches[index].completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(),
					bodies[index].getPosition())
		];
		if (rawGuards.length != 0 || rawExtractors.length != 0 || hasRuntimeFields) {
			if (activeLoop != null && patternLoopTargets.indexOf(activeLoop) < 0)
				patternLoopTargets.push(activeLoop);
			final boolType = TyType.fromHintText("Bool");
			final guards:Array<TypedGuardedSwitch.LoweredSwitchGuard> = rawGuards.length != 0 ? [
				for (guard in rawGuards)
					value(guard, target)
			] : [
				for (_ in patterns)
					plain(TypedExpr.boolLiteral(true, boolType, expression.getPosition()))
				];
			final inputBinding = temporary(scrutinee.value.getType());
			final selectedBinding = temporary(boolType);
			scrutinee.steps.push(declaration(inputBinding, scrutinee.value, expression.getPosition()));
			scrutinee.steps.push(declaration(selectedBinding, TypedExpr.boolLiteral(false, selectedBinding.getType(), expression.getPosition()),
				expression.getPosition()));
			for (step in TypedGuardedSwitch.lower({
				source: expression,
				input: inputBinding,
				selected: selectedBinding,
				bodies: regions,
				guards: guards,
				extractors: rawExtractors,
				lowerExpression: expr -> value(expr, target),
				freshTemporary: (prefix, type) -> namedTemporary(prefix, type),
				freshPatternTemporary: (prefix, type) -> namedPatternTemporary(prefix, type),
				declareTemporary: (binding, initial, pos) -> declaration(binding, initial, pos),
				completionType: completionType,
				exhaustive: coversInput
			}))
				scrutinee.steps.push(step);
		} else {
			scrutinee.steps.push(TypedExpr.controlSwitch(scrutinee.value, patterns, regions, completionType, expression.getPosition(),
				expression.getLocalBindings(), coversInput)
				.withSwitchPatterns(expression.getSwitchPatterns()));
		}
		return {steps: scrutinee.steps, value: result, completes: completes};
	}

	function group(expression:TypedExpr, target:Null<TyControlTarget>, needsValue:Bool):ControlValue {
		didLower = true;
		final entries = expression.getExpressions();
		// Empty source braces keep their authored shape until a value consumer needs
		// the anonymous object selected by shared typing. Discarded bodies allocate nothing.
		if (entries.length == 0 && needsValue && expression.getType().isAnonymous())
			return plain(TypedExpr.anonymous([], [], expression.getType(), expression.getPosition()));
		final steps = new Array<TypedExpr>();
		var result:Null<TypedExpr> = null;
		var completes = true;
		for (index in 0...entries.length) {
			final plan = needsValue && index == entries.length - 1 ? value(entries[index], target) : discard(entries[index], target);
			for (step in plan.steps)
				steps.push(step);
			result = plan.value;
			if (!plan.completes) {
				completes = false;
				break;
			}
		}
		final position = expression.getPosition();
		final outside = new Array<TypedExpr>();
		var projectedValue:Null<TypedExpr> = null;
		if (completes && needsValue && result != null && !result.getType().isVoid() && !expression.getType().isVoid()) {
			// A typed block can expose a declared result different from its last
			// operand, for example an inline getter returning a Dynamic function.
			// Keep that destination type so ordinary assignment conversion preserves
			// the caller's checked contract when the block becomes statements.
			final binding = temporary(expression.getType());
			outside.push(declaration(binding, null, position));
			projectedValue = TypedExpr.localRead(binding.getSourceName(), binding.getType(), position, binding);
			steps.push(TypedExpr.assign(projectedValue, result, binding.getType(), position));
		} else if (result != null) {
			steps.push(result);
		}
		outside.push(TypedExpr.controlRegion(steps, completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(), position));
		return {steps: outside, value: projectedValue, completes: completes};
	}

	/** Keep effects inside their handler and assign a result only after normal completion. */
	function tryValue(expression:TypedExpr, target:Null<TyControlTarget>, needsValue:Bool):ControlValue {
		didLower = true;
		final children = expression.getExpressions();
		if (expression.getSourceCatches().length == 0)
			return needsValue ? value(children[0], target) : discard(children[0], target);
		final branches = [
			for (child in children)
				needsValue ? value(child, target) : discard(child, target)
		];
		var completes = false;
		for (branch in branches)
			completes = completes || branch.completes;
		final outside = new Array<TypedExpr>();
		var result:Null<TypedExpr> = null;
		if (needsValue && completes && !expression.getType().isVoid()) {
			final binding = temporary(expression.getType());
			outside.push(declaration(binding, null, expression.getPosition()));
			result = TypedExpr.localRead(binding.getSourceName(), binding.getType(), expression.getPosition(), binding);
			for (branch in branches)
				if (branch.completes) {
					if (branch.value == null)
						throw "completing try body must provide its selected result";
					branch.steps.push(TypedExpr.assign(result, branch.value, binding.getType(), expression.getPosition()));
				}
		} else {
			for (branch in branches)
				if (branch.value != null)
					branch.steps.push(branch.value);
		}
		final bodies = [
			for (index in 0...branches.length)
				TypedExpr.controlRegion(branches[index].steps, branches[index].completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(),
					children[index].getPosition())
		];
		outside.push(TypedExpr.controlTry(expression.getSourceCatches(), bodies, completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(),
			expression.getPosition(), expression.getLocalBindings())
			.withCatchUses(expression.getCatchUses()));
		return {steps: outside, value: result, completes: completes};
	}

	/** Apply defaults once to parameter storage before body effects, preserving nested return ownership. */
	function sourceFunction(expression:TypedExpr):TypedExpr {
		didLower = true;
		final target = expression.getControlTarget();
		final facts = expression.getSourceFunction();
		if (target == null || facts == null || target.getOwnerIdentity() != owner)
			throw "source function lowering requires its exact typed function target";
		final body = expression.getExpressions()[0];
		final previousLoop = activeLoop;
		activeLoop = null;
		final bindings = expression.getLocalBindings();
		final parameterBindings = facts.getDeclaredName() == null ? bindings : bindings.slice(1);
		final entry = new Array<TypedExpr>();
		final defaults = expression.getExpressions().slice(1);
		final indexes = facts.getDefaultParameterIndexes();
		facts.assertDefaultCount(defaults.length);
		final incomingBindings = [
			for (index in 0...parameterBindings.length)
				TypedSourceParameterEntry.binding(parameterBindings[index], indexes.contains(index))
		];
		for (index in 0...indexes.length) {
			final binding = incomingBindings[indexes[index]];
			final position = defaults[index].getPosition();
			final destination = TypedExpr.localRead(binding.getSourceName(), binding.getType(), position, binding);
			final missing = TypedExpr.binary("==", destination, TypedExpr.nullValue(TyType.fromHintText("Null"), position), TyType.fromHintText("Bool"),
				position);
			final assignment = TypedExpr.assign(destination, defaults[index], binding.getType(), position);
			final guard = TypedExpr.sourceIf(missing, assignment, null, TyType.fromHintText("Void"), position);
			for (step in discard(guard, target).steps)
				entry.push(step);
			final bodyBinding = parameterBindings[indexes[index]];
			if (binding != bodyBinding)
				entry.push(declaration(bodyBinding, destination, position));
		}
		final fnReturn = expression.getType().getFunctionReturn();
		final needsValue = facts.getKind() == Arrow && fnReturn != null && !fnReturn.isVoid();
		final plan = needsValue ? value(body, target) : discard(body, target);
		activeLoop = previousLoop;
		if (needsValue && plan.completes && plan.value != null)
			plan.steps.push(TypedExpr.returnExpr(plan.value, TyType.noNormalCompletion(), body.getPosition()).withControlTarget(target));
		final region = TypedExpr.controlRegion(entry.concat(plan.steps), body.getType(), body.getPosition(), target);
		return TypedExpr.lambda(facts.getArguments(), region, expression.getType(), expression.getPosition(), incomingBindings, facts.getSignature())
			.withCatchUses(expression.getCatchUses());
	}

	/** Range bounds are evaluated left to right once, before the first loop iteration. */
	function forIterable(expression:TypedExpr, target:Null<TyControlTarget>):ControlValue {
		if (expression.getTag() != Range)
			return value(expression, target);
		didLower = true;
		final steps = new Array<TypedExpr>();
		final bounds = new Array<TypedExpr>();
		for (bound in expression.getExpressions()) {
			final plan = value(bound, target);
			for (step in plan.steps)
				steps.push(step);
			if (!plan.completes)
				return {steps: steps, value: null, completes: false};
			// Dynamic is a declared value type. Preserve it for the target's ordinary
			// comparison/increment behavior instead of inventing an Int conversion.
			if (plan.value == null || plan.value.getType().hasUnknownComponent())
				throw "range iteration requires concrete bound values in "
					+ owner
					+ " at bound "
					+ bounds.length
					+ "; got "
					+ (plan.value == null ? "no value" : plan.value.getType().getSemanticKey());
			final binding = temporary(plan.value.getType());
			steps.push(declaration(binding, plan.value, bound.getPosition()));
			bounds.push(TypedExpr.localRead(binding.getSourceName(), binding.getType(), bound.getPosition(), binding));
		}
		return {
			steps: steps,
			value: TypedExpr.fixedRange(bounds[0], bounds[1], expression.getType(), expression.getPosition()),
			completes: true
		};
	}

	/** One result allocation receives every completing yield through the shared control path. */
	function collectionComprehension(expression:TypedExpr, target:Null<TyControlTarget>):ControlValue {
		final arguments = expression.getType().getTypeArguments();
		final identity = expression.getType().getNominalIdentity();
		final isMap = identity != null && identity.getCanonicalName() == "haxe.ds.Map";
		if (arguments.length != (isMap ? 2 : 1) || expression.getType().hasUnknownComponent())
			throw "collection comprehension lowering requires its selected element types";
		final position = expression.getPosition();
		final binding = temporary(expression.getType());
		final result = TypedExpr.localRead(binding.getSourceName(), binding.getType(), position, binding);
		final body = isMap ? TypedMapComprehensionLowering.insertYields(expression.getExpressions()[0],
			result) : TypedArrayComprehensionLowering.appendYields(expression.getExpressions()[0], result, arguments[0]);
		final plan = discard(body, target);
		didLower = true;
		return {
			steps: [
				declaration(binding, TypedExpr.arrayDecl([], expression.getType(), position), position)
			].concat(plan.steps),
			value: plan.completes ? result : null,
			completes: plan.completes
		};
	}

	/**
		Haxe saves array addresses before a control-valued right side, but evaluates
		a field receiver after that side's statements. Preserve this measured order;
		never materialize the stored field/element value as the write destination.

		`this` is accepted here only in an instance constructor (see
		`requireThisDestination`). Like a local, it has no receiver or index to
		evaluate, so the lowered tree runs the right side's statements and then
		writes the final value with one ordinary `this = value`. Each target
		renders that write through its own `this` storage; Stage3 uses the
		abstract constructor's mutable slot
		(`backend.ocaml.Stage3OcamlAbstractConstructors`).
	 */
	function retainDestination(destination:TypedExpr, steps:Array<TypedExpr>):TypedExpr {
		final children = destination.getExpressions();
		switch destination.getTag() {
			case NameRead if (destination.getFieldInfo() != null):
				return destination;
			case FieldRead:
				return destination;
			case ThisValue:
				requireThisDestination();
				return destination;
			case ArrayAccess:
				final retained = new Array<TypedExpr>();
				for (operand in children)
					retained.push(retainAddressOperand(operand, steps));
				return destination.withExpressions(retained);
			case _:
				throw "control-valued assignment requires a supported exact destination in "
					+ owner
					+ " ("
					+ Std.string(destination.getTag())
					+ ")";
		}
	}

	/**
		Reject a control-valued `this` write outside an instance constructor.

		The typer does not decide whether `this` may be assigned: the hxhx typer
		accepts `this` as an assignment target in any function. Upstream Haxe
		allows it only in abstract constructors and inline abstract methods.
		Stage3 checks the rest when it renders the write
		(`EmitterStage.abstractThisAssignment`): an abstract constructor stores
		into its `this` slot, and any other constructor is rejected there.

		An inline abstract method is refused here. Its own body cannot write the
		caller's value back yet (Bead haxe_ocaml-rs48f), and once the right
		side's statements are lowered the write looks like a plain `this = value`,
		which Stage3 would silently drop. A plain `this = value` in an inline
		method never comes through this check and keeps its existing behavior.
	**/
	function requireThisDestination():Void {
		if (!constructorBody)
			throw "control-valued assignment to this is supported only in constructors; " + owner + " assigns this from an if, switch, try, or comprehension";
	}

	/**
		Save an address value once without choosing a type for an unchecked use.
		For an unresolved untyped wrapper, its checked child supplies storage while
		the original wrapper remains around the saved read. Keep unchecked evaluation
		on the initializer too; nested unchecked operations must retain their context.
		An incomplete child still rejects rather than inventing a storage type.
	 */
	function retainAddressOperand(operand:TypedExpr, steps:Array<TypedExpr>, unchecked:Bool = false):TypedExpr {
		if ((operand.getTag() == Untyped || operand.getTag() == Parenthesized) && operand.getType().hasUnknownComponent()) {
			final children = operand.getExpressions();
			if (children.length != 1)
				throw "wrapped address requires exactly one enclosed value";
			return operand.withExpressions([
				retainAddressOperand(children[0], steps, unchecked || operand.getTag() == Untyped)
			]);
		}
		if (operand.getType().isVoid() || operand.getType().hasUnknownComponent())
			throw "control-valued assignment requires complete address operand types in "
				+ owner
				+ " ("
				+ Std.string(operand.getTag())
				+ ": "
				+ operand.getType().getSemanticKey()
				+ ")";
		final binding = temporary(operand.getType());
		final initial = unchecked ? TypedExpr.untypedValue(operand, binding.getType(), operand.getPosition()) : operand;
		steps.push(declaration(binding, initial, operand.getPosition()));
		return TypedExpr.localRead(binding.getSourceName(), binding.getType(), operand.getPosition(), binding);
	}

	/** Preserve address-side statement regions, then the right side; an abrupt exit never writes. */
	function assignment(expression:TypedExpr, target:Null<TyControlTarget>):ControlValue {
		final children = expression.getExpressions();
		final address = value(children[0], target);
		if (!address.completes)
			return address;
		if (address.value == null)
			throw "assignment requires a completing destination";
		final assigned = value(children[1], target);
		final steps = address.steps.copy();
		final destination = assigned.steps.length != 0 || !assigned.completes ? retainDestination(address.value, steps) : address.value;
		for (step in assigned.steps)
			steps.push(step);
		if (!assigned.completes)
			return {steps: steps, value: null, completes: false};
		if (assigned.value == null)
			throw "assignment requires a completing operand value";
		return {steps: steps, value: expression.withExpressions([destination, assigned.value]), completes: true};
	}

	/** Save the compound destination and old value before any right-side statements or exits. */
	function compoundAssignment(expression:TypedExpr, target:Null<TyControlTarget>):ControlValue {
		final children = expression.getExpressions();
		final address = value(children[0], target);
		if (!address.completes)
			return address;
		if (address.value == null)
			throw "compound assignment requires a completing destination";
		final right = value(children[1], target);
		if (address.steps.length == 0 && right.steps.length == 0 && right.completes && right.value != null)
			return plain(expression.withExpressions([address.value, right.value]));
		didLower = true;
		final steps = address.steps.copy();
		function capture(operand:TypedExpr):TypedExpr {
			if (operand.getType().isVoid() || operand.getType().hasUnknownComponent())
				throw "control-valued compound assignment requires complete operand types";
			final binding = temporary(operand.getType());
			steps.push(declaration(binding, operand, operand.getPosition()));
			return TypedExpr.localRead(binding.getSourceName(), binding.getType(), operand.getPosition(), binding);
		}
		if (address.value.getTag() == ThisValue)
			requireThisDestination();
		final destination = TypedCompoundDestination.retain(address.value, capture);
		final previous = capture(destination);
		if (expression.getTexts()[0] == "??=")
			return lowerNullCoalesceBranch(steps, previous, right, destination, expression.getType(), expression.getPosition(), children[1].getPosition());
		for (step in right.steps)
			steps.push(step);
		if (!right.completes)
			return {steps: steps, value: null, completes: false};
		if (right.value == null)
			throw "compound assignment requires a completing operand value";
		// Reuse the typed operation on saved storage; write back only on completion.
		final updated = expression.withExpressions([previous, right.value]);
		return {steps: steps, value: TypedExpr.assign(destination, updated, expression.getType(), expression.getPosition()), completes: true};
	}

	/**
		Lower short-circuiting `??` and `??=` with control-valued operands in one pass
		without re-lowering the RHS expression.
	**/
	function lowerNullCoalesceBranch(steps:Array<TypedExpr>, previous:TypedExpr, right:ControlValue, destination:Null<TypedExpr>, resultType:TyType,
			position:Null<HxPos>, rightPosition:Null<HxPos>):ControlValue {
		didLower = true;
		final notNull = TypedExpr.binary("!=", previous, TypedExpr.nullValue(TyType.fromHintText("Null"), position), TyType.fromHintText("Bool"), position);
		final whenTrueSteps = new Array<TypedExpr>();
		final whenFalseSteps = right.steps.copy();
		var result:Null<TypedExpr> = null;
		if (!resultType.isVoid()) {
			final binding = temporary(resultType);
			steps.push(declaration(binding, null, position));
			result = TypedExpr.localRead(binding.getSourceName(), binding.getType(), position, binding);
			whenTrueSteps.push(TypedExpr.assign(result, previous, binding.getType(), position));
		}
		if (right.completes) {
			if (right.value == null)
				throw "null-coalescing requires a completing fallback value";
			if (result != null) {
				whenFalseSteps.push(TypedExpr.assign(result, right.value, result.getType(), position));
				if (destination != null)
					whenFalseSteps.push(TypedExpr.assign(destination, result, destination.getType(), position));
			} else if (destination != null) {
				whenFalseSteps.push(TypedExpr.assign(destination, right.value, destination.getType(), position));
			} else {
				whenFalseSteps.push(right.value);
			}
		}
		final trueRegion = TypedExpr.controlRegion(whenTrueSteps, TyType.fromHintText("Void"), position);
		final falseRegion = TypedExpr.controlRegion(whenFalseSteps, right.completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(), rightPosition);
		steps.push(TypedExpr.controlBranch(notNull, trueRegion, falseRegion, TyType.fromHintText("Void"), position));
		return {steps: steps, value: result, completes: true};
	}

	/**
		Parent constructors and extension calls carry invocation syntax rather
		than a callable read. Retain the parent marker or evaluated extension
		receiver before argument statements. The existing unresolved untyped
		abstract boundary also keeps its receiver without inventing a callable type.
		A non-dynamic static method selected through its class has no runtime lookup
		or receiver effect to preserve, so it keeps its direct invocation. Mutable
		methods and function-valued fields still capture before argument effects.
	 */
	function retainInvocationCallee(call:TypedExpr, callee:TypedExpr, admitted:Bool, steps:Array<TypedExpr>):Null<TypedExpr> {
		if (callee.getTag() == SuperValue && call.getConstructorApplication() != null)
			return callee;
		final children = callee.getExpressions();
		final selected = call.getDeclaration();
		if (selected != null
			&& selected.getIsStatic()
			&& !selected.getIsDynamic()
			&& call.getExtensionProvider() == null
			&& callee.getDeclaration() == selected
			&& ((callee.getTag() == NameRead && children.length == 0)
				|| (callee.getTag() == FieldRead && children.length == 1 && children[0].getTag() == RuntimeTypeValue)))
			return callee;
		if (selected != null && selected.getIsEnumConstructor() && isEnumConstructorSelection(callee))
			return callee;
		switch callee.getTag() {
			case Parenthesized | Untyped:
				final inner = retainInvocationCallee(call, children[0], admitted || callee.getTag() == Untyped, steps);
				return inner == null ? null : callee.withExpressions([inner]);
			case FieldRead if (call.getExtensionProvider() != null
				|| (admitted && callee.getType().isUnknown() && callee.hasUnresolvedAbstractReceiver())):
				final receiver = children[0];
				if (receiver.getType().isVoid() || receiver.getType().hasUnknownComponent())
					throw "invocation control requires a complete receiver type";
				if (receiver.getTag() == RuntimeTypeValue)
					return callee;
				final binding = temporary(receiver.getType());
				steps.push(declaration(binding, receiver, receiver.getPosition()));
				return callee.withExpressions([
					TypedExpr.localRead(binding.getSourceName(), binding.getType(), receiver.getPosition(), binding)
				]);
			case _:
				return null;
		}
	}

	/**
		An enum constructor named directly (`Leaf`) or through its enum type
		(`Tree.Leaf`, `pack.Module.Tree.Leaf`) cannot be rebound, has no receiver,
		and reads no runtime state. Haxe evaluates nothing when it selects the
		constructor, so argument statements may run first and the call can stay
		an exact enum construction. Capturing the selection into a temporary would
		instead turn the constructor, or its enum type, into a first-class value.
	 */
	static function isEnumConstructorSelection(callee:TypedExpr):Bool {
		final children = callee.getExpressions();
		return switch callee.getTag() {
			case EnumValue | NameRead: children.length == 0;
			case FieldRead: children.length == 1 && children[0].getTag() == RuntimeTypeValue;
			case Parenthesized: children.length == 1 && isEnumConstructorSelection(children[0]);
			case _: false;
		}
	}

	function value(expression:TypedExpr, target:Null<TyControlTarget>):ControlValue {
		// Typing and macro syntax retain metadata. Executable lowering follows
		// the same value and control destination without inventing a runtime call.
		if (expression.getTag() == Metadata) {
			didLower = true;
			return value(expression.getExpressions()[0], target);
		}
		if (expression.getTag() == FeatureDefinition || expression.getTag() == FeatureSelection)
			throw "feature intrinsics require program-owned selection before control lowering";
		final children = expression.getExpressions();
		switch expression.getTag() {
			case Unary if (expression.getUnaryOperator() == LogicalNot):
				// Negation consumes a value; unlike increment, it never needs an lvalue.
				// Complete the operand's selected statements before reading its result.
				final operand = value(children[0], target);
				if (!operand.completes)
					return operand;
				if (operand.value == null)
					throw "logical negation requires a completing operand value";
				return {steps: operand.steps, value: expression.withExpressions([operand.value]), completes: true};
			case Binary if (expression.getTexts()[0] == "??"):
				final left = value(children[0], target);
				if (!left.completes)
					return left;
				if (left.value == null)
					throw "null-coalescing requires a completing left operand";
				final right = value(children[1], target);
				if (left.steps.length == 0 && right.steps.length == 0 && right.completes && right.value != null)
					return plain(expression.withExpressions([left.value, right.value]));
				final steps = left.steps.copy();
				final previous = if (left.value.getTag() == NullValue) {
					left.value;
				} else {
					if (left.value.getType().isVoid() || left.value.getType().hasUnknownComponent())
						throw "control-valued null-coalescing requires a complete left operand type";
					final binding = temporary(left.value.getType());
					steps.push(declaration(binding, left.value, left.value.getPosition()));
					TypedExpr.localRead(binding.getSourceName(), binding.getType(), left.value.getPosition(), binding);
				};
				return lowerNullCoalesceBranch(steps, previous, right, null, expression.getType(), expression.getPosition(), children[1].getPosition());
			case Binary if (expression.getTexts()[0] == "&&" || expression.getTexts()[0] == "||"):
				final and = expression.getTexts()[0] == "&&";
				final constant = TypedExpr.boolLiteral(!and, TyType.fromHintText("Bool"), expression.getPosition());
				final branch = TypedExpr.ternary(children[0], and ? children[1] : constant, and ? constant : children[1], expression.getType(),
					expression.getPosition());
				final plan = conditional(branch, target, true);
				if (plan.steps.length == 0 && plan.value != null && plan.value.getTag() == Ternary) {
					final values = plan.value.getExpressions();
					return plain(expression.withExpressions([values[0], values[and ? 1 : 2]]));
				}
				return plan;
			case Block:
				// Operator lowering sequences share the caller's scope and control
				// destinations. Do not project their temporaries as binder lambdas.
				return group(expression, target, true);
			case Temporary:
				final bindings = expression.getLocalBindings();
				if (bindings.length != 1
					|| bindings[0].getKind() != CompilerTemporary
					|| !bindings[0].getIdentity().isCompilerTemporary()
					|| bindings[0].getIdentity().getOwnerIdentity() != owner
					|| children.length != 1
					|| bindings[0].getType().getSemanticKey() != children[0].getType().getSemanticKey())
					throw "control lowering temporary requires its exact compiler binding and initializer type";
				didLower = true;
				final initial = value(children[0], target);
				if (!initial.completes)
					return initial;
				if (initial.value == null)
					throw "compiler temporary initializer must provide a value";
				initial.steps.push(declaration(bindings[0], initial.value, expression.getPosition()));
				return {steps: initial.steps, value: null, completes: true};
			case ArrayDecl if (children.length == 1 && children[0].getTag() == SourceFor):
				return collectionComprehension(expression, target);
			case Untyped:
				// Untyped changes checking, not whether its child completes with a value.
				// Statement-only children remain statements; value consumers reject them.
				final previousUntyped = untypedContext;
				untypedContext = true;
				final inner = value(children[0], target);
				untypedContext = previousUntyped;
				return inner.value == null ? inner : {
					steps: inner.steps,
					value: expression.withExpressions([inner.value]),
					completes: inner.completes
				};
			case Assign if (children.length == 2 && children[0].getTag() == LocalRead):
				// A local destination has no receiver or index to evaluate. Its exact
				// binding stays selected while the RHS runs; abrupt exits never write it.
				final assigned = value(children[1], target);
				if ((assigned.steps.length != 0 || !assigned.completes) && children[0].getLocalBindings().length != 1)
					throw "control-valued local assignment requires its exact binding";
				if (!assigned.completes)
					return assigned;
				if (assigned.value == null)
					throw "local assignment requires a completing operand value";
				return {steps: assigned.steps, value: expression.withExpressions([children[0], assigned.value]), completes: true};
			case Assign if (children.length == 2):
				return assignment(expression, target);
			case CompoundAssign if (children.length == 2):
				return compoundAssignment(expression, target);
			case SourceTry:
				return tryValue(expression, target, true);
			case SwitchExpr:
				return switchValue(expression, target, true);
			case SourceFor:
				if (children.length == 3) {
					didLower = true;
					return value(TypedIteratorProtocol.lowerExpression({
						protocol: children[2],
						body: children[1],
						bindings: expression.getLocalBindings(),
						target: expression.getControlTarget(),
						position: expression.getPosition(),
						owner: owner
					}), target);
				}
				final loopTarget = expression.getControlTarget();
				if (loopTarget == null || loopTarget.getOwnerIdentity() != owner)
					throw "for lowering requires its exact typed loop destination";
				final iterable = forIterable(children[0], target);
				if (!iterable.completes)
					return iterable;
				if (iterable.value == null)
					throw "for lowering requires an iterable value";
				final previousLoop = activeLoop;
				activeLoop = loopTarget;
				final body = discard(children[1], target);
				activeLoop = previousLoop;
				didLower = true;
				final region = TypedExpr.controlRegion(body.steps, body.completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(),
					children[1].getPosition());
				iterable.steps.push(TypedExpr.controlFor(HxForBinding.fromNames(expression.getTexts()), iterable.value, region, expression.getPosition(),
					expression.getLocalBindings(), loopTarget));
				return {steps: iterable.steps, value: null, completes: true};
			case IteratorProtocol:
				throw "iterator protocol evidence must be consumed by its source loop";
			case BreakExpr | ContinueExpr:
				if (activeLoop == null || expression.getControlTarget() != activeLoop)
					throw "loop control lowering cannot change its typed loop destination";
				didLower = true;
				return {steps: [expression], value: null, completes: false};
			case ControlRegion | ControlBranch | ControlWhile | ControlFor | ControlSwitch | ControlPatternAttempts | ControlTry:
				// Already-lowered statement regions retain their completion proof.
				return expression.getType().isNoNormalCompletion() ? {steps: [expression], value: null, completes: false} : plain(expression);
			case MacroExpr | MacroType:
				return plain(expression);
			case WhileExpr:
				final loopTarget = expression.getControlTarget();
				if (loopTarget == null || loopTarget.getOwnerIdentity() != owner)
					throw "while lowering requires its exact typed loop destination";
				final condition = value(children[0], target);
				final previousLoop = activeLoop;
				activeLoop = loopTarget;
				final body = new Array<TypedExpr>();
				for (index in 1...children.length) {
					final entry = discard(children[index], target);
					for (step in entry.steps)
						body.push(step);
					if (!entry.completes)
						break;
				}
				activeLoop = previousLoop;
				didLower = true;
				final loopCompletes = !expression.getType().isNoNormalCompletion();
				final loopType = loopCompletes ? TyType.fromHintText("Void") : TyType.noNormalCompletion();
				if (condition.steps.length != 0 || !condition.completes) {
					final plan = repeatedCondition(condition, expression.getWhileKind(), loopTarget, expression.getPosition());
					final repeatedBody = TypedExpr.controlRegion(plan.head.concat(body), TyType.fromHintText("Void"), expression.getPosition());
					plan.prefix.push(TypedExpr.controlWhile(TypedExpr.boolLiteral(true, TyType.fromHintText("Bool"), expression.getPosition()), repeatedBody,
						expression.getPosition(), loopTarget, Normal, loopType));
					return {steps: plan.prefix, value: null, completes: loopCompletes};
				}
				if (condition.value == null)
					throw "while condition requires a value";
				final region = TypedExpr.controlRegion(body, TyType.fromHintText("Void"), expression.getPosition());
				return {
					steps: [
						TypedExpr.controlWhile(condition.value, region, expression.getPosition(), loopTarget, expression.getWhileKind(), loopType)
					],
					value: null,
					completes: loopCompletes
				};
			case SourceFunction:
				final callable = sourceFunction(expression);
				if (expression.getSourceFunction().getDeclaredName() == null)
					return plain(callable);
				final binding = expression.getLocalBindings()[0];
				return {
					steps: [declaration(binding, callable, expression.getPosition())],
					value: TypedExpr.localRead(binding.getSourceName(), binding.getType(), expression.getPosition(), binding),
					completes: true
				};
			case SourceGroup:
				return group(expression, target, true);
			case TargetScope:
				TypedTargetScope.kind(expression);
				hasTargetScope = true;
				final body = discard(children[0], target);
				didLower = true;
				final region = TypedExpr.controlRegion(body.steps, body.completes ? TyType.fromHintText("Void") : TyType.noNormalCompletion(),
					expression.getPosition());
				return {
					steps: [
						TypedExpr.targetScope(expression.getDeclaration(), region, expression.getPosition())
					],
					value: null,
					completes: body.completes
				};
			case SourceIf | Ternary:
				return conditional(expression, target, true);
			case ThrowExpr:
				didLower = true;
				final thrown = value(children[0], target);
				if (thrown.completes) {
					if (thrown.value == null)
						throw "throw lowering requires an operand value";
					thrown.steps.push(expression.withExpressions([thrown.value]));
				}
				return {steps: thrown.steps, value: null, completes: false};
			case ReturnExpr:
				if (target == null || expression.getControlTarget() != target)
					throw "return lowering cannot change its typed function destination";
				final returned:ControlValue = children.length == 0 ? {steps: [], value: null, completes: true} : value(children[0], target);
				if (returned.completes)
					returned.steps.push(expression.withExpressions(returned.value == null ? [] : [returned.value]));
				return {steps: returned.steps, value: null, completes: false};
			case VariableDeclarations:
				final steps = new Array<TypedExpr>();
				for (entry in children) {
					final initializers = entry.getExpressions();
					final plan:ControlValue = initializers.length == 0 ? {steps: [], value: null, completes: true} : value(initializers[0], target);
					for (step in plan.steps)
						steps.push(step);
					if (!plan.completes)
						return {steps: steps, value: null, completes: false};
					steps.push(expression.withExpressions([entry.withExpressions(plan.value == null ? [] : [plan.value])]));
				}
				return {steps: steps, value: null, completes: true};
			case Lambda:
				// Creating a previously lowered callable does not execute its body.
				// Its returns belong to the retained nested function destination.
				if (children[0].getTag() == ControlRegion) {
					final destination = children[0].getControlTarget();
					if (destination == null || destination.getKind() != Function || destination.getOwnerIdentity() != owner)
						throw "lowered callable requires its exact nested function destination";
					return plain(expression);
				}
				final previousLoop = activeLoop;
				activeLoop = null;
				final plan = value(children[0], null);
				activeLoop = previousLoop;
				if (plan.steps.length != 0 || !plan.completes || plan.value == null)
					throw "legacy expression lambda requires explicit source control migration";
				return plain(expression.withExpressions([plan.value]));
			case _:
		}
		final values = new Array<TypedExpr>();
		final steps = new Array<TypedExpr>();
		var capturedCallee = false;
		for (child in children) {
			final plan = value(child, target);
			if (plan.steps.length != 0) {
				switch expression.getTag() {
					case Ternary | Assign | CompoundAssign | Unary | NullSafeFieldRead | SwitchExpr | ArrayComprehension:
						throw "conditional or lvalue control requires dedicated shared lowering in "
							+ owner
							+ " ("
							+ Std.string(expression.getTag())
							+ ")";
					case Binary if (expression.getTexts()[0] == "&&" || expression.getTexts()[0] == "||" || expression.getTexts()[0] == "??"):
						throw "short-circuit control requires dedicated shared lowering";
					case _:
				}
				// Earlier operands must finish before a later operand starts its statement region.
				for (index in 0...values.length) {
					final prior = values[index];
					if (TypedJavaScriptSyntaxCall.retainsOperand(expression, index, prior))
						continue;
					final method = expression.getTag() == Call
						&& index == 0 ? retainInvocationCallee(expression, prior, untypedContext, steps) : null;
					if (method != null) {
						values[index] = method;
						continue;
					}
					if (prior.getType().isVoid() || prior.getType().hasUnknownComponent())
						throw "control lowering cannot materialize an unresolved operand in " + owner + " (" + Std.string(expression.getTag()) + ")";
					final binding = temporary(prior.getType());
					steps.push(declaration(binding, prior, prior.getPosition()));
					values[index] = TypedExpr.localRead(binding.getSourceName(), binding.getType(), prior.getPosition(), binding);
					if (expression.getTag() == Call && index == 0)
						capturedCallee = true;
				}
				for (step in plan.steps)
					steps.push(step);
			}
			if (!plan.completes)
				return {steps: steps, value: null, completes: false};
			if (plan.value == null)
				throw "control lowering requires a value for an expression operand in " + owner + " (" + Std.string(expression.getTag()) + ")";
			values.push(plan.value);
		}
		// Capturing a method performs receiver binding and lookup before argument
		// effects. Its invocation now consumes that value, not a newly selected
		// member named after the temporary. The captured read retains its exact
		// declaration; shared function-call checking retains the argument contract.
		// Explicit Dynamic callables retain their runtime call contract after capture.
		// They have no fixed parameter signature for functionValueCall to validate.
		final lowered = !capturedCallee ? expression.withExpressions(values) : values[0].getType()
			.isDynamic() ? TypedExpr.call(values[0], values.slice(1), null, expression.getType(),
				expression.getPosition()) : TypedExpr.functionValueCall(values[0], values.slice(1), expression.getType(), expression.getPosition(),
					expression.getArgumentBinding());
		return {steps: steps, value: lowered, completes: true};
	}
}
