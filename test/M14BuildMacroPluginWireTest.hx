import backend.ocaml.Stage3OcamlMacroPluginEntry;
import haxe.macro.Expr;
import haxe.macro.Type;
import hxhx.macro.MacroBuildFieldsExport;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroDefinitionImport;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeHandles;
import hxhx.macro.MacroTypeMetadataOverlay;
import hxhx.macro.MacroTypeServices;
import hxhx.macro.ProjectMacroPluginCache;
import hxhx.macro.ProjectMacroPluginCache.ProjectMacroPluginRequest;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader;
import hxhxmacrohost.MacroTypeWire;

/**
	Unit tests for Horizon #5 PR 1 build-macro wire ABI, metadata overlay, and structural field
	round-tripping.

	Covers:
	1. `MacroSyntaxWire.encodeBuildResult` / `decodeBuildResult` (`null` vs `[]` vs `[FVar, FProp, FFun]`)
	   preserving `AOverride`, metadata argument expressions, and exact member positions.
	2. `MacroDeclarationPlugin.invokeBuild`, nullable constant argument decoders, and structured
	   error/abort encoding.
	3. `Stage3OcamlMacroPluginEntry` build-macro validation (`macro` optional, inferred return type
	   accepted, invalid return/parameter shapes rejected) and `ProjectMacroPluginCache.cacheKey`
	   stability when `buildDeclarations` is omitted or empty.
	4. Structural field round-trip (`HxParser` -> `MacroBuildFieldsExport` -> `MacroSyntaxWire` ->
	   `MacroDefinitionImport.importBuildFields` -> re-export) preserving `override` (`AOverride`),
	   `FVar`/`FProp`/`FFun`, metadata parameters, positions, and local `static var` / `final`
	   modifiers (including `MacroBodyExport` fidelity and zero double-`EBlock` wrapping).
	5. `MacroTypeServices` + `MacroContextHostServices` + `MacroTypeWire` + `MacroTypeMetadataOverlay`:
	   `cls.meta.extract(":depends")` / `:timeout(500)` argument preservation, `cls.meta.add` /
	   `has` / `remove` / re-add reflection locally and across host RPCs, `getEffectiveRawMetadata`,
	   read-only field `MetaAccess` rejection, stale handle rejection, `@:overload` filtering, and
	   `Context.getLocalClass()` (`TInst` -> `Ref<ClassType>` vs non-class / `null` -> `null`).
**/
class M14BuildMacroPluginWireTest {
	static function require(condition:Bool, label:String):Void {
		if (!condition)
			throw "M14BuildMacroPluginWireTest failed: " + label;
	}

	static function requireEqual<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw "M14BuildMacroPluginWireTest failed ("
				+ label
				+ "): expected `"
				+ Std.string(expected)
				+ "`, got `"
				+ Std.string(actual)
				+ "`";
	}

	static function expectThrow(label:String, fn:Void->Void, expectedSubstring:String):Void {
		try {
			fn();
		} catch (error:String) {
			require(error.indexOf(expectedSubstring) >= 0, label + ": expected `" + expectedSubstring + "`, got `" + error + "`");
			return;
		} catch (error:haxe.Exception) {
			require(error.message.indexOf(expectedSubstring) >= 0, label
				+ ": expected `"
				+ expectedSubstring
				+ "`, got `"
				+ error.message
				+ "`");
			return;
		}
		throw "M14BuildMacroPluginWireTest failed (" + label + "): expected exception containing `" + expectedSubstring + "`";
	}

	static function main():Void {
		testBuildResultWire();
		testInvokeBuildAndPluginEntryValidation();
		testStructuralFieldRoundTrip();
		testTypeMetadataRpcAndLocalClass();
		Sys.println("M14_BUILD_MACRO_PLUGIN_WIRE:PASS");
	}

	static function testBuildResultWire():Void {
		// 1. Distinguish `null` ("keep unchanged") from `[]` ("clear fields").
		final encodedNull = MacroSyntaxWire.encodeBuildResult(null);
		final decodedNull = MacroSyntaxWire.decodeBuildResult(encodedNull);
		require(decodedNull == null, "null build result must decode to null");

		final encodedEmpty = MacroSyntaxWire.encodeBuildResult([]);
		final decodedEmpty = MacroSyntaxWire.decodeBuildResult(encodedEmpty);
		require(decodedEmpty != null && decodedEmpty.length == 0, "empty build result must decode to non-null []");
		require(encodedNull != encodedEmpty, "null and [] build results must encode distinctly");

		// 2. Round-trip FVar, FProp, and FFun with AOverride, metadata args, and exact positions.
		final pVar:Position = {file: "Sample.hx", min: 20, max: 52};
		final pProp:Position = {file: "Sample.hx", min: 56, max: 89};
		final pFun:Position = {file: "Sample.hx", min: 95, max: 180};
		final fields:Array<Field> = [
			{
				name: "tag",
				doc: null,
				access: [APublic, AStatic, AFinal],
				kind: FVar(TPath({pack: [], name: "String", params: []}), {expr: EConst(CString("v1", DoubleQuotes)), pos: pVar}),
				pos: pVar,
				meta: [
					{name: ":timeout", params: [{expr: EConst(CInt("500", null)), pos: pVar}], pos: pVar},
					{
						name: ":depends",
						params: [
							{expr: EConst(CIdent("Alpha")), pos: pVar},
							{expr: EConst(CIdent("Beta")), pos: pVar}
						],
						pos: pVar
					}
				]
			},
			{
				name: "count",
				doc: null,
				access: [APublic],
				kind: FProp("get", "set", TPath({pack: [], name: "Int", params: []}), {expr: EConst(CInt("7", null)), pos: pProp}),
				pos: pProp,
				meta: []
			},
			{
				name: "describe",
				doc: null,
				access: [AOverride, APublic],
				kind: FFun({
					args: [
						{
							name: "suffix",
							opt: true,
							type: TPath({pack: [], name: "String", params: []}),
							value: {expr: EConst(CString("!", DoubleQuotes)), pos: pFun},
							meta: []
						}
					],
					ret: TPath({pack: [], name: "String", params: []}),
					expr: {expr: EBlock([{expr: EReturn({expr: EConst(CIdent("suffix")), pos: pFun}), pos: pFun}]), pos: pFun},
					params: []
				}),
				pos: pFun,
				meta: [{name: ":keep", params: [], pos: pFun}]
			}
		];

		final decoded = MacroSyntaxWire.decodeBuildResult(MacroSyntaxWire.encodeBuildResult(fields));
		require(decoded != null && decoded.length == 3, "decoded 3 fields");
		requireEqual(decoded[0].name, "tag", "field 0 name");
		requireEqual(decoded[0].pos.file, "Sample.hx", "field 0 file");
		requireEqual(decoded[0].pos.min, 20, "field 0 min");
		requireEqual(decoded[0].pos.max, 52, "field 0 max");
		requireEqual(decoded[0].meta.length, 2, "field 0 meta count");
		requireEqual(decoded[0].meta[0].name, ":timeout", "field 0 meta 0 name");
		requireEqual(decoded[0].meta[0].params.length, 1, "field 0 meta 0 param count");
		requireEqual(decoded[0].meta[1].name, ":depends", "field 0 meta 1 name");
		requireEqual(decoded[0].meta[1].params.length, 2, "field 0 meta 1 param count");
		switch decoded[1].kind {
			case FProp("get", "set", _, _):
			case _:
				require(false, "field 1 must stay FProp(get, set)");
		}
		requireEqual(decoded[2].name, "describe", "field 2 name");
		require(decoded[2].access.indexOf(AOverride) >= 0 && decoded[2].access.indexOf(APublic) >= 0, "field 2 keeps AOverride + APublic");
		requireEqual(decoded[2].pos.min, 95, "field 2 min");
		requireEqual(decoded[2].pos.max, 180, "field 2 max");
	}

	static function testInvokeBuildAndPluginEntryValidation():Void {
		final p:Position = {file: "Invoke.hx", min: 1, max: 4};
		// invokeBuild returning null
		final nullPayload = MacroDeclarationPlugin.invokeBuild(MacroSyntaxWire.encodeArguments([]), 0, _ -> null);
		require(MacroSyntaxWire.decodeBuildResult(nullPayload) == null, "invokeBuild null pass-through");

		// invokeBuild returning a field with nullable constant argument decoders
		final argsPayload = MacroSyntaxWire.encodeArguments([
			{expr: EConst(CIdent("null")), pos: p},
			{expr: EUnop(OpNeg, false, {expr: EConst(CInt("12", null)), pos: p}), pos: p},
			{expr: EConst(CIdent("true")), pos: p},
			{expr: EConst(CIdent("null")), pos: p}
		]);
		final builtPayload = MacroDeclarationPlugin.invokeBuild(argsPayload, 4, args -> {
			final optName = MacroDeclarationPlugin.nullableStringArgument(args[0]);
			final optNum = MacroDeclarationPlugin.nullableIntArgument(args[1]);
			final optFlag = MacroDeclarationPlugin.nullableBoolArgument(args[2]);
			final optFloat = MacroDeclarationPlugin.nullableFloatArgument(args[3]);
			require(optName == null, "nullableStringArgument(null) == null");
			requireEqual(optNum, -12, "nullableIntArgument(-12)");
			requireEqual(optFlag, true, "nullableBoolArgument(true)");
			require(optFloat == null, "nullableFloatArgument(null) == null");
			return [
				{
					name: "built_" + Std.string(optNum),
					doc: null,
					access: [APublic],
					kind: FVar(null, null),
					pos: p,
					meta: []
				}
			];
		});
		final builtFields = MacroSyntaxWire.decodeBuildResult(builtPayload);
		require(builtFields != null && builtFields.length == 1 && builtFields[0].name == "built_-12", "invokeBuild decoded returned field");

		// invokeBuild structured haxe.macro.Expr.Error reporting
		final errPayload = MacroDeclarationPlugin.invokeBuild(MacroSyntaxWire.encodeArguments([]), 0, _ -> {
			throw new haxe.macro.Expr.Error("bad build input", p);
		});
		require(MacroSyntaxWire.isFailure(errPayload), "invokeBuild returns failure envelope on Expr.Error");
		final failure = MacroSyntaxWire.decodeFailureDetails(errPayload);
		require(failure.message == "bad build input"
			&& failure.position != null
			&& failure.position.min == 1, "invokeBuild preserves structured Expr.Error");

		// Stage3OcamlMacroPluginEntry build-macro parsing, signature validation, and rendering
		requireEqual(Stage3OcamlMacroPluginEntry.buildDeclarations(" B.build , A.build ").join(","), "B.build,A.build",
			"buildDeclarations trims and preserves order");
		expectThrow("duplicate buildDeclarations", () -> Stage3OcamlMacroPluginEntry.buildDeclarations("A.build,A.build"), "duplicate");
		final owners = Stage3OcamlMacroPluginEntry.ownerTypePathsFor("ExprM.run", "InitM.init", false, "pkg.BuildM.build");
		requireEqual(owners.join(","), "ExprM,InitM,pkg.BuildM", "ownerTypePathsFor includes build-macro owner");

		final buildMacroParsed = ParserStage.parse([
			"package pkg;",
			"import haxe.macro.Expr;",
			"class BuildM {",
			"	macro public static function withMacro(name:String, count:Null<Int>):Array<Field> { return []; }",
			"	public static function optionalParam(?opt:Int):Array<Field> { return []; }",
			"	public static function plainInferred() { return []; }",
			"	public static function nullableReturn():Null<Array<haxe.macro.Expr.Field>> { return null; }",
			"	public static function whitespaceTypes(count:Null<\tInt\n>):Null<\n\tArray<\tField\t>> { return null; }",
			"	public function instanceOnly():Array<Field> { return []; }",
			"	public static function wrongReturn():String { return \"\"; }",
			"	public static function wrongParam(m:Map<String, Int>):Array<Field> { return []; }",
			"	public static function badUnannotatedArrayDefault(xs = [1, 2]):Array<Field> { return []; }",
			"	public static function badFunctionExprOfParam(fn:ExprOf<Int> -> ExprOf<String>):Array<Field> { return []; }",
			"}"
		].join("\n"), "pkg/BuildM.hx");
		final buildMacroModule = buildMacroParsed.getDecl();
		final cls = HxModuleDecl.getMainClass(buildMacroModule);
		function fnByName(name:String):HxFunctionDecl {
			for (fn in HxClassDecl.getFunctions(cls))
				if (HxFunctionDecl.getName(fn) == name)
					return fn;
			throw "missing function " + name;
		}
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.withMacro", fnByName("withMacro")) == null,
			"accepts macro static Array<Field> with constant & Null<Int> params");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.plainInferred", fnByName("plainInferred")) == null,
			"accepts non-macro static build function with inferred return type");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.nullableReturn", fnByName("nullableReturn")) == null,
			"accepts Null<Array<haxe.macro.Expr.Field>> return type");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.whitespaceTypes", fnByName("whitespaceTypes")) == null,
			"accepts tabs and newlines inside Null<Int> and Null<Array<Field>>");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.instanceOnly", fnByName("instanceOnly")) != null,
			"rejects instance build method");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.wrongReturn", fnByName("wrongReturn")) != null,
			"rejects String return type on build macro");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.wrongParam", fnByName("wrongParam")) != null,
			"rejects unsupported Map parameter on build macro");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.badUnannotatedArrayDefault",
			fnByName("badUnannotatedArrayDefault")) != null,
			"rejects unannotated non-scalar array default on build macro");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.badFunctionExprOfParam", fnByName("badFunctionExprOfParam")) != null,
			"rejects function type ExprOf<Int> -> ExprOf<String> on build macro");
		require(Stage3OcamlMacroPluginEntry.unsupportedBuildDeclarationShape("pkg.BuildM.optionalParam", fnByName("optionalParam")) == null,
			"accepts optional parameter on build macro");
		final optBuildParams = Stage3OcamlMacroPluginEntry.buildParameters("pkg.BuildM.optionalParam", fnByName("optionalParam"));
		require(optBuildParams.length == 1 && optBuildParams[0].match(ConstantParameter("Null<Int>", true)),
			"optional Int build parameter promotes to Null<Int> OCaml ABI carrier");

		final buildTyped = new TypedModule(buildMacroParsed, new TyModuleEnv("pkg", [], new TyClassEnv("BuildM", [])));
		final rendered = Stage3OcamlMacroPluginEntry.render("test.build.plugin", [], [buildTyped], typePath -> StringTools.replace(typePath, ".", "_"),
			name -> name, s -> s, [], false, ["pkg.BuildM.withMacro", "pkg.BuildM.plainInferred", "pkg.BuildM.whitespaceTypes"])
			.join("\n");
		require(rendered.indexOf("invokeBuild") >= 0, "rendered entry calls invokeBuild");
		require(rendered.indexOf("nullableIntArgument") >= 0, "rendered entry emits nullableIntArgument for Null<Int>");
		require(rendered.indexOf("\"pkg.BuildM.plainInferred\"") >= 0, "rendered entry registers non-macro build function");
		require(rendered.indexOf("\"pkg.BuildM.whitespaceTypes\"") >= 0, "rendered entry registers whitespace-formatted build function");

		// ProjectMacroPluginCache.cacheKey stability when buildDeclarations is omitted or empty
		function makeCacheReq(?buildDecls:Array<String>):ProjectMacroPluginRequest {
			return {
				declarations: ["A.expr"],
				initDeclarations: ["B.init"],
				buildDeclarations: buildDecls,
				macroClassPaths: ["src"],
				classPaths: ["src"],
				defines: [],
				cwd: ".",
				supportClassPath: "packages/hxhx-core/src",
				contextClassPath: "packages/hxhx-core/macro_plugin_std",
				runtimeSourceDirectories: ["packages/reflaxe.ocaml/std/runtime"],
				cacheRoot: ".tmp/cache",
				compilerIdentity: "test",
				ocamlVersion: "5.4.0",
				compiler: {
					program: "haxe",
					leadingArgs: []
				},
				dune: "dune",
				ocamlopt: "ocamlopt",
				artifactKind: "native",
				lockTimeoutSeconds: 60,
				buildTimeoutSeconds: 60,
				progress: _ -> {}
			};
		}
		final keyBase = ProjectMacroPluginCache.cacheKey(makeCacheReq(), "digest");
		final keyEmpty = ProjectMacroPluginCache.cacheKey(makeCacheReq([]), "digest");
		final keyWith = ProjectMacroPluginCache.cacheKey(makeCacheReq(["pkg.BuildM.plainInferred"]), "digest");
		requireEqual(keyEmpty, keyBase, "empty buildDeclarations must not churn existing cacheKey");
		require(keyWith != keyBase, "non-empty buildDeclarations must produce distinct cacheKey");
	}

	static function testStructuralFieldRoundTrip():Void {
		final source = [
			"class Target {",
			"	@:timeout(500)",
			"	@:depends(Alpha, Beta)",
			"	public static final TAG:String = \"v1\";",
			"	public var count(get, set):Int = 1;",
			"	override public function greet(x:Int):Int {",
			"		static var last = 0;",
			"		final step = 2;",
			"		last += x + step;",
			"		return last;",
			"	}",
			"}"
		].join("\n");
		final parsed = ParserStage.parse(source, "Target.hx").getDecl();
		final cls = HxModuleDecl.getMainClass(parsed);

		// Verify HxParser preserved `"override"` on function metadata and local `static`/`final` on SVar.
		final parsedGreet = HxClassDecl.getFunctions(cls)[0];
		require(HxFunctionDecl.getMetadata(parsedGreet).indexOf("override") >= 0, "HxParser records override modifier");
		final parsedBody = HxFunctionDecl.getBody(parsedGreet);
		switch parsedBody[0] {
			case SVar("last", _, _, _, meta):
				require(meta != null && meta.indexOf("__hxhx_local_static") >= 0 && meta.indexOf("__hxhx_local_final") < 0,
					"HxParser records __hxhx_local_static on local static var");
			case _:
				require(false, "expected first statement to be SVar(last)");
		}
		switch parsedBody[1] {
			case SVar("step", _, _, _, meta):
				require(meta != null && meta.indexOf("__hxhx_local_final") >= 0 && meta.indexOf("__hxhx_local_static") < 0,
					"HxParser records __hxhx_local_final on local final");
			case _:
				require(false, "expected second statement to be SVar(step)");
		}

		// Verify MacroBodyExport translates internal markers into Var.isStatic / Var.isFinal without throwing.
		final bodyExport = new MacroBodyExport(new MacroSyntaxPositions("Target.hx")).functionBody(parsedBody, true, {file: "Target.hx", min: 0, max: 0});
		switch bodyExport.expr {
			case EBlock(stmts):
				switch stmts[0].expr {
					case EVars([v]):
						require(v.name == "last" && v.isStatic == true && v.isFinal == false, "MacroBodyExport propagates local static");
					case _:
						require(false, "MacroBodyExport stmt 0 must be EVars");
				}
				switch stmts[1].expr {
					case EVars([v]):
						require(v.name == "step" && v.isFinal == true && v.isStatic == false, "MacroBodyExport propagates local final");
					case _:
						require(false, "MacroBodyExport stmt 1 must be EVars");
				}
			case _:
				require(false, "MacroBodyExport function body must be EBlock");
		}

		// Export -> Wire -> Import -> Re-export structural round-trip.
		final exported = MacroBuildFieldsExport.exportClass(cls, "Target.hx");
		requireEqual(exported.length, 3, "exported 3 members");
		final wired = MacroSyntaxWire.decodeBuildResult(MacroSyntaxWire.encodeBuildResult(exported));
		require(wired != null && wired.length == 3, "wire round-trip preserved 3 members");

		final imported = MacroDefinitionImport.importBuildFields(wired, "Target", "Target.hx");
		requireEqual(imported.fields.length, 2, "imported 2 fields (FVar + FProp)");
		requireEqual(imported.functions.length, 1, "imported 1 function (FFun)");

		final importedTag = imported.fields[0];
		requireEqual(HxFieldDecl.getName(importedTag), "TAG", "imported TAG");
		require(HxFieldDecl.getIsStatic(importedTag) && HxFieldDecl.getIsFinal(importedTag), "imported TAG keeps static final");
		final tagMeta = HxFieldDecl.getMetadata(importedTag);
		require(tagMeta.indexOf("@:timeout(500)") >= 0 && tagMeta.indexOf("@:depends(Alpha, Beta)") >= 0,
			"imported TAG keeps formatted metadata with args: " + tagMeta.join(","));

		final importedCount = imported.fields[1];
		requireEqual(HxFieldDecl.getPropertyGet(importedCount), "get", "imported count property get");
		requireEqual(HxFieldDecl.getPropertySet(importedCount), "set", "imported count property set");

		final importedGreet = imported.functions[0];
		require(HxFunctionDecl.getMetadata(importedGreet).indexOf("override") >= 0, "MacroDefinitionImport preserves override metadata");
		require(MacroSyntaxPositions.isKnown(HxFunctionDecl.getPos(importedGreet)), "MacroDefinitionImport preserves known member start pos");
		final importedGreetBody = HxFunctionDecl.getBody(importedGreet);
		requireEqual(importedGreetBody.length, 4, "importBuildFields lowers braced body into 4 statement-level HxStmt nodes");
		switch importedGreetBody[0] {
			case SVar("last", _, _, _, meta):
				require(meta != null && meta.indexOf("__hxhx_local_static") >= 0, "imported SVar(last) keeps __hxhx_local_static");
			case _:
				require(false, "imported stmt 0 must be SVar(last)");
		}
		switch importedGreetBody[1] {
			case SVar("step", _, _, _, meta):
				require(meta != null && meta.indexOf("__hxhx_local_final") >= 0, "imported SVar(step) keeps __hxhx_local_final");
			case _:
				require(false, "imported stmt 1 must be SVar(step)");
		}
		require(importedGreetBody[3].match(SReturn(_, _)), "imported stmt 3 must be SReturn");

		// Verify @:forward(new, default) and bodyless extern @:overload(function(x:Int):Void) metadata parsing.
		final metaPos:Position = {file: "ExternMeta.hx", min: 0, max: 0};
		final specialMeta = MacroBuildFieldsExport.parseMetadataEntries(["@:forward(new, default)", "@:overload(function(x:Int):Void)"], metaPos);
		requireEqual(specialMeta.length, 2, "parsed @:forward(new, default) and bodyless @:overload");
		requireEqual(specialMeta[0].name, ":forward", "special meta 0 is :forward");
		requireEqual(specialMeta[0].params.length, 2, "@:forward keeps 2 keyword params");
		switch [specialMeta[0].params[0].expr, specialMeta[0].params[1].expr] {
			case [EConst(CIdent("new")), EConst(CIdent("default"))]:
			case _:
				require(false, "@:forward(new, default) must parse to CIdent(new), CIdent(default)");
		}
		requireEqual(specialMeta[1].name, ":overload", "special meta 1 is :overload");
		requireEqual(specialMeta[1].params.length, 1, "bodyless @:overload keeps 1 EFunction param");
		switch specialMeta[1].params[0].expr {
			case EFunction(_, fn):
				require(fn.expr == null && fn.args.length == 1 && fn.args[0].name == "x" && fn.ret != null,
					"bodyless @:overload exports EFunction with expr == null");
			case _:
				require(false, "bodyless @:overload param must be EFunction");
		}

		// Re-export the rebuilt HxClassDecl and verify NO double-EBlock wrapping and preserved flags.
		final rebuiltClass = new HxClassDecl("Target", false, imported.functions, imported.fields, null, HxClassDecl.getMetadata(cls));
		final reExported = MacroBuildFieldsExport.exportClass(rebuiltClass, "Target.hx");
		requireEqual(reExported.length, 3, "re-exported 3 members");
		var reGreet:Null<Field> = null;
		for (field in reExported)
			if (field.name == "greet")
				reGreet = field;
		require(reGreet != null, "re-exported greet present");
		require(reGreet.access.indexOf(AOverride) >= 0
			&& reGreet.access.indexOf(APublic) >= 0, "re-exported greet keeps AOverride + APublic");
		switch reGreet.kind {
			case FFun(fn):
				require(fn.expr != null, "re-exported greet has body");
				switch fn.expr.expr {
					case EBlock(stmts):
						requireEqual(stmts.length, 4, "re-exported greet has 4 statements without double EBlock");
						switch stmts[0].expr {
							case EVars([v]):
								require(v.name == "last" && v.isStatic == true && v.isFinal == false, "round-tripped local static var keeps isStatic");
							case _:
								require(false, "re-exported stmt 0 must be EVars(last)");
						}
						switch stmts[1].expr {
							case EVars([v]):
								require(v.name == "step" && v.isFinal == true && v.isStatic == false, "round-tripped local final keeps isFinal");
							case _:
								require(false, "re-exported stmt 1 must be EVars(step)");
						}
					case _:
						require(false, "re-exported greet body must be EBlock");
				}
			case _:
				require(false, "re-exported greet must be FFun");
		}
	}

	static function testTypeMetadataRpcAndLocalClass():Void {
		MacroState.reset();
		final source = [
			"package demo;",
			"@:depends(Alpha, Beta)",
			"@:timeout(500)",
			"@:forward(new)",
			"@:tag(1)",
			"@:exotic(function() ???)",
			"final class Suite {",
			"	@:overload(function(a:Int):Void {})",
			"	public function run(a:String):Void {}",
			"}",
			"extern class ExternSuite {",
			"	@:overload(function(a:Float):Void {})",
			"	public function run(a:String):Void;",
			"}",
			"class Other {}"
		].join("\n");
		final module = new ResolvedModule("demo.Suite", "demo/Suite.hx", ParserStage.parse(source, "demo/Suite.hx"));
		final index = TyperIndex.buildHeaders([module]);
		index.publishResolvedModule(module);
		final suiteInfo = index.getByFullName("demo.Suite");
		require(suiteInfo != null, "demo.Suite indexed");
		final context = new TyperContext(index, "demo/Suite.hx", "demo.Suite", "demo", [], "demo.Suite");
		final overlay = new MacroTypeMetadataOverlay();
		final services = MacroContextHostServices.forCall("demo/Suite.hx", HxPos.unknown(), {
			context: context,
			loader: null,
			metadataOverlay: overlay
		});
		final callHost = (request:String) -> MacroContextHostServices.handle(services, request);
		final wire = new MacroTypeWire(callHost);

		// 1. Read local type -> TInst -> ClassType and verify metadata params & Context.getLocalClass shape.
		final localType = wire.getLocalType();
		final localClassRef:Null<Ref<ClassType>> = switch localType {
			case TInst(c, _): c;
			case _: null;
		};
		require(localClassRef != null, "localType resolves to TInst(ClassType)");
		final cls = localClassRef.get();
		requireEqual(cls.name, "Suite", "ClassType name");
		requireEqual(cls.pack.join("."), "demo", "ClassType pack");

		final depends = cls.meta.extract(":depends");
		requireEqual(depends.length, 1, "extract(:depends) returns 1 entry");
		requireEqual(depends[0].params.length, 2, ":depends keeps both argument expressions");
		switch [depends[0].params[0].expr, depends[0].params[1].expr] {
			case [EConst(CIdent("Alpha")), EConst(CIdent("Beta"))]:
			case _:
				require(false, ":depends params must be Alpha, Beta");
		}

		final timeouts = cls.meta.extract(":timeout");
		requireEqual(timeouts.length, 1, "extract(:timeout) returns 1 entry");
		requireEqual(timeouts[0].params.length, 1, ":timeout keeps 1 argument expression");
		switch timeouts[0].params[0].expr {
			case EConst(CInt("500", null)):
			case _:
				require(false, ":timeout param must be CInt(500)");
		}

		// Verify @:forward(new) parses cleanly and exotic unparseable metadata degrades to params: [] without aborting refGet.
		final forwards = cls.meta.extract(":forward");
		requireEqual(forwards.length, 1, "extract(:forward) returns 1 entry");
		requireEqual(forwards[0].params.length, 1, "@:forward(new) preserves keyword param");
		switch forwards[0].params[0].expr {
			case EConst(CIdent("new")):
			case _:
				require(false, "@:forward param must be CIdent(new)");
		}
		final exotics = cls.meta.extract(":exotic");
		requireEqual(exotics.length, 1, "exotic metadata degrades cleanly instead of aborting refGet");
		requireEqual(exotics[0].params.length, 0, "exotic metadata degrades to empty params");

		// Verify @:overload on method does not break cls.fields.get() and is excluded from field meta.
		final classFields = cls.fields.get();
		requireEqual(classFields.length, 1, "Suite has 1 instance method");
		requireEqual(classFields[0].name, "run", "method name is run");
		require(!classFields[0].meta.has(":overload"), "@:overload omitted from ClassField.meta");
		// Verify bodyless extern @:overload succeeds in MacroBuildFieldsExport and indexed extern @:overload succeeds in MacroTypeServices!
		final externBodylessParsed = ParserStage.parse([
			"extern class ExternBodyless {",
			"	@:overload(function(a:Float):Void)",
			"	public function run(a:String):Void;",
			"}"
		].join("\n"), "ExternBodyless.hx");
		final externExported = MacroBuildFieldsExport.exportClass(HxModuleDecl.getMainClass(externBodylessParsed.getDecl()), "ExternBodyless.hx");
		requireEqual(externExported.length, 1, "ExternBodyless exports 1 method without throwing on bodyless @:overload");
		final externType = wire.getType("demo.Suite.ExternSuite");
		switch externType {
			case TInst(extRef, _):
				final extFields = extRef.get().fields.get();
				requireEqual(extFields.length, 1, "ExternSuite ClassType.fields succeeds on extern @:overload");
				require(!extFields[0].meta.has(":overload"), "ExternSuite ClassField omits :overload");
			case _:
				require(false, "ExternSuite must resolve to TInst");
		}
		// Field metadata handle is read-only (-1): mutating fails cleanly.
		expectThrow("field meta.add read-only", () -> classFields[0].meta.add(":x", [], cls.pos), "unsupported");
		expectThrow("field meta.remove read-only", () -> classFields[0].meta.remove(":x"), "unsupported");

		// 2. cls.meta.add + immediate local visibility + host overlay visibility + cls.meta.remove + re-add.
		require(!cls.meta.has(":utestProcessed"), "initially lacks :utestProcessed");
		cls.meta.add(":utestProcessed", [], cls.pos);
		require(cls.meta.has(":utestProcessed"), "local cls.meta reflects add immediately");

		cls.meta.remove(":timeout");
		require(!cls.meta.has(":timeout"), "local cls.meta reflects remove immediately");
		cls.meta.add(":timeout", [{expr: EConst(CInt("999", null)), pos: cls.pos}], cls.pos);
		requireEqual(cls.meta.extract(":timeout").length, 1, "re-added :timeout present locally");

		// Verify newest-first prepend order matching upstream Haxe 4.3.7 (`extract(name)[0]` is newest).
		cls.meta.add(":tag", [{expr: EConst(CInt("2", null)), pos: cls.pos}], cls.pos);
		cls.meta.add(":tag", [{expr: EConst(CInt("3", null)), pos: cls.pos}], cls.pos);
		final localTags = cls.meta.extract(":tag");
		requireEqual(localTags.length, 3, "local :tag has 3 entries");
		switch [localTags[0].params[0].expr, localTags[1].params[0].expr, localTags[2].params[0].expr] {
			case [EConst(CInt("3", null)), EConst(CInt("2", null)), EConst(CInt("1", null))]:
			case _:
				require(false, "local meta.add must prepend newest-first [3, 2, 1]");
		}

		// Verify caller params array is copied so post-call mutation cannot desync local vs host state.
		final callerParams:Array<Expr> = [{expr: EConst(CInt("77", null)), pos: cls.pos}];
		cls.meta.add(":isolated", callerParams, cls.pos);
		callerParams.push({expr: EConst(CInt("88", null)), pos: cls.pos});
		requireEqual(cls.meta.extract(":isolated")[0].params.length, 1, "meta.add copies caller params array");

		// Verify unformattable metadata params fail fast with UNSUPPORTED without mutating local or host state.
		expectThrow("unformattable meta.add param fails fast", () -> {
			cls.meta.add(":badParam", [
				{
					expr: EWhile({expr: EConst(CIdent("true")), pos: cls.pos}, {expr: EBlock([]), pos: cls.pos}, true),
					pos: cls.pos
				}
			], cls.pos);
		}, "unsupported");
		require(!cls.meta.has(":badParam"), "failed meta.add must not mutate local metadata");

		// Re-query from host in a fresh call sharing the same MacroTypeMetadataOverlay!
		final secondServices = MacroContextHostServices.forCall("demo/Suite.hx", HxPos.unknown(), {
			context: context,
			loader: null,
			metadataOverlay: overlay
		});
		final secondHost = (request:String) -> MacroContextHostServices.handle(secondServices, request);
		final secondWire = new MacroTypeWire(secondHost);
		final secondLocal = secondWire.getLocalType();
		final secondCls = switch secondLocal {
			case TInst(c, _): c.get();
			case _: throw "expected TInst on second call";
		};
		require(secondCls.meta.has(":utestProcessed"), "second call sees :utestProcessed via shared overlay");
		require(!secondCls.meta.has(":badParam"), "failed meta.add must not mutate host overlay");
		final updatedTimeouts = secondCls.meta.extract(":timeout");
		requireEqual(updatedTimeouts.length, 1, "second call sees replacement :timeout");
		switch updatedTimeouts[0].params[0].expr {
			case EConst(CInt("999", null)):
			case _:
				require(false, "second call :timeout must be 999");
		}
		final hostTags = secondCls.meta.extract(":tag");
		requireEqual(hostTags.length, 3, "second call sees all 3 :tag entries");
		switch [hostTags[0].params[0].expr, hostTags[1].params[0].expr, hostTags[2].params[0].expr] {
			case [EConst(CInt("3", null)), EConst(CInt("2", null)), EConst(CInt("1", null))]:
			case _:
				require(false, "host overlay applyToMetadata must prepend newest-first [3, 2, 1]");
		}

		// Verify MacroTypeServices.getEffectiveRawMetadata preserves non-@ markers ("final") and prepends newest-first.
		final originalRaw = HxClassDecl.getMetadata(HxModuleDecl.getMainClass(ResolvedModule.getParsed(module).getDecl()));
		final effectiveRaw = secondServices.types.getEffectiveRawMetadata("demo.Suite", originalRaw);
		require(effectiveRaw.indexOf("final") >= 0, "effectiveRaw keeps non-@ `final` marker: " + effectiveRaw.join(","));
		require(effectiveRaw.indexOf("@:utestProcessed") >= 0, "effectiveRaw includes added @:utestProcessed");
		require(effectiveRaw.indexOf("@:timeout(500)") < 0, "effectiveRaw removed @:timeout(500)");
		require(effectiveRaw.indexOf("@:timeout(999)") >= 0, "effectiveRaw includes replacement @:timeout(999)");
		require(effectiveRaw.indexOf("@:tag(3)") < effectiveRaw.indexOf("@:tag(2)")
			&& effectiveRaw.indexOf("@:tag(2)") < effectiveRaw.indexOf("@:tag(1)"),
			"effectiveRaw preserves newest-first order for @:tag: " + effectiveRaw.join(","));

		// Verify direct MacroTypeServices.metaAdd/metaRemove catch String locally and return INVALID (self-contained).
		final emptyNameReq = MacroContextWire.requestTypeMetaAdd(0, "", [], cls.pos);
		final emptyNameReader = new MacroSyntaxWireReader(MacroContextWire.VERSION, emptyNameReq, "C");
		requireEqual(emptyNameReader.string(), MacroContextWire.TYPE_META_ADD, "op tag");
		final directAddFailure = MacroContextWire.failureOf(secondServices.types.metaAdd(emptyNameReader));
		require(directAddFailure.failed
			&& directAddFailure.kind == MacroContextWire.INVALID, "direct metaAdd with empty name returns INVALID");
		final badRemoveReq = MacroContextWire.requestTypeMetaRemove(99999, ":missing");
		final badRemoveReader = new MacroSyntaxWireReader(MacroContextWire.VERSION, badRemoveReq, "C");
		requireEqual(badRemoveReader.string(), MacroContextWire.TYPE_META_REMOVE, "op tag");
		final directRemoveFailure = MacroContextWire.failureOf(secondServices.types.metaRemove(badRemoveReader));
		require(directRemoveFailure.failed
			&& directRemoveFailure.kind == MacroContextWire.INVALID, "direct metaRemove with invalid handle returns INVALID");

		// Verify MacroTypeWire.resetRefs() prevents handle-0 Ref cache collisions after MacroTypeHandles.reset().
		MacroTypeHandles.reset();
		var activeHost:String->String = null;
		final persistentWire = new MacroTypeWire(req -> activeHost(req));
		final suiteServices = MacroContextHostServices.forCall("demo/Suite.hx", HxPos.unknown(), {
			context: context,
			loader: null
		});
		activeHost = req -> MacroContextHostServices.handle(suiteServices, req);
		final ref1 = switch persistentWire.getLocalType() {
			case TInst(c, _): c;
			case _: throw "expected TInst for Suite";
		};
		requireEqual(ref1.toString(), "demo.Suite", "handle 0 first resolves to demo.Suite");
		MacroTypeHandles.reset();
		persistentWire.resetRefs();
		final otherContext = new TyperContext(index, "demo/Suite.hx", "demo.Suite", "demo", [], "demo.Suite.Other");
		final otherServices = MacroContextHostServices.forCall("demo/Suite.hx", HxPos.unknown(), {
			context: otherContext,
			loader: null
		});
		activeHost = req -> MacroContextHostServices.handle(otherServices, req);
		final ref2 = switch persistentWire.getLocalType() {
			case TInst(c, _): c;
			case _: throw "expected TInst for Other";
		};
		requireEqual(ref2.toString(), "demo.Other", "after resetRefs(), recycled handle 0 resolves to demo.Other");
		requireEqual(ref2.get().name, "Other", "recycled handle 0 fetches Other record");
		require(ref1 != ref2, "resetRefs() produces distinct Ref instances across rounds");

		// 3. Stale handle from an earlier call must fail as INVALID when sent to a new call!
		final thirdServices = MacroContextHostServices.forCall("demo/Suite.hx", HxPos.unknown(), {
			context: context,
			loader: null,
			metadataOverlay: overlay
		});
		final thirdHost = (request:String) -> MacroContextHostServices.handle(thirdServices, request);
		final staleResponse = thirdHost(MacroContextWire.requestTypeMetaAdd(0, ":stale", [], cls.pos));
		final staleFailure = MacroContextWire.failureOf(staleResponse);
		require(staleFailure.failed
			&& staleFailure.kind == MacroContextWire.INVALID, "stale handle TYPE_META_ADD rejected as INVALID: " + staleResponse);
		final unknownResponse = thirdHost(MacroContextWire.requestTypeMetaRemove(99999, ":missing"));
		final unknownFailure = MacroContextWire.failureOf(unknownResponse);
		require(unknownFailure.failed && unknownFailure.kind == MacroContextWire.INVALID,
			"unknown handle TYPE_META_REMOVE rejected as INVALID: " + unknownResponse);

		// 4. Non-class localType (e.g. TAbstract / null) yields null from Context.getLocalClass logic.
		final nullContext = new TyperContext(index, "demo/Suite.hx", "demo.Suite", "demo", [], "");
		final nullServices = MacroContextHostServices.forCall("demo/Suite.hx", HxPos.unknown(), {
			context: nullContext,
			loader: null
		});
		final nullHost = (request:String) -> MacroContextHostServices.handle(nullServices, request);
		final absentLocal = new MacroTypeWire(nullHost).getLocalType();
		require(absentLocal == null, "null currentClass yields absent localType");
	}
}
