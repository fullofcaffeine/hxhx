import sys.FileSystem;
import sys.io.File;

/**
	Regression suite for parser-recorded quoted `macro` dependency masking (`HxMacroQuotationMask`).

	Verifies that both `ResolverStage` and `ModuleLoader` ignore target-only qualified types
	referenced purely inside quoted `macro` syntax (`macro { ... }`, `macro :Type`,
	`macro class ... { ... }`, `case macro ...:`, and abstract method bodies) while preserving
	every unquoted splice (`${...}`, `$e{...}`, `$v{...}`, `$i{...}`, `$b{...}`, `$a{...}`,
	`$p{...}`, bare `$ident`, `@:pos(...)`), switch guards, and macro function bodies.
**/
@:access(ResolverStage)
@:access(ModuleLoader)
class M14MacroQuotationDependencyMaskTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function checkDeps(label:String, source:String, expectedQualified:String, ?filePath:String):Void {
		final path = filePath == null ? "macro_root/Sample.hx" : filePath;
		final parsed = ParserStage.parse(source, path);
		final macroContext = MacroCompilationContext.forMacroClassPaths(["macro_root"], ["macro_root"]);
		require(macroContext.typesMacroBodies("Sample", path), label + ": expected macroContext.typesMacroBodies == true");
		final masked = TyMacroTargetView.sourceForImplicitDependencies(parsed, macroContext, "Sample");
		require(masked.length == source.length, label + ": masked length changed (" + masked.length + " vs " + source.length + ")");
		final resolverDeps = ResolverStage.implicitQualifiedTypeDeps(masked);
		final loaderDeps = ModuleLoader.implicitQualifiedTypeDeps(masked);
		require(resolverDeps.join(",") == expectedQualified,
			label
			+ " (ResolverStage): expected <"
			+ expectedQualified
			+ ">, got <"
			+ resolverDeps.join(",")
			+ ">\nmasked=\n"
			+ masked);
		require(loaderDeps.join(",") == expectedQualified,
			label
			+ " (ModuleLoader): expected <"
			+ expectedQualified
			+ ">, got <"
			+ loaderDeps.join(",")
			+ ">\nmasked=\n"
			+ masked);
	}

	static function testBasicQuotesAndSplices():Void {
		// 1. Plain quoted macro block masks target-only qualified types in both scanners.
		checkDeps("basic_macro_block", [
			"class Sample {",
			"\tpublic static function make() {",
			"\t\treturn macro { js.Browser.window.alert(\"hi\"); cpp.NativeGc.run(true); };",
			"\t}",
			"}"
		].join("\n"), "");

		// 2. utest/utils/TestBuilder shape: `@:pos(...)` + bare `$ident` + `$v{...}` keep macro deps while masking `utest.Assert`.
		checkDeps("test_builder_pos_and_splices", [
			"class Sample {",
			"\tpublic static function make(binop) {",
			"\t\treturn macro @:pos(my.PosHelper.here()) { utest.Assert.isTrue($binop, $v{my.MsgHelper.format()}); };",
			"\t}",
			"}"
		].join("\n"), "my.MsgHelper,my.PosHelper");

		// 2b. Statement-level `@:pos(...)` inside a quoted block also preserves its argument dependencies.
		checkDeps("statement_pos_in_macro_block", [
			"class Sample {",
			"\tpublic static function make() {",
			"\t\treturn macro {",
			"\t\t\t@:pos(my.StmtPos.here()) utest.Assert.pass();",
			"\t\t};",
			"\t}",
			"}"
		].join("\n"), "my.StmtPos");

		// 3. Every unquoted splice kind preserves its dependency while quoted siblings stay masked.
		checkDeps("all_splice_kinds", [
			"class Sample {",
			"\tpublic static function make() {",
			"\t\treturn macro @:pos(my.H.f()) {",
			"\t\t\tjs.Browser.alert(${my.A.f()});",
			"\t\t\tcpp.NativeGc.run($e{my.B.f()});",
			"\t\t\tvar x = $v{my.C.f()};",
			"\t\t\t$i{my.D.f()}();",
			"\t\t\t$b{my.E.f()};",
			"\t\t\tvar arr = $a{my.F.f()};",
			"\t\t\tvar path = $p{my.G.f()};",
			"\t\t};",
			"\t}",
			"}"
		].join("\n"), "my.A,my.B,my.C,my.D,my.E,my.F,my.G,my.H");

		// 4. Nested quote inside an unquoted splice (and inside `@:pos(...)`) keeps outer splice dep and masks inner quote.
		checkDeps("nested_quote_inside_splice", [
			"class Sample {",
			"\tpublic static function make() {",
			"\t\treturn macro @:pos(my.PosOuter.wrap(macro { cpp.NativeGc.run(true); })) {",
			"\t\t\t${my.Outer.wrap(macro { js.Browser.window; })}",
			"\t\t\tutest.Assert.fail();",
			"\t\t};",
			"\t}",
			"}"
		].join("\n"), "my.Outer,my.PosOuter");

		// 5. `macro :Type` masks quoted complex types, including inside another macro block without breaking outer masking.
		checkDeps("macro_type_quote", [
			"class Sample {",
			"\tpublic static function make() {",
			"\t\tfinal ct = macro :js.html.Element;",
			"\t\tfinal outer = macro { final inner = macro :js.html.Document; cpp.NativeGc.run(true); };",
			"\t\treturn my.RealHelper.use(ct, outer);",
			"\t}",
			"}"
		].join("\n"), "my.RealHelper");
	}

	static function testClassQuotesSwitchPatternsAndModifiers():Void {
		// 6. `macro class` masks heritage/return types while keeping `$b{...}` splice deps (and masking nested `macro` inside splices).
		checkDeps("macro_class_quote", [
			"class Sample {",
			"\tpublic static function make(ret) {",
			"\t\treturn macro class Dummy extends js.html.Element {",
			"\t\t\tpublic function f():utest.Assert $b{my.BodyHelper.stmts()}",
			"\t\t\tpublic function g():$ret { cpp.NativeGc.run(true); }",
			"\t\t\tpublic function h() $b{my.NestedHelper.wrap(macro { js.Browser.window; })}",
			"\t\t};",
			"\t}",
			"}"
		].join("\n"), "my.BodyHelper,my.NestedHelper");

		// 6b. `macro class` preserves braced splices after colons in object literals, ternaries, and switch cases while still masking zero-space `function g():$e{...}`.
		checkDeps("macro_class_colon_splices", [
			"class Sample {",
			"\tpublic static function make() {",
			"\t\treturn macro class Dummy {",
			"\t\t\tpublic function f(ok:Bool, n:Int, fn:()->Int) {",
			"\t\t\t\tvar o = { label: $v{ my.ObjDep.label() } };",
			"\t\t\t\tvar x = ok ? 1 : $v{ my.TernaryDep.fallback() };",
			"\t\t\t\tvar y = ok ? fn() : $v{ my.TernaryCallDep.fallback() };",
			"\t\t\t\tswitch (n) {",
			"\t\t\t\t\tcase 0: $e{ my.SwitchDep.expr() };",
			"\t\t\t\t\tcase Foo(a): $e{ my.SwitchCtorDep.expr() };",
			"\t\t\t\t\tcase _:",
			"\t\t\t\t}",
			"\t\t\t}",
			"\t\t\tpublic function zeroSpace():$e{ js.Browser.window.alert(\"masked\"); }",
			"\t\t};",
			"\t}",
			"}"
		].join("\n"), "my.ObjDep,my.SwitchCtorDep,my.SwitchDep,my.TernaryCallDep,my.TernaryDep");

		// 7. `case macro ...:` switch patterns mask quoted pattern types while keeping trailing `if (guard)`, case body deps, and unquoted splices/`@:pos(...)` inside the pattern.
		final switchPatternSource = [
			"class Sample {",
			"\tpublic static function inspect(e, ct) {",
			"\t\tswitch (e) {",
			"\t\t\tcase macro js.Browser.alert($m) if (my.Guard.ok(m)):",
			"\t\t\t\tmy.CaseBody.handle(m);",
			"\t\t\tcase macro js.Browser.alert($e{ splicePat }):",
			"\t\t\t\tmy.SplicePatternBody.handle(splicePat);",
			"\t\t\tcase macro @:pos(my.PosHelper.here()) js.Browser.alert($m):",
			"\t\t\t\tmy.PosPatternBody.handle(m);",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch (ct) {",
			"\t\t\tcase macro :js.html.Element if (my.TypeGuard.ok()):",
			"\t\t\t\tmy.TypeBody.handle();",
			"\t\t\tcase _:",
			"\t\t}",
			"\t}",
			"}"
		].join("\n");
		checkDeps("switch_macro_pattern_and_guard", switchPatternSource,
			"my.CaseBody,my.Guard,my.PosHelper,my.PosPatternBody,my.SplicePatternBody,my.TypeBody,my.TypeGuard");
		final parsedSwitch = ParserStage.parse(switchPatternSource, "macro_root/Sample.hx");
		final maskedSwitch = HxMacroQuotationMask.maskSpans(parsedSwitch.getSource(), parsedSwitch.getMacroQuoteSpans());
		require(maskedSwitch.indexOf("splicePat") >= 0 && maskedSwitch.indexOf("js.Browser") < 0,
			"switch_macro_pattern_and_guard must unmask `$e{ splicePat }` inside `case macro` while masking `js.Browser`:\n" + maskedSwitch);

		// 8. `macro` function modifiers and dotted `haxe.macro.Context` paths are NEVER masked.
		checkDeps("macro_function_modifier_and_dotted_macro", [
			"class Sample {",
			"\tmacro static public function build() {",
			"\t\tfinal pos = haxe.macro.Context.currentPos();",
			"\t\tmy.MacroHelper.run(pos);",
			"\t\treturn macro { js.Browser.window; };",
			"\t}",
			"}"
		].join("\n"), "haxe.macro.Context,my.MacroHelper");
	}

	static function testAbstractBodiesAndMultibyteUnicode():Void {
		// 9. Abstract methods (braced, unbraced, and field initializers including `if (...)`) record and rebase quoted macro spans cleanly.
		checkDeps("abstract_methods_with_macro_quotes", [
			"abstract Helper(Int) {",
			"\tpublic static final CACHED = macro { js.Browser.document; };",
			"\tpublic static final COND = if (true) macro { js.Browser.navigator; } else null;",
			"\tpublic inline function braced() {",
			"\t\treturn macro { js.Browser.window.alert($v{my.AbsBraced.msg()}); };",
			"\t}",
			"\tpublic inline function unbraced() return macro { cpp.NativeGc.run($e{my.AbsUnbraced.flag()}); };",
			"}"
		].join("\n"), "my.AbsBraced,my.AbsUnbraced");

		// 10. Multibyte Unicode (`é😀`) before, inside, and after `macro { ... }` (including inside abstracts) preserves exact offsets.
		final unicodeSource = [
			"class Sample {",
			"\tpublic static function make() {",
			"\t\tfinal prefix = \"é😀é😀é😀\";",
			"\t\tfinal quoted = macro { final s = \"é😀\"; js.Browser.alert($v{my.UnicodeKeep.run(prefix)}); cpp.NativeGc.run(true); };",
			"\t\treturn my.UnicodeAfter.finish(quoted);",
			"\t}",
			"}",
			"abstract UnicodeAbs(Int) {",
			"\tpublic inline function quote() {",
			"\t\tfinal label = \"é😀é😀\";",
			"\t\treturn macro { js.html.Element; $v{my.UnicodeAbsKeep.tag(label)}; };",
			"\t}",
			"}"
		].join("\n");
		checkDeps("multibyte_unicode_offsets", unicodeSource, "my.UnicodeAbsKeep,my.UnicodeAfter,my.UnicodeKeep");

		// Verify line structure is preserved verbatim when masking multiline quotes containing Unicode.
		final parsed = ParserStage.parse(unicodeSource, "Sample.hx");
		final masked = HxMacroQuotationMask.maskSpans(parsed.getSource(), parsed.getMacroQuoteSpans());
		require(masked.length == unicodeSource.length, "multibyte Unicode masking changed host string length");
		require(masked.split("\n").length == unicodeSource.split("\n").length, "multibyte Unicode masking changed line count");
	}

	static function testMaskSpansEdgeCasesAndIntegrity():Void {
		// Defensive clamping, unsorted/overlapping pairs, and odd trailing element handling.
		final sample = "abc\ndef\r\nghi";
		final masked = HxMacroQuotationMask.maskSpans(sample, [99, 105, 5, 10, -4, 2, 7, 3, 1]);
		require(masked.length == sample.length, "edge-case maskSpans changed length");
		require(masked == "  c\nd  \r\n hi",
			"unexpected edge-case maskSpans result: <" + StringTools.replace(StringTools.replace(masked, "\r", "\\r"), "\n", "\\n") + ">");

		// Defensive copy and ParsedModuleIntegrity sensitivity to macroQuoteSpans.
		final parsedA = ParserStage.parse("class I { static function f() return macro { js.Browser.window; }; }", "I.hx");
		final spansCopy = parsedA.getMacroQuoteSpans();
		require(spansCopy.length >= 2, "expected non-empty macroQuoteSpans for quoted macro");
		spansCopy.push(999);
		require(parsedA.getMacroQuoteSpans().length == spansCopy.length - 1, "ParsedModule.getMacroQuoteSpans must return a defensive copy");
		final withoutSpans = new ParsedModule(parsedA.getSource(), parsedA.getDecl(), parsedA.getFilePath(), []);
		require(ParsedModuleIntegrity.revision(parsedA) != ParsedModuleIntegrity.revision(withoutSpans),
			"ParsedModuleIntegrity.revision must change when macroQuoteSpans changes");
	}

	static function testEndToEndMacroContextResolutionAndLoader():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_macro_quotation_mask_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(root + "/js");
		FileSystem.createDirectory(root + "/my");
		try {
			// Deliberately broken/unparseable target-only module on the classpath.
			// If either ResolverStage or ModuleLoader mistakenly loads `js.Browser`, parsing fails.
			File.saveContent(root + "/js/Browser.hx", "package js; class Browser { @@@ INVALID TARGET-ONLY SYNTAX @@@ ");
			File.saveContent(root + "/my/Helper.hx", [
				"package my;",
				"class Helper {",
				"\tpublic static function run():String return \"ok\";",
				"}"
			].join("\n"));
			File.saveContent(root + "/MacroPlugin.hx", [
				"class MacroPlugin {",
				"\tmacro static public function build() {",
				"\t\treturn macro @:pos(my.Helper.run()) { js.Browser.window.alert($v{my.Helper.run()}); };",
				"\t}",
				"}"
			].join("\n"));

			final defines = new haxe.ds.StringMap<String>();
			defines.set("macro", "1");
			final macroContext = MacroCompilationContext.forMacroClassPaths([root], [root]);

			// End-to-end ResolverStage in macro context: succeeds, loads my.Helper, skips broken js.Browser.
			final resolved = ResolverStage.parseProjectRoots([root], ["MacroPlugin"], defines, null, macroContext);
			final resolvedPaths = [for (m in resolved) ResolvedModule.getModulePath(m)];
			resolvedPaths.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));
			require(resolvedPaths.indexOf("MacroPlugin") >= 0, "ResolverStage missing MacroPlugin: " + resolvedPaths.join(","));
			require(resolvedPaths.indexOf("my.Helper") >= 0, "ResolverStage missing unquoted splice dep my.Helper: " + resolvedPaths.join(","));
			require(resolvedPaths.indexOf("js.Browser") < 0, "ResolverStage must not load quoted js.Browser: " + resolvedPaths.join(","));

			// End-to-end ModuleLoader in macro context: loads MacroPlugin + my.Helper without attempting to parse broken js.Browser.
			final index = TyperIndex.buildHeaders([]);
			final loader = new ModuleLoader([root], defines, index, null, true, null, null, macroContext);
			loader.loadModuleByPath("MacroPlugin");
			final loaded = loader.drainNewModules();
			final loadedPaths = [for (m in loaded) ResolvedModule.getModulePath(m)];
			require(loadedPaths.indexOf("MacroPlugin") >= 0, "ModuleLoader missing MacroPlugin: " + loadedPaths.join(","));
			require(loadedPaths.indexOf("my.Helper") >= 0, "ModuleLoader missing unquoted splice dep my.Helper: " + loadedPaths.join(","));
			require(loadedPaths.indexOf("js.Browser") < 0, "ModuleLoader must not load quoted js.Browser: " + loadedPaths.join(","));
			require(!loader.parseFailures.keys().hasNext(), "ModuleLoader must not attempt to parse quoted broken js/Browser.hx");
		} catch (error:haxe.Exception) {
			deleteRecursive(root);
			throw error;
		}
		deleteRecursive(root);
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(path + "/" + entry);
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	public static function main():Void {
		testBasicQuotesAndSplices();
		testClassQuotesSwitchPatternsAndModifiers();
		testAbstractBodiesAndMultibyteUnicode();
		testMaskSpansEdgeCasesAndIntegrity();
		testEndToEndMacroContextResolutionAndLoader();
		Sys.println("M14_MACRO_QUOTATION_DEPENDENCY_MASK:PASS");
	}
}
