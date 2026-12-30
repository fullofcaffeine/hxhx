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
	  plus single-quoted interpolation source range propagation in ordinary mode vs authored mode;
	- `ParsedModuleIntegrity` sensitivity to D9 range changes vs `TypedBodyFingerprint`
	  invariance (C5, D5) and parser schema `v13`;
	- `Macros.tally(["alpha", "beta"])` reification fixture argument export and anchor setup.

	PR 3 coverage (`haxe_ocaml-9sj5p.2`):
	- exact upstream-oracle ranges for all remaining Group B constructors in `D.hx` and `G.hx`
	  (`-base + base++` 159-173, `-base` 159-164, `base++` 167-173, `{a: 1, b: base.x}` 184-201,
	  `base.x` 194-200, `return a` 231-239, `~/a\/b/gi` 284-291 excluding flags, `{a: 1}` 45-63);
	- exact parser ranges for all 19 Group B constructors across every parse site, including
	  `@:privateAccess` assignment reassociation, ternary assignment reassociation, `for (i in a...b)`,
	  `ECheckType` spanning `(`..`)`, `is` dotted paths, and `macro` quotations;
	- missing/unknown export failure assertions for all 26 admitted constructors (7 D9 + 19 Group B);
	- rewriter preservation (`HxParser.offsetFunctionBodyColumns`, `SourceFunctionBodyRewriter`,
	  `ExprMacroExpander`), `MacroSyntaxImport` round-trip range checks, `ParsedModuleIntegrity` vs
	  `TypedBodyFingerprint` (D5) checks on Group B nodes, and parser schema `v16`.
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

		// Ordinary-mode single-quoted interpolation lowers to concatenation nodes carrying the
		// enclosing literal's exact source range so build-macro export succeeds without 0-based
		// slice leaks; authored mode keeps the raw single-quoted string with the same range.
		final aOrdinaryInterp = new MacroSyntaxExport(new MacroSyntaxPositions("A.hx")).argument(aArgs[1], 0);
		checkPos(aOrdinaryInterp.pos, "A.hx", 74, 91, "A.hx ordinary interpolation root");
		equal(table("A.hx").describe(new HxSourceRange(aOrdinaryInterp.pos.file, aOrdinaryInterp.pos.min, aOrdinaryInterp.pos.max)),
			"A.hx:4: characters 9-26", "A.hx ordinary interpolation describe");
		haxe.macro.ExprTools.iter(aOrdinaryInterp, child -> checkCovers(aOrdinaryInterp.pos, child.pos, "A.hx ordinary interpolation covers child"));
		final interpInArray = HxParser.parseExprText("['aé${base}z$base']", "A.hx");
		final aNestedInterp = new MacroSyntaxExport(new MacroSyntaxPositions("A.hx")).argument(interpInArray, 0);
		switch aNestedInterp.expr {
			case EArrayDecl([elem]):
				checkPos(aNestedInterp.pos, "A.hx", 0, 19, "A.hx nested interpolation array");
				checkPos(elem.pos, "A.hx", 1, 18, "A.hx nested interpolation element");
				checkCovers(aNestedInterp.pos, elem.pos, "A.hx array covers interpolated element");
			case other:
				throw "A.hx: expected 1-element EArrayDecl for nested interpolation, got " + Std.string(other);
		}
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

		final dExp2 = new MacroSyntaxExport(new MacroSyntaxPositions("D.hx")).argument(dArgs[2], 0);
		checkPos(dExp2.pos, "D.hx", 159, 173, "D.hx -base + base++");
		equal(table("D.hx").describe(new HxSourceRange(dExp2.pos.file, dExp2.pos.min, dExp2.pos.max)), "D.hx:9: characters 9-23", "D.hx binop describe");
		switch dExp2.expr {
			case EBinop(OpAdd, leftUnop = {expr: EUnop(OpNeg, false, leftBase)}, rightUnop = {expr: EUnop(OpIncrement, true, rightBase)}):
				checkPos(leftUnop.pos, "D.hx", 159, 164, "D.hx -base");
				checkPos(leftBase.pos, "D.hx", 160, 164, "D.hx left base");
				checkPos(rightUnop.pos, "D.hx", 167, 173, "D.hx base++");
				checkPos(rightBase.pos, "D.hx", 167, 171, "D.hx right base");
				checkCovers(dExp2.pos, leftUnop.pos, "D.hx binop covers -base");
				checkCovers(dExp2.pos, rightUnop.pos, "D.hx binop covers base++");
				checkCovers(leftUnop.pos, leftBase.pos, "D.hx -base covers base");
				checkCovers(rightUnop.pos, rightBase.pos, "D.hx base++ covers base");
			case other:
				throw "D.hx: expected EBinop(OpAdd, -base, base++), got " + Std.string(other);
		}

		final dExp3 = new MacroSyntaxExport(new MacroSyntaxPositions("D.hx")).argument(dArgs[3], 0);
		checkPos(dExp3.pos, "D.hx", 184, 201, "D.hx {a: 1, b: base.x}");
		equal(table("D.hx").describe(new HxSourceRange(dExp3.pos.file, dExp3.pos.min, dExp3.pos.max)), "D.hx:10: characters 9-26", "D.hx object describe");
		switch dExp3.expr {
			case EObjectDecl([fieldA, fieldB]):
				checkPos(fieldA.expr.pos, "D.hx", 188, 189, "D.hx object field a value 1");
				checkPos(fieldB.expr.pos, "D.hx", 194, 200, "D.hx object field b value base.x");
				checkCovers(dExp3.pos, fieldA.expr.pos, "D.hx object covers 1");
				checkCovers(dExp3.pos, fieldB.expr.pos, "D.hx object covers base.x");
				switch fieldB.expr.expr {
					case EField(owner, "x", Normal):
						checkPos(owner.pos, "D.hx", 194, 198, "D.hx base.x owner base");
						checkCovers(fieldB.expr.pos, owner.pos, "D.hx base.x covers base");
					case other:
						throw "D.hx: expected EField(base, x), got " + Std.string(other);
				}
			case other:
				throw "D.hx: expected 2-field EObjectDecl, got " + Std.string(other);
		}

		final dExp4 = new MacroSyntaxExport(new MacroSyntaxPositions("D.hx")).argument(dArgs[4], 0);
		switch dExp4.expr {
			case EFunction(FAnonymous, fn):
				checkPos(fn.expr.pos, "D.hx", 231, 239, "D.hx return a");
				equal(table("D.hx").describe(new HxSourceRange(fn.expr.pos.file, fn.expr.pos.min, fn.expr.pos.max)), "D.hx:11: characters 28-36",
					"D.hx return a describe");
				switch fn.expr.expr {
					case EReturn(retVal) if (retVal != null):
						checkPos(retVal.pos, "D.hx", 238, 239, "D.hx return value a");
						checkCovers(fn.expr.pos, retVal.pos, "D.hx return a covers a");
					case other:
						throw "D.hx: expected EReturn(a), got " + Std.string(other);
				}
			case other:
				throw "D.hx: expected anonymous function, got " + Std.string(other);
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

		// D.hx:13 ~/a\/b/gi excludes ASCII flags `gi` (upstream 284..291) in both authored and ordinary modes.
		final dAuthoredParsed = ParserStage.parseFilteredSource({originalSource: dOriginal, filteredSource: dFiltered, filePath: "D.hx"}, true);
		final dAuthoredArgs = callArguments(dAuthoredParsed.getDecl(), "M", "p");
		final dAuthoredRegex = new MacroSyntaxExport(new MacroSyntaxPositions("D.hx")).argument(dAuthoredArgs[6], 0);
		checkPos(dAuthoredRegex.pos, "D.hx", 284, 291, "D.hx authored ~/a\\/b/gi");
		equal(table("D.hx").describe(new HxSourceRange(dAuthoredRegex.pos.file, dAuthoredRegex.pos.min, dAuthoredRegex.pos.max)), "D.hx:13: characters 9-16",
			"D.hx authored regex describe");
		require(dAuthoredRegex.expr.match(EConst(CRegexp("a/b", "gi"))), "D.hx authored regex must export CRegexp");

		final dOrdinaryRegex = new MacroSyntaxExport(new MacroSyntaxPositions("D.hx")).argument(dArgs[6], 0);
		checkPos(dOrdinaryRegex.pos, "D.hx", 284, 291, "D.hx ordinary ~/a\\/b/gi derived ENew");
		switch dOrdinaryRegex.expr {
			case ENew({name: "EReg"}, [patArg, flagsArg]):
				checkPos(patArg.pos, "D.hx", 284, 291, "D.hx ordinary regex derived pattern range");
				checkPos(flagsArg.pos, "D.hx", 284, 291, "D.hx ordinary regex derived flags range");
			case other:
				throw "D.hx: expected derived ENew(EReg, ...), got " + Std.string(other);
		}

		// G.hx: multiline anonymous object `{ a : 1 }` (upstream 45..63, lines 3-5).
		final gArgs = callArguments(ParserStage.parse(text("G.hx"), "G.hx").getDecl(), "M", "p");
		require(gArgs.length == 1, "G.hx: expected 1 M.p call, got " + gArgs.length);
		final gExp = new MacroSyntaxExport(new MacroSyntaxPositions("G.hx")).argument(gArgs[0], 0);
		checkPos(gExp.pos, "G.hx", 45, 63, "G.hx multiline { a: 1 }");
		equal(table("G.hx").describe(new HxSourceRange(gExp.pos.file, gExp.pos.min, gExp.pos.max)), "G.hx:3: lines 3-5", "G.hx multiline object describe");
		switch gExp.expr {
			case EObjectDecl([fieldA]):
				checkPos(fieldA.expr.pos, "G.hx", 56, 57, "G.hx multiline object value 1");
				checkCovers(gExp.pos, fieldA.expr.pos, "G.hx multiline object covers value 1");
			case other:
				throw "G.hx: expected 1-field EObjectDecl, got " + Std.string(other);
		}
	}

	static function checkGroupBParserRanges():Void {
		final file = "GroupB.hx";
		inline function slice(src:String, range:Null<HxSourceRange>, label:String):String {
			require(range != null && !range.isUnknown(), label + ": missing or unknown range");
			equal(range.file, file, label + " file");
			return src.substr(range.min, range.max - range.min);
		}
		inline function posSlice(src:String, pos:Position, label:String):String {
			require(pos != null && pos.file == file, label + ": invalid pos file");
			return src.substr(pos.min, pos.max - pos.min);
		}

		// EEnumValue standalone and `is` operand (single enum value + dotted package/type path).
		final enumSrc = "  Macro";
		switch HxParser.parseCompleteExprText(enumSrc, false, false, file) {
			case EEnumValue("Macro", r):
				equal(slice(enumSrc, r, "standalone EEnumValue"), "Macro", "EEnumValue span");
			case other:
				throw "expected EEnumValue, got " + Std.string(other);
		}

		final isSingleSrc = "  x is Foo";
		switch HxParser.parseCompleteExprText(isSingleSrc, false, false, file) {
			case EBinop("is", EIdent("x", rx), EEnumValue("Foo", rFoo), rIs):
				equal(slice(isSingleSrc, rIs, "is single"), "x is Foo", "is single span");
				equal(slice(isSingleSrc, rx, "is single lhs"), "x", "is single lhs");
				equal(slice(isSingleSrc, rFoo, "is single rhs EEnumValue"), "Foo", "is single rhs");
			case other:
				throw "expected EBinop(is, x, EEnumValue(Foo)), got " + Std.string(other);
		}

		final isPathSrc = "  x is pack.sub.Type";
		switch HxParser.parseCompleteExprText(isPathSrc, false, false, file) {
			case EBinop("is", _, EField(EField(EIdent("pack", r0), "sub", r1), "Type", r2), rIs):
				equal(slice(isPathSrc, rIs, "is dotted"), "x is pack.sub.Type", "is dotted span");
				equal(slice(isPathSrc, r0, "is seg 0"), "pack", "is seg 0");
				equal(slice(isPathSrc, r1, "is seg 1"), "pack.sub", "is seg 1");
				equal(slice(isPathSrc, r2, "is seg 2"), "pack.sub.Type", "is seg 2");
			case other:
				throw "expected EBinop(is, x, pack.sub.Type), got " + Std.string(other);
		}

		// ENullSafeField, EArrayAccess, ENew (0-arg and multi-arg), ECast (both forms), ECheckType, EUntyped.
		final nullSafeSrc = "  obj?.field";
		switch HxParser.parseCompleteExprText(nullSafeSrc, false, false, file) {
			case ENullSafeField(EIdent("obj", ro), "field", r):
				equal(slice(nullSafeSrc, r, "ENullSafeField"), "obj?.field", "ENullSafeField span");
				equal(slice(nullSafeSrc, ro, "ENullSafeField owner"), "obj", "ENullSafeField owner");
			case other:
				throw "expected ENullSafeField, got " + Std.string(other);
		}

		final idxSrc = "  arr[i + 1]";
		switch HxParser.parseCompleteExprText(idxSrc, false, false, file) {
			case EArrayAccess(EIdent("arr", ra), EBinop("+", _, _, ri), r):
				equal(slice(idxSrc, r, "EArrayAccess"), "arr[i + 1]", "EArrayAccess span");
				equal(slice(idxSrc, ra, "EArrayAccess arr"), "arr", "EArrayAccess arr");
				equal(slice(idxSrc, ri, "EArrayAccess idx"), "i + 1", "EArrayAccess idx");
			case other:
				throw "expected EArrayAccess, got " + Std.string(other);
		}

		final newEmptySrc = "  new Point()";
		switch HxParser.parseCompleteExprText(newEmptySrc, false, false, file) {
			case ENew("Point", [], r):
				equal(slice(newEmptySrc, r, "ENew empty"), "new Point()", "ENew empty span");
			case other:
				throw "expected empty ENew, got " + Std.string(other);
		}

		final newArgsSrc = "  new Point(1, 2)";
		switch HxParser.parseCompleteExprText(newArgsSrc, false, false, file) {
			case ENew("Point", [EInt(1, r1), EInt(2, r2)], r):
				equal(slice(newArgsSrc, r, "ENew args"), "new Point(1, 2)", "ENew args span");
				equal(slice(newArgsSrc, r1, "ENew arg 1"), "1", "ENew arg 1");
				equal(slice(newArgsSrc, r2, "ENew arg 2"), "2", "ENew arg 2");
			case other:
				throw "expected ENew with args, got " + Std.string(other);
		}

		final castTypedSrc = "  cast(x, Int)";
		switch HxParser.parseCompleteExprText(castTypedSrc, false, false, file) {
			case ECast(EIdent("x", rx), "Int", r):
				equal(slice(castTypedSrc, r, "ECast typed"), "cast(x, Int)", "ECast typed span");
				equal(slice(castTypedSrc, rx, "ECast inner"), "x", "ECast inner");
			case other:
				throw "expected typed ECast, got " + Std.string(other);
		}

		final castBareSrc = "  cast x";
		switch HxParser.parseCompleteExprText(castBareSrc, false, false, file) {
			case ECast(EIdent("x", rx), "", r):
				equal(slice(castBareSrc, r, "ECast bare"), "cast x", "ECast bare span");
				equal(slice(castBareSrc, rx, "ECast bare inner"), "x", "ECast bare inner");
			case other:
				throw "expected bare ECast, got " + Std.string(other);
		}

		// ECheckType spans enclosing `(` through `)` matching upstream Haxe.
		final checkTypeSrc = "  (val : Int)";
		switch HxParser.parseCompleteExprText(checkTypeSrc, false, false, file) {
			case EParenthesized(ECheckType(EIdent("val", rv), "Int", rCheck), _):
				equal(slice(checkTypeSrc, rCheck, "ECheckType"), "(val : Int)", "ECheckType spans parens");
				equal(slice(checkTypeSrc, rv, "ECheckType inner"), "val", "ECheckType inner");
			case other:
				throw "expected EParenthesized(ECheckType), got " + Std.string(other);
		}

		final untypedSrc = "  untyped foo";
		switch HxParser.parseCompleteExprText(untypedSrc, false, false, file) {
			case EUntyped(EIdent("foo", rf), r):
				equal(slice(untypedSrc, r, "EUntyped"), "untyped foo", "EUntyped span");
				equal(slice(untypedSrc, rf, "EUntyped inner"), "foo", "EUntyped inner");
			case other:
				throw "expected EUntyped, got " + Std.string(other);
		}

		// Prefix ++/--/!/~/- and postfix --.
		for (entry in ["  ++x", "  --x", "  !x", "  ~x", "  -x", "  x--"]) {
			switch HxParser.parseCompleteExprText(entry, false, false, file) {
				case EUnop(_, _, EIdent("x", rx), r):
					equal(slice(entry, r, "EUnop " + entry), StringTools.trim(entry), "EUnop span " + entry);
					equal(slice(entry, rx, "EUnop inner " + entry), "x", "EUnop inner " + entry);
				case other:
					throw "expected EUnop for `" + entry + "`, got " + Std.string(other);
			}
		}

		// EBinop map `=>`, `in`, `@:privateAccess` assignment reassociation, and ternary assignment reassociation.
		final mapSrc = '  ["k" => 1]';
		switch HxParser.parseCompleteExprText(mapSrc, false, false, file) {
			case EArrayDecl([EBinop("=>", EString("k", _, rk), EInt(1, rv), rArrow)], rArr):
				equal(slice(mapSrc, rArr, "map array"), '["k" => 1]', "map array span");
				equal(slice(mapSrc, rArrow, "map =>"), '"k" => 1', "map => span");
				equal(slice(mapSrc, rk, "map key"), '"k"', "map key");
				equal(slice(mapSrc, rv, "map val"), "1", "map val");
			case other:
				throw "expected map EArrayDecl, got " + Std.string(other);
		}

		final inSrc = "  item in list";
		switch HxParser.parseCompleteExprText(inSrc, false, false, file) {
			case EBinop("in", EIdent("item", rl), EIdent("list", rr), r):
				equal(slice(inSrc, r, "in binop"), "item in list", "in binop span");
				equal(slice(inSrc, rl, "in lhs"), "item", "in lhs");
				equal(slice(inSrc, rr, "in rhs"), "list", "in rhs");
			case other:
				throw "expected `in` EBinop, got " + Std.string(other);
		}

		final privAssignSrc = "  @:privateAccess obj.x = 42";
		switch HxParser.parseCompleteExprText(privAssignSrc, false, false, file) {
			case EPrivateAccess(EBinop("=", EField(_, "x", rf), EInt(42, rv), rAssign), _):
				equal(slice(privAssignSrc, rAssign, "@:privateAccess inner assignment"), "obj.x = 42",
					"@:privateAccess inner EBinop must start at `obj`, not `@`");
				equal(slice(privAssignSrc, rf, "@:privateAccess field"), "obj.x", "@:privateAccess field");
				equal(slice(privAssignSrc, rv, "@:privateAccess rhs"), "42", "@:privateAccess rhs");
			case other:
				throw "expected EPrivateAccess(EBinop(=)), got " + Std.string(other);
		}

		final assignTernarySrc = "  a = cond ? yes : no";
		switch HxParser.parseCompleteExprText(assignTernarySrc, false, false, file) {
			case EBinop("=", EIdent("a", ra), ETernary(EIdent("cond", rc), EIdent("yes", rt), EIdent("no", rf), rTern), rAssign):
				equal(slice(assignTernarySrc, rAssign, "assign ternary outer"), "a = cond ? yes : no", "assign ternary outer span");
				equal(slice(assignTernarySrc, rTern, "assign ternary inner"), "cond ? yes : no", "assign ternary inner span");
				equal(slice(assignTernarySrc, ra, "assign ternary lhs"), "a", "lhs");
				equal(slice(assignTernarySrc, rc, "assign ternary cond"), "cond", "cond");
				equal(slice(assignTernarySrc, rt, "assign ternary then"), "yes", "then");
				equal(slice(assignTernarySrc, rf, "assign ternary else"), "no", "else");
			case other:
				throw "expected EBinop(=, a, ETernary), got " + Std.string(other);
		}

		// ERange in both expression position and `for (i in start...end)` statement position.
		final rangeExprSrc = "  1...5";
		switch HxParser.parseCompleteExprText(rangeExprSrc, false, false, file) {
			case ERange(EInt(1, r1), EInt(5, r5), r):
				equal(slice(rangeExprSrc, r, "expr ERange"), "1...5", "expr ERange span");
				equal(slice(rangeExprSrc, r1, "expr ERange start"), "1", "expr ERange start");
				equal(slice(rangeExprSrc, r5, "expr ERange end"), "5", "expr ERange end");
			case other:
				throw "expected ERange, got " + Std.string(other);
		}

		final forRangeSrc = "class Loop { static function f(n:Int) { for (i in 0...n) {} } }";
		final forBody = HxFunctionDecl.getBody(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ParserStage.parse(forRangeSrc, file).getDecl()))[0]);
		switch forBody[0] {
			case SForIn("i", ERange(EInt(0, r0), EIdent("n", rn), r), _, _):
				equal(slice(forRangeSrc, r, "for ERange"), "0...n", "for ERange span");
				equal(slice(forRangeSrc, r0, "for ERange start"), "0", "for ERange start");
				equal(slice(forRangeSrc, rn, "for ERange end"), "n", "for ERange end");
			case other:
				throw "expected SForIn with ERange, got " + Std.string(other);
		}

		// EReturn (bare + value), EVars (var/final/static), ESwitch, EMacroExpr (expr/untyped/class), EMacroType.
		final bareRetSrc = "  return";
		switch HxParser.parseCompleteExprText(bareRetSrc, false, false, file) {
			case EReturn(null, r):
				equal(slice(bareRetSrc, r, "bare EReturn"), "return", "bare EReturn span");
			case other:
				throw "expected bare EReturn, got " + Std.string(other);
		}

		final varsSrc = "  var a = 1, b:Int = 2";
		switch HxParser.parseCompleteExprText(varsSrc, false, false, file) {
			case EVars(decls, r) if (decls.length == 2):
				equal(slice(varsSrc, r, "EVars"), "var a = 1, b:Int = 2", "EVars span");
			case other:
				throw "expected 2-decl EVars, got " + Std.string(other);
		}

		final staticFinalVarsSrc = "  static final k = 3";
		switch HxParser.parseCompleteExprText(staticFinalVarsSrc, false, false, file) {
			case EVars(_, r):
				equal(slice(staticFinalVarsSrc, r, "static final EVars"), "static final k = 3", "static final EVars span");
			case other:
				throw "expected static final EVars, got " + Std.string(other);
		}

		final switchSrc = "  switch (x) { case 1: 2; default: 3; }";
		switch HxParser.parseCompleteExprText(switchSrc, false, false, file) {
			case ESwitch(_, _, _, 1, r):
				equal(slice(switchSrc, r, "ESwitch"), "switch (x) { case 1: 2; default: 3; }", "ESwitch span");
			case other:
				throw "expected ESwitch with defaultArm=1, got " + Std.string(other);
		}

		final macroExprSrc = "  macro x + 1";
		final macroExprNode = HxParser.parseCompleteExprText(macroExprSrc, false, false, file);
		switch macroExprNode {
			case EMacroExpr(EBinop("+", _, _, rInner), _, r):
				equal(slice(macroExprSrc, r, "EMacroExpr"), "macro x + 1", "EMacroExpr span");
				equal(slice(macroExprSrc, rInner, "EMacroExpr inner"), "x + 1", "EMacroExpr inner span");
			case other:
				throw "expected EMacroExpr, got " + Std.string(other);
		}
		final exportedMacroExpr = new MacroSyntaxExport(new MacroSyntaxPositions(file)).argument(macroExprNode, 0);
		equal(posSlice(macroExprSrc, exportedMacroExpr.pos, "exported EMacroExpr"), "macro x + 1", "exported EMacroExpr pos");

		final macroUntypedSrc = "  macro untyped x";
		final macroUntypedNode = HxParser.parseCompleteExprText(macroUntypedSrc, false, false, file);
		switch macroUntypedNode {
			case EMacroExpr(EIdent("x", rx), ["untyped"], r):
				equal(slice(macroUntypedSrc, r, "EMacroExpr untyped"), "macro untyped x", "EMacroExpr untyped span");
				equal(slice(macroUntypedSrc, rx, "EMacroExpr untyped inner"), "x", "EMacroExpr untyped inner");
			case other:
				throw "expected untyped EMacroExpr, got " + Std.string(other);
		}
		// Exporting `macro untyped x` must succeed via wrapper EUntyped range.
		final exportedUntypedQuote = new MacroSyntaxExport(new MacroSyntaxPositions(file)).argument(macroUntypedNode, 0);
		equal(posSlice(macroUntypedSrc, exportedUntypedQuote.pos, "exported macro untyped"), "macro untyped x", "exported macro untyped pos");

		final macroTypeSrc = "  macro :Array<Int>";
		final macroTypeNode = HxParser.parseCompleteExprText(macroTypeSrc, false, false, file);
		switch macroTypeNode {
			case EMacroType("Array<Int>", r):
				equal(slice(macroTypeSrc, r, "EMacroType"), "macro :Array<Int>", "EMacroType span");
			case other:
				throw "expected EMacroType, got " + Std.string(other);
		}
		final exportedMacroType = new MacroSyntaxExport(new MacroSyntaxPositions(file)).argument(macroTypeNode, 0);
		equal(posSlice(macroTypeSrc, exportedMacroType.pos, "exported EMacroType"), "macro :Array<Int>", "exported EMacroType pos");
	}

	static function checkGroupBRewritersAndImportRoundTrip():Void {
		final file = "GroupBRew.hx";
		final rLeaf = new HxSourceRange(file, 10, 14);
		final rCont = new HxSourceRange(file, 2, 30);
		final leaf:HxExpr = EIdent("leaf", rLeaf);
		final pos = new HxPos(2, 1, 3);
		final containers:Array<{name:String, expr:HxExpr}> = [
			{name: "EField", expr: EField(leaf, "f", rCont)},
			{name: "ENullSafeField", expr: ENullSafeField(leaf, "f", rCont)},
			{name: "EMacroExpr", expr: EMacroExpr(leaf, [], rCont)},
			{name: "ESwitch", expr: ESwitch(leaf, [PWildcard], [ESourceGroup([leaf], pos)], 0, rCont)},
			{name: "ENew", expr: ENew("Box", [leaf], rCont)},
			{name: "EUnop", expr: EUnop(Negate, Prefix, leaf, rCont)},
			{name: "EBinop", expr: EBinop("+", leaf, EInt(1, rLeaf), rCont)},
			{name: "ETernary", expr: ETernary(leaf, EInt(1, rLeaf), EInt(2, rLeaf), rCont)},
			{name: "EAnon", expr: EAnon(["a"], [leaf], rCont)},
			{name: "EArrayAccess", expr: EArrayAccess(leaf, EInt(0, rLeaf), rCont)},
			{name: "ERange", expr: ERange(leaf, EInt(5, rLeaf), rCont)},
			{name: "ECast", expr: ECast(leaf, "Int", rCont)},
			{name: "ECheckType", expr: ECheckType(leaf, "Int", rCont)},
			{name: "EUntyped", expr: EUntyped(leaf, rCont)},
			{name: "EReturn", expr: EReturn(leaf, rCont)},
			{name: "EVars", expr: EVars([HxExprVarDecl.make("v", "Int", leaf, pos, false, false)], rCont)}
		];
		function extractRange(expr:HxExpr):Null<HxSourceRange> {
			return switch expr {
				case EField(_, _, r) | ENullSafeField(_, _, r) | EMacroExpr(_, _, r) | ESwitch(_, _, _, _, r) | ENew(_, _, r) | EUnop(_, _, _, r) |
					EBinop(_, _, _, r) | ETernary(_, _, _, r) | EAnon(_, _, r) | EArrayAccess(_, _, r) | ERange(_, _, r) | ECast(_, _, r) |
					ECheckType(_, _, r) | EUntyped(_, r) | EReturn(_, r) | EVars(_, r):
					r;
				case _: null;
			};
		}

		// 1. HxParser.offsetFunctionBodyColumns preserves range on all 16 rebuilt Group B containers and ESwitch.defaultArm.
		final shifted = HxParser.offsetFunctionBodyColumns([for (c in containers) SExpr(c.expr, pos)], 4);
		for (i in 0...containers.length) {
			switch shifted[i] {
				case SExpr(rebuilt, _):
					final got = extractRange(rebuilt);
					require(got != null && got.equals(rCont), "offsetFunctionBodyColumns lost range on " + containers[i].name);
					if (containers[i].name == "ESwitch")
						require(rebuilt.match(ESwitch(_, _, _, 0, _)), "offsetFunctionBodyColumns lost ESwitch defaultArm");
				case _:
					throw "expected SExpr from offsetFunctionBodyColumns";
			}
		}

		// 2. SourceFunctionBodyRewriter preserves range on all 16 rebuilt Group B containers and ESwitch.defaultArm.
		final replacedRange = new HxSourceRange("Macro.hx", 50, 55);
		final sfbRewritten = SourceFunctionBodyRewriter.body([for (c in containers) SExpr(c.expr, pos)], expr -> switch expr {
			case EIdent("leaf", _): EInt(99, replacedRange);
			case other: other;
		});
		for (i in 0...containers.length) {
			switch sfbRewritten[i] {
				case SExpr(rebuilt, _):
					final got = extractRange(rebuilt);
					require(got != null && got.equals(rCont), "SourceFunctionBodyRewriter lost range on " + containers[i].name);
					if (containers[i].name == "ESwitch")
						require(rebuilt.match(ESwitch(_, _, _, 0, _)), "SourceFunctionBodyRewriter lost ESwitch defaultArm");
				case _:
					throw "expected SExpr from SourceFunctionBodyRewriter";
			}
		}

		// 3. ExprMacroExpander.rewriteResolvedModules preserves range on rebuilt Group B containers when child calls expand.
		final callLeaf:HxExpr = ECall(EIdent("inner", rLeaf), [], rLeaf);
		final expContainers:Array<{name:String, expr:HxExpr}> = [
			{name: "EField", expr: EField(callLeaf, "f", rCont)},
			{name: "ENullSafeField", expr: ENullSafeField(callLeaf, "f", rCont)},
			{name: "ENew", expr: ENew("Box", [callLeaf], rCont)},
			{name: "EUnop", expr: EUnop(Negate, Prefix, callLeaf, rCont)},
			{name: "EBinop", expr: EBinop("+", callLeaf, EInt(1, rLeaf), rCont)},
			{name: "ETernary", expr: ETernary(callLeaf, EInt(1, rLeaf), EInt(2, rLeaf), rCont)},
			{name: "EAnon", expr: EAnon(["a"], [callLeaf], rCont)},
			{name: "EArrayAccess", expr: EArrayAccess(callLeaf, EInt(0, rLeaf), rCont)},
			{name: "ERange", expr: ERange(callLeaf, EInt(5, rLeaf), rCont)},
			{name: "ECast", expr: ECast(callLeaf, "Int", rCont)},
			{name: "ECheckType", expr: ECheckType(callLeaf, "Int", rCont)},
			{name: "EUntyped", expr: EUntyped(callLeaf, rCont)},
			{name: "EReturn", expr: EReturn(callLeaf, rCont)},
			{name: "EVars", expr: EVars([HxExprVarDecl.make("v", "Int", callLeaf, pos, false, false)], rCont)}
		];
		final fn = new HxFunctionDecl("f", Public, true, [], "Void", [for (c in expContainers) SExpr(c.expr, pos)], "");
		final cls = new HxClassDecl("GroupBRew", false, [fn], []);
		final mod = new ParsedModule("", new HxModuleDecl("", [], cls, [cls], false, false, []), file);
		final expResult = ExprMacroExpander.rewriteResolvedModules([new ResolvedModule("GroupBRew", file, mod)], (original, _, _) -> switch original {
			case ECall(EIdent("inner", _), _, _): Consume(EInt(99, replacedRange));
			case _: Recurse(call -> call);
		});
		final expBody = HxFunctionDecl.getBody(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ResolvedModule.getParsed(expResult.modules[0])
			.getDecl()))[0]);
		for (i in 0...expContainers.length) {
			switch expBody[i] {
				case SExpr(rebuilt, _):
					final got = extractRange(rebuilt);
					require(got != null && got.equals(rCont), "ExprMacroExpander lost range on " + expContainers[i].name);
				case _:
					throw "expected SExpr from ExprMacroExpander";
			}
		}

		// 4. MacroSyntaxImport round-trip restores exact HxSourceRange on imported Group B expressions.
		final roundTripSources = [
			"  arr[0]",
			"  1...5",
			"  a + b",
			"  a.b",
			"  a?.b",
			"  {x: 1}",
			"  new Box(1)",
			"  !flag",
			"  var v = 1",
			"  switch (x) { case 1: 2; default: 3; }",
			"  return x",
			"  untyped x",
			"  cast(x, Int)",
			"  c ? 1 : 2",
			"  (x : Int)",
			"  Macro",
			"  x is Foo"
		];
		for (src in roundTripSources) {
			final parsed = HxParser.parseCompleteExprText(src, false, false, file);
			final positions = new MacroSyntaxPositions(file);
			final exported = new MacroSyntaxExport(positions).argument(parsed, 0);
			final imported = new MacroSyntaxImport(positions).result(exported);
			final reExported = new MacroSyntaxExport(new MacroSyntaxPositions(file)).argument(imported, 0);
			checkPos(reExported.pos, exported.pos.file, exported.pos.min, exported.pos.max, "MacroSyntaxImport round-trip pos for `" + src + "`");
		}
		// Authored regex literal (`CRegexp`) imports as derived `ENew("EReg", ...)` keeping the regex range.
		final regexSrc = "  ~/ab/gi";
		final authoredRegex = HxParser.parseCompleteExprText(regexSrc, true, false, file);
		final regexPos = new MacroSyntaxPositions(file);
		final exportedRegex = new MacroSyntaxExport(regexPos).argument(authoredRegex, 0);
		final importedRegex = new MacroSyntaxImport(regexPos).result(exportedRegex);
		switch importedRegex {
			case ENew("EReg", [EString("ab", _, rPat), EString("gi", _, rFlags)], rNew):
				require(rNew != null && rNew.min == 2 && rNew.max == 7, "imported CRegexp ENew range must match 2..7");
				require(rPat != null && rPat.equals(rNew) && rFlags != null && rFlags.equals(rNew), "imported CRegexp args must keep range");
			case other:
				throw "expected imported CRegexp as ENew(EReg, ...), got " + Std.string(other);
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
		final pos = new HxPos(0, 1, 1);
		final id:HxExpr = EIdent("x", r);
		final cases:Array<{name:String, missing:HxExpr, unknown:HxExpr}> = [
			{name: "EBool", missing: EBool(true), unknown: EBool(true, u)},
			{name: "EString", missing: EString("x"), unknown: EString("x", false, u)},
			{name: "EInt", missing: EInt(1), unknown: EInt(1, u)},
			{name: "EFloat", missing: EFloat(1.5), unknown: EFloat(1.5, u)},
			{name: "EIdent", missing: EIdent("x"), unknown: EIdent("x", u)},
			{name: "ECall", missing: ECall(EIdent("f", r), []), unknown: ECall(EIdent("f", r), [], u)},
			{name: "EArrayDecl", missing: EArrayDecl([]), unknown: EArrayDecl([], u)},
			{name: "EEnumValue", missing: EEnumValue("Macro"), unknown: EEnumValue("Macro", u)},
			{name: "EField", missing: EField(id, "f"), unknown: EField(id, "f", u)},
			{name: "ENullSafeField", missing: ENullSafeField(id, "f"), unknown: ENullSafeField(id, "f", u)},
			{name: "EMacroExpr", missing: EMacroExpr(id, []), unknown: EMacroExpr(id, [], u)},
			{name: "EMacroType", missing: EMacroType("Int"), unknown: EMacroType("Int", u)},
			{
				name: "ESwitch",
				missing: ESwitch(id, [PWildcard], [ESourceGroup([id], pos)], 0),
				unknown: ESwitch(id, [PWildcard], [ESourceGroup([id], pos)], 0, u)
			},
			{name: "ENew", missing: ENew("Box", []), unknown: ENew("Box", [], u)},
			{name: "EUnop", missing: EUnop(LogicalNot, Prefix, id), unknown: EUnop(LogicalNot, Prefix, id, u)},
			{name: "EBinop", missing: EBinop("+", id, id), unknown: EBinop("+", id, id, u)},
			{name: "ETernary", missing: ETernary(id, id, id), unknown: ETernary(id, id, id, u)},
			{name: "EAnon", missing: EAnon(["a"], [id]), unknown: EAnon(["a"], [id], u)},
			{name: "EArrayAccess", missing: EArrayAccess(id, EInt(0, r)), unknown: EArrayAccess(id, EInt(0, r), u)},
			{name: "ERange", missing: ERange(EInt(0, r), id), unknown: ERange(EInt(0, r), id, u)},
			{name: "ECast", missing: ECast(id, "Int"), unknown: ECast(id, "Int", u)},
			{name: "ECheckType", missing: ECheckType(id, "Int"), unknown: ECheckType(id, "Int", u)},
			{name: "EUntyped", missing: EUntyped(id), unknown: EUntyped(id, u)},
			{name: "EReturn", missing: EReturn(id), unknown: EReturn(id, u)},
			{
				name: "EVars",
				missing: EVars([HxExprVarDecl.make("v", "Int", id, pos, false, false)]),
				unknown: EVars([HxExprVarDecl.make("v", "Int", id, pos, false, false)], u)
			},
			{name: "ERegexLiteral", missing: ERegexLiteral("a", "g"), unknown: ERegexLiteral("a", "g", u)}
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
		equal(ParserStage.cacheConfigurationRevision(), "hxhx-parser-schema-v16|frontend=haxe", "parser schema cache revision v16");

		final r1 = new HxSourceRange("I.hx", 10, 11);
		final r2 = new HxSourceRange("I.hx", 20, 21);
		final body1 = [HxStmt.SReturn(HxExpr.EInt(1, r1), new HxPos(5, 1, 6))];
		final body2 = [HxStmt.SReturn(HxExpr.EInt(1, r2), new HxPos(5, 1, 6))];

		// D5: TypedBodyFingerprint stays invariant across D9 and Group B range changes.
		equal(TypedBodyFingerprint.forStatements(body1), TypedBodyFingerprint.forStatements(body2), "TypedBodyFingerprint.forStatements invariant");
		equal(TypedBodyFingerprint.exactStatements(body1), TypedBodyFingerprint.exactStatements(body2), "TypedBodyFingerprint.exactStatements invariant");
		equal(TypedBodyFingerprint.forExpression(HxExpr.EInt(1, r1)), TypedBodyFingerprint.forExpression(HxExpr.EInt(1, r2)),
			"TypedBodyFingerprint.forExpression invariant");
		equal(TypedBodyFingerprint.exactExpression(HxExpr.EInt(1, r1)), TypedBodyFingerprint.exactExpression(HxExpr.EInt(1, r2)),
			"TypedBodyFingerprint.exactExpression invariant");

		// C5/D5: ParsedModuleIntegrity changes when a D9 or Group B range changes in either a function body or field initializer.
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

		final pos = new HxPos(5, 1, 6);
		final groupBPairs:Array<{name:String, a:HxExpr, b:HxExpr}> = [
			{name: "EEnumValue", a: EEnumValue("Macro", r1), b: EEnumValue("Macro", r2)},
			{name: "EMacroType", a: EMacroType("Int", r1), b: EMacroType("Int", r2)},
			{name: "ERegexLiteral", a: ERegexLiteral("a", "g", r1), b: ERegexLiteral("a", "g", r2)},
			{name: "EField", a: EField(EIdent("o", r1), "f", r1), b: EField(EIdent("o", r1), "f", r2)},
			{name: "EBinop", a: EBinop("+", EInt(1, r1), EInt(2, r1), r1), b: EBinop("+", EInt(1, r1), EInt(2, r1), r2)},
			{
				name: "ESwitch",
				a: ESwitch(EIdent("x", r1), [PWildcard], [ESourceGroup([], pos)], 0, r1),
				b: ESwitch(EIdent("x", r1), [PWildcard], [ESourceGroup([], pos)], 0, r2)
			},
			{name: "EAnon", a: EAnon(["k"], [EInt(1, r1)], r1), b: EAnon(["k"], [EInt(1, r1)], r2)}
		];
		for (pair in groupBPairs) {
			equal(TypedBodyFingerprint.forExpression(pair.a), TypedBodyFingerprint.forExpression(pair.b),
				"D5 TypedBodyFingerprint.forExpression invariant for " + pair.name);
			equal(TypedBodyFingerprint.exactExpression(pair.a), TypedBodyFingerprint.exactExpression(pair.b),
				"D5 TypedBodyFingerprint.exactExpression invariant for " + pair.name);
			final modA = buildModule([HxStmt.SExpr(pair.a, pos)], HxExpr.EInt(1, r1));
			final modB = buildModule([HxStmt.SExpr(pair.b, pos)], HxExpr.EInt(1, r1));
			require(ParsedModuleIntegrity.revision(modA) != ParsedModuleIntegrity.revision(modB),
				"ParsedModuleIntegrity must change when " + pair.name + " range changes");
		}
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
		final synthetic = new HxSourceRange(root + "/Nope.hx", 42, 54);
		require(HxLineTable.tryForFile(synthetic.file) == null, "missing source must not override a known diagnostic line");
		final nested = HxPos.fromSourceRange(synthetic, new HxPos(31, 8, 4));
		require(nested.getIndex() == 42 && nested.getSourceRange() == synthetic, "nested position lost its own range");
		require(nested.getLine() == 8 && nested.getColumn() == 4, "nested position lost the statement coordinates");
		final unknown = HxPos.fromSourceRange(synthetic, HxPos.unknown());
		require(unknown.getLine() == 1 && unknown.getColumn() == 1, "an unknown statement cannot supply coordinates");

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

		// PR 2 + PR 3: real parser, export, rewriters, import round-trip, failure policy, cache integrity, and reification smoke.
		checkFixtureProbes();
		checkGroupBParserRanges();
		checkGroupBRewritersAndImportRoundTrip();
		checkLiteralsRepeatedAndRebuilds();
		checkMissingRangeFailures();
		checkIntegrityFingerprintAndCacheRevision();
		checkReificationTallySmoke();

		Sys.println("M14_MACRO_SOURCE_POSITIONS:PASS");
	}
}
