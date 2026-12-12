import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	Comprehensive upstream-oracle parity and fail-closed verification for the
	Stage3 OCaml generic-method ABI (`Stage3OcamlGenericMethods`,
	`Stage3OcamlGenericShapes`, erased equality, `Position` sentinel carrier, and
	real stdlib `Lambda` / `haxe.macro.Printer` compilation).

	Covers:
	1. `Lambda.has` and `Lambda.indexOf` across `Array<Enum>` (singleton + fresh
	   vs shared payload constructors), `Array<Bool>`, `Array<Null<Bool>>`,
	   `Array<Int>`, `Array<Float>` (including `Math.NaN != Math.NaN`),
	   `Array<String>`, `Array<MyClass>` (physical identity), `Array<{x:Int}>`
	   (physical identity), `Array<ClosureEnum>` (`TLazy`-shaped closure payload),
	   `Array<BoolAbstract>`, `List<Int>`, `List<Bool>`, `List<Enum>`, custom
	   structural `{iterator: () -> ...}` for `Int` and `Bool`, custom class
	   iterables, live array mutation, and multi-iteration.
	2. `Lambda.iter`, `Lambda.exists`, `Lambda.foreach`, `Lambda.fold`,
	   `Lambda.foldi`, `Lambda.count` (omitted `?pred`, explicit `null`, nullable
	   callback variable holding `null`, and active predicate), `Lambda.find`
	   (`Null<Int>`, `Null<Bool>`, `Null<String>`, `Null<Enum>` found and
	   not-found), `Lambda.findIndex`, `Lambda.map`, `Lambda.filter`, `Lambda.empty`,
	   and `Lambda.array`.
	3. Optional-parameter generic methods (`opt<T>(v:T, f:T->String, prefix = "")`
	   with 3 args and 2 args across `Null<Enum>`, `Null<Anon>`, `Null<Bool>`,
	   and literal `null`; optional `Int`/`Float` and skipped non-trailing
	   optional parameters).
	4. Real `haxe.macro.Printer` compile + execute parity against upstream
	   `haxe --run Main` (`printField` with `access: [APublic, AFinal]`,
	   `printExpr`, `printExprWithPositions`), plus `-D macro` compilation of
	   `haxe.macro.Printer` verifying `Position` optional sentinel acceptance.
	5. Fail-closed emit diagnostics for `Array<Bool>` / `Array<Null<Bool>>`
	   crossing `Array<Erased(T)>`, optional `Bool` parameters on generic methods,
	   `Map` entering `Iterable<T>`, and captures of optional-parameter generic
	   methods.
**/
class M14Stage3GenericLambdaTest {
	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_stage3_generic_lambda_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(root);
		try {
			final t0 = haxe.Timer.stamp();
			verifyFailClosedNegatives(root);
			verifyDynamicStructuralTypingControls(root);
			final t1 = haxe.Timer.stamp();
			Sys.println("TIMING_NEGATIVES=" + formatSeconds(t1 - t0));
			verifyPositionOptionalSentinelUnderMacroDefine(root);
			final t2 = haxe.Timer.stamp();
			Sys.println("TIMING_MACRO_POS=" + formatSeconds(t2 - t1));
			verifyGenericLambdaAndPrinterRuntimeParity(root);
			final t3 = haxe.Timer.stamp();
			Sys.println("TIMING_PARITY_AND_PRINTER=" + formatSeconds(t3 - t2));
			Sys.println("TIMING_TOTAL=" + formatSeconds(t3 - t0));
		} catch (error:haxe.Exception) {
			deleteRecursive(root);
			throw error;
		}
		deleteRecursive(root);
		Sys.println("M14_STAGE3_GENERIC_LAMBDA:PASS");
	}

	static function verifyGenericLambdaAndPrinterRuntimeParity(root:String):Void {
		final srcDir = root + "/lambda_printer_parity/src";
		final stubDir = writePrinterContextStub(root + "/lambda_printer_parity");
		FileSystem.createDirectory(srcDir);
		File.saveContent(srcDir + "/Main.hx", genericLambdaParitySource());
		File.saveContent(srcDir + "/PrinterParity.hx", realMacroPrinterSource());
		final expected = runUpstream(srcDir);
		final built = compileWithStage3(root + "/lambda_printer_parity", srcDir, ["-cp", stubDir]);
		require(built.code == 0, "Stage3 compilation of generic Lambda + haxe.macro.Printer parity suite failed:\n" + built.output);
		require(built.output.indexOf("Warning 20") < 0, "Unexpected OCaml Warning 20 in generic Lambda + haxe.macro.Printer parity build:\n" + built.output);
		final actual = runBinary(root + "/lambda_printer_parity/out/out.exe");
		require(actual == expected,
			"generic Lambda + haxe.macro.Printer output differs from upstream haxe:\n--- actual ---\n"
			+ actual
			+ "\n--- expected ---\n"
			+ expected);
		Sys.println("M14_STAGE3_GENERIC_LAMBDA_PARITY:PASS");
		Sys.println("M14_STAGE3_GENERIC_LAMBDA_PRINTER:PASS");
	}

	static function verifyPositionOptionalSentinelUnderMacroDefine(root:String):Void {
		final srcDir = root + "/position_macro_define/src";
		final stubDir = writePrinterContextStub(root + "/position_macro_define");
		FileSystem.createDirectory(srcDir);
		File.saveContent(srcDir + "/Main.hx", [
			"import haxe.macro.Expr;",
			"class Main {",
			"\tstatic function mkPos(min:Int, max:Int):Position {",
			"\t\treturn cast {file: \"Test.hx\", min: min, max: max};",
			"\t}",
			"\tstatic function acceptPos(s:String, ?p:Position = null):String {",
			"\t\tfinal base = mkPos(1, 2);",
			"\t\tfunction add(label:String, ?localPos = null):String {",
			"\t\t\tif (localPos == null) localPos = base;",
			"\t\t\tfinal info = haxe.macro.Context.getPosInfos(localPos);",
			"\t\t\treturn label + \":\" + info.min + \"-\" + info.max;",
			"\t\t}",
			"\t\treturn p == null ? add(s) : add(s, p);",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tfinal custom = mkPos(20, 35);",
			"\t\tfinal twin = mkPos(20, 35);",
			"\t\tfinal nilPos:Null<Position> = null;",
			"\t\tfinal eqSelf = custom == custom;",
			"\t\tfinal eqTwin = custom == twin;",
			"\t\tfinal eqNull = custom == null;",
			"\t\tfinal nilEqNull = nilPos == null;",
			"\t\tSys.println(acceptPos(\"def\") + \"|\" + acceptPos(\"arg\", custom) + \"|\" + eqSelf + \",\" + eqTwin + \",\" + eqNull + \",\" + nilEqNull);",
			"\t}",
			"}"
		].join("\n"));
		final built = compileWithStage3(root + "/position_macro_define", srcDir, ["-cp", stubDir, "-D", "macro"]);
		require(built.code == 0, "Stage3 compilation of Position optional sentinel under -D macro failed:\n" + built.output);
		require(built.output.indexOf("Warning 20") < 0, "Unexpected OCaml Warning 20 in -D macro Position build:\n" + built.output);
		final actual = StringTools.trim(runBinary(root + "/position_macro_define/out/out.exe"));
		require(actual == "def:1-2|arg:20-35|true,false,false,true", "unexpected output from -D macro Position sentinel test: " + actual);
		Sys.println("M14_STAGE3_GENERIC_LAMBDA_MACRO_POS:PASS");
	}

	/**
		Provide a minimal `haxe.macro.Context` stub with `getPosInfos` so Stage3 can
		compile and execute the real unmodified upstream `haxe.macro.Printer.hx`
		without pulling Eval-VM-only `eval.vm.Context.callMacroApi`.
	**/
	static function writePrinterContextStub(parentDir:String):String {
		final stubDir = parentDir + "/context_stub";
		FileSystem.createDirectory(stubDir + "/haxe/macro");
		File.saveContent(stubDir + "/haxe/macro/Context.hx", [
			"package haxe.macro;",
			"import haxe.macro.Expr;",
			"class Context {",
			"\tpublic static function getPosInfos(p:Position):{min:Int, max:Int, file:String} {",
			"\t\tfinal raw:{min:Int, max:Int, file:String} = cast p;",
			"\t\treturn raw;",
			"\t}",
			"}"
		].join("\n"));
		return stubDir;
	}

	static function verifyFailClosedNegatives(root:String):Void {
		final cases:Array<{
			name:String,
			source:String,
			fragment:String,
			fullDriver:Bool
		}> = [
			{
				name: "array_bool_param",
				source: [
					"class Main {",
					"\tstatic function allow<T>(v:T, arr:Array<T>):Bool return arr.length > 0;",
					"\tstatic function main():Void {",
					"\t\tallow(true, [true, false]);",
					"\t}",
					"}"
				].join("\n"),
				fragment: "cannot erase Bool or Null<Bool> array storage",
				fullDriver: false
			},
			{
				name: "array_nullable_bool_param",
				source: [
					"class Main {",
					"\tstatic function allow<T>(v:T, arr:Array<T>):Bool return arr.length > 0;",
					"\tstatic function main():Void {",
					"\t\tfinal xs:Array<Null<Bool>> = [null, false];",
					"\t\tfinal v:Null<Bool> = false;",
					"\t\tallow(v, xs);",
					"\t}",
					"}"
				].join("\n"),
				fragment: "cannot erase Bool or Null<Bool> array storage",
				fullDriver: false
			},
			{
				name: "lambda_filter_bool",
				source: [
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfinal kept = Lambda.filter([true, false], b -> b);",
					"\t\tSys.println(kept.length);",
					"\t}",
					"}"
				].join("\n"),
				fragment: "cannot erase Bool or Null<Bool> array storage",
				fullDriver: true
			},
			{
				name: "lambda_filter_nullable_bool",
				source: [
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfinal xs:Array<Null<Bool>> = [null, true, false];",
					"\t\tfinal kept = Lambda.filter(xs, b -> b == true);",
					"\t\tSys.println(kept.length);",
					"\t}",
					"}"
				].join("\n"),
				fragment: "cannot erase Bool or Null<Bool> array storage",
				fullDriver: true
			},
			{
				name: "optional_bool_generic_param",
				source: [
					"class Main {",
					"\tstatic function badOpt<T>(v:T, ?flag:Bool = false):T return v;",
					"\tstatic function main():Void {",
					"\t\tSys.println(badOpt(1));",
					"\t}",
					"}"
				].join("\n"),
				fragment: "optional parameter has no native null slot",
				fullDriver: false
			},
			{
				name: "map_iterable_crossing",
				source: [
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfinal m = new haxe.ds.StringMap<Int>();",
					"\t\tm.set(\"a\", 1);",
					"\t\tSys.println(Lambda.has(m, 1));",
					"\t}",
					"}"
				].join("\n"),
				fragment: "Map iterable",
				fullDriver: true
			},
			{
				name: "optional_generic_capture",
				source: [
					"class OptHolder {",
					"\tpublic function new() {}",
					"\tpublic function opt<T>(v:T, f:T->String, prefix = \"\"):String return v == null ? \"\" : prefix + f(v);",
					"}",
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfinal h = new OptHolder();",
					"\t\tfinal fn:(Int, Int->String, ?String)->String = h.opt;",
					"\t\tSys.println(fn(1, x -> Std.string(x)));",
					"\t}",
					"}"
				].join("\n"),
				fragment: "capture does not support optional parameters",
				fullDriver: false
			}
		];

		for (c in cases) {
			final caseRoot = root + "/neg_" + c.name;
			final dir = caseRoot + "/src";
			final path = dir + "/Main.hx";
			FileSystem.createDirectory(dir);
			File.saveContent(path, c.source);
			if (c.fullDriver) {
				final built = compileWithStage3(caseRoot, dir);
				require(built.code != 0 && built.output.indexOf(c.fragment) >= 0,
					c.name
					+ " expected fail-closed diagnostic containing <"
					+ c.fragment
					+ ">, got (exit="
					+ built.code
					+ "):\n"
					+ built.output);
			} else {
				var message:Null<String> = null;
				try {
					final typed = M14Stage3RuntimeFixture.typeMain({source: c.source, path: path, root: dir});
					EmitterStage.emitToDir(new MacroExpandedProgram([typed], false), caseRoot + "/out", false);
				} catch (error:haxe.Exception) {
					message = error.message;
				}
				require(message != null && message.indexOf(c.fragment) >= 0,
					c.name
					+ " expected fail-closed emit diagnostic containing <"
					+ c.fragment
					+ ">, got: "
					+ Std.string(message));
			}
		}
		Sys.println("M14_STAGE3_GENERIC_LAMBDA_NEGATIVES:PASS");
	}

	static function verifyDynamicStructuralTypingControls(root:String):Void {
		final negativeCases:Array<{name:String, source:String}> = [
			{
				name: "bad_iterator_return_int",
				source: [
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tLambda.array({ iterator: function() return 123 });",
					"\t}",
					"}"
				].join("\n")
			},
			{
				name: "bad_iterator_return_open_array",
				source: [
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tLambda.array({ iterator: function() return [] });",
					"\t}",
					"}"
				].join("\n")
			},
			{
				name: "bad_missing_iterator_field",
				source: [
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfinal dyn:Dynamic = null;",
					"\t\tLambda.array({ wrongField: function() return dyn });",
					"\t}",
					"}"
				].join("\n")
			},
			{
				name: "bad_iterator_arity",
				source: [
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tfinal dyn:Dynamic = null;",
					"\t\tLambda.array({ iterator: function(x:Int) return dyn });",
					"\t}",
					"}"
				].join("\n")
			},
			{
				name: "conflicting_generic_structural_bindings",
				source: [
					"class Main {",
					"\tstatic function pair<T>(p:{a:Array<T>, b:Array<T>}):Int return p.a.length + p.b.length;",
					"\tstatic function main():Void {",
					"\t\tpair({ a: [1], b: [\"x\"] });",
					"\t}",
					"}"
				].join("\n")
			},
			{
				name: "reassigned_structural_local_conflict",
				source: [
					"class Main {",
					"\tstatic function main():Void {",
					"\t\tvar x = { a: [], b: 1 };",
					"\t\tfinal wider = { a: [1], b: 2, extra: \"hi\" };",
					"\t\tx = wider;",
					"\t\tx = { a: [\"bad\"], b: 2 };",
					"\t}",
					"}"
				].join("\n")
			},
			{
				name: "recursive_alias_nested_conflict",
				source: [
					"typedef Node<T> = { var value:T; var next:Null<Node<T>>; }",
					"class Main {",
					"\tstatic function nodeDepth<T>(n:Node<T>):Int return n.next == null ? 1 : 1 + nodeDepth(n.next);",
					"\tstatic function main():Void {",
					"\t\tnodeDepth({ value: 1, next: { value: \"bad\", next: null } });",
					"\t}",
					"}"
				].join("\n")
			},
			{
				name: "recursive_alias_open_nested_conflict",
				source: [
					"typedef Node<T> = { var value:T; var next:Null<Node<T>>; }",
					"class Main {",
					"\tstatic function nodeDepth<T>(n:Node<T>):Int return n.next == null ? 1 : 1 + nodeDepth(n.next);",
					"\tstatic function main():Void {",
					"\t\tnodeDepth({ value: [], next: { value: [1], next: { value: [\"bad\"], next: null } } });",
					"\t}",
					"}"
				].join("\n")
			}
		];

		for (c in negativeCases) {
			final caseRoot = root + "/typing_neg_" + c.name;
			final dir = caseRoot + "/src";
			FileSystem.createDirectory(dir);
			File.saveContent(dir + "/Main.hx", c.source);
			final built = compileWithStage3(caseRoot, dir);
			require(built.code != 0 && built.output.indexOf("type failed") >= 0,
				c.name
				+ " expected Stage3 typing failure, but got code="
				+ built.code
				+ ":\n"
				+ built.output);
		}

		// Positive control: open leaf in generic structural pair still unifies with concrete sibling.
		final posRoot = root + "/typing_pos_generic_structural_pair";
		final posDir = posRoot + "/src";
		FileSystem.createDirectory(posDir);
		File.saveContent(posDir + "/Main.hx", [
			"class Main {",
			"\tstatic function pair<T>(p:{a:Array<T>, b:Array<T>}):Int return p.a.length + p.b.length;",
			"\tstatic function main():Void {",
			"\t\tfinal total = pair({ a: [1, 2], b: [] });",
			"\t\tSys.println(total);",
			"\t}",
			"}"
		].join("\n"));
		final posBuilt = compileWithStage3(posRoot, posDir);
		require(posBuilt.code == 0, "positive generic structural pair control failed:\n" + posBuilt.output);
		final posOut = StringTools.trim(runBinary(posRoot + "/out/out.exe"));
		require(posOut == "2", "positive generic structural pair control output mismatch: " + posOut);

		// Coinductive recursive-alias typing control: returning `T` directly from mutually recursive
		// distinct typedefs (`A2<Dynamic> <-> B2<Dynamic>` vs `A<T> <-> B<T>`) and from a nominal
		// recursive class (`DynNode` vs `Node<T>`) must terminate cleanly without stack overflow.
		final recSource = [
			"typedef Node<T> = { var value:T; var next:Null<Node<T>>; }",
			"class DynNode {",
			"\tpublic var value:Dynamic;",
			"\tpublic var next:Null<DynNode>;",
			"\tpublic function new(v:Dynamic, n:Null<DynNode>) { value = v; next = n; }",
			"}",
			"typedef RecA<T> = { var val:T; var b:Null<RecB<T>>; }",
			"typedef RecB<T> = { var a:Null<RecA<T>>; }",
			"typedef RecA2<T> = { var val:T; var b:Null<RecB2<T>>; }",
			"typedef RecB2<T> = { var a:Null<RecA2<T>>; }",
			"class Main {",
			"\tstatic function head<T>(n:Node<T>):T return n.value;",
			"\tstatic function take<T>(x:RecA<T>):T return x.val;",
			"\tstatic function main():Void {",
			"\t\tfinal dn:Dynamic = head(new DynNode(1, new DynNode(2, null)));",
			"\t\tfinal a2:RecA2<Dynamic> = { val: 1, b: { a: null } };",
			"\t\tfinal ra:Dynamic = take(a2);",
			"\t\tif (dn == null || ra == null) return;",
			"\t}",
			"}"
		].join("\n");
		final recParsed = ParserStage.parse(recSource, "Main.hx");
		final recResolved = new ResolvedModule("Main", "Main.hx", recParsed);
		final recIndex = TyperIndex.buildHeaders([recResolved]);
		final recTyped = TyperStage.typeResolvedModule(recResolved, recIndex, null, true);
		require(recTyped != null, "coinductive recursive-alias typing control returned null");
		Sys.println("M14_STAGE3_GENERIC_LAMBDA_STRUCTURAL_CONTROLS:PASS");
	}

	static function genericLambdaParitySource():String {
		return [
			"import haxe.ds.List;",
			"",
			"using Lambda;",
			"",
			"enum AccessKind {",
			"\tAPublic;",
			"\tAFinal;",
			"\tAStatic;",
			"}",
			"",
			"enum ConstKind {",
			"\tCIdent(s:String);",
			"\tCInt(v:Int);",
			"}",
			"",
			"enum LazyBox {",
			"\tTLazy(f:Void->Int);",
			"\tTLeaf(n:Int);",
			"}",
			"",
			"abstract Flag(Bool) from Bool to Bool {",
			"\tpublic inline function new(v:Bool) this = v;",
			"}",
			"",
			"abstract Wrapped<T>(T) from T to T {",
			"\tpublic inline function new(v:T) this = v;",
			"}",
			"",
			"typedef Node<T> = {",
			"\tvar value:T;",
			"\tvar next:Null<Node<T>>;",
			"}",
			"",
			"typedef RecA<T> = {",
			"\tvar val:T;",
			"\tvar b:Null<RecB<T>>;",
			"}",
			"",
			"typedef RecB<T> = {",
			"\tvar a:Null<RecA<T>>;",
			"}",
			"",
			"typedef RecA2<T> = {",
			"\tvar val:T;",
			"\tvar b:Null<RecB2<T>>;",
			"}",
			"",
			"typedef RecB2<T> = {",
			"\tvar a:Null<RecA2<T>>;",
			"}",
			"",
			"class DynNode {",
			"\tpublic var value:Dynamic;",
			"\tpublic var next:Null<DynNode>;",
			"\tpublic function new(v:Dynamic, n:Null<DynNode>) {",
			"\t\tvalue = v;",
			"\t\tnext = n;",
			"\t}",
			"}",
			"",
			"class BoxNode<T> {",
			"\tpublic var value:Array<T>;",
			"\tpublic var next:Null<BoxNode<T>>;",
			"\tpublic function new(v:Array<T>, ?n:Null<BoxNode<T>>) {",
			"\t\tvalue = v;",
			"\t\tnext = n;",
			"\t}",
			"}",
			"",
			"class Item {",
			"\tpublic final id:Int;",
			"\tpublic function new(id:Int) this.id = id;",
			"}",
			"",
			"class BoolSeqIterator {",
			"\tfinal data:Array<Bool>;",
			"\tvar idx:Int = 0;",
			"\tpublic function new(data:Array<Bool>) this.data = data;",
			"\tpublic function hasNext():Bool return idx < data.length;",
			"\tpublic function next():Bool return data[idx++];",
			"}",
			"",
			"class BoolSeq {",
			"\tfinal data:Array<Bool>;",
			"\tpublic function new(data:Array<Bool>) this.data = data;",
			"\tpublic function iterator():BoolSeqIterator return new BoolSeqIterator(data);",
			"}",
			"",
			"class IntSeqIterator {",
			"\tfinal data:Array<Int>;",
			"\tvar idx:Int = 0;",
			"\tpublic function new(data:Array<Int>) this.data = data;",
			"\tpublic function hasNext():Bool return idx < data.length;",
			"\tpublic function next():Int return data[idx++];",
			"}",
			"",
			"class IntSeq {",
			"\tfinal data:Array<Int>;",
			"\tpublic function new(data:Array<Int>) this.data = data;",
			"\tpublic function iterator():IntSeqIterator return new IntSeqIterator(data);",
			"}",
			"",
			"class DynIter {",
			"\tfinal data:Array<Int>;",
			"\tpublic function new(data:Array<Int>) this.data = data;",
			"\tpublic function iterator():Dynamic return new IntSeqIterator(data);",
			"}",
			"",
			"class Formatter {",
			"\tpublic function new() {}",
			"\tpublic function opt<T>(v:T, f:T->String, prefix = \"\"):String {",
			"\t\treturn v == null ? \"\" : (prefix + f(v));",
			"\t}",
			"\tpublic function skipOpt<T>(v:T, ?offset:Int = 10, ?tag:String = \"def\"):String {",
			"\t\treturn tag + \":\" + offset + \":\" + Std.string(v);",
			"\t}",
			"}",
			"",
			"class Main {",
			"\tstatic function countAcrossMutation<A>(it:Iterable<A>, mutate:Void->Void):String {",
			"\t\tvar first = 0;",
			"\t\tfor (_ in it) first++;",
			"\t\tmutate();",
			"\t\tvar second = 0;",
			"\t\tfor (_ in it) second++;",
			"\t\treturn first + \",\" + second;",
			"\t}",
			"",
			"\tstatic function echo<T>(v:T):T return v;",
			"",
			"\tstatic function nodeDepth<T>(n:Node<T>):Int return n.next == null ? 1 : 1 + nodeDepth(n.next);",
			"",
			"\tstatic function recADepth<T>(x:RecA<T>):Int return x.b == null ? 1 : (x.b.a == null ? 2 : 2 + recADepth(x.b.a));",
			"",
			"\tstatic function unannotatedDynArray(d:DynIter) return Lambda.array(d);",
			"",
			"\tstatic function second<T>(a:T, b:T):T return b;",
			"",
			"\tstatic function foldIter<A, B>(it:Iterator<A>, f:A->B->B, first:B):B {",
			"\t\tvar acc = first;",
			"\t\twhile (it.hasNext()) acc = f(it.next(), acc);",
			"\t\treturn acc;",
			"\t}",
			"",
			"\tstatic function foldWithFirst<A, B>(first:B, it:Iterable<A>, f:A->B->B):B {",
			"\t\tvar acc = first;",
			"\t\tfor (x in it) acc = f(x, acc);",
			"\t\treturn acc;",
			"\t}",
			"",
			"\tstatic function log(label:String, values:Array<String>):Void {",
			"\t\tSys.println(label + \":\" + values.join(\",\"));",
			"\t}",
			"",
			"\tstatic function main():Void {",
			"\t\ttestEnums();",
			"\t\ttestBools();",
			"\t\ttestPrimitivesAndRefs();",
			"\t\ttestIterables();",
			"\t\ttestHigherOrder();",
			"\t\ttestFindAndMapFilter();",
			"\t\ttestOptionalGenerics();",
			"\t\ttestNumericWidening();",
			"\t\ttestDynamicStructuralIterables();",
			"\t\tPrinterParity.run();",
			"\t}",
			"",
			"\tstatic function testEnums():Void {",
			"\t\t// 1. Array<Enum> singleton + payload identity (fresh vs shared).",
			"\t\tfinal accesses = [APublic, AFinal];",
			"\t\tlog(\"enum_sing\", [Std.string(Lambda.has(accesses, AFinal)), Std.string(accesses.has(AStatic)), Std.string(Lambda.indexOf(accesses, AFinal)), Std.string(Lambda.indexOf(accesses, AStatic))]);",
			"\t\tfinal cShared = CIdent(\"a\");",
			"\t\tfinal cArr = [cShared, CInt(7)];",
			"\t\tlog(\"enum_payload\", [Std.string(Lambda.has(cArr, cShared)), Std.string(Lambda.has(cArr, CIdent(\"a\"))), Std.string(Lambda.indexOf(cArr, cShared)), Std.string(Lambda.indexOf(cArr, CIdent(\"a\")))]);",
			"\t}",
			"",
			"\tstatic function testBools():Void {",
			"\t\t// 2. Array<Bool> & Array<Null<Bool>> & abstract Flag(Bool).",
			"\t\tlog(\"arr_bool\", [Std.string(Lambda.has([true, false], true)), Std.string(Lambda.has([true, false], false)), Std.string(Lambda.has([false], true)), Std.string(Lambda.indexOf([false, true], true)), Std.string(Lambda.indexOf([false], true))]);",
			"\t\tfinal nbArr:Array<Null<Bool>> = [null, false];",
			"\t\tfinal nbFalse:Null<Bool> = false;",
			"\t\tfinal nbTrue:Null<Bool> = true;",
			"\t\tfinal nbNull:Null<Bool> = null;",
			"\t\tlog(\"arr_nbool\", [Std.string(Lambda.has(nbArr, null)), Std.string(Lambda.has(nbArr, nbNull)), Std.string(Lambda.has(nbArr, false)), Std.string(Lambda.has(nbArr, nbFalse)), Std.string(Lambda.has(nbArr, true)), Std.string(Lambda.has(nbArr, nbTrue)), Std.string(Lambda.indexOf(nbArr, false)), Std.string(Lambda.indexOf(nbArr, null))]);",
			"\t\tfinal fTrue:Flag = new Flag(true);",
			"\t\tfinal fFalse:Flag = new Flag(false);",
			"\t\tlog(\"flag\", [Std.string(echo(fTrue)), Std.string(echo(fFalse)), Std.string(echo(fTrue))]);",
			"\t}",
			"",
			"\tstatic function testPrimitivesAndRefs():Void {",
			"\t\t// 3. Array<Int>, Array<Float> (including NaN != NaN), Array<String>, Array<Class>, Array<Anon>, Array<ClosureEnum>.",
			"\t\tlog(\"arr_int\", [Std.string(Lambda.has([1, 2, 3], 2)), Std.string(Lambda.has([1, 2, 3], 9)), Std.string(Lambda.indexOf([10, 20, 30], 30))]);",
			"\t\tfinal floats = [1.5, Math.NaN, 2.5];",
			"\t\tlog(\"arr_float\", [Std.string(Lambda.has(floats, 2.5)), Std.string(Lambda.has(floats, Math.NaN)), Std.string(Lambda.indexOf(floats, 1.5)), Std.string(Lambda.indexOf(floats, Math.NaN))]);",
			"\t\tlog(\"arr_str\", [Std.string(Lambda.has([\"alpha\", \"beta\"], \"be\" + \"ta\")), Std.string(Lambda.has([\"alpha\"], \"gamma\")), Std.string(Lambda.indexOf([\"a\", \"b\", \"c\"], \"c\"))]);",
			"\t\tfinal i1 = new Item(1);",
			"\t\tfinal i2 = new Item(1);",
			"\t\tlog(\"arr_cls\", [Std.string(Lambda.has([i1], i1)), Std.string(Lambda.has([i1], i2)), Std.string(Lambda.indexOf([i1, i2], i2))]);",
			"\t\tfinal r1 = {x: 10};",
			"\t\tfinal r2 = {x: 10};",
			"\t\tlog(\"arr_anon\", [Std.string(Lambda.has([r1], r1)), Std.string(Lambda.has([r1], r2)), Std.string(Lambda.indexOf([r1, r2], r2))]);",
			"\t\tfinal lz1 = TLazy(() -> 42);",
			"\t\tfinal lz2 = TLazy(() -> 42);",
			"\t\tlog(\"arr_lazy\", [Std.string(Lambda.has([lz1, TLeaf(1)], lz1)), Std.string(Lambda.has([lz1, TLeaf(1)], lz2)), Std.string(Lambda.indexOf([lz1, TLeaf(1)], lz1))]);",
			"\t}",
			"",
			"\tstatic function testIterables():Void {",
			"\t\t// 4. List<Int>, List<Bool>, List<Enum>, custom structural iterables, class iterable, multi-iteration, live mutation.",
			"\t\tfinal li = new List<Int>();",
			"\t\tli.add(10); li.add(20); li.add(30);",
			"\t\tlog(\"list_int\", [Std.string(Lambda.has(li, 20)), Std.string(Lambda.has(li, 99)), Std.string(Lambda.indexOf(li, 30))]);",
			"\t\tfinal lb = new List<Bool>();",
			"\t\tlb.add(false); lb.add(true);",
			"\t\tlog(\"list_bool\", [Std.string(Lambda.has(lb, true)), Std.string(Lambda.has(lb, false)), Std.string(Lambda.indexOf(lb, true)), Std.string(Lambda.count(lb, b -> b))]);",
			"\t\tfinal lbOnlyFalse = new List<Bool>();",
			"\t\tlbOnlyFalse.add(false);",
			"\t\tlog(\"list_bool_no\", [Std.string(Lambda.has(lbOnlyFalse, true)), Std.string(Lambda.has(lbOnlyFalse, false))]);",
			"\t\tfinal le = new List<AccessKind>();",
			"\t\tle.add(APublic); le.add(AFinal);",
			"\t\tlog(\"list_enum\", [Std.string(Lambda.has(le, AFinal)), Std.string(Lambda.has(le, AStatic))]);",
			"\t\tfinal customInt = {",
			"\t\t\titerator: () -> {",
			"\t\t\t\tfinal st = {n: 0};",
			"\t\t\t\t{hasNext: () -> st.n < 3, next: () -> { final v = st.n * 10; st.n = st.n + 1; v; }};",
			"\t\t\t}",
			"\t\t};",
			"\t\tfinal customBool = {",
			"\t\t\titerator: () -> {",
			"\t\t\t\tfinal st = {n: 0};",
			"\t\t\t\t{hasNext: () -> st.n < 2, next: () -> { final v = st.n == 1; st.n = st.n + 1; v; }};",
			"\t\t\t}",
			"\t\t};",
			"\t\tlog(\"custom_int\", [Std.string(Lambda.has(customInt, 20)), Std.string(Lambda.has(customInt, 50)), Std.string(Lambda.indexOf(customInt, 10))]);",
			"\t\tlog(\"custom_bool\", [Std.string(Lambda.has(customBool, true)), Std.string(Lambda.has(customBool, false)), Std.string(Lambda.indexOf(customBool, true))]);",
			"\t\tfinal seqBool = new BoolSeq([false, false]);",
			"\t\tlog(\"seq_bool\", [Std.string(Lambda.has(seqBool, true)), Std.string(Lambda.has(seqBool, false))]);",
			"\t\tfinal liveArr = [1, 2];",
			"\t\tSys.println(\"live_multi_iter:\" + countAcrossMutation(liveArr, () -> liveArr.push(3)));",
			"\t}",
			"",
			"\tstatic function testHigherOrder():Void {",
			"\t\t// 5. Lambda.iter, exists, foreach, fold, foldi, count (omitted, null, nullable var, real pred).",
			"\t\tfinal seen:Array<String> = [];",
			"\t\t[\"x\", \"y\", \"z\"].iter(s -> seen.push(s));",
			"\t\tSys.println(\"iter:\" + seen.join(\"|\"));",
			"\t\tlog(\"exists\", [Std.string(Lambda.exists([1, 2, 3], x -> x == 2)), Std.string(Lambda.exists([false, false], b -> b)), Std.string(Lambda.exists([false, true], b -> b))]);",
			"\t\tlog(\"foreach\", [Std.string(Lambda.foreach([2, 4, 6], x -> x % 2 == 0)), Std.string(Lambda.foreach([true, false], b -> b)), Std.string(Lambda.foreach([true, true], b -> b))]);",
			"\t\tlog(\"fold\", [Std.string(Lambda.fold([1, 2, 3, 4], (x, acc) -> acc + x, 10)), Std.string(Lambda.fold([true, false, true], (b, acc) -> acc + (b ? 1 : 0), 0))]);",
			"\t\tSys.println(\"foldi:\" + Lambda.foldi([\"a\", \"b\", \"c\"], (s:String, acc:String, i:Int) -> acc + i + \":\" + s + \";\", \"\"));",
			"\t\tfinal nullPred:Null<Int->Bool> = null;",
			"\t\tfinal somePred:Null<Int->Bool> = x -> x > 2;",
			"\t\tlog(\"count\", [Std.string(Lambda.count([1, 2, 3, 4])), Std.string([1, 2, 3, 4].count()), Std.string(Lambda.count([1, 2, 3, 4], null)), Std.string(Lambda.count([1, 2, 3, 4], nullPred)), Std.string(Lambda.count([1, 2, 3, 4], somePred)), Std.string(Lambda.count([true, false, true], b -> b))]);",
			"\t}",
			"",
			"\tstatic function testFindAndMapFilter():Void {",
			"\t\t// 6. Lambda.find (Null<Int>, Null<Bool>, Null<String>, Null<Enum>), findIndex, empty, map, filter.",
			"\t\tfinal accesses = [APublic, AFinal];",
			"\t\tfinal fiHit:Null<Int> = Lambda.find([3, 6, 9], x -> x > 4);",
			"\t\tfinal fiMiss:Null<Int> = Lambda.find([3, 6, 9], x -> x > 99);",
			"\t\tfinal fbHit:Null<Bool> = Lambda.find([false, true], b -> b);",
			"\t\tfinal fbMiss:Null<Bool> = Lambda.find([false, false], b -> b);",
			"\t\tfinal fsHit:Null<String> = Lambda.find([\"hi\", \"hello\"], (s:String) -> s.length > 3);",
			"\t\tfinal fsMiss:Null<String> = Lambda.find([\"hi\"], (s:String) -> s.length > 9);",
			"\t\tfinal feHit:Null<AccessKind> = Lambda.find(accesses, a -> a == AFinal);",
			"\t\tfinal feMiss:Null<AccessKind> = Lambda.find(accesses, a -> a == AStatic);",
			"\t\tlog(\"find_int\", [Std.string(fiHit == 6), Std.string(fiMiss == null)]);",
			"\t\tlog(\"find_bool\", [Std.string(fbHit == true), Std.string(fbHit == null), Std.string(fbMiss == null), Std.string(fbMiss == false), Std.string(fbHit), Std.string(fbMiss)]);",
			"\t\tlog(\"find_str\", [Std.string(fsHit), Std.string(fsMiss == null)]);",
			"\t\tlog(\"find_enum\", [Std.string(feHit == AFinal), Std.string(feMiss == null)]);",
			"\t\tlog(\"findIndex\", [Std.string(Lambda.findIndex([10, 20, 30], x -> x == 20)), Std.string(Lambda.findIndex([false, true], b -> b)), Std.string(Lambda.findIndex([10], x -> x == 99))]);",
			"\t\tlog(\"empty\", [Std.string(Lambda.empty(([] : Array<Int>))), Std.string(Lambda.empty([1])), Std.string(([true]).empty()), Std.string(([] : Array<Int>).empty())]);",
			"\t\tfinal mapped = Lambda.map([1, 2, 3], (x:Int) -> \"v\" + x);",
			"\t\tfinal filteredInt = Lambda.filter([1, 2, 3, 4], (x:Int) -> x % 2 == 0);",
			"\t\tfinal filteredStr = Lambda.filter([\"a\", \"bb\", \"ccc\"], (s:String) -> s.length >= 2);",
			"\t\tfinal filteredEnum = Lambda.filter([APublic, AFinal, AStatic], (a:AccessKind) -> a != AFinal);",
			"\t\tfinal filteredAnon = Lambda.filter([{x: 1}, {x: 5}], (o:{x:Int}) -> o.x > 2);",
			"\t\tlog(\"map_filter\", [mapped.join(\"|\"), filteredInt.join(\"|\"), filteredStr.join(\"|\"), Std.string(filteredEnum.length), Std.string(filteredAnon[0].x)]);",
			"\t}",
			"",
			"\tstatic function testOptionalGenerics():Void {",
			"\t\t// 7. Optional-parameter generic instance method (3 args, 2 args, Null<Enum>, Null<Anon>, Null<Bool>, literal null, skipped optional).",
			"\t\tfinal fmt = new Formatter();",
			"\t\tfinal eSome:Null<AccessKind> = AFinal;",
			"\t\tfinal eNone:Null<AccessKind> = null;",
			"\t\tfinal aSome:Null<{name:String}> = {name: \"ok\"};",
			"\t\tfinal aNone:Null<{name:String}> = null;",
			"\t\tfinal bSome:Null<Bool> = false;",
			"\t\tfinal bNone:Null<Bool> = null;",
			"\t\tlog(\"opt3\", [fmt.opt(eSome, (a:AccessKind) -> Std.string(a), \" : \"), fmt.opt(eNone, (a:AccessKind) -> Std.string(a), \" : \")]);",
			"\t\tlog(\"opt2\", [fmt.opt(aSome, (o:{name:String}) -> o.name), fmt.opt(aNone, (o:{name:String}) -> o.name)]);",
			"\t\tlog(\"opt_nbool\", [fmt.opt(bSome, (b:Null<Bool>) -> b == true ? \"T\" : \"F\", \"flag=\"), fmt.opt(bNone, (b:Null<Bool>) -> b == true ? \"T\" : \"F\", \"flag=\")]);",
			"\t\tlog(\"opt_litnull\", [fmt.opt(null, (x:Int) -> \"#\" + x, \"p=\")]);",
			"\t\tlog(\"skip_opt\", [fmt.skipOpt(true), fmt.skipOpt(true, 7), fmt.skipOpt(false, \"custom\"), fmt.skipOpt(42, 3, \"all\")]);",
			"\t}",
			"",
			"\tstatic function testNumericWidening():Void {",
			"\t\t// 8. Int / Null<Int> widening into erased Float / Null<Float> (direct args, non-Array iterables, callback returns).",
			"\t\tfinal nfBase:Null<Float> = 2.5;",
			"\t\tfinal niTwo:Null<Int> = 2;",
			"\t\tfinal niNull:Null<Int> = null;",
			"\t\tfinal dIntFloat:Float = second(2.5, 2);",
			"\t\tfinal dIntNFloat:Null<Float> = second((2.5 : Null<Float>), 2);",
			"\t\tfinal dNIntFloat:Float = second(2.5, (2 : Null<Int>));",
			"\t\tfinal dNIntNFloat:Null<Float> = second((2.5 : Null<Float>), (2 : Null<Int>));",
			"\t\tfinal dNullNFloat:Null<Float> = second(nfBase, niNull);",
			"\t\tfinal fmt = new Formatter();",
			"\t\tlog(\"widen_direct\", [",
			"\t\t\tStd.string(dIntFloat + 0.5),",
			"\t\t\tStd.string(dIntNFloat == null ? -1.0 : dIntNFloat + 0.5),",
			"\t\t\tStd.string(dNIntFloat + 0.5),",
			"\t\t\tStd.string(dNIntNFloat == null ? -1.0 : dNIntNFloat + 0.5),",
			"\t\t\tStd.string(dNullNFloat == null),",
			"\t\t\tfmt.opt(niNull, (f:Float) -> Std.string(f + 0.5), \"v=\"),",
			"\t\t\tfmt.opt(niTwo, (f:Float) -> Std.string(f + 0.5), \"v=\")",
			"\t\t]);",
			"",
			"\t\tfinal structIntIter = {",
			"\t\t\titerator: () -> {",
			"\t\t\t\tfinal st = {n: 1};",
			"\t\t\t\t{hasNext: () -> st.n <= 3, next: () -> { final v = st.n; st.n = st.n + 1; v; }};",
			"\t\t\t}",
			"\t\t};",
			"\t\tfinal structNullIntIter = {",
			"\t\t\titerator: () -> {",
			"\t\t\t\tfinal data:Array<Null<Int>> = [1, null, 3];",
			"\t\t\t\tfinal st = {i: 0};",
			"\t\t\t\t{hasNext: () -> st.i < data.length, next: () -> { final v:Null<Int> = data[st.i]; st.i = st.i + 1; v; }};",
			"\t\t\t}",
			"\t\t};",
			"\t\tfinal structFloatSum = Lambda.fold(structIntIter, (x:Float, acc:Float) -> acc + x + 0.5, 0.0);",
			"\t\tfinal structNFloatSum = Lambda.fold(structIntIter, (x:Null<Float>, acc:Float) -> acc + (x == null ? 0.0 : x + 0.25), 0.0);",
			"\t\tfinal cursorFloatSum = foldIter(structIntIter.iterator(), (x:Float, acc:Float) -> acc + x + 0.5, 0.0);",
			"\t\tfinal cursorNFloatSum = foldIter(structIntIter.iterator(), (x:Null<Float>, acc:Float) -> acc + (x == null ? 0.0 : x + 0.25), 0.0);",
			"\t\tfinal structNullIntSum = Lambda.fold(structNullIntIter, (x:Null<Float>, acc:Float) -> acc + (x == null ? 10.0 : x + 0.5), 0.0);",
			"\t\tfinal cursorNullIntSum = foldIter(structNullIntIter.iterator(), (x:Null<Float>, acc:Float) -> acc + (x == null ? 10.0 : x + 0.5), 0.0);",
			"\t\tlog(\"widen_struct_iter\", [",
			"\t\t\tStd.string(structFloatSum),",
			"\t\t\tStd.string(structNFloatSum),",
			"\t\t\tStd.string(cursorFloatSum),",
			"\t\t\tStd.string(cursorNFloatSum),",
			"\t\t\tStd.string(structNullIntSum),",
			"\t\t\tStd.string(cursorNullIntSum)",
			"\t\t]);",
			"",
			"\t\tfinal lInt = new List<Int>();",
			"\t\tlInt.add(1); lInt.add(2); lInt.add(3);",
			"\t\tfinal listFloatSum = Lambda.fold(lInt, (x:Float, acc:Float) -> acc + x + 0.5, 0.0);",
			"\t\tfinal listNFloatMap = Lambda.map(lInt, (x:Null<Float>) -> x == null ? -1.0 : x + 0.25);",
			"\t\tfinal lNullInt = new List<Null<Int>>();",
			"\t\tlNullInt.add(1); lNullInt.add(null); lNullInt.add(3);",
			"\t\tfinal listNullIntNFloatSum = Lambda.fold(lNullInt, (x:Null<Float>, acc:Float) -> acc + (x == null ? 10.0 : x + 0.5), 0.0);",
			"\t\tfinal listNullIntNFloatMap = Lambda.map(lNullInt, (x:Null<Float>) -> x == null ? -1.0 : x + 0.5);",
			"\t\tfinal lNullIntPresent = new List<Null<Int>>();",
			"\t\tlNullIntPresent.add(2); lNullIntPresent.add(4);",
			"\t\tfinal listNullIntFloatSum = Lambda.fold(lNullIntPresent, (x:Float, acc:Float) -> acc + x + 0.5, 0.0);",
			"\t\tlog(\"widen_list\", [",
			"\t\t\tStd.string(listFloatSum),",
			"\t\t\tlistNFloatMap.map(v -> Std.string(v)).join(\"|\"),",
			"\t\t\tStd.string(listNullIntNFloatSum),",
			"\t\t\tlistNullIntNFloatMap.map(v -> Std.string(v)).join(\"|\"),",
			"\t\t\tStd.string(listNullIntFloatSum)",
			"\t\t]);",
			"",
			"\t\tfinal intSeq = new IntSeq([1, 2, 3]);",
			"\t\tfinal seqFloatSum = Lambda.fold(intSeq, (x:Float, acc:Float) -> acc + x + 0.5, 0.0);",
			"\t\tfinal seqNFloatSum = Lambda.fold(intSeq, (x:Null<Float>, acc:Float) -> acc + (x == null ? 0.0 : x + 0.25), 0.0);",
			"\t\tfinal seqCursorFloatSum = foldIter(intSeq.iterator(), (x:Float, acc:Float) -> acc + x + 0.5, 0.0);",
			"\t\tfinal arrIntFloatMap = Lambda.map([1, 2, 3], (x:Float) -> x + 0.5);",
			"\t\tfinal arrNullInt:Array<Null<Int>> = [1, null, 3];",
			"\t\tfinal arrNullIntNFloatMap = Lambda.map(arrNullInt, (x:Null<Float>) -> x == null ? -1.0 : x + 0.5);",
			"\t\tlog(\"widen_seq_arr\", [",
			"\t\t\tStd.string(seqFloatSum),",
			"\t\t\tStd.string(seqNFloatSum),",
			"\t\t\tStd.string(seqCursorFloatSum),",
			"\t\t\tarrIntFloatMap.map(v -> Std.string(v)).join(\"|\"),",
			"\t\t\tarrNullIntNFloatMap.map(v -> Std.string(v)).join(\"|\")",
			"\t\t]);",
			"",
			"\t\tfinal cbInt:(Float, Float)->Int = (x:Float, acc:Float) -> 1;",
			"\t\tfinal cbIntRetDirect:Float = foldWithFirst(0.0, [1.0, 2.0], (x:Float, acc:Float) -> 1);",
			"\t\tfinal cbIntRetVal:Float = foldWithFirst(0.0, [1.0, 2.0], cbInt);",
			"\t\tfinal cbNIntForFloat:(Float, Float)->Null<Int> = (x:Float, acc:Float) -> (5 : Null<Int>);",
			"\t\tfinal cbNIntToFloat:Float = foldWithFirst(0.0, [1.0, 2.0], cbNIntForFloat);",
			"\t\tfinal cbNIntSomeFn:(Float, Null<Float>)->Null<Int> = (x:Float, acc:Null<Float>) -> (x > 1.5 ? (7 : Null<Int>) : (3 : Null<Int>));",
			"\t\tfinal cbNIntNoneFn:(Float, Null<Float>)->Null<Int> = (x:Float, acc:Null<Float>) -> (x > 1.5 ? (null : Null<Int>) : (3 : Null<Int>));",
			"\t\tfinal cbNIntSome:Null<Float> = foldWithFirst((0.0 : Null<Float>), [1.0, 2.0], cbNIntSomeFn);",
			"\t\tfinal cbNIntNone:Null<Float> = foldWithFirst((0.0 : Null<Float>), [1.0, 2.0], cbNIntNoneFn);",
			"\t\tfinal cbNIntDirect:Null<Float> = foldWithFirst((0.0 : Null<Float>), [1.0, 2.0], (x:Float, acc:Null<Float>) -> (x > 1.5 ? (null : Null<Int>) : (3 : Null<Int>)));",
			"\t\tlog(\"widen_cb_ret\", [",
			"\t\t\tStd.string(cbIntRetDirect + 0.5),",
			"\t\t\tStd.string(cbIntRetVal + 0.5),",
			"\t\t\tStd.string(cbNIntToFloat + 0.5),",
			"\t\t\tStd.string(cbNIntSome == null ? -1.0 : cbNIntSome + 0.5),",
			"\t\t\tStd.string(cbNIntNone == null),",
			"\t\t\tStd.string(cbNIntDirect == null)",
			"\t\t]);",
			"\t}",
			"",
			"\tstatic function testDynamicStructuralIterables():Void {",
			"\t\t// 9. Open/Dynamic structural iterables and Dynamic-returning nominal iterables in Lambda.array (utest/Assert.hx:349).",
			"\t\tfinal dynIter:Dynamic = new IntSeqIterator([10, 20, 30]);",
			"\t\tfinal toDyn:Array<Dynamic> = Lambda.array({ iterator: function() return dynIter });",
			"\t\tfinal dynIterForInt:Dynamic = new IntSeqIterator([4, 5, 6]);",
			"\t\tfinal toInt:Array<Int> = Lambda.array({ iterator: function() return dynIterForInt });",
			"\t\tfinal dynIterForLen:Dynamic = new IntSeqIterator([7, 8]);",
			"\t\tfinal openLen = Lambda.array({ iterator: function() return dynIterForLen }).length;",
			"\t\tfinal dynIterExplicit:Dynamic = new IntSeqIterator([9, 10]);",
			"\t\tfinal explicitRet:Array<Dynamic> = Lambda.array({ iterator: function():Dynamic return dynIterExplicit });",
			"\t\tfinal dynIterStored:Dynamic = new IntSeqIterator([11, 12, 13]);",
			"\t\tfinal storedIt = { iterator: function() return dynIterStored };",
			"\t\tfinal fromStored:Array<Dynamic> = Lambda.array(storedIt);",
			"\t\tfinal fromClass:Array<Dynamic> = Lambda.array(new DynIter([14, 15]));",
			"\t\tfinal fromClassLen = Lambda.array(new DynIter([16, 17, 18])).length;",
			"\t\tfinal fromUnannotated = unannotatedDynArray(new DynIter([19, 20]));",
			"\t\tfinal roDyn:haxe.ds.ReadOnlyArray<Dynamic> = [21, 22];",
			"\t\tfinal fromRoDyn = Lambda.array(roDyn);",
			"\t\tfinal wrappedDyn:Wrapped<Array<Dynamic>> = [23, 24];",
			"\t\tfinal fromWrappedDyn = Lambda.array(wrappedDyn);",
			"\t\tfinal emptyWrapped = new Wrapped([]);",
			"\t\tfinal emptyWrappedCount = Lambda.count(emptyWrapped);",
			"\t\tvar widthRec = { a: [], b: 1 };",
			"\t\tfinal widerRec = { a: [31, 32], b: 2, extra: \"hi\" };",
			"\t\twidthRec = widerRec;",
			"\t\tvar widthFnRec = { f: function(v) return v, b: 1 };",
			"\t\tfinal widerFnRec = { f: function(v:Int) return v + 1, b: 2, extra: \"hi\" };",
			"\t\twidthFnRec = widerFnRec;",
			"\t\tfinal nodeOne = nodeDepth({ value: 41, next: null });",
			"\t\tfinal nodeTwo = nodeDepth({ value: 42, next: { value: 43, next: null } });",
			"\t\tfinal nodeOpen = nodeDepth({ value: [], next: { value: [44], next: null } });",
			"\t\tfinal dynNodeDepth = nodeDepth(new DynNode(1, new DynNode(2, null)));",
			"\t\tfinal boxNodeDepth = nodeDepth(new BoxNode([]));",
			"\t\tfinal recA2:RecA2<Dynamic> = { val: 1, b: { a: null } };",
			"\t\tfinal recDepth = recADepth(recA2);",
			"\t\tlog(\"dyn_struct_iter\", [",
			"\t\t\tStd.string(toDyn.length) + \":\" + Std.string(toDyn[0]) + \":\" + Std.string(toDyn[2]),",
			"\t\t\ttoInt.join(\"|\"),",
			"\t\t\tStd.string(openLen),",
			"\t\t\tStd.string(explicitRet.length) + \":\" + Std.string(explicitRet[1]),",
			"\t\t\tStd.string(fromStored.length) + \":\" + Std.string(fromStored[0]) + \":\" + Std.string(fromStored[2]),",
			"\t\t\tStd.string(fromClass.length) + \":\" + Std.string(fromClass[0]) + \":\" + Std.string(fromClass[1]),",
			"\t\t\tStd.string(fromClassLen),",
			"\t\t\tStd.string(fromUnannotated.length) + \":\" + Std.string(fromUnannotated[0]),",
			"\t\t\tStd.string(fromRoDyn.length) + \":\" + Std.string(fromRoDyn[1]),",
			"\t\t\tStd.string(fromWrappedDyn.length) + \":\" + Std.string(fromWrappedDyn[0]),",
			"\t\t\tStd.string(emptyWrappedCount),",
			"\t\t\twidthRec.a.join(\"|\") + \":\" + widthRec.b,",
			"\t\t\tStd.string(widthFnRec.f(5)) + \":\" + widthFnRec.b,",
			"\t\t\tStd.string(nodeOne) + \":\" + Std.string(nodeTwo) + \":\" + Std.string(nodeOpen),",
			"\t\t\tStd.string(dynNodeDepth) + \":\" + Std.string(boxNodeDepth) + \":\" + Std.string(recDepth)",
			"\t\t]);",
			"\t}",
			"}"
		].join("\n");
	}

	static function realMacroPrinterSource():String {
		return [
			"import haxe.macro.Expr;",
			"import haxe.macro.Printer;",
			"",
			"class PrinterParity {",
			"\tstatic function pos(min:Int, max:Int):Position {",
			"\t\treturn {file: \"Test.hx\", min: min, max: max};",
			"\t}",
			"",
			"\tpublic static function run():Void {",
			"\t\tfinal printer = new Printer(\"  \");",
			"\t\tfinal p0 = pos(0, 10);",
			"\t\tfinal eIdent:Expr = {expr: EConst(CIdent(\"answer\")), pos: pos(0, 6)};",
			"\t\tfinal eInt:Expr = {expr: EConst(CInt(\"42\")), pos: pos(7, 9)};",
			"\t\tfinal eBinop:Expr = {expr: EBinop(OpAdd, eIdent, eInt), pos: p0};",
			"\t\tfinal eArr:Expr = {expr: EArrayDecl([eIdent, eInt]), pos: pos(10, 20)};",
			"\t\tfinal eCall:Expr = {expr: ECall({expr: EConst(CIdent(\"run\")), pos: pos(20, 23)}, [eBinop, eArr]), pos: pos(20, 35)};",
			"\t\tfinal field:Field = {",
			"\t\t\tname: \"value\",",
			"\t\t\taccess: [AFinal, APublic],",
			"\t\t\tkind: FVar(TPath({pack: [], name: \"Int\"}), eBinop),",
			"\t\t\tpos: p0",
			"\t\t};",
			"\t\tfinal fieldNoInit:Field = {",
			"\t\t\tname: \"plain\",",
			"\t\t\taccess: [APublic],",
			"\t\t\tkind: FVar(null, null),",
			"\t\t\tpos: p0",
			"\t\t};",
			"\t\tSys.println(\"FIELD1=\" + printer.printField(field));",
			"\t\tSys.println(\"FIELD2=\" + printer.printField(fieldNoInit));",
			"\t\tSys.println(\"EXPR=\" + printer.printExpr(eCall));",
			"\t\tSys.println(\"POS_BEGIN\");",
			"\t\tSys.print(printer.printExprWithPositions(eCall));",
			"\t\tSys.println(\"POS_END\");",
			"\t}",
			"}"
		].join("\n");
	}

	static function compileWithStage3(outRoot:String, sourceDir:String, ?extraArgs:Array<String>):{code:Int, output:String} {
		final context = new CompilationRequestContext(0, true, false);
		final args = [
			"--hxhx-no-run",
			"--hxhx-out",
			outRoot + "/out",
			"-cp",
			sourceDir,
			"-main",
			"Main"
		];
		if (extraArgs != null)
			for (arg in extraArgs)
				args.push(arg);
		final code = Stage3Compiler.runRequest(args, context);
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

	static function formatSeconds(seconds:Float):String {
		final tenths = Math.round(seconds * 10);
		return Std.int(tenths / 10) + "." + (tenths % 10) + "s";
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
