package hxhx.macro;

/** Inline reads are constants even when optional method inlining is disabled. */
function inlineConstant(node:TypedExpr):Null<TypedExpr> {
	final field = node.getFieldInfo();
	if (field == null || !field.getIsStatic() || !field.getIsInline())
		return null;
	final pos = node.getPosition();
	final type = field.getType();
	return switch field.getConstant().getKind() {
		case IntValue(n): TypedExpr.intLiteral(n, type, pos);
		case FloatValue(n): TypedExpr.floatLiteral(HxFloatPatternText.value(n), type, pos);
		case BoolValue(v): TypedExpr.boolLiteral(v, type, pos);
		case StringValue(s): TypedExpr.stringLiteral(s, type, pos);
		case NullValue: TypedExpr.nullValue(type, pos);
		case Ordinary | Unresolved(_): null;
	};
}

/** Each subclass constructor contributes one frame above the stack captured by haxe.Exception. */
function exceptionConstructor(index:TyperIndex, owner:TyNominalInfo, body:TypedExpr, ?generation:MacroGenerationInline):TypedExpr {
	final base = index.getByFullName("haxe.Exception");
	if (base == null || owner == base)
		return body;
	final self = MacroTypeServices.nominalTypeOf(owner);
	if (TyNominalAncestor.view(index, self, base.getIdentity()) == null)
		return body;
	final shift = base.declarationForSignature(base.instanceMethod("__shiftStack"));
	if (shift == null || (generation != null && !generation.retained(shift)))
		return body;
	final pos = body.getPosition();
	final signature = TyCallableSignature.fromDeclaration(shift);
	final callee = TypedExpr.instanceMethodRead(TypedExpr.thisValue(self, pos), shift.getSignature().getName(), shift, signature.getFunctionType(), pos);
	final call = TypedExpr.call(callee, [], shift, signature.getResultType(), pos);
	function adjustment():TypedExpr
		return generation == null ? call : generation.expand(call, true);
	// A bare return bypasses the fallthrough call. Leave nested functions and quoted syntax alone.
	function beforeReturn(node:TypedExpr):TypedExpr {
		if (node.getTag().match(Lambda | SourceFunction | MacroExpr | MacroType))
			return node;
		final children = node.getExpressions();
		if (node.getTag() == ReturnExpr && children.length == 0)
			return TypedExpr.controlRegion([adjustment(), node], node.getType(), node.getPosition());
		var changed = false;
		for (i in 0...children.length) {
			final child = beforeReturn(children[i]);
			if (child != children[i]) {
				children[i] = child;
				changed = true;
			}
		}
		return changed ? node.withExpressions(children) : node;
	}
	return TypedExpr.controlRegion([beforeReturn(body), adjustment()], call.getType(), pos);
}

/**
	An inline abstract promotion to the string conversion API can leave a saved local followed
	by a read of its underlying value. Only a direct local is safe to test twice for null.
**/
function stringConversion(index:TyperIndex, call:TypedExpr):Null<TypedExpr> {
	final decl = call.getDeclaration();
	if (decl == null || decl.getOwner().getCanonicalName() != "Std" || decl.getSignature().getName() != "string")
		return null;
	final args = call.getExpressions();
	if (args.length != 2 || args[1].getTag() != Block || !args[1].getType().isDynamic())
		return null;
	final source = promotedLocal(index, args[1]);
	if (source == null)
		return null;
	final pos = call.getPosition();
	final test = TypedExpr.binary("==", source, TypedExpr.nullValue(source.getType(), pos), TyType.fromHintText("Bool"), pos);
	final converted = call.withExpressions([args[0], TypedExpr.castValue(source, "", args[1].getType(), pos, true)]);
	return TypedExpr.ternary(TypedExpr.parenthesized(test, pos), TypedExpr.stringLiteral("null", call.getType(), pos), converted, call.getType(), pos);
}

/** Elide a saved abstract receiver only if the body reads that exact local once. */
function promotedLocal(index:TyperIndex, value:TypedExpr):Null<TypedExpr> {
	if (value.getTag() != Block)
		return null;
	final block = value.getExpressions();
	if (block.length != 2 || block[0].getTag() != Temporary || block[1].getTag() != Block)
		return null;
	final reads = block[1].getExpressions();
	final values = block[0].getExpressions();
	if (reads.length != 1
		|| reads[0].getTag() != LocalRead
		|| values.length != 1
		|| values[0].getTag() != LocalRead
		|| block[0].getLocalBindings().length != 1
		|| reads[0].getLocalBindings().length != 1)
		return null;
	final source = values[0];
	final binding = block[0].getLocalBindings()[0];
	final read = reads[0].getLocalBindings()[0];
	final identity = source.getType().getNominalIdentity();
	final from = identity == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
	if (from == null
		|| !from.getUnderlyingType().isDynamic()
		|| binding == null
		|| read == null
		|| !binding.getIdentity().isCompilerTemporary()
		|| !binding.getIdentity().equals(read.getIdentity()))
		return null;
	return source;
}

/** Reachability and export must agree on the exact abstract accepted by the static conversion. */
function stringMethod(index:TyperIndex, type:TyType):Null<TyDeclarationInfo> {
	final operand = TyAliasExpansion.revealNonNullable(type);
	final identity = operand.getNominalIdentity();
	final owner = identity == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
	final method = owner == null ? null : owner.staticMethod("toString");
	if (method == null
		|| method.getArgs().length != 1
		|| method.getReturnType().getDisplay() != "String"
		|| !TyAliasEquivalence.equivalentTypes(TyAliasExpansion.revealNonNullable(method.getArgs()[0]), operand))
		return null;
	return owner.declarationForSignature(method);
}

/** A nullable abstract with its own string conversion evaluates once before the null test. */
function stringOperand(index:TyperIndex, value:TypedExpr, temps:MacroEnumSwitch):TypedExpr {
	final decl = stringMethod(index, value.getType());
	if (decl == null)
		return value;
	final pos = value.getPosition();
	final type = value.getType();
	final text = decl.getSignature().getReturnType();
	final temp = temps.temporary(type, "tmp");
	final saved = TypedExpr.temporary("tmp", "", value, type, pos, temp);
	final read = value.getTag() == LocalRead ? value : TypedExpr.localRead("tmp", type, pos, temp);
	final check = TypedExpr.binary("==", read, TypedExpr.nullValue(type, pos), TyType.fromHintText("Bool"), pos);
	final callee = TypedExpr.staticMethodRead("toString", decl, TyCallableSignature.fromDeclaration(decl).getFunctionType(), pos, true);
	final converted = TypedExpr.call(callee, [read], decl, text, pos);
	final result = TypedExpr.ternary(TypedExpr.parenthesized(check, pos), TypedExpr.stringLiteral("null", text, pos), converted, text, pos);
	return read == value ? TypedExpr.parenthesized(result, pos) : TypedExpr.block([saved, result], text, pos);
}
