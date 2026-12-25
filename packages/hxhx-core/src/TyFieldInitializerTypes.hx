private typedef CheckedFieldType = {
	final source:HxFieldDecl;
	final fingerprint:String;
	final type:TyType;
}

private typedef NullInitializedField = {
	final source:HxFieldDecl;
	final fingerprint:String;
}

private typedef OpenNominalField = {
	final source:HxFieldDecl;
	final fingerprint:String;
	var type:TyType;
}

/**
	Request-owned initializer evidence for fields without written types.
	Declarations remain immutable. The shared typer supplies declaring-module
	computation, and unresolved cycles cannot authorize a completed field type.

	An unannotated field initialized to `null` (`static var CACHE = null;`) starts in
	Haxe 4.3.7 as a nullable monomorph (`Null<?>`). The first compatible write or typed
	read refines that field to `Null<T>` and advances `revision`, so enclosing method and
	module passes rebuild with the settled type instead of keeping `Unknown`/`Dynamic`.

	Similarly, an unannotated field initialized to a generic container with omitted type
	arguments (`static var tupleMap = new Map();`, `static var items = [];`) starts as an
	open nominal type (`Map<?, ?>`, `Array<?>`) rather than falling back to `Unknown`.
	Member calls, `@:arrayAccess` reads/writes, and typed read contexts refine its unknown
	type-argument slots and advance `revision`, so the field initializer itself re-types
	with the refined expected type (e.g. selecting `toIntMap` for `new Map()`) and all
	call sites use the concrete container methods.
 */
class TyFieldInitializerTypes {
	final sources = new haxe.ds.ObjectMap<TyFieldInfo, HxFieldDecl>();
	final checked = new haxe.ds.ObjectMap<TyFieldInfo, CheckedFieldType>();
	final nullInitialized = new haxe.ds.ObjectMap<TyFieldInfo, NullInitializedField>();
	final openNominal = new haxe.ds.ObjectMap<TyFieldInfo, OpenNominalField>();
	final refinedOpenNominal = new haxe.ds.ObjectMap<TyFieldInfo, Bool>();
	final staticsOwners = new haxe.ds.ObjectMap<TyFieldInfo, TyNominalInfo>();
	final active = new haxe.ds.ObjectMap<TyFieldInfo, Bool>();
	var revision:Int = 0;
	var infer:Null<(TyFieldInfo, HxFieldDecl) -> TyType>;

	public function new() {}

	/** Monotonic counter bumped whenever an unannotated `= null` or open-nominal field refines its type. */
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
			final invalidated = checked.exists(field) || nullInitialized.exists(field) || openNominal.exists(field) || refinedOpenNominal.exists(field)
				|| staticsOwners.exists(field);
			checked.remove(field);
			nullInitialized.remove(field);
			openNominal.remove(field);
			refinedOpenNominal.remove(field);
			staticsOwners.remove(field);
			if (invalidated)
				revision++;
		}
	}

	public function configure(infer:(TyFieldInfo, HxFieldDecl) -> TyType):Void {
		this.infer = infer;
	}

	/** Record the class/enum whose statics an unannotated field holds (`static var e = Dummy`). */
	public function recordStaticsOwner(field:TyFieldInfo, owner:Null<TyNominalInfo>):Void {
		if (field == null || !field.getType().isUnknown())
			return;
		if (owner == null)
			staticsOwners.remove(field);
		else
			staticsOwners.set(field, owner);
	}

	/** The class/enum whose statics an unannotated field holds, inferring its initializer lazily if needed. */
	public function staticsOwnerOf(field:TyFieldInfo):Null<TyNominalInfo> {
		if (field == null || !field.getType().isUnknown())
			return null;
		if (!staticsOwners.exists(field) && !checked.exists(field))
			result(field);
		return staticsOwners.get(field);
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

	/**
		Whether `field` is an unannotated `= null` field that has not yet been refined to a
		concrete type. Reads of such fields into an explicit `Dynamic` destination are valid
		without mutating the field's still-open state.
	**/
	public function isNullInitialized(field:TyFieldInfo):Bool {
		if (field == null || !field.getType().isUnknown() || checked.exists(field))
			return false;
		if (!nullInitialized.exists(field))
			result(field);
		return nullInitialized.exists(field);
	}

	/**
		Whether `field` is an unannotated generic-container field (`static var m = new Map();`,
		`static var items = [];`) whose type arguments are still partially or fully unknown.
	**/
	public function isOpenNominal(field:TyFieldInfo):Bool {
		if (field == null || !field.getType().isUnknown() || checked.exists(field) || nullInitialized.exists(field))
			return false;
		if (!openNominal.exists(field))
			result(field);
		return openNominal.exists(field);
	}

	/**
		Return the expected type to feed into a field's own initializer pass.

		Written field types pass through unchanged. Unannotated open-nominal fields that have
		received at least one concrete refinement (`Map<Int, ...>`, `Array<String>`) return
		their refined type so multi-type and container initializers (`new Map()`, `[]`) select
		their concrete backing implementation on rebuild. Other unannotated fields keep `Unknown`.
	**/
	public function initializerExpectedType(field:TyFieldInfo):TyType {
		if (field == null || !field.getType().isUnknown())
			return field == null ? TyType.unknown() : field.getType();
		return refinedOpenNominal.exists(field) ? result(field) : field.getType();
	}

	/**
		Refine an unannotated open-nominal field's type arguments from a member call, indexed
		access, or typed read context.

		Only unknown or null-literal slots are refined; settled type arguments never change.
		Returns the updated nominal type when at least one slot became more specific (and bumps
		`revision` so earlier passes re-type cleanly), or `null` when nothing changed.
	**/
	public function observeOpenNominal(field:TyFieldInfo, ownerIdentity:TyNominalTypeId, argumentEvidence:Array<Null<TyType>>,
			?ownParameters:Array<TyTypeParameterId>):Null<TyType> {
		if (field == null
			|| !field.getType().isUnknown()
			|| ownerIdentity == null
			|| argumentEvidence == null
			|| checked.exists(field))
			return null;
		if (!openNominal.exists(field))
			result(field);
		final entry = openNominal.get(field);
		if (entry == null)
			return null;
		final source = sources.get(field);
		final initializer = source == null ? null : HxFieldDecl.getInit(source);
		if (source != entry.source || initializer == null || TypedBodyFingerprint.exactExpression(initializer) != entry.fingerprint)
			throw 'field initializer type belongs to changed source';
		final currentIdentity = entry.type.getNominalIdentity();
		final currentArgs = entry.type.getTypeArguments();
		if (currentIdentity == null || !currentIdentity.equals(ownerIdentity) || currentArgs.length != argumentEvidence.length)
			return null;
		final nextArgs = currentArgs.copy();
		var changed = false;
		for (slot in 0...currentArgs.length) {
			final evidence = argumentEvidence[slot];
			if (evidence == null)
				continue;
			final merged = mergeOpenSlot(currentArgs[slot], evidence, ownParameters, 0);
			if (merged != null) {
				nextArgs[slot] = merged;
				changed = true;
			}
		}
		if (!changed)
			return null;
		final nextType = TyType.nominal(ownerIdentity, nextArgs);
		refinedOpenNominal.set(field, true);
		if (!nextType.hasUnknownComponent()) {
			openNominal.remove(field);
			checked.set(field, {source: entry.source, fingerprint: entry.fingerprint, type: nextType});
		} else {
			entry.type = nextType;
		}
		revision++;
		return nextType;
	}

	/** Extract nominal owner type-parameter bindings by matching a method's declared parameter types against supplied argument types. */
	public static function matchOwnerTypeParameters(pattern:TyType, actual:TyType, bindings:haxe.ds.StringMap<TyType>):Void {
		if (pattern == null || actual == null || actual.isUnknown() || actual.isNullLiteral())
			return;
		if (pattern.isNullable()) {
			matchOwnerTypeParameters(pattern.unwrapNull(), actual.unwrapNull(), bindings);
			return;
		}
		if (pattern.isTypeParameter()) {
			final identity = pattern.getTypeParameterIdentity();
			if (identity != null && !bindings.exists(identity.getCanonicalKey()))
				bindings.set(identity.getCanonicalKey(), actual);
			return;
		}
		final actualUnwrapped = actual.unwrapNull();
		final patIdentity = pattern.getNominalIdentity();
		final actIdentity = actualUnwrapped.getNominalIdentity();
		if (patIdentity != null && actIdentity != null && patIdentity.equals(actIdentity)) {
			final patArgs = pattern.getTypeArguments();
			final actArgs = actualUnwrapped.getTypeArguments();
			if (patArgs.length == actArgs.length)
				for (index in 0...patArgs.length)
					matchOwnerTypeParameters(patArgs[index], actArgs[index], bindings);
			return;
		}
		if (pattern.isFunction() && actualUnwrapped.isFunction()) {
			final patArgs = pattern.getFunctionArguments();
			final actArgs = actualUnwrapped.getFunctionArguments();
			if (patArgs.length == actArgs.length) {
				for (index in 0...patArgs.length)
					matchOwnerTypeParameters(patArgs[index], actArgs[index], bindings);
				matchOwnerTypeParameters(pattern.getFunctionReturn(), actualUnwrapped.getFunctionReturn(), bindings);
			}
			return;
		}
		if (pattern.isAnonymous() && actualUnwrapped.isAnonymous()) {
			final patNames = pattern.getAnonymousFieldNames();
			final patTypes = pattern.getAnonymousFieldTypes();
			final actNames = actualUnwrapped.getAnonymousFieldNames();
			final actTypes = actualUnwrapped.getAnonymousFieldTypes();
			for (index in 0...patNames.length) {
				final actIndex = actNames.indexOf(patNames[index]);
				if (actIndex >= 0)
					matchOwnerTypeParameters(patTypes[index], actTypes[actIndex], bindings);
			}
		}
	}

	static function isOpenNominalCandidate(type:TyType):Bool {
		if (type == null || type.isNullable() || type.isNullLiteral() || type.isVoid() || type.isNoNormalCompletion())
			return false;
		final identity = type.getNominalIdentity();
		return identity != null && type.getTypeArguments().length > 0;
	}

	static function usableEvidence(candidate:TyType, ownParameters:Null<Array<TyTypeParameterId>>):Bool {
		if (candidate == null || candidate.unwrapNull().isUnknown() || candidate.hasUnresolvedComponent() || candidate.isNullLiteral()
			|| candidate.isVoid() || candidate.isNoNormalCompletion() || candidate.hasOpenMethodParameter() || candidate.unwrapNull().isDynamic())
			return false;
		if (candidate.hasTypeParameter() && !ownParametersOnly(candidate, ownParameters))
			return false;
		return true;
	}

	/**
		Monotonically refine an open slot (`Unknown`, `Null`, or a composite containing one).
		Returns `null` if no open leaf became strictly more specific.
	**/
	static function mergeOpenSlot(current:TyType, candidate:TyType, ownParameters:Null<Array<TyTypeParameterId>>, depth:Int):Null<TyType> {
		if (depth > 12 || !usableEvidence(candidate, ownParameters))
			return null;
		if (current.isUnknown())
			return candidate;
		if (current.isNullLiteral())
			return candidate.isNullable() ? candidate : TyType.nullable(candidate);
		if (!current.hasUnknownComponent() && !current.isNullLiteral())
			return null;
		if (current.isNullable()) {
			final inner = mergeOpenSlot(current.unwrapNull(), candidate.unwrapNull(), ownParameters, depth + 1);
			return inner == null ? null : (inner.isNullable() ? inner : TyType.nullable(inner));
		}
		final curIdentity = current.getNominalIdentity();
		final candUnwrapped = candidate.unwrapNull();
		final candIdentity = candUnwrapped.getNominalIdentity();
		if (curIdentity != null && candIdentity != null && curIdentity.equals(candIdentity)) {
			final curArgs = current.getTypeArguments();
			final candArgs = candUnwrapped.getTypeArguments();
			if (curArgs.length == candArgs.length && curArgs.length > 0) {
				final nextArgs = curArgs.copy();
				var changed = false;
				for (index in 0...curArgs.length) {
					final merged = mergeOpenSlot(curArgs[index], candArgs[index], ownParameters, depth + 1);
					if (merged != null) {
						nextArgs[index] = merged;
						changed = true;
					}
				}
				return changed ? TyType.nominal(curIdentity, nextArgs) : null;
			}
		}
		if (current.isAnonymous() && candUnwrapped.isAnonymous()) {
			final curNames = current.getAnonymousFieldNames();
			final curTypes = current.getAnonymousFieldTypes();
			final candNames = candUnwrapped.getAnonymousFieldNames();
			final candTypes = candUnwrapped.getAnonymousFieldTypes();
			final nextTypes = curTypes.copy();
			var changed = false;
			for (index in 0...curNames.length) {
				final candIndex = candNames.indexOf(curNames[index]);
				if (candIndex < 0)
					continue;
				final merged = mergeOpenSlot(curTypes[index], candTypes[candIndex], ownParameters, depth + 1);
				if (merged != null) {
					nextTypes[index] = merged;
					changed = true;
				}
			}
			return changed ? current.withAnonymousTypes(nextTypes) : null;
		}
		return null;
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
			if (field.getType().isUnknown() && initializer != null) {
				final resolved = result(field);
				final published = openNominal.exists(field) && !refinedOpenNominal.exists(field) ? TyType.unknown() : resolved;
				entries.push({
					declaration: field,
					source: source,
					fingerprint: TypedBodyFingerprint.exactExpression(initializer),
					type: published
				});
			}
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
		final open = openNominal.get(field);
		if (open != null) {
			if (open.source != source || open.fingerprint != fingerprint)
				throw 'field initializer type belongs to changed source';
			return open.type;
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
		if (!cyclic && selected.hasUnknownComponent() && isOpenNominalCandidate(selected)) {
			openNominal.set(field, {source: source, fingerprint: fingerprint, type: selected});
			return selected;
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
