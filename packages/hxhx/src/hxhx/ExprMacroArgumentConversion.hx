package hxhx;

import haxe.ds.StringMap;
import hxhx.ExprMacroDeclarationSelector;
import hxhx.macro.MacroTypeVariables;

typedef ArgumentMacro = {
	final call:SelectedExprMacroCall;
	final expected:TyType;
	final variables:MacroTypeVariables;
}

/**
	An unambiguous helper provides a destination before the body typer can
	rank its arguments. A macro can solve a method parameter via Context.unify.
	Carry that constraint back as a checked annotation on the expansion so
	ordinary call inference checks the remaining arguments in the rebuilt index.
**/
function conversions(call:HxExpr, context:TyperContext, scope:ExprMacroSelectionScope, loader:Null<ModuleLoader>,
		dispatch:ArgumentMacro->Null<HxExpr>):Null<(Int, HxExpr) -> HxExpr> {
	final method = switch call {
		case ECall(callee, args) if (args.length > 0):
			final target = select(callee, context, scope, true);
			if (target == null || !target.getSignature().acceptsArity(args.length))
				return null;
			target;
		default: return null;
	};
	final index = context.getIndex();
	final signature = method.getSignature();
	final slots = new Map<Int, {target:TyType, owner:TyAbstractInfo}>();
	for (i in 0...signature.getArgs().length) {
		final parameter = TyCallableSignature.argumentParameter(signature, i);
		// Optional skipping and spreads need full call alignment. Only the
		// fixed positional prefix has an unambiguous destination this early.
		if (parameter == null || parameter.isOptional || parameter.isRest)
			break;
		final expected = TyAliasExpansion.revealNonNullable(parameter.type);
		final id = expected.getNominalIdentity();
		if (id == null)
			continue;
		final owner = index.getAbstractByFullName(id.getCanonicalName());
		if (owner != null && owner.getTypeParameterIds().length == expected.getTypeArguments().length)
			for (candidate in owner.getDeclarations())
				if (isFromMacro(candidate)) {
					slots.set(i, {target: expected, owner: owner});
					break;
				}
	}
	if (!slots.keys().hasNext())
		return null;
	final variables = new MacroTypeVariables();
	final params = method.getTypeParameterIds();
	final bindings = TyTypeSubstitution.bind(params, [for (_ in params) variables.fresh()], signature.getName());
	return (position, operand) -> {
		final slot = slots.get(position);
		if (slot == null)
			return operand;
		final target = slot.target;
		final owner = slot.owner;
		final actual = inferReceiverType(operand, context, scope, loader);
		final revealedActual = actual == null ? null : TyAliasExpansion.revealNonNullable(actual);
		if (actual == null
			|| revealedActual == null
			|| actual.isVoid()
			|| revealedActual.isVoid()
			|| revealedActual.isDynamic()
			|| revealedActual.isNullLiteral()
			|| revealedActual.isUnknown()
			|| TyMethodGenericBinding.sameTypeConstructor(target, revealedActual)
			|| TyImplicitConversionPlan.select(index, target, revealedActual) != null)
			return operand;
		final ordinary = TyAbstractMethodConversion.select(index, target, revealedActual);
		if (ordinary != null && ordinary.getDeclaration().getOwner().getCanonicalName() != owner.getFullName())
			return operand;
		final open = params.length > 0 && target.hasTypeParameter();
		if (open)
			for (output in TyAbstractConversionViews.outputs(index, revealedActual))
				if (matchesView(index, output, target, bindings))
					return operand;
		for (candidate in owner.getDeclarations()) {
			if (ordinary != null && candidate == ordinary.getDeclaration())
				break;
			if (!isFromMacro(candidate))
				continue;
			if (open)
				for (input in TyAbstractConversionViews.inputs(index, target, candidate))
					if (matchesView(index, revealedActual, input, bindings))
						return operand;
			final trial = bindings.copy();
			if (!matchesMacro(index, owner, target, candidate, revealedActual, trial))
				continue;
			final expanded = dispatch({
				call: new SelectedExprMacroCall(candidate, operand, [operand]),
				expected: TyTypeSubstitution.apply(target, trial),
				variables: variables
			});
			if (expanded == null)
				return operand;
			for (parameter in params) {
				final key = parameter.getCanonicalKey();
				final token = trial.get(key);
				if (token != null)
					bindings.set(key, variables.binding(token) ?? token);
			}
			final resolved = TyTypeSubstitution.apply(target, bindings);
			return resolved.hasUnknownComponent() ? expanded : HxExpr.ECheckType(expanded, resolved.getCanonicalDisplay());
		}
		return operand;
	};
}

/** Each trial owns fresh variables. Only the chosen macro may refine the helper's tokens. */
private function helperTerms(solver:TyInferenceSolver, bindings:StringMap<TyType>):StringMap<TyInferenceTerm> {
	return [
		for (key => token in bindings)
			key => token.isUnknown() ? solver.fresh() : TyInferenceSolver.fromType(token)
	];
}

private function matchesView(index:TyperIndex, actual:TyType, input:TyType, bindings:StringMap<TyType>):Bool {
	final solver = new TyInferenceSolver("argument-conversion-view");
	return accepts(index, solver, TyInferenceSubstitution.apply(input, helperTerms(solver, bindings)), actual);
}

/** One conversion is already being selected. Allow assignment, ancestry and record
	width at its input, without searching for a second abstract conversion. */
private function accepts(index:TyperIndex, solver:TyInferenceSolver, input:TyInferenceTerm, actual:TyType):Bool {
	final expected = solver.preview(input);
	if (expected.isDynamic() || TyAssignmentCompatibility.classify(expected, actual, Unchecked) == Compatible)
		return true;
	final source = TyInferenceSolver.fromType(actual);
	if (expected.isAnonymous()) {
		final id = actual.getNominalIdentity();
		if (id != null && index.getAbstractByFullName(id.getCanonicalName()) != null)
			return false;
		return TyStructuralConstraint.constrainTerm(index, solver, source, input);
	}
	final projected = TyInferenceNominalContext.view(index, source, expected);
	return projected != null && solver.constrain(input, projected);
}

/** Solve the target-view result and operand together. A plain Expr result leaves
	the destination open for Context.unify, while ExprOf must match it exactly. */
private function matchesMacro(index:TyperIndex, owner:TyAbstractInfo, target:TyType, candidate:TyDeclarationInfo, actual:TyType,
		bindings:StringMap<TyType>):Bool {
	final solver = new TyInferenceSolver(candidate.getIdentity().getCanonicalKey());
	final terms = helperTerms(solver, bindings);
	final destination = TyInferenceSubstitution.apply(target, terms);
	final own = TyTypeSubstitution.bind(owner.getTypeParameterIds(), target.getTypeArguments(), owner.getFullName());
	final parameters = candidate.getTypeParameterIds();
	for (parameter in parameters)
		terms.set(parameter.getCanonicalKey(), solver.fresh());
	function applied(type:TyType):TyInferenceTerm
		return TyInferenceSubstitution.apply(TyAliasExpansion.revealNonNullable(TyTypeSubstitution.apply(type, own)), terms);
	final signature = candidate.getSignature();
	final result = signature.getReturnType();
	if (!result.isDynamic() && !solver.constrain(applied(result), destination))
		return false;
	if (!accepts(index, solver, applied(signature.getArgs()[0]), actual))
		return false;
	for (parameter in parameters.concat(owner.getTypeParameterIds())) {
		for (bound in index.getParameterBounds(parameter))
			if (!TyAbstractMethodConversion.acceptsBound(index, solver.preview(applied(bound)), solver.preview(applied(TyType.typeParameter(parameter)))))
				return false;
	}
	for (key => term in terms)
		if (bindings.exists(key)) {
			final solved = solver.preview(term);
			if (!solved.hasUnknownComponent())
				bindings.set(key, solved);
		}
	return true;
}

private function isFromMacro(method:TyDeclarationInfo):Bool {
	if (!method.hasMacroTargetView() || !method.getIsStatic() || !TyAbstractMethodConversion.hasConversion(method.getMetadata(), "from"))
		return false;
	final sig = method.getSignature();
	return sig.getArgs().length == 1 && !sig.getArgOptional()[0] && !sig.getArgRest()[0];
}
