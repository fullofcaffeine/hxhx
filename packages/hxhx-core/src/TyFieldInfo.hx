/**
	Stable target-neutral facts for one declared Haxe field.

	The semantic index creates this record while it resolves the owning type and
	field type. Later compiler analyses can therefore identify `Api.limit` from
	typed facts instead of guessing that `Api` is a type from its spelling. The
	record deliberately contains no target-language name or generated-code shape.
**/
class TyFieldInfo {
	final owner:TyNominalTypeId;
	final modulePath:String;
	final name:String;
	final type:TyType;
	final isStatic:Bool;
	final isPublic:Bool;
	final isFinal:Bool;
	final isInline:Bool;
	final hasInitializer:Bool;
	final propertyGet:String;
	final propertySet:String;
	final hasStorage:Bool;
	final noImportGlobal:Bool;
	final canonicalKey:String;
	final constant:TyFieldConstant;
	final allowTargets:Array<String>;
	final isModuleLevel:Bool;

	public function new(owner:TyNominalTypeId, modulePath:String, name:String, type:TyType, isStatic:Bool, isPublic:Bool, isFinal:Bool, isInline:Bool,
			hasInitializer:Bool, noImportGlobal:Bool = false, propertyGet:String = "", propertySet:String = "", ?constant:TyFieldConstant, isVar:Bool = false,
			?allowTargets:Array<String>, isModuleLevel:Bool = false) {
		this.owner = owner;
		this.modulePath = modulePath == null ? "" : StringTools.trim(modulePath);
		this.name = name == null ? "" : StringTools.trim(name);
		this.type = type == null ? TyType.unknown() : type;
		this.isStatic = isStatic;
		this.isPublic = isPublic;
		this.isFinal = isFinal;
		this.isInline = isInline;
		this.hasInitializer = hasInitializer;
		this.propertyGet = propertyGet == null ? "" : StringTools.trim(propertyGet);
		this.propertySet = propertySet == null ? "" : StringTools.trim(propertySet);
		// Accessor-only properties have no physical value. Either direct access
		// mode, or explicit @:isVar, gives the declaration real backing storage.
		this.hasStorage = isVar || directMode(this.propertyGet) || directMode(this.propertySet);
		this.noImportGlobal = noImportGlobal;
		this.constant = constant == null ? new TyFieldConstant(Ordinary) : constant;
		this.allowTargets = allowTargets == null ? [] : allowTargets.copy();
		this.isModuleLevel = isModuleLevel;
		final ownerName = owner == null ? "" : owner.getCanonicalName();
		canonicalKey = ownerName + "#" + (isStatic ? "static" : "instance") + "#" + this.name;
		if (ownerName.length == 0 || this.modulePath.length == 0 || this.name.length == 0)
			throw "typed field information requires owner, module, and field identities";
		if (this.constant.isEnumValue()
			&& (!isStatic
				|| !isInline
				|| this.propertySet != "never"
				|| this.type.getNominalIdentity() == null
				|| this.type.getNominalIdentity().getCanonicalName() != ownerName))
			throw "enum constant requires an inline read-only field of its owning abstract: " + canonicalKey;
		if (!this.constant.isEnumValue() && this.constant.hasResolvedValue() && (!isStatic || !isInline))
			throw "inline constant requires a static inline field: " + canonicalKey;
	}

	public function getOwner():TyNominalTypeId
		return owner;

	public function getModulePath():String
		return modulePath;

	public function getName():String
		return name;

	public function getType():TyType
		return type;

	public function getIsStatic():Bool
		return isStatic;

	public function getIsPublic():Bool
		return isPublic;

	public function getIsFinal():Bool
		return isFinal;

	public function getIsInline():Bool
		return isInline;

	public function getHasInitializer():Bool
		return hasInitializer;

	/** Return the exact Haxe read-access mode, such as `get` or `default`. **/
	public function getPropertyGet():String
		return propertyGet;

	/** Return the exact Haxe write-access mode, such as `set` or `never`. **/
	public function getPropertySet():String
		return propertySet;

	/** Whether this declaration owns a stored value in addition to any accessor calls. */
	public function getHasStorage():Bool
		return hasStorage;

	static function directMode(mode:String):Bool
		return mode == "" || mode == "default" || mode == "null";

	/** Whether `import Owner.*` must withhold this field from bare-name lookup. **/
	public function getNoImportGlobal():Bool
		return noImportGlobal;

	public function getCanonicalKey():String
		return canonicalKey;

	/** Resolved constant evidence remains attached to this field's dependency identity. */
	public function getConstant():TyFieldConstant
		return constant;

	/** Target paths granted private-field access by `@:allow(...)` on this field. **/
	public function getAllowTargets():Array<String>
		return allowTargets.copy();

	/** Whether this declaration is a module-level static field rather than a class static member. **/
	public function getIsModuleLevel():Bool
		return isModuleLevel;

	/** Whether another module may compile the initializer value into a reader. **/
	public function canEmbedCrossModuleValue():Bool
		return isPublic && isStatic && (hasInitializer || constant.isEnumValue()) && (isFinal || isInline);
}
