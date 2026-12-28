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
	final initializers = new haxe.ds.StringMap<TypedExpr>();

	public function new(modules:Array<TypedModule>) {
		for (module in modules)
			for (cls in module.getTypedClasses()) {
				for (fn in cls.getFunctions())
					if (!fn.isBodyOmitted())
						functions.set(fn.getStableIdentity(), fn);
				for (initializer in cls.getFieldInitializers())
					initializers.set(initializer.getField().getCanonicalKey(), initializer.getExpression());
			}
	}

	public function initializer(field:TyFieldInfo):Null<TypedExpr>
		return initializers.get(field.getCanonicalKey());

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
		final body = TypedStatementControl.region(fn.getBody().getStatements(), env.getRootControlTarget(), pos);
		final root = TypedExpr.sourceFunctionExpr(facts, body, [for (value in fn.getDefaults()) value.getExpression()], type, pos,
			[for (parameter in env.getParams()) parameter.toBinding()]);
		final metadata:Array<Metadata> = [
			for (arg in args)
				MacroBuildFieldsExport.parseMetadataEntries(HxFunctionArg.getMetadata(arg), at)
		];
		MacroTypedExprExport.write(host, writer, root, type, at, metadata, true, "method:" + fn.getStableIdentity());
	}
}
