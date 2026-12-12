import haxe.macro.Expr;

/**
	The syntax upstream's parser writes for a type quotation, `macro : T`.

	Why
	- Haxe 4.3.7 turns a type quotation into ordinary syntax while it parses: `macro : Null<$t>`
	  becomes `(TPath({ pack : [], name : "Null", params : [TPType(t)] }) : haxe.macro.Expr.ComplexType)`,
	  an expression that builds the `ComplexType` value. hxhx keeps the quotation as
	  `HxExpr.EMacroType(text)` until the typer lowers it (`MacroReificationLowering.lowerType`).
	  A macro argument and the parse oracle need the parsed form that upstream gives.

	What
	- `expression` reads the quoted type with the shared type grammar (`HxTypedefParser` and
	  `HxMacroTypeSyntax`) and writes the construction syntax:
	  - enum constructors by their bare names (`TPath`, `TPType`, `TFunction`, ...);
	  - a type path as `{pack, name, params}`, plus `sub` when the path names a subtype;
	  - `$name` as the identifier `name`: a `ComplexType` value in place of a type, or a
		`TypePath` value whose `pack`, `name` and `sub` are kept when parameters follow
		(`$tp<Int>`).
	  - `TAnonymous` and `TExtend` structure types (`macro : { a:Int, ?b:String }`,
		`macro : { > Foo, > Bar, baz:Int, qux:Int }`), including `FVar`, `FProp`, `FFun`,
		access modifiers, optional `:optional` metadata, and metadata with arguments.
	- Every node receives the position of the quotation.

	Not written (explicit errors): the shared type grammar reads no expression type parameters
	(`Foo<1>`), so such a quotation fails as unreadable.
**/
class MacroTypeQuotation {
	final position:Position;

	function new(position:Position) {
		this.position = position;
	}

	/** The construction syntax of `macro : <typeText>`; `typeText` is the quoted type as written. */
	public static function expression(typeText:String, position:Position):Expr {
		final quotation = new MacroTypeQuotation(position);
		final target:ComplexType = TPath({
			pack: ["haxe", "macro"],
			name: "Expr",
			sub: "ComplexType",
			params: []
		});
		return quotation.make(ECheckType(quotation.complexType(read(typeText, position)), target));
	}

	/**
		The shared type grammar has no `$name` splice, so each `$ident` splice outside string
		literals is read as a placeholder identifier and turned back into `$name` afterwards.
	**/
	static function read(typeText:String, position:Position):ComplexType {
		final authored = typeText == null ? "" : StringTools.trim(typeText);
		if (authored.length == 0)
			throw failure("a type quotation requires a type");
		final text = replaceSplicePlaceholders(authored);
		final parsed = try {
			HxTypedefParser.parseTypeHint(text);
		} catch (error:HxParseError) {
			throw failure("quoted type `" + authored + "` could not be read: " + error.message);
		}
		return HxMacroTypeSyntax.convert(parsed, position, entries -> parseMetadataEntries(entries, position));
	}

	/** Replace `$ident` splices with placeholder identifiers while leaving string literals intact. */
	static function replaceSplicePlaceholders(authored:String):String {
		final text = new StringBuf();
		var quote = 0;
		var escaped = false;
		for (index in 0...authored.length) {
			final code = authored.charCodeAt(index);
			if (quote != 0) {
				text.addChar(code);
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
				text.addChar(code);
			} else if (code == "$".code && index + 1 < authored.length && isIdentStart(authored.charCodeAt(index + 1))) {
				text.add(splicePrefix());
			} else {
				text.addChar(code);
			}
		}
		return text.toString();
	}

	static inline function isIdentStart(code:Int):Bool
		return (code >= "A".code && code <= "Z".code) || (code >= "a".code && code <= "z".code) || code == "_".code;

	static function parseMetadataEntries(entries:Array<String>, position:Position):Metadata {
		final out:Metadata = [];
		for (entry in entries) {
			if (entry == null)
				continue;
			final trimmed = StringTools.trim(entry);
			if (!StringTools.startsWith(trimmed, "@"))
				continue;
			final body = trimmed.substr(1);
			final open = body.indexOf("(");
			if (open < 0) {
				if (body.indexOf(splicePrefix()) >= 0)
					throw failure("splice inside quoted type metadata is not exported yet");
				if (body.length > 0)
					out.push({name: body, params: [], pos: position});
				continue;
			}
			final name = StringTools.trim(body.substr(0, open));
			if (name.indexOf(splicePrefix()) >= 0)
				throw failure("splice inside quoted type metadata is not exported yet");
			if (name.length == 0)
				continue;
			final close = body.lastIndexOf(")");
			final argText = close > open ? body.substring(open + 1, close) : "";
			final params = new Array<Expr>();
			final exporter = new MacroSyntaxExport(new MacroSyntaxPositions(positionFile(position)), null, false, true);
			for (part in splitTopLevelCommas(argText)) {
				final clean = StringTools.trim(part);
				if (clean.length == 0)
					continue;
				if (clean.indexOf(splicePrefix()) >= 0)
					throw failure("splice inside quoted type metadata is not exported yet");
				final parsed = try {
					HxParser.parseCompleteExprText(clean);
				} catch (error:HxParseError) {
					throw failure("metadata argument `" + clean + "` inside a quoted type could not be read: " + error.message);
				};
				params.push(exporter.quotation(parsed, position));
			}
			out.push({name: name, params: params, pos: position});
		}
		return out;
	}

	static function splitTopLevelCommas(text:String):Array<String> {
		final out = new Array<String>();
		if (text == null || StringTools.trim(text).length == 0)
			return out;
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
				out.push(text.substring(start, index));
				start = index + 1;
			}
		}
		out.push(text.substr(start));
		return out;
	}

	static function positionFile(pos:Position):String {
		final facts:hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition = cast pos;
		return facts != null && facts.file != null && facts.file.length > 0 ? facts.file : "?";
	}

	static inline function splicePrefix():String
		return "__hxhx_type_quotation_splice_";

	/** The authored name: a placeholder becomes `$name` again. */
	static function authoredName(name:String):String
		return StringTools.startsWith(name, splicePrefix()) ? "$" + name.substr(splicePrefix().length) : name;

	static function isSplice(name:String):Bool
		return name.length > 1 && name.charCodeAt(0) == "$".code;

	function complexType(type:ComplexType):Expr {
		return switch type {
			case TPath(path)
				if (path.pack.length == 0
					&& (path.params == null || path.params.length == 0)
					&& path.sub == null
					&& isSplice(authoredName(path.name))):
				text(authoredName(path.name));
			case TPath(path):
				constructor("TPath", [typePath(path)]);
			case TFunction(arguments, result):
				constructor("TFunction", [array([for (argument in arguments) complexType(argument)]), complexType(result)]);
			case TParent(inner):
				constructor("TParent", [complexType(inner)]);
			case TOptional(inner):
				constructor("TOptional", [complexType(inner)]);
			case TNamed(name, inner):
				constructor("TNamed", [text(authoredName(name)), complexType(inner)]);
			case TIntersection(members):
				constructor("TIntersection", [array([for (member in members) complexType(member)])]);
			case TAnonymous(fields):
				constructor("TAnonymous", [array(fields == null ? [] : [for (entry in fields) classField(entry)])]);
			case TExtend(parents, fields):
				constructor("TExtend", [
					array(parents == null ? [] : [for (parent in parents) typePath(parent)]),
					array(fields == null ? [] : [for (entry in fields) classField(entry)])
				]);
		};
	}

	/**
		Build the reified `haxe.macro.Expr.Field` object literal for one structure field, matching
		upstream Haxe 4.3.7's field order (`name`, optional `doc`, optional `access`, `kind`,
		`pos`, optional `meta`) and omitting absent/empty `doc`, `access`, and `meta`.
	**/
	function classField(entry:Field):Expr {
		final fields = [field("name", text(authoredName(entry.name)))];
		if (entry.doc != null)
			fields.push(field("doc", make(EConst(CString(entry.doc, DoubleQuotes)))));
		if (entry.access != null && entry.access.length > 0)
			fields.push(field("access", array([for (modifier in entry.access) accessExpr(modifier)])));
		fields.push(field("kind", fieldType(entry.kind)));
		fields.push(field("pos", positionObject(entry.pos != null ? entry.pos : position)));
		if (entry.meta != null && entry.meta.length > 0)
			fields.push(field("meta", array([for (annotation in entry.meta) metadataEntryExpr(annotation)])));
		return object(fields);
	}

	function fieldType(kind:FieldType):Expr {
		return switch kind {
			case FVar(type, init):
				constructor("FVar", [optionalComplexType(type), optionalExpr(init)]);
			case FProp(get, set, type, init):
				constructor("FProp", [
					text(authoredName(get)),
					text(authoredName(set)),
					optionalComplexType(type),
					optionalExpr(init)
				]);
			case FFun(fn):
				constructor("FFun", [funcExpr(fn)]);
		};
	}

	function funcExpr(fn:Function):Expr {
		final rawArgs = fn.args == null ? [] : fn.args;
		final rawParams = fn.params == null ? [] : fn.params;
		return object([
			field("args", array([for (arg in rawArgs) functionArgExpr(arg)])),
			field("ret", optionalComplexType(fn.ret)),
			field("expr", optionalExpr(fn.expr)),
			field("params", array([for (param in rawParams) typeParamDeclExpr(param)]))
		]);
	}

	function functionArgExpr(arg:FunctionArg):Expr {
		final fields = [
			field("name", text(authoredName(arg.name))),
			field("opt", boolExpr(arg.opt == true)),
			field("type", optionalComplexType(arg.type))
		];
		if (arg.value != null)
			fields.push(field("value", reifyExpr(arg.value)));
		return object(fields);
	}

	function typeParamDeclExpr(param:TypeParamDecl):Expr {
		final constraints = param.constraints == null || param.constraints.length == 0 ? nullExpr() : array([
			for (constraint in param.constraints)
				complexType(constraint)
		]);
		final nested = param.params == null ? [] : param.params;
		return object([
			field("name", text(authoredName(param.name))),
			field("constraints", constraints),
			field("params", array([for (entry in nested) typeParamDeclExpr(entry)]))
		]);
	}

	function metadataEntryExpr(entry:MetadataEntry):Expr {
		if (entry.name != null && entry.name.indexOf(splicePrefix()) >= 0)
			throw failure("splice inside quoted type metadata is not exported yet");
		final rawParams = entry.params == null ? [] : entry.params;
		return object([
			field("name", make(EConst(CString(entry.name, DoubleQuotes)))),
			field("params", array([for (param in rawParams) reifyExpr(param)])),
			field("pos", positionObject(entry.pos != null ? entry.pos : position))
		]);
	}

	function reifyExpr(value:Expr):Expr {
		final reified = new MacroReificationSyntax([], (_, _, _) -> throw failure("splice inside quoted type metadata is not exported yet"), false,
			true).expression(value);
		return new MacroSyntaxExport(new MacroSyntaxPositions(positionFile(position)), null, false, true).quotation(reified, position);
	}

	function accessExpr(value:Access):Expr {
		final name = switch value {
			case APublic: "APublic";
			case APrivate: "APrivate";
			case AStatic: "AStatic";
			case AOverride: "AOverride";
			case ADynamic: "ADynamic";
			case AInline: "AInline";
			case AMacro: "AMacro";
			case AFinal: "AFinal";
			case AExtern: "AExtern";
			case AAbstract: "AAbstract";
			case AOverload: "AOverload";
		};
		return make(EConst(CIdent(name)));
	}

	function positionObject(pos:Position):Expr {
		final facts:hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition = cast pos;
		final file = facts != null && facts.file != null ? facts.file : "?";
		final min = facts != null ? facts.min : 0;
		final max = facts != null ? facts.max : 0;
		return object([
			field("file", make(EConst(CString(file, DoubleQuotes)))),
			field("min", make(EConst(CInt(Std.string(min), null)))),
			field("max", make(EConst(CInt(Std.string(max), null))))
		]);
	}

	function optionalComplexType(type:Null<ComplexType>):Expr
		return type == null ? nullExpr() : complexType(type);

	function optionalExpr(value:Null<Expr>):Expr
		return value == null ? nullExpr() : reifyExpr(value);

	function boolExpr(value:Bool):Expr
		return make(EConst(CIdent(value ? "true" : "false")));

	function nullExpr():Expr
		return make(EConst(CIdent("null")));

	function typePath(path:TypePath):Expr {
		final parameters = path.params == null ? [] : path.params;
		final name = authoredName(path.name);
		if (path.pack.length == 0 && isSplice(name)) {
			final value = text(name);
			if (parameters.length == 0)
				return value;
			return object([
				field("pack", make(EField(value, "pack"))),
				field("name", make(EField(value, "name"))),
				field("sub", make(EField(value, "sub"))),
				field("params", array([for (parameter in parameters) typeParameter(parameter)]))
			]);
		}
		final fields = [
			field("pack", array([for (segment in path.pack) text(authoredName(segment))])),
			field("name", text(name)),
			field("params", array([for (parameter in parameters) typeParameter(parameter)]))
		];
		if (path.sub != null)
			fields.push(field("sub", text(authoredName(path.sub))));
		return object(fields);
	}

	function typeParameter(parameter:TypeParam):Expr {
		return switch parameter {
			case TPType(type): constructor("TPType", [complexType(type)]);
			case TPExpr(_): throw failure("an expression type parameter inside a type quotation is not exported yet");
		};
	}

	/** A name as upstream writes it: `$name` is the identifier `name`, any other name a string. */
	function text(value:String):Expr
		return make(isSplice(value) ? EConst(CIdent(value.substr(1))) : EConst(CString(value, DoubleQuotes)));

	function constructor(name:String, arguments:Array<Expr>):Expr
		return make(ECall(make(EConst(CIdent(name))), arguments));

	static function field(name:String, value:Expr):ObjectField
		return {field: name, expr: value, quotes: Unquoted};

	function array(values:Array<Expr>):Expr
		return make(EArrayDecl(values));

	function object(fields:Array<ObjectField>):Expr
		return make(EObjectDecl(fields));

	function make(definition:ExprDef):Expr
		return {expr: definition, pos: position};

	static function failure(message:String):String
		return "macro syntax export: " + message;
}
