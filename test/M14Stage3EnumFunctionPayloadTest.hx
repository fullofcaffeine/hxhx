import haxe.macro.Expr;
import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroTypeWire;
import sys.FileSystem;
import sys.io.File;

/**
	Comprehensive Stage3 OCaml, `MacroTypeWire`, and `CallableProgram` verification for function-typed
	enum payloads (`TLazy` shape and general callable enum constructors/patterns).

	Covers:
	- `HelperMacros.isNullable`-shaped recursive `haxe.macro.Type` matching (`TAbstract` extractor
	  with guard -> `SGuardedSwitch`, `TType` typedef following, `TLazy(f)` resolution) plus
	  `ESwitch`, `SSwitch`, `TLazy(_)`, and nested `TLazy(() -> TLazy(...))`.
	- Zero-arg, void-arg, and multi-arg function payloads with left-to-right effect order, `Void`
	  return coercion, `Bool -> Dynamic` return boxing, nested arrow types `(Int->Bool)->String`, and
	  array parameter `Array<Int>->Int`.
	- Nullable/optional function payloads (`Null<Int->Int>`, `?cb:Int->String`, `Null<()->Int>`
	  into `Null<Void->Void>` preserving `null`, trailing optional parameters `(Int, ?Int)->Int` and
	  `(Int, ?String)->String` extracted and called with omitted args), plus mutable pattern
	  captures inside `SSwitch` and `SGuardedSwitch`.
	- Expression/block lambdas, static method refs, bound instance methods, `Type.enumConstructor`,
	  `Type.enumIndex`, `Type.enumParameters`, `Type.enumEq`, `Std.string`, and `Reflect.callMethod`.
	- `Stage3OcamlCallableSelection` isolation when enum function payloads exist separately vs
	  rejecting factories/consumers wired into function-typed enum payloads.
	- Fail-closed diagnostics for rest-parameter and `?Bool` function payloads, `haxe.Constraints.Function`,
	  `Stage3OcamlEnums.call` ownership checks, and `MacroTypeWire` `TLazy` forcing/cycle/depth guards.
**/
class M14Stage3EnumFunctionPayloadTest {
	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_stage3_enum_function_payload_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(root);
		try {
			verifyFullRuntimeParity(root);
			verifyCallableSelectionAndProgram(root);
			verifyOwnershipControls(root);
			verifyNegatives(root);
			verifyMacroTypeWireLazy(root);
		} catch (error:haxe.Exception) {
			deleteRecursive(root);
			throw error;
		}
		deleteRecursive(root);
		Sys.println("M14_STAGE3_ENUM_FUNCTION_PAYLOAD:PASS");
	}

	static function verifyFullRuntimeParity(root:String):Void {
		final srcDir = root + "/runtime/src";
		FileSystem.createDirectory(srcDir);
		File.saveContent(srcDir + "/MacroTypeProbe.hx", macroTypeProbeSource());
		File.saveContent(srcDir + "/Main.hx", runtimeParitySource());
		final expected = runUpstream(srcDir);
		final compiled = compileWithStage3(root + "/runtime", srcDir);
		require(compiled.code == 0, "Stage3 compilation of enum function payload suite failed:\n" + compiled.output);
		final actual = runBinary(root + "/runtime/out/out.exe");
		require(actual == expected, "runtime output differs from upstream haxe:\n--- actual ---\n"
			+ actual
			+ "\n--- expected ---\n"
			+ expected);
	}

	static function verifyCallableSelectionAndProgram(root:String):Void {
		// 1. Disconnected CallableProgram factory (`main` -> `factory()`) alongside a separate
		// method (`Helper.runEnum():Int`) that uses a function-typed enum payload:
		// `select` keeps `factory` and `main`, excludes `runEnum`, and execution matches upstream.
		final isolatedSource = [
			"enum Unary {",
			"\tFn(f:Int->Int);",
			"}",
			"class Helper {",
			"\tpublic static function runEnum(x:Int):Int {",
			"\t\tfinal u = Unary.Fn(n -> n * 2);",
			"\t\treturn switch u {",
			"\t\t\tcase Fn(f): f(x);",
			"\t\t};",
			"\t}",
			"}",
			"class Main {",
			"\tstatic function factory():Int->Int return x -> x + 1;",
			"\tstatic function main():Void {",
			"\t\tfinal cb = factory();",
			"\t\tfinal total = cb(7) * 100 + Helper.runEnum(6);",
			"\t\tif (total != 812) throw \"unexpected\";",
			"\t}",
			"}"
		].join("\n");
		final isolatedTyped = typeMinimal(isolatedSource);
		final isolatedSelected = backend.ocaml.Stage3OcamlCallableSelection.select([isolatedTyped]).map(m -> m.fieldName);
		require(isolatedSelected.indexOf("factory") >= 0
			&& isolatedSelected.indexOf("main") >= 0
			&& isolatedSelected.indexOf("runEnum") < 0,
			"expected disconnected CallableProgram component [factory, main] without runEnum, got: " + isolatedSelected.join(","));

		final isoSrc = root + "/callable_iso/src";
		FileSystem.createDirectory(isoSrc);
		File.saveContent(isoSrc + "/Main.hx", isolatedSource);
		final isoExpected = runUpstream(isoSrc);
		final isoBuilt = compileWithStage3(root + "/callable_iso", isoSrc);
		require(isoBuilt.code == 0, "isolated CallableProgram + function enum failed to build:\n" + isoBuilt.output);
		require(isoExpected == ""
			&& runBinary(root + "/callable_iso/out/out.exe") == isoExpected, "isolated CallableProgram output mismatch");

		// 2. When a caller consumes `factory()` AND directly constructs an enum function payload,
		// `select` must reject the caller and `factory` because closures inside `CallableProgram`
		// carry `(fn, id)` view tuples while enum payloads store raw OCaml closures.
		final mixedCallerSource = [
			"enum Unary {",
			"\tFn(f:Int->Int);",
			"}",
			"class Main {",
			"\tstatic function factory():Int->Int return x -> x + 1;",
			"\tstatic function runEnum(u:Unary, x:Int):Int {",
			"\t\treturn switch u {",
			"\t\t\tcase Fn(f): f(x);",
			"\t\t};",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tfinal cb = factory();",
			"\t\tfinal out = cb(7) + runEnum(Fn(n -> n * 2), 6);",
			"\t\tif (out != 20) throw \"unexpected\";",
			"\t}",
			"}"
		].join("\n");
		final mixedTyped = typeMinimal(mixedCallerSource);
		final mixedSelected = backend.ocaml.Stage3OcamlCallableSelection.select([mixedTyped]).map(m -> m.fieldName);
		require(mixedSelected.length == 0, "caller mixing CallableProgram factory and enum function constructor must be rejected: " + mixedSelected.join(","));

		// 3. Factory whose callable flows into an enum constructor, and consumer that extracts from one:
		// `select` must reject both so CallableProgram tuple pairs cannot cross into enum Obj.t slots.
		final connectedSource = [
			"enum Unary {",
			"\tFn(f:Int->Int);",
			"}",
			"class Main {",
			"\tstatic function factory():Int->Int return x -> x + 1;",
			"\tstatic function buildEnum():Unary return Fn(factory());",
			"\tstatic function extractAndCall():Int {",
			"\t\treturn switch buildEnum() {",
			"\t\t\tcase Fn(f): f(10);",
			"\t\t};",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tfinal out = extractAndCall();",
			"\t\tif (out != 11) throw \"unexpected\";",
			"\t}",
			"}"
		].join("\n");
		final connectedTyped = typeMinimal(connectedSource);
		final connectedSelected = backend.ocaml.Stage3OcamlCallableSelection.select([connectedTyped]).map(m -> m.fieldName);
		require(connectedSelected.length == 0,
			"connected CallableProgram factory/consumer must be rejected when touching function-payload enum: " + connectedSelected.join(","));

		final connSrc = root + "/callable_conn/src";
		FileSystem.createDirectory(connSrc);
		File.saveContent(connSrc + "/Main.hx", connectedSource);
		final connExpected = runUpstream(connSrc);
		final connBuilt = compileWithStage3(root + "/callable_conn", connSrc);
		require(connBuilt.code == 0, "connected factory -> function enum failed to build:\n" + connBuilt.output);
		require(connExpected == ""
			&& runBinary(root + "/callable_conn/out/out.exe") == connExpected, "connected factory -> function enum output mismatch");
	}

	static function verifyOwnershipControls(root:String):Void {
		final source = [
			"enum FnBox {",
			"\tUnary(f:Int->Int);",
			"\tBinary(f:(Int, String)->Bool);",
			"}",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal u = Unary(x -> x + 1);",
			"\t\tfinal b = Binary((x, s) -> s.length > x);",
			"\t\tif (u == b) throw \"unexpected\";",
			"\t}",
			"}"
		].join("\n");
		final prepared = typeWithCoreLoader(source, root + "/ownership");
		final catalog = new backend.ocaml.Stage3OcamlEnums(name -> name.toLowerCase(), value -> '"' + value + '"');
		final classes = prepared.getBackendProjection().getClasses();
		for (owner in classes)
			catalog.add(owner, "Main_" + HxClassDecl.getName(owner.getDeclaration()), "");
		catalog.validate();
		final names = new backend.ocaml.Stage3OcamlLocalNames(new TypedBackendLocalCatalog([]), false, name -> name);
		var checked = false;
		for (owner in classes) {
			final facts = owner.requireSemanticFacts();
			for (constructor in facts.copyEnumConstructors()) {
				switch constructor.member {
					case Callable(method) if (constructor.name == "Unary"):
						final operand:HxExpr = EIdent("cb");
						final target = method.arguments[0].semanticType;
						final expr = TypedExpr.localRead("cb", target, null);
						final selected:TypedExactEnumConstructorSource.TypedExactEnumConstructorCall = {
							owner: facts.getClassIdentity(),
							modulePath: facts.getModuleIdentity(),
							declaration: method.canonicalIdentity,
							constructor: constructor.name,
							callee: EIdent("ignored"),
							arguments: [operand]
						};
						rejectOwnership(() -> catalog.call(selected, _ -> "cb", names, _ -> null));
						final wrongDest = new TypedBackendCallArgument("owner", "rev", expr, operand, TyType.fromHintText("Int"));
						rejectOwnership(() -> catalog.call(selected, _ -> "cb", names, _ -> wrongDest));
						final copied = new TypedBackendCallArgument("owner", "rev", expr, EIdent("cb"), target);
						rejectOwnership(() -> catalog.call(selected, _ -> "cb", names, _ -> copied));
						final unknownType = new TypedBackendCallArgument("owner", "rev", TypedExpr.localRead("cb", TyType.unknown(), null), operand, target);
						rejectOwnership(() -> catalog.call(selected, _ -> "cb", names, _ -> unknownType));
						final exact = new TypedBackendCallArgument("owner", "rev", expr, operand, target);
						final rendered = catalog.call(selected, _ -> "cb", names, _ -> exact);
						require(rendered.length > 0, "valid function enum operand should render cleanly");
						checked = true;
					case _:
				}
			}
		}
		require(checked, "ownership controls did not locate Unary constructor");
	}

	static function rejectOwnership(action:Void->String):Void {
		var message = "";
		try
			action()
		catch (error:String)
			message = error;
		require(message == "OCaml function enum argument requires its exact typed operand and destination", "unexpected ownership failure: " + message);
	}

	static function verifyNegatives(root:String):Void {
		final baseDecl = [
			"enum BadFns {",
			"\tNone;",
			"\tRest(f:(...Int)->Void);",
			"\tOptBool(f:(?b:Bool)->Void);",
			"\tConstraint(f:haxe.Constraints.Function);",
			"}",
			"class Main {",
			"\tstatic function wild(v:BadFns):String {",
			"\t\treturn switch v {",
			"\t\t\tcase None: \"n\";",
			"\t\t\tcase Rest(_): \"r\";",
			"\t\t\tcase OptBool(_): \"o\";",
			"\t\t\tcase Constraint(_): \"c\";",
			"\t\t};",
			"\t}",
			"\tstatic function main() {",
			"\t\tfinal kept = wild(None);",
			"\t\tif (kept != \"n\") throw kept;",
			"\t\tUSE",
			"\t}",
			"}"
		].join("\n");

		final okDir = root + "/neg_wild/src";
		FileSystem.createDirectory(okDir);
		File.saveContent(okDir + "/Main.hx", StringTools.replace(baseDecl, "USE", ""));
		final ok = compileWithStage3(root + "/neg_wild", okDir);
		require(ok.code == 0 && runBinary(root + "/neg_wild/out/out.exe") == "",
			"declaring + wildcard matching unsupported function payloads must still build:\n" + ok.output);

		final cases:Array<{name:String, use:String, fragment:String}> = [
			{
				name: "rest_call",
				use: "Rest(function(...xs:Int) {});",
				fragment: "OCaml enum rest-parameter function payload is not implemented"
			},
			{
				name: "rest_bind",
				use: "switch (null : BadFns) { case Rest(f): f(1); case _: }",
				fragment: "OCaml enum rest-parameter function payload is not implemented"
			},
			{
				name: "opt_bool_call",
				use: "OptBool((?b:Bool) -> {});",
				fragment: "OCaml enum function optional parameter has no native null slot"
			},
			{
				name: "opt_bool_bind",
				use: "switch (null : BadFns) { case OptBool(f): f(true); case _: }",
				fragment: "OCaml enum function optional parameter has no native null slot"
			},
			{
				name: "fn_constraint_call",
				use: "Constraint(() -> {});",
				fragment: "OCaml enum payload representation is not implemented"
			},
			{
				name: "fn_constraint_bind",
				use: "switch (null : BadFns) { case Constraint(f): final g = f; case _: }",
				fragment: "OCaml enum payload representation is not implemented"
			}
		];
		for (c in cases) {
			final dir = root + "/neg_" + c.name + "/src";
			FileSystem.createDirectory(dir);
			File.saveContent(dir + "/Main.hx", StringTools.replace(baseDecl, "USE", c.use));
			final built = compileWithStage3(root + "/neg_" + c.name, dir);
			require(built.code != 0 && built.output.indexOf(c.fragment) >= 0,
				c.name
				+ " expected diagnostic containing <"
				+ c.fragment
				+ ">, got:\n"
				+ built.output);
		}
	}

	static function verifyMacroTypeWireLazy(root:String):Void {
		final wireDir = root + "/macro_wire";
		FileSystem.createDirectory(wireDir);
		final mainPath = wireDir + "/Main.hx";
		final source = [
			"class Main {",
			"\tpublic static var n:Int = 1;",
			"\tpublic static var s:String = \"x\";",
			"}"
		].join("\n");
		File.saveContent(mainPath, source);
		final typer = M14MacroContextTypeTest.typerAt(mainPath);
		MacroState.reset();
		final services = MacroContextHostServices.forCall(mainPath, null, typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));

		final intType = wire.typeof(macro Main.n);
		final strType = wire.typeof(macro Main.s);
		final lazyInt:haxe.macro.Type = TLazy(() -> intType);
		final nestedLazyStr:haxe.macro.Type = TLazy(() -> TLazy(() -> strType));
		require(wire.toString(lazyInt) == "Int", "MacroTypeWire must force TLazy(() -> Int)");
		require(wire.toString(nestedLazyStr) == "String", "MacroTypeWire must force nested TLazy");

		// A shared TLazy node in two non-cyclic DAG positions must succeed cleanly.
		final namedDag:haxe.macro.Type = TFun([{name: "a", opt: false, t: lazyInt}], lazyInt);
		require(wire.toString(namedDag) == "(a : Int) -> Int", "MacroTypeWire must allow non-cyclic named DAG TLazy reuse: " + wire.toString(namedDag));
		final unnamedDag:haxe.macro.Type = TFun([{name: "", opt: false, t: lazyInt}], lazyInt);
		require(wire.toString(unnamedDag) == "Int -> Int", "MacroTypeWire must allow non-cyclic DAG TLazy reuse: " + wire.toString(unnamedDag));

		// Error guards: null thunk, resolved null, direct cycle, and exceeded nesting depth.
		requireThrown(() -> wire.toString(TLazy(null)), "TLazy thunk cannot be null", "null thunk");
		requireThrown(() -> wire.toString(TLazy(() -> null)), "TLazy thunk returned null", "null result");
		var cyclic:Null<haxe.macro.Type> = null;
		cyclic = TLazy(() -> cyclic);
		requireThrown(() -> wire.toString(cyclic), "cyclic plugin-local TLazy", "cyclic thunk");

		var deep:haxe.macro.Type = intType;
		for (_ in 0...70) {
			final next = deep;
			deep = TLazy(() -> next);
		}
		requireThrown(() -> wire.toString(deep), "TLazy nesting exceeds depth limit", "deep TLazy chain");
	}

	static function requireThrown(run:Void->Void, expectedFragment:String, label:String):Void {
		var message:Null<String> = null;
		try {
			run();
		} catch (error:String) {
			message = error;
		}
		require(message != null && message.indexOf(expectedFragment) >= 0,
			label
			+ ": expected exception containing <"
			+ expectedFragment
			+ ">, got: "
			+ message);
	}

	static function macroTypeProbeSource():String {
		return [
			"import haxe.macro.Type;",
			"",
			"typedef TypeAlias = Type;",
			"",
			"class MacroTypeProbe {",
			"\t// HelperMacros.isNullable shape: guarded switch with TAbstract extractor + typedef + TLazy.",
			"\tpublic static function isNullable(t:Type):Bool {",
			"\t\treturn switch t {",
			"\t\t\tcase TAbstract(_.get() => {pack: [], name: \"Null\"}, _): true;",
			"\t\t\tcase TType(defRef, _): isNullable(defRef.get().type);",
			"\t\t\tcase TLazy(f): isNullable(f());",
			"\t\t\tcase _: false;",
			"\t\t};",
			"\t}",
			"",
			"\tpublic static function lazyKindExpr(t:TypeAlias):String {",
			"\t\treturn switch t {",
			"\t\t\tcase TLazy(f): \"expr:\" + lazyKindExpr(f());",
			"\t\t\tcase TDynamic(_): \"dyn\";",
			"\t\t\tcase TInst(c, _): \"inst:\" + c.toString();",
			"\t\t\tcase _: \"other\";",
			"\t\t};",
			"\t}",
			"",
			"\tpublic static function run():Void {",
			"\t\tfinal absNull:AbstractType = {pack: [], name: \"Null\", module: \"StdTypes\", pos: cast {file: \"a\", min: 0, max: 0}, isPrivate: false, isExtern: false, params: [], meta: null, doc: null, exclude: () -> {}, type: TDynamic(null), impl: null, binops: [], unops: [], from: [], to: [], array: [], resolve: null, resolveWrite: null};",
			"\t\tfinal absInt:AbstractType = {pack: [], name: \"Int\", module: \"StdTypes\", pos: cast {file: \"a\", min: 0, max: 0}, isPrivate: false, isExtern: false, params: [], meta: null, doc: null, exclude: () -> {}, type: TDynamic(null), impl: null, binops: [], unops: [], from: [], to: [], array: [], resolve: null, resolveWrite: null};",
			"\t\tfinal tNullInt = TAbstract({get: () -> absNull, toString: () -> \"Null\"}, [TAbstract({get: () -> absInt, toString: () -> \"Int\"}, [])]);",
			"\t\tfinal tInt = TAbstract({get: () -> absInt, toString: () -> \"Int\"}, []);",
			"\t\tfinal defNull:DefType = {pack: [], name: \"MaybeInt\", module: \"M\", pos: cast {file: \"a\", min: 0, max: 0}, isPrivate: false, isExtern: false, params: [], meta: null, doc: null, exclude: () -> {}, type: tNullInt};",
			"\t\tSys.println(\"isNullable_lazy_true:\" + isNullable(TLazy(() -> TLazy(() -> TType({get: () -> defNull, toString: () -> \"MaybeInt\"}, [])))));",
			"\t\tSys.println(\"isNullable_lazy_false:\" + isNullable(TLazy(() -> tInt)));",
			"\t\tfinal clsRef:Ref<ClassType> = {get: () -> throw \"no\", toString: () -> \"Box\"};",
			"\t\tSys.println(lazyKindExpr(TLazy(() -> TLazy(() -> TInst(clsRef, [])))));",
			"\t\tfinal wild = switch TLazy(() -> TDynamic(null)) { case TLazy(_): \"wild\"; case _: \"no\"; };",
			"\t\tSys.println(wild);",
			"\t}",
			"}"
		].join("\n");
	}

	static function runtimeParitySource():String {
		return [
			"typedef VoidThunk = Void->Void;",
			"",
			"enum Callback {",
			"\tZero(f:()->Int);",
			"\tUnit(f:Void->Void);",
			"\tUnary(f:Int->Int);",
			"\tDynBool(f:Int->Dynamic);",
			"\tNested(f:(Int->Bool)->String);",
			"\tArrFn(f:Array<Int>->Int);",
			"\tOrdered(f:(Int, String)->Bool);",
			"\tNullableFn(f:Null<Int->Int>);",
			"\tOptFn(?cb:Int->String);",
			"\tOptVoid(?cb:VoidThunk);",
			"\tOptTrailInt(f:(Int, ?Int)->Int);",
			"\tOptTrailStr(f:(Int, ?String)->String);",
			"\tMulti(a:Int, f:Int->Int, tag:String);",
			"}",
			"",
			"class Receiver {",
			"\tfinal bias:Int;",
			"\tpublic function new(bias:Int) {",
			"\t\tthis.bias = bias;",
			"\t}",
			"\tpublic function getBias():Int {",
			"\t\treturn bias;",
			"\t}",
			"\tpublic function combine(x:Int, label:String):Bool {",
			"\t\treturn x + bias > label.length;",
			"\t}",
			"}",
			"",
			"class Main {",
			"\tstatic var log:Array<String> = [];",
			"",
			"\tstatic function staticZero():Int return 77;",
			"\tstatic function staticMulAdd(a:Int, s:String):Bool return a * 2 == s.length;",
			"\tstatic function optIntImpl(x:Int, ?y:Int):Int return x + (y == null ? 100 : y);",
			"\tstatic function staticOptStr(x:Int, ?s:String):String return s == null ? \"missing:\" + x : s + \":\" + x;",
			"",
			"\tstatic function guardedMutate(c:Callback, flag:Bool):Int {",
			"\t\tvar out = 0;",
			"\t\tswitch c {",
			"\t\t\tcase Unary(f) if (flag):",
			"\t\t\t\tfinal initial = f(2);",
			"\t\t\t\tf = x -> x + 50;",
			"\t\t\t\tout = initial + f(3);",
			"\t\t\tcase Unary(f):",
			"\t\t\t\tf = x -> x + 10;",
			"\t\t\t\tout = f(1);",
			"\t\t\tcase _:",
			"\t\t\t\tout = -1;",
			"\t\t}",
			"\t\treturn out;",
			"\t}",
			"",
			"\tstatic function stmtMutate(c:Callback):Int {",
			"\t\tvar out = 0;",
			"\t\tswitch c {",
			"\t\t\tcase Unary(f):",
			"\t\t\t\tfinal first = f(4);",
			"\t\t\t\tf = x -> x * 10;",
			"\t\t\t\tout = first + f(5);",
			"\t\t\tcase _:",
			"\t\t\t\tout = -1;",
			"\t\t}",
			"\t\treturn out;",
			"\t}",
			"",
			"\tstatic function stepInt(label:String, value:Int):Int {",
			"\t\tlog.push(label);",
			"\t\treturn value;",
			"\t}",
			"",
			"\tstatic function stepStr(label:String, value:String):String {",
			"\t\tlog.push(label);",
			"\t\treturn value;",
			"\t}",
			"",
			"\tstatic function stepOrd(label:String, value:(Int, String)->Bool):(Int, String)->Bool {",
			"\t\tlog.push(label);",
			"\t\treturn value;",
			"\t}",
			"",
			"\tstatic function main() {",
			"\t\tMacroTypeProbe.run();",
			"",
			"\t\t// Arities, evaluation order, Void return coercion, Dynamic Bool boxing, nested arrows, Array<Int>.",
			"\t\tvar unitCount = 0;",
			"\t\tfinal returnsInt:()->Int = () -> { unitCount += 10; return 99; };",
			"\t\tswitch Unit(returnsInt) {",
			"\t\t\tcase Unit(f): f();",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch Zero(() -> 42) {",
			"\t\t\tcase Zero(f): Sys.println(\"zero:\" + unitCount + \":\" + f());",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch DynBool((x:Int) -> x > 2) {",
			"\t\t\tcase DynBool(f): Sys.println(\"dynbool:\" + Std.string(f(5)) + \":\" + Std.string(f(1)));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch Nested(pred -> pred(4) ? \"yes\" : \"no\") {",
			"\t\t\tcase Nested(f): Sys.println(\"nested:\" + f(x -> x > 2));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch ArrFn(arr -> arr.length + arr[0]) {",
			"\t\t\tcase ArrFn(f): Sys.println(\"arrfn:\" + f([10, 20, 30]));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tlog = [];",
			"\t\tfinal ord = Ordered(stepOrd(\"ctor\", (n:Int, s:String) -> {",
			"\t\t\tlog.push(\"body:\" + n + \":\" + s);",
			"\t\t\treturn n == s.length;",
			"\t\t}));",
			"\t\tswitch ord {",
			"\t\t\tcase Ordered(f):",
			"\t\t\t\tfinal res = f(stepInt(\"arg0\", 3), stepStr(\"arg1\", \"hey\"));",
			"\t\t\t\tSys.println(\"ordered:\" + res + \":\" + log.join(\",\"));",
			"\t\t\tcase _:",
			"\t\t}",
			"",
			"\t\t// Nullable/optional payloads & null preservation during signature coercion.",
			"\t\tswitch NullableFn(null) {",
			"\t\t\tcase NullableFn(f): Sys.println(\"nullfn:\" + (f == null));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch NullableFn(x -> x + 3) {",
			"\t\t\tcase NullableFn(f): Sys.println(\"nonnullfn:\" + (f == null ? -1 : f(4)));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch OptFn() {",
			"\t\t\tcase OptFn(null): Sys.println(\"opt_omit_null\");",
			"\t\t\tcase OptFn(_): Sys.println(\"opt_omit_bad\");",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch OptFn(null) {",
			"\t\t\tcase OptFn(f): Sys.println(\"opt_explicit_null:\" + (f == null));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch OptFn(x -> \"v\" + x) {",
			"\t\t\tcase OptFn(f): Sys.println(\"opt_supplied:\" + (f == null ? \"nil\" : f(8)));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tvar side = 0;",
			"\t\tfinal optIntProducer:Null<()->Int> = null;",
			"\t\tswitch OptVoid(optIntProducer) {",
			"\t\t\tcase OptVoid(cb): Sys.println(\"optvoid_null:\" + (cb == null));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tfinal nonNullProducer:Null<()->Int> = () -> { side++; return 123; };",
			"\t\tswitch OptVoid(nonNullProducer) {",
			"\t\t\tcase OptVoid(cb):",
			"\t\t\t\tcb();",
			"\t\t\t\tSys.println(\"optvoid_nonnull:\" + side);",
			"\t\t\tcase _:",
			"\t\t}",
			"",
			"\t\t// Extracted function with trailing optional parameter.",
			"\t\tswitch OptTrailInt(optIntImpl) {",
			"\t\t\tcase OptTrailInt(f): Sys.println(\"trail_int:\" + f(7) + \":\" + f(7, 5));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch OptTrailStr(staticOptStr) {",
			"\t\t\tcase OptTrailStr(f): Sys.println(\"trail_str:\" + f(9) + \":\" + f(9, \"ok\"));",
			"\t\t\tcase _:",
			"\t\t}",
			"",
			"\t\t// Mutable pattern captures across SGuardedSwitch and SSwitch.",
			"\t\tSys.println(\"guard_mut:\" + guardedMutate(Unary(x -> x * 3), true) + \":\" + guardedMutate(Unary(x -> x * 3), false));",
			"\t\tSys.println(\"stmt_mut:\" + stmtMutate(Unary(x -> x + 1)));",
			"",
			"\t\t// Callables: block lambda, static method ref, bound instance method ref, multi-slot payload.",
			"\t\tfinal blockFn = function(x:Int):Int { final y = x + 2; return y * 4; };",
			"\t\tswitch Unary(blockFn) {",
			"\t\t\tcase Unary(f): Sys.println(\"block:\" + f(3));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch Zero(staticZero) {",
			"\t\t\tcase Zero(f): Sys.println(\"static_zero:\" + f());",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch Ordered(staticMulAdd) {",
			"\t\t\tcase Ordered(f): Sys.println(\"static_multi:\" + f(2, \"abcd\"));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tfinal recv = new Receiver(5);",
			"\t\tswitch Zero(recv.getBias) {",
			"\t\t\tcase Zero(f): Sys.println(\"inst_zero:\" + f());",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch Ordered(recv.combine) {",
			"\t\t\tcase Ordered(f): Sys.println(\"inst_multi:\" + f(1, \"abcd\") + \":\" + f(0, \"abcd\"));",
			"\t\t\tcase _:",
			"\t\t}",
			"\t\tswitch Multi(10, x -> x + 1, \"end\") {",
			"\t\t\tcase Multi(a, f, t): Sys.println(\"multi:\" + a + \":\" + f(2) + \":\" + t);",
			"\t\t\tcase _:",
			"\t\t}",
			"",
			"\t\t// Reflection & enumEq.",
			"\t\tfinal f1:Int->Int = x -> x + 9;",
			"\t\tfinal f2:Int->Int = x -> x + 9;",
			"\t\tfinal e1 = Unary(f1);",
			"\t\tfinal e1b = Unary(f1);",
			"\t\tfinal e2 = Unary(f2);",
			"\t\tSys.println(\"ctor:\" + Type.enumConstructor(e1) + \":\" + Type.enumIndex(e1));",
			"\t\tfinal params = Type.enumParameters(e1);",
			"\t\tSys.println(\"params:\" + params.length + \":\" + Reflect.callMethod(null, params[0], [6]));",
			"\t\tSys.println(\"eq:\" + Type.enumEq(e1, e1b) + \":\" + Type.enumEq(e1, e2) + \":\" + Type.enumEq(OptFn(), OptFn(null)));",
			"\t\tSys.println(\"str_prefix:\" + StringTools.startsWith(Std.string(e1), \"Unary(\"));",
			"\t}",
			"}"
		].join("\n");
	}

	static function typeMinimal(source:String):TypedModule {
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		return TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
	}

	static function typeWithCoreLoader(source:String, root:String):TypedModule {
		FileSystem.createDirectory(root);
		final path = root + "/Main.hx";
		File.saveContent(path, source);
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: root});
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
