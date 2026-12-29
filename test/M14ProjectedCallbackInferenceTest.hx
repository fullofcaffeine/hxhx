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

	static function type(body:String):TypedModule {
		final source = 'class Main { static function main():Void { $projection $body } }';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final index = TyperIndex.buildHeaders([module]);
		final defines = new haxe.ds.StringMap<String>();
		for (name in ["eval", "interp", "sys", "haxe4"])
			defines.set(name, "1");
		final args = Stage1Args.parse(["-main", "Main"], true);
		if (args == null)
			throw "cannot resolve the test standard library";
		final std = haxe.io.Path.removeTrailingSlashes(Stage1Args.getStandardLibraryRoot(args));
		final loader = new ModuleLoader([std + "/eval/_std", std], defines, index);
		loader.markResolvedAlready([module]);
		return TyperStage.typeResolvedModule(module, index, loader);
	}

	static function run(body:String, output:String):TypedModule {
		final typed = type(body);
		JsRuntimeFixture.assertRuntime(typed, "Main", output);
		return typed;
	}

	static function reject(body:String, diagnostic:String = "captured callback argument conflicts with its inferred type"):Void {
		try {
			type(body);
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
		function inspect(node:TypedExpr):Void {
			final binding = node.getArgumentBinding();
			if (binding != null) {
				final signature = binding.getFunctionType();
				final result = signature.getFunctionReturn();
				final input = signature.getFunctionArguments()[0];
				final actual = binding.getOperandTypes()[0];
				if (signature.hasUnknownComponent() || actual.hasUnknownComponent() || result == null)
					throw "callback still has an open field";
				if (result.isFunction()) {
					final expectedField = TyStructuralFieldRead.resolve(input, "measure");
					final actualField = TyStructuralFieldRead.resolve(actual, "measure");
					if (expectedField == null
						|| actualField == null
						|| expectedField.getSemanticKey() != result.getSemanticKey()
						|| actualField.getSemanticKey() != result.getSemanticKey())
						throw "projected callback differs from its argument";
					projections++;
				} else {
					final field = TyStructuralFieldRead.resolve(input, "span");
					if (result.getSemanticKey() != "primitive:Int" || field == null || field.getSemanticKey() != "primitive:Int")
						throw "invocation did not constrain the projection";
					invocations++;
				}
			}
			for (child in node.getExpressions())
				inspect(child);
		}
		for (statement in typed.getTypedClasses()[0].getFunctions()[0].getBody().getStatements())
			for (node in statement.getExpressions())
				inspect(node);
		if (projections != 2 || invocations != 2)
			throw 'missing callback bindings $projections / $invocations';
	}
}
