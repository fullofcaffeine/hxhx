import sys.io.File;
import backend.BackendContext;
import backend.BackendRegistry;

/** Compare authored switch guards with independently specified upstream and native output. */
class M14Stage3SwitchGuardTest {
	static function main():Void {
		final root = "test/fixtures/stage3_switch_guard";
		final expected = File.getContent(root + "/expected.stdout");
		M14Stage3RuntimeFixture.observe({command: "node_modules/.bin/haxe", arguments: ["-cp", root, "--run", "Main"], expected: expected});
		Sys.println("SWITCH_GUARD_UPSTREAM:PASS");
		final path = root + "/Main.hx";
		final typed = M14Stage3RuntimeFixture.typeMain({source: File.getContent(path), path: path, root: root});
		final functions = [for (owner in typed.getTypedClasses()) for (fn in owner.getFunctions()) fn];
		final revisions = [for (fn in functions) CompilerTypedTreeRevision.functionBody(fn)];
		for (fn in functions) {
			final lowered = TypedControlLowering.functionBody(fn);
			if (CompilerTypedTreeRevision.functionBody(lowered) != CompilerTypedTreeRevision.functionBody(TypedControlLowering.functionBody(lowered)))
				throw "repeated guard lowering changed case execution";
		}
		final executable = EmitterStage.emitToDir(new MacroExpandedProgram([typed], false), ".tmp/stage3-switch-guard");
		M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: expected});
		final result = BackendRegistry.requireForTarget("js-native")
			.emit(MacroStage.expandProgram([typed], []),
				new BackendContext(".tmp/switch-guard-js-native", null, "Main", false, new haxe.ds.StringMap<String>()));
		M14Stage3RuntimeFixture.observe({command: "node", arguments: [result.entryPath], expected: expected});
		Sys.println("SWITCH_GUARD_JS:PASS");
		for (index in 0...functions.length)
			if (CompilerTypedTreeRevision.functionBody(functions[index]) != revisions[index])
				throw "guard lowering changed the authored typed source";
		Sys.println("SWITCH_GUARD_NATIVE:PASS");
		var rejected = false;
		try {
			M14Stage3RuntimeFixture.typeMain({
				source: "class Main { static function main() { switch 1 { case 1 if (3): 7; case _: 9; } } }",
				path: path,
				root: root
			});
		} catch (error:TyperError) {
			rejected = Std.string(error).indexOf("should be Bool") >= 0;
		}
		if (!rejected)
			throw "non-Boolean switch guard was accepted";
		Sys.println("SWITCH_GUARD_TYPE_REJECTION:PASS");
		final sourceTrue = HxParser.parseCompleteExprText("switch 1 { case 1 if (true): 7; case _: 9; }");
		final sourceFalse = HxParser.parseCompleteExprText("switch 1 { case 1 if (false): 7; case _: 9; }");
		final trueTree = TypedBodyBuilder.buildExpression(sourceTrue, HxPos.unknown(), null);
		final falseTree = TypedBodyBuilder.buildExpression(sourceFalse, HxPos.unknown(), null);
		if (TypedBodyFingerprint.exactExpression(sourceTrue) != TypedBodyFingerprint.exactExpression(TypedSourceSyntax.expression(trueTree)))
			throw "typed source reconstruction changed the authored guard";
		if (CompilerTypedTreeRevision.expression("guard", trueTree) == CompilerTypedTreeRevision.expression("guard", falseTree))
			throw "guard changes did not invalidate the typed revision";
		var seenGuard = false;
		TypedBackendSourceWalk.expression(sourceTrue, value -> switch value {
			case EBool(true): seenGuard = true;
			case _:
		});
		if (!seenGuard)
			throw "source traversal omitted the guard expression";
		Sys.println("SWITCH_GUARD_SOURCE_REVISION:PASS");
		checkCrossTargetExtractors();
		checkSwitchExtractors();
	}

	/**
		Verify the four cross-target invariants on lowered extractors:
		1. Null-environment fallback building still populates aligned extractor operands.
		2. Lowered pattern slots use `PatternVariable` (required by C++ managed and C#).
		3. Flag-guarded temporaries (`__ext_val`, `__ext_or_cap`) satisfy Java/C# definite assignment.
		4. `PEnumExtract` passes substituted payload types into nested `OrExtractorStage` slots
		   so C++ managed anonymous field observations (`Wrap({a: f(_) => ...} | {a: g(_) => ...})`)
		   retain exact field types instead of degrading to `Dynamic`.
	**/
	static function checkCrossTargetExtractors():Void {
		// 1. Null-environment fallback switch with extractor must retain aligned extractor operands.
		final sourceExt = HxParser.parseCompleteExprText("switch 1 { case _ + 1 => 2: 7; case _: 9; }");
		final extTree = TypedBodyBuilder.buildExpression(sourceExt, HxPos.unknown(), null);
		if (extTree.getSwitchExtractors().length != 1)
			throw "null-environment switch builder dropped extractor operands";
		Sys.println("SWITCH_EXTRACTOR_NULL_ENV:PASS");

		// 2. Java & C# definite assignment for shared cache (`__ext_val`) and OR-capture (`__ext_or_cap`).
		final nativeSource = "class Main {\n"
			+ "\tstatic function inc(v:Int):Int { return v + 1; }\n"
			+ "\tstatic function dbl(v:Int):Int { return v * 2; }\n"
			+ "\tstatic function tag(v:Int):String { return v == 9 ? 'nine' : 'other'; }\n"
			+ "\tstatic function probe(x:Int):Int {\n"
			+ "\t\tfinal a = switch (x) {\n"
			+ "\t\t\tcase inc(_) => 10 if (x > 100): 1;\n"
			+ "\t\t\tcase inc(_) => v: v;\n"
			+ "\t\t};\n"
			+ "\t\tfinal b = switch (x) {\n"
			+ "\t\t\tcase (inc(_) => y = 99) | (dbl(_) => y): y;\n"
			+ "\t\t\tcase _: 0;\n"
			+ "\t\t};\n"
			+ "\t\tfinal c = switch (x) {\n"
			+ "\t\t\tcase tag(_) => 'nine' if (x > 100): 1;\n"
			+ "\t\t\tcase tag(_) => 'nine': 2;\n"
			+ "\t\t\tcase _: 0;\n"
			+ "\t\t};\n"
			+ "\t\tif (a != 10 || c != 2) return -1;\n"
			+ "\t\treturn b;\n"
			+ "\t}\n"
			+ "\tstatic function main() { Sys.println(probe(9)); }\n"
			+ "}\n";
		final root = ".tmp/switch-extractor-cross-target";
		sys.FileSystem.createDirectory(root);
		sys.io.File.saveContent(root + "/Main.hx", nativeSource);
		M14Stage3RuntimeFixture.observe({command: "node_modules/.bin/haxe", arguments: ["-cp", root, "--run", "Main"], expected: "18\n"});
		final nativeModule = new ResolvedModule("Main", root + "/Main.hx", ParserStage.parse(nativeSource, root + "/Main.hx"));
		final nativeProgram = new MacroExpandedProgram([TyperStage.typeResolvedModule(nativeModule, TyperIndex.build([nativeModule]))], false);
		final probeProjection = nativeProgram.getTypedModules()[0].getBackendProjection()
		.getClasses()[0].getFunctions().filter(fn -> HxFunctionDecl.getName(fn.getDeclaration()) == "probe")[0];
		for (target in [backend.source.SourceNativeTarget.Java, backend.source.SourceNativeTarget.Cs]) {
			final locals = new backend.source.SourceNativeFunctionLocals({
				target: target,
				program: nativeProgram,
				projection: probeProjection,
				noRoot: false
			});
			final body = backend.source.SourceTargetCommon.renderNativeFunctionBody(locals, probeProjection.getBody(), "    ").join("\n");
			final java = target == backend.source.SourceNativeTarget.Java;
			final harness = "class Probe {\n"
				+ "  static int inc(int v) { return v + 1; }\n"
				+ "  static int dbl(int v) { return v * 2; }\n"
				+
				(java ? "  static String tag(int v) { return v == 9 ? \"nine\" : \"other\"; }\n" : "  static string tag(int v) { return v == 9 ? \"nine\" : \"other\"; }\n")
				+ "  static int probe(int x) {\n"
				+ body
				+ "\n  }\n"
				+
				(java ? "  public static void main(String[] args) { System.out.println(probe(9)); }\n" : "  static void Main() { System.Console.WriteLine(probe(9)); }\n")
				+ "}\n";
			final sourcePath = root + (java ? "/Probe.java" : "/Probe.cs");
			sys.io.File.saveContent(sourcePath, harness);
			if (java) {
				M14Stage3RuntimeFixture.observe({command: "javac", arguments: [sourcePath], expected: ""});
				M14Stage3RuntimeFixture.observe({command: "java", arguments: ["-cp", root, "Probe"], expected: "18\n"});
			} else {
				final exePath = root + "/Probe.exe";
				M14Stage3RuntimeFixture.observe({command: "mcs", arguments: ["-out:" + exePath, sourcePath], expected: ""});
				M14Stage3RuntimeFixture.observe({command: "mono", arguments: [exePath], expected: "18\n"});
			}
		}
		Sys.println("SWITCH_EXTRACTOR_JAVA_CS:PASS");

		// 3. C++ Managed emission for shared-cache extractors + enum-wrapped OrExtractorStage with PObject.
		final cppSource = "enum Wrap { W(v:{a:Int}); }\n"
			+ "class Main {\n"
			+ "\tstatic function inc(v:Int):Int return v + 1;\n"
			+ "\tstatic function dbl(v:Int):Int return v * 2;\n"
			+ "\tstatic function probe(w:Wrap):Int {\n"
			+ "\t\treturn switch (w) {\n"
			+ "\t\t\tcase W({a: inc(_) => 99} | {a: dbl(_) => 4}): 42;\n"
			+ "\t\t\tcase W({a: inc(_) => v}): v;\n"
			+ "\t\t};\n"
			+ "\t}\n"
			+ "\tstatic function main() { probe(W({a: 2})); }\n"
			+ "}\n";
		final cppRoot = root + "/cpp_probe";
		sys.FileSystem.createDirectory(cppRoot);
		sys.io.File.saveContent(cppRoot + "/Main.hx", cppSource);
		final cppModule = new ResolvedModule("Main", cppRoot + "/Main.hx", ParserStage.parse(cppSource, cppRoot + "/Main.hx"));
		final cppTyped = TyperStage.typeResolvedModule(cppModule, TyperIndex.build([cppModule]));
		final cppProjection = new backend.cpp.CppTypedProgramProjection(new MacroExpandedProgram([cppTyped], false));
		final cppOwner = cppProjection.requireClass(cppProjection.requireClassIdentity("Main"));
		final cppClasses = new backend.cpp.CppManagedClassStorage(cppProjection);
		final cppEnums = new backend.cpp.CppManagedEnumDescriptors(cppProjection);
		final cppEntries:Array<backend.cpp.CppManagedProgramEmitter.CppManagedProgramFunction> = [
			for (projection in cppOwner.getFunctions()) {
				final name = projection.requireSemanticDeclaration().getSignature().getName();
				{projection: projection, rootSymbol: "generated_" + name, symbolPrefix: "hxhx_function_" + name};
			}
		];
		final cppHeader = new backend.cpp.CppManagedProgramEmitter({
			functions: cppEntries,
			output: [],
			classes: cppClasses,
			casts: cppClasses.casts,
			enums: cppEnums,
			defaultValue: type -> backend.cpp.CppManagedStaticDefault.render(cppProjection, type)
		}).render();
		if (cppHeader.indexOf("generated_probe") < 0)
			throw "C++ managed emitter did not emit probe function for enum-wrapped OR extractor";
		new backend.cpp.CppManagedRuntime().publish(cppRoot);
		sys.io.File.saveContent(cppRoot
			+ "/Generated.hpp",
			'#include "ManagedCallable.hpp"\n'
			+ cppClasses.render()
			+ "\n"
			+ cppEnums.render()
			+ "\n"
			+ cppHeader);
		sys.io.File.saveContent(cppRoot + "/Check.cpp", '#include "Generated.hpp"\nint main() { return 0; }\n');
		final compiler = Sys.getEnv("CXX") == null ? "clang++" : Sys.getEnv("CXX");
		if (Sys.command(Sys.systemName() == "Mac" ? "gtimeout" : "timeout", [
			"90",
			compiler,
			"-std=c++17",
			"-Werror=return-type",
			"-fsyntax-only",
			"-I",
			cppRoot,
			cppRoot + "/Check.cpp"
		]) != 0)
			throw "C++ managed output for enum-wrapped OR extractor failed clang++ syntax check";
		Sys.println("SWITCH_EXTRACTOR_CPP_MANAGED:PASS");
	}

	/** Compare general extractors and nested `PObject` patterns across upstream, Stage3 OCaml, and JS-native. */
	static function checkSwitchExtractors():Void {
		final root = "test/fixtures/stage3_switch_extractors";
		final expected = File.getContent(root + "/expected.stdout");
		M14Stage3RuntimeFixture.observe({command: "node_modules/.bin/haxe", arguments: ["-cp", root, "--run", "Main"], expected: expected});
		Sys.println("SWITCH_EXTRACTOR_UPSTREAM:PASS");
		final path = root + "/Main.hx";
		final typed = M14Stage3RuntimeFixture.typeMain({source: File.getContent(path), path: path, root: root});
		final functions = [for (owner in typed.getTypedClasses()) for (fn in owner.getFunctions()) fn];
		final revisions = [for (fn in functions) CompilerTypedTreeRevision.functionBody(fn)];
		for (fn in functions) {
			final lowered = TypedControlLowering.functionBody(fn);
			if (CompilerTypedTreeRevision.functionBody(lowered) != CompilerTypedTreeRevision.functionBody(TypedControlLowering.functionBody(lowered)))
				throw "repeated extractor lowering changed case execution";
		}
		final executable = EmitterStage.emitToDir(new MacroExpandedProgram([typed], false), ".tmp/stage3-switch-extractors");
		M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: expected});
		Sys.println("SWITCH_EXTRACTOR_NATIVE:PASS");
		final result = BackendRegistry.requireForTarget("js-native")
			.emit(MacroStage.expandProgram([typed], []),
				new BackendContext(".tmp/switch-extractors-js-native", null, "Main", false, new haxe.ds.StringMap<String>()));
		M14Stage3RuntimeFixture.observe({command: "node", arguments: ["--use-strict", result.entryPath], expected: expected});
		Sys.println("SWITCH_EXTRACTOR_JS:PASS");
		for (index in 0...functions.length)
			if (CompilerTypedTreeRevision.functionBody(functions[index]) != revisions[index])
				throw "extractor lowering changed the authored typed source";
	}
}
