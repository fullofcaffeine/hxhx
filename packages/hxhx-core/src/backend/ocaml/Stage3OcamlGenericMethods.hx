package backend.ocaml;

import backend.ocaml.Stage3OcamlGenericShapes.Stage3GenericConversion;
import backend.ocaml.Stage3OcamlGenericShapes.Stage3GenericShape;
import backend.ocaml.Stage3OcamlGenericShapes.Stage3GenericSubstitution;
import reflaxe.ocaml.ast.OcamlASTPrinter;
import reflaxe.ocaml.ast.OcamlExpr;
import reflaxe.ocaml.ast.OcamlGenericCallEmitter.convertArrow;
import reflaxe.ocaml.lowered.OcamlGenericCallConversion.OcamlGenericValueConversion;
import reflaxe.ocaml.lowered.OcamlGenericCallConversion.runtimeHelpers;

private typedef GenericMethod = {
	final functionBody:TypedFunction;
	final declaration:TyDeclarationInfo;
	final declarationSignature:String;
	final bodyRevision:String;
	final owned:Array<String>;
	final signature:Null<Stage3GenericShape>;
	final unsupportedReason:Null<String>;
};

/**
	Keep native generic method bodies, direct calls, captures, and erased
	equality on one representation-sound `Obj.t` ABI.

	Why
	- Generic methods erase their own type parameters (`T` and `Null<T>`) to
	  `Obj.t` inside the emitted OCaml function. Concrete call sites may hold
	  unboxed OCaml `bool`, `Null<Bool>`, `int`, `float`, `Array<T>`
	  (`HxBootArray.t`), generated classes (`List<T>`), enums, anonymous records,
	  closures, or `null` literals.
	- Without boundary adaptation, `Lambda.has([true, false], true)` passes an
	  `HxBootArray.t` into structural `Iterable<A>` (crashing in
	  `HxMethodDispatch.structural_field`), leaves `Bool` unboxed (colliding
	  with `1`/`0`), and compares erased values with OCaml structural `=`
	  (breaking payload enum identity, `NaN != NaN`, and crashing with
	  `compare: functional value` on closure-bearing enums such as `TLazy`).

	What
	- Delegates scalar, `Bool`, `Null<Bool>`, `Dynamic`, and `Float` crossing
	  decisions and runtime helper verification to
	  `reflaxe.ocaml.lowered.OcamlGenericCallConversion` and
	  `reflaxe.ocaml.ast.OcamlGenericCallEmitter.convertArrow`.
	- Extends Stage3 with sound crossings for enums, classes, interfaces,
	  anonymous records, opaque core/runtime refs (`haxe.macro.Expr.Position`,
	  `Class<T>`, `Enum<T>`, `Date`, `EReg`, `StringBuf`, `haxe.io.Bytes`),
	  `Null<Float>`, `null` literals, `Null<T>`, live `HxAnon` array/forwarding
	  `Iterable<T>`/`Iterator<T>` wrappers, and optional parameters (including
	  `using` extension calls and skipped non-trailing optional arguments).
	- Fails closed when `Array<Bool>` / `Array<Null<Bool>>` crosses `Array<T>`,
	  when a `Map` enters `Iterable<T>`, when an optional `Bool` parameter is
	  declared on a generic method, or when a generic method with optional
	  parameters is captured as a function value.
	- Lowers `==` / `!=` involving an erased type parameter to left-to-right
	  ordered `HxRuntime.dynamic_equals`, boxing concrete `Bool`/`Null<Bool>`
	  partners.
**/
class Stage3OcamlGenericMethods {
	final methods:Map<String, GenericMethod> = [];
	final methodNames:Map<String, Bool> = [];
	final identCandidateNames:Map<String, Bool> = [];
	final enums:Null<Stage3OcamlEnums>;
	final classes:Null<Stage3OcamlClassStorage>;
	final printer = new OcamlASTPrinter();
	var nextName = 0;
	var methodCount = 0;

	public function new(modules:Array<TypedModule>, ?enums:Stage3OcamlEnums, ?classes:Stage3OcamlClassStorage) {
		this.enums = enums;
		this.classes = classes;
		for (module in modules)
			for (owner in module.getTypedClasses())
				for (fn in owner.getFunctions()) {
					final declaration = fn.getDeclaration();
					if (declaration == null
						|| declaration.getTypeParameters().length == 0
						|| !declaration.getHasBody()
						|| declaration.getIsExtern())
						continue;
					final signature = declaration.getSignature();
					final effective = Stage3OcamlGenericShapes.effectiveDeclarationTypes(fn, declaration);
					final owned = declaration.getTypeParameterIds().map(parameter -> parameter.getCanonicalKey());
					if (!Stage3OcamlGenericShapes.needsErasedBoundary(effective.returnType, owned)
						&& !Lambda.exists(effective.args, type -> Stage3OcamlGenericShapes.needsErasedBoundary(type, owned)))
						continue;
					final classInfo = Std.downcast(owner.getSemanticInfo(), TyClassInfo);
					final ordinaryOwner = classInfo != null
						&& !classInfo.getIsExtern()
						&& !classInfo.getIsInterface()
						&& classInfo.getTypeParameters().length == 0
						&& !declaration.getIsDynamic()
						&& !signature.getArgRest().contains(true);
					final key = declaration.getIdentity().getCanonicalKey();
					if (methods.exists(key))
						throw "native generic plan received a duplicate declaration";
					final planned = ordinaryOwner ? Stage3OcamlGenericShapes.classifyDeclarationSignature(fn, declaration, enums, classes) : {
						signature: null,
						error: "native generic method requires a supported ordinary signature: " + key
					};
					methodCount++;
					final shortName = signature.getName();
					methodNames.set(shortName, true);
					identCandidateNames.set(shortName, true);
					methods.set(key, {
						functionBody: fn,
						declaration: declaration,
						declarationSignature: TyCallableSignature.fromDeclaration(declaration).getFunctionType().getSemanticKey(),
						bodyRevision: CompilerTypedTreeRevision.functionBody(fn),
						owned: owned,
						signature: planned.signature,
						unsupportedReason: planned.error
					});
				}
		if (methodCount > 0) {
			// Record any local static-import aliases (for example `import Lambda.has as hasItem`)
			// so the negative identifier filter in `render` never skips a legitimate bare-identifier
			// capture while still rejecting unrelated non-local identifiers in O(1).
			for (module in modules) {
				final env = module.getEnv();
				if (env == null)
					continue;
				for (directive in env.getDirectives()) {
					switch HxModuleDirective.getKind(directive) {
						case ImportAlias(alias):
							final path = HxModuleDirective.getPath(directive);
							final dot = path.lastIndexOf(".");
							final member = dot < 0 ? path : path.substr(dot + 1);
							if (methodNames.exists(member))
								identCandidateNames.set(alias, true);
						case _:
					}
				}
			}
		}
	}

	/**
		True when `input` (or `Null<input>`) is a type parameter owned by
		`projection`'s generic method and therefore uses the erased `Obj.t` ABI.
		Another method's same-named `T` is not interchangeable.
	**/
	public function isErased(projection:TypedBackendFunctionProjection, input:TyType):Bool {
		final type = input == null ? null : TyAliasExpansion.revealNonNullable(input);
		if (projection == null || type == null || !type.isTypeParameter())
			return false;
		final declaration = projection.requireSemanticDeclaration();
		final method = declaration == null ? null : methods.get(declaration.getIdentity().getCanonicalKey());
		if (method == null || method.signature == null)
			return false;
		requireOwner(method, declaration);
		if (projection.getBodyRevision() != method.bodyRevision)
			throw "native generic body belongs to a changed typed owner";
		return method.owned.contains(type.getTypeParameterIdentity().getCanonicalKey());
	}

	/**
		Emit left-to-right ordered `HxRuntime.dynamic_equals` (or its negation)
		when at least one side of `==` / `!=` has an erased type parameter.

		Any concrete `Bool` or `Null<Bool>` partner (including non-generic
		abstracts backed by `Bool`) is boxed before entering `dynamic_equals` so
		booleans stay distinct from integer `0`/`1`.
	**/
	public function renderEquality(input:{
		facts:TypedBackendEqualityOccurrence,
		left:String,
		right:String,
		leftStable:Bool,
		rightStable:Bool,
		names:Null<Stage3OcamlLocalNames>
	}):String {
		if (input.names == null)
			throw "native generic equality requires its exact local naming owner";
		final names = input.names;
		function boxOperand(type:TyType, bound:String):String {
			return switch Stage3OcamlGenericShapes.classifyEqualityBool(type, classes) {
				case UnboxedBool:
					"HxRuntime.box_bool (" + bound + ")";
				case NullableBool:
					final temp = freshName(names, "eq_nb");
					"(let "
					+ temp
					+ " = Obj.repr ("
					+ bound
					+ ") in if HxRuntime.is_null "
					+ temp
					+ " then "
					+ temp
					+ " else HxRuntime.box_bool (HxRuntime.unbox_bool_or_obj "
					+ temp
					+ "))";
				case NotBool:
					"Obj.repr (" + bound + ")";
			};
		}
		return Stage3OcamlOrderedOperands.apply(input.left, input.right, input.leftStable, input.rightStable, names, (left, right) -> {
			final equal = "HxRuntime.dynamic_equals ("
				+ boxOperand(input.facts.leftType, left)
				+ ") ("
				+ boxOperand(input.facts.rightType, right)
				+ ")";
			input.facts.equal ? equal : "(not (" + equal + "))";
		});
	}

	static function requireOwner(method:GenericMethod, declaration:TyDeclarationInfo):Void {
		if (method.declaration != declaration
			|| method.declarationSignature != TyCallableSignature.fromDeclaration(declaration).getFunctionType().getSemanticKey())
			throw "native generic use belongs to another declaration";
		method.functionBody.assertParsedBodyCurrent();
		declaration.requireSupportedImplementation();
		if (method.signature == null)
			throw method.unsupportedReason != null ? method.unsupportedReason : "native generic method requires a supported ordinary signature: "
				+ declaration.getIdentity().getCanonicalKey();
	}

	function freshName(names:Stage3OcamlLocalNames, role:String):String
		return names.internalName("__hx_" + role + "_" + nextName++);

	function convert(source:Stage3GenericShape, destination:Stage3GenericShape, value:String, names:Stage3OcamlLocalNames, ?appliedSource:Stage3GenericShape,
			?appliedDestination:Stage3GenericShape):String {
		return switch Stage3OcamlGenericShapes.crossing(source, destination, appliedSource, appliedDestination) {
			case Ok(conversion):
				emitConversion(conversion, value, names);
			case Rejected(reason):
				throw reason;
		};
	}

	function emitSharedConversion(conversion:OcamlGenericValueConversion, value:String, names:Stage3OcamlLocalNames):String {
		if (conversion == Identity)
			return value;
		final helpers = runtimeHelpers(conversion, "native-generic");
		final operand = freshName(names, "generic_value");
		final converted = convertArrow(conversion, EIdent(operand), "native-generic", role -> freshName(names, role), (role, symbol) -> {
			if (!Lambda.exists(helpers, helper -> helper.role == role && helper.symbol == symbol))
				throw "native generic syntax requested an unplanned helper";
			return EIdent(symbol);
		});
		return "(let " + operand + " = (" + value + ") in " + printer.printExpr(converted) + ")";
	}

	/** Require that a helper symbol is authorized by `OcamlGenericCallConversion.runtimeHelpers`. */
	static function requireSharedHelper(conversion:OcamlGenericValueConversion, role:String, expectedSymbol:String):String {
		final helpers = runtimeHelpers(conversion, "native-generic");
		for (helper in helpers)
			if (helper.symbol == expectedSymbol)
				return helper.symbol;
		throw "native generic syntax requested an unplanned helper for " + role + ": " + expectedSymbol;
	}

	function emitConversion(conversion:Stage3GenericConversion, value:String, names:Stage3OcamlLocalNames):String {
		return switch conversion {
			case Shared(Identity):
				value;
			case Shared(BoxNullableBoolean):
				// Stage3 `Null<Bool>` values may have OCaml type `bool`, `'a`, or `Obj.t`,
				// and may already hold a boxed boolean; `Obj.repr` + `unbox_bool_or_obj`
				// makes boxing both OCaml-type-safe and idempotent while preserving `hx_null`.
				final nullSym = requireSharedHelper(BoxNullableBoolean, "null", "HxRuntime.hx_null");
				final boxSym = requireSharedHelper(BoxNullableBoolean, "value", "HxRuntime.box_bool");
				final unboxSym = requireSharedHelper(UnboxBoolean, "idempotent", "HxRuntime.unbox_bool_or_obj");
				final temp = freshName(names, "generic_nb");
				"(let "
				+ temp
				+ " = Obj.repr ("
				+ value
				+ ") in if "
				+ temp
				+ " == "
				+ nullSym
				+ " then "
				+ temp
				+ " else "
				+ boxSym
				+ " ("
				+ unboxSym
				+ " "
				+ temp
				+ "))";
			case Shared(UnboxNullableBoolean):
				// Stage3 consumers compare/store `Null<Bool>` at `bool` or `'a`, so cast
				// the shared `Obj.t` result view after unboxing the boolean tag.
				"(Obj.magic " + emitSharedConversion(UnboxNullableBoolean, value, names) + ")";
			case Shared(shared):
				emitSharedConversion(shared, value, names);
			case CastSameRepresentation:
				"(Obj.magic (" + value + "))";
			case PromoteIntToFloat:
				"(float_of_int (" + value + "))";
			case PromoteAndBoxFloat:
				"(Obj.repr (float_of_int (" + value + ")))";
			case UnwrapNullableInt:
				"(HxRuntime.nullable_int_unwrap (" + value + "))";
			case UnwrapNullableFloat:
				"(HxRuntime.nullable_float_unwrap (" + value + "))";
			case NullableIntToNullableFloat:
				Stage3OcamlNullablePrimitive.nullableIntToNullableFloat(value);
			case UnboxIntToFloat:
				"(float_of_int (Obj.obj (" + value + ") : int))";
			case UnwrapNullableIntToFloat:
				"(float_of_int (HxRuntime.nullable_int_unwrap (" + value + ")))";
			case PromoteIntObjIfImmediate:
				final num = freshName(names, "generic_num");
				"(let "
				+ num
				+ " = Obj.repr ("
				+ value
				+ ") in if not (HxRuntime.is_null "
				+ num
				+ ") && Obj.is_int "
				+ num
				+ " then Obj.repr (float_of_int (Obj.obj "
				+ num
				+ " : int)) else "
				+ num
				+ ")";
			case UnboxOrPromoteFloatObj:
				final num = freshName(names, "generic_num");
				"(let "
				+ num
				+ " = Obj.repr ("
				+ value
				+ ") in if not (HxRuntime.is_null "
				+ num
				+ ") && Obj.is_int "
				+ num
				+ " then float_of_int (Obj.obj "
				+ num
				+ " : int) else HxRuntime.nullable_float_unwrap "
				+ num
				+ ")";
			case DiscardToVoid:
				"(ignore (" + value + "))";
			case WrapArrayIterable(elementConversion):
				emitArrayIterableWrapper(value, elementConversion, names);
			case WrapForwardingIterable(elementConversion):
				emitForwardingIterableWrapper(value, elementConversion, names);
			case WrapForwardingIterator(elementConversion):
				emitForwardingIteratorWrapper(value, elementConversion, names);
			case AdaptFunction(arguments, result, preserveNull):
				emitAdaptedFunction(value, arguments, result, preserveNull, names);
		};
	}

	/**
		Wrap a live `HxBootArray.t` as an `HxAnon` structural `Iterable<T>`.
		Binds the source expression once, preserves `hx_null`, allocates a fresh
		cursor on every `iterator()` call, observes live array mutations, and
		applies `elementConversion` (idempotently for `Bool`/`Null<Bool>`).
	**/
	function emitArrayIterableWrapper(value:String, elementConversion:Stage3GenericConversion, names:Stage3OcamlLocalNames):String {
		final arrObj = freshName(names, "iter_arr_obj");
		final arr = freshName(names, "iter_arr");
		final wrap = freshName(names, "iter_wrap");
		final idx = freshName(names, "iter_idx");
		final cur = freshName(names, "iter_cur");
		final elem = freshName(names, "iter_elem");
		final convertedElem = emitArrayElementConversion(elementConversion, elem, names);
		return "(let " + arrObj + " = Obj.repr (" + value + ") in if HxRuntime.is_null " + arrObj + " then " + arrObj + " else let " + arr
			+ " : _ HxBootArray.t = Obj.obj " + arrObj + " in let " + wrap + " = HxAnon.create () in HxAnon.set " + wrap
			+ " \"iterator\" (Obj.repr (fun () -> let " + idx + " = Stdlib.ref 0 in let " + cur + " = HxAnon.create () in HxAnon.set " + cur
			+ " \"hasNext\" (Obj.repr (fun () -> !" + idx + " < HxBootArray.length " + arr + ")); HxAnon.set " + cur + " \"next\" (Obj.repr (fun () -> let "
			+ elem + " = HxBootArray.get " + arr + " !" + idx + " in " + idx + " := !" + idx + " + 1; " + convertedElem + ")); " + cur + ")); " + wrap + ")";
	}

	function emitArrayElementConversion(conversion:Stage3GenericConversion, elemIdent:String, names:Stage3OcamlLocalNames):String {
		return switch conversion {
			case Shared(Identity):
				elemIdent;
			case Shared(BoxValue):
				"Obj.repr " + elemIdent;
			case Shared(BoxBoolean):
				final boxSym = requireSharedHelper(BoxBoolean, "array-bool", "HxRuntime.box_bool");
				final unboxSym = requireSharedHelper(UnboxBoolean, "array-bool-idempotent", "HxRuntime.unbox_bool_or_obj");
				boxSym + " (" + unboxSym + " (Obj.repr " + elemIdent + "))";
			case Shared(BoxNullableBoolean):
				final boxSym = requireSharedHelper(BoxNullableBoolean, "array-nb", "HxRuntime.box_bool");
				final unboxSym = requireSharedHelper(UnboxBoolean, "array-nb-idempotent", "HxRuntime.unbox_bool_or_obj");
				final nb = freshName(names, "iter_nb");
				"(let "
				+ nb
				+ " = Obj.repr "
				+ elemIdent
				+ " in if HxRuntime.is_null "
				+ nb
				+ " then "
				+ nb
				+ " else "
				+ boxSym
				+ " ("
				+ unboxSym
				+ " "
				+ nb
				+ "))";
			case _:
				emitConversion(conversion, elemIdent, names);
		};
	}

	function emitForwardingIterableWrapper(value:String, elementConversion:Stage3GenericConversion, names:Stage3OcamlLocalNames):String {
		final src = freshName(names, "fwd_src");
		final wrap = freshName(names, "fwd_wrap");
		final iterFn = freshName(names, "fwd_iter_fn");
		final cur = freshName(names, "fwd_cur");
		return "(let " + src + " = Obj.repr (" + value + ") in if HxRuntime.is_null " + src + " then " + src + " else let " + wrap
			+ " = HxAnon.create () in HxAnon.set " + wrap + " \"iterator\" (Obj.repr (fun () -> let " + iterFn + " = HxMethodDispatch.structural_field "
			+ src + " \"iterator\" 0 in let " + cur + " = HxReflect.callMethod HxRuntime.hx_null " + iterFn + " (HxArray.create ()) in "
			+ emitForwardingCursorBody(cur, elementConversion, names) + ")); " + wrap + ")";
	}

	function emitForwardingIteratorWrapper(value:String, elementConversion:Stage3GenericConversion, names:Stage3OcamlLocalNames):String {
		final cur = freshName(names, "fwd_cur");
		return "(let " + cur + " = Obj.repr (" + value + ") in if HxRuntime.is_null " + cur + " then " + cur + " else "
			+ emitForwardingCursorBody(cur, elementConversion, names) + ")";
	}

	function emitForwardingCursorBody(curIdent:String, elementConversion:Stage3GenericConversion, names:Stage3OcamlLocalNames):String {
		final cwrap = freshName(names, "fwd_cwrap");
		final hnFn = freshName(names, "fwd_hn_fn");
		final nxFn = freshName(names, "fwd_nx_fn");
		final raw = freshName(names, "fwd_raw");
		final convertedRaw = emitForwardingElementConversion(elementConversion, raw, names);
		return "(let "
			+ cwrap
			+ " = HxAnon.create () in HxAnon.set "
			+ cwrap
			+ " \"hasNext\" (Obj.repr (fun () -> let "
			+ hnFn
			+ " = HxMethodDispatch.structural_field "
			+ curIdent
			+ " \"hasNext\" 0 in HxRuntime.unbox_bool_or_obj (HxReflect.callMethod HxRuntime.hx_null "
			+ hnFn
			+ " (HxArray.create ())))); HxAnon.set "
			+ cwrap
			+ " \"next\" (Obj.repr (fun () -> let "
			+ nxFn
			+ " = HxMethodDispatch.structural_field "
			+ curIdent
			+ " \"next\" 0 in let "
			+ raw
			+ " = HxReflect.callMethod HxRuntime.hx_null "
			+ nxFn
			+ " (HxArray.create ()) in "
			+ convertedRaw
			+ ")); "
			+ cwrap
			+ ")";
	}

	function emitForwardingElementConversion(conversion:Stage3GenericConversion, rawIdent:String, names:Stage3OcamlLocalNames):String {
		return switch conversion {
			case Shared(Identity) | Shared(BoxValue):
				rawIdent;
			case Shared(BoxBoolean):
				final boxSym = requireSharedHelper(BoxBoolean, "fwd-bool", "HxRuntime.box_bool");
				final unboxSym = requireSharedHelper(UnboxBoolean, "fwd-bool-idempotent", "HxRuntime.unbox_bool_or_obj");
				boxSym + " (" + unboxSym + " " + rawIdent + ")";
			case Shared(BoxNullableBoolean):
				final boxSym = requireSharedHelper(BoxNullableBoolean, "fwd-nb", "HxRuntime.box_bool");
				final unboxSym = requireSharedHelper(UnboxBoolean, "fwd-nb-idempotent", "HxRuntime.unbox_bool_or_obj");
				"(if HxRuntime.is_null "
				+ rawIdent
				+ " then "
				+ rawIdent
				+ " else "
				+ boxSym
				+ " ("
				+ unboxSym
				+ " "
				+ rawIdent
				+ "))";
			case PromoteAndBoxFloat:
				"(Obj.repr (float_of_int (Obj.obj " + rawIdent + " : int)))";
			case PromoteIntToFloat:
				"(float_of_int (Obj.obj " + rawIdent + " : int))";
			case NullableIntToNullableFloat:
				Stage3OcamlNullablePrimitive.nullableIntToNullableFloat(rawIdent);
			case UnwrapNullableIntToFloat:
				"(float_of_int (HxRuntime.nullable_int_unwrap " + rawIdent + "))";
			case PromoteIntObjIfImmediate:
				"(if not (HxRuntime.is_null "
				+ rawIdent
				+ ") && Obj.is_int "
				+ rawIdent
				+ " then Obj.repr (float_of_int (Obj.obj "
				+ rawIdent
				+ " : int)) else "
				+ rawIdent
				+ ")";
			case UnboxOrPromoteFloatObj:
				"(if not (HxRuntime.is_null "
				+ rawIdent
				+ ") && Obj.is_int "
				+ rawIdent
				+ " then float_of_int (Obj.obj "
				+ rawIdent
				+ " : int) else HxRuntime.nullable_float_unwrap "
				+ rawIdent
				+ ")";
			case _:
				emitConversion(conversion, "(Obj.obj " + rawIdent + ")", names);
		};
	}

	function emitAdaptedFunction(value:String, arguments:Array<Stage3GenericConversion>, result:Stage3GenericConversion, preserveNull:Bool,
			names:Stage3OcamlLocalNames):String {
		final cb = freshName(names, "generic_cb");
		final params:Array<String> = [];
		final bindings:Array<String> = [];
		final callArgs:Array<String> = [];
		for (index in 0...arguments.length) {
			final inputName = freshName(names, "generic_in_" + index);
			final convertedName = freshName(names, "generic_arg_" + index);
			params.push(inputName);
			bindings.push("let " + convertedName + " = (" + emitConversion(arguments[index], inputName, names) + ") in ");
			callArgs.push(convertedName);
		}
		final resultName = freshName(names, "generic_res");
		final invocation = callArgs.length == 0 ? cb + " ()" : cb + " " + callArgs.join(" ");
		final body = bindings.join("") + "let " + resultName + " = (" + invocation + ") in " + emitConversion(result, resultName, names);
		final lambda = "fun " + (params.length == 0 ? "()" : params.join(" ")) + " -> " + body;
		// Annotate `cb` with its known arity arrow type so passing a null/polymorphic
		// optional callback (`Obj.magic HxRuntime.hx_null`) does not trigger OCaml
		// Warning 20 [ignored-extra-argument] at `invocation`.
		final cbArrow = arguments.length == 0 ? "unit -> _" : [for (_ in 0...arguments.length) "_"].join(" -> ") + " -> _";
		if (preserveNull) {
			return "(let " + cb + " : " + cbArrow + " = (" + value + ") in if HxRuntime.is_null (Obj.repr " + cb
				+ ") then Obj.magic HxRuntime.hx_null else (" + lambda + "))";
		}
		return "(let " + cb + " : " + cbArrow + " = (" + value + ") in " + lambda + ")";
	}

	/**
		Resolve the instantiated parameter-0 shape for a `using` static extension
		call (where `binding` covers `parameters.slice(1)` and `receiver` is
		prepended to `staticCall.arguments`).
	**/
	static function resolveExtensionReceiverShape(declaredParam0:Stage3GenericShape, receiverShape:Stage3GenericShape, owned:Array<String>,
			substitutions:Map<String, Stage3GenericSubstitution>):Null<Stage3GenericShape> {
		final fromSubst = Stage3OcamlGenericShapes.substituteShape(declaredParam0, substitutions);
		if (fromSubst != null)
			return fromSubst;
		final candidate:Null<Stage3GenericShape> = switch [declaredParam0, receiverShape] {
			case [IterableValue(_, _), ArrayValue(elem, _) | IterableValue(elem, _)]:
				IterableValue(elem, false);
			case [IterableValue(_, _), BoxedReference(ClassRef, "haxe.ds.List", [elem], _)]:
				IterableValue(elem, false);
			case [IterableValue(_, _), MapValue(_, _, _)]:
				// Allow matchInstantiation to succeed so `crossing(MapValue, IterableValue)` emits
				// the dedicated fail-closed Map iterable diagnostic.
				IterableValue(Scalar(DynamicValue), false);
			case [IteratorValue(_, _), IteratorValue(elem, _)]:
				IteratorValue(elem, false);
			case [Erased(_, _), _]:
				receiverShape;
			case _:
				null;
		};
		if (candidate == null)
			return null;
		return Stage3OcamlGenericShapes.matchInstantiation(declaredParam0, candidate, owned, substitutions) ? candidate : null;
	}

	/** Lookup validates exact source occurrence and body membership before this adapter selects a method. */
	public function render(input:{
		expression:HxExpr,
		lookup:HxExpr->Null<TypedExpr>,
		emit:HxExpr->String,
		reference:TyDeclarationInfo->String,
		superReference:TyDeclarationInfo->String,
		names:Stage3OcamlLocalNames
	}):Null<String> {
		if (methodCount == 0 || input.lookup == null || input.names == null)
			return null;
		// These are negative filters only. A candidate still needs the original
		// typed occurrence; a reserved marker never supplies emission authority.
		switch input.expression {
			case ECall(_, _):
				final selectedStatic = TypedExactStaticCallSource.decode(input.expression);
				final selectedInstance = TypedExactCallSource.decodeInstance(input.expression);
				final key = selectedStatic != null ? selectedStatic.declaration : selectedInstance == null ? null : selectedInstance.declaration;
				if (key == null || !methods.exists(key))
					return null;
			case EIdent(name):
				if (input.names.findType(name) != null || !identCandidateNames.exists(name))
					return null;
			case EField(_, field):
				if (!methodNames.exists(field))
					return null;
			case _:
				return null;
		}
		final source = input.lookup(input.expression);
		final declaration = source == null ? null : source.getDeclaration();
		final method = declaration == null ? null : methods.get(declaration.getIdentity().getCanonicalKey());
		if (method == null)
			return null;
		requireOwner(method, declaration);
		if (source.getTag() == Call) {
			source.assertArgumentBinding();
			final staticCall = TypedExactStaticCallSource.decode(input.expression);
			final instanceCall = TypedExactCallSource.decodeInstance(input.expression);
			final arguments = staticCall != null ? staticCall.arguments : instanceCall == null ? null : instanceCall.arguments;
			if (arguments == null || source.getNamedArguments() == null)
				throw "native generic call lost its selected argument binding";
			final signature = switch method.signature {
				case FunctionValue(parameters, result, _): {parameters: parameters, result: result};
				case _: throw "native generic declaration is not callable";
			};
			final binding = source.getNamedArguments().getArguments();
			final applied = binding.getFunctionType();
			final isExtension = source.getExtensionProvider() != null;
			final substitutions = new Map<String, Stage3GenericSubstitution>();
			final aligned = if (isExtension) {
				final callee = source.getExpressions().length > 0 ? source.getExpressions()[0] : null;
				if (callee == null || callee.getTag() != FieldRead || callee.getExpressions().length != 1)
					throw "native generic extension call lost its receiver";
				final receiverType = callee.getExpressions()[0].getType();
				final tailDeclared = Stage3GenericShape.FunctionValue(signature.parameters.slice(1), signature.result, false);
				final tailApplied = Stage3OcamlGenericShapes.classifyAppliedSignature(applied, enums, classes, tailDeclared);
				if (tailApplied == null
					|| !Stage3OcamlGenericShapes.matchInstantiation(tailDeclared, tailApplied, method.owned, substitutions))
					throw "native generic extension call has an inconsistent instantiation";
				final receiverShape = Stage3OcamlGenericShapes.classify(receiverType, enums, classes);
				if (receiverShape == null)
					throw "native generic extension receiver has no supported storage shape: " + receiverType.getDisplay();
				final param0Shape = resolveExtensionReceiverShape(signature.parameters[0].shape, receiverShape, method.owned, substitutions);
				if (param0Shape == null)
					throw "native generic extension receiver has an inconsistent instantiation: " + receiverType.getDisplay();
				final tailShapes:Array<Stage3GenericShape> = switch tailApplied {
					case FunctionValue(ps, _, _): [for (p in ps) p.shape];
					case _: [];
				};
				final projectedTypes:Array<TyType> = [receiverType];
				for (argType in TypedCallArgumentSource.types(binding))
					projectedTypes.push(argType);
				final appliedParamShapes:Array<Stage3GenericShape> = [param0Shape];
				for (shape in tailShapes)
					appliedParamShapes.push(shape);
				{
					projectedTypes: projectedTypes,
					appliedParamShapes: appliedParamShapes
				};
			} else {
				final instantiation = Stage3OcamlGenericShapes.classifyAppliedSignature(applied, enums, classes, method.signature);
				if (instantiation == null
					|| !Stage3OcamlGenericShapes.matchInstantiation(method.signature, instantiation, method.owned, substitutions))
					throw "native generic call has an inconsistent instantiation";
				{
					projectedTypes: TypedCallArgumentSource.types(binding),
					appliedParamShapes: switch instantiation {
						case FunctionValue(ps, _, _): [for (p in ps) p.shape];
						case _: [];
					}
				};
			};
			final projectedTypes = aligned.projectedTypes;
			final appliedParamShapes = aligned.appliedParamShapes;
			if (arguments.length != projectedTypes.length || arguments.length > signature.parameters.length)
				throw "native generic call changed its argument count";
			final values:Array<String> = [];
			// `super.method(...)` calls the ancestor's direct function on `this`
			// instead of the dispatcher of an overridden method.
			final superCall = instanceCall != null && instanceCall.receiver.match(ESuper);
			if (!declaration.getIsStatic()) {
				if (instanceCall == null)
					throw "native generic instance call lost its receiver";
				values.push(input.emit(superCall ? EThis : instanceCall.receiver));
			}
			for (index in 0...arguments.length) {
				final argumentType = projectedTypes[index];
				final actual = Stage3OcamlGenericShapes.classify(argumentType, enums, classes);
				if (actual == null)
					throw "native generic argument has no shared storage shape: " + argumentType.getDisplay();
				final rendered = input.emit(arguments[index]);
				final appliedDest = index < appliedParamShapes.length ? appliedParamShapes[index] : null;
				values.push(convert(actual, signature.parameters[index].shape, rendered, input.names, null, appliedDest));
			}
			for (index in arguments.length...signature.parameters.length) {
				if (!signature.parameters[index].isOptional)
					throw "native generic call omits a required parameter";
				values.push("(Obj.magic HxRuntime.hx_null)");
			}
			final result = Stage3OcamlGenericShapes.classify(source.getType(), enums, classes);
			if (result == null)
				throw "native generic result has no shared storage shape: " + source.getType().getDisplay();
			final appliedResult = Stage3OcamlGenericShapes.substituteShape(signature.result, substitutions);
			final callee = superCall ? input.superReference(declaration) : input.reference(declaration);
			final called = values.length == 0 ? callee + " ()" : Stage3OcamlCallOrder.render({
				callee: callee,
				arguments: values,
				names: input.names
			});
			return convert(signature.result, result, called, input.names, appliedResult, null);
		}
		if (source.getTag() != FieldRead && source.getTag() != NameRead)
			return null;
		// Generic method captures follow Stage3OcamlMethodValue's fixed-arity contract
		// and continue to reject optional parameters.
		if (declaration.getSignature().getArgOptional().contains(true))
			throw "native generic method capture does not support optional parameters: " + declaration.getIdentity().getCanonicalKey();
		final instantiated = Stage3OcamlGenericShapes.classify(source.getType(), enums, classes);
		if (instantiated == null || !Stage3OcamlGenericShapes.matchInstantiation(method.signature, instantiated, method.owned, new Map()))
			throw "native generic capture has an inconsistent instantiation";
		if (declaration.getIsStatic()) {
			if (source.getTag() == FieldRead
				&& source.getExpressions().length > 0
				&& (source.getExpressions()[0].getTag() != NameRead || source.getExpressions()[0].getFieldInfo() != null))
				throw "native generic static capture requires a type receiver";
			return convert(method.signature, instantiated, input.reference(declaration), input.names);
		}
		final receiver = switch input.expression {
			case EField(receiver, _): receiver;
			case _: throw "native generic method capture lost its receiver";
		};
		return Stage3OcamlMethodValue.captureReceiver({
			receiver: receiver,
			emit: input.emit,
			names: input.names,
			bind: value -> {
				final applied = input.reference(declaration) + " (" + value + ")";
				return convert(method.signature, instantiated, declaration.getSignature().getArgs().length == 0 ? "(fun () -> " + applied + ")" : applied,
					input.names);
			}
		});
	}
}
