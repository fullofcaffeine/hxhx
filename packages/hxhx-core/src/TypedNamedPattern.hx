/** The declaration selected by a named pattern, before target representation is chosen. */
enum TypedNamedPatternKind {
	Constructor(owner:TyNominalTypeId, name:String, index:Int, arity:Int);
	Constant(field:TyFieldInfo);
}

/**
	Keep enum constructors distinct from enum-abstract constants.

	An ordinary enum constructor identifies one member of one declaration. An
	enum-abstract constant retains the resolved field and its primitive value.
	Targets consume these facts instead of inferring meaning from a case label.
 */
class TypedNamedPattern {
	final kind:TypedNamedPatternKind;
	final argumentTypes:Null<Array<TyType>>;

	public function new(kind:TypedNamedPatternKind, ?argumentTypes:Array<TyType>) {
		this.kind = kind;
		this.argumentTypes = argumentTypes == null ? null : argumentTypes.copy();
	}

	public function getKind():TypedNamedPatternKind
		return kind;

	/** Substituted enum-constructor payload types when resolved from a `PEnumExtract` occurrence. */
	public function getArgumentTypes():Null<Array<TyType>>
		return argumentTypes == null ? null : argumentTypes.copy();

	public function withArgumentTypes(types:Null<Array<TyType>>):TypedNamedPattern
		return new TypedNamedPattern(kind, types);

	public function substituteTypes(bindings:haxe.ds.StringMap<TyType>):TypedNamedPattern {
		if (argumentTypes == null)
			return this;
		return new TypedNamedPattern(kind, [for (type in argumentTypes) TyTypeSubstitution.apply(type, bindings)]);
	}

	public function getSemanticKey():String {
		return CompilerCacheIdentity.encode(switch kind {
			case Constructor(owner, name, index, arity):
				[
					"enum-constructor",
					owner.getCanonicalName(),
					name,
					Std.string(index),
					Std.string(arity)
				];
			case Constant(field):
				[
					"enum-constant",
					field.getCanonicalKey(),
					field.getConstant().getCanonicalIdentity()
				];
		});
	}
}
