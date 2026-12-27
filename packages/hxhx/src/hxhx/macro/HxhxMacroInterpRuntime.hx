package hxhx.macro;

import hxhx.CompilationRequestOutput;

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

	public static function openSession(?baseClassPaths:Array<String>):MacroRuntimeSession {
		final runtime = new HxhxMacroInterpRuntime(baseClassPaths ?? []);
		return runtime.runner.asMacroRuntimeSession(runtime);
	}

	function new(paths:Array<String>) {
		builtins = new InProcMacroSession(null, paths);
		runner = new HxhxMacroInterpRunner(new TyperIndex(), null, [], paths);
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

	public function configure(sources:() -> InterpSources, output:Null<CompilationRequestOutput>):Void {
		this.sources = sources;
		this.output = output;
	}

	/** Resolve a new owner against the paths and defines visible at this
		call, then append its executable dependencies to the live program.
		Already materialized classes keep their original declaration identity. */
	public function ensure(keys:Array<String>, phase:String):Void {
		final missing = [for (key in keys) if (!runner.hasDeclaration(key)) key];
		if (missing.length == 0)
			return;
		final current = sources();
		if (frontend == null || !frontend.matches(current))
			frontend = new MacroFrontend(current);
		frontend.refreshDefines(current.defines);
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
		final text = StringTools.trim(expr);
		final name = StringTools.trim(text.substring(0, text.indexOf("(")));
		final normalized = switch name {
			case "addMetadata" | "addGlobalMetadata" | "define" | "addClassPath": "Compiler." + text;
			default: text;
		};
		return switch InitMacroCallParser.parse(normalized) {
			case Builtin(raw): builtins.run(raw);
			case Unsupported(reason): throw reason;
			case ProjectCall(key, args):
				switch InitMacroCallParser.ownerTypePath(key) {
					case "Compiler" | "haxe.macro.Compiler":
						runner.runCompilerCall(key.substr(key.lastIndexOf(".") + 1), args);
					default:
						ensure([key], "init");
						runner.runInitDeclaration(key, args);
				}
		};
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

/** Keep the macro type graph while its search paths are stable. The loader
	reads this map on each new parse. Changing paths starts a fresh lookup
	context without replacing the runner or any initialized classes. */
private class MacroFrontend {
	public final index = new TyperIndex();
	public final loader:ModuleLoader;

	final defines = new haxe.ds.StringMap<String>();
	final paths:InterpSources;
	final context:MacroCompilationContext;

	public function new(paths:InterpSources) {
		this.paths = paths;
		context = MacroCompilationContext.forMacroClassPaths(paths.macroClassPaths, paths.classPaths);
		loader = new ModuleLoader(paths.classPaths, defines, index, null, false, null, null, context);
	}

	public function matches(current:InterpSources):Bool {
		function same(a:Array<String>, b:Array<String>):Bool {
			if (a.length != b.length)
				return false;
			for (i => path in a)
				if (path != b[i])
					return false;
			return true;
		}
		return paths.standardRoot == current.standardRoot
			&& same(paths.classPaths, current.classPaths)
			&& same(paths.macroClassPaths, current.macroClassPaths);
	}

	public function refreshDefines(raw:Array<String>):Void {
		defines.clear();
		for (name => value in HxDefineMap.fromRawDefines(raw))
			defines.set(name, value);
		for (name => value in MacroState.contextDefines())
			defines.set(name, value);
	}

	public function includes(module:ResolvedModule):Bool {
		final file = ResolvedModule.getFilePath(module);
		return context.isMacroModule(ResolvedModule.getModulePath(module), file)
			&& !CompilerBundledSources.owns(file)
			&& (paths.standardRoot.length == 0 || !StringTools.startsWith(file, haxe.io.Path.addTrailingSlash(paths.standardRoot)));
	}
}
