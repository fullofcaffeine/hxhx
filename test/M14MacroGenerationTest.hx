import haxe.macro.Type.ClassType;
#if !macro
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeHandles;
import hxhx.macro.MacroTypeServices;
import hxhxmacrohost.MacroTypeWire;
#end

/** Exercise the standalone generation view through the same lazy refs read by targets. */
class M14MacroGenerationTest {
	static function require(ok:Bool, message:String):Void {
		if (!ok)
			throw message;
	}

	/** Compare the applied constructor and its forwarded locals on both sides of the wire. */
	static function checkSignatures(classes:Map<String, ClassType>):Void {
		require(!classes["Hidden"].constructor.get().isPublic, "private declaration");
		final applied = classes["Applied"];
		final ctor = applied.constructor.get();
		require(ctor.params.length == 1 && ctor.params[0].name == "U" && !ctor.meta.has(":marker"), "constructor parameters and metadata");
		switch [applied.params[0].t, ctor.type] {
			case [
				TInst(parameter, []),
				TFun([
					{t: TInst(array, [TInst(t, [])])},
					{opt: true, t: TAbstract(count, [])},
					{opt: true, t: TAbstract(nullable, [TAbstract(limit, [])])},
					{opt: true, t: TAbstract(_, [TInst(extra, [])])}
				], _)
			]:
				require(array.get().name == "Array"
					&& t.get().name == parameter.get().name
					&& count.get().name == "Int"
					&& nullable.get().name == "Null"
					&& limit.get().name == "Int"
					&& extra.get().name == ctor.params[0].name,
					"applied constructor types");
			case _:
				throw "applied constructor signature";
		}
		switch ctor.expr().expr {
			case TFunction({
				args: [_, {v: count, value: {expr: TConst(TNull)}}, _, _],
				expr: {expr: TBlock([{expr: TCall({expr: TConst(TSuper)}, [_, {expr: TLocal(read)}, _, _])}])}
			}):
				require(count.id == read.id, "forwarded default argument identity");
			case _:
				throw "parent must own the default value";
		}
		for (name in ["Child", "Middle"]) {
			final cls = classes[name];
			final forwarded = cls.constructor.get();
			require(!cls.isExtern && forwarded.isPublic && !forwarded.isExtern && forwarded.expr().expr.match(TFunction({
				expr: {expr: TBlock([{expr: TCall({expr: TConst(TSuper)}, [_])}])}
			})), "extern forwarding through " + name);
		}
	}

	#if macro
	public static function observe():Void {
		haxe.macro.Context.onGenerate(types -> {
			final classes = new Map<String, ClassType>();
			for (t in types)
				switch t {
					case TInst(c, _) if (c.get().module == "Main"): classes.set(c.get().name, c.get());
					case _:
				}
			checkSignatures(classes);
			// Pin the callback phase explicitly. Its view precedes the standalone
			// host's access and reachability decisions checked below.
			for (name in ["Restricted", "Initial", "DeadSub", "StaticOnlySub"]) {
				final cls = classes[name];
				require(!cls.isExtern && cls.constructor != null && cls.constructor.get().isPublic, "stock onGenerate " + name);
			}
			Sys.println("STOCK_CONSTRUCTORS_OK");
		});
	}

	#else
	public static function main():Void {
		checkPositionArgument();
		checkArgumentContexts();
		checkPatterns();
		final dir = "test/fixtures/macro_generation";
		final stock = ObservedProcess.run(Sys.getEnv("HAXE_INTERP") ?? "haxe", [
			"-cp",
			"test",
			"-cp",
			dir,
			"-main",
			"Main",
			"-dce",
			"full",
			"--macro",
			"M14MacroGenerationTest.observe()",
			"--interp",
			"--no-output"
		]);
		require(stock.succeeded()
			&& StringTools.trim(stock.stdout) == "STOCK_CONSTRUCTORS_OK", stock.status() + stock.stderr + stock.stdout);
		final file = dir + "/Main.hx";
		final resolved = new ResolvedModule("Main", file, ParserStage.parse(sys.io.File.getContent(file), file));
		final index = TyperIndex.buildHeaders([resolved]);
		final loader = new ModuleLoader([dir, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready([resolved]);
		final typed = TyperStage.typeResolvedModule(resolved, index, loader, true);
		final names = hxhx.macro.MacroGenerationRetention.featureNames([' @ifFeature ("loose")', '@:ifFeature  ("tight")', '@:ifFeatureExtra("ignore")'], file);
		if (names.join(",") != "loose,tight")
			throw "feature metadata spelling";
		for (prune in [false, true]) {
			MacroState.reset();
			MacroTypeHandles.beginHookScope();
			final types = MacroTypeServices.forHooks([typed], index, loader);
			types.setGenerationPhase(true);
			if (prune) {
				final program = new MacroExpandedProgram([typed], false);
				final entry = types.mainDeclaration("Main");
				final roots = TypedFeatureRoots.full(program, [
					for (c in typed.getTypedClasses())
						for (f in c.getFunctions())
							if (f.getDeclaration() == entry)
								f
				][0]);
				final live = hxhx.macro.MacroGenerationRetention.retain(roots, index);
				types.bindRetainedGeneration(live);
			} else
				types.bindGeneration([typed]);
			final services = MacroContextHostServices.forCall(file, null, null, [dir], null, null, types);
			final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
			final classes = new Map<String, ClassType>();
			for (type in wire.hookTypes())
				switch type {
					case TInst(c, _):
						classes.set(c.get().name, c.get());
					case _:
				}
			// Stock onGenerate exposes public generated constructors before DCE. The
			// standalone view restricts access and omits constructors with no live path.
			if (!prune) {
				for (name in ["Restricted", "Initial"])
					require(!classes[name].constructor.get().isPublic, name + " constructor visibility");
				checkSignatures(classes);
				continue;
			}
			final dead = classes["DeadSub"];
			require(dead.isExtern && dead.constructor == null && dead.fields.get().length == 0, "dead subclass");
			final statics = classes["StaticOnlySub"];
			require(!statics.isExtern && statics.constructor == null && statics.statics.get().length == 1, "static-only subclass");
			for (name in ["Child", "Middle"]) {
				final child = classes[name];
				require(!child.isExtern
					&& child.constructor != null
					&& child.constructor.get().isPublic
					&& child.constructor.get().expr().expr.match(TFunction({
						expr: {expr: TBlock([{expr: TCall({expr: TConst(TSuper)}, [_])}])}
					})), "extern forwarding through "
					+ name);
			}
			final members = [for (f in classes["Features"].statics.get()) f.name];
			for (name in ["first", "value", "alternate", "spaced"])
				require(members.contains(name), "missing feature member " + name);
			require(!members.contains("unused") && classes["Disabled"].isExtern, "inactive features");
			final enabled = classes["Enabled"];
			require(!enabled.isExtern && enabled.fields.get().length == 1 && enabled.statics.get().length == 1 && enabled.constructor != null,
				"feature class and members");
		}
		MacroState.reset();
		checkExceptionReturns();
		checkExceptionInlineLocals();
		checkEffects();
		checkOptionalInline();
		checkCli();
		Sys.println("M14_MACRO_GENERATION:PASS");
	}

	/** Target code can construct a position, even when the loader sees the opaque macro declaration. */
	static function checkPositionArgument():Void {
		final dir = ".tmp/position_argument";
		sys.FileSystem.createDirectory(dir);
		final file = dir + "/Span.hx";
		for (limit in ["9", '"bad"']) {
			final source = 'import haxe.macro.Expr.Position;
				class Anchor {public function new() {}}
				class Span {
					static function record(span:Position, anchor:Anchor):Int return span.max;
					static function main() Sys.println(record({file:"Apricot", min:3, max:$limit},new Anchor()));
				}';
			sys.io.File.saveContent(file, source);
			final stock = ObservedProcess.run(Sys.getEnv("HAXE_INTERP") ?? "haxe", ["-cp", dir, "-main", "Span", "--interp"]);
			final valid = limit == "9";
			require(valid ? stock.succeeded() && stock.stdout == "9\n" : stock.code == 1
				&& stock.stderr.indexOf("String should be Int") >= 0, stock.stderr);
			final resolved = new ResolvedModule("Span", file, ParserStage.parse(source, file));
			final index = TyperIndex.buildHeaders([resolved]);
			final loader = new ModuleLoader([dir, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
			loader.markResolvedAlready([resolved]);
			loader.prepareSignatureDependencies(resolved);
			try {
				TyperStage.typeResolvedModule(resolved, index, loader, true);
				require(valid, "invalid position accepted");
			} catch (error:TyperError) {
				if (valid || error.getMessage().indexOf("No compatible method signature for record") < 0)
					throw error;
			}
		}
	}

	/** Different guard paths may copy a declaration. Each read must use the ID of its own copy. */
	static function checkPatterns():Void {
		final dir = "test/fixtures/macro_generation";
		final file = dir + "/Patterns.hx";
		final resolved = new ResolvedModule("Patterns", file, ParserStage.parse(sys.io.File.getContent(file), file));
		final index = TyperIndex.buildHeaders([resolved]);
		final loader = new ModuleLoader([dir, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready([resolved]);
		final typed = TyperStage.typeResolvedModule(resolved, index, loader, true);
		MacroState.reset();
		MacroState.setCompilationDefines(HxDefineMap.fromRawDefines(["target.name=cross"]));
		MacroTypeHandles.beginHookScope();
		final types = MacroTypeServices.forHooks([typed], index, loader);
		types.setGenerationPhase(true);
		types.bindGeneration([typed]);
		final services = MacroContextHostServices.forCall(file, null, null, [dir], null, null, types);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
		final ids = new Array<Int>();
		final reads = new Array<Int>();
		final payloads = new Array<Int>();
		final monos = new Array<haxe.macro.Type.Ref<Null<haxe.macro.Type>>>();
		function inspect(node:haxe.macro.Type.TypedExpr):Void {
			switch node.expr {
				case TVar(v, _) if (v.name == "label"):
					require(!payloads.contains(v.id), "shared payload variable " + v.id);
					payloads.push(v.id);
				case TLocal(v) if (v.name == "label"):
					require(payloads.length > 0 && payloads[payloads.length - 1] == v.id, "payload read escaped its arm");
				case TVar(v, _) if (v.name == "saved"):
					ids.push(v.id);
				case TLocal(v) if (v.name == "saved"):
					reads.push(v.id);
				case TCall(_, []):
					switch node.t {
						case TMono(ref): monos.push(ref);
						default:
					}
				default:
			}
			haxe.macro.TypedExprTools.iter(node, inspect);
		}
		final extra = ["flat", "complete", "overlap", "numbers", "capture", "construct", "retry"];
		for (type in wire.hookTypes())
			switch type {
				case TInst(c, _) if (c.get().name == "Patterns"):
					for (field in c.get().statics.get())
						if (["unpack", "guarded", "discard", "nested"].contains(field.name))
							inspect(field.expr());
						else if (extra.remove(field.name))
							require(field.expr() != null, "missing generation tree " + field.name);
				default:
			}
		require(extra.length == 0, "missing pattern methods " + extra);
		require(payloads.length == 3, "expected one label for each nested alternative");
		require(ids.length == 3 && ids[0] != ids[1] && ids[1] != ids[2] && ids[0] != ids[2] && ids.join(",") == reads.join(","), "fallback locals " + ids);
		require(monos.length == 2 && monos[0] != monos[1] && monos[0].get() == null && monos[1].get() == null, "open calls lost their own monomorphs");
		// A 1-statement Void block switching on a nullable single-constructor enum must route through null handling.
		final singlePath = dir + "/SingleNullable.hx";
		final singleSource = 'enum Single { Only(n:Int); } class SingleNullable { static function run(v:Null<Single>):Void { switch v { case Only(n): trace(n); case _: } } }';
		final singleResolved = new ResolvedModule("SingleNullable", singlePath, ParserStage.parse(singleSource, singlePath));
		final singleIndex = TyperIndex.buildHeaders([singleResolved]);
		final singleLoader = new ModuleLoader([dir, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), singleIndex);
		singleLoader.markResolvedAlready([singleResolved]);
		final singleTyped = TyperStage.typeResolvedModule(singleResolved, singleIndex, singleLoader, true);
		MacroState.reset();
		MacroState.setCompilationDefines(HxDefineMap.fromRawDefines(["target.name=cross"]));
		MacroTypeHandles.beginHookScope();
		final singleTypes = MacroTypeServices.forHooks([singleTyped], singleIndex, singleLoader);
		singleTypes.setGenerationPhase(true);
		singleTypes.bindGeneration([singleTyped]);
		final singleServices = MacroContextHostServices.forCall(singlePath, null, null, [dir], null, null, singleTypes);
		final singleWire = new MacroTypeWire(request -> MacroContextHostServices.handle(singleServices, request), hxhxmacrohost.MacroTypedExprWire.method);
		var singleExported = false;
		for (type in singleWire.hookTypes())
			switch type {
				case TInst(c, _) if (c.get().name == "SingleNullable"):
					for (field in c.get().statics.get())
						if (field.name == "run") {
							require(field.expr() != null, "missing SingleNullable.run generation tree");
							singleExported = true;
						}
				default:
			}
		require(singleExported, "SingleNullable.run was not exported");
		MacroState.reset();
	}

	/** Use declared contexts before sealing a literal or a callback that only throws. Never start a process. */
	static function checkArgumentContexts():Void {
		final root = "test/fixtures/macro_generation";
		for (body in ['return Sys.command(name, []);', 'return collect(name, _ -> throw "unused");']) {
			final source = 'class Sample { static function collect(name:String, read:Null<Array<String>->Array<Int>>):Int return name.length;'
				+ 'static function run(name:String):Int {'
				+ body
				+ '}}';
			final path = root + "/Sample.hx";
			final module = new ResolvedModule("Sample", path, ParserStage.parse(source, path));
			final index = TyperIndex.buildHeaders([module]);
			final loader = new ModuleLoader([root, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
			loader.markResolvedAlready([module]);
			final typed = TyperStage.typeResolvedModule(module, index, loader, true);
			require(typed.getTypedClasses()[0].getFunctions().length == 2, "argument context dropped a method");
		}
	}

	/** A method value survives DCE. Nested calls disappear but still reach the private helper. */
	static function checkOptionalInline():Void {
		final dir = sys.FileSystem.absolutePath("test/fixtures/macro_generation");
		final file = dir + "/InlineCases.hx";
		final resolved = new ResolvedModule("InlineCases", file, ParserStage.parse(sys.io.File.getContent(file), file));
		final index = TyperIndex.buildHeaders([resolved]);
		final loader = new ModuleLoader([dir, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready([resolved]);
		final typed = TyperStage.typeResolvedModule(resolved, index, loader, true);
		final input = TypedAbstractOperatorLowering.lowerModules([typed], index);
		for (disabled in [false, true, false]) {
			MacroState.reset();
			MacroState.setCompilationDefines(HxDefineMap.fromRawDefines(disabled ? ["no-inline"] : []));
			final modules = hxhx.macro.MacroGenerationInline.lower(input, index);
			final functions = modules[0].getTypedClasses()[0].getFunctions();
			final methods = [for (fn in functions) fn.getDeclaration().getSignature().getName() => fn];
			final roots = TypedFeatureRoots.full(new MacroExpandedProgram(modules, false), methods["main"]);
			final live = hxhx.macro.MacroGenerationRetention.retain(roots, index);
			final names = [for (fn in live.functions) fn.getDeclaration().getSignature().getName()];
			for (name in [
				"step",
				"pair",
				"select",
				"next",
				"runAfter",
				"maybeBox",
				"make",
				"create",
				"self",
				"invoke",
				"fail",
				"pick",
				"addIf",
				"addOdd"
			])
				require(names.contains(name) == disabled, "wrong inline reachability for " + name + " in " + names);
			require(names.contains("identity") && names.contains("offset"), "method value and private dependency");
			require(names.contains("countdown"), "the recursive call must keep its target");
			if (disabled)
				continue;
			final cycle = methods["left"].getBody().getStatements()[0].getExpressions()[0];
			require(cycle.getTag() == Call && !names.contains("left") && !names.contains("right"), "recursive expansion must stop");
			for (statement in methods["constructions"].getBody().getStatements()) {
				final value = statement.getExpressions()[0];
				if (value.getTag() == NewValue && value.getExpressions().length == 1)
					value.getConstructorApplication().requireArgumentBinding([value.getExpressions()[0].getType()], [Value]);
			}
			MacroTypeHandles.beginHookScope();
			final types = MacroTypeServices.forHooks(modules, index, loader);
			types.setGenerationPhase(true);
			types.bindRetainedGeneration(live);
			final services = MacroContextHostServices.forCall(file, null, null, [dir], null, null, types);
			final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
			checkInlineExport(wire);
		}
		MacroState.reset();
	}

	/** Inspect the actual target-facing tree, including the inner types beneath implicit conversions. */
	static function checkInlineExport(wire:MacroTypeWire):Void {
		final locals = new Array<Int>();
		final seen = new Map<String, Int>();
		function found(key:String):Void
			seen.set(key, (seen.get(key) ?? 0) + 1);
		function check(node:haxe.macro.Type.TypedExpr):Void {
			switch node.expr {
				case TVar(v, _) if (v.name == "adjusted"):
					require(!locals.contains(v.id), "duplicate inline TVar id " + v.id);
					locals.push(v.id);
				case TCall({expr: TField(_, FStatic(_, f))}, _) if (f.get().name == "countdown"):
					found("recursive");
				case TIf(_, _, null):
					found("single arm");
				case TCast({expr: TNew(c, _, []), t: TInst(t, _)}, _):
					require(c.get().name == t.get().name, "allocation lost its constructed type");
					found("new " + c.get().name);
				case TNew(c, _, [_]) if (c.get().name == "Box"):
					found("forwarded");
				case TCast({expr: TCall({expr: TLocal(_)}, []), t: TAbstract(t, [])}, _) if (t.get().name == "Int"):
					found("invoke");
				case TCast({expr: TThrow(_)}, _):
					found("fail");
				case TCast({expr: TConst(TThis), t: TInst(t, _)}, _) if (t.get().name == "Sub"):
					found("implicit");
				case TCast({expr: TLocal(v), t: TInst(t, _)}, _) if (v.name == "child" && t.get().name == "Sub"):
					found("explicit");
				case TConst(TNull):
					switch node.t {
						case TInst(t, []) if (t.get().name == "String"): found("label");
						case TAbstract(_, [TInst(t, [])]) if (t.get().name == "String"): found("label");
						default:
					}
				default:
			}
			haxe.macro.TypedExprTools.iter(node, check);
		}
		for (type in wire.hookTypes())
			switch type {
				case TInst(c, _):
					for (field in c.get().statics.get().concat(c.get().fields.get()))
						if ([
							"repeated",
							"main",
							"countdown",
							"conditional",
							"constructions",
							"implicit",
							"result",
							"failure",
							"omitted",
							"assigned"
						].contains(field.name))
							check(field.expr());
				default:
			}
		require(locals.length == 3, "three fresh inline locals");
		for (key in ["recursive", "single arm", "forwarded", "label", "new Sub"])
			require(seen.get(key) == 2, "expected two occurrences of " + key + " in " + seen);
		for (key in ["new Box", "invoke", "fail", "implicit", "explicit"])
			require(seen.get(key) == 1, "missing or duplicate " + key + " in " + seen);
	}

	/** Inspect the same post-inline program that supplies full DCE and generation. */
	static function checkEffects():Void {
		final dir = sys.FileSystem.absolutePath("test/fixtures/macro_generation");
		final source = new CompilerSourceProvider().resolveModule([dir], "Effects");
		final file = source.filePath;
		if (file == null)
			throw "missing effects fixture";
		final resolved = new ResolvedModule("Effects", file, ParserStage.parse(sys.io.File.getContent(file), file), source.toOrigin("Effects"));
		final index = TyperIndex.buildHeaders([resolved]);
		final loader = new ModuleLoader([dir, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready([resolved]);
		final typed = TyperStage.typeResolvedModule(resolved, index, loader, true);
		final lowered = TypedAbstractOperatorLowering.lowerModules([typed], index);
		MacroState.setCompilationDefines(HxDefineMap.fromRawDefines(["no-inline"]));
		final modules = hxhx.macro.MacroGenerationInline.lower(lowered, index);
		MacroState.reset();
		for (cls in hxhx.macro.MacroGenerationInline.lower(lowered, index)[0].getTypedClasses())
			for (fn in cls.getFunctions())
				if (fn.getDeclaration().getSignature().getName() == "defaults") {
					final initial = fn.getBody().getStatements()[0].getExpressions()[0];
					require(initial.getTag() == IntValue && initial.getIntValue() == 7, "explicit null must select the default");
				}
		final methods = [
			for (cls in modules[0].getTypedClasses())
				if (cls.getSemanticInfo().getFullName() == "Effects") for (fn in cls.getFunctions())
					fn.getDeclaration().getSignature().getName() => fn
		];
		function result(name:String):TypedExpr
			return methods[name].getBody().getStatements()[0].getExpressions()[0];
		for (name in ["choose", "receiver"]) {
			final expr = result(name);
			final items = expr.getExpressions();
			require(expr.getTag() == Block
				&& items.length == 3
				&& items[0].getTag() == Temporary
				&& items[1].getTag() == Temporary
				&& items[0].getExpressions()[0].getTag() == LocalRead
				&& items[2].getTag() == LocalRead
				&& items[0].getLocalBindings()[0].getIdentity().equals(items[2].getLocalBindings()[0].getIdentity()),
				"save before side effect in "
				+ name);
		}
		final call = result("defaults");
		require(call.getTag() == Call && call.getDeclaration().getSignature().getName() == "f", "callee must initialize explicit null");
		// Classify the fixture as an SDK provider so std must discover its conversion too.
		final program = new MacroExpandedProgram(modules, false);
		final catalog = new TypedFeatureSourceCatalog({program: program, classPaths: [dir], standardRoot: dir});
		for (mode in ["full", "std"]) {
			final live = hxhx.macro.MacroGenerationRetention.select({
				program: program,
				index: index,
				sources: catalog,
				mode: mode,
				projectPaths: 0,
				main: methods["main"].getDeclaration()
			});
			final conversions = [
				for (fn in live.functions)
					if (fn.getDeclaration().getSignature().getName() == "toString") fn.getDeclaration().getOwner().getCanonicalName()
			];
			require(conversions.join(",") == "Effects.Label", mode + " DCE must keep only the applicable conversion, got " + conversions);
		}
	}

	/** The default build still owns shim validation before handing off to a configured backend. */
	static function checkCli():Void {
		final command = [
			"-cp",
			"packages/hxhx/src",
			"-cp",
			"packages/hxhx-core/src",
			"-cp",
			"packages/reflaxe.ocaml/src",
			"-D",
			"hxhx_stage0_no_stage3",
			"-D",
			"hxhx_stage0_no_internal_tools",
			"-D",
			"hxhx_stage0_no_external_macro_host",
			"--run",
			"hxhx.Main"
		];
		function rejected(args:Array<String>, message:String):Void {
			final result = ObservedProcess.run(Sys.getEnv("HAXE_INTERP") ?? "haxe", command.concat(args));
			require(result.code == 1
				&& (result.stdout + result.stderr).indexOf(message) >= 0, result.status() + result.stdout + result.stderr);
		}
		rejected(["--hxhx-strict-cli", "--hxhx-ocaml-backend=stage3"], "strict CLI mode rejects non-upstream flag: --hxhx-ocaml-backend=stage3");
		rejected(["--hxhx-ocaml-backend=stage3", "--unknown", "--", "--version"], "unsupported shim option --unknown");
		rejected([
			"--hxhx-ocaml-backend=reflaxe",
			"--run",
			"Main",
			"--",
			"-D",
			"bogus",
			"--hxhx-strict-cli",
			"not-a-file.hxml"
		], "requires a compiler built with -D reflaxe_host");
	}

	/** Only exits belonging to the constructor should adjust its stack frame. */
	static function checkExceptionReturns():Void {
		final file = "haxe/Exception.hx";
		final source = "package haxe; class Exception { public function __shiftStack():Void {} } class Problem extends Exception {}";
		final index = TyperIndex.build([new ResolvedModule("haxe.Exception", file, ParserStage.parse(source, file))]);
		final owner = index.getByFullName("haxe.Exception.Problem");
		final result = TyType.fromHintText("Void");
		final exit = TypedExpr.returnExpr(null, TyType.noNormalCompletion(), null);
		final nested = TypedExpr.lambda([], exit, TyType.functionType([], result), null);
		final branch = TypedExpr.controlBranch(TypedExpr.boolLiteral(true, TyType.fromHintText("Bool"), null), exit, null, result, null);
		final body = TypedExpr.controlRegion([nested, branch], result, null);
		final generated = hxhx.macro.MacroGenerationValues.exceptionConstructor(index, owner, body).getExpressions();
		final statements = generated[0].getExpressions();
		final early = statements[1].getExpressions()[1].getExpressions();
		if (statements[0].getExpressions()[0] != exit
			|| early.length != 2
			|| early[1] != exit
			|| early[0].getTag() != Call
			|| early[0].getDeclaration() != generated[1].getDeclaration()
			|| generated[1].getDeclaration().getSignature().getName() != "__shiftStack")
			throw "Expected stack adjustment on constructor return and fallthrough only";
	}

	/** Explicit and generated calls to the same helper must declare distinct locals in one constructor. */
	static function checkExceptionInlineLocals():Void {
		final file = "haxe/Exception.hx";
		final source = 'package haxe;
			class Exception {
				public function new() {}
				public inline function __shiftStack():Void { final frame = 1; }
			}
			class Problem extends Exception {
				public function new() { super(); __shiftStack(); }
			}';
		final resolved = new ResolvedModule("haxe.Exception", file, ParserStage.parse(source, file));
		final index = TyperIndex.buildHeaders([resolved]);
		final loader = new ModuleLoader([], new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready([resolved]);
		final typed = TyperStage.typeResolvedModule(resolved, index, loader, true);
		final modules = hxhx.macro.MacroGenerationInline.lower([typed], index);
		MacroTypeHandles.beginHookScope();
		final types = MacroTypeServices.forHooks(modules, index, loader);
		types.setGenerationPhase(true);
		types.bindGeneration(modules);
		final services = MacroContextHostServices.forCall(file, null, null, [], null, null, types);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
		final ids = new Array<Int>();
		function inspect(node:haxe.macro.Type.TypedExpr):Void {
			switch node.expr {
				case TVar(v, _) if (v.name == "frame"):
					ids.push(v.id);
				default:
			}
			haxe.macro.TypedExprTools.iter(node, inspect);
		}
		for (type in wire.hookTypes())
			switch type {
				case TInst(c, _) if (c.get().name == "Problem"):
					inspect(c.get().constructor.get().expr());
				default:
			}
		require(ids.length == 2 && ids[0] != ids[1], "exception adjustment reused an inline local " + ids);
		MacroState.reset();
	}
	#end
}
