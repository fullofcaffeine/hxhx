package hxhx.macro;

/**
	Even with optional inlining off, cross-target generation expands small abstract
	accessors and factories before computing reachability. Only substitute straight-line
	values. Keep other calls intact, including methods that write the receiver.
**/
class MacroGenerationInline {
	final helpers = new haxe.ds.StringMap<TypedFunction>();
	final index:TyperIndex;
	final active = new haxe.ds.StringMap<Bool>();
	var serial = 0;

	function new(modules:Array<TypedModule>, index:TyperIndex) {
		this.index = index;
		for (module in modules)
			for (cls in module.getTypedClasses())
				for (fn in cls.getFunctions()) {
					final decl = fn.getDeclaration();
					if (decl != null
						&& decl.getIsInline()
						&& !fn.isBodyOmitted()
						&& fn.getEnvironment() != null
						&& index.getAbstractByFullName(decl.getOwner().getCanonicalName()) != null)
						helpers.set(fn.getStableIdentity(), fn);
				}
	}

	public static function lower(modules:Array<TypedModule>, index:TyperIndex):Array<TypedModule> {
		final pass = new MacroGenerationInline(modules, index);
		return [
			for (module in modules)
				module.withTypedClasses([
					for (cls in module.getTypedClasses())
						cls.withMembers({
							functions: [for (fn in cls.getFunctions()) pass.method(fn)],
							fields: cls.getFields(),
							initializers: [
								for (init in cls.getFieldInitializers())
									new TypedFieldInitializer(init.getField(), pass.visit(init.getExpression()))
							]
						})
				])
		];
	}

	function method(fn:TypedFunction):TypedFunction {
		if (fn.isBodyOmitted() || fn.getBody() == null)
			return fn;
		function statement(s:TypedStmt):TypedStmt
			return s.withChildren([for (value in s.getExpressions()) visit(value)], [for (child in s.getStatements()) statement(child)]);
		final body = fn.getBody();
		return fn.withBody(new TypedFunctionBody([for (s in body.getStatements()) statement(s)], body.getSourceFingerprint()));
	}

	function visit(node:TypedExpr):TypedExpr {
		final args = node.getExpressions();
		for (i in 0...args.length)
			args[i] = visit(args[i]);
		final current = args.length > 0 ? node.withExpressions(args) : node;
		final decl = node.getDeclaration();
		if (decl == null || !decl.getIsInline() || !node.getTag().match(Call | NewValue))
			return current;
		final key = decl.getIdentity().getCanonicalKey();
		final fn = helpers.get(key);
		if (fn == null || active.exists(key))
			return current;
		final owner = index.getAbstractByFullName(decl.getOwner().getCanonicalName());
		final statements = fn.getBody().getStatements();
		final params = fn.getEnvironment().getParams();
		final ctor = node.getTag() == NewValue;
		final offset = ctor ? 0 : 1;
		if (statements.length != 1
			|| fn.getDefaults().length != 0
			|| params.length + offset != args.length
			|| owner.getTypeParameterIds().length != 0
			|| decl.getTypeParameterIds().length != 0)
			return current;
		final statement = statements[0];
		if (!statement.getTag().match(Return | Expression) || statement.getExpressions().length != 1)
			return current;
		var result = statement.getExpressions()[0];
		if (ctor) {
			if (result.getTag() != Assign || result.getExpressions()[0].getTag() != ThisValue)
				return current;
			result = result.getExpressions()[1];
		}
		final pos = node.getPosition();
		final bindings = new haxe.ds.StringMap<TypedExpr>();
		final prefix = new Array<TypedExpr>();
		// A later saved argument may mutate a local or replace the receiver.
		// Take those reads at their call-site position, before running that argument.
		var lastEffect = -1;
		for (i in offset...args.length)
			if (!args[i].getTag().match(LocalRead | ThisValue | IntValue | StringValue | BoolValue | FloatValue))
				lastEffect = i;
		function bind(name:String, type:TyType, value:TypedExpr, slot:Int):TypedExpr {
			if (value.getTag().match(IntValue | StringValue | BoolValue | FloatValue)
				|| (slot > lastEffect && value.getTag().match(LocalRead | ThisValue)))
				return value.getType().getSemanticKey() == type.getSemanticKey() ? value : TypedExpr.castValue(value, "", type, pos, true);
			final local = new TyLocalBinding(TyLocalId.forCompilerTemporary(key, "inline", serial++, name), name, type, CompilerTemporary);
			prefix.push(TypedExpr.temporary(name, "", value, TyType.fromHintText("Void"), pos, local));
			return TypedExpr.localRead(name, type, pos, local);
		}
		var receiver:Null<TypedExpr> = null;
		if (!decl.getIsStatic() && !ctor) {
			if (args[0].getTag() != FieldRead || args[0].getExpressions().length != 1)
				return current;
			receiver = bind("this1", owner.getUnderlyingType(), args[0].getExpressions()[0], 0);
		}
		// When a factory forwards each parameter to the same constructor slot,
		// the constructor already preserves argument order and multiplicity.
		var factory = result;
		while (factory.getTag() == NewValue && factory.getExpressions().length == 1 && factory.getExpressions()[0].getTag() == NewValue)
			factory = factory.getExpressions()[0];
		var forwards = decl.getIsStatic() && factory.getTag() == NewValue && factory.getExpressions().length == params.length;
		if (forwards)
			for (i in 0...params.length) {
				final item = factory.getExpressions()[i];
				if (item.getTag() != LocalRead
					|| item.getLocalBindings().length != 1
					|| !item.getLocalBindings()[0].getIdentity().equals(params[i].toBinding().getIdentity()))
					forwards = false;
			}
		for (i in 0...params.length) {
			final param = params[i].toBinding();
			final arg = args[i + offset];
			bindings.set(param.getIdentity().getCanonicalKey(), forwards ? arg : bind(param.getSourceName(), param.getType(), arg, i + offset));
		}
		var supported = true;
		function substitute(expr:TypedExpr):TypedExpr {
			if (expr.getTag() == ThisValue && receiver != null)
				return receiver;
			if (expr.getTag() == LocalRead && expr.getLocalBindings().length == 1) {
				final arg = bindings.get(expr.getLocalBindings()[0].getIdentity().getCanonicalKey());
				if (arg != null)
					return arg;
			}
			final update = expr.getTag() == Unary && (expr.getUnaryOperator() == Increment || expr.getUnaryOperator() == Decrement);
			if (update
				|| expr.getTag().match(Assign | CompoundAssign | Lambda | SourceFunction | ThisValue | ReturnExpr)
				|| expr.getLocalBindings().length != 0)
				supported = false;
			return expr.withExpressions([for (child in expr.getExpressions()) substitute(child)]);
		}
		final expanded = substitute(result);
		if (!supported)
			return current;
		active.set(key, true);
		final value = visit(expanded);
		active.remove(key);
		if (prefix.length == 0)
			return value.withType(node.getType());
		prefix.push(value);
		return TypedExpr.block(prefix, node.getType(), pos);
	}
}
