import haxe.macro.Expr;
import hxhxmacrohost.MacroSyntaxWire;

/**
	A project macro receives authored syntax as `haxe.macro.Expr` and its result becomes parser
	syntax again. This test proves that round trip without running a macro:

	1. parse a real fixture call and export its argument (`MacroSyntaxExport`),
	2. send it through the plugin payload (`MacroSyntaxWire`) in both directions,
	3. import the identity result (`MacroSyntaxImport`),
	4. compare the imported syntax with the parsed argument using the parser's exact body
	   fingerprint, which covers every node, written annotation, and position.

	Fixtures: the nested-return function of `test/fixtures/project-macro-identity` and the loop of
	`test/fixtures/expression_macro_while`. It also checks the public shape the identity macro
	inspects, the documented position contract, and explicit rejection of unsupported shapes and
	malformed payloads.
**/
class M14MacroSyntaxRoundTripTest {
	static function require(value:Bool, message:String):Void {
		if (!value)
			throw message;
	}

	static function failureOf(action:Void->Void):String {
		try {
			action();
		} catch (error:String) {
			return error;
		}
		return "";
	}

	static function requireFailure(label:String, prefix:String, fragment:String, action:Void->Void):Void {
		final message = failureOf(action);
		require(StringTools.startsWith(message, prefix) && message.indexOf(fragment) >= 0,
			label
			+ ": expected a failure starting with `"
			+ prefix
			+ "` and containing `"
			+ fragment
			+ "`, got `"
			+ message
			+ "`");
	}

	static function ensureTmpDirectory():Void {
		try {
			sys.FileSystem.createDirectory(".tmp");
		} catch (error:haxe.Exception) {
			if (!sys.FileSystem.exists(".tmp") || !sys.FileSystem.isDirectory(".tmp"))
				throw error;
		}
	}

	static function parse(file:String):HxModuleDecl
		return ParserStage.parse(sys.io.File.getContent(file), file).getDecl();

	/** The single argument of the first call to `owner.method` in the main class's `main`. */
	static function macroArgument(file:String, owner:String, method:String):HxExpr {
		final found = new Array<HxExpr>();
		function visit(expression:Null<HxExpr>):Void {
			switch expression {
				case ECall(EField(EIdent(name), field), arguments) if (name == owner && field == method):
					found.push(arguments[0]);
				case ECall(callee, arguments):
					visit(callee);
					for (argument in arguments)
						visit(argument);
				case _:
			}
		}
		for (functionDecl in HxClassDecl.getFunctions(HxModuleDecl.getMainClass(parse(file))))
			for (statement in HxFunctionDecl.getBody(functionDecl))
				switch statement {
					case SVar(_, _, initializer, _, _):
						visit(initializer);
					case SExpr(expression, _):
						visit(expression);
					case _:
				}
		require(found.length == 1, file + ": expected one " + owner + "." + method + " call");
		return found[0];
	}

	/** Export, transport, decode, re-encode, and import one argument; return the imported syntax. */
	static function roundTrip(file:String, argument:HxExpr):{exported:Expr, imported:HxExpr} {
		final positions = new MacroSyntaxPositions(file);
		final exported = new MacroSyntaxExport(positions).argument(argument, 0);
		final payload = MacroSyntaxWire.encodeArguments([exported]);
		final decoded = MacroSyntaxWire.decodeArguments(payload);
		require(decoded.length == 1, file + ": payload changed the argument count");
		require(MacroSyntaxWire.encodeArguments(decoded) == payload, file + ": payload is not stable across a decode");
		final response = MacroSyntaxWire.encodeResult(decoded[0]);
		require(!MacroSyntaxWire.isFailure(response), file + ": a result payload was read as a failure");
		final returned = MacroSyntaxWire.decodeResult(response);
		final imported = new MacroSyntaxImport(positions).result(returned);
		require(TypedBodyFingerprint.exactExpression(imported) == TypedBodyFingerprint.exactExpression(argument),
			file
			+ ": identity round trip changed the syntax:\n  before "
			+ TypedBodyFingerprint.exactExpression(argument)
			+ "\n  after  "
			+ TypedBodyFingerprint.exactExpression(imported));
		return {exported: exported, imported: imported};
	}

	static function block(value:Null<Expr>):Array<Expr> {
		return switch value == null ? null : value.expr {
			case EBlock(entries): entries;
			case _: throw "expected a block";
		};
	}

	static function identityShape():Void {
		final file = "test/fixtures/project-macro-identity/src/Main.hx";
		final argument = macroArgument(file, "Identity", "preserve");
		final start = switch argument {
			case ESourceFunction(_, _, _, position): position.getIndex();
			case _: throw "identity fixture argument is not a source function";
		};
		final exported = roundTrip(file, argument).exported;
		require(exported.pos.file == file && exported.pos.min == start && exported.pos.max == start,
			"function position is not the zero-width start in the call file: "
			+ exported.pos.file
			+ " "
			+ exported.pos.min
			+ "-"
			+ exported.pos.max);
		switch exported.expr {
			case EFunction(FAnonymous, f):
				require(f.args.length == 1 && f.args[0].name == "label" && f.args[0].opt == false, "parameter changed");
				switch [f.args[0].type, f.ret] {
					case [
						TPath({pack: [], name: "String", params: []}),
						TPath({pack: [], name: "String", params: []})
					]:
					case _: throw "written signature changed";
				}
				final body = block(f.expr);
				require(body.length == 3, "function body statements changed");
				final group = block(body[0]);
				require(group.length == 2, "nested group lost its statements");
				switch group[0].expr {
					case EIf(_, {expr: EBlock([{expr: EReturn({expr: EConst(CIdent("label"))})}])}, null):
					case _: throw "guarded return changed";
				}
				switch body[2].expr {
					case EReturn({expr: EConst(CString("unreachable", DoubleQuotes))}):
					case _: throw "final return changed";
				}
				// The body group owns a later start; an identifier inside reuses its enclosing group's start.
				require(body[0].pos.min > start, "nested group did not keep its own start");
			case _:
				throw "identity argument is not an anonymous function";
		}
	}

	static function whileShape():Void {
		final file = "test/fixtures/expression_macro_while/Main.hx";
		final exported = roundTrip(file, macroArgument(file, "SyntaxArguments", "inspect")).exported;
		switch exported.expr {
			case EWhile({expr: EConst(CIdent("unresolvedCondition"))}, {
				expr: EBlock([
					{expr: ECall({expr: EConst(CIdent("unresolvedTick"))}, [{expr: EConst(CIdent("unresolvedCondition"))}])}
				])
			}, true):
			case _:
				throw "loop argument changed";
		}
	}

	/** A generated module can pass syntax from another file to a later macro call. */
	static function definedArgumentPosition():Void {
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions("Generator.hx"));
		final outer:Position = {file: "Input.hx", min: 42, max: 49};
		final inner:Position = {file: "Input.hx", min: 43, max: 48};
		final argument = importer.result({expr: EParenthesis({expr: EConst(CIdent("value")), pos: inner}), pos: outer});
		final positions = new MacroSyntaxPositions("<defined>/Generated.hx");
		final exporter = new MacroSyntaxExport(positions);
		final exported = exporter.argument(argument, 0);
		require(exported.pos.file == outer.file && exported.pos.min == outer.min && exported.pos.max == outer.max,
			"generated argument lost the parentheses' source range: " + Std.string(exported.pos));
		switch exported.expr {
			case EParenthesis(value):
				require(value.pos.file == inner.file && value.pos.min == inner.min && value.pos.max == inner.max, "inner argument range changed");
			case _:
				throw "generated argument lost its parentheses";
		}
		final second:Position = {file: "Other.hx", min: outer.min, max: outer.max};
		final block = exporter.argument(importer.result({expr: EBlock([]), pos: second}), 1);
		final returned = new MacroSyntaxImport(positions).result(block);
		final again = new MacroSyntaxExport(new MacroSyntaxPositions("Caller.hx")).argument(returned, 0);
		require(again.pos.file == second.file && again.pos.min == second.min && again.pos.max == second.max,
			"equal offsets in a different source file restored the first argument's position");
		final unknown:Position = {file: "?", min: -1, max: -1};
		requireFailure("unpositioned generated block", "macro syntax export:", "no recorded source position",
			() -> exporter.argument(importer.result({expr: EBlock([]), pos: unknown}), 2));
	}

	static function positionsAndRejections():Void {
		definedArgumentPosition();
		final positions = new MacroSyntaxPositions("Main.hx");
		requireFailure("argument without a position", "macro syntax export:", "no recorded source position",
			() -> new MacroSyntaxExport(positions).argument(EIdent("value"), 0));
		requireFailure("lowered sequence", "macro syntax export:", "source brace grouping",
			() -> new MacroSyntaxExport(positions).argument(ESourceGroup([EDiscardThen(EInt(1), EInt(2))], new HxPos(4, 1, 5)), 0));
		final callPositions = new MacroSyntaxPositions("Main.hx");
		final anchor = new HxPos(7, 1, 8);
		new MacroSyntaxExport(callPositions).argument(ESourceGroup([], anchor), 0);
		final importer = new MacroSyntaxImport(callPositions);
		final created:Position = {file: "Other.hx", min: 3, max: 9};
		switch importer.result({expr: EBreak, pos: created}) {
			case EBreak(position):
				require(position == anchor, "a position the call did not export did not fall back to the argument start");
			case _:
				throw "break changed";
		}
		// Switches import (haxe_ocaml-ujjik); a case pattern with no parser form still fails.
		requireFailure("switch pattern", "macro syntax import:", "case pattern", () -> importer.result({
			expr: ESwitch({expr: EConst(CIdent("x")), pos: created}, [
				{
					values: [
						{expr: EBinop(OpAdd, {expr: EConst(CIdent("a")), pos: created}, {expr: EConst(CIdent("b")), pos: created}), pos: created}
					],
					guard: null,
					expr: null
				}
			], null),
			pos: created
		}));
		// Expression metadata with arguments now imports into `__hxhx_expr_meta`; `@:privateAccess`
		// still rejects arguments fail-closed.
		switch importer.result({
			expr: EMeta({name: ":keep", params: [{expr: EConst(CInt("1")), pos: created}], pos: created}, {expr: EConst(CIdent("x")), pos: created}),
			pos: created
		}) {
			case ECall(EIdent("__hxhx_expr_meta"), [EString(":keep"), EString("1"), EIdent("x")]):
			case other:
				throw "expression metadata with arguments changed: " + Std.string(other);
		}
		requireFailure("privateAccess with arguments", "macro syntax import:", "@:privateAccess", () -> importer.result({
			expr: EMeta({name: ":privateAccess", params: [{expr: EConst(CInt("1")), pos: created}], pos: created}, {expr: EConst(CIdent("x")), pos: created}),
			pos: created
		}));
		final ident = (name:String) -> ({expr: EConst(CIdent(name)), pos: created} : Expr);
		final keyValueLoop:Expr = {
			expr: EFor({expr: EBinop(OpArrow, ident("k"), {expr: EBinop(OpIn, ident("v"), ident("m")), pos: created}), pos: created}, ident("k")),
			pos: created
		};
		switch importer.result(keyValueLoop) {
			case ESourceFor(KeyValue("k", "v"), EIdent("m"), EIdent("k"), _):
			case _:
				throw "key/value loop binding changed";
		}
		switch importer.result({
			expr: EFunction(FArrow, {
				args: [
					{name: "items", type: TPath({pack: ["haxe"], name: "Rest", params: [TPType(TPath({pack: [], name: "Int"}))]})}
				],
				expr: ident("items")
			}),
			pos: created
		}) {
			case ESourceFunction(facts, _, _, _):
				final parameter = facts.getSignature().getParameters()[0];
				require(parameter.isRest && parameter.typeHint == "Int", "rest parameter changed");
			case _:
				throw "arrow function changed";
		}
		// The compiler's rooted spelling (`HxRootedPath`) cannot come back from a macro result.
		requireFailure("rooted identifier", "macro syntax import:", "`::Std` is not a valid identifier", () -> importer.result(ident("::Std")));
		requireFailure("rooted type path", "macro syntax import:", "`::haxe` is not a valid identifier", () -> importer.result({
			expr: ECheckType(ident("x"), TPath({pack: ["::haxe", "ds"], name: "StringMap", params: []})),
			pos: created
		}));
		switch importer.result({expr: EConst(CIdent("Color")), pos: created}) {
			case EEnumValue("Color"):
			case _:
				throw "a standalone upper-case identifier is not an enum value as in the parser";
		}
		switch importer.result({expr: EField({expr: EConst(CIdent("Owner")), pos: created}, "field"), pos: created}) {
			case EField(EIdent("Owner"), "field"):
			case _:
				throw "a field owner became an enum value";
		}
		require(MacroSyntaxImport.typeText(TFunction([TPath({pack: [], name: "Int"}), TPath({pack: [], name: "String"})],
			TPath({pack: [], name: "Void"}))) == "(Int,String)->Void",
			"function type text changed");
		require(MacroSyntaxImport.typeText(TPath({
			pack: ["haxe", "ds"],
			name: "StringMap",
			params: [
				TPType(TPath({
					pack: [],
					name: "Int"
				}))
			]
		})) == "haxe.ds.StringMap<Int>", "type path text changed");
	}

	static function wireCoverage():Void {
		final p:Position = {file: "Cover.hx", min: 1, max: 2};
		function e(definition:ExprDef):Expr
			return {expr: definition, pos: p};
		// Every expression slot gets its own leaf, so a reader that reads two same-kind fields in
		// a different order than the writer changes the decoded tree and fails the checks below.
		var leaves = 0;
		function leaf():Expr
			return e(EConst(CIdent("l" + leaves++)));
		function id(name:String):Expr
			return e(EConst(CIdent(name)));
		final type = TPath({
			pack: ["haxe"],
			name: "Rest",
			params: [
				TPType(TAnonymous([
					{
						name: "a",
						doc: "doc",
						access: [APublic, AFinal],
						kind: FProp("get", "never", TOptional(TNamed("n", TParent(TIntersection([]))))),
						pos: p,
						meta: [
							{
								name: ":optional",
								params: null,
								pos: p
							}
						]
					}
				]))
			],
			sub: "Sub"
		});
		final everything = e(EBlock([
			e(EConst(CInt("1", null))),
			e(EConst(CFloat("1.5", "f64"))),
			e(EConst(CString("s", SingleQuotes))),
			e(EConst(CRegexp("a+", "g"))),
			e(EArray(id("array"), id("index"))),
			e(EBinop(OpAssignOp(OpNullCoal), id("left"), id("right"))),
			e(EField(leaf(), "f", Safe)),
			e(EParenthesis(leaf())),
			e(EObjectDecl([
				{
					field: "q",
					expr: leaf(),
					quotes: Quoted
				}
			])),
			e(EArrayDecl([leaf()])),
			e(ECall(id("callee"), [id("first"), id("second")])),
			e(ENew({pack: [], name: "T"}, [leaf()])),
			e(EUnop(OpSpread, false, leaf())),
			e(EVars([
				{
					name: "v",
					type: type,
					expr: null,
					isFinal: true,
					meta: [],
					namePos: p
				}
			])),
			e(EFunction(FNamed("f", true),
				{
					args: [
						{
							name: "a",
							opt: true,
							type: null,
							value: leaf(),
							meta: null
						}
					],
					ret: TFunction([], TExtend([{pack: [], name: "B"}], [])),
					expr: leaf(),
					params: [
						{
							name: "T",
							constraints: [type],
							params: [],
							meta: null,
							defaultType: null
						}
					]
				})),
			e(EFor(id("iterator"), id("loopBody"))),
			e(EIf(id("condition"), id("then"), null)),
			e(EWhile(id("whileCondition"), id("whileBody"), false)),
			e(ESwitch(leaf(), [
				{
					values: [leaf()],
					guard: leaf(),
					expr: null
				}
			],
				leaf())),
			e(ETry(leaf(), [{name: "c", type: null, expr: leaf()}])),
			e(EReturn(null)),
			e(EBreak),
			e(EContinue),
			e(EUntyped(leaf())),
			e(EThrow(leaf())),
			e(ECast(leaf(), null)),
			e(EDisplay(leaf(), DKPattern(true))),
			e(ETernary(id("test"), id("yes"), id("no"))),
			e(ECheckType(leaf(), TPath({
				pack: [],
				name: "T",
				params: [TPExpr(leaf())]
			}))),
			e(EMeta({name: "m", params: [leaf()], pos: p}, leaf())),
			e(EIs(leaf(), type))
		]));
		final payload = MacroSyntaxWire.encodeResult(everything);
		final decoded = MacroSyntaxWire.decodeResult(payload);
		require(MacroSyntaxWire.encodeResult(decoded) == payload, "full syntax payload is not stable across a decode");
		final entries = block(decoded);
		function name(value:Expr):String
			return switch value.expr {
				case EConst(CIdent(text)): text;
				case _: "<not an identifier>";
			};
		var checked = 0;
		for (entry in entries) {
			require(entry.pos.file == "Cover.hx" && entry.pos.min == 1 && entry.pos.max == 2, "decoded position fields changed");
			switch entry.expr {
				case EArray(array, index):
					require(name(array) == "array" && name(index) == "index", "EArray operands changed order");
					checked++;
				case EBinop(OpAssignOp(OpNullCoal), left, right):
					require(name(left) == "left" && name(right) == "right", "EBinop operands changed order");
					checked++;
				case ECall(callee, arguments):
					require(name(callee) == "callee" && arguments.length == 2 && name(arguments[0]) == "first" && name(arguments[1]) == "second",
						"ECall callee or arguments changed");
					checked++;
				case EFor(iterator, body):
					require(name(iterator) == "iterator" && name(body) == "loopBody", "EFor operands changed order");
					checked++;
				case EIf(condition, whenTrue, whenFalse):
					require(name(condition) == "condition" && name(whenTrue) == "then" && whenFalse == null, "EIf operands changed");
					checked++;
				case EWhile(condition, body, normal):
					require(name(condition) == "whileCondition" && name(body) == "whileBody" && !normal, "EWhile operands changed");
					checked++;
				case ETernary(test, yes, no):
					require(name(test) == "test" && name(yes) == "yes" && name(no) == "no", "ETernary operands changed order");
					checked++;
				case EFunction(FNamed("f", true), f):
					require(f.args.length == 1 && f.args[0].name == "a" && f.args[0].opt == true && f.params.length == 1 && f.params[0].name == "T",
						"function fields changed");
					checked++;
				case EVars([variable]):
					require(variable.name == "v" && variable.isFinal == true && variable.expr == null && variable.type != null, "variable fields changed");
					switch variable.type {
						case TPath(path):
							require(path.pack.join(".") == "haxe" && path.name == "Rest" && path.sub == "Sub" && path.params.length == 1,
								"type path fields changed");
						case _:
							throw "variable type changed";
					}
					checked++;
				case _:
			}
		}
		require(checked == 9, "decoded structure checks did not all run: " + checked);
		final failure = MacroSyntaxWire.encodeFailure("macro said no");
		require(MacroSyntaxWire.isFailure(failure)
			&& MacroSyntaxWire.decodeFailure(failure) == "macro said no", "failure payload changed");
		requireFailure("truncated", "macro syntax wire:", "truncated", () -> MacroSyntaxWire.decodeResult(payload.substr(0, payload.length - 3)));
		requireFailure("trailing", "macro syntax wire:", "trailing", () -> MacroSyntaxWire.decodeResult(payload + "_"));
		requireFailure("version", "macro syntax wire:", "version", () -> MacroSyntaxWire.decodeResult("hxhx-macro-syntax.v0\nR"));
		requireFailure("envelope", "macro syntax wire:", "envelope", () -> MacroSyntaxWire.decodeArguments(payload));
		requireFailure("constructor", "macro syntax wire:", "unknown expression constructor",
			() -> MacroSyntaxWire.decodeResult(MacroSyntaxWire.VERSION + "\nRS5:ENope"));
	}

	/**
		A macro may return an integer constant that does not fit Int. Upstream
		types `CInt("2147483648")` and `CInt("-2147483649")` as Float, keeps the
		32-bit bits of `CInt("0xFFFFFFFF")`, and rejects a wider hex constant.
		Import must classify them like the parser does (`HxIntegerLiteral`).
	**/
	static function integerConstantImport():Void {
		final file = "test/fixtures/project-macro-identity/src/Main.hx";
		final p:Position = {file: file, min: 0, max: 0};
		function imported(text:String):String
			return TypedBodyFingerprint.exactExpression(new MacroSyntaxImport(new MacroSyntaxPositions(file)).result({expr: EConst(CInt(text, null)), pos: p}));
		function expected(expression:HxExpr):String
			return TypedBodyFingerprint.exactExpression(expression);
		require(imported("2147483647") == expected(EInt(2147483647)), "the maximum Int must import as Int");
		require(imported("-2147483648") == expected(EInt(-2147483647 - 1)), "the minimum Int must import as one Int");
		require(imported("2147483648") == expected(EFloat(2147483648.0)), "an Int above the range must import as Float");
		require(imported("-2147483649") == expected(EFloat(-2147483649.0)), "an Int below the range must import as Float");
		require(imported("2_147_483_648") == expected(EFloat(2147483648.0)), "separators must not change the classification");
		require(imported("0xFFFFFFFF") == expected(EInt(-1)), "a 32-bit hex constant must keep its bits");
		// Upstream: CInt("-0x80000000") is -2147483648 and CInt("-0xFFFFFFFF") is 1.
		require(imported("-0x80000000") == expected(EInt(-2147483647 - 1)), "a negated minimum-Int hex constant must stay the minimum Int");
		require(imported("-0xFFFFFFFF") == expected(EInt(1)), "a negated hex constant must negate its 32-bit value");
		requireFailure("leading-zero wide hex", "", "invalid hexadecimal integer", () -> {
			imported("0x000000001");
		});
		requireFailure("wide hex", "", "invalid hexadecimal integer", () -> {
			imported("0x100000000");
		});
		requireFailure("non-digit", "", "is not a valid Int", () -> {
			imported("12abc");
		});
	}

	/**
		Structure types with method fields round-trip, as upstream's `tests/unit/src/unitstd/
		AnonFieldAccess.unit.hx` writes them (haxe_ocaml-lsk9z). Upstream reads a structure body as
		class fields (`src/syntax/grammar.mly`, lines 688-698 and 905-920 in Haxe 4.3.7): a method field
		is `FFun` with no body. The text is written to a file so positions have a line table.
	**/
	static function anonymousMethodFields():Void {
		final file = ".tmp/m14_anonymous_method_fields.hx";
		final code = [
			"(([1]:{function shift ():Null<Int>;}).shift() == 1)",
			"(([]:{function push (x:Int):Int;}).push(1) == 1)",
			"(([1,2]:{function filter (s:Int->Bool):Array<Int>;}).filter(function (x) return x == 1).length == 1)",
			"(([1]:{function map <T>(s:Int->T):Array<T>;}).map(function (x) return x+1)[0] == 2)",
			"(x:{var a:Int; final b:String; var ?c:Int; var d(get, set):Int;})",
			"(x:{public var a:Int; private function f(a:Int, ?b:String):Void;})",
			"(x:{function g<T:Iterable<Int>>(t:T):T; function k<A, B>(a:A, b:B):A;})",
			"(x:{a:Int, ?b:String})"
		];
		ensureTmpDirectory();
		for (text in code) {
			sys.io.File.saveContent(file, text);
			roundTrip(file, HxParser.parseExprText(text, file));
		}
		final p:Position = {file: file, min: 0, max: 0};
		requireFailure("structure method body", "", "has a body", () -> {
			new MacroSyntaxImport(new MacroSyntaxPositions(file)).result({
				expr: ECheckType({expr: EConst(CIdent("x")), pos: p}, TAnonymous([
					{
						name: "f",
						kind: FFun({args: [], ret: null, expr: {expr: EConst(CInt("1")), pos: p}}),
						pos: p
					}
				])),
				pos: p
			});
		});
	}

	/**
		Expression metadata keeps its written name in ordinary parsing, colon included
		(haxe_ocaml-1d2zn), as upstream's `EMeta` does, so both bare metadata and metadata with
		arguments round-trip with the exact parser fingerprint.
	**/
	static function expressionMetadata():Void {
		final file = ".tmp/m14_expression_metadata.hx";
		ensureTmpDirectory();
		for (text in [
			"(@myMeta x)",
			"(@:keep x)",
			"(@:keep @probe x)",
			"(@:privateAccess x)",
			"(@:nullSafety(Off) x)",
			"(@foo(\"a\") b)",
			"(@bar(\"1\", \"foo\") null)",
			"(@foo(\"a, b\") x)"
		]) {
			sys.io.File.saveContent(file, text);
			roundTrip(file, HxParser.parseExprText(text, file));
		}
		final colon = HxParser.parseExprText("@:keep x");
		final plain = HxParser.parseExprText("@keep x");
		require(Std.string(colon) != Std.string(plain), "ordinary parsing must keep the colon of `@:keep`: " + Std.string(colon));
		final p:Position = {file: file, min: 0, max: 0};
		requireFailure("privateAccess metadata arguments", "macro syntax import:", "@:privateAccess", () -> {
			new MacroSyntaxImport(new MacroSyntaxPositions(file)).result({
				expr: EMeta({name: ":privateAccess", params: [{expr: EConst(CIdent("Off")), pos: p}], pos: p}, {expr: EConst(CIdent("x")), pos: p}),
				pos: p
			});
		});
	}

	/**
		Inline markup literals in the shapes of upstream's `tests/unit/src/unitstd/InlineXml.unit.hx`
		(haxe_ocaml-i16a0). The parser keeps a literal as `@:markup` on its source text (Haxe 4.3.7
		`parser.ml` `handle_xml_literal`); the import must give back that exact parser form.
	**/
	static function markupLiterals():Void {
		final file = ".tmp/m14_markup_literals.hx";
		final code = [
			"(unit.HelperMacros.pipeMarkupLiteral(<xml></xml>) == \"<xml></xml>\")",
			"(unit.HelperMacros.pipeMarkupLiteral(<xml a=\" </xml>) == \"<xml a=\\\" </xml>\")",
			"(unit.HelperMacros.pipeMarkupLiteral(<xml>$count + <xml>$count</xml> = ${count*2}</xml>) == \"x\")",
			"(unit.HelperMacros.pipeMarkupLiteral({ <Xml></Xml><yml /> }) == \"<Xml></Xml><yml />\")",
			"(unit.HelperMacros.pipeMarkupLiteral(<>abc</>) == \"<>abc</>\")",
			"(unit.HelperMacros.pipeMarkupLiteral(<xml abc />) == \"<xml abc />\")",
			"(unit.HelperMacros.pipeMarkupLiteralUnprocessed(<$xml></$xml>) == \"<$xml></$xml>\")"
		];
		ensureTmpDirectory();
		for (text in code) {
			sys.io.File.saveContent(file, text);
			roundTrip(file, HxParser.parseExprText(text, file));
		}
		final p:Position = {file: file, min: 0, max: 0};
		final markup = (params:Array<Expr>, inner:Expr) -> new MacroSyntaxImport(new MacroSyntaxPositions(file)).result({
			expr: EMeta({name: ":markup", params: params, pos: p}, inner),
			pos: p
		});
		requireFailure("markup with arguments", "", "`@:markup` with arguments", () -> {
			markup([{expr: EConst(CInt("1")), pos: p}], {expr: EConst(CString("<a></a>", DoubleQuotes)), pos: p});
		});
		requireFailure("markup on a non-string", "", "`@:markup` on an expression that is not a string", () -> {
			markup([], {expr: EConst(CIdent("x")), pos: p});
		});
		switch new MacroSyntaxImport(new MacroSyntaxPositions(file)).result({
			expr: EMeta({name: ":other", params: [{expr: EConst(CInt("1")), pos: p}], pos: p}, {expr: EConst(CString("x", DoubleQuotes)), pos: p}),
			pos: p
		}) {
			case ECall(EIdent("__hxhx_expr_meta"), [EString(":other"), EString("1"), EString("x")]):
			case other:
				throw "other expression metadata with arguments changed: " + Std.string(other);
		}
	}

	/**
		Quoted comprehensions (`[for (...)]`, `[while (...)]`, legacy `EArrayComprehension`) and
		switch extractor patterns (`case _.length => 0:`) export to upstream's public macro tree
		and round-trip cleanly through `MacroSyntaxImport` (`haxe_ocaml-9sj5p.5.5`).
	**/
	static function comprehensionsAndExtractors():Void {
		final file = ".tmp/m14_comprehensions_extractors.hx";
		final cases = [
			"[for (x in xs) x * 2]",
			"[for (x in xs) if (x > 0) x * 2]",
			"[for (i in 0...3) for (j in 0...2) i + j]",
			"[for (k => v in m) k => v]",
			"[for (x in xs) (k => v)]",
			"[for (x in xs) ((k => v))]",
			"[while (c) next()]",
			"switch (x) { case _.length => 0: 1; case f(_) => A(v): v; default: 2; }",
			"switch (x) { case (a(_) => 1) | (b(_) => 2): 0; }",
			"switch (x) { case (_ + 1) * 2 => 0: 1; case -(a + b) => 0: 2; }",
			"switch (x) { case ~/a\\/b/i.match(_) => true: 1; }",
			"switch (x) { case (_ : Int) => 0: 1; case (f(_)) => 0: 2; }",
			"switch (x) { case x = f(_) => 2: x; case (a => b) => c: c; }"
		];
		ensureTmpDirectory();
		for (text in cases) {
			sys.io.File.saveContent(file, text);
			final parsed = HxParser.parseExprText(text, file);
			final wrapped = HxExpr.ESourceGroup([parsed], new HxPos(0, 1, 1));
			roundTrip(file, wrapped);
		}
		// Direct legacy `EArrayComprehension` export (guarded and unguarded).
		final pos:Position = {file: file, min: 0, max: 0};
		final syntheticRange = new HxSourceRange(file, 0, 1);
		final exporter = new MacroSyntaxExport(new MacroSyntaxPositions(file));
		final unguarded = exporter.quotation(EArrayComprehension("x", EIdent("xs", syntheticRange), null,
			EBinop("*", EIdent("x", syntheticRange), EInt(2, syntheticRange), syntheticRange)),
			pos);
		switch unguarded.expr {
			case EArrayDecl([
				{expr: EFor({expr: EBinop(OpIn, {expr: EConst(CIdent("x"))}, {expr: EConst(CIdent("xs"))})}, {expr: EBinop(OpMult, _, _)})}
			]):
			case _:
				throw "unguarded EArrayComprehension export mismatch: " + Std.string(unguarded.expr);
		}
		final guarded = exporter.quotation(EArrayComprehension("x", EIdent("xs", syntheticRange),
			EBinop(">", EIdent("x", syntheticRange), EInt(0, syntheticRange), syntheticRange), EIdent("x", syntheticRange)),
			pos);
		switch guarded.expr {
			case EArrayDecl([
				{
					expr: EFor({expr: EBinop(OpIn, {expr: EConst(CIdent("x"))}, {expr: EConst(CIdent("xs"))})},
						{expr: EIf({expr: EBinop(OpGt, _, _)}, {expr: EConst(CIdent("x"))}, null)})
				}
			]):
			case _:
				throw "guarded EArrayComprehension export mismatch: " + Std.string(guarded.expr);
		}
		// Synthetic macro-built extractor patterns without explicit EParenthesis must preserve precedence
		// and escape regex slashes on import so re-export recovers the exact tree.
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(file));
		inline function mk(def:ExprDef):Expr
			return {expr: def, pos: pos};
		function importSingleExtractor(patternExpr:Expr):HxSwitchPattern {
			final sw = mk(ESwitch(mk(EConst(CIdent("x"))), [{values: [patternExpr], guard: null, expr: mk(EConst(CInt("1", null)))}], null));
			return switch importer.result(sw) {
				case ESwitch(_, [pat], _, _): pat;
				case other: throw "expected ESwitch, got " + Std.string(other);
			};
		}
		require(Std.string(importSingleExtractor(mk(EBinop(OpArrow,
			mk(EBinop(OpMult, mk(EBinop(OpAdd, mk(EConst(CIdent("_"))), mk(EConst(CInt("1", null))))), mk(EConst(CInt("2", null))))),
			mk(EConst(CInt("0", null))))))) == Std.string(HxSwitchPattern.PExtractor("(_ + 1) * 2", PInt(0))),
			"extractorText must parenthesize low-precedence left binop operand");
		require(Std.string(importSingleExtractor(mk(EBinop(OpArrow,
			mk(EUnop(OpNeg, false, mk(EBinop(OpAdd, mk(EConst(CIdent("a"))), mk(EConst(CIdent("b"))))))),
			mk(EConst(CInt("0", null))))))) == Std.string(HxSwitchPattern.PExtractor("-(a + b)", PInt(0))),
			"extractorText must parenthesize binop inside prefix unop");
		require(Std.string(importSingleExtractor(mk(EBinop(OpArrow, mk(EBinop(OpArrow, mk(EConst(CIdent("a"))), mk(EConst(CIdent("b"))))),
			mk(EConst(CIdent("c"))))))) == Std.string(HxSwitchPattern.PExtractor("(a => b)", PBind("c"))),
			"extractorText must parenthesize left-nested OpArrow");
		require(Std.string(importSingleExtractor(mk(EBinop(OpArrow,
			mk(EBinop(OpArrow, mk(EBinop(OpArrow, mk(EConst(CIdent("a"))), mk(EConst(CIdent("b"))))), mk(EConst(CIdent("c"))))),
			mk(EConst(CIdent("d"))))))) == Std.string(HxSwitchPattern.PExtractor("((a => b) => c)", PBind("d"))),
			"extractorText must parenthesize deeply left-nested OpArrow");
		require(Std.string(importSingleExtractor(mk(EBinop(OpArrow, mk(EConst(CRegexp("a/b", "i"))),
			mk(EConst(CInt("0", null))))))) == Std.string(HxSwitchPattern.PExtractor("~/a\\/b/i", PInt(0))),
			"extractorText must escape '/' inside CRegexp");
		requireFailure("unrepresentable trailing backslash regex", "macro syntax import:", "unescaped backslash",
			() -> importSingleExtractor(mk(EBinop(OpArrow, mk(EConst(CRegexp("a\\", "i"))), mk(EConst(CInt("0", null)))))));
		// Block expressions inside switch extractors round-trip, keeping semicolons after unbraced control statements.
		require(Std.string(importSingleExtractor(mk(EBinop(OpArrow, mk(EParenthesis(mk(EBlock([
			mk(EWhile(mk(EConst(CIdent("cond"))), mk(EBlock([])), true)),
			mk(EBinop(OpAssign, mk(EConst(CIdent("v1"))), mk(EConst(CIdent("_")))))
		])))),
			mk(EConst(CIdent("v3"))))))) == Std.string(HxSwitchPattern.PExtractor("({ while (cond) {} v1 = _; })",
				PBind("v3"))), "extractorText must preserve block and while expressions");
		require(Std.string(importSingleExtractor(mk(EBinop(OpArrow, mk(EParenthesis(mk(EBlock([
			mk(EWhile(mk(EConst(CIdent("cond"))), mk(EUnop(OpIncrement, true, mk(EConst(CIdent("i"))))), true)),
			mk(EIf(mk(EConst(CIdent("c"))), mk(EConst(CIdent("a"))), null)),
			mk(EBinop(OpAssign, mk(EConst(CIdent("v1"))), mk(EConst(CIdent("_")))))
		])))),
			mk(EConst(CIdent("v3"))))))) == Std.string(HxSwitchPattern.PExtractor("({ while (cond) i++; if (c) a; v1 = _; })", PBind("v3"))),
			"extractorText must terminate unbraced control statements inside blocks with `;`");
		require(Std.string(importSingleExtractor(mk(EBinop(OpArrow,
			mk(EBinop(OpAdd, mk(EIf(mk(EConst(CIdent("c"))), mk(EConst(CIdent("a"))), mk(EConst(CIdent("b"))))), mk(EConst(CInt("1", null))))),
			mk(EConst(CIdent("v3"))))))) == Std.string(HxSwitchPattern.PExtractor("(if (c) a else b) + 1", PBind("v3"))),
			"extractorText must parenthesize low-precedence control expressions inside binary ops");
		// Catchless `ETry` and lowercase enum constructor call patterns import cleanly.
		switch importer.result(mk(ETry(mk(EConst(CInt("1", null))), []))) {
			case ESourceTry(catches, bodies, _):
				require(catches.length == 0 && bodies.length == 1, "catchless ETry must preserve empty catch list and body");
			case other:
				throw "expected ESourceTry for catchless try, got " + Std.string(other);
		}
		require(Std.string(importSingleExtractor(mk(ECall(mk(EConst(CIdent("node"))),
			[mk(EConst(CIdent("v"))), mk(EConst(CIdent("_")))])))) == Std.string(HxSwitchPattern.PEnumExtract("node", [PBind("v"), PWildcard], true)),
			"lowercase enum call pattern must import as PEnumExtract");
		// Unprintable extractor expression fails closed on import.
		requireFailure("unprintable extractor expression", "macro syntax import:", "extractor pattern expression", () -> importer.result({
			expr: ESwitch({expr: EConst(CIdent("x")), pos: pos}, [
				{
					values: [
						{
							expr: EBinop(OpArrow, {
								expr: EMeta({name: ":m", params: [], pos: pos}, {expr: EConst(CIdent("a")), pos: pos}),
								pos: pos
							}, {expr: EConst(CInt("0", null)), pos: pos}),
							pos: pos
						}
					],
					guard: null,
					expr: {expr: EConst(CInt("1", null)), pos: pos}
				}
			], null),
			pos: pos
		}));
	}

	static function localVariableMetadata():Void {
		final printer = new haxe.macro.Printer();
		final pos:Position = {file: "LocalVarMeta.hx", min: 0, max: 0};
		for (snippet in [
			"var @:tag(arg) item:Item = init",
			"function helper() {\n\tstatic final @Mark first = 1, second = 2;\n\tstatic var third, fourth;\n\tfinal fifth = 2;\n\tvar sixth;\n}"
		]) {
			final parsed = HxParser.parseExprText(snippet);
			final positions = new MacroSyntaxPositions("LocalVarMeta.hx");
			final exported = new MacroSyntaxExport(positions, null, false, true).quotation(parsed, pos);
			final printed = printer.printExpr(exported);
			require(printed == snippet, "local variable metadata print mismatch:\n  expected: " + snippet + "\n  got:      " + printed);
			final imported = new MacroSyntaxImport(positions).result(exported);
			final reExported = new MacroSyntaxExport(positions, null, false, true).quotation(imported, pos);
			require(printer.printExpr(reExported) == snippet, "local variable metadata import round-trip mismatch for: " + snippet);
		}
	}

	static function main():Void {
		expressionMetadata();
		localVariableMetadata();
		comprehensionsAndExtractors();
		markupLiterals();
		anonymousMethodFields();
		integerConstantImport();
		identityShape();
		whileShape();
		positionsAndRejections();
		wireCoverage();
		Sys.println("M14_MACRO_SYNTAX_ROUND_TRIP:PASS");
	}
}
