import haxe.ds.StringMap;
import haxe.ds.ObjectMap;
import haxe.io.Path;
import TyTypeDeclaration.TyTypeResolutionContext;
import TyGenericBuildRequest.TyGenericBuildHelper;

private typedef TyParsedAbstractOperatorMetadata = {
	final unaryOperator:Null<HxUnaryOperator>;
	final unaryFixity:Null<HxUnaryFixity>;
	final binaryOperator:Null<String>;
	final ?indexed:Bool;
	final ?call:Bool;
	final ?fieldAccess:Bool;
};

/** Share parsed operator metadata between signature inference and registration. */
private typedef TyAbstractOperatorEntry = {
	final declaration:TyDeclarationInfo;
	final operators:Array<TyParsedAbstractOperatorMetadata>;
};

private typedef TyPendingModuleDeclaration = {
	final declaration:TyTypeDeclaration;
	final unicodeOffset:Int;
	final rawIndex:Int;
	final order:Int;
};

/**
	Program-level semantic declaration index for Stage3 typing.

	The index assigns canonical nominal and declaration identities, keeps
	abstracts separate from classes, resolves the supported structural type-hint
	subset, and parses `@:op` metadata once. Eager and lazy loading both use
	`addResolvedModules`, preventing identity/catalog drift between paths.

	This class owns declaration lookup and the request lifetime of checked method
	results. The shared typer computes those results. This index does not select
	an overload, inline a body, decide mutation, or expose target carriers.
**/
class TyperIndex {
	/** The source file whose signatures `indexModule` is resolving, for type-use diagnostics. **/
	var signatureFilePath:String = "<signature>";

	/** That file's text, used to place a diagnostic on the written type hint. **/
	var signatureSource:String = "";

	/** Tokens of `signatureSource`, read once per module when a hint is first placed. **/
	var signatureTokens:Null<Array<HxToken>> = null;

	final byFullName:StringMap<TyNominalInfo>;
	final byShortName:StringMap<Array<TyNominalInfo>>;
	final identityByFullName:StringMap<TyNominalTypeId>;
	final identitiesByModulePath:StringMap<Array<TyNominalTypeId>>;
	final visibilityByFullName:StringMap<HxVisibility>;
	final bySourceClass:ObjectMap<HxClassDecl, TyNominalInfo>;
	final typeDeclarations:TyTypeDeclarationCatalog;
	final typeUseResolver:TyTypeUseResolver;
	final registeredModules = new StringMap<ResolvedModule>();
	final publishedModules = new StringMap<Bool>();
	final methodInputs = new TyMethodInputState();
	final typedInputRevisions = new ObjectMap<TypedModule, {
		final source:ResolvedModule;
		final revision:Int;
		final deferProgramLowering:Bool;
	}>();
	final methodBodyResults:TyMethodBodyResults;
	final fieldInitializerTypes = new TyFieldInitializerTypes();
	final parameterBounds = new StringMap<Array<TyType>>();
	final constrainedAliasUsesByModule = new StringMap<Array<TyResolvedTypeUse.TyConstrainedAliasApplication>>();
	final typeUsing = new StringMap<TyTypeUsing>();
	final instanceMacroNames = new StringMap<Bool>();
	var resolveMacroSeen = false;
	var fromMacroSeen = false;
	final genericBuildMetadataByFullName = new StringMap<String>();
	final suppressedGenericBuildTargets = new Array<String>();
	final activeGenericBuildKeys = new Array<String>();
	final activeGenericBuildCallArgs = new Array<Array<HxExpr>>();
	var activeGenericBuildDepth:Int = 0;
	var genericBuildExpander:Null<TyGenericBuildRequest->Null<TyType>> = null;

	static inline final MAX_GENERIC_BUILD_DEPTH:Int = 32;

	/** Bounds belong to exact declared binders and cannot be changed through a caller's returned array. */
	public function getParameterBounds(parameter:TyTypeParameterId):Array<TyType> {
		final found = parameterBounds.get(parameter.getCanonicalKey());
		return found == null ? [] : found.copy();
	}

	/**
		Register resolved constraint bounds for a nested local generic function's type parameter.

		Each nested function binder carries a globally unique `nested-function:<owner>:<ordinal>:<name>`
		identity, so storing its resolved bounds here lets every existing member-lookup and
		constraint-proof consumer (`TyReceiverMemberLookup`, `TyCallerConstraintProof`, etc.)
		inspect local generic bounds without changing class or method declarations.
	**/
	public function registerLocalParameterBounds(parameter:TyTypeParameterId, bounds:Array<TyType>):Void {
		if (parameter == null)
			return;
		parameterBounds.set(parameter.getCanonicalKey(), bounds == null ? [] : bounds.copy());
	}

	/** Initializer facts belong to this typing request, not to mutable declaration headers. */
	public function getFieldInitializerTypes():TyFieldInitializerTypes
		return fieldInitializerTypes;

	/** Combined monotonic revision across caller method-input, null-initialized field, and lazy AST rebind refinements. */
	public function getInferenceRevision():Int
		return methodInputs.getRevision() + fieldInitializerTypes.getRevision() + methodBodyResults.getRebindRevision();

	/** Track the inference evidence used by this exact immutable module snapshot. */
	public function recordTypedInputRevision(module:TypedModule, source:ResolvedModule, deferProgramLowering:Bool):Void {
		typedInputRevisions.set(module, {source: source, revision: getInferenceRevision(), deferProgramLowering: deferProgramLowering});
	}

	/** A foreign snapshot cannot be silently refreshed under this request's declaration identities. */
	public function getTypedInputRevision(module:TypedModule):{
		final source:ResolvedModule;
		final revision:Int;
		final deferProgramLowering:Bool;
	} {
		final found = typedInputRevisions.get(module);
		if (found == null)
			throw "typed module does not belong to this method input request";
		return found;
	}

	/** Caller input evidence shares this request and never rewrites declaration headers. */
	public function getMethodInputs():TyMethodInputState
		return methodInputs;

	/** Checked body facts share this request lifetime without changing indexed declarations. */
	public function getMethodBodyResults():TyMethodBodyResults
		return methodBodyResults;

	public function new() {
		methodBodyResults = new TyMethodBodyResults(methodInputs, fieldInitializerTypes);
		byFullName = new StringMap();
		byShortName = new StringMap();
		identityByFullName = new StringMap();
		identitiesByModulePath = new StringMap();
		visibilityByFullName = new StringMap();
		bySourceClass = new ObjectMap();
		typeDeclarations = new TyTypeDeclarationCatalog();
		typeUseResolver = new TyTypeUseResolver(typeDeclarations, expandGenericBuildFromResolution);
	}

	/** Install or clear the Stage3 `@:genericBuild` expander callback on this index. */
	public function setGenericBuildExpander(expander:Null<TyGenericBuildRequest->Null<TyType>>):Void {
		genericBuildExpander = expander;
	}

	/** Whether a `@:genericBuild` expander callback is currently active on this index. */
	public function hasGenericBuildExpander():Bool
		return genericBuildExpander != null;

	/** Whether nominal `identity` carries `@:genericBuild(...)` metadata. */
	public function isGenericBuild(identity:Null<TyNominalTypeId>):Bool
		return identity != null && genericBuildMetadataByFullName.exists(identity.getCanonicalName());

	/** Return the raw call expression inside `@:genericBuild(...)` for `fullName`, or `null`. */
	public function getGenericBuildExpr(fullName:Null<String>):Null<String>
		return fullName == null ? null : genericBuildMetadataByFullName.get(fullName);

	/**
		Invoke the installed `@:genericBuild` expander for `targetIdentity` with recursion/depth
		protection and self-header suppression.

		Returns `null` when no expander is installed, `targetIdentity` is not `@:genericBuild`, or
		expansion is suppressed because the compiler is currently indexing `targetIdentity`'s own
		declaration header. Otherwise returns the expanded `TyType` (including `TyType.unknown()`
		when the macro returned `null` to request a fresh monomorph).
	**/
	public function expandGenericBuild(targetIdentity:TyNominalTypeId, typeArguments:Array<TyType>, callArguments:Null<Array<HxExpr>>,
			useContext:TyperContext, useScope:Null<TyFunctionEnv>, position:Null<HxPos>, ?useTypeParameters:Array<TyTypeParameterId>):Null<TyType> {
		if (genericBuildExpander == null || targetIdentity == null)
			return null;
		final canonical = targetIdentity.getCanonicalName();
		if (!genericBuildMetadataByFullName.exists(canonical))
			return null;
		if (suppressedGenericBuildTargets.indexOf(canonical) >= 0)
			return null;
		final declaration = typeDeclarations.get(canonical);
		final targetModule = declaration == null ? null : registeredModules.get(declaration.getContext().modulePath);
		if (targetModule == null || ResolvedModule.getParsed(targetModule) == null)
			return null;
		final shortName = declaration.getShortName();
		var targetClass:Null<HxClassDecl> = null;
		for (candidate in HxModuleDecl.getClasses(ResolvedModule.getParsed(targetModule).getDecl()))
			if (HxClassDecl.getName(candidate) == shortName) {
				targetClass = candidate;
				break;
			}
		if (targetClass == null)
			return null;
		final diagFile = useContext == null ? "<genericBuild>" : useContext.getFilePath();
		final diagPos = position == null ? HxPos.unknown() : position;
		if (activeGenericBuildDepth >= MAX_GENERIC_BUILD_DEPTH)
			throw new TyperError(diagFile, diagPos, "@:genericBuild expansion exceeded maximum depth (" + MAX_GENERIC_BUILD_DEPTH + "): " + canonical);
		final args = typeArguments == null ? [] : typeArguments.copy();
		var recursionKey:Null<String> = null;
		if (callArguments == null) {
			recursionKey = canonical + "|" + [for (arg in args) arg.getSemanticKey()].join(",");
			if (activeGenericBuildKeys.indexOf(recursionKey) >= 0)
				throw new TyperError(diagFile, diagPos, "Recursive @:genericBuild expansion: " + canonical);
			activeGenericBuildKeys.push(recursionKey);
		} else {
			if (activeGenericBuildCallArgs.indexOf(callArguments) >= 0)
				throw new TyperError(diagFile, diagPos, "Recursive @:genericBuild expansion: " + canonical);
			activeGenericBuildCallArgs.push(callArguments);
		}
		activeGenericBuildDepth++;
		try {
			final expanded = genericBuildExpander({
				targetIdentity: targetIdentity,
				targetClass: targetClass,
				targetModule: targetModule,
				typeArguments: args,
				callArguments: callArguments,
				useContext: useContext,
				useScope: useScope,
				useTypeParameters: useTypeParameters,
				position: diagPos
			});
			popGenericBuildGuard(recursionKey);
			return expanded;
		} catch (error:TyperError) {
			popGenericBuildGuard(recursionKey);
			throw error;
		} catch (error:String) {
			popGenericBuildGuard(recursionKey);
			throw error;
		} catch (error:haxe.Exception) {
			popGenericBuildGuard(recursionKey);
			throw error;
		}
	}

	function popGenericBuildGuard(recursionKey:Null<String>):Void {
		activeGenericBuildDepth--;
		if (recursionKey != null)
			activeGenericBuildKeys.pop();
		else
			activeGenericBuildCallArgs.pop();
	}

	function expandGenericBuildFromResolution(identity:TyNominalTypeId, args:Array<TyType>, resContext:TyTypeResolutionContext):Null<TyType> {
		if (genericBuildExpander == null || !isGenericBuild(identity))
			return null;
		if (suppressedGenericBuildTargets.indexOf(identity.getCanonicalName()) >= 0)
			return null;
		final useContext = new TyperContext(this, resContext.filePath, resContext.modulePath, resContext.packagePath, resContext.directives, null, null);
		return expandGenericBuild(identity, args, null, useContext, null, resContext.position, resContext.parameters);
	}

	/** Resolve a source type without requiring its declaration to be a class. */
	public function resolveTypeUse(type:TyType, context:TyTypeResolutionContext):TyResolvedTypeUse
		return typeUseResolver.resolve(type, context);

	/** Resolve parsed type syntax with standard alias expansion and `@:genericBuild` hooks. */
	public function resolveParsedTypeUse(syntax:HxTypeSyntax, context:TyTypeResolutionContext, scopeIdentity:String):TyResolvedTypeUse
		return typeUseResolver.resolveParsed(syntax, context, scopeIdentity);

	/**
		Resolve parsed macro type syntax while keeping typedef applications (`TType`) unexpanded
		and enforcing required nominal type-parameter arity (`Context.resolveType`).
	**/
	public function resolveParsedMacroType(syntax:HxTypeSyntax, context:TyTypeResolutionContext, scopeIdentity:String):TyResolvedTypeUse
		return typeUseResolver.resolveParsedPreservingAliases(syntax, context, scopeIdentity);

	/**
		Recover the written target of an abstract conversion for macro unification.
		The ordinary index expands aliases, which can erase an argument that a
		macro needs to bind. Resolve in the declaring module, never the call site.
	**/
	public function macroConversionTargets(owner:TyAbstractInfo):Array<TyType> {
		final module = getRegisteredModule(owner.getModulePath());
		if (module == null)
			return owner.getImplicitToTypes();
		final declaration = ResolvedModule.getParsed(module).getDecl();
		for (source in HxModuleDecl.getClasses(declaration)) {
			if (HxClassDecl.getName(source) != owner.getShortName())
				continue;
			final context:TyTypeResolutionContext = {
				packagePath: HxModuleDecl.getPackagePath(declaration),
				modulePath: owner.getModulePath(),
				directives: HxModuleDecl.getDirectives(declaration),
				filePath: ResolvedModule.getFilePath(module),
				position: HxPos.unknown(),
				parameters: owner.getTypeParameterIds()
			};
			final scope = "macro-conversion:" + owner.getIdentity().getCanonicalName();
			return [
				for (hint in metadataValues(HxClassDecl.getMetadata(source), "__hxhx_abstract_to"))
					resolveParsedMacroType(HxTypedefParser.parseTypeHint(hint), context, scope).getType()
			];
		}
		return owner.getImplicitToTypes();
	}

	/** Build a sealed `TType` alias application for a typedef declaration using its own type parameters (`Context.getType`). */
	public function resolveAliasDeclaration(declaration:TyTypeDeclaration):TyType
		return typeUseResolver.resolveAliasDeclaration(declaration);

	/** Optional header discovery follows the catalog's scope order without promising ready signatures. */
	public function resolveTypeDeclaration(path:String, context:TyTypeResolutionContext, ?loadHeaders:String->Void):Null<TyTypeDeclaration>
		return typeDeclarations.resolve(path, context, loadHeaders);

	/** All declarations of a typed module, including private types and aliases in source order. */
	public function getModuleDeclarations(modulePath:String):Array<TyTypeDeclaration>
		return typeDeclarations.getByModule(modulePath);

	/** Look up an indexed class, enum, abstract, or typedef header directly by its exact canonical name. */
	public function getTypeDeclaration(canonicalName:String):Null<TyTypeDeclaration>
		return canonicalName == null ? null : typeDeclarations.get(canonicalName);

	/**
		Resolve one already-selected declaration (nominal or alias) to its underlying
		nominal static-member provider.

		Aliases expand in their own defining module context, substituting declaration
		binders for required parameters and letting defaulted parameters resolve
		normally. Nullable wrappers (`typedef N = Null<Ext>;`) are peeled through
		`TyAliasExpansion.revealNonNullable`, matching Haxe 4.3.7. Structural, function,
		and primitive aliases have no nominal provider and return null.
	**/
	public function resolveDeclarationNominalProvider(declaration:Null<TyTypeDeclaration>):Null<TyNominalInfo> {
		if (declaration == null)
			return null;
		final identity = switch (declaration.getKind()) {
			case Nominal(identity): identity;
			case Alias(source):
				final parameters = source.getParameters();
				var required = 0;
				for (index in 0...parameters.length)
					if (parameters[index].defaultType == null)
						required = index + 1;
				final binders = declaration.getParameterIds();
				final resolved = resolveTypeUse(TyType.unresolved(declaration.getCanonicalName(), [
					for (index in 0...required)
						TyType.typeParameter(binders[index])
				]), declaration.getContext()).getType();
				TyAliasExpansion.revealNonNullable(resolved).getNominalIdentity();
		};
		return identity == null ? null : getByFullName(identity.getCanonicalName());
	}

	/**
		Find a static-member provider without constructing a value type.
		Required alias parameters use their own declaration binders for this lookup;
		trailing defaults still resolve normally. Value uses continue through the
		ordinary resolver, which rejects missing arguments. Structural aliases have
		no nominal provider and return null.
	 */
	public function resolveNominalProvider(path:String, context:TyTypeResolutionContext):Null<TyNominalInfo> {
		return resolveDeclarationNominalProvider(resolveTypeDeclaration(path, context));
	}

	/**
		Return every nominal static-extension provider exposed by a module-level `using`
		directive (`using mod.Pack;`), in Haxe 4.3.7 declaration order (later entries have
		higher precedence when `TyperContext.extensionMethods` walks them in reverse).

		Public classes, interfaces, enums, abstracts, and public `typedef` aliases whose
		targets resolve transitively to a nominal type are included. Private declarations
		and aliases to structural, function, or primitive types are skipped without error.
		When multiple declarations in the same module resolve to the same nominal provider,
		the last occurrence is retained so later declarations win.
	**/
	public function resolveModuleUsingProviders(modulePath:String):Array<TyNominalInfo> {
		if (modulePath == null || modulePath.length == 0)
			return [];
		final resolved = new Array<TyNominalInfo>();
		for (declaration in typeDeclarations.getByModule(modulePath)) {
			if (declaration.getVisibility() != HxVisibility.Public)
				continue;
			final provider = resolveDeclarationNominalProvider(declaration);
			if (provider != null)
				resolved.push(provider);
		}
		if (resolved.length <= 1)
			return resolved;
		final seen = new StringMap<Bool>();
		final reversed = new Array<TyNominalInfo>();
		var offset = resolved.length - 1;
		while (offset >= 0) {
			final candidate = resolved[offset];
			final key = candidate.getFullName();
			if (!seen.exists(key)) {
				seen.set(key, true);
				reversed.push(candidate);
			}
			offset--;
		}
		reversed.reverse();
		return reversed;
	}

	/** A registered source module supplies headers without promising ready signatures. */
	public function getRegisteredModule(modulePath:String):Null<ResolvedModule>
		return registeredModules.get(modulePath);

	public function isModulePublished(modulePath:String):Bool
		return publishedModules.exists(modulePath);

	public function getByFullName(fullName:String):Null<TyNominalInfo> {
		return byFullName.exists(fullName) ? byFullName.get(fullName) : null;
	}

	/** An enum can be the main declaration while its module values have a different owner. */
	public function moduleFields(path:String):Null<TyNominalInfo> {
		final source = registeredModules.get(path);
		if (source == null)
			return null;
		for (cls in HxModuleDecl.getClasses(ResolvedModule.getParsed(source).getDecl()))
			if (HxClassDecl.getMetadata(cls).indexOf("__hxhx_module_fields") >= 0)
				return bySourceClass.get(cls);
		return null;
	}

	public function getAbstractByFullName(fullName:String):Null<TyAbstractInfo> {
		final info = getByFullName(fullName);
		return info != null && Std.isOfType(info, TyAbstractInfo) ? cast info : null;
	}

	public function getByShortName(shortName:String):Array<TyNominalInfo> {
		return byShortName.exists(shortName) ? byShortName.get(shortName) : [];
	}

	/** Return every indexed type declared by one Haxe module in stable order. **/
	public function getByModulePath(modulePath:String):Array<TyNominalInfo> {
		if (modulePath == null || modulePath.length == 0)
			return [];
		final out = new Array<TyNominalInfo>();
		if (!identitiesByModulePath.exists(modulePath))
			return out;
		for (identity in identitiesByModulePath.get(modulePath)) {
			final info = byFullName.get(identity.getCanonicalName());
			if (info != null && info.getVisibility() == HxVisibility.Public)
				out.push(info);
		}
		return out;
	}

	/**
		Return every type declared by one module, including private secondary types.

		Code inside that same Haxe module may name private declarations and enum
		constructors. External module lookup must continue to use `getByModulePath`,
		which exposes only public types.
	**/
	public function getDeclaredByModulePath(modulePath:String):Array<TyNominalInfo> {
		if (modulePath == null || modulePath.length == 0 || !identitiesByModulePath.exists(modulePath))
			return [];
		final out = new Array<TyNominalInfo>();
		for (identity in identitiesByModulePath.get(modulePath)) {
			final info = byFullName.get(identity.getCanonicalName());
			if (info != null)
				out.push(info);
		}
		return out;
	}

	/**
		Find the semantic owner for one parser class while constructing typed bodies.

		Source object association is used only at the parser-to-typed boundary. The
		returned nodes and calls carry canonical nominal/declaration identities, so
		backends never depend on allocation identity or traversal position.
	**/
	public function getForSourceClass(source:HxClassDecl):Null<TyNominalInfo> {
		if (source == null)
			return null;
		final exact = bySourceClass.get(source);
		if (exact != null)
			return exact;
		final candidates = getByShortName(HxClassDecl.getName(source));
		if (candidates.length == 1)
			return candidates[0];
		final sourceFunctions = HxClassDecl.getFunctions(source);
		for (candidate in candidates)
			for (declaration in candidate.getDeclarations())
				for (sourceFunction in sourceFunctions)
					if (declaration.getSourceDeclaration() == sourceFunction)
						return candidate;
		return null;
	}

	/** The title-case value names that typing could not resolve in one module source file. */
	public function undeclaredValueNames(filePath:String):TyUndeclaredName.TyUndeclaredValueNames {
		final key = filePath == null ? "" : filePath;
		var names = undeclaredNamesByFile.get(key);
		if (names == null) {
			names = new TyUndeclaredName.TyUndeclaredValueNames(key);
			undeclaredNamesByFile.set(key, names);
		}
		return names;
	}

	final undeclaredNamesByFile = new StringMap<TyUndeclaredName.TyUndeclaredValueNames>();

	/**
		The raw text of a source file, read once per index. The undeclared-name
		check scans it for imports in every conditional branch.
	**/
	public function rawSourceText(filePath:String):Null<String> {
		if (rawSources.exists(filePath))
			return rawSources.get(filePath);
		final text = filePath == null
			|| !sys.FileSystem.exists(filePath)
			|| sys.FileSystem.isDirectory(filePath) ? null : sys.io.File.getContent(filePath);
		rawSources.set(filePath, text);
		return text;
	}

	final rawSources = new StringMap<Null<String>>();

	/**
		Whether any loaded enum or abstract declares a member with this name.
		Upstream resolves a bare constructor or enum-abstract value such as
		`Element` from the expected type, for example the other operand of
		`node.nodeType != Element`. The bring-up typer does not always carry that
		type, so `TyUndeclaredName` treats such a name as possibly declared.
	**/
	public function declaresEnumMember(name:String):Bool {
		for (fullName => info in byFullName)
			// A constructor with arguments is a static method, not a field.
			if ((info.getIsEnum() || getAbstractByFullName(fullName) != null)
				&& (info.fieldInfo(name) != null || info.staticMethod(name) != null))
				return true;
		return false;
	}

	/**
		Whether any loaded type carries `@:build` or `@:autoBuild`. A build macro
		can define a new type, not only add fields to its own class, so a name
		that nothing declares proves nothing once one is in play.
	**/
	public function hasBuildMacro():Bool
		return buildMacroSeen;

	var buildMacroSeen = false;

	/** Metadata is kept as written, for example `@:autoBuild(Macros.build())`. Compares the exact name. */
	static function isBuildMacroMetadata(entry:String):Bool {
		if (!StringTools.startsWith(entry, "@:"))
			return false;
		final open = entry.indexOf("(");
		final name = StringTools.trim(open < 0 ? entry.substr(2) : entry.substring(2, open));
		return name == "build" || name == "autoBuild";
	}

	/** Whether any loaded type declares a `macro` function with this name. */
	public function declaresMacroFunction(name:String):Bool {
		for (info in byFullName)
			for (declaration in info.getDeclarations())
				if (declaration.getSignature().getName() == name && TyMacroCallSignature.isMacro(declaration))
					return true;
		return false;
	}

	/** O(1) check whether any registered or published type declares a non-static `macro` method named `name`. */
	public function hasInstanceMacroNamed(name:String):Bool
		return name != null && instanceMacroNames.exists(name);

	/** O(1) check whether any registered or published abstract declares a `@:resolve` or `@:op(a.b)` `macro` method. */
	public function hasResolveMacro():Bool
		return resolveMacroSeen;

	/** Avoid inspecting ordinary helper parameters until a conversion macro is visible. */
	public function hasFromMacro():Bool
		return fromMacroSeen;

	function noteClassMacroFlags(classDeclaration:HxClassDecl):Void {
		if (classDeclaration == null)
			return;
		final isAbstract = HxClassDecl.getMetadata(classDeclaration).indexOf("__hxhx_abstract") >= 0;
		for (fn in HxClassDecl.getFunctions(classDeclaration)) {
			final metadata = HxFunctionDecl.getMetadata(fn);
			if (metadata.indexOf("macro") < 0)
				continue;
			if (isAbstract && HxFunctionDecl.getIsStatic(fn) && hasMetadata(metadata, "from"))
				fromMacroSeen = true;
			if (!HxFunctionDecl.getIsStatic(fn)) {
				instanceMacroNames.set(HxFunctionDecl.getName(fn), true);
				if (isAbstract && hasResolveOrFieldAccessMetadata(metadata))
					resolveMacroSeen = true;
			}
		}
	}

	static function hasResolveOrFieldAccessMetadata(metadata:Array<String>):Bool {
		if (metadata == null)
			return false;
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			if (clean == "resolve")
				return true;
			if (StringTools.startsWith(clean, "op(") && StringTools.endsWith(clean, ")")) {
				final payload = StringTools.trim(clean.substring(3, clean.length - 1));
				if (payload.indexOf(".") > 0 && payload.indexOf("=") < 0 && payload.indexOf("(") < 0 && payload.indexOf("[") < 0)
					return true;
			}
		}
		return false;
	}

	public function addNominal(info:TyNominalInfo):Void {
		if (info == null)
			return;
		final fullName = info.getFullName();
		final shortName = info.getShortName();
		byFullName.set(fullName, info);

		final existing = byShortName.exists(shortName) ? byShortName.get(shortName) : [];
		var replaced = false;
		for (i in 0...existing.length) {
			if (existing[i].getFullName() == fullName) {
				existing[i] = info;
				replaced = true;
				break;
			}
		}
		if (!replaced)
			existing.push(info);
		byShortName.set(shortName, existing);
	}

	static function expectedModuleNameFromFile(filePath:Null<String>):Null<String> {
		if (filePath == null || filePath.length == 0)
			return null;
		final name = Path.withoutDirectory(filePath);
		final dot = name.lastIndexOf(".");
		return dot <= 0 ? name : name.substr(0, dot);
	}

	static function classFullNameInModule(pkg:String, moduleName:Null<String>, className:String):String {
		final packagePath = pkg == null ? "" : StringTools.trim(pkg);
		final rawModule = moduleName == null ? "" : StringTools.trim(moduleName);
		final modulePath = rawModule;
		final shortName = className == null ? "" : StringTools.trim(className);
		var prefix = packagePath;
		if (modulePath.length > 0 && shortName.length > 0 && shortName != modulePath)
			prefix = prefix.length == 0 ? modulePath : prefix + "." + modulePath;
		return prefix.length == 0 ? shortName : prefix + "." + shortName;
	}

	static function canonicalModulePath(pkg:String, moduleName:Null<String>):String {
		final packagePath = pkg == null ? "" : StringTools.trim(pkg);
		final name = moduleName == null ? "" : StringTools.trim(moduleName);
		return packagePath.length == 0 ? name : (name.length == 0 ? packagePath : packagePath + "." + name);
	}

	static function metadataValue(metadata:Array<String>, name:String):Null<String> {
		if (metadata == null)
			return null;
		final prefix = name + "=";
		for (entry in metadata) {
			if (entry != null && StringTools.startsWith(entry, prefix))
				return entry.substr(prefix.length);
		}
		return null;
	}

	static function metadataValues(metadata:Array<String>, name:String):Array<String> {
		if (metadata == null)
			return [];
		final prefix = name + "=";
		return [
			for (entry in metadata)
				if (entry != null && StringTools.startsWith(entry, prefix)) entry.substr(prefix.length)
		];
	}

	static function hasMetadata(metadata:Array<String>, name:String):Bool {
		if (metadata == null)
			return false;
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			if (clean == name)
				return true;
		}
		return false;
	}

	/** `@:name` or `@:name(arguments)`: Haxe 4.3.7's `Meta.has` ignores the arguments. */
	@:allow(TyperContext)
	static function hasMetadataWithOrWithoutArguments(metadata:Array<String>, name:String):Bool {
		if (hasMetadata(metadata, name) || metadata == null)
			return metadata != null;
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			if (StringTools.startsWith(clean, name + "("))
				return true;
		}
		return false;
	}

	/**
		Extract `@:forward` policy from abstract metadata.

		- No `@:forward` metadata: `{forwarding: false, forwardedFields: null}`.
		- Bare `@:forward` or `@:forward()` (alone or alongside selective `@:forward(...)`):
		  `{forwarding: true, forwardedFields: null}` (forwards all fields).
		- One or more selective `@:forward(f1, f2)` entries: `{forwarding: true, forwardedFields: [...]}`
		  containing the union of trimmed field identifiers in declaration order.
	**/
	static function forwardingPolicy(metadata:Array<String>, metaName:String = "forward"):{forwarding:Bool, forwardedFields:Null<Array<String>>} {
		if (metadata == null)
			return {forwarding: false, forwardedFields: null};
		var hasForward = false;
		var forwardAll = false;
		final fields = new Array<String>();
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			if (clean == metaName) {
				hasForward = true;
				forwardAll = true;
				continue;
			}
			final open = clean.indexOf("(");
			if (open < 0 || StringTools.trim(clean.substring(0, open)) != metaName || !StringTools.endsWith(clean, ")"))
				continue;
			hasForward = true;
			final inner = StringTools.trim(clean.substring(open + 1, clean.length - 1));
			if (inner.length == 0) {
				forwardAll = true;
				continue;
			}
			for (part in inner.split(",")) {
				final name = StringTools.trim(part);
				if (name.length > 0 && fields.indexOf(name) < 0)
					fields.push(name);
			}
		}
		return {
			forwarding: hasForward,
			forwardedFields: !hasForward || forwardAll ? null : fields};
	}

	/**
		The type paths of every `@:using(path, ...)` entry, in source order:
		`@:using(eval.luv.Result.ResultTools)` gives `["eval.luv.Result.ResultTools"]`.
	**/
	static function usingPaths(metadata:Array<String>):Array<String> {
		final paths = new Array<String>();
		if (metadata == null)
			return paths;
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			final open = clean.indexOf("(");
			if (open < 0 || StringTools.trim(clean.substring(0, open)) != "using" || !StringTools.endsWith(clean, ")"))
				continue;
			for (path in clean.substring(open + 1, clean.length - 1).split(",")) {
				final trimmed = StringTools.trim(path);
				if (trimmed.length > 0)
					paths.push(trimmed);
			}
		}
		return paths;
	}

	/**
		The `@:using` paths a class, enum or abstract declares, with the context of its own
		module. Haxe 4.3.7 resolves those paths where the type is declared, not where a value
		of the type is used. Null when the type declares none.
	**/
	public function getTypeUsing(fullName:String):Null<TyTypeUsing>
		return fullName == null ? null : typeUsing.get(fullName);

	/** Whether metadata names `name`, with or without arguments: `@:build(Macro.run())`. **/
	static function hasMetadataNamed(metadata:Array<String>, name:String):Bool {
		if (metadata == null)
			return false;
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			final call = clean.indexOf("(");
			if (StringTools.trim(call < 0 ? clean : clean.substring(0, call)) == name)
				return true;
		}
		return false;
	}

	/** Build macros can add, replace or (for `@:genericBuild`) entirely define a declaration. **/
	static function usesBuildMacro(metadata:Array<String>):Bool {
		return hasMetadataNamed(metadata, "build")
			|| hasMetadataNamed(metadata, "autoBuild")
			|| hasMetadataNamed(metadata, "genericBuild");
	}

	/**
		Count the type arguments a class-like declaration accepts.

		A `@:genericBuild` class hands its arguments to a macro, and Haxe 4.3.7 gives a
		parameter named `Rest` a special meaning there. Once the arguments reach `Rest`
		any number of further ones are allowed, so the count has no upper limit. A `Rest`
		in last place may also be left out: `class T<B, Rest>` accepts `T<Int>`, while
		`class T<Rest, B>` needs at least two arguments. Every other parameter list,
		including a `Rest` parameter on a class without `@:genericBuild`, is counted as usual.

		The indexed binders come from `__hxhx_type_params`. Defaults come from the
		parsed parameters, and only when those parameters match the binders name for
		name; otherwise every parameter counts as required.
	**/
	static function nominalArity(classDeclaration:HxClassDecl):TyTypeDeclaration.TyNominalArity {
		final metadata = HxClassDecl.getMetadata(classDeclaration);
		final names = typeParameters(metadata);
		final isGenericBuild = hasMetadataNamed(metadata, "genericBuild");
		final hasRest = isGenericBuild && names.indexOf("Rest") >= 0;
		final parsed = HxClassDecl.getTypeParameters(classDeclaration);
		var required = names.length;
		if (hasRest && names[names.length - 1] == "Rest")
			required--;
		if (isGenericBuild && names.length == 1 && names[0] == "Const")
			required = 0;
		if (parsed.length == names.length) {
			while (required > 0 && parsed[required - 1].name == names[required - 1] && parsed[required - 1].defaultType != null)
				required--;
		}
		return {total: names.length, required: required, unbounded: hasRest};
	}

	static function typeParameters(metadata:Array<String>):Array<String> {
		final encoded = metadataValue(metadata, "__hxhx_type_params");
		if (encoded == null || StringTools.trim(encoded).length == 0)
			return [];
		return [
			for (part in encoded.split(","))
				if (StringTools.trim(part).length > 0) StringTools.trim(part)
		];
	}

	function registerIdentity(fullName:String):TyNominalTypeId {
		if (identityByFullName.exists(fullName))
			return identityByFullName.get(fullName);
		final identity = new TyNominalTypeId(fullName);
		identityByFullName.set(fullName, identity);
		return identity;
	}

	static function classRawPositionIndex(classDeclaration:HxClassDecl):Int {
		var best = -1;
		for (fn in HxClassDecl.getFunctions(classDeclaration)) {
			final pos = HxFunctionDecl.getPos(fn);
			final index = pos == null ? -1 : pos.getIndex();
			if (index >= 0 && (best < 0 || index < best))
				best = index;
		}
		for (field in HxClassDecl.getFields(classDeclaration)) {
			final pos = HxFieldDecl.getPos(field);
			final index = pos == null ? -1 : pos.getIndex();
			if (index >= 0 && (best < 0 || index < best))
				best = index;
		}
		return best;
	}

	function registerModuleIdentities(module:ResolvedModule):Void {
		if (module == null || ResolvedModule.getParsed(module) == null)
			return;
		final parsed = ResolvedModule.getParsed(module);
		final declaration = parsed.getDecl();
		final packagePath = HxModuleDecl.getPackagePath(declaration);
		final moduleName = expectedModuleNameFromFile(ResolvedModule.getFilePath(module));
		final modulePath = canonicalModulePath(packagePath, moduleName);
		final previous = registeredModules.get(modulePath);
		if (previous != null && ResolvedModule.getParsed(previous) != parsed)
			throw "type index cannot replace a registered source module: " + modulePath;
		registeredModules.set(modulePath, module);
		final context:TyTypeResolutionContext = {
			packagePath: packagePath,
			modulePath: modulePath,
			directives: HxModuleDecl.getDirectives(declaration),
			filePath: ResolvedModule.getFilePath(module),
			position: HxPos.unknown(),
			parameters: []
		};
		final pendingDeclarations = new Array<TyPendingModuleDeclaration>();
		for (classDeclaration in HxModuleDecl.getClasses(declaration)) {
			final shortName = HxClassDecl.getName(classDeclaration);
			if (shortName == null || shortName.length == 0)
				continue;
			final identity = registerIdentity(classFullNameInModule(packagePath, moduleName, shortName));
			final genericBuildExpr = TyGenericBuildHelper.extractMetadataExpr(HxClassDecl.getMetadata(classDeclaration));
			if (genericBuildExpr != null)
				genericBuildMetadataByFullName.set(identity.getCanonicalName(), genericBuildExpr);
			final range = HxClassDecl.getSourceRange(classDeclaration);
			pendingDeclarations.push({
				declaration: new TyTypeDeclaration({
					canonicalName: identity.getCanonicalName(),
					visibility: HxClassDecl.getVisibility(classDeclaration),
					kind: Nominal(identity),
					context: context,
					nominalArity: nominalArity(classDeclaration),
					usesBuildMacro: usesBuildMacro(HxClassDecl.getMetadata(classDeclaration))
				}),
				unicodeOffset: range != null ? range.start : -1,
				rawIndex: range != null ? -1 : classRawPositionIndex(classDeclaration),
				order: pendingDeclarations.length
			});
			visibilityByFullName.set(identity.getCanonicalName(), HxClassDecl.getVisibility(classDeclaration));
			final moduleIdentities = identitiesByModulePath.exists(modulePath) ? identitiesByModulePath.get(modulePath) : [];
			var alreadyRegistered = false;
			for (candidate in moduleIdentities)
				if (candidate.equals(identity)) {
					alreadyRegistered = true;
					break;
				}
			if (!alreadyRegistered)
				moduleIdentities.push(identity);
			identitiesByModulePath.set(modulePath, moduleIdentities);
			noteClassMacroFlags(classDeclaration);
		}
		for (alias in HxModuleDecl.getTypedefs(declaration)) {
			final aliasPos = alias.getPos();
			pendingDeclarations.push({
				declaration: new TyTypeDeclaration({
					canonicalName: classFullNameInModule(packagePath, moduleName, alias.getName()),
					visibility: alias.getVisibility(),
					kind: Alias(alias),
					context: context
				}),
				unicodeOffset: -1,
				rawIndex: aliasPos == null ? -1 : aliasPos.getIndex(),
				order: pendingDeclarations.length
			});
		}
		// Preserve exact source declaration order across classes and typedefs so
		// module-level `using` obeys Haxe 4.3.7 last-declared precedence.
		final resolvedOffsets = [for (entry in pendingDeclarations) entry.unicodeOffset];
		final rawEntries = new Array<Int>();
		for (entryIndex in 0...pendingDeclarations.length)
			if (resolvedOffsets[entryIndex] < 0 && pendingDeclarations[entryIndex].rawIndex >= 0)
				rawEntries.push(entryIndex);
		if (rawEntries.length > 0) {
			final source = parsed.getSource();
			if (source != null && source.length > 0) {
				rawEntries.sort((left, right) -> pendingDeclarations[left].rawIndex - pendingDeclarations[right].rawIndex);
				final cursor = new HxSourceOffsetCursor(source);
				for (entryIndex in rawEntries) {
					final rawIndex = pendingDeclarations[entryIndex].rawIndex;
					resolvedOffsets[entryIndex] = rawIndex <= source.length ? cursor.advance(rawIndex) : rawIndex;
				}
			} else {
				for (entryIndex in rawEntries)
					resolvedOffsets[entryIndex] = pendingDeclarations[entryIndex].rawIndex;
			}
		}
		final orderIndices = [for (entryIndex in 0...pendingDeclarations.length) entryIndex];
		orderIndices.sort((left, right) -> {
			final leftOffset = resolvedOffsets[left];
			final rightOffset = resolvedOffsets[right];
			final leftUnpositioned = leftOffset < 0 ? 1 : 0;
			final rightUnpositioned = rightOffset < 0 ? 1 : 0;
			if (leftUnpositioned != rightUnpositioned)
				return leftUnpositioned - rightUnpositioned;
			if (leftOffset != rightOffset)
				return leftOffset - rightOffset;
			return pendingDeclarations[left].order - pendingDeclarations[right].order;
		});
		for (entryIndex in orderIndices)
			typeDeclarations.add(pendingDeclarations[entryIndex].declaration);
	}

	function identityFromModuleByShortName(modulePath:String, shortName:String, publicOnly:Bool = false):Null<TyNominalTypeId> {
		if (!identitiesByModulePath.exists(modulePath))
			return null;
		for (identity in identitiesByModulePath.get(modulePath)) {
			final canonical = identity.getCanonicalName();
			final dot = canonical.lastIndexOf(".");
			final candidateShort = dot < 0 ? canonical : canonical.substr(dot + 1);
			if (candidateShort == shortName && (!publicOnly || identityIsPublic(identity)))
				return identity;
		}
		return null;
	}

	function identityIsPublic(identity:Null<TyNominalTypeId>):Bool
		return identity != null
			&& visibilityByFullName.exists(identity.getCanonicalName())
			&& visibilityByFullName.get(identity.getCanonicalName()) == HxVisibility.Public;

	/**
		Whether an alias import deliberately withholds a provider's original short
		name from this module. For example, `import model.User as Account` introduces
		`Account`, not `User`. This prevents the compiler's temporary global
		unique-name fallback from silently making `User` visible anyway.
	**/
	static function hidesOriginalNameBehindAlias(raw:String, directives:Array<HxModuleDirective>):Bool {
		if (raw == null || raw.indexOf(".") >= 0 || directives == null)
			return false;
		for (directive in directives) {
			switch (HxModuleDirective.getKind(directive)) {
				case ImportAlias(alias):
					final path = HxModuleDirective.getPath(directive);
					final dot = path.lastIndexOf(".");
					final originalName = dot < 0 ? path : path.substr(dot + 1);
					if (originalName == raw && alias != raw)
						return true;
				case ImportNormal | ImportAll | Using:
			}
		}
		return false;
	}

	/** Prevent the temporary unique-name fallback from widening a type wildcard. **/
	function rawStaticWildcardHidesType(raw:String, directives:Array<HxModuleDirective>):Bool {
		if (raw == null || directives == null)
			return false;
		for (directive in directives)
			if (HxModuleDirective.getKind(directive).match(ImportAll)) {
				final providerPath = HxModuleDirective.getPath(directive);
				if (identityByFullName.exists(providerPath) && identityFromModuleByShortName(providerPath, raw) != null)
					return true;
			}
		return false;
	}

	function resolvedStaticWildcardHidesType(raw:String, directives:Array<TyModuleDirective>):Bool {
		if (raw == null || directives == null)
			return false;
		for (directive in directives)
			if (directive.getKind().match(StaticWildcardImport)) {
				final provider = directive.getSingleProvider();
				final providerInfo = provider == null ? null : getByFullName(provider.getCanonicalName());
				if (providerInfo != null)
					for (moduleType in getByModulePath(providerInfo.getModulePath()))
						if (moduleType.getShortName() == raw)
							return true;
			}
		return false;
	}

	public function getConstrainedAliasUses(modulePath:String):Array<TyResolvedTypeUse.TyConstrainedAliasApplication> {
		if (modulePath == null || !constrainedAliasUsesByModule.exists(modulePath))
			return [];
		return constrainedAliasUsesByModule.get(modulePath).copy();
	}

	function recordConstrainedAliasUses(modulePath:String, resolved:TyResolvedTypeUse):TyType {
		final aliasApps = resolved.getConstrainedAliasApplications();
		if (aliasApps.length > 0) {
			var list = constrainedAliasUsesByModule.get(modulePath);
			if (list == null) {
				list = [];
				constrainedAliasUsesByModule.set(modulePath, list);
			}
			for (entry in aliasApps)
				list.push(entry);
		}
		return resolved.getType();
	}

	function semanticType(hint:String, packagePath:String, moduleName:Null<String>, directives:Array<HxModuleDirective>, typeParams:Array<TyTypeParameterId>,
			?anchor:HxPos):TyType {
		final modulePath = canonicalModulePath(packagePath, moduleName);
		final resolved = resolveTypeUse(TyType.fromHintText(hint), {
			packagePath: packagePath,
			modulePath: modulePath,
			directives: directives,
			filePath: signatureFilePath,
			position: hintPosition(hint, anchor),
			parameters: typeParams
		});
		return recordConstrainedAliasUses(modulePath, resolved);
	}

	function signatureTokenList():Array<HxToken> {
		if (signatureTokens == null)
			signatureTokens = TySourceTokenPosition.tokens(signatureSource);
		return signatureTokens;
	}

	/** Anchor a return hint after the parameter list, so it is not confused with an argument hint. **/
	function returnHintAnchor(functionDeclaration:HxFunctionDecl):HxPos {
		return TySourceTokenPosition.afterParameterList(signatureTokenList(), HxFunctionDecl.getPos(functionDeclaration));
	}

	/**
		Find where a type hint is written, searching forward from its declaration, so
		`static var field:Box<Int>` reports the hint as upstream's message does. Without
		an anchor, or when the hint is not found, the declaration position (or unknown) is used.
	**/
	function hintPosition(hint:String, anchor:Null<HxPos>):HxPos {
		return anchor == null ? HxPos.unknown() : TySourceTokenPosition.typeHint(signatureTokenList(), signatureSource, hint, anchor);
	}

	static function addMethod(primary:StringMap<TyFunSig>, all:StringMap<Array<TyFunSig>>, signature:TyFunSig):Void {
		final name = signature.getName();
		final candidates = all.exists(name) ? all.get(name) : [];
		candidates.push(signature);
		all.set(name, candidates);
		if (!primary.exists(name))
			primary.set(name, signature);
	}

	static function declarationSignatureKey(signature:TyFunSig):String {
		final form = signature.getIsStatic() ? "static" : "instance";
		final optional = signature.getArgOptional();
		final rest = signature.getArgRest();
		final signatureArgs = signature.getArgs();
		final args = [
			for (index in 0...signatureArgs.length) {
				final argumentForm = index < rest.length
					&& rest[index] ? "rest" : (index < optional.length && optional[index] ? "optional" : "required");
				argumentForm + ":" + signatureArgs[index].getSemanticKey();
			}
		].join(",");
		return form + ":" + signature.getName() + "(" + args + ")->" + signature.getReturnType().getSemanticKey();
	}

	static function malformedOperator(filePath:String, position:HxPos, metadata:String):TyperError {
		return new TyperError(filePath, position, "Malformed @:op metadata: " + metadata);
	}

	/**
		Classify one fully parsed `@:op` expression without making its operand a
		semantic key.

		Upstream Haxe 4.3.7 records the unary token and fixity and validates the
		operator declaration against its owning abstract; the placeholder spelling
		inside metadata is not significant (`A` and `a` both occur in the stdlib).
	**/
	static function classifyOperatorExpression(expression:HxExpr, filePath:String, position:HxPos, metadata:String):TyParsedAbstractOperatorMetadata {
		return switch (expression) {
			case EUnop(op, fixity, _):
				{unaryOperator: op, unaryFixity: fixity, binaryOperator: null};
			case EBinop(op, EIdent(_), EIdent(_)) if (HxBinaryOperatorTools.isDeclarableAbstractOperator(op)):
				{unaryOperator: null, unaryFixity: null, binaryOperator: op};
			case EBinop(_, _, _):
				throw malformedOperator(filePath, position, metadata);
			case EField(_, _):
				{
					unaryOperator: null,
					unaryFixity: null,
					binaryOperator: null,
					fieldAccess: true
				};
			case ECall(EIdent(_), []):
				{
					unaryOperator: null,
					unaryFixity: null,
					binaryOperator: null,
					call: true
				};
			case ECall(_, _):
				{unaryOperator: null, unaryFixity: null, binaryOperator: null};
			case EArrayAccess(_, _):
				{unaryOperator: null, unaryFixity: null, binaryOperator: null};
			case EArrayDecl(values) if (values.length == 0):
				{
					unaryOperator: null,
					unaryFixity: null,
					binaryOperator: null,
					indexed: true
				};
			case _:
				throw malformedOperator(filePath, position, metadata);
		};
	}

	/**
		Parse one `@:op` payload through the shared expression parser. Unary and
		binary forms return canonical semantic descriptors. Unsupported array/call
		forms remain deferred, and every other shape fails deterministically.
	**/
	static function parseOperatorMetadata(metadata:String, filePath:String, position:HxPos):Null<TyParsedAbstractOperatorMetadata> {
		var clean = metadata == null ? "" : StringTools.trim(metadata);
		while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
			clean = clean.substr(1);
		final opening = clean.indexOf("(");
		final metadataName = StringTools.trim(opening < 0 ? clean : clean.substr(0, opening));
		if (metadataName == "arrayAccess") {
			if (opening >= 0)
				switch HxParser.parseCompleteExprText(clean) {
					case ECall(EIdent("arrayAccess"), _):
					case _:
						throw malformedOperator(filePath, position, metadata);
				}
			return {
				unaryOperator: null,
				unaryFixity: null,
				binaryOperator: null,
				indexed: true
			};
		}
		if (clean != "op" && !StringTools.startsWith(clean, "op("))
			return null;
		if (clean.length <= 2 || clean.charAt(2) != "(" || !StringTools.endsWith(clean, ")"))
			throw malformedOperator(filePath, position, metadata);
		final payload = StringTools.trim(clean.substring(3, clean.length - 1));
		if (payload.length == 0)
			throw malformedOperator(filePath, position, metadata);

		try {
			return classifyOperatorExpression(HxParser.parseCompleteExprText(payload), filePath, position, metadata);
		} catch (_:HxParseError) {
			throw malformedOperator(filePath, position, metadata);
		}
	}

	/**
		Validate operator declaration shapes and attach canonical catalog entries.

		No overload is selected here, and static/instance form does not imply
		mutation or writeback.
	**/
	/** Whether `type` is `haxe.PosInfos` (normalized anonymous structure or unresolved path). */
	static function isPosInfosType(type:Null<TyType>):Bool {
		if (type == null)
			return false;
		final unwrapped = type.unwrapNull();
		if (unwrapped.isUnresolved()) {
			final path = unwrapped.getUnresolvedPath();
			return path == "PosInfos" || path == "haxe.PosInfos";
		}
		if (!unwrapped.isAnonymous())
			return false;
		final names = unwrapped.getAnonymousFieldNames();
		return names.indexOf("fileName") >= 0 && names.indexOf("lineNumber") >= 0 && names.indexOf("className") >= 0 && names.indexOf("methodName") >= 0;
	}

	/** Number of explicit operand parameters excluding a trailing optional `haxe.PosInfos`. */
	static function operatorExplicitArgCount(signature:TyFunSig):Int {
		final args = signature.getArgs();
		final optional = signature.getArgOptional();
		final rest = signature.getArgRest();
		final last = args.length - 1;
		if (last >= 0
			&& last < optional.length
			&& optional[last]
			&& !(last < rest.length && rest[last])
			&& isPosInfosType(args[last]))
			return last;
		return args.length;
	}

	function catalogOperators(info:TyAbstractInfo, filePath:String, entries:Array<TyAbstractOperatorEntry>):Void {
		for (entry in entries) {
			final declaration = entry.declaration;
			final seenUnary = new StringMap<Bool>();
			final seenBinary = new StringMap<Bool>();
			final explicitArgCount = operatorExplicitArgCount(declaration.getSignature());
			final isInstanceReader = !declaration.getSignature().getIsStatic() && explicitArgCount == 1;
			final isStaticReader = declaration.getSignature().getIsStatic() && explicitArgCount == 2;
			final isMacroContextReader = declaration.getMetadata().indexOf("macro") >= 0
				&& !declaration.hasMacroTargetView()
				&& explicitArgCount == 2;
			if (hasMetadata(declaration.getMetadata(), "resolve") && (isInstanceReader || isStaticReader || isMacroContextReader)) {
				info.setFieldReader(declaration);
				if (declaration.getMetadata().indexOf("macro") >= 0)
					resolveMacroSeen = true;
			}
			for (parsed in entry.operators) {
				if (parsed.call == true)
					info.addCallOperator(declaration);
				if (parsed.indexed == true)
					info.addIndexedDeclaration(declaration);
				// `@:op(a.b) function resolve(name:String):T` and `@:op(a.b) static function resolve(lhs:Self, name:String):T`
				// read an unknown field by name. An instance two-argument form (or static three-argument form)
				// writes one and is not used for reads, except in macro context where an instance macro carries
				// explicit `(ethis:Expr, name:String)`.
				if (parsed.fieldAccess == true && (isInstanceReader || isStaticReader || isMacroContextReader)) {
					info.setFieldReader(declaration);
					if (declaration.getMetadata().indexOf("macro") >= 0)
						resolveMacroSeen = true;
				}
				if (parsed.unaryOperator != null && parsed.unaryFixity != null) {
					final key = HxUnaryOperatorTools.sourceToken(parsed.unaryOperator)
						+ "|"
						+ (parsed.unaryFixity == HxUnaryFixity.Prefix ? "prefix" : "postfix");
					if (seenUnary.exists(key))
						throw new TyperError(filePath, declaration.getPosition(),
							"Duplicate unary @:op metadata on declaration " + declaration.getIdentity().getCanonicalKey());
					seenUnary.set(key, true);

					final signature = declaration.getSignature();
					final args = signature.getArgs();
					var operandType:TyType;
					if (signature.getIsStatic()) {
						final optional = signature.getArgOptional();
						final rest = signature.getArgRest();
						if (args.length != 1 || (optional.length > 0 && optional[0]) || (rest.length > 0 && rest[0]))
							throw new TyperError(filePath, declaration.getPosition(),
								"Unary static @:op declaration requires exactly one explicit argument: " + declaration.getIdentity().getCanonicalKey());
						operandType = args[0];
					} else {
						if (args.length != 0)
							throw new TyperError(filePath, declaration.getPosition(),
								"Unary instance @:op declaration requires no explicit arguments: " + declaration.getIdentity().getCanonicalKey());
						final appliedArgs = [for (parameter in info.getTypeParameterIds()) TyType.typeParameter(parameter)];
						operandType = TyType.nominal(info.getIdentity(), appliedArgs);
					}

					final operandIdentity = operandType.getNominalIdentity();
					if (operandIdentity == null || !operandIdentity.equals(info.getIdentity()))
						throw new TyperError(filePath, declaration.getPosition(),
							"Unary @:op operand must retain owning abstract type "
							+ info.getIdentity().getCanonicalName()
							+ ": "
							+ declaration.getIdentity().getCanonicalKey());
					info.addUnaryOperator(new TyAbstractOperatorInfo(parsed.unaryOperator, parsed.unaryFixity, declaration, operandType,
						signature.getReturnType()));
				}

				if (parsed.binaryOperator != null) {
					final op = parsed.binaryOperator;
					if (seenBinary.exists(op))
						throw new TyperError(filePath, declaration.getPosition(),
							"Duplicate binary @:op metadata on declaration " + declaration.getIdentity().getCanonicalKey());
					seenBinary.set(op, true);
					final signature = declaration.getSignature();
					final args = signature.getArgs();
					final optional = signature.getArgOptional();
					final rest = signature.getArgRest();
					final effectiveCount = operatorExplicitArgCount(signature);
					for (index in 0...effectiveCount)
						if ((index < optional.length && optional[index]) || (index < rest.length && rest[index]))
							throw new TyperError(filePath, declaration.getPosition(),
								"Binary @:op declaration cannot use optional or rest arguments: " + declaration.getIdentity().getCanonicalKey());

					var leftType:TyType;
					var rightType:TyType;
					if (signature.getIsStatic()) {
						if (effectiveCount != 2)
							throw new TyperError(filePath, declaration.getPosition(),
								"Binary static @:op declaration requires exactly two explicit arguments: " + declaration.getIdentity().getCanonicalKey());
						leftType = args[0];
						rightType = args[1];
					} else {
						if (effectiveCount != 1)
							throw new TyperError(filePath, declaration.getPosition(),
								"Binary instance @:op declaration requires exactly one explicit argument: " + declaration.getIdentity().getCanonicalKey());
						final appliedArgs = [for (parameter in info.getTypeParameterIds()) TyType.typeParameter(parameter)];
						leftType = TyType.nominal(info.getIdentity(), appliedArgs);
						rightType = args[0];
					}

					final leftIdentity = leftType.getNominalIdentity();
					final rightIdentity = rightType.getNominalIdentity();
					final ownsLeft = leftIdentity != null && leftIdentity.equals(info.getIdentity());
					final ownsRight = rightIdentity != null && rightIdentity.equals(info.getIdentity());
					if (!ownsLeft && !ownsRight)
						throw new TyperError(filePath, declaration.getPosition(),
							"Binary @:op declaration must retain owning abstract type "
							+ info.getIdentity().getCanonicalName()
							+ " in one operand: "
							+ declaration.getIdentity().getCanonicalKey());
					info.addBinaryOperator(new TyAbstractBinaryOperatorInfo(op, declaration, leftType, rightType, signature.getReturnType(),
						hasMetadata(declaration.getMetadata(), "commutative")));
				}
			}
		}
	}

	/** Build resolved fields, signatures, declaration records, and abstract catalog entries for one registered module. **/
	function indexModule(module:ResolvedModule, macroContext:Null<MacroCompilationContext>):Void {
		if (module == null || ResolvedModule.getParsed(module) == null)
			return;
		final parsedModule = ResolvedModule.getParsed(module);
		final moduleDeclaration = parsedModule.getDecl();
		final packagePath = HxModuleDecl.getPackagePath(moduleDeclaration);
		final moduleName = expectedModuleNameFromFile(ResolvedModule.getFilePath(module));
		// A signature hint such as `static var field:Box<Int>` reports this file.
		signatureFilePath = ResolvedModule.getFilePath(module);
		signatureSource = parsedModule.getSource() == null ? "" : parsedModule.getSource();
		signatureTokens = null;
		final semanticModulePath = canonicalModulePath(packagePath, moduleName);
		final directives = HxModuleDecl.getDirectives(moduleDeclaration);
		final completed = new Array<{source:HxClassDecl, info:TyNominalInfo}>();

		for (classDeclaration in HxModuleDecl.getClasses(moduleDeclaration)) {
			final info = indexSingleClass(module, classDeclaration, packagePath, moduleName, semanticModulePath, directives, macroContext);
			if (info != null)
				completed.push({source: classDeclaration, info: info});
		}
		for (entry in completed) {
			addNominal(entry.info);
			bySourceClass.set(entry.source, entry.info);
		}
	}

	/** Build resolved fields, methods, properties, and operators for one class, interface, or abstract. **/
	function indexSingleClass(module:ResolvedModule, classDeclaration:HxClassDecl, packagePath:String, moduleName:String, semanticModulePath:String,
			directives:Array<HxModuleDirective>, macroContext:Null<MacroCompilationContext>):Null<TyNominalInfo> {
		final shortName = HxClassDecl.getName(classDeclaration);
		if (shortName == null || shortName.length == 0)
			return null;
		final fullName = classFullNameInModule(packagePath, moduleName, shortName);
		final identity = registerIdentity(fullName);
		final classMetadata = HxClassDecl.getMetadata(classDeclaration);
		final suppressSelf = genericBuildMetadataByFullName.exists(fullName);
		if (suppressSelf)
			suppressedGenericBuildTargets.push(fullName);
		try {
			final result = indexSingleClassBody(module, classDeclaration, packagePath, moduleName, semanticModulePath, directives, macroContext, shortName,
				fullName, identity, classMetadata);
			if (suppressSelf)
				suppressedGenericBuildTargets.pop();
			return result;
		} catch (error:TyperError) {
			if (suppressSelf)
				suppressedGenericBuildTargets.pop();
			throw error;
		} catch (error:String) {
			if (suppressSelf)
				suppressedGenericBuildTargets.pop();
			throw error;
		} catch (error:haxe.Exception) {
			if (suppressSelf)
				suppressedGenericBuildTargets.pop();
			throw error;
		}
	}

	function indexSingleClassBody(module:ResolvedModule, classDeclaration:HxClassDecl, packagePath:String, moduleName:String, semanticModulePath:String,
			directives:Array<HxModuleDirective>, macroContext:Null<MacroCompilationContext>, shortName:String, fullName:String, identity:TyNominalTypeId,
			classMetadata:Array<String>):Null<TyNominalInfo> {
		if (Lambda.exists(classMetadata, isBuildMacroMetadata))
			buildMacroSeen = true;
		final declaredUsing = usingPaths(classMetadata);
		if (declaredUsing.length > 0)
			typeUsing.set(fullName, {
				paths: declaredUsing,
				context: {
					packagePath: packagePath,
					modulePath: semanticModulePath,
					directives: directives,
					filePath: ResolvedModule.getFilePath(module),
					position: HxPos.unknown(),
					parameters: []
				}
			});
		final params = typeParameters(classMetadata);
		final parameterIds = [
			for (index in 0...params.length)
				TyTypeParameterId.nominal(identity, index, params[index])
		];
		final isEnum = HxClassDecl.getEnumDeclaration(classDeclaration) != null;
		final sourceParameters = HxClassDecl.getTypeParameters(classDeclaration);
		for (ordinal in 0...sourceParameters.length) {
			final parameter = sourceParameters[ordinal];
			if (ordinal >= parameterIds.length || parameterIds[ordinal].getName() != parameter.name)
				throw "parsed class parameters differ from indexed binder identities";
			final key = parameterIds[ordinal].getCanonicalKey();
			parameterBounds.set(key, [
				for (bound in HxTypeSyntax.constraintMembers(parameter.constraints))
					recordConstrainedAliasUses(semanticModulePath, typeUseResolver.resolveParsed(bound, {
						packagePath: packagePath,
						modulePath: semanticModulePath,
						directives: directives,
						filePath: ResolvedModule.getFilePath(module),
						position: bound.getPos(),
						parameters: parameterIds
					}, key))
			]);
		}

		final fields = new StringMap<TyFieldInfo>();
		final enumMembers = new Array<TyEnumAbstractDomain.TyEnumAbstractMember>();
		final properties = new StringMap<TyPropertyInfo>();
		final classFields = HxClassDecl.getFields(classDeclaration);
		final isEnumAbstract = hasMetadata(classMetadata, "__hxhx_enum_abstract");
		final enumConstants = isEnumAbstract ? new TyEnumAbstractConstants(identity,
			semanticType(metadataValue(classMetadata, "__hxhx_abstract_underlying"), packagePath, moduleName, directives, parameterIds), classFields, this,
			ResolvedModule.getFilePath(module), semanticModulePath, packagePath, directives) : null;
		final declaredFieldTypes = new StringMap<TyType>();
		for (field in classFields) {
			// Enum values have the abstract's identity even when their initializer
			// is a backing literal. This lets member/operator resolution select the
			// abstract declaration before a target erases the value representation.
			final isEnumValue = isEnumAbstract && hasMetadata(HxFieldDecl.getMetadata(field), "__hxhx_enum_abstract_value");
			final fieldType = isEnumValue ? TyType.nominal(identity,
				[for (parameter in parameterIds) TyType.typeParameter(parameter)]) : semanticType(HxFieldDecl.getTypeHint(field), packagePath, moduleName,
					directives, parameterIds, HxFieldDecl.getPos(field));
			declaredFieldTypes.set(HxFieldDecl.getName(field), fieldType);
		}
		final inlineConstants = new TyInlineFieldConstants(identity, classFields, declaredFieldTypes);
		for (field in classFields) {
			final fieldMetadata = HxFieldDecl.getMetadata(field);
			final isEnumValue = isEnumAbstract && hasMetadata(fieldMetadata, "__hxhx_enum_abstract_value");
			final isInline = hasMetadata(fieldMetadata, "inline");
			final fieldName = HxFieldDecl.getName(field);
			final fieldType = declaredFieldTypes.get(fieldName);
			final fieldConstant = isEnumValue ? TyFieldConstant.deferredEnumValue(identity.getCanonicalName() + "." + fieldName,
				() -> enumConstants.resolveKind(fieldName)) : (HxFieldDecl.getIsStatic(field)
					&& isInline ? inlineConstants.resolve(fieldName) : null);
			fields.set(fieldName,
				new TyFieldInfo(identity, semanticModulePath, fieldName, fieldType, HxFieldDecl.getIsStatic(field),
					HxFieldDecl.getVisibility(field) == HxVisibility.Public, HxFieldDecl.getIsFinal(field),
					isInline, HxFieldDecl.getInit(field) != null || StringTools.trim(HxFieldDecl.getInitText(field))
					.length > 0,
					hasMetadata(fieldMetadata, "noImportGlobal"), HxFieldDecl.getPropertyGet(field), HxFieldDecl.getPropertySet(field), fieldConstant,
					hasMetadata(fieldMetadata, "isVar"), TyNominalInfo.parseAllowTargets(fieldMetadata), HxFieldDecl.getIsModuleLevel(field)));
			fieldInitializerTypes.register(fields.get(fieldName), field);
			if (isEnumValue)
				enumMembers.push({field: fields.get(fieldName), position: HxFieldDecl.getPos(field)});
			final getter = HxFieldDecl.getPropertyGet(field);
			final setter = HxFieldDecl.getPropertySet(field);
			if (getter.length > 0 || setter.length > 0)
				properties.set(fieldName, new TyPropertyInfo(fieldName, fieldType, HxFieldDecl.getIsStatic(field), getter, setter));
		}

		final statics = new StringMap<TyFunSig>();
		final instances = new StringMap<TyFunSig>();
		final staticLists = new StringMap<Array<TyFunSig>>();
		final instanceLists = new StringMap<Array<TyFunSig>>();
		final declarations = new Array<TyDeclarationInfo>();
		final signatureOccurrences = new StringMap<Int>();
		final methodOccurrences = new StringMap<Int>();

		final isAbstract = classMetadata.indexOf("__hxhx_abstract") >= 0;
		final underlyingHint = isAbstract ? metadataValue(classMetadata, "__hxhx_abstract_underlying") : null;
		final underlying = underlyingHint == null ? TyType.unknown() : semanticType(underlyingHint, packagePath, moduleName, directives, parameterIds);
		final operatorEntries = new Array<TyAbstractOperatorEntry>();
		final implementationDeclarations = new haxe.ds.ObjectMap<HxFunctionDecl, TyDeclarationInfo>();
		for (entry in HxOverloadDeclarations.forClass(classDeclaration, ResolvedModule.getFilePath(module))) {
			final functionDeclaration = entry.declaration;
			final functionName = HxFunctionDecl.getName(functionDeclaration);
			final isStatic = HxFunctionDecl.getIsStatic(functionDeclaration);
			final functionMetadata = HxFunctionDecl.getMetadata(functionDeclaration);
			final operators = isAbstract ? new Array<TyParsedAbstractOperatorMetadata>() : null;
			var hasBinaryOperator = false;
			if (operators != null)
				for (metadata in functionMetadata) {
					final parsed = parseOperatorMetadata(metadata, signatureFilePath, HxFunctionDecl.getPos(functionDeclaration));
					if (parsed == null)
						continue;
					operators.push(parsed);
					if (parsed.binaryOperator != null)
						hasBinaryOperator = true;
				}
			final methodOccurrenceKey = (isStatic ? "static|" : "instance|") + functionName;
			final methodOccurrence = methodOccurrences.exists(methodOccurrenceKey) ? methodOccurrences.get(methodOccurrenceKey) : 0;
			methodOccurrences.set(methodOccurrenceKey, methodOccurrence + 1);
			final methodParameterNames = HxFunctionTypeParamMetadata.typeParamNames(functionMetadata);
			final methodParameterIds = [
				for (index in 0...methodParameterNames.length)
					TyTypeParameterId.method(identity, isStatic, functionName, methodOccurrence, index, methodParameterNames[index])
			];
			final functionParams = parameterIds.concat(methodParameterIds);
			final isEnumConstructor = isEnum && isStatic && !StringTools.startsWith(functionName, "__hx_");
			final writtenConstraints = HxFunctionTypeParamMetadata.constraints(functionMetadata);
			final resolvedConstraints = new StringMap<Array<TyType>>();
			for (parameter in methodParameterIds)
				if (writtenConstraints.exists(parameter.getName()))
					resolvedConstraints.set(parameter.getCanonicalKey(), [
						for (hint in HxFunctionTypeParamMetadata.constraintHints(writtenConstraints.get(parameter.getName())))
							semanticType(hint, packagePath, moduleName, directives, functionParams)
					]);
			// Enum payload constructors instantiate their owning enum's binders
			// per call. They retain those exact identities and declared bounds.
			if (isEnumConstructor)
				for (parameter in parameterIds) {
					final key = parameter.getCanonicalKey();
					if (parameterBounds.exists(key))
						resolvedConstraints.set(key, parameterBounds.get(key).copy());
				}
			for (key => bounds in resolvedConstraints)
				parameterBounds.set(key, bounds.copy());
			// A target compile sees a macro function through its target view (`TyMacroTargetView`):
			// that is the signature it types and selects; calls keep the written one.
			final isMacroMethod = HxFunctionDecl.getMetadata(functionDeclaration).indexOf("macro") >= 0;
			final typesMacroBody = macroContext != null
				&& macroContext.typesMacroBodies(ResolvedModule.getModulePath(module), ResolvedModule.getFilePath(module));
			final targetView = macroContext != null
				&& !typesMacroBody
				&& TyMacroTargetView.applies(functionDeclaration, shortName, ResolvedModule.getFilePath(module), macroContext);
			final effectiveStatic = isStatic || (isMacroMethod && typesMacroBody);
			if (isMacroMethod && !isStatic)
				instanceMacroNames.set(functionName, true);
			function signatureOf(fn:HxFunctionDecl, rejectsPosInfos:Bool, rewriteMacroContextHints:Bool, signatureIsStatic:Bool):TyFunSig {
				final args = new Array<TyType>();
				final argNames = new Array<String>();
				final argOptional = new Array<Bool>();
				final argRest = new Array<Bool>();
				// Each argument hint is searched after the previous one, so `(a:Box<Int>, b:Box<Int>)` points at b's own hint.
				var argumentAnchor = HxFunctionDecl.getPos(fn);
				final written = HxFunctionDecl.getArgs(fn);
				// A declared property supplies the missing input type before the
				// setter body is typed, including member calls on that input.
				final setter = written.length == 1
					&& StringTools.startsWith(functionName, "set_") ? properties.get(functionName.substr(4)) : null;
				for (argumentIndex in 0...written.length) {
					final argument = written[argumentIndex];
					argNames.push(HxFunctionArg.getName(argument));
					final hint = HxFunctionArg.getTypeHint(argument);
					final position = hintPosition(hint, argumentAnchor);
					// An instance macro's first argument receives `this` and is not part of its target view.
					if (rejectsPosInfos && (isStatic || argumentIndex > 0) && TyMacroTargetView.rejectsTypeHint(hint))
						throw new TyperError(signatureFilePath, position, TyMacroTargetView.POS_INFOS_ERROR);
					// Omission is allowed by a default as well as by ?. The declared value type stays unchanged.
					final defaultValue = HxFunctionArg.getDefaultValue(argument);
					final hasDefault = switch (defaultValue) {
						case Default(_): true;
						case NoDefault: false;
					};
					final isOptional = HxFunctionArg.getIsOptional(argument) || hasDefault;
					final isRest = HxFunctionArg.getIsRest(argument);
					final trimmedHint = hint == null ? "" : StringTools.trim(hint);
					// Upstream Haxe 4.3.7 types omitted macro parameter annotations (except those with
					// non-Expr constant defaults such as `label = "hi"`) and `ExprOf<T>` hints as
					// `haxe.macro.Expr` in macro context (`typeloadFields.ml`, lines 1319-1320).
					final effectiveHint = if (!rewriteMacroContextHints) {
						hint;
					} else if (trimmedHint.length == 0) {
						!isRest
						&& macroOmittedHintDefaultsToExpr(defaultValue) ? "haxe.macro.Expr" : hint;
					} else {
						rewriteMacroContextExprOfHint(trimmedHint);
					};
					if (setter != null
						&& setter.hasExplicitSetter()
						&& setter.getIsStatic() == signatureIsStatic
						&& trimmedHint.length == 0)
						args.push(setter.getType());
						// The implicit receiver of an instance operator supplies the
					// type of an omitted right operand, including in the method body.
					else if (hasBinaryOperator && !signatureIsStatic && !isMacroMethod && argumentIndex == 0 && trimmedHint.length == 0)
						args.push(underlying);
					else
						args.push(semanticType(effectiveHint, packagePath, moduleName, directives, functionParams, position));
					// A root-only index has no provider for the canonical caller record.
					final parameter = args[argumentIndex];
					if (!isMacroMethod
						&& parameter.isUnresolved()
						&& parameter.getUnresolvedPath() == "haxe.PosInfos"
						&& parameter.getTypeArguments().length == 0)
						args[argumentIndex] = TyConversionPosition.literalType();
					if (position.getIndex() >= 0)
						argumentAnchor = new HxPos(position.getIndex() + 1, position.getLine(), position.getColumn() + 1);
					argOptional.push(isOptional);
					argRest.push(isRest);
				}
				final rawReturnHint = HxFunctionDecl.getReturnTypeHint(fn);
				if (rejectsPosInfos && TyMacroTargetView.rejectsTypeHint(rawReturnHint))
					throw new TyperError(signatureFilePath, hintPosition(rawReturnHint, returnHintAnchor(fn)), TyMacroTargetView.POS_INFOS_ERROR);
				final effectiveReturnHint = rewriteMacroContextHints
					&& rawReturnHint != null
					&& StringTools.trim(rawReturnHint).length > 0 ? rewriteMacroContextExprOfHint(StringTools.trim(rawReturnHint)) : rawReturnHint;
				final returnType = functionName == "new" ? TyType.nominal(identity,
					[for (parameter in parameterIds) TyType.typeParameter(parameter)]) : semanticType(effectiveReturnHint, packagePath, moduleName,
						directives, functionParams, returnHintAnchor(fn));
				return new TyFunSig(functionName, signatureIsStatic, argNames, args, argOptional, argRest, returnType, HxFunctionDecl.getPos(fn));
			}
			final writtenSignature = signatureOf(functionDeclaration, targetView, isMacroMethod && typesMacroBody, effectiveStatic);
			final signature = targetView ? signatureOf(TyMacroTargetView.declaration(functionDeclaration), false, false, isStatic) : writtenSignature;
			// In macro context (`effectiveStatic`), instance macro methods are indexed as static
			// functions receiving `ethis` explicitly; target compiles keep `signature` under
			// `instances` with `TyMacroTargetView` stripping `ethis`.
			if (effectiveStatic)
				addMethod(statics, staticLists, signature)
			else
				addMethod(instances, instanceLists, signature);

			// The identity names the written declaration, so it is the same in macro and target compiles.
			final signatureKey = (HxFunctionDecl.getIsModuleLevel(functionDeclaration) ? "module:" : "") + declarationSignatureKey(writtenSignature);
			final occurrence = signatureOccurrences.exists(signatureKey) ? signatureOccurrences.get(signatureKey) : 0;
			signatureOccurrences.set(signatureKey, occurrence + 1);
			final declarationId = new TyDeclarationId(identity.getCanonicalName() + "#" + signatureKey + "#" + occurrence);
			final declarationInfo = new TyDeclarationInfo(declarationId, identity, signature, functionMetadata, functionDeclaration,
				HxFunctionDecl.getPos(functionDeclaration), hasMetadata(functionMetadata, "inline"),
				HxFunctionDecl.getVisibility(functionDeclaration) == HxVisibility.Public, semanticModulePath, resolvedConstraints, isEnumConstructor,
				isEnumConstructor ? functionParams : methodParameterIds,
				entry.implementation == functionDeclaration ? null : implementationDeclarations.get(entry.implementation),
				targetView ? writtenSignature : null);
			if (entry.implementation != functionDeclaration && declarationInfo.getImplementation() == declarationInfo)
				throw "overload signature lost its primary implementation declaration";
			declarations.push(declarationInfo);
			if (operators != null)
				operatorEntries.push({declaration: declarationInfo, operators: operators});
			if (entry.implementation == functionDeclaration)
				implementationDeclarations.set(functionDeclaration, declarationInfo);
		}

		if (isAbstract) {
			final implicitFromTypes = [
				for (hint in metadataValues(classMetadata, "__hxhx_abstract_from"))
					semanticType(hint, packagePath, moduleName, directives, parameterIds)
			];
			final implicitToTypes = [
				for (hint in metadataValues(classMetadata, "__hxhx_abstract_to"))
					semanticType(hint, packagePath, moduleName, directives, parameterIds)
			];
			final forwardPolicy = forwardingPolicy(classMetadata, "forward");
			final forwardStaticsPolicy = forwardingPolicy(classMetadata, "forwardStatics");
			final abstractInfo = new TyAbstractInfo(identity, shortName, semanticModulePath, fields, properties, statics, instances, staticLists,
				instanceLists, declarations, underlying, parameterIds, implicitFromTypes, implicitToTypes, HxClassDecl.getVisibility(classDeclaration), {
					enumDomain: enumConstants == null ? null : new TyEnumAbstractDomain(identity, enumMembers),
					multiType: TyMultiTypePolicy.fromMetadata(classMetadata, parameterIds),
					coreType: hasMetadata(classMetadata, "coreType"),
					transitive: hasMetadata(classMetadata, "transitive"),
					callable: hasMetadata(classMetadata, "callable"),
					arrayAccessForwarded: hasMetadata(classMetadata, "arrayAccess"),
					forwarding: forwardPolicy.forwarding,
					forwardedFields: forwardPolicy.forwardedFields,
					forwardingStatics: forwardStaticsPolicy.forwarding,
					forwardedStaticFields: forwardStaticsPolicy.forwardedFields,
					allowTargets: TyNominalInfo.parseAllowTargets(classMetadata)
				});
			catalogOperators(abstractInfo, ResolvedModule.getFilePath(module), operatorEntries);
			final indexed = abstractInfo.getIndexedDeclarations();
			for (method in declarations) {
				final metadata = method.getMetadata();
				final conversion = hasMetadata(metadata, "from")
					|| (hasMetadata(metadata, "to") && abstractInfo.getMultiTypePolicy() == null);
				if (TyMacroCallSignature.isMacro(method) || (!conversion && indexed.indexOf(method) < 0))
					continue;
				method.hasCallerPosition = TyConversionPosition.check(this, method, conversion, {
					packagePath: packagePath,
					modulePath: semanticModulePath,
					directives: directives,
					filePath: ResolvedModule.getFilePath(module),
					position: method.getPosition(),
					parameters: parameterIds.concat(method.getTypeParameterIds())
				});
			}
			final info:TyNominalInfo = abstractInfo;
			return info;
		}
		final extendsPath = HxClassDecl.getExtendsPath(classDeclaration);
		final superType = extendsPath == null
			|| StringTools.trim(extendsPath).length == 0 ? null : semanticType(extendsPath, packagePath, moduleName, directives, parameterIds);
		final isInterface = HxClassDecl.getIsInterface(classDeclaration);
		final interfacePaths = isInterface ? HxClassDecl.getInterfaceExtendsPaths(classDeclaration) : HxClassDecl.getImplementsPaths(classDeclaration);
		final interfaceTypes = [
			for (path in interfacePaths)
				semanticType(path, packagePath, moduleName, directives, parameterIds)
		];
		final classInfo:TyNominalInfo = new TyClassInfo(identity, shortName, semanticModulePath, fields, properties, statics, instances, staticLists,
			instanceLists, declarations, HxClassDecl.getVisibility(classDeclaration), isEnum, superType, parameterIds, {
				isInterface: isInterface,
				types: interfaceTypes
			}, HxClassDecl.getIsExtern(classDeclaration),
			HxClassDecl.getEnumDeclaration(classDeclaration), classMetadata);
		return classInfo;
	}

	/** Whether a build macro can change this declaration's members. **/
	public function declarationUsesBuildMacro(fullName:String):Bool {
		final declaration = typeDeclarations.get(fullName);
		return declaration != null && declaration.getUsesBuildMacro();
	}

	/** Register and publish one complete module. Loaders register dependency headers first. */
	public function addResolvedModule(module:ResolvedModule):Void {
		addResolvedModules([module]);
	}

	/** Register all declaration headers before any dependent signature is constructed. */
	public function registerResolvedModules(modules:Array<ResolvedModule>):Void {
		for (module in modules)
			registerModuleIdentities(module);
	}

	/**
		Publish signatures once, after the loader has prepared declaration dependencies.

		`macroContext` is the request's macro compilation context. Where it does not type a module's
		macro bodies, that module's macro functions get their target view (`TyMacroTargetView`).
		Without it, every declaration keeps its written signature.
	**/
	public function publishResolvedModule(module:ResolvedModule, ?macroContext:MacroCompilationContext):Void {
		final modulePath = canonicalModulePath(HxModuleDecl.getPackagePath(module.parsed.getDecl()), expectedModuleNameFromFile(module.filePath));
		if (publishedModules.exists(modulePath))
			return;
		if (!registeredModules.exists(modulePath))
			throw "signature publication requires registered module headers: " + modulePath;
		constrainedAliasUsesByModule.remove(modulePath);
		for (alias in HxModuleDecl.getTypedefs(module.parsed.getDecl())) {
			final declaration = typeDeclarations.get(classFullNameInModule(HxModuleDecl.getPackagePath(module.parsed.getDecl()),
				expectedModuleNameFromFile(module.filePath), alias.getName()));
			typeUseResolver.validateDeclaration(declaration);
			final aliasContext = declaration.getContext();
			final aliasParameterIds = declaration.getParameterIds();
			final aliasSourceParams = alias.getParameters();
			for (ordinal in 0...aliasSourceParams.length) {
				final key = aliasParameterIds[ordinal].getCanonicalKey();
				parameterBounds.set(key, [
					for (bound in HxTypeSyntax.constraintMembers(aliasSourceParams[ordinal].constraints))
						recordConstrainedAliasUses(modulePath, typeUseResolver.resolveParsed(bound, {
							packagePath: aliasContext.packagePath,
							modulePath: aliasContext.modulePath,
							directives: aliasContext.directives,
							filePath: aliasContext.filePath,
							position: bound.getPos(),
							parameters: aliasParameterIds
						}, key))
				]);
			}
		}
		indexModule(module, macroContext);
		publishedModules.set(modulePath, true);
	}

	/**
		Publish a temporary class, interface, or abstract header before `@:build` / `@:autoBuild`
		macros run on `module`.

		Why
		- Build macros such as `utest.utils.TestBuilder.build()` call `Context.getLocalClass().get()`
		  before `module`'s final signatures exist, reading `cls.isInterface`, `cls.pos`, `cls.meta`,
		  `cls.params`, `cls.superClass` (and the already-published parent's fields), and
		  `cls.interfaces`.
		- Publishing a header-only `TyClassInfo` (empty fields and methods) makes `Context.getLocalClass`
		  and sibling-type lookups work without marking `module` as finally published in
		  `publishedModules`. The final `publishResolvedModule(updated, macroContext)` call later
		  replaces this temporary header with the complete post-build `TyClassInfo`.
	**/
	public function publishPreBuildClassHeader(module:ResolvedModule, classDecl:HxClassDecl):Void {
		if (module == null || classDecl == null || ResolvedModule.getParsed(module) == null)
			return;
		final parsedModule = ResolvedModule.getParsed(module);
		final moduleDeclaration = parsedModule.getDecl();
		final packagePath = HxModuleDecl.getPackagePath(moduleDeclaration);
		final filePath = ResolvedModule.getFilePath(module);
		final moduleName = expectedModuleNameFromFile(filePath);
		final semanticModulePath = canonicalModulePath(packagePath, moduleName);
		if (publishedModules.exists(semanticModulePath))
			return;
		if (!registeredModules.exists(semanticModulePath))
			throw "pre-build class header publication requires registered module headers: " + semanticModulePath;
		final shortName = HxClassDecl.getName(classDecl);
		if (shortName == null || shortName.length == 0)
			return;

		signatureFilePath = filePath;
		signatureSource = parsedModule.getSource() == null ? "" : parsedModule.getSource();
		signatureTokens = null;

		final directives = HxModuleDecl.getDirectives(moduleDeclaration);
		final fullName = classFullNameInModule(packagePath, moduleName, shortName);
		final identity = registerIdentity(fullName);
		final classMetadata = HxClassDecl.getMetadata(classDecl);
		final suppressSelf = genericBuildMetadataByFullName.exists(fullName);
		if (suppressSelf)
			suppressedGenericBuildTargets.push(fullName);
		try {
			publishPreBuildClassHeaderBody(module, classDecl, packagePath, filePath, moduleName, semanticModulePath, shortName, directives, fullName,
				identity, classMetadata);
			if (suppressSelf)
				suppressedGenericBuildTargets.pop();
		} catch (error:TyperError) {
			if (suppressSelf)
				suppressedGenericBuildTargets.pop();
			throw error;
		} catch (error:String) {
			if (suppressSelf)
				suppressedGenericBuildTargets.pop();
			throw error;
		} catch (error:haxe.Exception) {
			if (suppressSelf)
				suppressedGenericBuildTargets.pop();
			throw error;
		}
	}

	function publishPreBuildClassHeaderBody(module:ResolvedModule, classDecl:HxClassDecl, packagePath:String, filePath:String, moduleName:String,
			semanticModulePath:String, shortName:String, directives:Array<HxModuleDirective>, fullName:String, identity:TyNominalTypeId,
			classMetadata:Array<String>):Void {
		final params = typeParameters(classMetadata);
		final parameterIds = [
			for (index in 0...params.length)
				TyTypeParameterId.nominal(identity, index, params[index])
		];
		final sourceParameters = HxClassDecl.getTypeParameters(classDecl);
		for (ordinal in 0...sourceParameters.length) {
			final parameter = sourceParameters[ordinal];
			if (ordinal >= parameterIds.length || parameterIds[ordinal].getName() != parameter.name)
				throw "parsed class parameters differ from indexed binder identities";
			final key = parameterIds[ordinal].getCanonicalKey();
			parameterBounds.set(key, [
				for (bound in HxTypeSyntax.constraintMembers(parameter.constraints))
					recordConstrainedAliasUses(semanticModulePath, typeUseResolver.resolveParsed(bound, {
						packagePath: packagePath,
						modulePath: semanticModulePath,
						directives: directives,
						filePath: filePath,
						position: bound.getPos(),
						parameters: parameterIds
					}, key))
			]);
		}

		final emptyFields = new StringMap<TyFieldInfo>();
		final emptyProperties = new StringMap<TyPropertyInfo>();
		final emptyStatics = new StringMap<TyFunSig>();
		final emptyInstances = new StringMap<TyFunSig>();
		final emptyStaticLists = new StringMap<Array<TyFunSig>>();
		final emptyInstanceLists = new StringMap<Array<TyFunSig>>();
		final emptyDeclarations = new Array<TyDeclarationInfo>();

		if (classMetadata.indexOf("__hxhx_abstract") >= 0) {
			final underlyingHint = metadataValue(classMetadata, "__hxhx_abstract_underlying");
			final underlying = semanticType(underlyingHint == null ? "" : underlyingHint, packagePath, moduleName, directives, parameterIds);
			final implicitFromTypes = [
				for (hint in metadataValues(classMetadata, "__hxhx_abstract_from"))
					semanticType(hint, packagePath, moduleName, directives, parameterIds)
			];
			final implicitToTypes = [
				for (hint in metadataValues(classMetadata, "__hxhx_abstract_to"))
					semanticType(hint, packagePath, moduleName, directives, parameterIds)
			];
			final forwardPolicy = forwardingPolicy(classMetadata, "forward");
			final forwardStaticsPolicy = forwardingPolicy(classMetadata, "forwardStatics");
			final info:TyNominalInfo = new TyAbstractInfo(identity, shortName, semanticModulePath, emptyFields, emptyProperties, emptyStatics, emptyInstances,
				emptyStaticLists, emptyInstanceLists, emptyDeclarations, underlying, parameterIds, implicitFromTypes, implicitToTypes,
				HxClassDecl.getVisibility(classDecl), {
					enumDomain: null,
					multiType: TyMultiTypePolicy.fromMetadata(classMetadata, parameterIds),
					coreType: hasMetadata(classMetadata, "coreType"),
					transitive: hasMetadata(classMetadata, "transitive"),
					callable: hasMetadata(classMetadata, "callable"),
					arrayAccessForwarded: hasMetadata(classMetadata, "arrayAccess"),
					forwarding: forwardPolicy.forwarding,
					forwardedFields: forwardPolicy.forwardedFields,
					forwardingStatics: forwardStaticsPolicy.forwarding,
					forwardedStaticFields: forwardStaticsPolicy.forwardedFields,
					allowTargets: TyNominalInfo.parseAllowTargets(classMetadata)
				});
			addNominal(info);
			bySourceClass.set(classDecl, info);
		} else {
			final extendsPath = HxClassDecl.getExtendsPath(classDecl);
			final superType = extendsPath == null
				|| StringTools.trim(extendsPath).length == 0 ? null : semanticType(extendsPath, packagePath, moduleName, directives, parameterIds);
			final isInterface = HxClassDecl.getIsInterface(classDecl);
			final interfacePaths = isInterface ? HxClassDecl.getInterfaceExtendsPaths(classDecl) : HxClassDecl.getImplementsPaths(classDecl);
			final interfaceTypes = [
				for (path in interfacePaths)
					semanticType(path, packagePath, moduleName, directives, parameterIds)
			];
			final isEnum = HxClassDecl.getEnumDeclaration(classDecl) != null;
			final info:TyNominalInfo = new TyClassInfo(identity, shortName, semanticModulePath, emptyFields, emptyProperties, emptyStatics, emptyInstances,
				emptyStaticLists, emptyInstanceLists, emptyDeclarations, HxClassDecl.getVisibility(classDecl), isEnum, superType, parameterIds, {
					isInterface: isInterface,
					types: interfaceTypes
				}, HxClassDecl.getIsExtern(classDecl),
				HxClassDecl.getEnumDeclaration(classDecl), classMetadata);
			addNominal(info);
			bySourceClass.set(classDecl, info);
		}
	}

	/**
		Publish complete field and method signatures for a single completed class inside a
		not-yet-published module during intra-module `@:build` / `@:autoBuild` execution.

		Why
		- When `class Base` and `class Child extends Base` live in the same `.hx` file, `Child`'s
		  build macro inspects `cls.superClass.t.get().fields.get()` before the module's final
		  `publishResolvedModule` runs.
		- Indexing `Base`'s real fields and methods right after `Base` finishes (without marking
		  `publishedModules`) ensures `Child` observes both hand-written and post-build members on
		  `Base` while leaving the module replaceable until final publication.
	**/
	public function publishPreBuildClassSignatures(module:ResolvedModule, classDecl:HxClassDecl, ?macroContext:MacroCompilationContext):Void {
		if (module == null || classDecl == null || ResolvedModule.getParsed(module) == null)
			return;
		final parsedModule = ResolvedModule.getParsed(module);
		final moduleDeclaration = parsedModule.getDecl();
		final packagePath = HxModuleDecl.getPackagePath(moduleDeclaration);
		final filePath = ResolvedModule.getFilePath(module);
		final moduleName = expectedModuleNameFromFile(filePath);
		final semanticModulePath = canonicalModulePath(packagePath, moduleName);
		if (publishedModules.exists(semanticModulePath))
			return;
		if (!registeredModules.exists(semanticModulePath))
			throw "pre-build class signature publication requires registered module headers: " + semanticModulePath;

		signatureFilePath = filePath;
		signatureSource = parsedModule.getSource() == null ? "" : parsedModule.getSource();
		signatureTokens = null;

		final directives = HxModuleDecl.getDirectives(moduleDeclaration);
		final info = indexSingleClass(module, classDecl, packagePath, moduleName, semanticModulePath, directives, macroContext);
		if (info != null) {
			addNominal(info);
			bySourceClass.set(classDecl, info);
		}
	}

	/**
		Replace a registered, not-yet-published module with its post-build AST before final signature
		publication runs.

		Invariants
		- Strictly rejected once `publishedModules.exists(modulePath)` is true so published signatures
		  and declaration identities remain immutable.
		- Preserves canonical `TyNominalTypeId` instances while updating `registeredModules`,
		  `identitiesByModulePath`, `visibilityByFullName`, and `bySourceClass` to the new `HxClassDecl`
		  nodes so `getRegisteredModule(modulePath)` and `publishResolvedModule(updated, macroContext)`
		  always observe the rewritten post-build AST.
	**/
	public function replaceBuiltModule(updated:ResolvedModule):Void {
		if (updated == null || ResolvedModule.getParsed(updated) == null)
			throw "type index cannot replace a null built module";
		final parsed = ResolvedModule.getParsed(updated);
		final declaration = parsed.getDecl();
		final packagePath = HxModuleDecl.getPackagePath(declaration);
		final updatedFilePath = ResolvedModule.getFilePath(updated);
		final moduleName = expectedModuleNameFromFile(updatedFilePath);
		final modulePath = canonicalModulePath(packagePath, moduleName);
		if (publishedModules.exists(modulePath))
			throw "type index cannot replace an already published module: " + modulePath;
		final previous = registeredModules.get(modulePath);
		if (previous == null)
			throw "type index cannot replace an unregistered module: " + modulePath;
		if (previous == updated)
			return;
		final previousFilePath = ResolvedModule.getFilePath(previous);
		if (previousFilePath != updatedFilePath)
			throw "type index cannot replace built module with different file path: " + previousFilePath + " vs " + updatedFilePath;

		final previousParsed = ResolvedModule.getParsed(previous);
		if (previousParsed != null)
			for (oldClass in HxModuleDecl.getClasses(previousParsed.getDecl()))
				bySourceClass.remove(oldClass);

		registeredModules.set(modulePath, updated);
		final context:TyTypeResolutionContext = {
			packagePath: packagePath,
			modulePath: modulePath,
			directives: HxModuleDecl.getDirectives(declaration),
			filePath: updatedFilePath,
			position: HxPos.unknown(),
			parameters: []
		};
		final moduleIdentities = new Array<TyNominalTypeId>();
		for (classDeclaration in HxModuleDecl.getClasses(declaration)) {
			final shortName = HxClassDecl.getName(classDeclaration);
			if (shortName == null || shortName.length == 0)
				continue;
			final fullName = classFullNameInModule(packagePath, moduleName, shortName);
			final identity = registerIdentity(fullName);
			final genericBuildExpr = TyGenericBuildHelper.extractMetadataExpr(HxClassDecl.getMetadata(classDeclaration));
			if (genericBuildExpr != null)
				genericBuildMetadataByFullName.set(fullName, genericBuildExpr);
			else
				genericBuildMetadataByFullName.remove(fullName);
			visibilityByFullName.set(fullName, HxClassDecl.getVisibility(classDeclaration));
			var seen = false;
			for (candidate in moduleIdentities)
				if (candidate.equals(identity)) {
					seen = true;
					break;
				}
			if (!seen)
				moduleIdentities.push(identity);
			if (byFullName.exists(fullName))
				bySourceClass.set(classDeclaration, byFullName.get(fullName));
			if (typeDeclarations.get(fullName) == null) {
				typeDeclarations.add(new TyTypeDeclaration({
					canonicalName: fullName,
					visibility: HxClassDecl.getVisibility(classDeclaration),
					kind: Nominal(identity),
					context: context,
					nominalArity: nominalArity(classDeclaration),
					usesBuildMacro: usesBuildMacro(HxClassDecl.getMetadata(classDeclaration))
				}));
			}
			noteClassMacroFlags(classDeclaration);
		}
		identitiesByModulePath.set(modulePath, moduleIdentities);
	}

	/**
		Whether an unannotated macro parameter in macro context defaults to `haxe.macro.Expr`:
		true for required (`e`), optional (`?e`), `null`-defaulted (`e = null`), and macro-defaulted
		(`e = macro ...`) parameters; false for literal constant defaults (`label = "hi"`), which
		infer their constant type from the default expression.
	**/
	static function macroOmittedHintDefaultsToExpr(defaultValue:HxDefaultValue):Bool {
		return switch defaultValue {
			case NoDefault: true;
			case Default(expr):
				switch unwrapParensExpr(expr) {
					case ENull | EMacroExpr(_, _): true;
					case _: false;
				};
		};
	}

	static function unwrapParensExpr(expr:HxExpr):HxExpr {
		var current = expr;
		while (current != null) {
			switch current {
				case EParenthesized(inner, _):
					current = inner;
				case _:
					break;
			}
		}
		return current;
	}

	/**
		In macro context, `ExprOf<T>` is transparent to `haxe.macro.Expr`. Rewriting `ExprOf<...>`
		(including inside `Null<...>`, `Array<...>`, and `haxe.Rest<...>`) avoids pulling target-only
		`T` types into the macro compilation graph while preserving exact `haxe.macro.Expr` typing.
	**/
	public static function rewriteMacroContextExprOfHint(hint:String):String {
		if (hint == null || hint.length == 0)
			return hint;
		final compact = StringTools.replace(StringTools.replace(StringTools.replace(StringTools.replace(hint, " ", ""), "\t", ""), "\r", ""), "\n", "");
		if (isMacroExprOfCompact(compact))
			return "haxe.macro.Expr";
		for (wrapper in ["Null<", "StdTypes.Null<", "Array<", "Rest<", "haxe.Rest<", "haxe.extern.Rest<"]) {
			if (StringTools.startsWith(compact, wrapper) && hasBalancedAngleEnvelope(compact, wrapper.length - 1)) {
				final inner = compact.substr(wrapper.length, compact.length - wrapper.length - 1);
				final rewrittenInner = rewriteMacroContextExprOfHint(inner);
				if (rewrittenInner != inner) {
					final canonicalWrapper = wrapper == "Rest<" || wrapper == "haxe.extern.Rest<" ? "haxe.Rest<" : wrapper;
					return canonicalWrapper + rewrittenInner + ">";
				}
			}
		}
		return hint;
	}

	static function isMacroExprOfCompact(compact:String):Bool {
		final open = compact.indexOf("<");
		if (open <= 0 || !hasBalancedAngleEnvelope(compact, open))
			return false;
		final head = compact.substr(0, open);
		return head == "ExprOf" || head == "Expr.ExprOf" || head == "haxe.macro.ExprOf" || head == "haxe.macro.Expr.ExprOf";
	}

	/**
		True when `compact` has `<` at `openIndex`, ends with `>`, and its angle-bracket nesting
		depth stays strictly positive before the final `>`. Rejects top-level function types like
		`ExprOf<Int>->ExprOf<String>` whose first `<` closes mid-string.
	**/
	static function hasBalancedAngleEnvelope(compact:String, openIndex:Int):Bool {
		if (openIndex < 0
			|| openIndex >= compact.length - 1
			|| compact.charCodeAt(openIndex) != "<".code
			|| compact.charCodeAt(compact.length - 1) != ">".code)
			return false;
		var depth = 0;
		for (index in openIndex...compact.length) {
			final code = compact.charCodeAt(index);
			if (code == "<".code)
				depth++;
			else if (code == ">".code)
				depth--;
			if (index < compact.length - 1 && depth <= 0)
				return false;
		}
		return depth == 0;
	}

	/**
		Rebind one already-registered module to its expression-macro-expanded AST in place without
		rebuilding `TyperIndex`.

		Why
		- Lazily loaded modules enter `TyperIndex` when typing first discovers them, before lazy
		  expression-macro expansion rewrites calls inside their method bodies, default arguments,
		  or field initializers.
		- Rebuilding the index mid-typing would discard `TyNominalInfo`, `TyNominalTypeId`,
		  `TyDeclarationId`, `TyFunSig`, `TyMethodInputState`, and already-typed `TypedModule`
		  snapshots. Rebinding updates only the source-AST pointers and invalidates cached body or
		  field-initializer inference so callers re-check against the expanded syntax.

		Invariants
		- Validates canonical module path, file path, current registration identity, class list,
		  field list per class, and function list per class before mutating any index map.
	**/
	public function rebindExpandedModule(oldModule:ResolvedModule, newModule:ResolvedModule):Void {
		if (oldModule == null || newModule == null)
			throw "cannot rebind null module in type index";
		if (oldModule == newModule)
			return;
		final oldParsed = ResolvedModule.getParsed(oldModule);
		final newParsed = ResolvedModule.getParsed(newModule);
		if (oldParsed == null || newParsed == null)
			throw "cannot rebind module without parsed AST in type index";
		final oldFilePath = ResolvedModule.getFilePath(oldModule);
		final newFilePath = ResolvedModule.getFilePath(newModule);
		if (oldFilePath != newFilePath)
			throw "cannot rebind expanded module with different file path: " + oldFilePath + " vs " + newFilePath;
		final oldDecl = oldParsed.getDecl();
		final newDecl = newParsed.getDecl();
		final oldPath = canonicalModulePath(HxModuleDecl.getPackagePath(oldDecl), expectedModuleNameFromFile(oldFilePath));
		final newPath = canonicalModulePath(HxModuleDecl.getPackagePath(newDecl), expectedModuleNameFromFile(newFilePath));
		if (oldPath != newPath)
			throw "cannot rebind expanded module with different canonical path: " + oldPath + " vs " + newPath;
		if (registeredModules.get(oldPath) != oldModule)
			throw "cannot rebind expanded module not currently registered in type index: " + oldPath;
		final oldClasses = HxModuleDecl.getClasses(oldDecl);
		final newClasses = HxModuleDecl.getClasses(newDecl);
		if (oldClasses.length != newClasses.length)
			throw "cannot rebind expanded module with changed class count for " + oldPath;

		final published = publishedModules.exists(oldPath);
		final classInfos = new Array<Null<TyNominalInfo>>();
		final fnDeclarations = new Array<Array<Null<TyDeclarationInfo>>>();
		for (i in 0...oldClasses.length) {
			final oldCls = oldClasses[i];
			final newCls = newClasses[i];
			final oldName = HxClassDecl.getName(oldCls);
			final newName = HxClassDecl.getName(newCls);
			if (oldName != newName)
				throw "cannot rebind expanded module with mismatched class name in " + oldPath + ": " + oldName + " vs " + newName;
			final oldFields = HxClassDecl.getFields(oldCls);
			final newFields = HxClassDecl.getFields(newCls);
			if (oldFields.length != newFields.length)
				throw "cannot rebind expanded module with changed field count in " + oldPath + "." + oldName;
			for (f in 0...oldFields.length)
				if (HxFieldDecl.getName(oldFields[f]) != HxFieldDecl.getName(newFields[f]))
					throw "cannot rebind expanded module with mismatched field name in " + oldPath + "." + oldName;
			final oldFns = HxClassDecl.getFunctions(oldCls);
			final newFns = HxClassDecl.getFunctions(newCls);
			if (oldFns.length != newFns.length)
				throw "cannot rebind expanded module with changed function count in " + oldPath + "." + oldName;
			final indexedClass = published && oldName != null && oldName.length > 0;
			final info = indexedClass ? bySourceClass.get(oldCls) : null;
			if (indexedClass && info == null)
				throw "cannot rebind expanded module missing indexed class " + oldPath + "." + oldName;
			classInfos.push(info);
			final decls = new Array<Null<TyDeclarationInfo>>();
			for (j in 0...oldFns.length) {
				final oldFn = oldFns[j];
				final newFn = newFns[j];
				if (HxFunctionDecl.getName(oldFn) != HxFunctionDecl.getName(newFn)
					|| HxFunctionDecl.getIsStatic(oldFn) != HxFunctionDecl.getIsStatic(newFn)
					|| HxFunctionDecl.getIsModuleLevel(oldFn) != HxFunctionDecl.getIsModuleLevel(newFn))
					throw "cannot rebind expanded module with mismatched function in "
						+ oldPath
						+ "."
						+ oldName
						+ "."
						+ HxFunctionDecl.getName(oldFn);
				final decl = info == null ? null : info.declarationForSource(oldFn);
				if (info != null && decl == null)
					throw "cannot rebind expanded module missing indexed function "
						+ oldPath
						+ "."
						+ oldName
						+ "."
						+ HxFunctionDecl.getName(oldFn);
				decls.push(decl);
			}
			fnDeclarations.push(decls);
		}

		registeredModules.set(oldPath, newModule);
		var astChanged = false;
		for (i in 0...oldClasses.length) {
			final oldCls = oldClasses[i];
			final newCls = newClasses[i];
			final info = classInfos[i];
			if (info == null)
				continue;
			if (oldCls != newCls) {
				bySourceClass.remove(oldCls);
				bySourceClass.set(newCls, info);
				astChanged = true;
			}
			final oldFields = HxClassDecl.getFields(oldCls);
			final newFields = HxClassDecl.getFields(newCls);
			for (f in 0...oldFields.length)
				if (oldFields[f] != newFields[f]) {
					final fieldInfo = info.fieldInfo(HxFieldDecl.getName(oldFields[f]));
					if (fieldInfo != null)
						fieldInitializerTypes.rebind(fieldInfo, newFields[f]);
					astChanged = true;
				}
			final oldFns = HxClassDecl.getFunctions(oldCls);
			final newFns = HxClassDecl.getFunctions(newCls);
			final decls = fnDeclarations[i];
			for (j in 0...oldFns.length)
				if (oldFns[j] != newFns[j]) {
					decls[j].rebindSourceDeclaration(newFns[j]);
					astChanged = true;
				}
		}
		if (astChanged)
			methodBodyResults.noteSourceRebind();
	}

	/**
		Register all nominal identities before resolving any signature in the batch,
		then build semantic surfaces and operator catalogs.
	**/
	public function addResolvedModules(modules:Array<ResolvedModule>):Void {
		if (modules == null)
			return;
		registerResolvedModules(modules);
		for (module in modules)
			publishResolvedModule(module);
	}

	/** Start a loader-owned request without exposing provisional signature records. */
	public static function buildHeaders(resolved:Array<ResolvedModule>):TyperIndex {
		final index = new TyperIndex();
		index.registerResolvedModules(resolved);
		return index;
	}

	public static function build(resolved:Array<ResolvedModule>):TyperIndex {
		final index = new TyperIndex();
		index.addResolvedModules(resolved);
		return index;
	}

	public function getUnaryOperators(identity:TyNominalTypeId, op:HxUnaryOperator, fixity:HxUnaryFixity):Array<TyAbstractOperatorInfo> {
		if (identity == null)
			return [];
		final info = getAbstractByFullName(identity.getCanonicalName());
		return info == null ? [] : info.getUnaryOperators(op, fixity);
	}

	public function getBinaryOperators(identity:TyNominalTypeId, op:String):Array<TyAbstractBinaryOperatorInfo> {
		if (identity == null)
			return [];
		final info = getAbstractByFullName(identity.getCanonicalName());
		return info == null ? [] : info.getBinaryOperators(op);
	}

	public function resolveTypePath(typePath:String, packagePath:String, directives:Array<HxModuleDirective>, ?resolvedDirectives:Array<TyModuleDirective>,
			?currentModulePath:String):Null<TyNominalInfo> {
		if (typePath == null)
			return null;
		final raw = StringTools.trim(typePath);
		if (raw.length == 0)
			return null;
		final rootPath = TyTypeDeclarationCatalog.rootQualifiedPath(raw);
		if (rootPath != null) {
			final selected = getByFullName(rootPath);
			return typeVisibleFromModule(selected, currentModulePath) ? selected : null;
		}
		if (raw.indexOf(".") >= 0) {
			final direct = getByFullName(raw);
			if (typeVisibleFromModule(direct, currentModulePath))
				return direct;
		}
		// A declaration in this module wins over imports and the implicit StdTypes scope.
		for (local in getDeclaredByModulePath(currentModulePath))
			if (local.getShortName() == raw)
				return local;
		if (resolvedDirectives != null) {
			for (offset in 0...resolvedDirectives.length) {
				final directive = resolvedDirectives[resolvedDirectives.length - 1 - offset];
				final source = directive.getSource();
				switch (directive.getKind()) {
					case TypeImport:
						if (HxModuleDirective.getImportedLocalName(source) == raw) {
							final sourcePath = HxModuleDirective.getPath(source);
							final hit = getByFullName(sourcePath);
							if (typeVisibleFromModule(hit, currentModulePath))
								return hit;
						}
						if (HxModuleDirective.getKind(source).match(ImportNormal))
							for (provider in directive.getProviders()) {
								final providerInfo = getByFullName(provider.getCanonicalName());
								if (providerInfo != null && providerInfo.getShortName() == raw)
									return providerInfo;
							}
					case PackageWildcardImport:
						final hit = getByFullName(HxModuleDirective.getPath(source) + "." + raw);
						if (typeVisibleFromModule(hit, currentModulePath))
							return hit;
					case StaticMemberImport(_) | StaticWildcardImport | UsingType | Unresolved:
				}
			}
		} else if (directives != null) {
			for (offset in 0...directives.length) {
				final directive = directives[directives.length - 1 - offset];
				final importPath = HxModuleDirective.getPath(directive);
				switch (HxModuleDirective.getKind(directive)) {
					case ImportNormal:
						if (HxModuleDirective.getImportedLocalName(directive) == raw) {
							final hit = getByFullName(importPath);
							if (typeVisibleFromModule(hit, currentModulePath))
								return hit;
						}
						for (moduleType in getByModulePath(importPath))
							if (moduleType.getShortName() == raw)
								return moduleType;
					case ImportAlias(_):
						if (HxModuleDirective.getImportedLocalName(directive) == raw) {
							final hit = getByFullName(importPath);
							if (typeVisibleFromModule(hit, currentModulePath))
								return hit;
						}
					case ImportAll:
						if (getByFullName(importPath) == null) {
							final hit = getByFullName(importPath + "." + raw);
							if (typeVisibleFromModule(hit, currentModulePath))
								return hit;
						}
					case Using:
				}
			}
		}

		final packageName = packagePath == null ? "" : StringTools.trim(packagePath);
		if (packageName.length > 0) {
			var current = packageName;
			while (true) {
				final hit = getByFullName(current + "." + raw);
				if (typeVisibleFromModule(hit, currentModulePath))
					return hit;
				final dot = current.lastIndexOf(".");
				if (dot < 0)
					break;
				current = current.substr(0, dot);
			}
		}
		// Root-package declarations have their own scope. An alias for a different
		// package's namesake must not hide them through the global fallback guard.
		final rootType = getByFullName(raw);
		if (typeVisibleFromModule(rootType, currentModulePath))
			return rootType;
		final standardIdentity = identityFromModuleByShortName("StdTypes", raw, true);
		if (standardIdentity != null)
			return getByFullName(standardIdentity.getCanonicalName());
		return null;
	}

	static function typeVisibleFromModule(info:Null<TyNominalInfo>, currentModulePath:Null<String>):Bool {
		if (info == null)
			return false;
		if (info.getVisibility() == HxVisibility.Public)
			return true;
		return currentModulePath != null && currentModulePath.length > 0 && info.getModulePath() == currentModulePath;
	}

	/** Deterministic backend-independent summary used by focused identity tests. **/
	public function semanticDump():String {
		final names = [for (name in byFullName.keys()) name];
		names.sort(compareText);
		final lines = new Array<String>();
		for (name in names) {
			final info = byFullName.get(name);
			final kind = Std.isOfType(info, TyAbstractInfo) ? "abstract" : "class";
			lines.push("nominal " + kind + " " + info.getIdentity().getCanonicalName());
			if (Std.isOfType(info, TyAbstractInfo)) {
				final abstractInfo:TyAbstractInfo = cast info;
				lines.push("  underlying " + abstractInfo.getUnderlyingType().getSemanticKey());
				lines.push("  type-params " + abstractInfo.getTypeParameters().join(","));
				if (abstractInfo.getEnumDomain() != null)
					for (member in abstractInfo.getEnumDomain().getMembers())
						lines.push("  enum-member " + member.field.getCanonicalKey() + " " + member.field.getConstant().getCanonicalIdentity());
				final conversionLines = [
					for (type in abstractInfo.getImplicitFromTypes())
						"  from " + type.getSemanticKey()
				].concat([for (type in abstractInfo.getImplicitToTypes()) "  to " + type.getSemanticKey()]);
				conversionLines.sort(compareText);
				for (line in conversionLines)
					lines.push(line);
			}
			final declarationLines = [
				for (declaration in info.getDeclarations())
					"  declaration " + declaration.getIdentity().getCanonicalKey() + (declaration.getIsInline() ? " inline" : "")
			];
			declarationLines.sort(compareText);
			for (line in declarationLines)
				lines.push(line);
			if (Std.isOfType(info, TyAbstractInfo)) {
				final abstractInfo:TyAbstractInfo = cast info;
				final indexed = abstractInfo.getIndexedDeclarations();
				for (ordinal in 0...indexed.length)
					lines.push("  indexed " + ordinal + " " + indexed[ordinal].getIdentity().getCanonicalKey());
				final operatorLines = [
					for (operatorInfo in abstractInfo.getAllUnaryOperators())
						"  unary "
						+ HxUnaryOperatorTools.sourceToken(operatorInfo.getOperator())
						+ " "
						+ (operatorInfo.getFixity() == HxUnaryFixity.Prefix ? "prefix" : "postfix")
						+ " "
						+ operatorInfo.getDeclaration().getIdentity().getCanonicalKey()
						+ " operand="
						+ operatorInfo.getOperandType().getSemanticKey()
						+ " result="
						+ operatorInfo.getResultType().getSemanticKey()];
				operatorLines.sort(compareText);
				for (line in operatorLines)
					lines.push(line);
				final binaryOperatorLines = [
					for (operatorInfo in abstractInfo.getAllBinaryOperators())
						"  binary "
						+ operatorInfo.getOperator()
						+ (operatorInfo.getIsCommutative() ? " commutative " : " ")
						+ operatorInfo.getDeclaration().getIdentity().getCanonicalKey()
						+ " left="
						+ operatorInfo.getLeftType().getSemanticKey()
						+ " right="
						+ operatorInfo.getRightType().getSemanticKey()
						+ " result="
						+ operatorInfo.getResultType().getSemanticKey()];
				binaryOperatorLines.sort(compareText);
				for (line in binaryOperatorLines)
					lines.push(line);
			}
		}
		return lines.join("\n");
	}

	static function compareText(left:String, right:String):Int {
		return left < right ? -1 : (left > right ? 1 : 0);
	}
}

/** The `@:using` paths of one declaration and the module context that resolves them. **/
typedef TyTypeUsing = {
	final paths:Array<String>;
	final context:TyTypeDeclaration.TyTypeResolutionContext;
};
