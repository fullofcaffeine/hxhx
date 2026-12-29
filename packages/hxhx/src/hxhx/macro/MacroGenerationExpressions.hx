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
	final sourceFiles = new haxe.ds.StringMap<String>();
	final classes = new haxe.ds.ObjectMap<TyNominalInfo, Bool>();
	final retention:Null<TypedEmissionRetention>;
	final fields = new haxe.ds.StringMap<Bool>();
	final functions = new haxe.ds.StringMap<TypedFunction>();
	final staticInitializers = new haxe.ds.StringMap<TypedExpr>();
	final constructorWrites = new haxe.ds.StringMap<Array<TypedExpr>>();
	var exceptionInline:Null<MacroGenerationInline>;

	public function new(modules:Array<TypedModule>, ?retention:TypedEmissionRetention, ?paths:Array<String>) {
		this.retention = retention;
		for (module in modules) {
			// PosInfos preserves the configured class path spelling, even when
			// the resolver canonicalized the file for module lookup.
			final origin = module.getSourceOrigin();
			if (paths != null && !origin.isSynthetic)
				sourceFiles.set(origin.sourceModulePath,
					haxe.io.Path.addTrailingSlash(paths[origin.selectedClassPathIndex]) + origin.sourceModulePath.split(".").join("/") + ".hx");
			for (cls in module.getTypedClasses()) {
				classes.set(cls.getSemanticInfo(), true);
				for (field in cls.getFields())
					fields.set(cls.getSemanticInfo().fieldInfo(field.name).getCanonicalKey(), true);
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
					writes.unshift(TypedExpr.assign(target, value, field.getType(), pos));
				}
				if (writes.length > 0)
					constructorWrites.set(cls.getSemanticInfo().getFullName(), writes);
			}
		}
	}

	public function isEmptyProjectAbstract(info:TyAbstractInfo):Bool
		return retention != null
			&& retention.keepsProjectDeclaration(info)
			&& info.getFieldInfos().length == 0
			&& info.getDeclarations().length == 0;

	public function hasClass(info:TyNominalInfo):Bool
		return classes.exists(info);

	public function hasField(field:TyFieldInfo):Bool
		return fields.exists(field.getCanonicalKey());

	/** Unannotated methods publish the result inferred while typing the sealed body. */
	public function returnType(declaration:TyDeclarationInfo):TyType {
		final type = declaration.getSignature().getReturnType();
		final fn = functions.get(declaration.getIdentity().getCanonicalKey());
		if (!type.isUnknown() || fn == null || fn.getEnvironment() == null)
			return type;
		return fn.getEnvironment().getReturnExprType() ?? type;
	}

	public function hasMethod(method:TyDeclarationInfo):Bool
		return functions.exists(method.getIdentity().getCanonicalKey());

	/** All lazy constructor exports share a counter distinct from the pre-DCE pass. */
	function exceptionPass(index:TyperIndex):MacroGenerationInline {
		if (exceptionInline == null)
			exceptionInline = new MacroGenerationInline(functions, index, "exception-inline");
		return exceptionInline;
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
			if (save.getTag() != Temporary || read.getTag() != LocalRead || save.getExpressions().length != 1 || save.getLocalBindings().length != 1
				|| read.getLocalBindings().length != 1)
				return null;
			final binding = save.getLocalBindings()[0];
			final use = read.getLocalBindings()[0];
			final value = save.getExpressions()[0];
			if (binding == null
				|| use == null
				|| !binding.getIdentity().equals(use.getIdentity())
				|| value.getTag() != LocalRead
				|| value.getLocalBindings().length != 1)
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

	/** Bind fresh child parameters to the applied ancestor signature and forward them to the immediate superclass. */
	public function implicitConstructor(index:TyperIndex, info:TyClassInfo):Null<{body:TypedExpr, ancestor:Null<TyDeclarationInfo>}> {
		if (retention != null && !retention.retainsImplicitConstructor(info))
			return null;
		final writes = constructorWrites.get(info.getFullName());
		final result = TyType.fromHintText("Void");
		final inherited = TypedConstructorPath.inheritedSignature(index, info);
		if (inherited == null) {
			if (writes == null)
				return null;
			if (info.getSuperType() != null)
				throw new MacroTypeUnsupported("unresolved inherited constructor in " + info.getFullName());
			final pos = writes[0].getPosition();
			return {body: TypedExpr.lambda([], TypedExpr.controlRegion(writes, result, pos), TyType.functionType([], result), pos), ancestor: null};
		}
		final signature = inherited.signature;
		final pos = signature.getPos();
		final args = HxFunctionDecl.getArgs(inherited.declaration.getSourceDeclaration());
		final parameters = TyCallableSignature.fromDeclaration(inherited.declaration, signature).getFunctionType().getFunctionParameters();
		final bindings = new Array<TyLocalBinding>();
		final reads = new Array<TypedExpr>();
		for (i in 0...parameters.length) {
			final name = args[i].name;
			// The parent owns the default expression. The child forwards an omitted argument as null.
			final p = parameters[i];
			if (args[i].defaultValue != NoDefault)
				parameters[i] = {
					name: name,
					type: TyFunctionParameter.declarationBodyType(p.type, args[i]),
					isOptional: true,
					isRest: p.isRest,
					metadata: p.metadata,
					preserveOptionalType: true
				};
			final parameter = TyFunctionParameter.macroType(parameters[i]);
			final id = TyLocalId.forSourceDeclaration(info.getFullName() + ".new", i, Parameter, name);
			final binding = new TyLocalBinding(id, name, parameter, Parameter);
			bindings.push(binding);
			reads.push(TypedExpr.localRead(name, parameter, pos, binding));
		}
		final body = writes == null ? [] : writes.copy();
		body.push(TypedExpr.call(TypedExpr.superValue(info.getSuperType(), pos), reads, inherited.declaration, result, pos));
		final forwarded = [
			for (i in 0...args.length)
				new HxFunctionArg(args[i].name, "", NoDefault, parameters[i].isOptional, parameters[i].isRest)
		];
		final block = MacroGenerationValues.exceptionConstructor(index, info, TypedExpr.controlRegion(body, result, pos), exceptionPass(index));
		return {
			body: TypedExpr.sourceFunctionExpr(functionFacts(forwarded), block, [], TyType.functionSignature(parameters, result), pos, bindings),
			ancestor: inherited.declaration
		};
	}

	public function method(declaration:TyDeclarationInfo):TypedFunction {
		final fn = functions.get(declaration.getIdentity().getCanonicalKey());
		if (fn == null || fn.getEnvironment() == null)
			throw new MacroTypeUnsupported("missing generation body for " + declaration.getSignature().getName());
		return fn;
	}

	static function functionFacts(args:Array<HxFunctionArg>):HxSourceFunction {
		return new HxSourceFunction({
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
	}

	/** Adapt statements to the existing typed-expression writer without changing parameter or return identities. */
	public function write(host:MacroTypedExprExport.MacroTypedExprExportHost, writer:MacroSyntaxWireWriter, declaration:TyDeclarationInfo, type:TyType,
			at:Position):Void {
		final fn = method(declaration);
		final env = fn.getEnvironment();
		final args = HxFunctionDecl.getArgs(fn.getSourceDeclaration()).copy();
		final parameters = [for (parameter in env.getParams()) parameter.toBinding()];
		final pos = declaration.getPosition();
		var body = TypedStatementControl.region(fn.getBody().getStatements(), env.getRootControlTarget(), pos, true);
		final abstractOwner = declaration.getIsStatic() ? null : host.index.getAbstractByFullName(declaration.getOwner().getCanonicalName());
		if (abstractOwner != null) {
			if (declaration.getSignature().getName() == "new") {
				final exprs = body.getExpressions();
				if (exprs.length != 1 || exprs[0].getTag() != Assign || exprs[0].getExpressions()[0].getTag() != ThisValue)
					throw new MacroTypeUnsupported("abstract constructor needs a single underlying value");
				body = TypedExpr.controlRegion([
					TypedExpr.returnExpr(exprs[0].getExpressions()[1], TyType.noNormalCompletion(), pos)
				], TyType.noNormalCompletion(), pos);
			} else {
				final parameter = new TyLocalBinding(TyLocalId.forCompilerTemporary(fn.getStableIdentity(), "receiver", 0, "this1"), "this1",
					abstractOwner.getUnderlyingType(), CompilerTemporary);
				args.unshift(new HxFunctionArg("this1", "", NoDefault, false, false));
				parameters.unshift(parameter);
				function receiver(node:TypedExpr):TypedExpr {
					if (node.getTag() == ThisValue)
						return TypedExpr.localRead("this1", parameter.getType(), node.getPosition(), parameter);
					final children = node.getExpressions();
					var changed = false;
					for (i in 0...children.length) {
						final child = receiver(children[i]);
						if (children[i] != child) {
							children[i] = child;
							changed = true;
						}
					}
					return changed ? node.withExpressions(children) : node;
				}
				body = receiver(body);
			}
		} else if (declaration.getSignature().getName() == "new") {
			final writes = constructorWrites.get(declaration.getOwner().getCanonicalName());
			if (writes != null)
				body = TypedExpr.controlRegion(writes.concat(body.getExpressions()), body.getType(), pos);
			final owner = host.index.getByFullName(declaration.getOwner().getCanonicalName());
			body = MacroGenerationValues.exceptionConstructor(host.index, owner, body, exceptionPass(host.index));
		}
		final root = TypedExpr.sourceFunctionExpr(functionFacts(args), body, [for (value in fn.getDefaults()) value.getExpression()], type, pos, parameters);
		final metadata:Array<Metadata> = [
			for (arg in args)
				MacroBuildFieldsExport.parseMetadataEntries(HxFunctionArg.getMetadata(arg), at)
		];
		MacroTypedExprExport.write(host, writer, root, type, at, metadata, true, "method:" + fn.getStableIdentity(), false, declaration,
			sourceFiles.get(declaration.getModulePath()));
	}
}
