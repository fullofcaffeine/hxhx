package hxhx.macro;

import TyAnonymousField.TyAnonymousFieldKind;
import haxe.macro.Expr;
import hxhx.Stage3BuildMacroPreparationError;
import hxhx.macro.MacroBuildFieldsExport.MacroContextExportError;
import hxhx.macro.MacroDefinitionImport.MacroDefinitionError;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter;

/** Constructor lookup uses both the caller's imports and its lexical type parameters. */
typedef MacroConstructorScope = {
	final context:TyperContext;
	final parameters:Array<TyTypeParameterId>;
}

/**
	`Context.typeof`, `Context.typeExpr`, `Context.resolveType`, `Context.getType`,
	`Context.follow`, `Context.followWithAbstracts`, `Context.unify`, `Context.getLocalType`,
	`Context.getExpectedType`, `TypeTools.toString`, `Context.toComplexType`, and `Ref.get` for
	one macro call, bound to the real typer.

	- `typeof` syncs any pending `Context.defineType`/`defineModule` modules into `index`, imports
	  the expression as parser syntax, and types it at the call's module and class
	  (`TyperStage.typeStandaloneExpression`). A typing failure is an `error` at the expression's
	  position, which the plugin throws as `haxe.macro.Expr.Error`.
	- `typeExpr` syncs any pending defined modules, types and builds the full structural `TypedExpr`
	  tree via `TyperStage.typeAndBuildStandaloneExpression`, and serializes it through
	  `MacroTypedExprExport` (matching `typeof` on root type and error reporting).
	- `resolveType` converts a syntax-level `ComplexType` via `MacroSyntaxImport.typeText` and
	  `HxTypedefParser.parseTypeHint`, lazily loads referenced modules, and resolves in the call
	  site's `TyperContext` while preserving typedef applications (`TType`). Errors return `error`
	  at the supplied position (`haxe.macro.Expr.Error`).
	- `getType` resolves `StdTypes`, module/sub-type paths, and pending defined modules to a
	  `TyType` applied to the declaration's own type parameters. Missing types return a positionless
	  `error` (`"Type not found : " + name`), which the plugin throws as a `String`.
	- `localType` returns the explicit build/call-site local type when supplied, or otherwise the
	  calling class from `TyperContext.currentClass()` instantiated with its declared type parameters.
	- `expectedType` returns the explicit expected type threaded from the call site, or `null` when
	  none is known.
	- `typeString` rebuilds a type as `follow` does and answers upstream's text for it
	  (`MacroTypeText`, upstream's `s_type`).
	- `follow` rebuilds the compiler's type from the plugin's (every ref is a handle) and follows it
	  as upstream's `follow` does (Haxe 4.3.7 `src/core/tFunctions.ml`, lines 493-519): monomorphs,
	  typedefs, and `Null<T>`; with `once`, one typedef step and no `Null`.
	- `followWithAbstracts` additionally unwraps non-`@:coreType` abstracts, selecting `@:multiType`
	  storage (for example `Map<String, V>` -> `haxe.ds.StringMap<V>`) or substituting the declared
	  underlying type; with `once`, stops after one typedef step or one underlying-implementation
	  unwrap and preserves outer `Null<T>`.
	- `unify` imports both types and checks directional Haxe unification via `MacroTypeUnify`.
	- `refGet` answers the record of one handle (`class`, `enum`, `typedef`, `abstract`, `anonymous`,
	  `mono`, `fields`, or method `overloads`). The format is `hxhxmacrohost.MacroTypeWire`'s.

	Facts the plugin receives and their gaps (see `EXPRESSION_MACRO_ARGUMENT_PLAN.md`, "Types in
	project macros"):
	- Shape, `toString`, pack, name, module, privacy, externs, type parameters, superclass,
	  interfaces, enum constructors, structure fields, method `@:overload`/`overload` lists, and the
	  implicit casts of an abstract.
	- A declaration's position is its source range when the parser recorded one; otherwise the
	  file's start. A method's position is where it is declared.
	- Metadata preserves parsed argument expressions (`MacroBuildFieldsExport.parseMetadataEntries`)
	  and reflects request-local `BaseType.meta.add`/`remove` mutations (`MacroTypeMetadataOverlay`).
	  `:overload` is omitted on typed `ClassField`s, matching Haxe 4.3.7. Class fields list
	  variables before methods. An abstract has no operators, array access, or `impl`. Every class record has a
	  constructor slot. Class `init` and overrides are absent. A variable's position is its declaration's.
	- An optional function argument has type `Null<T>`, as upstream gives `?x:T`.
**/
class MacroTypeServices {
	/** Only a lifecycle service can enumerate the sealed program. Header-only imports stay out. */
	var hookModules:Null<Array<TypedModule>>;

	var hookPayload:Null<String>;
	var generation:Null<MacroGenerationExpressions>;
	var pruned:Bool = false;

	/** Bind finalized bodies separately from the possibly narrower set of modules selected for output. */
	public function bindGeneration(modules:Array<TypedModule>):Void {
		pruned = false;
		generation = new MacroGenerationExpressions(modules);
	}

	/** Bind the same DCE decision to emitted members and to constructors without a declared body. */
	public function bindRetainedGeneration(live:TypedFeatureRoots.TypedFeatureRootSet, mode:String = "full", ?sources:TypedFeatureSourceCatalog,
			?classPaths:Array<String>):Void {
		final retention = new TypedEmissionRetention({reachable: live, mode: mode, sources: sources});
		pruned = true;
		generation = new MacroGenerationExpressions(retention.apply(live.program).getTypedModules(), retention, classPaths);
	}

	/** Use the same declaration for full DCE and Context.getMainExpr. */
	public function mainDeclaration(path:String):TyDeclarationInfo {
		final owner = index.moduleFields(path) ?? index.getByFullName(path);
		final signature = owner == null ? null : owner.staticMethod("main");
		final method = signature == null ? null : owner.declarationForSignature(signature);
		if (method == null || signature.getArgs().length != 0)
			throw "Missing static entry " + path + ".main()";
		return method;
	}

	/** Context.getMainExpr exposes a call to the selected static method, including its field and source position. */
	public function mainHandle(path:String):Int {
		final method = mainDeclaration(path);
		final owner = index.getByFullName(method.getOwner().getCanonicalName());
		final signature = method.getSignature();
		if (generation == null)
			throw "Missing generation bodies for " + path;
		generation.method(method);
		final pos = method.getPosition();
		final callee = TypedExpr.staticMethodRead("main", method, functionOf(signature, null), pos, true);
		final call = TypedExpr.call(callee, [], method, signature.getReturnType(), pos);
		return MacroTypeHandles.issue(null, GenerationExpression(call, exportPosition(owner, pos, declarationPosition(owner)), "main:" + path));
	}

	public static function forHooks(modules:Array<TypedModule>, index:TyperIndex, loader:ModuleLoader):MacroTypeServices {
		final context = new TyperContext(index, "<hooks>", "", "", [], "", loader);
		final services = new MacroTypeServices(context, loader, "<hooks>");
		services.hookModules = modules;
		return services;
	}

	/** Update the bound hook module batch (e.g. newly loaded afterTyping batch or full onGenerate set). */
	public function setHookModules(modules:Array<TypedModule>):Void {
		hookModules = modules;
		hookPayload = null;
	}

	/** Serialize declaration references once. Ref.get still resolves live facts on every call. */
	public function hookTypes():String {
		if (hookModules == null)
			throw "hook types requested outside generation";
		if (hookPayload != null)
			return hookPayload;
		final declarations = new Array<TyTypeDeclaration>();
		for (module in hookModules)
			for (declaration in index.getModuleDeclarations(module.getSourceOrigin().sourceModulePath))
				declarations.push(declaration);
		final writer = MacroContextWire.response();
		final implementations = new Array<TyAbstractInfo>();
		if (generation != null)
			for (declaration in declarations) {
				final info = index.getAbstractByFullName(declaration.getCanonicalName());
				if (info != null
					&& ((!info.isCoreType() && !generation.isEmptyProjectAbstract(info)) || info.getDeclarations().length > 0))
					implementations.push(info);
			}
		writer.count(declarations.length + implementations.length);
		for (declaration in declarations)
			switch declaration.getKind() {
				case Nominal(identity):
					final info = index.getByFullName(identity.getCanonicalName());
					if (info == null)
						throw "missing typed declaration " + identity.getCanonicalName();
					// Even Dynamic is a module declaration here, distinct from a Dynamic use.
					writeNominal(writer, info, [for (id in TyNominalApplication.parameterIds(info)) TyType.typeParameter(id)]);
				case Alias(_):
					writeType(writer, index.resolveAliasDeclaration(declaration));
			}
		for (info in implementations) {
			writer.string("TInst");
			writeRef(writer, MacroTypeHandles.issue("abstract-impl:" + info.getFullName(), AbstractImpl(info)), nominalLabel(info) + "_Impl_");
			writer.count(0);
		}
		hookPayload = writer.toString();
		return hookPayload;
	}

	final variables:MacroTypeVariables;
	// Only the exact imported statics token has anonymous presentation. Its
	// semantic key still matches the typedef for ordinary type comparisons.
	final followedStatics = new haxe.ds.ObjectMap<TyType, Int>();
	final baseContext:TyperContext;
	var activeContext:TyperContext;
	final importScopeStack:Array<TyperContext>;
	final loader:Null<ModuleLoader>;
	final index:TyperIndex;
	final callFile:String;
	final explicitLocalType:Null<TyType>;
	final explicitExpectedType:Null<TyType>;
	final metadataOverlay:MacroTypeMetadataOverlay;
	final callSite:Null<TyMacroCallSiteScope>;
	final useScope:Null<TyFunctionEnv>;
	var generationPhase:Bool;
	var cachedCallSiteScope:Null<TyFunctionEnv> = null;
	var callSiteScopeBuilt:Bool = false;
	var cachedCallSiteScopeError:Null<TyperError> = null;

	public function new(context:TyperContext, loader:Null<ModuleLoader>, callFile:String, ?localType:TyType, ?expectedType:TyType,
			?metadataOverlay:MacroTypeMetadataOverlay, ?callSite:TyMacroCallSiteScope, ?useScope:TyFunctionEnv, generationPhase:Bool = false,
			?variables:MacroTypeVariables) {
		this.variables = variables ?? new MacroTypeVariables();
		this.baseContext = context;
		this.activeContext = context;
		this.importScopeStack = [];
		this.loader = loader;
		this.index = context.getIndex();
		this.callFile = callFile;
		this.explicitLocalType = localType;
		this.explicitExpectedType = expectedType;
		this.metadataOverlay = metadataOverlay == null ? new MacroTypeMetadataOverlay() : metadataOverlay;
		this.callSite = callSite;
		this.useScope = useScope;
		this.generationPhase = generationPhase;
	}

	/**
		Lazily build and cache the speculative call-site `TyFunctionEnv` once per macro call.

		Fails closed: if prefix replay throws `TyperError`, the error is cached and rethrown on any
		subsequent `typeof`/`typeExpr` call rather than silently falling back to standalone typing.
	**/
	function resolveCallSiteScope():Null<TyFunctionEnv> {
		if (callSite == null)
			return null;
		if (cachedCallSiteScopeError != null)
			throw cachedCallSiteScopeError;
		if (!callSiteScopeBuilt) {
			try {
				cachedCallSiteScope = TyMacroCallSiteBuilder.buildCallSiteScope(callSite, baseContext, loader);
				callSiteScopeBuilt = true;
			} catch (error:TyperError) {
				cachedCallSiteScopeError = error;
				throw error;
			}
		}
		return cachedCallSiteScope;
	}

	/** Return the active `TyperContext` (including any active `Context.withImports` overlays). */
	public function getActiveContext():TyperContext
		return activeContext;

	/** Update whether exported method bodies reflect post-filter generation (`Context.onGenerate`). */
	public function setGenerationPhase(active:Bool):Void
		generationPhase = active;

	/**
		Push temporary `imports` and `usings` onto the active typing context (`Context.withImports`).

		Appends the parsed `HxModuleDirective` entries onto `activeContext.getDirectives()` so
		nested `Context.withImports` calls inherit outer scopes, resolves them via
		`TyperStage.resolveModuleDirectives`, and saves the previous context on `importScopeStack`.
	**/
	public function pushImports(imports:Array<String>, usings:Array<String>):String {
		final added = new Array<HxModuleDirective>();
		try {
			if (imports != null) {
				for (raw in imports)
					added.push(parseImportDirective(raw));
			}
			if (usings != null) {
				for (raw in usings)
					added.push(parseUsingDirective(raw));
			}
		} catch (error:String) {
			return MacroContextWire.respondError(MacroContextWire.INVALID, error);
		}
		final nextDirectives = activeContext.getDirectives().concat(added);
		final resolved = try {
			syncPendingDefinedModules();
			TyperStage.resolveModuleDirectives(nextDirectives, activeContext.getPackagePath(), activeContext.getModulePath(), index, loader);
		} catch (error:TyperError) {
			final message = TyperStage.extractRawDiagnostic(error.message);
			return MacroContextWire.respondError(MacroContextWire.ERROR, message == null ? error.message : message);
		}
		final nextContext = new TyperContext(index, activeContext.getFilePath(), activeContext.getModulePath(), activeContext.getPackagePath(),
			nextDirectives, activeContext.getClassFullName(), loader, resolved);
		importScopeStack.push(activeContext);
		activeContext = nextContext;
		return MacroContextWire.respondUnit();
	}

	/** Restore the previous typing context saved by `pushImports` (`Context.withImports`). */
	public function popImports():String {
		if (importScopeStack.length == 0)
			return MacroContextWire.respondError(MacroContextWire.INVALID, "context.popImports called without a matching context.pushImports");
		activeContext = importScopeStack.pop();
		return MacroContextWire.respondUnit();
	}

	static function parseImportDirective(raw:String):HxModuleDirective {
		final tokens = splitWhitespaceTokens(raw == null ? "" : StringTools.trim(raw));
		if (tokens.length == 0)
			throw "Context.withImports: import string cannot be empty";
		if (tokens.length == 3 && (tokens[1] == "as" || tokens[1] == "in")) {
			if (!isValidDottedPath(tokens[0]))
				throw "Context.withImports: invalid import path `" + tokens[0] + "`";
			if (!isValidIdentifier(tokens[2]))
				throw "Context.withImports: invalid import alias `" + tokens[2] + "`";
			return HxModuleDirective.aliasImport(tokens[0], tokens[2]);
		}
		if (tokens.length == 1) {
			final path = tokens[0];
			if (StringTools.endsWith(path, ".*")) {
				final prefix = path.substr(0, path.length - 2);
				if (!isValidDottedPath(prefix))
					throw "Context.withImports: invalid wildcard import `" + raw + "`";
				return HxModuleDirective.wildcardImport(prefix);
			}
			if (!isValidDottedPath(path))
				throw "Context.withImports: invalid import path `" + raw + "`";
			return HxModuleDirective.normalImport(path);
		}
		throw "Context.withImports: invalid import directive `" + raw + "`";
	}

	static function parseUsingDirective(raw:String):HxModuleDirective {
		final trimmed = raw == null ? "" : StringTools.trim(raw);
		if (trimmed.length == 0)
			throw "Context.withImports: using string cannot be empty";
		if (!isValidDottedPath(trimmed))
			throw "Context.withImports: invalid using directive `" + raw + "`";
		return HxModuleDirective.usingDirective(trimmed);
	}

	static function isValidDottedPath(path:String):Bool {
		if (path == null || path.length == 0)
			return false;
		final segments = path.split(".");
		if (segments.length == 0)
			return false;
		for (segment in segments)
			if (!isValidIdentifier(segment))
				return false;
		return true;
	}

	static function isValidIdentifier(name:String):Bool {
		if (name == null || name.length == 0)
			return false;
		final first = name.charCodeAt(0);
		final validStart = (first >= "a".code && first <= "z".code) || (first >= "A".code && first <= "Z".code) || first == "_".code;
		if (!validStart)
			return false;
		for (index in 1...name.length) {
			final c = name.charCodeAt(index);
			final valid = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code;
			if (!valid)
				return false;
		}
		return true;
	}

	static function splitWhitespaceTokens(text:String):Array<String> {
		final out = new Array<String>();
		var start = -1;
		for (index in 0...text.length) {
			final code = text.charCodeAt(index);
			final isSpace = code == " ".code || code == "\t".code || code == "\n".code || code == "\r".code;
			if (isSpace) {
				if (start >= 0) {
					out.push(text.substr(start, index - start));
					start = -1;
				}
			} else if (start < 0) {
				start = index;
			}
		}
		if (start >= 0)
			out.push(text.substr(start));
		return out;
	}

	/** Return the request-local metadata overlay owned or shared by this service instance. */
	public function getMetadataOverlay():MacroTypeMetadataOverlay
		return metadataOverlay;

	/**
		Look up nominal type `canonical` in `index`, syncing pending macro-defined modules and
		demand-loading / publishing its declaration through `loader` when it is not yet indexed.
	**/
	public function resolveNominalInfo(canonical:String):Null<TyNominalInfo> {
		if (canonical == null || canonical.length == 0)
			return null;
		var info = index.getByFullName(canonical);
		if (info != null)
			return info;
		syncPendingDefinedModules();
		info = index.getByFullName(canonical);
		if (info != null)
			return info;
		if (loader == null)
			return null;
		return loader.ensureNominalAvailable(canonical);
	}

	/**
		Return the effective `Metadata` entries for nominal type `fullName`, combining parsed
		declaration metadata with any request-local `meta.add` / `meta.remove` overlay mutations.
	**/
	public function getClassMetadataEntries(fullName:String):Metadata {
		final info = resolveNominalInfo(fullName);
		if (info == null)
			return metadataOverlay.applyToMetadata(fullName, []);
		final source = sourceClass(info);
		final rawMeta = source == null ? [] : HxClassDecl.getMetadata(source);
		return effectiveMetadata(info.getFullName(), rawMeta, declarationPosition(info));
	}

	/**
		Return raw parser metadata strings for `fullName` after applying any recorded
		`meta.add` / `meta.remove` overlay mutations to `original` (preserving non-`@` markers).
	**/
	public function getEffectiveRawMetadata(fullName:String, original:Array<String>):Array<String>
		return metadataOverlay.applyToRawMetadata(fullName, original, "type `" + fullName + "`");

	/** Record `BaseType.meta.add(name, params, pos)` on compiler type `handle`. */
	public function addTypeMetadata(handle:Int, name:String, params:Array<Expr>, pos:Position):Void {
		if (name == null || StringTools.trim(name).length == 0)
			throw "metadata name cannot be empty";
		final typeKey = mutableMetadataKey(handle);
		final safeParams = params == null ? [] : params.copy();
		try {
			MacroDefinitionImport.formatMetadataEntry({name: name, params: safeParams, pos: pos}, "type `" + typeKey + "`");
		} catch (error:MacroDefinitionError) {
			if (error.kind == MacroContextWire.INVALID)
				throw error.message;
			throw new MacroTypeUnsupported(error.message);
		}
		metadataOverlay.add(typeKey, name, safeParams, pos);
	}

	/** Record `BaseType.meta.remove(name)` on compiler type `handle`. */
	public function removeTypeMetadata(handle:Int, name:String):Void {
		if (name == null || StringTools.trim(name).length == 0)
			throw "metadata name cannot be empty";
		final typeKey = mutableMetadataKey(handle);
		metadataOverlay.remove(typeKey, name);
	}

	/** Wire handler for `MacroContextWire.TYPE_META_ADD`. */
	public function metaAdd(reader:MacroSyntaxWireReader):String {
		final handle = reader.int();
		final name = reader.string();
		final params = reader.exprs();
		final position = reader.position();
		reader.finish();
		try {
			addTypeMetadata(handle, name, params, position);
		} catch (error:MacroTypeUnsupported) {
			return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
		} catch (error:String) {
			return MacroContextWire.respondError(MacroContextWire.INVALID, error);
		}
		return MacroContextWire.respondUnit();
	}

	/** Wire handler for `MacroContextWire.TYPE_META_REMOVE`. */
	public function metaRemove(reader:MacroSyntaxWireReader):String {
		final handle = reader.int();
		final name = reader.string();
		reader.finish();
		try {
			removeTypeMetadata(handle, name);
		} catch (error:MacroTypeUnsupported) {
			return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
		} catch (error:String) {
			return MacroContextWire.respondError(MacroContextWire.INVALID, error);
		}
		return MacroContextWire.respondUnit();
	}

	function mutableMetadataKey(handle:Int):String {
		return switch MacroTypeHandles.get(handle) {
			case Nominal(info):
				info.getFullName();
			case AbstractImpl(info):
				info.getFullName();
			case Primitive(name, info):
				info != null ? info.getFullName() : (name == "String" ? "String" : "StdTypes." + name);
			case NullAbstract(info):
				info != null ? info.getFullName() : "StdTypes.Null";
			case Alias(definition):
				definition.getCanonicalName();
			case TypeParameter(_):
				throw new MacroTypeUnsupported("mutating metadata on a type parameter handle is not supported in hxhx yet");
			case AbstractValue(_) | AbstractStatics(_) | Anonymous(_) | Mono(_) | Fields(_, _) | Overloads(_, _) | MethodExpression(_, _) |
				GenerationExpression(_, _, _) | ConstExpr(_):
				throw "type handle " + handle + " does not name a BaseType with mutable metadata";
		};
	}

	/** Return the nominal `TyType` for `info` instantiated with its own declared type parameters. */
	public static function nominalTypeOf(info:TyNominalInfo):TyType {
		final paramIds:Array<TyTypeParameterId> = if (Std.isOfType(info, TyClassInfo)) {
			(cast info : TyClassInfo).getTypeParameterIds();
		} else if (Std.isOfType(info, TyAbstractInfo)) {
			(cast info : TyAbstractInfo).getTypeParameterIds();
		} else {
			[];
		};
		return TyType.nominal(info.getIdentity(), [for (id in paramIds) TyType.typeParameter(id)]);
	}

	/** Answer `Context.getLocalType()`: explicit call-site local type, or `activeContext.currentClass()`. */
	public function localType():String
		return respondOptional(resolveLocalType());

	/** Answer `Context.getExpectedType()`: explicit expected type at the call site, or `null`. */
	public function expectedType():String
		return respondOptional(explicitExpectedType);

	function resolveLocalType():Null<TyType> {
		if (explicitLocalType != null)
			return explicitLocalType;
		final current = activeContext.currentClass();
		if (current == null)
			return null;
		return nominalTypeOf(current);
	}

	function respondOptional(type:Null<TyType>):String {
		if (type == null) {
			final writer = MacroContextWire.response();
			writer.absent();
			return writer.toString();
		}
		return respond(type);
	}

	/** An interpreter frame can diagnose missing source names before export.
		Other unsupported types remain explicit failures of the type codec. */
	public var interpreterTypes:Null<{
		final checkConstructor:(Expr, MacroConstructorScope) -> Void;
		final abstractValue:TyType->Int;
	}>;

	public function typeof(expression:Expr):String {
		final positions = new MacroSyntaxPositions(callFile);
		final syntax = new MacroSyntaxImport(positions).result(expression);
		final anchor = positions.resolve(expression.pos);
		final resolvedAnchor = anchor == null ? HxPos.unknown() : anchor;
		final type = try {
			syncPendingDefinedModules();
			final inferred = if (useScope != null) {
				TyperStage.typeStandaloneExpression(syntax, activeContext, loader, resolvedAnchor, useScope);
			} else {
				final baseScope = resolveCallSiteScope();
				if (baseScope != null)
					TyMacroCallSiteBuilder.typeExpressionInScope(syntax, baseScope, activeContext, loader, resolvedAnchor);
				else
					TyperStage.typeStandaloneExpression(syntax, activeContext, loader, resolvedAnchor);
			};
			if (interpreterTypes != null && inferred.hasUnresolvedComponent())
				interpreterTypes.checkConstructor(expression, {context: activeContext, parameters: currentClassTypeParameters()});
			inferred;
		} catch (err:haxe.macro.Expr.Error) {
			return MacroContextWire.respondError(MacroContextWire.ERROR, err.message, err.pos);
		} catch (error:Stage3BuildMacroPreparationError) {
			if (error.cancelled)
				throw error;
			return MacroContextWire.respondError(MacroContextWire.ERROR, error.message, expression.pos);
		} catch (error:TyperError) {
			final message = TyperStage.extractRawDiagnostic(error.message);
			return MacroContextWire.respondError(MacroContextWire.ERROR, message == null ? error.message : message, expression.pos);
		}
		return respond(type);
	}

	public function typeExpr(expression:Expr):String {
		final positions = new MacroSyntaxPositions(callFile);
		final syntax = new MacroSyntaxImport(positions).result(expression);
		final anchor = positions.resolve(expression.pos);
		final resolvedAnchor = anchor == null ? HxPos.unknown() : anchor;
		final built = try {
			syncPendingDefinedModules();
			final baseScope = useScope != null ? useScope : resolveCallSiteScope();
			TyMacroCallSiteBuilder.probe(baseScope, activeContext,
				() -> TyperStage.typeAndBuildStandaloneExpression(syntax, activeContext, loader, resolvedAnchor, baseScope));
		} catch (error:Stage3BuildMacroPreparationError) {
			if (error.cancelled)
				throw error;
			return MacroContextWire.respondError(MacroContextWire.ERROR, error.message, expression.pos);
		} catch (error:TyperError) {
			final message = TyperStage.extractRawDiagnostic(error.message);
			return MacroContextWire.respondError(MacroContextWire.ERROR, message == null ? error.message : message, expression.pos);
		}
		final writer = MacroContextWire.response();
		try {
			MacroTypedExprExport.write(typedExprExportHost(), writer, built.typed, built.type, expression.pos);
		} catch (error:MacroTypeUnsupported) {
			return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
		}
		return writer.toString();
	}

	/** Build the acyclic callback host passed into `MacroTypedExprExport` (avoids a module cycle). */
	function typedExprExportHost(?file:String):MacroTypedExprExport.MacroTypedExprExportHost {
		return {
			index: index,
			activeContext: activeContext,
			callFile: file == null ? callFile : file,
			resolveNominalInfo: resolveNominalInfo,
			writeType: writeType,
			writeTypes: writeTypes,
			writeVariableField: writeVariableField,
			// Expressions refer to the member. Only ClassField.overloads exports the separate signatures.
			writeMethodField: (writer, owner, method, overloads, pos) -> writeMethodField(writer, owner, method.getImplementation(), overloads, pos),
			anonymousField: anonymousField,
			writeEnumConstructorField: writeEnumConstructorField,
			declarationPosition: declarationPosition,
			nominalTypeOf: nominalTypeOf,
			nominalLabel: nominalLabel,
			aliasLabel: aliasLabel,
			positionOf: positionOf,
			writeRef: writeRef
		};
	}

	public function resolveType(reader:MacroSyntaxWireReader):String {
		final complex = reader.complexType();
		final position = reader.position();
		reader.finish();
		final topError = rejectTopLevelModifier(complex);
		if (topError != null)
			return MacroContextWire.respondError(MacroContextWire.ERROR, topError, position);
		final text = try {
			MacroSyntaxImport.typeText(complex);
		} catch (error:String) {
			return MacroContextWire.respondError(MacroContextWire.ERROR, error, position);
		}
		final syntax = try {
			HxTypedefParser.parseTypeHint(text);
		} catch (error:HxParseError) {
			return MacroContextWire.respondError(MacroContextWire.ERROR, error.message, position);
		} catch (error:String) {
			return MacroContextWire.respondError(MacroContextWire.ERROR, error, position);
		}
		final anchor = new MacroSyntaxPositions(callFile).resolve(position);
		final resolutionContext:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: activeContext.getPackagePath(),
			modulePath: activeContext.getModulePath(),
			directives: activeContext.getDirectives(),
			filePath: position.file.length > 0 ? position.file : callFile,
			position: anchor == null ? HxPos.unknown() : anchor,
			parameters: currentClassTypeParameters()
		};
		final resolved = try {
			syncPendingDefinedModules();
			preloadTypeSyntax(syntax, resolutionContext);
			index.resolveParsedMacroType(syntax, resolutionContext, "macro-resolve:" + activeContext.getModulePath()).getType();
		} catch (error:Stage3BuildMacroPreparationError) {
			if (error.cancelled)
				throw error;
			return MacroContextWire.respondError(MacroContextWire.ERROR, error.message, position);
		} catch (error:TyperError) {
			final message = TyperStage.extractRawDiagnostic(error.message);
			return MacroContextWire.respondError(MacroContextWire.ERROR, message == null ? error.message : message, position);
		} catch (error:String) {
			return MacroContextWire.respondError(MacroContextWire.ERROR, error, position);
		}
		return respond(resolved);
	}

	public function getType(name:String):String {
		final raw = name == null ? "" : StringTools.trim(name);
		if (!isValidTypePath(raw))
			return MacroContextWire.respondError(MacroContextWire.ERROR, "Type not found : " + (name == null ? "" : name));
		try {
			syncPendingDefinedModules();
		} catch (error:Stage3BuildMacroPreparationError) {
			if (error.cancelled)
				throw error;
			return MacroContextWire.respondError(MacroContextWire.ERROR, error.message);
		} catch (error:TyperError) {
			final message = TyperStage.extractRawDiagnostic(error.message);
			return MacroContextWire.respondError(MacroContextWire.ERROR, message == null ? error.message : message);
		}
		final resolutionContext:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: activeContext.getPackagePath(),
			modulePath: activeContext.getModulePath(),
			directives: activeContext.getDirectives(),
			filePath: callFile,
			position: HxPos.unknown(),
			parameters: []
		};
		final builtin = resolveBuiltinType(raw, resolutionContext);
		if (builtin != null)
			return respond(builtin);
		final declaration = try {
			resolveDeclarationForPath(raw, resolutionContext);
		} catch (error:Stage3BuildMacroPreparationError) {
			if (error.cancelled)
				throw error;
			return MacroContextWire.respondError(MacroContextWire.ERROR, error.message);
		} catch (error:TyperError) {
			final message = TyperStage.extractRawDiagnostic(error.message);
			return MacroContextWire.respondError(MacroContextWire.ERROR, message == null ? error.message : message);
		} catch (error:String) {
			return MacroContextWire.respondError(MacroContextWire.ERROR, error);
		}
		if (declaration == null)
			return MacroContextWire.respondError(MacroContextWire.ERROR, "Type not found : " + raw);
		final resolved = switch declaration.getKind() {
			case Nominal(identity):
				final info = resolveNominalInfo(identity.getCanonicalName());
				if (info == null)
					return MacroContextWire.respondError(MacroContextWire.ERROR, "Type not found : " + raw);
				final parameters = TyNominalApplication.parameterIds(info);
				TyType.nominal(identity, [for (parameter in parameters) TyType.typeParameter(parameter)]);
			case Alias(_):
				try {
					index.resolveAliasDeclaration(declaration);
				} catch (error:Stage3BuildMacroPreparationError) {
					if (error.cancelled)
						throw error;
					return MacroContextWire.respondError(MacroContextWire.ERROR, error.message);
				} catch (error:TyperError) {
					final message = TyperStage.extractRawDiagnostic(error.message);
					return MacroContextWire.respondError(MacroContextWire.ERROR, message == null ? error.message : message);
				}
		};
		return respond(resolved);
	}

	public function typeString(reader:MacroSyntaxWireReader):String {
		final type = importType(reader);
		reader.finish();
		final text = try {
			MacroTypeText.print(type, index, resolveNominalInfo, followedStatics);
		} catch (error:MacroTypeUnsupported) {
			return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
		}
		final writer = MacroContextWire.response();
		writer.string(text);
		return writer.toString();
	}

	public function toComplexType(reader:MacroSyntaxWireReader):String {
		final type = importType(reader);
		reader.finish();
		final complex = try {
			MacroTypeComplexType.build(type, index, callFile, resolveNominalInfo);
		} catch (error:MacroTypeUnsupported) {
			return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
		}
		final writer = MacroContextWire.response();
		writer.optionalComplexType(complex);
		return writer.toString();
	}

	public function follow(reader:MacroSyntaxWireReader):String {
		final type = importType(reader);
		final once = reader.bool();
		reader.finish();
		final followed = if (once) {
			final definition = type.getAliasDefinition();
			definition == null ? type : definition.instantiate(type.getTypeArguments());
		} else {
			TyAliasExpansion.revealNonNullable(type);
		};
		return respond(followed);
	}

	public function followWithAbstracts(reader:MacroSyntaxWireReader):String {
		final type = importType(reader);
		final once = reader.bool();
		reader.finish();
		return respond(followAbstracts(type, once));
	}

	/** Give the plugin a new unbound ref in this call's handle scope. */
	public function makeMonomorph():String
		return respond(variables.fresh());

	public function unify(reader:MacroSyntaxWireReader):String {
		final t1 = importType(reader);
		final t2 = importType(reader);
		reader.finish();
		return MacroContextWire.respondBool(variables.unify(t1, t2, index));
	}

	/**
		Make modules queued earlier in the same macro call (`Context.defineType`/`defineModule`)
		visible to `index` (and `loader`) before resolving or typing against them.
		`Stage3ExprMacroPass` still drains `MacroState` after the pass and accepts the exact same
		`ResolvedModule` instance rather than rejecting it as a duplicate.
	**/
	function syncPendingDefinedModules():Void {
		final pending = new Array<ResolvedModule>();
		for (module in MacroState.listDefinedModules()) {
			final path = ResolvedModule.getModulePath(module);
			if (index.getRegisteredModule(path) == null)
				pending.push(module);
		}
		if (pending.length == 0)
			return;
		if (loader != null) {
			loader.markResolvedAlready(pending);
		} else {
			index.registerResolvedModules(pending);
			for (module in pending)
				index.publishResolvedModule(module);
		}
	}

	static function rejectTopLevelModifier(complex:ComplexType):Null<String> {
		return switch complex {
			case TParent(inner): rejectTopLevelModifier(inner);
			case TOptional(_): "Optional type not allowed here";
			case TNamed(_, _): "Unexpected named type";
			case _: null;
		};
	}

	function currentClassTypeParameters():Array<TyTypeParameterId> {
		if (interpreterTypes != null && useScope != null)
			return useScope.getTypeParameters();
		if (cachedCallSiteScope != null)
			return cachedCallSiteScope.getTypeParameters();
		if (callSite != null)
			return TyMacroCallSiteBuilder.callSiteTypeParameters(callSite, baseContext);
		final owner = activeContext.currentClass();
		return owner == null ? [] : TyNominalApplication.parameterIds(owner);
	}

	function preloadTypeSyntax(syntax:HxTypeSyntax, resolutionContext:TyTypeDeclaration.TyTypeResolutionContext):Void {
		if (loader == null || syntax == null)
			return;
		switch syntax.getKind() {
			case GroupedType(inner) | OptionalType(inner) | NamedType(_, inner):
				preloadTypeSyntax(inner, resolutionContext);
			case IntersectionType(members):
				for (member in members)
					preloadTypeSyntax(member, resolutionContext);
			case TypePath(segments, arguments):
				for (argument in arguments)
					preloadTypeSyntax(argument, resolutionContext);
				final path = segments.join(".");
				if (arguments.length > 0 || (path != "Int" && path != "Float" && path != "Bool" && path != "Void" && path != "Null"))
					ensureDeclarationLoaded(path, resolutionContext);
				if (path == "StdTypes.Null"
					|| path == "Null"
					|| path == "Dynamic"
					|| path == "StdTypes.Dynamic"
					|| (arguments.length > 0 && (path == "Int" || path == "Float" || path == "Bool" || path == "Void")))
					loader.ensureDeclarationAvailable("Dynamic", resolutionContext);
			case FunctionType(arguments, result):
				for (argument in arguments)
					preloadTypeSyntax(argument.type, resolutionContext);
				preloadTypeSyntax(result, resolutionContext);
			case ArrowType(argument, result):
				preloadTypeSyntax(argument, resolutionContext);
				preloadTypeSyntax(result, resolutionContext);
			case AnonymousType(fields, extensions):
				for (extension in extensions)
					preloadTypeSyntax(extension, resolutionContext);
				for (field in fields)
					switch field.kind {
						case Variable(type, _, _, _):
							preloadTypeSyntax(type, resolutionContext);
						case Method(_, arguments, result):
							for (argument in arguments)
								preloadTypeSyntax(argument.type, resolutionContext);
							preloadTypeSyntax(result, resolutionContext);
					}
			case ConstExprType(_):
		}
	}

	function ensureDeclarationLoaded(path:String, resolutionContext:TyTypeDeclaration.TyTypeResolutionContext):Null<TyTypeDeclaration> {
		if (loader == null)
			return null;
		final direct = loader.ensureDeclarationAvailable(path, resolutionContext);
		if (direct != null)
			return direct;
		if (path.indexOf(".") >= 0) {
			final segments = path.split(".");
			if (segments.length >= 2 && segments[segments.length - 1] == segments[segments.length - 2])
				return loader.ensureDeclarationAvailable(segments.slice(0, segments.length - 1).join("."), resolutionContext);
		}
		return null;
	}

	function resolveDeclarationForPath(path:String, resolutionContext:TyTypeDeclaration.TyTypeResolutionContext):Null<TyTypeDeclaration> {
		if (loader != null) {
			final loaded = ensureDeclarationLoaded(path, resolutionContext);
			if (loaded != null)
				return loaded;
		}
		final direct = index.resolveTypeDeclaration(path, resolutionContext);
		if (direct != null)
			return direct;
		if (path.indexOf(".") >= 0) {
			final segments = path.split(".");
			if (segments.length >= 2 && segments[segments.length - 1] == segments[segments.length - 2])
				return index.resolveTypeDeclaration(segments.slice(0, segments.length - 1).join("."), resolutionContext);
		}
		return null;
	}

	static function isValidTypePath(raw:String):Bool {
		if (raw == null || raw.length == 0)
			return false;
		final ident = ~/^[A-Za-z_][A-Za-z0-9_]*$/;
		for (segment in raw.split("."))
			if (!ident.match(segment))
				return false;
		return true;
	}

	function resolveBuiltinType(raw:String, resolutionContext:TyTypeDeclaration.TyTypeResolutionContext):Null<TyType> {
		return switch raw {
			case "Int" | "StdTypes.Int":
				if (loader != null)
					loader.ensureDeclarationAvailable("Int", resolutionContext);
				TyType.fromHintText("Int");
			case "Float" | "StdTypes.Float":
				if (loader != null)
					loader.ensureDeclarationAvailable("Float", resolutionContext);
				TyType.fromHintText("Float");
			case "Bool" | "StdTypes.Bool":
				if (loader != null)
					loader.ensureDeclarationAvailable("Bool", resolutionContext);
				TyType.fromHintText("Bool");
			case "Void" | "StdTypes.Void":
				if (loader != null)
					loader.ensureDeclarationAvailable("Void", resolutionContext);
				TyType.fromHintText("Void");
			case "Dynamic" | "StdTypes.Dynamic":
				if (loader != null)
					loader.ensureDeclarationAvailable("Dynamic", resolutionContext);
				TyType.fromHintText("Dynamic");
			case "String":
				if (loader != null)
					loader.ensureDeclarationAvailable("String", resolutionContext);
				TyType.fromHintText("String");
			case "Null" | "StdTypes.Null":
				if (loader != null)
					loader.ensureDeclarationAvailable("Null", resolutionContext);
				final nullInfo = index.getAbstractByFullName("StdTypes.Null");
				final parameter = nullInfo != null
					&& nullInfo.getTypeParameterIds().length == 1 ? nullInfo.getTypeParameterIds()[0] : new TyTypeParameterId("abstract:Null", 0, "T");
				TyType.nullable(TyType.typeParameter(parameter));
			case _:
				null;
		};
	}

	/**
		Follow typedefs, `Null<T>`, and non-`@:coreType` abstracts (`Context.followWithAbstracts`).
		When `once` is true, expands one typedef step (leaving `Null<T>` intact) or unwraps one
		abstract's underlying implementation (including nested abstracts/typedefs, matching Haxe 4.3.7).
		When `once` is false, loops through `Null<T>`, typedefs, and non-`@:coreType` abstracts with
		a cycle guard until reaching a non-abstract or `@:coreType` abstract.
	**/
	function followAbstracts(type:TyType, once:Bool):TyType {
		if (once) {
			final definition = type.getAliasDefinition();
			if (definition != null)
				return definition.instantiate(type.getTypeArguments());
			if (type.isNullable())
				return type;
			return unwrapAbstractUnderlying(type, new haxe.ds.StringMap<Bool>());
		}
		var current = type;
		final visited = new haxe.ds.StringMap<Bool>();
		while (true) {
			current = TyAliasExpansion.revealNonNullable(current);
			final info = followableAbstractInfo(current);
			if (info == null)
				return current;
			final key = current.getSemanticKey();
			if (visited.exists(key))
				return current;
			visited.set(key, true);
			current = unwrapAbstractStep(info, current);
		}
	}

	/** Unwrap an abstract's underlying implementation for `once=true`, preserving an outer `Null<T>`. */
	function unwrapAbstractUnderlying(type:TyType, visited:haxe.ds.StringMap<Bool>):TyType {
		var current = type;
		while (true) {
			final info = followableAbstractInfo(current);
			if (info == null)
				return current;
			final key = current.getSemanticKey();
			if (visited.exists(key))
				return current;
			visited.set(key, true);
			final next = TyAliasExpansion.reveal(unwrapAbstractStep(info, current));
			if (next.isNullable())
				return TyType.nullable(unwrapAbstractUnderlying(TyAliasExpansion.reveal(next.unwrapNull()), visited));
			current = next;
		}
	}

	function followableAbstractInfo(type:TyType):Null<TyAbstractInfo> {
		final identity = type.getNominalIdentity();
		if (identity == null)
			return null;
		final info = resolveNominalInfo(identity.getCanonicalName());
		if (info == null || !Std.isOfType(info, TyAbstractInfo))
			return null;
		final absInfo:TyAbstractInfo = cast info;
		return !absInfo.isCoreType() ? absInfo : null;
	}

	function unwrapAbstractStep(info:TyAbstractInfo, current:TyType):TyType {
		if (info.getMultiTypePolicy() != null) {
			switch TyMultiTypeSelection.select(index, current) {
				case Selected(plan):
					return plan.getStorageType();
				case Ordinary | Rejected(_):
					final identity = current.getNominalIdentity();
					final rawArgs = current.getTypeArguments();
					if (identity != null && rawArgs.length == info.getTypeParameterIds().length) {
						final revealedArgs = rawArgs.copy();
						var changed = false;
						for (selected in info.getMultiTypePolicy().getParameters()) {
							final ordinal = selected.parameter.getOrdinal();
							if (ordinal >= 0 && ordinal < revealedArgs.length) {
								final revealed = TyAliasExpansion.revealNonNullable(revealedArgs[ordinal]);
								if (revealed.getSemanticKey() != revealedArgs[ordinal].getSemanticKey()) {
									revealedArgs[ordinal] = revealed;
									changed = true;
								}
							}
						}
						if (changed) {
							switch TyMultiTypeSelection.select(index, TyType.nominal(identity, revealedArgs)) {
								case Selected(plan):
									return plan.getStorageType();
								case Ordinary | Rejected(_):
							}
						}
					}
			}
		}
		return TyNominalApplication.applyType(index, info, current, info.getUnderlyingType());
	}

	public function refGet(handle:Int):String {
		final entry = MacroTypeHandles.get(handle);
		final writer = MacroContextWire.response();
		try {
			record(writer, entry);
		} catch (error:MacroContextExportError) {
			return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
		} catch (error:TyperError) {
			final message = TyperStage.extractRawDiagnostic(error.message);
			return MacroContextWire.respondError(MacroContextWire.ERROR, message == null ? error.message : message);
		} catch (error:MacroTypeUnsupported) {
			return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
		}
		return writer.toString();
	}

	function respond(type:TyType):String {
		final writer = MacroContextWire.response();
		try {
			writeType(writer, type);
		} catch (error:MacroTypeUnsupported) {
			return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
		}
		return writer.toString();
	}

	// Types to the plugin.

	function writeNominal(writer:MacroSyntaxWireWriter, info:TyNominalInfo, arguments:Array<TyType>):Void {
		writer.string(Std.isOfType(info, TyAbstractInfo) ? "TAbstract" : info.getIsEnum() ? "TEnum" : "TInst");
		writeRef(writer, MacroTypeHandles.issue("nominal:" + info.getFullName(), Nominal(info)), nominalLabel(info));
		writeTypes(writer, arguments);
	}

	function writeType(writer:MacroSyntaxWireWriter, type:TyType):Void {
		if (type.isNullable()) {
			writer.string("TAbstract");
			writeRef(writer, MacroTypeHandles.issue("abstract:Null", NullAbstract(index.getByFullName("Null"))), "Null");
			writer.count(1);
			writeType(writer, type.unwrapNull());
			return;
		}
		final alias = type.getAliasDefinition();
		if (alias != null) {
			writer.string("TType");
			writeRef(writer, MacroTypeHandles.issue("typedef:" + alias.getCanonicalName(), Alias(alias)), aliasLabel(alias));
			writeTypes(writer, type.getTypeArguments());
			return;
		}
		if (type.isDynamic() || type.isNoNormalCompletion()) {
			writer.string("TDynamic");
			final arguments = type.isDynamic() ? type.getTypeArguments() : [];
			if (arguments.length == 1)
				writeType(writer, arguments[0]);
			else
				writer.absent();
			return;
		}
		final classScheme = type.getClassValueScheme();
		if (classScheme != null) {
			writeType(writer, classScheme.preview());
			return;
		}
		if (type.isAbstractMeta() && interpreterTypes != null) {
			final statics = followedStatics.get(type);
			if (statics != null) {
				writer.string("TAnonymous");
				writeRef(writer, statics, "<anonymous>");
				return;
			}
			writer.string("TType");
			writeRef(writer, interpreterTypes.abstractValue(type), type.getDisplay());
			writer.count(0);
			return;
		}
		if (type.isAbstractMeta()) {
			writer.string("TAbstract");
			writeRef(writer, MacroTypeHandles.issue("primitive:Abstract", Primitive("Abstract", index.getByFullName("Abstract"))), "Abstract");
			writeTypes(writer, type.getTypeArguments());
			return;
		}
		if (type.isPrimitive()) {
			final name = type.getDisplay();
			writer.string(name == "String" ? "TInst" : "TAbstract");
			final primitiveInfo = name == "String" ? resolveNominalInfo("String") : index.getByFullName(name);
			writeRef(writer, MacroTypeHandles.issue("primitive:" + name, Primitive(name, primitiveInfo)), name);
			writer.count(0);
			return;
		}
		final identity = type.getNominalIdentity();
		if (identity != null && identity.getCanonicalName() == "StdTypes.Dynamic") {
			writer.string("TDynamic");
			final arguments = type.getTypeArguments();
			if (arguments.length == 1)
				writeType(writer, arguments[0]);
			else
				writer.absent();
			return;
		}
		if (identity != null) {
			final canonical = identity.getCanonicalName();
			var info = resolveNominalInfo(canonical);
			if (info == null
				&& (canonical == "Class" || canonical == "Enum" || canonical == "StdTypes.Class" || canonical == "StdTypes.Enum")) {
				final shortName = StringTools.endsWith(canonical, "Enum") ? "Enum" : "Class";
				writer.string("TAbstract");
				writeRef(writer, MacroTypeHandles.issue("primitive:" + shortName, Primitive(shortName, null)), shortName);
				writeTypes(writer, type.getTypeArguments());
				return;
			}
			if (info == null)
				throw new MacroTypeUnsupported("the type `" + type.getDisplay() + "` has no declaration in this compilation");
			writeNominal(writer, info, type.getTypeArguments());
			return;
		}
		if (type.isFunction()) {
			writer.string("TFun");
			final parameters = type.getFunctionParameters();
			writer.count(parameters.length);
			for (parameter in parameters) {
				writer.string(parameter.name == null ? "" : parameter.name);
				writer.bool(parameter.isOptional);
				final argument:TyType = TyFunctionParameter.macroType(parameter);
				writeType(writer, argument);
			}
			final result = type.getFunctionReturn();
			writeType(writer, result == null ? TyType.unknown() : result);
			return;
		}
		if (type.isAnonymous()) {
			writer.string("TAnonymous");
			writeRef(writer, MacroTypeHandles.issue(null, Anonymous(type)), "<anonymous>");
			return;
		}
		if (type.isTypeParameter()) {
			final parameter = type.getTypeParameterIdentity();
			final name = parameter == null ? type.getDisplay() : parameter.getName();
			final owner = typeParameterOwner(parameter);
			final label = owner.pack.length == 0 ? name : owner.pack.join(".") + "." + name;
			writer.string("TInst");
			writeRef(writer, MacroTypeHandles.issue(parameter == null ? null : "type-param:" + parameter.getCanonicalKey(), TypeParameter(type)), label);
			writer.count(0);
			return;
		}
		if (type.isConstExpr()) {
			final literal = type.getConstExprLiteral();
			writer.string("TInst");
			writeRef(writer, MacroTypeHandles.issue("const-expr:" + literal, ConstExpr(literal)), HxConstTypeParam.syntheticClassName(literal));
			writer.count(0);
			return;
		}
		// A generic call whose result is discarded can retain an open parameter.
		// Its identity belongs to this instantiation, not to the generic declaration.
		if (generationPhase && type.isOpenMethodParameter()) {
			writer.string("TMono");
			writeRef(writer, MacroTypeHandles.issue(type.getSemanticKey(), Mono(type)), "<mono>");
			return;
		}
		if (type.isUnknown() || type.isNullLiteral() || type.isOpenValue()) {
			writer.string("TMono");
			writeRef(writer, MacroTypeHandles.issue(null, Mono(type)), "<mono>");
			return;
		}
		throw new MacroTypeUnsupported("the type `" + type.getDisplay() + "` cannot be described to a macro in hxhx yet");
	}

	function writeTypes(writer:MacroSyntaxWireWriter, types:Array<TyType>):Void {
		writer.count(types.length);
		for (type in types)
			writeType(writer, type);
	}

	/** A ref: its handle and its `toString` text. (Not `ref`: reflaxe.ocaml would shadow OCaml's `ref`.) */
	static function writeRef(writer:MacroSyntaxWireWriter, handle:Int, label:String):Void {
		writer.int(handle);
		writer.string(label);
	}

	/** Upstream's `s_type_path`: the package and the type's own name, without its module. */
	static function nominalLabel(info:TyNominalInfo):String {
		final pack = packOf(info.getModulePath());
		return pack.length == 0 ? info.getShortName() : pack.join(".") + "." + info.getShortName();
	}

	static function aliasLabel(definition:TyAliasDefinition):String {
		final declaration = definition.getDeclaration();
		final packagePath = declaration.getContext().packagePath;
		return packagePath.length == 0 ? declaration.getShortName() : packagePath + "." + declaration.getShortName();
	}

	static function packOf(modulePath:String):Array<String> {
		final segments = modulePath.split(".");
		segments.pop();
		return segments;
	}

	/**
		Owner package segments (`pack`) and declaring module (`module`) for a `KTypeParameter`'s
		`ClassType`, matching live upstream Haxe 4.3.7:
		- Public main or sub-type (`p.First`, `p.Mod.SubClass`, `p.Mod.Pair`):
		  `pack = ["p", shortName]`, `module = declaringModule` (e.g. `"p.First"` vs `"p.Mod"`).
		- Private type (`private class PrivClass` or `private typedef PrivAlias` in `p.Mod`):
		  `pack = ["p", "_Mod", shortName]`, `module = "p.Mod"`.
		- `Null<T>`: `pack = ["Null"]`, `module = "StdTypes"`.
		- Method / structural-method type parameter (`function shadow<T>` in `p.Mod`):
		  `pack = ["shadow"]`, `module = declaringModule`.
	**/
	function typeParameterOwner(parameter:Null<TyTypeParameterId>):{pack:Array<String>, module:String} {
		final fallbackModule = activeContext.getModulePath();
		if (parameter == null)
			return {pack: [], module: fallbackModule};
		final scope = parameter.getScopeIdentity();
		if (StringTools.startsWith(scope, "nominal:")) {
			final canonical = scope.substr("nominal:".length);
			final info = resolveNominalInfo(canonical);
			if (info != null)
				return {
					pack: ownerPack(info.getModulePath(), info.getShortName(), info.getVisibility() == HxVisibility.Private),
					module: info.getModulePath()
				};
			return {pack: canonical.split("."), module: fallbackModule};
		}
		if (StringTools.startsWith(scope, "typedef:")) {
			final canonical = scope.substr("typedef:".length);
			final declaration = index.getTypeDeclaration(canonical);
			if (declaration != null)
				return {
					pack: ownerPack(declaration.getModulePath(), declaration.getShortName(), declaration.getVisibility() == HxVisibility.Private),
					module: declaration.getModulePath()
				};
			return {pack: canonical.split("."), module: fallbackModule};
		}
		if (StringTools.startsWith(scope, "abstract:")) {
			final canonical = scope.substr("abstract:".length);
			final info = resolveNominalInfo(canonical);
			if (info != null)
				return {
					pack: ownerPack(info.getModulePath(), info.getShortName(), info.getVisibility() == HxVisibility.Private),
					module: info.getModulePath()
				};
			if (canonical == "Null")
				return {pack: ["Null"], module: "StdTypes"};
			return {pack: canonical.split("."), module: fallbackModule};
		}
		if (StringTools.startsWith(scope, "method:")) {
			final parts = scope.substr("method:".length).split("#");
			final ownerCanonical = parts.length > 0 ? parts[0] : "";
			final methodName = parts.length > 2 ? parts[2] : "";
			final info = ownerCanonical.length == 0 ? null : resolveNominalInfo(ownerCanonical);
			return {
				pack: methodName.length > 0 ? [methodName] : [],
				module: info != null ? info.getModulePath() : fallbackModule
			};
		}
		if (StringTools.startsWith(scope, "structural-method:")) {
			final tail = scope.substr("structural-method:".length);
			final fieldMarker = "/field:";
			final markerPos = tail.lastIndexOf(fieldMarker);
			final methodName = markerPos >= 0 ? tail.substr(markerPos + fieldMarker.length) : "";
			final slashPos = tail.indexOf("/");
			final ownerPrefix = slashPos >= 0 ? tail.substr(0, slashPos) : tail;
			var ownerModule = fallbackModule;
			if (StringTools.startsWith(ownerPrefix, "typedef:")) {
				final decl = index.getTypeDeclaration(ownerPrefix.substr("typedef:".length));
				if (decl != null)
					ownerModule = decl.getModulePath();
			} else if (StringTools.startsWith(ownerPrefix, "nominal:")) {
				final info = resolveNominalInfo(ownerPrefix.substr("nominal:".length));
				if (info != null)
					ownerModule = info.getModulePath();
			}
			return {
				pack: methodName.length > 0 ? [methodName] : [],
				module: ownerModule
			};
		}
		return {pack: [], module: fallbackModule};
	}

	static function ownerPack(modulePath:String, shortName:String, isPrivate:Bool):Array<String> {
		final segments = modulePath.split(".");
		final moduleName = segments.pop();
		if (isPrivate)
			segments.push("_" + moduleName);
		segments.push(shortName);
		return segments;
	}

	// Records (`type.refGet`).

	function record(writer:MacroSyntaxWireWriter, entry:MacroTypeEntry):Void {
		switch entry {
			case Nominal(info):
				if (Std.isOfType(info, TyAbstractInfo))
					abstractRecord(writer, cast info)
				else if (info.getIsEnum())
					enumRecord(writer, info)
				else
					classRecord(writer, info);
			case AbstractImpl(info):
				abstractImplClassRecord(writer, info);
			case AbstractValue(_) | AbstractStatics(_):
				throw new MacroTypeUnsupported("Abstract statics are local to the issuing interpreter frame");
			case Primitive(name, info):
				if (info != null)
					record(writer, Nominal(info))
				else
					primitiveRecord(writer, name);
			case NullAbstract(info):
				if (info != null)
					record(writer, Nominal(info))
				else
					primitiveRecord(writer, "Null");
			case Alias(definition):
				writer.string("typedef");
				final declaration = definition.getDeclaration();
				final resolution = declaration.getContext();
				final position = positionOf(resolution.filePath, resolution.position);
				writeBase(writer, resolution.packagePath.length == 0 ? [] : resolution.packagePath.split("."), declaration.getShortName(),
					declaration.getModulePath(), position, declaration.getVisibility() == HxVisibility.Private, false, definition.getParameterIds(),
					effectiveMetadata(definition.getCanonicalName(), [], position));
				writeType(writer, definition.getBody());
			case Anonymous(type):
				writer.string("anonymous");
				final fields = type.getAnonymousFields();
				writer.count(fields.length);
				for (field in fields)
					anonymousField(writer, field);
				final extensions = type.getAnonymousExtensions();
				if (extensions.length == 0) {
					writer.string("AClosed");
				} else {
					writer.string("AExtend");
					writer.count(extensions.length);
					for (base in extensions)
						writeType(writer, base);
				}
			case Mono(type):
				writer.string("mono");
				final bound = variables.binding(type);
				if (bound == null)
					writer.absent();
				else
					writeType(writer, bound);
			case TypeParameter(type):
				final parameter = type.getTypeParameterIdentity();
				final owner = typeParameterOwner(parameter);
				writer.string("class");
				writeBase(writer, owner.pack, parameter == null ? type.getDisplay() : parameter.getName(), owner.module, unknownPosition(), false, false, [],
					[]);
				writer.string("KTypeParameter");
				writeTypes(writer, parameter == null ? [] : index.getParameterBounds(parameter));
				writer.bool(false);
				writer.bool(false);
				writer.bool(false);
				writer.absent();
				writer.count(0);
				writeRef(writer, MacroTypeHandles.issue(null, Fields(null, false)), "class fields");
				writeRef(writer, MacroTypeHandles.issue(null, Fields(null, true)), "class fields");
				writer.absent();
			case Fields(info, statics):
				writer.string("fields");
				if (info == null)
					writer.count(0);
				else
					classFields(writer, info, statics);
			case MethodExpression(info, declaration):
				writer.string("method");
				final at = exportPosition(info, declaration.getPosition(), declarationPosition(info));
				if (generation != null)
					generation.write(typedExprExportHost(at.file), writer, declaration, methodType(declaration), at);
				else
					MacroMethodExpression.write(typedExprExportHost(), writer, declaration, loader, at, generationPhase);
			case GenerationExpression(expression, at, scope):
				writer.string("method");
				MacroTypedExprExport.write(typedExprExportHost(at.file), writer, expression, expression.getType(), at, null, true, scope);
			case Overloads(info, declarations):
				writer.string("fields");
				final position = declarationPosition(info);
				writer.count(declarations.length);
				for (declaration in declarations)
					writeMethodField(writer, info, declaration, [], position);
			case ConstExpr(rawLiteral):
				writer.string("class");
				writeBase(writer, [], HxConstTypeParam.syntheticClassName(rawLiteral), "", unknownPosition(), false, false, [], []);
				writer.string("KExpr");
				writer.expr(HxConstTypeParam.toMacroExpr(rawLiteral, unknownPosition()));
				writer.bool(false);
				writer.bool(false);
				writer.bool(false);
				writer.absent();
				writer.count(0);
				writeRef(writer, MacroTypeHandles.issue(null, Fields(null, false)), "class fields");
				writeRef(writer, MacroTypeHandles.issue(null, Fields(null, true)), "class fields");
				writer.absent();
		}
	}

	function classRecord(writer:MacroSyntaxWireWriter, info:TyNominalInfo):Void {
		final cls:Null<TyClassInfo> = Std.isOfType(info, TyClassInfo) ? cast info : null;
		writer.string("class");
		final removed = pruned && !generation.hasClass(info);
		nominalBase(writer, info, cls == null ? [] : cls.getTypeParameterIds(), removed || (cls != null && cls.getIsExtern()));
		if (index.moduleFields(info.getModulePath()) == info) {
			writer.string("KModuleFields");
			writer.string(info.getModulePath());
		} else
			writer.string(index.isGenericBuild(info.getIdentity()) ? "KGenericBuild" : "KNormal");
		writer.bool(cls != null && cls.getIsInterface());
		// hxhx's index does not record `final` or `abstract` classes yet.
		writer.bool(false);
		writer.bool(false);
		final superType = cls == null ? null : cls.getSuperType();
		if (superType == null)
			writer.absent();
		else
			classApplication(writer, superType);
		final interfaces = cls == null ? [] : cls.getInterfaceTypes();
		writer.count(interfaces.length);
		for (implemented in interfaces)
			classApplication(writer, implemented);
		writeRef(writer, MacroTypeHandles.issue("fields:" + info.getFullName(), Fields(info, false)), "class fields");
		writeRef(writer, MacroTypeHandles.issue("statics:" + info.getFullName(), Fields(info, true)), "class fields");
		if (removed) {
			writer.absent();
			return;
		}
		final signature = info.instanceMethod("new");
		final constructor = info.declarationForSignature(signature);
		if (constructor != null) {
			if (pruned && !generation.hasMethod(constructor)) {
				writer.absent();
				return;
			}
			writeMethodField(writer, info, constructor, [], declarationPosition(info));
			return;
		}
		final implicit = generation == null || cls == null ? null : generation.implicitConstructor(index, cls);
		if (implicit == null) {
			writer.absent();
			return;
		}
		final at = declarationPosition(info);
		final body = implicit.body;
		writeMethodHeader(writer, "new", body.getType(), at, null, implicit.ancestor);
		writer.absent();
		writer.string("method");
		writer.int(MacroTypeHandles.issue(null, GenerationExpression(body, at, "constructor:" + info.getFullName())));
	}

	/** Serialize an abstract's static implementation class (`_Impl_`) as a `class` record for `FStatic`. */
	function abstractImplClassRecord(writer:MacroSyntaxWireWriter, info:TyAbstractInfo):Void {
		final source = sourceClass(info);
		final position = declarationPosition(info);
		final rawMeta = source == null ? [] : HxClassDecl.getMetadata(source);
		writer.string("class");
		writeBase(writer, declarationPack(info, true), info.getShortName() + "_Impl_", info.getModulePath(), position, true, false, [],
			effectiveMetadata(info.getFullName(), rawMeta, position));
		writer.string("KAbstractImpl");
		writeRef(writer, MacroTypeHandles.issue("nominal:" + info.getFullName(), Nominal(info)), nominalLabel(info));
		writer.bool(false);
		writer.bool(true);
		writer.bool(false);
		writer.absent();
		writer.count(0);
		writeRef(writer, MacroTypeHandles.issue(null, Fields(null, false)), "class fields");
		writeRef(writer, MacroTypeHandles.issue("statics:" + info.getFullName(), Fields(info, true)), "class fields");
		writer.absent();
	}

	function classApplication(writer:MacroSyntaxWireWriter, type:TyType):Void {
		final identity = type.getNominalIdentity();
		final info = identity == null ? null : resolveNominalInfo(identity.getCanonicalName());
		if (info == null)
			throw new MacroTypeUnsupported("the class `" + type.getDisplay() + "` has no declaration in this compilation");
		writeRef(writer, MacroTypeHandles.issue("nominal:" + info.getFullName(), Nominal(info)), nominalLabel(info));
		writeTypes(writer, type.getTypeArguments());
	}

	function enumRecord(writer:MacroSyntaxWireWriter, info:TyNominalInfo):Void {
		writer.string("enum");
		final cls:Null<TyClassInfo> = Std.isOfType(info, TyClassInfo) ? cast info : null;
		nominalBase(writer, info, cls == null ? [] : cls.getTypeParameterIds(), cls != null && cls.getIsExtern());
		final declaration = info.getEnumDeclaration();
		final constructors = declaration == null ? [] : declaration.getConstructors();
		final enumValueType = TyType.nominal(info.getIdentity(), cls == null ? [] : [for (id in cls.getTypeParameterIds()) TyType.typeParameter(id)]);
		final position = declarationPosition(info);
		writer.count(constructors.length);
		for (ordinal in 0...constructors.length) {
			writeSingleEnumField(writer, info, ordinal, constructors[ordinal], enumValueType, position);
		}
	}

	function writeEnumConstructorField(writer:MacroSyntaxWireWriter, info:TyNominalInfo, ordinal:Int):Void {
		final cls:Null<TyClassInfo> = Std.isOfType(info, TyClassInfo) ? cast info : null;
		final declaration = info.getEnumDeclaration();
		final constructors = declaration == null ? [] : declaration.getConstructors();
		final enumValueType = TyType.nominal(info.getIdentity(), cls == null ? [] : [for (id in cls.getTypeParameterIds()) TyType.typeParameter(id)]);
		writeSingleEnumField(writer, info, ordinal, constructors[ordinal], enumValueType, declarationPosition(info));
	}

	function writeSingleEnumField(writer:MacroSyntaxWireWriter, info:TyNominalInfo, ordinal:Int, constructor:HxEnumDeclaration.HxEnumConstructorDeclaration,
			enumValueType:TyType, position:Position):Void {
		writer.string(constructor.name);
		final signature = constructor.arity == 0 ? null : info.staticMethod(constructor.name);
		if (signature == null) {
			writeType(writer, enumValueType);
		} else {
			writeType(writer, functionOf(signature, enumValueType));
		}
		writer.position(position);
		writer.int(ordinal);
		writer.optionalMetadata([]);
		writer.absent();
		writer.count(0);
	}

	function abstractRecord(writer:MacroSyntaxWireWriter, info:TyAbstractInfo):Void {
		writer.string("abstract");
		nominalBase(writer, info, info.getTypeParameterIds(), false);
		writeType(writer, info.getUnderlyingType());
		writer.absent();
		final from = info.getImplicitFromTypes();
		writer.count(from.length);
		for (type in from)
			writeType(writer, type);
		final to = info.getImplicitToTypes();
		writer.count(to.length);
		for (type in to)
			writeType(writer, type);
	}

	/**
		A `StdTypes` type the index has no entry for (hxhx types them as primitives): a core-type
		abstract as `StdTypes.hx` declares it (`Int to Float`, `Null<T> from T to T`), or the
		`String` class.
	**/
	function primitiveRecord(writer:MacroSyntaxWireWriter, name:String):Void {
		final module = name == "String" ? "String" : "StdTypes";
		final position = unknownPosition();
		if (name == "String") {
			writer.string("class");
			writeBase(writer, [], name, module, position, false, true, [], effectiveMetadata("String", [], position));
			writer.string("KNormal");
			writer.bool(false);
			writer.bool(false);
			writer.bool(false);
			writer.absent();
			writer.count(0);
			writeRef(writer, MacroTypeHandles.issue(null, Fields(null, false)), "class fields");
			writeRef(writer, MacroTypeHandles.issue(null, Fields(null, true)), "class fields");
			writer.absent();
			return;
		}
		writer.string("abstract");
		if (name == "Null") {
			final parameter = new TyTypeParameterId("abstract:Null", 0, "T");
			final value = TyType.typeParameter(parameter);
			writeBase(writer, [], name, module, position, false, false, [parameter], effectiveMetadata("StdTypes.Null", ["@:coreType"], position));
			writeType(writer, value);
			writer.absent();
			writeTypes(writer, [value]);
			writeTypes(writer, [value]);
			return;
		}
		// Runtime primitives have copy semantics. A loop bound saved into a
		// temporary must not become an alias of the original integer variable.
		final meta = ["@:coreType"];
		switch name {
			case "Int" | "Float" | "Bool" | "Single":
				meta.push("@:runtimeValue");
			case _:
		}
		writeBase(writer, [], name, module, position, false, false, [], effectiveMetadata("StdTypes." + name, meta, position));
		writeType(writer, TyType.fromHintText(name));
		writer.absent();
		writer.count(0);
		writeTypes(writer, name == "Int" ? [TyType.fromHintText("Float")] : []);
	}

	function declarationPack(info:TyNominalInfo, isPrivate:Bool):Array<String> {
		final pack = ownerPack(info.getModulePath(), info.getShortName(), isPrivate && generation != null);
		pack.pop();
		return pack;
	}

	function nominalBase(writer:MacroSyntaxWireWriter, info:TyNominalInfo, parameters:Array<TyTypeParameterId>, isExtern:Bool):Void {
		final source = sourceClass(info);
		final position = declarationPosition(info);
		final rawMeta = source == null ? [] : HxClassDecl.getMetadata(source);
		writeBase(writer, declarationPack(info, info.getVisibility() == HxVisibility.Private), info.getShortName(), info.getModulePath(), position,
			info.getVisibility() == HxVisibility.Private, isExtern, parameters, effectiveMetadata(info.getFullName(), rawMeta, position));
	}

	function writeBase(writer:MacroSyntaxWireWriter, pack:Array<String>, name:String, module:String, position:Position, isPrivate:Bool, isExtern:Bool,
			parameters:Array<TyTypeParameterId>, metadata:Metadata):Void {
		writer.strings(pack);
		writer.string(name);
		writer.string(module);
		writer.position(position);
		writer.bool(isPrivate);
		writer.bool(isExtern);
		writeTypeParameters(writer, parameters);
		writer.optionalMetadata(metadata);
		writer.absent();
	}

	function effectiveMetadata(typeKey:String, rawMeta:Array<String>, position:Position):Metadata
		return metadataOverlay.applyToMetadata(typeKey, metadataEntries(rawMeta, position));

	function writeTypeParameters(writer:MacroSyntaxWireWriter, parameters:Array<TyTypeParameterId>):Void {
		writer.count(parameters.length);
		for (parameter in parameters) {
			writer.string(parameter.getName());
			writeType(writer, TyType.typeParameter(parameter));
			writer.absent();
		}
	}

	/**
		Source metadata such as `@:coreType`, `@:depends(A, B)`, `@:timeout(500)`, or `@:forward(new)`.

		Non-`@` markers are omitted. Each entry is parsed via `MacroBuildFieldsExport.parseMetadataEntries`;
		if an exotic stdlib metadata argument cannot be parsed as a standalone expression, that entry
		degrades cleanly to `{name: name, params: [], pos: position}` rather than aborting `Context.getType`
		or `Ref.get`.
	**/
	static function metadataEntries(metadata:Array<String>, position:Position):Metadata {
		final out:Metadata = [];
		if (metadata == null)
			return out;
		for (entry in metadata) {
			if (entry == null)
				continue;
			final trimmed = StringTools.trim(entry);
			if (!StringTools.startsWith(trimmed, "@"))
				continue;
			try {
				for (parsed in MacroBuildFieldsExport.parseMetadataEntries([entry], position))
					out.push(parsed);
			} catch (_:MacroContextExportError) {
				final fallbackName = MacroTypeMetadataOverlay.rawMetadataName(trimmed);
				if (fallbackName != null)
					out.push({name: fallbackName, params: [], pos: position});
			}
		}
		return out;
	}

	/**
		Export class member or static fields.

		In upstream Haxe 4.3.7, `ClassType.fields` / `ClassType.statics` contain one `ClassField` per
		method name (the primary declaration), while `@:overload(...)` and secondary `overload`
		signatures travel on `ClassField.overloads` (`Issue3460`).
	**/
	function classFields(writer:MacroSyntaxWireWriter, info:TyNominalInfo, statics:Bool):Void {
		final position = declarationPosition(info);
		final variables = [
			for (field in info.getFieldInfos())
				if (field.getIsStatic() == statics && (!pruned || generation.hasField(field))) field
		];
		if (generation != null && variables.length > 1)
			MacroGenerationExpressions.orderFields(variables, sourceClass(info));
		final implementation = generation != null && index.getAbstractByFullName(info.getFullName()) != null;
		final primaries = new Array<TyDeclarationInfo>();
		final overloadGroups = new Array<Array<TyDeclarationInfo>>();
		final slotByName = new haxe.ds.StringMap<Int>();
		for (declaration in info.getDeclarations()) {
			if ((pruned && !generation.hasMethod(declaration))
				|| (implementation ? !statics : declaration.getIsStatic() != statics)
				|| (!implementation && declaration.getSignature().getName() == "new")
				|| declaration.getIsEnumConstructor())
				continue;
			final name = declaration.getSignature().getName();
			final slot = if (slotByName.exists(name)) {
				slotByName.get(name);
			} else {
				final nextSlot = primaries.length;
				slotByName.set(name, nextSlot);
				primaries.push(declaration.getImplementation());
				overloadGroups.push([]);
				nextSlot;
			};
			if (declaration != primaries[slot])
				overloadGroups[slot].push(declaration);
		}
		writer.count(variables.length + primaries.length);
		for (field in variables)
			writeVariableField(writer, field, position);
		for (slot in 0...primaries.length)
			writeMethodField(writer, info, primaries[slot], overloadGroups[slot], position);
	}

	function writeVariableField(writer:MacroSyntaxWireWriter, field:TyFieldInfo, position:Position):Void {
		writer.string(field.getName());
		writeType(writer, field.getType());
		writer.bool(field.getIsPublic());
		writer.bool(false);
		writer.bool(field.getIsFinal());
		writer.bool(false);
		writer.count(0);
		writer.optionalMetadata([]);
		writer.string("FVar");
		if (field.getIsInline()) {
			writer.string("AccInline");
			writer.string("AccNever");
		} else {
			access(writer, field.getPropertyGet(), false);
			access(writer, field.getPropertySet(), field.getIsFinal());
		}
		writer.position(position);
		writer.absent();
		writer.absent();
		final initializer = generation == null ? null : generation.staticInitializer(field);
		if (initializer != null) {
			writer.string("method");
			writer.int(MacroTypeHandles.issue(null, GenerationExpression(initializer, position, "field:" + field.getCanonicalKey())));
		} else {
			writer.string(field.getHasInitializer() && (generation == null || field.getIsStatic()) ? "unsupported" : "absent");
		}
	}

	function methodType(declaration:TyDeclarationInfo):TyType {
		final signature = declaration.getSignature();
		// A constructor's call produces an instance, but its method body returns Void.
		final owner = generation == null
			|| declaration.getIsStatic() ? null : index.getAbstractByFullName(declaration.getOwner().getCanonicalName());
		if (generation == null)
			return functionOf(signature, signature.getName() == "new" ? TyType.fromHintText("Void") : null);
		if (owner == null)
			return MacroGenerationArguments.signature(declaration,
				signature.getName() == "new" ? TyType.fromHintText("Void") : generation.returnType(declaration));
		if (signature.getName() == "new")
			return MacroGenerationArguments.signature(declaration, owner.getUnderlyingType());
		final result = generation.returnType(declaration);
		final parameters = MacroGenerationArguments.signature(declaration, result).getFunctionParameters();
		parameters.unshift({
			name: "this",
			type: owner.getUnderlyingType(),
			isOptional: false,
			isRest: false,
			metadata: []
		});
		return TyType.functionSignature(parameters, result);
	}

	/** A forwarding constructor shares visibility and binders, but never copies the parent's extern, inline or metadata flags. */
	function writeMethodHeader(writer:MacroSyntaxWireWriter, name:String, type:TyType, at:Position, ?declaration:TyDeclarationInfo,
			?ancestor:TyDeclarationInfo):Void {
		final signatureOwner = declaration ?? ancestor;
		writer.string(name);
		writeType(writer, type);
		writer.bool(signatureOwner != null && signatureOwner.getIsPublic());
		writer.bool(declaration != null && declaration.getIsExtern());
		writer.bool(false);
		writer.bool(false);
		writeTypeParameters(writer, signatureOwner == null ? [] : signatureOwner.getTypeParameterIds());
		writer.optionalMetadata(declaration == null ? [] : methodMetadataEntries(declaration.getMetadata(), at));
		writer.string("FMethod");
		writer.string(declaration == null ? "MethNormal" : declaration.getIsInline() ? "MethInline" : declaration.getIsDynamic() ? "MethDynamic" : "MethNormal");
		writer.position(at);
		writer.absent();
	}

	function writeMethodField(writer:MacroSyntaxWireWriter, info:TyNominalInfo, declaration:TyDeclarationInfo, overloads:Array<TyDeclarationInfo>,
			fallbackPosition:Position):Void {
		final at = exportPosition(info, declaration.getPosition(), fallbackPosition);
		final name = declaration.getSignature().getName();
		final factory = name == "new" && generation != null && index.getAbstractByFullName(info.getFullName()) != null;
		writeMethodHeader(writer, factory ? "_new" : name, methodType(declaration), at, declaration);
		if (overloads == null || overloads.length == 0)
			writer.absent();
		else
			writeRef(writer, MacroTypeHandles.issue(null, Overloads(info, overloads)), "overloads");
		if (declaration.hasMacroTargetView())
			writer.string("unsupported");
		else if (!declaration.getHasBody())
			writer.string("absent");
		else {
			writer.string("method");
			writer.int(MacroTypeHandles.issue(null, MethodExpression(info, declaration)));
		}
	}

	/** Filter out `@:overload` before parsing, matching Haxe 4.3.7 where `@:overload` lives on `ClassField.overloads`. */
	static function methodMetadataEntries(metadata:Array<String>, position:Position):Metadata {
		if (metadata == null || metadata.length == 0)
			return [];
		final filtered = new Array<String>();
		for (entry in metadata) {
			if (entry == null)
				continue;
			final trimmed = StringTools.trim(entry);
			if (trimmed == "@:overload" || StringTools.startsWith(trimmed, "@:overload("))
				continue;
			filtered.push(entry);
		}
		return metadataEntries(filtered, position);
	}

	static function access(writer:MacroSyntaxWireWriter, accessor:String, isFinal:Bool):Void {
		writer.string(switch accessor {
			case "null": "AccNo";
			case "never": "AccNever";
			case "get" | "set" | "dynamic": "AccCall";
			case _: isFinal ? "AccNever" : "AccNormal";
		});
	}

	function anonymousField(writer:MacroSyntaxWireWriter, field:TyAnonymousField):Void {
		writer.string(field.name);
		writeType(writer, field.isOptional && !field.type.isNullable() ? TyType.nullable(field.type) : field.type);
		writer.bool(field.visibility != HxVisibility.Private);
		writer.bool(false);
		final isFinal = switch field.kind {
			case Variable(finalField, _, _): finalField;
			case Method(_): false;
		};
		writer.bool(isFinal);
		writer.bool(false);
		writer.count(0);
		final position = positionOf(callFile, field.position);
		final entries = metadataEntries(field.metadata, position);
		if (field.isOptional && !hasMetadataName(entries, ":optional"))
			entries.push({name: ":optional", params: [], pos: position});
		writer.optionalMetadata(entries);
		switch field.kind {
			case Variable(finalField, get, set):
				writer.string("FVar");
				access(writer, get, false);
				access(writer, set, finalField);
			case Method(_):
				writer.string("FMethod");
				writer.string("MethNormal");
		}
		writer.position(position);
		writer.absent();
		writer.absent();
		writer.string("absent");
	}

	static function hasMetadataName(entries:Metadata, name:String):Bool {
		for (entry in entries)
			if (entry.name == name)
				return true;
		return false;
	}

	static function functionOf(signature:TyFunSig, result:Null<TyType>):TyType {
		final parameters:Array<TyFunctionParameter> = [
			for (index in 0...signature.getArgs().length)
				TyCallableSignature.argumentParameter(signature, index)
		];
		return TyType.functionSignature(parameters, result == null ? signature.getReturnType() : result);
	}

	// Positions.

	function sourceClass(info:TyNominalInfo):Null<HxClassDecl> {
		final module = index.getRegisteredModule(info.getModulePath());
		if (module == null)
			return null;
		for (candidate in HxModuleDecl.getClasses(ResolvedModule.getParsed(module).getDecl()))
			if (HxClassDecl.getName(candidate) == info.getShortName())
				return candidate;
		return null;
	}

	function declarationPosition(info:TyNominalInfo):Position {
		final module = index.getRegisteredModule(info.getModulePath());
		if (module == null)
			return unknownPosition();
		final file = ResolvedModule.getFilePath(module);
		final source = sourceClass(info);
		final range = source == null ? null : HxClassDecl.getSourceRange(source);
		final position:Position = range == null ? {file: file, min: 0, max: 0} : {file: file, min: range.start, max: range.end};
		return position;
	}

	function exportPosition(info:TyNominalInfo, position:Null<HxPos>, fallback:Position):Position {
		final module = index.getRegisteredModule(info.getModulePath());
		return module == null
			|| position == null
			|| !MacroSyntaxPositions.isKnown(position) ? fallback : positionOf(ResolvedModule.getFilePath(module), position);
	}

	static function positionOf(file:String, position:Null<HxPos>):Position {
		if (position == null || !MacroSyntaxPositions.isKnown(position)) {
			final start:Position = {file: file, min: 0, max: 0};
			return start;
		}
		return new MacroSyntaxPositions(file).export(position);
	}

	function unknownPosition():Position {
		final position:Position = {file: callFile, min: 0, max: 0};
		return position;
	}

	// Types from the plugin (`follow`).

	function importType(reader:MacroSyntaxWireReader):TyType {
		final tag = reader.string();
		return switch tag {
			case "TMono" | "TAnonymous":
				entryType(reader.int(), []);
			case "TAnonymousInline":
				importInlineAnonymous(reader);
			case "TEnum" | "TInst" | "TType" | "TAbstract":
				final handle = reader.int();
				final parameters = importTypes(reader);
				entryType(handle, parameters);
			case "TFun":
				final total = reader.count();
				final parameters:Array<TyFunctionParameter> = [];
				for (_ in 0...total) {
					final name = reader.string();
					final optional = reader.bool();
					final type = importType(reader);
					parameters.push({
						name: name.length == 0 ? null : name,
						type: type,
						isOptional: optional,
						preserveOptionalType: true,
						isRest: false,
						metadata: []
					});
				}
				TyType.functionSignature(parameters, importType(reader));
			case "TDynamic":
				if (reader.absent()) {
					TyType.fromHintText("Dynamic");
				} else {
					final inner = importType(reader);
					var dynInfo = index.getByFullName("StdTypes.Dynamic");
					if (dynInfo == null && loader != null) {
						loader.ensureDeclarationAvailable("Dynamic", {
							packagePath: activeContext.getPackagePath(),
							modulePath: activeContext.getModulePath(),
							directives: activeContext.getDirectives(),
							filePath: callFile,
							position: HxPos.unknown(),
							parameters: []
						});
						dynInfo = index.getByFullName("StdTypes.Dynamic");
					}
					if (dynInfo == null)
						throw "a TDynamic with a type parameter requires StdTypes.Dynamic to be loaded";
					TyType.nominal(dynInfo.getIdentity(), [inner]);
				}
			case other:
				throw "unknown type tag `" + other + "`";
		};
	}

	function importTypes(reader:MacroSyntaxWireReader):Array<TyType> {
		final total = reader.count();
		return [for (_ in 0...total) importType(reader)];
	}

	/**
		Decode a plugin-local `TAnonymous` sent inline (`TAnonymousInline`) into a real compiler
		`TyType.declaredAnonymous`, so `TypeTools.toString`, `Context.toComplexType`, and
		`Context.follow` work on substituted structural typedefs produced by
		`TypeTools.applyTypeParameters`.
	**/
	function importInlineAnonymous(reader:MacroSyntaxWireReader):TyType {
		final total = reader.count();
		final fields = new Array<TyAnonymousField>();
		for (_ in 0...total) {
			final name = reader.string();
			final rawType = importType(reader);
			final isPublic = reader.bool();
			final isFinal = reader.bool();
			final isOptional = reader.bool();
			final metaCount = reader.count();
			final metadata = new Array<String>();
			for (_ in 0...metaCount) {
				final entry = reader.string();
				if (entry.length > 0)
					metadata.push(StringTools.startsWith(entry, "@") ? entry : "@" + entry);
			}
			final kindTag = reader.string();
			final kind:TyAnonymousFieldKind = switch kindTag {
				case "FVar":
					final getAcc = reader.string();
					final setAcc = reader.string();
					Variable(isFinal, getAcc, setAcc);
				case "FMethod":
					Method([]);
				case other:
					throw "unknown inline anonymous field kind `" + other + "`";
			};
			fields.push({
				name: name,
				type: isOptional && rawType.isNullable() ? rawType.unwrapNull() : rawType,
				kind: kind,
				isOptional: isOptional,
				visibility: isPublic ? Public : Private,
				metadata: metadata,
				position: HxPos.unknown()
			});
		}
		return TyType.declaredAnonymous(fields);
	}

	function entryType(handle:Int, parameters:Array<TyType>):TyType {
		return switch MacroTypeHandles.get(handle) {
			case Nominal(info): TyType.nominal(info.getIdentity(), parameters);
			case AbstractImpl(info): TyType.nominal(info.getIdentity(), parameters);
			case Primitive(name, _): TyType.fromHintText(name);
			case AbstractValue(type):
				if (parameters.length != 0)
					throw "An abstract statics typedef takes no type parameters";
				type;
			case AbstractStatics(type):
				followedStatics.set(type, handle);
				type;
			case NullAbstract(_):
				if (parameters.length != 1)
					throw "Null takes one type parameter";
				TyType.nullable(parameters[0]);
			case Alias(definition): TyType.aliasApplication(definition, parameters);
			case Anonymous(type) | TypeParameter(type): type;
			case Mono(type): variables.binding(type) ?? type;
			case ConstExpr(rawLiteral): TyType.constExpr(rawLiteral);
			case Fields(_,
				_) | Overloads(_,
					_) | MethodExpression(_, _) | GenerationExpression(_, _, _): throw "type handle " + handle + " names class fields, not a type";
		};
	}
}
