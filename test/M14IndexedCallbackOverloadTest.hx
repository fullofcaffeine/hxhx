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
							throw 'expected $expected, got ${local.getType().getDisplay()} on $target: $source';
						return;
					}
		throw "missing inferred call result";
	}

	static function rejects(source:String, target:String, reason:String):Void {
		try {
			type(source, target);
		} catch (error:TyperError) {
			if (reason == "implementation routing" || error.message.indexOf(reason) < 0)
				throw error;
			return;
		} catch (error:String) {
			if (reason != "implementation routing" || error.indexOf(reason) < 0)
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
			'class Main { $method @:keep static function main() { var count = 0; send(entry -> { var n = entry["sky"]; count++; Console.log(n); }); Console.log(count); } }';
		final typed = type(source, "js");
		final program = new MacroExpandedProgram([typed], false);
		final reachable = TypedFeatureMemberClosure.retain(TypedFeatureRoots.explicit(program));
		final bodies = reachable.functions.filter(fn -> fn.getDeclaration().getSignature().getName() == "send");
		if (bodies.length != 1 || !bodies[0].getDeclaration().getHasBody())
			throw "selected signature lost its primary body";
		#if !js
		JsRuntimeFixture.assertProgramRuntime(new TypedEmissionRetention({reachable: reachable, mode: "full"}).apply(program), "Main", "8\n1\n");
		#else
		typed.getBackendProjection();
		#end
		for (input in ["String->Void", "Dynamic"]) {
			final instance = 'abstract Label(String) { @:op([]) public function read(k:String):Int return this.length + k.length; }'
				+ '@:native("console") extern class Console { public static function log(n:Int):Void; }'
				+ 'class Main { public function new() {} @:overload(function(f:Label->Void):Void {}) function send(f:$input):Void { f("north"); }'
				+ 'static function main() new Main().send(e -> { var n = e["sky"]; Console.log(n); }); }';
			type(instance, "eval");
			#if !js
			JsRuntimeFixture.assertRuntime(type(instance, "js"), "Main", "8\n");
			#end
		}
		// A different input representation would require an adapter the call does not have.
		final incompatible = 'abstract Label(Int) { @:op([]) public function read(key:String):Int return this; }'
			+ 'class Main { $method static function main() send(entry -> entry["sky"]); }';
		rejects(incompatible, "js", "implementation routing");
	}

	static function alternatives(target:String, dict:String):Void {
		final call = 'class Main { static function main() { var chosen = Reader.load(row -> row["label"]); } }';
		for (arg in ["url:String", "cb:String->Void, ...more:Int", "cb:String->Void, ?limit:Int"])
			accepts('extern class Reader { @:overload(function(cb:$dict->Void):Int {}) public static function load($arg):String; }' + call, target, "Int");
		accepts('extern class Reader { @:overload(function(cb:String->Void):Bool {}) @:overload(function(cb:$dict->Void, ...more:Int):Int {})'
			+ 'public static function load(url:String):String; }'
			+ call,
			target, "Int");
		accepts('extern class Reader { @:overload(function<R>(cb:$dict->R):R {}) public static function load<R>(cb:String->R):R; }' + call, target,
			"Null<String>");
		final generic = "haxe.DynamicAccess<T>";
		accepts('extern class Reader<T> { @:overload(function(cb:$generic->Void):Int {}) public function run(cb:Array<T>->Void):String; }'
			+ 'class Main { static function test<T>(r:Reader<T>) { var chosen = r.run(row -> row["label"]); } }',
			target, "Int");
		accepts('extern class Reader { @:overload(function<T>(seed:$generic, cb:$generic->Void):Int {})'
			+ 'public static function run<T>(seed:$generic, cb:Array<T>->Void):String; }'
			+ 'class Main { static function test(s:$dict) { var chosen = Reader.run(s, row -> row["label"]); } }',
			target, "Int");
	}

	static function main():Void {
		final dictionary = "haxe.DynamicAccess<String>";
		final numbers = "haxe.DynamicAccess<Int>";
		final table = "Map<String,Int>";
		final array = "Array<Int>";
		for (target in ["eval", "js", "cpp", "hl"]) {
			accepts("class Main { static function sample<Items:Array<Int>>(items:Items) { var chosen = items[1]; } }", target, "Int");
			for (parameter in ["String->Void", "Dynamic"])
				type('class Main { @:overload(function(f:$dictionary->Void):Void {}) static function publish(f:$parameter) { f("abc"); }'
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
			rejects(program("String", "", "Void", 'row -> row["label"]'), target, "Array access is not allowed on String");
			rejects(program(array, "", "Void", 'row -> row["label"]'), target, "String should be Int");
			rejects('class Main { static function main() { var o = {id:1}; o["label"]; } }', target, "Array access is not allowed on { id : Int }");
			rejects('class Main { static function test<T>(o:T) o["label"]; }', target, "Array access is not allowed on T");
			for (input in ["Int", "Bool", "Float", "{id:Int}", "Choice", "(Int->Bool)"])
				accepts('enum Choice { One; }' + program(input, dictionary, "Void", 'row -> row["label"]'), target, "Int");
			alternatives(target, dictionary);
			accepts(program(dictionary, array, "Void", "function(row) row[0]"), target, "Int");
			for (body in ["function(row) { row[0]; }", "function(row) return row[0]"])
				rejects(program(dictionary, array, "Void", body), target, "No compatible declared indexed getter");
			if (target == "cpp" || target == "hl")
				for (input in ["Int", "Bool"])
					rejects('class Main { @:overload(function(f:$dictionary->Void):Void {}) static function send(f:$input->Void):Void {}'
						+ 'static function main() send(e -> e["sky"]); }',
						target, "implementation routing");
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
