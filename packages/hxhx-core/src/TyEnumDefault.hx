/** A checked method returned this exact unannotated input, including its open payload identities. */
typedef TyEnumInput = {
	final declaration:TyDeclarationInfo;
	final slot:Int;
	final owner:TyNominalTypeId;
	final result:TyType;
}

/** Recognize only an open application of a declared enum. */
function isOpen(type:TyType, index:TyperIndex):Bool {
	final identity = type.getNominalIdentity();
	if (index == null || identity == null || !type.hasUnknownComponent())
		return false;
	final owner = index.getByFullName(identity.getCanonicalName());
	return owner != null && owner.getIsEnum();
}

/** A sealed open enum payload has an exact binder identity. Only a defaulted input with
	the same identity as the checked result may receive evidence from an omitted call. */
function returnedInput(declaration:TyDeclarationInfo, signature:TyFunSig, index:TyperIndex):Null<TyEnumInput> {
	if (signature == null || declaration == null || index == null)
		return null;
	final result = signature.getReturnType();
	final owner = result.getNominalIdentity();
	if (owner == null
		|| !result.hasOpenMethodParameter()
		|| result.hasUnknownComponent()
		|| TyperContext.expectedEnumOwner(index, result) == null)
		return null;
	final source = declaration.getSourceDeclaration();
	if (source == null)
		return null;
	final args = HxFunctionDecl.getArgs(source);
	final inputs = signature.getArgs();
	for (slot in 0...inputs.length)
		if (slot < args.length
			&& declaration.getSignature().getArgs()[slot].isUnknown()
			&& HxFunctionArg.getDefaultValue(args[slot]).match(Default(_))
			&& inputs[slot].getSemanticKey() == result.getSemanticKey())
			return {
				declaration: declaration,
				slot: slot,
				owner: owner,
				result: result
			};
	return null;
}

/** Candidate selection sees open payloads. Only the selected call can solve them. */
function preview(declaration:TyDeclarationInfo, signature:TyFunSig, index:TyperIndex):TyFunSig {
	final input = returnedInput(declaration, signature, index);
	if (input == null)
		return signature;
	final inputs = signature.getArgs().copy();
	final result = signature.getReturnType();
	inputs[input.slot] = TyType.nominal(input.owner, [
		for (part in result.getTypeArguments())
			part.isOpenMethodParameter() ? TyType.unknown() : part
	]);
	return new TyFunSig(signature.getName(), signature.getIsStatic(), signature.getArgNames(), inputs, signature.getArgOptional(), signature.getArgRest(),
		result, signature.getPos());
}

/** Repeated arguments of the same declaration binder share a single caller variable. */
function reopen(solver:TyInferenceSolver, input:TyEnumInput):TyInferenceTerm {
	final terms = new Map<String, TyInferenceTerm>();
	final arguments = [
		for (part in input.result.getTypeArguments()) {
			final id = part.getOpenMethodParameterIdentity();
			if (id == null) TyInferenceSolver.fromType(part); else {
				final key = id.getCanonicalKey();
				var term = terms.get(key);
				if (term == null) {
					term = solver.reopenParameter(id);
					terms.set(key, term);
				}
				term;
			}
		}
	];
	return Nominal(input.owner, arguments);
}
