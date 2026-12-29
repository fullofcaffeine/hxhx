import TyTypeDeclaration.TyTypeResolutionContext;

/** Duplicate structural members are compared after their referenced graph is sealed. */
private typedef DeferredAliasFieldComparison = {
	final previous:TyAnonymousField;
	final current:TyAnonymousField;
	final filePath:String;
};

/**
	Build one finite alias graph, then publish a transparent type view.
	Named uses allocate references. Bodies and defaults resolve once in their
	defining scopes, without recursively expanding arguments. Structural bases
	demand a body during construction; ordinary recursive fields do not.
	Each public resolver call owns a fresh instance, so a failed or incomplete
	graph cannot contaminate a later type use or compiler request.
 */
class TyTypeUseResolution {
	final catalog:TyTypeDeclarationCatalog;
	final preserveAliases:Bool;
	final requireNominalArgs:Bool;
	final genericBuildExpander:Null<(TyNominalTypeId, Array<TyType>, TyTypeResolutionContext) -> Null<TyType>>;
	final declarations = new Array<TyTypeDeclaration>();
	final definitions = new haxe.ds.StringMap<TyAliasDefinition>();
	final pending = new Array<TyAliasDefinition>();
	final constructing = new Array<TyAliasDefinition>();
	final comparisons = new Array<DeferredAliasFieldComparison>();
	final constrainedAliases = new Array<TyResolvedTypeUse.TyConstrainedAliasApplication>();

	public function new(catalog:TyTypeDeclarationCatalog, preserveAliases:Bool = false, requireNominalArgs:Bool = false,
			?genericBuildExpander:(TyNominalTypeId, Array<TyType>, TyTypeResolutionContext) -> Null<TyType>) {
		this.catalog = catalog;
		this.preserveAliases = preserveAliases;
		this.requireNominalArgs = requireNominalArgs;
		this.genericBuildExpander = genericBuildExpander;
	}

	public function resolve(type:TyType, context:TyTypeResolutionContext):TyResolvedTypeUse {
		final normalized = normalize(type, context);
		final finished = finish(normalized);
		return new TyResolvedTypeUse(finished, declarations, context.position, materializedConstrainedAliases());
	}

	/** Resolve an already parsed bound without reconstructing type-hint text. */
	public function resolveParsed(syntax:HxTypeSyntax, context:TyTypeResolutionContext, scopeIdentity:String):TyResolvedTypeUse {
		final finished = finish(resolveSyntax(syntax, context, scopeIdentity));
		return new TyResolvedTypeUse(finished, declarations, syntax.getPos(), materializedConstrainedAliases());
	}

	/**
		Build and seal one typedef declaration applied to its own type parameters without unfolding
		the top-level `TType` alias (used by macro `Context.getType` so typedef identity survives).
	**/
	public function resolveAliasDeclaration(declaration:TyTypeDeclaration):TyType {
		return switch (declaration.getKind()) {
			case Nominal(_):
				throw "alias resolution requires an alias declaration: " + declaration.getCanonicalName();
			case Alias(_):
				remember(declaration);
				final parameters = declaration.getParameterIds();
				final applied = TyType.aliasApplication(definitionFor(declaration), [for (parameter in parameters) TyType.typeParameter(parameter)]);
				finish(applied);
		};
	}

	/**
		Check an unused alias with its parameters still open, rather than applying
		it with zero arguments. Defaults resolve outside that parameter scope, as
		Haxe 4.3.7 requires, and are checked even when no use omits an argument.
	 */
	public function validateDeclaration(declaration:TyTypeDeclaration):Void {
		switch (declaration.getKind()) {
			case Nominal(_):
			case Alias(source):
				final context = declaration.getContext();
				final parameterIds = declaration.getParameterIds();
				final sourceParameters = source.getParameters();
				final boundContext:TyTypeResolutionContext = {
					packagePath: context.packagePath,
					modulePath: context.modulePath,
					directives: context.directives,
					filePath: context.filePath,
					position: context.position,
					parameters: parameterIds
				};
				for (ordinal in 0...sourceParameters.length) {
					for (bound in HxTypeSyntax.constraintMembers(sourceParameters[ordinal].constraints))
						resolveSyntax(bound, boundContext, declaration.getCanonicalName() + "/constraint:" + ordinal);
				}
				resolve(TyType.unresolved(declaration.getCanonicalName(), [for (parameter in parameterIds) TyType.typeParameter(parameter)]), context);
		}
	}

	/** Allocate default slots too, so unused defaults still receive name and scope checks. */
	function definitionFor(declaration:TyTypeDeclaration, ?defaultIndex:Int = -1):TyAliasDefinition {
		final key = declaration.getCanonicalName() + (defaultIndex < 0 ? "" : "/default:" + defaultIndex);
		final existing = definitions.get(key);
		if (existing != null)
			return existing;
		final definition = new TyAliasDefinition(declaration, defaultIndex);
		definitions.set(key, definition);
		pending.push(definition);
		if (defaultIndex < 0)
			switch (declaration.getKind()) {
				case Alias(source):
					final parameters = source.getParameters();
					for (index in 0...parameters.length)
						if (parameters[index].defaultType != null)
							definitionFor(declaration, index);
				case Nominal(_):
			}
		return definition;
	}

	/** Structural base lookup can demand a body before the remaining queue is drained. */
	function buildDefinition(definition:TyAliasDefinition):TyType {
		final existing = definition.getBoundBody();
		if (existing != null)
			return existing;
		final declaration = definition.getDeclaration();
		final context = declaration.getContext();
		final source = definition.getSourceSyntax();
		if (constructing.indexOf(definition) >= 0)
			throw new TyperError(context.filePath, source.getPos(),
				"Recursive typedef is not allowed in a structural extension: " + definition.getCanonicalName());
		constructing.push(definition);
		final bound:TyTypeResolutionContext = {
			packagePath: context.packagePath,
			modulePath: context.modulePath,
			directives: context.directives,
			filePath: context.filePath,
			position: source.getPos(),
			parameters: definition.getParameterIds()
		};
		final body = resolveSyntax(source, bound, definition.getCanonicalName());
		definition.bind(body);
		constructing.pop();
		return body;
	}

	/** Seal before comparison or publication; validate every demanded definition's result path. */
	function finish(type:TyType):TyType {
		var index = 0;
		while (index < pending.length)
			buildDefinition(pending[index++]);
		TyAliasDefinition.seal(pending);
		for (definition in pending)
			TyAliasExpansion.reveal(TyType.aliasApplication(definition, definition.getParameterIds().map(TyType.typeParameter)));
		for (comparison in comparisons) {
			final previous = TyAnonymousField.withType(comparison.previous, materialize(comparison.previous.type, []));
			final current = TyAnonymousField.withType(comparison.current, materialize(comparison.current.type, []));
			if (TyAnonymousField.semanticKey(previous) != TyAnonymousField.semanticKey(current))
				throw new TyperError(comparison.filePath, current.position, "Cannot redefine field " + current.name + " with different type");
		}
		return preserveAliases ? type : materialize(type, []);
	}

	function materializedConstrainedAliases():Array<TyResolvedTypeUse.TyConstrainedAliasApplication> {
		if (constrainedAliases.length == 0)
			return [];
		return [
			for (entry in constrainedAliases)
				{
					declaration: entry.declaration,
					arguments: [for (arg in entry.arguments) materialize(arg, [])],
					position: entry.position
				}
		];
	}

	/** Expand ordinary aliases transparently, retaining exact references only at recursive edges. */
	function materialize(type:TyType, path:Array<TyAliasDefinition>):TyType {
		final definition = type.getAliasDefinition();
		if (definition != null) {
			if (path.indexOf(definition) >= 0)
				return TyType.aliasApplication(definition, [for (argument in type.getTypeArguments()) materialize(argument, path)]);
			return materialize(TyAliasExpansion.reveal(type), path.concat([definition]));
		}
		if (type.isNullable())
			return TyType.nullable(materialize(type.unwrapNull(), path));
		if (type.isFunction())
			return type.withFunctionTypes([for (argument in type.getFunctionArguments()) materialize(argument, path)],
				materialize(type.getFunctionReturn(), path));
		if (type.isAnonymous())
			return type.withAnonymousTypes([for (field in type.getAnonymousFieldTypes()) materialize(field, path)]);
		final arguments = type.getTypeArguments();
		if (arguments.length == 0)
			return type;
		final actual = [for (argument in arguments) materialize(argument, path)];
		if (type.isAbstractMeta())
			return TyType.abstractMeta(actual[0]);
		if (type.getNominalIdentity() != null)
			return TyType.nominal(type.getNominalIdentity(), actual);
		if (type.isUnresolved())
			return TyType.unresolved(type.getUnresolvedPath(), actual);
		throw "alias resolution cannot rebuild " + type.getSemanticKey();
	}

	function remember(declaration:TyTypeDeclaration):Void {
		for (existing in declarations)
			if (existing.getCanonicalName() == declaration.getCanonicalName())
				return;
		declarations.push(declaration);
	}

	function normalize(type:TyType, context:TyTypeResolutionContext):TyType {
		if (type.isNullable())
			return TyType.nullable(normalize(type.getNullableInner(), context));
		if (type.isFunction())
			return type.withFunctionTypes([
				for (arg in type.getFunctionArguments())
					normalize(arg, context)
			], normalize(type.getFunctionReturn(), context));
		if (type.isAnonymous())
			return type.withAnonymousTypes([
				for (field in type.getAnonymousFieldTypes())
					normalize(field, context)
			]);
		if (!type.isUnresolved())
			return type;
		if (type.getTypeArguments().length == 0
			&& (StringTools.startsWith(StringTools.trim(type.getUnresolvedPath()), "{") || type.getUnresolvedPath().indexOf("&") >= 0))
			return resolveStructuralHint(type.getUnresolvedPath(), context);
		final args = [
			for (arg in type.getTypeArguments())
				normalize(arg, context)
		];
		return resolvePath(type.getUnresolvedPath(), args, context, false, type.getDisplay());
	}

	/**
		Resolve a structural annotation that `TyType.fromHintText` could not read.

		The short form `{name:Type}` already becomes an anonymous type. The
		declaration form, such as `{ function value():Int; var count:Int; }`,
		reaches this point as unresolved hint text. Read that text with the same
		type grammar as typedef declarations and resolve the parsed fields here,
		so an inline annotation and an equivalent named typedef get the same
		field contracts, including method fields.
	 */
	function resolveStructuralHint(text:String, context:TyTypeResolutionContext):TyType {
		final syntax = try HxTypedefParser.parseTypeHint(text) catch (error:Dynamic) throw new TyperError(context.filePath, context.position,
			"Invalid structural type annotation " + text + ": " + Std.string(error));
		// Positions inside the re-read text are relative to the annotation, not the
		// source file, so report every rejection at the annotation's declaration.
		return try resolveSyntax(syntax, context,
			"inline-structure:" + context.modulePath + ":" + text) catch (error:TyperError) throw new TyperError(context.filePath, context.position,
			error.message);
	}

	/** Normalize only core declarations with the right arity. Platform types
		such as Single and parameterized Dynamic retain their nominal identity. */
	static function standardType(name:String, args:Array<TyType>, display:Null<String>):Null<TyType> {
		return switch name {
			case "StdTypes.Null" if (args.length == 1): TyType.nullable(args[0], display);
			case "StdTypes.Int" | "StdTypes.Float" | "StdTypes.Bool" | "StdTypes.Void" | "StdTypes.Dynamic" if (args.length == 0):
				TyType.fromHintText(name.substr("StdTypes.".length));
			default: null;
		};
	}

	function resolvePath(path:String, args:Array<TyType>, context:TyTypeResolutionContext, required:Bool, ?display:String):TyType {
		if (args.length == 0)
			for (offset in 0...context.parameters.length) {
				final parameter = context.parameters[context.parameters.length - 1 - offset];
				if (parameter.getName() == path)
					return TyType.typeParameter(parameter);
			}
		var declaration = catalog.resolve(path, context);
		if (declaration == null && path.indexOf(".") >= 0) {
			final segments = path.split(".");
			if (segments.length >= 2 && segments[segments.length - 1] == segments[segments.length - 2])
				declaration = catalog.resolve(segments.slice(0, segments.length - 1).join("."), context);
		}
		if (declaration == null) {
			// Root-only indexes may lack StdTypes. Imports and local declarations
			// must have had their chance to shadow the written module first.
			final standard = standardType(TyTypeDeclarationCatalog.rootQualifiedPath(path) ?? path, args, display);
			if (standard != null)
				return standard;
			if (required)
				throw new TyperError(context.filePath, context.position, "Type not found : " + path);
			return TyType.unresolved(path, args, display);
		}
		remember(declaration);
		return switch (declaration.getKind()) {
			case Nominal(identity):
				// An explicit application must match the declared parameters, as in Haxe
				// 4.3.7. A use with no arguments is left alone: `new Box()` infers them.
				// Upstream words the `Dynamic<A,B>` case differently, both in type hints
				// and in `implements Dynamic<A,B>`, so keep its message.
				final arity = declaration.getNominalArity();
				if (arity != null && !arity.unbounded && args.length > arity.total) {
					final message = declaration.getCanonicalName() == "StdTypes.Dynamic" ? "Too many parameters for Dynamic" : "Too many type parameters for "
						+ declaration.getShortName();
					throw new TyperError(context.filePath, context.position, message);
				}
				if (arity != null && (requireNominalArgs || args.length > 0) && args.length < arity.required)
					throw new TyperError(context.filePath, context.position, "Not enough type parameters for " + declaration.getShortName());
				final canonical = identity.getCanonicalName();
				if (canonical == "String" && args.length == 0)
					return TyType.fromHintText("String");
				final standard = standardType(canonical, args, display);
				if (standard != null)
					return standard;
				if (genericBuildExpander != null) {
					final expanded = genericBuildExpander(identity, args, context);
					if (expanded != null)
						return expanded;
				}
				TyType.nominal(identity, args, display);
			case Alias(source):
				final defining = declaration.getContext();
				final key = declaration.getCanonicalName();
				final parameters = source.getParameters();
				if (args.length > parameters.length)
					throw new TyperError(context.filePath, context.position, "Too many type parameters for " + declaration.getShortName());
				final applied = args.copy();
				for (index in args.length...parameters.length) {
					final defaultType = parameters[index].defaultType;
					if (defaultType == null)
						throw new TyperError(context.filePath, context.position, "Not enough type parameters for " + declaration.getShortName());
					applied.push(TyType.aliasApplication(definitionFor(declaration, index), []));
				}
				var hasConstraints = false;
				for (parameter in parameters)
					if (parameter.constraints.length != 0) {
						hasConstraints = true;
						break;
					}
				if (hasConstraints)
					constrainedAliases.push({declaration: declaration, arguments: applied.copy(), position: context.position});
				TyType.aliasApplication(definitionFor(declaration), applied);
		};
	}

	/** Interpret parsed target nodes directly; type-hint strings are never reconstructed. */
	function resolveSyntax(syntax:HxTypeSyntax, context:TyTypeResolutionContext, scope:String):TyType {
		final positioned:TyTypeResolutionContext = {
			packagePath: context.packagePath,
			modulePath: context.modulePath,
			directives: context.directives,
			filePath: context.filePath,
			position: syntax.getPos(),
			parameters: context.parameters
		};
		return switch (syntax.getKind()) {
			case GroupedType(inner): resolveSyntax(inner, positioned, scope);
			case OptionalType(_):
				throw new TyperError(positioned.filePath, positioned.position, "Optional type not allowed here");
			case NamedType(_, _):
				throw new TyperError(positioned.filePath, positioned.position, "Unexpected named type");
			case IntersectionType(members):
				// Structural intersections share extension rules: preserve every field
				// contract and reject conflicting or non-structural bases.
				resolveStructure([], members, positioned, scope);
			case TypePath(segments, arguments):
				final path = segments.join(".");
				final args = [
					for (index in 0...arguments.length)
						resolveSyntax(arguments[index], positioned, scope + "/type-arg:" + index)
				];
				if (path == "Null" && args.length == 1) {
					TyType.nullable(args[0]);
				} else if (args.length == 0
					&& (path == "Int" || path == "Float" || path == "Bool" || path == "String" || path == "Void" || path == "Dynamic")) {
					TyType.fromHintText(path);
				} else {
					resolvePath(path, args, positioned, true);
				}
			case FunctionType(arguments, result):
				TyType.functionSignature([
					for (index in 0...arguments.length)
						{
							name: arguments[index].name,
							type: resolveSyntax(arguments[index].type, positioned, scope + "/arg:" + index),
							isOptional: arguments[index].isOptional,
							preserveOptionalType: true,
							isRest: arguments[index].isRest,
							metadata: arguments[index].metadata
						}
				], resolveSyntax(result, positioned, scope + "/result"));
			case ArrowType(_, _):
				resolveArrow(syntax, positioned, scope);
			case AnonymousType(fields, extensions):
				resolveStructure(fields, extensions, positioned, scope);
			case ConstExprType(rawLiteral):
				TyType.constExpr(rawLiteral);
		};
	}

	/** Flatten only ungrouped legacy arrows; parentheses preserve a returned function. */
	function resolveArrow(syntax:HxTypeSyntax, context:TyTypeResolutionContext, scope:String):TyType {
		final parameters = new Array<TyFunctionParameter>();
		var hasStructured = false;
		var current = syntax;
		while (true) {
			switch (current.getKind()) {
				case ArrowType(argument, result):
					switch (argument.getKind()) {
						case OptionalType(inner):
							hasStructured = true;
							parameters.push({
								name: null,
								type: resolveSyntax(inner, context, scope + "/arg:" + parameters.length),
								isOptional: true,
								preserveOptionalType: true,
								isRest: false,
								metadata: []
							});
						case _:
							parameters.push({
								name: null,
								type: resolveSyntax(argument, context, scope + "/arg:" + parameters.length),
								isOptional: false,
								preserveOptionalType: true,
								isRest: false,
								metadata: []
							});
					}
					current = result;
				case FunctionType(tailArgs, tailResult):
					hasStructured = true;
					for (argument in tailArgs) {
						parameters.push({
							name: argument.name,
							type: resolveSyntax(argument.type, context, scope + "/arg:" + parameters.length),
							isOptional: argument.isOptional,
							preserveOptionalType: true,
							isRest: argument.isRest,
							metadata: argument.metadata
						});
					}
					return TyType.functionSignature(parameters, resolveSyntax(tailResult, context, scope + "/result"));
				case _:
					if (!hasStructured
						&& parameters.length == 1
						&& TyAliasExpansion.revealForResolution(parameters[0].type, buildDefinition).isVoid())
						parameters.resize(0);
					final returnType = resolveSyntax(current, context, scope + "/result");
					if (!hasStructured)
						return TyType.functionType([for (parameter in parameters) parameter.type], returnType);
					return TyType.functionSignature(parameters, returnType);
			}
		}
	}

	/**
		Merge structural bases and authored fields without object-literal overwrite rules.
		A repeated inherited field must have the same resolved contract. Method binders
		use a declaration-relative syntax path, not a source offset or allocation identity.
	 */
	function resolveStructure(fields:Array<HxTypeSyntax.HxTypeSyntaxField>, extensions:Array<HxTypeSyntax>, context:TyTypeResolutionContext,
			scope:String):TyType {
		final merged = new haxe.ds.StringMap<TyAnonymousField>();
		function add(field:TyAnonymousField):Void {
			final previous = merged.get(field.name);
			if (previous != null)
				comparisons.push({previous: previous, current: field, filePath: context.filePath});
			merged.set(field.name, field);
		}
		final extendedBases = new Array<TyType>();
		for (index in 0...extensions.length) {
			final declared = resolveSyntax(extensions[index], context, scope + "/base:" + index);
			final base = TyAliasExpansion.revealForResolution(declared, buildDefinition);
			if (!base.isAnonymous())
				throw new TyperError(context.filePath, extensions[index].getPos(), "Structural extension requires an anonymous type");
			extendedBases.push(declared);
			for (field in base.getAnonymousFields())
				add(field);
		}
		final authored = new haxe.ds.StringMap<Bool>();
		for (field in fields) {
			if (authored.exists(field.name))
				throw new TyperError(context.filePath, field.pos, "Duplicate field declaration : " + field.name);
			authored.set(field.name, true);
			final fieldScope = scope + "/field:" + field.name;
			final resolved = switch (field.kind) {
				case Variable(type, finalField, get, set):
					{
						type: resolveSyntax(type, context, fieldScope),
						kind: TyAnonymousField.TyAnonymousFieldKind.Variable(finalField, get, set)
					};
				case Method(parameters, arguments, result):
					final ids = new Array<TyTypeParameterId>();
					final names = new haxe.ds.StringMap<Bool>();
					for (parameter in parameters) {
						if (names.exists(parameter.name))
							throw new TyperError(context.filePath, parameter.pos, "Duplicate type parameter name: " + parameter.name);
						names.set(parameter.name, true);
						if (parameter.constraints.length != 0 || parameter.defaultType != null)
							throw new TyperError(context.filePath, parameter.pos, "Constrained or defaulted structural method parameters are not implemented");
						ids.push(new TyTypeParameterId("structural-method:" + fieldScope, ids.length, parameter.name));
					}
					final methodContext:TyTypeResolutionContext = {
						packagePath: context.packagePath,
						modulePath: context.modulePath,
						directives: context.directives,
						filePath: context.filePath,
						position: field.pos,
						parameters: context.parameters.concat(ids)
					};
					final signature = new HxTypeSyntax(FunctionType(arguments, result), field.pos, field.endPos);
					{
						type: resolveSyntax(signature, methodContext, fieldScope),
						kind: TyAnonymousField.TyAnonymousFieldKind.Method(ids)
					};
			};
			add({
				name: field.name,
				type: resolved.type,
				kind: resolved.kind,
				isOptional: field.isOptional,
				visibility: field.visibility,
				metadata: field.metadata,
				position: field.pos
			});
		}
		return TyType.declaredAnonymous([for (field in merged) field], extendedBases);
	}
}
