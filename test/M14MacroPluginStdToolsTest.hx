import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

/**
	Regression suite for Gate 1 Lite Round 2 `macro_plugin_std` tools and pure-Haxe helpers:
	1. Real `macro_plugin_std` execution under `--interp` (using a minimal `ContextHost`-free
	   `Context` shim that delegates `makeExpr` directly to the real `MacroContextMakeExpr` while
	   loading the real `PositionTools`, `TypedExprTools`, `ComplexTypeTools`, `TypeTools`, and
	   upstream `Tools`/`ExprTools`/`Printer` via `using haxe.macro.Tools;`):
	   - `PositionTools` (`make`, `getInfos`, `here`, `toLocation` explicit error)
	   - `TypedExprTools` (`with`, `iter`, `map`, `mapWithType`, `toString` compact + pretty)
	   - `ComplexTypeTools` (`toString`, `toType` null + `Context.resolveType` delegation)
	   - `TypeTools.map` and `TypeTools.applyTypeParameters` across all `haxe.macro.Type`
		 constructors (including `TAnonymous` non-mutation, stock wrapper identity, `TMono`,
		 `TFun`, `TDynamic`, and shallow/cycle-guarded `TLazy(ft)` forcing)
	   - `Context.makeExpr` for `null`, `Bool`, positive/negative `Int` (including `Int32` min),
		 positive/negative `Float` (including `0.0`, `1.0`, `NaN`, `±Infinity`), `String`, nested
		 `Array`, `TObject` anonymous objects (sorted fields + `Quoted`/`Unquoted` `QuoteStatus`),
		 `IntMap`/`StringMap`/`ObjectMap` (including empty maps), 0-arg / N-arg / nested / packaged
		 `TEnum`, every inner node position, and explicit rejection of unsupported values (class
		 instances, functions, `Class<T>`, `Enum<T>`).
	   - `MacroTypedExprToExpr` (`toExpr` and `storeTypedExpr` for `TConst` and complex expressions).
	2. Live upstream Haxe 4.3.7 parity check comparing `Context.makeExpr` printed expressions
	   against stock Haxe 4.3.7's macro `Context.makeExpr`.
	3. Unstubbed compile check (`haxe --no-output`) proving upstream `haxe.macro.Tools`,
	   `ExprTools`, and `Printer` compile cleanly against the real
	   `packages/hxhx-core/macro_plugin_std` (including real `Context.hx`).
	4. hxhx `MacroCompilationContext` (`macro=1`, `eval=1`) preprocessing + parsing check and
	   governance invariant checks (`TLazy(ft)` forcing, zero `Context.load` / `Context.sExpr`).
**/
class M14MacroPluginStdToolsTest {
	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_macro_plugin_std_tools_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(root);
		try {
			final pluginMakeExprLines = runPluginStdInterpSuite(root);
			final upstreamMakeExprLines = runUpstreamMakeExprOracle(root);
			compareLines("Context.makeExpr vs Haxe 4.3.7", pluginMakeExprLines, upstreamMakeExprLines);
			checkUnstubbedToolsCompile(root);
			checkMacroContextParseSurface();
			checkGovernanceInvariants();
		} catch (error:Dynamic) {
			deleteTree(root);
			throw error;
		}
		deleteTree(root);
		Sys.println("M14_MACRO_PLUGIN_STD_TOOLS:PASS");
	}

	/**
		Run the comprehensive runtime suite against the real `macro_plugin_std` files
		(`PositionTools.hx`, `TypedExprTools.hx`, `ComplexTypeTools.hx`, `TypeTools.hx`,
		`MacroContextMakeExpr.hx`) plus upstream `haxe.macro.Tools`, `ExprTools`, and `Printer`.

		Why a minimal `Context` overlay is used only for this `--interp` child run:
		`macro_plugin_std/haxe/macro/Context.hx` initializes `static final types` with a closure
		referencing `@:native("HxHxMacroModuleHost") ContextHost.call`, which links inside native
		OCaml plugins but does not exist in Haxe's `--interp` eval VM. This overlay delegates
		`makeExpr` straight to the real `hxhxmacrohost.MacroContextMakeExpr.makeExpr` and keeps
		`makePosition`/`getPosInfos` identical to `Context.hx`; the real `Context.hx` is verified
		directly without any overlay in `checkUnstubbedToolsCompile`.
	**/
	static function runPluginStdInterpSuite(root:String):Array<String> {
		final stubDir = root + "/context_interp_overlay";
		FileSystem.createDirectory(stubDir + "/haxe/macro");
		File.saveContent(stubDir + "/haxe/macro/Context.hx", [
			"package haxe.macro;",
			"import haxe.macro.Expr;",
			"import haxe.macro.Type;",
			"import hxhxmacrohost.MacroContextMakeExpr;",
			"import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition;",
			"class Context {",
			"\t@:allow(haxe.macro.TypeTools)",
			"\tstatic final types = new InterpTypeStub();",
			"\tpublic static final stubCurrentPos:Position = makePosition({min: 31, max: 47, file: \"current_pos.hx\"});",
			"\tpublic static var resolveTypeCalls:Int = 0;",
			"\tpublic static var lastResolvedComplexType:Null<ComplexType> = null;",
			"\tpublic static var lastResolvedPos:Null<Position> = null;",
			"\tpublic static var nextResolvedType:Null<Type> = null;",
			"\tpublic static function currentPos():Position return stubCurrentPos;",
			"\tpublic static function makePosition(inf:{min:Int, max:Int, file:String}):Position {",
			"\t\tfinal facts:MacroSyntaxWirePosition = {file: inf.file, min: inf.min, max: inf.max};",
			"\t\treturn cast facts;",
			"\t}",
			"\tpublic static function getPosInfos(p:Position):{min:Int, max:Int, file:String} {",
			"\t\tfinal facts:MacroSyntaxWirePosition = cast p;",
			"\t\treturn {min: facts.min, max: facts.max, file: facts.file};",
			"\t}",
			"\tpublic static function makeExpr(v:Dynamic, pos:Position):Expr {",
			"\t\treturn MacroContextMakeExpr.makeExpr(v, pos);",
			"\t}",
			"\tpublic static function error(msg:String, pos:Position, ?depth:Int = 0):Dynamic throw msg;",
			"\tpublic static function parseInlineString(expr:String, pos:Position):Expr throw \"unused\";",
			"\tpublic static function follow(t:Type, ?once:Bool):Type return t;",
			"\tpublic static function followWithAbstracts(t:Type, ?once:Bool = false):Type return t;",
			"\tpublic static function resolveType(t:ComplexType, p:Position):Type {",
			"\t\tresolveTypeCalls++;",
			"\t\tlastResolvedComplexType = t;",
			"\t\tlastResolvedPos = p;",
			"\t\treturn nextResolvedType;",
			"\t}",
			"\tpublic static function unify(t1:Type, t2:Type):Bool return false;",
			"\tpublic static function toComplexType(t:Null<Type>):Null<ComplexType> return null;",
			"}",
			"private class InterpTypeStub {",
			"\tpublic function new() {}",
			"\tpublic function toString(t:Type):String return \"\";",
			"}"
		].join("\n"));

		final probeDir = root + "/probe";
		FileSystem.createDirectory(probeDir + "/pkg");
		File.saveContent(probeDir + "/SampleTopEnum.hx", [
			"enum SampleTopEnum {",
			"\tEmpty;",
			"\tPair(label:String, count:Int);",
			"\tWrap(inner:SampleTopEnum);",
			"}"
		].join("\n"));
		File.saveContent(probeDir + "/pkg/PkgSampleEnum.hx", [
			"package pkg;",
			"enum PkgSampleEnum {",
			"\tAlpha;",
			"\tBeta(n:Int, s:String);",
			"}"
		].join("\n"));
		File.saveContent(probeDir + "/ProbeMain.hx", probeMainSource());

		// Note: Haxe gives later `-cp` entries higher priority, so `stubDir` overrides only
		// `Context.hx`, while all other `macro_plugin_std` modules come from the real directory.
		final output = runHaxe([
			"-cp",
			"packages/hxhx-core/src",
			"-cp",
			"packages/hxhx-core/macro_plugin_std",
			"-cp",
			stubDir,
			"-cp",
			probeDir,
			"-main",
			"ProbeMain",
			"--interp"
		]);
		final lines = splitNonEmptyLines(output);
		require(lines.length > 0 && lines[lines.length - 1] == "PROBE_SUITE:PASS", "ProbeMain did not finish cleanly:\n" + output);
		return [for (line in lines) if (StringTools.startsWith(line, "ORACLE:")) line];
	}

	/** Run stock Haxe 4.3.7 macro `Context.makeExpr` on the same shared matrix as an oracle. */
	static function runUpstreamMakeExprOracle(root:String):Array<String> {
		final oracleDir = root + "/oracle";
		FileSystem.createDirectory(oracleDir + "/pkg");
		File.saveContent(oracleDir + "/SampleTopEnum.hx", [
			"enum SampleTopEnum {",
			"\tEmpty;",
			"\tPair(label:String, count:Int);",
			"\tWrap(inner:SampleTopEnum);",
			"}"
		].join("\n"));
		File.saveContent(oracleDir + "/pkg/PkgSampleEnum.hx", [
			"package pkg;",
			"enum PkgSampleEnum {",
			"\tAlpha;",
			"\tBeta(n:Int, s:String);",
			"}"
		].join("\n"));
		File.saveContent(oracleDir + "/OracleMacro.hx", [
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"import haxe.macro.Printer;",
			"class OracleMacro {",
			"\tpublic static macro function run():Expr {",
			"\t\tfinal pos = Context.makePosition({min: 7, max: 19, file: \"make_expr.hx\"});",
			"\t\tfinal printer = new Printer();",
			"\t\tfinal out = new Array<String>();",
			"\t\tfunction record(label:String, value:Dynamic):Void {",
			"\t\t\tout.push(\"ORACLE:\" + label + \"=\" + printer.printExpr(Context.makeExpr(value, pos)));",
			"\t\t}",
			"\t\trecord(\"null\", null);",
			"\t\trecord(\"true\", true);",
			"\t\trecord(\"false\", false);",
			"\t\trecord(\"0\", 0);",
			"\t\trecord(\"42\", 42);",
			"\t\trecord(\"-1\", -1);",
			"\t\trecord(\"-42\", -42);",
			"\t\trecord(\"int32min\", -2147483647 - 1);",
			"\t\trecord(\"0.0\", 0.0);",
			"\t\trecord(\"1.0\", 1.0);",
			"\t\trecord(\"3.14\", 3.14);",
			"\t\trecord(\"-3.14\", -3.14);",
			"\t\trecord(\"nan\", Math.NaN);",
			"\t\trecord(\"posinf\", Math.POSITIVE_INFINITY);",
			"\t\trecord(\"neginf\", Math.NEGATIVE_INFINITY);",
			"\t\trecord(\"str_empty\", \"\");",
			"\t\trecord(\"str_escaped\", \"hi\\n\\\"x\\\"\");",
			"\t\trecord(\"arr_empty\", []);",
			"\t\trecord(\"arr_nested\", [1, \"two\", true, null, [-3, 2.5]]);",
			"\t\trecord(\"anon_empty\", {});",
			"\t\trecord(\"anon_single\", {only: 1});",
			"\t\tfinal oddKey:Dynamic = {};",
			"\t\tReflect.setField(oddKey, \"a-b\", 1);",
			"\t\trecord(\"anon_quoted_dash\", oddKey);",
			"\t\tfinal kwKey:Dynamic = {};",
			"\t\tReflect.setField(kwKey, \"class\", 2);",
			"\t\trecord(\"anon_quoted_kw\", kwKey);",
			"\t\trecord(\"enum_0\", SampleTopEnum.Empty);",
			"\t\trecord(\"enum_n\", SampleTopEnum.Pair(\"k\", 7));",
			"\t\trecord(\"enum_nested\", SampleTopEnum.Wrap(SampleTopEnum.Empty));",
			"\t\trecord(\"pkg_enum_0\", pkg.PkgSampleEnum.Alpha);",
			"\t\trecord(\"pkg_enum_n\", pkg.PkgSampleEnum.Beta(9, \"ok\"));",
			"\t\tfinal joined = out.join(\"\\n\");",
			"\t\treturn macro Sys.println($v{joined});",
			"\t}",
			"}"
		].join("\n"));
		File.saveContent(oracleDir + "/OracleMain.hx", "class OracleMain { static function main() OracleMacro.run(); }\n");
		final output = runHaxe(["-cp", oracleDir, "-main", "OracleMain", "--interp"]);
		return splitNonEmptyLines(output);
	}

	/** Prove upstream `haxe.macro.Tools` compiles cleanly against the real unstubbed `macro_plugin_std`. */
	static function checkUnstubbedToolsCompile(root:String):Void {
		final dir = root + "/unstubbed_compile";
		FileSystem.createDirectory(dir);
		File.saveContent(dir + "/ToolsCompileProbe.hx", [
			"import haxe.macro.Compiler;",
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"import haxe.macro.PositionTools;",
			"import haxe.macro.Type;",
			"using haxe.macro.Tools;",
			"class ToolsCompileProbe {",
			"\tpublic static function exercise(e:Expr, ct:ComplexType, t:Type, te:TypedExpr):String {",
			"\t\tfinal p = PositionTools.here();",
			"\t\tfinal info = p.getInfos();",
			"\t\tfinal made = Context.makeExpr({file: info.file, values: [1, -2, 3.5]}, p);",
			"\t\tfinal resolvedCt:Null<Type> = ct.toType();",
			"\t\tfinal mappedExpr = e.map(child -> child);",
			"\t\tfinal mappedType = t.map(sub -> sub);",
			"\t\tfinal mappedTyped = te.map(child -> child);",
			"\t\tfinal typedText = te.toString(true);",
			"\t\tfinal unTyped = Context.getTypedExpr(te);",
			"\t\tfinal stored = Context.storeTypedExpr(te);",
			"\t\tfinal storedRaw = Context.storeExpr(e);",
			"\t\tfinal withImp = Context.withImports([\"StringTools\"], [\"StringTools\"], () -> 1);",
			"\t\tCompiler.define(\"tools_probe_ok\", \"1\");",
			"\t\treturn made.toString() + mappedExpr.toString() + ct.toString() + Std.string(resolvedCt) + Std.string(mappedType) + Std.string(mappedTyped) + typedText + unTyped.toString() + stored.toString() + storedRaw.toString() + Std.string(withImp);",
			"\t}",
			"}"
		].join("\n"));
		runHaxe([
			"-cp",
			"packages/hxhx-core/src",
			"-cp",
			"packages/hxhx-core/macro_plugin_std",
			"-cp",
			dir,
			"--no-output",
			"ToolsCompileProbe",
			"haxe.macro.Tools",
			"haxe.macro.Context",
			"haxe.macro.Compiler",
			"haxe.macro.PositionTools",
			"haxe.macro.TypedExprTools",
			"haxe.macro.ComplexTypeTools",
			"haxe.macro.TypeTools",
			"haxe.macro.MacroStringTools",
			"haxe.macro.ExprTools",
			"haxe.macro.Printer",
			"hxhxmacrohost.MacroContextMakeExpr",
			"hxhxmacrohost.MacroTypedExprToExpr"
		]);
	}

	/**
		Verify upstream `Tools.hx`, `ExprTools.hx`, `Printer.hx` and all `macro_plugin_std` modules
		preprocess and parse cleanly under hxhx's `MacroCompilationContext` (`macro=1`, `eval=1`).
	**/
	static function checkMacroContextParseSurface():Void {
		final stdRoot = FileSystem.absolutePath(M14Stage0StdPath.locate());
		final pluginStdRoot = FileSystem.absolutePath("packages/hxhx-core/macro_plugin_std");
		final baseDefines = new haxe.ds.StringMap<String>();
		final macroContext = MacroCompilationContext.standardMacroModulesOnly();
		final targets:Array<{modulePath:String, filePath:String}> = [
			{modulePath: "haxe.macro.Tools", filePath: haxe.io.Path.join([stdRoot, "haxe", "macro", "Tools.hx"])},
			{modulePath: "haxe.macro.ExprTools", filePath: haxe.io.Path.join([stdRoot, "haxe", "macro", "ExprTools.hx"])},
			{modulePath: "haxe.macro.Printer", filePath: haxe.io.Path.join([stdRoot, "haxe", "macro", "Printer.hx"])},
			{modulePath: "haxe.macro.PositionTools", filePath: haxe.io.Path.join([pluginStdRoot, "haxe", "macro", "PositionTools.hx"])},
			{modulePath: "haxe.macro.TypedExprTools", filePath: haxe.io.Path.join([pluginStdRoot, "haxe", "macro", "TypedExprTools.hx"])},
			{modulePath: "haxe.macro.ComplexTypeTools", filePath: haxe.io.Path.join([pluginStdRoot, "haxe", "macro", "ComplexTypeTools.hx"])},
			{modulePath: "haxe.macro.TypeTools", filePath: haxe.io.Path.join([pluginStdRoot, "haxe", "macro", "TypeTools.hx"])},
			{modulePath: "haxe.macro.Context", filePath: haxe.io.Path.join([pluginStdRoot, "haxe", "macro", "Context.hx"])},
			{modulePath: "hxhxmacrohost.MacroContextMakeExpr", filePath: haxe.io.Path.join([pluginStdRoot, "hxhxmacrohost", "MacroContextMakeExpr.hx"])},
			{modulePath: "hxhxmacrohost.MacroTypedExprToExpr", filePath: haxe.io.Path.join([pluginStdRoot, "hxhxmacrohost", "MacroTypedExprToExpr.hx"])}
		];
		for (target in targets) {
			require(FileSystem.exists(target.filePath), "missing expected source file: " + target.filePath);
			final activeDefines = macroContext.definesFor(target.modulePath, target.filePath, baseDefines);
			if (StringTools.startsWith(target.modulePath, "haxe.macro."))
				require(activeDefines.exists("macro") && activeDefines.exists("eval"), target.modulePath + " must activate macro/eval defines");
			final original = File.getContent(target.filePath);
			final filtered = HxConditionalCompilation.filterSource(original, activeDefines);
			final parsed = ParserStage.parseFilteredSource({originalSource: original, filteredSource: filtered, filePath: target.filePath});
			require(parsed != null && parsed.getDecl() != null, "ParserStage failed under macro=1/eval=1 for " + target.modulePath);
		}
	}

	/** Verify governance boundaries (`TLazy(ft)` forcing, zero `Context.load`, zero `Context.sExpr`). */
	static function checkGovernanceInvariants():Void {
		final typeToolsCode = stripComments(File.getContent("packages/hxhx-core/macro_plugin_std/haxe/macro/TypeTools.hx"));
		require(typeToolsCode.indexOf("case TLazy(ft):") >= 0, "TypeTools.hx must handle `case TLazy(ft):` forcing");
		require(typeToolsCode.indexOf("TLazy(_)") < 0, "TypeTools.hx must not leave an unforced `TLazy(_)` wildcard");

		for (relPath in [
			"packages/hxhx-core/macro_plugin_std/haxe/macro/PositionTools.hx",
			"packages/hxhx-core/macro_plugin_std/haxe/macro/TypedExprTools.hx",
			"packages/hxhx-core/macro_plugin_std/haxe/macro/ComplexTypeTools.hx",
			"packages/hxhx-core/macro_plugin_std/haxe/macro/TypeTools.hx",
			"packages/hxhx-core/macro_plugin_std/haxe/macro/Context.hx",
			"packages/hxhx-core/macro_plugin_std/hxhxmacrohost/MacroContextMakeExpr.hx",
			"packages/hxhx-core/macro_plugin_std/hxhxmacrohost/MacroTypedExprToExpr.hx"
		]) {
			final code = stripComments(File.getContent(relPath));
			require(code.indexOf("Context.load(") < 0, relPath + " must not call Context.load(...)");
			require(code.indexOf("Context.sExpr(") < 0, relPath + " must not call Context.sExpr(...)");
		}
	}

	static function stripComments(source:String):String {
		final out = new StringBuf();
		var i = 0;
		final len = source.length;
		while (i < len) {
			final c = source.charCodeAt(i);
			final next = i + 1 < len ? source.charCodeAt(i + 1) : -1;
			if (c == "/".code && next == "/".code) {
				i += 2;
				while (i < len && source.charCodeAt(i) != "\n".code)
					i++;
			} else if (c == "/".code && next == "*".code) {
				i += 2;
				while (i + 1 < len && !(source.charCodeAt(i) == "*".code && source.charCodeAt(i + 1) == "/".code))
					i++;
				i = i + 2 <= len ? i + 2 : len;
			} else {
				out.addChar(c);
				i++;
			}
		}
		return out.toString();
	}

	static function probeMainSource():String {
		return [
			"import haxe.macro.ComplexTypeTools;",
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"import haxe.macro.ExprTools;",
			"import haxe.macro.PositionTools;",
			"import haxe.macro.Printer;",
			"import haxe.macro.Type;",
			"import haxe.macro.TypeTools;",
			"import haxe.macro.TypedExprTools;",
			"using haxe.macro.Tools;",
			"class UnsupportedBox {",
			"\tpublic final value:Int;",
			"\tpublic function new(value:Int) this.value = value;",
			"}",
			"class ProbeMain {",
			"\tstatic function main():Void {",
			"\t\tcheckUsingTools();",
			"\t\tcheckPositionTools();",
			"\t\tcheckTypedExprTools();",
			"\t\tcheckComplexTypeTools();",
			"\t\tcheckTypeToolsMap();",
			"\t\tcheckContextMakeExpr();",
			"\t\tSys.println(\"PROBE_SUITE:PASS\");",
			"\t}",
			"\tstatic function checkUsingTools():Void {",
			"\t\tfinal pos = PositionTools.make({min: 3, max: 9, file: \"src/ToolsUse.hx\"});",
			"\t\tfinal infos = pos.getInfos();",
			"\t\trequire(infos.file == \"src/ToolsUse.hx\" && infos.min == 3 && infos.max == 9, \"PositionTools extension getInfos\");",
			"\t\tfinal expr:Expr = {expr: EBinop(OpAdd, {expr: EConst(CInt(\"1\", null)), pos: pos}, {expr: EConst(CInt(\"2\", null)), pos: pos}), pos: pos};",
			"\t\trequire(expr.toString() == \"1 + 2\", \"ExprTools.toString via Tools: \" + expr.toString());",
			"\t\tfinal doubled = expr.map(child -> switch child.expr {",
			"\t\t\tcase EConst(CInt(v, s)): {expr: EConst(CInt(Std.string(Std.parseInt(v) * 10), s)), pos: child.pos};",
			"\t\t\tcase _: child;",
			"\t\t});",
			"\t\trequire(doubled.toString() == \"10 + 20\", \"ExprTools.map via Tools: \" + doubled.toString());",
			"\t\tfinal ct:ComplexType = TPath({pack: [\"haxe\", \"ds\"], name: \"Option\", params: [TPType(TPath({pack: [], name: \"Int\", params: []}))]});",
			"\t\trequire(ct.toString() == \"haxe.ds.Option<Int>\", \"ComplexTypeTools.toString via Tools: \" + ct.toString());",
			"\t\tfinal tInt = fakeAbstract(\"Int\");",
			"\t\tfinal tStr = fakeClass(\"String\");",
			"\t\tfinal tArr = fakeClass(\"Array\", [tInt]);",
			"\t\trequire(renderType(tArr.map(sub -> sub == tInt ? tStr : sub)) == \"TInst(Array,[TInst(String,[])])\", \"TypeTools.map via Tools\");",
			"\t\tfinal te:TypedExpr = {expr: TParenthesis({expr: TConst(TInt(5)), pos: pos, t: tInt}), pos: pos, t: tInt};",
			"\t\tfinal mappedTe = te.map(child -> switch child.expr {",
			"\t\t\tcase TConst(TInt(n)): {expr: TConst(TInt(n + 1)), pos: child.pos, t: child.t};",
			"\t\t\tcase _: child;",
			"\t\t});",
			"\t\tswitch mappedTe.expr {",
			"\t\t\tcase TParenthesis({expr: TConst(TInt(6))}):",
			"\t\t\tcase _: throw \"TypedExprTools.map via Tools failed\";",
			"\t\t}",
			"\t}",
			"\tstatic function checkPositionTools():Void {",
			"\t\tfinal made = PositionTools.make({min: 12, max: 44, file: \"pack/Sample.hx\"});",
			"\t\tfinal read = PositionTools.getInfos(made);",
			"\t\trequire(read.file == \"pack/Sample.hx\" && read.min == 12 && read.max == 44, \"PositionTools make/getInfos\");",
			"\t\tfinal herePos = PositionTools.here();",
			"\t\tfinal hereInfo = PositionTools.getInfos(herePos);",
			"\t\trequire(hereInfo.file.indexOf(\"ProbeMain.hx\") >= 0 && hereInfo.min == 0 && hereInfo.max == 0, \"PositionTools.here: \" + hereInfo.file);",
			"\t\tfinal customHere = PositionTools.here({fileName: \"Custom.hx\", lineNumber: 7, className: \"Custom\", methodName: \"run\"});",
			"\t\trequire(PositionTools.getInfos(customHere).file == \"Custom.hx\", \"PositionTools.here explicit infos\");",
			"\t\tfinal locErr = expectThrown(() -> PositionTools.toLocation(made));",
			"\t\trequire(locErr.indexOf(\"PositionTools.toLocation is not supported\") >= 0, \"PositionTools.toLocation err: \" + locErr);",
			"\t}",
			"\tstatic function checkTypedExprTools():Void {",
			"\t\tfinal pos = PositionTools.make({min: 1, max: 5, file: \"typed.hx\"});",
			"\t\tfinal tInt = fakeAbstract(\"Int\");",
			"\t\tfinal tStr = fakeClass(\"String\");",
			"\t\tfinal tBool = fakeAbstract(\"Bool\");",
			"\t\tfinal c1:TypedExpr = {expr: TConst(TInt(1)), pos: pos, t: tInt};",
			"\t\tfinal c2:TypedExpr = {expr: TConst(TInt(2)), pos: pos, t: tInt};",
			"\t\tfinal c3:TypedExpr = {expr: TConst(TBool(true)), pos: pos, t: tBool};",
			"\t\tfinal onlyExpr = TypedExprTools.with(c1, TConst(TInt(9)));",
			"\t\trequire(onlyExpr.t == tInt && onlyExpr.pos == pos, \"TypedExprTools.with(expr)\");",
			"\t\tswitch onlyExpr.expr { case TConst(TInt(9)): case _: throw \"with(expr) failed\"; }",
			"\t\tfinal onlyType = TypedExprTools.with(c1, null, tStr);",
			"\t\trequire(onlyType.t == tStr && onlyType.pos == pos, \"TypedExprTools.with(t)\");",
			"\t\tswitch onlyType.expr { case TConst(TInt(1)): case _: throw \"with(t) altered expr\"; }",
			"\t\tfinal tvarA = fakeTVar(1, \"a\", tInt);",
			"\t\tfinal tvarCatch = fakeTVar(2, \"err\", tStr);",
			"\t\tfinal tree:TypedExpr = {",
			"\t\t\texpr: TBlock([",
			"\t\t\t\t{expr: TVar(tvarA, c1), pos: pos, t: tInt},",
			"\t\t\t\t{expr: TIf(c3, {expr: TBinop(OpAdd, c1, c2), pos: pos, t: tInt}, c2), pos: pos, t: tInt},",
			"\t\t\t\t{expr: TSwitch(c1, [{values: [c1], expr: c2}], c3), pos: pos, t: tInt},",
			"\t\t\t\t{expr: TTry(c1, [{v: tvarCatch, expr: c2}]), pos: pos, t: tInt},",
			"\t\t\t\t{expr: TObjectDecl([{name: \"k\", expr: c1}]), pos: pos, t: tInt},",
			"\t\t\t\t{expr: TCall(c1, [c2]), pos: pos, t: tInt},",
			"\t\t\t\t{expr: TFunction({args: [{v: tvarA, value: null}], t: tInt, expr: {expr: TReturn(c2), pos: pos, t: tInt}}), pos: pos, t: tInt},",
			"\t\t\t\t{expr: TReturn(null), pos: pos, t: tInt}",
			"\t\t\t]),",
			"\t\t\tpos: pos,",
			"\t\t\tt: tInt",
			"\t\t};",
			"\t\tfinal visited = new Array<String>();",
			"\t\tfunction walk(e:TypedExpr):Void {",
			"\t\t\tswitch e.expr {",
			"\t\t\t\tcase TConst(TInt(n)): visited.push(\"int:\" + n);",
			"\t\t\t\tcase TConst(TBool(b)): visited.push(\"bool:\" + b);",
			"\t\t\t\tcase _: TypedExprTools.iter(e, walk);",
			"\t\t\t}",
			"\t\t}",
			"\t\twalk(tree);",
			"\t\trequire(visited.join(\",\") == \"int:1,bool:true,int:1,int:2,int:2,int:1,int:1,int:2,bool:true,int:1,int:2,int:1,int:1,int:2,int:2\", \"iter order: \" + visited.join(\",\"));",
			"\t\trequire(TypedExprTools.map(c1, _ -> throw \"leaf\") == c1, \"map leaf identity\");",
			"\t\tfinal mappedAdd = TypedExprTools.map({expr: TBinop(OpAdd, c1, c2), pos: pos, t: tInt}, child -> switch child.expr {",
			"\t\t\tcase TConst(TInt(n)): {expr: TConst(TInt(n + 10)), pos: child.pos, t: child.t};",
			"\t\t\tcase _: child;",
			"\t\t});",
			"\t\tswitch mappedAdd.expr { case TBinop(OpAdd, {expr: TConst(TInt(11))}, {expr: TConst(TInt(12))}): case _: throw \"map TBinop\"; }",
			"\t\tfinal renamedVar = fakeTVar(99, \"a_renamed\", tStr);",
			"\t\tfinal fnExpr:TypedExpr = {expr: TFunction({args: [{v: tvarA, value: null}], t: tInt, expr: {expr: TLocal(tvarA), pos: pos, t: tInt}}), pos: pos, t: tInt};",
			"\t\tfinal mappedFn = TypedExprTools.mapWithType(fnExpr, child -> TypedExprTools.mapWithType(child, inner -> inner, _ -> tStr, _ -> renamedVar), _ -> tStr, _ -> renamedVar);",
			"\t\trequire(mappedFn.t == tStr, \"mapWithType outer t\");",
			"\t\tswitch mappedFn.expr {",
			"\t\t\tcase TFunction(fu):",
			"\t\t\t\trequire(fu.t == tStr && fu.args.length == 1 && fu.args[0].v == renamedVar, \"mapWithType TFunction\");",
			"\t\t\t\tswitch fu.expr.expr { case TLocal(v): require(v == renamedVar && fu.expr.t == tStr, \"mapWithType TLocal\"); case _: throw \"TLocal\"; }",
			"\t\t\tcase _: throw \"mapWithType TFunction\";",
			"\t\t}",
			"\t\tfinal rawC1 = TypedExprTools.toString(c1);",
			"\t\trequire(rawC1 == \"[Const:Int] 1\", \"TypedExprTools.toString(c1): \" + rawC1);",
			"\t\tfinal prettyC1 = TypedExprTools.toString(c1, true);",
			"\t\trequire(prettyC1 == \"1\", \"TypedExprTools.toString(c1, true): \" + prettyC1);",
			"\t\tfinal prettyAdd = TypedExprTools.toString({expr: TBinop(OpAdd, c1, c2), pos: pos, t: tInt}, true);",
			"\t\trequire(prettyAdd == \"1 + 2\", \"TypedExprTools.toString(add, true): \" + prettyAdd);",
			"\t\tfinal rawTree = TypedExprTools.toString(tree);",
			"\t\trequire(rawTree.indexOf(\"[Block:\") >= 0 && rawTree.indexOf(\"[Function:\") >= 0 && rawTree.indexOf(\"[Try:\") >= 0, \"TypedExprTools.toString(tree): \" + rawTree);",
			"\t\tfinal prettyTree = TypedExprTools.toString(tree, true);",
			"\t\trequire(prettyTree.indexOf(\"var a = 1\") >= 0 && prettyTree.indexOf(\"switch (1)\") >= 0 && prettyTree.indexOf(\"catch (err\") >= 0, \"TypedExprTools.toString(tree, true): \" + prettyTree);",
			"\t\tfinal storedConst = hxhxmacrohost.MacroTypedExprToExpr.storeTypedExpr(c1, TypeTools.toComplexType);",
			"\t\tswitch storedConst.expr { case EConst(CInt(\"1\", null)): case other: throw \"storeTypedExpr TConst: \" + other; }",
			"\t\tfinal convertedFn = hxhxmacrohost.MacroTypedExprToExpr.toExpr(fnExpr, TypeTools.toComplexType);",
			"\t\trequire(new Printer().printExpr(convertedFn).indexOf(\"function(a\") >= 0, \"MacroTypedExprToExpr.toExpr(fnExpr): \" + new Printer().printExpr(convertedFn));",
			"\t}",
			"\tstatic function checkComplexTypeTools():Void {",
			"\t\tfinal intCt:ComplexType = TPath({pack: [], name: \"Int\", params: []});",
			"\t\tfinal strCt:ComplexType = TPath({pack: [], name: \"String\", params: []});",
			"\t\tfinal fnCt:ComplexType = TFunction([intCt, TOptional(strCt)], intCt);",
			"\t\trequire(ComplexTypeTools.toString(intCt) == \"Int\", \"ComplexTypeTools.toString(Int)\");",
			"\t\trequire(ComplexTypeTools.toString(fnCt) == \"(Int, ?String) -> Int\", \"ComplexTypeTools.toString(TFun): \" + ComplexTypeTools.toString(fnCt));",
			"\t\tContext.resolveTypeCalls = 0;",
			"\t\tContext.lastResolvedComplexType = null;",
			"\t\tContext.lastResolvedPos = null;",
			"\t\trequire(ComplexTypeTools.toType(null) == null, \"ComplexTypeTools.toType(null)\");",
			"\t\trequire(Context.resolveTypeCalls == 0, \"ComplexTypeTools.toType(null) must not invoke Context.resolveType\");",
			"\t\tfinal expectedType = fakeAbstract(\"Int\");",
			"\t\tContext.nextResolvedType = expectedType;",
			"\t\tfinal resolved = ComplexTypeTools.toType(intCt);",
			"\t\trequire(resolved == expectedType, \"ComplexTypeTools.toType returns Context.resolveType result\");",
			"\t\trequire(Context.resolveTypeCalls == 1, \"ComplexTypeTools.toType invokes Context.resolveType once\");",
			"\t\trequire(Context.lastResolvedComplexType == intCt, \"ComplexTypeTools.toType passes ComplexType\");",
			"\t\trequire(Context.lastResolvedPos == Context.stubCurrentPos, \"ComplexTypeTools.toType passes Context.currentPos()\");",
			"\t\tfinal viaUsing = strCt.toType();",
			"\t\trequire(viaUsing == expectedType && Context.resolveTypeCalls == 2 && Context.lastResolvedComplexType == strCt && Context.lastResolvedPos == Context.stubCurrentPos, \"ComplexTypeTools.toType via using haxe.macro.Tools\");",
			"\t}",
			"\tstatic function checkTypeToolsMap():Void {",
			"\t\tfinal tInt = fakeAbstract(\"Int\");",
			"\t\tfinal tFloat = fakeAbstract(\"Float\");",
			"\t\tfinal tStr = fakeClass(\"String\");",
			"\t\tfinal tBool = fakeAbstract(\"Bool\");",
			"\t\trequire(expectThrown(() -> TypeTools.map(null, _ -> throw \"callback\")).indexOf(\"Null Access\") >= 0, \"map(null)\");",
			"\t\tfinal unboundMono:Type = TMono({get: () -> null, toString: () -> \"Unknown<0>\"});",
			"\t\trequire(TypeTools.map(unboundMono, _ -> throw \"unbound\") == unboundMono, \"map(unbound TMono)\");",
			"\t\tfinal boundMono:Type = TMono({get: () -> tInt, toString: () -> \"Mono(Int)\"});",
			"\t\trequire(TypeTools.map(boundMono, t -> t == tInt ? tFloat : t) == tFloat, \"map(bound TMono)\");",
			"\t\tfor (empty in [fakeClass(\"EmptyC\"), fakeEnum(\"EmptyE\"), fakeDef(\"EmptyD\", tInt)])",
			"\t\t\trequire(TypeTools.map(empty, _ -> throw \"0-param\") == empty, \"map(0-param)\");",
			"\t\tfinal emptyAbstract = fakeAbstract(\"EmptyA\");",
			"\t\trequire(TypeTools.map(emptyAbstract, _ -> throw \"0-param\") != emptyAbstract, \"fresh empty abstract\");",
			"\t\tfor (compound in [fakeClass(\"Box\", [tInt, tStr]), fakeEnum(\"Either\", [tInt, tStr]), fakeDef(\"Pair\", tInt, [tInt, tStr]), fakeAbstract(\"Wrap\", [tInt, tStr])]) {",
			"\t\t\tfinal seen = new Array<String>();",
			"\t\t\tfinal same = TypeTools.map(compound, item -> { seen.push(renderType(item)); return item; });",
			"\t\t\trequire(seen.join(\",\") == \"TAbstract(Int,[]),TInst(String,[])\", \"compound order\");",
			"\t\t\trequire(same != compound && renderType(same) == renderType(compound), \"fresh compound with unchanged children\");",
			"\t\t\tfinal changed = TypeTools.map(compound, item -> item == tInt ? tFloat : item);",
			"\t\t\trequire(changed != compound && renderType(changed).indexOf(\"TAbstract(Float,[]),TInst(String,[])\") >= 0, \"changed compound\");",
			"\t\t}",
			"\t\tfinal tFun:Type = TFun([{name: \"a\", opt: false, t: tInt}, {name: \"b\", opt: true, t: tBool}], tStr);",
			"\t\tfinal funCalls = new Array<String>();",
			"\t\tfinal sameFun = TypeTools.map(tFun, item -> { funCalls.push(renderType(item)); return item; });",
			"\t\trequire(sameFun != tFun && renderType(sameFun) == renderType(tFun), \"fresh function with unchanged children\");",
			"\t\trequire(funCalls.join(\",\") == \"TAbstract(Int,[]),TAbstract(Bool,[]),TInst(String,[])\", \"TFun order\");",
			"\t\tswitch TypeTools.map(tFun, item -> item == tBool ? tFloat : item) {",
			"\t\t\tcase TFun(args, ret):",
			"\t\t\t\trequire(args.length == 2 && args[0].name == \"a\" && !args[0].opt && args[0].t == tInt, \"TFun arg0\");",
			"\t\t\t\trequire(args[1].name == \"b\" && args[1].opt && args[1].t == tFloat && ret == tStr, \"TFun arg1/ret\");",
			"\t\t\tcase _: throw \"TFun\";",
			"\t\t}",
			"\t\tfinal tDynNull:Type = TDynamic(null);",
			"\t\tfinal filled = TypeTools.map(tDynNull, item -> item == null ? tInt : throw \"expected null payload\");",
			"\t\trequire(renderType(filled) == \"TDynamic(TAbstract(Int,[]))\", \"TDynamic(null)\");",
			"\t\tfinal tDynInt:Type = TDynamic(tInt);",
			"\t\tfinal sameDyn = TypeTools.map(tDynInt, item -> item);",
			"\t\trequire(sameDyn != tDynInt && renderType(sameDyn) == renderType(tDynInt), \"fresh TDynamic with unchanged child\");",
			"\t\tswitch TypeTools.map(tDynInt, item -> item == tInt ? tStr : item) {",
			"\t\t\tcase TDynamic(inner): require(inner == tStr, \"changed TDynamic\");",
			"\t\t\tcase _: throw \"TDynamic\";",
			"\t\t}",
			"\t\tfinal origFields:Array<ClassField> = [fakeClassField(\"x\", tInt, true, false), fakeClassField(\"y\", tStr, false, true)];",
			"\t\tfinal origAnon:AnonType = {fields: origFields, status: AConst};",
			"\t\tfinal origAnonRef:Ref<AnonType> = {get: () -> origAnon, toString: () -> \"<anon:orig>\"};",
			"\t\tswitch TypeTools.map(TAnonymous(origAnonRef), item -> item == tInt ? tFloat : item) {",
			"\t\t\tcase TAnonymous(mappedRef):",
			"\t\t\t\trequire(mappedRef != origAnonRef && mappedRef.toString() == \"<anon:orig>\", \"TAnonymous fresh ref\");",
			"\t\t\t\tfinal mappedAnon = mappedRef.get();",
			"\t\t\t\trequire(mappedAnon.status == AConst && mappedAnon.fields.length == 2, \"TAnonymous status/count\");",
			"\t\t\t\trequire(mappedAnon.fields[0].name == \"x\" && mappedAnon.fields[0].type == tFloat && mappedAnon.fields[0].isPublic && !mappedAnon.fields[0].isFinal, \"anon field0\");",
			"\t\t\t\trequire(mappedAnon.fields[1].name == \"y\" && mappedAnon.fields[1].type == tStr && !mappedAnon.fields[1].isPublic && mappedAnon.fields[1].isFinal, \"anon field1\");",
			"\t\t\t\trequire(origAnonRef.get().fields[0].type == tInt, \"TAnonymous non-mutation\");",
			"\t\t\tcase _: throw \"TAnonymous\";",
			"\t\t}",
			"\t\tvar lazyCalls = 0;",
			"\t\tfinal lazyType:Type = TLazy(() -> { lazyCalls++; return tInt; });",
			"\t\trequire(TypeTools.map(lazyType, item -> item == tInt ? tFloat : item) == tFloat && lazyCalls == 1, \"TypeTools.map forces TLazy once\");",
			"\t\tfinal shallowNestedLazy:Type = TLazy(() -> lazyType);",
			"\t\tvar visitedLazyTag = false;",
			"\t\tfinal mappedShallow = TypeTools.map(shallowNestedLazy, inner -> { visitedLazyTag = switch inner { case TLazy(_): true; case _: false; }; return tStr; });",
			"\t\trequire(mappedShallow == tStr && visitedLazyTag && lazyCalls == 1, \"TypeTools.map passes resolved inner TLazy shallowly\");",
			"\t\trequire(TypeTools.map(TLazy(() -> null), item -> item == null ? tInt : throw \"expected null\") == tInt, \"map lazy null payload\");",
			"\t\trequire(TypeTools.map(lazyType, item -> item) == lazyType && lazyCalls == 2, \"preserve lazy wrapper\");",
			"\t\trequire(expectThrown(() -> TypeTools.map(TLazy(null), item -> item)).indexOf(\"Invalid null TLazy\") >= 0, \"TypeTools.map TLazy(null)\");",
			"\t\tfinal tp:TypeParameter = {name: \"T\", t: fakeClass(\"T\"), defaultType: null};",
			"\t\tfinal substitutedLazy = TypeTools.applyTypeParameters(TLazy(() -> tp.t), [tp], [tStr]);",
			"\t\trequire(substitutedLazy == tStr, \"TypeTools.applyTypeParameters unwraps TLazy\");",
			"\t\tvar cyclicLazy:Type = null;",
			"\t\tcyclicLazy = TLazy(() -> cyclicLazy);",
			"\t\trequire(TypeTools.applyTypeParameters(cyclicLazy, [tp], [tStr]) == cyclicLazy, \"TypeTools.applyTypeParameters guards cyclic TLazy\");",
			"\t}",
			"\tstatic function checkContextMakeExpr():Void {",
			"\t\tfinal pos = PositionTools.make({min: 7, max: 19, file: \"make_expr.hx\"});",
			"\t\tfinal printer = new Printer();",
			"\t\tfunction record(label:String, value:Dynamic):Expr {",
			"\t\t\tfinal expr = Context.makeExpr(value, pos);",
			"\t\t\tassertEveryPos(expr, pos, label);",
			"\t\t\tSys.println(\"ORACLE:\" + label + \"=\" + printer.printExpr(expr));",
			"\t\t\treturn expr;",
			"\t\t}",
			"\t\trecord(\"null\", null);",
			"\t\trecord(\"true\", true);",
			"\t\trecord(\"false\", false);",
			"\t\trecord(\"0\", 0);",
			"\t\trecord(\"42\", 42);",
			"\t\trecord(\"-1\", -1);",
			"\t\tfinal negInt = record(\"-42\", -42);",
			"\t\tswitch negInt.expr { case EConst(CInt(\"-42\", null)): case _: throw \"neg Int AST\"; }",
			"\t\trecord(\"int32min\", -2147483647 - 1);",
			"\t\tfinal zeroFloat = record(\"0.0\", 0.0);",
			"\t\tswitch zeroFloat.expr { case EConst(CFloat(\"0.\", null)): case _: throw \"0.0 AST\"; }",
			"\t\trecord(\"1.0\", 1.0);",
			"\t\trecord(\"3.14\", 3.14);",
			"\t\tfinal negFloat = record(\"-3.14\", -3.14);",
			"\t\tswitch negFloat.expr { case EConst(CFloat(\"-3.14\", null)): case _: throw \"neg Float AST\"; }",
			"\t\trecord(\"nan\", Math.NaN);",
			"\t\trecord(\"posinf\", Math.POSITIVE_INFINITY);",
			"\t\trecord(\"neginf\", Math.NEGATIVE_INFINITY);",
			"\t\trecord(\"str_empty\", \"\");",
			"\t\tfinal strExpr = record(\"str_escaped\", \"hi\\n\\\"x\\\"\");",
			"\t\tswitch strExpr.expr { case EConst(CString(\"hi\\n\\\"x\\\"\", DoubleQuotes)): case _: throw \"String AST\"; }",
			"\t\trecord(\"arr_empty\", []);",
			"\t\trecord(\"arr_nested\", [1, \"two\", true, null, [-3, 2.5]]);",
			"\t\trecord(\"anon_empty\", {});",
			"\t\trecord(\"anon_single\", {only: 1});",
			"\t\tfinal oddKey:Dynamic = {};",
			"\t\tReflect.setField(oddKey, \"a-b\", 1);",
			"\t\trecord(\"anon_quoted_dash\", oddKey);",
			"\t\tfinal kwKey:Dynamic = {};",
			"\t\tReflect.setField(kwKey, \"class\", 2);",
			"\t\trecord(\"anon_quoted_kw\", kwKey);",
			"\t\trecord(\"enum_0\", SampleTopEnum.Empty);",
			"\t\trecord(\"enum_n\", SampleTopEnum.Pair(\"k\", 7));",
			"\t\trecord(\"enum_nested\", SampleTopEnum.Wrap(SampleTopEnum.Empty));",
			"\t\trecord(\"pkg_enum_0\", pkg.PkgSampleEnum.Alpha);",
			"\t\trecord(\"pkg_enum_n\", pkg.PkgSampleEnum.Beta(9, \"ok\"));",
			"\t\tfinal sortedAnon = Context.makeExpr({z: 1, a: \"x\", m: false}, pos);",
			"\t\tassertEveryPos(sortedAnon, pos, \"sortedAnon\");",
			"\t\trequire(printer.printExpr(sortedAnon) == \"{ a : \\\"x\\\", m : false, z : 1 }\", \"sorted anon: \" + printer.printExpr(sortedAnon));",
			"\t\tfinal oddMulti:Dynamic = {};",
			"\t\tReflect.setField(oddMulti, \"a-b\", 1);",
			"\t\tReflect.setField(oddMulti, \"class\", 2);",
			"\t\tReflect.setField(oddMulti, \"ok_1\", 3);",
			"\t\tswitch Context.makeExpr(oddMulti, pos).expr {",
			"\t\t\tcase EObjectDecl(fields):",
			"\t\t\t\trequire(fields.length == 3 && fields[0].quotes == Quoted && fields[1].quotes == Quoted && fields[2].quotes == Unquoted, \"QuoteStatus\");",
			"\t\t\tcase _: throw \"EObjectDecl\";",
			"\t\t}",
			"\t\tfinal classErr = expectThrown(() -> Context.makeExpr(new UnsupportedBox(9), pos));",
			"\t\trequire(classErr.indexOf(\"Context.makeExpr: unsupported\") >= 0 && classErr.indexOf(\"UnsupportedBox\") >= 0, \"class err: \" + classErr);",
			"\t\tfinal intMap = new haxe.ds.IntMap<Int>();",
			"\t\tintMap.set(2, 20);",
			"\t\tintMap.set(1, 10);",
			"\t\tfinal intMapExpr = Context.makeExpr(intMap, pos);",
			"\t\tassertEveryPos(intMapExpr, pos, \"intMap\");",
			"\t\trequire(printer.printExpr(intMapExpr) == \"[1 => 10, 2 => 20]\", \"IntMap makeExpr: \" + printer.printExpr(intMapExpr));",
			"\t\tfinal strMap = new haxe.ds.StringMap<Int>();",
			"\t\tstrMap.set(\"b\", 2);",
			"\t\tstrMap.set(\"a\", 1);",
			"\t\tfinal strMapExpr = Context.makeExpr(strMap, pos);",
			"\t\tassertEveryPos(strMapExpr, pos, \"strMap\");",
			"\t\trequire(printer.printExpr(strMapExpr) == \"[\\\"a\\\" => 1, \\\"b\\\" => 2]\", \"StringMap makeExpr: \" + printer.printExpr(strMapExpr));",
			"\t\tfinal objMap = new haxe.ds.ObjectMap<Dynamic, Int>();",
			"\t\tobjMap.set({x: 1}, 2);",
			"\t\tfinal objMapExpr = Context.makeExpr(objMap, pos);",
			"\t\tassertEveryPos(objMapExpr, pos, \"objMap\");",
			"\t\trequire(printer.printExpr(objMapExpr) == \"[{ x : 1 } => 2]\", \"ObjectMap makeExpr: \" + printer.printExpr(objMapExpr));",
			"\t\tfinal emptyStrMapExpr = Context.makeExpr(new haxe.ds.StringMap<Int>(), pos);",
			"\t\tassertEveryPos(emptyStrMapExpr, pos, \"emptyStrMap\");",
			"\t\trequire(printer.printExpr(emptyStrMapExpr) == \"new haxe.ds.StringMap()\", \"empty StringMap: \" + printer.printExpr(emptyStrMapExpr));",
			"\t\tfinal emptyIntMapExpr = Context.makeExpr(new haxe.ds.IntMap<Int>(), pos);",
			"\t\tassertEveryPos(emptyIntMapExpr, pos, \"emptyIntMap\");",
			"\t\trequire(printer.printExpr(emptyIntMapExpr) == \"new haxe.ds.IntMap()\", \"empty IntMap: \" + printer.printExpr(emptyIntMapExpr));",
			"\t\tfinal emptyObjMapExpr = Context.makeExpr(new haxe.ds.ObjectMap<Dynamic, Int>(), pos);",
			"\t\tassertEveryPos(emptyObjMapExpr, pos, \"emptyObjMap\");",
			"\t\trequire(printer.printExpr(emptyObjMapExpr) == \"new haxe.ds.ObjectMap()\", \"empty ObjectMap: \" + printer.printExpr(emptyObjMapExpr));",
			"\t\trequire(expectThrown(() -> Context.makeExpr(() -> 1, pos)).indexOf(\"Context.makeExpr: unsupported function\") >= 0, \"fn err\");",
			"\t\trequire(expectThrown(() -> Context.makeExpr(UnsupportedBox, pos)).indexOf(\"Class<UnsupportedBox>\") >= 0, \"Class<T> err\");",
			"\t\trequire(expectThrown(() -> Context.makeExpr(SampleTopEnum, pos)).indexOf(\"Enum<SampleTopEnum>\") >= 0, \"Enum<T> err\");",
			"\t}",
			"\tstatic function assertEveryPos(e:Expr, expected:Position, label:String):Void {",
			"\t\trequire(e.pos == expected, \"pos lost in \" + label);",
			"\t\tExprTools.iter(e, child -> assertEveryPos(child, expected, label));",
			"\t}",
			"\tstatic function renderType(t:Type):String {",
			"\t\treturn switch t {",
			"\t\t\tcase TMono(monoRef): final inner = monoRef.get(); inner == null ? \"TMono(null)\" : \"TMono(\" + renderType(inner) + \")\";",
			"\t\t\tcase TInst(classRef, params): \"TInst(\" + classRef.toString() + \",[\" + [for (p in params) renderType(p)].join(\",\") + \"])\";",
			"\t\t\tcase TEnum(enumRef, params): \"TEnum(\" + enumRef.toString() + \",[\" + [for (p in params) renderType(p)].join(\",\") + \"])\";",
			"\t\t\tcase TType(defRef, params): \"TType(\" + defRef.toString() + \",[\" + [for (p in params) renderType(p)].join(\",\") + \"])\";",
			"\t\t\tcase TAbstract(absRef, params): \"TAbstract(\" + absRef.toString() + \",[\" + [for (p in params) renderType(p)].join(\",\") + \"])\";",
			"\t\t\tcase TFun(args, ret): \"TFun([\" + [for (a in args) a.name + \":\" + renderType(a.t)].join(\",\") + \"],\" + renderType(ret) + \")\";",
			"\t\t\tcase TAnonymous(anonRef): \"TAnonymous(\" + anonRef.toString() + \")\";",
			"\t\t\tcase TDynamic(inner): inner == null ? \"TDynamic(null)\" : \"TDynamic(\" + renderType(inner) + \")\";",
			"\t\t\tcase TLazy(_): \"TLazy\";",
			"\t\t};",
			"\t}",
			"\tstatic function fakePos():Position return PositionTools.make({min: 0, max: 0, file: \"fake.hx\"});",
			"\tstatic function fakeMeta():MetaAccess return {get: () -> [], extract: _ -> [], add: (_, _, _) -> {}, remove: _ -> {}, has: _ -> false};",
			"\tstatic function fakeTVar(id:Int, name:String, t:Type):TVar return {id: id, name: name, t: t, capture: false, extra: null, meta: null, isStatic: false};",
			"\tstatic function fakeClassField(name:String, fieldType:Type, isPublic:Bool, isFinal:Bool):ClassField return {name: name, type: fieldType, isPublic: isPublic, isExtern: false, isFinal: isFinal, isAbstract: false, params: [], meta: fakeMeta(), kind: FVar(AccNormal, AccNormal), expr: () -> null, pos: fakePos(), doc: null, overloads: {get: () -> [], toString: () -> \"[]\"}};",
			"\tstatic function fakeClass(name:String, ?params:Array<Type>):Type {",
			"\t\tfinal cls:ClassType = {pack: [], name: name, module: name, pos: fakePos(), isPrivate: false, isExtern: false, params: [], meta: fakeMeta(), doc: null, exclude: () -> {}, kind: KNormal, isInterface: false, isFinal: false, isAbstract: false, superClass: null, interfaces: [], fields: {get: () -> [], toString: () -> \"[]\"}, statics: {get: () -> [], toString: () -> \"[]\"}, constructor: null, init: null, overrides: []};",
			"\t\treturn TInst({get: () -> cls, toString: () -> name}, params == null ? [] : params);",
			"\t}",
			"\tstatic function fakeEnum(name:String, ?params:Array<Type>):Type {",
			"\t\tfinal en:EnumType = {pack: [], name: name, module: name, pos: fakePos(), isPrivate: false, isExtern: false, params: [], meta: fakeMeta(), doc: null, exclude: () -> {}, constructs: new Map<String, EnumField>(), names: []};",
			"\t\treturn TEnum({get: () -> en, toString: () -> name}, params == null ? [] : params);",
			"\t}",
			"\tstatic function fakeDef(name:String, target:Type, ?params:Array<Type>):Type {",
			"\t\tfinal def:DefType = {pack: [], name: name, module: name, pos: fakePos(), isPrivate: false, isExtern: false, params: [], meta: fakeMeta(), doc: null, exclude: () -> {}, type: target};",
			"\t\treturn TType({get: () -> def, toString: () -> name}, params == null ? [] : params);",
			"\t}",
			"\tstatic function fakeAbstract(name:String, ?params:Array<Type>):Type {",
			"\t\tfinal abs:AbstractType = {pack: [], name: name, module: name, pos: fakePos(), isPrivate: false, isExtern: false, params: [], meta: fakeMeta(), doc: null, exclude: () -> {}, type: TDynamic(null), impl: null, binops: [], unops: [], from: [], to: [], array: [], resolve: null, resolveWrite: null};",
			"\t\treturn TAbstract({get: () -> abs, toString: () -> name}, params == null ? [] : params);",
			"\t}",
			"\tstatic function expectThrown(run:() -> Dynamic):String {",
			"\t\ttry { run(); } catch (error:Dynamic) { return Std.string(error); }",
			"\t\tthrow \"expected exception\";",
			"\t}",
			"\tstatic function require(condition:Bool, message:String):Void { if (!condition) throw message; }",
			"}"
		].join("\n");
	}

	static function compareLines(label:String, actual:Array<String>, expected:Array<String>):Void {
		require(actual.length == expected.length, label + ": line count mismatch (" + actual.length + " vs " + expected.length + ")");
		for (index in 0...actual.length)
			require(actual[index] == expected[index],
				label
				+ " line "
				+ (index + 1)
				+ " differs:\n  actual:   "
				+ actual[index]
				+ "\n  expected: "
				+ expected[index]);
	}

	static function splitNonEmptyLines(text:String):Array<String> {
		final normalized = StringTools.replace(text, "\r\n", "\n");
		return [for (line in normalized.split("\n")) if (StringTools.trim(line).length > 0) line];
	}

	static function runHaxe(args:Array<String>):String {
		final proc = new Process("haxe", args);
		final stdout = proc.stdout.readAll().toString();
		final stderr = proc.stderr.readAll().toString();
		final code = proc.exitCode();
		proc.close();
		require(code == 0, "haxe " + args.join(" ") + " failed (exit " + code + "):\n" + stdout + stderr);
		return stdout;
	}

	static function deleteTree(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (!FileSystem.isDirectory(path)) {
			FileSystem.deleteFile(path);
			return;
		}
		for (entry in FileSystem.readDirectory(path))
			deleteTree(haxe.io.Path.join([path, entry]));
		FileSystem.deleteDirectory(path);
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
