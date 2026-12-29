/** Exact declarations selected before reference traversal; this record does not remove emitted code. */
typedef TypedFeatureRootSet = {
	final program:MacroExpandedProgram;
	final classes:Array<TypedClass>;
	final functions:Array<TypedFunction>;
	final fields:Array<TyFieldInfo>;

	/** Classes whose implicit constructor is kept independently of any declared method. */
	final ?implicitConstructors:Array<TypedClass>;
}

/**
	Select entry-point, ordinary project-code and explicit keep roots for feature discovery.
	The source catalog distinguishes SDK providers from project overrides. Upstream
	retains project feature definitions under std/no but requires SDK references in
	both modes. Class initialization is added by reference traversal when its class
	becomes retained. Keep-sub ancestry and exported declarations retain members;
	keep-init retains class initialization separately. This does not remove emitted
	declarations. Emission retention and dynamic method binding remain separate work.
**/
function select(input:{
	program:MacroExpandedProgram,
	sources:TypedFeatureSourceCatalog,
	entryPoint:Null<TypedFunction>,
	mode:String,
	?omitExternBodies:Bool
}):TypedFeatureRootSet {
	return switch (input.mode) {
		case "full": full(input.program, input.entryPoint);
		case "std" | "no": collect(input.program, input.entryPoint, module -> !input.sources.isStandardLibrary(input.program, module),
				input.omitExternBodies == true);
		case _: throw "unsupported feature retention mode: " + input.mode;
	};
}

/** Full DCE still honors inherited keepSub, but never needs to classify project versus SDK files. */
function full(program:MacroExpandedProgram, entryPoint:Null<TypedFunction>):TypedFeatureRootSet
	return collect(program, entryPoint, _ -> false);

/**
	A macro plugin is a library of registered methods. An ancestor's target
	`@:keepSub` exports descendants to the application, not to the macro ABI.
	Direct keep, keepInit and export annotations remain roots in either context.
 */
function explicit(program:MacroExpandedProgram):TypedFeatureRootSet
	return collect(program, null, null);

private function collect(program:MacroExpandedProgram, entryPoint:Null<TypedFunction>, keepModule:Null<TypedModule->Bool>,
		omitExternBodies:Bool = false):TypedFeatureRootSet {
	program.assertTypedBodyRevisionsCurrent();
	final providers = new haxe.ds.StringMap<TypedClass>();
	for (module in program.getTypedModules())
		for (owner in module.getTypedClasses()) {
			final info = owner.getSemanticInfo();
			if (info == null || providers.exists(info.getIdentity().getCanonicalName()))
				throw "feature roots require unique semantic class providers";
			providers.set(info.getIdentity().getCanonicalName(), owner);
		}
	final classes = new Array<TypedClass>();
	final implicitConstructors = new Array<TypedClass>();
	final functions = new Array<TypedFunction>();
	final fields = new Array<TyFieldInfo>();
	// A library request has no entry; its project/keep roots still use the same policy.
	var entryFound = entryPoint == null;
	for (module in program.getTypedModules()) {
		final project = keepModule != null && keepModule(module);
		for (owner in module.getTypedClasses()) {
			final metadata = HxClassDecl.getMetadata(owner.getSourceDeclaration());
			final retainAll = (project && !(omitExternBodies && HxClassDecl.getIsExtern(owner.getSourceDeclaration())))
				|| has(metadata, "keep")
				|| has(metadata, "expose")
				|| (keepModule != null && inheritsKeepSub(owner, providers));
			if (retainAll || has(metadata, "keepInit"))
				classes.push(owner);
			if (retainAll)
				implicitConstructors.push(owner);
			for (fn in owner.getFunctions()) {
				if (fn == entryPoint)
					entryFound = true;
				final declaration = fn.getDeclaration();
				if (declaration == null)
					throw "feature roots require exact function declarations";
				if (fn == entryPoint || retainAll || has(declaration.getMetadata(), "keep") || has(declaration.getMetadata(), "expose"))
					functions.push(fn);
			}
			final info = owner.getSemanticInfo();
			if (info == null)
				throw "feature roots require exact class declarations";
			for (source in HxClassDecl.getFields(owner.getSourceDeclaration())) {
				if (!retainAll && !has(HxFieldDecl.getMetadata(source), "keep") && !has(HxFieldDecl.getMetadata(source), "expose"))
					continue;
				final field = info.fieldInfo(HxFieldDecl.getName(source));
				if (field == null)
					throw "feature roots require exact field declarations";
				fields.push(field);
			}
		}
	}
	if (!entryFound)
		throw "feature roots require an owned entry function";
	return {
		program: program,
		classes: classes,
		implicitConstructors: implicitConstructors,
		functions: functions,
		fields: fields
	};
}

/** Ignore the metadata sigil and whitespace before the argument list when matching retention rules. */
function metadataName(entry:String):String {
	final open = entry.indexOf("(");
	var name = StringTools.trim(open < 0 ? entry : entry.substr(0, open));
	while (StringTools.startsWith(name, "@") || StringTools.startsWith(name, ":"))
		name = name.substr(1);
	return name;
}

private function has(metadata:Array<String>, expected:String):Bool {
	for (entry in metadata)
		if (metadataName(entry) == expected)
			return true;
	return false;
}

/** A keepSub ancestor retains loaded descendants through exact resolved inheritance. */
private function inheritsKeepSub(owner:TypedClass, providers:haxe.ds.StringMap<TypedClass>):Bool {
	final visited = new haxe.ds.ObjectMap<TypedClass, Bool>();
	function visit(current:TypedClass):Bool {
		if (visited.exists(current))
			return false;
		visited.set(current, true);
		if (has(HxClassDecl.getMetadata(current.getSourceDeclaration()), "keepSub"))
			return true;
		final parents = current.getResolvedImplements().concat(current.getResolvedInterfaceExtends());
		if (current.getResolvedExtends() != null)
			parents.push(current.getResolvedExtends());
		for (parent in parents) {
			final identity = parent.getNominalIdentity();
			if (identity == null)
				throw "feature inheritance requires an exact nominal provider";
			final provider = providers.get(identity.getCanonicalName());
			if (provider == null)
				throw "feature class reference has no exact program provider: " + identity.getCanonicalName();
			if (visit(provider))
				return true;
		}
		return false;
	}
	return visit(owner);
}
