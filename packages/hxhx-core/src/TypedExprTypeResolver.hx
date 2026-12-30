/** Shared type and runtime-target queries bound to the exact lexical and declaration context. */
typedef TypedExprTypeResolver = {
	/** Request-local language policy, applied before operand inference and binding replay. */
	final tracesDisabled:Bool;

	final operationPosition:(Null<HxExpr>, HxPos) -> HxPos;
	final isAbstractType:(type:TyType) -> Bool;
	final callerPosition:TyConversionPosition.Site->TypedExpr;

	/** The switch that `subject.match(pattern)` stands for on an enum value (`TyEnumMatch`); null for an ordinary call. */
	final enumMatch:(expression:HxExpr, diagnosticPosition:HxPos, environment:TyFunctionEnv) -> Null<HxExpr>;

	/** The recorded syntax for a function bind or an abstract call operator, if any. */
	final callRewrite:(expression:HxExpr, diagnosticPosition:HxPos, environment:TyFunctionEnv) -> Null<HxExpr>;

	/** The `@:resolve` / `@:op(a.b)` call that `object.field` stands for when `field` is no member of its abstract. */
	final abstractFieldReader:(object:HxExpr, field:String, diagnosticPosition:HxPos, environment:TyFunctionEnv) -> Null<HxExpr>;

	/** Unwrap `@:callable` abstracts to their applied underlying callable type. */
	final callableTarget:(type:TyType) -> TyType;

	/** Select a callable contract with contextual arguments before replaying its body. */
	final lambdaType:(names:Array<String>, body:HxExpr, argumentTypes:Array<TyType>, signature:Null<HxLambdaSignature>, diagnosticPosition:HxPos,
		environment:TyFunctionEnv) -> TyType;

	final expressionType:(expression:HxExpr, diagnosticPosition:HxPos, environment:TyFunctionEnv, expected:Null<TyType>) -> TyType;

	/**
		Ordinary syntax that builds the `haxe.macro.Expr` or `ComplexType` of a quotation node
		(`macro e`, `macro :T`), the same tree inference typed, with `$v{}` payloads typed in `environment`.
	**/
	final macroQuotation:(quote:HxExpr, diagnosticPosition:HxPos, environment:TyFunctionEnv) -> HxExpr;

	/** A direct method call does not create a stored-method inference occurrence, even when no overload applies. */
	final callTargetType:(expression:HxExpr, diagnosticPosition:HxPos, environment:TyFunctionEnv) -> TyType;

	/** Indexed helpers become exact ordinary calls; their source operands retain their original order and inference facts. */
	final indexedAccess:(expression:HxExpr, diagnosticPosition:HxPos, environment:TyFunctionEnv) -> Null<TypedIndexedAccessResolution>;

	/**
		Completed facts for an authored `++`/`--`/compound update of a declared-index place;
		null for any other occurrence. Only the JavaScript target may project them.
	 */
	final indexedUpdate:(expression:HxExpr, diagnosticPosition:HxPos, environment:TyFunctionEnv) -> Null<TyIndexedUpdatePlan>;

	/** Resolve written local context with the current declaration's exact generic binders. */
	final declaredType:(hint:String, environment:TyFunctionEnv) -> TyType;

	final runtimeTypeTarget:(expression:HxExpr, environment:TyFunctionEnv, namespace:TypedRuntimeTypeNamespace) -> Null<TypedRuntimeTypeTarget>;
	final catchUse:(binding:TyLocalBinding) -> Null<TypedCatchUse>;
	final convertThrownValue:(value:TypedExpr) -> TypedExpr;

	/** Apply the scrutinee enum's exact generic arguments before declaring payload locals. */
	final enumPatternArguments:(input:TyType, name:String, arity:Int, position:HxPos, bareWildcardSuffix:Bool) -> Null<Array<TyType>>;

	/** Replay the same constructor equalities before resolving a guard or body. */
	final caseEquations:(scope:TyFunctionEnv, position:HxPos) -> TyEnumCaseRefinement;

	/** Preserve named-pattern declarations for targets without rewriting source syntax. */
	final switchPatterns:(input:TyType, patterns:Array<HxSwitchPattern>, position:HxPos,
		?extractorType:HxSwitchPattern->Null<TyType>) -> Null<TypedSwitchPatterns>;

	/** Prove constructor coverage against the exact input enum before pattern locals enter scope. */
	final enumSwitchCoverage:(input:TyType, patterns:Array<HxSwitchPattern>, position:HxPos, isCapture:(String, Null<TyType>) -> Bool,
		?extractorType:HxSwitchPattern->Null<TyType>) -> Bool;

	/** Whether `matchedType` itself declares an accessible switch-constant member named `name`. */
	final matchedTypeHasSwitchConstant:(matchedType:Null<TyType>, name:String) -> Bool;

	/** Select an applied constructor using typed arguments without replaying their effects or lexical declarations. */
	final constructorApplication:(constructed:TyType, arguments:Array<TyType>, sources:Array<HxExpr>, environment:Null<TyFunctionEnv>,
		?selected:{declaration:TyDeclarationInfo, slots:Array<TyCallArgumentSlot>}) -> Null<TypedConstructorApplication>;

	/** Replay constructor operand context from its authored path; Unknown denotes a declined positional context. */
	final constructorArgumentContexts:(expression:HxExpr, path:String, sources:Array<HxExpr>, environment:TyFunctionEnv) -> Array<TyType>;

	/** Materialize a selected executable conversion at a written value boundary, retaining the original typed operand. */
	final convertValue:(value:TypedExpr, expected:TyType, ?site:TyConversionPosition.Site) -> TypedExpr;

	/** Undeclared extern members have a written contract even though they own no field storage. */
	final isDynamicMemberWrite:(expression:HxExpr, diagnosticPosition:HxPos, environment:TyFunctionEnv) -> Bool;

	/** Return `peerType` when `expression` references an unshadowed bare member of that enum or enum abstract. */
	final contextualEnumExpected:(expression:HxExpr, peerType:TyType, environment:TyFunctionEnv) -> Null<TyType>;

	/** Validate an instantiated local signature against its final operands with access to declared members. */
	final publishLocalCall:(callable:TyType, arguments:Array<HxExpr>, types:Array<TyType>) -> TyCallArgumentBinding;

	/** Re-publish a retained callback argument binding on its exact slots after operand conversions run. */
	final publishConvertedCallback:(binding:TyCallArgumentBinding, arguments:Array<HxExpr>, types:Array<TyType>) -> TyCallArgumentBinding;
}
