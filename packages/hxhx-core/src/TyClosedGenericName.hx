/**
	A native macro plugin can share one class body when it constructs just one
	closed application of a generic template. Its descriptor must still use the
	applied runtime name. Keep this choice local to the emitted program so the
	indexed template stays unavailable for ordinary reflection.
**/
class TyClosedGenericName {
	final owner:TyClassInfo;
	final application:TyType;
	final name:String;

	function new(owner:TyClassInfo, application:TyType, name:String) {
		this.owner = owner;
		this.application = application;
		this.name = name;
	}

	public function requireName(info:TyNominalInfo):String {
		if (info != owner)
			throw "generic runtime name belongs to another declaration";
		return name;
	}

	/** Read argument identities from the full typed program, including type-only dependencies. */
	static function suffix(type:TyType, providers:Map<String, TyClassInfo>):String {
		final value = TyAliasExpansion.reveal(type);
		if (value.isPrimitive() && !value.isVoid())
			return value.getDisplay();
		final id = value.getNominalIdentity();
		final info = id == null ? null : providers.get(id.getCanonicalName());
		if (info == null)
			throw "unsupported generic runtime argument: " + value.getDisplay();
		final parts = [StringTools.replace(info.getPublicReflectionName().requireName(), ".", "_")];
		for (argument in value.getTypeArguments())
			parts.push(suffix(argument, providers));
		return parts.join("_");
	}

	/** Select exact constructor applications after plugin reachability has removed target-only methods. */
	public static function forPlugin(original:MacroExpandedProgram, retained:MacroExpandedProgram):MacroExpandedProgram {
		final providers = new Map<String, TyClassInfo>();
		var hasTemplate = false;
		for (module in original.getTypedModules())
			for (cls in module.getTypedClasses()) {
				final info = Std.downcast(cls.getSemanticInfo(), TyClassInfo);
				if (info != null) {
					providers.set(info.getIdentity().getCanonicalName(), info);
					if (info.getPublicReflectionName().genericBase() != null)
						hasTemplate = true;
				}
			}
		if (!hasTemplate)
			return retained;
		final selected = new Map<String, TyClosedGenericName>();
		function record(entry:TypedBackendConstructorOccurrence):Void {
			final type = entry.getConstructedType();
			final id = type.getNominalIdentity();
			if (id == null)
				return;
			final key = id.getCanonicalName();
			final owner = providers.get(key);
			final base = owner == null ? null : owner.getPublicReflectionName().genericBase();
			if (base == null)
				return;
			final args = type.getTypeArguments();
			if (entry.getIsSuperCall()
				|| entry.findApplication() == null
				|| args.length == 0
				|| args.length != owner.getTypeParameterIds().length
				|| type.hasTypeParameter()
				|| type.hasUnknownComponent()
				|| type.hasUnresolvedComponent())
				throw "generic runtime name requires a closed construction: " + key;
			final previous = selected.get(key);
			if (previous != null) {
				if (!TyAliasEquivalence.equivalentTypes(type, previous.application))
					throw "macro plugin requires multiple specializations of " + key;
				return;
			}
			final tail = [for (arg in args) suffix(arg, providers)].join("_");
			selected.set(key, new TyClosedGenericName(owner, type, base + "_" + tail));
		}
		for (module in retained.getTypedModules())
			for (cls in module.getBackendProjection().getClasses()) {
				for (fn in cls.getFunctions())
					for (entry in fn.getConstructorCatalog().getEntries())
						record(entry);
				for (field in cls.getFieldInitializers())
					for (entry in field.getConstructorCatalog().getEntries())
						record(entry);
			}
		if (!selected.keys().hasNext())
			return retained;
		final modules = retained.getTypedModules();
		for (i in 0...modules.length) {
			final classes = modules[i].getTypedClasses();
			var changed = false;
			for (index in 0...classes.length) {
				final cls = classes[index];
				final applied = selected.get(cls.getSemanticInfo().getIdentity().getCanonicalName());
				if (applied != null) {
					classes[index] = cls.withGenericName(applied);
					changed = true;
				}
			}
			if (changed)
				modules[i] = modules[i].withTypedClasses(classes);
		}
		return new MacroExpandedProgram(modules, retained.macroMode, retained.getGeneratedOcamlModules(), retained.getSelectedRuntimeFeatures());
	}
}
