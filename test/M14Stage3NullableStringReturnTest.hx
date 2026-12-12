import backend.ocaml.Stage3OcamlLocalNames;
import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	Verify Stage3 OCaml `Null<String>` block-function return carriers and
	`String`/`NullLiteral`/`Dynamic` <-> `Null<String>` value and callable conversions
	against upstream Haxe 4.3.7 and fail-closed diagnostics.

	Covers:
	1. Exact `utest.utils.TestBuilder.stringify` recursive local block function returning
	   `Null<String>` over `haxe.macro.Expr` (`EConst(CIdent(s))`, `EField(e, field)` with
	   recursive `switch stringify(e) { case null: null; case s: '$s.$field'; }`, and
	   wildcard `null`).
	2. Multi-return block functions returning `Null<String>`, `String`, and `Dynamic`,
	   including `return "ok";`, `return null;`, effectful `return { log.push(...); null; };`,
	   nullable locals, and `Dynamic` sources with single-evaluation checks.
	3. Typedef aliases (`typedef MaybeText = Null<String>`, `typedef TextAlias = String`,
	   `typedef NullTextAlias = Null<TextAlias>`) as block-function return types and
	   callback signatures.
	4. Higher-order callback boundaries across `() -> Null<String>`, `() -> Dynamic`,
	   `() -> String`, and contravariant parameter conversions, plus native runtime
	   rejection of non-string `Dynamic` values into `Null<String>` (and `null` into
	   non-nullable `String`).
	5. Fail-closed emit and conversion negatives: `Null<Bool>` and `abstract(String)`
	   block-function return carriers, `() -> Int` into `() -> Null<String>`, `Null<Bool>`
	   <-> `Dynamic`, `Dynamic -> Float`, and exact rendered conversion shapes.
**/
class M14Stage3NullableStringReturnTest {
	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_stage3_nullable_string_return_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(root);
		try {
			verifyUnitConversions();
			verifyUpstreamParity(root);
			verifyNativeDynamicRejection(root);
			verifyFailClosedNegatives(root);
		} catch (error:haxe.Exception) {
			deleteRecursive(root);
			throw error;
		}
		deleteRecursive(root);
		Sys.println("M14_STAGE3_NULLABLE_STRING_RETURN:PASS");
	}

	/**
		Check the exact OCaml conversion expressions and fail-closed errors at the
		`Stage3OcamlValueConversion` / `Stage3OcamlCallableConversion` boundary.
	**/
	static function verifyUnitConversions():Void {
		final names = new Stage3OcamlLocalNames(new TypedBackendLocalCatalog([]), false, name -> name);
		final str = TyType.fromHintText("String");
		final nullStr = TyType.fromHintText("Null<String>");
		final nullNullStr = TyType.fromHintText("Null<Null<String>>");
		final dyn = TyType.fromHintText("Dynamic");
		final nullLit = TyType.fromHintText("Null");
		final intType = TyType.fromHintText("Int");
		final floatType = TyType.fromHintText("Float");
		final nullBool = TyType.fromHintText("Null<Bool>");

		// String <-> Null<String> shares OCaml's `string` carrier (pass-through).
		require(backend.ocaml.Stage3OcamlValueConversion.convert(str, nullStr, "s_val", names) == "s_val", "String -> Null<String> must pass through");
		require(backend.ocaml.Stage3OcamlValueConversion.convert(nullStr, str, "ns_val", names) == "ns_val", "Null<String> -> String must pass through");
		require(backend.ocaml.Stage3OcamlValueConversion.convert(nullNullStr, nullStr, "nns_val", names) == "nns_val",
			"Null<Null<String>> -> Null<String> must pass through");

		// NullLiteral -> String / Null<String> preserves operand evaluation and ascribes `: string`.
		require(backend.ocaml.Stage3OcamlValueConversion.convert(nullLit, nullStr, "effect_null", names) == "(Obj.magic (effect_null) : string)",
			"NullLiteral -> Null<String> must preserve operand and ascribe string");
		require(backend.ocaml.Stage3OcamlValueConversion.convert(nullLit, str, "effect_null", names) == "(Obj.magic (effect_null) : string)",
			"NullLiteral -> String must preserve operand and ascribe string");

		// Null<String> -> Dynamic boxes with Obj.repr (preserving HxRuntime.hx_null).
		require(backend.ocaml.Stage3OcamlValueConversion.convert(nullStr, dyn, "ns_val", names) == "Obj.repr (ns_val)",
			"Null<String> -> Dynamic must emit Obj.repr");

		// Dynamic -> Null<String> checks HxRuntime.is_null before Obj.string_tag, while Dynamic -> String keeps rejecting null.
		final dynToNullStr = backend.ocaml.Stage3OcamlValueConversion.convert(dyn, nullStr, "dyn_expr", names);
		require(dynToNullStr.indexOf("HxRuntime.is_null ") >= 0
			&& dynToNullStr.indexOf("(Obj.magic HxRuntime.hx_null : string)") >= 0
			&& dynToNullStr.indexOf("Obj.string_tag") >= 0
			&& dynToNullStr.indexOf("Invalid Dynamic value; expected String") >= 0,
			"Dynamic -> Null<String> must emit null-preserving checked string extraction, got: "
			+ dynToNullStr);
		final dynToStr = backend.ocaml.Stage3OcamlValueConversion.convert(dyn, str, "dyn_expr", names);
		require(dynToStr.indexOf("HxRuntime.is_null ") < 0
			&& dynToStr.indexOf("Obj.string_tag") >= 0
			&& dynToStr.indexOf("Invalid Dynamic value; expected String") >= 0,
			"Dynamic -> String must keep rejecting null, got: "
			+ dynToStr);

		// Callable conversion negatives: incompatible signatures and unsupported carriers stay fail-closed.
		final fnInt = TyType.functionType([], intType);
		final fnNullStr = TyType.functionType([], nullStr);
		final fnNullBool = TyType.functionType([], nullBool);
		final fnDyn = TyType.functionType([], dyn);
		requireThrows(() -> backend.ocaml.Stage3OcamlCallableConversion.adaptTypes(fnInt, fnNullStr, "f", names),
			"OCaml callable conversion requires complete compatible signatures", "()->Int into ()->Null<String>");
		requireThrows(() -> backend.ocaml.Stage3OcamlCallableConversion.validateReturn(intType, nullStr),
			"OCaml lambda body does not satisfy its return contract", "Int return into Null<String>");
		requireThrows(() -> backend.ocaml.Stage3OcamlValueConversion.convert(intType, nullStr, "x", names), "unsupported OCaml value representation change",
			"Int -> Null<String> value conversion");
		requireThrows(() -> backend.ocaml.Stage3OcamlCallableConversion.adaptTypes(fnNullBool, fnDyn, "f", names), "unsupported OCaml value input carrier",
			"()->Null<Bool> into ()->Dynamic");
		requireThrows(() -> backend.ocaml.Stage3OcamlCallableConversion.adaptTypes(fnDyn, fnNullBool, "f", names), "unsupported OCaml value result carrier",
			"()->Dynamic into ()->Null<Bool>");
		requireThrows(() -> backend.ocaml.Stage3OcamlCallableConversion.validateReturn(dyn, floatType),
			"unsupported OCaml block return representation conversion", "Dynamic return into Float");
		requireThrows(() -> backend.ocaml.Stage3OcamlCallableConversion.validateReturn(nullLit, nullBool),
			"unsupported OCaml block return representation conversion", "NullLiteral return into Null<Bool>");

		// Typedef aliases: recursive `typedef Rec = () -> Rec` terminates cleanly, and PR #398's
		// Dynamic <-> anonymous record pass-through stays intact across typedef aliases.
		final aliasSource = [
			"typedef Rec = () -> Rec;",
			"typedef DynAlias = Dynamic;",
			"typedef RecordAlias = {x:Int};",
			"class Main {",
			"\tstatic function probe(r:Rec, d:DynAlias, o:RecordAlias):Void {}",
			"}"
		].join("\n");
		final aliasModule = new ResolvedModule("Main", "Main.hx", ParserStage.parse(aliasSource, "Main.hx"));
		final aliasTyped = TyperStage.typeResolvedModule(aliasModule, TyperIndex.build([aliasModule]));
		final probeArgs = aliasTyped.getTypedClasses()[0].getFunctions()[0].getDeclaration().getSignature().getArgs();
		final recType = probeArgs[0];
		final dynAlias = probeArgs[1];
		final recordAlias = probeArgs[2];
		require(backend.ocaml.Stage3OcamlCallableConversion.adaptTypes(recType, recType, "rec_fn", names) == null,
			"recursive typedef Rec -> Rec must pass through without recursion");
		backend.ocaml.Stage3OcamlCallableConversion.validateReturn(recType, recType);
		requireThrows(() -> backend.ocaml.Stage3OcamlCallableConversion.adaptTypes(recType, fnDyn, "rec_fn", names), "unsupported OCaml value input carrier",
			"recursive typedef Rec -> ()->Dynamic must terminate and fail closed");
		requireThrows(() -> backend.ocaml.Stage3OcamlCallableConversion.validateReturn(recType, dyn),
			"unsupported OCaml block return representation conversion", "recursive typedef Rec return into Dynamic must terminate and fail closed");
		require(backend.ocaml.Stage3OcamlValueConversion.convert(recordAlias, dynAlias, "rec_obj", names) == "rec_obj",
			"RecordAlias -> DynAlias must pass through unchanged");
		require(backend.ocaml.Stage3OcamlValueConversion.convert(dynAlias, recordAlias, "dyn_obj", names) == "dyn_obj",
			"DynAlias -> RecordAlias must pass through unchanged");
		backend.ocaml.Stage3OcamlCallableConversion.validateReturn(recordAlias, dynAlias);
		backend.ocaml.Stage3OcamlCallableConversion.validateReturn(dynAlias, recordAlias);
		Sys.println("M14_STAGE3_NULLABLE_STRING_RETURN_UNIT:PASS");
	}

	/**
		Compile and execute the portable parity program on both upstream Haxe 4.3.7 and
		native Stage3 OCaml and assert identical stdout line for line.
	**/
	static function verifyUpstreamParity(root:String):Void {
		final srcDir = root + "/parity/src";
		FileSystem.createDirectory(srcDir);
		File.saveContent(srcDir + "/Main.hx", paritySource());
		final expected = runUpstream(srcDir);
		final built = compileWithStage3(root + "/parity", srcDir);
		require(built.code == 0, "Stage3 compilation of Null<String> parity suite failed:\n" + built.output);
		require(built.output.indexOf("Warning 20") < 0, "Unexpected OCaml Warning 20 in Null<String> parity build:\n" + built.output);
		final actual = runBinary(root + "/parity/out/out.exe");
		require(actual == expected, "Null<String> parity output differs from upstream haxe:\n--- actual ---\n"
			+ actual
			+ "\n--- expected ---\n"
			+ expected);
		Sys.println("M14_STAGE3_NULLABLE_STRING_RETURN_PARITY:PASS");
	}

	/**
		Verify native-only runtime tag checks on `Dynamic -> Null<String>` and
		`Dynamic -> String`: strings and `null` pass into `Null<String>`, non-strings
		(`Int`, `Bool`) throw `"Invalid Dynamic value; expected String"`, and `null`
		still throws when crossing into non-nullable `String`.
	**/
	static function verifyNativeDynamicRejection(root:String):Void {
		final srcDir = root + "/dyn_reject/src";
		FileSystem.createDirectory(srcDir);
		File.saveContent(srcDir + "/Main.hx", nativeDynamicRejectionSource());
		final built = compileWithStage3(root + "/dyn_reject", srcDir);
		require(built.code == 0, "Stage3 compilation of Dynamic rejection suite failed:\n" + built.output);
		final actual = runBinary(root + "/dyn_reject/out/out.exe");
		final expected = [
			"block_dyn_str=ok|1",
			"block_dyn_null=true|2",
			"block_dyn_int=ERR:Invalid Dynamic value; expected String|3",
			"block_dyn_bool=ERR:Invalid Dynamic value; expected String|4",
			"cb_dyn_str=cb_ok|1",
			"cb_dyn_null=true|2",
			"cb_dyn_int=ERR:Invalid Dynamic value; expected String|3",
			"cb_dyn_bool=ERR:Invalid Dynamic value; expected String|4",
			"param_dyn_str=got:p_ok",
			"param_dyn_null=got:NULL",
			"param_dyn_int=ERR:Invalid Dynamic value; expected String",
			"strict_str_null=ERR:Invalid Dynamic value; expected String",
			""
		].join("\n");
		require(actual == expected,
			"Native Dynamic -> Null<String> runtime check output differs:\n--- actual ---\n"
			+ actual
			+ "\n--- expected ---\n"
			+ expected);
		Sys.println("M14_STAGE3_NULLABLE_STRING_RETURN_DYN_REJECT:PASS");
	}

	/**
		Ensure unsupported block-function return carriers (`Null<Bool>`, `abstract(String)`,
		`Null<abstract(String)>`) still stop Stage3 emission fail-closed.
	**/
	static function verifyFailClosedNegatives(root:String):Void {
		final cases:Array<{name:String, source:String, fragment:String}> = [
			{
				name: "nullable_bool_block_return",
				source: [
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfunction maybeFlag(v:Int):Null<Bool> {",
					"\t\t\tif (v > 0) return true;",
					"\t\t\treturn null;",
					"\t\t}",
					"\t\tSys.println(maybeFlag(1));",
					"\t}",
					"}"
				].join("\n"),
				fragment: "OCaml block function requires a supported concrete return carrier: Null<Bool>"
			},
			{
				name: "bare_abstract_string_block_return",
				source: [
					"abstract Label(String) from String to String {",
					"\tpublic inline function new(s:String) this = s;",
					"}",
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfunction make():Label {",
					"\t\t\treturn new Label(\"x\");",
					"\t\t}",
					"\t\tSys.println(make());",
					"\t}",
					"}"
				].join("\n"),
				fragment: "OCaml block function requires a supported concrete return carrier"
			},
			{
				name: "abstract_string_block_return",
				source: [
					"abstract Label(String) from String to String {",
					"\tpublic inline function new(s:String) this = s;",
					"}",
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfunction make(v:Bool):Null<Label> {",
					"\t\t\tif (v) return new Label(\"x\");",
					"\t\t\treturn null;",
					"\t\t}",
					"\t\tSys.println(make(true));",
					"\t}",
					"}"
				].join("\n"),
				fragment: "OCaml block function requires a supported concrete return carrier"
			},
			{
				name: "nullable_bool_alias_block_return",
				source: [
					"typedef MaybeFlag = Null<Bool>;",
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfunction pick(v:Int):MaybeFlag {",
					"\t\t\tif (v == 0) return null;",
					"\t\t\treturn false;",
					"\t\t}",
					"\t\tSys.println(pick(0));",
					"\t}",
					"}"
				].join("\n"),
				fragment: "OCaml block function requires a supported concrete return carrier"
			}
		];
		for (c in cases) {
			final caseRoot = root + "/neg_" + c.name;
			final dir = caseRoot + "/src";
			final path = dir + "/Main.hx";
			FileSystem.createDirectory(dir);
			File.saveContent(path, c.source);
			// Confirm upstream Haxe accepts the control program first.
			runUpstream(dir);
			var message:Null<String> = null;
			try {
				final typed = M14Stage3RuntimeFixture.typeMain({source: c.source, path: path, root: dir});
				EmitterStage.emitToDir(new MacroExpandedProgram([typed], false), caseRoot + "/out", false);
			} catch (error:haxe.Exception) {
				message = error.message;
			}
			require(message != null && message.indexOf(c.fragment) >= 0,
				c.name
				+ ": expected fail-closed diagnostic containing <"
				+ c.fragment
				+ ">, got: "
				+ Std.string(message));
		}
		Sys.println("M14_STAGE3_NULLABLE_STRING_RETURN_NEGATIVES:PASS");
	}

	static function paritySource():String {
		return [
			"import haxe.macro.Expr;",
			"",
			"typedef MaybeText = Null<String>;",
			"typedef DoubleNull = Null<MaybeText>;",
			"typedef TextAlias = String;",
			"typedef NullTextAlias = Null<TextAlias>;",
			"",
			"class CallbackRunner {",
			"\tpublic function new() {}",
			"\tpublic function runDyn(f:() -> Dynamic):Dynamic return f();",
			"\tpublic function runNullStr(f:() -> Null<String>):Null<String> return f();",
			"\tpublic function runStr(f:() -> String):String return f();",
			"\tpublic function runAlias(f:() -> MaybeText):MaybeText return f();",
			"\tpublic function passStrTo(f:String -> String, v:String):String return f(v);",
			"\tpublic function passNullStrTo(f:Null<String> -> String, v:Null<String>):String return f(v);",
			"\tpublic function passDynTo(f:Dynamic -> String, v:Dynamic):String return f(v);",
			"}",
			"",
			"class Main {",
			"\tstatic function pos():Position {",
			"\t\treturn {file: \"TestBuilder.hx\", min: 0, max: 0};",
			"\t}",
			"",
			"\tstatic function fmt(v:Null<String>):String {",
			"\t\treturn v == null ? \"<null>\" : \"<\" + v + \">\";",
			"\t}",
			"",
			"\tstatic function main():Void {",
			"\t\ttestTestBuilderStringify();",
			"\t\ttestMultiReturnAndEffects();",
			"\t\ttestTypedefAliases();",
			"\t\ttestCallbackBoundaries();",
			"\t}",
			"",
			"\tstatic function testTestBuilderStringify():Void {",
			"\t\t// Exact utest.utils.TestBuilder.classDependencies local recursive block function.",
			"\t\tfunction stringify(e:Expr):Null<String> {",
			"\t\t\treturn switch e.expr {",
			"\t\t\t\tcase EConst(CIdent(s)): s;",
			"\t\t\t\tcase EField(e, field):",
			"\t\t\t\t\tswitch stringify(e) {",
			"\t\t\t\t\t\tcase null: null;",
			"\t\t\t\t\t\tcase s: '$s.$field';",
			"\t\t\t\t\t}",
			"\t\t\t\tcase _: null;",
			"\t\t\t}",
			"\t\t}",
			"\t\tfinal ident:Expr = {expr: EConst(CIdent(\"utest\")), pos: pos()};",
			"\t\tfinal utils:Expr = {expr: EField(ident, \"utils\"), pos: pos()};",
			"\t\tfinal builder:Expr = {expr: EField(utils, \"TestBuilder\"), pos: pos()};",
			"\t\tfinal intExpr:Expr = {expr: EConst(CInt(\"1\")), pos: pos()};",
			"\t\tfinal badChain:Expr = {expr: EField(intExpr, \"field\"), pos: pos()};",
			"\t\tSys.println(\"stringify_ident=\" + fmt(stringify(ident)));",
			"\t\tSys.println(\"stringify_chain=\" + fmt(stringify(builder)));",
			"\t\tSys.println(\"stringify_bad_chain=\" + fmt(stringify(badChain)));",
			"\t\tSys.println(\"stringify_other=\" + fmt(stringify(intExpr)));",
			"\t\tfinal matched = switch stringify(builder) {",
			"\t\t\tcase null: \"none\";",
			"\t\t\tcase s: \"hit:\" + s;",
			"\t\t};",
			"\t\tfinal matchedNull = switch stringify(badChain) {",
			"\t\t\tcase null: \"none\";",
			"\t\t\tcase s: \"hit:\" + s;",
			"\t\t};",
			"\t\tSys.println(\"stringify_switch=\" + matched + \"|\" + matchedNull);",
			"\t}",
			"",
			"\tstatic function testMultiReturnAndEffects():Void {",
			"\t\tfinal log:Array<String> = [];",
			"\t\tvar maybeStr:Null<String> = \"held\";",
			"\t\tvar dynVal:Dynamic = \"dyn_ok\";",
			"\t\tfunction multi(kind:Int):Null<String> {",
			"\t\t\tif (kind == 0) return \"ok\";",
			"\t\t\tif (kind == 1) return null;",
			"\t\t\tif (kind == 2) return {",
			"\t\t\t\tlog.push(\"effect\");",
			"\t\t\t\tnull;",
			"\t\t\t};",
			"\t\t\tif (kind == 3) return maybeStr;",
			"\t\t\treturn {",
			"\t\t\t\tlog.push(\"dyn_once\");",
			"\t\t\t\tdynVal;",
			"\t\t\t};",
			"\t\t}",
			"\t\tSys.println(\"multi0=\" + fmt(multi(0)));",
			"\t\tSys.println(\"multi1=\" + fmt(multi(1)));",
			"\t\tSys.println(\"multi2=\" + fmt(multi(2)) + \"|log=\" + log.join(\",\"));",
			"\t\tSys.println(\"multi3_some=\" + fmt(multi(3)));",
			"\t\tmaybeStr = null;",
			"\t\tSys.println(\"multi3_null=\" + fmt(multi(3)));",
			"\t\tSys.println(\"multi4_dyn_str=\" + fmt(multi(4)) + \"|log=\" + log.join(\",\"));",
			"\t\tdynVal = null;",
			"\t\tSys.println(\"multi4_dyn_null=\" + fmt(multi(4)) + \"|log=\" + log.join(\",\"));",
			"",
			"\t\t// Non-null String block function with effectful null literal and Null<String> return.",
			"\t\tfunction strBlock(kind:Int):String {",
			"\t\t\tif (kind == 0) return \"plain\";",
			"\t\t\tif (kind == 1) return {",
			"\t\t\t\tlog.push(\"str_null\");",
			"\t\t\t\tnull;",
			"\t\t\t};",
			"\t\t\treturn maybeStr;",
			"\t\t}",
			"\t\tSys.println(\"str_block=\" + fmt(strBlock(0)) + \"|\" + fmt(strBlock(1)) + \"|\" + fmt(strBlock(2)) + \"|log=\" + log.join(\",\"));",
			"",
			"\t\t// Dynamic block function returning Null<String> (non-null and null).",
			"\t\tfunction dynBlock(v:Null<String>):Dynamic {",
			"\t\t\treturn v;",
			"\t\t}",
			"\t\tfinal d1 = dynBlock(\"boxed\");",
			"\t\tfinal d2 = dynBlock(null);",
			"\t\tSys.println(\"dyn_block=\" + Std.string(d1) + \"|\" + (d2 == null) + \"|\" + Std.string(d2));",
			"",
			"\t\t// Expression-bodied lambdas returning Null<String>.",
			"\t\tfinal exprNull:() -> Null<String> = () -> null;",
			"\t\tfinal exprStr:() -> Null<String> = () -> \"expr_ok\";",
			"\t\tfinal exprDyn:() -> Null<String> = () -> dynVal;",
			"\t\tSys.println(\"expr_lambdas=\" + fmt(exprNull()) + \"|\" + fmt(exprStr()) + \"|\" + fmt(exprDyn()));",
			"",
			"\t\t// Early return from an Array for-loop inside a Null<String> block function with null fallback.",
			"\t\tfunction findPrefix(items:Array<String>, prefix:String):Null<String> {",
			"\t\t\tfor (item in items) {",
			"\t\t\t\tif (StringTools.startsWith(item, prefix)) return item;",
			"\t\t\t}",
			"\t\t\treturn null;",
			"\t\t}",
			"\t\tSys.println(\"loop_find=\" + fmt(findPrefix([\"alpha\", \"beta\", \"gamma\"], \"be\")) + \"|\" + fmt(findPrefix([\"alpha\", \"beta\"], \"zz\")));",
			"\t}",
			"",
			"\tstatic function testTypedefAliases():Void {",
			"\t\tfinal log:Array<String> = [];",
			"\t\tfunction aliasBlock(kind:Int):MaybeText {",
			"\t\t\tif (kind == 0) return \"alias_ok\";",
			"\t\t\tif (kind == 1) return null;",
			"\t\t\treturn {",
			"\t\t\t\tlog.push(\"alias_eff\");",
			"\t\t\t\tnull;",
			"\t\t\t};",
			"\t\t}",
			"\t\tfunction nestedAliasBlock(present:Bool):NullTextAlias {",
			"\t\t\tif (present) return (\"nested_ok\" : TextAlias);",
			"\t\t\treturn null;",
			"\t\t}",
			"\t\tfunction doubleAliasBlock(present:Bool):DoubleNull {",
			"\t\t\tif (present) return (\"double_ok\" : MaybeText);",
			"\t\t\treturn null;",
			"\t\t}",
			"\t\tSys.println(\"alias_block=\" + fmt(aliasBlock(0)) + \"|\" + fmt(aliasBlock(1)) + \"|\" + fmt(aliasBlock(2)) + \"|\" + log.join(\",\"));",
			"\t\tSys.println(\"nested_alias=\" + fmt(nestedAliasBlock(true)) + \"|\" + fmt(nestedAliasBlock(false)));",
			"\t\tSys.println(\"double_alias=\" + fmt(doubleAliasBlock(true)) + \"|\" + fmt(doubleAliasBlock(false)));",
			"\t}",
			"",
			"\tstatic function testCallbackBoundaries():Void {",
			"\t\tfinal runner = new CallbackRunner();",
			"\t\tfinal produceSome:() -> Null<String> = () -> \"hi\";",
			"\t\tfinal produceNull:() -> Null<String> = () -> null;",
			"\t\tfinal dSome = runner.runDyn(produceSome);",
			"\t\tfinal dNull = runner.runDyn(produceNull);",
			"\t\tSys.println(\"cb_ns_to_dyn=\" + Std.string(dSome) + \"|\" + (dNull == null) + \"|\" + Std.string(dNull));",
			"",
			"\t\tvar dynBox:Dynamic = \"from_dyn\";",
			"\t\tvar dynCalls = 0;",
			"\t\tfinal produceDyn:() -> Dynamic = () -> {",
			"\t\t\tdynCalls++;",
			"\t\t\treturn dynBox;",
			"\t\t};",
			"\t\tfinal fromDynSome = runner.runNullStr(produceDyn);",
			"\t\tdynBox = null;",
			"\t\tfinal fromDynNull = runner.runNullStr(produceDyn);",
			"\t\tSys.println(\"cb_dyn_to_ns=\" + fmt(fromDynSome) + \"|\" + fmt(fromDynNull) + \"|calls=\" + dynCalls);",
			"",
			"\t\tfinal producePlain:() -> String = () -> \"plain\";",
			"\t\tSys.println(\"cb_s_to_ns=\" + fmt(runner.runNullStr(producePlain)));",
			"\t\tSys.println(\"cb_ns_to_s=\" + fmt(runner.runStr(produceSome)) + \"|\" + fmt(runner.runStr(produceNull)));",
			"",
			"\t\t// Typedef alias callback boundaries.",
			"\t\tfinal produceAlias:() -> MaybeText = () -> \"from_alias\";",
			"\t\tfinal produceDouble:() -> DoubleNull = () -> \"from_double\";",
			"\t\tSys.println(\"cb_alias=\" + fmt(runner.runAlias(producePlain)) + \"|\" + fmt(runner.runStr(produceAlias)) + \"|\" + fmt(runner.runStr(produceDouble)) + \"|\" + Std.string(runner.runDyn(produceAlias)));",
			"",
			"\t\t// Contravariant parameter boundaries.",
			"\t\tfinal acceptNullStr:(Null<String>) -> String = s -> s == null ? \"NIL\" : \"S:\" + s;",
			"\t\tfinal acceptStr:(String) -> String = s -> s == null ? \"NIL\" : \"R:\" + s;",
			"\t\tfinal acceptDyn:(Dynamic) -> String = d -> d == null ? \"NIL\" : \"D:\" + Std.string(d);",
			"\t\tSys.println(\"param_s_to_ns=\" + runner.passStrTo(acceptNullStr, \"abc\"));",
			"\t\tSys.println(\"param_ns_to_s=\" + runner.passNullStrTo(acceptStr, \"xyz\") + \"|\" + runner.passNullStrTo(acceptStr, null));",
			"\t\tSys.println(\"param_ns_to_dyn=\" + runner.passNullStrTo(acceptDyn, \"box\") + \"|\" + runner.passNullStrTo(acceptDyn, null));",
			"\t\tSys.println(\"param_dyn_to_ns=\" + runner.passDynTo(acceptNullStr, \"unbox\") + \"|\" + runner.passDynTo(acceptNullStr, null));",
			"\t}",
			"}"
		].join("\n");
	}

	static function nativeDynamicRejectionSource():String {
		return [
			"class Runner {",
			"\tpublic function new() {}",
			"\tpublic function callNullStr(f:() -> Null<String>):Null<String> return f();",
			"\tpublic function callStr(f:() -> String):String return f();",
			"\tpublic function callDynParam(f:Dynamic -> String, v:Dynamic):String return f(v);",
			"}",
			"",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\t// Block-function Dynamic -> Null<String> return checks.",
			"\t\tvar blockCount = 0;",
			"\t\tvar dynVal:Dynamic = \"ok\";",
			"\t\tfunction readBlock():Null<String> {",
			"\t\t\treturn {",
			"\t\t\t\tblockCount++;",
			"\t\t\t\tdynVal;",
			"\t\t\t};",
			"\t\t}",
			"\t\tSys.println(\"block_dyn_str=\" + readBlock() + \"|\" + blockCount);",
			"\t\tdynVal = null;",
			"\t\tSys.println(\"block_dyn_null=\" + (readBlock() == null) + \"|\" + blockCount);",
			"\t\tdynVal = 42;",
			"\t\ttry {",
			"\t\t\treadBlock();",
			"\t\t\tSys.println(\"block_dyn_int=NO_THROW\");",
			"\t\t} catch (e:String) {",
			"\t\t\tSys.println(\"block_dyn_int=ERR:\" + e + \"|\" + blockCount);",
			"\t\t}",
			"\t\tdynVal = true;",
			"\t\ttry {",
			"\t\t\treadBlock();",
			"\t\t\tSys.println(\"block_dyn_bool=NO_THROW\");",
			"\t\t} catch (e:String) {",
			"\t\t\tSys.println(\"block_dyn_bool=ERR:\" + e + \"|\" + blockCount);",
			"\t\t}",
			"",
			"\t\t// Callback () -> Dynamic passed as () -> Null<String>.",
			"\t\tfinal runner = new Runner();",
			"\t\tvar cbCount = 0;",
			"\t\tvar cbVal:Dynamic = \"cb_ok\";",
			"\t\tfinal cbDyn:() -> Dynamic = () -> {",
			"\t\t\tcbCount++;",
			"\t\t\treturn cbVal;",
			"\t\t};",
			"\t\tSys.println(\"cb_dyn_str=\" + runner.callNullStr(cbDyn) + \"|\" + cbCount);",
			"\t\tcbVal = null;",
			"\t\tSys.println(\"cb_dyn_null=\" + (runner.callNullStr(cbDyn) == null) + \"|\" + cbCount);",
			"\t\tcbVal = 99;",
			"\t\ttry {",
			"\t\t\trunner.callNullStr(cbDyn);",
			"\t\t\tSys.println(\"cb_dyn_int=NO_THROW\");",
			"\t\t} catch (e:String) {",
			"\t\t\tSys.println(\"cb_dyn_int=ERR:\" + e + \"|\" + cbCount);",
			"\t\t}",
			"\t\tcbVal = false;",
			"\t\ttry {",
			"\t\t\trunner.callNullStr(cbDyn);",
			"\t\t\tSys.println(\"cb_dyn_bool=NO_THROW\");",
			"\t\t} catch (e:String) {",
			"\t\t\tSys.println(\"cb_dyn_bool=ERR:\" + e + \"|\" + cbCount);",
			"\t\t}",
			"",
			"\t\t// Contravariant parameter Dynamic -> Null<String>.",
			"\t\tfinal takeNullStr:(Null<String>) -> String = s -> s == null ? \"got:NULL\" : \"got:\" + s;",
			"\t\tSys.println(\"param_dyn_str=\" + runner.callDynParam(takeNullStr, \"p_ok\"));",
			"\t\tSys.println(\"param_dyn_null=\" + runner.callDynParam(takeNullStr, null));",
			"\t\ttry {",
			"\t\t\trunner.callDynParam(takeNullStr, 7);",
			"\t\t\tSys.println(\"param_dyn_int=NO_THROW\");",
			"\t\t} catch (e:String) {",
			"\t\t\tSys.println(\"param_dyn_int=ERR:\" + e);",
			"\t\t}",
			"",
			"\t\t// Existing Dynamic -> String (non-nullable) still rejects null.",
			"\t\tcbVal = null;",
			"\t\ttry {",
			"\t\t\trunner.callStr(cbDyn);",
			"\t\t\tSys.println(\"strict_str_null=NO_THROW\");",
			"\t\t} catch (e:String) {",
			"\t\t\tSys.println(\"strict_str_null=ERR:\" + e);",
			"\t\t}",
			"\t}",
			"}"
		].join("\n");
	}

	static function compileWithStage3(outRoot:String, sourceDir:String):{code:Int, output:String} {
		final context = new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest([
			"--hxhx-no-run",
			"--hxhx-out",
			outRoot + "/out",
			"-cp",
			sourceDir,
			"-main",
			"Main"
		], context);
		final text = context.output.events().map(event -> event.text).join("");
		context.close(code == 0);
		return {code: code, output: text};
	}

	static function haxeBin():String {
		final env = Sys.getEnv("HAXE_BIN");
		if (env != null && env.length > 0)
			return env;
		return FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function runUpstream(sourceDir:String):String {
		final process = new sys.io.Process(haxeBin(), ["-cp", sourceDir, "--run", "Main"]);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, "upstream haxe --run Main failed in " + sourceDir + " (" + code + "): " + errors);
		return output;
	}

	static function runBinary(command:String):String {
		final process = new sys.io.Process(command, []);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, command + " exited " + code + ": " + errors);
		return output;
	}

	static function requireThrows(action:Void->Void, expectedFragment:String, label:String):Void {
		var message:Null<String> = null;
		try {
			action();
		} catch (error:haxe.Exception) {
			message = error.message;
		}
		require(message != null && message.indexOf(expectedFragment) >= 0,
			label
			+ ": expected exception containing <"
			+ expectedFragment
			+ ">, got: "
			+ Std.string(message));
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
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
}
