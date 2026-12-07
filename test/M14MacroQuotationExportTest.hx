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

	static function expectExportFailure(label:String, code:String, expectedSubstring:String):Void {
		final position:Position = {file: "Probe.txt", min: 0, max: 0};
		var caught:Null<String> = null;
		try {
			new MacroSyntaxExport(new MacroSyntaxPositions("Probe.txt")).quotation(HxParser.parseExprText(code), position);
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
		final nonQuotedExported = new MacroSyntaxExport(nonQuotedPos).quotation(HxParser.parseExprText(nonQuotedSource),
			{file: "NonQuoted.hx", min: 100, max: 100});
		final nonQuotedPrinted = StringTools.replace(StringTools.replace(new haxe.macro.Printer().printExpr(nonQuotedExported), "\n", " "), "\t", "");
		if (nonQuotedPrinted.indexOf("case $fn(_) => 0:") < 0)
			throw "non-quoted extractor must keep `$fn` as identifier, got: " + nonQuotedPrinted;

		// Reparsed extractor nodes must inherit the enclosing arm position, never 0-based slice offsets.
		final padded = "/* padding */ (switch (x) { case (_ : Int) => 0: 1; case (f(_)) => 0: 2; })";
		final positions = new MacroSyntaxPositions("Padded.hx");
		final exported = new MacroSyntaxExport(positions).argument(HxParser.parseExprText(padded), 0);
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
			final exported = new MacroSyntaxExport(new MacroSyntaxPositions("Probe.txt")).quotation(HxParser.parseExprText(code), position);
			final printed = new haxe.macro.Printer().printExpr(exported);
			if (masked(printed) != masked(upstream))
				failures.push(code + "\n  hxhx:     " + printed + "\n  upstream: " + upstream);
		}
		if (failures.length > 0)
			throw failures.length + " quotation(s) differ from upstream:\n" + failures.join("\n");
		checkAuthoredParsePos();
		checkExtractorPositionsAndNonQuoted();
		expectExportFailure("macro class", "macro class Foo {}", "macro class");
		Sys.println("M14_MACRO_QUOTATION_EXPORT:PASS");
	}
}
