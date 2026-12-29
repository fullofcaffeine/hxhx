/** Evidence for one operand or compound-result conversion, including executable abstract methods. */
private enum BinaryConversionEvidence {
	Implicit(plan:TyImplicitConversionPlan);
	Method(plan:TyAbstractMethodConversion, result:TyImplicitConversionPlan);
	NullableMethod(plan:TyAbstractMethodConversion);
	Structural;
	NullableComparison;
	ViaHeader(via:TyType, headerPlan:TyImplicitConversionPlan);
}

/**
	Retain the conversion selected while checking an abstract binary declaration.
	Header conversions precede executable methods. Method calls remain typed calls,
	so lowering can evaluate them with their source operand before the next operand.
	This composition does not add recursive method lookup to the header selector.
 */
class TyAbstractBinaryConversion {
	final actual:TyType;
	final expected:TyType;
	final evidence:BinaryConversionEvidence;

	function new(actual:TyType, expected:TyType, evidence:BinaryConversionEvidence) {
		this.actual = actual;
		this.expected = expected;
		this.evidence = evidence;
	}

	static function fitsViaType(index:TyperIndex, via:TyType, actual:TyType):Bool {
		if (via == null || actual == null || via.hasUnknownComponent() || actual.hasUnknownComponent())
			return false;
		if (actual.isNullable() && !via.isNullable())
			return false;
		final revealedVia = TyAliasExpansion.reveal(via.isNullable() ? via.unwrapNull() : via);
		final revealedActual = TyAliasExpansion.reveal(actual.isNullable() ? actual.unwrapNull() : actual);
		if (revealedVia.getDisplay() == "Float" && revealedActual.getDisplay() == "Int")
			return true;
		if (revealedVia.isAnonymous() || revealedVia.isFunction())
			return TyStructuralConstraint.constrain(index, new TyInferenceSolver("abstract-binary-arg"), TyInferenceSolver.fromType(actual), via);
		return false;
	}

	/** Equality overloads can receive literal null only on a nullable side.
		A typed operand of the same underlying type keeps its original value. */
	@:allow(TyAbstractBinaryBinding)
	static function comparison(index:TyperIndex, expected:TyType, actual:TyType):Null<TyAbstractBinaryConversion> {
		if (actual.isNullLiteral())
			return expected.isNullable() ? new TyAbstractBinaryConversion(actual, expected, NullableComparison) : null;
		if (actual.isNullable() != expected.isNullable() && TyAssignmentCompatibility.sameType(actual.unwrapNull(), expected.unwrapNull()))
			return new TyAbstractBinaryConversion(actual, expected, NullableComparison);
		return select(index, expected, actual);
	}

	public static function select(index:TyperIndex, expected:TyType, actual:TyType):Null<TyAbstractBinaryConversion> {
		final implicit = TyImplicitConversionPlan.select(index, expected, actual);
		if (implicit != null)
			return new TyAbstractBinaryConversion(actual, expected, Implicit(implicit));
		final method = TyAbstractMethodConversion.select(index, expected, actual);
		if (method != null) {
			final output = method.getResultType();
			// The call keeps its declared result, including any outer nullability.
			if (output.isNullable() != expected.isNullable()
				&& TyAssignmentCompatibility.sameType(output.unwrapNull(), expected.unwrapNull()))
				return new TyAbstractBinaryConversion(actual, expected, NullableMethod(method));
			final result = TyImplicitConversionPlan.select(index, expected, output);
			return result == null ? null : new TyAbstractBinaryConversion(actual, expected, Method(method, result));
		}
		if (index == null || expected == null || actual == null || expected.hasUnknownComponent() || actual.hasUnknownComponent())
			return null;
		final revealedExpected = TyAliasExpansion.reveal(expected.isNullable() ? expected.unwrapNull() : expected);
		// Contravariant function arguments or structural records directly satisfying a parameter
		// (e.g. `Handler<Base>` passed to `Handler<Derived>` on `@:op(x += y)`).
		if ((revealedExpected.isFunction() || revealedExpected.isAnonymous())
			&& TyStructuralConstraint.constrain(index, new TyInferenceSolver("abstract-binary-arg"), TyInferenceSolver.fromType(actual), expected))
			return new TyAbstractBinaryConversion(actual, expected, Structural);
		// Unique abstract `from` header whose declared source accepts `actual` via numeric
		// widening (`Int -> Float -> Meters`) or structural assignment (`{i:Int} -> Foo -> Bar`).
		// Keep `expected` nullability intact (matching `TyImplicitConversionPlan`) and compose
		// the intermediate conversion with the exact `from` header plan so backends receive an
		// explicit widening/structural step followed by the representation-preserving header cast.
		final expectedIdentity = revealedExpected.getNominalIdentity();
		final expectedAbstract = expectedIdentity == null ? null : index.getAbstractByFullName(expectedIdentity.getCanonicalName());
		if (expectedAbstract != null && expectedAbstract.getTypeParameterIds().length == revealedExpected.getTypeArguments().length) {
			final bindings = TyTypeSubstitution.bind(expectedAbstract.getTypeParameterIds(), revealedExpected.getTypeArguments(),
				expectedAbstract.getIdentity().getCanonicalName());
			var matched:Null<TyType> = null;
			for (declared in expectedAbstract.getImplicitFromTypes()) {
				final applied = TyTypeSubstitution.apply(declared, bindings);
				if (!fitsViaType(index, applied, actual))
					continue;
				if (matched != null && matched.getSemanticKey() != applied.getSemanticKey())
					return null;
				matched = applied;
			}
			if (matched != null) {
				final headerPlan = TyImplicitConversionPlan.select(index, expected, matched);
				if (headerPlan != null)
					return new TyAbstractBinaryConversion(actual, expected, ViaHeader(matched, headerPlan));
			}
		}
		return null;
	}

	/** Scores choose argument orientation within one declaration, never priority between declarations. */
	public function getScore():Int
		return switch evidence {
			case Implicit(plan): plan.getScore();
			case NullableComparison: 4; // Equal underlying types tie an exact match, preserving source order.
			default: 2;
		};

	public function getExpectedType():TyType
		return expected;

	/** Replay checks the selected input before treating its output as converted argument evidence. */
	public function getActualType():TyType
		return actual;

	/** Existing plans validate the exact source type before publishing a cast or method call. */
	public function apply(expression:TypedExpr, caller:Void->TypedExpr):TypedExpr
		return switch evidence {
			case Implicit(plan): plan.apply(expression);
			case NullableComparison:
				if (!TyAssignmentCompatibility.sameType(expression.getType(), actual))
					throw "equality operand changed after overload selection";
				actual.isNullLiteral() ? expression.withType(expected) : expression;
			case NullableMethod(plan): plan.apply(expression, plan.getDeclaration().hasCallerPosition ? caller() : null);
			case Method(plan, result): result.apply(plan.apply(expression, plan.getDeclaration().hasCallerPosition ? caller() : null));
			case Structural:
				TypedExpr.castValue(expression, expected.getDisplay(), expected, expression.getPosition(), false);
			case ViaHeader(via, headerPlan):
				headerPlan.apply(TypedExpr.castValue(expression, via.getDisplay(), via, expression.getPosition(), false));
		};
}
