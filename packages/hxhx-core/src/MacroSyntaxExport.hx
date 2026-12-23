import haxe.macro.Expr;

/**
	Convert the authored argument syntax of one macro call (`HxExpr`) to `haxe.macro.Expr`.

	When hxhx runs a project expression macro, the macro must see the syntax the author wrote,
	not a typed or lowered form. For example `Identity.preserve(function(label:String):String {
	{ return label; } })` gives the macro an `EFunction(FAnonymous, ...)` whose body is an
	`EBlock` that contains the nested `EBlock`. The parser keeps that structure as
	`ESourceFunction` and `ESourceGroup`; this exporter maps it to the public enum.

	Positions:
	- Admitted nodes (the 7 D9 constructors plus the 19 Group B parse-produced constructors)
	  own an exact `HxSourceRange` (`{file, min, max}` in original-source Unicode code points,
	  exclusive end) and fail export by node name when their range is missing or unknown.
	- Legacy positioned nodes (`ESourceGroup`, `ESourceFunction`, `EWhile`, etc.) export their
	  zero-width `HxPos` start.
	- Kinds not yet admitted (singletons `ENull`/`EThis`/`ESuper` awaiting D2, plus non-parse or
	  raw nodes) are listed explicitly in `inheritsParentPosition` (Contract C1 in
	  `docs/00-project/MACRO_SOURCE_POSITIONS_PLAN.md`) and inherit their nearest enclosing node's
	  position until later PRs admit them and remove that list.
	- An argument whose root has neither an admitted range nor a known `HxPos` fails explicitly.

	Failure policy: syntax that has no public macro form in this exporter (pattern switches,
	comprehensions, unparsed raw text, lowered sequences without source groups) throws a
	message that starts with `macro syntax export:`. It is never flattened to source text.
**/
class MacroSyntaxExport {
	final positions:MacroSyntaxPositions;
	final splice:Null<MacroSyntaxSpliceHook>;
	final inMacroQuote:Bool;
	final ignoreOwnPositions:Bool;
	final typeSplice:Null<String->String>;

	/**
		`splice` is consulted before every node. A macro quotation (`macro ...`) passes one that
		recognizes the parser's splice markers (`$i{}`, `$e{}`, ...) and returns the public form
		of a hole; it returns null for ordinary syntax. Macro arguments pass none: a marker there
		is a parse error upstream and is exported as the identifier the parser produced.

		`inMacroQuote` tells deferred sub-parses (such as switch extractor expressions stored as
		source text) whether macro reification splices are active. `ignoreOwnPositions` forces
		every exported node to inherit the caller's position instead of exporting node-local
		`HxPos` offsets, which is required when re-parsing a 0-based source slice.
		`typeSplice`, when supplied by `MacroReificationLowering`, rewrites `$name` complex-type
		splices inside type annotations (for example `(null : $ct)`) into type-hole placeholders.
	**/
	public function new(positions:MacroSyntaxPositions, ?splice:MacroSyntaxSpliceHook, inMacroQuote:Bool = false, ignoreOwnPositions:Bool = false,
			?typeSplice:String->String) {
		if (positions == null)
			throw "macro syntax export requires call positions";
		this.positions = positions;
		this.splice = splice;
		this.inMacroQuote = inMacroQuote;
		this.ignoreOwnPositions = ignoreOwnPositions;
		this.typeSplice = typeSplice;
	}

	/**
		Export quoted syntax. Unlike an argument, a quote (`macro 1 + 2`) owns no position of its
		own; `inherited` is the position every quoted node without one receives, usually that of
		the statement containing the quote.
	**/
	public function quotation(expression:HxExpr, inherited:Position):Expr
		return convert(expression, inherited);

	/** Export the argument at `index`; its root syntax must own a known source range or start position. */
	public function argument(expression:HxExpr, index:Int, ?fallbackRange:HxSourceRange):Expr {
		if (expression == null)
			throw failure("argument " + index + ": missing expression");
		final admitted = admittedRange(expression);
		if (admitted != null) {
			if (admitted.range == null || admitted.range.isUnknown())
				throw failure("argument " + index + ": " + admitted.name + " has no recorded source position");
			return convert(expression, positions.exportRange(admitted.range));
		}
		final own = ownPosition(expression);
		if (own != null)
			return convert(expression, positions.export(own));
		if (fallbackRange != null && !fallbackRange.isUnknown() && inheritsParentPosition(expression))
			return convert(expression, positions.exportRange(fallbackRange));
		throw failure("argument "
			+ index
			+ " has no recorded source position; only syntax that starts a group, function, loop, branch,"
			+ " parenthesis, declaration, literal, identifier, array, or call owns one");
	}

	/** Export one parsed `switch` case pattern using `position` for every generated node. */
	public function switchPattern(pattern:HxSwitchPattern, position:Position):Expr
		return patternExpr(pattern, position);

	function convert(expression:HxExpr, inherited:Position):Expr {
		if (expression == null)
			throw failure("missing expression");
		if (ignoreOwnPositions)
			return {expr: definition(expression, inherited), pos: inherited};
		final admitted = admittedRange(expression);
		if (admitted != null) {
			if (admitted.range != null && !admitted.range.isUnknown()) {
				final position = positions.exportRange(admitted.range);
				return {expr: definition(expression, position), pos: position};
			}
			if (splice != null) {
				final spliced = splice(expression, value -> child(value, inherited));
				if (spliced != null)
					return {expr: spliced, pos: inherited};
			}
			throw failure(admitted.name + " has no recorded source position");
		}
		final own = ownPosition(expression);
		if (own != null) {
			final position = positions.export(own);
			return {expr: definition(expression, position), pos: position};
		}
		if (inheritsParentPosition(expression))
			return {expr: definition(expression, inherited), pos: inherited};
		// Remaining non-admitted `ownPosition` nodes whose legacy `HxPos` is unknown (for example an
		// empty synthetic `ESourceGroup([], HxPos.unknown())`) also inherit `inherited` until later
		// migration steps admit them to `HxSourceRange`.
		return {expr: definition(expression, inherited), pos: inherited};
	}

	/** Expression metadata arguments as written (`Off`, `a, f(b, c)`), split at top-level commas outside string literals. */
	static function metadataArguments(text:String):Array<HxExpr> {
		final parts = new Array<String>();
		var depth = 0;
		var quote = 0;
		var escaped = false;
		var start = 0;
		for (index in 0...text.length) {
			final code = StringTools.fastCodeAt(text, index);
			if (quote != 0) {
				if (escaped) {
					escaped = false;
				} else if (code == "\\".code) {
					escaped = true;
				} else if (code == quote) {
					quote = 0;
				}
				continue;
			}
			if (code == "\"".code || code == "'".code) {
				quote = code;
			} else if (code == "(".code || code == "[".code || code == "{".code) {
				depth++;
			} else if (code == ")".code || code == "]".code || code == "}".code) {
				if (depth > 0)
					depth--;
			} else if (code == ",".code && depth == 0) {
				parts.push(text.substring(start, index));
				start = index + 1;
			}
		}
		parts.push(text.substr(start));
		return [
			for (part in parts)
				if (StringTools.trim(part).length > 0) HxParser.parseCompleteExprText(StringTools.trim(part))
		];
	}

	function child(expression:HxExpr, position:Position):Expr
		return convert(expression, position);

	function optionalChild(expression:Null<HxExpr>, position:Position):Null<Expr>
		return expression == null ? null : convert(expression, position);

	function definition(expression:HxExpr, position:Position):ExprDef {
		if (splice != null) {
			final spliced = splice(expression, value -> child(value, position));
			if (spliced != null)
				return spliced;
		}
		return switch expression {
			case EPrivateAccess(_, _) | EParenthesized(_, _) | ESourceGroup(_, _) | ESourceFunction(_, _, _, _) | ESourceIf(_, _, _, _) |
				ESourceFor(_, _, _, _) | ESourceTry(_, _, _) | HxExpr.EThrow(_, _) | HxExpr.EWhile(_, _, _, _, _):
				final converted = HxSourceMacroSyntax.definition(expression, value -> child(value, position), hint -> typeOrNull(hint, position),
					writtenMetadata, position);
				if (converted == null)
					throw failure("authored control syntax has no public macro form");
				converted;
			case EDiscardThen(_, _) | ELoweredControl(_, _, _, _):
				throw failure(HxMacroBlockBoundary.missingSourceGroup);
			case ENull:
				EConst(CIdent("null"));
			case EBool(value):
				EConst(CIdent(value ? "true" : "false"));
			case EString(value, true):
				EConst(CString(value, SingleQuotes));
			case EString(value, _):
				EConst(CString(value, DoubleQuotes));
			case ERegexLiteral(pattern, flags):
				EConst(CRegexp(pattern, flags));
			case EInt(value):
				EConst(CInt(Std.string(value), null));
			case EFloat(value):
				EConst(CFloat(Std.string(value), null));
			case EEnumValue(name) | EIdent(name):
				EConst(CIdent(name));
			case EThis:
				EConst(CIdent("this"));
			case ESuper:
				EConst(CIdent("super"));
			case EField(owner, field):
				EField(child(owner, position), field, Normal);
			case ENullSafeField(owner, field):
				EField(child(owner, position), field, Safe);
			case ECall(EIdent("__hxhx_spread"), [inner]):
				EUnop(OpSpread, false, child(inner, position));
			case ECall(EIdent("__hxhx_int_literal"), [EString(raw), EString(suffix)]):
				EConst(CInt(raw, suffix));
			case ECall(EIdent("__hxhx_float_literal"), [EString(raw), EString(suffix)]):
				EConst(CFloat(raw, suffix));
			// Both parse forms keep the name as written (`:keep` against `keep`, haxe_ocaml-1d2zn).
			case ECall(EIdent(marker), [EString(name), EString(argumentText), inner]) if (marker == HxAuthoredSyntax.META || marker == "__hxhx_expr_meta"):
				// Metadata arguments are re-parsed from a trimmed slice whose offsets are 0-based;
				// export them with `ignoreOwnPositions = true` so they inherit `position` cleanly.
				final metaExporter = new MacroSyntaxExport(new MacroSyntaxPositions(positions.getFile()), splice, inMacroQuote, true, typeSplice);
				EMeta({
					name: name,
					params: [
						for (argument in metadataArguments(argumentText))
							metaExporter.quotation(argument, position)
					],
					pos: position
				}, child(inner, position));
			case ECall(EIdent("__hxhx_for_expression"), [iterator, body]):
				// `for (1) "foo"`: upstream keeps any head expression (grammar.mly, the `for` case of `expr`).
				EFor(child(iterator, position), child(body, position));
			case ECall(EIdent(marker, calleeRange), arguments) if (isTraceLineMarker(marker)):
				// Arrow-function body `x -> trace(x)` records its source line as `__hxhx_trace_at_<line>`
				// (`HxParser.markTraceExpressionLine`). Macros must see the public `trace(...)` call.
				final calleePosition = !ignoreOwnPositions
					&& calleeRange != null
					&& !calleeRange.isUnknown() ? positions.exportRange(calleeRange) : position;
				ECall({expr: EConst(CIdent("trace")), pos: calleePosition}, [for (argument in arguments) child(argument, position)]);
			case ECall(EIdent(marker), _) if (StringTools.startsWith(marker, "__hxhx_")):
				throw failure("the parser marker `" + marker + "` has no public macro form");
			case ECall(callee, arguments):
				ECall(child(callee, position), [for (argument in arguments) child(argument, position)]);
			case ETernary(condition, whenTrue, whenFalse):
				ETernary(child(condition, position), child(whenTrue, position), child(whenFalse, position));
			case EAnon(names, values):
				if (names.length != values.length)
					throw failure("object literal field names and values differ in length");
				EObjectDecl([
					for (index in 0...names.length)
						{field: names[index], expr: child(values[index], position), quotes: Unquoted}
				]);
			case EArrayDecl(values):
				EArrayDecl([for (value in values) child(value, position)]);
			case EArrayAccess(array, index):
				EArray(child(array, position), child(index, position));
			case ENew(typePath, arguments):
				ENew(typePathOf(typePath, position), [for (argument in arguments) child(argument, position)]);
			case ECast(inner, typeHint):
				ECast(child(inner, position), typeOrNull(typeHint, position));
			case ECheckType(inner, typeHint):
				final type = typeOrNull(typeHint, position);
				if (type == null)
					throw failure("type check without a written type");
				ECheckType(child(inner, position), type);
			case EUntyped(inner):
				EUntyped(child(inner, position));
			case ELambda(arguments, body):
				EFunction(FArrow, {
					args: [
						for (name in arguments)
							{
								name: name,
								type: null,
								opt: false,
								value: null,
								meta: null
							}
					],
					ret: null,
					expr: child(body, position),
					params: []
				});
			case EUnop(op, fixity, inner):
				HxUnaryOperatorTools.requireValidFixity(op, fixity);
				EUnop(unop(op), fixity == Postfix, child(inner, position));
			case EBinop("is", value, operand):
				// Upstream parses `x is T` as `EIs` with a type on the right (grammar.mly `expr_next`).
				EIs(child(value, position), isType(operand, position));
			case EBinop(op, left, right):
				EBinop(binop(op), child(left, position), child(right, position));
			case ERange(left, right):
				EBinop(OpInterval, child(left, position), child(right, position));
			case EReturn(value):
				EReturn(optionalChild(value, position));
			case EVars(declarations):
				EVars([for (declaration in declarations) variable(declaration, position)]);
			case EVariableDeclaration(_, _, _, _, _, _):
				throw failure("a variable declaration outside its declaration list");
			case EBreak(_):
				EBreak;
			case EContinue(_):
				EContinue;
			case ESwitch(subject, patterns, bodies, defaultArm):
				switchDefinition(subject, patterns, bodies, defaultArm, position);
			case ESwitchRaw(_):
				throw failure("an unparsed switch has no public macro form");
			case EArrayComprehension(name, iterable, guardExpr, yieldExpr):
				final iterator:Expr = {
					expr: EBinop(OpIn, {expr: EConst(CIdent(name)), pos: position}, child(iterable, position)),
					pos: position
				};
				final body:Expr = guardExpr == null ? child(yieldExpr, position) : {
					expr: EIf(child(guardExpr, position), child(yieldExpr, position), null),
					pos: position
				};
				EArrayDecl([{expr: EFor(iterator, body), pos: position}]);
			case ETryCatchRaw(_) | EUnsupported(_):
				throw failure("unparsed raw syntax cannot be given to a macro");
			case EMacroType(typeText):
				// Upstream turns `macro : T` into construction syntax while it parses.
				MacroTypeQuotation.expression(typeText, position).expr;
			case EMacroExpr(quoted, wrappers):
				// Upstream reifies a quotation while it parses (`reify_expr`, `src/syntax/grammar.mly`
				// lines 1275-1294), so a macro receives the syntax that builds the quoted `Expr`.
				// The generated construction tree is synthetic (quoted nodes' own positions are
				// already embedded in its `{file, min, max}` records), so export it with
				// `ignoreOwnPositions = true`.
				final constructed = MacroReificationLowering.exportQuotation(quoted, wrappers, positions, position, ignoreOwnPositions);
				new MacroSyntaxExport(positions, null, false, true).quotation(constructed, position).expr;
		};
	}

	/**
		`switch e { case p1, p2 if (g): body; default: d }` as upstream parses it: one case per arm with
		its pattern expressions (a comma list gives several), its guard, and its body as a block, or
		null when the arm is empty; the arm written `default:` is the separate default, represented as
		`{expr: null, pos: null}` when its body is empty (distinguishing empty `default:` from no
		default at all, which is `null`). Every pattern node receives the position of its arm's body,
		which lets an empty case arm come back with its position when the syntax is imported.
	**/
	function switchDefinition(subject:HxExpr, patterns:Array<HxSwitchPattern>, bodies:Array<HxExpr>, defaultArm:Null<Int>, position:Position):ExprDef {
		if (patterns.length != bodies.length)
			throw failure("switch patterns and bodies differ in length");
		final cases = new Array<Case>();
		var otherwise:Null<Expr> = null;
		for (index in 0...patterns.length) {
			final body = bodies[index];
			final armPosition = ignoreOwnPositions ? position : switch body {
				case ESourceGroup(_, own) if (MacroSyntaxPositions.isKnown(own)): positions.export(own);
				case _: position;
			};
			final empty = body.match(ESourceGroup([], _));
			if (defaultArm != null && index == defaultArm) {
				// Upstream Haxe 4.3.7 distinguishes an empty `default:` from an absent default by
				// storing `{expr: null, pos: null}` instead of `null` (`grammar.mly`).
				otherwise = empty ? {expr: null, pos: null} : child(body, armPosition);
				continue;
			}
			var pattern = patterns[index];
			var guard:Null<Expr> = null;
			switch pattern {
				case PGuard(inner, condition):
					pattern = inner;
					guard = child(condition, armPosition);
				case _:
			}
			final values = switch pattern {
				case POr(alternatives, true): [for (alternative in alternatives) patternExpr(alternative, armPosition)];
				case _: [patternExpr(pattern, armPosition)];
			};
			cases.push({values: values, guard: guard, expr: empty ? null : child(body, armPosition)});
		}
		return ESwitch(child(subject, position), cases, otherwise);
	}

	/** One case pattern as the expression upstream parses. */
	function patternExpr(pattern:HxSwitchPattern, position:Position):Expr {
		inline function make(definition:ExprDef):Expr
			return {expr: definition, pos: position};
		function path(name:String):Expr {
			final parts = name.split(".");
			var result = make(EConst(CIdent(parts[0])));
			for (index in 1...parts.length)
				result = make(EField(result, parts[index], Normal));
			return result;
		}
		final definition:ExprDef = switch pattern {
			case PNull: EConst(CIdent("null"));
			case PWildcard: EConst(CIdent("_"));
			case PBool(value): EConst(CIdent(value ? "true" : "false"));
			case PString(value): EConst(CString(value, DoubleQuotes));
			case PInt(_, text) if (text != null): EField(make(EConst(CString(text, DoubleQuotes))), "code", Normal);
			case PInt(value, _): EConst(CInt(Std.string(value), null));
			case PFloat(text): EConst(CFloat(text, null));
			case PEnumValue(name, _) if (StringTools.startsWith(name, "macro:")):
				throw failure("a `macro :T` case pattern is not exported yet");
			case PEnumValue(name, true): ECast(path(name), null);
			case PEnumValue(name, _): path(name).expr;
			case PEnumExtract(name, arguments, _): ECall(path(name), [for (argument in arguments) patternExpr(argument, position)]);
			// Upstream parses `{}` as an empty block, not an empty object.
			case PObject([], []): EBlock([]);
			case PObject(names, fields):
				if (names.length != fields.length)
					throw failure("object pattern names and patterns differ in length");
				EObjectDecl([
					for (index in 0...names.length)
						{field: names[index], expr: patternExpr(fields[index], position), quotes: Unquoted}
				]);
			// `case var x:` and `case x = _:` read the same; upstream's spelling is `var x`.
			case PCapture(name, PWildcard):
				EVars([
					{
						name: name,
						namePos: position,
						type: null,
						expr: null,
						isFinal: false,
						isStatic: false,
						meta: []
					}
				]);
			case PCapture(name, inner): EBinop(OpAssign, make(EConst(CIdent(name))), patternExpr(inner, position));
			case PArray(items): EArrayDecl([for (item in items) patternExpr(item, position)]);
			case PBind(name): EConst(CIdent(name));
			case POr(alternatives, _):
				if (alternatives.length == 0)
					throw failure("an empty or-pattern");
				function alternative(item:HxSwitchPattern):Expr {
					final exported = patternExpr(item, position);
					// The parser drops written parentheses, but `|` binds tighter than `=>` and `=`,
					// and nested `POr` keeps explicit grouping; wrap those children in `EParenthesis`.
					final needsParens = switch item {
						case POr(_, _) | PExtractor(_, _): true;
						case PCapture(_, inner) if (!inner.match(PWildcard)): true;
						case _: false;
					};
					return needsParens ? make(EParenthesis(exported)) : exported;
				}
				var combined = alternative(alternatives[0]);
				for (index in 1...alternatives.length)
					combined = make(EBinop(OpOr, combined, alternative(alternatives[index])));
				combined.expr;
			case PGuard(_, _): throw failure("a guard nested inside a pattern");
			case PExtractor(extractorText, resultPattern):
				final trimmed = StringTools.trim(extractorText);
				if (trimmed.length == 0)
					throw failure("an extractor pattern has no extractor expression");
				final extractor = try {
					HxParser.parseCompleteExprText(trimmed, true, inMacroQuote);
				} catch (error:HxParseError) {
					throw failure("extractor pattern expression `" + trimmed + "` could not be parsed: " + error.message);
				};
				// Offsets inside the reparsed extractor slice are 0-based relative to the slice,
				// not offsets in the source file; export with `ignoreOwnPositions = true` and a fresh
				// position table so every exported node receives `position` and `positions` is untouched.
				final extractorExporter = new MacroSyntaxExport(new MacroSyntaxPositions(positions.getFile()), splice, inMacroQuote, true, typeSplice);
				EBinop(OpArrow, extractorExporter.quotation(extractor, position), patternExpr(resultPattern, position));
			case PUnsupportedPattern(_): throw failure("the parser did not understand this pattern");
		};
		return make(definition);
	}

	/**
		Parse raw parser metadata strings (`@:a(b)`, `@Test`) into public `Metadata` entries.
		Non-`@` internal markers (such as `__hxhx_local_final` / `__hxhx_local_static`) are skipped.
	**/
	public function metadataEntries(entries:Null<Array<String>>, position:Position):Metadata {
		final out:Metadata = [];
		if (entries == null || entries.length == 0)
			return out;
		final metaExporter = new MacroSyntaxExport(new MacroSyntaxPositions(positions.getFile()), splice, inMacroQuote, true, typeSplice);
		for (raw in entries) {
			if (raw == null)
				continue;
			final trimmed = StringTools.trim(raw);
			if (!StringTools.startsWith(trimmed, "@"))
				continue;
			final body = trimmed.substr(1);
			final open = body.indexOf("(");
			if (open < 0) {
				if (body.length > 0)
					out.push({name: body, params: [], pos: position});
				continue;
			}
			final name = StringTools.trim(body.substr(0, open));
			if (name.length == 0)
				continue;
			final close = body.lastIndexOf(")");
			final argText = close > open ? body.substring(open + 1, close) : "";
			out.push({
				name: name,
				params: [
					for (argument in metadataArguments(argText))
						metaExporter.quotation(argument, position)
				],
				pos: position
			});
		}
		return out;
	}

	function variable(declaration:HxExpr, inherited:Position):Var {
		return switch declaration {
			case EVariableDeclaration(name, typeHint, initializer, declared, isFinal, isStatic, metadata):
				final namePosition = !ignoreOwnPositions
					&& MacroSyntaxPositions.isKnown(declared) ? positions.export(declared) : inherited;
				{
					name: name,
					namePos: namePosition,
					type: typeOrNull(typeHint, namePosition),
					expr: optionalChild(initializer, namePosition),
					isFinal: isFinal,
					isStatic: isStatic,
					meta: metadataEntries(metadata, namePosition)
				};
			case _:
				throw failure("a declaration list contains a non-declaration");
		};
	}

	/** Written annotations are stored as compact text; read them with the shared type grammar. */
	function typeOrNull(typeHint:Null<String>, position:Position):Null<ComplexType> {
		final text = typeHint == null ? "" : StringTools.trim(typeHint);
		if (text.length == 0)
			return null;
		final parsed = try {
			HxTypedefParser.parseTypeHint(text, typeSplice);
		} catch (error:HxParseError) {
			throw failure("written type `" + text + "` could not be read: " + error.message);
		}
		return HxMacroTypeSyntax.convert(parsed, position, writtenMetadata);
	}

	function typePathOf(typeHint:String, position:Position):TypePath {
		final type = typeOrNull(typeHint, position);
		if (type == null)
			throw failure("constructor call without a type");
		final written:ComplexType = type;
		return switch written {
			case TPath(path): path;
			case _: throw failure("constructor type `" + typeHint + "` is not a type path");
		};
	}

	/**
		The type of `x is T`. The parser writes a type path as an expression (`T`, `pack.T`, `T.Sub`)
		and a type with arguments as `__hxhx_is_type_arguments("T<Int>")`; both read with the shared
		type grammar.
	**/
	function isType(operand:HxExpr, position:Position):ComplexType {
		final text = switch operand {
			case ECall(EIdent("__hxhx_is_type_arguments"), [EString(typeText)]): typeText;
			case _: dottedPath(operand);
		};
		final type = text == null ? null : typeOrNull(text, position);
		if (type == null)
			throw failure("the type of an `is` operator is not a type path");
		return type;
	}

	static function dottedPath(expression:HxExpr):Null<String> {
		return switch expression {
			case EIdent(name) | EEnumValue(name): name;
			case EField(owner, field):
				final prefix = dottedPath(owner);
				prefix == null ? null : prefix + "." + field;
			case _: null;
		};
	}

	static function writtenMetadata(entries:Array<String>):Metadata
		throw failure("written metadata inside types or type parameters is not exported yet");

	static function binop(token:String):Binop {
		return switch token {
			case "is": throw failure("an `is` operator reached the binary operator table; it exports as `EIs`");
			case _: HxMacroBinaryOperator.parse(token);
		};
	}

	static function unop(op:HxUnaryOperator):Unop {
		return switch op {
			case Increment: OpIncrement;
			case Decrement: OpDecrement;
			case Negate: OpNeg;
			case LogicalNot: OpNot;
			case BitwiseNot: OpNegBits;
		};
	}

	/**
		Admitted expression constructors (D9 + Group B) that own an exact `HxSourceRange`.
		Missing or unknown ranges on these nodes fail macro export explicitly by constructor name.
	**/
	static function admittedRange(expression:HxExpr):Null<{name:String, range:Null<HxSourceRange>}> {
		return switch expression {
			case EBool(_, range): {name: "EBool", range: range};
			case EString(_, _, range): {name: "EString", range: range};
			case EInt(_, range): {name: "EInt", range: range};
			case EFloat(_, range): {name: "EFloat", range: range};
			case EEnumValue(_, range): {name: "EEnumValue", range: range};
			case EIdent(_, range): {name: "EIdent", range: range};
			case EField(_, _, range): {name: "EField", range: range};
			case ENullSafeField(_, _, range): {name: "ENullSafeField", range: range};
			case ECall(_, _, range): {name: "ECall", range: range};
			case EMacroExpr(_, _, range): {name: "EMacroExpr", range: range};
			case EMacroType(_, range): {name: "EMacroType", range: range};
			case ESwitch(_, _, _, _, range): {name: "ESwitch", range: range};
			case ENew(_, _, range): {name: "ENew", range: range};
			case EUnop(_, _, _, range): {name: "EUnop", range: range};
			case EBinop(_, _, _, range): {name: "EBinop", range: range};
			case ETernary(_, _, _, range): {name: "ETernary", range: range};
			case EAnon(_, _, range): {name: "EAnon", range: range};
			case EArrayDecl(_, range): {name: "EArrayDecl", range: range};
			case EArrayAccess(_, _, range): {name: "EArrayAccess", range: range};
			case ERange(_, _, range): {name: "ERange", range: range};
			case ECast(_, _, range): {name: "ECast", range: range};
			case ECheckType(_, _, range): {name: "ECheckType", range: range};
			case EUntyped(_, range): {name: "EUntyped", range: range};
			case EReturn(_, range): {name: "EReturn", range: range};
			case EVars(_, range): {name: "EVars", range: range};
			case ERegexLiteral(_, _, range): {name: "ERegexLiteral", range: range};
			case _: null;
		};
	}

	/**
		Contract C1 migration table: expression constructors not yet admitted to `HxSourceRange`
		inherit their enclosing node's position through this single named list. Exhaustive over
		`HxExpr` so new constructors must declare their position policy explicitly.
	**/
	static function inheritsParentPosition(expression:HxExpr):Bool {
		return switch expression {
			case ENull | EThis | ESuper:
				true;
			case ELambda(_, _, _) | ETryCatchRaw(_) | ESwitchRaw(_) | EArrayComprehension(_, _, _, _) | EUnsupported(_) | EDiscardThen(_, _):
				true;
			case EBool(_, _) | EString(_, _, _) | EInt(_, _) | EFloat(_, _) | EEnumValue(_, _) | EIdent(_, _) | EField(_, _, _) | ENullSafeField(_, _, _):
				false;
			case ECall(_, _, _) | EMacroExpr(_, _, _) | EMacroType(_, _) | ESwitch(_, _, _, _, _) | ENew(_, _, _) | EUnop(_, _, _, _) | EBinop(_, _, _, _):
				false;
			case ETernary(_, _, _, _) | EAnon(_, _, _) | EArrayDecl(_, _) | EArrayAccess(_, _, _) | ERange(_, _, _) | ECast(_, _, _) | ECheckType(_, _, _):
				false;
			case EUntyped(_, _) | EReturn(_, _) | EVars(_, _) | ERegexLiteral(_, _, _):
				false;
			case EParenthesized(_, _) | ESourceTry(_, _, _) | ESourceFor(_, _, _, _) | ELoweredControl(_, _, _, _):
				false;
			case ESourceIf(_, _, _, _) | HxExpr.EThrow(_, _) | EVariableDeclaration(_, _, _, _, _, _):
				false;
			case HxExpr.EWhile(_, _, _, _, _) | EBreak(_) | EContinue(_) | ESourceGroup(_, _) | ESourceFunction(_, _, _, _) | EPrivateAccess(_, _):
				false;
		};
	}

	/** The parser records a start position on these source nodes only. */
	static function ownPosition(expression:HxExpr):Null<HxPos> {
		final position = switch expression {
			case EParenthesized(_, position) | ESourceTry(_, _, position) | ESourceFor(_, _, _, position) | ELoweredControl(_, _, _, position) |
				ESourceIf(_, _, _, position) |
				HxExpr.EThrow(_,
					position) | EVariableDeclaration(_, _, _, position, _,
						_) | HxExpr.EWhile(_, _, _, position,
						_) | EBreak(position) | EContinue(position) | ESourceGroup(_,
							position) | ESourceFunction(_, _, _, position) | EPrivateAccess(_, position):
				position;
			case _: null;
		};
		return MacroSyntaxPositions.isKnown(position) ? position : null;
	}

	static inline final TRACE_LINE_MARKER_PREFIX = "__hxhx_trace_at_";

	/** True only for `HxParser.markTraceExpressionLine` markers (`__hxhx_trace_at_<positiveLine>`). */
	static function isTraceLineMarker(marker:String):Bool {
		if (!StringTools.startsWith(marker, TRACE_LINE_MARKER_PREFIX))
			return false;
		final digits = marker.substr(TRACE_LINE_MARKER_PREFIX.length);
		if (!HxIntegerLiteral.isDecimalDigits(digits))
			return false;
		final line = Std.parseInt(digits);
		return line != null && line > 0;
	}

	static function failure(message:String):String
		return StringTools.startsWith(message, "macro syntax export:") ? message : "macro syntax export: " + message;
}

/** See `MacroSyntaxExport.new`: `child` converts an ordinary nested node with the current position. */
typedef MacroSyntaxSpliceHook = (expression:HxExpr, child:HxExpr->Expr) -> Null<ExprDef>;
