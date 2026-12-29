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
		checkEffects();
		checkOptionalInline();
		checkCli();
		Sys.println("M14_MACRO_GENERATION:PASS");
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
			for (name in ["step", "pair", "select", "next"])
				require(names.contains(name) == disabled, "wrong inline reachability for " + name + " in " + names);
			require(names.contains("identity") && names.contains("offset"), "method value and private dependency");
			if (disabled)
				continue;
			final cycle = methods["left"].getBody().getStatements()[0].getExpressions()[0];
			require(cycle.getTag() == Call && !names.contains("left") && !names.contains("right"), "recursive expansion must stop");
			MacroTypeHandles.beginHookScope();
			final types = MacroTypeServices.forHooks(modules, index, loader);
			types.setGenerationPhase(true);
			types.bindRetainedGeneration(live);
			final services = MacroContextHostServices.forCall(file, null, null, [dir], null, null, types);
			final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
			final locals = new Array<Int>();
			function check(node:haxe.macro.Type.TypedExpr):Void {
				switch node.expr {
					case TVar(v, _) if (v.name == "adjusted"):
						require(!locals.contains(v.id), "duplicate inline TVar id " + v.id);
						locals.push(v.id);
					default:
				}
				haxe.macro.TypedExprTools.iter(node, check);
			}
			for (type in wire.hookTypes())
				switch type {
					case TInst(c, _):
						for (field in c.get().statics.get())
							if (field.name == "repeated")
								check(field.expr());
					default:
				}
			require(locals.length == 3, "three fresh inline locals");
		}
		MacroState.reset();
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
	#end
}
