import backend.BackendContext;
import backend.js.JsBackend;
import haxe.io.Path;
import haxe.macro.Expr;
import hxhx.CompilationRequestContext;
import hxhx.CompilationRequestOutput;
import hxhx.CompilationServerReply;
import hxhx.CompilationServerRequest;
import hxhx.CompilationServerRequestCodec;
import hxhx.CompilationServerRequestDispatcher;
import hxhx.CompilationServerSourceCache;
import hxhx.Stage3Compiler;
import hxhx.Stage3ExprMacroPass;
import hxhx.Stage3JsPreparation;
import hxhx.Stage3LazyExprMacroExpander;
import hxhx.Stage3ProjectMacroPlugins;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.Stage3SetupSupport;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginSessionClient;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

/**
	End-to-end and unit verification for lazy-loaded module expression-macro expansion
	(`haxe_ocaml-9sj5p.8`).

	Covers:
	1. Lazily loaded module (`import lazy.*;`, never resolved by `ResolverStage`) calling
	   `haxe.macro.Compiler.getDefine` in an unannotated static field initializer, an unannotated
	   static method, and an instance method (matching `utest.Runner` / `TeamcityReport`) across
	   both `--hxhx-no-emit` and full `ocaml` emit with upstream Haxe runtime parity.
	2. Lazily loaded module calling an already-built project expression macro also used by `Main`
	   with zero additional plugin builds and full OCaml runtime parity.
	3. Lazily loaded module calling a brand-new project expression macro never referenced by `Main`,
	   triggering an additive lazy plugin load (`loadAdditionalProjectMacroPlugin`) + in-place
	   `TyperIndex.rebindExpandedModule` + full OCaml runtime parity while preserving earlier
	   init-macro and pre-typing `Context.onGenerate` hooks and workers.
	4. Lazily loaded module calling a project expression macro that invokes `Context.defineModule`,
	   where the newly defined module itself contains a `Compiler.getDefine` call that expands,
	   types, and runs with upstream Haxe parity.
	5. Persistent compilation-server define isolation (`CompilationServerRequestDispatcher` +
	   `CompilationServerSourceCache`) across sequential requests for a lazily loaded module calling
	   `Compiler.getDefine`, verifying warm parser-cache reuse without cross-request leakage.
	6. Fail-closed negatives (`Compiler.getDefine(null)`, `macro-in-macro`, server project macro,
	   failing macro, failed additive plugin build, `MAX_LAZY_PLUGIN_ROUNDS` bound),
	   `TyperIndex.rebindExpandedModule` structural invariants, and `TyMethodInputPublication.finish`
	   `expandDiscovered` integration.
**/
class M14Stage3LazyModuleExprMacroTest {
	static var nextRequestId:Int = 9400;

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function ensureDirectory(path:String):Void {
		if (FileSystem.exists(path))
			return;
		final parent = Path.directory(path);
		if (parent != null && parent.length > 0 && parent != path)
			ensureDirectory(parent);
		FileSystem.createDirectory(path);
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function haxeBin():String {
		return FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function runCommand(cmd:String, args:Array<String>):{code:Int, stdout:String, stderr:String} {
		final proc = new Process(cmd, args);
		final stdout = proc.stdout.readAll().toString();
		final stderr = proc.stderr.readAll().toString();
		final code = proc.exitCode();
		proc.close();
		return {code: code, stdout: stdout, stderr: stderr};
	}

	static function runUpstream(srcDir:String, ?extraArgs:Array<String>):String {
		final args = ["-cp", srcDir].concat(extraArgs == null ? [] : extraArgs).concat(["-main", "Main", "--interp"]);
		final res = runCommand(haxeBin(), args);
		require(res.code == 0, "upstream haxe --interp failed in " + srcDir + ":\n" + res.stdout + res.stderr);
		return res.stdout;
	}

	static function compileDirect(args:Array<String>, isServer:Bool = false):{code:Int, stdout:String, stderr:String} {
		final ctx = isServer ? CompilationRequestContext.server(1) : new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest(args, ctx);
		final stdout = new StringBuf();
		final stderr = new StringBuf();
		for (event in ctx.output.events())
			(event.isErrorStream ? stderr : stdout).add(event.text);
		ctx.close(code == 0);
		return {code: code, stdout: stdout.toString(), stderr: stderr.toString()};
	}

	static function serverDispatch(cache:CompilationServerSourceCache, args:Array<String>, ?flags:Array<String>):CompilationServerReply {
		nextRequestId += 1;
		return CompilationServerRequestDispatcher.dispatch(new CompilationServerRequest(nextRequestId, args, flags == null ? [] : flags, null),
			Stage3Compiler.runRequest, cache);
	}

	static function wireOf(reply:CompilationServerReply):String
		return CompilationServerRequestCodec.encodeReply(reply);

	static function reportInt(wire:String, key:String):Int {
		final marker = key + "=";
		final index = wire.indexOf(marker);
		require(index >= 0, "server report missing `" + key + "`:\n" + wire);
		var end = index + marker.length;
		while (end < wire.length) {
			final c = wire.charCodeAt(end);
			if (c < "0".code || c > "9".code)
				break;
			end++;
		}
		final parsed = Std.parseInt(wire.substring(index + marker.length, end));
		require(parsed != null, "server report `" + key + "` was not an integer:\n" + wire);
		return parsed;
	}

	static function wrapInProcSession(impl:InProcMacroSession):MacroRuntimeSession {
		return {
			run: impl.run,
			runHook: impl.runHook,
			runTypeNotFoundHook: impl.runTypeNotFoundHook,
			expandExpr: impl.expandExpr,
			expandSelected: impl.expandSelected,
			loadProjectMacroPlugin: impl.loadNativeModule,
			loadAdditionalProjectMacroPlugin: impl.loadAdditionalNativeModule,
			loadInitMacroPlugin: impl.loadInitNativeModule,
			runInitDeclaration: impl.runInitDeclaration,
			close: impl.close
		};
	}

	static function standardLibraryRoot():String {
		final resolved = hxhx.Stage1Compiler.Stage1Args.inferStdRootForCwd(Sys.getCwd());
		require(resolved != null && resolved.length > 0, "failed to locate Haxe standard library root for lazy macro tests");
		return Path.normalize(resolved);
	}

	static function pluginInputs(srcDir:String, stdRoot:String):Stage3ProjectMacroPluginInputs {
		return {
			macroClassPaths: [srcDir],
			classPaths: [srcDir, stdRoot],
			defines: [],
			cwd: Sys.getCwd(),
			cacheRoot: "",
			standardRoot: stdRoot
		};
	}

	static function targetClassPaths(srcDir:String, stdRoot:String, targetDefine:String):Array<String> {
		return Stage3SetupSupport.projectClassPaths({
			explicitPaths: [srcDir],
			libraries: [],
			cwd: Sys.getCwd(),
			standardRoot: stdRoot,
			targetDefine: targetDefine
		});
	}

	static function targetDefines(targetDefine:String, backendId:String, ?extra:Array<String>):haxe.ds.StringMap<String> {
		return Stage3SetupSupport.buildDefinesMap(extra == null ? [] : extra, targetDefine, backendId);
	}

	/**
		Scenario 1: Lazily loaded `lazy.LazyRunner` (loaded only via `import lazy.*;`) calling
		`haxe.macro.Compiler.getDefine` in an unannotated static field, an unannotated static
		method, and an instance method — verified under `--hxhx-no-emit` and full `ocaml` emit
		against upstream Haxe both with and without defines.
	**/
	static function verifyLazyStdlibCompilerGetDefine(root:String):Void {
		final srcDir = Path.join([root, "s1_stdlib", "src"]);
		ensureDirectory(Path.join([srcDir, "lazy"]));
		File.saveContent(Path.join([srcDir, "Main.hx"]), [
			"import lazy.*;",
			"",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal r = new LazyRunner();",
			"\t\tfinal fieldVal:Null<String> = LazyRunner.DEFAULT_TIMEOUT;",
			"\t\tfinal methodVal:Null<String> = r.definedTimeout();",
			"\t\tSys.println(\"field=\" + Std.string(fieldVal) + \"|absentField=\" + Std.string(LazyRunner.ABSENT_TIMEOUT) + \"|root=\" + Std.string(r.teamcityRoot()) + \"|m=\" + Std.string(methodVal));",
			"\t\tSys.println(r.report());",
			"\t}",
			"}",
			""
		].join("\n"));
		File.saveContent(Path.join([srcDir, "lazy", "LazyRunner.hx"]), [
			"package lazy;",
			"",
			"import haxe.macro.Compiler;",
			"",
			"class LazyRunner {",
			"\t// Exact utest.Runner pattern: unannotated defined static field + typed nullable absent static field + unannotated method calling Compiler.getDefine.",
			"\tpublic static var DEFAULT_TIMEOUT = haxe.macro.Compiler.getDefine(\"utest_timeout\");",
			"\tpublic static var ABSENT_TIMEOUT:Null<String> = haxe.macro.Compiler.getDefine(\"utest_absent_timeout\");",
			"",
			"\tpublic static function readRoot():Null<String> {",
			"\t\treturn Compiler.getDefine(\"utest_teamcity_root\");",
			"\t}",
			"",
			"\tpublic static function readDefinedTimeout() {",
			"\t\treturn Compiler.getDefine(\"utest_timeout\");",
			"\t}",
			"",
			"\tpublic function new() {}",
			"",
			"\tpublic function teamcityRoot():Null<String> {",
			"\t\treturn readRoot();",
			"\t}",
			"",
			"\tpublic function definedTimeout() {",
			"\t\treturn readDefinedTimeout();",
			"\t}",
			"",
			"\tpublic function report():String {",
			"\t\tfinal t:Null<String> = Compiler.getDefine(\"utest_timeout\");",
			"\t\tfinal dashed:Null<String> = Compiler.getDefine(\"utest-pattern\");",
			"\t\tfinal missing:Null<String> = Compiler.getDefine(\"MISSING_LAZY_DEFINE\");",
			"\t\tfinal re = dashed != null ? new EReg(dashed, \"\") : null;",
			"\t\treturn \"t=\" + Std.string(t) + \"|pat=\" + (re != null && re.match(\"ok99\")) + \"|miss=\" + (missing == null);",
			"\t}",
			"}",
			""
		].join("\n"));

		final definedFlags = [
			"-D",
			"utest_timeout=500",
			"-D",
			"utest_teamcity_root=/ci/root",
			"-D",
			"utest_pattern=^ok"
		];

		// 1a. `--hxhx-no-emit` with defines: pre-typing expanded 0 macros (`LazyRunner` was lazy!).
		final noEmit = compileDirect([
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"--hxhx-out",
			Path.join([root, "s1_stdlib", "no_emit"]),
			"-cp",
			srcDir,
			"-main",
			"Main"
		].concat(definedFlags));
		require(noEmit.code == 0
			&& noEmit.stdout.indexOf("expr_macros_expanded=0\n") >= 0
			&& noEmit.stdout.indexOf("expr_macro_unexecuted") < 0
			&& noEmit.stdout.indexOf("project_macro_plugin=") < 0
			&& noEmit.stdout.indexOf("stage3=no_emit_ok") >= 0,
			"lazy Compiler.getDefine --hxhx-no-emit failed:\n"
			+ noEmit.stdout
			+ noEmit.stderr);

		// 1b. Full `ocaml` emit with defines: matches upstream `haxe --run Main`.
		final expectedDefined = runUpstream(srcDir, definedFlags);
		final outDefined = Path.join([root, "s1_stdlib", "ocaml_defined"]);
		final builtDefined = compileDirect(["--hxhx-no-run", "--hxhx-out", outDefined, "-cp", srcDir, "-main", "Main"].concat(definedFlags));
		require(builtDefined.code == 0
			&& builtDefined.stdout.indexOf("expr_macros_expanded=0\n") >= 0
			&& builtDefined.stdout.indexOf("expr_macro_unexecuted") < 0
			&& builtDefined.stdout.indexOf("project_macro_plugin=") < 0,
			"lazy Compiler.getDefine full ocaml compile (defined) failed:\n"
			+ builtDefined.stdout
			+ builtDefined.stderr);
		final runDefined = runCommand(Path.join([outDefined, "out.exe"]), []);
		require(runDefined.code == 0 && runDefined.stdout == expectedDefined,
			"lazy Compiler.getDefine (defined) runtime mismatch:\nexpected:\n"
			+ expectedDefined
			+ "\nactual:\n"
			+ runDefined.stdout);

		// 1c. `--hxhx-no-emit` WITHOUT defines (every Compiler.getDefine expands to `null`).
		final noEmitAbsent = compileDirect([
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"--hxhx-out",
			Path.join([root, "s1_stdlib", "no_emit_absent"]),
			"-cp",
			srcDir,
			"-main",
			"Main"
		]);
		require(noEmitAbsent.code == 0
			&& noEmitAbsent.stdout.indexOf("expr_macros_expanded=0\n") >= 0
			&& noEmitAbsent.stdout.indexOf("expr_macro_unexecuted") < 0
			&& noEmitAbsent.stdout.indexOf("stage3=no_emit_ok") >= 0,
			"lazy Compiler.getDefine --hxhx-no-emit (absent) failed:\n"
			+ noEmitAbsent.stdout
			+ noEmitAbsent.stderr);
	}

	/**
		Shared helper driving the real Stage3 resolution -> pre-typing macro pass -> typing worklist
		with `Stage3LazyExprMacroExpander` -> `TyMethodInputPublication.finish` ->
		`TypedAbstractOperatorLowering` -> target backend emit (`ocaml` `out.exe` or `js-native`
		`main.js`), using an `InProcMacroSession` backed by a deterministic test worker starter.
	**/
	static function compilePipelineWithFakeWorkers(srcDir:String, outDir:String, stdRoot:String, targetDefine:String, session:MacroRuntimeSession,
			initialProvided:Array<String>, provideAdditional:(Array<String>, String) -> Null<String>, ?extraDefines:Array<String>):{
		runOutput:() -> {code: Int, stdout: String, stderr: String},
		index:TyperIndex,
		lazyExpander:Stage3LazyExprMacroExpander,
		typedModules:Array<TypedModule>,
		lazyPreExpandInfo:Null<TyNominalInfo>,
		lazyPreExpandDeclId:Null<String>,
		lazyPostExpandInfo:Null<TyNominalInfo>,
		lazyPostExpandDeclId:Null<String>
	} {
		CompilerRequestStaticState.reset();
		final backendId = targetDefine == "js" ? "js-native" : "ocaml-stage3";
		final classPaths = targetClassPaths(srcDir, stdRoot, targetDefine);
		final defines = targetDefines(targetDefine, backendId, extraDefines);
		MacroState.setCompilationDefines(defines);
		final macroContext = MacroCompilationContext.standardMacroModulesOnly();
		final resolved = ResolverStage.parseProjectRoots(classPaths, ["Main"], defines, null, macroContext);
		// Confirm the lazy package was NOT resolved eagerly by ResolverStage.
		for (m in resolved)
			require(!StringTools.startsWith(ResolvedModule.getModulePath(m), "lazy."),
				"expected lazy.* module to stay unresolved before typing, but ResolverStage eagerly loaded " + ResolvedModule.getModulePath(m));

		function openLoader(idx:TyperIndex):ModuleLoader {
			return new ModuleLoader(classPaths, defines, idx, null, true, null, null, macroContext);
		}

		final inputs = pluginInputs(srcDir, stdRoot);
		final output = new CompilationRequestOutput(true);
		final setup = Stage3ExprMacroPass.prepare(resolved, openLoader);
		final preDispatch = Stage3ProjectMacroPlugins.createLazyDispatch(session, initialProvided, null, declaration -> {
			final owner = setup.index.getRegisteredModule(declaration.getModulePath());
			return owner != null && Stage3ProjectMacroPlugins.isStandardLibraryFile(ResolvedModule.getFilePath(owner), stdRoot);
		}, false);
		final prePass = Stage3ExprMacroPass.expand(resolved, setup, preDispatch.session, [], openLoader);
		final preErr = Stage3ProjectMacroPlugins.unexecutedError(prePass.unexecuted, stdRoot);
		require(preErr == null, "unexpected pre-typing unexecuted macro error: " + preErr);
		for (m in prePass.modules)
			require(!StringTools.startsWith(ResolvedModule.getModulePath(m), "lazy."),
				"expected lazy.* module to stay unresolved during pre-typing pass, but pre-typing loaded " + ResolvedModule.getModulePath(m));

		final index = prePass.index;
		final loader = prePass.loader;
		final lazyExpander = new Stage3LazyExprMacroExpander(index, loader, session, [], initialProvided, null, inputs, output, false, provideAdditional);

		var lazyPreExpandInfo:Null<TyNominalInfo> = null;
		var lazyPreExpandDeclId:Null<String> = null;
		var lazyPostExpandInfo:Null<TyNominalInfo> = null;
		var lazyPostExpandDeclId:Null<String> = null;

		final toType = prePass.modules.copy();
		var typedModules = new Array<TypedModule>();
		var cursor = 0;
		while (cursor < toType.length) {
			final current = toType[cursor++];
			typedModules.push(TyperStage.typeResolvedModule(current, index, loader, true));
			final drained = loader.drainNewModules();
			if (drained.length > 0) {
				for (m in drained) {
					if (StringTools.startsWith(ResolvedModule.getModulePath(m), "lazy.") && lazyPreExpandInfo == null) {
						final mainCls = HxModuleDecl.getMainClass(ResolvedModule.getParsed(m).getDecl());
						lazyPreExpandInfo = index.getForSourceClass(mainCls);
						if (lazyPreExpandInfo != null && HxClassDecl.getFunctions(mainCls).length > 0) {
							final decl = lazyPreExpandInfo.declarationForSource(HxClassDecl.getFunctions(mainCls)[0]);
							if (decl != null)
								lazyPreExpandDeclId = decl.getIdentity().getCanonicalKey();
						}
					}
				}
				final expanded = lazyExpander.expandBatch(drained);
				for (m in expanded) {
					if (StringTools.startsWith(ResolvedModule.getModulePath(m), "lazy.") && lazyPostExpandInfo == null) {
						final mainCls = HxModuleDecl.getMainClass(ResolvedModule.getParsed(m).getDecl());
						lazyPostExpandInfo = index.getForSourceClass(mainCls);
						if (lazyPostExpandInfo != null && HxClassDecl.getFunctions(mainCls).length > 0) {
							final decl = lazyPostExpandInfo.declarationForSource(HxClassDecl.getFunctions(mainCls)[0]);
							if (decl != null)
								lazyPostExpandDeclId = decl.getIdentity().getCanonicalKey();
						}
					}
					toType.push(m);
				}
			}
		}

		typedModules = TyMethodInputPublication.finish({
			modules: typedModules,
			index: index,
			loader: loader,
			expandDiscovered: modules -> lazyExpander.expandBatch(modules)
		});
		typedModules = TypedAbstractOperatorLowering.lowerModules(typedModules, index);
		final program = MacroStage.expandProgram(typedModules, []);
		ensureDirectory(outDir);
		final runOutput = if (targetDefine == "js") {
			final prepared = Stage3JsPreparation.prepare({
				program: program,
				classPaths: classPaths,
				standardRoot: stdRoot,
				main: "Main",
				defines: defines
			});
			final scriptPath = Path.join([outDir, "main.js"]);
			new JsBackend().emit(prepared, new BackendContext(outDir, scriptPath, "Main", false, defines));
			() -> runCommand("node", [scriptPath]);
		} else {
			final expandedProgram = backend.ocaml.OcamlEntryPointSelection.rootFirst(program, "Main");
			final exePath = EmitterStage.emitToDir(expandedProgram, outDir, true);
			() -> runCommand(exePath, []);
		};
		return {
			runOutput: runOutput,
			index: index,
			lazyExpander: lazyExpander,
			typedModules: typedModules,
			lazyPreExpandInfo: lazyPreExpandInfo,
			lazyPreExpandDeclId: lazyPreExpandDeclId,
			lazyPostExpandInfo: lazyPostExpandInfo,
			lazyPostExpandDeclId: lazyPostExpandDeclId
		};
	}

	static function stringExprPayload(text:String):String {
		final pos:Position = {file: "<macro>", min: 0, max: 0};
		return MacroSyntaxWire.encodeResult({expr: EConst(CString(text, DoubleQuotes)), pos: pos});
	}

	static function readFirstStringArg(payload:String):String {
		final args = MacroSyntaxWire.decodeArguments(payload);
		require(args.length >= 1, "expected at least 1 macro argument");
		return switch args[0].expr {
			case EConst(CString(value, _)): value;
			case other: throw "expected string constant macro arg, got " + Std.string(other);
		};
	}

	static function readIntArg(payload:String, index:Int):Int {
		final args = MacroSyntaxWire.decodeArguments(payload);
		require(index < args.length, "missing int arg at " + index);
		return switch args[index].expr {
			case EConst(CInt(raw, _)):
				final parsed = Std.parseInt(raw);
				require(parsed != null, "invalid int constant: " + raw);
				parsed;
			case other: throw "expected int constant macro arg, got " + Std.string(other);
		};
	}

	/**
		Scenario 2: Lazily loaded module calling an ALREADY-BUILT project expression macro also used
		by `Main` — zero additional plugin builds, preserved `TyNominalInfo`/`TyDeclarationId`, and
		upstream runtime parity.
	**/
	static function verifyLazyAlreadyBuiltProjectMacro(root:String, stdRoot:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "s2_shared_project_macro", "src"]);
		ensureDirectory(Path.join([srcDir, "lazy"]));
		File.saveContent(Path.join([srcDir, "EarlyMacros.hx"]), [
			"import haxe.macro.Expr;",
			"",
			"class EarlyMacros {",
			"\tpublic static macro function tag(label:String):Expr {",
			"\t\tfinal text = \"early[\" + label + \"]\";",
			"\t\treturn macro $v{text};",
			"\t}",
			"}",
			""
		].join("\n"));
		File.saveContent(Path.join([srcDir, "lazy", "LazyShared.hx"]), [
			"package lazy;",
			"",
			"class LazyShared {",
			"\tpublic function new() {}",
			"\tpublic function describe():String {",
			"\t\treturn EarlyMacros.tag(\"lazy\");",
			"\t}",
			"}",
			""
		].join("\n"));
		File.saveContent(Path.join([srcDir, "Main.hx"]), [
			"import lazy.*;",
			"",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal fromMain = EarlyMacros.tag(\"main\");",
			"\t\tfinal shared = new LazyShared();",
			"\t\tfinal fromLazy = shared.describe();",
			"\t\tSys.println(fromMain + \"|\" + fromLazy);",
			"\t}",
			"}",
			""
		].join("\n"));

		final expected = runUpstream(srcDir);
		final calls = new Array<String>();
		final impl = new InProcMacroSession((modulePath:String, pluginId:String) -> {
			require(pluginId == "expr.early", "unexpected plugin worker start: " + pluginId);
			final client:ProjectMacroPluginSessionClient = {
				declarations: ["EarlyMacros.tag"],
				runDeclaration: (declaration:String, payload:String, _) -> {
					calls.push(declaration + ":" + readFirstStringArg(payload));
					return stringExprPayload("early[" + readFirstStringArg(payload) + "]");
				},
				close: () -> {}
			};
			return client;
		}, [srcDir]);
		final session = wrapInProcSession(impl);
		session.loadProjectMacroPlugin("/fake/early.cmxs", "expr.early");

		final result = compilePipelineWithFakeWorkers(srcDir, Path.join([root, "s2_shared_project_macro", "out"]), stdRoot, "js", session,
			["EarlyMacros.tag"], (missing, _) -> throw "should not build an additional plugin for already-provided macro: " + missing.join(","));
		session.close();

		require(result.lazyExpander.getLazyPluginBuildCount() == 0, "expected zero extra plugin builds for already-built macro");
		require(result.lazyExpander.getTotalExpandedCount() == 1, "expected 1 lazy macro expansion, got " + result.lazyExpander.getTotalExpandedCount());
		require(calls.join(",") == "EarlyMacros.tag:main,EarlyMacros.tag:lazy", "unexpected macro execution trace: " + calls.join(","));
		require(result.lazyPreExpandInfo != null && result.lazyPreExpandInfo == result.lazyPostExpandInfo,
			"TyNominalInfo identity changed across rebindExpandedModule");
		require(result.lazyPreExpandDeclId != null && result.lazyPreExpandDeclId == result.lazyPostExpandDeclId,
			"TyDeclarationId changed across rebindExpandedModule");

		final actual = result.runOutput();
		require(actual.code == 0 && actual.stdout == expected, "Scenario 2 runtime mismatch:\nexpected:\n"
			+ expected
			+ "\nactual:\n"
			+ actual.stdout);
	}

	/**
		Scenario 3: Lazily loaded module calling a BRAND-NEW project expression macro NEVER
		referenced by `Main` (alongside an already-loaded pre-typing macro and an init macro that
		both registered `Context.onGenerate` hooks). Proves additive plugin loading keeps earlier
		workers & hooks alive, executes each macro once, rebinds `TyperIndex` in place, and achieves
		full upstream OCaml runtime parity.
	**/
	static function verifyLazyBrandNewProjectMacroAndHookPreservation(root:String, stdRoot:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "s3_brand_new_lazy_macro", "src"]);
		ensureDirectory(Path.join([srcDir, "lazy"]));
		File.saveContent(Path.join([srcDir, "EarlyMacros.hx"]), [
			"import haxe.macro.Expr;",
			"",
			"class EarlyMacros {",
			"\tpublic static macro function tag(label:String):Expr {",
			"\t\tfinal text = \"early[\" + label + \"]\";",
			"\t\treturn macro $v{text};",
			"\t}",
			"}",
			""
		].join("\n"));
		File.saveContent(Path.join([srcDir, "LazyOnlyMacros.hx"]), [
			"import haxe.macro.Expr;",
			"",
			"class LazyOnlyMacros {",
			"\tpublic static macro function compute(prefix:String, n:Int):Expr {",
			"\t\tfinal text = prefix + \"=\" + (n * 6);",
			"\t\treturn macro $v{text};",
			"\t}",
			"}",
			""
		].join("\n"));
		File.saveContent(Path.join([srcDir, "lazy", "LazyFresh.hx"]), [
			"package lazy;",
			"",
			"class LazyFresh {",
			"\tpublic static var LAZY_CONST = LazyOnlyMacros.compute(\"field\", 3);",
			"\tpublic function new() {}",
			"\tpublic function describe():String {",
			"\t\treturn EarlyMacros.tag(\"still-alive\") + \"/\" + LazyOnlyMacros.compute(\"fresh\", 7);",
			"\t}",
			"}",
			""
		].join("\n"));
		File.saveContent(Path.join([srcDir, "Main.hx"]), [
			"import lazy.*;",
			"",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal m = EarlyMacros.tag(\"main\");",
			"\t\tfinal f = new LazyFresh();",
			"\t\tSys.println(m + \"|\" + LazyFresh.LAZY_CONST + \"|\" + f.describe());",
			"\t}",
			"}",
			""
		].join("\n"));

		final expected = runUpstream(srcDir);
		final calls = new Array<String>();
		final closedWorkers = new Array<String>();
		final hooksExecuted = new Array<String>();
		var earlyHookRegistered = false;

		final impl = new InProcMacroSession((modulePath:String, pluginId:String) -> {
			final client:ProjectMacroPluginSessionClient = switch (pluginId) {
				case "init.early":
					{
						declarations: ["InitHooks.init", MacroDeclarationPlugin.HOOK_DISPATCH_KEY],
						runDeclaration: (declaration:String, payload:String, hostService:String->String) -> {
							if (declaration == "InitHooks.init") {
								MacroContextWire.readInt(hostService(MacroContextWire.requestRegisterHook("onGenerate")));
								return MacroSyntaxWire.encodeInitResult("ok");
							}
							if (declaration == MacroDeclarationPlugin.HOOK_DISPATCH_KEY) {
								final hook = MacroSyntaxWire.decodeHookCall(payload);
								hooksExecuted.push("init:" + hook.kind + ":" + hook.id);
								return MacroSyntaxWire.encodeInitResult("ok");
							}
							throw "unexpected init declaration: " + declaration;
						},
						close: () -> closedWorkers.push("init.early")
					};
				case "expr.early":
					{
						declarations: ["EarlyMacros.tag"],
						runDeclaration: (declaration:String, payload:String, hostService:String->String) -> {
							final arg = readFirstStringArg(payload);
							calls.push("early:" + arg);
							if (!earlyHookRegistered) {
								earlyHookRegistered = true;
								MacroContextWire.readInt(hostService(MacroContextWire.requestRegisterHook("onGenerate")));
							}
							if (declaration == MacroDeclarationPlugin.HOOK_DISPATCH_KEY) {
								final hook = MacroSyntaxWire.decodeHookCall(payload);
								hooksExecuted.push("expr:" + hook.kind + ":" + hook.id);
								return MacroSyntaxWire.encodeInitResult("ok");
							}
							return stringExprPayload("early[" + arg + "]");
						},
						close: () -> closedWorkers.push("expr.early")
					};
				case "lazy.1":
					{
						declarations: ["LazyOnlyMacros.compute"],
						runDeclaration: (declaration:String, payload:String, _) -> {
							final prefix = readFirstStringArg(payload);
							final n = readIntArg(payload, 1);
							calls.push("lazy:" + prefix + ":" + n);
							return stringExprPayload(prefix + "=" + (n * 6));
						},
						close: () -> closedWorkers.push("lazy.1")
					};
				case _:
					throw "unexpected pluginId: " + pluginId;
			};
			return client;
		}, [srcDir]);

		final session = wrapInProcSession(impl);
		session.loadInitMacroPlugin("/fake/init.cmxs", "init.early");
		session.runInitDeclaration("InitHooks.init", []);
		session.loadProjectMacroPlugin("/fake/early.cmxs", "expr.early");

		final providedRequests = new Array<String>();
		final result = compilePipelineWithFakeWorkers(srcDir, Path.join([root, "s3_brand_new_lazy_macro", "out"]), stdRoot, "ocaml", session,
			["EarlyMacros.tag"], (missing:Array<String>, label:String) -> {
				providedRequests.push(label + ":" + missing.join(","));
				final loaded = session.loadAdditionalProjectMacroPlugin("/fake/lazy1.cmxs", "lazy.1");
				require(loaded.join(",") == "LazyOnlyMacros.compute", "unexpected additive declarations: " + loaded.join(","));
				return null;
			});

		// Neither init worker nor earlier expression worker was closed when loading the lazy plugin.
		require(closedWorkers.length == 0, "additive lazy plugin load closed earlier worker(s): " + closedWorkers.join(","));
		require(providedRequests.join("|") == "lazy-1:LazyOnlyMacros.compute",
			"expected one additive plugin request for LazyOnlyMacros.compute, got: " + providedRequests.join("|"));
		require(result.lazyExpander.getLazyPluginBuildCount() == 1, "expected 1 lazy plugin build");
		// EarlyMacros.tag("still-alive") ran ONCE on Pass 1, NOT duplicated on Pass 2!
		require(calls.join(",") == "early:main,early:still-alive,lazy:field:3,lazy:fresh:7",
			"unexpected macro execution sequence (duplicate or missing call): " + calls.join(","));
		require(result.lazyPreExpandInfo != null && result.lazyPreExpandInfo == result.lazyPostExpandInfo,
			"TyNominalInfo identity changed across multi-pass lazy rebind");
		require(result.lazyPreExpandDeclId != null && result.lazyPreExpandDeclId == result.lazyPostExpandDeclId,
			"TyDeclarationId changed across multi-pass lazy rebind");

		// Verify init worker's onGenerate hook still executes cleanly after additive expression plugin load.
		final onGenIds = MacroState.listOnGenerateHookIds();
		require(onGenIds.length == 2, "expected 2 onGenerate hooks (init + pre-typing expr), got " + onGenIds.length);
		session.runHook("onGenerate", onGenIds[0]);
		require(hooksExecuted.indexOf("init:onGenerate:" + onGenIds[0]) >= 0,
			"init onGenerate hook did not survive additive lazy plugin load: " + hooksExecuted.join(","));

		// Closing the session closes ALL expression workers (early + lazy.1) and the init worker.
		session.close();
		require(closedWorkers.join(",") == "expr.early,lazy.1,init.early", "session.close() did not close all workers cleanly: " + closedWorkers.join(","));

		final actual = result.runOutput();
		require(actual.code == 0 && actual.stdout == expected, "Scenario 3 runtime mismatch:\nexpected:\n"
			+ expected
			+ "\nactual:\n"
			+ actual.stdout);
	}

	/**
		Scenario 4: Lazily loaded module calling a project macro that invokes `Context.defineModule`,
		where the generated module itself calls `haxe.macro.Compiler.getDefine` and is registered,
		expanded, typed, emitted, and executed with upstream Haxe parity.
	**/
	static function verifyLazyContextDefineModule(root:String, stdRoot:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "s4_lazy_define_module", "src"]);
		ensureDirectory(Path.join([srcDir, "lazy"]));
		File.saveContent(Path.join([srcDir, "DefinerMacros.hx"]), [
			"#if macro",
			"import haxe.macro.Context;",
			"#end",
			"import haxe.macro.Expr;",
			"",
			"class DefinerMacros {",
			"\tpublic static macro function makeHelper():Expr {",
			"\t\t#if macro",
			"\t\tfinal pos = Context.currentPos();",
			"\t\tContext.defineModule(\"gen.LazyGenerated\", [",
			"\t\t\t{",
			"\t\t\t\tpack: [\"gen\"],",
			"\t\t\t\tname: \"LazyGenerated\",",
			"\t\t\t\tpos: pos,",
			"\t\t\t\tkind: TDClass(),",
			"\t\t\t\tfields: [",
			"\t\t\t\t\t{",
			"\t\t\t\t\t\tname: \"answer\",",
			"\t\t\t\t\t\taccess: [APublic, AStatic],",
			"\t\t\t\t\t\tkind: FFun({",
			"\t\t\t\t\t\t\targs: [],",
			"\t\t\t\t\t\t\tret: macro :String,",
			"\t\t\t\t\t\t\texpr: macro return \"gen:\" + haxe.macro.Compiler.getDefine(\"GEN_TAG\")",
			"\t\t\t\t\t\t}),",
			"\t\t\t\t\t\tpos: pos",
			"\t\t\t\t\t}",
			"\t\t\t\t]",
			"\t\t\t}",
			"\t\t]);",
			"\t\treturn macro gen.LazyGenerated.answer();",
			"\t\t#else",
			"\t\treturn null;",
			"\t\t#end",
			"\t}",
			"}",
			""
		].join("\n"));
		File.saveContent(Path.join([srcDir, "lazy", "LazyDefiner.hx"]), [
			"package lazy;",
			"",
			"class LazyDefiner {",
			"\tpublic function new() {}",
			"\tpublic function run():String {",
			"\t\treturn DefinerMacros.makeHelper();",
			"\t}",
			"}",
			""
		].join("\n"));
		File.saveContent(Path.join([srcDir, "Main.hx"]), [
			"import lazy.*;",
			"",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal d = new LazyDefiner();",
			"\t\tSys.println(d.run());",
			"\t}",
			"}",
			""
		].join("\n"));

		final expected = runUpstream(srcDir, ["-D", "GEN_TAG=defined_ok"]);
		final pos:Position = {file: "DefinerMacros.hx", min: 0, max: 0};
		final impl = new InProcMacroSession((modulePath:String, pluginId:String) -> {
			final client:ProjectMacroPluginSessionClient = {
				declarations: ["DefinerMacros.makeHelper"],
				runDeclaration: (declaration:String, payload:String, hostService:String->String) -> {
					final getDefineCall:Expr = {
						expr: ECall({
							expr: EField({
								expr: EField({
									expr: EField({expr: EConst(CIdent("haxe")), pos: pos}, "macro"),
									pos: pos
								}, "Compiler"),
								pos: pos
							}, "getDefine"),
							pos: pos
						}, [{expr: EConst(CString("GEN_TAG", DoubleQuotes)), pos: pos}]),
						pos: pos
					};
					final returnBody:Expr = {
						expr: EReturn({
							expr: EBinop(OpAdd, {expr: EConst(CString("gen:", DoubleQuotes)), pos: pos}, getDefineCall),
							pos: pos
						}),
						pos: pos
					};
					final td:TypeDefinition = {
						pack: ["gen"],
						name: "LazyGenerated",
						pos: pos,
						kind: TDClass(null, [], false, false, false),
						fields: [
							{
								name: "answer",
								access: [APublic, AStatic],
								kind: FFun({
									args: [],
									ret: TPath({pack: [], name: "String"}),
									expr: returnBody
								}),
								pos: pos
							}
						]
					};
					MacroContextWire.readUnit(hostService(MacroContextWire.requestDefineModule("gen.LazyGenerated", [td], null, null)));
					final callGen:Expr = {
						expr: ECall({
							expr: EField({
								expr: EField({expr: EConst(CIdent("gen")), pos: pos}, "LazyGenerated"),
								pos: pos
							}, "answer"),
							pos: pos
						}, []),
						pos: pos
					};
					return MacroSyntaxWire.encodeResult(callGen);
				},
				close: () -> {}
			};
			return client;
		}, [srcDir]);

		final session = wrapInProcSession(impl);
		final result = compilePipelineWithFakeWorkers(srcDir, Path.join([root, "s4_lazy_define_module", "out"]), stdRoot, "ocaml", session, [],
			(missing, _) -> {
				require(missing.join(",") == "DefinerMacros.makeHelper", "unexpected missing decls: " + missing.join(","));
				session.loadAdditionalProjectMacroPlugin("/fake/definer.cmxs", "lazy.definer");
				return null;
			}, ["GEN_TAG=defined_ok"]);
		session.close();

		require(result.index.getRegisteredModule("gen.LazyGenerated") != null, "defined module gen.LazyGenerated was not registered in TyperIndex");
		// Expanded both DefinerMacros.makeHelper() in lazy.LazyDefiner AND Compiler.getDefine("GEN_TAG") inside gen.LazyGenerated!
		require(result.lazyExpander.getTotalExpandedCount() == 2,
			"expected 2 lazy expansions (DefinerMacros.makeHelper + Compiler.getDefine inside defined module), got " +
			result.lazyExpander.getTotalExpandedCount());

		final actual = result.runOutput();
		require(actual.code == 0 && actual.stdout == expected, "Scenario 4 runtime mismatch:\nexpected:\n"
			+ expected
			+ "\nactual:\n"
			+ actual.stdout);
	}

	/**
		Scenario 5: Persistent compilation-server define isolation across sequential requests sharing
		one `CompilationServerSourceCache` for a lazily loaded module calling `Compiler.getDefine`.
	**/
	static function verifyServerLazyDefineIsolation(root:String):Void {
		final serverDir = Path.join([root, "s5_server_lazy"]);
		final srcDir = Path.join([serverDir, "src"]);
		ensureDirectory(Path.join([srcDir, "lazy"]));
		final jsOut = Path.join([serverDir, "out", "app.js"]);
		final workDir = Path.join([serverDir, "work"]);

		File.saveContent(Path.join([srcDir, "Main.hx"]), [
			"import lazy.*;",
			"",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal probe = new LazyServerProbe();",
			"\t\tSys.println(probe.summary());",
			"\t}",
			"}",
			""
		].join("\n"));
		File.saveContent(Path.join([srcDir, "lazy", "LazyServerProbe.hx"]), [
			"package lazy;",
			"",
			"import haxe.macro.Compiler;",
			"",
			"class LazyServerProbe {",
			"\tpublic static var TIMEOUT:Null<String> = Compiler.getDefine(\"utest_timeout\");",
			"\tpublic function new() {}",
			"\tpublic function summary():String {",
			"\t\tfinal root:Null<String> = Compiler.getDefine(\"utest-teamcity-root\");",
			"\t\tfinal extra:Null<String> = Compiler.getDefine(\"EXTRA_LAZY\");",
			"\t\treturn Std.string(TIMEOUT) + \"|\" + Std.string(root) + \"|\" + Std.string(extra);",
			"\t}",
			"}",
			""
		].join("\n"));

		final baseArgs = [
			"--hxhx-no-run",
			"--hxhx-server-report",
			"--hxhx-backend",
			"js-native",
			"--hxhx-out",
			workDir,
			"--js",
			jsOut,
			"-cp",
			srcDir,
			"-main",
			"Main"
		];
		final serverCache = new CompilationServerSourceCache();

		// Request 1: defines set to first values (confirm lazy module was NOT expanded pre-typing).
		final req1 = serverDispatch(serverCache, baseArgs.concat(["-D", "utest_timeout=100", "-D", "utest_teamcity_root=first"]));
		final wire1 = wireOf(req1);
		require(!req1.isError && wire1.indexOf("expr_macros_expanded=0") >= 0, "server lazy request 1 failed or was not lazy:\n" + wire1);
		final run1 = runCommand("node", [jsOut]);
		require(run1.code == 0
			&& StringTools.trim(run1.stdout) == "100|first|null", "server lazy request 1 output mismatch: " + run1.stdout + run1.stderr);

		// Request 2 (warm cache): changed defines must NOT leak request 1 values AND must reuse cached ParsedModule.
		final req2 = serverDispatch(serverCache, baseArgs.concat([
			"-D",
			"utest_timeout=250",
			"-D",
			"utest-teamcity-root=second",
			"-D",
			"EXTRA_LAZY=yes"
		]));
		final wire2 = wireOf(req2);
		require(!req2.isError, "server lazy request 2 failed:\n" + wire2);
		require(reportInt(wire2, "hxhx_server_report.source_misses") == 0, "server lazy request 2 must hit all sources:\n" + wire2);
		require(reportInt(wire2, "hxhx_server_report.parser_misses") == 0 && reportInt(wire2, "hxhx_server_report.parser_hits") > 0,
			"server lazy request 2 must reuse cached ParsedModule without mutating it:\n" + wire2);
		final run2 = runCommand("node", [jsOut]);
		require(run2.code == 0 && StringTools.trim(run2.stdout) == "250|second|yes",
			"server lazy request 2 output leaked request 1 defines: " + run2.stdout + run2.stderr);

		// Request 3 (defines absent): proves full isolation back to null.
		final req3 = serverDispatch(serverCache, baseArgs);
		final wire3 = wireOf(req3);
		require(!req3.isError, "server lazy request 3 failed:\n" + wire3);
		final run3 = runCommand("node", [jsOut]);
		require(run3.code == 0 && StringTools.trim(run3.stdout) == "null|null|null",
			"server lazy request 3 leaked earlier defines: " + run3.stdout + run3.stderr);
	}

	/**
		Scenario 6: Fail-closed negatives (`Compiler.getDefine(null)`, `macro-in-macro`, server
		unavailable project macro, failing macro, failed plugin build, `MAX_LAZY_PLUGIN_ROUNDS`),
		plus `TyperIndex.rebindExpandedModule` invariants and `TyMethodInputPublication` hook.
	**/
	static function verifyNegativesAndInvariants(root:String, stdRoot:String):Void {
		// 6a. Lazily loaded module calling `Compiler.getDefine(null)` fails cleanly with upstream message.
		final nullDir = Path.join([root, "s6_null_define", "src"]);
		ensureDirectory(Path.join([nullDir, "lazy"]));
		File.saveContent(Path.join([nullDir, "Main.hx"]), "import lazy.*;\nclass Main { static function main():Void { final b = new BadNull(); b.run(); } }\n");
		File.saveContent(Path.join([nullDir, "lazy", "BadNull.hx"]), [
			"package lazy;",
			"import haxe.macro.Compiler;",
			"class BadNull {",
			"\tpublic function new() {}",
			"\tpublic function run():Null<String> return Compiler.getDefine(null);",
			"}"
		].join("\n"));
		final nullRes = compileDirect([
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"--hxhx-out",
			Path.join([root, "s6_null_define", "out"]),
			"-cp",
			nullDir,
			"-main",
			"Main"
		]);
		final nullOut = nullRes.stdout + nullRes.stderr;
		require(nullRes.code != 0
			&& nullRes.stdout.indexOf("expr_macros_expanded=0\n") >= 0
			&& nullOut.indexOf("Uncaught exception Null Access") >= 0,
			"lazy Compiler.getDefine(null) did not fail lazily with Null Access:\n" + nullOut);

		// 6b. Lazily loaded module calling `Compiler.getDefine` in a macro compilation fails as macro-in-macro.
		final mimDir = Path.join([root, "s6_macro_in_macro", "src"]);
		ensureDirectory(Path.join([mimDir, "lazy"]));
		File.saveContent(Path.join([mimDir, "Main.hx"]),
			"import lazy.*;\nclass Main { static function main():Void { final m = new MacroCaller(); m.run(); } }\n");
		File.saveContent(Path.join([mimDir, "lazy", "MacroCaller.hx"]), [
			"package lazy;",
			"import haxe.macro.Compiler;",
			"class MacroCaller {",
			"\tpublic function new() {}",
			"\tpublic function run():Null<String> return Compiler.getDefine(\"ANY\");",
			"}"
		].join("\n"));
		final mimRes = compileDirect([
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"--hxhx-out",
			Path.join([root, "s6_macro_in_macro", "out"]),
			"--hxhx-macro-classpath",
			mimDir,
			"-main",
			"Main"
		]);
		final mimOut = mimRes.stdout + mimRes.stderr;
		require(mimRes.code != 0
			&& mimRes.stdout.indexOf("expr_macros_expanded=0\n") >= 0
			&& mimOut.indexOf("expression macro haxe.macro.Compiler.getDefine was not executed: macro-in-macro:") >= 0,
			"lazy macro-in-macro Compiler.getDefine was not rejected lazily:\n"
			+ mimOut);

		// 6c. Lazily loaded module calling a project macro under server mode fails closed explicitly.
		final srvDir = Path.join([root, "s6_server_project", "src"]);
		ensureDirectory(Path.join([srvDir, "lazy"]));
		File.saveContent(Path.join([srvDir, "ProjMacros.hx"]),
			"import haxe.macro.Expr;\nclass ProjMacros { public static macro function val():Expr return macro 1; }\n");
		File.saveContent(Path.join([srvDir, "lazy", "LazyProj.hx"]),
			"package lazy;\nclass LazyProj { public function new() {} public function x():Int return ProjMacros.val(); }\n");
		File.saveContent(Path.join([srvDir, "Main.hx"]), "import lazy.*;\nclass Main { static function main():Void { final p = new LazyProj(); p.x(); } }\n");
		final srvRes = compileDirect([
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"--hxhx-out",
			Path.join([root, "s6_server_project", "out"]),
			"-cp",
			srvDir,
			"-main",
			"Main"
		], true);
		final srvOut = srvRes.stdout + srvRes.stderr;
		require(srvRes.code != 0
			&& srvRes.stdout.indexOf("expr_macros_expanded=0\n") >= 0
			&& srvOut.indexOf("expression macro ProjMacros.val was not executed: the compilation server does not load project macro plugins yet") >= 0,
			"lazy project macro in server request did not fail closed lazily:\n"
			+ srvOut);

		// 6d. Direct Stage3LazyExprMacroExpander negatives: failing macro, failed plugin build, and MAX_LAZY_PLUGIN_ROUNDS.
		verifyLazyExpanderFailureModes(root, stdRoot);

		// 6e. Direct TyperIndex.rebindExpandedModule validation invariants.
		verifyRebindInvariants();

		// 6f. Direct TyMethodInputPublication.finish expandDiscovered hook.
		verifyMethodInputPublicationExpandHook(root, stdRoot);
	}

	static function verifyLazyExpanderFailureModes(root:String, stdRoot:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "s6_expander_modes", "src"]);
		ensureDirectory(srcDir);
		File.saveContent(Path.join([srcDir, "ChainMacros.hx"]), [
			"import haxe.macro.Expr;",
			"class ChainMacros {",
			"\tpublic static macro function m1():Expr return macro ChainMacros.m2();",
			"\tpublic static macro function m2():Expr return macro ChainMacros.m3();",
			"\tpublic static macro function m3():Expr return macro ChainMacros.m4();",
			"\tpublic static macro function m4():Expr return macro 42;",
			"\tpublic static macro function explode():Expr return macro 0;",
			"}"
		].join("\n"));
		final callerBoom = new ResolvedModule("CallerBoom", Path.join([srcDir, "CallerBoom.hx"]),
			ParserStage.parse("class CallerBoom { public static function f():Int return ChainMacros.explode(); }", Path.join([srcDir, "CallerBoom.hx"])));
		final callerChain = new ResolvedModule("CallerChain", Path.join([srcDir, "CallerChain.hx"]),
			ParserStage.parse("class CallerChain { public static function f():Int return ChainMacros.m1(); }", Path.join([srcDir, "CallerChain.hx"])));
		final inputs = pluginInputs(srcDir, stdRoot);
		final output = new CompilationRequestOutput(true);

		// (i) Failed additive plugin build surfaces clean "the project macro plugin is unavailable: ..." error.
		{
			final index = TyperIndex.buildHeaders([callerBoom]);
			final loader = new ModuleLoader([srcDir, stdRoot], new haxe.ds.StringMap(), index);
			loader.markResolvedAlready([callerBoom]);
			final impl = new InProcMacroSession((_, _) -> throw "unused");
			final expander = new Stage3LazyExprMacroExpander(index, loader, wrapInProcSession(impl), [], [], null, inputs, output, false,
				(_, _) -> "simulated dune missing");
			var err = "";
			try {
				expander.expandBatch([callerBoom]);
			} catch (e:String) {
				err = e;
			}
			impl.close();
			require(err.indexOf("expression macro ChainMacros.explode was not executed: the project macro plugin is unavailable: simulated dune missing") >= 0,
				"failed lazy plugin build error mismatch: " + err);
		}

		// (ii) Failing macro execution inside a lazy module surfaces its failure message directly.
		{
			final index = TyperIndex.buildHeaders([callerBoom]);
			final loader = new ModuleLoader([srcDir, stdRoot], new haxe.ds.StringMap(), index);
			loader.markResolvedAlready([callerBoom]);
			final impl = new InProcMacroSession((_, _) -> {
				declarations: ["ChainMacros.explode"],
				runDeclaration: (_, _, _) -> MacroSyntaxWire.encodeFailure("boom from lazy macro"),
				close: () -> {}
			});
			final session = wrapInProcSession(impl);
			final expander = new Stage3LazyExprMacroExpander(index, loader, session, [], [], null, inputs, output, false, (missing, _) -> {
				session.loadAdditionalProjectMacroPlugin("/fake/boom.cmxs", "boom");
				return null;
			});
			var err = "";
			try {
				expander.expandBatch([callerBoom]);
			} catch (e:String) {
				err = e;
			}
			impl.close();
			require(err.indexOf("the macro failed: boom from lazy macro") >= 0, "failing lazy macro error mismatch: " + err);
		}

		// (iii) Exceeding MAX_LAZY_PLUGIN_ROUNDS (3) fails closed explicitly.
		{
			final pos:Position = {file: "ChainMacros.hx", min: 0, max: 0};
			function callChain(nextName:String):String {
				final expr:Expr = {
					expr: ECall({expr: EField({expr: EConst(CIdent("ChainMacros")), pos: pos}, nextName), pos: pos}, []),
					pos: pos
				};
				return MacroSyntaxWire.encodeResult(expr);
			}
			final index = TyperIndex.buildHeaders([callerChain]);
			final loader = new ModuleLoader([srcDir, stdRoot], new haxe.ds.StringMap(), index);
			loader.markResolvedAlready([callerChain]);
			final impl = new InProcMacroSession((_, pluginId:String) -> {
				final decl = "ChainMacros." + pluginId;
				final nextMethod = pluginId == "m1" ? "m2" : (pluginId == "m2" ? "m3" : "m4");
				final client:ProjectMacroPluginSessionClient = {
					declarations: [decl],
					runDeclaration: (_, _, _) -> callChain(nextMethod),
					close: () -> {}
				};
				return client;
			});
			final session = wrapInProcSession(impl);
			final expander = new Stage3LazyExprMacroExpander(index, loader, session, [], [], null, inputs, output, false, (missing, _) -> {
				final shortName = missing[0].split(".").pop();
				session.loadAdditionalProjectMacroPlugin("/fake/" + shortName + ".cmxs", shortName);
				return null;
			});
			var err = "";
			try {
				expander.expandBatch([callerChain]);
			} catch (e:String) {
				err = e;
			}
			impl.close();
			require(err.indexOf("after 3 lazy plugin rounds, no loaded plugin provides ChainMacros.m4") >= 0,
				"expected MAX_LAZY_PLUGIN_ROUNDS failure, got: " + err);
		}
	}

	static function expectThrow(action:Void->Void, expectedFragment:String, label:String):Void {
		var message = "";
		try {
			action();
		} catch (e:String) {
			message = e;
		}
		require(message.indexOf(expectedFragment) >= 0, label
			+ ": expected error containing `"
			+ expectedFragment
			+ "`, got `"
			+ message
			+ "`");
	}

	static function verifyRebindInvariants():Void {
		final m1 = new ResolvedModule("pack.Sample", "pack/Sample.hx",
			ParserStage.parse("package pack; class Sample { public static var x = 1; public static function f():Int return 1; }", "pack/Sample.hx"));
		final index = TyperIndex.build([m1]);
		final origCls = HxModuleDecl.getClasses(ResolvedModule.getParsed(m1).getDecl())[0];
		final origInfo = index.getForSourceClass(origCls);
		require(origInfo != null, "Sample should be indexed");
		final origFn = HxClassDecl.getFunctions(origCls)[0];
		final origDecl = origInfo.declarationForSource(origFn);
		require(origDecl != null, "Sample.f should be indexed");
		final revBefore = index.getInferenceRevision();

		// Valid rebind preserves exact TyNominalInfo, TyDeclarationInfo, TyDeclarationId, and TyFunSig.
		final m1Expanded = new ResolvedModule("pack.Sample", "pack/Sample.hx",
			ParserStage.parse("package pack; class Sample { public static var x = 2; public static function f():Int return 2; }", "pack/Sample.hx"));
		index.rebindExpandedModule(m1, m1Expanded);
		final newCls = HxModuleDecl.getClasses(ResolvedModule.getParsed(m1Expanded).getDecl())[0];
		final newFn = HxClassDecl.getFunctions(newCls)[0];
		require(index.getRegisteredModule("pack.Sample") == m1Expanded, "registeredModules did not update");
		require(index.getForSourceClass(newCls) == origInfo, "bySourceClass did not preserve TyNominalInfo identity");
		require(origInfo.declarationForSource(newFn) == origDecl, "declarationForSource did not rebind to new HxFunctionDecl");
		require(origDecl.getSourceDeclaration() == newFn, "TyDeclarationInfo.getSourceDeclaration did not update");
		require(index.getInferenceRevision() > revBefore, "rebindExpandedModule must advance inference revision when AST changes");

		// Invalid rebinds fail closed without mutating the registered module.
		final wrongFile = new ResolvedModule("pack.Sample", "pack/Other.hx",
			ParserStage.parse("package pack; class Sample { public static var x = 2; public static function f():Int return 2; }", "pack/Other.hx"));
		expectThrow(() -> index.rebindExpandedModule(m1Expanded, wrongFile), "different file path", "wrong file path");

		final wrongClassCount = new ResolvedModule("pack.Sample", "pack/Sample.hx",
			ParserStage.parse("package pack; class Sample { public static var x = 2; public static function f():Int return 2; } class Extra {}",
				"pack/Sample.hx"));
		expectThrow(() -> index.rebindExpandedModule(m1Expanded, wrongClassCount), "changed class count", "wrong class count");

		final wrongFnName = new ResolvedModule("pack.Sample", "pack/Sample.hx",
			ParserStage.parse("package pack; class Sample { public static var x = 2; public static function g():Int return 2; }", "pack/Sample.hx"));
		expectThrow(() -> index.rebindExpandedModule(m1Expanded, wrongFnName), "mismatched function", "wrong function name");

		final wrongFnStatic = new ResolvedModule("pack.Sample", "pack/Sample.hx",
			ParserStage.parse("package pack; class Sample { public static var x = 2; public function f():Int return 2; }", "pack/Sample.hx"));
		expectThrow(() -> index.rebindExpandedModule(m1Expanded, wrongFnStatic), "mismatched function", "wrong staticness");

		final wrongFieldName = new ResolvedModule("pack.Sample", "pack/Sample.hx",
			ParserStage.parse("package pack; class Sample { public static var y = 2; public static function f():Int return 2; }", "pack/Sample.hx"));
		expectThrow(() -> index.rebindExpandedModule(m1Expanded, wrongFieldName), "mismatched field name", "wrong field name");

		expectThrow(() -> index.rebindExpandedModule(m1, m1Expanded), "not currently registered", "stale oldModule");
		expectThrow(() -> origDecl.rebindSourceDeclaration(null), "cannot rebind null source declaration", "null sourceDeclaration");
		require(index.getRegisteredModule("pack.Sample") == m1Expanded, "failed rebinds must leave registered module untouched");
	}

	static function verifyMethodInputPublicationExpandHook(root:String, stdRoot:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "s6_publication_hook", "src"]);
		ensureDirectory(Path.join([srcDir, "lazy"]));
		File.saveContent(Path.join([srcDir, "lazy", "LateDep.hx"]), [
			"package lazy;",
			"import haxe.macro.Compiler;",
			"class LateDep {",
			"\tpublic static function read():Null<String> return Compiler.getDefine(\"LATE_KEY\");",
			"}"
		].join("\n"));
		final mainFile = Path.join([srcDir, "Main.hx"]);
		final mainMod = new ResolvedModule("Main", mainFile,
			ParserStage.parse("import lazy.*; class Main { static function main():Void { final v = LateDep.read(); } }", mainFile));
		final defines = new haxe.ds.StringMap<String>();
		defines.set("LATE_KEY", "late_ok");
		MacroState.setCompilationDefines(defines);
		final index = TyperIndex.buildHeaders([mainMod]);
		final loader = new ModuleLoader([srcDir, stdRoot], defines, index, null, false);
		loader.markResolvedAlready([mainMod]);
		final typedMain = TyperStage.typeResolvedModule(mainMod, index, loader, true);
		// Intentionally do NOT drain loader before TyMethodInputPublication.finish so finish() itself discovers LateDep!
		final impl = new InProcMacroSession();
		final lazyExpander = new Stage3LazyExprMacroExpander(index, loader, wrapInProcSession(impl), [], [], null, pluginInputs(srcDir, stdRoot),
			new CompilationRequestOutput(true), false);
		var expandedHookBatches = 0;
		var expandedLateDep = false;
		final finished = TyMethodInputPublication.finish({
			modules: [typedMain],
			index: index,
			loader: loader,
			expandDiscovered: modules -> {
				expandedHookBatches++;
				for (m in modules)
					if (ResolvedModule.getModulePath(m) == "lazy.LateDep")
						expandedLateDep = true;
				return lazyExpander.expandBatch(modules);
			}
		});
		impl.close();
		require(expandedHookBatches >= 1 && expandedLateDep,
			"expected TyMethodInputPublication.finish to expand lazy.LateDep via expandDiscovered, batches=" + expandedHookBatches);
		require(lazyExpander.getTotalExpandedCount() == 1,
			"expected LateDep Compiler.getDefine to expand via finish(), got " + lazyExpander.getTotalExpandedCount());
		require(finished.length >= 2, "expected LateDep to be typed in TyMethodInputPublication.finish");
	}

	static function main():Void {
		final root = Path.normalize(".tmp/m14_stage3_lazy_module_expr_macro_" + Std.string(Date.now().getTime()));
		deleteRecursive(root);
		ensureDirectory(root);
		final stdRoot = standardLibraryRoot();
		var failure:Null<String> = null;
		try {
			verifyLazyStdlibCompilerGetDefine(root);
			verifyLazyAlreadyBuiltProjectMacro(root, stdRoot);
			verifyLazyBrandNewProjectMacroAndHookPreservation(root, stdRoot);
			verifyLazyContextDefineModule(root, stdRoot);
			verifyServerLazyDefineIsolation(root);
			verifyNegativesAndInvariants(root, stdRoot);
			MacroState.reset();
		} catch (e:String) {
			failure = e;
		} catch (e:haxe.Exception) {
			failure = e.message;
		}
		deleteRecursive(root);
		if (failure != null)
			throw failure;
		Sys.println("M14_STAGE3_LAZY_MODULE_EXPR_MACRO:PASS");
	}
}
