import haxe.ds.StringMap;

/**
	Apply a completed feature decision to an immutable typed program.
	The caller owns discovery and retention policy. This pass only selects runtime
	operands; it must not discover definitions from the branches it chooses.
	Names are the feature protocol's literal keys, not inferred declaration identities.
 */
function lower(program:MacroExpandedProgram, activeFeatures:Array<String>):MacroExpandedProgram {
	program.assertTypedBodyRevisionsCurrent();
	final active = new StringMap<Bool>();
	for (name in activeFeatures) {
		if (name == null)
			throw "feature selection requires literal feature names";
		active.set(name, true);
	}
	final selectedFeatures = [for (name in active.keys()) name];
	selectedFeatures.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
	final previousFeatures = program.getSelectedRuntimeFeatures();
	var changedProgram = previousFeatures.length != selectedFeatures.length;
	if (!changedProgram)
		for (index in 0...selectedFeatures.length)
			if (previousFeatures[index] != selectedFeatures[index])
				changedProgram = true;
	function collectDeclaredExpressions(node:TypedExpr, target:StringMap<Bool>):Void {
		switch node.getTag() {
			case MacroExpr | MacroType | IteratorProtocol:
				return;
			case LocalRead:
			case _:
				for (binding in node.getLocalBindings())
					if (!binding.getIdentity().isCompilerTemporary())
						target.set(binding.getIdentity().getCanonicalKey(), true);
		}
		for (child in node.getExpressions())
			collectDeclaredExpressions(child, target);
	}
	function collectDeclaredStatements(node:TypedStmt, target:StringMap<Bool>):Void {
		for (binding in node.getLocalBindings())
			if (!binding.getIdentity().isCompilerTemporary())
				target.set(binding.getIdentity().getCanonicalKey(), true);
		for (child in node.getExpressions())
			collectDeclaredExpressions(child, target);
		for (child in node.getStatements())
			collectDeclaredStatements(child, target);
	}
	function expression(node:TypedExpr, ?pruned:StringMap<Bool>):TypedExpr {
		final children = node.getExpressions();
		switch node.getTag() {
			case MacroExpr | MacroType:
				return node;
			case IteratorProtocol:
				final replaced = [for (child in children) expression(child, null)];
				for (index in 0...children.length)
					if (children[index] != replaced[index])
						return node.withExpressions(replaced);
				return node;
			case FeatureDefinition:
				return expression(children[0], pruned);
			case FeatureSelection:
				if (active.exists(node.getTexts()[0])) {
					if (pruned != null && children.length == 2)
						collectDeclaredExpressions(children[1], pruned);
					return expression(children[0], pruned);
				}
				if (pruned != null && children.length >= 1)
					collectDeclaredExpressions(children[0], pruned);
				return children.length == 2 ? expression(children[1], pruned) : TypedExpr.sourceGroup([], TyType.fromHintText("Void"), node.getPosition());
			case _:
		}
		final replaced = [for (child in children) expression(child, pruned)];
		for (index in 0...children.length)
			if (children[index] != replaced[index])
				return node.withExpressions(replaced);
		return node;
	}
	function statement(node:TypedStmt, ?pruned:StringMap<Bool>):TypedStmt {
		final expressions = node.getExpressions();
		final statements = node.getStatements();
		final replacedExpressions = [for (child in expressions) expression(child, pruned)];
		final replacedStatements = [for (child in statements) statement(child, pruned)];
		for (index in 0...expressions.length)
			if (expressions[index] != replacedExpressions[index])
				return node.withChildren(replacedExpressions, replacedStatements);
		for (index in 0...statements.length)
			if (statements[index] != replacedStatements[index])
				return node.withChildren(replacedExpressions, replacedStatements);
		return node;
	}
	final modules = [
		for (module in program.getTypedModules()) {
			var changedModule = false;
			final classes = [
				for (owner in module.getTypedClasses()) {
					var changedClass = false;
					final functions = [
						for (fn in owner.getFunctions()) {
							final pruned = new StringMap<Bool>();
							final statements = fn.getBody().getStatements();
							final replacements = [for (entry in statements) statement(entry, pruned)];
							var changedStatements = false;
							for (index in 0...statements.length)
								if (statements[index] != replacements[index])
									changedStatements = true;
							final defaults = fn.getDefaults();
							final replacedDefaults = [
								for (entry in defaults) {
									final replacement = expression(entry.getExpression(), pruned);
									replacement != entry.getExpression() ? new TypedFunctionDefault(entry.getParameterIndex(), replacement) : entry;
								}
							];
							var changedDefaults = false;
							for (index in 0...defaults.length)
								if (defaults[index] != replacedDefaults[index])
									changedDefaults = true;
							var loweredEnvironment:Null<TyFunctionEnv> = null;
							final environment = fn.getEnvironment();
							if (environment != null && pruned.iterator().hasNext()) {
								final surviving = new StringMap<Bool>();
								for (entry in replacements)
									collectDeclaredStatements(entry, surviving);
								for (entry in replacedDefaults)
									collectDeclaredExpressions(entry.getExpression(), surviving);
								final exclusivePruned = new StringMap<Bool>();
								for (key in pruned.keys())
									if (!surviving.exists(key))
										exclusivePruned.set(key, true);
								if (exclusivePruned.iterator().hasNext()) {
									final derived = environment.withoutLocals(exclusivePruned);
									if (derived != environment)
										loweredEnvironment = derived;
								}
							}
							final changed = changedStatements || changedDefaults || loweredEnvironment != null;
							if (changed) changedClass = true;
							changed ? fn.withBody(new TypedFunctionBody(replacements, fn.getBody().getSourceFingerprint()),
								changedDefaults ? replacedDefaults : null, loweredEnvironment) : fn;
						}
					];
					final fields = [
						for (field in owner.getFieldInitializers()) {
							final replacement = expression(field.getExpression());
							final changed = replacement != field.getExpression();
							if (changed) changedClass = true;
							changed ? new TypedFieldInitializer(field.getField(), replacement) : field;
						}
					];
					if (changedClass) changedModule = true;
					changedClass ? owner.withMembers({functions: functions, fields: owner.getFields(), initializers: fields}) : owner;
				}
			];
			if (changedModule) changedProgram = true;
			changedModule ? module.withTypedClasses(classes) : module;
		}
	];
	// Metadata-only changes still need a new program; a repeated selection preserves its exact owner.
	return changedProgram ? new MacroExpandedProgram(modules, program.macroMode, program.getGeneratedOcamlModules(), selectedFeatures) : program;
}
