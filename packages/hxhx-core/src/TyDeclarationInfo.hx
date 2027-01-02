/**
	Shared semantic record for a function declaration, including bodyless native
	or extern operator helpers.

	This record keeps the exact declaration identity, resolved signature,
	metadata, position, and parsed source declaration together. The parsed node
	is provenance/body input for later shared typing; it is not a backend binding
	key.
**/
class TyDeclarationInfo {
	/** Only the declaration index can validate an omitted position before aliases disappear. */
	@:allow(TyperIndex)
	public var hasCallerPosition(default, null):Bool = false;

	public function explicitArgumentCount():Int
		return signature.getArgs().length - (hasCallerPosition ? 1 : 0);

	final identity:TyDeclarationId;
	final owner:TyNominalTypeId;
	final signature:TyFunSig;
	final macroSignature:Null<TyFunSig>;
	final metadata:Array<String>;
	final nativeName:TyNativeName;
	var sourceDeclaration:HxFunctionDecl;
	final implementation:Null<TyDeclarationInfo>;
	final position:HxPos;
	final isInline:Bool;
	final isPublic:Bool;
	final isModuleLevel:Bool;
	final modulePath:String;
	final isEnumConstructor:Bool;
	final typeParameters:Array<TyTypeParameterId>;
	final resolvedConstraints:haxe.ds.StringMap<Array<TyType>>;

	public function new(identity:TyDeclarationId, owner:TyNominalTypeId, signature:TyFunSig, metadata:Array<String>, sourceDeclaration:HxFunctionDecl,
			position:HxPos, isInline:Bool, isPublic:Bool, modulePath:String, resolvedConstraints:haxe.ds.StringMap<Array<TyType>>,
			isEnumConstructor:Bool = false, ?typeParameters:Array<TyTypeParameterId>, ?implementation:TyDeclarationInfo, ?macroSignature:TyFunSig) {
		this.identity = identity;
		this.owner = owner;
		this.signature = signature;
		this.macroSignature = macroSignature;
		this.metadata = metadata == null ? [] : metadata.copy();
		this.nativeName = new TyNativeName(this.metadata);
		this.sourceDeclaration = sourceDeclaration;
		this.implementation = implementation;
		if (implementation != null
			&& (!implementation.getOwner().equals(owner)
				|| implementation.getSignature().getName() != signature.getName()
				|| implementation.getIsStatic() != signature.getIsStatic()
				|| implementation.getImplementation() != implementation))
			throw "overload implementation must be its exact primary member";
		this.position = position == null ? HxPos.unknown() : position;
		this.isInline = isInline;
		this.isPublic = isPublic;
		this.isModuleLevel = HxFunctionDecl.getIsModuleLevel(sourceDeclaration);
		this.modulePath = modulePath == null ? "" : StringTools.trim(modulePath);
		this.isEnumConstructor = isEnumConstructor;
		this.typeParameters = typeParameters == null ? [] : typeParameters.copy();
		this.resolvedConstraints = [for (key => bounds in resolvedConstraints) key => bounds.copy()];
		if (this.modulePath.length == 0)
			throw "typed declaration information requires a module identity";
		if (isEnumConstructor && !signature.getIsStatic())
			throw "typed enum constructor declaration must be static";
	}

	public function getIdentity():TyDeclarationId
		return identity;

	public function getOwner():TyNominalTypeId
		return owner;

	/** The signature this compile types and selects the declaration by; see `getMacroSignature()` for a macro function. */
	public function getSignature():TyFunSig
		return signature;

	/**
		The written signature of a macro function, which its call sites satisfy (`TyMacroCallSignature`).
		In a target compile, `getSignature()` is instead the macro function's target view
		(`TyMacroTargetView`). For every other declaration both are the same object.
	**/
	public function getMacroSignature():TyFunSig
		return macroSignature == null ? signature : macroSignature;

	/** Whether this is a macro function that this compile sees through its target view, without its body. */
	public function hasMacroTargetView():Bool
		return macroSignature != null;

	public function getMetadata():Array<String>
		return metadata.copy();

	/** Indexing freezes a native member name before callers can mutate source metadata. */
	public function getNativeName():TyNativeName
		return nativeName;

	public function getSourceDeclaration():HxFunctionDecl
		return sourceDeclaration;

	/**
		Rebind the parsed function node after lazy expression-macro expansion rewrites a method's
		body or default-argument expressions in place.

		Why
		- Lazily loaded modules are indexed as soon as typing discovers them, before expression
		  macros inside their bodies are expanded. Updating only the parsed node preserves
		  `TyDeclarationId`, `TyNominalTypeId`, `TyFunSig`, and every overload record pointing to
		  this primary declaration without rebuilding `TyperIndex`.

		Invariants
		- `updated` must be non-null and preserve the declaration's name, staticness, and
		  module-level flag; callers must not use this to alter a declaration's identity.
	**/
	public function rebindSourceDeclaration(updated:HxFunctionDecl):Void {
		if (updated == null)
			throw "cannot rebind null source declaration for " + identity.getCanonicalKey();
		if (HxFunctionDecl.getName(updated) != signature.getName()
			|| HxFunctionDecl.getIsStatic(updated) != signature.getIsStatic()
			|| HxFunctionDecl.getIsModuleLevel(updated) != isModuleLevel)
			throw "cannot rebind source declaration with mismatched identity for " + identity.getCanonicalKey();
		sourceDeclaration = updated;
	}

	/** Alternatives own a call signature; only this primary declaration owns the executable body. */
	public function getImplementation():TyDeclarationInfo
		return implementation == null ? this : implementation;

	/** Do not publish a callable with an unproved body ABI as if it were a host extern. */
	public function requireSupportedImplementation(?call:TypedNamedCallBinding):Void {
		if (implementation != null && implementation.getHasBody() && (call == null || !call.routesCallback(this)))
			throw "Overload implementation routing is not yet supported: " + identity.getCanonicalKey();
	}

	public function getPosition():HxPos
		return position;

	public function getIsStatic():Bool
		return signature.getIsStatic();

	public function getIsInline():Bool
		return isInline;

	/** Member-level extern authority; an enclosing extern class is a separate owner fact. */
	public function getIsExtern():Bool {
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			if (clean == "extern")
				return true;
		}
		return false;
	}

	/** Whether Haxe permits the method implementation to be replaced per instance. **/
	public function getIsDynamic():Bool {
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			if (clean == "dynamic")
				return true;
		}
		return false;
	}

	/** Whether code in another module may name this declaration. **/
	public function getIsPublic():Bool
		return isPublic;

	/** Indexing freezes whether a plain module import can expose this declaration as a bare function. */
	public function getIsModuleLevel():Bool
		return isModuleLevel;

	/** Haxe module that owns the declaration, distinct from a secondary type's canonical path. **/
	public function getModulePath():String
		return modulePath;

	/** Whether this exact static declaration constructs a value of its owning enum. **/
	public function getIsEnumConstructor():Bool
		return isEnumConstructor;

	/** Whether `import Owner.*` must withhold this method from bare-name lookup. **/
	public function getNoImportGlobal():Bool {
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			if (clean == "noImportGlobal")
				return true;
		}
		return false;
	}

	/** Whether the declaration supplies Haxe code instead of target-native `;` behavior. */
	public function getHasBody():Bool
		return HxFunctionDecl.getHasBody(sourceDeclaration);

	/** Call-inferred parameters: method binders, or enum binders instantiated by a constructor. **/
	public function getTypeParameters():Array<String>
		return [for (parameter in typeParameters) parameter.getName()];

	/** Exact call-inferred binder identities in declared order; enum constructors retain their owner binders. **/
	public function getTypeParameterIds():Array<TyTypeParameterId>
		return typeParameters.copy();

	/** Source-level method type-parameter constraints retained by the shared parser bridge. **/
	public function getTypeParameterConstraints():haxe.ds.StringMap<String>
		return HxFunctionTypeParamMetadata.constraints(metadata);

	/** Every bound is resolved in the declaring module; copied lists protect declaration-owned facts. */
	public function getResolvedTypeParameterConstraints():haxe.ds.StringMap<Array<TyType>>
		return [for (key => bounds in resolvedConstraints) key => bounds.copy()];
}
