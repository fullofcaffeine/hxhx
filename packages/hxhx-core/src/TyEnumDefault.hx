/** One monomorphic declaration slot. All reads in this caller use the same inference term. */
typedef TyEnumInput = {
	final declaration:TyDeclarationInfo;
	final slot:Int;
	final type:TyType;
	final term:TyInferenceTerm;
}

/** Nullable and aliased enum defaults carry the same payload constraints as the underlying enum. */
function isOpen(type:TyType, index:TyperIndex):Bool {
	if (type == null || index == null)
		return false;
	final value = TyAliasExpansion.revealNonNullable(type);
	return value.hasUnknownComponent() && TyEnumValueCompatibility.isConcreteEnum(index, value);
}

/** A generic operand can carry a default's variables through a record, alias or another application. */
function containsOpen(type:TyType, index:TyperIndex):Bool
	return type != null && type.hasUnknownComponent() && type.containsComponent(part -> isOpen(part, index), []);

/** A written parameter or unrelated open result never makes a declaration an enum default. */
function slots(declaration:TyDeclarationInfo, types:Array<TyType>, index:TyperIndex, openOnly:Bool = true):Array<Int> {
	if (declaration == null || index == null || declaration.getSignature().getArgOptional().indexOf(true) < 0)
		return [];
	final source = declaration.getSourceDeclaration();
	if (source == null)
		return [];
	final args = HxFunctionDecl.getArgs(source);
	return [
		for (slot in 0...types.length)
			if (slot < args.length
				&& declaration.getSignature().getArgs()[slot].isUnknown()
				&& HxFunctionArg.getDefaultValue(args[slot]).match(Default(_))
				&& (!openOnly || types[slot].hasOpenMethodParameter())
				&& TyEnumValueCompatibility.isConcreteEnum(index, TyAliasExpansion.revealNonNullable(types[slot]))) slot
	];
}

/** Recursively replace sealed payloads, preserving repeated binders and all known arguments. */
function reopen(solver:TyInferenceSolver, type:TyType):TyInferenceTerm
	return TyInferenceSubstitution.project(type, part -> {
		final id = part.getOpenMethodParameterIdentity();
		return id == null ? null : solver.reopenParameter(id);
	});

/** Ranking cannot allocate variables in the caller or equate unrelated open identities. */
function previewType(type:TyType):TyType {
	if (!type.hasOpenMethodParameter())
		return type;
	return TyMethodGenericBinding.openPartsUnknown(type);
}

/** On replay, use the selected caller's solved identity even when the argument supplied it. */
function preview(declaration:TyDeclarationInfo, signature:TyFunSig, index:TyperIndex, solved:Array<TyEnumInput>, solver:TyInferenceSolver):TyFunSig {
	final positions = slots(declaration, signature.getArgs(), index);
	if (positions.length == 0)
		return signature;
	final inputs = signature.getArgs().copy();
	for (slot in positions) {
		final input = solver.isSealed() ? Lambda.find(solved, item -> item.declaration == declaration && item.slot == slot) : null;
		inputs[slot] = input == null ? previewType(inputs[slot]) : solver.published(input.term);
	}
	return new TyFunSig(signature.getName(), signature.getIsStatic(), signature.getArgNames(), inputs, signature.getArgOptional(), signature.getArgRest(),
		signature.getReturnType(), signature.getPos());
}
