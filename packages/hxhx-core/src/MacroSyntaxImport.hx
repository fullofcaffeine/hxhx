import haxe.macro.Expr;
import HxSwitchPattern;
import HxSourceFunction.HxSourceFunctionKind;
import HxSourceFunction.HxSourceFunctionPlacement;
import HxLambdaSignature.HxLambdaParameter;

/**
	Convert the `haxe.macro.Expr` a macro returned back into parser syntax (`HxExpr`).

	The compiler inserts the result in place of the macro call and then types it like code the
	author wrote. The importer therefore produces the same `HxExpr` forms the parser produces for
	the equivalent source: `EBlock` becomes `ESourceGroup`, `EFunction` becomes `ESourceFunction`
	with its written signature, `EIf` becomes `ESourceIf`, and so on. For the identity macro this
	means `import(export(argument))` is the original argument, which the round-trip tests check
	with the parser's exact body fingerprint.

	Totality: every `ExprDef` constructor is handled. Constructors with no faithful parser form
	yet (`EDisplay`, `EIs` with a type that is not a path, switch patterns without a parser form,
	`@:markup` with arguments or on anything but a string, `@:privateAccess` with arguments,
	postfix `OpSpread`, metadata on function parameters) are rejected with a
	message that starts with `macro syntax import:`. The caller turns it into a compile error at
	the macro call.

	A returned position that this call exported restores the original `HxPos`. Other positions
	fall back to the call's first argument start. When importing a definition without an argument
	anchor, keep its supplied source span for the next macro call.

	Type annotations are printed back to the compact text form the parser stores
	(`Map<String,Int>`, `(Int,String)->Void`).
**/
class MacroSyntaxImport {
	final positions:MacroSyntaxPositions;
	final singleQuotedOut:Null<haxe.ds.StringMap<String>>;

	/**
		Create an importer bound to one macro call's `positions`.

		When `singleQuotedOut` is supplied, every imported `CString(text, SingleQuotes)` with a
		non-empty source span records `"file:min:max" -> text` so subsequent expression-macro
		expansion on the rebuilt/defined module can still recover the raw single-quoted literal.
	**/
	public function new(positions:MacroSyntaxPositions, ?singleQuotedOut:haxe.ds.StringMap<String>) {
		if (positions == null)
			throw "macro syntax import requires call positions";
		this.positions = positions;
		this.singleQuotedOut = singleQuotedOut;
	}

	/** Import the expression a macro returned. */
	public function result(expression:Expr):HxExpr
		return convert(expression, false);

	/** Import a direct statement-position expression (so a named local function stays a `Declaration`). */
	public function statementExpr(expression:Expr):HxExpr
		return convert(expression, true);

	function position(expression:Null<Expr>):HxPos {
		if (expression != null) {
			final restored = positions.resolve(expression.pos);
			if (restored != null)
				return restored;
		}
		final anchor = positions.getAnchor();
		if (anchor != null)
			return anchor;
		return MacroSyntaxPositions.importedStart(expression == null ? null : expression.pos);
	}

	static function rangeOf(expression:Null<Expr>):Null<HxSourceRange> {
		if (expression == null || expression.pos == null)
			return null;
		final info = expression.pos;
		return info.file == null ? null : new HxSourceRange(info.file, info.min, info.max);
	}

	function optional(expression:Null<Expr>):Null<HxExpr>
		return expression == null ? null : convert(expression, false);

	function values(expressions:Null<Array<Expr>>):Array<HxExpr> {
		if (expressions == null)
			throw failure("an expression list is missing");
		return [for (expression in expressions) convert(expression, false)];
	}

	function statements(expressions:Null<Array<Expr>>):Array<HxExpr> {
		if (expressions == null)
			throw failure("a block has no expression list");
		return [for (expression in expressions) convert(expression, true)];
	}

	/** `statement` is true for direct block entries, where a named function is a local declaration. */
	function convert(expression:Null<Expr>, statement:Bool):HxExpr {
		if (expression == null)
			throw failure("a required expression is missing");
		final definition = expression.expr;
		if (definition == null)
			throw failure("an expression has no definition");
		return switch definition {
			case EConst(constant):
				constantOf(constant, false, rangeOf(expression));
			case EArray(array, index):
				EArrayAccess(convert(array, false), convert(index, false), rangeOf(expression));
			case EBinop(OpInterval, left, right):
				ERange(convert(left, false), convert(right, false), rangeOf(expression));
			case EBinop(op, left, right):
				EBinop(binopToken(op), convert(left, false), convert(right, false), rangeOf(expression));
			case EField(owner, field, kind):
				final target = fieldOwner(owner);
				final range = rangeOf(expression);
				kind == Safe ? ENullSafeField(target, field, range) : EField(target, field, range);
			case EParenthesis(inner):
				EParenthesized(convert(inner, false), position(expression));
			case EObjectDecl(fields):
				if (fields == null)
					throw failure("an object literal has no field list");
				final names = new Array<String>();
				final fieldValues = new Array<HxExpr>();
				for (field in fields) {
					names.push(field.field);
					fieldValues.push(convert(field.expr, false));
				}
				EAnon(names, fieldValues, rangeOf(expression));
			case EArrayDecl(entries):
				EArrayDecl(values(entries), rangeOf(expression));
			case ECall(callee, arguments):
				ECall(convert(callee, false), values(arguments), rangeOf(expression));
			case ENew(path, arguments):
				ENew(typePathText(path), values(arguments), rangeOf(expression));
			case EUnop(OpSpread, postFix, inner):
				if (postFix)
					throw failure("spread operator cannot be postfix");
				ECall(EIdent("__hxhx_spread"), [convert(inner, false)], rangeOf(expression));
			case EUnop(op, postFix, inner):
				final converted = unop(op);
				final fixity:HxUnaryFixity = postFix ? Postfix : Prefix;
				HxUnaryOperatorTools.requireValidFixity(converted, fixity);
				EUnop(converted, fixity, convert(inner, false), rangeOf(expression));
			case EVars(variables):
				if (variables == null)
					throw failure("a variable declaration has no variable list");
				EVars([for (variable in variables) declaration(variable, expression)], rangeOf(expression));
			case EFunction(kind, body):
				sourceFunction(kind, body, statement, expression);
			case EBlock(entries):
				ESourceGroup(statements(entries), position(expression));
			case EFor(iterator, body):
				sourceFor(iterator, body, expression);
			case EIf(condition, whenTrue, whenFalse):
				ESourceIf(convert(condition, false), convert(whenTrue, false), optional(whenFalse), position(expression));
			case EWhile(condition, body, normalWhile):
				if (body == null)
					throw failure("a while loop has no body");
				final loopBody:ExprDef = body.expr;
				final isBlock = switch loopBody {
					case EBlock(_): true;
					case _: false;
				};
				final entries = switch loopBody {
					case EBlock(children): statements(children);
					case _: [convert(body, false)];
				};
				HxExpr.EWhile(convert(condition, false), entries, isBlock, position(expression), normalWhile ? Normal : DoWhile);
			case ESwitch(subject, cases, otherwise):
				switchSyntax(subject, cases, otherwise, rangeOf(expression));
			case ETry(body, catches):
				if (catches == null)
					throw failure("a try expression has no catch list");
				final handlers = new Array<HxSourceCatch>();
				final bodies = [convert(body, false)];
				for (entry in catches) {
					handlers.push(new HxSourceCatch(identifier(entry.name), entry.type == null ? "" : typeText(entry.type), position(entry.expr)));
					bodies.push(convert(entry.expr, false));
				}
				ESourceTry(handlers, bodies, position(expression));
			case EReturn(value):
				EReturn(optional(value), rangeOf(expression));
			case EBreak:
				EBreak(position(expression));
			case EContinue:
				EContinue(position(expression));
			case EUntyped(inner):
				EUntyped(convert(inner, false), rangeOf(expression));
			case EThrow(value):
				HxExpr.EThrow(convert(value, false), position(expression));
			case ECast(inner, type):
				ECast(convert(inner, false), type == null ? "" : typeText(type), rangeOf(expression));
			case EDisplay(_, _):
				throw failure("display requests cannot be returned by a macro");
			case ETernary(condition, whenTrue, whenFalse):
				ETernary(convert(condition, false), convert(whenTrue, false), convert(whenFalse, false), rangeOf(expression));
			case ECheckType(inner, type):
				ECheckType(convert(inner, false), typeText(type), rangeOf(expression));
			case EMeta(entry, inner) if (entry != null && entry.name == ":markup"):
				markup(entry, inner, rangeOf(expression));
			case EMeta(entry, inner):
				if (entry == null || entry.name == null || StringTools.trim(entry.name).length == 0)
					throw failure("expression metadata has no name");
				final params = entry.params == null ? [] : entry.params;
				if (entry.name == ":privateAccess") {
					if (params.length != 0)
						throw failure("metadata `@:privateAccess` with arguments on an expression is not imported yet");
					return EPrivateAccess(convert(inner, false), position(expression));
				}
				final argumentText = params.length == 0 ? "" : [for (param in params) metadataArgumentText(param)].join(", ");
				// The parser keeps the written name, colon included (haxe_ocaml-1d2zn), and stores
				// comma-separated argument source text as the second marker operand.
				ECall(EIdent("__hxhx_expr_meta"), [EString(entry.name), EString(argumentText), convert(inner, false)], rangeOf(expression));
			case EIs(value, type):
				final range = rangeOf(expression);
				HxExpr.EBinop("is", convert(value, false), isOperand(type, range), range);
		};
	}

	/**
		The right side of `x is T` in the parser's form. A type path without arguments is the path
		written as an expression, read with the expression parser exactly as the parser reads it
		after `is`; a type with arguments is `__hxhx_is_type_arguments` with its compact text.
		Non-`TPath` complex types are not imported yet and fail closed.
	**/
	function isOperand(type:Null<ComplexType>, ?range:HxSourceRange):HxExpr {
		if (type == null)
			throw failure("the `is` operator is missing its type");
		return switch type {
			case TPath(path) if (path.params == null || path.params.length == 0):
				final text = typePathText(path);
				try {
					HxParser.parseCompleteExprText(text, false, false, positions.getFile());
				} catch (error:HxParseError) {
					throw failure("the `is` type `" + text + "` could not be read: " + error.message);
				}
			case TPath(_):
				ECall(EIdent("__hxhx_is_type_arguments"), [EString(typeText(type))], range);
			case _:
				throw failure("the type of an `is` operator must be a type path");
		};
	}

	/**
		A switch in the parser's form: one arm per case, a comma list as `POr(alternatives, true)`, a
		guard as `PGuard`, and every arm body as a source group. A null body is an empty arm; it takes
		the position of its patterns, where the export placed it. The default becomes the last arm, a
		wildcard marked as the written `default:` (including an empty `{expr: null, pos: null}` default).
	**/
	function switchSyntax(subject:Expr, cases:Array<Case>, otherwise:Null<Expr>, ?range:HxSourceRange):HxExpr {
		if (cases == null)
			throw failure("a switch has no case list");
		final patterns = new Array<HxSwitchPattern>();
		final bodies = new Array<HxExpr>();
		for (entry in cases) {
			if (entry == null)
				throw failure("a switch case entry is missing");
			if (entry.values == null || entry.values.length == 0)
				throw failure("a switch case has no pattern");
			var pattern = entry.values.length == 1 ? patternOf(entry.values[0]) : POr([for (value in entry.values) patternOf(value)], true);
			if (entry.guard != null)
				pattern = PGuard(pattern, convert(entry.guard, false));
			patterns.push(pattern);
			bodies.push(entry.expr == null ? ESourceGroup([], position(entry.values[0])) : armBody(entry.expr));
		}
		var defaultArm:Null<Int> = null;
		if (otherwise != null) {
			defaultArm = patterns.length;
			patterns.push(PWildcard);
			bodies.push(otherwise.expr == null ? ESourceGroup([], position(otherwise)) : armBody(otherwise));
		}
		return ESwitch(convert(subject, false), patterns, bodies, defaultArm, range);
	}

	function armBody(body:Expr):HxExpr {
		if (body == null || body.expr == null)
			return ESourceGroup([], body == null ? HxPos.unknown() : position(body));
		final shape:ExprDef = body.expr;
		return switch shape {
			case EBlock(entries): ESourceGroup(statements(entries), position(body));
			case _: ESourceGroup([convert(body, true)], position(body));
		};
	}

	/**
		A case pattern in the parser's form (`HxParser.parseSwitchPatternAtom`): a qualified name or
		a name that starts with an upper-case letter is a constructor, any other name a capture, and
		parentheses only group.
	**/
	static function patternOf(pattern:Expr):HxSwitchPattern {
		if (pattern == null || pattern.expr == null)
			throw failure("a case pattern is missing");
		final shape:ExprDef = pattern.expr;
		return switch shape {
			case EConst(CIdent("null")): PNull;
			case EConst(CIdent("true")): PBool(true);
			case EConst(CIdent("false")): PBool(false);
			case EConst(CIdent("_")): PWildcard;
			case EConst(CIdent(name)): isConstructorName(name) ? PEnumValue(identifier(name)) : PBind(identifier(name));
			case EConst(CString(value, _)): PString(value);
			case EConst(CInt(text, null)): integerPattern(text, false);
			case EConst(CFloat(text, null)): floatPattern(text, false);
			case EUnop(OpNeg, false, inner): negatedPattern(inner);
			case EField(owner, field, kind):
				if (kind == Safe)
					throw failure("safe navigation cannot be used in a case pattern");
				final charCode = tryCharCodePattern(owner, field);
				if (charCode != null) charCode else PEnumValue(patternPath(pattern));
			case ECall(callee, arguments):
				if (arguments == null)
					throw failure("a call pattern has no argument list");
				final name = patternPath(callee);
				final last = arguments.length == 0 ? null : arguments[arguments.length - 1];
				final bareWildcardSuffix = last != null && last.expr != null && last.expr.match(EConst(CIdent("_")));
				PEnumExtract(name, [for (argument in arguments) patternOf(argument)], bareWildcardSuffix);
			case EBinop(OpOr, left, right): POr(alternatives(left).concat(alternatives(right)));
			case EBinop(OpAssign, left, inner): assignCapturePattern(left, inner);
			case EBinop(OpArrow, extractor, result): PExtractor(extractorText(extractor, EXTRACTOR_PREC_ASSIGN + 1), patternOf(result));
			case EVars(variables):
				if (variables == null || variables.length != 1)
					throw failure("a `var` case pattern must declare one variable");
				final variable = variables[0];
				if (variable == null || variable.expr != null || variable.type != null)
					throw failure("a `var` case pattern cannot carry a type or initializer");
				PCapture(identifier(variable.name), PWildcard);
			case EParenthesis(inner): patternOf(inner);
			case EArrayDecl(items):
				if (items == null)
					throw failure("an array pattern has no element list");
				PArray([for (item in items) patternOf(item)]);
			case EObjectDecl(fields):
				if (fields == null)
					throw failure("an object pattern has no field list");
				final names = new Array<String>();
				final patterns = new Array<HxSwitchPattern>();
				for (field in fields) {
					if (field == null)
						throw failure("an object pattern field entry is missing");
					names.push(field.field);
					patterns.push(patternOf(field.expr));
				}
				PObject(names, patterns);
			// `case {}:` is an empty block upstream; the parser reads it as an empty object pattern.
			case EBlock(entries):
				if (entries != null && entries.length == 0) PObject([], []) else throw failure("a non-empty block is not a case pattern");
			case ECast(inner, null): PEnumValue(patternPath(inner));
			case _: throw failure("this case pattern has no parser form yet");
		};
	}

	static function negatedPattern(inner:Null<Expr>):HxSwitchPattern {
		if (inner == null || inner.expr == null)
			throw failure("a negated case pattern is missing its operand");
		final shape:ExprDef = inner.expr;
		return switch shape {
			case EConst(CInt(text, null)): integerPattern(text, true);
			case EConst(CFloat(text, null)): floatPattern(text, true);
			case _: throw failure("only numeric literals can be negated in a case pattern");
		};
	}

	static inline final EXTRACTOR_PREC_ASSIGN = 1;
	static inline final EXTRACTOR_PREC_TERNARY = 2;
	static inline final EXTRACTOR_PREC_OR_COAL = 3;
	static inline final EXTRACTOR_PREC_BOOL_AND = 4;
	static inline final EXTRACTOR_PREC_INTERVAL = 5;
	static inline final EXTRACTOR_PREC_EQUALITY = 6;
	static inline final EXTRACTOR_PREC_COMPARE_BITWISE = 7;
	static inline final EXTRACTOR_PREC_ADD = 8;
	static inline final EXTRACTOR_PREC_MULT = 9;
	static inline final EXTRACTOR_PREC_MOD = 10;
	static inline final EXTRACTOR_PREC_IS = 11;
	static inline final EXTRACTOR_PREC_UNARY = 12;
	static inline final EXTRACTOR_PREC_POSTFIX = 13;
	static inline final EXTRACTOR_PREC_PRIMARY = 14;

	static function extractorBinopPrec(op:Binop):Int {
		return switch op {
			case OpArrow | OpAssign | OpAssignOp(_): EXTRACTOR_PREC_ASSIGN;
			case OpBoolOr | OpNullCoal: EXTRACTOR_PREC_OR_COAL;
			case OpBoolAnd: EXTRACTOR_PREC_BOOL_AND;
			case OpInterval | OpIn: EXTRACTOR_PREC_INTERVAL;
			case OpEq | OpNotEq: EXTRACTOR_PREC_EQUALITY;
			case OpLt | OpLte | OpGt | OpGte | OpOr | OpAnd | OpXor | OpShl | OpShr | OpUShr: EXTRACTOR_PREC_COMPARE_BITWISE;
			case OpAdd | OpSub: EXTRACTOR_PREC_ADD;
			case OpMult | OpDiv: EXTRACTOR_PREC_MULT;
			case OpMod: EXTRACTOR_PREC_MOD;
		};
	}

	static function isRightAssocExtractorBinop(op:Binop):Bool {
		return switch op {
			case OpArrow | OpAssign | OpAssignOp(_): true;
			case _: false;
		};
	}

	/**
		Upstream Haxe separates relational, bitwise, shift, and null-coalescing tiers that
		`HxParser.binopPrec` shares. Wrapping a left operand that binds looser upstream ensures
		both `HxParser` and upstream Haxe re-parse the same tree.
	**/
	static function needsSamePrecLeftParens(parent:Binop, left:Null<Expr>):Bool {
		if (left == null || left.expr == null)
			return false;
		final leftOp = switch left.expr {
			case EBinop(op, _, _): op;
			case _: return false;
		};
		return switch [parent, leftOp] {
			case [OpBoolOr, OpNullCoal]: true;
			case [OpOr | OpAnd | OpXor | OpShl | OpShr | OpUShr, OpLt | OpLte | OpGt | OpGte]: true;
			case [OpShl | OpShr | OpUShr, OpOr | OpAnd | OpXor]: true;
			case _: false;
		};
	}

	/**
		Render the left-hand expression of a switch extractor pattern (`e => p`) back to source text
		for `HxSwitchPattern.PExtractor`. Preserves grouping according to operator precedence and
		associativity (`minPrec`) so re-parsing recovers the same tree, and fails closed on forms
		that have no compact source spelling here.
	**/
	static function extractorText(expression:Null<Expr>, minPrec:Int = 0):String
		return exprSourceText(expression, minPrec, false);

	/**
		Render one expression metadata argument (for example `"a"`, `false`, `Off`, or an `@:overload`
		function signature) back to Haxe source text for parser metadata storage.
	**/
	public static function metadataArgumentText(expression:Null<Expr>, minPrec:Int = 0):String
		return exprSourceText(expression, minPrec, true);

	/** Format a `MetadataEntry` as parser metadata text (`@name` or `@name(arg1, arg2)`). */
	static function formatMetadataEntry(entry:Null<MetadataEntry>):String {
		if (entry == null || entry.name == null || StringTools.trim(entry.name).length == 0)
			throw failure("metadata entry has no name");
		final params = entry.params == null ? [] : entry.params;
		if (params.length == 0)
			return "@" + entry.name;
		return "@" + entry.name + "(" + [for (param in params) metadataArgumentText(param)].join(", ") + ")";
	}

	static function exprSourceText(expression:Null<Expr>, minPrec:Int, forMetadata:Bool):String {
		final kindLabel = forMetadata ? "metadata argument" : "extractor";
		if (expression == null || expression.expr == null)
			throw failure(forMetadata ? "a metadata argument expression is missing" : "an extractor pattern is missing its extractor expression");
		final shape:ExprDef = expression.expr;
		var nodePrec = EXTRACTOR_PREC_PRIMARY;
		final rendered = switch shape {
			case EConst(CIdent(name)):
				if (HxRootedPath.isRooted(name))
					throw failure("rooted identifier `" + name + "` cannot appear in a " + kindLabel + " expression");
				name;
			case EConst(CInt(value, suffix)):
				if (value == null)
					throw failure("a " + kindLabel + " integer literal is missing its digits");
				if (StringTools.startsWith(value, "-"))
					nodePrec = EXTRACTOR_PREC_UNARY;
				suffix == null ? value : value + suffix;
			case EConst(CFloat(value, suffix)):
				if (value == null)
					throw failure("a " + kindLabel + " float literal is missing its digits");
				if (StringTools.startsWith(value, "-"))
					nodePrec = EXTRACTOR_PREC_UNARY;
				suffix == null ? value : value + suffix;
			case EConst(CString(value, kind)):
				quoteStringText(value, kind == SingleQuotes ? "'" : "\"");
			case EConst(CRegexp(pattern, options)):
				"~/" + escapeRegexPattern(pattern) + "/" + (options == null ? "" : options);
			case EField(owner, field, kind):
				nodePrec = EXTRACTOR_PREC_POSTFIX;
				exprSourceText(owner, EXTRACTOR_PREC_POSTFIX, forMetadata) + (kind == Safe ? "?." : ".") + field;
			case ECall(callee, arguments):
				if (arguments == null)
					throw failure("a " + kindLabel + " call is missing its argument list");
				nodePrec = EXTRACTOR_PREC_POSTFIX;
				exprSourceText(callee, EXTRACTOR_PREC_POSTFIX,
					forMetadata) + "(" + [for (argument in arguments) exprSourceText(argument, 0, forMetadata)].join(", ") + ")";
			case EParenthesis(inner):
				if (inner != null && inner.expr != null) switch (inner.expr) {
					case ECheckType(value, hint):
						"(" + exprSourceText(value, 0, forMetadata) + " : " + typeText(hint) + ")";
					case _:
						"(" + exprSourceText(inner, 0, forMetadata) + ")";
				} else "(" + exprSourceText(inner, 0, forMetadata) + ")";
			case EArray(array, index):
				nodePrec = EXTRACTOR_PREC_POSTFIX;
				exprSourceText(array, EXTRACTOR_PREC_POSTFIX, forMetadata)
				+ "["
				+ exprSourceText(index, 0, forMetadata)
				+ "]";
			case EArrayDecl(items):
				if (items == null)
					throw failure("a " + kindLabel + " array literal is missing its element list");
				"[" + [for (item in items) exprSourceText(item, 0, forMetadata)].join(", ") + "]";
			case EObjectDecl(fields):
				if (fields == null)
					throw failure("a " + kindLabel + " object literal is missing its field list");
				final entries = new Array<String>();
				for (field in fields) {
					if (field == null)
						throw failure("a " + kindLabel + " object field is missing");
					final key = field.quotes == Quoted ? quoteStringText(field.field, "\"") : field.field;
					entries.push(key + ": " + exprSourceText(field.expr, 0, forMetadata));
				}
				"{" + entries.join(", ") + "}";
			case EBinop(op, left, right):
				final token = binopToken(op);
				nodePrec = extractorBinopPrec(op);
				switch op {
					case OpInterval:
						exprSourceText(left, EXTRACTOR_PREC_POSTFIX, forMetadata) + token + exprSourceText(right, nodePrec + 1, forMetadata);
					case OpIn:
						exprSourceText(left, EXTRACTOR_PREC_POSTFIX, forMetadata)
						+ " "
						+ token
						+ " "
						+ exprSourceText(right, EXTRACTOR_PREC_TERNARY + 1, forMetadata);
					case _:
						final rightAssoc = isRightAssocExtractorBinop(op);
						final leftMin = rightAssoc || needsSamePrecLeftParens(op, left) ? nodePrec + 1 : nodePrec;
						final rightMin = rightAssoc ? nodePrec : nodePrec + 1;
						exprSourceText(left, leftMin, forMetadata) + " " + token + " " + exprSourceText(right, rightMin, forMetadata);
				}
			case EUnop(op, postFix, inner):
				if (op == OpSpread && postFix)
					throw failure("spread operator cannot be postfix");
				final token = unopText(op);
				if (postFix) {
					nodePrec = EXTRACTOR_PREC_POSTFIX;
					final nestedPostfix = inner != null && inner.expr != null && inner.expr.match(EUnop(_, true, _));
					final operand = nestedPostfix ? "(" + exprSourceText(inner, 0,
						forMetadata) + ")" : exprSourceText(inner, EXTRACTOR_PREC_POSTFIX, forMetadata);
					operand + token;
				} else {
					nodePrec = EXTRACTOR_PREC_UNARY;
					var operand = exprSourceText(inner, EXTRACTOR_PREC_UNARY, forMetadata);
					if (((op == OpNeg || op == OpDecrement) && StringTools.startsWith(operand, "-"))
						|| (op == OpIncrement && StringTools.startsWith(operand, "+")))
						operand = "(" + operand + ")";
					token + operand;
				}
			case ETernary(condition, whenTrue, whenFalse):
				nodePrec = EXTRACTOR_PREC_TERNARY;
				exprSourceText(condition, EXTRACTOR_PREC_TERNARY + 1, forMetadata)
				+ " ? "
				+ exprSourceText(whenTrue, 0, forMetadata)
				+ " : "
				+ exprSourceText(whenFalse, EXTRACTOR_PREC_TERNARY, forMetadata);
			case ECast(inner, hint):
				if (hint == null) {
					nodePrec = EXTRACTOR_PREC_UNARY;
					"cast " + exprSourceText(inner, EXTRACTOR_PREC_UNARY, forMetadata);
				} else {
					"cast(" + exprSourceText(inner, 0, forMetadata) + ", " + typeText(hint) + ")";
				}
			case ECheckType(inner, hint):
				"(" + exprSourceText(inner, 0, forMetadata) + " : " + typeText(hint) + ")";
			case EIs(inner, hint):
				nodePrec = EXTRACTOR_PREC_IS;
				exprSourceText(inner, EXTRACTOR_PREC_IS, forMetadata) + " is " + typeText(hint);
			case ENew(path, arguments):
				if (arguments == null)
					throw failure("a " + kindLabel + " constructor call is missing its argument list");
				"new "
				+ typePathText(path)
				+ "("
				+ [for (argument in arguments) exprSourceText(argument, 0, forMetadata)].join(", ") + ")";
			case EUntyped(inner) if (forMetadata):
				nodePrec = EXTRACTOR_PREC_UNARY;
				"untyped " + exprSourceText(inner, EXTRACTOR_PREC_UNARY, forMetadata);
			case EMeta(entry, inner) if (forMetadata):
				nodePrec = EXTRACTOR_PREC_UNARY;
				formatMetadataEntry(entry) + " " + exprSourceText(inner, EXTRACTOR_PREC_UNARY, forMetadata);
			case EBlock(entries):
				final rawEntries = entries == null ? [] : entries;
				if (rawEntries.length == 0) {
					"{}";
				} else {
					"{ " + [for (entry in rawEntries) blockStatementText(entry, forMetadata)].join(" ") + " }";
				}
			case EWhile(cond, body, normalWhile):
				nodePrec = EXTRACTOR_PREC_ASSIGN;
				if (normalWhile) "while (" + exprSourceText(cond, 0,
					forMetadata) + ") " + exprSourceText(body, 0,
						forMetadata) else "do " + exprSourceText(body, 0, forMetadata) + " while (" + exprSourceText(cond, 0, forMetadata) + ")";
			case EIf(cond, thenExpr, elseExpr):
				nodePrec = EXTRACTOR_PREC_ASSIGN;
				"if ("
				+ exprSourceText(cond, 0, forMetadata)
				+ ") "
				+ exprSourceText(thenExpr, 0, forMetadata)
				+ (elseExpr == null ? "" : " else " + exprSourceText(elseExpr, 0, forMetadata));
			case EFor(it, body):
				nodePrec = EXTRACTOR_PREC_ASSIGN;
				"for (" + exprSourceText(it, 0, forMetadata) + ") " + exprSourceText(body, 0, forMetadata);
			case ETry(body, catches):
				nodePrec = EXTRACTOR_PREC_ASSIGN;
				final catchParts = new Array<String>();
				if (catches != null)
					for (entry in catches) {
						if (entry == null || entry.name == null)
							throw failure("a " + kindLabel + " catch clause is incomplete");
						catchParts.push("catch (" + entry.name + (entry.type == null ? "" : ":" + typeText(entry.type)) + ") "
							+ exprSourceText(entry.expr, 0, forMetadata));
					}
				"try " + exprSourceText(body, 0, forMetadata) + (catchParts.length == 0 ? "" : " " + catchParts.join(" "));
			case EVars(vars):
				nodePrec = EXTRACTOR_PREC_ASSIGN;
				if (vars == null || vars.length == 0)
					throw failure("a " + kindLabel + " variable declaration has no bindings");
				final prefix = (vars[0] != null && vars[0].isStatic == true ? "static " : "")
					+ (vars[0] != null && vars[0].isFinal == true ? "final " : "var ");
				prefix + [
					for (v in vars) {
						if (v == null || v.name == null) throw failure("a " + kindLabel + " variable declaration is incomplete");
						v.name + (v.type == null ? "" : ":" + typeText(v.type)) + (v.expr == null ? "" : " = " + exprSourceText(v.expr, 0, forMetadata));
					}
				].join(", ");
			case EReturn(value):
				nodePrec = EXTRACTOR_PREC_ASSIGN;
				value == null ? "return" : "return " + exprSourceText(value, 0, forMetadata);
			case EBreak:
				"break";
			case EContinue:
				"continue";
			case EThrow(value):
				nodePrec = EXTRACTOR_PREC_ASSIGN;
				"throw " + exprSourceText(value, 0, forMetadata);
			case EFunction(kind, fn):
				nodePrec = EXTRACTOR_PREC_ASSIGN;
				if (fn == null)
					throw failure("a " + kindLabel + " function is missing its definition");
				final rawArgs = fn.args == null ? [] : fn.args;
				final renderedArgs = [
					for (arg in rawArgs) {if (arg == null) throw failure("a " + kindLabel + " function argument is missing");
						final metaPrefix = arg.meta != null
							&& arg.meta.length > 0 ? [for (m in arg.meta) formatMetadataEntry(m)].join(" ") + " " : "";
						metaPrefix
						+ (arg.opt == true ? "?" : "")
						+ arg.name
						+ (arg.type == null ? "" : ":" + typeText(arg.type))
						+ (arg.value == null ? "" : " = " + exprSourceText(arg.value, 0, forMetadata));
					}
				].join(", ");
				final isSimpleArrow = kind == FArrow
					&& (fn.params == null || fn.params.length == 0)
					&& fn.ret == null
					&& fn.expr != null
					&& fn.expr.expr != null
					&& !fn.expr.expr.match(EBlock(_));
				if (isSimpleArrow) {
					"(" + renderedArgs + ") -> " + exprSourceText(fn.expr, 0, forMetadata);
				} else {
					final head = switch kind {
						case null | FAnonymous | FArrow: "function";
						case FNamed(name, inlined): (inlined == true ? "inline " : "") + "function " + name;
					};
					final params = typeParameterText(fn.params, "function");
					final ret = fn.ret == null ? "" : ":" + typeText(fn.ret);
					final body = fn.expr == null ? "" : " " + exprSourceText(fn.expr, 0, forMetadata);
					head + params + "(" + renderedArgs + ")" + ret + body;
				}
			case _:
				throw failure((forMetadata ? "metadata argument expression `" : "extractor pattern expression `")
					+ Std.string(shape)
					+ "` has no parser form yet");
		};
		return nodePrec < minPrec ? "(" + rendered + ")" : rendered;
	}

	static function endsWithBlock(entry:Null<Expr>):Bool {
		if (entry == null || entry.expr == null)
			return false;
		return switch entry.expr {
			case EBlock(_) | ESwitch(_, _, _): true;
			case EWhile(_, body, true) | EFor(_, body): endsWithBlock(body);
			case EIf(_, thenExpr, elseExpr): endsWithBlock(elseExpr != null ? elseExpr : thenExpr);
			case ETry(body, catches): catches != null && catches.length > 0 ? endsWithBlock(catches[catches.length - 1].expr) : endsWithBlock(body);
			case EFunction(_, fn): fn != null && endsWithBlock(fn.expr);
			case _: false;
		};
	}

	static function blockStatementText(entry:Null<Expr>, forMetadata:Bool):String {
		final text = exprSourceText(entry, 0, forMetadata);
		return endsWithBlock(entry) ? text : text + ";";
	}

	static function escapeRegexPattern(pattern:Null<String>):String {
		if (pattern == null)
			throw failure("an extractor regular expression is missing its pattern");
		final out = new StringBuf();
		var backslashes = 0;
		for (index in 0...pattern.length) {
			final ch = pattern.charAt(index);
			switch ch {
				case "\\":
					backslashes++;
					out.add(ch);
				case "/":
					if (backslashes % 2 == 1)
						throw failure("extractor regular expression pattern cannot be represented as a regex literal");
					backslashes = 0;
					out.add("\\/");
				case "\n":
					backslashes = 0;
					out.add("\\n");
				case "\r":
					backslashes = 0;
					out.add("\\r");
				case "\t":
					backslashes = 0;
					out.add("\\t");
				case _:
					backslashes = 0;
					out.add(ch);
			}
		}
		if (backslashes % 2 == 1)
			throw failure("extractor regular expression pattern cannot end with an unescaped backslash");
		return out.toString();
	}

	static function quoteStringText(value:String, quote:String):String {
		final out = new StringBuf();
		out.add(quote);
		for (index in 0...value.length) {
			final ch = value.charAt(index);
			switch ch {
				case "\\":
					out.add("\\\\");
				case "\n":
					out.add("\\n");
				case "\r":
					out.add("\\r");
				case "\t":
					out.add("\\t");
				case _:
					if (ch == quote)
						out.add("\\" + quote)
					else
						out.add(ch);
			}
		}
		out.add(quote);
		return out.toString();
	}

	static function unopText(op:Unop):String {
		return switch op {
			case OpIncrement: "++";
			case OpDecrement: "--";
			case OpNot: "!";
			case OpNeg: "-";
			case OpNegBits: "~";
			case OpSpread: "...";
		};
	}

	static function tryCharCodePattern(owner:Null<Expr>, field:String):Null<HxSwitchPattern> {
		if (field != "code" || owner == null || owner.expr == null)
			return null;
		final shape:ExprDef = owner.expr;
		return switch shape {
			case EConst(CString(text, _)):
				if (text == null || text.length != 1)
					throw failure("a char-code pattern needs exactly one character");
				PInt(text.charCodeAt(0));
			case _:
				null;
		};
	}

	static function assignCapturePattern(left:Null<Expr>, inner:Null<Expr>):HxSwitchPattern {
		if (left == null || left.expr == null)
			throw failure("an assignment capture pattern has no target");
		final shape:ExprDef = left.expr;
		return switch shape {
			case EConst(CIdent(name)) if (!isConstructorName(name)):
				PCapture(identifier(name), patternOf(inner));
			case _:
				throw failure("an assignment capture pattern requires a lower-case binding name");
		};
	}

	/** The parser flattens `a | b | c` into one or-pattern; a parenthesized one stays nested. */
	static function alternatives(pattern:Null<Expr>):Array<HxSwitchPattern> {
		if (pattern == null || pattern.expr == null)
			throw failure("a case pattern is missing");
		final shape:ExprDef = pattern.expr;
		return switch shape {
			case EBinop(OpOr, left, right): alternatives(left).concat(alternatives(right));
			case _: [patternOf(pattern)];
		};
	}

	static function isConstructorName(name:String):Bool {
		final first = name == null || name.length == 0 ? 0 : name.charCodeAt(0);
		return first >= "A".code && first <= "Z".code;
	}

	static function patternPath(expression:Null<Expr>):String {
		if (expression == null || expression.expr == null)
			throw failure("a case pattern name must be a dotted path");
		final shape:ExprDef = expression.expr;
		return switch shape {
			case EConst(CIdent(name)): identifier(name);
			case EField(owner, field, kind):
				if (kind == Safe)
					throw failure("safe navigation cannot be used in a case pattern path");
				patternPath(owner) + "." + identifier(field);
			case _: throw failure("a case pattern name must be a dotted path");
		};
	}

	static function integerPattern(written:String, negated:Bool):HxSwitchPattern {
		if (written == null || written.length == 0)
			throw failure("an integer case pattern is empty");
		if (negated && StringTools.startsWith(written, "-"))
			throw failure("integer case pattern `" + written + "` cannot be negated twice");
		final text = negated ? "-" + written : written;
		return switch integerConstant(text) {
			case EInt(value): PInt(value);
			case EFloat(value):
				final cleaned = StringTools.replace(written, "_", "");
				final negative = negated || StringTools.startsWith(cleaned, "-");
				final magnitude = StringTools.startsWith(cleaned, "-") ? cleaned.substr(1) : cleaned;
				PFloat(HxFloatPatternText.of(magnitude, Math.abs(value), negative));
			case _:
				throw failure("the integer case pattern `" + written + "` is not a number");
		};
	}

	static function floatPattern(written:String, negated:Bool):HxSwitchPattern {
		if (written == null || written.length == 0)
			throw failure("a float case pattern is empty");
		final cleaned = StringTools.replace(written, "_", "");
		final startsNegative = StringTools.startsWith(cleaned, "-");
		if (negated && startsNegative)
			throw failure("float case pattern `" + written + "` cannot be negated twice");
		final negative = negated || startsNegative;
		final magnitude = startsNegative ? cleaned.substr(1) : cleaned;
		if (!isValidUnsignedFloatText(magnitude))
			throw failure("float case pattern `" + written + "` is not a valid Float");
		final parsed = Std.parseFloat(magnitude);
		if (Math.isNaN(parsed))
			throw failure("float case pattern `" + written + "` is not a valid Float");
		return PFloat(HxFloatPatternText.of(magnitude, parsed, negative));
	}

	static function isValidUnsignedFloatText(text:String):Bool {
		if (text == null || text.length == 0)
			return false;
		var index = 0;
		var sawDigit = false;
		while (index < text.length && isAsciiDigit(text.charCodeAt(index))) {
			sawDigit = true;
			index++;
		}
		if (index < text.length && text.charCodeAt(index) == ".".code) {
			index++;
			while (index < text.length && isAsciiDigit(text.charCodeAt(index))) {
				sawDigit = true;
				index++;
			}
		}
		if (!sawDigit)
			return false;
		if (index < text.length && (text.charCodeAt(index) == "e".code || text.charCodeAt(index) == "E".code)) {
			index++;
			if (index < text.length && (text.charCodeAt(index) == "+".code || text.charCodeAt(index) == "-".code))
				index++;
			var sawExpDigit = false;
			while (index < text.length && isAsciiDigit(text.charCodeAt(index))) {
				sawExpDigit = true;
				index++;
			}
			if (!sawExpDigit)
				return false;
		}
		return index == text.length;
	}

	static inline function isAsciiDigit(code:Int):Bool
		return code >= "0".code && code <= "9".code;

	/**
		An inline markup literal: `@:markup` on the string of its source text, as Haxe 4.3.7's parser
		gives it (`parser.ml` `handle_xml_literal`). The parser keeps it as expression metadata whose
		name keeps its colon (`HxParser.parseMarkupLiteral`); this is that exact form, so a literal a
		macro returns unchanged types as the written one.
	**/
	function markup(entry:MetadataEntry, inner:Expr, ?range:HxSourceRange):HxExpr {
		if (entry.params != null && entry.params.length != 0)
			throw failure("`@:markup` with arguments is not imported yet; the parser gives a markup literal none");
		return switch inner == null ? null : inner.expr {
			case EConst(CString(text, _)):
				ECall(EIdent("__hxhx_expr_meta"), [EString(":markup"), EString(""), EString(text, null, rangeOf(inner))], range);
			case _:
				throw failure("`@:markup` on an expression that is not a string is not imported yet");
		};
	}

	/** The parser keeps `Owner` in `Owner.field` as a plain identifier, never as an enum value. */
	function fieldOwner(owner:Expr):HxExpr {
		if (owner == null || owner.expr == null)
			throw failure("a field access has no owner");
		return switch owner.expr {
			case EConst(constant): constantOf(constant, true, rangeOf(owner));
			case _: convert(owner, false);
		};
	}

	/**
		Import an unsuffixed `CInt` with the parser's classification
		(`HxIntegerLiteral`). A macro can build `CInt("2147483648")` or
		`CInt("-2147483649")`; upstream types such a value as Float, so it
		imports as `EFloat`. A hex literal keeps its 32-bit bits, and a wider
		one is rejected as upstream rejects it.
	**/
	static function integerConstant(written:String, ?range:HxSourceRange):HxExpr {
		final text = StringTools.replace(written, "_", "");
		final negative = StringTools.startsWith(text, "-");
		final magnitude = negative ? text.substr(1) : text;
		if (StringTools.startsWith(magnitude, "0x") || StringTools.startsWith(magnitude, "0X")) {
			final value = HxIntegerLiteral.hexadecimal(magnitude);
			if (value == null)
				throw failure("integer literal `" + written + "` is an invalid hexadecimal integer");
			// Negate within 32 bits: `-0x80000000` stays the minimum Int (a native host
			// with wider integers must not produce 2147483648).
			return EInt(negative && value != -2147483647 - 1 ? -value : value, range);
		}
		if (negative && magnitude == "2147483648")
			return EInt(-2147483647 - 1, range);
		final value = HxIntegerLiteral.decimal(magnitude);
		if (value != null)
			return EInt(negative ? -value : value, range);
		if (!HxIntegerLiteral.isDecimalDigits(magnitude))
			throw failure("integer literal `" + written + "` is not a valid Int");
		final number = Std.parseFloat(magnitude);
		return EFloat(negative ? -number : number, range);
	}

	/**
		Import a suffixed `CInt(raw, suffix)` (such as `7i32`, `0xFFFFFFFFi64`, `0xFFFFFFFFu32`)
		into the parser's `__hxhx_int_literal(raw, suffix)` marker so `MacroSyntaxExport ->
		MacroSyntaxImport` round-trips identically and `TyperStage` types the suffix accurately.
	**/
	static function suffixedIntegerConstant(written:String, suffix:String, ?range:HxSourceRange):HxExpr {
		if (written == null || written.length == 0)
			throw failure("suffixed integer literal is empty");
		if (suffix.length == 0)
			throw failure("integer literal suffix is empty");
		final cleaned = StringTools.replace(written, "_", "");
		final magnitude = StringTools.startsWith(cleaned, "-") ? cleaned.substr(1) : cleaned;
		final valid = if (StringTools.startsWith(magnitude, "0x") || StringTools.startsWith(magnitude, "0X")) {
			isHexDigits(magnitude.substr(2));
		} else {
			HxIntegerLiteral.isDecimalDigits(magnitude);
		};
		if (!valid)
			throw failure("integer literal `" + written + "` is not a valid Int");
		return ECall(EIdent("__hxhx_int_literal"), [EString(cleaned), EString(suffix)], range);
	}

	static function isHexDigits(digits:String):Bool {
		if (digits == null || digits.length == 0)
			return false;
		for (index in 0...digits.length) {
			final code = digits.charCodeAt(index);
			final ok = (code >= "0".code && code <= "9".code)
				|| (code >= "a".code && code <= "f".code)
				|| (code >= "A".code && code <= "F".code);
			if (!ok)
				return false;
		}
		return true;
	}

	/**
		Import a suffixed `CFloat(raw, suffix)` (such as `7.0f64`, `.0f64`, `7e+0f64`) into the
		parser's `__hxhx_float_literal(raw, suffix)` marker so round-trip and `TyperStage` typing
		match `HxParser`.
	**/
	static function suffixedFloatConstant(written:String, suffix:String, ?range:HxSourceRange):HxExpr {
		if (written == null || written.length == 0)
			throw failure("suffixed float literal is empty");
		if (suffix.length == 0)
			throw failure("float literal suffix is empty");
		final cleaned = StringTools.replace(written, "_", "");
		final magnitude = StringTools.startsWith(cleaned, "-") ? cleaned.substr(1) : cleaned;
		if (!isValidUnsignedFloatText(magnitude) || Math.isNaN(Std.parseFloat(cleaned)))
			throw failure("float literal `" + written + "` is not a valid Float");
		return ECall(EIdent("__hxhx_float_literal"), [EString(cleaned), EString(suffix)], range);
	}

	/** Match the parser: `true`, `false`, `null`, `this`, `super` are literals; `Upper` names alone are enum values. */
	function constantOf(constant:Constant, fieldOwner:Bool, ?range:HxSourceRange):HxExpr {
		return switch constant {
			case CInt(text, suffix):
				suffix != null ? suffixedIntegerConstant(text, suffix, range) : integerConstant(text, range);
			case CFloat(text, suffix):
				if (suffix != null)
					return suffixedFloatConstant(text, suffix, range);
				final cleaned = text == null ? "" : StringTools.replace(text, "_", "");
				final value = Std.parseFloat(cleaned);
				if (Math.isNaN(value))
					throw failure("float literal `" + text + "` is not a valid Float");
				EFloat(value, range);
			case CString(text, kind):
				if (kind == SingleQuotes && singleQuotedOut != null && range != null && !range.isUnknown() && range.max > range.min)
					singleQuotedOut.set(range.file + ":" + range.min + ":" + range.max, text);
				if (kind == SingleQuotes && text != null && text.indexOf("$") >= 0)
					return HxParser.parseInterpolatedString(text, range != null
						&& range.file.length > 0 ? range.file : positions.getFile(), range);
				EString(text, null, range);
			case CRegexp(pattern, options):
				ENew("EReg", [EString(pattern, null, range), EString(options, null, range)], range);
			case CIdent(name):
				switch name {
					case "null": ENull;
					case "true": EBool(true, range);
					case "false": EBool(false, range);
					case "this": EThis;
					case "super": ESuper;
					case _: !fieldOwner && isEnumValueName(identifier(name)) ? EEnumValue(name, range) : EIdent(name, range);
				}
		};
	}

	/** Same rule as `HxParser` for a standalone identifier that is not followed by `.`. */
	static function isEnumValueName(name:String):Bool {
		if (name.length == 0 || name.indexOf("_") >= 0)
			return false;
		final first = name.charCodeAt(0);
		if (!(first >= "A".code && first <= "Z".code))
			return false;
		for (index in 0...name.length) {
			final code = name.charCodeAt(index);
			if (code >= "a".code && code <= "z".code)
				return true;
		}
		return false;
	}

	function declaration(variable:Var, owner:Expr):HxExpr {
		final metadata = if (variable.meta != null && variable.meta.length > 0) {
			[for (entry in variable.meta) formatMetadataEntry(entry)];
		} else {
			null;
		};
		final restored = positions.resolve(variable.namePos);
		final declared = restored == null ? position(owner) : restored;
		return HxExprVarDecl.make(identifier(variable.name), variable.type == null ? "" : typeText(variable.type), optional(variable.expr), declared,
			variable.isFinal == true, variable.isStatic == true, metadata);
	}

	function sourceFunction(kind:Null<FunctionKind>, body:Function, statement:Bool, expression:Expr):HxExpr {
		if (body == null)
			throw failure("a function has no definition");
		if (body.expr == null)
			throw failure("a local function has no body");
		final generics = body.params == null
			|| body.params.length == 0 ? HxSourceFunctionGenerics.empty() : new HxSourceFunctionGenerics(MacroTypeSyntaxImport.typeParameters(body.params,
				formatMetadataEntry));
		final sourceKind = kind == null ? HxSourceFunctionKind.Anonymous : functionKind(kind);
		final placement:HxSourceFunctionPlacement = switch sourceKind {
			case Named(_, _) if (statement): Declaration;
			case _: Value;
		};
		final names = new Array<String>();
		final parameters = new Array<HxLambdaParameter>();
		final defaults = new Array<HxExpr>();
		final arguments:Array<FunctionArg> = body.args == null ? [] : body.args;
		for (argument in arguments) {
			if (argument.meta != null && argument.meta.length != 0)
				throw failure("metadata on parameter `" + argument.name + "` is not imported yet");
			final rest = restElement(argument.type);
			final isRest = rest != null && argument.opt != true;
			final written = isRest ? (MacroTypeSyntaxImport.isMonoPlaceholder(rest) ? null : rest) : argument.type;
			final hasDefault = argument.value != null;
			// Export marks a defaulted arrow parameter optional, as upstream does; only the default is written.
			final optional = !isRest && argument.opt == true && !(sourceKind == Arrow && hasDefault);
			names.push(identifier(argument.name));
			parameters.push({
				typeHint: written == null ? null : typeText(written),
				isOptional: optional,
				isRest: isRest,
				hasDefault: hasDefault
			});
			if (hasDefault)
				defaults.push(convert(argument.value, false));
		}
		final facts = new HxSourceFunction({
			kind: sourceKind,
			placement: placement,
			arguments: names,
			signature: new HxLambdaSignature(parameters, body.ret == null ? null : typeText(body.ret)),
			generics: generics
		});
		return ESourceFunction(facts, convert(body.expr, false), defaults, position(expression));
	}

	static function functionKind(kind:FunctionKind):HxSourceFunctionKind {
		return switch kind {
			case FAnonymous: Anonymous;
			case FNamed(name, inlined): Named(name, inlined == true);
			case FArrow: Arrow;
		};
	}

	/** `haxe.Rest<T>` on a parameter is the written `...name:T` form. */
	static function restElement(type:Null<ComplexType>):Null<ComplexType> {
		final path = switch type {
			case null: return null;
			case TPath(value): value;
			case _: return null;
		};
		final pack = path.pack;
		final params = path.params;
		if (path.name != "Rest" || path.sub != null || pack == null || pack.length != 1 || pack[0] != "haxe" || params == null || params.length != 1)
			return null;
		return switch params[0] {
			case TPType(element): element;
			case TPExpr(_): null;
		};
	}

	/**
		A loop whose head is `name in iterable` or `key => value in iterable`, with plain names
		(not reserved literal/receiver keywords), is the parser's `ESourceFor`. Upstream parses any
		other head expression (`for (0) "body"`), and the parser keeps it as
		`__hxhx_for_expression(iterator, body)`.
	**/
	function sourceFor(iterator:Expr, body:Expr, expression:Expr):HxExpr {
		if (iterator == null)
			throw failure("a for loop has no iterator");
		switch iterator.expr {
			case EBinop(OpIn, binding, iterable) if (isLoopName(binding)):
				return ESourceFor(Value(loopName(binding)), convert(iterable, false), convert(body, false), position(expression));
			case EBinop(OpArrow, _, null):
			case EBinop(OpArrow, key, {expr: EBinop(OpIn, value, iterable)}) if (isLoopName(key) && isLoopName(value)):
				return ESourceFor(KeyValue(loopName(key), loopName(value)), convert(iterable, false), convert(body, false), position(expression));
			case _:
		}
		return ECall(EIdent("__hxhx_for_expression"), [convert(iterator, false), convert(body, false)], rangeOf(expression));
	}

	static function isLoopName(binding:Null<Expr>):Bool {
		if (binding == null || binding.expr == null)
			return false;
		final shape:ExprDef = binding.expr;
		return switch shape {
			case EConst(CIdent(name)):
				name != null
				&& name.length > 0
				&& name != "true"
				&& name != "false"
				&& name != "null"
				&& name != "this"
				&& name != "super";
			case _:
				false;
		};
	}

	static function loopName(binding:Expr):String {
		if (binding == null)
			throw failure("a for loop binding is missing");
		final shape:ExprDef = binding.expr;
		return switch shape {
			case EConst(CIdent(name)): identifier(name);
			case _: throw failure("a for loop binding must be an identifier");
		};
	}

	static function binopToken(op:Binop):String {
		return switch op {
			case OpAdd: "+";
			case OpMult: "*";
			case OpDiv: "/";
			case OpSub: "-";
			case OpAssign: "=";
			case OpEq: "==";
			case OpNotEq: "!=";
			case OpGt: ">";
			case OpGte: ">=";
			case OpLt: "<";
			case OpLte: "<=";
			case OpAnd: "&";
			case OpOr: "|";
			case OpXor: "^";
			case OpBoolAnd: "&&";
			case OpBoolOr: "||";
			case OpShl: "<<";
			case OpShr: ">>";
			case OpUShr: ">>>";
			case OpMod: "%";
			case OpAssignOp(inner):
				switch inner {
					case OpAssignOp(_) | OpAssign | OpEq | OpNotEq | OpGt | OpGte | OpLt | OpLte | OpBoolAnd | OpBoolOr | OpInterval | OpArrow | OpIn:
						throw failure("operator " + binopToken(inner) + " has no compound assignment form");
					case _:
						binopToken(inner) + "=";
				}
			case OpInterval: "...";
			case OpArrow: "=>";
			case OpIn: "in";
			case OpNullCoal: "??";
		};
	}

	static function unop(op:Unop):HxUnaryOperator {
		return switch op {
			case OpIncrement: Increment;
			case OpDecrement: Decrement;
			case OpNot: LogicalNot;
			case OpNeg: Negate;
			case OpNegBits: BitwiseNot;
			case OpSpread: throw failure("spread operator must be handled before unary conversion");
		};
	}

	/** Print a type in the parser's stored annotation form (no spaces). */
	public static function typeText(type:ComplexType):String {
		if (type == null)
			throw failure("a required type is missing");
		return switch type {
			case TPath(path):
				typePathText(path);
			case TFunction(arguments, result):
				final printed = [for (argument in arguments) typeText(argument)];
				final simple = arguments.length == 1 && switch arguments[0] {
					case TFunction(_, _) | TNamed(_, _) | TOptional(_): false;
					case _: true;
				};
				final resultText = switch result {
					case TFunction(_, _): "(" + typeText(result) + ")";
					case _: typeText(result);
				};
				(simple ? printed[0] : "(" + printed.join(",") + ")") + "->" + resultText;
			case TParent(inner):
				"(" + typeText(inner) + ")";
			case TOptional(inner):
				"?" + typeText(inner);
			case TNamed(name, TOptional(inner)):
				"?" + name + ":" + typeText(inner);
			case TNamed(name, inner):
				name + ":" + typeText(inner);
			case TIntersection(members):
				[for (member in members) typeText(member)].join("&");
			case TAnonymous(fields):
				// Haxe has two structure forms, and one structure cannot mix them (`HxTypedefParser`).
				declarationForm(fields) ? "{" + [for (field in fields) declarationField(field)].join("") + "}" : "{" +
				[for (field in fields) anonymousField(field)].join(",") + "}";
			case TExtend(paths, fields):
				final bases = paths == null ? [] : [for (path in paths) ">" + typePathText(path)];
				final extra = fields == null ? [] : fields;
				if (bases.length == 0) typeText(TAnonymous(extra)) else if (extra.length == 0) "{" + bases.join(",") + "}" else if (declarationForm(extra)) "{"
					+ bases.join(",")
					+ ","
					+ [for (field in extra) declarationField(field)].join("") + "}" else "{"
					+ bases.join(",")
					+ ","
					+ [for (field in extra) anonymousField(field)].join(",") + "}";
		};
	}

	/**
		Whether a structure needs the declaration form (`{var x:Int;function f():Void;}`): a method
		field, a property, or an access keyword (`public`, `private`, `final`) cannot be written in
		the short form (`{x:Int,?y:String}`). Upstream's parser reads a structure body as class fields
		(`parse_class_fields true`, `src/syntax/grammar.mly` lines 688-698 in Haxe 4.3.7), so a method
		field is `FFun` with no body (`parse_function_field`, lines 905-920).
	**/
	static function declarationForm(fields:Array<Field>):Bool {
		for (field in fields) {
			if (field.access != null && field.access.length != 0)
				return true;
			switch field.kind {
				case FFun(_) | FProp(_, _, _, _):
					return true;
				case FVar(_, _):
			}
		}
		return false;
	}

	/** One declaration-form structure field in the parser's stored form, ending with `;`. */
	static function declarationField(field:Field):String {
		var optional = false;
		final annotations = new Array<String>();
		if (field.meta != null)
			for (entry in field.meta) {
				if (entry.params != null && entry.params.length != 0)
					throw failure("metadata with arguments on structure field `" + field.name + "` is not imported yet");
				if (entry.name == ":optional")
					optional = true;
				else
					annotations.push("@" + entry.name);
			}
		var visibility = "";
		var isFinal = false;
		if (field.access != null)
			for (access in field.access)
				switch access {
					case APublic:
						visibility = "public";
					case APrivate:
						visibility = "private";
					case AFinal:
						isFinal = true;
					case _:
						throw failure("access modifier " + access + " on structure field `" + field.name + "` is not imported yet");
				}
		final prefix = [
			for (text in annotations.concat(visibility.length == 0 ? [] : [visibility]))
				text + " "
		].join("");
		return prefix + switch field.kind {
			// An optional field is stored as `var?x:Int;`, the parser's form of `var ?x:Int;`.
			case FVar(type, null) if (type != null):
				(isFinal ? "final" : "var") + (optional ? "?" : " ") + field.name + ":" + typeText(type) + ";";
			case FProp("default", "never", type, null) if (type != null && isFinal):
				"final"
				+ (optional ? "?" : " ")
				+ field.name
				+ ":"
				+ typeText(type)
				+ ";";
			case FProp(get, set, type, null) if (type != null && !isFinal):
				"var"
				+ (optional ? "?" : " ")
				+ field.name
				+ "("
				+ get
				+ ","
				+ set
				+ "):"
				+ typeText(type)
				+ ";";
			case FFun(fn) if (!isFinal && !optional):
				if (fn.expr != null)
					throw failure("structure method `" + field.name + "` has a body");
				if (fn.ret == null)
					throw failure("structure method `" + field.name + "` has no return type");
				"function "
				+ field.name
				+ typeParameterText(fn.params, field.name)
				+ "("
				+ [for (argument in fn.args) methodArgumentText(argument, field.name)].join(",")
					+ "):"
					+ typeText(fn.ret)
					+ ";";
			case _:
				throw failure("structure field `" + field.name + "` is not a typed variable, property, or method declaration");
		};
	}

	static function methodArgumentText(argument:FunctionArg, owner:String):String {
		if (argument.meta != null && argument.meta.length != 0)
			throw failure("metadata on an argument of structure method `" + owner + "` is not imported yet");
		if (argument.value != null)
			throw failure("a default value on an argument of structure method `" + owner + "` is not imported yet");
		if (argument.type == null)
			throw failure("an argument of structure method `" + owner + "` has no type");
		return (argument.opt == true ? "?" : "") + argument.name + ":" + typeText(argument.type);
	}

	static function typeParameterText(parameters:Null<Array<TypeParamDecl>>, owner:String):String {
		if (parameters == null || parameters.length == 0)
			return "";
		return "<" + [
			for (parameter in parameters) {
				if ((parameter.params != null && parameter.params.length != 0)
					|| (parameter.meta != null && parameter.meta.length != 0)) throw failure("a type parameter of structure method `" + owner
						+ "` has parameters or metadata, which are not imported yet");
				final constraints = parameter.constraints == null ? [] : parameter.constraints;
				parameter.name + (constraints.length == 0 ? "" : ":"
					+ (constraints.length == 1 ? typeText(constraints[0]) : "("
						+ [for (constraint in constraints) typeText(constraint)].join("&") + ")")) + (parameter.defaultType == null ? "" : "="
					+ typeText(parameter.defaultType));
			}
		].join(",") + ">";
	}

	static function anonymousField(field:Field):String {
		if (field.access != null && field.access.length != 0)
			throw failure("access modifiers on structure field `" + field.name + "` are not imported yet");
		var optional = false;
		if (field.meta != null)
			for (entry in field.meta) {
				if (entry.name == ":optional" && (entry.params == null || entry.params.length == 0))
					optional = true;
				else
					throw failure("metadata on structure field `" + field.name + "` is not imported yet");
			}
		return switch field.kind {
			case FVar(type, null) if (type != null):
				(optional ? "?" : "") + field.name + ":" + typeText(type);
			case _:
				throw failure("structure field `" + field.name + "` is not a plain typed variable");
		};
	}

	public static function typePathText(path:TypePath):String {
		if (path == null || path.name == null || path.name.length == 0)
			throw failure("a type path has no name");
		final segments = path.pack == null ? [] : [for (segment in path.pack) identifier(segment)];
		segments.push(identifier(path.name));
		if (path.sub != null)
			segments.push(path.sub);
		final parameters = path.params == null ? [] : path.params;
		if (parameters.length == 0)
			return segments.join(".");
		return segments.join(".") + "<" + [
			for (parameter in parameters)
				switch parameter {
					case TPType(type):
						typeText(type);
					case TPExpr(expr):
						final literal = HxConstTypeParam.fromMacroExpr(expr);
						if (literal == null)
							throw failure("non-constant expression type parameters are not imported yet");
						literal;
				}
		].join(",") + ">";
	}

	/**
		A name from a macro result, refused when no source text could spell it.

		The compiler's rooted paths start with `HxRootedPath.PREFIX` (`::Std`); a result such as
		`$i{"::Std"}` must not reach the typer as one. Upstream reports it as an unknown identifier.
	**/
	static function identifier(name:String):String {
		if (HxRootedPath.isRooted(name))
			throw failure("`" + name + "` is not a valid identifier");
		return name;
	}

	static function failure(message:String):String
		return "macro syntax import: " + message;
}
