import haxe.Timer;
import haxe.io.Path;
import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	Regression test for exponential anonymous-literal and chained-receiver
	re-inference in `TyperStage` (`resolveMethodCall` + `TyCallArgumentContext.sharedAnonymous`
	+ `EField` call dispatch).

	Why this exists:
	Lowering `macro @:pos(...)` quotations with many nested `+` terms (such as
	`utest.utils.TestBuilder.parseSpecBinop`) produces 14-20+ nested
	`ExprDef.*({expr: ..., pos: ...})` calls whose arguments are anonymous object
	literals passed to `haxe.macro.Expr` parameters. Previously:
	1. Pass 1 inferred each anonymous literal with `expected = null`,
	2. Pass 2 (`methodArgumentOrder`) re-inferred it on a forked scope with
	   `expected = haxe.macro.Expr`, and
	3. Pass 3 (contextual refinement) re-inferred it a third time with the same
	   `expected = haxe.macro.Expr`.
	At depth D, that exploded to O(3^D) recursive traversals and hung Gate 1 Lite.

	What this verifies:
	1. A macro module containing 20-deep nested reified `+` chains, `macro class`
	   with `$b{exprs}`, `macro @:pos(...) arr.push({ ... })` with `$v{}` and
	   `$name` field splices, 18-deep nested map literals, and a 20-deep fluent
	   method chain types and projects through `Stage3Compiler` in well under 10s
	   even under `--interp`.
	2. Contextual anonymous-literal and map-literal overload resolution, generic
	   structural specialization, sibling-argument monomorph constraints, static
	   extension (`using`) fallback on incompatible literals, and rejection
	   diagnostics (`No compatible method signature`) all keep exact semantics.
**/
class M14Stage3DeepReificationPerfTest {
	static var nextRequestId:Int = 9800;

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw "M14Stage3DeepReificationPerfTest failed: " + message;
	}

	static function ensureDir(path:String):Void {
		if (FileSystem.exists(path))
			return;
		final parent = Path.directory(path);
		if (parent != null && parent.length > 0 && parent != path)
			ensureDir(parent);
		FileSystem.createDirectory(path);
	}

	static function deleteTree(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteTree(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function runStage3NoEmit(srcDir:String, outDir:String, mainClass:String, extraArgs:Array<String>):{code:Int, output:String} {
		final request = CompilationRequestContext.server(nextRequestId++);
		final args = ["--hxhx-no-run", "--hxhx-no-emit", "--hxhx-out", outDir, "-cp", srcDir].concat(extraArgs).concat(["-main", mainClass]);
		final code = Stage3Compiler.runRequest(args, request);
		final buf = new StringBuf();
		for (event in request.output.events())
			buf.add(event.text);
		request.close(code == 0);
		return {code: code, output: buf.toString()};
	}

	static function checkDeepReificationAndChains(root:String):Void {
		final srcDir = Path.join([root, "deep_src"]);
		final outDir = Path.join([root, "deep_out"]);
		ensureDir(srcDir);

		// Build a 22-term `+` chain inside `macro @:pos(pos) { ... }`.
		// Before the fix, depth 22 produced > 3^22 (~31 billion) recursive `inferExprType` calls;
		// even O(2^22) (~4.2 million) would exceed the 30s ceiling under `--interp`.
		final concatTerms = new Array<String>();
		concatTerms.push('"Failed: "');
		for (i in 0...22)
			concatTerms.push(i % 2 == 0 ? "$v{leftStr}" : '" sep' + i + ' "');

		// Build an 18-level nested Map<String, Int> literal wrapper call.
		var nestedMap = 'wrapMap(["leaf" => 1])';
		for (i in 0...18)
			nestedMap = 'wrapMap(["k' + i + '" => ' + nestedMap + '])';

		// Build a 20-deep fluent method call chain.
		final fluent = new StringBuf();
		fluent.add("new Fluent()");
		for (i in 0...20)
			fluent.add('.step(' + i + ')');

		final macroSource = [
			"import haxe.macro.Expr;",
			"",
			"class Fluent {",
			"\tpublic var total:Int = 0;",
			"\tpublic function new() {}",
			"\tpublic function step(n:Int):Fluent {",
			"\t\ttotal += n;",
			"\t\treturn this;",
			"\t}",
			"}",
			"",
			"class DeepMacro {",
			"\tstatic function wrapMap(m:Map<String, Int>):Int {",
			"\t\treturn m == null ? 0 : 1;",
			"\t}",
			"",
			"\tstatic function buildDeep(pos:Position, left:Expr, right:Expr, leftStr:String, name:String, deps:Array<String>):Array<Field> {",
			"\t\tfinal exprs:Array<Expr> = [];",
			"\t\texprs.push(macro @:pos(pos) {",
			"\t\t\tvar _left = $left;",
			"\t\t\tvar _right = $right;",
			"\t\t\tvar _msg = " + concatTerms.join(" + ") + ";",
			"\t\t\ttrace(_msg);",
			"\t\t});",
			"\t\texprs.push(macro @:pos(pos) arr.push({",
			"\t\t\tname: $v{name},",
			"\t\t\tdependencies: $v{deps},",
			"\t\t\texecute: function() {",
			"\t\t\t\tthis.$name();",
			"\t\t\t\treturn 0;",
			"\t\t\t}",
			"\t\t}));",
			"\t\tfinal td = macro class Dummy {",
			"\t\t\t@:noCompletion @:keep public function init():Array<String>",
			"\t\t\t\t$b{exprs}",
			"\t\t};",
			"\t\tfinal _m = " + nestedMap + ";",
			"\t\tfinal _f = " + fluent.toString() + ";",
			"\t\treturn td.fields;",
			"\t}",
			"",
			"\tstatic function main():Void {}",
			"}"
		].join("\n");

		File.saveContent(Path.join([srcDir, "DeepMacro.hx"]), macroSource);

		final started = Timer.stamp();
		final result = runStage3NoEmit(srcDir, outDir, "DeepMacro", [
			"--hxhx-macro-classpath",
			srcDir,
			"-cp",
			"packages/hxhx-core/macro_plugin_std",
			"-cp",
			"packages/hxhx-core/src"
		]);
		final elapsed = Timer.stamp() - started;
		require(result.code == 0, "deep reification compile failed (exit " + result.code + "):\n" + result.output);
		require(elapsed < 30.0, "deep reification took too long (" + elapsed + "s >= 30.0s); exponential re-inference may have regressed");
		Sys.println("DEEP_REIFICATION_PERF:PASS elapsed=" + Std.string(Math.round(elapsed * 1000)) + "ms");
	}

	static function typeSource(source:String, name:String):TypedModule {
		final parsed = ParserStage.parse(source, name + ".hx");
		final module = new ResolvedModule(name, name + ".hx", parsed);
		return TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
	}

	static function expectRejected(source:String, name:String, expectedSubstring:String):Void {
		var matched = false;
		var actualMessage = "<accepted>";
		try {
			typeSource(source, name);
		} catch (error:TyperError) {
			actualMessage = error.message;
			matched = error.message.indexOf(expectedSubstring) >= 0;
		}
		require(matched, name + ": expected TyperError containing `" + expectedSubstring + "`, got `" + actualMessage + "`");
	}

	static function checkOverloadGenericAndMonomorphSemantics(root:String):Void {
		// 1. Overloaded anonymous shapes, empty-array literal disambiguation, Map literal overloads,
		//    generic specialization, sibling-argument monomorphs, and `using` extension fallback.
		final srcDir = Path.join([root, "sem_src"]);
		final outDir = Path.join([root, "sem_out"]);
		ensureDir(srcDir);

		final okSource = [
			"using Main.ExtInt;",
			"using Main.ExtStr;",
			"using Main.ExtArrInt;",
			"using Main.ExtArrStr;",
			"using Main.ExtBlock2;",
			"using Main.ExtBlock1;",
			"",
			"typedef IntRow = {var items:Array<Int>;};",
			"typedef StrRow = {var items:Array<String>;};",
			"",
			"extern class Overloaded {",
			"\t@:overload(function(x:{var b:String;}):String {})",
			"\tpublic static function shape(x:{var a:Int;}):Int;",
			"",
			"\t@:overload(function(row:StrRow, marker:String):String {})",
			"\tpublic static function withEmpty(row:IntRow, marker:Int):Int;",
			"",
			"\t@:overload(function(m:Map<Int, String>):String {})",
			"\tpublic static function chooseMap(m:Map<String, Int>):Int;",
			"",
			"\t@:overload(function(row:StrRow, n:Int):String {})",
			"\tpublic static function chooseMonomorph(row:IntRow, n:Int):Int;",
			"}",
			"",
			"class ExtInt {",
			"\tpublic static function tag(self:{var v:Int;}):Int return self.v;",
			"}",
			"",
			"class ExtStr {",
			"\tpublic static function tag(self:{var v:String;}):String return self.v;",
			"}",
			"",
			"class ExtArrInt {",
			"\tpublic static function tagArr(self:Array<Int>, n:Int):Int return self.length + n;",
			"}",
			"",
			"class ExtArrStr {",
			"\tpublic static function tagArr(self:Array<String>, n:Int):String return self.join(\",\") + n;",
			"}",
			"",
			"class ExtBlock1 {",
			"\tpublic static function runBlock(self:{var a:Array<Int>;}, x:String):Int return 1;",
			"}",
			"",
			"class ExtBlock2 {",
			"\tpublic static function runBlock(self:{var a:Array<String>;}, x:String):String return x;",
			"}",
			"",
			"@:using(Main.BoxToolsInt)",
			"@:using(Main.BoxToolsStr)",
			"class UsingBox<T> {",
			"\tpublic function new() {}",
			"\tpublic function set(v:T):Int return 1;",
			"}",
			"",
			"class BoxToolsInt {",
			"\tpublic static function ping(self:UsingBox<Int>, n:Int):Int return n;",
			"}",
			"",
			"class BoxToolsStr {",
			"\tpublic static function ping(self:UsingBox<String>, n:Int):String return \"\" + n;",
			"}",
			"",
			"class Main {",
			"\tstatic function wrap<T>(box:{var value:T;}):T return box.value;",
			"\tstatic function pair<T>(left:{var a:T;}, right:T):T return right;",
			"\tstatic function consume(row:IntRow, n:Int):Int return row.items.length + n;",
			"\tstatic function acceptFloatField(box:{var n:Float;}):Float return box.n;",
			"",
			"\tstatic function main():Void {",
			"\t\tfinal r1:Int = Overloaded.shape({a: 1});",
			"\t\tfinal r2:String = Overloaded.shape({b: \"ok\"});",
			"\t\tfinal e1:Int = Overloaded.withEmpty({items: []}, 1);",
			"\t\tfinal e2:String = Overloaded.withEmpty({items: []}, \"s\");",
			"\t\tfinal m1:Int = Overloaded.chooseMap([\"a\" => 1]);",
			"\t\tfinal m2:String = Overloaded.chooseMap([1 => \"a\"]);",
			"\t\tfinal g1:Int = wrap({value: 42});",
			"\t\tfinal g2:String = wrap({value: \"hi\"});",
			"\t\tfinal p1:Int = pair({a: 10}, 20);",
			"\t\tfinal f1:Float = acceptFloatField({n: 1});",
			"\t\tfinal x = [];",
			"\t\tfinal c1:Int = consume({items: x}, x.push(1));",
			"\t\tfinal z = [];",
			"\t\tfinal c2:Int = Overloaded.chooseMonomorph({items: z}, z.push(2));",
			"\t\tfinal u1:Int = ({v: 7}).tag();",
			"\t\tfinal u2:String = ({v: \"seven\"}).tag();",
			"\t\tfinal v = \"hello\";",
			"\t\tfinal b1:String = ({a: {var v = 1; [\"ok\"];}}).runBlock(v.toUpperCase());",
			"\t\tfinal arr = [];",
			"\t\tfinal a1:Int = arr.tagArr(arr.push(1));",
			"\t\tfinal box = new UsingBox();",
			"\t\tfinal l1:Int = box.ping(box.set(1));",
			"\t\ttrace(r1 + r2 + e1 + e2 + m1 + m2 + g1 + g2 + p1 + f1 + c1 + c2 + u1 + u2 + b1 + a1 + l1);",
			"\t}",
			"}"
		].join("\n");

		File.saveContent(Path.join([srcDir, "Main.hx"]), okSource);
		final okResult = runStage3NoEmit(srcDir, outDir, "Main", []);
		require(okResult.code == 0, "semantics fixture failed to type:\n" + okResult.output);

		// 2. Negative checks: invalid anonymous literal field type must still report
		//    `No compatible method signature`, generic mismatch must fail, and sibling
		//    monomorph conflict must fail.
		expectRejected("class Main { static function take(r:{var a:Int;}):Void {} static function main():Void { take({a: \"bad\"}); } }", "WrongFieldType",
			"No compatible method signature for take");
		expectRejected("class Main { static function take(r:{var a:Int;}):Void {} static function main():Void { take({a: 1, extra: 2}); } }", "ExtraField",
			"No compatible method signature for take");
		expectRejected("class Main { static function pair<T>(left:{var a:T;}, right:T):T return right; static function main():Void { pair({a: 1}, \"bad\"); } }",
			"GenericMismatch", "No compatible method signature for pair");
		expectRejected("class Main { static function take(r:{var x:Int;}, s:String):Int return 1; static function main():Void { var v; take({x: v}, v = \"bad\"); } }",
			"UnannotatedLocalSiblingAssign", "No compatible method signature for take");

		final monoBadSrc = Path.join([root, "mono_bad_src"]);
		final monoBadOut = Path.join([root, "mono_bad_out"]);
		ensureDir(monoBadSrc);
		File.saveContent(Path.join([monoBadSrc, "Main.hx"]), [
			"typedef IntRow = {var items:Array<Int>;};",
			"class Main {",
			"\tstatic function consume(row:IntRow, n:Int):Int return n;",
			"\tstatic function main():Void {",
			"\t\tfinal y = [];",
			"\t\tconsume({items: y}, y.push(\"bad\"));",
			"\t}",
			"}"
		].join("\n"));
		final monoBad = runStage3NoEmit(monoBadSrc, monoBadOut, "Main", []);
		require(monoBad.code != 0 && monoBad.output.indexOf("member call conflicts with generic constructor constraints") >= 0,
			"conflicting sibling monomorph mutation `consume({items: y}, y.push(\"bad\"))` must fail with `member call conflicts with generic constructor constraints`, got:\n" +
			monoBad.output);

		// Open constructor field read hidden behind anonymous-literal expected type:
		// sibling argument `b.set("bad")` binds `Box<String>`, so `{x: b.v}` must fail
		// against `{var x:Int;}` instead of short-circuiting to Pass 1.
		final boxBadSrc = Path.join([root, "box_bad_src"]);
		final boxBadOut = Path.join([root, "box_bad_out"]);
		ensureDir(boxBadSrc);
		File.saveContent(Path.join([boxBadSrc, "Main.hx"]), [
			"class Box<T> {",
			"\tpublic var v:T;",
			"\tpublic function new() {}",
			"\tpublic function set(x:T):Int return 1;",
			"}",
			"class Main {",
			"\tstatic function take(r:{var x:Int;}, n:Int):Int return n;",
			"\tstatic function main():Void {",
			"\t\tfinal b = new Box();",
			"\t\ttake({x: b.v}, b.set(\"bad\"));",
			"\t}",
			"}"
		].join("\n"));
		final boxBad = runStage3NoEmit(boxBadSrc, boxBadOut, "Main", []);
		require(boxBad.code != 0 && boxBad.output.indexOf("No compatible method signature for take") >= 0,
			"sibling monomorph refinement `take({x: b.v}, b.set(\"bad\"))` must fail with `No compatible method signature for take`, got:\n" + boxBad.output);

		// Pass-1 fallback after a failing block inside an anonymous literal must not
		// leave an inner local shadowing `receiver` for candidate evaluation or rejection.
		final fallbackShadowSrc = Path.join([root, "fallback_shadow_src"]);
		final fallbackShadowOut = Path.join([root, "fallback_shadow_out"]);
		ensureDir(fallbackShadowSrc);
		File.saveContent(Path.join([fallbackShadowSrc, "Main.hx"]), [
			"class Box<T> { public function new() {} }",
			"class Foo { public function new() {} public function m(r:{var a:Array<Int>;}):Void {} }",
			"class Main {",
			"\tstatic function touch(a:Array<Int>):Void {}",
			"\tstatic function main():Void {",
			"\t\tfinal x = new Foo();",
			"\t\tx.m({a: { var x = new Box(); [\"ok\"]; }});",
			"\t}",
			"}"
		].join("\n"));
		final fallbackShadow = runStage3NoEmit(fallbackShadowSrc, fallbackShadowOut, "Main", []);
		require(fallbackShadow.code != 0
			&& fallbackShadow.output.indexOf("No compatible method signature for m") >= 0
			&& fallbackShadow.output.indexOf("member call conflicts with generic constructor constraints") < 0,
			"fallback shadowed receiver must fail with `No compatible method signature for m`, got:\n"
			+ fallbackShadow.output);

		Sys.println("DEEP_REIFICATION_SEMANTICS:PASS");
	}

	static function main():Void {
		final root = Path.normalize(".tmp/m14_stage3_deep_reification_perf_" + Std.string(Date.now().getTime()) + "_" + Std.string(nextRequestId++) + "_"
			+ Std.string(Std.random(0x3fffffff)));
		ensureDir(root);
		try {
			checkDeepReificationAndChains(root);
			checkOverloadGenericAndMonomorphSemantics(root);
		} catch (error:Dynamic) {
			deleteTree(root);
			throw error;
		}
		deleteTree(root);
		Sys.println("M14_STAGE3_DEEP_REIFICATION_PERF:PASS");
	}
}
