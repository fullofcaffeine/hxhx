/**
	Inversion-of-control request passed from `TyperIndex` to the Stage3 `@:genericBuild` runner.

	Why
	- `packages/hxhx-core` owns parsing, indexing, and typing, while `packages/hxhx` owns native
	  project-macro plugin compilation and execution (`Stage3GenericBuildRunner`). Passing this
	  small record through a callback installed by `Stage3Compiler` keeps `hxhx-core` completely
	  independent of macro plugins and avoids mega-file gravity in `TyperIndex.hx` / `TyperStage.hx`.

	What
	- Carries the `@:genericBuild` target declaration (`targetIdentity`, `targetClass`,
	  `targetModule`), the resolved type arguments applied at the use site, optional constructor
	  call arguments (`callArguments` when triggered by `new GenericType(...)`, `null` for
	  type-hint or class-value reads), the caller's typing context and optional local scope
	  (`useScope`, so `Context.typeof` inside constructor `@:genericBuild` resolves local
	  variables), and the use-site diagnostic position.
**/
typedef TyGenericBuildRequest = {
	final targetIdentity:TyNominalTypeId;
	final targetClass:HxClassDecl;
	final targetModule:ResolvedModule;
	final typeArguments:Array<TyType>;
	final callArguments:Null<Array<HxExpr>>;
	final useContext:TyperContext;
	final useScope:Null<TyFunctionEnv>;
	final ?useTypeParameters:Array<TyTypeParameterId>;
	final position:HxPos;
}

/**
	Metadata and runtime-type-target helpers for `@:genericBuild` expansion in `hxhx-core`.

	Keeping these helpers in a small dedicated module keeps `TyperIndex.hx` and
	`TypedRuntimeTypeResolver.hx` focused on lookup and dispatch rather than metadata parsing or
	core-type mapping details.
**/
class TyGenericBuildHelper {
	/**
		Extract the raw call expression inside `@:genericBuild(...)` from class metadata, or
		`null` when the class does not carry `@:genericBuild(...)`.

		Accepts both `@:genericBuild(Foo.bar())` and `:genericBuild(Foo.bar())` spellings produced
		by the parser and macro definition importer.
	**/
	public static function extractMetadataExpr(metadata:Array<String>):Null<String> {
		if (metadata == null)
			return null;
		for (entry in metadata) {
			if (entry == null)
				continue;
			var clean = StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			final open = clean.indexOf("(");
			if (open < 0 || !StringTools.endsWith(clean, ")"))
				continue;
			if (StringTools.trim(clean.substring(0, open)) != "genericBuild")
				continue;
			final inner = StringTools.trim(clean.substring(open + 1, clean.length - 1));
			if (inner.length > 0)
				return inner;
		}
		return null;
	}

	/**
		Map the `TyType` returned by a `@:genericBuild` macro in a class-value read (`var s = C;`,
		`var d = C3;`, `(x is C)`) to its `TypedRuntimeTypeTarget`.

		Returns `null` when the expanded type is not a valid runtime type value in `ValueExpression`
		position, and fails closed in `TypeOperand` position (`is`).
	**/
	public static function runtimeTypeTargetFromExpanded(expanded:Null<TyType>, sourceName:String, index:TyperIndex,
			namespace:TypedRuntimeTypeNamespace):Null<TypedRuntimeTypeTarget> {
		if (expanded == null || expanded.isUnknown()) {
			if (namespace == TypeOperand)
				throw "unsupported runtime type target from @:genericBuild: " + sourceName;
			return null;
		}
		final revealed = TyAliasExpansion.reveal(expanded);
		if (revealed.isDynamic())
			return new TypedRuntimeTypeTarget(DynamicCore, sourceName);
		if (revealed.isPrimitive()) {
			return switch revealed.getDisplay() {
				case "String": new TypedRuntimeTypeTarget(StringCore, sourceName);
				case "Int": new TypedRuntimeTypeTarget(IntCore, sourceName);
				case "Float": new TypedRuntimeTypeTarget(FloatCore, sourceName);
				case "Bool": new TypedRuntimeTypeTarget(BoolCore, sourceName);
				case _:
					if (namespace == TypeOperand)
						throw "unsupported runtime type target from @:genericBuild: " + revealed.getDisplay();
					null;
			};
		}
		final identity = revealed.getNominalIdentity();
		if (identity == null) {
			if (namespace == TypeOperand)
				throw "unsupported runtime type target from @:genericBuild: " + revealed.getDisplay();
			return null;
		}
		switch identity.getCanonicalName() {
			case "Array":
				return new TypedRuntimeTypeTarget(ArrayCore, sourceName);
			case "String":
				return new TypedRuntimeTypeTarget(StringCore, sourceName);
			case "Int" | "StdTypes.Int":
				return new TypedRuntimeTypeTarget(IntCore, sourceName);
			case "Float" | "StdTypes.Float":
				return new TypedRuntimeTypeTarget(FloatCore, sourceName);
			case "Bool" | "StdTypes.Bool":
				return new TypedRuntimeTypeTarget(BoolCore, sourceName);
			case "Dynamic" | "StdTypes.Dynamic":
				return new TypedRuntimeTypeTarget(DynamicCore, sourceName);
			case "Class":
				return new TypedRuntimeTypeTarget(ClassCore, sourceName);
			case "Enum":
				return new TypedRuntimeTypeTarget(EnumCore, sourceName);
			case _:
		}
		final info = index == null ? null : index.getByFullName(identity.getCanonicalName());
		if (info == null)
			return null;
		if (info.getIsEnum())
			return new TypedRuntimeTypeTarget(EnumDeclaration(info.getIdentity()), sourceName);
		if (!Std.isOfType(info, TyClassInfo)) {
			if (namespace == TypeOperand)
				throw "unsupported runtime type target: " + info.getFullName();
			return null;
		}
		return new TypedRuntimeTypeTarget(Nominal(info.getIdentity()), sourceName);
	}

	/**
		Map the `TyType` returned by a `@:genericBuild` macro in a static-access qualifier position
		(`C.fromCharCode(65)` or `var s = C; s.fromCharCode(65);`) to its nominal static owner.
	**/
	public static function qualifierOwnerFromExpanded(expanded:Null<TyType>, index:TyperIndex, context:TyperContext):Null<TyNominalInfo> {
		if (expanded == null || expanded.isUnknown())
			return null;
		final revealed = TyAliasExpansion.reveal(expanded);
		if (revealed.isDynamic())
			return null;
		if (revealed.isPrimitive()) {
			final display = revealed.getDisplay();
			return display == "String" && context != null ? context.resolveType("String") : null;
		}
		final identity = revealed.getNominalIdentity();
		if (identity == null || index == null)
			return null;
		final direct = index.getByFullName(identity.getCanonicalName());
		return direct != null ? direct : (context == null ? null : context.resolveType(identity.getCanonicalName()));
	}
}
