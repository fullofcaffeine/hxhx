package hxhx.macro;

import haxe.macro.Expr.Metadata;
import haxe.macro.Expr.Position;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter;

/**
	Index the post-lowering generation view by declaration identity. A standalone
	target must see the typed locals and expanded calls the frontend published.
	Re-typing the parsed method as a fresh anonymous function would lose both.
**/
class MacroGenerationExpressions {
	final functions = new haxe.ds.StringMap<TypedFunction>();
	final staticInitializers = new haxe.ds.StringMap<TypedExpr>();
	final constructorWrites = new haxe.ds.StringMap<Array<TypedExpr>>();

	public function new(modules:Array<TypedModule>) {
		for (module in modules)
			for (cls in module.getTypedClasses()) {
				for (fn in cls.getFunctions())
					if (!fn.isBodyOmitted())
						functions.set(fn.getStableIdentity(), fn);
				final writes = new Array<TypedExpr>();
				for (initializer in cls.getFieldInitializers()) {
					final field = initializer.getField();
					final value = initializer.getExpression();
					if (field.getIsStatic()) {
						staticInitializers.set(field.getCanonicalKey(), value);
						continue;
					}
					final pos = value.getPosition();
					final owner = TyType.nominal(field.getOwner(), [
						for (id in TyNominalApplication.parameterIds(cls.getSemanticInfo()))
							TyType.typeParameter(id)
					]);
					final target = TypedExpr.fieldRead(TypedExpr.thisValue(owner, pos), field.getName(), field.getType(), pos, field);
					writes.push(TypedExpr.assign(target, value, field.getType(), pos));
				}
				if (writes.length > 0)
					constructorWrites.set(cls.getSemanticInfo().getFullName(), writes);
			}
	}

	public function staticInitializer(field:TyFieldInfo):Null<TypedExpr>
		return staticInitializers.get(field.getCanonicalKey());

	/**
		Required inlining saves the receiver and arguments before entering the helper.
		Haxe exposes a direct call when a static function simply receives those locals.
		Keep the saves for computations, conversions, reordered arguments or extra work.
	**/
	public static function forwardedCall(block:TypedExpr):Null<TypedExpr> {
		final items = block.getExpressions();
		final count = items.length - 1;
		if (count < 1 || items[0].getTag() != Temporary || items[count].getTag() != Block)
			return null;
		final body = items[count].getExpressions();
		// A Void helper ends in an empty block for normal completion.
		final voidTail = body.length == 2 && block.getType().isVoid() && body[1].getTag() == Block && body[1].getExpressions().length == 0;
		if (body.length != 1 && !voidTail)
			return null;
		final call = body[0];
		final decl = call.getDeclaration();
		if (call.getTag() != Call || decl == null || !decl.getIsStatic() || call.getExtensionProvider() != null)
			return null;
		final args = call.getExpressions();
		if (args.length != items.length || call.getType().getSemanticKey() != block.getType().getSemanticKey())
			return null;
		final direct = [args[0]];
		for (i in 0...count) {
			final save = items[i];
			final read = args[i + 1];
			if (save.getTag() != Temporary || read.getTag() != LocalRead)
				return null;
			final binding = save.getLocalBindings()[0];
			final use = read.getLocalBindings()[0];
			final value = save.getExpressions()[0];
			if (binding == null || use == null || !binding.getIdentity().equals(use.getIdentity()) || value.getTag() != LocalRead)
				return null;
			// A saved argument can itself refer to an earlier temporary in this block.
			final source = value.getLocalBindings()[0];
			if (source == null
				|| source.getIdentity().isCompilerTemporary()
				|| value.getType().getSemanticKey() != read.getType().getSemanticKey())
				return null;
			direct.push(value);
		}
		return call.withExpressions(direct);
	}

	/** The nominal lookup table has no iteration order. Targets lay out storage in declaration order. */
	public static function orderFields(fields:Array<TyFieldInfo>, source:Null<HxClassDecl>):Void {
		if (source == null)
			return;
		final declared = HxClassDecl.getFields(source);
		final order = [for (i in 0...declared.length) declared[i].name => i];
		fields.sort((a, b) -> (order.get(a.getName()) ?? declared.length) - (order.get(b.getName()) ?? declared.length));
	}

	/** An initializer-only constructor belongs to generation. Never replace an inherited call with an empty argument list. */
	public function implicitConstructor(info:TyClassInfo):Null<TypedExpr> {
		final writes = constructorWrites.get(info.getFullName());
		if (writes == null)
			return null;
		if (info.getSuperType() != null)
			throw new MacroTypeUnsupported("inherited constructor with instance initializers in " + info.getFullName());
		final pos = writes[0].getPosition();
		final result = TyType.fromHintText("Void");
		return TypedExpr.lambda([], TypedExpr.controlRegion(writes, result, pos), TyType.functionType([], result), pos);
	}

	public function method(declaration:TyDeclarationInfo):TypedFunction {
		final fn = functions.get(declaration.getIdentity().getCanonicalKey());
		if (fn == null || fn.getEnvironment() == null)
			throw new MacroTypeUnsupported("missing generation body for " + declaration.getSignature().getName());
		return fn;
	}

	/** Adapt statements to the existing typed-expression writer without changing parameter or return identities. */
	public function write(host:MacroTypedExprExport.MacroTypedExprExportHost, writer:MacroSyntaxWireWriter, declaration:TyDeclarationInfo, type:TyType,
			at:Position):Void {
		final fn = method(declaration);
		final env = fn.getEnvironment();
		final args = HxFunctionDecl.getArgs(fn.getSourceDeclaration());
		final facts = new HxSourceFunction({
			kind: Anonymous,
			placement: Value,
			arguments: [for (arg in args) HxFunctionArg.getName(arg)],
			signature: new HxLambdaSignature([
				for (arg in args)
					{
						isOptional: HxFunctionArg.getIsOptional(arg),
						isRest: HxFunctionArg.getIsRest(arg),
						hasDefault: HxFunctionArg.getDefaultValue(arg) != NoDefault
					}
			])
		});
		final pos = declaration.getPosition();
		var body = TypedStatementControl.region(fn.getBody().getStatements(), env.getRootControlTarget(), pos);
		if (declaration.getSignature().getName() == "new") {
			final writes = constructorWrites.get(declaration.getOwner().getCanonicalName());
			if (writes != null)
				body = TypedExpr.controlRegion(writes.concat(body.getExpressions()), body.getType(), pos);
		}
		final root = TypedExpr.sourceFunctionExpr(facts, body, [for (value in fn.getDefaults()) value.getExpression()], type, pos,
			[for (parameter in env.getParams()) parameter.toBinding()]);
		final metadata:Array<Metadata> = [
			for (arg in args)
				MacroBuildFieldsExport.parseMetadataEntries(HxFunctionArg.getMetadata(arg), at)
		];
		MacroTypedExprExport.write(host, writer, root, type, at, metadata, true, "method:" + fn.getStableIdentity());
	}
}
