/** Checks native enum declarations, payload construction, and switch patterns. */
class M4EnumIntegrationTest {
	static function assertContains(haystack:String, needle:String, label:String):Void {
		if (haystack.indexOf(needle) < 0) {
			throw label + ": expected to find '" + needle + "'";
		}
	}

	static function main() {
		final outDir = "out_ocaml_m4_enum_" + Std.string(Std.int(Date.now().getTime()));
		sys.FileSystem.createDirectory(outDir);

		final args = [
			"-cp",
			"test",
			"-main",
			"EnumMain",
			"--no-output",
			"-lib",
			"reflaxe.ocaml",
			"-D",
			"no-traces",
			"-D",
			"no_traces",
			"-D",
			"ocaml_output=" + outDir
		];

		final exitCode = Sys.command("haxe", args);
		if (exitCode != 0)
			throw "haxe compile failed: " + exitCode;

		final enumPath = outDir + "/MyEnum.ml";
		if (!sys.FileSystem.exists(enumPath))
			throw "missing output: " + enumPath;
		final enumMl = sys.io.File.getContent(enumPath);
		assertContains(enumMl, "type myenum", "enum type decl");
		assertContains(enumMl, "| A", "ctor A");
		assertContains(enumMl, "| B of int", "ctor B");
		assertContains(enumMl, "| C of int * string", "ctor C");

		final mainPath = outDir + "/EnumMain.ml";
		if (!sys.FileSystem.exists(mainPath))
			throw "missing output: " + mainPath;
		final mainMl = sys.io.File.getContent(mainPath);
		for (choice in ["pairchoice", "singlechoice"]) {
			assertContains(mainMl, "(Empty : " + choice + ")", "same-module constant constructor");
			assertContains(mainMl, ") : " + choice + ")", "same-module payload constructor");
			assertContains(mainMl, " : " + choice + ") with", "same-module match input");
		}
		for (genericEnum in ["_ treea", "_ treeb"]) {
			assertContains(mainMl, " : " + genericEnum + ")", "generic same-module wildcard enum annotation");
		}
		assertContains(mainMl, "MyEnum.C (Stdlib.Sys.opaque_identity ", "multi-arg ctor preserves fresh payload identity");
		assertContains(mainMl, ", __enum_arg_", "multi-arg ctor keeps its second payload in the tuple");
		assertContains(mainMl, "\"x\"", "multi-arg ctor preserves literal");
		assertContains(mainMl, "match", "switch->match");
		assertContains(mainMl, "| MyEnum.A ->", "ctor pattern A");
		assertContains(mainMl, "| MyEnum.B", "ctor pattern B");
		assertContains(mainMl, "| MyEnum.C", "ctor pattern C");
	}
}
