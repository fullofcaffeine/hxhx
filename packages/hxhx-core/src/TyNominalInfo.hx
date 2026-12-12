/**
	Common semantic surface shared by classes and abstracts.

	Classes and abstracts remain distinct subclasses, while ordinary lookup can
	use their common fields and method signatures. This avoids pretending an
	abstract is a class merely to reuse bootstrap indexing code.
**/
class TyNominalInfo {
	final identity:TyNominalTypeId;
	final shortName:String;
	final modulePath:String;
	final fields:haxe.ds.StringMap<TyFieldInfo>;
	final properties:haxe.ds.StringMap<TyPropertyInfo>;
	final staticMethods:haxe.ds.StringMap<TyFunSig>;
	final instanceMethods:haxe.ds.StringMap<TyFunSig>;
	final staticMethodLists:haxe.ds.StringMap<Array<TyFunSig>>;
	final instanceMethodLists:haxe.ds.StringMap<Array<TyFunSig>>;
	final declarations:Array<TyDeclarationInfo>;
	final visibility:HxVisibility;
	final isEnum:Bool;
	final enumDeclaration:Null<HxEnumDeclaration>;
	final allowTargets:Array<String>;

	public function new(identity:TyNominalTypeId, shortName:String, modulePath:String, fields:haxe.ds.StringMap<TyFieldInfo>,
			properties:haxe.ds.StringMap<TyPropertyInfo>, staticMethods:haxe.ds.StringMap<TyFunSig>, instanceMethods:haxe.ds.StringMap<TyFunSig>,
			staticMethodLists:haxe.ds.StringMap<Array<TyFunSig>>, instanceMethodLists:haxe.ds.StringMap<Array<TyFunSig>>,
			declarations:Array<TyDeclarationInfo>, visibility:HxVisibility = HxVisibility.Public, isEnum:Bool = false, ?enumDeclaration:HxEnumDeclaration,
			?allowTargets:Array<String>) {
		this.identity = identity;
		this.shortName = shortName;
		this.modulePath = modulePath;
		// Callers intentionally provide concrete empty collections. Avoiding
		// conditional generic initialization keeps the OCaml bootstrap stable.
		this.fields = fields;
		this.properties = properties;
		this.staticMethods = staticMethods;
		this.instanceMethods = instanceMethods;
		this.staticMethodLists = staticMethodLists;
		this.instanceMethodLists = instanceMethodLists;
		this.declarations = declarations;
		this.visibility = visibility;
		this.isEnum = isEnum;
		this.enumDeclaration = enumDeclaration;
		this.allowTargets = allowTargets == null ? [] : allowTargets.copy();
		if (isEnum != (enumDeclaration != null))
			throw "semantic enum identity requires its exact constructor inventory";
	}

	/**
		Extract target paths from `@:allow(path, ...)` metadata entries on a type or field.
		For example, `@:allow(pkg.Friend)` yields `["pkg.Friend"]`.
	**/
	public static function parseAllowTargets(metadata:Null<Array<String>>):Array<String> {
		final targets = new Array<String>();
		if (metadata == null)
			return targets;
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			final open = clean.indexOf("(");
			if (open < 0 || StringTools.trim(clean.substring(0, open)) != "allow" || !StringTools.endsWith(clean, ")"))
				continue;
			for (raw in clean.substring(open + 1, clean.length - 1).split(",")) {
				final trimmed = StringTools.trim(raw);
				if (trimmed.length > 0)
					targets.push(trimmed);
			}
		}
		return targets;
	}

	/** Target paths granted private-member access by `@:allow(...)` on this type. **/
	public function getAllowTargets():Array<String>
		return allowTargets.copy();

	public function getIdentity():TyNominalTypeId
		return identity;

	public function getFullName():String
		return identity.getCanonicalName();

	public function getShortName():String
		return shortName;

	public function getModulePath():String
		return modulePath;

	public function getDeclarations():Array<TyDeclarationInfo>
		return declarations.copy();

	/** Whether another module may import this top-level type. **/
	public function getVisibility():HxVisibility
		return visibility;

	/** Whether this nominal declaration is a Haxe enum rather than an ordinary class. **/
	public function getIsEnum():Bool
		return isEnum;

	/** The parser's immutable constructor inventory includes both singleton values and payload constructors. */
	public function getEnumDeclaration():Null<HxEnumDeclaration>
		return enumDeclaration;

	/** Resolve the stable declaration record that owns one indexed signature. **/
	public function declarationForSignature(signature:TyFunSig):Null<TyDeclarationInfo> {
		if (signature == null)
			return null;
		for (declaration in declarations)
			if (declaration.getSignature() == signature)
				return declaration;
		return null;
	}

	/** Associate the parser declaration with its already stable semantic record during typing. **/
	public function declarationForSource(source:HxFunctionDecl):Null<TyDeclarationInfo> {
		if (source == null)
			return null;
		for (declaration in declarations)
			if (declaration.getSourceDeclaration() == source)
				return declaration;
		return null;
	}

	public function hasField(name:String):Bool
		return fields.exists(name);

	public function fieldType(name:String):Null<TyType>
		return fields.exists(name) ? fields.get(name).getType() : null;

	/** Return the exact declared field selected by the semantic owner. **/
	public function fieldInfo(name:String):Null<TyFieldInfo>
		return fields.exists(name) ? fields.get(name) : null;

	/** Return every declared field fact without exposing the mutable name index. **/
	public function getFieldInfos():Array<TyFieldInfo>
		return [for (field in fields) field];

	public function propertyInfo(name:String):Null<TyPropertyInfo>
		return properties.exists(name) ? properties.get(name) : null;

	public function staticMethod(name:String):Null<TyFunSig>
		return staticMethods.exists(name) ? staticMethods.get(name) : null;

	public function instanceMethod(name:String):Null<TyFunSig>
		return instanceMethods.exists(name) ? instanceMethods.get(name) : null;

	public function staticMethodCandidates(name:String):Array<TyFunSig>
		return staticMethodLists.exists(name) ? staticMethodLists.get(name) : [];

	public function instanceMethodCandidates(name:String):Array<TyFunSig>
		return instanceMethodLists.exists(name) ? instanceMethodLists.get(name) : [];
}
