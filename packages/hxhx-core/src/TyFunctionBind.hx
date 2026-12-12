/**
	How `TyFunctionBind` lowers the callee expression of `callee.bind(...)`.

	Why
	- Binding an arbitrary function value (`getFn().bind(1)` or a `dynamic` method) must evaluate
	  the callee once at bind time and store it in a local so later mutations or side effects do not
	  re-evaluate the callee on every call.
	- Binding an immutable static method, immutable bare/`this.` instance method, or local named
	  function can invoke the callee directly inside the generated closure. That avoids allocating
	  an extra callee closure and avoids lowering an instance method with optional/default
	  parameters through `Stage3OcamlMethodValue` (which requires a fixed required-parameter ABI).
	- Binding an immutable instance method on an explicit receiver expression (`obj.method.bind(a)`)
	  must still evaluate `obj` once at bind time before any bound arguments, while keeping the
	  inner call `receiverLocal.method(...)` as a direct method call rather than a method-value
	  closure.
**/
enum TyFunctionBindCallee {
	/** Immutable direct callable (`add`, `Foo.add`, `checkBranches`, `this.checkBranches`, local `function f()`). */
	DirectCallee(callee:HxExpr);

	/** Immutable instance method on a non-`this` receiver (`receiver.field`); evaluates `receiver` once before bound arguments. */
	InstanceReceiver(receiver:HxExpr, field:String);

	/** Arbitrary function value, `dynamic` method, variable/field/parameter, function literal, or chained bind. */
	ValueCallee(callee:HxExpr);
}

/**
	Lower `f.bind(...)` on a function value into hygienic locals and an arrow closure, matching
	upstream Haxe 4.3.7's `type_bind` semantics.

	Why
	- Upstream Haxe turns `f.bind(a, _)` into local bindings that evaluate the callee/receiver and
	  each bound argument once in source order at bind time, followed by a closure over the
	  remaining open parameters that calls the target with the arguments in parameter order.
	- Lowering at the shared typer boundary gives every backend (Stage3 OCaml, `js-native`, etc.)
	  ordinary locals and a closure with no target-specific runtime helper.

	What
	- Each rewrite receives a monotonic `ordinal` from `TyFunctionInference.nextBindOrdinal()` so
	  sibling, nested (`apply.bind(add.bind(1))`), and chained (`add3.bind(1).bind(2)`) binds never
	  collide or shadow one another's locals (`__hxhx_bind_<ord>_*`).
	- A bound argument is evaluated once at bind time; `_` leaves its parameter open; an omitted
	  trailing optional parameter is dropped when every remaining parameter is optional; an omitted
	  non-trailing optional parameter (followed by a required parameter) receives `null` so the
	  later required parameter remains open.
	- Too many bind arguments (when the callee has no rest parameter) invoke `onTooManyArguments`
	  so typing fails with `"Too many callback arguments"`, matching upstream.
	- Returns `null` when `calleeType` is not a function, has a rest parameter, has an unknown
	  return type (e.g. a function binding itself before its return type settles, `Issue3280`), or
	  has a bound argument needing an abstract `@:from`/`@:to` conversion method (`Issue5783`).
	- Bounded limitation: synthetic bound-argument locals (`final __hxhx_bind_<ord>_arg_<slot> = ...`)
	  do not yet carry an authored type annotation, so a bound argument that relies on immediate
	  expected-type propagation at its initializer (such as an unannotated lambda whose parameter
	  type comes only from the outer parameter, or a bare unimported enum constructor relying on
	  contextual enum lookup) is not contextually typed until the inner closure call.
	- String payload checks happen in case bodies rather than inside enum patterns so the OCaml
	  self-compile retains payload bindings (`haxe_ocaml-yuymr`).
**/
final class TyFunctionBind {
	/**
		Build the rewritten `{ final ...; (params...) -> target(ordered...); }` expression for one
		`f.bind(...)` call, or return `null` when the call should remain on the ordinary path.
	**/
	public static function rewrite(callee:TyFunctionBindCallee, arguments:Array<HxExpr>, calleeType:TyType, position:HxPos, ordinal:Int,
			needsConversion:(argument:HxExpr, parameter:TyFunctionParameter) -> Bool, onTooManyArguments:() -> Void):Null<HxExpr> {
		final revealed = calleeType == null ? null : TyAliasExpansion.revealNonNullable(calleeType);
		if (revealed == null || !revealed.isFunction())
			return null;
		final parameters = revealed.getFunctionParameters();
		for (parameter in parameters)
			if (parameter.isRest)
				return null;
		if (arguments.length > parameters.length) {
			onTooManyArguments();
			return null;
		}
		// A function binding itself inside its own body has no result type yet (`issues/Issue3280`);
		// keep the ordinary call path there rather than publish an incomplete local.
		final returnType = revealed.getFunctionReturn();
		if (returnType == null || returnType.hasUnknownComponent())
			return null;
		final prefix = "__hxhx_bind_" + ordinal + "_";
		final boundNames = new Array<String>();
		final boundValues = new Array<HxExpr>();
		final openNames = new Array<String>();
		final openParameters = new Array<HxLambdaSignature.HxLambdaParameter>();
		final ordered = new Array<HxExpr>();
		for (slot in 0...parameters.length) {
			final parameter = parameters[slot];
			if (slot < arguments.length && !isPlaceholder(arguments[slot])) {
				if (needsConversion(arguments[slot], parameter))
					return null;
				final name = prefix + "arg_" + slot;
				boundNames.push(name);
				boundValues.push(arguments[slot]);
				ordered.push(HxExpr.EIdent(name));
			} else if (slot >= arguments.length && parameter.isOptional) {
				// Upstream omits trailing optional parameters when no required parameter follows,
				// and fills a non-trailing omitted optional with `null` so later required
				// parameters stay open in the resulting closure signature.
				if (allRemainingOptional(parameters, slot))
					break;
				ordered.push(HxExpr.ENull);
			} else {
				final name = prefix + "param_" + slot;
				openNames.push(name);
				openParameters.push({isOptional: parameter.isOptional, isRest: false, hasDefault: false});
				ordered.push(HxExpr.EIdent(name));
			}
		}
		final statements = new Array<HxExpr>();
		final callTarget:HxExpr = switch callee {
			case DirectCallee(target):
				target;
			case InstanceReceiver(receiver, field):
				final receiverName = prefix + "receiver";
				statements.push(declaration(receiverName, receiver, position));
				HxExpr.EField(HxExpr.EIdent(receiverName), field);
			case ValueCallee(target):
				final calleeName = prefix + "callee";
				statements.push(declaration(calleeName, target, position));
				HxExpr.EIdent(calleeName);
		};
		for (index in 0...boundNames.length)
			statements.push(declaration(boundNames[index], boundValues[index], position));
		final call:HxExpr = HxExpr.ECall(callTarget, ordered);
		final closure = arrow(openNames, new HxLambdaSignature(openParameters), call, position);
		statements.push(closure);
		return HxExpr.ESourceGroup(statements, position);
	}

	static function allRemainingOptional(parameters:Array<TyFunctionParameter>, fromSlot:Int):Bool {
		for (index in fromSlot...parameters.length)
			if (!parameters[index].isOptional)
				return false;
		return true;
	}

	static function declaration(name:String, value:HxExpr, position:HxPos):HxExpr
		return HxExpr.EVars([HxExpr.EVariableDeclaration(name, "", value, position, true, false)]);

	/** An authored-shape arrow function, so capture analysis sees an ordinary source function. */
	static function arrow(names:Array<String>, signature:HxLambdaSignature, body:HxExpr, position:HxPos):HxExpr {
		return HxExpr.ESourceFunction(new HxSourceFunction({
			kind: Arrow,
			placement: Value,
			arguments: names,
			signature: signature
		}), body, [], position);
	}

	static function isPlaceholder(expression:HxExpr):Bool {
		switch expression {
			case EIdent(name):
				return name == "_";
			case _:
				return false;
		}
	}
}
