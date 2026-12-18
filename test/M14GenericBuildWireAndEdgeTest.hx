import TyTypeDeclaration.TyTypeResolutionContext;
import backend.ocaml.Stage3OcamlMacroPluginEntry;
import haxe.ds.StringMap;
import haxe.io.Path;
import haxe.macro.Expr;
import hxhx.CompilationRequestContext;
import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3BuildMacroPreparationError;
import hxhx.Stage3ExprMacroPass;
import hxhx.Stage3GenericBuildRunner;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.Stage3SetupSupport;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeComplexType;
import hxhx.macro.MacroTypeHandles;
import hxhx.macro.MacroTypeServices;
import hxhx.macro.MacroTypeText;
import hxhx.macro.ProjectMacroPluginCache;
import hxhx.macro.ProjectMacroPluginCache.ProjectMacroPluginRequest;
import hxhx.macro.ProjectMacroPluginWorker;
import hxhx.macro.ProjectMacroPluginWorkerProtocol;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginSessionClient;
import hxhxmacrohost.MacroContextAbort;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;
import hxhxmacrohost.MacroTypeWire;
import sys.FileSystem;
import sys.io.File;

/**
	Unit and integration tests for `@:genericBuild` ABI, wire encoding, `ConstExpr` type
	arguments, nested `MacroTypeHandles` call scopes, caching, and fail-closed diagnostics.

	Complements `M14GenericBuildNativePluginTest` (which compiles and executes real native `.cmxs`
	plugins via `dune`/`ocamlopt`/`Dynlink.loadfile`) with fast deterministic edge-case checks.
**/
class M14GenericBuildWireAndEdgeTest {
	static function require(condition:Bool, label:String):Void {
		if (!condition)
			throw "M14GenericBuildWireAndEdgeTest failed: " + label;
	}

	static function requireEqual<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw "M14GenericBuildWireAndEdgeTest failed ("
				+ label
				+ "): expected `"
				+ Std.string(expected)
				+ "`, got `"
				+ Std.string(actual)
				+ "`";
	}

	static function main():Void {
		testWireAndInvoke();
		testPluginEntryAndCacheKey();
		testNestedMacroTypeHandles();
		testReentrantPluginWorkerProtocol();
		testConstExprParsingAndMacroTypes();
		testCachingAndFailClosedDiagnostics();
		testPluginCallScopeAndCanonicalLookup();
		testDoubleExitGuardAndPrepErrorPropagation();
		testMultiRoundSnapshotRebuildAndHardening();
		Sys.println("M14_GENERIC_BUILD_WIRE_AND_EDGE:PASS");
	}

	static function testWireAndInvoke():Void {
		final pos:Position = {file: "Test.hx", min: 0, max: 1};

		// Null ComplexType round-trips to null (monomorph request).
		final nullPayload = MacroSyntaxWire.encodeGenericBuildResult(null);
		require(StringTools.startsWith(nullPayload, MacroSyntaxWire.VERSION + "\nG"), "envelope G");
		require(MacroSyntaxWire.decodeGenericBuildResult(nullPayload) == null, "null ComplexType round-trips");

		// ComplexType with both TPType and TPExpr constant parameters round-trips.
		final ct:ComplexType = TPath({
			pack: ["pkg"],
			name: "Mod",
			sub: "Result",
			params: [
				TPType(TPath({
					pack: [],
					name: "String",
					sub: null,
					params: []
				})),
				TPExpr({expr: EConst(CString("String_Int_Float", DoubleQuotes)), pos: pos}),
				TPExpr({expr: EConst(CInt("42", null)), pos: pos}),
				TPExpr({expr: EConst(CIdent("true")), pos: pos})
			]
		});
		final encoded = MacroSyntaxWire.encodeGenericBuildResult(ct);
		final decoded = MacroSyntaxWire.decodeGenericBuildResult(encoded);
		require(decoded != null, "non-null ComplexType round-trips");
		requireEqual(MacroSyntaxImport.typeText(decoded), "pkg.Mod.Result<String,\"String_Int_Float\",42,true>", "TPExpr typeText round-trip");

		// MacroDeclarationPlugin.invokeGenericBuild: Concrete, null, arity mismatch, positioned abort.
		final argsPayload = MacroSyntaxWire.encodeArguments([]);
		final okConcrete = MacroDeclarationPlugin.invokeGenericBuild(argsPayload, 0, _ -> ct);
		require(!MacroSyntaxWire.isFailure(okConcrete), "invokeGenericBuild concrete success");
		requireEqual(MacroSyntaxImport.typeText(MacroSyntaxWire.decodeGenericBuildResult(okConcrete)), "pkg.Mod.Result<String,\"String_Int_Float\",42,true>",
			"invokeGenericBuild concrete decoded");

		final okNull = MacroDeclarationPlugin.invokeGenericBuild(argsPayload, 0, _ -> null);
		require(!MacroSyntaxWire.isFailure(okNull), "invokeGenericBuild null success");
		require(MacroSyntaxWire.decodeGenericBuildResult(okNull) == null, "invokeGenericBuild null decoded");

		final badArity = MacroDeclarationPlugin.invokeGenericBuild(argsPayload, 1, _ -> null);
		require(MacroSyntaxWire.isFailure(badArity), "invokeGenericBuild rejects arity mismatch");
		require(MacroSyntaxWire.decodeFailure(badArity).indexOf("expected 1 genericBuild macro arguments") >= 0, "arity mismatch wording");

		final aborted = MacroDeclarationPlugin.invokeGenericBuild(argsPayload, 0, _ -> throw new MacroContextAbort("boom", pos));
		require(MacroSyntaxWire.isFailure(aborted), "invokeGenericBuild encodes MacroContextAbort");
		final details = MacroSyntaxWire.decodeFailureDetails(aborted);
		requireEqual(details.message, "boom", "abort message");
		require(details.position != null && details.position.file == "Test.hx", "abort position preserved");
	}

	static function testPluginEntryAndCacheKey():Void {
		final source = [
			"package demo;",
			"import haxe.macro.Expr;",
			"class PrimaryMacro {",
			"  macro public static function withMacro():ComplexType return null;",
			"  static function privatePlain() return null;",
			"  public static function nullableRet(name:Null<String>):Null<haxe.macro.Expr.ComplexType> return null;",
			"  public static function badReturn():Int return 1;",
			"  public function nonStatic():ComplexType return null;",
			"}",
			"class SecondaryMacro {",
			"  static function subBuild() return null;",
			"}"
		].join("\n");
		final parsed = ParserStage.parse(source, "demo/PrimaryMacro.hx");
		final classes = HxModuleDecl.getClasses(parsed.getDecl());
		requireEqual(classes.length, 2, "two classes parsed");
		final primaryFns = HxClassDecl.getFunctions(classes[0]);
		final secondaryFns = HxClassDecl.getFunctions(classes[1]);

		require(Stage3OcamlMacroPluginEntry.unsupportedGenericBuildDeclarationShape("demo.PrimaryMacro.withMacro", primaryFns[0]) == null,
			"accepts macro static ComplexType");
		require(Stage3OcamlMacroPluginEntry.unsupportedGenericBuildDeclarationShape("demo.PrimaryMacro.privatePlain", primaryFns[1]) == null,
			"accepts private non-macro static with inferred return");
		require(Stage3OcamlMacroPluginEntry.unsupportedGenericBuildDeclarationShape("demo.PrimaryMacro.nullableRet", primaryFns[2]) == null,
			"accepts Null<String> param and Null<ComplexType> return");
		require(Stage3OcamlMacroPluginEntry.unsupportedGenericBuildDeclarationShape("demo.PrimaryMacro.badReturn", primaryFns[3]) != null,
			"rejects Int return type");
		require(Stage3OcamlMacroPluginEntry.unsupportedGenericBuildDeclarationShape("demo.PrimaryMacro.nonStatic", primaryFns[4]) != null,
			"rejects non-static method");
		require(Stage3OcamlMacroPluginEntry.unsupportedGenericBuildDeclarationShape("demo.PrimaryMacro.SecondaryMacro.subBuild", secondaryFns[0]) == null,
			"accepts secondary class private static");

		final owners = Stage3OcamlMacroPluginEntry.ownerTypePathsFor(null, null, false, null,
			"demo.PrimaryMacro.privatePlain,demo.PrimaryMacro.SecondaryMacro.subBuild,other.SecondMod.SubMacro.subBuild");
		requireEqual(owners.join(","), "demo.PrimaryMacro,other.SecondMod", "ownerTypePathsFor maps genericBuild primary & secondary owners to module paths");

		final typed = new TypedModule(parsed, new TyModuleEnv("demo", [], new TyClassEnv("PrimaryMacro", [])));
		final rendered = Stage3OcamlMacroPluginEntry.render("test.gb.plugin", [], [typed], tp -> StringTools.replace(tp, ".", "_"), name -> name, s -> s, [],
			false, [], [
				"demo.PrimaryMacro.withMacro",
				"demo.PrimaryMacro.privatePlain",
				"demo.PrimaryMacro.nullableRet",
				"demo.PrimaryMacro.SecondaryMacro.subBuild"
			])
			.join("\n");
		require(rendered.indexOf("invokeGenericBuild") >= 0, "uses invokeGenericBuild");
		require(rendered.indexOf("demo_PrimaryMacro.privatePlain ()") >= 0, "renders primary call");
		require(rendered.indexOf("demo_PrimaryMacro_SecondaryMacro.subBuild ()") >= 0, "renders secondary canonical OCaml module");
		require(rendered.indexOf("nullableStringArgument") >= 0, "decodes Null<String> parameter");

		// Cache key stability: omitting genericBuildDeclarations keeps existing key unchanged.
		final baseReq:ProjectMacroPluginRequest = {
			declarations: ["A.run"],
			macroClassPaths: ["/p"],
			classPaths: ["/p"],
			defines: [],
			cwd: "/",
			supportClassPath: "/sup",
			contextClassPath: "/ctx",
			runtimeSourceDirectories: [],
			cacheRoot: "/cache",
			compilerIdentity: "id",
			ocamlVersion: "5.2.0",
			compiler: {
				program: "hxhx",
				leadingArgs: []
			},
			dune: "dune",
			ocamlopt: "ocamlopt",
			artifactKind: "native",
			lockTimeoutSeconds: 10.0,
			buildTimeoutSeconds: 10.0,
			progress: _ -> {}
		};
		final withEmptyGb:ProjectMacroPluginRequest = {
			declarations: baseReq.declarations,
			genericBuildDeclarations: [],
			macroClassPaths: baseReq.macroClassPaths,
			classPaths: baseReq.classPaths,
			defines: baseReq.defines,
			cwd: baseReq.cwd,
			supportClassPath: baseReq.supportClassPath,
			contextClassPath: baseReq.contextClassPath,
			runtimeSourceDirectories: baseReq.runtimeSourceDirectories,
			cacheRoot: baseReq.cacheRoot,
			compilerIdentity: baseReq.compilerIdentity,
			ocamlVersion: baseReq.ocamlVersion,
			compiler: baseReq.compiler,
			dune: baseReq.dune,
			ocamlopt: baseReq.ocamlopt,
			artifactKind: baseReq.artifactKind,
			lockTimeoutSeconds: baseReq.lockTimeoutSeconds,
			buildTimeoutSeconds: baseReq.buildTimeoutSeconds,
			progress: baseReq.progress
		};
		final withGb:ProjectMacroPluginRequest = {
			declarations: baseReq.declarations,
			genericBuildDeclarations: ["demo.PrimaryMacro.privatePlain"],
			macroClassPaths: baseReq.macroClassPaths,
			classPaths: baseReq.classPaths,
			defines: baseReq.defines,
			cwd: baseReq.cwd,
			supportClassPath: baseReq.supportClassPath,
			contextClassPath: baseReq.contextClassPath,
			runtimeSourceDirectories: baseReq.runtimeSourceDirectories,
			cacheRoot: baseReq.cacheRoot,
			compilerIdentity: baseReq.compilerIdentity,
			ocamlVersion: baseReq.ocamlVersion,
			compiler: baseReq.compiler,
			dune: baseReq.dune,
			ocamlopt: baseReq.ocamlopt,
			artifactKind: baseReq.artifactKind,
			lockTimeoutSeconds: baseReq.lockTimeoutSeconds,
			buildTimeoutSeconds: baseReq.buildTimeoutSeconds,
			progress: baseReq.progress
		};
		requireEqual(ProjectMacroPluginCache.cacheKey(baseReq, "rt"), ProjectMacroPluginCache.cacheKey(withEmptyGb, "rt"),
			"empty genericBuildDeclarations preserves existing cacheKey");
		require(ProjectMacroPluginCache.cacheKey(baseReq, "rt") != ProjectMacroPluginCache.cacheKey(withGb, "rt"),
			"non-empty genericBuildDeclarations changes cacheKey");
		require(ProjectMacroPluginCache.registeredDeclarations(withGb).indexOf("demo.PrimaryMacro.privatePlain") >= 0,
			"registeredDeclarations includes genericBuildDeclarations");
	}

	static function testNestedMacroTypeHandles():Void {
		MacroTypeHandles.reset();
		final outerScope = MacroTypeHandles.enterCallScope();
		MacroTypeHandles.beginCall();
		final outerHandle = MacroTypeHandles.issue("const-expr:\"outer\"", ConstExpr("\"outer\""));
		require(MacroTypeHandles.get(outerHandle).match(ConstExpr("\"outer\"")), "outer handle readable before nested call");

		// Simulate a nested @:genericBuild running during Context.typeof inside an outer macro.
		final innerScope = MacroTypeHandles.enterCallScope();
		MacroTypeHandles.beginCall();
		final innerReintern = MacroTypeHandles.issue("const-expr:\"outer\"", ConstExpr("\"outer\""));
		requireEqual(innerReintern, outerHandle, "interned handle identity preserved");
		final innerOnly = MacroTypeHandles.issue("const-expr:\"inner\"", ConstExpr("\"inner\""));
		require(MacroTypeHandles.get(innerOnly).match(ConstExpr("\"inner\"")), "inner handle readable inside nested call");
		MacroTypeHandles.exitCallScope(innerScope);

		// Outer handle must STILL be valid; inner-only handle must be stale in outer scope!
		require(MacroTypeHandles.get(outerHandle).match(ConstExpr("\"outer\"")), "outer handle remains valid after nested call exits");
		var innerStale = false;
		try {
			MacroTypeHandles.get(innerOnly);
		} catch (error:String) {
			innerStale = error.indexOf("stale") >= 0;
		}
		require(innerStale, "inner-only handle is stale after nested call exits");
		MacroTypeHandles.exitCallScope(outerScope);

		// Next sequential top-level call invalidates all previous handles.
		MacroTypeHandles.beginCall();
		var outerStale = false;
		try {
			MacroTypeHandles.get(outerHandle);
		} catch (error:String) {
			outerStale = error.indexOf("stale") >= 0;
		}
		require(outerStale, "outer handle becomes stale in next top-level call");
		MacroTypeHandles.reset();
	}

	static function testReentrantPluginWorkerProtocol():Void {
		// Verify `ProjectMacroPluginWorker.serve` handles a nested `RUN` arriving while waiting
		// for `HOST_RES` (e.g. `Context.typeof(new MyTuple(...))` triggering `@:genericBuild` on
		// the same worker), restores the outer host callback, and returns both results in LIFO order.
		final transcript = [
			ProjectMacroPluginWorkerProtocol.encodeRun("M.outer", "p0"),
			ProjectMacroPluginWorkerProtocol.encodeRun("M.inner", "p1"),
			ProjectMacroPluginWorkerProtocol.encodeHostResponse("inner-ans"),
			ProjectMacroPluginWorkerProtocol.encodeHostResponse("outer-ans"),
			ProjectMacroPluginWorkerProtocol.encodeQuit()
		].join("\n") + "\n";
		final input = new haxe.io.BytesInput(haxe.io.Bytes.ofString(transcript));
		final output = new haxe.io.BytesOutput();
		var activeHost:String->String = _ -> "";
		final exitCode = ProjectMacroPluginWorker.serve("dummy.cmxs", "p", input, output, {
			loadPlugin: (_, _) -> ["M.outer", "M.inner"],
			setHostService: cb -> activeHost = cb,
			clearHost: () -> activeHost = _ -> "",
			runDeclaration: (key, payload) -> {
				if (key == "M.outer") {
					final res = activeHost("outer-req:" + payload);
					return "outer-done:" + res;
				}
				if (key == "M.inner") {
					final res = activeHost("inner-req:" + payload);
					return "inner-done:" + res;
				}
				throw "unexpected key " + key;
			}
		});
		requireEqual(exitCode, 0, "reentrant worker exited 0");
		final lines = StringTools.trim(output.getBytes().toString()).split("\n");
		final tags = [
			for (line in lines) {
				final decoded = ProjectMacroPluginWorkerProtocol.decodeLine(line);
				decoded == null ? "" : decoded.tag;
			}
		];
		requireEqual(tags.join(","), "READY,HOST_REQ,HOST_REQ,RESULT,RESULT", "LIFO reentrant protocol sequence");
		requireEqual(ProjectMacroPluginWorkerProtocol.decodeResult(ProjectMacroPluginWorkerProtocol.decodeLine(lines[3]).fields), "inner-done:inner-ans",
			"inner nested result");
		requireEqual(ProjectMacroPluginWorkerProtocol.decodeResult(ProjectMacroPluginWorkerProtocol.decodeLine(lines[4]).fields), "outer-done:outer-ans",
			"outer resumed result");
	}

	static function testConstExprParsingAndMacroTypes():Void {
		// HxTypedefParser + TyType.fromHintText normalize identically.
		final parsedStr = HxTypedefParser.parseTypeHint("Box<\"String_Int_Float\">");
		switch parsedStr.getKind() {
			case TypePath(segments, args):
				requireEqual(segments.join("."), "Box", "Box path");
				requireEqual(args.length, 1, "1 const arg");
				require(args[0].getKind().match(ConstExprType("\"String_Int_Float\"")), "ConstExprType string");
			case _:
				throw "expected TypePath";
		}
		final parsedNeg = HxTypedefParser.parseTypeHint("Box<-7, true, 'hi'>");
		switch parsedNeg.getKind() {
			case TypePath(_, args):
				requireEqual(args.length, 3, "3 const args");
				require(args[0].getKind().match(ConstExprType("-7")), "negative int const");
				require(args[1].getKind().match(ConstExprType("true")), "bool const");
				require(args[2].getKind().match(ConstExprType("\"hi\"")), "single-quoted normalized to double-quoted");
			case _:
				throw "expected TypePath";
		}

		final tFromHint = TyType.fromHintText("Box<'hi'>");
		requireEqual(tFromHint.getTypeArguments()[0].getSemanticKey(), TyType.constExpr("\"hi\"").getSemanticKey(),
			"fromHintText and constExpr match semantically");

		// Resolve against a real class GenericBox<Const> and verify MacroTypeText & MacroTypeComplexType.
		final boxSrc = "class GenericBox<Const> {}";
		final boxMod = new ResolvedModule("GenericBox", "GenericBox.hx", ParserStage.parse(boxSrc, "GenericBox.hx"));
		final index = TyperIndex.build([boxMod]);
		final resCtx:TyTypeResolutionContext = {
			packagePath: "",
			modulePath: "GenericBox",
			directives: [],
			filePath: "GenericBox.hx",
			position: HxPos.unknown(),
			parameters: []
		};
		final resolvedA = index.resolveParsedTypeUse(HxTypedefParser.parseTypeHint("GenericBox<\"String_Int_Float\">"), resCtx, "test").getType();
		final resolvedB = index.resolveTypeUse(TyType.fromHintText("GenericBox<\"String_Int_Float\">"), resCtx).getType();
		requireEqual(resolvedA.getSemanticKey(), resolvedB.getSemanticKey(), "parsed and hint GenericBox<Const> match");
		requireEqual(MacroTypeText.print(resolvedA, index), "GenericBox<\"String_Int_Float\">", "MacroTypeText prints ConstExpr literal");

		final complex = MacroTypeComplexType.build(resolvedA, index, "GenericBox.hx");
		require(complex != null, "MacroTypeComplexType produces ComplexType");
		requireEqual(MacroSyntaxImport.typeText(complex), "GenericBox<\"String_Int_Float\">", "MacroTypeComplexType emits TPExpr round-trip");

		// Regex (with escaped slash) and nested constant-array `Const` type parameters.
		final parsedRegexArr = HxTypedefParser.parseTypeHint("Box<~/a\\/b/ig, [1, 'hi', ~/a,b/i, []]>");
		switch parsedRegexArr.getKind() {
			case TypePath(_, args):
				requireEqual(args.length, 2, "2 regex/array const args");
				require(args[0].getKind().match(ConstExprType("~/a\\/b/ig")), "regex const type arg");
				require(args[1].getKind().match(ConstExprType("[1,\"hi\",~/a,b/i,[]]")), "nested array const type arg");
			case _:
				throw "expected TypePath for regex/array const args";
		}
		final hintRegexArr = TyType.fromHintText("Box<~/a,b/ig, [1, 'hi', ~/x\\/y/m]>");
		requireEqual(hintRegexArr.getTypeArguments().length, 2, "fromHintText preserves comma inside regex const arg");
		requireEqual(hintRegexArr.getTypeArguments()[0].getSemanticKey(), TyType.constExpr("~/a,b/ig").getSemanticKey(), "regex const hint key");
		final pos = haxe.macro.Context.makePosition({file: "GenericBox.hx", min: 0, max: 0});
		final decodedRegex = HxConstTypeParam.toMacroExpr("~/a\\/b/ig", pos);
		require(decodedRegex.expr.match(EConst(CRegexp("a/b", "ig"))), "toMacroExpr decodes escaped slash like Haxe 4.3.7");
		requireEqual(HxConstTypeParam.fromMacroExpr(decodedRegex), "~/a\\/b/ig", "fromMacroExpr re-escapes slash for round-trip");
		final decodedArr = HxConstTypeParam.toMacroExpr("[1,~/a\\/b/i,[]]", pos);
		requireEqual(HxConstTypeParam.fromMacroExpr(decodedArr), "[1,~/a\\/b/i,[]]", "array const expr round-trips through macro AST");
		require(HxConstTypeParam.normalizeHintLiteral("~/a/1") == null, "invalid regex flags fail closed");
		require(HxConstTypeParam.fromMacroExpr({expr: EConst(CRegexp("a\\", "i")), pos: pos}) == null, "dangling escape in regex fails closed");
	}

	static function testCachingAndFailClosedDiagnostics():Void {
		final stdRoot = Stage1Args.inferStdRootForCwd(Sys.getCwd());
		require(stdRoot != null && stdRoot.length > 0, "stdRoot located");
		final root = Path.normalize(".tmp/m14-gb-wire-edge-" + Std.string(Std.int(haxe.Timer.stamp() * 1000.0)));
		FileSystem.createDirectory(root);
		try {
			final src = [
				"@:genericBuild(GbMock.cached()) class CachedGb<T> {}",
				"@:genericBuild(GbMock.ctor()) class CtorGb<Rest> {}",
				"@:genericBuild(GbMock.selfCycle()) class SelfCycle {}",
				"@:genericBuild(GbMock.deep()) class Deep<T> {}",
				"@:genericBuild(GbMock.badOptional()) class BadOptional {}",
				"@:genericBuild(GbMock.nullCtor()) class NullCtor<Rest> {}",
				"class ConcreteBox { public function new(v:Int) {} }",
				"class UseCached {",
				"  public static function f():Int {",
				"    var a:CachedGb<Int> = 1;",
				"    var b:CachedGb<Int> = 2;",
				"    var c:CachedGb<String> = \"ok\";",
				"    var x = new CtorGb(1);",
				"    var y = new CtorGb(2);",
				"    return a + b + c.length;",
				"  }",
				"}"
			].join("\n");
			final modPath = Path.join([root, "UseCached.hx"]);
			File.saveContent(modPath, src);

			var cachedCalls = 0;
			var ctorCalls = 0;
			final pos:Position = {file: modPath, min: 0, max: 0};
			final starter = (_artifact:String, _pluginId:String) -> {
				final client:ProjectMacroPluginSessionClient = {
					declarations: [
						"GbMock.cached",
						"GbMock.ctor",
						"GbMock.selfCycle",
						"GbMock.deep",
						"GbMock.badOptional",
						"GbMock.nullCtor"
					],
					runDeclaration: (decl:String, payload:String, _host:String->String) -> {
						return switch decl {
							case "GbMock.cached":
								cachedCalls++;
								// Return Int on first call (CachedGb<Int>), String on second (CachedGb<String>).
								final name = cachedCalls == 1 ? "Int" : "String";
								MacroDeclarationPlugin.invokeGenericBuild(payload, 0, _ -> TPath({
									pack: [],
									name: name,
									sub: null,
									params: []
								}));
							case "GbMock.ctor":
								ctorCalls++;
								MacroDeclarationPlugin.invokeGenericBuild(payload, 0, _ -> TPath({
									pack: [],
									name: "ConcreteBox",
									sub: null,
									params: []
								}));
							case "GbMock.selfCycle":
								MacroDeclarationPlugin.invokeGenericBuild(payload, 0, _ -> TPath({
									pack: [],
									name: "UseCached",
									sub: "SelfCycle",
									params: []
								}));
							case "GbMock.deep":
								MacroDeclarationPlugin.invokeGenericBuild(payload, 0, _ -> TPath({
									pack: [],
									name: "UseCached",
									sub: "Deep",
									params: [
										TPType(TPath({
											pack: [],
											name: "Array",
											sub: null,
											params: [
												TPType(TPath({
													pack: [],
													name: "Int",
													sub: null,
													params: []
												}))
											]
										}))
									]
								}));
							case "GbMock.badOptional":
								MacroDeclarationPlugin.invokeGenericBuild(payload, 0, _ -> TOptional(TPath({
									pack: [],
									name: "Int",
									sub: null,
									params: []
								})));
							case "GbMock.nullCtor":
								MacroDeclarationPlugin.invokeGenericBuild(payload, 0, _ -> null);
							case _:
								throw "unexpected decl " + decl;
						};
					},
					close: () -> {}
				};
				return client;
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
			session.loadBuildMacroPlugin("mock.cmxs", "mock.gb");

			final inputs:Stage3ProjectMacroPluginInputs = {
				macroClassPaths: [root],
				classPaths: [root, stdRoot],
				defines: [],
				cwd: Sys.getCwd(),
				cacheRoot: "",
				standardRoot: stdRoot
			};
			final reqCtx = CompilationRequestContext.direct();
			final runner = new Stage3GenericBuildRunner({
				runtimeMode: MacroRuntimeMode.INPROC,
				typeOnly: false,
				isServerRequest: false,
				isMacroCompilation: false,
				macroContext: MacroCompilationContext.standardMacroModulesOnly(),
				requestContext: reqCtx,
				pluginInputs: inputs,
				ensureSession: () -> session,
				ensureGenericBuildDeclarations: (_, _) -> null
			});

			final classPaths = Stage3SetupSupport.projectClassPaths({
				explicitPaths: [root],
				libraries: [],
				cwd: Sys.getCwd(),
				standardRoot: stdRoot,
				targetDefine: "eval"
			});
			final defines = Stage3SetupSupport.buildDefinesMap([], "eval", "ocaml-stage3");
			final mod = new ResolvedModule("UseCached", modPath, ParserStage.parse(src, modPath));
			final index = TyperIndex.buildHeaders([mod]);
			final loader = new ModuleLoader(classPaths, defines, index, null, false, null, null, MacroCompilationContext.standardMacroModulesOnly(), null);
			runner.bindToIndex(index, loader);
			loader.markResolvedAlready([mod]);

			TyperStage.typeResolvedModule(mod, index, loader, true);
			// CachedGb<Int> used twice (plus TypedBodyBuilder replay) must run ONLY ONCE; CachedGb<String> ONCE -> 2 total.
			requireEqual(cachedCalls, 2, "type-hint @:genericBuild cached per (target, typeArgs)");
			// new CtorGb(1) and new CtorGb(2) must BOTH invoke @:genericBuild (NEVER cached across ENew),
			// while TypedBodyBuilder replay reuses TyFunctionInference cache -> 2 total.
			requireEqual(ctorCalls, 2, "ENew @:genericBuild never cached across distinct new sites, not re-run on replay");

			// Fail-closed: direct recursion cycle.
			function expectTyperError(hintOrSrc:String, expectedSubstring:String, label:String, isCtor:Bool = false):Void {
				final snippet = "import UseCached;\n"
					+ (isCtor ? ("class Fail { static function main() { var v = new " + hintOrSrc + "(); } }") : ("class Fail { var v:" + hintOrSrc + "; }"));
				final failMod = new ResolvedModule("Fail_" + label, Path.join([root, "Fail_" + label + ".hx"]),
					ParserStage.parse(snippet, "Fail_" + label + ".hx"));
				final fIndex = TyperIndex.buildHeaders([mod, failMod]);
				final fLoader = new ModuleLoader(classPaths, defines, fIndex, null, false, null, null, MacroCompilationContext.standardMacroModulesOnly(),
					null);
				runner.bindToIndex(fIndex, fLoader);
				var caught:Null<String> = null;
				try {
					fLoader.markResolvedAlready([mod, failMod]);
					TyperStage.typeResolvedModule(failMod, fIndex, fLoader, true);
				} catch (error:TyperError) {
					caught = error.message;
				}
				require(caught != null && caught.indexOf(expectedSubstring) >= 0,
					label
					+ ": expected TyperError containing `"
					+ expectedSubstring
					+ "`, got `"
					+ Std.string(caught)
					+ "`");
			}

			expectTyperError("SelfCycle", "Recursive @:genericBuild expansion", "self_cycle");
			expectTyperError("BadOptional", "Optional type not allowed here", "bad_optional");
			expectTyperError("NullCtor", "returned null where a constructible type is required", "null_ctor", true);

			// Depth guard: Deep<Int> -> Deep<Array<Int>> -> ... (use fresh macro producing distinct nested type each step).
			var depthCount = 0;
			final deepStarter = (_a:String, _p:String) -> {
				final c:ProjectMacroPluginSessionClient = {
					declarations: ["GbMock.deep"],
					runDeclaration: (_, payload, _) -> {
						depthCount++;
						final nest = "D" + depthCount;
						return MacroDeclarationPlugin.invokeGenericBuild(payload, 0, _ -> TPath({
							pack: [],
							name: "UseCached",
							sub: "Deep",
							params: [TPExpr({expr: EConst(CString(nest, DoubleQuotes)), pos: pos})]
						}));
					},
					close: () -> {}
				};
				return c;
			};
			final deepImpl = new InProcMacroSession(deepStarter);
			final deepSession:MacroRuntimeSession = {
				run: deepImpl.run,
				runHook: deepImpl.runHook,
				runTypeNotFoundHook: deepImpl.runTypeNotFoundHook,
				expandExpr: deepImpl.expandExpr,
				expandSelected: deepImpl.expandSelected,
				loadProjectMacroPlugin: deepImpl.loadNativeModule,
				loadInitMacroPlugin: deepImpl.loadInitNativeModule,
				runInitDeclaration: deepImpl.runInitDeclaration,
				loadBuildMacroPlugin: deepImpl.loadBuildNativeModule,
				runBuildDeclaration: deepImpl.runBuildDeclaration,
				runGenericBuildDeclaration: deepImpl.runGenericBuildDeclaration,
				close: deepImpl.close
			};
			deepSession.loadBuildMacroPlugin("deep.cmxs", "deep.gb");
			final deepRunner = new Stage3GenericBuildRunner({
				runtimeMode: MacroRuntimeMode.INPROC,
				typeOnly: false,
				isServerRequest: false,
				isMacroCompilation: false,
				macroContext: MacroCompilationContext.standardMacroModulesOnly(),
				requestContext: CompilationRequestContext.direct(),
				pluginInputs: inputs,
				ensureSession: () -> deepSession,
				ensureGenericBuildDeclarations: (_, _) -> null
			});
			final deepMod = new ResolvedModule("FailDeep", Path.join([root, "FailDeep.hx"]),
				ParserStage.parse("import UseCached;\nclass FailDeep { var v:Deep<Int>; }", "FailDeep.hx"));
			final dIndex = TyperIndex.buildHeaders([mod, deepMod]);
			final dLoader = new ModuleLoader(classPaths, defines, dIndex, null, false, null, null, MacroCompilationContext.standardMacroModulesOnly(), null);
			deepRunner.bindToIndex(dIndex, dLoader);
			var deepErr:Null<String> = null;
			try {
				dLoader.markResolvedAlready([mod, deepMod]);
				TyperStage.typeResolvedModule(deepMod, dIndex, dLoader, true);
			} catch (error:TyperError) {
				deepErr = error.message;
			}
			require(deepErr != null && deepErr.indexOf("exceeded maximum depth") >= 0, "depth guard error, got: " + Std.string(deepErr));
			deepSession.close();

			// Fail-closed in compilation-server mode (without test override).
			final serverRunner = new Stage3GenericBuildRunner({
				runtimeMode: MacroRuntimeMode.INPROC,
				typeOnly: false,
				isServerRequest: true,
				isMacroCompilation: false,
				macroContext: MacroCompilationContext.standardMacroModulesOnly(),
				requestContext: CompilationRequestContext.direct(),
				pluginInputs: inputs,
				ensureSession: () -> session
			});
			final srvMod = new ResolvedModule("FailSrv", Path.join([root, "FailSrv.hx"]),
				ParserStage.parse("import UseCached;\nclass FailSrv { var v:CachedGb<Int>; }", "FailSrv.hx"));
			final sIndex = TyperIndex.buildHeaders([mod, srvMod]);
			final sLoader = new ModuleLoader(classPaths, defines, sIndex, null, false, null, null, MacroCompilationContext.standardMacroModulesOnly(), null);
			serverRunner.bindToIndex(sIndex, sLoader);
			var srvErr:Null<String> = null;
			try {
				sLoader.markResolvedAlready([mod, srvMod]);
				TyperStage.typeResolvedModule(srvMod, sIndex, sLoader, true);
			} catch (error:Stage3BuildMacroPreparationError) {
				srvErr = error.message;
			}
			require(srvErr != null && srvErr.indexOf("compilation server") >= 0, "server mode fails closed, got: " + Std.string(srvErr));

			session.close();
		} catch (error:haxe.Exception) {
			deleteDirRec(root);
			throw error;
		} catch (error:String) {
			deleteDirRec(root);
			throw error;
		}
		deleteDirRec(root);
	}

	/**
		Verify `Stage3OcamlMacroPluginEntry` call-scope wrapping (`__enterCallScope`/`__exitCallScope`),
		canonical-first `lookupFunction` resolution against secondary-class short-name shadowing,
		`MacroTypeWire` `Ref` survival across nested calls, and quote-aware `TyType` hint splitting.
	**/
	static function testPluginCallScopeAndCanonicalLookup():Void {
		// 1. Canonical-first lookup: secondary `pkg.Other.Helper` appearing BEFORE primary `pkg.Helper`
		//    must NOT shadow `pkg.Helper.build`.
		final otherMod = new ResolvedModule("pkg.Other", "pkg/Other.hx",
			ParserStage.parse("package pkg;\nclass Other {}\nclass Helper { public static function build():haxe.macro.Expr.ComplexType return null; }",
				"pkg/Other.hx"));
		final helperMod = new ResolvedModule("pkg.Helper", "pkg/Helper.hx",
			ParserStage.parse("package pkg;\nclass Helper { public static function build():haxe.macro.Expr.ComplexType return null; }", "pkg/Helper.hx"));
		final ctxNewMod = new ResolvedModule("haxe.macro.Context", "haxe/macro/Context.hx",
			ParserStage.parse("package haxe.macro;\nclass Context {\npublic static function __enterCallScope():Void {}\npublic static function __exitCallScope():Void {}\npublic static function __resetCallState():Void {}\n}",
				"haxe/macro/Context.hx"));
		final ctxLegacyMod = new ResolvedModule("haxe.macro.Context", "haxe/macro/Context.hx",
			ParserStage.parse("package haxe.macro;\nclass Context {\npublic static function __resetCallState():Void {}\n}", "haxe/macro/Context.hx"));
		final idxNew = TyperIndex.build([otherMod, helperMod, ctxNewMod]);
		final modsNew = [
			TyperStage.typeResolvedModule(otherMod, idxNew),
			TyperStage.typeResolvedModule(helperMod, idxNew),
			TyperStage.typeResolvedModule(ctxNewMod, idxNew)
		];
		final renderedNew = Stage3OcamlMacroPluginEntry.render("scope.plugin", [], modsNew, p -> StringTools.replace(p, ".", "_"), n -> n, s -> s, [], false,
			[], ["pkg.Helper.build"])
			.join("\n");
		require(renderedNew.indexOf("pkg_Helper.build") >= 0 && renderedNew.indexOf("pkg_Other_Helper.build") < 0,
			"canonical pkg.Helper wins over earlier secondary pkg.Other.Helper: " + renderedNew);
		require(renderedNew.indexOf("haxe_macro_Context.__enterCallScope ()") >= 0
			&& renderedNew.indexOf("haxe_macro_Context.__exitCallScope ()") >= 0,
			"plugin entry wraps call in __enterCallScope/__exitCallScope: " + renderedNew);

		// Legacy Context stub (without __enterCallScope/__exitCallScope) falls back to __resetCallState.
		final idxLegacy = TyperIndex.build([helperMod, ctxLegacyMod]);
		final modsLegacy = [
			TyperStage.typeResolvedModule(helperMod, idxLegacy),
			TyperStage.typeResolvedModule(ctxLegacyMod, idxLegacy)
		];
		final renderedLegacy = Stage3OcamlMacroPluginEntry.render("legacy.plugin", [], modsLegacy, p -> StringTools.replace(p, ".", "_"), n -> n, s -> s, [],
			false, [], ["pkg.Helper.build"])
			.join("\n");
		require(renderedLegacy.indexOf("haxe_macro_Context.__resetCallState ()") >= 0 && renderedLegacy.indexOf("__enterCallScope") < 0,
			"legacy Context falls back to __resetCallState: " + renderedLegacy);

		// 2. MacroTypeWire ref survival across nested call scopes (outer holds Ref while inner runs).
		MacroState.reset();
		final mod = new ResolvedModule("RefMod", "RefMod.hx", ParserStage.parse("class RefMod { static function m() {} }", "RefMod.hx"));
		final index = TyperIndex.build([mod]);
		final ctx = new TyperContext(index, "RefMod.hx", "RefMod", "", [], "RefMod", null);
		final services = new MacroTypeServices(ctx, null, "RefMod.hx");
		var wireDepth = 0;
		final wire = new MacroTypeWire(req -> {
			final opened = MacroContextWire.openRequest(req);
			final r = opened.reader;
			return switch opened.name {
				case MacroContextWire.TYPEOF:
					final e = r.expr();
					r.finish();
					services.typeof(e);
				case MacroContextWire.TO_COMPLEX_TYPE:
					services.toComplexType(r);
				case MacroContextWire.REF_GET:
					final h = r.int();
					r.finish();
					services.refGet(h);
				case other:
					throw "unexpected wire request: " + other;
			};
		});
		function enterWireScope():Void {
			if (wireDepth == 0)
				wire.resetRefs();
			wireDepth++;
		}
		function exitWireScope():Void {
			if (wireDepth > 0)
				wireDepth--;
			if (wireDepth == 0)
				wire.resetRefs();
		}
		final outerScope = MacroTypeHandles.enterCallScope();
		enterWireScope();
		final outerType = wire.typeof({expr: EConst(CString("hello", DoubleQuotes)), pos: {file: "RefMod.hx", min: 0, max: 0}});
		// Nested scope enters and exits without wiping outer's refs.
		final innerScope = MacroTypeHandles.enterCallScope();
		enterWireScope();
		final _innerType = wire.typeof({expr: EConst(CInt("7", null)), pos: {file: "RefMod.hx", min: 0, max: 0}});
		exitWireScope();
		MacroTypeHandles.exitCallScope(innerScope);
		// Outer `Ref` must still resolve cleanly via `toComplexType` after nested exit.
		final outerCt = wire.toComplexType(outerType);
		require(outerCt != null && MacroSyntaxImport.typeText(outerCt) == "String",
			"outer Ref survives nested call scope exit, got: " + (outerCt == null ? "null" : MacroSyntaxImport.typeText(outerCt)));
		exitWireScope();
		MacroTypeHandles.exitCallScope(outerScope);

		// 3. Quote-aware TyType.fromHintText splitting for single/double-quoted const type args.
		final singleQuoted = TyType.fromHintText("Box<'a,b'>");
		requireEqual(singleQuoted.getTypeArguments().length, 1, "Box<'a,b'> keeps single-quoted comma inside 1 type arg");
		require(singleQuoted.getTypeArguments()[0].isConstExpr(), "Box<'a,b'> arg is ConstExpr");
		requireEqual(singleQuoted.getTypeArguments()[0].getConstExprLiteral(), '"a,b"', "Box<'a,b'> canonicalizes to \"a,b\" without splitting on comma");
		final fnDouble = TyType.fromHintText("Box<\"a>b->c\"> -> Int");
		require(fnDouble.isFunction(), "Box<\"a>b->c\"> -> Int parses as function type");
		requireEqual(fnDouble.getFunctionParameters().length, 1, "Box<\"a>b->c\"> -> Int has 1 parameter");
		requireEqual(fnDouble.getFunctionReturn().getDisplay(), "Int", "Box<\"a>b->c\"> -> Int returns Int");
		final fnSingle = TyType.fromHintText("Box<'a->b'> -> Bool");
		require(fnSingle.isFunction(), "Box<'a->b'> -> Bool parses as function type");
		requireEqual(fnSingle.getFunctionParameters().length, 1, "Box<'a->b'> -> Bool has 1 parameter");
		requireEqual(fnSingle.getFunctionReturn().getDisplay(), "Bool", "Box<'a->b'> -> Bool returns Bool");
	}

	/**
		Verify:
		1. Double-exit guard in `InProcMacroSession`: a nested failing macro caught by an outer macro
		   followed by a second nested macro call preserves the outer call's `MacroTypeHandles`.
		2. `Stage3BuildMacroPreparationError` inside `MacroTypeServices` (`typeof`, `resolveType`,
		   `getType`) encodes non-cancelled errors as `MacroContextWire.ERROR` instead of escaping,
		   and propagates cancelled errors cleanly through `InProcMacroSession` without swallowing.
	**/
	static function testDoubleExitGuardAndPrepErrorPropagation():Void {
		MacroState.reset();
		final mod = new ResolvedModule("GuardMod", "GuardMod.hx", ParserStage.parse([
			"@:genericBuild(FailGbMacro.fail())",
			"class FailGb {}",
			"@:genericBuild(CancelGbMacro.cancel())",
			"class CancelGb {}",
			"class GuardMod { static function run() {} }"
		].join("\n"), "GuardMod.hx"));
		final index = TyperIndex.build([mod]);
		index.setGenericBuildExpander(req -> {
			final name = req.targetIdentity.getCanonicalName();
			if (name == "GuardMod.FailGb")
				throw new Stage3BuildMacroPreparationError("simulated nested prep failure", false);
			if (name == "GuardMod.CancelGb")
				throw new Stage3BuildMacroPreparationError("simulated cancellation", true);
			return null;
		});
		final ctx = new TyperContext(index, "GuardMod.hx", "GuardMod", "", [], "GuardMod", null);
		final services = new MacroTypeServices(ctx, null, "GuardMod.hx");

		// Non-cancelled Stage3BuildMacroPreparationError -> structured MacroContextWire.ERROR (never "").
		final pos:Position = {file: "GuardMod.hx", min: 5, max: 12};
		final typeofAns = services.typeof({
			expr: ECheckType({expr: EConst(CIdent("null")), pos: pos}, TPath({pack: [], name: "FailGb", params: []})),
			pos: pos
		});
		final typeofFail = MacroContextWire.failureOf(typeofAns);
		require(typeofFail.failed
			&& typeofFail.kind == MacroContextWire.ERROR
			&& typeofFail.message.indexOf("simulated nested prep failure") >= 0,
			"typeof encodes non-cancelled prep error: " + typeofAns);

		final resWriter = MacroContextWire.request(MacroContextWire.RESOLVE_TYPE);
		resWriter.complexType(TPath({pack: [], name: "FailGb", params: []}));
		resWriter.position(pos);
		final resOpened = MacroContextWire.openRequest(resWriter.toString());
		final resolveAns = services.resolveType(resOpened.reader);
		final resolveFail = MacroContextWire.failureOf(resolveAns);
		require(resolveFail.failed
			&& resolveFail.kind == MacroContextWire.ERROR
			&& resolveFail.message.indexOf("simulated nested prep failure") >= 0,
			"resolveType encodes non-cancelled prep error: " + resolveAns);

		// Cancelled Stage3BuildMacroPreparationError propagates out of MacroTypeServices & MacroContextHostServices.
		var sawCancelled = false;
		try {
			final hostServices = MacroContextHostServices.forCall("GuardMod.hx", HxPos.unknown(), {
				context: ctx,
				loader: null,
				localType: null,
				expectedType: null
			});
			final cancelWriter = MacroContextWire.request(MacroContextWire.TYPEOF);
			cancelWriter.expr({
				expr: ECheckType({expr: EConst(CIdent("null")), pos: pos}, TPath({pack: [], name: "CancelGb", params: []})),
				pos: pos
			});
			MacroContextHostServices.handle(hostServices, cancelWriter.toString());
		} catch (err:Stage3BuildMacroPreparationError) {
			sawCancelled = err.cancelled;
		}
		require(sawCancelled, "cancelled Stage3BuildMacroPreparationError propagates out of MacroContextHostServices");

		// Double-exit guard: outer macro acquires handle -> nested failing macro (throws!) ->
		// caught by outer -> second nested succeeding macro -> outer handle MUST remain valid!
		MacroTypeHandles.reset();
		var outerHandle = -1;
		var outerHandleStillValid = false;
		var sessionRef:Null<InProcMacroSession> = null;
		final starter = (_artifact:String, _pluginId:String) -> {
			final client:ProjectMacroPluginSessionClient = {
				declarations: ["Outer.run", "Inner.fail", "Inner.ok", "Inner.cancel"],
				runDeclaration: (declKey:String, _payload:String, _hostService:String->String) -> {
					if (declKey == "Inner.fail")
						return MacroSyntaxWire.encodeFailure("boom", null);
					if (declKey == "Inner.ok") {
						final _ = MacroTypeHandles.issue("const-expr:\"inner_ok\"", ConstExpr("\"inner_ok\""));
						return MacroSyntaxWire.encodeGenericBuildResult(TPath({pack: [], name: "Int", params: []}));
					}
					if (declKey == "Inner.cancel")
						throw new Stage3BuildMacroPreparationError("worker cancelled", true);
					// Outer call: issue outer handle, call Inner.fail (caught), call Inner.ok, then read outerHandle!
					outerHandle = MacroTypeHandles.issue("const-expr:\"outer_guard\"", ConstExpr("\"outer_guard\""));
					var caughtInnerFail = false;
					try {
						sessionRef.runGenericBuildDeclaration("Inner.fail", [], {filePath: "GuardMod.hx", anchor: HxPos.unknown(), typer: null});
					} catch (_:String) {
						caughtInnerFail = true;
					}
					require(caughtInnerFail, "outer catches Inner.fail");
					sessionRef.runGenericBuildDeclaration("Inner.ok", [], {filePath: "GuardMod.hx", anchor: HxPos.unknown(), typer: null});
					outerHandleStillValid = switch MacroTypeHandles.get(outerHandle) {
						case ConstExpr("\"outer_guard\""): true;
						case _: false;
					};
					return MacroSyntaxWire.encodeGenericBuildResult(TPath({pack: [], name: "String", params: []}));
				},
				close: () -> {}
			};
			return client;
		};
		final impl = new InProcMacroSession(starter);
		sessionRef = impl;
		impl.loadBuildNativeModule("guard.cmxs", "guard.plugin");
		final outCt = impl.runGenericBuildDeclaration("Outer.run", [], {filePath: "GuardMod.hx", anchor: HxPos.unknown(), typer: null});
		require(outCt != null && outerHandleStillValid, "outer MacroTypeHandles survives nested failure + second nested call");

		// Cancellation through InProcMacroSession preserves Stage3BuildMacroPreparationError.cancelled.
		var sessionCancelled = false;
		try {
			impl.runGenericBuildDeclaration("Inner.cancel", [], {filePath: "GuardMod.hx", anchor: HxPos.unknown(), typer: null});
		} catch (err:Stage3BuildMacroPreparationError) {
			sessionCancelled = err.cancelled;
		}
		require(sessionCancelled, "InProcMacroSession propagates cancelled Stage3BuildMacroPreparationError");
		impl.close();
	}

	/**
		Verify:
		1. Enclosing class generic type parameters (`class Box<T> { var x:IdentityGb<T>; }`) are
		   visible when resolving the `ComplexType` returned by `@:genericBuild`.
		2. Scoped `MacroState.drainDefinedModulesSince` keeps an outer macro's pending defined
		   modules intact when an inner `@:genericBuild` defines and drains its own module.
		3. `Stage3GenericBuildRunner.snapshotState` / `restoreState` discards Round-1 cache entries
		   and defined modules when a multi-round pass restores the checkpoint.
		4. Round-2 index rebuild (`Stage3ExprMacroPass.expand` with `expandedCount > 0` calling
		   `rebuilt.markResolvedAlready(modules)`) does NOT re-enqueue an already-resolved
		   `@:genericBuild`-defined module into `rebuilt.pending`.
	**/
	static function testMultiRoundSnapshotRebuildAndHardening():Void {
		MacroState.reset();
		final repo = Path.normalize(Sys.getCwd());
		final stdRoot = Stage1Args.inferStdRootForCwd(repo);
		require(stdRoot != null && stdRoot.length > 0, "locate Haxe std root");
		final root = Path.normalize(".tmp/m14-gb-hardening-" + Std.string(Std.int(haxe.Timer.stamp() * 1000.0)));
		FileSystem.createDirectory(root);
		final absRoot = FileSystem.absolutePath(root);
		try {
			final classPaths = Stage3SetupSupport.projectClassPaths({
				explicitPaths: [absRoot],
				libraries: [],
				cwd: repo,
				standardRoot: stdRoot,
				targetDefine: "ocaml"
			});
			final defines = Stage3SetupSupport.buildDefinesMap([], "ocaml", "ocaml-stage3");
			final inputs:Stage3ProjectMacroPluginInputs = {
				macroClassPaths: [absRoot],
				classPaths: [absRoot, stdRoot],
				defines: [],
				cwd: repo,
				cacheRoot: Path.join([absRoot, "cache"]),
				standardRoot: stdRoot
			};

			// 1. Enclosing generic type parameter `T` in `class Box<T> { var x:IdGb<T>; }`.
			var idGbCalls = 0;
			var roundModCalls = 0;
			final pos:Position = {file: "BoxTest.hx", min: 0, max: 0};
			final starter = (_artifact:String, _pluginId:String) -> {
				final c:ProjectMacroPluginSessionClient = {
					declarations: ["IdMacro.id", "DefMacro.defineAndReturn", "ExprHelp.constInt"],
					runDeclaration: (declKey:String, _payload:String, hostService:String->String) -> {
						if (declKey == "IdMacro.id") {
							idGbCalls++;
							// Return `T` — must resolve to enclosing `Box<T>`'s type parameter!
							return MacroSyntaxWire.encodeGenericBuildResult(TPath({pack: [], name: "T", params: []}));
						}
						if (declKey == "DefMacro.defineAndReturn") {
							roundModCalls++;
							final modName = "GenByGb" + roundModCalls;
							final td:TypeDefinition = {
								pack: [],
								name: modName,
								pos: pos,
								meta: [],
								params: [],
								isExtern: false,
								kind: TDClass(null, [], false, false, false),
								fields: []
							};
							final ans = hostService(MacroContextWire.requestDefineType(td, null));
							require(!MacroContextWire.failureOf(ans).failed, "defineType succeeds: " + ans);
							return MacroSyntaxWire.encodeGenericBuildResult(TPath({pack: [], name: modName, params: []}));
						}
						if (declKey == "ExprHelp.constInt")
							return MacroSyntaxWire.encodeResult({expr: EConst(CInt("99", null)), pos: pos});
						throw "unexpected declKey: " + declKey;
					},
					close: () -> {}
				};
				return c;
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
			session.loadBuildMacroPlugin("hardening.cmxs", "hardening.build");
			session.loadProjectMacroPlugin("hardening.cmxs", "hardening.expr");

			final runner = new Stage3GenericBuildRunner({
				runtimeMode: MacroRuntimeMode.INPROC,
				typeOnly: false,
				isServerRequest: false,
				isMacroCompilation: false,
				macroContext: MacroCompilationContext.standardMacroModulesOnly(),
				requestContext: CompilationRequestContext.direct(),
				pluginInputs: inputs,
				ensureSession: () -> session,
				ensureGenericBuildDeclarations: (_, _) -> null
			});

			final boxSource = [
				"@:genericBuild(IdMacro.id())",
				"class IdGb<U> {}",
				"class Box<T> {",
				"	public var x:IdGb<T>;",
				"	public function new(v:T) { x = v; }",
				"	public function get():T return x;",
				"}"
			].join("\n");
			final boxMod = new ResolvedModule("BoxTest", Path.join([absRoot, "BoxTest.hx"]), ParserStage.parse(boxSource, "BoxTest.hx"));
			final boxIndex = TyperIndex.buildHeaders([boxMod]);
			final boxLoader = new ModuleLoader(classPaths, defines, boxIndex, null, false, null, null, MacroCompilationContext.standardMacroModulesOnly(),
				null);
			runner.bindToIndex(boxIndex, boxLoader);
			boxLoader.markResolvedAlready([boxMod]);
			final typedBox = TyperStage.typeResolvedModule(boxMod, boxIndex, boxLoader, true);
			final boxInfo = boxIndex.getByFullName("BoxTest.Box");
			require(boxInfo != null && idGbCalls == 1, "Box<T> typed with IdGb<T>");
			final xField = boxInfo.fieldType("x");
			require(xField != null && xField.isTypeParameter() && xField.getDisplay() == "T",
				"Box<T>.x resolves to enclosing type parameter T, got: " + (xField == null ? "null" : xField.getCanonicalDisplay()));

			// 2. Scoped MacroState.drainDefinedModulesSince: outer pending module survives inner @:genericBuild.
			final outerMod = new ResolvedModule("OuterPending", "<macro:OuterPending>", ParserStage.parse("class OuterPending {}", "<macro:OuterPending>"));
			MacroState.defineModule(outerMod);
			final snapBeforeRound1 = runner.snapshotState();
			final defSrc = [
				"@:genericBuild(DefMacro.defineAndReturn())",
				"class DefGb {}",
				"class UseDef { public static var v:DefGb; }"
			].join("\n");
			final defMod = new ResolvedModule("UseDef", Path.join([absRoot, "UseDef.hx"]), ParserStage.parse(defSrc, "UseDef.hx"));
			final defIndex = TyperIndex.buildHeaders([defMod]);
			final defLoader = new ModuleLoader(classPaths, defines, defIndex, null, false, null, null, MacroCompilationContext.standardMacroModulesOnly(),
				null);
			runner.bindToIndex(defIndex, defLoader);
			defLoader.markResolvedAlready([defMod]);
			require(defIndex.getByFullName("GenByGb1") != null, "inner @:genericBuild defined and registered GenByGb1");
			final stillPending = MacroState.listDefinedModules();
			requireEqual(stillPending.length, 1, "outer pending module was NOT drained by inner @:genericBuild");
			requireEqual(ResolvedModule.getModulePath(stillPending[0]), "OuterPending", "OuterPending preserved in MacroState");
			MacroState.drainDefinedModules();

			// 3. snapshotState / restoreState evicts Round-1 cache & defined modules cleanly.
			runner.restoreState(snapBeforeRound1);
			MacroState.clearDefinedModules();
			// Re-running on a fresh index must invoke DefMacro.defineAndReturn again (roundModCalls -> 2),
			// NOT serve the discarded Round-1 GenByGb1 cache entry!
			final round2Index = TyperIndex.buildHeaders([defMod]);
			final round2Loader = new ModuleLoader(classPaths, defines, round2Index, null, false, null, null,
				MacroCompilationContext.standardMacroModulesOnly(), null);
			runner.bindToIndex(round2Index, round2Loader);
			round2Loader.markResolvedAlready([defMod]);
			requireEqual(roundModCalls, 2, "restoreState evicted Round-1 cache entry so Round 2 re-ran macro");
			require(round2Index.getByFullName("GenByGb2") != null && round2Index.getByFullName("GenByGb1") == null,
				"Round 2 registered GenByGb2 without leaking discarded Round-1 GenByGb1");

			// 4. Round-2 index rebuild (`Stage3ExprMacroPass.expand` with `expandedCount > 0`) must NOT
			//    re-enqueue an already-resolved `@:genericBuild`-defined module into `rebuilt.pending`.
			final exprHelpSrc = "class ExprHelp { macro public static function constInt():haxe.macro.Expr return null; }";
			final comboSrc = [
				"@:genericBuild(DefMacro.defineAndReturn())",
				"class ComboGb {}",
				"class ComboMain {",
				"	public static var a:ComboGb;",
				"	public static function value():Int {",
				"		var b:ComboGb = null;",
				"		return ExprHelp.constInt();",
				"	}",
				"}"
			].join("\n");
			final exprHelpMod = new ResolvedModule("ExprHelp", Path.join([absRoot, "ExprHelp.hx"]), ParserStage.parse(exprHelpSrc, "ExprHelp.hx"));
			final comboMod = new ResolvedModule("ComboMain", Path.join([absRoot, "ComboMain.hx"]), ParserStage.parse(comboSrc, "ComboMain.hx"));
			final openLoader = (idx:TyperIndex) -> {
				final ldr = new ModuleLoader(classPaths, defines, idx, null, false, null, null, MacroCompilationContext.standardMacroModulesOnly(), null);
				runner.bindToIndex(idx, ldr);
				return ldr;
			};
			final passResult = Stage3ExprMacroPass.run([exprHelpMod, comboMod], session, [], openLoader);
			requireEqual(passResult.expandedCount, 1, "expression macro expanded so Round-2 index rebuild ran");
			var gen3Count = 0;
			for (m in passResult.modules)
				if (ResolvedModule.getModulePath(m) == "GenByGb3")
					gen3Count++;
			requireEqual(gen3Count, 1, "GenByGb3 appears exactly once in passResult.modules");
			// Typing ComboMain on the rebuilt index/loader hits the cached ComboGb expansion;
			// GenByGb3 is ALREADY in passResult.modules & marked resolved on passResult.loader,
			// so drainNewModules() must NOT re-enqueue GenByGb3!
			final comboInPass = [
				for (m in passResult.modules)
					if (ResolvedModule.getModulePath(m) == "ComboMain") m
			][0];
			TyperStage.typeResolvedModule(comboInPass, passResult.index, passResult.loader, true);
			final extraAfterCacheHit = passResult.loader.drainNewModules();
			for (extra in extraAfterCacheHit)
				require(ResolvedModule.getModulePath(extra) != "GenByGb3", "rebuilt Round-2 loader did not re-enqueue already-resolved GenByGb3");

			session.close();
		} catch (error:haxe.Exception) {
			deleteDirRec(root);
			throw error;
		} catch (error:String) {
			deleteDirRec(root);
			throw error;
		}
		deleteDirRec(root);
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
