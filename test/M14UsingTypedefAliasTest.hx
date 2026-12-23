import haxe.ds.StringMap;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

/**
	Verify Haxe 4.3.7 `using` static-extension resolution through `typedef` aliases.

	Why
	- Standard library modules such as `haxe.macro.Tools` declare only `typedef` aliases
	  pointing at tool classes (`typedef TExprTools = ExprTools;`, etc.).
	- Previously, `TyperStage.resolveModuleDirectives` only read nominal classes from
	  `TyperIndex.getByModulePath` and `TyperIndex.resolveTypePath`, and `ModuleLoader`
	  did not prepare signature dependencies for typedef-only modules without a
	  same-named type declaration.

	What this test proves (against the real Haxe 4.3.7 compiler as upstream oracle)
	1. Typedef-only modules (`using tools.Bundle;`) lazily load cross-package target
	   modules without explicit imports and obey last-declared precedence.
	2. Mixed classes and typedefs in the same module preserve source declaration order
	   and deduplicate repeated providers by last occurrence.
	3. Direct alias directives (`using tools.Bundle.TA;`), cross-module typedef chains,
	   same-name module typedefs, nullable aliases (`Null<Ext>`), and generic/defaulted
	   aliases resolve to their nominal targets.
	4. Circular typedefs fail cleanly with `Recursive typedef is not allowed`.
	5. Structural, function, and primitive typedefs are skipped cleanly inside mixed
	   modules and accepted cleanly as 0-provider `using` targets.
	6. Private typedefs in other modules are excluded from module-level `using` and
	   rejected with `Cannot access private type` on direct `using M.Priv;`, while
	   same-module private typedefs and public typedefs aliasing a private class work.
	7. Real `using haxe.macro.Tools;` resolves all six macro tool classes and types
	   `Expr.toString()`, `ComplexType.toString()`, and `Type.toString()` against the
	   Haxe 4.3.7 standard library.
	8. `@:using(tools.Bundle)` on a nominal type also expands typedef-only modules in
	   last-declared order.
**/
class M14UsingTypedefAliasTest {
	static inline final WORK_ROOT = ".tmp/m14_using_typedef_alias";

	static function main():Void {
		deleteRecursive(WORK_ROOT);
		try {
			checkStaticNames();
			checkTypedefModuleAndPrecedence();
			checkMixedDeclarationOrderAndDeduplication();
			checkDirectChainedSameNameNullableAndGenericAliases();
			checkCircularTypedefFailsSafely();
			checkStructuralFunctionAndPrimitiveTypedefs();
			checkVisibilityRules();
			checkRealMacroTools();
			checkTypeUsingMetadataTypedefModule();
		} catch (error:Dynamic) {
			deleteRecursive(WORK_ROOT);
			throw error;
		}
		deleteRecursive(WORK_ROOT);
		Sys.println("M14_USING_TYPEDEF_ALIAS:PASS");
	}

	/** A using directive also introduces visible types for ordinary static calls. */
	static function checkStaticNames():Void {
		final root = Path.join([WORK_ROOT, "static_names"]);
		writeFiles(root, [
			"ink/Tints.hx" => [
				"package ink;",
				"class Tints {",
				"    public static function colors():Array<String> return ['mint', 'amber'];",
				"    public static function paint(label:String):String return label + '!';",
				"}",
				"class Accent { public static function shade():String return 'rose'; }",
				"private class Hidden { public static function secret():String return 'hidden'; }"
			].join("\n"),
			"app/Main.hx" => [
				"package app;",
				"using ink.Tints;",
				"class Main {",
				"    static function sample() return Accent.shade();",
				"    static function main() {",
				"        for (shade in Tints.colors()) Sys.println(shade.paint());",
				"        Sys.println(sample());",
				"    }",
				"}"
			].join("\n"),
			"app/Secret.hx" => "package app;\nusing ink.Tints;\nclass Secret { static function main() Sys.println(Hidden.secret()); }"
		]);
		require(runUpstreamOk(root, "app.Main") == "mint!\namber!\nrose\n", "upstream using scope changed");
		final program = typeProgram(root, "app.Main");
		require(inferredReturn(program.typed, "sample") == "String", "using lost a secondary type's static method");
		requireUpstreamError(root, "app.Secret", "Type not found : Hidden");
		require(expectTyperError(root, "app.Secret").indexOf("Hidden") >= 0, "using exposed a private secondary type");
	}

	static function checkTypedefModuleAndPrecedence():Void {
		final root = Path.join([WORK_ROOT, "typedef_module_prec"]);
		writeFiles(root, [
			"ext/a/ExtA.hx" => [
				"package ext.a;",
				"class ExtA {",
				"\tpublic static function onlyA(x:Int):String return 'A:' + x;",
				"\tpublic static function tag(x:Int):Int return x + 10;",
				"}"
			].join("\n"),
			"ext/b/ExtB.hx" => [
				"package ext.b;",
				"class ExtB {",
				"\tpublic static function onlyB(x:Int):Bool return x > 0;",
				"\tpublic static function tag(x:Int):String return 'B:' + x;",
				"}"
			].join("\n"),
			"tools/Bundle.hx" => [
				"package tools;",
				"import ext.a.ExtA;",
				"typedef TA = ExtA;",
				"typedef TB = ext.b.ExtB;"
			].join("\n"),
			"tools/ReversedBundle.hx" => [
				"package tools;",
				"import ext.a.ExtA;",
				"typedef TB = ext.b.ExtB;",
				"typedef TA = ExtA;"
			].join("\n"),
			"app/Main.hx" => [
				"package app;",
				"using tools.Bundle;",
				"class Main {",
				"\tstatic function checkA() return 1.onlyA();",
				"\tstatic function checkB() return 2.onlyB();",
				"\tstatic function checkTag() return 3.tag();",
				"\tstatic function main() {",
				"\t\tSys.println(checkA() + '|' + checkB() + '|' + checkTag());",
				"\t}",
				"}"
			].join("\n"),
			"app/MainReversed.hx" => [
				"package app;",
				"using tools.ReversedBundle;",
				"class MainReversed {",
				"\tstatic function checkTag() return 3.tag();",
				"\tstatic function main() {",
				"\t\tSys.println(checkTag());",
				"\t}",
				"}"
			].join("\n")
		]);

		require(runUpstreamOk(root, "app.Main") == "A:1|true|B:3\n", "upstream app.Main output mismatch");
		require(runUpstreamOk(root, "app.MainReversed") == "13\n", "upstream app.MainReversed output mismatch");

		final forward = typeProgram(root, "app.Main");
		require(usingProviders(forward.typed).join(",") == "ext.a.ExtA,ext.b.ExtB",
			"forward using providers mismatch: " + usingProviders(forward.typed).join(","));
		require(forward.index.getByFullName("ext.a.ExtA") != null && forward.index.getByFullName("ext.b.ExtB") != null,
			"lazy loading did not publish cross-package typedef targets");
		require(inferredReturn(forward.typed, "checkTag") == "String",
			"expected ExtB.tag (String) to win over ExtA.tag (Int), got: " + inferredReturn(forward.typed, "checkTag"));

		final reversed = typeProgram(root, "app.MainReversed");
		require(usingProviders(reversed.typed).join(",") == "ext.b.ExtB,ext.a.ExtA",
			"reversed using providers mismatch: " + usingProviders(reversed.typed).join(","));
		require(inferredReturn(reversed.typed, "checkTag") == "Int",
			"expected ExtA.tag (Int) to win in reversed order, got: " + inferredReturn(reversed.typed, "checkTag"));
	}

	static function checkMixedDeclarationOrderAndDeduplication():Void {
		final root = Path.join([WORK_ROOT, "mixed_order_dedup"]);
		writeFiles(root, [
			"ext/ExtA.hx" => "package ext;\nclass ExtA {\n\tpublic static function tag(x:Int):Int return x + 1;\n}\n",
			"ext/ExtB.hx" => "package ext;\nclass ExtB {\n\tpublic static function tag(x:Int):String return 'B:' + x;\n}\n",
			"mix/TypedefThenClass.hx" => [
				"package mix;",
				"typedef AliasFirst = ext.ExtA;",
				"class ClsSecond {",
				"\tpublic static function tag(x:Int):String return 'ClsSecond:' + x;",
				"}"
			].join("\n"),
			"mix/ClassThenTypedef.hx" => [
				"package mix;",
				"class ClsFirst {",
				"\tpublic static function tag(x:Int):Int return x + 2;",
				"}",
				"typedef AliasSecond = ext.ExtB;"
			].join("\n"),
			"mix/DuplicateProviders.hx" => [
				"package mix;",
				"typedef First = ext.ExtA;",
				"typedef Mid = ext.ExtB;",
				"typedef Again = ext.ExtA;"
			].join("\n"),
			"MainTypedefFirst.hx" => [
				"using mix.TypedefThenClass;",
				"class MainTypedefFirst {",
				"\tstatic function check() return 1.tag();",
				"\tstatic function main() Sys.println(check());",
				"}"
			].join("\n"),
			"MainClassFirst.hx" => [
				"using mix.ClassThenTypedef;",
				"class MainClassFirst {",
				"\tstatic function check() return 1.tag();",
				"\tstatic function main() Sys.println(check());",
				"}"
			].join("\n"),
			"MainDup.hx" => [
				"using mix.DuplicateProviders;",
				"class MainDup {",
				"\tstatic function check() return 1.tag();",
				"\tstatic function main() Sys.println(check());",
				"}"
			].join("\n")
		]);

		require(runUpstreamOk(root, "MainTypedefFirst") == "ClsSecond:1\n", "upstream MainTypedefFirst mismatch");
		require(runUpstreamOk(root, "MainClassFirst") == "B:1\n", "upstream MainClassFirst mismatch");
		require(runUpstreamOk(root, "MainDup") == "2\n", "upstream MainDup mismatch");

		final tdFirst = typeProgram(root, "MainTypedefFirst");
		require(usingProviders(tdFirst.typed).join(",") == "ext.ExtA,mix.TypedefThenClass.ClsSecond",
			"typedef-then-class order wrong: " + usingProviders(tdFirst.typed).join(","));
		require(inferredReturn(tdFirst.typed, "check") == "String", "typedef-then-class must pick later class");

		final clsFirst = typeProgram(root, "MainClassFirst");
		require(usingProviders(clsFirst.typed).join(",") == "mix.ClassThenTypedef.ClsFirst,ext.ExtB",
			"class-then-typedef order wrong: " + usingProviders(clsFirst.typed).join(","));
		require(inferredReturn(clsFirst.typed, "check") == "String", "class-then-typedef must pick later typedef");

		final dup = typeProgram(root, "MainDup");
		require(usingProviders(dup.typed).join(",") == "ext.ExtB,ext.ExtA",
			"duplicate provider dedup must retain last occurrence: " + usingProviders(dup.typed).join(","));
		require(inferredReturn(dup.typed, "check") == "Int", "duplicate provider must pick last occurrence");
	}

	static function checkDirectChainedSameNameNullableAndGenericAliases():Void {
		final root = Path.join([WORK_ROOT, "direct_chained_generic"]);
		writeFiles(root, [
			"ext/ExtA.hx" => "package ext;\nclass ExtA {\n\tpublic static function onlyA(x:Int):String return 'A:' + x;\n}\n",
			"ext/ExtB.hx" => "package ext;\nclass ExtB {\n\tpublic static function onlyB(x:Int):Bool return x > 0;\n}\n",
			"ext/ExtG.hx" => "package ext;\nclass ExtG<T> {\n\tpublic static function onlyG(x:Int):String return 'G:' + x;\n}\n",
			"tools/Bundle.hx" => [
				"package tools;",
				"typedef TA = ext.ExtA;",
				"typedef TB = ext.ExtB;",
				"typedef NullableA = Null<ext.ExtA>;",
				"typedef GenericG<T> = ext.ExtG<T>;",
				"typedef DefaultedG<T = Int> = ext.ExtG<T>;"
			].join("\n"),
			"chain/M2.hx" => "package chain;\ntypedef B = ext.ExtB;\n",
			"chain/M1.hx" => "package chain;\ntypedef A = chain.M2.B;\ntypedef C = A;\n",
			"SameName.hx" => "typedef SameName = ext.ExtA;\ntypedef Sibling = ext.ExtB;\n",
			"MainDirect.hx" => [
				"using tools.Bundle.TA;",
				"class MainDirect {",
				"\tstatic function check():String return 1.onlyA();",
				"\tstatic function main() Sys.println(check());",
				"}"
			].join("\n"),
			"MainDirectExcludesB.hx" => [
				"using tools.Bundle.TA;",
				"class MainDirectExcludesB {",
				"\tstatic function check() return 1.onlyB();",
				"\tstatic function main() check();",
				"}"
			].join("\n"),
			"MainChained.hx" => [
				"using chain.M1.C;",
				"class MainChained {",
				"\tstatic function check():Bool return 2.onlyB();",
				"\tstatic function main() Sys.println(check());",
				"}"
			].join("\n"),
			"MainSameName.hx" => [
				"using SameName;",
				"class MainSameName {",
				"\tstatic function main() Sys.println(1.onlyA() + '|' + 2.onlyB());",
				"}"
			].join("\n"),
			"MainNullableAndGeneric.hx" => [
				"using tools.Bundle.NullableA;",
				"using tools.Bundle.GenericG;",
				"using tools.Bundle.DefaultedG;",
				"class MainNullableAndGeneric {",
				"\tstatic function main() Sys.println(1.onlyA() + '|' + 2.onlyG());",
				"}"
			].join("\n")
		]);

		require(runUpstreamOk(root, "MainDirect") == "A:1\n", "upstream MainDirect mismatch");
		requireUpstreamError(root, "MainDirectExcludesB", "Int has no field onlyB");
		require(runUpstreamOk(root, "MainChained") == "true\n", "upstream MainChained mismatch");
		require(runUpstreamOk(root, "MainSameName") == "A:1|true\n", "upstream MainSameName mismatch");
		require(runUpstreamOk(root, "MainNullableAndGeneric") == "A:1|G:2\n", "upstream MainNullableAndGeneric mismatch");

		final direct = typeProgram(root, "MainDirect");
		require(usingProviders(direct.typed).join(",") == "ext.ExtA", "direct alias must resolve only TA");

		final excluded = typeProgram(root, "MainDirectExcludesB");
		require(usingProviders(excluded.typed).join(",") == "ext.ExtA", "direct alias must not expose sibling TB");
		require(inferredReturn(excluded.typed, "check") == "Dynamic",
			"1.onlyB() must not resolve via using tools.Bundle.TA, got: " + inferredReturn(excluded.typed, "check"));

		final chained = typeProgram(root, "MainChained");
		require(usingProviders(chained.typed).join(",") == "ext.ExtB", "chained alias must resolve transitively to ext.ExtB");

		final sameName = typeProgram(root, "MainSameName");
		require(usingProviders(sameName.typed).join(",") == "ext.ExtA,ext.ExtB",
			"same-name typedef module must expose both typedefs: " + usingProviders(sameName.typed).join(","));

		final nullableAndGeneric = typeProgram(root, "MainNullableAndGeneric");
		require(usingProviders(nullableAndGeneric.typed).join(",") == "ext.ExtA,ext.ExtG,ext.ExtG",
			"nullable/generic direct aliases mismatch: " + usingProviders(nullableAndGeneric.typed).join(","));
	}

	static function checkCircularTypedefFailsSafely():Void {
		final root = Path.join([WORK_ROOT, "circular_typedef"]);
		writeFiles(root, [
			"Loop.hx" => "typedef A = B;\ntypedef B = A;\n",
			"Main.hx" => "using Loop;\nclass Main {\n\tstatic function main() {}\n}\n"
		]);

		requireUpstreamError(root, "Main", "Recursive typedef is not allowed");
		final error = expectTyperError(root, "Main");
		require(error.indexOf("Recursive typedef is not allowed") >= 0, "expected circular typedef error, got: " + error);
	}

	static function checkStructuralFunctionAndPrimitiveTypedefs():Void {
		final root = Path.join([WORK_ROOT, "structural_typedefs"]);
		writeFiles(root, [
			"ExtA.hx" => "class ExtA {\n\tpublic static function ping(x:Int):String return 'ok:' + x;\n}\n",
			"MixedStruct.hx" => [
				"typedef S = { x:Int };",
				"typedef F = Int -> String;",
				"typedef P = Int;",
				"typedef TA = ExtA;"
			].join("\n"),
			"StructOnly.hx" => "typedef S = { x:Int };\n",
			"MainMixed.hx" => "using MixedStruct;\nclass MainMixed {\n\tstatic function main() Sys.println(4.ping());\n}\n",
			"MainStructModule.hx" => "using StructOnly;\nclass MainStructModule {\n\tstatic function main() Sys.println('ok');\n}\n",
			"MainStructDirect.hx" => "using StructOnly.S;\nclass MainStructDirect {\n\tstatic function main() Sys.println('ok');\n}\n"
		]);

		require(runUpstreamOk(root, "MainMixed") == "ok:4\n", "upstream MainMixed mismatch");
		require(runUpstreamOk(root, "MainStructModule") == "ok\n", "upstream MainStructModule mismatch");
		require(runUpstreamOk(root, "MainStructDirect") == "ok\n", "upstream MainStructDirect mismatch");

		final mixed = typeProgram(root, "MainMixed");
		require(usingProviders(mixed.typed).join(",") == "ExtA", "mixed structural module must keep nominal typedef");

		final structMod = typeProgram(root, "MainStructModule");
		require(usingProviders(structMod.typed).length == 0, "structural-only module should contribute 0 providers");

		final structDirect = typeProgram(root, "MainStructDirect");
		require(usingProviders(structDirect.typed).length == 0, "direct structural typedef should contribute 0 providers");
	}

	static function checkVisibilityRules():Void {
		final root = Path.join([WORK_ROOT, "visibility"]);
		writeFiles(root, [
			"ExtA.hx" => "class ExtA {\n\tpublic static function fromA(x:Int):String return 'A:' + x;\n}\n",
			"ExtB.hx" => "class ExtB {\n\tpublic static function fromB(x:Int):String return 'B:' + x;\n}\n",
			"pkg/Vis.hx" => "package pkg;\nprivate typedef Priv = ExtA;\ntypedef Pub = ExtB;\n",
			"PrivOnly.hx" => "private typedef PrivOnly = ExtA;\n",
			"PubToPrivCls.hx" => [
				"private class SecretExt {",
				"\tpublic static function secret(x:Int):String return 'secret:' + x;",
				"}",
				"typedef Exposed = SecretExt;"
			].join("\n"),
			"MainModuleSkipsPriv.hx" => [
				"using pkg.Vis;",
				"class MainModuleSkipsPriv {",
				"\tstatic function main() Sys.println(1.fromB());",
				"}"
			].join("\n"),
			"MainModuleCannotUsePriv.hx" => [
				"using pkg.Vis;",
				"class MainModuleCannotUsePriv {",
				"\tstatic function check() return 1.fromA();",
				"\tstatic function main() check();",
				"}"
			].join("\n"),
			"MainDirectPriv.hx" => [
				"using pkg.Vis.Priv;",
				"class MainDirectPriv {",
				"\tstatic function main() {}",
				"}"
			].join("\n"),
			"MainSameModulePriv.hx" => [
				"using MainSameModulePriv.LocalPriv;",
				"private typedef LocalPriv = ExtA;",
				"class MainSameModulePriv {",
				"\tstatic function main() Sys.println(1.fromA());",
				"}"
			].join("\n"),
			"MainPubToPrivCls.hx" => [
				"using PubToPrivCls;",
				"class MainPubToPrivCls {",
				"\tstatic function main() Sys.println(1.secret());",
				"}"
			].join("\n"),
			"MainPrivOnlyModule.hx" => [
				"using PrivOnly;",
				"class MainPrivOnlyModule {",
				"\tstatic function main() Sys.println('ok');",
				"}"
			].join("\n")
		]);

		require(runUpstreamOk(root, "MainModuleSkipsPriv") == "B:1\n", "upstream MainModuleSkipsPriv mismatch");
		requireUpstreamError(root, "MainModuleCannotUsePriv", "Int has no field fromA");
		requireUpstreamError(root, "MainDirectPriv", "Cannot access private type Priv in module pkg.Vis");
		require(runUpstreamOk(root, "MainSameModulePriv") == "A:1\n", "upstream MainSameModulePriv mismatch");
		require(runUpstreamOk(root, "MainPubToPrivCls") == "secret:1\n", "upstream MainPubToPrivCls mismatch");
		require(runUpstreamOk(root, "MainPrivOnlyModule") == "ok\n", "upstream MainPrivOnlyModule mismatch");

		final skipsPriv = typeProgram(root, "MainModuleSkipsPriv");
		require(usingProviders(skipsPriv.typed).join(",") == "ExtB", "private typedef leaked through module using");

		final privCall = typeProgram(root, "MainModuleCannotUsePriv");
		require(usingProviders(privCall.typed).join(",") == "ExtB", "private typedef must stay excluded from module using");
		require(inferredReturn(privCall.typed, "check") == "Dynamic",
			"1.fromA() must not resolve through private typedef, got: " + inferredReturn(privCall.typed, "check"));

		final directPrivErr = expectTyperError(root, "MainDirectPriv");
		require(directPrivErr.indexOf("Cannot access private type Priv in module pkg.Vis") >= 0, "expected private type diagnostic, got: " + directPrivErr);

		final sameModPriv = typeProgram(root, "MainSameModulePriv");
		require(usingProviders(sameModPriv.typed).join(",") == "ExtA", "same-module private typedef must resolve");

		final pubToPriv = typeProgram(root, "MainPubToPrivCls");
		require(usingProviders(pubToPriv.typed).join(",") == "PubToPrivCls.SecretExt",
			"public typedef aliasing private class must expose provider: " + usingProviders(pubToPriv.typed).join(","));

		final privOnly = typeProgram(root, "MainPrivOnlyModule");
		require(usingProviders(privOnly.typed).length == 0, "private-only module using must contribute 0 providers");
	}

	static function checkRealMacroTools():Void {
		final root = Path.join([WORK_ROOT, "real_macro_tools"]);
		writeFiles(root, [
			"MacroToolsProbe.hx" => [
				"import haxe.macro.Expr;",
				"import haxe.macro.Type;",
				"using haxe.macro.Tools;",
				"class MacroToolsProbe {",
				"\tpublic static function renderExpr(e:Expr) return e.toString();",
				"\tpublic static function renderComplex(ct:ComplexType) return ct.toString();",
				"\tpublic static function renderType(t:Type) return t.toString();",
				"\tpublic static function renderTypedExpr(te:TypedExpr) return te.toString();",
				"\tpublic static function smoke():Void Sys.println('macro-ok');",
				"}"
			].join("\n")
		]);

		final process = new sys.io.Process(haxeBinary(), ["-cp", root, "--macro", "MacroToolsProbe.smoke()", "--no-output"]);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0 && stdout == "macro-ok\n", "upstream MacroToolsProbe macro check failed (exit " + code + "):\n" + stderr);

		final typed = typeProgram(root, "MacroToolsProbe", true).typed;
		final providers = usingProviders(typed);
		require(providers.join(",") == "haxe.macro.ExprTools,haxe.macro.ComplexTypeTools,haxe.macro.TypeTools,haxe.macro.MacroStringTools,haxe.macro.TypedExprTools,haxe.macro.PositionTools",
			"haxe.macro.Tools resolved providers mismatch: "
			+ providers.join(","));
		for (name in ["renderExpr", "renderComplex", "renderType", "renderTypedExpr"])
			require(inferredReturn(typed, name) == "String", name + " must infer String via haxe.macro.Tools, got: " + inferredReturn(typed, name));
	}

	static function checkTypeUsingMetadataTypedefModule():Void {
		final root = Path.join([WORK_ROOT, "meta_using_typedef_module"]);
		writeFiles(root, [
			"ExtA.hx" => "class ExtA {\n\tpublic static function tag(b:Box):Int return 1;\n}\n",
			"ExtB.hx" => "class ExtB {\n\tpublic static function tag(b:Box):String return 'meta-B';\n}\n",
			"Tools.hx" => "typedef A = ExtA;\ntypedef B = ExtB;\n",
			"Box.hx" => "@:using(Tools)\nclass Box {\n\tpublic function new() {}\n}\n",
			"Main.hx" => [
				"class Main {",
				"\tstatic function check() return new Box().tag();",
				"\tstatic function main() Sys.println(check());",
				"}"
			].join("\n")
		]);

		require(runUpstreamOk(root, "Main") == "meta-B\n", "upstream @:using(Tools) mismatch");
		final result = typeProgram(root, "Main");
		require(inferredReturn(result.typed, "check") == "String",
			"@:using(Tools) must pick last typedef ExtB (String), got: " + inferredReturn(result.typed, "check"));
	}

	static function typeProgram(root:String, modulePath:String, macroContextEnabled:Bool = false):{index:TyperIndex, typed:TypedModule} {
		final std = stdRoot();
		final defines = new StringMap<String>();
		for (define in ["eval", "interp", "sys", "haxe4"])
			defines.set(define, "1");
		if (macroContextEnabled)
			defines.set("macro", "1");
		final classPaths = [root, std + "/eval/_std", std];
		final filePath = Path.join([root, modulePath.split(".").join("/") + ".hx"]);
		final source = HxConditionalCompilation.filterSource(File.getContent(filePath), defines);
		final module = new ResolvedModule(modulePath, filePath, ParserStage.parse(source, filePath));
		final index = TyperIndex.buildHeaders([module]);
		final macroContext = macroContextEnabled ? MacroCompilationContext.forMacroClassPaths([root], classPaths) : null;
		final loader = new ModuleLoader(classPaths, defines, index, null, false, null, null, macroContext);
		loader.markResolvedAlready([module]);
		final typed = TyperStage.typeResolvedModule(module, index, loader, true);
		return {index: index, typed: typed};
	}

	static function expectTyperError(root:String, modulePath:String):String {
		try {
			typeProgram(root, modulePath);
		} catch (error:TyperError) {
			return error.toString();
		}
		throw modulePath + " was accepted by hxhx; upstream rejects it";
	}

	static function usingProviders(typed:TypedModule):Array<String> {
		final out = new Array<String>();
		for (directive in typed.getEnv().getResolvedDirectives())
			if (directive.getKind().match(TyModuleDirectiveKind.UsingType))
				for (provider in directive.getProviders())
					out.push(provider.getCanonicalName());
		return out;
	}

	static function inferredReturn(typed:TypedModule, functionName:String):String {
		for (cls in typed.getTypedClasses())
			for (fn in cls.getFunctions())
				if (HxFunctionDecl.getName(fn.getSourceDeclaration()) == functionName)
					return fn.getEnvironment().getReturnExprType().getDisplay();
		throw "missing function " + functionName;
	}

	static function writeFiles(root:String, files:Map<String, String>):Void {
		deleteRecursive(root);
		for (relative => content in files) {
			final fullPath = Path.join([root, relative]);
			FileSystem.createDirectory(Path.directory(fullPath));
			File.saveContent(fullPath, content);
		}
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (!FileSystem.isDirectory(path)) {
			FileSystem.deleteFile(path);
			return;
		}
		for (entry in FileSystem.readDirectory(path))
			deleteRecursive(Path.join([path, entry]));
		FileSystem.deleteDirectory(path);
	}

	static function haxeBinary():String {
		return FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function runUpstreamOk(root:String, mainClass:String):String {
		final process = new sys.io.Process(haxeBinary(), ["-cp", root, "-main", mainClass, "--interp"]);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, "upstream Haxe failed for " + mainClass + " (exit " + code + "):\n" + stderr);
		return stdout;
	}

	static function requireUpstreamError(root:String, mainClass:String, expectedSnippet:String):Void {
		final process = new sys.io.Process(haxeBinary(), ["-cp", root, "-main", mainClass, "--interp"]);
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code != 0 && stderr.indexOf(expectedSnippet) >= 0, "upstream Haxe did not reject "
			+ mainClass
			+ " with `"
			+ expectedSnippet
			+ "`:\n"
			+ stderr);
	}

	static function stdRoot():String {
		final configured = Sys.getEnv("HAXE_STD_PATH");
		if (configured != null && configured != "" && FileSystem.isDirectory(configured))
			return Path.removeTrailingSlashes(configured);
		final lixManaged = Path.join([Sys.getEnv("HOME"), "haxe", "versions", "4.3.7", "std"]);
		if (FileSystem.isDirectory(lixManaged))
			return lixManaged;
		throw "Could not locate the Haxe 4.3.7 standard library. Set HAXE_STD_PATH or install that version through Lix.";
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
