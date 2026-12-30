package hxhx.macro;

import hxhx.CompilationRequestOutput;
import hxhx.macro.ExprMacroDispatch;

/** Read the latest search paths without depending on the native plugin builder. */
typedef InterpSources = {
	final classPaths:Array<String>;
	final macroClassPaths:Array<String>;
	final defines:Array<String>;
	final standardRoot:String;
}

/** One interpreter per Stage3 request. Macro source is typed independently
	of the target program. Only the latter supplies Context answers to hooks. */
class HxhxMacroInterpRuntime {
	public final builtins:InProcMacroSession;

	final runner:HxhxMacroInterpRunner;
	var frontend:Null<MacroFrontend>;
	var sources:() -> InterpSources;
	var output:Null<CompilationRequestOutput>;

	public static function openSession(?baseClassPaths:Array<String>, ?envSnapshot:() -> haxe.ds.StringMap<String>,
			?fileReads:hxhxmacrointerp.MacroInterpFileReads):MacroRuntimeSession {
		final runtime = new HxhxMacroInterpRuntime(baseClassPaths ?? [], envSnapshot, fileReads);
		return wrap(runtime.runner, runtime);
	}

	/** A standalone host discovers project macros through selected calls. */
	public static function openStandalone(paths:Array<String>, files:hxhxmacrointerp.MacroInterpFileReads):MacroRuntimeSession {
		final runtime = new HxhxMacroInterpRuntime(paths, () -> Sys.environment(), files);
		return session(runtime.runner, runtime, true);
	}

	/** Accept project init calls and structured macro dispatch. Native
		artifacts and text-only expressions cannot enter the interpreter. */
	public static function wrap(runner:HxhxMacroInterpRunner, ?runtime:HxhxMacroInterpRuntime):MacroRuntimeSession {
		return session(runner, runtime, false);
	}

	static function session(runner:HxhxMacroInterpRunner, runtime:Null<HxhxMacroInterpRuntime>, onDemand:Bool):MacroRuntimeSession {
		function rejectPlugin(path:String, id:String):Array<String>
			throw "Native plugin loading is unavailable in the interpreter";
		return {
			interp: runtime,
			bindHookProgram: runtime == null ? null : (modules, index, loader) -> {
				runtime.builtins.bindHookProgram(modules, index, loader);
				runtime.bindProject(index, loader, modules);
			},
			run: expr -> {
				if (runtime != null)
					return runtime.run(expr);
				var out = "";
				switch (InitMacroCallParser.parse(expr)) {
					case ProjectCall(key, args):
						out = runner.runInitDeclaration(key, args);
					case Unsupported(reason):
						throw reason;
					case Builtin(_):
						throw "Expected a project init macro";
				}
				return out;
			},
			runHook: (kind, id) -> {
				if (runtime != null && id >= 0)
					runtime.builtins.runHook(kind, id);
				else
					runner.runHook(kind, id);
			},
			runTypeNotFoundHook: runner.runTypeNotFoundHook,
			expandExpr: expr -> runtime != null ? runtime.builtins.expandExpr(expr) : throw "Use selected expression macro dispatch",
			expandSelected: onDemand && runtime != null ? runtime.expandSelected : runner.expandSelected,
			loadProjectMacroPlugin: rejectPlugin,
			loadInitMacroPlugin: rejectPlugin,
			runInitDeclaration: (key, args) -> {
				if (runtime != null)
					runtime.ensure([key], "init");
				return runner.runInitDeclaration(key, args);
			},
			runBuildDeclaration: runner.runBuildDeclaration,
			runGenericBuildDeclaration: runner.runGenericBuildDeclaration,
			close: () -> {
				runner.close();
				if (runtime != null)
					runtime.builtins.close();
			}
		};
	}

	function new(paths:Array<String>, envSnapshot:Null<() -> haxe.ds.StringMap<String>>, fileReads:Null<hxhxmacrointerp.MacroInterpFileReads>) {
		builtins = new InProcMacroSession(null, paths);
		runner = new HxhxMacroInterpRunner(new TyperIndex(), null, [], paths, envSnapshot, fileReads);
		sources = () -> {
			final all = MacroState.listClassPaths().concat(paths);
			return {
				classPaths: all,
				macroClassPaths: all,
				defines: [],
				standardRoot: ""
			};
		};
	}

	/** A standalone expression pass has no plugin discovery round. Load the
		selected project owner on demand in the interpreter's own frontend. */
	function expandSelected(request:ExprMacroDispatchRequest):ExprMacroDispatchResult {
		final declaration = request.getDeclaration();
		final key = declaration.getOwner().getCanonicalName() + "." + declaration.getSignature().getName();
		if (!runner.hasDeclaration(key)) {
			final owner = request.getTyper()?.context.getIndex().getRegisteredModule(declaration.getModulePath());
			final sdk = sources().standardRoot;
			if (owner != null
				&& sdk.length > 0
				&& StringTools.startsWith(ResolvedModule.getFilePath(owner), haxe.io.Path.addTrailingSlash(sdk)))
				return StdlibExprMacros.tryExpand(key, request, false) ?? Unavailable("standard library macro");
			ensure([key], "expr");
		}
		return runner.expandSelected(request);
	}

	public function configure(sources:() -> InterpSources, output:Null<CompilationRequestOutput>):Void {
		this.sources = sources;
		this.output = output;
		runner.host.output = output;
	}

	/** Resolve a new owner against the paths and defines visible at this
		call, then append its executable dependencies to the live program.
		Already materialized classes keep their original declaration identity. */
	public function ensure(keys:Array<String>, phase:String):Void {
		final missing = [for (key in keys) if (!runner.hasDeclaration(key)) key];
		if (missing.length == 0)
			return;
		final current = sources();
		final defines = MacroFrontend.macroDefines(current.defines);
		if (frontend == null || !frontend.matches(current, defines))
			frontend = new MacroFrontend(current, defines);
		final roots = new Array<String>();
		for (key in missing) {
			final owner = InitMacroCallParser.ownerTypePath(key);
			final info = frontend.loader.ensureNominalAvailable(owner);
			if (info == null)
				throw 'Missing macro owner $owner for $key';
			if (!roots.contains(info.getModulePath()))
				roots.push(info.getModulePath());
		}
		runner.extend(frontend.index, frontend.loader, roots, frontend.includes);
		for (key in missing)
			if (!runner.hasDeclaration(key))
				throw 'Missing interpreted macro declaration $key';
		CompilationRequestOutput.writeStdoutLine(output, 'macro_interp_$phase=loaded');
	}

	/** Compiler methods can also be written without their class prefix in
		CLI expressions. The existing parser validates every constant argument. */
	public function run(expr:String):String {
		final text = StringTools.trim(expr ?? "");
		final name = StringTools.trim(text.substring(0, text.indexOf("(")));
		final call = switch name {
			case "addMetadata" | "addGlobalMetadata" | "define" | "addClassPath": InitMacroCallParser.parse("Compiler." + text);
			case "include":
				// Keep include("Module") on the builtin path. Let the parser
				// distinguish multiple arguments from commas inside a string.
				switch InitMacroCallParser.parse("Compiler." + text) {
					case parsed = ProjectCall(_, args) if (args.length > 1): parsed;
					default: InitMacroCallParser.parse(text);
				}
			default: InitMacroCallParser.parse(text);
		};
		var out = "";
		switch (call) {
			case Builtin(raw):
				out = builtins.run(raw);
			case Unsupported(reason):
				throw reason;
			case ProjectCall(key, args):
				switch (InitMacroCallParser.ownerTypePath(key)) {
					case "Compiler" | "haxe.macro.Compiler":
						out = runner.runCompilerCall(key.substr(key.lastIndexOf(".") + 1), args);
					default:
						ensure([key], "init");
						out = runner.runInitDeclaration(key, args);
				}
		}
		return out;
	}

	public function finishInit():Void {
		final index = new TyperIndex();
		final paths = sources().classPaths;
		bindProject(index, new ModuleLoader(paths, MacroState.contextDefines(), index, null, false));
		runner.runAfterInitMacros();
	}

	/** Build the batch from the actual published typed revisions. Class
		refs are resolved afresh in each callback's own handle scope. */
	public function bindProject(index:TyperIndex, loader:ModuleLoader, ?typed:Array<TypedModule>):Void {
		final site:MacroCallTyper = {context: new TyperContext(index, "<macro hook>", "", "", [], "", loader), loader: loader};
		runner.host.bindProject(site, typed == null ? null : wire -> {
			final batch = new Array<haxe.macro.Type>();
			for (module in typed) {
				final source = index.getTypedInputRevision(module).source;
				final path = ResolvedModule.getModulePath(source);
				for (info in index.getDeclaredByModulePath(path)) {
					final t = runner.host.declarationType(MacroTypeServices.nominalTypeOf(info));
					// The compiler's top type has no corresponding ModuleType.
					if (!t.match(TDynamic(_)))
						batch.push(t);
				}
				for (alias in HxModuleDecl.getTypedefs(ResolvedModule.getParsed(source).getDecl())) {
					final key = path.split(".").pop() == alias.getName() ? path : path + "." + alias.getName();
					final declaration = index.getTypeDeclaration(key) ?? throw 'Missing typed alias $key';
					batch.push(runner.host.declarationType(index.resolveAliasDeclaration(declaration)));
				}
			}
			return batch;
		});
	}
}

/** A header can be visited before its class is materialized. Start a fresh
	index and loader when either search paths or conditional compilation
	change. The runner retains the classes it already initialized. */
private class MacroFrontend {
	public final index = new TyperIndex();
	public final loader:ModuleLoader;

	final defines:haxe.ds.StringMap<String>;
	final paths:InterpSources;
	final context:MacroCompilationContext;

	public function new(paths:InterpSources, defines:haxe.ds.StringMap<String>) {
		this.paths = paths;
		this.defines = defines;
		// Target overlays implement the output platform's runtime, not the interpreter's.
		final lookup = paths.standardRoot.length == 0 ? paths.classPaths : paths.macroClassPaths.concat([paths.standardRoot]);
		context = MacroCompilationContext.forMacroClassPaths(paths.macroClassPaths, lookup);
		loader = new InterpreterLoader(lookup, defines, index, null, false, null, null, context);
	}

	public function matches(current:InterpSources, next:haxe.ds.StringMap<String>):Bool {
		function same(a:Array<String>, b:Array<String>):Bool {
			if (a.length != b.length)
				return false;
			for (i => path in a)
				if (path != b[i])
					return false;
			return true;
		}
		for (name => value in next)
			if (defines.get(name) != value)
				return false;
		for (name in defines.keys())
			if (!next.exists(name))
				return false;
		return paths.standardRoot == current.standardRoot
			&& same(paths.classPaths, current.classPaths)
			&& same(paths.macroClassPaths, current.macroClassPaths);
	}

	/** Context.defined queries the target through the host. Source filtering
		uses only user defines and the interpreter's own platform. */
	public static function macroDefines(raw:Array<String>):haxe.ds.StringMap<String> {
		final entries = [for (pair in MacroState.listDefinesPairsSorted()) pair[0] + "=" + pair[1]];
		final filtered = ProjectMacroPluginCache.pluginDefines(raw.concat(entries));
		final defines = HxDefineMap.fromRawDefines(filtered);
		for (name in ["ocaml", "ocaml_output", "ocaml_profile", "ocaml-output", "ocaml-profile"])
			defines.remove(name);
		for (name in ["macro", "eval", "sys"])
			defines.set(name, "1");
		return defines;
	}

	public function includes(module:ResolvedModule):Bool {
		final file = ResolvedModule.getFilePath(module);
		return context.isMacroModule(ResolvedModule.getModulePath(module), file)
			&& !CompilerBundledSources.owns(file)
			&& (paths.standardRoot.length == 0 || !StringTools.startsWith(file, haxe.io.Path.addTrailingSlash(paths.standardRoot)));
	}
}

/** Only the macro frontend executes splices in the VM. Target loaders and
	plugin compilations retain their own quotation rules. */
private class InterpreterLoader extends ModuleLoader {
	override public function usesRuntimeReification():Bool
		return true;
}
