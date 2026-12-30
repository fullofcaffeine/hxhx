package hxhx.macro;

import haxe.macro.Expr.Field;

/**
	The call site's semantic and syntactic context passed to `MacroContextHostServices`.

	- `context` and `loader` bind `Context.typeof`, `Context.typeExpr`, `Context.getLocalImports`,
	  and type handle queries to the calling module and class.
	- `localType`, when provided, overrides the default `context.currentClass()` projection for
	  `Context.getLocalType()` (for example, the applied target type during `@:build` or
	  `@:genericBuild`).
	- `expectedType`, when provided, answers `Context.getExpectedType()` at typed call sites.
	- `buildFields` or `buildTargetClass`, when provided inside a `@:build` / `@:genericBuild`
	  macro, supplies the fields returned by `Context.getBuildFields()`; outside a build macro
	  both remain `null` so `Context.getBuildFields()` returns `null`, matching Haxe 4.3.7.
	- `callArguments`, when provided, supplies raw call-site argument syntax for
	  `Context.getCallArguments()`.
	- `metadataOverlay`, when provided, shares request-local `BaseType.meta.add`/`remove`
	  mutations across macro calls and lets build-macro preparation flush them onto rebuilt types.
**/
typedef MacroCallTyper = {
	final context:TyperContext;
	final loader:Null<ModuleLoader>;
	final ?localType:TyType;
	final ?expectedType:TyType;

	/** Call-local expected monomorphs shared with the conversion's result check. */
	final ?variables:MacroTypeVariables;

	final ?buildTargetClass:HxClassDecl;
	final ?buildFields:Array<Field>;
	final ?callArguments:Array<HxExpr>;
	final ?metadataOverlay:MacroTypeMetadataOverlay;
	final ?callSite:TyMacroCallSiteScope;

	/** Optional active function scope from the use site (so `Context.typeof` inside `ENew` `@:genericBuild` sees local variables). */
	final ?useScope:TyFunctionEnv;

	/**
		Whether exported method bodies reflect post-filter generation (`Context.onGenerate`, where
		capture flags, block-wrapped function bodies, and lifted return-switches apply). Defaults
		to `false` for expression and build macros.
	**/
	final ?generationPhase:Bool;
}
