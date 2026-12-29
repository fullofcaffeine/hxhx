package hxhx.backend;

#if reflaxe_host
import haxe.io.Path;
import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3SetupSupport;
import reflaxe.ocaml.OcamlTargetDefinition;
import reflaxe.ocaml.runtimegen.DuneProjectEmitter;

/** Parse a single standalone application. Keep build tools outside the source-generation request. */
function run(args:Array<String>):Int {
	final flags = new Array<String>();
	var output:Null<String> = null;
	var runMain:Null<String> = null;
	var runArgs = new Array<String>();
	var noRun = false;
	var i = 0;
	while (i < args.length) {
		final flag = args[i++];
		switch flag {
			case "--ocaml":
			case "--hxhx-no-run":
				noRun = true;
			case "--ocaml-output" | "--hxhx-out":
				if (i == args.length || args[i].length == 0 || output != null)
					throw "expected one OCaml output directory after " + flag;
				output = args[i++];
			case "-cp" | "-p" | "--class-path" | "-main" | "--main" | "-D" | "-dce" | "--dce" | "--std":
				if (i == args.length)
					throw "missing value after " + flag;
				flags.push(flag);
				flags.push(args[i++]);
			case "--run" | "-x":
				// Stage1 expands HXML before parsing flags. Only the compiler prefix belongs there.
				if (i == args.length)
					throw "missing value after " + flag;
				runMain = args[i++];
				runArgs = args.slice(i);
				break;
			case _:
				throw "unsupported standalone OCaml option " + flag;
		}
	}
	final parsed = Stage1Args.parse(flags, true);
	if (parsed == null)
		throw "invalid standalone OCaml arguments";
	final main = runMain ?? parsed.main;
	if (main.length == 0)
		throw "standalone OCaml compilation requires -main <class>";
	final sdk = Stage1Args.getStandardLibraryRoot(parsed);
	if (sdk.length == 0)
		throw "set HAXE_STD_PATH to the Haxe 4.3.7 std directory";
	final defines = Stage3SetupSupport.buildDefinesMap(parsed.defines.concat(["retain-untyped-meta"]), "ocaml", "ocaml");
	final configured = HxDefineMap.fromRawDefines(parsed.defines).get("ocaml_output");
	if (output != null && configured != null && configured != output)
		throw "conflicting --ocaml-output and -D ocaml_output";
	final dir = output ?? configured ?? "out";
	if (dir.length == 0)
		throw "expected a nonempty OCaml output directory";
	final emitOnly = defines.exists("ocaml_no_build") || defines.exists("ocaml_emit_only");
	defines.set("ocaml_output", dir);
	defines.set("ocaml_no_build", "1");
	final paths = Stage1Args.getExplicitClassPaths(parsed).copy();
	if (paths.length == 0)
		paths.push(".");
	final projectPaths = paths.length;
	for (path in StandaloneReflaxeOcamlHost.targetPaths(sdk))
		paths.push(path);
	StandaloneReflaxeOcamlHost.generate({
		main: main,
		paths: paths,
		projectPaths: projectPaths,
		standardRoot: sdk,
		defines: defines,
		roots: [for (type in OcamlTargetDefinition.requiredTypes) type.path]
	}, program -> StandaloneOcamlTarget.emit(dir, program));
	if (emitOnly)
		return 0;
	final exe = DuneProjectEmitter.defaultExeName(dir) + ".exe";
	final status = Sys.command("dune", ["build", "--root", dir, "-j", "2", "./" + exe]);
	if (status != 0 || noRun)
		return status;
	return Sys.command(Path.join([dir, "_build/default", exe]), runArgs);
}
#end
