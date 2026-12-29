import haxe.macro.Expr;
// Bare calls build parser syntax. Macro constructors are selected by their ExprDef context.
import HxExpr;

/**
	One authored splice inside a macro quotation, kept as ordinary syntax until the lowered
	expression is typed in the quote's own scope.
**/
enum MacroReificationHole {
	/** `$e{e}`, `${e}`, or a bare `$e`: an `Expr` value used in place. */
	ExpressionHole(payload:HxExpr);

	/** `$i{name}`: a `String` that becomes an identifier constant. */
	IdentifierHole(payload:HxExpr);

	/** `$b{list}`: an `Array<Expr>` that becomes a block. */
	BlockHole(payload:HxExpr);

	/** `$a{list}`: an `Array<Expr>` spliced as a sole argument list or array literal, else an `EArrayDecl`. */
	ArrayHole(payload:HxExpr);

	/** `$v{value}`: a run-time value turned into a constant by its static type. */
	ValueHole(payload:HxExpr);

	/** `$p{parts}`: an `Array<String>` turned into an identifier / `EField` chain via `MacroStringTools.toFieldExpr`. */
	PathHole(payload:HxExpr);

	/** `new $tp(...)`: a `TypePath` value. */
	TypePathHole(payload:HxExpr);

	/** `macro :Null<$t>`: a `ComplexType` value used in place of a type. */
	ComplexTypeHole(payload:HxExpr);

	/** `@:pos(p) e`: the `Position` every node of `e` receives. */
	PositionHole(payload:HxExpr);
}

/**
	Lower a macro quotation (`macro ...`, `macro :Type`) to ordinary syntax that builds the
	`haxe.macro.Expr` value, before the quote is typed.

	Why
	- Upstream Haxe treats a quotation as sugar: the quoted source becomes an expression that
	  constructs the public `haxe.macro.Expr` tree, splices (`$v{}`, `$i{}`, ...) become holes
	  filled by ordinary code, and the result is typed like any other expression. hxhx's parser
	  keeps the quote as `EMacroExpr`/`EMacroType` with the parser's splice markers inside. Before
	  this lowering the Stage3 emitter rejected every quote, so a project macro plugin could not
	  use reification.
	- The lowering happens once, in the typer, for every target: the typed program contains only
	  enum constructions, anonymous objects, literals, and the splice payloads typed in the
	  macro's own scope. Backends never see a quote.

	What
	- `lowerExpression` handles `macro e` (with an optional `untyped` wrapper). The quoted syntax
	  is exported to an `Expr` value with `MacroSyntaxExport`, so a quotation and a macro call
	  argument share one syntax mapping; a hook turns each splice marker into a placeholder.
	  `MacroReificationSyntax` then writes the constructing syntax and puts each payload back.
	- `lowerType` handles `macro :Type` through the shared type grammar (`HxTypedefParser`) and
	  `HxMacroTypeSyntax`, giving a `ComplexType` construction.
	- `$v{}` is decided by the payload's static type, supplied by the caller's `valueType` probe:
	  Int, Float, Bool, String, and (inside a macro context) `Null<T>` or `Array<T>` of those
	  four through `hxhxmacrohost.MacroReificationValues`, present on every plugin build's
	  classpath, which reads the payload once and decides null at run time. Other nullable values
	  use the plugin's `Context.makeExpr` to preserve enum arguments and nested records. Outside a macro
	  context (`!inMacroContext`), `Null<T>` and `Array<T>` fail with a named error mirroring
	  upstream's `Class<haxe.macro.Context> has no field makeExpr` rather than referencing the
	  plugin-only support module. Other types are a compile error, as upstream rejects unsupported
	  values at macro run time.

	Positions
	- Every node receives a zero-width position in the macro's source file: a quoted node that
	  owns a parser position gets its own start, every other node the nearest enclosing one, and
	  the quote as a whole `anchor` (the statement that contains it). This is the same contract
	  as macro call arguments (`MacroSyntaxPositions`); exact ranges are owned by
	  `haxe_ocaml-9sj5p.2`. `@:pos(p)` replaces every position inside with `p`, as upstream does.

	Expression metadata keeps its written name (`@:meta` against `@meta`) and becomes
	`EMeta({name, params, pos}, e)`; `@:pos(p)` sets the positions instead.

	`macro class` and `macro interface` quotations lower to real `haxe.macro.Expr.TypeDefinition`
	construction syntax through `MacroClassQuotation`.
	Not lowered yet (explicit errors): unparsed raw syntax (`MacroSyntaxExport` rejects it).
**/
class MacroReificationLowering {
	/** Prefix of the identifier the exporter writes where a splice was; the index follows. */
	public static inline final HOLE_PREFIX = "__hxhx_macro_hole:";

	/** A type hole is written as a type name, so its placeholder must be a plain identifier. */
	public static inline final TYPE_HOLE_PREFIX = "__hxhx_macro_type_hole_";

	/** The parser's marker for `o.$name` and `var $vname` name splices; the identifier follows. */
	public static inline final FIELD_SPLICE_PREFIX = "__hxhx_macro_field_splice:";

	static inline final TYPE_PATH_SPLICE_PREFIX = "__hxhx_macro_type_path_splice:";
	static inline final MARKER_PREFIX = "__hxhx_macro_";

	final root:Position;
	final positions:MacroSyntaxPositions;
	final holes:Array<MacroReificationHole>;
	final valueType:HxExpr->TyType;

	final inMacroContext:Bool;
	final rooted:Bool;

	/** True for syntax a macro receives (`exportQuotation`), written as upstream's parser writes it. */
	final exporting:Bool;

	/** True when re-exporting an expression parsed from a source slice whose `HxPos` offsets are slice-relative. */
	final ignoreOwnPositions:Bool;

	function new(positions:MacroSyntaxPositions, root:Position, valueType:HxExpr->TyType, inMacroContext:Bool, rooted:Bool, exporting:Bool,
			ignoreOwnPositions:Bool = false) {
		this.positions = positions;
		this.root = root;
		this.valueType = valueType;
		this.inMacroContext = inMacroContext;
		this.rooted = rooted;
		this.exporting = exporting;
		this.ignoreOwnPositions = ignoreOwnPositions;
		holes = [];
	}

	/** A lowering in the typer: positions in `file`, and the quote as a whole at `anchor`. */
	static function inFile(file:String, anchor:HxPos, valueType:HxExpr->TyType, inMacroContext:Bool, rooted:Bool):MacroReificationLowering {
		if (file == null || file.length == 0)
			throw failure("the macro's source file is unknown");
		final positions = new MacroSyntaxPositions(file);
		final root:Position = MacroSyntaxPositions.isKnown(anchor) ? positions.export(anchor) : {file: file, min: 0, max: 0};
		return new MacroReificationLowering(positions, root, valueType, inMacroContext, rooted, false);
	}

	/**
		Syntax that builds the `Expr` of `macro <quoted>`.

		`wrappers` is the parser's list of quote modifiers (`untyped`, `class` for `macro class` /
		`macro interface`, and `authored` when parsed in authored mode). `anchor` is the position
		of the statement that contains the quote, in `file`. `valueType` gives the static type of a
		`$v{}` payload in the quote's scope. `inMacroContext` is true when the module is compiled in
		a macro compilation (such as a project-macro plugin build), where `$v{}` on `Null<T>` or
		`Array<T>` can call `hxhxmacrohost.MacroReificationValues`.

		`rooted` writes the generated type paths as rooted paths (`HxRootedPath`) so user names
		cannot capture them. The typer passes false only when it has no module loader: a module
		typed without a classpath (isolated unit typing, the legacy `CompilerDriver`) cannot
		resolve `haxe.macro.Expr` at all, and there the plain chains keep the earlier best-effort
		shape instead of failing the rooted-owner check.
	**/
	public static function lowerExpression(quoted:HxExpr, wrappers:Null<Array<String>>, file:String, anchor:HxPos, valueType:HxExpr->TyType,
			inMacroContext:Bool, rooted:Bool = true):HxExpr {
		final lowering = inFile(file, anchor, valueType, inMacroContext, rooted);
		if (wrappers != null && wrappers.indexOf("class") >= 0)
			return lowering.classConstruction(quoted, wrappers.indexOf("authored") >= 0);
		return lowering.construction(quoted, wrappers);
	}

	/**
		The syntax a macro receives for `macro <quoted>` in code it parses (`Context.parse`) or in
		its arguments, as upstream's parser writes it. Upstream reifies a quotation while it parses
		(`parse_macro_expr` ends in `reify_expr`, `src/syntax/grammar.mly` lines 1275-1294 in Haxe
		4.3.7), so `macro 1` is `({expr: EConst(CInt("1", null)), pos: {file: .., min: .., max: ..}} :
		haxe.macro.Expr)` and `macro class Foo {}` is `({...} : haxe.macro.Expr.TypeDefinition)`:
		- the same construction as `lowerExpression`, with upstream's bare constructor names and plain
		  position records (`MacroReificationSyntax.upstreamSpelling`);
		- `$v{x}` is `haxe.macro.Context.makeExpr(x, haxe.macro.Context.makePosition(<position>))`,
		  decided when the macro runs, as upstream writes it;
		- `positions` and `root` are the exporter's. Quoted nodes keep the positions hxhx records today;
		  exact ranges wait on `haxe_ocaml-9sj5p.2`.
	**/
	public static function exportQuotation(quoted:HxExpr, wrappers:Null<Array<String>>, positions:MacroSyntaxPositions, root:Position,
			ignoreOwnPositions:Bool = false):HxExpr {
		final lowering = new MacroReificationLowering(positions, root, _ -> TyType.unknown(), false, false, true, ignoreOwnPositions);
		try {
			if (wrappers != null && wrappers.indexOf("class") >= 0)
				return ECheckType(lowering.classConstruction(quoted, wrappers.indexOf("authored") >= 0), "haxe.macro.Expr.TypeDefinition");
			return ECheckType(lowering.construction(quoted, wrappers), "haxe.macro.Expr");
		} catch (error:String) {
			if (StringTools.startsWith(error, "macro reification: "))
				throw "macro syntax export: " + error.substr("macro reification: ".length);
			throw error;
		}
	}

	/** The construction syntax of a quoted `class` or `interface` (`TypeDefinition`). */
	function classConstruction(quoted:HxExpr, authoredSyntax:Bool = false):HxExpr {
		final rawSource = switch quoted {
			case EString(text, _): text;
			case _: throw error("quoted class definition is missing its source slice");
		};
		final definition = MacroClassQuotation.parse(rawSource, positions, root, splice, name -> holeName(TypePathHole(EIdent(name))),
			name -> TYPE_HOLE_PREFIX + holeName(ComplexTypeHole(EIdent(name))).substr(HOLE_PREFIX.length), exporting, authoredSyntax);
		return syntax().typeDefinition(definition);
	}

	/** The construction syntax of `quoted`, inside its `untyped` wrappers. */
	function construction(quoted:HxExpr, wrappers:Null<Array<String>>):HxExpr {
		var expression = quoted;
		if (wrappers != null) {
			var index = wrappers.length;
			while (index > 0) {
				index--;
				if (wrappers[index] == "untyped")
					expression = EUntyped(expression, new HxSourceRange(root.file == null ? "?" : root.file, root.min, root.max));
			}
		}
		final exported = new MacroSyntaxExport(positions, splice, true, ignoreOwnPositions,
			name -> TYPE_HOLE_PREFIX + holeName(ComplexTypeHole(EIdent(name))).substr(HOLE_PREFIX.length)).quotation(expression, root);
		return syntax().expression(exported);
	}

	/** Syntax that builds the `ComplexType` of `macro :<typeText>`. */
	public static function lowerType(typeText:String, file:String, anchor:HxPos, rooted:Bool = true):HxExpr {
		final lowering = inFile(file, anchor, _ -> TyType.unknown(), false, rooted);
		final authored = typeText == null ? "" : StringTools.trim(typeText);
		if (authored.length == 0)
			throw failure("`macro :` requires a type");
		// `$name` stands for a `ComplexType` value, as upstream reads it. A placeholder type
		// name keeps the text parseable; the syntax builder puts the value in its place.
		final text = lowering.replaceTypeSplices(authored);
		final parsed = try {
			HxTypedefParser.parseTypeHint(text);
		} catch (error:HxParseError) {
			throw failure("quoted type `" + text + "` could not be read: " + error.message);
		}
		final converted = HxMacroTypeSyntax.convert(parsed, lowering.root, _ -> throw failure("metadata inside a quoted type is not lowered yet"));
		return lowering.syntax().complexType(converted);
	}

	function replaceTypeSplices(authored:String):String {
		return ~/\$([A-Za-z_][A-Za-z0-9_]*)/g.map(authored,
			splice -> TYPE_HOLE_PREFIX + holeName(ComplexTypeHole(EIdent(splice.matched(1)))).substr(HOLE_PREFIX.length));
	}

	function syntax():MacroReificationSyntax
		return new MacroReificationSyntax(holes, value, rooted, exporting);

	function hole(kind:MacroReificationHole):ExprDef {
		holes.push(kind);
		return EConst(CIdent(HOLE_PREFIX + (holes.length - 1)));
	}

	function holeName(kind:MacroReificationHole):String {
		holes.push(kind);
		return HOLE_PREFIX + (holes.length - 1);
	}

	/** The exporter's hook: the parser's splice and quote markers become placeholders or public syntax. */
	function splice(expression:HxExpr, child:HxExpr->Expr):Null<ExprDef> {
		return switch expression {
			case ECall(EIdent(marker), arguments) if (StringTools.startsWith(marker, MARKER_PREFIX)):
				switch marker {
					case "__hxhx_macro_expr_splice": hole(ExpressionHole(payload(marker, arguments)));
					case "__hxhx_macro_ident_splice": hole(IdentifierHole(payload(marker, arguments)));
					case "__hxhx_macro_block_splice": hole(BlockHole(payload(marker, arguments)));
					case "__hxhx_macro_a_splice": hole(ArrayHole(payload(marker, arguments)));
					case "__hxhx_macro_v_splice": hole(ValueHole(payload(marker, arguments)));
					case "__hxhx_macro_p_splice": hole(PathHole(payload(marker, arguments)));
					case "__hxhx_macro_if":
						if (arguments.length != 3)
							throw error("a quoted `if` requires a condition and a branch");
						final whenFalse = arguments[2].match(EIdent("__hxhx_macro_missing_else")) ? null : child(arguments[2]);
						EIf(child(arguments[0]), child(arguments[1]), whenFalse);
					case _: throw error("unsupported splice `" + marker + "`");
				}
			// Other expression metadata keeps its written name and becomes `EMeta` through the exporter,
			// its arguments reified like any quoted syntax (haxe_ocaml-1d2zn).
			case ECall(EIdent(marker), [EString(":pos"), EString(argumentText), inner]) if (marker == "__hxhx_expr_meta" || marker == HxAuthoredSyntax.META):
				positionMetadata(argumentText, inner, child);
			case EIdent("__hxhx_macro_missing_else"):
				throw error("a quoted `if` branch is missing");
			case ENew(typePath, arguments) if (StringTools.startsWith(typePath, TYPE_PATH_SPLICE_PREFIX)):
				final raw = typePath.substr(TYPE_PATH_SPLICE_PREFIX.length);
				final angle = raw.indexOf("<");
				final spliceName = angle < 0 ? raw : raw.substr(0, angle);
				final typeParams:Array<TypeParam> = if (angle < 0) {
					[];
				} else {
					final rawArgs = raw.substr(angle);
					final placeholderType = "T" + replaceTypeSplices(rawArgs);
					final parsed = try {
						HxTypedefParser.parseTypeHint(placeholderType);
					} catch (parseError:HxParseError) {
						throw error("type arguments on `new $" + spliceName + rawArgs + "` could not be read: " + parseError.message);
					};
					switch HxMacroTypeSyntax.convert(parsed, root,
						_ -> throw error("metadata inside `new $" + spliceName + "` type arguments is not lowered yet")) {
						case TPath(path): path.params == null ? [] : path.params;
						case _: throw error("type arguments on `new $" + spliceName + "` are not a valid parameter list");
					};
				};
				final name = holeName(TypePathHole(EIdent(spliceName)));
				ENew({
					pack: [],
					name: name,
					params: typeParams,
					sub: null
				}, [for (argument in arguments) child(argument)]);
			case _:
				null;
		};
	}

	static function payload(marker:String, arguments:Array<HxExpr>):HxExpr {
		if (arguments.length != 1)
			throw failure("splice `" + marker + "` requires exactly one payload");
		return arguments[0];
	}

	/** `@:pos(p) e`: every position inside `e` becomes `p`, as upstream's reification does. */
	function positionMetadata(argumentText:String, inner:HxExpr, child:HxExpr->Expr):ExprDef {
		final text = StringTools.trim(argumentText);
		if (text.length == 0)
			throw failure("@:pos requires a position expression");
		final position = try {
			HxParser.parseCompleteExprText(text);
		} catch (error:HxParseError) {
			throw failure("@:pos argument `" + text + "` could not be read: " + error.message);
		}
		final marker:Expr = {expr: hole(PositionHole(position)), pos: root};
		return EMeta({name: ":pos", params: [marker], pos: root}, child(inner));
	}

	// --- `$v{}` --------------------------------------------------------------------------------

	function constantExpr(constructor:String, arguments:Array<HxExpr>, at:HxExpr):HxExpr {
		final constant = ECall(syntax().enumPath("Constant", constructor), arguments);
		return EAnon(["expr", "pos"], [ECall(syntax().enumPath("ExprDef", "EConst"), [constant]), at]);
	}

	/**
		The constant for a `$v{payload}` whose static type is `type`; `at` is the position syntax.
		Syntax a macro receives keeps upstream's spelling instead (`exportQuotation`): a written
		constant (`writtenConstant`), otherwise the run-time conversion `Context.makeExpr`.
		When `@:pos(p)` overrides the position, `at` is already a `Position` expression, so upstream
		passes it directly to `Context.makeExpr(payload, p)` without `Context.makePosition(...)`.
	**/
	function value(payload:HxExpr, at:HxExpr, positionOverridden:Bool):HxExpr {
		if (exporting) {
			final written = writtenConstant(payload, at);
			if (written != null)
				return written;
			final positionArgument = positionOverridden ? at : ECall(HxRootedPath.expression("haxe.macro.Context.makePosition", false), [at]);
			return ECall(HxRootedPath.expression("haxe.macro.Context.makeExpr", false), [payload, positionArgument]);
		}
		return valueOfType(payload, valueType(payload), at);
	}

	/**
		Upstream writes a `$v{}` whose type is written as a constant directly
		(`src/syntax/reification.ml` lines 359-366): `$v{(e : String)}`, `(e : Int)`, and `(e : Float)`
		become `EConst(CString(e))`, `CInt(e)`, and `CFloat(e)`, and `$v{123i64}` becomes
		`EConst(CInt("123", "i64"))`. Any other payload keeps `Context.makeExpr`.
	**/
	function writtenConstant(payload:HxExpr, at:HxExpr):Null<HxExpr> {
		return switch payload {
			case EParenthesized(ECheckType(inner, hint), _):
				switch StringTools.trim(hint) {
					case "String": constantExpr("CString", [inner], at);
					case "Int": constantExpr("CInt", [inner], at);
					case "Float": constantExpr("CFloat", [inner], at);
					case _: null;
				}
			case ECall(EIdent("__hxhx_int_literal"), [EString(raw), EString("i64")]):
				constantExpr("CInt", [EString(raw), EString("i64")], at);
			case _: null;
		};
	}

	function valueOfType(payload:HxExpr, type:TyType, at:HxExpr):HxExpr {
		if (type == null || type.isUnknown())
			throw failure("`$v{}` requires a payload whose type is known here");
		if (type.isNullLiteral())
			return constantExpr("CIdent", [EString("null")], at);
		if (type.isNullWrapped()) {
			// Upstream decides at macro run time; the helper reads the payload once.
			final inner = type.unwrapNull();
			final helper = inner.isPrimitive() ? switch inner.getDisplay() {
				case "Int": "nullableInt";
				case "Float": "nullableFloat";
				case "Bool": "nullableBool";
				case "String": "nullableString";
				case _: null;
			} : null;
			if (helper == null) {
				// The macro runtime already validates non-scalar values and builds the full
				// constructor tree. Pass the original payload once, including the null case.
				requireMacroContext(type);
				return ECall(HxRootedPath.expression("haxe.macro.Context.makeExpr", rooted), [payload, at]);
			}
			return ECall(valuesHelper(helper, type), [payload, at]);
		}
		final stringOf = ECall(HxRootedPath.expression("Std.string", rooted), [payload]);
		if (type.isPrimitive()) {
			switch type.getDisplay() {
				case "Int":
					return constantExpr("CInt", [stringOf, ENull], at);
				case "Float":
					return constantExpr("CFloat", [stringOf, ENull], at);
				case "Bool":
					return constantExpr("CIdent", [ETernary(payload, EString("true"), EString("false"))], at);
				case "String":
					return constantExpr("CString", [payload, syntax().enumPath("StringLiteralKind", "DoubleQuotes")], at);
				case _:
			}
		}
		final elements = arrayElementType(type);
		if (elements != null) {
			// The loop lives in `hxhxmacrohost.MacroReificationValues`: the native emitter does not
			// yet accept a loop, closure, or block value as an enum constructor argument.
			final helper = elements.isPrimitive() ? switch elements.getDisplay() {
				case "Int": "ints";
				case "Float": "floats";
				case "Bool": "bools";
				case "String": "strings";
				case _: null;
			} : null;
			if (helper == null)
				throw failure("`$v{}` supports arrays of Int, Float, Bool, or String; this payload has type " + type.getDisplay());
			return ECall(valuesHelper(helper, type), [payload, at]);
		}
		throw failure("`$v{}` supports Int, Float, Bool, String, Null of those, and arrays of those; this payload has type " + type.getDisplay());
	}

	/**
		Select the plugin support helper for a `Null<T>` or `Array<T>` `$v{}` payload.

		Outside a macro compilation (`!inMacroContext`), `hxhxmacrohost.MacroReificationValues` is
		not on the target classpath and upstream Haxe 4.3.7 rejects `$v{}` on non-eval targets
		because `haxe.macro.Context.makeExpr` does not exist there. Failing here with upstream's
		message avoids leaking the internal support module name to ordinary target compiles.
	**/
	function valuesHelper(name:String, payloadType:TyType):HxExpr {
		requireMacroContext(payloadType);
		return HxRootedPath.expression("hxhxmacrohost.MacroReificationValues." + name, rooted);
	}

	function requireMacroContext(payloadType:TyType):Void {
		if (!inMacroContext)
			throw failure("Class<haxe.macro.Context> has no field makeExpr (`$v{}` on " + payloadType.getDisplay() + " is only available in a macro context)");
	}

	static function arrayElementType(type:TyType):Null<TyType> {
		final display = type.getDisplay();
		if (display != "Array" && !StringTools.startsWith(display, "Array<"))
			return null;
		final arguments = type.getTypeArguments();
		return arguments.length == 1 ? arguments[0] : null;
	}

	function error(message:String):String
		return (exporting ? "macro syntax export: " : "macro reification: ") + message;

	static function failure(message:String):String
		return "macro reification: " + message;
}

/** Use the compiler's rooted constructors and opaque positions. The VM
	already implements value reification, including nullable and array values,
	so a splice needs no native plugin module on the user's classpath. */
class RuntimeQuotation extends MacroReificationLowering {
	public function new(positions:MacroSyntaxPositions, at:Position) {
		super(positions, at, _ -> TyType.unknown(), true, true, false);
	}

	public function lower(quoted:HxExpr, wrappers:Null<Array<String>>):HxExpr {
		if (wrappers != null && wrappers.contains("class"))
			return ECheckType(classConstruction(quoted, wrappers.contains("authored")), "haxe.macro.Expr.TypeDefinition");
		return ECheckType(construction(quoted, wrappers), "haxe.macro.Expr");
	}

	override function value(payload:HxExpr, at:HxExpr, positionOverridden:Bool):HxExpr {
		return writtenConstant(payload, at) ?? ECall(HxRootedPath.expression("haxe.macro.Context.makeExpr"), [payload, at]);
	}
}
