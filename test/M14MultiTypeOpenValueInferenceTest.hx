import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	Verifies that `@:multiType` selection (`Map<K, V>`), OCaml map calls, and local generic
	receiver inference allow unconstrained non-policy value types (`V`) to carry open parts
	(such as an unannotated helper returning `{pack:Array<String>, params:[], sub:null}` or
	`Map<Int, Unknown>`), while still strictly requiring the `@:multiType` key parameter (`K`)
	to be known.
**/
class M14MultiTypeOpenValueInferenceTest {
	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_multitype_open_value_" + Std.string(Date.now().getTime()));
		final src = root + "/src";
		FileSystem.createDirectory(src);
		File.saveContent(src + "/Main.hx", [
			"typedef TypePath = {var pack:Array<String>; var name:String; @:optional var params:Array<String>; @:optional var sub:Null<String>;}",
			"typedef Bag<T> = Array<T>;",
			"enum ComplexType {TPath(p:TypePath);}",
			"class Box<T:{name:String}> {",
			"	public var value:T;",
			"	public function new(value:T) this.value = value;",
			"}",
			"class Pockets<T> {",
			"	final contents:Map<String,T> = new Map();",
			"	public function new() {}",
			"	public function put(value:T):Void contents.set('front', value);",
			"	public function filled():Bool return contents.exists('front');",
			"}",
			"class Main {",
			"	static function makeRecord(arity:Int) return {pack: [\"p\"], name: \"T_\" + arity, params: [], sub: null};",
			"	static function asBag<T>(a:Array<T>):Bag<T> return a;",
			"	static function makeOpenBag() return asBag([]);",
			"	static function buildTuple(arity:Int):ComplexType {",
			"		var localMap = new Map();",
			"		if (!localMap.exists(arity)) localMap[arity] = makeRecord(arity);",
			"		var ct = localMap[arity];",
			"		ct.params = [\"P\" + arity];",
			"		return TPath(ct);",
			"	}",
			"	static function main() {",
			"		final bag = new Pockets<Int>();",
			"		Sys.println(bag.filled());",
			"		bag.put(3);",
			"		Sys.println(bag.filled());",
			"		var existsOnly = new Map();",
			"		Sys.println(existsOnly.exists(1));",
			"		var box = new Box(makeRecord(3));",
			"		Sys.println(box.value.name);",
			"		var bagMap = new Map();",
			"		bagMap[1] = makeOpenBag();",
			"		bagMap[1].push(\"item\");",
			"		Sys.println(bagMap[1].join(\",\"));",
			"		switch (buildTuple(2)) {",
			"			case TPath(p): Sys.println(p.name + \":\" + p.params.join(\",\"));",
			"		}",
			"	}",
			"}"
		].join("\n"));

		final expected = run("node_modules/.bin/haxe", ["-cp", src, "--run", "Main"]);
		final built = compile(root + "/out", src);
		require(built.code == 0, "generic and inferred Map values, bounded Box, and open Bag alias must build:\n" + built.output);
		final actual = run(root + "/out/out.exe", []);
		require(actual == expected, "native output differs from upstream:\nexpected:\n" + expected + "\nactual:\n" + actual);
		final emitted = File.getContent(root + "/out/Main.ml");
		require(emitted.indexOf("Haxe_ds_Map.toIntMap") >= 0, "localMap must select toIntMap");
		require(emitted.indexOf("HxMap.set_int") >= 0 && emitted.indexOf("HxMap.get_int") >= 0, "localMap must emit typed IntMap ops");

		// Confirm unknown-key Map is still rejected cleanly (K must remain known).
		final badSrc = root + "/bad_src";
		FileSystem.createDirectory(badSrc);
		File.saveContent(badSrc + "/Main.hx", "class Main { static function main() { var bad = new Map(); bad.clear(); } }\n");
		final badBuilt = compile(root + "/out_bad", badSrc);
		require(badBuilt.code != 0, "unknown-key Map must still be rejected cleanly");

		deleteRecursive(root);
		Sys.println("M14_MULTITYPE_OPEN_VALUE_INFERENCE:PASS");
	}

	static function compile(out:String, source:String):{code:Int, output:String} {
		final context = new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest(["--hxhx-no-run", "--hxhx-out", out, "-cp", source, "-main", "Main"], context);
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

	static function require(condition:Bool, message:String):Void
		if (!condition)
			throw message;

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(path + "/" + entry);
			FileSystem.deleteDirectory(path);
		} else
			FileSystem.deleteFile(path);
	}
}
