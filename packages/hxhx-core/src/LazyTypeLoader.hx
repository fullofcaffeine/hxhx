/**
	Minimal base class for type-driven module loading during Stage3 typing.

	Why
	- The bootstrap OCaml build can be sensitive to cyclic compilation-unit dependencies.
	- `TyperContext` needs a stable way to ask “can you make this type resolvable?” without
	  directly depending on a concrete loader implementation that may itself need to refer
	  to compiler pipeline types.
	- Using a base class (instead of a Haxe `interface`) keeps the generated OCaml type
	  representation straightforward for the backend.

	What
	- `ensureTypeAvailable(...)` attempts to make `typePath` resolvable by:
	  - locating the corresponding module file,
	  - parsing it,
	  - and indexing it in a shared `TyperIndex`.

	How
	- `ModuleLoader` extends this and performs the real work.
**/
class LazyTypeLoader {
	public function new() {}

	/** An interpreter frontend can reify values directly in its macro VM. */
	public function usesRuntimeReification():Bool
		return false;

	/** Query the request's conditional-compilation policy without exposing its mutable define map. */
	public function hasDefine(_name:String):Bool
		return false;

	/** Whether this request emits no backend output (`--hxhx-no-emit` / `--hxhx-type-only`). */
	public function isNoEmit():Bool
		return false;

	/** Whether the module at `filePath` is compiled as macro code (`MacroCompilationContext`); false without a request. */
	public function isMacroModule(_modulePath:String, _filePath:String):Bool
		return false;

	/** Whether macro functions of this module have typed bodies (`MacroCompilationContext.typesMacroBodies`); true without a request. */
	public function typesMacroBodies(_modulePath:String, _filePath:String):Bool
		return true;

	/** Whether a module source exists on the class path; false without a request. */
	public function hasModuleSource(_modulePath:String):Bool
		return false;

	/** Whether the class path includes the standard library; false without a request. */
	public function hasStandardLibrary():Bool
		return false;

	/**
		Whether a failed name lookup proves the name is undeclared: the class path
		includes the standard library and no initialization macro can add
		declarations that typing would not see. False without a request.
	**/
	public function declarationsAreComplete():Bool
		return false;

	/** Make a source declaration available without promising that it denotes a class. */
	public function ensureDeclarationAvailable(_path:String, _context:TyTypeDeclaration.TyTypeResolutionContext):Null<TyTypeDeclaration>
		return null;

	/**
		Load one module by its exact module path and prepare its declaration dependencies
		and signatures, even when the module declares no type matching its own file name
		(for example a typedef-only module such as `haxe.macro.Tools`).
	**/
	public function ensureModuleAvailable(_modulePath:String):Bool
		return false;

	public function ensureTypeAvailable(typePath:String, packagePath:String, directives:Array<HxModuleDirective>,
			?resolvedDirectives:Array<TyModuleDirective>):Null<TyNominalInfo> {
		// Default no-op implementation.
		//
		// Note (OCaml backend):
		// Dune in this repo builds with warnings-as-errors in some configurations. Keep the
		// parameters "used" so generated OCaml doesn't trip unused-var warnings.
		if (typePath == "__hxhx_never__" || packagePath == "__hxhx_never__")
			return null;
		if (directives != null && directives.length == -1)
			return null;
		if (resolvedDirectives != null && resolvedDirectives.length == -1)
			return null;
		return null;
	}
}
