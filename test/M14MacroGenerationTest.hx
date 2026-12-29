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
				final live = hxhx.macro.MacroGenerationRetention.retain(roots);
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
		Sys.println("M14_MACRO_GENERATION:PASS");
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
