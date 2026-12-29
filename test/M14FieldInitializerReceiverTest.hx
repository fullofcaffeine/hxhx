/** Field initializers cannot read their future receiver, including through captured or implicit member access. */
class M14FieldInitializerReceiverTest {
	/** Observe argument effects independently of parameter use and mutate just one allocation. */
	static function allocations(modifier:String, nested:String):Void {
		final source = 'class Main {
			static var count:Int = 0;
			static function tick():Int return ++count;
			var cells = [pack(tick(),tick(),tick()), this.pack(tick(),tick(),tick())];
			$modifier function pack(left:Int,right:Int,unused:Int) return wrap(right*100+left*10+right);
			$nested function wrap(weight:Int) {var cell = {weight:weight}; return cell;}
			public function new() {}
			static function main() {
				var board = new Main();
				if (count != 6 || board.cells[0].weight != 212 || board.cells[1].weight != 545) throw "argument effects";
				board.cells[0].weight = 91;
				if (board.cells[1].weight != 545) throw "aliased records";
			}
		}';
		final typed = check(source);
		if (typed == null)
			throw "missing typed module";
		final bindings = new haxe.ds.StringMap<Bool>();
		var calls = 0;
		var records = 0;
		function inspect(value:TypedExpr):Void {
			switch value.getTag() {
				case ThisValue | SuperValue:
					throw "receiver escaped initializer";
				case Call:
					final method = value.getDeclaration();
					if (method == null || !method.getIsStatic() || method.getSignature().getName() != "tick")
						throw "unexpected call in initializer";
					calls++;
				case Temporary:
					final key = value.getLocalBindings()[0].getIdentity().getCanonicalKey();
					if (bindings.exists(key))
						throw "reused inline binding";
					bindings.set(key, true);
				case Anonymous:
					records++;
				case _:
			}
			for (child in value.getExpressions())
				inspect(child);
		}
		for (owner in typed.getTypedClasses())
			for (initializer in owner.getFieldInitializers())
				if (!initializer.getField().getIsStatic())
					inspect(initializer.getExpression());
		if (calls != 6 || records != 2 || !bindings.iterator().hasNext())
			throw "missing calls, records or fresh locals";
		JsRuntimeFixture.assertRuntime(typed, "Main", "");
	}

	/** Each case must agree with stock on both acceptance and the reason for rejection. */
	static function check(source:String, ?failure:String):Null<TypedModule> {
		final root = ".tmp/field-initializer-inline";
		sys.FileSystem.createDirectory(root);
		final path = root + "/Main.hx";
		sys.io.File.saveContent(path, source);
		final compiler = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		final stock = ObservedProcess.run(compiler == null ? "node_modules/.bin/haxe" : compiler, ["-cp", root, "-main", "Main", "--interp"]);
		if (failure == null ? !stock.succeeded() : stock.succeeded() || stock.stderr.indexOf(failure) < 0)
			throw "stock contract differs " + source + stock.stderr;
		final module = new ResolvedModule("Main", path, ParserStage.parse(source, path));
		try {
			final typed = TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
			typed.getBackendProjection();
			if (failure == null)
				return typed;
		} catch (error:haxe.Exception) {
			if (failure == null || error.message.indexOf(failure) < 0)
				throw error;
			return null;
		}
		throw "accepted invalid initializer " + source;
	}

	static function inlineCases():Void {
		final overloaded = check('class Main {
			overload extern inline function make(value:String):{weight:Int} return {weight:0};
			overload extern inline function make(value:Int):{weight:Int} return {weight:value};
			var cells = [make(2), make(5)];
			public function new() {}
			static function main() {
				var board = new Main();
				if (board.cells[0].weight != 2) throw "wrong body";
				board.cells[0].weight = 91;
				if (board.cells[1].weight != 5) throw "aliased records";
			}
		}');
		JsRuntimeFixture.assertRuntime(overloaded, "Main", "");
		// Typing the helper supplies the first evidence for record's omitted input before replay.
		final refined = check('class Main {
			var result:Int = pick(4);
			static function record(n):Void {}
			inline function pick(value:Int):Int {record(value); return value;}
			public function new() {}
			static function main() {if (new Main().result != 4) throw "wrong result";}
		}');
		JsRuntimeFixture.assertRuntime(refined, "Main", "");
		allocations("inline", "extern inline");
		allocations("extern inline", "inline");
		final head = "class Main {public function new(){} static function main(){new Main();} var basis:Int=8; ";
		final ordinary = "function plain(n:Int):Int return n; static function consume(m:Main):Int return 2; ";
		check(head + ordinary + "var result=plain(4);}", "variable initialization");
		check(head + ordinary + "var result=this.plain(4);}", "variable initialization");
		final child = "class Main extends Palette {public function new(){super();} static function main(){new Main();} ";
		check(head
			+ "overload extern inline function pick(n:String):Int return 0; "
			+ "overload extern inline function pick(n:Int):Int return basis; var result=pick(4);}",
			"variable initialization");
		check("extern class Palette {public function new(); @:overload(function(n:String):Int {}) public function pick(n:Int):Int;}"
			+ child
			+ "var result=pick(4);}",
			"variable initialization");
		check("class Palette {public function new(){} public function pick(n:Int):Int return n;}"
			+ child
			+ "override public inline function pick(n:Int):Int return n+1; var result=pick(4);}");
		for (modifier in ["inline", "extern inline"]) {
			final helper = modifier + " function pick(n:Int):Int return ";
			final init = head + ordinary + "var result=pick(4); ";
			check(init + helper + "{var basis=n;basis;};}");
			for (body in [
				"basis",
				"this.basis",
				"basis=n",
				"plain(n)",
				"consume(this)",
				"(function() return basis)()",
				"(function(other:Main) return other.basis)(this)",
				"pick(n)",
				"relay(n)"
			])
				check(init + helper + body + "; inline function relay(n:Int):Int return pick(n);}", "variable initialization");
			check(init + helper + "relay(n); inline function relay(n:Int):Int return basis;}", "variable initialization");
			check(head + "var saved=pick; " + helper + "n;}", "variable initialization");
			for (argument in ["basis", "this.basis", "consume(this)", "plain(1)"])
				check(head + ordinary + "var result=pick(" + argument + ");" + helper + "n;}", "variable initialization");
			check(head + "var result=pick(this); " + modifier + " function pick(other:Main):Int return other.basis;}", "variable initialization");
			final parent = "class Palette {public function new(){} public " + helper + "n;}";
			check(parent + child + "var result=super.pick(4);}");
			check(parent + child + "var result=pick(4);}");
			check("class Palette {public function new(){} var tone=7; public " + helper + "tone;}" + child + "var result=super.pick(4);}",
				"variable initialization");
			check(parent + child + "override public function pick(n:Int):Int return n+1;}", "cannot be overridden");
		}
		Sys.println("FIELD_INITIALIZER_RECEIVER:PASS inline");
	}

	static function main():Void {
		inlineCases();
		for (entry in [
			{name: "this", expression: "this.first", accepted: false},
			{name: "bare", expression: "first", accepted: false},
			{name: "method", expression: "read()", accepted: false},
			{name: "capture_this", expression: "(function(){return this.first;})()", accepted: false},
			{name: "static", expression: "shared", accepted: true},
			{name: "shadow", expression: "{var first=7;first;}", accepted: true},
			{name: "capture_local", expression: "{var first=7;(function(){return first;})();}", accepted: true},
			{name: "other_receiver", expression: "new Other().first", accepted: true}
		]) {
			final source = 'class Other{public var first:Int=7;public function new(){}}class Main{static var shared:Int=7;var first:Int=7;var result:Int='
				+ entry.expression
				+ ';function read():Int{return first;}public function new(){}static function main():Void{new Main();}}';
			check(source, entry.accepted ? null : "variable initialization");
			Sys.println("FIELD_INITIALIZER_RECEIVER:PASS " + entry.name);
		}
	}
}
