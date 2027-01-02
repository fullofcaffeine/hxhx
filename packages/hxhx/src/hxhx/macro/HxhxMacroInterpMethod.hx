package hxhx.macro;

import haxe.macro.Expr;
import hxhx.ExprMacroCallRewrite;
import hxhx.ExprMacroDeclarationSelector;
import hxhx.ExprMacroExpander;
import hxhx.ExprMacroLexicalScope;
import hxhx.ExprMacroSourceContext;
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
	final module = context.getIndex().getRegisteredModule(declaration.getModulePath());
	final exporter = new QuotationExport(positions, ResolvedModule.getParsed(module).getSingleQuotedStrings());
	final loader = @:privateAccess types.loader;
	final isMacro = TyMacroCallSignature.isMacro(declaration);
	final executable = isMacro ? source : sharedMethod(source, module, context, loader);
	final field = @:privateAccess MacroBuildFieldsExport.exportFunctionDecl(executable, file, false, exporter);
	final fn = switch field.kind {
		case FFun(value): value;
		default: throw "Expected a macro method";
	};
	final metadata:Array<Metadata> = [];
	for (i => arg in fn.args) {
		// The anonymous wrapper loses the macro modifier. Restore both
		// implicit syntax inputs and ExprOf inputs using the index's rules.
		final written = source.args[i];
		if (isMacro
			&& ((arg.type == null && !written.isRest && @:privateAccess TyperIndex.macroOmittedHintDefaultsToExpr(written.defaultValue))
				|| TyperIndex.rewriteMacroContextExprOfHint(written.typeHint) == "haxe.macro.Expr"))
			arg.type = TPath({pack: ["haxe", "macro"], name: "Expr"});
		metadata.push(arg.meta ?? []);
		arg.meta = null;
	}
	// The wrapper owns the value arguments and defaults only. The method
	// environment supplies its original type parameter identities and the
	// implicit receiver. Nested functions still go through normal validation.
	fn.params = [];
	final syntax = new QuotationImport(positions, exporter.quotes).result({expr: EFunction(FAnonymous, fn), pos: field.pos});
	final built = TyperStage.typeAndBuildMacroMethod(syntax, context, loader, declaration);
	final writer = MacroContextWire.response();
	writer.string("method");
	final host = @:privateAccess types.typedExprExportHost();
	MacroTypedExprExport.write(host, writer, prepare(built.typed, patterns), built.type, field.pos, metadata, false, null, true);
	return writer.toString();
}

/** An ordinary method in a macro module can also be a target-side caller.
	Eval raises macro-in-macro only if that call runs in the macro context.
	Select it before visiting the arguments, which belong to the target.
	Keep shadowed names and unproven receivers on the normal typing path. */
private function sharedMethod(source:HxFunctionDecl, module:ResolvedModule, context:TyperContext, loader:Null<ModuleLoader>):HxFunctionDecl {
	final decl = ResolvedModule.getParsed(module).getDecl();
	final owner = context.currentClass();
	final cls = Lambda.find(HxModuleDecl.getClasses(decl), c -> context.getIndex().getForSourceClass(c) == owner);
	if (cls == null)
		throw "Missing macro source class";
	final origin:ExprMacroSourceContext = {
		filePath: context.getFilePath(),
		modulePath: context.getModulePath(),
		packagePath: context.getPackagePath(),
		directives: context.getDirectives(),
		sourceClass: cls
	};
	final scope = new ExprMacroLexicalScope(source.isStatic, [for (arg in source.args) arg.name], [], null, Method(source, cls, true));
	final rewrite:ExprMacroCallRewriter = (call, _, site) -> {
		final selected = switch site.visibility {
			case Known(_): capture(call, context, site, loader);
			case Unavailable(_): null;
		};
		if (selected == null || selected.getDeclaration().getSourceDeclaration() == null)
			return Recurse(e -> e);
		var range = switch call {
			case ECall(_, _, r): r;
			default: null;
		};
		if (range == null || range.isUnknown())
			range = source.pos.getSourceRange();
		if (range == null || range.isUnknown())
			range = new HxSourceRange(origin.filePath, source.pos.index, source.pos.index);
		// The nested call never returns. Use the unconstrained result of an
		// unannotated macro so chains remain typable without importing names
		// or type parameters from the callee into the caller.
		final failure = HxExpr.EThrow(EString("macro-in-macro", false, range), HxPos.fromSourceRange(range));
		return Consume(ECheckType(failure, TyMacroTargetView.typeHint(null), range));
	};
	var changed = false;
	final body = [
		for (statement in source.body) {
			final next = @:privateAccess ExprMacroExpander.rewriteStmt(statement, rewrite, origin, scope, source.returnTypeHint);
			scope.appendStatement(next);
			if (next != statement) changed = true;
			next;
		}
	];
	if (!changed)
		return source;
	return new HxFunctionDecl(source.name, source.visibility, source.isStatic, source.args, source.returnTypeHint, body, source.returnStringLiteral,
		source.metadata, source.pos, source.endPos, source.bodyText, source.hasBody, source.isModuleLevel, source.bodyBraced);
}

/** Keep the declaring field's expectation through standalone typing so a
	multi-type constructor selects its storage before the VM runs the initializer. */
function initializer(types:MacroTypeServices, wire:hxhxmacrohost.MacroTypeWire, module:ResolvedModule, init:HxExpr, pos:Position,
		expected:Null<TyType>):haxe.macro.Type.TypedExpr {
	final positions = new MacroSyntaxPositions(ResolvedModule.getFilePath(module));
	final exporter = new QuotationExport(positions, ResolvedModule.getParsed(module).getSingleQuotedStrings());
	final expr = exporter.quotation(init, pos);
	if ((expected == null || expected.isUnknown()) && !exporter.quotes.keys().hasNext())
		return hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, expr);
	final syntax = new QuotationImport(positions, exporter.quotes).result(expr);
	final built = TyperStage.typeAndBuildStandaloneExpression(syntax, types.getActiveContext(), @:privateAccess types.loader,
		positions.resolve(pos) ?? HxPos.unknown(), null,
		expected);
	final writer = MacroContextWire.response();
	MacroTypedExprExport.write(@:privateAccess types.typedExprExportHost(), writer, built.typed, built.type, pos);
	return hxhxmacrohost.MacroTypedExprWire.decode(wire, MacroContextWire.value(writer.toString()), pos);
}

/** The exporter and importer exchange the same syntax objects in memory.
	Use object identity so even identical quotes with shared positions stay distinct. */
private class QuotationExport extends MacroSyntaxExport {
	public final quotes = new haxe.ds.ObjectMap<Expr, HxExpr>();

	final strings:Null<haxe.ds.StringMap<String>>;

	public function new(positions:MacroSyntaxPositions, strings:Null<haxe.ds.StringMap<String>>) {
		super(positions);
		this.strings = strings;
	}

	override function convert(expression:HxExpr, inherited:Position):Expr {
		final result = super.convert(expression, inherited);
		switch expression {
			case EMacroExpr(quoted, wrappers):
				final lowering = new AuthoredQuotation(positions, result.pos, strings);
				quotes.set(result, lowering.lower(quoted, wrappers));
			default:
		}
		return result;
	}
}

/** Restore literals as the reifier visits syntax. A splice consumes its payload
	without traversing it, so interpolation there still runs in the method. */
private class AuthoredQuotation extends RuntimeQuotation {
	final strings:Null<haxe.ds.StringMap<String>>;

	public function new(positions:MacroSyntaxPositions, at:Position, strings:Null<haxe.ds.StringMap<String>>) {
		super(positions, at);
		this.strings = strings;
	}

	override function splice(expression:HxExpr, child:HxExpr->Expr):Null<ExprDef> {
		if (strings != null)
			switch expression {
				case EString(_, _, range) | EBinop("+", _, _, range):
					final raw = @:privateAccess MacroSingleQuotedStringRestore.lookup(strings, range);
					if (raw != null)
						return EConst(CString(raw, SingleQuotes));
				default:
			}
		return super.splice(expression, child);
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
	// The core Any promotion preserves the value. Looking up its conversion
	// as an instance method on the erased receiver loses the original object.
	final method = node.getDeclaration();
	if (node.getTag() == Call
		&& method != null
		&& method.getOwner().getCanonicalName() == "Any"
		&& method.getSignature().getName() == "__promote"
		&& children.length == 1
		&& children[0].getTag() == FieldRead)
		return TypedExpr.castValue(prepare(children[0].getExpressions()[0], patterns), "", node.getType(), node.getPosition(), true);
	// In value position the typer gives {} an anonymous type. Export it as
	// a fresh object so two such keys cannot collapse to the empty block's null.
	if (node.getTag() == SourceGroup && children.length == 0 && node.getType().isAnonymous())
		return TypedExpr.anonymous([], [], node.getType(), node.getPosition());
	// TFor binds one variable. Replay the typer's selected pair protocol
	// so key and value are read from the same next() result.
	if (node.getTag() == SourceFor && children.length == 3 && node.getLocalBindings().length == 2) {
		final target = node.getControlTarget();
		return prepare(TypedIteratorProtocol.lowerExpression({
			protocol: children[2],
			body: children[1],
			bindings: node.getLocalBindings(),
			target: target,
			position: node.getPosition(),
			owner: target.getOwnerIdentity()
		}), patterns);
	}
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
	// Map exposes a key iterator on every host, including the OCaml standard library.
	var count = 0;
	for (_ in patterns.keys())
		count++;
	final key = ":switch" + count;
	patterns.set(key, plan);
	final payload = TypedExpr.block(rows.concat(extractors), mapped.getType(), mapped.getPosition());
	return TypedExpr.switchExpr(subject, [PBind(key)], [payload], mapped.getType(), mapped.getPosition());
}
