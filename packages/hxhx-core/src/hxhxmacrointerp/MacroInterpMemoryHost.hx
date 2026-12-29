package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.io.Bytes;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpExprCodec;
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpSnapshot;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

typedef MacroInterpMemoryContext = {
	final ?environment:StringMap<String>;
	final ?files:StringMap<Bytes>;
	final ?directories:Array<String>;
	final ?configuration:MacroInterpCompilerContext.Configuration;
	final ?callArguments:Array<Value>;
	final ?localUsings:Array<String>;
	final ?typedToExpr:Value->Value;
	final ?pos:MacroInterpPosInfos;
	final ?localModule:String;
	final ?localMethod:String;
	final ?buildFields:Array<MacroInterpValue>;
	final ?parser:(String, MacroInterpPosInfos) -> MacroInterpValue;
	final ?inlineParser:(String, MacroInterpPosInfos) -> Value;
	final ?classPath:Array<String>;
	final ?resolvePath:String->Null<String>;
	final ?output:String;
	final ?resources:StringMap<Bytes>;
	final ?types:StringMap<Value>;
	final ?modules:StringMap<Array<Value>>;
	final ?localClass:Value;
	final ?localType:Value;
	final ?expectedType:Value;
	final ?localImports:Array<Value>;
	final ?localVars:StringMap<Value>;
	final ?resolveType:(Value, MacroInterpPosInfos) -> Value;
	final ?typeExpr:Value->Value;
	final ?typeof:Value->Value;
	final ?follow:(Value, Bool) -> Value;
	final ?followWithAbstracts:(Value, Bool) -> Value;
	final ?unify:(Value, Value) -> Bool;
	final ?toComplexType:Value->Value;
	final ?typeToString:Value->String;
}

enum abstract MacroInterpDiagnosticKind(String) to String {
	var Warning = "warning";
	var Info = "info";
	var Error = "error";
}

/** Standalone host for one compilation. Haxe 4.3.7 drains persistent, ordinary
	and after-generation callbacks in order. New registrations join a current
	or future phase, but never reopen a completed phase. */
@:allow(hxhxmacrointerp.MacroInterpHostAdapter)
class MacroInterpMemoryHost extends MacroInterpHostApi {
	var arguments:Null<Array<Value>>;
	var imports:Null<Array<Value>>;
	var usings:Array<String>;

	public final reuseCalls:Array<{modulePath:String, macroCall:String}> = [];
	public final allowedPackages:Array<String> = [];
	public final nullSafetyRules:Array<{path:String, mode:haxe.macro.Compiler.NullSafetyMode, recursive:Bool}> = [];

	final variables:StringMap<String>;
	final reads:MacroInterpFileReads;
	final flags = new StringMap<String>();
	final context:MacroInterpMemoryContext;
	final config:Value;
	var build:Null<{fields:Array<Value>, localClass:Value}>;
	final missingTypes:Array<String->Value> = [];
	final stored:Array<Value> = [];
	final classPath:Array<String>;
	final resources = new StringMap<Bytes>();
	var output:String;
	final afterInit:Array<() -> Void> = [];
	final afterTyping:Array<Array<Value>->Void> = [];
	var initDone = false;
	var typingStarted = false;
	final persistentGenerators:Array<Array<MacroInterpValue>->Void> = [];
	final generators:Array<Array<MacroInterpValue>->Void> = [];
	final after:Array<() -> Void> = [];
	var generationFailed = false;

	static inline final callbackLimit = 4096;

	var registrations = 0;
	var invocations = 0;

	public final diagnostics:Array<{kind:MacroInterpDiagnosticKind, message:String, pos:MacroInterpPosInfos}> = [];
	public final traces:Array<{message:String, pos:MacroInterpPosInfos}> = [];
	public final metadata:Array<{
		pathFilter:String,
		meta:String,
		recursive:Bool,
		toTypes:Bool,
		toFields:Bool
	}> = [];
	public var parser:Null<(String, MacroInterpPosInfos) -> MacroInterpValue>;
	public final keeps:Array<{path:Null<String>, paths:Null<Array<String>>, recursive:Bool}> = [];
	public final excludes:Array<{pack:String, recursive:Bool}> = [];
	public final includes:Array<{
		pack:String,
		recursive:Bool,
		ignore:Null<Array<String>>,
		classPaths:Null<Array<String>>,
		strict:Bool
	}> = [];
	public final addedMetadata:Array<{
		meta:String,
		className:String,
		field:Null<String>,
		isStatic:Bool
	}> = [];
	public final dependencies:Array<{modulePath:String, externFile:String}> = [];
	public final definedTypes:Array<{td:TypeDefinition, moduleDependency:Null<String>}> = [];
	public final definedModules:Array<{
		modulePath:String,
		types:Array<TypeDefinition>,
		imports:Null<Array<ImportExpr>>,
		usings:Null<Array<TypePath>>
	}> = [];

	public function new(?context:MacroInterpMemoryContext) {
		this.context = context ?? {};
		variables = this.context.environment?.copy() ?? new StringMap<String>();
		reads = MacroInterpMemoryFiles.snapshot(this.context.files, this.context.directories);
		// A standalone request has no command line or filesystem search path
		// unless the embedding caller supplies one.
		config = MacroInterpCompilerContext.configuration(this.context.configuration ?? {
			version: 4307,
			args: [],
			debug: false,
			verbose: false,
			foptimize: true,
			platform: Eval,
			stdPath: [],
			mainClass: null,
			packageRules: []
		});
		parser = this.context.parser;
		arguments = this.context.callArguments == null ? null : snapshot(this.context.callArguments);
		imports = this.context.localImports;
		usings = this.context.localUsings == null ? [] : [for (item in this.context.localUsings) item];
		classPath = this.context.classPath == null ? [] : [for (item in this.context.classPath) item];
		output = this.context.output ?? "";
		if (this.context.resources != null)
			for (name => data in this.context.resources)
				addResource(name, data);
	}

	static function canonical(name:String):String
		return StringTools.replace(name, "-", "_");

	public function getEnv(name:String):Null<String>
		return variables.get(name);

	public function environment():StringMap<String>
		return variables.copy();

	public function fileReads():MacroInterpFileReads
		return reads;

	public function defined(name:String):Bool
		return flags.exists(canonical(name));

	public function definedValue(name:String):Null<String>
		return flags.get(canonical(name));

	/** Lookups accept mixed separators. Enumeration exposes only the two
		uniform spellings, derived from the same current value. */
	public function getDefines():StringMap<String> {
		return aliases(flags);
	}

	static function aliases(flags:StringMap<String>):StringMap<String> {
		final result = flags.copy();
		for (key => value in flags)
			if (key.indexOf("_") >= 0)
				result.set(StringTools.replace(key, "_", "-"), value);
		return result;
	}

	public function define(flag:String, ?value:String):Void
		flags.set(canonical(flag), value ?? "1");

	public function currentPos():MacroInterpPosInfos
		return context.pos == null ? {file: "", min: 0, max: 0} : {file: context.pos.file, min: context.pos.min, max: context.pos.max};

	public function emitTrace(msg:String, pos:MacroInterpPosInfos):Void
		traces.push({message: msg, pos: pos});

	public function warning(msg:String, pos:MacroInterpPosInfos):Void
		diagnostics.push({kind: Warning, message: msg, pos: pos});

	public function info(msg:String, pos:MacroInterpPosInfos):Void
		diagnostics.push({kind: Info, message: msg, pos: pos});

	public function error(msg:String, pos:MacroInterpPosInfos):Void
		diagnostics.push({kind: MacroInterpDiagnosticKind.Error, message: msg, pos: pos});

	public function fatalError(msg:String, pos:MacroInterpPosInfos):Void
		error(msg, pos);

	public function getCallArguments(?vm:MacroTypedExprInterp):Null<Array<Value>>
		return arguments == null ? null : snapshot(arguments, vm);

	public function withCallArguments(args:Null<Array<Value>>, invoke:() -> Value):Value {
		final previous = arguments;
		arguments = args == null ? null : snapshot(args);
		return MacroInterpCompilerContext.scoped(invoke, () -> arguments = previous);
	}

	static function diagnostic(kind:MacroInterpDiagnosticKind, s:String, p:MacroInterpPosInfos):Value
		return enumInstance("haxe.macro.Message", kind == Info ? "Info" : "Warning", kind == Info ? 0 : 1, [VString(s), packPosition(p)]);

	public function getMessages(?vm:MacroTypedExprInterp):Array<Value> {
		vm?.spend(diagnostics.length);
		return [for (d in diagnostics) if (d.kind != Error) diagnostic(d.kind, d.message, d.pos)];
	}

	/** Decide the whole filter before committing removals. A throwing
		predicate leaves messages intact, including any emitted by the predicate. */
	public function filterMessages(predicate:Value->Bool, ?vm:MacroTypedExprInterp):Void {
		vm?.spend(diagnostics.length);
		final batch = diagnostics.copy();
		final keep = [
			for (d in batch)
				d.kind == Error || predicate(diagnostic(d.kind, d.message, d.pos))
		];
		vm?.spend(diagnostics.length);
		var out = 0;
		for (i => d in diagnostics)
			if (i >= keep.length || keep[i])
				diagnostics[out++] = d;
		diagnostics.resize(out);
	}

	public function getLocalUsings():Array<String>
		return usings.copy();

	public function withImports(paths:Array<String>, usingPaths:Array<String>, invoke:() -> Value):Value {
		final previous = imports;
		final saved = usings;
		final pos = decodePosition(packPosition(currentPos()));
		final writer = new MacroInterpExprWriter();
		final extra = [
			for (path in paths) {
				final names = path.split(".");
				final wildcard = names[names.length - 1] == "*";
				if (wildcard) names.pop();
				writer.importExpr({path: [for (n in names) {name: n, pos: pos}], mode: wildcard ? IAll : INormal});
			}
		];
		final mergedImports = previous != null ? previous.copy() : [];
		for (entry in extra)
			mergedImports.push(entry);
		imports = mergedImports;
		usings = saved.concat(usingPaths);
		return MacroInterpCompilerContext.scoped(invoke, () -> {
			imports = previous;
			usings = saved;
		});
	}

	public function getTypedExpr(expr:Value, ?vm:MacroTypedExprInterp):Value {
		final saved = try storedExpr(expr) catch (e:Unsupported) throw MacroInterpControl.ThrowSignal(VString(e.message));
		if (saved == null)
			throw MacroInterpControl.ThrowSignal(VString("Invalid stored expression"));
		return snapshotValue(saved, vm);
	}

	public function typedToExpr(typed:Value):Value {
		final copy:Value = snapshotValue(typed);
		return snapshotValue(require(context.typedToExpr, "getTypedExpr")(copy));
	}

	public function getConfiguration(?vm:MacroTypedExprInterp):Value
		return snapshotValue(config, vm);

	public function registerModuleReuseCall(path:String, call:String):Void
		reuseCalls.push({modulePath: path, macroCall: call});

	public function allowPackage(path:String):Void {
		switch MacroInterpTypedTools.member(config, "packageRules") {
			case VStringMap(rules, _):
				rules.remove(path);
			default:
				throw new Unsupported("Missing package rules");
		}
		allowedPackages.push(path);
	}

	public function nullSafety(path:String, mode:haxe.macro.Compiler.NullSafetyMode, recursive:Bool):Void
		nullSafetyRules.push({path: path, mode: mode, recursive: recursive});

	public function getLocalModule():String
		return require(context.localModule, "getLocalModule");

	public function getLocalMethod():Null<String>
		return context.localMethod;

	public function getBuildFields():Null<Array<MacroInterpValue>> {
		final fields = build?.fields ?? context.buildFields;
		return fields == null ? null : snapshot(fields);
	}

	public function withBuildContext(fields:Array<Value>, localClass:Value, invoke:() -> Value):Value {
		final saved = build;
		build = {fields: fields, localClass: localClass};
		return MacroInterpCompilerContext.scoped(invoke, () -> build = saved);
	}

	public function parse(expr:String, pos:MacroInterpPosInfos):MacroInterpValue {
		if (parser == null)
			throw new MacroInterpUnsupportedError("Context.parse requires a host parser");
		return snapshotValue(parser(expr, pos));
	}

	/** Inline parsing needs source-relative child spans. A parser that assigns
		one position to the entire tree cannot supply that information. */
	public function parseInlineString(expr:String, pos:MacroInterpPosInfos):Value
		return snapshotValue(require(context.inlineParser, "parseInlineString")(expr, pos));

	public function getClassPath():Array<String>
		return classPath.copy();

	public function resolvePath(file:String):String
		return require(context.resolvePath, "resolvePath")(file) ?? throw MacroInterpControl.ThrowSignal(VString("File not found '" + file + "'"));

	public function addResource(name:String, data:Bytes):Void {
		if (name == "")
			throw MacroInterpControl.ThrowSignal(VString("Empty resource name"));
		resources.set(name, data.sub(0, data.length));
	}

	public function getResource(name:String, ?vm:MacroTypedExprInterp):Null<Bytes>
		return MacroInterpByteStreams.copyResource(resources.get(name), vm == null ? null : vm.spend);

	public function getResources(?vm:MacroTypedExprInterp):StringMap<Bytes>
		return [
			for (key => b in resources)
				key => {
					vm?.spend(1);
					vm?.spend(b.length);
					b.sub(0, b.length);
				}
		];

	public function getType(name:String):Value {
		final t = context.types?.get(name) ?? throw MacroInterpControl.ThrowSignal(VString("Type not found '" + name + "'"));
		return snapshotValue(t);
	}

	public function getModule(name:String):Array<Value> {
		final types = context.modules?.get(name) ?? throw new MacroInterpMacroError("Type not found : " + name, currentPos(), false);
		return snapshot(types);
	}

	/** An explicit VNull represents a valid absent local. An omitted capability
		must not silently invent typing information or a successful unification. */
	static function require<T>(value:Null<T>, name:String):T
		return value ?? throw new Unsupported('Missing macro host capability: $name');

	public function getLocalClass():Value
		return snapshotValue(build?.localClass ?? require(context.localClass, "getLocalClass"));

	public function getLocalType():Value
		return snapshotValue(require(context.localType, "getLocalType"));

	public function getExpectedType():Value
		return snapshotValue(require(context.expectedType, "getExpectedType"));

	public function getLocalImports():Array<Value>
		return snapshot(require(imports, "getLocalImports"));

	public function getLocalVars():StringMap<Value> {
		final vars = require(context.localVars, "getLocalVars");
		final copy:Value = snapshotValue(stringMapValue(vars));
		return switch copy {
			case VStringMap(copy, _): copy;
			default: throw new Unsupported("Invalid local variable snapshot");
		}
	}

	public function resolveType(ct:Value, pos:MacroInterpPosInfos):Value
		return snapshotValue(require(context.resolveType, "resolveType")(ct, pos));

	public function complexTypeToType(ct:Value):Value
		return resolveType(ct, currentPos());

	/** Handles use ordinary macro syntax and an index local to this request.
		Typing a handle never re-evaluates or retypes the original expression. */
	public function storeTypedExpr(typed:Value, ?vm:MacroTypedExprInterp):Value {
		MacroInterpTypedTools.definition(typed);
		final pos = decodePosition(MacroInterpTypedTools.member(typed, "pos"));
		final index:Expr = {expr: EConst(CInt(Std.string(stored.length))), pos: pos};
		final metadata:MetadataEntry = {name: ":storedTypedExpr", params: [], pos: haxe.macro.PositionTools.make({file: "?", min: -1, max: -1})};
		final copy:Value = snapshotValue(typed, vm);
		stored.push(copy);
		return encodeExpr({expr: EMeta(metadata, index), pos: pos});
	}

	public function storeExpr(expr:Value):Value
		return storeTypedExpr(typeExpr(expr));

	function storedExpr(expr:Value):Null<Value> {
		if (!MacroInterpTypedTools.member(expr, "expr").match(VEnum("haxe.macro.ExprDef", "EMeta", _, _, _)))
			return null;
		return switch decodeExpr(expr).expr {
			case EMeta({name: ":storedTypedExpr", params: null | []}, {expr: EConst(CInt(key, null))}):
				final i = Std.parseInt(key);
				if (i == null || key != Std.string(i) || i < 0 || i >= stored.length)
					throw new Unsupported("Unknown stored expression");
				stored[i];
			case EMeta({name: ":storedTypedExpr"}, _): throw new Unsupported("Invalid stored expression");
			default: null;
		}
	}

	public function typeExpr(expr:Value):Value {
		final saved = storedExpr(expr);
		if (saved != null)
			return snapshotValue(saved);
		final copy:Value = snapshotValue(expr);
		return snapshotValue(require(context.typeExpr, "typeExpr")(copy));
	}

	public function typeof(expr:Value):Value {
		final saved = storedExpr(expr);
		if (saved != null)
			return snapshotValue(MacroInterpTypedTools.member(saved, "t"));
		final copy:Value = snapshotValue(expr);
		return snapshotValue(require(context.typeof, "typeof")(copy));
	}

	public function makeMonomorph():Value
		return MacroInterpTypeCodec.tag(haxe.macro.Type.TMono(null), [VRef({get: () -> VNull, toString: () -> "<mono>"})]);

	public function follow(t:Value, once:Bool):Value
		return snapshotValue(require(context.follow, "follow")(t, once));

	public function followWithAbstracts(t:Value, once:Bool):Value
		return snapshotValue(require(context.followWithAbstracts, "followWithAbstracts")(t, once));

	public function unify(t1:Value, t2:Value):Bool
		return require(context.unify, "unify")(t1, t2);

	public function toComplexType(t:Value):Value
		return snapshotValue(require(context.toComplexType, "toComplexType")(t));

	public function typeToString(t:Value):String
		return require(context.typeToString, "typeToString")(t);

	/** Record independent syntax for inspection. Adding a getType entry would
		require a typer to resolve the declaration and its dependencies. */
	public function defineType(td:Value, moduleDependency:Null<String>):Void
		definedTypes.push({td: MacroInterpExprCodec.decodeTypeDefinition(td), moduleDependency: moduleDependency});

	/** Record the module's syntax only. A full typer must populate the typed
		getModule and getType tables separately. */
	public function defineModule(modulePath:String, types:Array<Value>, imports:Null<Array<Value>>, usings:Null<Array<Value>>):Void {
		final reader = new MacroInterpExprReader();
		definedModules.push({
			modulePath: modulePath,
			types: [for (item in types) reader.typeDefinition(item)],
			imports: imports == null ? null : [for (item in imports) reader.importExpr(item)],
			usings: usings == null ? null : [for (item in usings) reader.typePath(item)]
		});
	}

	/** Record compiler intent for the caller. File discovery, DCE and output
		generation belong to a compiler host, outside the memory implementation. */
	public function keep(path:Null<String>, paths:Null<Array<String>>, recursive:Bool):Void
		keeps.push({path: path, paths: paths == null ? null : [for (item in paths) item], recursive: recursive});

	public function exclude(pack:String, recursive:Bool):Void
		excludes.push({pack: pack, recursive: recursive});

	public function include(pack:String, recursive:Bool, ignored:Null<Array<String>>, classPaths:Null<Array<String>>, strict:Bool):Void
		includes.push({
			pack: pack,
			recursive: recursive,
			ignore: ignored == null ? null : [for (item in ignored) item],
			classPaths: classPaths == null ? null : [for (item in classPaths) item],
			strict: strict
		});

	public function addMetadata(meta:String, className:String, field:Null<String>, isStatic:Bool):Void
		addedMetadata.push({
			meta: meta,
			className: className,
			field: field,
			isStatic: isStatic
		});

	public function addClassPath(path:String):Void
		classPath.unshift(haxe.io.Path.addTrailingSlash(path));

	public function getOutput():String
		return output;

	public function setOutput(file:String):Void
		output = file;

	public function registerModuleDependency(modulePath:String, externFile:String):Void
		dependencies.push({modulePath: modulePath, externFile: externFile});

	public function addGlobalMetadata(pathFilter:String, meta:String, recursive:Bool, toTypes:Bool, toFields:Bool):Void
		metadata.push({
			pathFilter: pathFilter,
			meta: meta,
			recursive: recursive,
			toTypes: toTypes,
			toFields: toFields
		});

	/** Bound retained closures and work separately. Typing can invoke a
		single registration in many different batches of the same request. */
	function register():Void {
		if (registrations >= callbackLimit)
			throw new MacroInterpStepLimitError("Exceeded macro callback registration limit");
		registrations++;
	}

	function beginCallback():Void {
		if (invocations >= callbackLimit)
			throw new MacroInterpStepLimitError("Exceeded macro callback limit");
		invocations++;
	}

	/** These callbacks persist across lookups. Only the first definition
		wins, and a miss still consumes a callback invocation. */
	public function onTypeNotFound(cb:String->Value):Void {
		register();
		missingTypes.push(cb);
	}

	public function fireTypeNotFound(name:String):Value {
		for (cb in missingTypes.copy()) {
			beginCallback();
			final result = cb(name);
			if (!result.match(VNull))
				return snapshotValue(result);
		}
		return VNull;
	}

	/** Once init has finished the compiler executes new registrations inline,
		including registrations made by an after-init callback itself. */
	public function onAfterInitMacros(cb:() -> Void):Void {
		register();
		if (initDone) {
			beginCallback();
			cb();
		} else
			afterInit.push(cb);
	}

	public function fireAfterInitMacros():Void {
		initDone = true;
		dispatch(afterInit, cb -> cb());
	}

	/** Haxe visits the same handlers newest-first for each new typing batch.
		Registrations during a batch do not join the active typing pass. */
	public function onAfterTyping(cb:Array<Value>->Void):Void {
		if (!typingStarted) {
			register();
			afterTyping.push(cb);
		}
	}

	public function fireAfterTyping(moduleTypes:Array<Value>):Void {
		typingStarted = true;
		final batch = afterTyping.copy();
		batch.reverse();
		dispatch(batch, cb -> {
			final copy:Array<Value> = snapshot(moduleTypes);
			cb(copy);
		});
	}

	public function onGenerate(cb:Array<MacroInterpValue>->Void, persistent:Bool):Void {
		register();
		(persistent ? persistentGenerators : generators).push(cb);
	}

	public function onAfterGenerate(cb:() -> Void):Void {
		register();
		after.push(cb);
	}

	public function fireGenerate(types:Array<MacroInterpValue>):Void {
		for (phase in [persistentGenerators, generators])
			dispatch(phase, cb -> {
				final copy:Array<Value> = snapshot(types);
				cb(copy);
			});
	}

	function markFailed():Void
		generationFailed = true;

	function canGenerate():Bool
		return !generationFailed && !Lambda.exists(diagnostics, d -> d.kind == Error);

	public function fireAfterGenerate():Void {
		if (canGenerate())
			dispatch(after, cb -> cb());
	}

	/** Context.error aborts one callback and prevents output generation.
		An uncaught macro throw, fatal error or VM limit aborts immediately.
		Each deferred callback gets a new VM budget, so bound the queue too. */
	function dispatch<T>(phase:Array<T>, run:T->Void):Void {
		var i = 0;
		while (i < phase.length) {
			beginCallback();
			try {
				run(phase[i++]);
			} catch (e:MacroInterpMacroError) {
				if (e.fatal)
					throw e;
				markFailed();
			}
		}
		phase.resize(0);
	}
}
