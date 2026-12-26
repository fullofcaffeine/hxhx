package haxe.macro;

import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrohost.ContextHost;
import hxhxmacrohost.MacroContextAbort;
import hxhxmacrohost.MacroContextMakeExpr;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroContextWire.MacroWireMessage;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition;
import hxhxmacrohost.MacroTypeWire;
import hxhxmacrohost.MacroTypedExprToExpr;
import hxhxmacrohost.MacroTypedExprWire;

/** A compiler info or warning message, matching upstream `haxe.macro.Context.Message`. */
enum Message {
	Info(msg:String, pos:Position);
	Warning(msg:String, pos:Position);
}

/**
	hxhx's `haxe.macro.Context` for project-macro plugins.

	Why
	- Upstream's `Context` sends every call to its macro interpreter (`load(...)`,
	  `std/haxe/macro/Context.hx` line 848 in Haxe 4.3.7), which a native plugin does not have.
	  The plugin build puts this class's classpath (`packages/hxhx-core/macro_plugin_std`) before
	  the standard library, so project macros compile against it instead.
	- Types (`typeof`, `typeExpr`, `follow`) are the compiler's: the plugin holds `haxe.macro.Type` values whose
	  `Ref`s are compiler handles (`hxhxmacrohost.MacroTypeWire`). The compiler never sends an
	  unforced `TLazy`, and plugin-local `TLazy` thunks sent back are forced cleanly across the wire.

	What (Context PRs 1 to 4 + pure-Haxe makeExpr, TypedExpr, withImports)
	- Local: `makePosition` and `getPosInfos` build and read the `{file, min, max}` record that
	  plugins use as a position; `makeExpr` builds `Expr` AST nodes for scalars (`null`, `Bool`,
	  `Int`, `Float`, `String`), `Array`, `StringMap`/`IntMap`/`ObjectMap`, anonymous objects
	  (`TObject`), and enum values (`TEnum`) without crossing `MacroContextWire`; `getTypedExpr`,
	  `storeTypedExpr`, and `storeExpr` convert real `TypedExpr` trees back to syntax `Expr` nodes;
	  `error` stops the macro with `MacroContextAbort`.
	- Compiler services (`MacroContextWire` requests through `HxHxMacroModuleHost.call_host`):
	  `currentPos`, `getLocalImports`, `getCallArguments`, `getLocalType`, `getExpectedType`,
	  `getBuildFields`, `withImports`, `defined`, `definedValue`, `warning`, `info`,
	  `registerModuleDependency`, `parse`, `parseInlineString`, `defineModule`, `defineType`,
	  `typeof`, `typeExpr`, `resolveType`, `getType`, `follow`, `followWithAbstracts`, `unify`,
	  and `toComplexType`. `typeof`, `typeExpr`, and `resolveType` report a typing or resolution
	  error as `haxe.macro.Expr.Error`, which the macro may catch; `getType` throws a `String`
	  when no matching type exists.
	- `typeExpr` returns real compiler-typed `TypedExpr` trees (constants, locals, fields with
	  exact `FInstance`/`FStatic`/`FAnon`/`FClosure`/`FEnum`/`FDynamic` access, calls, blocks,
	  functions, loops, switches, tries, casts, metadata, and type expressions).
	- The signatures are upstream's, so project macros compile unchanged. A macro that calls a
	  service this class does not declare fails its plugin build with a missing-field error.
**/
class Context {
	#if reflaxe_host
	/**
		An unbound standalone service cannot safely guess source ownership
		or return an empty module.
	**/
	static function unsupported<T>(method:String):T
		throw 'macro context: unsupported: Context.$method';

	public static function fatalError<T>(msg:String, pos:Position, ?depth:Int = 0):T
		throw new MacroContextAbort(msg, pos);

	public static function resolvePath(file:String):String
		return ContextHost.hooks == null ? unsupported("resolvePath") : ContextHost.hooks.resolvePath(file);

	public static function getClassPath():Array<String>
		return ContextHost.hooks == null ? unsupported("getClassPath") : ContextHost.hooks.getClassPath();

	public static function containsDisplayPosition(pos:Position):Bool
		return unsupported("containsDisplayPosition");

	public static function getLocalModule():String
		return unsupported("getLocalModule");

	public static function getLocalMethod():Null<String>
		return unsupported("getLocalMethod");

	public static function getLocalUsing():Array<Ref<ClassType>>
		return unsupported("getLocalUsing");

	public static function getLocalTVars():Map<String, TVar>
		return unsupported("getLocalTVars");

	public static function getDefines():Map<String, String>
		return ContextHost.hooks == null ? unsupported("getDefines") : ContextHost.hooks.getDefines();

	public static function getModule(name:String):Array<Type>
		return ContextHost.hooks == null ? unsupported("getModule") : ContextHost.hooks.getModule(name);

	public static function getMainExpr():Null<TypedExpr>
		return ContextHost.hooks == null ? unsupported("getMainExpr") : ContextHost.hooks.getMainExpr();

	public static function signature<T>(value:T):String
		return unsupported("signature");

	public static function onTypeNotFound(callback:String->TypeDefinition):Void
		unsupported("onTypeNotFound");

	public static function getResources():Map<String, haxe.io.Bytes>
		return ContextHost.hooks == null ? unsupported("getResources") : ContextHost.hooks.getResources();

	public static function addResource(name:String, data:haxe.io.Bytes):Void
		unsupported("addResource");

	public static function timer(id:String):() -> Void
		return unsupported("timer");
	#end

	/** Report `msg` at `pos` and stop the macro, as upstream does. */
	public static function error(msg:String, pos:Position, ?depth:Int = 0):Dynamic {
		throw new MacroContextAbort(msg, pos);
	}

	/** Record compiler warning `msg` at `pos` (`context.warning`). */
	public static function warning(msg:String, pos:Position, ?depth:Int = 0):Void {
		MacroContextWire.readUnit(ContextHost.call(MacroContextWire.requestWarning(msg, pos)));
	}

	/** Record compiler info message `msg` at `pos` (`context.info`). */
	public static function info(msg:String, pos:Position, ?depth:Int = 0):Void {
		MacroContextWire.readUnit(ContextHost.call(MacroContextWire.requestInfo(msg, pos)));
	}

	/** Return compiler warning and info messages recorded so far (`context.getMessages`). */
	public static function getMessages():Array<Message> {
		final wireMessages = MacroContextWire.readMessages(ContextHost.call(MacroContextWire.requestGetMessages()));
		final out = new Array<Message>();
		for (entry in wireMessages) {
			if (entry.kind == "warning")
				out.push(Warning(entry.msg, entry.pos));
			else if (entry.kind == "info")
				out.push(Info(entry.msg, entry.pos));
		}
		return out;
	}

	/** Keep only messages for which `predicate` returns true (`context.getMessages` + `context.replaceMessages`). */
	public static function filterMessages(predicate:Message->Bool):Void {
		if (predicate == null)
			return;
		final current = getMessages();
		final kept = new Array<MacroWireMessage>();
		for (message in current) {
			if (!predicate(message))
				continue;
			switch message {
				case Warning(msg, pos):
					kept.push({kind: "warning", msg: msg, pos: pos});
				case Info(msg, pos):
					kept.push({kind: "info", msg: msg, pos: pos});
			}
		}
		MacroContextWire.readUnit(ContextHost.call(MacroContextWire.requestReplaceMessages(kept)));
	}

	/** Register a callback to run before target generation (`context.registerHook`). */
	public static function onGenerate(callback:Array<Type>->Void, persistent:Bool = true):Void {
		if (callback == null)
			return;
		final id = MacroContextWire.readInt(ContextHost.call(MacroContextWire.requestRegisterHook("onGenerate", persistent)));
		onGenerateHooks.push(new OnGenerateHook(id, callback));
	}

	/** Register a callback to run after typing (`context.registerHook`). */
	public static function onAfterTyping(callback:Array<ModuleType>->Void):Void {
		if (callback == null)
			return;
		final id = MacroContextWire.readInt(ContextHost.call(MacroContextWire.requestRegisterHook("afterTyping")));
		onAfterTypingHooks.push(new OnAfterTypingHook(id, callback));
	}

	/** Register a callback to run after target generation (`context.registerHook`). */
	public static function onAfterGenerate(callback:Void->Void):Void {
		if (callback == null)
			return;
		final id = MacroContextWire.readInt(ContextHost.call(MacroContextWire.requestRegisterHook("afterGenerate")));
		onAfterGenerateHooks.push(new OnAfterGenerateHook(id, callback));
	}

	/** Register external file dependency `externFile` for `modulePath`. */
	public static function registerModuleDependency(modulePath:String, externFile:String):Void {
		MacroContextWire.readUnit(ContextHost.call(MacroContextWire.requestRegisterModuleDependency(modulePath, externFile)));
	}

	/** The position of the macro call. */
	public static function currentPos():Position
		return MacroContextWire.readPosition(ContextHost.call(MacroContextWire.requestCurrentPos()));

	/** Return all `import` directives active in the calling module (`context.getLocalImports`). */
	public static function getLocalImports():Array<ImportExpr>
		return MacroContextWire.readImportExprs(ContextHost.call(MacroContextWire.requestGetLocalImports()));

	/** Return the call arguments for the current macro call, or `null` when unavailable (`context.getCallArguments`). */
	public static function getCallArguments():Null<Array<Expr>>
		return MacroContextWire.readOptionalExprs(ContextHost.call(MacroContextWire.requestGetCallArguments()));

	/** Return the type in/on which the macro was called, or `null` when none exists (`context.getLocalType`). */
	public static function getLocalType():Null<Type>
		return types.getLocalType();

	/** Return a reference to the class in/on which the macro was called, or `null` when none exists (`Context.getLocalClass`). */
	public static function getLocalClass():Null<Type.Ref<Type.ClassType>> {
		final local = getLocalType();
		if (local == null)
			return null;
		final nonNull:Type = local;
		return switch nonNull {
			case TInst(c, _): c;
			case _: null;
		};
	}

	/** Return the type expected at the macro call site, or `null` when unavailable (`context.getExpectedType`). */
	public static function getExpectedType():Null<Type>
		return types.getExpectedType();

	/** Return the fields of the class currently being built, or `null` outside a build macro (`context.getBuildFields`). */
	public static function getBuildFields():Array<Field>
		return MacroContextWire.readOptionalFields(ContextHost.call(MacroContextWire.requestGetBuildFields()));

	/** A position with these facts, kept as given (upstream accepts any values). */
	public static function makePosition(inf:{min:Int, max:Int, file:String}):Position {
		// Build the opaque position on a fresh record. The caller's input remains anonymous.
		return cast {file: inf.file, min: inf.min, max: inf.max};
	}

	/** The facts of a position. */
	public static function getPosInfos(p:Position):{min:Int, max:Int, file:String} {
		final facts:MacroSyntaxWirePosition = cast p;
		return {min: facts.min, max: facts.max, file: facts.file};
	}

	/**
		Build a syntax-level `Expr` from runtime value `v`, assigning `pos` to every generated node.

		Supports `null`, `Bool`, `Int`, `Float` (including `NaN` / `±Infinity`), `String`, nested
		`Array`, `haxe.ds.StringMap` / `IntMap` / `ObjectMap` (deterministic sorted `String`/`Int`
		keys; empty maps emit `new haxe.ds.<MapKind>()`), anonymous objects (`TObject` with
		deterministic sorted fields), and enum values (`TEnum`, 0-arg and N-arg). Throws an
		explicit unsupported error for arbitrary class instances, functions, and `Class<T>` /
		`Enum<T>` values.
	**/
	public static function makeExpr(v:Dynamic, pos:Position):Expr {
		return MacroContextMakeExpr.makeExpr(v, pos);
	}

	/**
		Run `code` with additional `imports` and `usings` active in the compiler's typing scope
		(`context.pushImports` / `context.popImports`), restoring the previous scope even if
		`code` throws.
	**/
	public static function withImports<T>(imports:Array<String>, usings:Array<String>, code:() -> T):T {
		MacroContextWire.readUnit(ContextHost.call(MacroContextWire.requestPushImports(imports, usings)));
		try {
			final result = code();
			MacroContextWire.readUnit(ContextHost.call(MacroContextWire.requestPopImports()));
			return result;
		} catch (error:Dynamic) {
			try {
				MacroContextWire.readUnit(ContextHost.call(MacroContextWire.requestPopImports()));
			} catch (_:Dynamic) {}
			throw error;
		}
	}

	/** Whether the compilation defines `s` (`-` in the name reads as `_`, as upstream). */
	public static function defined(s:String):Bool
		return MacroContextWire.readBool(ContextHost.call(MacroContextWire.requestDefined(s)));

	/** The value of define `key`, or `null` when it is not defined. */
	public static function definedValue(key:String):String
		return MacroContextWire.readOptionalString(ContextHost.call(MacroContextWire.requestDefinedValue(key)));

	/** Parse `expr` as one expression; its syntax gets `pos`. */
	public static function parse(expr:String, pos:Position):Expr
		return MacroContextWire.readExpr(ContextHost.call(MacroContextWire.requestParse(expr, pos, false)));

	/** Parse `expr` as one expression reported within `pos`. */
	public static function parseInlineString(expr:String, pos:Position):Expr
		return MacroContextWire.readExpr(ContextHost.call(MacroContextWire.requestParse(expr, pos, true)));

	/** Define module `modulePath` with these types, imports, and usings; the compilation types it. */
	public static function defineModule(modulePath:String, types:Array<TypeDefinition>, ?imports:Array<ImportExpr>, ?usings:Array<TypePath>):Void
		MacroContextWire.readUnit(ContextHost.call(MacroContextWire.requestDefineModule(modulePath, types, imports, usings)));

	/** Define one type in its own module (`pack.name`). */
	public static function defineType(t:TypeDefinition, ?moduleDependency:String):Void
		MacroContextWire.readUnit(ContextHost.call(MacroContextWire.requestDefineType(t, moduleDependency)));

	/** The type of `e`, typed at the macro call. */
	public static function typeof(e:Expr):Type
		return types.typeof(e);

	/** `e` typed at the macro call: full compiler-built `TypedExpr` tree, type, and position. */
	public static function typeExpr(e:Expr):TypedExpr
		return MacroTypedExprWire.typeExpr(types, e);

	/** Convert a `TypedExpr` back into a syntax-level `Expr`. */
	public static function getTypedExpr(t:TypedExpr):Expr
		return MacroTypedExprToExpr.toExpr(t, type -> toComplexType(type));

	/**
		Store `t` as a self-contained syntax `Expr` that survives across methods and macro calls.
		`TConst` values remain bare `EConst` nodes so they stay valid `switch` case patterns.
	**/
	public static function storeTypedExpr(t:TypedExpr):Expr
		return MacroTypedExprToExpr.storeTypedExpr(t, type -> toComplexType(type));

	/** Type `e` and store the resulting `TypedExpr` as a self-contained `Expr`. */
	public static function storeExpr(e:Expr):Expr
		return storeTypedExpr(typeExpr(e));

	/** `t` without monomorphs, typedefs, and `Null`; with `once`, one step. */
	public static function follow(t:Type, ?once:Bool):Type {
		#if reflaxe_host
		if (ContextHost.hooks != null)
			return ContextHost.hooks.follow(t, once == true);
		#end
		return types.follow(t, once == true);
	}

	/**
		`t` without monomorphs, typedefs, `Null`, and non-`@:coreType` abstracts (including
		`@:multiType` specialization such as `Map<String, V>` -> `haxe.ds.StringMap<V>`); with
		`once`, one typedef or abstract step.
	**/
	public static function followWithAbstracts(t:Type, ?once:Bool = false):Type {
		#if reflaxe_host
		if (ContextHost.hooks != null)
			return ContextHost.hooks.followWithAbstracts(t, once == true);
		#end
		return types.followWithAbstracts(t, once == true);
	}

	/** Resolve syntax-level `t` in the macro call's context, reporting resolution errors at `p`. */
	public static function resolveType(t:ComplexType, p:Position):Type
		return types.resolveType(t, p);

	/** Resolve a type by module/type path (including newly defined types); throws `String` if missing. */
	public static function getType(name:String):Type
		return types.getType(name);

	/** A fresh type variable whose binding is shared with the current compiler call. */
	public static function makeMonomorph():Type
		return types.makeMonomorph();

	/** Return whether `t1` unifies with `t2` under Haxe's directional unification rules. */
	public static function unify(t1:Type, t2:Type):Bool
		return types.unify(t1, t2);

	/** Convert `t` into a `ComplexType`, or `null` for `null` or an unbound monomorph. */
	public static function toComplexType(t:Null<Type>):Null<ComplexType> {
		#if reflaxe_host
		if (ContextHost.hooks != null)
			return ContextHost.hooks.toComplexType(t);
		#end
		return types.toComplexType(t);
	}

	/** One decoder for the plugin, so `follow` and `TypeTools.toString` can send back the refs `typeof` received. */
	@:allow(haxe.macro.TypeTools)
	static final types = new MacroTypeWire(request -> ContextHost.call(request), MacroTypedExprWire.method);

	@:allow(haxe.macro.Compiler)
	static function callHost(request:String):String
		return ContextHost.call(request);

	static final onGenerateHooks:Array<OnGenerateHook> = [];
	static final onAfterTypingHooks:Array<OnAfterTypingHook> = [];
	static final onAfterGenerateHooks:Array<OnAfterGenerateHook> = [];
	static var callDepth:Int = 0;

	// Each project worker ends with its request. Preserve the reverse mapping too, so a
	// captured Type can be sent back to the compiler by a later hook.
	static var runningHooks = false;

	/**
		Enter one macro-declaration call scope in this plugin worker.

		Before the hook lifecycle, only the outermost call (`callDepth == 0`) resets `types`'s compiler-ref cache so
		re-entrant macro calls on the same worker (for example a nested `@:genericBuild` triggered
		by `Context.typeof` while an outer macro already holds `Ref` values) never wipe the outer
		call's live `Ref` handles.
	**/
	public static function __enterCallScope():Void {
		if (callDepth == 0 && !runningHooks)
			types.resetRefs();
		callDepth++;
	}

	/**
		Exit one macro-declaration call scope in this plugin worker.

		Ordinary top-level calls release cached refs on return or unwind. Hooks share refs until
		the request closes the worker, including across declarations invoked during emission.
	**/
	public static function __exitCallScope():Void {
		if (callDepth > 0)
			callDepth--;
		if (callDepth == 0 && !runningHooks)
			types.resetRefs();
	}

	/**
		Reset per-call compiler type-ref caches so a long-lived plugin worker never collides with
		recycled host `MacroTypeHandles` IDs across calls or compilation rounds.

		Retained for compatibility with pre-call-scope plugin entrypoints and direct `__runHook`
		calls; when invoked inside an active `__enterCallScope()` / `__exitCallScope()` bracket
		(`callDepth > 0`), it is a no-op so nested calls never invalidate enclosing `Ref` handles.
	**/
	public static function __resetCallState():Void {
		if (callDepth == 0 && !runningHooks)
			types.resetRefs();
	}

	/**
		Invoke one compiler-registered hook by `(kind, id)`.
		Called by the generated plugin entry via `MacroDeclarationPlugin.dispatchHook`.
	**/
	@:allow(hxhxmacrohost.MacroDeclarationPlugin)
	public static function __runHook(kind:String, id:Int):Void {
		runningHooks = true;
		if (kind == "onGenerate") {
			for (entry in onGenerateHooks)
				if (entry.id == id) {
					entry.callback(types.hookTypes());
					return;
				}
		} else if (kind == "afterTyping") {
			for (entry in onAfterTypingHooks)
				if (entry.id == id) {
					entry.callback(types.hookModules());
					return;
				}
		} else if (kind == "afterGenerate") {
			for (entry in onAfterGenerateHooks)
				if (entry.id == id) {
					entry.callback();
					return;
				}
		}
		throw "macro hook `" + kind + "` id " + id + " is not registered in this plugin";
	}
}

private class OnGenerateHook {
	public final id:Int;
	public final callback:Array<Type>->Void;

	public function new(id:Int, callback:Array<Type>->Void) {
		this.id = id;
		this.callback = callback;
	}
}

private class OnAfterTypingHook {
	public final id:Int;
	public final callback:Array<ModuleType>->Void;

	public function new(id:Int, callback:Array<ModuleType>->Void) {
		this.id = id;
		this.callback = callback;
	}
}

private class OnAfterGenerateHook {
	public final id:Int;
	public final callback:Void->Void;

	public function new(id:Int, callback:Void->Void) {
		this.id = id;
		this.callback = callback;
	}
}
