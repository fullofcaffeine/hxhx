import haxe.macro.Context;
import hxhx.Stage3HookSupport;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;
import hxhxmacrohost.MacroTypedExprWire;
import hxhxmacrohost.MacroTypeWire;

/** Exercise the plugin callbacks and the typer-backed export separately under eval. */
class GeneratorInputOracleHxhx {
	/** The eval transport in GeneratorInputHost forwards each request to the current worker host. */
	public static var call:String->String;

	static function main():Void {
		final args = Sys.args();
		final file = args[0] + "/Main.hx";
		final std = sys.io.File.getContent(args[1]);
		final paths = [args[0], std + "/eval/_std", std];
		MacroState.reset();
		MacroState.seedCompilerConfiguration(["--interp", "--no-output", "-dce", "no"], [std], "eval");
		final snapshot = new GeneratorInputSnapshot();
		final parsed = ParserStage.parse(sys.io.File.getContent(file), file);
		final module = new ResolvedModule("Main", file, parsed);
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader(paths, new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready([module]);
		runHooks(snapshot, paths, index, loader, () -> {
			return [TyperStage.typeResolvedModule(module, index, loader, true)];
		});

		// A hook can lack a typing context. Probe the same exports with a bound typer
		// so a missing callback argument cannot obscure a separate field-level failure.
		final directives = HxModuleDecl.getDirectives(parsed.getDecl());
		final resolved = TyperStage.resolveModuleDirectives(directives, "", "Main", index, loader);
		final context = new TyperContext(index, file, "Main", "", directives, "Main", loader, resolved);
		final services = MacroContextHostServices.forCall(file, null, {context: context, loader: loader});
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), MacroTypedExprWire.method);
		snapshot.inspect(wire.getType);
		snapshot.save(args[2]);
	}

	/** Substitute the worker transport only. Stage3 chooses the order and Context supplies each callback's arguments. */
	static function runHooks(snapshot:GeneratorInputSnapshot, paths:Array<String>, index:TyperIndex, loader:ModuleLoader,
			typeModules:Void->Array<TypedModule>):Void {
		final dispatch = MacroDeclarationPlugin.HOOK_DISPATCH_KEY;
		final impl = new InProcMacroSession((_, _) -> {
			return {
				declarations: ["Oracle.install", dispatch],
				runDeclaration: (key, payload, host) -> {
					call = host;
					if (key == dispatch)
						return MacroDeclarationPlugin.dispatchHook(payload, Context.__runHook);
					snapshot.install(() -> {}, () -> {});
					return MacroSyntaxWire.encodeInitResult("ok");
				},
				close: () -> {}
			};
		}, paths);
		impl.loadInitNativeModule("eval", "oracle");
		impl.runInitDeclaration("Oracle.install", []);
		final typedModules = typeModules();
		final session:hxhx.macro.MacroRuntimeSession = {
			run: impl.run,
			runHook: impl.runHook,
			runTypeNotFoundHook: impl.runTypeNotFoundHook,
			expandExpr: impl.expandExpr,
			expandSelected: impl.expandSelected,
			loadProjectMacroPlugin: impl.loadNativeModule,
			loadInitMacroPlugin: impl.loadInitNativeModule,
			runInitDeclaration: impl.runInitDeclaration,
			bindHookProgram: impl.bindHookProgram,
			close: impl.close
		};
		final before = Stage3HookSupport.runBeforeGeneration(session, typedModules, index, loader);
		final error = before.error != null ? before.error : Stage3HookSupport.runAfterGeneration(session);
		impl.close();
		if (error != null)
			throw error;
	}
}
