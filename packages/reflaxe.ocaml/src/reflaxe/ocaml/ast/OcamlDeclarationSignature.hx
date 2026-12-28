package reflaxe.ocaml.ast;

#if (macro || reflaxe_runtime)
import haxe.macro.Type;
import haxe.macro.TypeTools;
import reflaxe.ocaml.CompilationContext;
import reflaxe.ocaml.lowered.OcamlDynamicEqualityPlan.OcamlDynamicCarrierModel;
import reflaxe.ocaml.lowered.OcamlMonomorphicClassPlanner;
import reflaxe.ocaml.lowered.OcamlRepresentationRegistry;
import reflaxe.ocaml.lowered.OcamlStandardMapCarrierModel.OcamlStandardMapCarrierContract;

/** Concrete declaration types used to constrain recursive module exports. */
typedef OcamlDeclarationSignature = {
	final parameters:Array<OcamlTypeExpr>;
	final result:OcamlTypeExpr;
};

/**
	Projects known declaration carriers without expanding the optimized call family.

	A Haxe record parameter uses the same boxed table selected by ordinary field
	access and coercion. Its OCaml type is therefore Obj.t, not a guessed record.
	Iterators, key/value pairs, and FileStat use other representations and remain
	unavailable here. Arrays and standard maps of supported elements use their
	existing checked container mappings. Nullable maps use the ordinary mapper's
	storage, including boxed Map abstracts. Other supported class, String, and
	Array references retain their existing storage when nullable. Other
	private runtime carriers, unresolved types, and generic or extern declarations
	remain unavailable; their signatures need their own representation proof.
	Class declarations can also use a direct record after the whole program's
	inheritance check; this does not admit new field optimizations. Ordinary
	inherited classes can name their existing dispatch records after that check.
	Their methods and base-prefix layout remain owned by ordinary class emission.
	Ordinary interface values retain their original class object as Obj.t.
	Method lookup still requires checked dispatch; the specialized IMap adapter
	keeps its existing declaration and is excluded from this interface carrier.
	The recursive
	interface may name an ordinary non-generic enum's existing variant type even
	when no optimized enum-returning function registered a result-carrier proof.
	This only exports the declaration; it does not authorize new call conversions.
	Nullable enums retain the mapper's existing boxed null-or-variant carrier.
	Nullable anonymous records retain their existing boxed table-or-null carrier.
	Nullable callbacks retain their existing boxed closure-or-null carrier when
	the complete non-null function signature is known. Invocation still uses
	the existing checked nullable-function recovery boundary.
	Ordinary Float declarations name the existing float carrier without changing
	numeric operations, formatting, nullable Float storage, or generic conversions.
	Function types use the ordinary curried callback ABI only when every argument
	and result has an admitted declaration carrier; zero arguments use unit.
	Optional callback arguments currently require String's existing null sentinel.
	Other optional types need a separate proof of their nullable call boundary.
	An instance-method caller can supply its declared type parameters to retain
	their existing erased storage. Other type parameters remain unsupported;
	this opt-in does not change polymorphic static identity functions.
	The recursive module interface checks each generated function against the selected types. Ordinary
	modules keep their existing inferred function types and generated text.
**/
function projectDeclarationSignature(parameters:Array<Type>, result:Type, representations:OcamlRepresentationRegistry, nominalType:Type->OcamlTypeExpr,
		context:CompilationContext, ?erasedMethodTypeParameters:Array<Type>):Null<OcamlDeclarationSignature> {
	final parameterTypes:Array<OcamlTypeExpr> = [];
	for (parameter in parameters) {
		final type = declarationCarrier(parameter, representations, nominalType, context, erasedMethodTypeParameters);
		if (type == null)
			return null;
		parameterTypes.push(type);
	}
	final resultType = declarationCarrier(result, representations, nominalType, context, erasedMethodTypeParameters);
	return resultType == null ? null : {parameters: parameterTypes, result: resultType};
}

/**
	Retains static helpers whose generic values stay inside standard maps.

	For example, count<T>(values:StringMap<T>):Int keeps the map's existing
	boxed element storage while exporting an Int result. Only map parameters
	may use this method's declared type parameters. Other arguments and the
	result must already have ordinary declaration types. In particular, this
	does not constrain a polymorphic identity<T>(value:T):T to Obj.t.
**/
function projectStaticMapDeclarationSignature(parameters:Array<Type>, result:Type, representations:OcamlRepresentationRegistry,
		nominalType:Type->OcamlTypeExpr, context:CompilationContext, ownedTypeParameters:Array<Type>):Null<OcamlDeclarationSignature> {
	final resultType = declarationCarrier(result, representations, nominalType, context, null);
	if (resultType == null)
		return null;
	final parameterTypes:Array<OcamlTypeExpr> = [];
	for (parameter in parameters) {
		final mapParameters = OcamlStandardMapCarrierContract.declarationParameters(parameter);
		final carrier = declarationCarrier(parameter, representations, nominalType, context, mapParameters == null ? null : ownedTypeParameters);
		if (carrier == null)
			return null;
		parameterTypes.push(carrier);
	}
	return {parameters: parameterTypes, result: resultType};
}

/** Only explicit, existing storage choices may become exported declaration types. */
private function declarationCarrier(type:Type, representations:OcamlRepresentationRegistry, nominalType:Type->OcamlTypeExpr, context:CompilationContext,
		erasedMethodTypeParameters:Null<Array<Type>>):Null<OcamlTypeExpr> {
	final mapParameters = OcamlStandardMapCarrierContract.declarationParameters(type);
	if (mapParameters != null) {
		for (parameter in mapParameters)
			if (declarationCarrier(parameter, representations, nominalType, context, erasedMethodTypeParameters) == null)
				return null;
		// The existing map owner classifies source identity and seals the runtime
		// reference. Neither a printed name nor generic class shape is sufficient.
		return switch (nominalType(type)) {
			case carrier = TRuntimeApp(_, parameters) if (parameters.length == mapParameters.length): carrier;
			case _: null;
		};
	}
	return switch (type) {
		case TAbstract(reference, []) if (isStandardInt32Declaration(reference.get())):
			// Export the same carrier that ordinary Int32 declarations already use.
			// This does not admit abstract conversions or optimized call/storage plans.
			switch (nominalType(type)) {
				case carrier = TIdent("int"): carrier;
				case _: null;
			}
		case TFun(parameters, result):
			final projectedResult = declarationCarrier(result, representations, nominalType, context, erasedMethodTypeParameters);
			if (projectedResult == null) {
				null;
			} else {
				var functionType = projectedResult;
				for (index in 0...parameters.length) {
					final parameter = parameters[parameters.length - 1 - index];
					// The optional flag does not imply a Null<T> wrapper in typed
					// function syntax. String keeps one carrier for present and absent
					// values; do not infer that property for scalars or enum variants.
					if (parameter.opt && !isStringCallbackArgument(parameter.t))
						return null;
					final parameterType = declarationCarrier(parameter.t, representations, nominalType, context, erasedMethodTypeParameters);
					if (parameterType == null)
						return null;
					functionType = TArrow(parameterType, functionType);
				}
				parameters.length == 0 ? TArrow(TIdent("unit"), functionType) : functionType;
			}
		case TType(reference, parameters):
			final definition = reference.get();
			declarationCarrier(TypeTools.applyTypeParameters(definition.type, definition.params, parameters), representations, nominalType, context,
				erasedMethodTypeParameters);
		case TDynamic(null) if (representations.selectDynamicDeclarationCarrier()):
			switch (nominalType(type)) {
				case carrier = TIdent("Obj.t"): carrier;
				case _: null;
			}
		case TAnonymous(reference):
			switch (reference.get().status) {
				case AClosed | AExtend(_) if (OcamlDynamicCarrierModel.anonymousUsesHxAnon(type)):
					// This is the existing structural runtime boundary, not a fallback
					// for unknown Haxe types. No boxing, cast, or conversion is added.
					TIdent("Obj.t");
				case _: null;
			}
		case TAbstract(reference, []) if (hasTransparentStorage(reference.get())):
			declarationCarrier(reference.get().type, representations, nominalType, context, erasedMethodTypeParameters);
		case TAbstract(reference, []) if (reference.get().pack.length == 0):
			switch (reference.get().name) {
				case "Int": TIdent("int");
				case "Bool": TIdent("bool");
				case "Float": TIdent("float");
				case "Void": TIdent("unit");
				case _: null;
			}
		case TAbstract(reference, [inner]) if (reference.get().pack.length == 0 && reference.get().name == "Null"):
			if (OcamlStandardMapCarrierContract.declarationParameters(TypeTools.follow(inner)) != null) {
				// Null<Map<K,V>> can be boxed even when Map<K,V> uses HxMap.
				// Validate the element contract, then preserve the actual nullable
				// storage instead of inferring it from the non-null map carrier.
				if (declarationCarrier(inner, representations, nominalType, context, erasedMethodTypeParameters) == null) {
					null;
				} else {
					switch (nominalType(type)) {
						case carrier = TIdent("Obj.t"): carrier;
						case carrier = TRuntimeApp(_, _): carrier;
						case _: null;
					}
				}
			} else {
				// Other supported references retain their existing null sentinel.
				// Nullable enums instead preserve their existing boxed null-or-variant carrier.
				switch (TypeTools.follow(inner)) {
					case TAbstract(wrapper, []) if (hasTransparentStorage(wrapper.get())
						&& OcamlRepresentationRegistry.isExactString(wrapper.get().type)):
						switch (nominalType(type)) {
							// Null of a user abstract has boxed reference storage.
							case carrier = TIdent("Obj.t"): carrier;
							case _: null;
						}
					case TAbstract(scalar, []) if (scalar.get().pack.length == 0
						&& (scalar.get().name == "Int" || scalar.get().name == "Bool")):
						// Nullable scalars already use Obj.t so null remains distinct
						// from zero and false. Export only that existing storage.
						switch (nominalType(type)) {
							case carrier = TIdent("Obj.t"): carrier;
							case _: null;
						}
					case referred = TInst(_, _): declarationCarrier(referred, representations, nominalType, context, erasedMethodTypeParameters);
					case TEnum(_, _) | TAnonymous(_) | TFun(_, _):
						// The supported non-null value must already have a declaration
						// carrier. Null does not admit unknown callback signatures,
						// private runtime types, or iterator record layouts.
						if (declarationCarrier(TypeTools.follow(inner), representations, nominalType, context, erasedMethodTypeParameters) == null) {
							null;
						} else {
							switch (nominalType(type)) {
								case carrier = TIdent("Obj.t"): carrier;
								case _: null;
							}
						}
					case _: null;
				}
			}
		case TInst(_, [element]) if (isStandardArray(type)):
			if (declarationCarrier(element, representations, nominalType, context, erasedMethodTypeParameters) == null) {
				null;
			} else {
				// The normal type mapper obtains request-bound container authority.
				// A plain target name cannot authorize an exported array type.
				switch (nominalType(type)) {
					case carrier = TRuntimeApp(_, [_]): carrier;
					case _: null;
				}
			}
		case TInst(reference, []):
			final definition = reference.get();
			switch (definition.kind) {
				case KTypeParameter(_):
					if (!ownsErasedParameter(definition, erasedMethodTypeParameters)) {
						null;
					} else {
						switch (nominalType(type)) {
							case carrier = TIdent("Obj.t"): carrier;
							case _: null;
						}
					}
				case _ if (definition.pack.length == 0 && definition.name == "String"): TIdent("string");
				case _ if (reflaxe.ocaml.lowered.OcamlMethodDispatchRootPlan.interfaceClass(type) != null):
					// Ordinary interface declarations now own opaque original-object storage.
					// Method recovery still requires its independently checked signature.
					TIdent("Obj.t");
				case _ if (representations.monomorphicClassForType(type) != null): nominalType(type);
				case _
					if (context.virtualTypesComputed
						&& !OcamlRepresentationRegistry.isExactBytes(type)
						&& (definition.pack.length == 0 || definition.pack[0] != "ocaml")
						&& (OcamlMonomorphicClassPlanner.hasDirectRecordLayout(definition, context)
							|| hasInheritedDeclarationRecord(definition, context))): nominalType(type);
				case _: null;
			}
		case TEnum(reference, []) if (!reference.get().isExtern && reference.get().params.length == 0):
			// Ordinary enum declarations already own a named OCaml variant. The
			// result optimization catalog is not the authority for that public type.
			nominalType(type);
		case _: null;
	}
}

/** Only direct value wrappers with an existing target mapping can export their underlying type. */
private function hasTransparentStorage(definition:AbstractType):Bool {
	if (definition.isExtern
		|| definition.params.length != 0
		|| definition.meta.has(":coreType")
		|| definition.meta.has(":native")
		|| (definition.pack.length > 0 && definition.pack[0] == "ocaml"))
		return false;
	return switch (definition.type) {
		case TEnum(_, []): true;
		case TInst(_, _): isStandardArray(definition.type) || OcamlRepresentationRegistry.isExactString(definition.type);
		case _: false;
	};
}

/** Only the standard unapplied Int32 declaration owns this existing integer carrier. */
private function isStandardInt32Declaration(definition:AbstractType):Bool {
	return definition.module == "haxe.Int32"
		&& definition.pack.length == 1
		&& definition.pack[0] == "haxe"
		&& definition.name == "Int32"
		&& definition.params.length == 0
		&& !definition.isExtern
		&& OcamlRepresentationRegistry.isExactInt(definition.type);
}

/**
	Matches the module, method scope and parameter name used by the generic-call planner.
	Haxe can return distinct wrapper objects for the same declaration. A matching
	short name alone is insufficient because separate methods can both declare T.
**/
private function ownsErasedParameter(definition:ClassType, parameters:Null<Array<Type>>):Bool {
	if (parameters == null)
		return false;
	for (parameter in parameters)
		switch (parameter) {
			case TInst(reference, []):
				final owned = reference.get();
				switch (owned.kind) {
					case KTypeParameter(_)
						if (owned.module == definition.module
							&& owned.pack.join(".") == definition.pack.join(".")
							&& owned.name == definition.name): return true;
					case _:
				}
			case _:
		}
	return false;
}

/**
	Recognizes ordinary class records selected by the complete inheritance scan.

	Class emission owns the base-prefix layout and method slots. Exporting that
	named type does not permit direct-field optimizations or alter upcasts. Every
	ancestor must use ordinary non-generic class emission; foreign and specialized
	layouts need their own declaration contract.
**/
function hasInheritedDeclarationRecord(definition:ClassType, context:CompilationContext):Bool {
	if (!context.virtualTypesComputed || !context.dispatchTypes.exists(definition.pack.concat([definition.name]).join(".")))
		return false;
	var current:Null<ClassType> = definition;
	while (current != null) {
		if (current.isExtern
			|| current.isInterface
			|| current.params.length > 0
			|| current.meta.has(":native")
			|| current.interfaces.length > 0
			|| (current.pack.length > 0 && current.pack[0] == "ocaml"))
			return false;
		switch (current.kind) {
			case KNormal:
			case _:
				return false;
		}
		for (field in current.fields.get()) {
			if (field.meta.has(":native"))
				return false;
			switch (field.kind) {
				case FMethod(MethDynamic):
					return false;
				case _:
			}
		}
		current = current.superClass == null ? null : current.superClass.t.get();
	}
	return true;
}

/** Optional String calls and their declarations share the same null sentinel. */
private function isStringCallbackArgument(type:Type):Bool {
	return switch (TypeTools.follow(type)) {
		case TInst(reference, []): final definition = reference.get(); definition.pack.length == 0 && definition.module == "String" && definition.name == "String";
		case _: false;
	};
}

/** Recognizes the source Array declaration; checked storage still comes from its owner. */
private function isStandardArray(type:Type):Bool {
	return switch (type) {
		case TInst(reference, [_]): final definition = reference.get(); definition.pack.length == 0 && definition.module == "Array" && definition.name == "Array";
		case _: false;
	};
}
#end
