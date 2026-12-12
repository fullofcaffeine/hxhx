import TyTypeDeclaration.TyTypeResolutionContext;

/**
	Resolve named type uses with one isolated finite graph per operation.
	Alias bodies use their defining module and exact parameters. Recursive edges
	retain references, while ordinary aliases remain transparent to consumers.
	An unsuccessful resolution cannot leave partly bound definitions in this
	shared facade or affect the next request.
 */
class TyTypeUseResolver {
	final catalog:TyTypeDeclarationCatalog;
	final genericBuildExpander:Null<(TyNominalTypeId, Array<TyType>, TyTypeResolutionContext) -> Null<TyType>>;

	public function new(catalog:TyTypeDeclarationCatalog, ?genericBuildExpander:(TyNominalTypeId, Array<TyType>, TyTypeResolutionContext) -> Null<TyType>) {
		this.catalog = catalog;
		this.genericBuildExpander = genericBuildExpander;
	}

	public function resolve(type:TyType, context:TyTypeResolutionContext):TyResolvedTypeUse {
		return new TyTypeUseResolution(catalog, false, false, genericBuildExpander).resolve(type, context);
	}

	/** Resolve parsed bounds without reconstructing type-hint text. */
	public function resolveParsed(syntax:HxTypeSyntax, context:TyTypeResolutionContext, scopeIdentity:String):TyResolvedTypeUse {
		return new TyTypeUseResolution(catalog, false, false, genericBuildExpander).resolveParsed(syntax, context, scopeIdentity);
	}

	/**
		Resolve parsed macro type syntax while keeping typedef applications (`TType`) unexpanded
		and enforcing required nominal type-parameter arity (used by `Context.resolveType`).
	**/
	public function resolveParsedPreservingAliases(syntax:HxTypeSyntax, context:TyTypeResolutionContext, scopeIdentity:String):TyResolvedTypeUse {
		return new TyTypeUseResolution(catalog, true, true, genericBuildExpander).resolveParsed(syntax, context, scopeIdentity);
	}

	/**
		Build a sealed `TType` alias application for a typedef declaration using its own type
		parameters (used by `Context.getType`).
	**/
	public function resolveAliasDeclaration(declaration:TyTypeDeclaration):TyType {
		return new TyTypeUseResolution(catalog, true, false, genericBuildExpander).resolveAliasDeclaration(declaration);
	}

	/** Validate unused alias bodies and default names before publishing declarations. */
	public function validateDeclaration(declaration:TyTypeDeclaration):Void {
		new TyTypeUseResolution(catalog, false, false, genericBuildExpander).validateDeclaration(declaration);
	}
}
