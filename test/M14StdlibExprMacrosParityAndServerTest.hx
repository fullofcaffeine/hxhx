import haxe.io.Path;
import hxhx.CompilationRequestContext;
import hxhx.CompilationServerProtocol;
import hxhx.CompilationServerReply;
import hxhx.CompilationServerRequest;
import hxhx.CompilationServerRequestCodec;
import hxhx.CompilationServerRequestDispatcher;
import hxhx.CompilationServerSourceCache;
import hxhx.Stage3Compiler;
import hxhx.Stage3ProjectMacroPlugins;
import hxhx.macro.MacroRuntimeMode;
import hxhx.macro.MacroState;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

/**
	End-to-end verification for PR B:
	1. Runtime parity of compiler-evaluated `haxe.macro.Compiler.getDefine` between
	   upstream Haxe 4.3.7 (`--interp`, `--js`) and `hxhx` (`ocaml` native `out.exe`, `js-native`).
	2. Persistent compilation-server define isolation across sequential requests sharing
	   one `CompilationServerSourceCache` (`present -> changed -> absent -> underscored -> failed -> present`),
	   proving zero cross-request define leakage and `ParsedModule` immutability/integrity.
	3. External-host unavailability guard bypassed cleanly by `StdlibExprMacros` and `--macro`
	   builtin define visibility (`BuiltinMacros.smoke()`).
**/
class M14StdlibExprMacrosParityAndServerTest {
	static var nextRequestId:Int = 9000;

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function ensureDirectory(path:String):Void {
		if (FileSystem.exists(path))
			return;
		final parent = Path.directory(path);
		if (parent != null && parent.length > 0 && parent != path)
			ensureDirectory(parent);
		FileSystem.createDirectory(path);
	}

	static function runCommand(cmd:String, args:Array<String>):{code:Int, stdout:String, stderr:String} {
		final proc = new Process(cmd, args);
		final stdout = proc.stdout.readAll().toString();
		final stderr = proc.stderr.readAll().toString();
		final code = proc.exitCode();
		proc.close();
		return {code: code, stdout: stdout, stderr: stderr};
	}

	static function compileDirect(args:Array<String>):{code:Int, stdout:String, stderr:String} {
		final ctx = new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest(args, ctx);
		final stdout = new StringBuf();
		final stderr = new StringBuf();
		for (event in ctx.output.events())
			(event.isErrorStream ? stderr : stdout).add(event.text);
		ctx.close(code == 0);
		return {code: code, stdout: stdout.toString(), stderr: stderr.toString()};
	}

	static function serverDispatch(cache:CompilationServerSourceCache, args:Array<String>, ?flags:Array<String>):CompilationServerReply {
		nextRequestId += 1;
		return CompilationServerRequestDispatcher.dispatch(new CompilationServerRequest(nextRequestId, args, flags == null ? [] : flags, null),
			Stage3Compiler.runRequest, cache);
	}

	static function wireOf(reply:CompilationServerReply):String
		return CompilationServerRequestCodec.encodeReply(reply);

	static function reportInt(wire:String, key:String):Int {
		final marker = key + "=";
		final index = wire.indexOf(marker);
		require(index >= 0, "server report missing `" + key + "`:\n" + wire);
		var end = index + marker.length;
		while (end < wire.length) {
			final c = wire.charCodeAt(end);
			if (c < "0".code || c > "9".code)
				break;
			end++;
		}
		final parsed = Std.parseInt(wire.substring(index + marker.length, end));
		require(parsed != null, "server report `" + key + "` was not an integer:\n" + wire);
		return parsed;
	}

	static function verifyRuntimeParity(root:String):Void {
		final srcDir = Path.join([root, "parity", "src"]);
		ensureDirectory(srcDir);
		final paritySource = [
			"import haxe.macro.Compiler;",
			"import haxe.macro.Compiler.getDefine as readDefine;",
			"",
			"class Main {",
			"\tstatic function printLine(s:String):Void {",
			"\t\t#if sys",
			"\t\tSys.println(s);",
			"\t\t#else",
			"\t\tjs.Syntax.code(\"console.log({0})\", s);",
			"\t\t#end",
			"\t}",
			"",
			"\tstatic function main():Void {",
			"\t\tfinal undef:Null<String> = Compiler.getDefine(\"MISSING_FLAG\");",
			"\t\tfinal bare = Compiler.getDefine(\"BARE_FLAG\");",
			"\t\tfinal empty = haxe.macro.Compiler.getDefine(\"EMPTY_FLAG\");",
			"\t\tfinal val = readDefine(\"VAL_FLAG\");",
			"\t\tfinal dashedA = Compiler.getDefine(\"my-flag\");",
			"\t\tfinal dashedB = Compiler.getDefine(\"my_flag\");",
			"\t\tfinal overA = Compiler.getDefine(\"over-flag\");",
			"\t\tfinal overB = Compiler.getDefine(\"over_flag\");",
			"\t\tfinal dotted = Compiler.getDefine(\"a-b.c-d\");",
			"\t\tfinal paren = Compiler.getDefine((\"VAL_FLAG\"));",
			"\t\tfinal pattern = Compiler.getDefine('UTEST_PATTERN');",
			"\t\tfinal reg = pattern != null ? new EReg(pattern, '') : null;",
			"\t\tfinal Compiler = {getDefine: function(key:String):String return \"shadowed:\" + key};",
			"\t\tfinal shadowed = Compiler.getDefine(\"VAL_FLAG\");",
			"\t\tprintLine(\"undefNull=\" + (undef == null) + \"|std=\" + Std.string(undef));",
			"\t\tprintLine(\"vals=\" + bare + \"|\" + empty + \"|\" + val + \"|\" + dashedA + \"|\" + dashedB);",
			"\t\tprintLine(\"over=\" + overA + \"|\" + overB + \"|dot=\" + dotted + \"|paren=\" + paren);",
			"\t\tprintLine(\"reg=\" + (reg != null && reg.match(\"ok123\")) + \"|shadow=\" + shadowed + \"|qual=\" + QualHelper.summary());",
			"\t}",
			"}",
			""
		].join("\n");
		File.saveContent(Path.join([srcDir, "Main.hx"]), paritySource);

		// Helper module using fully qualified `haxe.macro.Compiler.getDefine` without `import`.
		final qualHelper = [
			"class QualHelper {",
			"\tpublic static function summary():String {",
			"\t\tfinal v:Null<String> = haxe.macro.Compiler.getDefine(\"VAL_FLAG\");",
			"\t\tfinal m:Null<String> = haxe.macro.Compiler.getDefine(\"MISSING_FLAG\");",
			"\t\treturn Std.string(v) + \":\" + Std.string(m);",
			"\t}",
			"}",
			""
		].join("\n");
		File.saveContent(Path.join([srcDir, "QualHelper.hx"]), qualHelper);

		final defineFlags = [
			"-D",
			"BARE_FLAG",
			"-D",
			"EMPTY_FLAG=",
			"-D",
			"VAL_FLAG=hello",
			"-D",
			"my-flag=dashed",
			"-D",
			"over-flag=old",
			"-D",
			"over_flag=new",
			"-D",
			"a-b.c-d=dotted",
			"-D",
			"UTEST_PATTERN=^ok"
		];

		final upInterp = runCommand("node_modules/.bin/haxe", ["-cp", srcDir, "-main", "Main", "--interp"].concat(defineFlags));
		require(upInterp.code == 0, "upstream --interp failed:\n" + upInterp.stdout + upInterp.stderr);

		final upJsPath = Path.join([root, "parity", "upstream.js"]);
		final upJsCompile = runCommand("node_modules/.bin/haxe", ["-cp", srcDir, "-main", "Main", "-js", upJsPath].concat(defineFlags));
		require(upJsCompile.code == 0, "upstream -js failed:\n" + upJsCompile.stdout + upJsCompile.stderr);
		final upJsRun = runCommand("node", [upJsPath]);
		require(upJsRun.code == 0 && upJsRun.stdout == upInterp.stdout, "upstream js differs from interp");

		final ocamlOut = Path.join([root, "parity", "ocaml_out"]);
		final hxhxOcaml = compileDirect(["--hxhx-no-run", "--hxhx-out", ocamlOut, "-cp", srcDir, "-main", "Main"].concat(defineFlags));
		require(hxhxOcaml.code == 0
			&& hxhxOcaml.stdout.indexOf("expr_macro_unexecuted") < 0
			&& hxhxOcaml.stdout.indexOf("project_macro_plugin=") < 0,
			"hxhx ocaml compile failed or built unexpected plugin:\n" + hxhxOcaml.stdout + hxhxOcaml.stderr);
		final ocamlRun = runCommand(Path.join([ocamlOut, "out.exe"]), []);
		require(ocamlRun.code == 0 && ocamlRun.stdout == upInterp.stdout,
			"hxhx ocaml runtime output differs from upstream:\nexpected:\n"
			+ upInterp.stdout
			+ "\nactual:\n"
			+ ocamlRun.stdout);

		final jsWork = Path.join([root, "parity", "js_work"]);
		final hxhxJsOut = Path.join([root, "parity", "hxhx.js"]);
		final hxhxJs = compileDirect([
			"--hxhx-no-run",
			"--hxhx-backend",
			"js-native",
			"--hxhx-out",
			jsWork,
			"--js",
			hxhxJsOut,
			"-cp",
			srcDir,
			"-main",
			"Main"
		].concat(defineFlags));
		require(hxhxJs.code == 0
			&& hxhxJs.stdout.indexOf("expr_macro_unexecuted") < 0
			&& hxhxJs.stdout.indexOf("project_macro_plugin=") < 0,
			"hxhx js-native compile failed or built unexpected plugin:\n" + hxhxJs.stdout + hxhxJs.stderr);
		final hxhxJsRun = runCommand("node", [hxhxJsOut]);
		require(hxhxJsRun.code == 0 && hxhxJsRun.stdout == upInterp.stdout,
			"hxhx js-native runtime output differs from upstream:\nexpected:\n"
			+ upInterp.stdout
			+ "\nactual:\n"
			+ hxhxJsRun.stdout);
	}

	static function verifyServerDefineIsolation(root:String):Void {
		final serverDir = Path.join([root, "server"]);
		final srcDir = Path.join([serverDir, "src"]);
		ensureDirectory(srcDir);
		final jsOut = Path.join([serverDir, "out", "app.js"]);
		final workDir = Path.join([serverDir, "work"]);

		final mainSource = [
			"import haxe.macro.Compiler;",
			"",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal flag:Null<String> = Compiler.getDefine(\"SERVER_FLAG\");",
			"\t\tfinal dashedA:Null<String> = Compiler.getDefine(\"dashed-flag\");",
			"\t\tfinal dashedB:Null<String> = Compiler.getDefine(\"dashed_flag\");",
			"\t\tfinal smoke:Null<String> = Compiler.getDefine(\"HXHX_SMOKE\");",
			"\t\t#if SERVER_COND",
			"\t\tfinal cond = \"cond_on\";",
			"\t\t#else",
			"\t\tfinal cond = \"cond_off\";",
			"\t\t#end",
			"\t\tSys.println(Std.string(flag) + \"|\" + Std.string(dashedA) + \"|\" + Std.string(dashedB) + \"|\" + cond + \"|\" + Std.string(smoke));",
			"\t}",
			"}",
			""
		].join("\n");
		File.saveContent(Path.join([srcDir, "Main.hx"]), mainSource);
		File.saveContent(Path.join([srcDir, "BadMain.hx"]), [
			"import haxe.macro.Compiler;",
			"class BadMain {",
			"\tstatic function main():Void Compiler.getDefine(null);",
			"}"
		].join("\n"));

		final baseArgs = [
			"--hxhx-no-run",
			"--hxhx-server-report",
			"--hxhx-backend",
			"js-native",
			"--hxhx-out",
			workDir,
			"--js",
			jsOut,
			"-cp",
			srcDir,
			"-main",
			"Main"
		];
		final serverCache = new CompilationServerSourceCache();

		// Request 1 (cold): present -> "one|alpha|alpha|cond_on|null"
		final req1 = serverDispatch(serverCache, baseArgs.concat(["-D", "SERVER_FLAG=one", "-D", "dashed-flag=alpha", "-D", "SERVER_COND"]));
		final wire1 = wireOf(req1);
		require(!req1.isError, "server request 1 failed:\n" + wire1);
		final run1 = runCommand("node", [jsOut]);
		require(run1.code == 0 && StringTools.trim(run1.stdout) == "one|alpha|alpha|cond_on|null",
			"server request 1 output mismatch: " + run1.stdout + run1.stderr);

		// Request 2 (warm, same `#if` conditions, changed Compiler.getDefine values):
		// source & parser cache hits must remain complete (no ParsedModule mutation!).
		final req2 = serverDispatch(serverCache, baseArgs.concat(["-D", "SERVER_FLAG=two", "-D", "dashed-flag=beta", "-D", "SERVER_COND"]));
		final wire2 = wireOf(req2);
		require(!req2.isError, "server request 2 failed:\n" + wire2);
		require(reportInt(wire2, "hxhx_server_report.source_misses") == 0, "request 2 must hit all sources:\n" + wire2);
		require(reportInt(wire2, "hxhx_server_report.parser_misses") == 0 && reportInt(wire2, "hxhx_server_report.parser_hits") > 0,
			"request 2 must reuse cached ParsedModule without mutation:\n" + wire2);
		final run2 = runCommand("node", [jsOut]);
		require(run2.code == 0 && StringTools.trim(run2.stdout) == "two|beta|beta|cond_on|null",
			"server request 2 output leaked request 1 defines: " + run2.stdout + run2.stderr);

		// Request 3 (defines removed + `--macro BuiltinMacros.smoke()`): zero cross-request leakage from req1/req2,
		// `#if SERVER_COND` flips to false, and builtin init define `HXHX_SMOKE` is visible to `Compiler.getDefine`.
		final req3 = serverDispatch(serverCache, baseArgs.concat(["--macro", "BuiltinMacros.smoke()"]));
		final wire3 = wireOf(req3);
		require(!req3.isError, "server request 3 failed:\n" + wire3);
		final run3 = runCommand("node", [jsOut]);
		require(run3.code == 0 && StringTools.trim(run3.stdout) == "null|null|null|cond_off|1",
			"server request 3 define/smoke mismatch: " + run3.stdout + run3.stderr);

		// Request 4 (re-introduced with underscored `-D`, without `--macro`):
		// proves `HXHX_SMOKE` from req3's `--macro` did not leak and parser cache hits cleanly.
		final req4 = serverDispatch(serverCache, baseArgs.concat(["-D", "SERVER_FLAG=three", "-D", "dashed_flag=gamma"]));
		final wire4 = wireOf(req4);
		require(!req4.isError, "server request 4 failed:\n" + wire4);
		require(reportInt(wire4, "hxhx_server_report.parser_misses") == 0, "request 4 with unchanged `#if SERVER_COND` must hit parser cache:\n" + wire4);
		final run4 = runCommand("node", [jsOut]);
		require(run4.code == 0 && StringTools.trim(run4.stdout) == "three|gamma|gamma|cond_off|null",
			"server request 4 output mismatch: " + run4.stdout + run4.stderr);

		// Request 5 (failed BadMain with poison defines): must fail cleanly without poisoning later requests.
		final badArgs = [
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"--hxhx-out",
			workDir,
			"-cp",
			srcDir,
			"-main",
			"BadMain",
			"-D",
			"SERVER_FLAG=poison",
			"-D",
			"dashed-flag=poison"
		];
		final req5 = serverDispatch(serverCache, badArgs);
		final wire5 = wireOf(req5);
		require(req5.isError
			&& wire5.indexOf("Uncaught exception Null Access") >= 0, "failed server request did not report Null Access:\n" + wire5);

		// Request 6 (back to Request 1 defines after failed Request 5):
		final req6 = serverDispatch(serverCache, baseArgs.concat(["-D", "SERVER_FLAG=one", "-D", "dashed-flag=alpha", "-D", "SERVER_COND"]));
		final wire6 = wireOf(req6);
		require(!req6.isError, "server request 6 failed after BadMain:\n" + wire6);
		final run6 = runCommand("node", [jsOut]);
		require(run6.code == 0 && StringTools.trim(run6.stdout) == "one|alpha|alpha|cond_on|null",
			"server request 6 output leaked poison defines: " + run6.stdout + run6.stderr);

		// Request 7 (server reset control):
		final reset = serverDispatch(serverCache, [], ["--hxhx-server-control", "reset"]);
		require(!reset.isError && wireOf(reset).indexOf("hxhx_server_control.reset=ok") >= 0, "server cache reset failed");
	}

	static function verifyExternalHostUnavailableBypassContract():Void {
		final reason = Stage3ProjectMacroPlugins.unavailableReason(MacroRuntimeMode.EXTERNAL_HOST, false, false);
		require(reason != null
			&& reason.indexOf("external macro host") >= 0, "expected external-host unavailable reason for project macros, got: " + reason);
		// Stdlib `Compiler.getDefine` runs before `unavailableReason` in `Stage3ProjectMacroPlugins`,
		// ensuring consistent behavior across `inproc`, `external-host`, and server requests.
		require(hxhx.macro.StdlibExprMacros.isCompilerEvaluated("haxe.macro.Compiler.getDefine"),
			"Compiler.getDefine must be classified as compiler-evaluated");
		require(hxhx.macro.StdlibExprMacros.isBackendLoweredTargetSyntax("python.Syntax.arrayAccess")
			&& hxhx.macro.StdlibExprMacros.isBackendLoweredTargetSyntax("python.internal.Internal.field")
			&& hxhx.macro.StdlibExprMacros.isBackendLoweredTargetSyntax("php.Syntax.customArrayDecl")
			&& hxhx.macro.StdlibExprMacros.isBackendLoweredTargetSyntax("cpp.Prime.load"),
			"target-syntax macros must remain separated from compiler-evaluated stdlib macros");
	}

	static function main():Void {
		final root = Path.normalize(".tmp/m14_stdlib_expr_macros_parity_and_server_" + Std.string(Date.now().getTime()));
		deleteRecursive(root);
		ensureDirectory(root);
		var failure:Null<String> = null;
		try {
			verifyExternalHostUnavailableBypassContract();
			verifyRuntimeParity(root);
			verifyServerDefineIsolation(root);
			MacroState.reset();
		} catch (e:String) {
			failure = e;
		} catch (e:haxe.Exception) {
			failure = e.message;
		}
		deleteRecursive(root);
		if (failure != null)
			throw failure;
		Sys.println("M14_STDLIB_EXPR_MACROS_PARITY_AND_SERVER:PASS");
	}
}
