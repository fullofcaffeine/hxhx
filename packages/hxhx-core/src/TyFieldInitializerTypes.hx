private typedef CheckedFieldType = {
	final source:HxFieldDecl;
	final fingerprint:String;
	final type:TyType;
}

private typedef NullInitializedField = {
	final source:HxFieldDecl;
	final fingerprint:String;
}

/**
	Request-owned initializer evidence for fields without written types.
	Declarations remain immutable. The shared typer supplies declaring-module
	computation, and unresolved cycles cannot authorize a completed field type.

	An unannotated field initialized to `null` (`static var CACHE = null;`) starts in
	Haxe 4.3.7 as a nullable monomorph (`Null<?>`). The first compatible write or typed
	read refines that field to `Null<T>` and advances `revision`, so enclosing method and
	module passes rebuild with the settled type instead of keeping `Unknown`/`Dynamic`.
 */
class TyFieldInitializerTypes {
	final sources = new haxe.ds.ObjectMap<TyFieldInfo, HxFieldDecl>();
	final checked = new haxe.ds.ObjectMap<TyFieldInfo, CheckedFieldType>();
	final nullInitialized = new haxe.ds.ObjectMap<TyFieldInfo, NullInitializedField>();
	final active = new haxe.ds.ObjectMap<TyFieldInfo, Bool>();
	var revision:Int = 0;
	var infer:Null<(TyFieldInfo, HxFieldDecl) -> TyType>;

	public function new() {}

	/** Monotonic counter bumped whenever an unannotated `= null` field acquires a concrete `Null<T>` type. */
	public function getRevision():Int
		return revision;

	/** Register the exact source association when the index publishes the field. */
	public function register(field:TyFieldInfo, source:HxFieldDecl):Void {
		sources.set(field, source);
	}

	/**
		Rebind one field's parsed declaration after lazy expression-macro expansion rewrites its
		initializer expression. Clears any inferred type cached from the unexpanded AST and bumps
		`revision` when cached evidence was invalidated so earlier callers re-type cleanly.
	**/
	public function rebind(field:TyFieldInfo, updated:HxFieldDecl):Void {
		if (field == null || updated == null)
			throw "cannot rebind null field initializer source";
		final previous = sources.get(field);
		sources.set(field, updated);
		if (previous != updated) {
			final invalidated = checked.exists(field) || nullInitialized.exists(field);
			checked.remove(field);
			nullInitialized.remove(field);
			if (invalidated)
				revision++;
		}
	}

	public function configure(infer:(TyFieldInfo, HxFieldDecl) -> TyType):Void {
		this.infer = infer;
	}

	/**
		Refine an unannotated `= null` field from its first compatible write or typed read.

		Only a concrete value type (whose type parameters, if any, all belong to `ownParameters`)
		can bind the field; `Dynamic`, `null`, `Void`, incomplete types, and foreign type
		parameters leave the field open for later evidence. Returns the bound `Null<T>` when
		the field transitions from open to settled, or `null` when nothing changed.
	**/
	public function observeNullInitialized(field:TyFieldInfo, valueType:TyType, ?ownParameters:Array<TyTypeParameterId>):Null<TyType> {
		if (field == null || !field.getType().isUnknown() || valueType == null)
			return null;
		if (checked.exists(field))
			return null;
		if (!nullInitialized.exists(field))
			result(field);
		final entry = nullInitialized.get(field);
		if (entry == null)
			return null;
		final source = sources.get(field);
		final initializer = source == null ? null : HxFieldDecl.getInit(source);
		if (source != entry.source || initializer == null || TypedBodyFingerprint.exactExpression(initializer) != entry.fingerprint)
			throw 'field initializer type belongs to changed source';
		if (valueType.isUnknown() || valueType.hasUnknownComponent() || valueType.unwrapNull().isDynamic() || valueType.isNullLiteral()
			|| valueType.isVoid() || valueType.isNoNormalCompletion() || valueType.hasOpenMethodParameter())
			return null;
		if (valueType.hasTypeParameter() && !ownParametersOnly(valueType, ownParameters))
			return null;
		final selected = valueType.isNullable() ? valueType : TyType.nullable(valueType);
		checked.set(field, {source: entry.source, fingerprint: entry.fingerprint, type: selected});
		revision++;
		return selected;
	}

	static function ownParametersOnly(type:TyType, own:Null<Array<TyTypeParameterId>>):Bool {
		if (own == null || own.length == 0)
			return false;
		for (parameter in TyTypeSubstitution.parameterIdentities(type))
			if (own.filter(candidate -> candidate.equals(parameter)).length == 0)
				return false;
		return true;
	}

	/** Freeze checked results while retaining source and exact declaration ownership. */
	public function publish(owner:TyNominalInfo):TypedDeclaredFieldTypes {
		final entries = [];
		for (field in owner.getFieldInfos()) {
			final source = sources.get(field);
			final initializer = source == null ? null : HxFieldDecl.getInit(source);
			if (field.getType().isUnknown() && initializer != null)
				entries.push({
					declaration: field,
					source: source,
					fingerprint: TypedBodyFingerprint.exactExpression(initializer),
					type: result(field)
				});
		}
		return new TypedDeclaredFieldTypes(owner, entries);
	}

	public function result(field:TyFieldInfo):TyType {
		if (!field.getType().isUnknown())
			return field.getType();
		final source = sources.get(field);
		final initializer = source == null ? null : HxFieldDecl.getInit(source);
		if (initializer == null || infer == null)
			return field.getType();
		final fingerprint = TypedBodyFingerprint.exactExpression(initializer);
		final previous = checked.get(field);
		if (previous != null) {
			if (previous.source != source || previous.fingerprint != fingerprint)
				throw 'field initializer type belongs to changed source';
			return previous.type;
		}
		if (active.exists(field)) {
			// Every active consumer depends on this unresolved initialization cycle.
			for (consumer in active.keys())
				active.set(consumer, true);
			return TyType.unknown();
		}
		active.set(field, false);
		final selected = try {
			infer(field, source);
		} catch (error:haxe.Exception) {
			active.remove(field);
			throw error;
		}
		final cyclic = active.get(field);
		active.remove(field);
		if (!cyclic && selected.isNullLiteral()) {
			nullInitialized.set(field, {source: source, fingerprint: fingerprint});
			return TyType.unknown();
		}
		if (cyclic
			|| selected.hasUnknownComponent()
			|| selected.isNullLiteral()
			|| selected.isVoid()
			|| selected.isNoNormalCompletion())
			return TyType.unknown();
		checked.set(field, {source: source, fingerprint: fingerprint, type: selected});
		return selected;
	}
}
