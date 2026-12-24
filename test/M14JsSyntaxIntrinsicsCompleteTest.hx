import backend.js.JsSyntaxIntrinsic.emit as emitJsSyntax;
import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3SetupSupport;
import sys.FileSystem;
import sys.io.File;

/**
	Verify complete `js.Syntax` intrinsic parity (`plainCode`, `instanceof`, `strictEq`,
	`strictNeq`, `field`, plus existing `code`, `typeof`, `delete`, `construct`) against
	upstream Haxe 4.3.7 on Node.js, including aliases, precedence, statement-valued
	operands, user-method non-interference, and fail-closed boundary checks.
 */
class M14JsSyntaxIntrinsicsCompleteTest {
	static function upstreamHaxeCommand():String {
		final envCompiler = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		if (envCompiler != null && envCompiler.length > 0)
			return envCompiler;
		if (FileSystem.exists("node_modules/.bin/haxe"))
			return "node_modules/.bin/haxe";
		return "haxe";
	}

	static function runOrThrow(command:String, arguments:Array<String>, label:String):String {
		final observed = ObservedProcess.run(command, arguments, 60);
		if (!observed.succeeded())
			throw label + " failed (" + observed.status() + "):\n" + observed.stdout + observed.stderr;
		return observed.stdout;
	}

	static function removeTree(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				removeTree(path + "/" + entry);
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function typeAndEmitFixture(source:String, outputDir:String):String {
		final sourcePath = outputDir + "/Main.hx";
		File.saveContent(sourcePath, source);
		final arguments = Stage1Args.parse(["-cp", outputDir, "-main", "Main"], true);
		final paths = Stage3SetupSupport.projectClassPaths({
			explicitPaths: Stage1Args.getExplicitClassPaths(arguments),
			libraries: [],
			cwd: Sys.getCwd(),
			standardRoot: Stage1Args.getStandardLibraryRoot(arguments),
			targetDefine: "js"
		});
		final defines = Stage3SetupSupport.buildDefinesMap([], "js", "js-native");
		final modules = ResolverStage.parseProjectRootsShallow(paths, ["Main", "js.Syntax"], defines);
		final index = TyperIndex.buildHeaders(modules);
		final loader = new ModuleLoader(paths, defines, index, null, false);
		loader.markResolvedAlready(modules);
		final main = modules.filter(module -> ResolvedModule.getModulePath(module) == "Main");
		if (main.length != 1)
			throw "js.Syntax fixture requires one Main module";
		final typed = TyperStage.typeResolvedModule(main[0], index, loader, true);
		final script = outputDir + "/candidate.js";
		new backend.js.JsBackend().emit(MacroStage.expandProgram([typed], []), new backend.BackendContext(outputDir, script, "Main", false, defines));
		return script;
	}

	static function parityFixtureSource():String {
		return [
			'import js.Syntax;',
			'import js.Syntax.plainCode as rawPlain;',
			'import js.Syntax.instanceof as isInst;',
			'import js.Syntax.strictEq as eq;',
			'import js.Syntax.strictNeq as neq;',
			'import js.Syntax.field as getField;',
			'',
			'class Base {',
			'	public function new() {}',
			'}',
			'',
			'class Sub extends Base {',
			'	public function new() {',
			'		super();',
			'	}',
			'}',
			'',
			'class UserSyntax {',
			'	public static function plainCode(value:String):String',
			'		return "ordinary-plain:" + value;',
			'',
			'	public static function instanceof(a:Int, b:Int):Bool',
			'		return a == 1 && b == 2;',
			'',
			'	public static function strictEq(a:Int, b:Int):Bool',
			'		return a == 9 && b == 8;',
			'',
			'	public static function strictNeq(a:Int, b:Int):Bool',
			'		return a == 7 && b == 6;',
			'',
			'	public static function field(name:String, key:String):String',
			'		return "ordinary-field:" + name + ":" + key;',
			'}',
			'',
			'class Main {',
			'	static var log:Array<String> = [];',
			'	static var flag:Bool = true;',
			'',
			'	static function step<T>(label:String, value:T):T {',
			'		log.push(label);',
			'		return value;',
			'	}',
			'',
			'	static function computeKey():String {',
			'		log.push("computeKey");',
			'		return "foo";',
			'	}',
			'',
			'	static function selectObj<T>(chooseFirst:Bool, first:T, second:T):T {',
			'		return chooseFirst ? first : second;',
			'	}',
			'',
			'	static function main():Void {',
			'		// 1. plainCode: no {0} interpolation, statement & expression forms, aliases, parenthesized literal',
			'		final p1:String = Syntax.plainCode("\'{0}\' + \'{1}\'");',
			'		final p2 = rawPlain("({0: 10, a: 20})");',
			'		Syntax.plainCode("var __plain_local = 42;");',
			'		final p3:Int = Syntax.plainCode("__plain_local + 1");',
			'		final p4:Int = Syntax.plainCode(("10 + 5"));',
			'		var blockAcc = 0;',
			'		Syntax.plainCode("{");',
			'		blockAcc += 7;',
			'		Syntax.plainCode("}");',
			'		final pUser = UserSyntax.plainCode("{0}");',
			'		Syntax.code("console.log({0})", "plain:" + p1 + ":" + p2[0] + ":" + p3 + ":" + p4 + ":" + blockAcc + ":" + pUser);',
			'',
			'		// 2. instanceof: hierarchy, aliases, runtime class vars, core Array/String, precedence, non-objects',
			'		final sub = new Sub();',
			'		final base = new Base();',
			'		final clsBase:Class<Base> = Base;',
			'		final clsSub:Class<Sub> = Sub;',
			'		final arr = [1, 2];',
			'		final boxedStr = Syntax.construct("String", "hi");',
			'		final i1 = Syntax.instanceof(sub, Sub);',
			'		final i2 = Syntax.instanceof(sub, Base);',
			'		final i3 = Syntax.instanceof(base, Sub);',
			'		final i4 = !Syntax.instanceof(base, Sub);',
			'		final i5 = isInst(sub, clsBase);',
			'		final i6 = isInst(base, clsSub);',
			'		final i7 = Syntax.instanceof(arr, Array);',
			'		final i8 = Syntax.instanceof(null, Base);',
			'		final i9 = Syntax.instanceof(42, Base);',
			'		final i10 = Syntax.instanceof("hi", String);',
			'		final i11 = Syntax.instanceof(boxedStr, String);',
			'		final i12 = Syntax.instanceof(flag ? sub : base, Base);',
			'		final i13 = Syntax.instanceof(flag ? base : sub, Sub);',
			'		final iUser = UserSyntax.instanceof(1, 2);',
			'		Syntax.code("console.log({0})", "inst:" + i1 + "," + i2 + "," + i3 + "," + i4 + "," + i5 + "," + i6 + "," + i7 + "," + i8 + "," + i9 + "," + i10 + "," + i11 + "," + i12 + "," + i13 + "," + iUser);',
			'',
			'		// 3. strictEq & strictNeq: null vs undefined, cross-type, NaN, -0.0, precedence, aliases',
			'		final undef = Syntax.plainCode("undefined");',
			'		final nan = Syntax.plainCode("NaN");',
			'		final negZero = Syntax.plainCode("-0.0");',
			'		final s1 = Syntax.strictEq(null, undef);',
			'		final s2 = Syntax.strictNeq(null, undef);',
			'		final s3 = Syntax.strictEq(null, null);',
			'		final s4 = Syntax.strictNeq(null, null);',
			'		final s5 = Syntax.strictEq(undef, undef);',
			'		final s6 = Syntax.strictNeq(undef, undef);',
			'		final s7 = eq(1, "1");',
			'		final s8 = neq(1, "1");',
			'		final s9 = eq(0, false);',
			'		final s10 = neq(0, false);',
			'		final s11 = eq(1, 1);',
			'		final s12 = neq(1, 1);',
			'		final s13 = Syntax.strictEq(nan, nan);',
			'		final s14 = Syntax.strictNeq(nan, nan);',
			'		final s15 = Syntax.strictEq(0.0, negZero);',
			'		final s16 = Syntax.strictNeq(0.0, negZero);',
			'		final s17 = !Syntax.strictEq(1, 2);',
			'		final s18 = !Syntax.strictNeq(1, 1);',
			'		final s19 = Syntax.strictEq(flag ? 1 : 2, 1);',
			'		final s20 = Syntax.strictNeq(flag ? 1 : 2, 2);',
			'		final sUser1 = UserSyntax.strictEq(9, 8);',
			'		final sUser2 = UserSyntax.strictNeq(7, 6);',
			'		Syntax.code("console.log({0})", "strict:" + s1 + "," + s2 + "," + s3 + "," + s4 + "," + s5 + "," + s6 + "," + s7 + "," + s8 + "," + s9 + "," + s10 + "," + s11 + "," + s12 + "," + s13 + "," + s14 + "," + s15 + "," + s16 + "," + s17 + "," + s18 + "," + s19 + "," + s20 + "," + sUser1 + "," + sUser2);',
			'',
			'		// 4. field: static identifier, hyphenated, reserved word, numeric, empty, dollar, quotes, dynamic, method this-binding',
			'		final obj = Syntax.plainCode("({foo: 1, \'a-b\': 2, \'default\': 3, \'0\': 4, \'\': 5, \'$$x\': 6, _y: 7, \'a\\\"b\': 8, self: 99, getSelf: function(n) { return this.self + n; }})");',
			'		final otherObj = Syntax.plainCode("({foo: 88})");',
			'		final f1:Int = Syntax.field(obj, "foo");',
			'		final f2:Int = Syntax.field(obj, "a-b");',
			'		final f3:Int = Syntax.field(obj, "default");',
			'		final f4:Int = Syntax.field(obj, "0");',
			'		final f5:Int = Syntax.field(obj, "");',
			'		final f6:Int = Syntax.field(obj, "$$x");',
			'		final f7:Int = Syntax.field(obj, "_y");',
			'		final fQuote:Int = Syntax.field(obj, "a\\"b");',
			'		final dynKey = "a-b";',
			'		final f8:Int = getField(obj, dynKey);',
			'		log = [];',
			'		final f9:Int = getField(obj, computeKey());',
			'		final f9Log = log.join(",");',
			'		final f10:Int = Syntax.field(obj, "getSelf")(1);',
			'		final methodKey = "getSelf";',
			'		final f11:Int = Syntax.field(obj, methodKey)(2);',
			'		final f12:Int = Syntax.field({k: 77}, "k");',
			'		final f13:String = Syntax.field(3.5, "toFixed")(1);',
			'		final f14:Int = Syntax.field(selectObj(flag, obj, otherObj), "foo");',
			'		final fUser = UserSyntax.field("a", "b");',
			'		Syntax.code("console.log({0})", "field:" + f1 + "," + f2 + "," + f3 + "," + f4 + "," + f5 + "," + f6 + "," + f7 + "," + fQuote + "," + f8 + "," + f9 + "(" + f9Log + ")," + f10 + "," + f11 + "," + f12 + "," + f13 + "," + f14 + "," + fUser);',
			'',
			'		// 5. Evaluation order across statement-valued operands',
			'		log = [];',
			'		final o1 = isInst(step("iA", sub), { step("iMid", 0); step("iB", clsBase); });',
			'		final o2 = isInst({ step("i2Mid", 0); step("i2A", sub); }, Base);',
			'		final o3 = eq(step("eA", 1), { step("eMid", 0); step("eB", 1); });',
			'		final o4 = neq(step("nA", 1), { step("nMid", 0); step("nB", 2); });',
			'		final o5 = eq({ step("e2Mid", 0); step("e2A", 3); }, step("e2B", 3));',
			'		final o5b = neq({ step("n2Mid", 0); step("n2A", 3); }, step("n2B", 4));',
			'		final o6:Int = getField(step("fA", obj), { step("fMid", 0); step("fB", "foo"); });',
			'		final o7:Int = getField({ step("f2Mid", 0); step("f2A", obj); }, "foo");',
			'		final o8:Int = getField(step("f3A", obj), { step("f3Mid", 0); "a-b"; });',
			'		final oUser = UserSyntax.field(step("uA", "x"), { step("uMid", 0); step("uB", "y"); });',
			'		Syntax.code("console.log({0})", "order:" + o1 + "," + o2 + "," + o3 + "," + o4 + "," + o5 + "," + o5b + "," + o6 + "," + o7 + "," + o8 + "," + oUser + ":" + log.join("|"));',
			'',
			'		// 6. Existing intrinsics coexist without regression',
			'		final bag = {temp: 11};',
			'		final deleted = Syntax.delete(bag, "temp");',
			'		final kind = Syntax.typeof(bag.temp);',
			'		final built:Array<Int> = Syntax.construct(Array, 2);',
			'		final parenCode:Int = Syntax.code(("({0} + 1)"), 41);',
			'		Syntax.code("console.log({0})", "existing:" + deleted + "," + kind + "," + built.length + "," + parenCode);',
			'	}',
			'}'
		].join("\n") + "\n";
	}

	/**
		Verify candidate parenthesization handles RHS ternaries, unparenthesized ternary
		receivers, and integer receivers cleanly (upstream Haxe 4.3.7 omits inner parens
		for these forms, causing JS precedence errors or syntax errors).
	 */
	static function assertCandidateParenthesization():Void {
		final source = [
			'import js.Syntax;',
			'class Base { public function new() {} }',
			'class Sub extends Base { public function new() { super(); } }',
			'class Main {',
			'	static var flag = true;',
			'	static function main():Void {',
			'		final sub = new Sub();',
			'		final base = new Base();',
			'		final objA = Syntax.plainCode("({foo: 11})");',
			'		final objB = Syntax.plainCode("({foo: 22})");',
			'		final eqRhs = Syntax.strictEq(flag ? 1 : 2, flag ? 1 : 3);',
			'		final neqRhs = Syntax.strictNeq(flag ? 1 : 2, flag ? 2 : 1);',
			'		final instRhs = Syntax.instanceof(flag ? sub : base, flag ? Base : Sub);',
			'		final ternaryField:Int = Syntax.field(flag ? objA : objB, "foo");',
			'		final intField:String = Syntax.field(1, "toFixed")(2);',
			'		Syntax.code("console.log({0})", eqRhs + "," + neqRhs + "," + instRhs + "," + ternaryField + "," + intField);',
			'	}',
			'}'
		].join("\n") + "\n";
		final outputDir = JsRuntimeFixture.reserveOutput();
		final script = typeAndEmitFixture(source, outputDir);
		final actual = runOrThrow("node", [script], "candidate parenthesization runtime");
		final expected = "true,true,true,11,1.00\n";
		if (actual != expected)
			throw "candidate parenthesization output differs (retained " + outputDir + "): expected=" + expected + " actual=" + actual;
		removeTree(outputDir);
		Sys.println("JS_SYNTAX_PARENTHESIZATION:PASS");
	}

	static function assertRejects(action:Void->Void, expectedFragment:String, label:String):Void {
		try {
			action();
		} catch (error:haxe.Exception) {
			if (error.message.indexOf(expectedFragment) < 0)
				throw label + " threw unexpected message: " + error.message;
			return;
		}
		throw label + " unexpectedly succeeded (expected error containing: " + expectedFragment + ")";
	}

	/** End-to-end compile-time rejection for non-constant `plainCode` and `code` templates. */
	static function assertNonLiteralCompileRejection():Void {
		for (caseSpec in [
			{
				label: "plainCode non-literal",
				body: 'final s = "1 + 2"; final v:Int = js.Syntax.plainCode(s);',
				expected: "constant string literal"
			},
			{
				label: "code non-literal",
				body: 'final s = "1 + 2"; final v:Int = js.Syntax.code(s);',
				expected: "constant string literal"
			}
		]) {
			final outputDir = JsRuntimeFixture.reserveOutput();
			final source = 'class Main { static function main():Void { ' + caseSpec.body + ' } }\n';
			assertRejects(() -> typeAndEmitFixture(source, outputDir), caseSpec.expected, caseSpec.label);
			removeTree(outputDir);
		}
		Sys.println("JS_SYNTAX_NON_LITERAL_REJECT:PASS");
	}

	/** Direct contract, emission-shape, and fail-closed boundary tests for `JsSyntaxIntrinsic.emit`. */
	static function assertDirectBoundaryContracts():Void {
		final operand = (expr:HxExpr) -> switch expr {
			case EIdent(name): name;
			case EString(value): '"' + value + '"';
			case EInt(value): Std.string(value);
			case _: "expr";
		};
		final inlineCode = (args:Array<HxExpr>) -> switch args[0] {
			case EString(template): template;
			case _: throw "inlineCode received non-EString";
		};
		function makeCall(owner:String, method:String, resultType:String, hasBody:Bool, args:Array<HxExpr>):TypedExactStaticCallSource.TypedExactStaticCall {
			return {
				owner: owner,
				declaration: owner + "." + method,
				method: method,
				resultType: resultType,
				hasBody: hasBody,
				callee: EField(EIdent(owner), method),
				arguments: args
			};
		}

		// Emitted syntax shape checks
		if (emitJsSyntax(makeCall("js.Syntax", "plainCode", "Dynamic", false, [EString("a({0})")]), operand, inlineCode) != "a({0})")
			throw "plainCode must not interpolate placeholders";
		if (emitJsSyntax(makeCall("js.Syntax", "plainCode", "Dynamic", false, [EParenthesized(EString("1 + 2"), HxPos.unknown())]), operand,
			inlineCode) != "1 + 2")
			throw "plainCode must unwrap parenthesized string literal";
		if (emitJsSyntax(makeCall("js.Syntax", "code", "Dynamic", false, [EParenthesized(EString("a({0})"), HxPos.unknown()), EInt(1)]), operand,
			inlineCode) != "a({0})")
			throw "code must unwrap parenthesized string literal before delegating to inlineCode";
		if (emitJsSyntax(makeCall("js.Syntax", "instanceof", "Bool", false, [EIdent("v"), EIdent("C")]), operand, inlineCode) != "((v) instanceof (C))")
			throw "instanceof emitted shape mismatch";
		if (emitJsSyntax(makeCall("js.Syntax", "strictEq", "Bool", false, [EIdent("a"), EIdent("b")]), operand, inlineCode) != "((a) === (b))")
			throw "strictEq emitted shape mismatch";
		if (emitJsSyntax(makeCall("js.Syntax", "strictNeq", "Bool", false, [EIdent("a"), EIdent("b")]), operand, inlineCode) != "((a) !== (b))")
			throw "strictNeq emitted shape mismatch";
		if (emitJsSyntax(makeCall("js.Syntax", "field", "Dynamic", false, [EIdent("o"), EString("foo")]), operand, inlineCode) != "((o).foo)")
			throw "field static identifier emitted shape mismatch";
		if (emitJsSyntax(makeCall("js.Syntax", "field", "Dynamic", false, [EIdent("o"), EParenthesized(EString("foo"), HxPos.unknown())]), operand,
			inlineCode) != "((o).foo)")
			throw "field parenthesized static identifier emitted shape mismatch";
		if (emitJsSyntax(makeCall("js.Syntax", "field", "Dynamic", false, [EIdent("o"), EString("a-b")]), operand, inlineCode) != '((o)["a-b"])')
			throw "field non-identifier literal emitted shape mismatch";
		if (emitJsSyntax(makeCall("js.Syntax", "field", "Dynamic", false, [EIdent("o"), EString("default")]), operand, inlineCode) != '((o)["default"])')
			throw "field reserved-word literal emitted shape mismatch";
		if (emitJsSyntax(makeCall("js.Syntax", "field", "Dynamic", false, [EIdent("o"), EIdent("k")]), operand, inlineCode) != "((o)[k])")
			throw "field dynamic expression emitted shape mismatch";

		// Non-owner and bodied declarations must stay ordinary (return null)
		if (emitJsSyntax(makeCall("UserSyntax", "plainCode", "String", true, [EString("x")]), operand, inlineCode) != null)
			throw "unrelated owner must return null";
		if (emitJsSyntax(makeCall("js.Syntax", "plainCode", "Dynamic", true, [EString("x")]), operand, inlineCode) != null)
			throw "bodied declaration must return null";

		// Fail-closed invalid arity, return type, non-literal, and unknown intrinsic checks
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "plainCode", "Dynamic", false, []), operand, inlineCode), "plainCode", "plainCode 0-arg");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "plainCode", "Dynamic", false, [EString("a"), EString("b")]), operand, inlineCode),
			"plainCode", "plainCode 2-arg");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "plainCode", "Dynamic", false, [EIdent("s")]), operand, inlineCode), "constant string literal",
			"plainCode non-literal");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "code", "Dynamic", false, []), operand, inlineCode), "code", "code 0-arg");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "code", "Dynamic", false, [EIdent("s")]), operand, inlineCode), "constant string literal",
			"code non-literal");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "instanceof", "Bool", false, [EIdent("v")]), operand, inlineCode), "instanceof",
			"instanceof 1-arg");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "instanceof", "Dynamic", false, [EIdent("v"), EIdent("C")]), operand, inlineCode),
			"instanceof", "instanceof non-Bool");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "strictEq", "Bool", false, [EIdent("a")]), operand, inlineCode), "strictEq", "strictEq 1-arg");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "strictEq", "Dynamic", false, [EIdent("a"), EIdent("b")]), operand, inlineCode), "strictEq",
			"strictEq non-Bool");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "strictNeq", "Bool", false, [EIdent("a"), EIdent("b"), EIdent("c")]), operand, inlineCode),
			"strictNeq", "strictNeq 3-arg");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "strictNeq", "Dynamic", false, [EIdent("a"), EIdent("b")]), operand, inlineCode), "strictNeq",
			"strictNeq non-Bool");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "field", "Dynamic", false, [EIdent("o")]), operand, inlineCode), "field", "field 1-arg");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "field", "Dynamic", false, [EIdent("o"), EString("a"), EString("b")]), operand, inlineCode),
			"field", "field 3-arg");
		assertRejects(() -> emitJsSyntax(makeCall("js.Syntax", "nonexistent", "Dynamic", false, [EIdent("o")]), operand, inlineCode), "Unsupported",
			"unknown js.Syntax method");

		Sys.println("JS_SYNTAX_BOUNDARY_CONTRACTS:PASS");
	}

	static function main():Void {
		final outputDir = JsRuntimeFixture.reserveOutput();
		final source = parityFixtureSource();
		File.saveContent(outputDir + "/Main.hx", source);

		final upstreamJs = outputDir + "/upstream.js";
		runOrThrow(upstreamHaxeCommand(), ["-cp", outputDir, "-main", "Main", "-js", upstreamJs], "upstream haxe --js");
		final upstreamStdout = runOrThrow("node", [upstreamJs], "upstream node runtime");
		Sys.println("JS_SYNTAX_INTRINSICS_UPSTREAM:PASS");

		final candidateJs = typeAndEmitFixture(source, outputDir);
		final candidateStdout = runOrThrow("node", [candidateJs], "candidate node runtime");
		if (candidateStdout != upstreamStdout)
			throw "js.Syntax intrinsics Node.js output differs from upstream (retained "
				+ outputDir
				+ "):\n--- upstream ---\n"
				+ upstreamStdout
				+ "--- candidate ---\n"
				+ candidateStdout;
		removeTree(outputDir);
		Sys.println("JS_SYNTAX_INTRINSICS_PARITY:PASS");

		assertCandidateParenthesization();
		assertNonLiteralCompileRejection();
		assertDirectBoundaryContracts();
	}
}
