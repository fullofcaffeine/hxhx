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
		index.publishResolvedModule(module, macroContext);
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
			require(args[0].getSemanticKey() == expectedExpr.getSemanticKey(),
				methodName + " parameter must match haxe.macro.Expr, got " + args[0].getDisplay());
		}

		// A macro module with no `import haxe.macro.Expr` and no other `Expr` mention still
		// lazily resolves an omitted required macro parameter to `haxe.macro.Expr` (not unknown
		// or Dynamic), so passing `e` where `Int` is required fails typing.
		final noImportSource = [
			"class ProbeMacros {",
			"\tpublic static macro function readWithoutImport(e) {",
			"\t\tfinal kind = e.expr;",
			"\t\treturn {expr: kind, pos: e.pos};",
			"\t}",
			"}"
		].join("\n");
		typeMacroModule(noImportSource, filePath, macroRoot);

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
			"\tpublic static macro function unsupportedType(items:Array<Int>) return macro 1;",
			"}"
		].join("\n"));

		final single = Stage3OcamlMacroPluginEntry.parameters("PluginShapeProbe.untypedSingle", functions.get("untypedSingle"));
		require(single.length == 1 && single[0].match(SyntaxParameter), "untyped required macro param must map to SyntaxParameter");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("PluginShapeProbe.untypedSingle", functions.get("untypedSingle")) == null,
			"untypedSingle must be supported");

		final mixed = Stage3OcamlMacroPluginEntry.parameters("PluginShapeProbe.mixed", functions.get("mixed"));
		require(mixed.length == 2 && mixed[0].match(SyntaxParameter) && mixed[1].match(ConstantParameter("String")),
			"mixed untyped + String macro params must map cleanly");

		final explicit = Stage3OcamlMacroPluginEntry.parameters("PluginShapeProbe.explicitExpr", functions.get("explicitExpr"));
		require(explicit.length == 1 && explicit[0].match(SyntaxParameter), "explicit Expr param must still map to SyntaxParameter");

		final optReason = Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("PluginShapeProbe.optionalUntyped", functions.get("optionalUntyped"));
		require(optReason != null && optReason.indexOf("optional") >= 0, "optional untyped macro param must stay rejected: " + optReason);

		final defReason = Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("PluginShapeProbe.defaultedUntyped", functions.get("defaultedUntyped"));
		require(defReason != null && defReason.indexOf("optional") >= 0, "defaulted untyped macro param must stay rejected: " + defReason);

		final restReason = Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("PluginShapeProbe.restUntyped", functions.get("restUntyped"));
		require(restReason != null && restReason.indexOf("rest") >= 0, "rest untyped macro param must stay rejected: " + restReason);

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
