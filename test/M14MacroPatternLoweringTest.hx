import haxe.macro.Expr;

/**
	`case macro <quote>:` binds typed values, as upstream's reified pattern does (haxe_ocaml-ikf1n).

	Upstream reifies a quote in a case pattern like any other (`reify_expr`,
	`src/syntax/grammar.mly` lines 1275-1294, 1642, 1654 in Haxe 4.3.7): `$v{(s:String)}` is
	`EConst(CString(s))` and `$b{el}` is `EBlock(el)` (`src/syntax/reification.ml` lines 350-368), and
	the matcher skips position fields (`src/typing/matcher.ml` lines 488-499). This test verifies
	both upstream Haxe 4.3.7's own runtime matching and hxhx's lowered `HxSwitchPattern` and typing
	for `unit.HelperMacros` shapes plus arrow (`=>`), bitwise-or (`|`), quoted `if`/`else` vs case
	guards, authored regex/single-quoted literals, and `EFloat` splices.
**/
class M14MacroPatternLoweringTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function caseOf(source:String):HxSwitchPattern {
		final parsed = ParserStage.parse("class C { static function f(e:haxe.macro.Expr):Dynamic { return switch e { " + source + " case _: null; } } }",
			"C.hx");
		final body = HxFunctionDecl.getBody(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(parsed.getDecl()))[0]);
		return switch body[0] {
			case SReturn(ESwitch(_, patterns, _), _): patterns[0];
			case other: throw "not a switch: " + Std.string(other);
		};
	}

	static function verifyUpstreamParity():Void {
		// Upstream Haxe 4.3.7 oracle checks executed directly under --interp.
		final arrowResult = switch (macro foo => bar) {
			case macro $a => $b:
				haxe.macro.ExprTools.toString(a) + "=>" + haxe.macro.ExprTools.toString(b);
			case _:
				"";
		};
		require(arrowResult == "foo=>bar", "upstream arrow pattern mismatch: " + arrowResult);

		final orResult = switch (macro foo | bar) {
			case macro $a | $b:
				haxe.macro.ExprTools.toString(a) + "|" + haxe.macro.ExprTools.toString(b);
			case _:
				"";
		};
		require(orResult == "foo|bar", "upstream bitwise-or pattern mismatch: " + orResult);

		final orIsNotPOr = switch (macro foo) {
			case macro foo | bar:
				false;
			case _:
				true;
		};
		require(orIsNotPOr, "upstream `case macro foo | bar:` must not split into POr");

		final ifElseResult = switch (macro if (cond) a else b) {
			case macro if ($c)
				$t
			else
				$e:
				haxe.macro.ExprTools.toString(c)
				+ "?"
				+ haxe.macro.ExprTools.toString(t)
				+ ":"
				+ haxe.macro.ExprTools.toString(e);
			case _:
				"";
		};
		require(ifElseResult == "cond?a:b", "upstream if/else pattern mismatch: " + ifElseResult);

		final guardFlag = true;
		final guardResult = switch (macro foo) {
			case macro $x if (guardFlag):
				haxe.macro.ExprTools.toString(x);
			case _:
				"";
		};
		require(guardResult == "foo", "upstream guarded macro pattern mismatch: " + guardResult);

		final regexMatched = switch (macro ~/re/g) {
			case macro ~/re/g:
				true;
			case _:
				false;
		};
		require(regexMatched, "upstream regex literal macro pattern mismatch");

		final floatValue:Dynamic = 1.5;
		final floatMatched = switch (floatValue) {
			case macro $e{1.5} :
				true;
			case _:
				false;
		};
		require(floatMatched, "upstream float splice macro pattern mismatch");
	}

	static function main():Void {
		verifyUpstreamParity();

		// The markup site: `@:markup` keeps its colon (haxe_ocaml-1d2zn), the value binds `s`, and no
		// position field is matched.
		switch caseOf("case macro @:markup $v{(s:String)}: s;") {
			case PObject(["expr"], [
				PEnumExtract("EMeta", [
					PObject(["name", "params"], [PString(":markup"), PArray([])]),
					PObject(["expr"], [PEnumExtract("EConst", [PEnumExtract("CString", [PBind("s")], _)], _)])
				], _)
			]):
			case other:
				throw "markup pattern: " + Std.string(other);
		}
		switch caseOf("case macro $b{el}: el;") {
			case PObject(["expr"], [PEnumExtract("EBlock", [PBind("el")], _)]):
			case other:
				throw "block pattern: " + Std.string(other);
		}
		switch caseOf("case macro $e: e;") {
			case PBind("e"):
			case other:
				throw "expression splice pattern: " + Std.string(other);
		}

		// Arrow operator inside `case macro` must not be intercepted by the extractor probe.
		switch caseOf("case macro $a => $b: [a, b];") {
			case PObject(["expr"], [PEnumExtract("EBinop", [PEnumValue("OpArrow"), PBind("a"), PBind("b")], _)]):
			case other:
				throw "arrow pattern: " + Std.string(other);
		}
		switch caseOf("case macro ($a) => $b: [a, b];") {
			case PObject(["expr"], [
				PEnumExtract("EBinop", [
					PEnumValue("OpArrow"),
					PObject(["expr"], [PEnumExtract("EParenthesis", [PBind("a")], _)]),
					PBind("b")
				], _)
			]):
			case other:
				throw "parenthesized arrow pattern: " + Std.string(other);
		}
		switch caseOf("case x = macro $a => $b: [x, a, b];") {
			case PCapture("x", PObject(["expr"], [PEnumExtract("EBinop", [PEnumValue("OpArrow"), PBind("a"), PBind("b")], _)])):
			case other:
				throw "captured arrow pattern: " + Std.string(other);
		}

		// `|` inside `case macro` is `OpOr`, not `POr`; parenthesized quotes or commas still form `POr`.
		switch caseOf("case macro $a | $b: [a, b];") {
			case PObject(["expr"], [PEnumExtract("EBinop", [PEnumValue("OpOr"), PBind("a"), PBind("b")], _)]):
			case other:
				throw "bitwise-or pattern: " + Std.string(other);
		}
		switch caseOf("case macro $a || $b: [a, b];") {
			case PObject(["expr"], [PEnumExtract("EBinop", [PEnumValue("OpBoolOr"), PBind("a"), PBind("b")], _)]):
			case other:
				throw "logical-or pattern: " + Std.string(other);
		}
		switch caseOf("case (macro $a) | (macro $b): a;") {
			case POr([PBind("a"), PBind("b")], _):
			case other:
				throw "parenthesized POr pattern: " + Std.string(other);
		}
		switch caseOf("case macro $a, macro $b: a;") {
			case POr([PBind("a"), PBind("b")], true):
			case other:
				throw "comma case-list pattern: " + Std.string(other);
		}

		// Leading `if` belongs to the quoted expression; trailing `if (guard)` stays a switch guard.
		switch caseOf("case macro if ($c) $t else $e: [c, t, e];") {
			case PObject(["expr"], [PEnumExtract("EIf", [PBind("c"), PBind("t"), PBind("e")], _)]):
			case other:
				throw "if/else pattern: " + Std.string(other);
		}
		switch caseOf("case macro if ($c) $t: [c, t];") {
			case PObject(["expr"], [PEnumExtract("EIf", [PBind("c"), PBind("t"), PNull], _)]):
			case other:
				throw "if-without-else pattern: " + Std.string(other);
		}
		switch caseOf("case macro $x if (x != null): x;") {
			case PGuard(PBind("x"), EBinop("!=", EIdent("x"), ENull)):
			case other:
				throw "guarded macro pattern: " + Std.string(other);
		}
		switch caseOf("case macro if ($c) $t else $e if (c != null): [c, t, e];") {
			case PGuard(PObject(["expr"], [PEnumExtract("EIf", [PBind("c"), PBind("t"), PBind("e")], _)]), EBinop("!=", EIdent("c"), ENull)):
			case other:
				throw "guarded if/else pattern: " + Std.string(other);
		}
		switch caseOf("case macro if ($c) $t if (c != null): [c, t];") {
			case PGuard(PObject(["expr"], [PEnumExtract("EIf", [PBind("c"), PBind("t"), PNull], _)]), EBinop("!=", EIdent("c"), ENull)):
			case other:
				throw "guarded if-without-else pattern: " + Std.string(other);
		}
		switch caseOf("case macro @:meta if ($c) $t else if ($c2) $t2 else $e: [c, c2];") {
			case PObject(["expr"], [
				PEnumExtract("EMeta", [
					PObject(["name", "params"], [PString(":meta"), PArray([])]),
					PObject(["expr"], [
						PEnumExtract("EIf", [
							PBind("c"),
							PBind("t"),
							PObject(["expr"], [PEnumExtract("EIf", [PBind("c2"), PBind("t2"), PBind("e")], _)])
						], _)
					])
				], _)
			]):
			case other:
				throw "meta else-if pattern: " + Std.string(other);
		}

		// Authored syntax (`authoredSyntax = true`) keeps regex literals as `CRegexp` and
		// single-quoted interpolated strings as `CString(_, SingleQuotes)`.
		switch caseOf("case macro ~/re/g: e;") {
			case PObject(["expr"], [
				PEnumExtract("EConst", [PEnumExtract("CRegexp", [PString("re"), PString("g")], _)], _)
			]):
			case other:
				throw "regex literal pattern: " + Std.string(other);
		}
		switch caseOf("case macro ~/a\\/b/i: e;") {
			case PObject(["expr"], [
				PEnumExtract("EConst", [PEnumExtract("CRegexp", [PString("a/b"), PString("i")], _)], _)
			]):
			case other:
				throw "escaped regex literal pattern: " + Std.string(other);
		}
		switch caseOf("case macro 'a$b': e;") {
			case PObject(["expr"], [
				PEnumExtract("EConst", [PEnumExtract("CString", [PString("a$b"), PEnumValue("SingleQuotes")], _)], _)
			]):
			case other:
				throw "single-quoted string pattern: " + Std.string(other);
		}

		// Float literals inside splices lower to `PFloat`, matching `EInt` -> `PInt`.
		switch caseOf("case macro $e{1.5}: e;") {
			case PFloat("1.5"):
			case other:
				throw "float splice pattern: " + Std.string(other);
		}
		switch caseOf("case macro $e{-1.5}: e;") {
			case PFloat("-1.5"):
			case other:
				throw "negative float splice pattern: " + Std.string(other);
		}
		switch caseOf("case macro $e{2.0}: e;") {
			case PFloat("2.0"):
			case other:
				throw "whole float splice pattern: " + Std.string(other);
		}
		switch MacroPatternLowering.pattern(ECall(EIdent("__hxhx_macro_expr_splice"), [EFloat(3.25)]), []) {
			case PFloat("3.25"):
			case other:
				throw "direct EFloat lowering: " + Std.string(other);
		}

		// The bindings are typed in the case bodies, which HelperMacros relies on: `$v{s}` needs the
		// static type of `s`, and `$a{el}` an `Array<Expr>`.
		final source = [
			"import haxe.macro.Expr;",
			"class Main {",
			"  static function unprocessed(e:Expr):Expr {",
			"    return switch e { case macro @:markup $v{(s:String)}: macro $v{s}; case _: null; }",
			"  }",
			"  static function joined(e:Expr):Expr {",
			"    return switch e { case macro $b{el}: macro $a{el}.join(\"\"); case _: null; }",
			"  }",
			"  static function shapes(e:Expr):Expr {",
			"    return switch e {",
			"      case macro $a => $b: macro [$a, $b];",
			"      case macro $a | $b: macro [$a, $b];",
			"      case macro if ($c) $t else $e2: macro ($c ? $t : $e2);",
			"      case macro ~/re/g: e;",
			"      case macro $x if (x != null): x;",
			"      case _: null;",
			"    }",
			"  }",
			"  static function main() {}",
			"}"
		].join("\n");
		final parsed = ParserStage.parse(source, "Main.hx");
		final resolved = new ResolvedModule("Main", "Main.hx", parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		final loader = new ModuleLoader([
			hxhx.Stage1Compiler.Stage1Args.getStandardLibraryRoot(hxhx.Stage1Compiler.Stage1Args.parse(["-main", "Main"], true))
		], HxDefineMap.fromRawDefines(["sys"]), index);
		loader.markResolvedAlready([resolved]);
		TyperStage.typeResolvedModule(resolved, index, loader);

		// `$v{x}` without a written type is `Context.makeExpr(x, ...)` upstream, which its matcher rejects.
		final untypedValue = try {
			caseOf("case macro $v{x}: x;");
			"";
		} catch (error:HxParseError) {
			error.message;
		}
		require(StringTools.startsWith(untypedValue, "Unrecognized pattern"), "an untyped $v{} pattern must be rejected, got `" + untypedValue + "`");
		Sys.println("M14_MACRO_PATTERN_LOWERING:PASS");
	}
}
