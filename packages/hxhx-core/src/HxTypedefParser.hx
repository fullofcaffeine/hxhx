import HxTypeSyntax.HxTypeSyntaxArgument;
import HxTypeSyntax.HxTypeSyntaxField;
import HxTypeSyntax.HxTypeSyntaxFieldKind;
import HxTypeSyntax.HxTypeSyntaxParameter;

/**
	Parse type syntax, generic parameters, and typedef declarations on HxParser's token stream.

	This owner retains grammar and positions only. It does not resolve imports,
	expand aliases, validate cycles, or manufacture runtime classes. Keeping the
	stream shared avoids a second scanner disagreeing about comments or braces.
**/
@:access(HxParser)
class HxTypedefParser {
	final parser:HxParser;
	final typeSplice:Null<String->String>;
	var end:HxPos;

	/**
		`typeSplice`, when provided by a macro quotation parser (`MacroClassQuotation`), accepts a
		`$name` complex-type splice in type position and returns the placeholder type name to record.
	**/
	public function new(parser:HxParser, ?typeSplice:String->String) {
		this.parser = parser;
		this.typeSplice = typeSplice;
		end = parser.cur.getPos();
	}

	/** Type grammar consumes identifiers and single-character punctuation, never multiline literals. */
	function advance():Void {
		final start = parser.cur.getPos();
		final width = switch (parser.cur.kind) {
			case TIdent(name): name.length;
			case TKeyword(keyword): HxParser.keywordText(keyword).length;
			case _: 1;
		};
		end = new HxPos(start.getIndex() + width, start.getLine(), start.getColumn() + width);
		parser.bump();
	}

	function take(kind:HxTokenKind):Bool {
		final matches = switch [parser.cur.kind, kind] {
			case [TLBrace, TLBrace] | [TRBrace, TRBrace] | [TLParen, TLParen] | [TRParen, TRParen] | [TSemicolon, TSemicolon] | [TColon, TColon] |
				[TDot, TDot] | [TComma, TComma]: true;
			case [TIdent(left), TIdent(right)]: left == right;
			case [TKeyword(left), TKeyword(right)]: left == right;
			case [TOther(left), TOther(right)]: left == right;
			case _: false;
		};
		if (!matches)
			return false;
		advance();
		return true;
	}

	function require(kind:HxTokenKind, label:String):Void {
		if (!take(kind))
			parser.fail("Expected " + label + " in typedef declaration");
	}

	function other(value:String):Bool
		return take(TOther(value.charCodeAt(0)));

	function name():String {
		return switch (parser.cur.kind) {
			case TIdent(value):
				advance();
				value;
			case _: parser.fail("Expected type or member name in typedef declaration");
		};
	}

	function metadata():Array<String> {
		final values = new Array<String>();
		while (parser.isOtherChar("@"))
			values.push(parser.parseMetadataText());
		return values;
	}

	function arrow():Bool {
		if (!parser.isOtherChar("-") || !parser.peekKind().match(TOther(">".code)))
			return false;
		advance();
		advance();
		return true;
	}

	/** Parse an isolated generic declaration using the same grammar as a full source declaration. */
	public static function parseParameters(source:String):Array<HxTypeSyntaxParameter> {
		final parser = new HxParser(source);
		final parameters = new HxTypedefParser(parser).parameters();
		if (!parser.cur.kind.match(TEof))
			parser.fail("Unexpected token after generic parameters");
		return parameters;
	}

	/**
		Parse one stored type annotation, such as the `typeHint` text of a parameter.

		The parser keeps written annotations as compact text (`Map<String,Int>`). Macro syntax
		export needs their structure, so this reads the text with the same type grammar that
		parses typedef declarations instead of a second, string-splitting parser.
	**/
	public static function parseTypeHint(source:String, ?typeSplice:String->String):HxTypeSyntax {
		final parser = new HxParser(source);
		final value = new HxTypedefParser(parser, typeSplice).type();
		if (!parser.cur.kind.match(TEof))
			parser.fail("Unexpected token after type annotation");
		return value;
	}

	/** Parse a recovered header slice while retaining positions in the original source. */
	public static function parseParametersAt(source:String, start:Int, end:Int):Array<HxTypeSyntaxParameter> {
		final positioned = new StringBuf();
		// Whitespace preserves offsets and line breaks without parsing preceding declarations.
		for (index in 0...start) {
			final code = source.charCodeAt(index);
			positioned.addChar(code == 10 || code == 13 ? code : 32);
		}
		positioned.add(source.substring(start, end));
		return parseParameters(positioned.toString());
	}

	/** Preserve binders, constraints, and defaults; semantic arity checks belong to typing. */
	public function parameters():Array<HxTypeSyntaxParameter> {
		final values = new Array<HxTypeSyntaxParameter>();
		if (!other("<"))
			return values;
		do {
			final pos = parser.cur.getPos();
			final annotations = metadata();
			final parameterName = name();
			final constraints = new Array<HxTypeSyntax>();
			if (take(TColon))
				constraints.push(type());
			final defaultType = other("=") ? type() : null;
			values.push({
				name: parameterName,
				constraints: constraints,
				defaultType: defaultType,
				metadata: annotations,
				pos: pos,
				endPos: end
			});
		} while (take(TComma));
		require(TOther(">".code), "'>'");
		return values;
	}

	function arguments():Array<HxTypeSyntaxArgument> {
		final values = new Array<HxTypeSyntaxArgument>();
		if (parser.cur.kind.match(TRParen))
			return values;
		do {
			final pos = parser.cur.getPos();
			final annotations = metadata();
			var optional = false;
			var rest = false;
			var argumentName:Null<String> = null;
			if (parser.isOtherChar("?") && parser.peekKind().match(TIdent(_)) && parser.peekKind2().match(TColon)) {
				// Named optional parameter `?name:Type`: `?` applies to the full annotated type.
				other("?");
				optional = true;
				argumentName = name();
				require(TColon, "':'");
			} else if (parser.cur.kind.match(TDot) && parser.peekKind().match(TDot) && parser.peekKind2().match(TDot)) {
				rest = true;
				advance();
				advance();
				advance();
				if (parser.cur.kind.match(TIdent(_)) && parser.peekKind().match(TColon)) {
					argumentName = name();
					require(TColon, "':'");
				}
			} else if (parser.cur.kind.match(TIdent(_)) && parser.peekKind().match(TColon)) {
				argumentName = name();
				require(TColon, "':'");
			}
			var value = type();
			// An unnamed `?Type` (not followed by `->` or `&`) is an optional parameter, whereas
			// `(?Int -> Void)` or `(?A & B)` keeps `?` bound tightly to its primary type.
			if (!optional && !rest && argumentName == null) {
				switch value.getKind() {
					case OptionalType(inner):
						optional = true;
						value = inner;
					case _:
				}
			}
			values.push({
				name: argumentName,
				type: value,
				isOptional: optional,
				isRest: rest,
				metadata: annotations,
				pos: pos,
				endPos: end
			});
		} while (take(TComma));
		return values;
	}

	function accessor():String {
		return switch (parser.cur.kind) {
			case TKeyword(keyword):
				advance();
				HxParser.keywordText(keyword);
			case TIdent(_): name();
			case _: parser.fail("Expected property accessor in typedef declaration");
		};
	}

	function anonymous(pos:HxPos):HxTypeSyntax {
		final fields = new Array<HxTypeSyntaxField>();
		final extensions = new Array<HxTypeSyntax>();
		// Haxe has two structure forms, and one structure cannot mix them:
		// short `{x:Int, ?y:String}` and declaration `{ var x:Int; function f():Void; }`.
		var declarationForm:Null<Bool> = null;
		while (!parser.cur.kind.match(TRBrace)) {
			if (parser.cur.kind.match(TEof))
				parser.fail("Unclosed anonymous typedef structure");
			if (other(">")) {
				extensions.push(type());
				if (take(TComma))
					continue;
				if (!parser.cur.kind.match(TRBrace))
					parser.fail("Expected ',' after structural extension");
				continue;
			}
			final fieldPos = parser.cur.getPos();
			final annotations = metadata();
			final privateWritten = take(TKeyword(KPrivate));
			final publicWritten = take(TKeyword(KPublic));
			final visibility:HxVisibility = privateWritten ? Private : Public;
			var optional = other("?");
			final keyword = parser.cur.kind.match(TKeyword(KFunction)) ? "function" : parser.cur.kind.match(TKeyword(KFinal)) ? "final" : parser.cur.kind.match(TKeyword(KVar)) ? "var" : null;
			final method = take(TKeyword(KFunction));
			final isFinal = !method && take(TKeyword(KFinal));
			if (!method && !isFinal)
				take(TKeyword(KVar));
			final declares = keyword != null || privateWritten || publicWritten;
			if (declarationForm == null)
				declarationForm = declares;
			else if (declarationForm != declares)
				parser.fail(declares ? "Unexpected keyword \""
					+ (keyword == null ? (privateWritten ? "private" : "public") : keyword)
					+ "\"" : "Expected var, final, or function in a declaration-form structure");
			optional = other("?") || optional;
			// `@:optional` marks a declaration-form field optional, like `?` in the short form.
			for (annotation in annotations)
				if (StringTools.startsWith(StringTools.trim(annotation), "@:optional"))
					optional = true;
			final fieldName = name();
			final kind:HxTypeSyntaxFieldKind = if (method) {
				final binders = parameters();
				require(TLParen, "'('");
				final args = arguments();
				require(TRParen, "')'");
				require(TColon, "':'");
				Method(binders, args, type());
			} else {
				var get = "";
				var set = "";
				if (take(TLParen)) {
					get = accessor();
					require(TComma, "','");
					set = accessor();
					require(TRParen, "')'");
				}
				require(TColon, "':'");
				Variable(type(), isFinal, get, set);
			};
			fields.push({
				name: fieldName,
				kind: kind,
				isOptional: optional,
				visibility: visibility,
				isVisibilityExplicit: privateWritten || publicWritten,
				metadata: annotations,
				pos: fieldPos,
				endPos: end
			});
			if (!take(TSemicolon) && !take(TComma) && !parser.cur.kind.match(TRBrace))
				parser.fail("Expected anonymous typedef field separator");
		}
		require(TRBrace, "'}'");
		return new HxTypeSyntax(AnonymousType(fields, extensions), pos, end);
	}

	/** Parse optional generic type arguments `<T1, T2>` (including constant-literal `Const` arguments). */
	public function typeArguments():Array<HxTypeSyntax> {
		final args = new Array<HxTypeSyntax>();
		if (other("<")) {
			do {
				args.push(typeArgument());
			} while (take(TComma));
			require(TOther(">".code), "'>'");
		}
		return args;
	}

	/**
		Parse one generic type argument inside `<...>`.

		Allows Haxe constant-expression type arguments (string, integer, float, negated number,
		`true`, `false`, regex literals `~/.../flags`, and constant-literal arrays `[...]`, used
		with `@:const` / `<Const>` and `@:genericBuild` `<Rest>` parameters) while keeping
		top-level type syntax strict.
	**/
	function typeArgument():HxTypeSyntax {
		final pos = parser.cur.getPos();
		final constLiteral = tryReadConstExprLiteral();
		if (constLiteral != null)
			return new HxTypeSyntax(ConstExprType(constLiteral), pos, end);
		return type();
	}

	function tryReadConstExprLiteral():Null<String> {
		return switch parser.cur.kind {
			case TString(value, _):
				advance();
				HxConstTypeParam.formatString(value);
			case TInt(value):
				final raw = parser.cur.numericText != null ? parser.cur.numericText : Std.string(value);
				advance();
				raw;
			case TFloat(value):
				final raw = parser.cur.numericText != null ? parser.cur.numericText : Std.string(value);
				advance();
				raw;
			case TRegex(pattern, flags):
				advance();
				final raw = "~/" + pattern + "/" + flags;
				final normalized = HxConstTypeParam.normalizeHintLiteral(raw);
				normalized != null ? normalized : raw;
			case TKeyword(KTrue):
				advance();
				"true";
			case TKeyword(KFalse):
				advance();
				"false";
			case TOther(code) if (code == "-".code):
				switch parser.peekKind() {
					case TInt(value):
						advance();
						final raw = parser.cur.numericText != null ? "-" + parser.cur.numericText : Std.string(-value);
						advance();
						raw;
					case TFloat(value):
						advance();
						final raw = parser.cur.numericText != null ? "-" + parser.cur.numericText : Std.string(-value);
						advance();
						raw;
					case _:
						null;
				}
			case TOther(code) if (code == "[".code):
				advance();
				final elements = new Array<String>();
				if (!other("]")) {
					do {
						final element = tryReadConstExprLiteral();
						if (element == null)
							parser.fail("Expected constant literal inside expression type parameter array");
						elements.push(element);
					} while (take(TComma) && !parser.cur.kind.match(TOther("]".code)));
					require(TOther("]".code), "']'");
				}
				"[" + elements.join(",") + "]";
			case _:
				null;
		};
	}

	/** Parse one primary (non-arrow, non-intersection, non-optional) type syntax atom. */
	function primaryType():HxTypeSyntax {
		final pos = parser.cur.getPos();
		return if (take(TLBrace)) {
			anonymous(pos);
		} else if (take(TLParen)) {
			final args = arguments();
			require(TRParen, "')'");
			if (args.length == 1 && args[0].name == null && !args[0].isOptional && !args[0].isRest && args[0].metadata.length == 0) {
				// One unnamed type is grouping in the legacy arrow grammar.
				new HxTypeSyntax(GroupedType(args[0].type), pos, end);
			} else if (arrow()) {
				final result = type();
				if (result.getKind().match(ArrowType(_, _)))
					parser.fail("A returned function type must be parenthesized");
				new HxTypeSyntax(FunctionType(args, result), pos, end);
			} else if (args.length == 1 && args[0].isOptional && !args[0].isRest && args[0].metadata.length == 0) {
				// Upstream Haxe 4.3.7 allows parenthesized optional types `(?T)` and `(?a:T)`
				// (such as `((?a:X)) -> Y`).
				final named = args[0].name == null ? args[0].type : new HxTypeSyntax(NamedType(args[0].name, args[0].type), args[0].pos, args[0].endPos);
				new HxTypeSyntax(GroupedType(new HxTypeSyntax(OptionalType(named), args[0].pos, args[0].endPos)), pos, end);
			} else {
				parser.fail("Expected '->' after function type arguments");
			}
		} else if (typeSplice != null && other("$")) {
			final splicedName = name();
			new HxTypeSyntax(TypePath([typeSplice(splicedName)], typeArguments()), pos, end);
		} else {
			final segments = [name()];
			while (take(TDot))
				segments.push(name());
			new HxTypeSyntax(TypePath(segments, typeArguments()), pos, end);
		};
	}

	/** Parse nested type syntax without flattening arrow or grouping information. */
	public function type():HxTypeSyntax {
		final pos = parser.cur.getPos();
		final value = if (other("?")) {
			new HxTypeSyntax(OptionalType(primaryType()), pos, end);
		} else {
			primaryType();
		};
		if (arrow()) {
			final result = type();
			return new HxTypeSyntax(ArrowType(value, result), pos, end);
		}
		if (other("&")) {
			final result = type();
			final members = switch result.getKind() {
				case IntersectionType(members): [value].concat(members);
				case _: [value, result];
			};
			return new HxTypeSyntax(IntersectionType(members), pos, end);
		}
		return value;
	}

	public function declaration(visibility:HxVisibility, annotations:Array<String>, isExtern:Bool):HxTypedefDecl {
		final pos = parser.cur.getPos();
		require(TIdent("typedef"), "'typedef'");
		final declarationName = name();
		final binders = parameters();
		require(TOther("=".code), "'='");
		final target = type();
		take(TSemicolon);
		return new HxTypedefDecl({
			name: declarationName,
			visibility: visibility,
			isExtern: isExtern,
			metadata: annotations,
			parameters: binders,
			target: target,
			pos: pos,
			endPos: end
		});
	}
}
