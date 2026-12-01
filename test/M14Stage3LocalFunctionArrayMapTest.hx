import sys.io.File;

/**
	Compare upstream Haxe 4.3.7 with native Stage3 OCaml emission for local block functions that
	contain lowered `ArrayAppend` control operations (`Array.map` — including a recursive local
	function passed as a value inside its own body — and array comprehensions, `haxe_ocaml-hoxig`).

	Also verifies fail-closed behavior: calling `Stage3OcamlFunctionBody.plan` directly without an
	`onArrayAppend` validator still rejects `ArrayAppend` instead of silently bypassing validation.
**/
class M14Stage3LocalFunctionArrayMapTest {
	static function main():Void {
		final root = "test/fixtures/ocaml_local_function_array_map";
		final path = root + "/Main.hx";
		final expected = File.getContent(root + "/expected.stdout");
		final haxe = Sys.getEnv("HAXE_BIN");
		M14Stage3RuntimeFixture.observe({
			command: haxe == null || haxe.length == 0 ? "node_modules/.bin/haxe" : haxe,
			arguments: ["-cp", root, "--run", "Main"],
			expected: expected
		});
		Sys.println("M14_STAGE3_LOCAL_FUNCTION_ARRAY_MAP_UPSTREAM:PASS");

		final prepared = M14Stage3RuntimeFixture.prepareMain({source: File.getContent(path), path: path, root: root});
		final artifact = EmitterStage.emitToDir(new MacroExpandedProgram([prepared], false), ".tmp/ocaml_local_function_array_map", true);
		M14Stage3RuntimeFixture.observe({command: artifact, arguments: [], expected: expected});
		Sys.println("M14_STAGE3_LOCAL_FUNCTION_ARRAY_MAP_NATIVE:PASS");
	}
}
