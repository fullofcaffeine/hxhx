import backend.BackendContext;
import backend.cpp.CppMacroExpr;
import backend.js.JsBackend;
import backend.source.SourceTargetCommon;
import backend.vm.NekoMacroExprLowering;
import sys.io.File;

/** Native observers inspect emitted macro values, including their nested operator arguments. */
class M14MacroBinaryNativeTest {
	static final root = "test/oracle/source_parenthesized_seed/";
	static final output = ".tmp/macro-binary-native/";

	/** Bound each compiler/runtime process group and return only successful observer output. */
	static function command(executable:String, arguments:Array<String>):String {
		final timeout = Sys.systemName() == "Mac" ? "gtimeout" : "timeout";
		final process = new sys.io.Process(timeout, ["60", executable].concat(arguments));
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (code != 0)
			throw executable + " failed: " + stdout + stderr;
		return stdout;
	}

	/** Compile every quoted binary operator through the real typed JS lowering and append the JS observer. */
	static function buildJavascriptProgram(tokens:Array<String>, observerPath:String):String {
		final entries = [for (token in tokens) "\t\t\tmacro ((left " + token + " right))"];
		final source = [
			"import haxe.macro.Expr;",
			"class Main {",
			"\tpublic static function values():Array<Expr> {",
			"\t\treturn [",
			entries.join(",\n"),
			"\t\t];",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tvalues();",
			"\t}",
			"}"
		].join("\n");
		final built = JsSourceProgramFixture.build({
			sources: [{path: "Main.hx", source: source}],
			requiredModules: ["haxe.macro.Expr"],
			mode: "full"
		});
		final emittedPath = output + "main.lowered.js";
		new JsBackend().emit(built, new BackendContext(output, emittedPath, "Main", false, HxDefineMap.fromRawDefines(["js=1", "js-es=5", "js-classic=1"])));
		final calls = ["const __values = Type.resolveClass(\"Main\").values();"];
		for (index in 0...tokens.length)
			calls.push("check(" + haxe.Json.stringify(tokens[index]) + ", __values[" + index + "]);");
		final observer = StringTools.replace(File.getContent(observerPath), "/*VALUES*/", calls.join("\n"));
		return File.getContent(emittedPath) + "\n" + observer;
	}

	public static function run():Void {
		sys.FileSystem.createDirectory(output);
		final tokens = [
			for (token in File.getContent(root + "binary.tokens").split("\n"))
				if (token.length > 0) token
		];
		final expressions = [
			for (token in tokens)
				HxParser.parseCompleteExprText("((left " + token + " right))")
		];
		for (target in ["cpp", "js", "py", "php", "neko"]) {
			var program = if (target == "js") {
				buildJavascriptProgram(tokens, root + "observers/main.js");
			} else {
				final calls = new Array<String>();
				for (index in 0...tokens.length) {
					final source = expressions[index];
					final value = switch target {
						case "cpp": CppMacroExpr.macroExpr(source, []);
						case "py": @:privateAccess SourceTargetCommon.pythonMacroExpr(source, []);
						case "php": @:privateAccess SourceTargetCommon.phpMacroExpr(source, []);
						case "neko": NekoMacroExprLowering.render(source, [], _ -> throw "native operator probe reached unsupported fallback", null);
						case _: throw "unknown native observer";
					};
					calls.push("check(" + haxe.Json.stringify(tokens[index]) + ", " + value + ")" + (target == "py" ? "" : ";"));
				}
				var rendered = File.getContent(root + "observers/main." + target);
				rendered = StringTools.replace(rendered, target == "py" ? "# VALUES" : "/*VALUES*/", calls.join("\n"));
				if (target == "cpp")
					rendered = StringTools.replace(rendered, "/*RUNTIME*/", CppMacroExpr.runtimePreludeLines().join("\n"));
				rendered;
			};
			final path = output + "main." + target;
			File.saveContent(path, program);
			final stdout = switch target {
				case "cpp":
					command("c++", ["-std=c++17", path, "-o", output + "main"]);
					command(output + "main", []);
				case "js": command("node", [path]);
				case "py": command("python3", [path]);
				case "php": command("php", [path]);
				case "neko":
					command("nekoc", [path]);
					command("neko", [output + "main.n"]);
				case _: throw "unknown observer runner";
			};
			File.saveContent(output + target + ".stdout", stdout);
			if (stdout != File.getContent(root + "binary.stdout"))
				throw target + " macro values differ from upstream:\n" + stdout;
			Sys.println("MACRO_BINARY_NATIVE:PASS " + target);
		}
	}

	static function main():Void
		run();
}
