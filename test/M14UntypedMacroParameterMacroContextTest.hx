import backend.ocaml.Stage3OcamlMacroPluginEntry;
import haxe.ds.StringMap;
import haxe.io.Path;
import sys.FileSystem;

/**
	Omitted required macro parameter annotations type as `haxe.macro.Expr` in macro context and
	are accepted as syntax parameters by the project-macro plugin entry adapter (`haxe_ocaml-v9f07`).

	Why
	- Upstream Haxe 4.3.7 (`typeloadFields.ml`, lines 1319-1320) types an omitted macro parameter
	  annotation as `haxe.macro.Expr` from declaration time in macro context, so helpers such as
	  `HelperMacros.typeString(e)` and `HelperMacros.getMeta(e)` can pass `e` to `Context.typeExpr`
	  or read `e.expr` without writing `:Expr`.
	- PR #311 fixed target-compile call sites (`TyMacroCallSignature`), leaving macro-context typing
	  (`TyperIndex`) and `Stage3OcamlMacroPluginEntry.parameters` rejecting omitted annotations.

	What this test verifies
	- In macro context (`MacroCompilationContext.forMacroClassPaths`), omitted required macro
	  parameters resolve to `haxe.macro.Expr` even when the module omits `import haxe.macro.Expr`,
	  supporting `e.expr`/`e.pos` access, identity `return e`, unused `ignore(e)`, and forwarding
	  to functions taking `haxe.macro.Expr`, while rejecting nonexistent fields on `e`.
	- `Stage3OcamlMacroPluginEntry.parameters` maps omitted required macro parameters to
	  `SyntaxParameter` while continuing to reject optional (`?e`), default-value (`e = ...`),
	  rest (`...e`), and unsupported explicit parameter types.
**/
class M14UntypedMacroParameterMacroContextTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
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

	static function typeMacroModule(source:String, filePath:String, macroRoot:String):TyperIndex {
		final std = stdRoot();
		final defines = new StringMap<String>();
		for (name in ["eval", "interp", "macro", "sys", "haxe4"])
			defines.set(name, "1");
		final macroContext = MacroCompilationContext.forMacroClassPaths([macroRoot], [macroRoot, std + "/eval/_std", std]);
		final module = new ResolvedModule("ProbeMacros", filePath, ParserStage.parse(HxConditionalCompilation.filterSource(source, defines), filePath));
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader([macroRoot, std + "/eval/_std", std], defines, index, macroContext);
		loader.markResolvedAlready([module]);
		TyperStage.typeResolvedModule(module, index, loader, true);
		return index;
	}

	static function checkMacroContextTyping():Void {
		final macroRoot = Path.normalize(FileSystem.absolutePath(".tmp/v9f07-macro-root"));
		final filePath = Path.join([macroRoot, "ProbeMacros.hx"]);
		final validSource = [
			"class ProbeMacros {",
			"\tstatic function takeExpr(arg:haxe.macro.Expr):haxe.macro.Expr {",
			"\t\treturn arg;",
			"\t}",
			"\tstatic function plain(x) {",
			"\t\treturn x + 1;",
			"\t}",
			"\tpublic static macro function readExpr(e) {",
			"\t\treturn switch e.expr {",
			"\t\t\tcase EConst(_): {expr: e.expr, pos: e.pos};",
			"\t\t\tcase _: e;",
			"\t\t};",
			"\t}",
			"\tpublic static macro function identity(e) {",
			"\t\treturn e;",
			"\t}",
			"\tpublic static macro function ignore(e) {",
			"\t\treturn macro 1;",
			"\t}",
			"\tpublic static macro function forward(e) {",
			"\t\treturn takeExpr(e);",
			"\t}",
			"\tpublic static macro function withDefault(label = \"hi\") {",
			"\t\tfinal copy:String = label;",
			"\t\treturn macro $v{copy};",
			"\t}",
			"}"
		].join("\n");
		final index = typeMacroModule(validSource, filePath, macroRoot);
		final info = index.getByFullName("ProbeMacros");
		require(info != null, "ProbeMacros must be indexed");
		final expectedExpr = info.staticMethod("takeExpr").getArgs()[0];
		for (methodName in ["readExpr", "identity", "ignore", "forward"]) {
			final sig = info.staticMethod(methodName);
			require(sig != null, "missing static method " + methodName);
			final args = sig.getArgs();
			require(args.length == 1, methodName + " must have 1 parameter");
			require(!args[0].isUnknown(), methodName + " parameter must not remain unknown");
			require(!args[0].isUnresolved(), methodName + " parameter must not remain unresolved");
			require(args[0].getSemanticKey() == expectedExpr.getSemanticKey(),
				methodName + " parameter must match haxe.macro.Expr, got " + args[0].getDisplay());
		}
		final plainArg = info.staticMethod("plain").getArgs()[0];
		require(plainArg.isUnknown(), "ordinary non-macro parameter must not default to Expr, got " + plainArg.getDisplay());
		final defaultArg = info.staticMethod("withDefault").getArgs()[0];
		require(defaultArg.isUnknown(), "defaulted untyped macro parameter must not default to Expr, got " + defaultArg.getDisplay());

		// A macro module with no `import haxe.macro.Expr` and no other `Expr` mention still
		// loads `haxe.macro.Expr` during signature preparation so the indexed signature itself
		// (not only local body typing) resolves `e` to `haxe.macro.Expr`.
		final noImportSource = [
			"class ProbeMacros {",
			"\tpublic static macro function readWithoutImport(e) {",
			"\t\tfinal kind = e.expr;",
			"\t\treturn {expr: kind, pos: e.pos};",
			"\t}",
			"}"
		].join("\n");
		final noImportIndex = typeMacroModule(noImportSource, filePath, macroRoot);
		final noImportInfo = noImportIndex.getByFullName("ProbeMacros");
		require(noImportInfo != null, "no-import ProbeMacros must be indexed");
		final noImportArg = noImportInfo.staticMethod("readWithoutImport").getArgs()[0];
		require(!noImportArg.isUnknown() && !noImportArg.isUnresolved(),
			"no-import macro parameter must resolve in TyperIndex, got " + noImportArg.getDisplay());
		require(noImportArg.getSemanticKey() == expectedExpr.getSemanticKey(),
			"no-import macro parameter must match haxe.macro.Expr, got " + noImportArg.getDisplay());

		// In a target compile (not typing macro bodies), a bodyless/extern macro method must NOT
		// receive an unresolved `haxe.macro.Expr` parameter in `TyperIndex`, so target call sites
		// continue to type through `TyMacroCallSignature`.
		final std = stdRoot();
		final targetDefines = new StringMap<String>();
		for (name in ["sys", "haxe4"])
			targetDefines.set(name, "1");
		final targetContext = MacroCompilationContext.standardMacroModulesOnly();
		final targetRoot = Path.normalize(FileSystem.absolutePath(".tmp/v9f07-target-root"));
		final extPath = Path.join([targetRoot, "Ext.hx"]);
		final mainPath = Path.join([targetRoot, "Main.hx"]);
		final extModule = new ResolvedModule("Ext", extPath, ParserStage.parse("extern class Ext {\n\tpublic static macro function f(e):Dynamic;\n}", extPath));
		final mainModule = new ResolvedModule("Main", mainPath,
			ParserStage.parse("class Main {\n\tstatic function main():Void {\n\t\tExt.f(1 + 2);\n\t}\n}", mainPath));
		final targetIndex = TyperIndex.buildHeaders([extModule, mainModule]);
		final targetLoader = new ModuleLoader([targetRoot, std], targetDefines, targetIndex, targetContext);
		targetLoader.markResolvedAlready([extModule, mainModule]);
		final extInfo = targetIndex.getByFullName("Ext");
		require(extInfo != null, "target extern class Ext must be indexed");
		final extArg = extInfo.staticMethod("f").getArgs()[0];
		require(extArg.isUnknown() && !extArg.isUnresolved(),
			"target-compile extern macro parameter must stay unknown (not unresolved Expr), got " + extArg.getDisplay());
		TyperStage.typeResolvedModule(mainModule, targetIndex, targetLoader, true);

		final badSource = [
			"class ProbeMacros {",
			"\tstatic function takeInt(n:Int):Int return n;",
			"\tpublic static macro function badCall(e) {",
			"\t\ttakeInt(e);",
			"\t\treturn e;",
			"\t}",
			"}"
		].join("\n");
		var failed = false;
		try {
			typeMacroModule(badSource, filePath, macroRoot);
		} catch (error:TyperError) {
			failed = true;
		}
		require(failed, "passing an untyped macro parameter where Int is required must fail typing");
	}

	static function parseFunctions(source:String):Map<String, HxFunctionDecl> {
		final decl = ParserStage.parse(source, "PluginShapeProbe.hx").getDecl();
		final out = new Map<String, HxFunctionDecl>();
		for (fn in HxClassDecl.getFunctions(HxModuleDecl.getMainClass(decl)))
			out.set(HxFunctionDecl.getName(fn), fn);
		return out;
	}

	static function checkPluginEntryShapes():Void {
		final functions = parseFunctions([
			"class PluginShapeProbe {",
			"\tpublic static macro function untypedSingle(e) return e;",
			"\tpublic static macro function mixed(e, label:String) return e;",
			"\tpublic static macro function explicitExpr(e:haxe.macro.Expr) return e;",
			"\tpublic static macro function optionalUntyped(?e) return e;",
			"\tpublic static macro function defaultedUntyped(e = null) return e;",
			"\tpublic static macro function restUntyped(...e) return macro 1;",
			"\tpublic static macro function arrayIntParam(items:Array<Int>) return macro 1;",
			"\tpublic static macro function unsupportedType(items:Map<String, Int>) return macro 1;",
			"}"
		].join("\n"));

		final single = Stage3OcamlMacroPluginEntry.parameters("PluginShapeProbe.untypedSingle", functions.get("untypedSingle"));
		require(single.length == 1
			&& single[0].match(SyntaxParameter(false, false)), "untyped required macro param must map to SyntaxParameter(false, false)");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("PluginShapeProbe.untypedSingle", functions.get("untypedSingle")) == null,
			"untypedSingle must be supported");

		final mixed = Stage3OcamlMacroPluginEntry.parameters("PluginShapeProbe.mixed", functions.get("mixed"));
		require(mixed.length == 2 && mixed[0].match(SyntaxParameter(false, false)) && mixed[1].match(ConstantParameter("String", false)),
			"mixed untyped + String macro params must map cleanly");

		final explicit = Stage3OcamlMacroPluginEntry.parameters("PluginShapeProbe.explicitExpr", functions.get("explicitExpr"));
		require(explicit.length == 1 && explicit[0].match(SyntaxParameter(false, false)),
			"explicit Expr param must still map to SyntaxParameter(false, false)");

		final opt = Stage3OcamlMacroPluginEntry.parameters("PluginShapeProbe.optionalUntyped", functions.get("optionalUntyped"));
		require(opt.length == 1
			&& opt[0].match(SyntaxParameter(true, false)), "optional untyped macro param maps to SyntaxParameter(true, false)");

		final def = Stage3OcamlMacroPluginEntry.parameters("PluginShapeProbe.defaultedUntyped", functions.get("defaultedUntyped"));
		require(def.length == 1
			&& def[0].match(SyntaxParameter(true, false)), "defaulted-null untyped macro param maps to SyntaxParameter(true, false)");

		final restReason = Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("PluginShapeProbe.restUntyped", functions.get("restUntyped"));
		require(restReason != null && restReason.indexOf("rest") >= 0, "rest untyped macro param must stay rejected: " + restReason);

		final arrayInt = Stage3OcamlMacroPluginEntry.parameters("PluginShapeProbe.arrayIntParam", functions.get("arrayIntParam"));
		require(arrayInt.length == 1
			&& arrayInt[0].match(ConstantParameter("Array<Int>", false)), "Array<Int> constant macro param maps cleanly");

		final badReason = Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("PluginShapeProbe.unsupportedType", functions.get("unsupportedType"));
		require(badReason != null
			&& badReason.indexOf("not supported yet") >= 0, "unsupported explicit type must stay rejected: " + badReason);
	}

	public static function main():Void {
		checkMacroContextTyping();
		checkPluginEntryShapes();
		Sys.println("M14_UNTYPED_MACRO_PARAMETER_MACRO_CONTEXT:PASS");
	}
}
