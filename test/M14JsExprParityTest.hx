import backend.BackendContext;
import backend.js.JsBackend;
import backend.js.JsEmitScope;
import backend.js.JsExprEmitter;
import backend.js.JsFunctionScope;
import sys.FileSystem;
import sys.io.File;

/**
	Verify JsExprEmitter JavaScript parity against upstream Haxe 4.3.7 under Node.js strict mode.

	Covers the four F2-4 expression-emission parity contracts:
	1. `emitIsTypeTest`: Int32 vs Float distinction, String/Array/Dynamic semantics, and
	   nominal/interface/enum checks delegated through `__hx_is_nominal` and `$hxEnums`.
	2. Value-position `ERange`: `IntIterator` lowering with single bound evaluation, empty and
	   negative ranges, cursor aliasing, and saved-iterator loops/comprehensions.
	3. Recursive `emitEnumMatchValue`: Haxe-semantic value equality for nested enums, NaN,
	   -0/0, null/undefined, functions, arrays, and object identity without throwing on cycles.
	4. String/comment-aware `findLastTopLevelSemicolon` / raw value blocks and inheritance-,
	   interface-, and enum-aware `emitTryExpr` (`__hxhx_try`).
**/
class M14JsExprParityTest {
	static function resolveUpstreamHaxe():String {
		final env = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		if (env != null && env.length > 0)
			return env;
		if (FileSystem.exists("node_modules/.bin/haxe"))
			return "node_modules/.bin/haxe";
		return "haxe";
	}

	static function runCommand(executable:String, arguments:Array<String>, label:String):String {
		final observed = ObservedProcess.run(executable, arguments, 60);
		if (!observed.succeeded())
			throw label + " failed (" + observed.status() + "): " + observed.stdout + observed.stderr;
		return observed.stdout;
	}

	static function assertEqual(actual:String, expected:String, label:String):Void {
		if (actual != expected)
			throw label + " mismatch:\n--- expected ---\n" + expected + "\n--- actual ---\n" + actual;
	}

	static function assertContains(haystack:String, needle:String, label:String):Void {
		if (haystack == null || haystack.indexOf(needle) < 0)
			throw label + ": expected '" + needle + "' in:\n" + haystack;
	}

	static function assertNotContains(haystack:String, needle:String, label:String):Void {
		if (haystack != null && haystack.indexOf(needle) >= 0)
			throw label + ": unexpected '" + needle + "' in:\n" + haystack;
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

	/** Compile a single Main.hx with upstream Haxe 4.3.7 to JS and run under `node --use-strict`. */
	static function runUpstreamJs(source:String, label:String):String {
		final dir = JsRuntimeFixture.reserveOutput();
		try {
			File.saveContent(dir + "/Main.hx", source);
			final jsPath = dir + "/upstream.js";
			runCommand(resolveUpstreamHaxe(), ["-cp", dir, "-main", "Main", "-js", jsPath], label + " upstream compile");
			final out = runCommand("node", ["--use-strict", jsPath], label + " upstream node");
			deleteRecursive(dir);
			return out;
		} catch (error:haxe.Exception) {
			throw label + " (retained " + dir + "): " + error.message;
		}
	}

	/**
		Emit a real `js-native` program (classic mode so top-level runtime helpers and
		`__hx_cls_*` declarations stay visible to appended probe code), append `probeJs`,
		and execute under `node --use-strict`.
	**/
	static function runCandidateWithProbe(haxeSource:String, requiredModules:Array<String>, probeJs:String, label:String):String {
		final dir = JsRuntimeFixture.reserveOutput();
		try {
			final program = JsSourceProgramFixture.build({
				sources: [{path: "Main.hx", source: haxeSource}],
				requiredModules: requiredModules,
				mode: "no"
			});
			final jsPath = dir + "/candidate.js";
			new JsBackend().emit(program, new BackendContext(dir, jsPath, "Main", false, HxDefineMap.fromRawDefines(["js=1", "js-es=5", "js-classic=1"])));
			final baseJs = File.getContent(jsPath);
			File.saveContent(jsPath, '"use strict";\n' + baseJs + "\n" + probeJs + "\n");
			final out = runCommand("node", ["--use-strict", jsPath], label + " candidate node");
			deleteRecursive(dir);
			return out;
		} catch (error:haxe.Exception) {
			throw label + " (retained " + dir + "): " + error.message;
		}
	}

	static function makeHierarchyClassRefs():haxe.ds.StringMap<String> {
		final refs = new haxe.ds.StringMap<String>();
		for (name in [
			"IRoot",
			"ISub",
			"IOther",
			"Base",
			"Derived",
			"Unrelated",
			"Color",
			"OtherEnum",
			"IntIterator"
		])
			refs.set(name, "__hx_cls_" + name);
		return refs;
	}

	static function sharedHierarchyDecls():String {
		return 'interface IRoot {}\n' + 'interface ISub extends IRoot {}\n' + 'interface IOther {}\n' + 'class Base implements ISub {\n'
			+ '	public function new() {}\n' + '}\n' + 'class Derived extends Base {\n' + '	public function new() {\n' + '		super();\n' + '	}\n' + '}\n'
			+ 'class Unrelated {\n' + '	public function new() {}\n' + '}\n' + 'enum Color {\n' + '	Red;\n' + '	Rgb(r:Int, g:Int, b:Int);\n'
			+ '	Box(v:Dynamic);\n' + '	Arr(a:Array<Dynamic>);\n' + '	Nest(c:Color);\n' + '}\n' + 'enum OtherEnum {\n' + '	Red;\n' + '}\n';
	}

	/** 1. Compare upstream Haxe 4.3.7 `is` operator semantics against `JsExprEmitter.emitIsTypeTest`. */
	static function testIsTypeTestParity():Void {
		final upstreamSource = sharedHierarchyDecls()
			+ 'class Main {\n'
			+ '	static var sideEffects:Int = 0;\n'
			+ '	static function nextVal():Dynamic {\n'
			+ '		sideEffects++;\n'
			+ '		return 2.0;\n'
			+ '	}\n'
			+ '	static function check(label:String, v:Dynamic):Void {\n'
			+ '		js.Lib.global.console.log(label\n'
			+ '			+ "|Int=" + (v is Int)\n'
			+ '			+ "|Float=" + (v is Float)\n'
			+ '			+ "|Bool=" + (v is Bool)\n'
			+ '			+ "|String=" + (v is String)\n'
			+ '			+ "|Array=" + (v is Array)\n'
			+ '			+ "|Base=" + (v is Base)\n'
			+ '			+ "|Derived=" + (v is Derived)\n'
			+ '			+ "|ISub=" + (v is ISub)\n'
			+ '			+ "|IRoot=" + (v is IRoot)\n'
			+ '			+ "|IOther=" + (v is IOther)\n'
			+ '			+ "|Color=" + (v is Color)\n'
			+ '			+ "|Dyn=" + (v is Dynamic));\n'
			+ '	}\n'
			+ '	static function main():Void {\n'
			+ '		check("1", 1);\n'
			+ '		check("0", 0);\n'
			+ '		check("-1", -1);\n'
			+ '		check("1.5", 1.5);\n'
			+ '		check("2.0", 2.0);\n'
			+ '		check("-0.0", -0.0);\n'
			+ '		check("NaN", Math.NaN);\n'
			+ '		check("Inf", Math.POSITIVE_INFINITY);\n'
			+ '		check("-Inf", Math.NEGATIVE_INFINITY);\n'
			+ '		check("maxI32", 2147483647.0);\n'
			+ '		check("overI32", 2147483648.0);\n'
			+ '		check("minI32", -2147483648.0);\n'
			+ '		check("underI32", -2147483649.0);\n'
			+ '		check("null", null);\n'
			+ '		check("undef", js.Syntax.code("undefined"));\n'
			+ '		check("true", true);\n'
			+ '		check("boxedBool", js.Syntax.code("new Boolean(true)"));\n'
			+ '		check("boxedNum", js.Syntax.code("new Number(1)"));\n'
			+ '		check("str", "hello");\n'
			+ '		check("boxedStr", js.Syntax.code("new String(\'hello\')"));\n'
			+ '		check("arr", [1, 2]);\n'
			+ '		check("protoArr", js.Syntax.code("Object.create(Array.prototype)"));\n'
			+ '		check("Base", new Base());\n'
			+ '		check("Derived", new Derived());\n'
			+ '		check("Unrelated", new Unrelated());\n'
			+ '		check("Color.Red", Color.Red);\n'
			+ '		check("Color.Rgb", Color.Rgb(1, 2, 3));\n'
			+ '		check("OtherEnum.Red", OtherEnum.Red);\n'
			+ '		check("spoofEnum", js.Syntax.code("({__enum__: \'Color\'})"));\n'
			+ '		var once = nextVal() is Int;\n'
			+ '		js.Lib.global.console.log("once=" + once + "|calls=" + sideEffects);\n'
			+ '	}\n'
			+ '}\n';
		final expected = runUpstreamJs(upstreamSource, "isTypeTest");

		final scope = new JsFunctionScope(makeHierarchyClassRefs());
		scope.declareLocal("v");
		final exprScope = scope.exprScope();

		// Nominal/interface checks delegate solely to __hx_is_nominal (owned by JsRuntimeTypeSupport.hx),
		// so interface-metadata updates in JsRuntimeTypeSupport.hx apply here automatically.
		final ifaceIsJs = JsExprEmitter.emit(EBinop("is", EIdent("v"), EIdent("IRoot")), exprScope);
		assertContains(ifaceIsJs, "__hx_is_nominal(", "interface is test must delegate to __hx_is_nominal");
		assertNotContains(ifaceIsJs, "instanceof __hx_cls_IRoot", "interface is test must not rely on flat instanceof");
		final intIsJs = JsExprEmitter.emit(EBinop("is", EIdent("v"), EIdent("Int")), exprScope);
		assertContains(intIsJs, "| 0", "Int is test must enforce Int32 check");
		final stdIntJs = JsExprEmitter.emit(EBinop("is", EIdent("v"), EParenthesized(EField(EIdent("StdTypes"), "Int"), null)), null);
		assertContains(stdIntJs, "| 0", "StdTypes.Int is test must enforce Int32 check");
		final unknownIsJs = JsExprEmitter.emit(EBinop("is", EIdent("v"), EIdent("UnknownType")), exprScope);
		final crossPkgIsJs = JsExprEmitter.emit(EBinop("is", EIdent("v"), EField(EIdent("other"), "Base")), exprScope);
		final nullScopeBaseIsJs = JsExprEmitter.emit(EBinop("is", EIdent("v"), EIdent("Base")), null);

		final candidateStub = sharedHierarchyDecls() + 'class Main {\n' + '	static function main():Void {\n' + '		var _b = new Base();\n'
			+ '		var _d = new Derived();\n' + '		var _u = new Unrelated();\n' + '		var _c = Color.Rgb(1, 2, 3);\n' + '		var _o = OtherEnum.Red;\n' + '	}\n'
			+ '}\n';

		function emitIs(typeName:String):String
			return JsExprEmitter.emit(EBinop("is", EIdent("v"), EIdent(typeName)), exprScope);

		final probeLines = ["var sideEffects = 0;",
			"function nextVal() { sideEffects++; return 2.0; }",
			"function check(label, v) {",
			"  console.log(label"
			+ ' + "|Int=" + ('
			+ emitIs("Int")
			+ ")"
			+ ' + "|Float=" + ('
			+ emitIs("Float")
			+ ")"
			+ ' + "|Bool=" + ('
			+ emitIs("Bool")
			+ ")"
			+ ' + "|String=" + ('
			+ emitIs("String")
			+ ")"
			+ ' + "|Array=" + ('
			+ emitIs("Array")
			+ ")"
			+ ' + "|Base=" + ('
			+ emitIs("Base")
			+ ")"
			+ ' + "|Derived=" + ('
			+ emitIs("Derived")
			+ ")"
			+ ' + "|ISub=" + ('
			+ emitIs("ISub")
			+ ")"
			+ ' + "|IRoot=" + ('
			+ emitIs("IRoot")
			+ ")"
			+ ' + "|IOther=" + ('
			+ emitIs("IOther")
			+ ")"
			+ ' + "|Color=" + ('
			+ emitIs("Color")
			+ ")"
			+ ' + "|Dyn=" + ('
			+ emitIs("Dynamic")
			+ "));",
			"}",
			'check("1", 1);',
			'check("0", 0);',
			'check("-1", -1);',
			'check("1.5", 1.5);',
			'check("2.0", 2.0);',
			'check("-0.0", -0.0);',
			'check("NaN", NaN);',
			'check("Inf", Infinity);',
			'check("-Inf", -Infinity);',
			'check("maxI32", 2147483647.0);',
			'check("overI32", 2147483648.0);',
			'check("minI32", -2147483648.0);',
			'check("underI32", -2147483649.0);',
			'check("null", null);',
			'check("undef", undefined);',
			'check("true", true);',
			'check("boxedBool", new Boolean(true));',
			'check("boxedNum", new Number(1));',
			'check("str", "hello");',
			'check("boxedStr", new String("hello"));',
			'check("arr", [1, 2]);',
			'check("protoArr", Object.create(Array.prototype));',
			'check("Base", new __hx_cls_Base());',
			'check("Derived", new __hx_cls_Derived());',
			'check("Unrelated", new __hx_cls_Unrelated());',
			'check("Color.Red", __hx_cls_Color.Red);',
			'check("Color.Rgb", __hx_cls_Color.Rgb(1, 2, 3));',
			'check("OtherEnum.Red", __hx_cls_OtherEnum.Red);',
			'check("spoofEnum", {__enum__: "Color"});',
			"var once = " + JsExprEmitter.emit(EBinop("is", ECall(EIdent("nextVal"), []), EIdent("Int")), exprScope) + ";",
			'console.log("once=" + once + "|calls=" + sideEffects);',
			"function checkEdgeIs(v) {",
			"  if (!(" + stdIntJs + ")) throw new Error('StdTypes.Int runtime failed');",
			"  if (" + unknownIsJs + ") throw new Error('UnknownType must return false without ReferenceError');",
			"  if (" + crossPkgIsJs + ") throw new Error('other.Base must not match Base');",
			"}",
			"checkEdgeIs(2.0);",
			"if ((function(v) { return " + unknownIsJs + "; })(new __hx_cls_Base())) throw new Error('UnknownType matched Base');",
			"if ((function(v) { return " + crossPkgIsJs + "; })(new __hx_cls_Base())) throw new Error('other.Base matched Base');",
			"if (!(function(v) { return " + nullScopeBaseIsJs + "; })(new __hx_cls_Derived())) throw new Error('null-scope Base check failed');"
		];
		final actual = runCandidateWithProbe(candidateStub, [], probeLines.join("\n"), "isTypeTest");
		assertEqual(actual, expected, "emitIsTypeTest parity");
		Sys.println("JS_EXPR_PARITY_IS:PASS");
	}

	/** 2. Compare value-position `ERange` against upstream Haxe 4.3.7 JS `IntIterator`. */
	static function testRangeValueParity():Void {
		final upstreamSource = 'class Main {\n'
			+ '	static var calls:Array<String> = [];\n'
			+ '	static function bound(tag:String, v:Int):Int {\n'
			+ '		calls.push(tag);\n'
			+ '		return v;\n'
			+ '	}\n'
			+ '	static function drain(it:IntIterator):String {\n'
			+ '		var out:Array<Int> = [];\n'
			+ '		while (it.hasNext()) out.push(it.next());\n'
			+ '		return out.join(",");\n'
			+ '	}\n'
			+ '	static function main():Void {\n'
			+ '		var r = bound("lo", 0)...bound("hi", 5);\n'
			+ '		var alias = r;\n'
			+ '		var first = alias.next();\n'
			+ '		var rest:Array<Int> = [];\n'
			+ '		for (i in r) rest.push(i);\n'
			+ '		var empty = 5...2;\n'
			+ '		var same = 3...3;\n'
			+ '		var neg = (-3)...2;\n'
			+ '		var compSrc = 1...4;\n'
			+ '		var comp = [for (i in compSrc) i * 10];\n'
			+ '		js.Lib.global.console.log("calls=" + calls.join(","));\n'
			+ '		js.Lib.global.console.log("first=" + first + "|rest=" + rest.join(",") + "|after=" + alias.hasNext());\n'
			+ '		js.Lib.global.console.log("empty=" + drain(empty) + "|same=" + drain(same));\n'
			+ '		js.Lib.global.console.log("neg=" + drain(neg));\n'
			+ '		js.Lib.global.console.log("comp=" + comp.join(","));\n'
			+ '		js.Lib.global.console.log("isIter=" + ((0...2) is IntIterator));\n'
			+ '	}\n'
			+ '}\n';
		final expected = runUpstreamJs(upstreamSource, "rangeValue");

		// First verify end-to-end typed JsBackend parity.
		final nativeSource = StringTools.replace(upstreamSource, "js.Lib.global.console.log(", "Sys.println(");
		final nativeProgram = JsSourceProgramFixture.build({
			sources: [{path: "Main.hx", source: nativeSource}],
			requiredModules: ["IntIterator"],
			mode: "full"
		});
		JsRuntimeFixture.assertProgramRuntime(nativeProgram, "Main", expected, ["--use-strict"]);

		// Second verify direct JsExprEmitter.emit(ERange(...), scope) when IntIterator is in scope,
		// plus __hxhx_for_in and EArrayComprehension iterating a saved IntIterator.
		final scope = new JsFunctionScope(makeHierarchyClassRefs());
		final exprScope = scope.exprScope();
		final rangeCallJs = JsExprEmitter.emit(ERange(ECall(EIdent("bound"), [EString("lo"), EInt(0)]), ECall(EIdent("bound"), [EString("hi"), EInt(5)])),
			exprScope);
		final emptyRangeJs = JsExprEmitter.emit(ERange(EInt(5), EInt(2)), exprScope);
		final sameRangeJs = JsExprEmitter.emit(ERange(EInt(3), EInt(3)), exprScope);
		final negRangeJs = JsExprEmitter.emit(ERange(EUnop(Negate, Prefix, EInt(3)), EInt(2)), exprScope);
		final compSrcRangeJs = JsExprEmitter.emit(ERange(EInt(1), EInt(4)), exprScope);
		final isIterJs = JsExprEmitter.emit(EBinop("is", ERange(EInt(0), EInt(2)), EIdent("IntIterator")), exprScope);
		final forInSavedJs = JsExprEmitter.emit(ECall(EIdent("__hxhx_for_in"), [
			EIdent("r"),
			ELambda(["i"], ECall(EField(EIdent("rest"), "push"), [EIdent("i")])),
			ENull
		]), exprScope);
		final compSavedJs = JsExprEmitter.emit(EArrayComprehension("i", EIdent("compSrc"), null, EBinop("*", EIdent("i"), EInt(10))), exprScope);
		// Verify array comprehension supports Iterable (.iterator()), Iterator>Iterable precedence,
		// guardExpr, `this` capture, and loop variable named `out` without colliding with `__arr_comp_out`.
		final compIterOutJs = JsExprEmitter.emit(EArrayComprehension("out", EIdent("src"), EBinop(">", EIdent("out"), EInt(1)),
			EBinop("+", EField(EThis, "offset"), EIdent("out"))), exprScope);

		final rangeStub = 'class Main {\n' + '	static function main():Void {\n' + '		var _keep = new IntIterator(0, 1);\n' + '	}\n' + '}\n';
		final probeLines = [
			"var calls = [];",
			"function bound(tag, v) { calls.push(tag); return v; }",
			"function drain(it) { var out = []; while (it.hasNext()) out.push(it.next()); return out.join(','); }",
			"var r = " + rangeCallJs + ";",
			"var alias = r;",
			"var first = alias.next();",
			"var rest = [];",
			forInSavedJs + ";",
			"var empty = " + emptyRangeJs + ";",
			"var same = " + sameRangeJs + ";",
			"var neg = " + negRangeJs + ";",
			"var compSrc = " + compSrcRangeJs + ";",
			"var comp = " + compSavedJs + ";",
			"var host = { offset: 100, run: function(src) { return " + compIterOutJs + "; } };",
			'if (host.run([1, 2, 3]).join(",") !== "102,103") throw new Error("array comprehension guard/this/out failed");',
			'var iterableOnly = { iterator: function() { return new __hx_cls_IntIterator(1, 4); } };',
			'if (host.run(iterableOnly).join(",") !== "102,103") throw new Error("iterable comprehension failed");',
			'var both = { n: 0, hasNext: function() { return this.n < 2; }, next: function() { return 10 + this.n++; }, iterator: function() { return new __hx_cls_IntIterator(1, 3); } };',
			'if (host.run(both).join(",") !== "110,111") throw new Error("Iterator must take precedence over Iterable");',
			'console.log("calls=" + calls.join(","));',
			'console.log("first=" + first + "|rest=" + rest.join(",") + "|after=" + alias.hasNext());',
			'console.log("empty=" + drain(empty) + "|same=" + drain(same));',
			'console.log("neg=" + drain(neg));',
			'console.log("comp=" + comp.join(","));',
			'console.log("isIter=" + (' + isIterJs + "));"
		];
		final actual = runCandidateWithProbe(rangeStub, ["IntIterator"], probeLines.join("\n"), "rangeValue direct");
		assertEqual(actual, expected, "ERange value parity");
		Sys.println("JS_EXPR_PARITY_RANGE:PASS");
	}

	/**
		3. Compare recursive `emitEnumMatchValue` against upstream Haxe 4.3.7 semantics.

		Note on upstream oracle forms:
		- Array pattern matches (`Arr([1, 2]).match(Arr([1, 2]))`) compare elements structurally
		  in Haxe `.match`, whereas `Type.enumEq` compares non-enum references by identity.
		- Scalar/object/cyclic cases compare against `Type.enumEq` (matching strict primitive
		  distinctions and reference identity for objects/functions without throwing on cycles).
	**/
	static function testEnumMatchValueParity():Void {
		final upstreamSource = sharedHierarchyDecls()
			+ 'class Main {\n'
			+ '	static function main():Void {\n'
			+ '		var obj1 = {a: 1};\n'
			+ '		var obj2 = {a: 1};\n'
			+ '		var cyc1:Dynamic = {}; cyc1.self = cyc1;\n'
			+ '		var cyc2:Dynamic = {}; cyc2.self = cyc2;\n'
			+ '		var fn1 = function(x:Int) return x + 1;\n'
			+ '		var fn2 = function(x:Int) return x + 1;\n'
			+ '		var shared = [1];\n'
			+ '		var cycArr1:Array<Dynamic> = []; cycArr1.push(cycArr1);\n'
			+ '		var cycArr2:Array<Dynamic> = []; cycArr2.push(cycArr2);\n'
			+ '		js.Lib.global.console.log("nestSame=" + Nest(Rgb(1, 2, 3)).match(Nest(Rgb(1, 2, 3))));\n'
			+ '		js.Lib.global.console.log("nestDiff=" + Nest(Rgb(1, 2, 3)).match(Nest(Rgb(1, 2, 4))));\n'
			+ '		js.Lib.global.console.log("nanSelf=" + Type.enumEq(Box(Math.NaN), Box(Math.NaN)));\n'
			+ '		js.Lib.global.console.log("nanNull=" + Type.enumEq(Box(Math.NaN), Box(null)));\n'
			+ '		js.Lib.global.console.log("infNull=" + Type.enumEq(Box(Math.POSITIVE_INFINITY), Box(null)));\n'
			+ '		js.Lib.global.console.log("infSelf=" + Type.enumEq(Box(Math.POSITIVE_INFINITY), Box(Math.POSITIVE_INFINITY)));\n'
			+ '		js.Lib.global.console.log("negZero=" + Type.enumEq(Box(-0.0), Box(0.0)));\n'
			+ '		js.Lib.global.console.log("nullNull=" + Type.enumEq(Box(null), Box(null)));\n'
			+ '		js.Lib.global.console.log("undefNull=" + Type.enumEq(Box(js.Syntax.code("undefined")), Box(null)));\n'
			+ '		js.Lib.global.console.log("undefUndef=" + Type.enumEq(Box(js.Syntax.code("undefined")), Box(js.Syntax.code("undefined"))));\n'
			+ '		js.Lib.global.console.log("nullZero=" + Type.enumEq(Box(null), Box(0)));\n'
			+ '		js.Lib.global.console.log("nullFalse=" + Type.enumEq(Box(null), Box(false)));\n'
			+ '		js.Lib.global.console.log("nullEmpty=" + Type.enumEq(Box(null), Box("")));\n'
			+ '		js.Lib.global.console.log("fnSame=" + Type.enumEq(Box(fn1), Box(fn1)));\n'
			+ '		js.Lib.global.console.log("fnDiff=" + Type.enumEq(Box(fn1), Box(fn2)));\n'
			+ '		js.Lib.global.console.log("objSame=" + Type.enumEq(Box(obj1), Box(obj1)));\n'
			+ '		js.Lib.global.console.log("objDiff=" + Type.enumEq(Box(obj1), Box(obj2)));\n'
			+ '		js.Lib.global.console.log("cycSame=" + Type.enumEq(Box(cyc1), Box(cyc1)));\n'
			+ '		js.Lib.global.console.log("cycDiff=" + Type.enumEq(Box(cyc1), Box(cyc2)));\n'
			+ '		js.Lib.global.console.log("arrSame=" + Arr([1, 2]).match(Arr([1, 2])));\n'
			+ '		js.Lib.global.console.log("arrDiff=" + Arr([1, 2]).match(Arr([1, 3])));\n'
			+ '		js.Lib.global.console.log("arrLen=" + Arr([1]).match(Arr([1, 2])));\n'
			+ '		js.Lib.global.console.log("arrNest=" + Arr([Nest(Red)]).match(Arr([Nest(Red)])));\n'
			+ '		js.Lib.global.console.log("arrDag=" + Arr([shared, shared]).match(Arr([[1], [1]])));\n'
			+ '		js.Lib.global.console.log("cycArrSame=" + Type.enumEq(Arr(cycArr1), Arr(cycArr1)));\n'
			+ '		js.Lib.global.console.log("cycArrDiff=" + Type.enumEq(Arr(cycArr1), Arr(cycArr2)));\n'
			+ '		js.Lib.global.console.log("otherEnum=" + Type.enumEq(Box(OtherEnum.Red), Box(Color.Red)));\n'
			+ '		js.Lib.global.console.log("nullSubj=" + Type.enumEq(null, Box(1)));\n'
			+ '	}\n'
			+ '}\n';
		final expected = runUpstreamJs(upstreamSource, "enumMatchValue");

		final scope = new JsFunctionScope(makeHierarchyClassRefs());
		final exprScope = scope.exprScope();

		function emitMatchCall(lhsExpr:HxExpr, ctor:String, args:Array<HxExpr>):String {
			final pat = TypedExactEnumConstructorSource.encode("Color", "Main", "Color." + ctor, ctor, EField(EIdent("Color"), ctor), args);
			return JsExprEmitter.emit(ECall(EField(lhsExpr, "match"), [pat]), exprScope);
		}

		final matchBoxJs = emitMatchCall(EIdent("lhs"), "Box", [EIdent("rhsVal")]);
		assertNotContains(matchBoxJs, "JSON.stringify", "emitEnumMatchValue must not use JSON.stringify");

		final enumStub = sharedHierarchyDecls() + 'class Main {\n' + '	static function main():Void {\n' + '		var _a = Color.Red;\n'
			+ '		var _b = Color.Rgb(1, 2, 3);\n' + '		var _c = Color.Box(null);\n' + '		var _d = Color.Arr([]);\n' + '		var _e = Color.Nest(_a);\n'
			+ '		var _o = OtherEnum.Red;\n' + '	}\n' + '}\n';
		final probeLines = [
			"var obj1 = {a: 1};",
			"var obj2 = {a: 1};",
			"var cyc1 = {}; cyc1.self = cyc1;",
			"var cyc2 = {}; cyc2.self = cyc2;",
			"var fn1 = function(x) { return x + 1; };",
			"var fn2 = function(x) { return x + 1; };",
			"var shared = [1];",
			"var cycArr1 = []; cycArr1.push(cycArr1);",
			"var cycArr2 = []; cycArr2.push(cycArr2);",
			"function matchBox(lhs, rhsVal) { return " + matchBoxJs + "; }",
			"function matchArr(lhs, rhsVal) { return " + emitMatchCall(EIdent("lhs"), "Arr", [EIdent("rhsVal")]) + "; }",
			"function matchNest(lhs, rhsVal) { return " + emitMatchCall(EIdent("lhs"), "Nest", [EIdent("rhsVal")]) + "; }",
			'console.log("nestSame=" + matchNest(__hx_cls_Color.Nest(__hx_cls_Color.Rgb(1, 2, 3)), __hx_cls_Color.Rgb(1, 2, 3)));',
			'console.log("nestDiff=" + matchNest(__hx_cls_Color.Nest(__hx_cls_Color.Rgb(1, 2, 3)), __hx_cls_Color.Rgb(1, 2, 4)));',
			'console.log("nanSelf=" + matchBox(__hx_cls_Color.Box(NaN), NaN));',
			'console.log("nanNull=" + matchBox(__hx_cls_Color.Box(NaN), null));',
			'console.log("infNull=" + matchBox(__hx_cls_Color.Box(Infinity), null));',
			'console.log("infSelf=" + matchBox(__hx_cls_Color.Box(Infinity), Infinity));',
			'console.log("negZero=" + matchBox(__hx_cls_Color.Box(-0.0), 0.0));',
			'console.log("nullNull=" + matchBox(__hx_cls_Color.Box(null), null));',
			'console.log("undefNull=" + matchBox(__hx_cls_Color.Box(undefined), null));',
			'console.log("undefUndef=" + matchBox(__hx_cls_Color.Box(undefined), undefined));',
			'console.log("nullZero=" + matchBox(__hx_cls_Color.Box(null), 0));',
			'console.log("nullFalse=" + matchBox(__hx_cls_Color.Box(null), false));',
			'console.log("nullEmpty=" + matchBox(__hx_cls_Color.Box(null), ""));',
			// Strict primitive inequality (unlike JS loose ==): 0 must not match false or "".
			'if (matchBox(__hx_cls_Color.Box(0), false) || matchBox(__hx_cls_Color.Box(0), "")) throw new Error("loose primitive match");',
			// Distinct cyclic enums must terminate cleanly without stack overflow.
			'var cycEnum1 = __hx_cls_Color.Nest(null); cycEnum1.c = cycEnum1;',
			'var cycEnum2 = __hx_cls_Color.Nest(null); cycEnum2.c = cycEnum2;',
			'if (matchNest(cycEnum1, cycEnum2)) throw new Error("distinct cyclic enums matched");',
			'console.log("fnSame=" + matchBox(__hx_cls_Color.Box(fn1), fn1));',
			'console.log("fnDiff=" + matchBox(__hx_cls_Color.Box(fn1), fn2));',
			'console.log("objSame=" + matchBox(__hx_cls_Color.Box(obj1), obj1));',
			'console.log("objDiff=" + matchBox(__hx_cls_Color.Box(obj1), obj2));',
			'console.log("cycSame=" + matchBox(__hx_cls_Color.Box(cyc1), cyc1));',
			'console.log("cycDiff=" + matchBox(__hx_cls_Color.Box(cyc1), cyc2));',
			'console.log("arrSame=" + matchArr(__hx_cls_Color.Arr([1, 2]), [1, 2]));',
			'console.log("arrDiff=" + matchArr(__hx_cls_Color.Arr([1, 2]), [1, 3]));',
			'console.log("arrLen=" + matchArr(__hx_cls_Color.Arr([1]), [1, 2]));',
			'console.log("arrNest=" + matchArr(__hx_cls_Color.Arr([__hx_cls_Color.Nest(__hx_cls_Color.Red)]), [__hx_cls_Color.Nest(__hx_cls_Color.Red)]));',
			'console.log("arrDag=" + matchArr(__hx_cls_Color.Arr([shared, shared]), [[1], [1]]));',
			'console.log("cycArrSame=" + matchArr(__hx_cls_Color.Arr(cycArr1), cycArr1));',
			'console.log("cycArrDiff=" + matchArr(__hx_cls_Color.Arr(cycArr1), cycArr2));',
			'console.log("otherEnum=" + matchBox(__hx_cls_Color.Box(__hx_cls_OtherEnum.Red), __hx_cls_Color.Red));',
			'console.log("nullSubj=" + matchBox(null, 1));'
		];
		final actual = runCandidateWithProbe(enumStub, [], probeLines.join("\n"), "enumMatchValue");
		assertEqual(actual, expected, "emitEnumMatchValue parity");
		Sys.println("JS_EXPR_PARITY_ENUM_MATCH:PASS");
	}

	/** 4. Verify string/comment-aware `findLastTopLevelSemicolon` and raw block/try emission. */
	static function testStringSafeRawBlockSplit():Void {
		final upstreamSource = 'class Main {\n'
			+ '	static function main():Void {\n'
			+ '		var a = { var s = "a;b"; "c;d"; };\n'
			+ '		var b = { var s = \'x;y\'; \'a;\\\'b;c\'; };\n'
			+ '		var c = { var s = "({[;"; "done;}"; };\n'
			+ '		var d = { var s = "val"; /* ; } */ // ;\n s; };\n'
			+ '		var e = { var s = "(a:b)"; s; };\n'
			+ '		var f = try { var s = "try;ok}"; s; } catch (err:Dynamic) { "err;}"; };\n'
			+ '		var g = { var s = "http://x;y"; s; /* trailing ; */ };\n'
			+ '		var h = { var s = "var x:Int = 1"; s; };\n'
			+ '		var k = { var a = 0; if (true) { a = 1; } /*\n*/ "after_if"; };\n'
			+ '		var m = { while (false) {} // c\n "after_while"; };\n'
			+ '		var n = { if (false) { 1; } // comment\n else { 2; } /* c */ ; "after_else"; };\n'
			+ '		js.Lib.global.console.log([a, b, c, d, e, f, g, h, k, m, n].join("|"));\n'
			+ '	}\n'
			+ '}\n';
		final expected = runUpstreamJs(upstreamSource, "stringSafeSplit");

		final scope = new JsFunctionScope(new haxe.ds.StringMap<String>());
		final exprScope = scope.exprScope();
		final emittedA = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var s = "a;b"; "c;d"; }'), exprScope);
		final emittedB = JsExprEmitter.emit(ETryCatchRaw("opaque_block_expr:{ var s = 'x;y'; 'a;\\'b;c'; }"), exprScope);
		final emittedC = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var s = "({[;"; "done;}"; }'), exprScope);
		final emittedD = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var s = "val"; /* ; } */ // ;\n s; }'), exprScope);
		final emittedE = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var s = "(a:b)"; s; }'), exprScope);
		final emittedF = JsExprEmitter.emit(ETryCatchRaw('try { var s = "try;ok}"; s; } catch (err:Dynamic) { "err;}"; }'), exprScope);
		final emittedG = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var s = "http://x;y"; s; /* trailing ; */ }'), exprScope);
		final emittedH = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var s = "var x:Int = 1"; s; }'), exprScope);
		final emittedK = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var a = 0; if (true) { a = 1; } /*\n*/ "after_if"; }'), exprScope);
		final emittedM = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ while (false) {} // c\n "after_while"; }'), exprScope);
		final emittedN = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ if (false) { 1; } // comment\n else { 2; } /* c */ ; "after_else"; }'),
			exprScope);
		final emittedTemplate = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var x = 1; `p; $${"q;}"}; r`; }'), exprScope);
		final emittedCastQuestion = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ ("a?b":String); }'), exprScope);
		final emittedTabReturn = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var x = 1; return\t"tab_ret"; }'), exprScope);
		final emittedCommentReturn = JsExprEmitter.emit(ETryCatchRaw('opaque_block_expr:{ var x = 1; /* c */ return /* c */ "comment_ret"; }'), exprScope);

		final stub = 'class Main { static function main():Void {} }\n';
		final probe = 'var a = '
			+ emittedA
			+ ';\n'
			+ 'var b = '
			+ emittedB
			+ ';\n'
			+ 'var c = '
			+ emittedC
			+ ';\n'
			+ 'var d = '
			+ emittedD
			+ ';\n'
			+ 'var e = '
			+ emittedE
			+ ';\n'
			+ 'var f = '
			+ emittedF
			+ ';\n'
			+ 'var g = '
			+ emittedG
			+ ';\n'
			+ 'var h = '
			+ emittedH
			+ ';\n'
			+ 'var k = '
			+ emittedK
			+ ';\n'
			+ 'var m = '
			+ emittedM
			+ ';\n'
			+ 'var n = '
			+ emittedN
			+ ';\n'
			+ 'var t = '
			+ emittedTemplate
			+ ';\n'
			+ 'if (t !== "p; q;}; r") throw new Error("template literal split failed: " + t);\n'
			+ 'var cq = '
			+ emittedCastQuestion
			+ ';\n'
			+ 'if (cq !== "a?b") throw new Error("cast hint with ? inside string failed: " + cq);\n'
			+ 'var tr = '
			+ emittedTabReturn
			+ ';\n'
			+ 'if (tr !== "tab_ret") throw new Error("tab return failed: " + tr);\n'
			+ 'var cr = '
			+ emittedCommentReturn
			+ ';\n'
			+ 'if (cr !== "comment_ret") throw new Error("comment return failed: " + cr);\n'
			+ 'console.log([a, b, c, d, e, f, g, h, k, m, n].join("|"));\n';
		final actual = runCandidateWithProbe(stub, [], probe, "stringSafeSplit");
		assertEqual(actual, expected, "string-safe raw block split parity");
		Sys.println("JS_EXPR_PARITY_STRING_SPLIT:PASS");
	}

	/** 5. Compare inheritance-, interface-, and enum-aware `emitTryExpr` (`__hxhx_try`) against upstream Haxe 4.3.7. */
	static function testTryExprParity():Void {
		final upstreamSource = sharedHierarchyDecls()
			+ 'class Main {\n'
			+ '	static function classify(v:Dynamic):String {\n'
			+ '		return try {\n'
			+ '			throw v;\n'
			+ '		} catch (e:Derived) {\n'
			+ '			"Derived";\n'
			+ '		} catch (e:IRoot) {\n'
			+ '			"IRoot";\n'
			+ '		} catch (e:Color) {\n'
			+ '			"Color";\n'
			+ '		} catch (e:Int) {\n'
			+ '			"Int";\n'
			+ '		} catch (e:Float) {\n'
			+ '			"Float";\n'
			+ '		} catch (e:Bool) {\n'
			+ '			"Bool";\n'
			+ '		} catch (e:String) {\n'
			+ '			"String";\n'
			+ '		} catch (e:Array<Dynamic>) {\n'
			+ '			"Array";\n'
			+ '		} catch (e:Dynamic) {\n'
			+ '			"Dynamic";\n'
			+ '		};\n'
			+ '	}\n'
			+ '	static function classifyBase(v:Dynamic):String {\n'
			+ '		return try {\n'
			+ '			throw v;\n'
			+ '		} catch (e:Base) {\n'
			+ '			"Base";\n'
			+ '		} catch (e:Dynamic) {\n'
			+ '			"Other";\n'
			+ '		};\n'
			+ '	}\n'
			+ '	static function classifySubIface(v:Dynamic):String {\n'
			+ '		return try {\n'
			+ '			throw v;\n'
			+ '		} catch (e:ISub) {\n'
			+ '			"ISub";\n'
			+ '		} catch (e:Dynamic) {\n'
			+ '			"Other";\n'
			+ '		};\n'
			+ '	}\n'
			+ '	static function main():Void {\n'
			+ '		var cases:Array<{label:String, val:Dynamic}> = [\n'
			+ '			{label: "Derived", val: new Derived()},\n'
			+ '			{label: "Base", val: new Base()},\n'
			+ '			{label: "Unrelated", val: new Unrelated()},\n'
			+ '			{label: "Color.Red", val: Color.Red},\n'
			+ '			{label: "Color.Rgb", val: Color.Rgb(1, 2, 3)},\n'
			+ '			{label: "OtherEnum.Red", val: OtherEnum.Red},\n'
			+ '			{label: "42", val: 42},\n'
			+ '			{label: "2.0", val: 2.0},\n'
			+ '			{label: "-0.0", val: -0.0},\n'
			+ '			{label: "3.5", val: 3.5},\n'
			+ '			{label: "NaN", val: Math.NaN},\n'
			+ '			{label: "Inf", val: Math.POSITIVE_INFINITY},\n'
			+ '			{label: "-Inf", val: Math.NEGATIVE_INFINITY},\n'
			+ '			{label: "minI32", val: -2147483648.0},\n'
			+ '			{label: "underI32", val: -2147483649.0},\n'
			+ '			{label: "overI32", val: 2147483648.0},\n'
			+ '			{label: "Bool", val: true},\n'
			+ '			{label: "String", val: "hi"},\n'
			+ '			{label: "boxedStr", val: js.Syntax.code("new String(\'hi\')")},\n'
			+ '			{label: "Array", val: [1]},\n'
			+ '			{label: "protoArr", val: js.Syntax.code("Object.create(Array.prototype)")},\n'
			+ '			{label: "spoofEnum", val: js.Syntax.code("({__enum__: \'Color\'})")},\n'
			+ '			{label: "undef", val: js.Syntax.code("undefined")},\n'
			+ '			{label: "null", val: null}\n'
			+ '		];\n'
			+ '		for (c in cases) {\n'
			+ '			js.Lib.global.console.log(c.label + "=" + classify(c.val) + "|" + classifyBase(c.val) + "|" + classifySubIface(c.val));\n'
			+ '		}\n'
			+ '	}\n'
			+ '}\n';
		final expected = runUpstreamJs(upstreamSource, "tryExpr");

		final scope = new JsFunctionScope(makeHierarchyClassRefs());
		scope.declareLocal("v");
		final exprScope = scope.exprScope();

		function catchCase(typeHint:String, tag:String):HxExpr {
			return EArrayDecl([EString("e"), EString(typeHint), ELambda(["e"], EString(tag))]);
		}

		final classifyExpr:HxExpr = ECall(EIdent("__hxhx_try"), [
			ELambda([], ECall(EIdent("__hxhx_throw"), [EIdent("v")])),
			EArrayDecl([
				catchCase("Derived", "Derived"),
				catchCase("IRoot", "IRoot"),
				catchCase("Color", "Color"),
				catchCase("Int", "Int"),
				catchCase("Float", "Float"),
				catchCase("Bool", "Bool"),
				catchCase("String", "String"),
				catchCase("Array<Dynamic>", "Array"),
				catchCase("Dynamic", "Dynamic")
			]),
			ENull
		]);
		final classifyBaseExpr:HxExpr = ECall(EIdent("__hxhx_try"), [
			ELambda([], ECall(EIdent("__hxhx_throw"), [EIdent("v")])),
			EArrayDecl([catchCase("Base", "Base"), catchCase("Dynamic", "Other")]),
			ENull
		]);
		final classifySubIfaceExpr:HxExpr = ECall(EIdent("__hxhx_try"), [
			ELambda([], ECall(EIdent("__hxhx_throw"), [EIdent("v")])),
			EArrayDecl([catchCase("ISub", "ISub"), catchCase("Dynamic", "Other")]),
			ENull
		]);

		final classifyJs = JsExprEmitter.emit(classifyExpr, exprScope);
		final classifyBaseJs = JsExprEmitter.emit(classifyBaseExpr, exprScope);
		final classifySubIfaceJs = JsExprEmitter.emit(classifySubIfaceExpr, exprScope);
		// Exercise normalized Null/StdTypes/whitespace hints, unresolved runtime lookup (__hx_classes,
		// $hxEnums, legacyFallback), cross-package non-collision, and unmatched-catch rethrow.
		final nullWrappedCatchJs = JsExprEmitter.emit(ECall(EIdent("__hxhx_try"), [
			ELambda([], ECall(EIdent("__hxhx_throw"), [EIdent("v")])),
			EArrayDecl([
				catchCase("IOther", "IOther"),
				catchCase("  other.Base  ", "OtherPkg"),
				catchCase("  Null< Base >  ", "Base"),
				catchCase("StdTypes.Null<Int>", "Int")
			]),
			ENull
		]), exprScope);
		final unresolvedCatchJs = JsExprEmitter.emit(ECall(EIdent("__hxhx_try"), [
			ELambda([], ECall(EIdent("__hxhx_throw"), [EIdent("v")])),
			EArrayDecl([
				catchCase("other.Base", "OtherPkg"),
				catchCase("IRoot", "IRoot"),
				catchCase("Color", "Color"),
				catchCase("LegacyErr", "Legacy"),
				catchCase("Dynamic", "Other")
			]),
			ENull
		]), null);

		assertContains(classifyJs, "__hx_is_nominal(__hx_err, __hx_cls_IRoot)", "emitTryExpr must route nominal/interface catches through __hx_is_nominal");
		assertNotContains(classifyJs, ".__hx_name ===", "resolved emitTryExpr catches must not use flat __hx_name checks");

		final candidateStub = sharedHierarchyDecls() + 'class Main {\n' + '	static function main():Void {\n' + '		var _b = new Base();\n'
			+ '		var _d = new Derived();\n' + '		var _u = new Unrelated();\n' + '		var _c = Color.Rgb(1, 2, 3);\n' + '		var _o = OtherEnum.Red;\n' + '	}\n'
			+ '}\n';
		final probeLines = [
			"function classify(v) { return " + classifyJs + "; }",
			"function classifyBase(v) { return " + classifyBaseJs + "; }",
			"function classifySubIface(v) { return " + classifySubIfaceJs + "; }",
			"function classifyNullWrapped(v) { return " + nullWrappedCatchJs + "; }",
			"function classifyUnresolved(v) { return " + unresolvedCatchJs + "; }",
			"var cases = [",
			'  {label: "Derived", val: new __hx_cls_Derived()},',
			'  {label: "Base", val: new __hx_cls_Base()},',
			'  {label: "Unrelated", val: new __hx_cls_Unrelated()},',
			'  {label: "Color.Red", val: __hx_cls_Color.Red},',
			'  {label: "Color.Rgb", val: __hx_cls_Color.Rgb(1, 2, 3)},',
			'  {label: "OtherEnum.Red", val: __hx_cls_OtherEnum.Red},',
			'  {label: "42", val: 42},',
			'  {label: "2.0", val: 2.0},',
			'  {label: "-0.0", val: -0.0},',
			'  {label: "3.5", val: 3.5},',
			'  {label: "NaN", val: NaN},',
			'  {label: "Inf", val: Infinity},',
			'  {label: "-Inf", val: -Infinity},',
			'  {label: "minI32", val: -2147483648.0},',
			'  {label: "underI32", val: -2147483649.0},',
			'  {label: "overI32", val: 2147483648.0},',
			'  {label: "Bool", val: true},',
			'  {label: "String", val: "hi"},',
			'  {label: "boxedStr", val: new String("hi")},',
			'  {label: "Array", val: [1]},',
			'  {label: "protoArr", val: Object.create(Array.prototype)},',
			'  {label: "spoofEnum", val: {__enum__: "Color"}},',
			'  {label: "undef", val: undefined},',
			'  {label: "null", val: null}',
			"];",
			"for (var i = 0; i < cases.length; i++) {",
			'  var c = cases[i]; console.log(c.label + "=" + classify(c.val) + "|" + classifyBase(c.val) + "|" + classifySubIface(c.val));',
			"}",
			'if (classifyNullWrapped(new __hx_cls_Derived()) !== "Base") throw new Error("Null<Base> catch failed");',
			'if (classifyNullWrapped(7) !== "Int") throw new Error("StdTypes.Null<Int> catch failed");',
			'var rethrown = false; try { classifyNullWrapped("unmatched"); } catch (e) { rethrown = (e === "unmatched"); }',
			'if (!rethrown) throw new Error("unmatched catch must rethrow");',
			'if (classifyUnresolved(new __hx_cls_Derived()) !== "IRoot") throw new Error("unresolved __hx_classes lookup failed");',
			'if (classifyUnresolved(__hx_cls_Color.Red) !== "Color") throw new Error("unresolved $$hxEnums lookup failed");',
			'if (classifyUnresolved({__hx_name: "LegacyErr"}) !== "Legacy") throw new Error("unresolved legacy fallback failed");'
		];
		final actual = runCandidateWithProbe(candidateStub, [], probeLines.join("\n"), "tryExpr");
		assertEqual(actual, expected, "emitTryExpr parity");
		Sys.println("JS_EXPR_PARITY_TRY_EXPR:PASS");
	}

	static function main():Void {
		testIsTypeTestParity();
		testRangeValueParity();
		testEnumMatchValueParity();
		testStringSafeRawBlockSplit();
		testTryExprParity();
		Sys.println("JS_EXPR_PARITY:PASS");
	}
}
