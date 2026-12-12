/**
	The compile-time constant value attached to a field declaration, or its ordinary/unresolved state.

	- `Ordinary`: a normal runtime field (or a `static inline` field whose initializer cannot be
	  folded to a simple compile-time constant).
	- `Unresolved(reason)`: an `enum abstract` value whose initializer could not be resolved; must
	  never silently become a placeholder zero or null.
	- `NullValue`, `IntValue`, `FloatValue`, `StringValue`, `BoolValue`: resolved literal constants.
	  `FloatValue` carries a normalized `HxFloatPatternText` spelling so backends never depend on
	  host float formatting.
**/
enum TyFieldConstantKind {
	Ordinary;
	Unresolved(reason:String);
	NullValue;
	IntValue(value:Int);
	FloatValue(text:String);
	StringValue(value:String);
	BoolValue(value:Bool);
}

/**
	Immutable shared constant evidence attached to one exact `TyFieldInfo` declaration.

	Why
	- Both `enum abstract` values and ordinary class/abstract `static inline` constants need
	  shared, target-neutral constant facts for switch pattern resolution, constant-pattern type
	  checking, dependency invalidation, and backend pattern lowering.
	- `enumValue` keeps the two categories strictly separate: existing callers of `isEnumValue()`
	  and `project()` (enum-abstract value projection, initializer adaptation, property lowering,
	  and exhaustiveness domains) continue to see only `enum abstract` values, while switch
	  pattern resolvers and backends can inspect `hasResolvedValue()` and `getKind()` for both.
**/
class TyFieldConstant {
	final kind:TyFieldConstantKind;
	final enumValue:Bool;

	public function new(kind:TyFieldConstantKind, enumValue:Bool = true) {
		this.kind = kind;
		this.enumValue = enumValue && !kind.match(Ordinary);
	}

	/** Construct resolved constant evidence for a non-enum-abstract `static inline` field. */
	public static function inlineConstant(kind:TyFieldConstantKind):TyFieldConstant
		return new TyFieldConstant(kind, false);

	public function getKind():TyFieldConstantKind
		return kind;

	/** Whether this constant is a declared value of an `enum abstract` (false for ordinary class inline constants). */
	public function isEnumValue():Bool
		return enumValue;

	/** Whether this constant carries a resolved compile-time literal value usable in switch patterns. */
	public function hasResolvedValue():Bool {
		return switch (kind) {
			case NullValue | IntValue(_) | FloatValue(_) | StringValue(_) | BoolValue(_): true;
			case Ordinary | Unresolved(_): false;
		};
	}

	/** Return the primitive/null `TyType` of a resolved constant value, or null if ordinary/unresolved. */
	public function constantType():Null<TyType> {
		return switch (kind) {
			case NullValue: TyType.fromHintText("Null");
			case IntValue(_): TyType.fromHintText("Int");
			case FloatValue(_): TyType.fromHintText("Float");
			case StringValue(_): TyType.fromHintText("String");
			case BoolValue(_): TyType.fromHintText("Bool");
			case Ordinary | Unresolved(_): null;
		};
	}

	/** Include category, value, and unresolved state in semantic cache revisions. */
	public function getCanonicalIdentity():String {
		return CompilerCacheIdentity.encode(switch (kind) {
			case Ordinary: ["ordinary-field"];
			case Unresolved(reason): ["unresolved-enum-value", reason];
			case NullValue: [enumValue ? "enum-null" : "inline-null"];
			case IntValue(value): [enumValue ? "enum-int" : "inline-int", Std.string(value)];
			case FloatValue(text): [enumValue ? "enum-float" : "inline-float", text];
			case StringValue(value): [enumValue ? "enum-string" : "inline-string", value];
			case BoolValue(value): [enumValue ? "enum-bool" : "inline-bool", value ? "true" : "false"];
		});
	}

	/**
		Project an `enum abstract` constant into an expression literal for expression-position reads.
		Ordinary class `static inline` fields always return `null` so expression-position reads retain
		their existing field-read semantics and type representation.
	**/
	public function project():Null<HxExpr> {
		if (!enumValue)
			return null;
		return switch (kind) {
			case Ordinary: null;
			case Unresolved(reason): throw "unresolved enum-abstract constant: " + reason;
			case NullValue: ENull;
			case IntValue(value): EInt(value);
			case FloatValue(text): EFloat(HxFloatPatternText.value(text));
			case StringValue(value): EString(value);
			case BoolValue(value): EBool(value);
		};
	}
}
