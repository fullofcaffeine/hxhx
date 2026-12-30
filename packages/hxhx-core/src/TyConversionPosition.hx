import TyTypeDeclaration.TyTypeResolutionContext;

/** The enclosing function and the written operand survive separately from the selected method. */
typedef Site = {
	final source:Null<HxExpr>;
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

private function fieldNames():Array<String>
	return ["fileName", "className", "methodName", "lineNumber"];

/** Root-only typing can lack the standard typedef. The generated literal still has four concrete fields. */
function literalType():TyType {
	final text = TyType.fromHintText("String");
	return TyType.anonymous(fieldNames(), [text, text, text, TyType.fromHintText("Int")]);
}

/** Resolve written operands against one parsed source, including in-memory modules.
	Metadata is transparent. Other wrappers retain their own starting position. */
function resolver(context:TyperContext):(Null<HxExpr>, HxPos) -> HxPos {
	var lines:Null<HxLineTable> = null;
	function position(source:Null<HxExpr>, fallback:HxPos):HxPos {
		final offset = switch source {
			case EPrivateAccess(inner, pos): return position(inner, pos);
			case EParenthesized(_, pos) | ESourceGroup(_, pos) | ESourceIf(_, _, _, pos) | ESourceTry(_, _, pos) | ESourceFor(_, _, _, pos) |
				ESourceFunction(_, _, _, pos):
				if (pos == null || pos.getLine() <= 0)
					return fallback;
				if (pos.getSourceRange() == null)
					return pos;
				pos.getIndex();
			case _: HxParser.exprRangeMin(source, -1);
		};
		if (offset < 0 || context.getIndex() == null)
			return fallback;
		if (lines == null) {
			final module = context.getIndex().getRegisteredModule(context.getModulePath());
			if (module == null)
				return fallback;
			lines = HxLineTable.fromText(ResolvedModule.getParsed(module).getSource());
		}
		return new HxPos(offset, lines.line(offset), lines.column(offset));
	}
	return position;
}

/** Late operator and Map passes still own the caller class, member and written operation position. */
function member(owner:Null<TyNominalInfo>, method:String, position:Null<HxPos>):TypedExpr {
	if (owner == null)
		throw "caller position requires an indexed owner";
	final module = owner.getModulePath();
	final name = module.substr(0, module.lastIndexOf(".") + 1) + owner.getShortName();
	final values = [
		for (text in [module.split(".").join("/") + ".hx", name, method])
			TypedExpr.stringLiteral(text, TyType.fromHintText("String"), position)
	];
	values.push(TypedExpr.intLiteral(position == null ? 1 : position.getLine(), TyType.fromHintText("Int"), position));
	return TypedExpr.anonymous(fieldNames(), values, literalType(), position);
}
