import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

/**
	Every `haxe.Constraints.Function` destination that Stage3 does not adapt must
	stop native emission with a named error.

	Why
	- A `Function` value is called through the Dynamic convention. Stage3 adapts
	  a function at call arguments, `Function` locals, `Array<Function>` literal
	  elements, and hint-free unchecked `cast fn` expressions targeting `Function`.
	  A raw typed closure anywhere else crashes the native program (SIGSEGV or
	  SIGBUS) when `Reflect.callMethod` calls it with arguments of another
	  category or count (haxe_ocaml-h9dw9).

	What
	- Each negative program below is rejected at emit time with a named error
	  (including checked `cast(fn, haxe.Constraints.Function)` and unsupported
	  function signatures in unchecked `cast fn`).
	- `verifyUncheckedCastRuntime` proves hint-free unchecked `cast fn` executes
	  natively through `Reflect.callMethod` for 0-arg, 1-arg, multi-arg,
	  Bool-returning, value-returning, and `Null<() -> Void>` (non-null and null)
	  closures without double-wrapping, matching upstream Haxe 4.3.7 stdout.
**/
class M14Stage3FunctionDestinationTest {
	static final FN = "function(s:String) Sys.println(s)";
	static final T = "haxe.Constraints.Function";

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
			return;
		}
		FileSystem.deleteFile(path);
	}

	static function requireRejected(name:String, source:String, site:String, ?exact:String):Void {
		final root = ".tmp/m14_stage3_function_destination_" + name;
		deleteRecursive(root);
		FileSystem.createDirectory(root);
		final path = root + "/Main.hx";
		File.saveContent(path, source);
		final process = new sys.io.Process("node_modules/.bin/haxe", ["-cp", root, "-main", "Main", "--no-output"]);
		process.stdout.readAll();
		final stderr = process.stderr.readAll().toString();
		final status = process.exitCode();
		process.close();
		if (status != 0)
			throw name + ": upstream Haxe must accept the program, got: " + stderr;
		final message = try {
			final program = M14Stage3RuntimeFixture.prepareProgram({source: source, path: path, root: root});
			EmitterStage.emitToDir(new MacroExpandedProgram(program, false), root + "/out");
			null;
		} catch (error:haxe.Exception) {
			error.message;
		}
		deleteRecursive(root);
		final expected = exact != null ? exact : "cannot be " + site;
		if (message == null || message.indexOf(expected) < 0 || (exact == null && message.indexOf("haxe.Constraints.Function") < 0))
			throw name + ": Stage3 must stop with a named error containing <" + expected + ">, got: " + message;
		Sys.println("M14_STAGE3_FUNCTION_DESTINATION_REJECT_" + name.toUpperCase() + ":PASS");
	}

	/** Verify Stage3 rejects a form directly even when upstream also rejects it (e.g. checked cast to abstract). */
	static function requireStage3Rejected(name:String, source:String, expected:String):Void {
		final root = ".tmp/m14_stage3_function_destination_" + name;
		deleteRecursive(root);
		FileSystem.createDirectory(root);
		final path = root + "/Main.hx";
		File.saveContent(path, source);
		final message = try {
			final program = M14Stage3RuntimeFixture.prepareProgram({source: source, path: path, root: root});
			EmitterStage.emitToDir(new MacroExpandedProgram(program, false), root + "/out", false);
			null;
		} catch (error:haxe.Exception) {
			error.message;
		}
		deleteRecursive(root);
		if (message == null || message.indexOf(expected) < 0)
			throw name + ": Stage3 must stop with a named error containing <" + expected + ">, got: " + message;
		Sys.println("M14_STAGE3_FUNCTION_DESTINATION_REJECT_" + name.toUpperCase() + ":PASS");
	}

	/** Verify hint-free unchecked `cast fn` works natively through `Reflect.callMethod` without double-wrapping. */
	static function verifyUncheckedCastRuntime():Void {
		final root = ".tmp/m14_stage3_function_unchecked_cast";
		deleteRecursive(root);
		FileSystem.createDirectory(root);
		final source = [
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tvar zeroCount = 0;",
			"\t\tfinal zero:() -> Void = () -> { zeroCount++; };",
			"\t\tReflect.callMethod(null, cast zero, []);",
			"\t\tSys.println(\"zero=\" + zeroCount);",
			"",
			"\t\tfinal one:(String) -> Void = (s:String) -> Sys.println(\"one=\" + s);",
			"\t\tReflect.callMethod(null, cast one, [\"hello\"]);",
			"\t\tReflect.callMethod(null, cast one, [42]);",
			"",
			"\t\tfinal add:(Int, Int) -> Int = (a:Int, b:Int) -> a + b;",
			"\t\tfinal addFn:haxe.Constraints.Function = cast add;",
			"\t\tSys.println(\"multi_direct=\" + Reflect.callMethod(null, cast add, [3, 4]));",
			"\t\tSys.println(\"multi_local=\" + Reflect.callMethod(null, addFn, [10, 25]));",
			"",
			"\t\tfinal isBig:(Int) -> Bool = (n:Int) -> n > 3;",
			"\t\tfinal b1:Dynamic = Reflect.callMethod(null, cast isBig, [5]);",
			"\t\tfinal b2:Dynamic = Reflect.callMethod(null, cast isBig, [1]);",
			"\t\tSys.println(\"bool=\" + Std.string(b1) + \":\" + Std.string(b2) + \":\" + (b1 == 1));",
			"",
			"\t\tvar maybeCount = 0;",
			"\t\tfinal present:Null<() -> Void> = () -> { maybeCount += 7; };",
			"\t\tReflect.callMethod(null, cast present, []);",
			"\t\tSys.println(\"nullable_present=\" + maybeCount);",
			"",
			"\t\tfinal empty:Null<() -> Void> = null;",
			"\t\tfinal emptyFn:haxe.Constraints.Function = cast empty;",
			"\t\tSys.println(\"nullable_null=\" + (emptyFn == null));",
			"\t}",
			"}"
		].join("\n") + "\n";
		final path = root + "/Main.hx";
		File.saveContent(path, source);

		final upstream = new sys.io.Process("node_modules/.bin/haxe", ["-cp", root, "--run", "Main"]);
		final expected = upstream.stdout.readAll().toString();
		final upstreamErr = upstream.stderr.readAll().toString();
		final upstreamCode = upstream.exitCode();
		upstream.close();
		if (upstreamCode != 0 || upstreamErr != "") {
			deleteRecursive(root);
			throw "unchecked_cast_runtime: upstream Haxe failed (" + upstreamCode + "): " + upstreamErr;
		}

		final program = M14Stage3RuntimeFixture.prepareProgram({source: source, path: path, root: root});
		final executable = EmitterStage.emitToDir(new MacroExpandedProgram(program, false), root + "/out");
		M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: expected});
		deleteRecursive(root);
		Sys.println("M14_STAGE3_FUNCTION_UNCHECKED_CAST_RUNTIME:PASS");
	}

	static function main():Void {
		final holder = 'class Holder {\n\tpublic var f:$T;\n\tpublic static var s:$T;\n\tpublic function new(?g:$T) {}\n}\n';
		final box = 'enum Box {\n\tFilled(f:$T);\n}\n';
		function program(body:String, members:String = ""):String
			return holder + 'class Main {\n$members\n\tstatic function main() {\n\t\t$body\n\t}\n}\n';
		final stored = "stored as haxe.Constraints.Function in this ";
		requireRejected("instance_field", program('final h = new Holder();\n\t\th.f = $FN;'), stored + "field");
		requireRejected("static_field", program('Holder.s = $FN;'), stored + "field");
		requireRejected("static_initializer", 'class Main {\n\tstatic var f:$T = $FN;\n\n\tstatic function main() {}\n}\n', stored + "field initializer");
		requireRejected("function_result", program("make();", '\tstatic function make():$T\n\t\treturn $FN;\n'), stored + "function result");
		requireRejected("lambda_result", program('final g:Void->$T = () -> $FN;'), stored + "function result");
		requireRejected("structure_field", program('final o:{f:$T} = {f: $FN};'), stored);
		requireRejected("array_index", program('final a:Array<$T> = [];\n\t\ta[0] = $FN;'), stored + "array element");
		requireRejected("type_check", program('final g = ($FN : $T);'), stored + "expression result");
		// The stored value's type is Null<function>, which must count as a function value.
		requireRejected("optional_callback_field",
			program('set(new Holder(), function(s:String) Sys.println(s));', '\tstatic function set(h:Holder, ?cb:String->Void) {\n\t\th.f = cb;\n\t}\n'),
			stored + "field");
		requireRejected("nullable_conditional_field", program('final h = new Holder();\n\t\th.f = Sys.args().length == 0 ? $FN : null;'), stored + "field");
		requireRejected("nullable_function_result", program('get();', '\tstatic function get(?cb:String->Void):$T\n\t\treturn cb;\n'),
			stored + "function result");
		requireRejected("null_coalescing", program('final g:Null<$T> = null;\n\t\tfinal f:$T = g ?? $FN;'), stored);
		// A `using` call keeps its receiver under the callee.
		requireRejected("using_extension",
			'using Main.Ex;\n\nclass Ex {\n\tpublic static function keep(f:$T):$T\n\t\treturn f;\n}\n\nclass Main {\n\tstatic function main() {\n\t\tfinal fn = $FN;\n\t\tfn.keep();\n\t}\n}\n',
			stored + "extension method argument");
		// `super(...)` is a constructor occurrence with no call-argument facts.
		final base = 'class K {\n\tpublic function new(f:$T) {}\n}\n\nclass L extends K {\n\tpublic function new()\n\t\tsuper($FN);\n}\n';
		requireRejected("super_argument", base + 'class Main {\n\tstatic function main() {\n\t\tnew L();\n\t}\n}\n', stored + "constructor argument");
		final generic = 'class Box<T> {\n\tpublic var v:T;\n\n\tpublic function new(v:T)\n\t\tthis.v = v;\n}\n\nclass B extends Box<$T> {\n\tpublic function new()\n\t\tsuper($FN);\n}\n';
		requireRejected("generic_super_argument", generic + 'class Main {\n\tstatic function main() {\n\t\tnew B();\n\t}\n}\n',
			stored + "constructor argument");
		final passed = "passed as haxe.Constraints.Function";
		requireRejected("array_push", program('final a:Array<$T> = [];\n\t\ta.push($FN);'), passed);
		requireRejected("map_set", program('final m = new Map<String, $T>();\n\t\tm.set("a", $FN);'), passed);
		// A Function enum payload has no native representation, so the enum itself is refused.
		requireRejected("enum_argument", box + 'class Main {\n\tstatic function main() {\n\t\tFilled($FN);\n\t}\n}\n', "",
			"OCaml enum payload representation is not implemented");
		requireRejected("constructor_argument", program('new Holder($FN);'), stored + "constructor argument");
		// Only hint-free unchecked `cast fn` is admitted; checked `cast(fn, Function)` stays rejected.
		requireStage3Rejected("checked_cast_function", program('final g = cast($FN, $T);\n\t\tReflect.callMethod(null, g, ["ok"]);'),
			"stored as haxe.Constraints.Function in this expression result");
		// Unsupported signatures inside unchecked `cast fn` still fail closed before building.
		requireRejected("unchecked_cast_optional_param", program('final fn = function(?x:Int):Void {};\n\t\tReflect.callMethod(null, cast fn, []);'), "",
			"optional or rest parameters cannot be stored as haxe.Constraints.Function yet");
		requireRejected("unchecked_cast_rest_param", program('final fn = function(...xs:Int):Void {};\n\t\tReflect.callMethod(null, cast fn, []);'), "",
			"optional or rest parameters cannot be stored as haxe.Constraints.Function yet");
		requireRejected("unchecked_cast_too_many_params",
			program('final fn = function(a:Int, b:Int, c:Int, d:Int, e:Int, f:Int):Void {};\n\t\tReflect.callMethod(null, cast fn, []);'), "",
			"more than 5 parameters cannot be stored as haxe.Constraints.Function yet");
		verifyUncheckedCastRuntime();
		Sys.println("M14_STAGE3_FUNCTION_DESTINATION:PASS");
	}
}
