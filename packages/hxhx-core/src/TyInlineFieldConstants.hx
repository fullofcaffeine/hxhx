import haxe.ds.StringMap;
import TyFieldConstant.TyFieldConstantKind;

/**
	Fold compile-time constant initializers on ordinary class and abstract `static inline` fields
	during `TyperIndex` signature publication.

	Why
	- Haxe allows `static inline var` and `static inline final` fields whose initializers are
	  compile-time constants (for example `utest.TestData.AccessoryName.SETUP_NAME = "setup"`) to
	  appear as `switch` case patterns.
	- Folding these constants once in the shared declaration index gives switch pattern resolution,
	  constant-pattern type checking, dependency tracking, and every backend one immutable fact
	  without duplicating expression evaluation or folding non-inline runtime fields.

	What
	- Only `static inline` fields that are NOT `enum abstract` values (`__hxhx_enum_abstract_value`)
	  are considered.
	- Supports literals (`null`, `Bool`, `Int`, `Float`, `String`), parenthesized expressions,
	  same-class constant aliases (`EIdent`/`EEnumValue`), prefix unary operators (`-`, `!`, `~`),
	  and pure binary arithmetic/string/bitwise/logical/comparison folding on resolved constants
	  (guarding division/modulo by zero and non-finite floats).
	- Respects declared `Float` types (`static inline var F:Float = 1` becomes `FloatValue("1.0")`,
	  matching Haxe 4.3.7 where `case K.F:` on an `Int` scrutinee fails with `Float should be Int`).
	- Anything non-constant, unsupported, or cyclic returns `Ordinary` (never `Unresolved`), so
	  ordinary field typing and switch diagnostics handle those cases cleanly.
**/
class TyInlineFieldConstants {
	final owner:TyNominalTypeId;
	final declarations = new StringMap<HxFieldDecl>();
	final declaredTypes:StringMap<TyType>;
	final resolved = new StringMap<TyFieldConstant>();
	final active = new StringMap<Bool>();

	public function new(owner:TyNominalTypeId, fields:Array<HxFieldDecl>, declaredTypes:StringMap<TyType>) {
		this.owner = owner;
		this.declaredTypes = declaredTypes;
		for (field in fields) {
			final metadata = HxFieldDecl.getMetadata(field);
			if (!HxFieldDecl.getIsStatic(field) || !hasMetadata(metadata, "inline") || hasMetadata(metadata, "__hxhx_enum_abstract_value"))
				continue;
			final name = HxFieldDecl.getName(field);
			if (!declarations.exists(name))
				declarations.set(name, field);
		}
	}

	static function hasMetadata(metadata:Array<String>, name:String):Bool {
		if (metadata == null)
			return false;
		for (entry in metadata) {
			var clean = entry == null ? "" : StringTools.trim(entry);
			while (StringTools.startsWith(clean, "@") || StringTools.startsWith(clean, ":"))
				clean = clean.substr(1);
			if (clean == name)
				return true;
		}
		return false;
	}

	static inline function ordinary():TyFieldConstant
		return new TyFieldConstant(Ordinary);

	static function floatConstant(value:Float):TyFieldConstant {
		if (!Math.isFinite(value))
			return ordinary();
		return TyFieldConstant.inlineConstant(FloatValue(HxFloatPatternText.of(null, value, false)));
	}

	static function negateFloatText(text:String):TyFieldConstant {
		final negated = StringTools.startsWith(text, "-") ? text.substr(1) : "-" + text;
		return Math.isFinite(HxFloatPatternText.value(negated)) ? TyFieldConstant.inlineConstant(FloatValue(negated)) : ordinary();
	}

	// Return `Math.NaN` for non-numeric constants instead of `Null<Float>` so `TyInlineFieldConstants`
	// keeps a closed OCaml function signature (`float`) inside the `TyperIndex` recursive module group.
	static function numericValue(kind:TyFieldConstantKind):Float {
		return switch (kind) {
			case IntValue(value): value;
			case FloatValue(text): HxFloatPatternText.value(text);
			case _: Math.NaN;
		};
	}

	/** Resolve lazily with cycle protection so same-class constant aliases share one result. */
	public function resolve(name:String):TyFieldConstant {
		final cached = resolved.get(name);
		if (cached != null)
			return cached;
		final field = declarations.get(name);
		if (field == null || active.exists(name))
			return ordinary();
		active.set(name, true);
		final initializer = HxFieldDecl.getInit(field);
		final evaluated = initializer == null ? ordinary() : evaluate(initializer);
		final checked = coerceToDeclaredType(evaluated, declaredTypes.get(name));
		active.remove(name);
		resolved.set(name, checked);
		return checked;
	}

	function coerceToDeclaredType(constant:TyFieldConstant, declared:Null<TyType>):TyFieldConstant {
		if (!constant.hasResolvedValue() || declared == null || declared.isUnknown() || declared.isDynamic())
			return constant;
		final revealed = TyAliasExpansion.revealNonNullable(declared);
		if (revealed.isUnknown() || revealed.isDynamic())
			return constant;
		return switch (revealed.getSemanticKey()) {
			case "primitive:Float":
				switch (constant.getKind()) {
					case IntValue(value): floatConstant(value);
					case FloatValue(_) | NullValue: constant;
					case _: ordinary();
				}
			case "primitive:Int":
				switch (constant.getKind()) {
					case IntValue(_) | NullValue: constant;
					case _: ordinary();
				}
			case "primitive:String":
				switch (constant.getKind()) {
					case StringValue(_) | NullValue: constant;
					case _: ordinary();
				}
			case "primitive:Bool":
				switch (constant.getKind()) {
					case BoolValue(_) | NullValue: constant;
					case _: ordinary();
				}
			case _:
				constant.getKind().match(NullValue) ? constant : ordinary();
		};
	}

	function evaluate(expression:HxExpr):TyFieldConstant {
		return switch (expression) {
			case ENull:
				TyFieldConstant.inlineConstant(NullValue);
			case EBool(value):
				TyFieldConstant.inlineConstant(BoolValue(value));
			case EInt(value):
				TyFieldConstant.inlineConstant(IntValue(value));
			case EFloat(value):
				floatConstant(value);
			case EString(value):
				TyFieldConstant.inlineConstant(StringValue(value));
			case EParenthesized(inner, _):
				evaluate(inner);
			case EIdent(reference) | EEnumValue(reference):
				resolve(reference);
			case EUnop(op, Prefix, inner):
				final folded = foldUnary(op, evaluate(inner).getKind());
				folded.match(Ordinary) ? ordinary() : TyFieldConstant.inlineConstant(folded);
			case EBinop(op, left, right):
				final folded = foldBinary(op, evaluate(left).getKind(), evaluate(right).getKind());
				folded.match(Ordinary) ? ordinary() : TyFieldConstant.inlineConstant(folded);
			case _:
				ordinary();
		};
	}

	/** Shared pure prefix unary folding for compile-time constants (`static inline` and `enum abstract`). */
	public static function foldUnary(op:HxUnaryOperator, inner:TyFieldConstantKind):TyFieldConstantKind {
		return switch (op) {
			case Negate:
				switch (inner) {
					case IntValue(value): IntValue(-value);
					case FloatValue(text): negateFloatText(text).getKind();
					case _: Ordinary;
				}
			case LogicalNot:
				switch (inner) {
					case BoolValue(value): BoolValue(!value);
					case _: Ordinary;
				}
			case BitwiseNot:
				switch (inner) {
					case IntValue(value): IntValue(~value);
					case _: Ordinary;
				}
			case Increment | Decrement:
				Ordinary;
		};
	}

	/** Shared pure binary folding for compile-time constants (`static inline` and `enum abstract`). */
	public static function foldBinary(op:String, left:TyFieldConstantKind, right:TyFieldConstantKind):TyFieldConstantKind {
		return evaluateBinary(op, left, right).getKind();
	}

	static function evaluateBinary(op:String, left:TyFieldConstantKind, right:TyFieldConstantKind):TyFieldConstant {
		return switch (op) {
			case "+":
				switch ([left, right]) {
					case [StringValue(a), StringValue(b)]:
						TyFieldConstant.inlineConstant(StringValue(a + b));
					case [StringValue(a), IntValue(b)]:
						TyFieldConstant.inlineConstant(StringValue(a + Std.string(b)));
					case [IntValue(a), StringValue(b)]:
						TyFieldConstant.inlineConstant(StringValue(Std.string(a) + b));
					case [StringValue(a), BoolValue(b)]:
						TyFieldConstant.inlineConstant(StringValue(a + (b ? "true" : "false")));
					case [BoolValue(a), StringValue(b)]:
						TyFieldConstant.inlineConstant(StringValue((a ? "true" : "false") + b));
					case [IntValue(a), IntValue(b)]:
						TyFieldConstant.inlineConstant(IntValue(a + b));
					case _: final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) ? floatConstant(a +
							b) : ordinary();
				}
			case "-":
				switch ([left, right]) {
					case [IntValue(a), IntValue(b)]:
						TyFieldConstant.inlineConstant(IntValue(a - b));
					case _: final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) ? floatConstant(a - b) : ordinary();
				}
			case "*":
				switch ([left, right]) {
					case [IntValue(a), IntValue(b)]:
						TyFieldConstant.inlineConstant(IntValue(a * b));
					case _: final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) ? floatConstant(a * b) : ordinary();
				}
			case "/": final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) && b != 0.0 ? floatConstant(a / b) : ordinary();
			case "%":
				switch ([left, right]) {
					case [IntValue(a), IntValue(b)]:
						b == 0 ? ordinary() : TyFieldConstant.inlineConstant(IntValue(a % b));
					case _: final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) && b != 0.0 ? floatConstant(a % b) : ordinary();
				}
			case "&":
				switch ([left, right]) {
					case [IntValue(a), IntValue(b)]: TyFieldConstant.inlineConstant(IntValue(a & b));
					case _: ordinary();
				}
			case "|":
				switch ([left, right]) {
					case [IntValue(a), IntValue(b)]: TyFieldConstant.inlineConstant(IntValue(a | b));
					case _: ordinary();
				}
			case "^":
				switch ([left, right]) {
					case [IntValue(a), IntValue(b)]: TyFieldConstant.inlineConstant(IntValue(a ^ b));
					case _: ordinary();
				}
			case "<<":
				switch ([left, right]) {
					case [IntValue(a), IntValue(b)]: TyFieldConstant.inlineConstant(IntValue(a << b));
					case _: ordinary();
				}
			case ">>":
				switch ([left, right]) {
					case [IntValue(a), IntValue(b)]: TyFieldConstant.inlineConstant(IntValue(a >> b));
					case _: ordinary();
				}
			case ">>>":
				switch ([left, right]) {
					case [IntValue(a), IntValue(b)]: TyFieldConstant.inlineConstant(IntValue(a >>> b));
					case _: ordinary();
				}
			case "&&":
				switch ([left, right]) {
					case [BoolValue(a), BoolValue(b)]: TyFieldConstant.inlineConstant(BoolValue(a && b));
					case _: ordinary();
				}
			case "||":
				switch ([left, right]) {
					case [BoolValue(a), BoolValue(b)]: TyFieldConstant.inlineConstant(BoolValue(a || b));
					case _: ordinary();
				}
			case "==":
				evaluateEquality(left, right, false);
			case "!=":
				evaluateEquality(left, right, true);
			case "<": final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) ? TyFieldConstant.inlineConstant(BoolValue(a < b)) : ordinary();
			case "<=": final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) ? TyFieldConstant.inlineConstant(BoolValue(a <= b)) : ordinary();
			case ">": final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) ? TyFieldConstant.inlineConstant(BoolValue(a > b)) : ordinary();
			case ">=": final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) ? TyFieldConstant.inlineConstant(BoolValue(a >= b)) : ordinary();
			case _:
				ordinary();
		};
	}

	static function evaluateEquality(left:TyFieldConstantKind, right:TyFieldConstantKind, negate:Bool):TyFieldConstant {
		final equal:Null<Bool> = switch ([left, right]) {
			case [NullValue, NullValue]: true;
			case [NullValue, IntValue(_) | FloatValue(_) | StringValue(_) | BoolValue(_)] |
				[IntValue(_) | FloatValue(_) | StringValue(_) | BoolValue(_), NullValue]: false;
			case [BoolValue(a), BoolValue(b)]: a == b;
			case [StringValue(a), StringValue(b)]: a == b;
			case _: final a = numericValue(left); final b = numericValue(right); Math.isFinite(a) && Math.isFinite(b) ? a == b : null;
		};
		return equal == null ? ordinary() : TyFieldConstant.inlineConstant(BoolValue(negate ? !equal : equal));
	}
}
