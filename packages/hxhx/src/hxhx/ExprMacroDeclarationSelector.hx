package hxhx;

/** Names visible at one source point; production lexical traversal must supply this contract. */
typedef ExprMacroSelectionScope = {
	final visibility:ExprMacroScopeVisibility;
	final isStaticContext:Bool;

	/** Lazily freeze the enclosing lexical prefix for `Context.typeof` and receiver inference. */
	final ?snapshotCallSite:() -> Null<TyMacroCallSiteScope>;
}

/**
	Find an unambiguous static macro (public, or private from its own class)
	through existing declaration lookup. Only a callee is inspected: receiver
	values and syntax arguments are never inferred or executed, and a receiver
	path whose last segment is not type-shaped is never resolved as a type.
	Null leaves ordinary/unresolved calls to normal typing. The caller owns module
	preparation and exact lexical visibility. Production expansion reaches this
	through `Stage3ExprMacroPass`; executing the selected macro is a later owner.
	Mixed field/method imports fail explicitly until their shared lookup owner
	provides one ordered member result; independent queries cannot prove a winner.
	Ordinary mode uses the same visibility rules for a helper whose parameters
	can supply an implicit macro's destination. Overload groups stay with the typer.
**/
function select(callee:HxExpr, context:TyperContext, scope:ExprMacroSelectionScope, ordinary:Bool = false):Null<TyDeclarationInfo> {
	final names = switch scope.visibility {
		case Known(names): names;
		case Unavailable(reason): throw reason;
	};
	return switch callee {
		case EParenthesized(inner, _): select(inner, context, scope, ordinary);
		case EIdent(name):
			if (names.indexOf(name) >= 0) {
				null;
			} else {
				final owner = context.currentClass();
				final field = owner == null ? null : owner.fieldInfo(name);
				if ((!scope.isStaticContext && (context.instanceMethodOwner(name) != null || context.instanceField(name, owner) != null))
					|| (field != null && (field.getIsStatic() || !scope.isStaticContext))) {
					null;
				} else if (owner != null && owner.staticMethodCandidates(name).length > 0) {
					declaration(owner, owner.staticMethodCandidates(name), true, ordinary);
				} else if (context.moduleEnumConstructorMethod(name) != null) {
					null;
				} else {
					final imported = context.importedStaticMethod(name);
					final selected = imported == null ? null : declaration(imported.getProvider(), imported.getCandidates(), false, ordinary);
					if (selected != null && context.importedStaticField(name) != null) {
						if (ordinary)
							return null;
						throw "expression macro selection does not yet resolve mixed field and method imports";
					}
					selected;
				}
			}
		case EField(receiver, name):
			final path = typePath(receiver);
			final segments = path == null ? [] : path.split(".");
			if (path == null
				|| valueRoot(segments[0], context, scope, names)
				|| !TyperStage.isUpperStartName(segments[segments.length - 1])) {
				null;
			} else {
				final owner = context.resolveType(path);
				if (owner == null || owner.fieldInfo(name) != null) {
					null;
				} else {
					final current = context.currentClass();
					final ownClass = current != null && current.getFullName() == owner.getFullName();
					declaration(owner, owner.staticMethodCandidates(name), ownClass, ordinary);
				}
			}
		case _: null;
	};
}

/** A value-bound root must stay on ordinary typing, without inferring its receiver. */
private function valueRoot(name:String, context:TyperContext, scope:ExprMacroSelectionScope, names:Array<String>):Bool {
	if (names.indexOf(name) >= 0)
		return true;
	final owner = context.currentClass();
	final field = owner == null ? null : owner.fieldInfo(name);
	return (field != null && (field.getIsStatic() || !scope.isStaticContext))
		|| (owner != null && owner.staticMethodCandidates(name).length > 0)
		|| (!scope.isStaticContext && (context.instanceField(name, owner) != null || context.instanceMethodOwner(name) != null))
		|| context.importedStaticField(name) != null
		|| context.importedStaticMethod(name) != null
		|| context.moduleEnumConstructorMethod(name) != null;
}

/**
	Capture before recursion; parameter matching and runtime dispatch are later owners.

	Checks static macro selection first (with zero type inference). When static selection returns
	`null` and the program index contains an instance macro with the call's method name, infers the
	receiver type inside a speculative copy of the call-site scope, walks superclasses for a unique
	instance `macro` method, and prepends the receiver expression as the macro's `ethis` argument.
	An explicit `using` can also supply a static macro for a primitive receiver.
**/
function capture(call:HxExpr, context:TyperContext, scope:ExprMacroSelectionScope, ?loader:ModuleLoader):Null<SelectedExprMacroCall> {
	return switch call {
		case ECall(callee, arguments):
			final selected = select(callee, context, scope);
			if (selected != null) new SelectedExprMacroCall(selected, call,
				arguments); else selectInstanceCall(call, callee, arguments, context, scope, loader);
		case _: null;
	};
}

/**
	Select a `@:resolve` / `@:op(a.b)` macro on a non-callee field read `receiver.name`.

	Guards behind the O(1) `TyperIndex.hasResolveMacro()` flag so programs without macro field
	readers incur zero receiver inference. When the receiver resolves to an abstract declaring a
	`macro` field reader and `name` is not an existing member of that abstract, returns a
	`SelectedExprMacroCall` with arguments `[receiver, EString(name)]`.
**/
function captureResolveField(fieldExpr:HxExpr, context:TyperContext, scope:ExprMacroSelectionScope, ?loader:ModuleLoader):Null<SelectedExprMacroCall> {
	final index = context.getIndex();
	if (index == null || !index.hasResolveMacro())
		return null;
	final names = switch scope.visibility {
		case Known(known): known;
		case Unavailable(_): return null;
	};
	return switch fieldExpr {
		case EField(receiver, name, range):
			final staticPath = typePath(receiver);
			if (staticPath != null) {
				final segments = staticPath.split(".");
				if (!valueRoot(segments[0], context, scope, names)
					&& TyperStage.isUpperStartName(segments[segments.length - 1])
					&& context.resolveType(staticPath) != null)
					return null;
			}
			final receiverType = inferReceiverType(receiver, context, scope, loader);
			final receiverOwner = resolveReceiverNominal(receiverType, index);
			if (receiverOwner == null)
				return null;
			final abstractInfo = Std.downcast(receiverOwner, TyAbstractInfo);
			if (abstractInfo == null)
				return null;
			final reader = abstractInfo.getFieldReader();
			if (reader == null || reader.getMetadata().indexOf("macro") < 0)
				return null;
			if (abstractInfo.fieldInfo(name) != null
				|| abstractInfo.propertyInfo(name) != null
				|| abstractInfo.instanceMethodCandidates(name).length > 0
				|| abstractInfo.staticMethodCandidates(name).length > 0
				|| hasForwardedField(abstractInfo, receiverType, name, index))
				return null;
			// `@:resolve` and `@:op(a.b)` on an abstract are field-resolution hooks rather
			// than direct member calls, so Haxe 4.3.7 allows them without `public` even
			// when accessed from outside the abstract (for example `unit.issues.Issue3753`).
			new SelectedExprMacroCall(reader, fieldExpr, [receiver, HxExpr.EString(name, false, range)]);
		case _: null;
	};
}

private function selectInstanceCall(call:HxExpr, callee:HxExpr, arguments:Array<HxExpr>, context:TyperContext, scope:ExprMacroSelectionScope,
		loader:Null<ModuleLoader>):Null<SelectedExprMacroCall> {
	final index = context.getIndex();
	if (index == null)
		return null;
	final names = switch scope.visibility {
		case Known(known): known;
		case Unavailable(_): return null;
	};
	return switch unwrapParens(callee) {
		case EField(receiver, name):
			final extension = primitiveExtension(context, name);
			if (extension == null && !index.hasInstanceMacroNamed(name))
				return null;
			final receiverType = inferReceiverType(receiver, context, scope, loader);
			if (extension != null
				&& receiverType != null
				&& receiverType.isPrimitive()
				&& extension.getSignature().getArgs()[0].getSemanticKey() == receiverType.getSemanticKey()) {
				final provider = TyReceiverMemberLookup.owner(receiverType, context);
				if (provider != null
					&& (provider.fieldInfo(name) != null
						|| provider.propertyInfo(name) != null
						|| provider.instanceMethodCandidates(name).length > 0))
					return null;
				return new SelectedExprMacroCall(extension, call, [receiver].concat(arguments));
			}
			final receiverOwner = resolveReceiverNominal(receiverType, index);
			if (receiverOwner == null)
				return null;
			final picked = lookupInstanceMacro(receiverOwner, name, context, index);
			picked == null ? null : new SelectedExprMacroCall(picked, call, [receiver].concat(arguments));
		case EIdent(name):
			if (scope.isStaticContext || names.indexOf(name) >= 0 || !index.hasInstanceMacroNamed(name))
				return null;
			final current = context.currentClass();
			if (current == null)
				return null;
			final picked = lookupInstanceMacro(current, name, context, index);
			picked == null ? null : new SelectedExprMacroCall(picked, call, [HxExpr.EThis].concat(arguments));
		case _: null;
	};
}

/**
	Only probe a receiver when the leading explicit provider has one public
	static macro with a concrete primitive target parameter. Its written
	parameter receives syntax. Ordinary providers and overloads stay with the
	typer, which can rank them with the full argument list.
**/
private function primitiveExtension(context:TyperContext, name:String):Null<TyDeclarationInfo> {
	final groups = context.extensionMethods(name);
	if (groups.length == 0)
		return null;
	final group = groups[0];
	final candidates = group.getCandidates();
	if (candidates.length != 1 || !candidates[0].getArgs()[0].isPrimitive())
		return null;
	final method = group.getDeclaringProvider().declarationForSignature(candidates[0]);
	if (!TyMacroCallSignature.isMacro(method)
		|| !method.hasMacroTargetView()
		|| !method.getIsPublic()
		|| method.getSourceDeclaration() == null
		|| !HxFunctionDecl.getIsStatic(method.getSourceDeclaration())
		|| context.extensionFields(name).length != 0)
		return null;
	return method;
}

private function unwrapParens(expression:HxExpr):HxExpr {
	var current = expression;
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

function inferReceiverType(receiver:HxExpr, context:TyperContext, scope:ExprMacroSelectionScope, loader:Null<ModuleLoader>):Null<TyType> {
	if (scope.snapshotCallSite == null)
		return null;
	final callSite = scope.snapshotCallSite();
	if (callSite == null)
		return null;
	return try {
		final baseScope = TyMacroCallSiteBuilder.buildCallSiteScope(callSite, context, loader);
		TyMacroCallSiteBuilder.typeExpressionInScope(receiver, baseScope, context, loader, HxPos.unknown());
	} catch (_:TyperError) {
		null;
	} catch (_:String) {
		null;
	};
}

private function resolveReceiverNominal(receiverType:Null<TyType>, index:TyperIndex):Null<TyNominalInfo> {
	if (receiverType == null || receiverType.isUnknown() || receiverType.isDynamic() || receiverType.isUnresolved())
		return null;
	final revealed = TyAliasExpansion.revealNonNullable(receiverType);
	if (revealed.getClassValueScheme() != null || revealed.isAbstractMeta())
		return null;
	final identity = revealed.getNominalIdentity();
	return identity == null ? null : index.getByFullName(identity.getCanonicalName());
}

private function lookupInstanceMacro(start:TyNominalInfo, name:String, context:TyperContext, index:TyperIndex):Null<TyDeclarationInfo> {
	final seen = new haxe.ds.StringMap<Bool>();
	var cursor:Null<TyNominalInfo> = start;
	while (cursor != null) {
		final fullName = cursor.getFullName();
		if (seen.exists(fullName))
			return null;
		seen.set(fullName, true);
		final field = cursor.fieldInfo(name);
		if ((field != null && !field.getIsStatic()) || cursor.propertyInfo(name) != null)
			return null;
		final declarations = [
			for (candidate in cursor.instanceMethodCandidates(name))
				cursor.declarationForSignature(candidate)
		];
		// The plugin indexes an instance macro as a static function with an explicit
		// receiver. Only recover that source form when no ordinary member shadows it.
		if (declarations.length == 0)
			for (candidate in cursor.staticMethodCandidates(name)) {
				final member = cursor.declarationForSignature(candidate);
				if (TyMacroCallSignature.isMacro(member)
					&& member.getSourceDeclaration() != null
					&& !HxFunctionDecl.getIsStatic(member.getSourceDeclaration()))
					declarations.push(member);
			}
		if (declarations.length > 0) {
			final macros = declarations.filter(value -> value != null && value.getMetadata().indexOf("macro") >= 0);
			if (macros.length == 0)
				return null;
			if (declarations.length != 1)
				throw "expression macro selection requires one exact declaration before argument typing";
			final selected = macros[0];
			if (!canAccessMember(selected, cursor, context))
				throw "expression macro selection requires a public declaration when called outside its class";
			return selected;
		}
		final cls = Std.downcast(cursor, TyClassInfo);
		final superType = cls == null ? null : cls.getSuperType();
		final superIdentity = superType == null ? null : TyAliasExpansion.revealNonNullable(superType).getNominalIdentity();
		cursor = superIdentity == null ? null : index.getByFullName(superIdentity.getCanonicalName());
	}
	return null;
}

private function canAccessMember(member:TyDeclarationInfo, owner:TyNominalInfo, context:TyperContext):Bool {
	if (member.getIsPublic())
		return true;
	final current = context.currentClass();
	if (current == null)
		return false;
	final index = context.getIndex();
	final seen = new haxe.ds.StringMap<Bool>();
	var cursor:Null<TyNominalInfo> = current;
	while (cursor != null) {
		final fullName = cursor.getFullName();
		if (fullName == owner.getFullName())
			return true;
		if (seen.exists(fullName))
			break;
		seen.set(fullName, true);
		final cls = Std.downcast(cursor, TyClassInfo);
		final superType = cls == null ? null : cls.getSuperType();
		final superIdentity = superType == null ? null : TyAliasExpansion.revealNonNullable(superType).getNominalIdentity();
		cursor = superIdentity == null || index == null ? null : index.getByFullName(superIdentity.getCanonicalName());
	}
	return false;
}

/**
	True when `abstractInfo` forwards `name` from its underlying type via `@:forward` (either
	unrestricted `@:forward` or an explicit `@:forward(field1, ...)` listing `name`).
**/
private function hasForwardedField(abstractInfo:TyAbstractInfo, receiverType:TyType, name:String, index:TyperIndex):Bool {
	if (!abstractInfo.isForwarding() || abstractInfo.isCoreType())
		return false;
	if (!forwardMetadataPermits(abstractInfo, name, index))
		return false;
	final revealed = TyAliasExpansion.revealNonNullable(receiverType);
	final typeParams = abstractInfo.getTypeParameterIds();
	final typeArgs = revealed.getTypeArguments();
	final underlying = if (typeParams.length > 0 && typeParams.length == typeArgs.length) {
		TyTypeSubstitution.apply(abstractInfo.getUnderlyingType(), TyTypeSubstitution.bind(typeParams, typeArgs, abstractInfo.getFullName()));
	} else {
		abstractInfo.getUnderlyingType();
	};
	return typeExposesMember(underlying, name, index, [abstractInfo.getFullName()]);
}

private function forwardMetadataPermits(abstractInfo:TyAbstractInfo, name:String, index:TyperIndex):Bool {
	final resolved = index.getRegisteredModule(abstractInfo.getModulePath());
	if (resolved == null)
		return true;
	final parsed = ResolvedModule.getParsed(resolved);
	if (parsed == null)
		return true;
	var sourceMeta:Null<Array<String>> = null;
	for (cls in HxModuleDecl.getClasses(parsed.getDecl())) {
		final info = index.getForSourceClass(cls);
		if (info != null && info.getFullName() == abstractInfo.getFullName()) {
			sourceMeta = HxClassDecl.getMetadata(cls);
			break;
		}
	}
	if (sourceMeta == null)
		return true;
	var sawRestricted = false;
	for (entry in sourceMeta) {
		var clean = entry == null ? "" : StringTools.trim(entry);
		while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
			clean = clean.substr(1);
		if (clean == "forward" || clean == "forward()")
			return true;
		if (StringTools.startsWith(clean, "forward(") && StringTools.endsWith(clean, ")")) {
			sawRestricted = true;
			final inner = clean.substr("forward(".length, clean.length - "forward(".length - 1);
			for (raw in inner.split(","))
				if (StringTools.trim(raw) == name)
					return true;
		}
	}
	return !sawRestricted;
}

private function typeExposesMember(type:Null<TyType>, name:String, index:TyperIndex, visited:Array<String>):Bool {
	if (type == null || type.isUnknown() || type.isDynamic() || type.isUnresolved())
		return false;
	final revealed = TyAliasExpansion.revealNonNullable(type);
	if (revealed.isAnonymous())
		return revealed.getAnonymousFieldNames().indexOf(name) >= 0;
	final identity = revealed.getNominalIdentity();
	if (identity == null)
		return false;
	final fullName = identity.getCanonicalName();
	if (visited.indexOf(fullName) >= 0)
		return false;
	final nextVisited = visited.concat([fullName]);
	var cursor:Null<TyNominalInfo> = index.getByFullName(fullName);
	while (cursor != null) {
		final cursorName = cursor.getFullName();
		final field = cursor.fieldInfo(name);
		final prop = cursor.propertyInfo(name);
		if ((field != null && !field.getIsStatic())
			|| (prop != null && !prop.getIsStatic())
			|| cursor.instanceMethodCandidates(name).length > 0)
			return true;
		final abs = Std.downcast(cursor, TyAbstractInfo);
		if (abs != null) {
			if (abs.isForwarding() && !abs.isCoreType() && forwardMetadataPermits(abs, name, index)) {
				final params = abs.getTypeParameterIds();
				final args = revealed.getTypeArguments();
				final under = params.length > 0
					&& params.length == args.length ? TyTypeSubstitution.apply(abs.getUnderlyingType(),
						TyTypeSubstitution.bind(params, args, cursorName)) : abs.getUnderlyingType();
				return typeExposesMember(under, name, index, nextVisited);
			}
			return false;
		}
		final cls = Std.downcast(cursor, TyClassInfo);
		final superType = cls == null ? null : cls.getSuperType();
		final superIdentity = superType == null ? null : TyAliasExpansion.revealNonNullable(superType).getNominalIdentity();
		final nextName = superIdentity == null ? null : superIdentity.getCanonicalName();
		if (nextName == null || nextVisited.indexOf(nextName) >= 0)
			break;
		nextVisited.push(nextName);
		cursor = index.getByFullName(nextName);
	}
	return false;
}

/**
	Pick the one macro declaration among a method group. A private static macro is
	legal when the call is made from its own class (`ownClass`), matching upstream
	visibility; from any other class only a public static macro is selectable.
**/
private function declaration(owner:TyNominalInfo, candidates:Array<TyFunSig>, ownClass:Bool, ordinary:Bool):Null<TyDeclarationInfo> {
	final declarations = [for (candidate in candidates) owner.declarationForSignature(candidate)];
	if (ordinary) {
		final method = declarations.length == 1 ? declarations[0] : null;
		return method != null && !TyMacroCallSignature.isMacro(method) && (ownClass || method.getIsPublic()) ? method : null;
	}
	final macros = declarations.filter(value -> value != null && value.getMetadata().indexOf("macro") >= 0);
	if (macros.length == 0)
		return null;
	if (declarations.length != 1)
		throw "expression macro selection requires one exact declaration before argument typing";
	final selected = macros[0];
	if (!selected.getIsStatic())
		throw "expression macro selection requires a static declaration";
	if (!selected.getIsPublic() && !ownClass)
		throw "expression macro selection requires a public declaration when called outside its class";
	return selected;
}

/** Resolve only source type paths; a receiver-producing expression is never evaluated. */
private function typePath(value:HxExpr):Null<String> {
	return switch value {
		case EIdent(name): name;
		case EField(parent, name):
			final prefix = typePath(parent);
			prefix == null ? null : prefix + "." + name;
		case EParenthesized(inner, _): typePath(inner);
		case _: null;
	};
}
