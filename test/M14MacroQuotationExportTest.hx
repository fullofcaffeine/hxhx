import haxe.macro.Expr;
import sys.io.File;

/**
	`macro e` in code a macro parses, or in a macro argument, is exported as the syntax that
	builds the quoted `Expr`, as upstream's parser writes it (haxe_ocaml-09i7i).

	Upstream reifies a quotation while it parses (`parse_macro_expr` ends in `reify_expr`,
	`src/syntax/grammar.mly` lines 1275-1294 in Haxe 4.3.7).
	`test/fixtures/macro_quotation_export/expected.txt` is upstream's printed parse of each case
	(`Probe.hx`, run with `oracle.hxml`). hxhx parses the same text, exports it as the
	`Context.parseInlineString` service does, prints it with `haxe.macro.Printer`, and must match.
	Position numbers are masked: hxhx gives quoted nodes the positions it records today, and
	exact ranges wait on `haxe_ocaml-9sj5p.2`.
**/
class M14MacroQuotationExportTest {
	static inline final FIXTURE = "test/fixtures/macro_quotation_export";
	static final positionNumbers = ~/min : -?[0-9]+, max : -?[0-9]+/g;

	/** A nested quotation writes the inner positions as data: `{field: "min", expr: <CInt>}`. */
	static final quotedPositionNumbers = ~/field : "(min|max)", expr : \{ expr : EConst\(CInt\("-?[0-9]+"/g;

	static function masked(text:String):String
		return quotedPositionNumbers.replace(positionNumbers.replace(text, "min : _, max : _"), "field : \"$1\", expr : { expr : EConst(CInt(\"_\"");

	static function checkAuthoredParsePos():Void {
		final source = "class P { static function a(p:haxe.macro.Expr.Position) return macro @:pos(p) 1; static function b(p:haxe.macro.Expr.Position, x:Int) return macro @:pos(p) $v{x}; }";
		final decl = ParserStage.parseAuthored(source, "Probe.hx").getDecl();
		final functions = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(decl));
		if (functions.length != 2)
			throw "expected 2 authored functions, got " + functions.length;
		final position:Position = {file: "Probe.hx", min: 0, max: 0};
		function exportReturn(fn:HxFunctionDecl):String {
			final body = HxFunctionDecl.getBody(fn);
			final returned = switch body[0] {
				case SReturn(expr, _): expr;
				case _: throw "expected SReturn in authored probe";
			};
			final exported = new MacroSyntaxExport(new MacroSyntaxPositions("Probe.hx")).quotation(returned, position);
			return new haxe.macro.Printer().printExpr(exported);
		}
		final first = exportReturn(functions[0]);
		if (first != '({ expr : EConst(CInt("1", null)), pos : p } : haxe.macro.Expr)')
			throw "authored `macro @:pos(p) 1` mismatch: " + first;
		final second = exportReturn(functions[1]);
		if (second != "(haxe.macro.Context.makeExpr(x, p) : haxe.macro.Expr)")
			throw "authored `macro @:pos(p) $v{x}` mismatch: " + second;
	}

	static function checkAuthoredClassQuote():Void {
		final quoteCode = "macro class C { var r = ~/foo\\/bar/g; var s = 'hi $x'; function f() { return ~/a\\/b/i; } }";
		function expectedAt(min:Int, max:Int):String {
			final pos = '{ file : "Probe.hx", min : ' + min + ', max : ' + max + ' }';
			return '({ pack : [], name : "C", pos : '
				+ pos
				+
				', meta : [], params : [], isExtern : false, kind : TDClass(null, [], false, false, false), fields : [{ name : "r", kind : FVar(null, { expr : EConst(CRegexp("foo/bar", "g")), pos : '
				+ pos
				+ ' }), pos : '
				+ pos
				+ ' }, { name : "s", kind : FVar(null, { expr : EConst(CString("hi $$x", SingleQuotes)), pos : '
				+ pos
				+ ' }), pos : '
				+ pos
				+ ' }, { name : "f", kind : FFun({ args : [], ret : null, expr : { expr : EBlock([{ expr : EReturn({ expr : EConst(CRegexp("a/b", "i")), pos : '
				+ pos
				+ ' }), pos : '
				+ pos
				+ ' }]), pos : '
				+ pos
				+ ' }, params : [] }), pos : '
				+ pos
				+ ' }] } : haxe.macro.Expr.TypeDefinition)';
		}
		final position:Position = {file: "Probe.hx", min: 42, max: 42};
		final prefix = "class P { static function c() return ";
		final decl = ParserStage.parseAuthored(prefix + quoteCode + "; }", "Probe.hx").getDecl();
		final body = HxFunctionDecl.getBody(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(decl))[0]);
		final returned = switch body[0] {
			case SReturn(expr, _): expr;
			case _: throw "expected SReturn in authored class quote probe";
		};
		final fromModule = new haxe.macro.Printer().printExpr(new MacroSyntaxExport(new MacroSyntaxPositions("Probe.hx")).quotation(returned, position));
		final expectedModule = expectedAt(prefix.length, prefix.length + quoteCode.length);
		if (fromModule != expectedModule)
			throw "authored module `macro class` regex/interpolation mismatch:\n  got:      "
				+ fromModule
				+ "\n  expected: "
				+ expectedModule;
		final parsedQuote = HxParser.parseCompleteExprText(quoteCode, true, false, "Probe.hx");
		final fromExpr = new haxe.macro.Printer().printExpr(new MacroSyntaxExport(new MacroSyntaxPositions("Probe.hx")).quotation(parsedQuote, position));
		final expectedExpr = expectedAt(0, quoteCode.length);
		if (fromExpr != expectedExpr)
			throw "authored expr `macro class` regex/interpolation mismatch:\n  got:      " + fromExpr + "\n  expected: " + expectedExpr;
		// Matching `Context.parseInlineString` (`ignoreOwnPositions = true`): inherited caller position wins.
		final fromExprInherited = new haxe.macro.Printer().printExpr(new MacroSyntaxExport(new MacroSyntaxPositions("Probe.hx"), null, false,
			true).quotation(parsedQuote, position));
		final expectedInherited = expectedAt(42, 42);
		if (fromExprInherited != expectedInherited)
			throw "authored expr `macro class` inherited-pos mismatch:\n  got:      "
				+ fromExprInherited
				+ "\n  expected: "
				+ expectedInherited;
		// Ordinary (non-authored) parsing keeps lowered `new EReg(...)` and string concatenation.
		final ordinary = new haxe.macro.Printer().printExpr(new MacroSyntaxExport(new MacroSyntaxPositions("Probe.hx"))
			.quotation(HxParser.parseExprText(quoteCode, "Probe.hx"), position));
		if (ordinary.indexOf("CRegexp") >= 0 || ordinary.indexOf("SingleQuotes") >= 0)
			throw "ordinary `macro class` should not retain authored CRegexp/SingleQuotes: " + ordinary;
	}

	static function checkNoSliceRelativePositions():Void {
		final code = "macro class PosCheck { function f<T:{a:Int}>(x:{b:String}):{c:Bool} { var v:{d:Int, ?e:String} = null; var ext:{ > Base, k:Int } = null; var c = (v : {d:Int}); var d = cast(v, (Int -> {d:Int})); var ok = (v is Array<{d:Int}>); try v catch (err:{d:Int}) v; return function<U:{m:Int}>(p:{n:String}):{c:Bool} return null; } }";
		final position:Position = {file: "Probe.hx", min: 420, max: 420};
		// Match `Context.parseInlineString` (`ignoreOwnPositions = true`) so 0-based slice ranges never leak.
		final exported = new MacroSyntaxExport(new MacroSyntaxPositions("Probe.hx"), null, false,
			true).quotation(HxParser.parseExprText(code, "Probe.hx"), position);
		final printed = new haxe.macro.Printer().printExpr(exported);
		final matcher = ~/min : (-?[0-9]+), max : (-?[0-9]+)/;
		var cursor = printed;
		var count = 0;
		while (matcher.match(cursor)) {
			count++;
			final min = matcher.matched(1);
			final max = matcher.matched(2);
			if (min != "420" || max != "420")
				throw "slice-relative position leaked in exported `macro class`: min=" + min + ", max=" + max + " in " + printed;
			cursor = matcher.matchedRight();
		}
		if (count == 0)
			throw "expected exported `macro class` to carry position records";
	}

	static function expectCompleteParseFailure(label:String, code:String):Void {
		var failed = false;
		try {
			HxParser.parseCompleteExprText(code);
		} catch (_:HxParseError) {
			failed = true;
		} catch (_:String) {
			failed = true;
		}
		if (!failed)
			throw "expected parse rejection for " + label + " (`" + code + "`), matching upstream Haxe 4.3.7";
	}

	static function expectExportFailure(label:String, code:String, expectedSubstring:String):Void {
		final position:Position = {file: "Probe.txt", min: 0, max: 0};
		var caught:Null<String> = null;
		try {
			new MacroSyntaxExport(new MacroSyntaxPositions("Probe.txt")).quotation(HxParser.parseExprText(code, "Probe.txt"), position);
		} catch (error:String) {
			caught = error;
		}
		if (caught == null)
			throw "expected export failure for " + label;
		if (!StringTools.startsWith(caught, "macro syntax export:"))
			throw label + " must fail with `macro syntax export:` prefix, got: " + caught;
		if (caught.indexOf(expectedSubstring) < 0)
			throw label + " error missing `" + expectedSubstring + "`, got: " + caught;
	}

	static function checkExtractorPositionsAndNonQuoted():Void {
		// Non-quoted switch export keeps `$fn` as a plain identifier (`inMacroQuote == false`).
		final nonQuotedSource = "switch (x) { case $fn(_) => 0: 1; }";
		final nonQuotedPos = new MacroSyntaxPositions("NonQuoted.hx");
		final nonQuotedExported = new MacroSyntaxExport(nonQuotedPos).quotation(HxParser.parseExprText(nonQuotedSource, "NonQuoted.hx"),
			{file: "NonQuoted.hx", min: 100, max: 100});
		final nonQuotedPrinted = StringTools.replace(StringTools.replace(new haxe.macro.Printer().printExpr(nonQuotedExported), "\n", " "), "\t", "");
		if (nonQuotedPrinted.indexOf("case $fn(_) => 0:") < 0)
			throw "non-quoted extractor must keep `$fn` as identifier, got: " + nonQuotedPrinted;

		// Reparsed extractor nodes must inherit the enclosing arm position, never 0-based slice offsets.
		final padded = "/* padding */ (switch (x) { case (_ : Int) => 0: 1; case (f(_)) => 0: 2; })";
		final positions = new MacroSyntaxPositions("Padded.hx");
		final exported = new MacroSyntaxExport(positions).argument(HxParser.parseExprText(padded, "Padded.hx"), 0);
		if (positions.resolve({file: "Padded.hx", min: 0, max: 0}) != null)
			throw "extractor reparse polluted call positions with slice-relative offset 0";
		function requireAllAt(expr:Expr, expected:Position, label:String):Void {
			final actual:hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition = cast expr.pos;
			final want:hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition = cast expected;
			if (actual.file != want.file || actual.min != want.min || actual.max != want.max)
				throw label + " leaked position " + actual.min + ".." + actual.max + " instead of " + want.min + ".." + want.max;
			haxe.macro.ExprTools.iter(expr, child -> requireAllAt(child, expected, label));
		}
		switch exported.expr {
			case EParenthesis({expr: ESwitch(_, cases, _)}):
				if (cases.length != 2)
					throw "expected 2 extractor cases in padded switch";
				for (index in 0...cases.length) {
					final armPos = cases[index].expr.pos;
					final armInfo:hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition = cast armPos;
					if (armInfo.min <= 0)
						throw "expected positive arm position for padded case " + index;
					requireAllAt(cases[index].values[0], armPos, "padded extractor case " + index);
				}
			case _:
				throw "expected parenthesized ESwitch in padded extractor check";
		}
	}

	static function main():Void {
		final lines = File.getContent(FIXTURE + "/expected.txt").split("\n").filter(line -> line.length > 0);
		if (lines.length == 0 || lines.length % 2 != 0)
			throw "expected.txt must hold pairs of a case and its printed parse";
		final failures = [];
		var index = 0;
		while (index < lines.length) {
			final code = lines[index];
			final upstream = StringTools.trim(lines[index + 1]).substr("=> ".length);
			index += 2;
			final position:Position = {file: "Probe.txt", min: 0, max: 0};
			final exported = new MacroSyntaxExport(new MacroSyntaxPositions("Probe.txt")).quotation(HxParser.parseExprText(code, "Probe.txt"), position);
			final printed = new haxe.macro.Printer().printExpr(exported);
			if (masked(printed) != masked(upstream))
				failures.push(code + "\n  hxhx:     " + printed + "\n  upstream: " + upstream);
		}
		if (failures.length > 0)
			throw failures.length + " quotation(s) differ from upstream:\n" + failures.join("\n");
		checkAuthoredParsePos();
		checkExtractorPositionsAndNonQuoted();
		checkAuthoredClassQuote();
		checkNoSliceRelativePositions();
		// Upstream Haxe 4.3.7 rejects leading `extern`/`final`/`abstract` modifiers before `class`/`interface` after `macro`.
		expectCompleteParseFailure("macro extern class", "macro extern class Foo {}");
		expectCompleteParseFailure("macro final class", "macro final class Foo {}");
		expectCompleteParseFailure("macro abstract class", "macro abstract class Foo {}");
		expectCompleteParseFailure("macro extern interface", "macro extern interface I {}");
		expectCompleteParseFailure("macro final interface", "macro final interface I {}");
		expectCompleteParseFailure("macro abstract interface", "macro abstract interface I {}");
		expectExportFailure("unbraced method missing semicolon before field", "macro class C { function f() return 1 var x = 2; }", "';'");
		expectExportFailure("unbraced method missing semicolon before rbrace", "macro class C { function f() return 1 }", "';'");
		Sys.println("M14_MACRO_QUOTATION_EXPORT:PASS");
	}
}
