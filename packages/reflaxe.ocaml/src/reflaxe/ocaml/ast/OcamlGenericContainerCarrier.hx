package reflaxe.ocaml.ast;

#if (macro || reflaxe_runtime)
import haxe.macro.Type;
import haxe.macro.TypeTools;
import reflaxe.ocaml.ast.OcamlExpr;
import reflaxe.ocaml.ast.OcamlPat;
import reflaxe.ocaml.ast.OcamlTypeExpr;
import reflaxe.ocaml.lowered.OcamlDynamicEqualityPlan.OcamlDynamicCarrierModel;
import reflaxe.ocaml.lowered.OcamlStandardArrayCallModel.OcamlStandardArrayCallTarget;
import reflaxe.ocaml.lowered.OcamlTypedDeclarationIdentity;
import reflaxe.ocaml.lowered.OcamlValueConversion;
import reflaxe.ocaml.lowered.OcamlValueConversion.OcamlPrimitiveCarrier;
import reflaxe.ocaml.lowered.OcamlValueConversion.OcamlValueCarrier;
import reflaxe.ocaml.lowered.OcamlValueConversion.OcamlValueConversionKind;

/**
	Builder callbacks required to materialize container and generic-callback
	carrier conversions without duplicating `OcamlBuilder`'s existing emitters
	or introducing direct private runtime references outside the builder.
**/
typedef OcamlGenericContainerCarrierServices = {
	final freshTmp:String->String;
	final applyValueConversion:(OcamlValueConversionKind, OcamlExpr) -> OcamlExpr;
	final boxForTypeParameterSlot:(Type, OcamlExpr) -> OcamlExpr;
	final hxNullExpr:() -> OcamlExpr;
	final typeExprFromHaxeType:Type->OcamlTypeExpr;
}

/**
	Aligns concrete `Array<T>`, `Map<K, T>`, and callback boundaries with the
	`TypeParameterValue` boxed carrier (`haxe_ocaml-9cqxj.9`).

	Why this boundary exists:
	- Generic Haxe functions such as `Array<T>` helpers, `Map<K, T>` helpers,
	  `Lambda.*`, and generic callbacks (`f:T -> U`) carry values of a type
	  parameter `T` as `Obj.t` using the `TypeParameterValue` contract:
	  `Bool` is boxed with `HxRuntime.box_bool`, `Null<Bool>` uses the tagged
	  Boolean form (`TagNullableBool`), and ordinary non-`ocaml.*` enums and
	  `Null<Enum>` are boxed with `HxEnum.box_if_needed`.
	- Mutable containers (`Array<T>` and `Map<K, T>`) can be created in concrete
	  code and passed by reference to generic code (or vice versa). Storing
	  concrete `Bool` / `Null<Bool>` / `Enum` / `Null<Enum>` elements in the
	  same `TypeParameterValue` boxed representation inside `HxArray` and `HxMap`
	  ensures both concrete and generic views agree on every read, write,
	  equality check, and stringification without copying the container.
	- All other concrete carriers (`Int`, `Float`, `String`, classes, arrays,
	  functions, `Dynamic`, and native `ocaml.*` interop enums) already share the
	  exact same runtime bit representation in concrete and generic code, so
	  `IntStore` / `FloatStore` / `StringStore` paths remain untouched.

	Invariants:
	- `OcamlValueConversion.requiresTypeParameterBox` is the single predicate
	  selecting which container element carriers are boxed in storage.
	- Concrete reads (`arr[i]`, `arr.pop()`, `arr.shift()`, `map.get(k)`,
	  `it.next()`, `pair.value`, and `Array.filter`/`sort`/`map` callback inputs)
	  unbox back to the concrete carrier using idempotent runtime helpers
	  (`HxRuntime.unbox_bool_or_obj` / `UntagNullableBool` / `HxEnum.unbox_or_obj`)
	  that preserve `hx_null` and accept already-unboxed values from user iterators.
	- Generic callbacks crossing `TFun` boundaries where any parameter or return
	  moves between a type parameter (or type-parameter-bearing container) and a
	  concrete type are wrapped once while preserving `hx_null` and left-to-right
	  argument evaluation.
**/
class OcamlGenericContainerCarrier {
	/**
		Converts a concrete container element/value expression into the uniform
		`TypeParameterValue` storage representation when required by
		`OcamlValueConversion.requiresTypeParameterBox`.

		Precondition: `value` already has the concrete OCaml type of `elementType`.
		Returns an expression whose OCaml type still unifies with the container's
		phantom `'a` element type (`bool`, `E.t`, or `Obj.t`).
	**/
	public static function boxContainerElement(elementType:Type, value:OcamlExpr, services:OcamlGenericContainerCarrierServices):OcamlExpr {
		final carrier = OcamlValueConversion.carrierOf(elementType);
		if (!OcamlValueConversion.requiresTypeParameterBox(carrier))
			return value;
		return switch (carrier) {
			case NativePrimitive(BoolCarrier) | NativeEnum(_):
				OcamlExpr.EApp(OcamlExpr.EIdent("Obj.magic"), [services.boxForTypeParameterSlot(elementType, value)]);
			case NullablePrimitive(BoolCarrier) | NullableEnum(_):
				isLiteralHxNull(value) ? value : services.boxForTypeParameterSlot(elementType, value);
			case _:
				value;
		};
	}

	/**
		Converts a stored container element read back to the concrete carrier of
		`elementType` when `requiresTypeParameterBox` applies.

		Used at concrete non-nullable element read boundaries (`arr[i]` fallback,
		`HxIterator.next`, Map pair `snd`, and `Array.filter`/`sort`/`map` inputs).
		At generic sites (`TypeParameterValue`), `requiresTypeParameterBox` is
		`false` so the boxed value passes through untouched.
	**/
	public static function unboxContainerElement(elementType:Type, value:OcamlExpr, services:OcamlGenericContainerCarrierServices):OcamlExpr {
		final carrier = OcamlValueConversion.carrierOf(elementType);
		if (!OcamlValueConversion.requiresTypeParameterBox(carrier))
			return value;
		final asObj = OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [value]);
		return switch (carrier) {
			case NativePrimitive(BoolCarrier):
				services.applyValueConversion(UnboxNullablePrimitive(BoolCarrier), asObj);
			case NullablePrimitive(BoolCarrier):
				services.applyValueConversion(UntagNullableBool, asObj);
			case NativeEnum(id):
				services.applyValueConversion(UnboxDynamicEnum(id), asObj);
			case NullableEnum(id):
				OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [services.applyValueConversion(UnboxDynamicEnum(id), asObj)]);
			case _:
				value;
		};
	}

	/**
		Converts a nullable container result (`Null<E>` from `Array.pop`,
		`Array.shift`, `NativeHxMap.get_*`, or `IMap.get`) from stored
		`TypeParameterValue` form to the concrete `Null<E>` `Obj.t` carrier.

		Preserves `HxRuntime.hx_null` for missing keys / empty arrays and leaves
		generic `Null<T>` (`TypeParameterValue`) results untouched.
	**/
	public static function unboxNullableContainerResult(resultType:Type, value:OcamlExpr, services:OcamlGenericContainerCarrierServices):OcamlExpr {
		final carrier = OcamlValueConversion.carrierOf(resultType);
		if (!OcamlValueConversion.requiresTypeParameterBox(carrier))
			return value;
		final asObj = OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [value]);
		return switch (carrier) {
			case NullablePrimitive(BoolCarrier):
				services.applyValueConversion(UntagNullableBool, asObj);
			case NullableEnum(id):
				OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [services.applyValueConversion(UnboxDynamicEnum(id), asObj)]);
			case _:
				value;
		};
	}

	/**
		Adapts the already-materialized callback expression passed to
		`HxArray.filter`, `HxArray.sort`, or `HxArray.map` when the input or output
		array element carrier requires `TypeParameterValue` boxing.

		Because `callbackExpr` is already bound to a temporary by
		`buildPlannedStandardArrayCall`, wrapping here never re-evaluates the source
		callback expression.
	**/
	public static function adaptStandardArrayCallback(target:OcamlStandardArrayCallTarget, elementType:Type, resultType:Type, callbackExpr:OcamlExpr,
			services:OcamlGenericContainerCarrierServices):OcamlExpr {
		final unboxIn = OcamlValueConversion.requiresTypeParameterBox(OcamlValueConversion.carrierOf(elementType));
		return switch (target.operation) {
			case Filter:
				if (!unboxIn)
					return callbackExpr;
				final rawName = services.freshTmp("arr_cb_x");
				final unboxedName = services.freshTmp("arr_cb_arg");
				OcamlExpr.EFun([OcamlPat.PVar(rawName)],
					OcamlExpr.ELet(unboxedName, unboxContainerElement(elementType, OcamlExpr.EIdent(rawName), services),
						OcamlExpr.EApp(callbackExpr, [OcamlExpr.EIdent(unboxedName)]), false));
			case Sort:
				if (!unboxIn)
					return callbackExpr;
				final rawA = services.freshTmp("arr_cmp_a");
				final rawB = services.freshTmp("arr_cmp_b");
				final unboxedA = services.freshTmp("arr_cmp_arg_a");
				final unboxedB = services.freshTmp("arr_cmp_arg_b");
				OcamlExpr.EFun([OcamlPat.PVar(rawA), OcamlPat.PVar(rawB)],
					OcamlExpr.ELet(unboxedA, unboxContainerElement(elementType, OcamlExpr.EIdent(rawA), services),
						OcamlExpr.ELet(unboxedB, unboxContainerElement(elementType, OcamlExpr.EIdent(rawB), services),
							OcamlExpr.EApp(callbackExpr, [OcamlExpr.EIdent(unboxedA), OcamlExpr.EIdent(unboxedB)]), false),
						false));
			case Map:
				// The only admitted wider input accepts the stored representation.
				// Keep Boolean and enum tags intact when erasing the phantom element type.
				final storedInput = target.argumentSemanticTypeIds[0] != target.parameterSemanticTypeIds[0];
				final resultElementType = arrayElementType(resultType);
				final boxOut = resultElementType != null
					&& OcamlValueConversion.requiresTypeParameterBox(OcamlValueConversion.carrierOf(resultElementType));
				if (!storedInput && !unboxIn && !boxOut)
					return callbackExpr;
				final rawName = services.freshTmp("arr_map_x");
				final raw = OcamlExpr.EIdent(rawName);
				final argExpr = if (storedInput) {
					OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [raw]);
				} else {
					unboxContainerElement(elementType, raw, services);
				};
				final argName = services.freshTmp("arr_map_arg");
				final callExpr = OcamlExpr.EApp(callbackExpr, [OcamlExpr.EIdent(argName)]);
				final body = if (boxOut && resultElementType != null) {
					final resName = services.freshTmp("arr_map_res");
					OcamlExpr.ELet(resName, callExpr, boxContainerElement(resultElementType, OcamlExpr.EIdent(resName), services), false);
				} else {
					callExpr;
				};
				OcamlExpr.EFun([OcamlPat.PVar(rawName)], OcamlExpr.ELet(argName, argExpr, body, false));
			case _:
				callbackExpr;
		};
	}

	/**
		Wraps a function value crossing a `TFun` boundary when any parameter or
		return type moves between a type parameter (or type-parameter-bearing type
		such as `Array<T>` or `Map<K, T>`) and a concrete type.

		Returns `null` when no generic carrier conversion is required so ordinary
		monomorphic callbacks retain their exact previous lowering.
	**/
	public static function adaptGenericCallbackIfNeeded(expectedType:Type, actualType:Type, buildCallbackValue:() -> OcamlExpr, isGuaranteedNonNull:Bool,
			isCallableView:Bool, isNullableSource:Bool, services:OcamlGenericContainerCarrierServices):Null<OcamlExpr> {
		final lhsFn = unwrapFunctionType(expectedType);
		final rhsFn = unwrapFunctionType(actualType);
		if (lhsFn == null || rhsFn == null)
			return null;
		if (lhsFn.args.length != rhsFn.args.length)
			return null;
		if (!functionCrossesTypeParameterBoundary(lhsFn.args, lhsFn.ret, rhsFn.args, rhsFn.ret))
			return null;
		final callbackValue = buildCallbackValue();

		final cbTmp = services.freshTmp("generic_cb");
		final cbIdent = OcamlExpr.EIdent(cbTmp);
		final calleeExpr = if (isNullableSource) {
			OcamlExpr.EAnnot(OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "obj"), [cbIdent]),
				services.typeExprFromHaxeType(TFun(rhsFn.args, rhsFn.ret)));
		} else if (isCallableView) {
			OcamlCallableViewSyntax.invocation(cbIdent);
		} else {
			cbIdent;
		};

		final pats:Array<OcamlPat> = [];
		final convertedBindings:Array<{name:String, value:OcamlExpr}> = [];
		final callArgs:Array<OcamlExpr> = [];
		if (lhsFn.args.length == 0) {
			pats.push(OcamlPat.PConst(OcamlConst.CUnit));
			callArgs.push(OcamlExpr.EConst(OcamlConst.CUnit));
		} else {
			for (i in 0...lhsFn.args.length) {
				final paramName = services.freshTmp("cb_p_" + i);
				pats.push(OcamlPat.PVar(paramName));
				// Contravariant parameter conversion: caller supplies `lhsFn.args[i].t`,
				// underlying callback expects `rhsFn.args[i].t`.
				final convertedParam = convertCallbackValue(lhsFn.args[i].t, rhsFn.args[i].t, OcamlExpr.EIdent(paramName), services);
				final convertedName = services.freshTmp("cb_arg_" + i);
				convertedBindings.push({name: convertedName, value: convertedParam});
				callArgs.push(OcamlExpr.EIdent(convertedName));
			}
		}

		final invoke = OcamlExpr.EApp(calleeExpr, callArgs);
		var body:OcamlExpr = if (isVoidType(lhsFn.ret) && isVoidType(rhsFn.ret)) {
			invoke;
		} else if (isVoidType(lhsFn.ret) && !isVoidType(rhsFn.ret)) {
			OcamlExpr.ESeq([
				OcamlExpr.EApp(OcamlExpr.EIdent("ignore"), [invoke]),
				OcamlExpr.EConst(OcamlConst.CUnit)
			]);
		} else if (!isVoidType(lhsFn.ret) && isVoidType(rhsFn.ret)) {
			// Generic caller expects a value (e.g. `U` = `Obj.t`) from a `Void`-returning callback.
			OcamlExpr.ESeq([invoke, services.hxNullExpr()]);
		} else {
			final resTmp = services.freshTmp("cb_res");
			OcamlExpr.ELet(resTmp, invoke, convertCallbackValue(rhsFn.ret, lhsFn.ret, OcamlExpr.EIdent(resTmp), services), false);
		};
		var bindIdx = convertedBindings.length;
		while (bindIdx-- > 0) {
			final b = convertedBindings[bindIdx];
			body = OcamlExpr.ELet(b.name, b.value, body, false);
		}

		final adapter = OcamlExpr.EFun(pats, body);
		if (isNullableSource) {
			final isNull = OcamlExpr.EBinop(OcamlBinop.PhysEq, cbIdent, services.hxNullExpr());
			return OcamlExpr.ELet(cbTmp, callbackValue,
				OcamlExpr.EIf(isNull, OcamlExpr.EApp(OcamlExpr.EIdent("Obj.magic"), [services.hxNullExpr()]), adapter), false);
		}
		if (!isGuaranteedNonNull) {
			final isNull = OcamlExpr.EBinop(OcamlBinop.PhysEq, OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [cbIdent]),
				services.hxNullExpr());
			return OcamlExpr.ELet(cbTmp, callbackValue,
				OcamlExpr.EIf(isNull, OcamlExpr.EApp(OcamlExpr.EIdent("Obj.magic"), [services.hxNullExpr()]), adapter), false);
		}
		return OcamlExpr.ELet(cbTmp, callbackValue, adapter, false);
	}

	/** Extracts the element type `E` of a standard `Array<E>` (following aliases/nulls). */
	public static function arrayElementType(type:Type):Null<Type> {
		final unwrapped = OcamlDynamicCarrierModel.followNoAbstracts(OcamlDynamicCarrierModel.unwrapNullType(type));
		return switch (unwrapped) {
			case TInst(clsRef, params) if (params.length == 1):
				final cls = clsRef.get();
				((cls.pack ?? []).length == 0 && cls.name == "Array") ? params[0] : null;
			case _:
				null;
		};
	}

	/** Returns whether `cls` is the target-authored `haxe.ds.NativeHxMap` extern. */
	public static function isNativeHxMapClass(cls:ClassType):Bool {
		if (!cls.isExtern)
			return false;
		final rewritten = (cls.pack ?? []).concat([cls.name]).join(".");
		return OcamlTypedDeclarationIdentity.canonicalSourceName(cls.meta, rewritten, "a class") == "haxe.ds.NativeHxMap";
	}

	/**
		Extracts the value type `V` from the first argument of a `NativeHxMap`
		operation (`StringMap<V>`, `IntMap<V>`, or `ObjectMap<K, V>`).
	**/
	public static function nativeMapValueType(mapType:Type):Null<Type> {
		return switch (TypeTools.follow(OcamlDynamicCarrierModel.unwrapNullType(mapType))) {
			case TInst(_, params) if (params.length > 0):
				params[params.length - 1];
			case _:
				null;
		};
	}

	static function convertCallbackValue(fromType:Type, toType:Type, value:OcamlExpr, services:OcamlGenericContainerCarrierServices):OcamlExpr {
		final fromCarrier = OcamlValueConversion.carrierOf(fromType);
		final toCarrier = OcamlValueConversion.carrierOf(toType);

		if (fromCarrier == TypeParameterValue && toCarrier == TypeParameterValue)
			return value;

		if (fromCarrier == TypeParameterValue && toCarrier != TypeParameterValue)
			return unboxFromTypeParameterSlot(toType, toCarrier, value, services);

		if (fromCarrier != TypeParameterValue && toCarrier == TypeParameterValue)
			return services.boxForTypeParameterSlot(fromType, value);

		// Nested callback parameter/return crossing a type-parameter boundary.
		final nested = adaptGenericCallbackIfNeeded(toType, fromType, () -> value, false, false, false, services);
		if (nested != null)
			return nested;

		// Composite type with different phantom/erased OCaml type parameters
		// (for example `Array<T>` vs `Array<Color>` or `Map<String, T>` vs `Map<String, Color>`).
		// Runtime storage agrees by the unified container invariant, so `Obj.magic`
		// adapts only the OCaml static type parameter.
		if (containsTypeParameter(fromType) != containsTypeParameter(toType))
			return OcamlExpr.EApp(OcamlExpr.EIdent("Obj.magic"), [value]);

		return value;
	}

	static function unboxFromTypeParameterSlot(targetType:Type, targetCarrier:OcamlValueCarrier, value:OcamlExpr,
			services:OcamlGenericContainerCarrierServices):OcamlExpr {
		final tableConversion = OcamlValueConversion.between(TypeParameterValue, targetCarrier);
		if (tableConversion != null) {
			final converted = services.applyValueConversion(tableConversion, value);
			return targetCarrier == FunctionValue ? OcamlExpr.EAnnot(converted, services.typeExprFromHaxeType(targetType)) : converted;
		}
		return switch (targetCarrier) {
			case NullablePrimitive(IntCarrier) | NullablePrimitive(FloatCarrier) | NullableObjectReference | DynamicObj | NullableFunction:
				// Already `Obj.t` with the exact same representation as `TypeParameterValue`.
				value;
			case _:
				OcamlExpr.EApp(OcamlExpr.EIdent("Obj.magic"), [value]);
		};
	}

	static function functionCrossesTypeParameterBoundary(lhsArgs:Array<{name:String, opt:Bool, t:Type}>, lhsRet:Type,
			rhsArgs:Array<{name:String, opt:Bool, t:Type}>, rhsRet:Type):Bool {
		for (i in 0...lhsArgs.length) {
			if (pairCrossesTypeParameterBoundary(lhsArgs[i].t, rhsArgs[i].t))
				return true;
		}
		return pairCrossesTypeParameterBoundary(rhsRet, lhsRet);
	}

	static function pairCrossesTypeParameterBoundary(fromType:Type, toType:Type):Bool {
		final fromCarrier = OcamlValueConversion.carrierOf(fromType);
		final toCarrier = OcamlValueConversion.carrierOf(toType);
		if (fromCarrier == TypeParameterValue || toCarrier == TypeParameterValue)
			return fromCarrier != toCarrier;
		final fromFn = unwrapFunctionType(fromType);
		final toFn = unwrapFunctionType(toType);
		if (fromFn != null && toFn != null && fromFn.args.length == toFn.args.length)
			return functionCrossesTypeParameterBoundary(toFn.args, toFn.ret, fromFn.args, fromFn.ret);
		return containsTypeParameter(fromType) != containsTypeParameter(toType);
	}

	/**
		Returns whether `type` is or structurally contains a Haxe type parameter
		(`KTypeParameter`). Used both to detect generic callback boundaries and to
		keep OCaml-native polymorphic `extern` calls unboxed.
	**/
	public static function containsTypeParameter(type:Type, depth:Int = 0):Bool {
		if (depth > 32)
			return false;
		final carrier = OcamlValueConversion.carrierOf(type);
		if (carrier == TypeParameterValue)
			return true;
		return switch (TypeTools.follow(type)) {
			case TInst(cRef, params):
				if (cRef.get().kind.match(KTypeParameter(_)))
					return true;
				for (p in params)
					if (containsTypeParameter(p, depth + 1))
						return true;
				false;
			case TEnum(_, params) | TAbstract(_, params):
				for (p in params)
					if (containsTypeParameter(p, depth + 1))
						return true;
				false;
			case TFun(args, ret):
				if (containsTypeParameter(ret, depth + 1))
					return true;
				for (a in args)
					if (containsTypeParameter(a.t, depth + 1))
						return true;
				false;
			case TAnonymous(aRef):
				for (f in aRef.get().fields)
					if (containsTypeParameter(f.type, depth + 1))
						return true;
				false;
			case TDynamic(inner): inner != null && containsTypeParameter(inner, depth + 1);
			case _:
				false;
		};
	}

	/** Returns whether `type` (unwrapping aliases and `Null<...>`) is a function type (`TFun`). */
	public static function isFunctionType(type:Type):Bool {
		return unwrapFunctionType(type) != null;
	}

	static function unwrapFunctionType(type:Type):Null<{args:Array<{name:String, opt:Bool, t:Type}>, ret:Type}> {
		return switch (OcamlDynamicCarrierModel.followNoAbstracts(OcamlDynamicCarrierModel.unwrapNullType(type))) {
			case TFun(args, ret): {args: args, ret: ret};
			case _: null;
		};
	}

	static function isVoidType(type:Type):Bool {
		return switch (TypeTools.follow(type)) {
			case TAbstract(aRef, _):
				final a = aRef.get();
				(a.pack ?? []).length == 0 && a.name == "Void";
			case _: false;
		};
	}

	static function isLiteralHxNull(expr:OcamlExpr):Bool {
		return switch (expr) {
			case EField(EIdent(modName), fieldName) if (modName == "HxRuntime" && fieldName == "hx_null"): true;
			case _: false;
		};
	}
}
#end
