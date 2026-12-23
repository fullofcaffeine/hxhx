import haxe.macro.Expr;
import hxhxmacrohost.MacroSyntaxWire;

/**
	Switch expressions cross the macro boundary as upstream parses them (haxe_ocaml-ujjik).

	Haxe 4.3.7 parses `switch e { case p1, p2 if (g): body; default: d }` as
	`ESwitch(e, [{values: [p1, p2], guard: g, expr: {body}}], {d})` (`grammar.mly`, the `switch` case
	of `expr` and `parse_switch_cases`); patterns are expressions, an empty case has a null body,
	and a written `default:` is separate. `MacroSyntaxExport` refused every switch, so each upstream
	unit spec that uses one in its own code stopped in `Context.parseInlineString`.

	For each argument of `Syntax.show` in the fixture, the test exports it, sends it through the
	plugin payload both ways, imports it, and requires the parser's exact body fingerprint to be
	unchanged. The exported syntax must print, with the shape of its cases and default, exactly as
	upstream's macro printed it (`expected.stdout`).
**/
class M14SwitchSyntaxTest {
	static final root = "test/fixtures/switch_syntax";

	static function require(value:Bool, message:String):Void {
		if (!value)
			throw message;
	}

	static function arguments(file:String):Array<HxExpr> {
		final found = new Array<HxExpr>();
		function visit(expression:Null<HxExpr>):Void {
			switch expression {
				case ECall(EField(EIdent("Syntax"), "show"), [argument]):
					found.push(argument);
				case ECall(callee, values):
					visit(callee);
					for (value in values)
						visit(value);
				case EArrayDecl(values):
					for (value in values)
						visit(value);
				case _:
			}
		}
		final decl = ParserStage.parse(sys.io.File.getContent(file), file).getDecl();
		for (functionDecl in HxClassDecl.getFunctions(HxModuleDecl.getMainClass(decl)))
			for (statement in HxFunctionDecl.getBody(functionDecl))
				switch statement {
					case SVar(_, _, initializer, _, _):
						visit(initializer);
					case _:
				}
		return found;
	}

	static function hasEmptyDefault(expr:HxExpr):Bool {
		return switch expr {
			case EParenthesized(inner, _): hasEmptyDefault(inner);
			case ESwitch(_, _, bodies, defaultArm) if (defaultArm != null && defaultArm >= 0 && defaultArm < bodies.length):
				bodies[defaultArm].match(ESourceGroup([], _));
			case _: false;
		};
	}

	static function normalizeEmptyDefaultPosition(expr:HxExpr, replacement:HxPos):HxExpr {
		return switch expr {
			case EParenthesized(inner, pos): EParenthesized(normalizeEmptyDefaultPosition(inner, replacement), pos);
			case ESwitch(subject, patterns, bodies, defaultArm, range) if (defaultArm != null && defaultArm >= 0 && defaultArm < bodies.length):
				final updated = bodies.copy();
				switch updated[defaultArm] {
					case ESourceGroup([], _):
						updated[defaultArm] = ESourceGroup([], replacement);
					case _:
				}
				ESwitch(subject, patterns, updated, defaultArm, range);
			case _: expr;
		};
	}

	static function roundTrip(file:String, argument:HxExpr):{exported:Expr, imported:HxExpr} {
		final positions = new MacroSyntaxPositions(file);
		final exported = new MacroSyntaxExport(positions).argument(argument, 0);
		final payload = MacroSyntaxWire.encodeArguments([exported]);
		final decoded = MacroSyntaxWire.decodeArguments(payload);
		require(MacroSyntaxWire.encodeArguments(decoded) == payload, file + ": payload is not stable across a decode");
		final returned = MacroSyntaxWire.decodeResult(MacroSyntaxWire.encodeResult(decoded[0]));
		final imported = new MacroSyntaxImport(positions).result(returned);
		if (hasEmptyDefault(argument)) {
			// Upstream Haxe 4.3.7 represents an empty `default:` as `{expr: null, pos: null}`,
			// which carries no arm position; import falls back to the call anchor while keeping
			// every other node and position identical, and a second round-trip is exact.
			final anchor = positions.getAnchor();
			require(anchor != null, "expected anchor position for empty default switch");
			final beforeNormalized = TypedBodyFingerprint.exactExpression(normalizeEmptyDefaultPosition(argument, anchor));
			final after = TypedBodyFingerprint.exactExpression(imported);
			require(beforeNormalized == after, "empty-default round trip changed syntax:\n  before "
				+ beforeNormalized
				+ "\n  after  "
				+ after);
			final reImported = new MacroSyntaxImport(positions)
				.result(MacroSyntaxWire.decodeResult(MacroSyntaxWire.encodeResult(new MacroSyntaxExport(positions).argument(imported, 0))));
			require(TypedBodyFingerprint.exactExpression(imported) == TypedBodyFingerprint.exactExpression(reImported),
				"empty-default second round trip was not idempotent");
		} else {
			final before = TypedBodyFingerprint.exactExpression(argument);
			final after = TypedBodyFingerprint.exactExpression(imported);
			require(before == after, "round trip changed the syntax:\n  before " + before + "\n  after  " + after);
		}
		// Re-exporting the imported switch checks fields not printed by TypedBodyFingerprint,
		// including `caseList` on `POr` (comma list vs `|`) and `defaultArm` (empty `default:` vs `case _:`).
		final reExported = new MacroSyntaxExport(positions).argument(imported, 0);
		require(Syntax.describe(reExported) == Syntax.describe(exported),
			"re-export changed switch structure:\n  first  "
			+ Syntax.describe(exported)
			+ "\n  second "
			+ Syntax.describe(reExported));
		return {exported: exported, imported: imported};
	}

	static function unwrapSwitch(expr:HxExpr):{patterns:Array<HxSwitchPattern>, bodies:Array<HxExpr>, defaultArm:Null<Int>} {
		return switch expr {
			case EParenthesized(inner, _): unwrapSwitch(inner);
			case ESwitch(_, patterns, bodies, defaultArm): {patterns: patterns, bodies: bodies, defaultArm: defaultArm};
			case _: throw "expected ESwitch, got " + Std.string(expr);
		};
	}

	static function checkImportedAst(found:Array<HxExpr>, importedList:Array<HxExpr>):Void {
		// The typer resolves constructor names. Macro syntax must preserve lowercase calls and their payloads.
		require(unwrapSwitch(importedList[1]).patterns[3].match(PEnumExtract("foo", [PInt(1, _)], false)),
			"foo(1) must round-trip as a constructor pattern with a literal argument");
		// Case 2 (`A | B` vs `(E | F) | G`) keeps `caseList == null`.
		final orSwitch = unwrapSwitch(importedList[2]);
		switch orSwitch.patterns[0] {
			case POr(alts, caseList):
				require(alts.length == 2 && caseList == null, "A | B must import with caseList == null");
			case _:
				throw "expected POr for A | B";
		}
		// Case 3 (`2, 3`, `A, B(_)`, `4, 5 if (ok)`) keeps `caseList == true`.
		final commaSwitch = unwrapSwitch(importedList[3]);
		switch commaSwitch.patterns[0] {
			case POr(alts, caseList):
				require(alts.length == 2 && caseList == true, "2, 3 must import with caseList == true");
			case _:
				throw "expected POr(_, true) for 2, 3";
		}
		switch commaSwitch.patterns[2] {
			case PGuard(POr(alts, caseList), _):
				require(alts.length == 2 && caseList == true, "4, 5 if (ok) must keep guard over caseList == true");
			case _:
				throw "expected PGuard(POr(_, true), _) for 4, 5 if (ok)";
		}
		// Case 8 (non-empty default), 9 (empty default), 11 (empty switch), 12 (default-only empty).
		require(unwrapSwitch(importedList[0]).defaultArm == null, "switch without default must have defaultArm == null");
		require(unwrapSwitch(importedList[8]).defaultArm == 1, "switch with body default must preserve defaultArm == 1");
		require(unwrapSwitch(importedList[9]).defaultArm == 1, "switch with empty default must preserve defaultArm == 1");
		require(unwrapSwitch(importedList[11]).patterns.length == 0 && unwrapSwitch(importedList[11]).defaultArm == null,
			"empty switch must have 0 arms and null defaultArm");
		require(unwrapSwitch(importedList[12]).patterns.length == 1 && unwrapSwitch(importedList[12]).defaultArm == 0,
			"default-only switch must have 1 arm with defaultArm == 0");
		// Case 13 (extractor grouping, precedence, regex escaping, and `x = f(_) => 2` capture).
		final extractorSwitch = unwrapSwitch(importedList[13]);
		switch extractorSwitch.patterns[0] {
			case POr([PExtractor("a(_)", PInt(1)), PExtractor("b(_)", PInt(2))], null):
			case other:
				throw "expected POr of two PExtractors for (a(_) => 1) | (b(_) => 2), got " + Std.string(other);
		}
		switch extractorSwitch.patterns[1] {
			case PCapture("x", PExtractor("f(_)", PInt(2))):
			case other:
				throw "expected PCapture(x, PExtractor(f(_), 2)) for x = f(_) => 2, got " + Std.string(other);
		}
		// Verify authored `case var y:` exports complete `Var` struct fields matching Haxe 4.3.7.
		final varSwitchPos = new MacroSyntaxPositions(root + "/Main.hx");
		final varSwitchExported = new MacroSyntaxExport(varSwitchPos).argument(found[7], 0);
		switch varSwitchExported.expr {
			case EParenthesis({expr: ESwitch(_, cases, _)}):
				switch cases[0].values[0].expr {
					case EVars([v]):
						require(v.name == "y" && v.isFinal == false && v.isStatic == false && v.meta != null && v.meta.length == 0 && v.namePos != null,
							"case var y must populate full Var metadata/pos fields");
					case _:
						throw "expected EVars([v]) for case var y";
				}
			case _:
				throw "expected parenthesized ESwitch for case var y";
		}
	}

	static function checkNumericAndAuthoredPatterns():Void {
		final file = root + "/Main.hx";
		final pos:Position = cast {file: file, min: 0, max: 0};
		inline function mk(def:ExprDef):Expr
			return {expr: def, pos: pos};
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(file));

		function importSinglePattern(patternExpr:Expr):HxSwitchPattern {
			final sw = mk(ESwitch(mk(EConst(CIdent("x"))), [{values: [patternExpr], guard: null, expr: mk(EConst(CInt("1", null)))}], null));
			final imported = unwrapSwitch(importer.result(sw));
			return imported.patterns[0];
		}

		// Integer patterns: unary negation, underscores, hex, 32-bit min, 32-bit overflow -> Float.
		require(importSinglePattern(mk(EUnop(OpNeg, false, mk(EConst(CInt("1", null)))))).match(PInt(-1, _)), "negated CInt 1");
		require(importSinglePattern(mk(EConst(CInt("1_000", null)))).match(PInt(1000, _)), "underscore CInt 1_000");
		require(importSinglePattern(mk(EConst(CInt("0x10", null)))).match(PInt(16, _)), "hex CInt 0x10");
		require(importSinglePattern(mk(EUnop(OpNeg, false, mk(EConst(CInt("2147483648", null)))))).match(PInt(-2147483648, _)),
			"negated 2147483648 -> INT32_MIN");
		require(importSinglePattern(mk(EConst(CInt("2147483648", null)))).match(PFloat("2147483648.0")), "overflow CInt 2147483648 -> PFloat");
		require(importSinglePattern(mk(EConst(CInt("-2147483649", null)))).match(PFloat("-2147483649.0")), "overflow CInt -2147483649 -> PFloat");

		// Float patterns: underscores and unary negation.
		require(importSinglePattern(mk(EConst(CFloat("1_000.5", null)))).match(PFloat("1000.5")), "underscore CFloat 1_000.5");
		require(importSinglePattern(mk(EUnop(OpNeg, false, mk(EConst(CFloat("1.5", null)))))).match(PFloat("-1.5")), "negated CFloat 1.5");

		// Char-code `"a".code` and non-string `Foo.code`.
		require(importSinglePattern(mk(EField(mk(EConst(CString("a", DoubleQuotes))), "code", Normal))).match(PInt(97, _)), '"a".code -> PInt(97)');
		require(importSinglePattern(mk(EField(mk(EConst(CIdent("Foo"))), "code", Normal))).match(PEnumValue("Foo.code", _)), "Foo.code -> PEnumValue");

		// Authored parser preserves `"a".code`, `cast Array`, and empty `default:` (`{expr: null, pos: null}`) on export.
		final authoredDecl = ParserStage.parseAuthored('class P { static function f(x:Dynamic) return (switch x { case "a".code: 1; case cast Array: 2; default: }); }',
			"Probe.hx")
			.getDecl();
		final authoredFn = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(authoredDecl))[0];
		final authoredSwitch = switch HxFunctionDecl.getBody(authoredFn)[0] {
			case SReturn(expr, _): expr;
			case _: throw "expected SReturn";
		};
		final authoredPos = new MacroSyntaxPositions("Probe.hx");
		final authoredExported = new MacroSyntaxExport(authoredPos).argument(authoredSwitch, 0);
		switch authoredExported.expr {
			case EParenthesis({expr: ESwitch(_, _, edef)}):
				require(edef != null && edef.expr == null && edef.pos == null, "empty default must export as {expr: null, pos: null}");
			case _:
				throw "expected parenthesized ESwitch";
		}
		final authoredPrinted = Syntax.describe(authoredExported);
		require(authoredPrinted.indexOf('"a".code') >= 0, "authored export must preserve char code: " + authoredPrinted);
		require(authoredPrinted.indexOf("cast Array") >= 0, "authored export must preserve cast pattern: " + authoredPrinted);
		require(authoredPrinted.indexOf("default:empty") >= 0, "authored export must preserve empty default: " + authoredPrinted);
	}

	static function expectImportFailure(label:String, expr:Expr):Void {
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(root + "/Main.hx"));
		var failed = false;
		try {
			importer.result(expr);
		} catch (error:String) {
			failed = StringTools.startsWith(error, "macro syntax import:");
		}
		require(failed, "expected macro syntax import failure for: " + label);
	}

	static function checkMalformedInputsFailClosed():Void {
		final file = root + "/Main.hx";
		final pos:Position = cast {file: file, min: 0, max: 0};
		inline function mk(def:ExprDef):Expr
			return {expr: def, pos: pos};
		inline function swWith(patternExpr:Expr):Expr
			return mk(ESwitch(mk(EConst(CIdent("x"))), [{values: [patternExpr], guard: null, expr: null}], null));

		expectImportFailure("null cases list", mk(ESwitch(mk(EConst(CIdent("x"))), null, null)));
		expectImportFailure("null case entry", mk(ESwitch(mk(EConst(CIdent("x"))), [null], null)));
		expectImportFailure("empty case values", mk(ESwitch(mk(EConst(CIdent("x"))), [{values: [], guard: null, expr: null}], null)));
		expectImportFailure("trailing garbage in int pattern", swWith(mk(EConst(CInt("12abc", null)))));
		expectImportFailure("invalid float pattern", swWith(mk(EConst(CFloat("abc", null)))));
		expectImportFailure("trailing garbage in float pattern", swWith(mk(EConst(CFloat("1.5abc", null)))));
		expectImportFailure("double negated float pattern", swWith(mk(EUnop(OpNeg, false, mk(EConst(CFloat("-1.5", null)))))));
		expectImportFailure("double negated int pattern", swWith(mk(EUnop(OpNeg, false, mk(EConst(CInt("-1", null)))))));
		expectImportFailure("multi-char .code pattern", swWith(mk(EField(mk(EConst(CString("ab", DoubleQuotes))), "code", Normal))));
		expectImportFailure("empty .code pattern", swWith(mk(EField(mk(EConst(CString("", DoubleQuotes))), "code", Normal))));
		expectImportFailure("safe navigation in .code pattern", swWith(mk(EField(mk(EConst(CString("a", DoubleQuotes))), "code", Safe))));
		expectImportFailure("safe navigation in path pattern", swWith(mk(EField(mk(EConst(CIdent("A"))), "B", Safe))));
		expectImportFailure("numeric callee in call pattern", swWith(mk(ECall(mk(EConst(CInt("0", null))), [mk(EConst(CInt("1", null)))]))));
		expectImportFailure("null call arguments", swWith(mk(ECall(mk(EConst(CIdent("Foo"))), null))));
		expectImportFailure("null array elements", swWith(mk(EArrayDecl(null))));
		expectImportFailure("null object fields", swWith(mk(EObjectDecl(null))));
		expectImportFailure("null object field entry", swWith(mk(EObjectDecl([null]))));
		expectImportFailure("null var pattern entry", swWith(mk(EVars([null]))));
		expectImportFailure("null pattern in OpOr", swWith(mk(EBinop(OpOr, null, mk(EConst(CInt("1", null)))))));
	}

	public static function main():Void {
		final file = root + "/Main.hx";
		final expected = StringTools.trim(sys.io.File.getContent(root + "/expected.stdout")).split("\n");
		final found = arguments(file);
		require(found.length == expected.length, "expected " + expected.length + " Syntax.show arguments, found " + found.length);
		final importedList = new Array<HxExpr>();
		for (index in 0...found.length) {
			final result = roundTrip(file, found[index]);
			importedList.push(result.imported);
			final printed = Syntax.describe(result.exported);
			require(printed == expected[index], "argument " + index + ":\n  upstream " + expected[index] + "\n  hxhx     " + printed);
		}
		checkImportedAst(found, importedList);
		checkNumericAndAuthoredPatterns();
		checkMalformedInputsFailClosed();
		Sys.println("SWITCH_ROUND_TRIP:PASS");
	}
}
