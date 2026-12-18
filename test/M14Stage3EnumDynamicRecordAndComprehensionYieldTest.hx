import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	Verifies two Stage 3 emit/body-building contracts required by macro plugins:
	1. An `AnonymousRecord` enum payload (`TPath(p:Record)`) accepts a `Dynamic` record or
	   `null` operand without rejecting it or rebuilding the `HxAnon` object.
	2. An array comprehension whose yield has a compatible differing key (such as
	   `Null<EnumType>` yielded into `Array<EnumType>`, matching `haxe.macro.TypeTools:126`)
	   retains its selected element conversion and compiles/executes natively.
**/
class M14Stage3EnumDynamicRecordAndComprehensionYieldTest {
	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_stage3_enum_dyn_comp_" + Std.string(Date.now().getTime()));
		final src = root + "/src";
		FileSystem.createDirectory(src);
		File.saveContent(src + "/Main.hx", [
			"typedef EntryPath = {",
			"	var pack:Array<String>;",
			"	var name:String;",
			"	@:optional var sub:Null<String>;",
			"}",
			"",
			"enum Shape {",
			"	SPath(p:EntryPath);",
			"	SFn(args:Array<Shape>, ret:Shape);",
			"}",
			"",
			"class Main {",
			"	static function dynamicRecord():Dynamic {",
			"		return {pack: [\"a\"], name: \"Rec\", sub: null};",
			"	}",
			"",
			"	static function makeNullable(s:Shape):Null<Shape> {",
			"		return s;",
			"	}",
			"",
			"	static function toShape(name:String):Shape {",
			"		return SPath({pack: [], name: name, sub: null});",
			"	}",
			"",
			"	static function buildFn(args:Array<{name:String, opt:Bool}>):Shape {",
			"		return SFn([for (a in args) a.opt ? makeNullable(toShape(a.name)) : toShape(a.name)], toShape(\"Ret\"));",
			"	}",
			"",
			"	static function render(s:Shape):String {",
			"		return switch (s) {",
			"			case SPath(p): p == null ? \"null\" : p.pack.join(\".\") + \":\" + p.name;",
			"			case SFn(args, ret): \"(\" + [for (a in args) render(a)].join(\",\") + \")->\" + render(ret);",
			"		};",
			"	}",
			"",
			"	static function main() {",
			"		var dyn:Dynamic = dynamicRecord();",
			"		var empty = null;",
			"		Sys.println(render(SPath(dyn)));",
			"		Sys.println(render(SPath(empty)));",
			"		Sys.println(render(buildFn([{name: \"A\", opt: true}, {name: \"B\", opt: false}])));",
			"	}",
			"}"
		].join("\n"));

		final expected = run("node_modules/.bin/haxe", ["-cp", src, "--run", "Main"]);
		final built = compile(root + "/ok", src);
		require(built.code == 0, "valid dynamic record and nullable comprehension yield must build:\n" + built.output);
		final actual = run(root + "/ok/out/out.exe", []);
		require(actual == expected, "native output differs from upstream Haxe 4.3.7:\nexpected:\n" + expected + "\nactual:\n" + actual);

		final badSrc = root + "/bad/src";
		FileSystem.createDirectory(badSrc);
		File.saveContent(badSrc + "/Main.hx", [
			"typedef EntryPath = {var name:String;}",
			"enum Shape {SPath(p:EntryPath);}",
			"class Main {static function main() {var bad = 42; SPath(bad);}}"
		].join("\n"));
		final rejected = compile(root + "/bad", badSrc);
		require(rejected.code != 0, "Int operand for record enum payload must still be rejected:\n" + rejected.output);

		deleteRecursive(root);
		Sys.println("M14_STAGE3_ENUM_DYNAMIC_RECORD_AND_COMPREHENSION_YIELD:PASS");
	}

	static function compile(out:String, source:String):{code:Int, output:String} {
		final context = new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest(["--hxhx-no-run", "--hxhx-out", out + "/out", "-cp", source, "-main", "Main"], context);
		final text = context.output.events().map(event -> event.text).join("");
		context.close(code == 0);
		return {code: code, output: text};
	}

	static function run(command:String, arguments:Array<String>):String {
		final process = new sys.io.Process(command, arguments);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, command + " exited " + code + ": " + errors);
		return output;
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(path + "/" + entry);
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}
}
