/**
	A macro quotation lowers to the ordinary syntax that builds its `haxe.macro.Expr`.

	Each case parses a quote (`macro ...` or `macro :T`), lowers it with a scripted static-type
	probe for `$v{}` payloads, and compares the result with hand-written Haxe source through the
	parser's exact expression fingerprint. `@P` in an expectation is the quote's position record,
	`ExprDef.`, `Constant.` and the other enum owners are the fully qualified
	`haxe.macro.Expr.<Enum>.` paths. Unsupported syntax must fail with a named reason.

	The lowering roots every path it writes (`HxRootedPath`: `::haxe.macro...`, `::Std.string`,
	`::hxhxmacrohost...`) so user names cannot capture them. Source cannot spell a rooted path, so
	`rootPaths` roots the `haxe`, `Std`, and `hxhxmacrohost` chains of an expectation after parsing;
	a payload written with one of those names stays an ordinary identifier.
**/
class M14MacroReificationLoweringTest {
	static final FILE = "Main.hx";
	static final ANCHOR = new HxPos(10, 2, 3);
	static final OWNERS = [
		"ExprDef",
		"Constant",
		"Binop",
		"Unop",
		"ComplexType",
		"StringLiteralKind",
		"EFieldKind",
		"FunctionKind",
		"QuoteStatus",
		"TypeParam",
		"TypeDefKind",
		"AbstractFlag",
		"FieldType",
		"Access"
	];

	static var types:Map<String, String> = new Map();

	static function probe(payload:HxExpr):TyType {
		return switch payload {
			case ENull: TyType.fromHintText("Null");
			case EIdent(name) | EEnumValue(name) if (types.exists(name)): TyType.fromHintText(types.get(name));
			case ECall(EIdent("next"), []): TyType.fromHintText("Null<Int>");
			case _: TyType.unknown();
		};
	}

	static function lower(source:String, inMacroContext:Bool = false):HxExpr {
		return switch HxParser.parseExprText(source, FILE) {
			case EMacroExpr(inner, wrappers): MacroReificationLowering.lowerExpression(inner, wrappers, FILE, ANCHOR, probe, inMacroContext);
			case EMacroType(text): MacroReificationLowering.lowerType(text, FILE, ANCHOR);
			case other: throw "not a quotation: " + Std.string(other);
		};
	}

	static function position(index:Int):String
		return 'cast({file: "' + FILE + '", min: ' + index + ', max: ' + index + '}, haxe.macro.Expr.Position)';

	static function rangePos(min:Int, max:Int):String
		return 'cast({file: "' + FILE + '", min: ' + min + ', max: ' + max + '}, haxe.macro.Expr.Position)';

	static function expand(expected:String):String {
		var text = StringTools.replace(expected, "@P", position(ANCHOR.getIndex()));
		for (owner in OWNERS)
			text = StringTools.replace(text, " " + owner + ".", " haxe.macro.Expr." + owner + ".");
		return text;
	}

	static final ROOTS = ["haxe", "Std", "hxhxmacrohost"];

	/** Root the generated chains of an expectation; the shapes are those the expectations use. */
	static function rootPaths(expression:HxExpr):HxExpr {
		return switch expression {
			case EField(EIdent(name), field) if (ROOTS.indexOf(name) >= 0): EField(EIdent(HxRootedPath.PREFIX + name), field);
			case EField(inner, field): EField(rootPaths(inner), field);
			case ECall(callee, arguments): ECall(rootPaths(callee), [for (argument in arguments) rootPaths(argument)]);
			case EAnon(names, values): EAnon(names, [for (value in values) rootPaths(value)]);
			case EArrayDecl(values): EArrayDecl([for (value in values) rootPaths(value)]);
			case ECast(inner, hint): ECast(rootPaths(inner), hint);
			case ETernary(condition, whenTrue, whenFalse): ETernary(rootPaths(condition), rootPaths(whenTrue), rootPaths(whenFalse));
			case other: other;
		};
	}

	static function expectExpr(label:String, source:String, wantedExpr:HxExpr, inMacroContext:Bool = false):Void {
		final lowered = TypedBodyFingerprint.exactExpression(lower(source, inMacroContext));
		final wanted = TypedBodyFingerprint.exactExpression(wantedExpr);
		if (lowered != wanted)
			throw label + ": lowered syntax differs from the expectation\n  lowered:  " + lowered + "\n  expected: " + wanted;
	}

	static function expectedPathSplice(partsSource:String, posSource:String, suffix:String = ""):HxExpr {
		final p = HxPos.unknown();
		final partsName = "__hxhx_p_parts" + suffix;
		final posName = "__hxhx_p_pos" + suffix;
		final exprName = "__hxhx_p_expr" + suffix;
		final idxName = "__hxhx_p_i" + suffix;
		final partName = "__hxhx_p_part" + suffix;
		final payload = rootPaths(HxParser.parseExprText(expand(partsSource)));
		final at = rootPaths(HxParser.parseExprText(expand(posSource)));
		final first = rootPaths(HxParser.parseExprText(expand('{expr: ExprDef.EConst( Constant.CIdent(' + partName + ')), pos: ' + posName + '}')));
		final next = rootPaths(HxParser.parseExprText(expand('{expr: ExprDef.EField(' + exprName + ', ' + partName + ', EFieldKind.Normal), pos: ' + posName
			+ '}')));
		return HxExpr.ESourceGroup([
			HxExpr.EVars([HxExpr.EVariableDeclaration(partsName, "", payload, p, true, false)]),
			HxExpr.EVars([HxExpr.EVariableDeclaration(posName, "", at, p, true, false)]),
			HxExpr.EVars([
				HxExpr.EVariableDeclaration(exprName, "Null<haxe.macro.Expr>", HxExpr.ENull, p, false, false)
			]),
			HxExpr.EVars([HxExpr.EVariableDeclaration(idxName, "", HxExpr.EInt(0), p, false, false)]),
			HxExpr.EWhile(HxExpr.EBinop("<", HxExpr.EIdent(idxName), HxExpr.EField(HxExpr.EIdent(partsName), "length")), [
				HxExpr.EVars([
					HxExpr.EVariableDeclaration(partName, "", HxExpr.EArrayAccess(HxExpr.EIdent(partsName), HxExpr.EIdent(idxName)), p, true, false)
				]),
				HxExpr.EBinop("=", HxExpr.EIdent(exprName), HxExpr.ETernary(HxExpr.EBinop("==", HxExpr.EIdent(exprName), HxExpr.ENull), first, next)),
				HxExpr.EBinop("=", HxExpr.EIdent(idxName), HxExpr.EBinop("+", HxExpr.EIdent(idxName), HxExpr.EInt(1)))
			], true, p, Normal),
			HxExpr.EIdent(exprName)
		], p);
	}

	static function expect(label:String, source:String, expected:String, inMacroContext:Bool = false):Void {
		expectExpr(label, source, rootPaths(HxParser.parseExprText(expand(expected))), inMacroContext);
	}

	static function expectFailure(label:String, source:String, fragment:String, inMacroContext:Bool = false, ?forbidden:String):Void {
		final message = try {
			lower(source, inMacroContext);
			"";
		} catch (error:String) {
			error;
		}
		if (!StringTools.startsWith(message, "macro reification:") && !StringTools.startsWith(message, "macro syntax export:"))
			throw label + ": expected a named failure, got `" + message + "`";
		if (message.indexOf(fragment) < 0)
			throw label + ": expected `" + fragment + "` in `" + message + "`";
		if (forbidden != null && message.indexOf(forbidden) >= 0)
			throw label + ": diagnostic leaked `" + forbidden + "` in `" + message + "`";
	}

	static function expectCompleteParseFailure(label:String, source:String):Void {
		var failed = false;
		try {
			HxParser.parseCompleteExprText(source);
		} catch (_:HxParseError) {
			failed = true;
		} catch (_:String) {
			failed = true;
		}
		if (!failed)
			throw label + ": expected parse failure matching upstream Haxe 4.3.7 for `" + source + "`";
	}

	/** Every lowered position record inside a sliced `macro class` body must equal the quote anchor. */
	static function assertAllPositionRecordsAtAnchor(label:String, expression:HxExpr, expectedIndex:Int):Void {
		var sawPosition = false;
		function walk(node:HxExpr):Void {
			switch node {
				case EAnon(["file", "min", "max"], [EString(_), EInt(min), EInt(max)]):
					sawPosition = true;
					if (min != expectedIndex || max != expectedIndex)
						throw label + ": slice-relative position leaked (min=" + min + ", max=" + max + ", expected=" + expectedIndex + ")";
				case EAnon(_, values):
					for (value in values)
						walk(value);
				case EArrayDecl(values):
					for (value in values)
						walk(value);
				case ECall(callee, arguments):
					walk(callee);
					for (argument in arguments)
						walk(argument);
				case EField(inner, _):
					walk(inner);
				case ECast(inner, _):
					walk(inner);
				case ECheckType(inner, _):
					walk(inner);
				case ETernary(c, t, f):
					walk(c);
					walk(t);
					walk(f);
				case EBinop(_, l, r):
					walk(l);
					walk(r);
				case EUnop(_, _, inner):
					walk(inner);
				case EParenthesized(inner, _):
					walk(inner);
				case _:
			}
		}
		walk(expression);
		if (!sawPosition)
			throw label + ": expected at least one lowered position record";
	}

	static function constant(definition:String):String
		return "{expr: ExprDef.EConst( Constant." + definition + "), pos: @P}";

	static function constantAt(definition:String, min:Int, max:Int):String
		return "{expr: ExprDef.EConst( Constant." + definition + "), pos: " + rangePos(min, max) + "}";

	/**
		Type `class <moduleName> { static function run(<parameters>) <body> }` against the standard
		library, optionally inside a macro compilation and/or with the plugin support classpath.
	**/
	static function typeQuotes(parameters:String, body:String, inMacroCompilation:Bool = false, withSupportClassPath:Bool = false,
			packagePath:String = ""):TypedModule {
		final modulePath = packagePath.length == 0 ? "Quotes" : packagePath + ".Quotes";
		final relativeFile = packagePath.length == 0 ? "Quotes.hx" : packagePath.split(".").join("/") + "/Quotes.hx";
		final root = haxe.io.Path.normalize(sys.FileSystem.absolutePath("checks"));
		final filePath = root + "/" + relativeFile;
		final packageHeader = packagePath.length == 0 ? "" : "package " + packagePath + ";\n";
		final parsed = ParserStage.parse(packageHeader
			+ "import haxe.macro.Expr;\nclass Quotes {\n  static function run("
			+ parameters
			+ "):Expr "
			+ body
			+ "\n}\n", filePath);
		final resolved = new ResolvedModule(modulePath, filePath, parsed);
		final args = hxhx.Stage1Compiler.Stage1Args.parse(["-main", modulePath], true);
		if (args == null)
			throw "typed quotation fixture could not locate its standard library";
		final standardRoot = hxhx.Stage1Compiler.Stage1Args.getStandardLibraryRoot(args);
		final paths = withSupportClassPath ? [
			root,
			haxe.io.Path.normalize(sys.FileSystem.absolutePath("packages/hxhx-core/src")),
			standardRoot
		] : [root, standardRoot];
		final macroContext = inMacroCompilation ? MacroCompilationContext.forMacroClassPaths([root], paths) : null;
		final index = TyperIndex.buildHeaders([resolved]);
		final loader = new ModuleLoader(paths, new haxe.ds.StringMap<String>(), index, null, false, null, null, macroContext);
		loader.markResolvedAlready([resolved]);
		return TyperStage.typeResolvedModule(resolved, index, loader);
	}

	static function expectTypedFailure(label:String, run:() -> Void, fragment:String, ?forbidden:String):Void {
		final message = try {
			run();
			"";
		} catch (error:TyperError) {
			error.toString();
		}
		if (message.indexOf(fragment) < 0)
			throw label + ": expected `" + fragment + "`, got `" + message + "`";
		if (forbidden != null && message.indexOf(forbidden) >= 0)
			throw label + ": diagnostic leaked `" + forbidden + "` in `" + message + "`";
	}

	/**
		Typed lowering: rooted paths resolve, project with their ordinary spelling, non-plugin
		`$v{}` on `Null<T>`/`Array<T>` fails like upstream without leaking `hxhxmacrohost`, and
		macro compilations resolve or report the plugin support module.
	**/
	static function typedRoots():Void {
		// A target package can contain the same directory pair as the macro library.
		// Only a real macro compilation should require an opaque position here.
		final nested = "terrace.haxe.macro";
		function located(bound:String):String
			return 'return {expr: EConst(CIdent("pebble")), pos: {min: 17, file: "bay", max: $bound}};';
		typeQuotes("", located("29"), false, false, nested);
		expectTypedFailure("opaque position in a macro root", () -> typeQuotes("", located("29"), true, false, nested),
			"is not compatible with haxe.macro.Expr.Position");
		expectTypedFailure("target position bounds", () -> typeQuotes("", located("false"), false, false, nested), "is not compatible with Int");

		final typed = typeQuotes("n:Int, Std:Float, haxe:Int", "return macro $v{n};");
		var stringCall = false;
		for (statement in TypedBodySource.statements(typed.getTypedClasses()[0].getFunctions()[0].getBody()))
			TypedBackendSourceWalk.statement(statement, node -> {
				switch node {
					case EIdent(name) if (HxRootedPath.isRooted(name)):
						throw "typed projection kept the rooted name `" + name + "`";
					case _:
				}
				final call = TypedExactStaticCallSource.decode(node);
				if (call != null)
					switch TypedExactStaticCallSource.ordinaryCall(call) {
						case ECall(EField(EIdent("Std"), "string"), [EIdent("n")]): stringCall = true;
						case _:
					}
			}, _ -> {});
		if (!stringCall)
			throw "`$v{}` on an Int did not project to the canonical `Std.string(n)` call";
		// Outside a macro compilation, `$v{}` on Null<T> or Array<T> fails with upstream's
		// `Context.makeExpr` error instead of leaking `hxhxmacrohost.MacroReificationValues`.
		expectTypedFailure("non-plugin nullable $v{}", () -> typeQuotes("maybe:Null<Int>", "return macro $v{maybe};"),
			"Class<haxe.macro.Context> has no field makeExpr", "hxhxmacrohost.MacroReificationValues");
		expectTypedFailure("non-plugin array $v{}", () -> typeQuotes("words:Array<String>", "return macro $v{words};"),
			"Class<haxe.macro.Context> has no field makeExpr", "hxhxmacrohost.MacroReificationValues");
		// Even a module in package `haxe.macro` compiled in an ordinary target build (where
		// `isMacroModule()` is true for `Position` typedefs but `omitsMacroBodies()` is true)
		// must still fail like upstream rather than emitting the plugin-only helper.
		expectTypedFailure("non-plugin haxe.macro package array $v{}",
			() -> typeQuotes("words:Array<String>", "return macro $v{words};", false, false, "haxe.macro"), "Class<haxe.macro.Context> has no field makeExpr",
			"hxhxmacrohost.MacroReificationValues");

		// Inside a macro compilation without the plugin support classpath, the missing helper is named.
		expectTypedFailure("macro compilation missing support module", () -> typeQuotes("maybe:Null<Int>", "return macro $v{maybe};", true, false),
			"the support module hxhxmacrohost.MacroReificationValues is not on the classpath");

		// Inside a macro compilation with the plugin support classpath, both Null<T> and Array<T> type cleanly.
		typeQuotes("maybe:Null<Int>, words:Array<String>", "return macro [$v{maybe}, $v{words}];", true, true);
		typeQuotes("labels:Array<String>", "return macro $v{[for (label in labels) label.toUpperCase()]};", true, true);

		// Path splices (`$p{parts}`) must type against the standard library alone without pulling
		// macro-only `haxe.macro.MacroStringTools` into target builds.
		final pathTyped = typeQuotes("parts:Array<String>", "return macro $p{parts};");
		final loweredPathFn = TypedControlLowering.functionBody(pathTyped.getTypedClasses()[0].getFunctions()[0]);
		for (statement in TypedBodySource.statements(loweredPathFn.getBody()))
			TypedBackendSourceWalk.statement(statement, node -> {
				switch node {
					case EIdent(name) if (HxRootedPath.isRooted(name)):
						throw "typed path splice projection kept the rooted name `" + name + "`";
					case _:
				}
			}, _ -> {});
	}

	static function expectParseFailure(label:String, source:String, fragment:String):Void {
		final message = try {
			HxParser.parseExprText(source);
			"";
		} catch (error:HxParseError) {
			error.message;
		}
		if (message.length == 0)
			throw label + ": expected parse failure for `" + source + "`";
		if (message.indexOf(fragment) < 0)
			throw label + ": expected `" + fragment + "` in `" + message + "`";
	}

	static function typedVarNameSplices():Void {
		typeQuotes("vname:String, ethis:Expr", "return macro var $vname = $ethis;");
		typeQuotes("vname:String", "return macro final $vname = 1;");
		typeQuotes("a:String, b:String", "return macro var $a = 1, $b:Int = 2;");
		typeQuotes("vname:String, ethis:Expr", "return macro { var $vname = $ethis; return $i{vname}; };");
		typeQuotes("ct:haxe.macro.Expr.ComplexType", "return macro (null : $ct);");
		typeQuotes("ct:haxe.macro.Expr.ComplexType", "return macro { var x:$ct = null; x; };");
		typeQuotes("ct:haxe.macro.Expr.ComplexType",
			"final td:haxe.macro.Expr.TypeDefinition = macro class Box { function f() return (null : $ct); }; return macro null;");
	}

	/** Compile the lowering itself. Bare syntax constructors share names with the macro API. */
	static function typeLowering():Void {
		final root = "packages/hxhx-core/src";
		final modules = [
			for (name in ["MacroReificationLowering", "MacroReificationSyntax"]) {
				final path = root + "/" + name + ".hx";
				new ResolvedModule(name, path, ParserStage.parse(sys.io.File.getContent(path), path));
			}
		];
		final index = TyperIndex.buildHeaders(modules);
		final loader = new ModuleLoader([root, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready(modules);
		for (module in modules)
			TyperStage.typeResolvedModule(module, index, loader, true);
	}

	static function main():Void {
		typeLowering();
		types = [
			"n" => "Int",
			"f" => "Float",
			"s" => "String",
			"b" => "Bool",
			"maybe" => "Null<Int>",
			"tag" => "Null<ComplexType>",
			"words" => "Array<String>",
			"grid" => "Array<Null<Int>>",
			"obj" => "{a:Int}",
			"haxe" => "Int",
			"Std" => "Float"
		];

		// Admitted D9 + Group B nodes carry their exact written ranges; remaining unadmitted nodes
		// (D2 singletons and legacy `HxPos` wrappers) inherit or keep their existing positions.
		expect("int", "macro 1", constantAt('CInt("1", null)', 6, 7));
		expect("string", "macro \"x\"", constantAt('CString("x", StringLiteralKind.DoubleQuotes)', 6, 9));
		expect("ident", "macro foo", constantAt('CIdent("foo")', 6, 9));
		expect("binop", "macro a + 1",
			"{expr: ExprDef.EBinop( Binop.OpAdd, "
			+ constantAt('CIdent("a")', 6, 7)
			+ ", "
			+ constantAt('CInt("1", null)', 10, 11)
			+ "), pos: "
			+ rangePos(6, 11)
			+ "}");
		expect("field", "macro a.b", "{expr: ExprDef.EField("
			+ constantAt('CIdent("a")', 6, 7)
			+ ', "b", EFieldKind.Normal), pos: '
			+ rangePos(6, 9)
			+ "}");
		expect("call", "macro f(a)",
			"{expr: ExprDef.ECall("
			+ constantAt('CIdent("f")', 6, 7)
			+ ", ["
			+ constantAt('CIdent("a")', 8, 9)
			+ "]), pos: "
			+ rangePos(6, 10)
			+ "}");
		expect("if without else", "macro if (c) 1",
			"{expr: ExprDef.EIf("
			+ constantAt('CIdent("c")', 10, 11)
			+ ", "
			+ constantAt('CInt("1", null)', 13, 14)
			+ ", null), pos: "
			+ rangePos(6, 14)
			+ "}");
		expect("untyped", "macro untyped x", "{expr: ExprDef.EUntyped(" + constantAt('CIdent("x")', 14, 15) + "), pos: @P}");
		expect("unary", "macro !x", "{expr: ExprDef.EUnop( Unop.OpNot, false, "
			+ constantAt('CIdent("x")', 7, 8)
			+ "), pos: "
			+ rangePos(6, 8)
			+ "}");

		// A brace group owns its own parser position (index 6 in this text); its literal child keeps its range.
		expect("block", "macro { 1; }", "{expr: ExprDef.EBlock(["
			+ constantAt('CInt("1", null)', 8, 9)
			+ "]), pos: "
			+ position(6)
			+ "}");

		// `$v{}` selects the constant from the payload's static type.
		expect("value int", "macro $v{n}", constantAt("CInt(Std.string(n), null)", 6, 11));
		expect("value float", "macro $v{f}", constantAt("CFloat(Std.string(f), null)", 6, 11));
		expect("value string", "macro $v{s}", constantAt("CString(s, StringLiteralKind.DoubleQuotes)", 6, 11));
		expect("value bool", "macro $v{b}", constantAt('CIdent(b ? "true" : "false")', 6, 11));
		expect("value null", "macro $v{null}", constantAt('CIdent("null")', 6, 14));
		expect("value nullable (macro)", "macro $v{maybe}", "hxhxmacrohost.MacroReificationValues.nullableInt(maybe, " + rangePos(6, 15) + ")", true);
		// The helper reads a nullable payload once; a call payload must not be repeated.
		expect("value nullable call (macro)", "macro $v{next()}", "hxhxmacrohost.MacroReificationValues.nullableInt(next(), " + rangePos(6, 16) + ")", true);
		expect("nullable enum in macro", "macro $v{tag}", "haxe.macro.Context.makeExpr(tag, " + rangePos(6, 13) + ")", true);
		expectFailure("nullable enum outside macro", "macro $v{tag}", "Class<haxe.macro.Context> has no field makeExpr", false);
		expect("value array (macro)", "macro $v{words}", "hxhxmacrohost.MacroReificationValues.strings(words, " + rangePos(6, 15) + ")", true);
		// Outside a macro context, helper-backed `$v{}` fails like upstream rather than naming `hxhxmacrohost`.
		expectFailure("value nullable outside macro context", "macro $v{maybe}", "Class<haxe.macro.Context> has no field makeExpr", false,
			"hxhxmacrohost.MacroReificationValues");
		expectFailure("value nullable call outside macro context", "macro $v{next()}", "Class<haxe.macro.Context> has no field makeExpr", false,
			"hxhxmacrohost.MacroReificationValues");
		expectFailure("value array outside macro context", "macro $v{words}", "Class<haxe.macro.Context> has no field makeExpr", false,
			"hxhxmacrohost.MacroReificationValues");
		expectFailure("value nested array", "macro $v{grid}", "arrays of Int, Float, Bool, or String; this payload has type Array<Null<Int>>", true);

		// Generated paths are rooted; a payload named like a root keeps naming the user's value.
		switch lower("macro 1") {
			case EAnon(_, [
				ECall(EField(EField(EField(EField(EIdent(root), "macro"), "Expr"), "ExprDef"), "EConst"), _),
				_
			]):
				if (root != HxRootedPath.PREFIX + "haxe")
					throw "constructor root: expected a rooted `haxe`, got `" + root + "`";
			case other:
				throw "constructor root: unexpected shape " + Std.string(other);
		}
		expect("value named haxe", "macro $v{haxe}", constantAt("CInt(Std.string(haxe), null)", 6, 14));
		expect("value named Std", "macro $v{Std}", constantAt("CFloat(Std.string(Std), null)", 6, 13));
		switch lower("macro $v{Std}") {
			case EAnon(_, [
				ECall(_, [
					ECall(_, [
						ECall(EField(EIdent(root), "string"), [EIdent("Std") | EEnumValue("Std")]),
						ENull
					])
				]),
				_
			]):
				if (root != HxRootedPath.PREFIX + "Std")
					throw "value conversion root: expected a rooted `Std`, got `" + root + "`";
			case other:
				throw "value named Std: unexpected shape " + Std.string(other);
		}

		// Identifier, expression, block, array, field, and type-path splices.
		expect("ident splice", "macro $i{name}", "{expr: ExprDef.EConst( Constant.CIdent(name)), pos: " + rangePos(6, 14) + "}");
		expect("expr splice", "macro $e{e}", "e");
		expect("bare splice", "macro $e + 1",
			"{expr: ExprDef.EBinop( Binop.OpAdd, e, "
			+ constantAt('CInt("1", null)', 11, 12)
			+ "), pos: "
			+ rangePos(6, 12)
			+ "}");
		expect("block splice", "macro $b{es}", "{expr: ExprDef.EBlock(es), pos: " + rangePos(6, 12) + "}");
		expect("array splice alone", "macro [$a{es}]", "{expr: ExprDef.EArrayDecl(es), pos: " + rangePos(6, 14) + "}");
		expect("array splice as sole argument", "macro f($a{es})",
			"{expr: ExprDef.ECall("
			+ constantAt('CIdent("f")', 6, 7)
			+ ", es), pos: "
			+ rangePos(6, 15)
			+ "}");
		expect("array splice beside an argument", "macro f(0, $a{es})",
			"{expr: ExprDef.ECall("
			+ constantAt('CIdent("f")', 6, 7)
			+ ", ["
			+ constantAt('CInt("0", null)', 8, 9)
			+ ", {expr: ExprDef.EArrayDecl(es), pos: "
			+ rangePos(11, 17)
			+ "}]), pos: "
			+ rangePos(6, 18)
			+ "}");
		expect("array splice in place", "macro $a{es}", "{expr: ExprDef.EArrayDecl(es), pos: " + rangePos(6, 12) + "}");
		expect("array splice as sole block entry", "macro { $a{es}; }", "{expr: ExprDef.EBlock(es), pos: " + position(6) + "}");
		expect("spread", "macro f(...xs)",
			"{expr: ExprDef.ECall("
			+ constantAt('CIdent("f")', 6, 7)
			+ ", [{expr: ExprDef.EUnop( Unop.OpSpread, false, "
			+ constantAt('CIdent("xs")', 11, 13)
			+ "), pos: "
			+ rangePos(8, 13)
			+ "}]), pos: "
			+ rangePos(6, 14)
			+ "}");
		expect("int suffix", "macro 1i32", constantAt('CInt("1", "i32")', 6, 10));
		expect("float suffix", "macro 1.5f64", constantAt('CFloat("1.5", "f64")', 6, 12));
		expect("field splice", "macro o.$name",
			"{expr: ExprDef.EField("
			+ constantAt('CIdent("o")', 6, 7)
			+ ", name, EFieldKind.Normal), pos: "
			+ rangePos(6, 13)
			+ "}");
		expect("type path splice", "macro new $tp(1)",
			"{expr: ExprDef.ENew(tp, ["
			+ constantAt('CInt("1", null)', 14, 15)
			+ "]), pos: "
			+ rangePos(6, 16)
			+ "}");
		expect("type path splice with type arguments", "macro new $tp<Int>(1)",
			'{expr: ExprDef.ENew({pack: tp.pack, name: tp.name, sub: tp.sub, params: [ TypeParam.TPType( ComplexType.TPath({pack: [], name: "Int", params: [], sub: null}))]}, ['
			+ constantAt('CInt("1", null)', 19, 20)
			+ "]), pos: "
			+ rangePos(6, 21)
			+ "}");
		expect("type path splice with spliced type argument", "macro new $tp<$t>()",
			"{expr: ExprDef.ENew({pack: tp.pack, name: tp.name, sub: tp.sub, params: [ TypeParam.TPType(t)]}, []), pos: " + rangePos(6, 19) + "}");
		expect("type path splice with nested parameterized splice", "macro new $tp<$inner<Int>>()",
			'{expr: ExprDef.ENew({pack: tp.pack, name: tp.name, sub: tp.sub, params: [ TypeParam.TPType( ComplexType.TPath({pack: inner.pack, name: inner.name, sub: inner.sub, params: [ TypeParam.TPType( ComplexType.TPath({pack: [], name: "Int", params: [], sub: null}))]}))]}, []), pos: ' +
			rangePos(6, 28) + "}");
		expect("quoted type with parameterized splice", "macro : $inner<Int>",
			' ComplexType.TPath({pack: inner.pack, name: inner.name, sub: inner.sub, params: [ TypeParam.TPType( ComplexType.TPath({pack: [], name: "Int", params: [], sub: null}))]})');
		expect("type path splice expression type argument", "macro new $tp<1>()",
			'{expr: ExprDef.ENew({pack: tp.pack, name: tp.name, sub: tp.sub, params: [ TypeParam.TPExpr({expr: ExprDef.EConst( Constant.CInt("1", null)), pos: @P})]}, []), pos: ' +
			rangePos(6, 18) + "}");
		expect("quoted type with expression type parameter", "macro : Foo<1>",
			' ComplexType.TPath({pack: [], name: "Foo", params: [ TypeParam.TPExpr({expr: ExprDef.EConst( Constant.CInt("1", null)), pos: @P})], sub: null})');
		expectFailure("malformed type path splice type argument", "macro new $tp<+>()", "type arguments on `new $tp<+>` could not be read");

		// Variable-name splices (`macro var $vname = ...`, `macro final $vname = ...`, and block `var`).
		final varDecl = (nameExpr:String, posIndex:Int, typeExpr:String, initExpr:String, isFinal:Bool) -> "{name: "
			+ nameExpr
			+ ", namePos: "
			+ position(posIndex)
			+ ", type: "
			+ typeExpr
			+ ", expr: "
			+ initExpr
			+ ", isFinal: "
			+ (isFinal ? "true" : "false")
			+ ", isStatic: false, meta: []}";
		expect("var name splice", "macro var $vname = $e",
			"{expr: ExprDef.EVars(["
			+ varDecl("vname", 10, "null", "e", false)
			+ "]), pos: "
			+ rangePos(6, 21)
			+ "}");
		expect("final name splice", "macro final $vname = 1",
			"{expr: ExprDef.EVars(["
			+ varDecl("vname", 12, "null", constantAt('CInt("1", null)', 21, 22), true)
			+ "]), pos: "
			+ rangePos(6, 22)
			+ "}");
		expect("multi var name splice", "macro var $a = 1, $b:Int = 2",
			"{expr: ExprDef.EVars(["
			+ varDecl("a", 10, "null", constantAt('CInt("1", null)', 15, 16), false)
			+ ", "
			+ varDecl("b", 18, ' ComplexType.TPath({pack: [], name: "Int", params: [], sub: null})', constantAt('CInt("2", null)', 27, 28), false)
			+ "]), pos: "
			+ rangePos(6, 28)
			+ "}");
		expect("mixed var name splice", "macro var $a = 1, b = 2",
			"{expr: ExprDef.EVars(["
			+ varDecl("a", 10, "null", constantAt('CInt("1", null)', 15, 16), false)
			+ ", "
			+ varDecl('"b"', 18, "null", constantAt('CInt("2", null)', 22, 23), false)
			+ "]), pos: "
			+ rangePos(6, 23)
			+ "}");
		expect("var name splice without initializer", "macro var $vname",
			"{expr: ExprDef.EVars(["
			+ varDecl("vname", 10, "null", "null", false)
			+ "]), pos: "
			+ rangePos(6, 16)
			+ "}");
		expect("typed var name splice without initializer", "macro var $vname:Int",
			"{expr: ExprDef.EVars(["
			+ varDecl("vname", 10, ' ComplexType.TPath({pack: [], name: "Int", params: [], sub: null})', "null", false)
			+ "]), pos: "
			+ rangePos(6, 20)
			+ "}");
		expect("block var name splice", "macro { var $vname = $e; }",
			"{expr: ExprDef.EBlock([{expr: ExprDef.EVars(["
			+ varDecl("vname", 12, "null", "e", false)
			+ "]), pos: "
			+ rangePos(8, 23)
			+ "}]), pos: "
			+ position(6)
			+ "}");
		expect("pos on var name splice", "macro @:pos(p) var $vname = $e",
			"{expr: ExprDef.EVars([{name: vname, namePos: p, type: null, expr: e, isFinal: false, isStatic: false, meta: []}]), pos: p}");

		// Variable-name splices are gated on `inMacroQuote`: runtime `var $x = 1` must fail parsing.
		expectParseFailure("runtime var dollar name", "var $x = 1", "Expected variable name");
		expectParseFailure("runtime block var dollar name", "{ var $x = 1; }", "Expected variable name");
		expectParseFailure("var dollar name inside expression splice", "macro ${ var $x = 1; }", "Expected variable name");
		expectParseFailure("braced splice in macro var name", "macro var ${name} = 1", "Expected variable name");

		// `@:pos(p)` binds to the unary expression and replaces every position inside it.
		expect("pos on a call", "macro @:pos(p) f(1)",
			'{expr: ExprDef.ECall({expr: ExprDef.EConst( Constant.CIdent("f")), pos: p}, [{expr: ExprDef.EConst( Constant.CInt("1", null)), pos: p}]), pos: p}');
		expect("pos on an operand", "macro @:pos(p) 1 + 2",
			'{expr: ExprDef.EBinop( Binop.OpAdd, {expr: ExprDef.EConst( Constant.CInt("1", null)), pos: p}, '
			+ constantAt('CInt("2", null)', 19, 20)
			+ "), pos: "
			+ rangePos(6, 20)
			+ "}");

		// Type quotations.
		final path = (name:String) -> ' ComplexType.TPath({pack: [], name: "' + name + '", params: [], sub: null})';
		expect("type path", "macro :X", path("X"));
		expect("function type", "macro :X->Y", " ComplexType.TFunction([" + path("X") + "], " + path("Y") + ")");
		expect("type arguments", "macro :Array<Int>",
			' ComplexType.TPath({pack: [], name: "Array", params: [ TypeParam.TPType(' + path("Int") + ")], sub: null})");
		expect("module sub-type", "macro :haxe.macro.Expr.ExprDef", ' ComplexType.TPath({pack: ["haxe", "macro"], name: "Expr", params: [], sub: "ExprDef"})');
		expect("optional named", "macro :(?a:Int)->Void",
			" ComplexType.TFunction([ ComplexType.TParent( ComplexType.TOptional( ComplexType.TNamed(\"a\", "
			+ path("Int")
			+ ")))], "
			+ path("Void")
			+ ")");

		// `$name` inside a quoted type is a `ComplexType` value (haxe.macro.TypeTools.nullable).
		expect("type splice", "macro :$t", "t");
		expect("type splice argument", "macro :Null<$complexType>",
			' ComplexType.TPath({pack: [], name: "Null", params: [ TypeParam.TPType(complexType)], sub: null})');

		// `macro class` and `macro interface` lower to real `TypeDefinition` syntax in both ordinary and macro modules.
		expect("empty macro class", "macro class Foo {}",
			'{pack: [], name: "Foo", doc: null, pos: @P, meta: [], params: [], isExtern: false, kind: TypeDefKind.TDClass(null, [], false, false, false), fields: []}');
		expect("anonymous macro class", "macro class {}",
			'{pack: [], name: "", doc: null, pos: @P, meta: [], params: [], isExtern: false, kind: TypeDefKind.TDClass(null, [], false, false, false), fields: []}');
		final macroContextClass = TypedBodyFingerprint.exactExpression(lower("macro class Foo { public static var x:Int = 1; }", true));
		final normalContextClass = TypedBodyFingerprint.exactExpression(lower("macro class Foo { public static var x:Int = 1; }", false));
		if (macroContextClass != normalContextClass)
			throw "macro class lowering must match across macro and ordinary contexts";
		expect("macro class fields and access",
			'macro class X extends Base implements I1 { public static var x:Int = 1; final y:String; private var p(get, never):Bool = true; function decl():Void; }',
			'{pack: [], name: "X", doc: null, pos: @P, meta: [], params: [], isExtern: false, kind: TypeDefKind.TDClass({pack: [], name: "Base", params: [], sub: null}, [{pack: [], name: "I1", params: [], sub: null}], false, false, false), fields: ['
			+ '{name: "x", doc: null, access: [ Access.APublic, Access.AStatic], kind: FieldType.FVar('
			+ path("Int")
			+ ", "
			+ constant('CInt("1", null)')
			+ "), pos: @P, meta: []},"
			+ '{name: "y", doc: null, access: [ Access.AFinal], kind: FieldType.FVar('
			+ path("String")
			+ ", null), pos: @P, meta: []},"
			+ '{name: "p", doc: null, access: [ Access.APrivate], kind: FieldType.FProp("get", "never", '
			+ path("Bool")
			+ ", "
			+ constant('CIdent("true")')
			+ "), pos: @P, meta: []},"
			+ '{name: "decl", doc: null, access: [], kind: FieldType.FFun({args: [], ret: '
			+ path("Void")
			+ ", expr: null, params: []}), pos: @P, meta: []}]}");
		expect("macro interface heritage", "macro interface I extends A extends B { function f():Void; }",
			'{pack: [], name: "I", doc: null, pos: @P, meta: [], params: [], isExtern: false, kind: TypeDefKind.TDClass({pack: [], name: "A", params: [], sub: null}, [{pack: [], name: "B", params: [], sub: null}], true, false, false), fields: ['
			+ '{name: "f", doc: null, access: [], kind: FieldType.FFun({args: [], ret: '
			+ path("Void")
			+ ", expr: null, params: []}), pos: @P, meta: []}]}");
		expect("macro class splices", "macro class $cls extends $superTp { public var $fieldName:$t = $v{n}; static function $fn(v:$t):$r { $b{es}; } }",
			'{pack: [], name: cls, doc: null, pos: @P, meta: [], params: [], isExtern: false, kind: TypeDefKind.TDClass(superTp, [], false, false, false), fields: ['
			+ '{name: fieldName, doc: null, access: [ Access.APublic], kind: FieldType.FVar(t, '
			+ constant("CInt(Std.string(n), null)")
			+ "), pos: @P, meta: []},"
			+
			'{name: fn, doc: null, access: [ Access.AStatic], kind: FieldType.FFun({args: [{name: "v", opt: false, type: t, value: null, meta: null}], ret: r, expr: {expr: ExprDef.EBlock([{expr: ExprDef.EBlock(es), pos: @P}]), pos: @P}, params: []}), pos: @P, meta: []}]}');
		expect("macro class parameterized type-path splices",
			"macro class C extends $tp<Int> implements $iface<String> { var x:$tp<Int>; var ext:{ > $tp<Int>, a:Int }; }",
			'{pack: [], name: "C", doc: null, pos: @P, meta: [], params: [], isExtern: false, kind: TypeDefKind.TDClass({pack: tp.pack, name: tp.name, sub: tp.sub, params: [ TypeParam.TPType('
			+ path("Int")
			+ ")]}, [{pack: iface.pack, name: iface.name, sub: iface.sub, params: [ TypeParam.TPType("
			+ path("String")
			+ ")]}], false, false, false), fields: ["
			+
			'{name: "x", doc: null, access: [], kind: FieldType.FVar( ComplexType.TPath({pack: tp.pack, name: tp.name, sub: tp.sub, params: [ TypeParam.TPType('
			+ path("Int")
			+ ")]}), null), pos: @P, meta: []},"
			+
			'{name: "ext", doc: null, access: [], kind: FieldType.FVar( ComplexType.TExtend([{pack: tp.pack, name: tp.name, sub: tp.sub, params: [ TypeParam.TPType('
			+ path("Int")
			+ ')]}], [{name: "a", doc: null, access: [], kind: FieldType.FVar('
			+ path("Int")
			+ ", null), pos: @P, meta: []}]), null), pos: @P, meta: []}]}");
		// Empty `default:` inside a quoted class method must not crash position normalization.
		expect("macro class switch empty default", "macro class C { function f(x:Int) { switch (x) { case 1: 2; default: } } }",
			'{pack: [], name: "C", doc: null, pos: @P, meta: [], params: [], isExtern: false, kind: TypeDefKind.TDClass(null, [], false, false, false), fields: ['
			+ '{name: "f", doc: null, access: [], kind: FieldType.FFun({args: [{name: "x", opt: false, type: '
			+ path("Int")
			+ ', value: null, meta: null}], ret: null, expr: {expr: ExprDef.EBlock([{expr: ExprDef.ESwitch({expr: ExprDef.EParenthesis('
			+ constant('CIdent("x")')
			+ "), pos: @P}, [{values: ["
			+ constant('CInt("1", null)')
			+ "], guard: null, expr: {expr: ExprDef.EBlock(["
			+ constant('CInt("2", null)')
			+ "]), pos: @P}}], null), pos: @P}]), pos: @P}, params: []}), pos: @P, meta: []}]}");
		// Every nested ComplexType, Function, Catch, ENew, EVars, and MetadataEntry inside a quoted class body normalizes to the quote anchor.
		assertAllPositionRecordsAtAnchor("macro class body complex types",
			lower("macro class PosCheck { function f<T:{a:Int}>(x:{b:String}):{c:Bool} { var v:{d:Int, ?e:String} = null; var ext:{ > Base, k:Int } = null; var c = (v : {d:Int}); var d = cast(v, (Int -> {d:Int})); var ok = (v is Array<{d:Int}>); var obj = new Box<{d:Int}>(); try v catch (err:{d:Int}) v; return function<U:{m:Int}>(p:{n:String}):{c:Bool} return null; } }"),
			ANCHOR.getIndex());
		// Upstream Haxe 4.3.7 parity: `macro final` declares a final local, `macro abstract` is an identifier expression,
		// and leading `extern`/`final`/`abstract` class modifiers after `macro` are rejected.
		expect("macro final var", "macro final x = 1",
			'{expr: ExprDef.EVars([{name: "x", namePos: '
			+ position(12)
			+ ", type: null, expr: "
			+ constantAt('CInt("1", null)', 16, 17)
			+ ", isFinal: true, isStatic: false, meta: []}]), pos: "
			+ rangePos(6, 17)
			+ "}");
		expect("macro abstract expr", "macro abstract + 1",
			"{expr: ExprDef.EBinop( Binop.OpAdd, "
			+ constantAt('CIdent("abstract")', 6, 14)
			+ ", "
			+ constantAt('CInt("1", null)', 17, 18)
			+ "), pos: "
			+ rangePos(6, 18)
			+ "}");
		expectCompleteParseFailure("macro extern class", "macro extern class Foo {}");
		expectCompleteParseFailure("macro final class", "macro final class Foo {}");
		expectCompleteParseFailure("macro abstract class", "macro abstract class Foo {}");
		// Unbraced method bodies require `;` unless the body itself ended with `}`.
		expectFailure("macro class unbraced method missing semicolon before field", "macro class C { function f() return 1 var x = 2; }", "';'");
		expectFailure("macro class unbraced method missing semicolon before rbrace", "macro class C { function f() return 1 }", "';'");
		lower("macro class C { function f() return { 1; } var x = 2; }");
		// Authored mode propagates into `MacroClassQuotation` so regex literals and single-quoted interpolated strings stay authored.
		final authoredClassExpr = switch HxParser.parseCompleteExprText("macro class C { var r = ~/foo\\/bar/g; var s = 'hi $x'; }", true, false, FILE) {
			case EMacroExpr(inner, wrappers): MacroReificationLowering.lowerExpression(inner, wrappers, FILE, ANCHOR, probe, false);
			case other: throw "expected authored macro class quote, got " + Std.string(other);
		};
		final authoredClassWanted = TypedBodyFingerprint.exactExpression(rootPaths(HxParser.parseExprText(expand('{pack: [], name: "C", doc: null, pos: @P, meta: [], params: [], isExtern: false, kind: TypeDefKind.TDClass(null, [], false, false, false), fields: ['
			+ '{name: "r", doc: null, access: [], kind: FieldType.FVar(null, '
			+ constant('CRegexp("foo/bar", "g")')
			+ "), pos: @P, meta: []},"
			+ '{name: "s", doc: null, access: [], kind: FieldType.FVar(null, '
			+ constant('CString("hi $$x", StringLiteralKind.SingleQuotes)')
			+ "), pos: @P, meta: []}]}"))));
		if (TypedBodyFingerprint.exactExpression(authoredClassExpr) != authoredClassWanted)
			throw "authored macro class lowering mismatch:\n  lowered:  " + TypedBodyFingerprint.exactExpression(authoredClassExpr) + "\n  expected: "
				+ authoredClassWanted;
		expectFailure("macro class duplicate extends", "macro class A extends B extends C {}", "cannot extend more than one superclass");
		// Helper-backed `$v{}` inside a quoted class body enforces the same macro-context boundary.
		expect("macro class value nullable and array (macro)", "macro class C { var a = $v{maybe}; var b = $v{words}; }",
			'{pack: [], name: "C", doc: null, pos: @P, meta: [], params: [], isExtern: false, kind: TypeDefKind.TDClass(null, [], false, false, false), fields: [' +
			'{name: "a", doc: null, access: [], kind: FieldType.FVar(null, hxhxmacrohost.MacroReificationValues.nullableInt(maybe, @P)), pos: @P, meta: []},' +
			'{name: "b", doc: null, access: [], kind: FieldType.FVar(null, hxhxmacrohost.MacroReificationValues.strings(words, @P)), pos: @P, meta: []}]}',
			true);
		expectFailure("macro class value nullable outside macro context", "macro class C { var a = $v{maybe}; }",
			"Class<haxe.macro.Context> has no field makeExpr", false, "hxhxmacrohost.MacroReificationValues");
		expectFailure("macro class value array outside macro context", "macro class C { function f() return $v{words}; }",
			"Class<haxe.macro.Context> has no field makeExpr", false, "hxhxmacrohost.MacroReificationValues");

		// Path splice (`$p{parts}`) lowers to a self-contained target-neutral loop matching
		// `haxe.macro.MacroStringTools.toFieldExpr(parts, pos)` without pulling macro-only stdlib
		// helpers into non-macro builds; multiple splices in one quote get distinct temp suffixes.
		expectExpr("path splice", "macro $p{parts}", expectedPathSplice("parts", rangePos(6, 15)));
		expectExpr("path splice field", "macro $p{parts}.foo", HxExpr.EAnon(["expr", "pos"], [
			HxExpr.ECall(rootPaths(HxParser.parseExprText(expand(" ExprDef.EField"))), [
				expectedPathSplice("parts", rangePos(6, 15)),
				HxExpr.EString("foo"),
				rootPaths(HxParser.parseExprText(expand(" EFieldKind.Normal")))
			]),
			rootPaths(HxParser.parseExprText(expand(rangePos(6, 19))))
		]));
		expectExpr("path splice positioned", "macro @:pos(p) $p{parts}", expectedPathSplice("parts", "p"));
		expectExpr("path splice multiple", "macro [$p{parts}, $p{other}]", HxExpr.EAnon(["expr", "pos"], [
			HxExpr.ECall(rootPaths(HxParser.parseExprText(expand(" ExprDef.EArrayDecl"))), [
				HxExpr.EArrayDecl([
					expectedPathSplice("parts", rangePos(7, 16)),
					expectedPathSplice("other", rangePos(18, 27), "_1")
				])
			]),
			rootPaths(HxParser.parseExprText(expand(rangePos(6, 28))))
		]));

		// Explicit failures.
		// Expression metadata keeps its written name, colon or not (haxe_ocaml-1d2zn).
		expect("expression metadata", "macro @:keep 1",
			'{expr: ExprDef.EMeta({name: ":keep", params: [], pos: '
			+ rangePos(6, 14)
			+ "}, "
			+ constantAt('CInt("1", null)', 13, 14)
			+ "), pos: "
			+ rangePos(6, 14)
			+ "}");
		expect("colon-less metadata", "macro @probe(1) x",
			'{expr: ExprDef.EMeta({name: "probe", params: ['
			+ constantAt('CInt("1", null)', 6, 17)
			+ "], pos: "
			+ rangePos(6, 17)
			+ "}, "
			+ constantAt('CIdent("x")', 16, 17)
			+ "), pos: "
			+ rangePos(6, 17)
			+ "}");
		expectFailure("value of a structure", "macro $v{obj}", "this payload has type {a:Int}");
		expectFailure("value of unknown type", "macro $v{mystery}", "requires a payload whose type is known");
		// Quoted comprehensions and switches (including extractor patterns) export to upstream's public forms (haxe_ocaml-9sj5p.5.5).
		final p7 = position(7);
		final p21 = position(21);
		final p37 = position(37);
		expect("for comprehension", "macro [for (x in xs) x * 2]",
			'{expr: ExprDef.EArrayDecl([{expr: ExprDef.EFor({expr: ExprDef.EBinop( Binop.OpIn, {expr: ExprDef.EConst( Constant.CIdent("x")), pos: '
			+ p7
			+ "}, "
			+ constantAt('CIdent("xs")', 17, 19)
			+ "), pos: "
			+ p7
			+ "}, {expr: ExprDef.EBinop( Binop.OpMult, "
			+ constantAt('CIdent("x")', 21, 22)
			+ ", "
			+ constantAt('CInt("2", null)', 25, 26)
			+ "), pos: "
			+ rangePos(21, 26)
			+ "}), pos: "
			+ p7
			+ "}]), pos: "
			+ rangePos(6, 27)
			+ "}");
		expect("guarded comprehension", "macro [for (x in xs) if (x > 0) x * 2]",
			'{expr: ExprDef.EArrayDecl([{expr: ExprDef.EFor({expr: ExprDef.EBinop( Binop.OpIn, {expr: ExprDef.EConst( Constant.CIdent("x")), pos: '
			+ p7
			+ "}, "
			+ constantAt('CIdent("xs")', 17, 19)
			+ "), pos: "
			+ p7
			+ "}, {expr: ExprDef.EIf({expr: ExprDef.EBinop( Binop.OpGt, "
			+ constantAt('CIdent("x")', 25, 26)
			+ ", "
			+ constantAt('CInt("0", null)', 29, 30)
			+ "), pos: "
			+ rangePos(25, 30)
			+ "}, {expr: ExprDef.EBinop( Binop.OpMult, "
			+ constantAt('CIdent("x")', 32, 33)
			+ ", "
			+ constantAt('CInt("2", null)', 36, 37)
			+ "), pos: "
			+ rangePos(32, 37)
			+ "}, null), pos: "
			+ p21
			+ "}), pos: "
			+ p7
			+ "}]), pos: "
			+ rangePos(6, 38)
			+ "}");
		expect("while comprehension", "macro [while (c) next()]",
			"{expr: ExprDef.EArrayDecl([{expr: ExprDef.EWhile("
			+ constantAt('CIdent("c")', 14, 15)
			+ ", {expr: ExprDef.ECall("
			+ constantAt('CIdent("next")', 17, 21)
			+ ", []), pos: "
			+ rangePos(17, 23)
			+ "}, true), pos: "
			+ p7
			+ "}]), pos: "
			+ rangePos(6, 24)
			+ "}");
		lower("macro switch x { case 1: 2; case 3, 4: case _ if (y): 5; default: 6; }");
		expect("switch extractor", "macro switch x { case _.length => 0: 1; }",
			"{expr: ExprDef.ESwitch("
			+ constantAt('CIdent("x")', 13, 14)
			+ ', [{values: [{expr: ExprDef.EBinop( Binop.OpArrow, {expr: ExprDef.EField({expr: ExprDef.EConst( Constant.CIdent("_")), pos: '
			+ p37
			+ '}, "length", EFieldKind.Normal), pos: '
			+ p37
			+ '}, {expr: ExprDef.EConst( Constant.CInt("0", null)), pos: '
			+ p37
			+ '}), pos: '
			+ p37
			+ '}], guard: null, expr: {expr: ExprDef.EBlock(['
			+ constantAt('CInt("1", null)', 37, 38)
			+ ']), pos: '
			+ p37
			+ '}}], null), pos: '
			+ rangePos(6, 41)
			+ "}");
		// Splices inside switch extractors lower cleanly, and parenthesized extractors inherit the arm position (not slice offset 0).
		final p35 = position(35);
		final p38 = position(38);
		expect("switch extractor $v splice", "macro switch x { case f($v{n}) => 0: 1; }",
			"{expr: ExprDef.ESwitch("
			+ constantAt('CIdent("x")', 13, 14)
			+ ', [{values: [{expr: ExprDef.EBinop( Binop.OpArrow, {expr: ExprDef.ECall({expr: ExprDef.EConst( Constant.CIdent("f")), pos: '
			+ p37
			+ '}, [{expr: ExprDef.EConst( Constant.CInt(Std.string(n), null)), pos: '
			+ p37
			+ '}]), pos: '
			+ p37
			+ '}, {expr: ExprDef.EConst( Constant.CInt("0", null)), pos: '
			+ p37
			+ '}), pos: '
			+ p37
			+ '}], guard: null, expr: {expr: ExprDef.EBlock(['
			+ constantAt('CInt("1", null)', 37, 38)
			+ ']), pos: '
			+ p37
			+ '}}], null), pos: '
			+ rangePos(6, 41)
			+ "}");
		expect("switch extractor $e splice", "macro switch x { case $e{fn}(_) => 0: 1; }",
			"{expr: ExprDef.ESwitch("
			+ constantAt('CIdent("x")', 13, 14)
			+ ', [{values: [{expr: ExprDef.EBinop( Binop.OpArrow, {expr: ExprDef.ECall(fn, [{expr: ExprDef.EConst( Constant.CIdent("_")), pos: '
			+ p38
			+ '}]), pos: '
			+ p38
			+ '}, {expr: ExprDef.EConst( Constant.CInt("0", null)), pos: '
			+ p38
			+ '}), pos: '
			+ p38
			+ '}], guard: null, expr: {expr: ExprDef.EBlock(['
			+ constantAt('CInt("1", null)', 38, 39)
			+ ']), pos: '
			+ p38
			+ '}}], null), pos: '
			+ rangePos(6, 42)
			+ "}");
		expect("switch extractor bare $ splice", "macro switch x { case $fn(_) => 0: 1; }",
			"{expr: ExprDef.ESwitch("
			+ constantAt('CIdent("x")', 13, 14)
			+ ', [{values: [{expr: ExprDef.EBinop( Binop.OpArrow, {expr: ExprDef.ECall(fn, [{expr: ExprDef.EConst( Constant.CIdent("_")), pos: '
			+ p35
			+ '}]), pos: '
			+ p35
			+ '}, {expr: ExprDef.EConst( Constant.CInt("0", null)), pos: '
			+ p35
			+ '}), pos: '
			+ p35
			+ '}], guard: null, expr: {expr: ExprDef.EBlock(['
			+ constantAt('CInt("1", null)', 35, 36)
			+ ']), pos: '
			+ p35
			+ '}}], null), pos: '
			+ rangePos(6, 39)
			+ "}");
		expect("switch extractor parenthesized normalized pos", "macro switch x { case (f(_)) => 0: 1; }",
			"{expr: ExprDef.ESwitch("
			+ constantAt('CIdent("x")', 13, 14)
			+
			', [{values: [{expr: ExprDef.EBinop( Binop.OpArrow, {expr: ExprDef.EParenthesis({expr: ExprDef.ECall({expr: ExprDef.EConst( Constant.CIdent("f")), pos: '
			+ p35
			+ '}, [{expr: ExprDef.EConst( Constant.CIdent("_")), pos: '
			+ p35
			+ '}]), pos: '
			+ p35
			+ '}), pos: '
			+ p35
			+ '}, {expr: ExprDef.EConst( Constant.CInt("0", null)), pos: '
			+ p35
			+ '}), pos: '
			+ p35
			+ '}], guard: null, expr: {expr: ExprDef.EBlock(['
			+ constantAt('CInt("1", null)', 35, 36)
			+ ']), pos: '
			+ p35
			+ '}}], null), pos: '
			+ rangePos(6, 39)
			+ "}");
		expect("switch extractor check-type normalized pos", "macro switch x { case (_ : Int) => 0: 1; }",
			"{expr: ExprDef.ESwitch("
			+ constantAt('CIdent("x")', 13, 14)
			+
			', [{values: [{expr: ExprDef.EBinop( Binop.OpArrow, {expr: ExprDef.EParenthesis({expr: ExprDef.ECheckType({expr: ExprDef.EConst( Constant.CIdent("_")), pos: '
			+ p38
			+ '}, '
			+ path("Int")
			+ '), pos: '
			+ p38
			+ '}), pos: '
			+ p38
			+ '}, {expr: ExprDef.EConst( Constant.CInt("0", null)), pos: '
			+ p38
			+ '}), pos: '
			+ p38
			+ '}], guard: null, expr: {expr: ExprDef.EBlock(['
			+ constantAt('CInt("1", null)', 38, 39)
			+ ']), pos: '
			+ p38
			+ '}}], null), pos: '
			+ rangePos(6, 42)
			+ "}");

		typedRoots();
		typedVarNameSplices();
		Sys.println("M14_MACRO_REIFICATION_LOWERING:PASS");
	}
}
