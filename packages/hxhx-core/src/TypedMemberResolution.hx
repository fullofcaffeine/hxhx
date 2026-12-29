/** Exact alternatives for data fields and unambiguous method selections. */
private enum MemberValue {
	DataField(field:TyFieldInfo, qualifyOwner:Bool, isEnumConstructor:Bool, nonRuntimeQualifier:Bool);
	StaticMethod(declaration:TyDeclarationInfo, qualifyOwner:Bool, nonRuntimeQualifier:Bool);
	InstanceMethod(declaration:TyDeclarationInfo, implicitReceiver:Null<TyType>);
	EnumConstructorValue(declaration:TyDeclarationInfo);
	UnresolvedAbstractField;
}

/**
	Preserve the member selected by shared typing, including imported aliases.
	Projection consumes this selection instead of repeating name lookup in a target.
 */
class TypedMemberResolution {
	final value:MemberValue;

	function new(value:MemberValue) {
		this.value = value;
	}

	/** Retain the receiver's abstract category without inventing a field or callable declaration. */
	public static function unresolvedAbstractField():TypedMemberResolution {
		return new TypedMemberResolution(UnresolvedAbstractField);
	}

	/** Retain a payload enum constructor used as a first-class function value (`list.map(A)`, `var f = E.A`). */
	public static function enumConstructorValue(declaration:TyDeclarationInfo):TypedMemberResolution {
		if (declaration == null || !declaration.getIsEnumConstructor())
			throw "enum constructor value resolution requires an exact enum constructor";
		return new TypedMemberResolution(EnumConstructorValue(declaration));
	}

	/** The exact enum constructor when used as a first-class function value, or null otherwise. */
	public function getEnumConstructorValue():Null<TyDeclarationInfo> {
		return switch (value) {
			case EnumConstructorValue(declaration): declaration;
			case _: null;
		};
	}

	/** Whether the receiver is an abstract on which no member of this name was found. */
	public function isUnresolvedAbstractField():Bool
		return value.match(UnresolvedAbstractField);

	public static function field(field:TyFieldInfo, qualifyOwner:Bool, isEnumConstructor:Bool = false, nonRuntimeQualifier:Bool = false):TypedMemberResolution {
		if (field == null || ((qualifyOwner || nonRuntimeQualifier) && !field.getIsStatic()))
			throw "member field resolution requires an exact field and a valid qualifier";
		return new TypedMemberResolution(DataField(field, qualifyOwner, isEnumConstructor, nonRuntimeQualifier));
	}

	/**
		Whether `field` can match as a Haxe switch constant pattern rather than a
		capture variable.

		Upstream Haxe 4.3.7 (`src/typing/matcher.ml`) matches a bare identifier as a
		constant pattern only when it resolves to an enum constructor, an `inline`
		static constant (including an enum-abstract value), a `static final` field, or
		a direct-read read-only static property (`(default, never)` or `(null, never)`).
		Static getter properties (`(get, never)`, `(dynamic, never)`) compile as
		accessor calls (`AccCall`), so Haxe 4.3.7 treats bare identifiers sharing their
		name as capture variables, just like instance fields, methods, and mutable
		static vars.
	**/
	public static function isSwitchConstantField(field:TyFieldInfo, isEnumConstructor:Bool = false):Bool {
		if (field == null)
			return false;
		if (isEnumConstructor)
			return true;
		if (!field.getIsStatic())
			return false;
		final getMode = field.getPropertyGet();
		final directReadNeverWrite = field.getPropertySet() == "never" && (getMode == "" || getMode == "default" || getMode == "null");
		return field.getIsInline() || field.getIsFinal() || directReadNeverWrite || field.getConstant().isEnumValue();
	}

	/**
		Whether a bare switch pattern identifier that resolved to this member is a
		constant pattern rather than a capture variable.
	**/
	public function isSwitchConstantPattern():Bool {
		return switch (value) {
			case DataField(field, _, isEnumConstructor, _):
				isSwitchConstantField(field, isEnumConstructor);
			case StaticMethod(_, _, _) | InstanceMethod(_, _) | EnumConstructorValue(_) | UnresolvedAbstractField:
				false;
		};
	}

	/** The typer alone can prove that an explicit abstract qualifier names a declaration rather than a value. */
	public static function method(declaration:TyDeclarationInfo, qualifyOwner:Bool, nonRuntimeQualifier:Bool = false):TypedMemberResolution {
		if (declaration == null || !declaration.getIsStatic() || declaration.getIsEnumConstructor())
			throw "member method resolution requires an exact static method";
		return new TypedMemberResolution(StaticMethod(declaration, qualifyOwner, nonRuntimeQualifier));
	}

	/**
		An abstract can own a static method without having a runtime class object.
		Use its exact selected owner before building the qualifier's module path as
		an expression. Ordinary class qualifiers and all value receivers keep their
		existing children and evaluation behavior.
	 */
	public function nonRuntimeQualifierRead(name:String, type:TyType, position:Null<HxPos>):Null<TypedExpr> {
		return switch (value) {
			case DataField(field, _, _, true): TypedExpr.nameRead(name, type, position, field, true);
			case StaticMethod(declaration, _, true): TypedExpr.staticMethodRead(name, declaration, type, position, true);
			case _: null;
		};
	}

	/** Instance selections keep their value receiver; targets still decide how to bind a method value. */
	public static function instanceMethod(declaration:TyDeclarationInfo, ?implicitReceiver:TyType):TypedMemberResolution {
		if (declaration == null || declaration.getIsStatic() || declaration.getIsEnumConstructor())
			throw "instance method resolution requires an exact instance method";
		return new TypedMemberResolution(InstanceMethod(declaration, implicitReceiver));
	}

	/** Imported aliases use the selected owner; same-class reads retain their lexical form. */
	public function nameRead(name:String, type:TyType, position:Null<HxPos>):TypedExpr {
		return switch (value) {
			case EnumConstructorValue(_): throw "enum constructor value must be eta-expanded by TypedBodyBuilder";
			case UnresolvedAbstractField: throw "unresolved abstract member requires an explicit receiver";
			case DataField(field, qualify, _, _): TypedExpr.nameRead(name, type, position, field, qualify);
			case StaticMethod(declaration, qualify, _): TypedExpr.staticMethodRead(name, declaration, type, position, qualify);
			case InstanceMethod(declaration, receiver):
				if (receiver == null || receiver.isUnknown())
					throw "instance method selection requires its receiver";
				TypedExpr.instanceMethodRead(TypedExpr.thisValue(receiver, position), name, declaration, type, position);
		};
	}

	/** Retain the receiver child so value evaluation is never discarded by member projection. */
	public function fieldRead(object:TypedExpr, name:String, type:TyType, position:Null<HxPos>):TypedExpr {
		return switch (value) {
			case EnumConstructorValue(_): throw "enum constructor value must be eta-expanded by TypedBodyBuilder";
			case UnresolvedAbstractField: TypedExpr.unresolvedAbstractFieldRead(object, name, type, position);
			case DataField(field, _, _, _): TypedExpr.fieldRead(object, name, type, position, field);
			case StaticMethod(declaration, _, _):
				// A private module qualifier can lack a runtime type even when its static member is fully resolved.
				final signature = type.isUnknown() ? TyCallableSignature.fromDeclaration(declaration).getFunctionType() : type;
				TypedExpr.staticMethodRead(name, declaration, signature, position, false, object);
			case InstanceMethod(declaration, _): TypedExpr.instanceMethodRead(object, name, declaration, type, position);
		};
	}
}
