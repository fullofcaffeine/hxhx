package hxhx.macro;

import haxe.ds.StringMap;

/**
	Expand from the original typed methods, before discovering live references.
	Only calls consume a body. A method taken as a value keeps its declaration.
	All recursion and identity state belongs to this generation request.
**/
class MacroGenerationInline {
	final helpers:StringMap<TypedFunction>;
	final index:TyperIndex;
	final active = new StringMap<Bool>();
	final optional:Bool;
	final passIdentity:String;
	var callerOwner:Null<TyNominalInfo>;
	var serial = 0;

	public function new(helpers:StringMap<TypedFunction>, index:TyperIndex, passIdentity:String = "inline") {
		this.index = index;
		this.helpers = helpers;
		this.passIdentity = passIdentity;
		optional = !MacroState.contextDefined("no-inline");
	}

	public static function lower(modules:Array<TypedModule>, index:TyperIndex):Array<TypedModule> {
		final helpers = new StringMap<TypedFunction>();
		for (module in modules)
			for (cls in module.getTypedClasses())
				for (fn in cls.getFunctions()) {
					final decl = fn.getDeclaration();
					if (decl != null && decl.getIsInline() && decl.getHasBody() && !fn.isBodyOmitted() && fn.getEnvironment() != null)
						helpers.set(fn.getStableIdentity(), fn);
				}
		final pass = new MacroGenerationInline(helpers, index);
		return [
			for (module in modules)
				module.withTypedClasses([
					for (cls in module.getTypedClasses()) {
						pass.callerOwner = cls.getSemanticInfo();
						cls.withMembers({
							functions: [for (fn in cls.getFunctions()) pass.method(fn)],
							fields: cls.getFields(),
							initializers: [
								for (init in cls.getFieldInitializers())
									new TypedFieldInitializer(init.getField(), pass.visit(init.getExpression()))
							]
						});
					}
				])
		];
	}

	function method(fn:TypedFunction):TypedFunction {
		if (fn.isBodyOmitted() || fn.getBody() == null)
			return fn;
		function statement(s:TypedStmt):TypedStmt
			return s.withChildren([for (value in s.getExpressions()) visit(value, s.getTag() == Expression)],
				[for (child in s.getStatements()) statement(child)]);
		final body = fn.getBody();
		final key = fn.getStableIdentity();
		active.set(key, true);
		final result = fn.withBody(new TypedFunctionBody([for (s in body.getStatements()) statement(s)], body.getSourceFingerprint()), [
			for (d in fn.getDefaults())
				new TypedFunctionDefault(d.getParameterIndex(), visit(d.getExpression()))
		]);
		active.remove(key);
		return result;
	}

	function visit(node:TypedExpr, discarded:Bool = false):TypedExpr {
		final args = node.getExpressions();
		var changed = false;
		for (i in 0...args.length) {
			final child = visit(args[i]);
			if (child != args[i]) {
				args[i] = child;
				changed = true;
			}
		}
		return expand(changed ? node.withExpressions(args) : node, discarded);
	}

	/** Align omissions before substituting. Defer runtime-nullable defaults to the callee. */
	static function operands(node:TypedExpr, fn:TypedFunction):Null<Array<TypedExpr>> {
		final decl = fn.getDeclaration();
		final params = fn.getEnvironment().getParams();
		final args = node.getExpressions();
		final ctor = node.getTag() == NewValue;
		final actual = ctor ? args : args.slice(1);
		final named = node.getNamedArguments();
		if (named != null) {
			final binding = named.getArguments();
			final slots = binding.getSlots();
			for (slot in slots)
				if (slot.match(RestElements(_) | RestSpread(_)))
					return null;
			final projected = TyCallArgumentProjection.project(slots, actual, TypedExpr.nullValue(TyType.unknown(), node.getPosition()),
				binding.getOperandTypes().length);
			if (node.getExtensionProvider() != null)
				projected.unshift(args[0].getExpressions()[0]);
			return defaults(projected, fn);
		}
		if (node.getExtensionProvider() != null || actual.length > params.length || decl.getSignature().getArgRest().contains(true))
			return null;
		return defaults(actual, fn);
	}

	static function defaults(values:Array<TypedExpr>, fn:TypedFunction):Null<Array<TypedExpr>> {
		final params = fn.getEnvironment().getParams();
		final optionalSlots = fn.getDeclaration().getSignature().getArgOptional();
		if (values.length > params.length)
			return null;
		while (values.length < params.length) {
			if (!optionalSlots[values.length])
				return null;
			values.push(TypedExpr.nullValue(params[values.length].getType(), null));
		}
		// Projection uses one unknown placeholder for every skipped interior slot.
		// Give each omission its body parameter type before selecting literal defaults.
		for (i in 0...values.length)
			if (values[i].getTag() == NullValue && values[i].getType().getSemanticKey() != params[i].getType().getSemanticKey())
				values[i] = values[i].withType(params[i].getType());
		for (d in fn.getDefaults()) {
			final i = d.getParameterIndex();
			final arg = values[i];
			if (arg.getTag() == NullValue) {
				final initial = d.getExpression();
				if (!initial.getTag().match(IntValue | StringValue | FloatValue | BoolValue | NullValue))
					return null;
				values[i] = initial;
			} else if (!arg.getTag().match(IntValue | StringValue | FloatValue | BoolValue))
				return null;
		}
		return values;
	}

	public function retained(declaration:TyDeclarationInfo):Bool
		return helpers.exists(declaration.getIdentity().getCanonicalKey());

	/** Also used for calls generated after DCE, where only retained helpers are available. */
	public function expand(node:TypedExpr, discarded:Bool):TypedExpr {
		final decl = node.getDeclaration();
		if (decl == null || !decl.getIsInline() || decl.getIsDynamic() || !node.getTag().match(Call | NewValue))
			return node;
		final key = decl.getIdentity().getCanonicalKey();
		final fn = helpers.get(key);
		if (fn == null || fn.getEnvironment() == null || active.exists(key))
			return node;
		final name = decl.getOwner().getCanonicalName();
		final owner = index.getByFullName(name);
		final abstractOwner = index.getAbstractByFullName(name);
		final ctor = node.getTag() == NewValue;
		if (owner == null
			|| (ctor && abstractOwner == null)
			|| TyNominalApplication.parameterIds(owner).length != 0
			|| decl.getTypeParameterIds().length != 0
			|| (!optional && (abstractOwner == null || fn.getDefaults().length != 0)))
			return node;
		final body = MacroInlineBody.prepare(fn, ctor);
		if (body == null)
			return node;
		final params = fn.getEnvironment().getParams();
		final actual = operands(node, fn);
		if (actual == null)
			return node;
		final pos = node.getPosition();
		final bindings = new StringMap<TypedExpr>();
		final prefix = new Array<TypedExpr>();
		final unit = TyType.fromHintText("Void");
		function fresh(label:String, type:TyType):TyLocalBinding
			return new TyLocalBinding(TyLocalId.forCompilerTemporary(key, passIdentity, serial++, label), label, type, CompilerTemporary);

		// Snapshot every earlier read before a later argument can replace it.
		var lastEffect = -1;
		for (i in 0...actual.length)
			if (!MacroInlineBody.pure(actual[i]))
				lastEffect = i;
		function bind(label:String, type:TyType, value:TypedExpr, direct:Bool):TypedExpr {
			if (direct) {
				if (value.getType().getSemanticKey() == type.getSemanticKey())
					return value;
				return TypedExpr.castValue(value, "", type, pos, true);
			}
			final local = fresh(label, type);
			prefix.push(TypedExpr.temporary(label, "", value, unit, pos, local));
			return TypedExpr.localRead(label, type, pos, local);
		}
		var receiver:Null<TypedExpr> = null;
		if (!decl.getIsStatic() && !ctor) {
			final target = node.getExpressions()[0];
			final self = target.getTag() == NameRead ? TypedExpr.thisValue(MacroTypeServices.nominalTypeOf(callerOwner ?? owner),
				pos) : target.getTag() == FieldRead ? target.getExpressions()[0] : null;
			if (self == null || self.getTag() == SuperValue)
				return node;
			// A class instance cannot replace its own this. Abstract storage can be rebound.
			final stable = (abstractOwner == null && self.getTag() == ThisValue)
				|| (lastEffect < 0
					&& !body.delayedReceiver
					&& self.getTag().match(LocalRead | ThisValue | IntValue | StringValue | FloatValue | BoolValue));
			receiver = bind("this1", abstractOwner == null ? self.getType() : abstractOwner.getUnderlyingType(), self, stable);
		}
		// A factory passing every operand once, in order, needs no extra saves.
		var factory = body.value;
		while (factory.getTag() == NewValue && factory.getExpressions().length == 1 && factory.getExpressions()[0].getTag() == NewValue)
			factory = factory.getExpressions()[0];
		var forwards = decl.getIsStatic() && factory.getTag() == NewValue && factory.getExpressions().length == params.length;
		if (forwards)
			for (i in 0...params.length) {
				final item = factory.getExpressions()[i];
				if (item.getTag() != LocalRead || !item.getLocalBindings()[0].getIdentity().equals(params[i].getIdentity()))
					forwards = false;
			}
		for (i in 0...params.length) {
			final param = params[i];
			final id = param.getIdentity().getCanonicalKey();
			bindings.set(id, bind(param.getName(), param.getType(), actual[i], forwards
				|| body.canSubstitute(id, actual[i], i < lastEffect)));
		}
		function substitute(expr:TypedExpr):TypedExpr {
			final children = expr.getExpressions();
			final at = expr.getPosition();
			final field = expr.getFieldInfo();
			final locals = expr.getLocalBindings();
			if (expr.getTag() == ThisValue && receiver != null)
				return receiver.getType()
					.getSemanticKey() == expr.getType()
					.getSemanticKey() ? receiver : TypedExpr.castValue(receiver, "", expr.getType(), at, true);
			if (expr.getTag() == NameRead && receiver != null && field != null && !field.getIsStatic()) {
				final access = TypedExpr.fieldRead(receiver, field.getName(), expr.getType(), at, field);
				return expr.getHasPropertyStorageAccess() ? access.withPropertyStorageAccess() : access;
			}
			if (expr.getTag() == LocalRead) {
				final read = bindings.get(locals[0].getIdentity().getCanonicalKey());
				if (read == null)
					throw new MacroTypeUnsupported("missing inline local in " + key);
				return read;
			}
			if (locals.length == 1) {
				final source = locals[0];
				final initial = children.length == 0 ? null : substitute(children[0]);
				final local = fresh(source.inlineName ?? source.getSourceName(), source.getType());
				final label = local.getSourceName();
				bindings.set(source.getIdentity().getCanonicalKey(), TypedExpr.localRead(label, local.getType(), at, local));
				if (expr.getTag() == VariableDeclaration)
					return TypedExpr.variableDeclaration(label, "", initial, expr.getVariableIsFinal(), false, expr.getType(), at, local);
				if (initial == null)
					throw new MacroTypeUnsupported("missing inline initializer in " + key);
				if (expr.getTag() == SourceFor)
					return TypedExpr.sourceFor(HxForBinding.fromNames([label]), initial, substitute(children[1]), unit, at, [local], expr.getControlTarget());
				return TypedExpr.temporary(label, "", initial, unit, at, local);
			}
			if (children.length == 0)
				return expr;
			// A member lookup still sees the concrete receiver, even for an inherited helper.
			final rewritten = [
				for (child in children)
					if (receiver != null && expr.getTag() == FieldRead && child.getTag() == ThisValue) receiver else substitute(child)
			];
			final method = expr.getDeclaration();
			if (expr.getTag() == Call && method != null && !method.getIsStatic() && receiver != null && children[0].getTag() == NameRead)
				rewritten[0] = TypedExpr.instanceMethodRead(receiver, method.getSignature().getName(), method, children[0].getType(), at);
			return expand(expr.withExpressions(rewritten), false);
		}
		active.set(key, true);
		final value = substitute(body.value);
		active.remove(key);
		if (prefix.length == 0) {
			if (discarded || node.getType().isVoid() || value.getType().getSemanticKey() == node.getType().getSemanticKey())
				return value;
			// Calls and allocations own their checked result, and a throw cannot complete.
			// Only contextual expressions can take the surrounding type directly.
			return value.getTag()
				.match(Block | SourceIf | Ternary | NullValue) ? value.withType(node.getType()) : TypedExpr.castValue(value, "", node.getType(), pos, true);
		}
		prefix.push(value);
		return TypedExpr.block(prefix, node.getType(), pos);
	}
}
