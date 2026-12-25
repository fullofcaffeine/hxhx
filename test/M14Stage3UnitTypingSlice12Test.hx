import sys.FileSystem;
import sys.io.File;

/**
	TDD regressions for Stage3 typer slice 12 (haxe_ocaml-9sj5p.9):
	1. Left-to-right prefix generic argument context for callbacks (`combine(["x"], (s, acc) -> s + acc, "z")`)
	   and unqualified enum constructors (`same(val, Ready)`).
	2. Open local callback variables (`var fn = s -> s.toUpperCase(); arr.map(fn)`) and open
	   structural-requirement variables passed to typed parameters (`visit(node, walk)`).
	3. Generic methods declared on anonymous structure types (`{ function transform<T>(f:Int -> T):Array<T>; }`).
	4. Generic unification between `Class<Array<Unknown>>` and a generic class value scheme (`Array`).
	5. Abstract `@:to` conversion to structural types (including `Map` -> `KeyValueIterable`),
	   while rejecting plain abstracts without `to`/`@:to`.
	6. Parameterized `Dynamic<T>` structural compatibility for `from Dynamic<T>` abstracts
	   (`haxe.DynamicAccess<Int>` accepting `{ a: 1 }` and rejecting `{ a: "x" }`).
	7. Function-value calls with omitted trailing optional parameters and context-refined array
	   literals refreshing `TyCallArgumentBinding` during typed-body build.
	8. Inherited generic superclass method calls constraining unparameterized subclass allocations
	   (`new SubStore(); s.set(...); for (k => v in s)` and `haxe.ds.EnumValueMap`).
**/
class M14Stage3UnitTypingSlice12Test {
	static function typeMain(source:String, path:String = "Main.hx"):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: "."});
	}

	static function cleanupDir(dir:String):Void {
		if (!FileSystem.exists(dir))
			return;
		for (entry in FileSystem.readDirectory(dir)) {
			final full = dir + "/" + entry;
			if (FileSystem.isDirectory(full))
				cleanupDir(full);
			else
				FileSystem.deleteFile(full);
		}
		FileSystem.deleteDirectory(dir);
	}

	static function assertUpstreamMatches(source:String, expected:String, ?extraFiles:Map<String, String>):Void {
		final dir = ".tmp/slice12_upstream_" + Std.string(Std.random(1000000));
		FileSystem.createDirectory(dir);
		try {
			File.saveContent(dir + "/Main.hx", source);
			if (extraFiles != null)
				for (rel => content in extraFiles) {
					final full = dir + "/" + rel;
					final slash = full.lastIndexOf("/");
					if (slash > 0)
						FileSystem.createDirectory(full.substr(0, slash));
					File.saveContent(full, content);
				}
			final cmd = FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
			final process = new sys.io.Process(cmd, ["-cp", dir, "-main", "Main", "--interp"]);
			final stdout = process.stdout.readAll().toString();
			final stderr = process.stderr.readAll().toString();
			final code = process.exitCode();
			process.close();
			if (code != 0)
				throw "upstream Haxe 4.3.7 failed (exit=" + code + "): " + stderr;
			if (stdout != expected)
				throw "expected output differs from upstream Haxe 4.3.7:\nExpected: " + expected + "\nUpstream: " + stdout;
		} catch (error:haxe.Exception) {
			cleanupDir(dir);
			throw error;
		}
		cleanupDir(dir);
	}

	static function assertJsRuntime(source:String, expected:String, ?extraFiles:Map<String, String>):Void {
		assertUpstreamMatches(source, expected, extraFiles);
		if (extraFiles == null) {
			final program = M14Stage3RuntimeFixture.prepareProgram({source: source, path: "Main.hx", root: "."});
			JsRuntimeFixture.assertProgramRuntime(MacroStage.expandProgram(program, []), "Main", expected);
			return;
		}
		final dir = ".tmp/slice12_extra_" + Std.string(Std.random(1000000));
		FileSystem.createDirectory(dir);
		try {
			File.saveContent(dir + "/Main.hx", source);
			for (rel => content in extraFiles) {
				final full = dir + "/" + rel;
				final slash = full.lastIndexOf("/");
				if (slash > 0)
					FileSystem.createDirectory(full.substr(0, slash));
				File.saveContent(full, content);
			}
			final program = M14Stage3RuntimeFixture.prepareProgram({source: source, path: dir + "/Main.hx", root: dir});
			JsRuntimeFixture.assertProgramRuntime(MacroStage.expandProgram(program, []), "Main", expected);
		} catch (error:haxe.Exception) {
			cleanupDir(dir);
			throw error;
		}
		cleanupDir(dir);
	}

	static function assertRejected(label:String, source:String, expectedSubstrings:Array<String>):Void {
		try {
			typeMain(source);
		} catch (e:haxe.Exception) {
			for (expectedSubstring in expectedSubstrings)
				if (e.message.indexOf(expectedSubstring) >= 0)
					return;
			throw label + ": wrong error: " + e.message;
		}
		throw label + ": expected rejection containing one of " + expectedSubstrings.join(" | ");
	}

	static function testPrefixGenericArgumentContexts():Void {
		final extra = [
			"Flags.hx" => '
enum Signal {
	Idle;
	Active;
}
class Flags {
	public static function current():Signal return Active;
}
'
		];
		final source = '
class Main {
	static function combine<A, B>(items:Iterable<A>, step:(A, B) -> B, seed:B):B {
		var acc = seed;
		for (item in items)
			acc = step(item, acc);
		return acc;
	}

	static function same<T>(left:T, right:T):Bool {
		return left == right;
	}

	static function main() {
		final joined = combine(["p", "q"], function(s, acc) return s + acc, "0");
		final emptySeed = combine([], function(s:String, acc) return s + acc, "z");
		final nullSeed = combine([], function(s:String, acc) return s + acc, null);
		final folded = Lambda.fold(["m", "n"], function(s, acc) return s + acc, "k");
		final matched = same(Flags.current(), Active);
		Sys.println(joined + "|" + emptySeed + "|" + Std.string(nullSeed) + "|" + folded + "|" + matched);
	}
}
';
		assertJsRuntime(source, "qp0|z|null|nmk|true\n", extra);

		assertRejected("unannotated fold over empty array with string seed rejects", '
class Main {
	static function main() {
		Lambda.fold([], function(s, acc) return s + acc, "seed");
	}
}
', ["No compatible method signature", "should be"]);

		assertRejected("Void-returning closure with omitted input is rejected for Dynamic -> Dynamic", '
class Main {
	static function take(f:Dynamic -> Dynamic):Void {}
	static function main() {
		take(function(x) {});
	}
}
', ["Missing return", "No compatible method signature", "should be"]);

		assertRejected("generic Dynamic-return callback rejects Void-returning closure with omitted input", '
class Main {
	static function take<T>(it:Iterable<T>, f:T -> Dynamic):Void {}
	static function main() {
		take([], function(x) {});
	}
}
', [
			"Missing return",
			"No compatible method signature",
			"should be",
			"does not satisfy"
		]);

		final recursiveRefinedSource = '
class Main {
	static function wrap<T>(item:T, depth:Int) {
		if (depth <= 0)
			return [item];
		return wrap(item, depth - 1);
	}

	static function main() {
		final out = wrap("ok", 2);
		final nested:Array<Array<Int>> = wrap([], 1);
		Sys.println(out.join(",") + "|" + nested.length);
	}
}
';
		assertJsRuntime(recursiveRefinedSource, "ok|1\n");
	}

	static function testOpenLocalCallbacksAndStructuralVariables():Void {
		final source = '
typedef TreeNode = {
	var tag:String;
	var kids:Array<TreeNode>;
}

class TreeOps {
	public static function visit(node:TreeNode, fn:TreeNode -> Void):Void {
		for (child in node.kids)
			fn(child);
	}
	public static function mapNode(node:TreeNode, fn:TreeNode -> TreeNode):TreeNode {
		return fn(node);
	}
}

class Main {
	static function main() {
		final shout = function(s) return s.toUpperCase();
		final loud = ["hi", "ok"].map(shout);
		final none = [].map(shout);

		final seen = [];
		function walk(n) {
			seen.push(n.tag);
			TreeOps.visit(n, walk);
		}
		walk({tag: "root", kids: [{tag: "a", kids: []}, {tag: "b", kids: []}]});
		final fallback:TreeNode = {tag: "leaf", kids: []};
		function keepRoot(n) {
			return n.tag == "root" ? n : fallback;
		}
		final mapper = TreeOps.mapNode;
		final mapped = mapper({tag: "root", kids: []}, keepRoot);
		function popHead(items, ?tag:String) {
			final first:String = items.shift();
			return (tag == null ? "" : tag + ":") + first;
		}
		final head = popHead(["alpha", "beta"]);
		Sys.println(loud.join(",") + "|" + none.length + "|" + seen.join("-") + "|" + mapped.tag + "|" + head);
	}
}
';
		assertJsRuntime(source, "HI,OK|0|root-a-b|root|alpha\n");

		assertRejected("open local callback with missing method on receiver element rejects", '
class Main {
	static function main() {
		final broken = function(s) return s.noSuchMethod();
		["hi"].map(broken);
	}
}
',
			["No compatible method signature", "conflicts", "noSuchMethod", "has no field"]);

		assertRejected("open structural parameter with missing field on target rejects", '
typedef Item = { var id:Int; }
class Ops { public static function take(x:Item, fn:Item -> Void):Void fn(x); }
class Main {
	static function main() {
		function bad(v) {
			final _ = v.absentField;
			Ops.take(v, bad);
		}
		bad({id: 1});
	}
}
', ["No compatible method signature", "conflicts", "absentField", "has no field"]);
	}

	static function testGenericStructuralMethods():Void {
		final source = '
class Main {
	static function main() {
		final nums = ([3, 5] : {function map<T>(f:Int -> T):Array<T>;});
		final doubled = nums.map(function(x) return x * 2);
		final labels = nums.map(function(x) return "n" + x);
		final sum:Int = doubled[0] + doubled[1];
		final text:String = labels[0] + ":" + labels[1];
		Sys.println(sum + "|" + text);
	}
}
';
		assertJsRuntime(source, "16|n3:n5\n");

		assertRejected("generic structural method rejects mismatched callback return", '
class Main {
	static function main() {
		final nums = ([3] : {function map<T>(f:Int -> T):Array<T>;});
		final bad:Array<Int> = nums.map(function(x) return "s" + x);
	}
}
', ["should be", "compatible"]);
	}

	static function testGenericClassValueUnification():Void {
		final boxSource = '
class Box<T> {
	public var item:Null<T>;
	public function new(?item:T) this.item = item;
}

class Main {
	static function same<T>(a:T, b:T):Bool return a == b;
	static function pair<A, B>(a:A, b:B):B return b;

	static function main() {
		final emptyEq = same(Type.getClass(new Box()), Box);
		final typedEq = same(Type.getClass(new Box(1)), Box);
		final distinctCls = pair(Type.getClass([]), Box);
		final typedBoxCls:Class<Box<Int>> = distinctCls;
		Sys.println(emptyEq + "|" + typedEq + "|" + Type.getClassName(distinctCls) + "|" + Type.getClassName(typedBoxCls));
	}
}
';
		assertJsRuntime(boxSource, "true|true|Box|Box\n");

		final arraySource = '
class Main {
	static function same<T>(a:T, b:T):Bool return a == b;

	static function main() {
		final emptyEq = same(Type.getClass([]), Array);
		final typedEq = same(Type.getClass([1, 2]), Array);
		Sys.println(emptyEq + "|" + typedEq);
	}
}
';
		assertUpstreamMatches(arraySource, "true|true\n");
		typeMain(arraySource);

		assertRejected("generic class value unification rejects mismatched classes", '
class Main {
	static function same<T>(a:T, b:T):Bool return a == b;
	static function main() {
		same(Type.getClass([1]), String);
	}
}
', ["No compatible method signature", "should be"]);

		assertRejected("generic class value bound first rejects parameterized Class<Array<T>>", '
class Main {
	static function same<T>(a:T, b:T):Bool return a == b;
	static function main() {
		same(Array, Type.getClass([1]));
	}
}
', ["No compatible method signature", "should be"]);
	}

	static function testAbstractToStructuralAndDynamicAccess():Void {
		final source = '
class Holder {
	final name:String;
	public function new(name:String) this.name = name;
	public function label():String return name;
}

abstract HolderBox(Holder) {
	public function new(name:String) this = new Holder(name);
	@:to public function asHolder():Holder return this;
}

abstract NumWrap<T>(T) {
	public function new(value:T) this = value;
	@:to public static function toHolder<V:Float>(value:V):Holder return new Holder(Std.string(value));
}

class Main {
	static function main() {
		final box = new HolderBox("ok");
		final view:{function label():String;} = box;
		final numWrap = new NumWrap(7);
		final numHolder:Holder = numWrap;
		final numView:{function label():String;} = numWrap;
		Sys.println(view.label() + "|" + numHolder.label() + "|" + numView.label());
	}
}
';
		assertJsRuntime(source, "ok|7|7\n");

		assertRejected("non-parameterized static @:to widening from Int to Float rejects like upstream", '
class Tag {
	public final n:Float;
	public function new(n:Float) this.n = n;
	public function label():String return Std.string(n);
}
abstract IntWrap(Int) {
	public function new(v:Int) this = v;
	@:to public static function toTag(x:Float):Tag return new Tag(x);
}
class Main {
	static function take(t:Tag):Void {}
	static function main() {
		final w = new IntWrap(7);
		take(w);
	}
}
', ["No compatible method signature", "should be"]);

		assertRejected("non-parameterized static @:to widening from Int to Float rejects structural target", '
class Tag {
	public final n:Float;
	public function new(n:Float) this.n = n;
	public function label():String return Std.string(n);
}
abstract IntWrap(Int) {
	public function new(v:Int) this = v;
	@:to public static function toTag(x:Float):Tag return new Tag(x);
}
class Main {
	static function main() {
		final w = new IntWrap(7);
		final view:{function label():String;} = w;
	}
}
', ["class value does not satisfy its structural type", "should be"]);

		final mapAndDynamicAccessSource = '
class Main {
	static function main() {
		final pairs = [1 => "one", 2 => "two"];
		final kvi:KeyValueIterable<Int, String> = pairs;
		final vals = [for (kv in kvi.keyValueIterator()) kv.value];
		vals.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);

		var bag = new haxe.DynamicAccess();
		bag["first"] = 4;
		bag = {second: 9, third: 2};
		final total = bag["second"] + bag["third"];
		Sys.println(vals.join(",") + "|" + total);
	}
}
';
		assertUpstreamMatches(mapAndDynamicAccessSource, "one,two|11\n");
		typeMain(mapAndDynamicAccessSource);

		assertRejected("plain abstract without to/@:to cannot satisfy structural type", '
abstract PlainToken(Int) {
	public function new(v:Int) this = v;
	public function label():String return Std.string(this);
}
class Main {
	static function main() {
		final p = new PlainToken(1);
		final view:{function label():String;} = p;
	}
}
',
			["class value does not satisfy its structural type", "should be", "compatible"]);

		assertRejected("DynamicAccess<Int> rejects anonymous literal with String field", '
class Main {
	static function main() {
		var bag = new haxe.DynamicAccess();
		bag["first"] = 4;
		bag = {second: "bad"};
	}
}
', ["assignment conflicts", "should be", "compatible"]);
	}

	static function testOptionalCallbackConversionAndInheritedGenericReceiver():Void {
		final source = '
enum KeyTag {
	TagA;
	TagB(n:Int);
}

class BaseTable<K, V> {
	final ks:Array<K> = [];
	final vs:Array<V> = [];
	public function new() {}
	public function put(k:K, v:V):Void {
		ks.push(k);
		vs.push(v);
	}
	public function keyValueIterator():KeyValueIterator<K, V> {
		var idx = 0;
		return {
			hasNext: () -> idx < ks.length,
			next: () -> {
				final cur = idx++;
				return {key: ks[cur], value: vs[cur]};
			}
		};
	}
}

class SubTable<K, V> extends BaseTable<K, V> {
	public function new() super();
}

class Main {
	static function main() {
		final check = function(a:Array<Dynamic>, b:Array<Dynamic>, ?note:String) {
			return a.length * 10 + b.length;
		};
		final list = [for (i in 0...3) i];
		final score = check(list, [7, 8]);

		final sub = new SubTable();
		sub.put("k", 5);
		final entries = [for (k => v in sub) k + "=" + v];

		Sys.println(score + "|" + entries.join(","));
	}
}
';
		assertJsRuntime(source, "32|k=5\n");

		final enumMapSource = '
enum KeyTag {
	TagA;
	TagB(n:Int);
}

class Main {
	static function main() {
		final evm = new haxe.ds.EnumValueMap();
		evm.set(TagA, 11);
		final evmVals = [for (k => v in evm) v];
		Sys.println(evmVals.join(","));
	}
}
';
		assertUpstreamMatches(enumMapSource, "11\n");
		typeMain(enumMapSource);
	}

	public static function main():Void {
		testPrefixGenericArgumentContexts();
		testOpenLocalCallbacksAndStructuralVariables();
		testGenericStructuralMethods();
		testGenericClassValueUnification();
		testAbstractToStructuralAndDynamicAccess();
		testOptionalCallbackConversionAndInheritedGenericReceiver();
		Sys.println("STAGE3_UNIT_TYPING_SLICE12:PASS");
	}
}
