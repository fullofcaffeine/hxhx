import haxe.io.Path;
import haxe.macro.Expr.ExprDef;
import hxhx.ExprMacroExpander;
import hxhx.Stage3MacroHostSupport;
import hxhx.Stage3DiagnosticsSupport;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.ProjectMacroPluginWorkerClient.ProjectMacroPluginSessionClient;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;
import sys.io.File;

/** Exercise runtime modes and preserve ordered source children through macro expansion and diagnostics. */
@:access(hxhx.Stage3DiagnosticsSupport)
class M14MacroRuntimeModeSwitchIntegrationTest {
	static function fail(message:String):Void {
		throw message;
	}

	static function assertEq(label:String, actual:String, expected:String):Void {
		if (actual == expected)
			return;
		fail(label + ': expected "' + expected + '" but got "' + actual + '"');
	}

	static function assertContains(label:String, actual:String, expected:String):Void {
		if (actual.indexOf(expected) >= 0)
			return;
		fail(label + ': expected "' + expected + '" in "' + actual + '"');
	}

	static function assertIntEq(label:String, actual:Int, expected:Int):Void {
		if (actual == expected)
			return;
		fail(label + ': expected ' + expected + ' but got ' + actual);
	}

	static function expectThrow(label:String, run:() -> Void, expected:String):Void {
		var caught = "";
		try {
			run();
		} catch (e:String) {
			caught = e;
		}
		if (caught.length == 0)
			fail(label + ": expected exception");
		assertContains(label + " message", caught, expected);
	}

	static function deleteRecursive(path:String):Void {
		if (!sys.FileSystem.exists(path))
			return;
		if (!sys.FileSystem.isDirectory(path)) {
			sys.FileSystem.deleteFile(path);
			return;
		}
		for (entry in sys.FileSystem.readDirectory(path))
			deleteRecursive(Path.join([path, entry]));
		sys.FileSystem.deleteDirectory(path);
	}

	static function main():Void {
		final plannedEntrypoints = Stage3MacroHostSupport.macroHostEntrypoints(["BuiltinMacros.smoke()", "demo.CliMacros.init()", "demo.CliMacros.init()"], [
			"unit.HelperMacros.getCompilationDate()",
			"HelperMacros.getCompilationDate()",
			"demo.ExprMacros.expand()"
		], true, ["nullSafety(\"demo\")", "demo.LibraryMacros.init()"]);
		assertEq("external macro host entrypoints", plannedEntrypoints.join(";"), "demo.LibraryMacros.init();demo.CliMacros.init();demo.ExprMacros.expand()");

		final fakeRepo = ".tmp/m14_stage3_macro_host_support";
		deleteRecursive(fakeRepo);
		sys.FileSystem.createDirectory(fakeRepo);
		sys.FileSystem.createDirectory(Path.join([fakeRepo, "scripts"]));
		sys.FileSystem.createDirectory(Path.join([fakeRepo, "scripts", "hxhx"]));
		final fakeBuildScript = Path.join([fakeRepo, "scripts", "hxhx", "build-hxhx-macro-host.sh"]);
		File.saveContent(fakeBuildScript, [
			"#!/usr/bin/env bash",
			"echo visible-build-context",
			"echo hidden-build-diagnostic >&2",
			"exit 7"
		].join("\n"));
		var buildError = "";
		try {
			Stage3MacroHostSupport.buildMacroHostExe(fakeRepo, [], []);
		} catch (e:String) {
			buildError = e;
		}
		assertContains("macro host build exit", buildError, "exit code 7");
		assertContains("macro host build stderr", buildError, "hidden-build-diagnostic");

		File.saveContent(fakeBuildScript, ["#!/usr/bin/env bash", "echo build-note >&2", "echo /tmp/fake-macro-host.exe"].join("\n"));
		assertEq("macro host executable path", Stage3MacroHostSupport.buildMacroHostExe(fakeRepo, [], []), "/tmp/fake-macro-host.exe");
		deleteRecursive(fakeRepo);

		Sys.putEnv("HXHX_MACRO_RUNTIME_MODE", null);
		assertEq("default mode", MacroRuntimeMode.resolve(null), MacroRuntimeMode.INPROC);

		Sys.putEnv("HXHX_MACRO_RUNTIME_MODE", MacroRuntimeMode.EXTERNAL_HOST);
		assertEq("env mode", MacroRuntimeMode.resolve(null), MacroRuntimeMode.EXTERNAL_HOST);
		assertEq("explicit mode", MacroRuntimeMode.resolve(MacroRuntimeMode.INPROC), MacroRuntimeMode.INPROC);
		expectThrow("invalid mode", () -> MacroRuntimeMode.resolve("weird"), "invalid macro runtime mode");

		Sys.putEnv("HXHX_MACRO_HOST_EXE", null);
		MacroState.reset();
		MacroState.seedFromCliDefines(["HXHX_FLAG=abc"]);
		MacroState.setGeneratedHxDir(".tmp/m14_macro_runtime_mode");

		final session = MacroRuntimeMode.openSession(MacroRuntimeMode.INPROC);
		final smoke = session.run("BuiltinMacros.smoke()");
		assertContains("smoke result", smoke, "smoke:type=builtin:String;define=yes");
		assertEq("smoke define", MacroState.definedValue("HXHX_SMOKE"), "1");

		final readFlag = session.run("BuiltinMacros.readFlag()");
		assertEq("read flag", readFlag, "flag=abc");

		final hookResult = session.run("BuiltinMacros.registerHooks()");
		assertEq("hook registration", hookResult, "hooks=ok");

		for (id in MacroState.listAfterTypingHookIds())
			session.runHook("afterTyping", id);
		for (id in MacroState.listOnGenerateHookIds())
			session.runHook("onGenerate", id);

		assertEq("afterTyping define", MacroState.definedValue("HXHX_AFTER_TYPING"), "1");
		assertEq("onGenerate define", MacroState.definedValue("HXHX_ON_GENERATE"), "1");
		assertContains("generated module name", MacroState.listOcamlModuleNames().join(","), "HxHxHook");

		session.close();

		MacroState.reset();
		MacroState.seedFromCliDefines(["HXHX_FLAG=ok"]);
		MacroState.setGeneratedHxDir(".tmp/m14_macro_runtime_generated_entrypoints");

		final generated:MacroRuntimeSession = {
			run: _ -> throw "unexpected run in expression-expansion traversal test",
			runHook: (_, _) -> throw "unexpected hook in expression-expansion traversal test",
			runTypeNotFoundHook: (_, _) -> false,
			expandExpr: expr -> expr == "hxhxmacros.ExprMacroShim.hello()" ? "\"HELLO\"" : throw "unexpected expandExpr: " + expr,
			expandSelected: _ -> Unavailable("test mock"),
			loadProjectMacroPlugin: (_, _) -> throw "unexpected project macro plugin load",
			loadInitMacroPlugin: (_, _) -> throw "unexpected init macro plugin load",
			runInitDeclaration: (_, _) -> throw "unexpected init macro run",
			close: () -> {}
		};
		final unsupportedSequence = HxExpr.ESourceGroup([
			EUnsupported("first"),
			ESourceGroup([EInt(0), EUnsupported("last")], HxPos.unknown())
		], HxPos.unknown());
		assertIntEq("sequence unsupported count", Stage3DiagnosticsSupport.countUnsupportedExprsInExpr(unsupportedSequence), 2);
		final unsupportedRaw = new Array<String>();
		Stage3DiagnosticsSupport.collectUnsupportedExprRawInExpr(unsupportedSequence, unsupportedRaw, 2);
		assertEq("sequence unsupported order", unsupportedRaw.join(","), "first,last");
		final limitedRaw = new Array<String>();
		Stage3DiagnosticsSupport.collectUnsupportedExprRawInExpr(unsupportedSequence, limitedRaw, 1);
		assertEq("sequence unsupported limit", limitedRaw.join(","), "first");
		final sequenceParsed = ParserStage.parse("class SequenceMacroArgument { static function run():String { return { hxhxmacros.ExprMacroShim.hello(); hxhxmacros.ExprMacroShim.hello(); }; } }",
			"SequenceMacroArgument.hx");
		final sequenceResolved = new ResolvedModule("SequenceMacroArgument", "SequenceMacroArgument.hx", sequenceParsed);
		final sequenceExpansion = ExprMacroExpander.expandResolvedModules([sequenceResolved], generated, ["hxhxmacros.ExprMacroShim.hello()"]);
		assertIntEq("sequence macro expansion count", sequenceExpansion.expandedCount, 2);
		final sequenceClass = HxModuleDecl.getMainClass(ResolvedModule.getParsed(sequenceExpansion.modules[0]).getDecl());
		switch (HxFunctionDecl.getBody(HxClassDecl.getFunctions(sequenceClass)[0])) {
			case [SReturn(ESourceGroup([EString("HELLO"), EString("HELLO")], _), _)]:
			case body:
				fail("sequence macro expansion lost ordered children: " + Std.string(body));
		}
		assertEq("expr macro expansion", generated.expandExpr("hxhxmacros.ExprMacroShim.hello()"), "\"HELLO\"");
		final nestedReturnSource = [
			"import hxhxmacros.ExprMacroShim as ExpansionSource;",
			"class NestedReturnMacroArgument {",
			"  function run():String {",
			"    shouldFail(return hxhxmacros.ExprMacroShim.hello());",
			"  }",
			"}",
		].join("\n");
		final nestedReturnParsed = ParserStage.parse(nestedReturnSource, "NestedReturnMacroArgument.hx");
		final nestedReturnResolved = new ResolvedModule("NestedReturnMacroArgument", "NestedReturnMacroArgument.hx", nestedReturnParsed);
		final nestedReturnExpansion = ExprMacroExpander.expandResolvedModules([nestedReturnResolved], generated, ["hxhxmacros.ExprMacroShim.hello()"]);
		assertIntEq("nested return macro expansion count", nestedReturnExpansion.expandedCount, 1);
		final originalDirectives = HxModuleDecl.getDirectives(nestedReturnParsed.getDecl()).map(HxModuleDirective.canonicalIdentity);
		final expandedDirectives = HxModuleDecl.getDirectives(ResolvedModule.getParsed(nestedReturnExpansion.modules[0]).getDecl())
			.map(HxModuleDirective.canonicalIdentity);
		assertEq("expression macro import preservation", expandedDirectives.join("|"), originalDirectives.join("|"));
		final nestedReturnClass = HxModuleDecl.getMainClass(ResolvedModule.getParsed(nestedReturnExpansion.modules[0]).getDecl());
		switch (HxFunctionDecl.getBody(HxClassDecl.getFunctions(nestedReturnClass)[0])) {
			case [SExpr(ECall(EIdent("shouldFail"), [EReturn(EString("HELLO"))]), _)]:
			case body:
				fail("expression macro expansion lost the return wrapper around its expanded child: " + Std.string(body));
		}
		final collidingImportSource = [
			"import wrong.ExprMacroShim as ExpansionSource;",
			"import hxhxmacros.ExprMacroShim as ExpansionSource;",
			"class CollidingExpressionMacroImport {",
			"  function run():String return ExpansionSource.hello();",
			"}"
		].join("\n");
		final collidingImportParsed = ParserStage.parse(collidingImportSource, "CollidingExpressionMacroImport.hx");
		final collidingImportResolved = new ResolvedModule("CollidingExpressionMacroImport", "CollidingExpressionMacroImport.hx", collidingImportParsed);
		final collidingImportExpansion = ExprMacroExpander.expandResolvedModules([collidingImportResolved], generated, ["hxhxmacros.ExprMacroShim.hello()"]);
		assertIntEq("later expression-macro import wins", collidingImportExpansion.expandedCount, 1);
		final collidingImportClass = HxModuleDecl.getMainClass(ResolvedModule.getParsed(collidingImportExpansion.modules[0]).getDecl());
		switch (HxFunctionDecl.getBody(HxClassDecl.getFunctions(collidingImportClass)[0])) {
			case [SReturn(EString("HELLO"), _)]:
			case body:
				fail("the expression-macro import map did not select the later alias: " + Std.string(body));
		}
		final nestedVariableSource = [
			"class NestedVariableMacroArgument {",
			"  function run():Void {",
			"    shouldFail(var value:String = hxhxmacros.ExprMacroShim.hello());",
			"  }",
			"}",
		].join("\n");
		final nestedVariableParsed = ParserStage.parse(nestedVariableSource, "NestedVariableMacroArgument.hx");
		final nestedVariableResolved = new ResolvedModule("NestedVariableMacroArgument", "NestedVariableMacroArgument.hx", nestedVariableParsed);
		final nestedVariableExpansion = ExprMacroExpander.expandResolvedModules([nestedVariableResolved], generated, ["hxhxmacros.ExprMacroShim.hello()"]);
		assertIntEq("nested variable initializer macro expansion count", nestedVariableExpansion.expandedCount, 1);
		final nestedVariableClass = HxModuleDecl.getMainClass(ResolvedModule.getParsed(nestedVariableExpansion.modules[0]).getDecl());
		switch (HxFunctionDecl.getBody(HxClassDecl.getFunctions(nestedVariableClass)[0])) {
			case [
				SExpr(ECall(EIdent("shouldFail"), [EVars([EVariableDeclaration(_, _, initializer, _, _, _)])]), _)
			]:
				switch (initializer) {
					case EString("HELLO"):
					case _:
						fail("expression macro expansion did not rewrite the declaration initializer");
				}
			case body:
				fail("expression macro expansion lost the declaration wrapper around its expanded child: " + Std.string(body));
		}
		final nestedWhileSource = [
			"class NestedWhileMacroArgument {",
			"  function run(ready:Bool):Void {",
			"    shouldFail(while (ready) { hxhxmacros.ExprMacroShim.hello(); });",
			"  }",
			"}",
		].join("\n");
		final nestedWhileParsed = ParserStage.parse(nestedWhileSource, "NestedWhileMacroArgument.hx");
		final nestedWhileResolved = new ResolvedModule("NestedWhileMacroArgument", "NestedWhileMacroArgument.hx", nestedWhileParsed);
		final nestedWhileExpansion = ExprMacroExpander.expandResolvedModules([nestedWhileResolved], generated, ["hxhxmacros.ExprMacroShim.hello()"]);
		assertIntEq("nested while body macro expansion count", nestedWhileExpansion.expandedCount, 1);
		final nestedWhileClass = HxModuleDecl.getMainClass(ResolvedModule.getParsed(nestedWhileExpansion.modules[0]).getDecl());
		switch (HxFunctionDecl.getBody(HxClassDecl.getFunctions(nestedWhileClass)[0])) {
			case [
				SExpr(ECall(EIdent("shouldFail"), [EWhile(EIdent("ready"), [EString("HELLO")], true, _, loopKind)]), _)
			]:
			case body:
				fail("expression macro expansion lost the while loop around its expanded body: " + Std.string(body));
		}
		final conditionalSource = [
			"class ConditionalMacroArgument {",
			"  function run(ready:Bool):Void {",
			"    shouldFail(if (ready) hxhxmacros.ExprMacroShim.hello() else throw hxhxmacros.ExprMacroShim.hello());",
			"    shouldFail(if (ready) hxhxmacros.ExprMacroShim.hello());",
			"  }",
			"}"
		].join("\n");
		final conditionalParsed = ParserStage.parse(conditionalSource, "ConditionalMacroArgument.hx");
		final conditionalResolved = new ResolvedModule("ConditionalMacroArgument", "ConditionalMacroArgument.hx", conditionalParsed);
		final conditionalExpansion = ExprMacroExpander.expandResolvedModules([conditionalResolved], generated, ["hxhxmacros.ExprMacroShim.hello()"]);
		assertIntEq("conditional and throw macro expansion count", conditionalExpansion.expandedCount, 3);
		final conditionalClass = HxModuleDecl.getMainClass(ResolvedModule.getParsed(conditionalExpansion.modules[0]).getDecl());
		switch (HxFunctionDecl.getBody(HxClassDecl.getFunctions(conditionalClass)[0])) {
			case [
				SExpr(ECall(EIdent("shouldFail"), [ESourceIf(EIdent("ready"), EString("HELLO"), EThrow(EString("HELLO"), _), _)]), _),
				SExpr(ECall(EIdent("shouldFail"), [ESourceIf(EIdent("ready"), EString("HELLO"), null, _)]), _)
			]:
			case body:
				fail("macro expansion changed the conditional, missing else, or throw wrapper: " + Std.string(body));
		}
		final annotatedLocalSource = [
			"class AnnotatedLocalMacroInitializer {",
			"  function run():Void {",
			"    var @:example value:String = hxhxmacros.ExprMacroShim.hello();",
			"  }",
			"}",
		].join("\n");
		final annotatedLocalParsed = ParserStage.parse(annotatedLocalSource, "AnnotatedLocalMacroInitializer.hx");
		final annotatedLocalResolved = new ResolvedModule("AnnotatedLocalMacroInitializer", "AnnotatedLocalMacroInitializer.hx", annotatedLocalParsed);
		final annotatedLocalExpansion = ExprMacroExpander.expandResolvedModules([annotatedLocalResolved], generated, ["hxhxmacros.ExprMacroShim.hello()"]);
		assertIntEq("annotated local initializer macro expansion count", annotatedLocalExpansion.expandedCount, 1);
		final annotatedLocalClass = HxModuleDecl.getMainClass(ResolvedModule.getParsed(annotatedLocalExpansion.modules[0]).getDecl());
		switch (HxFunctionDecl.getBody(HxClassDecl.getFunctions(annotatedLocalClass)[0])) {
			case [SVar("value", "String", EString("HELLO"), _, metadata)]:
				assertEq("macro expansion must preserve local metadata", metadata == null ? "<missing>" : metadata.join("|"), "@:example");
			case body:
				fail("macro expansion changed the annotated local declaration: " + Std.string(body));
		}
		// InProcGeneratedEntrypoints is deleted (`haxe_ocaml-9sj5p.7`): calling `session.run("Macro.init()")`
		// directly must NOT silently register a fake onGenerate hook or fake project defines.
		final plainInProc = MacroRuntimeMode.openSession(MacroRuntimeMode.INPROC);
		final onGenerateBefore = MacroState.listOnGenerateHookIds().length;
		assertEq("unloaded project macro falls through run without fake effects", plainInProc.run("Macro.init()"), "ran:Macro.init()");
		assertIntEq("no fake onGenerate hook registered", MacroState.listOnGenerateHookIds().length, onGenerateBefore);
		plainInProc.close();

		// Project init macros and hooks now run through the plugin worker boundary (`loadInitNativeModule` + `runInitDeclaration`).
		MacroState.reset();
		MacroState.seedFromCliDefines(["HXHX_FLAG=ok"]);
		final pluginSession = new InProcMacroSession((_, pluginId) -> {
			final client:ProjectMacroPluginSessionClient = {
				declarations: [
					"hxhxmacros.ArgsMacros.setArg",
					"hxhxmacros.ExternalMacros.external",
					"hxhxmacros.PluginFixtureMacros.init",
					MacroDeclarationPlugin.HOOK_DISPATCH_KEY
				],
				runDeclaration: (declaration, payload, hostService) -> {
					if (declaration == "hxhxmacros.ArgsMacros.setArg") {
						final args = MacroSyntaxWire.decodeArguments(payload);
						final argVal = switch (args[0].expr) {
							case EConst(CString(s, _)): s;
							case _: "";
						};
						MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerDefine("HXHX_ARG", argVal)));
						return MacroSyntaxWire.encodeInitResult("ok");
					}
					if (declaration == "hxhxmacros.ExternalMacros.external") {
						final flag = MacroContextWire.readOptionalString(hostService(MacroContextWire.requestDefinedValue("HXHX_FLAG")));
						MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerDefine("HXHX_EXTERNAL", "1")));
						MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerEmitOcamlModule("HxHxExternal",
							'let external_flag : string = "' + (flag == null ? "" : flag) + '"')));
						return MacroSyntaxWire.encodeInitResult("external=ok");
					}
					if (declaration == "hxhxmacros.PluginFixtureMacros.init") {
						MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerDefine("HXHX_PLUGIN_FIXTURE", "1")));
						MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerAddClassPath(".tmp/m14_macro_runtime_plugin_cp")));
						MacroContextWire.readInt(hostService(MacroContextWire.requestRegisterHook("afterTyping")));
						MacroContextWire.readInt(hostService(MacroContextWire.requestRegisterHook("onGenerate")));
						MacroContextWire.readInt(hostService(MacroContextWire.requestRegisterHook("afterGenerate")));
						return MacroSyntaxWire.encodeInitResult("ok");
					}
					if (declaration == MacroDeclarationPlugin.HOOK_DISPATCH_KEY) {
						final hook = MacroSyntaxWire.decodeHookCall(payload);
						switch (hook.kind) {
							case "afterTyping":
								MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerDefine("HXHX_PLUGIN_FIXTURE_AFTER_TYPING", "1")));
							case "onGenerate":
								MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerDefine("HXHX_PLUGIN_FIXTURE_ON_GENERATE", "1")));
								MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerEmitOcamlModule("HxHxPluginFixtureGen",
									'let plugin_fixture_generated : string = "ok"')));
							case "afterGenerate":
								MacroContextWire.readUnit(hostService(MacroContextWire.requestCompilerDefine("HXHX_PLUGIN_FIXTURE_AFTER_GENERATE", "1")));
							case _:
								throw "unexpected hook kind: " + hook.kind;
						}
						return MacroSyntaxWire.encodeInitResult("ok");
					}
					throw "unexpected declaration: " + declaration;
				},
				close: () -> {}
			};
			return client;
		});
		pluginSession.loadInitNativeModule("/fake/init.cmxs", "mode.switch.init");
		assertEq("args entrypoint via plugin", pluginSession.runInitDeclaration("hxhxmacros.ArgsMacros.setArg", [EConst(CString("ok", DoubleQuotes))]), "ok");
		assertEq("arg define", MacroState.definedValue("HXHX_ARG"), "ok");
		assertEq("external entrypoint via plugin", pluginSession.runInitDeclaration("hxhxmacros.ExternalMacros.external", []), "external=ok");
		assertEq("external define", MacroState.definedValue("HXHX_EXTERNAL"), "1");
		assertContains("external module", MacroState.listOcamlModuleNames().join(","), "HxHxExternal");
		assertEq("plugin init via plugin", pluginSession.runInitDeclaration("hxhxmacros.PluginFixtureMacros.init", []), "ok");
		assertEq("plugin define", MacroState.definedValue("HXHX_PLUGIN_FIXTURE"), "1");
		assertContains("plugin cp", MacroState.listClassPaths().join(","), ".tmp/m14_macro_runtime_plugin_cp");

		for (id in MacroState.listAfterTypingHookIds())
			pluginSession.runHook("afterTyping", id);
		for (id in MacroState.listOnGenerateHookIds())
			pluginSession.runHook("onGenerate", id);
		for (id in MacroState.listAfterGenerateHookIds())
			pluginSession.runHook("afterGenerate", id);

		assertEq("plugin afterTyping define", MacroState.definedValue("HXHX_PLUGIN_FIXTURE_AFTER_TYPING"), "1");
		assertEq("plugin onGenerate define", MacroState.definedValue("HXHX_PLUGIN_FIXTURE_ON_GENERATE"), "1");
		assertEq("plugin afterGenerate define", MacroState.definedValue("HXHX_PLUGIN_FIXTURE_AFTER_GENERATE"), "1");
		assertContains("plugin generated module", MacroState.listOcamlModuleNames().join(","), "HxHxPluginFixtureGen");

		// Builtin build-fixture probe used by compilation-server dependency tests still works in-process.
		MacroState.setDefine("HXHX_BUILD_MODULE", "Main");
		MacroState.clearBuildFields("Main");
		assertEq("builtin build fixture", pluginSession.run("BuiltinMacros.emitBuildFixture()"), "ok");
		final buildFields = MacroState.listBuildFields("Main");
		assertIntEq("build field count", buildFields.length, 1);
		assertContains("build field snippet", buildFields[0], "from_hxhx_build_macro");

		pluginSession.close();
		generated.close();
		Sys.putEnv("HXHX_MACRO_RUNTIME_MODE", null);
		Sys.println("OK m14 macro runtime mode switch");
	}
}
