/**
	Stage 2/3 OCaml emitter and bootstrap build helper.

	Last audited: 2026-03-03.

	Why:
	- The real Haxe compiler has multiple generators; for Haxe-in-Haxe we’ll need
	  at minimum a bytecode or OCaml-emission strategy for self-hosting.
	- Even before the full compiler exists, we want an end-to-end “typed → emitted →
	  built artifact” slice to keep bootstrapping honest.

	What (in this repo today):
	- `emit` remains a placeholder entrypoint for the long-term backend-agnostic API.
	- `emitToDir` is the Stage3 bootstrap OCaml path used by `hxhx --hxhx-stage3`:
	  it emits module units, copies repo-owned runtime units, and can compile an
	  executable with `ocamlopt`.

	Current scope:
	- Handles Stage3 OCaml emission for the native bootstrap lane.
	- Includes runtime copy/link behavior for `packages/reflaxe.ocaml/std/runtime`.
	- Supports broader expression/statement lowering than the original bring-up
	  subset, but still does not claim full upstream Haxe semantic coverage.

	Runtime/report boundary:
	- Reflaxe portable/metal runtime-plan and profile reports are generated in
	  `RuntimeCopier`/`OcamlCompiler`.
	- This class focuses on Stage3 OCaml emission and local bootstrap build wiring.

	Non-goals:
	- Full Haxe semantics (nullability, classes, enums, etc.).
	- Defining the cross-target backend contract used by non-Stage3 lanes.
**/
private class _PortableMetalizationScope {
	public final previousPlan:Null<backend.ocaml.PortableMetalizationPlan>;
	public final previousRegionKey:String;

	public function new(previousPlan:Null<backend.ocaml.PortableMetalizationPlan>, previousRegionKey:String) {
		this.previousPlan = previousPlan;
		this.previousRegionKey = previousRegionKey;
	}
}

private class _InstanceFieldEntry {
	public final key:String;
	public final fields:Array<HxFieldDecl>;

	public function new(key:String, fields:Array<HxFieldDecl>) {
		this.key = key;
		this.fields = fields;
	}
}

private class _InstanceMethodEntry {
	public final key:String;
	public final methodNames:Array<String>;

	public function new(key:String, methodNames:Array<String>) {
		this.key = key;
		this.methodNames = methodNames;
	}
}

private class _ModuleNameEntry {
	public final key:String;
	public final moduleName:String;

	public function new(key:String, moduleName:String) {
		this.key = key;
		this.moduleName = moduleName;
	}
}

private class _LocalTyEntry {
	public final name:String;
	public final ty:String;

	public function new(name:String, ty:String) {
		this.name = name;
		this.ty = ty;
	}
}

class EmitterStage {
	static var moduleInitTrace:Bool = traceModuleInit();

	static function traceModuleInit():Bool {
		EmitterStageDebug.traceStage3Phase("emitter_module_init");
		return true;
	}

	/**
		The OCaml compilation unit we are currently emitting.

		Why
		- Haxe code commonly qualifies static calls with the defining type/module name, even
		  inside that same module, e.g. `Lambda.flatten(Lambda.map(...))`.
		- In OCaml, a compilation unit cannot refer to its own module name from within the
		  unit itself. Emitting `Lambda.flatten` inside `Lambda.ml` is an "Unbound module"
		  error and also causes `ocamldep -sort` to fail with a self-dependency cycle.

		How
		- `emitMainClass` sets this before emitting expressions and restores it after.
		- `exprToOcaml` drops `ModName.` qualifiers when `ModName` matches this value.
	**/
	static var currentOcamlModuleName:Null<String> = null;

	/** Exact ordinary-enum declarations, scoped to one emission request. */
	static var currentEnums:Null<backend.ocaml.Stage3OcamlEnums> = null;

	static var currentCallables:Null<backend.ocaml.Stage3OcamlCallableProgram> = null;
	static var currentClassStorage:Null<backend.ocaml.Stage3OcamlClassStorage> = null;
	static var currentRuntimeTypes:Null<backend.ocaml.Stage3OcamlRuntimeTypes> = null;
	static var currentCallableFunction:Null<backend.ocaml.Stage3OcamlCallableProgram.Stage3OcamlCallableFunction> = null;

	/** The `this` slot while an abstract constructor body is emitted; null in every other function. */
	static var currentAbstractConstructor:Null<backend.ocaml.Stage3OcamlAbstractConstructors.Stage3OcamlAbstractConstructorBody> = null;

	static var currentModuleFilePath:Null<String> = null;
	static var currentFunctionName:Null<String> = null;
	static var currentFunctionLocalTypeHints:Null<Map<String, TyType>> = null;
	static var currentFunctionShadowingValueNames:Null<Map<String, Bool>> = null;
	static var currentFunctionLocalOcamlNames:Null<backend.ocaml.Stage3OcamlLocalNames> = null;
	static var currentTypedFunction:Null<TypedBackendFunctionProjection> = null;
	static var currentTypedInitializer:Null<TypedBackendFieldInitializerProjection> = null;
	static var currentStmtTyEntries:Array<_LocalTyEntry> = [];
	static var currentLocalCallSigCache:Null<Map<String, EmitterCallSig>> = null;

	/**
		Import-based rewrite for `Int64.<field>` in the current module.

		Why
		- Upstream Haxe commonly does `import haxe.Int64.*;` and then calls `Int64.mul(...)`.
		- In OCaml, `Int64` is a stdlib module. Emitting `Int64.mul` therefore resolves to the
		  wrong provider and fails typechecking.
		- We intentionally avoid emitting an `Int64.ml` alias shim because it would shadow the
		  OCaml stdlib.

		How
		- `emitMainClass` sets this to the imported provider module name (usually `Haxe_Int64`)
		  and restores it after the unit is emitted.
		- `exprToOcaml` consults it when lowering single-part type paths (`Int64.mul`).
	**/
	static var currentImportInt64:Null<String> = null;

	/**
		Fallback index for package/type path lookups during emission.

		Why
		- In bootstrap OCaml builds, `Reflect.field(map, "get")` can fail for lowered map
		  values even when the source-side `Map` is populated.
		- Parent-package type fallback (`package a.b; Util.foo()`) relies on this lookup.
	**/
	static var currentModuleNameEntries:Array<_ModuleNameEntry> = [];

	static var currentKnownModuleNames:Map<String, Bool> = new Map();

	/**
		OCaml modules copied from the reflaxe.ocaml runtime directory for this emission.

		These files are written by hand under reflaxe.ocaml's naming rules, not
		stage3's. See `ocamlModuleValueIdent`.
	**/
	static var currentRuntimeOcamlModuleNames:Map<String, Bool> = new Map();

	/**
		OCaml modules in this emission that Stage3 does not generate from Haxe
		classes: runtime modules and bootstrap shims. A bodiless method of such
		a module has a real OCaml implementation.
	**/
	static var currentNonGeneratedModuleNames:Map<String, Bool> = new Map();

	static var currentGlobalImportAliasByIdent:Map<String, String> = new Map();

	/**
		Per-module instance-field metadata used by Stage3 full-body emission.

		Why
		- We emit class methods as top-level OCaml functions.
		- To make `new C(); this.x = ...; obj.x` runnable before a full object model exists,
		  we need a small, deterministic map from Haxe type-paths to declared instance fields.

		How
		- `emitMainClass` seeds this map from parsed class declarations in the current module.
		- `exprToOcaml` consults it for `new` lowering.
	**/
	static var currentInstanceFieldsByTypePath:Null<Array<_InstanceFieldEntry>> = null;

	/**
		Per-module instance-method metadata for Stage3 method-call rewriting.

		Why
		- Haxe instance calls (`obj.ping()`) are represented as `ECall(EField(obj,"ping"), ...)`.
		- Stage3 emits functions, so we rewrite to `ping obj ...` when the member is known to be
		  an instance method.

		How
		- `emitMainClass` seeds this map for classes in the current module.
		- `exprToOcaml` uses it conservatively (never for type-path/static calls).
	**/
	static var currentInstanceMethodsByTypePath:Null<Array<_InstanceMethodEntry>> = null;

	/**
		Statement-scope mutable local tracking for Stage3 full-body emission.

		Why
		- Haxe locals declared with `var` can be reassigned (`=`, `+=`, etc.).
		- OCaml `let` bindings are immutable, so reassignment needs `ref` cells.

		How
		- `stmtListToOcaml` computes mutable locals for the current statement list and
		  merges them with outer scope tracking.
		- `exprToOcaml` reads mutable identifiers via `!x`.
		- assignment statements lower to `x := value`.
	**/
	static var currentMutableLocalRefNames:Array<String> = [];

	/**
		Backend dialect seam for OCaml-coupled runtime expression snippets.

		Why
		- Stage3 currently emits OCaml text directly, but we want a clear extraction
		  point for future non-OCaml backends.

		How
		- Keep a tiny interface here first (null checks/dynamic equality/null sentinel).
		- Expand incrementally as additional seams are extracted.
	 */
	static final backendDialect:HihBackendDialect = new HihOcamlBackendDialect();

	/**
		Active OCaml profile for the current emit run.

		Why
		- Stage3 keeps one emitter implementation for both `portable` and `metal`.
		- Some lowering choices (for example numeric fallback policy) need profile-aware
		  behavior without changing all call sites.

		How
		- `emitToDir(...)` sets this value at entry.
		- Expression lowering reads it through `isMetalProfileActive()`.
	**/
	static var currentOcamlProfile:String = backend.OcamlProfile.toDefineValue(backend.OcamlProfile.Portable);

	static inline function traceEmitToDirEntry(label:String):Void {
		EmitterStageDebug.traceStage3Phase(label);
	}

	static function requireEmitToDirOutAbs(outDir:String):String {
		traceEmitToDirEntry("emitToDir_before_validate");
		if (outDir == null || StringTools.trim(outDir).length == 0)
			throw "stage3 emitter: missing outDir";
		traceEmitToDirEntry("emitToDir_before_normalize");
		final outAbs = haxe.io.Path.normalize(outDir);
		traceEmitToDirEntry("emitToDir_after_normalize");
		return outAbs;
	}

	static function installEmitToDirProfile(ocamlProfile:backend.OcamlProfile):Void {
		traceEmitToDirEntry("emitToDir_before_profile_define");
		currentOcamlProfile = backend.OcamlProfile.toDefineValue(ocamlProfile);
		traceEmitToDirEntry("emitToDir_after_profile");
	}

	static function ensureEmitToDirOutDir(outAbs:String):Void {
		traceEmitToDirEntry("emitToDir_before_outdir_ensure");
		if (!sys.FileSystem.exists(outAbs))
			sys.FileSystem.createDirectory(outAbs);
		traceEmitToDirEntry("emitToDir_after_outdir");
	}

	/**
		Portable auto-metalization plan for the active emit invocation.

		Why
		- Stage3 expression lowering is implemented as static helpers for bootstrap simplicity.
		- Portable auto-metalization decisions must therefore be available through static
		  context while each function body is emitted.

		What
		- `currentPortableMetalizationPlan`: per-run plan built by `PortableMetalizationPlanner`.
		- `currentPortableMetalizationRegionKey`: current function region being lowered.

		How
		- `emitToDirWithPortableMetalizationPlan(...)` installs/restores plan state.
		- `emitMainClass` sets the region key before lowering each function body.
	**/
	static var currentPortableMetalizationPlan:Null<backend.ocaml.PortableMetalizationPlan> = null;

	static var currentPortableMetalizationRegionKey:String = "";

	public static function installPortableMetalizationPlan(plan:Null<backend.ocaml.PortableMetalizationPlan>):_PortableMetalizationScope {
		EmitterStageDebug.traceStage3Phase("portable_plan_install");
		final scope = new _PortableMetalizationScope(currentPortableMetalizationPlan, currentPortableMetalizationRegionKey);
		currentPortableMetalizationPlan = plan;
		currentPortableMetalizationRegionKey = "";
		return scope;
	}

	public static function restorePortableMetalizationPlan(scope:_PortableMetalizationScope):Void {
		EmitterStageDebug.traceStage3Phase("portable_plan_restore");
		currentPortableMetalizationPlan = scope.previousPlan;
		currentPortableMetalizationRegionKey = scope.previousRegionKey;
	}

	static inline function isMetalProfileActive():Bool {
		return currentOcamlProfile == backend.OcamlProfile.toDefineValue(backend.OcamlProfile.Metal);
	}

	static inline function isPortableAutoMetalizedRegionActive():Bool {
		return currentOcamlProfile == backend.OcamlProfile.toDefineValue(backend.OcamlProfile.Portable)
			&& currentPortableMetalizationPlan != null
			&& currentPortableMetalizationRegionKey.length > 0
			&& currentPortableMetalizationPlan.isAutoMetalized(currentPortableMetalizationRegionKey);
	}

	static inline function markPortableAutoMetalizedLoweringUse(lowering:String):Void {
		if (!isPortableAutoMetalizedRegionActive())
			return;
		currentPortableMetalizationPlan.markLoweringUsed(currentPortableMetalizationRegionKey, lowering);
	}

	/**
		Emit wrapper that installs portable auto-metalization state for one emit pass.

		Why
		- `emitToDir(...)` is called from multiple test/runtime entrypoints; adding planner state
		  directly to all call chains would be high-risk churn.
		- This wrapper keeps default callers unchanged while allowing `OcamlTargetCore` to enable
		  planner-aware lowerings.

		How
		- Captures previous static planner state.
		- Installs requested plan for the call.
		- Restores previous state on success and failure.

		Exception boundary note
		- The catch is intentionally confined to this boundary to guarantee state restoration.
	**/
	public static function emitToDirWithPortableMetalizationPlan(p:MacroExpandedProgram, outDir:String, buildExecutable:Bool = true,
			ocamlProfile:backend.OcamlProfile = backend.OcamlProfile.Portable, ?portableMetalizationPlan:backend.ocaml.PortableMetalizationPlan):String {
		EmitterStageDebug.traceStage3Phase("portable_plan_wrapper_before_install");
		final scope = installPortableMetalizationPlan(portableMetalizationPlan);
		var entryPath = "";
		try {
			EmitterStageDebug.traceStage3Phase("portable_plan_wrapper_before_emitToDir");
			entryPath = emitToDir(p, outDir, buildExecutable, ocamlProfile);
			EmitterStageDebug.traceStage3Phase("portable_plan_wrapper_after_emitToDir");
		} catch (error:haxe.io.Error) {
			EmitterStageDebug.traceStage3Phase("portable_plan_wrapper_catch_io_error");
			restorePortableMetalizationPlan(scope);
			throw error;
		} catch (error:String) {
			EmitterStageDebug.traceStage3Phase("portable_plan_wrapper_catch_string");
			restorePortableMetalizationPlan(scope);
			throw error;
		} catch (error:haxe.Exception) {
			EmitterStageDebug.traceStage3Phase("portable_plan_wrapper_catch_haxe_exception");
			restorePortableMetalizationPlan(scope);
			throw error;
		}
		restorePortableMetalizationPlan(scope);
		EmitterStageDebug.traceStage3Phase("portable_plan_wrapper_after_restore");
		return entryPath;
	}

	public static function emit(_:MacroExpandedModule):Void {
		// Stub: eventually write output files / bytecode.
	}

	static function escapeOcamlIdentPart(s:String):String {
		if (s == null || s.length == 0)
			return "_";
		final out = new StringBuf();
		for (i in 0...s.length) {
			final c = s.charCodeAt(i);
			final isAlphaNum = (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57);
			out.add(isAlphaNum ? String.fromCharCode(c) : "_");
		}
		final t = out.toString();
		return t.length == 0 ? "_" : t;
	}

	static function ocamlTypeFromTy(t:TyType):String {
		if (currentCallables != null && currentTypedInitializer == null && currentCallables.generics.isErased(currentTypedFunction, t))
			return "Obj.t";
		if (backend.ocaml.Stage3OcamlLocalGenericCalls.isLocalGenericParameter(t))
			return "Obj.t";
		if (currentCallableFunction != null && currentTypedInitializer == null && TyAliasExpansion.reveal(t).isFunction()) {
			final selected = currentCallableFunction.type(t);
			if (selected != null)
				return selected;
		}
		final dynamicCarrier = backend.ocaml.OcamlDynamicOperatorLowering.carrierType(t);
		if (dynamicCarrier != null)
			return dynamicCarrier;
		return switch (t.toString()) {
			case "Int": "int";
			case "Float": "float";
			case "Bool": "bool";
			case "String": "string";
			case "Void": "unit";
			// Stage 3 bring-up: enough structure for common debug/log/utest patterns.
			//
			// Why
			// - Upstream code (and utest) uses `haxe.PosInfos` for callsite reporting.
			// - Without a record type, emitting `pos.fileName` fails with "Unbound record field".
			//
			// How
			// - We provide a tiny OCaml shim module `HxPosInfos.ml` that defines a record type `t`
			//   with the fields used by upstream (`fileName`, `lineNumber`, ...).
			// - This is still bootstrap-only: values are often `Obj.magic` in bring-up code paths.
			case "haxe.PosInfos", "PosInfos": "HxPosInfos.t";
			// Stage 3 bring-up: do not constrain `haxe.Int64` with a concrete OCaml type yet.
			//
			// Why
			// - Upstream unit code uses operator-overloaded Int64 expressions (`a / b`, `a * 7`, ...)
			//   which our bootstrap typer/emitter does not model correctly yet.
			// - Emitting a concrete OCaml type here (`Haxe_Int64.t`) often forces type errors when
			//   the emitter temporarily lowers these operations through `float`/`int` operators.
			//
			// We still generate an `Haxe_Int64` provider module for the *static functions* (make/sub/...)
			// so name resolution succeeds, but we keep the type annotation as `_` to let the OCaml
			// compiler infer a permissive type.
			case "haxe.Int64", "Int64": "_";
			// Stage 3: anything else is unknown; avoid making up a type.
			case _: "_";
		}
	}

	/**
		Returns a Stage3-only OCaml return type override for std helpers whose
		behavioral API is more precise than the current bootstrap typer result.

		Why
		- The native Stage3 frontend still types some expression-bodied upstream std
		  helpers as `Void` when it cannot model the whole body.
		- `haxe.macro.Printer` is a pressure point in Full1 native eval: its public
		  `print*` helpers are string printers and are immediately consumed in string
		  concatenations. Emitting them as `unit` makes OCaml reject valid bootstrap
		  output before the lane can run.

		What
		- Keep this as a narrow std API contract, not a generic "unknown means String"
		  fallback.
	**/
	static function stage3ReturnTypeOverride(mainModuleName:String, nameRaw:String, fallback:String):String {
		if (mainModuleName == "Haxe_macro_Printer") {
			if (nameRaw == "opt" || nameRaw == "escapeString" || StringTools.startsWith(nameRaw, "print"))
				return "string";
		}
		return fallback;
	}

	static function stage3ReturnTypeNeedsObjBranches(t:TyType):Bool {
		if (t == null)
			return false;
		final normalized = StringTools.replace(t.toString(), " ", "");
		return normalized == "Dynamic"
			|| normalized == "Std.Any"
			|| normalized == "Any"
			|| normalized == "Null"
			|| StringTools.startsWith(normalized, "Null<")
			|| StringTools.startsWith(normalized, "Dynamic<");
	}

	static function lowerFirst(name:String):String {
		if (name == null || name.length == 0)
			return "_";
		final c = name.charCodeAt(0);
		final isUpper = c >= 65 && c <= 90;
		return isUpper ? (String.fromCharCode(c + 32) + name.substr(1)) : name;
	}

	static function isOcamlKeyword(name:String):Bool
		return backend.ocaml.Stage3OcamlIdentifiers.isKeyword(name);

	static function ocamlValueIdent(raw:String):String {
		final base = lowerFirst(raw);
		if (base.length == 0)
			return "_";
		if (base == "_")
			return backend.ocaml.Stage3OcamlIdentifiers.UNDERSCORE;
		// OCaml's effect keyword needs an escape that cannot collide with a Haxe
		// method named effect_. OCaml permits apostrophes in identifiers; Haxe does not.
		if (base == "effect")
			return "effect'";
		return isOcamlKeyword(base) ? (base + "_") : base;
	}

	/**
		Name a value exported by the OCaml module `moduleName`.

		Stage3 writes most modules itself and spells a keyword member such as
		`match` as `match_`. Runtime modules such as `EReg` are not written by
		stage3. They are copied from the reflaxe.ocaml runtime, which spells the
		same member `hx_match` (see `reflaxe.ocaml.OcamlNameTools`). A reference
		to such a module must use the runtime's spelling, or OCaml reports an
		unbound value. Call signatures are indexed with this same function, so a
		lookup and the emitted name always agree.
	**/
	static function ocamlModuleValueIdent(moduleName:String, raw:String):String {
		if (currentRuntimeOcamlModuleNames == null || !currentRuntimeOcamlModuleNames.exists(moduleName))
			return ocamlValueIdent(raw);
		final base = lowerFirst(raw);
		return base == "_" ? backend.ocaml.Stage3OcamlIdentifiers.UNDERSCORE : reflaxe.ocaml.OcamlNameTools.normalizeValueIdentifier(base);
	}

	static function ocamlFunctionLocalValueIdent(raw:String):String {
		final names = currentFunctionLocalOcamlNames;
		if (names != null) {
			final resolved = names.findTargetName(raw);
			if (resolved != null)
				return resolved;
		}
		return ocamlValueIdent(raw);
	}

	static function requireOcamlFunctionLocalValueIdent(raw:String):String {
		final names = currentFunctionLocalOcamlNames;
		if (names == null)
			throw "Stage3 emitter requested an exact local name outside a function projection";
		return names.targetName(raw);
	}

	/** Read local types before consulting contexts for fields or other non-local values. **/
	static function exactFunctionLocalType(name:String):Null<TyType> {
		final names = currentFunctionLocalOcamlNames;
		return names == null ? null : names.findType(name);
	}

	/** Resolve storage only in the active executable, including static initializer blocks. */
	static function requireLocalStorageWrite(name:String, operand:HxExpr):TypedBackendLocalWrite {
		if (currentTypedInitializer != null)
			return currentTypedInitializer.requireLocalWrite(name, operand);
		if (currentTypedFunction != null)
			return currentTypedFunction.requireLocalWrite(name, operand);
		throw "OCaml local storage requires its exact executable projection";
	}

	/** Local storage uses declared types, including generated control-result bindings. */
	/**
		The value that `name = operand` stores, shared by statement and value-position assignments.
		It applies the Int64 carrier conversion, then uses the local's Dynamic, Bool, Float, or
		nullable storage representation. An Int operand stored in a Float local is promoted there,
		from the typed local write (see Stage3OcamlLocalStorage.store).
	**/
	static function localAssignmentStoredValue(name:String, declaredType:String, operand:HxExpr, rendered:String, ?tyByIdent:Map<String, TyType>):String {
		return localStorageValue(name, operand, stage3Int64CarrierValue(declaredType, operand, rendered, tyByIdent));
	}

	static function localStorageValue(name:String, operand:HxExpr, rendered:String):String {
		if (currentCallableFunction != null && currentTypedInitializer == null) {
			final converted = currentCallableFunction.local(name, operand, rendered);
			if (converted != null)
				return converted;
		}
		final destination = exactFunctionLocalType(name);
		switch (operand) {
			case EIdent(sourceName):
				final adaptedLocalGeneric = backend.ocaml.Stage3OcamlLocalGenericCalls.renderValueRead({
					name: sourceName,
					valueOcaml: rendered,
					catalog: currentLocalCatalog(),
					expectedType: destination,
					renderType: ocamlTypeFromTy,
					names: currentFunctionLocalOcamlNames
				});
				if (adaptedLocalGeneric != null)
					return adaptedLocalGeneric;
			case _:
		}
		final unwrapped = backend.ocaml.Stage3OcamlLocalStorage.concreteFromCarrier(stage3ExactExprType(operand), destination, rendered);
		if (unwrapped != null)
			return unwrapped;
		if (destination == null
			|| (!destination.isDynamic()
				&& destination.getSemanticKey() != "primitive:Bool"
				&& TyAliasExpansion.reveal(destination).getSemanticKey() != "primitive:Float"
				&& !TyFunctionConstraint.isFunctionConstraint(destination)
				&& backend.ocaml.Stage3OcamlNullablePrimitive.innerPrimitive(destination) == null))
			return rendered;
		// Record the adapted write; the end-of-class check refuses any it did not see.
		if (TyFunctionConstraint.isFunctionConstraint(destination) && currentClassStorage != null)
			currentClassStorage.adaptedFunctionArguments.push(operand);
		final stored = destination.getSemanticKey() == "primitive:Bool"
			&& stage3IsDynamicMemberCall(operand) ? stage3DynamicCallBoolCarrier(rendered) : rendered;
		return backend.ocaml.Stage3OcamlLocalStorage.store(requireLocalStorageWrite(name, operand), stored, currentFunctionLocalOcamlNames);
	}

	/** Convert an exact condition once, without replacing unsupported values with true. */
	static function conditionValue(expression:HxExpr, rendered:String):String {
		final fact = currentTypedInitializer != null ? currentTypedInitializer.findCondition(expression) : currentTypedFunction != null ? currentTypedFunction.findCondition(expression) : null;
		if (rendered == "(Obj.magic 0)")
			throw "OCaml condition has no supported value emission";
		if (fact != null && fact.type.isDynamic())
			return "HxDynamic.booleanValue (" + (stage3IsDynamicMemberCall(expression) ? stage3DynamicCallBoolCarrier(rendered) : rendered) + ")";
		return rendered;
	}

	static function isMutableLocalRefIdent(name:String):Bool {
		final refs = currentMutableLocalRefNames;
		if (refs == null || refs.length == 0 || name == null || name.length == 0)
			return false;
		for (n in refs)
			if (n == name)
				return true;
		return false;
	}

	static function ocamlReadValueIdent(raw:String):String {
		final ident = ocamlFunctionLocalValueIdent(raw);
		return isMutableLocalRefIdent(raw) ? "(!" + ident + ")" : ident;
	}

	static function isUpperStart(name:String):Bool {
		if (name == null || name.length == 0)
			return false;
		final c = name.charCodeAt(0);
		return c >= 65 && c <= 90;
	}

	static function upperFirst(s:String):String {
		if (s == null || s.length == 0)
			return s;
		final c = s.charCodeAt(0);
		final isLower = c >= 97 && c <= 122;
		return isLower ? (String.fromCharCode(c - 32) + s.substr(1)) : s;
	}

	static function ocamlModuleNameFromTypePathParts(parts:Array<String>):String {
		if (parts == null || parts.length == 0)
			return "Unknown";
		final escaped = parts.map(escapeOcamlIdentPart);
		escaped[0] = upperFirst(escaped[0]);
		return escaped.join("_");
	}

	static function ocamlModuleNameFromTypePath(typePath:String):String {
		if (typePath == null)
			return "Unknown";
		final trimmed = StringTools.trim(typePath);
		if (trimmed.length == 0)
			return "Unknown";
		return ocamlModuleNameFromTypePathParts(trimmed.split("."));
	}

	static function resolveImportedModuleFileFromContext(filePath:String, modulePath:String):Null<String> {
		if (filePath == null || filePath.length == 0 || modulePath == null || modulePath.length == 0)
			return null;
		final rel = modulePath.split(".").join("/") + ".hx";
		var dir = haxe.io.Path.directory(filePath);
		final seen:Map<String, Bool> = new Map();
		while (dir != null && dir.length > 0 && !seen.exists(dir)) {
			seen.set(dir, true);
			final direct = haxe.io.Path.join([dir, rel]);
			if (sys.FileSystem.exists(direct))
				return direct;
			final stdPath = haxe.io.Path.join([dir, "std", rel]);
			if (sys.FileSystem.exists(stdPath))
				return stdPath;
			final parent = haxe.io.Path.directory(dir);
			if (parent == null || parent == dir)
				break;
			dir = parent;
		}
		return null;
	}

	static function resolveQualifiedModuleFileFromContext(filePath:String, parts:Array<String>):Null<String> {
		if (filePath == null || filePath.length == 0 || parts == null || parts.length == 0)
			return null;
		for (i in 0...parts.length) {
			final end = parts.length - i;
			final modulePath = parts.slice(0, end).join(".");
			final resolved = resolveImportedModuleFileFromContext(filePath, modulePath);
			if (resolved != null)
				return resolved;
		}
		return null;
	}

	static function expectedMainClassFromFilePath(filePath:Null<String>):Null<String> {
		if (filePath == null || filePath.length == 0)
			return null;
		final base = haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(filePath));
		final trimmed = StringTools.trim(base);
		return (trimmed.length > 0 && trimmed != "Unknown") ? trimmed : null;
	}

	static function moduleNameForScannedDecl(decl:HxModuleDecl, moduleTypeName:Null<String>, typeName:String):String {
		final pkgRaw = decl == null ? "" : HxModuleDecl.getPackagePath(decl);
		final pkg = pkgRaw == null ? "" : StringTools.trim(pkgRaw);
		final parts = (pkg.length == 0 ? [] : pkg.split("."));
		final modName = moduleTypeName == null ? "" : StringTools.trim(moduleTypeName);
		if (modName.length > 0 && !isUnknownTypeName(modName) && typeName != modName)
			parts.push(modName);
		parts.push(typeName);
		return ocamlModuleNameFromTypePathParts(parts);
	}

	static function callSigFromFunction(fn:HxFunctionDecl):EmitterCallSig {
		final fnArgs = HxFunctionDecl.getArgs(fn);
		final argCount = fnArgs == null ? 0 : fnArgs.length;
		final isCompiledMacro = HxFunctionDecl.getMetadata(fn).indexOf("macro") >= 0 && HxFunctionDecl.getHasBody(fn);
		final needsReceiver = !HxFunctionDecl.getIsStatic(fn) && !isCompiledMacro;
		var hasRest = false;
		var fixedCount = argCount;
		if (argCount > 0 && isRestLikeArg(fnArgs[argCount - 1])) {
			hasRest = true;
			fixedCount = argCount - 1;
		}
		var requiredCount = 0;
		final paramNames = new Array<String>();
		final paramFillable = new Array<Bool>();
		final paramTypeHints = new Array<String>();
		if (needsReceiver) {
			paramNames.push("this");
			paramFillable.push(false);
			paramTypeHints.push("Dynamic");
		}
		for (i in 0...fixedCount) {
			final a = fnArgs[i];
			final hasDefault = switch (HxFunctionArg.getDefaultValue(a)) {
				case Default(_): true;
				case _: false;
			};
			final fillable = HxFunctionArg.getIsOptional(a) || hasDefault;
			paramNames.push(HxFunctionArg.getName(a));
			paramFillable.push(fillable);
			paramTypeHints.push(StringTools.trim(HxFunctionArg.getTypeHint(a)));
			if (!fillable)
				requiredCount += 1;
		}
		if (needsReceiver) {
			fixedCount += 1;
			requiredCount += 1;
		}
		if (hasRest) {
			final restArg = fnArgs[argCount - 1];
			paramNames.push(HxFunctionArg.getName(restArg));
			paramFillable.push(false);
			paramTypeHints.push("Array");
		}
		return {
			expected: fixedCount + (hasRest ? 1 : 0),
			required: requiredCount,
			fixed: fixedCount,
			hasRest: hasRest,
			needsReceiver: needsReceiver,
			paramNames: paramNames,
			paramFillable: paramFillable,
			paramTypeHints: paramTypeHints,
			resultTypeHint: HxFunctionDecl.getReturnTypeHint(fn)
		};
	}

	/** Int and Float parameter hints select the nullable carrier when the parameter is optional; Null<Bool> keeps its raw value. */
	static function stage3IsPrimitiveParamHint(hint:String):Bool {
		final compact = StringTools.replace(StringTools.trim(hint == null ? "" : hint), " ", "");
		return compact == "Int" || compact == "Float" || compact == "StdTypes.Int" || compact == "StdTypes.Float";
	}

	/**
		Render a Float literal so OCaml reads it as a float. Haxe prints whole
		numbers without a decimal point, which OCaml would type as an int.
	 */
	static function ocamlFloatLiteral(value:Float):String {
		if (Math.isNaN(value))
			return "nan";
		if (!Math.isFinite(value))
			return value > 0 ? "infinity" : "neg_infinity";
		final text = Std.string(value);
		return text.indexOf(".") >= 0 || text.indexOf("e") >= 0 || text.indexOf("E") >= 0 ? text : text + ".";
	}

	static function stage3IsFloatParamHint(hint:String):Bool {
		final compact = StringTools.replace(StringTools.trim(hint == null ? "" : hint), " ", "");
		return compact == "Float" || compact == "StdTypes.Float";
	}

	static function resolveQualifiedModuleCallSig(currentFilePath:String, parts:Array<String>, field:String, loweredField:String):Null<EmitterCallSig> {
		if (currentFilePath == null || currentFilePath.length == 0 || parts == null || parts.length == 0)
			return null;
		final resolvedFile = resolveQualifiedModuleFileFromContext(currentFilePath, parts);
		if (resolvedFile == null || !sys.FileSystem.exists(resolvedFile))
			return null;
		try {
			final source = sys.io.File.getContent(resolvedFile);
			final parsed = ParserStage.parse(source, resolvedFile);
			final decl = parsed.getDecl();
			final moduleTypeName = expectedMainClassFromFilePath(resolvedFile);
			final targetTypeName = parts[parts.length - 1];
			for (cls in HxModuleDecl.getClasses(decl)) {
				final className = HxClassDecl.getName(cls);
				if (className == null || className.length == 0 || className == "Unknown")
					continue;
				// Same-package short type references (`Syntax.code(...)` inside `package php`) resolve to
				// the sibling module file via `resolveQualifiedModuleFileFromContext`, but `parts` still
				// only contains the short type path (`["Syntax"]`). Matching on the resolved file's OCaml
				// module name would reject the correct file (`Php_Syntax` != `Syntax`) and lose rest/optional
				// signature recovery. Once the file is resolved, select the target declaration by type name.
				if (className != targetTypeName)
					continue;
				for (fn in HxClassDecl.getFunctions(cls)) {
					final fnNameRaw = HxFunctionDecl.getName(fn);
					if (fnNameRaw == null || fnNameRaw.length == 0)
						continue;
					if (ocamlValueIdent(fnNameRaw) == loweredField || fnNameRaw == field)
						return callSigFromFunction(fn);
				}
			}
		} catch (_:haxe.Exception) {} catch (_:String) {}
		return null;
	}

	static function tryExtractTypePathPartsFromExpr(e:HxExpr):Null<Array<String>> {
		return switch (e) {
			case EIdent(name):
				[name];
			case EField(obj, field):
				final parts = tryExtractTypePathPartsFromExpr(obj);
				if (parts == null) null else {
					parts.push(field);
					parts;
				}
			case _:
				null;
		}
	}

	/**
		Recognize root stdlib `Sys` when it arrives as a type-path receiver.

		Why
		- Inside `package haxe`, frontend parsing/typing can present `Sys.time()` as a type-path-like
		  receiver rather than a bare `EIdent("Sys")`.
		- If we miss that shape, the generic type-path lowering qualifies it to `Haxe_Sys.time`,
		  but no such module exists in our runtime. The real seam is always `HxSys.*`.

		What
		- Accept only the root `Sys` provider shapes that should lower to runtime intrinsics.
		- Do not generalize this to arbitrary package-qualified `*.Sys` names, because that would
		  blur root stdlib semantics with unrelated user code.
	**/
	static function isRootSysReceiverExpr(e:HxExpr):Bool {
		return switch (e) {
			case EIdent("Sys") | EIdent("Haxe_Sys"):
				true;
			case _: final parts = tryExtractTypePathPartsFromExpr(e); parts != null && parts.length == 1 && parts[0] == "Sys";
		}
	}

	static function isTypePathExpr(e:HxExpr):Bool {
		final parts = tryExtractTypePathPartsFromExpr(e);
		return parts != null && parts.length > 0 && isUpperStart(parts[parts.length - 1]);
	}

	static function currentInstanceFieldsFor(typePath:String):Null<Array<HxFieldDecl>> {
		if (currentInstanceFieldsByTypePath == null || typePath == null)
			return null;
		final raw = StringTools.trim(typePath);
		if (raw.length == 0)
			return null;
		final fieldEntries:Array<_InstanceFieldEntry> = cast currentInstanceFieldsByTypePath;
		for (entry in fieldEntries)
			if (entry.key == raw)
				return entry.fields;
		final parts = raw.split(".");
		if (parts.length == 0)
			return null;
		final shortName = parts[parts.length - 1];
		for (entry in fieldEntries)
			if (entry.key == shortName)
				return entry.fields;
		return null;
	}

	static function currentInstanceMethodsFor(typePath:String):Null<Array<String>> {
		if (currentInstanceMethodsByTypePath == null || typePath == null)
			return null;
		final raw = StringTools.trim(typePath);
		if (raw.length == 0)
			return null;
		final methodEntries:Array<_InstanceMethodEntry> = cast currentInstanceMethodsByTypePath;
		for (entry in methodEntries)
			if (entry.key == raw)
				return entry.methodNames;
		final parts = raw.split(".");
		if (parts.length == 0)
			return null;
		final shortName = parts[parts.length - 1];
		for (entry in methodEntries)
			if (entry.key == shortName)
				return entry.methodNames;
		return null;
	}

	static function hasMethodName(methodNames:Null<Array<String>>, methodName:String):Bool {
		if (methodNames == null || methodName == null || methodName.length == 0)
			return false;
		for (name in methodNames)
			if (name == methodName)
				return true;
		return false;
	}

	static function hasCurrentInstanceMethod(field:String):Bool {
		if (currentInstanceMethodsByTypePath == null || field == null || field.length == 0)
			return false;
		final methodEntries:Array<_InstanceMethodEntry> = cast currentInstanceMethodsByTypePath;
		for (entry in methodEntries) {
			if (hasMethodName(entry.methodNames, field))
				return true;
		}
		return false;
	}

	static function hasCurrentInstanceField(field:String):Bool {
		if (currentInstanceFieldsByTypePath == null || field == null || field.length == 0)
			return false;
		final fieldEntries:Array<_InstanceFieldEntry> = cast currentInstanceFieldsByTypePath;
		for (entry in fieldEntries) {
			if (entry.fields == null)
				continue;
			for (f in entry.fields) {
				if (HxFieldDecl.getName(f) == field)
					return true;
			}
		}
		return false;
	}

	/**
		Lowers an unqualified instance field read in Stage3 full-body output.

		Why:
		Stage3 object construction currently represents class instances as `HxAnon`
		objects, not typed OCaml records. Unqualified reads like `peeked1` inside an
		instance method therefore need to become dynamic reads from `this_`; treating
		them as locals produces unbound OCaml values during full-source bootstrap.
	**/
	static function stage3ThisFieldRead(field:String):String {
		return "(Obj.magic (HxAnon.get (Obj.repr this_) " + escapeOcamlString(field) + "))";
	}

	/**
		Lowers an unqualified instance field assignment in Stage3 full-body output.

		What:
		The expression evaluates the right-hand side once, writes it into the current
		`HxAnon` receiver, and returns the assigned value so expression-position
		assignments preserve the existing Stage3 assignment contract.
	**/
	static function stage3ThisFieldAssign(field:String, rhs:String):String {
		return "(let __hx_v = ("
			+ rhs
			+ ") in (HxAnon.set (Obj.repr this_) "
			+ escapeOcamlString(field)
			+ " (Obj.repr __hx_v); __hx_v))";
	}

	static function escapeOcamlString(s:String):String {
		if (s == null)
			return "\"\"";
		// Minimal escaping: enough for our fixtures.
		//
		// Note (bootstrap/OCaml backend):
		// - Avoid re-assigning the same local repeatedly (`out = ...`) here.
		// - During Stage3 bring-up, `hxhx` itself is compiled by our OCaml backend, and a
		//   bug/limitation in local-rebinding codegen can cause `out = StringTools.replace(...)`
		//   to drop the new value (result is evaluated and ignored).
		// - Nesting calls keeps the semantics correct even under conservative codegen.
		final out = StringTools.replace(StringTools.replace(StringTools.replace(StringTools.replace(StringTools.replace(s, "\\", "\\\\"), "\"", "\\\""), "\n",
			"\\n"), "\r", "\\r"), "\t",
			"\\t");
		return "\"" + out + "\"";
	}

	/**
		Best-effort constant folding for string expressions.

		Why
		- Stage 3 bring-up wants a tiny “escape hatch” for embedding raw OCaml expressions
		  via direct OCaml injection call-sites.
		- To keep Haxe sources readable, we often build these strings by concatenating
		  multiple string literals (e.g. `"(let\\n" + " ...\\n" + ")"`).
		- The bootstrap emitter does not implement general constant folding; this helper
		  exists solely to detect and fold the small subset we need.

		What
		- Returns the constant string value if `e` is provably a compile-time string
		  built from literals and `+` concatenation.
		- Returns `null` if the expression is not a safe constant string.
	**/
	static function constFoldString(e:HxExpr):Null<String> {
		return switch (e) {
			case EString(v):
				v == null ? "" : v;
			case EBinop("+", a, b):
				final sa = constFoldString(a);
				if (sa == null) null else {
					final sb = constFoldString(b);
					sb == null ? null : (sa + sb);
				}
			case ECast(expr, _hint) | ECheckType(expr, _hint):
				constFoldString(expr);
			case EParenthesized(expr, _) | EUntyped(expr):
				constFoldString(expr);
			case _:
				null;
		}
	}

	/**
		Read an emission-context map through its typed API, preserving missing keys as null.

		Native OCaml maps are hash tables, so reflecting on a `get` object field loses
		valid import and local-type bindings. The map type must survive this helper boundary.
		Inlining keeps each caller's concrete value type in generated OCaml.
	**/
	static inline function mapGetRaw<TValue>(mapLike:Null<Map<String, TValue>>, key:String):Null<TValue> {
		if (mapLike == null || key == null)
			return null;
		return mapLike.get(key);
	}

	/** Force a value through an erased boundary where Stage3 helper signatures are still Obj.t-based. */
	static function eraseBoundary<TIn, TOut>(value:TIn):TOut {
		return cast value;
	}

	/**
		Conservatively treat a trailing `Rest<T>` / `haxe.Rest<T>` parameter like a rest arg.

		Why
		- Upstream stdlib/extern surfaces frequently model variadics as a typed trailing
		  `Rest<T>` parameter instead of parser-level `...args` syntax.
		- Stage3 call-site lowering already knows how to pack a rest tail once `hasRest`
		  is true; the missing seam was signature recovery, not call emission.

		How
		- Prefer the parser-level rest flag when present.
		- Otherwise inspect the last parameter type hint and recognize the narrow upstream
		  forms we need for Haxe 4.3.7 compatibility.
		- Do not treat plain trailing dynamic-element array parameters as variadics.

		Why this restriction matters
		- Upstream reflection APIs like `Type.createInstance(cl, args)` and
		  `Reflect.callMethod(obj, func, args)` take a normal array argument.
		- Misclassifying those as rest parameters silently wraps the supplied array one
		  level deeper at call sites, which then fails OCaml typechecking.
	**/
	static inline function isRestLikeArg(arg:HxFunctionArg):Bool {
		if (arg == null)
			return false;
		if (HxFunctionArg.getIsRest(arg))
			return true;
		final hint = StringTools.trim(HxFunctionArg.getTypeHint(arg));
		return hint == "Rest"
			|| StringTools.startsWith(hint, "Rest<")
			|| StringTools.startsWith(hint, "haxe.Rest<")
			|| StringTools.startsWith(hint, "haxe.extern.Rest<");
	}

	static function exprToOcamlString(e:HxExpr, ?tyByIdent:Map<String, TyType>, ?arityByIdent:Map<String, Int>, ?staticImportByIdent:Map<String, String>,
			?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>, ?callSigByCallee:Map<String, EmitterCallSig>):String {
		// Preserve checked scalar results before rendering them as text. Boolean
		// bits must not become 1, and Int, Float, or Dynamic addition
		// (`floats[0] + floats[1]`, `boxed + 1`) must not become concatenation.
		final operand = currentTypedInitializer != null ? currentTypedInitializer.findCallArgument(e) : currentTypedFunction == null ? null : currentTypedFunction.findCallArgument(e);
		final operandKey = operand == null ? null : operand.type.getSemanticKey();
		if (operand != null
			&& (operandKey == "primitive:Int"
				|| (operandKey == "primitive:Float" && e.match(EBinop("+", _, _)))
				|| (operand.type.isDynamic() && e.match(EBinop(_, _, _)))
				|| backend.ocaml.Stage3OcamlStringConversion.isBoolText(operand.type, stage3AbstractUnderlying)))
			return backend.ocaml.Stage3OcamlStringConversion.convert(backend.ocaml.Stage3OcamlStringConversion.textType(operand.type, stage3AbstractUnderlying),
				exprToOcaml(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				currentFunctionLocalOcamlNames);
		if (operand != null
			&& backend.ocaml.Stage3OcamlStringConversion.isStringText(operand.type)
			&& !backend.ocaml.Stage3OcamlStringConversion.nonNullText(e))
			return backend.ocaml.Stage3OcamlStringConversion.stringText(e,
				exprToOcaml(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
		final tyByIdentRaw = tyByIdent;

		function tyLookup(name:String):Null<TyType> {
			return tyByIdentRaw == null ? null : tyByIdentRaw.get(name);
		}

		function stmtTyLookup(name:String):String {
			if (name == null || name.length == 0)
				return "";
			for (entry in currentStmtTyEntries)
				if (entry.name == name && entry.ty != null && entry.ty.length > 0)
					return entry.ty;
			final lowered = ocamlValueIdent(name);
			if (lowered != name)
				for (entry in currentStmtTyEntries)
					if (entry.name == lowered && entry.ty != null && entry.ty.length > 0)
						return entry.ty;
			return "";
		}

		function localHintLookup(name:String):Null<TyType> {
			return currentFunctionLocalTypeHints == null ? null : currentFunctionLocalTypeHints.get(name);
		}

		inline function resolveTyIdentName(name:String):String {
			if (tyLookup(name) != null)
				return name;
			final lowered = ocamlValueIdent(name);
			return lowered != name && tyLookup(lowered) != null ? lowered : name;
		}

		function tyForIdent(name:String):String {
			final exact = exactFunctionLocalType(name);
			if (exact != null)
				return exact.toString();
			final t = tyLookup(resolveTyIdentName(name));
			final ts = t == null ? "" : t.toString();
			final shouldUseLocalHint = t == null || ts.length == 0 || ts == "Dynamic" || ts == "Unknown" || ts == "Array";
			if (shouldUseLocalHint) {
				final stmtTy = stmtTyLookup(name);
				if (stmtTy.length > 0 && stmtTy != "Dynamic" && stmtTy != "Unknown" && stmtTy != "Array")
					return stmtTy;
				if (currentFunctionLocalTypeHints != null) {
					final hinted = localHintLookup(name);
					if (hinted != null) {
						final hintedS = hinted.toString();
						if (hintedS.length > 0 && hintedS != "Dynamic" && hintedS != "Unknown" && hintedS != "Array")
							return hintedS;
					}
					final lowered = ocamlValueIdent(name);
					if (lowered != name) {
						final loweredHint = localHintLookup(lowered);
						if (loweredHint != null) {
							final loweredHintS = loweredHint.toString();
							if (loweredHintS.length > 0 && loweredHintS != "Dynamic" && loweredHintS != "Unknown" && loweredHintS != "Array")
								return loweredHintS;
						}
					}
				}
			}
			return ts;
		}

		inline function condToOcamlBoolForString(cond:HxExpr):String {
			return conditionValue(cond,
				exprToOcaml(cond, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
		}

		var emitStringExpr:HxExpr->String = null;
		// A `UInt` concatenation operand prints its unsigned value, as upstream's
		// `UInt.toString` does. A bare `UInt` passed to `Sys.println(v:Dynamic)` is
		// erased to its Int on upstream too, so only operands are converted.
		function emitConcatOperand(operand:HxExpr):String {
			final exact = stage3ExactExprType(operand);
			if (!backend.ocaml.Stage3OcamlStringConversion.isUnsigned(exact))
				return emitStringExpr(operand);
			return backend.ocaml.Stage3OcamlStringConversion.convert(exact,
				exprToOcaml(operand, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				currentFunctionLocalOcamlNames);
		}
		emitStringExpr = function(expr:HxExpr):String {
			final staticRead = stage3StoredStaticRead(expr);
			if (staticRead != null)
				return backend.ocaml.Stage3OcamlStringConversion.convert(staticRead.getType(),
					exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
					currentFunctionLocalOcamlNames);
			final concatType = currentTypedInitializer != null ? currentTypedInitializer.findStringConcatOperandType(expr) : currentTypedFunction == null ? null : currentTypedFunction.findStringConcatOperandType(expr);
			final boolText = backend.ocaml.Stage3OcamlStringConversion.boolTextType(concatType, stage3AbstractUnderlying);
			if (boolText != null)
				return backend.ocaml.Stage3OcamlStringConversion.convert(boolText,
					exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
					currentFunctionLocalOcamlNames);
			switch expr {
				// A parenthesized String concatenation keeps its typed operands; a
				// parenthesized Int addition is not a concatenation.
				case EParenthesized(inner = EBinop("+", _, _), _) if (backend.ocaml.Stage3OcamlStringConversion.isStringText(concatType)):
					return "(" + emitStringExpr(inner) + ")";
				case _ if (backend.ocaml.Stage3OcamlStringConversion.isStringText(concatType)
					&& !backend.ocaml.Stage3OcamlStringConversion.nonNullText(expr)):
					return backend.ocaml.Stage3OcamlStringConversion.stringText(expr,
						exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
				case _:
			}
			return switch (expr) {
				case EString(v): escapeOcamlString(v);
				case EEnumValue(name): escapeOcamlString(name);
				// When an expression is demanded as a string (e.g. trace/println), treat `+` as
				// string concatenation and lower it to OCaml's `^`.
				// The typed result decides: `ratio + 0.25` stays Float addition.
				// Operands go through emitConcatOperand, which prints a UInt unsigned.
				case EBinop("+", a, b) if (stage3IsStringExpr(expr, tyByIdent)):
					backend.ocaml.Stage3OcamlOrderedOperands.concat(emitConcatOperand(a), emitConcatOperand(b), stage3OperandIsStable(a),
						stage3OperandIsStable(b), currentFunctionLocalOcamlNames);
				case EBinop("+", _, _) if (stage3ExactExprType(expr) != null):
					backend.ocaml.Stage3OcamlStringConversion.convert(stage3ExactExprType(expr),
						exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
						currentFunctionLocalOcamlNames);
				case EBinop("+", a, b):
					backend.ocaml.Stage3OcamlOrderedOperands.concat(emitConcatOperand(a), emitConcatOperand(b), stage3OperandIsStable(a),
						stage3OperandIsStable(b), currentFunctionLocalOcamlNames);
				case ECall(EField(EIdent("Std"), "string"), [arg]):
					// String interpolation lowering uses `Std.string(...)` to force stringification.
					//
					// Important
					// - Do not inline this as `emitStringExpr(arg)`:
					//   - it would degrade complex values (arrays, tagged values) to `<unsupported>`,
					//   - and it would diverge from the target runtime’s own stringification behavior.
					backend.ocaml.Stage3OcamlStringConversion.convert(backend.ocaml.Stage3OcamlStringConversion.textType(callArgumentType(arg),
						stage3AbstractUnderlying),
						exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
						currentFunctionLocalOcamlNames);
				case ECall(EField(_obj, "join"), [_sep]):
					// Bring-up: join returns a string; delegate to normal expression lowering when available.
					exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				// Bootstrap: allow string-y ternaries in upstream-ish code (runci/System.hx).
				case ETernary(cond, thenExpr, elseExpr):
					"(if "
					+ condToOcamlBoolForString(cond)
					+ " then "
					+ emitStringExpr(thenExpr)
					+ " else "
					+ emitStringExpr(elseExpr)
					+ ")";
				case EInt(v): "string_of_int " + Std.string(v);
				case EBool(v): "string_of_bool " + (v ? "true" : "false");
				case EFloat(v): "HxRuntime.float_toStdString (" + ocamlFloatLiteral(v) + ")";
				case EIdent(name) if (tyForIdent(name) == "Int"):
					// Stage3 local type hints are best-effort during upstream-suite bring-up.
					// Use the runtime `Std.string` path for identifiers so stale numeric hints
					// do not turn string iterator variables (for example `field`) into
					// `string_of_int field` in concatenations.
					"HxDynamic.toStdString (Obj.repr (" + ocamlReadValueIdent(name) + "))";
				case EIdent(name) if (tyForIdent(name) == "Float"):
					"HxDynamic.toStdString (Obj.repr (" + ocamlReadValueIdent(name) + "))";
				case EIdent(name) if (exactFunctionLocalType(name) != null
					&& exactFunctionLocalType(name).getSemanticKey() == "primitive:Bool"):
					// Exact local facts authorize a native Boolean read, including typed catches.
					"string_of_bool (" + ocamlReadValueIdent(name) + ")";
				case EIdent(name) if (tyForIdent(name) == "Bool"):
					// Keep stringification resilient when best-effort inference mislabels a non-bool
					// value as `Bool` (for example, some stage0-fed static-final shapes during bring-up).
					//
					// `string_of_bool` would hard-fail OCaml typechecking in that case, while
					// `Std.string`-style runtime stringification stays safe for both true bools and
					// inference slips.
					"HxDynamic.toStdString (Obj.repr (" + ocamlReadValueIdent(name) + "))";
				case EIdent(name) if (tyForIdent(name) == "String"):
					ocamlReadValueIdent(name);
				case EIdent(name) if (StringTools.startsWith(tyForIdent(name), "Array<")):
					// Haxe string interpolation uses `Std.string(...)` for non-strings.
					// For `Array<String>`, upstream RunCi relies on `Array.toString()` semantics,
					// which are equivalent to `join(",")`.
					//
					// Using `Std.string` on our array representation would currently degrade to
					// "<object>" (because the shared Dynamic conversion cannot reliably detect records).
					final t = tyForIdent(name);
					final compact = StringTools.replace(t, " ", "");
					(compact.indexOf("Array<String>") == 0) ? ("HxBootArray.join (" + ocamlReadValueIdent(name) +
						") (\",\") (fun (s : string) -> s)") : ("HxDynamic.toStdString (Obj.repr ("
						+ ocamlReadValueIdent(name) + "))");
				case EIdent(name) if (tyForIdent(name) == "Array"):
					"HxDynamic.toStdString (Obj.repr (" + ocamlReadValueIdent(name) + "))";
				case _ if (stage3IsBoolExpr(expr, tyByIdent, callSigByCallee)):
					final rendered = exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee);
					"string_of_bool (" + rendered + ")";
				case _:
					// Bring-up default: prefer *some* stringification over `<unsupported>` so
					// upstream harness logs remain readable (and don't change meaning).
					//
					// Note: this uses the backend's `Std.string` implementation (Haxe semantics),
					// not OCaml's `Stdlib.string_of_*`.
					"HxDynamic.toStdString (Obj.repr (" + exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath,
						moduleNameByPkgAndClass, callSigByCallee) + "))";
			}
		};

		return emitStringExpr(e);
	}

	/**
		Resolves a short type or static-member name without borrowing another
		module's imports. A supplied map is the complete import context for the
		module being emitted, so a missing entry means that the name is not an
		import there. The graph-wide fallback remains available only to legacy
		emission contexts that cannot supply a module-local map.
	**/
	static function staticImportModuleForStage3(name:String, ?staticImportByIdent:Map<String, String>):String {
		if (staticImportByIdent != null) {
			final resolved = staticImportByIdent.get(name);
			if (resolved != null)
				return resolved;
			return null;
		}
		final globalResolved = currentGlobalImportAliasByIdent.get(name);
		return globalResolved == null ? null : globalResolved;
	}

	static function moduleNameForStage3Key(key:String, ?moduleNameByPkgAndClass:Map<String, String>):String {
		if (moduleNameByPkgAndClass != null) {
			final resolved = moduleNameByPkgAndClass.get(key);
			if (resolved != null)
				return resolved;
		}
		for (entry in currentModuleNameEntries)
			if (entry.key == key)
				return entry.moduleName;
		return null;
	}

	static function isKnownModuleNameForStage3(name:String):Bool {
		return currentKnownModuleNames != null && currentKnownModuleNames.exists(name);
	}

	static function stage3HasStmtValueIdent(name:String):Bool {
		if (name == null || name.length == 0)
			return false;
		for (entry in currentStmtTyEntries)
			if (entry.name == name)
				return true;
		return false;
	}

	static function stage3HasTyIdent(name:String, ?tyByIdent:Map<String, TyType>):Bool {
		return stage3HasLocalValueIdent(name) || stage3TyLookup(name, tyByIdent) != null || stage3HasStmtValueIdent(name);
	}

	static function stage3HasLocalValueIdent(name:String):Bool {
		final names = currentFunctionLocalOcamlNames;
		return names != null && names.findTargetName(name) != null;
	}

	static function stage3HasThisBinding(?tyByIdent:Map<String, TyType>):Bool {
		return stage3HasTyIdent("this", tyByIdent) || stage3HasTyIdent("this_", tyByIdent);
	}

	static function stage3HasArity(name:String, ?arityByIdent:Map<String, Int>):Bool {
		return arityByIdent != null && arityByIdent.exists(name);
	}

	static function stage3ArityFor(name:String, ?arityByIdent:Map<String, Int>):Int {
		if (arityByIdent == null)
			return 0;
		final resolved = arityByIdent.get(name);
		if (resolved == null)
			return 0;
		return resolved;
	}

	/**
		Look up the declared parameters for one emitted call target.

		This boundary deliberately uses the typed `Map` API. The generic reflection
		helper used by older bring-up paths cannot discover `Map.get` after hxhx itself
		has been compiled to native OCaml, even though the key is present. A direct lookup
		therefore keeps the same signature available in both the development compiler and
		the stage0-free native compiler.
	**/
	static function callSigForStage3(callee:String, ?callSigByCallee:Map<String, EmitterCallSig>):Null<EmitterCallSig> {
		final resolved = EmitterCallSigIndex.get(callSigByCallee, callee);
		return resolved == null ? null : cast resolved;
	}

	/**
		Resolves the selected declaration for a static type-path call.

		The signature index stores qualified keys such as `Haxe_Timer.stamp`.
		Numeric classification must apply the current module's selected import before
		using a short name. Otherwise, an unrelated `Timer` module can hide the
		declaration selected by `import haxe.Timer`.
	**/
	static function qualifiedCallSigForStage3(owner:HxExpr, field:String, ?callSigByCallee:Map<String, EmitterCallSig>,
			?staticImportByIdent:Map<String, String>):Null<EmitterCallSig> {
		final parts = tryExtractTypePathPartsFromExpr(owner);
		if (parts == null || parts.length == 0 || !isUpperStart(parts[parts.length - 1]))
			return null;
		final loweredField = ocamlValueIdent(field);
		var moduleName = ocamlModuleNameFromTypePathParts(parts);
		if (parts.length == 1) {
			final importedModule = staticImportModuleForStage3(parts[0], staticImportByIdent);
			if (importedModule != null && importedModule.length > 0)
				moduleName = importedModule;
		}
		var signature = callSigForStage3(moduleName + "." + loweredField, callSigByCallee);
		if (signature == null && loweredField != field)
			signature = callSigForStage3(moduleName + "." + field, callSigByCallee);
		if (signature == null)
			signature = resolveQualifiedModuleCallSigByEmittedModuleNameForStage3(moduleName, field, loweredField);
		if (signature == null && currentModuleFilePath != null && currentModuleFilePath.length > 0)
			signature = resolveQualifiedModuleCallSig(currentModuleFilePath, parts, field, loweredField);
		return signature;
	}

	static function resolveQualifiedModuleCallSigByEmittedModuleNameForStage3(moduleName:String, field:String, loweredField:String,
			?currentPackagePath:String):Null<EmitterCallSig> {
		if (moduleName == null || moduleName.length == 0 || currentModuleFilePath == null || currentModuleFilePath.length == 0)
			return null;
		final currentPkg = currentPackagePath == null ? "" : StringTools.trim(currentPackagePath);
		var bestSamePkg:Null<EmitterCallSig> = null;
		var bestAny:Null<EmitterCallSig> = null;
		for (entry in currentModuleNameEntries) {
			if (entry.moduleName != moduleName)
				continue;
			final colon = entry.key.indexOf(":");
			final pkg = colon < 0 ? "" : entry.key.substr(0, colon);
			final raw = colon < 0 ? entry.key : entry.key.substr(colon + 1);
			if (raw.length == 0)
				continue;
			final parts = raw.split(".");
			if (parts.length == 0)
				continue;
			final resolved = resolveQualifiedModuleCallSig(currentModuleFilePath, parts, field, loweredField);
			if (resolved == null)
				continue;
			if (pkg == currentPkg)
				return resolved;
			if (bestSamePkg == null && StringTools.startsWith(currentPkg, pkg) && pkg.length > 0)
				bestSamePkg = resolved;
			if (bestAny == null)
				bestAny = resolved;
		}
		return bestSamePkg != null ? bestSamePkg : bestAny;
	}

	static function currentModuleShortNameForStage3(?currentPackagePath:String):String {
		if (currentOcamlModuleName == null)
			return "";
		final moduleName = currentOcamlModuleName;
		var prefix = "";
		if (currentPackagePath != null) {
			final pkg = StringTools.trim(currentPackagePath);
			if (pkg.length > 0)
				prefix = ocamlModuleNameFromTypePathParts(pkg.split(".")) + "_";
		}
		if (prefix.length > 0 && StringTools.startsWith(moduleName, prefix))
			return moduleName.substr(prefix.length);
		final lastUnderscore = moduleName.lastIndexOf("_");
		return lastUnderscore < 0 ? moduleName : moduleName.substr(lastUnderscore + 1);
	}

	/**
		Return a canonical identity for an emitted call target without changing its
		rendered OCaml name. Unqualified function calls belong to the current module
		unless a parameter or local value shadows that name.
	**/
	static function canonicalCallTargetForStage3(renderedCallee:String, ?arityByIdent:Map<String, Int>):String {
		if (renderedCallee == null || renderedCallee.length == 0 || currentOcamlModuleName == null)
			return renderedCallee;
		final firstSpace = renderedCallee.indexOf(" ");
		final head = firstSpace < 0 ? renderedCallee : renderedCallee.substr(0, firstSpace);
		if (head.length == 0
			|| head.indexOf(".") >= 0
			|| head.indexOf("(") >= 0
			|| !stage3HasArity(head, arityByIdent)
			|| (currentFunctionShadowingValueNames != null && currentFunctionShadowingValueNames.exists(head)))
			return renderedCallee;
		return currentOcamlModuleName + "." + renderedCallee;
	}

	static function extendTyByIdentForStage3(ty:Map<String, TyType>, name:String, t:TyType):Map<String, TyType> {
		final out = new Map<String, TyType>();
		final keys:Null<Iterator<String>> = ty == null ? null : ty.keys();
		if (keys != null)
			for (k in keys) {
				final existing = ty.get(k);
				if (existing != null)
					out.set(k, existing);
			}
		out.set(name, t);
		return out;
	}

	static function extendTyByIdentManyForStage3(ty:Map<String, TyType>, names:Array<String>, t:TyType):Map<String, TyType> {
		final out = new Map<String, TyType>();
		final keys:Null<Iterator<String>> = ty == null ? null : ty.keys();
		if (keys != null)
			for (k in keys) {
				final existing = ty.get(k);
				if (existing != null)
					out.set(k, existing);
			}
		if (names != null)
			for (name in names)
				out.set(name, t);
		return out;
	}

	/**
		Return the declared parameter types from an explicitly typed function value.

		Typed-body projection represents a compiler-created temporary as an immediately
		called function and attaches the temporary's Haxe type to that function. Native
		Stage3 may use those explicit types when its older optional map argument is not
		readable. An ordinary untyped function is deliberately excluded: guessing that
		all function parameters have one OCaml representation can make a Haxe `Dynamic`
		value incorrectly behave like both an OCaml `bool` and an OCaml `int`.
	**/
	static function stage3TypedLambdaArgumentTypes(typeHint:String, argumentCount:Int):Null<Array<TyType>> {
		final functionType = TyType.fromHintText(typeHint);
		if (!functionType.isFunction())
			return null;
		final arguments = functionType.getFunctionArguments();
		if (arguments.length != argumentCount)
			return null;
		for (argument in arguments)
			if (argument == null || argument.isUnknown() || argument.isDynamic())
				return null;
		return arguments;
	}

	/**
		Lower one explicitly typed nested function while its parameters are visible.

		Native Stage3 currently receives some optional map arguments through an erased
		OCaml boundary. Statement-local entries are the stable fallback already used by
		identifier lookup, so parameters whose concrete types came from the function's
		type ascription are added for the recursive lowering call. The previous scope
		is restored on success or failure so compiler-server requests cannot leak names.
	**/
	static function withStage3TemporaryTypeEntries(names:Array<String>, types:Array<TyType>, render:Void->String):String {
		final previous = currentStmtTyEntries;
		final next = new Array<_LocalTyEntry>();
		function containsName(name:String):Bool {
			for (entry in next)
				if (entry.name == name)
					return true;
			return false;
		}
		if (names != null)
			for (index in 0...names.length) {
				final name = names[index];
				final type = types != null && index < types.length ? types[index] : null;
				if (name != null && name.length > 0 && name != "_" && type != null && !containsName(name))
					next.push(new _LocalTyEntry(name, type.toString()));
			}
		if (previous != null)
			for (entry in previous)
				if (entry != null && !containsName(entry.name))
					next.push(entry);
		currentStmtTyEntries = next;
		var result = "";
		try {
			result = render();
		} catch (error:haxe.io.Error) {
			currentStmtTyEntries = previous;
			throw error;
		} catch (error:String) {
			currentStmtTyEntries = previous;
			throw error;
		} catch (error:haxe.Exception) {
			currentStmtTyEntries = previous;
			throw error;
		}
		currentStmtTyEntries = previous;
		return result;
	}

	static function collectStage3PatternBindingNames(pattern:HxSwitchPattern):Array<String> {
		final out = new Array<String>();
		function add(name:String):Void {
			if (name != null && name.length > 0 && name != "_" && out.indexOf(name) < 0)
				out.push(name);
		}
		function walk(p:HxSwitchPattern):Void {
			if (p == null)
				return;
			switch (p) {
				case PBind(name):
					add(name);
				case PCapture(name, inner):
					add(name);
					walk(inner);
				case PEnumExtract(_name, args):
					if (args != null)
						for (arg in args)
							walk(arg);
				case PObject(_fieldNames, fieldPatterns):
					if (fieldPatterns != null)
						for (fieldPattern in fieldPatterns)
							walk(fieldPattern);
				case PArray(items):
					if (items != null)
						for (item in items)
							walk(item);
				case PExtractor(_extractorText, resultPattern):
					walk(resultPattern);
				case PGuard(inner, _), PUnsupportedPattern(inner):
					walk(inner);
				case POr(patterns):
					if (patterns != null)
						for (inner in patterns)
							walk(inner);
				case _:
			}
		}
		walk(pattern);
		return out;
	}

	static function extendPatternBindingTypes(ty:Map<String, TyType>, pattern:HxSwitchPattern):Map<String, TyType> {
		final out:Map<String, TyType> = new Map();
		final keys:Null<Iterator<String>> = ty == null ? null : ty.keys();
		if (keys != null)
			for (k in keys) {
				final existing = ty.get(k);
				if (existing != null)
					out.set(k, existing);
			}
		for (name in collectStage3PatternBindingNames(pattern)) {
			final exact = exactFunctionLocalType(name);
			out.set(name, exact != null ? exact : TyType.fromHintText("Dynamic"));
		}
		return out;
	}

	static function collectMutablePatternBindings(pattern:HxSwitchPattern, assigned:Map<String, Bool>, out:Map<String, Bool>):Array<String> {
		final added = new Array<String>();
		for (name in collectStage3PatternBindingNames(pattern)) {
			if (assigned.get(name) == true) {
				if (out != null)
					out.set(name, true);
				if (added.indexOf(name) < 0)
					added.push(name);
			}
		}
		return added;
	}

	static function withPatternMutableRefs(names:Array<String>, render:Void->String):String {
		if (names == null || names.length == 0)
			return render();
		final previous = currentMutableLocalRefNames == null ? [] : currentMutableLocalRefNames.copy();
		if (currentMutableLocalRefNames == null)
			currentMutableLocalRefNames = [];
		for (name in names)
			if (currentMutableLocalRefNames.indexOf(name) < 0)
				currentMutableLocalRefNames.push(name);
		var result = "";
		try {
			result = render();
		} catch (error:haxe.io.Error) {
			currentMutableLocalRefNames = previous;
			throw error;
		} catch (error:String) {
			currentMutableLocalRefNames = previous;
			throw error;
		} catch (error:haxe.Exception) {
			currentMutableLocalRefNames = previous;
			throw error;
		}
		currentMutableLocalRefNames = previous;
		return result;
	}

	/**
		Why:
		Static/module field access is a large hot branch while Stage3 full-emits
		this emitter. Keeping the package-walk logic out of the local `EField`
		case reduces the body shape the bootstrap emitter has to lower.

		What:
		Returns OCaml for `<type path>.field` access when the receiver is known to
		be a static/module path. Returns `null` for normal instance-field fallback.

		How:
		This mirrors the previous local resolution order: static imports first,
		then module-local helper providers, then package-relative type-path lookup
		with the existing same-package fallback and Int64 import override.
	**/
	static function tryExprToOcamlStage3StaticField(obj:HxExpr, field:String, ?staticImportByIdent:Map<String, String>, ?currentPackagePath:String,
			?moduleNameByPkgAndClass:Map<String, String>):Null<String> {
		switch (obj) {
			case EIdent(typeName):
				final importedModule = staticImportModuleForStage3(typeName, staticImportByIdent);
				if (importedModule != null && importedModule.length > 0) {
					return (currentOcamlModuleName != null
						&& importedModule == currentOcamlModuleName) ? ocamlValueIdent(field) : (importedModule + "."
							+ ocamlModuleValueIdent(importedModule, field));
				}
				if (currentOcamlModuleName != null && isUpperStart(typeName)) {
					final inCurrentModule = currentInstanceFieldsFor(typeName) != null || currentInstanceMethodsFor(typeName) != null;
					if (inCurrentModule && typeName != currentModuleShortNameForStage3(currentPackagePath)) {
						final localHelperModule = currentOcamlModuleName + "_" + typeName;
						return localHelperModule + "." + ocamlValueIdent(field);
					}
				}
			case _:
		}

		final parts = tryExtractTypePathPartsFromExpr(obj);
		if (parts == null || parts.length == 0 || !isUpperStart(parts[parts.length - 1]))
			return null;

		var modName = ocamlModuleNameFromTypePathParts(parts);
		var resolvedByModuleIndex = false;
		if (moduleNameByPkgAndClass != null) {
			final raw = parts.join(".");
			var cur = currentPackagePath == null ? "" : StringTools.trim(currentPackagePath);
			while (true) {
				final key = cur + ":" + raw;
				final local = moduleNameForStage3Key(key, moduleNameByPkgAndClass);
				if (local != null && local.length > 0) {
					modName = local;
					resolvedByModuleIndex = true;
					break;
				}
				if (cur.length == 0)
					break;
				final lastDot = cur.lastIndexOf(".");
				cur = lastDot < 0 ? "" : cur.substr(0, lastDot);
			}

			if (!resolvedByModuleIndex
				&& !isKnownModuleNameForStage3(modName)
				&& modName == ocamlModuleNameFromTypePathParts(parts)
				&& parts.length == 1) {
				final curPkg = currentPackagePath == null ? "" : StringTools.trim(currentPackagePath);
				if (curPkg.length > 0) {
					final qualifiedParts = curPkg.split(".");
					for (p in parts)
						qualifiedParts.push(p);
					modName = ocamlModuleNameFromTypePathParts(qualifiedParts);
				}
			}
		}
		if (parts.length == 1 && parts[0] == "Int64" && currentImportInt64 != null && currentImportInt64.length > 0) {
			modName = currentImportInt64;
		}
		return (currentOcamlModuleName != null && modName == currentOcamlModuleName) ? ocamlValueIdent(field) : (modName + "."
			+ ocamlModuleValueIdent(modName, field));
	}

	static function exprToOcamlStage3FieldAccess(obj:HxExpr, field:String, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):String {
		if (field == "length") {
			final o = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
			// The typed receiver decides first: a field, index, or call result
			// typed `String`/`Array` (or `Null<...>` of them) has no other fact
			// the spelling-based checks below could recover.
			final typed = backend.ocaml.Stage3OcamlMemberLength.lower(stage3ExactExprType(obj), o, escapeOcamlString);
			if (typed != null)
				return typed;
			if (stage3IsStringExpr(obj, tyByIdent)) {
				return "HxString.length (" + o + ")";
			}
			// A selected call that returns an Array, such as `text.split(",")`,
			// carries its typed result; a dynamic field lookup would return null.
			final selectedResult = switch [TypedExactStaticCallSource.decode(obj), TypedExactCallSource.decodeInstance(obj)] {
				case [staticCall, _] if (staticCall != null): staticCall.resultType;
				case [_, instanceCall] if (instanceCall != null): instanceCall.resultType;
				case _: null;
			};
			if (selectedResult != null && StringTools.startsWith(selectedResult, "Array<"))
				return "HxBootArray.length (" + o + ")";
			switch (obj) {
				case EArrayDecl(_):
					return "HxBootArray.length (" + o + ")";
				case EIdent(name):
					final t = stage3TyForIdent(name, tyByIdent);
					if (t == "String")
						return "HxString.length (" + o + ")";
					if (StringTools.startsWith(t, "Array<"))
						return "HxBootArray.length (" + o + ")";
					return emitUnknownLengthStage3(o);
				case _:
			}
		}

		if (field == "stdout" && stage3IsSysIoProcessExpr(obj, tyByIdent)) {
			return "HxBootProcess.stdout ("
				+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
				+ ")";
		}
		if (field == "stderr" && stage3IsSysIoProcessExpr(obj, tyByIdent)) {
			return "HxBootProcess.stderr ("
				+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
				+ ")";
		}
		if ((field == "high" || field == "low") && stage3IsInt64Expr(obj, tyByIdent)) {
			return "((Obj.magic (HxAnon.get (Obj.repr ("
				+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
				+ ")) "
				+ escapeOcamlString(field)
				+ ")) : int)";
		}

		// Exact inherited instance calls arrive with their declaring type as the
		// receiver path and `this` already inserted as the first argument. Instance
		// methods are top-level OCaml functions, so a known qualified call signature
		// is sufficient to expose that ABI without treating the method as a static
		// Haxe field.
		if (isTypePathExpr(obj)) {
			final ownerParts = tryExtractTypePathPartsFromExpr(obj);
			if (ownerParts != null && ownerParts.length > 0) {
				final ownerModule = ocamlModuleNameFromTypePathParts(ownerParts);
				final qualifiedMethod = ownerModule + "." + ocamlModuleValueIdent(ownerModule, field);
				if (callSigForStage3(qualifiedMethod, callSigByCallee) != null)
					return qualifiedMethod;
			}
		}

		final staticField = tryExprToOcamlStage3StaticField(obj, field, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
		if (staticField == null)
			backend.ocaml.Stage3OcamlMemberLength.rejectDynamicLookup(stage3ExactExprType(obj), field);
		return staticField != null ? staticField : ("(Obj.magic (HxAnon.get (Obj.repr ("
			+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
			+ ")) "
			+ escapeOcamlString(field)
			+ "))");
	}

	/**
		Why:
		Array-comprehension lowering is independent from `exprToOcaml`'s local type
		predicates but previously lived directly in the already-large expression
		switch. Pulling it out keeps the self-emitted expression body smaller.

		What:
		Lowers the small Stage3-supported subset of Haxe array comprehensions:
		range loops and array-like iterables that append each yielded value.

		How:
		The loop variable is added to a cloned type context before lowering the
		yield expression, preserving the old local branch behavior.
	**/
	static function exprToOcamlArrayComprehension(name:String, iterable:HxExpr, guardExpr:Null<HxExpr>, yieldExpr:HxExpr, ?arityByIdent:Map<String, Int>,
			?tyByIdent:Map<String, TyType>, ?staticImportByIdent:Map<String, String>, ?currentPackagePath:String,
			?moduleNameByPkgAndClass:Map<String, String>, ?callSigByCallee:Map<String, EmitterCallSig>):String {
		final out = "__arr_comp_out";
		final v = requireOcamlFunctionLocalValueIdent(name);
		final loopTy = switch (iterable) {
			case ERange(_, _):
				TyType.fromHintText("Int");
			case _:
				TyType.fromHintText("Dynamic");
		};
		final ty2 = extendTyByIdentForStage3(tyByIdent, name, loopTy);
		final guard = guardExpr == null ? null : exprToOcaml(guardExpr, arityByIdent, ty2, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
		final body = exprToOcaml(yieldExpr, arityByIdent, ty2, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
		final pushExpr = guard == null ? "ignore (HxBootArray.push " + out + " (" + body + "))" : "(if ("
			+ guard
			+ ") then ignore (HxBootArray.push "
			+ out
			+ " ("
			+ body
			+ ")) else ())";
		return switch (iterable) {
			case ERange(startExpr, endExpr):
				final start = exprToOcaml(startExpr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee);
				final end = exprToOcaml(endExpr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				"(let "
				+ out
				+ " = HxBootArray.create () in "
				+ "let __start = ("
				+ rangeBoundCarrier(startExpr, start)
				+ ") in "
				+ "let __end = ("
				+ rangeBoundCarrier(endExpr, end)
				+ ") in "
				+ "(if (__end <= __start) then () else (for "
				+ v
				+ " = __start to (__end - 1) do "
				+ pushExpr
				+ " done)); "
				+ out
				+ ")";
			case _:
				final it = exprToOcaml(iterable, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				"(let "
				+ out
				+ " = HxBootArray.create () in "
				+ "HxBootArray.iter ("
				+ it
				+ ") (fun "
				+ v
				+ " -> "
				+ pushExpr
				+ "); "
				+ out
				+ ")";
		};
	}

	/**
		Why:
		Bare identifier lowering sits directly on the current hxhx-full-emit hot path
		while this emitter self-emits. Keeping the branch body in a static helper
		reduces the expression switch shape without changing identifier semantics.

		What:
		Lowers one `EIdent` using caller-computed context predicates. The helper
		distinguishes bound method captures, locals, static methods, static imports,
		uppercase value/type names, and final bring-up poison fallback.

		How:
		The caller owns context-sensitive lookups such as local type maps and mutable
		ref tracking; this helper only applies the established precedence order and
		emits the same OCaml snippets as the former inline switch branch.
	**/
	static function exprToOcamlIdentStage3(name:String, hasCurrentInstanceMethod:Bool, hasCurrentInstanceField:Bool, hasThisBinding:Bool, hasTyIdent:Bool,
			hasShadowingLocalValueIdent:Bool, isMutableLocalRef:Bool, hasArity:Bool, staticImportModule:String):String {
		if (hasShadowingLocalValueIdent || isMutableLocalRef) {
			return ocamlReadValueIdent(name);
		}
		if (hasCurrentInstanceMethod && hasThisBinding) {
			return ocamlValueIdent(name) + " (this_)";
		}
		if (hasTyIdent) {
			return ocamlReadValueIdent(name);
		}
		if (hasCurrentInstanceField && hasThisBinding) {
			return stage3ThisFieldRead(name);
		}
		if (hasArity) {
			return ocamlValueIdent(name);
		}
		if (staticImportModule != null) {
			return staticImportModule + "." + ocamlValueIdent(name);
		}
		if (isUpperStart(name)) {
			return "(Obj.magic 0)";
		}
		return "(Obj.magic 0)";
	}

	/**
		Why:
		`ENew` lowering is another bulky expression-switch branch encountered while
		Stage3 emits this file. Pulling it out keeps the self-emitted `exprToOcaml`
		body smaller and avoids adding another generated-OCaml patch seam.

		What:
		Lowers the current Stage3-supported allocation subset: empty arrays,
		`sys.io.Process`, and best-effort construction of current-module anonymous
		object records with optional constructor invocation.

		How:
		Runtime-backed constructors use dedicated shims. Current-module class-like
		constructors allocate `HxAnon`, initialize declared fields to null, then call
		the generated `new` method when present, preserving the previous inline order.

		This legacy allocation fallback still seeds non-current-module fields from
		constructor arguments. Emitting helper method bodies does not repair that
		separate allocation limitation; callers must not infer constructor parity
		from the absence of a partial-body emission mode.
	**/
	static function exprToOcamlNewStage3(typePath:String, args:Array<HxExpr>, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):String {
		if (isStage3StdArrayCtorTypePath(typePath) && args.length == 0) {
			return "HxBootArray.create ()";
		}
		if ((typePath == "sys.io.Process" || typePath == "sys.io.Process.Process") && (args.length == 2 || args.length == 3)) {
			return "HxBootProcess.spawn ("
				+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
				+ ") ("
				+ exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
				+ ")";
		}
		final fields = currentInstanceFieldsFor(typePath);
		if (fields == null)
			return "(Obj.magic 0)";
		final ctorMethods = currentInstanceMethodsFor(typePath);
		final rawTypePath = typePath == null ? "" : StringTools.trim(typePath);
		final typeParts = rawTypePath.length == 0 ? [] : rawTypePath.split(".");
		final typeShortName = typeParts.length == 0 ? rawTypePath : typeParts[typeParts.length - 1];
		final isCurrentModuleCtor = typeShortName == currentModuleShortNameForStage3(currentPackagePath);
		final ctorName = ocamlValueIdent("new");
		function ctorArgToOcaml(a:HxExpr):String {
			return switch (a) {
				case EIdent(name)
					if (stage3StoredStaticRead(a) == null
						&& (stage3HasTyIdent(name, tyByIdent) || stage3HasStmtValueIdent(name) || stage3HasLocalValueIdent(name)
							|| isMutableLocalRefIdent(name))):
					ocamlReadValueIdent(name);
				case _:
					exprToOcaml(a, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
			}
		}
		final argCodes = args.map(a -> "(" + ctorArgToOcaml(a) + ")");
		final ctorCall = isCurrentModuleCtor
			&& hasMethodName(ctorMethods,
				"new") ? ("ignore (" + ctorName + " (__hx_obj)" + (argCodes.length == 0 ? "" : (" " + argCodes.join(" "))) + ")") : "()";
		final initStmts = new Array<String>();
		var fieldIndex = 0;
		for (f in fields) {
			final fieldName = HxFieldDecl.getName(f);
			if (fieldName == null || fieldName.length == 0)
				continue;
			final valueExpr = (!isCurrentModuleCtor && fieldIndex < argCodes.length) ? ("(Obj.repr " + argCodes[fieldIndex] + ")") : "HxRuntime.hx_null";
			initStmts.push("HxAnon.set (Obj.repr __hx_obj) " + escapeOcamlString(fieldName) + " " + valueExpr);
			fieldIndex += 1;
		}
		return "(let __hx_obj = HxAnon.create () in "
			+ (initStmts.length == 0 ? "" : (initStmts.join("; ") + "; "))
			+ ctorCall
			+ "; __hx_obj)";
	}

	/**
		Whether `abstractThisAssignment` decides an assignment to `this` in the
		current function. Upstream Haxe allows it only in abstract constructors
		and inline abstract methods. An inline method (such as the standard
		`Int32` increment operators) keeps the older bring-up lowering, which does
		not write the caller's value back; Bead haxe_ocaml-rs48f tracks that gap.
		Any other constructor, inline or not, is owned here so that it is
		rejected rather than dropped.
	**/
	static function ownsThisAssignment():Bool {
		if (currentAbstractConstructor != null || currentTypedFunction == null)
			return true;
		final declaration = currentTypedFunction.requireSemanticDeclaration();
		return !declaration.getIsInline() || (declaration.getSignature().getName() == "new" && !declaration.getIsStatic());
	}

	/**
		Render `this = value` inside an abstract constructor as a store into its
		`this` slot (see `backend.ocaml.Stage3OcamlAbstractConstructors`). A
		compound assignment `this op= value` stores `this op value`. In a
		non-inline function the assignment is rejected, as upstream Haxe rejects it.
	**/
	static function abstractThisAssignment(op:String, value:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):String {
		final where = (currentOcamlModuleName == null ? "" : currentOcamlModuleName + ".") + (currentFunctionName == null ? "" : currentFunctionName);
		if (currentAbstractConstructor == null)
			throw "stage3 emitter: " + where + " assigns this outside an abstract constructor; Stage3 supports `this = value` only in abstract constructors";
		// `this op= value` stores `this op value`, rendered by the ordinary binary operator path.
		final baseOperator = op == "=" ? null : HxBinaryOperatorTools.baseOperator(op);
		if (op != "=" && baseOperator == null)
			throw "stage3 emitter: " + where + " uses unsupported `this " + op + " value` in an abstract constructor";
		final expected = currentAbstractConstructor.getUnderlyingType();
		final floating = stage3IsFloatParamHint(expected.getDisplay());
		if (baseOperator != null && floating) {
			// `this` reads as Dynamic in this emitter, so the generic operator path cannot
			// select Float arithmetic; apply the Float operator to the slot directly.
			final floatOperator = switch baseOperator {
				case "+": "( +. )";
				case "-": "( -. )";
				case "*": "( *. )";
				case "/": "( /. )";
				case "%": "Float.rem";
				case _: throw "stage3 emitter: " + where + " uses `this " + op + " value` on a Float abstract";
			};
			final operand = exprToOcamlAsFloatValueStage3(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
				callSigByCallee);
			return currentAbstractConstructor.assign(floatOperator + " (" + currentAbstractConstructor.read() + " : float) (" + operand + ")");
		}
		if (baseOperator != null)
			value = EBinop(baseOperator, EThis, value);
		final rendered = floating ? exprToOcamlAsFloatValueStage3(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath,
			moduleNameByPkgAndClass,
			callSigByCallee) : exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
		return currentAbstractConstructor.assign(rendered);
	}

	/**
		Reject an abstract construction that no generated constructor renders.
		An abstract value is its backing value; the legacy class allocator and the
		bring-up placeholder would both invent a value that the program never built.
		Multi-type abstracts such as `Map` select their own construction.
	**/
	static function requireNoUnownedAbstractConstruction(construction:TypedBackendConstructorOccurrence):Void {
		if (construction.getIsSuperCall() || (currentClassStorage != null && currentClassStorage.abstracts.ownsConstruction(construction)))
			return;
		final application = construction.findApplication();
		if (application != null && application.getUnderlyingType() != null && application.getMultiTypeConstruction() == null)
			throw "stage3 emitter: new "
				+ construction.getConstructedType().getDisplay()
				+ "() constructs an abstract whose constructor this request does not emit, so it has no native value";
	}

	/**
		Convert one rendered call operand to the carrier of the parameter it was aligned to.

		Typing records each call operand with its own type and its parameter type
		(`TypedBackendCallArgument`). A `Null<Int>` or `Null<Float>`
		value lives in a nullable carrier (`Obj.t`), while a concrete `Int` parameter
		takes a native `int`. Ordinary calls already convert at that boundary in
		`renderCallArgForSignature`; native call adapters (standard static calls,
		Array calls) use this same conversion for their operands. A null value passed
		to a concrete parameter throws the Haxe "Null Access" error from
		`HxRuntime.nullable_int_unwrap` and its siblings. An operand without typing
		facts, or one whose parameter is open (a type parameter or Dynamic), is
		returned unchanged.
	**/
	static function exactCallArgumentValue(value:HxExpr, rendered:String):String {
		final argument = currentTypedInitializer != null ? currentTypedInitializer.findCallArgument(value) : currentTypedFunction != null ? currentTypedFunction.findCallArgument(value) : null;
		if (!backend.ocaml.Stage3OcamlNullablePrimitive.isCarrierBoundary(argument))
			return rendered;
		final converted = backend.ocaml.Stage3OcamlNullablePrimitive.callArgument(argument, rendered);
		return converted == null ? rendered : converted;
	}

	/** A `Map<K, V>` literal in a portable executable body, with its typed arrow entries. */
	static function stage3MapLiteral(expr:HxExpr):Null<TypedBackendAggregateOccurrence> {
		if (!expr.match(EArrayDecl(_)) || isMetalProfileActive() || (currentTypedFunction == null && currentTypedInitializer == null))
			return null;
		// Same selection order as instance calls: an active field initializer wins.
		final aggregate = currentTypedInitializer != null ? currentTypedInitializer.requireAggregate(expr) : currentTypedFunction.requireAggregate(expr);
		final identity = aggregate.getType().getNominalIdentity();
		return identity != null && identity.getCanonicalName() == "haxe.ds.Map" ? aggregate : null;
	}

	/** Standard extern map classes allocate the shared runtime table selected by their typed construction. */
	static function stage3MapConstruction(expr:HxExpr, argumentCount:Int):Null<String> {
		final occurrence = exactConstructor(expr);
		return occurrence == null
			|| occurrence.getIsSuperCall() ? null : backend.ocaml.Stage3OcamlMapCalls.renderConstruction(occurrence.getConstructedType(), argumentCount);
	}

	/** A typed `new EReg(...)`, including a regex literal, which the runtime `EReg.ml` constructs. */
	static function stage3ERegConstruction(expr:HxExpr):Null<TypedBackendConstructorOccurrence> {
		final occurrence = exactConstructor(expr);
		return occurrence == null
			|| occurrence.getIsSuperCall()
			|| !backend.ocaml.Stage3OcamlERegCalls.ownsConstruction(occurrence.getConstructedType()) ? null : occurrence;
	}

	static function isStage3StdArrayCtorTypePath(typePath:String):Bool {
		final raw = typePath == null ? "" : StringTools.trim(typePath);
		final genericStart = raw.indexOf("<");
		final base = genericStart < 0 ? raw : StringTools.trim(raw.substr(0, genericStart));
		return base == "Array" || base == "StdTypes.Array";
	}

	static function stage3StmtTyLookup(name:String):String {
		if (name == null || name.length == 0)
			return "";
		for (entry in currentStmtTyEntries)
			if (entry.name == name && entry.ty != null && entry.ty.length > 0)
				return entry.ty;
		return "";
	}

	static function stage3LocalHintLookup(name:String):Null<TyType> {
		return currentFunctionLocalTypeHints == null ? null : currentFunctionLocalTypeHints.get(name);
	}

	static function stage3TyLookup(name:String, ?tyByIdent:Map<String, TyType>):Null<TyType> {
		return tyByIdent == null ? null : tyByIdent.get(name);
	}

	/**
		Why:
		Stage3 full-emit currently spends most of its time lowering this emitter's
		large `exprToOcaml` body. Numeric and string fast paths need the same local
		type hints as `exprToOcaml`, but they do not need to live as nested closures.

		What:
		Returns the best known Haxe type text for an identifier using the same map,
		statement-entry, and current-function local-hint order used by the old local
		helper.

		How:
		Keep the lookup behavior centralized so extracted Stage3 helpers can stay
		source-level and avoid generated-OCaml patching.
	**/
	static function stage3TyForIdent(name:String, ?tyByIdent:Map<String, TyType>):String {
		final exact = exactFunctionLocalType(name);
		if (exact != null)
			return exact.toString();
		final t = stage3TyLookup(name, tyByIdent);
		final ts = t == null ? "" : t.toString();
		final shouldUseLocalHint = t == null || ts.length == 0 || ts == "Dynamic" || ts == "Unknown" || ts == "Array";
		if (shouldUseLocalHint) {
			final stmtTy = stage3StmtTyLookup(name);
			if (stmtTy.length > 0 && stmtTy != "Dynamic" && stmtTy != "Unknown" && stmtTy != "Array")
				return stmtTy;
			if (currentFunctionLocalTypeHints != null) {
				final hinted = stage3LocalHintLookup(name);
				if (hinted != null) {
					final hintedS = hinted.toString();
					if (hintedS.length > 0 && hintedS != "Dynamic" && hintedS != "Unknown" && hintedS != "Array")
						return hintedS;
				}
				final lowered = ocamlValueIdent(name);
				if (lowered != name) {
					final loweredHint = stage3LocalHintLookup(lowered);
					if (loweredHint != null) {
						final loweredHintS = loweredHint.toString();
						if (loweredHintS.length > 0 && loweredHintS != "Dynamic" && loweredHintS != "Unknown" && loweredHintS != "Array")
							return loweredHintS;
					}
				}
			}
		}
		return ts;
	}

	static function stage3IsInt64TypeName(t:String):Bool {
		if (t == null)
			return false;
		final trimmed = StringTools.trim(t);
		if (trimmed.length == 0)
			return false;
		return trimmed == "haxe.Int64"
			|| trimmed == "Int64"
			|| StringTools.endsWith(trimmed, ".Int64")
			|| StringTools.endsWith(trimmed, "_Int64")
			|| trimmed.indexOf("Int64") >= 0;
	}

	static function stage3IsInt64Expr(expr:HxExpr, ?tyByIdent:Map<String, TyType>):Bool {
		return switch (expr) {
			case EDiscardThen(_, continuation): stage3IsInt64Expr(continuation, tyByIdent);
			case EIdent(name):
				stage3IsInt64TypeName(stage3TyForIdent(name, tyByIdent));
			case EUnop(op, fixity, inner) if ((op == HxUnaryOperator.Negate || op == HxUnaryOperator.BitwiseNot)
				&& fixity == HxUnaryFixity.Prefix):
				stage3IsInt64Expr(inner, tyByIdent);
			case ECall(EField(EIdent(owner), field), _args): (owner == "Int64" || owner == "haxe.Int64") && (field == "make" || field == "ofInt"
					|| field == "parseString" || field == "add" || field == "sub" || field == "mul" || field == "neg" || field == "div" || field == "mod"
					|| field == "divMod");
			case EField(inner, field): stage3IsInt64Expr(inner, tyByIdent) && (field == "high" || field == "low" || field == "quotient" || field == "modulus");
			case EBinop(op, a, b)
				if (op == "+" || op == "-" || op == "*" || op == "/" || op == "%" || op == "&" || op == "|" || op == "^" || op == "<<" || op == ">>"
					|| op == ">>>"): stage3IsInt64Expr(a, tyByIdent) || stage3IsInt64Expr(b, tyByIdent);
			case ETernary(_cond, thenExpr, elseExpr): stage3IsInt64Expr(thenExpr, tyByIdent) && stage3IsInt64Expr(elseExpr, tyByIdent);
			case ECast(inner, _) | ECheckType(inner, _):
				stage3IsInt64Expr(inner, tyByIdent);
			case EParenthesized(inner, _) | EUntyped(inner):
				stage3IsInt64Expr(inner, tyByIdent);
			case _:
				false;
		}
	}

	static function stage3IsInfNanFieldExpr(expr:HxExpr):Bool {
		return switch (expr) {
			case EField(_, field): field == "iNF" || field == "INF" || field == "inf" || field == "nAN" || field == "NAN" || field == "NaN";
			case ECast(inner, _) | ECheckType(inner, _):
				stage3IsInfNanFieldExpr(inner);
			case EParenthesized(inner, _) | EUntyped(inner):
				stage3IsInfNanFieldExpr(inner);
			case _:
				false;
		}
	}

	static function stage3IsPositiveInfinityFieldExpr(expr:HxExpr):Bool {
		return switch (expr) {
			case EField(_, field): field == "iNF" || field == "INF" || field == "inf";
			case ECast(inner, _) | ECheckType(inner, _):
				stage3IsPositiveInfinityFieldExpr(inner);
			case EParenthesized(inner, _) | EUntyped(inner):
				stage3IsPositiveInfinityFieldExpr(inner);
			case _:
				false;
		}
	}

	/** Select structural storage facts from the currently executing typed owner. */
	static function objectAccess(expr:HxExpr):Null<TypedBackendObjectAccess> {
		return
			currentTypedFunction != null ? currentTypedFunction.findObjectAccess(expr) : currentTypedInitializer == null ? null : currentTypedInitializer.findObjectAccess(expr);
	}

	/** Indexed storage facts must belong to the currently executing typed body. */
	static function arrayAccess(expr:HxExpr):Null<TypedBackendArrayAccess> {
		return
			currentTypedInitializer != null ? currentTypedInitializer.findArrayAccess(expr) : currentTypedFunction == null ? null : currentTypedFunction.findArrayAccess(expr);
	}

	/** Lowered range temporaries retain their source types in the active body's local catalog. */
	static function rangeBoundCarrier(expression:HxExpr, value:String):String {
		final locals = currentTypedFunction != null ? currentTypedFunction.getLocalCatalog() : currentTypedInitializer == null ? null : currentTypedInitializer.getLocalCatalog();
		return backend.ocaml.Stage3OcamlRangeBound.adapt(expression, value, locals, currentFunctionLocalOcamlNames);
	}

	/** Conversion facts belong to the active initializer or function, never another body. */
	/** The typed type of one call argument; `purpose` names the caller in the error when the fact is missing. */
	static function callArgumentType(expression:HxExpr, purpose:String = "OCaml string conversion"):TyType {
		final type = currentTypedInitializer != null ? currentTypedInitializer.findCallArgumentType(expression) : currentTypedFunction != null ? currentTypedFunction.findCallArgumentType(expression) : null;
		if (type == null)
			throw purpose + " is missing its typed call argument";
		return type;
	}

	static function objectAccessType(expr:HxExpr):Null<TyType> {
		final access = objectAccess(expr);
		return access == null ? null : access.resultType;
	}

	/**
		The type the typer recorded for this exact expression, or null when the
		active typed body has no fact for it.

		Member reads such as `.length` choose their native lowering from the
		receiver's type. The receiver can be a local, a structural or nominal
		field read (`box.text`, `Main.title`), an index (`parts[1]`), a call
		result (`maybe(true)`, `s.substr(1)`), a type check or cast
		(`(value : String)`), or an arithmetic or ordering expression
		(`side * side`); each has its own typed fact. This
		helper reads only those facts. It never guesses a type from a name.
	**/
	static function stage3ExactExprType(expr:HxExpr):Null<TyType> {
		switch expr {
			case EParenthesized(inner, _):
				return stage3ExactExprType(inner);
			case EDiscardThen(_, continuation):
				return stage3ExactExprType(continuation);
			case _:
		}
		final structural = objectAccessType(expr);
		if (structural != null)
			return structural;
		// A typed call, including one encoded as an exact static or instance
		// call, is recorded as a callable occurrence with its full result type.
		// The call encodings also carry that result as hint text, but parsing
		// the text cannot rebuild a nominal type: `Array<Int>` becomes an
		// unresolved path, so only the occurrence can classify an Array result.
		if (expr.match(ECall(_, _))) {
			final call = currentTypedInitializer != null ? currentTypedInitializer.findCallableExpression(expr) : currentTypedFunction == null ? null : currentTypedFunction.findCallableExpression(expr);
			if (call != null && call.getTag() == Call)
				return call.getType();
		}
		return switch expr {
			case EIdent(name):
				final local = exactFunctionLocalType(name);
				local != null ? local : stage3FieldOccurrenceType(expr);
			case EField(_, _):
				stage3FieldOccurrenceType(expr);
			case EArrayAccess(_, _):
				final indexed = arrayAccess(expr);
				indexed == null ? null : indexed.resultType;
			// Every `this` in one function has the same type; inside an abstract's
			// method it is the underlying type (Int for `abstract Score(Int)`).
			case EThis: currentTypedInitializer == null && currentTypedFunction != null ? currentTypedFunction.getThisType() : null;
			// `(local = value)` yields the value stored in the local, so it has the local's type.
			case EBinop("=", EIdent(name), _): exactFunctionLocalType(name);
			// Arithmetic and ordering keep their checked result (TypedBackendArithmeticOccurrence),
			// so a nested `side * side` or `count() * a[2]` is classified like a leaf operand.
			case EBinop(_, _, _):
				final arithmetic = stage3Arithmetic(expr);
				arithmetic == null ? null : arithmetic.resultType;
			case ECast(_, _) | ECheckType(_, _):
				final conversion = currentTypedInitializer != null ? currentTypedInitializer.findCast(expr) : currentTypedFunction == null ? null : currentTypedFunction.findCast(expr);
				conversion == null ? null : conversion.getTargetType();
			case _:
				null;
		};
	}

	/**
		Whether the Int value `expr` enters the Float `destination` and must be
		promoted (see Stage3OcamlNumericWidening). The exact typed result of the
		operand decides when it is retained: array reads, field reads, locals, and
		calls. Negation follows its operand. Other shapes, such as literals and
		Int arithmetic, use the Int expression test.
	**/
	static function stage3PromotesToFloat(expr:HxExpr, destination:Null<TyType>, ?tyByIdent:Map<String, TyType>, ?callSigByCallee:Map<String, EmitterCallSig>,
			?staticImportByIdent:Map<String, String>):Bool {
		if (!backend.ocaml.Stage3OcamlNumericWidening.isFloatDestination(destination))
			return false;
		final exact = stage3ExactExprType(expr);
		if (exact != null)
			return backend.ocaml.Stage3OcamlNumericWidening.needsPromotion(exact, destination);
		return switch expr {
			case EUnop(op, fixity, inner) if (op == HxUnaryOperator.Negate && fixity == HxUnaryFixity.Prefix):
				stage3PromotesToFloat(inner, destination, tyByIdent, callSigByCallee, staticImportByIdent);
			case _: stage3IsIntExpr(expr, tyByIdent) && !stage3IsFloatExpr(expr, tyByIdent, callSigByCallee, staticImportByIdent);
		};
	}

	/** A field typed Float (also `Cell<Float>.value:T`) stores an Int operand promoted. */
	static function stage3FieldStoredValue(target:HxExpr, value:HxExpr, rendered:String, ?tyByIdent:Map<String, TyType>,
			?callSigByCallee:Map<String, EmitterCallSig>, ?staticImportByIdent:Map<String, String>):String {
		return stage3PromotesToFloat(value, stage3FieldOccurrenceType(target), tyByIdent, callSigByCallee,
			staticImportByIdent) ? backend.ocaml.Stage3OcamlNumericWidening.promote(rendered) : rendered;
	}

	/** The checked operand and result types of an arithmetic or ordering expression in the active body. */
	static function stage3Arithmetic(expr:HxExpr):Null<TypedBackendArithmeticOccurrence> {
		return
			currentTypedInitializer != null ? currentTypedInitializer.findArithmetic(expr) : currentTypedFunction == null ? null : currentTypedFunction.findArithmetic(expr);
	}

	/** The typed result of a nominal field read owned by the active typed body. */
	static function stage3FieldOccurrenceType(expr:HxExpr):Null<TyType> {
		final field = currentTypedInitializer != null ? currentTypedInitializer.findField(expr) : currentTypedFunction == null ? null : currentTypedFunction.findField(expr);
		return field == null ? null : field.getType();
	}

	/** The exact typed field occurrence of `e` in the active body, or null. */
	static function stage3FieldOccurrence(e:HxExpr):Null<TypedBackendFieldOccurrence>
		return currentTypedInitializer != null ? currentTypedInitializer.findField(e) : currentTypedFunction == null ? null : currentTypedFunction.findField(e);

	/** Split a typed static field write; `Stage3OcamlStaticStorage` owns its storage and value. */
	static function stage3StaticFieldWriteParts(e:HxExpr):Null<backend.ocaml.Stage3OcamlStaticStorage.Stage3OcamlStaticWrite>
		return currentClassStorage == null ? null : currentClassStorage.statics.split(e, stage3FieldOccurrence);

	/** A read of a stored static field, which renderers that spell bare names must send through `exprToOcaml`. */
	static function stage3StoredStaticRead(e:HxExpr):Null<TypedBackendFieldOccurrence>
		return currentClassStorage == null ? null : currentClassStorage.statics.storedRead(e, stage3FieldOccurrence);

	/** Render a typed static field write, or return null for any other expression. */
	static function stage3StaticFieldWrite(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>, ?staticImportByIdent:Map<String, String>,
			?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>, ?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		final update = stage3StaticFieldWriteParts(e);
		if (update == null)
			return null;
		final value = update.value;
		final right = value == null ? null : stage3StaticOperand(update.operand, value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath,
			moduleNameByPkgAndClass, callSigByCallee);
		return currentClassStorage.statics.write(update, right, value == null ? null : stage3NullableNumericOperand(value), currentOcamlModuleName,
			currentFunctionLocalOcamlNames);
	}

	/** Render the right operand of a static write in the representation its storage asks for. */
	static function stage3StaticOperand(operand:backend.ocaml.Stage3OcamlStaticStorage.Stage3OcamlStaticOperand, value:HxExpr, ?arityByIdent:Map<String, Int>,
			?tyByIdent:Map<String, TyType>, ?staticImportByIdent:Map<String, String>, ?currentPackagePath:String,
			?moduleNameByPkgAndClass:Map<String, String>, ?callSigByCallee:Map<String, EmitterCallSig>):String {
		// A Float destination promotes an Int selected by the typer's fact for this operand,
		// or by its shape when it has none; other values render as floats.
		final exactKey = stage3ExactPrimitiveKey(value);
		final promoted = operand == FloatValue && (exactKey == null ? stage3IsIntExpr(value, tyByIdent) : exactKey == "primitive:Int");
		if (operand == FloatValue && !promoted)
			return exprToOcamlAsFloatValueStage3(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
				callSigByCallee);
		final rendered = exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
		return switch operand {
			// `text += [1]` appends the value's Haxe string form, as `Std.string` would.
			case StringAppend
				if (exactKey != null
					&& exactKey != "primitive:String"
					&& !stage3ExactExprType(value).isUnknown()
					&& !stage3ExactExprType(value).isUnresolved()):
				backend.ocaml.Stage3OcamlStringConversion.convert(stage3ExactExprType(value), rendered, currentFunctionLocalOcamlNames);
			case StringAppend:
				localCompoundStringOperand(value, rendered, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee);
			case FloatValue: "(float_of_int (" + rendered + "))";
			case Plain: rendered;
		};
	}

	/** Allocation and parent calls retain their original typed occurrence through emission. */
	static function exactConstructor(expr:HxExpr):Null<TypedBackendConstructorOccurrence> {
		if (!expr.match(ENew(_, _)) && !expr.match(ECall(ESuper, _)))
			return null;
		return
			currentTypedInitializer != null ? currentTypedInitializer.requireConstructor(expr) : currentTypedFunction == null ? null : currentTypedFunction.requireConstructor(expr);
	}

	/** Select concrete bitwise operations from the exact typed executable projection. */
	static function intBitwise(expr:HxExpr):Null<TypedBackendBitwiseOccurrence> {
		if (!expr.match(EBinop(_, _, _)))
			return null;
		final facts = currentTypedInitializer != null ? currentTypedInitializer.findBitwise(expr) : currentTypedFunction == null ? null : currentTypedFunction.findBitwise(expr);
		return facts != null && facts.isConcreteInt() ? facts : null;
	}

	/**
		The exact local type of a local compound assignment value such as
		`(x += 1)`, or null when `expr` is not one. The value form emitted by
		`backend.ocaml.Stage3OcamlLocalCompoundValue` has the local's
		representation (a nullable local produces its carrier), so operators
		consuming the value must classify it by this type rather than guess.
	**/
	static function localCompoundValueType(expr:HxExpr):Null<TyType> {
		return switch expr {
			case EParenthesized(inner, _): localCompoundValueType(inner);
			case EBinop(op, target = EIdent(name), _) if (isLocalCompoundValue(op, target)): exactFunctionLocalType(name);
			case _: stage3StaticUpdateValueType(expr);
		};
	}

	/**
		The type of the value a static field compound assignment or `++`/`--` produces,
		or null for any other expression. A compound update produces the stored value
		(a nullable static's carrier); an increment produces the plain number.
	**/
	static function stage3StaticUpdateValueType(expr:HxExpr):Null<TyType> {
		final update = expr.match(EBinop(_, _, _) | EUnop(_, _, _)) ? stage3StaticFieldWriteParts(expr) : null;
		if (update == null || update.op == "=")
			return null;
		final type = update.target.getType();
		return update.value == null ? TyAliasExpansion.revealNonNullable(type) : type;
	}

	/**
		Render the right operand of `text += value` as the String it appends.

		A scalar operand is evaluated as a value first and converted afterwards, so
		`text += 1 + 2` appends "3" like Haxe, instead of letting the concatenation
		renderer turn the inner `+` into another append ("12"). `rendered` is the
		operand already emitted as a value. String and other operands keep the
		concatenation renderer.
	**/
	/** The backing type of a generated abstract in this request, for Bool text selection. */
	/** The typed facts of this exact `trace(...)` call, or null outside a typed body. */
	static function stage3TraceFact(call:HxExpr):Null<TypedBackendTraceOccurrence>
		return currentTypedInitializer != null ? currentTypedInitializer.findTrace(call) : currentTypedFunction == null ? null : currentTypedFunction.findTrace(call);

	static function stage3AbstractUnderlying(identity:String):Null<TyType>
		return currentClassStorage == null ? null : currentClassStorage.abstracts.underlyingOf(identity);

	static function localCompoundStringOperand(value:HxExpr, rendered:String, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):String {
		final recorded = currentTypedInitializer != null ? currentTypedInitializer.findStringConcatOperandType(value) : currentTypedFunction == null ? null : currentTypedFunction.findStringConcatOperandType(value);
		final boolText = backend.ocaml.Stage3OcamlStringConversion.boolTextType(recorded, stage3AbstractUnderlying);
		if (boolText != null)
			return backend.ocaml.Stage3OcamlStringConversion.convert(boolText, rendered, currentFunctionLocalOcamlNames);
		if (backend.ocaml.Stage3OcamlStringConversion.isStringText(recorded))
			return backend.ocaml.Stage3OcamlStringConversion.stringText(value, rendered);
		final scalar = if (stage3IsIntExpr(value, tyByIdent)) {
			"Int";
		} else if (stage3IsFloatExpr(value, tyByIdent, callSigByCallee, staticImportByIdent)) {
			"Float";
		} else if (stage3IsBoolExpr(value, tyByIdent, callSigByCallee)) {
			"Bool";
		} else {
			null;
		};
		if (scalar != null)
			return backend.ocaml.Stage3OcamlStringConversion.convert(TyType.fromHintText(scalar), rendered, currentFunctionLocalOcamlNames);
		return exprToOcamlForConcatStage3(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
	}

	/** Whether `expr` is a local compound assignment value whose local has the semantic key `key`. */
	static function isLocalCompoundValueOf(expr:HxExpr, key:String):Bool {
		final type = localCompoundValueType(expr);
		return type != null && TyAliasExpansion.reveal(type).getSemanticKey() == key;
	}

	static function stage3IsIntExpr(expr:HxExpr, ?tyByIdent:Map<String, TyType>):Bool {
		// Callback aliases, applied generic calls, and selected methods retain
		// their result on the exact projected call. A spelling-based signature
		// lookup cannot recover that result safely, especially for nested sums.
		switch expr {
			case ECall(_, _):
				final call = currentTypedInitializer != null ? currentTypedInitializer.findCallableExpression(expr) : currentTypedFunction == null ? null : currentTypedFunction.findCallableExpression(expr);
				if (call != null && call.getTag() == Call)
					return call.getType().getSemanticKey() == "primitive:Int";
			case _:
		}
		if (localCompoundValueType(expr) != null)
			return isLocalCompoundValueOf(expr, "primitive:Int");
		final exact = objectAccessType(expr);
		if (exact != null)
			return exact.getSemanticKey() == "primitive:Int";
		if (intBitwise(expr) != null)
			return true;
		// A recorded Int operand, such as the instance field `side` in `side * side / 2`.
		if (stage3ExactPrimitiveKey(expr) == "primitive:Int")
			return true;
		return switch (expr) {
			case EParenthesized(inner, _): stage3IsIntExpr(inner, tyByIdent);
			case EDiscardThen(_, continuation): stage3IsIntExpr(continuation, tyByIdent);
			case EInt(_):
				true;
			case EIdent(name): final t = stage3TyForIdent(name,
					tyByIdent); t == "Int" || (isMutableLocalRefIdent(name) && (t == "" || t == "Dynamic" || t == "Unknown"));
			case EField(_inner, "length"):
				true;
			case EField(inner, "high" | "low"):
				stage3IsInt64Expr(inner, tyByIdent);
			// Arithmetic unwraps a nullable Int operand, so its result is a concrete Int.
			// Haxe `/` always produces a Float, even for two Int operands.
			case EBinop(op, a, b) if (op == "+" || op == "-" || op == "*" || op == "%"): (stage3IsIntExpr(a, tyByIdent)
					|| stage3NullableNumericOperand(a) == "primitive:Int") && (stage3IsIntExpr(b, tyByIdent)
					|| stage3NullableNumericOperand(b) == "primitive:Int");
			case ETernary(_cond, thenExpr, elseExpr): stage3IsIntExpr(thenExpr, tyByIdent) && stage3IsIntExpr(elseExpr, tyByIdent);
			case _:
				false;
		}
	}

	/**
		Reports whether Stage3 can rely on an expression producing a Float.

		Selected calls and fields retain their typed results through the backend
		adapter. Use those facts before the ordinary call-signature lookup, and
		preserve them through parentheses, so mixed arithmetic selects Float
		operators even when the other operand is an Int.
	**/
	static function stage3IsFloatExpr(expr:HxExpr, ?tyByIdent:Map<String, TyType>, ?callSigByCallee:Map<String, EmitterCallSig>,
			?staticImportByIdent:Map<String, String>):Bool {
		final exact = objectAccessType(expr);
		if (exact != null)
			return exact.getSemanticKey() == "primitive:Float";
		// A recorded Float operand (`a[2]`, `cell.value:T`, a call) keeps nested
		// sums such as `count() * a[2] + i` on Float operators.
		if (stage3ExactPrimitiveKey(expr) == "primitive:Float")
			return true;
		final staticCall = TypedExactStaticCallSource.decode(expr);
		if (staticCall != null)
			return staticCall.resultType == "Float";
		final instanceCall = TypedExactCallSource.decodeInstance(expr);
		if (instanceCall != null)
			return instanceCall.resultType == "Float";
		if (localCompoundValueType(expr) != null)
			return isLocalCompoundValueOf(expr, "primitive:Float");
		return switch (expr) {
			case EParenthesized(inner, _): stage3IsFloatExpr(inner, tyByIdent, callSigByCallee, staticImportByIdent);
			case EDiscardThen(_, continuation): stage3IsFloatExpr(continuation, tyByIdent, callSigByCallee, staticImportByIdent);
			case EFloat(_):
				true;
			case _ if (stage3IsInfNanFieldExpr(expr)):
				true;
			case EIdent(name):
				stage3TyForIdent(name, tyByIdent) == "Float";
			case ECall(EIdent(name), _): var signature = callSigForStage3(name,
					callSigByCallee); if (signature == null) signature = callSigForStage3(ocamlValueIdent(name),
					callSigByCallee); signature != null && StringTools.trim(signature.resultTypeHint) == "Float";
			case ECall(EField(owner, name), _): var signature = qualifiedCallSigForStage3(owner, name, callSigByCallee,
					staticImportByIdent); if (signature == null) signature = callSigForStage3(name,
					callSigByCallee); if (signature == null) signature = callSigForStage3(ocamlValueIdent(name),
					callSigByCallee); signature != null && StringTools.trim(signature.resultTypeHint) == "Float";
			case EBinop("/", a, b): !(stage3IsInt64Expr(a,
					tyByIdent) || stage3IsInt64Expr(b,
						tyByIdent)) && (stage3IsFloatExpr(a, tyByIdent, callSigByCallee, staticImportByIdent)
					|| stage3IsFloatExpr(b, tyByIdent, callSigByCallee, staticImportByIdent)
					|| (stage3IsIntExpr(a, tyByIdent) && stage3IsIntExpr(b, tyByIdent)));
			// Arithmetic unwraps a nullable Float operand, so its result is a concrete Float.
			case EBinop(op, a, b) if (op == "+" || op == "-" || op == "*"):
				stage3IsFloatExpr(a, tyByIdent, callSigByCallee, staticImportByIdent)
				|| stage3IsFloatExpr(b, tyByIdent, callSigByCallee, staticImportByIdent)
				|| stage3NullableNumericOperand(a) == "primitive:Float"
				|| stage3NullableNumericOperand(b) == "primitive:Float";
			case ETernary(_cond, thenExpr, elseExpr): stage3IsFloatExpr(thenExpr, tyByIdent, callSigByCallee,
					staticImportByIdent) && stage3IsFloatExpr(elseExpr, tyByIdent, callSigByCallee, staticImportByIdent);
			case _:
				false;
		}
	}

	static function stage3IsStringExpr(expr:HxExpr, ?tyByIdent:Map<String, TyType>):Bool {
		final exact = objectAccessType(expr);
		if (exact != null)
			return exact.getSemanticKey() == "primitive:String";
		if (localCompoundValueType(expr) != null)
			return isLocalCompoundValueOf(expr, "primitive:String");
		// A selected call carries its typed result. Without this, a field read
		// on the result, such as `File.getContent(path).length`, would fall
		// back to a dynamic field lookup that returns null for a string.
		final staticCall = TypedExactStaticCallSource.decode(expr);
		if (staticCall != null)
			return staticCall.resultType == "String";
		final instanceCall = TypedExactCallSource.decodeInstance(expr);
		if (instanceCall != null)
			return instanceCall.resultType == "String";
		return switch (expr) {
			case EDiscardThen(_, continuation): stage3IsStringExpr(continuation, tyByIdent);
			case EString(_):
				true;
			case ECall(EField(EIdent("Std"), "string"), _):
				true;
			case ECall(EField(_obj, "toString"), []):
				true;
			case ECall(EField(EIdent("StringTools"), "hex"), _):
				true;
			case EIdent(name):
				stage3TyForIdent(name, tyByIdent) == "String";
			case ECast(inner, _) | ECheckType(inner, _):
				stage3IsStringExpr(inner, tyByIdent);
			case EParenthesized(inner, _) | EUntyped(inner):
				stage3IsStringExpr(inner, tyByIdent);
			// The typed result decides: `n + 3 + "x"` adds the Ints before it concatenates.
			case EBinop("+", a, b):
				final typed = stage3ExactPrimitiveKey(expr);
				typed != null ? typed == "primitive:String" : (stage3IsStringExpr(a, tyByIdent) || stage3IsStringExpr(b, tyByIdent));
			case ETernary(_cond, thenExpr, elseExpr): stage3IsStringExpr(thenExpr, tyByIdent) && stage3IsStringExpr(elseExpr, tyByIdent);
			case _:
				false;
		}
	}

	/**
		Whether evaluating an operand has no effect and always gives the same value:
		a literal, a read of an immutable local, or a `+` of such operands. Such an operand
		may be evaluated out of source order without changing the result.
	**/
	static function stage3OperandIsStable(expr:HxExpr):Bool {
		return switch expr {
			case EString(_) | EInt(_) | EFloat(_) | EBool(_) | ENull: true;
			case EIdent(name): exactFunctionLocalType(name) != null && !isMutableLocalRefIdent(name);
			case EParenthesized(inner, _) | ECast(inner, _) | ECheckType(inner, _): stage3OperandIsStable(inner);
			case EBinop("+", a, b): stage3OperandIsStable(a) && stage3OperandIsStable(b);
			case _: false;
		};
	}

	static function stage3IsBoolExpr(expr:HxExpr, ?tyByIdent:Map<String, TyType>, ?callSigByCallee:Map<String, EmitterCallSig>):Bool {
		final exact = objectAccessType(expr);
		if (exact != null)
			return exact.getSemanticKey() == "primitive:Bool";
		// Declaration-owned calls carry their selected result through the source
		// adapter. Their reserved marker name is not a method-signature lookup key.
		final staticCall = TypedExactStaticCallSource.decode(expr);
		if (staticCall != null)
			return staticCall.resultType == "Bool";
		final instanceCall = TypedExactCallSource.decodeInstance(expr);
		if (instanceCall != null)
			return instanceCall.resultType == "Bool";
		if (stage3IsDynamicMemberCall(expr, tyByIdent, callSigByCallee))
			return false;
		return switch (expr) {
			case EParenthesized(inner, _): stage3IsBoolExpr(inner, tyByIdent, callSigByCallee);
			case EDiscardThen(_, continuation): stage3IsBoolExpr(continuation, tyByIdent, callSigByCallee);
			case EBool(_):
				true;
			case EIdent(name):
				stage3TyForIdent(name, tyByIdent) == "Bool";
			case ECall(EIdent(name), _): final signature = callSigForStage3(name,
					callSigByCallee); signature != null && StringTools.trim(signature.resultTypeHint) == "Bool";
			case ECall(EField(_, name), _): var signature = callSigForStage3(name,
					callSigByCallee); if (signature == null) signature = callSigForStage3(ocamlValueIdent(name),
					callSigByCallee); signature != null && StringTools.trim(signature.resultTypeHint) == "Bool";
			case EUnop(op, fixity, _) if (op == HxUnaryOperator.LogicalNot && fixity == HxUnaryFixity.Prefix):
				true;
			case EBinop(op, _, _): op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" || op == "&&" || op == "||";
			case ETernary(_cond, thenExpr, elseExpr): stage3IsBoolExpr(thenExpr, tyByIdent,
					callSigByCallee) && stage3IsBoolExpr(elseExpr, tyByIdent, callSigByCallee);
			case _:
				false;
		}
	}

	/** Whether this is a member call whose receiver's type is Dynamic. Same-named methods in scope never decide this. */
	static function stage3IsDynamicMemberCall(expr:HxExpr, ?tyByIdent:Map<String, TyType>, ?callSigByCallee:Map<String, EmitterCallSig>):Bool {
		return switch (expr) {
			case EParenthesized(inner, _): stage3IsDynamicMemberCall(inner, tyByIdent, callSigByCallee);
			case ECall(EField(receiver, _), _): !isTypePathExpr(receiver) && stage3HasDynamicReceiver(receiver, tyByIdent, callSigByCallee);
			case _: false;
		};
	}

	/**
		The Dynamic Bool box for a Dynamic member call's result. A class method
		boxes its Bool and a stored function returns a plain one, so the result is
		normalized once where it enters a Bool use. See HxDynamicMethods.bool_carrier.
	**/
	static function stage3DynamicCallBoolCarrier(rendered:String):String {
		return "HxDynamicMethods.bool_carrier (Obj.repr (" + rendered + "))";
	}

	/** A Dynamic member call's result for a destination typed `Bool`, or the value unchanged for other expressions. */
	static function stage3DynamicCallTypedBool(expr:HxExpr, rendered:String, ?tyByIdent:Map<String, TyType>,
			?callSigByCallee:Map<String, EmitterCallSig>):String {
		return stage3IsDynamicMemberCall(expr, tyByIdent, callSigByCallee) ? "HxDynamic.booleanValue ("
			+ stage3DynamicCallBoolCarrier(rendered)
			+ ")" : rendered;
	}

	/**
		The stored-function arguments of one Dynamic call, built from names already
		bound to Dynamic carriers. Without a signature each value passes as it is,
		with a Bool written at the call site unboxed, because stored functions read
		a plain OCaml bool. A same-named function's signature converts Float and
		Dynamic parameters and fills omitted arguments, as these calls always did.
	**/
	static function stage3StoredDynamicArguments(field:String, args:Array<HxExpr>, bound:Array<String>, exactBools:Array<Int>,
			callSigByCallee:Map<String, EmitterCallSig>,
			compatible:(sourceIndex:Int, paramIndex:Int, signature:EmitterCallSig) -> TyCallArgumentCompatibility):Array<String> {
		function plain(index:Int):String {
			return exactBools.indexOf(index) >= 0 ? "Obj.repr (HxRuntime.unbox_bool_or_obj " + bound[index] + ")" : bound[index];
		}
		final byLowered = callSigForStage3(ocamlValueIdent(field), callSigByCallee);
		final signature = byLowered != null ? byLowered : callSigForStage3(field, callSigByCallee);
		if (signature == null || signature.needsReceiver)
			return [for (index in 0...bound.length) plain(index)];
		return switch (TyCallArgumentPolicy.plan(signature, args.length, 0, (source, param) -> compatible(source, param, signature))) {
			case MissingRequired(_, _, _):
				[for (index in 0...bound.length) plain(index)];
			case Planned(plan):
				final sources = plan.getFixedSourceIndices();
				final rendered = new Array<String>();
				for (paramIndex in plan.getFirstRenderedParam()...signature.fixed) {
					final source = sources[paramIndex];
					final hint = signature.paramTypeHints == null ? "" : signature.paramTypeHints[paramIndex];
					rendered.push(if (source == null) {
						"HxRuntime.hx_null";
					} else if (stage3IsFloatParamHint(hint)) {
						"HxDynamicMethods.stored_float_argument " + bound[source];
					} else if (backend.ocaml.OcamlDynamicOperatorLowering.isDynamicTypeHint(hint)) {
						bound[source];
					} else {
						plain(source);
					});
				}
				if (signature.hasRest) {
					final rest = [for (index in plan.getRestSourceStart()...bound.length) plain(index)];
					rendered.push(rest.length == 0 ? "Obj.repr (HxBootArray.create ())" : "Obj.repr (HxBootArray.of_list [" + rest.join("; ") + "])");
				}
				rendered;
		};
	}

	/** Whether a member call on this expression must find the member when the program runs. */
	static function stage3HasDynamicReceiver(expr:HxExpr, ?tyByIdent:Map<String, TyType>, ?callSigByCallee:Map<String, EmitterCallSig>):Bool {
		if (stage3IsDynamicExpr(expr, tyByIdent, callSigByCallee))
			return true;
		final exact = stage3ExactExprType(expr);
		return exact != null && exact.isDynamic();
	}

	/** Reports whether an expression produces the reviewed `Obj.t` Dynamic carrier. */
	static function stage3IsDynamicExpr(expr:HxExpr, ?tyByIdent:Map<String, TyType>, ?callSigByCallee:Map<String, EmitterCallSig>):Bool {
		final exact = objectAccessType(expr);
		if (exact != null)
			return exact.isDynamic();
		// Selected calls retain their result type inside the shared projection.
		// Looking up the wrapper's name would lose the callee's Dynamic carrier.
		final staticCall = TypedExactStaticCallSource.decode(expr);
		if (staticCall != null)
			return backend.ocaml.OcamlDynamicOperatorLowering.isDynamicTypeHint(staticCall.resultType);
		final instanceCall = TypedExactCallSource.decodeInstance(expr);
		if (instanceCall != null)
			return backend.ocaml.OcamlDynamicOperatorLowering.isDynamicTypeHint(instanceCall.resultType);
		final compound = localCompoundValueType(expr);
		if (compound != null)
			return compound.isDynamic();
		return switch (expr) {
			case EDiscardThen(_, continuation): stage3IsDynamicExpr(continuation, tyByIdent, callSigByCallee);
			case EIdent(name):
				backend.ocaml.OcamlDynamicOperatorLowering.isDynamicTypeHint(stage3TyForIdent(name, tyByIdent));
			case ECall(EIdent(name), _): final signature = callSigForStage3(name,
					callSigByCallee); signature != null && backend.ocaml.OcamlDynamicOperatorLowering.isDynamicTypeHint(signature.resultTypeHint);
			// A method called through a Dynamic receiver returns a Dynamic value.
			case ECall(EField(_, _), _) if (stage3IsDynamicMemberCall(expr, tyByIdent, callSigByCallee)):
				true;
			case ECall(EField(_, name), _): var signature = callSigForStage3(name,
					callSigByCallee); if (signature == null) signature = callSigForStage3(ocamlValueIdent(name),
					callSigByCallee); signature != null && backend.ocaml.OcamlDynamicOperatorLowering.isDynamicTypeHint(signature.resultTypeHint);
			case ECast(_, typeHint) | ECheckType(_, typeHint):
				backend.ocaml.OcamlDynamicOperatorLowering.isDynamicTypeHint(typeHint);
			case EParenthesized(inner, _) | EUntyped(inner):
				stage3IsDynamicExpr(inner, tyByIdent, callSigByCallee);
			case _:
				false;
		};
	}

	/**
		Return the narrow expression type facts that may justify optional-argument
		skipping.

		An unresolved, Dynamic, or merely plausible type stays unknown. The planner
		can place such an argument in its current slot, but it cannot use that weak
		fact to move the argument across declaration positions.
	**/
	static function stage3CallArgumentType(expr:HxExpr, ?tyByIdent:Map<String, TyType>, ?callSigByCallee:Map<String, EmitterCallSig>,
			?staticImportByIdent:Map<String, String>):TyType {
		switch (expr) {
			case EDiscardThen(_, continuation):
				return stage3CallArgumentType(continuation, tyByIdent, callSigByCallee, staticImportByIdent);
			case _:
		}
		if (expr == null)
			return TyType.unknown();
		return switch (expr) {
			case ENull:
				TyType.fromHintText("Null");
			case EBool(_):
				TyType.fromHintText("Bool");
			case EString(_) | EEnumValue(_):
				TyType.fromHintText("String");
			case EInt(_):
				TyType.fromHintText("Int");
			case EFloat(_):
				TyType.fromHintText("Float");
			case EIdent(name):
				final hint = StringTools.trim(stage3TyForIdent(name, tyByIdent));
				(hint.length == 0 || hint == "Unknown" || hint == "Dynamic") ? TyType.unknown() : TyType.fromHintText(hint);
			case ECast(inner, typeHint) | ECheckType(inner, typeHint):
				final hint = StringTools.trim(typeHint == null ? "" : typeHint);
				hint.length == 0 ? stage3CallArgumentType(inner, tyByIdent, callSigByCallee, staticImportByIdent) : TyType.fromHintText(hint);
			case ENew(typePath, _):
				final hint = StringTools.trim(typePath == null ? "" : typePath);
				hint.length == 0 ? TyType.unknown() : TyType.fromHintText(hint);
			case EArrayDecl(_):
				TyType.fromHintText("Array");
			case ECall(EIdent(name), _):
				var signature = callSigForStage3(name, callSigByCallee);
				if (signature == null)
					signature = callSigForStage3(ocamlValueIdent(name), callSigByCallee);
				final hint = signature == null ? "" : StringTools.trim(signature.resultTypeHint);
					(hint.length == 0 || hint == "Unknown" || hint == "Dynamic") ? TyType.unknown() : TyType.fromHintText(hint);
			case ECall(EField(owner, name), _):
				var signature = qualifiedCallSigForStage3(owner, name, callSigByCallee, staticImportByIdent);
				if (signature == null)
					signature = callSigForStage3(name, callSigByCallee);
				if (signature == null)
					signature = callSigForStage3(ocamlValueIdent(name), callSigByCallee);
				final hint = signature == null ? "" : StringTools.trim(signature.resultTypeHint);
					(hint.length == 0 || hint == "Unknown" || hint == "Dynamic") ? TyType.unknown() : TyType.fromHintText(hint);
			case EUnop(op, fixity, _) if (op == HxUnaryOperator.LogicalNot && fixity == HxUnaryFixity.Prefix):
				TyType.fromHintText("Bool");
			case EBinop("==" | "!=" | "<" | "<=" | ">" | ">=" | "&&" | "||", _, _):
				TyType.fromHintText("Bool");
			case EBinop("+", left, right) if (stage3IsStringExpr(left, tyByIdent) || stage3IsStringExpr(right, tyByIdent)):
				TyType.fromHintText("String");
			case ETernary(_, thenExpr, elseExpr):
				final thenType = stage3CallArgumentType(thenExpr, tyByIdent, callSigByCallee, staticImportByIdent);
				final elseType = stage3CallArgumentType(elseExpr, tyByIdent, callSigByCallee, staticImportByIdent);
				(!thenType.isUnknown() && thenType.getSemanticKey() == elseType.getSemanticKey()) ? thenType : TyType.unknown();
			case _:
				TyType.unknown();
		};
	}

	/** Compare one source argument with a declared parameter without treating incomplete typing as proof. **/
	static function stage3CallArgumentCompatibility(expr:HxExpr, paramTypeHint:String, paramFillable:Bool, ?tyByIdent:Map<String, TyType>,
			?callSigByCallee:Map<String, EmitterCallSig>, ?staticImportByIdent:Map<String, String>):TyCallArgumentCompatibility {
		var expected = TyType.fromHintText(paramTypeHint);
		if (expected.isUnknown() || expected.isDynamic() || expected.isTypeParameter() || expected.hasOpenMethodParameter())
			return Unknown;
		final actual = stage3CallArgumentType(expr, tyByIdent, callSigByCallee, staticImportByIdent);
		if (actual.isUnknown() || actual.isDynamic() || actual.isTypeParameter() || actual.hasOpenMethodParameter())
			return Unknown;
		if (actual.getDisplay() == "Null")
			return (paramFillable || expected.isNullable()) ? Compatible : Incompatible;
		if (expected.isNullable())
			expected = expected.unwrapNull();
		if (expected.getDisplay() == "Float" && actual.getDisplay() == "Int")
			return Compatible;
		if (expected.getDisplay() == "Int" && actual.getDisplay() == "Float")
			return Incompatible;
		return expected.getSemanticKey() == actual.getSemanticKey() ? Compatible : Incompatible;
	}

	static function stage3CallDiagnosticName(callee:HxExpr, rendered:String):String {
		return switch (callee) {
			case EIdent(name) | EField(_, name):
				name;
			case _:
				final canonical = canonicalCallTargetForStage3(rendered, null);
				canonical.length == 0 ? "<call>" : canonical;
		};
	}

	static function stage3MissingCallArgumentDiagnostic(calleeName:String, signature:EmitterCallSig, paramIndex:Int, paramName:String):String {
		if (signature.needsReceiver && paramIndex == 0)
			return "stage3 emitter: call `" + calleeName + "` is missing required receiver";
		final sourcePosition = paramIndex - (signature.needsReceiver ? 1 : 0) + 1;
		return "stage3 emitter: call `" + calleeName + "` is missing required argument #" + sourcePosition + " (`" + paramName + "`)";
	}

	/** Selects how one typed expression crosses a declared Dynamic boundary. */
	static function stage3DynamicArgumentCarrier(expr:HxExpr, ?tyByIdent:Map<String, TyType>,
			?callSigByCallee:Map<String, EmitterCallSig>):backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier {
		if (stage3IsBoolExpr(expr, tyByIdent, callSigByCallee))
			return backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ExactBool;
		if (stage3IsDynamicExpr(expr, tyByIdent, callSigByCallee))
			return backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.DynamicValue;
		return backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ConcreteValue;
	}

	static function stage3IsUnknownNumericIdent(expr:HxExpr, ?tyByIdent:Map<String, TyType>):Bool {
		return switch (expr) {
			case EIdent(name): final t = stage3TyForIdent(name,
					tyByIdent); t == "" || t == "Dynamic" || t == "Unknown" || t == "Array" || isMutableLocalRefIdent(name);
			case _:
				false;
		}
	}

	/**
		The semantic key of the typer's recorded type for this exact operand, after
		expanding typedefs, or null without a fact. Arithmetic uses it next to the
		older shape-based checks, so an operand still selects Int or Float
		operators when its spelling reveals nothing: `this` inside
		`abstract Score(Int)`, or a call such as `Std.int(x)` that the Float
		promotion must widen.
	 */
	static function stage3ExactPrimitiveKey(expr:HxExpr):Null<String> {
		final type = stage3ExactExprType(expr);
		return type == null ? null : TyAliasExpansion.reveal(type).getSemanticKey();
	}

	/** The generated module and function being emitted, for emit-time error messages. */
	static function stage3EmitLocation():String {
		return (currentOcamlModuleName == null ? "<module>" : currentOcamlModuleName) + "." + (currentFunctionName == null ? "<init>" : currentFunctionName);
	}

	/**
		Return the inner primitive key ("primitive:Int" or "primitive:Float") when
		the typer recorded a nullable Int or Float type for this exact operand.

		The operand can be any expression with a typed fact: a local, a field
		read, an index, or a call result such as `s.charCodeAt(i)` or
		`map.get(key)`. Each of these produces the nullable carrier, so native
		arithmetic and ordered comparisons unwrap it through the checked carrier
		contract (a null raises a catchable error). Earlier only locals were
		recognized here, so `s.charCodeAt(0) + s.charCodeAt(1)` matched no
		numeric case and became the `(Obj.magic 0)` placeholder.
	 */
	static function stage3NullableNumericOperand(expr:HxExpr):Null<String> {
		return switch (expr) {
			case EParenthesized(inner, _): stage3NullableNumericOperand(inner);
			// A nullable local's compound value is the stored carrier; other
			// operators produce concrete values and have no recorded type here.
			case EBinop(_, _, _): backend.ocaml.Stage3OcamlNullablePrimitive.numericInner(localCompoundValueType(expr));
			case _:
				backend.ocaml.Stage3OcamlNullablePrimitive.numericInner(stage3ExactExprType(expr));
		}
	}

	static function stage3IsNullableIntExpr(expr:HxExpr):Bool {
		return switch (expr) {
			case EDiscardThen(_, continuation): stage3IsNullableIntExpr(continuation);
			case ENull:
				true;
			case ECall(EField(EIdent("Std"), "parseInt"), [_]):
				true;
			case ETernary(_cond, thenExpr, elseExpr): stage3IsNullableIntExpr(thenExpr) || stage3IsNullableIntExpr(elseExpr);
			case _:
				false;
		}
	}

	static function exprToOcamlNullableIntStage3(expr:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):String {
		return switch (expr) {
			case ENull:
				"HxRuntime.hx_null";
			case EInt(_):
				"Obj.repr (" + exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee) + ")";
			case _:
				exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
		}
	}

	static function emitUnknownLengthStage3(o:String):String {
		// Reuse the bound `Obj.t` for dynamic casts instead of re-emitting `o`.
		return "(let __hx_len_obj = Obj.repr ("
			+ o
			+ ") in "
			+ "if Obj.is_int __hx_len_obj then HxBootArray.length ((Obj.obj __hx_len_obj : _ HxBootArray.t)) "
			+ "else if Obj.tag __hx_len_obj = Obj.string_tag then HxString.length ((Obj.obj __hx_len_obj : string)) "
			+ "else HxBootArray.length ((Obj.obj __hx_len_obj : _ HxBootArray.t)))";
	}

	static function stage3IsSysIoProcessExpr(expr:HxExpr, ?tyByIdent:Map<String, TyType>):Bool {
		return switch (expr) {
			case EIdent(name): final t = stage3TyForIdent(name, tyByIdent); t == "sys.io.Process" || t == "sys.io.Process.Process";
			case ECast(inner, _hint) | ECheckType(inner, _hint):
				stage3IsSysIoProcessExpr(inner, tyByIdent);
			case _:
				false;
		}
	}

	/** Whether `target op= value` is an arithmetic compound assignment of a mutable local. */
	static function isLocalCompoundValue(op:String, target:HxExpr):Bool {
		return backend.ocaml.Stage3OcamlLocalCompoundValue.isCompoundOperator(op) && switch target {
			case EIdent(name): isMutableLocalRefIdent(name);
			case _: false;
		};
	}

	/** HxInt owns arithmetic; ordered application preserves each operand's effects and abrupt completion. */
	static function intBinopCallStage3(op:String, left:String, right:String):String {
		final operation = switch (op) {
			case "+": "add";
			case "-": "sub";
			case "*": "mul";
			case "%": "rem";
			case _: throw "unsupported native Int arithmetic operator";
		};
		return backend.ocaml.Stage3OcamlCallOrder.render({
			callee: "HxInt." + operation,
			arguments: [left, right],
			names: currentFunctionLocalOcamlNames
		});
	}

	static function exprToOcamlForConcatStage3(expr:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):String {
		// A `UInt` operand prints its unsigned value, as upstream's `UInt.toString` does.
		final exact = stage3ExactExprType(expr);
		if (backend.ocaml.Stage3OcamlStringConversion.isUnsigned(exact))
			return backend.ocaml.Stage3OcamlStringConversion.convert(exact,
				exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				currentFunctionLocalOcamlNames);
		// Best-effort: keep concatenation type-safe by stringifying obvious primitives.
		return switch (expr) {
			case EInt(_), EFloat(_), EBool(_), EIdent(_):
				exprToOcamlString(expr, tyByIdent, arityByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
			case _
				if (stage3IsIntExpr(expr, tyByIdent)
					|| stage3IsFloatExpr(expr, tyByIdent, callSigByCallee, staticImportByIdent)
					|| stage3IsBoolExpr(expr, tyByIdent)):
				exprToOcamlString(expr, tyByIdent, arityByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
			case _:
				final rendered = exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				final converted = backend.ocaml.Stage3OcamlStringConversion.concatOperand(stage3ExactExprType(expr), rendered, currentFunctionLocalOcamlNames);
				converted == null ? rendered : converted;
		}
	}

	static function stage3IsLikelyArrayExpr(expr:HxExpr, ?tyByIdent:Map<String, TyType>):Bool {
		return switch (expr) {
			case EDiscardThen(_, continuation): stage3IsLikelyArrayExpr(continuation, tyByIdent);
			case EArrayDecl(_):
				true;
			case EIdent(name): final t = stage3TyForIdent(name, tyByIdent); t == "Array" || StringTools.startsWith(t, "Array<");
			case ECall(EField(inner, "toArray"), []):
				stage3IsLikelyArrayExpr(inner, tyByIdent);
			case ECall(EField(inner, "copy"), []):
				stage3IsLikelyArrayExpr(inner, tyByIdent);
			case ECall(EField(inner, "concat"), [_]):
				stage3IsLikelyArrayExpr(inner, tyByIdent);
			case ECall(EField(inner, "map"), [_]):
				stage3IsLikelyArrayExpr(inner, tyByIdent);
			case _:
				false;
		}
	}

	static function stage3IsStringArrayTypeText(rawType:String):Bool {
		if (rawType == null || rawType.length == 0)
			return false;
		final normalized = StringTools.replace(rawType, " ", "");
		return normalized == "Array<String>" || StringTools.startsWith(normalized, "Array<String>");
	}

	static function stage3IsLikelyStringArrayExpr(expr:HxExpr, ?tyByIdent:Map<String, TyType>):Bool {
		return switch (expr) {
			case EDiscardThen(_, continuation): stage3IsLikelyStringArrayExpr(continuation, tyByIdent);
			case EArrayDecl(values):
				if (values == null || values.length == 0) {
					true;
				} else {
					var allString = true;
					for (valueExpr in values)
						if (!stage3IsStringExpr(valueExpr, tyByIdent)) {
							allString = false;
							break;
						}
					allString;
				}
			case EIdent(name):
				stage3IsStringArrayTypeText(stage3TyForIdent(name, tyByIdent));
			case ECall(EField(inner, "toArray"), []):
				stage3IsLikelyStringArrayExpr(inner, tyByIdent);
			case ECall(EField(inner, "copy"), []):
				stage3IsLikelyStringArrayExpr(inner, tyByIdent);
			case ECall(EField(inner, "concat"), [other]): stage3IsLikelyStringArrayExpr(inner, tyByIdent) && stage3IsLikelyStringArrayExpr(other, tyByIdent);
			case ECast(inner, _) | ECheckType(inner, _):
				stage3IsLikelyStringArrayExpr(inner, tyByIdent);
			case EParenthesized(inner, _) | EUntyped(inner):
				stage3IsLikelyStringArrayExpr(inner, tyByIdent);
			case _:
				false;
		}
	}

	static function stage3MetalArrayLiteralCategory(expr:HxExpr, ?tyByIdent:Map<String, TyType>):String {
		if (stage3IsStringExpr(expr, tyByIdent))
			return "string";
		if (stage3IsFloatExpr(expr, tyByIdent))
			return "float";
		if (stage3IsIntExpr(expr, tyByIdent))
			return "int";
		if (stage3IsBoolExpr(expr, tyByIdent))
			return "bool";
		return "";
	}

	/**
		Render `expr` for a Float destination. Int literals, negated literals,
		locals and field reads the typer recorded as exactly Int, and locals whose
		type text is `Int` are promoted. `checkedInt` says the caller proved `expr`
		is an Int (see Stage3OcamlNumericWidening), so any other shape, such as a
		call result or Int arithmetic, is promoted too.
	**/
	static function exprToOcamlAsFloatValueStage3(expr:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>, checkedInt:Bool = false):String {
		return switch (expr) {
			case EDiscardThen(effect, continuation):
				"(let _ = "
				+ exprToOcaml(effect, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
				+ " in "
				+ exprToOcamlAsFloatValueStage3(continuation, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee, checkedInt)
				+ ")";
			// A negative literal is parenthesized: `float_of_int -2147483648` would
			// parse as a subtraction.
			case EInt(v):
				v < 0 ? "(float_of_int (" + Std.string(v) + "))" : "float_of_int " + Std.string(v);
			case EUnop(op, fixity, inner) if (op == HxUnaryOperator.Negate && fixity == HxUnaryFixity.Prefix):
				"(-.(" + exprToOcamlAsFloatValueStage3(inner, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee, checkedInt) + "))";
			// Promote when the caller proved the value is an Int (`checkedInt`), or when
			// the typer recorded an exact Int result, even one the caller did not check:
			// a call, a binop or a field, as in `Math.round(id(4))` and `Math.round(w * 2)`.
			case _ if (checkedInt || stage3ExactPrimitiveKey(expr) == "primitive:Int"):
				backend.ocaml.Stage3OcamlNumericWidening.promote(exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath,
					moduleNameByPkgAndClass, callSigByCallee));
			case EIdent(name) if (stage3TyForIdent(name, tyByIdent) == "Int"):
				"float_of_int " + ocamlReadValueIdent(name);
			case _ if (stage3IsDynamicExpr(expr, tyByIdent, callSigByCallee)):
				"HxDynamic.floatValue (" + exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee) + ")";
			case _ if (stage3IsInfNanFieldExpr(expr)):
				"(Obj.magic (" + exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee) + ") : float)";
			case _:
				exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
		}
	}

	static function tryExprToOcamlStage3NumericStringIntrinsic(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		switch (e) {
			// Haxe declares `Math.abs(v:Float):Float`, so an Int argument is widened
			// and the result is always a Float (`Math.abs(-2) + 0.5` is 2.5).
			case ECall(EField(EIdent("Math"), "abs"), [arg]):
				final plain = exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				final converted = exactCallArgumentValue(arg, plain);
				// A nullable operand is converted to the Float parameter it was aligned to.
				if (converted != plain)
					return "abs_float (" + converted + ")";
				return "abs_float ("
					+ exprToOcamlAsFloatValueStage3(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee, stage3ExactPrimitiveKey(arg) == "primitive:Int")
					+ ")";
			case ECall(EField(obj, "toString"), []) if (stage3IsStringExpr(obj, tyByIdent)):
				return exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
			case _:
		}
		return null;
	}

	static function stage3RootCallArgs(e:HxExpr, owner:String, field:String, arity:Int):Null<Array<HxExpr>> {
		return switch (e) {
			case ECall(EField(EIdent(actualOwner), actualField), args) if (actualOwner == owner && actualField == field && args.length == arity):
				args;
			case _:
				null;
		}
	}

	static function stage3RootField(e:HxExpr, owner:String, field:String):Bool {
		return switch (e) {
			case EField(EIdent(actualOwner), actualField): actualOwner == owner && actualField == field;
			case _:
				false;
		}
	}

	/**
		Why:
		The Stage3 full-emit trace repeatedly lands in the large core-intrinsic
		cluster inside `exprToOcaml`. These rewrites do not need the caller's local
		type predicates, so they can live outside the main expression switch.

		What:
		Handles the small Stage3 math/timer intrinsic cluster. Other core bring-up
		intrinsics live in adjacent helpers so each generated OCaml function remains
		bounded.

		How:
		The helper preserves the old branch order and delegates recursive operands
		back through `exprToOcaml` / `exprToOcamlString` with the same context maps.
	**/
	static function tryExprToOcamlStage3MathIntrinsic(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		var code = tryExprToOcamlStage3MathCallIntrinsic(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
		if (code != null)
			return code;
		return tryExprToOcamlStage3MathFieldIntrinsic(e);
	}

	static function tryExprToOcamlStage3MathCallIntrinsic(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>):Null<String> {
		// Every Math check takes a Float, so an Int argument is widened first.
		function mathFloatArgument(arg:HxExpr):String
			return exprToOcamlAsFloatValueStage3(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, null,
				stage3ExactPrimitiveKey(arg) == "primitive:Int");
		final isNaNArgs = stage3RootCallArgs(e, "Math", "isNaN", 1);
		if (isNaNArgs != null) {
			final arg = isNaNArgs[0];
			return "(classify_float (" + mathFloatArgument(arg) + ") = FP_nan)";
		}
		final isFiniteArgs = stage3RootCallArgs(e, "Math", "isFinite", 1);
		if (isFiniteArgs != null) {
			final arg = isFiniteArgs[0];
			return "(match classify_float (" + mathFloatArgument(arg) + ") with | FP_nan | FP_infinite -> false | _ -> true)";
		}
		final isInfiniteArgs = stage3RootCallArgs(e, "Math", "isInfinite", 1);
		if (isInfiniteArgs != null) {
			final arg = isInfiniteArgs[0];
			return "(classify_float (" + mathFloatArgument(arg) + ") = FP_infinite)";
		}
		if (stage3RootCallArgs(e, "Timer", "stamp", 0) != null)
			return "(Unix.gettimeofday ())";
		switch (e) {
			case ECall(EField(EIdent("DateTools"), field), [arg]) if (field == "seconds" || field == "minutes" || field == "hours" || field == "days"):
				return "DateTools."
					+ ocamlValueIdent(field)
					+ " ("
					+ exprToOcamlAsFloatValueStage3(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
					+ ")";
			case _:
		}
		return null;
	}

	static function tryExprToOcamlStage3MathFieldIntrinsic(e:HxExpr):Null<String> {
		if (stage3RootField(e, "Math", "NaN"))
			return "nan";
		if (stage3RootField(e, "Math", "POSITIVE_INFINITY"))
			return "infinity";
		if (stage3RootField(e, "Math", "NEGATIVE_INFINITY"))
			return "neg_infinity";
		if (stage3RootField(e, "Math", "PI"))
			return "(4.0 *. atan 1.0)";
		return null;
	}

	static function tryExprToOcamlStage3Int64Intrinsic(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		switch (e) {
			case ECall(EField(EIdent("Int64"), "ofInt"), [arg]) | ECall(EField(EIdent("haxe.Int64"), "ofInt"), [arg]):
				return "Haxe_Int64.ofInt ("
					+ exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
					+ ")";
			case ECall(EField(EIdent("Int64"), "make"), [lo, hi]) | ECall(EField(EIdent("haxe.Int64"), "make"), [lo, hi]):
				return "Haxe_Int64.make ("
					+ exprToOcaml(lo, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
					+ ") ("
					+ exprToOcaml(hi, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
					+ ")";
			case _:
		}
		return null;
	}

	/**
		Lower function literals and the shared expression-level exception sentinels.

		Typed-body construction has already selected and recursively rebuilt every
		try/catch branch. This emitter only maps that structure to `HxRuntime.hx_try`
		and `HxRuntime.hx_throw`; it never reparses source text or chooses a branch.
	**/
	static function tryExprToOcamlStage3LambdaTryIntrinsic(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		switch (e) {
			case ECall(EIdent("__hxhx_throw"), [value]):
				return "HxRuntime.hx_throw (Obj.repr ("
					+ exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ "))";
			case ECall(EIdent("__hxhx_try"), [ELambda(tryArgs, tryBody), EArrayDecl(catches), _]) if (tryArgs.length == 0):
				final tryCode = exprToOcaml(tryBody, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee);
				if (catches.length == 0)
					return "HxRuntime.hx_try (fun () -> " + tryCode + ") (fun __hxhx_e -> HxRuntime.hx_throw __hxhx_e)";
				return switch (catches[0]) {
					case EArrayDecl([EString(sourceName), EString(_), ELambda(catchArgs, catchBody)]) if (catchArgs.length == 1):
						final name = catchArgs[0].length == 0 ? sourceName : catchArgs[0];
						final catchTypes = extendTyByIdentManyForStage3(tyByIdent, [name], TyType.fromHintText("Dynamic"));
						final catchCode = exprToOcaml(catchBody, arityByIdent, catchTypes, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
							callSigByCallee);
						"HxRuntime.hx_try (fun () -> "
						+ tryCode
						+ ") (fun "
						+ requireOcamlFunctionLocalValueIdent(name)
						+ " -> "
						+ catchCode
						+ ")";
					case _:
						throw "stage3 emitter: malformed structural __hxhx_try catch entry";
				};
			case ECall(EIdent("__hxhx_try"), _):
				throw "stage3 emitter: malformed structural __hxhx_try expression";
			case ECall(EIdent("__hxhx_throw"), _):
				throw "stage3 emitter: malformed structural __hxhx_throw expression";
			case ECast(lambda = ELambda(args, body), typeHint) | ECheckType(lambda = ELambda(args, body), typeHint):
				final argumentTypes = stage3TypedLambdaArgumentTypes(typeHint, args.length);
				if (argumentTypes != null) {
					final ocamlArgs = args.map(requireOcamlFunctionLocalValueIdent).join(" ");
					final ty2 = extendTyByIdentManyForStage3(tyByIdent, args, TyType.fromHintText("Dynamic"));
					for (index in 0...args.length)
						ty2.set(args[index], argumentTypes[index]);
					final bodyCode = withStage3TemporaryTypeEntries(args, argumentTypes,
						() -> exprToOcaml(body, arityByIdent, ty2, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
					return "(fun " + (ocamlArgs.length == 0 ? "_" : ocamlArgs) + " -> " + stage3LambdaReturn(lambda, bodyCode) + ")";
				}
			case ELambda(args, body):
				final ocamlArgs = args.map(requireOcamlFunctionLocalValueIdent).join(" ");
				// An untyped compiler temporary has no affirmative Dynamic type fact.
				// Keep it unknown so OCaml can infer one concrete representation from the
				// applied value. Explicitly typed temporaries use the ECast branch above.
				final ty2 = extendTyByIdentManyForStage3(tyByIdent, args, TyType.unknown());
				return "(fun "
					+ (ocamlArgs.length == 0 ? "_" : ocamlArgs)
					+ " -> "
					+ stage3LambdaReturn(e,
						exprToOcaml(body, arityByIdent, ty2, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee))
					+ ")";
			case ETryCatchRaw(_raw):
				return "(Obj.magic 0)";
			case _:
		}
		return null;
	}

	/**
		Rejects a typed Array, String, or standard map instance call that would bind to an empty stub.

		Stage3 emits OCaml modules from the standard `Array` and `String` classes
		and from the `haxe.ds.StringMap`, `IntMap`, and `ObjectMap` classes. A
		method without a Haxe body becomes a stub there that returns a
		placeholder and changes nothing. Every `String` and map method is
		bodiless, because those are `extern` classes. A call that is not rendered
		by `Stage3OcamlArrayCalls`, `Stage3OcamlStringCalls`, or
		`Stage3OcamlMapCalls` is emitted as an ordinary call into that module, so
		it may continue only when the selected declaration has a real body.

		This check covers only these owners. Other owners are not checked here.
		Interface methods dispatch on the receiver's class at run time instead
		(see `Stage3OcamlInterfaceDispatch`). Other bodiless std methods (for
		example `StringBuf.toString`) can still bind to a generated stub today;
		that gap is tracked separately in haxe_ocaml-3tow5.
	**/
	static function requireEmittedStdInstanceMethodBody(call:HxExpr, owner:String, method:String):Void {
		final occurrence = currentTypedInitializer != null ? currentTypedInitializer.findInstanceCall(call) : currentTypedFunction == null ? null : currentTypedFunction.findInstanceCall(call);
		if (occurrence == null)
			throw "stage3 emitter: " + owner + "." + method + " requires its exact executable occurrence";
		requireEmittedMethodBody(owner, method, occurrence.getDeclaration().getHasBody());
	}

	/**
		Rejects a typed call that would bind to an empty generated placeholder.

		Example: the standard `sys.io.File` class is `extern`, so
		`getBytes(path)` has no Haxe body. Stage3 still writes a `Sys_io_File`
		OCaml module for the class, and the method there only returns a
		placeholder. A call that reaches the ordinary module-qualified form
		after every native adapter has declined it would compile and then return
		garbage or crash at run time. This check turns that into an emit-time
		error that names the method.

		A bodiless method stays valid when its owner module is not generated from
		Haxe: modules copied from the reflaxe.ocaml runtime (`Std`, `Math`,
		`Date`) and bootstrap shims (`Sys`, `Type`, `Reflect`) implement the
		method in OCaml. Calls to host-owned `@:native` externs are rendered by
		`Stage3OcamlExternBindings` before they reach this check.

		Keep this check coupled to the class-emission loop in
		`emitToDirWithEnumOwner`, which skips a class when
		`runtimeModuleNames.exists(outputModule) || currentCallables.externs.ownsClass(projection)`.
		`currentNonGeneratedModuleNames` is that same `runtimeModuleNames` map.
		If the skip rule changes, this check must change with it, or the guard
		will either reject real OCaml implementations or miss generated stubs.
	**/
	static function requireEmittedMethodBody(owner:String, method:String, hasBody:Bool):Void {
		if (hasBody)
			return;
		final ownerModule = ocamlModuleNameFromTypePath(owner);
		if (currentNonGeneratedModuleNames.exists(ownerModule))
			return;
		throw "stage3 emitter: "
			+ owner
			+ "."
			+ method
			+ " has no native adapter; the generated "
			+ ownerModule
			+ " module only has an empty stub for it";
	}

	/** Authored lambda return conversions consume occurrence facts, never rendered annotations. */
	static function stage3LambdaReturn(expression:HxExpr, value:String):String {
		final facts = currentTypedInitializer != null ? currentTypedInitializer.findLambda(expression) : currentTypedFunction == null ? null : currentTypedFunction.findLambda(expression);
		return backend.ocaml.Stage3OcamlCallableConversion.lambdaResult(facts, value, currentFunctionLocalOcamlNames);
	}

	static function tryExprToOcamlStage3StdStringIntrinsic(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		switch (e) {
			case ECall(EField(EIdent("Array"), "wrap"), [arg]):
				return "(Obj.magic (" + exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass) + "))";
			case EField(EIdent("String"), "fromCharCode"):
				// HxString encodes the code point as UTF-8, matching the String API's code-point unit.
				return "HxString.fromCharCode";
			case ECall(EField(EIdent("StringTools"), "fastCodeAt"), [s, idx]) | ECall(EField(EIdent("StringTools"), "unsafeCodeAt"), [s, idx]):
				final s2 = exprToOcaml(s, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final i2 = exprToOcaml(idx, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				// `HxString.cca` reads a code point and returns -1 outside the String.
				// Bind the operands first: OCaml evaluates application arguments right
				// to left, but Haxe evaluates `fastCodeAt(text(), index())` left to right.
				return "(let __hx_code_at_s = (" + s2 + ") in let __hx_code_at_i = (" + i2 + ") in HxString.cca __hx_code_at_s __hx_code_at_i)";
			case ECall(EField(EIdent("StringTools"), "hex"), [n]):
				return "StringTools.hex ("
					+ exprToOcaml(n, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ ") (0)";
			case ECall(EField(EIdent("StringTools"), "hex"), [n, digits]):
				final digitsOcaml = switch (digits) {
					case ENull:
						"0";
					case _:
						exprToOcaml(digits, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				};
				return "StringTools.hex ("
					+ exprToOcaml(n, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ ") ("
					+ digitsOcaml
					+ ")";
			case ECall(EField(EIdent("Std"), "string"), [arg]):
				return backend.ocaml.Stage3OcamlStringConversion.convert(backend.ocaml.Stage3OcamlStringConversion.textType(callArgumentType(arg),
					stage3AbstractUnderlying),
					exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
					currentFunctionLocalOcamlNames);
			// Typed standard type tests and downcasts are rendered by
			// Stage3OcamlRuntimeTypes before this helper runs. Reaching this
			// spelling means the call lost its typed declaration; a constant
			// answer here would make every test pass and every downcast fail.
			case ECall(EField(EIdent("Std"), method), [_, _]) if (method == "is" || method == "downcast" || method == "instance"):
				throw "stage3 emitter: Std."
					+ method
					+ " requires its exact typed standard call in "
					+ (currentOcamlModuleName == null ? "<module>" : currentOcamlModuleName)
					+ "."
					+ (currentFunctionName == null ? "<init>" : currentFunctionName);
			case _:
		}
		return null;
	}

	static function tryExprToOcamlStage3FsPrintIntrinsic(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		switch (e) {
			case ECall(EField(_obj, "exists"), []):
				return "true";
			case ECall(EField(_obj, "readDirectory"), []):
				return "(Obj.magic 0)";
			case ECall(EField(_obj, "isDirectory"), []):
				return "false";
			// A trace argument without a complete checked type keeps the older
			// untyped path instead of aborting emission.
			case ECall(EIdent("trace"), traceArguments) if (stage3TraceFact(e) != null
				&& backend.ocaml.Stage3OcamlTrace.hasCompleteTypes(stage3TraceFact(e))):
				return backend.ocaml.Stage3OcamlTrace.render(stage3TraceFact(e),
					backend.ocaml.Stage3OcamlTrace.displayFileName(currentModuleFilePath, Sys.getCwd()),
					(argument,
							type) -> backend.ocaml.Stage3OcamlTrace.argumentText(argument, type,
							exprToOcaml(argument, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
							stage3AbstractUnderlying, currentFunctionLocalOcamlNames),
					escapeOcamlString, currentFunctionLocalOcamlNames);
			case ECall(EIdent("trace"), [arg]) if (backend.ocaml.Stage3OcamlStringConversion.isUnsigned(stage3ExactExprType(arg))):
				// Upstream `trace` prints a `UInt` argument through `UInt.toString`, as its unsigned value.
				return "print_endline ("
					+ backend.ocaml.Stage3OcamlStringConversion.convert(stage3ExactExprType(arg),
						exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
						currentFunctionLocalOcamlNames)
					+ ")";
			case ECall(EIdent("trace"), [arg]):
				return "print_endline ("
					+ exprToOcamlString(arg, tyByIdent, arityByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ ")";
			case ECall(EField(EField(EIdent("haxe"), "Log"), "trace"), [arg]) | ECall(EField(EIdent("Haxe_Log"), "trace"), [arg]) |
				ECall(EField(EIdent("Log"), "trace"), [arg]):
				final rendered = exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				final carrier = stage3DynamicArgumentCarrier(arg, tyByIdent, callSigByCallee);
				return "Haxe_Log.trace ("
					+ backend.ocaml.OcamlDynamicOperatorLowering.callArgument("Dynamic", carrier, rendered)
					+ ") ((Obj.magic HxRuntime.hx_null))";
			case ECall(EField(EIdent("Sys"), "println"), [arg]):
				return "print_endline ("
					+ exprToOcamlString(arg, tyByIdent, arityByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ ")";
			case ECall(EField(EIdent("Sys"), "print"), [arg]):
				return "print_string ("
					+ exprToOcamlString(arg, tyByIdent, arityByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ ")";
			case _:
		}
		return null;
	}

	static function tryExprToOcamlStage3CoreIntrinsic(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		var code = tryExprToOcamlStage3MathIntrinsic(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
			callSigByCallee);
		if (code != null)
			return code;
		code = tryExprToOcamlStage3Int64Intrinsic(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
			callSigByCallee);
		if (code != null)
			return code;
		code = tryExprToOcamlStage3LambdaTryIntrinsic(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
			callSigByCallee);
		if (code != null)
			return code;
		code = tryExprToOcamlStage3StdStringIntrinsic(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
			callSigByCallee);
		if (code != null)
			return code;
		code = tryExprToOcamlStage3FsPrintIntrinsic(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
			callSigByCallee);
		if (code != null)
			return code;
		return null;
	}

	/**
		Why:
		Stage3 full-body emission lowers this source file with the current committed
		bootstrap compiler, so large local switch bodies inside `exprToOcaml` become
		a direct bootstrap cost. These early runtime intrinsics are independent of
		the local expression-lowering closures, which makes them safe to keep in a
		plain static helper.

		What:
		Returns OCaml for known Stage3 bring-up calls backed by repo-owned runtime
		shims, or `null` when normal expression lowering should continue.

		How:
		Keep this helper limited to cases that do not depend on `exprToOcaml`'s
		local type predicates. Cases that need local statement/type context stay in
		the caller so behavior does not change.
	**/
	static function tryExprToOcamlStage3RuntimeIntrinsic(callee:HxExpr, args:Array<HxExpr>, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		switch (callee) {
			// Upstream `tests/runci/Config.hx` declares `macro function isCi()` and uses it in
			// runtime code. Real Haxe expands it to a constant; Stage3 approximates it as the
			// same GitHub Actions environment probe used by the upstream helper.
			case EIdent("isCi") if (args.length == 0):
				return "((match Stdlib.Sys.getenv_opt \"GITHUB_ACTIONS\" with | Some v -> v | None -> \"\") = \"true\")";
			case EField(EIdent("Config"), "isCi") if (args.length == 0):
				return "((match Stdlib.Sys.getenv_opt \"GITHUB_ACTIONS\" with | Some v -> v | None -> \"\") = \"true\")";
			case EField(EIdent("runci.Config"), "isCi") if (args.length == 0):
				return "((match Stdlib.Sys.getenv_opt \"GITHUB_ACTIONS\" with | Some v -> v | None -> \"\") = \"true\")";

			// Gate2 bring-up: avoid depending on the std `Xml` implementation while still
			// compiling upstream harness code that parses remote appcasts.
			case EField(EIdent("Xml"), "parse") if (args.length == 1):
				return "(Obj.magic 0)";

			// Path helpers used by upstream RunCi config and Flash harness paths.
			case EField(EIdent("Path"), "join") if (args.length == 1):
				return "HxBootArray.join ("
					+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
					+ ") (\"/\") (fun (s : string) -> s)";
			case EField(EIdent("Path"), "normalize") if (args.length == 1):
				return "HxFileSystem.normalize_path ("
					+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ ")";
			case EField(EIdent("Path"), "directory") if (args.length == 1):
				return "Filename.dirname ("
					+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ ")";
			case _:
		}
		return null;
	}

	/**
		Why:
		Stage3 bootstrap emission is sensitive to large nested string-concat
		expressions inside the emitter source. String call intrinsics are made of
		repeated OCaml application shapes, so spelling each case as one long concat
		creates avoidable lowering work.

		What:
		Small formatting helpers for OCaml function applications with already
		lowered argument strings.

		How:
		Callers do recursive expression lowering first, then pass the resulting
		OCaml snippets here. The helpers only assemble fixed application syntax and
		do not inspect Haxe AST or type state.
	**/
	static function stage3OcamlCall1(fn:String, arg0:String):String {
		return fn + " (" + arg0 + ")";
	}

	static function stage3OcamlCall2(fn:String, arg0:String, arg1:String):String {
		return fn + " (" + arg0 + ") (" + arg1 + ")";
	}

	static function stage3OcamlCall3(fn:String, arg0:String, arg1:String, arg2:String):String {
		return fn + " (" + arg0 + ") (" + arg1 + ") (" + arg2 + ")";
	}

	/**
		Why:
		The string-call intrinsic cluster is on the current `hxhx-full-emit`
		timeout path. Keeping it inside the main `exprToOcaml` `ECall` switch
		makes the Stage3 bootstrap compiler lower more nested branch logic before
		it can make progress on the rest of `emitToDir`.

		What:
		Lowers the small set of String/StringTools instance calls that the Stage3
		bring-up emitter already treats as repo-owned OCaml runtime intrinsics.

		How:
		This helper preserves the existing call order and uses the same recursive
		`exprToOcaml` entry point as the old inline cases, but moves the pattern
		matching and string assembly into a static helper so the main `ECall` body
		stays smaller during bootstrap emission.
	**/
	static function tryExprToOcamlStage3StringCallIntrinsic(callee:HxExpr, args:Array<HxExpr>, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>,
			?staticImportByIdent:Map<String, String>, ?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>,
			?callSigByCallee:Map<String, EmitterCallSig>):Null<String> {
		switch (callee) {
			case EField(obj, "split") if (args.length == 1):
				final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final separator = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				return stage3OcamlCall2("HxString.split", receiver, separator);
			case EField(obj, "directory") if (args.length == 0 && stage3IsStringExpr(obj, tyByIdent)):
				final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				return stage3OcamlCall1("Filename.dirname", receiver);
			case EField(obj, "toLowerCase") if (args.length == 0):
				final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				return stage3OcamlCall1("HxString.toLowerCase", receiver) + " ()";
			case EField(obj, "toUpperCase") if (args.length == 0):
				final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				return stage3OcamlCall1("HxString.toUpperCase", receiver) + " ()";
			case EField(obj, "trim") if (args.length == 0):
				final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				return stage3OcamlCall1("Stdlib.String.trim", receiver);
			case EField(EIdent("StringTools"), "trim") if (args.length == 1):
				final value = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				return stage3OcamlCall1("Stdlib.String.trim", value);
			case EField(obj, "substr") if (args.length == 2):
				final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final pos = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final len = exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				return "(let __hx_substr_s = ("
					+ receiver
					+ ") in let __hx_substr_p = ("
					+ pos
					+ ") in let __hx_substr_l = ("
					+ len
					+
					") in if (Obj.repr __hx_substr_l) == HxRuntime.hx_null || __hx_substr_l >= 0 then HxString.substr __hx_substr_s __hx_substr_p __hx_substr_l else let __hx_substr_slen = HxString.length __hx_substr_s in let __hx_substr_p0 = if __hx_substr_p < 0 then let __hx_substr_raw = __hx_substr_slen + __hx_substr_p in if __hx_substr_raw < 0 then 0 else __hx_substr_raw else __hx_substr_p in let __hx_substr_l0 = __hx_substr_slen - __hx_substr_p0 + __hx_substr_l in if __hx_substr_l0 <= 0 then \"\" else HxString.substr __hx_substr_s __hx_substr_p0 __hx_substr_l0)";
			case EField(obj, "indexOf") if (args.length == 2 && stage3IsStringExpr(obj, tyByIdent)):
				final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final needle = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final start = exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				return stage3OcamlCall3("HxString.indexOf", receiver, needle, start);
			case EField(obj, "lastIndexOf") if (args.length == 2 && stage3IsStringExpr(obj, tyByIdent)):
				final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final needle = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final start = exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				return stage3OcamlCall3("HxString.lastIndexOf", receiver, needle, start);
			case EField(obj, "substring") if (args.length == 2):
				final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final start = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				final stop = exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
				return stage3OcamlCall3("HxString.substring", receiver, start, stop);
			case _:
		}
		return null;
	}

	/** Direct calls and stored callback origins resolve the same exact typed declaration name. */
	static function callableDeclarationReference(declaration:TyDeclarationInfo):String {
		final native = currentCallables == null ? null : currentCallables.externs.reference(declaration);
		if (native != null)
			return native;
		final intrinsic = backend.ocaml.Stage3OcamlIntrinsicCallable.reference(declaration);
		if (intrinsic != null)
			return intrinsic;
		final owner = ocamlModuleNameFromTypePath(declaration.getOwner().getCanonicalName());
		final name = ocamlModuleValueIdent(owner, declaration.getSignature().getName());
		return owner == currentOcamlModuleName ? name : owner + "." + name;
	}

	/** The direct function that `super.method(...)` reaches for this ancestor declaration. */
	static function superDeclarationReference(declaration:TyDeclarationInfo):String {
		final owner = ocamlModuleNameFromTypePath(declaration.getOwner().getCanonicalName());
		final method = currentClassStorage == null ? declaration.getSignature()
			.getName() : currentClassStorage.virtuals.superCallTarget(declaration.getOwner().getCanonicalName(), declaration.getSignature().getName());
		final name = ocamlModuleValueIdent(owner, method);
		return owner == currentOcamlModuleName ? name : owner + "." + name;
	}

	/** Convert a direct method return through its typed owner when callback layout selection applies. */
	static function callableDirectReturn(expression:HxExpr, rendered:String):String {
		if (currentCallableFunction == null || currentTypedInitializer != null)
			return rendered;
		final converted = currentCallableFunction.returnedExpression(expression, rendered);
		return converted == null ? rendered : converted;
	}

	static function exprToOcaml(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>, ?staticImportByIdent:Map<String, String>,
			?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>, ?callSigByCallee:Map<String, EmitterCallSig>, ?castTarget:TyType):String {
		if (currentClassStorage != null) {
			final query = backend.ocaml.Stage3OcamlTypeQueries.render({
				expression: e,
				lookup: currentTypedInitializer != null ? currentTypedInitializer.findCallableExpression : currentTypedFunction == null ? null : currentTypedFunction.findCallableExpression,
				classes: currentClassStorage,
				emit: value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				owns: expression -> {
					try {
						if (currentTypedInitializer != null)
							currentTypedInitializer.requireExpression(expression);
						else if (currentTypedFunction != null)
							currentTypedFunction.requireExpression(expression);
						else
							throw "no current executable";
						true;
					} catch (_:String)
						false;
				}
			});
			if (query != null)
				return query;
		}
		if (currentCallables != null) {
			final native = currentCallables.externs.renderCall(e, currentTypedFunction, currentTypedInitializer,
				value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				currentFunctionLocalOcamlNames);
			if (native != null)
				return native;
		}
		if (currentRuntimeTypes != null) {
			final predicate = currentRuntimeTypes.renderCall(e, currentTypedFunction, currentTypedInitializer,
				value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				currentFunctionLocalOcamlNames, escapeOcamlString);
			if (predicate != null)
				return predicate;
		}
		if (currentCallables != null) {
			final generic = currentCallables.generics.render({
				expression: e,
				lookup: currentTypedInitializer != null ? currentTypedInitializer.findCallableExpression : currentTypedFunction == null ? null : currentTypedFunction.findCallableExpression,
				emit: value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				reference: callableDeclarationReference,
				superReference: superDeclarationReference,
				names: currentFunctionLocalOcamlNames
			});
			if (generic != null)
				return generic;
		}
		if (currentCallableFunction != null && currentTypedInitializer == null) {
			final rendered = currentCallableFunction.render(e,
				value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				value -> exprToOcamlRaw(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				callableDeclarationReference);
			if (rendered != null)
				return rendered;
		}
		return exprToOcamlRaw(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee, castTarget);
	}

	/** The local catalog of the typed initializer or function being emitted, if any. */
	static function currentLocalCatalog():Null<TypedBackendLocalCatalog> {
		return
			currentTypedInitializer != null ? currentTypedInitializer.getLocalCatalog() : currentTypedFunction == null ? null : currentTypedFunction.getLocalCatalog();
	}

	/** Callback plans consume exact projected occurrences before legacy call adaptation rebuilds them. */
	static function exprToOcamlRaw(e:HxExpr, ?arityByIdent:Map<String, Int>, ?tyByIdent:Map<String, TyType>, ?staticImportByIdent:Map<String, String>,
			?currentPackagePath:String, ?moduleNameByPkgAndClass:Map<String, String>, ?callSigByCallee:Map<String, EmitterCallSig>, ?castTarget:TyType):String {
		if (currentCallables != null && (currentTypedFunction != null || currentTypedInitializer != null)) {
			final native = currentCallables.externs.value(e, currentTypedFunction, currentTypedInitializer);
			if (native != null)
				return native;
		}
		if (TypedRuntimeTypeSource.isMarker(e)) {
			if (currentRuntimeTypes == null)
				throw "OCaml runtime type operation requires its exact program plan";
			final entry = currentRuntimeTypes.occurrence(e, currentTypedFunction, currentTypedInitializer);
			return currentRuntimeTypes.render(entry,
				exprToOcaml(entry.getValue(), arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				currentFunctionLocalOcamlNames, escapeOcamlString);
		}
		if (e.match(EField(_, "println"))) {
			final intrinsic = backend.ocaml.Stage3OcamlIntrinsicCallable.emitValue(e,
				currentTypedInitializer != null ? currentTypedInitializer.findCallableExpression : currentTypedFunction == null ? null : currentTypedFunction.findCallableExpression);
			if (intrinsic != null)
				return intrinsic;
		}
		switch e {
			case ECast(lambda = ELambda(_, body), _) | ECheckType(lambda = ELambda(_, body), _) if (body.match(ELoweredControl(FunctionBody, _, _, _))):
				return exprToOcaml(lambda, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
			case ELambda(arguments, body) if (body.match(ELoweredControl(FunctionBody, _, _, _))):
				final facts = currentTypedInitializer != null ? currentTypedInitializer.findLambda(e) : currentTypedFunction == null ? null : currentTypedFunction.findLambda(e);
				if (facts == null)
					throw "OCaml block function requires its exact lambda facts";
				final locals = currentLocalCatalog();
				if (locals == null)
					throw "OCaml block function requires its typed local catalog";
				// A closure remains in its creator's lexical receiver context. Exact
				// local bindings below refine this copy without dropping the receiver.
				final hints = tyByIdent == null ? new Map<String, TyType>() : tyByIdent.copy();
				final allowed = new Map<String, Bool>();
				if (stage3HasThisBinding(hints))
					allowed.set("this", true);
				if (arityByIdent != null)
					for (name in arityByIdent.keys())
						allowed.set(name, true);
				for (entry in locals.getEntries()) {
					hints.set(entry.getProjectedName(), entry.getBinding().getType());
					allowed.set(entry.getProjectedName(), true);
				}
				final onArrayAppend:Null<HxExpr->Void> = if (currentTypedInitializer != null) {
					final init = currentTypedInitializer;
					value -> backend.ocaml.Stage3OcamlCollectionControl.validate(value, init.requireCollectionControl);
				} else if (currentTypedFunction != null) {
					final fn = currentTypedFunction;
					value -> backend.ocaml.Stage3OcamlCollectionControl.validate(value, fn.requireCollectionControl);
				} else {
					null;
				};
				return backend.ocaml.Stage3OcamlFunctionBody.render({
					facts: facts,
					body: body,
					names: currentFunctionLocalOcamlNames,
					renderType: ocamlTypeFromTy,
					isEnumBox: type -> currentEnums != null && currentEnums.runtimeName(type) != null,
					referenceCarrier: type -> backend.ocaml.Stage3OcamlReferenceCarrier.select(type, currentClassStorage, ocamlTypeFromTy),
					iterableType: stage3ExactExprType,
					onArrayAppend: onArrayAppend,
					renderStatements: (statements,
						renderReturn) -> stmtListToOcaml(statements, allowed, "HxBlockReturn", arityByIdent, hints, staticImportByIdent, currentPackagePath,
							moduleNameByPkgAndClass, callSigByCallee, hints, new Map(), null, arguments, renderReturn)
				});
			case _:
		}
		if (e.match(ELoweredControl(Initializer(_), _, _, _))) {
			final plan = backend.ocaml.Stage3OcamlInitializer.plan(currentTypedInitializer, e);
			final hints = new Map<String, TyType>();
			for (entry in currentTypedInitializer.getLocalCatalog().getEntries())
				hints.set(entry.getProjectedName(), entry.getBinding().getType());
			final allowed = new Map<String, Bool>();
			if (arityByIdent != null)
				for (name in arityByIdent.keys())
					allowed.set(name, true);
			return "("
				+ stmtListToOcaml(plan.statements, allowed, "", arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee, hints, new Map(), plan.value)
				+ ")";
		}
		final enumCall = TypedExactEnumConstructorSource.decode(e);
		if (enumCall != null) {
			if (currentEnums == null || currentFunctionLocalOcamlNames == null)
				throw "OCaml enum call requires its request and local naming owners";
			return currentEnums.call(enumCall,
				value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				currentFunctionLocalOcamlNames,
				value ->
					currentTypedInitializer != null ? currentTypedInitializer.findCallArgument(value) : currentTypedFunction == null ? null : currentTypedFunction.findCallArgument(value),
				type -> currentClassStorage != null && currentClassStorage.usesIdentity(type));
		}
		final methodValue = currentTypedInitializer != null ? currentTypedInitializer.findMethodUse(e) : currentTypedFunction == null ? null : currentTypedFunction.findMethodUse(e);
		if (methodValue != null && methodValue.getUse() == ValueRead) {
			final arrayMethod = backend.ocaml.Stage3OcamlArrayCalls.renderMethodValue({
				occurrence: methodValue,
				metal: isMetalProfileActive(),
				emit: value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				names: currentFunctionLocalOcamlNames
			});
			if (arrayMethod != null)
				return arrayMethod;
			final declaration = methodValue.getDeclaration();
			final ownerModule = ocamlModuleNameFromTypePath(declaration.getOwner().getCanonicalName());
			// A method value binds the dispatcher of an overridden method, or its
			// direct function when the receiver type proves that no override applies.
			final receiverType = methodValue.getReceiverType().unwrapNull().getNominalIdentity();
			final selectedMethod = currentClassStorage == null
				|| declaration.getIsStatic() ? declaration.getSignature()
					.getName() : currentClassStorage.virtuals.requireCallTarget(declaration.getOwner().getCanonicalName(),
					declaration.getSignature().getName(), receiverType == null ? null : receiverType.getCanonicalName(), currentOcamlModuleName);
			final methodName = ocamlModuleValueIdent(ownerModule, selectedMethod);
			final qualified = ownerModule + "." + methodName;
			return backend.ocaml.Stage3OcamlMethodValue.render({
				occurrence: methodValue,
				interfaceDispatch: currentClassStorage != null
				&& currentClassStorage.interfaces.requireCall(declaration.getOwner().getCanonicalName(), declaration.getSignature().getName()),
				reference: ownerModule == currentOcamlModuleName ? methodName : qualified,
				signature: callSigForStage3(qualified, callSigByCallee),
				emit: value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				names: currentFunctionLocalOcamlNames
			});
		}
		final structuralAccess = objectAccess(e);
		final construction = exactConstructor(e);
		if (construction != null && currentClassStorage != null) {
			final emitArgument = (expression:HxExpr, actual:TyType, expected:TyType, expectedIsOptional:Bool) -> {
				// The checked parameter type decides promotion, so `new Cell<Float>(1)` promotes even when the parameter is written `T`.
				final promoted = backend.ocaml.Stage3OcamlNumericWidening.needsPromotion(actual, expected);
				final value = promoted
					|| stage3IsFloatParamHint(expected.getDisplay()) ? exprToOcamlAsFloatValueStage3(expression, arityByIdent, tyByIdent, staticImportByIdent,
						currentPackagePath, moduleNameByPkgAndClass, callSigByCallee,
						promoted) : exprToOcaml(expression, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee);
				final argument = currentTypedInitializer != null ? currentTypedInitializer.findCallArgument(expression) : currentTypedFunction == null ? null : currentTypedFunction.findCallArgument(expression);
				// Nullable Int/Float/Bool arguments convert from the plain rendering, as in ordinary calls.
				if (backend.ocaml.Stage3OcamlNullablePrimitive.crossesBoundary(actual, expected, expectedIsOptional)) {
					final nullableArgument = backend.ocaml.Stage3OcamlNullablePrimitive.convertArgument(actual, expected, expectedIsOptional,
						exprToOcaml(expression, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
					if (nullableArgument != null)
						return nullableArgument;
				}
				final callable = backend.ocaml.Stage3OcamlCallableConversion.adapt(argument, value, currentFunctionLocalOcamlNames);
				if (callable != null)
					return callable;
				final carrier = actual.getSemanticKey() == "primitive:Bool" ? backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ExactBool : actual.isDynamic() ? backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.DynamicValue : backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ConcreteValue;
				return backend.ocaml.OcamlDynamicOperatorLowering.callArgument(expected.getDisplay(), carrier, value);
			};
			final abstractValue = currentClassStorage.abstracts.construct({
				occurrence: construction,
				currentModule: currentOcamlModuleName,
				names: currentFunctionLocalOcamlNames,
				emitArgument: emitArgument
			});
			if (abstractValue != null)
				return abstractValue;
			final rendered = currentClassStorage.construct({
				occurrence: construction,
				currentModule: currentOcamlModuleName,
				names: currentFunctionLocalOcamlNames,
				emitArgument: emitArgument,
				quote: escapeOcamlString
			});
			if (rendered != null)
				return rendered;
			requireNoUnownedAbstractConstruction(construction);
		}
		final staticWrite = stage3StaticFieldWrite(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
			callSigByCallee);
		if (staticWrite != null)
			return staticWrite;
		if (currentClassStorage != null && (e.match(EField(_, _)) || e.match(EIdent(_)))) {
			final field = stage3FieldOccurrence(e);
			final staticRead = field == null ? null : currentClassStorage.statics.read(field, currentOcamlModuleName);
			if (staticRead != null)
				return staticRead;
			switch e {
				case EField(receiver, name) if (backend.ocaml.Stage3OcamlInt64Words.isWordField(field)):
					return backend.ocaml.Stage3OcamlInt64Words.read(name,
						exprToOcaml(receiver, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
				case _:
			}
			if (field != null) {
				final rendered = currentClassStorage.read(field,
					value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
					"this_", escapeOcamlString);
				if (rendered != null)
					return rendered;
			}
		}
		final indexedAccess = arrayAccess(e);
		if (indexedAccess != null && !isMetalProfileActive()) {
			final rendered = backend.ocaml.Stage3OcamlArrays.access(indexedAccess,
				value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				currentFunctionLocalOcamlNames);
			if (rendered != null)
				return rendered;
		}
		if (structuralAccess != null) {
			if (currentFunctionLocalOcamlNames == null)
				throw "object access requires its exact local naming owner";
			return backend.ocaml.Stage3OcamlObjects.access(structuralAccess,
				value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
				currentFunctionLocalOcamlNames, escapeOcamlString);
		}
		final tyByIdentRaw = tyByIdent;
		final arityByIdentRaw = arityByIdent;
		final staticImportByIdentRaw = staticImportByIdent;
		final moduleNameByPkgAndClassRaw = moduleNameByPkgAndClass;
		final callSigByCalleeRaw = callSigByCallee;
		final staticCall = TypedExactStaticCallSource.decode(e);
		if (staticCall != null) {
			final stdStaticCall = backend.ocaml.Stage3OcamlStdStaticCalls.render({
				call: staticCall,
				emit: value -> exactCallArgumentValue(value,
					exprToOcaml(value, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
						callSigByCalleeRaw)),
				names: currentFunctionLocalOcamlNames
			});
			if (stdStaticCall != null)
				return stdStaticCall;
			final reflectCall = backend.ocaml.Stage3OcamlReflectCalls.render({
				call: staticCall,
				emit: value -> exprToOcaml(value, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
					callSigByCalleeRaw),
				// A static extension receiver (`using Type; value.enumIndex()`) has
				// no call-argument fact; its own expression fact holds its type.
				argumentType: argument -> {
					final exact = stage3ExactExprType(argument);
					exact != null ? exact : callArgumentType(argument, "stage3 emitter: " + staticCall.owner + "." + staticCall.method);
				},
				names: currentFunctionLocalOcamlNames,
				valueTypeConstructor: (name,
					index) -> currentEnums.constructorValue(backend.ocaml.Stage3OcamlReflectCalls.VALUE_TYPE_OWNER, name, index, currentOcamlModuleName),
				// A function value passed to a Function parameter uses the same
				// Dynamic-convention wrapper as an ordinary call argument.
				adaptFunction: value -> {
					final argument = currentTypedInitializer != null ? currentTypedInitializer.findCallArgument(value) : currentTypedFunction == null ? null : currentTypedFunction.findCallArgument(value);
					if (argument == null || !TyFunctionConstraint.isFunctionConstraint(argument.expectedType))
						return null;
					final adapted = backend.ocaml.Stage3OcamlFunctionBoundary.adapt(argument.type,
						exprToOcaml(value, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
							callSigByCalleeRaw),
						currentFunctionLocalOcamlNames);
					if (adapted != null && currentClassStorage != null)
						currentClassStorage.adaptedFunctionArguments.push(value);
					return adapted;
				}
			});
			if (reflectCall != null)
				return reflectCall;
			e = TypedExactStaticCallSource.ordinaryCall(staticCall);
		}
		final exactCall = TypedExactCallSource.decodeInstance(e);
		if (exactCall != null) {
			if (exactCall.owner == "String" && backend.ocaml.Stage3OcamlStringCalls.supports(exactCall.method)) {
				final occurrence = currentTypedInitializer != null ? currentTypedInitializer.findInstanceCall(e) : currentTypedFunction == null ? null : currentTypedFunction.findInstanceCall(e);
				if (occurrence == null)
					throw "selected OCaml string call requires its exact executable occurrence";
				final rendered = backend.ocaml.Stage3OcamlStringCalls.render({
					occurrence: occurrence,
					emit: value -> exprToOcaml(value, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
						callSigByCalleeRaw),
					names: currentFunctionLocalOcamlNames
				});
				if (rendered != null)
					return rendered;
			}
			if (exactCall.owner == "Array" && backend.ocaml.Stage3OcamlArrayCalls.supports(exactCall.method)) {
				final occurrence = currentTypedInitializer != null ? currentTypedInitializer.findInstanceCall(e) : currentTypedFunction == null ? null : currentTypedFunction.findInstanceCall(e);
				if (occurrence == null)
					throw "selected OCaml array call requires its exact executable occurrence";
				final rendered = backend.ocaml.Stage3OcamlArrayCalls.render({
					occurrence: occurrence,
					metal: isMetalProfileActive(),
					autoMetal: isPortableAutoMetalizedRegionActive(),
					emit: value -> exprToOcaml(value, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
						callSigByCalleeRaw),
					argument: value -> exactCallArgumentValue(value,
						exprToOcaml(value, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
							callSigByCalleeRaw)),
					names: currentFunctionLocalOcamlNames,
					mark: markPortableAutoMetalizedLoweringUse
				});
				if (rendered != null)
					return rendered;
			}
			if (exactCall.owner == "EReg") {
				final occurrence = currentTypedInitializer != null ? currentTypedInitializer.findInstanceCall(e) : currentTypedFunction == null ? null : currentTypedFunction.findInstanceCall(e);
				if (occurrence == null)
					throw "selected OCaml EReg call requires its exact executable occurrence";
				final rendered = backend.ocaml.Stage3OcamlERegCalls.render({
					occurrence: occurrence,
					emit: value -> exprToOcaml(value, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
						callSigByCalleeRaw),
					names: currentFunctionLocalOcamlNames
				});
				if (rendered != null)
					return rendered;
			}
			if (backend.ocaml.Stage3OcamlMapCalls.ownsInstanceCall(exactCall.owner)) {
				final occurrence = currentTypedInitializer != null ? currentTypedInitializer.findInstanceCall(e) : currentTypedFunction == null ? null : currentTypedFunction.findInstanceCall(e);
				if (occurrence == null)
					throw "selected OCaml map call requires its exact executable occurrence";
				final rendered = backend.ocaml.Stage3OcamlMapCalls.render({
					occurrence: occurrence,
					emit: value -> exprToOcaml(value, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
						callSigByCalleeRaw),
					names: currentFunctionLocalOcamlNames,
					quote: escapeOcamlString
				});
				if (rendered != null)
					return rendered;
			}
			if (exactCall.owner == "Array"
				|| exactCall.owner == "String"
				|| backend.ocaml.Stage3OcamlMapCalls.ownerKeys(exactCall.owner) != null)
				requireEmittedStdInstanceMethodBody(e, exactCall.owner, exactCall.method);
			// An interface method's module holds a runtime dispatcher, not a stub.
			// Reject the call here when some implementing class cannot answer it.
			if (currentClassStorage != null)
				currentClassStorage.interfaces.requireCall(exactCall.owner, exactCall.method);
			final ownerModule = ocamlModuleNameFromTypePath(exactCall.owner);
			// An overridden method's own name is its dispatcher. A super call, or a
			// call whose receiver type no override can reach, names the direct function.
			final virtualCall = currentClassStorage == null ? null : backend.ocaml.Stage3OcamlVirtualCalls.select({
				call: exactCall,
				occurrence: currentTypedInitializer != null ? currentTypedInitializer.findInstanceCall(e) : currentTypedFunction == null ? null : currentTypedFunction.findInstanceCall(e),
				virtuals: currentClassStorage.virtuals,
				currentModule: currentOcamlModuleName
			});
			final receiver = virtualCall == null ? exactCall.receiver : virtualCall.receiver;
			final method = virtualCall == null ? exactCall.method : virtualCall.method;
			if (ownerModule.length > 0 && ownerModule != currentOcamlModuleName) {
				final ownerParts = exactCall.owner.split(".");
				var ownerExpression:HxExpr = EIdent(ownerParts[0]);
				for (partIndex in 1...ownerParts.length)
					ownerExpression = EField(ownerExpression, ownerParts[partIndex]);
				// Keep the typed owner and explicit receiver together through call
				// planning. Rebuilding receiver.method would rediscover it by name.
				e = ECall(EField(ownerExpression, method), [receiver].concat(exactCall.arguments));
			} else {
				return exprToOcaml(TypedExactCallSource.ordinaryInstanceCall(exactCall), arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw,
					currentPackagePath, moduleNameByPkgAndClassRaw, callSigByCalleeRaw);
			}
		}

		final coreIntrinsic = tryExprToOcamlStage3CoreIntrinsic(e, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath,
			moduleNameByPkgAndClassRaw, callSigByCalleeRaw);
		if (coreIntrinsic != null)
			return coreIntrinsic;

		final numericStringIntrinsic = tryExprToOcamlStage3NumericStringIntrinsic(e, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw,
			currentPackagePath, moduleNameByPkgAndClassRaw, callSigByCalleeRaw);
		if (numericStringIntrinsic != null)
			return numericStringIntrinsic;

		return switch (e) {
			case ERegexLiteral(_, _):
				// Only authored parsing (the parse oracle) keeps the literal; ordinary parsing lowers it to `new EReg`.
				throw "regex literal syntax must be lowered before this stage";
			case EMacroExpr(inner, _):
				TypedBackendSourceWalk.expression(inner, node -> {
					if (node.match(EDiscardThen(_, _)))
						throw HxMacroBlockBoundary.missingSourceGroup;
				});
				throw "stage3 emitter: macro expressions must be expanded before OCaml emission";
			case EPrivateAccess(_, _):
				throw "source access permission must be consumed before OCaml emission";
			case ESourceTry(_, _, _) | ESourceGroup(_, _) | ESourceFunction(_, _, _, _) | ESourceIf(_, _, _, _) | ESourceFor(_, _, _, _) | EThrow(_, _) |
				ELoweredControl(_, _, _, _):
				throw "source control must be lowered before OCaml emission (haxe_ocaml-o25kr)";
			case ELambda(_, _), EMacroType(_), ETryCatchRaw(_):
				// Exhaustiveness fallback; normal handling returns from the pre-switch intrinsic helper.
				"(Obj.magic 0)";
			case EDiscardThen(effect, continuation):
				"(let _ = "
				+ exprToOcaml(effect, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
				+ " in "
				+ exprToOcaml(continuation, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
				+ ")";
			case EReturn(_):
				throw "stage3 emitter: expression-position return must be consumed by macro expansion before OCaml emission";
			case EWhile(_, _, _, _, loopKind):
				throw "stage3 emitter: expression-position while must be consumed by macro expansion before OCaml emission";
			case EBreak(_):
				throw "stage3 emitter: expression-position break needs shared loop-control lowering before OCaml emission";
			case EContinue(_):
				throw "stage3 emitter: expression-position continue needs shared loop-control lowering before OCaml emission";
			case EVars(_):
				throw "stage3 emitter: expression-position variable declarations must be consumed by macro expansion before OCaml emission";
			case EVariableDeclaration(_, _, _, _, _, _):
				throw "stage3 emitter: a variable declaration must remain inside its expression declaration list";

			case EBool(v): v ? "true" : "false";
			case EInt(v): Std.string(v);
			case EFloat(v): ocamlFloatLiteral(v);
			case EString(v): escapeOcamlString(v);
			case EIdent(name):
				final baseIdent = exprToOcamlIdentStage3(name, hasCurrentInstanceMethod(name), hasCurrentInstanceField(name),
					stage3HasThisBinding(tyByIdentRaw), stage3HasTyIdent(name, tyByIdentRaw), stage3HasStmtValueIdent(name) || stage3HasLocalValueIdent(name),
					isMutableLocalRefIdent(name), stage3HasArity(name, arityByIdentRaw), staticImportModuleForStage3(name, staticImportByIdentRaw));
				final localGenericValue = backend.ocaml.Stage3OcamlLocalGenericCalls.renderValueRead({
					name: name,
					valueOcaml: baseIdent,
					catalog: currentLocalCatalog(),
					expectedType: stage3ExactExprType(e),
					renderType: ocamlTypeFromTy,
					names: currentFunctionLocalOcamlNames
				});
				localGenericValue != null ? localGenericValue : baseIdent;
			case EThis if (currentAbstractConstructor != null):
				currentAbstractConstructor.read();
			case EThis:
				// Stage 3 full-body bring-up: instance methods bind an explicit `this` parameter.
				// If we are outside that context, conservatively collapse to poison.
				stage3HasThisBinding(tyByIdentRaw) ? "this_" : "(Obj.magic 0)";
			case ESuper:
				// `super.method(...)` calls and `super(...)` constructor calls are selected
				// before this point. Any other use of `super` has no native lowering.
				throw "stage3 emitter: super is supported only in super(...) and super.method(...) calls (haxe_ocaml-37rs6)";
			case ENull:
				// Stage 3 bring-up: represent `null` as the runtime sentinel and cast it as needed.
				"(Obj.magic HxRuntime.hx_null)";
			case EEnumValue(name):
				// Bring-up: lower enum-like value tags (e.g. `Macro`) to a stable string.
				escapeOcamlString(name);
			case ENew(_, args) if (stage3MapConstruction(e, args.length) != null):
				stage3MapConstruction(e, args.length);
			case ENew(_, args) if (stage3ERegConstruction(e) != null):
				backend.ocaml.Stage3OcamlERegCalls.renderConstruction({
					arguments: [
						for (argument in args)
							exprToOcaml(argument, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
								callSigByCalleeRaw)
					],
					runtimeModules: currentRuntimeOcamlModuleNames,
					names: currentFunctionLocalOcamlNames
				});
			case ENew(typePath, args):
				final rendered = exprToOcamlNewStage3(typePath, args, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath,
					moduleNameByPkgAndClassRaw, callSigByCalleeRaw);
				if (!isMetalProfileActive() && isStage3StdArrayCtorTypePath(typePath) && args.length == 0) {
					final occurrence = currentTypedInitializer != null ? currentTypedInitializer.requireConstructor(e) : currentTypedFunction == null ? null : currentTypedFunction.requireConstructor(e);
					if (occurrence == null)
						throw "OCaml array construction requires its exact typed occurrence";
					backend.ocaml.Stage3OcamlArrays.retainStringifier(occurrence.getConstructedType(), rendered, currentFunctionLocalOcamlNames);
				} else rendered;
			case EArrayComprehension(name, iterable, guardExpr, yieldExpr):
				exprToOcamlArrayComprehension(name, iterable, guardExpr, yieldExpr, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath,
					moduleNameByPkgAndClassRaw, callSigByCalleeRaw);
			case EField(obj, field):
				exprToOcamlStage3FieldAccess(obj, field, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw, currentPackagePath,
					moduleNameByPkgAndClassRaw, callSigByCalleeRaw);
			case ENullSafeField(_, _):
				throw "stage3 emitter: null-safe field access requires shared evaluation lowering before OCaml emission";
			case ECall(EIdent("__ocaml__"), [arg]):
				// Stage 3 bring-up escape hatch: embed raw OCaml expression text.
				//
				// Why
				// - Some bring-up binaries (macro host, display server) need small pieces of direct OCaml I/O
				//   before the Stage3 bootstrap emitter can model the full Haxe runtime.
				//
				// What
				// - We lower `untyped __ocaml__("<ocaml expr>")` to the raw `<ocaml expr>` at the call site.
				// - To keep sources readable, we also accept literal concatenation:
				//     `untyped __ocaml__("(let\\n" + \"...\" + \")\")`
				//
				// Safety
				// - Only constant-foldable strings are accepted. Anything dynamic collapses to bring-up poison.
				final code = constFoldString(arg);
				code == null ? "(Obj.magic 0)" : ("(" + code + ")");
			case ECall(callee, args):
				// Stage 3 bring-up safety: enum-like tags are lowered as strings (`EEnumValue`),
				// which is fine when used as *values* (e.g. in switches) but invalid when used as
				// call targets.
				//
				// Example (upstream std macros):
				// - `TPath({...})` in `haxe.macro.MacroStringTools` is an enum constructor call.
				// - Our parser may classify `TPath` as `EEnumValue("TPath")`, which would emit as
				//   `"TPath" (...)` and fail OCaml typechecking.
				//
				// Until we model real enum constructors in the typed AST, collapse such calls to a
				// bootstrap escape hatch so the module can still compile.
				switch (callee) {
					case EEnumValue(_):
						return "(Obj.magic 0)";
					case _:
				}

				inline function looksLikeForwardedReceiverExpr(expr:HxExpr):Bool {
					return switch (expr) {
						case EThis:
							true;
						case EIdent(name):
							final t = stage3TyForIdent(name, tyByIdentRaw);
							!(t == "Int" || t == "Float" || t == "Bool" || t == "String");
						case EField(_, _):
							true;
						case _:
							false;
					};
				}

				function renderCallArgForSignature(arg:HxExpr, argIndex:Int, signature:Null<EmitterCallSig>):String {
					final hint = signature == null
						|| signature.paramTypeHints == null
						|| argIndex < 0
						|| argIndex >= signature.paramTypeHints.length ? "" : signature.paramTypeHints[argIndex];
					final isReceiver = signature != null && signature.needsReceiver && argIndex == 0;
					if (!isReceiver
						&& StringTools.trim(hint) == "Bool"
						&& stage3IsDynamicMemberCall(arg, tyByIdentRaw, callSigByCalleeRaw))
						return stage3DynamicCallTypedBool(arg,
							exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
							tyByIdentRaw, callSigByCalleeRaw);
					// Every parsed `null` is one shared value, so its identity-keyed fact may belong to another call.
					final argument = arg.match(ENull) ? null : currentTypedInitializer != null ? currentTypedInitializer.findCallArgument(arg) : currentTypedFunction != null ? currentTypedFunction.findCallArgument(arg) : null;
					// A nullable Int/Float/Bool argument is unwrapped from its plain rendering
					// before any Float or Int64 parameter coercion could read the carrier.
					if (!isReceiver && backend.ocaml.Stage3OcamlNullablePrimitive.isCarrierBoundary(argument)) {
						final converted = backend.ocaml.Stage3OcamlNullablePrimitive.callArgument(argument,
							exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
						if (converted != null)
							return converted;
					}
					final rendered = switch (arg) {
						case ENull: backend.ocaml.Stage3OcamlNullablePrimitive.nullLiteralForCall(signature, argIndex, hint,
								exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
						case _
							if (!isReceiver
								&& argument != null
								&& backend.ocaml.Stage3OcamlNumericWidening.needsPromotion(argument.type, argument.expectedType)):
							// The checked destination is Float even when the parameter is written `T`.
							exprToOcamlAsFloatValueStage3(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee, true);
						case _ if (stage3IsFloatParamHint(hint)):
							exprToOcamlAsFloatValueStage3(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee);
						case _:
							stage3Int64CarrierValue(hint, arg,
								exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
								tyByIdentRaw);
					};
					if (isReceiver)
						return rendered;
					final array = backend.ocaml.Stage3OcamlArrays.callArgument(argument, rendered);
					if (array != null)
						return array;
					final callable = backend.ocaml.Stage3OcamlCallableConversion.adapt(argument, rendered, currentFunctionLocalOcamlNames);
					if (callable != null)
						return callable;
					// A Function parameter is called through the Dynamic convention.
					final functionValue = argument != null
						&& TyFunctionConstraint.isFunctionConstraint(argument.expectedType) ? backend.ocaml.Stage3OcamlFunctionBoundary.adapt(argument.type,
							rendered, currentFunctionLocalOcamlNames) : null;
					if (functionValue != null) {
						currentClassStorage.adaptedFunctionArguments.push(arg);
						return functionValue;
					}
					final carrier = stage3DynamicArgumentCarrier(arg, tyByIdentRaw, callSigByCalleeRaw);
					// Stored callbacks have checked argument destinations even without a
					// method signature. Preserve Dynamic boxing at that exact call boundary.
					// Without typed facts, the parsed declaration still says whether the
					// parameter is optional: an optional Int/Float/Bool parameter receives
					// the nullable carrier, which is the same box Dynamic uses.
					final optionalPrimitiveParameter = (argument == null || argument.expectedType == null)
						&& signature != null
						&& argIndex >= 0
						&& argIndex < signature.paramFillable.length
						&& signature.paramFillable[argIndex]
						&& stage3IsPrimitiveParamHint(hint);
					// haxe.Constraints.Function is an abstract over Dynamic: it shares the
					// Dynamic carrier, so a function value is passed as Obj.t.
					final destination = (argument != null
						&& argument.expectedType != null
						&& (argument.expectedType.isDynamic() || TyFunctionConstraint.isFunctionConstraint(argument.expectedType)))
						|| optionalPrimitiveParameter ? "Dynamic" : hint;
					return backend.ocaml.OcamlDynamicOperatorLowering.callArgument(destination, carrier, rendered);
				}

				final runtimeIntrinsic = tryExprToOcamlStage3RuntimeIntrinsic(callee, args, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw,
					currentPackagePath, moduleNameByPkgAndClassRaw, callSigByCalleeRaw);
				if (runtimeIntrinsic != null)
					return runtimeIntrinsic;

				final stringCallIntrinsic = tryExprToOcamlStage3StringCallIntrinsic(callee, args, arityByIdentRaw, tyByIdentRaw, staticImportByIdentRaw,
					currentPackagePath, moduleNameByPkgAndClassRaw, callSigByCalleeRaw);
				if (stringCallIntrinsic != null)
					return stringCallIntrinsic;

				// Special-case a tiny slice of runtime I/O so bring-up server binaries can function
				// before the full runtime is modeled. Cases that need local type predicates stay here.
				switch (callee) {
					case EField(sysObj, "stdin") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						return "(Sys_io_Stdio.stdin ())";
					case EField(sysObj, "stdout") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						return "(Sys_io_Stdio.stdout ())";
					case EField(sysObj, "stderr") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						return "(Sys_io_Stdio.stderr ())";
					case EField(sysObj, "println") if (args.length == 1 && isRootSysReceiverExpr(sysObj)):
						return "print_endline ("
							+ exprToOcamlString(args[0], tyByIdent, arityByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee)
							+ ")";
					case EField(sysObj, "exit") if (args.length == 1 && isRootSysReceiverExpr(sysObj)):
						return "(Stdlib.exit ("
							+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ "))";
					case EField(ECall(EField(sysObj, "stdout"), []), "writeString") if (args.length == 1 && isRootSysReceiverExpr(sysObj)):
						return "(output_string stdout ("
							+ exprToOcamlString(args[0], tyByIdent, arityByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee)
							+ "))";
					case EField(ECall(EField(sysObj, "stderr"), []), "writeString") if (args.length == 1 && isRootSysReceiverExpr(sysObj)):
						return "(output_string stderr ("
							+ exprToOcamlString(args[0], tyByIdent, arityByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee)
							+ "))";
					case EField(ECall(EField(sysObj, "stdout"), []), "flush") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						return "(flush stdout)";
					case EField(ECall(EField(sysObj, "stderr"), []), "flush") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						return "(flush stderr)";
					// Stage 3 bring-up: `Sys.command(cmd, ?args)` is used by upstream RunCi to execute
					// the `haxe` toolchain (and a few shell snippets like `export FOO=1 && ...`).
					//
					// We route through the stage3 bootstrap shim so Gate2 can run without relying on
					// an external runtime layer. The shim itself decides whether to use `/usr/bin/env`
					// or a shell (`/bin/sh -c`) based on whether `args` is empty and the command looks
					// like it contains shell operators.
					case EField(sysObj, "command") if (args.length == 1 && isRootSysReceiverExpr(sysObj)):
						return "HxBootProcess.command ("
							+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ ") (HxBootArray.create ())";
					case EField(sysObj, "command") if (args.length == 2 && isRootSysReceiverExpr(sysObj)):
						// `Sys.command(cmd, null)` occurs in upstream `runci.System.runSysTest`.
						// In our bring-up model, `null` lowers to the `HxRuntime.hx_null` sentinel, so coerce to an empty
						// `HxBootArray` at runtime to avoid segfaulting in the shim.
						final rawCmd = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
						final rawArgs = exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
						return "(let __args = Obj.repr ("
							+ rawArgs
							+ ") in "
							+ "let __arr : string HxBootArray.t = if __args == HxRuntime.hx_null then HxBootArray.create () else (Obj.obj __args) in "
							+ "HxBootProcess.command ("
							+ rawCmd
							+ ") __arr)";
					// Stage 3 bring-up: basic env/CWD helpers used by upstream RunCi orchestration.
					case EField(sysObj, "getEnv") if (args.length == 1 && isRootSysReceiverExpr(sysObj)):
						return "HxSys.getEnv ("
							+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ ")";
					case EField(sysObj, "time") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						return "(HxSys.time ())";
					case EField(sysObj, "environment") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						return "(HxSys.environment ())";
					case EField(sysObj, "programPath") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						return "(HxSys.programPath ())";
					case EField(sysObj, "args") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						// Haxe: Sys.args() excludes argv[0].
						return "(let __argv = Stdlib.Sys.argv in "
							+ "let __len = Stdlib.Array.length __argv in "
							+ "if __len <= 1 then HxBootArray.create () "
							+ "else HxBootArray.of_list (Stdlib.Array.to_list (Stdlib.Array.sub __argv 1 (__len - 1))))";
					case EField(sysObj, "putEnv") if (args.length == 2 && isRootSysReceiverExpr(sysObj)):
						// Haxe: `Sys.putEnv(name, value)` accepts null for removal.
						// Keep this diagnostic Stage3 path on the same narrow runtime ABI as the
						// Haxe-owned standalone target facade. Stage3 still owns its source-level
						// null test until this bring-up emitter is retired.
						final rawName = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
						final rawValue = exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
						return "(let __v = Obj.repr (" + rawValue + ") in " + "if __v == HxRuntime.hx_null then HxSys.removeEnv (" + rawName
							+ ") else HxSys.putEnvValue (" + rawName + ") (Obj.obj __v))";
					case EField(sysObj, "setCwd") if (args.length == 1 && isRootSysReceiverExpr(sysObj)):
						return "(HxSys.setCwd ("
							+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ "))";
					case EField(sysObj, "getCwd") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						return "(Stdlib.Sys.getcwd ())";
					case EField(sysObj, "systemName") if (args.length == 0 && isRootSysReceiverExpr(sysObj)):
						// Keep this compatible with older OCaml runtimes (e.g. 4.13) where `Unix.uname`
						// is not available.
						//
						// Best-effort mapping to Haxe's coarse-grained names:
						// - Win32/Cygwin -> Windows
						// - presence of /System/Library -> Mac
						// - presence of /proc dir -> Linux
						// - otherwise -> Linux (fallback)
						return "(match Stdlib.Sys.os_type with "
							+ "| \"Win32\" | \"Cygwin\" -> \"Windows\" "
							+ "| _ -> "
							+ "if Stdlib.Sys.file_exists \"/System/Library\" then \"Mac\" "
							+ "else if Stdlib.Sys.file_exists \"/proc\" && Stdlib.Sys.is_directory \"/proc\" then \"Linux\" "
							+ "else \"Linux\")";
					// Stage 3 bring-up: `sys.io.Process.exitCode()` is used pervasively by RunCi to test
					// whether subcommands succeeded. Map it to our bootstrap shim.
					case EField(proc, "exitCode") if ((args.length == 0 || args.length == 1)
						&& stage3IsSysIoProcessExpr(proc, tyByIdentRaw)):
						return "HxBootProcess.exitCode ("
							+ exprToOcaml(proc, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ ")";
					// Bring-up: `sys.io.Process.close()` exists for resource cleanup; our shim is eager
					// and now flushes process state deterministically.
					case EField(proc, "close") if (args.length == 0 && stage3IsSysIoProcessExpr(proc, tyByIdentRaw)):
						return "HxBootProcess.close ("
							+ exprToOcaml(proc, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ ")";
					// Bring-up: support terminating long-running server processes in RunCi orchestration.
					case EField(proc, "kill") if (args.length == 0 && stage3IsSysIoProcessExpr(proc, tyByIdentRaw)):
						return "HxBootProcess.kill ("
							+ exprToOcaml(proc, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ ")";
					// Bring-up: allow reading process output as a single string.
					case EField(EField(proc, "stdout"), "readAll") if (args.length == 0 && stage3IsSysIoProcessExpr(proc, tyByIdentRaw)):
						return "HxBootProcess.stdoutReadAll ("
							+ exprToOcaml(proc, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ ")";
					case EField(EField(proc, "stderr"), "readAll") if (args.length == 0 && stage3IsSysIoProcessExpr(proc, tyByIdentRaw)):
						return "HxBootProcess.stderrReadAll ("
							+ exprToOcaml(proc, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ ")";
					// Bring-up: allow line-wise reads used by upstream `runci.System.getHaxelibPath`.
					case EField(EField(proc, "stdout"), "readLine") if (args.length == 0 && stage3IsSysIoProcessExpr(proc, tyByIdentRaw)):
						return "HxBootProcess.stdoutReadLine ("
							+ exprToOcaml(proc, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ ")";
					case EField(EField(proc, "stderr"), "readLine") if (args.length == 0 && stage3IsSysIoProcessExpr(proc, tyByIdentRaw)):
						return "HxBootProcess.stderrReadLine ("
							+ exprToOcaml(proc, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
							+ ")";
					// Bring-up: `readAll()` on process pipes returns bytes in upstream; `.toString()` is
					// commonly chained. Our shim returns a string already, so treat it as identity.
					case EField(obj, "toString") if (args.length == 0):
						switch (obj) {
							case ECall(EField(EField(proc, "stdout"), "readAll"), []) if (stage3IsSysIoProcessExpr(proc, tyByIdentRaw)):
								return exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
							case ECall(EField(EField(proc, "stderr"), "readAll"), []) if (stage3IsSysIoProcessExpr(proc, tyByIdentRaw)):
								return exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
							case _:
						}
					// Stage 3 bring-up: allow a tiny subset of `Array` operations so orchestration code
					// can run through native compilation.
					case EField(obj, "toArray") if (args.length == 0):
						// Rest-args bring-up: upstream code frequently calls `rest.toArray()` where
						// `rest` originates from a `...args:T` parameter.
						//
						// When the receiver is already an array, treat `toArray()` as identity.
						// Typed rest parameters are `haxe.Rest<T>` and use the expanded provider body.
						switch (obj) {
							case EArrayDecl(_):
								return exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
									callSigByCallee);
							case EIdent(name):
								final t = stage3TyForIdent(name, tyByIdentRaw);
								if (t == "Array" || StringTools.startsWith(t, "Array<")) {
									return exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
										callSigByCallee);
								}
							case _:
						}
					case EField(obj, "push") if (args.length == 1):
						switch (obj) {
							case EArrayDecl(_):
								return "HxBootArray.push ("
									+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
									+ ") ("
									+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
									+ ")";
							case EIdent(name):
								final t = stage3TyForIdent(name, tyByIdentRaw);
								if (StringTools.startsWith(t, "Array<")) {
									return "HxBootArray.push ("
										+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
										+ ") ("
										+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
										+ ")";
								}
							case _:
						}
					case EField(obj, "copy") if (args.length == 0):
						switch (obj) {
							case EArrayDecl(_):
								return "HxBootArray.copy ("
									+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
									+ ")";
							case EIdent(name):
								final t = stage3TyForIdent(name, tyByIdentRaw);
								if (StringTools.startsWith(t, "Array<")) {
									return "HxBootArray.copy ("
										+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
										+ ")";
								}
							case _:
						}
					case EField(obj, "concat") if (args.length == 1):
						switch (obj) {
							case EArrayDecl(_):
								return "HxBootArray.concat ("
									+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
										callSigByCallee)
									+ ") ("
									+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
										callSigByCallee)
									+ ")";
							case EIdent(name):
								final t = stage3TyForIdent(name, tyByIdentRaw);
								if (StringTools.startsWith(t, "Array<")) {
									return "HxBootArray.concat ("
										+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
											callSigByCallee)
										+ ") ("
										+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
											callSigByCallee)
										+ ")";
								}
							case _:
						}
					case EField(obj, "map") if (args.length == 1):
						// Stage3 emit-runner: treat array `map` calls as runtime intrinsics so
						// OCaml sees a direct function call instead of dynamic-field invocation
						// with warning-as-error over-application.
						if (stage3IsLikelyArrayExpr(obj, tyByIdentRaw)) {
							final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee);
							final mapper = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee);
							final usePortableAutoMetalTypedMap = isPortableAutoMetalizedRegionActive()
								&& stage3IsLikelyStringArrayExpr(obj, tyByIdentRaw);
							if (isMetalProfileActive() || usePortableAutoMetalTypedMap) {
								if (usePortableAutoMetalTypedMap)
									markPortableAutoMetalizedLoweringUse("array_map_typed");
								return "HxBootArray.map (" + receiver + ") (" + mapper + ")";
							}
							return "HxBootArray.map_dyn (Obj.magic (" + receiver + ")) (Obj.repr (" + mapper + "))";
						}
					case EField(obj, "join") if (args.length == 1):
						if (stage3IsLikelyArrayExpr(obj, tyByIdentRaw)) {
							final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee);
							final separator = exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee);
							final usePortableAutoMetalTypedJoin = isPortableAutoMetalizedRegionActive()
								&& stage3IsLikelyStringArrayExpr(obj, tyByIdentRaw);
							if (isMetalProfileActive()) {
								if (!stage3IsLikelyStringArrayExpr(obj, tyByIdentRaw)) {
									throw "stage3 emitter: metal profile unsupported semantics: Array.join requires Array<String> receiver";
								}
								return "HxBootArray.join_strict (" + receiver + ") (" + separator + ") (fun (s : string) -> s)";
							}
							if (usePortableAutoMetalTypedJoin) {
								markPortableAutoMetalizedLoweringUse("array_join_typed");
								return "HxBootArray.join_strict (" + receiver + ") (" + separator + ") (fun (s : string) -> s)";
							}
							if (stage3IsLikelyStringArrayExpr(obj, tyByIdentRaw)) {
								return "HxBootArray.join (" + receiver + ") (" + separator + ") (fun (s : string) -> s)";
							}
							// Stage3 emit-runner: fallback for array-like receivers where type
							// inference did not preserve `Array<String>` shape through chained calls.
							return "HxBootArray.join_dyn (Obj.magic (" + receiver + ")) (" + separator + ")";
						}
					case EField(obj, "indexOf") if (args.length == 2 && stage3IsLikelyArrayExpr(obj, tyByIdentRaw)):
						return "HxBootArray.indexOf ("
							+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ") ("
							+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ") ("
							+ exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ")";
					case EField(obj, "lastIndexOf") if (args.length == 2 && stage3IsLikelyArrayExpr(obj, tyByIdentRaw)):
						return "HxBootArray.lastIndexOf ("
							+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ") ("
							+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ") ("
							+ exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ")";
					case EField(obj, "slice") if (args.length == 2 && stage3IsLikelyArrayExpr(obj, tyByIdentRaw)):
						return "HxBootArray.slice ("
							+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ") ("
							+ exprToOcaml(args[0], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ") ("
							+ exprToOcaml(args[1], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ")";
					case _:
				}

				// A method of a `Dynamic` receiver is found at run time. Do this before the
				// rewrite below, which would call a same-named method of the current class,
				// and before signature lookup by the bare field name.
				switch (callee) {
					case EField(obj, field) if (staticCall == null
						&& !isTypePathExpr(obj)
						&& stage3HasDynamicReceiver(obj, tyByIdentRaw, callSigByCalleeRaw)):
						final receiver = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
							callSigByCallee);
						final arguments = new Array<String>();
						final exactBools = new Array<Int>();
						for (index in 0...args.length) {
							final carrier = stage3DynamicArgumentCarrier(args[index], tyByIdentRaw, callSigByCalleeRaw);
							if (carrier == backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ExactBool)
								exactBools.push(index);
							arguments.push(backend.ocaml.OcamlDynamicOperatorLowering.callArgument("Dynamic", carrier,
								exprToOcaml(args[index], arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
									callSigByCallee)));
						}
						return backend.ocaml.Stage3OcamlDynamicMethods.call({
							receiver: receiver,
							field: field,
							arguments: arguments,
							stored: bound -> stage3StoredDynamicArguments(field, args, bound, exactBools, callSigByCalleeRaw, (source, param, signature) -> {
								final fillable = signature.paramFillable != null
									&& param >= 0
									&& param < signature.paramFillable.length
									&& signature.paramFillable[param];
								final hint = signature.paramTypeHints == null
									|| param < 0
									|| param >= signature.paramTypeHints.length ? "" : signature.paramTypeHints[param];
								return stage3CallArgumentCompatibility(args[source], hint, fillable, tyByIdentRaw, callSigByCalleeRaw, staticImportByIdentRaw);
							}),
							names: currentFunctionLocalOcamlNames,
							quote: escapeOcamlString
						});
					case _:
				}

				// Stage3 object bring-up: rewrite instance-call syntax to function-call syntax.
				//
				// Haxe:  obj.ping(a, b)
				// OCaml: ping obj a b
				//
				// We only do this when:
				// - the member is known as an instance method in the current module, and
				// - the receiver is not a type-path/static reference.
				switch (callee) {
					case EField(obj, field)
						if (staticCall == null
							&& stage3HasArity(field, arityByIdentRaw)
							&& hasCurrentInstanceMethod(field)
							&& !isTypePathExpr(obj)):
						final loweredField = ocamlValueIdent(field);
						var signature = callSigForStage3(loweredField, callSigByCalleeRaw);
						if (signature == null)
							signature = callSigForStage3(field, callSigByCalleeRaw);
						if (signature == null) {
							final rendered = new Array<String>();
							rendered.push("("
								+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
								+ ")");
							for (arg in args)
								rendered.push("("
									+ exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
										callSigByCallee)
									+ ")");
							return loweredField + " " + rendered.join(" ");
						}

						final planned = TyCallArgumentPolicy.plan(signature, args.length, 1, (sourceIndex, paramIndex) -> {
							final fillable = signature.paramFillable != null
								&& paramIndex >= 0
								&& paramIndex < signature.paramFillable.length
								&& signature.paramFillable[paramIndex];
							final hint = signature.paramTypeHints == null
								|| paramIndex < 0
								|| paramIndex >= signature.paramTypeHints.length ? "" : signature.paramTypeHints[paramIndex];
							return stage3CallArgumentCompatibility(args[sourceIndex], hint, fillable, tyByIdentRaw, callSigByCalleeRaw, staticImportByIdentRaw);
						});
						final rendered = new Array<String>();
						rendered.push("("
							+ exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ")");
						switch (planned) {
							case MissingRequired(paramIndex, paramName, _):
								throw stage3MissingCallArgumentDiagnostic(field, signature, paramIndex, paramName);
							case Planned(plan):
								final sourceIndices = plan.getFixedSourceIndices();
								for (paramIndex in plan.getFirstRenderedParam()...signature.fixed) {
									final sourceIndex = sourceIndices[paramIndex];
									final arg:HxExpr = sourceIndex == null ? HxExpr.ENull : args[sourceIndex];
									rendered.push("(" + renderCallArgForSignature(arg, paramIndex, signature) + ")");
								}
								if (signature.hasRest) {
									final restArgs = args.slice(plan.getRestSourceStart());
									final restCode = restArgs.length == 0 ? "HxBootArray.create ()" : ("HxBootArray.of_list ["
										+ restArgs.map(arg -> exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath,
											moduleNameByPkgAndClass, callSigByCallee))
											.join("; ") + "]");
									rendered.push("(" + restCode + ")");
								}
						}
						return loweredField + " " + rendered.join(" ");
					case _:
				}
				// A lexical callback is a value, even when its spelling matches a method.
				// Method receiver, arity, and argument-recovery facts belong to that method
				// and must never change a call through the selected local binding.
				final isLocalCall = switch (callee) {
					case EIdent(name): staticCall == null && stage3HasLocalValueIdent(name);
					case _: false;
				};
				if (isLocalCall) {
					switch (callee) {
						case EIdent(localName):
							final localGenericRendered = backend.ocaml.Stage3OcamlLocalGenericCalls.renderCall({
								calleeName: localName,
								calleeOcaml: requireOcamlFunctionLocalValueIdent(localName),
								args: args,
								catalog: currentLocalCatalog(),
								emitArg: arg -> exprToOcaml(arg, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
									callSigByCallee),
								argType: arg -> {
									final found = stage3ExactExprType(arg);
									if (found != null)
										return found;
									return switch (arg) {
										case EIdent(argName): tyByIdentRaw == null ? null : tyByIdentRaw.get(argName);
										case EInt(_): TyType.fromHintText("Int");
										case EFloat(_): TyType.fromHintText("Float");
										case EString(_): TyType.fromHintText("String");
										case EBool(_): TyType.fromHintText("Bool");
										case _: null;
									};
								},
								resultType: stage3ExactExprType(e),
								renderType: ocamlTypeFromTy
							});
							if (localGenericRendered != null) return localGenericRendered;
						case _:
					}
				}
				final instanceCallName = staticCall != null ? null : switch (callee) {
					case EIdent(name) if (!isLocalCall && hasCurrentInstanceMethod(name)):
						name;
					case EField(EThis, name) if (hasCurrentInstanceMethod(name)):
						name;
					case _:
						null;
				};

				final receiverAlreadyForwarded = if (instanceCallName != null && args.length > 0) {
					if (stage3HasArity(instanceCallName, arityByIdentRaw)) {
						args.length >= stage3ArityFor(instanceCallName, arityByIdentRaw)
						&& looksLikeForwardedReceiverExpr(args[0]);
					} else {
						// Fallback for bring-up paths where typed arity is unavailable:
						// if the first argument looks like an object receiver and at least one
						// additional argument exists, treat this as an already-forwarded call.
						looksLikeForwardedReceiverExpr(args[0]) && args.length > 1;
					}
				} else {
					false;
				};

				final c = if (instanceCallName != null) {
					if (receiverAlreadyForwarded) {
						ocamlValueIdent(instanceCallName);
					} else {
						// An unqualified current-class instance method always uses the current
						// receiver. Bootstrap typing can omit the synthetic `this` entry from
						// `tyByIdent`, but that incomplete map must not turn the receiver into a
						// null argument.
						ocamlValueIdent(instanceCallName) + " (this_)";
					}
				} else if (currentCallableFunction != null
					&& currentTypedInitializer == null
					&& currentCallableFunction.staticCallee(callee) != null) {
					callableDeclarationReference(currentCallableFunction.staticCallee(callee));
				} else if (staticCall != null) {
					// A nested type is not a value field of its containing module.
					// Use the declaration selected by typing after builtin handling,
					// then retain the ordinary argument conversion and arity plan.
					// Every native adapter has declined this call by now, so a
					// bodiless declaration would bind to its empty generated stub.
					requireEmittedMethodBody(staticCall.owner, staticCall.method, staticCall.hasBody);
					final ownerModule = ocamlModuleNameFromTypePath(staticCall.owner);
					final method = ocamlModuleValueIdent(ownerModule, staticCall.method);
					ownerModule == currentOcamlModuleName ? method : ownerModule + "." + method;
				} else {
					exprToOcaml(callee, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				};
				// Stage3 emit-runner: normalize `haxe.SysTools.quoteWinArg.bind(null, true)`
				// into a first-class unary callback so OCaml does not compile the dynamic
				// `bind` invocation path (which otherwise becomes warning-as-error over-application).
				if (c == "(Obj.magic (HxAnon.get (Obj.repr (Haxe_SysTools.quoteWinArg)) \"bind\"))" && args.length == 2) {
					final isEscapeMetaTrue = switch (args[1]) {
						case EBool(true):
							true;
						case _:
							false;
					};
					if (isEscapeMetaTrue) {
						return "(fun __arg -> Haxe_SysTools.quoteWinArg (__arg) (true))";
					}
				}
				// Safety: if the callee is already "bring-up poison", do not apply arguments.
				//
				// Why
				// - Applying args to a non-function expression produces OCaml warnings/errors
				//   and can cascade into type mismatches.
				// - In bring-up we prefer collapsing to poison over producing invalid OCaml.
				if (c == "(Obj.magic 0)") {
					"(Obj.magic 0)";
				} else {
					final receiverPreApplied = c.indexOf(" (this_)") != -1;

					function callSigForExpr(expr:HxExpr):Null<EmitterCallSig> {
						return switch (expr) {
							case EIdent(name):
								final lowered = ocamlValueIdent(name);
								final byLowered = callSigForStage3(lowered, callSigByCalleeRaw);
								byLowered != null ? byLowered : callSigForStage3(name, callSigByCalleeRaw);
							case EField(_, _) if (objectAccess(expr) != null):
								// Macro plugins call callbacks stored on records. A same-named
								// method in this module cannot supply that field's signature.
								null;
							case EField(obj, name):
								final lowered = ocamlValueIdent(name);
								final byLowered = callSigForStage3(lowered, callSigByCalleeRaw);
								if (byLowered != null) {
									byLowered;
								} else {
									final byName = callSigForStage3(name, callSigByCalleeRaw);
									if (byName != null) {
										byName;
									} else {
										var qualified:Null<EmitterCallSig> = null;
										switch (obj) {
											case EIdent(typeName):
												final importedModule = staticImportModuleForStage3(typeName, staticImportByIdentRaw);
												if (importedModule != null && importedModule.length > 0) {
													qualified = callSigForStage3(importedModule + "." + lowered, callSigByCalleeRaw);
													if (qualified == null)
														qualified = callSigForStage3(importedModule + "." + name, callSigByCalleeRaw);
												}
											case _:
										}
										if (qualified == null) {
											final parts = tryExtractTypePathPartsFromExpr(obj);
											if (parts != null && parts.length > 0 && isUpperStart(parts[parts.length - 1])) {
												var modName = ocamlModuleNameFromTypePathParts(parts);
												var resolvedByModuleIndex = false;
												if (moduleNameByPkgAndClassRaw != null) {
													final raw = parts.join(".");
													var cur = currentPackagePath == null ? "" : StringTools.trim(currentPackagePath);
													while (true) {
														final key = cur + ":" + raw;
														final local = moduleNameForStage3Key(key, moduleNameByPkgAndClassRaw);
														if (local != null && local.length > 0) {
															modName = local;
															resolvedByModuleIndex = true;
															break;
														}
														if (cur.length == 0)
															break;
														final lastDot = cur.lastIndexOf(".");
														cur = lastDot < 0 ? "" : cur.substr(0, lastDot);
													}
													if (!resolvedByModuleIndex
														&& !isKnownModuleNameForStage3(modName)
														&& modName == ocamlModuleNameFromTypePathParts(parts)
														&& parts.length == 1) {
														final curPkg = currentPackagePath == null ? "" : StringTools.trim(currentPackagePath);
														if (curPkg.length > 0) {
															final qualifiedParts = curPkg.split(".");
															for (p in parts)
																qualifiedParts.push(p);
															modName = ocamlModuleNameFromTypePathParts(qualifiedParts);
														}
													}
												}
												if (parts.length == 1 && parts[0] == "Int64" && currentImportInt64 != null && currentImportInt64.length > 0)
													modName = currentImportInt64;
												qualified = callSigForStage3(modName + "." + lowered, callSigByCalleeRaw);
												if (qualified == null)
													qualified = callSigForStage3(modName + "." + name, callSigByCalleeRaw);
												if (qualified == null)
													qualified = resolveQualifiedModuleCallSigByEmittedModuleNameForStage3(modName, name, lowered,
														currentPackagePath);
												if (qualified == null && currentModuleFilePath != null && currentModuleFilePath.length > 0)
													qualified = resolveQualifiedModuleCallSig(currentModuleFilePath, parts, name, lowered);
											}
										}
										qualified;
									}
								}
							case _:
								null;
						};
					}

					function fallbackLocalFunctionSig(name:String):Null<EmitterCallSig> {
						if (currentModuleFilePath == null || currentModuleFilePath.length == 0)
							return null;
						if (currentLocalCallSigCache == null) {
							final cache:Map<String, EmitterCallSig> = new Map();
							try {
								final source = sys.io.File.getContent(currentModuleFilePath);
								final parsed = ParserStage.parse(source, currentModuleFilePath);
								final decl = parsed.getDecl();
								final moduleTypeName = expectedMainClassFromFilePath(currentModuleFilePath);
								final currentShortName = currentModuleShortNameForStage3(currentPackagePath);
								for (cls in HxModuleDecl.getClasses(decl)) {
									final className = HxClassDecl.getName(cls);
									if (className == null || className.length == 0 || className == "Unknown")
										continue;
									if (moduleTypeName != null && moduleTypeName.length > 0) {
										if (className != moduleTypeName)
											continue;
									} else if (currentShortName.length > 0 && className != currentShortName) {
										continue;
									}
									for (fn in HxClassDecl.getFunctions(cls)) {
										final fnNameRaw = HxFunctionDecl.getName(fn);
										if (fnNameRaw == null || fnNameRaw.length == 0)
											continue;
										final sig = callSigFromFunction(fn);
										cache.set(fnNameRaw, sig);
										cache.set(ocamlValueIdent(fnNameRaw), sig);
									}
								}
							} catch (_:haxe.Exception) {} catch (_:String) {}
							currentLocalCallSigCache = cache;
						}
						final cached = currentLocalCallSigCache.get(name);
						if (cached != null)
							return cached;
						return null;
					}

					// A factory's rendered call can contain ordered bindings. Its source
					// occurrence and declaration tables, not that text, identify the factory.
					// Lexical values must retain their own callable contract when shadowing it.
					final invokesModuleReturnedCallable = TypedExactStaticCallSource.decode(callee) != null || switch (callee) {
						case ECall(EIdent(name), _) if (!stage3HasLocalValueIdent(name)): stage3HasArity(name,
								arityByIdentRaw) || fallbackLocalFunctionSig(name) != null;
						case ECall(factory = EField(owner, _), _) if (isTypePathExpr(owner)):
							callSigForExpr(factory) != null;
						case _: false;
					};
					var sig = isLocalCall ? null : callSigForStage3(c, callSigByCalleeRaw);
					// A pre-applied receiver changes how the final call is rendered, but it
					// does not make the method signature known. Keep resolving the signature
					// so omitted optional arguments are filled without adding poison values
					// to an already complete zero-argument instance call.
					if (!isLocalCall && sig == null) {
						final firstSpace = c.indexOf(" ");
						if (!invokesModuleReturnedCallable && firstSpace > 0)
							sig = callSigForStage3(c.substr(0, firstSpace), callSigByCalleeRaw);
						if (sig == null)
							sig = callSigForExpr(callee);
						if (sig == null) {
							switch (callee) {
								case EIdent(name):
									sig = fallbackLocalFunctionSig(name);
								case _:
							}
						}
					}
					final preAppliedReceiverCount = receiverPreApplied && sig != null && sig.needsReceiver ? 1 : 0;
					// Stage 3 bring-up safety: avoid emitting OCaml that over-applies a function.
					//
					// Why
					// - Our bootstrap frontend does not always recover accurate parameter lists for
					//   complex Haxe signatures (notably `@:generic` with constrained type params).
					// - When we under-count arity, OCaml compilation fails hard with:
					//     "This function has type ... It is applied to too many arguments"
					//
					// Strategy
					// - If we have a known signature and the call site passes *more* args than the
					//   function can accept (and it is not a rest-arg function), collapse the call
					//   to bring-up poison rather than emitting invalid OCaml.
					if (sig != null && !sig.hasRest && args.length + preAppliedReceiverCount > sig.expected) {
						return "(Obj.magic 0)";
					}
					// Also guard against mismatches between parsed call signatures and the *emitted*
					// function arity for this module.
					//
					// Why
					// - `callSigByCallee` is derived from the parsed surface (and can be more complete),
					//   but the Stage3 typed environment may intentionally degrade or drop parameters for
					//   unsupported signatures.
					// - If we emit `let rec f () = ...` (arity 0) but keep call sites as `f a b`, OCaml
					//   fails with "applied to too many arguments".
					//
					// Rule
					// - When the callee is an unqualified in-module identifier and we have a recorded arity,
					//   collapse over-applications to bring-up poison (unless we know it is a rest-arg call).
					if (!isLocalCall && stage3HasArity(c, arityByIdentRaw) && args.length > stage3ArityFor(c, arityByIdentRaw)) {
						final parsedSigAcceptsCall = sig != null && (sig.hasRest || args.length <= sig.expected);
						if (!parsedSigAcceptsCall)
							return "(Obj.magic 0)";
					}

					var fullArgs = args.copy();
					final sourceAlreadyCarriesThis = exactCall != null || (fullArgs.length > 0 && switch (fullArgs[0]) {
						case EThis: true;
						case _: false;
					});
					final needsRecoveredQualifiedReceiver = sig != null && sig.needsReceiver && !receiverPreApplied && !sourceAlreadyCarriesThis
						&& fullArgs.length < sig.required && switch (callee) {
							case EField(obj, _) if (isTypePathExpr(obj)):
								true;
							case _:
								false;
						};
					if (needsRecoveredQualifiedReceiver) {
						// Bootstrap recovery can preserve an instance declaration behind a
						// type-qualified call such as `Type.method(a, b)`. Keep its missing
						// receiver in the receiver slot so source arguments still align with
						// their declared parameters and fail-closed diagnostics count only
						// source arguments.
						fullArgs.insert(0, ENull);
					}
					final forceImplicitThis = sig != null && sig.needsReceiver && !receiverPreApplied && switch (callee) {
						case EIdent(name): stage3HasThisBinding(tyByIdentRaw) && stage3HasArity(name,
								arityByIdentRaw) && (args.length + 1) == stage3ArityFor(name, arityByIdentRaw);
						case EField(EThis, name): stage3HasArity(name, arityByIdentRaw) && (args.length + 1) == stage3ArityFor(name, arityByIdentRaw);
						case _:
							false;
					};
					if (forceImplicitThis)
						fullArgs.insert(0, EThis);

					var firstRenderedParam = 0;
					var restSourceStart = fullArgs.length;
					if (sig != null) {
						final planned = TyCallArgumentPolicy.plan(sig, fullArgs.length, preAppliedReceiverCount, (sourceIndex, paramIndex) -> {
							final fillable = sig.paramFillable != null
								&& paramIndex >= 0
								&& paramIndex < sig.paramFillable.length
								&& sig.paramFillable[paramIndex];
							final hint = sig.paramTypeHints == null
								|| paramIndex < 0
								|| paramIndex >= sig.paramTypeHints.length ? "" : sig.paramTypeHints[paramIndex];
							return stage3CallArgumentCompatibility(fullArgs[sourceIndex], hint, fillable, tyByIdentRaw, callSigByCalleeRaw,
								staticImportByIdentRaw);
						});
						switch (planned) {
							case MissingRequired(paramIndex, paramName, _):
								final callName = stage3CallDiagnosticName(callee, c);
								throw stage3MissingCallArgumentDiagnostic(callName, sig, paramIndex, paramName);
							case Planned(plan):
								firstRenderedParam = plan.getFirstRenderedParam();
								restSourceStart = plan.getRestSourceStart();
								final sourceIndices = plan.getFixedSourceIndices();
								final aligned = new Array<HxExpr>();
								for (paramIndex in firstRenderedParam...sig.fixed) {
									final sourceIndex = sourceIndices[paramIndex];
									aligned.push(sourceIndex == null ? ENull : fullArgs[sourceIndex]);
								}
								if (!sig.hasRest) fullArgs = aligned; else {
									final restArgs = fullArgs.slice(restSourceStart);
									fullArgs = aligned;
									for (restArg in restArgs)
										fullArgs.push(restArg);
								}
						}
					}

					// Rest arguments become one array parameter after declaration-proven fixed
					// omissions and receiver accounting have been resolved.
					if (sig != null && sig.hasRest) {
						final fixedRenderedCount = sig.fixed - firstRenderedParam;
						final fixedArgs = fullArgs.slice(0, fixedRenderedCount);
						final restArgs = fullArgs.slice(fixedRenderedCount);
						final restCode = restArgs.length == 0 ? "HxBootArray.create ()" : ("HxBootArray.of_list ["
							+ restArgs.map(a -> exprToOcaml(a, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee))
								.join("; ") + "]");
						final argCodes = new Array<String>();
						for (argIndex in 0...fixedArgs.length)
							argCodes.push("(" + renderCallArgForSignature(fixedArgs[argIndex], firstRenderedParam + argIndex, sig) + ")");
						argCodes.push("(" + restCode + ")");
						c + " " + argCodes.join(" ");
					} else {
						final renderedArgs = new Array<String>();
						for (argIndex in 0...fullArgs.length) {
							final renderedArg = "(" + renderCallArgForSignature(fullArgs[argIndex], argIndex + firstRenderedParam, sig) + ")";
							renderedArgs.push(renderedArg);
						}
						if (isLocalCall) {
							final typedCall = currentTypedInitializer != null ? currentTypedInitializer.findCallableExpression(e) : currentTypedFunction == null ? null : currentTypedFunction.findCallableExpression(e);
							final supplied = [
								for (argument in fullArgs)
									currentTypedInitializer != null ? currentTypedInitializer.findCallArgument(argument) : currentTypedFunction == null ? null : currentTypedFunction.findCallArgument(argument)
							];
							final slots:backend.ocaml.Stage3OcamlLocalCallOmissions.SentinelSlots = {
								isEnumBox: type -> currentEnums != null && currentEnums.runtimeName(type) != null,
								referenceCarrier: type -> backend.ocaml.Stage3OcamlReferenceCarrier.select(type, currentClassStorage, ocamlTypeFromTy)
							};
							final localType = switch callee {
								case EIdent(name): exactFunctionLocalType(name);
								case _: null;
							};
							for (sentinel in backend.ocaml.Stage3OcamlLocalCallOmissions.omitted(localType, typedCall, supplied, slots))
								renderedArgs.push(sentinel);
						}
						final isHxAnonDynamicCall = c.indexOf("HxAnon.get") != -1 || c.indexOf("HxMethodDispatch.structural_field") != -1;
						final canonicalCallee = isLocalCall ? c : canonicalCallTargetForStage3(c, arityByIdentRaw);
						final isContextLoadFlattenedCall = canonicalCallee == "Haxe_macro_Context.load" && renderedArgs.length > 2;

						if (isContextLoadFlattenedCall || invokesModuleReturnedCallable) {
							// A nested call such as `factory()(args)` invokes the value returned by the
							// inner call. Its outer arguments must not be padded from the inner function's
							// signature. Some recovered Context.load calls are flattened into one call,
							// so keep that equivalent form on the same callable boundary.
							//
							// Cast by the observed outer arity. Zero-argument callables use OCaml's unit
							// argument, while positive arities use dynamic value carriers.
							final callable = isContextLoadFlattenedCall ? (c + " " + renderedArgs[0] + " " + renderedArgs[1]) : c;
							final tailArgs = isContextLoadFlattenedCall ? renderedArgs.slice(2) : renderedArgs;
							if (tailArgs.length == 0) {
								"(Obj.magic ((Obj.magic (" + callable + ") : unit -> Obj.t) ()))";
							} else if (tailArgs.length <= 5) {
								var fnTy = "Obj.t";
								for (_ in 0...tailArgs.length)
									fnTy = "Obj.t -> " + fnTy;
								final renderedCall = backend.ocaml.Stage3OcamlCallOrder.render({
									callee: "(Obj.magic (" + callable + ") : " + fnTy + ")",
									arguments: [for (argument in tailArgs) "Obj.repr " + argument],
									names: currentFunctionLocalOcamlNames
								});
								"(Obj.magic " + renderedCall + ")";
							} else {
								callable + " " + tailArgs.join(" ");
							}
						} else if (isHxAnonDynamicCall) {
							// Stage3 emit-runner hardening: dynamic-field call targets lowered through
							// `HxAnon.get` frequently trigger Warning 20 in OCaml when inference picks a
							// unit-arg closure shape and the call site supplies positional arguments.
							//
							// Emit explicit arity casts for common call arities so OCaml treats these
							// as intentional dynamic calls (matching Stage3 bring-up semantics) rather
							// than "ignored extra argument" over-application.
							//
							// A missing field reads as null; `require_callable` turns calling it into a
							// catchable Haxe exception instead of applying null as a function.
							final fieldName = switch (callee) {
								case EField(_, name): name;
								case _: "<computed>";
							};
							final guardedCallee = "(HxAnon.require_callable (" + c + ") " + escapeOcamlString(fieldName) + ")";
							// With a local naming owner the call goes through HxReflect.callMethod,
							// because the value may be a `Function` wrapper, which is a data block.
							if (renderedArgs.length <= 5 && currentFunctionLocalOcamlNames != null) {
								backend.ocaml.Stage3OcamlFunctionBoundary.dynamicCall(guardedCallee, renderedArgs, currentFunctionLocalOcamlNames);
							} else if (renderedArgs.length == 0) {
								"(Obj.magic ((Obj.magic (" + guardedCallee + ") : unit -> Obj.t) ()))";
							} else if (renderedArgs.length <= 5) {
								var fnTy = "Obj.t";
								for (_ in 0...renderedArgs.length)
									fnTy = "Obj.t -> " + fnTy;
								var renderedCall = "((Obj.magic (" + guardedCallee + ") : " + fnTy + ")";
								for (argCode in renderedArgs)
									renderedCall += " (Obj.repr " + argCode + ")";
								renderedCall += ")";
								"(Obj.magic " + renderedCall + ")";
							} else {
								guardedCallee + " " + renderedArgs.join(" ");
							}
						} else if (renderedArgs.length == 0) {
							var appendUnit = true;
							if (receiverPreApplied) {
								// `callee (this_)` is already a complete zero-argument instance call.
								appendUnit = false;
							} else {
								switch (callee) {
									case EIdent(name) if (!isLocalCall && stage3HasArity(name, arityByIdentRaw)):
										if (hasCurrentInstanceMethod(name)
											&& stage3HasThisBinding(tyByIdentRaw)
											&& stage3ArityFor(name, arityByIdentRaw) <= 1) {
											appendUnit = false;
										}
									case EField(EThis, name) if (stage3HasArity(name, arityByIdentRaw)):
										if (stage3ArityFor(name, arityByIdentRaw) <= 1) appendUnit = false;
									case _:
								}
							}
							final renderedCall = appendUnit ? (c + " ()") : c;
								(sig == null
									&& StringTools.startsWith(c, "Php_Global.")) ? "(Obj.magic (" + renderedCall + "))" : renderedCall;
						} else {
							final renderedCall = backend.ocaml.Stage3OcamlCallOrder.render({
								callee: c,
								arguments: renderedArgs,
								names: currentFunctionLocalOcamlNames
							});
							(sig == null
								&& StringTools.startsWith(c, "Php_Global.")) ? "(Obj.magic (" + renderedCall + "))" : renderedCall;
						}
					}
				}
			case EUnop(op, fixity, expr):
				HxUnaryOperatorTools.requireValidFixity(op, fixity);
				var renderedUnaryOperand = exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
					callSigByCallee);
				if (op == HxUnaryOperator.LogicalNot && stage3IsDynamicMemberCall(expr, tyByIdentRaw, callSigByCalleeRaw))
					renderedUnaryOperand = stage3DynamicCallBoolCarrier(renderedUnaryOperand);
				final dynamicUnary = backend.ocaml.OcamlDynamicOperatorLowering.unary(op, stage3IsDynamicExpr(expr, tyByIdentRaw, callSigByCalleeRaw),
					renderedUnaryOperand);
				if (dynamicUnary != null)
					return dynamicUnary;
				// Stage 3 expansion: support a tiny subset of unary ops so simple control-flow
				// fixtures can become non-trivial.
				//
				// Non-goal: correct numeric tower (Int vs Float) or full operator set.
				// If we can't emit safely, fall back to bring-up poison.
				if (op == HxUnaryOperator.Increment || op == HxUnaryOperator.Decrement) {
					switch (expr) {
						case EIdent(name) if (isMutableLocalRefIdent(name)):
							final carrier = stage3NullableNumericOperand(expr);
							final exact = exactFunctionLocalType(name);
							final kind = if (stage3IsInt64Expr(expr, tyByIdentRaw)) {
								EmitterNumericUpdate.EmitterNumericUpdateKind.Int64Step;
							} else if (carrier == backend.ocaml.Stage3OcamlNullablePrimitive.FLOAT
								|| (carrier == null
									&& exact != null
									&& TyAliasExpansion.reveal(exact).getSemanticKey() == "primitive:Float")) {
								EmitterNumericUpdate.EmitterNumericUpdateKind.FloatStep;
							} else {
								EmitterNumericUpdate.EmitterNumericUpdateKind.IntStep;
							};
							EmitterNumericUpdate.local({
								ident: requireOcamlFunctionLocalValueIdent(name),
								kind: kind,
								increment: op == HxUnaryOperator.Increment,
								postfix: fixity == HxUnaryFixity.Postfix,
								carrier: carrier
							});
						case _:
							"(Obj.magic 0)";
					}
				} else if (op == HxUnaryOperator.LogicalNot) {
					"(not (" + exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass) + "))";
				} else if (op == HxUnaryOperator.Negate) {
					switch (expr) {
						case _ if (stage3IsPositiveInfinityFieldExpr(expr)):
							"neg_infinity";
						case EField(EIdent("Math"), "POSITIVE_INFINITY"):
							"neg_infinity";
						case _:
							// Stage 3 bring-up: some upstream std constants are float-typed even when their
							// parsed shape isn't reliably inferred as `Float` yet.
							//
							// Keep unary minus type-correct for INF/NAN-style constants used in php boot code.
							final forceFloatUnop = stage3IsInfNanFieldExpr(expr) || switch (expr) {
								case EField(EIdent("Math"), "NaN" | "POSITIVE_INFINITY" | "NEGATIVE_INFINITY"):
									true;
								case _:
									false;
							};
							// Prefer float unary minus only when the operand is explicitly float-ish.
							//
							// Defaulting unknown expressions to float (`-.`) can break integer call sites
							// (e.g. `addSuccesses(-x)` where `x` is currently lowered through Obj.magic).
							final renderedExpr = exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
							// A nullable operand (`-s.charCodeAt(i)`) is read through the checked
							// unwrap, so a null raises instead of negating the sentinel's bits.
							final nullableOperand = stage3NullableNumericOperand(expr);
							final operandKey = stage3ExactPrimitiveKey(expr);
							if (nullableOperand == "primitive:Int") {
								"(HxInt.neg (" + backend.ocaml.Stage3OcamlNullablePrimitive.unwrap(nullableOperand, renderedExpr) + "))";
							} else if (nullableOperand == "primitive:Float") {
								"(-.(" + backend.ocaml.Stage3OcamlNullablePrimitive.unwrap(nullableOperand, renderedExpr) + "))";
							} else if (forceFloatUnop
								|| operandKey == "primitive:Float"
								|| stage3IsFloatExpr(expr, tyByIdentRaw, callSigByCalleeRaw, staticImportByIdentRaw)) {
								"(-.(" + renderedExpr + "))";
							} else if (stage3IsIntExpr(expr, tyByIdentRaw)) {
								"(HxInt.neg (" + renderedExpr + "))";
							} else {
								"(-(" + renderedExpr + "))";
							}
					}
				} else if (op == HxUnaryOperator.BitwiseNot) {
					"(HxInt.lognot (" + exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass) + "))";
				} else {
					"(Obj.magic 0)";
				}
			case EBinop(op, EThis, value) if (isAssignmentOpToken(op) && ownsThisAssignment()):
				"("
				+ abstractThisAssignment(op, value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
				+ "; "
				+ currentAbstractConstructor.read()
				+ ")";
			case EBinop(op, a, b):
				final equality = (op != "==" && op != "!=") ? null : currentTypedInitializer != null ? currentTypedInitializer.findEquality(e) : currentTypedFunction == null ? null : currentTypedFunction.findEquality(e);
				final bitwise = intBitwise(e);
				if (bitwise != null)
					return backend.ocaml.Stage3OcamlIntBitwise.render({
						facts: bitwise,
						left: exprToOcaml(a, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
						right: exprToOcaml(b, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
						names: currentFunctionLocalOcamlNames
					});
				if (equality != null
					&& currentCallables != null
					&& currentTypedInitializer == null
					&& currentTypedFunction != null
					&& (currentCallables.generics.isErased(currentTypedFunction, equality.leftType)
						|| currentCallables.generics.isErased(currentTypedFunction, equality.rightType))) {
					final left = exprToOcaml(a, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
					final right = exprToOcaml(b, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
					return currentCallables.generics.renderEquality({
						facts: equality,
						left: left,
						right: right,
						leftStable: stage3OperandIsStable(a),
						rightStable: stage3OperandIsStable(b),
						names: currentFunctionLocalOcamlNames
					});
				}
				if (equality != null
					&& currentClassStorage != null
					&& (currentClassStorage.usesIdentity(equality.leftType) || currentClassStorage.usesIdentity(equality.rightType))) {
					final left = exprToOcaml(a, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
					final right = exprToOcaml(b, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
					if (currentFunctionLocalOcamlNames == null)
						throw "object equality requires its exact local naming owner";
					return backend.ocaml.Stage3OcamlObjects.equality(op == "==", left, right, currentFunctionLocalOcamlNames);
				}
				// The typer's operand types decide the operator when they are complete;
				// the shape-based checks below remain only the fallback without a record.
				final recordedArithmetic = stage3Arithmetic(e);
				final sides = backend.ocaml.Stage3OcamlArithmeticOperands.sides(recordedArithmetic);
				final dynamicLeft = sides != null ? recordedArithmetic.leftType.isDynamic() : stage3IsDynamicExpr(a, tyByIdentRaw, callSigByCalleeRaw);
				final dynamicRight = sides != null ? recordedArithmetic.rightType.isDynamic() : stage3IsDynamicExpr(b, tyByIdentRaw, callSigByCalleeRaw);
				function dynamicCarrier(value:HxExpr, isDynamic:Bool):backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier {
					if (stage3IsBoolExpr(value, tyByIdentRaw, callSigByCalleeRaw))
						return backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ExactBool;
					return
						isDynamic ? backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.DynamicValue : backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ConcreteValue;
				}
				// The Dynamic helper rejects concrete operands without using their
				// rendered text. Do not traverse those subtrees for a discarded result:
				// repeating that work at each nested operator grows exponentially.
				// `&&`, `||`, and comparison with a Bool are Bool uses of a Dynamic call result.
				function dynamicOperand(value:HxExpr, other:HxExpr):String {
					final rendered = exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee);
					final booleanUse = op == "&&"
						|| op == "||"
						|| ((op == "==" || op == "!=") && stage3IsBoolExpr(other, tyByIdentRaw, callSigByCalleeRaw));
					return booleanUse
						&& stage3IsDynamicMemberCall(value, tyByIdentRaw, callSigByCalleeRaw) ? stage3DynamicCallBoolCarrier(rendered) : rendered;
				}
				final dynamicBinary = (dynamicLeft || dynamicRight) ? backend.ocaml.OcamlDynamicOperatorLowering.binary(op, dynamicCarrier(a, dynamicLeft),
					dynamicCarrier(b, dynamicRight), dynamicLeft, dynamicRight, dynamicOperand(a, b), dynamicOperand(b, a)) : null;
				if (dynamicBinary != null) {
					// A String-led Haxe addition stays String even when a Dynamic operand
					// selects runtime dispatch. Restore that concrete result before a
					// parent addition uses OCaml's typed string concatenation.
					if (op == "+" && (stage3IsStringExpr(a, tyByIdentRaw) || stage3IsStringExpr(b, tyByIdentRaw)))
						return "HxDynamic.toStdString (" + dynamicBinary + ")";
					// `boxed * 2` is a Float in Haxe: read the runtime result as the checked Float.
					if (recordedArithmetic != null
						&& !recordedArithmetic.resultType.isNullable()
						&& recordedArithmetic.resultType.getSemanticKey() == "primitive:Float")
						return "HxDynamic.floatValue (" + dynamicBinary + ")";
					return dynamicBinary;
				}
				if (op == "+"
					&& (sides != null ? sides.concatenates : stage3IsStringExpr(a, tyByIdentRaw) || stage3IsStringExpr(b, tyByIdentRaw))) {
					// Emit string concatenation before eager `la`/`rb` rendering; otherwise
					// `exprToOcamlForConcatStage3` renders both sides a second time, making
					// N-term `+` chains (such as `haxe.macro.Printer.printTypeDefinition`) O(2^N).
					return backend.ocaml.Stage3OcamlOrderedOperands.concat(exprToOcamlForConcatStage3(a, arityByIdent, tyByIdent, staticImportByIdent,
						currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
						exprToOcamlForConcatStage3(b, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
							callSigByCallee),
						stage3OperandIsStable(a), stage3OperandIsStable(b), currentFunctionLocalOcamlNames);
				}
				// Stage 3 expansion: support a small set of binary ops so `if` conditions can
				// become meaningful (avoid the earlier "everything is true" collapse).
				//
				// Important: this emitter does not have reliable type information yet, so we
				// intentionally only support operators that are unambiguous enough for our
				// bring-up fixtures (primarily `Int` + boolean comparisons).
				final la = exprToOcaml(a, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				final rb = exprToOcaml(b, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				// Nullable Int/Float locals carry Obj.t; arithmetic reads them through the
				// checked unwrap while equality keeps the carrier (see Stage3OcamlNullablePrimitive).
				final nullableLeft = stage3NullableNumericOperand(a);
				final nullableRight = stage3NullableNumericOperand(b);
				final laInt = nullableLeft == "primitive:Int" ? backend.ocaml.Stage3OcamlNullablePrimitive.unwrap(nullableLeft, la) : la;
				final rbInt = nullableRight == "primitive:Int" ? backend.ocaml.Stage3OcamlNullablePrimitive.unwrap(nullableRight, rb) : rb;
				final nullableEquality = (equality == null || (op != "==" && op != "!=")) ? null : backend.ocaml.Stage3OcamlNullablePrimitive.equality(equality,
					la, rb);
				// Integer arithmetic: a nullable operand is unwrapped only after both operands ran.
				function intArithmetic(binop:String):String {
					if (nullableLeft != "primitive:Int" && nullableRight != "primitive:Int")
						return intBinopCallStage3(binop, laInt, rbInt);
					return backend.ocaml.Stage3OcamlNullablePrimitive.orderedArithmetic({
						left: la,
						leftInner: nullableLeft,
						right: rb,
						rightInner: nullableRight,
						asFloat: false,
						names: currentFunctionLocalOcamlNames,
						body: (left, right) -> intBinopCallStage3(binop, left, right)
					});
				}
				function exprToOcamlAsFloat(e:HxExpr):String {
					// Best-effort numeric coercion: when Haxe mixes Int/Float, it promotes to Float.
					return switch (e) {
						case EInt(v):
							"float_of_int " + Std.string(v);
						case EUnop(op, fixity, inner) if (op == HxUnaryOperator.Negate && fixity == HxUnaryFixity.Prefix):
							// Promote negative int literals/expressions to float too.
							"(-.(" + exprToOcamlAsFloat(inner) + "))";
						case _ if (stage3NullableNumericOperand(e) != null):
							final inner = stage3NullableNumericOperand(e);
							final unwrapped = backend.ocaml.Stage3OcamlNullablePrimitive.unwrap(inner,
								exprToOcaml(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
							inner == "primitive:Int" ? "float_of_int (" + unwrapped + ")" : unwrapped;
						// An operand the typer recorded as Int is widened whatever its shape.
						case _ if (sides != null && ((e == a && sides.leftInt) || (e == b && sides.rightInt))):
							"float_of_int (" + exprToOcaml(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee) + ")";
						// The recorded Int type that selected Float arithmetic also selects the
						// widening, so `Std.int(x) + 1.5` and `s.indexOf(t) + 0.5` stay well typed.
						case _ if (stage3ExactPrimitiveKey(e) == "primitive:Int"):
							"float_of_int (" + exprToOcaml(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee) + ")";
						case _ if (isLocalCompoundValueOf(e, "primitive:Int")):
							"float_of_int (" + exprToOcaml(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee) + ")";
						case EIdent(name) if (stage3TyForIdent(name, tyByIdentRaw) == "Int"):
							"float_of_int " + ocamlReadValueIdent(name);
						case EField(_obj, "length"):
							"float_of_int (" + exprToOcaml(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee) + ")";
						// Int arithmetic such as `counter * 2` in `counter * 2 / 3` renders an OCaml int.
						case _ if (stage3IsIntExpr(e, tyByIdentRaw)):
							"float_of_int (" + exprToOcaml(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee) + ")";
						case _:
							exprToOcaml(e, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
					}
				}
				// Float arithmetic: operands run left to right, then a nullable one is unwrapped.
				function floatArithmetic(body:(String, String) -> String):String {
					if (nullableLeft == null && nullableRight == null)
						return backend.ocaml.Stage3OcamlOrderedOperands.apply(exprToOcamlAsFloat(a), exprToOcamlAsFloat(b), stage3OperandIsStable(a),
							stage3OperandIsStable(b), currentFunctionLocalOcamlNames, body);
					return backend.ocaml.Stage3OcamlNullablePrimitive.orderedArithmetic({
						left: nullableLeft != null ? la : exprToOcamlAsFloat(a),
						leftInner: nullableLeft,
						right: nullableRight != null ? rb : exprToOcamlAsFloat(b),
						rightInner: nullableRight,
						asFloat: true,
						names: currentFunctionLocalOcamlNames,
						body: body
					});
				}

				function coerceNullableBoolIdent(expr:HxExpr, rendered:String):String {
					return switch (expr) {
						case EIdent(name):
							if (!isMutableLocalRefIdent(name)) {
								rendered;
							} else {
								"(let __nullable_bool = Obj.repr (" + rendered +
								") in if __nullable_bool == HxRuntime.hx_null then false else HxRuntime.unbox_bool_or_obj __nullable_bool)";
							}
						case _:
							rendered;
					}
				}

				final portableAutoMetalizedRegion = isPortableAutoMetalizedRegionActive();
				final metalNumeric = isMetalProfileActive() || portableAutoMetalizedRegion;
				inline function exprToOcamlAsInt64(expr:HxExpr):String {
					final rendered = exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee);
					return stage3IsInt64Expr(expr, tyByIdentRaw) ? rendered : ("Haxe_Int64.ofInt (" + rendered + ")");
				}
				inline function int64DivModField(field:String):String {
					return "(Obj.magic (HxAnon.get (Obj.repr (Haxe_Int64.divMod (" + exprToOcamlAsInt64(a) + ") (" + exprToOcamlAsInt64(b) + "))) "
						+ escapeOcamlString(field) + "))";
				}
				inline function int64BinopCall(binop:String):String {
					final fn = switch (binop) {
						case "+":
							"add";
						case "-":
							"sub";
						case "*":
							"mul";
						case _:
							null;
					}
					return fn == null ? "(Obj.magic 0)" : ("Haxe_Int64." + fn + " (" + exprToOcamlAsInt64(a) + ") (" + exprToOcamlAsInt64(b) + ")");
				}
				// A local arithmetic compound assignment used as a value stores and produces
				// the update. Statement-position updates of supported locals also come here
				// (through `mutableAssignmentStmtToUnit`) and discard the value.
				switch a {
					case EIdent(name) if (isLocalCompoundValue(op, a)):
						final destination = exactFunctionLocalType(name);
						if (destination == null)
							throw "OCaml local compound assignment value requires an exact local type: " + name;
						final ident = requireOcamlFunctionLocalValueIdent(name);
						if (destination.isDynamic())
							return backend.ocaml.Stage3OcamlLocalCompoundValue.store(ident,
								backend.ocaml.Stage3OcamlLocalStorage.compound(requireLocalStorageWrite(name, b), op, la, rb, currentFunctionLocalOcamlNames),
								null, currentFunctionLocalOcamlNames);
						final carrier = backend.ocaml.Stage3OcamlNullablePrimitive.innerPrimitive(destination);
						final kind = backend.ocaml.Stage3OcamlLocalCompoundValue.kindOf(destination);
						if (kind == null)
							throw "unsupported OCaml local compound assignment value: " + op + " on " + destination.getDisplay();
						// Render the right operand in the local's representation; a nullable
						// right operand stays a carrier and is unwrapped after both operands ran.
						final right = switch kind {
							case FloatUpdate if (nullableRight == null
								&& !stage3IsFloatExpr(b, tyByIdentRaw, callSigByCalleeRaw, staticImportByIdentRaw)):
								stage3IsIntExpr(b, tyByIdentRaw) ? "float_of_int (" + rb + ")" : exprToOcamlAsFloat(b);
							case StringUpdate:
								localCompoundStringOperand(b, rb, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
									callSigByCallee);
							case _: rb;
						};
						return backend.ocaml.Stage3OcamlLocalCompoundValue.value({
							ident: ident,
							op: op,
							kind: kind,
							carrier: carrier,
							old: la,
							right: right,
							rightCarrier: kind == StringUpdate ? null : nullableRight,
							names: currentFunctionLocalOcamlNames
						});
					case _:
				}
				// A field typed Float (also `Cell<Float>.value:T`) stores an Int operand promoted;
				// a Null<Int> or Null<Float> value is unwrapped (and an Int promoted) from its carrier.
				function fieldStoredValue(target:HxExpr, rendered:String):String {
					final valueType = stage3ExactExprType(b);
					final fieldType = stage3FieldOccurrenceType(target);
					// A Null<Int> or Null<Float> value is unwrapped (and an Int promoted) from its
					// carrier; a Null<Float> field receives the nullable Float carrier.
					if (valueType != null
						&& (backend.ocaml.Stage3OcamlNullablePrimitive.innerPrimitive(valueType) != null
							|| backend.ocaml.Stage3OcamlNullablePrimitive.innerPrimitive(fieldType) == backend.ocaml.Stage3OcamlNullablePrimitive.FLOAT))
						return backend.ocaml.Stage3OcamlNumericWidening.toFloatDestination(valueType, fieldType, rendered);
					// An Int value (`h.nf = 4`) entering a Null<Float> field is boxed as a Float.
					if (backend.ocaml.Stage3OcamlNullablePrimitive.innerPrimitive(fieldType) == backend.ocaml.Stage3OcamlNullablePrimitive.FLOAT
						&& stage3IsIntExpr(b, tyByIdentRaw)
						&& !stage3IsFloatExpr(b, tyByIdentRaw, callSigByCalleeRaw, staticImportByIdentRaw))
						return backend.ocaml.Stage3OcamlNumericWidening.toFloatDestination(TyType.fromHintText("Int"), fieldType, rendered);
					return stage3FieldStoredValue(target, b, rendered, tyByIdentRaw, callSigByCalleeRaw, staticImportByIdentRaw);
				}
				function sideIsFloat(left:Bool):Bool {
					if (sides != null)
						return left ? sides.leftFloat : sides.rightFloat;
					final side = left ? a : b;
					return stage3IsFloatExpr(side, tyByIdentRaw, callSigByCalleeRaw, staticImportByIdentRaw)
						|| (left ? nullableLeft : nullableRight) == "primitive:Float"
							|| stage3ExactPrimitiveKey(side) == "primitive:Float";
				}
				function sideIsInt(left:Bool):Bool {
					if (sides != null)
						return left ? sides.leftInt : sides.rightInt;
					final side = left ? a : b;
					return stage3IsIntExpr(side, tyByIdentRaw)
						|| (left ? nullableLeft : nullableRight) == "primitive:Int" || stage3ExactPrimitiveKey(side) == "primitive:Int";
				}
				// A recorded operand type reaches the named error; only untyped operands keep the placeholder.
				function unclassifiedArithmetic():String {
					return backend.ocaml.Stage3OcamlArithmeticOperands.unclassified(stage3EmitLocation(), op,
						recordedArithmetic != null ? recordedArithmetic.leftType : stage3ExactExprType(a),
						recordedArithmetic != null ? recordedArithmetic.rightType : stage3ExactExprType(b));
				}
				switch (op) {
					case "=":
						switch (a) {
							case EIdent(name)
								if (stage3HasThisBinding(tyByIdentRaw)
									&& hasCurrentInstanceField(name)
									&& !stage3HasTyIdent(name, tyByIdentRaw)
									&& !isMutableLocalRefIdent(name)):
								final rhsCode = fieldStoredValue(a,
									exprToOcaml(b, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
								stage3ThisFieldAssign(name, rhsCode);
							case EField(obj, field):
								final objCode = exprToOcaml(obj, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
									callSigByCallee);
								final rhsCode = fieldStoredValue(a,
									exprToOcaml(b, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
								if (backend.ocaml.Stage3OcamlInt64Words.isWordField(stage3FieldOccurrence(a)))
									return backend.ocaml.Stage3OcamlInt64Words.write(field, objCode, rhsCode, currentFunctionLocalOcamlNames);
								"(let __hx_obj = ("
								+ objCode
								+ ") in let __hx_v = ("
								+ rhsCode
								+ ") in (HxAnon.set (Obj.repr __hx_obj) "
								+ escapeOcamlString(field)
								+ " (Obj.repr __hx_v); __hx_v))";
							// A local assignment used as a value, such as the `this = clamp(this)`
							// writeback of an inlined abstract increment, stores and yields its value.
							case EIdent(name) if (isMutableLocalRefIdent(name) && exactFunctionLocalType(name) != null):
								final rhsCode = exprToOcaml(b, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
									callSigByCallee);
								backend.ocaml.Stage3OcamlLocalStorage.assignValue(requireOcamlFunctionLocalValueIdent(name),
									localAssignmentStoredValue(name, exactFunctionLocalType(name).toString(), b, rhsCode, tyByIdentRaw),
									currentFunctionLocalOcamlNames);
							case _:
								"(Obj.magic 0)";
						}
					case "/":
						if (stage3IsInt64Expr(a, tyByIdentRaw) || stage3IsInt64Expr(b, tyByIdentRaw)) {
							int64DivModField("quotient");
						} else {
							// Bring-up compromise:
							// - When both sides look numeric (`Int`/`Float`), follow Haxe and emit float division.
							// - Otherwise, collapse to bring-up poison to avoid type errors for abstract/operator-
							//   overloaded cases (e.g. upstream Int64 tests).
							final aIsF = sideIsFloat(true);
							final bIsF = sideIsFloat(false);
							final aIsI = sideIsInt(true);
							final bIsI = sideIsInt(false);
							final hasKnownNumericSide = aIsF || bIsF || aIsI || bIsI;
							final allowMetalFallback = sides == null
								&& metalNumeric
								&& hasKnownNumericSide
								&& !stage3IsStringExpr(a, tyByIdentRaw)
								&& !stage3IsStringExpr(b, tyByIdentRaw);
							if (allowMetalFallback && portableAutoMetalizedRegion && !isMetalProfileActive())
								markPortableAutoMetalizedLoweringUse("numeric_division_fallback");
							final allowNumericDivision = (aIsF || bIsF) || (aIsI && bIsI) || allowMetalFallback;
							allowNumericDivision ? floatArithmetic((left, right) -> "((" + left + ") /. (" + right + "))") : unclassifiedArithmetic();
						}
					case "+" | "-" | "*" | "%":
						if (stage3IsInt64Expr(a, tyByIdentRaw) || stage3IsInt64Expr(b, tyByIdentRaw)) {
							switch (op) {
								case "+" | "-" | "*":
									int64BinopCall(op);
								case "%":
									int64DivModField("modulus");
								case _:
									"(Obj.magic 0)";
							}
						} else {
							// Best-effort numeric lowering:
							// - if both sides look like floats, use OCaml float operators,
							// - if both sides look like ints, use OCaml int operators,
							// - otherwise, collapse to bring-up poison to avoid type errors.
							final aIsF = sideIsFloat(true);
							final bIsF = sideIsFloat(false);
							final aIsI = sideIsInt(true);
							final bIsI = sideIsInt(false);
							final hasKnownNumericSide = aIsF || bIsF || aIsI || bIsI;
							// Portable lane parity: when one side is confidently numeric and the other side
							// is an expression the current heuristic cannot classify, prefer numeric lowering
							// over bring-up poison.
							//
							// This keeps hot-path arithmetic (`Int + call()`, `Int * call()`, `Int % call()`)
							// executable in portable mode while still rejecting obvious string concatenations.
							final allowNumericFallback = sides == null
								&& hasKnownNumericSide
								&& !stage3IsStringExpr(a, tyByIdentRaw)
								&& !stage3IsStringExpr(b, tyByIdentRaw);
							final canFloat = (op == "+" || op == "-" || op == "*" || op == "/");
							if (op == "%") {
								if (aIsF || bIsF) {
									floatArithmetic((left, right) -> "(mod_float (" + left + ") (" + right + "))");
								} else if (aIsI && bIsI) {
									intArithmetic("%");
								} else if (sides == null
									&& ((aIsI && stage3IsUnknownNumericIdent(b, tyByIdentRaw))
										|| (bIsI && stage3IsUnknownNumericIdent(a, tyByIdentRaw)))) {
									intArithmetic("%");
								} else if (allowNumericFallback) {
									intArithmetic("%");
								} else {
									unclassifiedArithmetic();
								}
							} else if ((aIsF || bIsF) && canFloat) {
								final fop = switch (op) {
									case "+": "+.";
									case "-": "-.";
									case "*": "*.";
									case "/": "/.";
									case _: op;
								}
								floatArithmetic((left, right) -> "((" + left + ") " + fop + " (" + right + "))");
							} else if (aIsI && bIsI) {
								intArithmetic(op);
							} else if (sides == null
								&& ((aIsI && stage3IsUnknownNumericIdent(b, tyByIdentRaw))
									|| (bIsI && stage3IsUnknownNumericIdent(a, tyByIdentRaw)))) {
								intArithmetic(op);
							} else if (allowNumericFallback) {
								intArithmetic(op);
							} else {
								unclassifiedArithmetic();
							}
						}
					// Equality operands also run left to right (OCaml applies `=` right to left).
					case "==" | "!=" if (nullableEquality != null):
						backend.ocaml.Stage3OcamlOrderedOperands.apply(la, rb, stage3OperandIsStable(a), stage3OperandIsStable(b),
							currentFunctionLocalOcamlNames, (left, right) -> backend.ocaml.Stage3OcamlNullablePrimitive.equality(equality, left, right));
					case "==" | "!=":
						final ocamlOp = op == "==" ? "=" : "<>";
						final isFloat = stage3IsFloatExpr(a, tyByIdentRaw, callSigByCalleeRaw, staticImportByIdentRaw)
							|| stage3IsFloatExpr(b, tyByIdentRaw, callSigByCalleeRaw, staticImportByIdentRaw);
						backend.ocaml.Stage3OcamlOrderedOperands.apply(isFloat ? exprToOcamlAsFloat(a) : la, isFloat ? exprToOcamlAsFloat(b) : rb,
							stage3OperandIsStable(a), stage3OperandIsStable(b), currentFunctionLocalOcamlNames,
							(left, right) -> "(("
								+ left
								+ ") "
								+ ocamlOp
								+ " ("
								+ right
								+ "))");
					case "<" | ">" | "<=" | ">=":
						// Nullable operands are unwrapped like arithmetic operands; a null raises
						// Null Access (upstream targets differ on ordering null, see the carrier module).
						if (sideIsFloat(true) || sideIsFloat(false)) {
							floatArithmetic((left, right) -> "((" + left + ") " + op + " (" + right + "))");
						} else if (nullableLeft == "primitive:Int" || nullableRight == "primitive:Int") {
							backend.ocaml.Stage3OcamlNullablePrimitive.orderedArithmetic({
								left: la,
								leftInner: nullableLeft,
								right: rb,
								rightInner: nullableRight,
								asFloat: false,
								names: currentFunctionLocalOcamlNames,
								body: (left, right) -> "((" + left + ") " + op + " (" + right + "))"
							});
						} else {
							backend.ocaml.Stage3OcamlOrderedOperands.apply(la, rb, stage3OperandIsStable(a), stage3OperandIsStable(b),
								currentFunctionLocalOcamlNames, (left, right) -> "(("
									+ left
									+ ") "
									+ op
									+ " ("
									+ right
									+ "))");
						}
					case "&&" | "||":
						final lhsBool = coerceNullableBoolIdent(a, la);
						final rhsBool = coerceNullableBoolIdent(b, rb);
						"((" + lhsBool + ") " + op + " (" + rhsBool + "))";
					case _:
						"(Obj.magic 0)";
				}
			case EUnsupported(_):
				// Stage 3 bring-up: avoid aborting emission when partial parsing produces
				// unsupported nodes inside a larger expression tree. The goal here is to
				// progress to the next missing semantic, not to be correct yet.
				"(Obj.magic 0)";
			case ETernary(cond, thenExpr, elseExpr):
				final condCode = conditionValue(cond,
					exprToOcaml(cond, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
				// Haxe `Std.parseInt` returns `Null<Int>`. In the OCaml runtime that is an
				// `Obj.t` sentinel-or-boxed-int, so integer fallback branches in ternaries must
				// be boxed too (e.g. `parts.length > 1 ? Std.parseInt(parts[1]) : 0`).
				if (stage3IsNullableIntExpr(thenExpr) || stage3IsNullableIntExpr(elseExpr)) {"(if ("
					+ condCode
					+ ") then ("
					+ exprToOcamlNullableIntStage3(thenExpr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee)
					+ ") else ("
					+ exprToOcamlNullableIntStage3(elseExpr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee)
					+ "))";
				} else {"(if ("
					+ condCode
					+ ") then ("
					+ exprToOcaml(thenExpr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ ") else ("
					+ exprToOcaml(elseExpr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
					+ "))";
				}
			case ESwitch(scrutinee, patterns, exprs):
				// Decide across compatible cases before accessing nested values.
				if (currentFunctionLocalOcamlNames == null || patterns == null || exprs == null || patterns.length != exprs.length)
					throw "OCaml switch expression requires aligned cases and its naming owner";
				final switchName = currentFunctionLocalOcamlNames.internalName("__hx_switch");
				final sw = exprToOcaml(scrutinee, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				final branches = new Array<String>();
				final mutablePatternNames = new Map<String, Bool>();
				if (patterns != null && exprs != null) {
					final count = patterns.length < exprs.length ? patterns.length : exprs.length;
					for (i in 0...count) {
						final idx = i;
						final pattern = patterns[idx];
						final branchExpr = exprs[idx];
						final localTy = extendPatternBindingTypes(tyByIdent, pattern);
						final assigned = new Map<String, Bool>();
						collectAssignedNamesInExprRec(branchExpr, assigned);
						final caseMutables = collectMutablePatternBindings(pattern, assigned, mutablePatternNames);
						final body = withPatternMutableRefs(caseMutables,
							() -> exprToOcaml(branchExpr, arityByIdent, localTy, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee));
						// Switch expressions can legitimately unify unrelated branch types in Haxe
						// (e.g. `case OpAdd: Int`, `case OpEq: Bool`), but OCaml requires a single
						// expression type for the whole `if ... then ... else ...` chain.
						//
						// Bring-up strategy: cast each branch to `Obj.t` to keep emission resilient.
						final bodyAsDynamic = "(Obj.magic (" + body + "))";
						final thenExpr = switch (pattern) {
							case _:
								bodyAsDynamic;
						};
						branches.push(thenExpr);
					}
				}
				final chain = backend.ocaml.Stage3OcamlPatternDecision.select({
					patterns: patterns,
					namedPattern: pattern ->
						currentTypedInitializer != null ? currentTypedInitializer.findNamedPattern(pattern) : currentTypedFunction == null ? null : currentTypedFunction.findNamedPattern(pattern),
					branches: branches,
					value: switchName,
					fallback: backendDialect.dynamicNullValue(),
					dialect: backendDialect,
					quote: escapeOcamlString,
					names: currentFunctionLocalOcamlNames,
					checkConstructor: (selected, arguments) -> if (currentEnums != null) currentEnums.requireBindable(selected, arguments),
					bindValue: currentEnums == null ? null : (type, value) -> currentEnums.bindingValue(type, value, ocamlTypeFromTy),
					mutable: name -> currentMutableLocalRefNames.indexOf(name) >= 0 || mutablePatternNames.get(name) == true});
				"(let " + switchName + " = (" + sw + ") in " + chain + ")";
			case ESwitchRaw(_raw):
				// Stage 3 bring-up: preserve switch shape during parsing/typing, but do not attempt to
				// lower it in the bootstrap emitter yet.
				"(Obj.magic 0)";
			case EAnon(_, _):
				if (currentFunctionLocalOcamlNames == null || (currentTypedFunction == null && currentTypedInitializer == null))
					throw "object literal requires its exact executable projection";
				final aggregate = currentTypedFunction != null ? currentTypedFunction.requireAggregate(e) : currentTypedInitializer.requireAggregate(e);
				backend.ocaml.Stage3OcamlObjects.literal(aggregate,
					value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
					currentFunctionLocalOcamlNames, escapeOcamlString, castTarget);
			case EArrayDecl(_) if (stage3MapLiteral(e) != null):
				backend.ocaml.Stage3OcamlMapCalls.renderLiteral(stage3MapLiteral(e),
					value -> exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
					currentFunctionLocalOcamlNames);
			case EArrayDecl(values):
				// Portable arrays use HxArray through the bootstrap naming adapter.
				if (isMetalProfileActive()) {
					if (values == null || values.length == 0) {
						"HxBootArray.of_list []";
					} else {
						var expectedCategory:Null<String> = null;
						final elems = new Array<String>();
						for (valueExpr in values) {
							final category = stage3MetalArrayLiteralCategory(valueExpr, tyByIdentRaw);
							if (category.length == 0) {
								throw "stage3 emitter: metal profile unsupported semantics: array literals must use concrete element categories (string|int|float|bool)";
							}
							if (expectedCategory == null) {
								expectedCategory = category;
							} else if (expectedCategory != category) {
								throw "stage3 emitter: metal profile unsupported semantics: mixed-type array literals are not allowed";
							}
							elems.push(exprToOcaml(valueExpr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass));
						}
						"HxBootArray.of_list [" + elems.join("; ") + "]";
					}
				} else {
					if (currentFunctionLocalOcamlNames == null || (currentTypedFunction == null && currentTypedInitializer == null))
						throw "array literal requires its exact executable projection";
					final aggregate = currentTypedFunction != null ? currentTypedFunction.requireAggregate(e) : currentTypedInitializer.requireAggregate(e);
					final boolElements = aggregate.getType().getTypeArguments().length == 1
						&& aggregate.getType().getTypeArguments()[0].getSemanticKey() == "primitive:Bool";
					backend.ocaml.Stage3OcamlArrays.literal(aggregate, value -> {
						final element = exprToOcaml(value, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
							callSigByCallee);
						return boolElements ? stage3DynamicCallTypedBool(value, element, tyByIdentRaw, callSigByCalleeRaw) : element;
					}, currentFunctionLocalOcamlNames);
				}
			case EArrayAccess(arr, idx):
				// Stage 3 bring-up: Haxe `obj[key]` is used both for array indexing and dynamic
				// string-key lookups (notably in upstream php boot helpers).
				//
				// Route obvious string-key access through `HxAnon.get`; keep numeric/other
				// indexing on the array shim.
				if (stage3IsStringExpr(idx, tyByIdentRaw)) {if (isMetalProfileActive()) {
					throw "stage3 emitter: metal profile unsupported semantics: string-key indexing is not supported";
				}
					"(Obj.magic (HxAnon.get ("
					+ exprToOcaml(arr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
					+ ") ("
					+ exprToOcaml(idx, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass)
					+ ")))";
				} else {final arrCode = exprToOcaml(arr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass);
					// A nullable Int index local is unwrapped like an arithmetic operand (null raises Null Access).
					final idxCode = backend.ocaml.Stage3OcamlNullablePrimitive.intValue(switch (idx) {
						case EIdent(name): exactFunctionLocalType(name);
						case _: null;
					},
						exprToOcaml(idx, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass));
					// Bind the receiver once before the dynamic array cast. This keeps placeholder
					// receivers like `(Obj.magic 0)` from being re-inferred as `Obj.t` arguments.
					"(let __hx_arr_obj = Obj.repr ("
					+ arrCode
					+ ") in HxBootArray.get ((Obj.obj __hx_arr_obj : _ HxBootArray.t)) ("
					+ idxCode
					+ "))";
				}
			case ERange(_start, _end):
				// Bring-up: ranges are emitted only as iterables in `for-in` lowering. If we see
				// a range in expression position, collapse to poison.
				"(Obj.magic 0)";
			case ECast(expr, hint) | ECheckType(expr, hint):
				// Wrappers retain call contracts even when the source exists only in memory.
				final occurrence = currentTypedInitializer != null ? currentTypedInitializer.findCast(e) : currentTypedFunction == null ? null : currentTypedFunction.findCast(e);
				final value = exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee,
					occurrence == null
					|| occurrence.isAnnotation() ? null : occurrence.getTargetType());
				// A selected operand conversion already produced the annotation's
				// destination. Keep its existing native view without wrapping it twice,
				// but still convert nullable-primitive / Int->Float check-type annotations
				// such as `(0.0 : Null<Float>)` or `(2 : Null<Int>)` into their OCaml carrier.
				if (occurrence != null && occurrence.isAnnotation()) {
					if (occurrence.getSourceType().getSemanticKey() == occurrence.getTargetType().getSemanticKey())
						return value;
					final adapted = backend.ocaml.Stage3OcamlNullablePrimitive.annotation(occurrence.getSourceType(), occurrence.getTargetType(), value);
					if (adapted != null)
						return adapted;
				}
				// An unchecked `cast fn` whose destination is `haxe.Constraints.Function`
				// (such as `Reflect.callMethod(null, cast callback, [])`) must wrap the
				// typed closure in `HxReflect.functionValue` before entering Dynamic call paths.
				if (occurrence != null
					&& occurrence.isUnchecked()
					&& TyFunctionConstraint.isFunctionConstraint(occurrence.getTargetType())
					&& TyFunctionConstraint.isFunctionValue(occurrence.getSourceType())) {
					final adapted = backend.ocaml.Stage3OcamlFunctionBoundary.adapt(occurrence.getSourceType(), value, currentFunctionLocalOcamlNames);
					if (adapted != null) {
						if (currentClassStorage != null)
							currentClassStorage.adaptedFunctionArguments.push(e);
						return adapted;
					}
				}
				// A hint-free `cast value` names no destination in its syntax; typing
				// selected one from the surrounding context, as in `(cast value : String)`.
				final stringCast = occurrence != null
					&& occurrence.isUnchecked() ? backend.ocaml.OcamlExplicitStringCast.renderType(occurrence.getTargetType(),
						value) : backend.ocaml.OcamlExplicitStringCast.render(hint, value);
				stringCast == null ? value : stringCast;
			case EParenthesized(inner, _):
				"(" + exprToOcaml(inner, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee) + ")";
			case EUntyped(expr):
				final value = exprToOcaml(expr, arityByIdent, tyByIdent, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				final occurrence = currentTypedInitializer != null ? currentTypedInitializer.findUntyped(e) : currentTypedFunction == null ? null : currentTypedFunction.findUntyped(e);
				backend.ocaml.Stage3OcamlValueConversion.untypedValue(occurrence, value, currentFunctionLocalOcamlNames);
		}
	}

	static function returnExprToOcaml<TArity, TTy, TStaticImports, TModuleMap, TCallSigs>(expr:HxExpr, allowedValueIdents:Map<String, Bool>,
			?expectedReturnType:TyType, ?arityByIdent:TArity, ?tyByIdent:TTy, ?staticImportByIdent:TStaticImports, ?currentPackagePath:String,
			?moduleNameByPkgAndClass:TModuleMap, ?callSigByCallee:TCallSigs):String {
		final emissionTyByIdent:Map<String, TyType> = new Map();
		final tyByIdentRaw:Null<Map<String, TyType>> = cast tyByIdent;
		final arityByIdentRaw:Null<Map<String, Int>> = cast arityByIdent;
		final staticImportByIdentRaw:Null<Map<String, String>> = cast staticImportByIdent;
		final moduleNameByPkgAndClassRaw:Null<Map<String, String>> = cast moduleNameByPkgAndClass;
		final callSigByCalleeRaw:Null<Map<String, EmitterCallSig>> = cast callSigByCallee;
		final tyKeys:Null<Iterator<String>> = tyByIdentRaw == null ? null : tyByIdentRaw.keys();
		if (tyKeys != null)
			for (name in tyKeys) {
				final ty = tyByIdentRaw.get(name);
				if (ty != null)
					emissionTyByIdent.set(name, ty);
			}
		final allowedKeys:Null<Iterator<String>> = allowedValueIdents == null ? null : allowedValueIdents.keys();
		if (allowedKeys != null)
			for (name in allowedKeys)
				if (allowedValueIdents.get(name) == true && emissionTyByIdent.get(name) == null)
					emissionTyByIdent.set(name, TyType.unknown());
		final emissionTyByIdentRaw = emissionTyByIdent;

		inline function resolveTyIdentName(name:String):String {
			if (emissionTyByIdentRaw.get(name) != null)
				return name;
			final lowered = ocamlValueIdent(name);
			return lowered != name && emissionTyByIdentRaw.get(lowered) != null ? lowered : name;
		}

		inline function hasTyIdent(name:String):Bool {
			return emissionTyByIdentRaw.get(resolveTyIdentName(name)) != null;
		}

		inline function hasThisBinding():Bool {
			return hasTyIdent("this") || hasTyIdent("this_");
		}

		inline function hasStaticImport(name:String):Bool {
			return mapGetRaw(staticImportByIdentRaw, name) != null;
		}

		function tyForIdent(name:String):String {
			final exact = exactFunctionLocalType(name);
			if (exact != null)
				return exact.toString();
			final t = emissionTyByIdentRaw.get(resolveTyIdentName(name));
			final ts = t == null ? "" : t.toString();
			final shouldUseLocalHint = t == null || ts.length == 0 || ts == "Dynamic" || ts == "Unknown" || ts == "Array";
			if (shouldUseLocalHint) {
				final localHints:Null<Map<String, TyType>> = cast currentFunctionLocalTypeHints;
				if (localHints != null) {
					final hinted = localHints.get(name);
					if (hinted != null) {
						final hintedS = hinted.toString();
						if (hintedS.length > 0 && hintedS != "Dynamic" && hintedS != "Unknown" && hintedS != "Array")
							return hintedS;
					}
					final lowered = ocamlValueIdent(name);
					if (lowered != name) {
						final loweredHint = localHints.get(lowered);
						if (loweredHint != null) {
							final loweredHintS = loweredHint.toString();
							if (loweredHintS.length > 0 && loweredHintS != "Dynamic" && loweredHintS != "Unknown" && loweredHintS != "Array")
								return loweredHintS;
						}
					}
				}
			}
			return ts;
		}

		// Stage 3 bring-up: if we couldn't parse/type an expression, keep compilation moving.
		//
		// `Obj.magic` is a deliberate bootstrap escape hatch:
		// - it typechecks against any return annotation, which helps us progress through
		//   upstream-shaped code without having to implement full typing/emission yet.
		// - it is *not* semantically correct; it is only for bring-up.
		function hasBringupPoison(e:HxExpr):Bool {
			// A typed static field write is rendered by its storage owner or fails at emit time.
			if (stage3StaticFieldWriteParts(e) != null)
				return false;
			if (TypedRuntimeTypeSource.isMarker(e)) {
				if (currentRuntimeTypes == null)
					throw "OCaml runtime type validation requires its exact program plan";
				final value = currentRuntimeTypes.checkedValue(e, currentTypedFunction, currentTypedInitializer);
				return value != null && hasBringupPoison(value);
			}
			final construction = exactConstructor(e);
			if (construction != null
				&& currentClassStorage != null
				&& (currentClassStorage.ownsConstruction(construction) || currentClassStorage.abstracts.ownsConstruction(construction))) {
				for (argument in currentClassStorage.argumentValues(construction))
					if (hasBringupPoison(argument))
						return true;
				return false;
			}
			if (construction != null)
				requireNoUnownedAbstractConstruction(construction);
			// A standard map allocation has no operands and renders its runtime table.
			if (construction != null
				&& !construction.getIsSuperCall()
				&& backend.ocaml.Stage3OcamlMapCalls.renderConstruction(construction.getConstructedType(), construction.getArguments().length) != null)
				return false;
			// `new EReg(pattern, flags)` renders the runtime constructor.
			if (construction != null && stage3ERegConstruction(e) != null) {
				for (argument in construction.getArguments())
					if (hasBringupPoison(argument))
						return true;
				return false;
			}
			final indexedAccess = arrayAccess(e);
			if (!isMetalProfileActive() && indexedAccess != null && backend.ocaml.Stage3OcamlArrays.supportsAccess(indexedAccess)) {
				// The typed renderer owns this operation; retain unsupported-operand checks
				// without replacing supported mutations with a bootstrap placeholder.
				return hasBringupPoison(indexedAccess.receiver)
					|| hasBringupPoison(indexedAccess.index)
					|| (indexedAccess.value != null && hasBringupPoison(indexedAccess.value));
			}
			final enumCall = TypedExactEnumConstructorSource.decode(e);
			if (enumCall != null) {
				for (argument in enumCall.arguments)
					if (hasBringupPoison(argument))
						throw "OCaml enum constructor has an unsupported argument expression";
				return false;
			}
			switch (e) {
				case EDiscardThen(effect, continuation):
					return hasBringupPoison(effect) || hasBringupPoison(continuation);
				case _:
			}
			final staticCall = TypedExactStaticCallSource.decode(e);
			if (staticCall != null)
				return hasBringupPoison(TypedExactStaticCallSource.ordinaryCall(staticCall));
			final exactCall = TypedExactCallSource.decodeInstance(e);
			if (exactCall != null) {
				// `super.method()` is a direct call on this instance; Stage3OcamlVirtualCalls selects it.
				if (!(exactCall.receiver.match(ESuper) && hasThisBinding()) && hasBringupPoison(exactCall.receiver))
					return true;
				for (argument in exactCall.arguments)
					if (hasBringupPoison(argument))
						return true;
				return false;
			}
			return switch (e) {
				case EUnsupported(_):
					true;
				case ENull:
					// `null` is representable as a runtime sentinel in the Stage3 bootstrap output.
					false;
				case EEnumValue(_):
					false;
				case EThis:
					// Instance context only: static functions still collapse `this` to poison.
					!hasThisBinding();
				case ESuper:
					// Supported super calls are selected above. Other uses reach the
					// named emit error instead of collapsing to a placeholder.
					!hasThisBinding();
				case ENew(typePath, args):
					// Stage 3 bring-up: allow a tiny subset of allocations that we can lower
					// deterministically in `exprToOcaml`.
					//
					// Important
					// - `returnExprToOcaml` collapses *any* poisoned subtree to `(Obj.magic 0)`.
					// - If we add an allocation special-case in `exprToOcaml`, it must also be
					//   whitelisted here or the special-case will never run.
					switch (isStage3StdArrayCtorTypePath(typePath)) {
						case true:
							// `new Array()` is used heavily by upstream orchestration code.
							args.length == 0 ? false : true;
						case false:
							// Allow process spawning so RunCi can execute subcommands.
							if ((typePath == "sys.io.Process" || typePath == "sys.io.Process.Process") && args.length == 2) {
								hasBringupPoison(args[0])
								|| hasBringupPoison(args[1]);
							} else if ((typePath == "sys.io.Process" || typePath == "sys.io.Process.Process") && args.length != 2) {
								true;
							} else if (currentInstanceFieldsFor(typePath) == null) {
								true;
							} else {
								var poisoned = false;
								for (a in args) {
									if (hasBringupPoison(a)) {
										poisoned = true;
										break;
									}
								}
								poisoned;
							}
					}
				case EUnop(op, fixity, inner):
					HxUnaryOperatorTools.requireValidFixity(op, fixity);
					// Stage 3: allow a tiny subset of unary operators in return positions so bring-up
					// programs can become incrementally more semantic.
					hasBringupPoison(inner);
				case EBinop(op, EThis, value) if (isAssignmentOpToken(op) && currentAbstractConstructor != null):
					// The abstract constructor's `this` slot owns this write (see abstractThisAssignment).
					hasBringupPoison(value);
				case EBinop(op, a, b):
					// Stage 3: allow a curated subset of operators in return positions.
					switch (op) {
						case "=":
							switch (a) {
								case EField(obj, _): hasBringupPoison(obj) || hasBringupPoison(b);
								// `exprToOcaml` stores a value-position write to a typed mutable local.
								case EIdent(name) if (isMutableLocalRefIdent(name) && exactFunctionLocalType(name) != null):
									hasBringupPoison(b);
								case EIdent(_):
									// A lowered expression can write an implicit receiver field.
									// Require its exact storage declaration before admitting the write.
									final selected = currentTypedInitializer != null ? currentTypedInitializer.findField(a) : currentTypedFunction == null ? null : currentTypedFunction.findField(a);
									selected == null
									|| selected.getReceiver() != ImplicitOwner
									|| selected.getField().getIsStatic()
									|| selected.getField().getIsFinal()
									|| !selected.getField().getHasStorage() // Inside a property's own accessor, typing marks the write as
										// physical storage access (`@:isVar`), not a setter call.
									|| (selected.getField().getPropertySet() != ""
										&& selected.getField().getPropertySet() != "default"
										&& !selected.getHasPropertyStorageAccess())
									|| hasBringupPoison(b);
								case _:
									true;
							}
						case "==" | "!=" | "<" | ">" | "<=" | ">=" | "&&" | "||" | "+" | "-" | "*" | "/" | "%": hasBringupPoison(a) || hasBringupPoison(b);
						case "&" | "|" | "^" | "<<" | ">>" | ">>>"
							if (intBitwise(e) != null
								|| stage3IsDynamicExpr(a, emissionTyByIdent, callSigByCalleeRaw)
								|| stage3IsDynamicExpr(b, emissionTyByIdent, callSigByCalleeRaw)): // Checked Int or Dynamic operations own these results.
							// Do not replace a supported operation with a bootstrap placeholder.
							hasBringupPoison(a)
							|| hasBringupPoison(b);
						case _ if (isLocalCompoundValue(op, a)):
							// `exprToOcaml` emits the local update and its value, or fails at emit time.
							hasBringupPoison(b);
						case _:
							true;
					}
				case EIdent(name):
					// Stage 3 only models params and module names. Any other value identifier is
					// likely a local/field/helper we can't represent correctly yet.
					if (isUpperStart(name)) {
						false;
					} else if (name == "trace") {
						// Bootstrap convenience: allow emitting `trace(...)` in full-body mode so we can
						// observe that generated OCaml actually executes.
						false;
					} else if (hasTyIdent(name)) {
						// Parameters and bound locals are safe to reference.
						false;
					} else if (isMutableLocalRefIdent(name)) {
						// Reassigned locals are wrapped as `ref`s during statement lowering. They remain
						// valid bound values even when the best-effort type context misses a later read.
						false;
					} else if (hasThisBinding() && hasCurrentInstanceField(name)) {
						// Unqualified instance fields are valid inside instance methods. Stage3 lowers
						// them through the current `HxAnon` receiver rather than OCaml locals.
						false;
					} else if (allowedValueIdents != null && allowedValueIdents.get(name) == true) {
						false;
					} else if (hasStaticImport(name)) {
						// Stage 3 bring-up: support `import Foo.Bar.*` (static wildcard imports) by allowing
						// the identifier to survive poison detection. The actual qualification happens in
						// `exprToOcaml`.
						false;
					} else {
						true;
					}
				case EField(obj, _field):
					// Stage 3 bring-up: treat `<type path>.field` as non-poison.
					//
					// Why
					// - Fully-qualified type paths like `a.b.Util.hello()` appear frequently in upstream code.
					// - The emitter can lower these deterministically to OCaml module accesses.
					//
					// Without this exception, the poison detector sees the leading package identifier (`a`)
					// as an unbound value ident and collapses the whole call to `Obj.magic 0`, which can
					// segfault at runtime once forced into a concrete OCaml type (e.g. `print_endline`).
					final parts = tryExtractTypePathPartsFromExpr(obj);
					(parts != null && parts.length > 0 && isUpperStart(parts[parts.length - 1])) ? false : hasBringupPoison(obj);
				case ESwitch(scrutinee, _patterns, exprs):
					if (hasBringupPoison(scrutinee)) {
						true;
					} else if (exprs == null) {
						false;
					} else {
						// Stage 3 bring-up: do not collapse an entire switch expression just because one
						// case body contains unsupported sub-expressions.
						//
						// Why
						// - Upstream harness code often has "fast path" switch cases we can execute
						//   (e.g. `case null: [Macro];`) alongside cases that exercise unsupported
						//   syntax (e.g. array comprehensions).
						// - If we poison the entire switch, we lose the fast path and bring-up stalls.
						//
						// Rule
						// - If *all* case bodies are poison, treat the switch as poison.
						// - Otherwise, allow emission and let unsupported cases degrade to `(Obj.magic 0)`
						//   at their expression sites.
						var allPoison = true;
						for (branchExpr in exprs) {
							if (!hasBringupPoison(branchExpr)) {
								allPoison = false;
								break;
							}
						}
						allPoison;
					}
				// Stage 3 bring-up: allow the controlled OCaml escape hatch in expression positions.
				//
				// Why
				// - Bring-up server binaries (macro host, display server) need small bits of native
				//   OCaml I/O and looping semantics before Stage3 models the full Haxe runtime.
				// - We lower `untyped __ocaml__("<ocaml expr>")` directly in `exprToOcaml`, but
				//   `returnExprToOcaml` must also treat the call as non-poison so it isn't collapsed
				//   to `(Obj.magic 0)` in statement positions.
				//
				// Safety
				// - This only whitelists the exact `__ocaml__("<string literal>")` shape.
				case ECall(EIdent("__ocaml__"), [arg]) if (constFoldString(arg) != null):
					false;
				// These exact private shapes are produced by typed-body projection and
				// consumed by `tryExprToOcamlStage3LambdaTryIntrinsic`. Treating their
				// compiler-owned names as unbound user calls would replace a fully typed
				// try expression before that intrinsic can validate and lower it.
				case ECall(EIdent("__hxhx_try"), [ELambda(tryArguments, _), EArrayDecl(_), _]) if (tryArguments.length == 0):
					false;
				case ECall(EIdent("__hxhx_throw"), [value]):
					hasBringupPoison(value);
				case ECall(callee, args):
					if (hasBringupPoison(callee))
						return true;
					for (a in args)
						if (hasBringupPoison(a))
							return true;
					false;
				case EArrayDecl(_) if (stage3MapLiteral(e) != null):
					// Map literal entries are arrow pairs; their keys and values are the operands.
					for (entry in stage3MapLiteral(e).getMapEntries())
						if (hasBringupPoison(entry.key) || hasBringupPoison(entry.value))
							return true;
					false;
				case EArrayDecl(values):
					for (v in values)
						if (hasBringupPoison(v))
							return true;
					false;
				case EArrayComprehension(_name, iterable, _guardExpr, _yieldExpr):
					// Stage 3 bring-up: don't poison the whole comprehension just because the yield
					// expression mentions the binder name (which is introduced by the comprehension).
					//
					// The expression emitter models this binder when lowering `EArrayComprehension`
					// itself, so collapsing here is overly aggressive and turns valid comprehensions
					// into `(Obj.magic 0)`.
					hasBringupPoison(iterable);
				case EArrayAccess(arr, idx): hasBringupPoison(arr) || hasBringupPoison(idx);
				case ECast(expr, _hint) | ECheckType(expr, _hint):
					hasBringupPoison(expr);
				case EParenthesized(expr, _) | EUntyped(expr):
					hasBringupPoison(expr);
				case _:
					false;
			}
		}

		// If the expression tree contains unsupported/null nodes anywhere, don't attempt partial OCaml
		// emission: it tends to produce unbound identifiers (we are not modeling locals/blocks yet).
		// Collapse to the bootstrap escape hatch instead.
		if (hasBringupPoison(expr))
			return "(Obj.magic 0)";

		// Dynamic/nullable return expressions often lower to OCaml values with unrelated
		// branch shapes. Cast ternary branches before OCaml infers the conditional type.
		if (expectedReturnType != null && stage3ReturnTypeNeedsObjBranches(expectedReturnType)) {
			switch (expr) {
				case ETernary(cond, thenExpr, elseExpr):
					final condCode = conditionValue(cond,
						exprToOcaml(cond, arityByIdentRaw, emissionTyByIdent, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
							callSigByCalleeRaw));
					function objBranch(e:HxExpr):String {
						return "(Obj.magic ("
							+ exprToOcaml(e, arityByIdentRaw, emissionTyByIdent, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
								callSigByCalleeRaw)
							+ "))";
					}
					return "(if (" + condCode + ") then (" + objBranch(thenExpr) + ") else (" + objBranch(elseExpr) + "))";
				case _:
			}
		}

		// Stubbed non-root modules return their first expression directly instead of
		// using the statement-return exception path. Preserve the same reviewed
		// Dynamic carrier conversion at both boundaries so a concrete Int, Float, or
		// String result is represented as Obj.t exactly once.
		if (expectedReturnType != null && backend.ocaml.OcamlDynamicOperatorLowering.isDynamicTypeHint(expectedReturnType.toString())) {
			final rendered = exprToOcaml(expr, arityByIdentRaw, emissionTyByIdent, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
				callSigByCalleeRaw);
			final carrier = stage3DynamicArgumentCarrier(expr, emissionTyByIdent, callSigByCalleeRaw);
			return backend.ocaml.OcamlDynamicOperatorLowering.callArgument("Dynamic", carrier, rendered);
		}

		// Stage 3 bring-up: numeric coercions based on the declared return type.
		//
		// Why
		// - Upstream stdlib contains methods like `processEvents():Float` that `return -1;`.
		// - In Haxe, `Int` literals coerce to `Float` in a `Float` context.
		// - Our bootstrap emitter doesn't do full expression typing, so we add a small,
		//   explicit coercion rule to keep OCaml typechecking.
		if (expectedReturnType != null && expectedReturnType.toString() == "Float") {
			function asFloatValue(e:HxExpr):String {
				return switch (e) {
					case EInt(v):
						"float_of_int " + Std.string(v);
					case EIdent(_) | EField(_, _) if (stage3ExactPrimitiveKey(e) == "primitive:Int"):
						"float_of_int (" + exprToOcaml(e, arityByIdentRaw, emissionTyByIdent, staticImportByIdentRaw, currentPackagePath,
							moduleNameByPkgAndClassRaw, callSigByCalleeRaw) + ")";
					case EIdent(name) if (tyForIdent(name) == "Int"):
						"float_of_int " + ocamlReadValueIdent(name);
					case EField(_, field) if (field == "iNF" || field == "INF" || field == "inf" || field == "nAN" || field == "NAN" || field == "NaN"):
						"(Obj.magic (" + exprToOcaml(e, arityByIdentRaw, emissionTyByIdent, staticImportByIdentRaw, currentPackagePath,
							moduleNameByPkgAndClassRaw, callSigByCalleeRaw) + ") : float)";
					case _:
						exprToOcaml(e, arityByIdentRaw, emissionTyByIdent, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
							callSigByCalleeRaw);
				}
			}
			return switch (expr) {
				case EInt(_):
					asFloatValue(expr);
				case EUnop(op, fixity, inner) if (op == HxUnaryOperator.Negate && fixity == HxUnaryFixity.Prefix):
					"(-.(" + asFloatValue(inner) + "))";
				case _:
					exprToOcaml(expr, arityByIdentRaw, emissionTyByIdent, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
						callSigByCalleeRaw);
			}
		}

		return exprToOcaml(expr, arityByIdentRaw, emissionTyByIdent, staticImportByIdentRaw, currentPackagePath, moduleNameByPkgAndClassRaw,
			callSigByCalleeRaw);
	}

	static inline function isAssignmentOpToken(op:String):Bool {
		return switch (op) {
			case "=" | "+=" | "-=" | "*=" | "/=" | "%=" | "<<=" | ">>=" | ">>>=" | "&=" | "|=" | "^=":
				true;
			case _:
				false;
		};
	}

	static function collectAssignedNamesInExprRec(e:HxExpr, out:Map<String, Bool>):Void {
		if (e == null)
			return;
		switch (e) {
			// Projected names identify bindings, so a shadowing local cannot mark its
			// outer namesake. A write in an escaping closure still needs shared storage.
			case ELambda(_, body):
				collectAssignedNamesInExprRec(body, out);
			case ELoweredControl(_, _, entries, _) | EVars(entries):
				for (entry in entries)
					collectAssignedNamesInExprRec(entry, out);
			case EVariableDeclaration(_, _, initializer, _, _, _):
				collectAssignedNamesInExprRec(initializer, out);
			case EDiscardThen(effect, continuation):
				collectAssignedNamesInExprRec(effect, out);
				collectAssignedNamesInExprRec(continuation, out);
			case EBinop(op, EIdent(name), rhs):
				if (isAssignmentOpToken(op) && name != null && name.length > 0)
					out.set(name, true);
				collectAssignedNamesInExprRec(rhs, out);
			case EBinop(_op, left, right):
				collectAssignedNamesInExprRec(left, out);
				collectAssignedNamesInExprRec(right, out);
			case EUnop(op, _, EIdent(name)) if (op == HxUnaryOperator.Increment || op == HxUnaryOperator.Decrement):
				if (name != null && name.length > 0)
					out.set(name, true);
			case EUnop(_op, _fixity, inner):
				collectAssignedNamesInExprRec(inner, out);
			case ECall(callee, args):
				collectAssignedNamesInExprRec(callee, out);
				if (args != null)
					for (a in args)
						collectAssignedNamesInExprRec(a, out);
			case EField(obj, _field):
				collectAssignedNamesInExprRec(obj, out);
			case EArrayDecl(values):
				if (values != null)
					for (v in values)
						collectAssignedNamesInExprRec(v, out);
			case EArrayComprehension(_name, iterable, guardExpr, yieldExpr):
				collectAssignedNamesInExprRec(iterable, out);
				if (guardExpr != null)
					collectAssignedNamesInExprRec(guardExpr, out);
				collectAssignedNamesInExprRec(yieldExpr, out);
			case EArrayAccess(arr, idx):
				collectAssignedNamesInExprRec(arr, out);
				collectAssignedNamesInExprRec(idx, out);
			case ETernary(cond, thenExpr, elseExpr):
				collectAssignedNamesInExprRec(cond, out);
				collectAssignedNamesInExprRec(thenExpr, out);
				collectAssignedNamesInExprRec(elseExpr, out);
			case ESwitch(scrutinee, _patterns, exprs):
				collectAssignedNamesInExprRec(scrutinee, out);
				if (exprs != null)
					for (branchExpr in exprs)
						collectAssignedNamesInExprRec(branchExpr, out);
			case ECast(inner, _hint) | ECheckType(inner, _hint):
				collectAssignedNamesInExprRec(inner, out);
			case EParenthesized(inner, _) | EUntyped(inner):
				collectAssignedNamesInExprRec(inner, out);
			case ENew(_typePath, args):
				if (args != null)
					for (a in args)
						collectAssignedNamesInExprRec(a, out);
			case _:
		}
	}

	static function collectAssignedNamesInStmtRec(s:HxStmt, out:Map<String, Bool>):Void {
		if (s == null)
			return;
		switch (s) {
			case SExpr(expr, _pos):
				collectAssignedNamesInExprRec(expr, out);
			case SVar(_name, _hint, init, _pos):
				collectAssignedNamesInExprRec(init, out);
			case SBlock(ss, _pos):
				if (ss != null)
					for (ss0 in ss)
						collectAssignedNamesInStmtRec(ss0, out);
			case SIf(cond, thenBranch, elseBranch, _pos):
				collectAssignedNamesInExprRec(cond, out);
				collectAssignedNamesInStmtRec(thenBranch, out);
				if (elseBranch != null)
					collectAssignedNamesInStmtRec(elseBranch, out);
			case SWhile(cond, body, _pos):
				collectAssignedNamesInExprRec(cond, out);
				collectAssignedNamesInStmtRec(body, out);
			case SDoWhile(body, cond, _pos):
				collectAssignedNamesInStmtRec(body, out);
				collectAssignedNamesInExprRec(cond, out);
			case SForIn(_name, iterable, body, _pos):
				collectAssignedNamesInExprRec(iterable, out);
				collectAssignedNamesInStmtRec(body, out);
			case SForKeyValue(_keyName, _valueName, iterable, body, _pos):
				collectAssignedNamesInExprRec(iterable, out);
				collectAssignedNamesInStmtRec(body, out);
			case STry(tryBody, catches, _pos):
				collectAssignedNamesInStmtRec(tryBody, out);
				if (catches != null)
					for (c in catches)
						collectAssignedNamesInStmtRec(c.body, out);
			case SGuardedSwitch(scrutinee, enabled, _, bodies, _):
				collectAssignedNamesInExprRec(scrutinee, out);
				collectAssignedNamesInExprRec(enabled, out);
				for (body in bodies)
					collectAssignedNamesInStmtRec(body, out);
			case SSwitch(scrutinee, _patterns, bodies, _pos):
				collectAssignedNamesInExprRec(scrutinee, out);
				if (bodies != null)
					for (body in bodies)
						collectAssignedNamesInStmtRec(body, out);
			case SThrow(expr, _pos):
				collectAssignedNamesInExprRec(expr, out);
			case SReturn(expr, _pos):
				collectAssignedNamesInExprRec(expr, out);
			case _:
		}
	}

	static function stmtListToOcaml(stmts:Array<HxStmt>, allowedValueIdents:Map<String, Bool>, returnExc:String, arityByIdent:Map<String, Int>,
			tyByIdent:Map<String, TyType>, staticImportByIdent:Map<String, String>, currentPackagePath:String, moduleNameByPkgAndClass:Map<String, String>,
			callSigByCallee:Map<String, EmitterCallSig>, localTypeHints:Map<String, TyType>, fnReturnTypes:Map<String, TyType>, ?finalValue:HxExpr,
			?parameterNames:Array<String>, ?renderReturn:(HxStmt, String) -> String):String {
		if ((stmts == null || stmts.length == 0) && finalValue == null)
			return "()";

		final localTypeHintsMap = localTypeHints;
		final fnReturnTypesMap = fnReturnTypes;

		final prevMutableLocalRefNames = currentMutableLocalRefNames == null ? [] : currentMutableLocalRefNames.copy();

		function mergeMutableLocalRefNames(base:Array<String>, local:Map<String, Bool>):Array<String> {
			final out:Array<String> = base == null ? [] : base.copy();
			function hasName(name:String):Bool {
				for (n in out)
					if (n == name)
						return true;
				return false;
			}
			for (k in local.keys())
				if (local.get(k) == true && !hasName(k))
					out.push(k);
			return out;
		}

		function collectTopLevelDeclaredLocals(ss:Array<HxStmt>):Map<String, Bool> {
			final out:Map<String, Bool> = new Map();
			if (ss == null)
				return out;
			for (s in ss) {
				switch (s) {
					case SVar(name, _hint, _init, _pos):
						if (name != null && name.length > 0)
							out.set(name, true);
					case _:
				}
			}
			return out;
		}

		final declaredTopLevelLocals = collectTopLevelDeclaredLocals(stmts);
		final assignedNamesDeep:Map<String, Bool> = new Map();
		for (s in stmts)
			collectAssignedNamesInStmtRec(s, assignedNamesDeep);
		final mutableLocalsInScope:Map<String, Bool> = new Map();
		for (name in declaredTopLevelLocals.keys()) {
			if (assignedNamesDeep.get(name) == true)
				mutableLocalsInScope.set(name, true);
		}
		final entryParameters = parameterNames == null ? [] : parameterNames;
		for (name in entryParameters)
			if (assignedNamesDeep.get(name) == true)
				mutableLocalsInScope.set(name, true);
		currentMutableLocalRefNames = mergeMutableLocalRefNames(prevMutableLocalRefNames, mutableLocalsInScope);

		// The strict function projection supplies every local type, including Unknown.
		// Keep a request-owned copy for statement lowering; do not upgrade semantic facts
		// from source hints or initializer shapes inside the target.
		final localHints:Map<String, TyType> = new Map();
		final localHintKeys:Null<Iterator<String>> = localTypeHintsMap == null ? null : localTypeHintsMap.keys();
		if (localHintKeys != null)
			for (k in localHintKeys) {
				final hint = localTypeHintsMap.get(k);
				if (hint != null)
					localHints.set(k, hint);
			}

		inline function isTyNamed(t:Null<TyType>, expected:String):Bool {
			if (t == null)
				return false;
			return t.toString() == expected;
		}

		inline function isInt64HintText(t:String):Bool {
			if (t == null)
				return false;
			final trimmed = StringTools.trim(t);
			if (trimmed.length == 0)
				return false;
			return trimmed == "haxe.Int64"
				|| trimmed == "Int64"
				|| StringTools.endsWith(trimmed, ".Int64")
				|| StringTools.endsWith(trimmed, "_Int64")
				|| trimmed.indexOf("Int64") >= 0;
		}

		function arrayElemTypeFromTy(t:Null<TyType>):TyType {
			if (t == null)
				return TyType.unknown();
			final ts = t.toString();
			if (ts == "Array")
				return TyType.unknown();
			if (StringTools.startsWith(ts, "Array<") && StringTools.endsWith(ts, ">")) {
				final inner = ts.substr(6, ts.length - 7);
				return TyType.fromHintText(inner);
			}
			return TyType.unknown();
		}

		function hintedTyForIdent(name:String):TyType {
			if (name == null || name.length == 0)
				return TyType.unknown();
			final hinted = localHints.get(name);
			if (hinted != null)
				return hinted;
			var key = name;
			if (mapGetRaw(tyByIdent, key) == null) {
				final lowered = ocamlValueIdent(name);
				if (lowered != name && mapGetRaw(tyByIdent, lowered) != null)
					key = lowered;
			}
			final resolved = mapGetRaw(tyByIdent, key);
			if (resolved == null)
				return TyType.unknown();
			final typed:TyType = cast resolved;
			return typed == null ? TyType.unknown() : typed;
		}

		function inferInitType(e:HxExpr, ?boundName:String, ?boundTy:TyType):TyType {
			if (e == null)
				return TyType.unknown();
			return switch (e) {
				case EDiscardThen(_, continuation): inferInitType(continuation, boundName, boundTy);
				case EFloat(_):
					TyType.fromHintText("Float");
				case EInt(_):
					TyType.fromHintText("Int");
				case EString(_):
					TyType.fromHintText("String");
				case EBool(_):
					TyType.fromHintText("Bool");
				case EField(EIdent("Math"), "NaN" | "POSITIVE_INFINITY" | "NEGATIVE_INFINITY" | "PI"):
					TyType.fromHintText("Float");
				case EIdent(name):
					if (boundName != null && name == boundName && boundTy != null) boundTy; else hintedTyForIdent(name);
				case ECall(EField(_obj, "substr" | "substring" | "toLowerCase" | "toUpperCase" | "trim"), _args):
					TyType.fromHintText("String");
				case ECall(EField(_obj, "toString"), []):
					TyType.fromHintText("String");
				case ECall(EField(owner, field), _args):
					if (EmitterNumericUpdate.isStandardInt64Provider(owner)
						&& (field == "make" || field == "ofInt" || field == "parseString" || field == "add" || field == "sub" || field == "mul"
							|| field == "neg" || field == "div" || field == "mod" || field == "divMod")) TyType.fromHintText("haxe.Int64"); else
						TyType.unknown();
				case EBinop(op, left, right):
					final lt = inferInitType(left, boundName, boundTy);
					final rt = inferInitType(right, boundName, boundTy);
					if (op == "+"
						&& (isTyNamed(lt,
							"String") || isTyNamed(rt,
								"String"))) TyType.fromHintText("String"); else if (op == "/"
						&& (isInt64HintText(lt.toString()) || isInt64HintText(rt.toString()))) TyType.fromHintText("haxe.Int64"); else if (op == "/"
						&& ((isTyNamed(lt, "Int") || isTyNamed(lt, "Float"))
							&& (isTyNamed(rt,
								"Int") || isTyNamed(rt,
									"Float")))) TyType.fromHintText("Float"); else if ((op == "+" || op == "-" || op == "*" || op == "%")
						&& (isInt64HintText(lt.toString()) || isInt64HintText(rt.toString()))) TyType.fromHintText("haxe.Int64"); else if ((op == "+"
						|| op == "-" || op == "*" || op == "%")
						&& isTyNamed(lt, "Int")
						&& isTyNamed(rt,
							"Int")) TyType.fromHintText("Int"); else if ((op == "+" || op == "-" || op == "*")
						&& (isTyNamed(lt, "Float") || isTyNamed(rt, "Float"))) TyType.fromHintText("Float"); else TyType.unknown();
				case ETernary(_cond, thenExpr, elseExpr):
					final tt = inferInitType(thenExpr, boundName, boundTy);
					final te = inferInitType(elseExpr, boundName, boundTy);
					(!tt.isUnknown() && tt.toString() == te.toString()) ? tt : TyType.unknown();
				case EArrayDecl(values):
					if (values == null || values.length == 0) {
						TyType.fromHintText("Array");
					} else {
						final firstTy = inferInitType(values[0], boundName, boundTy);
						if (firstTy.isUnknown()) {
							TyType.fromHintText("Array");
						} else {
							var same = true;
							for (i in 1...values.length) {
								final ti = inferInitType(values[i], boundName, boundTy);
								if (ti.isUnknown() || ti.toString() != firstTy.toString()) {
									same = false;
									break;
								}
							}
							same ? TyType.fromHintText("Array<" + firstTy.toString() + ">") : TyType.fromHintText("Array");
						}
					}
				case EArrayComprehension(name, iterable, guardExpr, yieldExpr):
					final iterElemTy = switch (iterable) {
						case ERange(_, _):
							TyType.fromHintText("Int");
						case EIdent(iterName):
							arrayElemTypeFromTy(localHints.get(iterName));
						case EArrayDecl(_):
							arrayElemTypeFromTy(inferInitType(iterable, boundName, boundTy));
						case _:
							TyType.unknown();
					};
					if (guardExpr != null)
						inferInitType(guardExpr, name, iterElemTy);
					final yielded = inferInitType(yieldExpr, name, iterElemTy);
					final elemTy = yielded.isUnknown() ? iterElemTy : yielded;
					elemTy.isUnknown() ? TyType.fromHintText("Array") : TyType.fromHintText("Array<" + elemTy.toString() + ">");
				case ENew(typePath, _args):
					(typePath == null || typePath.length == 0) ? TyType.unknown() : TyType.fromHintText(typePath);
				case ECall(EIdent(fn), _args) if (fnReturnTypesMap != null && fnReturnTypesMap.get(fn) != null):
					fnReturnTypesMap.get(fn);
				case _:
					TyType.unknown();
			}
		}

		function assertStatementLocalsCataloged(ss:Array<HxStmt>):Void {
			if (ss == null)
				return;
			for (s in ss) {
				switch (s) {
					case SVar(name, _hint, _init, _pos):
						if (name == null || name.length == 0)
							continue;
						if (localHints.get(name) == null)
							throw "Stage3 emitter is missing exact typed local facts for " + name;
					case _:
				}
			}
		}

		assertStatementLocalsCataloged(stmts);
		final previousStmtLocalTypeHints = currentFunctionLocalTypeHints;
		currentFunctionLocalTypeHints = localHints;

		/**
			Stage 3 bring-up: compute statement-local "vars in scope before this statement".

			Why
			- We lower Haxe `var x = ...;` as nested OCaml `let x = ... in ...`.
			- OCaml scope is lexical: `x` only exists in the remainder wrapped by the `let`.
			- If we pre-mark all locals as "bound" for the whole function, early references
			  to a later `var x = ...` will emit `x` and fail OCaml compilation with
			  "Unbound value x".

			What
			- For the current statement list, track which `SVar` names are in scope before
			  each statement index.

			How (bootstrap constraints)
			- Only `SVar` declarations in this statement list affect following statements.
			  Declarations inside nested blocks are handled by the recursive `stmtListToOcaml`
			  calls.
		**/
		function localsInScopeBefore(stmts:Array<HxStmt>):Array<Map<String, Bool>> {
			final before = new Array<Map<String, Bool>>();
			final cur:Map<String, Bool> = new Map();

			function cloneMap(m:Map<String, Bool>):Map<String, Bool> {
				final out:Map<String, Bool> = new Map();
				for (k in m.keys())
					out.set(k, m.get(k));
				return out;
			}

			if (stmts == null)
				return before;
			for (s in stmts) {
				before.push(cloneMap(cur));
				switch (s) {
					case SVar(name, _hint, _init, _pos):
						if (name != null && name.length > 0)
							cur.set(name, true);
					case _:
				}
			}
			return before;
		}

		function cloneAllowedValueIdents(source:Map<String, Bool>):Map<String, Bool> {
			final out:Map<String, Bool> = new Map();
			if (source != null)
				for (k in source.keys())
					out.set(k, source.get(k));
			return out;
		}

		function extendTyWithLocals(base:Map<String, TyType>, locals:Map<String, Bool>):Map<String, TyType> {
			final out:Map<String, TyType> = new Map();
			final baseKeys:Null<Iterator<String>> = base == null ? null : base.keys();
			if (baseKeys != null)
				for (k in baseKeys) {
					final existingBase = base.get(k);
					if (existingBase != null)
						out.set(k, existingBase);
				}

			final localNames = new Array<String>();
			final localKeys:Null<Iterator<String>> = locals == null ? null : locals.keys();
			if (localKeys != null)
				for (name in localKeys)
					localNames.push(name);

			if (localNames.length == 0)
				return out;

			for (name in localNames) {
				final hinted = localHints.get(name);
				final existing = out.get(name);
				if (existing == null) {
					out.set(name, hinted != null ? hinted : TyType.unknown());
				} else if (hinted != null) {
					final existingBroad = existing.isUnknown() || existing.toString() == "Dynamic" || existing.toString() == "Array";
					final hintedUseful = !hinted.isUnknown() && hinted.toString() != "Dynamic";
					if (existingBroad && hintedUseful)
						out.set(name, hinted);
				}
			}
			return out;
		}

		function extendTyByIdentLocal(ty:Map<String, TyType>, name:String, t:TyType):Map<String, TyType> {
			final out:Map<String, TyType> = new Map();
			final keys:Null<Iterator<String>> = ty == null ? null : ty.keys();
			if (keys != null)
				for (k in keys) {
					final existing = ty.get(k);
					if (existing != null)
						out.set(k, existing);
				}
			out.set(name, t);
			return out;
		}

		function cloneTyCtxLocal(ty:Map<String, TyType>):Map<String, TyType> {
			final out:Map<String, TyType> = new Map();
			final keys:Null<Iterator<String>> = ty == null ? null : ty.keys();
			if (keys != null)
				for (k in keys) {
					final existing = ty.get(k);
					if (existing != null)
						out.set(k, existing);
				}
			return out;
		}

		function buildStmtTyEntries(tyCtx:Map<String, TyType>):Array<_LocalTyEntry> {
			final out = new Array<_LocalTyEntry>();
			function pushEntry(name:String, ty:Null<TyType>):Void {
				if (name == null || name.length == 0 || ty == null)
					return;
				final tyS = ty.toString();
				if (tyS == null || tyS.length == 0)
					return;
				for (entry in out)
					if (entry.name == name)
						return;
				out.push(new _LocalTyEntry(name, tyS));
			}
			if (tyCtx != null)
				for (name in tyCtx.keys())
					pushEntry(name, tyCtx.get(name));
			for (name in localHints.keys())
				pushEntry(name, localHints.get(name));
			return out;
		}

		final localsBefore = localsInScopeBefore(stmts);

		function stmtAlwaysReturns(s:HxStmt):Bool {
			return switch (s) {
				case SReturnVoid(_), SReturn(_, _):
					true;
				case SIf(_cond, thenBranch, elseBranch, _): elseBranch != null && stmtAlwaysReturns(thenBranch) && stmtAlwaysReturns(elseBranch);
				case SWhile(_cond, _body, _):
					false;
				case SDoWhile(_body, _cond, _):
					false;
				case SGuardedSwitch(_, _, _, _, _):
					// A rejected guard can fall through even when every selected body returns.
					false;
				case SSwitch(_scrutinee, _patterns, bodies, _):
					// Bring-up: treat switches as non-returning unless every case body returns.
					if (bodies == null || bodies.length == 0) {
						false;
					} else {
						var all = true;
						for (body in bodies) {
							if (!stmtAlwaysReturns(body)) {
								all = false;
								break;
							}
						}
						all;
					}
				case SBlock(ss, _):
					if (ss == null || ss.length == 0) {
						false;
					} else {
						stmtAlwaysReturns(ss[ss.length - 1]);
					}
				case _:
					false;
			}
		}

		inline function tyCtxGet(value:Map<String, TyType>, name:String):Null<TyType> {
			final resolved = mapGetRaw(value, name);
			return resolved == null ? null : cast resolved;
		}

		function condToOcamlBool(e:HxExpr, tyCtx:Map<String, TyType>):String {
			return conditionValue(e, exprToOcaml(e, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee));
		}

		function mutableAssignmentStmtToUnit(op:String, name:String, rhs:HxExpr, tyCtx:Null<Map<String, TyType>>):Null<String> {
			if (!isMutableLocalRefIdent(name))
				return null;
			final erasedReturnTyCtx = cast tyCtx;
			inline function localReadIdent(raw:String):String {
				return ocamlReadValueIdent(raw);
			}
			function localTyForIdent(raw:String):String {
				final exact = exactFunctionLocalType(raw);
				if (exact != null)
					return exact.toString();
				var key = raw;
				if (mapGetRaw(tyCtx, key) == null) {
					final lowered = ocamlValueIdent(raw);
					if (lowered != raw && mapGetRaw(tyCtx, lowered) != null)
						key = lowered;
				}
				final resolved = mapGetRaw(tyCtx, key);
				if (resolved == null) {
					final hinted = localHints.get(raw);
					if (hinted != null)
						return hinted.toString();
					final lowered = ocamlValueIdent(raw);
					if (lowered != raw) {
						final loweredHint = localHints.get(lowered);
						if (loweredHint != null)
							return loweredHint.toString();
					}
					return "";
				}
				final t:TyType = cast resolved;
				return t == null ? "" : t.toString();
			}
			inline function localIntBinopCall(binop:String, left:String, right:String):String {
				return switch (binop) {
					case "+":
						"(HxInt.add (" + left + ") (" + right + "))";
					case "-":
						"(HxInt.sub (" + left + ") (" + right + "))";
					case "*":
						"(HxInt.mul (" + left + ") (" + right + "))";
					case "%":
						"(HxInt.rem (" + left + ") (" + right + "))";
					case _:
						"(Obj.magic 0)";
				}
			}
			function localExprToOcamlAsFloatValue(expr:HxExpr):String {
				return switch (expr) {
					case EInt(v):
						"float_of_int " + Std.string(v);
					case EUnop(op, fixity, inner) if (op == HxUnaryOperator.Negate && fixity == HxUnaryFixity.Prefix):
						"(-.(" + localExprToOcamlAsFloatValue(inner) + "))";
					case EIdent(raw) if (localTyForIdent(raw) == "Int"):
						"float_of_int " + localReadIdent(raw);
					case EIdent(raw):
						localReadIdent(raw);
					case _:
						exprToOcaml(expr, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				}
			}
			final lhsCode = localReadIdent(name);
			final lhsTy = localTyForIdent(name);
			final destination = exactFunctionLocalType(name);
			// One lowering for every position: a statement update is the value form of
			// the same compound assignment with its value discarded. It reads the old
			// value before the right operand, which the older direct rendering below
			// did not (`HxInt.add (!y) (rhs)` lets OCaml run `rhs` first).
			if (destination != null
				&& backend.ocaml.Stage3OcamlLocalCompoundValue.hasValueForm(destination)
				&& isLocalCompoundValue(op, EIdent(name)))
				return "ignore ("
					+ exprToOcaml(EBinop(op, EIdent(name), rhs), arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee)
					+ ")";
			if (op != "=" && destination != null && destination.isDynamic()) {
				final write = requireLocalStorageWrite(name, rhs);
				final rendered = exprToOcaml(rhs, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				final value = backend.ocaml.Stage3OcamlLocalStorage.compound(write, op, lhsCode, rendered, currentFunctionLocalOcamlNames);
				return "(let __hx_v = (" + value + ") in (" + requireOcamlFunctionLocalValueIdent(name) + " := __hx_v; ()))";
			}
			var rhsRaw = exprToOcaml(rhs, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
			if (rhsRaw == "(Obj.magic 0)")
				switch (rhs) {
					case EIdent(rhsName):
						final lowered = ocamlValueIdent(rhsName);
						final hasTypedLocal = mapGetRaw(tyCtx, rhsName) != null
							|| (lowered != rhsName && mapGetRaw(tyCtx, lowered) != null);
						final hasHintedLocal = localHints.get(rhsName) != null || (lowered != rhsName && localHints.get(lowered) != null);
						final hasAllowedLocal = (allowedValueIdents != null && allowedValueIdents.get(rhsName) == true)
							|| (allowedValueIdents != null && lowered != rhsName && allowedValueIdents.get(lowered) == true);
						if (hasTypedLocal || hasHintedLocal || hasAllowedLocal || isMutableLocalRefIdent(rhsName))
							rhsRaw = localReadIdent(rhsName);
					case _:
				}
			inline function isIntLikeLocalTy(t:String):Bool {
				return t == "Int" || t == "" || t == "Dynamic" || t == "Unknown";
			}
			if (lhsTy == "Float") {
				final rhsFloat = localExprToOcamlAsFloatValue(rhs);
				final directFloatRhs = switch (op) {
					case "+=":
						"((" + lhsCode + ") +. (" + rhsFloat + "))";
					case "-=":
						"((" + lhsCode + ") -. (" + rhsFloat + "))";
					case "*=":
						"((" + lhsCode + ") *. (" + rhsFloat + "))";
					case "/=":
						"((" + lhsCode + ") /. (" + rhsFloat + "))";
					case "%=":
						"(mod_float (" + lhsCode + ") (" + rhsFloat + "))";
					case _:
						null;
				}
				if (directFloatRhs != null)
					return "(let __hx_v = (" + directFloatRhs + ") in (" + requireOcamlFunctionLocalValueIdent(name) + " := __hx_v; ()))";
			}
			if (isIntLikeLocalTy(lhsTy)) {
				final directIntRhs = switch (op) {
					case "+=":
						localIntBinopCall("+", lhsCode, rhsRaw);
					case "-=":
						localIntBinopCall("-", lhsCode, rhsRaw);
					case "*=":
						localIntBinopCall("*", lhsCode, rhsRaw);
					case "%=":
						localIntBinopCall("%", lhsCode, rhsRaw);
					case _:
						null;
				}
				if (directIntRhs != null)
					return "(let __hx_v = (" + directIntRhs + ") in (" + requireOcamlFunctionLocalValueIdent(name) + " := __hx_v; ()))";
			}
			var rhsCode:Null<String> = switch (op) {
				case "=":
					localAssignmentStoredValue(name, lhsTy, rhs,
						returnExprToOcaml(rhs, allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent, currentPackagePath,
							moduleNameByPkgAndClass, callSigByCallee),
						cast tyCtx);
				case "+=":
					returnExprToOcaml(EBinop("+", EIdent(name), rhs), allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent,
						currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				case "-=":
					returnExprToOcaml(EBinop("-", EIdent(name), rhs), allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent,
						currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				case "*=":
					returnExprToOcaml(EBinop("*", EIdent(name), rhs), allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent,
						currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				case "/=":
					returnExprToOcaml(EBinop("/", EIdent(name), rhs), allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent,
						currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				case "%=":
					returnExprToOcaml(EBinop("%", EIdent(name), rhs), allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent,
						currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
				case _:
					null;
			}
			if (rhsCode == "(Obj.magic 0)") {
				switch (op) {
					case "+=":
						if (lhsTy == "Int" || lhsTy == "" || lhsTy == "Dynamic" || lhsTy == "Unknown") {
							rhsCode = localIntBinopCall("+", lhsCode, rhsRaw);
						}
					case "-=":
						if (lhsTy == "Int" || lhsTy == "" || lhsTy == "Dynamic" || lhsTy == "Unknown")
							rhsCode = localIntBinopCall("-", lhsCode, rhsRaw);
					case "*=":
						if (lhsTy == "Int" || lhsTy == "" || lhsTy == "Dynamic" || lhsTy == "Unknown")
							rhsCode = localIntBinopCall("*", lhsCode, rhsRaw);
					case "%=":
						if (lhsTy == "Int" || lhsTy == "" || lhsTy == "Dynamic" || lhsTy == "Unknown")
							rhsCode = localIntBinopCall("%", lhsCode, rhsRaw);
					case _:
				}
			}
			if (rhsCode == null)
				return null;
			// A compound update of a nullable Int/Float local computes a plain number from
			// the checked unwrap of the old value; store it back in the nullable carrier.
			final compoundCarrier = op == "=" ? null : backend.ocaml.Stage3OcamlNullablePrimitive.innerPrimitive(destination);
			if (compoundCarrier != null) {
				if (rhsCode == "(Obj.magic 0)")
					throw "unsupported OCaml nullable compound assignment: " + op;
				rhsCode = backend.ocaml.Stage3OcamlNullablePrimitive.box(compoundCarrier, rhsCode);
			}
			final ident = requireOcamlFunctionLocalValueIdent(name);
			return "(let __hx_v = (" + rhsCode + ") in (" + ident + " := __hx_v; ()))";
		}

		function bodyHintsIntLoopVar(s:HxStmt, loopVarName:String):Bool {
			// Best-effort signal for loop-variable typing in Stage3.
			//
			// Why
			// - For `for (x in xs)` where `xs` type is still broad (`Array`/`Dynamic`), we can still
			//   infer that `x` is effectively numeric when the loop body immediately uses numeric
			//   operators (`+`, `*`, `%`, compound assignments, etc.).
			//
			// What
			// - Detect whether the loop variable appears in numeric expression contexts anywhere in
			//   the loop body subtree.
			//
			// Non-goal
			// - This is not full dataflow typing; it is a conservative bring-up hint only.
			function exprContainsIdent(e:HxExpr, needle:String):Bool {
				if (e == null || needle == null || needle.length == 0)
					return false;
				return switch (e) {
					case EDiscardThen(effect, continuation): exprContainsIdent(effect, needle) || exprContainsIdent(continuation, needle);
					case EIdent(name):
						name == needle;
					case EUnop(_, _, inner):
						exprContainsIdent(inner, needle);
					case EBinop(_, left, right): exprContainsIdent(left, needle) || exprContainsIdent(right, needle);
					case EField(obj, _):
						exprContainsIdent(obj, needle);
					case ECall(callee, args):
						if (exprContainsIdent(callee, needle)) true; else {
							var seen = false;
							if (args != null)
								for (a in args)
									if (exprContainsIdent(a, needle)) {
										seen = true;
										break;
									}
							seen;
						}
					case EArrayDecl(values):
						var seen = false;
						if (values != null)
							for (v in values)
								if (exprContainsIdent(v, needle)) {
									seen = true;
									break;
								}
						seen;
					case EArrayComprehension(name, iterable, guardExpr, yieldExpr):
						(name != needle
							&& (exprContainsIdent(iterable, needle)
								|| (guardExpr != null && exprContainsIdent(guardExpr, needle))
								|| exprContainsIdent(yieldExpr, needle)));
					case EArrayAccess(arrayExpr, indexExpr): exprContainsIdent(arrayExpr, needle) || exprContainsIdent(indexExpr, needle);
					case ERange(startExpr, endExpr): exprContainsIdent(startExpr, needle) || exprContainsIdent(endExpr, needle);
					case ETernary(cond, thenExpr, elseExpr): exprContainsIdent(cond,
							needle) || exprContainsIdent(thenExpr, needle) || exprContainsIdent(elseExpr, needle);
					case ECast(inner, _) | ECheckType(inner, _):
						exprContainsIdent(inner, needle);
					case EParenthesized(inner, _) | EUntyped(inner):
						exprContainsIdent(inner, needle);
					case ESwitch(scrutinee, _patterns, exprs):
						if (exprContainsIdent(scrutinee, needle)) true; else {
							var seen = false;
							if (exprs != null)
								for (branchExpr in exprs)
									if (exprContainsIdent(branchExpr, needle)) {
										seen = true;
										break;
									}
							seen;
						}
					case _:
						false;
				}
			}

			function exprHintsInt(e:HxExpr, needle:String):Bool {
				if (e == null || needle == null || needle.length == 0)
					return false;
				return switch (e) {
					case EDiscardThen(effect, continuation): exprHintsInt(effect, needle) || exprHintsInt(continuation, needle);
					case EBinop(op, left, right): final numericOp = op == "+" || op == "-" || op == "*" || op == "/" || op == "%" || op == "+="
							|| op == "-=" || op == "*=" || op == "/=" || op == "%="; (numericOp
							&& (exprContainsIdent(left,
								needle) || exprContainsIdent(right, needle))) || exprHintsInt(left, needle) || exprHintsInt(right, needle);
					case EUnop(_, _, inner):
						exprHintsInt(inner, needle);
					case EField(obj, _):
						exprHintsInt(obj, needle);
					case ECall(callee, args):
						if (exprHintsInt(callee, needle)) true; else {
							var seen = false;
							if (args != null)
								for (a in args)
									if (exprHintsInt(a, needle)) {
										seen = true;
										break;
									}
							seen;
						}
					case EArrayDecl(values):
						var seen = false;
						if (values != null)
							for (v in values)
								if (exprHintsInt(v, needle)) {
									seen = true;
									break;
								}
						seen;
					case EArrayComprehension(name, iterable, guardExpr, yieldExpr):
						(name != needle
							&& (exprHintsInt(iterable, needle)
								|| (guardExpr != null && exprHintsInt(guardExpr, needle))
								|| exprHintsInt(yieldExpr, needle)));
					case EArrayAccess(arrayExpr, indexExpr): exprHintsInt(arrayExpr, needle) || exprHintsInt(indexExpr, needle);
					case ERange(startExpr, endExpr): exprHintsInt(startExpr, needle) || exprHintsInt(endExpr, needle);
					case ETernary(cond, thenExpr, elseExpr): exprHintsInt(cond, needle) || exprHintsInt(thenExpr, needle) || exprHintsInt(elseExpr, needle);
					case ECast(inner, _) | ECheckType(inner, _):
						exprHintsInt(inner, needle);
					case EParenthesized(inner, _) | EUntyped(inner):
						exprHintsInt(inner, needle);
					case ESwitch(scrutinee, _patterns, exprs):
						if (exprHintsInt(scrutinee, needle)) true; else {
							var seen = false;
							if (exprs != null)
								for (branchExpr in exprs)
									if (exprHintsInt(branchExpr, needle)) {
										seen = true;
										break;
									}
							seen;
						}
					case _:
						false;
				}
			}

			return switch (s) {
				case SExpr(expr, _):
					exprHintsInt(expr, loopVarName);
				case SBlock(stmts, _):
					if (stmts == null) {
						false;
					} else {
						var seen = false;
						for (ss in stmts)
							if (bodyHintsIntLoopVar(ss, loopVarName)) {
								seen = true;
								break;
							}
						seen;
					}
				case SIf(_cond, thenBranch, elseBranch, _): bodyHintsIntLoopVar(thenBranch,
						loopVarName) || (elseBranch != null && bodyHintsIntLoopVar(elseBranch, loopVarName));
				case SWhile(_cond, body, _):
					bodyHintsIntLoopVar(body, loopVarName);
				case SDoWhile(body, _cond, _):
					bodyHintsIntLoopVar(body, loopVarName);
				case SForIn(_name, _iterable, body, _):
					bodyHintsIntLoopVar(body, loopVarName);
				case SForKeyValue(_keyName, _valueName, _iterable, body, _):
					bodyHintsIntLoopVar(body, loopVarName);
				case SSwitch(_, _, bodies, _) | SGuardedSwitch(_, _, _, bodies, _):
					if (bodies == null) {
						false;
					} else {
						var seen = false;
						for (body in bodies)
							if (bodyHintsIntLoopVar(body, loopVarName)) {
								seen = true;
								break;
							}
						seen;
					}
				case _:
					false;
			}
		}

		function stmtToUnit(s:HxStmt, tyCtx:Map<String, TyType>):String {
			final erasedTyCtx = cast tyCtx;
			final erasedReturnTyCtx = cast tyCtx;
			return switch (s) {
				case SGuardedSwitch(scrutinee, enabled, plan, bodies, _):
					final planPatterns = plan.getPatterns();
					final mutableByCase = new Array<Array<String>>();
					final mutablePatternNames = new Map<String, Bool>();
					for (index in 0...bodies.length) {
						final assigned = new Map<String, Bool>();
						collectAssignedNamesInStmtRec(bodies[index], assigned);
						final pattern = index < planPatterns.length ? planPatterns[index] : HxSwitchPattern.PWildcard;
						mutableByCase.push(collectMutablePatternBindings(pattern, assigned, mutablePatternNames));
					}
					backend.ocaml.Stage3OcamlGuardedSwitch.render({
						plan: plan,
						value: exprToOcaml(scrutinee, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
						enabled: condToOcamlBool(enabled, erasedTyCtx),
						names: currentFunctionLocalOcamlNames,
						dialect: backendDialect,
						quote: escapeOcamlString,
						enums: currentEnums,
						renderType: ocamlTypeFromTy,
						body: index -> {
							final casePattern = index < planPatterns.length ? planPatterns[index] : HxSwitchPattern.PWildcard;
							final caseTy = extendPatternBindingTypes(tyCtx, casePattern);
							withPatternMutableRefs(index < mutableByCase.length ? mutableByCase[index] : [], () -> stmtToUnit(bodies[index], caseTy));
						},
						mutable: name -> currentMutableLocalRefNames.indexOf(name) >= 0 || mutablePatternNames.get(name) == true});
				case STargetScope(_, _, _): throw "native target scope is not valid in this source or target phase";
				case SBlock(ss, _pos):
					stmtListToOcaml(ss, allowedValueIdents, returnExc, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee, localTypeHintsMap, fnReturnTypesMap, null, null, renderReturn);
				case SVar(_name, _typeHint, _init, _pos):
					// Handled at the list level because it needs to wrap the remainder with `let ... in`.
					"()";
				case STry(tryBody, catches, _pos):
					final body = stmtToUnit(tryBody, tyCtx);
					final handlers = new Array<backend.ocaml.Stage3OcamlExceptions.Stage3OcamlCatch>();
					for (entry in catches) {
						final type = exactFunctionLocalType(entry.name);
						if (type == null)
							throw "OCaml catch lacks its exact typed binding";
						final assigned = new Map<String, Bool>();
						collectAssignedNamesInStmtRec(entry.body, assigned);
						final mutable = assigned.get(entry.name) == true;
						final previous = currentMutableLocalRefNames.copy();
						if (mutable)
							currentMutableLocalRefNames.push(entry.name);
						final catchBody = stmtToUnit(entry.body, extendTyByIdentLocal(tyCtx, entry.name, type));
						currentMutableLocalRefNames = previous;
						handlers.push({
							targetName: requireOcamlFunctionLocalValueIdent(entry.name),
							type: type,
							body: catchBody,
							mutable: mutable
						});
					}
					backend.ocaml.Stage3OcamlExceptions.tryStatement(body, handlers, currentFunctionLocalOcamlNames, currentClassStorage, currentEnums,
						escapeOcamlString);
				case SThrow(expr, _pos):
					if (currentTypedFunction == null)
						throw "OCaml throw requires its exact typed function projection";
					final value = currentTypedFunction.requireThrownValue(expr);
					backend.ocaml.Stage3OcamlExceptions.throwValue(value,
						exprToOcaml(expr, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
						currentClassStorage, currentEnums);
				case SSwitch(scrutinee, patterns, bodies, _pos):
					if (currentFunctionLocalOcamlNames == null || patterns == null || bodies == null || patterns.length != bodies.length)
						throw "OCaml switch statement requires aligned cases and its naming owner";
					final switchName = currentFunctionLocalOcamlNames.internalName("__hx_switch");
					final sw = exprToOcaml(scrutinee, arityByIdent, erasedTyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
						callSigByCallee);
					final branches = new Array<String>();
					final mutablePatternNames = new Map<String, Bool>();
					if (patterns != null && bodies != null) {
						final count = patterns.length < bodies.length ? patterns.length : bodies.length;
						for (i in 0...count) {
							final idx = i;
							final pattern = patterns[idx];
							final body = bodies[idx];
							final caseTy = extendPatternBindingTypes(tyCtx, pattern);
							final assigned = new Map<String, Bool>();
							collectAssignedNamesInStmtRec(body, assigned);
							final caseMutables = collectMutablePatternBindings(pattern, assigned, mutablePatternNames);
							final bodyUnit = withPatternMutableRefs(caseMutables, () -> stmtToUnit(body, cast caseTy));
							final thenUnit = switch (pattern) {
								case _:
									"(" + bodyUnit + ")";
							};
							branches.push(thenUnit);
						}
					}
					final chain = backend.ocaml.Stage3OcamlPatternDecision.select({
						patterns: patterns,
						namedPattern: pattern ->
							currentTypedInitializer != null ? currentTypedInitializer.findNamedPattern(pattern) : currentTypedFunction == null ? null : currentTypedFunction.findNamedPattern(pattern),
						branches: branches,
						value: switchName,
						fallback: "()",
						dialect: backendDialect,
						quote: escapeOcamlString,
						names: currentFunctionLocalOcamlNames,
						checkConstructor: (selected, arguments) -> if (currentEnums != null) currentEnums.requireBindable(selected, arguments),
						bindValue: currentEnums == null ? null : (type, value) -> currentEnums.bindingValue(type, value, ocamlTypeFromTy),
						mutable: name -> currentMutableLocalRefNames.indexOf(name) >= 0 || mutablePatternNames.get(name) == true});
					"(let " + switchName + " = (" + sw + ") in " + chain + ")";
				case SIf(cond, thenBranch, elseBranch, _pos):
					final thenUnit = stmtToUnit(thenBranch, tyCtx);
					final elseUnit = elseBranch == null ? "()" : stmtToUnit(elseBranch, tyCtx);
					final condS = condToOcamlBool(cond, erasedTyCtx);
					// Only literal conditions can remove a branch; typed values remain runtime decisions.
					if (condS == "true") {
						"(" + thenUnit + ")";
					} else if (condS == "false") {
						"(" + elseUnit + ")";
					} else {
						"if " + condS + " then (" + thenUnit + ") else (" + elseUnit + ")";
					}
				case SWhile(cond, body, _pos):
					final condS = condToOcamlBool(cond, erasedTyCtx);
					final bodyUnit = backend.ocaml.Stage3OcamlExceptions.loopBody(stmtToUnit(body, tyCtx));
					if (condS == "false") {
						"()";
					} else {
						backend.ocaml.Stage3OcamlExceptions.loop("while " + condS + " do " + bodyUnit + " done");
					}
				case SDoWhile(body, cond, _pos):
					final bodyUnit = backend.ocaml.Stage3OcamlExceptions.loopBody(stmtToUnit(body, tyCtx));
					final condS = condToOcamlBool(cond, erasedTyCtx);
					backend.ocaml.Stage3OcamlExceptions.loop("(let __hx_do_continue = Stdlib.ref true in " + "while !__hx_do_continue do "
						+ "__hx_do_continue := false; " + bodyUnit + "; if " + condS + " then __hx_do_continue := true else () " + "done)");
				case SBreak(_pos):
					"raise HxRuntime.Hx_break";
				case SContinue(_pos):
					"raise HxRuntime.Hx_continue";
				case SForIn(name, iterable, body, _pos):
					final ident = requireOcamlFunctionLocalValueIdent(name);
					final defaultLoopTy = (tyCtxGet(tyCtx,
						name) != null) ? tyCtxGet(tyCtx, name) : ((localHints.get(name) != null) ? localHints.get(name) : TyType.fromHintText("Dynamic"));
					final loopVarTy = switch (iterable) {
						case ERange(_, _):
							TyType.fromHintText("Int");
						case EIdent(iterName):
							final iterTy = (tyCtxGet(tyCtx, iterName) != null) ? tyCtxGet(tyCtx, iterName) : localHints.get(iterName);
							final inferredElem = arrayElemTypeFromTy(iterTy);
							if (!inferredElem.isUnknown()) {
								inferredElem;
							} else if (bodyHintsIntLoopVar(body, name)) {
								TyType.fromHintText("Int");
							} else {
								defaultLoopTy;
							}
						case EArrayDecl(_), EArrayComprehension(_, _, _, _):
							final inferredElem = arrayElemTypeFromTy(inferInitType(iterable));
							inferredElem.isUnknown() ? defaultLoopTy : inferredElem;
						case _:
							defaultLoopTy;
					};
					final bodyTy = extendTyByIdentLocal(tyCtx, name, loopVarTy);
					final loopAllowed = cloneAllowedValueIdents(allowedValueIdents);
					loopAllowed.set(name, true);
					final bodyUnit = backend.ocaml.Stage3OcamlExceptions.loopBody(switch (body) {
						case SBlock(ss, _):
							stmtListToOcaml(ss, loopAllowed, returnExc, arityByIdent, bodyTy, staticImportByIdent, currentPackagePath,
								moduleNameByPkgAndClass, callSigByCallee, localTypeHintsMap, fnReturnTypesMap, null, null, renderReturn);
						case _:
							stmtToUnit(body, cast bodyTy);
					});
					backend.ocaml.Stage3OcamlExceptions.loop(switch (iterable) {
						case ERange(startExpr, endExpr):
							final start = exprToOcaml(startExpr, arityByIdent, erasedTyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee);
							final end = exprToOcaml(endExpr, arityByIdent, erasedTyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee);
							"(let __start = ("
							+ rangeBoundCarrier(startExpr, start)
							+ ") in "
							+ "let __end = ("
							+ rangeBoundCarrier(endExpr, end)
							+ ") in "
							+ "if (__end <= __start) then () else ("
							+ "for "
							+ ident
							+ " = __start to (__end - 1) do "
							+ bodyUnit
							+ " done))";
						case _:
							"HxBootArray.iter ("
							+ exprToOcaml(iterable, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee)
							+ ") (fun "
							+ ident
							+ " -> "
							+ bodyUnit
							+ ")";
					});
				case SForKeyValue(_keyName, _valueName, _iterable, _body, _pos):
					// Stage3 OCaml bootstrap lowering does not yet model map/key iterators.
					// Keep the non-JS path compiling while js-native handles this syntax precisely.
					"()";
				case SReturnVoid(_pos):
					"raise (" + returnExc + " (" + (renderReturn == null ? "Obj.repr ()" : renderReturn(s, "()")) + "))";
				case SReturn(expr, _pos):
					var rendered = returnExprToOcaml(expr, allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent, currentPackagePath,
						moduleNameByPkgAndClass, callSigByCallee);
					if (renderReturn == null && currentCallableFunction != null && currentTypedInitializer == null) {
						final converted = currentCallableFunction.returned(s, rendered);
						if (converted != null)
							rendered = converted;
					}
					// `function f():Float return count;` returns the Int value promoted to Float.
					if (renderReturn == null
						&& currentTypedInitializer == null
						&& currentTypedFunction != null
						&& stage3PromotesToFloat(expr, currentTypedFunction.getReturnType(), cast tyCtx, callSigByCallee, staticImportByIdent))
						rendered = backend.ocaml.Stage3OcamlNumericWidening.promote(rendered);
					// `function f(n:Null<Int>):Float return n;` unwraps the carrier, then promotes.
					else if (renderReturn == null && currentTypedInitializer == null && currentTypedFunction != null) {
						final returnedType = stage3ExactExprType(expr);
						if (returnedType != null && backend.ocaml.Stage3OcamlNullablePrimitive.innerPrimitive(returnedType) != null)
							rendered = backend.ocaml.Stage3OcamlNumericWidening.toFloatDestination(returnedType, currentTypedFunction.getReturnType(),
								rendered);
					}
					final declaredReturn = currentFunctionName == null
						|| fnReturnTypesMap == null ? null : fnReturnTypesMap.get(currentFunctionName);
					final dynamicReturn = declaredReturn != null
						&& backend.ocaml.OcamlDynamicOperatorLowering.isDynamicTypeHint(declaredReturn.toString());
					if (declaredReturn != null && declaredReturn.toString() == "Bool")
						rendered = stage3DynamicCallTypedBool(expr, rendered, cast tyCtx, callSigByCallee);
					final payload = if (renderReturn != null) {
						renderReturn(s, rendered);
					} else if (dynamicReturn) {
						final carrier = if (stage3IsBoolExpr(expr, cast tyCtx, callSigByCallee)) {
							backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ExactBool;
						} else if (stage3IsDynamicExpr(expr, cast tyCtx, callSigByCallee)) {
							backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.DynamicValue;
						} else {
							backend.ocaml.OcamlDynamicOperatorLowering.OcamlDynamicArgumentCarrier.ConcreteValue;
						}
						backend.ocaml.OcamlDynamicOperatorLowering.callArgument("Dynamic", carrier, rendered);
					} else {
						"Obj.repr (" + rendered + ")";
					}
					"raise (" + returnExc + " (" + payload + "))";
				case SExpr(expr, _pos):
					if (expr.match(ELoweredControl(ArrayAppend, _, _, _))) {
						final occurrence = currentTypedInitializer != null ? currentTypedInitializer.requireCollectionControl(expr) : currentTypedFunction == null ? null : currentTypedFunction.requireCollectionControl(expr);
						if (occurrence == null)
							throw "OCaml append requires its exact executable projection";
						return backend.ocaml.Stage3OcamlCollectionControl.append(occurrence,
							value -> exprToOcaml(value, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee),
							currentFunctionLocalOcamlNames);
					}
					if (expr.match(ELoweredControl(_, _, _, _)))
						return stmtToUnit(backend.ocaml.Stage3OcamlCollectionControl.statement(expr, currentTypedFunction), tyCtx);
					// Avoid emitting invalid OCaml for unsupported assignment lvalues while still
					// allowing modeled instance-field assignment side effects.
					switch (expr) {
						case _ if (stage3StaticFieldWriteParts(expr) != null):
							"ignore (" + exprToOcaml(expr, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee) + ")";
						case EBinop(op, EIdent(name), rhs):
							final isThisField = stage3HasThisBinding(cast tyCtx) && hasCurrentInstanceField(name) && !stage3HasTyIdent(name, cast tyCtx)
								&& !isMutableLocalRefIdent(name);
							if (isThisField && op == "=") {
								// The field fact belongs to the original target node, not a rebuilt one.
								final target = switch (expr) {
									case EBinop(_, original, _): original;
									case _: throw "instance field assignment lost its target";
								};
								final rhsCode = stage3FieldStoredValue(target, rhs,
									returnExprToOcaml(rhs, allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent, currentPackagePath,
										moduleNameByPkgAndClass, callSigByCallee),
									cast tyCtx, callSigByCallee, staticImportByIdent);
								"ignore (" + stage3ThisFieldAssign(name, rhsCode) + ")";
							} else if (op == "=") {
								final lowered = mutableAssignmentStmtToUnit(op, name, rhs, tyCtx);
								lowered != null ? lowered : "()";
							} else {
								final lowered = mutableAssignmentStmtToUnit(op, name, rhs, tyCtx);
								if (lowered != null) {
									lowered;
								} else {
									"ignore (" + returnExprToOcaml(expr, allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent,
										currentPackagePath, moduleNameByPkgAndClass, callSigByCallee) + ")";
								}
							}
						case EBinop(op, EThis, value) if (isAssignmentOpToken(op) && ownsThisAssignment()):
							abstractThisAssignment(op, value, arityByIdent, tyCtx, staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass,
								callSigByCallee);
						case EBinop("=", EField(_, _), _) | EBinop("=", EArrayAccess(_, _), _):
							"ignore (" + returnExprToOcaml(expr, allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent,
								currentPackagePath, moduleNameByPkgAndClass, callSigByCallee) + ")";
						case EBinop("=", _l, _r):
							"()";
						case _:
							"ignore (" + returnExprToOcaml(expr, allowedValueIdents, null, arityByIdent, erasedReturnTyCtx, staticImportByIdent,
								currentPackagePath, moduleNameByPkgAndClass, callSigByCallee) + ")";
					}
			}
		}

		// Fold right so `var` statements can wrap the rest with `let name = init in ...`.
		//
		// Why
		// - The original implementation repeatedly prepended to the already-rendered tail string.
		// - That is quadratic for large functions; self-emitting `EmitterStage.emitToDir` spends
		//   minutes allocating and collecting those intermediate strings.
		//
		// How
		// - Keep each right-fold wrapper as a prefix/suffix pair.
		// - If a statement definitely returns, reset the base and discard wrappers for unreachable
		//   statements to its right, matching the old lowering.
		// - Materialize the final OCaml string once at the end with `StringBuf`.
		// An initializer's final value remains inside the lets created by this list.
		// Render it while mutable-local and exact-type context are still installed.
		var base = finalValue == null ? "()" : returnExprToOcaml(finalValue, allowedValueIdents, null, arityByIdent,
			extendTyWithLocals(tyByIdent, declaredTopLevelLocals), staticImportByIdent, currentPackagePath, moduleNameByPkgAndClass, callSigByCallee);
		final prefixes = new Array<String>();
		final suffixes = new Array<String>();
		inline function wrapStatement(prefix:String, suffix:String):Void {
			prefixes.push(prefix);
			suffixes.push(suffix);
		}
		inline function resetToReturning(rendered:String):Void {
			base = rendered;
			prefixes.resize(0);
			suffixes.resize(0);
		}
		for (i in 0...stmts.length) {
			final idx = stmts.length - 1 - i;
			final s = stmts[idx];
			final tyCtx:Map<String, TyType> = extendTyWithLocals(cast tyByIdent, localsBefore[idx]);
			final prevStmtTyEntries = currentStmtTyEntries;
			currentStmtTyEntries = buildStmtTyEntries(tyCtx);
			EmitterStageDebug.traceStage3StmtList("begin", currentFunctionName, idx, stmts.length, s);
			switch (s) {
				case SVar(name, _typeHint, init, _pos):
					final rhs = if (init == null) {
						"(Obj.magic 0)";
					} else {
						// Stage 3 bring-up: in class methods, `var x = x;` commonly means
						// "shadow a field" (`var x = this.x;`). We don't model `this` field
						// access yet, and emitting `let x = x` produces an unbound OCaml value.
						switch (init) {
							case EIdent(n) if (n == name):
								"(Obj.magic 0)";
							case _:
								localStorageValue(name, init,
									returnExprToOcaml(init, allowedValueIdents, null, arityByIdent, cast tyCtx, staticImportByIdent, currentPackagePath,
										moduleNameByPkgAndClass, callSigByCallee));
						}
					};
					final ident = requireOcamlFunctionLocalValueIdent(name);
					// Keep OCaml warning discipline resilient: Haxe code (especially upstream-ish tests)
					// can contain locals that are intentionally unused. In OCaml, that triggers warnings
					// which can become hard errors under `-warn-error`.
					if (isMutableLocalRefIdent(name)) {
						wrapStatement("let " + ident + " = Stdlib.ref (" + rhs + ") in (ignore " + ident + "; (", "))");
					} else {
						final keyword = backend.ocaml.Stage3OcamlRecursiveLocalFunction.bindingKeyword(name, init, currentLocalCatalog());
						wrapStatement(keyword + ident + " = " + rhs + " in (ignore " + ident + "; (", "))");
					}
				case SIf(cond, thenBranch, elseBranch, _pos):
					// Stage 3 bring-up: recognize and SSA-lower the common "null-coalescing assignment"
					// idiom used by upstream RunCi:
					//
					//   if (x == null) x = expr;
					//
					// Why
					// - Our Stage3 emitter models locals/params as immutable OCaml `let` bindings.
					// - Emitting `x = expr` as a side-effecting assignment would require `ref`/mutable
					//   lowering across the entire function.
					// - This pattern can be expressed without mutation by shadowing:
					//     let x = if x == null then expr else x in ...
					//
					// Note
					// - We only do this for the exact "if (x == null) x = ..." shape with no else.
					function unwrapSingleAssign(b:HxStmt):Null<{name:String, rhs:HxExpr}> {
						return switch (b) {
							case SExpr(EBinop("=", EIdent(name), rhs), _):
								{name: name, rhs: rhs};
							case SBlock(ss, _):
								(ss != null && ss.length == 1) ? unwrapSingleAssign(ss[0]) : null;
							case _:
								null;
						}
					}

					function isNullCheckFor(name:String, c:HxExpr):Bool {
						return switch (c) {
							case EBinop("==", EIdent(n), ENull): n == name;
							case EBinop("==", ENull, EIdent(n)): n == name;
							case _:
								false;
						}
					}

					final assign = elseBranch == null ? unwrapSingleAssign(thenBranch) : null;
					final assignIsThisField = assign != null
						&& stage3HasThisBinding(cast tyCtx)
						&& hasCurrentInstanceField(assign.name)
						&& !stage3HasTyIdent(assign.name, cast tyCtx)
						&& !isMutableLocalRefIdent(assign.name);
					if (assign != null && isNullCheckFor(assign.name, cond) && assignIsThisField) {
						final rhs = returnExprToOcaml(assign.rhs, allowedValueIdents, null, arityByIdent, cast tyCtx, staticImportByIdent, currentPackagePath,
							moduleNameByPkgAndClass, callSigByCallee);
						wrapStatement("((if " + condToOcamlBool(cond,
							cast tyCtx) + " then ignore (" + stage3ThisFieldAssign(assign.name, rhs) + ") else ()); ", ")");
					} else if (assign != null
						&& isNullCheckFor(assign.name, cond)
						&& stage3HasTyIdent(assign.name, cast tyCtx)
						&& !isMutableLocalRefIdent(assign.name)) {
						final ident = requireOcamlFunctionLocalValueIdent(assign.name);
						final rhs = returnExprToOcaml(assign.rhs, allowedValueIdents, null, arityByIdent, cast tyCtx, staticImportByIdent, currentPackagePath,
							moduleNameByPkgAndClass, callSigByCallee);
						wrapStatement("(let " + ident + " = (if " + condToOcamlBool(cond, cast tyCtx) + " then (" + rhs + ") else " + ident
							+ ") in (ignore " + ident + "; (",
							")))");
					} else {
						// Default lowering for if-statements.
						if (stmtAlwaysReturns(s)) {
							resetToReturning(stmtToUnit(s, cast tyCtx));
						} else {
							wrapStatement("(" + stmtToUnit(s, cast tyCtx) + "; ", ")");
						}
					}
				case _:
					// Avoid emitting `...; <nonreturning expr>` sequences, which produce warning 21
					// (nonreturning-statement). This also naturally drops statements that appear after
					// a definite `return` in the same block (unreachable in Haxe).
					if (stmtAlwaysReturns(s)) {
						resetToReturning(stmtToUnit(s, cast tyCtx));
					} else {
						wrapStatement("(" + stmtToUnit(s, cast tyCtx) + "; ", ")");
					}
			}
			currentStmtTyEntries = prevStmtTyEntries;
			EmitterStageDebug.traceStage3StmtList("done", currentFunctionName, idx, stmts.length, s);
		}
		currentMutableLocalRefNames = prevMutableLocalRefNames;
		currentFunctionLocalTypeHints = previousStmtLocalTypeHints;
		final out = new StringBuf();
		// Only the function-entry caller supplies parameters. Nested statement lists
		// inherit these cells, and each new invocation allocates its own locations.
		for (name in entryParameters)
			if (mutableLocalsInScope.get(name) == true) {
				final ident = requireOcamlFunctionLocalValueIdent(name);
				out.add("let " + ident + " = Stdlib.ref (" + ident + ") in ");
			}
		for (i in 0...prefixes.length) {
			final idx = prefixes.length - 1 - i;
			out.add(prefixes[idx]);
		}
		out.add(base);
		for (suffix in suffixes)
			out.add(suffix);
		return out.toString();
	}

	/**
		Emit a minimal OCaml program for the typed module and optionally build it as a native executable.

		Why
		- This is the smallest “compiler-shaped” slice we can validate early:
		  Stage 3 typing produces a stable environment, and we can prove it can
		  drive *some* codegen all the way to a runnable binary.

		What
		- Always writes generated OCaml sources into `outDir` (including module units + runtime).
		- When `buildExecutable=true` (default), also produces `out.exe` and returns its path.
		- When `buildExecutable=false`, skips `ocamlopt` and returns the expected `out.exe` path for callers that only validate emitted source shape.

		How
		- Extracts function signatures from the typed environment and return
		  expressions from the parsed AST (we only support simple return shapes).
		- Builds using `ocamlopt` (override via `OCAMLOPT` env var) when `buildExecutable=true`.
	**/
	static function inferRepoRootForStage3Shims():String {
		final env = Sys.getEnv("HXHX_REPO_ROOT");
		if (env != null && env.length > 0) {
			final candidate = haxe.io.Path.join([env, "packages", "hxhx-core", "shims"]);
			if (sys.FileSystem.exists(candidate) && sys.FileSystem.isDirectory(candidate))
				return env;
		}

		final cwd = try Sys.getCwd() catch (_:haxe.io.Error) "" catch (_:String) "";
		if (cwd == null || cwd.length == 0)
			return "";
		var dir = try sys.FileSystem.fullPath(cwd) catch (_:haxe.io.Error) cwd catch (_:String) cwd;
		if (dir == null || dir.length == 0)
			return "";

		for (_ in 0...10) {
			final shimsDir = haxe.io.Path.join([dir, "packages", "hxhx-core", "shims"]);
			if (sys.FileSystem.exists(shimsDir) && sys.FileSystem.isDirectory(shimsDir))
				return dir;
			final parent = haxe.io.Path.normalize(haxe.io.Path.join([dir, ".."]));
			if (parent == dir)
				break;
			dir = parent;
		}
		return "";
	}

	static function readStage3ShimTemplate(shimName:String):String {
		final root = inferRepoRootForStage3Shims();
		if (root == null || root.length == 0)
			throw "stage3 emitter: cannot locate repo root for shim templates (set HXHX_REPO_ROOT)";
		final path = haxe.io.Path.join([root, "packages", "hxhx-core", "shims", shimName + ".ml"]);
		if (!sys.FileSystem.exists(path))
			throw "stage3 emitter: missing shim template: " + path;
		return sys.io.File.getContent(path);
	}

	static inline function runtimeModuleNameFromPath(path:String):String {
		final file = haxe.io.Path.withoutDirectory(path);
		final base = StringTools.endsWith(file, ".ml") ? file.substr(0, file.length - 3) : file;
		return upperFirst(base);
	}

	static function expectedMainClassFromFile(filePath:Null<String>):String {
		if (filePath == null || filePath.length == 0)
			return "";
		final name = haxe.io.Path.withoutDirectory(filePath);
		final dot = name.lastIndexOf(".");
		return dot <= 0 ? name : name.substr(0, dot);
	}

	static function isUnknownTypeName(name:String):Bool {
		return name.length == 7 && name.indexOf("Unknown") == 0;
	}

	static function moduleTypeNameFor(tm:TypedModule):String {
		// In Haxe, the module name is the file base name (not "the first class we happened to parse").
		final fromFile = expectedMainClassFromFile(tm == null ? null : tm.getParsed().getFilePath());
		if (fromFile.length > 0 && !isUnknownTypeName(fromFile))
			return fromFile;

		// Fallback (in-memory modules): use the parsed main class name when available.
		final decl = tm == null ? null : tm.getBackendProjection().getDeclaration();
		final main = decl == null ? null : HxModuleDecl.getMainClass(decl);
		final nm0 = main == null ? null : HxClassDecl.getName(main);
		final nm = nm0 == null ? "" : StringTools.trim(nm0);
		if (nm.length == 0)
			return "";
		if (isUnknownTypeName(nm))
			return "";
		return nm;
	}

	static function moduleTypeNameForStage3OcamlBody():String {
		return "let __hxhx_is_unknown_type_name (name : string) : bool = "
			+ "HxString.length name = 7 && HxString.indexOf name \"Unknown\" 0 = 0 in "
			+ "let __hxhx_expected_main_class_from_file (filePath : string) : string = "
			+ "if filePath == Obj.magic HxRuntime.hx_null || HxString.length filePath = 0 then \"\" else "
			+ "let name = Haxe_io_Path.withoutDirectory filePath in "
			+ "let dot = HxString.lastIndexOf name \".\" (HxString.length name) in "
			+ "if dot <= 0 then name else HxString.substr name 0 dot in "
			+ "let fromFile = if tm == Obj.magic HxRuntime.hx_null then \"\" else "
			+ "__hxhx_expected_main_class_from_file (ParsedModule.getFilePath (Obj.magic (TypedModule.getParsed (Obj.magic tm)))) in "
			+ "if HxString.length fromFile > 0 && not (__hxhx_is_unknown_type_name fromFile) then fromFile else "
			+ "let decl = if tm == Obj.magic HxRuntime.hx_null then Obj.magic HxRuntime.hx_null else "
			+ "Obj.magic (ParsedModule.getDecl (Obj.magic (TypedModule.getParsed (Obj.magic tm)))) in "
			+ "let main = if decl == Obj.magic HxRuntime.hx_null then Obj.magic HxRuntime.hx_null else "
			+ "Obj.magic (HxModuleDecl.getMainClass (Obj.magic decl)) in "
			+ "let nm0 = if main == Obj.magic HxRuntime.hx_null then Obj.magic HxRuntime.hx_null else "
			+ "Obj.magic (HxClassDecl.getName (Obj.magic main)) in "
			+ "let nm = if nm0 == Obj.magic HxRuntime.hx_null then \"\" else Stdlib.String.trim (Obj.magic nm0) in "
			+ "if HxString.length nm = 0 || __hxhx_is_unknown_type_name nm then \"\" else nm";
	}

	static function hxhxMainShouldRouteStandardJsToNativeStage3OcamlBody():String {
		return "let scan = Obj.magic forwarded in "
			+ "if not (hasStandardJsTargetFlag (Obj.magic scan)) then false else not (hasStandardNonJsTargetFlag (Obj.magic scan))";
	}

	static function hxhxStage3WriteWaitStdioReplyStage3OcamlBody():String {
		return "(let __payload = Stdlib.ref \"\" in "
			+ "let __is_error : bool = Obj.obj (HxAnon.get (Obj.repr reply) \"isError\") in "
			+ "if __is_error then __payload := !__payload ^ (Stdlib.String.make 1 (Char.chr 2)); "
			+ "let __raw_payload = HxAnon.get (Obj.repr reply) \"payload\" in "
			+ "if __raw_payload != HxRuntime.hx_null then ("
			+ "let __p : string = Obj.obj __raw_payload in "
			+ "if Stdlib.String.length __p > 0 then __payload := !__payload ^ __p"
			+ "); "
			+ "let __value = Stdlib.String.length !__payload in "
			+ "output_byte stderr (__value land 0xFF); "
			+ "output_byte stderr ((__value lsr 8) land 0xFF); "
			+ "output_byte stderr ((__value lsr 16) land 0xFF); "
			+ "output_byte stderr ((__value lsr 24) land 0xFF); "
			+ "output_string stderr !__payload; "
			+ "flush stderr; "
			+ "())";
	}

	static function hxhxStage3ReadConnectDisplayStdinStage3OcamlBody():String {
		return "(if not (hasDefineFlag (Obj.magic args) \"display-stdin\") then (Obj.magic HxRuntime.hx_null) else "
			+ "let __read_byte () = try input_byte stdin with End_of_file -> -1 in "
			+ "let __b0 = __read_byte () in "
			+ "let __b1 = __read_byte () in "
			+ "let __b2 = __read_byte () in "
			+ "let __b3 = __read_byte () in "
			+ "if __b0 < 0 || __b1 < 0 || __b2 < 0 || __b3 < 0 then (Obj.magic HxRuntime.hx_null) else "
			+ "let __frame_len = __b0 lor (__b1 lsl 8) lor (__b2 lsl 16) lor (__b3 lsl 24) in "
			+ "if __frame_len <= 0 then (Obj.magic HxRuntime.hx_null) else "
			+ "let __frame = Bytes.create __frame_len in "
			+ "let __read_ok = try really_input stdin __frame 0 __frame_len; true with End_of_file -> false in "
			+ "if not __read_ok then HxRuntime.hx_throw_typed (Obj.repr \"connect display-stdin frame truncated\") [\"Dynamic\"; \"String\"] else "
			+ "if Bytes.length __frame = 0 then (Obj.magic HxRuntime.hx_null) else "
			+ "if Char.code (Bytes.get __frame 0) = 1 then Bytes.sub __frame 1 ((Bytes.length __frame) - 1) else __frame)";
	}

	static function hxhxStage3RunWaitStdioStage3OcamlBody():String {
		return "(let __read_i32 () = "
			+ "let __read_byte () = try input_byte stdin with End_of_file -> -1 in "
			+ "let __b0 = __read_byte () in "
			+ "let __b1 = __read_byte () in "
			+ "let __b2 = __read_byte () in "
			+ "let __b3 = __read_byte () in "
			+ "if __b0 < 0 || __b1 < 0 || __b2 < 0 || __b3 < 0 then None else "
			+ "Some (__b0 lor (__b1 lsl 8) lor (__b2 lsl 16) lor (__b3 lsl 24)) in "
			+ "let rec __loop () = match __read_i32 () with "
			+ "| None -> 0 "
			+ "| Some __frame_len -> "
			+ "if __frame_len < 0 then error (\"wait-stdio received negative frame length: \" ^ string_of_int __frame_len) else "
			+ "let __frame = Bytes.create __frame_len in "
			+ "let __read_ok = try really_input stdin __frame 0 __frame_len; true with End_of_file -> false in "
			+ "if not __read_ok then error \"wait-stdio request frame truncated\" else "
			+ "let __request = decodeWaitStdioRequest __frame in "
			+ "let __reply = runWaitStdioRequest (Obj.magic baseArgs) __request in "
			+ "writeWaitStdioReply __reply; "
			+ "__loop () in "
			+ "__loop ())";
	}

	static inline function baseModuleName(path:String):String {
		final file = haxe.io.Path.withoutDirectory(path);
		return StringTools.endsWith(file, ".ml") ? file.substr(0, file.length - 3) : file;
	}

	/**
		Emits extra OCaml compilation units requested by macro execution.

		Why
		- Stage4 macro bring-up can already request target-side helper modules even though Stage3
		  does not yet implement full typed-AST macro transforms.
		- Keeping this out of `emitToDir` reduces the size of the monolithic Stage3 body that the
		  bootstrap compiler has to lower during hxhx-full-emit.

		What
		- Writes each non-empty generated module name to `<out>/<name>.ml`.
		- Returns the relative file names that must be included in the dune compilation unit list.
	**/
	static function emitGeneratedOcamlModulesForStage3(p:MacroExpandedProgram, outAbs:String):Array<String> {
		final generatedPaths = new Array<String>();
		for (gm in p.getGeneratedOcamlModules()) {
			if (gm == null)
				continue;
			final name = gm.name == null ? "" : StringTools.trim(gm.name);
			if (name.length == 0)
				continue;
			final path = haxe.io.Path.join([outAbs, name + ".ml"]);
			sys.io.File.saveContent(path, gm.source == null ? "" : gm.source);
			generatedPaths.push(name + ".ml");
		}
		return generatedPaths;
	}

	/**
		Copies the repo-owned OCaml runtime into a Stage3 output directory.

		Why
		- Gate2-shaped workloads compile and run emitted OCaml that references helpers like
		  `HxRuntime.hx_null`, `HxRuntime.dynamic_equals`, `Std.string`, and `EReg`.
		- Those helpers live in this repository, not in upstream Haxe compiler sources.

		How
		- Prefer `packages/reflaxe.ocaml/std/runtime`.
		- Keep the historical `std/runtime` lookup only as a repo-layout fallback.
	**/
	static function stage3RuntimeSourceDirectory():String {
		final root = inferRepoRootForStage3Shims();
		if (root == null || root.length == 0)
			throw "stage3 emitter: cannot locate repo root for runtime templates (set HXHX_REPO_ROOT)";
		final runtimeCandidates = [
			haxe.io.Path.join([root, "packages", "reflaxe.ocaml", "std", "runtime"]),
			haxe.io.Path.join([root, "std", "runtime"]),
		];
		var runtimeSrcDir:Null<String> = null;
		for (candidate in runtimeCandidates) {
			if (candidate != null && sys.FileSystem.exists(candidate) && sys.FileSystem.isDirectory(candidate)) {
				runtimeSrcDir = candidate;
				break;
			}
		}
		if (runtimeSrcDir == null)
			throw "stage3 emitter: missing runtime directory (expected one of):\n- " + runtimeCandidates.join("\n- ");

		return runtimeSrcDir;
	}

	/**
		The directories whose OCaml sources every Stage3 output copies: the runtime and the shim templates.

		A project-macro plugin is built from them and links against the compiler's own copy, so the
		plugin cache digests them (`hxhx.macro.ProjectMacroPluginCache.runtimeDigest`).
	**/
	public static function stage3RuntimeSourceDirectories():Array<String> {
		return [
			stage3RuntimeSourceDirectory(),
			haxe.io.Path.join([inferRepoRootForStage3Shims(), "packages", "hxhx-core", "shims"])
		];
	}

	/** Select the exact runtime modules before admitting operations or writing output. */
	static function stage3RuntimePaths(runtimeSrcDir:String):Array<String> {
		return [
			for (name in sys.FileSystem.readDirectory(runtimeSrcDir))
				// CallStack is authored Haxe; only HxBacktrace owns native stack capture.
				if (name != null && name != "haxe_CallStack.ml" && StringTools.endsWith(name, ".ml")) "runtime/" + name
		];
	}

	/** Copy only the runtime files whose identities selected this request's representations. */
	static function copyStage3RuntimeForStage3(outAbs:String, runtimeSrcDir:String, runtimePaths:Array<String>):Void {
		final runtimeOutDir = haxe.io.Path.join([outAbs, "runtime"]);
		if (!sys.FileSystem.exists(runtimeOutDir))
			sys.FileSystem.createDirectory(runtimeOutDir);

		for (path in runtimePaths) {
			final name = haxe.io.Path.withoutDirectory(path);
			final srcPath = haxe.io.Path.join([runtimeSrcDir, name]);
			final dstPath = haxe.io.Path.join([runtimeOutDir, name]);
			sys.io.File.copy(srcPath, dstPath);
		}
	}

	static function writeStage3ShimIfMissing(outAbs:String, shimName:String, source:String):String {
		final shimPath = haxe.io.Path.join([outAbs, shimName + ".ml"]);
		if (!sys.FileSystem.exists(shimPath))
			sys.io.File.saveContent(shimPath, source);
		return shimName + ".ml";
	}

	static function writeStage3TemplateShimIfMissing(outAbs:String, shimName:String):String {
		return writeStage3ShimIfMissing(outAbs, shimName, readStage3ShimTemplate(shimName));
	}

	static function writeStage3Shim(outAbs:String, shimName:String, source:String):String {
		final shimPath = haxe.io.Path.join([outAbs, shimName + ".ml"]);
		sys.io.File.saveContent(shimPath, source);
		return shimName + ".ml";
	}

	/**
		Emits bootstrap-only root shims required before Stage3 has full std/provider closure.

		Why
		- Stage3 currently resolves import closure, not every referenced implicit std module.
		- Upstream-shaped code can refer to root providers such as `Lambda`, `Reflect`, or
		  `haxe.Int64` without a generated placeholder that is complete enough to link.

		What
		- These shims are intentionally narrow bring-up aids, not complete Haxe std semantics.
		- They are returned as generated root units so repeat emits into the same output directory
		  still compile the shim modules.
	**/
	static function emitStage3BootstrapShimsForStage3(outAbs:String, emitLambdaShim:Bool = true):Array<String> {
		final generatedPaths = new Array<String>();

		if (emitLambdaShim) {
			generatedPaths.push(writeStage3ShimIfMissing(outAbs, "Lambda",
				"(* hxhx(stage3) bootstrap shim: Lambda *)\n"
				+ "let array it =\n"
				+ "  HxBootArray.of_list (HxBootArray.to_list (Obj.magic it))\n"
				+ "let list it =\n"
				+ "  HxBootArray.to_list (Obj.magic it)\n"
				+ "let fold it f first =\n"
				+ "  Stdlib.List.fold_left (fun acc x -> f x acc) first (list it)\n"
				+ "let has _ _ = false\n"
				+ "let exists _ _ = false\n"
				+ "let iter _ _ = ()\n"
				+ "let count _ = 0\n"));
		}

		generatedPaths.push(writeStage3TemplateShimIfMissing(outAbs, "HxBootArray"));
		generatedPaths.push(writeStage3TemplateShimIfMissing(outAbs, "HxBootProcess"));

		final fpHelperPath = writeStage3Shim(outAbs, "Haxe_io_FPHelper",
			"(* hxhx(stage3) bootstrap shim: haxe.io.FPHelper *)\n"
			+ "let __reflaxe_ocaml__ = ()\n\n"
			+ "type t = { __hx_type : Obj.t }\n\n"
			+ "let create = fun () -> let self = ({ __hx_type = HxType.instance_marker \"haxe.io.FPHelper\" } : t) in (\n"
			+ "  ignore ();\n"
			+ "  self\n"
			+ ")\n\n"
			+ "let __empty = fun () -> ({ __hx_type = HxType.instance_marker \"haxe.io.FPHelper\" } : t)\n\n"
			+ "let i32ToFloat = fun i -> HxFPHelper.i32ToFloat i\n\n"
			+ "let floatToI32 = fun f -> HxFPHelper.floatToI32 f\n\n"
			+ "let i64ToDouble = fun low high -> HxFPHelper.i64ToDouble low high\n\n"
			+
			"let doubleToI64 = fun v -> let parts = Obj.magic (HxFPHelper.doubleToI64Parts v) in let x = Obj.magic (Haxe_Int64.make (HxArray.get (Obj.magic parts) 1) (HxArray.get (Obj.magic parts) 0)) in let tempResult = x in tempResult\n");
		if (generatedPaths.indexOf(fpHelperPath) == -1)
			generatedPaths.push(fpHelperPath);

		generatedPaths.push(writeStage3ShimIfMissing(outAbs, "Haxe_io_Input",
			"(* hxhx(stage3) bootstrap shim: haxe.io.Input *)\n"
			+ "type t = {\n"
			+ "  __hx_type : Obj.t;\n"
			+ "  readLine : Obj.t -> unit -> string;\n"
			+ "  readByte : Obj.t -> unit -> int;\n"
			+ "  close : Obj.t -> unit -> unit;\n"
			+ "}\n"
			+ "let set_bigEndian__impl _ v = v\n"
			+ "let close__impl _ () = ()\n"));

		generatedPaths.push(writeStage3ShimIfMissing(outAbs, "Haxe_io_Output",
			"(* hxhx(stage3) bootstrap shim: haxe.io.Output *)\n"
			+ "type t = {\n"
			+ "  __hx_type : Obj.t;\n"
			+ "  writeString : Obj.t -> string -> Obj.t -> unit;\n"
			+ "  writeByte : Obj.t -> int -> unit;\n"
			+ "  flush : Obj.t -> unit -> unit;\n"
			+ "  close : Obj.t -> unit -> unit;\n"
			+ "}\n"
			+ "let set_bigEndian__impl _ v = v\n"
			+ "let close__impl _ () = ()\n"));

		generatedPaths.push(writeStage3ShimIfMissing(outAbs, "Sys_io_Stdio",
			"(* hxhx(stage3) bootstrap shim: sys.io.Stdio *)\n"
			+ "type t = { __hx_type : Obj.t }\n"
			+ "type ocamlstdioinput_t = int\n"
			+ "type ocamlstdiooutput_t = int\n"
			+ "let create () = { __hx_type = HxType.instance_marker \"sys.io.Stdio\" }\n"
			+ "let __empty () = { __hx_type = HxType.instance_marker \"sys.io.Stdio\" }\n"
			+ "let ocamlstdioinput_create stream = stream\n"
			+ "let ocamlstdioinput___empty () = ocamlstdioinput_create HxStdio.stdin_stream\n"
			+ "let ocamlstdiooutput_create stream = stream\n"
			+ "let ocamlstdiooutput___empty () = ocamlstdiooutput_create HxStdio.stdout_stream\n"
			+ "let stdin () = ocamlstdioinput_create HxStdio.stdin_stream\n"
			+ "let stdout () = ocamlstdiooutput_create HxStdio.stdout_stream\n"
			+ "let stderr () = ocamlstdiooutput_create HxStdio.stderr_stream\n"));

		// Stage3 boxes an argument for a `Dynamic` parameter with `Obj.repr`, but
		// it passes an argument for a type parameter, such as `compare<T>(a:T,
		// b:T)`, unchanged. A shim for a generic function must therefore accept
		// any OCaml value and box it itself. A fixed `Obj.t` parameter fails when
		// a sort callback also passes the same parameter where a `String` is needed.
		// Typed calls render through Stage3OcamlReflectCalls; this module serves
		// `Reflect.field` used as a value and untyped bring-up calls. Each entry
		// delegates to the same runtime function, so both forms behave alike.
		// Always rewrite it: a stale copy in a reused output directory would keep
		// an older behavior.
		generatedPaths.push(writeStage3Shim(outAbs, "Reflect",
			"(* hxhx(stage3) bootstrap shim: Reflect *)\n"
			+ "let field o f = HxReflect.field (Obj.repr o) f\n"
			+ "let setField o f v = HxAnon.set (Obj.repr o) f (Obj.repr v)\n"
			+ "let fields o = HxAnon.fields (Obj.repr o)\n"
			+ "let getProperty o f = HxReflect.getProperty (Obj.repr o) f\n"
			+ "let setProperty o f v = HxReflect.setProperty (Obj.repr o) f (Obj.repr v)\n"
			+ "let hasField o f = HxAnon.has (Obj.repr o) f\n"
			+ "let isFunction = HxReflect.isFunction\n"
			+ "let isEnumValue = HxReflect.isEnumValue\n"
			+ "let isObject = HxReflect.isObject\n"
			+ "let compare a b = HxReflect.compare (Obj.repr a) (Obj.repr b)\n"
			+ "let compareMethods a b = HxReflect.same_closure (Obj.repr a) (Obj.repr b)\n"
			+ "let callMethod = HxReflect.callMethod\n"
			+ "let makeVarArgs = HxReflect.makeVarArgs\n"
			+ "let makeVarArgsVoid = HxReflect.makeVarArgsVoid\n"
			+ "let deleteField o f = HxReflect.deleteField (Obj.repr o) f\n"
			+ "let copy o = Obj.obj (HxAnon.copy (Obj.repr o))\n"));

		generatedPaths.push(writeStage3ShimIfMissing(outAbs, "HxPosInfos",
			"(* hxhx(stage3) bootstrap shim: haxe.PosInfos *)\n"
			+ "type t = {\n"
			+ "  fileName : string;\n"
			+ "  lineNumber : int;\n"
			+ "  className : string;\n"
			+ "  methodName : string;\n"
			+ "  customParams : Obj.t;\n"
			+ "}\n"));

		generatedPaths.push(writeStage3TemplateShimIfMissing(outAbs, "Haxe_Int64"));

		return generatedPaths;
	}

	/**
		OCaml modules served by the Stage3 Xml bring-up shims, mapped to the members
		each shim defines. Std bodies in this family are not emitted. Program code
		that calls any other member of these classes is rejected before the native
		build, instead of failing later as an unbound OCaml value.
	**/
	static final stage3XmlShimFamily:Map<String, Array<String>> = [
		"Xml" => [
			"createElement",
			"createPCData",
			"createCData",
			"createDocType",
			"createProcessingInstruction",
			"createComment",
			"createDocument",
			"parse",
			"get_nodeName",
			"set_nodeName",
			"get_nodeValue",
			"set_nodeValue"
		],
		"Haxe_xml_Parser" => ["parse"],
		"Haxe_xml_Printer" => []
	];

	/**
		Reject emitted code that calls an Xml-family member the bring-up shims do not
		define. Those bodies are not emitted, so such a call could only fail later as an
		unbound OCaml value. Bodies of the shim-served classes themselves are skipped.
	**/
	static function requireStage3XmlShimSurface(modules:Array<TypedModule>, moduleNameFor:(HxModuleDecl, String, String) -> String,
			runtimeModuleNames:Map<String, Bool>):Void {
		function check(expression:TypedExpr, owner:String):Void {
			final declaration = expression.getDeclaration();
			if (declaration != null) {
				final target = ocamlModuleNameFromTypePathParts(declaration.getOwner().getCanonicalName().split("."));
				final surface = stage3XmlShimFamily.get(target);
				final name = declaration.getSignature().getName();
				if (surface != null && surface.indexOf(name) < 0)
					throw "stage3 emitter: "
						+ owner
						+ " calls "
						+ declaration.getOwner().getCanonicalName()
						+ "."
						+ name
						+ ", but Stage3 serves the Xml family with bring-up shims that define only: "
						+ surface.join(", ");
			}
			for (child in expression.getExpressions())
				check(child, owner);
		}
		function statement(value:TypedStmt, owner:String):Void {
			for (child in value.getExpressions())
				check(child, owner);
			for (child in value.getStatements())
				statement(child, owner);
		}
		for (module in modules) {
			final projection = module.getBackendProjection();
			for (cls in module.getTypedClasses()) {
				final owner = moduleNameFor(projection.getDeclaration(), moduleTypeNameFor(module), HxClassDecl.getName(cls.getSourceDeclaration()));
				if (runtimeModuleNames.exists(owner))
					continue;
				for (fn in cls.getFunctions())
					for (body in fn.getBody().getStatements())
						statement(body, owner);
				for (initializer in cls.getFieldInitializers())
					check(initializer.getExpression(), owner);
			}
		}
	}

	/**
		Builds the set of OCaml modules provided outside the typed-module emitter.

		Why
		- Runtime modules and bootstrap shims must not be overwritten by placeholder units.
		- Some root providers are deliberately root-qualified during Stage3 bring-up.
	**/
	static function runtimeModuleNamesForStage3(runtimePaths:Array<String>):Map<String, Bool> {
		final runtimeModuleNames:Map<String, Bool> = new Map();
		for (p0 in runtimePaths)
			runtimeModuleNames.set(runtimeModuleNameFromPath(p0), true);
		var runtimeModuleCount = 0;
		for (_ in runtimeModuleNames.keys())
			runtimeModuleCount++;
		EmitterStageDebug.traceStage3Phase("after_runtime_module_names:" + runtimeModuleCount);
		for (rootProvider in ["Type", "Lambda", "CallStack", "Reflect", "Xml", "Sys"])
			runtimeModuleNames.set(rootProvider, true);
		runtimeModuleNames.set("Haxe_Int64", true);
		// The Xml bring-up shim replaces the whole std Xml family. Std Xml bodies call
		// haxe.xml.Parser and haxe.xml.Printer, and those bodies call the real Xml API,
		// so emitting either one against the shim cannot link.
		for (xmlFamilyModule in stage3XmlShimFamily.keys())
			runtimeModuleNames.set(xmlFamilyModule, true);
		return runtimeModuleNames;
	}

	static function stage3BootstrapDefineValue(name:String):Null<String> {
		if (name == null || name.length == 0)
			return null;
		final args = Sys.args();
		final prefix = name + "=";
		var idx = 0;
		while (idx < args.length) {
			final arg = args[idx];
			if (arg == "-D" && idx + 1 < args.length) {
				final value = args[idx + 1];
				if (value == name)
					return "1";
				if (StringTools.startsWith(value, prefix))
					return value.substr(prefix.length);
				idx += 2;
			} else {
				idx++;
			}
		}
		return null;
	}

	static inline function stage3BootstrapWantsPluginDuneLayout():Bool {
		return stage3BootstrapDefineValue("ocaml_dune_layout") == "plugin";
	}

	static function escapeOcamlStringLiteralForStage3(value:String):String {
		final raw = value == null ? "" : value;
		final out = new StringBuf();
		for (idx in 0...raw.length) {
			final code = raw.charCodeAt(idx);
			switch (code) {
				case 34:
					out.add("\\\"");
				case 92:
					out.add("\\\\");
				case 10:
					out.add("\\n");
				case 13:
					out.add("\\r");
				case 9:
					out.add("\\t");
				case _:
					out.add(String.fromCharCode(code));
			}
		}
		return out.toString();
	}

	/**
		Build the one load-time action for a Stage3 OCaml plugin.

		Provider plugins and project-macro plugins deliberately use separate, mutually exclusive
		entry contracts. The macro form registers one typed adapter per configured macro declaration
		(`Stage3OcamlMacroPluginEntry`); it does not execute the project's `main` or use reflection.
	**/
	static function pluginRegistrationEntrySourceForStage3(typedModules:Array<TypedModule>):String {
		final rawProviderRegistration = stage3BootstrapDefineValue("ocaml_plugin_register_provider");
		final rawMacroPluginId = stage3BootstrapDefineValue("ocaml_plugin_register_macro");
		final rawMacroDeclarations = stage3BootstrapDefineValue(backend.ocaml.Stage3OcamlMacroPluginEntry.DECLARATIONS_DEFINE);
		final rawInitDeclarations = stage3BootstrapDefineValue(backend.ocaml.Stage3OcamlMacroPluginEntry.INIT_DECLARATIONS_DEFINE);
		final rawBuildDeclarations = stage3BootstrapDefineValue(backend.ocaml.Stage3OcamlMacroPluginEntry.BUILD_DECLARATIONS_DEFINE);
		final rawGenericBuildDeclarations = stage3BootstrapDefineValue(backend.ocaml.Stage3OcamlMacroPluginEntry.GENERIC_BUILD_DECLARATIONS_DEFINE);
		final hookRunner = backend.ocaml.Stage3OcamlMacroPluginEntry.hookRunnerEnabled(stage3BootstrapDefineValue(backend.ocaml.Stage3OcamlMacroPluginEntry.HOOK_RUNNER_DEFINE));
		for (removed in ["ocaml_plugin_macro_expr", "ocaml_plugin_macro_handler"])
			if (stage3BootstrapDefineValue(removed) != null)
				throw "-D "
					+ removed
					+ " was removed with plugin ABI version 2; list macro declarations with -D "
					+ backend.ocaml.Stage3OcamlMacroPluginEntry.DECLARATIONS_DEFINE
					+ "=<pack.Type.method>";
		final hasProviderRegistration = rawProviderRegistration != null && StringTools.trim(rawProviderRegistration).length > 0;
		final hasAnyMacroRegistration = rawMacroPluginId != null
			&& StringTools.trim(rawMacroPluginId).length > 0
			|| rawMacroDeclarations != null
			&& StringTools.trim(rawMacroDeclarations).length > 0
			|| rawInitDeclarations != null
			&& StringTools.trim(rawInitDeclarations).length > 0
			|| rawBuildDeclarations != null
			&& StringTools.trim(rawBuildDeclarations).length > 0
			|| rawGenericBuildDeclarations != null
			&& StringTools.trim(rawGenericBuildDeclarations).length > 0
			|| hookRunner;

		if (hasProviderRegistration && hasAnyMacroRegistration)
			throw "ocaml plugin entry cannot register both a backend provider and a project macro";
		if (!hasProviderRegistration && !hasAnyMacroRegistration)
			return "let () = ()\n";

		final marker = stage3BootstrapDefineValue("ocaml_plugin_load_marker");
		final lines = ["let () ="];
		if (marker != null && StringTools.trim(marker).length > 0)
			lines.push("  print_endline \"" + escapeOcamlStringLiteralForStage3(marker) + "\";");

		if (hasProviderRegistration) {
			final rawRegistration = rawProviderRegistration;
			final sep = rawRegistration.indexOf(":");
			if (sep <= 0 || sep >= rawRegistration.length - 1)
				throw "invalid -D ocaml_plugin_register_provider; expected <pluginId>:<providerType>";
			final pluginId = StringTools.trim(rawRegistration.substr(0, sep));
			final providerType = StringTools.trim(rawRegistration.substr(sep + 1));
			if (pluginId.length == 0 || providerType.length == 0)
				throw "invalid -D ocaml_plugin_register_provider; expected <pluginId>:<providerType>";
			lines.push("  HxHxBackendPluginHost.register_provider_type \"" + escapeOcamlStringLiteralForStage3(pluginId) + "\" \""
				+ escapeOcamlStringLiteralForStage3(providerType) + "\"");
			lines.push("");
			return lines.join("\n");
		}

		final pluginId = rawMacroPluginId == null ? "" : StringTools.trim(rawMacroPluginId);
		if (pluginId.length == 0)
			throw "invalid project macro plugin entry; expected -D ocaml_plugin_register_macro=<pluginId>";
		for (line in backend.ocaml.Stage3OcamlMacroPluginEntry.render(pluginId, backend.ocaml.Stage3OcamlMacroPluginEntry.declarations(rawMacroDeclarations),
			typedModules, ocamlModuleNameFromTypePath, ocamlValueIdent, escapeOcamlStringLiteralForStage3,
			backend.ocaml.Stage3OcamlMacroPluginEntry.initDeclarations(rawInitDeclarations), hookRunner,
			backend.ocaml.Stage3OcamlMacroPluginEntry.buildDeclarations(rawBuildDeclarations),
			backend.ocaml.Stage3OcamlMacroPluginEntry.genericBuildDeclarations(rawGenericBuildDeclarations)))
			lines.push(line);
		lines.push("");
		return lines.join("\n");
	}

	/**
		Emits a minimal plugin-oriented dune layout for bootstrap plugin builds.

		Why
		- Native Reflaxe/plugin bring-up needs Stage3 output that can be consumed as an OCaml plugin
		  artifact, not only as `out.exe`.
		- Older bootstrap snapshots injected this as a generated-OCaml finalizer patch; keeping the
		  behavior in source makes official regeneration converge without another patch anchor.

		What
		- Triggered only by `-D ocaml_dune_layout=plugin` in the bootstrap compiler argv.
		- Writes a small root dune project plus runtime library stanza and returns the expected
		  bytecode plugin artifact path before the normal executable path.
		- When `-D ocaml_plugin_register_provider=<pluginId>:<providerType>` is supplied, the
		  plugin entry registers that provider through the hxhx OCaml plugin-host bridge.
		- When `ocaml_plugin_register_macro` and `ocaml_plugin_macro_declarations` are supplied, the
		  entry registers one typed adapter per project macro declaration through the shared native
		  macro-module host.
	**/
	static function emitPluginDuneLayoutIfRequestedForStage3(outAbs:String, typedModules:Array<TypedModule>):Null<String> {
		if (!stage3BootstrapWantsPluginDuneLayout())
			return null;

		final runtimeDunePath = haxe.io.Path.join([outAbs, "runtime", "dune"]);
		final duneProjectPath = haxe.io.Path.join([outAbs, "dune-project"]);
		final dunePath = haxe.io.Path.join([outAbs, "dune"]);
		final exeName = "hxhx_plugin_entry";
		final outMlPath = haxe.io.Path.join([outAbs, exeName + ".ml"]);
		final pluginArtifactPath = haxe.io.Path.join([outAbs, exeName + ".cma"]);
		final rawMacroPluginId = stage3BootstrapDefineValue("ocaml_plugin_register_macro");
		final macroPluginId = rawMacroPluginId == null ? "" : StringTools.trim(rawMacroPluginId);
		sys.io.File.saveContent(runtimeDunePath,
			"(library\n (name hx_runtime)\n (wrapped false)\n (modules :standard)\n (libraries unix str threads dynlink))\n\n; Generated by hxhx(stage3)\n");
		sys.io.File.saveContent(haxe.io.Path.join([outAbs, ".gitignore"]), "_build/\n*.install\n");
		sys.io.File.saveContent(duneProjectPath, "(lang dune 2.9)\n(name hxhx_plugin)\n(wrapped_executables false)\n\n; Generated by hxhx(stage3)\n");
		if (macroPluginId.length > 0) {
			// A project-macro plugin is a wrapped library so its modules cannot collide with the
			// compiler's own modules when Dynlink loads it (see Stage3OcamlMacroPluginEntry).
			final library = backend.ocaml.Stage3OcamlMacroPluginEntry.libraryName(macroPluginId);
			sys.io.File.saveContent(dunePath, backend.ocaml.Stage3OcamlMacroPluginEntry.duneStanza(library));
			sys.io.File.saveContent(outMlPath, pluginRegistrationEntrySourceForStage3(typedModules));
			return haxe.io.Path.join([outAbs, library + ".cma"]);
		}
		sys.io.File.saveContent(dunePath,
			"(executable\n (name "
			+ exeName
			+ ")\n (modules :standard)\n (libraries hx_runtime unix str threads dynlink)"
			+ "\n (modes (native plugin) (byte plugin)))\n\n; Generated by hxhx(stage3)\n");
		sys.io.File.saveContent(outMlPath, pluginRegistrationEntrySourceForStage3(typedModules));
		return pluginArtifactPath;
	}

	static function stringToolsBootstrapShimSourceForStage3():String {
		return [
			"(* hxhx(stage3) bootstrap shim: StringTools core *)",
			"[@@@warning \"-20-27-32\"]",
			"let __reflaxe_ocaml__ = ()",
			"type t = { __hx_type : Obj.t }",
			"let create = fun () -> let self = ({ __hx_type = HxType.instance_marker \"StringTools\" } : t) in (ignore (); self)",
			"let __empty = fun () -> ({ __hx_type = HxType.instance_marker \"StringTools\" } : t)",
			"let contains (s : string) (value : string) : bool = HxString.indexOf s value 0 <> -1",
			"let startsWith (s : string) (start : string) : bool =",
			"  HxString.length s >= HxString.length start && HxString.lastIndexOf s start 0 = 0",
			"let endsWith (s : string) (hx_end : string) : bool =",
			"  let elen = HxString.length hx_end in",
			"  let slen = HxString.length s in",
			"  slen >= elen && HxString.indexOf s hx_end (slen - elen) = slen - elen",
			"let isSpace (s : string) (pos : int) : bool =",
			"  let c = HxString.charCodeAt s pos in",
			"  if c == HxRuntime.hx_null then false else",
			"  let code : int = Obj.obj c in",
			"  (code > 8 && code < 14) || code = 32",
			"let ltrim (s : string) : string =",
			"  let len = HxString.length s in",
			"  let i = Stdlib.ref 0 in",
			"  while !i < len && isSpace s !i do incr i done;",
			"  if !i = 0 then s else HxString.substr s !i (len - !i)",
			"let rtrim (s : string) : string =",
			"  let len = HxString.length s in",
			"  let i = Stdlib.ref (len - 1) in",
			"  while !i >= 0 && isSpace s !i do decr i done;",
			"  if !i = len - 1 then s else HxString.substr s 0 (!i + 1)",
			"let trim (s : string) : string = ltrim (rtrim s)",
			// Padding counts code points, as String.length does; Buffer.length counts bytes.
			"let lpad (s : string) (c : string) (l : int) : string =",
			"  let clen = HxString.length c in",
			"  if clen <= 0 then s else",
			"  let buf = Stdlib.Buffer.create l in",
			"  let target = l - HxString.length s in",
			"  let n = Stdlib.ref 0 in",
			"  while !n < target do Stdlib.Buffer.add_string buf c; n := !n + clen done;",
			"  Stdlib.Buffer.add_string buf s;",
			"  Stdlib.Buffer.contents buf",
			"let rpad (s : string) (c : string) (l : int) : string =",
			"  let clen = HxString.length c in",
			"  if clen <= 0 then s else",
			"  let buf = Stdlib.Buffer.create l in",
			"  Stdlib.Buffer.add_string buf s;",
			"  let n = Stdlib.ref (HxString.length s) in",
			"  while !n < l do Stdlib.Buffer.add_string buf c; n := !n + clen done;",
			"  Stdlib.Buffer.contents buf",
			"let replace (s : string) (sub : string) (by : string) : string = HxArray.join (HxString.split s sub) by (fun x -> x)",
			"let hex (n : int) (digits : Obj.t) : string =",
			"  let digits_i = if digits == HxRuntime.hx_null then 0 else (Obj.obj digits : int) in",
			"  let hexChars = \"0123456789ABCDEF\" in",
			"  let n32 = Int32.of_int n in",
			"  let rec build (x : Int32.t) (acc : string) : string =",
			"    let digit = Int32.to_int (Int32.logand x 0xFl) in",
			"    let acc2 = (Stdlib.String.make 1 (Stdlib.String.get hexChars digit)) ^ acc in",
			"    let x2 = Int32.shift_right_logical x 4 in",
			"    if Int32.compare x2 0l = 0 then acc2 else build x2 acc2",
			"  in",
			"  let s = build n32 \"\" in",
			"  if digits_i <= 0 then s else",
			"  let rec pad (s0 : string) : string =",
			"    if Stdlib.String.length s0 < digits_i then pad (\"0\" ^ s0) else s0",
			"  in",
			"  pad s",
			"let fastCodeAt (s : string) (index : int) : int = HxString.cca s index",
			"let unsafeCodeAt = fastCodeAt"
		].join("\n");
	}

	static function isStage3StringToolsPlaceholder(contents:String):Bool {
		final placeholder = "(* Generated by hxhx(stage3) bootstrap emitter *)";
		final trimmed = StringTools.trim(contents);
		if (trimmed == placeholder)
			return true;
		final lines = trimmed.split("\n").filter(l -> l != null && StringTools.trim(l).length > 0);
		return lines.length == 2 && lines[0] == placeholder && StringTools.startsWith(lines[1], "[@@@warning");
	}

	/**
		Retains the existing native DateTools duration overrides used by unit statics.
		Removing partial-body emission does not change these numeric operations.
	**/
	static function stage3DateToolsDurationBody(moduleName:String, nameRaw:String, argName:String):Null<String> {
		if (moduleName != "DateTools" || argName == null || argName.length == 0)
			return null;
		final arg = requireOcamlFunctionLocalValueIdent(argName);
		return switch (nameRaw) {
			case "seconds":
				"((" + arg + ") *. (1000.))";
			case "minutes":
				"(((" + arg + ") *. (60.)) *. (1000.))";
			case "hours":
				"((((" + arg + ") *. (60.)) *. (60.)) *. (1000.))";
			case "days":
				"(((((" + arg + ") *. (24.)) *. (60.)) *. (60.)) *. (1000.))";
			case _:
				null;
		}
	}

	static function patchStage3StringToolsShimForStage3(outAbs:String):Null<String> {
		final shimName = "StringTools";
		final shimFile = shimName + ".ml";
		final shimPath = haxe.io.Path.join([outAbs, shimFile]);
		final source = stringToolsBootstrapShimSourceForStage3();
		if (!sys.FileSystem.exists(shimPath)) {
			sys.io.File.saveContent(shimPath, source);
			return shimFile;
		}
		final contents = sys.io.File.getContent(shimPath);
		final isOldBootstrapShim = contents.indexOf("hxhx(stage3) bootstrap shim: StringTools.hex") != -1
			&& contents.indexOf("let startsWith") == -1;
		if (isStage3StringToolsPlaceholder(contents) || isOldBootstrapShim)
			sys.io.File.saveContent(shimPath, source);
		return null;
	}

	static function ocamlProfileBootstrapShimSourceForStage3():String {
		return [
			"(* hxhx(stage3) bootstrap shim: backend.OcamlProfile *)",
			"[@@@warning \"-20-27-32\"]",
			"let portable = \"portable\"",
			"let metal = \"metal\"",
			"let is_trim_code (code : int) : bool =",
			"  code = 32 || code = 9 || code = 13 || code = 10",
			"let trim_ascii (value : string) : string =",
			"  let start = Stdlib.ref 0 in",
			"  let stop = Stdlib.ref (HxString.length value) in",
			"  while !start < !stop && is_trim_code (HxRuntime.nullable_int_unwrap (HxString.charCodeAt value !start)) do",
			"    incr start",
			"  done;",
			"  while !stop > !start && is_trim_code (HxRuntime.nullable_int_unwrap (HxString.charCodeAt value (!stop - 1))) do",
			"    decr stop",
			"  done;",
			"  HxString.substr value !start (!stop - !start)",
			"let fromDefineValue (raw : Obj.t) : string =",
			"  if raw == HxRuntime.hx_null then portable else",
			"  let trimmed = trim_ascii (Obj.obj raw : string) in",
			"  if HxString.length trimmed = 0 then portable else",
			"  let normalized = HxString.toLowerCase trimmed () in",
			"  match normalized with",
			"  | \"portable\" -> portable",
			"  | \"metal\" -> metal",
			"  | _ -> HxType.hx_throw_typed_rtti",
			"      (Obj.repr ((\"invalid -D ocaml_profile=\" ^ HxString.toStdString (Obj.obj raw : string)) ^ \" (expected portable|metal)\"))",
			"      [\"Dynamic\"; \"String\"]",
			"let toDefineValue (profile : string) : string = profile"
		].join("\n");
	}

	static function patchStage3OcamlProfileShimForStage3(outAbs:String):Null<String> {
		final shimName = "Backend_OcamlProfile";
		final shimFile = shimName + ".ml";
		final shimPath = haxe.io.Path.join([outAbs, shimFile]);
		final source = ocamlProfileBootstrapShimSourceForStage3();
		if (!sys.FileSystem.exists(shimPath)) {
			sys.io.File.saveContent(shimPath, source);
			return shimFile;
		}
		final contents = sys.io.File.getContent(shimPath);
		if (contents.indexOf("let toDefineValue") == -1
			|| contents.indexOf("let fromDefineValue") == -1
			|| contents.indexOf("StringTools.trim") != -1)
			sys.io.File.saveContent(shimPath, source);
		return null;
	}

	static function macroContextLoadShimSourceForStage3():String {
		return [
			"[@@@warning \"-20\"]",
			"exception HxMacroApiUnavailable of string",
			"let __hxhx_macro_api_unavailable (f : string) : _ = raise (HxMacroApiUnavailable (\"hxhx(stage3): macro api unavailable: \" ^ f))",
			"let __hxhx_macro_defined_value (_key : Obj.t) : Obj.t = HxRuntime.hx_null",
			"let __hxhx_macro_defined (_key : Obj.t) : Obj.t = Obj.repr false",
			"let __hxhx_macro_resolve_path (v : Obj.t) : Obj.t =",
			"  let file : string = Obj.obj v in",
			"  let resolved =",
			"    if Sys.file_exists file then file",
			"    else",
			"      let in_src = Filename.concat \"src\" file in",
			"      if Sys.file_exists in_src then in_src else file",
			"  in",
			"  Obj.repr resolved",
			"let load (f : string) (nargs : int) : _ =",
			"  match (f, nargs) with",
			"  | (\"defined_value\", 1) -> Obj.magic (fun (key : Obj.t) -> __hxhx_macro_defined_value key)",
			"  | (\"defined\", 1) -> Obj.magic (fun (key : Obj.t) -> __hxhx_macro_defined key)",
			"  | (\"resolve_path\", 1) -> Obj.magic (fun (file : Obj.t) -> __hxhx_macro_resolve_path file)",
			"  | _ ->",
			"    match nargs with",
			"    | 0 -> Obj.magic (fun () -> __hxhx_macro_api_unavailable f)",
			"    | 1 -> Obj.magic (fun (_ : Obj.t) -> __hxhx_macro_api_unavailable f)",
			"    | 2 -> Obj.magic (fun (_ : Obj.t) (_ : Obj.t) -> __hxhx_macro_api_unavailable f)",
			"    | 3 -> Obj.magic (fun (_ : Obj.t) (_ : Obj.t) (_ : Obj.t) -> __hxhx_macro_api_unavailable f)",
			"    | _ -> Obj.magic (fun (_ : Obj.t) -> __hxhx_macro_api_unavailable f)"
		].join("\n");
	}

	static function patchStage3MacroContextLoadShimForStage3(outAbs:String):Void {
		final shimName = "Haxe_macro_Context";
		final shimFile = shimName + ".ml";
		final shimPath = haxe.io.Path.join([outAbs, shimFile]);
		if (!sys.FileSystem.exists(shimPath))
			return;
		final src = sys.io.File.getContent(shimPath);
		final from = "let load (f : string) (nargs : int) : _ = Eval_vm_Context.callMacroApi (f)";
		if (src.indexOf(from) == -1)
			return;
		sys.io.File.saveContent(shimPath, StringTools.replace(src, from, macroContextLoadShimSourceForStage3()));
	}

	/** Emit method statements and locals; buildExecutable controls only native compilation and linking. */
	public static function emitToDir(p:MacroExpandedProgram, outDir:String, buildExecutable:Bool = true,
			ocamlProfile:backend.OcamlProfile = backend.OcamlProfile.Portable):String {
		final previous = currentEnums;
		final previousCallables = currentCallables;
		final previousCallableFunction = currentCallableFunction;
		final previousRuntimeTypes = currentRuntimeTypes;
		final previousClassStorage = currentClassStorage;
		final previousTypedFunction = currentTypedFunction;
		final previousTypedInitializer = currentTypedInitializer;
		final previousLocalNames = currentFunctionLocalOcamlNames;
		final previousAbstractConstructor = currentAbstractConstructor;
		// A failed emit stops inside one function or initializer. Restore every
		// selection it made, so the next emit in this process starts clean.
		function restore():Void {
			currentAbstractConstructor = previousAbstractConstructor;
			currentEnums = previous;
			currentCallables = previousCallables;
			currentCallableFunction = previousCallableFunction;
			currentRuntimeTypes = previousRuntimeTypes;
			currentClassStorage = previousClassStorage;
			currentTypedFunction = previousTypedFunction;
			currentTypedInitializer = previousTypedInitializer;
			currentFunctionLocalOcamlNames = previousLocalNames;
		}
		currentRuntimeTypes = null;
		currentClassStorage = null;
		currentCallables = null;
		currentCallableFunction = null;
		currentEnums = new backend.ocaml.Stage3OcamlEnums(ocamlValueIdent, escapeOcamlString, ocamlTypeFromTy,
			type -> backend.ocaml.Stage3OcamlReferenceCarrier.select(type, currentClassStorage, ocamlTypeFromTy));
		var result:String;
		try {
			result = emitToDirWithEnumOwner(p, outDir, buildExecutable, ocamlProfile);
		} catch (error:haxe.io.Error) {
			restore();
			throw error;
		} catch (error:String) {
			restore();
			throw error;
		} catch (error:haxe.Exception) {
			restore();
			throw error;
		}
		currentEnums = previous;
		currentCallables = previousCallables;
		currentCallableFunction = previousCallableFunction;
		currentRuntimeTypes = previousRuntimeTypes;
		currentClassStorage = previousClassStorage;
		return result;
	}

	static function emitToDirWithEnumOwner(p:MacroExpandedProgram, outDir:String, buildExecutable:Bool, ocamlProfile:backend.OcamlProfile):String {
		final runtimeSrcDir = stage3RuntimeSourceDirectory();
		final runtimePaths = stage3RuntimePaths(runtimeSrcDir);

		EmitterStageDebug.traceStage3Phase("before_typed_modules");
		final typedModulesRaw = p.getTypedModules();
		EmitterStageDebug.traceStage3Phase("after_typed_modules_raw:" + typedModulesRaw.length);
		if (typedModulesRaw.length == 0)
			throw "stage3 emitter: empty typed module graph";

		final runtimeModuleNames = runtimeModuleNamesForStage3(runtimePaths);
		currentNonGeneratedModuleNames = runtimeModuleNames;

		function uniqueTypedModules(mods:Array<TypedModule>):Array<TypedModule> {
			if (mods == null || mods.length <= 1)
				return mods;
			final seen = new Map<String, Bool>();
			final out = new Array<TypedModule>();
			for (tm in mods) {
				if (tm == null)
					continue;
				final filePath = tm.getParsed().getFilePath();
				final moduleTypeName = moduleTypeNameFor(tm);
				final key = (filePath == null ? "" : filePath) + "::" + moduleTypeName;
				if (seen.exists(key))
					continue;
				seen.set(key, true);
				out.push(tm);
			}
			return out;
		}

		final typedModules = backend.ocaml.OcamlFieldUpdateLowering.lowerModules(uniqueTypedModules(typedModulesRaw));
		currentClassStorage = new backend.ocaml.Stage3OcamlClassStorage();
		EmitterStageDebug.traceStage3Phase("after_typed_modules_unique:" + typedModules.length);

		function moduleNameForDecl(decl:HxModuleDecl, moduleTypeName:String, typeName:String):String {
			final pkgRaw = decl == null ? "" : HxModuleDecl.getPackagePath(decl);
			final pkg = pkgRaw == null ? "" : StringTools.trim(pkgRaw);
			final parts = (pkg.length == 0 ? [] : pkg.split("."));
			final modName = StringTools.trim(moduleTypeName);
			// Haxe type paths for module-local helper types include the module name:
			//   `package.Module.Helper`
			// Emitted OCaml module: `Package_Module_Helper`.
			//
			// When `typeName == moduleTypeName`, this is the main type and we emit `Package_Type`.
			if (modName.length > 0 && !isUnknownTypeName(modName) && typeName != modName)
				parts.push(modName);
			parts.push(typeName);
			return ocamlModuleNameFromTypePathParts(parts);
		}

		// When the typed compilation includes stdlib `Lambda.hx`, emit the real Haxe
		// module instead of substituting the bring-up placeholder shim.
		var hasTypedLambda = false;
		for (tm in typedModules) {
			final projection = tm.getBackendProjection();
			final decl = projection.getDeclaration();
			for (cls in projection.getClasses()) {
				final outputModule = moduleNameForDecl(decl, moduleTypeNameFor(tm), HxClassDecl.getName(cls.getDeclaration()));
				if (outputModule == "Lambda" && !HxClassDecl.getIsExtern(cls.getDeclaration()))
					hasTypedLambda = true;
			}
		}
		if (hasTypedLambda)
			runtimeModuleNames.remove("Lambda");

		for (tm in typedModules) {
			final projection = tm.getBackendProjection();
			final decl = projection.getDeclaration();
			for (cls in projection.getClasses()) {
				final outputModule = moduleNameForDecl(decl, moduleTypeNameFor(tm), HxClassDecl.getName(cls.getDeclaration()));
				currentEnums.add(cls, outputModule, HxModuleDecl.getPackagePath(decl));
				if (cls.hasSemanticFacts())
					currentClassStorage.add(cls, runtimeModuleNames.exists(outputModule), outputModule);
			}
		}
		currentEnums.validate();
		currentCallables = new backend.ocaml.Stage3OcamlCallableProgram(typedModules, currentEnums, currentClassStorage);
		requireStage3XmlShimSurface(typedModules, moduleNameForDecl, runtimeModuleNames);
		currentRuntimeTypes = new backend.ocaml.Stage3OcamlRuntimeTypes(typedModules, currentClassStorage);

		traceEmitToDirEntry("emitToDir_enter");
		final outAbs = requireEmitToDirOutAbs(outDir);
		installEmitToDirProfile(ocamlProfile);
		ensureEmitToDirOutDir(outAbs);

		EmitterStageDebug.traceStage3Phase("emitToDir_before_generated_modules");
		final generatedPaths = emitGeneratedOcamlModulesForStage3(p, outAbs);
		EmitterStageDebug.traceStage3Phase("emitToDir_after_generated_modules:" + generatedPaths.length);
		EmitterStageDebug.traceStage3Phase("emitToDir_before_runtime_copy");
		copyStage3RuntimeForStage3(outAbs, runtimeSrcDir, runtimePaths);
		EmitterStageDebug.traceStage3Phase("emitToDir_after_runtime_copy:" + runtimePaths.length);
		EmitterStageDebug.traceStage3Phase("emitToDir_before_bootstrap_shims");
		for (shimPath in emitStage3BootstrapShimsForStage3(outAbs, !hasTypedLambda))
			generatedPaths.push(shimPath);
		EmitterStageDebug.traceStage3Phase("emitToDir_after_bootstrap_shims:" + generatedPaths.length);

		function emitEnum(classProjection:TypedBackendClassProjection, moduleName:String):Null<String> {
			final source = currentEnums.render(classProjection);
			if (source == null)
				return null;
			final path = haxe.io.Path.join([outAbs, moduleName + ".ml"]);
			sys.io.File.saveContent(path, source);
			return moduleName + ".ml";
		}

		// Map `<packagePath>:<ClassName>` to the OCaml module name we will emit.
		//
		// Why
		// - In Haxe, unqualified type names inside a package (e.g. `Util.foo()`) resolve to the
		//   current package by default.
		// - Our OCaml emission flattens `package.Class` to `Package_Class`, so we need a way to
		//   qualify those unqualified references during emission.
		final moduleNameByPkgAndClass:Map<String, String> = new Map();
		for (tm in typedModules) {
			final decl = tm.getBackendProjection().getDeclaration();
			final moduleTypeName = moduleTypeNameFor(tm);
			final pkgRaw = decl == null ? "" : HxModuleDecl.getPackagePath(decl);
			final pkg = pkgRaw == null ? "" : StringTools.trim(pkgRaw);
			final modName = StringTools.trim(moduleTypeName);
			for (cls in HxModuleDecl.getClasses(decl)) {
				final className = HxClassDecl.getName(cls);
				if (className == null || className.length == 0 || className == "Unknown")
					continue;
				final emitted = moduleNameForDecl(decl, moduleTypeName, className);

				// Key 1: `<pkg>:<ClassName>` for unqualified references (`Util.foo()`).
				//
				// Note: this is ambiguous for module-local helper types that share a short name
				// across modules, but it is a useful bring-up heuristic and matches prior behavior.
				final key = pkg + ":" + className;
				if (!moduleNameByPkgAndClass.exists(key))
					moduleNameByPkgAndClass.set(key, emitted);

				// Key 2: `<pkg>:<Module.Helper>` for module-local helper types referenced as
				// `Module.Helper` (upstream Gate1 uses this heavily, e.g. `MyMacro.MyRestMacro`).
				//
				// Why add this
				// - Our bootstrap expression emitter recognizes `<type path>.field` by extracting
				//   a dotted path from the expression tree (e.g. `MyMacro.MyRestMacro`).
				// - Without recording the module qualifier here, the emitter cannot qualify the
				//   path with the current package, and OCaml compilation fails with "Unbound module".
				final rel = (modName.length > 0 && !isUnknownTypeName(modName) && className != modName) ? (modName + "." + className) : className;
				final keyRel = pkg + ":" + rel;
				if (!moduleNameByPkgAndClass.exists(keyRel))
					moduleNameByPkgAndClass.set(keyRel, emitted);
			}
		}
		final moduleNameEntries = new Array<_ModuleNameEntry>();
		for (key in moduleNameByPkgAndClass.keys()) {
			final moduleName = moduleNameByPkgAndClass.get(key);
			if (moduleName != null)
				moduleNameEntries.push(new _ModuleNameEntry(key, moduleName));
		}
		currentModuleNameEntries = moduleNameEntries;
		final knownModuleNames:Map<String, Bool> = new Map();
		for (k in runtimeModuleNames.keys())
			knownModuleNames.set(k, true);
		for (entry in moduleNameEntries)
			knownModuleNames.set(entry.moduleName, true);
		currentKnownModuleNames = knownModuleNames;
		final runtimeOcamlModuleNames:Map<String, Bool> = new Map();
		for (path in runtimePaths)
			runtimeOcamlModuleNames.set(runtimeModuleNameFromPath(path), true);
		currentRuntimeOcamlModuleNames = runtimeOcamlModuleNames;
		/**
			Global exact-import aliases that are unique across the current typed graph.

			Why
			- Per-module import rewrites are the correct first choice, but Stage3 bring-up still has
			  a few paths where an explicitly imported short name can reach expression lowering without
			  the module-local import map being populated for that exact emission context.
			- When that happens inside a packaged module, the package-local fallback rewrites
			  `Assert.contains` to `Unit_Assert.contains`, which is wrong if the real import is
			  `utest.Assert`.

			How
			- Build a conservative global map only for exact (non-wildcard) uppercase imports whose
			  short name resolves to a single unique target across the typed graph.
			- Ambiguous short names are dropped entirely, so this remains a narrow compatibility
			  fallback rather than a broad “first match wins” resolver.
		**/
		final uniqueImportAliasByIdent:Map<String, String> = new Map();
		final ambiguousImportAliasIdents:Map<String, Bool> = new Map();
		for (tm in typedModules) {
			for (directive in tm.getEnv().getResolvedDirectives()) {
				if (!directive.getKind().match(TypeImport))
					continue;
				for (provider in directive.getProviders()) {
					final short = directive.getImportedTypeLocalName(provider);
					if (short == null || short.length == 0 || !isUpperStart(short))
						continue;
					final importModName = ocamlModuleNameFromTypePath(provider.getCanonicalName());
					if (importModName.length == 0 || importModName == short || ambiguousImportAliasIdents.exists(short))
						continue;
					final existing = uniqueImportAliasByIdent.get(short);
					if (existing == null) {
						uniqueImportAliasByIdent.set(short, importModName);
					} else if (existing != importModName) {
						uniqueImportAliasByIdent.remove(short);
						ambiguousImportAliasIdents.set(short, true);
					}
				}
			}
		}
		currentGlobalImportAliasByIdent = uniqueImportAliasByIdent;

		// Index static members by module name so a resolved `import Foo.Bar.*`
		// can expose the provider's declared names in OCaml output.
		//
		// Why
		// - Upstream `tests/RunCi.hx` uses `import runci.System.*` and refers to helpers like `infoMsg`
		//   without qualification.
		// - Shared typing has already proved which type owns the wildcard. This index
		//   answers the target-only question of which generated OCaml module contains
		//   each declared member; it does not repeat Haxe import lookup.
		//
		// How
		// - Collect public static members from each class's resolved semantic record.
		// - Exclude `@:noImportGlobal` members because Haxe deliberately withholds
		//   them from `import Provider.*` bare-name lookup.
		final staticMembersByModule:Map<String, Map<String, Bool>> = new Map();

		// Import-driven module alias index for call signature resolution.
		//
		// Why
		// - The Stage3 expression emitter lowers `Assert.floatEquals(...)` as a module access on the
		//   imported short name (`Assert`).
		// - The actual emitted provider module is the fully qualified one (e.g. `Utest_Assert`).
		// - Call signature lookups key off the OCaml callee expression string, so without alias
		//   signature entries we'd fail to detect optional-arg omissions for `Assert.*` calls.
		//
		// What
		// - `aliasShortsByTarget[targetMod] = [short1, short2, ...]`
		// - Used to record `Short.fn` signatures alongside `Target.fn` signatures.
		final aliasShortsByTarget:Map<String, Array<String>> = new Map();
		{
			final existingMods:Map<String, Bool> = new Map();
			for (k in runtimeModuleNames.keys())
				existingMods.set(k, true);
			for (tm in typedModules) {
				final decl = tm.getBackendProjection().getDeclaration();
				final moduleTypeName = moduleTypeNameFor(tm);
				for (cls in HxModuleDecl.getClasses(decl)) {
					final className = HxClassDecl.getName(cls);
					if (className == null || className.length == 0 || className == "Unknown")
						continue;
					final modName = moduleNameForDecl(decl, moduleTypeName, className);
					existingMods.set(modName, true);
				}
			}

			final deny:Map<String, Bool> = new Map();
			for (m in [
				"Array",
				"Buffer",
				"Bytes",
				"Char",
				"Filename",
				"Format",
				"Gc",
				"Hashtbl",
				"Int",
				"Int32",
				"Int64",
				"List",
				"Map",
				"Marshal",
				"Nativeint",
				"Obj",
				"Option",
				"Printexc",
				"Printf",
				"Queue",
				"Result",
				"Set",
				"Stack",
				"Stdlib",
				"Str",
				"String",
				"Sys",
				"Unix",
			])
				deny.set(m, true);

			final aliasByShort:Map<String, String> = new Map();
			for (tm in typedModules) {
				for (directive in tm.getEnv().getResolvedDirectives()) {
					if (!directive.getKind().match(TypeImport))
						continue;
					for (provider in directive.getProviders()) {
						final short = directive.getImportedTypeLocalName(provider);
						if (short == null || short.length == 0 || !isUpperStart(short) || deny.exists(short))
							continue;
						// Don't alias over a real provider.
						if (existingMods.exists(short))
							continue;
						final target = ocamlModuleNameFromTypePath(provider.getCanonicalName());
						if (target == null || target.length == 0 || target == short)
							continue;
						// Only alias to a provider that actually exists in this build output.
						if (!existingMods.exists(target))
							continue;
						if (!aliasByShort.exists(short))
							aliasByShort.set(short, target);
					}
				}
			}

			for (short in aliasByShort.keys()) {
				final target = aliasByShort.get(short);
				if (target == null || target.length == 0)
					continue;
				var arr = aliasShortsByTarget.get(target);
				if (arr == null) {
					arr = [];
					aliasShortsByTarget.set(target, arr);
				}
				if (arr.indexOf(short) == -1)
					arr.push(short);
			}

			// Keep exact-import alias stubs visible to the package-local fallback resolver.
			//
			// Why
			// - Stage3 later falls back from `Assert.contains(...)` to `Unit_Assert.contains(...)`
			//   whenever `Assert` is not recognized as a known emitted module.
			// - That is correct for true same-package helper types, but wrong when we also emit an
			//   exact-import alias stub such as `Assert.ml -> Utest_Assert`.
			// - Some upstream unit modules reach expression lowering without the module-local import
			//   alias map populated for that exact body, so the alias stub must also count as a
			//   "known module" to avoid bad package-local qualification.
			//
			// Non-goal
			// - This does not change import precedence. It only prevents the later same-package
			//   fallback from rewriting an already-valid short alias into a bogus package-local path.
			for (short in currentGlobalImportAliasByIdent.keys())
				currentKnownModuleNames.set(short, true);
			for (short in aliasByShort.keys())
				currentKnownModuleNames.set(short, true);
		}

		// Call signature index used by `exprToOcaml` to avoid OCaml partial application when the
		// Haxe call site omits optional/default/rest parameters.
		//
		// Keys match the emitted OCaml callee expression:
		// - Qualified: `ModuleName.fn`
		// - (Module-local unqualified keys are added per-module in `emitModule`.)
		final globalCallSigByCallee:Map<String, EmitterCallSig> = new Map();
		final importedSigModulesSeen:Map<String, Bool> = new Map();
		function recordFunctionSig(modName:String, fn:HxFunctionDecl):Void {
			final fnNameRaw = HxFunctionDecl.getName(fn);
			if (fnNameRaw == null || fnNameRaw.length == 0)
				return;
			final sig0 = callSigFromFunction(fn);
			final memberName = ocamlModuleValueIdent(modName, fnNameRaw);
			final key0 = modName + "." + memberName;
			globalCallSigByCallee.set(key0, sig0);
			// A super call or an exact-type call names the direct function of an
			// overridden method; it takes the same arguments as the dispatcher.
			if (currentClassStorage.virtuals.dispatchesInModule(modName, fnNameRaw))
				globalCallSigByCallee.set(modName
					+ "."
					+ ocamlModuleValueIdent(modName, backend.ocaml.Stage3OcamlVirtualDispatch.directName(fnNameRaw)), sig0);
			final aliasShorts = aliasShortsByTarget.get(modName);
			if (aliasShorts != null) {
				for (short in aliasShorts)
					globalCallSigByCallee.set(short + "." + memberName, sig0);
			}
		}
		for (tm in typedModules) {
			final decl = tm.getBackendProjection().getDeclaration();
			final moduleTypeName = moduleTypeNameFor(tm);
			for (typedClass in tm.getTypedClasses()) {
				final cls = typedClass.getSourceDeclaration();
				final semanticInfo = typedClass.getSemanticInfo();
				final className = HxClassDecl.getName(cls);
				if (className == null || className.length == 0 || className == "Unknown")
					continue;
				final modName = moduleNameForDecl(decl, moduleTypeName, className);

				final members:Map<String, Bool> = new Map();
				for (fn in HxClassDecl.getFunctions(cls)) {
					final declaration = semanticInfo == null ? null : semanticInfo.declarationForSource(fn);
					if (declaration != null
						&& declaration.getIsStatic()
						&& HxFunctionDecl.getVisibility(fn) == HxVisibility.Public
						&& !declaration.getNoImportGlobal())
						members.set(HxFunctionDecl.getName(fn), true);
				}
				for (field in HxClassDecl.getFields(cls)) {
					final fieldInfo = semanticInfo == null ? null : semanticInfo.fieldInfo(HxFieldDecl.getName(field));
					if (fieldInfo != null && fieldInfo.getIsStatic() && fieldInfo.getIsPublic() && !fieldInfo.getNoImportGlobal())
						members.set(HxFieldDecl.getName(field), true);
				}
				staticMembersByModule.set(modName, members);

				// Record qualified function signatures so call sites can:
				// - pack rest args (`...args:T`) into an array,
				// - and fill missing optional args with `null` to avoid partial application.
				for (fn in HxClassDecl.getFunctions(cls)) {
					final fnNameRaw = HxFunctionDecl.getName(fn);
					if (fnNameRaw == null || fnNameRaw.length == 0)
						continue;

					final fnArgs = HxFunctionDecl.getArgs(fn);
					final sig = callSigFromFunction(fn);
					EmitterStageDebug.traceCallSig(modName, ocamlValueIdent(fnNameRaw), fnArgs, sig.required, sig.fixed, sig.hasRest, sig.needsReceiver);
					recordFunctionSig(modName, fn);
				}
			}
			final tmFilePath = tm.getParsed().getFilePath();
			for (directive in tm.getEnv().getResolvedDirectives()) {
				for (provider in directive.getProviders()) {
					final imp = provider.getCanonicalName();
					if (imp.length == 0 || importedSigModulesSeen.exists(imp))
						continue;
					final resolvedImportFile = resolveImportedModuleFileFromContext(tmFilePath, imp);
					if (resolvedImportFile == null || !sys.FileSystem.exists(resolvedImportFile))
						continue;
					importedSigModulesSeen.set(imp, true);
					try {
						final importedSource = sys.io.File.getContent(resolvedImportFile);
						final importedParsed = ParserStage.parse(importedSource, resolvedImportFile);
						final importedDecl = importedParsed.getDecl();
						final importedModuleTypeName = expectedMainClassFromFile(resolvedImportFile);
						for (importedCls in HxModuleDecl.getClasses(importedDecl)) {
							final importedClassName = HxClassDecl.getName(importedCls);
							if (importedClassName == null || importedClassName.length == 0 || importedClassName == "Unknown")
								continue;
							final importedModName = moduleNameForDecl(importedDecl, importedModuleTypeName, importedClassName);
							for (fn in HxClassDecl.getFunctions(importedCls))
								recordFunctionSig(importedModName, fn);
						}
					} catch (_:haxe.Exception) {} catch (_:String) {}
				}
			}
		}

		function emitModule(tm:TypedModule, isRoot:Bool):{files:Array<String>, rootMain:Null<String>} {
			// Directory names must not discard declarations and effects needed by returns.

			final moduleProjection = tm.getBackendProjection();
			// The request plan admitted exact runtime type occurrences before output.
			// Each rendered predicate still resolves through its owning projection.
			final decl = moduleProjection.getDeclaration();
			final classes = moduleProjection.getClasses();
			// A typedef or imports-only module keeps its type facts without an
			// invented runtime class. The fallback main header is not an inventory.
			if (classes.length == 0)
				return {files: [], rootMain: null};
			final mainClass = HxModuleDecl.getMainClass(decl);
			final parsedMainName = HxClassDecl.getName(mainClass);
			final moduleTypeName = moduleTypeNameFor(tm);
			final className = moduleTypeName.length > 0 ? moduleTypeName : parsedMainName;
			final mainModuleName = moduleNameForDecl(decl, moduleTypeName, className);
			EmitterStageDebug.traceStage3Module("module", mainModuleName, tm.getParsed().getFilePath());

			// Import-driven resolution for `Int64.<field>` (Haxe `haxe.Int64` vs OCaml stdlib `Int64`).
			// A normal type import introduces the local name `Int64`. A static wildcard
			// import also names that owner in source (`import haxe.Int64.*`) and must keep
			// explicit `Int64.mul(...)` calls attached to Haxe's runtime module.
			function findInt64ImportTarget(directives:Array<TyModuleDirective>):Null<String> {
				if (directives == null)
					return null;
				for (directive in directives) {
					final isTypeImport = directive.getKind().match(TypeImport);
					final isStaticWildcard = directive.getKind().match(StaticWildcardImport);
					if (!isTypeImport && !isStaticWildcard)
						continue;
					for (provider in directive.getProviders()) {
						final base = provider.getCanonicalName();
						final parts = base.split(".");
						if (parts.length == 0 || parts[parts.length - 1] != "Int64")
							continue;
						if (isTypeImport && directive.getImportedTypeLocalName(provider) != "Int64")
							continue;
						final target = ocamlModuleNameFromTypePath(base);
						if (target != null && target.length > 0 && target != "Unknown")
							return target;
					}
				}
				return null;
			}

			final importInt64 = findInt64ImportTarget(tm.getEnv().getResolvedDirectives());

			inline function isTyNamed(t:Null<TyType>, expected:String):Bool {
				if (t == null)
					return false;
				return t.toString() == expected;
			}

			/**
				Best-effort expression type inference for static-field initializers.
			**/
			function inferExprTypeForStaticInit(expr:Null<HxExpr>, knownByIdent:Map<String, TyType>):TyType {
				switch (expr) {
					case EDiscardThen(_, continuation):
						return inferExprTypeForStaticInit(continuation, knownByIdent);
					case _:
				}
				inline function inferStaticAtom(e:Null<HxExpr>):TyType {
					if (e == null)
						return TyType.unknown();
					return switch (e) {
						case EInt(_):
							TyType.fromHintText("Int");
						case EFloat(_):
							TyType.fromHintText("Float");
						case EString(_):
							TyType.fromHintText("String");
						case EBool(_):
							TyType.fromHintText("Bool");
						case EIdent(name):
							final t = knownByIdent.get(name);
							t == null ? TyType.unknown() : t;
						case EArrayDecl(_), EArrayComprehension(_, _, _, _):
							TyType.fromHintText("Array");
						case _:
							TyType.unknown();
					}
				}
				if (expr == null)
					return TyType.unknown();
				return switch (expr) {
					case EInt(_):
						TyType.fromHintText("Int");
					case EFloat(_):
						TyType.fromHintText("Float");
					case EString(_):
						TyType.fromHintText("String");
					case EBool(_):
						TyType.fromHintText("Bool");
					case EIdent(name):
						final t = knownByIdent.get(name);
						t == null ? TyType.unknown() : t;
					case ETernary(_cond, thenExpr, elseExpr):
						final tt = inferStaticAtom(thenExpr);
						final te = inferStaticAtom(elseExpr);
						(!tt.isUnknown() && tt.toString() == te.toString()) ? tt : TyType.unknown();
					case EBinop(op, left, right):
						final lt = inferStaticAtom(left);
						final rt = inferStaticAtom(right);
						if (op == "+"
							&& (isTyNamed(lt,
								"String") || isTyNamed(rt,
									"String"))) TyType.fromHintText("String"); else if (op == "/"
							&& ((isTyNamed(lt, "Int") || isTyNamed(lt, "Float"))
								&& (isTyNamed(rt,
									"Int") || isTyNamed(rt,
										"Float")))) TyType.fromHintText("Float"); else if ((op == "+" || op == "-" || op == "*" || op == "%")
							&& isTyNamed(lt, "Int")
							&& isTyNamed(rt,
								"Int")) TyType.fromHintText("Int"); else if ((op == "+" || op == "-" || op == "*")
							&& (isTyNamed(lt, "Float") || isTyNamed(rt, "Float"))) TyType.fromHintText("Float"); else TyType.unknown();
					case EArrayDecl(_), EArrayComprehension(_, _, _, _):
						TyType.fromHintText("Array");
					case _:
						TyType.unknown();
				}
			}

			function inferStaticFieldType(field:HxFieldDecl, knownByIdent:Map<String, TyType>):TyType {
				final hinted = TyType.fromHintText(HxFieldDecl.getTypeHint(field));
				if (hinted != null && !hinted.isUnknown())
					return hinted;
				return inferExprTypeForStaticInit(HxFieldDecl.getInit(field), knownByIdent);
			}

			/** Install only the catalog paired with this exact initializer declaration. **/
			function installFieldLocalNames(cls:TypedBackendClassProjection, field:HxFieldDecl):Void {
				currentFunctionLocalOcamlNames = null;
				currentTypedInitializer = null;
				for (initializer in cls.getFieldInitializers())
					if (initializer.getDeclaration() == field) {
						currentTypedInitializer = initializer;
						currentFunctionLocalOcamlNames = new backend.ocaml.Stage3OcamlLocalNames(initializer.getLocalCatalog(),
							!HxFieldDecl.getIsStatic(field), ocamlValueIdent);
						return;
					}
			}

			/**
				Emit one class from its own typed projection, including module-local helpers.
				The projection keeps bodies paired with their exact parameters and locals.
				Only the selected root class may add the program's main invocation.
			**/
			function emitClass(classProjection:TypedBackendClassProjection, outputModuleName:String, isEntryPoint:Bool):Null<String> {
				final enumPath = emitEnum(classProjection, outputModuleName);
				if (enumPath != null)
					return enumPath;
				final emittedClass = classProjection.getDeclaration();
				final prevOcamlModule = currentOcamlModuleName;
				final prevModuleFilePath = currentModuleFilePath;
				final prevLocalCallSigCache = currentLocalCallSigCache;
				final prevInt64 = currentImportInt64;
				final prevInstanceFieldsByTypePath = currentInstanceFieldsByTypePath;
				final prevInstanceMethodsByTypePath = currentInstanceMethodsByTypePath;
				final moduleFilePath = tm.getParsed().getFilePath();
				final emittedClassName = HxClassDecl.getName(emittedClass);
				currentOcamlModuleName = outputModuleName;
				currentModuleFilePath = moduleFilePath;
				currentLocalCallSigCache = null;
				currentImportInt64 = importInt64;
				try {
					final typedFns = classProjection.getFunctions();
					// Refuse an unadapted haxe.Constraints.Function destination before any body is emitted.
					for (typedFunction in typedFns)
						backend.ocaml.Stage3OcamlFunctionBoundary.requireAdapted(typedFunction.getFunctionConstraintFlows(), [], [], moduleFilePath);
					for (typedInitializer in classProjection.getFieldInitializers())
						backend.ocaml.Stage3OcamlFunctionBoundary.requireAdapted(typedInitializer.getFunctionConstraintFlows(), [], [], moduleFilePath);
					final parsedFns = [for (projection in typedFns) projection.getDeclaration()];
					final projectionByName = new Map<String, TypedBackendFunctionProjection>();
					for (projection in typedFns) {
						final name = HxFunctionDecl.getName(projection.getDeclaration());
						if (projectionByName.exists(name))
							throw "Stage3 emitter found duplicate projected function name " + name;
						projectionByName.set(name, projection);
					}

					final instanceFieldsByTypePath = new Array<_InstanceFieldEntry>();
					final instanceMethodsByTypePath = new Array<_InstanceMethodEntry>();
					final declPkg = HxModuleDecl.getPackagePath(decl);
					for (cls in HxModuleDecl.getClasses(decl)) {
						final clsName = HxClassDecl.getName(cls);
						if (clsName == null || clsName.length == 0 || clsName == "Unknown")
							continue;
						final fields = new Array<HxFieldDecl>();
						for (f in HxClassDecl.getFields(cls))
							if (!HxFieldDecl.getIsStatic(f))
								fields.push(f);
						final methodNames = new Array<String>();
						for (fn in HxClassDecl.getFunctions(cls)) {
							if (HxFunctionDecl.getIsStatic(fn))
								continue;
							final fnName = HxFunctionDecl.getName(fn);
							if (fnName != null && fnName.length > 0)
								methodNames.push(fnName);
						}
						instanceFieldsByTypePath.push(new _InstanceFieldEntry(clsName, fields));
						instanceMethodsByTypePath.push(new _InstanceMethodEntry(clsName, methodNames));
						if (declPkg != null && declPkg.length > 0) {
							final keyPkg = declPkg + "." + clsName;
							instanceFieldsByTypePath.push(new _InstanceFieldEntry(keyPkg, fields));
							instanceMethodsByTypePath.push(new _InstanceMethodEntry(keyPkg, methodNames));
						}
					}
					currentInstanceFieldsByTypePath = instanceFieldsByTypePath;
					currentInstanceMethodsByTypePath = instanceMethodsByTypePath;

					final arityByName:Map<String, Int> = new Map();
					for (tf in typedFns) {
						final parsedFn = tf.getDeclaration();
						final name = HxFunctionDecl.getName(parsedFn);
						final isStaticFn = HxFunctionDecl.getIsStatic(parsedFn)
							|| HxFunctionDecl.getMetadata(parsedFn).indexOf("macro") >= 0;
						final extraThis = isStaticFn ? 0 : 1;
						arityByName.set(name, tf.getParameters().length + extraThis);
					}
					final fnReturnTypesByName:Map<String, TyType> = new Map();
					for (tf in typedFns)
						fnReturnTypesByName.set(HxFunctionDecl.getName(tf.getDeclaration()), tf.getReturnType());

					// Provide both:
					// - qualified signatures (all modules) for `Pkg_Mod.fn(...)` style calls,
					// - and unqualified signatures (this module) for `fn(...)` calls.
					final callSigByCallee:Map<String, EmitterCallSig> = new Map();
					for (k in globalCallSigByCallee.keys())
						callSigByCallee.set(k, globalCallSigByCallee.get(k));
					for (fn in parsedFns) {
						final fnNameRaw = HxFunctionDecl.getName(fn);
						if (fnNameRaw == null || fnNameRaw.length == 0)
							continue;
						final fnArgs = HxFunctionDecl.getArgs(fn);
						final sig = callSigFromFunction(fn);
						EmitterStageDebug.traceCallSig(outputModuleName, ocamlValueIdent(fnNameRaw), fnArgs, sig.required, sig.fixed, sig.hasRest,
							sig.needsReceiver);
						callSigByCallee.set(ocamlValueIdent(fnNameRaw), sig);
					}

					// Project resolved type and static-member imports to generated OCaml module names.
					// Haxe import meaning was selected earlier by shared typing.
					final staticImportByIdent:Map<String, String> = new Map();
					// Prefer module-local helper type aliases in the current module.
					//
					// Why
					// - Unqualified helper references like `Helper.ANSWER` inside `Main.hx` should bind to
					//   the emitted helper provider `Main_Helper`.
					// - A global short-name map can collide with similarly named helpers in other modules.
					//
					// How
					// - Seed this map with classes declared in the current module first, so subsequent
					//   wildcard-import resolution does not override local helper bindings.
					for (localCls in HxModuleDecl.getClasses(decl)) {
						final localName = HxClassDecl.getName(localCls);
						if (localName == null || localName.length == 0 || localName == "Unknown")
							continue;
						if (localName == emittedClassName)
							continue;
						staticImportByIdent.set(localName, moduleNameForDecl(decl, moduleTypeName, localName));
					}
					final moduleDirectives = tm.getEnv().getResolvedDirectives();
					for (offset in 0...moduleDirectives.length) {
						final directive = moduleDirectives[moduleDirectives.length - 1 - offset];
						switch (directive.getKind()) {
							case TypeImport:
								for (provider in directive.getProviders()) {
									final short = directive.getImportedTypeLocalName(provider);
									final importModName = ocamlModuleNameFromTypePath(provider.getCanonicalName());
									if (short != null && short.length > 0 && isUpperStart(short) && importModName.length > 0 && importModName != short
										&& !staticImportByIdent.exists(short))
										staticImportByIdent.set(short, importModName);
								}
							case StaticMemberImport(_):
								final provider = directive.getSingleProvider();
								final importModName = provider == null ? "" : ocamlModuleNameFromTypePath(provider.getCanonicalName());
								final localName = directive.getStaticLocalName();
								if (localName != null && localName.length > 0 && importModName.length > 0 && !staticImportByIdent.exists(localName))
									staticImportByIdent.set(localName, importModName);
							case StaticWildcardImport:
								final provider = directive.getSingleProvider();
								final importModName = provider == null ? "" : ocamlModuleNameFromTypePath(provider.getCanonicalName());
								if (importModName.length == 0)
									continue;
								final membersRaw:Map<String, Bool> = staticMembersByModule.get(importModName);
								if (membersRaw == null)
									continue;
								final memberKeys:Null<Iterator<String>> = membersRaw.keys();
								if (memberKeys == null)
									continue;
								for (name in memberKeys)
									if (!staticImportByIdent.exists(name))
										staticImportByIdent.set(name, importModName);
							case PackageWildcardImport | UsingType | Unresolved:
						}
					}

					final out = new Array<String>();
					out.push("(* Generated by hxhx(stage3) bootstrap emitter *)");
					// Keep bring-up output warning-clean under strict dune setups.
					// These warnings are common when we use `Obj.magic` / exception-return tricks.
					out.push("[@@@warning \"-21-26\"]");
					out.push("");

					if (classProjection.hasSemanticFacts()) {
						final registration = currentClassStorage.classRegistration(classProjection, escapeOcamlString);
						if (registration != null)
							out.push(registration);
					}
					final parsedFields = HxClassDecl.getFields(emittedClass);
					final instanceInitializers = classProjection.hasSemanticFacts() ? currentClassStorage.instanceInitializers(classProjection) : null;
					final emitParsedStaticFields = backend.ocaml.Stage3OcamlStaticStorage.emitsDeclaredStatics(outputModuleName);
					final staticFieldTypeByName:Map<String, TyType> = new Map();
					for (f in parsedFields) {
						if (!emitParsedStaticFields)
							continue;
						if (!HxFieldDecl.getIsStatic(f))
							continue;
						final fieldName = HxFieldDecl.getName(f);
						if (fieldName == null || fieldName.length == 0)
							continue;
						final inferred = inferStaticFieldType(f, staticFieldTypeByName);
						staticFieldTypeByName.set(fieldName, inferred == null ? TyType.unknown() : inferred);
					}

					// Stage 3 bring-up: static initializer ordering.
					//
					// Why
					// - Haxe allows `static final` initializers to call helper functions declared later in
					//   the class body.
					// - OCaml evaluates top-level `let` bindings in order, and does not allow a `let` value
					//   to reference a later `let rec` function group.
					//
					// How
					// - Detect the methods static initializers call or read as values
					//   (`backend.ocaml.OcamlPreludeReferences`), then follow those methods' references.
					// - Emit a small "prelude" `let rec ... and ...` group for those helper functions
					//   *before* emitting static `let` values.
					//
					// Constraints
					// - Prelude functions must not depend on static values (which are emitted later).
					final staticFieldNames:Map<String, Bool> = new Map();
					for (f in parsedFields) {
						if (!emitParsedStaticFields)
							continue;
						if (!HxFieldDecl.getIsStatic(f))
							continue;
						final n = HxFieldDecl.getName(f);
						if (n != null && n.length > 0)
							staticFieldNames.set(n, true);
					}

					// Method values count as well as calls: `map(shout)` needs `shout` before the static values.
					final ownsMethod = (method:TypedBackendMethodOccurrence) -> ocamlModuleNameFromTypePath(method.getDeclaration()
						.getOwner()
						.getCanonicalName()) == outputModuleName;
					final staticInitCalls:Map<String, Bool> = new Map();
					for (f in parsedFields) {
						if (!emitParsedStaticFields || !HxFieldDecl.getIsStatic(f) || HxFieldDecl.getInit(f) == null)
							continue;
						var initializer:Null<TypedBackendFieldInitializerProjection> = null;
						for (candidate in classProjection.getFieldInitializers())
							if (candidate.getDeclaration() == f)
								initializer = candidate;
						for (name in backend.ocaml.OcamlPreludeReferences.ofInitializer(HxFieldDecl.getInit(f), initializer, ownsMethod).calls.keys())
							staticInitCalls.set(name, true);
					}

					final fnNames:Map<String, Bool> = new Map();
					for (tf in typedFns) {
						final n = HxFunctionDecl.getName(tf.getDeclaration());
						if (n != null && n.length > 0)
							fnNames.set(n, true);
					}

					final preludeFnNames:Map<String, Bool> = new Map();
					if (instanceInitializers != null) {
						fnNames.set(instanceInitializers.getName(), true);
						for (initializer in classProjection.getFieldInitializers())
							if (initializer.getField().getIsStatic())
								for (dependency in currentClassStorage.constructorDependencies(initializer.getConstructorCatalog(), outputModuleName))
									staticInitCalls.set(dependency, true);
					}
					for (name in staticInitCalls.keys()) {
						if (!fnNames.exists(name))
							continue;
						if (name == "load")
							continue;
						preludeFnNames.set(name, true);
					}

					final fnCallsByName:Map<String, Map<String, Bool>> = new Map();
					final fnRefsStaticByName:Map<String, Bool> = new Map();
					function analyzeFn(nameRaw:String):Void {
						if (fnCallsByName.exists(nameRaw))
							return;
						final tf = projectionByName.get(nameRaw);
						final parsedFn = tf == null ? null : tf.getDeclaration();
						final calls:Map<String, Bool> = new Map();
						var refsStatic = false;
						if (instanceInitializers != null && nameRaw == instanceInitializers.getName()) {
							for (dependency in instanceInitializers.methodDependencies())
								calls.set(dependency, true);
							for (initializer in instanceInitializers.getFields())
								for (dependency in currentClassStorage.constructorDependencies(initializer.getConstructorCatalog(), outputModuleName))
									calls.set(dependency, true);
							refsStatic = instanceInitializers.referencesOwnStatics();
						}
						if (tf != null && parsedFn != null) {
							if (instanceInitializers != null)
								for (dependency in currentClassStorage.constructorDependencies(tf.getConstructorCatalog(), outputModuleName))
									calls.set(dependency, true);
							final references = backend.ocaml.OcamlPreludeReferences.ofFunction(tf, ownsMethod);
							for (n in references.calls.keys())
								calls.set(n, true);
							for (n in references.idents.keys()) {
								if (staticFieldNames.exists(n)) {
									refsStatic = true;
									break;
								}
							}
						}
						fnCallsByName.set(nameRaw, calls);
						fnRefsStaticByName.set(nameRaw, refsStatic);
					}

					// Close over unqualified call dependencies for prelude functions.
					var changed = true;
					while (changed) {
						changed = false;
						final keys = [for (k in preludeFnNames.keys()) k];
						for (nameRaw in keys) {
							analyzeFn(nameRaw);
							final callsRaw:Map<String, Bool> = fnCallsByName.get(nameRaw);
							if (callsRaw == null)
								continue;
							final callKeys:Null<Iterator<String>> = callsRaw.keys();
							if (callKeys == null)
								continue;
							for (callee in callKeys) {
								if (!fnNames.exists(callee))
									continue;
								if (callee == "load")
									continue;
								if (!preludeFnNames.exists(callee)) {
									preludeFnNames.set(callee, true);
									changed = true;
								}
							}
						}
					}

					// Drop any prelude candidates that depend on static values (they cannot be emitted
					// before static initializers without breaking OCaml scoping).
					for (nameRaw in [for (k in preludeFnNames.keys()) k]) {
						analyzeFn(nameRaw);
						if (fnRefsStaticByName.get(nameRaw) == true)
							preludeFnNames.remove(nameRaw);
					}

					var sawMain = false;
					final exceptions = new Array<String>();
					final returnExceptionNames = new Array<String>();

					function uniqueReturnExceptionName(nameRaw:String):String {
						final base = "HxReturn_" + escapeOcamlIdentPart(nameRaw);
						var suffix = 0;
						var candidate = base;
						while (returnExceptionNames.indexOf(candidate) >= 0) {
							suffix++;
							candidate = base + "_" + Std.string(suffix);
						}
						returnExceptionNames.push(candidate);
						return candidate;
					}

					// OCaml limitation (mutual recursion + polymorphism):
					// `let rec ... and ...` groups do not generalize polymorphic values the same way as
					// independent `let` bindings.
					//
					// In the macro API surface (notably `haxe.macro.Context`), a helper like `load`
					// is used to return many different function shapes:
					//   `load("defined")(1)(key)`  vs  `load("init_macros_done")(0)()`
					//
					// If `load` is emitted as an `and load ...` member of the same recursive group,
					// OCaml will try to unify all those instantiations and we get type errors like:
					//   "expected string but got unit" at zero-arg call sites.
					//
					// Bring-up fix:
					// - When emitting macro std modules, hoist `load` to an independent non-rec `let`
					//   binding before the main `let rec` group so it can be generalized.
					//
					final shouldHoistLoad = StringTools.startsWith(outputModuleName, "Haxe_macro_");
					if (shouldHoistLoad) {
						for (tf in typedFns) {
							final parsedFn = tf.getDeclaration();
							if (HxFunctionDecl.getName(parsedFn) != "load")
								continue;
							final nameRaw = HxFunctionDecl.getName(parsedFn);
							final args = tf.getParameters();
							final previousFunctionLocalTypeHints = currentFunctionLocalTypeHints;
							final previousFunctionShadowingValueNames = currentFunctionShadowingValueNames;
							final previousFunctionLocalOcamlNames = currentFunctionLocalOcamlNames;
							currentFunctionLocalOcamlNames = new backend.ocaml.Stage3OcamlLocalNames(tf.getLocalCatalog(), false, ocamlValueIdent);
							final previousTypedFunction = currentTypedFunction;
							currentTypedFunction = tf;
							final previousCallable = currentCallableFunction;
							currentCallableFunction = currentCallables.bind(tf, currentFunctionLocalOcamlNames);
							final exactLocalTypes:Map<String, TyType> = new Map();
							final exactShadowingNames:Map<String, Bool> = new Map();
							for (local in tf.getLocalCatalog().getEntries()) {
								exactLocalTypes.set(local.getProjectedName(), local.getBinding().getType());
								exactShadowingNames.set(local.getProjectedName(), true);
							}
							currentFunctionLocalTypeHints = exactLocalTypes;
							currentFunctionShadowingValueNames = exactShadowingNames;
							final ocamlArgs = args.length == 0 ? "()" : args.map(a -> "("
								+ requireOcamlFunctionLocalValueIdent(a.getProjectedName())
								+ " : "
								+ ocamlTypeFromTy(a.getBinding().getType())
								+ ")")
								.join(" ");
							var retTy = ocamlTypeFromTy(tf.getReturnType());
							retTy = stage3ReturnTypeOverride(outputModuleName, nameRaw, retTy);
							final allowed:Map<String, Bool> = new Map();
							final tyByIdent:Map<String, TyType> = new Map();
							for (a in args)
								allowed.set(a.getProjectedName(), true);
							for (a in args)
								tyByIdent.set(a.getProjectedName(), a.getBinding().getType());
							for (name in allowed.keys())
								if (tyByIdent.get(name) == null)
									tyByIdent.set(name, TyType.unknown());
							final body = tf.emitVerified(() -> callableDirectReturn(parsedFn.getFirstReturnExpr(),
								returnExprToOcaml(parsedFn.getFirstReturnExpr(), allowed, tf.getReturnType(), arityByName, tyByIdent, staticImportByIdent,
									HxModuleDecl.getPackagePath(decl), moduleNameByPkgAndClass, callSigByCallee)));

							out.push("let " + ocamlValueIdent(nameRaw) + " " + ocamlArgs + " : " + retTy + " = " + body);
							out.push("");
							currentFunctionLocalTypeHints = previousFunctionLocalTypeHints;
							currentFunctionShadowingValueNames = previousFunctionShadowingValueNames;
							currentFunctionLocalOcamlNames = previousFunctionLocalOcamlNames;
							currentTypedFunction = previousTypedFunction;
							currentCallableFunction = previousCallable;
							break;
						}
					}

					// Emit static-initializer helper functions before static values so static `let` bindings
					// can call them (Haxe semantics).
					final typedFnsPrelude = new Array<TypedBackendFunctionProjection>();
					for (tf in typedFns) {
						final nameRaw = HxFunctionDecl.getName(tf.getDeclaration());
						if (nameRaw == null || nameRaw.length == 0)
							continue;
						if (!preludeFnNames.exists(nameRaw))
							continue;
						typedFnsPrelude.push(tf);
					}

					/** Render every field with its own catalogs, then restore the surrounding executable context. */
					function emitInstanceFields():String {
						return instanceInitializers.render(initializer -> {
							final previousFunction = currentTypedFunction;
							final previousInitializer = currentTypedInitializer;
							final previousNames = currentFunctionLocalOcamlNames;
							final previousTypes = currentFunctionLocalTypeHints;
							final previousShadows = currentFunctionShadowingValueNames;
							final previousCallable = currentCallableFunction;
							currentTypedFunction = null;
							currentCallableFunction = null;
							installFieldLocalNames(classProjection, initializer.getDeclaration());
							final types = staticFieldTypeByName.copy();
							currentFunctionLocalTypeHints = new Map();
							currentFunctionShadowingValueNames = new Map();
							for (local in initializer.getLocalCatalog().getEntries()) {
								final name = local.getProjectedName();
								final type = local.getBinding().getType();
								types.set(name, type);
								currentFunctionLocalTypeHints.set(name, type);
								currentFunctionShadowingValueNames.set(name, true);
							}
							final expected = initializer.getField().getType();
							final floating = stage3IsFloatParamHint(expected.getDisplay());
							final value = floating ? exprToOcamlAsFloatValueStage3(initializer.getExpression(), arityByName, types, staticImportByIdent,
								HxModuleDecl.getPackagePath(decl), moduleNameByPkgAndClass,
								callSigByCallee) : exprToOcaml(initializer.getExpression(), arityByName, types, staticImportByIdent,
									HxModuleDecl.getPackagePath(decl), moduleNameByPkgAndClass, callSigByCallee);
							final stored = backend.ocaml.Stage3OcamlObjects.store(floating ? expected : initializer.getResultType(), value);
							currentTypedFunction = previousFunction;
							currentTypedInitializer = previousInitializer;
							currentFunctionLocalOcamlNames = previousNames;
							currentFunctionLocalTypeHints = previousTypes;
							currentFunctionShadowingValueNames = previousShadows;
							currentCallableFunction = previousCallable;
							return stored;
						}, escapeOcamlString);
					}

					function emitFnGroup(group:Array<TypedBackendFunctionProjection>, includeInitializers:Bool = false):Void {
						if (includeInitializers)
							out.push("let rec " + instanceInitializers.getName() + " (this_ : _) : unit = " + emitInstanceFields());
						for (i in 0...group.length) {
							final tf = group[i];
							final parsedFn = tf.getDeclaration();
							final nameRaw = HxFunctionDecl.getName(parsedFn);
							final name = ocamlValueIdent(nameRaw);
							EmitterStageDebug.traceStage3Phase("emit_fn_begin:" + outputModuleName + ":" + nameRaw);
							final previousFunctionName = currentFunctionName;
							currentFunctionName = nameRaw;
							final previousFunctionLocalTypeHints = currentFunctionLocalTypeHints;
							final previousFunctionShadowingValueNames = currentFunctionShadowingValueNames;
							final previousFunctionLocalOcamlNames = currentFunctionLocalOcamlNames;
							final previousRegionKey = currentPortableMetalizationRegionKey;
							currentPortableMetalizationRegionKey = backend.ocaml.PortableMetalizationPlanner.functionRegionKey(moduleFilePath,
								emittedClassName, nameRaw);
							if (name == "main")
								sawMain = true;

							final args = tf.getParameters();
							final isStaticFn = HxFunctionDecl.getIsStatic(parsedFn)
								|| HxFunctionDecl.getMetadata(parsedFn).indexOf("macro") >= 0;
							currentFunctionLocalOcamlNames = new backend.ocaml.Stage3OcamlLocalNames(tf.getLocalCatalog(), !isStaticFn, ocamlValueIdent);
							final previousTypedFunction = currentTypedFunction;
							currentTypedFunction = tf;
							final previousCallable = currentCallableFunction;
							currentCallableFunction = currentCallables.bind(tf, currentFunctionLocalOcamlNames);
							// An abstract constructor has no receiver: it returns the backing value it assigns to `this`.
							final abstractConstructor = isStaticFn
								|| currentClassStorage == null ? null : currentClassStorage.abstracts.body(tf, currentFunctionLocalOcamlNames);
							final headArgs = new Array<String>();
							if (!isStaticFn && abstractConstructor == null)
								headArgs.push("(this_ : _)");
							// An optional Int/Float/Bool parameter with a concrete default arrives in
							// the nullable carrier; Stage3OcamlFunctionDefaults unwraps it on entry.
							final defaultSlots = tf.hasDefaults() ? [for (value in tf.getDefaults()) value.slot] : [];
							for (slot in 0...args.length) {
								final a = args[slot];
								final carrierEntry = defaultSlots.indexOf(slot) >= 0
									&& backend.ocaml.Stage3OcamlNullablePrimitive.isCarrierParameter(a.getBinding().getType());
								headArgs.push("("
									+ requireOcamlFunctionLocalValueIdent(a.getProjectedName())
									+ " : "
									+ (carrierEntry ? "Obj.t" : ocamlTypeFromTy(a.getBinding().getType()))
									+ ")");
							}
							final ocamlArgs = headArgs.length == 0 ? "()" : headArgs.join(" ");

							var retTy = abstractConstructor != null ? "_" : ocamlTypeFromTy(tf.getReturnType());
							retTy = stage3ReturnTypeOverride(outputModuleName, nameRaw, retTy);
							final allowed:Map<String, Bool> = new Map();
							final tyByIdent:Map<String, TyType> = new Map();
							for (a in args)
								allowed.set(a.getProjectedName(), true);
							for (a in args)
								tyByIdent.set(a.getProjectedName(), a.getBinding().getType());
							if (!isStaticFn) {
								allowed.set("this", true);
								tyByIdent.set("this", TyType.fromHintText("Dynamic"));
							}
							for (tf2 in typedFns)
								allowed.set(HxFunctionDecl.getName(tf2.getDeclaration()), true);
							for (f in parsedFields)
								if (HxFieldDecl.getIsStatic(f)) {
									final fieldName = HxFieldDecl.getName(f);
									if (fieldName == null || fieldName.length == 0)
										continue;
									allowed.set(fieldName, true);
									if (tyByIdent.get(fieldName) == null || tyByIdent.get(fieldName).isUnknown()) {
										final inferred = staticFieldTypeByName.get(fieldName);
										tyByIdent.set(fieldName, inferred == null ? TyType.unknown() : inferred);
									}
								}

							final localTypeHints:Map<String, TyType> = new Map();
							for (local in tf.getLocalCatalog().getEntries())
								localTypeHints.set(local.getProjectedName(), local.getBinding().getType());
							currentFunctionLocalTypeHints = localTypeHints;
							final shadowingValueNames:Map<String, Bool> = new Map();
							for (localName in localTypeHints.keys())
								shadowingValueNames.set(localName, true);
							currentFunctionShadowingValueNames = shadowingValueNames;
							for (localName in localTypeHints.keys()) {
								if (localName == null || localName.length == 0)
									continue;
								final localTy = localTypeHints.get(localName);
								if (localTy == null)
									continue;
								final existing = tyByIdent.get(localName);
								if (existing == null || existing.isUnknown() || existing.toString() == "Dynamic" || existing.toString() == "Array")
									tyByIdent.set(localName, localTy);
							}
							for (name in allowed.keys())
								if (tyByIdent.get(name) == null)
									tyByIdent.set(name, TyType.unknown());

							final useStage3ModuleTypeNameBody = outputModuleName == "EmitterStage" && nameRaw == "moduleTypeNameFor";
							final useStage3HxhxMainJsRouteBody = outputModuleName == "Hxhx_Main"
								&& nameRaw == "shouldRouteStandardJsToNative";
							final useStage3WriteWaitStdioReplyBody = outputModuleName == "Hxhx_Stage3Compiler"
								&& nameRaw == "writeWaitStdioReply";
							final useStage3ReadConnectDisplayStdinBody = outputModuleName == "Hxhx_Stage3Compiler"
								&& nameRaw == "readConnectDisplayStdin";
							final useStage3RunWaitStdioBody = outputModuleName == "Hxhx_Stage3Compiler" && nameRaw == "runWaitStdio";
							final durationBody = args.length == 1 ? stage3DateToolsDurationBody(outputModuleName, nameRaw, args[0].getProjectedName()) : null;
							final interfaceDispatcher = !isStaticFn
								&& !HxFunctionDecl.getHasBody(parsedFn)
								&& currentClassStorage.dispatchesInterfaceMethods(classProjection);
							// A method that a subclass overrides keeps its body in a direct
							// function and gets a dispatcher under its own name.
							final virtualDispatcher = isStaticFn
								|| !HxFunctionDecl.getHasBody(parsedFn) ? null : currentClassStorage.virtualDispatcher(classProjection, nameRaw, {
									name: name,
									head: ocamlArgs,
									resultType: retTy,
									arguments: [
										for (argument in args)
											requireOcamlFunctionLocalValueIdent(argument.getProjectedName())
									],
									quote: escapeOcamlString
								});
							var body = if (interfaceDispatcher) {
								currentClassStorage.interfaces.dispatcherBody(nameRaw, [
									for (argument in args)
										requireOcamlFunctionLocalValueIdent(argument.getProjectedName())
								], retTy, escapeOcamlString);
							} else if (useStage3ModuleTypeNameBody) {
								moduleTypeNameForStage3OcamlBody();
							} else if (useStage3HxhxMainJsRouteBody) {
								hxhxMainShouldRouteStandardJsToNativeStage3OcamlBody();
							} else if (useStage3WriteWaitStdioReplyBody) {
								hxhxStage3WriteWaitStdioReplyStage3OcamlBody();
							} else if (useStage3ReadConnectDisplayStdinBody) {
								hxhxStage3ReadConnectDisplayStdinStage3OcamlBody();
							} else if (useStage3RunWaitStdioBody) {
								hxhxStage3RunWaitStdioStage3OcamlBody();
							} else if (durationBody != null) {
								durationBody;
							} else {
								tf.emitVerified(() -> {
									final rawBody = if (abstractConstructor != null) {
										final exc = uniqueReturnExceptionName(nameRaw);
										exceptions.push("exception " + exc + " of Obj.t");
										final previousAbstractConstructor = currentAbstractConstructor;
										currentAbstractConstructor = abstractConstructor;
										final statements = stmtListToOcaml(HxFunctionDecl.getBody(parsedFn), allowed, exc, eraseBoundary(arityByName),
											tyByIdent, eraseBoundary(staticImportByIdent), HxModuleDecl.getPackagePath(decl),
											eraseBoundary(moduleNameByPkgAndClass), eraseBoundary(callSigByCallee), localTypeHints, fnReturnTypesByName, null,
											[for (argument in args) argument.getProjectedName()]);
										currentAbstractConstructor = previousAbstractConstructor;
										abstractConstructor.render(statements, exc);
									} else {final exc = uniqueReturnExceptionName(nameRaw);
										exceptions.push("exception " + exc + " of Obj.t");
										final stmts = HxFunctionDecl.getBody(parsedFn);
										"((" //
										+ "try (let _ = "
										+ stmtListToOcaml(stmts, allowed, exc, eraseBoundary(arityByName), tyByIdent, eraseBoundary(staticImportByIdent),
											HxModuleDecl.getPackagePath(decl), eraseBoundary(moduleNameByPkgAndClass), eraseBoundary(callSigByCallee),
											localTypeHints, fnReturnTypesByName, null, [for (argument in args) argument.getProjectedName()])
										+ " in (Obj.magic 0)) "
										+ "with "
										+ exc
										+ " v -> (Obj.magic v)"
										+ ") : "
										+ retTy
										+ ")";
									};
									EmitterStageDebug.traceStage3Phase("emit_fn_after_body:" + outputModuleName + ":" + nameRaw);
									backend.ocaml.Stage3OcamlFunctionDefaults.render({
										projection: tf,
										names: currentFunctionLocalOcamlNames,
										body: rawBody,
										emit: (expression, actual, expected) -> {
											final value = stage3IsFloatParamHint(expected.getDisplay()) ? exprToOcamlAsFloatValueStage3(expression,
												arityByName, tyByIdent, staticImportByIdent, HxModuleDecl.getPackagePath(decl), moduleNameByPkgAndClass,
												callSigByCallee) : exprToOcaml(expression, arityByName, tyByIdent, staticImportByIdent,
													HxModuleDecl.getPackagePath(decl), moduleNameByPkgAndClass, callSigByCallee);
											return expected.isDynamic() ? backend.ocaml.Stage3OcamlObjects.store(actual, value) : value;
										}
									});
								});
							};

							final kw = i == 0 && !includeInitializers ? "let rec" : "and";
							final emittedName = virtualDispatcher == null ? name : ocamlValueIdent(backend.ocaml.Stage3OcamlVirtualDispatch.directName(nameRaw));
							out.push(kw + " " + emittedName + " " + ocamlArgs + " : " + retTy + " = " + body);
							if (virtualDispatcher != null) {
								out.push("");
								out.push(virtualDispatcher);
							}
							out.push("");
							EmitterStageDebug.traceStage3Phase("emit_fn_done:" + outputModuleName + ":" + nameRaw);
							currentFunctionName = previousFunctionName;
							currentFunctionLocalTypeHints = previousFunctionLocalTypeHints;
							currentFunctionShadowingValueNames = previousFunctionShadowingValueNames;
							currentFunctionLocalOcamlNames = previousFunctionLocalOcamlNames;
							currentPortableMetalizationRegionKey = previousRegionKey;
							currentTypedFunction = previousTypedFunction;
							currentCallableFunction = previousCallable;
						}
					}

					final initializerPrelude = instanceInitializers != null && preludeFnNames.exists(instanceInitializers.getName());
					if (typedFnsPrelude.length > 0 || initializerPrelude) {
						emitFnGroup(typedFnsPrelude, initializerPrelude);
					}

					// Emit class-scope static values (bootstrap subset).
					//
					// Why
					// - Upstream harness code relies on `static final` constants (Ints/Strings + simple if/switch).
					// - Without emitting these as OCaml `let` bindings, references collapse to bring-up poison.
					// Static initializers often refer to earlier static finals (e.g. `unitDir` refers to `repoDir`).
					// During bring-up we treat those names as "bound" incrementally to avoid collapsing them to poison.
					final staticTyByIdent:Map<String, TyType> = new Map();
					for (f in parsedFields) {
						if (!emitParsedStaticFields)
							continue;
						if (!HxFieldDecl.getIsStatic(f))
							continue;
						final nameRaw = HxFieldDecl.getName(f);
						if (nameRaw == null || nameRaw.length == 0)
							continue;
						final inferredType = staticFieldTypeByName.get(nameRaw);
						if (inferredType != null && staticTyByIdent.get(nameRaw) == null)
							staticTyByIdent.set(nameRaw, inferredType);
						final init = HxFieldDecl.getInit(f);
						installFieldLocalNames(classProjection, f);
						final storedOperand = init == null
							|| currentClassStorage == null ? null : currentClassStorage.statics.initializerOperand(outputModuleName, nameRaw, init);
						// A static without an initializer gets its Haxe default (null, 0, false, 0.0).
						final initOcaml = init == null ? (currentClassStorage == null ? null : currentClassStorage.staticDefault(classProjection,
							nameRaw)) : stage3StaticOperand(storedOperand == null ? Plain : storedOperand, init, arityByName, staticTyByIdent,
								staticImportByIdent, HxModuleDecl.getPackagePath(decl), moduleNameByPkgAndClass, callSigByCallee);
						currentFunctionLocalOcamlNames = null;
						currentTypedInitializer = null;
						final stored = currentClassStorage == null ? null : currentClassStorage.statics.declaration(outputModuleName, nameRaw, initOcaml);
						out.push(stored != null ? stored : "let " + ocamlValueIdent(nameRaw) + " = " + (initOcaml == null ? "(Obj.magic 0)" : initOcaml));
						if (staticTyByIdent.get(nameRaw) == null)
							staticTyByIdent.set(nameRaw, TyType.unknown());
					}
					if (emitParsedStaticFields && parsedFields.length > 0)
						out.push("");

					final typedFnsRest = new Array<TypedBackendFunctionProjection>();
					for (tf in typedFns) {
						final functionName = HxFunctionDecl.getName(tf.getDeclaration());
						if (shouldHoistLoad && functionName == "load")
							continue;
						if (preludeFnNames.exists(functionName))
							continue;
						typedFnsRest.push(tf);
					}

					final initializerRest = instanceInitializers != null && !initializerPrelude;
					if (typedFnsRest.length > 0 || initializerRest) {
						// Stage 3 bring-up: avoid putting *every* function in a single `let rec ... and ...` group.
						//
						// Why
						// - In OCaml, values in a recursive group are *monomorphic within the group*.
						// - Upstream test harnesses frequently call helpers like `isTrue(v:Dynamic, ...)` with
						//   different `v` types (Int, Float, String, ...). If `testIs` and `isTrue` live in the
						//   same recursive group, OCaml will unify `v` to the first use (e.g. `int`) and later
						//   calls (e.g. `2.`) fail to typecheck.
						//
						// How
						// - Build a best-effort call graph between module-local functions.
						// - Emit strongly-connected components (SCCs) as separate recursive groups.
						//   - SCC size > 1: `let rec ... and ...` (mutual recursion)
						//   - SCC size == 1: `let rec f ...` (still recursive, but isolated so it can be
						//     generalized before later bindings use it)
						//
						// This keeps output deterministic and matches OCaml scoping rules:
						// callers must come *after* callees unless they share a recursive group.
						final initializerIndex = initializerRest ? typedFnsRest.length : -1;
						final nRest = typedFnsRest.length + (initializerRest ? 1 : 0);
						final restIndexByName = new haxe.ds.StringMap<Int>();
						for (i in 0...typedFnsRest.length) {
							final nm = HxFunctionDecl.getName(typedFnsRest[i].getDeclaration());
							if (nm != null && nm.length > 0)
								restIndexByName.set(nm, i);
						}
						if (initializerRest)
							restIndexByName.set(instanceInitializers.getName(), initializerIndex);

						final edges = new Array<Array<Int>>();
						final revEdges = new Array<Array<Int>>();
						for (_ in 0...nRest) {
							edges.push([]);
							revEdges.push([]);
						}

						// Deduplicate edges per caller using an integer stamp array.
						final seenStamp = new Array<Int>();
						seenStamp.resize(nRest);
						for (i in 0...nRest)
							seenStamp[i] = 0;

						for (i in 0...nRest) {
							// Field helpers are real initializer executables, not fabricated Haxe methods.
							if (instanceInitializers != null) {
								final name = i == initializerIndex ? instanceInitializers.getName() : HxFunctionDecl.getName(typedFnsRest[i].getDeclaration());
								analyzeFn(name);
								for (dependency in fnCallsByName.get(name).keys()) {
									final target = restIndexByName.get(dependency);
									if (target != null && target != i && edges[i].indexOf(target) < 0) {
										seenStamp[target] = i + 1;
										edges[i].push(target);
										revEdges[target].push(i);
									}
								}
								if (i == initializerIndex)
									continue;
							}
							final projection = typedFnsRest[i];
							final localCatalog = projection.getLocalCatalog();
							final stamp = i + 1;
							function depend(name:Null<String>):Void {
								if (name == null || name.length == 0 || !restIndexByName.exists(name))
									return;
								final j = restIndexByName.get(name);
								if (j != null && j != i && seenStamp[j] != stamp) {
									seenStamp[j] = stamp;
									edges[i].push(j);
									revEdges[j].push(i);
								}
							}
							// Search with the shared source walk, so every node the body emitter renders is
							// searched, including the groups, declarations and loops made by inline lowering.
							// A reference to a local function is a dependency whether it is called or read
							// as a value: a later separate binding is not in scope in OCaml.
							TypedBackendSourceWalk.functionDeclaration(projection.getDeclaration(), e -> {
								// Typed method values (`this.method`, a bare `method`, or a static capture) emit the
								// owner's binding by name, exactly as the method-value renderer selects it.
								final methodValue = projection.findMethodUse(e);
								if (methodValue != null) {
									final declaration = methodValue.getDeclaration();
									if (ocamlModuleNameFromTypePath(declaration.getOwner().getCanonicalName()) == outputModuleName)
										depend(declaration.getSignature().getName());
								}
								switch (e) {
									case EIdent(name) if (localCatalog.findByProjectedName(name) == null):
										depend(name);
									// A lexical callback does not depend on a same-named method.
									case ECall(EIdent(name), _) if (localCatalog.findByProjectedName(name) != null):
									case ECall(_, _):
										depend(backend.ocaml.OcamlLocalCallDependency.calleeName(e));
									// `new` lowers through the class constructor helper (`new_`).
									case ENew(_, _):
										depend("new");
									case _:
								}
							},
								statement -> if (statement.match(STargetScope(_, _,
									_))) throw "native target scope is not valid in this source or target phase");
						}

						// Kosaraju SCC on the function dependency graph.
						final visited = new Array<Int>();
						visited.resize(nRest);
						for (i in 0...nRest)
							visited[i] = 0;
						final order = new Array<Int>();

						for (v in 0...nRest) {
							if (visited[v] != 0)
								continue;
							final stackNode = new Array<Int>();
							final stackEdgeIdx = new Array<Int>();
							stackNode.push(v);
							stackEdgeIdx.push(0);
							visited[v] = 1;
							while (stackNode.length > 0) {
								final top = stackNode.length - 1;
								final node = stackNode[top];
								final ei = stackEdgeIdx[top];
								final adj = edges[node];
								if (adj != null && ei < adj.length) {
									final w = adj[ei];
									stackEdgeIdx[top] = ei + 1;
									if (visited[w] == 0) {
										visited[w] = 1;
										stackNode.push(w);
										stackEdgeIdx.push(0);
									}
								} else {
									order.push(node);
									stackNode.pop();
									stackEdgeIdx.pop();
								}
							}
						}

						final compId = new Array<Int>();
						compId.resize(nRest);
						for (i in 0...nRest)
							compId[i] = -1;
						final comps = new Array<Array<Int>>();

						var oi = order.length - 1;
						while (oi >= 0) {
							final v = order[oi];
							oi -= 1;
							if (compId[v] != -1)
								continue;

							final cid = comps.length;
							final nodes = new Array<Int>();
							final stack = new Array<Int>();
							stack.push(v);
							compId[v] = cid;

							while (stack.length > 0) {
								final x = stack.pop();
								nodes.push(x);
								final radj = revEdges[x];
								if (radj != null) {
									for (w in radj) {
										if (compId[w] == -1) {
											compId[w] = cid;
											stack.push(w);
										}
									}
								}
							}

							comps.push(nodes);
						}

						final nComp = comps.length;
						final compAdj = new Array<Array<Int>>();
						final indeg = new Array<Int>();
						compAdj.resize(nComp);
						indeg.resize(nComp);
						for (c in 0...nComp) {
							compAdj[c] = [];
							indeg[c] = 0;
						}

						// Dedup comp edges via a dense stamp table (nComp is small per module).
						final compEdgeSeen = new Array<Int>();
						compEdgeSeen.resize(nComp * nComp);
						for (k in 0...compEdgeSeen.length)
							compEdgeSeen[k] = 0;

						for (i in 0...nRest) {
							final callerComp = compId[i];
							final adj = edges[i];
							if (adj == null)
								continue;
							for (j in adj) {
								final calleeComp = compId[j];
								if (callerComp == calleeComp)
									continue;
								// Emit callee SCC before caller SCC.
								final src = calleeComp;
								final dst = callerComp;
								final key = src * nComp + dst;
								if (compEdgeSeen[key] != 0)
									continue;
								compEdgeSeen[key] = 1;
								compAdj[src].push(dst);
								indeg[dst] += 1;
							}
						}

						final q = new Array<Int>();
						for (c in 0...nComp)
							if (indeg[c] == 0)
								q.push(c);
						var qi = 0;
						final compOrder = new Array<Int>();
						while (qi < q.length) {
							final c = q[qi];
							qi += 1;
							compOrder.push(c);

							final outs = compAdj[c];
							if (outs != null) {
								for (d in outs) {
									indeg[d] -= 1;
									if (indeg[d] == 0)
										q.push(d);
								}
							}
						}

						// Safety fallback: if something went wrong, emit everything in one group.
						// (Don't emit partial SCC order and then re-emit; that would duplicate definitions.)
						if (compOrder.length != nComp) {
							emitFnGroup(typedFnsRest, initializerRest);
						} else {
							for (c in compOrder) {
								final nodes = comps[c];
								// Deterministic order within the SCC: preserve original function order by sorting indices.
								if (nodes != null && nodes.length > 1) {
									var si = 1;
									while (si < nodes.length) {
										final key = nodes[si];
										var sj = si - 1;
										while (sj >= 0 && nodes[sj] > key) {
											nodes[sj + 1] = nodes[sj];
											sj -= 1;
										}
										nodes[sj + 1] = key;
										si += 1;
									}
								}

								final group = new Array<TypedBackendFunctionProjection>();
								if (nodes != null)
									for (idx in nodes)
										if (idx != initializerIndex)
											group.push(typedFnsRest[idx]);
								final includeInitializers = nodes != null && nodes.indexOf(initializerIndex) >= 0;
								if (group.length > 0 || includeInitializers)
									emitFnGroup(group, includeInitializers);
							}
						}
					}

					if (exceptions.length > 0) {
						// Prepend exceptions so the `try ... with` clauses can reference them.
						out.insert(2, exceptions.join("\n") + "\n");
					}

					// Every function value passed as haxe.Constraints.Function was adapted.
					for (typedFunction in classProjection.getFunctions())
						backend.ocaml.Stage3OcamlFunctionBoundary.requireAdapted([], typedFunction.getFunctionConstraintArguments(),
							currentClassStorage.adaptedFunctionArguments, moduleFilePath, typedFunction.getFunctionConstraintLocalWrites(),
							typedFunction.getFunctionConstraintCasts());
					for (typedInitializer in classProjection.getFieldInitializers())
						backend.ocaml.Stage3OcamlFunctionBoundary.requireAdapted([], typedInitializer.getFunctionConstraintArguments(),
							currentClassStorage.adaptedFunctionArguments, moduleFilePath, typedInitializer.getFunctionConstraintLocalWrites(),
							typedInitializer.getFunctionConstraintCasts());

					// After every method is defined, and before `main` can allocate an instance.
					final methodTable = currentClassStorage.methodTable(classProjection, outputModuleName, ocamlModuleValueIdent, escapeOcamlString);
					if (methodTable != null) {
						out.push(methodTable);
						out.push("");
					}
					final reflectionTable = classProjection.hasSemanticFacts() ? currentClassStorage.reflectionMethodTable(classProjection, outputModuleName,
						ocamlModuleValueIdent, escapeOcamlString) : null;
					if (reflectionTable != null) {
						out.push(reflectionTable);
						out.push("");
					}
					final stringifier = currentClassStorage.stringifierRegistration(classProjection, outputModuleName, ocamlModuleValueIdent,
						escapeOcamlString);
					if (stringifier != null) {
						out.push(stringifier);
						out.push("");
					}

					if (isEntryPoint && sawMain) {
						out.push("let () = ignore (main ())");
						out.push("");
					}

					final mlPath = haxe.io.Path.join([outAbs, outputModuleName + ".ml"]);
					sys.io.File.saveContent(mlPath, out.join("\n"));
					currentOcamlModuleName = prevOcamlModule;
					currentModuleFilePath = prevModuleFilePath;
					currentLocalCallSigCache = prevLocalCallSigCache;
					currentImportInt64 = prevInt64;
					currentInstanceFieldsByTypePath = prevInstanceFieldsByTypePath;
					currentInstanceMethodsByTypePath = prevInstanceMethodsByTypePath;
					return outputModuleName + ".ml";
				} catch (e:TyperError) {
					currentOcamlModuleName = prevOcamlModule;
					currentModuleFilePath = prevModuleFilePath;
					currentLocalCallSigCache = prevLocalCallSigCache;
					currentImportInt64 = prevInt64;
					currentInstanceFieldsByTypePath = prevInstanceFieldsByTypePath;
					currentInstanceMethodsByTypePath = prevInstanceMethodsByTypePath;
					throw e;
				} catch (e:String) {
					currentOcamlModuleName = prevOcamlModule;
					currentModuleFilePath = prevModuleFilePath;
					currentLocalCallSigCache = prevLocalCallSigCache;
					currentImportInt64 = prevInt64;
					currentInstanceFieldsByTypePath = prevInstanceFieldsByTypePath;
					currentInstanceMethodsByTypePath = prevInstanceMethodsByTypePath;
					throw e;
				}
			}

			final files = new Array<String>();
			var rootMain:Null<String> = null;
			EmitterStageDebug.traceStage3Phase("emit_module_begin:" + className);

			// Preserve primary-first emission when a real primary class exists.
			// A typedef can instead own the module name while executable helpers
			// retain their exact declarations and module-qualified native names.
			final primary = classes.filter(projection -> HxClassDecl.getName(projection.getDeclaration()) == className);
			if (primary.length > 1)
				throw "Stage3 emitter has duplicate primary class projections";
			if (primary.length == 1) {
				classes.remove(primary[0]);
				classes.unshift(primary[0]);
			}
			for (projection in classes) {
				final declaration = projection.getDeclaration();
				final name = HxClassDecl.getName(declaration);
				final isPrimary = name == className;
				final outputModule = moduleNameForDecl(decl, moduleTypeName, name);
				// `requireEmittedMethodBody` relies on this exact skip rule.
				// `@:genericBuild` declarations are compile-time macro templates (`KGenericBuild`)
				// and never emit runtime modules; only their expanded concrete types do.
				if (runtimeModuleNames.exists(outputModule)
					|| currentCallables.externs.ownsClass(projection)
					|| TyGenericBuildRequest.TyGenericBuildHelper.extractMetadataExpr(HxClassDecl.getMetadata(declaration)) != null)
					continue;
				EmitterStageDebug.traceStage3Module(isPrimary ? "main" : "helper", outputModule, tm.getParsed().getFilePath());
				final path = emitClass(projection, outputModule, isPrimary && isRoot);
				if (path != null) {
					files.push(path);
					if (isPrimary && isRoot)
						rootMain = path;
				}
			}
			EmitterStageDebug.traceStage3Phase("emit_module_done:" + className + ":" + files.length);

			return {files: files, rootMain: rootMain};
		}

		// Emit dependencies first, but link the root module last so its `let () = main ()`
		// runs after all referenced compilation units are linked.
		final emittedModulePaths = new Array<String>();
		var rootMainPath:Null<String> = null;
		final deps = typedModules.slice(1);
		for (tm in deps) {
			final r = emitModule(tm, false);
			for (f in r.files)
				emittedModulePaths.push(f);
		}
		EmitterStageDebug.traceStage3Phase("after_emit_deps:" + emittedModulePaths.length);
		final rr = emitModule(typedModules[0], true);
		for (f in rr.files)
			emittedModulePaths.push(f);
		rootMainPath = rr.rootMain;
		EmitterStageDebug.traceStage3Phase("after_emit_root:" + emittedModulePaths.length);

		final stringToolsShimPath = try patchStage3StringToolsShimForStage3(outAbs) catch (_:haxe.io.Error) null catch (_:String) null;
		if (stringToolsShimPath != null)
			generatedPaths.push(stringToolsShimPath);
		EmitterStageDebug.traceStage3Phase("after_shim_stringtools");
		final ocamlProfileShimPath = try patchStage3OcamlProfileShimForStage3(outAbs) catch (_:haxe.io.Error) null catch (_:String) null;
		if (ocamlProfileShimPath != null)
			generatedPaths.push(ocamlProfileShimPath);
		EmitterStageDebug.traceStage3Phase("after_shim_ocaml_profile");

		// Stage 3 safety: avoid segfault-shaped behavior in generated macro context wrappers.
		//
		// Why
		// - Upstream display workloads execute code paths that call `haxe.macro.Context.*` wrappers.
		// - At this bring-up rung, macro API plumbing is still placeholder-heavy.
		// - Calling placeholder values as curried OCaml functions can crash with EXC_BAD_ACCESS.
		//
		// What
		// - Rewrite the generated `Haxe_macro_Context.load` binding to return arity-aware
		//   fail-fast closures that raise a deterministic exception instead of crashing.
		patchStage3MacroContextLoadShimForStage3(outAbs);
		EmitterStageDebug.traceStage3Phase("after_shim_macro_context");
		// Stage 3 warning-20 noise control:
		// add warning-20 suppression to generated modules where placeholder
		// arity intentionally diverges during bring-up (macro bridge + syntax shims).
		{
			final macroShimNames = ["Haxe_macro_Compiler", "Haxe_macro_TypeTools", "Php_Syntax"];
			for (shimName in macroShimNames) {
				final shimFile = shimName + ".ml";
				final shimPath = haxe.io.Path.join([outAbs, shimFile]);
				try {
					if (!sys.FileSystem.exists(shimPath))
						continue;
					final src = sys.io.File.getContent(shimPath);
					if (src.indexOf("[@@@warning \"-20\"]") != -1)
						continue;
					final marker = "(* Generated by hxhx(stage3) bootstrap emitter *)";
					final patched = src.indexOf(marker) != -1 ? StringTools.replace(src, marker,
						marker + "\n[@@@warning \"-20\"]") : ("[@@@warning \"-20\"]\n" + src);
					sys.io.File.saveContent(shimPath, patched);
				} catch (_:haxe.io.Error) {} catch (_:String) {}
			}
		}
		EmitterStageDebug.traceStage3Phase("after_shim_warning20");

		// Stage 3 bring-up: haxe.xml.Parser belongs to the Xml shim family, so its std
		// body is never emitted. Provide the members that family declares for it.
		{
			final shimFile = "Haxe_xml_Parser.ml";
			sys.io.File.saveContent(haxe.io.Path.join([outAbs, shimFile]),
				"(* hxhx(stage3) bootstrap shim: haxe.xml.Parser.parse *)\n"
				+ "[@@@warning \"-21-26\"]\n"
				+ "let escapes : _ = (Obj.magic 0)\n"
				+ "let parse (_s : string) : _ = (Obj.magic 0)\n");
			generatedPaths.push(shimFile);
		}
		EmitterStageDebug.traceStage3Phase("after_shim_xml_parser");

		// Stage 3 bring-up: upstream unit fixtures use `Xml.*` helpers (e.g. `Xml.createElement`).
		// Xml belongs to the shim family, so its std body is never emitted. Provide the
		// constructors and the nodeName/nodeValue accessors so emit-only programs link.
		{
			final shimFile = "Xml.ml";
			sys.io.File.saveContent(haxe.io.Path.join([outAbs, shimFile]),
				"(* hxhx(stage3) bootstrap shim: Xml helpers *)\n"
				+ "[@@@warning \"-21-26\"]\n"
				+ "let createElement (_name : string) : _ = (Obj.magic 0)\n"
				+ "let createPCData (_data : string) : _ = (Obj.magic 0)\n"
				+ "let createCData (_data : string) : _ = (Obj.magic 0)\n"
				+ "let createDocType (_data : string) : _ = (Obj.magic 0)\n"
				+ "let createProcessingInstruction (_data : string) : _ = (Obj.magic 0)\n"
				+ "let createComment (_data : string) : _ = (Obj.magic 0)\n"
				+ "let createDocument () : _ = (Obj.magic 0)\n"
				+ "let get_nodeName (_xml : _) : string = (Obj.magic 0)\n"
				+ "let set_nodeName (_xml : _) (value : string) : string = value\n"
				+ "let get_nodeValue (_xml : _) : string = (Obj.magic 0)\n"
				+ "let set_nodeValue (_xml : _) (value : string) : string = value\n");
			generatedPaths.push(shimFile);
		}
		EmitterStageDebug.traceStage3Phase("after_shim_xml");

		// Stage 3 bring-up: upstream `php/Boot.hx` can emit unary minus over `php.Const.INF`
		// through expression paths that still infer an int operator, yielding:
		//   `(-(Php_Const.iNF))`
		// which OCaml rejects in float contexts.
		//
		// Normalize this known shape to a float-safe form in the generated unit so Gate1 can
		// keep progressing while emitter-side float inference is tightened.
		{
			final shimPath = haxe.io.Path.join([outAbs, "Php_Boot.ml"]);
			if (sys.FileSystem.exists(shimPath)) {
				final src = sys.io.File.getContent(shimPath);
				final patched = StringTools.replace(src, "(-(Php_Const.iNF))", "(-.(Obj.magic Php_Const.iNF : float))");
				if (patched != src)
					sys.io.File.saveContent(shimPath, patched);
			}
		}
		EmitterStageDebug.traceStage3Phase("after_shim_php_boot");

		// Stage 3 bring-up: explicit imports like `import haxe.CallStack;` allow referring to the
		// type/module as `CallStack` in Haxe source.
		//
		// Our bootstrap emitter does not yet fully resolve imported type short names to their
		// emitted OCaml module names, so `CallStack.toString(...)` would otherwise compile to an
		// unbound OCaml module access.
		//
		// Provide a tiny alias shim when needed. This is intentionally narrow: we add only the
		// module required by Gate1/utest, and avoid a broad aliasing scheme that could shadow
		// OCaml stdlib modules (e.g. `List`) during bring-up.
		if (Lambda.exists(emittedModulePaths, path -> haxe.io.Path.withoutDirectory(path) == "Haxe_CallStack.ml")) {
			final shimName = "CallStack";
			final shimFile = shimName + ".ml";
			final shimPath = haxe.io.Path.join([outAbs, shimFile]);
			// Only this compilation's emitted modules establish provider availability.
			// A stale file in the output directory must not introduce a dependency.
			if (!Lambda.exists(emittedModulePaths, path -> haxe.io.Path.withoutDirectory(path) == shimFile)) {
				sys.io.File.saveContent(shimPath, "(* hxhx(stage3) bootstrap import shim: CallStack = haxe.CallStack *)\n" + "include Haxe_CallStack\n");
				generatedPaths.push(shimFile);
			}
		}
		EmitterStageDebug.traceStage3Phase("after_shim_callstack");

		// Stage 3 bring-up: root stdlib `Type.*` calls in emitted runtime code must resolve to the
		// target runtime helper module (`HxType`), not to `haxe.macro.Type`.
		//
		// Why
		// - Generic short-import alias generation can see `import haxe.macro.Type` in macro-side
		//   modules and otherwise create `Type.ml = Haxe_macro_Type`.
		// - That breaks runtime stdlib consumers such as upstream unit/utest code, which expect the
		//   root `Type` module (`Type.getEnum`, `Type.getClassFields`, ...).
		//
		// Keep the bootstrap output honest by forcing the root short-name shim to `HxType`.
		{
			final shimName = "Type";
			final shimFile = shimName + ".ml";
			final shimPath = haxe.io.Path.join([outAbs, shimFile]);
			final shimBody = "(* hxhx(stage3) bootstrap import shim: Type = HxType *)\n"
				+ "include HxType\n"
				+ "\n"
				+ "let getClassName (c : 'a) : string = HxType.getClassName (Obj.repr c)\n"
				+ "let getEnumName (e : 'a) : string = HxType.getEnumName (Obj.repr e)\n"
				+ "let getSuperClass (c : 'a) : Obj.t = HxType.getSuperClass (Obj.repr c)\n"
				+ "let getInstanceFields (c : 'a) : string HxArray.t = HxType.getInstanceFields (Obj.repr c)\n"
				+ "let getClassFields (c : 'a) : string HxArray.t = HxType.getClassFields (Obj.repr c)\n"
				+ "let createInstance (c : 'a) (args : Obj.t HxArray.t) : Obj.t = HxType.createInstance (Obj.repr c) args\n"
				+ "let createEmptyInstance (c : 'a) : Obj.t = HxType.createEmptyInstance (Obj.repr c)\n"
				+ "let createEnum (e : 'a) (ctor_name : string) (params : Obj.t HxArray.t) : Obj.t = HxType.createEnum (Obj.repr e) ctor_name params\n"
				+ "let createEnumIndex (e : 'a) (idx : int) (params : Obj.t HxArray.t) : Obj.t = HxType.createEnumIndex (Obj.repr e) idx params\n"
				+ "let getEnumConstructs (e : 'a) : string HxArray.t = HxType.getEnumConstructs (Obj.repr e)\n";
			sys.io.File.saveContent(shimPath, shimBody);
			if (generatedPaths.indexOf(shimFile) == -1)
				generatedPaths.push(shimFile);
		}
		EmitterStageDebug.traceStage3Phase("after_shim_type");

		// Stage 3 bring-up: explicit import short-name shims.
		//
		// Haxe:
		//   import utest.Assert;
		//   Assert.floatEquals(...)
		//
		// OCaml:
		// - Our emitter currently lowers `Assert.floatEquals` as a module access to `Assert`.
		// - The *actual* emitted unit for `utest.Assert` is `Utest_Assert`.
		//
		// Emit a small alias compilation unit (`Assert.ml`) that re-exports the real provider.
		//
		// Safety
		// - Avoid generating aliases that would conflict with:
		//   - modules we already emit (typed modules),
		//   - repo-owned runtime units (`runtime/*.ml`),
		//   - or OCaml stdlib modules commonly used by our runtime.
		{
			final existing:Map<String, Bool> = new Map();
			for (p in runtimePaths)
				existing.set(baseModuleName(p), true);
			for (p in generatedPaths)
				existing.set(baseModuleName(p), true);
			for (p in emittedModulePaths)
				existing.set(baseModuleName(p), true);

			final deny:Map<String, Bool> = new Map();
			// OCaml stdlib, threads, and dynlink modules (avoid shadowing runtime dependencies).
			for (m in [
				"Array",
				"Atomic",
				"Buffer",
				"Bytes",
				"Char",
				"Condition",
				"Domain",
				"Dynlink",
				"Event",
				"Filename",
				"Format",
				"Gc",
				"Hashtbl",
				"Int",
				"Int32",
				"Int64",
				"List",
				"Map",
				"Marshal",
				"Mutex",
				"Nativeint",
				"Obj",
				"Option",
				"Printexc",
				"Printf",
				"Queue",
				"Result",
				"Semaphore",
				"Set",
				"Stack",
				"Stdlib",
				"Str",
				"String",
				"Sys",
				"Thread",
				"ThreadUnix",
				"Unix",
			])
				deny.set(m, true);

			final aliasByShort:Map<String, String> = new Map();
			for (tm in typedModules) {
				for (directive in tm.getEnv().getResolvedDirectives()) {
					if (!directive.getKind().match(TypeImport))
						continue;
					for (provider in directive.getProviders()) {
						final short = directive.getImportedTypeLocalName(provider);
						if (short == null || short.length == 0 || !isUpperStart(short) || deny.exists(short) || existing.exists(short))
							continue;
						final target = ocamlModuleNameFromTypePath(provider.getCanonicalName());
						if (target == null || target.length == 0 || target == short)
							continue;
						// Only alias to a provider that actually exists in this build output.
						//
						// Why
						// - Some imports are inactive after conditional compilation, or are otherwise not
						//   present in the resolved+emitted module set during bring-up.
						// - Emitting an alias to a missing provider turns an unused import into a hard
						//   OCaml build failure.
						if (!existing.exists(target))
							continue;
						if (!aliasByShort.exists(short))
							aliasByShort.set(short, target);
					}
				}
			}

			for (short in aliasByShort.keys()) {
				final target = aliasByShort.get(short);
				if (target == null || target.length == 0)
					continue;
				final aliasFile = short + ".ml";
				final aliasPath = haxe.io.Path.join([outAbs, aliasFile]);
				if (sys.FileSystem.exists(aliasPath))
					continue;
				sys.io.File.saveContent(aliasPath, "(* hxhx(stage3) bootstrap import shim: " + short + " = " + target + " *)\n" + "include " + target + "\n");
				generatedPaths.push(aliasFile);
				existing.set(short, true);
			}
		}
		EmitterStageDebug.traceStage3Phase("after_alias_shims:" + generatedPaths.length);

		final exePath = EmitterStageBuildSupport.expectedExePath(outAbs);
		final pluginArtifactPath = emitPluginDuneLayoutIfRequestedForStage3(outAbs, typedModules);
		if (pluginArtifactPath != null)
			return pluginArtifactPath;

		if (!buildExecutable)
			return exePath;
		return EmitterStageBuildSupport.buildNativeExecutable(outAbs, runtimePaths, generatedPaths, emittedModulePaths, rootMainPath);
	}

	/**
		Preserve Haxe's implicit Int-to-Int64 conversion when OCaml needs an int64 value.

		Haxe accepts an Int where a local or function parameter is declared as haxe.Int64.
		OCaml represents those two Haxe types differently, so the generated code must
		convert a value that is definitely an Int before it crosses that storage or call
		boundary. Unknown and Dynamic expressions remain untouched instead of being
		guessed into an Int representation.
	**/
	static function stage3Int64CarrierValue(expectedType:String, expression:HxExpr, rendered:String, ?tyByIdent:Map<String, TyType>):String {
		if (!stage3IsInt64TypeName(expectedType))
			return rendered;
		// A resolved abstract can wrap its input in an implicit typed conversion.
		// Keep the existing operand checks. An Int64 update may have an Int
		// backing type even though its native result is already an Int64.
		var operand = expression;
		if (expression.match(ECast(_, _))) {
			final conversion = currentTypedInitializer != null ? currentTypedInitializer.findCast(expression) : currentTypedFunction == null ? null : currentTypedFunction.findCast(expression);
			final target = conversion == null ? null : conversion.getTargetType().getNominalIdentity();
			if (target != null && target.getCanonicalName() == "haxe.Int64" && conversion.isRepresentationPreserving())
				operand = conversion.getOperand();
		}
		final isInt = switch (operand) {
			case EInt(_):
				true;
			case EIdent(name):
				stage3TyForIdent(name, tyByIdent) == "Int";
			case EUnop(op, fixity, EInt(_)) if (op == HxUnaryOperator.Negate && fixity == HxUnaryFixity.Prefix):
				true;
			case EUnop(op, fixity, EIdent(name)) if (op == HxUnaryOperator.Negate && fixity == HxUnaryFixity.Prefix):
				stage3TyForIdent(name, tyByIdent) == "Int";
			case _:
				false;
		};
		return isInt ? "Haxe_Int64.ofInt (" + rendered + ")" : rendered;
	}

	/**
		Clear temporary emission data before or after one compiler request.

		These fields describe the module or function currently being converted to
		OCaml. They must not become implicit input to the next request when emission
		stops early because of an error or cancellation.
	**/
	public static function resetRequestState():Void {
		currentRuntimeOcamlModuleNames = new Map();
		currentNonGeneratedModuleNames = new Map();
		currentEnums = null;
		currentCallables = null;
		currentClassStorage = null;
		currentRuntimeTypes = null;
		currentCallableFunction = null;
		currentAbstractConstructor = null;
		currentTypedFunction = null;
		currentTypedInitializer = null;
		currentOcamlModuleName = null;
		currentModuleFilePath = null;
		currentFunctionName = null;
		currentFunctionLocalTypeHints = null;
		currentFunctionShadowingValueNames = null;
		currentFunctionLocalOcamlNames = null;
		currentStmtTyEntries = [];
		currentLocalCallSigCache = null;
		currentImportInt64 = null;
		currentModuleNameEntries = [];
		currentKnownModuleNames = new Map();
		currentGlobalImportAliasByIdent = new Map();
		currentInstanceFieldsByTypePath = null;
		currentInstanceMethodsByTypePath = null;
		currentMutableLocalRefNames = [];
		currentOcamlProfile = backend.OcamlProfile.toDefineValue(backend.OcamlProfile.Portable);
		currentPortableMetalizationPlan = null;
		currentPortableMetalizationRegionKey = "";
	}
}
