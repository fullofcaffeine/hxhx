/** Exact source and replay facts shared by statement and expression loops. */
private typedef IterationInput<T> = {
	protocol:TypedExpr,
	body:T,
	bindings:Array<TyLocalBinding>,
	target:TyControlTarget,
	position:Null<HxPos>,
	owner:String
}

/** One saved protocol result or authored loop variable, with its precise initializer. */
private typedef IterationLocal = {
	binding:TyLocalBinding,
	initializer:TypedExpr,
	?target:TyControlTarget
}

/**
	Materialize the selected value or key/value protocol as typed executable nodes.
	Acquisition happens once, hasNext runs at every loop edge, and each next result
	supplies either the value binding or both key/value bindings. Original loop targets and declaration identities
	survive, while compiler temporaries are owned by this function and loop.
 */
class TypedIteratorProtocol {
	/** Replay consumes only the exact query occurrences recorded by inference. */
	public static function protocol(source:HxExpr, selected:TyIteratorProtocolSource, build:HxExpr->TypedExpr, ?environment:TyFunctionEnv,
			?convertValue:(TypedExpr, TyType) -> TypedExpr, ?loopTarget:TyControlTarget):TypedExpr {
		if (!selected.owns(source))
			throw "iterator protocol belongs to another authored source occurrence";
		if (selected.indexed) {
			if (environment == null || loopTarget == null)
				throw "indexed iterator protocol requires its owning environment and loop target";
			final typedTarget = build(source);
			final position = typedTarget.getPosition();
			final intType = TyType.fromHintText("Int");
			final boolType = TyType.fromHintText("Bool");
			final allocator = new TyCompilerTemporaryAllocator(environment.getOwnerIdentity(), "iterator-protocol-v2:" + loopTarget.getCanonicalIdentity(),
				"__hxhx_iterator_");
			final targetBinding = allocator.allocate("target", typedTarget.getType());
			final indexBinding = allocator.allocate("index", intType);
			final targetRead = TypedExpr.localRead(targetBinding.getSourceName(), targetBinding.getType(), position, targetBinding);
			final indexRead = TypedExpr.localRead(indexBinding.getSourceName(), indexBinding.getType(), position, indexBinding);
			final typedLength = environment.withProtocolSource(source, typedTarget.getType(), () -> build(selected.lengthExpr), targetRead);
			final typedElement = environment.withProtocolSources([
				{source: source, type: typedTarget.getType(), typed: targetRead},
				{source: selected.indexExpr, type: intType, typed: indexRead}
			], () -> build(selected.next));
			return TypedExpr.iteratorProtocol({
				acquire: typedTarget,
				condition: TypedExpr.binary("<", indexRead, typedLength, boolType, position),
				next: typedElement,
				fields: [],
				indexedBindings: [targetBinding, indexBinding]
			});
		}
		if (selected.acquireTargetType != null) {
			if (environment == null || convertValue == null)
				throw "converted iterator protocol requires its owning environment and converter";
			final typedSource = build(source);
			final typedAcquire = convertValue(typedSource, selected.acquireTargetType);
			return environment.withProtocolSource(selected.acquire, typedAcquire.getType(), () -> TypedExpr.iteratorProtocol({
				acquire: typedAcquire,
				condition: build(selected.condition),
				next: build(selected.next),
				fields: selected.kind == Values ? [] : [build(selected.key), build(selected.value)]
			}), typedAcquire);
		}
		return TypedExpr.iteratorProtocol({
			acquire: build(selected.acquire),
			condition: build(selected.condition),
			next: build(selected.next),
			fields: selected.kind == Values ? [] : [build(selected.key), build(selected.value)]
		});
	}

	/** Only complete typed protocol evidence may be attached to a source loop. */
	public static function assertProtocol(node:TypedExpr):Void {
		final children = node.getExpressions();
		if (node.getTag() != IteratorProtocol || !node.getType().isVoid() || (children.length != 3 && children.length != 5))
			throw "iterator protocol requires acquisition, condition, next and optional key/value fields";
		if (children[1].getType().getSemanticKey() != "primitive:Bool")
			throw "iterator protocol condition must have Boolean type";
		for (child in children)
			if (child.getType().hasUnknownComponent())
				throw "iterator protocol operands must have complete types";
		final indexedBindings = node.getLocalBindings();
		if (indexedBindings.length != 0) {
			if (indexedBindings.length != 2 || children.length != 3)
				throw "indexed iterator protocol requires target/index bindings and three operands";
			if (indexedBindings[0].getType().getSemanticKey() != children[0].getType().getSemanticKey()
				|| indexedBindings[1].getType().getSemanticKey() != "primitive:Int")
				throw "indexed iterator bindings must match target type and Int index";
		}
	}

	/**
		Structural iterator methods have an exact member signature without a nominal declaration.

		Reveal typedef aliases (such as `Iterator<T>` and `KeyValueIterator<K, V>`) through
		`TyAliasExpansion.revealNonNullable` so lowering accepts the same structural iterators
		that `TyStructuralFieldRead.resolve` selected during typing.
	 */
	static function structuralCall(call:TypedExpr, callee:TypedExpr, receiver:TyType):Bool {
		final revealed = TyAliasExpansion.revealNonNullable(receiver);
		if (!revealed.isAnonymous() || callee.getTexts().length != 1)
			return false;
		for (field in revealed.getAnonymousFields())
			if (field.name == callee.getTexts()[0]
				&& !field.isOptional
				&& field.visibility == Public
				&& field.type.isFunction()
				&& !field.type.hasUnknownComponent()
				&& field.type.getFunctionArguments().length == 0
				&& field.type.getSemanticKey() == callee.getType().getSemanticKey()
				&& field.type.getFunctionReturn().getSemanticKey() == call.getType().getSemanticKey()) {
				return switch field.kind {
					case Method(parameters): parameters.length == 0;
					case Variable(_, get, _): get == "" || get == "default";
				};
			}
		return false;
	}

	/** Replace only a selected call's receiver, retaining its declaration and application facts. */
	static function receiver(call:TypedExpr, value:TypedExpr):TypedExpr {
		final children = call.getExpressions();
		if (call.getTag() != Call
			|| children.length != 1
			|| children[0].getTag() != FieldRead
			|| children[0].getExpressions().length != 1)
			throw "iterator protocol requires an exact zero-argument instance call: "
				+ call.getTag()
				+ ", operands="
				+ children.length
				+ ", callee="
				+ (children.length == 0 ? "missing" : Std.string(children[0].getTag()))
				+ ", declaration="
				+ (call.getDeclaration() == null ? "missing" : call.getDeclaration().getIdentity().getCanonicalKey())
				+ ", receiver="
				+ value.getType().getSemanticKey();
		if (children[0].getExpressions()[0].getType().getSemanticKey() != value.getType().getSemanticKey())
			throw "iterator receiver substitution changed its selected type";
		if (call.getDeclaration() == null && !structuralCall(call, children[0], value.getType()))
			throw "iterator protocol call lacks a complete nominal or structural contract";
		return call.withExpressions([children[0].withExpressions([value])]);
	}

	/** Typed member reads keep their selected field contract when the pair is saved once. */
	static function pairField(field:TypedExpr, pair:TypedExpr):TypedExpr {
		if (field.getTag() != FieldRead
			|| field.getExpressions().length != 1
			|| field.getExpressions()[0].getType().getSemanticKey() != pair.getType().getSemanticKey())
			throw "iterator pair requires its exact key/value field contract";
		return field.withExpressions([pair]);
	}

	/** Validate once and prepare both executable forms from the same selected protocol. */
	static function prepare<T>(input:IterationInput<T>):{
		cursors:Array<IterationLocal>,
		locals:Array<IterationLocal>,
		postLocals:Array<TypedExpr>,
		condition:TypedExpr
	} {
		if (input.target == null || input.target.getOwnerIdentity() != input.owner)
			throw "iterator lowering requires its exact loop and source bindings";
		assertProtocol(input.protocol);
		final operands = input.protocol.getExpressions();
		final indexedBindings = input.protocol.getLocalBindings();
		if (indexedBindings.length == 2) {
			if (operands.length != 3 || input.bindings.length != 1)
				throw "indexed iterator protocol requires one value binding and three protocol operands";
			final acquire = operands[0];
			final condition = operands[1];
			final element = operands[2];
			final targetBinding = indexedBindings[0];
			final indexBinding = indexedBindings[1];
			final binding = input.bindings[0];
			if (binding.getType().getSemanticKey() != element.getType().getSemanticKey())
				throw "indexed iterator result changed its source binding type";
			final intType = TyType.fromHintText("Int");
			final indexRead = TypedExpr.localRead(indexBinding.getSourceName(), intType, input.position, indexBinding);
			final advance = TypedExpr.assign(indexRead,
				TypedExpr.binary("+", indexRead, TypedExpr.intLiteral(1, intType, input.position), intType, input.position), intType, input.position);
			return {
				cursors: [
					{binding: targetBinding, initializer: acquire},
					{binding: indexBinding, initializer: TypedExpr.intLiteral(0, intType, input.position)}
				],
				locals: [{binding: binding, initializer: element, target: input.target}],
				postLocals: [advance],
				condition: condition
			};
		}
		final pairProtocol = operands.length == 5;
		if (input.bindings.length != (pairProtocol ? 2 : 1))
			throw "iterator lowering changed the selected source binding count";
		final acquire = operands[0];
		final hasNext = operands[1];
		final next = operands[2];
		if (hasNext.getType().getSemanticKey() != "primitive:Bool" || next.getType().hasUnknownComponent())
			throw "iterator protocol requires a Boolean condition and complete result type";
		final allocator = new TyCompilerTemporaryAllocator(input.owner, "iterator-protocol-v2:" + input.target.getCanonicalIdentity(), "__hxhx_iterator_");
		final iterator = allocator.allocate("cursor", acquire.getType());
		final iteratorRead = TypedExpr.localRead(iterator.getSourceName(), iterator.getType(), input.position, iterator);
		final locals:Array<IterationLocal> = [];
		final fields = if (pairProtocol) {
			final pair = allocator.allocate("pair", next.getType());
			final pairRead = TypedExpr.localRead(pair.getSourceName(), pair.getType(), input.position, pair);
			locals.push({binding: pair, initializer: receiver(next, iteratorRead)});
			[pairField(operands[3], pairRead), pairField(operands[4], pairRead)];
		} else {
			[receiver(next, iteratorRead)];
		};
		for (index in 0...input.bindings.length) {
			final binding = input.bindings[index];
			if (binding.getType().getSemanticKey() != fields[index].getType().getSemanticKey())
				throw "iterator result changed its source binding type";
			locals.push({binding: binding, initializer: fields[index], target: input.target});
		}
		return {
			cursors: [{binding: iterator, initializer: acquire}],
			locals: locals,
			postLocals: [],
			condition: receiver(hasNext, iteratorRead)
		};
	}

	/** Statement loops retain their original statement body and control destination. */
	public static function lower(input:IterationInput<TypedStmt>):TypedStmt {
		final plan = prepare(input);
		function variable(local:IterationLocal):TypedStmt {
			final binding = local.binding;
			return TypedStmt.variable(binding.getSourceName(), binding.getType().getCanonicalDisplay(), local.initializer, input.position, null, binding)
				.withControlTarget(local.target);
		}
		final body = [for (local in plan.locals) variable(local)];
		for (step in plan.postLocals)
			body.push(TypedStmt.expressionStmt(step, input.position));
		body.push(input.body);
		final outer = [for (cursor in plan.cursors) variable(cursor)];
		outer.push(TypedStmt.whileStmt(plan.condition, TypedStmt.block(body, input.position), input.position).withControlTarget(input.target));
		return TypedStmt.block(outer, input.position);
	}

	/**
		Expression loops remain an ordinary typed sequence until control lowering.
		That pass must still visit the authored body, so its returns exit the original
		function and its break/continue nodes retain this loop's destination.
	 */
	public static function lowerExpression(input:IterationInput<TypedExpr>):TypedExpr {
		final plan = prepare(input);
		final voidType = TyType.fromHintText("Void");
		function variable(local:IterationLocal):TypedExpr {
			final binding = local.binding;
			return TypedExpr.variableDeclarations([
				TypedExpr.variableDeclaration(binding.getSourceName(), binding.getType().getCanonicalDisplay(), local.initializer, false, false,
					binding.getType(), input.position, binding)
					.withControlTarget(local.target)], voidType, input.position);
		}
		final body = [for (local in plan.locals) variable(local)];
		for (step in plan.postLocals)
			body.push(step);
		body.push(input.body);
		final outer = [for (cursor in plan.cursors) variable(cursor)];
		outer.push(TypedExpr.whileExpr(plan.condition, body, true, voidType, input.position, Normal).withControlTarget(input.target));
		return TypedExpr.block(outer, voidType, input.position);
	}
}
