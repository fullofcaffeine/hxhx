import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/** Verifies usage-driven refinement of unannotated generic-container fields (`new Map()`, `[]`) against upstream Haxe 4.3.7. **/
class M14OpenNominalFieldRefinementTest {
	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_open_nominal_field_" + Std.string(Date.now().getTime()));
		final src = root + "/src";
		FileSystem.createDirectory(src);
		File.saveContent(src + "/Main.hx", [
			"typedef TypePath = {var pack:Array<String>; var name:String; @:optional var params:Array<String>; @:optional var sub:Null<String>;}",
			"enum ComplexType {TPath(p:TypePath);}",
			"class Main {",
			"	static var tupleMap = new Map();",
			"	static var items = [];",
			"	static var named = new Map();",
			"	static var rows = new Map();",
			"	static function readRow(key:Int):String {",
			"		if (!rows.exists(key)) rows[key] = freshRow(key);",
			"		final row = rows[key];",
			"		row.counts = [key + 2];",
			"		return describe(row);",
			"	}",
			// The later helper has no result hint. Its empty array needs a type from the caller.
			"	static function freshRow(key:Int) return {label: \"row\" + key, counts: [], marker: null};",
			"	static function describe(row:{label:String, counts:Array<Int>, marker:Null<String>}):String",
			"		return row.label + \"=\" + row.counts[0];",
			"	static function makeRecord(arity:Int):TypePath return {pack: [\"p\"], name: \"T_\" + arity, params: [], sub: null};",
			"	static function buildTuple(arity:Int):ComplexType {",
			"		if (!tupleMap.exists(arity)) tupleMap[arity] = makeRecord(arity);",
			"		var ct = tupleMap[arity];",
			"		ct.params = [\"P\" + arity];",
			"		return TPath(ct);",
			"	}",
			"	static function main() {",
			"		Sys.println(readRow(7));",
			"		items.push(\"first\");",
			"		items[0] = \"updated\";",
			"		var typedNamed:Map<String, Int> = named;",
			"		typedNamed[\"k\"] = 7;",
			"		Sys.println(items[0] + \":\" + named[\"k\"]);",
			"		for (res in [buildTuple(2), buildTuple(2)]) switch (res) {",
			"			case TPath(p): Sys.println(p.name + \":\" + p.params.join(\",\"));",
			"		}",
			"	}",
			"}"
		].join("\n"));

		final expected = run("node_modules/.bin/haxe", ["-cp", src, "--run", "Main"]);
		final built = compile(root + "/out", src);
		require(built.code == 0, "open-nominal field refinement fixture must build:\n" + built.output);
		final actual = run(root + "/out/out.exe", []);
		require(actual == expected, "native output differs from upstream:\nexpected:\n" + expected + "\nactual:\n" + actual);
		final emitted = File.getContent(root + "/out/Main.ml");
		require(emitted.indexOf("Haxe_ds_Map.toIntMap") >= 0, "tupleMap initializer must select toIntMap");
		require(emitted.indexOf("HxMap.set_int") >= 0
			&& emitted.indexOf("HxMap.get_int") >= 0, "tupleMap accesses must emit typed IntMap ops");
		final arrId = new TyNominalTypeId("Array");
		final openArr = TyType.nominal(arrId, [TyType.unknown()]);
		final strArr = TyType.nominal(arrId, [TyType.fromHintText("String")]);
		function merge(a:TyType, b:TyType):Null<TyType>
			return @:privateAccess TyFieldInitializerTypes.mergeOpenSlot(a, b, null, 0);
		require(merge(openArr, TyType.nominal(arrId, [TyType.nullable(TyType.unknown())])) == null, "Null<Unknown> must not poison Array<Unknown>");
		require(merge(openArr, TyType.nominal(arrId, [TyType.unresolved("Missing", [])])) == null, "unresolved type must not poison Array<Unknown>");
		final refinedAfter = merge(openArr, strArr);
		require(refinedAfter != null && refinedAfter.getSemanticKey() == strArr.getSemanticKey(), "String must refine Array<Unknown>");
		final mergedNullable = merge(TyType.nullable(openArr), strArr);
		require(mergedNullable != null && mergedNullable.isNullable() && !mergedNullable.hasUnknownComponent(), "nullable open slot must merge");
		deleteRecursive(root);
		Sys.println("M14_OPEN_NOMINAL_FIELD_REFINEMENT:PASS");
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
