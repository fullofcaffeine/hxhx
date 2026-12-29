package hxhx.macro;

import TypedFeatureRoots.TypedFeatureRootSet;

/** A class feature keeps the entire declaration, even when one member was already reachable. */
private enum FeatureTarget {
	WholeClass(owner:TypedClass);
	Method(fn:TypedFunction);
	Field(field:TyFieldInfo);
}

/** Only parse arguments after matching the metadata name. Unrelated entries can use other syntax. */
function featureNames(metadata:Array<String>, file:String):Array<String> {
	final names = [];
	for (raw in metadata)
		if (TypedFeatureRoots.metadataName(raw) == "ifFeature")
			for (entry in MacroBuildFieldsExport.parseMetadataEntries([raw], {file: file, min: 0, max: 0}))
				for (arg in entry.params)
					switch arg.expr {
						case EConst(CString(feature, _)):
							names.push(feature);
						case _:
							throw new MacroTypeUnsupported("nonliteral @:ifFeature");
					}
	return names;
}

/** Each target fires at most once. Newly retained members can activate features in other modules. */
function retain(roots:TypedFeatureRootSet, index:TyperIndex):TypedFeatureRootSet {
	final pending = [];
	for (module in roots.program.getTypedModules()) {
		final file = module.getParsed().getFilePath();
		function add(metadata:Array<String>, target:FeatureTarget):Void {
			final names = featureNames(metadata, file);
			if (names.length > 0)
				pending.push({names: names, target: target});
		}
		for (cls in module.getTypedClasses()) {
			add(HxClassDecl.getMetadata(cls.getSourceDeclaration()), WholeClass(cls));
			for (fn in cls.getFunctions())
				add(fn.getDeclaration().getMetadata(), Method(fn));
			for (field in cls.getFields())
				add(HxFieldDecl.getMetadata(field), Field(cls.getSemanticInfo().fieldInfo(field.name)));
		}
	}
	final implicit = roots.implicitConstructors ?? [];
	final selected:TypedFeatureRootSet = {
		program: roots.program,
		classes: roots.classes.copy(),
		implicitConstructors: implicit.copy(),
		functions: roots.functions.copy(),
		fields: roots.fields.copy()
	};
	function closure():TypedFeatureRootSet
		return TypedFeatureMemberClosure.retain(selected, type -> MacroGenerationValues.stringMethod(index, type));
	var live = closure();
	while (pending.length > 0) {
		final active = new TypedFeatureDiscovery(live).namesFor(roots.program);
		final added = pending.filter(item -> Lambda.exists(item.names, name -> active.indexOf(name) >= 0));
		if (added.length == 0)
			break;
		for (item in added) {
			pending.remove(item);
			switch item.target {
				case Method(fn):
					selected.functions.push(fn);
				case Field(field):
					selected.fields.push(field);
				case WholeClass(owner):
					selected.classes.push(owner);
					selected.implicitConstructors.push(owner);
					for (fn in owner.getFunctions())
						selected.functions.push(fn);
					for (field in owner.getFields())
						selected.fields.push(owner.getSemanticInfo().fieldInfo(field.name));
			}
		}
		live = closure();
	}
	return live;
}

/**
	Select the application entry by identity. Standard DCE additionally roots ordinary
	classpath declarations, including target overrides outside the configured SDK.
	Publish empty library types only after the feature fixed point so they cannot
	activate other features or retain an inherited constructor.
**/
function select(input:{
	program:MacroExpandedProgram,
	index:TyperIndex,
	sources:TypedFeatureSourceCatalog,
	main:TyDeclarationInfo,
	mode:String,
	projectPaths:Int
}):TypedFeatureRootSet {
	final modules = input.program.getTypedModules();
	var entryPoint:Null<TypedFunction> = null;
	for (module in modules)
		for (cls in module.getTypedClasses())
			for (fn in cls.getFunctions())
				if (fn.getDeclaration() == input.main)
					entryPoint = fn;
	if (entryPoint == null)
		throw new MacroTypeUnsupported("missing typed entry for " + input.main.getOwner().getCanonicalName());
	final live = retain(TypedFeatureRoots.select({
		program: input.program,
		sources: input.sources,
		entryPoint: entryPoint,
		mode: input.mode,
		omitExternBodies: true
	}), input.index);
	for (module in modules)
		if (module.getSourceOrigin().selectedClassPathIndex >= input.projectPaths)
			for (cls in module.getTypedClasses())
				if (live.classes.indexOf(cls) < 0)
					live.classes.push(cls);
	return live;
}
