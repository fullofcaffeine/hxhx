import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.io.File;

/**
	A bound check unifies an open (unknown) part of a supplied type with the bound, as upstream
	Haxe 4.3.7 does (haxe_ocaml-rhbp9). Fixture: `test/fixtures/constraint_open_parts`.

	hxhx rejected any bound check where a type still had an open part:
	- `Std.downcast([1, 2, 3], Array)` (`downcast<T:{}, S:T>`) supplies `Array<Unknown>` from the
	  class value `Array` for the bound `Array<Int>`; the open part now reads as `Int`. A nested
	  Dynamic reads the same way, as Haxe unifies `Array<Dynamic>` with `Array<Int>`. With a Dynamic
	  source, the bound `T` is `Array<Unknown>` too, and the two open parts unify. The call's result
	  reads its open parts from the bound as well, so `x` is `Array<Int>` (`same(val, x)`, `x[0] + 1`).
	- `each<T, I:Iterator<T>>(0...3, function(x) return x)`: T is reached only through the
	  lambda's untyped parameter, so it now closes from I's bound (`IntIterator` gives Int), in
	  the check and in the call's parameter and result types.
	- `Type.enumEq(Bad(123), Bad(123))` on a GADT-style constructor supplies `BadGadt<Unknown>`;
	  an open part that the bound does not name reads as Dynamic, so it satisfies `EnumValue`.

	- `Main`: hxhx must type it, and the js-native build must print what upstream prints. Its
	  `each` has no loop body: a loop over the bounded parameter fails the js-native emit on main
	  too (haxe_ocaml-zf8x9).
	- `Wrong`: `Std.downcast([1, 2, 3], haxe.ds.StringMap)` still fails, as upstream reports.
**/
class M14ConstraintOpenPartsTest {
	static inline final ROOT = "test/fixtures/constraint_open_parts";

	static function main():Void {
		resultReceiver();
		recursiveReceiver();
		iteratorReceiver();
		final expected = run("node_modules/.bin/haxe", ["-cp", ROOT, "-main", "Main", "--interp"]);
		require(expected == File.getContent(ROOT + "/expected.stdout"), "the fixture's expected.stdout no longer matches upstream Haxe:\n" + expected);
		requireUpstreamError("Wrong", "Constraint check failure for downcast.S");

		typeModule("Main");
		try {
			typeModule("Wrong");
			throw "Wrong was accepted; upstream rejects it";
		} catch (error:TyperError) {
			final text = error.toString();
			require(text.indexOf("Wrong.hx:4:") >= 0 && text.indexOf("Constraint check failure for downcast.S") >= 0,
				"Wrong was rejected with another error: " + text);
		}

		final out = ".tmp/m14-constraint-open-parts";
		compile([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			out + "/js",
			"-cp",
			ROOT,
			"-main",
			"Main",
			"--js",
			out + "/js/out.js"
		]);
		require(run("node", [out + "/js/out.js"]) == expected, "js-native output differs from upstream");
		Sys.println("M14_CONSTRAINT_OPEN_PARTS:PASS");
	}

	/** A result-only method parameter defaults to its bound on the actual receiver. */
	static function resultReceiver():Void {
		function check(first:String):Void {
			final typed = typeModule("Main", 'class Rack<Product> {
				public function new() {}
				public function empty<Made:Product>():Made return null;
				public function fill<Made:Array<Product>>(xs:Made):Made return xs;
			}
			class Cup { public function new() {} }
			class Main {
				static function together<P>(first:P, second:P) {}
				static function main() {
					var source = new Rack<Cup>();
					var piece = source.empty();
					var cups = new Rack<Cup>().fill([]);
					together($first, piece);
				}
			}');
			final types = [
				for (cls in typed.getTypedClasses())
					for (fn in cls.getFunctions())
						for (local in fn.getEnvironment().getLocals())
							if (local.getName() == "cups")
								local.getType().getDisplay()
			];
			require(types.join(",") == "Array<Main.Cup>", "empty array kept the receiver binder " + types);
		}
		check("new Cup()");
		try {
			check("false");
			throw "receiver bound was lost";
		} catch (error:TyperError) {
			require(error.getMessage().indexOf("together") >= 0, error.toString());
		}
	}

	/** Recursive field checks must terminate even when the payload gives no concrete evidence. */
	static function recursiveReceiver():Void {
		final source = 'typedef Link<T> = { var value:T; var next:Link<T>; }
			class Chain {
				public var value:Dynamic;
				public var next:Chain;
				public function new() { value = null; next = this; }
			}
			class Holder<T> {
				public function new() {}
				public function read(link:Link<T>):T return link.value;
				public function accept(v:T) {}
			}
			class PairSpool<A,B> {
				public function new() {}
				public function pin(first:A) {}
				public function read(pair:{first:A, second:B}):B return pair.second;
			}
			class Main { static function main() {
				var holder = new Holder();
				var result = holder.read(new Chain());
				holder.accept(3);
				var node:Link<Dynamic> = {value:null, next:null};
				var other = new Holder();
				var payload = other.read(node);
				other.accept(7);
				var pair = new PairSpool();
				pair.pin(5);
				var fields = {first:null, second:7};
				var n:Int = pair.read(fields);
			} }';
		final typed = typeModule("Main", source);
		final seen = new Array<String>();
		for (cls in typed.getTypedClasses())
			for (fn in cls.getFunctions())
				for (local in fn.getEnvironment().getLocals())
					if (["result", "payload"].indexOf(local.getName()) >= 0)
						seen.push(local.getType().getDisplay());
		require(seen.join(",") == "Int,Int", "recursive payload lost its later Int constraint");
	}

	/** A method bound can close the receiver through a structural member of a nominal iterator. */
	static function iteratorReceiver():Void {
		final spool = 'class Incomplete { public function new() {} public function next():Int return 7; }
		class Spool<A> {
			public function new() {}
			public function pull<C:Iterator<A>>(data:C, edit:A->A):A return edit(data.next());
			public function direct(data:Iterator<A>, edit:A->A):A return edit(data.next());
			public function fallback<C:Iterator<A>>(data:C, make:()->A):A return data.hasNext() ? data.next() : make();
			public function accept(v:A):A return v;
		}';
		function check(body:String, ?failure:String, element:String = "Int"):Void {
			final source = spool + 'class Main { static function main() { $body } }';
			final typed = try {
				typeModule("Main", source);
			} catch (error:TyperError) {
				if (failure == null || error.getMessage().indexOf(failure) < 0)
					throw error;
				return;
			}
			require(failure == null, "accepted invalid receiver call " + body);
			final seen = new Array<String>();
			var callbacks = 0;
			for (cls in typed.getTypedClasses())
				for (fn in cls.getFunctions()) {
					for (local in fn.getEnvironment().getLocals())
						if (local.getName() == "items" && local.getType().getDisplay().indexOf("Array<") == 0)
							require(local.getType().getDisplay() == "Array<Int>", "unlinked iterator in " + body);
						else if (local.getName() == "spool" || local.getName() == "result")
							seen.push(local.getName() + "=" + local.getType().getDisplay());
					for (statement in fn.getBody().getStatements())
						if (statement.getNames().indexOf("result") >= 0) {
							final call = statement.getExpressions()[0];
							final callback = call.getNamedArguments().getArguments().getExpectedArguments()[1];
							callbacks++;
							require(callback.getFunctionArguments().length == (body.indexOf("fallback(") < 0 ? 1 : 0), "wrong callback arity");
							require(callback.getFunctionReturn().getDisplay() == element, "wrong callback result for " + body);
							for (input in callback.getFunctionArguments())
								require(input.getDisplay() == element, "wrong callback input for " + body);
						}
				}
			require(callbacks == 1
				&& seen.join(",") == 'spool=Main.Spool<$element>,result=$element', body + " inferred " + seen.join(","));
		}
		final open = "var spool = new Spool();";
		final fixed = "var spool = new Spool<Int>();";
		final pull = "var result = spool.pull(13...17, k -> k);";
		check(open + pull);
		check(open + "var result = spool.direct(13...17, k -> k);");
		check(fixed + pull);
		check(open + "var items:Iterator<Int> = [61].iterator(); var result = spool.pull(items, k -> k);");
		check(open + "var items:Iterator<Int> = [61].iterator(); var result = spool.direct(items, k -> k);");
		check(open + 'var result = spool.pull(["ink"].iterator(), k -> k);', null, "String");
		check(open + "var result = spool.fallback(13...17, () -> 1);");
		check("var spool = new Spool<String>();" + pull, "Constraint check failure for pull.C");
		check(fixed + 'spool.pull(["ink"].iterator(), k -> k);', "Constraint check failure for pull.C");
		check(open + 'spool.pull(13...17, k -> "no");', "Constraint check failure for pull.C");
		check(open + 'spool.fallback(13...17, () -> "no");', "Constraint check failure for fallback.C");
		check(open + 'spool.pull(new Incomplete(), k -> k);', "Constraint check failure for pull.C");
		check(open + 'spool.direct(new Incomplete(), k -> k);', "member call conflicts with generic constructor constraints");
		check(open + pull + 'spool.accept("twine");', "member call conflicts with generic constructor constraints");
		for (method in ["direct", "pull"]) {
			function call(data:String):String
				return 'var result = spool.$method($data, k -> k); spool.accept(1);';
			final empty = open + call("[].iterator()");
			final items = open + "var items = [];" + call("items.iterator()");
			final record = open + "var x; var record = {hasNext: () -> true, next: () -> x, extra: 1};" + call("record");
			check(empty);
			check(items + "items.push(5);");
			check(open + 'var items = []; var result = spool.$method(items.iterator(), k -> 1);');
			check(record + "x = 5;");
			check(empty + 'spool.accept("no");', "member call conflicts");
			check(items + 'items.push("no");', "member call conflicts");
			check(record + 'x = "no";', "conflict");
		}
	}

	static function typeModule(name:String, ?source:String):TypedModule {
		final std = stdRoot();
		final defines = new haxe.ds.StringMap<String>();
		for (define in ["eval", "interp", "sys", "haxe4"])
			defines.set(define, "1");
		final path = ROOT + "/" + name + ".hx";
		final text = source == null ? File.getContent(path) : source;
		final module = new ResolvedModule(name, path, ParserStage.parse(HxConditionalCompilation.filterSource(text, defines), path));
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader([ROOT, std + "/eval/_std", std], defines, index);
		loader.markResolvedAlready([module]);
		return TyperStage.typeResolvedModule(module, index, loader, true);
	}

	static function requireUpstreamError(name:String, error:String):Void {
		final process = new sys.io.Process("node_modules/.bin/haxe", ["-cp", ROOT, "-main", name, "--interp"]);
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code != 0 && stderr.indexOf(error) >= 0, "upstream no longer rejects " + name + " with `" + error + "`:\n" + stderr);
	}

	static function compile(arguments:Array<String>):Void {
		final request = CompilationRequestContext.server(1);
		final code = Stage3Compiler.runRequest(arguments, request);
		final output = new StringBuf();
		for (event in request.output.events())
			output.add(event.text);
		request.close(code == 0);
		require(code == 0, "hxhx compile failed (" + arguments.join(" ") + "):\n" + output.toString());
	}

	static function run(command:String, arguments:Array<String>):String {
		final process = new sys.io.Process(command, arguments);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, command + " exited " + code + ": " + stderr);
		return stdout;
	}

	/** CI installs the pinned compiler through Lix; developers may set HAXE_STD_PATH. */
	static function stdRoot():String {
		final configured = Sys.getEnv("HAXE_STD_PATH");
		if (configured != null && configured != "" && sys.FileSystem.isDirectory(configured))
			return haxe.io.Path.removeTrailingSlashes(configured);
		final lixManaged = haxe.io.Path.join([Sys.getEnv("HOME"), "haxe", "versions", "4.3.7", "std"]);
		if (sys.FileSystem.isDirectory(lixManaged))
			return lixManaged;
		throw "Could not locate the Haxe 4.3.7 standard library. Set HAXE_STD_PATH or install that version through Lix.";
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
