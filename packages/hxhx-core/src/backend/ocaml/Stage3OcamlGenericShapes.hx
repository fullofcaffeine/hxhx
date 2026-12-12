package backend.ocaml;

import reflaxe.ocaml.lowered.OcamlGenericCallConversion.OcamlGenericValueConversion;
import reflaxe.ocaml.lowered.OcamlGenericCallConversion.OcamlGenericValueShape;
import reflaxe.ocaml.lowered.OcamlGenericCallConversion.crossing as sharedCrossing;
import reflaxe.ocaml.lowered.OcamlGenericCallConversion.shapeId as sharedShapeId;

/** Category of a heap-allocated reference carrier admitted across Stage3 generic boundaries. */
enum Stage3BoxedReferenceKind {
	EnumRef;
	ClassRef;
	InterfaceRef;
	RecordRef;
	OpaqueCoreRef;
}

/** One parameter entry in a Stage3 generic function shape. */
typedef Stage3GenericParamShape = {
	final shape:Stage3GenericShape;
	final isOptional:Bool;
}

/**
	Closed storage shapes admitted at a Stage3 OCaml generic method boundary.

	Why
	- Stage3 erases each method-owned type parameter `T` (and `Null<T>`) to
	  `Obj.t`, where booleans must be tagged via `HxRuntime.box_bool` so `true`
	  and `false` never collide with `1` and `0` in `Std.string` or
	  `HxRuntime.dynamic_equals`.
	- Real Haxe stdlib generic methods (such as `Lambda.has`, `Lambda.iter`,
	  `Lambda.count`, `Lambda.find`, and `haxe.macro.Printer.opt`) cross this
	  boundary with enums, anonymous records, generated classes, `Iterable<T>` /
	  `Iterator<T>`, `Array<T>`, `Null<Float>`, `Null<T>`, `null` literals,
	  opaque core references (`haxe.macro.Expr.Position`, `Class<T>`, `Enum<T>`,
	  runtime classes), and optional parameters.
	- Unboxed `Array<Bool>` and `Array<Null<Bool>>` store raw OCaml booleans
	  rather than boxed `Obj.t` booleans, so they cannot cross `Array<T>`
	  directly without corrupting storage; they must fail closed.
	- Scalars, `Bool`, `Null<Bool>`, `Dynamic`, `Float`, `String`, `Null<Int>`,
	  and `Void` stay delegated to `reflaxe.ocaml.lowered.OcamlGenericCallConversion`
	  as the single source of truth.
**/
enum Stage3GenericShape {
	/** Scalar, primitive, `Dynamic`, or `Void` shape owned by `OcamlGenericCallConversion`. */
	Scalar(shape:OcamlGenericValueShape);

	/** `Null<Float>` carried as `Obj.t` (`HxRuntime.hx_null` or boxed OCaml `float`). */
	NullableFloat;

	/** Typed `null` literal (`HxRuntime.hx_null` as `Obj.t`). */
	NullLiteral;

	/** Method-owned type parameter `T` (`nullable = false`) or `Null<T>` (`nullable = true`), stored as `Obj.t`. */
	Erased(parameterId:String, nullable:Bool);

	/**
		Verified Stage3 enum, generated class/interface, closed non-iterable
		anonymous record, or opaque core/runtime reference.
		Parameterized generated classes retain their argument shapes so
		container-slot soundness checks (`slotMatchesErased`) apply uniformly.
	**/
	BoxedReference(kind:Stage3BoxedReferenceKind, id:String, typeArgs:Array<Stage3GenericShape>, nullable:Bool);

	/** Native `HxMap` family (`Map`, `StringMap`, `IntMap`, `ObjectMap`), tracked explicitly so iterable crossings fail closed. */
	MapValue(canonicalName:String, display:String, nullable:Bool);

	/** `Array<E>` or `Null<Array<E>>` (`HxBootArray.t`). */
	ArrayValue(element:Stage3GenericShape, nullable:Bool);

	/** Structural `{ function iterator():Iterator<E>; }` (`Iterable<E>`). */
	IterableValue(element:Stage3GenericShape, nullable:Bool);

	/** Structural `{ function hasNext():Bool; function next():E; }` (`Iterator<E>`). */
	IteratorValue(element:Stage3GenericShape, nullable:Bool);

	/** Callable arrow signature `(p0, ..., pn) -> r` (or nullable/optional callable). */
	FunctionValue(parameters:Array<Stage3GenericParamShape>, result:Stage3GenericShape, nullable:Bool);
}

/**
	Directional storage conversions selected from proven `Stage3GenericShape`
	pairs before syntax emission.
**/
enum Stage3GenericConversion {
	/** Conversion selected by `reflaxe.ocaml.lowered.OcamlGenericCallConversion`. */
	Shared(conversion:OcamlGenericValueConversion);

	/**
		OCaml type-view cast (`Obj.magic`) between two shapes already proved to
		have identical runtime bit representation (for example `Array<Int>` and
		`Array<Erased(A)>`, or subclass to superclass `HxAnon`).
	**/
	CastSameRepresentation;

	/** Promote concrete OCaml `int` to `float` (`float_of_int`). */
	PromoteIntToFloat;

	/** Promote concrete OCaml `int` to `float` and box into `Null<Float>` (`Obj.t`). */
	PromoteAndBoxFloat;

	/** Unwrap `Null<Int>` (`Obj.t`) to concrete OCaml `int` (`HxRuntime.nullable_int_unwrap`). */
	UnwrapNullableInt;

	/** Unwrap `Null<Float>` (`Obj.t`) to concrete OCaml `float` (`HxRuntime.nullable_float_unwrap`). */
	UnwrapNullableFloat;

	/** Convert `Null<Int>` carrier to `Null<Float>` carrier preserving `hx_null`. */
	NullableIntToNullableFloat;

	/** Unbox an immediate `int` carried in an erased `Obj.t` slot and promote it to unboxed `float`. */
	UnboxIntToFloat;

	/** Unwrap a `Null<Int>` (`Obj.t`) carrier and promote it to unboxed `float`, raising Null Access on `null`. */
	UnwrapNullableIntToFloat;

	/**
		Promote an `Obj.t` element to a boxed `float` when it holds an immediate `int`,
		while leaving already-boxed `float` values and `HxRuntime.hx_null` untouched.
		Used when an opaque class/interface/record iterable or iterator crosses into
		`Iterable<T>` / `Iterator<T>` instantiated at `Float` or `Null<Float>`.
	**/
	PromoteIntObjIfImmediate;

	/**
		Convert an `Obj.t` element into an unboxed `float` by promoting immediate `int`
		values and unwrapping boxed `float` values (raising Null Access on `null`).
		Used when an opaque class/interface/record iterable or iterator crosses into
		a non-erased `Iterable<Float>` / `Iterator<Float>` parameter.
	**/
	UnboxOrPromoteFloatObj;

	/** Discard a non-`Void` expression result into OCaml `unit` (`ignore`). */
	DiscardToVoid;

	/**
		Wrap a live `HxBootArray.t` as an `HxAnon` structural `Iterable<T>`
		whose `"iterator"` closure creates a fresh cursor on every call, reads
		live `HxBootArray.length` / `HxBootArray.get`, preserves `hx_null`, and
		applies `elementConversion` on each element yielded by `next()`.
	**/
	WrapArrayIterable(elementConversion:Stage3GenericConversion);

	/**
		Wrap a generated class instance or structural anonymous iterable in an
		`HxAnon` forwarding adapter when elements need conversion (such as
		`Bool` or `Null<Bool>` boxing), preserving `hx_null` and multi-iteration.
	**/
	WrapForwardingIterable(elementConversion:Stage3GenericConversion);

	/**
		Wrap a generated class instance or structural anonymous iterator cursor
		in an `HxAnon` forwarding adapter when elements need conversion.
	**/
	WrapForwardingIterator(elementConversion:Stage3GenericConversion);

	/**
		Adapt a closure across erased/concrete argument and result carriers.
		When `preserveNull` is true (optional or nullable callback parameter), a
		runtime `hx_null` stays `hx_null` instead of producing a non-null wrapper.
	**/
	AdaptFunction(arguments:Array<Stage3GenericConversion>, result:Stage3GenericConversion, preserveNull:Bool);
}

/** Result of computing a crossing between two `Stage3GenericShape` values. */
enum Stage3GenericCrossingResult {
	Ok(conversion:Stage3GenericConversion);
	Rejected(reason:String);
}

/** Classification of how a non-erased operand should be boxed for `HxRuntime.dynamic_equals`. */
enum Stage3EqualityBoolKind {
	NotBool;
	UnboxedBool;
	NullableBool;
}

/** Substitution entry retained while checking a generic method instantiation. */
typedef Stage3GenericSubstitution = {
	final shape:Stage3GenericShape;
	final fromNullable:Bool;
}

/**
	Shape classification, instantiation checking, and conversion selection for
	Stage3 OCaml generic methods.
**/
class Stage3OcamlGenericShapes {
	static function isOpaqueRuntimeClass(canonical:String):Bool {
		return switch canonical {
			case "Date" | "EReg" | "StringBuf" | "haxe.io.Bytes": true;
			case _: false;
		};
	}

	static function isMapClass(canonical:String):Bool {
		return switch canonical {
			case "haxe.ds.Map" | "haxe.ds.StringMap" | "haxe.ds.IntMap" | "haxe.ds.ObjectMap": true;
			case _: false;
		};
	}

	/**
		True when `input` crosses the method's erased type-parameter ABI.

		Values that cross the boundary directly (`T`, `Null<T>`), through a
		callback signature (`T -> R`, `A -> T`), or through a structural
		`Iterable<T>` / `Iterator<T>` require erased storage coordination.
		Container-only signatures such as `count<T>(values:Array<T>):Int` do not
		cross erased element boundaries and keep their existing container owner.
	**/
	public static function needsErasedBoundary(input:TyType, owned:Array<String>):Bool {
		return needsErasedBoundaryLoop(input, owned, []);
	}

	static function needsErasedBoundaryLoop(input:TyType, owned:Array<String>, aliases:Array<TyAliasDefinition>):Bool {
		if (input == null)
			return false;
		final alias = input.getAliasDefinition();
		if (alias != null) {
			if (aliases.contains(alias))
				return false;
			aliases = aliases.concat([alias]);
		}
		final type = TyAliasExpansion.reveal(input);
		if (type.isTypeParameter())
			return owned.contains(type.getTypeParameterIdentity().getCanonicalKey());
		if (type.isNullable())
			return needsErasedBoundaryLoop(type.unwrapNull(), owned, aliases);
		if (type.isFunction())
			return needsErasedBoundaryLoop(type.getFunctionReturn(), owned, aliases)
				|| Lambda.exists(type.getFunctionParameters(), parameter -> needsErasedBoundaryLoop(parameter.type, owned, aliases));
		if (type.isAnonymous()) {
			final iterableElement = matchStructuralIterable(type);
			if (iterableElement != null)
				return needsErasedBoundaryLoop(iterableElement, owned, aliases);
			final iteratorElement = matchStructuralIterator(type);
			if (iteratorElement != null)
				return needsErasedBoundaryLoop(iteratorElement, owned, aliases);
		}
		return false;
	}

	/**
		Returns the element type `E` when `type` reveals to the exact structural
		`Iterator<E>` shape `{ hasNext: () -> Bool, next: () -> E }`, else null.
	**/
	public static function matchStructuralIterator(type:TyType):Null<TyType> {
		final revealed = TyAliasExpansion.reveal(type);
		if (!revealed.isAnonymous())
			return null;
		final fields = revealed.getAnonymousFields();
		if (fields.length != 2)
			return null;
		var hasNextOk = false;
		var nextElement:Null<TyType> = null;
		for (field in fields) {
			if (field.isOptional || field.visibility != Public || !isZeroArgMethodOrField(field))
				return null;
			final fieldType = TyAliasExpansion.reveal(field.type);
			if (!fieldType.isFunction() || fieldType.getFunctionParameters().length != 0)
				return null;
			final ret = fieldType.getFunctionReturn();
			if (ret == null)
				return null;
			if (field.name == "hasNext") {
				if (TyAliasExpansion.reveal(ret).getSemanticKey() != "primitive:Bool")
					return null;
				hasNextOk = true;
			} else if (field.name == "next") {
				if (TyAliasExpansion.reveal(ret).isVoid())
					return null;
				nextElement = ret;
			} else {
				return null;
			}
		}
		return hasNextOk ? nextElement : null;
	}

	/**
		Returns the element type `E` when `type` reveals to the exact structural
		`Iterable<E>` shape `{ iterator: () -> Iterator<E> }`, else null.
	**/
	public static function matchStructuralIterable(type:TyType):Null<TyType> {
		final revealed = TyAliasExpansion.reveal(type);
		if (!revealed.isAnonymous())
			return null;
		final fields = revealed.getAnonymousFields();
		if (fields.length != 1)
			return null;
		final field = fields[0];
		if (field.name != "iterator" || field.isOptional || field.visibility != Public || !isZeroArgMethodOrField(field))
			return null;
		final fieldType = TyAliasExpansion.reveal(field.type);
		if (!fieldType.isFunction() || fieldType.getFunctionParameters().length != 0)
			return null;
		final ret = fieldType.getFunctionReturn();
		return ret == null ? null : matchStructuralIterator(ret);
	}

	static function isZeroArgMethodOrField(field:TyAnonymousField):Bool {
		return switch field.kind {
			case Method(parameters): parameters.length == 0;
			case Variable(_, get, _): get == "" || get == "default";
		};
	}

	/** Classify one Haxe `TyType` into a proven `Stage3GenericShape`, or null if unsupported. */
	public static function classify(input:TyType, enums:Null<Stage3OcamlEnums>, classes:Null<Stage3OcamlClassStorage>):Null<Stage3GenericShape> {
		return classifyInner(input, enums, classes, false, [], []);
	}

	/**
		Resolve effective declaration parameter and return types by filling any
		unannotated defaulted parameter or omitted return type (`Unknown` in the
		written `TyFunSig`, such as `prefix = ""` in `haxe.macro.Printer.opt`)
		from the typed function's sealed backend environment.
	**/
	public static function effectiveDeclarationTypes(fn:TypedFunction, declaration:TyDeclarationInfo):{args:Array<TyType>, returnType:TyType} {
		final sig = declaration.getSignature();
		final writtenArgs = sig.getArgs();
		final environment = fn == null ? null : fn.getEnvironment();
		final backendParams = environment == null ? [] : environment.getBackendParams();
		final args:Array<TyType> = [];
		for (index in 0...writtenArgs.length) {
			final written = writtenArgs[index];
			args.push(written.hasUnknownComponent() && index < backendParams.length ? backendParams[index].getType() : written);
		}
		final writtenReturn = sig.getReturnType();
		final returnType = writtenReturn.hasUnknownComponent() && environment != null ? environment.getBackendReturnType() : writtenReturn;
		return {args: args, returnType: returnType};
	}

	/**
		Classify a generic method declaration signature, validating optional
		parameters against native sentinel rules (rejecting optional `Bool` /
		`Null<Bool>` fail-closed) and promoting optional `Int`/`Float` parameters
		to their nullable carriers (`NullableInteger` / `NullableFloat`) to match
		`Stage3OcamlNullablePrimitive.isCarrierParameter`.
	**/
	public static function classifyDeclarationSignature(fn:TypedFunction, declaration:TyDeclarationInfo, enums:Null<Stage3OcamlEnums>,
			classes:Null<Stage3OcamlClassStorage>):{
		signature:Null<Stage3GenericShape>,
		error:Null<String>
	} {
		final sig = declaration.getSignature();
		final effective = effectiveDeclarationTypes(fn, declaration);
		final args = effective.args;
		final optionals = sig.getArgOptional();
		final rests = sig.getArgRest();
		final parameters:Array<Stage3GenericParamShape> = [];
		for (index in 0...args.length) {
			if (index < rests.length && rests[index])
				return {
					signature: null,
					error: "stage3 generic method rest parameter is not supported: " + declaration.getIdentity().getCanonicalKey()
				};
			final isOptional = index < optionals.length && optionals[index];
			final paramShape = classify(args[index], enums, classes);
			if (paramShape == null || paramShape.match(Scalar(EffectOnly)))
				return {signature: null,
					error: "stage3 generic method parameter has no supported storage shape: "
					+ declaration.getIdentity().getCanonicalKey()
					+ " ("
					+ args[index].getDisplay() + ")"};
			if (isOptional) {
				final promoted = promoteOptionalParameterShape(paramShape);
				if (promoted == null)
					return {signature: null,
						error: "stage3 generic method optional parameter has no native null slot: "
						+ declaration.getIdentity().getCanonicalKey()
						+ " ("
						+ args[index].getDisplay() + ")"};
				parameters.push({shape: promoted, isOptional: true});
			} else {
				parameters.push({shape: paramShape, isOptional: false});
			}
		}
		final result = classify(effective.returnType, enums, classes);
		if (result == null)
			return {signature: null,
				error: "stage3 generic method return has no supported storage shape: "
				+ declaration.getIdentity().getCanonicalKey()
				+ " ("
				+ effective.returnType.getDisplay()
				+ ")"};
		return {signature: FunctionValue(parameters, result, false), error: null};
	}

	/**
		Classify an applied call signature (`TyCallArgumentBinding.getFunctionType()`)
		using the same optional-parameter carrier promotion as `classifyDeclarationSignature`.

		When a call site was typed before a non-generic defaulted parameter (such
		as `prefix = ""`) or omitted return type settled in the declaration
		signature, `declared` supplies the already-verified concrete shape if it
		contains no erased type parameters. Actual call operands are still checked
		independently at crossing time.
	**/
	public static function classifyAppliedSignature(applied:TyType, enums:Null<Stage3OcamlEnums>, classes:Null<Stage3OcamlClassStorage>,
			?declared:Stage3GenericShape):Null<Stage3GenericShape> {
		final revealed = TyAliasExpansion.reveal(applied);
		if (!revealed.isFunction())
			return null;
		final declaredParts = switch declared {
			case FunctionValue(params, ret, _): {params: params, ret: ret};
			case _: null;
		};
		final appliedParams = revealed.getFunctionParameters();
		final parameters:Array<Stage3GenericParamShape> = [];
		for (index in 0...appliedParams.length) {
			final parameter = appliedParams[index];
			if (parameter.isRest)
				return null;
			var paramShape = classify(parameter.type, enums, classes);
			if (paramShape == null
				&& parameter.type.hasUnknownComponent()
				&& declaredParts != null
				&& index < declaredParts.params.length
				&& !containsErased(declaredParts.params[index].shape)) {
				parameters.push({shape: declaredParts.params[index].shape, isOptional: parameter.isOptional});
				continue;
			}
			if (paramShape == null || paramShape.match(Scalar(EffectOnly)))
				return null;
			if (parameter.isOptional) {
				final promoted = promoteOptionalParameterShape(paramShape);
				if (promoted == null)
					return null;
				parameters.push({shape: promoted, isOptional: true});
			} else {
				parameters.push({shape: paramShape, isOptional: false});
			}
		}
		final appliedReturn = revealed.getFunctionReturn();
		var result = classify(appliedReturn, enums, classes);
		if (result == null && appliedReturn.hasUnknownComponent() && declaredParts != null && !containsErased(declaredParts.ret))
			result = declaredParts.ret;
		return result == null ? null : FunctionValue(parameters, result, false);
	}

	/**
		Validate an optional parameter's native sentinel carrier and promote
		optional `Int`/`Float` to `NullableInteger`/`NullableFloat`, optional
		`FunctionValue` to `nullable = true`, and optional `Erased` to
		`nullable = true`. Rejects `Bool`, `Null<Bool>`, `Void`, and `NullLiteral`.
	**/
	static function promoteOptionalParameterShape(shape:Stage3GenericShape):Null<Stage3GenericShape> {
		return switch shape {
			case Scalar(Boolean) | Scalar(NullableBoolean) | Scalar(EffectOnly) | NullLiteral:
				null;
			case Scalar(Integer):
				Scalar(NullableInteger);
			case Scalar(Floating):
				NullableFloat;
			case Scalar(NullableInteger) | NullableFloat | Scalar(Text(_)) | Scalar(DynamicValue):
				shape;
			case Erased(id, _):
				Erased(id, true);
			case FunctionValue(parameters, result, _):
				FunctionValue(parameters, result, true);
			case BoxedReference(kind, id, typeArgs, _):
				BoxedReference(kind, id, typeArgs, true);
			case ArrayValue(element, _):
				ArrayValue(element, true);
			case IterableValue(element, _):
				IterableValue(element, true);
			case IteratorValue(element, _):
				IteratorValue(element, true);
			case MapValue(canonical, display, _):
				MapValue(canonical, display, true);
			case Scalar(_):
				null;
		};
	}

	static function classifyInner(input:TyType, enums:Null<Stage3OcamlEnums>, classes:Null<Stage3OcamlClassStorage>, inheritedNullable:Bool,
			aliases:Array<TyAliasDefinition>, seenAbstracts:Array<String>):Null<Stage3GenericShape> {
		if (input == null)
			return null;
		var current = input;
		var nullable = inheritedNullable;
		var activeAliases = aliases;
		while (true) {
			final alias = current.getAliasDefinition();
			if (alias != null) {
				if (activeAliases.contains(alias))
					return null;
				activeAliases = activeAliases.concat([alias]);
			}
			current = TyAliasExpansion.reveal(current);
			if (current.isNullable()) {
				nullable = true;
				current = current.unwrapNull();
				continue;
			}
			break;
		}
		if (current.isNullLiteral())
			return NullLiteral;
		if (current.isTypeParameter())
			return Erased(current.getTypeParameterIdentity().getCanonicalKey(), nullable);
		// An unconstrained sealed `Open<T>` method parameter carries `Obj.t` at runtime,
		// matching `DynamicValue`. Unresolved/unknown types still fail closed below.
		if (current.isDynamic() || current.isOpenMethodParameter())
			return Scalar(DynamicValue);
		if (current.isVoid())
			return nullable ? null : Scalar(EffectOnly);
		if (current.isFunction()) {
			final parameters:Array<Stage3GenericParamShape> = [];
			for (parameter in current.getFunctionParameters()) {
				if (parameter.isOptional || parameter.isRest)
					return null;
				final paramShape = classifyInner(parameter.type, enums, classes, false, activeAliases, seenAbstracts);
				if (paramShape == null || paramShape.match(Scalar(EffectOnly)))
					return null;
				parameters.push({shape: paramShape, isOptional: false});
			}
			final result = classifyInner(current.getFunctionReturn(), enums, classes, false, activeAliases, seenAbstracts);
			return result == null ? null : FunctionValue(parameters, result, nullable);
		}
		switch current.getSemanticKey() {
			case "primitive:Int":
				return Scalar(nullable ? NullableInteger : Integer);
			case "primitive:Float":
				return nullable ? NullableFloat : Scalar(Floating);
			case "primitive:Bool":
				return Scalar(nullable ? NullableBoolean : Boolean);
			case "primitive:String":
				return Scalar(Text(nullable));
			case _:
		}
		if (current.isAnonymous()) {
			final iterableElem = matchStructuralIterable(current);
			if (iterableElem != null) {
				final elemShape = classifyInner(iterableElem, enums, classes, false, activeAliases, seenAbstracts);
				return elemShape == null || elemShape.match(Scalar(EffectOnly)) ? null : IterableValue(elemShape, nullable);
			}
			final iteratorElem = matchStructuralIterator(current);
			if (iteratorElem != null) {
				final elemShape = classifyInner(iteratorElem, enums, classes, false, activeAliases, seenAbstracts);
				return elemShape == null || elemShape.match(Scalar(EffectOnly)) ? null : IteratorValue(elemShape, nullable);
			}
			if (current.hasUnknownComponent())
				return null;
			return BoxedReference(RecordRef, current.getSemanticKey(), [], nullable);
		}
		if (current.getClassValueScheme() != null)
			return BoxedReference(OpaqueCoreRef, "ClassValue:" + current.getClassValueScheme().getSemanticKey(), [], nullable);
		final identity = current.getNominalIdentity();
		if (identity == null)
			return null;
		final canonical = identity.getCanonicalName();
		final typeArgs = current.getTypeArguments();
		if (canonical == "Array" && typeArgs.length == 1) {
			final elemShape = classifyInner(typeArgs[0], enums, classes, false, activeAliases, seenAbstracts);
			return elemShape == null || elemShape.match(Scalar(EffectOnly)) ? null : ArrayValue(elemShape, nullable);
		}
		if (Stage3OcamlReferenceCarrier.isOpaqueCoreReference(current))
			return BoxedReference(OpaqueCoreRef, canonical, [], nullable);
		if ((canonical == "Class" || canonical == "Enum") && typeArgs.length == 1 && !current.hasUnknownComponent()) {
			final argShape = classifyInner(typeArgs[0], enums, classes, false, activeAliases, seenAbstracts);
			if (argShape != null && !argShape.match(Scalar(EffectOnly)))
				return BoxedReference(OpaqueCoreRef, canonical, [argShape], nullable);
			return current.hasTypeParameter() ? null : BoxedReference(OpaqueCoreRef, canonical + ":" + current.getSemanticKey(), [], nullable);
		}
		if (typeArgs.length == 0 && isOpaqueRuntimeClass(canonical))
			return BoxedReference(OpaqueCoreRef, canonical, [], nullable);
		if (typeArgs.length == 0) {
			if (canonical == "UInt")
				return Scalar(nullable ? NullableInteger : Integer);
			if (canonical == "Single")
				return nullable ? NullableFloat : Scalar(Floating);
			if (canonical == "Any" || canonical == "Std.Any")
				return Scalar(DynamicValue);
		}
		if (isMapClass(canonical))
			return MapValue(canonical, current.getCanonicalDisplay(), nullable);
		if (enums != null && enums.runtimeName(current) != null)
			return BoxedReference(EnumRef, canonical, [], nullable);
		if (classes != null) {
			final nominalKind = classes.nominalKind(canonical);
			if (nominalKind != null) {
				switch nominalKind {
					case AbstractValue(underlying):
						if (typeArgs.length != 0 || underlying == null || underlying.isUnknown() || underlying.isUnresolved()
							|| underlying.hasTypeParameter() || seenAbstracts.contains(canonical))
							return null;
						return classifyInner(underlying, enums, classes, nullable, activeAliases, seenAbstracts.concat([canonical]));
					case _:
				}
			}
			if (classes.hasGeneratedNominal(canonical)) {
				final argShapes:Array<Stage3GenericShape> = [];
				for (arg in typeArgs) {
					final argShape = classifyInner(arg, enums, classes, false, activeAliases, seenAbstracts);
					if (argShape == null || argShape.match(Scalar(EffectOnly)))
						return null;
					argShapes.push(argShape);
				}
				final refKind = classes.hasGeneratedClass(canonical) ? ClassRef : InterfaceRef;
				return BoxedReference(refKind, canonical, argShapes, nullable);
			}
		}
		return null;
	}

	/**
		Classify whether a non-erased equality operand is an unboxed `Bool` or
		`Null<Bool>` (including non-generic abstracts backed by `Bool`) so
		`HxRuntime.dynamic_equals` always receives a boxed boolean.
	**/
	public static function classifyEqualityBool(input:TyType, classes:Null<Stage3OcamlClassStorage>):Stage3EqualityBoolKind {
		if (input == null)
			return NotBool;
		var current = input;
		var nullable = false;
		final seenAbstracts:Array<String> = [];
		while (true) {
			current = TyAliasExpansion.reveal(current);
			if (current.isNullable()) {
				nullable = true;
				current = current.unwrapNull();
				continue;
			}
			final identity = current.getNominalIdentity();
			if (identity != null && current.getTypeArguments().length == 0 && classes != null) {
				final canonical = identity.getCanonicalName();
				if (!Stage3OcamlReferenceCarrier.isOpaqueCoreReference(current) && !seenAbstracts.contains(canonical)) {
					final kind = classes.nominalKind(canonical);
					if (kind != null) {
						switch kind {
							case AbstractValue(underlying)
								if (underlying != null && !underlying.isUnknown() && !underlying.isUnresolved() && !underlying.hasTypeParameter()):
								seenAbstracts.push(canonical);
								current = underlying;
								continue;
							case _:
						}
					}
				}
			}
			break;
		}
		if (current.getSemanticKey() == "primitive:Bool")
			return nullable ? NullableBool : UnboxedBool;
		return NotBool;
	}

	/**
		Check a declared generic signature against one applied instantiation and
		record each owned type parameter's bound shape.

		Supports `Erased(id, true)` (`Null<A>`): matching `Null<X>` against
		`Erased(id, true)` binds `id := X` (or `Null<X>` when `X` itself is
		already nullable) and reconciles consistently with later `Erased(id, false)`
		occurrences.
	**/
	public static function matchInstantiation(declared:Stage3GenericShape, instantiated:Stage3GenericShape, ownedParameterIds:Array<String>,
			substitutions:Map<String, Stage3GenericSubstitution>):Bool {
		return switch [declared, instantiated] {
			case [Erased(parameter, false), _]:
				if (ownedParameterIds.indexOf(parameter) < 0 || instantiated.match(Scalar(EffectOnly))) {
					false;
				} else {
					final previous = substitutions.get(parameter);
					if (previous == null) {
						substitutions.set(parameter, {shape: instantiated, fromNullable: false});
						true;
					} else if (!previous.fromNullable) {
						shapeId(previous.shape) == shapeId(instantiated);
					} else if (shapeId(instantiated) == shapeId(previous.shape)
						|| shapeId(makeNullable(instantiated)) == shapeId(previous.shape)) {
						substitutions.set(parameter, {shape: instantiated, fromNullable: false});
						true;
					} else {
						false;
					}
				}
			case [Erased(parameter, true), _]:
				if (ownedParameterIds.indexOf(parameter) < 0 || instantiated.match(Scalar(EffectOnly))) {
					false;
				} else {
					final previous = substitutions.get(parameter);
					if (previous == null) {
						substitutions.set(parameter, {shape: instantiated, fromNullable: true});
						true;
					} else if (!previous.fromNullable) {
						shapeId(instantiated) == shapeId(makeNullable(previous.shape))
						|| shapeId(instantiated) == shapeId(previous.shape);
					} else {
						shapeId(makeNullable(instantiated)) == shapeId(makeNullable(previous.shape));
					}
				}
			case [
				FunctionValue(declaredParams, declaredResult, declaredNullable),
				FunctionValue(actualParams, actualResult, actualNullable)
			]:
				if (declaredParams.length != actualParams.length || declaredNullable != actualNullable) {
					false;
				} else {
					var matched = true;
					for (index in 0...declaredParams.length) {
						if (declaredParams[index].isOptional != actualParams[index].isOptional
							|| !matchInstantiation(declaredParams[index].shape, actualParams[index].shape, ownedParameterIds, substitutions)) {
							matched = false;
							break;
						}
					}
					matched && matchInstantiation(declaredResult, actualResult, ownedParameterIds, substitutions)
					;
				}
			case [ArrayValue(dElem, dNull), ArrayValue(aElem, aNull)]: dNull == aNull && matchInstantiation(dElem, aElem, ownedParameterIds, substitutions);
			case [IterableValue(dElem, dNull), IterableValue(aElem, aNull)]: dNull == aNull && matchInstantiation(dElem, aElem, ownedParameterIds,
					substitutions);
			case [IteratorValue(dElem, dNull), IteratorValue(aElem, aNull)]: dNull == aNull && matchInstantiation(dElem, aElem, ownedParameterIds,
					substitutions);
			case [
				BoxedReference(dKind, dId, dArgs, dNull),
				BoxedReference(aKind, aId, aArgs, aNull)
			]:
				if (dKind != aKind || dId != aId || dNull != aNull || dArgs.length != aArgs.length) {
					false;
				} else {
					var matched = true;
					for (index in 0...dArgs.length) {
						if (!matchInstantiation(dArgs[index], aArgs[index], ownedParameterIds, substitutions)) {
							matched = false;
							break;
						}
					}
					matched;
				}
			case _:
				shapeId(declared) == shapeId(instantiated);
		};
	}

	/** Substitute bound type-parameter shapes into `shape`, returning null if any owned parameter remains unbound. */
	public static function substituteShape(shape:Stage3GenericShape, substitutions:Map<String, Stage3GenericSubstitution>):Null<Stage3GenericShape> {
		return switch shape {
			case Erased(id, nullable):
				final bound = substitutions.get(id);
				if (bound == null) null else nullable ? makeNullable(bound.shape) : bound.shape;
			case ArrayValue(elem, nullable):
				final next = substituteShape(elem, substitutions);
				next == null ? null : ArrayValue(next, nullable);
			case IterableValue(elem, nullable):
				final next = substituteShape(elem, substitutions);
				next == null ? null : IterableValue(next, nullable);
			case IteratorValue(elem, nullable):
				final next = substituteShape(elem, substitutions);
				next == null ? null : IteratorValue(next, nullable);
			case BoxedReference(kind, id, args, nullable):
				final nextArgs:Array<Stage3GenericShape> = [];
				for (arg in args) {
					final next = substituteShape(arg, substitutions);
					if (next == null)
						return null;
					nextArgs.push(next);
				}
				BoxedReference(kind, id, nextArgs, nullable);
			case FunctionValue(params, result, nullable):
				final nextParams:Array<Stage3GenericParamShape> = [];
				for (param in params) {
					final next = substituteShape(param.shape, substitutions);
					if (next == null)
						return null;
					nextParams.push({shape: next, isOptional: param.isOptional});
				}
				final nextResult = substituteShape(result, substitutions);
				nextResult == null ? null : FunctionValue(nextParams, nextResult, nullable);
			case Scalar(_) | NullableFloat | NullLiteral | MapValue(_, _, _):
				shape;
		};
	}

	/** Convert a concrete shape to its nullable counterpart, collapsing already-nullable shapes. */
	public static function makeNullable(shape:Stage3GenericShape):Stage3GenericShape {
		return switch shape {
			case Scalar(Integer): Scalar(NullableInteger);
			case Scalar(Floating): NullableFloat;
			case Scalar(Boolean): Scalar(NullableBoolean);
			case Scalar(Text(_)): Scalar(Text(true));
			case Scalar(NullableInteger) | Scalar(NullableBoolean) | Scalar(DynamicValue) | NullableFloat | NullLiteral: shape;
			case Scalar(_): shape;
			case Erased(id, _): Erased(id, true);
			case BoxedReference(kind, id, args, _): BoxedReference(kind, id, args, true);
			case MapValue(canonical, display, _): MapValue(canonical, display, true);
			case ArrayValue(elem, _): ArrayValue(elem, true);
			case IterableValue(elem, _): IterableValue(elem, true);
			case IteratorValue(elem, _): IteratorValue(elem, true);
			case FunctionValue(params, result, _): FunctionValue(params, result, true);
		};
	}

	/**
		True when a concrete element shape `shape` already uses the same per-slot
		representation as an erased `Obj.t` slot inside a mutable container
		(`Array<T>` or `List<T>`).

		`Bool` and `Null<Bool>` MUST return `false`: Stage3 stores unboxed OCaml
		`bool` bits in `Array<Bool>` / `Array<Null<Bool>>`, whereas erased `Obj.t`
		requires `HxRuntime.box_bool`.
	**/
	public static function slotMatchesErased(shape:Stage3GenericShape):Bool {
		return switch shape {
			case Scalar(Boolean) | Scalar(NullableBoolean) | Scalar(EffectOnly) | NullLiteral:
				false;
			case Scalar(Integer | Floating | Text(_) | NullableInteger | DynamicValue):
				true;
			case NullableFloat | Erased(_, _) | BoxedReference(_, _, _, _) | MapValue(_, _, _) | ArrayValue(_, _) | IterableValue(_, _) |
				IteratorValue(_, _) | FunctionValue(_, _, _):
				true;
			case Scalar(_):
				false;
		};
	}

	/** True when two container element shapes have identical runtime storage in every slot. */
	static function containerSlotCompatible(source:Stage3GenericShape, destination:Stage3GenericShape):Bool {
		if (shapeId(source) == shapeId(destination))
			return true;
		return switch [source, destination] {
			case [Erased(_, _), other] | [other, Erased(_, _)]:
				slotMatchesErased(other);
			case [ArrayValue(sElem, _), ArrayValue(dElem, _)]:
				containerSlotCompatible(sElem, dElem);
			case [BoxedReference(sKind, sId, sArgs, _), BoxedReference(dKind, dId, dArgs, _)] if (sKind == dKind && sId == dId && sArgs.length == dArgs.length):
				var ok = true;
				for (index in 0...sArgs.length)
					if (!containerSlotCompatible(sArgs[index], dArgs[index])) {
						ok = false;
						break;
					}
				ok;
			case _:
				false;
		};
	}

	/** True when `shape` contains an `Erased` type parameter anywhere inside it. */
	public static function containsErased(shape:Stage3GenericShape):Bool {
		return switch shape {
			case Erased(_, _): true;
			case ArrayValue(elem, _) | IterableValue(elem, _) | IteratorValue(elem, _): containsErased(elem);
			case BoxedReference(_, _, args, _): Lambda.exists(args, containsErased);
			case FunctionValue(params, result, _): containsErased(result) || Lambda.exists(params, param -> containsErased(param.shape));
			case Scalar(_) | NullableFloat | NullLiteral | MapValue(_, _, _): false;
		};
	}

	/**
		Select the directional conversion from `source` to `destination`.

		- `appliedSource` is optional and provides the instantiated concrete shape
		  carried inside `source` when `source` contains an `Erased` type parameter
		  (for example, a generic method's return slot or a contravariant callback
		  parameter whose erased `Obj.t` holds an immediate `Int` or `Null<Int>`
		  while the callback expects `Float` or `Null<Float>`).
		- `appliedDestination` is optional and provides the instantiated concrete
		  shape of `destination` when `destination` contains an `Erased` type
		  parameter (for example, `T` instantiated at `Float`/`Null<Float>`,
		  `Iterable<T>` instantiated at `Iterable<Bool>`/`Iterable<Float>`, or a
		  callback parameter/return instantiated at `Float`/`Null<Float>`).
	**/
	public static function crossing(source:Stage3GenericShape, destination:Stage3GenericShape, ?appliedSource:Stage3GenericShape,
			?appliedDestination:Stage3GenericShape):Stage3GenericCrossingResult {
		// OCaml represents `Int` as an immediate and boxed `Float` as a heap
		// double block (`Obj.double_tag`). Entering or leaving an erased `Obj.t`
		// slot across an `Int`/`Null<Int>` <-> `Float`/`Null<Float>` boundary must
		// widen or unwrap before `shapeId` equality or `sharedCrossing` short-circuits,
		// or unboxing a float later dereferences the immediate integer and segfaults.
		switch [source, destination] {
			case [Scalar(Integer), Erased(_, _)] if (isFloatLike(appliedDestination)):
				return Ok(PromoteAndBoxFloat);
			case [Scalar(NullableInteger), Erased(_, _)] if (isFloatLike(appliedDestination)):
				return Ok(NullableIntToNullableFloat);
			case [Erased(_, nullable), Scalar(Floating)] if (appliedSource != null && appliedSource.match(Scalar(Integer))):
				return Ok(nullable ? UnwrapNullableIntToFloat : UnboxIntToFloat);
			case [Erased(_, _), Scalar(Floating)] if (appliedSource != null && appliedSource.match(Scalar(NullableInteger))):
				return Ok(UnwrapNullableIntToFloat);
			case [Erased(_, _), NullableFloat] if (appliedSource != null
				&& appliedSource.match(Scalar(Integer) | Scalar(NullableInteger))):
				return Ok(NullableIntToNullableFloat);
			case [Erased(_, _), Scalar(Integer)] if (appliedSource != null && appliedSource.match(Scalar(NullableInteger))):
				return Ok(UnwrapNullableInt);
			case [Erased(_, _), Scalar(Floating)] if (appliedSource != null && appliedSource.match(NullableFloat)):
				return Ok(UnwrapNullableFloat);
			case _:
		}

		if (shapeId(source) == shapeId(destination))
			return Ok(Shared(Identity));

		// Delegate pure scalar / Erased crossings to reflaxe.ocaml's OcamlGenericCallConversion.
		final sharedSource = toSharedShape(source);
		final sharedDest = toSharedShape(destination);
		if (sharedSource != null && sharedDest != null) {
			final direct = sharedCrossing(sharedSource, sharedDest);
			if (direct != null)
				return Ok(Shared(direct));
		}

		// Map iterables entering Iterable<T> / Iterator<T> must fail closed explicitly.
		switch [source, destination] {
			case [MapValue(_, display, _), IterableValue(_, _) | IteratorValue(_, _)]:
				return Rejected("stage3 generic call: Map iterable ("
					+ display
					+ ") cannot cross Iterable<T> directly; pass .iterator() or convert to an Array");
			case _:
		}

		// Typed null literals enter any pointer/Obj.t/nullable/function slot unchanged,
		// and fail closed into required unboxed Int, Float, Bool, or Void.
		if (source == NullLiteral) {
			return switch destination {
				case Scalar(Integer | Floating | Boolean | EffectOnly):
					Rejected("stage3 generic call cannot pass null literal into required unboxed parameter " + shapeId(destination));
				case _:
					Ok(Shared(Identity));
			};
		}

		// Discarding any non-Void callback result into Void.
		if (destination.match(Scalar(EffectOnly))) {
			return source.match(Scalar(EffectOnly)) ? Ok(Shared(Identity)) : Ok(DiscardToVoid);
		}

		// Whole values entering or leaving Erased / DynamicValue.
		switch [source, destination] {
			case [NullableFloat, Erased(_, _) | Scalar(DynamicValue)], [Erased(_, _) | Scalar(DynamicValue), NullableFloat]:
				return Ok(Shared(Identity));
			case [
				BoxedReference(_, _, _, _) | MapValue(_, _, _) | ArrayValue(_, _) | IterableValue(_, _) | IteratorValue(_, _) | FunctionValue(_, _, _),
				Erased(_, _) | Scalar(DynamicValue)
			]:
				return Ok(Shared(BoxValue));
			case [
				Erased(_, _) | Scalar(DynamicValue),
				BoxedReference(_, _, _, _) | MapValue(_, _, _) | ArrayValue(_, _) | IterableValue(_, _) | IteratorValue(_, _) | FunctionValue(_, _, _)
			]:
				return Ok(Shared(UnboxValue));
			case [Erased(_, _), NullLiteral]:
				return Ok(Shared(Identity));
			case _:
		}

		// Concrete / nullable primitive and String crossings.
		switch [source, destination] {
			case [Scalar(Integer), Scalar(Floating)]:
				return Ok(PromoteIntToFloat);
			case [Scalar(NullableInteger), Scalar(Floating)]:
				return Ok(UnwrapNullableIntToFloat);
			case [Scalar(Integer), Scalar(NullableInteger)]:
				return Ok(Shared(BoxValue));
			case [Scalar(NullableInteger), Scalar(Integer)]:
				return Ok(UnwrapNullableInt);
			case [Scalar(Floating), NullableFloat]:
				return Ok(Shared(BoxValue));
			case [NullableFloat, Scalar(Floating)]:
				return Ok(UnwrapNullableFloat);
			case [Scalar(Integer), NullableFloat]:
				return Ok(PromoteAndBoxFloat);
			case [Scalar(NullableInteger), NullableFloat]:
				return Ok(NullableIntToNullableFloat);
			case [Scalar(Text(_)), Scalar(Text(_))]:
				return Ok(Shared(Identity));
			case [Scalar(Boolean), Scalar(NullableBoolean)]:
				return Ok(CastSameRepresentation);
			case _:
		}

		// Boxed reference compatibility (nullable/non-nullable, subtyping, parameterized containers).
		switch [source, destination] {
			case [BoxedReference(sKind, sId, sArgs, _), BoxedReference(dKind, dId, dArgs, _)]:
				if (sArgs.length == 0 && dArgs.length == 0) {
					if (sKind == EnumRef || dKind == EnumRef)
						return sKind == dKind
							&& sId == dId ? Ok(Shared(Identity)) : Rejected("incompatible enum crossing: " + sId + " -> " + dId);
					if (sKind == OpaqueCoreRef || dKind == OpaqueCoreRef)
						return sKind == dKind
							&& sId == dId ? Ok(Shared(Identity)) : Rejected("incompatible core reference crossing: " + sId + " -> " + dId);
					// Classes, interfaces, and structural records all share the HxAnon Obj.t carrier
					// after TyperStage has proved assignment compatibility.
					return Ok(CastSameRepresentation);
				}
				if (sKind == dKind && sId == dId && sArgs.length == dArgs.length) {
					if (sKind == OpaqueCoreRef)
						return Ok(CastSameRepresentation);
					for (index in 0...sArgs.length) {
						if (!containerSlotCompatible(sArgs[index], dArgs[index]))
							return Rejected("stage3 generic container " + sId + " cannot cross erased slot boundary with " + shapeId(sArgs[index]) + " -> "
								+ shapeId(dArgs[index]));
					}
					return Ok(CastSameRepresentation);
				}
			case _:
		}

		// Array<E> crossing Array<F>: fail closed for Bool / Null<Bool> crossing Erased.
		switch [source, destination] {
			case [ArrayValue(sElem, _), ArrayValue(dElem, _)]:
				if (!containerSlotCompatible(sElem, dElem))
					return Rejected("stage3 generic array crossing cannot erase Bool or Null<Bool> array storage: "
						+ shapeId(source)
						+ " -> "
						+ shapeId(destination));
				return Ok(CastSameRepresentation);
			case _:
		}

		// Iterable<E> and Iterator<E> crossings.
		switch [source, destination] {
			case [ArrayValue(sElem, _), IterableValue(dElem, _)]:
				final appliedElem = extractIterableElement(appliedDestination);
				return switch crossing(sElem, dElem, null, appliedElem) {
					case Ok(elemConv):
						Ok(WrapArrayIterable(elemConv));
					case Rejected(reason):
						Rejected(reason);
				};
			case [IterableValue(sElem, _), IterableValue(dElem, _)]:
				if (containsErased(sElem) && !containsErased(dElem))
					return Rejected("stage3 generic method cannot return erased Iterable<T> as concrete " + shapeId(destination));
				final appliedElem = extractIterableElement(appliedDestination);
				return switch crossing(sElem, dElem, null, appliedElem) {
					case Ok(elemConv):
						Ok(isTrivialBoxOrIdentity(elemConv) ? Shared(BoxValue) : WrapForwardingIterable(elemConv));
					case Rejected(reason):
						Rejected(reason);
				};
			case [IteratorValue(sElem, _), IteratorValue(dElem, _)]:
				if (containsErased(sElem) && !containsErased(dElem))
					return Rejected("stage3 generic method cannot return erased Iterator<T> as concrete " + shapeId(destination));
				final appliedElem = extractIteratorElement(appliedDestination);
				return switch crossing(sElem, dElem, null, appliedElem) {
					case Ok(elemConv):
						Ok(isTrivialBoxOrIdentity(elemConv) ? Shared(BoxValue) : WrapForwardingIterator(elemConv));
					case Rejected(reason):
						Rejected(reason);
				};
			case [BoxedReference(ClassRef, "haxe.ds.List", [sElem], _), IterableValue(dElem, _)]:
				final appliedElem = extractIterableElement(appliedDestination);
				if (appliedElem == null && containsErased(dElem))
					return Rejected("stage3 generic iterable crossing requires instantiated element shape for " + shapeId(source));
				return switch crossing(sElem, dElem, null, appliedElem) {
					case Ok(elemConv):
						Ok(isTrivialBoxOrIdentity(elemConv) ? Shared(BoxValue) : WrapForwardingIterable(elemConv));
					case Rejected(reason):
						Rejected(reason);
				};
			case [
				BoxedReference(ClassRef | InterfaceRef | RecordRef, _, _, _),
				IterableValue(dElem, _)
			]:
				final concreteElem = extractIterableElement(appliedDestination);
				final targetElem = concreteElem != null ? concreteElem : (!containsErased(dElem) ? dElem : null);
				if (targetElem == null)
					return Rejected("stage3 generic iterable crossing requires instantiated element shape for " + shapeId(source));
				if (isFloatLike(targetElem)) {
					final floatConv = dElem.match(Scalar(Floating)) ? UnboxOrPromoteFloatObj : PromoteIntObjIfImmediate;
					return Ok(WrapForwardingIterable(floatConv));
				}
				return switch crossing(targetElem, dElem, null, concreteElem) {
					case Ok(elemConv):
						Ok(isTrivialBoxOrIdentity(elemConv) ? Shared(BoxValue) : WrapForwardingIterable(elemConv));
					case Rejected(reason):
						Rejected(reason);
				};
			case [
				BoxedReference(ClassRef | InterfaceRef | RecordRef, _, _, _),
				IteratorValue(dElem, _)
			]:
				final concreteElem = extractIteratorElement(appliedDestination);
				final targetElem = concreteElem != null ? concreteElem : (!containsErased(dElem) ? dElem : null);
				if (targetElem == null)
					return Rejected("stage3 generic iterator crossing requires instantiated element shape for " + shapeId(source));
				if (isFloatLike(targetElem)) {
					final floatConv = dElem.match(Scalar(Floating)) ? UnboxOrPromoteFloatObj : PromoteIntObjIfImmediate;
					return Ok(WrapForwardingIterator(floatConv));
				}
				return switch crossing(targetElem, dElem, null, concreteElem) {
					case Ok(elemConv):
						Ok(isTrivialBoxOrIdentity(elemConv) ? Shared(BoxValue) : WrapForwardingIterator(elemConv));
					case Rejected(reason):
						Rejected(reason);
				};
			case _:
		}

		// FunctionValue crossing (contravariant arguments, covariant return, null-preserving when nullable/optional).
		switch [source, destination] {
			case [FunctionValue(sParams, sRet, sNull), FunctionValue(dParams, dRet, dNull)]:
				if (sParams.length != dParams.length)
					return Rejected("stage3 generic callback arity mismatch: " + sParams.length + " vs " + dParams.length);
				final appliedDestParts = switch appliedDestination {
					case FunctionValue(ap, ar, _) if (ap.length == sParams.length): {params: ap, ret: ar};
					case _: null;
				};
				final appliedSrcParts = switch appliedSource {
					case FunctionValue(ap, ar, _) if (ap.length == sParams.length): {params: ap, ret: ar};
					case _: null;
				};
				final argConvs:Array<Stage3GenericConversion> = [];
				var allIdentity = true;
				for (index in 0...sParams.length) {
					// Contravariant: values flow from destination's parameter into source's parameter.
					final paramAppliedSrc = appliedDestParts != null ? appliedDestParts.params[index].shape : null;
					final paramAppliedDest = appliedSrcParts != null ? appliedSrcParts.params[index].shape : null;
					switch crossing(dParams[index].shape, sParams[index].shape, paramAppliedSrc, paramAppliedDest) {
						case Ok(conv):
							if (!conv.match(Shared(Identity)))
								allIdentity = false;
							argConvs.push(conv);
						case Rejected(reason):
							return Rejected(reason);
					}
				}
				final retAppliedSrc = appliedSrcParts != null ? appliedSrcParts.ret : null;
				final retAppliedDest = appliedDestParts != null ? appliedDestParts.ret : null;
				return switch crossing(sRet, dRet, retAppliedSrc, retAppliedDest) {
					case Ok(retConv):
						if (allIdentity && retConv.match(Shared(Identity))) {
							Ok(Shared(Identity));
						} else {
							Ok(AdaptFunction(argConvs, retConv, sNull || dNull));
						}
					case Rejected(reason):
						Rejected(reason);
				};
			case _:
		}

		return Rejected("stage3 generic use lacks a storage conversion: " + shapeId(source) + " -> " + shapeId(destination));
	}

	static function isFloatLike(shape:Null<Stage3GenericShape>):Bool {
		return shape != null && shape.match(Scalar(Floating) | NullableFloat);
	}

	static function toSharedShape(shape:Stage3GenericShape):Null<OcamlGenericValueShape> {
		return switch shape {
			case Scalar(shared): shared;
			case Erased(id, _): Erased(id);
			case _: null;
		};
	}

	static function extractIterableElement(shape:Null<Stage3GenericShape>):Null<Stage3GenericShape> {
		return shape == null ? null : switch shape {
			case IterableValue(elem, _): elem;
			case _: null;
		};
	}

	static function extractIteratorElement(shape:Null<Stage3GenericShape>):Null<Stage3GenericShape> {
		return shape == null ? null : switch shape {
			case IteratorValue(elem, _): elem;
			case _: null;
		};
	}

	static function isTrivialBoxOrIdentity(conv:Stage3GenericConversion):Bool {
		return switch conv {
			case Shared(Identity) | Shared(BoxValue) | CastSameRepresentation: true;
			case _: false;
		};
	}

	/** Stable structural identity for instantiation matching and diagnostics. */
	public static function shapeId(shape:Stage3GenericShape):String {
		return switch shape {
			case Scalar(shared): sharedShapeId(shared);
			case NullableFloat: "Null<Float>";
			case NullLiteral: "Null";
			case Erased(id, nullable): (nullable ? "Null<" : "") + "parameter:" + id + (nullable ? ">" : "");
			case BoxedReference(kind, id, args, nullable):
				final prefix = switch kind {
					case EnumRef: "enum";
					case ClassRef: "class";
					case InterfaceRef: "interface";
					case RecordRef: "record";
					case OpaqueCoreRef: "core";
				};
				final argText = args.length == 0 ? "" : "<" + args.map(shapeId).join(",") + ">";
					(nullable ? "Null<" : "") + prefix + ":" + id + argText + (nullable ? ">" : "");
			case MapValue(canonical, _, nullable):
				(nullable ? "Null<" : "") + "map:" + canonical + (nullable ? ">" : "");
			case ArrayValue(elem, nullable):
				(nullable ? "Null<" : "") + "Array<" + shapeId(elem) + ">" + (nullable ? ">" : "");
			case IterableValue(elem, nullable):
				(nullable ? "Null<" : "") + "Iterable<" + shapeId(elem) + ">" + (nullable ? ">" : "");
			case IteratorValue(elem, nullable):
				(nullable ? "Null<" : "") + "Iterator<" + shapeId(elem) + ">" + (nullable ? ">" : "");
			case FunctionValue(params, result, nullable):
				final pText = params.map(p -> (p.isOptional ? "?" : "") + shapeId(p.shape)).join(",");
				(nullable ? "Null<" : "") + "(" + pText + ")->" + shapeId(result) + (nullable ? ">" : "");
		};
	}
}
