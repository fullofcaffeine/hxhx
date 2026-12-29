package hxhx.macro;

import haxe.macro.Expr;
import hxhxmacrohost.MacroContextWire;

/**
	Public method syntax reifies a quote for inspection. Executing that syntax
	as a method loses the macro context's position type and constructor owners.
	Give the ordinary typer executable quotation syntax in the declaring scope.
**/
function quotedMethod(types:MacroTypeServices, declaration:TyDeclarationInfo):Null<String> {
	final source = declaration.getSourceDeclaration();
	var quoted = false;
	TypedBackendSourceWalk.functionDeclaration(source, e -> {
		if (e.match(EMacroExpr(_, _)))
			quoted = true;
	}, _ -> {});
	if (!quoted)
		return null;
	final context = types.getActiveContext();
	if (context.getClassFullName() != declaration.getOwner().getCanonicalName())
		throw "Macro quotation outside its declaring class";
	final file = context.getFilePath();
	final positions = new MacroSyntaxPositions(file);
	final exporter = new QuotationExport(positions);
	final field = @:privateAccess MacroBuildFieldsExport.exportFunctionDecl(source, file, false, exporter);
	final fn = switch field.kind {
		case FFun(value): value;
		default: throw "Expected a macro method";
	};
	final metadata:Array<Metadata> = [];
	for (arg in fn.args) {
		metadata.push(arg.meta ?? []);
		arg.meta = null;
	}
	final syntax = new QuotationImport(positions, exporter.quotes).result({expr: EFunction(FAnonymous, fn), pos: field.pos});
	final loader = @:privateAccess types.loader;
	final built = TyperStage.typeAndBuildStandaloneExpression(syntax, context, loader, declaration.getPosition());
	final writer = MacroContextWire.response();
	writer.string("method");
	final host = @:privateAccess types.typedExprExportHost();
	MacroTypedExprExport.write(host, writer, built.typed, built.type, field.pos, metadata, false, null, true);
	return writer.toString();
}

function rawMethod(types:MacroTypeServices, info:TyNominalInfo, declaration:TyDeclarationInfo):String {
	final writer = MacroContextWire.response();
	writer.string("method");
	final at = @:privateAccess types.exportPosition(info, declaration.getPosition(), types.declarationPosition(info));
	final host = @:privateAccess types.typedExprExportHost();
	final loader = @:privateAccess types.loader;
	MacroMethodExpression.write(host, writer, declaration, loader, at, false, true);
	return writer.toString();
}

/** The exporter and importer exchange the same syntax objects in memory.
	Use object identity so even identical quotes with shared positions stay distinct. */
private class QuotationExport extends MacroSyntaxExport {
	public final quotes = new haxe.ds.ObjectMap<Expr, HxExpr>();

	override function convert(expression:HxExpr, inherited:Position):Expr {
		final result = super.convert(expression, inherited);
		switch expression {
			case EMacroExpr(quoted, wrappers):
				final lowering = new RuntimeQuotation(positions, result.pos);
				quotes.set(result, lowering.lower(quoted, wrappers));
			default:
		}
		return result;
	}
}

private class QuotationImport extends MacroSyntaxImport {
	final quotes:haxe.ds.ObjectMap<Expr, HxExpr>;

	public function new(positions:MacroSyntaxPositions, quotes:haxe.ds.ObjectMap<Expr, HxExpr>) {
		super(positions);
		this.quotes = quotes;
	}

	override function convert(expression:Null<Expr>, statement:Bool):HxExpr {
		if (expression != null && quotes.exists(expression))
			return quotes.get(expression);
		return super.convert(expression, statement);
	}
}

/** Use the compiler's rooted constructors and opaque positions. The VM
	already implements value reification, including nullable and array values,
	so a splice needs no native plugin module on the user's classpath. */
private class RuntimeQuotation extends MacroReificationLowering {
	public function new(positions:MacroSyntaxPositions, at:Position) {
		super(positions, at, _ -> TyType.unknown(), true, true, false);
	}

	public function lower(quoted:HxExpr, wrappers:Null<Array<String>>):HxExpr {
		if (wrappers != null && wrappers.contains("class"))
			return ECheckType(classConstruction(quoted, wrappers.contains("authored")), "haxe.macro.Expr.TypeDefinition");
		return ECheckType(construction(quoted, wrappers), "haxe.macro.Expr");
	}

	override function value(payload:HxExpr, at:HxExpr, positionOverridden:Bool):HxExpr {
		return writtenConstant(payload, at) ?? ECall(HxRootedPath.expression("haxe.macro.Context.makeExpr"), [payload, at]);
	}
}
