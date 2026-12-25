import backend.js.JsExprEmitter;
import backend.js.JsFunctionScope;
import backend.js.JsSwitchPatternLowering;
import haxe.ds.StringMap;
import sys.FileSystem;
import sys.io.File;

/**
	Verify multi-source `POr` switch bindings and fail-closed `PExtractor` handling in
	`backend.js.JsSwitchPatternLowering` against upstream Haxe 4.3.7 under `node --use-strict`.
**/
class M14JsSwitchOrBindingTest {
	static function upstreamHaxeCommand():String {
		final configured = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		if (configured != null && configured.length > 0)
			return configured;
		if (FileSystem.exists("node_modules/.bin/haxe"))
			return "node_modules/.bin/haxe";
		return "haxe";
	}

	static function assertContains(haystack:String, needle:String, label:String):Void {
		if (haystack == null || haystack.indexOf(needle) < 0)
			throw label + ": expected substring '" + needle + "' in '" + haystack + "'";
	}

	static function assertRejectsWith(action:Void->Void, expectedSubstrings:Array<String>, label:String):Void {
		try {
			action();
		} catch (error:String) {
			for (needle in expectedSubstrings)
				assertContains(error, needle, label);
			return;
		}
		throw label + ": expected rejection";
	}

	static function buildRuntimeSource():String {
		return [
			"enum Item {",
			"\tSingle(a:Int);",
			"\tSecond(tag:String, b:Int);",
			"\tThird(c:Int, flag:Bool);",
			"\tSameA(v:Int);",
			"\tSameB(v:Int);",
			"\tPair(first:Int, second:Int);",
			"\tSwap(right:Int, left:Int);",
			"\tWrap(inner:Null<Item>);",
			"\tPairNode(left:Item, code:Int);",
			"\tFlipNode(code:Int, right:Item);",
			"\tEmpty;",
			"}",
			"",
			"class Main {",
			"\tstatic var evalCount:Int = 0;",
			"",
			"\tstatic function log(msg:String):Void {",
			"\t\tjs.Syntax.code(\"console.log({0})\", msg);",
			"\t}",
			"",
			"\tstatic function nextItem(v:Item):Item {",
			"\t\tevalCount++;",
			"\t\treturn v;",
			"\t}",
			"",
			"\tstatic function enumOrExpr3(v:Item):Int {",
			"\t\treturn switch (v) {",
			"\t\t\tcase Single(x) | Second(_, x) | Third(x, true): x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function enumOrStmtNestedLeft(v:Item):Int {",
			"\t\tvar out = -1;",
			"\t\tswitch (v) {",
			"\t\t\tcase (Single(x) | Second(_, x)) | Third(x, _):",
			"\t\t\t\tout = x;",
			"\t\t\tcase _:",
			"\t\t\t\tout = -99;",
			"\t\t}",
			"\t\treturn out;",
			"\t}",
			"",
			"\tstatic function enumOrExprNestedRight(v:Item):Int {",
			"\t\treturn switch (v) {",
			"\t\t\tcase Single(x) | (Second(_, x) | Third(x, _)): x;",
			"\t\t\tcase _: -99;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function enumMixedSameAndDiff(v:Item):String {",
			"\t\tfinal r1 = switch (v) {",
			"\t\t\tcase SameA(x) | SameB(x): x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t\tfinal r2 = switch (v) {",
			"\t\t\tcase SameA(x) | SameB(x) | Second(_, x): x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t\tfinal r3 = switch (v) {",
			"\t\t\tcase Second(_, x) | SameA(x) | SameB(x): x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t\treturn r1 + \":\" + r2 + \":\" + r3;",
			"\t}",
			"",
			"\tstatic function enumSwapMultiBind(v:Item):String {",
			"\t\treturn switch (v) {",
			"\t\t\tcase Pair(x, y) | Swap(y, x): x + \":\" + y;",
			"\t\t\tcase _: \"none\";",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function enumOverlapRecursive(v:Item):String {",
			"\t\treturn switch (v) {",
			"\t\t\tcase Wrap(x) | x: Std.string(x);",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function enumNullCaptureOr(v:Null<Item>):String {",
			"\t\tfinal a = switch (v) {",
			"\t\t\tcase (x = null) | Wrap(x): Std.string(x);",
			"\t\t\tcase _: \"other\";",
			"\t\t};",
			"\t\tfinal b = switch (v) {",
			"\t\t\tcase Wrap(x) | (x = null): Std.string(x);",
			"\t\t\tcase _: \"other\";",
			"\t\t};",
			"\t\treturn a + \"/\" + b;",
			"\t}",
			"",
			"\tstatic function objectDistinct(o:{kind:String, ?x:Null<Int>, ?y:Null<Int>}):String {",
			"\t\treturn switch (o) {",
			"\t\t\tcase {kind: \"x\", x: v} | {kind: \"y\", y: v}: Std.string(v);",
			"\t\t\tcase _: \"miss\";",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function objectThreeWay(o:{tag:Int, p:Int, q:Int, r:Int}):Int {",
			"\t\tvar out = -1;",
			"\t\tswitch (o) {",
			"\t\t\tcase {tag: 0, p: v} | {tag: 1, q: v} | {tag: 2, r: v}:",
			"\t\t\t\tout = v;",
			"\t\t\tcase _:",
			"\t\t\t\tout = -1;",
			"\t\t}",
			"\t\treturn out;",
			"\t}",
			"",
			"\tstatic function objectOverlap(o:{a:Int, b:Int}):Int {",
			"\t\treturn switch (o) {",
			"\t\t\tcase {a: x, b: 2} | {a: 1, b: x}: x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function arrayPositions(a:Array<Int>):Int {",
			"\t\treturn switch (a) {",
			"\t\t\tcase [x, 0] | [0, x]: x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function arrayOverlap(a:Array<Int>):Int {",
			"\t\treturn switch (a) {",
			"\t\t\tcase [x, 20] | [10, x]: x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function arrayVarLen(a:Array<Int>):Int {",
			"\t\treturn switch (a) {",
			"\t\t\tcase [x] | [_, x] | [_, _, x]: x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function arraySwapMultiBind(a:Array<Int>):String {",
			"\t\treturn switch (a) {",
			"\t\t\tcase [1, x, y] | [2, y, x]: x + \":\" + y;",
			"\t\t\tcase _: \"none\";",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function nestedInCtor(v:Item):Int {",
			"\t\treturn switch (v) {",
			"\t\t\tcase Wrap(Single(x) | Second(_, x) | Third(x, true)): x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function nestedInArray(pair:Array<Item>):String {",
			"\t\treturn switch (pair) {",
			"\t\t\tcase [Single(x) | Second(_, x), Single(y) | Second(_, y)]: x + \",\" + y;",
			"\t\t\tcase _: \"none\";",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function nestedInObject(box:{left:Item, right:{a:Int, b:Int}}):String {",
			"\t\treturn switch (box) {",
			"\t\t\tcase {left: Single(x) | Second(_, x), right: {a: y, b: 2} | {a: 1, b: y}}: x + \",\" + y;",
			"\t\t\tcase _: \"none\";",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function nestedOrOfArrays(pair:Array<Item>):String {",
			"\t\treturn switch (pair) {",
			"\t\t\tcase [Single(x) | Second(_, x), Third(y, true)] | [Third(y, false), Single(x) | Second(_, x)]: x + \":\" + y;",
			"\t\t\tcase _: \"none\";",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function captureWrappingOr(v:Item):String {",
			"\t\treturn switch (v) {",
			"\t\t\tcase whole = (Single(x) | Second(_, x)): Std.string(whole) + \"=\" + x;",
			"\t\t\tcase _: \"none\";",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function captureInsideBranches(v:Item):String {",
			"\t\treturn switch (v) {",
			"\t\t\tcase PairNode(n = Single(x), 1) | FlipNode(2, n = Second(_, x)): Std.string(n) + \"=\" + x;",
			"\t\t\tcase _: \"none\";",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function guardedEnumOr(v:Item):Int {",
			"\t\treturn switch (v) {",
			"\t\t\tcase Single(x) | Second(_, x) if (x > 10): x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function guardedArrayOverlap(a:Array<Int>):Int {",
			"\t\treturn switch (a) {",
			"\t\t\tcase [x, 20] | [10, x] if (x > 15): x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function loopClosureCapture(items:Array<Item>):String {",
			"\t\tfinal fns:Array<() -> Int> = [];",
			"\t\tfor (item in items) {",
			"\t\t\tswitch (item) {",
			"\t\t\t\tcase Single(x) | Second(_, x) | Third(x, true):",
			"\t\t\t\t\tfns.push(() -> x);",
			"\t\t\t\tcase _:",
			"\t\t\t}",
			"\t\t}",
			"\t\treturn [for (fn in fns) Std.string(fn())].join(\",\");",
			"\t}",
			"",
			"\tstatic function shadowedOuterLocal(v:Item):String {",
			"\t\tfinal x = 999;",
			"\t\tfinal inner = switch (v) {",
			"\t\t\tcase Single(x) | Second(_, x): x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t\treturn x + \":\" + inner;",
			"\t}",
			"",
			"\tstatic function main():Void {",
			"\t\tlog(\"enumOrExpr3=\" + enumOrExpr3(Single(1)) + \",\" + enumOrExpr3(Second(\"s\", 2)) + \",\" + enumOrExpr3(Third(3, true)) + \",\" + enumOrExpr3(Third(3, false)) + \",\" + enumOrExpr3(Empty));",
			"\t\tlog(\"enumOrStmtNestedLeft=\" + enumOrStmtNestedLeft(Single(10)) + \",\" + enumOrStmtNestedLeft(Second(\"s\", 20)) + \",\" + enumOrStmtNestedLeft(Third(30, false)) + \",\" + enumOrStmtNestedLeft(Empty));",
			"\t\tlog(\"enumOrExprNestedRight=\" + enumOrExprNestedRight(Single(11)) + \",\" + enumOrExprNestedRight(Second(\"s\", 22)) + \",\" + enumOrExprNestedRight(Third(33, true)) + \",\" + enumOrExprNestedRight(Empty));",
			"\t\tlog(\"enumMixedSameAndDiff=\" + enumMixedSameAndDiff(SameA(4)) + \"|\" + enumMixedSameAndDiff(SameB(5)) + \"|\" + enumMixedSameAndDiff(Second(\"k\", 6)) + \"|\" + enumMixedSameAndDiff(Empty));",
			"\t\tlog(\"enumSwapMultiBind=\" + enumSwapMultiBind(Pair(1, 2)) + \",\" + enumSwapMultiBind(Swap(20, 10)) + \",\" + enumSwapMultiBind(Empty));",
			"\t\tlog(\"enumOverlapRecursive=\" + enumOverlapRecursive(Wrap(Single(7))) + \",\" + enumOverlapRecursive(Single(7)));",
			"\t\tlog(\"enumNullCaptureOr=\" + enumNullCaptureOr(null) + \",\" + enumNullCaptureOr(Wrap(null)) + \",\" + enumNullCaptureOr(Wrap(Single(9))) + \",\" + enumNullCaptureOr(Empty));",
			"\t\tlog(\"objectDistinct=\" + objectDistinct({kind: \"x\", x: 11, y: 22}) + \",\" + objectDistinct({kind: \"y\", x: 11, y: 22}) + \",\" + objectDistinct({kind: \"x\", x: null, y: 22}) + \",\" + objectDistinct({kind: \"x\", x: 0, y: 22}) + \",\" + objectDistinct({kind: \"z\"}));",
			"\t\tlog(\"objectThreeWay=\" + objectThreeWay({tag: 0, p: 1, q: 2, r: 3}) + \",\" + objectThreeWay({tag: 1, p: 1, q: 2, r: 3}) + \",\" + objectThreeWay({tag: 2, p: 1, q: 2, r: 3}) + \",\" + objectThreeWay({tag: 9, p: 1, q: 2, r: 3}));",
			"\t\tlog(\"objectOverlap=\" + objectOverlap({a: 1, b: 2}) + \",\" + objectOverlap({a: 5, b: 2}) + \",\" + objectOverlap({a: 1, b: 9}) + \",\" + objectOverlap({a: 3, b: 4}));",
			"\t\tlog(\"arrayPositions=\" + arrayPositions([7, 0]) + \",\" + arrayPositions([0, 8]) + \",\" + arrayPositions([0, 0]) + \",\" + arrayPositions([1, 2]));",
			"\t\tlog(\"arrayOverlap=\" + arrayOverlap([10, 20]) + \",\" + arrayOverlap([5, 20]) + \",\" + arrayOverlap([10, 99]) + \",\" + arrayOverlap([1, 2]));",
			"\t\tlog(\"arrayVarLen=\" + arrayVarLen([7]) + \",\" + arrayVarLen([7, 8]) + \",\" + arrayVarLen([7, 8, 9]) + \",\" + arrayVarLen([]));",
			"\t\tlog(\"arraySwapMultiBind=\" + arraySwapMultiBind([1, 3, 4]) + \",\" + arraySwapMultiBind([2, 40, 30]) + \",\" + arraySwapMultiBind([3, 1, 2]));",
			"\t\tlog(\"nestedInCtor=\" + nestedInCtor(Wrap(Single(4))) + \",\" + nestedInCtor(Wrap(Second(\"k\", 5))) + \",\" + nestedInCtor(Wrap(Third(6, true))) + \",\" + nestedInCtor(Wrap(Third(6, false))) + \",\" + nestedInCtor(Single(4)));",
			"\t\tlog(\"nestedInArray=\" + nestedInArray([Single(1), Second(\"a\", 2)]) + \",\" + nestedInArray([Second(\"b\", 3), Single(4)]) + \",\" + nestedInArray([Empty, Single(4)]));",
			"\t\tlog(\"nestedInObject=\" + nestedInObject({left: Single(1), right: {a: 1, b: 2}}) + \",\" + nestedInObject({left: Second(\"s\", 9), right: {a: 1, b: 8}}) + \",\" + nestedInObject({left: Empty, right: {a: 1, b: 2}}));",
			"\t\tlog(\"nestedOrOfArrays=\" + nestedOrOfArrays([Second(\"a\", 7), Third(8, true)]) + \",\" + nestedOrOfArrays([Third(9, false), Single(6)]) + \",\" + nestedOrOfArrays([Third(9, true), Single(6)]));",
			"\t\tlog(\"captureWrappingOr=\" + captureWrappingOr(Single(8)) + \",\" + captureWrappingOr(Second(\"hi\", 9)) + \",\" + captureWrappingOr(Empty));",
			"\t\tlog(\"captureInsideBranches=\" + captureInsideBranches(PairNode(Single(5), 1)) + \",\" + captureInsideBranches(FlipNode(2, Second(\"k\", 6))) + \",\" + captureInsideBranches(PairNode(Single(5), 2)));",
			"\t\tlog(\"guardedEnumOr=\" + guardedEnumOr(Single(5)) + \",\" + guardedEnumOr(Single(15)) + \",\" + guardedEnumOr(Second(\"a\", 5)) + \",\" + guardedEnumOr(Second(\"a\", 25)));",
			"\t\tlog(\"guardedArrayOverlap=\" + guardedArrayOverlap([10, 20]) + \",\" + guardedArrayOverlap([18, 20]) + \",\" + guardedArrayOverlap([10, 5]));",
			"\t\tlog(\"loopClosureCapture=\" + loopClosureCapture([Single(100), Empty, Second(\"b\", 200), Third(300, true), Third(400, false)]));",
			"\t\tlog(\"shadowedOuterLocal=\" + shadowedOuterLocal(Single(12)) + \",\" + shadowedOuterLocal(Second(\"s\", 34)) + \",\" + shadowedOuterLocal(Empty));",
			"\t\tfinal exprRes = switch (nextItem(Second(\"expr\", 42))) {",
			"\t\t\tcase Single(x) | Second(_, x) | Third(x, _): x;",
			"\t\t\tcase _: -1;",
			"\t\t};",
			"\t\tvar stmtRes = -1;",
			"\t\tswitch (nextItem(Third(84, true))) {",
			"\t\t\tcase Single(x) | Second(_, x) | Third(x, true):",
			"\t\t\t\tstmtRes = x;",
			"\t\t\tcase _:",
			"\t\t\t\tstmtRes = -1;",
			"\t\t}",
			"\t\tlog(\"singleEval=\" + exprRes + \",\" + stmtRes + \",calls=\" + evalCount);",
			"\t}",
			"}"
		].join("\n");
	}

	/** Verify byte-for-byte parity between upstream Haxe 4.3.7 `--js` and `hxhx` `js-native`. */
	static function verifyUpstreamAndJsNativeParity():Void {
		final source = buildRuntimeSource();
		final root = JsRuntimeFixture.reserveOutput();
		File.saveContent(root + "/Main.hx", source);
		final compiled = ObservedProcess.run(upstreamHaxeCommand(), ["-cp", root, "-main", "Main", "--js", root + "/upstream.js"], 60);
		if (!compiled.succeeded())
			throw "upstream Haxe JS compilation failed (" + compiled.status() + "): " + compiled.stdout + compiled.stderr;
		final upstream = ObservedProcess.run("node", ["--use-strict", root + "/upstream.js"], 60);
		if (!upstream.succeeded() || upstream.stderr != "")
			throw "upstream Node.js execution failed (" + upstream.status() + "): " + upstream.stdout + upstream.stderr;
		if (upstream.stdout.length == 0)
			throw "upstream Node.js produced empty stdout";
		@:privateAccess JsRuntimeFixture.removeOutput(root);
		Sys.println("JS_SWITCH_OR_BINDING_UPSTREAM:PASS");

		final program = JsSourceProgramFixture.build({
			sources: [{path: "Main.hx", source: source}],
			requiredModules: ["Std", "Array"],
			mode: "full"
		});
		JsRuntimeFixture.assertProgramRuntime(program, "Main", upstream.stdout, ["--use-strict"]);
		Sys.println("JS_SWITCH_OR_BINDING_RUNTIME:PASS");
	}

	/** Verify direct `JsExprEmitter.emit(ESwitch(...))` lowers multi-source `POr` expressions accurately. */
	static function verifyDirectExprEmitterOrSwitch():Void {
		final locals = new StringMap<String>();
		locals.set("input", "input");
		final scope = new JsFunctionScope(locals).exprScope();
		final arraySwitch = HxExpr.ESwitch(EIdent("input"), [POr([PArray([PBind("x"), PInt(20)]), PArray([PInt(10), PBind("x")])]), PWildcard],
			[EIdent("x"), EInt(-1)]);
		final objectSwitch = HxExpr.ESwitch(EIdent("input"), [
			POr([
				POr([
					PObject(["tag", "p"], [PInt(0), PBind("v")]),
					PObject(["tag", "q"], [PInt(1), PBind("v")])
				]),
				PObject(["tag", "r"], [PInt(2), PBind("v")])
			]),
			PWildcard
		], [EIdent("v"), EInt(-1)]);
		final js = [
			"function checkArr(input) { return " + JsExprEmitter.emit(arraySwitch, scope) + "; }",
			"function checkObj(input) { return " + JsExprEmitter.emit(objectSwitch, scope) + "; }",
			"var out = [checkArr([10, 20]), checkArr([5, 20]), checkArr([10, 99]), checkArr([1, 2]),",
			"  checkObj({tag: 0, p: 11, q: 22, r: 33}), checkObj({tag: 1, p: 11, q: 22, r: 33}),",
			"  checkObj({tag: 2, p: 11, q: 22, r: 33}), checkObj({tag: 9, p: 11, q: 22, r: 33})];",
			"console.log(out.join(','));"
		].join("\n");
		final root = JsRuntimeFixture.reserveOutput();
		final script = root + "/direct.js";
		File.saveContent(script, js);
		final observed = ObservedProcess.run("node", ["--use-strict", script], 30);
		if (!observed.succeeded() || observed.stderr != "" || observed.stdout != "10,5,99,-1,11,22,33,-1\n")
			throw "direct JsExprEmitter POr switch differs (" + observed.status() + "): " + observed.stdout + observed.stderr;
		@:privateAccess JsRuntimeFixture.removeOutput(root);
		Sys.println("JS_SWITCH_OR_DIRECT_EXPR_EMITTER:PASS");
	}

	/** Verify edge cases of direct `JsSwitchPatternLowering.lower` on `POr`. */
	static function verifyDirectLoweringEdgeCases():Void {
		final emptyOr = JsSwitchPatternLowering.lower(POr([]), "__sw", null);
		if (emptyOr.cond != "false" || emptyOr.bindings.length != 0)
			throw "empty POr mismatch: " + Std.string(emptyOr);

		final irrefutableFirst = JsSwitchPatternLowering.lower(POr([PBind("x"), PArray([PBind("x")])]), "__sw", null);
		if (irrefutableFirst.cond != "true"
			|| irrefutableFirst.bindings.length != 1
			|| irrefutableFirst.bindings[0].name != "x"
			|| irrefutableFirst.bindings[0].expr != "__sw")
			throw "irrefutable-first POr mismatch: " + Std.string(irrefutableFirst);

		final mismatched = JsSwitchPatternLowering.lower(POr([PBind("x"), PWildcard]), "__sw", null);
		if (mismatched.bindings.length != 0)
			throw "mismatched POr bindings should be empty: " + Std.string(mismatched);

		final duplicateInBranch = JsSwitchPatternLowering.lower(POr([PArray([PBind("x"), PBind("x")]), PArray([PBind("x"), PBind("x")])]), "__sw", null);
		if (duplicateInBranch.bindings.length != 0)
			throw "duplicate binding inside POr branch should be empty: " + Std.string(duplicateInBranch);

		final identicalExpr = JsSwitchPatternLowering.lower(POr([
			PObject(["tag", "v"], [PInt(1), PBind("x")]),
			PObject(["tag", "v"], [PInt(2), PBind("x")])
		]), "__sw", null);
		if (identicalExpr.bindings.length != 1 || identicalExpr.bindings[0].name != "x" || identicalExpr.bindings[0].expr != "__sw.v")
			throw "identical-expression POr should avoid redundant ternary: " + Std.string(identicalExpr);

		Sys.println("JS_SWITCH_OR_DIRECT_LOWERING_EDGES:PASS");
	}

	/** Verify supported extractors stay working and unsupported extractors fail closed with diagnostics. */
	static function verifyExtractorFailClosed():Void {
		// Supported extractors remain accepted.
		final parsed = JsSwitchPatternLowering.lower(PExtractor("Std.parseInt(_)", PBind("code")), "__sw", null);
		if (parsed.cond != "true" || parsed.bindings.length != 1 || parsed.bindings[0].name != "code")
			throw "Std.parseInt(_) extractor regression: " + Std.string(parsed);
		assertContains(parsed.bindings[0].expr, "__sw", "Std.parseInt(_) scrutinee");

		final slicedSpaced = JsSwitchPatternLowering.lower(PExtractor("_.slice(0, 1)", PArray([PString("putEnv")])), "__sw", null);
		assertContains(slicedSpaced.cond, "__sw.slice(0, 1)", "_.slice(0, 1) extractor");

		final slicedCompact = JsSwitchPatternLowering.lower(PExtractor("_.slice(0,1)", PArray([PString("putEnv")])), "__sw", null);
		assertContains(slicedCompact.cond, "__sw.slice(0, 1)", "_.slice(0,1) extractor");

		// Unsupported extractors must fail closed instead of silently returning cond="false".
		assertRejectsWith(() -> JsSwitchPatternLowering.lower(PExtractor("_.toUpperCase()", PString("ABC")), "__sw", null),
			["[js-native:unsupported_expr]", "kind=PExtractor", "_.toUpperCase()"], "unsupported method extractor");

		assertRejectsWith(() -> JsSwitchPatternLowering.lower(PExtractor("customHelper(_)", PBind("v")), "__sw", null),
			["[js-native:unsupported_expr]", "kind=PExtractor", "customHelper(_)"], "unsupported function extractor");

		assertRejectsWith(() -> JsSwitchPatternLowering.lower(PExtractor("   ", PWildcard), "__sw", null),
			["[js-native:unsupported_expr]", "kind=PExtractor"], "blank extractor");

		assertRejectsWith(() -> JsSwitchPatternLowering.lower(PArray([PString("ok"), PExtractor("_.length", PInt(3))]), "__sw", null),
			["[js-native:unsupported_expr]", "kind=PExtractor", "_.length"], "nested array extractor");

		assertRejectsWith(() -> JsSwitchPatternLowering.lower(POr([PArray([PBind("x")]), PExtractor("pick(_)", PBind("x"))]), "__sw", null),
			["[js-native:unsupported_expr]", "kind=PExtractor", "pick(_)"], "nested POr extractor");

		final scope = new JsFunctionScope(new StringMap<String>()).exprScope();
		final rawSwitch = HxExpr.ESwitch(EIdent("x"), [PExtractor("_.toLowerCase()", PString("ok")), PWildcard], [EInt(1), EInt(0)]);
		assertRejectsWith(() -> JsExprEmitter.emit(rawSwitch, scope), ["[js-native:unsupported_expr]", "kind=PExtractor", "_.toLowerCase()"],
			"JsExprEmitter raw switch unsupported extractor");

		Sys.println("JS_SWITCH_EXTRACTOR_FAIL_CLOSED:PASS");
	}

	static function main():Void {
		verifyUpstreamAndJsNativeParity();
		verifyDirectExprEmitterOrSwitch();
		verifyDirectLoweringEdgeCases();
		verifyExtractorFailClosed();
	}
}
