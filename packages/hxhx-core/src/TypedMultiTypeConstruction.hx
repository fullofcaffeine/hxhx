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
		final operands = selection.factoryOperands(sources, types);
		binding = new TypedNamedCallBinding(selection.getDeclaration(), null,
			TyCallbackArgumentContext.publish(TyCallableSignature.fromFunctionValue(callable), operands.sources, operands.types, index));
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
		Recover only a unique method with the same inputs and a compatible result. The saved receiver
		already holds the provider and evaluating the factory a second time would be wrong.
	**/
	public static function providerMethod(index:TyperIndex, receiver:TypedExpr, call:TypedExpr, source:TypedExpr):Null<TypedExpr> {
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
		if (member == null)
			return null;
		final declaration = provider.declarationForSignature(member);
		if (declaration == null || !declaration.getIsPublic() || declaration.getTypeParameterIds().length != 0)
			return null;
		final applied = TyNominalApplication.signature(index, provider, storage, member);
		final signature = TyCallableSignature.fromDeclaration(declaration, applied);
		final callable = signature.getFunctionType();
		final children = call.getExpressions();
		final callee = children[0];
		final expected = callee.getType();
		if (!expected.isFunction()
			|| callable.withFunctionTypes(callable.getFunctionArguments(), expected.getFunctionReturn()).getSemanticKey() != expected.getSemanticKey()
			|| TyAssignmentCompatibility.classify(expected.getFunctionReturn(), applied.getReturnType(), Unchecked) != Compatible)
			return null;
		final arguments = children.slice(1);
		final kinds = TypedExpr.operandKinds(arguments);
		final types = TypedExpr.operandTypes(arguments, kinds);
		// Preserve checked omissions. A narrower provider result needs a new
		// named binding because the signature includes the result type.
		final retained = call.getArgumentBinding();
		final binding = retained != null
			&& retained.getFunctionType()
				.getSemanticKey() == callable.getSemanticKey() ? retained : TyCallArgumentBinding.require(signature, types, kinds, Unchecked);
		binding.assertCurrent(callable, types, kinds);
		final method = TypedExpr.instanceMethodRead(receiver.withType(storage), name, declaration, callable, callee.getPosition());
		return TypedExpr.call(method, arguments, declaration, applied.getReturnType(), call.getPosition())
			.withNamedArguments(new TypedNamedCallBinding(declaration, null, binding));
	}
}
