import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.io.File;

/**
	Switch patterns referencing ordinary class `static inline var` / `static inline final`
	constants type, invalidate dependencies, and execute as in Haxe 4.3.7 (`haxe_ocaml-9sj5p.8`).
	Fixture: `test/fixtures/static_inline_switch_pattern`.

	Why
	- Real Haxe libraries (notably `utest.TestData.AccessoryName.SETUP_NAME`) switch directly on
	  qualified and unqualified `static inline` constants on ordinary classes.
	- Previously `TyNamedPatternResolver` only recognized `enum abstract` values
	  (`field.getConstant().isEnumValue()`), leaving class `static inline` patterns unresolved and
	  unvalidated.

	What
	- Positive cases (`Main`): qualified (`AccessoryName.SETUP_NAME`, `utest.TestData.AccessoryName.TEARDOWN_NAME`,
	  `AccessoryName.setupName`), unqualified in-class `public`/`private` `static inline var`/`final`,
	  statically imported (`import pkg.Consts.IMPORTED_ONE`, aliased, and wildcard `import pkg.Consts.WildConsts.*`),
	  Int/neg-Int/Float/neg-Float/coerced-Float/Bool/String/folded/same-class-alias/`Null<String>`,
	  typedef scrutinee, Int constant matching Float scrutinee, `POr`/guards/`PObject`/`PArray`/`PCapture`/`Dynamic`,
	  lowercase capture variables unaffected, ordinary `enum` and `enum abstract` switches unaffected
	  (including enum-abstract exhaustiveness via class `static inline` constants), and expression-position
	  reads unaffected (`isEnumValue() == false` and `project() == null`).
	- Negative controls: qualified & unqualified type mismatch, Float & coerced-Float on Int,
	  mutable `static var`, getter property `(get, never)`, non-inline `static final` fail-closed,
	  non-constant `static inline var`, private cross-class access, cross-enum mismatch, and
	  payload extraction on a constant.
	- Dependency invalidation: editing a class `static inline` constant invalidates consumer modules
	  via `ConstantValue` edges while leaving unrelated modules unaffected.
**/
class M14StaticInlineSwitchPatternTest {
	static inline final ROOT = "test/fixtures/static_inline_switch_pattern";

	static function main():Void {
		final expected = run("node_modules/.bin/haxe", ["-cp", ROOT, "-main", "Main", "--interp"]);
		require(expected == File.getContent(ROOT + "/expected.stdout"), "the fixture's expected.stdout no longer matches upstream Haxe:\n" + expected);
		final expectedExpr = run("node_modules/.bin/haxe", ["-cp", ROOT, "-main", "CoercedFloatExpr", "--interp"]);
		require(expectedExpr == "true\n", "upstream CoercedFloatExpr output changed:\n" + expectedExpr);
		requireUpstreamError("QualifiedTypeMismatch", "Int should be String");
		requireUpstreamError("UnqualifiedTypeMismatch", "Int should be String");
		requireUpstreamError("FloatOnInt", "Float should be Int");
		requireUpstreamError("CoercedFloatOnInt", "Float should be Int");
		requireUpstreamError("MutableStaticVar", "Only inline or read-only (default, never) fields can be used as a pattern");
		requireUpstreamError("GetterPropertyPattern", "Unrecognized pattern");
		requireUpstreamError("NonConstantInline", "Unrecognized pattern");
		requireUpstreamError("CrossEnumMismatch", "SecondEnum should be FirstEnum");
		requireUpstreamError("PayloadOnConstant", "Unrecognized pattern");

		final mainTyped = typeModule("Main");
		typeModule("CoercedFloatExpr");
		verifyConstantModelAndDependencyInvalidation(mainTyped.index);
		requireRejected("QualifiedTypeMismatch", "Int should be String");
		requireRejected("UnqualifiedTypeMismatch", "Int should be String");
		requireRejected("FloatOnInt", "Float should be Int");
		requireRejected("CoercedFloatOnInt", "Float should be Int");
		requireRejected("MutableStaticVar", "Only inline or read-only (default, never) fields can be used as a pattern");
		requireRejected("GetterPropertyPattern", "Only inline or read-only (default, never) fields can be used as a pattern");
		requireRejected("NonInlineStaticFinal", "Non-inline static final");
		requireRejected("NonConstantInline", "Unrecognized pattern");
		requireRejected("PrivateCrossClass", "Cannot access private field SECRET");
		requireRejected("CrossEnumMismatch", "Invalid enum pattern SecondEnum.Beta: constructor belongs to another enum");
		requireRejected("PayloadOnConstant", "Unrecognized pattern");

		// Verify `--no-output` typing rejects invalid patterns without reaching backend emission.
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "QualifiedTypeMismatch"], "Int should be String");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "CoercedFloatOnInt"], "Float should be Int");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "NonInlineStaticFinal"], "Non-inline static final");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "PayloadOnConstant"], "Unrecognized pattern");

		final out = ".tmp/m14-static-inline-switch-pattern";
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
		final jsOut = run("node", [out + "/js/out.js"]);
		require(jsOut == expected, "js-native output differs from upstream:\nExpected:\n" + expected + "\nActual:\n" + jsOut);
		compile([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			out + "/js-expr",
			"-cp",
			ROOT,
			"-main",
			"CoercedFloatExpr",
			"--js",
			out + "/js-expr/out.js"
		]);
		final jsExprOut = run("node", [out + "/js-expr/out.js"]);
		require(jsExprOut == expectedExpr, "js-native CoercedFloatExpr output differs from upstream:\n" + jsExprOut);
		compile(["--hxhx-no-run", "--hxhx-out", out + "/stage3", "-cp", ROOT, "-main", "Main"]);
		final nativeOut = run(out + "/stage3/out.exe", []);
		require(nativeOut == expected, "Stage3 native output differs from upstream:\nExpected:\n" + expected + "\nActual:\n" + nativeOut);
		Sys.println("M14_STATIC_INLINE_SWITCH_PATTERN:PASS");
	}

	static function verifyConstantModelAndDependencyInvalidation(index:TyperIndex):Void {
		final consts = index.getByFullName("pkg.Consts");
		require(consts != null, "expected pkg.Consts in index");
		final coerced = consts.fieldInfo("COERCED_FLOAT");
		require(coerced != null, "expected pkg.Consts.COERCED_FLOAT");
		require(!coerced.getConstant().isEnumValue(), "ordinary class static inline constant must not report isEnumValue() == true");
		require(coerced.getConstant().hasResolvedValue(), "expected resolved constant for COERCED_FLOAT");
		require(coerced.getConstant().project() == null, "ordinary class static inline constant must keep project() == null");
		require(coerced.getConstant().getKind().match(FloatValue("1.0")), "COERCED_FLOAT must normalize to FloatValue(\"1.0\")");

		function buildInlineProgram(value:String):{modules:Array<TypedModule>, index:TyperIndex} {
			final sources = [
				{path: "Accessory", source: 'class Accessory { public static inline var SETUP_NAME = "' + value + '"; }'},
				{
					path: "Consumer",
					source: 'class Consumer { static function check(s:String):Int return switch (s) { case Accessory.SETUP_NAME: 1; case _: 0; }; }'
				},
				{path: "Unrelated", source: 'class Unrelated {}'}
			];
			final resolved = [
				for (source in sources)
					new ResolvedModule(source.path, source.path + ".hx", ParserStage.parse(source.source, source.path + ".hx"))
			];
			final progIndex = TyperIndex.build(resolved);
			final loader = new ModuleLoader(["."], new haxe.ds.StringMap<String>(), progIndex, _ -> false);
			loader.markResolvedAlready(resolved);
			return {
				modules: [
					for (module in resolved)
						TyperStage.typeResolvedModule(module, progIndex, loader, true)
				],
				index: progIndex
			};
		}

		final before = buildInlineProgram("setup");
		final snapshot = CompilerDependencyCollector.collect(before.modules, before.index);
		final edges = snapshot.getEdges()
			.filter(edge -> edge.consumerModule == "Consumer" && edge.providerModule == "Accessory" && edge.kind == ConstantValue);
		require(edges.length == 1, "expected ConstantValue dependency edge for class static inline switch pattern");
		final after = buildInlineProgram("setup_v2");
		final comparison = CompilerDependencyInvalidator.compare(snapshot, CompilerDependencyCollector.collect(after.modules, after.index));
		require(comparison.isAffected("Consumer") && !comparison.isAffected("Unrelated"),
			"editing class static inline switch constant must invalidate Consumer only");
	}

	static function typeModule(name:String):{module:TypedModule, index:TyperIndex} {
		final std = stdRoot();
		final defines = new haxe.ds.StringMap<String>();
		for (define in ["eval", "interp", "sys", "haxe4"])
			defines.set(define, "1");
		final path = ROOT + "/" + name + ".hx";
		final module = new ResolvedModule(name, path, ParserStage.parse(HxConditionalCompilation.filterSource(File.getContent(path), defines), path));
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader([ROOT, std + "/eval/_std", std], defines, index);
		loader.markResolvedAlready([module]);
		final typed = TyperStage.typeResolvedModule(module, index, loader, true);
		return {module: typed, index: index};
	}

	static function requireRejected(name:String, message:String):Void {
		try {
			typeModule(name);
		} catch (error:TyperError) {
			final text = error.toString();
			require(text.indexOf(message) >= 0, name + " was rejected with another error: " + text);
			return;
		}
		throw name + " was accepted; expected rejection with `" + message + "`";
	}

	static function requireCompileRejected(arguments:Array<String>, message:String):Void {
		final request = CompilationRequestContext.server(1);
		final code = Stage3Compiler.runRequest(arguments, request);
		final output = new StringBuf();
		for (event in request.output.events())
			output.add(event.text);
		request.close(code == 0);
		final text = output.toString();
		require(code != 0 && text.indexOf(message) >= 0,
			"expected hxhx compile ("
			+ arguments.join(" ")
			+ ") to fail with `"
			+ message
			+ "`, got exit="
			+ code
			+ ":\n"
			+ text);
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
