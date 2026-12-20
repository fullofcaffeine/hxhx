import backend.ocaml.Stage3OcamlMacroPluginEntry;
import backend.ocaml.Stage3OcamlMacroPluginEntry.MacroPluginParameter;
import haxe.io.Path;
import haxe.macro.Expr;
import haxe.macro.Printer;
import hxhx.CompilationRequestContext;
import hxhx.ExprMacroDeclarationSelector;
import hxhx.ExprMacroExpander;
import hxhx.Stage3Compiler;
import hxhx.Stage3ExprMacroPass;
import hxhx.macro.ExprMacroDispatch.ExprMacroDispatchRequest;
import hxhx.macro.ExprMacroDispatch.ExprMacroDispatchResult;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhx.macro.ProjectMacroArguments;
import hxhx.macro.ProjectMacroPluginProcess;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;
import hxhxmacrohost.MacroTypeWire;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

/**
	Focused verification for Gate 1 Lite Runtime Batch 2 (Blockers #8, #9, #7 + Risk #1).

	Covers all four surfaces:
	1. Blocker #8 — Secondary-class macro lookup (`unit.MyMacro.MyMacroHelper`, `unit.MyMacro.MyRestMacro`)
	   in `Stage3OcamlMacroPluginEntry.ownerTypePathsFor` and `lookupFunction` (both with and without
	   `TypedClass.getSemanticInfo()`).
	2. Blocker #9 — Expression-macro parameter shapes (`Array<Expr>`, `...e:Expr`, `ExprOf<T>`,
	   optional/default syntax & constants, `Array<String|Int|Float|Bool>`, `{}`, `Any`, `Dynamic`),
	   wire binding/decoders, macro-context compilation, and instance/`@:resolve`/`@:op(a.b)` selection.
	3. Blocker #7 — Call-site lexical scope for `Context.typeof` / `Context.typeExpr` /
	   `Context.resolveType` (shadowed locals, self-initializer exclusion, inferred closures &
	   abstract operators, nested local functions, `this` & instance fields, class/method type params,
	   `for`/`catch`/`switch` bindings, monomorph refinements, prior macro expansions, and `typeError`
	   isolation).
	4. Risk #1 — Native OCaml runtime `HxDynamic.toStdString` on anonymous objects (`{toString: () -> "ok"}`,
	   `{toString: 42}`, `{toString: null}`, and `Std.string(TInst(ref, []))` parity) plus real
	   Stage3 native OCaml compilation & execution of secondary-class, variadic, optional/default,
	   and instance macro bodies through `MacroDeclarationPlugin` decoders.
**/
class M14ExprMacroBatch2ShapeAndScopeTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function requireEqual(actual:String, expected:String, label:String):Void {
		if (actual != expected)
			throw label + ": expected <" + expected + ">, got <" + actual + ">";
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

	static function runCommand(cmd:String, args:Array<String>):{code:Int, stdout:String, stderr:String} {
		final proc = new Process(cmd, args);
		final stdout = proc.stdout.readAll().toString();
		final stderr = proc.stderr.readAll().toString();
		final code = proc.exitCode();
		proc.close();
		return {code: code, stdout: stdout, stderr: stderr};
	}

	static function compileDirect(args:Array<String>):{code:Int, stdout:String, stderr:String} {
		final ctx = new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest(args, ctx);
		final stdout = new StringBuf();
		final stderr = new StringBuf();
		for (event in ctx.output.events())
			(event.isErrorStream ? stderr : stdout).add(event.text);
		ctx.close(code == 0);
		return {code: code, stdout: stdout.toString(), stderr: stderr.toString()};
	}

	static function standardLibraryRoot():String {
		final resolved = hxhx.Stage1Compiler.Stage1Args.inferStdRootForCwd(Sys.getCwd());
		require(resolved != null && resolved.length > 0, "failed to locate Haxe standard library root");
		return Path.normalize(resolved);
	}

	static function haxeBin():String {
		final env = Sys.getEnv("HAXE_BIN");
		if (env != null && StringTools.trim(env).length > 0)
			return StringTools.trim(env);
		return FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function checkSecondaryClassLookup():Void {
		final moduleOwners = Stage3OcamlMacroPluginEntry.ownerTypePathsFor("unit.MyMacro.MyMacroHelper.followWithAbstracts,unit.MyMacro.MyRestMacro.testRest1",
			null, false, null);
		requireEqual(moduleOwners.join(","), "unit.MyMacro", "secondary macro owners deduplicate to module path");

		final mixedOwners = Stage3OcamlMacroPluginEntry.ownerTypePathsFor("ExprM.run,pkg.Mod.SubA.f,pkg.Mod.SubB.g", "InitM.init", false, "pkg.BuildM.build");
		requireEqual(mixedOwners.join(","), "ExprM,pkg.Mod,InitM,pkg.BuildM", "ownerTypePathsFor preserves top-level and module paths");
		requireEqual(Stage3OcamlMacroPluginEntry.modulePathForOwner("pkg._MyMod.Helper"), "pkg._MyMod",
			"modulePathForOwner handles underscore-prefixed module names");
		requireEqual(Stage3OcamlMacroPluginEntry.modulePathForOwner("pkg._sub.MyMod.Helper"), "pkg._sub.MyMod",
			"modulePathForOwner keeps underscore-prefixed lowercase package segments");

		// Module `unit/MyMacro.hx` with NO primary `class MyMacro` — only secondary helper classes.
		final source = [
			"package unit;",
			"import haxe.macro.Expr;",
			"class MyMacroHelper {",
			"\tpublic static macro function followWithAbstracts(e:Expr):Expr return e;",
			"}",
			"class MyRestMacro {",
			"\tpublic static macro function testRest1(a:Expr, rest:Array<Expr>):Expr return a;",
			"}"
		].join("\n");
		final parsed = ParserStage.parse(source, "unit/MyMacro.hx");

		// 1. Without semantic info (filename fallback path in lookupFunction).
		final classes = HxModuleDecl.getClasses(parsed.getDecl());
		final unindexedTypedClasses = [
			for (cls in classes)
				new TypedClass(cls, null, [])
		];
		final fallbackTyped = new TypedModule(parsed, new TyModuleEnv("unit", [], new TyClassEnv("MyMacroHelper", [])), unindexedTypedClasses);
		final renderedFallback = Stage3OcamlMacroPluginEntry.render("test.secondary.fallback", [
			"unit.MyMacro.MyMacroHelper.followWithAbstracts",
			"unit.MyMacro.MyRestMacro.testRest1"
		], [fallbackTyped],
			typePath -> StringTools.replace(typePath, ".", "_"), name -> name, s -> s).join("\n");
		require(renderedFallback.indexOf("\"unit.MyMacro.MyMacroHelper.followWithAbstracts\"") >= 0,
			"fallback render keeps full secondary key for MyMacroHelper");
		require(renderedFallback.indexOf("unit_MyMacro_MyMacroHelper.followWithAbstracts") >= 0
			|| renderedFallback.indexOf("Unit_MyMacro_MyMacroHelper.followWithAbstracts") >= 0,
			"fallback render invokes secondary module MyMacroHelper: "
			+ renderedFallback);
		require(renderedFallback.indexOf("\"unit.MyMacro.MyRestMacro.testRest1\"") >= 0, "fallback render keeps full secondary key for MyRestMacro");
		require(renderedFallback.indexOf("exprArrayArgument") >= 0, "fallback render wraps trailing Array<Expr> with exprArrayArgument");

		// 2. With real semantic info populated by TyperIndex + TyperStage.
		final resolved = new ResolvedModule("unit.MyMacro", "unit/MyMacro.hx", parsed);
		final index = TyperIndex.build([resolved]);
		final typed = TyperStage.typeResolvedModule(resolved, index, null);
		final renderedSemantic = Stage3OcamlMacroPluginEntry.render("test.secondary.semantic", [
			"unit.MyMacro.MyMacroHelper.followWithAbstracts",
			"unit.MyMacro.MyRestMacro.testRest1"
		], [typed], typePath -> StringTools.replace(typePath, ".", "_"),
			name -> name, s -> s).join("\n");
		require(renderedSemantic.indexOf("\"unit.MyMacro.MyMacroHelper.followWithAbstracts\"") >= 0,
			"semantic render registers secondary MyMacroHelper declaration");
		require(renderedSemantic.indexOf("\"unit.MyMacro.MyRestMacro.testRest1\"") >= 0, "semantic render registers secondary MyRestMacro declaration");
	}

	static function checkParameterShapesAndBind():Void {
		final source = [
			"import haxe.macro.Expr;",
			"class Shapes {",
			"\tpublic static macro function restArray(a:Expr, rest:Array<Expr>):Expr return a;",
			"\tpublic static macro function restDots(a:Expr, ...rest:Expr):Expr return a;",
			"\tpublic static macro function restType(a:Expr, rest:haxe.Rest<Expr>):Expr return a;",
			"\tpublic static macro function exprOfShape(a:ExprOf<Int>, b:haxe.macro.Expr.ExprOf<String>, ?c:Null<ExprOf<Bool>>):Null<ExprOf<Int>> return a;",
			"\tpublic static macro function optSyntax(?e:Expr):Expr return e;",
			"\tpublic static macro function defSyntax(e:Expr = macro 42):Expr return e;",
			"\tpublic static macro function optConsts(?s:String, i:Int = 5, ?f:Float, b:Bool = true, label = \"hi\"):Expr return macro 1;",
			"\tpublic static macro function extConsts(sa:Array<String>, ia:Array<Int>, fa:Array<Float>, ba:Array<Bool>, o:{}, d:Dynamic, a:Any, ?no:Null<{}>):Expr return macro 1;",
			"\tpublic macro function instAdd(ethis:Expr, b:Expr):Expr return ethis;",
			"\tpublic macro function badZeroInst():Expr return macro 1;",
			"\tpublic static macro function badNonTrailingArray(rest:Array<Expr>, a:Expr):Expr return a;",
			"\tpublic static macro function badIntRest(...nums:Int):Expr return macro 1;",
			"\tpublic static macro function badArrayDefault(xs = [1, 2]):Expr return macro 1;",
			"\tpublic static macro function badObjDefault(o = {}):Expr return macro 1;",
			"\tpublic static macro function badExprDefault(n = 1 + 2):Expr return macro 1;",
			"\tpublic static macro function badFnExprOf(fn:ExprOf<Int> -> ExprOf<String>):Expr return macro 1;",
			"\tpublic static macro function badFnNull(fn:Null<Int> -> Null<String>):Expr return macro 1;",
			"\tpublic static macro function badFnArray(fn:Array<Expr> -> Array<Expr>):Expr return macro 1;",
			"\tpublic static function badOptionalInit(?s:String):Void {}",
			"}"
		].join("\n");
		final decl = ParserStage.parse(source, "Shapes.hx").getDecl();
		final fns = new Map<String, HxFunctionDecl>();
		for (fn in HxClassDecl.getFunctions(HxModuleDecl.getMainClass(decl)))
			fns.set(HxFunctionDecl.getName(fn), fn);

		// Parameter classification
		final restArrParams = Stage3OcamlMacroPluginEntry.parameters("Shapes.restArray", fns.get("restArray"));
		require(restArrParams.length == 2
			&& restArrParams[0].match(SyntaxParameter(false, false))
			&& restArrParams[1].match(SyntaxArrayRestParameter),
			"restArray maps to [SyntaxParameter, SyntaxArrayRestParameter]");

		final restDotsParams = Stage3OcamlMacroPluginEntry.parameters("Shapes.restDots", fns.get("restDots"));
		require(restDotsParams.length == 2 && restDotsParams[1].match(SyntaxRestParameter), "...rest:Expr maps to SyntaxRestParameter");

		final restTypeParams = Stage3OcamlMacroPluginEntry.parameters("Shapes.restType", fns.get("restType"));
		require(restTypeParams.length == 2 && restTypeParams[1].match(SyntaxRestParameter), "haxe.Rest<Expr> maps to SyntaxRestParameter");

		final exprOfParams = Stage3OcamlMacroPluginEntry.parameters("Shapes.exprOfShape", fns.get("exprOfShape"));
		require(exprOfParams.length == 3
			&& exprOfParams[0].match(SyntaxParameter(false, false))
			&& exprOfParams[1].match(SyntaxParameter(false, false))
			&& exprOfParams[2].match(SyntaxParameter(true, false)),
			"ExprOf<T> and Null<ExprOf<T>> parameters and return type accepted");

		final optSyntaxParams = Stage3OcamlMacroPluginEntry.parameters("Shapes.optSyntax", fns.get("optSyntax"));
		require(optSyntaxParams.length == 1
			&& optSyntaxParams[0].match(SyntaxParameter(true, false)), "?e:Expr maps to SyntaxParameter(true, false)");

		final defSyntaxParams = Stage3OcamlMacroPluginEntry.parameters("Shapes.defSyntax", fns.get("defSyntax"));
		require(defSyntaxParams.length == 1
			&& defSyntaxParams[0].match(SyntaxParameter(true, true)), "e:Expr = macro 42 maps to SyntaxParameter(true, true)");

		final optConstParams = Stage3OcamlMacroPluginEntry.parameters("Shapes.optConsts", fns.get("optConsts"));
		require(optConstParams.length == 5
			&& optConstParams[0].match(ConstantParameter("Null<String>", true))
			&& optConstParams[1].match(ConstantParameter("Null<Int>", true))
			&& optConstParams[2].match(ConstantParameter("Null<Float>", true))
			&& optConstParams[3].match(ConstantParameter("Null<Bool>", true))
			&& optConstParams[4].match(ConstantParameter("Null<String>", true)),
			"optional/default constant parameters promote to Null<...> OCaml ABI carriers");

		final extConstParams = Stage3OcamlMacroPluginEntry.parameters("Shapes.extConsts", fns.get("extConsts"));
		require(extConstParams.length == 8
			&& extConstParams[0].match(ConstantParameter("Array<String>", false))
			&& extConstParams[1].match(ConstantParameter("Array<Int>", false))
			&& extConstParams[2].match(ConstantParameter("Array<Float>", false))
			&& extConstParams[3].match(ConstantParameter("Array<Bool>", false))
			&& extConstParams[4].match(ConstantParameter("{}", false))
			&& extConstParams[5].match(ConstantParameter("Dynamic", false))
			&& extConstParams[6].match(ConstantParameter("Any", false))
			&& extConstParams[7].match(ConstantParameter("Null<{}>", true)),
			"extended constant parameters classify cleanly");

		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.instAdd", fns.get("instAdd")) == null,
			"instance macro with ethis parameter is supported");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.badZeroInst", fns.get("badZeroInst")) != null,
			"0-param instance macro is rejected");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.badNonTrailingArray", fns.get("badNonTrailingArray")) != null,
			"non-trailing Array<Expr> is rejected");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.badIntRest", fns.get("badIntRest")) != null,
			"non-Expr ...nums:Int rest is rejected");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.badArrayDefault", fns.get("badArrayDefault")) != null,
			"unannotated array default xs = [1, 2] fails closed");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.badObjDefault", fns.get("badObjDefault")) != null,
			"unannotated object default o = {} fails closed");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.badExprDefault", fns.get("badExprDefault")) != null,
			"unannotated expression default n = 1 + 2 fails closed");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.badFnExprOf", fns.get("badFnExprOf")) != null,
			"function type ExprOf<Int> -> ExprOf<String> is rejected (balanced angle check)");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.badFnNull", fns.get("badFnNull")) != null,
			"function type Null<Int> -> Null<String> is rejected (balanced angle check)");
		require(Stage3OcamlMacroPluginEntry.unsupportedDeclarationShape("Shapes.badFnArray", fns.get("badFnArray")) != null,
			"function type Array<Expr> -> Array<Expr> is rejected (balanced angle check)");
		require(Stage3OcamlMacroPluginEntry.unsupportedInitDeclarationShape("Shapes.badOptionalInit", fns.get("badOptionalInit")) != null,
			"optional init macro parameter stays rejected until InitMacroCallParser supports optional padding");

		// Verify TyperIndex macro-context ExprOf<T> rewrite rewrites ExprOf<Int> to haxe.macro.Expr
		// while keeping ExprOf<Int> -> ExprOf<String> as a function type (balanced angle check).
		final macroRoot = Sys.getCwd();
		final macroCtx = MacroCompilationContext.forMacroClassPaths([macroRoot], [macroRoot]);
		final shapesPath = Path.join([macroRoot, "Shapes.hx"]);
		final shapesResolved = new ResolvedModule("Shapes", shapesPath, ParserStage.parse(source, shapesPath));
		final macroIndex = new TyperIndex();
		macroIndex.registerResolvedModules([shapesResolved]);
		macroIndex.publishResolvedModule(shapesResolved, macroCtx);
		final shapesInfo = macroIndex.getByFullName("Shapes");
		final exprOfSig = shapesInfo == null ? null : shapesInfo.staticMethod("exprOfShape");
		require(exprOfSig != null && exprOfSig.getArgs().length == 3 && exprOfSig.getArgs()[0].getDisplay() == "haxe.macro.Expr",
			"TyperIndex rewrites ExprOf<Int> to haxe.macro.Expr in macro context");
		final fnExprOfSig = shapesInfo == null ? null : shapesInfo.staticMethod("badFnExprOf");
		require(fnExprOfSig != null && fnExprOfSig.getArgs().length == 1 && fnExprOfSig.getArgs()[0].isFunction(),
			"TyperIndex keeps ExprOf<Int> -> ExprOf<String> as a function type instead of collapsing to haxe.macro.Expr");

		// Argument binding + MacroDeclarationPlugin wire decoding
		final pos:Position = {file: "Call.hx", min: 0, max: 0};
		final printer = new Printer();

		// testRest1(1, 2, 3), testRest1(1, [2, 3]), testRest1(1)
		final boundRestMany = ProjectMacroArguments.bind("Shapes.restArray", fns.get("restArray"), [EInt(1), EInt(2), EInt(3)], "Call.hx");
		require(boundRestMany.length == 2, "restArray(1, 2, 3) binds to 2 slots");
		switch boundRestMany[1] {
			case SyntaxArray(exprs):
				require(exprs.length == 2, "restArray(1, 2, 3) packs 2 trailing args");
			case _:
				throw "expected SyntaxArray for restArray(1, 2, 3)";
		}

		final boundRestNested = ProjectMacroArguments.bind("Shapes.restArray", fns.get("restArray"), [EInt(1), EArrayDecl([EInt(2), EInt(3)])], "Call.hx");
		switch boundRestNested[1] {
			case SyntaxArray(exprs):
				require(exprs.length == 1 && exprs[0].match(EArrayDecl(_)), "restArray(1, [2, 3]) keeps [2, 3] as a single nested element without unpacking");
			case _:
				throw "expected SyntaxArray for restArray(1, [2, 3])";
		}

		final boundRestEmpty = ProjectMacroArguments.bind("Shapes.restArray", fns.get("restArray"), [EInt(1)], "Call.hx");
		switch boundRestEmpty[1] {
			case SyntaxArray(exprs):
				require(exprs.length == 0, "restArray(1) packs empty SyntaxArray");
			case _:
				throw "expected SyntaxArray for restArray(1)";
		}

		// Decode packed Array<Expr> & Rest<Expr>
		final packedWire:Expr = {
			expr: EArrayDecl([
				{expr: EConst(CInt("2", null)), pos: pos},
				{expr: EConst(CInt("3", null)), pos: pos}
			]),
			pos: pos
		};
		final decodedArr = MacroDeclarationPlugin.exprArrayArgument(packedWire);
		require(decodedArr.length == 2 && printer.printExpr(decodedArr[0]) == "2" && printer.printExpr(decodedArr[1]) == "3",
			"exprArrayArgument unpacks wire EArrayDecl");
		final decodedRest = MacroDeclarationPlugin.exprRestArgument(packedWire);
		require(decodedRest.length == 2 && printer.printExpr(decodedRest[1]) == "3", "exprRestArgument builds haxe.Rest<Expr>");

		// Optional syntax & sentinel decoding
		final boundOptOmitted = ProjectMacroArguments.bind("Shapes.optSyntax", fns.get("optSyntax"), [], "Call.hx");
		require(boundOptOmitted.length == 1
			&& boundOptOmitted[0].match(Constant(EConst(CIdent("null")))), "omitted ?e:Expr binds to EConst(CIdent(\"null\"))");
		final boundDefOmitted = ProjectMacroArguments.bind("Shapes.defSyntax", fns.get("defSyntax"), [], "Call.hx");
		switch boundDefOmitted[0] {
			case Constant(def):
				require(MacroDeclarationPlugin.optionalSyntaxDefaultArgument({expr: def, pos: pos}) == null,
					"omitted non-null default syntax decodes to null for Stage3 default activation");
			case _:
				throw "expected Constant sentinel for omitted defSyntax";
		}
		final presentExpr:Expr = {expr: EConst(CInt("9", null)), pos: pos};
		require(MacroDeclarationPlugin.optionalSyntaxDefaultArgument(presentExpr) == presentExpr,
			"present syntax argument passes through optionalSyntaxDefaultArgument");

		// Omitted optional constants
		final boundOptConsts = ProjectMacroArguments.bind("Shapes.optConsts", fns.get("optConsts"), [], "Call.hx");
		require(boundOptConsts.length == 5, "all 5 omitted optional constants pad wire length");
		for (slot in boundOptConsts)
			require(slot.match(Constant(EConst(CIdent("null")))), "omitted optional constant pads with null");

		// Extended constant binding & decoding (empty [], Int->Float widening, nested Dynamic object)
		final boundExt = ProjectMacroArguments.bind("Shapes.extConsts", fns.get("extConsts"), [
			EArrayDecl([EString("a"), EString("b")]),
			EArrayDecl([]),
			EArrayDecl([EInt(1), EFloat(2.5)]),
			EArrayDecl([EBool(true), EBool(false)]),
			EAnon(["k"], [EInt(7)]),
			EAnon(["n", "arr", "nil"], [EUnop(Negate, Prefix, EInt(3)), EArrayDecl([EBool(true), EString("z")]), ENull]),
			EArrayDecl([EInt(1), EString("two")])
		], "Call.hx");
		require(boundExt.length == 8, "extConsts binds 7 passed + 1 omitted optional Null<{}>");
		function toExpr(arg:ProjectMacroArgument):Expr {
			return switch arg {
				case Constant(def): {expr: def, pos: pos};
				case _: throw "expected Constant";
			};
		}
		final sa = MacroDeclarationPlugin.stringArrayArgument(toExpr(boundExt[0]));
		requireEqual(sa.join(","), "a,b", "stringArrayArgument");
		final ia = MacroDeclarationPlugin.intArrayArgument(toExpr(boundExt[1]));
		require(ia.length == 0, "empty [] binds to Array<Int>");
		final fa = MacroDeclarationPlugin.floatArrayArgument(toExpr(boundExt[2]));
		require(fa.length == 2 && fa[0] == 1.0 && fa[1] == 2.5, "floatArrayArgument widens Int element");
		final ba = MacroDeclarationPlugin.boolArrayArgument(toExpr(boundExt[3]));
		require(ba.length == 2 && ba[0] == true && ba[1] == false, "boolArrayArgument");
		final obj = MacroDeclarationPlugin.objectArgument(toExpr(boundExt[4]));
		require(Reflect.field(obj, "k") == 7, "objectArgument decodes field");
		final dyn:Dynamic = MacroDeclarationPlugin.dynamicArgument(toExpr(boundExt[5]));
		require(Reflect.field(dyn, "n") == -3 && Reflect.field(dyn, "nil") == null, "dynamicArgument decodes nested object & unary minus");
		final anyVal:Any = MacroDeclarationPlugin.anyArgument(toExpr(boundExt[6]));
		final anyArr:Array<Dynamic> = cast anyVal;
		require(anyArr.length == 2 && anyArr[0] == 1 && anyArr[1] == "two", "anyArgument decodes mixed array");
		require(MacroDeclarationPlugin.nullableObjectArgument(toExpr(boundExt[7])) == null, "omitted Null<{}> decodes to null");

		// Upstream Haxe 4.3.7 accepts non-constant expressions for `Any` macro parameters
		// (for example `mm(obj)` in `unit/issues/Issue10960.hx`) and passes `null`, while
		// still passing constant literals as values and rejecting non-constants for strict
		// constant parameter types such as `Array<String>`.
		final boundNonConstAny = ProjectMacroArguments.bind("Shapes.extConsts", fns.get("extConsts"), [
			EArrayDecl([]),
			EArrayDecl([]),
			EArrayDecl([]),
			EArrayDecl([]),
			EAnon([], []),
			ENull,
			EIdent("obj")
		], "Call.hx");
		require(boundNonConstAny[6].match(Constant(EConst(CIdent("null")))), "non-constant ident passed to Any parameter binds to null (upstream Issue10960)");
		require(MacroDeclarationPlugin.anyArgument(toExpr(boundNonConstAny[6])) == null, "non-constant ident passed to Any parameter decodes to null");

		final boundNonConstAnyArray = ProjectMacroArguments.bind("Shapes.extConsts", fns.get("extConsts"), [
			EArrayDecl([]),
			EArrayDecl([]),
			EArrayDecl([]),
			EArrayDecl([]),
			EAnon([], []),
			ENull,
			EArrayDecl([EIdent("x")])
		], "Call.hx");
		require(boundNonConstAnyArray[6].match(Constant(EConst(CIdent("null")))), "array containing non-constant passed to Any parameter binds to null");
		require(MacroDeclarationPlugin.anyArgument(toExpr(boundNonConstAnyArray[6])) == null,
			"array containing non-constant passed to Any parameter decodes to null");

		// Mismatch rejection
		var mismatched = "";
		try {
			ProjectMacroArguments.bind("Shapes.extConsts", fns.get("extConsts"), [
				EArrayDecl([EInt(1)]),
				EArrayDecl([]),
				EArrayDecl([]),
				EArrayDecl([]),
				EAnon([], []),
				ENull,
				ENull
			], "Call.hx");
		} catch (err:String) {
			mismatched = err;
		}
		require(mismatched.indexOf("Array<Int> should be Array<String>") >= 0,
			"array constant element mismatch reports upstream type error, got: " + mismatched);

		var nonConstStrictErr = "";
		try {
			ProjectMacroArguments.bind("Shapes.extConsts", fns.get("extConsts"), [
				EIdent("obj"),
				EArrayDecl([]),
				EArrayDecl([]),
				EArrayDecl([]),
				EAnon([], []),
				ENull,
				ENull
			], "Call.hx");
		} catch (err:String) {
			nonConstStrictErr = err;
		}
		require(nonConstStrictErr.indexOf("haxe.macro.Expr should be Array<String>") >= 0,
			"non-constant passed to Array<String> parameter still reports haxe.macro.Expr mismatch, got: " + nonConstStrictErr);
	}

	static function checkInstanceAndResolveSelection():Void {
		final source = [
			"import haxe.macro.Expr;",
			"class Base {",
			"\tpublic function new() {}",
			"\tpublic macro function instTag(ethis:Expr, extra:Expr):Expr return macro 1;",
			"\tprivate macro function privTag(ethis:Expr):Expr return macro 2;",
			"\tpublic function callOwn():Int {",
			"\t\tfinal a = this.instTag(10);",
			"\t\tfinal b = instTag(20);",
			"\t\treturn a + b;",
			"\t}",
			"}",
			"class Sub extends Base {",
			"\tpublic function callInherited():Int {",
			"\t\tfinal a = this.privTag();",
			"\t\tfinal b = instTag(30);",
			"\t\treturn a + b;",
			"\t}",
			"}",
			"class ShadowSub extends Base {",
			"\tpublic function instTag(extra:Int):Int return extra;",
			"}",
			"abstract Wrap(Int) {",
			"\tpublic inline function new(v:Int) this = v;",
			"\tpublic macro function wrapAdd(ethis:Expr, n:Expr):Expr return macro 3;",
			"}",
			"abstract DynProps(Int) {",
			"\tpublic inline function new(v:Int) this = v;",
			"\tpublic function realMethod():Int return this;",
			"\t@:resolve public macro function resolve(ethis:Expr, name:String):Expr return macro 4;",
			"}",
			"abstract OpProps(Int) {",
			"\tpublic inline function new(v:Int) this = v;",
			"\t@:op(a.b) public macro function readField(ethis:Expr, name:String):Expr return macro 5;",
			"}",
			"class UnderlyingBox {",
			"\tpublic var keptField:Int = 1;",
			"\tpublic var otherField:Int = 2;",
			"\tpublic function new() {}",
			"}",
			"@:forward abstract ForwardAllProps(UnderlyingBox) {",
			"\tpublic inline function new(v:UnderlyingBox) this = v;",
			"\t@:resolve public macro function resolve(ethis:Expr, name:String):Expr return macro 6;",
			"}",
			"@:forward(keptField) abstract ForwardOnlyProps(UnderlyingBox) {",
			"\tpublic inline function new(v:UnderlyingBox) this = v;",
			"\t@:resolve public macro function resolve(ethis:Expr, name:String):Expr return macro 7;",
			"}",
			"private abstract PrivateResolveProps(Int) from Int {",
			"\t@:resolve macro function resolve(ethis:Expr, name:String):Expr return macro 8;",
			"}",
			"private abstract PrivateOpProps(Int) from Int {",
			"\t@:op(a.b) macro static function resolve(ethis:Expr, name:String):Expr return macro 9;",
			"}",
			"class Caller {",
			"\tpublic static function exercise():Void {",
			"\t\tfinal b = new Base();",
			"\t\tb.instTag(1);",
			"\t\tfinal s = new Sub();",
			"\t\ts.instTag(2);",
			"\t\tfinal sh = new ShadowSub();",
			"\t\tsh.instTag(3);",
			"\t\tfinal w = new Wrap(5);",
			"\t\tw.wrapAdd(7);",
			"\t\tfinal d = new DynProps(9);",
			"\t\tfinal v1 = d.magicField;",
			"\t\tfinal v2 = d.realMethod();",
			"\t\t// Compound assignments, inc/dec, and untyped assign targets must NOT expand via @:resolve.",
			"\t\td.writePlain = 1;",
			"\t\td.writeCompound += 1;",
			"\t\td.writeInc++;",
			"\t\t++d.writePreInc;",
			"\t\tuntyped d.writeUntyped = 1;",
			"\t\tuntyped d.writeUntypedCompound += 2;",
			"\t\tfinal o = new OpProps(11);",
			"\t\tfinal v3 = o.otherField;",
			"\t\tfinal fa = new ForwardAllProps(new UnderlyingBox());",
			"\t\tfinal v4 = fa.keptField;",
			"\t\tfinal v5 = fa.missingFromUnderlying;",
			"\t\tfinal fo = new ForwardOnlyProps(new UnderlyingBox());",
			"\t\tfinal v6 = fo.keptField;",
			"\t\tfinal v7 = fo.otherField;",
			"\t\tfinal pr:PrivateResolveProps = 1;",
			"\t\tfinal v8 = pr.foo;",
			"\t\tfinal po:PrivateOpProps = 2;",
			"\t\tfinal v9 = po.bar;",
			"\t}",
			"}"
		].join("\n");
		final parsed = ParserStage.parse(source, "InstanceResolve.hx");
		final resolved = new ResolvedModule("InstanceResolve", "InstanceResolve.hx", parsed);
		final stdRoot = standardLibraryRoot();
		final defines = new haxe.ds.StringMap<String>();
		final setup = Stage3ExprMacroPass.prepare([resolved], index -> new ModuleLoader([stdRoot], defines, index));

		require(setup.index.hasInstanceMacroNamed("instTag"), "index records instance macro instTag");
		require(setup.index.hasInstanceMacroNamed("wrapAdd"), "index records abstract instance macro wrapAdd");
		require(!setup.index.hasInstanceMacroNamed("realMethod"), "ordinary method is not an instance macro");
		require(setup.index.hasResolveMacro(), "index records @:resolve / @:op(a.b) macro");

		final selectedKeys = new Array<String>();
		final selectedArgCounts = new Array<Int>();
		final resolveNames = new Array<String>();
		final fakeSession:MacroRuntimeSession = {
			run: _ -> "ok",
			runHook: (_, _) -> {},
			runTypeNotFoundHook: (_, _) -> false,
			expandExpr: _ -> "0",
			expandSelected: (req:ExprMacroDispatchRequest) -> {
				final key = req.describe();
				final args = req.getArguments();
				selectedKeys.push(key);
				selectedArgCounts.push(args.length);
				if (key == "InstanceResolve.DynProps.resolve"
					|| key == "InstanceResolve.OpProps.readField"
					|| key == "InstanceResolve.ForwardAllProps.resolve"
					|| key == "InstanceResolve.ForwardOnlyProps.resolve"
					|| key == "InstanceResolve.PrivateResolveProps.resolve"
					|| key == "InstanceResolve.PrivateOpProps.resolve") {
					switch args[1] {
						case EString(name, _, _): resolveNames.push(key + ":" + name);
						case _: throw "expected EString name argument for resolve macro";
					}
				}
				return Expanded(EInt(1));
			},
			loadProjectMacroPlugin: (_, _) -> [],
			loadInitMacroPlugin: (_, _) -> [],
			runInitDeclaration: (_, _) -> "",
			close: () -> {}
		};

		final expanded = Stage3ExprMacroPass.expand([resolved], setup, fakeSession, [], index -> new ModuleLoader([stdRoot], defines, index));
		require(expanded.unexecuted.length == 0, "expected all selected instance/resolve macros to expand");

		// Expected selections across Base.callOwn (2), Sub.callInherited (2), Caller.exercise (7:
		// b.instTag, s.instTag, w.wrapAdd, d.magicField, o.otherField, fa.missingFromUnderlying, fo.otherField).
		// ShadowSub.instTag, d.realMethod(), assignment/inc-dec/untyped targets, and forwarded underlying fields must NOT select!
		requireEqual(selectedKeys.join(","), [
			"InstanceResolve.Base.instTag",
			"InstanceResolve.Base.instTag",
			"InstanceResolve.Base.privTag",
			"InstanceResolve.Base.instTag",
			"InstanceResolve.Base.instTag",
			"InstanceResolve.Base.instTag",
			"InstanceResolve.Wrap.wrapAdd",
			"InstanceResolve.DynProps.resolve",
			"InstanceResolve.OpProps.readField",
			"InstanceResolve.ForwardAllProps.resolve",
			"InstanceResolve.ForwardOnlyProps.resolve",
			"InstanceResolve.PrivateResolveProps.resolve",
			"InstanceResolve.PrivateOpProps.resolve"
		].join(","),
			"selected instance and @:resolve macros match exact ownership, assign-target, and @:forward rules");
		requireEqual(selectedArgCounts.join(","), "2,2,1,2,2,2,2,2,2,2,2,2,2", "receiver ethis prepended for every instance and @:resolve macro");
		requireEqual(resolveNames.join(","), [
			"InstanceResolve.DynProps.resolve:magicField",
			"InstanceResolve.OpProps.readField:otherField",
			"InstanceResolve.ForwardAllProps.resolve:missingFromUnderlying",
			"InstanceResolve.ForwardOnlyProps.resolve:otherField",
			"InstanceResolve.PrivateResolveProps.resolve:foo",
			"InstanceResolve.PrivateOpProps.resolve:bar"
		].join(","), "@:resolve and @:op(a.b) forward exact field name and respect @:forward");

		// Hardening #5: catalogOperators in macro context recognizes 2-arg (ethis, name) @:resolve / @:op(a.b) macros.
		final macroRoot = Sys.getCwd();
		final macroCtx = MacroCompilationContext.forMacroClassPaths([macroRoot], [macroRoot]);
		final macroResolvePath = Path.join([macroRoot, "InstanceResolve.hx"]);
		final macroResolved = new ResolvedModule("InstanceResolve", macroResolvePath, ParserStage.parse(source, macroResolvePath));
		final macroOnlyIndex = new TyperIndex();
		macroOnlyIndex.registerResolvedModules([macroResolved]);
		macroOnlyIndex.publishResolvedModule(macroResolved, macroCtx);
		require(macroOnlyIndex.hasResolveMacro(), "macro-context TyperIndex catalogs @:resolve macro readers");
		final macroDynAbs = macroOnlyIndex.getAbstractByFullName("InstanceResolve.DynProps");
		final macroOpAbs = macroOnlyIndex.getAbstractByFullName("InstanceResolve.OpProps");
		require(macroDynAbs != null && macroDynAbs.getFieldReader() != null, "macro-context DynProps retains fieldReader");
		require(macroOpAbs != null && macroOpAbs.getFieldReader() != null, "macro-context OpProps retains fieldReader");

		// Private instance macro rejected from unrelated class
		final privSource = [
			"import haxe.macro.Expr;",
			"class Holder {",
			"\tpublic function new() {}",
			"\tprivate macro function secret(ethis:Expr):Expr return macro 1;",
			"}",
			"class Outsider {",
			"\tpublic static function bad():Void {",
			"\t\tfinal h = new Holder();",
			"\t\th.secret();",
			"\t}",
			"}"
		].join("\n");
		final privResolved = new ResolvedModule("PrivCheck", "PrivCheck.hx", ParserStage.parse(privSource, "PrivCheck.hx"));
		final privSetup = Stage3ExprMacroPass.prepare([privResolved], index -> new ModuleLoader([stdRoot], defines, index));
		var privError = "";
		try {
			Stage3ExprMacroPass.expand([privResolved], privSetup, fakeSession, [], index -> new ModuleLoader([stdRoot], defines, index));
		} catch (err:String) {
			privError = err;
		}
		require(privError.indexOf("public declaration") >= 0, "private instance macro from unrelated class must fail visibility check: " + privError);
	}

	static function checkCallSiteScopeTypeof():Void {
		final source = [
			"import haxe.macro.Expr;",
			"enum Opt<T> {",
			"\tNone;",
			"\tSome(v:T);",
			"}",
			"abstract Vec(Int) {",
			"\tpublic inline function new(v:Int) this = v;",
			"\t@:op(A + B) public inline function add(other:Vec):Vec return new Vec(this + cast other);",
			"}",
			"class ProbeMacro {",
			"\tpublic static macro function check(tag:String, e:Expr):Expr return macro 0;",
			"\tpublic static function accept(cb:()->Dynamic):Void {}",
			"\tpublic static macro function checkResolve(tag:String, typeName:String):Expr return macro 0;",
			"\tpublic static macro function checkErrorIsolation(tag:String, e:Expr):Expr return macro 0;",
			"\tpublic static macro function makeInt():Expr return macro 42;",
			"}",
			"class Box<T> {",
			"\tpublic var count:Int = 1;",
			"\tpublic var item:T;",
			"\tpublic function new(item:T) this.item = item;",
			"\tpublic function run<U>(u:U):Void {",
			"\t\tvar x:Int = 1;",
			"\t\t{",
			"\t\t\tvar x:String = \"hi\";",
			"\t\t\tProbeMacro.check(\"shadow_inner\", x);",
			"\t\t}",
			"\t\tProbeMacro.check(\"shadow_outer\", x);",
			"\t\t{",
			"\t\t\tvar x = ProbeMacro.check(\"self_init\", x);",
			"\t\t}",
			"\t\tvar f = function(a:Int) return a + 1;",
			"\t\tProbeMacro.check(\"inferred_fn\", f);",
			"\t\tvar v = new Vec(1);",
			"\t\tvar w = v + v;",
			"\t\tProbeMacro.check(\"abstract_op\", w);",
			"\t\tfunction inner(label:String):Int {",
			"\t\t\tProbeMacro.check(\"local_fn_param\", label);",
			"\t\t\tProbeMacro.check(\"local_fn_outer\", x);",
			"\t\t\treturn 0;",
			"\t\t}",
			"\t\tProbeMacro.check(\"this_val\", this);",
			"\t\tProbeMacro.check(\"field_bare\", count);",
			"\t\tProbeMacro.check(\"field_this\", this.count);",
			"\t\tProbeMacro.check(\"field_tparam\", item);",
			"\t\tProbeMacro.check(\"method_tparam\", u);",
			"\t\tProbeMacro.checkResolve(\"resolve_class_tp\", \"T\");",
			"\t\tProbeMacro.checkResolve(\"resolve_method_tp\", \"U\");",
			"\t\tfor (s in [\"a\", \"b\"]) {",
			"\t\t\tProbeMacro.check(\"for_in\", s);",
			"\t\t}",
			"\t\tfor (k => val in [10, 20]) {",
			"\t\t\tProbeMacro.check(\"for_kv_k\", k);",
			"\t\t\tProbeMacro.check(\"for_kv_v\", val);",
			"\t\t}",
			"\t\ttry {",
			"\t\t\tthrow \"boom\";",
			"\t\t} catch (err:String) {",
			"\t\t\tProbeMacro.check(\"catch_var\", err);",
			"\t\t}",
			"\t\tvar opt:Opt<Int> = Opt.Some(7);",
			"\t\tswitch (opt) {",
			"\t\t\tcase Some(captured):",
			"\t\t\t\tProbeMacro.check(\"switch_bind\", captured);",
			"\t\t\tcase None:",
			"\t\t}",
			"\t\tvar mono = [];",
			"\t\tmono.push(\"refined\");",
			"\t\tProbeMacro.check(\"mono_refined\", mono);",
			"\t\tvar capturedValue = null;",
			"\t\tfinal read = function() return capturedValue;",
			"\t\tProbeMacro.accept(read);",
			"\t\tvar independent = null;",
			"\t\tfinal number:Int = independent;",
			"\t\tfinal text:String = read();",
			"\t\tProbeMacro.check(\"captured_value\", capturedValue);",
			"\t\tProbeMacro.check(\"captured_result\", read());",
			"\t\tProbeMacro.check(\"written_type\", text);",
			"\t\tProbeMacro.check(\"independent\", independent);",
			"\t\tvar deferred;",
			"\t\tif (x > 0) deferred = null; else deferred = \"later\";",
			"\t\tProbeMacro.check(\"deferred_null_then_value\", deferred);",
			"\t\tvar repeatNull = null;",
			"\t\trepeatNull = null;",
			"\t\trepeatNull = 7;",
			"\t\tProbeMacro.check(\"repeat_null\", repeatNull);",
			"\t\tvar openArr = [];",
			"\t\topenArr = null;",
			"\t\topenArr = [1];",
			"\t\tProbeMacro.check(\"open_arr_null\", openArr);",
			"\t\tvar expandedVal = ProbeMacro.makeInt();",
			"\t\tProbeMacro.check(\"after_macro\", expandedVal);",
			"\t\tProbeMacro.checkErrorIsolation(\"isolation\", x);",
			"\t}",
			"}"
		].join("\n");

		final parsed = ParserStage.parse(source, "CallSiteScope.hx");
		final resolved = new ResolvedModule("CallSiteScope", "CallSiteScope.hx", parsed);
		final stdRoot = standardLibraryRoot();
		final defines = new haxe.ds.StringMap<String>();
		final setup = Stage3ExprMacroPass.prepare([resolved], index -> new ModuleLoader([stdRoot], defines, index));

		final observed = new Map<String, String>();
		final session:MacroRuntimeSession = {
			run: _ -> "ok",
			runHook: (_, _) -> {},
			runTypeNotFoundHook: (_, _) -> false,
			expandExpr: _ -> "0",
			expandSelected: (req:ExprMacroDispatchRequest) -> {
				final key = req.describe();
				final args = req.getArguments();
				if (key == "CallSiteScope.ProbeMacro.makeInt")
					return Expanded(EInt(42));
				final positions = new MacroSyntaxPositions(req.getFilePath());
				final exporter = new MacroSyntaxExport(positions);
				final services = MacroContextHostServices.forCall(req.getFilePath(), null, req.getTyper(), [stdRoot], null, args);
				final wire = new MacroTypeWire(wireReq -> MacroContextHostServices.handle(services, wireReq));
				final tag = switch args[0] {
					case EString(s, _, _): s;
					case _: throw "expected tag string";
				};
				if (key == "CallSiteScope.ProbeMacro.check") {
					final exprArg = exporter.argument(args[1], 1, req.getCallRange());
					final typed = wire.typeof(exprArg);
					final text = wire.toString(typed);
					observed.set(tag, text);
					// Also verify typeExpr on the exact same call-site expression succeeds with matching type.
					final te = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, exprArg);
					requireEqual(wire.toString(te.t), text, "typeExpr agrees with typeof for " + tag);
				} else if (key == "CallSiteScope.ProbeMacro.checkResolve") {
					final typeName = switch args[1] {
						case EString(s, _, _): s;
						case _: throw "expected type name string";
					};
					final resolvedType = wire.resolveType(TPath({pack: [], name: typeName, params: []}), {file: req.getFilePath(), min: 0, max: 0});
					observed.set(tag, wire.toString(resolvedType));
				} else if (key == "CallSiteScope.ProbeMacro.checkErrorIsolation") {
					final exprArg = exporter.argument(args[1], 1, req.getCallRange());
					var caughtMissing = false;
					try {
						wire.typeof(macro MissingType.value);
					} catch (_:haxe.macro.Expr.Error) {
						caughtMissing = true;
					}
					require(caughtMissing, "MissingType.value typeError probe must throw catchable haxe.macro.Expr.Error");
					var caughtMismatch = false;
					try {
						wire.typeof(macro(x : String));
					} catch (_:haxe.macro.Expr.Error) {
						caughtMismatch = true;
					}
					require(caughtMismatch, "(x : String) typeError probe on Int local must throw catchable haxe.macro.Expr.Error");
					// Probing an undeclared title-case name must not leak into real module typing later.
					wire.typeof(macro SpeculativeUndeclaredTitleName);
					// Subsequent typeof on the same baseScope must stay intact and return Int.
					observed.set(tag, wire.toString(wire.typeof(exprArg)));
				}
				return Expanded(EInt(0));
			},
			loadProjectMacroPlugin: (_, _) -> [],
			loadInitMacroPlugin: (_, _) -> [],
			runInitDeclaration: (_, _) -> "",
			close: () -> {}
		};

		final expanded = Stage3ExprMacroPass.expand([resolved], setup, session, [], index -> new ModuleLoader([stdRoot], defines, index));
		require(expanded.unexecuted.length == 0, "all scope probe macros must expand");

		requireEqual(observed.get("shadow_inner"), "String", "shadowed inner local");
		requireEqual(observed.get("shadow_outer"), "Int", "outer local restored after block");
		requireEqual(observed.get("self_init"), "Int", "local var not visible in its own initializer");
		requireEqual(observed.get("inferred_fn"), "(a : Int) -> Int", "inferred local function");
		requireEqual(observed.get("abstract_op"), "Vec", "abstract operator result");
		requireEqual(observed.get("local_fn_param"), "String", "nested local function parameter");
		requireEqual(observed.get("local_fn_outer"), "Int", "outer local visible inside nested local function");
		require(observed.get("this_val") != null
			&& observed.get("this_val").indexOf("Box<") >= 0, "this type in generic class: " + observed.get("this_val"));
		requireEqual(observed.get("field_bare"), "Int", "bare instance field");
		requireEqual(observed.get("field_this"), "Int", "this.count instance field");
		require(observed.get("field_tparam") != null && observed.get("field_tparam").indexOf("T") >= 0,
			"generic instance field type param: " + observed.get("field_tparam"));
		require(observed.get("method_tparam") != null && observed.get("method_tparam").indexOf("U") >= 0,
			"generic method type param: " + observed.get("method_tparam"));
		require(observed.get("resolve_class_tp") != null && observed.get("resolve_class_tp").indexOf("T") >= 0,
			"Context.resolveType resolves class type parameter T: " + observed.get("resolve_class_tp"));
		require(observed.get("resolve_method_tp") != null && observed.get("resolve_method_tp").indexOf("U") >= 0,
			"Context.resolveType resolves method type parameter U: " + observed.get("resolve_method_tp"));
		requireEqual(observed.get("for_in"), "String", "for-in loop binding");
		requireEqual(observed.get("for_kv_k"), "Int", "for key=>value key binding");
		requireEqual(observed.get("for_kv_v"), "Int", "for key=>value value binding");
		requireEqual(observed.get("catch_var"), "String", "catch binding");
		requireEqual(observed.get("switch_bind"), "Int", "switch pattern binding");
		requireEqual(observed.get("mono_refined"), "Array<String>", "monomorph refined prior to macro call");
		requireEqual(observed.get("captured_value"), "Null<String>", "a typed call result constrains the captured null");
		requireEqual(observed.get("captured_result"), "Null<String>", "the closure keeps the captured value's nullable type");
		requireEqual(observed.get("written_type"), "String", "the destination keeps its written type");
		requireEqual(observed.get("independent"), "Null<Int>", "two null initializers must have independent types");
		requireEqual(observed.get("deferred_null_then_value"), "Null<String>", "uninitialized local assigned null then concrete value stays Null<T>");
		requireEqual(observed.get("repeat_null"), "Null<Int>", "repeated null assignment before concrete value stays Null<T>");
		requireEqual(observed.get("open_arr_null"), "Array<Int>", "open array assigned null before concrete array stays Array<T>");
		requireEqual(observed.get("after_macro"), "Int", "preceding macro expansion visible to later macro typeof");
		requireEqual(observed.get("isolation"), "Int", "failing typeof does not corrupt subsequent typeof");

		// Typing the expanded module must succeed cleanly with zero leaked speculative errors!
		final typed = TyperStage.typeResolvedModule(expanded.modules[0], expanded.index, expanded.loader);
		require(typed != null, "expanded module types cleanly after speculative typeError probes");

		// BLOCKING #1 regression: indexed update (`box[i] += 1`) inside a speculative prefix or
		// `Context.typeof` probe must NOT mutate request-wide `TyMethodInputState` / `inferenceRevision`.
		final indexedSource = [
			"import haxe.macro.Expr;",
			"abstract CounterBox(Array<Int>) {",
			"\tpublic inline function new(a:Array<Int>) this = a;",
			"\t@:op([]) public function get(idx) return this[idx];",
			"\t@:op([]) public function set(idx, val) return this[idx] = val;",
			"}",
			"class IdxProbe {",
			"\tpublic static macro function check(e:Expr):Expr return macro 0;",
			"}",
			"class IdxCaller {",
			"\tpublic static function run():Void {",
			"\t\tfinal box = new CounterBox([1, 2]);",
			"\t\tbox[0] += 1;",
			"\t\tIdxProbe.check(box[0]);",
			"\t}",
			"}"
		].join("\n");
		final idxResolved = new ResolvedModule("IdxSpec", "IdxSpec.hx", ParserStage.parse(indexedSource, "IdxSpec.hx"));
		final idxSetup = Stage3ExprMacroPass.prepare([idxResolved], index -> new ModuleLoader([stdRoot], defines, index));
		final revBefore = idxSetup.index.getInferenceRevision();
		var idxChecked = false;
		final idxSession:MacroRuntimeSession = {
			run: _ -> "ok",
			runHook: (_, _) -> {},
			runTypeNotFoundHook: (_, _) -> false,
			expandExpr: _ -> "0",
			expandSelected: (req:ExprMacroDispatchRequest) -> {
				final services = MacroContextHostServices.forCall(req.getFilePath(), null, req.getTyper(), [stdRoot], null, req.getArguments());
				final wire = new MacroTypeWire(wireReq -> MacroContextHostServices.handle(services, wireReq));
				final beforeProbeRev = idxSetup.index.getInferenceRevision();
				wire.typeof(macro box[0] += 1);
				wire.typeof(macro box[0]);
				require(idxSetup.index.getInferenceRevision() == beforeProbeRev,
					"speculative indexed update in prefix/typeof must not advance TyperIndex.inferenceRevision");
				idxChecked = true;
				return Expanded(EInt(0));
			},
			loadProjectMacroPlugin: (_, _) -> [],
			loadInitMacroPlugin: (_, _) -> [],
			runInitDeclaration: (_, _) -> "",
			close: () -> {}
		};
		Stage3ExprMacroPass.expand([idxResolved], idxSetup, idxSession, [], index -> new ModuleLoader([stdRoot], defines, index));
		require(idxChecked, "speculative indexed update probe executed");
		require(idxSetup.index.getInferenceRevision() == revBefore, "speculative prefix replay left TyperIndex.inferenceRevision unchanged");

		// BLOCKING #3 regression: when call-site prefix replay fails (`MissingPrefixType.value`),
		// consecutive `Context.typeof` calls in the same macro invocation must fail consistently
		// instead of falling back to standalone typing on the second call.
		final brokenPrefixSource = [
			"import haxe.macro.Expr;",
			"class BrokenProbe {",
			"\tpublic static macro function check():Expr return macro 0;",
			"}",
			"class BrokenCaller {",
			"\tpublic static function run():Void {",
			"\t\tfinal bad = MissingPrefixType.value;",
			"\t\tBrokenProbe.check();",
			"\t}",
			"}"
		].join("\n");
		final brokenResolved = new ResolvedModule("BrokenPrefix", "BrokenPrefix.hx", ParserStage.parse(brokenPrefixSource, "BrokenPrefix.hx"));
		final brokenSetup = Stage3ExprMacroPass.prepare([brokenResolved], index -> new ModuleLoader([stdRoot], defines, index));
		var brokenChecked = false;
		final brokenSession:MacroRuntimeSession = {
			run: _ -> "ok",
			runHook: (_, _) -> {},
			runTypeNotFoundHook: (_, _) -> false,
			expandExpr: _ -> "0",
			expandSelected: (req:ExprMacroDispatchRequest) -> {
				final services = MacroContextHostServices.forCall(req.getFilePath(), null, req.getTyper(), [stdRoot], null, req.getArguments());
				final wire = new MacroTypeWire(wireReq -> MacroContextHostServices.handle(services, wireReq));
				var err1:Null<String> = null;
				var err2:Null<String> = null;
				try {
					wire.typeof(macro 1);
				} catch (e:haxe.macro.Expr.Error) {
					err1 = e.message;
				}
				try {
					wire.typeof(macro 1);
				} catch (e:haxe.macro.Expr.Error) {
					err2 = e.message;
				}
				require(err1 != null && err1.indexOf("MissingPrefixType") >= 0, "first typeof after broken prefix must fail closed: " + err1);
				requireEqual(err2 == null ? "<none>" : err2, err1, "second typeof after broken prefix must rethrow cached failure, never fall back");
				brokenChecked = true;
				return Expanded(EInt(0));
			},
			loadProjectMacroPlugin: (_, _) -> [],
			loadInitMacroPlugin: (_, _) -> [],
			runInitDeclaration: (_, _) -> "",
			close: () -> {}
		};
		Stage3ExprMacroPass.expand([brokenResolved], brokenSetup, brokenSession, [], index -> new ModuleLoader([stdRoot], defines, index));
		require(brokenChecked, "fail-closed call-site prefix caching probe executed");
	}

	static function checkNativeRuntimeAndMacroCompilation():Void {
		final root = ".tmp/m14_expr_macro_batch2_native";
		deleteRecursive(root);
		final stdRoot = standardLibraryRoot();

		// 1. Risk #1: Native OCaml runtime HxDynamic.toStdString on anonymous objects + TInst(ref, [])
		final anonSrc = Path.join([root, "anon_src"]);
		final anonOut = Path.join([root, "anon_out"]);
		ensureDirectory(anonSrc);
		File.saveContent(Path.join([anonSrc, "Main.hx"]), [
			"typedef FakeRef = {",
			"\tfunction get():String;",
			"\tfunction toString():String;",
			"}",
			"enum FakeType {",
			"\tTInst(ref:FakeRef, params:Array<FakeType>);",
			"}",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal callable:Dynamic = {toString: () -> \"ok\"};",
			"\t\tfinal numeric:Dynamic = {toString: 42};",
			"\t\tfinal nullable:Dynamic = {toString: null};",
			"\t\tfinal ref:FakeRef = {get: () -> \"MyClass\", toString: () -> \"MyClass\"};",
			"\t\tfinal t = TInst(ref, []);",
			"\t\tSys.println(\"callable=\" + Std.string(callable));",
			"\t\tSys.println(\"numeric=\" + Std.string(numeric));",
			"\t\tSys.println(\"nullable=\" + Std.string(nullable));",
			"\t\tSys.println(\"tinst=\" + Std.string(t));",
			"\t}",
			"}"
		].join("\n"));

		final anonCompile = compileDirect(["-cp", anonSrc, "-main", "Main", "--hxhx-out", anonOut]);
		require(anonCompile.code == 0, "Risk #1 native OCaml compile failed:\n" + anonCompile.stdout + anonCompile.stderr);
		final anonExe = Path.join([anonOut, "out.exe"]);
		require(FileSystem.exists(anonExe), "Risk #1 native executable missing at " + anonExe);
		final anonRun = runCommand(anonExe, []);
		require(anonRun.code == 0, "Risk #1 native run failed:\n" + anonRun.stdout + anonRun.stderr);
		final lines = StringTools.trim(anonRun.stdout).split("\n");
		requireEqual(lines[0], "callable=ok", "Risk #1 {toString: () -> \"ok\"}");
		requireEqual(lines[1], "numeric={toString: 42}", "Risk #1 {toString: 42}");
		requireEqual(lines[2], "nullable={toString: null}", "Risk #1 {toString: null}");
		requireEqual(lines[3], "tinst=TInst(MyClass,[])", "Risk #1 Std.string(TInst(ref, []))");

		// Compare callable toString & TInst(ref, []) directly against upstream Haxe 4.3.7 --interp!
		final paritySrc = Path.join([root, "anon_parity_src"]);
		ensureDirectory(paritySrc);
		File.saveContent(Path.join([paritySrc, "Main.hx"]), [
			"typedef FakeRef = {",
			"\tfunction get():String;",
			"\tfunction toString():String;",
			"}",
			"enum FakeType {",
			"\tTInst(ref:FakeRef, params:Array<FakeType>);",
			"}",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal callable:Dynamic = {toString: () -> \"ok\"};",
			"\t\tfinal ref:FakeRef = {get: () -> \"MyClass\", toString: () -> \"MyClass\"};",
			"\t\tfinal t = TInst(ref, []);",
			"\t\tSys.println(\"callable=\" + Std.string(callable));",
			"\t\tSys.println(\"tinst=\" + Std.string(t));",
			"\t}",
			"}"
		].join("\n"));
		final upstream = runCommand(haxeBin(), ["-cp", paritySrc, "-main", "Main", "--interp"]);
		require(upstream.code == 0, "upstream haxe --interp failed on Risk #1 parity fixture:\n" + upstream.stdout + upstream.stderr);
		final upLines = StringTools.trim(upstream.stdout).split("\n");
		requireEqual(lines[0], upLines[0], "Risk #1 callable parity with upstream Haxe 4.3.7");
		requireEqual(lines[3], upLines[1], "Risk #1 TInst(ref, []) parity with upstream Haxe 4.3.7");

		// 2. Blockers #8 & #9: Emit AND `dune build` a REAL Stage3 native OCaml plugin (.cma + .cmxs)
		// registering secondary-class, variadic Array<Expr>/...rest:Expr, ExprOf<T>, optional/default
		// syntax & constant, extended constant, instance, and @:resolve macro declarations — then
		// `Dynlink.loadfile` the `.cmxs` and invoke every registered declaration end-to-end over
		// `MacroSyntaxWire`!
		final macroSrc = Path.join([root, "macro_src"]);
		final pluginOut = Path.join([root, "plugin_out"]);
		ensureDirectory(Path.join([macroSrc, "unit"]));
		File.saveContent(Path.join([macroSrc, "unit", "MyMacro.hx"]), [
			"package unit;",
			"import haxe.macro.Expr;",
			"import haxe.macro.Printer;",
			"class MyMacroHelper {",
			"\tpublic static macro function followWithAbstracts(e:ExprOf<Int>):ExprOf<Int> {",
			"\t\treturn e;",
			"\t}",
			"\tpublic static macro function optDefaults(?s:String, i:Int = 5, ?f:Float, b:Bool = true, ?e:Expr, e2:Expr = macro 42):Expr {",
			"\t\tfinal p = new Printer();",
			"\t\tfinal text = (s == null ? \"NONE\" : s) + \"|\" + Std.string(i) + \"|\" + (f == null ? \"NF\" : Std.string(f)) + \"|\" + Std.string(b) + \"|\" + p.printExpr(e) + \"|\" + p.printExpr(e2);",
			"\t\treturn {expr: EConst(CString(text, DoubleQuotes)), pos: e.pos};",
			"\t}",
			"\tpublic static macro function extConsts(sa:Array<String>, ia:Array<Int>, fa:Array<Float>, ba:Array<Bool>, o:{}, d:Dynamic, a:Any, ?no:Null<{}>):Expr {",
			"\t\tfinal text = sa.join(\",\") + \"|\" + ia.length + \"|\" + fa.length + \"|\" + ba.length + \"|\" + Std.string(Reflect.field(o, \"k\")) + \"|\" + Std.string(d) + \"|\" + Std.string(a) + \"|\" + (no == null ? \"N\" : \"O\");",
			"\t\treturn {expr: EConst(CString(text, DoubleQuotes)), pos: (cast {file: \"m\", min: 0, max: 0} : Position)};",
			"\t}",
			"\tpublic macro function instJoin(ethis:Expr, extra:Expr):Expr {",
			"\t\tfinal p = new Printer();",
			"\t\treturn {expr: EConst(CString(p.printExpr(ethis) + \":\" + p.printExpr(extra), DoubleQuotes)), pos: ethis.pos};",
			"\t}",
			"}",
			"class MyRestMacro {",
			"\tpublic static macro function testRest1(a:Expr, rest:Array<Expr>):Expr {",
			"\t\tfinal p = new Printer();",
			"\t\tfinal parts = [for (r in rest) p.printExpr(r)];",
			"\t\treturn {expr: EConst(CString(p.printExpr(a) + \"[\" + parts.join(\",\") + \"]\", DoubleQuotes)), pos: a.pos};",
			"\t}",
			"\tpublic static macro function testRestDots(a:Expr, ...rest:Expr):Expr {",
			"\t\tfinal p = new Printer();",
			"\t\tfinal parts = [for (r in rest) p.printExpr(r)];",
			"\t\treturn {expr: EConst(CString(p.printExpr(a) + \"(\" + parts.join(\",\") + \")\", DoubleQuotes)), pos: a.pos};",
			"\t}",
			"}",
			"abstract ResolveBox(Int) {",
			"\tpublic inline function new(v:Int) this = v;",
			"\t@:resolve public macro function resolve(ethis:Expr, name:String):Expr {",
			"\t\tfinal p = new Printer();",
			"\t\treturn {expr: EConst(CString(p.printExpr(ethis) + \".\" + name, DoubleQuotes)), pos: ethis.pos};",
			"\t}",
			"}",
			"private abstract PrivateResolveOpBox(Int) from Int {",
			"\t@:op(a.b) macro static function resolve(ethis:Expr, name:String):Expr {",
			"\t\tfinal p = new Printer();",
			"\t\treturn {expr: EConst(CString(p.printExpr(ethis) + \"!\" + name, DoubleQuotes)), pos: ethis.pos};",
			"\t}",
			"}"
		].join("\n"));

		final pluginId = "batch2.shape.plugin";
		final allDecls = [
			"unit.MyMacro.MyMacroHelper.followWithAbstracts",
			"unit.MyMacro.MyMacroHelper.optDefaults",
			"unit.MyMacro.MyMacroHelper.extConsts",
			"unit.MyMacro.MyMacroHelper.instJoin",
			"unit.MyMacro.MyRestMacro.testRest1",
			"unit.MyMacro.MyRestMacro.testRestDots",
			"unit.MyMacro.ResolveBox.resolve",
			"unit.MyMacro.PrivateResolveOpBox.resolve"
		].join(",");
		final pluginEmit = ProjectMacroPluginProcess.run(haxeBin(), [
			"-cp",
			"packages/hxhx-core/src",
			"-cp",
			"packages/hxhx/src",
			"-cp",
			"packages/reflaxe.ocaml/src",
			"-D",
			"reflaxe",
			"--run",
			"hxhx.Main",
			"--hxhx-stage3",
			"--hxhx-no-run",
			"--hxhx-out",
			pluginOut,
			"--hxhx-macro-classpath",
			macroSrc,
			"-cp",
			"packages/hxhx-core/macro_plugin_std",
			"-cp",
			"packages/hxhx-core/src",
			"-main",
			Stage3OcamlMacroPluginEntry.PLUGIN_ENTRY_TYPE,
			"-D",
			"ocaml_dune_layout=plugin",
			"-D",
			"ocaml_plugin_register_macro=" + pluginId,
			"-D",
			Stage3OcamlMacroPluginEntry.DECLARATIONS_DEFINE + "=" + allDecls
		], 600.0);
		require(pluginEmit.code == 0,
			"Blockers #8/#9 Stage3 plugin emit failed (code="
			+ pluginEmit.code
			+ ", timedOut="
			+ pluginEmit.timedOut
			+ "):\n"
			+ pluginEmit.output);
		final library = Stage3OcamlMacroPluginEntry.libraryName(pluginId);
		final duneBuild = ProjectMacroPluginProcess.run("dune", [
			"build",
			"--root",
			pluginOut,
			"--display",
			"quiet",
			"./" + library + ".cma",
			"./" + library + ".cmxs"
		], 300.0);
		require(duneBuild.code == 0, "Blockers #8/#9 dune build of real native plugin failed:\n" + duneBuild.output);
		final cmxsPath = Path.join([pluginOut, "_build", "default", library + ".cmxs"]);
		require(FileSystem.exists(cmxsPath), "real native plugin .cmxs must be produced by dune build");

		// Build a tiny native OCaml driver that dynlinks the built `.cmxs` and invokes registered
		// declarations via `HxHxMacroModuleHost.run_declaration`.
		final runnerDir = Path.join([pluginOut, "runner"]);
		ensureDirectory(runnerDir);
		File.saveContent(Path.join([runnerDir, "dune"]),
			"(executable\n (name plugin_runner)\n (libraries hx_runtime dynlink unix str threads)\n (link_flags (:standard -linkall)))\n");
		File.saveContent(Path.join([runnerDir, "plugin_runner.ml"]), [
			"let read_file path =",
			"  let ic = open_in_bin path in",
			"  let len = in_channel_length ic in",
			"  let s = really_input_string ic len in",
			"  close_in ic;",
			"  s",
			"",
			"let () =",
			"  let cmxs = Sys.argv.(1) in",
			"  let key = Sys.argv.(2) in",
			"  let payload = read_file Sys.argv.(3) in",
			"  Dynlink.loadfile cmxs;",
			"  print_string (HxHxMacroModuleHost.run_declaration key payload)"
		].join("\n") + "\n");
		final runnerBuild = ProjectMacroPluginProcess.run("dune", ["build", "--root", pluginOut, "--display", "quiet", "./runner/plugin_runner.exe"], 120.0);
		require(runnerBuild.code == 0, "plugin runner build failed:\n" + runnerBuild.output);
		final runnerExe = Path.join([pluginOut, "_build", "default", "runner", "plugin_runner.exe"]);

		final pos:Position = {file: "t", min: 0, max: 0};
		final printer = new Printer();
		final one:Expr = {expr: EConst(CInt("1", null)), pos: pos};
		final two:Expr = {expr: EConst(CInt("2", null)), pos: pos};
		final three:Expr = {expr: EConst(CInt("3", null)), pos: pos};
		final nullExpr:Expr = {expr: EConst(CIdent("null")), pos: pos};
		final omittedDef:Expr = {expr: EConst(CIdent(MacroDeclarationPlugin.OMITTED_DEFAULT_SENTINEL)), pos: pos};
		final packed:Expr = {expr: EArrayDecl([two, three]), pos: pos};
		final packedNested:Expr = {expr: EArrayDecl([{expr: EArrayDecl([two, three]), pos: pos}]), pos: pos};
		final packedEmpty:Expr = {expr: EArrayDecl([]), pos: pos};
		final payloadFile = Path.join([root, "payload.wire"]);

		function invokeNativePlugin(declKey:String, args:Array<Expr>):String {
			File.saveContent(payloadFile, MacroSyntaxWire.encodeArguments(args));
			final run = runCommand(runnerExe, [cmxsPath, declKey, payloadFile]);
			require(run.code == 0, "native plugin runner crashed for " + declKey + ":\n" + run.stdout + run.stderr);
			require(StringTools.startsWith(run.stdout, "ok\n"), "native plugin host error for " + declKey + ": " + run.stdout);
			final wire = run.stdout.substr(3);
			if (MacroSyntaxWire.isFailure(wire))
				throw "native plugin returned macro failure for " + declKey + ": " + MacroSyntaxWire.decodeFailureDetails(wire).message;
			return printer.printExpr(MacroSyntaxWire.decodeResult(wire));
		}

		requireEqual(invokeNativePlugin("unit.MyMacro.MyMacroHelper.followWithAbstracts", [one]), "1",
			"native plugin secondary MyMacroHelper.followWithAbstracts");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyRestMacro.testRest1", [one, packed]), "\"1[2,3]\"",
			"native plugin secondary MyRestMacro.testRest1(1, 2, 3)");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyRestMacro.testRest1", [one, packedNested]), "\"1[[2, 3]]\"",
			"native plugin secondary MyRestMacro.testRest1(1, [2, 3])");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyRestMacro.testRest1", [one, packedEmpty]), "\"1[]\"",
			"native plugin secondary MyRestMacro.testRest1(1)");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyRestMacro.testRestDots", [one, packed]), "\"1(2,3)\"",
			"native plugin secondary MyRestMacro.testRestDots(1, 2, 3)");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyRestMacro.testRestDots", [one, packedNested]), "\"1([2, 3])\"",
			"native plugin secondary MyRestMacro.testRestDots(1, [2, 3])");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyRestMacro.testRestDots", [one, packedEmpty]), "\"1()\"",
			"native plugin secondary MyRestMacro.testRestDots(1)");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyMacroHelper.optDefaults", [nullExpr, nullExpr, nullExpr, nullExpr, nullExpr, omittedDef]),
			"\"NONE|5|NF|true|null|42\"", "native plugin optional/default constants & syntax");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyMacroHelper.optDefaults", [
			{expr: EConst(CString("hi", DoubleQuotes)), pos: pos},
			{expr: EConst(CInt("9", null)), pos: pos},
			{expr: EConst(CFloat("2.5", null)), pos: pos},
			{expr: EConst(CIdent("false")), pos: pos},
			two,
			three
		]), "\"hi|9|2.5|false|2|3\"",
			"native plugin explicit optional/default constants & syntax");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyMacroHelper.extConsts", [
			{expr: EArrayDecl([{expr: EConst(CString("x", DoubleQuotes)), pos: pos}]), pos: pos},
			packed,
			packed,
			{expr: EArrayDecl([{expr: EConst(CIdent("true")), pos: pos}]), pos: pos},
			{expr: EObjectDecl([{field: "k", expr: three, quotes: Unquoted}]), pos: pos},
			{expr: EConst(CInt("-7", null)), pos: pos},
			{expr: EConst(CString("any", DoubleQuotes)), pos: pos},
			nullExpr
		]), "\"x|2|2|1|3|-7|any|N\"",
			"native plugin extended constants Array/Object/Dynamic/Any");
		requireEqual(invokeNativePlugin("unit.MyMacro.MyMacroHelper.instJoin", [one, two]), "\"1:2\"",
			"native plugin instance macro compiled as static OCaml function with exact arity");
		requireEqual(invokeNativePlugin("unit.MyMacro.ResolveBox.resolve", [one, {expr: EConst(CString("magic", DoubleQuotes)), pos: pos}]), "\"1.magic\"",
			"native plugin @:resolve abstract macro compiled as static OCaml function");
		requireEqual(invokeNativePlugin("unit.MyMacro.PrivateResolveOpBox.resolve", [one, {expr: EConst(CString("foo", DoubleQuotes)), pos: pos}]),
			"\"1!foo\"", "native plugin non-public @:op(a.b) private abstract macro compiled as static OCaml function");

		deleteRecursive(root);
	}

	public static function main():Void {
		MacroState.reset();
		checkSecondaryClassLookup();
		checkParameterShapesAndBind();
		checkInstanceAndResolveSelection();
		checkCallSiteScopeTypeof();
		checkNativeRuntimeAndMacroCompilation();
		Sys.println("M14_EXPR_MACRO_BATCH2_SHAPE_AND_SCOPE:PASS");
	}
}
