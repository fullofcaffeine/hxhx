package hxhx.macro;

import TyAnonymousField.TyAnonymousFieldKind;
import haxe.ds.StringMap;

/**
	Directional Haxe unification (`t1` unifies with `t2`) for project-macro `Context.unify` and
	`TypeTools.unify` (`type.unify` host request).

	Why this module exists separately
	- `TyType.unify(a, b)` merges two branch types symmetrically for the bootstrap typer; it does
	  not check `Int -> Float`, class/interface inheritance, structural subtyping, or abstract
	  `from`/`to` conversions.
	- `TyAssignmentCompatibility.classify` checks exact/primitive/function rules and returns
	  `Unknown` whenever inheritance, structural subtyping, or abstract conversion proof is needed.
	- Project macros (`Issue4306Macro`, `Issue5207Macro`, `Issue3346`, `Issue3365`) call
	  `Context.unify(t1, t2)` directly and expect a concrete `Bool` answer matching Haxe 4.3.7.

	What callers can rely on (input -> behavior -> output)
	- `unifies(actual, expected, index)` answers whether a value of type `actual` (`t1`) can be
	  used where `expected` (`t2`) is required:
	  - `Int -> Float` returns `true`; `Float -> Int` returns `false`.
	  - `Sub -> Base` and `Sub -> IFace` return `true`; `Base -> Sub` returns `false`.
	  - `Array<Int> -> Array<Float>` and `Array<Sub> -> Array<Base>` return `false` (invariant
		type parameters); `Array<Int> -> Array<Dynamic>` and `Array<Int> -> Array<Null<Int>>`
		return `true`; `Array<Dynamic> -> Array<Int>` returns `false`.
	  - `{ x : Int, y : String } -> { x : Int }` and `Sub -> { x : Int }` return `true`;
		`{ x : Int } -> { x : Float }` returns `false` (mutable structure fields are invariant),
		while `{ final x : Int } -> { final x : Float }` and
		`{ var x : Int } -> { var x(default, null) : Float }` return `true`.
	  - `(Base -> Sub) -> (Sub -> Base)` and `(Int -> Int) -> (Int -> Void)` return `true`.
	  - Single-hop abstract `from`/`to` header declarations and `@:from`/`@:to` methods unify
		(including constrained generic abstracts returned uninstantiated by `Context.getType`,
		such as `abstract A<T:{a:Int}>({}) from T` rejecting `{b:String}` and accepting `{a:Int}`).
		Chained multi-hop abstract casts (`A -> B -> Int`) return `false`, matching Haxe 4.3.7.
	  - `Void` unifies only with `Void`, monomorphs, and from core `Any` (never with `Dynamic` or
		concrete value types).

	Known bounds
	- Monomorphs exported to plugins (`TMono`) are stateless across RPC calls: unifying an unbound
	  monomorph reports whether unification succeeds without mutating a shared `Ref<Null<Type>>`.
	- `TyType` does not yet separate `AConst` object literals from `AClosed` structure types, so
	  missing `@:optional` fields on anonymous structures follow `TyStructuralConstraint` and are
	  accepted.
**/
class MacroTypeUnify {
	final index:TyperIndex;

	function new(index:TyperIndex) {
		this.index = index;
	}

	/** Return `true` when `actual` (`t1`) unifies with `expected` (`t2`) under Haxe 4.3.7 rules. */
	public static function unifies(actual:TyType, expected:TyType, index:TyperIndex):Bool {
		if (actual == null || expected == null)
			return false;
		return new MacroTypeUnify(index).check(actual, expected, true, [], []);
	}

	function check(rawActual:TyType, rawExpected:TyType, allowAbstractCast:Bool, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		if (rawActual == null || rawExpected == null)
			return false;
		final actual = normalize(rawActual);
		final expected = normalize(rawExpected);

		if (exactSame(actual, expected))
			return true;

		// Unbound monomorphs can bind to any type, including `Void` (verified against Haxe 4.3.7).
		if (isUnknownLike(actual) || isUnknownLike(expected))
			return true;

		if (actual.isNoNormalCompletion())
			return true;

		// Core `Any` promotes to any type (including `Void` via `@:to __promote<T>():T`),
		// whereas `Void` cannot cast to `Any`, `Dynamic`, or any concrete value type.
		if (isCoreAny(actual))
			return true;
		if (actual.isVoid() || expected.isVoid())
			return false;
		if (isCoreAny(expected))
			return true;

		if (isUntypedDynamic(actual) || isUntypedDynamic(expected))
			return true;

		final pairKey = actual.getSemanticKey() + "=>" + expected.getSemanticKey();
		if (structuralVisited.indexOf(pairKey) >= 0)
			return true;
		final nextVisited = structuralVisited.concat([pairKey]);

		final expectedDyn = parameterizedDynamicInner(expected);
		final actualDyn = parameterizedDynamicInner(actual);
		if (expectedDyn != null) {
			if (actualDyn != null)
				return check(actualDyn, expectedDyn, true, nextVisited, boundVisited);
			if (actual.isAnonymous()) {
				for (field in actual.getAnonymousFields())
					if (!check(field.type, expectedDyn, true, nextVisited, boundVisited))
						return false;
				return true;
			}
		}
		if (actualDyn != null && expected.isAnonymous()) {
			for (field in expected.getAnonymousFields())
				if (!check(actualDyn, field.type, true, nextVisited, boundVisited))
					return false;
			return true;
		}

		if (actual.isPrimitive() && expected.isPrimitive())
			return actual.getDisplay() == "Int" && expected.getDisplay() == "Float";

		if (actual.isTypeParameter()) {
			final parameter = actual.getTypeParameterIdentity();
			if (parameter != null && index != null) {
				final boundKey = parameter.getCanonicalKey() + "=>" + expected.getSemanticKey();
				if (boundVisited.indexOf(boundKey) < 0) {
					final nextBounds = boundVisited.concat([boundKey]);
					for (bound in index.getParameterBounds(parameter))
						if (check(bound, expected, allowAbstractCast, nextVisited, nextBounds))
							return true;
				}
			}
		}

		if (TyFunctionConstraint.accepts(expected, actual))
			return true;
		if (index != null && TyEnumValueCompatibility.accepts(index, expected, actual))
			return true;
		if (actual.getClassValueScheme() != null && actual.getClassValueScheme().accepts(expected))
			return true;

		if (actual.isFunction() && expected.isFunction() && unifyFunctions(actual, expected, nextVisited, boundVisited))
			return true;

		if (actual.getNominalIdentity() != null && expected.getNominalIdentity() != null) {
			final actualId = actual.getNominalIdentity();
			final expectedId = expected.getNominalIdentity();
			if (actualId.getCanonicalName() == expectedId.getCanonicalName()) {
				if (nominalArgumentsMatch(actual.getTypeArguments(), expected.getTypeArguments(), nextVisited, boundVisited))
					return true;
			} else if (index != null) {
				final ancestor = TyNominalAncestor.view(index, actual, expectedId);
				if (ancestor != null
					&& nominalArgumentsMatch(ancestor.getTypeArguments(), expected.getTypeArguments(), nextVisited, boundVisited))
					return true;
			}
		}

		if (expected.isAnonymous() && unifyToStructure(actual, expected, nextVisited, boundVisited))
			return true;

		if (allowAbstractCast && index != null && unifyViaAbstracts(actual, expected, nextVisited, boundVisited))
			return true;

		return false;
	}

	function normalize(type:TyType):TyType {
		var current = TyAliasExpansion.revealNonNullable(type);
		var steps = 0;
		while (steps < 16) {
			steps++;
			final identity = current.getNominalIdentity();
			if (identity == null)
				break;
			final canonical = identity.getCanonicalName();
			final args = current.getTypeArguments();
			if (canonical == "StdTypes.Null" && args.length == 1) {
				current = TyAliasExpansion.revealNonNullable(args[0]);
				continue;
			}
			if (args.length == 0
				&& (canonical == "StdTypes.Int" || canonical == "StdTypes.Float" || canonical == "StdTypes.Bool" || canonical == "StdTypes.Void"
					|| canonical == "StdTypes.Dynamic")) {
				return TyType.fromHintText(canonical.substr("StdTypes.".length));
			}
			break;
		}
		return current;
	}

	static function exactSame(actual:TyType, expected:TyType):Bool {
		final actualKey = actual.getSemanticKey();
		final expectedKey = expected.getSemanticKey();
		if (actualKey == expectedKey)
			return true;
		return (actualKey.indexOf("alias:") >= 0 || expectedKey.indexOf("alias:") >= 0)
			&& TyAliasEquivalence.equivalentTypes(expected, actual);
	}

	static function isUnknownLike(type:TyType):Bool
		return type.isUnknown() || type.isNullLiteral() || type.isOpenValue() || type.isOpenMethodParameter();

	function isCoreAny(type:TyType):Bool {
		final identity = type.getNominalIdentity();
		return identity != null && identity.getCanonicalName() == "Any" && index != null && index.getAbstractByFullName("Any") != null;
	}

	static function isUntypedDynamic(type:TyType):Bool {
		if (type.isDynamic())
			return type.getTypeArguments().length == 0;
		final identity = type.getNominalIdentity();
		return identity != null && identity.getCanonicalName() == "StdTypes.Dynamic" && type.getTypeArguments().length == 0;
	}

	static function parameterizedDynamicInner(type:TyType):Null<TyType> {
		if (type.isDynamic() && type.getTypeArguments().length == 1)
			return type.getTypeArguments()[0];
		final identity = type.getNominalIdentity();
		if (identity != null && identity.getCanonicalName() == "StdTypes.Dynamic" && type.getTypeArguments().length == 1)
			return type.getTypeArguments()[0];
		return null;
	}

	function unifyFunctions(actual:TyType, expected:TyType, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		final actualParams = actual.getFunctionParameters();
		final expectedParams = expected.getFunctionParameters();
		if (actualParams.length != expectedParams.length)
			return false;
		for (slot in 0...expectedParams.length) {
			final wanted = expectedParams[slot];
			final supplied = actualParams[slot];
			if (wanted.isOptional && !supplied.isOptional)
				return false;
			if (wanted.isRest != supplied.isRest)
				return false;
			final ok = wanted.isRest ? typeArgumentMatches(supplied.type, wanted.type, structuralVisited,
				boundVisited) : check(wanted.type, supplied.type, true, structuralVisited, boundVisited);
			if (!ok)
				return false;
		}
		final expectedRet = expected.getFunctionReturn();
		if (expectedRet != null && normalize(expectedRet).isVoid())
			return true;
		final actualRet = actual.getFunctionReturn();
		return check(actualRet, expectedRet, true, structuralVisited, boundVisited);
	}

	function nominalArgumentsMatch(actualArgs:Array<TyType>, expectedArgs:Array<TyType>, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		if (actualArgs.length != expectedArgs.length)
			return false;
		for (slot in 0...expectedArgs.length)
			if (!typeArgumentMatches(actualArgs[slot], expectedArgs[slot], structuralVisited, boundVisited))
				return false;
		return true;
	}

	/**
		Compare invariant type arguments and mutable structure fields under Haxe 4.3.7 rules:
		exact match (after alias/`Null` normalization), target `Dynamic` erasure, unbound
		monomorphs, structurally compatible anonymous arguments, and recursive nominal arguments.
		Source `Dynamic` does not satisfy a concrete target (`Array<Dynamic> -> Array<Int>` is false).
	**/
	function typeArgumentMatches(rawActual:TyType, rawExpected:TyType, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		if (rawActual == null || rawExpected == null)
			return false;
		final actual = normalize(rawActual);
		final expected = normalize(rawExpected);
		if (exactSame(actual, expected))
			return true;
		if (isUnknownLike(actual) || isUnknownLike(expected))
			return !actual.isVoid() && !expected.isVoid();
		if (isUntypedDynamic(expected))
			return !actual.isVoid();
		if (isUntypedDynamic(actual))
			return false;
		final pairKey = actual.getSemanticKey() + "=>" + expected.getSemanticKey();
		if (structuralVisited.indexOf(pairKey) >= 0)
			return true;
		final nextVisited = structuralVisited.concat([pairKey]);
		if (actual.isAnonymous() && expected.isAnonymous())
			return unifyAnonymousStructures(actual, expected, nextVisited, boundVisited);
		if (actual.isFunction() && expected.isFunction()) {
			final actualParams = actual.getFunctionParameters();
			final expectedParams = expected.getFunctionParameters();
			if (actualParams.length != expectedParams.length)
				return false;
			for (slot in 0...expectedParams.length) {
				if (actualParams[slot].isOptional != expectedParams[slot].isOptional
					|| actualParams[slot].isRest != expectedParams[slot].isRest)
					return false;
				if (!typeArgumentMatches(actualParams[slot].type, expectedParams[slot].type, nextVisited, boundVisited))
					return false;
			}
			return typeArgumentMatches(actual.getFunctionReturn(), expected.getFunctionReturn(), nextVisited, boundVisited);
		}
		final actualId = actual.getNominalIdentity();
		final expectedId = expected.getNominalIdentity();
		if (actualId != null && expectedId != null && actualId.getCanonicalName() == expectedId.getCanonicalName())
			return nominalArgumentsMatch(actual.getTypeArguments(), expected.getTypeArguments(), nextVisited, boundVisited);
		if (!actual.hasUnknownComponent() && !expected.hasUnknownComponent())
			return TyInferenceSolver.typeEqual(actual, expected);
		return false;
	}

	function unifyToStructure(actual:TyType, expected:TyType, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		final wantedFields = expected.getAnonymousFields();
		if (wantedFields.length == 0) {
			if (actual.isAnonymous())
				return true;
			if (actual.isPrimitive())
				return actual.getDisplay() == "String";
			if (index != null && TyEmptyObjectConstraint.accepts(actual, index))
				return true;
			final identity = actual.getNominalIdentity();
			if (identity != null && index != null) {
				final info = index.getByFullName(identity.getCanonicalName());
				if (info != null && !info.getIsEnum() && !Std.isOfType(info, TyAbstractInfo))
					return true;
			}
			return false;
		}
		if (actual.isAnonymous())
			return unifyAnonymousStructures(actual, expected, structuralVisited, boundVisited);
		if (index == null)
			return false;
		final nominalActual = if (actual.isPrimitive() && actual.getDisplay() == "String") {
			final info = index.getByFullName("String");
			info == null ? null : TyType.nominal(info.getIdentity(), []);
		} else {
			actual;
		};
		if (nominalActual == null || nominalActual.getNominalIdentity() == null)
			return false;
		final info = index.getByFullName(nominalActual.getNominalIdentity().getCanonicalName());
		if (info == null || !Std.isOfType(info, TyClassInfo))
			return false;
		return TyStructuralConstraint.constrain(index, new TyInferenceSolver("macro-unify-struct"), TyInferenceSolver.fromType(nominalActual), expected);
	}

	function unifyAnonymousStructures(actual:TyType, expected:TyType, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		final suppliedFields = actual.getAnonymousFields();
		for (wanted in expected.getAnonymousFields()) {
			var supplied:Null<TyAnonymousField> = null;
			for (candidate in suppliedFields)
				if (candidate.name == wanted.name) {
					supplied = candidate;
					break;
				}
			if (supplied == null) {
				if (wanted.isOptional)
					continue;
				return false;
			}
			if (!structureFieldCompatible(supplied, wanted, structuralVisited, boundVisited))
				return false;
		}
		return true;
	}

	/**
		Compare one supplied anonymous field against a required/optional target field.

		Haxe 4.3.7 treats `@:optional` on a structure field as permission to omit that field on an
		`AConst` object literal (with nullable field type); once declared on a structure, an optional
		field still unifies with a non-optional field of the same type outside `@:nullSafety`
		(`{x:Int, ?y:String} -> {x:Int, y:String}`, `{?y:String} -> {y:Null<String>}`, and
		`Array<{?y:String}> -> Array<{y:String}>` all unify in Haxe 4.3.7, matching
		`TyAssignmentCompatibility.invariantEqual` and `TyStructuralConstraint.memberRules`).
	**/
	function structureFieldCompatible(supplied:TyAnonymousField, wanted:TyAnonymousField, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		if (supplied.visibility != HxVisibility.Public)
			return false;
		return switch [wanted.kind, supplied.kind] {
			case [Method(_), Method(_)]:
				check(supplied.type, wanted.type, true, structuralVisited, boundVisited);
			case [Method(_), Variable(false, getter, setter)]:
				supplied.type.isFunction()
				&& accessMode(getter) == "default"
				&& accessMode(setter) == "default"
				&& check(supplied.type, wanted.type, true, structuralVisited, boundVisited);
			case [
				Variable(wantedFinal, wantedGet, wantedSet),
				Variable(suppliedFinal, suppliedGet, suppliedSet)
			]:
				if (accessMode(wantedGet) != accessMode(suppliedGet))
					return false;
				if (wantedFinal) {
					// Haxe 4.3.7 requires `final` on the supplied field when the target field is `final`,
					// and checks the field type covariantly (`{final x:Int} -> {final x:Float}` is true).
					suppliedFinal
					&& check(supplied.type, wanted.type, true, structuralVisited, boundVisited);
				} else if (accessMode(wantedSet) == "never" || accessMode(wantedSet) == "null") {
					// Read-only property target (`default, null` / `default, never`) accepts mutable or
					// read-only fields covariantly.
					check(supplied.type, wanted.type, true, structuralVisited, boundVisited);
				} else {
					!suppliedFinal && accessMode(wantedSet) == accessMode(suppliedSet) && typeArgumentMatches(supplied.type, wanted.type, structuralVisited,
						boundVisited)
					;
				}
			case _:
				false;
		};
	}

	static function accessMode(mode:String):String
		return mode == null || mode.length == 0 ? "default" : mode;

	function unifyViaAbstracts(actual:TyType, expected:TyType, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		// 1. Source abstract `to` headers and `@:to` methods.
		final actualAbs = abstractInfoOf(actual);
		if (actualAbs != null && actualAbs.getTypeParameterIds().length == actual.getTypeArguments().length) {
			final ownParams = uninstantiatedOwnerParams(actualAbs, actual);
			for (toType in actualAbs.getImplicitToTypes()) {
				final converted = TyNominalApplication.applyType(index, actualAbs, actual, toType);
				if (ownParams.length == 0) {
					if (check(converted, expected, false, structuralVisited, boundVisited))
						return true;
				} else if (matchUninstantiatedAbstract(converted, expected, ownParams, true, structuralVisited, boundVisited)) {
					return true;
				}
			}
			if (hasDirectToMethod(actualAbs, actual, expected, structuralVisited, boundVisited))
				return true;
		}

		// 2. Target abstract `from` headers and `@:from` methods.
		final expectedAbs = abstractInfoOf(expected);
		if (expectedAbs != null && expectedAbs.getTypeParameterIds().length == expected.getTypeArguments().length) {
			final ownParams = uninstantiatedOwnerParams(expectedAbs, expected);
			for (fromType in expectedAbs.getImplicitFromTypes()) {
				final accepted = TyNominalApplication.applyType(index, expectedAbs, expected, fromType);
				if (ownParams.length == 0) {
					if (check(actual, accepted, false, structuralVisited, boundVisited))
						return true;
				} else if (matchUninstantiatedAbstract(actual, accepted, ownParams, false, structuralVisited, boundVisited)) {
					return true;
				}
			}
			if (hasDirectFromMethod(expectedAbs, actual, expected, structuralVisited, boundVisited))
				return true;
		}

		// 3. Shared generic `@:to` / `@:from` method solver (covers generic cast methods such as
		// `@:to static function toStringMap<K:String, V>` and `@:from static function fromInt`).
		if (TyAbstractMethodConversion.select(index, expected, actual) != null)
			return true;

		return false;
	}

	function abstractInfoOf(type:TyType):Null<TyAbstractInfo> {
		final identity = type.getNominalIdentity();
		return identity == null ? null : index.getAbstractByFullName(identity.getCanonicalName());
	}

	/**
		Return the abstract's own declared type parameters that remain uninstantiated in `applied`
		(for example `A<T>` returned by `Context.getType("A")`). Concrete applications return `[]`.
	**/
	static function uninstantiatedOwnerParams(info:TyAbstractInfo, applied:TyType):Array<TyTypeParameterId> {
		final declared = info.getTypeParameterIds();
		final args = applied.getTypeArguments();
		final out = new Array<TyTypeParameterId>();
		for (slot in 0...declared.length) {
			final argParam = args[slot].getTypeParameterIdentity();
			if (argParam != null && argParam.equals(declared[slot]))
				out.push(declared[slot]);
		}
		return out;
	}

	/**
		Match an uninstantiated generic abstract conversion (`from T` or `to T`) by inferring its
		uninstantiated owner parameters from the opposite side and checking every declared
		type-parameter constraint (`index.getParameterBounds`).
	**/
	function matchUninstantiatedAbstract(actual:TyType, expected:TyType, ownParams:Array<TyTypeParameterId>, ownOnActual:Bool,
			structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		final ownSet = new StringMap<TyTypeParameterId>();
		for (parameter in ownParams)
			ownSet.set(parameter.getCanonicalKey(), parameter);
		final inferred = new StringMap<TyType>();
		final matched = ownOnActual ? bindTemplate(actual, expected, ownSet, inferred, true, structuralVisited,
			boundVisited) : bindTemplate(expected, actual, ownSet, inferred, false, structuralVisited, boundVisited);
		if (!matched)
			return false;
		for (parameter in ownParams) {
			final key = parameter.getCanonicalKey();
			final supplied = inferred.get(key);
			if (supplied == null)
				continue;
			for (bound in index.getParameterBounds(parameter)) {
				final appliedBound = TyTypeSubstitution.apply(bound, inferred);
				if (!check(supplied, appliedBound, true, structuralVisited, boundVisited))
					return false;
			}
		}
		return true;
	}

	function bindTemplate(template:TyType, concrete:TyType, ownSet:StringMap<TyTypeParameterId>, inferred:StringMap<TyType>, ownOnActual:Bool,
			structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		final normTemplate = normalize(template);
		final normConcrete = normalize(concrete);
		final param = normTemplate.getTypeParameterIdentity();
		if (param != null && ownSet.exists(param.getCanonicalKey())) {
			final key = param.getCanonicalKey();
			final existing = inferred.get(key);
			if (existing == null) {
				inferred.set(key, normConcrete);
				return true;
			}
			return typeArgumentMatches(normConcrete, existing, structuralVisited, boundVisited);
		}
		final templateId = normTemplate.getNominalIdentity();
		final concreteId = normConcrete.getNominalIdentity();
		if (templateId != null && concreteId != null && templateId.getCanonicalName() == concreteId.getCanonicalName()) {
			final tArgs = normTemplate.getTypeArguments();
			final cArgs = normConcrete.getTypeArguments();
			if (tArgs.length != cArgs.length)
				return false;
			for (slot in 0...tArgs.length)
				if (!bindTemplate(tArgs[slot], cArgs[slot], ownSet, inferred, ownOnActual, structuralVisited, boundVisited))
					return false;
			return true;
		}
		return ownOnActual ? check(normTemplate, normConcrete, false, structuralVisited,
			boundVisited) : check(normConcrete, normTemplate, false, structuralVisited, boundVisited);
	}

	function hasDirectToMethod(owner:TyAbstractInfo, actual:TyType, expected:TyType, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		for (declaration in owner.getDeclarations()) {
			if (declaration.getIsStatic() || declaration.getTypeParameterIds().length != 0)
				continue;
			if (!hasMeta(declaration.getMetadata(), "to"))
				continue;
			final signature = effectiveMethodType(declaration);
			if (signature.getFunctionParameters().length != 0)
				continue;
			final resultType = TyNominalApplication.applyType(index, owner, actual, signature.getFunctionReturn());
			if (check(resultType, expected, false, structuralVisited, boundVisited))
				return true;
		}
		return false;
	}

	function hasDirectFromMethod(owner:TyAbstractInfo, actual:TyType, expected:TyType, structuralVisited:Array<String>, boundVisited:Array<String>):Bool {
		for (declaration in owner.getDeclarations()) {
			if (!declaration.getIsStatic() || declaration.getTypeParameterIds().length != 0)
				continue;
			if (!hasMeta(declaration.getMetadata(), "from"))
				continue;
			final signature = effectiveMethodType(declaration);
			final parameters = signature.getFunctionParameters();
			if (parameters.length != 1 || parameters[0].isOptional || parameters[0].isRest)
				continue;
			final inputType = TyNominalApplication.applyType(index, owner, expected, parameters[0].type);
			final resultType = TyNominalApplication.applyType(index, owner, expected, signature.getFunctionReturn());
			if (check(actual, inputType, false, structuralVisited, boundVisited)
				&& check(resultType, expected, false, structuralVisited, boundVisited))
				return true;
		}
		return false;
	}

	function effectiveMethodType(declaration:TyDeclarationInfo):TyType {
		final callable = TyCallableSignature.fromDeclaration(declaration).getFunctionType();
		if (!callable.getFunctionReturn().hasUnknownComponent())
			return callable;
		final inferred = index.getMethodBodyResults().signature(declaration).getReturnType();
		return inferred.hasUnknownComponent() ? callable : callable.withFunctionTypes(callable.getFunctionArguments(), inferred);
	}

	static function hasMeta(metadata:Array<String>, target:String):Bool {
		for (entry in metadata) {
			var clean = StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			if (clean == target)
				return true;
		}
		return false;
	}
}
