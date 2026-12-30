package hxhx.macro;

import haxe.macro.Context.Message;
import haxe.macro.Expr;
import haxe.macro.Type;
import hxhx.macro.HxhxMacroInterpScope;
import hxhx.macro.MacroContextHostServices.MacroContextServices;
import hxhxmacrohost.MacroContextWire as Wire;
import hxhxmacrohost.MacroContextWire.MacroWireMessage;
import hxhxmacrohost.MacroTypeWire;
import hxhxmacrohost.MacroTypedExprWire;
import hxhxmacrointerp.MacroInterpCompilerCallbacks;
import hxhxmacrointerp.MacroInterpHostAdapter;
import hxhxmacrointerp.MacroInterpMacroError;
import hxhxmacrointerp.MacroInterpControl;
import hxhxmacrointerp.MacroInterpOps.render;

typedef InterpCallSite = {
	final file:String;
	final ?anchor:HxPos;
	final ?typer:MacroCallTyper;
	final ?arguments:Array<HxExpr>;
}

/** Construct batches only once the hook has its own compiler handles.
	For a pre-built declaration batch, labels survive the original epoch, while
	get() and any operation on the old refs would be invalid. Use the builder
	for local types or declarations requiring an explicit module path. */
abstract HookBatch(MacroTypeWire->Array<Type>) from MacroTypeWire->Array<Type> {
	public function resolve(wire:MacroTypeWire):Array<Type>
		return this(wire);

	@:from public static function declarations(types:Array<Type>):HookBatch
		return wire -> [for (t in types) rebind(wire, t)];

	static function rebind(wire:MacroTypeWire, t:Type, ?params:Map<String, Type>):Type {
		function child(param:Type):Type
			return rebind(wire, param, params);
		// The wire labels a declaration parameter with its owner (e.g. Box.T).
		// It is a local ref, not a type that getType can resolve by path.
		function arguments(args:Array<Type>, fresh:Array<Type>):Array<Type> {
			if (fresh.length == 0)
				return [for (arg in args) child(arg)];
			final scope = params == null ? new Map<String, Type>() : params.copy();
			for (param in fresh)
				switch param {
					case TInst(ref, []):
						scope.set(ref.toString(), param);
					default:
				}
			return [for (arg in args) rebind(wire, arg, scope)];
		}
		return switch t {
			case TInst(r, []) if (params != null && params.exists(r.toString())): params.get(r.toString());
			case TInst(r, args): switch wire.getType(r.toString()) {
					case TInst(c, fresh): TInst(c, arguments(args, fresh));
					default: throw "Expected a class in hook batch";
				}
			case TEnum(r, args): switch wire.getType(r.toString()) {
					case TEnum(e, fresh): TEnum(e, arguments(args, fresh));
					default: throw "Expected an enum in hook batch";
				}
			case TType(r, args): switch wire.getType(r.toString()) {
					case TType(d, fresh): TType(d, arguments(args, fresh));
					default: throw "Expected a typedef in hook batch";
				}
			case TAbstract(r, args): switch wire.getType(r.toString()) {
					case TAbstract(a, fresh): TAbstract(a, arguments(args, fresh));
					default: throw "Expected an abstract in hook batch";
				}
			case TFun(args, ret): TFun([for (arg in args) {name: arg.name, opt: arg.opt, t: child(arg.t)}], child(ret));
			case TDynamic(inner): TDynamic(inner == null ? null : child(inner));
			default: throw "A non-declaration hook type requires a wire builder";
		}
	}
}

private typedef Frame = {
	final site:InterpCallSite;
	final services:MacroContextServices;
	final wire:MacroTypeWire;
	final views:HxhxMacroInterpTypeViews;
	var diagnostic:Null<TyperError>;
}

/** The VM keeps one adapter across entries, including captured lifecycle
	closures. Only the current frame may answer queries about the caller. */
class HxhxMacroInterpHost {
	public final adapter:MacroInterpHostAdapter;
	public var output:Null<hxhx.CompilationRequestOutput>;

	final baseClassPaths:Array<String>;
	final stored:Array<HxhxMacroInterpStoredExpr> = [];
	final hooks = new Map<String, {site:InterpCallSite, invoke:Array<Type>->Void}>();
	final afterInit = new Array<() -> Void>();
	var nextHookId = -1;
	final missing = new Map<Int, String->Null<TypeDefinition>>();
	var project:Null<MacroCallTyper>;
	var projectBatch:Null<HookBatch>;
	var frame:Null<Frame>;
	var vm:Null<hxhxmacrointerp.MacroTypedExprInterp>;

	/** Rendering an interpreted exception may invoke a user-defined method. */
	public function attach(session:hxhxmacrointerp.MacroInterpSession):Void
		vm = @:privateAccess session.vm;

	public function new(classPaths:Array<String>, ?envSnapshot:() -> haxe.ds.StringMap<String>, ?fileReads:hxhxmacrointerp.MacroInterpFileReads) {
		baseClassPaths = classPaths.copy();
		final lines = new Map<String, HxLineTable>();
		final callbacks:MacroInterpCompilerCallbacks = {
			envSnapshot: envSnapshot,
			fileReads: fileReads,
			defined: name -> frame.services.defined(name),
			definedValue: name -> frame.services.definedValue(name),
			getDefines: () -> MacroState.contextDefines(),
			define: (key, value) -> frame.services.compilerDefine(key, value),
			addClassPath: path -> frame.services.compilerAddClassPath(path),
			getClassPath: () -> MacroState.listClassPaths().concat(baseClassPaths),
			resolvePath: file -> {
				final files = fileReads ?? throw "Path resolution requires a file reader";
				if (haxe.io.Path.isAbsolute(file)) {
					if (files.exists(file) && !files.isDirectory(file))
						return file;
				} else
					for (root in MacroState.listClassPaths().concat(baseClassPaths)) {
						final path = haxe.io.Path.join([root, file]);
						if (files.exists(path) && !files.isDirectory(path))
							return path;
					}
				throw "File not found " + file;
			},
			include: (pack, rec, ignored, paths, strict) -> unit(Wire.requestCompilerInclude(pack, rec, ignored, paths, strict)),
			addMetadata: (meta, path, field,
				_) -> frame.services.compilerAddGlobalMetadata(field == null ? path : path + "." + field, meta, false, field == null, field != null),
			addGlobalMetadata: (path, meta, rec, types, fields) -> frame.services.compilerAddGlobalMetadata(path, meta, rec, types, fields),
			registerModuleDependency: (path, file) -> frame.services.registerModuleDependency(path, file),
			currentPos: () -> frame.services.currentPos(),
			emitTrace: (message, pos) -> {
				final file:String = pos.file;
				final offset:Int = pos.min;
				var table = lines.get(file);
				if (table == null) {
					// Use only the request's read capability. Generated sources
					// may have a position without a file on disk.
					final source = try fileReads?.getContent(file) catch (_:haxe.Exception) null;
					table = HxLineTable.fromText(source);
					lines.set(file, table);
				}
				hxhx.CompilationRequestOutput.writeStdoutLine(output, '$file:${table.line(offset)}: $message');
			},
			warning: (msg, pos) -> frame.services.warning(msg, pos),
			info: (msg, pos) -> frame.services.info(msg, pos),
			error: report,
			fatalError: report,
			getMessages: () -> [for (m in frame.services.getMessages()) message(m)],
			filterMessages: filterMessages,
			getLocalImports: () -> frame.services.getLocalImports(),
			getLocalModule: () -> frame.site.typer?.context.getModulePath() ?? MacroState.getLocalModule(),
			getLocalMethod: () -> {
				final owner = frame.site.typer?.callSite?.getOwner();
				if (owner == null)
					return MacroState.getLocalMethod();
				var methodName:Null<String> = null;
				switch (owner) {
					case Method(d, _, _):
						methodName = HxFunctionDecl.getName(d);
					case FieldInitializer(f, _):
						methodName = f.name;
				}
				return methodName;
			},
			getCallArguments: () -> Wire.readOptionalExprs(call(Wire.requestGetCallArguments())),
			getBuildFields: () -> Wire.readOptionalFields(call(Wire.requestGetBuildFields())),
			withImports: withImports,
			parse: (src, pos) -> Wire.readExpr(call(Wire.requestParse(src, pos, false))),
			parseInlineString: (src, pos) -> Wire.readExpr(call(Wire.requestParse(src, pos, true))),
			defineType: (td, dep) -> unit(Wire.requestDefineType(expansion().typeDefinition(td), dep)),
			defineModule: (path, types, imports, usings) -> {
				final walker = expansion();
				unit(Wire.requestDefineModule(path, [for (item in types) walker.typeDefinition(item)], imports,
					usings == null ? null : [for (item in usings) walker.path(item)]));
			},
			typeof: e -> isStored(e) ? retrieve(e).t : frame.wire.typeof(expand(e)),
			typeExpr: typeExpr,
			getType: name -> frame.wire.getType(name),
			resolveType: (ct, pos) -> frame.wire.resolveType(expansion().complex(ct), pos),
			follow: (t, once) -> frame.views.follow(t, once, false),
			followWithAbstracts: (t, once) -> frame.views.follow(t, once, true),
			unify: (a, b) -> frame.wire.unify(a, b),
			toComplexType: t -> frame.wire.toComplexType(t),
			typeToString: t -> frame.views.text(t),
			makeMonomorph: () -> frame.wire.makeMonomorph(),
			getExpectedType: () -> frame.wire.getExpectedType(),
			getLocalType: () -> frame.wire.getLocalType(),
			getLocalClass: () -> switch frame.wire.getLocalType() {
				case TInst(c, _): c;
				default: null;
			},
			storeTypedExpr: store,
			storeExpr: e -> store(typeExpr(e)),
			getTypedExpr: retrieve,
			typedToExpr: syntax,
			onAfterInitMacros: cb -> {
				if (frame == null)
					throw "Unsupported Context.onAfterInitMacros outside a macro call";
				afterInit.push(cb);
			},
			onTypeNotFound: cb -> {
				if (frame == null)
					throw "Unsupported Context.onTypeNotFound outside a macro call";
				final id = nextHookId--;
				missing.set(id, cb);
				MacroState.registerHook("onTypeNotFound", id);
			},
			onAfterTyping: cb -> register("afterTyping", batch -> cb([for (t in batch) moduleType(t)])),
			onGenerate: (cb, persistent) -> register("onGenerate", cb, persistent),
			onAfterGenerate: cb -> register("afterGenerate", _ -> cb())
		};
		adapter = new MacroInterpHostAdapter(callbacks);
	}

	/** The error callback runs only after the outer VM entry has unwound. */
	function report(msg:String, pos:Position):Void
		frame.diagnostic = InProcMacroSession.reportedAt(msg, pos, frame.site.file);

	/** Give the portable offsets their compiler position type before selecting the diagnostic call. */
	static function reported(error:MacroInterpMacroError, file:String):TyperError {
		final pos:Position = error.pos;
		return InProcMacroSession.reportedAt(error.message, pos, file);
	}

	public function invoke<T>(site:InterpCallSite, run:() -> T):T {
		return scoped(() -> {
			final services = MacroContextHostServices.forCall(site.file, site.anchor, site.typer, baseClassPaths, null, site.arguments);
			final parent = frame;
			final wire = new MacroTypeWire(req -> MacroContextHostServices.handle(services, req), MacroTypedExprWire.method);
			final views = new HxhxMacroInterpTypeViews(wire);
			if (services.types != null)
				services.types.interpreterTypes = {checkConstructor: (e, ctx) -> views.checkConstructor(e, ctx), abstractValue: t -> views.abstractValue(t)};
			frame = {
				site: site,
				services: services,
				wire: wire,
				views: views,
				diagnostic: null
			};
			return protect(() -> {
				try
					return run()
				catch (error:MacroInterpMacroError) {
					throw frame.diagnostic ?? reported(error, site.file);
				} catch (signal:MacroInterpControl) {
					switch signal.kind {
						case ThrowSignal(VMacroError(error)) | Diagnostic(error):
							throw reported(error, site.file);
						case ThrowSignal(value): throw "the macro failed: " + render(value, vm);
						default: throw "Unexpected macro control transfer " + signal.kind.getName();
					}
				} catch (error:haxe.macro.Expr.Error) {
					throw InProcMacroSession.reportedAt(error.message, error.pos, site.file);
				}
			}, _ -> frame = parent);
		});
	}

	/** Translate positioned compiler answers before the plugin wire would
		turn them into a non-catchable native abort. */
	function call(request:String):String {
		final response = MacroContextHostServices.handle(frame.services, request);
		final failure = Wire.failureOf(response);
		if (failure.failed && failure.kind == Wire.ERROR && failure.position != null)
			throw new haxe.macro.Expr.Error(failure.message, failure.position);
		return response;
	}

	function unit(request:String):Void
		Wire.readUnit(call(request));

	public function emitOcamlModule(name:String, source:String):Void
		unit(Wire.requestCompilerEmitOcamlModule(name, source));

	static function message(m:MacroWireMessage):Message
		return switch m.kind {
			case "info": Info(m.msg, m.pos);
			case "warning": Warning(m.msg, m.pos);
			default: throw "Unknown compiler message " + m.kind;
		}

	function filterMessages(keep:Message->Bool):Void {
		final services = frame.services;
		final before = services.getMessages();
		final kept = protect(() -> before.filter(m -> keep(message(m))), ok -> {
			if (!ok)
				services.replaceMessages(before);
		});
		services.replaceMessages(kept);
	}

	function withImports(imports:Array<String>, usings:Array<String>, run:() -> Void):Void {
		unit(Wire.requestPushImports(imports, usings));
		protect(() -> {
			run();
			return true;
		}, _ -> unit(Wire.requestPopImports()));
	}

	function typing():MacroTypeServices
		return frame.services.types ?? throw "Stored expressions require a typing context";

	function store(t:TypedExpr):Expr {
		final key:Expr = {expr: EConst(CInt(Std.string(stored.length))), pos: t.pos};
		stored.push(new HxhxMacroInterpStoredExpr(t, frame.wire, typing()));
		return {expr: EMeta({name: ":storedTypedExpr", params: [], pos: t.pos}, key), pos: t.pos};
	}

	function retrieve(e:Expr):TypedExpr {
		switch e.expr {
			case EMeta({name: ":storedTypedExpr", params: null | []}, {expr: EConst(CInt(key, null))}):
				final id = Std.parseInt(key);
				if (id != null && id >= 0 && id < stored.length && Std.string(id) == key)
					return stored[id].read(frame.wire, typing());
			default:
		}
		throw "Invalid stored expression";
	}

	static function isStored(e:Expr):Bool
		return e.expr.match(EMeta({name: ":storedTypedExpr"}, _));

	function syntax(tree:TypedExpr):Expr
		return new HxhxMacroInterpSyntax(frame.wire).expr(tree);

	function expansion():HxhxMacroInterpExpansion
		return new HxhxMacroInterpExpansion(e -> syntax(retrieve(e)));

	public function expand(e:Expr):Expr
		return expansion().expr(e);

	public function expandField(field:Field):Field
		return expansion().field(field);

	public function expandComplex(value:hxhxmacrointerp.MacroInterpValue):Null<ComplexType>
		return expansion().complex(new hxhxmacrointerp.MacroInterpExprReader(vm).complexType(value));

	/** A rebuilt expression pass owns a new index. Keep hook closures, but
		resolve every declaration in the final project's live handle scope. */
	public function bindProject(typer:MacroCallTyper, ?batch:HookBatch):Void {
		project = typer;
		projectBatch = batch;
	}

	/** A declaration in the typed batch can be private to a different
		module. Export its identity directly instead of resolving its name
		again through the hook's public import scope. */
	public function declarationType(t:TyType):Type {
		final payload = @:privateAccess typing().respond(t);
		final reader = Wire.value(payload);
		final result = frame.wire.readType(reader);
		reader.finish();
		return result;
	}

	public function runAfterInitMacros():Void {
		for (cb in afterInit)
			invoke({file: "<--macro>", typer: project}, () -> {
				cb();
				return true;
			});
		afterInit.resize(0);
	}

	/** Consume only this callback's definitions. The loader needs them in
		its index before retrying the failed lookup, including side effects
		from a callback returning null. */
	public function runTypeNotFoundHook(id:Int, path:String):Bool {
		final cb = missing.get(id) ?? throw 'Unknown type-not-found hook #$id';
		final start = MacroState.pendingDefinedModuleCount();
		return invoke({file: "<onTypeNotFound>", typer: project}, () -> {
			final td = cb(path);
			if (td != null)
				unit(Wire.requestDefineType(expansion().typeDefinition(td), null));
			final defined = MacroState.drainDefinedModulesSince(start);
			if (project == null)
				return td != null || defined.length > 0;
			project.loader?.registerDefinedModules(defined);
			final index = project.context.getIndex();
			return td != null || index.getTypeDeclaration(path) != null || index.getRegisteredModule(path) != null;
		});
	}

	function typeExpr(e:Expr):TypedExpr
		return isStored(e) ? retrieve(e) : MacroTypedExprWire.typeExpr(frame.wire, expand(e));

	static function moduleType(t:Type):ModuleType
		return switch t {
			case TInst(c, _): TClassDecl(c);
			case TEnum(e, _): TEnumDecl(e);
			case TType(d, _): TTypeDecl(d);
			case TAbstract(a, _): TAbstract(a);
			default: throw "Expected a declaration in afterTyping";
		}

	function register(kind:String, invoke:Array<Type>->Void, persistent:Bool = true):Void {
		// Builtin hooks index their own arrays from zero, even if registered
		// later. Keep interpreter IDs disjoint in either registration order.
		final id = nextHookId--;
		MacroState.registerHook(kind, id, persistent);
		// Hooks inherit the module, never the completed macro's arguments,
		// build fields or function-local scope.
		final origin = frame.site.typer;
		final typer:Null<MacroCallTyper> = origin == null ? null : {context: origin.context, loader: origin.loader, metadataOverlay: origin.metadataOverlay};
		hooks.set(kind + ":" + id, {site: {file: frame.site.file, typer: typer}, invoke: invoke});
	}

	public function close():Void {
		hooks.clear();
		afterInit.resize(0);
		missing.clear();
		project = null;
		projectBatch = null;
		stored.resize(0);
	}

	/** Preserve the registering module's scope across an expression pass
		rebuild. Resolve its imports and current class in the live index. */
	function hookTyper(origin:Null<MacroCallTyper>):Null<MacroCallTyper> {
		if (project == null)
			return origin;
		if (origin == null)
			return project;
		final context = origin.context;
		final index = project.context.getIndex();
		final loader = project.loader;
		final directives = context.getDirectives();
		final module = context.getModulePath();
		final pack = context.getPackagePath();
		final resolved = TyperStage.resolveModuleDirectives(directives, pack, module, index, loader);
		return {
			context: new TyperContext(index, context.getFilePath(), module, pack, directives, context.getClassFullName(), loader, resolved),
			loader: loader,
			metadataOverlay: origin.metadataOverlay
		};
	}

	public function runHook(kind:String, id:Int, ?batch:HookBatch):Void {
		final hook = hooks.get(kind + ":" + id) ?? throw 'Unknown macro hook $kind #$id';
		final site:InterpCallSite = {file: hook.site.file, typer: hookTyper(hook.site.typer)};
		final types = batch ?? projectBatch;
		invoke(site, () -> {
			hook.invoke(types == null || kind == "afterGenerate" ? [] : types.resolve(frame.wire));
			return true;
		});
	}
}
