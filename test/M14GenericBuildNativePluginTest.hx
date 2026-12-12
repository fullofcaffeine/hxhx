import haxe.ds.StringMap;
import haxe.io.Bytes;
import haxe.io.Path;
import hxhx.CompilationRequestContext;
import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3BuildMacroPlugins;
import hxhx.Stage3GenericBuildRunner;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.Stage3SetupSupport;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.ProjectMacroPluginCache.ProjectMacroPluginOutcome;
import hxhx.macro.ProjectMacroPluginCache.ProjectMacroPluginRequest;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginSessionClient;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

/**
	End-to-end native `.cmxs` plugin test for `@:genericBuild` (Gate 1 Lite Runtime Batch 3B).

	Compiles real Haxe `@:genericBuild` macro classes through `M14ProjectMacroPluginTestCompiler` +
	`dune` + `ocamlopt` into a real native OCaml `.cmxs` plugin, loads it with `Dynlink.loadfile`,
	and exercises every `@:genericBuild` trigger site and contract against `Stage3GenericBuildRunner`,
	`TyperStage`, and `EmitterStage`:
	1. Typedef RHS `@:genericBuild` defining modules with `TDField` module-level static functions
	   via both `Context.defineModule` and `Context.defineType` (non-`macro` private static).
	2. Type-hint `@:genericBuild` returning `ComplexType` AND returning `null` (monomorph inference
	   from RHS), plus `ENew` `@:genericBuild` with `<Rest>`, `Context.getCallArguments()`,
	   `Context.typeof(...)` resolving active local variables, `Context.getBuildFields()`, nested
	   `new MyTuple(new MyTuple(...), ...)`, and `Context.defineType(...)`.
	3. Class-value expression reads (`var s = C; s.fromCharCode(65)`, `C.fromCharCode(66)`,
	   `var d = C3;`) and `cast("foo", C2<Dynamic>)`.
	4. `<Rest>` / `<Const>` / `ConstExpr` literal type arguments (`ConstResult<"String_Int_Float">`).
	5. Redundant owner path (`PathNormMacro.PathNormMacro.build`), secondary class
	   (`PathNormMacro.PathNormSub.build`), and private non-`macro` static callbacks.
	6. Stage3 OCaml code generation, `dune build`, and native binary execution proving generated
	   `TDField` module statics and `@:genericBuild` tuple classes execute with exact runtime output.
**/
class M14GenericBuildNativePluginTest {
	static function require(condition:Bool, label:String):Void {
		if (!condition)
			throw "M14GenericBuildNativePluginTest failed: " + label;
	}

	static function requireEqual<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw "M14GenericBuildNativePluginTest failed ("
				+ label
				+ "): expected `"
				+ Std.string(expected)
				+ "`, got `"
				+ Std.string(actual)
				+ "`";
	}

	static function main():Void {
		final repo = Path.normalize(Sys.getCwd());
		final root = Path.normalize(".tmp/m14-generic-build-native-" + Std.string(Std.int(haxe.Timer.stamp() * 1000.0)));
		final srcDir = Path.join([root, "src"]);
		final gbDir = Path.join([srcDir, "gbtest"]);
		final cacheRoot = Path.join([root, "cache"]);
		final runnerDir = Path.join([root, "runner"]);
		final targetOutDir = Path.join([root, "target_out"]);
		ensureDirectory(gbDir);
		ensureDirectory(cacheRoot);
		ensureDirectory(runnerDir);
		ensureDirectory(targetOutDir);

		try {
			runSuite(repo, srcDir, gbDir, cacheRoot, runnerDir, targetOutDir);
		} catch (error:haxe.Exception) {
			deleteDirRec(root);
			throw error;
		} catch (error:String) {
			deleteDirRec(root);
			throw error;
		}
		deleteDirRec(root);
		Sys.println("M14_GENERIC_BUILD_NATIVE_PLUGIN:PASS");
	}

	static function runSuite(repo:String, srcDir:String, gbDir:String, cacheRoot:String, runnerDir:String, targetOutDir:String):Void {
		MacroState.reset();
		final stdRoot = Stage1Args.inferStdRootForCwd(repo);
		require(stdRoot != null && stdRoot.length > 0, "locate Haxe standard library root");
		final absSrc = FileSystem.absolutePath(srcDir);
		final absCache = FileSystem.absolutePath(cacheRoot);
		final ocamlVer = runSimple("ocamlopt", ["-version"]);

		// 1. Author real clean-room @:genericBuild macro classes.
		writeMacroSources(gbDir);
		// 2. Author consumer modules exercising all 3 trigger sites + runtime main.
		writeConsumerSources(gbDir);

		final allGenericBuildDecls = [
			"gbtest.ClassValMacro.getDynType",
			"gbtest.ClassValMacro.getStringType",
			"gbtest.ClassValMacro.getType",
			"gbtest.ConstRestMacro.build",
			"gbtest.PathNormMacro.PathNormSub.build",
			"gbtest.PathNormMacro.build",
			"gbtest.StaticsDefMacro.build",
			"gbtest.TupleMacro.buildTuple"
		];

		final inputs:Stage3ProjectMacroPluginInputs = {
			macroClassPaths: [absSrc],
			classPaths: [absSrc, stdRoot],
			defines: [],
			cwd: repo,
			cacheRoot: absCache,
			standardRoot: stdRoot
		};

		final haxeBin = {
			final local = Path.join([repo, "node_modules", ".bin", "haxe"]);
			FileSystem.exists(local) ? local : "haxe";
		};
		final requestBuilder = (declarations:Array<String>, cfg:Stage3ProjectMacroPluginInputs, _out:Null<hxhx.CompilationRequestOutput>) -> {
			final req:ProjectMacroPluginRequest = {
				declarations: [],
				genericBuildDeclarations: declarations,
				hookRunner: true,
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
				compilerIdentity: "m14-generic-build-native-plugin",
				ocamlVersion: ocamlVer,
				compiler: {
					program: haxeBin,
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
				},
				dune: "dune",
				ocamlopt: "ocamlopt",
				artifactKind: "native",
				lockTimeoutSeconds: 300,
				buildTimeoutSeconds: 1200,
				progress: _ -> {}
			};
			return req;
		};

		var runnerExe:Null<String> = null;
		final starter = (artifactPath:String, pluginId:String) -> {
			if (runnerExe == null)
				runnerExe = buildNativePluginRunner(artifactPath, runnerDir);
			return startNativePluginClient(runnerExe, artifactPath, pluginId);
		};

		final impl = new InProcMacroSession(starter);
		final session:MacroRuntimeSession = {
			run: impl.run,
			runHook: impl.runHook,
			runTypeNotFoundHook: impl.runTypeNotFoundHook,
			expandExpr: impl.expandExpr,
			expandSelected: impl.expandSelected,
			loadProjectMacroPlugin: impl.loadNativeModule,
			loadInitMacroPlugin: impl.loadInitNativeModule,
			runInitDeclaration: impl.runInitDeclaration,
			loadBuildMacroPlugin: impl.loadBuildNativeModule,
			runBuildDeclaration: impl.runBuildDeclaration,
			runGenericBuildDeclaration: impl.runGenericBuildDeclaration,
			close: impl.close
		};

		try {
			// Compile real native .cmxs plugin (cold build), then verify warm cache hit reuse.
			final cold = Stage3BuildMacroPlugins.ensureAndLoadGenericBuild(allGenericBuildDecls, session, MacroRuntimeMode.INPROC, false, false, inputs, null,
				true, requestBuilder);
			require(cold.error == null, "cold native genericBuild plugin build failed: " + Std.string(cold.error));
			require(cold.outcome != null && cold.outcome.match(Built(_)), "first native build is Built");
			final warm = Stage3BuildMacroPlugins.ensureAndLoadGenericBuild(allGenericBuildDecls, session, MacroRuntimeMode.INPROC, false, false, inputs, null,
				true, requestBuilder);
			require(warm.error == null, "warm native genericBuild plugin load failed: " + Std.string(warm.error));
			require(warm.outcome != null && warm.outcome.match(Reused), "second native load is Reused");
			Sys.println("GENERIC_BUILD_CMXS_BUILT_AND_REUSED:PASS");

			// Wire Stage3GenericBuildRunner onto real TyperIndex + ModuleLoader.
			final runner = new Stage3GenericBuildRunner({
				runtimeMode: MacroRuntimeMode.INPROC,
				typeOnly: false,
				isServerRequest: false,
				isMacroCompilation: false,
				macroContext: MacroCompilationContext.standardMacroModulesOnly(),
				requestContext: CompilationRequestContext.direct(),
				pluginInputs: inputs,
				ensureSession: () -> session,
				ensureGenericBuildDeclarations: (missing, _sess) -> {
					for (decl in missing)
						if (!impl.hasBuildDeclaration(decl))
							return "missing preloaded genericBuild declaration: " + decl;
					return null;
				}
			});

			final classPaths = Stage3SetupSupport.projectClassPaths({
				explicitPaths: [absSrc],
				libraries: [],
				cwd: repo,
				standardRoot: stdRoot,
				targetDefine: "ocaml"
			});
			final defines = Stage3SetupSupport.buildDefinesMap([], "ocaml", "ocaml-stage3");
			MacroState.setCompilationDefines(defines);

			// Suite A: Full strict typing of ALL 5 consumer patterns (including var s = C and var d = C3).
			final typingRoots = [
				"gbtest.StaticsConsumer",
				"gbtest.TupleConsumer",
				"gbtest.ClassValConsumer",
				"gbtest.ConstRestConsumer",
				"gbtest.PathNormConsumer"
			];
			final resolvedAll = ResolverStage.parseProjectRoots(classPaths, typingRoots, defines, null, MacroCompilationContext.standardMacroModulesOnly());
			final indexAll = TyperIndex.buildHeaders(resolvedAll);
			final loaderAll = new ModuleLoader(classPaths, defines, indexAll, null, false, null, null, MacroCompilationContext.standardMacroModulesOnly(),
				null);
			runner.bindToIndex(indexAll, loaderAll);
			loaderAll.markResolvedAlready(resolvedAll);

			final toType = resolvedAll.copy();
			final typedByPath = new StringMap<TypedModule>();
			var cursor = 0;
			while (cursor < toType.length) {
				final mod = toType[cursor++];
				final typed = TyperStage.typeResolvedModule(mod, indexAll, loaderAll, true);
				typedByPath.set(ResolvedModule.getModulePath(mod), typed);
				for (extra in loaderAll.drainNewModules())
					toType.push(extra);
			}

			// Verify TDField modules were defined, registered, and typed cleanly.
			require(indexAll.getByFullName("mstatics.Funcs") != null, "mstatics.Funcs defined by typedef RHS @:genericBuild");
			require(indexAll.getByFullName("mstatics.FuncC") != null, "mstatics.FuncC defined by typedef RHS @:genericBuild");
			require(indexAll.getByFullName("gbtest.MyTuple_2") != null, "gbtest.MyTuple_2 defined by ENew @:genericBuild");

			// Verify exact inferred local types across all consumer functions!
			final classValTyped = typedByPath.get("gbtest.ClassValConsumer");
			require(classValTyped != null, "ClassValConsumer typed");
			final classValLocals = localTypesOf(classValTyped, "ClassValConsumer", "testAll");
			requireEqual(classValLocals.get("s"), "Class<gbtest.ClassValConsumer.NotString>", "var s = C type");
			requireEqual(classValLocals.get("ch"), "String", "s.fromCharCode(65) type");
			requireEqual(classValLocals.get("s2"), "String", "cast('foo', C2<Dynamic>) type");
			requireEqual(classValLocals.get("d"), "Abstract<Dynamic>", "var d = C3 type");
			requireEqual(classValLocals.get("dynVar"), "Dynamic", "var dynVar:DynNoParam type");

			final constTyped = typedByPath.get("gbtest.ConstRestConsumer");
			require(constTyped != null, "ConstRestConsumer typed");
			final constLocals = localTypesOf(constTyped, "ConstRestConsumer", "testAll");
			requireEqual(constLocals.get("r0"), constLocals.get("e0"), "GenericBuild == ConstResult<\"\">");
			requireEqual(constLocals.get("r1"), constLocals.get("e1"), "GenericBuild<String> == ConstResult<\"String\">");
			requireEqual(constLocals.get("r3"), constLocals.get("e3"), "GenericBuild<String, Int, Float> == ConstResult<\"String_Int_Float\">");
			requireEqual(constLocals.get("r3"), "gbtest.ConstRestMacro.ConstResult<\"String_Int_Float\">", "ConstExpr canonical display");

			final pathNormTyped = typedByPath.get("gbtest.PathNormConsumer");
			require(pathNormTyped != null, "PathNormConsumer typed");
			final pathLocals = localTypesOf(pathNormTyped, "PathNormConsumer", "run");
			requireEqual(pathLocals.get("a"), "String", "PathNormMacro.build -> String");
			requireEqual(pathLocals.get("b"), "String", "PathNormMacro.PathNormMacro.build -> String");
			requireEqual(pathLocals.get("c"), "Int", "PathNormMacro.PathNormSub.build -> Int");

			final tupleTyped = typedByPath.get("gbtest.TupleConsumer");
			require(tupleTyped != null, "TupleConsumer typed");
			final tupleLocals = localTypesOf(tupleTyped, "TupleConsumer", "run");
			requireEqual(tupleLocals.get("t1"), "gbtest.MyTuple_2<String,Int>", "new MyTuple<String, Int>");
			requireEqual(tupleLocals.get("t2"), "gbtest.MyTuple_2<String,Int>", "new MyTuple(localStr, localInt)");
			requireEqual(tupleLocals.get("t3"), "gbtest.MyTuple_2<String,Int>", "var t3:MyTuple = new MyTuple(...) monomorph inference");
			requireEqual(tupleLocals.get("t4"), "gbtest.MyTuple_2<gbtest.MyTuple_2<String,Int>,Int>", "nested new MyTuple(new MyTuple(...), ...)");
			requireEqual(tupleLocals.get("t5"), "gbtest.MyTuple_2<String,gbtest.MyTuple_2<String,Int>>",
				"nested new MyTuple(\"outer\", new MyTuple(\"inner\", 7)) preserves outer Ref handles");
			Sys.println("GENERIC_BUILD_TYPING_ALL_SCENARIOS:PASS");

			// Suite B: Emit Stage3 OCaml executable for RuntimeMain, dune build, and execute natively!
			final runtimeResolved = ResolverStage.parseProjectRoots(classPaths, ["gbtest.RuntimeMain"], defines, null,
				MacroCompilationContext.standardMacroModulesOnly());
			final rtIndex = TyperIndex.buildHeaders(runtimeResolved);
			final rtLoader = new ModuleLoader(classPaths, defines, rtIndex, null, true, null, null, MacroCompilationContext.standardMacroModulesOnly(), null);
			runner.bindToIndex(rtIndex, rtLoader);
			rtLoader.markResolvedAlready(runtimeResolved);

			final rtQueue = runtimeResolved.copy();
			final rtTyped = new Array<TypedModule>();
			var rtCursor = 0;
			while (rtCursor < rtQueue.length) {
				final mod = rtQueue[rtCursor++];
				rtTyped.push(TyperStage.typeResolvedModule(mod, rtIndex, rtLoader, true));
				for (extra in rtLoader.drainNewModules())
					rtQueue.push(extra);
			}
			final sealedRt = TyMethodInputPublication.finish({
				modules: rtTyped,
				index: rtIndex,
				loader: rtLoader
			});
			final loweredRt = TypedAbstractOperatorLowering.lowerModules(sealedRt, rtIndex, backend.ocaml.Stage3OcamlNativeCallPolicy.retain);
			// `EmitterStage.emitToDir` emits the entrypoint `let () = main ()` for `typedModules[0]`.
			final orderedRt = new Array<TypedModule>();
			for (tm in loweredRt)
				if (tm.getSourceOrigin().sourceModulePath == "gbtest.RuntimeMain")
					orderedRt.push(tm);
			for (tm in loweredRt)
				if (tm.getSourceOrigin().sourceModulePath != "gbtest.RuntimeMain")
					orderedRt.push(tm);
			final program = MacroStage.expandProgram(orderedRt, []);
			final exePath = EmitterStage.emitToDir(program, targetOutDir, true);
			final stdout = runSimple(exePath, []);
			final expectedStdout = [
				"STATICS=129",
				"TUPLE=foo:12|local:34|mono:56|inner:7:8|outer:inner:7",
				"CLASSVAL=B|FOO",
				"PATHNORM=hi|redundant|7"
			].join("\n");
			requireEqual(stdout, expectedStdout, "native Stage3 OCaml executable output");
			Sys.println("GENERIC_BUILD_RUNTIME_EXECUTION:PASS");
		} catch (error:haxe.Exception) {
			session.close();
			throw error;
		} catch (error:String) {
			session.close();
			throw error;
		}
		session.close();
	}

	static function localTypesOf(typed:TypedModule, classShortName:String, methodName:String):StringMap<String> {
		final out = new StringMap<String>();
		for (cls in typed.getTypedClasses()) {
			if (HxClassDecl.getName(cls.getSourceDeclaration()) != classShortName)
				continue;
			for (fn in cls.getFunctions()) {
				if (HxFunctionDecl.getName(fn.getSourceDeclaration()) != methodName)
					continue;
				for (local in fn.getEnvironment().getLocals())
					out.set(local.getName(), local.getType().getCanonicalDisplay());
			}
		}
		return out;
	}

	static function writeMacroSources(gbDir:String):Void {
		// 1. StaticsDefMacro: private plain static function (no `macro` keyword) inside `#if macro`,
		//    with `@:genericBuild` extern target in target mode (matching TestModuleStaticsMacro).
		File.saveContent(Path.join([gbDir, "StaticsDefMacro.hx"]), [
			"package gbtest;",
			"#if macro",
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"",
			"class StaticsDefMacro {",
			"	static function build() {",
			"		final pos = Context.currentPos();",
			"		final emptyArgs:Array<FunctionArg> = [];",
			"		final emptyParams:Array<TypeParamDecl> = [];",
			"		final emptyFields:Array<Field> = [];",
			"		final emptyMeta:Metadata = [];",
			"		final pubAccess:Array<Access> = [APublic];",
			"		final intCt:ComplexType = TPath({pack: [], name: \"Int\", sub: null, params: []});",
			"		final ret42:Expr = {expr: EReturn({expr: EConst(CInt(\"42\", null)), pos: pos}), pos: pos};",
			"		final ret43:Expr = {expr: EReturn({expr: EConst(CInt(\"43\", null)), pos: pos}), pos: pos};",
			"		final ret44:Expr = {expr: EReturn({expr: EConst(CInt(\"44\", null)), pos: pos}), pos: pos};",
			"		final tdA:TypeDefinition = {",
			"			pack: [\"mstatics\"],",
			"			name: \"funcA\",",
			"			pos: pos,",
			"			meta: emptyMeta,",
			"			params: emptyParams,",
			"			isExtern: false,",
			"			kind: TDField(FFun({args: emptyArgs, ret: intCt, expr: ret42, params: emptyParams}), pubAccess),",
			"			fields: emptyFields",
			"		};",
			"		final tdB:TypeDefinition = {",
			"			pack: [\"mstatics\"],",
			"			name: \"funcB\",",
			"			pos: pos,",
			"			meta: emptyMeta,",
			"			params: emptyParams,",
			"			isExtern: false,",
			"			kind: TDField(FFun({args: emptyArgs, ret: intCt, expr: ret43, params: emptyParams}), pubAccess),",
			"			fields: emptyFields",
			"		};",
			"		Context.defineModule(\"mstatics.Funcs\", [tdA, tdB]);",
			"		final tdC:TypeDefinition = {",
			"			pack: [\"mstatics\"],",
			"			name: \"FuncC\",",
			"			pos: pos,",
			"			meta: emptyMeta,",
			"			params: emptyParams,",
			"			isExtern: false,",
			"			kind: TDField(FFun({args: emptyArgs, ret: intCt, expr: ret44, params: emptyParams}), pubAccess),",
			"			fields: emptyFields",
			"		};",
			"		Context.defineType(tdC);",
			"		return macro :Void;",
			"	}",
			"}",
			"#else",
			"@:genericBuild(gbtest.StaticsDefMacro.build())",
			"extern class StaticsDefMacro<T> {}",
			"#end"
		].join("\n"));

		// 2. TupleMacro: <Rest> + Context.getCallArguments() + Context.typeof() + Context.getBuildFields() + Context.defineType() + null monomorph return.
		File.saveContent(Path.join([gbDir, "TupleMacro.hx"]), [
			"package gbtest;",
			"import haxe.ds.IntMap;",
			"import haxe.macro.Context;",
			"import haxe.macro.Type;",
			"import haxe.macro.Expr;",
			"import haxe.macro.TypeTools;",
			"",
			"class TupleMacro {",
			"	static final tupleMap = new IntMap<TypePath>();",
			"",
			"	macro static public function buildTuple():ComplexType {",
			"		return switch Context.getLocalType() {",
			"			case TInst(c, args):",
			"				var resolvedArgs = args;",
			"				var arity = resolvedArgs.length;",
			"				if (arity == 0) {",
			"					final el = Context.getCallArguments();",
			"					if (el != null && el.length > 0) {",
			"						resolvedArgs = [for (e in el) Context.typeof(e)];",
			"						arity = resolvedArgs.length;",
			"					} else {",
			"						return null;",
			"					}",
			"				}",
			"				if (!tupleMap.exists(arity)) {",
			"					tupleMap.set(arity, defineTupleType(c.get(), Context.getBuildFields(), arity));",
			"				}",
			"				final base = tupleMap.get(arity);",
			"				final params:Array<TypeParam> = [];",
			"				for (t in resolvedArgs) {",
			"					final ct = switch t {",
			"						case TInst(clsRef, _):",
			"							switch clsRef.get().kind {",
			"								case KExpr(e): TypeTools.toComplexType(Context.typeof(e));",
			"								case _: TypeTools.toComplexType(t);",
			"							}",
			"						case _:",
			"							TypeTools.toComplexType(t);",
			"					};",
			"					params.push(TPType(ct));",
			"				}",
			"				TPath({pack: base.pack, name: base.name, sub: base.sub, params: params});",
			"			case _:",
			"				Context.error(\"Class expected\", Context.currentPos());",
			"				null;",
			"		};",
			"	}",
			"",
			"	static function defineTupleType(c:ClassType, buildFields:Array<Field>, arity:Int):TypePath {",
			"		final pos = c.pos;",
			"		final typeParams:Array<TypeParamDecl> = [];",
			"		final fields:Array<Field> = [];",
			"		if (buildFields != null)",
			"			for (existing in buildFields)",
			"				fields.push(existing);",
			"		final ctorArgs:Array<FunctionArg> = [];",
			"		final ctorBody:Array<Expr> = [];",
			"		final emptyMeta:Metadata = [];",
			"		final emptyTypeParams:Array<TypeParamDecl> = [];",
			"		final emptyConstraints:Array<ComplexType> = [];",
			"		final emptyParams:Array<TypeParam> = [];",
			"		for (i in 0...arity) {",
			"			final fieldName = \"v\" + Std.string(i);",
			"			final paramName = \"T\" + Std.string(i);",
			"			final paramCt:ComplexType = TPath({pack: [], name: paramName, sub: null, params: emptyParams});",
			"			typeParams.push({name: paramName, constraints: emptyConstraints, params: emptyTypeParams, meta: emptyMeta});",
			"			final pubAccess:Array<Access> = [APublic];",
			"			fields.push({name: fieldName, doc: null, access: pubAccess, kind: FieldType.FVar(paramCt, null), pos: pos, meta: emptyMeta});",
			"			ctorArgs.push({name: fieldName, type: paramCt, opt: false, value: null, meta: emptyMeta});",
			"			final lhs:Expr = {expr: EField({expr: EConst(CIdent(\"this\")), pos: pos}, fieldName), pos: pos};",
			"			final rhs:Expr = {expr: EConst(CIdent(fieldName)), pos: pos};",
			"			ctorBody.push({expr: EBinop(OpAssign, lhs, rhs), pos: pos});",
			"		}",
			"		final ctorAccess:Array<Access> = [APublic];",
			"		fields.push({",
			"			name: \"new\",",
			"			doc: null,",
			"			access: ctorAccess,",
			"			kind: FFun({args: ctorArgs, ret: null, expr: {expr: EBlock(ctorBody), pos: pos}, params: emptyTypeParams}),",
			"			pos: pos,",
			"			meta: emptyMeta",
			"		});",
			"		final name = c.name + \"_\" + Std.string(arity);",
			"		Context.defineType({",
			"			pack: c.pack,",
			"			name: name,",
			"			pos: pos,",
			"			meta: emptyMeta,",
			"			params: typeParams,",
			"			isExtern: false,",
			"			kind: TDClass(null, [], false, false, false),",
			"			fields: fields",
			"		});",
			"		return {pack: c.pack, name: name, sub: null, params: emptyParams};",
			"	}",
			"}"
		].join("\n"));

		// 3. ClassValMacro: plain non-macro static functions returning NotString, String, Dynamic.
		File.saveContent(Path.join([gbDir, "ClassValMacro.hx"]), [
			"package gbtest;",
			"class ClassValMacro {",
			"	static public function getType() {",
			"		return macro :NotString;",
			"	}",
			"	static public function getStringType() {",
			"		return macro :String;",
			"	}",
			"	static public function getDynType() {",
			"		return macro :Dynamic;",
			"	}",
			"}"
		].join("\n"));

		// 4. ConstRestMacro: <Rest> + <Const> + TPExpr string literal.
		File.saveContent(Path.join([gbDir, "ConstRestMacro.hx"]), [
			"package gbtest;",
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"import haxe.macro.TypeTools;",
			"",
			"class ConstResult<Const> {}",
			"",
			"class ConstRestMacro {",
			"	macro static public function build():ComplexType {",
			"		final parts:Array<String> = switch Context.getLocalType() {",
			"			case TInst(_, params): [for (t in params) TypeTools.toString(t)];",
			"			case _: throw \"expected TInst\";",
			"		};",
			"		final joined = parts.join(\"_\");",
			"		final pos = Context.currentPos();",
			"		final lit:Expr = {expr: EConst(CString(joined, DoubleQuotes)), pos: pos};",
			"		final typeParams:Array<TypeParam> = [TPExpr(lit)];",
			"		return TPath({pack: [\"gbtest\"], name: \"ConstRestMacro\", sub: \"ConstResult\", params: typeParams});",
			"	}",
			"}"
		].join("\n"));

		// 5. PathNormMacro: private non-macro static on primary AND secondary class.
		File.saveContent(Path.join([gbDir, "PathNormMacro.hx"]), [
			"package gbtest;",
			"class PathNormMacro {",
			"	static function build() {",
			"		return macro :String;",
			"	}",
			"}",
			"class PathNormSub {",
			"	static function build() {",
			"		return macro :Int;",
			"	}",
			"}"
		].join("\n"));
	}

	static function writeConsumerSources(gbDir:String):Void {
		File.saveContent(Path.join([gbDir, "StaticsConsumer.hx"]), [
			"package gbtest;",
			"typedef T = StaticsDefMacro<Void>;",
			"class StaticsConsumer {",
			"	public static function sum():Int {",
			"		return mstatics.Funcs.funcA() + mstatics.Funcs.funcB() + mstatics.FuncC.FuncC();",
			"	}",
			"}"
		].join("\n"));

		File.saveContent(Path.join([gbDir, "TupleConsumer.hx"]), [
			"package gbtest;",
			"@:genericBuild(gbtest.TupleMacro.buildTuple())",
			"class MyTuple<Rest> {",
			"	public function tag():String return \"ok\";",
			"}",
			"class TupleConsumer {",
			"	public static function run():String {",
			"		var t1 = new MyTuple<String, Int>(\"foo\", 12);",
			"		var label = \"local\";",
			"		var num = 34;",
			"		var t2 = new MyTuple(label, num);",
			"		var t3:MyTuple = new MyTuple(\"mono\", 56);",
			"		var t4 = new MyTuple(new MyTuple(\"inner\", 7), 8);",
			"		var t5 = new MyTuple(\"outer\", new MyTuple(\"inner\", 7));",
			"		return t1.v0 + \":\" + t1.v1 + \"|\" + t2.v0 + \":\" + t2.v1 + \"|\" + t3.v0 + \":\" + t3.v1 + \"|\" + t4.v0.v0 + \":\" + t4.v0.v1 + \":\" + t4.v1 + \"|\" + t5.v0 + \":\" + t5.v1.v0 + \":\" + t5.v1.v1;",
			"	}",
			"}"
		].join("\n"));

		File.saveContent(Path.join([gbDir, "ClassValConsumer.hx"]), [
			"package gbtest;",
			"@:genericBuild(gbtest.ClassValMacro.getType())",
			"private class C<T> {}",
			"@:genericBuild(gbtest.ClassValMacro.getStringType())",
			"private class C2<T> {}",
			"@:genericBuild(gbtest.ClassValMacro.getDynType())",
			"private class C3<T> {}",
			"@:genericBuild(gbtest.ClassValMacro.getDynType())",
			"private class DynNoParam {}",
			"private class NotString {",
			"	public static function fromCharCode(i:Int):String {",
			"		return String.fromCharCode(i);",
			"	}",
			"}",
			"class ClassValConsumer {",
			"	public static function testAll():String {",
			"		var s = C;",
			"		var ch = s.fromCharCode(65);",
			"		var s2 = cast(\"foo\", C2<Dynamic>);",
			"		var d = C3;",
			"		var dynVar:DynNoParam = null;",
			"		return ch + \"|\" + s2.toUpperCase();",
			"	}",
			"	public static function runRuntime():String {",
			"		var direct = C.fromCharCode(66);",
			"		var s2 = cast(\"foo\", C2<Dynamic>);",
			"		return direct + \"|\" + s2.toUpperCase();",
			"	}",
			"}"
		].join("\n"));

		File.saveContent(Path.join([gbDir, "ConstRestConsumer.hx"]), [
			"package gbtest;",
			"import gbtest.ConstRestMacro;",
			"@:genericBuild(gbtest.ConstRestMacro.build())",
			"private class GenericBuild<Rest> {}",
			"class ConstRestConsumer {",
			"	public static function testAll():Void {",
			"		var r0:GenericBuild = null;",
			"		var e0:ConstResult<\"\"> = r0;",
			"		var r1:GenericBuild<String> = null;",
			"		var e1:ConstResult<\"String\"> = r1;",
			"		var r3:GenericBuild<String, Int, Float> = null;",
			"		var e3:ConstResult<\"String_Int_Float\"> = r3;",
			"	}",
			"}"
		].join("\n"));

		File.saveContent(Path.join([gbDir, "PathNormConsumer.hx"]), [
			"package gbtest;",
			"@:genericBuild(gbtest.PathNormMacro.build())",
			"class PathA {}",
			"@:genericBuild(gbtest.PathNormMacro.PathNormMacro.build())",
			"class PathB {}",
			"@:genericBuild(gbtest.PathNormMacro.PathNormSub.build())",
			"class PathC {}",
			"class PathNormConsumer {",
			"	public static function run():String {",
			"		var a:PathA = \"hi\";",
			"		var b:PathB = \"redundant\";",
			"		var c:PathC = 7;",
			"		return a + \"|\" + b + \"|\" + c;",
			"	}",
			"}"
		].join("\n"));

		// RuntimeMain imports only the modules that execute natively in Stage3 OCaml
		// (ClassValConsumer.runRuntime avoids first-class runtime class values that OCaml Stage3 rejects separately).
		File.saveContent(Path.join([gbDir, "RuntimeMain.hx"]), [
			"package gbtest;",
			"@:genericBuild(gbtest.ClassValMacro.getType())",
			"private class RtC<T> {}",
			"@:genericBuild(gbtest.ClassValMacro.getStringType())",
			"private class RtC2<T> {}",
			"private class NotString {",
			"	public static function fromCharCode(i:Int):String {",
			"		return String.fromCharCode(i);",
			"	}",
			"}",
			"class RuntimeMain {",
			"	public static function main():Void {",
			"		Sys.println(\"STATICS=\" + StaticsConsumer.sum());",
			"		Sys.println(\"TUPLE=\" + TupleConsumer.run());",
			"		var s2 = cast(\"foo\", RtC2<Dynamic>);",
			"		Sys.println(\"CLASSVAL=\" + RtC.fromCharCode(66) + \"|\" + s2.toUpperCase());",
			"		Sys.println(\"PATHNORM=\" + PathNormConsumer.run());",
			"	}",
			"}"
		].join("\n"));
	}

	/** Compile a small OCaml Dynlink runner against the plugin's own `hx_runtime.cmxa` to execute the real `.cmxs`. */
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

		final runnerMl = Path.join([runnerDir, "gb_plugin_runner.ml"]);
		final runnerExe = Path.join([runnerDir, "gb_plugin_runner.exe"]);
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
			"let rec run_one prev_host =",
			"  let (_, decl) = read_exact_frame () in",
			"  let (_, payload) = read_exact_frame () in",
			"  let rec host_cb req =",
			"    write_frame \"HOST_REQ\" req;",
			"    let rec wait_res () =",
			"      let line = input_line stdin in",
			"      if line = \"RUN\" then begin",
			"        run_one host_cb;",
			"        wait_res ()",
			"      end else begin",
			"        let sp = String.index line ' ' in",
			"        let tag = String.sub line 0 sp in",
			"        let len = int_of_string (String.sub line (sp + 1) (String.length line - sp - 1)) in",
			"        let ans = really_input_string stdin len in",
			"        ignore (input_char stdin);",
			"        if tag <> \"HOST_RES\" then failwith (\"unexpected host tag: \" ^ tag);",
			"        ans",
			"      end",
			"    in",
			"    wait_res ()",
			"  in",
			"  HxHxMacroModuleHost.set_host_service host_cb;",
			"  let out = HxHxMacroModuleHost.run_declaration decl payload in",
			"  HxHxMacroModuleHost.set_host_service prev_host;",
			"  write_frame \"DONE\" out",
			"",
			"let () =",
			"  let artifact = Sys.argv.(1) in",
			"  Dynlink.loadfile artifact;",
			"  write_frame \"READY\" (HxHxMacroModuleHost.snapshot ());",
			"  let empty_host _ = \"\" in",
			"  let rec loop () =",
			"    match (try Some (input_line stdin) with End_of_file -> None) with",
			"    | None -> ()",
			"    | Some \"QUIT\" -> ()",
			"    | Some \"RUN\" ->",
			"      run_one empty_host;",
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

	static function startNativePluginClient(runnerExe:String, artifactPath:String, pluginId:String):ProjectMacroPluginSessionClient {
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

	static function ensureDirectory(path:String):Void {
		if (FileSystem.exists(path))
			return;
		final parent = Path.directory(path);
		if (parent != null && parent.length > 0 && parent != path)
			ensureDirectory(parent);
		FileSystem.createDirectory(path);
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
