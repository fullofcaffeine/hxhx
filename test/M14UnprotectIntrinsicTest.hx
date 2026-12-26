import haxe.io.Path;
import sys.io.File;
import sys.io.Process;

/**
	Upstream Haxe 4.3.7 JS parity test for the `__unprotect__("<literal>")` built-in
	string-literal intrinsic (`haxe_ocaml-dc1uu`).
**/
class M14UnprotectIntrinsicTest {
	static function resolveUpstreamHaxe():String {
		final env = Sys.getEnv("HAXE_BIN");
		if (env != null && StringTools.trim(env).length > 0)
			return StringTools.trim(env);
		return "haxe";
	}

	static function runChecked(cmd:String, args:Array<String>):String {
		final process = new Process(cmd, args);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (code != 0)
			throw cmd + " " + args.join(" ") + " failed (" + code + "):\nSTDOUT:\n" + stdout + "\nSTDERR:\n" + stderr;
		return stdout;
	}

	static function main():Void {
		final mainSource = [
			"enum Kind {",
			"	Alpha;",
			"	Beta(code:Int, label:String);",
			"}",
			"",
			"class Shadow {",
			"	public static function __unprotect__(s:String):String {",
			"		return 'shadow:' + s;",
			"	}",
			"	public static function fromShadowLiteral():String {",
			"		return __unprotect__('Alpha');",
			"	}",
			"	public static function fromShadowVariable(v:String):String {",
			"		return __unprotect__(v);",
			"	}",
			"	public static function fromShadowParen():String {",
			"		return (__unprotect__)('Alpha');",
			"	}",
			"}",
			"",
			"class Main {",
			"	static function log(s:String):Void {",
			"		js.Syntax.code('console.log({0})', s);",
			"	}",
			"",
			"	static function eq<T>(left:T, right:T):Bool {",
			"		return left == right;",
			"	}",
			"",
			"	static function main():Void {",
			"		final direct:String = __unprotect__('Alpha');",
			"		final untypedVal:String = untyped __unprotect__('Beta');",
			"		final __unprotect__ = function(s:String):String return 'local:' + s;",
			"		final localLiteral:String = __unprotect__('Alpha');",
			"		final localParen:String = (__unprotect__)('Alpha');",
			"		final dyn = 'Gamma';",
			"		final localVar:String = __unprotect__(dyn);",
			"		final createdA = Type.createEnum(Kind, __unprotect__('Alpha'));",
			"		final createdB = Type.createEnum(Kind, __unprotect__('Beta'), [7, __unprotect__('ok')]);",
			"		log('direct=' + direct + ':' + eq(__unprotect__('Alpha'), 'Alpha'));",
			"		log('untyped=' + untypedVal);",
			"		log('shadowLit=' + Shadow.fromShadowLiteral());",
			"		log('shadowVar=' + Shadow.fromShadowVariable('Delta'));",
			"		log('shadowParen=' + Shadow.fromShadowParen());",
			"		log('shadowQual=' + Shadow.__unprotect__('Alpha'));",
			"		log('localLit=' + localLiteral);",
			"		log('localParen=' + localParen);",
			"		log('localVar=' + localVar);",
			"		log('enumA=' + Std.string(createdA));",
			"		log('enumB=' + Std.string(createdB));",
			"	}",
			"}"
		].join("\n");

		final output = JsRuntimeFixture.reserveOutput();
		try {
			File.saveContent(Path.join([output, "Main.hx"]), mainSource);
			final upstreamJs = Path.join([output, "upstream.js"]);
			runChecked(resolveUpstreamHaxe(), ["-cp", output, "-main", "Main", "-dce", "full", "-js", upstreamJs]);
			final upstreamStdout = runChecked("node", ["--use-strict", upstreamJs]);
			final expectedLines = [
				"direct=Alpha:true\n",
				"untyped=Beta\n",
				"shadowLit=Alpha\n",
				"shadowVar=shadow:Delta\n",
				"shadowParen=shadow:Alpha\n",
				"shadowQual=shadow:Alpha\n",
				"localLit=Alpha\n",
				"localParen=local:Alpha\n",
				"localVar=local:Gamma\n",
				"enumA=Alpha\n",
				"enumB=Beta(7,ok)\n"
			];
			for (line in expectedLines) {
				if (upstreamStdout.indexOf(line) < 0)
					throw "upstream fixture missing expected line: " + line + "\nGOT:\n" + upstreamStdout;
			}
			final program = JsSourceProgramFixture.build({
				sources: [{path: "Main.hx", source: mainSource}],
				requiredModules: ["Type"],
				mode: "full"
			});
			JsRuntimeFixture.assertProgramRuntime(program, "Main", upstreamStdout, ["--use-strict"]);
			@:privateAccess JsRuntimeFixture.removeOutput(output);
		} catch (e:haxe.Exception) {
			@:privateAccess JsRuntimeFixture.removeOutput(output);
			throw e;
		}
		Sys.println("M14_UNPROTECT_INTRINSIC:PASS");
	}
}
