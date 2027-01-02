import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3SetupSupport;

/** An index in a callback body must be checked against each prospective input before the call binds it. */
class M14IndexedCallbackOverloadTest {
	static function type(source:String, target:String):TypedModule {
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final index = TyperIndex.buildHeaders([module]);
		final root = Stage1Args.getStandardLibraryRoot(Stage1Args.parse(["-main", "Main"], true) ?? throw "missing standard library");
		final paths = Stage3SetupSupport.projectClassPaths({
			explicitPaths: [],
			libraries: [],
			cwd: Sys.getCwd(),
			standardRoot: root,
			targetDefine: target
		});
		final loader = new ModuleLoader(paths, Stage3SetupSupport.buildDefinesMap([], target, target), index);
		loader.markResolvedAlready([module]);
		return TyperStage.typeResolvedModule(module, index, loader, true);
	}

	static function program(first:String, second:String, result:String, body:String):String {
		final alternative = second == "" ? "" : '@:overload(function(cb:($second->$result)):Int {})';
		return 'extern class Reader { $alternative public static function run(cb:($first->$result)):String; }'
			+ 'class Main { static function main() { var chosen = Reader.run($body); } }';
	}

	/** The two return types distinguish the declaration used even when the callback discards its value. */
	static function accepts(source:String, target:String, expected:String):Void {
		final typed = type(source, target);
		for (owner in typed.getTypedClasses())
			for (fn in owner.getFunctions())
				for (local in fn.getEnvironment().getLocals())
					if (local.getName() == "chosen") {
						if (local.getType().getDisplay() != expected)
							throw 'wrong overload on $target: $source';
						return;
					}
		throw "missing inferred call result";
	}

	static function rejects(source:String, target:String, reason:String):Void {
		try {
			type(source, target);
		} catch (error:TyperError) {
			if (error.message.indexOf(reason) < 0)
				throw error;
			return;
		}
		throw 'accepted on $target: $source';
	}

	/** Array.from supplies each numeric cell to the callback. Only the selected abstract has a keyed getter. */
	static function runtime():Void {
		final source = 'abstract Cell(Int) { @:arrayAccess public function read(label:String):Int return this + label.length; }'
			+ '@:native("Array") extern class Batch { @:overload(function(items:Array<Int>, visit:Cell->Int):Array<Int> {})'
			+ 'public static function from(items:Array<Int>, visit:String->Int):Array<Int>; }'
			+ '@:native("console") extern class Console { public static function log(n:Int):Void; }'
			+ 'class Main { static function main() { var offset = 2; var totals = Batch.from([6, 15], cell -> cell["west"] + offset);'
			+ 'Console.log(totals[0]); Console.log(totals[1]); } }';
		#if !js
		JsRuntimeFixture.assertRuntime(type(source, "js"), "Main", "12\n21\n");
		#else
		type(source, "js").getBackendProjection();
		#end
	}

	/** A metadata signature selects the callback type. The original method still owns the only executable body. */
	static function implemented():Void {
		final method = '@:overload(function(visit:Label->Void):Void {}) static function send(visit:String->Void) { visit("north"); }';
		final source = 'abstract Label(String) { @:op([]) public function read(key:String):Int return this == "north" && key == "sky" ? 8 : -1; }'
			+ '@:native("console") extern class Console { public static function log(n:Int):Void; }'
			+
			'class Main { $method static function main() { var count = 0; send(entry -> { var n = entry["sky"]; count++; Console.log(n); }); Console.log(count); } }';
		final typed = type(source, "js");
		final program = new MacroExpandedProgram([typed], false);
		final entries = [
			for (owner in typed.getTypedClasses())
				for (fn in owner.getFunctions())
					if (fn.getDeclaration().getSignature().getName() == "main")
						fn
		];
		final reachable = TypedFeatureMemberClosure.retain({
			program: program,
			classes: [],
			functions: entries,
			fields: []
		});
		final bodies = [
			for (fn in reachable.functions)
				if (fn.getDeclaration().getSignature().getName() == "send") fn
		];
		if (bodies.length != 1 || !bodies[0].getDeclaration().getHasBody())
			throw "selected signature lost its primary body";
		#if !js
		JsRuntimeFixture.assertProgramRuntime(new TypedEmissionRetention({reachable: reachable, mode: "full"}).apply(program), "Main", "8\n1\n");
		#else
		typed.getBackendProjection();
		#end
		// A different input representation would require an adapter the call does not have.
		final incompatible = 'abstract Label(Int) { @:op([]) public function read(key:String):Int return this; }'
			+ 'class Main { $method static function main() send(entry -> entry["sky"]); }';
		try {
			type(incompatible, "js");
		} catch (error:String) {
			if (error.indexOf("implementation routing") >= 0)
				return;
			throw error;
		}
		throw "incompatible callback reached the primary body";
	}

	static function main():Void {
		final dictionary = "haxe.DynamicAccess<String>";
		final numbers = "haxe.DynamicAccess<Int>";
		final table = "Map<String,Int>";
		final array = "Array<Int>";
		for (target in ["eval", "js", "cpp", "hl"]) {
			type('class Main { @:overload(function(f:$dictionary->Void):Void {}) static function publish(f:String->Void) { f("abc"); }'
				+ 'static function main() { publish(item -> { var text = item["caption"]; }); } }',
				target);
			for (reverse in [false, true]) {
				final chosen = reverse ? "String" : "Int";
				final first = reverse ? dictionary : "String";
				final second = reverse ? "String" : dictionary;
				accepts(program(first, second, "Void", 'row -> row["label"]'), target, chosen);
				accepts(program(first, second, "String", 'function(row) return row["label"]'), target, chosen);
				accepts(program(first, second, "Void", 'function(row) { row["label"] = "ink"; }'), target, chosen);
				for (keyed in [numbers, table]) {
					final a = reverse ? keyed : array;
					final b = reverse ? array : keyed;
					accepts(program(a, b, "Int", 'row -> row["total"]'), target, chosen);
					accepts(program(a, b, "Int", 'row -> row["total"] = 8'), target, chosen);
					final numeric = program(a, b, "Void", "row -> row[0]");
					if (reverse)
						rejects(numeric, target, "No compatible declared indexed getter");
					else
						accepts(numeric, target, "String");
				}
			}
			rejects(program("String", "", "Void", 'row -> row["label"]'), target, "String should be Int for an array index");
			rejects(program("String", array, "Void", 'row -> row["label"]'), target, "No compatible method signature");
			rejects(program(array, numbers, "Void", 'row -> row["label"] = false'), target, "No compatible declared indexed setter");
			rejects(program(array, numbers, "Bool", 'row -> row["label"]'), target, "No compatible method signature");
			accepts(program(table, numbers, "Void", 'row -> row["label"]'), target, "String");
			rejects('extern class Reader { overload static function run(cb:($table->Void)):Int; overload static function run(cb:($numbers->Void)):Int; }'
				+ 'class Main { static function main() Reader.run(row -> row["label"]); }',
				target, "Ambiguous overload");
		}
		runtime();
		implemented();
		Sys.println("INDEXED_CALLBACK_OVERLOAD:PASS");
	}
}
