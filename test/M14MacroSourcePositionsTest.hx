import backend.source.SourceFunctionBodyRewriter;
import haxe.macro.Expr;
import hxhx.ExprMacroExpander;

/**
	`HxSourceRange` offsets, `HxLineTable` text, parser D9 range attachment, macro export,
	rewriter preservation, and cache integrity match upstream Haxe 4.3.7 positions.

	Fixture: `test/fixtures/macro_source_positions`. Its `.hx` files are upstream probes, kept
	byte for byte (its `hxformat.json` turns formatting off, and `.gitattributes` keeps their
	CRLF and CR line ends). `upstream.txt` is what upstream printed for them; see the fixture
	README. Each macro argument line there, `ARG <expr> min=<a> max=<b> #pos(<text>)`, must give
	the same text from `HxLineTable.describe`.

	PR 1 coverage (`haxe_ocaml-9sj5p.2`):
	- non-BMP prefix, CRLF, lone CR, escaped string width, unreadable file, upstream probe table,
	  and macro-built `Context.makePosition` formatting.

	PR 2 coverage (`haxe_ocaml-9sj5p.2`):
	- real `ParserStage` + `HxConditionalCompilation` + `MacroSyntaxExport` on `A.hx`, `B.hx`,
	  `C.hx`, and `D.hx` matching upstream offsets (`[null, null, 1]` 121-136, `1` 134-135,
	  `this1(null, (base))` 129-148 with callee 129-134 and `base` 142-146, `base` after inactive
	  non-BMP `#if nope` + comments 106-110, `while (true)` `true` 257-261);
	- `-2147483648` min-int fold, non-interpolated single-quoted strings, repeated equal literals,
	  and parent-covers-children checks (C2);
	- container/child range preservation through `SourceFunctionBodyRewriter` and
	  `ExprMacroExpander.rewriteResolvedModules` (C2);
	- explicit export failures naming each of the 7 D9 constructors when range is null/unknown,
	  plus D7 single-quoted interpolation export failure in ordinary mode vs authored range;
	- `ParsedModuleIntegrity` sensitivity to D9 range changes vs `TypedBodyFingerprint`
	  invariance (C5, D5) and parser schema `v13`;
	- `Macros.tally(["alpha", "beta"])` reification fixture argument export and anchor setup.
**/
class M14MacroSourcePositionsTest {
	static final root = "test/fixtures/macro_source_positions";

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function equal(actual:String, expected:String, label:String):Void
		require(actual == expected, label + ": expected `" + expected + "`, got `" + actual + "`");

	static function text(file:String):String
		return sys.io.File.getContent(root + "/" + file);

	static function table(file:String):HxLineTable
		return HxLineTable.forFile(root + "/" + file);

	/** The written source between two code-point offsets. */
	static function written(file:String, min:Int, max:Int):String
		return text(file).substr(min, max - min);

	static function checkPos(pos:Position, file:String, min:Int, max:Int, label:String):Void {
		require(pos != null, label + ": null Position");
		require(pos.file == file && pos.min == min && pos.max == max,
			label
			+ ": expected "
			+ file
			+ ":"
			+ min
			+ ".."
			+ max
			+ ", got "
			+ pos.file
			+ ":"
			+ pos.min
			+ ".."
			+ pos.max);
	}

	static function checkCovers(parent:Position, child:Position, label:String):Void {
		require(parent.file == child.file && parent.min <= child.min && child.max <= parent.max,
			label
			+ ": parent "
			+ parent.file
			+ ":"
			+ parent.min
			+ ".."
			+ parent.max
			+ " does not cover child "
			+ child.file
			+ ":"
			+ child.min
			+ ".."
			+ child.max);
	}

	static function failureOf(action:Void->Void):String {
		try {
			action();
		} catch (error:String) {
			return error;
		}
		return "";
	}

	static function requireExportFailure(label:String, fragments:Array<String>, action:Void->Void):Void {
		final message = failureOf(action);
		require(StringTools.startsWith(message, "macro syntax export:"), label
			+ ": expected `macro syntax export:` failure, got `"
			+ message
			+ "`");
		for (fragment in fragments)
			require(message.indexOf(fragment) >= 0, label + ": expected `" + fragment + "` in `" + message + "`");
	}

	/** Collect all single arguments passed to `owner.method(...)` in the main class's first function. */
	static function callArguments(decl:HxModuleDecl, owner:String, method:String):Array<HxExpr> {
		final out = new Array<HxExpr>();
		function visit(expr:Null<HxExpr>):Void {
			switch expr {
				case ECall(EField(EIdent(o), m), args) if (o == owner && m == method && args.length == 1):
					out.push(args[0]);
				case ECall(callee, args):
					visit(callee);
					for (a in args)
						visit(a);
				case _:
			}
		}
		final fns = HxClassDecl.getFunctions(HxModuleDecl.getMainClass(decl));
		require(fns.length > 0, "expected a function in " + HxClassDecl.getName(HxModuleDecl.getMainClass(decl)));
		for (fn in fns)
			for (stmt in HxFunctionDecl.getBody(fn)) {
				switch stmt {
					case SExpr(e, _):
						visit(e);
					case SVar(_, _, init, _, _):
						visit(init);
					case SReturn(e, _):
						visit(e);
					case _:
				}
			}
		return out;
	}

	static function checkFixtureProbes():Void {
		// A.hx: non-BMP prefix, D7 ordinary interpolation failure vs authored constant, escaped string, array literal.
		final aSource = text("A.hx");
		final aParsed = ParserStage.parse(aSource, "A.hx");
		final aArgs = callArguments(aParsed.getDecl(), "M", "p");
		require(aArgs.length == 4, "A.hx: expected 4 M.p calls, got " + aArgs.length);

		final aPos0 = new MacroSyntaxPositions("A.hx");
		final aExp0 = new MacroSyntaxExport(aPos0).argument(aArgs[0], 0);
		checkPos(aExp0.pos, "A.hx", 59, 63, "A.hx base");
		equal(table("A.hx").describe(new HxSourceRange(aExp0.pos.file, aExp0.pos.min, aExp0.pos.max)), "A.hx:3: characters 23-27", "A.hx base describe");

		// D7: ordinary-mode single-quoted interpolation lowers to synthetic concatenation without range and fails export.
		requireExportFailure("A.hx ordinary interpolation root", ["no recorded source position"], () -> {
			new MacroSyntaxExport(new MacroSyntaxPositions("A.hx")).argument(aArgs[1], 0);
		});
		final interpInArray = HxParser.parseExprText("['aé${base}z$base']", "A.hx");
		requireExportFailure("A.hx ordinary interpolation nested", ["EString", "no recorded source position"], () -> {
			new MacroSyntaxExport(new MacroSyntaxPositions("A.hx")).argument(interpInArray, 0);
		});
		// Authored mode keeps the raw single-quoted string with its exact written range.
		final aAuthoredArgs = callArguments(ParserStage.parseAuthored(aSource, "A.hx").getDecl(), "M", "p");
		final aAuthoredInterp = new MacroSyntaxExport(new MacroSyntaxPositions("A.hx")).argument(aAuthoredArgs[1], 0);
		checkPos(aAuthoredInterp.pos, "A.hx", 74, 91, "A.hx authored interpolation");
		equal(table("A.hx").describe(new HxSourceRange(aAuthoredInterp.pos.file, aAuthoredInterp.pos.min, aAuthoredInterp.pos.max)),
			"A.hx:4: characters 9-26", "A.hx authored interpolation describe");

		final aExp2 = new MacroSyntaxExport(new MacroSyntaxPositions("A.hx")).argument(aArgs[2], 0);
		checkPos(aExp2.pos, "A.hx", 102, 110, "A.hx escaped string");
		equal(table("A.hx").describe(new HxSourceRange(aExp2.pos.file, aExp2.pos.min, aExp2.pos.max)), "A.hx:5: characters 9-17",
			"A.hx escaped string describe");

		final aPos3 = new MacroSyntaxPositions("A.hx");
		final aExp3 = new MacroSyntaxExport(aPos3).argument(aArgs[3], 0);
		checkPos(aExp3.pos, "A.hx", 121, 136, "A.hx [null, null, 1]");
		equal(table("A.hx").describe(new HxSourceRange(aExp3.pos.file, aExp3.pos.min, aExp3.pos.max)), "A.hx:6: characters 9-24", "A.hx array describe");
		switch aExp3.expr {
			case EArrayDecl([_, _, elem2]):
				checkPos(elem2.pos, "A.hx", 134, 135, "A.hx [null, null, 1] child 1");
				checkCovers(aExp3.pos, elem2.pos, "A.hx array covers child 1");
				equal(table("A.hx").describe(new HxSourceRange(elem2.pos.file, elem2.pos.min, elem2.pos.max)), "A.hx:6: characters 22-23",
					"A.hx child 1 describe");
			case other:
				throw "A.hx: expected 3-element EArrayDecl, got " + Std.string(other);
		}
		require(aPos3.resolve({file: "A.hx", min: 121, max: 136}) != null, "MacroSyntaxPositions must resolve exported (121, 136)");
		require(aPos3.resolve({file: "A.hx", min: 134, max: 135}) != null, "MacroSyntaxPositions must resolve exported (134, 135)");
		require(aPos3.resolve({file: "A.hx", min: 121, max: 135}) == null, "MacroSyntaxPositions must distinguish ranges sharing min");

		// B.hx (CRLF) and C.hx (lone CR) through real ParserStage + MacroSyntaxExport.
		final bArgs = callArguments(ParserStage.parse(text("B.hx"), "B.hx").getDecl(), "M", "p");
		require(bArgs.length == 1, "B.hx: expected 1 M.p call");
		final bExp = new MacroSyntaxExport(new MacroSyntaxPositions("B.hx")).argument(bArgs[0], 0);
		checkPos(bExp.pos, "B.hx", 47, 51, "B.hx CRLF base");
		equal(table("B.hx").describe(new HxSourceRange(bExp.pos.file, bExp.pos.min, bExp.pos.max)), "B.hx:3: characters 9-13", "B.hx CRLF describe");

		final cArgs = callArguments(ParserStage.parse(text("C.hx"), "C.hx").getDecl(), "M", "p");
		require(cArgs.length == 1, "C.hx: expected 1 M.p call");
		final cExp = new MacroSyntaxExport(new MacroSyntaxPositions("C.hx")).argument(cArgs[0], 0);
		checkPos(cExp.pos, "C.hx", 45, 49, "C.hx lone CR base");
		equal(table("C.hx").describe(new HxSourceRange(cExp.pos.file, cExp.pos.min, cExp.pos.max)), "C.hx:3: characters 9-13", "C.hx lone CR describe");

		// D.hx: inactive non-BMP `#if nope` branch + comments + call + while(true).
		final dOriginal = text("D.hx");
		final dFiltered = HxConditionalCompilation.filterSource(dOriginal, new haxe.ds.StringMap<String>());
		final dParsed = ParserStage.parseFilteredSource({originalSource: dOriginal, filteredSource: dFiltered, filePath: "D.hx"});
		final dArgs = callArguments(dParsed.getDecl(), "M", "p");
		require(dArgs.length == 7, "D.hx: expected 7 M.p calls, got " + dArgs.length);

		final dExp0 = new MacroSyntaxExport(new MacroSyntaxPositions("D.hx")).argument(dArgs[0], 0);
		checkPos(dExp0.pos, "D.hx", 106, 110, "D.hx base after inactive non-BMP #if + comments");
		equal(table("D.hx").describe(new HxSourceRange(dExp0.pos.file, dExp0.pos.min, dExp0.pos.max)), "D.hx:7: characters 18-22", "D.hx base describe");

		final dExp1 = new MacroSyntaxExport(new MacroSyntaxPositions("D.hx")).argument(dArgs[1], 0);
		checkPos(dExp1.pos, "D.hx", 129, 148, "D.hx this1(null, (base))");
		equal(table("D.hx").describe(new HxSourceRange(dExp1.pos.file, dExp1.pos.min, dExp1.pos.max)), "D.hx:8: characters 9-28", "D.hx call describe");
		switch dExp1.expr {
			case ECall(callee, [_, {expr: EParenthesis(innerBase)}]):
				checkPos(callee.pos, "D.hx", 129, 134, "D.hx callee this1");
				checkPos(innerBase.pos, "D.hx", 142, 146, "D.hx inner base");
				checkCovers(dExp1.pos, callee.pos, "D.hx call covers callee");
				checkCovers(dExp1.pos, innerBase.pos, "D.hx call covers inner base");
			case other:
				throw "D.hx: expected ECall(this1, [null, (base)]), got " + Std.string(other);
		}

		final dExp5 = new MacroSyntaxExport(new MacroSyntaxPositions("D.hx")).argument(dArgs[5], 0);
		switch dExp5.expr {
			case EWhile(cond, _, true):
				checkPos(cond.pos, "D.hx", 257, 261, "D.hx while(true) condition");
				equal(table("D.hx").describe(new HxSourceRange(cond.pos.file, cond.pos.min, cond.pos.max)), "D.hx:12: characters 16-20",
					"D.hx while(true) describe");
			case other:
				throw "D.hx: expected EWhile(true), got " + Std.string(other);
		}
	}

	static function checkLiteralsRepeatedAndRebuilds():Void {
		// Min-int fold `-2147483648`, bool, float, non-interpolated single-quoted string.
		final litSource = "class Lit { static function f() { M.p(-2147483648); M.p(true); M.p(1.5); M.p('plain'); } }";
		final litArgs = callArguments(ParserStage.parse(litSource, "Lit.hx").getDecl(), "M", "p");
		require(litArgs.length == 4, "Lit.hx: expected 4 M.p calls");
		final minIntExp = new MacroSyntaxExport(new MacroSyntaxPositions("Lit.hx")).argument(litArgs[0], 0);
		equal(litSource.substr(minIntExp.pos.min, minIntExp.pos.max - minIntExp.pos.min), "-2147483648", "min-int fold range spans '-' through digits");
		final boolExp = new MacroSyntaxExport(new MacroSyntaxPositions("Lit.hx")).argument(litArgs[1], 0);
		equal(litSource.substr(boolExp.pos.min, boolExp.pos.max - boolExp.pos.min), "true", "bool literal range");
		final floatExp = new MacroSyntaxExport(new MacroSyntaxPositions("Lit.hx")).argument(litArgs[2], 0);
		equal(litSource.substr(floatExp.pos.min, floatExp.pos.max - floatExp.pos.min), "1.5", "float literal range");
		final singleExp = new MacroSyntaxExport(new MacroSyntaxPositions("Lit.hx")).argument(litArgs[3], 0);
		equal(litSource.substr(singleExp.pos.min, singleExp.pos.max - singleExp.pos.min), "'plain'", "non-interpolated single-quoted string range");

		// Repeated equal literals get distinct, non-overlapping ranges covered by parent array.
		final repSource = "class Rep { static function f() { M.p([1, 1, \"a\", \"a\", true, true, 1.5, 1.5]); } }";
		final repArg = callArguments(ParserStage.parse(repSource, "Rep.hx").getDecl(), "M", "p")[0];
		final repExp = new MacroSyntaxExport(new MacroSyntaxPositions("Rep.hx")).argument(repArg, 0);
		switch repExp.expr {
			case EArrayDecl(items):
				require(items.length == 8, "expected 8 repeated literal elements");
				for (i in 0...items.length) {
					checkCovers(repExp.pos, items[i].pos, "Rep array covers element " + i);
					if (i > 0)
						require(items[i - 1].pos.max < items[i].pos.min, "repeated literal " + i + " must have strictly later distinct range");
				}
				equal(repSource.substr(items[0].pos.min, items[0].pos.max - items[0].pos.min), "1", "first 1");
				equal(repSource.substr(items[1].pos.min, items[1].pos.max - items[1].pos.min), "1", "second 1");
				equal(repSource.substr(items[2].pos.min, items[2].pos.max - items[2].pos.min), '"a"', "first a");
				equal(repSource.substr(items[3].pos.min, items[3].pos.max - items[3].pos.min), '"a"', "second a");
			case other:
				throw "expected EArrayDecl for repeated literals, got " + Std.string(other);
		}

		// C2: SourceFunctionBodyRewriter preserves container ranges and rebuilt/untouched child ranges.
		final rwSource = "class Rw { static function f() { outer(inner(1), 2); [inner(1), 2]; } }";
		final rwParsed = ParserStage.parse(rwSource, "Rw.hx");
		final rwBody = HxFunctionDecl.getBody(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(rwParsed.getDecl()))[0]);
		final origCallRange = switch rwBody[0] {
			case SExpr(ECall(_, _, r), _): r;
			case _: throw "expected outer call";
		};
		final origTwoCallRange = switch rwBody[0] {
			case SExpr(ECall(_, [_, EInt(2, r)], _), _): r;
			case _: throw "expected sibling 2 in call";
		};
		final origArrRange = switch rwBody[1] {
			case SExpr(EArrayDecl(_, r), _): r;
			case _: throw "expected array decl";
		};
		final origTwoArrRange = switch rwBody[1] {
			case SExpr(EArrayDecl([_, EInt(2, r)], _), _): r;
			case _: throw "expected sibling 2 in array";
		};
		final replacedRange = new HxSourceRange("Macro.hx", 10, 12);
		final sfbRewritten = SourceFunctionBodyRewriter.body(rwBody, expr -> switch expr {
			case ECall(EIdent("inner", _), _, _): EInt(99, replacedRange);
			case other: other;
		});
		switch sfbRewritten[0] {
			case SExpr(ECall(_, [EInt(99, childR), EInt(2, sibR)], callR), _):
				require(callR != null && callR.equals(origCallRange), "SourceFunctionBodyRewriter lost ECall range");
				require(childR != null && childR.equals(replacedRange), "SourceFunctionBodyRewriter lost replacement child range");
				require(sibR != null && sibR.equals(origTwoCallRange), "SourceFunctionBodyRewriter lost untouched sibling range");
			case other:
				throw "unexpected SourceFunctionBodyRewriter call result: " + Std.string(other);
		}
		switch sfbRewritten[1] {
			case SExpr(EArrayDecl([EInt(99, childR), EInt(2, sibR)], arrR), _):
				require(arrR != null && arrR.equals(origArrRange), "SourceFunctionBodyRewriter lost EArrayDecl range");
				require(childR != null && childR.equals(replacedRange), "SourceFunctionBodyRewriter lost array replacement child range");
				require(sibR != null && sibR.equals(origTwoArrRange), "SourceFunctionBodyRewriter lost untouched array sibling range");
			case other:
				throw "unexpected SourceFunctionBodyRewriter array result: " + Std.string(other);
		}

		// C2: ExprMacroExpander.rewriteResolvedModules preserves container ranges and child ranges.
		final resolved = new ResolvedModule("Rw", "Rw.hx", rwParsed);
		final expRewritten = ExprMacroExpander.rewriteResolvedModules([resolved], (original, _, _) -> switch original {
			case ECall(EIdent("inner", _), _, _): Consume(EInt(99, replacedRange));
			case _: Recurse(call -> call);
		});
		final expBody = HxFunctionDecl.getBody(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ResolvedModule.getParsed(expRewritten.modules[0])
			.getDecl()))[0]);
		switch expBody[0] {
			case SExpr(ECall(_, [EInt(99, childR), EInt(2, sibR)], callR), _):
				require(callR != null && callR.equals(origCallRange), "ExprMacroExpander lost ECall range");
				require(childR != null && childR.equals(replacedRange), "ExprMacroExpander lost replacement child range");
				require(sibR != null && sibR.equals(origTwoCallRange), "ExprMacroExpander lost untouched sibling range");
			case other:
				throw "unexpected ExprMacroExpander call result: " + Std.string(other);
		}
		switch expBody[1] {
			case SExpr(EArrayDecl([EInt(99, childR), EInt(2, sibR)], arrR), _):
				require(arrR != null && arrR.equals(origArrRange), "ExprMacroExpander lost EArrayDecl range");
				require(childR != null && childR.equals(replacedRange), "ExprMacroExpander lost array replacement child range");
				require(sibR != null && sibR.equals(origTwoArrRange), "ExprMacroExpander lost untouched array sibling range");
			case other:
				throw "unexpected ExprMacroExpander array result: " + Std.string(other);
		}
	}

	static function checkMissingRangeFailures():Void {
		final r = new HxSourceRange("Fail.hx", 0, 1);
		final u = HxSourceRange.unknown();
		final cases:Array<{name:String, missing:HxExpr, unknown:HxExpr}> = [
			{name: "EBool", missing: EBool(true), unknown: EBool(true, u)},
			{name: "EString", missing: EString("x"), unknown: EString("x", false, u)},
			{name: "EInt", missing: EInt(1), unknown: EInt(1, u)},
			{name: "EFloat", missing: EFloat(1.5), unknown: EFloat(1.5, u)},
			{name: "EIdent", missing: EIdent("x"), unknown: EIdent("x", u)},
			{name: "ECall", missing: ECall(EIdent("f", r), []), unknown: ECall(EIdent("f", r), [], u)},
			{name: "EArrayDecl", missing: EArrayDecl([]), unknown: EArrayDecl([], u)}
		];
		for (entry in cases) {
			requireExportFailure("root null range " + entry.name, [entry.name, "no recorded source position"], () -> {
				new MacroSyntaxExport(new MacroSyntaxPositions("Fail.hx")).argument(entry.missing, 0);
			});
			requireExportFailure("root unknown range " + entry.name, [entry.name, "no recorded source position"], () -> {
				new MacroSyntaxExport(new MacroSyntaxPositions("Fail.hx")).argument(entry.unknown, 0);
			});
			requireExportFailure("nested null range " + entry.name, [entry.name, "no recorded source position"], () -> {
				new MacroSyntaxExport(new MacroSyntaxPositions("Fail.hx")).argument(ESourceGroup([entry.missing], new HxPos(0, 1, 1)), 0);
			});
			requireExportFailure("nested unknown range " + entry.name, [entry.name, "no recorded source position"], () -> {
				new MacroSyntaxExport(new MacroSyntaxPositions("Fail.hx")).argument(ESourceGroup([entry.unknown], new HxPos(0, 1, 1)), 0);
			});
		}
	}

	static function checkIntegrityFingerprintAndCacheRevision():Void {
		equal(ParserStage.cacheConfigurationRevision(), "hxhx-parser-schema-v13|frontend=haxe", "parser schema cache revision v13");

		final r1 = new HxSourceRange("I.hx", 10, 11);
		final r2 = new HxSourceRange("I.hx", 20, 21);
		final body1 = [HxStmt.SReturn(HxExpr.EInt(1, r1), new HxPos(5, 1, 6))];
		final body2 = [HxStmt.SReturn(HxExpr.EInt(1, r2), new HxPos(5, 1, 6))];

		// D5: TypedBodyFingerprint stays invariant across D9 range changes.
		equal(TypedBodyFingerprint.forStatements(body1), TypedBodyFingerprint.forStatements(body2), "TypedBodyFingerprint.forStatements invariant");
		equal(TypedBodyFingerprint.exactStatements(body1), TypedBodyFingerprint.exactStatements(body2), "TypedBodyFingerprint.exactStatements invariant");
		equal(TypedBodyFingerprint.forExpression(HxExpr.EInt(1, r1)), TypedBodyFingerprint.forExpression(HxExpr.EInt(1, r2)),
			"TypedBodyFingerprint.forExpression invariant");
		equal(TypedBodyFingerprint.exactExpression(HxExpr.EInt(1, r1)), TypedBodyFingerprint.exactExpression(HxExpr.EInt(1, r2)),
			"TypedBodyFingerprint.exactExpression invariant");

		// C5/D5: ParsedModuleIntegrity changes when a D9 range changes in either a function body or field initializer.
		function buildModule(fnBody:Array<HxStmt>, fieldInit:HxExpr):ParsedModule {
			final fn = new HxFunctionDecl("f", Public, true, [], "Int", fnBody, "");
			final field = new HxFieldDecl("v", Public, true, "Int", fieldInit, []);
			final cls = new HxClassDecl("I", false, [fn], [field]);
			return new ParsedModule("", new HxModuleDecl("", [], cls, [cls], false, false, []), "I.hx");
		}
		final m1 = buildModule(body1, HxExpr.EInt(1, r1));
		final m2 = buildModule(body2, HxExpr.EInt(1, r1));
		final m3 = buildModule(body1, HxExpr.EInt(1, r2));
		require(ParsedModuleIntegrity.revision(m1) != ParsedModuleIntegrity.revision(m2),
			"ParsedModuleIntegrity must change when a function-body D9 range changes");
		require(ParsedModuleIntegrity.revision(m1) != ParsedModuleIntegrity.revision(m3),
			"ParsedModuleIntegrity must change when a field-initializer D9 range changes");
	}

	static function checkReificationTallySmoke():Void {
		final file = "test/fixtures/project-macro-reification/src/Main.hx";
		final source = sys.io.File.getContent(file);
		final parsed = ParserStage.parse(source, file);
		final tallyArgs = callArguments(parsed.getDecl(), "Macros", "tally");
		require(tallyArgs.length == 1, "reification Main.hx: expected 1 Macros.tally call");
		final positions = new MacroSyntaxPositions(file);
		final exported = new MacroSyntaxExport(positions).argument(tallyArgs[0], 0);
		equal(source.substr(exported.pos.min, exported.pos.max - exported.pos.min), '["alpha", "beta"]', "Macros.tally array range");
		switch exported.expr {
			case EArrayDecl([first, second]):
				equal(source.substr(first.pos.min, first.pos.max - first.pos.min), '"alpha"', "Macros.tally first element range");
				equal(source.substr(second.pos.min, second.pos.max - second.pos.min), '"beta"', "Macros.tally second element range");
				checkCovers(exported.pos, first.pos, "Macros.tally array covers alpha");
				checkCovers(exported.pos, second.pos, "Macros.tally array covers beta");
			case other:
				throw "Macros.tally: expected 2-element EArrayDecl, got " + Std.string(other);
		}
		final anchor = positions.getAnchor();
		require(anchor != null && MacroSyntaxPositions.isKnown(anchor) && anchor.getIndex() == exported.pos.min,
			"Macros.tally export must initialize MacroSyntaxPositions anchor to array start");

		// Enum abstract fields scanned by ParserStageScanHelpers keep exact original-source ranges.
		final enumAbsSource = 'enum abstract Code(Int) { var Ok = 200; }\nenum abstract Tag(String) { var Fast = "fast"; }\n';
		final enumAbsDecl = ParserStage.parse(enumAbsSource, "EnumAbs.hx").getDecl();
		final bodyExport = new MacroBodyExport(new MacroSyntaxPositions("EnumAbs.hx"));
		final fallbackPos:Position = {file: "EnumAbs.hx", min: 0, max: 0};
		var checkedEnumAbs = 0;
		for (cls in HxModuleDecl.getClasses(enumAbsDecl)) {
			for (field in HxClassDecl.getFields(cls)) {
				final init = HxFieldDecl.getInit(field);
				if (init == null)
					continue;
				final exportedInit = bodyExport.fieldInitializer(init, fallbackPos);
				final slice = enumAbsSource.substr(exportedInit.pos.min, exportedInit.pos.max - exportedInit.pos.min);
				if (HxFieldDecl.getName(field) == "Ok") {
					equal(slice, "200", "enum abstract Int initializer range");
					checkedEnumAbs++;
				} else if (HxFieldDecl.getName(field) == "Fast") {
					equal(slice, '"fast"', "enum abstract String initializer range");
					checkedEnumAbs++;
				}
			}
		}
		require(checkedEnumAbs == 2, "expected 2 enum abstract field initializer ranges checked, got " + checkedEnumAbs);
	}

	static function main():Void {
		final upstream = text("upstream.txt");

		// The named cases (PR 1).
		final base = new HxSourceRange("A.hx", 59, 63);
		equal(table("A.hx").describe(base), "A.hx:3: characters 23-27", "non-BMP prefix");
		equal(written("A.hx", 59, 63), "base", "non-BMP prefix offsets count code points");
		final crlf = new HxSourceRange("B.hx", 47, 51);
		require(table("B.hx").line(47) == 3, "CRLF: offset 47 is not on line 3");
		equal(table("B.hx").describe(crlf), "B.hx:3: characters 9-13", "CRLF");
		equal(written("B.hx", 47, 51), "base", "CRLF offsets");
		final lone = new HxSourceRange("C.hx", 45, 49);
		require(table("C.hx").line(45) == 3, "lone CR: offset 45 is not on line 3 (a lone CR is a line break)");
		equal(table("C.hx").describe(lone), "C.hx:3: characters 9-13", "lone CR");
		equal(written("C.hx", 45, 49), "base", "lone CR offsets");
		final escaped = new HxSourceRange("A.hx", 102, 110);
		require(escaped.max - escaped.min == 8, "escaped string width");
		equal(written("A.hx", 102, 110), '"e\\n\\"x"', "escaped string covers its written text");
		equal(table("A.hx").describe(escaped), "A.hx:5: characters 9-17", "escaped string");
		final unreadable = HxLineTable.forFile(root + "/Nope.hx");
		require(unreadable.line(5) == 1, "an unreadable file is not one line");
		equal(unreadable.describe(new HxSourceRange("Nope.hx", 5, 2)), "Nope.hx:1: characters 6-3", "unreadable file");

		// Every macro argument upstream printed, with the position text it gave.
		final argument = ~/ARG [\s\S]*? min=([0-9]+) max=([0-9]+) #pos\(([^)]+)\)/;
		var rest = upstream;
		var checked = 0;
		while (argument.match(rest)) {
			final expected = argument.matched(3);
			final file = expected.substr(0, expected.indexOf(":"));
			final range = new HxSourceRange(file, Std.parseInt(argument.matched(1)), Std.parseInt(argument.matched(2)));
			equal(table(file).describe(range), expected, "upstream argument " + range);
			checked++;
			rest = argument.matchedRight();
		}
		require(checked == 14, "expected 14 upstream argument positions in upstream.txt, found " + checked);

		// Positions a macro built (`Context.makePosition` in M.hx and Z.hx): kept as given, and
		// printed as upstream printed them in upstream.txt.
		for (entry in [
			{range: new HxSourceRange("Nope.hx", 5, 2), table: unreadable, expected: "Nope.hx:1: characters 6-3"},
			{range: new HxSourceRange("", 0, 3), table: HxLineTable.forFile(""), expected: ":1: characters 1-4"},
			{range: new HxSourceRange("A.hx", -5, 3), table: table("A.hx"), expected: "A.hx:1: characters -4-4"},
			{range: new HxSourceRange("M.hx", 2, 9), table: table("M.hx"), expected: "M.hx:1: characters 3-10"},
			{range: new HxSourceRange("Nope.hx", 5, 5), table: unreadable, expected: "Nope.hx:1: character 6"},
			{range: new HxSourceRange("A.hx", -1, -1), table: table("A.hx"), expected: "(unknown)"},
			{range: new HxSourceRange("A.hx", 30, 60), table: table("A.hx"), expected: "A.hx:2: lines 2-3"}
		]) {
			require(upstream.indexOf(entry.expected + " : ") >= 0, "upstream.txt does not record `" + entry.expected + "`");
			equal(entry.table.describe(entry.range), entry.expected, "made position " + entry.range);
		}

		// The range keeps what it was given; only min == -1 is unknown.
		final made = new HxSourceRange("Nope.hx", 5, 2);
		require(made.getFile() == "Nope.hx" && made.getMin() == 5 && made.getMax() == 2 && !made.isUnknown(), "a made range changed its values");
		require(HxSourceRange.unknown().isUnknown() && HxSourceRange.unknown().getFile() == "?", "unknown range");
		require(made.equals(new HxSourceRange("Nope.hx", 5, 2)) && !made.equals(new HxSourceRange("Nope.hx", 5, 3)), "range equality");

		// PR 2: real parser, export, rewriters, failure policy, cache integrity, and reification smoke.
		checkFixtureProbes();
		checkLiteralsRepeatedAndRebuilds();
		checkMissingRangeFailures();
		checkIntegrityFingerprintAndCacheRevision();
		checkReificationTallySmoke();

		Sys.println("M14_MACRO_SOURCE_POSITIONS:PASS");
	}
}
