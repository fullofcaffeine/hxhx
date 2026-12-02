/** Shadowing a lexical local introduces a capture; an unshadowed static constant still restricts a pattern. */
class M14PatternCaptureCoverageTest {
	static function main():Void {
		final cases = [
			{
				name: "local",
				source: 'class Main {static function main(){var value=99; var result=switch(4){case value:value;}; Sys.println(result); Sys.println(value);}}',
				expected: "4\n99\n"
			},
			{
				name: "local_over_constant",
				source: 'class Main {static inline var value=99; static function main(){var value=88; var result=switch(4){case value:value;}; Sys.println(result); Sys.println(value);}}',
				expected: "4\n88\n"
			},
			{
				name: "nested",
				source: 'enum A {A2(value:B);} enum B {BB(value:Float);} class Main {static function read(value:A):Float return switch(value){case A2(value):switch(value){case BB(value):value++;}}; static function main(){var value=A.A2(B.BB(12)); Sys.println(read(value)); Sys.println(read(value));}}',
				expected: "12\n12\n"
			},
			{
				name: "instance_method_shadow",
				source: 'enum Pat {CRegexp(r:String, opt:String);} class Main {public function new(){} function opt(v:String):String return "["+v+"]"; function read(c:Pat):String return switch(c){case CRegexp(s, opt): s+"/"+opt;}; static function main(){var m=new Main(); Sys.println(m.read(CRegexp("a","ig"))); Sys.println(m.opt("x"));}}',
				expected: "a/ig\n[x]\n"
			},
			{
				name: "instance_fields_shadow",
				source: 'class Main {var a:Int=10; final b:Int=20; public function new(){} function readA(v:Int):Int return switch(v){case a:a;}; function readB(v:Int):Int return switch(v){case b:b;}; static function main(){var m=new Main(); Sys.println(m.readA(3)); Sys.println(m.readB(4)); Sys.println(m.a+m.b);}}',
				expected: "3\n4\n30\n"
			},
			{
				name: "static_method_and_mutable_var_shadow",
				source: 'class Main {static var count:Int=10; static function helper():Int return 20; static function readVar(v:Int):Int return switch(v){case count:count;}; static function readFn(v:Int):Int return switch(v){case helper:helper;}; static function main(){Sys.println(readVar(5)); Sys.println(readFn(6)); Sys.println(count+helper());}}',
				expected: "5\n6\n30\n"
			},
			{
				name: "static_getter_never_shadow",
				source: 'class Main {static var value(get, never):Int; static function get_value():Int return 99; static function main(){var result=switch(4){case value:value;}; Sys.println(result); Sys.println(value);}}',
				expected: "4\n99\n"
			},
			{
				name: "static_dynamic_never_shadow",
				source: 'class Main {static var value(dynamic, never):Int; static function read(v:Int):Int return switch(v){case value:value;}; static function main(){Sys.println(read(4));}}',
				expected: "4\n"
			}
		];
		for (entry in cases) {
			final root = ".tmp/pattern_capture_" + entry.name;
			sys.FileSystem.createDirectory(root);
			final path = root + "/Main.hx";
			sys.io.File.saveContent(path, entry.source);
			requireOutput(run("haxe", ["-cp", root, "-main", "Main", "--interp"]), entry.expected);
			final typed = typeSource(entry.source, path);
			final functions = [for (cls in typed.getTypedClasses()) for (fn in cls.getFunctions()) fn];
			final revisions = functions.map(CompilerTypedTreeRevision.functionBody);
			typed.getBackendProjection();
			for (index in 0...functions.length) {
				if (revisions[index] != CompilerTypedTreeRevision.functionBody(functions[index]))
					throw "coverage projection changed authored source";
				final lowered = TypedControlLowering.functionBody(functions[index]);
				if (CompilerTypedTreeRevision.functionBody(lowered) != CompilerTypedTreeRevision.functionBody(TypedControlLowering.functionBody(lowered)))
					throw "capture coverage changed on repeated lowering";
			}
			#if pattern_capture_ocaml
			final executable = EmitterStage.emitToDir(new MacroExpandedProgram([typed], false), root + "/ocaml");
			requireOutput(run(Sys.systemName() == "Mac" ? "gtimeout" : "timeout", ["30", executable]), entry.expected);
			Sys.println("PATTERN_CAPTURE_COVERAGE:PASS " + entry.name);
			#else
			Sys.println("PATTERN_CAPTURE_TYPED:PASS " + entry.name);
			#end
		}
		#if !pattern_capture_ocaml
		checkNekoRuntime(cases);
		#end
		final constantCases = [
			{
				name: "constant_inline",
				source: 'class Main {static inline var value=99; static function main(){var result=switch(4){case value:1;}; Sys.println(result);}}'
			},
			{
				name: "constant_final",
				source: 'class Main {static final value=99; static function main(){var result=switch(4){case value:1;}; Sys.println(result);}}'
			},
			{
				name: "constant_readonly",
				source: 'class Main {static var value(default, never)=99; static function main(){var result=switch(4){case value:1;}; Sys.println(result);}}'
			},
			{
				name: "constant_null_readonly",
				source: 'class Main {static var value(null, never)=99; static function main(){var result=switch(4){case value:1;}; Sys.println(result);}}'
			},
			{
				name: "constant_inline_str_on_int",
				source: 'class Main {static inline var ok:String="ok"; static function main(){var n:Int=4; var result=switch(n){case ok:1;}; Sys.println(result);}}'
			},
			{
				name: "constant_same_mod_ea_str_on_int",
				source: 'enum abstract Mode(String) {var ok="ok";} class Main {static function main(){var n:Int=4; var result=switch(n){case ok:1;}; Sys.println(result);}}'
			}
		];
		for (entry in constantCases) {
			final root = ".tmp/pattern_capture_" + entry.name;
			sys.FileSystem.createDirectory(root);
			sys.io.File.saveContent(root + "/Main.hx", entry.source);
			run("haxe", ["-cp", root, "-main", "Main", "--interp"], "Unmatched patterns");
			var rejected = false;
			try {
				typeSource(entry.source, root + "/Main.hx").getBackendProjection();
			} catch (error:String) {
				rejected = error.indexOf("exact exhaustive coverage") >= 0;
			}
			if (!rejected)
				throw entry.name + " incorrectly proved exhaustive capture coverage";
			Sys.println("PATTERN_CAPTURE_CONSTANT_REJECTION:PASS " + entry.name);
		}
	}

	#if !pattern_capture_ocaml
	/** Load real providers once while keeping each case's original local and static scopes separate. */
	static function checkNekoRuntime(cases:Array<{name:String, source:String, expected:String}>):Void {
		final root = ".tmp/pattern_capture_complete_neko";
		sys.FileSystem.createDirectory(root);
		final sources = new Array<{path:String, source:String}>();
		final calls = new Array<String>();
		final expected = new StringBuf();
		for (index in 0...cases.length) {
			final entry = cases[index];
			final owner = "CaptureCase" + index;
			// Only the entry class and visibility change. Upstream execution below
			// independently checks the combined source against all original outputs.
			final renamed = StringTools.replace(StringTools.replace(StringTools.replace(entry.source, "class Main", "class " + owner), "new Main()",
				"new " + owner + "()"),
				"static function main()", "public static function main()");
			sources.push({path: owner + ".hx", source: renamed});
			calls.push(owner + ".main();");
			expected.add(entry.expected);
		}
		sources.push({path: "Main.hx", source: "class Main { static function main():Void {" + calls.join("") + "} }"});
		for (source in sources)
			sys.io.File.saveContent(root + "/" + source.path, source.source);
		requireOutput(run("haxe", ["-cp", root, "-main", "Main", "--interp"]), expected.toString());
		final program = NekoSourceProgramFixture.build(sources);
		final context = new backend.BackendContext(root, root + "/local.n", "Main", false, HxDefineMap.fromRawDefines(["neko=1"]));
		final generated = @:privateAccess backend.vm.NekoTargetCore.renderProgram(program, context);
		sys.io.File.saveContent(root + "/local.neko", generated);
		run("nekoc", [root + "/local.neko"]);
		requireOutput(run(Sys.systemName() == "Mac" ? "gtimeout" : "timeout", ["30", "neko", root + "/local.n"]), expected.toString());
		for (entry in cases)
			Sys.println("PATTERN_CAPTURE_COVERAGE:PASS " + entry.name);
	}
	#end

	static function typeSource(source:String, path:String):TypedModule {
		final module = new ResolvedModule("Main", path, ParserStage.parse(source, path));
		return TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
	}

	static function requireOutput(actual:String, expected:String):Void {
		if (actual != expected)
			throw "capture result differs: " + actual + " expected " + expected;
	}

	/** Negative compilation must fail for the required diagnostic, not a missing tool or unrelated error. */
	static function run(command:String, arguments:Array<String>, ?diagnostic:String):String {
		final process = new sys.io.Process(command, arguments);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (diagnostic == null ? code != 0 : code == 0 || (output + errors).indexOf(diagnostic) < 0)
			throw command + " failed contract: " + output + errors;
		return output;
	}
}
