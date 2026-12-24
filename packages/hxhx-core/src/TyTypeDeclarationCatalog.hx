import haxe.ds.StringMap;
import TyTypeDeclaration.TyTypeResolutionContext;

/**
	Look up source declarations before deciding whether they denote classes.

	Local declarations and imports precede StdTypes and enclosing packages. The
	catalog never searches unrelated modules for a globally unique short name.
	Static-member consumers must separately require a nominal provider.
 */
class TyTypeDeclarationCatalog {
	final byName = new StringMap<TyTypeDeclaration>();
	final byModule = new StringMap<Array<TyTypeDeclaration>>();

	public function new() {}

	/**
		Haxe's `std.` qualifier selects an exact path from the root package.
		Remove one qualifier only. Callers must then bypass imports, enclosing
		packages, and the implicit StdTypes scope, while retaining visibility checks.
	 */
	public static function rootQualifiedPath(path:String):Null<String>
		return StringTools.startsWith(path, "std.") ? path.substr(4) : null;

	public function get(canonicalName:String):Null<TyTypeDeclaration>
		return byName.get(canonicalName);

	/**
		Return every declaration (nominal or alias) belonging to one module in
		registration order. Callers receive a copy so they cannot mutate catalog state.
	**/
	public function getByModule(modulePath:String):Array<TyTypeDeclaration> {
		if (modulePath == null || modulePath.length == 0 || !byModule.exists(modulePath))
			return [];
		return byModule.get(modulePath).copy();
	}

	public function add(declaration:TyTypeDeclaration):Void {
		final key = declaration.getCanonicalName();
		// Re-registering an already loaded header must not replace retained identities.
		if (byName.exists(key))
			return;
		byName.set(key, declaration);
		final module = declaration.getModulePath();
		if (!byModule.exists(module))
			byModule.set(module, []);
		byModule.get(module).push(declaration);
	}

	function visible(declaration:Null<TyTypeDeclaration>, module:String):Bool
		return declaration != null && (declaration.getVisibility() == Public || declaration.getModulePath() == module);

	function moduleMember(module:String, name:String, currentModule:String):Null<TyTypeDeclaration> {
		if (!byModule.exists(module))
			return null;
		for (declaration in byModule.get(module))
			if (declaration.getShortName() == name && visible(declaration, currentModule))
				return declaration;
		return null;
	}

	function packagedModuleMember(modulePath:String, packagePath:String, raw:String, currentModule:String):Null<TyTypeDeclaration> {
		if (packagePath == null || packagePath.length == 0 || !StringTools.startsWith(raw, packagePath + "."))
			return null;
		final memberName = raw.substr(packagePath.length + 1);
		return memberName.indexOf(".") >= 0 ? null : moduleMember(modulePath, memberName, currentModule);
	}

	function importedModulePackageMember(importedPath:String, raw:String, currentModule:String):Null<TyTypeDeclaration> {
		// For a direct subtype import (`import demo.ModA.Secondary;`), only that imported subtype
		// is exposed under its package path (`demo.Secondary`), never unimported sibling types.
		final direct = get(importedPath);
		final targetModule = direct != null ? direct.getModulePath() : importedPath;
		final dot = targetModule.lastIndexOf(".");
		if (dot <= 0)
			return null;
		final packagePrefix = targetModule.substr(0, dot);
		if (direct != null && direct.getCanonicalName() != targetModule)
			return visible(direct, currentModule) && raw == packagePrefix + "." + direct.getShortName() ? direct : null;
		return packagedModuleMember(targetModule, packagePrefix, raw, currentModule);
	}

	/**
		The optional loader discovers headers at each scope before selecting a lower
		priority declaration. It must not publish signatures or type method bodies.
		Already loaded declarations therefore cannot change source lookup order.
	 */
	public function resolve(path:String, context:TyTypeResolutionContext, ?loadHeaders:String->Void):Null<TyTypeDeclaration> {
		function load(module:String):Void {
			if (loadHeaders != null)
				loadHeaders(module);
		}
		final raw = StringTools.trim(path);
		if (raw.length == 0)
			return null;
		final rootPath = rootQualifiedPath(raw);
		if (rootPath != null) {
			load(rootPath);
			final selected = get(rootPath);
			return visible(selected, context.modulePath) ? selected : null;
		}
		final localPackaged = packagedModuleMember(context.modulePath, context.packagePath, raw, context.modulePath);
		if (localPackaged != null)
			return localPackaged;
		final local = moduleMember(context.modulePath, raw, context.modulePath);
		if (local != null)
			return local;
		for (offset in 0...context.directives.length) {
			final directive = context.directives[context.directives.length - 1 - offset];
			final importedPath = HxModuleDirective.getPath(directive);
			switch (HxModuleDirective.getKind(directive)) {
				case ImportNormal | ImportAlias(_):
					load(importedPath);
					if (HxModuleDirective.getImportedLocalName(directive) == raw) {
						final selected = get(importedPath);
						if (visible(selected, context.modulePath))
							return selected;
					}
					if (HxModuleDirective.getKind(directive).match(ImportNormal)) {
						final secondary = moduleMember(importedPath, raw, context.modulePath);
						if (secondary != null)
							return secondary;
						final packaged = importedModulePackageMember(importedPath, raw, context.modulePath);
						if (packaged != null)
							return packaged;
					}
				case ImportAll:
					// A type wildcard exposes static members, not sibling types.
					load(importedPath);
					if (get(importedPath) == null) {
						load(importedPath + "." + raw);
						final selected = get(importedPath + "." + raw);
						if (visible(selected, context.modulePath))
							return selected;
					}
				case Using:
					// In addition to registering extensions, using a module brings its
					// public types into scope. A direct subtype path names only that type.
					load(importedPath);
					final selected = get(importedPath);
					if (visible(selected, context.modulePath) && selected.getShortName() == raw)
						return selected;
					final sibling = moduleMember(importedPath, raw, context.modulePath);
					if (sibling != null)
						return sibling;
					final packaged = importedModulePackageMember(importedPath, raw, context.modulePath);
					if (packaged != null)
						return packaged;
			}
		}
		if (raw.indexOf(".") >= 0) {
			load(raw);
			final exact = get(raw);
			if (visible(exact, context.modulePath))
				return exact;
		}
		if (raw.indexOf(".") < 0) {
			load("StdTypes");
			final standard = moduleMember("StdTypes", raw, context.modulePath);
			if (standard != null)
				return standard;
		}
		var enclosingPackage = context.packagePath;
		while (enclosingPackage.length > 0) {
			load(enclosingPackage + "." + raw);
			final selected = get(enclosingPackage + "." + raw);
			if (visible(selected, context.modulePath))
				return selected;
			final dot = enclosingPackage.lastIndexOf(".");
			enclosingPackage = dot < 0 ? "" : enclosingPackage.substr(0, dot);
		}
		load(raw);
		final root = get(raw);
		if (visible(root, context.modulePath))
			return root;
		return null;
	}
}
