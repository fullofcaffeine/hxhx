import haxe.macro.Expr;
import haxe.macro.Printer;
import haxe.macro.Type;
import hxhx.ExprMacroExpander;
import hxhx.macro.ExprMacroDispatch.ExprMacroDispatchRequest;
import hxhx.macro.ExprMacroDispatch.ExprMacroDispatchResult;
import hxhx.macro.MacroCallTyper;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroRuntimeSession;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter;
import hxhxmacrohost.MacroTypeWire;

/**
	End-to-end interpreter test for Stage3 call-site/build `haxe.macro.Context` RPCs and
	`ClassField.overloads.get()` wire parity (Gate 1 Lite Round 2 PR Slice 5).

	Covers all six surfaces against upstream Haxe 4.3.7 behavior:
	1. `context.getLocalImports` (`Issue3560`: normal, alias, wildcard, skipping `using`, reverse order).
	2. `context.getCallArguments` (`Issue3183`: present inside expression macro call vs `null` outside).
	3. `context.getLocalType` (`Issue3089` / `Issue3183`: `currentClass()` with type params, explicit override, `null` outside typer).
	4. `context.getExpectedType` (`Issue4306`: explicit call-site hints via `ExprMacroExpander` vs `null` when absent/nested).
	5. `context.getBuildFields` (`Issue3183` / `Issue6873` / `Issue12030`: vars, finals, props, constructors, methods, metadata, bodies vs `null` outside build macro).
	6. `ClassField.overloads.get()` (`Issue3460`: `@:overload` instance/static methods + `overload` externs + stale handle rejection).
**/
class M14MacroContextCallSiteTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function main():Void {
		MacroState.reset();
		checkWireRoundTrips();
		checkNoTyperContextDefaults();
		checkLocalImports();
		checkCallArguments();
		checkLocalAndExpectedType();
		checkBuildFields();
		checkClassFieldOverloads();
		checkExpanderCallSiteThreading();
		checkStandaloneControlTargets();
		require(MacroState.getContextUnsupported() == 0, "expected zero unsupported Context calls, got " + MacroState.getContextUnsupported());
		Sys.println("M14_MACRO_CONTEXT_CALLSITE:PASS");
	}

	static function checkWireRoundTrips():Void {
		final pos:Position = {file: "src/Wire.hx", min: 10, max: 20};
		final imports:Array<ImportExpr> = [
			{path: [{pos: pos, name: "haxe"}, {pos: pos, name: "macro"}], mode: IAll},
			{path: [{pos: pos, name: "haxe"}, {pos: pos, name: "Template"}], mode: IAsName("T")},
			{path: [{pos: pos, name: "String"}], mode: INormal}
		];
		final decodedImports = MacroContextWire.readImportExprs(MacroContextWire.respondImportExprs(imports));
		require(formatImports(decodedImports) == "IAll:haxe.macro; IAsName(T):haxe.Template; INormal:String",
			"importExprs wire round-trip: " + formatImports(decodedImports));
		require(decodedImports[0].path[0].pos.file == "src/Wire.hx"
			&& decodedImports[0].path[0].pos.min == 10, "importExprs position round-trip");
		require(MacroContextWire.readImportExprs(MacroContextWire.respondImportExprs([])).length == 0, "empty importExprs round-trip");

		require(MacroContextWire.readOptionalExprs(MacroContextWire.respondOptionalExprs(null)) == null, "null optionalExprs round-trip");
		final sampleExprs:Array<Expr> = [
			{expr: EConst(CInt("7", null)), pos: pos},
			{expr: EConst(CString("ok", DoubleQuotes)), pos: pos}
		];
		final decodedExprs = MacroContextWire.readOptionalExprs(MacroContextWire.respondOptionalExprs(sampleExprs));
		require(decodedExprs != null && decodedExprs.length == 2, "non-null optionalExprs length");
		final printer = new Printer();
		require(printer.printExpr(decodedExprs[0]) == "7"
			&& printer.printExpr(decodedExprs[1]) == '"ok"', "optionalExprs content round-trip");

		require(MacroContextWire.readOptionalFields(MacroContextWire.respondOptionalFields(null)) == null, "null optionalFields round-trip");
		final singleField:Field = {
			name: "answer",
			doc: "doc text",
			access: [APublic, AStatic],
			kind: FVar(TPath({pack: [], name: "Int", params: []}), {expr: EConst(CInt("42", null)), pos: pos}),
			pos: pos,
			meta: [{name: ":keep", params: [], pos: pos}]
		};
		final fieldWriter = new MacroSyntaxWireWriter(MacroContextWire.VERSION, "R");
		fieldWriter.field(singleField);
		final fieldReader = new MacroSyntaxWireReader(MacroContextWire.VERSION, fieldWriter.toString(), "R");
		final decodedSingle = fieldReader.field();
		fieldReader.finish();
		require(decodedSingle.name == "answer" && decodedSingle.doc == "doc text", "single field wire round-trip");
		final decodedFields = MacroContextWire.readOptionalFields(MacroContextWire.respondOptionalFields([singleField]));
		require(decodedFields != null && decodedFields.length == 1 && decodedFields[0].name == "answer", "optionalFields round-trip");
	}

	static function checkNoTyperContextDefaults():Void {
		final services = MacroContextHostServices.forCall("<--macro>", null, null);
		final call = (request:String) -> MacroContextHostServices.handle(services, request);
		final wire = new MacroTypeWire(call);

		require(MacroContextWire.readImportExprs(call(MacroContextWire.requestGetLocalImports())).length == 0, "getLocalImports without typer must return []");
		require(MacroContextWire.readOptionalExprs(call(MacroContextWire.requestGetCallArguments())) == null,
			"getCallArguments without call args must return null");
		require(wire.getLocalType() == null, "getLocalType without typer must return null");
		require(wire.getExpectedType() == null, "getExpectedType without typer must return null");
		require(MacroContextWire.readOptionalFields(call(MacroContextWire.requestGetBuildFields())) == null,
			"getBuildFields outside build macro must return null");
	}

	static function checkLocalImports():Void {
		// Exact shape of upstream `vendor/haxe/tests/unit/src/unit/issues/Issue3560.hx` plus `using`.
		final source = [
			"package demo;",
			"import String;",
			"import haxe.Template as T;",
			"import haxe.macro.*;",
			"using StringTools;",
			"class Issue3560Sample {",
			"\tpublic static function run():Void {}",
			"}"
		].join("\n");
		final built = buildTyper("demo.Issue3560Sample", "demo/Issue3560Sample.hx", source, "demo.Issue3560Sample");
		final services = MacroContextHostServices.forCall("demo/Issue3560Sample.hx", null, built.typer);
		final imports = MacroContextWire.readImportExprs(MacroContextHostServices.handle(services, MacroContextWire.requestGetLocalImports()));
		final summary = formatImports(imports);
		require(summary == "IAll:haxe.macro; IAsName(T):haxe.Template; INormal:String",
			"getLocalImports must match Haxe 4.3.7 Issue3560 order and skip using; got: " + summary);
		require(imports[0].path.length == 2 && imports[0].path[0].pos.file == "demo/Issue3560Sample.hx", "getLocalImports path positions");

		// Module with no imports returns `[]`.
		final emptyBuilt = buildTyper("EmptyMod", "EmptyMod.hx", "class EmptyMod {}", "EmptyMod");
		final emptyServices = MacroContextHostServices.forCall("EmptyMod.hx", null, emptyBuilt.typer);
		final emptyImports = MacroContextWire.readImportExprs(MacroContextHostServices.handle(emptyServices, MacroContextWire.requestGetLocalImports()));
		require(emptyImports.length == 0, "module without imports must return []");
	}

	static function checkCallArguments():Void {
		final source = "class ArgCaller { public static function f():Void {} }";
		final built = buildTyper("ArgCaller", "ArgCaller.hx", source, "ArgCaller");
		final anchor = new HxPos(17, 1, 18);
		final rawArgs:Array<HxExpr> = [
			HxParser.parseCompleteExprText("1 + 2", false, false, "ArgCaller.hx"),
			HxParser.parseCompleteExprText('"hi"', false, false, "ArgCaller.hx"),
			HxExpr.EParenthesized(HxExpr.EIdent("flag", new HxSourceRange("ArgCaller.hx", 26, 30)), new HxPos(25, 1, 26)),
			HxExpr.ENull
		];

		// Direct callArguments argument on forCall (expression-macro path).
		final services = MacroContextHostServices.forCall("ArgCaller.hx", anchor, built.typer, null, null, rawArgs);
		final decoded = MacroContextWire.readOptionalExprs(MacroContextHostServices.handle(services, MacroContextWire.requestGetCallArguments()));
		require(decoded != null && decoded.length == 4, "getCallArguments must return 4 exported expressions");
		final printer = new Printer();
		require(printer.printExpr(decoded[0]) == "1 + 2", "arg 0: " + printer.printExpr(decoded[0]));
		require(printer.printExpr(decoded[1]) == '"hi"', "arg 1: " + printer.printExpr(decoded[1]));
		require(printer.printExpr(decoded[2]) == "(flag)", "arg 2: " + printer.printExpr(decoded[2]));
		require(printer.printExpr(decoded[3]) == "null", "arg 3: " + printer.printExpr(decoded[3]));
		require(decoded[0].pos.file == "ArgCaller.hx" && decoded[0].pos.min == 0 && decoded[0].pos.max == 5, "arg 0 exact EBinop range");
		require(decoded[1].pos.file == "ArgCaller.hx" && decoded[1].pos.min == 0 && decoded[1].pos.max == 4, "arg 1 exact EString range");
		require(decoded[2].pos.file == "ArgCaller.hx" && decoded[2].pos.min == 25, "arg 2 preserves own pos");
		require(decoded[3].pos.file == "ArgCaller.hx" && decoded[3].pos.min == 17, "arg 3 unadmitted ENull fallback anchor pos");

		// Empty call arguments list (`foo()`) is distinct from `null` (outside a call).
		final zeroArgTyper:MacroCallTyper = {
			context: built.typer.context,
			loader: built.typer.loader,
			callArguments: []
		};
		final zeroServices = MacroContextHostServices.forCall("ArgCaller.hx", anchor, zeroArgTyper);
		final zeroDecoded = MacroContextWire.readOptionalExprs(MacroContextHostServices.handle(zeroServices, MacroContextWire.requestGetCallArguments()));
		require(zeroDecoded != null && zeroDecoded.length == 0, "0-arg call must return [], not null");

		// Outside a call (`callArguments == null`): returns `null`.
		final noCallServices = MacroContextHostServices.forCall("ArgCaller.hx", anchor, built.typer);
		require(MacroContextWire.readOptionalExprs(MacroContextHostServices.handle(noCallServices, MacroContextWire.requestGetCallArguments())) == null,
			"outside call must return null");
	}

	static function checkLocalAndExpectedType():Void {
		final source = [
			"class Box<T, U> {",
			"\tpublic var first:T;",
			"\tpublic var second:U;",
			"\tpublic function new(a:T, b:U) { first = a; second = b; }",
			"}",
			"class GenericBuild<Rest> {}"
		].join("\n");
		final built = buildTyper("Box", "Box.hx", source, "Box");

		// Default getLocalType uses context.currentClass() with its declared type parameters.
		final services = MacroContextHostServices.forCall("Box.hx", null, built.typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));
		final localType = wire.getLocalType();
		require(localType != null, "getLocalType on Box<T, U> must not be null");
		require(wire.toString(localType) == "Box<T, U>", "default getLocalType string: " + wire.toString(localType));
		final localNonNull:Type = localType;
		switch localNonNull {
			case TInst(c, params):
				require(c.get().name == "Box" && params.length == 2, "Box localType shape");
				switch params[0] {
					case TInst(p, _):
						require(p.get().name == "T" && p.get().kind.match(KTypeParameter(_)), "Box param 0 must be KTypeParameter T");
					case other:
						throw "unexpected param 0: " + other;
				}
			case other:
				throw "unexpected localType: " + other;
		}
		require(wire.getExpectedType() == null, "expectedType must be null when omitted");

		// Explicit localType + expectedType (Issue3089 @:genericBuild + Issue4306 expected type shape).
		final gbInfo = built.typer.context.resolveType("GenericBuild");
		require(gbInfo != null, "GenericBuild must be indexed");
		final appliedLocal = TyType.nominal(gbInfo.getIdentity(), [
			TyType.fromHintText("String"),
			TyType.fromHintText("Int"),
			TyType.fromHintText("Float")
		]);
		final expectedNullInt = TyType.nullable(TyType.fromHintText("Int"));
		final explicitTyper:MacroCallTyper = {
			context: built.typer.context,
			loader: built.typer.loader,
			localType: appliedLocal,
			expectedType: expectedNullInt
		};
		final explicitServices = MacroContextHostServices.forCall("Box.hx", null, explicitTyper);
		final explicitWire = new MacroTypeWire(request -> MacroContextHostServices.handle(explicitServices, request));
		final explicitLocal = explicitWire.getLocalType();
		require(explicitLocal != null, "explicit localType must not be null");
		final explicitLocalNonNull:Type = explicitLocal;
		switch explicitLocalNonNull {
			case TInst(_, self):
				final joined = [for (t in self) explicitWire.toString(t)].join("_");
				require(joined == "String_Int_Float", "Issue3089 localType params: " + joined);
			case other:
				throw "expected TInst for GenericBuild, got " + other;
		}
		final explicitExpected = explicitWire.getExpectedType();
		require(explicitExpected != null && explicitWire.toString(explicitExpected) == "Null<Int>",
			"explicit expectedType must round-trip as Null<Int>, got " + (explicitExpected == null ? "null" : explicitWire.toString(explicitExpected)));
	}

	static function checkBuildFields():Void {
		final source = [
			"class BuildTarget<K> {",
			"\tpublic var count:Int = 1;",
			"\tfinal tag:String = \"ok\";",
			"\tpublic var prop(get, never):Int;",
			"\t@:keep @myMeta(\"a, b\", 2) static var secret:Bool;",
			"\tpublic function new() {}",
			"\tinline function get_prop():Int return count;",
			"\tpublic static function greet<T:String>(name:String, ?loud:Bool = false):String return name;",
			"\tpublic function control(x:Int):Int {",
			"\t\tvar acc = 0;",
			"\t\tif (x > 0) acc = x else acc = -x;",
			"\t\treturn acc;",
			"\t}",
			"\textern function bodyless():Void;",
			"}"
		].join("\n");
		final built = buildTyper("BuildTarget", "BuildTarget.hx", source, "BuildTarget");

		// Outside a build macro: returns `null` (matching Haxe 4.3.7).
		final nonBuildServices = MacroContextHostServices.forCall("BuildTarget.hx", null, built.typer);
		require(MacroContextWire.readOptionalFields(MacroContextHostServices.handle(nonBuildServices, MacroContextWire.requestGetBuildFields())) == null,
			"getBuildFields outside build macro must return null");

		// Inside a build macro with `buildTargetClass`: exports all fields and functions faithfully.
		final buildTyper:MacroCallTyper = {
			context: built.typer.context,
			loader: built.typer.loader,
			buildTargetClass: built.mainClass
		};
		final buildServices = MacroContextHostServices.forCall("BuildTarget.hx", null, buildTyper);
		final fields = MacroContextWire.readOptionalFields(MacroContextHostServices.handle(buildServices, MacroContextWire.requestGetBuildFields()));
		require(fields != null, "getBuildFields inside build macro must return Array<Field>");
		final names = [for (f in fields) f.name];
		require(names.join(",") == "count,tag,prop,secret,new,get_prop,greet,control,bodyless", "build field names/order mismatch: " + names.join(","));

		final printer = new Printer();
		require(printer.printField(fields[0]) == "public var count : Int = 1", "count field: " + printer.printField(fields[0]));
		require(printer.printField(fields[1]) == 'final tag : String = "ok"', "tag field: " + printer.printField(fields[1]));
		require(printer.printField(fields[2]) == "public var prop(get, never) : Int", "prop field: " + printer.printField(fields[2]));

		final secret = fields[3];
		require(secret.meta != null && secret.meta.length == 2, "secret metadata count");
		require(secret.meta[0].name == ":keep" && secret.meta[0].params.length == 0, "secret @:keep meta");
		require(secret.meta[1].name == "myMeta" && secret.meta[1].params.length == 2, "secret @myMeta params count");
		require(printer.printExpr(secret.meta[1].params[0]) == '"a, b"' && printer.printExpr(secret.meta[1].params[1]) == "2",
			"secret @myMeta params preserved commas in string literal");

		require(printer.printField(fields[4]) == "public function new() { }", "constructor field: " + printer.printField(fields[4]));
		require(printer.printField(fields[5]) == "inline function get_prop():Int return count", "inline getter: " + printer.printField(fields[5]));

		final greet = fields[6];
		switch greet.kind {
			case FFun(fn):
				require(fn.params != null && fn.params.length == 1 && fn.params[0].name == "T", "greet type param T");
				require(fn.params[0].constraints != null && fn.params[0].constraints.length == 1, "greet constraint on T");
				require(fn.args.length == 2 && fn.args[1].name == "loud" && fn.args[1].opt == true && fn.args[1].value != null, "greet optional default arg");
			case _:
				throw "greet must be FFun";
		}

		final control = fields[7];
		switch control.kind {
			case FFun(fn):
				require(fn.expr != null, "control must have body expr");
				final printedControl = printer.printField(control);
				require(printedControl.indexOf("var acc = 0") >= 0
					&& printedControl.indexOf("return acc") >= 0, "control body statements: " + printedControl);
			case _:
				throw "control must be FFun";
		}

		final bodyless = fields[8];
		switch bodyless.kind {
			case FFun(fn):
				require(fn.expr == null, "bodyless extern method must have null expr");
			case _:
				throw "bodyless must be FFun";
		}

		// Explicit `buildFields` override (e.g. chained build macros).
		final customPos:Position = {file: "BuildTarget.hx", min: 0, max: 0};
		final customField:Field = {
			name: "injected",
			access: [APublic, AStatic],
			kind: FVar(null, {expr: EConst(CInt("99", null)), pos: customPos}),
			pos: customPos
		};
		final overrideTyper:MacroCallTyper = {
			context: built.typer.context,
			loader: built.typer.loader,
			buildTargetClass: built.mainClass,
			buildFields: [customField]
		};
		final overrideServices = MacroContextHostServices.forCall("BuildTarget.hx", null, overrideTyper);
		final overrideFields = MacroContextWire.readOptionalFields(MacroContextHostServices.handle(overrideServices, MacroContextWire.requestGetBuildFields()));
		require(overrideFields != null && overrideFields.length == 1 && overrideFields[0].name == "injected", "explicit buildFields override");
	}

	static function checkClassFieldOverloads():Void {
		// Exact `Issue3460` shape + static overload + `extern class` `overload` + plain method.
		final source = [
			"class MyClass {",
			"\t@:overload(function(x:Int):String {})",
			"\t@:overload(function(x:String, y:Bool):Int {})",
			"\tfunction test():Void {}",
			"\tpublic function plain():Int return 1;",
			"\t@:overload(function(a:Float):Float {})",
			"\tpublic static function statFn(a:Int):Int return a;",
			"}",
			"extern class ExtOverload {",
			"\toverload public function pick(a:Int):String;",
			"\toverload public function pick(a:String):Int;",
			"}",
			"class Holder {",
			"\tpublic static var my:MyClass;",
			"\tpublic static var ext:ExtOverload;",
			"}"
		].join("\n");
		final built = buildTyper("Holder", "Holder.hx", source, "Holder");
		final services = MacroContextHostServices.forCall("Holder.hx", null, built.typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));

		var capturedOverloadsRef:Null<Ref<Array<ClassField>>> = null;
		switch wire.typeof(macro Holder.my) {
			case TInst(c, _):
				final cls = c.get();
				final instFields = cls.fields.get();
				require(instFields.length == 2, "MyClass.fields must have 2 unique methods (test, plain), got " + instFields.length);
				final testField = instFields[0];
				require(testField.name == "test", "first field must be test, got " + testField.name);
				require(wire.toString(testField.type) == "() -> Void", "primary test type: " + wire.toString(testField.type));
				require(!testField.meta.has(":overload"), "typed ClassField.meta must not retain :overload");
				capturedOverloadsRef = testField.overloads;
				final overloads = testField.overloads.get();
				final overloadSummary = [for (cf in overloads) wire.toString(cf.type)].join(", ");
				// Exact assertion from `vendor/haxe/tests/unit/src/unit/issues/Issue3460.hx`!
				require(overloadSummary == "(x : Int) -> String, (x : String, y : Bool) -> Int", "Issue3460 overload string mismatch: " + overloadSummary);
				require(overloads[0].name == "test"
					&& overloads[0].overloads.get().length == 0, "overload entry has empty nested overloads");

				final plainField = instFields[1];
				require(plainField.name == "plain" && plainField.overloads.get().length == 0, "non-overloaded method has empty overloads");

				final statFields = cls.statics.get();
				require(statFields.length == 1 && statFields[0].name == "statFn", "MyClass.statics must have 1 method");
				final statOverloads = statFields[0].overloads.get();
				require(statOverloads.length == 1 && wire.toString(statOverloads[0].type) == "(a : Float) -> Float",
					"static @:overload mismatch: " + [for (cf in statOverloads) wire.toString(cf.type)].join(", "));
			case other:
				throw "expected TInst for Holder.my, got " + other;
		}

		// Extern `overload public function pick(...)` grouping parity.
		switch wire.typeof(macro Holder.ext) {
			case TInst(c, _):
				final extFields = c.get().fields.get();
				require(extFields.length == 1 && extFields[0].name == "pick", "ExtOverload must expose 1 primary pick field, got " + extFields.length);
				require(wire.toString(extFields[0].type) == "(a : Int) -> String", "primary pick type: " + wire.toString(extFields[0].type));
				final extOverloads = extFields[0].overloads.get();
				require(extOverloads.length == 1 && wire.toString(extOverloads[0].type) == "(a : String) -> Int",
					"extern overload mismatch: " + [for (cf in extOverloads) wire.toString(cf.type)].join(", "));
			case other:
				throw "expected TInst for Holder.ext, got " + other;
		}

		// Stale overload handle after a new call begins must be rejected cleanly.
		MacroContextHostServices.forCall("Holder.hx", null, built.typer);
		final staleMsg = try {
			capturedOverloadsRef.get();
			"";
		} catch (error:String) {
			error;
		};
		require(staleMsg.indexOf("is stale") >= 0, "stale overload handle must be rejected, got: " + staleMsg);
	}

	static function checkExpanderCallSiteThreading():Void {
		final source = [
			"class Macros {",
			"\tpublic static macro function pick(label:String):haxe.macro.Expr return macro null;",
			"}",
			"class Caller<K> {",
			"\tstatic function wrap(v:Int):String return \"\";",
			"\tpublic var fieldTyped:Float = Macros.pick(\"field\");",
			"\tpublic function run():Bool {",
			"\t\tvar s:String = Macros.pick(\"varTyped\");",
			"\t\tvar n:Null<Int> = Macros.pick(\"varNullInt\");",
			"\t\tvar u = Macros.pick(\"varUntyped\");",
			"\t\tvar dyn:Dynamic = Macros.pick(\"varDynamic\");",
			"\t\tvar dynStr:Dynamic<String> = Macros.pick(\"varDynamicString\");",
			"\t\tMacros.pick(\"stmt\");",
			"\t\tvar c = (Macros.pick(\"checkType\") : Int);",
			"\t\tvar nested:String = wrap(Macros.pick(\"nestedArg\"));",
			"\t\tvar closure = function() { return Macros.pick(\"innerReturn\"); };",
			"\t\tvar future:NotDefinedYet = Macros.pick(\"unresolvedHint\");",
			"\t\treturn Macros.pick(\"retBool\");",
			"\t}",
			"\tpublic function genericMethod<T>():Void {",
			"\t\tvar g:T = Macros.pick(\"varMethodParam\");",
			"\t}",
			"}"
		].join("\n");
		final parsed = ParserStage.parse(source, "Caller.hx");
		final resolved = new ResolvedModule("Caller", "Caller.hx", parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		final std = sys.FileSystem.absolutePath(M14Stage0StdPath.locate());
		final loader = new ModuleLoader([std], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([resolved]);

		final seen = new haxe.ds.StringMap<String>();
		final session:MacroRuntimeSession = {
			run: _ -> "ok",
			runHook: (_, _) -> {},
			runTypeNotFoundHook: (_, _) -> false,
			expandExpr: _ -> "null",
			expandSelected: (request:ExprMacroDispatchRequest) -> {
				final typer = request.getTyper();
				require(typer != null, "ExprMacroExpander must supply MacroCallTyper");
				final services = MacroContextHostServices.forCall(request.getFilePath(), null, typer, null, null, request.getArguments());
				final call = (wireReq:String) -> MacroContextHostServices.handle(services, wireReq);
				final wire = new MacroTypeWire(call);
				final args = MacroContextWire.readOptionalExprs(call(MacroContextWire.requestGetCallArguments()));
				require(args != null && args.length == 1, "expected 1 call argument for Macros.pick");
				final label = switch args[0].expr {
					case EConst(CString(text, _)): text;
					case other: throw "expected String arg, got " + other;
				};
				final local = wire.getLocalType();
				final expected = wire.getExpectedType();
				final localText = local == null ? "null" : wire.toString(local);
				final expectedText = expected == null ? "null" : wire.toString(expected);
				seen.set(label, localText + "|" + expectedText);
				return ExprMacroDispatchResult.Expanded(HxExpr.ENull);
			},
			loadProjectMacroPlugin: (_, _) -> [],
			loadInitMacroPlugin: (_, _) -> [],
			runInitDeclaration: (_, _) -> "ok",
			close: () -> {}
		};

		final expanded = ExprMacroExpander.expandResolvedModules([resolved], session, [], {index: index, loader: loader});
		require(expanded.expandedCount == 13, "expected 13 expanded calls, got " + expanded.expandedCount);
		require(seen.get("field") == "Caller<K>|Float", "field: " + seen.get("field"));
		require(seen.get("varTyped") == "Caller<K>|String", "varTyped: " + seen.get("varTyped"));
		require(seen.get("varNullInt") == "Caller<K>|Null<Int>", "varNullInt: " + seen.get("varNullInt"));
		require(seen.get("varUntyped") == "Caller<K>|Unknown<0>", "varUntyped: " + seen.get("varUntyped"));
		require(seen.get("varDynamic") == "Caller<K>|Dynamic", "varDynamic: " + seen.get("varDynamic"));
		require(seen.get("varDynamicString") == "Caller<K>|Dynamic<String>", "varDynamicString: " + seen.get("varDynamicString"));
		require(seen.get("varMethodParam") == "Caller<K>|genericMethod.T", "varMethodParam: " + seen.get("varMethodParam"));
		require(seen.get("stmt") == "Caller<K>|null", "stmt: " + seen.get("stmt"));
		require(seen.get("checkType") == "Caller<K>|Int", "checkType: " + seen.get("checkType"));
		require(seen.get("nestedArg") == "Caller<K>|null", "nestedArg must not inherit outer var type: " + seen.get("nestedArg"));
		require(seen.get("innerReturn") == "Caller<K>|null", "innerReturn must not inherit enclosing method return type: " + seen.get("innerReturn"));
		require(seen.get("unresolvedHint") == "Caller<K>|null", "unresolvedHint must degrade cleanly to null: " + seen.get("unresolvedHint"));
		require(seen.get("retBool") == "Caller<K>|Bool", "retBool: " + seen.get("retBool"));
	}

	static function checkStandaloneControlTargets():Void {
		final source = [
			"class ControlMacros {",
			"\tpublic static macro function probe(label:String, expr:haxe.macro.Expr):haxe.macro.Expr return macro null;",
			"}",
			"private class BaseNode { public function new() {} }",
			"private class LeftNode extends BaseNode {}",
			"private class RightNode extends BaseNode { public function new() super(); }",
			"class ControlCaller {",
			"\tpublic function run():Void {",
			"\t\tvar v:Null<Int> = 10;",
			'\t\tvar merged = { @:mergeBlock { var seed = 70; } ControlMacros.probe("merged", seed); seed; };',
			"\t\tControlMacros.probe(\"return\", v ?? return);",
			"\t\tControlMacros.probe(\"throw\", v ?? throw true);",
			"\t\tfor (i in 0...1) {",
			"\t\t\tControlMacros.probe(\"forBreak\", v ?? break);",
			"\t\t\tControlMacros.probe(\"forContinue\", v ?? continue);",
			"\t\t}",
			"\t\twhile (false) {",
			"\t\t\tControlMacros.probe(\"whileBreak\", v ?? break);",
			"\t\t}",
			"\t\tdo {",
			"\t\t\tControlMacros.probe(\"doContinue\", v ?? continue);",
			"\t\t} while (false);",
			"\t\tControlMacros.probe(\"parseIntReturn\", v ?? { Std.parseInt(return); });",
			"\t\tControlMacros.probe(\"callReturn\", v ?? { (return)(); });",
			"\t\tControlMacros.probe(\"arrayReturn\", v ?? { final arr = []; arr[return]; v; });",
			"\t\tControlMacros.probe(\"switchReturn\", v ?? { switch (return) { case _: null; } v; });",
			"\t\tControlMacros.probe(\"tryCatchReturn\", v ?? { try { throw null; } catch (e) { return; } v; });",
			"\t\tControlMacros.probe(\"tryBareReturn\", v ?? { try { return; } v; });",
			"\t\tControlMacros.probe(\"doLoopReturn\", v ?? { do { break; return; } while (true); v; });",
			"\t\tControlMacros.probe(\"coalPrec\", 0 != 1 ?? 2);",
			"\t\tfinal maybeFloat:Null<Float> = null;",
			"\t\tfinal maybeInt:Null<Int> = null;",
			"\t\tControlMacros.probe(\"coalFloatInt\", maybeFloat ?? 0);",
			"\t\tControlMacros.probe(\"coalFloatNullInt\", maybeFloat ?? maybeInt);",
			"\t\tfinal leftNode:Null<LeftNode> = null;",
			"\t\tfinal rightNode:RightNode = new RightNode();",
			"\t\tControlMacros.probe(\"coalSiblings\", leftNode ?? rightNode);",
			"\t\tfinal maybeStrings:Null<Array<String>> = null;",
			"\t\tControlMacros.probe(\"coalEmptyArray\", maybeStrings ?? []);",
			"\t}",
			"}"
		].join("\n");
		final parsed = ParserStage.parse(source, "ControlCaller.hx");
		final resolved = new ResolvedModule("ControlCaller", "ControlCaller.hx", parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		final std = sys.FileSystem.absolutePath(M14Stage0StdPath.locate());
		final loader = new ModuleLoader([std], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([resolved]);

		final seen = new haxe.ds.StringMap<String>();
		final session:MacroRuntimeSession = {
			run: _ -> "ok",
			runHook: (_, _) -> {},
			runTypeNotFoundHook: (_, _) -> false,
			expandExpr: _ -> "null",
			expandSelected: (request:ExprMacroDispatchRequest) -> {
				final typer = request.getTyper();
				require(typer != null, "ExprMacroExpander must supply MacroCallTyper");
				final services = MacroContextHostServices.forCall(request.getFilePath(), null, typer, null, null, request.getArguments());
				final call = (wireReq:String) -> MacroContextHostServices.handle(services, wireReq);
				final wire = new MacroTypeWire(call);
				final args = MacroContextWire.readOptionalExprs(call(MacroContextWire.requestGetCallArguments()));
				require(args != null && args.length == 2, "expected 2 call arguments for ControlMacros.probe");
				final label = switch args[0].expr {
					case EConst(CString(text, _)): text;
					case other: throw "expected String arg, got " + other;
				};
				final typed = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, args[1]);
				if (label == "merged")
					require(wire.toString(wire.typeof(args[1])) == "Int", "typeof lost the merged local");
				seen.set(label, wire.toString(typed.t));
				return ExprMacroDispatchResult.Expanded(HxExpr.ENull);
			},
			loadProjectMacroPlugin: (_, _) -> [],
			loadInitMacroPlugin: (_, _) -> [],
			runInitDeclaration: (_, _) -> "ok",
			close: () -> {}
		};

		final expanded = ExprMacroExpander.expandResolvedModules([resolved], session, [], {index: index, loader: loader});
		require(expanded.expandedCount == 19, "expected 19 expanded calls, got " + expanded.expandedCount);
		require(seen.get("merged") == "Int", "typeExpr lost the merged local");
		for (label in [
			"return",
			"throw",
			"forBreak",
			"forContinue",
			"whileBreak",
			"doContinue",
			"parseIntReturn",
			"callReturn",
			"arrayReturn",
			"switchReturn",
			"tryCatchReturn",
			"tryBareReturn",
			"doLoopReturn"
		])
			require(seen.exists(label) && seen.get(label).length > 0, "expected typed result for " + label + ", got " + seen.get(label));
		require(seen.get("coalSiblings") == "_ControlCaller.BaseNode",
			"LeftNode ?? RightNode must join to common superclass _ControlCaller.BaseNode, got " + seen.get("coalSiblings"));
		require(seen.get("coalPrec") == "Bool", "0 != 1 ?? 2 must group as 0 != (1 ?? 2) : Bool, got " + seen.get("coalPrec"));
		require(seen.get("coalFloatInt") == "Float", "Null<Float> ?? 0 must type as Float, got " + seen.get("coalFloatInt"));
		require(seen.get("coalFloatNullInt") == "Null<Float>", "Null<Float> ?? Null<Int> must type as Null<Float>, got " + seen.get("coalFloatNullInt"));
		require(seen.get("coalEmptyArray") == "Array<String>", "Null<Array<String>> ?? [] must type as Array<String>, got " + seen.get("coalEmptyArray"));
	}

	static function buildTyper(modulePath:String, filePath:String, source:String, classFullName:String):{
		typer:MacroCallTyper,
		index:TyperIndex,
		mainClass:HxClassDecl
	} {
		final parsed = ParserStage.parse(source, filePath);
		final resolved = new ResolvedModule(modulePath, filePath, parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		final std = sys.FileSystem.absolutePath(M14Stage0StdPath.locate());
		final loader = new ModuleLoader([std], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([resolved]);
		final decl = parsed.getDecl();
		final packagePath = HxModuleDecl.getPackagePath(decl);
		final directives = HxModuleDecl.getDirectives(decl);
		final resolvedDirectives = TyperStage.resolveModuleDirectives(directives, packagePath, modulePath, index, loader);
		final context = new TyperContext(index, filePath, modulePath, packagePath, directives, classFullName, loader, resolvedDirectives);
		return {
			typer: {context: context, loader: loader},
			index: index,
			mainClass: HxModuleDecl.getMainClass(decl)
		};
	}

	static function formatImports(imports:Array<ImportExpr>):String {
		return [
			for (entry in imports)
				Std.string(entry.mode) + ":" + [for (part in entry.path) part.name].join(".")
		].join("; ");
	}
}
