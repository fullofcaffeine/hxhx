package backend.ocaml;

/** One host call retains its selected declaration, projected operands, and checked parameter/argument types. */
private typedef NativeCall = {
	final reference:String;
	final arguments:Array<HxExpr>;
	final parameterTypes:Array<TyType>;
	final argumentTypes:Array<TyType>;
}

/**
	Bind extern static functions to literal OCaml module exports in one request.

	Why
	- Target stdlib overrides (such as `sys.thread.NativeHxThread`, `haxe.io.FPHelper`,
	  and `haxe.NativeStackTrace`) call handwritten OCaml runtime modules directly via
	  `@:native("ModuleName")` on an `extern class`.
	- Without checked OCaml type annotations on the referenced export and checked
	  argument-carrier conversions at call sites, a mismatch (such as passing a raw
	  `bool` into `Obj.t` or a `Null<Float>` into `float`) would silently corrupt memory
	  or leave a partial function behind an erased boundary.

	What
	- Admits fixed static extern signatures whose parameter and return types use
	  `Int`, `Float`, `Bool`, `String`, `Dynamic` (`Obj.t`), fixed non-optional/non-rest
	  function types (`(a -> b)` / `(unit -> unit)`), `Array<T>` over supported elements,
	  and `Void` (return position only).
	- Nullable declarations (`Null<T>`), optional/rest parameters, generic type
	  parameters, and nominal classes stay rejected at admission time.
	- Call-site validation runs during constructor admission before any output files are
	  written, and `renderCall` converts compatible argument carriers while evaluating
	  arguments strictly left-to-right.
 */
class Stage3OcamlExternBindings {
	final classes = new Map<String, TypedBackendClassSemanticFacts>();
	final functions = new haxe.ds.ObjectMap<TypedBackendFunctionProjection, Bool>();
	final initializers = new haxe.ds.ObjectMap<TypedBackendFieldInitializerProjection, Bool>();
	final values:Array<HxExpr> = [];

	public function new(modules:Array<TypedModule>) {
		for (module in modules)
			for (owner in module.getBackendProjection().getClasses()) {
				if (ownsClass(owner)) {
					final facts = owner.requireSemanticFacts();
					classes.set(facts.getClassIdentity(), facts);
				}
			}
		if (!classes.iterator().hasNext())
			return;
		for (module in modules)
			for (owner in module.getBackendProjection().getClasses()) {
				for (fn in owner.getFunctions()) {
					functions.set(fn, true);
					for (entry in fn.requireCaptureCatalog().getCallableExpressions())
						admit(entry, fn, null);
				}
				for (field in owner.getFieldInitializers()) {
					initializers.set(field, true);
					for (entry in field.requireCaptureCatalog().getCallableExpressions())
						admit(entry, null, field);
				}
			}
	}

	/** Scan the already checked callable inventory once; ordinary identifier reads need no repeated body validation. */
	function admit(entry:TypedBackendCallableExpression, fn:Null<TypedBackendFunctionProjection>, field:Null<TypedBackendFieldInitializerProjection>):Void {
		selectCall(entry.expression, fn, field);
		if (entry.source.getTag() == NameRead || entry.source.getTag() == FieldRead) {
			if (reference(entry.source.getDeclaration()) != null) {
				values.push(entry.expression);
				value(entry.expression, fn, field);
			}
		}
	}

	/**
		Ordinary locally typed classes need no host-binding facts. The declaration
		category can exclude them, but only indexed facts can authorize an extern.
		A host-owned class contributes declarations, never executable Haxe stubs.
	 */
	public function ownsClass(owner:TypedBackendClassProjection):Bool {
		if (!HxClassDecl.getIsExtern(owner.getDeclaration()))
			return false;
		final facts = owner.requireSemanticFacts();
		return facts.getIsExtern() && facts.getNativeName() != null && facts.getNativeName().getName() != null;
	}

	/** Names are host identifiers, not arbitrary target source or generated-name aliases. */
	static function moduleName(name:String):String {
		if (name == null || !~/^[A-Z][A-Za-z0-9_']*(\.[A-Z][A-Za-z0-9_']*)*$/.match(name))
			throw "OCaml extern requires a literal module path";
		return name;
	}

	static function memberName(name:String):String {
		if (name == null
			|| name == "_"
			|| !~/^[a-z_][A-Za-z0-9_']*$/.match(name)
			|| reflaxe.ocaml.OcamlNameTools.isOcamlReservedValueName(name))
			throw "OCaml extern requires a literal value name";
		return name;
	}

	static function copySeenWith(seen:Array<String>, entry:String):Array<String> {
		final next = seen.copy();
		next.push(entry);
		return next;
	}

	/**
		Maps a Haxe declaration type to the exact OCaml type annotation used on a
		static `@:native` extern export, or `null` when the type has no fixed ABI here.

		`Dynamic` maps to `Obj.t`, fixed non-optional/non-rest function types map to
		parenthesized OCaml arrow types (using `unit` for zero parameters so
		`(unit -> unit) -> int` stays unambiguous), `Array<T>` maps to `(<elem> HxArray.t)`,
		and `Void` is accepted only in return position (`result == true`).
		Nullable wrappers (`Null<T>`), optional/rest parameters, type parameters,
		recursive typedef cycles (`seen`), and nominal classes return `null` so
		unsupported ABIs fail closed before output files are written.
	**/
	static function nativeType(type:TyType, result:Bool, ?seen:Array<String>):Null<String> {
		final type = TyAliasExpansion.reveal(type);
		if (type.hasUnknownComponent())
			return null;
		if (type.isDynamic())
			return "Obj.t";
		final activeSeen = seen == null ? [] : seen;
		if (type.isFunction()) {
			final key = type.getSemanticKey();
			if (activeSeen.indexOf(key) >= 0)
				return null;
			final nextSeen = copySeenWith(activeSeen, key);
			final parameters = type.getFunctionParameters();
			final parts:Array<String> = [];
			for (parameter in parameters) {
				if (parameter.isOptional || parameter.isRest)
					return null;
				final rendered = nativeType(parameter.type, false, nextSeen);
				if (rendered == null)
					return null;
				parts.push(rendered);
			}
			if (parts.length == 0)
				parts.push("unit");
			final returned = type.getFunctionReturn();
			final renderedReturn = returned == null ? null : nativeType(returned, true, nextSeen);
			if (renderedReturn == null)
				return null;
			parts.push(renderedReturn);
			return "(" + parts.join(" -> ") + ")";
		}
		final nominal = type.getNominalIdentity();
		if (nominal != null && nominal.getCanonicalName() == "Array") {
			final key = type.getSemanticKey();
			if (activeSeen.indexOf(key) >= 0)
				return null;
			final nextSeen = copySeenWith(activeSeen, key);
			final arguments = type.getTypeArguments();
			final element = arguments.length == 1 ? nativeType(arguments[0], false, nextSeen) : null;
			return element == null ? null : "(" + element + " HxArray.t)";
		}
		return switch type.getSemanticKey() {
			case "primitive:Int": "int";
			case "primitive:Float": "float";
			case "primitive:Bool": "bool";
			case "primitive:String": "string";
			case "primitive:Void" if (result): "unit";
			case _: null;
		};
	}

	/** A separately indexed declaration with the same text cannot borrow this program's native export. */
	public function reference(declaration:TyDeclarationInfo):Null<String> {
		if (declaration == null)
			return null;
		final owner = classes.get(declaration.getOwner().getCanonicalName());
		if (owner == null)
			return null;
		final method = owner.requireMethod(declaration);
		final result = nativeType(method.returnSemanticType, true);
		if (!method.isStatic
			|| method.hasBody
			|| method.isDynamic
			|| method.isEnumConstructor
			|| owner.getTypeParameters().length != 0
			|| method.typeParameters.length != 0
			|| result == null)
			throw "OCaml extern requires a supported static native ABI: " + method.canonicalIdentity;
		final signature:Array<String> = [];
		for (argument in method.arguments) {
			final rendered = argument.isOptional || argument.isRest ? null : nativeType(argument.semanticType, false);
			if (rendered == null)
				throw "OCaml extern requires a supported fixed native argument: " + method.canonicalIdentity;
			signature.push(rendered);
		}
		if (signature.length == 0)
			signature.push("unit");
		signature.push(result);
		final renamed = method.nativeName.getName();
		// Let OCaml verify that the real host export implements the declared ABI.
		// Without this annotation, a wrong declaration can leave a partial function
		// where a scalar was promised and still pass a later erased-value boundary.
		return "(" + moduleName(owner.getNativeName().getName()) + "." + memberName(renamed == null ? method.name : renamed) + " : "
			+ signature.join(" -> ") + ")";
	}

	function source(expression:HxExpr, fn:Null<TypedBackendFunctionProjection>, field:Null<TypedBackendFieldInitializerProjection>):Null<TypedExpr> {
		if (field != null) {
			if (!initializers.exists(field))
				throw "OCaml extern has a foreign field initializer";
			return field.findCallableExpression(expression);
		}
		if (fn == null || !functions.exists(fn))
			throw "OCaml extern has a foreign function projection";
		return fn.findCallableExpression(expression);
	}

	static inline function isNullOperand(actual:TyType, expr:HxExpr):Bool {
		return expr.match(ENull) || actual.isNullLiteral();
	}

	static function isNullableBool(actual:TyType, revealed:TyType):Bool {
		return revealed.isNullable() && TyAliasExpansion.revealNonNullable(actual).getSemanticKey() == "primitive:Bool";
	}

	static function isNullableString(actual:TyType, revealed:TyType):Bool {
		return revealed.isNullable() && TyAliasExpansion.revealNonNullable(actual).getSemanticKey() == "primitive:String";
	}

	/**
		Fail-closed pre-output validation for one argument entering a static `@:native`
		extern parameter. Called from `selectCall` during constructor admission so
		unsupported argument carriers are rejected before any output files are written.
	**/
	static function validateArgument(actual:TyType, expected:TyType, expr:HxExpr):Void {
		final a = TyAliasExpansion.reveal(actual);
		final e = TyAliasExpansion.reveal(expected);
		if (e.isDynamic()) {
			if (a.isVoid() || actual.hasUnknownComponent())
				throw "OCaml extern call requires an exact native argument carrier";
			return;
		}
		if (a.getSemanticKey() == e.getSemanticKey() || TyAliasEquivalence.equivalentTypes(actual, expected))
			return;
		switch e.getSemanticKey() {
			case "primitive:Float":
				if (isNullOperand(a, expr) || Stage3OcamlNumericWidening.convertsToFloat(actual, expected) || a.isDynamic())
					return;
				throw "OCaml extern call requires an exact native argument carrier";
			case "primitive:Int":
				if (isNullOperand(a, expr) || Stage3OcamlNullablePrimitive.innerPrimitive(actual) == "primitive:Int" || a.isDynamic())
					return;
				throw "OCaml extern call requires an exact native argument carrier";
			case "primitive:Bool":
				if (isNullOperand(a, expr) || a.isDynamic())
					return;
				throw "OCaml extern call requires an exact native argument carrier";
			case "primitive:String":
				if (isNullOperand(a, expr) || isNullableString(actual, a) || a.isDynamic())
					return;
				throw "OCaml extern call requires an exact native argument carrier";
			case _:
		}
		if (e.isFunction()) {
			if (!a.isFunction()
				|| actual.hasUnknownComponent()
				|| expected.hasUnknownComponent()
				|| TyAssignmentCompatibility.classify(e, a, Unchecked) != Compatible)
				throw "OCaml extern call requires an exact native argument carrier";
			final source = a.getFunctionParameters();
			final target = e.getFunctionParameters();
			if (source.length != target.length)
				throw "OCaml extern call requires an exact native argument carrier";
			for (index in 0...source.length)
				if (source[index].isRest || target[index].isRest || source[index].isOptional || target[index].isOptional)
					throw "OCaml extern call requires an exact native argument carrier";
			// Run the exact callable adapter on a scratch name table so any unsupported
			// parameter or return carrier conversion fails during pre-output admission.
			final probeNames = new Stage3OcamlLocalNames(new TypedBackendLocalCatalog([]), false, name -> name);
			Stage3OcamlCallableConversion.adaptTypes(a, e, "__hx_native_fn_probe", probeNames);
			return;
		}
		throw "OCaml extern call requires an exact native argument carrier";
	}

	static inline function preserveNullEffects(expr:HxExpr, rendered:String, replacement:String):String {
		return expr.match(ENull) ? replacement : "(ignore (" + rendered + "); " + replacement + ")";
	}

	/**
		Converts one already-emitted argument expression into the exact OCaml carrier
		required by the extern parameter `expected`.

		Every branch mirrors `validateArgument`:
		- `Dynamic` (`Obj.t`): maps `null` to `HxRuntime.hx_null` (preserving side effects
		  on non-`ENull` null-typed blocks), boxes `Bool` with `HxRuntime.box_bool`, guards
		  `Null<Bool>` so raw booleans are boxed while `null` and existing boxes pass
		  through, and wraps other values in `Obj.repr`.
		- `Float`/`Int`/`Bool`/`String`: evaluates any non-`ENull` null-typed expression
		  before raising catchable `Null Access` on unboxed primitives or yielding the null
		  `string` sentinel, unwraps nullable primitives (`Null<Float>` / `Null<Int>`),
		  widens `Int` to `Float`, and extracts checked `Dynamic` values.
		- Function types: adapts compatible fixed-arity closures via
		  `Stage3OcamlCallableConversion.adaptTypes`.
	**/
	static function convertArgument(actual:TyType, expected:TyType, expr:HxExpr, rendered:String, names:Stage3OcamlLocalNames):String {
		final a = TyAliasExpansion.reveal(actual);
		final e = TyAliasExpansion.reveal(expected);
		if (e.isDynamic()) {
			if (isNullOperand(a, expr))
				return preserveNullEffects(expr, rendered, "HxRuntime.hx_null");
			if (a.getSemanticKey() == "primitive:Bool")
				return "HxRuntime.box_bool (" + rendered + ")";
			if (isNullableBool(actual, a)) {
				final bound = names.internalName("__hx_native_nullable_bool");
				return "(let " + bound + " = Obj.repr (" + rendered + ") in if HxRuntime.is_null " + bound + " || HxRuntime.is_boxed_bool " + bound
					+ " then " + bound + " else HxRuntime.box_bool (Obj.obj " + bound + "))";
			}
			return "Obj.repr (" + rendered + ")";
		}
		if (a.getSemanticKey() == e.getSemanticKey() || TyAliasEquivalence.equivalentTypes(actual, expected))
			return rendered;
		switch e.getSemanticKey() {
			case "primitive:Float":
				if (isNullOperand(a, expr))
					return preserveNullEffects(expr, rendered, Stage3OcamlNullablePrimitive.nullLiteralArgument("primitive:Float"));
				if (Stage3OcamlNumericWidening.convertsToFloat(actual, expected))
					return Stage3OcamlNumericWidening.toFloatDestination(actual, expected, rendered);
				if (a.isDynamic())
					return "HxDynamic.floatValue (" + rendered + ")";
				throw "OCaml extern call requires an exact native argument carrier";
			case "primitive:Int":
				if (isNullOperand(a, expr))
					return preserveNullEffects(expr, rendered, Stage3OcamlNullablePrimitive.nullLiteralArgument("primitive:Int"));
				if (Stage3OcamlNullablePrimitive.innerPrimitive(actual) == "primitive:Int")
					return Stage3OcamlNullablePrimitive.unwrap("primitive:Int", rendered);
				if (a.isDynamic())
					return Stage3OcamlValueConversion.convert(a, e, rendered, names);
				throw "OCaml extern call requires an exact native argument carrier";
			case "primitive:Bool":
				if (isNullOperand(a, expr))
					return preserveNullEffects(expr, rendered, Stage3OcamlNullablePrimitive.nullLiteralArgument("primitive:Bool"));
				if (a.isDynamic())
					return "HxDynamic.booleanValue (" + rendered + ")";
				throw "OCaml extern call requires an exact native argument carrier";
			case "primitive:String":
				if (isNullOperand(a, expr))
					return preserveNullEffects(expr, rendered, "(Obj.magic HxRuntime.hx_null : string)");
				if (isNullableString(actual, a))
					return rendered;
				if (a.isDynamic())
					return Stage3OcamlValueConversion.convert(a, e, rendered, names);
				throw "OCaml extern call requires an exact native argument carrier";
			case _:
		}
		if (e.isFunction()) {
			final adapted = Stage3OcamlCallableConversion.adaptTypes(a, e, rendered, names);
			return adapted == null ? rendered : adapted;
		}
		throw "OCaml extern call requires an exact native argument carrier";
	}

	function selectCall(expression:HxExpr, fn:Null<TypedBackendFunctionProjection>, field:Null<TypedBackendFieldInitializerProjection>):Null<NativeCall> {
		final call = TypedExactStaticCallSource.decode(expression);
		if (call == null || !classes.exists(call.owner))
			return null;
		final fact = source(expression, fn, field);
		if (fact == null || fact.getTag() != Call)
			throw "OCaml extern requires its exact typed call";
		final children = fact.getExpressions();
		var callee = children[0];
		while (callee.getTag() == Parenthesized || callee.getTag() == CheckType)
			callee = callee.getExpressions()[0];
		final declaration = callee.getDeclaration();
		if (declaration == null
			|| declaration.getIdentity().getCanonicalKey() != call.declaration
			|| declaration.getOwner().getCanonicalName() != call.owner)
			throw "OCaml extern call lost its selected declaration";
		final target = reference(declaration);
		final parameters = declaration.getSignature().getArgs();
		if (call.arguments.length != parameters.length || children.length != parameters.length + 1)
			throw "OCaml extern call requires its fixed argument mapping";
		final argumentTypes = [for (index in 0...parameters.length) children[index + 1].getType()];
		for (index in 0...parameters.length)
			validateArgument(argumentTypes[index], parameters[index], call.arguments[index]);
		return {
			reference: target,
			arguments: call.arguments,
			parameterTypes: parameters,
			argumentTypes: argumentTypes
		};
	}

	/** Bind arguments left to right before OCaml application, whose evaluation order differs from Haxe. */
	public function renderCall(expression:HxExpr, fn:Null<TypedBackendFunctionProjection>, field:Null<TypedBackendFieldInitializerProjection>,
			emit:HxExpr->String, names:Stage3OcamlLocalNames):Null<String> {
		final call = selectCall(expression, fn, field);
		if (call == null)
			return null;
		if (names == null)
			throw "OCaml extern call requires its local naming owner";
		names.requireOwner(field != null ? field.getLocalCatalog() : fn.getLocalCatalog());
		final locals = [
			for (index in 0...call.arguments.length)
				names.internalName("__hx_native_argument_" + index)
		];
		final values = [
			for (index in 0...call.arguments.length)
				convertArgument(call.argumentTypes[index], call.parameterTypes[index], call.arguments[index], emit(call.arguments[index]), names)
		];
		var output = call.reference + (locals.length == 0 ? " ()" : " " + locals.join(" "));
		var index = values.length;
		while (index-- > 0)
			output = "let " + locals[index] + " = (" + values[index] + ") in " + output;
		return "(" + output + ")";
	}

	/** Saved functions use the same export as direct calls; enclosing callback code owns their storage form. */
	public function value(expression:HxExpr, fn:Null<TypedBackendFunctionProjection>, field:Null<TypedBackendFieldInitializerProjection>):Null<String> {
		if (values.indexOf(expression) < 0)
			return null;
		final fact = source(expression, fn, field);
		if (fact == null || (fact.getTag() != NameRead && fact.getTag() != FieldRead))
			throw "OCaml extern value requires its exact typed occurrence";
		return reference(fact.getDeclaration());
	}
}
