package hxhx.backend;

#if reflaxe_host
import haxe.io.Path;
import haxe.macro.Context;
import haxe.macro.ContextHost;
import haxe.macro.Type;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhx.macro.HxhxMacroInterpRuntime;
import hxhx.macro.MacroRuntimeMode;
import hxhx.Stage3ExprMacroPass;
import hxhx.macro.MacroTypeHandles;
import hxhx.macro.MacroTypeServices;
import hxhxmacrohost.MacroTypeWire;
import hxhxmacrohost.MacroTypedExprWire;

using Lambda;

/** The leading project paths select application modules in a filtered request. */
typedef Application = {
	final main:String;
	final ?applicationOnly:Bool;
	final ?roots:Array<String>;
	final standardRoot:String;
	final projectPaths:Int;
	final paths:Array<String>;
	final defines:haxe.ds.StringMap<String>;
}

/** Mirror the source checkout's haxelib classpaths, including the trailing slash of the Lix scope. */
function targetPaths(sdk:String):Array<String> {
	final envRoot = Sys.getEnv("HXHX_REPO_ROOT");
	final scope = Path.addTrailingSlash(envRoot != null && envRoot.length > 0 ? envRoot : Sys.getCwd());
	final lib = scope + "/packages/reflaxe.ocaml/";
	return [lib + "std/ocaml/_std", lib + "std", lib + "src", sdk];
}

/** Own a top-level frontend request, including failure during typing or a delayed field read. */
function generate(input:Application, lower:Array<Type>->Void):Void {
	MacroState.reset();
	// Use the decoder that also serves Context.getType, so both paths intern the same refs.
	final wire:MacroTypeWire = @:privateAccess Context.types;
	wire.resetRefs();
	try {
		compile(input, wire, lower);
	} catch (error:haxe.Exception) {
		wire.resetRefs();
		MacroState.reset();
		throw error;
	}
	wire.resetRefs();
	MacroState.reset();
}

/**
	The standalone frontend has fixed, normalized paths and runs no source-generating
	hooks during typing. Share exact lookups (including misses) between resolution
	and type inference for this request only. A new request sees newly added files.
**/
private function requestSources(paths:Array<String>):CompilerSourceProvider {
	final direct = new CompilerSourceProvider();
	final resolutions = new haxe.ds.StringMap<CompilerModuleResolution>();
	function resolve(search:Array<String>, name:String):CompilerModuleResolution {
		if (search != paths || name == null)
			return direct.resolveModule(search, name);
		final found = resolutions.get(name);
		if (found != null)
			return found;
		final resolution = direct.resolveModule(paths, name);
		resolutions.set(name, resolution);
		return resolution;
	}
	return CompilerSourceProvider.fromCallbacks(resolve, direct.readSource, direct.parseFilteredSource, direct.readDirectory, direct.isFile,
		direct.prepareFinish, direct.finish, direct.report);
}

/**
	Select calls in target scope. Only the interpreter reopens their owners with
	macro imports and the SDK image, excluding OCaml target overrides. Rebuild
	the index after expansion so retained declarations refer to the new bodies.
**/
private function expandMacros(roots:Array<ResolvedModule>, paths:Array<String>, input:Application, sources:CompilerSourceProvider,
		target:MacroCompilationContext):Stage3ExprMacroPassResult {
	final sdk = Path.normalize(sys.FileSystem.absolutePath(input.standardRoot));
	final project = paths.slice(0, input.projectPaths);
	final session = HxhxMacroInterpRuntime.openStandalone(project.concat([sdk]), MacroRuntimeMode.fileReads(Sys.getCwd()));
	final runtime = session.interp ?? throw "missing expression macro interpreter";
	runtime.configure(() -> {
		classPaths: paths,
		macroClassPaths: project,
		standardRoot: sdk,
		defines: [for (key => value in input.defines) key + "=" + value]
	}, new hxhx.CompilationRequestOutput(true));
	function open(index:TyperIndex):ModuleLoader {
		final loader = new ModuleLoader(paths, input.defines, index, null, true, sources, null, target);
		runtime.bindProject(index, loader);
		return loader;
	}
	final result = hxhx.macro.HxhxMacroInterpScope.protect(() -> Stage3ExprMacroPass.run(roots, session, [], open), _ -> session.close());
	for (call in result.unexecuted)
		if (!StringTools.startsWith(call.ownerFilePath, Path.addTrailingSlash(sdk)))
			throw call.filePath + ": " + call.declaration + ": " + call.reason;
	return result;
}

private function compile(input:Application, wire:MacroTypeWire, lower:Array<Type>->Void):Void {
	MacroState.setCompilationDefines(input.defines);
	final paths = [for (path in input.paths) Path.normalize(sys.FileSystem.absolutePath(path))];
	final sources = requestSources(paths);
	final target = MacroCompilationContext.standardMacroModulesOnly(true);
	final roots = ResolverStage.parseProjectRoots(paths, [input.main].concat(input.roots ?? []), input.defines, sources, target);
	final expanded = expandMacros(roots, paths, input, sources, target);
	final resolved = expanded.modules;
	final index = expanded.index;
	final loader = expanded.loader;
	// The filter controls output. Resolved library helpers still supply bodies to callers.
	function inputs(batch:Array<ResolvedModule>):Array<ResolvedModule> {
		if (input.applicationOnly != true)
			return batch;
		return batch.filter(module -> {
			if (module.sourceOrigin.selectedClassPathIndex < input.projectPaths)
				return true;
			for (cls in HxModuleDecl.getClasses(module.parsed.getDecl()))
				if (HxClassDecl.getIsExtern(cls) && HxClassDecl.getFunctions(cls).exists(HxFunctionDecl.getHasBody))
					return true;
			for (owner in index.getDeclaredByModulePath(ResolvedModule.getModulePath(module)))
				for (method in owner.getDeclarations())
					if (method.getIsInline() && method.getHasBody())
						return true;
			return false;
		});
	}
	// finish drains lazy dependencies to a fixed point, including retyping earlier callers.
	final typed = [
		for (module in inputs(resolved))
			TyperStage.typeResolvedModule(module, index, loader, true)
	];
	final finished = TyMethodInputPublication.finish({
		modules: typed,
		index: index,
		loader: loader,
		expandDiscovered: inputs
	});
	// Map factories and set calls must participate in required inlining and reachability.
	final collections = [
		for (module in finished)
			module.withTypedClasses(TypedMapProviderLowering.lowerClasses(module.getTypedClasses(), index))
	];
	final lowered = TypedAbstractOperatorLowering.lowerModules(collections, index);
	final sealed = hxhx.macro.MacroGenerationInline.lower(lowered, index);
	final application = input.applicationOnly == true ? sealed.filter(module -> module.getSourceOrigin().selectedClassPathIndex < input.projectPaths) : sealed;
	MacroTypeHandles.beginHookScope();
	final types = MacroTypeServices.forHooks(sealed, index, loader);
	types.setHookModules(application);
	types.setGenerationPhase(true);
	if (input.applicationOnly != true) {
		final mode = input.defines.get("dce") ?? "std";
		final program = new MacroExpandedProgram(sealed, false);
		final catalog = new TypedFeatureSourceCatalog({
			program: program,
			classPaths: paths,
			standardRoot: Path.normalize(sys.FileSystem.absolutePath(input.standardRoot))
		});
		final live = hxhx.macro.MacroGenerationRetention.select({
			program: program,
			index: index,
			sources: catalog,
			main: types.mainDeclaration(input.main),
			mode: mode,
			projectPaths: input.projectPaths
		});
		types.bindRetainedGeneration(live, mode, catalog, input.paths);
	} else
		types.bindGeneration(sealed);
	final services = MacroContextHostServices.forCall(sources.resolveModuleFile(paths, input.main), null, null, paths, null, null, types);
	final modules:Map<String, Array<Type>> = [];
	var entry:Null<TypedExpr> = null;
	ContextHost.withRequest(request -> MacroContextHostServices.handle(services, request), {
		getClassPath: () -> paths.copy(),
		resolvePath: file -> {
			for (path in paths) {
				final candidate = Path.join([path, file]);
				if (sources.isFile(candidate))
					return candidate;
			}
			throw "File not found " + file;
		},
		getModule: name -> {
			if (!modules.exists(name))
				throw "Unknown module " + name;
			return modules.get(name).copy();
		},
		typeToString: wire.toString,
		follow: wire.follow,
		followWithAbstracts: wire.followWithAbstracts,
		toComplexType: wire.toComplexType,
		getDefines: () -> MacroState.contextDefines(),
		getResources: () -> [for (r in MacroState.listResourcesPairsSorted()) r.name => r.data],
		getMainExpr: () -> entry
	}, () -> {
		final program = wire.hookTypes();
		for (type in program) {
			final name = switch type {
				case TInst(c, _): c.get().module;
				case TEnum(e, _): e.get().module;
				case TAbstract(a, _): a.get().module;
				case TType(t, _): t.get().module;
				case _: throw "Expected module declaration";
			};
			if (!modules.exists(name))
				modules.set(name, []);
			modules.get(name).push(type);
		}
		entry = MacroTypedExprWire.method(wire, types.mainHandle(input.main));
		lower(program);
	});
}
#end
