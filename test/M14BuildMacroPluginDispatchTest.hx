import backend.ocaml.Stage3OcamlMacroPluginEntry;
import haxe.io.Bytes;
import haxe.io.Path;
import haxe.macro.Expr;
import hxhx.CompilationRequestOutput;
import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3BuildMacroPlugins;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.MacroBuildFieldsExport;
import hxhx.macro.MacroCallTyper;
import hxhx.macro.MacroDefinitionImport;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeMetadataOverlay;
import hxhx.macro.ProjectMacroPluginCache.ProjectMacroPluginOutcome;
import hxhx.macro.ProjectMacroPluginCache.ProjectMacroPluginRequest;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginSessionClient;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;
import hxhxmacrohost.MacroTypeWire;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

/**
	End-to-end build-macro plugin compilation, caching, and dispatch test for Gate 1 Lite
	Horizon #5 PR 1.

	Covers:
	1. `Stage3BuildMacroPlugins.ensureAndLoad` + `ProjectMacroPluginCache.ensure` (cold build,
	   receipt creation, warm cache hit reuse, and fail-closed rejection in compilation-server mode)
	   plus `Stage3OcamlMacroPluginEntry` validation & OCaml registration rendering for BOTH:
	   a) `macro public static function build():Array<Field>` (`MacroBuild.build`), and
	   b) non-`macro` `public static function build()` with inferred return type (`PlainBuild.build`,
		  mirroring upstream `Issue12030Macro.build()`).
	2. `InProcMacroSession.loadBuildNativeModule` + `InProcMacroSession.runBuildDeclaration` with
	   live `MacroContextHostServices` RPCs and shared `MacroTypeMetadataOverlay`:
	   - `MacroBuild.build` (Call 1): `getLocalClass` -> `cls.meta.extract(":timeout")`/`:depends` ->
		 `cls.meta.add(":processed")` / `remove(":removeMe")` -> `getBuildFields` -> appends
		 `override public function generated():String` -> imported via
		 `MacroDefinitionImport.importBuildFields`.
	   - `MacroBuild.build` (Call 2): reads `cls.meta.has(":processed") == true` from the shared
		 host overlay and returns `null` ("keep fields unchanged").
	   - `PlainBuild.build`: transforms a function containing `static var last = 0;` (`0` -> `42`)
		 and round-trips `isStatic == true` without double-`EBlock` wrapping.
	3. Additive worker pool lifecycle:
	   - Loading a second build plugin preserves earlier build workers.
	   - Loading and reloading expression-macro workers (`loadNativeModule` / `closePluginClient()`)
		 never closes live build workers.
	   - `session.close()` tears down all expression and build workers cleanly.

	Speed & Native `.cmxs` Mode:
	- By default (auto-discovered under `test/m14-typed-inference-suite/`), this test stays fast
	  (<5s) by driving `ProjectMacroPluginCache.ensure` with lightweight shell stubs that verify the
	  exact Stage3 CLI flags (`-D ocaml_plugin_build_macros=...`) while executing the real
	  `MacroDeclarationPlugin.invokeBuild` + `MacroTypeWire` + `MacroContextHostServices` protocol.
	- Setting `HXHX_BUILD_MACRO_DISPATCH_REAL_CMXS=1` switches the exact same assertions onto the
	  real `M14ProjectMacroPluginTestCompiler` + `dune` + `ocamlopt` `Dynlink.loadfile` native
	  `.cmxs` plugin execution path.
**/
class M14BuildMacroPluginDispatchTest {
	static function require(condition:Bool, label:String):Void {
		if (!condition)
			throw "M14BuildMacroPluginDispatchTest failed: " + label;
	}

	static function requireEqual<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw "M14BuildMacroPluginDispatchTest failed ("
				+ label
				+ "): expected `"
				+ Std.string(expected)
				+ "`, got `"
				+ Std.string(actual)
				+ "`";
	}

	static function main():Void {
		final repo = Path.normalize(Sys.getCwd());
		final realCmxs = Sys.getEnv("HXHX_BUILD_MACRO_DISPATCH_REAL_CMXS") == "1";
		final root = Path.normalize(".tmp/m14-build-macro-dispatch-" + Std.string(Std.int(haxe.Timer.stamp() * 1000.0)));
		final srcDir = Path.join([root, "src"]);
		final cacheRoot = Path.join([root, "cache"]);
		final runnerDir = Path.join([root, "runner"]);
		FileSystem.createDirectory(srcDir);
		FileSystem.createDirectory(runnerDir);

		try {
			runSuite(repo, srcDir, cacheRoot, runnerDir, realCmxs);
		} catch (error:haxe.Exception) {
			deleteDirRec(root);
			throw error;
		} catch (error:String) {
			deleteDirRec(root);
			throw error;
		}
		deleteDirRec(root);
		Sys.println("M14_BUILD_MACRO_PLUGIN_DISPATCH:PASS");
	}

	static function runSuite(repo:String, srcDir:String, cacheRoot:String, runnerDir:String, realCmxs:Bool):Void {
		MacroState.reset();
		final absSrc = FileSystem.absolutePath(srcDir);
		final absCache = FileSystem.absolutePath(cacheRoot);

		// Author both build-macro styles in one project classpath:
		// 1) `MacroBuild.build` with `macro` modifier + explicit `:Array<Field>` return type.
		// 2) `PlainBuild.build` WITHOUT `macro` modifier and with inferred return type (Issue12030 style).
		final macroBuildPath = Path.join([srcDir, "MacroBuild.hx"]);
		final macroBuildSource = [
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"class MacroBuild {",
			"	macro public static function build():Array<Field> {",
			"		if (Context.getCallArguments() != null)",
			"			throw \"expected Context.getCallArguments() == null in @:build\";",
			"		final clsRef = Context.getLocalClass();",
			"		if (clsRef == null)",
			"			throw \"missing local class\";",
			"		final cls = clsRef.get();",
			"		if (cls.meta.has(\":processed\"))",
			"			return null;",
			"		final timeouts = cls.meta.extract(\":timeout\");",
			"		if (timeouts.length != 1 || timeouts[0].params.length != 1)",
			"			throw \"expected :timeout(500) param\";",
			"		final timeoutText = switch timeouts[0].params[0].expr {",
			"			case EConst(c):",
			"				switch c {",
			"					case CInt(v, _): v;",
			"					case _: \"bad\";",
			"				};",
			"			case _: \"bad\";",
			"		};",
			"		final depends = cls.meta.extract(\":depends\");",
			"		if (depends.length != 1 || depends[0].params.length != 2)",
			"			throw \"expected :depends(Alpha, Beta)\";",
			"		final emptyAddParams:Array<Expr> = [];",
			"		cls.meta.add(\":processed\", emptyAddParams, cls.pos);",
			"		if (!cls.meta.has(\":processed\"))",
			"			throw \"local meta.add did not update immediately\";",
			"		cls.meta.remove(\":removeMe\");",
			"		if (cls.meta.has(\":removeMe\"))",
			"			throw \"local meta.remove did not update immediately\";",
			"		final fields = Context.getBuildFields();",
			"		if (fields == null)",
			"			throw \"missing build fields\";",
			"		final pos = Context.currentPos();",
			"		final retVal:Expr = {expr: EConst(CString(\"ok:\" + timeoutText, DoubleQuotes)), pos: pos};",
			"		final retStmt:Expr = {expr: EReturn(retVal), pos: pos};",
			"		final bodyStmts:Array<Expr> = [retStmt];",
			"		final emptyArgs:Array<FunctionArg> = [];",
			"		final emptyParams:Array<TypeParamDecl> = [];",
			"		final emptyPack:Array<String> = [];",
			"		final emptyTypeParams:Array<TypeParam> = [];",
			"		final emptyMeta:Metadata = [];",
			"		final accessList:Array<Access> = [AOverride, APublic];",
			"		final bodyExpr:Expr = {expr: EBlock(bodyStmts), pos: pos};",
			"		final retType:ComplexType = TPath({pack: emptyPack, name: \"String\", params: emptyTypeParams});",
			"		final newField:Field = {",
			"			name: \"generated\",",
			"			doc: null,",
			"			access: accessList,",
			"			kind: FFun({",
			"				args: emptyArgs,",
			"				ret: retType,",
			"				expr: bodyExpr,",
			"				params: emptyParams",
			"			}),",
			"			pos: pos,",
			"			meta: emptyMeta",
			"		};",
			"		fields.push(newField);",
			"		return fields;",
			"	}",
			"}"
		].join("\n");
		File.saveContent(macroBuildPath, macroBuildSource);

		final plainBuildPath = Path.join([srcDir, "PlainBuild.hx"]);
		final plainBuildSource = [
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"class PlainBuild {",
			"	public static function build() {",
			"		final fields = Context.getBuildFields();",
			"		if (fields == null)",
			"			throw \"missing build fields\";",
			"		for (field in fields) {",
			"			switch field.kind {",
			"				case FFun(fn):",
			"					if (fn.expr != null)",
			"						fn.expr = rewriteZero(fn.expr);",
			"				case _:",
			"			}",
			"		}",
			"		return fields;",
			"	}",
			"	static function rewriteZero(e:Expr):Expr {",
			"		return switch e.expr {",
			"			case EConst(c):",
			"				switch c {",
			"					case CInt(v, suffix):",
			"						v == \"0\" && suffix == null ? {expr: EConst(CInt(\"42\", null)), pos: e.pos} : e;",
			"					case _:",
			"						e;",
			"				};",
			"			case EBlock(exprs):",
			"				final next:Array<Expr> = [];",
			"				for (item in exprs)",
			"					next.push(rewriteZero(item));",
			"				{expr: EBlock(next), pos: e.pos};",
			"			case EVars(vars):",
			"				final next:Array<Var> = [];",
			"				for (v in vars) {",
			"					final updated:Var = {",
			"						name: v.name,",
			"						namePos: v.namePos,",
			"						type: v.type,",
			"						expr: v.expr == null ? null : rewriteZero(v.expr),",
			"						isFinal: v.isFinal,",
			"						isStatic: v.isStatic,",
			"						meta: v.meta",
			"					};",
			"					next.push(updated);",
			"				}",
			"				{expr: EVars(next), pos: e.pos};",
			"			case _:",
			"				e;",
			"		};",
			"	}",
			"}"
		].join("\n");
		File.saveContent(plainBuildPath, plainBuildSource);

		// 3) `ParamBuild.build` with nullable constant parameters (`Null<String>`, `Null<Int>`, `Null<Float>`, `Null<Bool>`)
		//    and checking `Context.getCallArguments()` visibility (null vs explicit typer.callArguments).
		final paramBuildPath = Path.join([srcDir, "ParamBuild.hx"]);
		final paramBuildSource = [
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"class ParamBuild {",
			"	public static function build(label:Null<String>, count:Null<Int>, ratio:Null<Float>, enabled:Null<Bool>):Array<Field> {",
			"		final callArgs = Context.getCallArguments();",
			"		final callArgTag = callArgs == null ? \"null\" : \"len=\" + Std.string(callArgs.length);",
			"		final labelText = label == null ? \"null\" : label;",
			"		final countText = if (count == null) \"null\" else {",
			"			final v:Int = count;",
			"			Std.string(v);",
			"		};",
			"		final ratioText = if (ratio == null) \"null\" else {",
			"			final v:Float = ratio;",
			"			Std.string(v);",
			"		};",
			"		final enabledText = if (enabled == null) \"null\" else {",
			"			final v:Bool = enabled;",
			"			v ? \"true\" : \"false\";",
			"		};",
			"		final summary = labelText + \"|\" + countText + \"|\" + ratioText + \"|\" + enabledText + \"|\" + callArgTag;",
			"		final fields = Context.getBuildFields();",
			"		if (fields == null)",
			"			throw \"missing build fields\";",
			"		final pos = Context.currentPos();",
			"		final emptyMeta:Metadata = [];",
			"		final accessList:Array<Access> = [APublic, AStatic];",
			"		final initExpr:Expr = {expr: EConst(CString(summary, DoubleQuotes)), pos: pos};",
			"		final newField:Field = {",
			"			name: \"PARAM_SUMMARY\",",
			"			doc: null,",
			"			access: accessList,",
			"			kind: FVar(null, initExpr),",
			"			pos: pos,",
			"			meta: emptyMeta",
			"		};",
			"		fields.push(newField);",
			"		return fields;",
			"	}",
			"}"
		].join("\n");
		File.saveContent(paramBuildPath, paramBuildSource);

		// Directly validate all three parsed declarations through Stage3OcamlMacroPluginEntry (fast in-process).
		final parsedMacroBuild = ParserStage.parse(macroBuildSource, macroBuildPath);
		final parsedPlainBuild = ParserStage.parse(plainBuildSource, plainBuildPath);
		final parsedParamBuild = ParserStage.parse(paramBuildSource, paramBuildPath);
		final macroBuildFn = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(parsedMacroBuild.getDecl()))[0];
		final plainBuildFn = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(parsedPlainBuild.getDecl()))[0];
		final paramBuildFn = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(parsedParamBuild.getDecl()))[0];
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("MacroBuild.build", macroBuildFn) == null,
			"Stage3OcamlMacroPluginEntry accepts MacroBuild.build");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("PlainBuild.build", plainBuildFn) == null,
			"Stage3OcamlMacroPluginEntry accepts non-macro PlainBuild.build");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("ParamBuild.build", paramBuildFn) == null,
			"Stage3OcamlMacroPluginEntry accepts nullable-constant ParamBuild.build");
		final typedModules = [
			new TypedModule(parsedMacroBuild, new TyModuleEnv("", [], new TyClassEnv("MacroBuild", []))),
			new TypedModule(parsedPlainBuild, new TyModuleEnv("", [], new TyClassEnv("PlainBuild", []))),
			new TypedModule(parsedParamBuild, new TyModuleEnv("", [], new TyClassEnv("ParamBuild", [])))
		];
		final renderedEntry = Stage3OcamlMacroPluginEntry.render("test.dispatch.plugin", [], typedModules,
			typePath -> StringTools.replace(typePath, ".", "_"), name -> name, s -> s, [], false, ["MacroBuild.build", "PlainBuild.build", "ParamBuild.build"])
			.join("\n");
		require(renderedEntry.indexOf("\"MacroBuild.build\"") >= 0
			&& renderedEntry.indexOf("\"PlainBuild.build\"") >= 0
			&& renderedEntry.indexOf("\"ParamBuild.build\"") >= 0,
			"rendered plugin entry registers MacroBuild.build, PlainBuild.build, and ParamBuild.build");
		require(renderedEntry.indexOf("invokeBuild") >= 0, "rendered plugin entry uses invokeBuild");
		require(renderedEntry.indexOf("nullableStringArgument") >= 0
			&& renderedEntry.indexOf("nullableIntArgument") >= 0
			&& renderedEntry.indexOf("nullableFloatArgument") >= 0
			&& renderedEntry.indexOf("nullableBoolArgument") >= 0,
			"rendered plugin entry emits all 4 nullable constant argument decoders");

		final ocamlVer = runSimple("ocamlopt", ["-version"]);
		final inputs:Stage3ProjectMacroPluginInputs = {
			macroClassPaths: [absSrc],
			classPaths: [absSrc],
			defines: [],
			cwd: repo,
			cacheRoot: absCache,
			standardRoot: ""
		};

		// Verify compilation-server requests fail closed before touching the plugin cache.
		final serverReason = Stage3BuildMacroPlugins.unavailableReason(MacroRuntimeMode.INPROC, true, false);
		require(serverReason != null && serverReason.indexOf("compilation server") >= 0, "server mode rejected by unavailableReason");

		final compilerArgsLog = FileSystem.absolutePath(Path.join([runnerDir, "compiler_args.txt"]));
		final stubCompiler = FileSystem.absolutePath(Path.join([runnerDir, "stub_compiler.sh"]));
		final stubDune = FileSystem.absolutePath(Path.join([runnerDir, "stub_dune.sh"]));
		if (!realCmxs)
			writeFastCacheStubs(stubCompiler, stubDune, compilerArgsLog, [
				FileSystem.absolutePath(macroBuildPath),
				FileSystem.absolutePath(plainBuildPath),
				FileSystem.absolutePath(paramBuildPath)
			]);

		final requestBuilder = (declarations:Array<String>, cfg:Stage3ProjectMacroPluginInputs, _output:Null<CompilationRequestOutput>) -> {
			final req:ProjectMacroPluginRequest = {
				declarations: [],
				initDeclarations: [],
				buildDeclarations: declarations,
				hookRunner: false,
				macroClassPaths: cfg.macroClassPaths,
				classPaths: cfg.classPaths,
				defines: cfg.defines,
				cwd: cfg.cwd,
				supportClassPath: Path.join([repo, "packages/hxhx-core/src"]),
				contextClassPath: Path.join([repo, "packages/hxhx-core/macro_plugin_std"]),
				runtimeSourceDirectories: [
					Path.join([repo, "packages/reflaxe.ocaml/std/runtime"]),
					Path.join([repo, "packages/hxhx-core/shims"])
				],
				cacheRoot: cfg.cacheRoot,
				compilerIdentity: realCmxs ? "m14-build-macro-plugin-dispatch-real" : "m14-build-macro-plugin-dispatch-fast",
				ocamlVersion: ocamlVer,
				compiler: realCmxs ? {
					program: "haxe",
					leadingArgs: [
						"-cp",
						"test",
						"-cp",
						"packages/hxhx-core/src",
						"-cp",
						"packages/hxhx/src",
						"-cp",
						"packages/reflaxe.ocaml/src",
						"-D",
						"reflaxe",
						"--run",
						"M14ProjectMacroPluginTestCompiler"
					]
				} : {
					program: "/bin/sh",
					leadingArgs: [stubCompiler]
				},
				dune: realCmxs ? "dune" : stubDune,
				ocamlopt: "ocamlopt",
				artifactKind: "native",
				lockTimeoutSeconds: 300,
				buildTimeoutSeconds: realCmxs ? 1200 : 600,
				progress: _ -> {}
			};
			return req;
		};

		// Track worker lifecycle across additive build plugins + expr reloads!
		final startedWorkers = new Array<String>();
		final closedWorkers = new Array<String>();
		var runnerExe:Null<String> = null;

		final starter = (artifactPath:String, pluginId:String) -> {
			startedWorkers.push(pluginId);
			if (StringTools.startsWith(pluginId, "fake.expr.")) {
				final fakeExpr:ProjectMacroPluginSessionClient = {
					declarations: [pluginId + ".call"],
					runDeclaration: (_, _, _) -> throw "fake expr worker not invoked",
					close: () -> closedWorkers.push(pluginId)
				};
				return fakeExpr;
			}
			if (pluginId == "extra.build.plugin") {
				final extraBuild:ProjectMacroPluginSessionClient = {
					declarations: ["ExtraBuild.noop"],
					runDeclaration: (decl, payload, _) -> {
						requireEqual(decl, "ExtraBuild.noop", "extra build declaration key");
						return MacroDeclarationPlugin.invokeBuild(payload, 0, _ -> null);
					},
					close: () -> closedWorkers.push(pluginId)
				};
				return extraBuild;
			}
			if (realCmxs) {
				if (runnerExe == null)
					runnerExe = buildNativePluginRunner(artifactPath, runnerDir);
				return startNativePluginClient(runnerExe, artifactPath, pluginId, () -> closedWorkers.push(pluginId));
			}
			return startInProcBuildPluginClient(() -> closedWorkers.push(pluginId));
		};

		final session = new InProcMacroSession(starter);
		final runtimeSession:MacroRuntimeSession = {
			run: session.run,
			runHook: session.runHook,
			runTypeNotFoundHook: session.runTypeNotFoundHook,
			expandExpr: session.expandExpr,
			expandSelected: session.expandSelected,
			loadProjectMacroPlugin: session.loadNativeModule,
			loadInitMacroPlugin: session.loadInitNativeModule,
			runInitDeclaration: session.runInitDeclaration,
			loadBuildMacroPlugin: session.loadBuildNativeModule,
			runBuildDeclaration: session.runBuildDeclaration,
			close: session.close
		};
		try {
			// Verify server rejection through ensureAndLoad too.
			final rejectedServer = Stage3BuildMacroPlugins.ensureAndLoad(["MacroBuild.build"], runtimeSession, MacroRuntimeMode.INPROC, true, false, inputs,
				null, false, requestBuilder);
			require(rejectedServer.error != null
				&& rejectedServer.error.indexOf("compilation server") >= 0, "ensureAndLoad rejects server requests");

			// 1. Cold build + load plugin containing MacroBuild.build, PlainBuild.build, and ParamBuild.build.
			final loaded = Stage3BuildMacroPlugins.ensureAndLoad(["ParamBuild.build", "PlainBuild.build", "MacroBuild.build"], runtimeSession,
				MacroRuntimeMode.INPROC, false, false, inputs, null, false, requestBuilder);
			require(loaded.error == null, "build plugin compilation/load failed: " + loaded.error);
			require(loaded.receiptPath != null && FileSystem.exists(loaded.receiptPath), "build plugin receipt exists");
			require(loaded.outcome != null && loaded.outcome.match(Built(_)), "cold ensureAndLoad built plugin");
			require(session.hasBuildDeclaration("MacroBuild.build"), "MacroBuild.build registered in build worker pool");
			require(session.hasBuildDeclaration("PlainBuild.build"), "PlainBuild.build registered in build worker pool");
			require(session.hasBuildDeclaration("ParamBuild.build"), "ParamBuild.build registered in build worker pool");
			final buildPluginId = startedWorkers[0];

			if (!realCmxs) {
				final capturedArgs = File.getContent(compilerArgsLog);
				require(capturedArgs.indexOf("ocaml_plugin_build_macros=MacroBuild.build,ParamBuild.build,PlainBuild.build") >= 0,
					"cache passed sorted -D ocaml_plugin_build_macros define: " + capturedArgs);
				require(capturedArgs.indexOf("ocaml_dune_layout=plugin") >= 0, "cache passed -D ocaml_dune_layout=plugin");
			}

			// 2. Warm cache hit check (reuses cached plugin & already-loaded build worker idempotently).
			final warm = Stage3BuildMacroPlugins.ensureAndLoad(["MacroBuild.build", "PlainBuild.build", "ParamBuild.build"], runtimeSession,
				MacroRuntimeMode.INPROC, false, false, inputs, null, false, requestBuilder);
			require(warm.error == null && warm.outcome != null && warm.outcome.match(Reused), "second ensureAndLoad hits plugin cache");
			requireEqual(startedWorkers.length, 1, "already-loaded build pluginId does not respawn duplicate worker");

			// 3. Load a second additive build plugin: earlier build worker MUST stay alive!
			session.loadBuildNativeModule("/fake/extra_build.cmxs", "extra.build.plugin");
			require(session.hasBuildDeclaration("ExtraBuild.noop") && session.hasBuildDeclaration("MacroBuild.build"),
				"additive build plugin preserves earlier build declarations");
			requireEqual(closedWorkers.length, 0, "additive build plugin load does not close earlier build worker");

			// 4. Dispatch MacroBuild.build (Call 1: mutates host metadata + adds `override public function generated()`).
			final baseSource = [
				"package demo;",
				"class BaseTarget {",
				"	public function generated():String return \"base\";",
				"}"
			].join("\n");
			final targetSource = [
				"package demo;",
				"@:depends(Alpha, Beta)",
				"@:timeout(500)",
				"@:removeMe",
				"class Target extends BaseTarget {",
				"	public var seed:Int = 1;",
				"	public function count():Int {",
				"		static var last = 0;",
				"		last += 1;",
				"		return last;",
				"	}",
				"}"
			].join("\n");
			final secondTargetSource = [
				"package demo;",
				"@:depends(Gamma, Delta)",
				"@:timeout(777)",
				"@:removeMe",
				"class SecondTarget extends BaseTarget {",
				"	public var flag:Bool = true;",
				"}"
			].join("\n");
			final baseParsed = ParserStage.parse(baseSource, "demo/BaseTarget.hx");
			final targetParsed = ParserStage.parse(targetSource, "demo/Target.hx");
			final secondTargetParsed = ParserStage.parse(secondTargetSource, "demo/SecondTarget.hx");
			final baseModule = new ResolvedModule("demo.BaseTarget", "demo/BaseTarget.hx", baseParsed);
			final targetModule = new ResolvedModule("demo.Target", "demo/Target.hx", targetParsed);
			final secondTargetModule = new ResolvedModule("demo.SecondTarget", "demo/SecondTarget.hx", secondTargetParsed);
			final index = TyperIndex.buildHeaders([baseModule, targetModule, secondTargetModule]);
			index.publishResolvedModule(baseModule);
			index.publishResolvedModule(targetModule);
			index.publishResolvedModule(secondTargetModule);
			final targetDecl = HxModuleDecl.getMainClass(targetParsed.getDecl());
			final secondTargetDecl = HxModuleDecl.getMainClass(secondTargetParsed.getDecl());
			final context = new TyperContext(index, "demo/Target.hx", "demo.Target", "demo", [], "demo.Target");
			final overlay = new MacroTypeMetadataOverlay();
			final callTyper:MacroCallTyper = {
				context: context,
				loader: null,
				buildTargetClass: targetDecl,
				metadataOverlay: overlay
			};

			final firstResult = session.runBuildDeclaration("MacroBuild.build", [], {
				filePath: "demo/Target.hx",
				anchor: HxPos.unknown(),
				typer: callTyper
			});
			require(firstResult != null, "MacroBuild.build call 1 returned non-null fields");
			requireEqual(firstResult.length, 3, "MacroBuild.build call 1 appended generated field");
			final imported1 = MacroDefinitionImport.importBuildFields(firstResult, "Target", "demo/Target.hx");
			var foundGenerated:Null<HxFunctionDecl> = null;
			for (fn in imported1.functions)
				if (HxFunctionDecl.getName(fn) == "generated")
					foundGenerated = fn;
			require(foundGenerated != null, "imported generated() method present");
			require(HxFunctionDecl.getMetadata(foundGenerated).indexOf("override") >= 0, "imported generated() preserves override metadata");
			require(overlay.hasMutations("demo.Target"), "host MacroTypeMetadataOverlay recorded cls.meta mutations");
			final effectiveMeta = overlay.applyToRawMetadata("demo.Target", HxClassDecl.getMetadata(targetDecl), "demo.Target");
			require(effectiveMeta.indexOf("@:processed") >= 0, "effective raw metadata includes @:processed");
			require(effectiveMeta.indexOf("@:removeMe") < 0, "effective raw metadata removed @:removeMe");

			// 5. Reload expression-macro workers (`loadNativeModule` calls `closePluginClient()`):
			// live build workers MUST stay alive and continue answering calls!
			session.loadNativeModule("/fake/expr1.cmxs", "fake.expr.r1");
			session.loadNativeModule("/fake/expr2.cmxs", "fake.expr.r2");
			requireEqual(closedWorkers.join(","), "fake.expr.r1", "reloading expr worker closes only prior expr worker");

			// 6. Dispatch MacroBuild.build (Call 2 on same class + overlay): sees `:processed`, returns `null`!
			final secondResult = session.runBuildDeclaration("MacroBuild.build", [], {
				filePath: "demo/Target.hx",
				anchor: HxPos.unknown(),
				typer: callTyper
			});
			require(secondResult == null, "MacroBuild.build call 2 returns null when :processed is already set on host");

			// 7. Dispatch PlainBuild.build (non-macro, inferred return type, transforming `static var last = 0;`).
			final plainResult = session.runBuildDeclaration("PlainBuild.build", [], {
				filePath: "demo/Target.hx",
				anchor: HxPos.unknown(),
				typer: callTyper
			});
			require(plainResult != null && plainResult.length == 2, "PlainBuild.build returned 2 fields");
			final importedPlain = MacroDefinitionImport.importBuildFields(plainResult, "Target", "demo/Target.hx");
			final rebuiltTarget = new HxClassDecl("Target", false, importedPlain.functions, importedPlain.fields, "BaseTarget",
				HxClassDecl.getMetadata(targetDecl));
			final reExportedPlain = MacroBuildFieldsExport.exportClass(rebuiltTarget, "demo/Target.hx");
			var foundCount:Null<Field> = null;
			for (field in reExportedPlain)
				if (field.name == "count")
					foundCount = field;
			require(foundCount != null, "re-exported count() method present");
			switch foundCount.kind {
				case FFun(fn) if (fn.expr != null):
					switch fn.expr.expr {
						case EBlock(stmts):
							require(stmts.length == 3, "count() still has 3 statements (no double EBlock)");
							switch stmts[0].expr {
								case EVars([v]):
									require(v.name == "last" && v.isStatic == true, "PlainBuild round-trip preserved local static var");
									switch v.expr.expr {
										case EConst(CInt("42", null)):
										case other:
											require(false, "PlainBuild did not rewrite 0 -> 42, got " + Std.string(other));
									}
								case _:
									require(false, "stmt 0 of count() must be EVars");
							}
						case _:
							require(false, "count() body must be EBlock");
					}
				case _:
					require(false, "count must be FFun");
			}

			// 7b. Type BOTH rebuilt HxClassDecls (`PlainBuild`'s `static var last = 42` AND `MacroBuild`'s `override generated()`)
			//     through strict `TyperStage.typeResolvedModule` to prove imported statement bodies do not crash TypedControlLowering!
			final rebuiltMacroTarget = new HxClassDecl("Target", false, imported1.functions, imported1.fields, "BaseTarget", effectiveMeta);
			typeRebuiltClassStrict(baseModule, "demo", rebuiltTarget, "demo.Target", "demo/Target.hx");
			typeRebuiltClassStrict(baseModule, "demo", rebuiltMacroTarget, "demo.Target", "demo/Target.hx");

			// 7c. Reset host `MacroState` (`MacroTypeHandles` resets back to 0) and call the SAME surviving build worker
			//     on a DIFFERENT class (`demo.SecondTarget`) that now receives handle 0!
			MacroState.reset();
			final secondContext = new TyperContext(index, "demo/SecondTarget.hx", "demo.SecondTarget", "demo", [], "demo.SecondTarget");
			final secondOverlay = new MacroTypeMetadataOverlay();
			final secondResultOtherClass = session.runBuildDeclaration("MacroBuild.build", [], {
				filePath: "demo/SecondTarget.hx",
				anchor: HxPos.unknown(),
				typer: {
					context: secondContext,
					loader: null,
					buildTargetClass: secondTargetDecl,
					metadataOverlay: secondOverlay
				}
			});
			require(secondResultOtherClass != null && secondResultOtherClass.length == 2,
				"surviving worker after MacroTypeHandles.reset() sees SecondTarget instead of cached Target");
			var foundSecondGenerated:Null<Field> = null;
			for (field in secondResultOtherClass)
				if (field.name == "generated")
					foundSecondGenerated = field;
			require(foundSecondGenerated != null, "SecondTarget received generated() method");
			switch foundSecondGenerated.kind {
				case FFun(fn) if (fn.expr != null):
					switch fn.expr.expr {
						case EBlock([stmt]):
							switch stmt.expr {
								case EReturn(val) if (val != null):
									switch val.expr {
										case EConst(CString(text, _)):
											requireEqual(text, "ok:777", "recycled handle 0 decoded SecondTarget's :timeout(777), not Target's 500");
										case other:
											require(false, "expected CString in SecondTarget.generated(), got " + Std.string(other));
									}
								case _:
									require(false, "expected EReturn in SecondTarget.generated()");
							}
						case _:
							require(false, "expected EBlock in SecondTarget.generated()");
					}
				case _:
					require(false, "SecondTarget.generated must be FFun");
			}

			// 7d. Parameterized build macro with Null<String>, Null<Int>, Null<Float>, Null<Bool> (both non-null AND null)
			//     plus verifying `Context.getCallArguments()` is `null` by default and preserves `typer.callArguments` when present!
			final paramNonNull = session.runBuildDeclaration("ParamBuild.build", [
				HxExpr.EString("tag"),
				HxExpr.EUnop(HxUnaryOperator.Negate, HxUnaryFixity.Prefix, HxExpr.EInt(7)),
				HxExpr.EFloat(1.5),
				HxExpr.EBool(true)
			], {
				filePath: "demo/Target.hx",
				anchor: HxPos.unknown(),
				declaration: paramBuildFn,
				typer: callTyper
			});
			requireEqual(extractStringVarInit(paramNonNull, "PARAM_SUMMARY"), "tag|-7|1.5|true|null",
				"ParamBuild non-null constant args + null Context.getCallArguments()");

			final typerWithCallArgs:MacroCallTyper = {
				context: context,
				loader: null,
				buildTargetClass: targetDecl,
				metadataOverlay: overlay,
				callArguments: [HxExpr.EInt(99, new HxSourceRange("demo/Target.hx", 0, 2))]
			};
			final paramAllNull = session.runBuildDeclaration("ParamBuild.build", [HxExpr.ENull, HxExpr.ENull, HxExpr.ENull, HxExpr.ENull], {
				filePath: "demo/Target.hx",
				anchor: HxPos.unknown(),
				declaration: paramBuildFn,
				typer: typerWithCallArgs
			});
			requireEqual(extractStringVarInit(paramAllNull, "PARAM_SUMMARY"), "null|null|null|null|len=1",
				"ParamBuild all-null constant args + preserved typer.callArguments");

			// 7e. Invalid build-macro argument binding error must NOT double-prefix `callSite`.
			var argError:Null<String> = null;
			try {
				session.runBuildDeclaration("ParamBuild.build", [HxExpr.EInt(1)], {
					filePath: "demo/Target.hx",
					anchor: HxPos.unknown(),
					declaration: paramBuildFn,
					typer: callTyper
				});
			} catch (error:String) {
				argError = error;
			}
			final expectedPrefix = "demo/Target.hx: build macro ParamBuild.build: ";
			require(argError != null && StringTools.startsWith(argError, expectedPrefix),
				"expected argument binding error prefixed with callSite, got: " + argError);
			require(argError.indexOf(expectedPrefix, expectedPrefix.length) < 0, "argument binding error must not double-prefix callSite: " + argError);

			// 8. session.close() shuts down remaining expr worker and BOTH build workers cleanly.
			session.close();
			requireEqual(closedWorkers.length, 4, "session.close closed expr r2 + both build workers (4 total closed)");
			require(closedWorkers.indexOf("fake.expr.r2") >= 0
				&& closedWorkers.indexOf(buildPluginId) >= 0
				&& closedWorkers.indexOf("extra.build.plugin") >= 0,
				"closed workers include fake.expr.r2, primary build plugin, and extra.build.plugin");
		} catch (error:haxe.Exception) {
			session.close();
			throw error;
		} catch (error:String) {
			session.close();
			throw error;
		}
	}

	/** Type a rebuilt module containing a build-macro-imported `HxClassDecl` through strict `TyperStage`. */
	static function typeRebuiltClassStrict(baseModule:ResolvedModule, packagePath:String, rebuiltClass:HxClassDecl, modulePath:String, filePath:String):Void {
		final moduleDecl = new HxModuleDecl(packagePath, [], rebuiltClass, [rebuiltClass], false, false);
		final rebuiltModule = new ResolvedModule(modulePath, filePath, new ParsedModule("", moduleDecl, filePath));
		final arguments = Stage1Args.parse(["-main", modulePath], true);
		final standardRoot = Path.removeTrailingSlashes(Stage1Args.getStandardLibraryRoot(arguments));
		final classPaths = [standardRoot + "/eval/_std", standardRoot];
		final defines = new haxe.ds.StringMap<String>();
		for (flag in ["eval", "interp", "sys", "haxe4"])
			defines.set(flag, "1");
		final allModules = [baseModule, rebuiltModule];
		final rebuiltIndex = TyperIndex.buildHeaders(allModules);
		final rebuiltLoader = new ModuleLoader(classPaths, defines, rebuiltIndex);
		rebuiltLoader.markResolvedAlready(allModules);
		TyperStage.typeResolvedModule(baseModule, rebuiltIndex, rebuiltLoader, true);
		TyperStage.typeResolvedModule(rebuiltModule, rebuiltIndex, rebuiltLoader, true);
	}

	/** Extract the string literal initializer of a returned `FVar` field named `fieldName`. */
	static function extractStringVarInit(fields:Null<Array<Field>>, fieldName:String):String {
		require(fields != null, "expected non-null returned fields for " + fieldName);
		for (field in fields) {
			if (field.name != fieldName)
				continue;
			return switch field.kind {
				case FVar(_, init) if (init != null):
					switch init.expr {
						case EConst(CString(value, _)): value;
						case other: throw "expected CString initializer for " + fieldName + ", got " + Std.string(other);
					};
				case other:
					throw "expected FVar with initializer for " + fieldName + ", got " + Std.string(other);
			};
		}
		throw "missing returned field `" + fieldName + "`";
	}

	/**
		Fast-mode in-process client speaking the exact `MacroDeclarationPlugin.invokeBuild` +
		`MacroTypeWire` + `MacroContextWire` + `MacroSyntaxWire` protocol against `hostService`.
	**/
	static function startInProcBuildPluginClient(onClose:Void->Void):ProjectMacroPluginSessionClient {
		var closed = false;
		var currentHostService:String->String = _ -> throw "host service unset";
		final persistentTypes = new MacroTypeWire(request -> currentHostService(request));
		function rewriteZero(e:Expr):Expr {
			return switch e.expr {
				case EConst(CInt("0", null)):
					{expr: EConst(CInt("42", null)), pos: e.pos};
				case EBlock(exprs):
					{expr: EBlock([for (item in exprs) rewriteZero(item)]), pos: e.pos};
				case EVars(vars):
					{
						expr: EVars([
							for (v in vars)
								{
									name: v.name,
									namePos: v.namePos,
									type: v.type,
									expr: v.expr == null ? null : rewriteZero(v.expr),
									isFinal: v.isFinal,
									isStatic: v.isStatic,
									meta: v.meta
								}
						]),
						pos: e.pos
					};
				case _:
					e;
			};
		}
		return {
			declarations: ["MacroBuild.build", "ParamBuild.build", "PlainBuild.build"],
			runDeclaration: (declarationKey:String, payload:String, hostService:String->String) -> {
				currentHostService = hostService;
				persistentTypes.resetRefs();
				if (declarationKey == "MacroBuild.build") {
					return MacroDeclarationPlugin.invokeBuild(payload, 0, _ -> {
						final callArgs = MacroContextWire.readOptionalExprs(hostService(MacroContextWire.requestGetCallArguments()));
						if (callArgs != null)
							throw "expected Context.getCallArguments() == null in @:build";
						final localType = persistentTypes.getLocalType();
						final ref = switch localType {
							case TInst(c, _): c;
							case _: null;
						};
						if (ref == null)
							throw "missing local class";
						final cls = ref.get();
						if (cls.meta.has(":processed"))
							return null;
						final timeouts = cls.meta.extract(":timeout");
						if (timeouts.length != 1 || timeouts[0].params.length != 1)
							throw "expected :timeout(500) param";
						final timeoutText = switch timeouts[0].params[0].expr {
							case EConst(CInt(v, _)): v;
							case _: "bad";
						};
						final depends = cls.meta.extract(":depends");
						if (depends.length != 1 || depends[0].params.length != 2)
							throw "expected :depends(Alpha, Beta)";
						cls.meta.add(":processed", [], cls.pos);
						if (!cls.meta.has(":processed"))
							throw "local meta.add did not update immediately";
						cls.meta.remove(":removeMe");
						if (cls.meta.has(":removeMe"))
							throw "local meta.remove did not update immediately";
						final fields = MacroContextWire.readOptionalFields(hostService(MacroContextWire.requestGetBuildFields()));
						if (fields == null)
							throw "missing build fields";
						final pos = MacroContextWire.readPosition(hostService(MacroContextWire.requestCurrentPos()));
						fields.push({
							name: "generated",
							doc: null,
							access: [AOverride, APublic],
							kind: FFun({
								args: [],
								ret: TPath({pack: [], name: "String", params: []}),
								expr: {
									expr: EBlock([
										{expr: EReturn({expr: EConst(CString("ok:" + timeoutText, DoubleQuotes)), pos: pos}), pos: pos}
									]),
									pos: pos
								},
								params: []
							}),
							pos: pos,
							meta: []
						});
						return fields;
					});
				}
				if (declarationKey == "PlainBuild.build") {
					return MacroDeclarationPlugin.invokeBuild(payload, 0, _ -> {
						final fields = MacroContextWire.readOptionalFields(hostService(MacroContextWire.requestGetBuildFields()));
						if (fields == null)
							throw "missing build fields";
						for (field in fields) {
							switch field.kind {
								case FFun(fn) if (fn.expr != null):
									fn.expr = rewriteZero(fn.expr);
								case _:
							}
						}
						return fields;
					});
				}
				if (declarationKey == "ParamBuild.build") {
					return MacroDeclarationPlugin.invokeBuild(payload, 4, args -> {
						final label = MacroDeclarationPlugin.nullableStringArgument(args[0]);
						final count = MacroDeclarationPlugin.nullableIntArgument(args[1]);
						final ratio = MacroDeclarationPlugin.nullableFloatArgument(args[2]);
						final enabled = MacroDeclarationPlugin.nullableBoolArgument(args[3]);
						final callArgs = MacroContextWire.readOptionalExprs(hostService(MacroContextWire.requestGetCallArguments()));
						final callArgTag = callArgs == null ? "null" : "len=" + Std.string(callArgs.length);
						final summary = (label == null ? "null" : label)
							+ "|"
							+ (count == null ? "null" : Std.string(count))
							+ "|"
							+ (ratio == null ? "null" : Std.string(ratio))
							+ "|"
							+ (enabled == null ? "null" : (enabled ? "true" : "false"))
							+ "|"
							+ callArgTag;
						final fields = MacroContextWire.readOptionalFields(hostService(MacroContextWire.requestGetBuildFields()));
						if (fields == null)
							throw "missing build fields";
						final pos = MacroContextWire.readPosition(hostService(MacroContextWire.requestCurrentPos()));
						fields.push({
							name: "PARAM_SUMMARY",
							doc: null,
							access: [APublic, AStatic],
							kind: FVar(null, {expr: EConst(CString(summary, DoubleQuotes)), pos: pos}),
							pos: pos,
							meta: []
						});
						return fields;
					});
				}
				throw "unexpected build declaration: " + declarationKey;
			},
			close: () -> {
				if (closed)
					return;
				closed = true;
				onClose();
			}
		};
	}

	/** Write lightweight compiler/dune shell stubs used only in default fast-mode cache testing. */
	static function writeFastCacheStubs(stubCompiler:String, stubDune:String, argsLog:String, sources:Array<String>):Void {
		final sourceLines = [
			for (index in 0...sources.length)
				'echo "macro_context_source[' + index + ']=' + sources[index] + '"'
		];
		File.saveContent(stubCompiler, [
			"#!/bin/sh",
			"set -eu",
			"printf \"%s\\n\" \"$@\" > \"" + argsLog + "\"",
			"out_dir=\"\"",
			"plugin_id=\"\"",
			"while [ \"$#\" -gt 0 ]; do",
			"  case \"$1\" in",
			"    --hxhx-out) out_dir=\"$2\"; shift 2 ;;",
			"    -D)",
			"      case \"$2\" in",
			"        ocaml_plugin_register_macro=*) plugin_id=\"${2#ocaml_plugin_register_macro=}\" ;;",
			"      esac",
			"      shift 2 ;;",
			"    *) shift ;;",
			"  esac",
			"done",
			"lib=\"hxhx_macro_plugin_$(printf \"%s\" \"$plugin_id\" | tr \"[:upper:]\" \"[:lower:]\" | sed \"s/[^a-z0-9]/_/g\")\"",
			"echo \"exe=${out_dir}/${lib}.cma\""
		].concat(sourceLines).join("\n") + "\n");

		File.saveContent(stubDune, [
			"#!/bin/sh",
			"set -eu",
			"if [ \"${1:-}\" = \"--version\" ]; then echo \"3.16.0\"; exit 0; fi",
			"root_dir=\"\"",
			"targets=\"\"",
			"shift",
			"while [ \"$#\" -gt 0 ]; do",
			"  case \"$1\" in",
			"    --root) root_dir=\"$2\"; shift 2 ;;",
			"    --display) shift 2 ;;",
			"    *) targets=\"$targets $1\"; shift ;;",
			"  esac",
			"done",
			"mkdir -p \"${root_dir}/_build/default\"",
			"for t in $targets; do",
			"  clean=\"${t#./}\"",
			"  printf \"stub-artifact\\n\" > \"${root_dir}/_build/default/${clean}\"",
			"done"
		].join("\n") + "\n");
		runSimple("chmod", ["+x", stubCompiler, stubDune]);
	}

	/**
		Compile a tiny temporary OCaml Dynlink runner linked against the plugin's own compiled
		`hx_runtime.cmxa` so `HXHX_BUILD_MACRO_DISPATCH_REAL_CMXS=1` executes the real Stage3
		`.cmxs` artifact end to end.
	**/
	static function buildNativePluginRunner(artifactPath:String, runnerDir:String):String {
		final defaultBuildDir = Path.directory(artifactPath);
		final pluginRoot = Path.directory(Path.directory(defaultBuildDir));
		final runtimeDir = Path.join([defaultBuildDir, "runtime"]);
		final runtimeCmxa = Path.join([runtimeDir, "hx_runtime.cmxa"]);
		if (!FileSystem.exists(runtimeCmxa))
			runSimple("dune", ["build", "--root", pluginRoot, "--display", "quiet", "./runtime/hx_runtime.cmxa"]);
		final runtimeByteObjs = Path.join([runtimeDir, ".hx_runtime.objs/byte"]);
		final runtimeNativeObjs = Path.join([runtimeDir, ".hx_runtime.objs/native"]);
		require(FileSystem.exists(runtimeCmxa), "plugin hx_runtime.cmxa missing at " + runtimeCmxa);

		final runnerMl = Path.join([runnerDir, "build_plugin_runner.ml"]);
		final runnerExe = Path.join([runnerDir, "build_plugin_runner.exe"]);
		File.saveContent(runnerMl, [
			"let write_frame tag payload =",
			"  output_string stdout (tag ^ \" \" ^ string_of_int (String.length payload) ^ \"\\n\");",
			"  output_string stdout payload;",
			"  output_char stdout '\\n';",
			"  flush stdout",
			"",
			"let read_exact_frame () =",
			"  let header = input_line stdin in",
			"  let sp = String.index header ' ' in",
			"  let tag = String.sub header 0 sp in",
			"  let len = int_of_string (String.sub header (sp + 1) (String.length header - sp - 1)) in",
			"  let payload = really_input_string stdin len in",
			"  ignore (input_char stdin);",
			"  (tag, payload)",
			"",
			"let () =",
			"  let artifact = Sys.argv.(1) in",
			"  Dynlink.loadfile artifact;",
			"  write_frame \"READY\" (HxHxMacroModuleHost.snapshot ());",
			"  let rec loop () =",
			"    match (try Some (input_line stdin) with End_of_file -> None) with",
			"    | None -> ()",
			"    | Some \"QUIT\" -> ()",
			"    | Some \"RUN\" ->",
			"      let (_, decl) = read_exact_frame () in",
			"      let (_, payload) = read_exact_frame () in",
			"      HxHxMacroModuleHost.set_host_service (fun req ->",
			"        write_frame \"HOST_REQ\" req;",
			"        let (tag, ans) = read_exact_frame () in",
			"        if tag <> \"HOST_RES\" then failwith (\"unexpected host tag: \" ^ tag);",
			"        ans);",
			"      let out = HxHxMacroModuleHost.run_declaration decl payload in",
			"      HxHxMacroModuleHost.set_host_service (fun _ -> \"\");",
			"      write_frame \"DONE\" out;",
			"      loop ()",
			"    | Some other -> failwith (\"unexpected runner command: \" ^ other)",
			"  in",
			"  loop ()"
		].join("\n"));

		final ocamlWhere = runSimple("ocamlopt", ["-where"]);
		final args = new Array<String>();
		args.push("-linkall");
		args.push("-I");
		args.push(runtimeByteObjs);
		args.push("-I");
		args.push(runtimeNativeObjs);
		for (sub in ["unix", "str", "threads", "dynlink"]) {
			if (FileSystem.exists(Path.join([ocamlWhere, sub]))) {
				args.push("-I");
				args.push("+" + sub);
			}
		}
		args.push("unix.cmxa");
		args.push("str.cmxa");
		args.push("threads.cmxa");
		args.push("dynlink.cmxa");
		args.push(runtimeCmxa);
		args.push(runnerMl);
		args.push("-o");
		args.push(runnerExe);
		runSimple("ocamlopt", args);
		return runnerExe;
	}

	static function startNativePluginClient(runnerExe:String, artifactPath:String, pluginId:String, onClose:Void->Void):ProjectMacroPluginSessionClient {
		final proc = new Process(runnerExe, [artifactPath]);
		var closed = false;
		var alive = true;

		function readFrame():{tag:String, payload:String} {
			final header = try {
				proc.stdout.readLine();
			} catch (_:haxe.io.Eof) {
				alive = false;
				final errText = try proc.stderr.readAll().toString() catch (_:haxe.Exception) "";
				throw "native plugin runner exited unexpectedly" + (errText.length > 0 ? ":\n" + errText : "");
			};
			final space = header.indexOf(" ");
			if (space <= 0)
				throw "malformed native runner header: `" + header + "`";
			final tag = header.substr(0, space);
			final len = Std.parseInt(header.substr(space + 1));
			if (len == null || len < 0)
				throw "malformed native runner length in `" + header + "`";
			final payload = len == 0 ? "" : proc.stdout.read(len).toString();
			proc.stdout.readByte();
			return {tag: tag, payload: payload};
		}

		function writeFrame(tag:String, payload:String):Void {
			final bytes = Bytes.ofString(payload);
			proc.stdin.writeString(tag + " " + bytes.length + "\n");
			if (bytes.length > 0)
				proc.stdin.writeFullBytes(bytes, 0, bytes.length);
			proc.stdin.writeString("\n");
			proc.stdin.flush();
		}

		final ready = readFrame();
		requireEqual(ready.tag, "READY", "native runner startup READY frame");
		final declarations = new Array<String>();
		for (line in ready.payload.split("\n")) {
			final tab = line.indexOf("\t");
			if (tab > 0 && line.substr(0, tab) == pluginId)
				declarations.push(line.substr(tab + 1));
		}

		return {
			declarations: declarations,
			runDeclaration: (declarationKey:String, payload:String, hostService:String->String) -> {
				proc.stdin.writeString("RUN\n");
				writeFrame("DECL", declarationKey);
				writeFrame("PAYLOAD", payload);
				while (true) {
					final frame = readFrame();
					if (frame.tag == "HOST_REQ") {
						final answer = hostService(frame.payload);
						writeFrame("HOST_RES", answer);
						continue;
					}
					if (frame.tag == "DONE") {
						if (StringTools.startsWith(frame.payload, "ok\n"))
							return frame.payload.substr(3);
						if (StringTools.startsWith(frame.payload, "err\n"))
							throw frame.payload.substr(4);
						throw "unexpected runner DONE payload: " + frame.payload;
					}
					throw "unexpected runner frame tag: " + frame.tag;
				}
				return "";
			},
			close: () -> {
				if (closed)
					return;
				closed = true;
				if (alive) {
					try {
						proc.stdin.writeString("QUIT\n");
						proc.stdin.flush();
					} catch (_:haxe.Exception) {}
				}
				try {
					proc.exitCode();
					proc.close();
				} catch (_:haxe.Exception) {}
				onClose();
			}
		};
	}

	static function runSimple(program:String, args:Array<String>):String {
		final proc = new Process(program, args);
		final stdout = proc.stdout.readAll().toString();
		final stderr = proc.stderr.readAll().toString();
		final code = proc.exitCode();
		proc.close();
		if (code != 0)
			throw program + " " + args.join(" ") + " exited " + code + ":\n" + stdout + stderr;
		return StringTools.trim(stdout);
	}

	static function deleteDirRec(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteDirRec(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}
}
