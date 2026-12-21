package backend.ocaml;

/** Closed storage choices for native enum payloads; enum values retain their runtime box. */
enum Stage3OcamlEnumPayload {
	NativeInt;
	NativeFloat;
	NativeBool;
	NativeString;

	/** Preserve the checked Dynamic runtime value, including its distinct Boolean box. */
	DynamicValue;

	/** Class<T> and Enum<T> retain the existing opaque HxType value, never an instance. */
	RuntimeTypeValue;

	/** Preserve one exact anonymous-record contract in its existing HxAnon carrier. */
	AnonymousRecord(semanticKey:String);

	/** Preserve the resolved Array element contract in its existing HxArray object. */
	ArrayValue(storageType:TyType);

	/** A fully applied class whose object storage is checked after registration. */
	AppliedClass(storageType:TyType);

	EnumBox(owner:String);

	/** Null and a present value share the runtime's Obj.t boundary without losing either value. */
	NullableValue(value:Stage3OcamlEnumPayload);

	/**
		A function payload is stored boxed as `Obj.t` inside the variant slot and
		read back at its OCaml arrow type when pattern-matched.
	**/
	FunctionValue(signature:TyType);

	/**
		An unsupported payload shape (for example a function payload with rest
		parameters or incomplete component types). The constructor stays declared
		(its slot is `Obj.t`), so a program that only mentions the enum still
		builds, while constructing it or binding this payload fails with `message`
		(`Stage3OcamlEnums`).
	**/
	Unrepresentable(message:String);
}

typedef Stage3OcamlEnumConstructor = {
	final index:Int;
	final name:String;
	final declaration:String;
	final targetName:String;
	final payloads:Array<Stage3OcamlEnumArgument>;
};

/** A nullable required argument still cannot be omitted from a constructor call. */
typedef Stage3OcamlEnumArgument = {
	final storage:Stage3OcamlEnumPayload;
	final optional:Bool;
};

/**
	Copies exact compiler declarations into the native enum representation plan.

	This is the Stage3 enum boundary for reading semantic facts. The resulting
	plan retains target-owned storage choices, names, and declaration keys.
	Array storage also retains its resolved type for transparent-alias equivalence;
	that proof cannot grant element conversions or generic variance.
	It keeps Haxe constructor indexes separate from OCaml tags. Enum names must resolve
	to a registered enum. Applied class payloads must resolve to a generated
	reference in the same request before rendering.
**/
class Stage3OcamlEnumPlan {
	public final owner:String;
	public final moduleIdentity:String;
	public final runtimeName:String;
	public final outputModule:String;
	public final constructors:Array<Stage3OcamlEnumConstructor>;

	function new(owner:String, moduleIdentity:String, runtimeName:String, outputModule:String, constructors:Array<Stage3OcamlEnumConstructor>) {
		this.owner = owner;
		this.moduleIdentity = moduleIdentity;
		this.runtimeName = runtimeName;
		this.outputModule = outputModule;
		this.constructors = constructors;
	}

	/** Ordinary classes return null; only parser and typer agreement admits an enum. */
	public static function fromProjection(projection:TypedBackendClassProjection, outputModule:String, packagePath:String,
			valueName:String->String):Null<Stage3OcamlEnumPlan> {
		final declaration = projection.getDeclaration();
		if (HxClassDecl.getEnumDeclaration(declaration) == null)
			return null;
		final facts = projection.requireSemanticFacts();
		switch (facts.getNominalKind()) {
			case EnumValue:
			case _:
				throw "OCaml enum declaration has a non-enum semantic owner";
		}
		if (facts.getIsExtern() || HxClassDecl.getIsExtern(declaration) || facts.getTypeParameters().length != 0)
			throw "OCaml enum representation is not implemented for extern or generic enum " + facts.getClassIdentity();
		final constructors:Array<Stage3OcamlEnumConstructor> = [];
		final names:Map<String, Bool> = new Map();
		for (constructor in facts.copyEnumConstructors()) {
			final targetName = valueName(constructor.name);
			if (names.exists(targetName))
				throw "OCaml enum constructor name collision: " + facts.getClassIdentity() + "." + constructor.name;
			names.set(targetName, true);
			final member = switch (constructor.member) {
				case Singleton(field): {identity: field.canonicalIdentity, payloads: []};
				case Callable(method):
					final payloads = [
						for (argument in method.arguments) {
							if (argument.isRest) throw "OCaml enum rest payload is not implemented: " + method.canonicalIdentity;
							{
								storage: payload(argument.semanticType, method.canonicalIdentity, argument.isOptional),
								optional: argument.isOptional
							};
						}
					];
					{identity: method.canonicalIdentity, payloads: payloads};
			};
			constructors.push({
				index: constructor.index,
				name: constructor.name,
				declaration: member.identity,
				targetName: targetName,
				payloads: member.payloads
			});
		}
		final name = HxClassDecl.getName(declaration);
		return new Stage3OcamlEnumPlan(facts.getClassIdentity(), facts.getModuleIdentity(), packagePath.length == 0 ? name : packagePath + "." + name,
			outputModule, constructors);
	}

	/** Optional arguments store null when omitted, even when their declared type is a primitive. */
	static function payload(type:TyType, declaration:String, optional:Bool):Stage3OcamlEnumPayload {
		final revealed = TyAliasExpansion.reveal(type);
		final concrete = TyAliasExpansion.revealNonNullable(type);
		final nominal = concrete.getNominalIdentity();
		if (nominal != null
			&& nominal.getCanonicalName() == "Array"
			&& concrete.getTypeArguments().length == 1
			&& !concrete.hasUnknownComponent()) {
			final value = ArrayValue(concrete);
			return optional || revealed.isNullWrapped() ? NullableValue(value) : value;
		}
		if (concrete.isFunction()) {
			final value = requiredPayload(concrete, declaration);
			return optional || revealed.isNullWrapped() ? NullableValue(value) : value;
		}
		final value = requiredPayload(concrete, declaration);
		return optional || revealed.isNullWrapped() ? NullableValue(value) : value;
	}

	static function requiredPayload(type:TyType, declaration:String):Stage3OcamlEnumPayload {
		final record = TyAliasExpansion.reveal(type);
		if (record.isFunction()) {
			if (record.hasUnknownComponent())
				return Unrepresentable(unrepresentableMessage(declaration, type));
			for (parameter in record.getFunctionParameters())
				if (parameter.isRest)
					return Unrepresentable("OCaml enum rest-parameter function payload is not implemented: " + declaration + " / " + type.getDisplay());
			return FunctionValue(record);
		}
		if (record.isAnonymous() && !record.hasUnknownComponent())
			return AnonymousRecord(record.getSemanticKey());
		if (TyFunctionConstraint.isFunctionConstraint(record))
			return Unrepresentable(unrepresentableMessage(declaration, type));
		if (record.isDynamic())
			return DynamicValue;
		if (record.getSemanticKey() == TyType.fromHintText("Int").getSemanticKey())
			return NativeInt;
		if (record.getSemanticKey() == TyType.fromHintText("Float").getSemanticKey())
			return NativeFloat;
		if (record.getSemanticKey() == TyType.fromHintText("Bool").getSemanticKey())
			return NativeBool;
		if (record.getSemanticKey() == TyType.fromHintText("String").getSemanticKey())
			return NativeString;
		final nominal = record.getNominalIdentity();
		// These core generic declarations describe already-boxed runtime type values.
		// Their instance parameter does not change the descriptor's storage.
		if (nominal != null
			&& (nominal.getCanonicalName() == "Class" || nominal.getCanonicalName() == "Enum")
			&& record.getTypeArguments().length == 1
			&& !record.hasUnknownComponent())
			return RuntimeTypeValue;
		// `haxe.macro.Expr.Position` is an opaque `@:coreType` abstract whose plugin runtime
		// value is an `HxAnon` `{file, min, max}` record (`Obj.t`).
		if (nominal != null && nominal.getCanonicalName() == "haxe.macro.Expr.Position" && record.getTypeArguments().length == 0)
			return DynamicValue;
		// Enum values use HxEnum's existing boxed boundary.
		// The request catalog must prove this exact nominal owner is an enum.
		if (nominal != null && record.getTypeArguments().length == 0)
			return EnumBox(nominal.getCanonicalName());
		// A recursive collection payload can refer back to the enum. Keep its
		// concrete type arguments for validation instead of expanding its fields.
		if (nominal != null && !record.hasUnknownComponent() && !record.hasUnresolvedComponent() && !record.hasTypeParameter())
			return AppliedClass(record);
		throw unrepresentableMessage(declaration, type);
	}

	static function unrepresentableMessage(declaration:String, type:TyType):String
		return "OCaml enum payload representation is not implemented: " + declaration + " / " + type.getDisplay();

	/** The failure of a payload that cannot be stored, or null when it can be. */
	public static function unrepresentable(payload:Stage3OcamlEnumPayload):Null<String> {
		return switch payload {
			case Unrepresentable(message): message;
			case NullableValue(value): unrepresentable(value);
			case _: null;
		};
	}
}
