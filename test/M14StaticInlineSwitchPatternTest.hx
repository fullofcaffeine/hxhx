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
	- Positive cases (`Main`, `CoercedFloatExpr`, `ClassValueCastAlongsideInline`, `NonInlineStaticFinal`): qualified
	  (`AccessoryName.SETUP_NAME`, `utest.TestData.AccessoryName.TEARDOWN_NAME`,
	  `AccessoryName.setupName`), unqualified in-class `public`/`private` `static inline var`/`final`,
	  non-inline `static final` (`Consts.NON_INLINE_FINAL`),
	  subclass qualified access (`BaseConsts.PUB_TAG` / `BaseConsts.PRIV_TAG`), `@:allow` on class,
	  field, and package, statically imported (`import pkg.Consts.IMPORTED_ONE`, aliased, and
	  wildcard `import pkg.Consts.WildConsts.*`), Int/neg-Int/Float/neg-Float/coerced-Float/Bool/
	  String/folded/same-class-alias/`Null<String>`/untyped `null`, typedef scrutinee, Int matching
	  Float, `POr`/guards/`PObject`/`PArray`/`PCapture`/`Dynamic`, lowercase captures unaffected,
	  ordinary `enum`, `enum abstract` exhaustiveness, `case cast Array:` / `case cast haxe.ds.StringMap:`,
	  and expression-position reads unaffected (`isEnumValue() == false` and `project() == null`).
	- Negative controls: qualified & unqualified type mismatch, Float & coerced-Float on Int,
	  typed `Null<String>` null constant on Int, `enum abstract` `@:to` method rejection and
	  no-`to` rejection on `Int`/`String`, mutable `static var`, getter property `(get, never)`,
	  non-constant `static inline var`, private cross-class
	  access, cross-enum mismatch, qualified enum constructor on `String` and class instance,
	  nonexistent qualified field (`Consts.DOES_NOT_EXIST`), payload extraction on a constant, and
	  unqualified inherited static non-resolution (`UnqualifiedInheritedStatic`).
	- `TyInlineFieldConstants` safety edges: `/ 0`, `% 0`, non-finite float (`1e308 * 10.0`), cyclic
	  same-class aliases (`A = B; B = A`), unary `-0.0` / `-(-1.5)`, and `String + Int`.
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
		final expectedCast = run("node_modules/.bin/haxe", ["-cp", ROOT, "-main", "ClassValueCastAlongsideInline", "--interp"]);
		require(expectedCast == "array,stringMap,other,setup\n", "upstream ClassValueCastAlongsideInline output changed:\n" + expectedCast);
		requireUpstreamError("QualifiedTypeMismatch", "Int should be String");
		requireUpstreamError("UnqualifiedTypeMismatch", "Int should be String");
		requireUpstreamError("FloatOnInt", "Float should be Int");
		requireUpstreamError("CoercedFloatOnInt", "Float should be Int");
		requireUpstreamError("NullTypedOnInt", "Null<String> should be Int");
		requireUpstreamError("EnumAbstractToMethod", "Code should be String");
		requireUpstreamError("EnumAbstractNoToInt", "StrictIntEnum should be Int");
		requireUpstreamError("EnumAbstractNoToString", "StrictEnumForStr should be String");
		requireUpstreamError("MutableStaticVar", "Only inline or read-only (default, never) fields can be used as a pattern");
		requireUpstreamError("GetterPropertyPattern", "Unrecognized pattern");
		requireUpstreamError("NonConstantInline", "Unrecognized pattern");
		requireUpstreamError("CrossEnumMismatch", "SecondEnum should be FirstEnum");
		requireUpstreamError("EnumOnString", "SampleColor should be String");
		requireUpstreamError("EnumOnClass", "SampleKind should be HolderObj");
		requireUpstreamError("MissingFieldPattern", "Only inline or read-only (default, never) fields can be used as a pattern");
		requireUpstreamError("PayloadOnConstant", "Unrecognized pattern");
		requireUpstreamError("UnqualifiedInheritedStatic", "Unknown identifier : PUB_TAG");

		final mainTyped = typeModule("Main");
		typeModule("CoercedFloatExpr");
		typeModule("ClassValueCastAlongsideInline");
		typeModule("NonInlineStaticFinal");
		verifyConstantModelAndDependencyInvalidation(mainTyped.index);
		verifyInlineFieldConstantSafetyEdges();
		verifyUnqualifiedInheritedStaticNotResolved();
		requireRejected("QualifiedTypeMismatch", "Int should be String");
		requireRejected("UnqualifiedTypeMismatch", "Int should be String");
		requireRejected("FloatOnInt", "Float should be Int");
		requireRejected("CoercedFloatOnInt", "Float should be Int");
		requireRejected("NullTypedOnInt", "Null<String> should be Int");
		requireRejected("EnumAbstractToMethod", "Code should be String");
		requireRejected("EnumAbstractNoToInt", "StrictIntEnum should be Int");
		requireRejected("EnumAbstractNoToString", "StrictEnumForStr should be String");
		requireRejected("MutableStaticVar", "Only inline or read-only (default, never) fields can be used as a pattern");
		requireRejected("GetterPropertyPattern", "Only inline or read-only (default, never) fields can be used as a pattern");
		requireRejected("NonConstantInline", "Unrecognized pattern");
		requireRejected("PrivateCrossClass", "Cannot access private field SECRET");
		requireRejected("CrossEnumMismatch", "Invalid enum pattern SecondEnum.Beta: constructor belongs to another enum");
		requireRejected("EnumOnString", "Invalid enum pattern SampleColor.Red: constructor belongs to another enum");
		requireRejected("EnumOnClass", "Invalid enum pattern SampleKind.Alpha: constructor belongs to another enum");
		requireRejected("MissingFieldPattern", "Consts has no field DOES_NOT_EXIST");
		requireRejected("PayloadOnConstant", "Unrecognized pattern");

		// Verify `--no-output` typing rejects invalid patterns without reaching backend emission.
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "QualifiedTypeMismatch"], "Int should be String");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "CoercedFloatOnInt"], "Float should be Int");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "NullTypedOnInt"], "Null<String> should be Int");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "EnumAbstractToMethod"], "Code should be String");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "EnumAbstractNoToInt"], "StrictIntEnum should be Int");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "EnumAbstractNoToString"], "StrictEnumForStr should be String");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "EnumOnString"], "Invalid enum pattern SampleColor.Red");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "EnumOnClass"], "Invalid enum pattern SampleKind.Alpha");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "MissingFieldPattern"], "Consts has no field DOES_NOT_EXIST");
		requireCompileRejected(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "PayloadOnConstant"], "Unrecognized pattern");
		compile(["--hxhx-no-run", "--no-output", "-cp", ROOT, "-main", "NonInlineStaticFinal"]);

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
		final expectedNonInline = run("node_modules/.bin/haxe", ["-cp", ROOT, "-main", "NonInlineStaticFinal", "--interp"]);
		compile([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			out + "/js-non-inline",
			"-cp",
			ROOT,
			"-main",
			"NonInlineStaticFinal",
			"--js",
			out + "/js-non-inline/out.js"
		]);
		final jsNonInlineOut = run("node", [out + "/js-non-inline/out.js"]);
		require(jsNonInlineOut == expectedNonInline, "js-native NonInlineStaticFinal output differs from upstream:\n" + jsNonInlineOut);
		// Class-value `case cast Array:` / `case cast haxe.ds.StringMap:` is a typing seam
		// (backends do not yet lower class-value cast patterns, haxe_ocaml-lncpt): verify full
		// `--no-output` typing succeeds alongside `AccessoryName.SETUP_NAME`.
		compile([
			"--hxhx-no-run",
			"--no-output",
			"-cp",
			ROOT,
			"-main",
			"ClassValueCastAlongsideInline"
		]);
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

	/** Verify `TyInlineFieldConstants` safety edges: `/ 0`, `% 0`, overflow, cycles, `-0.0`, `-(-1.5)`, `String + Int`. */
	static function verifyInlineFieldConstantSafetyEdges():Void {
		final source = [
			"class SafetyEdges {",
			"\tpublic static inline var DIV_ZERO = 1 / 0;",
			"\tpublic static inline var MOD_ZERO_INT = 1 % 0;",
			"\tpublic static inline var MOD_ZERO_FLOAT = 1.0 % 0.0;",
			"\tpublic static inline var NON_FINITE = 1e308 * 10.0;",
			"\tpublic static inline var CYCLE_A = CYCLE_B;",
			"\tpublic static inline var CYCLE_B = CYCLE_A;",
			"\tpublic static inline var NEG_ZERO = -0.0;",
			"\tpublic static inline var DOUBLE_NEG = -(-1.5);",
			'\tpublic static inline var STR_PLUS_INT = "v" + 1;',
			"}"
		].join("\n");
		final module = new ResolvedModule("SafetyEdges", "SafetyEdges.hx", ParserStage.parse(source, "SafetyEdges.hx"));
		final index = TyperIndex.build([module]);
		final cls = index.getByFullName("SafetyEdges");
		require(cls != null, "expected SafetyEdges in index");
		for (unsafeName in ["DIV_ZERO", "MOD_ZERO_INT", "MOD_ZERO_FLOAT", "NON_FINITE", "CYCLE_A", "CYCLE_B"]) {
			final field = cls.fieldInfo(unsafeName);
			require(field != null, "missing field " + unsafeName);
			require(!field.getConstant().hasResolvedValue() && field.getConstant().getKind().match(Ordinary),
				unsafeName + " must remain Ordinary (unresolved), got: " + field.getConstant().getCanonicalIdentity());
		}
		final negZero = cls.fieldInfo("NEG_ZERO").getConstant();
		require(negZero.getKind().match(FloatValue("-0.0")), "NEG_ZERO must normalize to FloatValue(\"-0.0\"), got: " + negZero.getCanonicalIdentity());
		final dblNeg = cls.fieldInfo("DOUBLE_NEG").getConstant();
		require(dblNeg.getKind().match(FloatValue("1.5")), "DOUBLE_NEG must normalize to FloatValue(\"1.5\"), got: " + dblNeg.getCanonicalIdentity());
		final strPlusInt = cls.fieldInfo("STR_PLUS_INT").getConstant();
		require(strPlusInt.getKind().match(StringValue("v1")), "STR_PLUS_INT must fold to StringValue(\"v1\"), got: " + strPlusInt.getCanonicalIdentity());
	}

	/** Verify `TyNamedPatternResolver` does NOT resolve unqualified inherited static fields in `Sub extends Base`. */
	static function verifyUnqualifiedInheritedStaticNotResolved():Void {
		final typed = typeModule("UnqualifiedInheritedStatic").module;
		var checked = false;
		for (cls in typed.getTypedClasses()) {
			if (HxClassDecl.getName(cls.getSourceDeclaration()) != "UnqualifiedInheritedStatic")
				continue;
			for (fn in cls.getFunctions()) {
				if (HxFunctionDecl.getName(fn.getSourceDeclaration()) != "check")
					continue;
				final projection = TypedBodySource.functionProjection(fn);
				final names = new Array<HxSwitchPattern>();
				TypedBackendSourceWalk.functionDeclaration(projection.getDeclaration(),
					expression -> TypedBackendNamedPattern.inExpression(expression, names.push),
					statement -> TypedBackendNamedPattern.inStatement(statement, names.push));
				require(names.length == 1 && names[0].match(PEnumValue("PUB_TAG")), "expected PUB_TAG pattern in UnqualifiedInheritedStatic.check");
				require(projection.findNamedPattern(names[0]) == null, "unqualified inherited static PUB_TAG must NOT resolve in subclass");
				checked = true;
			}
		}
		require(checked, "did not inspect UnqualifiedInheritedStatic.check");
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
