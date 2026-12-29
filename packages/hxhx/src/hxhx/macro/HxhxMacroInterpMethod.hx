package hxhx.macro;

import haxe.macro.Expr;
import MacroReificationLowering.RuntimeQuotation;
import hxhxmacrohost.MacroContextWire;

/**
	Public method syntax reifies a quote for inspection. Executing that syntax
	as a method loses the macro context's position type and constructor owners.
	Give the ordinary typer executable quotation syntax in the declaring scope.
**/
function executableMethod(types:MacroTypeServices, declaration:TyDeclarationInfo, patterns:Map<String, TypedGuardedPatternPlan>):String {
	final source = declaration.getSourceDeclaration();
	final context = types.getActiveContext();
	if (context.getClassFullName() != declaration.getOwner().getCanonicalName())
		throw "Macro method outside its declaring class";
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
	// The wrapper owns the value arguments and defaults only. The method
	// environment supplies its original type parameter identities and the
	// implicit receiver. Nested functions still go through normal validation.
	final scope = @:privateAccess TyperStage.setupFunctionEnv(source, context, declaration.getIdentity().getCanonicalKey(), declaration,
		HxFunctionDecl.getBody(source), false, true);
	fn.params = [];
	final syntax = new QuotationImport(positions, exporter.quotes).result({expr: EFunction(FAnonymous, fn), pos: field.pos});
	final loader = @:privateAccess types.loader;
	final built = TyperStage.typeAndBuildStandaloneExpression(syntax, context, loader, declaration.getPosition(), scope);
	final writer = MacroContextWire.response();
	writer.string("method");
	final host = @:privateAccess types.typedExprExportHost();
	MacroTypedExprExport.write(host, writer, prepare(built.typed, patterns), built.type, field.pos, metadata, false, null, true);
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

/** The public wire drops pattern operands. Keep the typer's decision plan
	under a private key that cannot be a source identifier. Send locals,
	guards, bodies and packed extractors in one tree so each placeholder
	declaration and its reads use the same variable ID. */
private function prepare(node:TypedExpr, patterns:Map<String, TypedGuardedPatternPlan>):TypedExpr {
	// The wire looks up an enum owner by its nominal result. The constructor
	// field itself retains its full function signature.
	if (node.getTag() == EnumValue && node.getType().isFunction())
		return node.withType(node.getType().getFunctionReturn());
	final children = node.getExpressions();
	if (children.length == 0)
		return node;
	var changed = false;
	final prepared = [
		for (child in children) {
			final next = prepare(child, patterns);
			if (next != child) changed = true;
			next;
		}
	];
	final mapped = changed ? node.withExpressions(prepared) : node;
	if (mapped.getTag() != SwitchExpr)
		return mapped;
	final cases = mapped.getPatterns();
	final bindings = mapped.getLocalBindings();
	final guards = mapped.getSwitchGuards();
	final extractors = mapped.getSwitchExtractors();
	final facts = mapped.getSwitchPatterns();
	final selections = facts?.getSelections() ?? [];
	final subject = mapped.getExpressions()[0];
	// An unchecked input has no reliable enum identity. Never match it by tag alone.
	var input = subject;
	while (input.getTag().match(Parenthesized | Metadata | PrivateAccess | CheckType))
		input = input.getExpressions()[0];
	if (input.getTag() == Untyped || selections.contains(null)) {
		final source = input.getTag() == Untyped ? input.getExpressions()[0] : input;
		throw "Ambiguous macro switch subject " + source.getTexts().join(".");
	}
	final branches = mapped.getSwitchBranches();
	final rows = [];
	var cursor = 0;
	for (i => pattern in cases) {
		final body = branches[i];
		final pos = body.getPosition();
		final parts = [];
		for (_ in 0...TySwitchPatternBindings.occurrenceCount(pattern)) {
			final binding = bindings[cursor++] ?? throw "Missing typed macro pattern binding";
			parts.push(TypedExpr.localRead(binding.getSourceName(), binding.getType(), pos, binding));
		}
		if (pattern.match(PGuard(_, _)))
			parts.push(guards[i]);
		parts.push(body);
		rows.push(TypedExpr.block(parts, body.getType(), pos));
	}
	if (cursor != bindings.length)
		throw "Unexpected typed macro pattern bindings";
	final projected = [
		for (pattern in (facts == null ? cases : facts.projectPayloads(cases)))
			TypedSwitchGuards.pattern(pattern)
	];
	final plan = TypedGuardedPatternPlan.fromSelected(projected, selections, !mapped.getType().isNoNormalCompletion(),
		mapped.getSwitchHasExhaustiveCoverage(), [for (body in branches) !body.getType().isNoNormalCompletion()], extractors);
	var count = 0;
	for (_ in patterns.keys())
		count++;
	final key = ":switch" + count;
	patterns.set(key, plan);
	final payload = TypedExpr.block(rows.concat(extractors), mapped.getType(), mapped.getPosition());
	return TypedExpr.switchExpr(subject, [PBind(key)], [payload], mapped.getType(), mapped.getPosition());
}
