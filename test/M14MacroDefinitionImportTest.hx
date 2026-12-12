import haxe.macro.Expr;
import hxhx.Stage1Compiler.Stage1Args;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroDefinitionImport;
import hxhx.macro.MacroDefinitionImport.MacroDefinitionError;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroSyntaxWire;

/**
	End-to-end verification of `TDField` and `TDAbstract` (plus type/function parameters) in
	`MacroDefinitionImport` and `MacroSyntaxWire`.

	Why
	- Upstream Haxe unit macros such as `TestModuleStaticsMacro` (`TDField` in `defineModule` and
	  `defineType`) and `Issue5207Macro` (generic constrained `TDClass` method + generic constrained
	  3-arg `TDAbstract`) define modules at macro time.
	- This test verifies three layers together without requiring a Stage0 rebuild:
	  1. `MacroSyntaxWireWriter` / `MacroSyntaxWireReader` round-trip fidelity for `TDField` and
		 `TDAbstract` (flags, `from`/`to` arrays, 3-arg `TDAbstract`, access lists, null guards).
	  2. Imported `HxModuleDecl` / `HxClassDecl` / `HxFunctionDecl` / `HxFieldDecl` shapes through
		 `MacroContextWire` + `MacroContextHostServices`.
	  3. Strict `TyperIndex` + `TyperStage` typing of the defined modules and caller code, plus
		 negative checks for private visibility, constraint failures, unsupported kinds, and
		 malformed definitions.
**/
class M14MacroDefinitionImportTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function failureOf(action:() -> Void):Null<String> {
		try {
			action();
			return null;
		} catch (error:MacroDefinitionError) {
			return error.kind + ": " + error.message;
		} catch (error:TyperError) {
			return error.message;
		} catch (error:String) {
			return error;
		}
	}

	static function pos(file:String = "src/TestMacro.hx"):Position
		return {file: file, min: 0, max: 0};

	static function defineViaWire(request:String):Array<ResolvedModule> {
		MacroState.clearDefinedModules();
		final services = MacroContextHostServices.forCall("src/TestMacro.hx", null);
		MacroContextWire.readUnit(MacroContextHostServices.handle(services, request));
		return MacroState.drainDefinedModules();
	}

	static function defineFailureViaWire(request:String):Null<String> {
		MacroState.clearDefinedModules();
		final services = MacroContextHostServices.forCall("src/TestMacro.hx", null);
		return failureOf(() -> MacroContextWire.readUnit(MacroContextHostServices.handle(services, request)));
	}

	static function roundTripTypeDef(definition:TypeDefinition):TypeDefinition {
		final writer = new MacroSyntaxWireWriter(MacroSyntaxWire.VERSION, "T");
		writer.typeDefinition(definition);
		final payload = writer.toString();
		final reader = new MacroSyntaxWireReader(MacroSyntaxWire.VERSION, payload, "T");
		final decoded = reader.typeDefinition();
		reader.finish();
		final rewriter = new MacroSyntaxWireWriter(MacroSyntaxWire.VERSION, "T");
		rewriter.typeDefinition(decoded);
		require(rewriter.toString() == payload, "wire round-trip payload drifted for `" + definition.name + "`");
		return decoded;
	}

	static function typeAllWithCaller(definedModules:Array<ResolvedModule>, callerSource:String):{
		index:TyperIndex,
		callerTyped:TypedModule
	} {
		final callerPath = "<caller>/Main.hx";
		final callerModule = new ResolvedModule("Main", callerPath, ParserStage.parse(callerSource, callerPath));
		final allModules = definedModules.concat([callerModule]);
		final arguments = Stage1Args.parse(["-main", "Main"], true);
		final standardRoot = haxe.io.Path.removeTrailingSlashes(Stage1Args.getStandardLibraryRoot(arguments));
		final classPaths = [standardRoot + "/eval/_std", standardRoot];
		final defines = new haxe.ds.StringMap<String>();
		for (flag in ["eval", "interp", "sys", "haxe4"])
			defines.set(flag, "1");
		final index = TyperIndex.buildHeaders(allModules);
		final loader = new ModuleLoader(classPaths, defines, index);
		loader.markResolvedAlready(allModules);
		for (module in definedModules)
			TyperStage.typeResolvedModule(module, index, loader, true);
		final callerTyped = TyperStage.typeResolvedModule(callerModule, index, loader, true);
		return {index: index, callerTyped: callerTyped};
	}

	static function testWireRoundTrip():Void {
		final p = pos();

		// TDField: FVar, FFun (with params/constraints), FProp, omitted access, explicit access, null pack/fields.
		final fieldVar:TypeDefinition = {
			pack: ["mstatics"],
			name: "v1",
			pos: p,
			kind: TDField(FVar(macro :Int, macro 7)),
			fields: []
		};
		switch roundTripTypeDef(fieldVar).kind {
			case TDField(FVar(TPath(path), expr), null):
				require(path.name == "Int" && expr != null, "TDField FVar decoded shape");
			case other:
				throw "unexpected TDField FVar decode: " + Std.string(other);
		}

		final fieldFun:TypeDefinition = {
			pack: ["mstatics"],
			name: "fn1",
			pos: p,
			kind: TDField(FFun({
				params: [{name: "T", constraints: [macro :{a:Int}]}],
				args: [{name: "v", type: macro :T}],
				ret: macro :Int,
				expr: macro return v.a
			}), [APrivate, AInline, AStatic]),
			fields: []
		};
		switch roundTripTypeDef(fieldFun).kind {
			case TDField(FFun(fn), access):
				require(fn.params != null && fn.params.length == 1 && fn.params[0].name == "T", "TDField FFun params");
				require(access != null && access.length == 3, "TDField FFun access length");
			case other:
				throw "unexpected TDField FFun decode: " + Std.string(other);
		}

		final fieldProp:TypeDefinition = {
			pack: null,
			name: "p1",
			pos: p,
			kind: TDField(FProp("get", "set", macro :String, macro "hi"), [APublic, AFinal]),
			fields: null
		};
		final decodedProp = roundTripTypeDef(fieldProp);
		require(decodedProp.pack.length == 0 && decodedProp.fields.length == 0, "null pack/fields normalize to empty arrays");
		switch decodedProp.kind {
			case TDField(FProp("get", "set", TPath(path), expr), access):
				require(path.name == "String" && expr != null && access != null && access.length == 2, "TDField FProp decode");
			case other:
				throw "unexpected TDField FProp decode: " + Std.string(other);
		}

		// TDAbstract: 3-arg Haxe form (flags skipped -> null, from = [T], to = []).
		final absThreeArg:TypeDefinition = {
			pack: ["abs"],
			name: "ThreeArg",
			pos: p,
			params: [{name: "T", constraints: [macro :{a:Int}]}],
			kind: TDAbstract(macro :{}, [macro :T], []),
			fields: []
		};
		switch roundTripTypeDef(absThreeArg).kind {
			case TDAbstract(TAnonymous(anonFields), null, from, to):
				require(anonFields.length == 0 && from != null && from.length == 1 && to != null && to.length == 0, "3-arg TDAbstract round-trip");
			case other:
				throw "unexpected 3-arg TDAbstract decode: " + Std.string(other);
		}

		// TDAbstract: all AbstractFlag constructors + from/to arrays + null tthis.
		final absFull:TypeDefinition = {
			pack: ["abs"],
			name: "FullAbs",
			pos: p,
			kind: TDAbstract(macro :Int, [AbEnum, AbFrom(macro :Int), AbTo(macro :Float)], [macro :String], [macro :Bool]),
			fields: []
		};
		switch roundTripTypeDef(absFull).kind {
			case TDAbstract(TPath(path), flags, from, to):
				require(path.name == "Int" && flags != null && flags.length == 3 && from != null && from.length == 1 && to != null && to.length == 1,
					"4-arg TDAbstract with flags/from/to round-trip");
				require(flags[0].match(AbEnum) && flags[1].match(AbFrom(_)) && flags[2].match(AbTo(_)), "AbstractFlag order preserved");
			case other:
				throw "unexpected 4-arg TDAbstract decode: " + Std.string(other);
		}

		final absCore:TypeDefinition = {
			pack: ["abs"],
			name: "CoreAbs",
			pos: p,
			meta: [{name: ":coreType", params: [], pos: p}],
			isExtern: true,
			kind: TDAbstract(null),
			fields: []
		};
		switch roundTripTypeDef(absCore).kind {
			case TDAbstract(null, null, null, null):
			case other:
				throw "unexpected coreType TDAbstract decode: " + Std.string(other);
		}

		// Negative wire guards: null kind / fieldType / flag / access fail cleanly with wire prefix.
		final nullKindErr = failureOf(() -> {
			final writer = new MacroSyntaxWireWriter(MacroSyntaxWire.VERSION, "T");
			writer.typeDefinition({
				pack: [],
				name: "Bad",
				pos: p,
				kind: null,
				fields: []
			});
		});
		require(nullKindErr != null && StringTools.startsWith(nullKindErr, "macro syntax wire:"), "null kind wire error: " + nullKindErr);

		final nullFlagErr = failureOf(() -> {
			final writer = new MacroSyntaxWireWriter(MacroSyntaxWire.VERSION, "T");
			writer.typeDefinition({
				pack: [],
				name: "Bad",
				pos: p,
				kind: TDAbstract(macro :Int, [null]),
				fields: []
			});
		});
		require(nullFlagErr != null && StringTools.startsWith(nullFlagErr, "macro syntax wire:"), "null flag wire error: " + nullFlagErr);

		final nullFieldTypeErr = failureOf(() -> {
			final writer = new MacroSyntaxWireWriter(MacroSyntaxWire.VERSION, "T");
			writer.typeDefinition({
				pack: [],
				name: "Bad",
				pos: p,
				kind: TDField(null, null),
				fields: []
			});
		});
		require(nullFieldTypeErr != null
			&& StringTools.startsWith(nullFieldTypeErr, "macro syntax wire:"), "null fieldType wire error: " + nullFieldTypeErr);

		final nullAccessErr = failureOf(() -> {
			final writer = new MacroSyntaxWireWriter(MacroSyntaxWire.VERSION, "T");
			writer.typeDefinition({
				pack: [],
				name: "Bad",
				pos: p,
				kind: TDField(FVar(macro :Int, null), [null]),
				fields: []
			});
		});
		require(nullAccessErr != null
			&& StringTools.startsWith(nullAccessErr, "macro syntax wire:"), "null access wire error: " + nullAccessErr);
	}

	static function testModuleFieldsImportAndTyping():Void {
		final p = pos();

		// 1. TestModuleStaticsMacro exact defineModule + defineType shape.
		final funcsModules = defineViaWire(MacroContextWire.requestDefineModule("mstatics.Funcs", [
			{
				pos: p,
				name: "funcA",
				kind: TDField(FFun({ret: macro :Int, args: [], expr: macro return 42})),
				pack: ["mstatics"],
				fields: []
			},
			{
				pos: p,
				name: "funcB",
				kind: TDField(FFun({ret: macro :Int, args: [], expr: macro return 43})),
				pack: ["mstatics"],
				fields: []
			}
		], null, null));
		require(funcsModules.length == 1 && ResolvedModule.getModulePath(funcsModules[0]) == "mstatics.Funcs", "mstatics.Funcs defined");
		final funcsDecl = ResolvedModule.getParsed(funcsModules[0]).getDecl();
		final funcsMain = HxModuleDecl.getMainClass(funcsDecl);
		require(HxModuleDecl.getPackagePath(funcsDecl) == "mstatics" && HxClassDecl.getName(funcsMain) == "Funcs", "Funcs holder class");
		final funcsMethods = HxClassDecl.getFunctions(funcsMain);
		require(funcsMethods.length == 2, "Funcs method count");
		for (fn in funcsMethods) {
			require(HxFunctionDecl.getVisibility(fn) == HxVisibility.Public, "TDField defaults to public: " + HxFunctionDecl.getName(fn));
			require(HxFunctionDecl.getIsStatic(fn) && HxFunctionDecl.getIsModuleLevel(fn), "TDField fn is static module-level");
		}

		final funcCModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["mstatics"],
			name: "FuncC",
			kind: TDField(FFun({ret: macro :Int, args: [], expr: macro return 44})),
			fields: []
		}, null));
		require(funcCModules.length == 1 && ResolvedModule.getModulePath(funcCModules[0]) == "mstatics.FuncC", "mstatics.FuncC defined");
		final funcCMain = HxModuleDecl.getMainClass(ResolvedModule.getParsed(funcCModules[0]).getDecl());
		require(HxClassDecl.getName(funcCMain) == "FuncC"
			&& HxClassDecl.getFunctions(funcCMain).length == 1
			&& HxFunctionDecl.getName(HxClassDecl.getFunctions(funcCMain)[0]) == "FuncC",
			"FuncC holder has module-level FuncC");

		// 2. Full TDField matrix: FVar, FFun (generic, private, inline, main), FProp, ignored TypeDefinition.fields/params.
		final allFieldsModules = defineViaWire(MacroContextWire.requestDefineModule("mstatics.AllFields", [
			{
				pos: p,
				pack: ["mstatics"],
				name: "varDefault",
				params: [{name: "IgnoredParam"}],
				kind: TDField(FVar(macro :Int, macro 20)),
				fields: [{name: "ignored", kind: FVar(macro :Int, null), pos: p}]
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "finalInline",
				kind: TDField(FVar(macro :Int, macro 21), [AInline, AFinal, AStatic]),
				fields: []
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "privVar",
				kind: TDField(FVar(macro :Int, macro 22), [APrivate]),
				fields: []
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "propVal",
				meta: [{name: ":isVar", params: [], pos: p}],
				kind: TDField(FProp("get", "set", macro :Int, macro 30), [APublic]),
				fields: []
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "get_propVal",
				kind: TDField(FFun({args: [], ret: macro :Int, expr: macro return propVal + 1})),
				fields: []
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "set_propVal",
				kind: TDField(FFun({args: [{name: "v", type: macro :Int}], ret: macro :Int, expr: macro return propVal = v})),
				fields: []
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "fnPrivate",
				kind: TDField(FFun({args: [], ret: macro :Int, expr: macro return privVar}), [APrivate]),
				fields: []
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "callPriv",
				kind: TDField(FFun({args: [], ret: macro :Int, expr: macro return fnPrivate()})),
				fields: []
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "fnGeneric",
				kind: TDField(FFun({
					params: [{name: "T", constraints: [macro :{a:Int}]}],
					args: [{name: "v", type: macro :T}],
					ret: macro :Int,
					expr: macro return v.a
				})),
				fields: []
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "main",
				kind: TDField(FFun({args: [], ret: macro :Void, expr: macro {}})),
				fields: []
			}
		], null, null));
		final allDecl = ResolvedModule.getParsed(allFieldsModules[0]).getDecl();
		require(HxModuleDecl.getHasToplevelMain(allDecl), "TDField main sets hasToplevelMain");
		final allHolder = HxModuleDecl.getMainClass(allDecl);
		require(HxClassDecl.getHasStaticMain(allHolder), "TDField main sets hasStaticMain on holder");
		var sawFinalInline = false;
		var sawProp = false;
		for (field in HxClassDecl.getFields(allHolder)) {
			if (HxFieldDecl.getName(field) == "finalInline") {
				sawFinalInline = HxFieldDecl.getIsFinal(field)
					&& HxFieldDecl.getIsStatic(field)
					&& HxFieldDecl.getVisibility(field) == HxVisibility.Public
					&& HxFieldDecl.getMetadata(field).indexOf("inline") >= 0;
			}
			if (HxFieldDecl.getName(field) == "propVal") {
				sawProp = HxFieldDecl.getPropertyGet(field) == "get"
					&& HxFieldDecl.getPropertySet(field) == "set"
					&& HxFieldDecl.getMetadata(field).indexOf("@:isVar") >= 0;
			}
		}
		require(sawFinalInline, "finalInline TDField flags");
		require(sawProp, "propVal TDField FProp accessors and @:isVar");

		// 3. Mixed modules: helper class + TDField (separate holder), primary class + TDField (merged), abstract + TDField (merged).
		final mixedHelperModules = defineViaWire(MacroContextWire.requestDefineModule("mstatics.MixedHelper", [
			{
				pos: p,
				pack: ["mstatics"],
				name: "Helper",
				kind: TDClass(),
				fields: [
					{
						name: "clsFn",
						access: [APublic, AStatic],
						kind: FFun({args: [], ret: macro :Int, expr: macro return 1}),
						pos: p
					}
				]
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "modFn",
				kind: TDField(FFun({args: [], ret: macro :Int, expr: macro return 2})),
				fields: []
			}
		], null, null));
		final mixedHelperDecl = ResolvedModule.getParsed(mixedHelperModules[0]).getDecl();
		require(HxModuleDecl.getClasses(mixedHelperDecl).length == 2, "MixedHelper has both Helper and MixedHelper holder");
		require(HxClassDecl.getName(HxModuleDecl.getMainClass(mixedHelperDecl)) == "MixedHelper", "MixedHelper holder is main class");
		for (cls in HxModuleDecl.getClasses(mixedHelperDecl)) {
			if (HxClassDecl.getName(cls) == "Helper")
				require(HxClassDecl.getFunctions(cls).length == 1 && HxFunctionDecl.getName(HxClassDecl.getFunctions(cls)[0]) == "clsFn",
					"Helper must not absorb module TDField");
		}

		final mixedSameModules = defineViaWire(MacroContextWire.requestDefineModule("mstatics.MixedSame", [
			{
				pos: p,
				pack: ["mstatics"],
				name: "MixedSame",
				kind: TDClass(),
				fields: [
					{
						name: "classFn",
						access: [APublic, AStatic],
						kind: FFun({args: [], ret: macro :Int, expr: macro return 10}),
						pos: p
					}
				]
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "modFn",
				kind: TDField(FFun({args: [], ret: macro :Int, expr: macro return 20}), [ADynamic]),
				fields: []
			}
		], null, null));
		final mixedSameMain = HxModuleDecl.getMainClass(ResolvedModule.getParsed(mixedSameModules[0]).getDecl());
		var sawClassFnNotModule = false;
		var sawModFnModuleDynamic = false;
		for (fn in HxClassDecl.getFunctions(mixedSameMain)) {
			if (HxFunctionDecl.getName(fn) == "classFn")
				sawClassFnNotModule = !HxFunctionDecl.getIsModuleLevel(fn);
			if (HxFunctionDecl.getName(fn) == "modFn")
				sawModFnModuleDynamic = HxFunctionDecl.getIsModuleLevel(fn) && HxFunctionDecl.getMetadata(fn).indexOf("dynamic") >= 0;
		}
		require(sawClassFnNotModule && sawModFnModuleDynamic, "MixedSame distinguishes class static from module-level dynamic TDField");

		final mixedAbsModules = defineViaWire(MacroContextWire.requestDefineModule("mstatics.MixedAbs", [
			{
				pos: p,
				pack: ["mstatics"],
				name: "MixedAbs",
				kind: TDAbstract(macro :Int, [AbFrom(macro :Int), AbTo(macro :Int)]),
				fields: [
					{
						name: "absFn",
						access: [APublic, AStatic],
						kind: FFun({args: [], ret: macro :Int, expr: macro return 100}),
						pos: p
					}
				]
			},
			{
				pos: p,
				pack: ["mstatics"],
				name: "modFn",
				kind: TDField(FFun({args: [], ret: macro :Int, expr: macro return 200})),
				fields: []
			}
		], null, null));

		// 4. Strict TyperStage check across all TDField modules and caller code.
		final defined = [
			funcsModules[0],
			funcCModules[0],
			allFieldsModules[0],
			mixedHelperModules[0],
			mixedSameModules[0],
			mixedAbsModules[0]
		];
		final callerSource = "import mstatics.Funcs;\n"
			+ "import mstatics.MixedHelper;\n"
			+ "import mstatics.MixedSame;\n"
			+ "import mstatics.MixedAbs;\n"
			+ "class Main {\n"
			+ "\tstatic function main():Void {\n"
			+ "\t\tfinal a:Int = mstatics.Funcs.funcA();\n"
			+ "\t\tfinal b:Int = mstatics.Funcs.funcB();\n"
			+ "\t\tfinal impA:Int = funcA();\n"
			+ "\t\tfinal c:Int = mstatics.FuncC.FuncC();\n"
			+ "\t\tfinal v:Int = mstatics.AllFields.varDefault + mstatics.AllFields.finalInline;\n"
			+ "\t\tmstatics.AllFields.propVal = v;\n"
			+ "\t\tfinal pVal:Int = mstatics.AllFields.propVal;\n"
			+ "\t\tfinal privViaPub:Int = mstatics.AllFields.callPriv();\n"
			+ "\t\tfinal gen:Int = mstatics.AllFields.fnGeneric({a: 7});\n"
			+ "\t\tfinal mh:Int = mstatics.MixedHelper.modFn() + modFn() + Helper.clsFn();\n"
			+ "\t\tfinal ms:Int = mstatics.MixedSame.classFn() + mstatics.MixedSame.modFn();\n"
			+ "\t\tfinal ma:Int = mstatics.MixedAbs.absFn() + mstatics.MixedAbs.modFn();\n"
			+ "\t\tfinal sum:Int = a + b + impA + c + pVal + privViaPub + gen + mh + ms + ma;\n"
			+ "\t}\n"
			+ "}\n";
		final typedAll = typeAllWithCaller(defined, callerSource);
		final allFieldsInfo = typedAll.index.getByFullName("mstatics.AllFields");
		require(allFieldsInfo != null, "mstatics.AllFields indexed");
		final privFnSig = allFieldsInfo.staticMethodCandidates("fnPrivate");
		require(privFnSig.length == 1
			&& !allFieldsInfo.declarationForSignature(privFnSig[0]).getIsPublic(), "fnPrivate indexed as private declaration");
		require(!allFieldsInfo.fieldInfo("privVar").getIsPublic(), "privVar indexed as private field");

		// Negative typing checks for TDField: private module function/var cannot be statically imported,
		// generic constraint is enforced, and module fields do not leak onto unrelated Helper class.
		final privFnImportFailure = failureOf(() -> typeAllWithCaller(defined,
			"import mstatics.AllFields.fnPrivate;\nclass Main { static function main():Void {} }"));
		require(privFnImportFailure != null, "private TDField function must be rejected by static import");

		final privVarImportFailure = failureOf(() -> typeAllWithCaller(defined,
			"import mstatics.AllFields.privVar;\nclass Main { static function main():Void {} }"));
		require(privVarImportFailure != null, "private TDField var must be rejected by static import");

		final pubFnImportOk = typeAllWithCaller(defined, "import mstatics.Funcs.funcA;\nclass Main { static function main():Void { final x:Int = funcA(); } }");
		require(pubFnImportOk.callerTyped != null, "public TDField function must be accepted by static import");

		final constraintFailure = failureOf(() -> typeAllWithCaller(defined,
			"class Main { static function main():Void { mstatics.AllFields.fnGeneric({b: \"\"}); } }"));
		require(constraintFailure != null, "TDField generic constraint failure must be rejected");

		final helperInfo = typedAll.index.getByFullName("mstatics.MixedHelper.Helper");
		require(helperInfo != null
			&& helperInfo.staticMethodCandidates("clsFn").length == 1
			&& helperInfo.staticMethodCandidates("modFn").length == 0,
			"Helper must index clsFn and not absorb module TDField modFn");
		final leakFailure = failureOf(() -> typeAllWithCaller(defined,
			"import mstatics.MixedHelper.Helper.modFn;\nclass Main { static function main():Void {} }"));
		require(leakFailure != null, "module TDField must not be statically importable from unrelated Helper class");
	}

	static function testAbstractImportAndTyping():Void {
		final p = pos();

		// 1. Ordinary abstract combining AbFrom/AbTo flags + from/to arrays + constructor + methods + @:from/@:to casts + property.
		final dualModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["abs"],
			name: "DualAbs",
			kind: TDAbstract(macro :Int, [AbFrom(macro :Int), AbTo(macro :Int)], [macro :Int], [macro :Float]),
			fields: [
				{
					name: "new",
					access: [APublic, AInline],
					kind: FFun({args: [{name: "v", type: macro :Int}], ret: null, expr: macro this = v}),
					pos: p
				},
				{
					name: "doubled",
					access: [APublic],
					kind: FFun({args: [], ret: macro :Int, expr: macro return this * 2}),
					pos: p
				},
				{
					name: "value",
					access: [APublic],
					kind: FProp("get", "never", macro :Int, null),
					pos: p
				},
				{
					name: "get_value",
					access: [APrivate, AInline],
					kind: FFun({args: [], ret: macro :Int, expr: macro return this}),
					pos: p
				},
				{
					name: "fromString",
					access: [APublic, AStatic],
					meta: [{name: ":from", params: [], pos: p}],
					kind: FFun({
						args: [{name: "s", type: macro :String}],
						ret: macro :abs.DualAbs,
						expr: macro return new abs.DualAbs(s.length)
					}),
					pos: p
				},
				{
					name: "toString",
					access: [APublic],
					meta: [{name: ":to", params: [], pos: p}],
					kind: FFun({args: [], ret: macro :String, expr: macro return "v=" + this}),
					pos: p
				}
			]
		}, null));

		// 2. Enum abstract via AbEnum flag (omitted + explicit Int values, private value, explicit static non-enum field, method).
		final colorModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["abs"],
			name: "ColorEnum",
			kind: TDAbstract(macro :Int, [AbEnum, AbTo(macro :Int)]),
			fields: [
				{name: "Red", kind: FVar(null, macro 1), pos: p},
				{name: "Green", kind: FVar(null, null), pos: p},
				{
					name: "Secret",
					access: [APrivate],
					kind: FVar(null, macro 9),
					pos: p
				},
				{
					name: "COUNT",
					access: [APublic, AStatic],
					kind: FVar(macro :Int, macro 3),
					pos: p
				},
				{
					name: "isRed",
					access: [APublic],
					kind: FFun({args: [], ret: macro :Bool, expr: macro return this == 1}),
					pos: p
				}
			]
		}, null));

		// 3. Enum abstract via legacy @:enum metadata with String underlying type (omitted + explicit values).
		final legacyModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["abs"],
			name: "LegacyEnum",
			meta: [{name: ":enum", params: [], pos: p}],
			kind: TDAbstract(macro :String, null, null, [macro :String]),
			fields: [
				{name: "Alpha", kind: FVar(null, null), pos: p},
				{name: "Beta", kind: FVar(null, macro "b"), pos: p}
			]
		}, null));

		// 4. @:coreType extern abstract with null underlying type.
		final coreModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["abs"],
			name: "CoreHandle",
			meta: [{name: ":coreType", params: [], pos: p}],
			isExtern: true,
			kind: TDAbstract(null),
			fields: []
		}, null));
		require(HxClassDecl.getIsExtern(HxModuleDecl.getMainClass(ResolvedModule.getParsed(coreModules[0]).getDecl())), "TDAbstract preserves isExtern");

		// 5. Generic abstract with `from T to T` + default type parameter (`Box<T = Int>`) and multi-constraint `TDAbstract`.
		final boxModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["abs"],
			name: "Box",
			params: [{name: "T", defaultType: macro :Int}],
			kind: TDAbstract(macro :T, [AbFrom(macro :T), AbTo(macro :T)]),
			fields: [
				{
					name: "new",
					access: [APublic, AInline],
					kind: FFun({args: [{name: "v", type: macro :T}], ret: null, expr: macro this = v}),
					pos: p
				}
			]
		}, null));

		final multiBoundModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["abs"],
			name: "MultiBound",
			params: [{name: "T", constraints: [macro :{a:Int}, macro :{b:String}]}],
			kind: TDAbstract(macro :T, [AbFrom(macro :T), AbTo(macro :T)]),
			fields: []
		}, null));

		// 6. Issue5207Macro exact shapes: class C with constrained generic static method + 3-arg TDAbstract A<T:{a:Int}>({}) from T.
		final issueClassModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: [],
			name: "C",
			kind: TDClass(),
			fields: [
				{
					name: "func",
					access: [APublic, AStatic],
					kind: FFun({
						params: [{name: "T", constraints: [macro :{a:Int}]}],
						args: [{name: "v", type: macro :T}],
						ret: null,
						expr: macro return v
					}),
					pos: p
				}
			]
		}, null));

		final issueAbstractModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: [],
			name: "A",
			params: [{name: "T", constraints: [macro :{a:Int}]}],
			kind: TDAbstract(macro :{}, [macro :T], []),
			fields: [
				{
					name: "func",
					access: [APublic, AStatic],
					kind: FFun({
						params: [{name: "T", constraints: [macro :{a:Int}]}],
						args: [{name: "v", type: macro :T}],
						ret: null,
						expr: macro return v
					}),
					pos: p
				}
			]
		}, null));

		final defined = [
			dualModules[0],
			colorModules[0],
			legacyModules[0],
			coreModules[0],
			boxModules[0],
			multiBoundModules[0],
			issueClassModules[0],
			issueAbstractModules[0]
		];

		final callerSource = "import abs.DualAbs;\n"
			+ "import abs.ColorEnum;\n"
			+ "import abs.LegacyEnum;\n"
			+ "import abs.CoreHandle;\n"
			+ "import abs.Box;\n"
			+ "import abs.MultiBound;\n"
			+ "class Main {\n"
			+ "\tstatic function acceptCore(h:CoreHandle):CoreHandle return h;\n"
			+ "\tstatic function main():Void {\n"
			+ "\t\tfinal d1:DualAbs = 5;\n"
			+ "\t\tfinal d2:DualAbs = \"hello\";\n"
			+ "\t\tfinal d3:DualAbs = new DualAbs(5);\n"
			+ "\t\tfinal f:Float = d1;\n"
			+ "\t\tfinal s:String = d2;\n"
			+ "\t\tfinal n:Int = d1.doubled() + d1.value + d3.doubled();\n"
			+ "\t\tfinal c1:Int = ColorEnum.Red;\n"
			+ "\t\tfinal c1Ctx:ColorEnum = Red;\n"
			+ "\t\tfinal c2:Int = ColorEnum.Green;\n"
			+ "\t\tfinal isR:Bool = ColorEnum.Red.isRed();\n"
			+ "\t\tfinal cnt:Int = ColorEnum.COUNT;\n"
			+ "\t\tfinal l1:String = LegacyEnum.Alpha;\n"
			+ "\t\tfinal l2:String = LegacyEnum.Beta;\n"
			+ "\t\tfinal b:Box<Int> = 12;\n"
			+ "\t\tfinal bDefault:Box = 13;\n"
			+ "\t\tfinal bOut:Int = b;\n"
			+ "\t\tfinal mb:MultiBound<{a:Int, b:String}> = {a: 1, b: \"ok\"};\n"
			+ "\t\tfinal okA:A<{a:Int}> = {a: 9};\n"
			+ "\t\tfinal r1 = C.func({a: 1});\n"
			+ "\t\tfinal r2 = A.func({a: 2});\n"
			+ "\t\tfinal checkInt:Int = r1.a + r2.a + n + c1 + c2 + cnt + bOut;\n"
			+ "\t}\n"
			+ "}\n";
		final typed = typeAllWithCaller(defined, callerSource);

		// Inspect TyAbstractInfo semantic facts produced by TyperIndex.
		final dualInfo = typed.index.getAbstractByFullName("abs.DualAbs");
		require(dualInfo != null, "abs.DualAbs indexed as TyAbstractInfo");
		require(dualInfo.getUnderlyingType().getSemanticKey() == "primitive:Int", "DualAbs underlying Int");
		require(dualInfo.getImplicitFromTypes().length == 2
			&& dualInfo.getImplicitToTypes().length == 2, "DualAbs preserves both flag and array conversions");

		final colorInfo = typed.index.getAbstractByFullName("abs.ColorEnum");
		require(colorInfo != null && colorInfo.getEnumDomain() != null, "ColorEnum indexed with enum domain");
		require(colorInfo.getEnumDomain().getMembers().length == 3, "ColorEnum has 3 enum members (COUNT excluded)");
		require(colorInfo.fieldInfo("Red").getConstant().getKind().match(IntValue(1)), "ColorEnum.Red == 1");
		require(colorInfo.fieldInfo("Green").getConstant().getKind().match(IntValue(2)), "ColorEnum.Green == 2 (auto-increment)");
		require(colorInfo.fieldInfo("Secret").getConstant().getKind().match(IntValue(9)) && !colorInfo.fieldInfo("Secret").getIsPublic(),
			"ColorEnum.Secret == 9 and private");
		require(!colorInfo.fieldInfo("COUNT").getConstant().isEnumValue(), "ColorEnum.COUNT is ordinary static field");

		final legacyInfo = typed.index.getAbstractByFullName("abs.LegacyEnum");
		require(legacyInfo != null && legacyInfo.getEnumDomain() != null, "LegacyEnum indexed with enum domain via @:enum");
		require(legacyInfo.fieldInfo("Alpha").getConstant().getKind().match(StringValue("Alpha")), "LegacyEnum.Alpha == \"Alpha\"");
		require(legacyInfo.fieldInfo("Beta").getConstant().getKind().match(StringValue("b")), "LegacyEnum.Beta == \"b\"");

		final coreInfo = typed.index.getAbstractByFullName("abs.CoreHandle");
		require(coreInfo != null && coreInfo.isCoreType(), "CoreHandle isCoreType");

		// Verify TyImplicitConversionPlan selects header conversions for DualAbs, Box<Int>, and Issue5207 A<{a:Int}>.
		final dualType = TyType.nominal(dualInfo.getIdentity(), []);
		require(TyImplicitConversionPlan.select(typed.index, dualType, TyType.fromHintText("Int")) != null, "Int -> DualAbs implicit from");
		require(TyImplicitConversionPlan.select(typed.index, TyType.fromHintText("Float"), dualType) != null, "DualAbs -> Float implicit to");
		final boxInfo = typed.index.getAbstractByFullName("abs.Box");
		final boxIntType = TyType.nominal(boxInfo.getIdentity(), [TyType.fromHintText("Int")]);
		require(TyImplicitConversionPlan.select(typed.index, boxIntType, TyType.fromHintText("Int")) != null, "Int -> Box<Int> implicit from");
		require(TyImplicitConversionPlan.select(typed.index, TyType.fromHintText("Int"), boxIntType) != null, "Box<Int> -> Int implicit to");

		final issueAbsInfo = typed.index.getAbstractByFullName("A");
		require(issueAbsInfo != null, "Issue5207 A indexed as TyAbstractInfo");
		require(issueAbsInfo.getUnderlyingType().getSemanticKey() == TyType.anonymous([], []).getSemanticKey(),
			"Issue5207 A underlying is empty anon {}: got " + issueAbsInfo.getUnderlyingType().getSemanticKey());
		require(issueAbsInfo.getTypeParameters().join(",") == "T", "Issue5207 A type param T");
		require(issueAbsInfo.getImplicitFromTypes().length == 1
			&& issueAbsInfo.getImplicitFromTypes()[0].isTypeParameter()
			&& issueAbsInfo.getImplicitToTypes().length == 0,
			"Issue5207 A has from T and empty to");
		final issueArgType = TyType.anonymous(["a"], [TyType.fromHintText("Int")]);
		final issueAbsApplied = TyType.nominal(issueAbsInfo.getIdentity(), [issueArgType]);
		require(TyImplicitConversionPlan.select(typed.index, issueAbsApplied, issueArgType) != null, "{a:Int} -> A<{a:Int}> implicit from");

		// Negative typing checks for Issue5207Macro constraints and private enum-abstract member.
		final issueClassConstraintErr = failureOf(() -> typeAllWithCaller(defined, "class Main { static function main():Void { C.func({b: \"\"}); } }"));
		require(issueClassConstraintErr != null, "Issue5207 C.func({b:\"\"}) must fail constraint check");

		final issueAbsMethodConstraintErr = failureOf(() -> typeAllWithCaller(defined, "class Main { static function main():Void { A.func({b: \"\"}); } }"));
		require(issueAbsMethodConstraintErr != null, "Issue5207 A.func({b:\"\"}) must fail constraint check");

		final issueAbsParamConstraintErr = failureOf(() -> typeAllWithCaller(defined,
			"class Main { static function main():Void { final bad:A<{b:String}> = {b: \"\"}; } }"));
		require(issueAbsParamConstraintErr != null, "Issue5207 A<{b:String}> must fail type parameter constraint check");

		final multiBoundErr = failureOf(() -> typeAllWithCaller(defined,
			"import abs.MultiBound;\nclass Main { static function main():Void { final bad:MultiBound<{a:Int}> = {a: 1}; } }"));
		require(multiBoundErr != null, "MultiBound<{a:Int}> must fail second constraint check");

		final privEnumImportErr = failureOf(() -> typeAllWithCaller(defined, "import abs.ColorEnum.Secret;\nclass Main { static function main():Void {} }"));
		require(privEnumImportErr != null, "private enum abstract value must be rejected by static import");

		final pubEnumImportOk = typeAllWithCaller(defined, "import abs.ColorEnum.Red;\nclass Main { static function main():Void { final x:Int = Red; } }");
		require(pubEnumImportOk.callerTyped != null, "public enum abstract value must be accepted by static import");

		// Abstract constructor missing `this = ...` must be rejected by TyperStage.
		final badCtorModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["abs"],
			name: "BadCtorAbs",
			kind: TDAbstract(macro :Int),
			fields: [
				{
					name: "new",
					access: [APublic],
					kind: FFun({args: [{name: "v", type: macro :Int}], ret: null, expr: macro {}}),
					pos: p
				}
			]
		}, null));
		final missingThisErr = failureOf(() -> typeAllWithCaller([badCtorModules[0]], "class Main { static function main():Void {} }"));
		require(missingThisErr != null && missingThisErr.indexOf("Missing this = value") >= 0,
			"abstract constructor without `this = ...` must fail typing: " + missingThisErr);
	}

	static function testRestParametersAndConstraintGrouping():Void {
		final p = pos();

		// haxe.Rest<T> on TDClass, TDAbstract, and TDField; optional `?optRest:haxe.Rest<Int>` stays non-rest.
		final restClassModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["restpkg"],
			name: "RestClass",
			kind: TDClass(),
			fields: [
				{
					name: "sum",
					access: [APublic, AStatic],
					kind: FFun({
						args: [{name: "nums", type: macro :haxe.Rest<Int>}],
						ret: macro :Int,
						expr: macro return nums.length
					}),
					pos: p
				},
				{
					name: "optRest",
					access: [APublic, AStatic],
					kind: FFun({
						args: [{name: "nums", opt: true, type: macro :haxe.Rest<Int>}],
						ret: macro :Int,
						expr: macro return nums == null ? 0 : nums.length
					}),
					pos: p
				}
			]
		}, null));
		final restClassFns = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ResolvedModule.getParsed(restClassModules[0]).getDecl()));
		for (fn in restClassFns) {
			final arg = HxFunctionDecl.getArgs(fn)[0];
			if (HxFunctionDecl.getName(fn) == "sum") {
				require(HxFunctionArg.getIsRest(arg)
					&& HxFunctionArg.getIsOptional(arg)
					&& HxFunctionArg.getTypeHint(arg) == "haxe.Rest<Int>",
					"TDClass rest parameter shape");
			} else if (HxFunctionDecl.getName(fn) == "optRest") {
				require(!HxFunctionArg.getIsRest(arg)
					&& HxFunctionArg.getIsOptional(arg)
					&& HxFunctionArg.getTypeHint(arg) == "haxe.Rest<Int>",
					"optional haxe.Rest<Int> parameter must remain non-rest");
			}
		}

		final restAbsModules = defineViaWire(MacroContextWire.requestDefineType({
			pos: p,
			pack: ["restpkg"],
			name: "RestAbs",
			kind: TDAbstract(macro :Int, [AbFrom(macro :Int), AbTo(macro :Int)]),
			fields: [
				{
					name: "addCount",
					access: [APublic],
					kind: FFun({
						args: [{name: "nums", type: macro :haxe.Rest<Int>}],
						ret: macro :Int,
						expr: macro return this + nums.length
					}),
					pos: p
				}
			]
		}, null));
		final restAbsArg = HxFunctionDecl.getArgs(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ResolvedModule.getParsed(restAbsModules[0])
			.getDecl()))[0])[0];
		require(HxFunctionArg.getIsRest(restAbsArg)
			&& HxFunctionArg.getIsOptional(restAbsArg)
			&& HxFunctionArg.getTypeHint(restAbsArg) == "haxe.Rest<Int>",
			"TDAbstract rest parameter shape");

		final restModModules = defineViaWire(MacroContextWire.requestDefineModule("restpkg.RestMod", [
			{
				pos: p,
				pack: ["restpkg"],
				name: "modSum",
				kind: TDField(FFun({
					args: [{name: "nums", type: macro :haxe.Rest<Int>}],
					ret: macro :Int,
					expr: macro return nums.length
				})),
				fields: []
			}
		], null, null));
		final restModArg = HxFunctionDecl.getArgs(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ResolvedModule.getParsed(restModModules[0])
			.getDecl()))[0])[0];
		require(HxFunctionArg.getIsRest(restModArg)
			&& HxFunctionArg.getIsOptional(restModArg)
			&& HxFunctionArg.getTypeHint(restModArg) == "haxe.Rest<Int>",
			"TDField rest parameter shape");

		final callerSource = "import restpkg.RestClass;\n"
			+ "import restpkg.RestAbs;\n"
			+ "import restpkg.RestMod;\n"
			+ "class Main {\n"
			+ "\tstatic function main():Void {\n"
			+ "\t\tfinal a:Int = RestClass.sum() + RestClass.sum(1) + RestClass.sum(1, 2, 3);\n"
			+ "\t\tfinal ra:RestAbs = 10;\n"
			+ "\t\tfinal b:Int = ra.addCount() + ra.addCount(4, 5);\n"
			+ "\t\tfinal c:Int = RestMod.modSum() + modSum(7, 8, 9);\n"
			+ "\t\tfinal total:Int = a + b + c;\n"
			+ "\t}\n"
			+ "}\n";
		typeAllWithCaller([restClassModules[0], restAbsModules[0], restModModules[0]], callerSource);

		// Constraint grouping in function type parameters:
		// outermost `((A & B))` splits into `A` and `B`, while nested `A & (B & C)` keeps `(B&C)` grouped.
		final groupedConstraintMod = MacroDefinitionImport.module("restpkg.GroupedConstraints", [
			{
				pos: p,
				pack: ["restpkg"],
				name: "outerGrouped",
				kind: TDField(FFun({
					params: [
						{
							name: "T",
							constraints: [TParent(TParent(TIntersection([macro :A, macro :B])))]
						}
					],
					args: [],
					ret: macro :Void,
					expr: macro {}
				})),
				fields: []
			},
			{
				pos: p,
				pack: ["restpkg"],
				name: "innerGrouped",
				kind: TDField(FFun({
					params: [
						{
							name: "T",
							constraints: [TIntersection([macro :A, TParent(TIntersection([macro :B, macro :C]))])]
						}
					],
					args: [],
					ret: macro :Void,
					expr: macro {}
				})),
				fields: []
			}
		], null, null, "src/TestMacro.hx");
		final groupedFns = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ResolvedModule.getParsed(groupedConstraintMod).getDecl()));
		for (fn in groupedFns) {
			final constraints = HxFunctionTypeParamMetadata.constraints(HxFunctionDecl.getMetadata(fn));
			final split = HxFunctionTypeParamMetadata.constraintHints(constraints.get("T"));
			if (HxFunctionDecl.getName(fn) == "outerGrouped") {
				require(split.join("|") == "A|B", "outer grouped intersection should split: got " + split.join("|"));
			} else if (HxFunctionDecl.getName(fn) == "innerGrouped") {
				require(split.join("|") == "A|(B&C)", "inner grouped intersection must stay intact: got " + split.join("|"));
			}
		}

		// TExtend in a function constraint imports cleanly now that MacroSyntaxImport.typeText supports TExtend.
		final extendConstraintMod = MacroDefinitionImport.module("restpkg.ExtendConstraint", [
			{
				pos: p,
				pack: ["restpkg"],
				name: "f",
				kind: TDField(FFun({
					params: [
						{
							name: "T",
							constraints: [
								TExtend([{pack: [], name: "Base"}], [{name: "x", kind: FVar(macro :Int, null), pos: p}])
							]
						}
					],
					args: [],
					ret: macro :Void,
					expr: macro {}
				})),
				fields: []
			}
		], null, null, "src/TestMacro.hx");
		final extendFn = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ResolvedModule.getParsed(extendConstraintMod).getDecl()))[0];
		final extendConstraints = HxFunctionTypeParamMetadata.constraints(HxFunctionDecl.getMetadata(extendFn));
		require(extendConstraints.get("T") == "{>Base,x:Int}", "TExtend function constraint should import as {>Base,x:Int}: got "
			+ extendConstraints.get("T"));

		// Constant `TPExpr` literal arguments import cleanly while non-constant `TPExpr` shapes still
		// throw MacroDefinitionError(UNSUPPORTED), never a raw String.
		final constTpModule = MacroDefinitionImport.module("restpkg.ConstConstraint", [
			{
				pos: p,
				pack: ["restpkg"],
				name: "okConst",
				kind: TDField(FFun({
					params: [
						{
							name: "T",
							constraints: [TPath({pack: [], name: "Const", params: [TPExpr(macro 1)]})]
						}
					],
					args: [],
					ret: macro :Void,
					expr: macro {}
				})),
				fields: []
			}
		], null, null, "src/TestMacro.hx");
		require(constTpModule != null, "constant TPExpr function constraint must import cleanly");

		final unsupportedTypeErr = try {
			MacroDefinitionImport.module("restpkg.UnsupportedConstraint", [
				{
					pos: p,
					pack: ["restpkg"],
					name: "f",
					kind: TDField(FFun({
						params: [
							{
								name: "T",
								constraints: [TPath({pack: [], name: "Const", params: [TPExpr(macro foo())]})]
							}
						],
						args: [],
						ret: macro :Void,
						expr: macro {}
					})),
					fields: []
				}
			], null, null, "src/TestMacro.hx");
			null;
		} catch (error:MacroDefinitionError) {
			error;
		};
		require(unsupportedTypeErr != null && unsupportedTypeErr.kind == MacroContextWire.UNSUPPORTED,
			"non-constant TPExpr function constraint must throw MacroDefinitionError(UNSUPPORTED), got: " + Std.string(unsupportedTypeErr));

		// Parameterized compiler metadata (`@:coreType(1)`, `@:enum(1)`) matches Meta.has semantics.
		final paramCoreOk = MacroDefinitionImport.module("restpkg.ParamCore", [
			{
				pos: p,
				pack: ["restpkg"],
				name: "ParamCore",
				meta: [{name: ":coreType", params: [macro 1], pos: p}],
				kind: TDAbstract(null),
				fields: []
			}
		], null, null, "src/TestMacro.hx");
		require(HxClassDecl.getMetadata(HxModuleDecl.getMainClass(ResolvedModule.getParsed(paramCoreOk).getDecl())).indexOf("@:coreType(1)") >= 0,
			"parameterized @:coreType(1) accepted as coreType");

		final paramEnumOk = MacroDefinitionImport.module("restpkg.ParamEnum", [
			{
				pos: p,
				pack: ["restpkg"],
				name: "ParamEnum",
				meta: [{name: ":enum", params: [macro 1], pos: p}],
				kind: TDAbstract(macro :Int),
				fields: [{name: "One", kind: FVar(null, macro 1), pos: p}]
			}
		], null, null, "src/TestMacro.hx");
		final paramEnumDecl = HxModuleDecl.getMainClass(ResolvedModule.getParsed(paramEnumOk).getDecl());
		require(HxClassDecl.getMetadata(paramEnumDecl).indexOf("__hxhx_enum_abstract") >= 0
			&& HxFieldDecl.getMetadata(HxClassDecl.getFields(paramEnumDecl)[0]).indexOf("__hxhx_enum_abstract_value") >= 0,
			"parameterized @:enum(1) recognized as enum abstract");

		// Matching AOverload methods on one class are still allowed.
		final overloadOk = MacroDefinitionImport.module("restpkg.Overloaded", [
			{
				pos: p,
				pack: ["restpkg"],
				name: "Overloaded",
				isExtern: true,
				kind: TDClass(),
				fields: [
					{
						name: "pick",
						access: [APublic, AOverload],
						kind: FFun({args: [{name: "x", type: macro :Int}], ret: macro :Int, expr: null}),
						pos: p
					},
					{
						name: "pick",
						access: [APublic, AOverload],
						kind: FFun({args: [{name: "x", type: macro :String}], ret: macro :String, expr: null}),
						pos: p
					}
				]
			}
		], null, null, "src/TestMacro.hx");
		require(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ResolvedModule.getParsed(overloadOk).getDecl())).length == 2,
			"AOverload methods with same name are preserved");
	}

	static function testNegativeDefinitions():Void {
		final p = pos();

		// Unsupported TypeDefKind values stay unsupported.
		for (unsupportedDef in [
			{
				pack: ["bad"],
				name: "MyEnum",
				pos: p,
				kind: TDEnum,
				fields: []
			},
			{
				pack: ["bad"],
				name: "MyStruct",
				pos: p,
				kind: TDStructure,
				fields: []
			},
			{
				pack: ["bad"],
				name: "MyAlias",
				pos: p,
				kind: TDAlias(macro :Int),
				fields: []
			},
			{
				pack: ["bad"],
				name: "AbsClass",
				pos: p,
				kind: TDClass(null, null, false, false, true),
				fields: []
			}
		]) {
			final err = defineFailureViaWire(MacroContextWire.requestDefineType(unsupportedDef, null));
			require(err != null && StringTools.startsWith(err, "macro context: unsupported:"),
				"expected unsupported for "
				+ unsupportedDef.name
				+ ", got: "
				+ err);
		}

		// Non-@:coreType TDAbstract(null) and @:coreType TDAbstract(nonNull) must both fail as invalid.
		final missingUnderlying = defineFailureViaWire(MacroContextWire.requestDefineType({
			pack: ["bad"],
			name: "NoUnderlying",
			pos: p,
			kind: TDAbstract(null),
			fields: []
		}, null));
		require(missingUnderlying != null
			&& StringTools.startsWith(missingUnderlying, "macro context: invalid: abstract `NoUnderlying` is missing its underlying type"),
			"missing underlying error: "
			+ missingUnderlying);

		final coreWithUnderlying = defineFailureViaWire(MacroContextWire.requestDefineType({
			pack: ["bad"],
			name: "CoreWithUnderlying",
			pos: p,
			meta: [{name: ":coreType", params: [], pos: p}],
			kind: TDAbstract(macro :Int),
			fields: []
		}, null));
		require(coreWithUnderlying != null
			&& StringTools.startsWith(coreWithUnderlying, "macro context: invalid: `@:coreType` abstract `CoreWithUnderlying` cannot have an underlying type"),
			"coreType with underlying error: "
			+ coreWithUnderlying);

		final paramCoreWithUnderlying = defineFailureViaWire(MacroContextWire.requestDefineType({
			pack: ["bad"],
			name: "ParamCoreWithUnderlying",
			pos: p,
			meta: [{name: ":coreType", params: [macro 1], pos: p}],
			kind: TDAbstract(macro :Int),
			fields: []
		}, null));
		require(paramCoreWithUnderlying != null
			&& StringTools.startsWith(paramCoreWithUnderlying,
				"macro context: invalid: `@:coreType` abstract `ParamCoreWithUnderlying` cannot have an underlying type"),
			"parameterized coreType with underlying error: "
			+ paramCoreWithUnderlying);

		// Duplicate/colliding module names and member names fail cleanly as invalid.
		final dupTypesErr = defineFailureViaWire(MacroContextWire.requestDefineModule("bad.DupTypes", [
			{
				pack: ["bad"],
				name: "Dup",
				pos: p,
				kind: TDClass(),
				fields: []
			},
			{
				pack: ["bad"],
				name: "Dup",
				pos: p,
				kind: TDAbstract(macro :Int),
				fields: []
			}
		], null, null));
		require(dupTypesErr != null && StringTools.startsWith(dupTypesErr, "macro context: invalid: name `Dup` is already defined"),
			"duplicate type names error: " + dupTypesErr);

		final dupTdFieldErr = defineFailureViaWire(MacroContextWire.requestDefineModule("bad.DupFields", [
			{
				pack: ["bad"],
				name: "f",
				pos: p,
				kind: TDField(FVar(macro :Int, macro 1)),
				fields: []
			},
			{
				pack: ["bad"],
				name: "f",
				pos: p,
				kind: TDField(FFun({args: [], ret: macro :Int, expr: macro return 2})),
				fields: []
			}
		], null, null));
		require(dupTdFieldErr != null && StringTools.startsWith(dupTdFieldErr, "macro context: invalid: name `f` is already defined"),
			"duplicate TDField names error: " + dupTdFieldErr);

		final fieldTypeCollisionErr = defineFailureViaWire(MacroContextWire.requestDefineModule("bad.FieldTypeCollision", [
			{
				pack: ["bad"],
				name: "Helper",
				pos: p,
				kind: TDClass(),
				fields: []
			},
			{
				pack: ["bad"],
				name: "Helper",
				pos: p,
				kind: TDField(FVar(macro :Int, macro 1)),
				fields: []
			}
		], null, null));
		require(fieldTypeCollisionErr != null
			&& StringTools.startsWith(fieldTypeCollisionErr, "macro context: invalid: name `Helper` is already defined"),
			"TDField vs TDClass collision error: " + fieldTypeCollisionErr);

		final fieldPrimaryFnCollisionErr = defineFailureViaWire(MacroContextWire.requestDefineModule("bad.PrimaryCollision", [
			{
				pack: ["bad"],
				name: "PrimaryCollision",
				pos: p,
				kind: TDClass(),
				fields: [
					{
						name: "clash",
						access: [APublic, AStatic],
						kind: FFun({args: [], ret: macro :Int, expr: macro return 1}),
						pos: p
					}
				]
			},
			{
				pack: ["bad"],
				name: "clash",
				pos: p,
				kind: TDField(FFun({args: [], ret: macro :Int, expr: macro return 2})),
				fields: []
			}
		], null, null));
		require(fieldPrimaryFnCollisionErr != null
			&& StringTools.startsWith(fieldPrimaryFnCollisionErr, "macro context: invalid: module field `clash` collides with an existing member"),
			"TDField vs primary method collision error: "
			+ fieldPrimaryFnCollisionErr);

		final fieldPrimaryVarCollisionErr = defineFailureViaWire(MacroContextWire.requestDefineModule("bad.PrimaryVarCollision", [
			{
				pack: ["bad"],
				name: "PrimaryVarCollision",
				pos: p,
				kind: TDAbstract(macro :Int),
				fields: [
					{
						name: "x",
						access: [APublic, AStatic],
						kind: FVar(macro :Int, macro 1),
						pos: p
					}
				]
			},
			{
				pack: ["bad"],
				name: "x",
				pos: p,
				kind: TDField(FVar(macro :Int, macro 2)),
				fields: []
			}
		], null, null));
		require(fieldPrimaryVarCollisionErr != null
			&& StringTools.startsWith(fieldPrimaryVarCollisionErr, "macro context: invalid: module field `x` collides with an existing member"),
			"TDField vs primary field collision error: "
			+ fieldPrimaryVarCollisionErr);

		final dupClassMemberErr = defineFailureViaWire(MacroContextWire.requestDefineType({
			pack: ["bad"],
			name: "DupMember",
			pos: p,
			kind: TDClass(),
			fields: [
				{
					name: "v",
					access: [APublic],
					kind: FVar(macro :Int, macro 1),
					pos: p
				},
				{
					name: "v",
					access: [APublic],
					kind: FFun({args: [], ret: macro :Int, expr: macro return 2}),
					pos: p
				}
			]
		}, null));
		require(dupClassMemberErr != null && StringTools.startsWith(dupClassMemberErr, "macro context: invalid: duplicate member `v`"),
			"duplicate class member error: " + dupClassMemberErr);

		final dupEnumAbsMemberErr = defineFailureViaWire(MacroContextWire.requestDefineType({
			pack: ["bad"],
			name: "DupEnumAbs",
			pos: p,
			kind: TDAbstract(macro :Int, [AbEnum]),
			fields: [
				{name: "Red", kind: FVar(null, macro 1), pos: p},
				{name: "Red", kind: FVar(null, macro 2), pos: p}
			]
		}, null));
		require(dupEnumAbsMemberErr != null
			&& StringTools.startsWith(dupEnumAbsMemberErr, "macro context: invalid: duplicate member `Red`"),
			"duplicate enum abstract member error: " + dupEnumAbsMemberErr);

		// Unsupported type parameter shapes: nested params and defaultType on function type param.
		final nestedParamErr = defineFailureViaWire(MacroContextWire.requestDefineType({
			pack: ["bad"],
			name: "NestedParam",
			pos: p,
			params: [{name: "T", params: [{name: "U"}]}],
			kind: TDAbstract(macro :Int),
			fields: []
		}, null));
		require(nestedParamErr != null
			&& StringTools.startsWith(nestedParamErr, "macro context: unsupported:"), "nested type param error: " + nestedParamErr);

		final fnDefaultParamErr = defineFailureViaWire(MacroContextWire.requestDefineModule("bad.FnDefault", [
			{
				pack: ["bad"],
				name: "f",
				pos: p,
				kind: TDField(FFun({
					params: [{name: "T", defaultType: macro :Int}],
					args: [],
					ret: macro :Void,
					expr: macro {}
				})),
				fields: []
			}
		], null, null));
		require(fnDefaultParamErr != null && StringTools.startsWith(fnDefaultParamErr, "macro context: unsupported:"),
			"function type param default error: " + fnDefaultParamErr);

		// Direct MacroDefinitionImport malformed inputs fail closed as invalid.
		final nullDefErr = failureOf(() -> MacroDefinitionImport.module("bad.NullDef", [null], null, null, "src/TestMacro.hx"));
		require(nullDefErr != null && StringTools.startsWith(nullDefErr, MacroContextWire.INVALID + ":"), "null def error: " + nullDefErr);

		final emptyNameErr = failureOf(() -> MacroDefinitionImport.module("bad.EmptyName", [
			{
				pack: ["bad"],
				name: "",
				pos: p,
				kind: TDAbstract(macro :Int),
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(emptyNameErr != null
			&& StringTools.startsWith(emptyNameErr, MacroContextWire.INVALID + ":"), "empty name error: " + emptyNameErr);

		final nullKindErr = failureOf(() -> MacroDefinitionImport.module("bad.NullKind", [
			{
				pack: ["bad"],
				name: "NullKind",
				pos: p,
				kind: null,
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(nullKindErr != null
			&& StringTools.startsWith(nullKindErr, MacroContextWire.INVALID + ":"), "null kind error: " + nullKindErr);

		final nullFieldKindErr = failureOf(() -> MacroDefinitionImport.module("bad.NullFieldKind", [
			{
				pack: ["bad"],
				name: "x",
				pos: p,
				kind: TDField(null, null),
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(nullFieldKindErr != null && StringTools.startsWith(nullFieldKindErr, MacroContextWire.INVALID + ":"),
			"null field kind error: " + nullFieldKindErr);

		final nullFnErr = failureOf(() -> MacroDefinitionImport.module("bad.NullFn", [
			{
				pack: ["bad"],
				name: "f",
				pos: p,
				kind: TDField(FFun(null), null),
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(nullFnErr != null && StringTools.startsWith(nullFnErr, MacroContextWire.INVALID + ":"), "null fn error: " + nullFnErr);

		final nullPropAccessorErr = failureOf(() -> MacroDefinitionImport.module("bad.NullProp", [
			{
				pack: ["bad"],
				name: "prop",
				pos: p,
				kind: TDField(FProp(null, "set", macro :Int, null), null),
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(nullPropAccessorErr != null && StringTools.startsWith(nullPropAccessorErr, MacroContextWire.INVALID + ":"),
			"null prop accessor error: " + nullPropAccessorErr);

		final nullFlagErr = failureOf(() -> MacroDefinitionImport.module("bad.NullFlag", [
			{
				pack: ["bad"],
				name: "NullFlag",
				pos: p,
				kind: TDAbstract(macro :Int, [null]),
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(nullFlagErr != null
			&& StringTools.startsWith(nullFlagErr, MacroContextWire.INVALID + ":"), "null flag error: " + nullFlagErr);

		final nullFromErr = failureOf(() -> MacroDefinitionImport.module("bad.NullFrom", [
			{
				pack: ["bad"],
				name: "NullFrom",
				pos: p,
				kind: TDAbstract(macro :Int, null, [null], null),
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(nullFromErr != null
			&& StringTools.startsWith(nullFromErr, MacroContextWire.INVALID + ":"), "null from error: " + nullFromErr);

		final emptyParamNameErr = failureOf(() -> MacroDefinitionImport.module("bad.EmptyParam", [
			{
				pack: ["bad"],
				name: "EmptyParam",
				pos: p,
				params: [{name: ""}],
				kind: TDAbstract(macro :Int),
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(emptyParamNameErr != null && StringTools.startsWith(emptyParamNameErr, MacroContextWire.INVALID + ":"),
			"empty param name error: " + emptyParamNameErr);

		final nullFnArgErr = failureOf(() -> MacroDefinitionImport.module("bad.NullFnArg", [
			{
				pack: ["bad"],
				name: "f",
				pos: p,
				kind: TDField(FFun({args: [null], ret: macro :Void, expr: macro {}})),
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(nullFnArgErr != null
			&& StringTools.startsWith(nullFnArgErr, MacroContextWire.INVALID + ":"), "null fn arg error: " + nullFnArgErr);

		final nullStructMethodArgErr = failureOf(() -> MacroDefinitionImport.module("bad.NullStructArg", [
			{
				pack: ["bad"],
				name: "NullStructArg",
				pos: p,
				params: [
					{
						name: "T",
						constraints: [
							TAnonymous([
								{
									name: "m",
									kind: FFun({args: [null], ret: macro :Void, expr: null}),
									pos: p
								}
							])
						]
					}
				],
				kind: TDAbstract(macro :T),
				fields: []
			}
		], null, null, "src/TestMacro.hx"));
		require(nullStructMethodArgErr != null && StringTools.startsWith(nullStructMethodArgErr, MacroContextWire.INVALID + ":"),
			"null struct method arg error: " + nullStructMethodArgErr);
	}

	static function main():Void {
		testWireRoundTrip();
		testModuleFieldsImportAndTyping();
		testAbstractImportAndTyping();
		testRestParametersAndConstraintGrouping();
		testNegativeDefinitions();
		MacroState.clearDefinedModules();
		Sys.println("M14_MACRO_DEFINITION_IMPORT:PASS");
	}
}
