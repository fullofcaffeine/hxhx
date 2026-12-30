import TyGenericBuildRequest.TyGenericBuildHelper;

using Lambda;

/**
	Selects runtime class values from the same declaration context as ordinary typing.

	A lexical value shadows a class literal, but cannot change the static target of
	`is`. Source spelling is used only to query the declaration index; the result
	carries the selected canonical identity into all later compiler stages.
**/
class TypedRuntimeTypeResolver {
	static function path(expression:HxExpr):Null<String> {
		return switch (expression) {
			case EParenthesized(inner, _): path(inner);
			case EIdent(name) | EEnumValue(name): name;
			case EField(owner, name):
				final parent = path(owner);
				parent == null ? null : parent + "." + name;
			case _: null;
		};
	}

	static function hasMember(owner:Null<TyNominalInfo>, name:String):Bool
		return owner != null
			&& (owner.hasField(name) || owner.propertyInfo(name) != null || owner.staticMethod(name) != null || owner.instanceMethod(name) != null);

	/**
		Keep same-module enum values in ordinary value lookup. The declaration index
		stores nullary constructors as fields and constructors with arguments as
		methods. Either form prevents a same-spelled imported class fallback.
	**/
	static function hasModuleEnumValue(context:TyperContext, name:String):Bool {
		final index = context.getIndex();
		if (index != null)
			for (owner in index.getDeclaredByModulePath(context.getModulePath()))
				if (owner.getIsEnum() && hasMember(owner, name))
					return true;
		return false;
	}

	/** Ordinary values shadow a declaration qualifier before runtime eligibility is considered. */
	static function visiblePath(expression:HxExpr, environment:TyFunctionEnv, context:TyperContext, namespace:TypedRuntimeTypeNamespace):Null<String> {
		final name = path(expression);
		if (name == null)
			return null;
		if (namespace == ValueExpression) {
			final parts = name.split(".");
			if (environment.resolveSymbol(parts[0]) != null || shadowsType(parts[0], environment, context))
				return null;
			if (parts.length == 1) {
				if (hasMember(context.currentClass(), name)
					|| context.moduleMember(name) != null
					|| context.importedStaticField(name) != null
					|| context.importedStaticMethod(name) != null
					|| hasModuleEnumValue(context, name))
					return null;
			} else {
				final member = parts.pop();
				if (hasMember(context.resolveType(parts.join(".")), member))
					return null;
			}
		}
		return name;
	}

	/**
		Select a static member's nominal owner without requiring a runtime class object.
		Abstracts can own static methods even though their type name is not a value.
		The same lexical and member shadowing rules still apply to their qualifiers.
	 */
	public static function resolveQualifier(expression:HxExpr, environment:TyFunctionEnv, context:TyperContext, ?member:String):Null<TyNominalInfo> {
		final alias = staticsAlias(expression, environment, context);
		if (alias != null)
			return alias;
		final name = visiblePath(expression, environment, context, ValueExpression);
		return name == null ? null : resolveTypeQualifier(name, environment, context, member);
	}

	/**
		Package wildcards and enclosing packages can select a module by its short
		name. Exact imports and using directives bind the type instead. Check
		visibility after selection so a private member cannot expose a same-named
		static on the alias target.
	 */
	static function memberOwner(path:String, member:String, context:TyperContext, environment:TyFunctionEnv, position:Null<HxPos>):Null<TyNominalInfo> {
		final declaration = context.resolveTypeDeclaration(path);
		final index = context.getIndex();
		if (index == null)
			return null;
		final root = TyTypeDeclarationCatalog.rootQualifiedPath(path);
		final direct = root ?? HxRootedPath.unrooted(path);
		final unqualified = path == direct && path.indexOf(".") < 0;
		final holder = if (declaration == null) {
			context.moduleValueHolder(direct, unqualified);
		} else if (declaration.getCanonicalName() == declaration.getModulePath()) {
			index.moduleFields(declaration.getModulePath());
		} else null;
		if (holder != null) {
			final module = holder.getModulePath();
			final qualified = !unqualified && direct == module;
			final shortName = unqualified
				&& (declaration == null || (path == declaration.getShortName() && module != context.getModulePath()))
				&& !context.importsLocalName(path)
				&& !context.getDirectives().exists(d -> HxModuleDirective.getKind(d).match(Using)
					&& HxModuleDirective.getPath(d) == module);
			if (qualified || shortName) {
				final field = holder.fieldInfo(member);
				final methods = holder.staticMethodCandidates(member);
				if (field != null || methods.length > 0) {
					final visible = field != null ? field.getIsPublic() : methods.exists(signature ->
						holder.declarationForSignature(signature)?.getIsPublic() == true);
					if (!visible
						&& module != context.getModulePath()
						&& position != null
						&& (environment == null || !environment.privateAccess))
						throw new TyperError(context.getFilePath(), position, "Cannot access private field " + member);
					return holder;
				}
			}
		}
		final provider = index.resolveDeclarationNominalProvider(declaration);
		if (holder != null && position != null && provider != null && hasMember(holder, member) && !hasMember(provider, member)) {
			final isAbstract = Std.isOfType(provider, TyAbstractInfo);
			if (provider.getIsEnum() || isAbstract || Std.downcast(provider, TyClassInfo)?.getIsInterface() == true) {
				final kind = provider.getIsEnum() ? "Enum" : isAbstract ? "Abstract" : "Class";
				throw new TyperError(context.getFilePath(), position, kind + "<" + provider.getFullName() + "> has no field " + member);
			}
		}
		if (holder != null && provider == null && position != null)
			throw new TyperError(context.getFilePath(), position, holder.getModulePath() + " is not a value");
		return provider;
	}

	/** Direct member calls and runtime class values must agree on the first visible receiver. */
	static function shadowsType(first:String, environment:TyFunctionEnv, context:TyperContext):Bool {
		final owner = context.currentClass();
		if (owner == null || HxRootedPath.isRooted(first))
			return false;
		final instance = !environment.isStaticContext();
		final own = owner.fieldInfo(first);
		final property = owner.propertyInfo(first);
		return (own != null && (instance || own.getIsStatic()))
			|| (property != null && (instance || property.getIsStatic()))
			|| (instance && context.instanceField(first, owner) != null);
	}

	/** Resolve a dotted type qualifier path, expanding `@:genericBuild` targets to their static owner. */
	public static function resolveTypeQualifier(path:String, environment:TyFunctionEnv, context:TyperContext, ?member:String,
			?position:HxPos):Null<TyNominalInfo> {
		if (shadowsType(path.split(".")[0], environment, context))
			return null;
		final resolved = member == null ? context.resolveType(path) : memberOwner(path, member, context, environment, position);
		final index = context.getIndex();
		if (resolved != null && index != null && index.isGenericBuild(resolved.getIdentity()) && index.hasGenericBuildExpander()) {
			final expanded = index.expandGenericBuild(resolved.getIdentity(), [], null, context, environment, null);
			return TyGenericBuildHelper.qualifierOwnerFromExpanded(expanded, index, context);
		}
		return resolved;
	}

	/**
		The class or enum whose statics a local or unannotated field holds (`var s = Something;`,
		`static var e = Dummy;`). Haxe 4.3.7 types such bindings as the class/enum statics, so
		field reads access static members or enum constructors without erasing to `Class<T>`/`Enum<T>`.
	**/
	public static function staticsAlias(expression:HxExpr, environment:TyFunctionEnv, ?context:TyperContext):Null<TyNominalInfo> {
		return switch expression {
			case EParenthesized(inner, _): staticsAlias(inner, environment, context);
			case EIdent(name):
				final symbol = environment == null ? null : environment.resolveSymbol(name);
				if (symbol != null)
					return symbol.getStaticsOwner();
				if (context == null || context.getIndex() == null)
					return null;
				final current = context.currentClass();
				if (current == null)
					return null;
				final own = current.fieldInfo(name);
				final isStatic = environment != null && environment.isStaticContext();
				final field = if (own != null) (isStatic && !own.getIsStatic() ? null : own) else (isStatic ? null : context.instanceField(name, current));
				field == null ? null : context.getIndex().getFieldInitializerTypes().staticsOwnerOf(field);
			case _: null;
		};
	}

	/** Returns no class fallback when ordinary value lookup already owns the name. */
	public static function resolve(expression:HxExpr, environment:TyFunctionEnv, context:TyperContext,
			namespace:TypedRuntimeTypeNamespace):Null<TypedRuntimeTypeTarget> {
		final path = visiblePath(expression, environment, context, namespace);
		if (path == null)
			return null;
		final selected = context.resolveType(path);
		// A rooted path (`HxRootedPath`) is resolved above; targets read the ordinary spelling.
		final name = HxRootedPath.unrooted(path);
		final index = context.getIndex();
		if (selected != null && index != null && index.isGenericBuild(selected.getIdentity()) && index.hasGenericBuildExpander()) {
			final expanded = index.expandGenericBuild(selected.getIdentity(), [], null, context, environment, null);
			return TyGenericBuildHelper.runtimeTypeTargetFromExpanded(expanded, name, index, namespace);
		}
		// Core names are language-defined. A resolved package or secondary type
		// with the same short spelling remains nominal; ordinary values won above.
		final canonical = selected == null ? name : selected.getIdentity().getCanonicalName();
		switch (canonical) {
			case "Array":
				return new TypedRuntimeTypeTarget(ArrayCore, name);
			case "String":
				return new TypedRuntimeTypeTarget(StringCore, name);
			case "Int" | "StdTypes.Int":
				return new TypedRuntimeTypeTarget(IntCore, name);
			case "Float" | "StdTypes.Float":
				return new TypedRuntimeTypeTarget(FloatCore, name);
			case "Bool" | "StdTypes.Bool":
				return new TypedRuntimeTypeTarget(BoolCore, name);
			case "Dynamic" | "StdTypes.Dynamic":
				return new TypedRuntimeTypeTarget(DynamicCore, name);
			case "Class":
				return new TypedRuntimeTypeTarget(ClassCore, name);
			case "Enum":
				return new TypedRuntimeTypeTarget(EnumCore, name);
			case _:
		}
		if (selected == null)
			return null;
		if (selected.getIsEnum())
			return new TypedRuntimeTypeTarget(EnumDeclaration(selected.getIdentity()), name);
		if (!Std.isOfType(selected, TyClassInfo) || selected.getIsEnum()) {
			if (namespace == TypeOperand)
				throw "unsupported runtime type target: " + selected.getFullName();
			return null;
		}
		return new TypedRuntimeTypeTarget(Nominal(selected.getIdentity()), name);
	}
}
