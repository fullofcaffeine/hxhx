/**
	Per-module typing context for Stage 3 bootstrap typing.

	Why
	- `TyperIndex` is global, but expression typing also needs local context:
	  - current package/imports (to resolve short type names)
	  - current class (to type `this.x`)
	  - the current file path (for diagnostics)

	What
	- A small record-like object that threads through `TyperStage` during typing.

	How
	- This is intentionally simple and deterministic. When the real Haxe-in-Haxe
	  typer lands, this will evolve toward upstream’s module typing environment.
**/
class TyperContext {
	final index:TyperIndex;
	final loader:Null<LazyTypeLoader>;
	final filePath:String;
	final modulePath:String;
	final packagePath:String;
	final directives:Array<HxModuleDirective>;
	final resolvedDirectives:Array<TyModuleDirective>;
	final classFullName:String;
	final inferredReturnTypes:haxe.ds.StringMap<TyType>;
	final settledOpenFunctionReturns:haxe.ds.StringMap<Bool>;
	final loweredQuotations:Array<{quote:HxExpr, lowered:HxExpr}>;

	public function new(index:TyperIndex, filePath:String, modulePath:String, packagePath:String, directives:Array<HxModuleDirective>, classFullName:String,
			?loader:LazyTypeLoader, ?resolvedDirectives:Array<TyModuleDirective>) {
		this.index = index;
		this.loader = loader;
		this.filePath = filePath == null || filePath.length == 0 ? "<unknown>" : filePath;
		this.modulePath = modulePath == null ? "" : modulePath;
		this.packagePath = packagePath == null ? "" : packagePath;
		this.directives = directives == null ? [] : directives.copy();
		this.resolvedDirectives = resolvedDirectives == null ? [] : resolvedDirectives.copy();
		this.classFullName = classFullName == null ? "" : classFullName;
		this.inferredReturnTypes = new haxe.ds.StringMap<TyType>();
		this.settledOpenFunctionReturns = new haxe.ds.StringMap<Bool>();
		this.loweredQuotations = [];
	}

	/**
		The ordinary syntax of one macro quotation, lowered once per quote node.

		Function inference records its facts by expression identity and replays the same nodes
		when the typed body is built, so a quote must lower to one tree that both passes share.
		`quote` is the parser's `EMacroExpr`/`EMacroType` node; `lower` runs on the first request.
		Entries are matched by node identity: `==` on enum values is physical equality on every
		route that compiles hxhx (the OCaml target's `OcamlEnumIdentityPlan`, eval in tests), so
		two identical quotes never share a tree or a position. The list is scanned linearly; it
		holds the quotes of one class, a few dozen at most in upstream's macro code.
	**/
	public function loweredQuotation(quote:HxExpr, lower:() -> HxExpr):HxExpr {
		for (entry in loweredQuotations)
			if (entry.quote == quote)
				return entry.lowered;
		final lowered = lower();
		loweredQuotations.push({quote: quote, lowered: lowered});
		return lowered;
	}

	/**
		Non-inline getters for cross-module use.

		Why
		- The OCaml build uses dune’s `-opaque`, which can make direct record-label
		  access across compilation units fragile during bootstrap.
		- Exposing accessors keeps downstream stages deterministic.
	**/
	public function getIndex():TyperIndex
		return index;

	/** Whether the current request enabled a target or compilation policy define. */
	public function hasDefine(name:String):Bool
		return loader != null && loader.hasDefine(name);

	/** Whether this request emits no backend code (`--hxhx-no-emit` / `--hxhx-type-only`). */
	public function isNoEmit():Bool
		return loader != null && loader.isNoEmit();

	public function getFilePath():String
		return filePath;

	/** Whether this module is compiled as macro code (a plugin build or `haxe.macro.*`). */
	public function isMacroModule():Bool
		return loader != null && loader.isMacroModule(modulePath, filePath);

	/**
		Whether this module's macro functions are typed as declarations only: a target compile
		(`MacroCompilationContext.typesMacroBodies`). Without a request loader, bodies are typed.
	**/
	public function omitsMacroBodies():Bool
		return loader != null && !loader.typesMacroBodies(modulePath, filePath);

	public function getModulePath():String
		return modulePath;

	public function getPackagePath():String
		return packagePath;

	public function getDirectives():Array<HxModuleDirective>
		return directives.copy();

	public function getResolvedDirectives():Array<TyModuleDirective>
		return resolvedDirectives.copy();

	public function getClassFullName():String
		return classFullName;

	/** Load a requested declaration before resolving its nominal provider; generic aliases retain their own binders. */
	/** Whether this module is typed with a module loader, that is, against a classpath. */
	public function hasLoader():Bool
		return loader != null;

	/**
		Whether typing can prove that a name is missing: a loader whose class
		path includes the standard library (it can find `StdTypes`), in a request
		without `--macro` initializers or loaded build macros. A root-only index,
		or a loader over only a test's own sources, omits the standard library, and
		a macro can define types this typer does not see, so an unresolved name
		there is no evidence that the program is wrong.
	**/
	public function hasDeclarationLoader():Bool {
		if (loader == null)
			return false;
		return loader.declarationsAreComplete() && (index == null || !index.hasBuildMacro());
	}

	/**
		Whether `name` names a module in this package, such as a module that
		declares only module-level functions (`CounterOps.total`).
	**/
	public function namesModule(name:String):Bool {
		if (loader == null)
			return false;
		// Only a module of the current package: upstream accepts `CounterOps.total()`
		// for a same-package module of module-level functions, but rejects an
		// imported one (`import pack.Ops; Ops.total()`: "Type not found : Ops").
		final qualified = packagePath == null || packagePath.length == 0 ? name : packagePath + "." + name;
		return loader.hasModuleSource(qualified);
	}

	/**
		Whether an import directive of this module introduces `name`, as
		`import haxe.macro.Context;` introduces `Context`. Such a name is
		declared by the import even when typing cannot load its module here, for
		example a macro-only module referenced from `#if macro` code.
	**/
	public function importsLocalName(name:String):Bool {
		if (directives == null)
			return false;
		for (directive in directives)
			if (HxModuleDirective.getImportedLocalName(directive) == name
				&& !importedModuleLacksType(HxModuleDirective.getPath(directive), name))
				return true;
		return false;
	}

	/**
		Whether `import path` loaded a module that declares no type named `name`.
		Upstream rejects `import pack.Ops; Ops.total()` with "Type not found : Ops"
		when `pack.Ops` holds only module-level functions. A module this request
		did not load (for example a macro-only module referenced from `#if macro`
		code) cannot prove that, so it still counts as introducing the name.
	**/
	public function importedModuleLacksType(path:String, name:String):Bool {
		if (index == null || index.getRegisteredModule(path) == null)
			return false;
		for (info in index.getByModulePath(path))
			if (info.getShortName() == name)
				return false;
		return index.resolveTypeDeclaration(path, {
			packagePath: packagePath,
			modulePath: modulePath,
			directives: [],
			filePath: filePath,
			position: HxPos.unknown(),
			parameters: []
		}) == null;
	}

	public function resolveType(typePath:String):Null<TyNominalInfo> {
		if (index == null)
			return null;
		// A rooted path (`HxRootedPath`) names a top-level type; imports and the current package do not apply.
		if (HxRootedPath.isRooted(typePath))
			return resolveCoreProvider(HxRootedPath.unrooted(typePath));
		final context:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: packagePath,
			modulePath: modulePath,
			directives: directives,
			filePath: filePath,
			position: HxPos.unknown(),
			parameters: []
		};
		if (loader != null)
			loader.ensureDeclarationAvailable(typePath, context);
		return index.resolveNominalProvider(typePath, context);
	}

	/**
		Load and return the declaration a source type path names, nominal or alias.
		Constructor paths need the declaration itself: a bare generic alias leaves
		its own binders open for inference instead of failing as a value type use.
	 */
	public function resolveTypeDeclaration(typePath:String, ?position:HxPos):Null<TyTypeDeclaration> {
		if (index == null)
			return null;
		// A rooted path (`HxRootedPath`) names a top-level type; imports and the current package do not apply.
		final rooted = HxRootedPath.isRooted(typePath);
		final path = HxRootedPath.unrooted(typePath);
		final context:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: rooted ? "" : packagePath,
			modulePath: rooted ? "" : modulePath,
			directives: rooted ? [] : directives,
			filePath: filePath,
			position: position == null ? HxPos.unknown() : position,
			parameters: []
		};
		if (loader != null)
			loader.ensureDeclarationAvailable(path, context);
		return index.resolveTypeDeclaration(path, context);
	}

	/**
		Load the core declaration for an already typed primitive value.
		A literal String value cannot acquire methods from a package-local String
		class or import alias. Use the root type namespace with the same request
		loader; ordinary source type names continue through resolveType.
	 */
	public function resolvePrimitiveProvider(type:TyType):Null<TyNominalInfo> {
		if (!type.isPrimitive())
			throw "primitive member lookup requires an exact primitive value type";
		return resolveCoreProvider(type.getDisplay());
	}

	/**
		Resolve a syntax-owned standard declaration independently of source imports.
		Primitive members and interval construction use the request's ordinary loader,
		but cannot borrow a same-named declaration from the caller's package or aliases.
	**/
	public function resolveCoreProvider(typePath:String):Null<TyNominalInfo> {
		if (index == null)
			return null;
		final context:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: "",
			modulePath: "",
			directives: [],
			filePath: filePath,
			position: HxPos.unknown(),
			parameters: []
		};
		if (loader != null)
			loader.ensureDeclarationAvailable(typePath, context);
		return index.resolveNominalProvider(typePath, context);
	}

	/** Resolve a value type separately from operations that require a nominal provider. */
	public function resolveTypeUse(type:TyType, ?parameters:Array<TyTypeParameterId>, ?position:HxPos):TyResolvedTypeUse {
		final context:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: packagePath,
			modulePath: modulePath,
			directives: directives,
			filePath: filePath,
			position: position == null ? HxPos.unknown() : position,
			parameters: parameters == null ? [] : parameters
		};
		if (index == null)
			return new TyResolvedTypeUse(type, [], context.position);
		if (loader != null && type.isUnresolved())
			loader.ensureDeclarationAvailable(type.getUnresolvedPath(), context);
		return index.resolveTypeUse(type, context);
	}

	/**
		Resolve a parsed `HxTypeSyntax` node (for example a local generic parameter constraint
		such as `Array<Int>`) in this module's lexical and import context without flattening it
		back to a string hint.
	**/
	public function resolveParsedTypeUse(syntax:HxTypeSyntax, ?parameters:Array<TyTypeParameterId>, ?scopeIdentity:String):TyResolvedTypeUse {
		final context:TyTypeDeclaration.TyTypeResolutionContext = {
			packagePath: packagePath,
			modulePath: modulePath,
			directives: directives,
			filePath: filePath,
			position: syntax == null ? HxPos.unknown() : syntax.getPos(),
			parameters: parameters == null ? [] : parameters
		};
		if (index == null || syntax == null)
			return new TyResolvedTypeUse(TyType.unknown(), [], context.position);
		if (loader != null)
			ensureParsedTypeSyntaxLoaded(syntax, context);
		return index.resolveParsedTypeUse(syntax, context, scopeIdentity == null ? "" : scopeIdentity);
	}

	function ensureParsedTypeSyntaxLoaded(syntax:HxTypeSyntax, context:TyTypeDeclaration.TyTypeResolutionContext):Void {
		if (syntax == null || loader == null)
			return;
		switch syntax.getKind() {
			case TypePath(segments, arguments):
				if (segments.length > 0)
					loader.ensureDeclarationAvailable(segments.join("."), context);
				for (arg in arguments)
					ensureParsedTypeSyntaxLoaded(arg, context);
			case FunctionType(arguments, result):
				for (arg in arguments)
					ensureParsedTypeSyntaxLoaded(arg.type, context);
				ensureParsedTypeSyntaxLoaded(result, context);
			case ArrowType(argument, result):
				ensureParsedTypeSyntaxLoaded(argument, context);
				ensureParsedTypeSyntaxLoaded(result, context);
			case GroupedType(inner) | OptionalType(inner) | NamedType(_, inner):
				ensureParsedTypeSyntaxLoaded(inner, context);
			case IntersectionType(members):
				for (member in members)
					ensureParsedTypeSyntaxLoaded(member, context);
			case AnonymousType(fields, extensions):
				for (extension in extensions)
					ensureParsedTypeSyntaxLoaded(extension, context);
				for (field in fields)
					switch field.kind {
						case Variable(type, _, _, _):
							ensureParsedTypeSyntaxLoaded(type, context);
						case Method(_, arguments, result):
							for (arg in arguments)
								ensureParsedTypeSyntaxLoaded(arg.type, context);
							ensureParsedTypeSyntaxLoaded(result, context);
					}
			case ConstExprType(_):
		}
	}

	public function currentClass():Null<TyNominalInfo> {
		return classFullName.length == 0 ? null : resolveType(classFullName);
	}

	/**
		Return the type that declares the first indexed instance-method group.

		Bare calls search the current type, including abstracts, before imports.
		Explicit receiver selections can start from their resolved nominal owner.
		Classes also search each exact superclass. An interface has no superclass;
		it inherits methods from the interfaces it extends, so `g.name()` on an
		`interface Greeter extends Named` value selects `Named.name`. Those parents
		are searched depth-first in declaration order. A class never needs that
		search, because it must itself implement every interface method. Returning
		the declaring type keeps overload selection and call projection tied to the
		method's actual owner.
	**/
	public function instanceMethodOwner(name:String, ?receiverOwner:TyNominalInfo):Null<TyNominalInfo> {
		if (name == null || name.length == 0)
			return null;
		final seen = new haxe.ds.StringMap<Bool>();
		function search(start:Null<TyNominalInfo>):Null<TyNominalInfo> {
			var current = start;
			while (current != null) {
				final fullName = current.getFullName();
				if (seen.exists(fullName))
					return null;
				seen.set(fullName, true);
				if (current.instanceMethodCandidates(name).length > 0)
					return current;
				final cls = asClass(current);
				if (cls != null && cls.getIsInterface() && index != null) {
					for (parent in cls.getInterfaceTypes()) {
						final identity = parent.getNominalIdentity();
						final found = identity == null ? null : search(index.getByFullName(identity.getCanonicalName()));
						if (found != null)
							return found;
					}
					return null;
				}
				current = superclass(current);
			}
			return null;
		}
		return search(receiverOwner == null ? currentClass() : receiverOwner);
	}

	/** Whether `owner` declares overloaded instance methods for `name`. */
	static function hasOverloadDeclaration(owner:TyNominalInfo, name:String):Bool {
		final candidates = owner.instanceMethodCandidates(name);
		if (candidates.length > 1)
			return true;
		for (signature in candidates) {
			final declaration = owner.declarationForSignature(signature);
			if (declaration == null)
				continue;
			if (declaration.getImplementation() != declaration)
				return true;
			for (meta in declaration.getMetadata()) {
				final clean = StringTools.trim(meta);
				if (clean == "overload"
					|| clean == ":overload"
					|| clean == "@:overload"
					|| StringTools.startsWith(clean, "overload(")
					|| StringTools.startsWith(clean, ":overload(")
					|| StringTools.startsWith(clean, "@:overload("))
					return true;
			}
		}
		return false;
	}

	/**
		Collect all declaring owners contributing instance `overload` candidates for `name`
		in child-first order (superclass chain for classes; BFS from `start` over all extended
		interfaces so sibling and diamond interface branches are all visited). Non-overloaded
		methods stay on the single nearest owner so ordinary overrides replace their parent
		without merging.
	**/
	public function instanceMethodOverloadOwners(name:String, ?receiverOwner:TyNominalInfo):Array<TyNominalInfo> {
		if (name == null || name.length == 0)
			return [];
		final start = receiverOwner == null ? currentClass() : receiverOwner;
		if (start == null)
			return [];
		final startCls = asClass(start);
		if (startCls == null || !startCls.getIsInterface()) {
			final first = instanceMethodOwner(name, start);
			if (first == null)
				return [];
			if (!hasOverloadDeclaration(first, name))
				return [first];
			final owners = new Array<TyNominalInfo>();
			final seen = new haxe.ds.StringMap<Bool>();
			var current:Null<TyNominalInfo> = first;
			while (current != null) {
				final fullName = current.getFullName();
				if (seen.exists(fullName))
					break;
				seen.set(fullName, true);
				if (current.instanceMethodCandidates(name).length > 0)
					owners.push(current);
				current = superclass(current);
			}
			return owners;
		}
		final owners = new Array<TyNominalInfo>();
		final seen = new haxe.ds.StringMap<Bool>();
		final queue = [start];
		var cursor = 0;
		var anyOverload = false;
		while (cursor < queue.length) {
			final current = queue[cursor++];
			final fullName = current.getFullName();
			if (seen.exists(fullName))
				continue;
			seen.set(fullName, true);
			if (current.instanceMethodCandidates(name).length > 0) {
				owners.push(current);
				if (hasOverloadDeclaration(current, name))
					anyOverload = true;
			}
			final cls = asClass(current);
			if (cls != null && cls.getIsInterface() && index != null) {
				for (parent in cls.getInterfaceTypes()) {
					final identity = parent.getNominalIdentity();
					final resolved = identity == null ? null : index.getByFullName(identity.getCanonicalName());
					if (resolved != null)
						queue.push(resolved);
				}
			}
		}
		if (owners.length <= 1 || anyOverload)
			return owners;
		return [owners[0]];
	}

	/** Resolve inherited storage at its declaring class or parent interface so reads retain exact field identity. */
	public function instanceField(name:String, receiverOwner:TyNominalInfo):Null<TyFieldInfo> {
		if (receiverOwner == null)
			return null;
		final seen = new haxe.ds.StringMap<Bool>();
		final queue = [receiverOwner];
		var cursor = 0;
		while (cursor < queue.length) {
			final current = queue[cursor++];
			final key = current.getIdentity().getCanonicalName();
			if (seen.exists(key))
				continue;
			seen.set(key, true);
			final field = current.fieldInfo(name);
			if (field != null)
				return field.getIsStatic() ? null : field;
			final parent = superclass(current);
			if (parent != null)
				queue.push(parent);
			final cls = asClass(current);
			if (cls != null && cls.getIsInterface() && index != null) {
				for (iface in cls.getInterfaceTypes()) {
					final identity = iface.getNominalIdentity();
					final resolved = identity == null ? null : index.getByFullName(identity.getCanonicalName());
					if (resolved != null)
						queue.push(resolved);
				}
			}
		}
		return null;
	}

	/**
		Record a concrete body result for an indexed declaration whose written
		signature did not provide one.

		The declaration index exists before bodies are typed. Calls between methods
		in the same class can use this refinement without mutating the shared index
		or replacing the declaration identity selected by overload resolution.
	**/
	public function recordInferredReturnType(declaration:TyDeclarationInfo, type:TyType, settledOpenFunction:Bool = false):Bool {
		if (declaration == null || type == null || type.isUnknown() || type.isDynamic())
			return false;
		final key = declaration.getIdentity().getCanonicalKey();
		if (settledOpenFunction && type.hasUnknownComponent())
			settledOpenFunctionReturns.set(key, true);
		else if (!type.hasUnknownComponent())
			settledOpenFunctionReturns.remove(key);
		final existing = inferredReturnTypes.get(key);
		if (existing == null) {
			inferredReturnTypes.set(key, type);
			return true;
		}
		final unified = TyType.unify(existing, type);
		if (unified == null || unified.getSemanticKey() == existing.getSemanticKey())
			return false;
		inferredReturnTypes.set(key, unified);
		return true;
	}

	/** Whether this class recorded a settled open-function return (`()->?`) for `declaration`. */
	public function isSettledOpenFunctionReturn(declaration:TyDeclarationInfo):Bool
		return declaration != null && settledOpenFunctionReturns.exists(declaration.getIdentity().getCanonicalKey());

	/** Preserve an applied result; otherwise use local inference or the declaring owner's checked body. **/
	public function refinedMethodReturnType(declaration:TyDeclarationInfo, indexedType:TyType):TyType {
		if (declaration == null || !indexedType.isUnknown())
			return indexedType;
		final inferred = inferredReturnTypes.get(declaration.getIdentity().getCanonicalKey());
		return inferred == null ? index.getMethodBodyResults().result(declaration) : inferred;
	}

	/**
		Reveal the exact indexed enum owner of a written or enclosing expected type.

		Only the exact enum owner contributes candidates. Argument types never
		search other enums, and callers retain local and current-method precedence.
	**/
	/** The enum abstract an expected type names, from any module, or null. **/
	public static function expectedEnumAbstract(index:TyperIndex, expected:Null<TyType>):Null<TyAbstractInfo> {
		if (index == null || expected == null || expected.hasUnknownComponent())
			return null;
		final identity = TyAliasExpansion.revealNonNullable(expected).getNominalIdentity();
		final provider = identity == null ? null : index.getByFullName(identity.getCanonicalName());
		return Std.isOfType(provider, TyAbstractInfo) && (cast provider : TyAbstractInfo).getEnumDomain() != null ? cast provider : null;
	}

	public static function expectedEnumOwner(index:TyperIndex, expected:Null<TyType>):Null<TyNominalInfo> {
		if (index == null || expected == null)
			return null;
		final identity = TyAliasExpansion.revealNonNullable(expected).getNominalIdentity();
		final provider = identity == null ? null : index.getByFullName(identity.getCanonicalName());
		return provider != null && provider.getIsEnum() ? provider : null;
	}

	/** Select a payload constructor only from the actual expected enum declaration. */
	public function expectedEnumConstructorMethod(name:String, expected:Null<TyType>):Null<TyImportedStaticMethod> {
		final provider = expectedEnumOwner(index, expected);
		if (provider == null || name == null || name.length == 0)
			return null;
		final candidates = [
			for (candidate in provider.staticMethodCandidates(name))
				if (provider.declarationForSignature(candidate) != null
					&& provider.declarationForSignature(candidate).getIsEnumConstructor()) candidate
		];
		return candidates.length == 0 ? null : new TyImportedStaticMethod(provider, name, candidates);
	}

	/** A checked enum context exposes its singleton fields without importing other owners. */
	public function expectedEnumConstructorField(name:String, expected:Null<TyType>):Null<TyFieldInfo> {
		final provider = expected == null || expected.hasUnknownComponent() ? null : expectedEnumOwner(index, expected);
		final field = provider == null ? null : provider.fieldInfo(name);
		final identity = field == null ? null : field.getType().getNominalIdentity();
		final selected = field != null
			&& field.getIsStatic()
			&& field.getIsPublic()
			&& identity != null
			&& identity.getCanonicalName() == provider.getIdentity().getCanonicalName() ? field : null;
		// A name typed elsewhere without this context is still declared (see TyUndeclaredName).
		if (selected != null && index != null)
			index.undeclaredValueNames(filePath).markContextual(name);
		return selected;
	}

	/**
		Resolve one unique enum constructor declared by a type in the current module.

		Haxe makes same-module enum constructors available as bare calls. The
		semantic owner is selected here, before target projection. If two enums
		declare the same constructor name, this bounded lookup returns no result
		instead of letting traversal order pick one.
	**/
	public function moduleEnumConstructorMethod(name:String):Null<TyImportedStaticMethod> {
		if (index == null || name == null || name.length == 0)
			return null;
		var selectedProvider:Null<TyNominalInfo> = null;
		var selectedCandidates:Array<TyFunSig> = [];
		for (provider in index.getDeclaredByModulePath(modulePath)) {
			if (!provider.getIsEnum())
				continue;
			final eligible = [
				for (candidate in provider.staticMethodCandidates(name))
					if (provider.declarationForSignature(candidate) != null
						&& provider.declarationForSignature(candidate).getIsEnumConstructor()) candidate
			];
			if (eligible.length == 0)
				continue;
			if (selectedProvider != null)
				return null;
			selectedProvider = provider;
			selectedCandidates = eligible;
		}
		return selectedProvider == null ? null : new TyImportedStaticMethod(selectedProvider, name, selectedCandidates);
	}

	/** A nullary constructor is an exact enum-valued field, not a string literal. */
	public function moduleEnumConstructorField(name:String):Null<TyFieldInfo> {
		if (index == null || name == null || name.length == 0)
			return null;
		var selected:Null<TyFieldInfo> = null;
		for (provider in index.getDeclaredByModulePath(modulePath)) {
			if (!provider.getIsEnum())
				continue;
			final field = provider.fieldInfo(name);
			if (field == null || !field.getIsStatic() || !field.getIsPublic())
				continue;
			if (selected != null)
				return null;
			selected = field;
		}
		return selected;
	}

	/**
		A bare value of an enum abstract declared in the current module, such as `One` for
		`enum abstract EA(Int) { var One = 1; }`. Upstream Haxe 4.3.7 resolves it to type `EA`
		without qualification. A name that two such abstracts both declare is ambiguous and
		gives null.
	**/
	public function moduleEnumAbstractValueField(name:String):Null<TyFieldInfo> {
		if (index == null || name == null || name.length == 0)
			return null;
		var selected:Null<TyFieldInfo> = null;
		for (provider in index.getDeclaredByModulePath(modulePath)) {
			if (!Std.isOfType(provider, TyAbstractInfo) || (cast provider : TyAbstractInfo).getEnumDomain() == null)
				continue;
			// Only declared values resolve bare: `public static var util` on the abstract does not.
			final field = provider.fieldInfo(name);
			if (field == null || !field.getIsStatic() || !field.getConstant().isEnumValue())
				continue;
			if (selected != null)
				return null;
			selected = field;
		}
		return selected;
	}

	/**
		A checked enum-abstract context exposes the abstract's declared values without an import,
		as upstream Haxe 4.3.7 does for `use(A)` with `use(m:pk.Mode)` and
		`enum abstract Mode(Int) { var A = 1; }` in another module (eval's `sys.ssl.Socket` calls
		`conf.defaults(SSL_IS_CLIENT, ...)` this way). Only declared values resolve.
	**/
	public function expectedEnumAbstractValueField(name:String, expected:Null<TyType>):Null<TyFieldInfo> {
		final provider = expectedEnumAbstract(index, expected);
		if (provider == null || name == null || name.length == 0)
			return null;
		final field = provider.fieldInfo(name);
		if (field == null || !field.getIsStatic() || !field.getConstant().isEnumValue())
			return null;
		index.undeclaredValueNames(filePath).markContextual(name);
		return field;
	}

	/** A type or module import exposes constructors only from its selected enum declarations. */
	function importedEnums(directive:TyModuleDirective):Array<TyNominalInfo> {
		if (!directive.getKind().match(TypeImport))
			return [];
		final enums = new Array<TyNominalInfo>();
		for (identity in directive.getProviders()) {
			final provider = index.getByFullName(identity.getCanonicalName());
			if (provider != null && provider.getIsEnum())
				enums.push(provider);
		}
		return enums;
	}

	function resolvedProvider(directive:TyModuleDirective):Null<TyNominalInfo> {
		if (directive == null || index == null)
			return null;
		final provider = directive.getSingleProvider();
		return provider == null ? null : index.getByFullName(provider.getCanonicalName());
	}

	static function asClass(info:Null<TyNominalInfo>):Null<TyClassInfo>
		return info != null && Std.isOfType(info, TyClassInfo) ? cast info : null;

	function superclass(info:Null<TyNominalInfo>):Null<TyClassInfo> {
		final cls = asClass(info);
		if (cls == null || index == null)
			return null;
		final superType = cls.getSuperType();
		final identity = superType == null ? null : superType.getNominalIdentity();
		return identity == null ? null : asClass(index.getByFullName(identity.getCanonicalName()));
	}

	/** Follow superclass identities; strict semantic plans reject incomplete or cyclic ancestry instead of guessing a mismatch. */
	public function classIsOrExtends(candidate:Null<TyNominalInfo>, ancestor:TyNominalInfo, requireResolved:Bool = false):Bool {
		if (candidate == null || ancestor == null)
			return false;
		final seen = new haxe.ds.StringMap<Bool>();
		var current = asClass(candidate);
		while (current != null) {
			final name = current.getFullName();
			if (name == ancestor.getFullName())
				return true;
			if (seen.exists(name)) {
				if (requireResolved)
					throw "semantic superclass query encountered a cycle: " + name;
				return false;
			}
			seen.set(name, true);
			final parent = current.getSuperType();
			if (requireResolved && parent != null && parent.getNominalIdentity() == null)
				throw "semantic superclass query requires resolved ancestry: " + name;
			final resolvedParent = superclass(current);
			if (requireResolved && parent != null && resolvedParent == null)
				throw "semantic superclass query requires indexed ancestry: " + name;
			current = resolvedParent;
		}
		return false;
	}

	/**
		Return extension-method groups in Haxe lookup order.

		Later `using` directives and later types from a used module have priority.
		Each result keeps the named using provider separate from the class that
		actually declares an inherited static method. Argument compatibility is
		checked later by the ordinary overload selector. Standard enum helpers are
		loaded for enum receivers and follow all explicit using providers.
	**/
	/**
		The static-extension providers that the receiver's own type names with `@:using`,
		as in Haxe 4.3.7: `@:using(pk.Res.ResTools) enum Res<T>` makes `result.resolve()`
		call `ResTools.resolve(result)` without a `using` line. Each path resolves in the
		module that declares the type, and its module loads on demand.
	**/
	function typeUsingProviders(receiver:Null<TyType>):Array<TyNominalInfo> {
		final providers = new Array<TyNominalInfo>();
		if (index == null || receiver == null)
			return providers;
		final identity = TyAliasExpansion.revealNonNullable(receiver).getNominalIdentity();
		final declared = identity == null ? null : index.getTypeUsing(identity.getCanonicalName());
		if (declared == null)
			return providers;
		var pathOffset = declared.paths.length - 1;
		while (pathOffset >= 0) {
			final path = declared.paths[pathOffset];
			if (loader != null)
				loader.ensureModuleAvailable(path);
			final moduleProviders = index.resolveModuleUsingProviders(path);
			if (moduleProviders.length > 0) {
				var providerOffset = moduleProviders.length - 1;
				while (providerOffset >= 0) {
					providers.push(moduleProviders[providerOffset]);
					providerOffset--;
				}
			} else {
				if (loader != null)
					loader.ensureDeclarationAvailable(path, declared.context);
				final provider = index.resolveNominalProvider(path, declared.context);
				if (provider != null)
					providers.push(provider);
			}
			pathOffset--;
		}
		return providers;
	}

	public function extensionMethods(name:String, ?receiver:TyType):Array<TyExtensionMethod> {
		final out = new Array<TyExtensionMethod>();
		if (index == null || name == null || name.length == 0)
			return out;
		final current = currentClass();
		final orderedProviders = new Array<TyNominalTypeId>();
		for (directiveOffset in 0...resolvedDirectives.length) {
			final directive = resolvedDirectives[resolvedDirectives.length - 1 - directiveOffset];
			if (!directive.getKind().match(UsingType))
				continue;
			final providers = directive.getProviders();
			for (providerOffset in 0...providers.length)
				orderedProviders.push(providers[providers.length - 1 - providerOffset]);
		}
		// Upstream order: the module's own `using` lines first, then the receiver type's
		// `@:using` metadata, then the standard enum providers.
		for (provider in typeUsingProviders(receiver))
			if (orderedProviders.filter(value -> value.getCanonicalName() == provider.getFullName()).length == 0)
				orderedProviders.push(provider.getIdentity());
		final defaultPath = TyDefaultEnumExtensions.providerPath(index, receiver);
		if (defaultPath != null) {
			final provider = resolveType(defaultPath);
			if (provider != null && orderedProviders.filter(value -> value.getCanonicalName() == provider.getFullName()).length == 0)
				orderedProviders.push(provider.getIdentity());
		}
		for (usingIdentity in orderedProviders) {
			var declaring = index.getByFullName(usingIdentity.getCanonicalName());
			final seen = new haxe.ds.StringMap<Bool>();
			while (declaring != null && !seen.exists(declaring.getFullName())) {
				seen.set(declaring.getFullName(), true);
				final eligible = new Array<TyFunSig>();
				for (candidate in declaring.staticMethodCandidates(name)) {
					final declaration = declaring.declarationForSignature(candidate);
					if (declaration == null || candidate.getArgs().length == 0)
						continue;
					if (declaration.getIsPublic() || classIsOrExtends(current, declaring))
						eligible.push(candidate);
				}
				if (eligible.length > 0)
					out.push(new TyExtensionMethod(usingIdentity, declaring, name, eligible));
				declaring = superclass(declaring);
			}
		}
		return out;
	}

	/** Resolve a bare name introduced by an exact or wildcard static import. **/
	public function importedStaticField(name:String):Null<TyFieldInfo> {
		for (offset in 0...resolvedDirectives.length) {
			final directive = resolvedDirectives[resolvedDirectives.length - 1 - offset];
			for (provider in importedEnums(directive)) {
				final field = provider.fieldInfo(name);
				if (field != null && field.getIsStatic() && field.getIsPublic())
					return field;
			}
			final provider = resolvedProvider(directive);
			if (provider == null)
				continue;
			final admitsName = switch (directive.getKind()) {
				case StaticMemberImport(memberName): directive.getStaticLocalName() == name && memberName.length > 0;
				case StaticWildcardImport: true;
				case TypeImport | PackageWildcardImport | UsingType | Unresolved: false;
			};
			if (!admitsName)
				continue;
			final field = switch (directive.getKind()) {
				case StaticMemberImport(memberName): provider.fieldInfo(memberName);
				case _: provider.fieldInfo(name);
			};
			final excludedByWildcard = directive.getKind().match(StaticWildcardImport) && field != null && field.getNoImportGlobal();
			if (field != null && field.getIsStatic() && field.getIsPublic() && !excludedByWildcard)
				return field;
		}
		return null;
	}

	/**
		A plain module import exposes its public top-level functions. The parser
		retains their scope even when a class-shaped holder also contains ordinary
		static methods. A type alias imports only the renamed type.
	 */
	function importedModuleFunction(directive:TyModuleDirective, name:String):Null<TyImportedStaticMethod> {
		if (!directive.getKind().match(TypeImport) || !HxModuleDirective.getKind(directive.getSource()).match(ImportNormal))
			return null;
		var selected:Null<TyImportedStaticMethod> = null;
		for (identity in directive.getProviders()) {
			final provider = index.getByFullName(identity.getCanonicalName());
			if (provider == null || provider.getModulePath() != HxModuleDirective.getPath(directive.getSource()))
				continue;
			final candidates = [
				for (candidate in provider.staticMethodCandidates(name)) {
					final declaration = provider.declarationForSignature(candidate);
					if (declaration != null && declaration.getIsModuleLevel() && declaration.getIsPublic()) candidate;
				}
			];
			if (candidates.length == 0)
				continue;
			if (selected != null)
				throw "module import selected multiple owners for one top-level function";
			selected = new TyImportedStaticMethod(provider, name, candidates);
		}
		return selected;
	}

	/** Resolve one bare imported method without separating its owner from its original name. **/
	public function importedStaticMethod(name:String):Null<TyImportedStaticMethod> {
		for (offset in 0...resolvedDirectives.length) {
			final directive = resolvedDirectives[resolvedDirectives.length - 1 - offset];
			final moduleFunction = importedModuleFunction(directive, name);
			if (moduleFunction != null)
				return moduleFunction;
			for (provider in importedEnums(directive)) {
				final candidates = [
					for (candidate in provider.staticMethodCandidates(name))
						if (provider.declarationForSignature(candidate) != null
							&& provider.declarationForSignature(candidate).getIsEnumConstructor()
							&& provider.declarationForSignature(candidate).getIsPublic()) candidate
				];
				if (candidates.length > 0)
					return new TyImportedStaticMethod(provider, name, candidates);
			}
			final provider = resolvedProvider(directive);
			if (provider == null)
				continue;
			final memberName = switch (directive.getKind()) {
				case StaticMemberImport(exactName) if (directive.getStaticLocalName() == name): exactName;
				case StaticWildcardImport: name;
				case _: "";
			};
			if (memberName.length == 0)
				continue;
			final candidates = provider.staticMethodCandidates(memberName);
			final publicCandidates = [
				for (candidate in candidates)
					if (provider.declarationForSignature(candidate) != null
						&& provider.declarationForSignature(candidate).getIsPublic()) candidate
			];
			final eligible = directive.getKind().match(StaticWildcardImport) ? [
				for (candidate in publicCandidates)
					if (!provider.declarationForSignature(candidate).getNoImportGlobal()) candidate
			] : publicCandidates;
			if (eligible.length > 0)
				return new TyImportedStaticMethod(provider, memberName, eligible);
		}
		return null;
	}
}
