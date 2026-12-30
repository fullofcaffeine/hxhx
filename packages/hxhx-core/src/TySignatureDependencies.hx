import HxTypeSyntax.HxTypeSyntaxParameter;

/** Preserve declaration discovery order while suppressing repeated type paths. */
private class SignatureDependencyPaths {
	final seen = new haxe.ds.StringMap<Bool>();
	final ordered = new Array<String>();

	public function new() {}

	public function add(path:String):Void {
		if (!seen.exists(path)) {
			seen.set(path, true);
			ordered.push(path);
		}
	}

	public function values():Array<String>
		return ordered.copy();
}

/** Collect declaration dependencies before any method signature is published. */
function declared(module:HxModuleDecl, filePath:String = "", typesMacroBodies:Bool = false):Array<String> {
	final paths = new SignatureDependencyPaths();
	function add(path:String, bound:Array<String>):Void {
		if (path.length > 0 && bound.indexOf(path) < 0)
			paths.add(path);
	}
	function visitType(type:Null<TyType>, bound:Array<String>):Void {
		if (type == null)
			return;
		if (type.isUnresolvedStructuralHint()) {
			final syntax = try HxTypedefParser.parseTypeHint(type.getUnresolvedPath()) catch (_:HxParseError) null;
			// Resolution reports malformed annotations at the declaration's source position.
			if (syntax != null)
				visitSyntax(syntax, bound, paths);
			return;
		}
		if (type.isUnresolved())
			add(type.getUnresolvedPath(), bound);
		visitType(type.getNullableInner(), bound);
		for (argument in type.getTypeArguments())
			visitType(argument, bound);
		for (argument in type.getFunctionArguments())
			visitType(argument, bound);
		visitType(type.getFunctionReturn(), bound);
		for (field in type.getAnonymousFieldTypes())
			visitType(field, bound);
	}
	function hint(text:String, bound:Array<String>):Void
		visitType(TyType.fromHintText(text), bound);
	for (declaration in HxModuleDecl.getClasses(module)) {
		final parameters = new Array<String>();
		for (entry in HxClassDecl.getMetadata(declaration))
			if (StringTools.startsWith(entry, "__hxhx_type_params="))
				for (name in entry.substr("__hxhx_type_params=".length).split(","))
					parameters.push(StringTools.trim(name));
		// Class bounds are resolved during indexing, before any use can load their providers.
		visitParameters(HxClassDecl.getTypeParameters(declaration), parameters, paths);
		hint(HxClassDecl.getExtendsPath(declaration), parameters);
		for (path in HxClassDecl.getImplementsPaths(declaration).concat(HxClassDecl.getInterfaceExtendsPaths(declaration)))
			hint(path, parameters);
		for (entry in HxClassDecl.getMetadata(declaration))
			for (prefix in ["__hxhx_abstract_underlying=", "__hxhx_abstract_from=", "__hxhx_abstract_to="])
				if (StringTools.startsWith(entry, prefix))
					hint(entry.substr(prefix.length), parameters);
		for (field in HxClassDecl.getFields(declaration))
			hint(HxFieldDecl.getTypeHint(field), parameters);
		for (entry in HxOverloadDeclarations.forClass(declaration, filePath)) {
			final method = entry.declaration;
			final metadata = HxFunctionDecl.getMetadata(method);
			final bound = parameters.concat(HxFunctionTypeParamMetadata.typeParamNames(metadata));
			for (constraint in HxFunctionTypeParamMetadata.constraints(metadata))
				for (part in HxFunctionTypeParamMetadata.constraintHints(constraint))
					hint(part, bound);
			final isMacroMethod = typesMacroBodies && metadata.indexOf("macro") >= 0;
			for (argument in HxFunctionDecl.getArgs(method)) {
				final argHint = HxFunctionArg.getTypeHint(argument);
				final hasDefault = switch (HxFunctionArg.getDefaultValue(argument)) {
					case Default(_): true;
					case NoDefault: false;
				};
				final trimmed = argHint == null ? "" : StringTools.trim(argHint);
				if (isMacroMethod
					&& trimmed.length == 0
					&& !HxFunctionArg.getIsOptional(argument)
					&& !hasDefault
					&& !HxFunctionArg.getIsRest(argument))
					hint("haxe.macro.Expr", bound);
				else if (isMacroMethod)
					// Load the syntax type the macro signature actually uses, even
					// when a bare ExprOf has no import in the source module.
					hint(TyperIndex.rewriteMacroContextExprOfHint(argHint), bound);
				else
					hint(argHint, bound);
			}
			final result = HxFunctionDecl.getReturnTypeHint(method);
			hint(isMacroMethod ? TyperIndex.rewriteMacroContextExprOfHint(result) : result, bound);
		}
	}
	for (alias in HxModuleDecl.getTypedefs(module)) {
		final bound = [for (parameter in alias.getParameters()) parameter.name];
		visitParameters(alias.getParameters(), bound, paths);
		visitSyntax(alias.getTarget(), bound, paths);
	}
	return paths.values();
}

/** Constraints use parameter scope. Defaults use module scope, including same-name declarations. */
private function visitParameters(parameters:Array<HxTypeSyntaxParameter>, bound:Array<String>, paths:SignatureDependencyPaths):Void {
	for (parameter in parameters) {
		for (constraint in parameter.constraints)
			visitSyntax(constraint, bound, paths);
		if (parameter.defaultType != null)
			visitSyntax(parameter.defaultType, [], paths);
	}
}

/** Walk parser-owned typedef structure without interpreting it as an object literal. */
private function visitSyntax(type:HxTypeSyntax, bound:Array<String>, paths:SignatureDependencyPaths):Void {
	switch (type.getKind()) {
		case TypePath(segments, arguments):
			final path = segments.join(".");
			if (bound.indexOf(path) < 0 && TyType.fromHintText(path).isUnresolved())
				paths.add(path);
			for (argument in arguments)
				visitSyntax(argument, bound, paths);
		case GroupedType(inner):
			visitSyntax(inner, bound, paths);
		case OptionalType(inner):
			visitSyntax(inner, bound, paths);
		case NamedType(_, inner):
			visitSyntax(inner, bound, paths);
		case IntersectionType(members):
			for (member in members)
				visitSyntax(member, bound, paths);
		case ArrowType(argument, result):
			visitSyntax(argument, bound, paths);
			visitSyntax(result, bound, paths);
		case FunctionType(arguments, result):
			for (argument in arguments)
				visitSyntax(argument.type, bound, paths);
			visitSyntax(result, bound, paths);
		case AnonymousType(fields, extensions):
			for (extension in extensions)
				visitSyntax(extension, bound, paths);
			for (field in fields)
				switch (field.kind) {
					case Variable(type, _, _, _): visitSyntax(type, bound, paths);
					case Method(parameters, arguments, result):
						final methodBound = bound.concat([for (parameter in parameters) parameter.name]);
						visitParameters(parameters, methodBound, paths);
						for (argument in arguments)
							visitSyntax(argument.type, methodBound, paths);
						visitSyntax(result, methodBound, paths);
				}
		case ConstExprType(_):
	}
}
