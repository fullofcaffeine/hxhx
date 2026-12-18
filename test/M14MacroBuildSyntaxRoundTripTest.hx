import haxe.ds.StringMap;
import haxe.macro.Expr;
import hxhx.macro.MacroBuildFieldsExport;
import hxhx.macro.MacroDefinitionImport;
import hxhxmacrohost.MacroSyntaxWire;

/**
	End-to-end build-macro syntax round-trip tests covering Blockers #1-#6 of `haxe_ocaml-9sj5p.8`:

	1. Suffixed integer & float literals (`7i32`, `-1i32`, `0xFFFFFFFFi64`, `0xFFFFFFFFu32`,
	   `7.0f64`, `.0f64`, `7e+0f64`) across `MacroSyntaxExport -> MacroSyntaxWire ->
	   MacroSyntaxImport -> TyperStage`.
	2. Spread call arguments (`OpSpread` / `__hxhx_spread`) and `...rest` method/local signatures
	   (preventing `haxe.Rest<haxe.Rest<T>>` double-wrapping and `opt = true` corruption).
	3. Expression metadata with arguments (`@foo("a") b`, `@bar("1", "foo") null`,
	   `@foo("a, b") b`, `@:pure(false) function wrap(_) return []`).
	4. Generic local functions (`function ref<T>(x:T):{v:T}`, constrained `function show<T:String>`,
	   multi-constraint/default/meta `TypeParamDecl`, and nested expression-block declarations).
	5. Arrow-function trace calls (`x -> trace(x)`), exporting `HxParser`'s `__hxhx_trace_at_<line>`
	   marker cleanly as public `trace(...)` and typing identically on re-import.
	6. Structure and structure-extension type quotations (`macro : { > Foo, > Bar, baz: Int, qux: Int }`,
	   `macro : { ?opt: String, fn: Int -> Bool }`, declaration-form fields, metadata, and splices)
	   in `MacroTypeQuotation` and full build-field round-trip.
**/
class M14MacroBuildSyntaxRoundTripTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw "M14MacroBuildSyntaxRoundTripTest failed: " + message;
	}

	static function requireEqual(actual:String, expected:String, label:String):Void {
		if (actual != expected)
			throw "M14MacroBuildSyntaxRoundTripTest failed (" + label + "):\n  expected: " + expected + "\n  actual:   " + actual;
	}

	static function requireFailure(label:String, prefix:String, fragment:String, action:Void->Void):Void {
		var caught:Null<String> = null;
		try {
			action();
		} catch (error:String) {
			caught = error;
		} catch (error:TyperError) {
			caught = error.message;
		}
		require(caught != null, label + ": expected failure containing `" + fragment + "`, succeeded");
		require(StringTools.startsWith(caught, prefix) && caught.indexOf(fragment) >= 0,
			label
			+ ": expected failure starting with `"
			+ prefix
			+ "` containing `"
			+ fragment
			+ "`, got `"
			+ caught
			+ "`");
	}

	/** Round-trip a whole class through `ParserStage.parse -> MacroBuildFieldsExport -> MacroSyntaxWire -> MacroDefinitionImport`. */
	static function roundTripClass(source:String, file:String):{
		parsed:ParsedModule,
		exported:Array<Field>,
		imported:{functions:Array<HxFunctionDecl>, fields:Array<HxFieldDecl>},
		rebuiltModule:ResolvedModule
	} {
		final parsed = ParserStage.parse(source, file);
		final decl = parsed.getDecl();
		final cls = HxModuleDecl.getMainClass(decl);
		final exported = MacroBuildFieldsExport.exportClass(cls, file);
		final encoded = MacroSyntaxWire.encodeBuildResult(exported);
		final wired = MacroSyntaxWire.decodeBuildResult(encoded);
		require(wired != null && wired.length == exported.length, file + ": build result wire round-trip changed field count");
		final imported = MacroDefinitionImport.importBuildFields(wired, HxClassDecl.getName(cls), file);
		final rebuiltClass = new HxClassDecl(HxClassDecl.getName(cls), HxClassDecl.getHasStaticMain(cls), imported.functions, imported.fields,
			HxClassDecl.getExtendsPath(cls), HxClassDecl.getMetadata(cls), HxClassDecl.getIsInterface(cls), HxClassDecl.getImplementsPaths(cls),
			HxClassDecl.getVisibility(cls), HxClassDecl.getInterfaceExtendsPaths(cls), HxClassDecl.getIsExtern(cls), HxClassDecl.getEnumDeclaration(cls),
			HxClassDecl.getTypeParameters(cls), HxClassDecl.getSourceRange(cls));
		final rebuiltClasses = new Array<HxClassDecl>();
		for (existing in HxModuleDecl.getClasses(decl)) {
			if (HxClassDecl.getName(existing) == HxClassDecl.getName(cls)) {
				rebuiltClasses.push(rebuiltClass);
			} else if (HxClassDecl.getEnumDeclaration(existing) != null) {
				rebuiltClasses.push(existing);
			} else {
				final otherExported = MacroBuildFieldsExport.exportClass(existing, file);
				final otherWired = MacroSyntaxWire.decodeBuildResult(MacroSyntaxWire.encodeBuildResult(otherExported));
				final otherImported = MacroDefinitionImport.importBuildFields(otherWired, HxClassDecl.getName(existing), file);
				rebuiltClasses.push(new HxClassDecl(HxClassDecl.getName(existing), HxClassDecl.getHasStaticMain(existing), otherImported.functions,
					otherImported.fields, HxClassDecl.getExtendsPath(existing), HxClassDecl.getMetadata(existing), HxClassDecl.getIsInterface(existing),
					HxClassDecl.getImplementsPaths(existing), HxClassDecl.getVisibility(existing), HxClassDecl.getInterfaceExtendsPaths(existing),
					HxClassDecl.getIsExtern(existing), HxClassDecl.getEnumDeclaration(existing), HxClassDecl.getTypeParameters(existing),
					HxClassDecl.getSourceRange(existing)));
			}
		}
		final rebuiltDecl = new HxModuleDecl(HxModuleDecl.getPackagePath(decl), HxModuleDecl.getDirectives(decl), rebuiltClass, rebuiltClasses,
			HxModuleDecl.getHeaderOnly(decl), HxModuleDecl.getHasToplevelMain(decl), HxModuleDecl.getTypedefs(decl));
		final modulePath = HxModuleDecl.getPackagePath(decl).length == 0 ? HxClassDecl.getName(cls) : HxModuleDecl.getPackagePath(decl)
			+ "."
			+ HxClassDecl.getName(cls);
		final rebuiltModule = new ResolvedModule(modulePath, file, new ParsedModule(source, rebuiltDecl, file));
		return {
			parsed: parsed,
			exported: exported,
			imported: imported,
			rebuiltModule: rebuiltModule
		};
	}

	/** Type one or more round-tripped `ResolvedModule`s with the real standard library loader and `TyperStage`. */
	static function typeModules(modules:Array<ResolvedModule>):Array<TypedModule> {
		final arguments = hxhx.Stage1Compiler.Stage1Args.parse(["-cp", "test", "-main", ResolvedModule.getModulePath(modules[0])], true);
		final standardRoot = haxe.io.Path.removeTrailingSlashes(hxhx.Stage1Compiler.Stage1Args.getStandardLibraryRoot(arguments));
		final defines = new StringMap<String>();
		for (name in ["eval", "interp", "sys", "haxe4"])
			defines.set(name, "1");
		final index = TyperIndex.buildHeaders([]);
		final loader = new ModuleLoader([standardRoot + "/eval/_std", standardRoot], defines, index);
		loader.markResolvedAlready(modules);
		for (module in modules) {
			loader.prepareSignatureDependencies(module);
			index.publishResolvedModule(module);
		}
		return [
			for (module in modules)
				TyperStage.typeResolvedModule(module, index, loader, true)
		];
	}

	/** Exact expression round-trip through `MacroSyntaxExport -> MacroSyntaxWire -> MacroSyntaxImport`. */
	static function roundTripExpr(expression:HxExpr, file:String):{exported:Expr, imported:HxExpr} {
		final positions = new MacroSyntaxPositions(file);
		final exported = new MacroSyntaxExport(positions).quotation(expression, {file: file, min: 0, max: 0});
		final payload = MacroSyntaxWire.encodeResult(exported);
		final decoded = MacroSyntaxWire.decodeResult(payload);
		final imported = new MacroSyntaxImport(positions).result(decoded);
		return {exported: exported, imported: imported};
	}

	static function testBlocker1NumericSuffixes():Void {
		final file = "NumericSuffixRoundTrip.hx";
		final source = [
			"class NumericSuffixRoundTrip {",
			"	static function same<T>(a:T, b:T):Bool return a == b;",
			"	public function testIntSuffixes():Bool {",
			"		final a:Int = 7i32;",
			"		final b:Int = -7i32;",
			"		final c:Int = -1i32;",
			"		final d:UInt = -1u32;",
			"		final e:haxe.Int64 = 3000000000000i64;",
			"		final f:haxe.Int64 = 9223372036854775807i64;",
			"		return same(a, 7) && same(b, -7) && same(c, -1) && same(d, (-1 : UInt)) && (e != f);",
			"	}",
			"	public function testHexSuffixes():Bool {",
			"		final a:Int = 0xFFFFFFFFi32;",
			"		final b:UInt = 0xFFFFFFFFu32;",
			"		final c:haxe.Int64 = 0xFFFFFFFFi64;",
			"		final d:haxe.Int64 = 0xFFFFFFFFFFFFFFFFi64;",
			"		final e:haxe.Int64 = 0x7FFFFFFFFFFFFFFFi64;",
			"		return same(a, -1) && same(b, (0xFFFFFFFF : UInt)) && (c != d) && (d != e);",
			"	}",
			"	public function testFloatSuffixes():Bool {",
			"		final a:Float = 7.0f64;",
			"		final b:Float = -7.0f64;",
			"		final c:Float = 1f64;",
			"		final d:Float = .0f64;",
			"		final e:Float = 7e+0f64;",
			"		final f:Float = 7.0e+0f64;",
			"		return same(a, 7.0) && same(b, -7.0) && (c is Float) && same(d, 0.0) && same(e, f);",
			"	}",
			"}"
		].join("\n");
		final result = roundTripClass(source, file);
		typeModules([result.rebuiltModule]);

		// Verify exact `HxParser -> MacroSyntaxExport -> MacroSyntaxImport` identity on suffixed
		// integer literals and macro-quoted suffixed float literals (`__hxhx_int_literal` /
		// `__hxhx_float_literal`).
		for (exprText in ["7i32", "-1i32", "0xFFFFFFFFi64", "0xFFFFFFFFu32", "3000000000000i64"]) {
			final parsed = HxParser.parseCompleteExprText(exprText, false, false, file);
			final rt = roundTripExpr(parsed, file);
			requireEqual(TypedBodyFingerprint.exactExpression(rt.imported), TypedBodyFingerprint.exactExpression(parsed),
				"exact suffixed int round-trip for `" + exprText + "`");
		}

		// Verify macro-returned `CFloat(raw, "f64")` imports to `__hxhx_float_literal(raw, "f64")`,
		// round-trips identically through `MacroSyntaxExport`, AND types as `Float` in `TyperStage`.
		final p:Position = {file: file, min: 0, max: 0};
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(file));
		for (rawFloat in ["7.0", ".0", "1", "7e+0", "7.0e+0", "-7.0"]) {
			final importedFloat = importer.result({expr: EConst(CFloat(rawFloat, "f64")), pos: p});
			switch importedFloat {
				case ECall(EIdent("__hxhx_float_literal"), [EString(raw), EString(suffix)]):
					requireEqual(raw, rawFloat, "suffixed float raw text");
					requireEqual(suffix, "f64", "suffixed float suffix");
				case other:
					throw "expected __hxhx_float_literal for " + rawFloat + "f64, got " + Std.string(other);
			}
			final reExported = new MacroSyntaxExport(new MacroSyntaxPositions(file)).quotation(importedFloat, p);
			switch reExported.expr {
				case EConst(CFloat(raw, suffix)):
					requireEqual(raw, rawFloat, "re-exported float raw text");
					requireEqual(suffix, "f64", "re-exported float suffix");
				case other:
					throw "expected CFloat on re-export, got " + Std.string(other);
			}
		}

		// Verify a build-macro-synthesized method returning `CFloat("7.0", "f64")` and `CInt("-1", "i32")`
		// types cleanly in `TyperStage`.
		final synthFields:Array<Field> = [
			{
				name: "fromMacroFloat",
				doc: null,
				access: [APublic, AStatic],
				kind: FFun({
					args: [],
					ret: TPath({pack: [], name: "Float", params: []}),
					expr: {expr: EReturn({expr: EConst(CFloat("7.0", "f64")), pos: p}), pos: p},
					params: []
				}),
				pos: p,
				meta: []
			},
			{
				name: "fromMacroNegInt",
				doc: null,
				access: [APublic, AStatic],
				kind: FFun({
					args: [],
					ret: TPath({pack: [], name: "Int", params: []}),
					expr: {expr: EReturn({expr: EConst(CInt("-1", "i32")), pos: p}), pos: p},
					params: []
				}),
				pos: p,
				meta: []
			}
		];
		final synthImported = MacroDefinitionImport.importBuildFields(synthFields, "SynthSuffix", "SynthSuffix.hx");
		final synthCls = new HxClassDecl("SynthSuffix", false, synthImported.functions, synthImported.fields);
		final synthDecl = new HxModuleDecl("", [], synthCls, [synthCls], false, false);
		typeModules([
			new ResolvedModule("SynthSuffix", "SynthSuffix.hx", new ParsedModule("", synthDecl, "SynthSuffix.hx"))
		]);

		// Verify invalid float suffix fails in `TyperStage` matching upstream Haxe 4.3.7.
		final badFloatFields:Array<Field> = [
			{
				name: "badFloat",
				doc: null,
				access: [APublic, AStatic],
				kind: FFun({
					args: [],
					ret: TPath({pack: [], name: "Float", params: []}),
					expr: {expr: EReturn({expr: EConst(CFloat("7.0", "f32")), pos: p}), pos: p},
					params: []
				}),
				pos: p,
				meta: []
			}
		];
		final badFloatImported = MacroDefinitionImport.importBuildFields(badFloatFields, "BadFloatSuffix", "BadFloatSuffix.hx");
		final badFloatCls = new HxClassDecl("BadFloatSuffix", false, badFloatImported.functions, badFloatImported.fields);
		final badFloatDecl = new HxModuleDecl("", [], badFloatCls, [badFloatCls], false, false);
		requireFailure("invalid float suffix in TyperStage", "", "f32 is not a valid float suffix", () -> {
			typeModules([
				new ResolvedModule("BadFloatSuffix", "BadFloatSuffix.hx", new ParsedModule("", badFloatDecl, "BadFloatSuffix.hx"))
			]);
		});

		// Verify malformed suffixed literals fail closed in `MacroSyntaxImport`.
		requireFailure("empty int suffix", "macro syntax import:", "suffix is empty", () -> importer.result({expr: EConst(CInt("7", "")), pos: p}));
		requireFailure("invalid suffixed int digits", "macro syntax import:", "not a valid Int",
			() -> importer.result({expr: EConst(CInt("0x", "i64")), pos: p}));
		requireFailure("empty float suffix", "macro syntax import:", "suffix is empty", () -> importer.result({expr: EConst(CFloat("7.0", "")), pos: p}));
		requireFailure("invalid suffixed float digits", "macro syntax import:", "not a valid Float",
			() -> importer.result({expr: EConst(CFloat("not_a_float", "f64")), pos: p}));
	}

	static function testBlocker2RestAndSpread():Void {
		final file = "RestAndSpreadRoundTrip.hx";
		final source = [
			"import haxe.Rest;",
			"class RestAndSpreadRoundTrip {",
			"	public function new() {}",
			"	function instanceRest(...r:Int):Array<Int> {",
			"		return r.toArray();",
			"	}",
			"	static function staticRest(...r:Int):Array<Int> {",
			"		return r.toArray();",
			"	}",
			"	function untypedRest(...r):Int {",
			"		return r.length;",
			"	}",
			"	public function testSpreadAndClosures():Array<Int> {",
			"		function rest(...r:Int):Array<Int> {",
			"			return r.toArray();",
			"		}",
			"		function spreadRest(...r:Int):Array<Int> {",
			"			return rest(...r);",
			"		}",
			"		function restArr(...r:Array<Int>):Array<Array<Int>> {",
			"			return r.toArray();",
			"		}",
			"		function restObj(...r:{f:Int}):Array<{f:Int}> {",
			"			return r.toArray();",
			"		}",
			"		var a = rest(...[1, 2, 3]);",
			"		var b = spreadRest(3, 2, 1);",
			"		var c = new RestParent(...[1, 2, 3]).ctorArgs.toArray();",
			"		var d = new RestChild(4, 5).methodWithRest(7, 8).toArray();",
			"		var fn:(...r:Int) -> Array<Int> = staticRest;",
			"		var e = fn(1, 2, 3);",
			"		var f = fn(...[1, 2, 3]);",
			"		fn = instanceRest;",
			"		var g = fn(3, 2, 1);",
			"		var h = fn(...[3, 2, 1]);",
			"		var arrCount = restArr([1], [2]).length + restObj({f: 1}).length + untypedRest(1, 2);",
			"		return a.length + b.length + c.length + d.length + e.length + f.length + g.length + h.length + arrCount > 0 ? a : b;",
			"	}",
			"}",
			"private class RestParent {",
			"	public final ctorArgs:Rest<Int>;",
			"	public function new(...rest:Int) {",
			"		ctorArgs = rest;",
			"	}",
			"	public function methodWithRest(...rest:Int):Rest<Int> {",
			"		return rest;",
			"	}",
			"}",
			"private class RestChild extends RestParent {",
			"	public function new(...rest:Int) {",
			"		super(...rest.append(999));",
			"	}",
			"	override public function methodWithRest(...rest:Int):Rest<Int> {",
			"		return super.methodWithRest(...rest.append(999));",
			"	}",
			"}"
		].join("\n");
		final result = roundTripClass(source, file);

		// Verify exported `Field` signatures for `instanceRest`, `staticRest`, and `untypedRest`:
		// single `haxe.Rest<T>` (NOT `haxe.Rest<haxe.Rest<T>>`) and `opt == false`.
		final printer = new haxe.macro.Printer();
		for (expectedName in ["instanceRest", "staticRest", "untypedRest"]) {
			var foundField:Null<Field> = null;
			for (field in result.exported)
				if (field.name == expectedName)
					foundField = field;
			require(foundField != null, "missing exported rest method `" + expectedName + "`");
			switch foundField.kind {
				case FFun(fn):
					require(fn.args.length == 1, expectedName + ": expected 1 arg");
					require(fn.args[0].opt == false, expectedName + ": rest arg must export opt == false");
					final expectedType = expectedName == "untypedRest" ? "haxe.Rest<Dynamic>" : "haxe.Rest<Int>";
					requireEqual(printer.printComplexType(fn.args[0].type), expectedType, expectedName + " exported rest arg type");
				case _:
					throw expectedName + " must export as FFun";
			}
			var foundImported:Null<HxFunctionDecl> = null;
			for (fn in result.imported.functions)
				if (HxFunctionDecl.getName(fn) == expectedName)
					foundImported = fn;
			require(foundImported != null, "missing imported rest method `" + expectedName + "`");
			final importedArg = HxFunctionDecl.getArgs(foundImported)[0];
			require(HxFunctionArg.getIsRest(importedArg), expectedName + ": imported arg must keep isRest == true");
			require(HxFunctionArg.getIsOptional(importedArg), expectedName + ": imported arg must keep isOptional == true");
			final expectedHint = expectedName == "untypedRest" ? "haxe.Rest<Dynamic>" : "haxe.Rest<Int>";
			requireEqual(HxFunctionArg.getTypeHint(importedArg), expectedHint, expectedName + " imported rest arg typeHint");
		}

		// Verify double round-trip idempotence on the rebuilt class.
		final rebuiltMain = HxModuleDecl.getMainClass(ResolvedModule.getParsed(result.rebuiltModule).getDecl());
		final reExported = MacroBuildFieldsExport.exportClass(rebuiltMain, file);
		for (field in reExported) {
			if (field.name == "instanceRest" || field.name == "staticRest") {
				switch field.kind {
					case FFun(fn):
						require(fn.args[0].opt == false, field.name + " re-exported opt must stay false");
						requireEqual(printer.printComplexType(fn.args[0].type), "haxe.Rest<Int>", field.name + " re-exported type must not double-wrap");
					case _:
						throw field.name + " must remain FFun";
				}
			}
		}

		// Verify exact round-trip of local functions with typed, nested `haxe.Rest<Int>`, and
		// unannotated `...rest` + spread call.
		for (localExprText in [
			"function spreadRest(...r:Int) return rest(...r)",
			"function nestedRest(...r:haxe.Rest<Int>) return r.length",
			"function restInferred(...r) return r.length"
		]) {
			final parsedLocal = HxParser.parseCompleteExprText(localExprText, false, false, file);
			final rtLocal = roundTripExpr(parsedLocal, file);
			if (localExprText == "function nestedRest(...r:haxe.Rest<Int>) return r.length") {
				switch rtLocal.exported.expr {
					case EFunction(_, fn):
						requireEqual(printer.printComplexType(fn.args[0].type), "haxe.Rest<haxe.Rest<Int>>",
							"local `...r:haxe.Rest<Int>` must wrap once into haxe.Rest<haxe.Rest<Int>>");
					case other:
						throw "expected EFunction for nestedRest, got " + Std.string(other);
				}
			}
			requireEqual(TypedBodyFingerprint.exactExpression(rtLocal.imported), TypedBodyFingerprint.exactExpression(parsedLocal),
				"exact local rest round-trip for `" + localExprText + "`");
		}

		// Verify the full round-tripped module (including `RestParent` / `RestChild` `super(...rest.append(999))`)
		// types cleanly in `TyperStage`.
		typeModules([result.rebuiltModule]);

		// Verify postfix `OpSpread` fails closed in expressions, metadata arguments, and switch extractors.
		final p:Position = {file: file, min: 0, max: 0};
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(file));
		final postfixSpread:Expr = {expr: EUnop(OpSpread, true, {expr: EConst(CIdent("xs")), pos: p}), pos: p};
		requireFailure("postfix OpSpread", "macro syntax import:", "cannot be postfix", () -> importer.result(postfixSpread));
		requireFailure("postfix OpSpread in metadata arg", "macro syntax import:", "cannot be postfix", () -> importer.result({
			expr: EMeta({name: ":m", params: [postfixSpread], pos: p}, {expr: EConst(CIdent("v")), pos: p}),
			pos: p
		}));
		requireFailure("postfix OpSpread in switch extractor", "macro syntax import:", "cannot be postfix", () -> importer.result({
			expr: ESwitch({expr: EConst(CIdent("v")), pos: p}, [
				{
					values: [
						{
							expr: EBinop(OpArrow, postfixSpread, {expr: EConst(CIdent("p")), pos: p}),
							pos: p
						}
					],
					expr: {expr: EConst(CInt("1")), pos: p}
				}
			], null),
			pos: p
		}));
	}

	static function testBlocker3ExpressionMetadataWithArgs():Void {
		final file = "ExprMetaArgsRoundTrip.hx";
		final source = [
			"class ExprMetaArgsRoundTrip {",
			"	static function id<T>(x:T):T return x;",
			"	public function testMetaExprs():Int {",
			"		final b = 1;",
			"		final a1 = id(@foo b);",
			"		final a2 = id(@foo(\"a\") b);",
			"		final a3 = id(@foo (\"a\"));",
			"		final a4:Dynamic = id(@bar(\"1\", \"foo\") null);",
			"		final a5 = id(@foo(\"1\") \"2\");",
			"		final a6 = id(@foo(\"a, b\") b);",
			"		final a7 = id(@:nullSafety(Off) b);",
			"		@:pure(false) function wrapNativeError(_) return [];",
			"		final wrapped = wrapNativeError(1);",
			"		return a1 + a2 + a3.length + a5.length + a6 + a7 + wrapped.length + (a4 == null ? 0 : 1);",
			"	}",
			"}"
		].join("\n");
		final result = roundTripClass(source, file);
		typeModules([result.rebuiltModule]);

		// Verify exact fingerprint preservation for expression metadata forms with arguments.
		for (exprText in [
			"(@foo(\"a\") b)",
			"(@bar(\"1\", \"foo\") null)",
			"(@foo(\"1\") \"2\")",
			"(@foo(\"a, b\") b)",
			"(@:pure(false) function wrapNativeError(_) return [])",
			"(@:meta({x: 1, y: [2, 3]}, f(a + b)) target)"
		]) {
			final parsed = HxParser.parseCompleteExprText(exprText, false, false, file);
			final rt = roundTripExpr(parsed, file);
			requireEqual(TypedBodyFingerprint.exactExpression(rt.imported), TypedBodyFingerprint.exactExpression(parsed),
				"exact expression metadata round-trip for `" + exprText + "`");
		}

		// Verify null `EMeta` entry fails closed without an NPE on the `:markup` guard.
		final p:Position = {file: file, min: 0, max: 0};
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(file));
		requireFailure("null EMeta entry", "macro syntax import:", "has no name",
			() -> importer.result({expr: EMeta(null, {expr: EConst(CIdent("v")), pos: p}), pos: p}));
	}

	static function testBlocker4GenericLocalFunctions():Void {
		final file = "GenericLocalFunctionsRoundTrip.hx";
		final source = [
			"class GenericLocalFunctionsRoundTrip {",
			"	public function testGenerics():Void {",
			"		function ref<T>(x:T):{v:T} return {v: x};",
			"		function show<T:String>(x:T):T return x;",
			"		function isTrue<T>(pred:T -> Bool) return function(x:T) return pred(x);",
			"		function testArgs<T>(i:Int, s:String, t:T) {",
			"			return Std.string(t);",
			"		}",
			"		function combine<A:String, B:{id:Int}>(a:A, b:B):{a:A, b:B} return {a: a, b: b};",
			"		final nested = {",
			"			function innerId<U>(u:U):U return u;",
			"			innerId(1);",
			"		};",
			"	}",
			"}"
		].join("\n");
		final result = roundTripClass(source, file);
		require(result.imported.functions.length == 1, "expected 1 imported function");
		final body = HxFunctionDecl.getBody(result.imported.functions[0]);
		require(body.length == 6, "expected 6 statements in testGenerics, got " + body.length);

		// Verify imported `HxSourceFunctionGenerics` names and constraints on each local function.
		function expectLocalGenerics(stmt:HxStmt, expectedName:String, expectedParams:Array<String>, expectedConstraintCounts:Array<Int>):Void {
			switch stmt {
				case SExpr(ESourceFunction(facts, _, _, _), _):
					requireEqual(facts.getDeclaredName(), expectedName, "local generic function name");
					final params = facts.getGenerics().getParameters();
					require(params.length == expectedParams.length,
						expectedName
						+ ": expected "
						+ expectedParams.length
						+ " type params, got "
						+ params.length);
					for (index in 0...expectedParams.length) {
						requireEqual(params[index].name, expectedParams[index], expectedName + " type param " + index);
						require(params[index].constraints.length == expectedConstraintCounts[index],
							expectedName
							+ " constraint count for "
							+ expectedParams[index]
							+ ": expected "
							+ expectedConstraintCounts[index]
							+ ", got "
							+ params[index].constraints.length);
					}
				case other:
					throw expectedName + ": expected SExpr(ESourceFunction), got " + Std.string(other);
			}
		}
		expectLocalGenerics(body[0], "ref", ["T"], [0]);
		expectLocalGenerics(body[1], "show", ["T"], [1]);
		expectLocalGenerics(body[2], "isTrue", ["T"], [0]);
		expectLocalGenerics(body[3], "testArgs", ["T"], [0]);
		expectLocalGenerics(body[4], "combine", ["A", "B"], [1, 1]);

		// Verify the nested block local generic function kept its `<U>` through `HxParser.parseAuthoredControl`,
		// `MacroBuildFieldsExport`, and `MacroDefinitionImport`.
		switch body[5] {
			case SVar("nested", _, ESourceGroup([ESourceFunction(facts, _, _, _), _], _), _, _):
				requireEqual(facts.getDeclaredName(), "innerId", "nested generic local function name");
				final params = facts.getGenerics().getParameters();
				require(params.length == 1 && params[0].name == "U", "nested block generic local function must preserve <U>");
			case other:
				throw "expected nested block with generic local function, got " + Std.string(other);
		}

		// Verify re-exporting the rebuilt class produces identical printed macro syntax.
		final rebuiltMain = HxModuleDecl.getMainClass(ResolvedModule.getParsed(result.rebuiltModule).getDecl());
		final reExported = MacroBuildFieldsExport.exportClass(rebuiltMain, file);
		final printer = new haxe.macro.Printer();
		requireEqual(printer.printField(reExported[0]), printer.printField(result.exported[0]), "generic local functions re-export stability");

		// Verify macro-built `TypeParamDecl` with `defaultType` and `meta` imports cleanly, while
		// nested `TypeParamDecl.params` fails closed.
		final p:Position = {file: file, min: 0, max: 0};
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(file));
		final withDefaultAndMeta = importer.result({
			expr: EFunction(FNamed("withDefault", false), {
				args: [{name: "x", opt: false, type: TPath({pack: [], name: "T", params: []})}],
				ret: TPath({pack: [], name: "T", params: []}),
				expr: {expr: EReturn({expr: EConst(CIdent("x")), pos: p}), pos: p},
				params: [
					{
						name: "T",
						constraints: [TPath({pack: [], name: "String", params: []})],
						defaultType: TPath({pack: [], name: "String", params: []}),
						params: [],
						meta: [{name: ":const", params: [], pos: p}]
					}
				]
			}),
			pos: p
		});
		switch withDefaultAndMeta {
			case ESourceFunction(facts, _, _, _):
				final params = facts.getGenerics().getParameters();
				require(params.length == 1 && params[0].name == "T" && params[0].constraints.length == 1 && params[0].defaultType != null
					&& params[0].metadata.length == 1 && params[0].metadata[0] == "@:const",
					"local function TypeParamDecl must preserve constraint, defaultType, and meta");
			case other:
				throw "expected ESourceFunction, got " + Std.string(other);
		}

		requireFailure("nested type parameters on local function", "macro syntax import:", "nested type parameters on type parameter `T` on a local function",
			() -> importer.result({
				expr: EFunction(FNamed("bad", false), {
					args: [],
					ret: null,
					expr: {expr: EBlock([]), pos: p},
					params: [
						{
							name: "T",
							constraints: [],
							defaultType: null,
							params: [
								{
									name: "Nested",
									constraints: [],
									defaultType: null,
									params: [],
									meta: []
								}
							],
							meta: []
						}
					]
				}),
				pos: p
			}));

		// Verify structure-field method type-parameter diagnostics name the structure field, not "a local function".
		requireFailure("nested type parameters on structure field", "macro syntax import:", "structure field `m`", () -> importer.result({
			expr: EFunction(FNamed("badStruct", false), {
				args: [],
				ret: null,
				expr: {expr: EBlock([]), pos: p},
				params: [
					{
						name: "S",
						constraints: [
							TAnonymous([
								{
									name: "m",
									doc: null,
									access: [],
									kind: FFun({
										args: [],
										ret: TPath({pack: [], name: "Void", params: []}),
										expr: null,
										params: [
											{
												name: "T",
												constraints: [],
												defaultType: null,
												params: [
													{
														name: "Nested",
														constraints: [],
														defaultType: null,
														params: [],
														meta: []
													}
												],
												meta: []
											}
										]
									}),
									pos: p,
									meta: []
								}
							])
						],
						defaultType: null,
						params: [],
						meta: []
					}
				]
			}),
			pos: p
		}));
	}

	static function testBlocker5ArrowTraceMarker():Void {
		final file = "ArrowTraceRoundTrip.hx";
		final source = [
			"class ArrowTraceRoundTrip {",
			"	static function forEach<T>(items:Array<T>, fn:T->Void):Void {",
			"		for (item in items) fn(item);",
			"	}",
			"	public function testArrowTrace():Void {",
			"		var f = x -> trace(x);",
			"		var cb:String->Void = foo -> trace(foo.length);",
			"		forEach([\"a\", \"b\"], item -> trace(item));",
			"		var multi = (a:Int, b:String) -> trace(a, b);",
			"		f(\"ok\");",
			"		cb(\"hi\");",
			"		multi(1, \"two\");",
			"	}",
			"}"
		].join("\n");
		final result = roundTripClass(source, file);

		// Confirm `__hxhx_trace_at_` never leaks into exported build fields and prints as `trace(...)`.
		final printer = new haxe.macro.Printer();
		var exportedTestArrowTrace:Null<Field> = null;
		for (field in result.exported)
			if (field.name == "testArrowTrace")
				exportedTestArrowTrace = field;
		require(exportedTestArrowTrace != null, "missing exported testArrowTrace");
		final printed = printer.printField(exportedTestArrowTrace);
		require(printed.indexOf("__hxhx_trace_at_") < 0, "exported arrow trace must not leak __hxhx_trace_at_: " + printed);
		require(printed.indexOf("trace(x)") >= 0
			&& printed.indexOf("trace(foo.length)") >= 0
			&& printed.indexOf("trace(item)") >= 0
			&& printed.indexOf("trace(a, b)") >= 0,
			"exported arrow trace calls missing public trace(...): "
			+ printed);

		// Verify re-imported `trace(...)` arrow functions type cleanly as `Void` in `TyperStage`.
		typeModules([result.rebuiltModule]);

		// Verify exact callee source range preservation when exporting an arrow trace expression.
		final arrowSrc = "x -> trace(x)";
		final parsedArrow = HxParser.parseCompleteExprText(arrowSrc, false, false, file);
		final exportedArrow = new MacroSyntaxExport(new MacroSyntaxPositions(file)).quotation(parsedArrow, {file: file, min: 0, max: 0});
		switch exportedArrow.expr {
			case EFunction(FArrow, {expr: {expr: ECall(callee, [_])}}):
				requireEqual(callee.pos.file, file, "arrow trace callee file");
				require(callee.pos.min == 5 && callee.pos.max == 10,
					"arrow trace callee must preserve `trace` source range 5..10, got "
					+ callee.pos.min
					+ ".."
					+ callee.pos.max);
			case other:
				throw "expected arrow ECall(trace, [x]), got " + Std.string(other);
		}

		// Verify unknown internal `__hxhx_*` markers and malformed `__hxhx_trace_at_*` markers fail closed.
		final syntheticRange = new HxSourceRange(file, 0, 1);
		for (badMarker in [
			"__hxhx_unknown_marker",
			"__hxhx_trace_at_",
			"__hxhx_trace_at_foo",
			"__hxhx_trace_at_0",
			"__hxhx_trace_at_-1"
		]) {
			requireFailure("malformed marker " + badMarker, "macro syntax export:", "has no public macro form", () -> {
				new MacroSyntaxExport(new MacroSyntaxPositions(file)).quotation(ECall(EIdent(badMarker, syntheticRange), [], syntheticRange),
					{file: file, min: 0, max: 0});
			});
		}
	}

	static function testBlocker6StructureTypeQuotations():Void {
		final file = "StructureTypeQuoteRoundTrip.hx";
		final p:Position = {file: file, min: 10, max: 40};
		final posObj = '{ file : "' + file + '", min : 10, max : 40 }';
		final printer = new haxe.macro.Printer();

		// 1. Multiple structure extensions (`Issue9405` shape).
		requireEqual(printer.printExpr(MacroTypeQuotation.expression("{> Foo, > Bar, baz: Int, qux: Int}", p)),
			'(TExtend([{ pack : [], name : "Foo", params : [] }, { pack : [], name : "Bar", params : [] }], [{ name : "baz", kind : FVar(TPath({ pack : [], name : "Int", params : [] }), null), pos : '
			+ posObj
			+ ' }, { name : "qux", kind : FVar(TPath({ pack : [], name : "Int", params : [] }), null), pos : '
			+ posObj
			+ ' }]) : haxe.macro.Expr.ComplexType)',
			"TExtend with multiple parents");

		// 2. Optional field + function field (`{ ?opt: String, fn: Int -> Bool }`).
		requireEqual(printer.printExpr(MacroTypeQuotation.expression("{ ?opt: String, fn: Int -> Bool }", p)),
			'(TAnonymous([{ name : "opt", kind : FVar(TPath({ pack : [], name : "String", params : [] }), null), pos : '
			+ posObj
			+ ', meta : [{ name : ":optional", params : [], pos : '
			+ posObj
			+
			' }] }, { name : "fn", kind : FVar(TFunction([TPath({ pack : [], name : "Int", params : [] })], TPath({ pack : [], name : "Bool", params : [] })), null), pos : '
			+ posObj
			+ ' }]) : haxe.macro.Expr.ComplexType)',
			"TAnonymous with optional and function field");

		// 3. Empty structure and bare extension.
		requireEqual(printer.printExpr(MacroTypeQuotation.expression("{}", p)), "(TAnonymous([]) : haxe.macro.Expr.ComplexType)", "empty TAnonymous");
		requireEqual(printer.printExpr(MacroTypeQuotation.expression("{ > Foo }", p)),
			'(TExtend([{ pack : [], name : "Foo", params : [] }], []) : haxe.macro.Expr.ComplexType)', "fieldless TExtend");

		// 4. Declaration-form structure with access, final, property, generic method, optional arg, and metadata.
		final declQuote = printer.printExpr(MacroTypeQuotation.expression("{ public var a:Int; private final b:String; var c(get, set):Int; function f<T:String>(x:T, ?y:Int):Bool; }",
			p));
		requireEqual(declQuote,
			'(TAnonymous([{ name : "a", access : [APublic], kind : FVar(TPath({ pack : [], name : "Int", params : [] }), null), pos : '
			+ posObj
			+ ' }, { name : "b", access : [APrivate, AFinal], kind : FVar(TPath({ pack : [], name : "String", params : [] }), null), pos : '
			+ posObj
			+ ' }, { name : "c", kind : FProp("get", "set", TPath({ pack : [], name : "Int", params : [] }), null), pos : '
			+ posObj
			+
			' }, { name : "f", kind : FFun({ args : [{ name : "x", opt : false, type : TPath({ pack : [], name : "T", params : [] }) }, { name : "y", opt : true, type : TPath({ pack : [], name : "Int", params : [] }) }], ret : TPath({ pack : [], name : "Bool", params : [] }), expr : null, params : [{ name : "T", constraints : [TPath({ pack : [], name : "String", params : [] })], params : [] }] }), pos : '
			+ posObj
			+ ' }]) : haxe.macro.Expr.ComplexType)',
			"declaration-form TAnonymous");

		// 5. Explicit `@:optional` (must not duplicate `:optional`) and metadata with arguments.
		final metaQuote = printer.printExpr(MacroTypeQuotation.expression("{ @:optional var opt:String; @:custom(1, \"x\") var tagged:Int; }", p));
		requireEqual(metaQuote,
			'(TAnonymous([{ name : "opt", kind : FVar(TPath({ pack : [], name : "String", params : [] }), null), pos : '
			+ posObj
			+ ', meta : [{ name : ":optional", params : [], pos : '
			+ posObj
			+ ' }] }, { name : "tagged", kind : FVar(TPath({ pack : [], name : "Int", params : [] }), null), pos : '
			+ posObj
			+ ', meta : [{ name : ":custom", params : [{ expr : EConst(CInt("1", null)), pos : '
			+ posObj
			+ ' }, { expr : EConst(CString("x", DoubleQuotes)), pos : '
			+ posObj
			+ ' }], pos : '
			+ posObj
			+ ' }] }]) : haxe.macro.Expr.ComplexType)',
			"TAnonymous field metadata");

		// 6. Splices and nested structures inside type quotation.
		final spliceQuote = printer.printExpr(MacroTypeQuotation.expression("{ > $base, $fieldName: $fieldType }", p));
		requireEqual(spliceQuote,
			'(TExtend([base], [{ name : fieldName, kind : FVar(fieldType, null), pos : ' + posObj + ' }]) : haxe.macro.Expr.ComplexType)',
			"TExtend with splices");
		final nestedQuote = printer.printExpr(MacroTypeQuotation.expression("{ > pack.Mod.Sub<Int>, nested: { inner: Bool } }", p));
		requireEqual(nestedQuote,
			'(TExtend([{ pack : ["pack"], name : "Mod", params : [TPType(TPath({ pack : [], name : "Int", params : [] }))], sub : "Sub" }], [{ name : "nested", kind : FVar(TAnonymous([{ name : "inner", kind : FVar(TPath({ pack : [], name : "Bool", params : [] }), null), pos : '
			+ posObj
			+ ' }]), null), pos : '
			+ posObj
			+ ' }]) : haxe.macro.Expr.ComplexType)',
			"TExtend with qualified generic parent and nested TAnonymous");

		// 7. Full build-field round-trip (`ParserStage.parse -> MacroBuildFieldsExport ->
		// MacroSyntaxWire -> MacroDefinitionImport -> TyperStage`) on the `Issue9405` shape!
		final source = [
			"class StructureTypeQuoteRoundTrip {",
			"	public function testStructureQuotes():String {",
			"		var ct = macro : { > Foo, > Bar, baz: Int, qux: Int };",
			"		var ct2 = macro : { ?opt: String, fn: Int -> Bool };",
			"		var expr = macro 1 + 2;",
			"		var printer = new haxe.macro.Printer();",
			"		return printer.printComplexType(ct) + \"|\" + printer.printComplexType(ct2) + \"|\" + printer.printExpr(expr);",
			"	}",
			"}"
		].join("\n");
		final result = roundTripClass(source, file);
		typeModules([result.rebuiltModule]);

		// 8. Splices inside quoted type metadata must fail closed and never leak internal placeholder names.
		for (badSpliceMeta in [
			"{ @$m var a:Int; }",
			"{ @:$m var a:Int; }",
			"{ @$m(1) var a:Int; }",
			"{ @:meta($x) var a:Int; }",
			"{ @:meta(1 + $x) var a:Int; }"
		]) {
			requireFailure("quoted type metadata splice " + badSpliceMeta, "macro syntax export:", "splice inside quoted type metadata", () -> {
				final expr = MacroTypeQuotation.expression(badSpliceMeta, p);
				final printed = printer.printExpr(expr);
				require(printed.indexOf("__hxhx_type_quotation_splice_") < 0, "leaked splice placeholder: " + printed);
			});
		}

		// 9. Non-macro `Position` literal validation remains strict on wrong field types.
		final badPosSource = [
			"class BadPositionLiteral {",
			"	public function bad():haxe.macro.Expr.Position {",
			"		return { file: 123, min: 0, max: 0 };",
			"	}",
			"}"
		].join("\n");
		final badPosParsed = ParserStage.parse(badPosSource, "BadPositionLiteral.hx");
		requireFailure("invalid Position literal field type", "", "is not compatible with String", () -> {
			typeModules([new ResolvedModule("BadPositionLiteral", "BadPositionLiteral.hx", badPosParsed)]);
		});
	}

	static function testInterpolatedStringBuildRoundTrip():Void {
		final file = "InterpStringRoundTrip.hx";
		final source = [
			"class InterpStringRoundTrip {",
			"	public function new() {}",
			"	public function format(x:String, a:Int, obj:{field:String}):String {",
			"		final s1 = 'prefix $x ${obj.field} ${a + 1}';",
			"		final s2 = 'self=$this';",
			"		return s1 + s2;",
			"	}",
			"}"
		].join("\n");
		final result = roundTripClass(source, file);
		typeModules([result.rebuiltModule]);

		// Verify every exported AST node inside a single-quoted interpolation carries the enclosing
		// literal's exact source range (no 0-based sub-parse slice leaks for `${a + 1}`).
		final exprPrefix = "final s = ";
		final interpLiteral = "'prefix $x ${obj.field} ${(a + 1)} ${if (a > 0) \"p\" else \"n\"}'";
		final snippet = exprPrefix + interpLiteral;
		final parsed = HxParser.parseCompleteExprText(snippet, false, false, file);
		final expectedMin = exprPrefix.length;
		final expectedMax = snippet.length;
		final exported = new MacroSyntaxExport(new MacroSyntaxPositions(file)).quotation(parsed, {file: file, min: 0, max: 0});
		function checkEveryNodeRange(node:Expr, label:String):Void {
			final pos:hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition = cast node.pos;
			requireEqual(pos.file, file, label + " file");
			require(pos.min == expectedMin && pos.max == expectedMax,
				label
				+ ": expected "
				+ expectedMin
				+ ".."
				+ expectedMax
				+ ", got "
				+ pos.min
				+ ".."
				+ pos.max);
			haxe.macro.ExprTools.iter(node, child -> checkEveryNodeRange(child, label + " child"));
		}
		switch exported.expr {
			case EVars([v]) if (v.expr != null):
				checkEveryNodeRange(v.expr, "interpolated string");
			case other:
				throw "expected EVars with interpolated string init, got " + Std.string(other);
		}
	}

	/**
		Regression coverage for Gate 1 Lite build-fields tail seams:
		- optional arrow parameter types (`?Int->Null<Int>`, `String->?String->String`, `((?a:Int))->String`),
		- `cast (() -> 1 : () -> Int)` parenthesized check-type inside `cast`,
		- lowercase enum constructor call patterns (`case node(v, cs):`),
		- `@:overload` with generic params & multi-param generic return types (`Map<A, B>`), plus
		  ordinary `<` / `>` metadata comparison args (`@:meta(a < b, c > d)`),
		- `ConstExprType` regex (`~/foo/i`, `~//`) and constant array (`["test", 1]`) type arguments,
		- `$ct` complex-type splices inside `macro (null : $ct)`,
		- module-level functions excluded from `Context.getBuildFields()` and preserved by `applyBuiltClasses`.
	**/
	static function testGate1LiteBuildTailSeams():Void {
		final file = "Gate1TailRoundTrip.hx";
		final source = [
			"private enum Tree<T> {",
			"	leaf(v:T);",
			"	node(v:T, cs:Array<Tree<T>>);",
			"}",
			"private typedef ConstBox<@:const T> = String;",
			"private abstract RegexBox<T, @:const R>(T) {",
			"	@:from private static function fromVal<T>(v:T):RegexBox<T, ~//> return cast v;",
			"}",
			"class Gate1TailRoundTrip {",
			"	var optArrow:?Int->Null<Int>;",
			"	var midOptArrow:String->?String->String;",
			"	public function new() {}",
			"	@:overload(function(cb:String->Void):Void {})",
			"	@:overload(function<A, B:Array<A>>(a:A, b:B):Map<A, B> {})",
			"	public static function load(cb:Int->Void):Void {",
			"		cb(1);",
			"	}",
			"	public function exercise(t:Tree<Int>):Int {",
			"		final f:() -> Int = cast (() -> 1 : () -> Int);",
			"		final box:ConstBox<[\"test\", 1]> = \"ok\";",
			"		final re:RegexBox<Int->Int, ~/foo/i> = a -> a + 1;",
			"		final quoted:haxe.macro.Expr.ComplexType = macro :((?a:Int)) -> String;",
			"		return switch t {",
			"			case leaf(v): v + f() + box.length;",
			"			case node(v, cs): v + cs.length;",
			"		};",
			"	}",
			"	public function test():Int return 1;",
			"}",
			"function test():Int return 2;"
		].join("\n");
		final result = roundTripClass(source, file);
		var testFieldCount = 0;
		for (field in result.exported) {
			if (field.name == "test")
				testFieldCount++;
			if (field.name == "load") {
				var overloadCount = 0;
				for (entry in field.meta) {
					if (entry.name == ":overload") {
						overloadCount++;
						require(entry.params.length == 1, "@:overload generic return type must stay a single metadata param");
					}
				}
				require(overloadCount == 2, "expected 2 @:overload entries on load");
			}
		}
		require(testFieldCount == 1, "exportClass must exclude module-level functions from class build fields");
		// Ordinary `<` / `>` comparisons in metadata still split cleanly on top-level commas.
		final cmpDecl = ParserStage.parse("class CmpMeta { @:meta(a < b, c > d) static function f():Void {} }", "CmpMeta.hx").getDecl();
		final cmpExported = MacroBuildFieldsExport.exportClass(HxModuleDecl.getMainClass(cmpDecl), "CmpMeta.hx");
		require(cmpExported.length == 1 && cmpExported[0].meta.length == 1 && cmpExported[0].meta[0].params.length == 2,
			"@:meta(a < b, c > d) must split into two comparison params");

		// Verify `Stage3BuildMacroSupport.applyBuiltClasses` preserves module-level `function test()`.
		final parsedMod = ParserStage.parse(source, file);
		final origModule = new ResolvedModule("Gate1TailRoundTrip", file, parsedMod);
		final origCls = HxModuleDecl.getMainClass(parsedMod.getDecl());
		final importedFields = MacroDefinitionImport.importBuildFields(result.exported, "Gate1TailRoundTrip", file);
		final replacements = new haxe.ds.ObjectMap<HxClassDecl, hxhx.Stage3BuildMacroSupport.BuiltClassReplacement>();
		replacements.set(origCls, {functions: importedFields.functions, fields: importedFields.fields, metadata: null});
		final applied = hxhx.Stage3BuildMacroSupport.applyBuiltClasses(origModule, replacements, "tail-preserve");
		final appliedMain = HxModuleDecl.getMainClass(ResolvedModule.getParsed(applied).getDecl());
		var moduleLevelTestCount = 0;
		for (fn in HxClassDecl.getFunctions(appliedMain))
			if (HxFunctionDecl.getName(fn) == "test" && HxFunctionDecl.getIsModuleLevel(fn))
				moduleLevelTestCount++;
		require(moduleLevelTestCount == 1, "applyBuiltClasses must preserve module-level functions");

		// Verify `$ct` inside `macro (null : $ct)` exports and lowers cleanly.
		final macroSpliceSource = [
			"import haxe.macro.Expr;",
			"class MacroTypeSpliceHost {",
			"	static function wrap(ct:ComplexType):Expr {",
			"		return macro (null : $ct);",
			"	}",
			"}"
		].join("\n");
		final spliceResult = roundTripClass(macroSpliceSource, "MacroTypeSpliceHost.hx");
		require(spliceResult.exported.length == 1, "MacroTypeSpliceHost should export wrap");

		// Verify `MacroSyntaxImport.position` accepts macro-defined expressions with no recorded parser anchor.
		final definedImporter = new MacroSyntaxImport(new MacroSyntaxPositions("<defined>/Generated.hx"));
		final definedPos:Position = {file: "<defined>/Generated.hx", min: 42, max: 42};
		final importedDefined = definedImporter.result({
			expr: EBlock([{expr: EConst(CInt("7", null)), pos: definedPos}]),
			pos: definedPos
		});
		switch importedDefined {
			case ESourceGroup(_, pos):
				require(pos != null && pos.getIndex() == 42, "macro-defined expression position must preserve offset 42");
			case other:
				throw "expected ESourceGroup from macro-defined block, got " + Std.string(other);
		}
	}

	/**
		Regression coverage for single-quoted string restoration & interpolation across parser,
		`MacroSingleQuotedStringRestore`, `MacroSyntaxImport`, and `Stage3BuildMacroSupport`.
	**/
	static function testSingleQuotedStringRestoreAndInterpolation():Void {
		final file = "SingleQuoteRestore.hx";
		final source = [
			"class SingleQuoteRestore {",
			"	static function run(w:String):Void {",
			"		call('hello $w', 'a$$b', 'it\\'s $w', 'plain', '', 'line1\n$w\nline3', '${{a: 1}}', 'a'.code, \"hello $w\", 'a' + 'b');",
			"	}",
			"}"
		].join("\n");
		final parsed = ParserStage.parse(source, file);
		final singleQuoted = parsed.getSingleQuotedStrings();
		require(singleQuoted != null, "parser must record single-quoted strings");
		final fn = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(parsed.getDecl()))[0];
		final callArgs = switch HxFunctionDecl.getBody(fn)[0] {
			case SExpr(ECall(_, args, _), _): args;
			case other: throw "expected call statement, got " + Std.string(other);
		};
		// Ordinary runtime AST for `'${{a: 1}}'` must keep nested object braces intact.
		require(Std.string(callArgs[6]).indexOf("EAnon") >= 0, "nested `{a: 1}` inside `${...}` must parse as EAnon: " + Std.string(callArgs[6]));
		final restored = hxhx.macro.MacroSingleQuotedStringRestore.restoreAll(callArgs, singleQuoted);
		final exporter = new MacroSyntaxExport(new MacroSyntaxPositions(file));
		final exported = [for (i in 0...restored.length) exporter.argument(restored[i], i)];
		final expectedSingles = ["hello $w", "a$$b", "it's $w", "plain", "", "line1\n$w\nline3", "${{a: 1}}"];
		for (i in 0...expectedSingles.length) {
			switch exported[i].expr {
				case EConst(CString(text, SingleQuotes)):
					require(text == expectedSingles[i], "single-quoted arg " + i + " expected `" + expectedSingles[i] + "`, got `" + text + "`");
				case other:
					throw "expected SingleQuotes CString at arg " + i + ", got " + Std.string(other);
			}
		}
		require(exported[7].expr.match(EField({expr: EConst(CString("a", SingleQuotes))}, "code", Normal)), "'a'.code must keep SingleQuotes");
		require(exported[8].expr.match(EConst(CString("hello $w", DoubleQuotes))), "double-quoted string must remain DoubleQuotes");
		require(exported[9].expr.match(EBinop(OpAdd, {expr: EConst(CString("a", SingleQuotes))}, {expr: EConst(CString("b", SingleQuotes))})),
			"'a' + 'b' must restore both operands without collapsing `+`");

		// Foreign-file single-quoted strings recorded by MacroSyntaxImport must never collide with
		// target-file `+` expressions at identical offsets, yet must still restore for their own file.
		final extraSingleQuoted = new haxe.ds.StringMap<String>();
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(file), extraSingleQuoted);
		final foreignPos:Position = {file: "MacroHelper.hx", min: 10, max: 25};
		final importedForeign = importer.result({expr: EConst(CString("from_macro $x", SingleQuotes)), pos: foreignPos});
		require(Std.string(importedForeign).indexOf("EBinop(+") >= 0, "MacroSyntaxImport must expand SingleQuotes interpolation");
		final targetAdd = HxExpr.EBinop("+", HxExpr.EIdent("a"), HxExpr.EIdent("b"), new HxSourceRange(file, 10, 25));
		final restoredPair = hxhx.macro.MacroSingleQuotedStringRestore.restoreAll([targetAdd, importedForeign], extraSingleQuoted);
		require(restoredPair[0] == targetAdd, "foreign-file single-quoted entry must not corrupt target-file `a + b`");
		require(restoredPair[1].match(EString("from_macro $x", true, _)), "foreign-file single-quoted literal must restore cleanly");

		// `@:markup` on single-quoted XML containing `$` must stay a raw unexpanded string.
		final markupPayload = "<a x=\"$y\"/>";
		final markupImported = importer.result({
			expr: EMeta({name: ":markup", params: [], pos: foreignPos}, {expr: EConst(CString(markupPayload, SingleQuotes)), pos: foreignPos}),
			pos: foreignPos
		});
		require(markupImported.match(HxExpr.ECall(HxExpr.EIdent("__hxhx_expr_meta"), [
			HxExpr.EString(":markup"),
			HxExpr.EString(""),
			HxExpr.EString("<a x=\"$y\"/>", null, _)
		], _)), "@:markup must keep single-quoted payload unexpanded");

		// `Stage3BuildMacroSupport.applyBuiltClasses` must merge `extraSingleQuotedStrings`.
		final origMod = new ResolvedModule("SingleQuoteRestore", file, parsed);
		final origCls = HxModuleDecl.getMainClass(parsed.getDecl());
		final reps = new haxe.ds.ObjectMap<HxClassDecl, hxhx.Stage3BuildMacroSupport.BuiltClassReplacement>();
		reps.set(origCls, {functions: null, fields: null, metadata: HxClassDecl.getMetadata(origCls)});
		final mergedMod = hxhx.Stage3BuildMacroSupport.applyBuiltClasses(origMod, reps, "sq-merge", extraSingleQuoted);
		final mergedMap = ResolvedModule.getParsed(mergedMod).getSingleQuotedStrings();
		require(mergedMap != null && mergedMap.get("MacroHelper.hx:10:25") == "from_macro $x",
			"applyBuiltClasses must merge extraSingleQuotedStrings onto rebuilt ParsedModule");
	}

	static function main():Void {
		testBlocker1NumericSuffixes();
		testBlocker2RestAndSpread();
		testBlocker3ExpressionMetadataWithArgs();
		testBlocker4GenericLocalFunctions();
		testBlocker5ArrowTraceMarker();
		testBlocker6StructureTypeQuotations();
		testInterpolatedStringBuildRoundTrip();
		testGate1LiteBuildTailSeams();
		testSingleQuotedStringRestoreAndInterpolation();
		Sys.println("M14_MACRO_BUILD_SYNTAX_ROUND_TRIP:PASS");
	}
}
