package reflaxe.ocaml.lowered;

// The carrier enums, `between`, and `carrierOfRepresentation` are pure, so the call and local
// planners can use them in the hosted `reflaxe_runtime` build. The functions that read Haxe
// `Type` values require the carrier model from a macro or standalone compiler host.
#if (macro || reflaxe_runtime)
#if (macro || reflaxe_host)
import haxe.macro.Type;
import reflaxe.ocaml.util.OcamlTypeTools as TypeTools;
import reflaxe.ocaml.lowered.OcamlDynamicEqualityPlan.OcamlDynamicCarrierModel;
import reflaxe.ocaml.lowered.OcamlStaticStringPlan.OcamlStaticStringPlanner;
#end
import reflaxe.ocaml.lowered.OcamlRepresentationModel.OcamlRepresentationBoxingPolicy;
import reflaxe.ocaml.lowered.OcamlRepresentationModel.OcamlRepresentationSelection;

/** The native OCaml value that a primitive carrier holds. */
enum abstract OcamlPrimitiveCarrier(String) to String {
	var IntCarrier = "int";
	var FloatCarrier = "float";
	var BoolCarrier = "bool";
}

/**
	How `reflaxe.ocaml` stores a value of one Haxe type.

	Two carriers can share one OCaml type. For example, `Null<Bool>` and `Dynamic`
	are both `Obj.t`, but `Null<Bool>` holds a plain OCaml `bool`, and `Dynamic`
	holds a tagged Boolean. A value that moves between two different carriers
	needs a conversion, even when OCaml accepts the value unchanged.
**/
enum OcamlValueCarrier {
	/** A native OCaml `int`, `float`, or `bool`. `haxe.Int32` uses the `int` carrier. */
	NativePrimitive(kind:OcamlPrimitiveCarrier);

	/** `Null<Int>`, `Null<Float>`, or `Null<Bool>`: an `Obj.t` that holds the native value or `HxRuntime.hx_null`. */
	NullablePrimitive(kind:OcamlPrimitiveCarrier);

	/** A Haxe enum value as its native OCaml variant. */
	NativeEnum(semanticTypeId:String);

	/** `Null<E>` for an enum `E`: an `Obj.t` that holds the native variant or `HxRuntime.hx_null`. */
	NullableEnum(semanticTypeId:String);

	/** `Dynamic`, `Any`, or an anonymous structure stored in `HxAnon`: the general-purpose `Obj.t`. */
	DynamicObj;

	/** A class instance, a string, or an array-backed abstract, nullable or not. */
	ObjectReference;

	/**
		`Null<A>` for a non-core value abstract `A` backed by a reference type
		(such as `Null<MyStr>`, `Null<Map<K,V>>`, or `Null<ConversionList>`): an
		`Obj.t` carrying `Obj.repr <ref>` or `HxRuntime.hx_null`, matching
		`OcamlCompiler.ocamlTypeExprFromHaxeType`.
	**/
	NullableObjectReference;

	/**
		A value of a type parameter: an `Obj.t` that holds the boxed value. Generic
		code writes `Bool` and `Null<Bool>` with the tagged Boolean form, ordinary
		Haxe enums with `HxEnum.box_if_needed`, and other values with `Obj.repr`.
	**/
	TypeParameterValue;

	/** A function value. */
	FunctionValue;

	/** `Null<A -> B>`: an `Obj.t` that holds the OCaml function value or `HxRuntime.hx_null`. */
	NullableFunction;

	/** A type that this model does not classify yet. */
	UnclassifiedCarrier;
}

/** What a value needs when it moves from one carrier to another. */
enum OcamlValueConversionKind {
	/** The two carriers are the same. */
	SameCarrier;

	/** Put a native value into a nullable `Obj.t` carrier with `Obj.repr`. */
	BoxNullable;

	/** Convert an `Int` to `Float`, then put it into a `Null<Float>` carrier. */
	BoxIntAsNullableFloat;

	/** Widen a `Null<Int>` carrier to `Null<Float>`, preserving `hx_null`. */
	WidenNullableIntToNullableFloat;

	/** Read the native value of a nullable primitive. `hx_null` gives the type's default value, as on static targets. */
	UnboxNullablePrimitive(kind:OcamlPrimitiveCarrier);

	/** Read a `Null<Int>` as `Float`: `hx_null` gives `0` (as on static targets), then `float_of_int`. */
	UnboxNullableIntAsFloat;

	/** Read the value that an `Obj.t` carrier holds, with `Obj.obj`. */
	UnboxObj;

	/**
		Give a `Null<Bool>` value the tagged Boolean form of `Dynamic`. `hx_null`
		stays `hx_null`. Without the tag, `true` is the same immediate as the
		integer `1`, and a `Dynamic` reader prints or tests it as an `Int`.
	**/
	TagNullableBool;

	/**
		Read a `Null<Bool>` out of `Dynamic`. A Dynamic Boolean carries the tag from
		`TagNullableBool` or `HxRuntime.box_bool`; `Null<Bool>` stores a plain `bool`.
		`hx_null` stays `hx_null`.
	**/
	UntagNullableBool;

	/**
		Put a concrete value into `Dynamic` with `Obj.repr`. Not returned by `between`:
		casts and assignments keep their own Dynamic boxing until the call and local
		planners ask the table (later steps of `haxe_ocaml-9cqxj.2`), see `boxIntoDynamic`.
	**/
	BoxIntoDynamic;

	/** Put an exact `Bool` into `Dynamic` with the distinguishable `HxRuntime.box_bool` tag. Not returned by `between`. */
	BoxBoolIntoDynamic;

	/**
		Read a Haxe enum value out of `Dynamic`. A Dynamic enum is boxed with its enum
		name (`HxEnum.box_if_needed`), so it needs `HxEnum.unbox_or_obj`, not `Obj.obj`.
	**/
	UnboxDynamicEnum(semanticTypeId:String);
}

/**
	Decides the conversion for a value that moves from one Haxe type to another.

	Why: the bug `haxe_ocaml-9cqxj` showed that `reflaxe.ocaml` decided conversions
	separately at each kind of boundary, with different tables. A pair that one
	table did not list compiled to the value unchanged. For example, the cast in
	`(Green : Null<Color>)` kept the native variant where `Obj.t` was required,
	and the OCaml build failed.

	What: `carrierOf` classifies a type, and `decide` returns the conversion for
	one pair of types from one table. The unchecked-cast lowering and the
	nullable branches of the assignment conversion use this table.

	Limits: `decide` returns `null` for a pair that it does not list. The callers
	then keep their previous behavior. Later steps of `haxe_ocaml-9cqxj` add the
	remaining boundaries and pairs, and then make an unlisted pair with different
	carriers a compile error.
**/
class OcamlValueConversion {
	#if (macro || reflaxe_host)
	/** Returns the carrier of a value of `type`. */
	public static function carrierOf(type:Type):OcamlValueCarrier {
		final followed = OcamlStaticStringPlanner.followValueAbstracts(type);
		switch (followed) {
			case TAbstract(abstractRef, [inner]) if (isCoreNull(abstractRef.get())):
				final strippedInner = OcamlDynamicCarrierModel.unwrapNullType(inner);
				final innerValue = OcamlStaticStringPlanner.followValueAbstracts(strippedInner);
				final primitive = primitiveOf(innerValue);
				if (primitive != null)
					return NullablePrimitive(primitive);
				final followedInner = TypeTools.follow(innerValue);
				final enumId = enumIdOf(followedInner);
				if (enumId != null)
					return NullableEnum(enumId);
				if (followedInner.match(TFun(_, _)))
					return NullableFunction;
				// `OcamlCompiler.ocamlTypeExprFromHaxeType` represents `Null<A>` for non-core
				// abstracts (such as `Null<MyStr>` or `Null<Map<K,V>>`) as `Obj.t`, rather than
				// the underlying reference type. Only `Null<haxe.CallStack>` keeps its array carrier.
				switch (OcamlDynamicCarrierModel.followNoAbstracts(strippedInner)) {
					case TAbstract(innerAbstractRef, _):
						final innerAbstract = innerAbstractRef.get();
						if ((innerAbstract.pack ?? []).join(".") == "haxe" && innerAbstract.name == "CallStack")
							return ObjectReference;
						if (OcamlDynamicCarrierModel.usesDynamicCarrier(followed)
							|| OcamlDynamicCarrierModel.usesDynamicCarrier(innerValue))
							return DynamicObj;
						return switch (innerValue) {
							case TInst(classRef, _) if (!classRef.get().kind.match(KTypeParameter(_))):
								NullableObjectReference;
							case abstractType = TAbstract(_, _) if (OcamlArrayCastCarrier.isArrayBackedAbstract(abstractType)):
								NullableObjectReference;
							case _:
								UnclassifiedCarrier;
						};
					case _:
				}
			case _:
				final primitive = primitiveOf(followed);
				if (primitive != null)
					return NativePrimitive(primitive);
				final enumId = enumIdOf(followed);
				if (enumId != null)
					return NativeEnum(enumId);
		}
		// An unresolved type variable has no known runtime carrier: `cast(__ocaml__(...))` returns
		// whatever native value the injection produces. Leave it unconverted. The equality plan
		// still treats such an operand as Dynamic for runtime comparison.
		final unwrapped = OcamlDynamicCarrierModel.followNoAbstracts(OcamlDynamicCarrierModel.unwrapNullType(followed));
		switch (unwrapped) {
			case TMono(_):
				return UnclassifiedCarrier;
			case _:
		}
		// Classify the followed type, so a typedef of `Null<Dynamic>` is Dynamic too.
		if (OcamlDynamicCarrierModel.usesDynamicCarrier(followed))
			return DynamicObj;
		return switch (unwrapped) {
			case TInst(classRef, _) if (classRef.get().kind.match(KTypeParameter(_))):
				TypeParameterValue;
			case TInst(_, _):
				ObjectReference;
			case TFun(_, _):
				FunctionValue;
			case abstractType = TAbstract(_, _) if (OcamlArrayCastCarrier.isArrayBackedAbstract(abstractType)):
				ObjectReference;
			case _:
				UnclassifiedCarrier;
		}
	}

	/**
		Returns the conversion for a read of a field whose declared type is a type
		parameter, at the concrete type `actual`, such as `Holder<Int>.value`.
		Returns `null` when the declared type is not a type parameter.
	**/
	public static function decideGenericRead(declared:Type, actual:Type):Null<OcamlValueConversionKind> {
		return carrierOf(declared) == TypeParameterValue ? between(TypeParameterValue, carrierOf(actual)) : null;
	}

	/** Returns the conversion from a value of type `from` to type `to`, or `null` for a pair that the table does not list. */
	public static function decide(from:Type, to:Type):Null<OcamlValueConversionKind> {
		return between(carrierOf(from), carrierOf(to));
	}
	#end

	/** The conversion table over carriers. */
	public static function between(from:OcamlValueCarrier, to:OcamlValueCarrier):Null<OcamlValueConversionKind> {
		return switch [from, to] {
			case [NativePrimitive(source), NativePrimitive(target)] if (source == target):
				SameCarrier;
			case [NullablePrimitive(source), NullablePrimitive(target)] if (source == target):
				SameCarrier;
			case [NativeEnum(source), NativeEnum(target)] if (source == target):
				SameCarrier;
			case [NullableEnum(source), NullableEnum(target)] if (source == target):
				SameCarrier;
			case [DynamicObj, DynamicObj] | [ObjectReference, ObjectReference] | [NullableObjectReference, NullableObjectReference] |
				[TypeParameterValue, TypeParameterValue] | [FunctionValue, FunctionValue] | [NullableFunction, NullableFunction]:
				SameCarrier;
			case [FunctionValue, NullableFunction]:
				BoxNullable;
			case [NullableFunction, FunctionValue] | [DynamicObj, FunctionValue]:
				UnboxObj;
			case [DynamicObj, NullableFunction] | [NullableFunction, DynamicObj]:
				SameCarrier;
			case [ObjectReference, NullableObjectReference]:
				BoxNullable;
			case [NullableObjectReference, ObjectReference]:
				UnboxObj;
			case [NativePrimitive(source), NullablePrimitive(target)] if (source == target):
				BoxNullable;
			case [NativePrimitive(IntCarrier), NullablePrimitive(FloatCarrier)]:
				BoxIntAsNullableFloat;
			case [NullablePrimitive(IntCarrier), NullablePrimitive(FloatCarrier)]:
				WidenNullableIntToNullableFloat;
			case [NullablePrimitive(source), NativePrimitive(target)] if (source == target):
				UnboxNullablePrimitive(target);
			case [NullablePrimitive(IntCarrier), NativePrimitive(FloatCarrier)]:
				// Decision of 2026-11-17 (haxe_ocaml-9cqxj): null gives the default value.
				UnboxNullableIntAsFloat;
			case [NativeEnum(source), NullableEnum(target)] if (source == target && usesHaxeEnumRuntime(target)):
				BoxNullable;
			case [NullableEnum(source), NativeEnum(target)] if (source == target):
				UnboxObj;
			case [DynamicObj, NativeEnum(target)] | [DynamicObj, NullableEnum(target)] if (usesHaxeEnumRuntime(target)):
				UnboxDynamicEnum(target);
			case [DynamicObj, NativeEnum(_)] | [DynamicObj, NullableEnum(_)] | [DynamicObj, ObjectReference]:
				UnboxObj;
			case [DynamicObj, NativePrimitive(primitive)]:
				// A Dynamic value may be null. Null gives the default value, as on static
				// targets (decision of 2026-11-17 in haxe_ocaml-9cqxj); Bool accepts the tag.
				UnboxNullablePrimitive(primitive);
			case [NullablePrimitive(BoolCarrier), DynamicObj]:
				TagNullableBool;
			case [DynamicObj, NullablePrimitive(BoolCarrier)]:
				UntagNullableBool;
			case [DynamicObj, TypeParameterValue]:
				// Generic code such as `get_value():T return cast stored;` relies on this
				// `Obj.obj`: it gives the method the polymorphic OCaml result type `'a`, so a
				// caller at a concrete type uses the result without a conversion.
				UnboxObj;
			case [TypeParameterValue, NativePrimitive(primitive)]:
				UnboxNullablePrimitive(primitive);
			case [TypeParameterValue, NullablePrimitive(BoolCarrier)]:
				// Generic code may store the Boolean tagged; Null<Bool> holds it plain.
				UntagNullableBool;
			case [TypeParameterValue, NativeEnum(target)] | [TypeParameterValue, NullableEnum(target)] if (usesHaxeEnumRuntime(target)):
				// Generic code stores ordinary Haxe enums wrapped with `HxEnum.box_if_needed`
				// so `Std.string`, `Std.isOfType`, `Type.getEnum`, and `Type.enumConstructor`
				// see the enum inside generic bodies; concrete reads unbox the native variant.
				UnboxDynamicEnum(target);
			case [TypeParameterValue, NativeEnum(_)] | [TypeParameterValue, NullableEnum(_)]:
				UnboxObj;
			case [TypeParameterValue, ObjectReference] | [TypeParameterValue, FunctionValue]:
				UnboxObj;
			case [TypeParameterValue, NullableFunction]:
				SameCarrier;
			case _:
				null;
		}
	}

	/**
		The conversion that puts a concrete value into `Dynamic`, as the call and local
		plans box it today: an exact `Bool` gets the runtime Boolean tag, other native
		primitives and references use `Obj.repr`, and a `Dynamic` value stays as it is.
		Kept apart from `between` so that existing casts and assignments do not change.
	**/
	public static function boxIntoDynamic(source:OcamlValueCarrier):Null<OcamlValueConversionKind> {
		return switch (source) {
			case NativePrimitive(BoolCarrier): BoxBoolIntoDynamic;
			case NativePrimitive(_) | ObjectReference | FunctionValue: BoxIntoDynamic;
			case DynamicObj | NullableFunction: SameCarrier;
			case _: null;
		}
	}

	/**
		The carrier that a representation-registry decision selects, so a call or local plan
		can ask this table about a move without a Haxe `Type`. It must agree with `carrierOf`
		for the type the decision describes (checked by ValueConversionTableTest).
	**/
	public static function carrierOfRepresentation(selection:OcamlRepresentationSelection):OcamlValueCarrier {
		final semanticTypeId = selection.semanticTypeId;
		return switch (selection.boxingPolicy) {
			case DirectUnboxed:
				switch (semanticTypeId) {
					case "Int" | "haxe.Int32": NativePrimitive(IntCarrier);
					case "Float": NativePrimitive(FloatCarrier);
					case "Bool": NativePrimitive(BoolCarrier);
					case _: UnclassifiedCarrier;
				}
			case NullablePrimitiveCarrier:
				switch (semanticTypeId) {
					case "Null<Int>": NullablePrimitive(IntCarrier);
					case "Null<Float>": NullablePrimitive(FloatCarrier);
					case "Null<Bool>": NullablePrimitive(BoolCarrier);
					case _: UnclassifiedCarrier;
				}
			case DynamicCarrier:
				DynamicObj;
			case DirectNativeEnumCarrier:
				NativeEnum(semanticTypeId);
			case CallableIdentityView:
				FunctionValue;
			case NullableStringCarrier | NullableNominalRecordCarrier | NullableNominalCallCarrier | DirectNominalValueCarrier:
				ObjectReference;
			case DirectRuntimeContainer:
				if (StringTools.startsWith(semanticTypeId, "anonymous{")) {
					DynamicObj;
				} else if (selection.carrierTypeId == "Obj.t"
					&& StringTools.startsWith(semanticTypeId, "Null<")
					&& StringTools.endsWith(semanticTypeId, ">")) {
					final inner = semanticTypeId.substring(5, semanticTypeId.length - 1);
					inner.indexOf("->") >= 0 ? NullableFunction : NullableEnum(inner);
				} else {
					ObjectReference;
				}
			case _:
				UnclassifiedCarrier;
		}
	}

	#if (macro || reflaxe_host)
	static function primitiveOf(type:Type):Null<OcamlPrimitiveCarrier> {
		return switch (OcamlDynamicCarrierModel.followNoAbstracts(type)) {
			case TAbstract(abstractRef, _):
				final abstractType = abstractRef.get();
				switch [(abstractType.pack ?? []).join("."), abstractType.name] {
					case ["", "Int"] | ["haxe", "Int32"]:
						IntCarrier;
					case ["", "Float"]:
						FloatCarrier;
					case ["", "Bool"]:
						BoolCarrier;
					case _:
						null;
				}
			case _:
				null;
		}
	}

	static function enumIdOf(type:Type):Null<String> {
		return switch (type) {
			case TEnum(enumRef, _):
				final enumType = enumRef.get();
				(enumType.pack ?? []).concat([enumType.name]).join(".");
			case _:
				null;
		}
	}
	#end

	/**
		Returns whether values of `carrier` use a different runtime representation
		inside a `TypeParameterValue` slot (`Obj.t`) than in concrete code.

		Why: generic functions (`Array<T>` helpers, `Map<K, T>` helpers, `Lambda.*`,
		and generic callbacks) transport `T` as `TypeParameterValue`, where `Bool`
		uses `HxRuntime.box_bool`, `Null<Bool>` uses the tagged Boolean form, and
		ordinary non-`ocaml.*` Haxe enums and `Null<Enum>` use `HxEnum.box_if_needed`.
		All other concrete carriers (`Int`, `Float`, `String`, classes, arrays,
		functions, `Dynamic`, and native `ocaml.*` interop enums) already share the
		same runtime bit representation across concrete and generic code.

		What: `Array<T>` and `Map<K, T>` store elements/values whose carrier returns
		`true` here in their `TypeParameterValue` boxed form so concrete and generic
		views of the same mutable container always agree without copying.
	**/
	public static function requiresTypeParameterBox(carrier:OcamlValueCarrier):Bool {
		return switch (carrier) {
			case NativePrimitive(BoolCarrier) | NullablePrimitive(BoolCarrier):
				true;
			case NativeEnum(id) | NullableEnum(id):
				usesHaxeEnumRuntime(id);
			case _:
				false;
		};
	}

	/** Native interop enums in the `ocaml` package do not use the Haxe enum runtime contract. */
	static function usesHaxeEnumRuntime(semanticTypeId:String):Bool {
		return !StringTools.startsWith(semanticTypeId, "ocaml.");
	}

	#if (macro || reflaxe_host)
	static function isCoreNull(abstractType:AbstractType):Bool {
		return (abstractType.pack ?? []).length == 0 && abstractType.name == "Null";
	}
	#end
}
#end
