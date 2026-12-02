import sys.io.File;

/** Null protection belongs to the compatible remaining cases, including nested accesses. */
class M14Stage3PatternNullTest {
	static final root = "test/fixtures/stage3_pattern_null";

	static function observe(command:String, arguments:Array<String>):Void {
		final timeout = Sys.systemName() == "Mac" ? "gtimeout" : "timeout";
		final process = new sys.io.Process(timeout, ["60", command].concat(arguments));
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (command != "haxe")
			File.saveContent(".tmp/stage3-pattern-null/observed.stdout", stdout);
		if (code != 0 || stdout != File.getContent(root + "/expected.stdout"))
			throw "Pattern null observer failed: " + command + ": " + stdout + stderr;
	}

	static function typed(source:String, path:String):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: root});
	}

	/**
		A false guard on a structural pattern must fall through to the next case.
		Shared typed control lowering turns guards into ordinary conditions before
		OCaml pattern selection, so the program must run and print the later case.
	 */
	static function checkGuardFallthrough():Void {
		final module = typed('class Main { static function main():Void { switch [1] { case [1] if (false): Sys.println("bad"); case _: Sys.println("ok"); } } }',
			"Main.hx");
		final executable = EmitterStage.emitToDir(new MacroExpandedProgram([module], false), ".tmp/stage3-pattern-null-guard");
		M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: "ok\n"});
	}

	/**
		Both plain and guarded extractors now lower through shared target-neutral
		control lowering (`TypedControlLowering` / `TypedGuardedSwitch`) and execute
		natively with exact upstream fallthrough behavior.
	 */
	static function checkExtractorExecution():Void {
		final cases = [
			{
				label: "plain-fallthrough",
				subject: "[1]",
				pattern: "_.length => 2",
				hit: '"bad"',
				expected: "ok\n"
			},
			{
				label: "plain-match",
				subject: "[1, 2]",
				pattern: "_.length => 2",
				hit: '"hit"',
				expected: "hit\n"
			},
			{
				label: "guarded-match",
				subject: "[1]",
				pattern: "_.length => n if (n > 0)",
				hit: '"n=" + n',
				expected: "n=1\n"
			},
			{
				label: "guarded-fallthrough",
				subject: "[1]",
				pattern: "_.length => n if (n > 5)",
				hit: '"bad:" + n',
				expected: "ok\n"
			}
		];
		for (entry in cases) {
			final module = typed('class Main { static function main():Void { switch ' + entry.subject + ' { case ' + entry.pattern + ': Sys.println('
				+ entry.hit + '); case _: Sys.println("ok"); } } }',
				"Main.hx");
			final executable = EmitterStage.emitToDir(new MacroExpandedProgram([module], false), ".tmp/stage3-pattern-null-extractor-" + entry.label);
			M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: entry.expected});
		}
	}

	static function main():Void {
		observe("haxe", ["-cp", root, "--run", "Main"]);
		final path = root + "/Main.hx";
		final executable = EmitterStage.emitToDir(new MacroExpandedProgram([typed(File.getContent(path), path)], false), ".tmp/stage3-pattern-null");
		observe(executable, []);
		checkGuardFallthrough();
		checkExtractorExecution();
		Sys.println("M14_STAGE3_PATTERN_NULL:PASS");
	}
}
