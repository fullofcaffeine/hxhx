/**
	Turn an applied multi-type constructor into its exact authored factory call.
	Haxe supplies null backing storage as the receiver or as a leading static argument.
	The selected callable validates those operands without evaluating or reordering
	them. The outer abstract view preserves the factory's runtime representation.
 */
class TypedMultiTypeConstruction {
	final selection:TyMultiTypeSelection;
	final binding:TypedNamedCallBinding;

	public function new(selection:TyMultiTypeSelection, index:TyperIndex, sources:Array<HxExpr>, types:Array<TyType>) {
		selection.assertCurrent(index, selection.getConstructedType());
		this.selection = selection;
		final callable = selection.getCallableType();
		final isStatic = selection.getDeclaration().getIsStatic();
		final arguments = isStatic ? [HxExpr.ENull].concat(sources) : sources;
		final argumentTypes = isStatic ? [callable.getFunctionArguments()[0]].concat(types) : types;
		binding = new TypedNamedCallBinding(selection.getDeclaration(), null,
			TyCallbackArgumentContext.publish(TyCallableSignature.fromFunctionValue(callable), arguments, argumentTypes, index));
	}

	/** A copied construction cannot borrow the selected declaration with changed operands or result type. */
	public function apply(arguments:Array<TypedExpr>, result:TyType, position:Null<HxPos>):TypedExpr {
		if (result.getSemanticKey() != selection.getConstructedType().getSemanticKey())
			throw "multi-type construction belongs to another applied result";
		final declaration = selection.getDeclaration();
		final callable = selection.getCallableType();
		final isStatic = declaration.getIsStatic();
		final operands = isStatic ? [TypedExpr.nullValue(callable.getFunctionArguments()[0], position)].concat(arguments) : arguments;
		final kinds = TypedExpr.operandKinds(operands);
		binding.assertCurrent(declaration, null, TypedExpr.operandTypes(operands, kinds), kinds, selection.getStorageType());
		final name = declaration.getSignature().getName();
		final callee = isStatic ? TypedExpr.staticMethodRead(name, declaration, callable, position,
			true) : TypedExpr.instanceMethodRead(TypedExpr.nullValue(result, position), name, declaration, callable, position);
		final call = TypedExpr.call(callee, operands, declaration, selection.getStorageType(), position, isStatic).withNamedArguments(binding);
		return TypedExpr.castValue(call, "", result, position, true);
	}

	public function getSemanticKey():String
		return CompilerCacheIdentity.encode([selection.getConstructedType().getSemanticKey(), binding.getSemanticKey()]);

	/**
		A structural call on `this` has no declaration until the abstract's storage is known.
		Recover only a unique nullary method with the exact checked callable. The saved receiver
		already holds the provider and evaluating the factory a second time would be wrong.
	**/
	public static function providerMethod(index:TyperIndex, receiver:TypedExpr, callee:TypedExpr, source:TypedExpr):Null<{
		final callee:TypedExpr;
		final declaration:TyDeclarationInfo;
		final result:TyType;
	}> {
		if (source.getTag() != FieldRead || source.getExpressions().length != 1 || source.getExpressions()[0].getTag() != ThisValue)
			return null;
		final name = source.getTexts()[0];
		final field = TyStructuralFieldRead.resolveField(source.getExpressions()[0].getType(), name);
		if (field == null || !field.kind.match(Method([])))
			return null;
		final storage = switch TyMultiTypeSelection.select(index, receiver.getType()) {
			case Selected(plan): plan.getStorageType();
			case _: return null;
		};
		final identity = storage.getNominalIdentity();
		final provider = identity == null ? null : index.getByFullName(identity.getCanonicalName());
		if (provider == null || provider.instanceMethodCandidates(name).length != 1)
			return null;
		final member = provider.instanceMethod(name);
		if (member == null || member.getArgs().length != 0)
			return null;
		final declaration = provider.declarationForSignature(member);
		if (declaration == null || !declaration.getIsPublic() || declaration.getTypeParameterIds().length != 0)
			return null;
		final applied = TyNominalApplication.signature(index, provider, storage, member);
		final callable = TyCallableSignature.fromDeclaration(declaration, applied).getFunctionType();
		if (callable.getSemanticKey() != callee.getType().getSemanticKey())
			return null;
		return {
			callee: TypedExpr.instanceMethodRead(receiver.withType(storage), name, declaration, callable, callee.getPosition()),
			declaration: declaration,
			result: applied.getReturnType()
		};
	}
}
