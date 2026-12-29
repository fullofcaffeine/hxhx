package hxhx.macro;

/**
	Describe a helper as a value before copying any caller operands. A return ends
	this invocation only. Decline unsupported control flow rather than transferring
	a jump, capture or declaration identity to a different function.
**/
class MacroInlineBody {
	public final value:TypedExpr;

	final reads = new haxe.ds.StringMap<Int>();
	final writes = new haxe.ds.StringMap<Bool>();
	final delayed = new haxe.ds.StringMap<Bool>();
	var afterEffect = false;

	public var delayedReceiver(default, null) = false;

	var supported = true;

	function new(value:TypedExpr) {
		this.value = value;
		inspect(value);
	}

	public static function prepare(fn:TypedFunction, constructor:Bool):Null<MacroInlineBody> {
		final statements = fn.getBody().getStatements();
		final result = fn.getEnvironment().getReturnType();
		var body = sequence(statements, result);
		if (body == null)
			return null;
		if (constructor) {
			if (body.getTag() != Assign || body.getExpressions()[0].getTag() != ThisValue)
				return null;
			body = body.getExpressions()[1];
		}
		final plan = new MacroInlineBody(body);
		return plan.supported ? plan : null;
	}

	/** A chain of guards with returning arms becomes a single value-producing conditional. */
	static function sequence(statements:Array<TypedStmt>, type:TyType):Null<TypedExpr> {
		final items = new Array<TypedExpr>();
		final unit = TyType.fromHintText("Void");
		var complete = type.isVoid();
		for (i in 0...statements.length) {
			final statement = statements[i];
			final values = statement.getExpressions();
			final children = statement.getStatements();
			final pos = statement.getPosition();
			final bindings = statement.getLocalBindings();
			switch statement.getTag() {
				case Return | ReturnVoid | Throw:
					if (statement.getTag() == Throw)
						items.push(TypedExpr.throwExpr(values[0], pos));
					else if (values.length != 0) {
						// Preserve the result context that the exporter normally supplies at a return.
						final value = values[0];
						items.push(value.getTag().match(Ternary | NullValue) ? value.withType(type) : value);
					}
					complete = true;
					break;
				case Expression:
					items.push(values[0]);
				case Var:
					if (bindings.length != 1
						|| values.length != 1
						|| Lambda.exists(statement.getMetadata(), entry -> entry != "__hxhx_local_final"))
						return null;
					items.push(TypedExpr.temporary(bindings[0].getSourceName(), "", values[0], unit, pos, bindings[0]));
				case Block:
					final block = sequence(children, type);
					if (block == null || i + 1 != statements.length)
						return null;
					items.push(block);
					complete = true;
				case If:
					if (children.length == 2 && i + 1 != statements.length)
						return null;
					final yes = sequence([children[0]], type);
					final singleArm = type.isVoid() && children.length == 1 && i + 1 == statements.length;
					final no = singleArm ? null : sequence(children.length == 2 ? [children[1]] : statements.slice(i + 1), type);
					if (yes == null || (!singleArm && no == null) || (type.isVoid() && i + 1 != statements.length))
						return null;
					items.push(TypedExpr.sourceIf(values[0], yes, no, type, pos));
					complete = true;
					break;
				case ForIn:
					if (bindings.length != 1 || values.length != 1 || statement.getControlTarget() == null || exits(children[0]))
						return null;
					final loop = sequence(children, unit);
					if (loop == null)
						return null;
					items.push(TypedExpr.sourceFor(HxForBinding.fromNames(statement.getNames()), values[0], loop, unit, pos, bindings,
						statement.getControlTarget()));
				default:
					return null;
			}
		}
		if (!complete)
			return null;
		return items.length == 1 ? items[0] : TypedExpr.block(items, type, null);
	}

	static function exits(statement:TypedStmt):Bool {
		if (statement.getTag().match(Return | ReturnVoid | Break | Continue))
			return true;
		for (child in statement.getStatements())
			if (exits(child))
				return true;
		return false;
	}

	function inspect(node:TypedExpr):Void {
		final args = node.getExpressions();
		final locals = node.getLocalBindings();
		final field = node.getFieldInfo();
		final method = node.getDeclaration();
		final implicitCall = node.getTag() == Call && method != null && !method.getIsStatic() && args.length > 0 && args[0].getTag() == NameRead;
		if (afterEffect
			&& (node.getTag() == ThisValue || implicitCall || (node.getTag() == NameRead && field != null && !field.getIsStatic())))
			delayedReceiver = true;
		if (node.getTag() == LocalRead) {
			final key = locals[0].getIdentity().getCanonicalKey();
			reads.set(key, (reads.get(key) ?? 0) + 1);
			if (afterEffect)
				delayed.set(key, true);
		} else if ((locals.length > 0 && !node.getTag().match(Temporary | SourceFor | VariableDeclaration))
			|| (node.getTag() == SourceFor && (locals.length != 1 || args.length != 2))
			|| node.getTag().match(SuperValue | ReturnExpr | BreakExpr | ContinueExpr | SourceFunction | Lambda)
			|| (node.getTag() == VariableDeclaration && node.getVariableIsStatic()))
			supported = false;
		final update = node.getTag().match(Assign | CompoundAssign)
			|| (node.getTag() == Unary && (node.getUnaryOperator() == Increment || node.getUnaryOperator() == Decrement));
		if (update) {
			final target = args[0];
			if (target.getTag() == ThisValue)
				supported = false;
			if (target.getTag() == LocalRead)
				writes.set(target.getLocalBindings()[0].getIdentity().getCanonicalKey(), true);
		}
		// A call can run a closure that reassigns a caller local. A repeated read
		// inside a loop can likewise occur after effects from a prior iteration.
		if (node.getTag().match(SourceFor | WhileExpr | ControlWhile))
			afterEffect = true;
		for (arg in args)
			inspect(arg);
		if (update || node.getTag().match(Call | NewValue | TraceCall | ArrayAppend | MapInsert))
			afterEffect = true;
	}

	/** A written parameter needs independent storage even when its initial value is constant. */
	public function canSubstitute(key:String, value:TypedExpr, laterEffect:Bool):Bool {
		if (writes.exists(key))
			return false;
		if (value.getTag().match(IntValue | StringValue | BoolValue | FloatValue | NullValue))
			return true;
		return !laterEffect
			&& !delayed.exists(key)
			&& (value.getTag().match(LocalRead | ThisValue) || (reads.get(key) == 1 && pure(value)));
	}

	/** Only pure arithmetic and local snapshots can move into a single use. */
	public static function pure(node:TypedExpr):Bool {
		switch node.getTag() {
			case LocalRead | ThisValue | IntValue | StringValue | BoolValue | FloatValue | NullValue:
				return true;
			case Parenthesized | Ternary | Block | Temporary:
			case Binary:
				if (node.getTexts()[0] == "%" || node.getTexts()[0] == "/" || node.getType().getDisplay() == "String")
					return false;
			default:
				return false;
		}
		for (item in node.getExpressions())
			if (!pure(item))
				return false;
		return true;
	}
}
