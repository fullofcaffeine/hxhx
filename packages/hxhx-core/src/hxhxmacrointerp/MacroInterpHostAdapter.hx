package hxhxmacrointerp;

import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.io.Bytes;
import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpTypeCodec;
import hxhxmacrointerp.MacroInterpTypeReader.decodeType;
import hxhxmacrointerp.MacroInterpTypedExprCodec;
import hxhxmacrointerp.MacroInterpSnapshot;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
#if macro
import haxe.macro.Context;
import haxe.macro.Compiler;
#end

/** One adapter per request. Compiler objects cross through projections,
	including in delayed callbacks. The local host owns only build scopes
	and phases for which the embedding compiler supplies no scheduler. */
class MacroInterpHostAdapter extends MacroInterpHostApi {
	final api:MacroInterpCompilerCallbacks;
	final local = new MacroInterpMemoryHost();
	var variables:Null<StringMap<String>>;
	var building = false;
	var calling = false;
	var importing = false;
	final locals:Null<CompilerLocals>;
	final writer:TypeWriter;

	public function new(callbacks:MacroInterpCompilerCallbacks, ?locals:CompilerLocals) {
		this.api = callbacks;
		this.locals = locals;
		writer = locals?.writer ?? new TypeWriter();
	}

	static function need<T>(fn:Null<T>, name:String):T
		return fn ?? throw new Unsupported("Missing compiler callback " + name);

	static function position(p:MacroInterpPosInfos):Position
		return decodePosition(packPosition(p));

	static function offsets(p:Position):MacroInterpPosInfos
		return unpackPosition(encodePosition(p));

	/** Error.childErrors is private in 4.3.7. Snapshot it at the compiler
		boundary, retaining shared diagnostics without recursively following
		a potentially cyclic graph or exposing a host array to the VM. */
	static function diagnostic(source:haxe.macro.Error):MacroInterpMacroError {
		final pending = new Array<haxe.macro.Error>();
		final seen = new ObjectMap<haxe.macro.Error, MacroInterpMacroError>();
		function capture(e:haxe.macro.Error):MacroInterpMacroError {
			final known = seen.get(e);
			if (known != null)
				return known;
			final copy = new MacroInterpMacroError(e.message, e.pos == null ? null : offsets(e.pos), false);
			seen.set(e, copy);
			pending.push(e);
			return copy;
		}
		final root = capture(source);
		while (pending.length > 0) {
			final e = pending.pop();
			final copy = seen.get(e);
			final children = @:privateAccess e.childErrors;
			if (children != null)
				copy.childErrors = arrayValue([for (child in children) child == null ? VNull : VMacroError(capture(child))]);
			final previous = e.previous;
			if (previous != null) {
				final cause = Std.downcast(previous, haxe.macro.Error);
				if (cause == null)
					throw new Unsupported("Cannot import a non-macro exception as a diagnostic cause");
				copy.cause = VMacroError(capture(cause));
			}
		}
		return root;
	}

	/** Query failures are catchable in the interpreted program. Diagnostics
		bypass this conversion and abort the current interpreted entry. */
	static function query<T>(run:() -> T):T {
		try
			return run()
		catch (e:haxe.macro.Error)
			throw diagnostic(e)
		catch (message:String)
			throw ThrowSignal(VString(message));
	}

	public function getCallArguments(?vm:MacroTypedExprInterp):Null<Array<Value>> {
		if (calling)
			return local.getCallArguments(vm);
		if (api.getCallArguments == null)
			return null;
		final args = query(api.getCallArguments);
		return args == null ? null : [for (item in args) encodeExpr(item)];
	}

	public function withCallArguments(args:Null<Array<Value>>, invoke:() -> Value):Value {
		final previous = calling;
		calling = true;
		return MacroInterpCompilerContext.scoped(() -> local.withCallArguments(args, invoke), () -> calling = previous);
	}

	public function getMessages(?vm:MacroTypedExprInterp):Array<Value> {
		final messages = query(need(api.getMessages, "getMessages"));
		vm?.spend(messages.length);
		return [for (m in messages) MacroInterpCompilerContext.message(m)];
	}

	public function filterMessages(predicate:Value->Bool, ?vm:MacroTypedExprInterp):Void
		need(api.filterMessages, "filterMessages")(m -> {
			vm?.spend(1);
			return predicate(MacroInterpCompilerContext.message(m));
		});

	public function withImports(imports:Array<String>, usings:Array<String>, invoke:() -> Value):Value {
		if (api.withImports == null) {
			final previous = importing;
			importing = true;
			return MacroInterpCompilerContext.scoped(() -> local.withImports(imports, usings, invoke), () -> importing = previous);
		}
		// Let the compiler leave its import scope normally even on a VM unwind.
		var result:Value = VNull;
		var resume:Null<() -> Void> = null;
		query(() -> {
			api.withImports(imports.copy(), usings.copy(), () -> {
				try {
					result = invoke();
				} catch (signal:MacroInterpControl) {
					resume = () -> throw signal;
				} catch (s:String) {
					resume = () -> throw s;
				} catch (e:haxe.Exception) {
					resume = () -> throw e;
				}
			});
			return true;
		});
		if (resume != null)
			resume();
		return result;
	}

	public function getTypedExpr(expr:Value, ?vm:MacroTypedExprInterp):Value {
		final handle = try decodeExpr(expr) catch (_:Unsupported) throw ThrowSignal(VString("Invalid stored expression"));
		return switch handle.expr {
			case EMeta({name: ":storedTypedExpr", params: null | []}, {expr: EConst(CInt(key, null))}):
				final id = Std.parseInt(key);
				if (id == null || key != Std.string(id))
					throw ThrowSignal(VString("Invalid stored expression"));
				writer.typed(query(() -> need(api.getTypedExpr, "getTypedExpr")(handle)));
			default: throw ThrowSignal(VString("Invalid stored expression"));
		}
	}

	public function typedToExpr(typed:Value):Value
		return encodeExpr(query(() -> need(api.typedToExpr, "typedToExpr")(locals == null ? decodeTypedExpr(typed) : locals.read(typed))));

	public function getConfiguration(?vm:MacroTypedExprInterp):Value
		return MacroInterpCompilerContext.configuration(query(need(api.getConfiguration, "getConfiguration")), vm);

	public function registerModuleReuseCall(path:String, call:String):Void
		query(() -> {
			need(api.registerModuleReuseCall, "registerModuleReuseCall")(path, call);
			return true;
		});

	public function allowPackage(path:String):Void
		need(api.allowPackage, "allowPackage")(path);

	public function nullSafety(path:String, mode:haxe.macro.Compiler.NullSafetyMode, recursive:Bool):Void
		need(api.nullSafety, "nullSafety")(path, mode, recursive);

	public function defined(name:String):Bool
		return query(() -> need(api.defined, "defined")(MacroInterpMemoryHost.canonical(name)));

	public function definedValue(name:String):Null<String>
		return query(() -> need(api.definedValue, "definedValue")(MacroInterpMemoryHost.canonical(name)));

	/** Capture on first use. A host with no access, including a denied
		snapshot, exposes the same empty environment for the entire request. */
	function snapshotEnvironment():StringMap<String> {
		if (variables == null) {
			variables = new StringMap<String>();
			if (api.envSnapshot != null)
				try {
					variables = api.envSnapshot().copy();
				} catch (_:haxe.Exception) {}
		}
		return variables;
	}

	public function getEnv(name:String):Null<String>
		return snapshotEnvironment().get(name);

	public function environment():StringMap<String>
		return snapshotEnvironment().copy();

	public function fileReads():MacroInterpFileReads
		return need(api.fileReads, "fileReads");

	public function getDefines():StringMap<String>
		return MacroInterpMemoryHost.aliases([
			for (k => v in query(need(api.getDefines, "getDefines")))
				MacroInterpMemoryHost.canonical(k) => v ?? "1"
		]);

	public function define(flag:String, ?value:String):Void
		query(() -> {
			need(api.define, "define")(MacroInterpMemoryHost.canonical(flag), value ?? "1");
			return true;
		});

	public function currentPos():MacroInterpPosInfos
		return offsets(need(api.currentPos, "currentPos")());

	public function emitTrace(msg:String, pos:MacroInterpPosInfos):Void
		need(api.emitTrace, "emitTrace")(msg, position(pos));

	public function warning(msg:String, pos:MacroInterpPosInfos):Void
		need(api.warning, "warning")(msg, position(pos));

	public function info(msg:String, pos:MacroInterpPosInfos):Void
		need(api.info, "info")(msg, position(pos));

	public function error(msg:String, pos:MacroInterpPosInfos):Void {
		local.markFailed();
		need(api.error, "error")(msg, position(pos));
		throw new MacroInterpMacroError(msg, pos, false);
	}

	public function fatalError(msg:String, pos:MacroInterpPosInfos):Void {
		local.markFailed();
		need(api.fatalError, "fatalError")(msg, position(pos));
		throw new MacroInterpMacroError(msg, pos, true);
	}

	public function getClassPath():Array<String>
		return need(api.getClassPath, "getClassPath")().copy();

	public function resolvePath(file:String):String
		return query(() -> need(api.resolvePath, "resolvePath")(file));

	public function addClassPath(path:String):Void
		need(api.addClassPath, "addClassPath")(path);

	public function getOutput():String
		return need(api.getOutput, "getOutput")();

	public function setOutput(file:String):Void
		need(api.setOutput, "setOutput")(file);

	public function getType(name:String):Value {
		final t = query(() -> need(api.getType, "getType")(name));
		if (t == null)
			throw ThrowSignal(VString("Type not found '" + name + "'"));
		return writer.encodeType(t);
	}

	public function getModule(name:String):Array<Value> {
		final ts = try {
			need(api.getModule, "getModule")(name);
		} catch (e:haxe.macro.Error) {
			throw diagnostic(e);
		} catch (message:String) {
			throw new MacroInterpMacroError(message, currentPos(), false);
		}
		if (ts == null)
			throw new MacroInterpMacroError("Type not found : " + name, currentPos(), false);
		return [for (t in ts) writer.encodeType(t)];
	}

	public function resolveType(ct:Value, pos:MacroInterpPosInfos):Value
		return writer.encodeType(query(() -> need(api.resolveType, "resolveType")(new MacroInterpExprReader().complexType(ct), position(pos))));

	public function complexTypeToType(ct:Value):Value {
		if (api.complexTypeToType == null)
			return resolveType(ct, currentPos());
		return writer.encodeType(query(() -> api.complexTypeToType(new MacroInterpExprReader().complexType(ct))));
	}

	public function typeof(expr:Value):Value
		return writer.encodeType(query(() -> need(api.typeof, "typeof")(decodeExpr(expr))));

	public function typeExpr(expr:Value):Value {
		final typed = query(() -> need(api.typeExpr, "typeExpr")(decodeExpr(expr)));
		return writer.typed(typed);
	}

	public function follow(t:Value, once:Bool):Value
		return writer.encodeType(query(() -> need(api.follow, "follow")(decodeType(t), once)));

	public function followWithAbstracts(t:Value, once:Bool):Value
		return writer.encodeType(query(() -> need(api.followWithAbstracts, "followWithAbstracts")(decodeType(t), once)));

	public function unify(t1:Value, t2:Value):Bool
		return query(() -> need(api.unify, "unify")(decodeType(t1), decodeType(t2)));

	public function toComplexType(t:Value):Value
		return writer.optional(query(() -> need(api.toComplexType, "toComplexType")(decodeType(t))), new MacroInterpExprWriter().complexType);

	public function typeToString(t:Value):String
		return query(() -> need(api.typeToString, "typeToString")(decodeType(t)));

	public function getLocalModule():String
		return query(need(api.getLocalModule, "getLocalModule"));

	public function getLocalMethod():Null<String>
		return query(need(api.getLocalMethod, "getLocalMethod"));

	public function getLocalClass():Value
		return building ? local.getLocalClass() : writer.optional(query(need(api.getLocalClass, "getLocalClass")), writer.encodeClassRef);

	public function getLocalType():Value
		return writer.optional(query(need(api.getLocalType, "getLocalType")), writer.encodeType);

	public function getExpectedType():Value
		return writer.optional(query(need(api.getExpectedType, "getExpectedType")), writer.encodeType);

	public function getLocalImports():Array<Value> {
		if (importing && api.getLocalImports == null)
			return local.getLocalImports();
		final exprWriter = new MacroInterpExprWriter();
		final values = [
			for (imp in query(need(api.getLocalImports, "getLocalImports")))
				exprWriter.importExpr(imp)
		];
		return importing ? values.concat(local.getLocalImports()) : values;
	}

	public function getLocalVars():StringMap<Value>
		return [
			for (k => v in query(need(api.getLocalVars, "getLocalVars")))
				k => writer.encodeType(v)
		];

	public function getBuildFields():Null<Array<Value>> {
		if (building)
			return local.getBuildFields();
		final fields = query(need(api.getBuildFields, "getBuildFields"));
		return fields == null ? null : [for (item in fields) encodeField(item)];
	}

	public function withBuildContext(fields:Array<Value>, localClass:Value, invoke:() -> Value):Value {
		final previous = building;
		building = true;
		return MacroInterpCompilerContext.scoped(() -> {
			final copies:Array<Value> = snapshot(fields);
			final cls:Value = snapshotValue(localClass);
			return local.withBuildContext(copies, cls, invoke);
		}, () -> building = previous);
	}

	public function defineType(td:Value, moduleDependency:Null<String>):Void {
		query(() -> {
			need(api.defineType, "defineType")(decodeTypeDefinition(td), moduleDependency);
			return true;
		});
	}

	public function defineModule(modulePath:String, types:Array<Value>, imports:Null<Array<Value>>, usings:Null<Array<Value>>):Void {
		final reader = new MacroInterpExprReader();
		query(() -> {
			need(api.defineModule,
				"defineModule")(modulePath, [for (item in types) reader.typeDefinition(item)],
				imports == null ? null : [for (item in imports) reader.importExpr(item)],
				usings == null ? null : [for (item in usings) reader.typePath(item)]);
			return true;
		});
	}

	public function parse(expr:String, pos:MacroInterpPosInfos):Value
		return encodeExpr(query(() -> need(api.parse, "parse")(expr, position(pos))));

	public function parseInlineString(expr:String, pos:MacroInterpPosInfos):Value
		return encodeExpr(query(() -> need(api.parseInlineString, "parseInlineString")(expr, position(pos))));

	public function storeTypedExpr(typed:Value, ?vm:MacroTypedExprInterp):Value
		return encodeExpr(query(() -> need(api.storeTypedExpr, "storeTypedExpr")(locals == null ? decodeTypedExpr(typed) : locals.read(typed))));

	public function storeExpr(expr:Value):Value
		return encodeExpr(query(() -> need(api.storeExpr, "storeExpr")(decodeExpr(expr))));

	public function makeMonomorph():Value
		return writer.encodeType(need(api.makeMonomorph, "makeMonomorph")());

	public function addResource(name:String, data:Bytes):Void {
		if (name == "")
			throw ThrowSignal(VString("Empty resource name"));
		query(() -> {
			need(api.addResource, "addResource")(name, data.sub(0, data.length));
			return true;
		});
	}

	public function getResource(name:String, ?vm:MacroTypedExprInterp):Null<Bytes> {
		final bytes = query(() -> api.getResource != null ? api.getResource(name) : need(api.getResources, "getResources")().get(name));
		return MacroInterpByteStreams.copyResource(bytes, vm == null ? null : vm.spend);
	}

	public function getResources(?vm:MacroTypedExprInterp):StringMap<Bytes>
		return [
			for (k => v in need(api.getResources, "getResources")())
				k => {
					vm?.spend(1);
					vm?.spend(v.length);
					v.sub(0, v.length);
				}
		];

	public function keep(path:Null<String>, paths:Null<Array<String>>, recursive:Bool):Void
		need(api.keep, "keep")(path, paths == null ? null : [for (item in paths) item], recursive);

	public function exclude(pack:String, recursive:Bool):Void
		need(api.exclude, "exclude")(pack, recursive);

	public function include(pack:String, recursive:Bool, ignored:Null<Array<String>>, classPaths:Null<Array<String>>, strict:Bool):Void
		need(api.include,
			"include")(pack, recursive, ignored == null ? null : [for (item in ignored) item], classPaths == null ? null : [for (item in classPaths) item],
			strict);

	public function addMetadata(meta:String, className:String, field:Null<String>, isStatic:Bool):Void
		need(api.addMetadata, "addMetadata")(meta, className, field, isStatic);

	public function addGlobalMetadata(pathFilter:String, meta:String, recursive:Bool, toTypes:Bool, toFields:Bool):Void
		need(api.addGlobalMetadata, "addGlobalMetadata")(pathFilter, meta, recursive, toTypes, toFields);

	public function registerModuleDependency(modulePath:String, externFile:String):Void
		need(api.registerModuleDependency, "registerModuleDependency")(modulePath, externFile);

	/** The scheduler can be different for each phase. Charge both paths
		against the local host's request-wide counters before doing any work. */
	public function onAfterInitMacros(cb:() -> Void):Void {
		if (api.onAfterInitMacros == null)
			return local.onAfterInitMacros(cb);
		local.register();
		api.onAfterInitMacros(() -> {
			local.beginCallback();
			cb();
		});
	}

	public function onAfterTyping(cb:Array<Value>->Void):Void {
		if (api.onAfterTyping == null)
			return local.onAfterTyping(cb);
		local.register();
		api.onAfterTyping(batch -> {
			local.beginCallback();
			cb([for (mt in batch) writer.encodeModuleType(mt)]);
		});
	}

	public function onGenerate(cb:Array<Value>->Void, persistent:Bool):Void {
		if (api.onGenerate == null)
			return local.onGenerate(cb, persistent);
		local.register();
		api.onGenerate((batch) -> {
			local.beginCallback();
			cb([for (t in batch) writer.encodeType(t)]);
		}, persistent);
	}

	public function onAfterGenerate(cb:() -> Void):Void {
		if (api.onAfterGenerate == null)
			return local.onAfterGenerate(cb);
		local.register();
		api.onAfterGenerate(() -> {
			local.beginCallback();
			if (local.canGenerate())
				cb();
		});
	}

	public function onTypeNotFound(cb:String->Value):Void {
		if (api.onTypeNotFound == null)
			return local.onTypeNotFound(cb);
		local.register();
		api.onTypeNotFound(name -> {
			local.beginCallback();
			final v = cb(name);
			return v.match(VNull) ? null : decodeTypeDefinition(v);
		});
	}

	public function fireAfterInitMacros():Void
		local.fireAfterInitMacros();

	public function fireAfterTyping(moduleTypes:Array<Value>):Void
		local.fireAfterTyping(moduleTypes);

	public function fireGenerate(types:Array<Value>):Void
		local.fireGenerate(types);

	public function fireAfterGenerate():Void
		local.fireAfterGenerate();

	public function fireTypeNotFound(name:String):Value
		return local.fireTypeNotFound(name);

	#if macro
	/** Bind one live compiler request. Haxe 4.3.7 exposes define on Compiler. */
	public static function liveMacroContext():MacroInterpHostAdapter {
		return new MacroInterpHostAdapter({
			getCallArguments: Context.getCallArguments,
			getMessages: Context.getMessages,
			filterMessages: Context.filterMessages,
			withImports: (imports, usings, invoke) -> Context.withImports(imports, usings, () -> {
				invoke();
				return true;
			}),
			// Haxe 4.3.7 reopens a stored syntax handle through typeExpr.
			// Its getTypedExpr API performs the opposite, lossy conversion.
			getTypedExpr: Context.typeExpr,
			typedToExpr: Context.getTypedExpr,
			registerModuleReuseCall: Context.registerModuleReuseCall,
			allowPackage: Compiler.allowPackage,
			nullSafety: Compiler.nullSafety,
			getConfiguration: Compiler.getConfiguration,
			defined: Context.defined,
			definedValue: Context.definedValue,
			getDefines: Context.getDefines,
			define: Compiler.define,
			currentPos: Context.currentPos,
			warning: (m, p) -> Context.warning(m, p),
			info: (m, p) -> Context.info(m, p),
			error: (msg, p) -> {
				Context.error(msg, p);
			},
			fatalError: (msg, p) -> {
				Context.fatalError(msg, p);
			},
			getClassPath: Context.getClassPath,
			resolvePath: Context.resolvePath,
			addClassPath: Compiler.addClassPath,
			getOutput: Compiler.getOutput,
			setOutput: Compiler.setOutput,
			getType: Context.getType,
			getModule: Context.getModule,
			resolveType: Context.resolveType,
			complexTypeToType: haxe.macro.ComplexTypeTools.toType,
			typeof: Context.typeof,
			typeExpr: Context.typeExpr,
			follow: Context.follow,
			followWithAbstracts: Context.followWithAbstracts,
			unify: Context.unify,
			toComplexType: Context.toComplexType,
			typeToString: haxe.macro.TypeTools.toString,
			getLocalClass: Context.getLocalClass,
			getLocalType: Context.getLocalType,
			getExpectedType: Context.getExpectedType,
			getLocalMethod: Context.getLocalMethod,
			getLocalModule: Context.getLocalModule,
			getLocalImports: Context.getLocalImports,
			getLocalVars: () -> Context.getLocalVars(),
			getBuildFields: Context.getBuildFields,
			defineType: Context.defineType,
			defineModule: Context.defineModule,
			parse: Context.parse,
			parseInlineString: Context.parseInlineString,
			storeTypedExpr: Context.storeTypedExpr,
			storeExpr: Context.storeExpr,
			makeMonomorph: Context.makeMonomorph,
			addResource: Context.addResource,
			getResource: haxe.Resource.getBytes,
			getResources: Context.getResources,
			keep: Compiler.keep,
			exclude: (p, r) -> Compiler.exclude(p, r),
			include: Compiler.include,
			addMetadata: (m, c, f, s) -> Compiler.addMetadata(m, c, f, s),
			addGlobalMetadata: Compiler.addGlobalMetadata,
			registerModuleDependency: Context.registerModuleDependency,
			onAfterInitMacros: Context.onAfterInitMacros,
			onAfterTyping: Context.onAfterTyping,
			onGenerate: Context.onGenerate,
			onAfterGenerate: Context.onAfterGenerate,
			onTypeNotFound: Context.onTypeNotFound
		}, new CompilerLocals(haxe.macro.TypeTools.map));
	}
	#end
}
