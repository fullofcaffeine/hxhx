package backend.ocaml;

/**
	Represent and adapt calls to named generic local functions in Stage3 OCaml output.

	Why
	- A statement-level generic local function such as `function identity<T>(value:T):T return value;`
	  compiles to one OCaml closure so captured mutable state (like a shared counter) stays shared
	  across every call, while separate call sites (`identity(3)` and `identity("ok")`) pass and
	  receive distinct concrete OCaml types (`int`, `string`, `bool`, `HxBootArray.t`, etc.).
	- Erasing nested-function type parameters (`nested-function:...`) to `Obj.t` inside the local
	  closure lets one OCaml function serve every call site, as long as concrete values cross the
	  `Obj.t` boundary cleanly (including boxing/unboxing `bool` so it never collides with `int`).

	What
	- `isLocalGenericParameter` identifies `TyTypeParameter`s owned by a nested local function
	  (`scopeIdentity` starting with `"nested-function:"`), including `Null<T>` forms.
	- `hasLocalGenericParameter` reports whether a callable signature uses any such parameter.
	- `renderCall` adapts direct calls to a generic local function: boxing concrete arguments into
	  `Obj.t` for erased parameters and unboxing `Obj.t` results back to the call site's concrete
	  OCaml carrier, while leaving recursive calls that already carry erased `T` untouched.
**/
class Stage3OcamlLocalGenericCalls {
	static inline final NESTED_SCOPE_PREFIX = "nested-function:";

	/** True when `type` (or its nullable inner type) is a type parameter owned by a local function. */
	public static function isLocalGenericParameter(type:Null<TyType>):Bool {
		if (type == null)
			return false;
		final revealed = TyAliasExpansion.revealNonNullable(type);
		if (!revealed.isTypeParameter())
			return false;
		final identity = revealed.getTypeParameterIdentity();
		return identity != null && StringTools.startsWith(identity.getScopeIdentity(), NESTED_SCOPE_PREFIX);
	}

	/** True when `type` contains any nested-function type parameter anywhere in its signature. */
	public static function hasLocalGenericParameter(type:Null<TyType>):Bool {
		if (type == null)
			return false;
		if (isLocalGenericParameter(type))
			return true;
		final revealed = TyAliasExpansion.revealNonNullable(type);
		if (revealed.isFunction()) {
			for (arg in revealed.getFunctionArguments())
				if (hasLocalGenericParameter(arg))
					return true;
			return hasLocalGenericParameter(revealed.getFunctionReturn());
		}
		for (arg in revealed.getTypeArguments())
			if (hasLocalGenericParameter(arg))
				return true;
		for (field in revealed.getAnonymousFieldTypes())
			if (hasLocalGenericParameter(field))
				return true;
		return false;
	}

	/**
		Render a direct call to a generic local function if `calleeName` names a `NamedFunction`
		in `catalog` whose declared type uses nested-function type parameters. Returns `null` for
		non-generic locals so ordinary local call emission stays untouched.
	**/
	public static function renderCall(input:{
		calleeName:String,
		calleeOcaml:String,
		args:Array<HxExpr>,
		catalog:Null<TypedBackendLocalCatalog>,
		emitArg:HxExpr->String,
		argType:HxExpr->Null<TyType>,
		resultType:Null<TyType>,
		renderType:TyType->String
	}):Null<String> {
		if (input.catalog == null || input.calleeName == null)
			return null;
		final entry = input.catalog.findByProjectedName(input.calleeName);
		if (entry == null || entry.getBinding().getKind() != NamedFunction)
			return null;
		final declared = TyAliasExpansion.revealNonNullable(entry.getBinding().getType());
		if (!declared.isFunction() || !hasLocalGenericParameter(declared))
			return null;
		final parameters = declared.getFunctionParameters();
		if (input.args.length > parameters.length)
			return null;
		final renderedArgs = new Array<String>();
		for (index in 0...parameters.length) {
			final parameter = parameters[index];
			if (index >= input.args.length) {
				renderedArgs.push("HxRuntime.hx_null");
				continue;
			}
			final argExpr = input.args[index];
			final rendered = input.emitArg(argExpr);
			final actual = input.argType(argExpr);
			if (isLocalGenericParameter(parameter.type)) {
				renderedArgs.push(boxToErased(actual, rendered));
			} else {
				renderedArgs.push(rendered);
			}
		}
		final called = input.calleeOcaml + (renderedArgs.length == 0 ? " ()" : " " + renderedArgs.map(arg -> "(" + arg + ")").join(" "));
		final declaredReturn = declared.getFunctionReturn();
		if (!isLocalGenericParameter(declaredReturn))
			return called;
		return unboxFromErased(input.resultType, called, input.renderType);
	}

	/**
		Wrap a value read of a generic local function (for example `var alias = identity; alias(3);`)
		when the read's solved type is a concrete function signature (`Int -> Int`). Adapts each
		concrete parameter into `Obj.t` and unboxes the erased `Obj.t` result back to the alias's
		concrete return type.
	**/
	public static function renderValueRead(input:{
		name:String,
		valueOcaml:String,
		catalog:Null<TypedBackendLocalCatalog>,
		expectedType:Null<TyType>,
		renderType:TyType->String,
		names:Null<Stage3OcamlLocalNames>
	}):Null<String> {
		if (input.catalog == null || input.name == null || input.expectedType == null || input.names == null)
			return null;
		final entry = input.catalog.findByProjectedName(input.name);
		if (entry == null || entry.getBinding().getKind() != NamedFunction)
			return null;
		final declared = TyAliasExpansion.revealNonNullable(entry.getBinding().getType());
		if (!declared.isFunction() || !hasLocalGenericParameter(declared))
			return null;
		final expected = TyAliasExpansion.revealNonNullable(input.expectedType);
		if (!expected.isFunction() || expected.hasUnknownComponent() || hasLocalGenericParameter(expected))
			return null;
		final declaredParams = declared.getFunctionParameters();
		final expectedParams = expected.getFunctionParameters();
		if (declaredParams.length != expectedParams.length)
			return null;
		final paramNames = new Array<String>();
		final callArgs = new Array<String>();
		for (index in 0...expectedParams.length) {
			final argName = input.names.internalName("__hx_lg_arg_" + index);
			paramNames.push("(" + argName + " : " + input.renderType(expectedParams[index].type) + ")");
			callArgs.push(isLocalGenericParameter(declaredParams[index].type) ? boxToErased(expectedParams[index].type, argName) : argName);
		}
		final called = input.valueOcaml + (callArgs.length == 0 ? " ()" : " " + callArgs.map(arg -> "(" + arg + ")").join(" "));
		final result = isLocalGenericParameter(declared.getFunctionReturn()) ? unboxFromErased(expected.getFunctionReturn(), called, input.renderType) : called;
		return "(fun " + (paramNames.length == 0 ? "()" : paramNames.join(" ")) + " -> " + result + ")";
	}

	static function boxToErased(actual:Null<TyType>, value:String):String {
		if (actual != null && isLocalGenericParameter(actual))
			return value;
		if (actual != null) {
			final revealed = TyAliasExpansion.reveal(actual);
			if (revealed.isDynamic())
				return value;
			if (revealed.getSemanticKey() == "primitive:Bool")
				return "HxRuntime.box_bool (" + value + ")";
			if (revealed.isNullable() && TyAliasExpansion.revealNonNullable(revealed).getSemanticKey() == "primitive:Bool")
				return "(let __hx_lg_nb = Obj.repr ("
					+ value
					+ ") in if HxRuntime.is_null __hx_lg_nb then __hx_lg_nb else HxRuntime.box_bool (HxRuntime.unbox_bool_or_obj __hx_lg_nb))";
		}
		return "Obj.repr (" + value + ")";
	}

	static function unboxFromErased(destination:Null<TyType>, value:String, renderType:TyType->String):String {
		if (destination == null || isLocalGenericParameter(destination))
			return value;
		final revealed = TyAliasExpansion.reveal(destination);
		if (revealed.isDynamic() || revealed.isUnknown())
			return value;
		if (revealed.getSemanticKey() == "primitive:Void")
			return "ignore (" + value + ")";
		if (revealed.getSemanticKey() == "primitive:Bool")
			return "HxRuntime.unbox_bool_or_obj (" + value + ")";
		if (revealed.isNullable() && TyAliasExpansion.revealNonNullable(revealed).getSemanticKey() == "primitive:Bool")
			return "(Obj.magic (let __hx_lg_nb = ("
				+ value
				+ ") in if HxRuntime.is_null __hx_lg_nb then __hx_lg_nb else Obj.repr (HxRuntime.unbox_bool_or_obj __hx_lg_nb)))";
		final carrier = renderType(destination);
		if (carrier == "Obj.t")
			return value;
		return "(Obj.obj (" + value + ") : " + carrier + ")";
	}
}
