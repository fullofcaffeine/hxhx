import sys.io.File;

/** Test branch rewriting with explicit decisions; discovery and DCE remain separate acceptance work. */
class M14TypedFeatureSelectionTest {
	static function main():Void {
		metadataOnly();
		check("Main", ["probe.enabled"], "enabled\nbranch\nabsent\n");
		check("FeatureContract", [
			"probe.late",
			"probe.unused",
			"FeatureContract.active",
			"FeatureContract.*",
			"probe.value"
		],
			"late:on\ndefine:effect\nabsent:off\nunused:on\nmethod:on\nclass:on\nvalue:effect\nselected\ndefinition-value\nvalue:on\nactive:called\n");
		check("FeatureReachability", [
			"probe.nested",
			"probe.fallback",
			"probe.cycle.a",
			"probe.cycle.b",
			"probe.conditional"
		],
			"nested:on\nfallback:on\nfallback:effect\ncycle:b\ncycle:a\ncycle:on\nconditional:on\nmissing:off\n");
		rejectAbsentValue();
		check("FeatureFields", ["probe.field"], "field:effect\nselected\n");
		checkPrunedLocals();
		Sys.println("TYPED_FEATURE_SELECTION:PASS");
	}

	/** Runtime setup changes without body rewrites, but equal feature sets retain their program owner. */
	static function metadataOnly():Void {
		final source = new MacroExpandedProgram([], false);
		final names = ["runtime.second", "runtime.first", "runtime.second"];
		final selected = TypedFeatureSelection.lower(source, names);
		if (selected == source
			|| source.getSelectedRuntimeFeatures().length != 0
			|| selected.getSelectedRuntimeFeatures().join(",") != "runtime.first,runtime.second")
			throw "metadata-only selection lost its immutable runtime decisions";
		names.push("runtime.later");
		if (TypedFeatureSelection.lower(selected, ["runtime.first", "runtime.second"]) != selected)
			throw "equivalent feature order or duplicate names changed the program owner";
		final removed = TypedFeatureSelection.lower(selected, []);
		if (removed == selected
			|| removed.getSelectedRuntimeFeatures().length != 0
			|| selected.getSelectedRuntimeFeatures().join(",") != "runtime.first,runtime.second"
			|| TypedFeatureSelection.lower(removed, []) != removed)
			throw "feature removal mutated or reused the wrong program";
	}

	/** No value is fabricated for a two-argument selection whose feature is absent. */
	static function rejectAbsentValue():Void {
		final path = "test/fixtures/js_feature_intrinsic/FeatureAbsentValue.hx";
		final resolved = new ResolvedModule("FeatureAbsentValue", path, ParserStage.parse(File.getContent(path), path));
		final typed = TyperStage.typeResolvedModule(resolved, TyperIndex.build([resolved]));
		final lowered = TypedFeatureSelection.lower(new MacroExpandedProgram([typed], false), []);
		var diagnostic = "";
		try {
			lowered.getTypedModules()[0].getBackendProjection();
		} catch (error:haxe.Exception) {
			diagnostic = error.message;
		}
		if (diagnostic != "statement control lowering requires an operand value")
			throw "absent feature value was accepted or failed at a different boundary: " + diagnostic;
	}

	/** Explicit decisions use the observed no-DCE contract; they are not discovery evidence. */
	static function check(module:String, decisions:Array<String>, expected:String):Void {
		final path = "test/fixtures/js_feature_intrinsic/" + module + ".hx";
		final resolved = new ResolvedModule(module, path, ParserStage.parse(File.getContent(path), path));
		final typed = TyperStage.typeResolvedModule(resolved, TyperIndex.build([resolved]));
		final source = new MacroExpandedProgram([typed], false);
		final revision = source.getTypedProgramRevision().getCanonicalIdentity();
		final lowered = TypedFeatureSelection.lower(source, decisions);
		if (lowered == source
			|| lowered.getTypedProgramRevision().getCanonicalIdentity() == revision
			|| CompilerTypedProgramRevision.fromTypedModules(source.getTypedModules(), source.macroMode).getCanonicalIdentity() != revision)
			throw "feature selection did not derive a distinct immutable revision";
		source.assertTypedBodyRevisionsCurrent();
		if (TypedFeatureSelection.lower(lowered, decisions) != lowered)
			throw "feature selection changed an already selected program";
		M14GenericConstructorArgumentTest.assertRuntime(lowered.getTypedModules()[0], module, expected);
		Sys.println("TYPED_FEATURE_SELECTION:" + module + ":PASS");
	}

	/** Pruned inactive `__feature__` branch locals must leave `TypedFunction`'s frozen catalog without weakening `TypedCapturePlan`. */
	static function checkPrunedLocals():Void {
		final path = "test/fixtures/js_feature_intrinsic/FeaturePrunedLocals.hx";
		final resolved = new ResolvedModule("FeaturePrunedLocals", path, ParserStage.parse(File.getContent(path), path));
		final typed = TyperStage.typeResolvedModule(resolved, TyperIndex.build([resolved]));
		final source = new MacroExpandedProgram([typed], false);
		final sourceClass = source.getTypedModules()[0].getTypedClasses()[0];
		final sourceExercise = findFunction(sourceClass, "exercise");
		final sourceDefault = findFunction(sourceClass, "defaultWithFeature");
		final originalExerciseLocals = localNames(sourceExercise);
		final originalDefaultLocals = localNames(sourceDefault);
		final sourceExerciseKeys = localKeys(sourceExercise);

		// Selection 1: `probe.on` active, `probe.off` / `probe.nested_off` / `probe.def` inactive.
		final loweredOn = TypedFeatureSelection.lower(source, ["probe.on"]);
		final loweredOnClass = loweredOn.getTypedModules()[0].getTypedClasses()[0];
		final loweredOnExercise = findFunction(loweredOnClass, "exercise");
		final loweredOnDefault = findFunction(loweredOnClass, "defaultWithFeature");
		if (localNames(sourceExercise) != originalExerciseLocals || localNames(sourceDefault) != originalDefaultLocals)
			throw "feature selection mutated the source frozen local catalog";
		if (TypedFeatureSelection.lower(loweredOn, ["probe.on"]) != loweredOn)
			throw "repeated selection with pruned locals changed the lowered program";
		for (fn in [loweredOnExercise, loweredOnDefault]) {
			TypedBodyInvariant.assertFunction(fn);
			final plan = TypedCapturePlan.analyze(fn);
			final controlLowered = TypedControlLowering.functionBody(fn);
			TypedCapturePlan.afterLowering(fn, controlLowered);
			plan.assertCurrent(fn);
		}
		final exerciseLocalsOn = localNames(loweredOnExercise);
		if (exerciseLocalsOn != "kept,delta,liveClosure,chosen,fromTwoArgActive,keptFallback,fromTwoArgInactive")
			throw "pruned frozen local catalog mismatch (probe.on): " + exerciseLocalsOn;
		assertSubsequence(sourceExerciseKeys, localKeys(loweredOnExercise), "probe.on");
		final exercisePlanOn = TypedCapturePlan.analyze(loweredOnExercise);
		if (exercisePlanOn.getFunctions().length != 2)
			throw "pruned branches leaked nested closures into capture plan: " + exercisePlanOn.getFunctions().length;
		final liveCaptures = [
			for (binding in exercisePlanOn.getFunctions()[1].getCaptures())
				binding.getIdentity().getCanonicalKey()
		];
		if (liveCaptures.length != 1 || liveCaptures[0] != sourceExerciseKeys[0])
			throw "live closure lost its exact captured local identity: " + liveCaptures.join(",");
		if (localNames(loweredOnDefault) != "defFallback")
			throw "pruned default local catalog mismatch (probe.on): " + localNames(loweredOnDefault);
		for (owner in loweredOn.getTypedModules()[0].getBackendProjection().getClasses())
			for (fn in owner.getFunctions())
				fn.requireCaptureCatalog();
		M14GenericConstructorArgumentTest.assertRuntime(loweredOn.getTypedModules()[0], "FeaturePrunedLocals", "10:16:7\n");

		// Selection 2: reuse the exact unmutated source with a different feature set (`probe.def` active, `probe.on` inactive).
		final loweredDef = TypedFeatureSelection.lower(source, ["probe.def"]);
		final loweredDefClass = loweredDef.getTypedModules()[0].getTypedClasses()[0];
		final loweredDefExercise = findFunction(loweredDefClass, "exercise");
		final loweredDefDefault = findFunction(loweredDefClass, "defaultWithFeature");
		if (localNames(loweredDefExercise) != "kept,delta,liveClosure,discardedFallback,fromTwoArgActive,keptFallback,fromTwoArgInactive")
			throw "pruned frozen local catalog mismatch (probe.def): " + localNames(loweredDefExercise);
		if (localNames(loweredDefDefault) != "defActive")
			throw "pruned default local catalog mismatch (probe.def): " + localNames(loweredDefDefault);
		for (fn in loweredDefClass.getFunctions()) {
			TypedBodyInvariant.assertFunction(fn);
			TypedCapturePlan.analyze(fn);
			TypedCapturePlan.afterLowering(fn, TypedControlLowering.functionBody(fn));
		}
		M14GenericConstructorArgumentTest.assertRuntime(loweredDef.getTypedModules()[0], "FeaturePrunedLocals", "999:16:90\n");

		// Strictness: dropping a live local without feature pruning must still fail `TypedCapturePlan`.
		final droppedBody = loweredOnExercise.withBody(new TypedFunctionBody([], loweredOnExercise.getBody().getSourceFingerprint()));
		var missingCatalogError = "";
		try {
			TypedCapturePlan.analyze(droppedBody);
		} catch (error:String) {
			missingCatalogError = error;
		}
		if (missingCatalogError != "capture analysis did not account for the complete frozen local catalog")
			throw "TypedCapturePlan lost its strict frozen local catalog check: " + missingCatalogError;

		Sys.println("TYPED_FEATURE_SELECTION:FeaturePrunedLocals:PASS");
	}

	static function findFunction(owner:TypedClass, name:String):TypedFunction {
		for (fn in owner.getFunctions())
			if (HxFunctionDecl.getName(fn.getSourceDeclaration()) == name)
				return fn;
		throw "missing fixture function: " + name;
	}

	static function localNames(fn:TypedFunction):String {
		final env = fn.getEnvironment();
		return env == null ? "" : [for (local in env.getBackendLocals()) local.getName()].join(",");
	}

	static function localKeys(fn:TypedFunction):Array<String> {
		final env = fn.getEnvironment();
		return env == null ? [] : [for (local in env.getBackendLocals()) local.getIdentity().getCanonicalKey()];
	}

	static function assertSubsequence(original:Array<String>, pruned:Array<String>, label:String):Void {
		var cursor = 0;
		for (key in pruned) {
			while (cursor < original.length && original[cursor] != key)
				cursor++;
			if (cursor >= original.length)
				throw "pruned local catalog altered surviving identity or order (" + label + "): " + key;
			cursor++;
		}
	}
}
