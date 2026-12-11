import haxe.ds.StringMap;
import haxe.io.Path;
import haxe.macro.Expr;
import hxhx.BuildMacroPlanner;
import hxhx.CompilationRequestContext;
import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3BuildMacroPreparationError;
import hxhx.Stage3ClassBuildRunner;
import hxhx.Stage3ExprMacroPass;
import hxhx.Stage3LazyExprMacroExpander;
import hxhx.Stage3ProjectMacroPlugins.Stage3ProjectMacroPluginInputs;
import hxhx.Stage3SetupSupport;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeMetadataOverlay;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginSessionClient;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;
import hxhxmacrohost.MacroTypeWire;
import sys.FileSystem;
import sys.io.File;

/**
	End-to-end integration tests for Horizon #5 PR 2 (`@:autoBuild` / `@:build` inheritance pass,
	`TyperIndex` pre-build headers + `replaceBuiltModule`, `ModuleLoader.beforePublish`,
	`BuildMacroPlanner`, `Stage3BuildMacroSupport.applyBuiltClasses`, and `Stage3ClassBuildRunner`).

	Covers four suites using the real `MacroDeclarationPlugin.invokeBuild` + `MacroTypeWire` +
	`MacroContextHostServices` wire protocol and strict `TyperStage.typeResolvedModule`:
	1. `utest.ITest` / `TestBuilder` shape: `@:autoBuild` interface -> sub-interface (`isInterface`,
	   null return, propagation) -> `Base` (`@:depends`/`@:timeout`, `cls.meta.add(":processed")`,
	   generates `__initializeUtest__`) -> `Child extends Base` (parent-before-child ordering,
	   observes `superClass.t.get().fields.get()`, adds `override __initializeUtest__`) -> diamond
	   `Diamond implements I1, I2` (deduplicated, runs once), while `ITest` itself does NOT run;
	   plus `TyperIndex.replaceBuiltModule` published-guard check.
	2. `Issue12030` & `Issue6873` multi-class module shape: primary class inheriting `@:autoBuild`
	   alongside secondary `private class Foo` (`Issue12030Macro` transforming local `static var`)
	   and secondary `private class C` (`Issue6873Macro` calling `Context.resolveType` +
	   `Context.followWithAbstracts` on an abstract field type), preserving typedefs, type params,
	   and source ranges.
	3. Lazy loading, `Context.defineModule` subclassing a `@:autoBuild` base, and generated
	   signature dependency discovery (generated method return type referencing an unloaded module
	   that itself carries `@:build`).
	4. Field removal (`fields.filter`), multi-`@:build` chaining + `null` return metadata flush,
	   global metadata `@:build` and `@:autoBuild` rules, macro-context exclusion, circular
	   reference resilience (`CycleA` <-> `CycleB extends CycleA`), multi-round `Stage3ExprMacroPass`
	   non-double-execution without clobbering expr-macro rewrites, and server fail-closed check.
**/
class M14AutoBuildInheritanceIntegrationTest {
	static function require(condition:Bool, label:String):Void {
		if (!condition)
			throw "M14AutoBuildInheritanceIntegrationTest failed: " + label;
	}

	static function requireEqual<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw "M14AutoBuildInheritanceIntegrationTest failed ("
				+ label
				+ "): expected `"
				+ Std.string(expected)
				+ "`, got `"
				+ Std.string(actual)
				+ "`";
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

	static function standardLibraryRoot():String {
		final resolved = Stage1Args.inferStdRootForCwd(Sys.getCwd());
		require(resolved != null && resolved.length > 0, "failed to locate Haxe standard library root");
		return Path.normalize(resolved);
	}

	static function targetClassPaths(srcDir:String, stdRoot:String):Array<String> {
		return Stage3SetupSupport.projectClassPaths({
			explicitPaths: [srcDir],
			libraries: [],
			cwd: Sys.getCwd(),
			standardRoot: stdRoot,
			targetDefine: "eval"
		});
	}

	static function targetDefines():StringMap<String> {
		return Stage3SetupSupport.buildDefinesMap([], "eval", "ocaml-stage3");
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
			loadBuildMacroPlugin: impl.loadBuildNativeModule,
			runBuildDeclaration: impl.runBuildDeclaration,
			close: impl.close
		};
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

	static function main():Void {
		final stdRoot = standardLibraryRoot();
		final root = Path.normalize(".tmp/m14-auto-build-inheritance-" + Std.string(Std.int(haxe.Timer.stamp() * 1000.0)));
		ensureDirectory(root);
		try {
			test1UtestHierarchyAndDiamond(root, stdRoot);
			test2MultiClassIssue12030AndIssue6873(root, stdRoot);
			test3LazyDefineModuleAndGeneratedSigDep(root, stdRoot);
			test4RemovalChainingGlobalCycleAndMultiRound(root, stdRoot);
			test5ReviewRegressions(root, stdRoot);
		} catch (error:haxe.Exception) {
			deleteDirRec(root);
			throw error;
		} catch (error:String) {
			deleteDirRec(root);
			throw error;
		}
		deleteDirRec(root);
		Sys.println("M14_AUTO_BUILD_INHERITANCE:PASS");
	}

	/**
		Test 1: `utest.ITest` / `TestBuilder` shape + diamond deduplication + strict typing +
		`TyperIndex.replaceBuiltModule` published-module immutability guard.
	**/
	static function test1UtestHierarchyAndDiamond(root:String, stdRoot:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "t1_utest", "src"]);
		ensureDirectory(Path.join([srcDir, "utest"]));
		ensureDirectory(Path.join([srcDir, "app"]));

		File.saveContent(Path.join([srcDir, "utest", "ITest.hx"]), [
			"package utest;",
			"@:autoBuild(utest.utils.TestBuilder.build())",
			"interface ITest {}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "utest", "ISubTest.hx"]), [
			"package utest;",
			"interface ISubTest extends ITest {",
			"\tpublic function marker():Int;",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "utest", "I1.hx"]), "package utest;\ninterface I1 extends ITest {}\n");
		File.saveContent(Path.join([srcDir, "utest", "I2.hx"]), "package utest;\ninterface I2 extends ITest {}\n");
		File.saveContent(Path.join([srcDir, "app", "Base.hx"]), [
			"package app;",
			"import utest.ISubTest;",
			"@:depends(Alpha, Beta)",
			"@:timeout(500)",
			"class Base implements ISubTest {",
			"\tpublic function new() {}",
			"\tpublic function marker():Int return 1;",
			"\tpublic function testBase():Void {}",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "app", "Child.hx"]), [
			"package app;",
			"class Child extends Base {",
			"\tpublic function new() { super(); }",
			"\tpublic function testChild():Void {}",
			"\tpublic function summary():String return __initializeUtest__();",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "app", "Diamond.hx"]), [
			"package app;",
			"import utest.I1;",
			"import utest.I2;",
			"class Diamond implements I1 implements I2 {",
			"\tpublic function new() {}",
			"\tpublic function run():String return __initializeUtest__();",
			"}"
		].join("\n"));

		final calls = new Array<String>();
		final impl = new InProcMacroSession((_path:String, _id:String) -> {
			var currentHost:String->String = _ -> throw "unset";
			final types = new MacroTypeWire(req -> currentHost(req));
			final client:ProjectMacroPluginSessionClient = {
				declarations: ["utest.utils.TestBuilder.build"],
				runDeclaration: (decl:String, payload:String, host:String->String) -> {
					currentHost = host;
					types.resetRefs();
					requireEqual(decl, "utest.utils.TestBuilder.build", "t1 decl");
					return MacroDeclarationPlugin.invokeBuild(payload, 0, _ -> {
						final clsRef = switch types.getLocalType() {
							case TInst(c, _): c;
							case _: null;
						};
						require(clsRef != null, "t1 local class present");
						final cls = clsRef.get();
						final fullName = cls.pack.length == 0 ? cls.name : cls.pack.join(".") + "." + cls.name;
						calls.push(fullName + (cls.isInterface ? ":iface" : ":class"));
						if (cls.isInterface)
							return null;
						if (cls.meta.has(":processed"))
							return null;

						// Verify @:depends and @:timeout on Base.
						var tag = cls.name;
						if (cls.name == "Base") {
							final depends = cls.meta.extract(":depends");
							require(depends.length == 1 && depends[0].params.length == 2, "Base sees @:depends(Alpha, Beta)");
							final timeouts = cls.meta.extract(":timeout");
							require(timeouts.length == 1 && timeouts[0].params.length == 1, "Base sees @:timeout(500)");
							tag = "base:500";
						}
						cls.meta.add(":processed", [], cls.pos);

						// Check whether parent already declared __initializeUtest__ (proving parent ran & published first!).
						var parentHasInit = false;
						if (cls.superClass != null) {
							for (superField in cls.superClass.t.get().fields.get())
								if (superField.name == "__initializeUtest__")
									parentHasInit = true;
						}
						if (cls.name == "Child")
							require(parentHasInit, "Child must observe Base's post-build __initializeUtest__ on superClass.t.get().fields.get()");

						final fields = MacroContextWire.readOptionalFields(host(MacroContextWire.requestGetBuildFields()));
						require(fields != null, "t1 build fields present");
						final pos = MacroContextWire.readPosition(host(MacroContextWire.requestCurrentPos()));
						final access:Array<Access> = parentHasInit ? [AOverride, APublic] : [APublic];
						final bodyExpr:Expr = if (parentHasInit) {
							{
								expr: EBlock([
									{
										expr: EReturn({
											expr: EBinop(OpAdd, {
												expr: ECall({
													expr: EField({expr: EConst(CIdent("super")), pos: pos}, "__initializeUtest__"),
													pos: pos
												}, []),
												pos: pos
											}, {expr: EConst(CString("+" + tag, DoubleQuotes)), pos: pos}),
											pos: pos
										}),
										pos: pos
									}
								]),
								pos: pos
							};
						} else {
							{
								expr: EBlock([
									{
										expr: EReturn({expr: EConst(CString(tag, DoubleQuotes)), pos: pos}),
										pos: pos
									}
								]),
								pos: pos
							};
						};
						fields.push({
							name: "__initializeUtest__",
							doc: null,
							access: access,
							kind: FFun({
								args: [],
								ret: TPath({pack: [], name: "String", params: []}),
								expr: bodyExpr,
								params: []
							}),
							pos: pos,
							meta: []
						});
						return fields;
					});
				},
				close: () -> {}
			};
			return client;
		}, [srcDir]);

		final session = wrapInProcSession(impl);
		final classPaths = targetClassPaths(srcDir, stdRoot);
		final defines = targetDefines();
		MacroState.setCompilationDefines(defines);
		final macroContext = MacroCompilationContext.standardMacroModulesOnly();
		final req = CompilationRequestContext.direct();
		final runner = new Stage3ClassBuildRunner({
			runtimeMode: MacroRuntimeMode.INPROC,
			typeOnly: false,
			isServerRequest: false,
			isMacroCompilation: false,
			macroContext: macroContext,
			requestContext: req,
			pluginInputs: pluginInputs(srcDir, stdRoot),
			ensureSession: () -> session,
			ensureBuildDeclarations: (missing, s) -> {
				s.loadBuildMacroPlugin("/fake/utest_builder.cmxs", "utest.builder");
				requireEqual(missing.join(","), "utest.utils.TestBuilder.build", "t1 requested build decl");
				return null;
			}
		});

		// Deliberately pass children BEFORE parents to prove topological parent-before-child ordering!
		final orderedPaths = [
			"app.Diamond",
			"app.Child",
			"app.Base",
			"utest.ISubTest",
			"utest.I1",
			"utest.I2",
			"utest.ITest"
		];
		final rawModules = [
			for (mp in orderedPaths) {
				final file = Path.join([srcDir, mp.split(".").join("/") + ".hx"]);
				new ResolvedModule(mp, file, ParserStage.parse(File.getContent(file), file));
			}
		];
		final index = TyperIndex.buildHeaders(rawModules);
		final loader = new ModuleLoader(classPaths, defines, index, null, false, null, null, macroContext, runner.beforePublish);
		loader.markResolvedAlready(rawModules);

		// 1. ITest itself must NOT execute TestBuilder.build().
		require(calls.indexOf("utest.ITest:iface") < 0 && calls.indexOf("utest.ITest:class") < 0,
			"ITest declaring @:autoBuild must not execute the macro on itself; calls=" + calls.join(","));
		// 2. ISubTest receives cls.isInterface == true and propagates @:autoBuild to Base.
		require(calls.indexOf("utest.ISubTest:iface") >= 0, "ISubTest must run build macro with isInterface=true");
		// 3. Base runs BEFORE Child.
		final baseIdx = calls.indexOf("app.Base:class");
		final childIdx = calls.indexOf("app.Child:class");
		require(baseIdx >= 0 && childIdx > baseIdx, "Base must run before Child; calls=" + calls.join(","));
		// 4. Diamond runs ONCE (deduplicated across I1 and I2).
		var diamondCount = 0;
		for (c in calls)
			if (c == "app.Diamond:class")
				diamondCount++;
		requireEqual(diamondCount, 1, "Diamond implements I1, I2 must run @:autoBuild once");

		// 5. Verify Base metadata persisted `:processed` and propagated `@:autoBuild(...)`.
		final builtBase = index.getRegisteredModule("app.Base");
		require(builtBase != null, "built app.Base registered");
		final baseMeta = HxClassDecl.getMetadata(HxModuleDecl.getMainClass(ResolvedModule.getParsed(builtBase).getDecl()));
		require(baseMeta.indexOf("@:processed") >= 0, "Base persisted @:processed metadata");
		var baseHasAutoBuild = false;
		for (entry in baseMeta)
			if (StringTools.startsWith(entry, "@:autoBuild("))
				baseHasAutoBuild = true;
		require(baseHasAutoBuild, "Base persisted propagated @:autoBuild metadata");

		// 6. Verify strict TyperStage typing succeeds on EVERY post-build module!
		for (mp in orderedPaths) {
			final built = index.getRegisteredModule(mp);
			require(built != null, "registered module present: " + mp);
			TyperStage.typeResolvedModule(built, index, loader, true);
		}

		// 7. Verify TyperIndex.replaceBuiltModule strictly rejects replacing an already-published module!
		var replaceRejected = false;
		try {
			index.replaceBuiltModule(rawModules[0]);
		} catch (err:String) {
			replaceRejected = err.indexOf("already published") >= 0;
		}
		require(replaceRejected, "TyperIndex.replaceBuiltModule must reject already-published modules");

		session.close();
		req.close(true);
		Sys.println("T1_UTEST_HIERARCHY_DIAMOND:PASS");
	}

	/**
		Test 2: `Issue12030` & `Issue6873` multi-class module shape (main class inherits `@:autoBuild`
		AND secondary private classes run their own `@:build` macros, including non-macro static
		build modifying local `static var`, `Context.resolveType` + `Context.followWithAbstracts`,
		and preserving `typeParameters`, `sourceRange`, and `typedefs`).
	**/
	static function test2MultiClassIssue12030AndIssue6873(root:String, stdRoot:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "t2_multiclass", "src"]);
		ensureDirectory(Path.join([srcDir, "demo"]));

		File.saveContent(Path.join([srcDir, "demo", "WrappedInt.hx"]), [
			"package demo;",
			"abstract WrappedInt(Int) from Int to Int {",
			"\tpublic inline function new(v:Int) this = v;",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "demo", "TestBase.hx"]), [
			"package demo;",
			"@:autoBuild(demo.TestAutoMacro.build())",
			"class TestBase {",
			"\tpublic function new() {}",
			"}"
		].join("\n"));
		// Non-macro `public static function build()` (Issue12030Macro shape) on macro classpath.
		File.saveContent(Path.join([srcDir, "demo", "Issue12030Macro.hx"]), [
			"package demo;",
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"class Issue12030Macro {",
			"\tpublic static function build() {",
			"\t\treturn Context.getBuildFields();",
			"\t}",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "demo", "Issue6873Macro.hx"]), [
			"package demo;",
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"class Issue6873Macro {",
			"\tpublic static macro function build():Array<Field> {",
			"\t\treturn Context.getBuildFields();",
			"\t}",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "demo", "MultiClassTest.hx"]), [
			"package demo;",
			"typedef PreservedAlias<T> = { value:T };",
			"class MultiClassTest<T> extends TestBase {",
			"\tpublic var item:PreservedAlias<T>;",
			"\tpublic function new(v:T) {",
			"\t\tsuper();",
			"\t\titem = { value: v };",
			"\t}",
			"\tpublic function check():String {",
			"\t\tfinal f = new Foo();",
			"\t\tfinal c = new C();",
			"\t\treturn generatedTag() + \":\" + Std.string(f.next()) + \":\" + C.UNDERLYING + \":\" + Std.string(c.val);",
			"\t}",
			"}",
			"@:build(Issue12030Macro.build())",
			"private class Foo {",
			"\tpublic function new() {}",
			"\tpublic function next():Int {",
			"\t\tstatic var last = 0;",
			"\t\tlast += 1;",
			"\t\treturn last;",
			"\t}",
			"}",
			"@:build(Issue6873Macro.build())",
			"private class C {",
			"\tpublic var val:WrappedInt;",
			"\tpublic function new() { val = 7; }",
			"}"
		].join("\n"));

		function rewriteZeroTo42(e:Expr):Expr {
			return switch e.expr {
				case EConst(CInt("0", null)):
					{expr: EConst(CInt("42", null)), pos: e.pos};
				case EBlock(stmts):
					{expr: EBlock([for (s in stmts) rewriteZeroTo42(s)]), pos: e.pos};
				case EVars(vars):
					{
						expr: EVars([
							for (v in vars)
								{
									name: v.name,
									namePos: v.namePos,
									type: v.type,
									expr: v.expr == null ? null : rewriteZeroTo42(v.expr),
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

		final executed = new Array<String>();
		final impl = new InProcMacroSession((_path:String, _id:String) -> {
			var currentHost:String->String = _ -> throw "unset";
			final types = new MacroTypeWire(req -> currentHost(req));
			final client:ProjectMacroPluginSessionClient = {
				declarations: [
					"demo.Issue12030Macro.build",
					"demo.Issue6873Macro.build",
					"demo.TestAutoMacro.build"
				],
				runDeclaration: (decl:String, payload:String, host:String->String) -> {
					currentHost = host;
					types.resetRefs();
					executed.push(decl);
					return MacroDeclarationPlugin.invokeBuild(payload, 0, _ -> {
						final fields = MacroContextWire.readOptionalFields(host(MacroContextWire.requestGetBuildFields()));
						require(fields != null, "t2 build fields present for " + decl);
						final pos = MacroContextWire.readPosition(host(MacroContextWire.requestCurrentPos()));
						if (decl == "demo.TestAutoMacro.build") {
							fields.push({
								name: "generatedTag",
								doc: null,
								access: [APublic],
								kind: FFun({
									args: [],
									ret: TPath({pack: [], name: "String", params: []}),
									expr: {expr: EReturn({expr: EConst(CString("auto", DoubleQuotes)), pos: pos}), pos: pos},
									params: []
								}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						if (decl == "demo.Issue12030Macro.build") {
							for (f in fields) {
								switch f.kind {
									case FFun(fn) if (f.name == "next" && fn.expr != null):
										fn.expr = rewriteZeroTo42(fn.expr);
									case _:
								}
							}
							return fields;
						}
						if (decl == "demo.Issue6873Macro.build") {
							var valType:Null<ComplexType> = null;
							for (f in fields) {
								if (f.name == "val") {
									switch f.kind {
										case FVar(ct, _): valType = ct;
										case _:
									}
								}
							}
							require(valType != null, "Issue6873 C.val ComplexType present");
							final resolved = types.resolveType(valType, pos);
							final followed = types.followWithAbstracts(resolved, false);
							final followedName = types.toString(followed);
							requireEqual(followedName, "Int", "WrappedInt followWithAbstracts resolves to Int");
							fields.push({
								name: "UNDERLYING",
								doc: null,
								access: [APublic, AStatic, AFinal],
								kind: FVar(TPath({pack: [], name: "String", params: []}), {
									expr: EConst(CString(followedName, DoubleQuotes)),
									pos: pos
								}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						throw "unexpected t2 build macro: " + decl;
					});
				},
				close: () -> {}
			};
			return client;
		}, [srcDir]);

		final session = wrapInProcSession(impl);
		final classPaths = targetClassPaths(srcDir, stdRoot);
		final defines = targetDefines();
		MacroState.setCompilationDefines(defines);
		final macroContext = MacroCompilationContext.standardMacroModulesOnly();
		final req = CompilationRequestContext.direct();
		final runner = new Stage3ClassBuildRunner({
			runtimeMode: MacroRuntimeMode.INPROC,
			typeOnly: false,
			isServerRequest: false,
			isMacroCompilation: false,
			macroContext: macroContext,
			requestContext: req,
			pluginInputs: pluginInputs(srcDir, stdRoot),
			ensureSession: () -> session,
			ensureBuildDeclarations: (_missing, s) -> {
				s.loadBuildMacroPlugin("/fake/t2.cmxs", "t2.plugin");
				return null;
			}
		});

		final multiFile = Path.join([srcDir, "demo", "MultiClassTest.hx"]);
		final multiMod = new ResolvedModule("demo.MultiClassTest", multiFile, ParserStage.parse(File.getContent(multiFile), multiFile));
		final origMain = HxModuleDecl.getMainClass(ResolvedModule.getParsed(multiMod).getDecl());
		final origRange = HxClassDecl.getSourceRange(origMain);
		require(origRange != null, "original MultiClassTest has sourceRange");

		final index = TyperIndex.buildHeaders([multiMod]);
		final loader = new ModuleLoader(classPaths, defines, index, null, false, null, null, macroContext, runner.beforePublish);
		loader.markResolvedAlready([multiMod]);

		requireEqual(executed.join(","), "demo.TestAutoMacro.build,demo.Issue12030Macro.build,demo.Issue6873Macro.build",
			"all three classes in MultiClassTest ran their respective build macros");

		final builtMod = index.getRegisteredModule("demo.MultiClassTest");
		require(builtMod != null, "built demo.MultiClassTest registered");
		final builtDecl = ResolvedModule.getParsed(builtMod).getDecl();
		// Verify typedefs, typeParameters, and sourceRange were preserved!
		requireEqual(HxModuleDecl.getTypedefs(builtDecl).length, 1, "typedef PreservedAlias preserved on rebuilt module");
		final builtMain = HxModuleDecl.getMainClass(builtDecl);
		requireEqual(HxClassDecl.getTypeParameters(builtMain).length, 1, "type parameter <T> preserved on MultiClassTest");
		final builtRange = HxClassDecl.getSourceRange(builtMain);
		require(builtRange != null && builtRange.start == origRange.start && builtRange.end == origRange.end, "sourceRange preserved on MultiClassTest");

		// Verify Foo.next() kept local `static var last = 42`!
		var fooCls:Null<HxClassDecl> = null;
		for (cls in HxModuleDecl.getClasses(builtDecl))
			if (HxClassDecl.getName(cls) == "Foo")
				fooCls = cls;
		require(fooCls != null, "private class Foo present");
		var nextFn:Null<HxFunctionDecl> = null;
		for (fn in HxClassDecl.getFunctions(fooCls))
			if (HxFunctionDecl.getName(fn) == "next")
				nextFn = fn;
		require(nextFn != null, "Foo.next() present");
		final stmts = HxFunctionDecl.getBody(nextFn);
		require(stmts.length == 3, "Foo.next() has 3 statements");
		switch stmts[0] {
			case SVar("last", _, EInt(42), _, meta):
				require(meta != null && meta.indexOf("__hxhx_local_static") >= 0, "Foo.next() preserved __hxhx_local_static");
			case other:
				require(false, "expected SVar(last, 42, local_static), got " + Std.string(other));
		}

		// Strict typing of MultiClassTest (and its lazily discovered TestBase / WrappedInt) must succeed!
		for (m in loader.drainNewModules())
			TyperStage.typeResolvedModule(m, index, loader, true);
		TyperStage.typeResolvedModule(builtMod, index, loader, true);

		session.close();
		req.close(true);
		Sys.println("T2_MULTICLASS_ISSUE12030_6873:PASS");
	}

	/**
		Test 3: Lazy loading (`import lazy.*;`), `Context.defineModule` creating a subclass of an
		`@:autoBuild` base (`UnitBuilder.generateSpec` shape), AND a build-macro-generated method
		return type referencing an unloaded module (`extra.ExtraRetModule.GeneratedRet`) that
		itself has `@:build`!
	**/
	static function test3LazyDefineModuleAndGeneratedSigDep(root:String, stdRoot:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "t3_lazy_define", "src"]);
		ensureDirectory(Path.join([srcDir, "base"]));
		ensureDirectory(Path.join([srcDir, "lazy"]));
		ensureDirectory(Path.join([srcDir, "extra"]));

		File.saveContent(Path.join([srcDir, "base", "AutoBase.hx"]), [
			"package base;",
			"@:autoBuild(base.SpecAutoMacro.build())",
			"class AutoBase {",
			"\tpublic function new() {}",
			"}"
		].join("\n"));
		// Unloaded module referenced ONLY by a method return type generated by SpecAutoMacro,
		// AND itself carrying `@:build(extra.RetMacro.build())` to add `public var label:String`!
		File.saveContent(Path.join([srcDir, "extra", "ExtraRetModule.hx"]), [
			"package extra;",
			"class ExtraRetModule {}",
			"@:build(extra.RetMacro.build())",
			"class GeneratedRet {",
			"\tpublic function new() {}",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "lazy", "LazyChild.hx"]), [
			"package lazy;",
			"import base.AutoBase;",
			"class LazyChild extends AutoBase {",
			"\tpublic function new() { super(); }",
			"\tpublic function readLabel():String return generatedInit().label;",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "SpecDefiner.hx"]), [
			"import haxe.macro.Expr;",
			"class SpecDefiner {",
			"\tpublic static macro function genSpec():Expr return macro null;",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "Main.hx"]), [
			"import lazy.*;",
			"class Main {",
			"\tpublic static function main():Void {",
			"\t\tfinal l = new LazyChild();",
			"\t\tfinal a:String = l.readLabel();",
			"\t\tfinal b:String = SpecDefiner.genSpec();",
			"\t\ttrace(a + b);",
			"\t}",
			"}"
		].join("\n"));

		final builtClasses = new Array<String>();
		final impl = new InProcMacroSession((_path:String, pluginId:String) -> {
			var currentHost:String->String = _ -> throw "unset";
			final types = new MacroTypeWire(req -> currentHost(req));
			if (pluginId == "t3.expr") {
				final exprClient:ProjectMacroPluginSessionClient = {
					declarations: ["SpecDefiner.genSpec"],
					runDeclaration: (decl:String, _payload:String, host:String->String) -> {
						requireEqual(decl, "SpecDefiner.genSpec", "t3 expr decl");
						final pos:Position = {file: "SpecDefiner.hx", min: 0, max: 0};
						// Define `unit.spec.TestGenerated extends base.AutoBase` via Context.defineModule!
						final def:TypeDefinition = {
							pack: ["unit", "spec"],
							name: "TestGenerated",
							pos: pos,
							kind: TDClass({pack: ["base"], name: "AutoBase", params: []}, [], false, false, false),
							fields: [
								{
									name: "new",
									access: [APublic],
									kind: FFun({
										args: [],
										ret: null,
										expr: {expr: EBlock([{expr: ECall({expr: EConst(CIdent("super")), pos: pos}, []), pos: pos}]), pos: pos},
										params: []
									}),
									pos: pos,
									meta: []
								},
								{
									name: "readDefined",
									access: [APublic],
									kind: FFun({
										args: [],
										ret: TPath({pack: [], name: "String", params: []}),
										expr: {
											expr: EReturn({
												expr: EField({expr: ECall({expr: EConst(CIdent("generatedInit")), pos: pos}, []), pos: pos}, "label"),
												pos: pos
											}),
											pos: pos
										},
										params: []
									}),
									pos: pos,
									meta: []
								}
							],
							meta: [],
							params: []
						};
						MacroContextWire.readUnit(host(MacroContextWire.requestDefineModule("unit.spec.TestGenerated", [def], null, null)));
						final callNew:Expr = {
							expr: ECall({
								expr: EField({
									expr: ENew({pack: ["unit", "spec"], name: "TestGenerated", params: []}, []),
									pos: pos
								}, "readDefined"),
								pos: pos
							}, []),
							pos: pos
						};
						return MacroSyntaxWire.encodeResult(callNew);
					},
					close: () -> {}
				};
				return exprClient;
			}
			final buildClient:ProjectMacroPluginSessionClient = {
				declarations: ["base.SpecAutoMacro.build", "extra.RetMacro.build"],
				runDeclaration: (decl:String, payload:String, host:String->String) -> {
					currentHost = host;
					types.resetRefs();
					return MacroDeclarationPlugin.invokeBuild(payload, 0, _ -> {
						final clsRef = switch types.getLocalType() {
							case TInst(c, _): c;
							case _: null;
						};
						require(clsRef != null, "t3 local class present");
						final cls = clsRef.get();
						builtClasses.push(cls.module + ":" + cls.name + ":" + decl);
						final fields = MacroContextWire.readOptionalFields(host(MacroContextWire.requestGetBuildFields()));
						require(fields != null, "t3 build fields present");
						final pos = MacroContextWire.readPosition(host(MacroContextWire.requestCurrentPos()));
						if (decl == "base.SpecAutoMacro.build") {
							// Generate `public function generatedInit():extra.ExtraRetModule.GeneratedRet`
							fields.push({
								name: "generatedInit",
								doc: null,
								access: [APublic],
								kind: FFun({
									args: [],
									ret: TPath({
										pack: ["extra"],
										name: "ExtraRetModule",
										sub: "GeneratedRet",
										params: []
									}),
									expr: {
										expr: EReturn({
											expr: ENew({
												pack: ["extra"],
												name: "ExtraRetModule",
												sub: "GeneratedRet",
												params: []
											}, []),
											pos: pos
										}),
										pos: pos
									},
									params: []
								}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						if (decl == "extra.RetMacro.build") {
							fields.push({
								name: "label",
								doc: null,
								access: [APublic],
								kind: FVar(TPath({pack: [], name: "String", params: []}), {
									expr: EConst(CString("from-generated-ret", DoubleQuotes)),
									pos: pos
								}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						throw "unexpected t3 build macro: " + decl;
					});
				},
				close: () -> {}
			};
			return buildClient;
		}, [srcDir]);

		final session = wrapInProcSession(impl);
		session.loadProjectMacroPlugin("/fake/t3_expr.cmxs", "t3.expr");
		final classPaths = targetClassPaths(srcDir, stdRoot);
		final defines = targetDefines();
		MacroState.setCompilationDefines(defines);
		final macroContext = MacroCompilationContext.standardMacroModulesOnly();
		final req = CompilationRequestContext.direct();
		final runner = new Stage3ClassBuildRunner({
			runtimeMode: MacroRuntimeMode.INPROC,
			typeOnly: false,
			isServerRequest: false,
			isMacroCompilation: false,
			macroContext: macroContext,
			requestContext: req,
			pluginInputs: pluginInputs(srcDir, stdRoot),
			ensureSession: () -> session,
			ensureBuildDeclarations: (_missing, s) -> {
				s.loadBuildMacroPlugin("/fake/t3_build.cmxs", "t3.build");
				return null;
			}
		});

		// Resolve ONLY Main + SpecDefiner eagerly: `lazy.LazyChild` and `extra.ExtraRetModule` are NOT resolved yet!
		final resolved = ResolverStage.parseProjectRoots(classPaths, ["Main", "SpecDefiner"], defines, null, macroContext);
		for (m in resolved) {
			final mp = ResolvedModule.getModulePath(m);
			require(mp != "lazy.LazyChild" && mp != "extra.ExtraRetModule", "expected lazy/extra unresolved initially, got " + mp);
		}

		function openLoader(idx:TyperIndex):ModuleLoader {
			return new ModuleLoader(classPaths, defines, idx, null, false, null, null, macroContext, runner.beforePublish);
		}

		final setup = Stage3ExprMacroPass.prepare(resolved, openLoader);
		final pass = Stage3ExprMacroPass.expand(resolved, setup, session, [], openLoader);
		final index = pass.index;
		final loader = pass.loader;

		// `unit.spec.TestGenerated` was defined by `SpecDefiner.genSpec()`, built by inherited
		// `base.SpecAutoMacro.build`, and triggered `extra.ExtraRetModule` load + `extra.RetMacro.build`!
		require(builtClasses.indexOf("unit.spec.TestGenerated:TestGenerated:base.SpecAutoMacro.build") >= 0,
			"Context.defineModule subclass ran inherited @:autoBuild; built=" + builtClasses.join(","));
		require(builtClasses.indexOf("extra.ExtraRetModule:GeneratedRet:extra.RetMacro.build") >= 0,
			"generated return type module extra.ExtraRetModule loaded and ran its own @:build; built=" + builtClasses.join(","));
		require(builtClasses.indexOf("lazy.LazyChild:LazyChild:base.SpecAutoMacro.build") < 0, "lazy.LazyChild should still be unloaded before typing Main");

		// Now type all pass modules (which lazily loads `lazy.LazyChild` during typing of `Main`!).
		final toType = pass.modules.copy();
		var cursor = 0;
		while (cursor < toType.length) {
			final current = toType[cursor++];
			TyperStage.typeResolvedModule(current, index, loader, true);
			for (nm in loader.drainNewModules())
				toType.push(nm);
		}
		require(builtClasses.indexOf("lazy.LazyChild:LazyChild:base.SpecAutoMacro.build") >= 0,
			"lazily loaded LazyChild ran inherited @:autoBuild before typing; built=" + builtClasses.join(","));

		session.close();
		req.close(true);
		Sys.println("T3_LAZY_DEFINE_GENERATED_SIG_DEP:PASS");
	}

	/**
		Test 4: Field removal (`fields.filter`), multi-`@:build` chaining + `null` return metadata
		flush, global metadata `@:build` + `@:autoBuild`, macro-context exclusion, circular
		reference resilience, multi-round `Stage3ExprMacroPass` non-double-execution without
		clobbering expr-macro rewrites, and compilation-server fail-closed check.
	**/
	static function test4RemovalChainingGlobalCycleAndMultiRound(root:String, stdRoot:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "t4_edge", "src"]);
		final macroOnlyDir = Path.join([root, "t4_edge", "macro_only"]);
		ensureDirectory(Path.join([srcDir, "glob"]));
		ensureDirectory(srcDir);
		ensureDirectory(macroOnlyDir);

		// 4a. Field removal + multi-@:build chaining + null-return metadata persistence.
		File.saveContent(Path.join([srcDir, "Chained.hx"]), [
			"@:build(ChainMacros.step1())",
			"@:build(ChainMacros.step2())",
			"@:build(ChainMacros.step3Null())",
			"class Chained {",
			"\tpublic var dropMe:Int = 1;",
			"\tpublic var keepMe:Int = 2;",
			"\tpublic function new() {}",
			"\tpublic function sum():Int return keepMe + fromStep1 + fromStep2 + ExprMacro.addTen();",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "ExprMacro.hx"]), [
			"import haxe.macro.Expr;",
			"class ExprMacro {",
			"\tpublic static macro function addTen():Expr return macro 10;",
			"}"
		].join("\n"));

		// 4b. Global metadata `@:autoBuild` (must NOT run on GlobalAutoBase, MUST run on GlobalAutoSub)
		//     and global metadata `@:build` (MUST run on DirectTarget).
		File.saveContent(Path.join([srcDir, "glob", "GlobalAutoBase.hx"]), "package glob;\nclass GlobalAutoBase { public function new() {} }\n");
		File.saveContent(Path.join([srcDir, "glob", "GlobalAutoSub.hx"]), [
			"package glob;",
			"class GlobalAutoSub extends GlobalAutoBase {",
			"\tpublic function new() { super(); }",
			"\tpublic function readGlobal():Int return GLOBAL_VAL;",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "glob", "DirectTarget.hx"]), [
			"package glob;",
			"class DirectTarget {",
			"\tpublic function new() {}",
			"\tpublic function readGlobal():Int return GLOBAL_VAL;",
			"}"
		].join("\n"));

		// 4c. Circular type reference between `CycleA` and `CycleB extends CycleA`.
		File.saveContent(Path.join([srcDir, "CycleA.hx"]), [
			"@:autoBuild(CycleMacros.build())",
			"class CycleA {",
			"\tpublic var refB:Null<CycleB>;",
			"\tpublic function new() { refB = null; }",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "CycleB.hx"]), [
			"class CycleB extends CycleA {",
			"\tpublic function new() { super(); }",
			"\tpublic function checkCycle():Int return CYCLE_MARK;",
			"}"
		].join("\n"));

		// 4d. Macro-context module (must be skipped!).
		final macroModFile = Path.join([macroOnlyDir, "MacroSkipped.hx"]);
		File.saveContent(macroModFile, "@:build(ChainMacros.step1())\nclass MacroSkipped {}\n");

		MacroState.registerGlobalMetadata("glob.GlobalAutoBase", "@:autoBuild(GlobalMacros.apply())", false, true, false);
		MacroState.registerGlobalMetadata("glob.DirectTarget", "@:build(GlobalMacros.apply())", false, true, false);

		final buildCalls = new Array<String>();
		final impl = new InProcMacroSession((_path:String, pluginId:String) -> {
			var currentHost:String->String = _ -> throw "unset";
			final types = new MacroTypeWire(req -> currentHost(req));
			if (pluginId == "t4.expr") {
				final exprClient:ProjectMacroPluginSessionClient = {
					declarations: ["ExprMacro.addTen"],
					runDeclaration: (_decl:String, _payload:String, _host:String->String) -> {
						final pos:Position = {file: "Chained.hx", min: 0, max: 0};
						return MacroSyntaxWire.encodeResult({expr: EConst(CInt("10", null)), pos: pos});
					},
					close: () -> {}
				};
				return exprClient;
			}
			final buildClient:ProjectMacroPluginSessionClient = {
				declarations: [
					"ChainMacros.step1",
					"ChainMacros.step2",
					"ChainMacros.step3Null",
					"CycleMacros.build",
					"GlobalMacros.apply"
				],
				runDeclaration: (decl:String, payload:String, host:String->String) -> {
					currentHost = host;
					types.resetRefs();
					return MacroDeclarationPlugin.invokeBuild(payload, 0, _ -> {
						final clsRef = switch types.getLocalType() {
							case TInst(c, _): c;
							case _: null;
						};
						require(clsRef != null, "t4 local class present");
						final cls = clsRef.get();
						final fullName = cls.pack.length == 0 ? cls.name : cls.pack.join(".") + "." + cls.name;
						buildCalls.push(fullName + ":" + decl);
						final fields = MacroContextWire.readOptionalFields(host(MacroContextWire.requestGetBuildFields()));
						require(fields != null, "t4 build fields present");
						final pos = MacroContextWire.readPosition(host(MacroContextWire.requestCurrentPos()));
						if (decl == "ChainMacros.step1") {
							final filtered = fields.filter(f -> f.name != "dropMe");
							filtered.push({
								name: "fromStep1",
								doc: null,
								access: [APublic],
								kind: FVar(TPath({pack: [], name: "Int", params: []}), {expr: EConst(CInt("3", null)), pos: pos}),
								pos: pos,
								meta: []
							});
							return filtered;
						}
						if (decl == "ChainMacros.step2") {
							var sawDropMe = false;
							var sawStep1 = false;
							for (f in fields) {
								if (f.name == "dropMe")
									sawDropMe = true;
								if (f.name == "fromStep1")
									sawStep1 = true;
							}
							require(!sawDropMe && sawStep1, "step2 sees step1's removal of dropMe and addition of fromStep1");
							fields.push({
								name: "fromStep2",
								doc: null,
								access: [APublic],
								kind: FVar(TPath({pack: [], name: "Int", params: []}), {expr: EConst(CInt("4", null)), pos: pos}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						if (decl == "ChainMacros.step3Null") {
							cls.meta.add(":touchedByNull", [], cls.pos);
							return null;
						}
						if (decl == "GlobalMacros.apply") {
							fields.push({
								name: "GLOBAL_VAL",
								doc: null,
								access: [APublic, AStatic, AFinal],
								kind: FVar(TPath({pack: [], name: "Int", params: []}), {expr: EConst(CInt("99", null)), pos: pos}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						if (decl == "CycleMacros.build") {
							// Query CycleA while building CycleB to verify no cycle recursion or missing header!
							final aType = types.getType("CycleA");
							require(aType != null, "CycleB build macro resolves CycleA");
							fields.push({
								name: "CYCLE_MARK",
								doc: null,
								access: [APublic, AStatic, AFinal],
								kind: FVar(TPath({pack: [], name: "Int", params: []}), {expr: EConst(CInt("7", null)), pos: pos}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						throw "unexpected t4 decl: " + decl;
					});
				},
				close: () -> {}
			};
			return buildClient;
		}, [srcDir]);

		final session = wrapInProcSession(impl);
		session.loadProjectMacroPlugin("/fake/t4_expr.cmxs", "t4.expr");
		final classPaths = targetClassPaths(srcDir, stdRoot);
		final defines = targetDefines();
		MacroState.setCompilationDefines(defines);
		final absMacroOnly = FileSystem.absolutePath(macroOnlyDir);
		final macroContext = MacroCompilationContext.forMacroClassPaths([absMacroOnly], classPaths.concat([absMacroOnly]));
		final req = CompilationRequestContext.direct();
		final runner = new Stage3ClassBuildRunner({
			runtimeMode: MacroRuntimeMode.INPROC,
			typeOnly: false,
			isServerRequest: false,
			isMacroCompilation: false,
			macroContext: macroContext,
			requestContext: req,
			pluginInputs: pluginInputs(srcDir, stdRoot),
			ensureSession: () -> session,
			ensureBuildDeclarations: (_missing, s) -> {
				s.loadBuildMacroPlugin("/fake/t4_build.cmxs", "t4.build");
				return null;
			}
		});

		final modulePaths = [
			"Chained",
			"ExprMacro",
			"glob.GlobalAutoSub",
			"glob.GlobalAutoBase",
			"glob.DirectTarget",
			"CycleB",
			"CycleA"
		];
		final rawModules = [
			for (mp in modulePaths) {
				final file = Path.join([srcDir, mp.split(".").join("/") + ".hx"]);
				new ResolvedModule(mp, file, ParserStage.parse(File.getContent(file), file));
			}
		];
		rawModules.push(new ResolvedModule("MacroSkipped", FileSystem.absolutePath(macroModFile),
			ParserStage.parse(File.getContent(macroModFile), FileSystem.absolutePath(macroModFile))));

		function openLoader(idx:TyperIndex):ModuleLoader {
			return new ModuleLoader(classPaths, defines, idx, null, false, null, null, macroContext, runner.beforePublish);
		}

		// Run Stage3ExprMacroPass.prepare + expand (expands `ExprMacro.addTen()` inside `Chained`
		// and rebuilds TyperIndex + ModuleLoader via `rebuilt.markResolvedAlready(modules)`!).
		final setup = Stage3ExprMacroPass.prepare(rawModules, openLoader);
		final snap = runner.snapshotPreparedModules();
		final pass1 = Stage3ExprMacroPass.expand(rawModules, setup, session, [], openLoader);
		requireEqual(pass1.expandedCount, 1, "ExprMacro.addTen expanded once in Chained");

		// Simulate a second round (`freshSetup` + `restorePreparedModules(snap)`) to prove root
		// build macros do NOT re-execute AND expression-macro rewrites are preserved!
		runner.restorePreparedModules(snap);
		final round2Index = TyperIndex.buildHeaders(pass1.modules);
		final round2Loader = openLoader(round2Index);
		round2Loader.markResolvedAlready(pass1.modules);

		// Verify exact execution trace:
		// 1. Chained ran step1, step2, step3Null ONCE each (never re-run on index rebuild or Round 2!).
		var step1Count = 0;
		var step2Count = 0;
		var step3Count = 0;
		for (entry in buildCalls) {
			if (entry == "Chained:ChainMacros.step1")
				step1Count++;
			if (entry == "Chained:ChainMacros.step2")
				step2Count++;
			if (entry == "Chained:ChainMacros.step3Null")
				step3Count++;
		}
		requireEqual(step1Count, 1, "ChainMacros.step1 ran exactly once across prepare + rebuild + round2");
		requireEqual(step2Count, 1, "ChainMacros.step2 ran exactly once across prepare + rebuild + round2");
		requireEqual(step3Count, 1, "ChainMacros.step3Null ran exactly once across prepare + rebuild + round2");

		// 2. Verify dropMe was removed, fromStep1/fromStep2 added, `:touchedByNull` persisted,
		//    AND `ExprMacro.addTen()` expansion (`10`) survived the rebuild!
		final finalChained = round2Index.getRegisteredModule("Chained");
		require(finalChained != null, "Chained registered after round2");
		final chainedCls = HxModuleDecl.getMainClass(ResolvedModule.getParsed(finalChained).getDecl());
		final fieldNames = [for (f in HxClassDecl.getFields(chainedCls)) HxFieldDecl.getName(f)];
		require(fieldNames.indexOf("dropMe") < 0, "dropMe was removed by fields.filter");
		require(fieldNames.indexOf("keepMe") >= 0 && fieldNames.indexOf("fromStep1") >= 0 && fieldNames.indexOf("fromStep2") >= 0,
			"keepMe, fromStep1, fromStep2 present on Chained");
		require(HxClassDecl.getMetadata(chainedCls).indexOf("@:touchedByNull") >= 0, "null-returning step3Null persisted @:touchedByNull");

		// 3. GlobalAutoBase did NOT run GlobalMacros.apply; GlobalAutoSub and DirectTarget DID!
		require(buildCalls.indexOf("glob.GlobalAutoBase:GlobalMacros.apply") < 0, "global @:autoBuild must not execute on GlobalAutoBase itself");
		require(buildCalls.indexOf("glob.GlobalAutoSub:GlobalMacros.apply") >= 0, "global @:autoBuild propagated to GlobalAutoSub");
		require(buildCalls.indexOf("glob.DirectTarget:GlobalMacros.apply") >= 0, "global @:build executed on DirectTarget");

		// 4. CycleA did NOT run CycleMacros.build; CycleB DID without crashing/looping!
		require(buildCalls.indexOf("CycleA:CycleMacros.build") < 0, "CycleA declaring @:autoBuild did not run on itself");
		require(buildCalls.indexOf("CycleB:CycleMacros.build") >= 0, "CycleB ran inherited @:autoBuild despite CycleA <-> CycleB cycle");

		// 5. MacroSkipped (in macroContext) was skipped!
		for (entry in buildCalls)
			require(!StringTools.startsWith(entry, "MacroSkipped:"), "macro-context module must not execute @:build");

		// 6. Strict typing of every target module in round2 succeeds (proving `ExprMacro.addTen()`
		//    stayed expanded as `10` and `dropMe` removal + generated fields all typecheck!).
		for (m in pass1.modules) {
			if (ResolvedModule.getModulePath(m) == "MacroSkipped")
				continue;
			final reg = round2Index.getRegisteredModule(ResolvedModule.getModulePath(m));
			TyperStage.typeResolvedModule(reg != null ? reg : m, round2Index, round2Loader, true);
		}

		// 7. Server mode (`isServerRequest = true`) MUST fail closed via Stage3BuildMacroPlugins!
		final serverReq = CompilationRequestContext.server(7);
		final serverRunner = new Stage3ClassBuildRunner({
			runtimeMode: MacroRuntimeMode.INPROC,
			typeOnly: false,
			isServerRequest: true,
			isMacroCompilation: false,
			macroContext: MacroCompilationContext.standardMacroModulesOnly(),
			requestContext: serverReq,
			pluginInputs: pluginInputs(srcDir, stdRoot),
			ensureSession: () -> session
		});
		final serverIndex = TyperIndex.buildHeaders([rawModules[0]]);
		final serverLoader = new ModuleLoader(classPaths, defines, serverIndex, null, false, null, null, MacroCompilationContext.standardMacroModulesOnly(),
			serverRunner.beforePublish);
		var serverErr:Null<String> = null;
		try {
			serverLoader.markResolvedAlready([rawModules[0]]);
		} catch (failure:Stage3BuildMacroPreparationError) {
			serverErr = failure.message;
		}
		require(serverErr != null && serverErr.indexOf("compilation server") >= 0,
			"server mode must fail closed on project @:build, got: " + Std.string(serverErr));
		serverReq.close(false);

		session.close();
		req.close(true);
		MacroState.reset();
		Sys.println("T4_REMOVAL_CHAINING_GLOBAL_CYCLE_MULTIROUND:PASS");
	}

	/**
		Test 5: Targeted regression tests covering all PR 2 review findings:
		- Blocking #1a/#1b: Re-entrant `ModuleLoader.prepareSignatureDependencies` (`Main` `@:build`
		  calling `Context.getType("Helper")` where `Helper -> Main`, AND generating a field returning
		  unloaded `Extra` where `Extra -> Main`).
		- Blocking #2: Root `@:build` calling `Context.defineModule` survives `Stage3ExprMacroPass.expand`
		  + `TyperIndex` rebuild when an expression macro also expands in the same compile.
		- Blocking #3: Intra-module inheritance (`IntraBase` + `IntraChild extends IntraBase` in ONE
		  `.hx` file, plus plain non-built `PlainIntraBase` + `PlainIntraChild`) sees real parent fields
		  and post-build `__initializeUtest__` on `superClass.t.get().fields.get()`.
		- Blocking #4: `Stage3LazyExprMacroExpander.expandBatch` on a lazily loaded module carrying
		  BOTH `@:build` AND an expression macro call rebinds cleanly without stale pre-build ASTs.
		- Blocking #5: `BuildMacroPlanner.extractFromMetadataText` handles `"@:keep @:build(...)"`
		  and `"@:build @:build(...)"` without skipping the build entry.
		- Important #6-#11 & NIT #13: Malformed `@:build` wrapped in `Stage3BuildMacroPreparationError`,
		  callee qualification & owner resolution edge cases (parenthesized callee, comments,
		  same-module-before-import precedence, relative & imported secondary types, redundant
		  `Mod.Mod.build`), fail-closed `@:build` on `enum`, overlay cleanup on exception &
		  snapshot/restore rollback, inherited -> global -> direct `@:build` order, and body-mutation
		  digest sensitivity.
	**/
	static function test5ReviewRegressions(root:String, stdRoot:String):Void {
		MacroState.reset();

		// --- 5A. Blocking #5: extractFromMetadataText after bare metadata ---
		final m1 = BuildMacroPlanner.extractFromMetadataText("@:keep @:build(M.build())");
		requireEqual(m1.buildExprs.join(","), "M.build()", "5A @:keep followed by @:build");
		final m2 = BuildMacroPlanner.extractFromMetadataText("@foo @:build(A.b()) @:keep @:autoBuild(C.d())");
		requireEqual(m2.buildExprs.join(","), "A.b()", "5A @foo followed by @:build");
		requireEqual(m2.autoBuildExprs.join(","), "C.d()", "5A @:keep followed by @:autoBuild");
		final m3 = BuildMacroPlanner.extractFromMetadataText("@:build @:build(E.f())");
		requireEqual(m3.buildExprs.join(","), "E.f()", "5A bare @:build followed by @:build(...)");

		// --- 5B. Important #7: Callee qualification & owner resolution edge cases ---
		final src7 = Path.join([root, "t5_planner", "src"]);
		ensureDirectory(Path.join([src7, "pkg"]));
		ensureDirectory(Path.join([src7, "other"]));
		File.saveContent(Path.join([src7, "pkg", "HelperMod.hx"]), [
			"package pkg;",
			"class HelperMod {",
			"\tpublic static function build():Array<haxe.macro.Expr.Field> return null;",
			"}",
			"class SubMacro {",
			"\tpublic static function build():Array<haxe.macro.Expr.Field> return null;",
			"}"
		].join("\n"));
		File.saveContent(Path.join([src7, "other", "Shadow.hx"]), [
			"package other;",
			"class Shadow {",
			"\tpublic static function build():Array<haxe.macro.Expr.Field> return null;",
			"}"
		].join("\n"));
		final callerFile = Path.join([src7, "pkg", "Caller.hx"]);
		final callerSrc = [
			"package pkg;",
			"import other.Shadow;",
			"import pkg.HelperMod;",
			"class Caller {}",
			"class Shadow {}"
		].join("\n");
		File.saveContent(callerFile, callerSrc);
		final callerMod = new ResolvedModule("pkg.Caller", callerFile, ParserStage.parse(callerSrc, callerFile));
		final emptyIdx = TyperIndex.buildHeaders([callerMod]);
		// 7.1 Parenthesized callee & leading block comment before `(`
		final cParen = BuildMacroPlanner.parseBuildCallExpr("(HelperMod.build)(1, 2)", callerMod, "pkg.Caller", emptyIdx, [src7], true);
		requireEqual(cParen.declarationKey, "pkg.HelperMod.build", "7.1 parenthesized callee key");
		requireEqual(cParen.rawExpr, "pkg.HelperMod.build(1, 2)", "7.1 parenthesized callee qualifiedRaw");
		final cComment = BuildMacroPlanner.parseBuildCallExpr("/* (ignored) */ HelperMod.build(3)", callerMod, "pkg.Caller", emptyIdx, [src7], true);
		requireEqual(cComment.declarationKey, "pkg.HelperMod.build", "7.1 leading comment callee key");
		requireEqual(cComment.rawExpr, "pkg.HelperMod.build(3)", "7.1 leading comment qualifiedRaw");
		// 7.2 Same-module declaration beats explicit import
		final cSame = BuildMacroPlanner.parseBuildCallExpr("Shadow.build()", callerMod, "pkg.Caller", emptyIdx, [src7], false);
		requireEqual(cSame.declarationKey, "pkg.Caller.Shadow.build", "7.2 same-module class beats import");
		// 7.3 Relative secondary type in same package (`HelperMod.SubMacro.build()` without explicit import of SubMacro)
		final noImpFile = Path.join([src7, "pkg", "NoImp.hx"]);
		final noImpSrc = "package pkg;\nclass NoImp {}\n";
		File.saveContent(noImpFile, noImpSrc);
		final noImpMod = new ResolvedModule("pkg.NoImp", noImpFile, ParserStage.parse(noImpSrc, noImpFile));
		final cRelSub = BuildMacroPlanner.parseBuildCallExpr("HelperMod.SubMacro.build()", noImpMod, "pkg.NoImp", emptyIdx, [src7], false);
		requireEqual(cRelSub.declarationKey, "pkg.HelperMod.SubMacro.build", "7.3 relative secondary type in same package");
		// 7.4 Imported secondary type (`import pkg.HelperMod;` + `SubMacro.build()` when HelperMod not in TyperIndex)
		final cImpSub = BuildMacroPlanner.parseBuildCallExpr("SubMacro.build()", callerMod, "pkg.Caller", emptyIdx, [src7], false);
		requireEqual(cImpSub.declarationKey, "pkg.HelperMod.SubMacro.build", "7.4 imported secondary type via module import");
		// 7.5 Redundant `Mod.Mod.build()` (Issue9271 shape)
		final cDup = BuildMacroPlanner.parseBuildCallExpr("pkg.HelperMod.HelperMod.build()", noImpMod, "pkg.NoImp", emptyIdx, [src7], false);
		requireEqual(cDup.declarationKey, "pkg.HelperMod.build", "7.5 redundant pkg.Mod.Mod normalized to pkg.Mod");

		// --- 5C. Blocking #1a/#1b (Re-entrant prepareSignatureDependencies), Blocking #2 (root @:build defineModule + expr macro rebuild),
		//         Blocking #3 (intra-module inheritance), Blocking #4 (lazy @:build + expr macro), Important #6/#8/#9/#11, NIT #13 ---
		final srcDir = Path.join([root, "t5_runtime", "src"]);
		ensureDirectory(Path.join([srcDir, "lazy"]));
		ensureDirectory(srcDir);

		// Blocking #1a + #1b: Main's @:build calls Context.getType("Helper") where Helper -> Main,
		// AND generates `public function makeExtra():Extra` where Extra -> Main!
		// Blocking #2: Main's @:build ALSO calls Context.defineModule("BuildDefinedMod", ...) AND Main calls ExprAdd.ten()!
		File.saveContent(Path.join([srcDir, "Helper.hx"]), [
			"class Helper {",
			"\tpublic var owner:Null<ReentryMain>;",
			"\tpublic function new() { owner = null; }",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "Extra.hx"]), [
			"class Extra {",
			"\tpublic var back:Null<ReentryMain>;",
			"\tpublic var tag:String = \"extra\";",
			"\tpublic function new() { back = null; }",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "ExprAdd.hx"]), [
			"import haxe.macro.Expr;",
			"class ExprAdd {",
			"\tpublic static macro function ten():Expr return macro 10;",
			"\tpublic static macro function defineAutoAndGet():Expr return macro 0;",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "AutoExprBase.hx"]), [
			"@:autoBuild(T5Macros.buildExprDefAuto())",
			"class AutoExprBase {",
			"\tpublic function new() {}",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "ReentryMain.hx"]), [
			"import lazy.*;",
			"@:build(T5Macros.buildReentry())",
			"class ReentryMain {",
			"\tpublic function new() {}",
			"\tpublic function run():Int {",
			"\t\tfinal e:Extra = makeExtra();",
			"\t\tfinal d = new BuildDefinedMod();",
			"\t\tfinal g = new BuildDefAndGet();",
			"\t\tfinal l = new LazyBoth();",
			"\t\treturn ExprAdd.ten() + ExprAdd.defineAutoAndGet() + d.value() + g.tag() + l.compute() + e.tag.length;",
			"\t}",
			"}"
		].join("\n"));

		// Blocking #3: Intra-module inheritance in ONE file (IntraBase implements IntraITest + IntraChild extends IntraBase,
		// PLUS PlainIntraBase with hand-written field + PlainIntraChild with @:build inspecting superClass fields).
		File.saveContent(Path.join([srcDir, "IntraITest.hx"]), "@:autoBuild(T5Macros.buildIntra())\ninterface IntraITest {}\n");
		File.saveContent(Path.join([srcDir, "IntraMod.hx"]), [
			"class IntraBase implements IntraITest {",
			"\tpublic var handWritten:Int = 1;",
			"\tpublic function new() {}",
			"}",
			"class IntraChild extends IntraBase {",
			"\tpublic function new() { super(); }",
			"\tpublic function check():String return __initializeUtest__();",
			"}",
			"class PlainIntraBase {",
			"\tpublic var plainField:Int = 9;",
			"\tpublic function new() {}",
			"}",
			"@:build(T5Macros.buildInspectPlainSuper())",
			"class PlainIntraChild extends PlainIntraBase {",
			"\tpublic function new() { super(); }",
			"\tpublic function readSaw():Int return SAW_PLAIN_FIELD;",
			"}"
		].join("\n"));

		// Blocking #4: Lazily loaded module with BOTH `@:build` AND an expr macro call!
		File.saveContent(Path.join([srcDir, "lazy", "LazyBoth.hx"]), [
			"package lazy;",
			"@:build(T5Macros.buildLazyBoth())",
			"class LazyBoth {",
			"\tpublic function new() {}",
			"\tpublic function compute():Int return LAZY_ADDED + ExprAdd.ten();",
			"}"
		].join("\n"));

		// Important #11: Inherited `@:autoBuild` -> global `@:build` -> direct `@:build` order!
		File.saveContent(Path.join([srcDir, "OrderAutoBase.hx"]), "@:autoBuild(T5Macros.orderAuto())\nclass OrderAutoBase { public function new() {} }\n");
		File.saveContent(Path.join([srcDir, "OrderTarget.hx"]), [
			"@:build(T5Macros.orderDirect())",
			"class OrderTarget extends OrderAutoBase {",
			"\tpublic function new() { super(); }",
			"}"
		].join("\n"));
		MacroState.registerGlobalMetadata("OrderTarget", "@:keep @:build(T5Macros.orderGlobal())", false, true, false);

		// NIT #13: Two modules with identical signatures but different body mutations must get different digests!
		File.saveContent(Path.join([srcDir, "DigestA.hx"]), "@:build(T5Macros.mutateBodyA())\nclass DigestA { public function f():Int return 0; }\n");
		File.saveContent(Path.join([srcDir, "DigestB.hx"]), "@:build(T5Macros.mutateBodyB())\nclass DigestB { public function f():Int return 0; }\n");

		final orderTrace = new Array<String>();
		var reentryBuildCount = 0;
		var exprDefAutoBuildCount = 0;
		var intraChildSawBaseInit = false;
		var intraChildSawHandWritten = false;
		var plainChildSawPlainField = false;

		final impl = new InProcMacroSession((_path:String, pluginId:String) -> {
			var currentHost:String->String = _ -> throw "unset";
			final types = new MacroTypeWire(req -> currentHost(req));
			if (pluginId == "t5.expr") {
				final exprClient:ProjectMacroPluginSessionClient = {
					declarations: ["ExprAdd.ten", "ExprAdd.defineAutoAndGet"],
					runDeclaration: (decl:String, _payload:String, host:String->String) -> {
						currentHost = host;
						types.resetRefs();
						final pos:Position = {file: "ExprAdd.hx", min: 0, max: 0};
						if (decl == "ExprAdd.defineAutoAndGet") {
							// Path #2: expr macro defines `@:autoBuild` subclass AND calls `Context.getType` in same call!
							final defAuto:TypeDefinition = {
								pack: [],
								name: "ExprDefAutoAndGet",
								pos: pos,
								kind: TDClass({pack: [], name: "AutoExprBase", params: []}, [], false, false, false),
								fields: [
									{
										name: "new",
										access: [APublic],
										kind: FFun({
											args: [],
											ret: null,
											expr: {expr: EBlock([{expr: ECall({expr: EConst(CIdent("super")), pos: pos}, []), pos: pos}]), pos: pos},
											params: []
										}),
										pos: pos,
										meta: []
									}
								],
								meta: [],
								params: []
							};
							MacroContextWire.readUnit(host(MacroContextWire.requestDefineModule("ExprDefAutoAndGet", [defAuto], null, null)));
							final resolvedAuto = types.getType("ExprDefAutoAndGet");
							require(resolvedAuto != null, "Path #2: Context.getType resolved ExprDefAutoAndGet immediately after defineModule");
							return MacroSyntaxWire.encodeResult({
								expr: ECall({
									expr: EField({expr: ENew({pack: [], name: "ExprDefAutoAndGet", params: []}, []), pos: pos}, "fromAuto"),
									pos: pos
								}, []),
								pos: pos
							});
						}
						return MacroSyntaxWire.encodeResult({expr: EConst(CInt("10", null)), pos: pos});
					},
					close: () -> {}
				};
				return exprClient;
			}
			final buildClient:ProjectMacroPluginSessionClient = {
				declarations: [
					"T5Macros.buildReentry",
					"T5Macros.buildExprDefAuto",
					"T5Macros.buildIntra",
					"T5Macros.buildInspectPlainSuper",
					"T5Macros.buildLazyBoth",
					"T5Macros.orderAuto",
					"T5Macros.orderGlobal",
					"T5Macros.orderDirect",
					"T5Macros.mutateBodyA",
					"T5Macros.mutateBodyB",
					"T5Macros.throwAfterMetaAdd"
				],
				runDeclaration: (decl:String, payload:String, host:String->String) -> {
					currentHost = host;
					types.resetRefs();
					return MacroDeclarationPlugin.invokeBuild(payload, 0, _ -> {
						final clsRef = switch types.getLocalType() {
							case TInst(c, _): c;
							case _: null;
						};
						require(clsRef != null, "t5 local class present for " + decl);
						final cls = clsRef.get();
						final fields = MacroContextWire.readOptionalFields(host(MacroContextWire.requestGetBuildFields()));
						require(fields != null, "t5 build fields present for " + decl);
						final pos = MacroContextWire.readPosition(host(MacroContextWire.requestCurrentPos()));
						if (decl == "T5Macros.buildReentry") {
							reentryBuildCount += 1;
							// Blocking #1a: Context.getType("Helper") where Helper -> ReentryMain!
							final helperType = types.getType("Helper");
							require(helperType != null, "1a Helper resolved during ReentryMain @:build");
							// Blocking #2: Define BuildDefinedMod during root @:build!
							final def:TypeDefinition = {
								pack: [],
								name: "BuildDefinedMod",
								pos: pos,
								kind: TDClass(null, [], false, false, false),
								fields: [
									{
										name: "new",
										access: [APublic],
										kind: FFun({
											args: [],
											ret: null,
											expr: {expr: EBlock([]), pos: pos},
											params: []
										}),
										pos: pos,
										meta: []
									},
									{
										name: "value",
										access: [APublic],
										kind: FFun({
											args: [],
											ret: TPath({pack: [], name: "Int", params: []}),
											expr: {expr: EReturn({expr: EConst(CInt("5", null)), pos: pos}), pos: pos},
											params: []
										}),
										pos: pos,
										meta: []
									}
								],
								meta: [],
								params: []
							};
							MacroContextWire.readUnit(host(MacroContextWire.requestDefineModule("BuildDefinedMod", [def], null, null)));
							// Path #1: Define BuildDefAndGet AND immediately call Context.getType("BuildDefAndGet") in same build call!
							final defGet:TypeDefinition = {
								pack: [],
								name: "BuildDefAndGet",
								pos: pos,
								kind: TDClass(null, [], false, false, false),
								fields: [
									{
										name: "new",
										access: [APublic],
										kind: FFun({
											args: [],
											ret: null,
											expr: {expr: EBlock([]), pos: pos},
											params: []
										}),
										pos: pos,
										meta: []
									},
									{
										name: "tag",
										access: [APublic],
										kind: FFun({
											args: [],
											ret: TPath({pack: [], name: "Int", params: []}),
											expr: {expr: EReturn({expr: EConst(CInt("8", null)), pos: pos}), pos: pos},
											params: []
										}),
										pos: pos,
										meta: []
									}
								],
								meta: [],
								params: []
							};
							MacroContextWire.readUnit(host(MacroContextWire.requestDefineModule("BuildDefAndGet", [defGet], null, null)));
							final resolvedDefGet = types.getType("BuildDefAndGet");
							require(resolvedDefGet != null, "Path #1: Context.getType resolved BuildDefAndGet immediately after defineModule");
							// Blocking #1b: Generate method returning unloaded `Extra` (where Extra -> ReentryMain)!
							fields.push({
								name: "makeExtra",
								doc: null,
								access: [APublic],
								kind: FFun({
									args: [],
									ret: TPath({pack: [], name: "Extra", params: []}),
									expr: {expr: EReturn({expr: ENew({pack: [], name: "Extra", params: []}, []), pos: pos}), pos: pos},
									params: []
								}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						if (decl == "T5Macros.buildExprDefAuto") {
							exprDefAutoBuildCount += 1;
							fields.push({
								name: "fromAuto",
								doc: null,
								access: [APublic],
								kind: FFun({
									args: [],
									ret: TPath({pack: [], name: "Int", params: []}),
									expr: {expr: EReturn({expr: EConst(CInt("33", null)), pos: pos}), pos: pos},
									params: []
								}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						if (decl == "T5Macros.buildIntra") {
							var parentHasInit = false;
							if (cls.superClass != null) {
								for (sf in cls.superClass.t.get().fields.get()) {
									if (sf.name == "__initializeUtest__")
										parentHasInit = true;
									if (sf.name == "handWritten")
										intraChildSawHandWritten = true;
								}
							}
							if (cls.name == "IntraChild")
								intraChildSawBaseInit = parentHasInit;
							final access:Array<Access> = parentHasInit ? [AOverride, APublic] : [APublic];
							fields.push({
								name: "__initializeUtest__",
								doc: null,
								access: access,
								kind: FFun({
									args: [],
									ret: TPath({pack: [], name: "String", params: []}),
									expr: {expr: EReturn({expr: EConst(CString(cls.name, DoubleQuotes)), pos: pos}), pos: pos},
									params: []
								}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						if (decl == "T5Macros.buildInspectPlainSuper") {
							require(cls.superClass != null, "PlainIntraChild has superClass");
							for (sf in cls.superClass.t.get().fields.get())
								if (sf.name == "plainField")
									plainChildSawPlainField = true;
							fields.push({
								name: "SAW_PLAIN_FIELD",
								doc: null,
								access: [APublic, AStatic, AFinal],
								kind: FVar(TPath({pack: [], name: "Int", params: []}), {expr: EConst(CInt("1", null)), pos: pos}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						if (decl == "T5Macros.buildLazyBoth") {
							fields.push({
								name: "LAZY_ADDED",
								doc: null,
								access: [APublic, AStatic, AFinal],
								kind: FVar(TPath({pack: [], name: "Int", params: []}), {expr: EConst(CInt("7", null)), pos: pos}),
								pos: pos,
								meta: []
							});
							return fields;
						}
						if (decl == "T5Macros.orderAuto" || decl == "T5Macros.orderGlobal" || decl == "T5Macros.orderDirect") {
							orderTrace.push(decl);
							return null;
						}
						if (decl == "T5Macros.mutateBodyA" || decl == "T5Macros.mutateBodyB") {
							final lit = decl == "T5Macros.mutateBodyA" ? "111" : "222";
							for (f in fields) {
								switch f.kind {
									case FFun(fn) if (f.name == "f"):
										fn.expr = {expr: EReturn({expr: EConst(CInt(lit, null)), pos: pos}), pos: pos};
									case _:
								}
							}
							return fields;
						}
						if (decl == "T5Macros.throwAfterMetaAdd") {
							cls.meta.add(":leakedMeta", [], cls.pos);
							throw "intentional build macro boom";
						}
						throw "unexpected t5 decl: " + decl;
					});
				},
				close: () -> {}
			};
			return buildClient;
		}, [srcDir]);

		final session = wrapInProcSession(impl);
		session.loadProjectMacroPlugin("/fake/t5_expr.cmxs", "t5.expr");
		final classPaths = targetClassPaths(srcDir, stdRoot);
		final defines = targetDefines();
		MacroState.setCompilationDefines(defines);
		final macroContext = MacroCompilationContext.standardMacroModulesOnly();
		final req = CompilationRequestContext.direct();
		final baseInputs = pluginInputs(srcDir, stdRoot);
		final runner = new Stage3ClassBuildRunner({
			runtimeMode: MacroRuntimeMode.INPROC,
			typeOnly: false,
			isServerRequest: false,
			isMacroCompilation: false,
			macroContext: macroContext,
			requestContext: req,
			pluginInputs: baseInputs,
			ensureSession: () -> session,
			ensureBuildDeclarations: (_missing, s) -> {
				s.loadBuildMacroPlugin("/fake/t5_build.cmxs", "t5.build");
				return null;
			}
		});

		function openLoader(idx:TyperIndex):ModuleLoader {
			return new ModuleLoader(classPaths, defines, idx, null, false, null, null, macroContext, runner.beforePublish);
		}

		// Eager roots (do NOT include `lazy.LazyBoth`, `Helper`, or `Extra`!)
		final rootPaths = ["ReentryMain", "ExprAdd", "IntraMod", "OrderTarget", "DigestA", "DigestB"];
		final resolved = [
			for (mp in rootPaths) {
				final f = Path.join([srcDir, mp + ".hx"]);
				new ResolvedModule(mp, f, ParserStage.parse(File.getContent(f), f));
			}
		];

		final setup = Stage3ExprMacroPass.prepare(resolved, openLoader);
		final pass = Stage3ExprMacroPass.expand(resolved, setup, session, [], openLoader);
		requireEqual(reentryBuildCount, 1, "Blocking #1: ReentryMain built exactly once without re-entrant loop");
		requireEqual(pass.expandedCount, 2, "Blocking #2: ExprAdd.ten and ExprAdd.defineAutoAndGet expanded in ReentryMain");
		requireEqual(exprDefAutoBuildCount, 1, "Path #2: ExprDefAutoAndGet ran inherited @:autoBuild exactly once");
		// Verify BuildDefinedMod, BuildDefAndGet (Path #1), and ExprDefAutoAndGet (Path #2) all survived TyperIndex rebuild!
		require(pass.index.getRegisteredModule("BuildDefinedMod") != null, "Blocking #2: BuildDefinedMod survived TyperIndex rebuild");
		require(pass.index.getRegisteredModule("BuildDefAndGet") != null, "Path #1: BuildDefAndGet survived TyperIndex rebuild");
		require(pass.index.getRegisteredModule("ExprDefAutoAndGet") != null, "Path #2: ExprDefAutoAndGet survived TyperIndex rebuild");
		var sawBuildDefinedInDiscovered = false;
		var sawBuildDefAndGetInDiscovered = false;
		var sawExprDefAutoAndGetInDiscovered = false;
		for (m in pass.discovered) {
			final mp = ResolvedModule.getModulePath(m);
			if (mp == "BuildDefinedMod")
				sawBuildDefinedInDiscovered = true;
			if (mp == "BuildDefAndGet")
				sawBuildDefAndGetInDiscovered = true;
			if (mp == "ExprDefAutoAndGet")
				sawExprDefAutoAndGetInDiscovered = true;
		}
		require(sawBuildDefinedInDiscovered, "Blocking #2: BuildDefinedMod present in pass.discovered");
		require(sawBuildDefAndGetInDiscovered, "Path #1: BuildDefAndGet present in pass.discovered");
		require(sawExprDefAutoAndGetInDiscovered, "Path #2: ExprDefAutoAndGet present in pass.discovered");

		// Blocking #3 assertions:
		require(intraChildSawBaseInit, "Blocking #3: IntraChild saw IntraBase post-build __initializeUtest__");
		require(intraChildSawHandWritten, "Blocking #3: IntraChild saw IntraBase handWritten field");
		require(plainChildSawPlainField, "Blocking #3: PlainIntraChild saw PlainIntraBase hand-written field");

		// Important #11 assertion: inherited `@:autoBuild` -> global `@:build` -> direct `@:build`
		requireEqual(orderTrace.join(","), "T5Macros.orderAuto,T5Macros.orderGlobal,T5Macros.orderDirect",
			"Important #11: execution order is inherited -> global -> direct");

		// NIT #13 assertion: body-only mutation changes generated-declaration digest!
		final digA = ResolvedModule.getGeneratedDeclarations(pass.index.getRegisteredModule("DigestA")).getCanonicalIdentity();
		final digB = ResolvedModule.getGeneratedDeclarations(pass.index.getRegisteredModule("DigestB")).getCanonicalIdentity();
		require(digA != digB, "NIT #13: different function body mutations produce distinct digests");

		// Blocking #4: Type all pass modules using Stage3LazyExprMacroExpander so `lazy.LazyBoth`
		// (which has BOTH `@:build` AND `ExprAdd.ten()`) loads lazily, runs `@:build`, rebinds cleanly, and types strictly!
		final lazyExpander = new Stage3LazyExprMacroExpander(pass.index, pass.loader, session, [], ["ExprAdd.ten", "ExprAdd.defineAutoAndGet"], null,
			baseInputs, req.output, false);
		final toType = pass.modules.copy();
		var cursor = 0;
		var typedLazyBoth = false;
		var typedBuildDefined = false;
		var typedBuildDefAndGet = false;
		var typedExprDefAutoAndGet = false;
		while (cursor < toType.length) {
			final cur = toType[cursor++];
			final mp = ResolvedModule.getModulePath(cur);
			if (mp == "lazy.LazyBoth")
				typedLazyBoth = true;
			if (mp == "BuildDefinedMod")
				typedBuildDefined = true;
			if (mp == "BuildDefAndGet")
				typedBuildDefAndGet = true;
			if (mp == "ExprDefAutoAndGet")
				typedExprDefAutoAndGet = true;
			TyperStage.typeResolvedModule(cur, pass.index, pass.loader, true);
			final drained = pass.loader.drainNewModules();
			if (drained.length > 0) {
				final expandedBatch = lazyExpander.expandBatch(drained);
				for (nm in expandedBatch)
					toType.push(nm);
			}
		}
		require(typedLazyBoth, "Blocking #4: lazy.LazyBoth lazily built, expr-expanded, rebound, and typed");
		require(typedBuildDefined, "Blocking #2: BuildDefinedMod typed strictly");
		require(typedBuildDefAndGet, "Path #1: BuildDefAndGet typed strictly");
		require(typedExprDefAutoAndGet, "Path #2: ExprDefAutoAndGet typed strictly");
		requireEqual(lazyExpander.getTotalExpandedCount(), 1, "Blocking #4: ExprAdd.ten expanded in lazy.LazyBoth");

		// --- 5D. Important #6 (malformed @:build wrapped), #8 (enum fail-closed), #9 (overlay cleanup + snapshot/restore) ---
		final malformedFile = Path.join([srcDir, "Malformed.hx"]);
		File.saveContent(malformedFile, "@:build(1 + 2)\nclass Malformed {}\n");
		final malformedMod = new ResolvedModule("Malformed", malformedFile, ParserStage.parse(File.getContent(malformedFile), malformedFile));
		final malIdx = TyperIndex.buildHeaders([malformedMod]);
		final malLoader = openLoader(malIdx);
		var malformedWrapped = false;
		try {
			malLoader.markResolvedAlready([malformedMod]);
		} catch (failure:Stage3BuildMacroPreparationError) {
			malformedWrapped = failure.message.indexOf("build macro planning failed") >= 0;
		}
		require(malformedWrapped, "Important #6: malformed @:build wrapped in Stage3BuildMacroPreparationError");

		final enumFile = Path.join([srcDir, "BadEnum.hx"]);
		File.saveContent(enumFile, "@:build(T5Macros.orderDirect())\nenum BadEnum { A; B; }\n");
		final enumMod = new ResolvedModule("BadEnum", enumFile, ParserStage.parse(File.getContent(enumFile), enumFile));
		final enumIdx = TyperIndex.buildHeaders([enumMod]);
		final enumLoader = openLoader(enumIdx);
		var enumRejected = false;
		try {
			enumLoader.markResolvedAlready([enumMod]);
		} catch (failure:Stage3BuildMacroPreparationError) {
			enumRejected = failure.message.indexOf("enum") >= 0;
		}
		require(enumRejected, "Important #8: @:build on enum fails closed with Stage3BuildMacroPreparationError");

		// User metadata `@build("release")` on class and enum must NOT be misclassified as `@:build(...)`!
		final userMetaClassFile = Path.join([srcDir, "UserMetaClass.hx"]);
		File.saveContent(userMetaClassFile, "@build(\"release\")\nclass UserMetaClass {\n\tpublic function new() {}\n}\n");
		final userMetaEnumFile = Path.join([srcDir, "UserMetaEnum.hx"]);
		File.saveContent(userMetaEnumFile, "@build(\"release\")\nenum UserMetaEnum {\n\tA;\n\tB;\n}\n");
		final userMetaClassMod = new ResolvedModule("UserMetaClass", userMetaClassFile,
			ParserStage.parse(File.getContent(userMetaClassFile), userMetaClassFile));
		final userMetaEnumMod = new ResolvedModule("UserMetaEnum", userMetaEnumFile, ParserStage.parse(File.getContent(userMetaEnumFile), userMetaEnumFile));
		final userMetaIdx = TyperIndex.buildHeaders([userMetaClassMod, userMetaEnumMod]);
		final userMetaLoader = openLoader(userMetaIdx);
		userMetaLoader.markResolvedAlready([userMetaClassMod, userMetaEnumMod]);
		TyperStage.typeResolvedModule(userMetaIdx.getRegisteredModule("UserMetaClass"), userMetaIdx, userMetaLoader, true);
		TyperStage.typeResolvedModule(userMetaIdx.getRegisteredModule("UserMetaEnum"), userMetaIdx, userMetaLoader, true);

		// Important #9: Exception cleans up metadata overlay (no `:leakedMeta` leak!) + snapshot/restore rollback.
		final boomFile = Path.join([srcDir, "BoomClass.hx"]);
		File.saveContent(boomFile, "@:build(T5Macros.throwAfterMetaAdd())\nclass BoomClass {}\n");
		final boomMod = new ResolvedModule("BoomClass", boomFile, ParserStage.parse(File.getContent(boomFile), boomFile));
		final snapBeforeBoom = runner.snapshotPreparedModules();
		final boomIdx = TyperIndex.buildHeaders([boomMod]);
		final boomLoader = openLoader(boomIdx);
		var boomCaught = false;
		try {
			boomLoader.markResolvedAlready([boomMod]);
		} catch (failure:Stage3BuildMacroPreparationError) {
			boomCaught = failure.message.indexOf("intentional build macro boom") >= 0;
		}
		require(boomCaught, "Important #9: failing build macro threw Stage3BuildMacroPreparationError");
		// Verify overlay was cleared on exception by snapshotting now and inspecting no mutations for BoomClass.
		final snapAfterBoom = runner.snapshotPreparedModules();
		require(!snapAfterBoom.metadataOverlay.hasMutations("BoomClass"), "Important #9: failed build macro cleared metadataOverlay for BoomClass");
		// Also test clone/restore rollback directly on MacroTypeMetadataOverlay.
		final overlay = new MacroTypeMetadataOverlay();
		overlay.add("Demo", ":before", [], {file: "Demo.hx", min: 0, max: 0});
		final overlaySnap = overlay.clone();
		overlay.add("Demo", ":discarded", [], {file: "Demo.hx", min: 0, max: 0});
		overlay.add("Other", ":discarded2", [], {file: "Other.hx", min: 0, max: 0});
		overlay.restoreFrom(overlaySnap);
		require(overlay.hasMutations("Demo") && !overlay.hasMutations("Other"), "Important #9: overlay restore dropped discarded types");
		final restoredRaw = overlay.applyToRawMetadata("Demo", [], "Demo");
		require(restoredRaw.indexOf("@:before") >= 0
			&& restoredRaw.indexOf("@:discarded") < 0, "Important #9: overlay restore reverted discarded mutations");
		runner.restorePreparedModules(snapBeforeBoom);

		session.close();
		req.close(true);
		MacroState.reset();
		Sys.println("T5_REVIEW_REGRESSIONS:PASS");
	}
}
