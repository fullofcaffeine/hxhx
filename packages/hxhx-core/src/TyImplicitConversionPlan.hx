/**
	Records one type conversion chosen by the shared Haxe typer before backend code
	generation.

	For example, `NullFloat += NullFloat` may use an operator whose right argument
	is `Float`. Haxe accepts that argument only when `NullFloat` declares a `to`
	conversion compatible with `Float`; the compound result can be stored back only
	when the abstract also declares a compatible `from` conversion. This plan keeps
	those two decisions explicit so target backends receive casts instead of
	repeating abstract-conversion lookup.

	The current bounded model supports exact types, `Int` to `Float`, `Dynamic`,
	and direct abstract headers. Two storage-preserving input headers can
	compose when one explicitly declares `@:transitive`.
	Unsupported routes, or multiple different compatible declarations on the same
	side, remain inapplicable rather than being guessed from the type used by a
	target language to store the value.
**/
class TyImplicitConversionPlan {
	static inline final EXACT = "exact";
	static inline final NUMERIC_WIDENING = "numeric-widening";
	static inline final DYNAMIC = "dynamic";
	static inline final ABSTRACT_TO = "abstract-to";
	static inline final ABSTRACT_FROM = "abstract-from";
	static inline final MAX_HEADER_DEPTH = 16;

	final kind:String;
	final actualType:TyType;
	final expectedType:TyType;
	final viaType:Null<TyType>;
	final score:Int;
	final backingType:Null<TyType>;
	final coreTypeCast:Bool;
	final representationPreserving:Bool;

	function new(kind:String, actualType:TyType, expectedType:TyType, viaType:Null<TyType>, score:Int, ?backingType:TyType, coreTypeCast:Bool = false,
			representationPreserving:Bool = false) {
		this.kind = kind;
		this.actualType = actualType;
		this.expectedType = expectedType;
		this.viaType = viaType;
		this.score = score;
		this.backingType = backingType;
		this.coreTypeCast = coreTypeCast;
		this.representationPreserving = representationPreserving;
	}

	/**
		Unwrap non-`@:coreType` abstracts and typedef aliases to their underlying storage type
		so header conversions between two abstracts sharing the same storage (e.g. `MyInt(Int)`
		-> `MyInt2(Int) from MyInt`) are recognized as representation-preserving casts.
		Returns `null` for `Unknown`, unresolved, or cyclic types so incomplete declarations
		never compare storage-equal.
	**/
	static function underlyingStorageType(index:Null<TyperIndex>, type:TyType, ?visited:haxe.ds.StringMap<TyType>):Null<TyType> {
		if (type == null)
			return null;
		final current = TyAliasExpansion.reveal(type);
		if (current.isUnknown() || current.isUnresolved())
			return null;
		if (index == null || current.isNullable())
			return current;
		final identity = current.getNominalIdentity();
		if (identity == null)
			return current;
		final info = index.getAbstractByFullName(identity.getCanonicalName());
		if (info == null || info.isCoreType())
			return current;
		final bindings = abstractBindings(info, current);
		final underlying = info.getUnderlyingType();
		if (bindings == null || underlying == null)
			return current;
		// A recursive alias can grow a fresh storage key before the next header step.
		// Revisit its definition only through a smaller, already supplied application.
		final seen = visited == null ? new haxe.ds.StringMap<TyType>() : visited;
		final alias = type.getAliasDefinition();
		final key = alias == null ? current.getSemanticKey() : "alias:" + alias.getCanonicalName();
		final previous = seen.get(key);
		if (previous != null && !nestedArgument(previous, type))
			return null;
		seen.set(key, type);
		return underlyingStorageType(index, TyTypeSubstitution.apply(underlying, bindings), seen);
	}

	/** Whether two storage types are complete, acyclic, and share the exact same semantic key. */
	static function sameUnderlyingStorage(index:Null<TyperIndex>, left:TyType, right:TyType):Bool {
		final leftStorage = underlyingStorageType(index, left);
		final rightStorage = underlyingStorageType(index, right);
		return leftStorage != null && rightStorage != null && sameSignature(leftStorage, rightStorage);
	}

	/**
		A written (?n:Int) and a literal's (?n:Null<Int>) describe the same
		optional input. Compare omission flags and all other types exactly.
	**/
	static function sameSignature(left:TyType, right:TyType):Bool {
		if (left.getSemanticKey() == right.getSemanticKey())
			return true;
		if (!left.isFunction() || !right.isFunction())
			return false;
		return callbackStorage(left).getSemanticKey() == callbackStorage(right).getSemanticKey();
	}

	/** Match the nullable parameter types seen inside a literal with optional inputs. */
	public static function callbackStorage(type:TyType):TyType {
		return type.withFunctionTypes([
			for (p in type.getFunctionParameters())
				p.isOptional && !p.type.isNullable() ? TyType.nullable(p.type) : p.type
		], type.getFunctionReturn() ?? TyType.unknown());
	}

	/**
		A structural field aliases existing storage. Only declared headers can change its
		view, and each edge must keep the same representation. At most one header
		in the entire path may lack @:transitive. Never ask the general conversion
		planner here, since it may start another structural proof for a record input.
	**/
	public static function storedHeader(index:TyperIndex, expected:TyType, actual:TyType, variant:Bool):Bool {
		if (index == null || (actual.getNominalIdentity() == null && expected.getNominalIdentity() == null))
			return false;
		try {
			return followsHeader(index, expected, actual, variant, false, true, []);
		} catch (error:TyperError) {
			// During recovery, revealing or comparing an alias-only cycle cannot prove storage.
			return false;
		}
	}

	/** Only the finite argument tree can prove descent. Unfolding a typedef can recreate its parent. */
	static function nestedArgument(outer:TyType, inner:TyType):Bool {
		for (argument in outer.getTypeArguments())
			if (argument.getSemanticKey() == inner.getSemanticKey() || nestedArgument(argument, inner))
				return true;
		return false;
	}

	static function followsHeader(index:TyperIndex, expected:TyType, actual:TyType, variant:Bool, converted:Bool, allowNonTransitive:Bool,
			path:Array<{identity:TyNominalTypeId, source:TyType, output:Bool}>):Bool {
		if (converted) {
			if (TyAssignmentCompatibility.sameType(expected, actual))
				return true;
			// A read-only projection can widen the exposed number. An invariant slot cannot.
			if (variant
				&& expected.isPrimitive()
				&& actual.isPrimitive()
				&& TyAssignmentCompatibility.classify(expected, actual, Unchecked) == Compatible)
				return true;
		}
		if (path.length >= MAX_HEADER_DEPTH)
			return false;
		for (output in [true, false]) {
			final source = output ? actual : expected;
			final identity = source.getNominalIdentity();
			final info = identity == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
			if (info == null || info.isCoreType() || (!allowNonTransitive && !info.isTransitive()))
				continue;
			final bindings = abstractBindings(info, source);
			final underlying = info.getUnderlyingType();
			if (bindings == null || underlying == null)
				continue;
			var recursive = false;
			for (step in path)
				if (step.output == output
					&& info.getIdentity().equals(step.identity)
					&& (TyAssignmentCompatibility.sameType(step.source, source) || !nestedArgument(step.source, source))) {
					recursive = true;
					break;
				}
			if (recursive)
				continue;
			final backing = TyTypeSubstitution.apply(underlying, bindings);
			for (header in (output ? info.getImplicitToTypes() : info.getImplicitFromTypes())) {
				final view = TyAliasExpansion.reveal(TyTypeSubstitution.apply(header, bindings));
				if (view.hasUnknownComponent() || view.hasUnresolvedComponent() || !sameUnderlyingStorage(index, backing, view))
					continue;
				final next = path.concat([{identity: info.getIdentity(), source: source, output: output}]);
				if (followsHeader(index, output ? expected : view, output ? view : actual, variant, true, allowNonTransitive && info.isTransitive(), next))
					return true;
			}
		}
		return false;
	}

	static function nullableCompatible(expected:TyType, actual:TyType):Bool {
		if (expected == null || actual == null)
			return false;
		if (sameSignature(expected, actual))
			return true;
		if (expected.isNullable())
			return nullableCompatible(expected.getNullableInner(), actual);
		if (actual.isNullable())
			return nullableCompatible(expected, actual.getNullableInner());
		return false;
	}

	/** Return `T` when `type` is parameterized `Dynamic<T>` (`StdTypes.Dynamic<T>`), otherwise null. **/
	public static function dynamicElementType(type:TyType):Null<TyType> {
		if (type == null)
			return null;
		final revealed = TyAliasExpansion.revealNonNullable(type);
		// A root-only index can still recognize a built-in hint before loading StdTypes.
		if (revealed.isUnresolved()
			&& revealed.getTypeArguments().length == 1
			&& TyType.fromHintText(revealed.getUnresolvedPath()).isDynamic())
			return revealed.getTypeArguments()[0];
		final identity = revealed.getNominalIdentity();
		if (identity != null && identity.getCanonicalName() == "StdTypes.Dynamic" && revealed.getTypeArguments().length == 1)
			return revealed.getTypeArguments()[0];
		return null;
	}

	/**
		Whether `actual` satisfies parameterized `Dynamic<T>` (for example `{a: 1}` satisfying
		`Dynamic<Int>` for `abstract DynamicAccess<T>(Dynamic<T>) from Dynamic<T>`).
		Every field of an anonymous structure must be compatible with `T`.
	**/
	public static function satisfiesParameterizedDynamic(index:Null<TyperIndex>, expected:TyType, actual:TyType):Bool {
		final element = dynamicElementType(expected);
		if (element == null || actual == null || actual.isUnknown())
			return false;
		final revealedActual = TyAliasExpansion.revealNonNullable(actual);
		if (revealedActual.isDynamic())
			return true;
		if (!revealedActual.isAnonymous())
			return false;
		if (element.isDynamic() || element.isUnknown())
			return true;
		for (field in revealedActual.getAnonymousFields()) {
			final ft = field.type;
			if (ft.isDynamic() || ft.isUnknown())
				continue;
			if (TyAssignmentCompatibility.classify(element, ft, Unchecked) == Compatible)
				continue;
			if (index != null && select(index, element, ft) != null)
				continue;
			final proof = new TyInferenceSolver("dynamic-element");
			if (index != null && TyStructuralConstraint.constrain(index, proof, TyInferenceSolver.fromType(ft), element))
				continue;
			return false;
		}
		return true;
	}

	/** A declared Dynamic input is a fallback; it must not hide conflicting specific conversions. */
	static function uniqueCompatible(types:Array<TyType>, expected:TyType, allowDynamicInput:Bool = false):Null<TyType> {
		var selected:Null<TyType> = null;
		var dynamicInput:Null<TyType> = null;
		for (type in types) {
			if (allowDynamicInput && type.isDynamic())
				dynamicInput = type;
			if (!nullableCompatible(expected, type))
				continue;
			if (selected != null && selected.getSemanticKey() != type.getSemanticKey())
				return null;
			selected = type;
		}
		return selected == null ? dynamicInput : selected;
	}

	/** Applied arguments bind exact declaration parameters before header or storage comparison. */
	static function abstractBindings(info:Null<TyAbstractInfo>, applied:TyType):Null<haxe.ds.StringMap<TyType>> {
		if (info == null || info.getTypeParameterIds().length != applied.getTypeArguments().length)
			return null;
		return TyTypeSubstitution.bind(info.getTypeParameterIds(), applied.getTypeArguments(), info.getIdentity().getCanonicalName());
	}

	/**
		A fresh record can take field context from a single declared input with
		the same storage. Do not infer permission from the backing type alone,
		or commit to one shape before competing conversions have been checked.
		The normal conversion planner still checks the resulting literal.
	**/
	public static function recordContext(index:Null<TyperIndex>, expected:Null<TyType>):Null<TyType> {
		if (expected == null)
			return null;
		final target = TyAliasExpansion.revealNonNullable(expected);
		final identity = target.getNominalIdentity();
		final info = index == null || identity == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
		final bindings = abstractBindings(info, target);
		if (bindings == null || info.isCoreType())
			return expected;
		final headers = info.getImplicitFromTypes();
		if (headers.length != 1)
			return expected;
		final record = TyAliasExpansion.revealNonNullable(TyTypeSubstitution.apply(headers[0], bindings));
		if ((!record.isAnonymous() && dynamicElementType(record) == null) || record.hasUnknownComponent())
			return expected;
		for (method in info.getDeclarations())
			if (method.getIsStatic() && TyAbstractMethodConversion.hasConversion(method.getMetadata(), "from"))
				return expected;
		final storage = TyTypeSubstitution.apply(info.getUnderlyingType(), bindings);
		return TyAssignmentCompatibility.sameType(record, TyAliasExpansion.revealNonNullable(storage)) ? record : expected;
	}

	/** Choose one bounded implicit conversion, or return null when none is proven. **/
	public static function select(index:TyperIndex, expected:TyType, actual:TyType):Null<TyImplicitConversionPlan> {
		return selectHeader(index, expected, actual, true);
	}

	static function selectHeader(index:TyperIndex, expected:TyType, actual:TyType, allowTransitive:Bool):Null<TyImplicitConversionPlan> {
		if (expected == null || actual == null || expected.isUnknown() || actual.isUnknown())
			return null;
		if (expected.getSemanticKey() == actual.getSemanticKey())
			return new TyImplicitConversionPlan(EXACT, actual, expected, null, 4);
		if (expected.getDisplay() == "Float" && actual.getDisplay() == "Int")
			return new TyImplicitConversionPlan(NUMERIC_WIDENING, actual, expected, null, 3);

		final actualIdentity = actual.getNominalIdentity();
		final actualAbstract = actualIdentity == null
			|| index == null ? null : index.getAbstractByFullName(actualIdentity.getCanonicalName());
		final actualBindings = abstractBindings(actualAbstract, actual);
		if (actualBindings != null) {
			final via = uniqueCompatible([
				for (type in actualAbstract.getImplicitToTypes())
					TyTypeSubstitution.apply(type, actualBindings)
			], expected);
			if (via != null) {
				final backing = TyTypeSubstitution.apply(actualAbstract.getUnderlyingType(), actualBindings);
				final preservesStorage = actualAbstract.isCoreType()
					|| (!(via.isNullable() && !expected.isNullable()) && sameUnderlyingStorage(index, backing, expected));
				return new TyImplicitConversionPlan(ABSTRACT_TO, actual, expected, via, 2, backing, actualAbstract.isCoreType(), preservesStorage);
			}
		}

		// A non-null input may use the inner declaration's header. The
		// selected plan still targets the original nullable parameter.
		final target = actual.isNullLiteral() ? expected : expected.unwrapNull();
		final expectedIdentity = target.getNominalIdentity();
		final expectedAbstract = expectedIdentity == null
			|| index == null ? null : index.getAbstractByFullName(expectedIdentity.getCanonicalName());
		final expectedBindings = abstractBindings(expectedAbstract, target);
		if (expectedBindings != null) {
			final instantiatedFromTypes = [
				for (type in expectedAbstract.getImplicitFromTypes())
					TyTypeSubstitution.apply(type, expectedBindings)
			];
			final backing = TyTypeSubstitution.apply(expectedAbstract.getUnderlyingType(), expectedBindings);
			final via = uniqueCompatible(instantiatedFromTypes, actual, true);
			if (via != null) {
				final preservesStorage = expectedAbstract.isCoreType()
					|| backing.isDynamic()
					|| (!(actual.isNullable() && !via.isNullable()) && sameUnderlyingStorage(index, backing, actual));
				return new TyImplicitConversionPlan(ABSTRACT_FROM, actual, expected, via, via.isDynamic() ? 1 : 2, backing, expectedAbstract.isCoreType(),
					preservesStorage);
			}
			// Structural header `from` match (e.g. `abstract Iter<T>(Iterator<T>) from Iterator<T>`
			// receiving a nominal `ArrayIterator<T>`): admitted only when a unique `from` type
			// matches the abstract's underlying storage and `actual` satisfies it structurally.
			var structuralVia:Null<TyType> = null;
			var structuralAmbiguous = false;
			for (candidate in instantiatedFromTypes) {
				if (candidate.isDynamic() || (actual.isNullable() && !candidate.isNullable()))
					continue;
				final revealedCandidate = TyAliasExpansion.revealNonNullable(candidate);
				final matchesStructural = revealedCandidate.isAnonymous() && sameUnderlyingStorage(index, backing, candidate) && {
					// In Haxe 4.3.7 an abstract `from {final x:T;}` accepts mutable `{var x:T;}`
					// while `from {var x:T;}` still rejects `{final x:T;}`.
					final fields = revealedCandidate.getAnonymousFields();
					final view = TyType.declaredAnonymous([
						for (field in fields)
							switch field.kind {
								case Variable(true, get, _):
									{
										name: field.name,
										type: field.type,
										kind: Variable(false, get, "never"),
										isOptional: field.isOptional,
										visibility: field.visibility,
										metadata: field.metadata.copy(),
										position: field.position
									};
								case _:
									field;
							}
					]);
					final expected = TyAliasExpansion.reveal(candidate).isNullable() ? TyType.nullable(view) : view;
					final proof = new TyInferenceSolver("abstract-from-structural");
					TyStructuralConstraint.constrain(index, proof, TyInferenceSolver.fromType(actual), expected);
				};
				final matchesDynamicParam = !matchesStructural
					&& dynamicElementType(candidate) != null
					&& sameUnderlyingStorage(index, backing, candidate)
					&& satisfiesParameterizedDynamic(index, candidate, actual);
				if (!matchesStructural && !matchesDynamicParam)
					continue;
				if (structuralVia != null && structuralVia.getSemanticKey() != candidate.getSemanticKey()) {
					structuralAmbiguous = true;
					break;
				}
				structuralVia = candidate;
			}
			if (structuralVia != null && !structuralAmbiguous)
				return new TyImplicitConversionPlan(ABSTRACT_FROM, actual, expected, structuralVia, 2, backing, expectedAbstract.isCoreType(), true);
			if (allowTransitive && !actual.hasUnknownComponent() && !expected.hasUnknownComponent()) {
				final leaf = transitiveInput(index, expectedAbstract, backing, instantiatedFromTypes, actual);
				if (leaf != null)
					return new TyImplicitConversionPlan(ABSTRACT_FROM, actual, expected, leaf, 2, backing, expectedAbstract.isCoreType(), true);
			}
		}

		if (expected.isDynamic() || satisfiesParameterizedDynamic(index, expected, actual))
			return new TyImplicitConversionPlan(DYNAMIC, actual, expected, null, 1);
		return null;
	}

	/**
		Try a second declared input only after direct matches. Keep the leaf
		contract for literal checking. Neither edge may invoke a method, and
		the inner lookup cannot follow another edge, even on a cyclic header.
	**/
	static function transitiveInput(index:TyperIndex, outer:TyAbstractInfo, backing:TyType, inputs:Array<TyType>, actual:TyType):Null<TyType> {
		var selected:Null<TyType> = null;
		for (input in inputs) {
			final intermediate = TyAliasExpansion.reveal(input);
			final identity = intermediate.getNominalIdentity();
			final inner = identity == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
			if (inner == null || (!outer.isTransitive() && !inner.isTransitive()))
				continue;
			if (!backing.isDynamic() && !sameUnderlyingStorage(index, backing, intermediate))
				continue;
			final step = selectHeader(index, intermediate, actual, false);
			if (step == null || step.kind != ABSTRACT_FROM || !step.isRepresentationPreservingAbstractConversion())
				continue;
			final leaf = step.getViaType();
			if (leaf == null || (selected != null && selected.getSemanticKey() != leaf.getSemanticKey()))
				return null;
			selected = leaf;
		}
		return selected;
	}

	public function getScore():Int
		return score;

	public function getKind():String
		return kind;

	public function getActualType():TyType
		return actualType;

	public function getExpectedType():TyType
		return expectedType;

	public function getViaType():Null<TyType>
		return viaType;

	/** Whether this plan projects an abstract through a declared `to` type. **/
	public function isAbstractTo():Bool
		return kind == ABSTRACT_TO;

	public function isAbstractFrom():Bool
		return kind == ABSTRACT_FROM;

	/** Whether this plan relies on a `@:coreType` abstract header cast without an underlying storage type. **/
	public function isCoreTypeCast():Bool
		return coreTypeCast;

	/**
		A declared output from erased storage can project one value to its
		declared destination, including its nullable form. This can change storage:
		the target owns the projection, and a container cannot apply it in place.
	**/
	public function canConvertAbstractValue(inTypeArgument:Bool = false):Bool {
		return isRepresentationPreservingAbstractConversion()
			|| (!inTypeArgument
				&& isAbstractTo()
				&& backingType != null
				&& backingType.isDynamic()
				&& viaType != null
				&& !expectedType.hasUnknownComponent()
				&& nullableCompatible(expectedType, viaType));
	}

	/**
		Whether a declared abstract conversion preserves the stored value.

		An output conversion exposes the exact storage type. An input conversion
		accepts that same type, or stores its value through Dynamic. A core type's header
		conversion is a cast, because the target owns its representation. A different
		representation can require executable conversion logic and must not become
		a plain typed cast here.
	**/
	public function isRepresentationPreservingAbstractConversion():Bool {
		// A `@:coreType` abstract has no backing type: its target defines the representation,
		// and Haxe 4.3.7 types its header conversion (`abstract Async to Handle`) as a cast.
		if (coreTypeCast && (isAbstractTo() || kind == ABSTRACT_FROM))
			return true;
		if (representationPreserving && (isAbstractTo() || kind == ABSTRACT_FROM))
			return true;
		if (backingType == null)
			return false;
		if (isAbstractTo())
			return backingType.getSemanticKey() == expectedType.getSemanticKey();
		if (kind == ABSTRACT_FROM)
			return backingType.isDynamic() || backingType.getSemanticKey() == actualType.getSemanticKey();
		return false;
	}

	/** Materialize the already-selected conversion in the shared typed body. **/
	public function apply(expression:TypedExpr):TypedExpr {
		if (expression.getType().getSemanticKey() != actualType.getSemanticKey())
			throw "implicit conversion operand differs from its selected source type";
		if (kind == EXACT)
			return expression.withType(expectedType);
		return TypedExpr.castValue(expression, expectedType.getDisplay(), expectedType, expression.getPosition(),
			isRepresentationPreservingAbstractConversion());
	}
}
