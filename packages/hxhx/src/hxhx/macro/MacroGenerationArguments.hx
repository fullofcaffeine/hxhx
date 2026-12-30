package hxhx.macro;

/** Fill omitted optional arguments on the cross target, synthesizing positions only at the actual call site. */
function constructor(node:TypedExpr, args:Array<TypedExpr>, caller:TyDeclarationInfo, file:String, fallback:Null<HxPos>):Array<TypedExpr> {
	final filled = args.copy();
	final application = node.getConstructorApplication();
	if (application == null || application.getDeclaration() == null)
		return filled;
	final declaration = application.getDeclaration();
	final params = application.getCallableSignature().getParameters();
	final source = HxFunctionDecl.getArgs(declaration.getSourceDeclaration());
	if (source.length == 0 || filled.length >= source.length)
		return filled;
	final last = HxFunctionArg.getTypeHint(source[source.length - 1]);
	if (last != "haxe.PosInfos" && last != "PosInfos")
		return filled;
	final pos = node.getPosition() ?? fallback;
	for (i in filled.length...params.length) {
		final parameter = params[i];
		if (!parameter.isOptional || parameter.isRest)
			break;
		final type = TyFunctionParameter.macroType(parameter);
		final hint = HxFunctionArg.getTypeHint(source[i]);
		if ((hint == "haxe.PosInfos" || hint == "PosInfos") && pos != null) {
			// A nested call can start below the statement supplying its diagnostic
			// coordinates. Synthetic modules may have no readable source file.
			var line = pos.getLine();
			final range = pos.getSourceRange();
			if (range != null && !range.isUnknown()) {
				final table = HxLineTable.tryForFile(range.getFile());
				if (table != null)
					line = table.line(range.getMin());
			}
			final names = ["fileName", "lineNumber", "className", "methodName"];
			final text = TyType.fromHintText("String");
			final integer = TyType.fromHintText("Int");
			final fields = [
				TypedExpr.stringLiteral(file, text, pos),
				TypedExpr.intLiteral(line, integer, pos),
				TypedExpr.stringLiteral(caller.getOwner().getCanonicalName(), text, pos),
				TypedExpr.stringLiteral(caller.getSignature().getName(), text, pos)
			];
			filled.push(TypedExpr.anonymous(names, fields, TyType.anonymous(names, [text, integer, text, text]), pos));
		} else
			filled.push(TypedExpr.nullValue(type, pos));
	}
	return filled;
}

/** A default initializes the body parameter. Optionality remains on the call signature. */
function signature(declaration:TyDeclarationInfo, result:TyType):TyType {
	final sig = declaration.getSignature();
	final params = [
		for (i in 0...sig.getArgs().length)
			TyCallableSignature.argumentParameter(sig, i)
	];
	final source = HxFunctionDecl.getArgs(declaration.getSourceDeclaration());
	for (i in 0...params.length) {
		final arg = params[i];
		if (source[i] != null && HxFunctionArg.getDefaultValue(source[i]) != NoDefault)
			params[i] = {
				name: arg.name,
				type: TyFunctionParameter.declarationBodyType(arg.type, source[i]),
				isOptional: true,
				isRest: arg.isRest,
				metadata: arg.metadata,
				preserveOptionalType: true
			};
	}
	return TyType.functionSignature(params, result);
}
