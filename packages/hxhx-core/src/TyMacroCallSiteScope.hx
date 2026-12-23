/**
	Immutable snapshot of the lexical enclosing scope at one expression-macro call site.

	Why
	- Upstream Haxe 4.3.7 runs expression macros during typing, so `haxe.macro.Context.typeof` and
	  `Context.typeExpr` see enclosing method parameters, local variables, `this`, instance fields,
	  `for` / `catch` / `switch` bindings, nested local functions, and monomorph refinements from
	  earlier statements in the same block.
	- hxhx expands expression macros before full body typing (`ExprMacroExpander`), so typing
	  expressions outside any function environment (`TyperStage.typeStandaloneExpression`) could not
	  see local variables or instance members.
	- Recording the enclosing declaration (`owner`) and the ordered chain of active prefix frames
	  (`frames`, outermost to innermost) lets `TyMacroCallSiteBuilder` reconstruct a speculative
	  `TyFunctionEnv` on demand without mutating request-wide inference state or paying any typing
	  cost for macros that never call `typeof` / `typeExpr`.
**/
enum TyMacroCallSiteOwner {
	/**
		Call site inside a method declaration. When `includeParameters` is `false` (for example
		inside a parameter default initializer), parameters are not yet bound in scope.
	**/
	Method(declaration:HxFunctionDecl, sourceClass:HxClassDecl, includeParameters:Bool);

	/** Call site inside a static or instance field initializer. */
	FieldInitializer(field:HxFieldDecl, sourceClass:HxClassDecl);
}

/**
	One lexical scope layer active at a macro call site, recorded after preceding sibling nodes
	have already been rewritten by earlier macro expansions.
**/
enum TyMacroScopeFrame {
	/** Statements in an enclosing block that precede the call site. */
	BlockStatements(statements:Array<HxStmt>);

	/** Expressions in an enclosing expression block (`ESourceGroup`, `EWhile`) before the call site. */
	ExprBlock(expressions:Array<HxExpr>);

	/** Expressions already evaluated in the current scope without opening a nested lexical block. */
	ExprPrefix(expressions:Array<HxExpr>);

	/** Enclosing `while` / `do-while` loop body (establishes a `Loop` control target). */
	LoopBody;

	/** Enclosing `for (name in iterable)` statement header. */
	ForIn(name:String, iterable:HxExpr, position:HxPos);

	/** Enclosing `for (keyName => valueName in iterable)` statement header. */
	ForKeyValue(keyName:String, valueName:String, iterable:HxExpr, position:HxPos);

	/** Enclosing `catch (name:typeHint)` handler header. */
	Catch(name:String, typeHint:String, position:HxPos);

	/** Enclosing `switch (scrutinee) { case pattern: ... }` branch header. */
	SwitchCase(scrutinee:HxExpr, pattern:HxSwitchPattern, position:HxPos);

	/** Enclosing expression-level `for` loop (`ESourceFor`) header. */
	SourceFor(binding:HxForBinding, iterable:HxExpr, position:HxPos);

	/** Enclosing local `function` expression (`ESourceFunction`) header and defaults. */
	LocalFunction(facts:HxSourceFunction, defaults:Array<HxExpr>, position:HxPos);

	/** Enclosing lambda (`ELambda`) parameter list and optional written signature. */
	Lambda(arguments:Array<String>, signature:Null<HxLambdaSignature>, position:HxPos);

	/** Enclosing array comprehension (`EArrayComprehension`) binding and optional guard. */
	ArrayComprehension(name:String, iterable:HxExpr, guardExpr:Null<HxExpr>, position:HxPos);
}

/**
	Frozen call-site scope passed from `ExprMacroExpander` to `MacroTypeServices` (and to receiver
	inference for instance / `@:resolve` macro selection).
**/
class TyMacroCallSiteScope {
	final owner:TyMacroCallSiteOwner;
	final frames:Array<TyMacroScopeFrame>;

	public function new(owner:TyMacroCallSiteOwner, frames:Array<TyMacroScopeFrame>) {
		this.owner = owner;
		this.frames = frames == null ? [] : frames.copy();
	}

	/** Enclosing method or field initializer owning this call site. */
	public function getOwner():TyMacroCallSiteOwner
		return owner;

	/** Active scope frames ordered from outermost to innermost. */
	public function getFrames():Array<TyMacroScopeFrame>
		return frames.copy();
}
