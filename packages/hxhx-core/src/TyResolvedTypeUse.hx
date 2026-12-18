/** One constrained typedef application observed during alias resolution, for bound checking. */
typedef TyConstrainedAliasApplication = {
	final declaration:TyTypeDeclaration;
	final arguments:Array<TyType>;
	final position:HxPos;
};

/**
	A normalized semantic type plus the source declarations used to obtain it.

	For Alias = Original, equality uses Original's TyType identity. Dependency
	collection can still observe both Alias and Original through this separate
	record. Arrays are copied so later callers cannot change earlier evidence.
 */
class TyResolvedTypeUse {
	final type:TyType;
	final declarations:Array<TyTypeDeclaration>;
	final position:HxPos;
	final constrainedAliasApplications:Array<TyConstrainedAliasApplication>;

	public function new(type:TyType, declarations:Array<TyTypeDeclaration>, position:HxPos,
			?constrainedAliasApplications:Array<TyConstrainedAliasApplication>) {
		this.type = type;
		this.declarations = declarations.copy();
		this.position = position;
		this.constrainedAliasApplications = constrainedAliasApplications == null ? [] : [
			for (entry in constrainedAliasApplications)
				{declaration: entry.declaration, arguments: entry.arguments.copy(), position: entry.position}
		];
	}

	public function getType():TyType
		return type;

	public function getDeclarations():Array<TyTypeDeclaration>
		return declarations.copy();

	public function getPosition():HxPos
		return position;

	public function getConstrainedAliasApplications():Array<TyConstrainedAliasApplication> {
		return [
			for (entry in constrainedAliasApplications)
				{declaration: entry.declaration, arguments: entry.arguments.copy(), position: entry.position}
		];
	}
}
