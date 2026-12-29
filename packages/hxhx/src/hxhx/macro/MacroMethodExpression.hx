package hxhx.macro;

import haxe.macro.Expr;
import hxhx.macro.MacroTypedExprExport.MacroTypedExprExportHost;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter;

/**
	Type a requested method in its declaring module. Reuse the build-field
	exporter for argument defaults and body shape, and the ordinary expression
	typer for binding identities. Parameter annotations belong to the typed
	variables, so carry them separately from the anonymous function syntax.
**/
function write(host:MacroTypedExprExportHost, writer:MacroSyntaxWireWriter, declaration:TyDeclarationInfo, loader:Null<ModuleLoader>, at:Position,
		generationPhase:Bool = false, preserveRawSwitch:Bool = false):Void {
	final modulePath = declaration.getModulePath();
	final registered = host.index.getRegisteredModule(modulePath);
	if (registered == null)
		throw new MacroTypeUnsupported("no source module for method in " + modulePath);
	final parsed = ResolvedModule.getParsed(registered);
	final file = parsed.getFilePath();
	final owner = parsed.getDecl();
	final pack = HxModuleDecl.getPackagePath(owner);
	final directives = HxModuleDecl.getDirectives(owner);
	final resolved = TyperStage.resolveModuleDirectives(directives, pack, modulePath, host.index, loader);
	final context = new TyperContext(host.index, file, modulePath, pack, directives, declaration.getOwner().getCanonicalName(), loader, resolved);
	final positions = new MacroSyntaxPositions(file);
	final field = MacroBuildFieldsExport.exportFunctionDecl(declaration.getSourceDeclaration(), file, false, new MacroSyntaxExport(positions));
	final fn = switch field.kind {
		case FFun(value): value;
		case _: throw new MacroTypeUnsupported("expected method " + field.name);
	};
	final parameters:Array<Metadata> = [];
	for (arg in fn.args) {
		parameters.push(arg.meta == null ? [] : arg.meta);
		arg.meta = null;
	}
	final expression:Expr = {expr: EFunction(FAnonymous, fn), pos: field.pos};
	final syntax = new MacroSyntaxImport(positions).result(expression);
	final built = TyperStage.typeAndBuildStandaloneExpression(syntax, context, loader, declaration.getPosition());
	final scopeKey = "method:" + declaration.getIdentity().getCanonicalKey();
	MacroTypedExprExport.write(host, writer, built.typed, built.type, at, parameters, generationPhase, scopeKey, preserveRawSwitch);
}
