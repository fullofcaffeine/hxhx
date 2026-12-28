/**
	Retain typed switch extractor expressions alongside authored patterns.

	In Haxe, an extractor pattern (`expr => innerPattern`) evaluates `expr` with `_`
	bound to the currently matched value, then tests and binds `innerPattern`
	against the extractor result. The authored pattern keeps its source text for
	macros and fingerprints, while the typed switch stores one packed operand per
	`PExtractor` occurrence in deterministic pre-order. Each packed operand pairs
	the extractor's `_` local binding with the typed extractor expression so capture
	analysis, abstract-operator lowering, inline expansion, and shared control
	lowering all observe the exact same typed expression and local identity.
**/
class TypedSwitchExtractors {
	/** True when any case pattern contains an extractor at any nesting depth. */
	public static function has(patterns:Array<HxSwitchPattern>):Bool {
		if (patterns != null)
			for (pattern in patterns)
				if (hasInPattern(pattern))
					return true;
		return false;
	}

	/** True when this pattern or any nested sub-pattern contains an extractor. */
	public static function hasInPattern(pattern:HxSwitchPattern):Bool {
		if (pattern == null)
			return false;
		return switch pattern {
			case PExtractor(_, _): true;
			case PGuard(inner, _) | PCapture(_, inner) | PUnsupportedPattern(inner): hasInPattern(inner);
			case PEnumExtract(_, children) | PObject(_, children) | PArray(children) | POr(children):
				if (children == null)
					return false;
				for (child in children)
					if (hasInPattern(child))
						return true;
				false;
			case _: false;
		};
	}

	/** Count `PExtractor` occurrences across all cases in pre-order. */
	public static function count(patterns:Array<HxSwitchPattern>):Int {
		var total = 0;
		if (patterns != null)
			for (pattern in patterns)
				total += countInPattern(pattern);
		return total;
	}

	/** Count `PExtractor` occurrences in one pattern in pre-order (outer before inner). */
	public static function countInPattern(pattern:HxSwitchPattern):Int {
		if (pattern == null)
			return 0;
		return switch pattern {
			case PExtractor(_, inner): 1 + countInPattern(inner);
			case PGuard(inner, _) | PCapture(_, inner) | PUnsupportedPattern(inner): countInPattern(inner);
			case PEnumExtract(_, children) | PObject(_, children) | PArray(children) | POr(children):
				var total = 0;
				if (children != null)
					for (child in children)
						total += countInPattern(child);
				total;
			case _: 0;
		};
	}

	/**
		Pack one extractor's `_` placeholder declaration and typed expression as a
		single child operand of `SwitchExpr` or `TypedStmt.Switch`.

		Storing the declaration on the authored switch keeps `TypedCapturePlan`
		accounted for before lowering, including closures inside the extractor that
		capture `_` or enclosing locals. Synthetic untyped trees without a function
		environment may omit `inputBinding`; executable lowering requires it.
	**/
	public static function pack(inputBinding:Null<TyLocalBinding>, expression:TypedExpr, position:Null<HxPos>):TypedExpr {
		if (inputBinding == null)
			return TypedExpr.block([expression], expression.getType(), position);
		final decl = TypedExpr.variableDeclarations([
			TypedExpr.variableDeclaration(inputBinding.getSourceName(), inputBinding.getType().getCanonicalDisplay(), null, false, false,
				inputBinding.getType(), position, inputBinding)
		], TyType.fromHintText("Void"), position);
		return TypedExpr.block([decl, expression], expression.getType(), position);
	}

	/** Extract the `_` input binding and typed expression from a packed extractor operand. */
	public static function unpack(entry:TypedExpr):{final input:TyLocalBinding; final expression:TypedExpr;} {
		if (entry == null || entry.getTag() != Block)
			throw "typed switch extractor requires its packed block operand";
		final children = entry.getExpressions();
		if (children.length != 2 || children[0].getTag() != VariableDeclarations)
			throw "typed switch extractor requires its exact input binding and expression";
		final declarations = children[0].getExpressions();
		if (declarations.length != 1 || declarations[0].getLocalBindings().length != 1)
			throw "typed switch extractor input declaration must own exactly one binding";
		return {input: declarations[0].getLocalBindings()[0], expression: children[1]};
	}

	/** Compare operands within a single input column. Only the placeholder
		is interchangeable across occurrences. In particular, a declaration
		inside a block must retain its own identity. Normalize qualification of
		a selected static method only on this comparison copy. */
	public static function comparisonKey(entry:TypedExpr):String {
		final operand = unpack(entry);
		final input = operand.input.getIdentity();
		function normalize(node:TypedExpr):TypedExpr {
			if (node.getTag() == LocalRead && node.getLocalBindings()[0]?.getIdentity().getCanonicalKey() == input.getCanonicalKey())
				return TypedExpr.localRead("_", node.getType(), null);
			final children = node.getExpressions();
			if (children.length == 0)
				return node;
			final decl = node.getDeclaration();
			if (node.getTag() == Call
				&& decl != null
				&& decl.getIsStatic()
				&& !decl.getIsEnumConstructor()
				&& node.getExtensionProvider() == null
				&& children[0].getTag().match(NameRead | FieldRead)) {
				final callee = TypedExpr.staticMethodRead(decl.getSignature().getName(), decl, children[0].getType(), null, false);
				return TypedExpr.call(callee, [for (arg in children.slice(1)) normalize(arg)], decl, node.getType(), null);
			}
			return node.withExpressions([for (child in children) normalize(child)]);
		}
		return CompilerTypedTreeRevision.expression(input.getOwnerIdentity(), normalize(operand.expression));
	}

	/** Read the aligned extractor slice after the switch scrutinee, branches, and optional guards. */
	public static function children(patterns:Array<HxSwitchPattern>, values:Array<TypedExpr>, offset:Int):Array<TypedExpr> {
		final guardCount = TypedSwitchGuards.has(patterns) ? patterns.length : 0;
		final extractorCount = count(patterns);
		if (values.length != offset + guardCount + extractorCount)
			throw "typed switch lost its aligned extractor operands";
		return values.slice(offset + guardCount);
	}
}
