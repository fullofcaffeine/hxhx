package hxhx.macro;

import hxhx.macro.ExprMacroDispatch;

/**
	Shared macro-runtime session contract for Stage4 bring-up.

	Why
	- Stage3 orchestration needs one call surface regardless of whether macros run
	  in-process or via the external host.
	- On the OCaml backend, structural typedefs lower to `HxAnon` access, which is
	  safe for session wrappers. Using an interface here produced unsafe record
	  casts once a concrete session carried extra instance fields.

	What
	- Defines the exact callable surface Stage3 and expr-macro expansion need:
	  run, hook dispatch, string expr expansion, selected-declaration dispatch,
	  project-macro plugin loading, and close.
	- `expandExpr` is the exact-text route used by builtin and registered
	  no-argument expressions. `expandSelected` is the structured route for a call
	  whose declaration was selected before typing; it carries authored argument
	  syntax and returns syntax or an explicit `Unavailable` reason.

	How
	- Runtime factories return exact-shape anonymous objects matching this typedef.
	- Concrete implementations can keep private state internally without exposing a
	  backend-sensitive object layout through the public session contract.
**/
typedef MacroRuntimeSession = {
	/** Only interpreted sessions can prepare source declarations without native artifacts. */
	final ?interp:HxhxMacroInterpRuntime;

	function run(expr:String):String;

	/** Project plugins share the program and type handles from after typing until close. */
	final ?bindHookProgram:(modules:Array<TypedModule>, index:TyperIndex, loader:ModuleLoader) -> Void;

	function runHook(kind:String, id:Int):Void;
	function runTypeNotFoundHook(id:Int, typePath:String):Bool;
	function expandExpr(expr:String):String;
	function expandSelected(request:ExprMacroDispatchRequest):ExprMacroDispatchResult;

	/**
		Load one validated project-macro plugin for expression macros into this session and return
		the declarations it registered, in order. Reloading replaces only the expression-macro
		worker without disturbing any loaded init-macro worker or its hooks.
	**/
	function loadProjectMacroPlugin(artifactPath:String, pluginId:String):Array<String>;

	/**
		Load one additional validated project-macro plugin for expression macros into this session
		and return the declarations it registered, in order. Unlike `loadProjectMacroPlugin`, this
		keeps already-loaded expression-macro workers and their registered hooks alive, routing
		each declaration key to the worker that registered it.
	**/
	@:optional final loadAdditionalProjectMacroPlugin:(artifactPath:String, pluginId:String) -> Array<String>;

	/**
		Load one validated project-macro plugin for CLI `--macro` initialization calls into this
		session and return the declarations it registered, in order.
	**/
	function loadInitMacroPlugin(artifactPath:String, pluginId:String):Array<String>;

	/**
		Invoke one `--macro` initialization declaration registered by the loaded init-macro plugin
		with constant arguments encoded as `haxe.macro.Expr.ExprDef`.
	**/
	function runInitDeclaration(declarationKey:String, arguments:Array<haxe.macro.Expr.ExprDef>):String;

	/**
		Load one validated project-macro plugin for `@:build` / `@:autoBuild` macros into this
		session and return the declarations it registered, in order.

		Build plugins run in a dedicated additive worker pool separate from expression-macro
		workers so multi-round expression-macro reloads never terminate live build-macro workers.
	**/
	@:optional final loadBuildMacroPlugin:(artifactPath:String, pluginId:String) -> Array<String>;

	/**
		Invoke one `@:build` / `@:autoBuild` macro declaration registered by a loaded build-macro
		plugin with authored call-site arguments and build-target context.

		Returns `null` when the build macro returned `null` (keep existing fields unchanged), or
		the replacement `Array<haxe.macro.Expr.Field>` otherwise.
	**/
	@:optional final runBuildDeclaration:(declarationKey:String, arguments:Array<HxExpr>,
		callSiteContext:BuildMacroCallContext) -> Null < Array < haxe.macro.Expr.Field >>;

	/**
		Invoke one `@:genericBuild` macro declaration registered by a loaded build-macro plugin
		with authored call-site arguments and type-use context (including optional constructor
		`callArguments` and active local `useScope` when triggered by `new GenericType(...)`).

		Returns `null` when the macro returned `null` (requesting a fresh monomorph at the
		type-use site), or the replacement `haxe.macro.Expr.ComplexType` otherwise.
	**/
	@:optional final runGenericBuildDeclaration:(declarationKey:String, arguments:Array<HxExpr>,
		callSiteContext:BuildMacroCallContext) -> Null < haxe.macro.Expr.ComplexType >;

	function close():Void;
}

/**
	Call-site context passed when invoking a project `@:build` / `@:autoBuild` macro declaration
	through `MacroRuntimeSession.runBuildDeclaration` / `InProcMacroSession.runBuildDeclaration`.
**/
typedef BuildMacroCallContext = {
	/** Source file of the type being built (used for `Context.currentPos` and diagnostics). */
	final filePath:String;

	/** Optional source position anchor for `Context.currentPos` (for example the `@:build` or class start). */
	final ?anchor:HxPos;

	/** Typer and build-target context (`localType`, `buildTargetClass`, optional `buildFields`, optional `metadataOverlay`). */
	final typer:MacroCallTyper;

	/**
		Optional parsed declaration of the build macro method itself; when provided, call arguments
		are validated and bound against its declared `Expr` vs constant parameter types before
		wire encoding.
	**/
	final ?declaration:HxFunctionDecl;
}
