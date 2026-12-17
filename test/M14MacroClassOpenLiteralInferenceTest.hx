import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;

/**
	Verify that `macro class` quotations type as `haxe.macro.Expr.TypeDefinition` and that open
	object literals keep their field inference variables when returned from functions or passed
	to generic receiver methods (`Array.push`).

	Why
	- Upstream `tests/unit/src/unit/issues/misc/Issue3183Macro.hx` builds a `TypeDefinition` from:
	  1. `(macro class X { public var $fieldName:$typeParam; }).fields[0]` pushed into `var tupleFields = []`;
	  2. `var typeParams = []; typeParams.push({name: ..., constraints: [], params: []});`;
	  3. `FFun({..., args: tupleFields.map(function(field) return {name: field.name, type: null, opt: false, value: null, meta: []})})`.
	- Previously, `macro class` lowered without a `TypeDefinition` check-type (leaving `meta: []`
	  as `Array<Unknown>` and `doc: null` as `NullLiteral`), while `SReturn`/`EReturn`/arrow bodies
	  and `TyFunctionInference.constrainMember` dropped object-literal inference terms, causing
	  those `[]` and `null` fields to freeze as `Unknown` before their expected typedef arrived.

	What
	- Checks `Main` against upstream Haxe 4.3.7 (`--interp`) and compiles it with Stage 3.
	- Verifies `WrongReturn` and `WrongPush` still fail type checking.
**/
class M14MacroClassOpenLiteralInferenceTest {
	static final root = "test/fixtures/macro_class_open_literal_inference";

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function compile(main:String):{code:Int, output:String} {
		final request = CompilationRequestContext.server(1);
		final code = Stage3Compiler.runRequest([
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"--hxhx-out",
			".tmp/m14-macro-class-open-literal-inference/" + main,
			"-cp",
			root,
			"-main",
			main
		], request);
		final output = new StringBuf();
		for (event in request.output.events())
			output.add(event.text);
		request.close(code == 0);
		return {code: code, output: output.toString()};
	}

	static function upstreamOutput():String {
		final process = new sys.io.Process("node_modules/.bin/haxe", ["-cp", root, "-main", "Main", "--interp"]);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, "upstream Haxe failed on the fixture:\n" + stdout + stderr);
		return stdout;
	}

	static function main():Void {
		require(upstreamOutput() == sys.io.File.getContent(root + "/expected.stdout"), "the fixture's expected.stdout no longer matches upstream Haxe");
		final accepted = compile("Main");
		require(accepted.code == 0, "macro class / open object literal fixture was rejected:\n" + accepted.output);
		final rejectedReturn = compile("WrongReturn");
		require(rejectedReturn.code != 0, "an open record returned from Array.map with a wrong field type was accepted:\n" + rejectedReturn.output);
		final rejectedPush = compile("WrongPush");
		require(rejectedPush.code != 0, "an open record pushed into [] with a wrong field type was accepted:\n" + rejectedPush.output);
		Sys.println("m14_macro_class_open_literal_inference_test ok");
	}
}
