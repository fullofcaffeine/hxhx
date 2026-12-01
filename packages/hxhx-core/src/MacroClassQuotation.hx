import haxe.macro.Expr;
import MacroSyntaxExport.MacroSyntaxSpliceHook;

/**
	Parse a quoted class or interface (`macro class ... { ... }`, `macro interface ... { ... }`)
	into a `haxe.macro.Expr.TypeDefinition` value with splice placeholders.

	Why
	- Upstream Haxe treats `macro class` and `macro interface` as reification sugar that builds a
	  real `haxe.macro.Expr.TypeDefinition` (with fields, access modifiers, heritage, type
	  parameters, metadata, and expression/type/name splices).
	- `HxParser.parseMacroClassQuoteExpr` keeps the balanced source slice of the quoted declaration
	  under `EMacroExpr(EString(source), ["class"])` so `HxExpr` does not need a cyclic dependency on
	  class/statement declarations.
	- Both compile-time lowering (`MacroReificationLowering.lowerExpression`) and macro parse export
	  (`MacroReificationLowering.exportQuotation`) call this single parser and then serialize the
	  resulting `TypeDefinition` through `MacroReificationSyntax`.

	What
	- Supports `class` and `interface`, named or anonymous (`name == ""`), class-name splices
	  (`macro class $name {}`), class type parameters with metadata/constraints/defaults
	  (`macro class Foo<@:meta T:Bound = Default>`), `extends` and `implements` clauses (including
	  `$tp` type-path splices and generic `$t` type arguments), and class body members in exact
	  authored declaration order.
	- Preserves exact authored `Access` modifiers and order without inventing `APrivate` when no
	  visibility modifier was written (`var x` vs `private var x`), field metadata with arguments,
	  field-name splices (`var $name:$t`, `function $name(...)`), properties (`FProp`), variables and
	  finals (`FVar`), and methods (`FFun`) with braced, unbraced, or absent (`;`) bodies.
	- Every node in the returned `TypeDefinition` receives `root` (the quotation's anchor position
	  in the macro's source file); `@:pos(p)` inside field bodies or initializers still overrides
	  positions during `MacroReificationSyntax` serialization.
**/
@:access(HxParser)
class MacroClassQuotation {
	final parser:HxParser;
	final positions:MacroSyntaxPositions;
	final root:Position;
	final exporter:MacroSyntaxExport;
	final typePathHole:String->String;
	final complexTypeHole:String->String;
	final exporting:Bool;

	function new(source:String, positions:MacroSyntaxPositions, root:Position, splice:MacroSyntaxSpliceHook, typePathHole:String->String,
			complexTypeHole:String->String, exporting:Bool) {
		this.parser = new HxParser(source);
		this.parser.inMacroQuote = true;
		this.positions = positions;
		this.root = root;
		this.exporter = new MacroSyntaxExport(new MacroSyntaxPositions(positions.getFile()), splice);
		this.typePathHole = typePathHole;
		this.complexTypeHole = complexTypeHole;
		this.exporting = exporting;
	}

	/** Parse a balanced `class ... { ... }` or `interface ... { ... }` slice into a `TypeDefinition`. */
	public static function parse(source:String, positions:MacroSyntaxPositions, root:Position, splice:MacroSyntaxSpliceHook, typePathHole:String->String,
			complexTypeHole:String->String, exporting:Bool):TypeDefinition {
		final quotation = new MacroClassQuotation(source, positions, root, splice, typePathHole, complexTypeHole, exporting);
		try {
			final definition = quotation.parseDefinition();
			if (!quotation.parser.cur.kind.match(TEof))
				throw quotation.error("unexpected trailing token in quoted class definition");
			return definition;
		} catch (parseError:HxParseError) {
			throw quotation.error("quoted class definition could not be read: " + parseError.message);
		}
	}

	function parseDefinition():TypeDefinition {
		final isInterface = if (parser.acceptKeyword(KClass)) {
			false;
		} else if (parser.cur.kind.match(TIdent("interface"))) {
			parser.bump();
			true;
		} else {
			throw error("quoted type definition must start with `class` or `interface`");
		};

		final className = readOptionalClassName();
		final typeParams = HxMacroTypeSyntax.parameterDeclarations(new HxTypedefParser(parser, complexTypeHole).parameters(), root, parseMetadataStrings, true);

		var superClass:Null<TypePath> = null;
		final interfaces = new Array<TypePath>();
		while (!parser.cur.kind.match(TLBrace) && !parser.cur.kind.match(TEof)) {
			switch (parser.cur.kind) {
				case TIdent("extends"):
					parser.bump();
					final parent = parseHeritageTypePath();
					if (isInterface) {
						if (superClass == null)
							superClass = parent;
						else
							interfaces.push(parent);
					} else {
						if (superClass != null)
							throw error("a quoted class cannot extend more than one superclass");
						superClass = parent;
					}
				case TIdent("implements"):
					parser.bump();
					interfaces.push(parseHeritageTypePath());
				case _:
					throw error("unexpected token in quoted class header");
			}
		}

		parser.expect(TLBrace, "'{'");
		final fields = parseFields();

		return {
			pack: [],
			name: className,
			doc: null,
			pos: root,
			meta: [],
			params: typeParams,
			isExtern: false,
			kind: TDClass(superClass, interfaces, isInterface, false, false),
			fields: fields
		};
	}

	function readOptionalClassName():String {
		if (parser.acceptOtherChar("$"))
			return MacroReificationLowering.FIELD_SPLICE_PREFIX + parser.readIdent("class name splice");
		return switch (parser.cur.kind) {
			case TIdent(name) if (name != "extends" && name != "implements"):
				parser.bump();
				name;
			case _:
				"";
		};
	}

	function parseHeritageTypePath():TypePath {
		if (parser.acceptOtherChar("$")) {
			final name = parser.readIdent("type path splice name");
			return {
				pack: [],
				name: typePathHole(name),
				params: [],
				sub: null
			};
		}
		final syntax = new HxTypedefParser(parser, complexTypeHole).type();
		return switch HxMacroTypeSyntax.convert(syntax, root, parseMetadataStrings) {
			case TPath(path): path;
			case _: throw error("heritage clause in a quoted class requires a type path");
		};
	}

	function parseFields():Array<Field> {
		final fields = new Array<Field>();
		while (!parser.cur.kind.match(TRBrace)) {
			if (parser.cur.kind.match(TEof))
				throw error("unterminated quoted class body");
			fields.push(parseField());
		}
		parser.bump(); // '}'
		return fields;
	}

	function parseField():Field {
		final meta = new Array<MetadataEntry>();
		final access = new Array<Access>();
		var sawFinal = false;

		var readingModifiers = true;
		while (readingModifiers) {
			readingModifiers = false;
			if (parser.isOtherChar("@")) {
				meta.push(readMetadataEntry(parser));
				readingModifiers = true;
			} else if (parser.acceptKeyword(KPublic)) {
				access.push(APublic);
				readingModifiers = true;
			} else if (parser.acceptKeyword(KPrivate)) {
				access.push(APrivate);
				readingModifiers = true;
			} else if (parser.acceptKeyword(KStatic)) {
				access.push(AStatic);
				readingModifiers = true;
			} else if (parser.acceptKeyword(KInline)) {
				access.push(AInline);
				readingModifiers = true;
			} else if (parser.acceptKeyword(KFinal)) {
				access.push(AFinal);
				sawFinal = true;
				readingModifiers = true;
			} else {
				switch (parser.cur.kind) {
					case TIdent("override"):
						parser.bump();
						access.push(AOverride);
						readingModifiers = true;
					case TIdent("dynamic"):
						parser.bump();
						access.push(ADynamic);
						readingModifiers = true;
					case TIdent("macro"):
						parser.bump();
						access.push(AMacro);
						readingModifiers = true;
					case TIdent("extern"):
						parser.bump();
						access.push(AExtern);
						readingModifiers = true;
					case TIdent("abstract"):
						parser.bump();
						access.push(AAbstract);
						readingModifiers = true;
					case TIdent("overload"):
						parser.bump();
						access.push(AOverload);
						readingModifiers = true;
					case _:
				}
			}
		}

		if (parser.acceptKeyword(KFunction))
			return parseMethodField(access, meta);

		if (parser.acceptKeyword(KVar) || sawFinal)
			return parseVarField(access, meta);

		throw error("expected field declaration (`var`, `final`, or `function`) in quoted class body");
	}

	function parseMethodField(access:Array<Access>, meta:Array<MetadataEntry>):Field {
		final name = if (parser.acceptKeyword(KNew)) {
			"new";
		} else if (parser.acceptOtherChar("$")) {
			MacroReificationLowering.FIELD_SPLICE_PREFIX + parser.readIdent("function name splice");
		} else {
			parser.readIdent("function name");
		};

		final params = HxMacroTypeSyntax.parameterDeclarations(new HxTypedefParser(parser, complexTypeHole).parameters(), root, parseMetadataStrings, false);
		final args = parseFunctionArgs();

		var ret:Null<ComplexType> = null;
		if (parser.cur.kind.match(TColon)) {
			parser.bump();
			ret = parseComplexType();
		}

		var body:Null<Expr> = null;
		if (parser.cur.kind.match(TSemicolon)) {
			parser.bump();
		} else if (parser.cur.kind.match(TLBrace)) {
			body = exportExpr(parser.parseBraceExpr());
		} else {
			final bodyExpr = parser.parseAuthoredControl(() -> parser.parseExpr(() -> parser.cur.kind.match(TSemicolon) || parser.cur.kind.match(TRBrace)
				|| parser.cur.kind.match(TEof)));
			if (parser.cur.kind.match(TSemicolon))
				parser.bump();
			body = exportExpr(bodyExpr);
		}

		return {
			name: name,
			doc: null,
			access: access,
			kind: FFun({
				args: args,
				ret: ret,
				expr: body,
				params: params
			}),
			pos: root,
			meta: meta
		};
	}

	function parseFunctionArgs():Array<FunctionArg> {
		parser.expect(TLParen, "'('");
		final args = new Array<FunctionArg>();
		if (!parser.cur.kind.match(TRParen)) {
			while (true) {
				final argMeta = new Array<MetadataEntry>();
				while (parser.isOtherChar("@"))
					argMeta.push(readMetadataEntry(parser));
				final isRest = parser.cur.kind.match(TDot) && parser.peekKind().match(TDot) && parser.peekKind2().match(TDot);
				if (isRest) {
					parser.bump();
					parser.bump();
					parser.bump();
				}
				final isOpt = parser.acceptOtherChar("?");
				final argName = parser.readIdent("argument name");
				var argType:Null<ComplexType> = null;
				if (parser.cur.kind.match(TColon)) {
					parser.bump();
					final parsedType = parseComplexType();
					argType = isRest ? TPath({
						pack: ["haxe"],
						name: "Rest",
						params: [TPType(parsedType)],
						sub: null
					}) : parsedType;
				} else if (isRest) {
					argType = TPath({
						pack: ["haxe"],
						name: "Rest",
						params: [
							TPType(TPath({
								pack: [],
								name: "Dynamic",
								params: [],
								sub: null
							}))
						],
						sub: null
					});
				}
				var defaultValue:Null<Expr> = null;
				if (parser.acceptOtherChar("=")) {
					final defaultExpr = parser.parseExpr(() -> parser.cur.kind.match(TComma) || parser.cur.kind.match(TRParen) || parser.cur.kind.match(TEof));
					defaultValue = exportExpr(defaultExpr);
				}
				args.push({
					name: argName,
					opt: isOpt,
					type: argType,
					value: defaultValue,
					meta: argMeta.length == 0 ? null : argMeta
				});
				if (!parser.cur.kind.match(TComma))
					break;
				parser.bump();
			}
		}
		parser.expect(TRParen, "')'");
		return args;
	}

	function parseVarField(access:Array<Access>, meta:Array<MetadataEntry>):Field {
		final name = if (parser.acceptOtherChar("$")) {
			MacroReificationLowering.FIELD_SPLICE_PREFIX + parser.readIdent("field name splice");
		} else {
			parser.readIdent("field name");
		};

		var isProp = false;
		var propGet = "";
		var propSet = "";
		if (parser.cur.kind.match(TLParen)) {
			isProp = true;
			parser.bump();
			propGet = parser.readPropertyAccessorText();
			parser.expect(TComma, "','");
			propSet = parser.readPropertyAccessorText();
			parser.expect(TRParen, "')'");
		}

		var varType:Null<ComplexType> = null;
		if (parser.cur.kind.match(TColon)) {
			parser.bump();
			varType = parseComplexType();
		}

		var init:Null<Expr> = null;
		if (parser.acceptOtherChar("=")) {
			final initExpr = parser.parseExpr(() -> parser.cur.kind.match(TSemicolon) || parser.cur.kind.match(TRBrace) || parser.cur.kind.match(TEof));
			init = exportExpr(initExpr);
		}

		if (parser.cur.kind.match(TSemicolon)) {
			parser.bump();
		} else if (!(init != null && parser.consumedRBrace)) {
			parser.expect(TSemicolon, "';'");
		}

		return {
			name: name,
			doc: null,
			access: access,
			kind: isProp ? FProp(propGet, propSet, varType, init) : FVar(varType, init),
			pos: root,
			meta: meta
		};
	}

	function parseComplexType():ComplexType {
		final syntax = new HxTypedefParser(parser, complexTypeHole).type();
		return HxMacroTypeSyntax.convert(syntax, root, parseMetadataStrings);
	}

	function parseMetadataStrings(entries:Array<String>):Metadata {
		final out = new Array<MetadataEntry>();
		for (entry in entries) {
			final metaParser = new HxParser(entry);
			metaParser.inMacroQuote = true;
			out.push(readMetadataEntry(metaParser));
		}
		return out;
	}

	function readMetadataEntry(target:HxParser):MetadataEntry {
		if (!target.acceptOtherChar("@"))
			throw error("expected metadata entry");
		final hasColon = target.cur.kind.match(TColon);
		if (hasColon)
			target.bump();
		final head = target.readMetadataHead();
		if (head.name.length == 0)
			throw error("expected metadata name");
		final metaName = (hasColon ? ":" : "") + head.name;
		final params = new Array<Expr>();
		if (target.cur.kind.match(TLParen)) {
			target.bump();
			if (!target.cur.kind.match(TRParen)) {
				while (true) {
					final paramExpr = target.parseExpr(() -> target.cur.kind.match(TComma) || target.cur.kind.match(TRParen) || target.cur.kind.match(TEof));
					params.push(exportExpr(paramExpr));
					if (!target.cur.kind.match(TComma))
						break;
					target.bump();
				}
			}
			target.expect(TRParen, "')'");
		}
		return {
			name: metaName,
			params: params,
			pos: root
		};
	}

	function exportExpr(expression:HxExpr):Expr
		return placed(exporter.quotation(expression, root), root);

	/**
		Normalize every exported position inside a sliced class body to `root`.

		Offsets produced by parsing the sliced class string are relative to the slice rather than
		the enclosing file; placing them at `root` keeps every node anchored to the macro quote's
		position in the source file while preserving `@:pos(p)` metadata nodes for override during
		`MacroReificationSyntax` serialization.
	**/
	static function placed(value:Expr, position:Position):Expr {
		return switch value.expr {
			case EVars(vars):
				{
					expr: EVars([
						for (v in vars)
							{
								name: v.name,
								namePos: position,
								type: v.type,
								expr: v.expr == null ? null : placed(v.expr, position),
								isFinal: v.isFinal,
								isStatic: v.isStatic,
								meta: v.meta == null ? [] : [
									for (entry in v.meta)
										{
											name: entry.name,
											params: entry.params == null ? null : [for (param in entry.params) placed(param, position)],
											pos: position
										}
								]
							}
					]),
					pos: position
				};
			case EMeta(entry, inner):
				final params = entry.params == null ? null : [for (param in entry.params) placed(param, position)];
				{expr: EMeta({name: entry.name, params: params, pos: position}, placed(inner, position)), pos: position};
			case _:
				final mapped = haxe.macro.ExprTools.map(value, child -> placed(child, position));
				{expr: mapped.expr, pos: position};
		};
	}

	function error(message:String):String
		return (exporting ? "macro syntax export: " : "macro reification: ") + message;
}
