package backend.ocaml;

import backend.ocaml.Stage3OcamlEnumPlan.Stage3OcamlEnumConstructor;
import backend.ocaml.Stage3OcamlEnumPlan.Stage3OcamlEnumPayload;
import TypedExactEnumConstructorSource.TypedExactEnumConstructorCall;

/**
	Emits ordinary enum values using the variants understood by HxEnum and HxType.

	Each compiler request supplies its exact typed declarations. Constructor calls
	select those declarations by identity; source qualifiers do not select runtime
	owners. Haxe constructor indexes retain declaration order, while OCaml numbers
	singletons and payload constructors separately.

	The native payload contract covers Int, Float, Bool, String, Dynamic, anonymous records,
	typed arrays, runtime type values, function closures (when parameters use supported
	null/carrier types), and boxed ordinary enums, including their optional and nullable forms.
	Unsupported payload representations (such as rest-parameter function payloads or
	unknown component types, `Unrepresentable`) fail where they are used: a constructor call, or
	a pattern that binds or tests that payload. Declaring the enum, or matching the constructor
	with `_` in that position, still builds.
**/
class Stage3OcamlEnums {
	final owners:Map<String, Stage3OcamlEnumPlan> = new Map();
	final byDeclaration:Map<HxClassDecl, Stage3OcamlEnumPlan> = new Map();
	final valueName:String->String;
	final quote:String->String;
	final renderType:TyType->String;
	final referenceCarrier:Null<TyType->Null<String>>;
	var nextCall:Int = 0;

	public function new(valueName:String->String, quote:String->String, ?renderType:TyType->String, ?referenceCarrier:TyType->Null<String>) {
		this.valueName = valueName;
		this.quote = quote;
		this.renderType = renderType == null ? _ -> "_" : renderType;
		this.referenceCarrier = referenceCarrier;
	}

	function resolveReferenceCarrier(type:TyType):Null<String> {
		return referenceCarrier != null ? referenceCarrier(type) : Stage3OcamlReferenceCarrier.select(type, null, renderType);
	}

	function runtimeEnumBox(type:TyType):Bool
		return runtimeName(type) != null;

	function checkFunctionOptionalParameters(storage:Stage3OcamlEnumPayload):Void {
		switch storage {
			case FunctionValue(signature) | NullableValue(FunctionValue(signature)):
				final error = Stage3OcamlEnumFunctions.unsupportedOptionalParameter(signature, runtimeEnumBox, resolveReferenceCarrier);
				if (error != null)
					throw error;
			case _:
		}
	}

	/** Format the OCaml pattern-binding expression for an extracted payload or capture variable. */
	public function bindingValue(type:TyType, captureValue:String, ?renderType:TyType->String):String {
		return Stage3OcamlEnumFunctions.bindingExpression(type, captureValue, runtimeName, renderType == null ? this.renderType : renderType);
	}

	/** Register only declarations whose parser and semantic enum identities agree. */
	public function add(projection:TypedBackendClassProjection, outputModule:String, packagePath:String):Void {
		final plan = Stage3OcamlEnumPlan.fromProjection(projection, outputModule, packagePath, valueName);
		if (plan == null)
			return;
		if (owners.exists(plan.owner))
			throw "OCaml enum owner registered twice: " + plan.owner;
		for (other in owners)
			if (other.runtimeName == plan.runtimeName || other.outputModule == plan.outputModule)
				throw "OCaml enum runtime or module name collision: " + plan.owner;
		owners.set(plan.owner, plan);
		byDeclaration.set(projection.getDeclaration(), plan);
	}

	/** Validate after all owners are registered so recursive enum payloads resolve exactly. */
	public function validate():Void {
		for (owner in owners)
			for (constructor in owner.constructors)
				payloadTypes(constructor);
	}

	/** Exception boundaries may retain only enum boxes registered by this request. */
	public function runtimeName(type:TyType):Null<String> {
		final plain = type.unwrapNull();
		final identity = plain.getNominalIdentity();
		if (identity == null || plain.getTypeArguments().length != 0)
			return null;
		final owner = owners.get(identity.getCanonicalName());
		return owner == null ? null : owner.runtimeName;
	}

	/**
		The OCaml value of one constructor of an enum emitted by this request:
		the singleton value, or the function that builds a payload constructor.
		The constructor must be at its declared Haxe index, so a runtime that
		classifies values by index builds the constructor it means.
	 */
	public function constructorValue(owner:String, constructor:String, index:Int, currentModule:String):String {
		final plan = owners.get(owner);
		if (plan == null)
			throw "OCaml enum constructor requires its emitted enum: " + owner;
		for (candidate in plan.constructors)
			if (candidate.name == constructor) {
				if (candidate.index != index)
					throw "OCaml enum constructor " + owner + "." + constructor + " is not at index " + index;
				return (plan.outputModule == currentModule ? "" : plan.outputModule + ".") + candidate.targetName;
			}
		throw "OCaml enum " + owner + " has no constructor " + constructor;
	}

	/** Match only the enum and constructor admitted from the selected typed declaration. */
	public function patternCondition(selected:TypedNamedPattern, value:String):String {
		return switch selected.getKind() {
			case Constructor(identity, name, index, arity):
				final owner = owners.get(identity.getCanonicalName());
				if (owner == null || index < 0 || index >= owner.constructors.length)
					throw "OCaml guarded pattern has no exact enum provider";
				final constructor = owner.constructors[index];
				if (constructor.name != name || constructor.index != index || constructor.payloads.length != arity)
					throw "OCaml guarded constructor differs from typing";
				"(HxEnum.name_opt (Obj.repr "
				+ value
				+ ") = Some "
				+ quote(owner.runtimeName)
				+ " && HxType.enumIndex (Obj.repr "
				+ value
				+ ") = "
				+ index
				+ ")";
			case _: throw "OCaml guarded constructor test requires an ordinary enum";
		};
	}

	static function isBoolPayload(payload:Stage3OcamlEnumPayload):Bool {
		return switch payload {
			case NativeBool: true;
			case NullableValue(value): isBoolPayload(value);
			case _: false;
		};
	}

	static function isArrayType(type:TyType):Bool {
		final identity = type.getNominalIdentity();
		return identity != null && identity.getCanonicalName() == "Array" && type.getTypeArguments().length == 1;
	}

	static function copySeenWith(seen:Array<String>, entry:String):Array<String> {
		final next = new Array<String>();
		for (existing in seen)
			next.push(existing);
		next.push(entry);
		return next;
	}

	static function isDefaultGet(mode:String):Bool
		return mode == "" || mode == "default";

	static function isPlainOrReadOnlySet(mode:String):Bool
		return mode == "" || mode == "default" || mode == "never" || mode == "null";

	static function isReadOnlyVariable(isFinal:Bool, setter:String):Bool
		return isFinal || setter == "never" || setter == "null";

	/**
		Whether `supplied` satisfies `wanted`'s visibility, mutability, and member kind
		for zero-copy `HxAnon` field storage. Mirrors `TyStructuralConstraint.memberRules`
		without allowing non-default property accessors or read-only-to-writable crossings.
	**/
	static function compatibleRecordMember(supplied:TyAnonymousField, wanted:TyAnonymousField, suppliedType:TyType):Bool {
		if (wanted.visibility == Public && supplied.visibility != Public)
			return false;
		return switch (supplied.kind) {
			case Variable(sfFinal, sfGet, sfSet):
				switch (wanted.kind) {
					case Variable(wfFinal, wfGet, wfSet):
						if (!isDefaultGet(sfGet) || !isDefaultGet(wfGet)) false; else if (!isPlainOrReadOnlySet(sfSet) || !isPlainOrReadOnlySet(wfSet))
							false; else if (isReadOnlyVariable(sfFinal, sfSet)
							&& !isReadOnlyVariable(wfFinal, wfSet)) false; else true;
					case Method(wp): !sfFinal && wp.length == 0 && isDefaultGet(sfGet) && (sfSet == "" || sfSet == "default") && suppliedType.isFunction();
				}
			case Method(sp):
				switch (wanted.kind) {
					case Method(wp): sp.length == 0 && wp.length == 0;
					case Variable(_, _, _):
						false;
				}
		};
	}

	/**
		Whether an existing `source` array object can enter a `destination` array
		storage slot without copying or converting its elements.

		Both sides must be `Array<T>` and share the same OCaml element carrier:
		- exact or alias-equivalent element types (preserving element `Null<T>`
		  strictness so `Array<Null<T>>` and `Array<T>` cannot alias across
		  unboxed/nullable element carriers or distinct element stringifiers),
		- structurally compatible anonymous-record elements stored in `HxAnon`,
		- recursively compatible nested arrays.

		`Array<Dynamic>` is rejected against any non-Dynamic element type because
		`Array<Dynamic>` boxes `Bool` with `HxRuntime.box_bool` while `Array<Bool>`
		stores raw OCaml `bool`. Coinductive `seen` pairs break recursive typedef
		cycles (such as `RecSrc` -> `Array<RecSrc>` against `RecNode` -> `Array<RecNode>`).
	**/
	static function compatibleArrayStorage(source:TyType, destination:TyType, seen:Array<String>):Bool {
		final revealedSource = TyAliasExpansion.revealNonNullable(source);
		final revealedDest = TyAliasExpansion.revealNonNullable(destination);
		if (!isArrayType(revealedSource) || !isArrayType(revealedDest))
			return false;
		if (TyAliasEquivalence.equivalentTypes(revealedSource, revealedDest))
			return true;
		final pair = "arr:" + revealedSource.getSemanticKey() + "=>" + revealedDest.getSemanticKey();
		if (seen.indexOf(pair) >= 0)
			return true;
		return compatibleArrayElement(revealedSource.getTypeArguments()[0], revealedDest.getTypeArguments()[0], copySeenWith(seen, pair));
	}

	/**
		Whether elements stored for `sourceElem` already use the OCaml carrier
		expected by `destElem` inside an `HxBootArray.t`.

		Element nullability must agree on both sides (`Null<T>` only matches `Null<U>`),
		because zero-copy aliasing between `Array<Null<T>>` and `Array<T>` would expose
		`HxRuntime.hx_null` to unboxed primitive reads or attach the wrong element stringifier.
	**/
	static function compatibleArrayElement(sourceElem:TyType, destElem:TyType, seen:Array<String>):Bool {
		if (TyAliasEquivalence.equivalentTypes(sourceElem, destElem))
			return true;
		final s = TyAliasExpansion.reveal(sourceElem);
		final d = TyAliasExpansion.reveal(destElem);
		if (s.isNullable() || d.isNullable()) {
			if (!s.isNullable() || !d.isNullable())
				return false;
			return compatibleArrayElement(s.unwrapNull(), d.unwrapNull(), seen);
		}
		if (s.isDynamic() != d.isDynamic())
			return false;
		if (TyAliasEquivalence.equivalentTypes(s, d))
			return true;
		if (isArrayType(s) && isArrayType(d))
			return compatibleArrayStorage(s, d, seen);
		if (s.isAnonymous() && d.isAnonymous())
			return compatibleRecordStorage(s, d, seen);
		return false;
	}

	/**
		Whether anonymous records typed as `source` can be read through
		`destination` without rewriting their `HxAnon` field slots.

		Every `HxAnon` field stores an erased `Obj.t` written by
		`Stage3OcamlObjects.store` (which boxes `Bool`/`Null<Bool>` via
		`HxRuntime.box_bool` and keeps `Int`, `Float`, `String`, records, arrays,
		enums, and classes in their native boxed words). Consequently:
		- optional fields absent from `source` read as `HxRuntime.hx_null`,
		- `{var x:T}` -> `{var ?x:T}` / `{var x:Null<T>}` matches Haxe's non-null-safe
		  record layout because `HxAnon` stores `Int`/`Float`/`Bool`/`String`/refs
		  identically via `Stage3OcamlObjects.store` and `read(Null<Bool>)` checks
		  `is_null` before unboxing,
		- `{var x:Null<T>}` may enter `{var ?x:T}`, `{var x:Null<T>}`, or `{var x:Dynamic}`
		  (while required non-nullable `{var x:T}` rejects both optional and `Null<T>` sources),
		- any non-optional field may enter a `Dynamic` field slot because `HxAnon`
		  already stores Dynamic-compatible `Obj.t` values.

		Conversions that would require rewriting stored words or violate member rules
		(such as `Int` -> `Float`, `String` -> `Int`, `Null<T>` -> required `T`,
		missing required fields, read-only -> writable fields, non-default property
		accessors, structural methods entering variable slots, or mismatched function
		signatures requiring closure adaptation) are rejected.
	**/
	static function compatibleRecordStorage(source:TyType, destination:TyType, seen:Array<String>):Bool {
		final pair = "rec:" + source.getSemanticKey() + "=>" + destination.getSemanticKey();
		if (seen.indexOf(pair) >= 0)
			return true;
		final nextSeen = copySeenWith(seen, pair);
		final suppliedFields = source.getAnonymousFields();
		for (wanted in destination.getAnonymousFields()) {
			var supplied:Null<TyAnonymousField> = null;
			for (candidate in suppliedFields) {
				if (candidate.name == wanted.name) {
					supplied = candidate;
					break;
				}
			}
			if (supplied == null) {
				if (wanted.isOptional)
					continue;
				return false;
			}
			final revealedSupplied = TyAliasExpansion.reveal(supplied.type);
			final revealedWanted = TyAliasExpansion.reveal(wanted.type);
			if (supplied.isOptional && !wanted.isOptional && !revealedWanted.isNullable())
				return false;
			if (revealedSupplied.isNullable() && !wanted.isOptional && !revealedWanted.isNullable() && !revealedWanted.isDynamic())
				return false;
			final sf = TyAliasExpansion.revealNonNullable(supplied.type);
			final wf = TyAliasExpansion.revealNonNullable(wanted.type);
			if (sf.isUnresolved() || wf.isUnresolved())
				return false;
			if (!compatibleRecordMember(supplied, wanted, sf))
				return false;
			if (TyAliasEquivalence.equivalentTypes(sf, wf))
				continue;
			if (wf.isDynamic())
				continue;
			if (sf.isAnonymous() && wf.isAnonymous() && compatibleRecordStorage(sf, wf, nextSeen))
				continue;
			if (isArrayType(sf) && isArrayType(wf) && compatibleArrayStorage(sf, wf, nextSeen))
				continue;
			return false;
		}
		return true;
	}

	/** Reject erased or unmodeled payloads instead of claiming a native variant exists. */
	function payloadTypes(constructor:Stage3OcamlEnumConstructor):Array<String> {
		return [
			for (payload in constructor.payloads)
				payloadType(payload.storage, constructor.declaration)
		];
	}

	/** A nullable payload must still prove that its non-null representation is supported. */
	function payloadType(payload:Stage3OcamlEnumPayload, declaration:String):String {
		return switch (payload) {
			case NativeInt: "int";
			case NativeFloat: "float";
			case NativeBool: "bool";
			case NativeString: "string";
			case DynamicValue: "Obj.t";
			case RuntimeTypeValue: "Obj.t";
			case AnonymousRecord(_): "Obj.t";
			case ArrayValue(_): "Obj.t";
			case AppliedClass(type):
				if (resolveReferenceCarrier(type) == null)
					throw "OCaml enum payload representation is not implemented: " + declaration + " / " + type.getDisplay();
				"Obj.t";
			case FunctionValue(_): "Obj.t";
			case EnumBox(identity):
				if (!owners.exists(identity))
					throw "OCaml enum payload representation is not implemented: " + declaration + " / " + identity;
				"Obj.t";
			case NullableValue(value):
				payloadType(value, declaration);
				"Obj.t";
			// The slot keeps the variant's shape; no emitted code builds or reads it.
			case Unrepresentable(_): "Obj.t";
		};
	}

	/**
		Why an open record cannot enter a record payload as `destination`, or null when it can.

		Upstream binds a record literal's open parts (`[]`, an unresolved value) when the
		constructor call unifies them (`FFun(func)` in `tests/unit/src/unit/UnitBuilder.hx`). hxhx's
		typer proves the record compatible but keeps those parts unknown. The record carrier stores
		each field value as the literal built it. That is the destination's own storage only where
		the destination stores a reference: an Array, structure, class instance, enum, String, or a
		nullable reference. An open part anywhere else (Int, Float, Bool, Dynamic, a function) is
		rejected and named.
	**/
	function openRecordFailure(source:TyType, destination:TyType, path:String, classIdentity:Null<TyType->Bool>):Null<String> {
		if (!destination.isAnonymous())
			return openFieldMessage(path, destination);
		final targets = destination.getAnonymousFields();
		for (field in source.getAnonymousFields()) {
			if (!field.type.hasUnknownComponent())
				continue;
			var target:Null<TyType> = null;
			for (candidate in targets)
				if (candidate.name == field.name)
					target = candidate.type;
			final name = path + field.name;
			if (target == null)
				return "OCaml record enum argument has open field `" + name + "` with no destination field";
			final failure = openValueFailure(field.type, target, name, classIdentity);
			if (failure != null)
				return failure;
		}
		return null;
	}

	function openValueFailure(source:TyType, destination:TyType, path:String, classIdentity:Null<TyType->Bool>):Null<String> {
		final target = TyAliasExpansion.reveal(destination);
		if (source.isUnknown() || (source.isNullable() && source.unwrapNull().isUnknown()))
			return storesReference(target, classIdentity) ? null : openFieldMessage(path, target);
		if (source.isNullable())
			return openValueFailure(source.unwrapNull(), target.unwrapNull(), path, classIdentity);
		if (source.isAnonymous())
			return openRecordFailure(source, target, path + ".", classIdentity);
		final sourceIdentity = source.getNominalIdentity();
		final targetIdentity = target.getNominalIdentity();
		if (sourceIdentity != null
			&& sourceIdentity.getCanonicalName() == "Array"
			&& targetIdentity != null
			&& targetIdentity.getCanonicalName() == "Array"
			&& source.getTypeArguments().length == 1
			&& target.getTypeArguments().length == 1) {
			// `[]`: the field stores the Array object itself, and the literal has no element yet.
			final element = source.getTypeArguments()[0];
			return element.isUnknown() ? null : openValueFailure(element, target.getTypeArguments()[0], path + "[]", classIdentity);
		}
		return openFieldMessage(path, target);
	}

	/** Whether a value of `type` keeps its own `Obj.t` in a record field. */
	function storesReference(type:TyType, classIdentity:Null<TyType->Bool>):Bool {
		if (type.hasUnknownComponent() || type.isDynamic() || type.isFunction())
			return false;
		if (type.isNullable()) {
			final inner = TyAliasExpansion.reveal(type.unwrapNull());
			// Null<Int>, Null<Float>, and Null<Bool> use their own nullable carriers.
			return inner.isPrimitive() ? inner.getDisplay() == "String" : storesReference(inner, classIdentity);
		}
		if (type.isPrimitive())
			return type.getDisplay() == "String";
		if (type.isAnonymous())
			return true;
		final identity = type.getNominalIdentity();
		if (identity == null)
			return false;
		if (identity.getCanonicalName() == "Array" || owners.exists(identity.getCanonicalName()))
			return true;
		return classIdentity != null && classIdentity(type);
	}

	static function openFieldMessage(path:String, destination:TyType):String
		return "OCaml record enum argument cannot store open field `"
			+ path
			+ "` as "
			+ destination.getDisplay()
			+ ": an open part needs a reference destination (Array, structure, class, enum, String, or a nullable reference)";

	/**
		A constructor pattern may name an unrepresentable payload only with `_`: binding or
		testing it needs a value no emitted code can build. `arguments` are the pattern's own
		payload patterns, in declaration order.
	**/
	public function requireBindable(selected:TypedNamedPattern, arguments:Array<HxSwitchPattern>):Void {
		switch selected.getKind() {
			case Constructor(identity, _, index, _):
				final owner = owners.get(identity.getCanonicalName());
				if (owner == null || index < 0 || index >= owner.constructors.length)
					return;
				final payloads = owner.constructors[index].payloads;
				for (position in 0...arguments.length) {
					if (position >= payloads.length)
						break;
					final failure = Stage3OcamlEnumPlan.unrepresentable(payloads[position].storage);
					if (failure != null && !arguments[position].match(PWildcard))
						throw failure;
					if (!arguments[position].match(PWildcard))
						checkFunctionOptionalParameters(payloads[position].storage);
				}
			case _:
		}
	}

	/** Produce one enum module; ordinary classes continue through their own emitter. */
	public function render(projection:TypedBackendClassProjection):Null<String> {
		if (HxClassDecl.getEnumDeclaration(projection.getDeclaration()) == null)
			return null;
		final owner = byDeclaration.get(projection.getDeclaration());
		if (owner == null)
			throw "OCaml enum module is missing its request-owned declaration";
		final out = ["(* Generated from the exact typed enum declaration. *)", "type t ="];
		if (owner.constructors.length == 0)
			out.push("  |");
		for (constructor in owner.constructors) {
			final types = payloadTypes(constructor);
			out.push("  | Constructor_" + constructor.index + (types.length == 0 ? "" : " of " + types.join(" * ")));
		}
		var immediateTag = 0;
		var blockTag = 0;
		for (constructor in owner.constructors) {
			final types = payloadTypes(constructor);
			final args = [for (index in 0...types.length) "arg" + index];
			final parameters = [for (index in 0...types.length) "(" + args[index] + " : " + types[index] + ")"];
			final payload = args.copy();
			// Keep each payload construction fresh, including all-constant arguments.
			if (payload.length > 0)
				payload[0] = "Stdlib.Sys.opaque_identity " + payload[0];
			final variant = "Constructor_" + constructor.index + (payload.length == 0 ? "" : " (" + payload.join(", ") + ")");
			out.push("let " + constructor.targetName + " " + parameters.join(" ") + " : Obj.t = HxEnum.box_if_needed " + quote(owner.runtimeName)
				+ " (Obj.repr (" + variant + "))");
			final layout = types.length == 0 ? "HxType.EnumImmediate " + immediateTag++ : "HxType.EnumBlock " + blockTag++;
			out.push("let () = HxType.register_enum_ctor_layout " + quote(owner.runtimeName) + " " + quote(constructor.name) + " " + constructor.index
				+ " (" + layout + ")");
			// A Bool payload is a raw OCaml bool; tell enum text which positions hold one.
			final bools = [
				for (index in 0...constructor.payloads.length)
					if (isBoolPayload(constructor.payloads[index].storage)) Std.string(index)
			];
			if (bools.length > 0)
				out.push("let () = HxDynamic.register_enum_bool_arguments " + quote(owner.runtimeName) + " " + quote(constructor.name) + " ["
					+ bools.join("; ") + "]");
		}
		out.push("let () = ignore (HxType.enum_ " + quote(owner.runtimeName) + ")");
		return out.join("\n") + "\n";
	}

	/**
		Validate the selected constructor, then evaluate its arguments once in Haxe
		order. Native variants need every payload slot, so omitted optional arguments
		receive null. Nested lets preserve Haxe's argument evaluation order.
		The active executable supplies each Dynamic operand's retained source type
		and each record or array operand's source and expected destination. The exact
		constructor plan owns the destination and selects the conversion.
	**/
	public function call(selected:TypedExactEnumConstructorCall, emit:HxExpr->String, names:Stage3OcamlLocalNames,
			argumentFacts:HxExpr->Null<TypedBackendCallArgument>, ?classIdentity:TyType->Bool):String {
		final owner = owners.get(selected.owner);
		if (owner == null || owner.moduleIdentity != selected.modulePath)
			throw "OCaml enum call has no exact program owner: " + selected.owner;
		for (constructor in owner.constructors) {
			if (constructor.name != selected.constructor)
				continue;
			if (constructor.payloads.length == 0)
				throw "OCaml enum call selected a singleton field";
			if (constructor.declaration != selected.declaration || selected.arguments.length > constructor.payloads.length)
				throw "OCaml enum call disagrees with its exact constructor declaration";
			for (payload in constructor.payloads) {
				final failure = Stage3OcamlEnumPlan.unrepresentable(payload.storage);
				if (failure != null)
					throw failure;
				checkFunctionOptionalParameters(payload.storage);
			}
			final operands = selected.arguments.copy();
			while (operands.length < constructor.payloads.length) {
				if (!constructor.payloads[operands.length].optional)
					throw "OCaml enum call disagrees with its exact constructor declaration";
				operands.push(ENull);
			}
			final callId = nextCall++;
			final args = [
				for (index in 0...operands.length)
					names.internalName("__hx_enum_arg_" + callId + "_" + index)
			];
			final bindings = [
				for (index in 0...args.length) {
					final rendered = emit(operands[index]);
					final stored = switch (constructor.payloads[index].storage) {
						case AppliedClass(storageType), NullableValue(AppliedClass(storageType)):
							if (index < selected.arguments.length && !operands[index].match(ENull)) {
								final fact = argumentFacts(operands[index]);
								if (fact == null
									|| fact.expression != operands[index]
									|| fact.expectedType == null
									|| !TyAliasEquivalence.equivalentTypes(TyAliasExpansion.revealNonNullable(fact.expectedType), storageType)
									|| !TyAliasEquivalence.equivalentTypes(TyAliasExpansion.revealNonNullable(fact.type), storageType))
									throw "OCaml class enum argument requires its exact typed instance and destination";
							}
							// Preserve the original class instance, including its mutable fields.
							"Obj.repr (" + rendered + ")";
						case ArrayValue(storageType), NullableValue(ArrayValue(storageType)):
							if (index >= selected.arguments.length || operands[index].match(ENull)) {
								"Obj.repr (" + rendered + ")";
							} else {
								final fact = argumentFacts(operands[index]);
								if (fact == null
									|| fact.expression != operands[index]
									|| fact.expectedType == null
									|| fact.type.hasUnknownComponent()
									|| !TyAliasEquivalence.equivalentTypes(TyAliasExpansion.revealNonNullable(fact.expectedType), storageType)
									|| !compatibleArrayStorage(TyAliasExpansion.revealNonNullable(fact.type), storageType, []))
									throw "OCaml array enum argument requires its exact typed array operand and destination";
								// Box the existing array object, not its elements. Matching the
								// complete storage type or a structurally compatible HxAnon record
								// element preserves their selected representation without copying.
								"Obj.repr (" + rendered + ")";
							}
						case AnonymousRecord(key), NullableValue(AnonymousRecord(key)):
							if (index >= selected.arguments.length || operands[index].match(ENull)) {
								"Obj.repr (" + rendered + ")";
							} else {
								final fact = argumentFacts(operands[index]);
								final source = fact == null ? null : TyAliasExpansion.revealNonNullable(fact.type);
								if (fact == null
									|| fact.expression != operands[index]
									|| fact.expectedType == null
									|| TyAliasExpansion.revealNonNullable(fact.expectedType).getSemanticKey() != key
									|| (!source.isAnonymous() && !source.isDynamic() && !source.isNullLiteral()))
									throw "OCaml record enum argument requires its exact typed record operand and destination";
								if (source.isNullLiteral() || source.isDynamic()) {
									// Dynamic and null operands already carry Obj.t (an HxAnon record
									// or hx_null), matching the AnonymousRecord payload carrier without
									// rebuilding (e.g. `var ct = tupleMap[arity]; TPath(ct)`).
									"Obj.repr (" + rendered + ")";
								} else {
									// An open literal (`{args: [], ret: null}`) keeps its parts as stored; see openRecordFailure.
									if (fact.type.hasUnknownComponent()) {
										final failure = openRecordFailure(source, TyAliasExpansion.revealNonNullable(fact.expectedType), "", classIdentity);
										if (failure != null)
											throw failure;
									}
									// The typed object owner already stores fields, including Bool,
									// inside this carrier. Preserve the object instead of rebuilding it.
									rendered;
								}
							}
						case FunctionValue(expectedFn), NullableValue(FunctionValue(expectedFn)):
							if (index >= selected.arguments.length || operands[index].match(ENull)) {
								"Obj.repr (" + rendered + ")";
							} else {
								final fact = argumentFacts(operands[index]);
								if (fact == null
									|| fact.expression != operands[index]
									|| fact.expectedType == null
									|| !TyAliasEquivalence.equivalentTypes(TyAliasExpansion.revealNonNullable(fact.expectedType), expectedFn)
									|| fact.type.hasUnknownComponent())
									throw "OCaml function enum argument requires its exact typed operand and destination";
								Stage3OcamlEnumFunctions.adaptArgument(expectedFn, fact.type, rendered, names, runtimeName, renderType);
							}
						case DynamicValue, NullableValue(DynamicValue):
							// Literal or omitted null has one runtime carrier. Other values
							// need their source type so Bool cannot become integer 0 or 1.
							if (index >= selected.arguments.length || operands[index].match(ENull)) {
								"Obj.repr (" + rendered + ")";
							} else {
								final fact = argumentFacts(operands[index]);
								if (fact == null || fact.expression != operands[index] || fact.type.hasUnknownComponent())
									throw "OCaml Dynamic enum argument requires its exact typed operand";
								// The selected constructor owns the destination. The operand
								// record supplies only its source carrier for this conversion.
								final carrier = fact.type.getSemanticKey() == "primitive:Bool" ? OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ExactBool : fact.type.isDynamic() ? OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.DynamicValue : OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ConcreteValue;
								OcamlDynamicOperatorLowering.callArgument("Dynamic", carrier, rendered);
							}
						case NativeFloat:
							// Check ENull first: every parsed `null` literal shares one enum value,
							// so expression-identity lookup must not run on a bare `null` operand.
							if (operands[index].match(ENull)) {
								Stage3OcamlNullablePrimitive.nullLiteralArgument("primitive:Float");
							} else {
								final fact = argumentFacts(operands[index]);
								if (fact == null || fact.expression != operands[index] || fact.type.hasUnknownComponent())
									throw "OCaml Float enum argument requires its exact typed operand";
								final source = TyAliasExpansion.reveal(fact.type);
								final floatType = TyType.fromHintText("Float");
								if (source.isNullLiteral()) {
									"(ignore (" + rendered + "); " + Stage3OcamlNullablePrimitive.nullLiteralArgument("primitive:Float") + ")";
								} else if (source.isDynamic()) {
									"HxDynamic.floatValue (" + rendered + ")";
								} else if (Stage3OcamlNumericWidening.convertsToFloat(fact.type, floatType)) {
									Stage3OcamlNumericWidening.toFloatDestination(fact.type, floatType, rendered);
								} else if (source.getSemanticKey() == floatType.getSemanticKey()) {
									rendered;
								} else {
									throw "OCaml Float enum argument requires a numeric or Dynamic operand: " + fact.type.getDisplay();
								}
							}
						case NullableValue(NativeFloat):
							// Omitted optional arguments and literal null store the canonical
							// null sentinel (`Obj.t`). Numeric and Dynamic operands normalize
							// into the nullable Float carrier (`hx_null` or a boxed OCaml
							// `float`) so later unwraps never read a raw immediate integer.
							if (index >= selected.arguments.length || operands[index].match(ENull)) {
								"Obj.repr (" + rendered + ")";
							} else {
								final fact = argumentFacts(operands[index]);
								if (fact == null || fact.expression != operands[index] || fact.type.hasUnknownComponent())
									throw "OCaml Null<Float> enum argument requires its exact typed operand";
								final source = TyAliasExpansion.reveal(fact.type);
								if (source.isNullLiteral()) {
									"Obj.repr (" + rendered + ")";
								} else if (source.isDynamic()) {final bound = names.internalName("__hx_enum_dyn_float_" + callId + "_" + index);
									"(let "
									+ bound
									+ " = ("
									+ rendered
									+ ") in if HxRuntime.is_null "
									+ bound
									+ " then "
									+ bound
									+ " else Obj.repr (HxDynamic.floatValue "
									+ bound
									+ "))";
								} else if (source.isUnresolved() || source.isTypeParameter()) {
									throw "OCaml Null<Float> enum argument requires a concrete numeric or Dynamic operand: " + fact.type.getDisplay();
								} else {
									Stage3OcamlNullablePrimitive.store(fact.type, "primitive:Float", rendered);
								}
							}
						// Obj.repr preserves the null sentinel and already-boxed values.
						// It also gives a concrete primitive the declared Obj.t storage type.
						case NullableValue(_): "Obj.repr (" + rendered + ")";
						case _: rendered;
					};
					"let " + args[index] + " = (" + stored + ") in ";
				}
			];
			return "(" + bindings.join("") + owner.outputModule + "." + constructor.targetName + " " + args.join(" ") + ")";
		}
		throw "OCaml enum call selected an absent constructor: " + selected.constructor;
	}
}
