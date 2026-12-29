import TyTypeDeclaration.TyTypeResolutionContext;

/** The enclosing function and the written operand survive separately from the selected method. */
typedef Site = {
	final source:HxExpr;
	final environment:TyFunctionEnv;
	final fallback:HxPos;
};

/**
	Only an optional final haxe.PosInfos can follow the conversion operand.
	Resolve before typedef expansion so a structurally identical record cannot opt in.
	Multi-type factories and macros have their own calling conventions.
**/
function check(index:TyperIndex, declaration:TyDeclarationInfo, conversion:Bool, context:TyTypeResolutionContext):Bool {
	final signature = declaration.getSignature();
	final input = TyAbstractMethodConversion.hasConversion(declaration.getMetadata(), "from");
	final count = signature.getArgs().length;
	final operands = signature.getIsStatic() ? 1 : 0;
	if (count == operands)
		return false;
	final last = count - 1;
	if (last >= 0 && (!conversion || last == operands) && signature.getArgOptional()[last] && !signature.getArgRest()[last]) {
		final arg = HxFunctionDecl.getArgs(declaration.getSourceDeclaration())[last];
		final hint = HxFunctionArg.getTypeHint(arg);
		final parameter = signature.getArgs()[last].unwrapNull();
		if (hint != null && hint.length > 0 && parameter.isAnonymous()) {
			if (index.getTypeDeclaration("haxe.PosInfos") == null && StringTools.trim(hint) == "haxe.PosInfos")
				return true;
			final syntax = HxTypedefParser.parseTypeHint(hint);
			var type = index.resolveParsedMacroType(syntax, context, declaration.getIdentity().getCanonicalKey()).getType().unwrapNull();
			final seen = new Array<TyAliasDefinition>();
			while (true) {
				final alias = type.getAliasDefinition();
				if (alias == null || seen.indexOf(alias) >= 0)
					break;
				seen.push(alias);
				if (alias.getCanonicalName() == "haxe.PosInfos")
					return true;
				type = alias.instantiate(type.getTypeArguments()).unwrapNull();
			}
		}
	}
	if (!conversion)
		return false;
	throw new TyperError(context.filePath, context.position,
		input ? "@:from requires one operand" : signature.getIsStatic() ? "static @:to requires one operand" : "@:to takes no operands");
}

private final fields = ["fileName", "className", "methodName", "lineNumber"];

/** Root-only typing can lack the standard typedef. The generated literal still has four concrete fields. */
function literalType():TyType {
	final text = TyType.fromHintText("String");
	return TyType.anonymous(fields, [text, text, text, TyType.fromHintText("Int")]);
}

/** Build a real typed argument before binding and inlining, never a second copy of the operand. */
function argument(context:TyperContext, site:Site):TypedExpr {
	final offset = HxParser.exprRangeMin(site.source, -1);
	final line = offset < 0 ? site.fallback.getLine() : context.sourceLine(offset);
	final pkg = context.getPackagePath();
	final owner = context.currentClass();
	final name = owner == null ? context.getClassFullName() : (pkg.length == 0 ? "" : pkg + ".") + owner.getShortName();
	final values = [
		for (text in [
			haxe.io.Path.withoutDirectory(context.getFilePath()),
			name,
			site.environment.getName()
		])
			TypedExpr.stringLiteral(text, TyType.fromHintText("String"), site.fallback)
	];
	values.push(TypedExpr.intLiteral(line, TyType.fromHintText("Int"), site.fallback));
	return TypedExpr.anonymous(fields, values, literalType(), site.fallback);
}
