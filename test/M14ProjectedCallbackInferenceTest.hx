import hxhx.Stage1Compiler.Stage1Args;

/** A local field projection and each invocation of its result share one callback signature. */
class M14ProjectedCallbackInferenceTest {
	static final projection = "function fetch(box) return box.measure; ";
	static final read = "fetch({measure: function(tile) return tile.span})";
	static final first = 'var seed = $read({span: 17}); ';

	static function main():Void {
		final repeated = run(first + 'Sys.println(seed); Sys.println($read({span: 63}));', "17\n63\n");
		checkBindings(repeated);
		run('var count:Int = $read({span: 17}); Sys.println(count);', "17\n");
		final nested = 'fetch({measure: function(tile) return tile.size.span})({size: {span: 51}})';
		run('Sys.println($nested);', "51\n");
		run("function inside(pack) return pack.ops.measure; Sys.println(inside({ops: {measure: function(tile) return tile.span}})({span: 19}));", "19\n");
		run('var info:{?span:Int} = {span: 8}; Sys.println($read(info));', "8\n");
		run(first + 'var info:{?span:Int} = {}; Sys.println($read(info));', "undefined\n");
		run('var info:{?measure:({span:Int})->Int} = {measure: function(tile) return tile.span}; Sys.println(fetch(info)({span: 6}));', "6\n");
		final offset = "fetch({measure: function(tile, shift) return tile.span + shift})";
		run('Sys.println($offset({span: 17}, 5));', "22\n");
		final stored = "function scale(tile) return tile.span; var selected = fetch({measure: scale}); Sys.println(selected({span: 12})); ";
		run(stored + "Sys.println(scale({span: 49}));", "12\n49\n");
		run("var adjust = 1; function use(v) return fetch({measure: function(tile) return tile.span + adjust})(v); Sys.println(use({span: 35}));", "36\n");
		run("function wrap(op) return fetch({measure: op}); Sys.println(wrap(function(tile) return tile.span)({span: 39}));", "39\n");
		final size = "fetch({measure: function(parcel) return parcel.length})";
		final text = 'Sys.println($size("marble"));';
		final record = 'Sys.println($size({length: 21}));';
		run(text + record, "6\n21\n");
		run(record + text, "21\n6\n");
		run('var stored = $size; Sys.println(stored("ocean")); Sys.println(stored({length: 7}));', "5\n7\n");
		run(first + 'var item = {span:6, depth:5}; Sys.println($read(item));', "6\n");
		run(first + 'Sys.println(fetch({measure: tile -> tile.span})({span: 32}));', "32\n");
		for (callback in [
			"function(tile) { var d = tile.depth; return d; }",
			"function(tile) { var alias = tile; return alias.depth; }",
			"tile -> { tile.depth; }",
			"tile -> true ? tile.depth : tile.depth",
			"function(tile) return tile.depth + 1",
			"function(tile) { var bad = tile.depth; return tile.span; }"
		])
			reject(first + 'fetch({measure: $callback})({span: 8});', "Unknown field depth");
		for (value in ["42", "{amount: 42}", "[2]"])
			reject('var bad = fetch({measure: $value}); bad({span: 8});', "cannot be called");
		reject("(true ? fetch({measure: 42}) : fetch({measure: 42}))({span: 8});", "cannot be called");
		reject("({measure: 42}).measure({span: 8});", "cannot be called");
		reject("fetch({measure: {inner: 42}}).inner({span: 8});", "cannot be called");
		reject('var Token = "x"; Token();', "String cannot be called");
		reject("new Meter().value(2);", "cannot be called", "class Meter { public var value:Int = 4; public function new() {} }");
		reject("Meter.value(2);", "cannot be called", "class Meter { public static var value:Int = 4; }");
		final scale = "abstract Scale(Int) { public function new(v:Int) this = v; @:op(a()) public function invoke(v:Int):Int return this * v; }";
		type("var a:Int = fetch({measure: new Scale(3)})(7); var box = {measure:new Scale(3)}; var b:Int = box.measure(7);", scale);
		type("var p = {span: 1}; var next:Int = p.bump(); var n:Int = p.span.inc();",
			"class Ops { public static function bump(p:{span:Int}) return p.span + 1; public static function inc(i:Int) return i + 1; }", "using Main.Ops;");
		type("var p = {span: 1}; var result = untyped p.missing;");
		reject('$read({span: 39, depth: 4});');
		reject("fetch({measure: function(tile) return tile.span, extra: 1})({span: 17});");
		final write = "var f = fetch({measure: function(p) { var old = p.length; p.length = old; return old; }}); ";
		reject(write + 'f("marble");');
		reject(write + 'f({length: 3}); f("marble");');
		reject('var f = fetch({measure: function(p) { var q = p; q.length = q.length; return p.length; }}); f("tea");');
		run(write + "Sys.println(f({length: 3}));", "3\n");
		final computed = 'var f = fetch({measure: function(p) return p.length + 1}); Sys.println(f("marble")); ';
		run(computed + "Sys.println(f({length: 21}));", "7\n22\n");
		reject(computed + "f({length: false});", "Bool is not compatible with Int");
		final sum = "var f = fetch({measure: function(p) return p.b + p.a}); ";
		run(sum + "Sys.println(f(new Pair())); Sys.println(f({a: 5, b: 6}));", "4\n11\n",
			"class Pair { public var a:Int = 1; public var b:Int = 3; public function new() {} }");
		reject(sum + "f({a: 1, b: 2, c: 3});");
		reject(sum + "f({a: 1});", "missing object literal field b");
		run('var box = {measure: function(tile) return tile.span, extra: 1}; Sys.println(fetch(box)({span: 17})); Sys.println($read({span: 63}));', "17\n63\n");
		final rest = "fetch({measure: function(tile, ...shifts:Int) return tile.span})";
		final optional = "fetch({measure: function(?flag:Bool, tile) return tile.span})";
		run('Sys.println($rest({span: 17}, 1, 2)); Sys.println($rest({span: 19}));', "17\n19\n");
		run('Sys.println($optional({span: 17})); Sys.println($optional(true, {span: 21}));', "17\n21\n");
		run('Sys.println(fetch({measure: function(?flag:Bool, p) return p.length})("a"));', "1\n");
		reject('$rest({span: 17}, 1, false);', "Bool should be Int");
		reject('$optional(123, {span: 17});', "Int should be Null<Bool>");
		final count = "var f = fetch({measure: function(?opt, count:Int) return opt != null ? opt.flag : count}); ";
		run(count + "Sys.println(f(42));", "42\n");
		run(count + "Sys.println(f({flag: 9}, 42)); Sys.println(f(null, 42));", "9\n42\n");
		reject(count + "f({flag: 9});", "Not enough arguments");
		reject(count + "f(null);", "Not enough arguments");
		reject(count + "f({flag: 9, more: 2}, 42);", "should be Null<{var flag:Int;}>");
		final choice = "var f = fetch({measure: function(?opt, tile) return opt != null ? opt.flag : tile.span}); ";
		run(choice + "Sys.println(f({span: 17}));", "17\n");
		run(choice + "var item = {span: 17}; Sys.println(f(item)); Sys.println(f({flag: 9}, {span: 17}));", "17\n9\n");
		reject(choice + "f({other: 3});", "should be Null<{var flag:");
		reject(choice + "f({flag: 9}, {span: false});");
		final idOpt = "var f = fetch({measure: function(?flag:Bool, x) return x}); ";
		run(idOpt + "Sys.println(f(42));", "42\n");
		reject(idOpt + "f(true);", "Not enough arguments");
		final idRest = "var f = fetch({measure: function(x, ...rest:Int) return x}); ";
		run(idRest + "Sys.println(f(42, 1, 2));", "42\n");
		reject(idRest + 'f(42, 1, "two");', "String should be Int");
		final openRest = "var f = fetch({measure: function(tile, ...rest) return tile.span}); ";
		run(openRest + "Sys.println(f({span: 17}));", "17\n");
		run(openRest + "Sys.println(f({span: 17}, 1, 2));", "17\n");
		reject(openRest + 'f({span: 17}, 1, "two");');
		reject(openRest + 'f({span: 17}); f({span: 19}, "two"); f({span: 20}, 1);', "Int should be String");
		reject('$read();', "argument count differs");
		reject('$read({span: 1}, 2);', "argument count differs");
		reject(first + "fetch({measure: function(tile, k:Int) return tile.span})({span: 1}, 1);", "conflicts with its expected type");
		reject(first + '$rest({span: 1}, 1);', "conflicts with its expected type");
		reject('var v = fetch({measure: function(?tile) return tile.span})({span: 1}); $read({span: 2});', "is not compatible with");
		reject(text + '$size({length: false});', "Bool is not compatible with Int");
		reject(first + '$read({span: false});', "Bool is not compatible with Int");
		reject(first + 'fetch({measure: function(tile) return tile.depth})({span: 8});', "Unknown field depth");
		reject(first + 'fetch({measure: tile -> tile.depth})({span: 32});', "Unknown field depth");
		reject(first + 'fetch({measure: function(tile) return (tile).depth})({span: 8});', "Unknown field depth");
		reject('var seed = $nested; fetch({measure: function(tile) return tile.size.depth})({size:{span: 4}});', "Unknown field depth");
		reject(first + '$read({span: 39, depth: 4});');
		reject(first + 'fetch({measure: function(tile) return "even"})({span: 2});', "->String is not compatible with");
		reject(first + '$read({height: 33});');
		reject(first + 'fetch({})({span: 64});');
		reject(first + 'fetch({measure: 44})({span: 64});', "field measure: Int is not compatible");
		reject('fetch({measure: 42})({span: 8});', "Int cannot be called");
		reject('fetch({measure: {amount: 42}})({span: 8});', "cannot be called");
		reject('fetch({measure: [2]})({span: 8});', "cannot be called");
		reject('$offset({span: 17}, false);');
		reject('var seed = $offset({span: 33}, 9); $offset({span: 17}, false);');
		reject(stored + 'scale({span: false});', "Bool is not compatible with Int");
		reject('function wrap(op) return fetch({measure: op}); var a = wrap(function(u) return u.span)({span: 2}); wrap(function(u) return u.span)({span: "red"});',
			"String is not compatible with Int");
		Sys.println("PROJECTED_CALLBACK_INFERENCE:PASS");
	}

	static function type(body:String, declarations:String = "", directives:String = ""):TypedModule {
		final source = '$directives class Main { static function main():Void { $projection $body } } $declarations';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final index = TyperIndex.buildHeaders([module]);
		final defines = new haxe.ds.StringMap<String>();
		for (name in ["eval", "interp", "sys", "haxe4"])
			defines.set(name, "1");
		final std = switch Stage1Args.parse(["-main", "Main"], true) {
			case null: "";
			case args: haxe.io.Path.removeTrailingSlashes(Stage1Args.getStandardLibraryRoot(args));
		};
		if (std.length == 0)
			throw "cannot resolve the test standard library";
		final loader = new ModuleLoader([std + "/eval/_std", std], defines, index);
		loader.markResolvedAlready([module]);
		return TyperStage.typeResolvedModule(module, index, loader);
	}

	static function run(body:String, output:String, declarations:String = ""):TypedModule {
		final typed = type(body, declarations);
		JsRuntimeFixture.assertRuntime(typed, "Main", output);
		return typed;
	}

	static function reject(body:String, diagnostic:String = "captured callback argument conflicts with its inferred type", declarations:String = ""):Void {
		try {
			type(body, declarations);
		} catch (error:TyperError) {
			if (error.filePath != "Main.hx" || error.message.indexOf(diagnostic) < 0)
				throw error;
			return;
		}
		throw 'accepted incompatible projection $body';
	}

	/** Runtime success alone cannot prove the published argument and returned callable agree. */
	static function checkBindings(typed:TypedModule):Void {
		var projections = 0;
		var invocations = 0;
		function fieldKey(owner:TyType, name:String):String {
			return switch TyStructuralFieldRead.resolve(owner, name) {
				case null: throw 'missing field $name';
				case field: field.getSemanticKey();
			};
		}
		function inspect(node:TypedExpr):Void {
			switch node.getArgumentBinding() {
				case null:
				case binding:
					final signature = binding.getFunctionType();
					final result = switch signature.getFunctionReturn() {
						case null: throw "missing callback result";
						case type: type;
					};
					final input = signature.getFunctionArguments()[0];
					final actual = binding.getOperandTypes()[0];
					if (signature.hasUnknownComponent() || actual.hasUnknownComponent())
						throw "callback still has an open field";
					if (result.isFunction()) {
						if (fieldKey(input, "measure") != result.getSemanticKey()
							|| fieldKey(actual, "measure") != result.getSemanticKey())
							throw "projected callback differs from its argument";
						projections++;
					} else {
						if (result.getSemanticKey() != "primitive:Int" || fieldKey(input, "span") != "primitive:Int")
							throw "invocation did not constrain the projection";
						invocations++;
					}
			}
			for (child in node.getExpressions())
				inspect(child);
		}
		function inspectStatement(statement:TypedStmt):Void {
			for (node in statement.getExpressions())
				inspect(node);
			for (child in statement.getStatements())
				inspectStatement(child);
		}
		for (statement in typed.getTypedClasses()[0].getFunctions()[0].getBody().getStatements())
			inspectStatement(statement);
		if (projections != 2 || invocations != 2)
			throw 'missing callback bindings $projections / $invocations';
	}
}
