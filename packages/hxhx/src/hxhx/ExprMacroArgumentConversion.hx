package hxhx;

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
	final slots = new Map<Int, TyType>();
	for (i in 0...signature.getArgs().length) {
		final parameter = TyCallableSignature.argumentParameter(signature, i);
		// Optional skipping and spreads need full call alignment. Only the
		// fixed positional prefix has an unambiguous destination this early.
		if (parameter.isOptional || parameter.isRest)
			break;
		final expected = TyAliasExpansion.revealNonNullable(parameter.type);
		final id = expected.getNominalIdentity();
		final owner = id == null ? null : index.getAbstractByFullName(id.getCanonicalName());
		if (owner != null)
			for (candidate in owner.getDeclarations())
				if (isFromMacro(candidate))
					slots.set(i, expected);
	}
	if (!slots.keys().hasNext())
		return null;
	final variables = new MacroTypeVariables();
	final params = method.getTypeParameterIds();
	final bindings = TyTypeSubstitution.bind(params, [for (_ in params) variables.fresh()], signature.getName());
	return (position, operand) -> {
		final target = slots.get(position);
		if (target == null)
			return operand;
		final expected = TyTypeSubstitution.apply(target, bindings);
		final actual = inferReceiverType(operand, context, scope, loader);
		if (actual == null
			|| actual.isDynamic()
			|| actual.isNullLiteral()
			|| actual.isUnknown()
			|| TyMethodGenericBinding.sameTypeConstructor(target, actual)
			|| TyImplicitConversionPlan.select(index, target, actual) != null)
			return operand;
		final ordinary = TyAbstractMethodConversion.select(index, target, actual);
		final owner = index.getAbstractByFullName(target.getNominalIdentity().getCanonicalName());
		if (ordinary != null && ordinary.getDeclaration().getOwner().getCanonicalName() != owner.getFullName())
			return operand;
		for (candidate in owner.getDeclarations()) {
			if (ordinary != null && candidate == ordinary.getDeclaration())
				break;
			if (!isFromMacro(candidate))
				continue;
			final input = candidate.getSignature().getArgs()[0];
			if (!input.isDynamic() && TyAssignmentCompatibility.classify(input, actual, Unchecked) != Compatible)
				continue;
			final expanded = dispatch({call: new SelectedExprMacroCall(candidate, operand, [operand]), expected: expected, variables: variables});
			if (expanded == null)
				return operand;
			for (parameter in params) {
				final key = parameter.getCanonicalKey();
				final solved = variables.binding(bindings.get(key));
				if (solved != null)
					bindings.set(key, solved);
			}
			final resolved = TyTypeSubstitution.apply(target, bindings);
			return resolved.hasUnknownComponent() ? expanded : HxExpr.ECheckType(expanded, resolved.getCanonicalDisplay());
		}
		return operand;
	};
}

private function isFromMacro(method:TyDeclarationInfo):Bool {
	if (!method.hasMacroTargetView() || !method.getIsStatic() || !TyAbstractMethodConversion.hasConversion(method.getMetadata(), "from"))
		return false;
	final sig = method.getSignature();
	return sig.getArgs().length == 1 && !sig.getArgOptional()[0] && !sig.getArgRest()[0];
}
