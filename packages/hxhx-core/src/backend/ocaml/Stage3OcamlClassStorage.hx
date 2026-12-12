package backend.ocaml;

/**
	Select field storage for ordinary generated classes in one native request.
	Only classes emitted by this request use HxAnon field storage. Externs, enums,
	interfaces, and modules supplied by the native runtime remain under their
	existing representation owners. A declared field named length therefore
	remains an ordinary field without changing String, Array, or Bytes operations.
	Abstracts have no storage of their own: an abstract value is its backing value.
	Their constructors are registered with `abstracts` instead.
**/
class Stage3OcamlClassStorage {
	// Every exact class declaration can describe ancestry. Only admitted generated
	// declarations below may select object storage or typed-catch representations.
	final ancestry:Map<String, TypedBackendClassSemanticFacts> = [];
	// The nominal kind of every declaration in this request, including
	// runtime-provided and extern ones, for static default selection.
	final nominalKinds:Map<String, TypedBackendClassSemanticFacts.TypedBackendNominalKind> = [];
	final nominals:Map<String, TypedBackendClassSemanticFacts> = [];
	final owners:Map<String, TypedBackendClassSemanticFacts> = [];
	final projections:Map<String, TypedBackendClassProjection> = [];
	final modules:Map<String, String> = [];
	final initializers:Map<String, Stage3OcamlInstanceInitializers> = [];

	/** Interface method tables for the same classes, selected from the same typed facts. */
	public final interfaces = new Stage3OcamlInterfaceDispatch();

	/** `toString()` adapters for the same classes, selected from the same typed facts. */
	public final stringifiers = new Stage3OcamlClassStringifiers();

	/** Call arguments that were wrapped for a `haxe.Constraints.Function` parameter. */
	public final adaptedFunctionArguments = new Array<HxExpr>();

	/** Generated abstracts whose constructor builds the backing value with `this = value`. */
	public final abstracts = new Stage3OcamlAbstractConstructors();

	/** Overridden-method dispatchers and `super` targets for the same classes. */
	public final virtuals = new Stage3OcamlVirtualDispatch();

	/** Mutable static field cells for the same request, selected before any module is emitted. */
	public final statics = new Stage3OcamlStaticStorage();

	final abstractBackings:Map<String, TyType> = [];

	public function new() {}

	/**
		Retain parent declarations even when another provider owns their representation.
		The emitter supplies its actual runtime-module selection; that selection controls
		storage and catch admission separately from the exact ancestry metadata.
	 */
	public function add(projection:TypedBackendClassProjection, runtimeProvided:Bool, ?outputModule:String):Void {
		final facts = projection.requireSemanticFacts();
		nominalKinds.set(facts.getClassIdentity(), facts.getNominalKind());
		switch facts.getNominalKind() {
			case AbstractValue(underlying):
				// An enum abstract's values do not use its backing type's carrier here.
				if (HxClassDecl.getMetadata(projection.getDeclaration()).indexOf("__hxhx_enum_abstract") < 0)
					abstractBackings.set(facts.getClassIdentity(), underlying);
				if (!runtimeProvided && !facts.getIsExtern() && outputModule != null)
					abstracts.add({
						projection: projection,
						identity: facts.getClassIdentity(),
						underlying: underlying,
						module: outputModule
					});
				return;
			case _:
		}
		if (!facts.getNominalKind().match(ClassInstance))
			return;
		// `@:genericBuild` declarations are compile-time macro templates (`KGenericBuild`), never
		// runtime classes with field storage or reflection identities; only their expanded targets emit.
		if (TyGenericBuildRequest.TyGenericBuildHelper.extractMetadataExpr(HxClassDecl.getMetadata(projection.getDeclaration())) != null)
			return;
		final identity = facts.getClassIdentity();
		if (ancestry.exists(identity))
			throw "native class storage owner registered twice: " + identity;
		ancestry.set(identity, facts);
		if (outputModule != null) {
			statics.add(facts, runtimeProvided, outputModule);
			interfaces.add(facts, !runtimeProvided, outputModule);
			virtuals.add(facts, !runtimeProvided, outputModule);
			stringifiers.add(facts, !runtimeProvided, outputModule);
		}
		if (runtimeProvided || facts.getIsExtern())
			return;
		if (facts.getIsInterface()) {
			nominals.set(identity, facts);
			return;
		}
		final fields = new Array<TypedBackendFieldInitializerProjection>();
		for (declaration in HxClassDecl.getFields(projection.getDeclaration()))
			if (!HxFieldDecl.getIsStatic(declaration) && HxFieldDecl.getInit(declaration) != null) {
				final matches = projection.getFieldInitializers().filter(value -> value.getDeclaration() == declaration);
				if (matches.length != 1 || !facts.requireField(matches[0].getField()).hasStorage)
					throw "native instance initialization requires its exact stored field";
				fields.push(matches[0]);
			}
		final initializer = new Stage3OcamlInstanceInitializers({projection: projection, owner: identity, fields: fields});
		nominals.set(identity, facts);
		owners.set(identity, facts);
		projections.set(identity, projection);
		initializers.set(identity, initializer);
		if (outputModule != null)
			modules.set(identity, outputModule);
	}

	/** The module this request emits for an admitted generated class, or null when another owner supplies the class. */
	public function outputModule(type:TyType):Null<String> {
		final identity = type.unwrapNull().getNominalIdentity();
		return identity == null ? null : modules.get(identity.getCanonicalName());
	}

	/** The module this request emits for `haxe.Exception`, or null when the program has none and no value can be wrapped by it. */
	public function exceptionModule():Null<String>
		return modules.get("haxe.Exception");

	/** The nominal kind recorded for a declaration in this request, or null when unknown. */
	public function nominalKind(identity:String):Null<TypedBackendClassSemanticFacts.TypedBackendNominalKind>
		return nominalKinds.get(identity);

	/** Whether this request emits `identity` as a generated class or interface (excluding externs and runtime modules). */
	public function hasGeneratedNominal(identity:String):Bool
		return nominals.exists(identity);

	/** Whether this request emits `identity` as a concrete generated class (excluding interfaces, externs, and runtime modules). */
	public function hasGeneratedClass(identity:String):Bool
		return owners.exists(identity);

	/** Follow non-enum abstracts to the type that holds their values at run time. */
	public function backingType(type:TyType):TyType {
		final seen:Map<String, Bool> = [];
		var current = type;
		while (true) {
			final identity = current.getNominalIdentity();
			final name = identity == null ? null : identity.getCanonicalName();
			if (name == null || !abstractBackings.exists(name) || seen.exists(name))
				return current;
			seen.set(name, true);
			current = TyAliasExpansion.revealNonNullable(abstractBackings.get(name));
		}
	}

	/** Runtime catch names come from admitted declarations, never aliases or printed type hints. */
	public function nominalName(type:TyType):Null<String> {
		final identity = type.unwrapNull().getNominalIdentity();
		final facts = identity == null ? null : nominals.get(identity.getCanonicalName());
		return facts == null ? null : facts.requirePublicReflectionName();
	}

	/** Register Haxe-selected ancestry before this class runs any static initializer. */
	public function classRegistration(projection:TypedBackendClassProjection, quote:String->String):Null<String> {
		final identity = projection.requireSemanticFacts().getClassIdentity();
		if (!owners.exists(identity))
			return null;
		if (projections.get(identity) != projection)
			throw "native class registration requires its exact class projection";
		final names = new Array<String>();
		final visited:Map<String, Bool> = [];
		final visiting:Map<String, Bool> = [];
		function visit(owner:String):Void {
			if (visiting.exists(owner))
				throw "native class registration has cyclic ancestry: " + owner;
			if (visited.exists(owner))
				return;
			final facts = ancestry.get(owner);
			if (facts == null)
				throw "native class registration lacks exact ancestor facts: " + owner;
			visiting.set(owner, true);
			names.push(facts.requirePublicReflectionName());
			final parent = facts.getSuperClassIdentity();
			if (parent != null)
				visit(parent);
			for (type in facts.getInterfaceTypes())
				visit(type.getNominalIdentity().getCanonicalName());
			visiting.remove(owner);
			visited.set(owner, true);
		}
		visit(identity);
		final registration = [
			"let () = HxType.register_class_tags " + quote(names[0]) + " [" + names.map(quote).join("; ") + "]"
		];
		return registration.concat(reflectionRegistration(identity, quote)).join("\n");
	}

	/**
		Register what `Type.getInstanceFields`, `Type.getSuperClass`, and
		`Reflect` need before the class's functions exist. Instance fields are
		the stored fields and the instance methods of the class and its
		superclasses; properties without storage are not fields, as in Haxe.
		The method binders follow later, in `reflectionMethodTable`.
	 */
	function reflectionRegistration(identity:String, quote:String->String):Array<String> {
		final fields = new Array<String>();
		final seen:Map<String, Bool> = [];
		final visited:Map<String, Bool> = [];
		var owner:Null<String> = identity;
		while (owner != null) {
			if (visited.exists(owner))
				throw "native class registration has cyclic ancestry: " + owner;
			visited.set(owner, true);
			final facts = ancestry.get(owner);
			if (facts == null)
				throw "native class registration lacks exact ancestor facts: " + owner;
			for (field in facts.copyFields())
				if (!field.isStatic && field.hasStorage && !seen.exists(field.name)) {
					seen.set(field.name, true);
					fields.push(field.name);
				}
			for (method in facts.copyMethods())
				if (!method.isStatic && method.name != "new" && !seen.exists(method.name)) {
					seen.set(method.name, true);
					fields.push(method.name);
				}
			owner = facts.getSuperClassIdentity();
		}
		final facts = ancestry.get(identity);
		final name = quote(facts.requirePublicReflectionName());
		final list = (values:Array<String>) -> "[" + values.map(quote).join("; ") + "]";
		final result = ["let () = HxType.register_class_instance_fields " + name + " " + list(fields)];
		final parent = facts.getSuperClassIdentity();
		if (parent != null)
			result.push("let () = HxType.register_class_super "
				+ name
				+ " (HxType.class_ "
				+ quote(ancestry.get(parent).requirePublicReflectionName())
				+ ")");
		return result;
	}

	/**
		The OCaml statement that registers this class's reflection method
		binders, or null when the class has no bindable instance method. It runs
		after the class's functions are defined.

		Each binder receives an instance and returns the method bound to it,
		with the same calling convention as a Stage3 method value: a method
		without parameters becomes `fun () -> method receiver`, and any other
		method is partially applied to the receiver. The nearest declaration
		wins, so an override replaces its parent. A `dynamic` method, a method
		without a body, and a method of a class whose functions Stage3 does not
		generate get no binder; `Reflect.field` then returns null for it.
	 */
	public function reflectionMethodTable(projection:TypedBackendClassProjection, currentModule:String, ident:(String, String) -> String,
			quote:String->String):Null<String> {
		final identity = projection.requireSemanticFacts().getClassIdentity();
		if (!owners.exists(identity))
			return null;
		final binders = new Array<String>();
		final seen:Map<String, Bool> = [];
		final visited:Map<String, Bool> = [];
		var owner:Null<String> = identity;
		while (owner != null) {
			if (visited.exists(owner))
				throw "native class registration has cyclic ancestry: " + owner;
			visited.set(owner, true);
			final facts = ancestry.get(owner);
			if (facts == null)
				throw "native class registration lacks exact ancestor facts: " + owner;
			final module = modules.get(owner);
			for (method in facts.copyMethods()) {
				if (method.isStatic || method.name == "new" || seen.exists(method.name))
					continue;
				seen.set(method.name, true);
				if (module == null || !owners.exists(owner) || method.isDynamic || !method.hasBody)
					continue;
				final name = ident(module, method.name);
				final reference = module == currentModule ? name : module + "." + name;
				final receiver = "(Obj.obj __hx_reflect_receiver)";
				final bound = method.arguments.length == 0 ? "fun () -> " + reference + " " + receiver : reference + " " + receiver;
				binders.push("(" + quote(method.name) + ", fun __hx_reflect_receiver -> Obj.repr (" + bound + "))");
			}
			owner = facts.getSuperClassIdentity();
		}
		if (binders.length == 0)
			return null;
		return "let () = HxReflect.register_instance_methods "
			+ quote(owners.get(identity).requirePublicReflectionName())
			+ " ["
			+ binders.join("; ")
			+ "]";
	}

	/** Whether this class is an interface whose bodiless methods become runtime dispatchers. */
	public function dispatchesInterfaceMethods(projection:TypedBackendClassProjection):Bool
		return projection.hasSemanticFacts() && interfaces.ownsInterfaceMethod(projection.requireSemanticFacts().getClassIdentity());

	/**
		The dispatcher definition (`and name ... = ...`) that follows an overridden
		method's direct function, or null when no subclass overrides the method.
		`head` and `resultType` are the method's own OCaml parameters and result.
	**/
	public function virtualDispatcher(projection:TypedBackendClassProjection, method:String, input:{
		name:String,
		head:String,
		resultType:String,
		arguments:Array<String>,
		quote:String->String
	}):Null<String> {
		if (!projection.hasSemanticFacts() || !virtuals.dispatches(projection.requireSemanticFacts().getClassIdentity(), method))
			return null;
		// The same body as an interface method's dispatcher: look up the receiver's class.
		return "and "
			+ input.name
			+ " "
			+ input.head
			+ " : "
			+ input.resultType
			+ " = "
			+ interfaces.dispatcherBody(method, input.arguments, input.resultType, input.quote);
	}

	/** The virtual and interface method table this class registers after its functions, or null. */
	public function methodTable(projection:TypedBackendClassProjection, currentModule:String, ident:(String, String) -> String,
			quote:String->String):Null<String> {
		if (!projection.hasSemanticFacts())
			return null;
		final facts = projection.requireSemanticFacts();
		final tables = [
			virtuals.registration(facts, interfaces.entries(facts), currentModule, ident, quote),
			Stage3OcamlDynamicMethods.registration(facts, virtuals, backingType, currentModule, ident, quote)
		].filter(table -> table != null);
		return tables.length == 0 ? null : tables.join("\n");
	}

	/** The statement that registers this class's `toString()` adapter for runtime string conversion, or null. */
	public function stringifierRegistration(projection:TypedBackendClassProjection, currentModule:String, ident:(String, String) -> String,
			quote:String->String):Null<String>
		return projection.hasSemanticFacts() ? stringifiers.registration(projection.requireSemanticFacts(), currentModule, ident, quote) : null;

	/**
		The checked declared type of the static field `name` of this class, or
		null when the class has no typed facts for it. Stage3 uses it to choose
		the default of a static field without an initializer.
	**/
	public function staticDefault(projection:TypedBackendClassProjection, name:String):String
		return Stage3OcamlStaticDefault.value(staticFieldType(projection, name), identity -> nominalKinds.get(identity));

	public function staticFieldType(projection:TypedBackendClassProjection, name:String):Null<TyType> {
		if (projection == null || !projection.hasSemanticFacts())
			return null;
		for (field in projection.requireSemanticFacts().copyFields())
			if (field.isStatic && field.name == name)
				return field.semanticType;
		return null;
	}

	/** Return field execution only for the exact emitted class that owns it. */
	public function instanceInitializers(projection:TypedBackendClassProjection):Null<Stage3OcamlInstanceInitializers> {
		final plan = initializers.get(projection.requireSemanticFacts().getClassIdentity());
		if (plan != null)
			plan.assertOwner(projection);
		return plan != null && plan.hasFields() ? plan : null;
	}

	/** Retain child-to-parent forwarding, then initialize the selected constructor's own fields. */
	function initializerOwners(application:TypedConstructorApplication):Array<String> {
		return [
			for (type in application.getForwardedTypes().concat([application.getOwnerType()]))
				type.getNominalIdentity().getCanonicalName()
		];
	}

	/** Local dependency ordering must include generated field helpers used by an exact construction. */
	public function constructorDependencies(catalog:TypedBackendConstructorCatalog, currentModule:String):Array<String> {
		final result = new Array<String>();
		for (occurrence in catalog.getEntries()) {
			if (!ownsConstruction(occurrence))
				continue;
			final application = occurrence.requireApplication();
			if (modules.get(application.getDeclaration().getOwner().getCanonicalName()) == currentModule && result.indexOf("new") < 0)
				result.push("new");
			for (owner in initializerOwners(application)) {
				final plan = initializers.get(owner);
				if (plan != null && plan.hasFields() && modules.get(owner) == currentModule && result.indexOf(plan.getName()) < 0)
					result.push(plan.getName());
			}
		}
		return result;
	}

	/** Only a class emitted by this request may use ordinary object construction. */
	public function ownsConstruction(occurrence:TypedBackendConstructorOccurrence):Bool {
		occurrence.assertCurrent();
		final identity = occurrence.getConstructedType().getNominalIdentity();
		return identity != null && owners.exists(identity.getCanonicalName());
	}

	/** A checked spread passes its original array value, not the source-only spread marker. */
	public function argumentValues(occurrence:TypedBackendConstructorOccurrence):Array<HxExpr>
		return Stage3OcamlConstructorArguments.values(occurrence);

	/**
		Invoke the exact selected constructor after evaluating each source operand once.
		Parent calls reuse this_ and never allocate another object. Field initialization
		remains owned by the declaration; argument positions do not define field values.
	 */
	public function construct(input:{
		occurrence:TypedBackendConstructorOccurrence,
		currentModule:String,
		names:Stage3OcamlLocalNames,
		emitArgument:(expression:HxExpr, actual:TyType, expected:TyType, expectedIsOptional:Bool) -> String,
		quote:String->String
	}):Null<String> {
		final occurrence = input.occurrence;
		if (!ownsConstruction(occurrence))
			return null;
		if (input.names == null)
			throw "native construction requires its exact local naming owner";
		final application = occurrence.requireApplication();
		final declaration = application.getDeclaration();
		final owner = declaration.getOwner().getCanonicalName();
		final projection = projections.get(owner);
		final module = modules.get(owner);
		if (projection == null || module == null)
			throw "native constructor provider was not emitted: " + owner;
		final methods = projection.getFunctions().filter(fn -> fn.requireSemanticDeclaration() == declaration);
		if (methods.length != 1)
			throw "native constructor requires its exact declaration";
		final arguments = new Stage3OcamlConstructorArguments({
			occurrence: occurrence,
			constructor: methods[0],
			names: input.names,
			emitArgument: input.emitArgument
		});
		final parameters = arguments.parameters;
		final object = occurrence.getIsSuperCall() ? "this_" : input.names.internalName("__hx_obj");
		final callee = module == input.currentModule ? "new_" : module + ".new_";
		final call = callee + " (" + object + ")" + parameters.map(parameter -> " (" + parameter + ")").join("");
		var result = occurrence.getIsSuperCall() ? call : "ignore (" + call + "); " + object;
		final initialize = new Array<String>();
		for (owner in initializerOwners(application)) {
			final plan = initializers.get(owner);
			if (plan == null)
				throw "native construction lacks initializer owner: " + owner;
			if (plan.hasFields()) {
				final module = modules.get(owner);
				if (module == null)
					throw "native initializer provider was not emitted: " + owner;
				initialize.push((module == input.currentModule ? "" : module + ".") + plan.getName() + " (" + object + "); ");
			}
		}
		result = arguments.evaluateBefore(initialize.join("") + result);
		if (!occurrence.getIsSuperCall()) {
			final fields = new Array<String>();
			var identity:Null<String> = occurrence.getConstructedType().getNominalIdentity().getCanonicalName();
			final visited:Map<String, Bool> = [];
			while (identity != null) {
				if (visited.exists(identity))
					throw "native construction has cyclic class storage";
				visited.set(identity, true);
				final facts = owners.get(identity);
				if (facts == null && identity == "EReg")
					throw "stage3 emitter: EReg is an extern runtime class and cannot be extended natively yet";
				if (facts == null)
					throw "native construction lacks inherited storage: " + identity;
				for (field in facts.copyFields())
					if (!field.isStatic && field.hasStorage)
						fields.push("HxAnon.set (Obj.repr " + object + ") " + input.quote(field.name) + " HxRuntime.hx_null; ");
				identity = facts.getSuperClassIdentity();
			}
			final constructed = owners.get(occurrence.getConstructedType().getNominalIdentity().getCanonicalName());
			result = "let " + object + " = HxAnon.create_with_class (HxType.class_ " + input.quote(constructed.requirePublicReflectionName()) + ") in "
				+ fields.join("") + result;
		}
		return "(" + result + ")";
	}

	/** Class values, opaque core references, anonymous structures, and functions compare by physical identity. */
	public function usesIdentity(type:TyType):Bool {
		final value = TyAliasExpansion.revealNonNullable(type);
		final identity = value.getNominalIdentity();
		return value.isAnonymous()
			|| value.isFunction()
			|| Stage3OcamlReferenceCarrier.isOpaqueCoreReference(value)
			|| (identity != null && owners.exists(identity.getCanonicalName()));
	}

	/** Read the selected declaration once, retaining the occurrence's applied result type. */
	public function read(occurrence:TypedBackendFieldOccurrence, emit:HxExpr->String, receiver:String, quote:String->String):Null<String> {
		final field = occurrence.getField();
		if (field.getIsStatic())
			return null;
		final facts = owners.get(field.getOwner().getCanonicalName());
		if (facts == null)
			return null;
		final selected = facts.requireField(field);
		if (!selected.hasStorage || (selected.propertyGet == "get" && !occurrence.getHasPropertyStorageAccess()))
			throw "native class field read requires lowered stored access: " + selected.canonicalIdentity;
		final object = switch occurrence.getExpression() {
			case EIdent(_) if (occurrence.getReceiver() == ImplicitOwner): receiver;
			case EField(value, _) if (occurrence.getReceiver() == ValueReceiver): emit(value);
			case _: throw "native instance field read lost its receiver";
		};
		return Stage3OcamlObjects.read(occurrence.getType(), "HxAnon.get (Obj.repr (" + object + ")) " + quote(selected.name));
	}
}
