package hxhx;

import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.ProjectMacroPluginCache;
import hxhx.macro.ProjectMacroPluginCache.ProjectMacroPluginOutcome;
import hxhx.macro.ProjectMacroPluginCache.ProjectMacroPluginRequest;
import hxhxmacrohost.MacroDeclarationPlugin;

/** Loaded build declarations. Only native loads have a cache outcome and receipt. */
typedef Stage3BuildMacroPluginLoadResult = {
	final error:Null<String>;
	final loaded:Array<String>;
	final outcome:Null<ProjectMacroPluginOutcome>;
	final receiptPath:Null<String>;
}

/**
	Prepares declarations for `@:build`, `@:autoBuild` and `@:genericBuild` macros.
	The interpreter loads source directly. Native sessions use the plugin cache.

	Why
	- Real Haxe libraries and tests (such as `utest.utils.TestBuilder.build()` and
	  `unit.issues.misc.Issue12030Macro.build()`) run arbitrary project build macros that inspect
	  `Context.getLocalClass()`, mutate type metadata (`cls.meta.add` / `remove`), read
	  `Context.getBuildFields()`, and return either `null` (unchanged) or replacement `Array<Field>`.
	- Compiling those build-macro owner classes through Stage3 into a cached native OCaml plugin
	  (`ProjectMacroPluginCache`) and loading them into `InProcMacroSession`'s dedicated build
	  worker pool keeps build workers isolated from expression-macro worker reloads while reusing
	  one validated plugin cache contract across expression, init, and build macros.

	What
	- Checks `Stage3ProjectMacroPlugins.unavailableReason` so long-lived compilation-server
	  requests, external-host mode, and macro self-compilations fail closed until server-scoped
	  plugin invalidation is enabled.
	- Deduplicates and sorts the requested `pack.Type.method` build declarations so cache keys stay
	  deterministic regardless of discovery order.
	- Builds or reuses the plugin via `ProjectMacroPluginCache.ensure`, emits progress markers,
	  loads it additively via `session.loadBuildMacroPlugin`, and verifies that the loaded plugin
	  registered the exact expected declarations.
**/
class Stage3BuildMacroPlugins {
	/** Why project build-macro plugins cannot load for this request, or `null` when they can. */
	public static function unavailableReason(macroRuntimeMode:String, isServerRequest:Bool, isMacroCompilation:Bool):Null<String>
		return Stage3ProjectMacroPlugins.unavailableReason(macroRuntimeMode, isServerRequest, isMacroCompilation);

	/** Build a `ProjectMacroPluginRequest` for the given sorted `@:build` / `@:autoBuild` declarations. */
	public static function buildPluginRequest(buildDeclarations:Array<String>, inputs:Stage3ProjectMacroPluginInputs, ?output:CompilationRequestOutput,
			hookRunner:Bool = true):ProjectMacroPluginRequest {
		final sorted = normalizeDeclarations(buildDeclarations);
		return Stage3ProjectMacroPlugins.buildPluginRequest([], [], hookRunner, inputs, output, sorted, null);
	}

	/** Build a `ProjectMacroPluginRequest` for the given sorted `@:genericBuild` declarations. */
	public static function buildGenericBuildPluginRequest(genericBuildDeclarations:Array<String>, inputs:Stage3ProjectMacroPluginInputs,
			?output:CompilationRequestOutput, hookRunner:Bool = true):ProjectMacroPluginRequest {
		final sorted = normalizeDeclarations(genericBuildDeclarations);
		return Stage3ProjectMacroPlugins.buildPluginRequest([], [], hookRunner, inputs, output, null, sorted);
	}

	/**
		Ensure a validated native `@:genericBuild` macro plugin for `declarations` exists in cache
		and load it additively into `session`'s build worker pool.
	**/
	public static function ensureAndLoadGenericBuild(declarations:Array<String>, session:Null<MacroRuntimeSession>, macroRuntimeMode:String,
			isServerRequest:Bool, isMacroCompilation:Bool, inputs:Stage3ProjectMacroPluginInputs, ?output:CompilationRequestOutput, hookRunner:Bool = true,
			?requestBuilder:(Array<String>, Stage3ProjectMacroPluginInputs,
			Null<CompilationRequestOutput>) -> ProjectMacroPluginRequest):Stage3BuildMacroPluginLoadResult {
		final builder = requestBuilder != null ? requestBuilder : (sorted, reqInputs,
			reqOut) -> buildGenericBuildPluginRequest(sorted, reqInputs, reqOut, hookRunner);
		return ensureAndLoad(declarations, session, macroRuntimeMode, isServerRequest, isMacroCompilation, inputs, output, hookRunner, builder);
	}

	/**
		Load `declarations` additively into `session`. Only native loads use `requestBuilder`.

		Callers pass an optional `requestBuilder` only when overriding how the child compiler is
		launched (for example, interpreter-hosted test suites that invoke the Stage3 compiler
		through `haxe --run`). Production callers omit it to use `buildPluginRequest`.
	**/
	public static function ensureAndLoad(declarations:Array<String>, session:Null<MacroRuntimeSession>, macroRuntimeMode:String, isServerRequest:Bool,
			isMacroCompilation:Bool, inputs:Stage3ProjectMacroPluginInputs, ?output:CompilationRequestOutput, hookRunner:Bool = true,
			?requestBuilder:(Array<String>, Stage3ProjectMacroPluginInputs,
			Null<CompilationRequestOutput>) -> ProjectMacroPluginRequest):Stage3BuildMacroPluginLoadResult {
		final sorted = normalizeDeclarations(declarations);
		if (sorted.length == 0)
			return failed("project build macro plugin: no declarations to build");
		final unavailable = unavailableReason(macroRuntimeMode, isServerRequest, isMacroCompilation);
		if (unavailable != null)
			return failed("project build macro plugin cannot load: " + unavailable);
		if (macroRuntimeMode == hxhx.macro.MacroRuntimeMode.INTERP) {
			if (session == null || session.interp == null)
				return failed("missing interpreter session for build macros");
			try {
				session.interp.configure(() -> Stage3ClassBuildRunner.refreshPluginInputs(inputs), output);
				session.interp.ensure(sorted, "build");
				return {
					error: null,
					loaded: sorted,
					outcome: null,
					receiptPath: null
				};
			} catch (error:String) {
				return failed(error);
			} catch (error:haxe.Exception) {
				return failed(error.message);
			}
		}
		if (session == null || session.loadBuildMacroPlugin == null)
			return failed("macro runtime session does not support project build macro plugins");

		final expected = hookRunner ? sorted.concat([MacroDeclarationPlugin.HOOK_DISPATCH_KEY]) : sorted;
		try {
			final pluginRequest = requestBuilder != null ? requestBuilder(sorted, inputs, output) : buildPluginRequest(sorted, inputs, output, hookRunner);
			final result = ProjectMacroPluginCache.ensure(pluginRequest);
			switch (result.outcome) {
				case Reused:
					CompilationRequestOutput.writeStdoutLine(output, "project_macro_build_plugin=reused");
				case Built(reason):
					CompilationRequestOutput.writeStdoutLine(output, "project_macro_build_plugin=built");
					CompilationRequestOutput.writeStdoutLine(output, "project_macro_build_plugin_reason=" + StringTools.replace(reason, "\n", " "));
			}
			CompilationRequestOutput.writeStdoutLine(output, "project_macro_build_plugin_receipt=" + result.receiptPath);
			final loaded = session.loadBuildMacroPlugin(result.activation.artifactPath, result.activation.pluginId);
			if (loaded.join(",") != expected.join(","))
				return failed("the project build macro plugin registered `" + loaded.join(",") + "` instead of `" + expected.join(",") + "`");
			return {
				error: null,
				loaded: loaded,
				outcome: result.outcome,
				receiptPath: result.receiptPath
			};
		} catch (error:String) {
			return failed(error);
		} catch (error:haxe.Exception) {
			return failed(error.message);
		}
	}

	static function normalizeDeclarations(declarations:Null<Array<String>>):Array<String> {
		final sorted = new Array<String>();
		if (declarations == null)
			return sorted;
		for (raw in declarations) {
			if (raw == null)
				continue;
			final key = StringTools.trim(raw);
			if (key.length > 0 && sorted.indexOf(key) < 0)
				sorted.push(key);
		}
		sorted.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
		return sorted;
	}

	static function failed(message:String):Stage3BuildMacroPluginLoadResult {
		return {
			error: message,
			loaded: [],
			outcome: null,
			receiptPath: null
		};
	}
}
