/** Verify general switch extractors against upstream Haxe 4.3.7 and strict JS-native execution. */
class M14JsGeneralExtractorRuntimeTest {
	/** Verify the independent source first, then load its ordinary typed declarations. */
	static function load():MacroExpandedProgram {
		final root = "test/fixtures/js_general_extractors";
		final output = JsRuntimeFixture.reserveOutput();
		final configured = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		@:privateAccess M14JsFunctionLiteralRuntimeTest.command(configured == null ? "node_modules/.bin/haxe" : configured,
			["-cp", root, "-main", "Main", "-js", output + "/upstream.js"]);
		final process = new sys.io.Process(Sys.systemName() == "Mac" ? "gtimeout" : "timeout", ["30", "node", "--use-strict", output + "/upstream.js"]);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (code != 0 || stdout != "" || stderr != "")
			throw "upstream general extractor observer differs: " + stdout + stderr;
		@:privateAccess JsRuntimeFixture.removeOutput(output);
		Sys.println("JS_GENERAL_EXTRACTOR_UPSTREAM:PASS");
		return JsSourceProgramFixture.build({
			sources: [
				for (name in ["Main.hx", "Extractors.hx"])
					{path: name, source: sys.io.File.getContent(root + "/" + name)}
			],
			requiredModules: [],
			mode: "full"
		});
	}

	/** Run the strict JS-native runtime observer for general switch extractors. */
	public static function run():Void {
		JsRuntimeFixture.assertProgramRuntime(load(), "Main", "", ["--use-strict"]);
		Sys.println("JS_GENERAL_EXTRACTOR_RUNTIME:PASS");
	}

	static function main():Void {
		run();
	}
}
