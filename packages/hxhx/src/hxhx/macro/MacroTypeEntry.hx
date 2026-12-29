package hxhx.macro;

/** What one type handle names (`MacroTypeHandles`). */
enum MacroTypeEntry {
	/** A class, interface, enum, or abstract of the request's index. */
	Nominal(info:TyNominalInfo);

	/** The static implementation class (`_Impl_`) of an abstract, serialized as a `class` record. */
	AbstractImpl(info:TyAbstractInfo);

	/** `Int`, `Float`, `Bool`, `Void` (abstracts of `StdTypes`), or `String`; `info` when the index has it. */
	Primitive(name:String, info:Null<TyNominalInfo>);

	/** `StdTypes`' `Null<T>`. */
	NullAbstract(info:Null<TyNominalInfo>);

	/** Private statics typedef issued by an interpreter frame. Its argument
		belongs to the saved semantic type, not the typedef's parameter list. */
	AbstractValue(type:TyType);

	/** The followed anonymous view has the same abstract identity as its typedef. */
	AbstractStatics(type:TyType);

	Alias(definition:TyAliasDefinition);
	Anonymous(type:TyType);
	Mono(type:TyType);
	TypeParameter(type:TyType);

	/** The member (`statics` false) or static fields of a class; none for a type parameter. */
	Fields(info:Null<TyNominalInfo>, statics:Bool);

	/** Non-primary `@:overload` / `overload` method signatures attached to one `ClassField.overloads` ref. */
	Overloads(info:TyNominalInfo, declarations:Array<TyDeclarationInfo>);

	/** Force a body only when a macro asks for this method's ClassField.expr(). */
	MethodExpression(info:TyNominalInfo, declaration:TyDeclarationInfo);

	/** The entry call or a typed field initializer in a sealed generation. */
	GenerationExpression(expression:TypedExpr, at:haxe.macro.Expr.Position, scope:String);

	/** Constant-expression type argument (`Const` / `@:genericBuild` `<Rest>`), exposed as `TInst` with `KExpr`. */
	ConstExpr(rawLiteral:String);
}
