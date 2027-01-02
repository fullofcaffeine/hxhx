/**
	Follow exact function and field references before feature branch selection.
	The policy owner supplies entry declarations, including initialization and metadata
	roots. This pass follows retained declaration facts in both selection branches,
	but never executable references inside macro quotations. Quotation result types
	retain their exact enum representation declarations. It does not choose DCE roots.
	Referenced instance members retain implementations in retained descendant classes. Static method values
	retain shared declaration facts; callable member
	reads without those facts fail explicitly rather than silently losing features.
	Record callbacks instead use the receiver's exact structural field type. Their
	receiver and value expressions still contribute ordinary declaration references.
	Typed value boundaries retain class members exposed by a structural contract,
	including methods that have no later nominal call reference.
	Class-object references retain their resolved ancestors and interfaces, including
	class initialization, without making every instance method reachable.
	Try statements and try expressions also retain nominal catch targets and implicit
	catch conversion/payload dependencies even when a handler never reads its catch binding.
	Only declarations owned by this exact typed program can enter the work queue.
**/
function discover(input:TypedFeatureRoots.TypedFeatureRootSet):TypedFeatureDiscovery {
	return new TypedFeatureDiscovery(retain(input));
}

/**
	Return exact reachable declarations before feature selection. A consumer that
	inserts string conversions during emission supplies its resolver here so the
	conversion and its transitive dependencies survive the same traversal.
**/
function retain(input:TypedFeatureRoots.TypedFeatureRootSet, ?stringConversion:TyType->Null<TyDeclarationInfo>):TypedFeatureRoots.TypedFeatureRootSet {
	final program = input.program;
	program.assertTypedBodyRevisionsCurrent();
	final declarations = new haxe.ds.ObjectMap<TyDeclarationInfo, TypedFunction>();
	final functionOwners = new haxe.ds.ObjectMap<TypedFunction, TypedClass>();
	final fieldOwners = new haxe.ds.ObjectMap<TyFieldInfo, TypedClass>();
	final initializers = new haxe.ds.ObjectMap<TyFieldInfo, TypedFieldInitializer>();
	final ownedClasses = new haxe.ds.ObjectMap<TypedClass, Bool>();
	final nominalClasses = new haxe.ds.StringMap<TypedClass>();
	for (module in program.getTypedModules()) {
		for (owner in module.getTypedClasses()) {
			ownedClasses.set(owner, true);
			final info = owner.getSemanticInfo();
			if (info == null || nominalClasses.exists(info.getIdentity().getCanonicalName()))
				throw "feature member closure requires unique semantic class providers";
			nominalClasses.set(info.getIdentity().getCanonicalName(), owner);
			for (fn in owner.getFunctions()) {
				final declaration = fn.getDeclaration();
				if (declaration == null || declarations.exists(declaration))
					throw "feature member closure requires unique semantic function declarations";
				declarations.set(declaration, fn);
				functionOwners.set(fn, owner);
			}
			if (owner.getSemanticInfo() != null)
				for (field in owner.getSemanticInfo().getFieldInfos())
					fieldOwners.set(field, owner);
			for (initializer in owner.getFieldInitializers())
				initializers.set(initializer.getField(), initializer);
		}
	}
	final classes = new Array<TypedClass>();
	final functions = new Array<TypedFunction>();
	final fields = new Array<TyFieldInfo>();
	final seenClasses = new haxe.ds.ObjectMap<TypedClass, Bool>();
	final seenFunctions = new haxe.ds.ObjectMap<TypedFunction, Bool>();
	final seenFields = new haxe.ds.ObjectMap<TyFieldInfo, Bool>();
	final implicitConstructors = new Array<TypedClass>();
	function retainClass(owner:TypedClass):Void {
		if (!ownedClasses.exists(owner))
			throw "feature member closure requires an owned class";
		if (!seenClasses.exists(owner)) {
			seenClasses.set(owner, true);
			classes.push(owner);
		}
	}
	function retainField(field:TyFieldInfo):Void {
		final owner = fieldOwners.get(field);
		if (owner == null)
			throw "feature member closure requires an owned field";
		if (!seenFields.exists(field)) {
			seenFields.set(field, true);
			fields.push(field);
			retainClass(owner);
		}
	}
	function retainFunction(fn:TypedFunction):Void {
		final owner = functionOwners.get(fn);
		if (owner == null)
			throw "feature member closure requires an owned function";
		if (!seenFunctions.exists(fn)) {
			seenFunctions.set(fn, true);
			functions.push(fn);
			retainClass(owner);
			final declaration = fn.getDeclaration();
			if (declaration != null) {
				final methodName = declaration.getSignature().getName();
				final isGetter = StringTools.startsWith(methodName, "get_") && methodName.length > 4;
				final isSetter = !isGetter && StringTools.startsWith(methodName, "set_") && methodName.length > 4;
				if (isGetter || isSetter) {
					final propertyName = methodName.substr(4);
					final isStatic = declaration.getIsStatic();
					var cursor:Null<TypedClass> = owner;
					final visited = new haxe.ds.ObjectMap<TypedClass, Bool>();
					while (cursor != null && !visited.exists(cursor)) {
						visited.set(cursor, true);
						final info = cursor.getSemanticInfo();
						if (info != null) {
							for (field in info.getFieldInfos()) {
								if (field.getName() == propertyName
									&& field.getIsStatic() == isStatic
									&& ((isGetter && field.getPropertyGet() == "get")
										|| (isSetter && field.getPropertyGet() != "get" && field.getPropertySet() == "set"))) {
									retainField(field);
									break;
								}
							}
						}
						if (isStatic)
							break;
						final parentType = cursor.getResolvedExtends();
						final parentId = parentType == null ? null : parentType.getNominalIdentity();
						cursor = parentId == null ? null : nominalClasses.get(parentId.getCanonicalName());
					}
				}
			}
		}
	}
	function retainNominal(identity:TyNominalTypeId):Void {
		final owner = nominalClasses.get(identity.getCanonicalName());
		if (owner == null)
			throw "feature class reference has no exact program provider: " + identity.getCanonicalName();
		retainClass(owner);
	}
	// Only allocation, a parent call or an explicit keep can require a forwarding
	// constructor. Merely retaining a static member must not make its class constructible.
	function retainImplicit(owner:TypedClass):Void {
		retainClass(owner);
		if (!implicitConstructors.contains(owner))
			implicitConstructors.push(owner);
	}
	function retainCatchDependencies(bindings:Array<TyLocalBinding>, uses:Array<TypedCatchUse>):Void {
		for (binding in bindings) {
			if (!binding.getKind().match(CatchVariable))
				continue;
			final bindingType = binding.getType();
			if (bindingType == null)
				continue;
			final revealed = TyAliasExpansion.revealNonNullable(bindingType);
			if (revealed.isDynamic())
				continue;
			final identity = revealed.getNominalIdentity();
			if (identity == null)
				continue;
			switch (identity.getCanonicalName()) {
				case "Dynamic" | "StdTypes.Dynamic" | "Any" | "Int" | "StdTypes.Int" | "Float" | "StdTypes.Float" | "Bool" | "StdTypes.Bool" | "String" |
					"StdTypes.String" | "Array" | "StdTypes.Array":
				case _:
					retainNominal(identity);
			}
		}
		for (use in uses) {
			final targetOwner = use.target == null ? null : use.target.getDeclarationIdentity();
			if (targetOwner != null) {
				switch (use.target.getKind()) {
					case Nominal(_) | EnumDeclaration(_):
						retainNominal(targetOwner);
					case _:
						if (nominalClasses.exists(targetOwner.getCanonicalName()))
							retainNominal(targetOwner);
				}
			}
			if (use.conversion != null) {
				var fn = declarations.get(use.conversion);
				if (fn == null && use.conversion.getImplementation() != use.conversion) {
					final provider = nominalClasses.get(use.conversion.getOwner().getCanonicalName());
					if (provider != null && provider.getSemanticInfo().getDeclarations().indexOf(use.conversion) >= 0) {
						use.conversion.requireSupportedImplementation();
						fn = declarations.get(use.conversion.getImplementation());
					}
				}
				if (fn == null)
					throw "feature catch conversion has no owned function declaration";
				retainFunction(fn);
			}
			if (use.unwrap != null) {
				var fn = declarations.get(use.unwrap);
				if (fn == null && use.unwrap.getImplementation() != use.unwrap) {
					final provider = nominalClasses.get(use.unwrap.getOwner().getCanonicalName());
					if (provider != null && provider.getSemanticInfo().getDeclarations().indexOf(use.unwrap) >= 0) {
						use.unwrap.requireSupportedImplementation();
						fn = declarations.get(use.unwrap.getImplementation());
					}
				}
				if (fn == null)
					throw "feature catch unwrap has no owned function declaration";
				retainFunction(fn);
			}
			if (use.payload != null)
				retainField(use.payload);
		}
	}
	final structural = new TypedStructuralRetention(nominalClasses, retainFunction, retainField);
	function expression(node:TypedExpr, selectedCallee:Bool = false, ?returnType:TyType):Void {
		if (node.getTag() == MacroExpr || node.getTag() == MacroType) {
			for (owner in TypedQuotationEnumDependencies.find(node.getType(), nominalClasses))
				retainClass(owner);
			return;
		}
		if (node.getTag() == SourceTry || node.getTag() == ControlTry || node.getTag() == Lambda)
			retainCatchDependencies(node.getLocalBindings(), node.getCatchUses());
		final target = node.getRuntimeTypeTarget();
		final identity = target == null ? null : target.getDeclarationIdentity();
		if (identity != null)
			retainNominal(identity);
		final construction = node.getConstructorApplication();
		if (construction != null) {
			if (node.getTag() == NewValue) {
				construction.assertResult(node.getType());
				retainNominal(construction.getConstructedType().getNominalIdentity());
			}
			for (type in construction.getForwardedTypes())
				retainImplicit(nominalClasses.get(type.getNominalIdentity().getCanonicalName()));
		}
		final declaration = node.getDeclaration();
		if (declaration != null) {
			var fn = declarations.get(declaration);
			if (fn == null && declaration.getImplementation() != declaration) {
				// Metadata overloads own alternative call signatures, while the exact
				// primary owns the host member. A copied alternative cannot borrow it.
				final provider = nominalClasses.get(declaration.getOwner().getCanonicalName());
				if (provider != null && provider.getSemanticInfo().getDeclarations().indexOf(declaration) >= 0) {
					declaration.requireSupportedImplementation(node.getNamedArguments());
					fn = declarations.get(declaration.getImplementation());
				}
			}
			if (fn == null)
				throw "feature member reference has no owned function declaration";
			retainFunction(fn);
		}
		final field = node.getFieldInfo();
		if (!selectedCallee && declaration == null && field == null && node.getType().isFunction() && !isRecordCallback(node))
			switch (node.getTag()) {
				case NameRead | FieldRead | NullSafeFieldRead:
					throw "feature member closure requires an exact method-value declaration";
				case _:
			}
		if (field != null)
			retainField(field);
		final children = node.getExpressions();
		switch node.getTag() {
			case Binary if (stringConversion != null && node.getTexts()[0] == "+" && node.getType().getDisplay() == "String"):
				for (operand in children) {
					final method = stringConversion(operand.getType());
					if (method != null) {
						final fn = declarations.get(method);
						if (fn == null)
							throw "string conversion has no owned function declaration";
						retainFunction(fn);
					}
				}
			case ReturnExpr:
				if (children.length == 1)
					structural.boundary(returnType, children[0].getType());
			case VariableDeclaration:
				if (children.length == 1 && node.getLocalBindings().length == 1)
					structural.boundary(node.getLocalBindings()[0].getType(), children[0].getType());
			case Assign:
				if (children.length == 2)
					structural.boundary(children[0].getType(), children[1].getType());
			case CheckType:
				if (children.length == 1)
					structural.boundary(node.getType(), children[0].getType());
			case Call:
				final expected = TypedCallExpectedArguments.resolve(node);
				for (index in 0...expected.length)
					structural.boundary(expected[index], children[index + 1].getType());
			case Ternary:
				for (child in children.slice(1))
					structural.boundary(node.getType(), child.getType());
			case SwitchExpr:
				for (child in node.getSwitchBranches())
					structural.boundary(node.getType(), child.getType());
			case Block | SourceGroup:
				if (children.length > 0)
					structural.boundary(node.getType(), children[children.length - 1].getType());
			case _:
		}
		final nestedReturn = node.getTag() == Lambda || node.getTag() == SourceFunction ? node.getType().getFunctionReturn() : returnType;
		for (index in 0...children.length) {
			// A direct call already owns its selected declaration. Parentheses may
			// wrap that callee without turning it into a separate method-value read.
			final bound = index == 0
				&& ((node.getTag() == Call && declaration != null) || (node.getTag() == Parenthesized && selectedCallee));
			expression(children[index], bound, nestedReturn);
		}
	}
	function statement(node:TypedStmt, returnType:Null<TyType>):Void {
		final values = node.getExpressions();
		if (node.getTag() == Try)
			retainCatchDependencies(node.getLocalBindings(), node.getCatchUses());
		if (node.getTag() == Return && values.length == 1)
			structural.boundary(returnType, values[0].getType());
		if (node.getTag() == Var && values.length == 1 && node.getLocalBindings().length == 1)
			structural.boundary(node.getLocalBindings()[0].getType(), values[0].getType());
		for (child in node.getExpressions())
			expression(child, false, returnType);
		for (child in node.getStatements())
			statement(child, returnType);
	}
	for (owner in input.classes)
		retainClass(owner);
	if (input.implicitConstructors != null)
		for (owner in input.implicitConstructors)
			retainImplicit(owner);
	for (fn in input.functions)
		retainFunction(fn);
	for (field in input.fields)
		retainField(field);
	var functionCursor = 0;
	var fieldCursor = 0;
	var classCursor = 0;
	while (functionCursor < functions.length || fieldCursor < fields.length || classCursor < classes.length) {
		while (classCursor < classes.length) {
			final owner = classes[classCursor++];
			final inherited = owner.getResolvedImplements().concat(owner.getResolvedInterfaceExtends());
			if (owner.getResolvedExtends() != null)
				inherited.push(owner.getResolvedExtends());
			for (type in inherited) {
				final identity = type.getNominalIdentity();
				if (identity == null)
					throw "feature inheritance requires an exact nominal provider";
				retainNominal(identity);
			}
			for (fn in owner.getFunctions())
				if (fn.getDeclaration().getIsStatic() && fn.getDeclaration().getSignature().getName() == "__init__")
					retainFunction(fn);
		}
		while (functionCursor < functions.length) {
			final fn = functions[functionCursor++];
			final result = fn.getEnvironment() == null ? fn.getDeclaration().getSignature().getReturnType() : fn.getEnvironment().getReturnType();
			for (body in fn.getBody().getStatements())
				statement(body, result);
		}
		while (fieldCursor < fields.length) {
			final initializer = initializers.get(fields[fieldCursor++]);
			if (initializer != null) {
				structural.boundary(initializer.getField().getType(), initializer.getExpression().getType());
				expression(initializer.getExpression());
			}
		}
		// New methods can expose further classes and calls. Revisit dispatch after
		// draining ordinary references, until all declaration queues stop growing.
		final references = new haxe.ds.StringMap<Array<TypedFunction>>();
		for (fn in functions) {
			final declaration = fn.getDeclaration();
			final name = declaration.getSignature().getName();
			if (declaration.getIsStatic() || name == "new")
				continue;
			var group = references.get(name);
			if (group == null) {
				group = [];
				references.set(name, group);
			}
			group.push(fn);
		}
		for (owner in classes.copy())
			for (candidate in owner.getFunctions()) {
				if (seenFunctions.exists(candidate) || candidate.getDeclaration().getIsStatic())
					continue;
				final group = references.get(candidate.getDeclaration().getSignature().getName());
				if (group == null)
					continue;
				for (reference in group)
					if (TypedFeatureDispatch.implementsReference(candidate, reference, nominalClasses)) {
						retainFunction(candidate);
						break;
					}
			}
	}
	return {
		program: program,
		classes: classes,
		implicitConstructors: implicitConstructors,
		functions: functions,
		fields: fields
	};
}

/**
	A recursive record can expose a callback through a still-folded alias.
	Require the exact field signature even when the two views unfold at different depths.
 */
private function isRecordCallback(node:TypedExpr):Bool {
	if (node.getTag() != FieldRead || node.getExpressions().length != 1 || node.getTexts().length != 1)
		return false;
	final receiver = TyAliasExpansion.revealNonNullable(node.getExpressions()[0].getType());
	if (!receiver.isAnonymous())
		return false;
	final field = TyStructuralFieldRead.resolve(receiver, node.getTexts()[0]);
	return field != null && field.isFunction() && TyAliasEquivalence.equivalentTypes(field, node.getType());
}
