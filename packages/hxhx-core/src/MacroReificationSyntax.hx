import haxe.macro.Expr;
import MacroReificationLowering.MacroReificationHole;

/**
	Write parser syntax that builds a given `haxe.macro.Expr` value when it runs.

	Why
	- A macro quotation (`macro 1 + $v{n}`) is sugar for an expression that constructs the public
	  `haxe.macro.Expr` tree at run time. `MacroReificationLowering` first exports the quoted
	  syntax to an `Expr` value (with placeholder nodes where splices were written) and then asks
	  this class for ordinary syntax that rebuilds that value: fully qualified enum constructors,
	  anonymous objects for the typedef records, string and integer literals, and the authored
	  splice payloads in the placeholders' places.

	What
	- `expression` and `complexType` return `HxExpr` syntax; nothing here is target-specific, the
	  typer and every backend treat the result as ordinary code.
	- Enum constructors are written as `haxe.macro.Expr.<Enum>.<Constructor>(...)`, so the lowered
	  code needs no import in the macro's module. The path is rooted (`HxRootedPath`): a local,
	  parameter, or field named `haxe` in the macro's code does not change what it names.
	- Records are written with every field of the 4.3.7 typedef, absent optional fields as `null`,
	  the same shape `hxhxmacrohost.MacroSyntaxWire` builds in a plugin.
	- Positions become `cast({file: .., min: .., max: ..}, haxe.macro.Expr.Position)`: hxhx
	  compiles `haxe.macro.Expr` in the macro context in every request, where `Position` is an
	  opaque abstract, and this record is what `MacroSyntaxWire` and `Context.getPosInfos` read.
	  Inside `@:pos(p)` every position is the authored expression `p` instead.

	Splice placeholders (see `MacroReificationLowering`):
	- `EConst(CIdent("<hole>"))` stands for an expression, identifier, block, array, or value
	  splice; `ECall(f, [<array hole>])`, `EArrayDecl([<array hole>])` and `EBlock([<array hole>])`
	  splice the payload list itself, as upstream does for a sole `$a{}`;
	- a field name, variable name, or `TypePath.name` that is a placeholder stands for `o.$name` /
	  `var $vname` / `new $tp()`;
	- `EMeta({name: ":pos", params: [<position hole>]}, e)` applies `@:pos(p)` to `e`.
**/
class MacroReificationSyntax {
	static inline final MODULE = "haxe.macro.Expr";

	final holes:Array<MacroReificationHole>;
	final valueSplice:(payload:HxExpr, position:HxExpr, positionOverridden:Bool) -> HxExpr;
	final rooted:Bool;

	/**
		Upstream's own spelling, for syntax a macro receives (`MacroReificationLowering.exportQuotation`):
		enum constructors by their bare names and positions as plain `{file, min, max}` records, as
		upstream's parser writes a quotation (`src/syntax/reification.ml`, `to_pos`).
	**/
	final upstreamSpelling:Bool;

	var positionOverride:Null<HxExpr>;
	var nextPathSpliceId:Int;

	/**
		`valueSplice` builds the `$v{}` constant for a typed payload; the lowering owns that policy
		(with `positionOverridden` true when `@:pos(p)` supplied a `Position` expression directly).
		`rooted` selects rooted paths (`HxRootedPath`); see `MacroReificationLowering.lowerExpression`.
		`upstreamSpelling` writes upstream's bare names and plain position records instead.
	**/
	public function new(holes:Array<MacroReificationHole>, valueSplice:(payload:HxExpr, position:HxExpr, positionOverridden:Bool) -> HxExpr, rooted:Bool,
			upstreamSpelling:Bool = false) {
		this.holes = holes;
		this.valueSplice = valueSplice;
		this.rooted = rooted;
		this.upstreamSpelling = upstreamSpelling;
		positionOverride = null;
		nextPathSpliceId = 0;
	}

	public function expression(value:Expr):HxExpr
		return expr(value);

	public function complexType(value:ComplexType):HxExpr
		return type(value);

	/** Constructing syntax for a `haxe.macro.Expr.TypeDefinition` value (`macro class` / `macro interface`). */
	public function typeDefinition(value:TypeDefinition):HxExpr {
		if (upstreamSpelling) {
			return record(["pack", "name", "pos", "meta", "params", "isExtern", "kind", "fields"], [
				list([for (p in value.pack) str(p)]),
				fieldName(value.name),
				position(value.pos),
				value.meta == null ? list([]) : list([for (m in value.meta) metadataEntry(m)]),
				value.params == null ? list([]) : list([for (p in value.params) classTypeParamDecl(p)]),
				optionalBool(value.isExtern),
				typeDefKind(value.kind),
				list([for (f in value.fields) field(f)])
			]);
		}
		return record(["pack", "name", "doc", "pos", "meta", "params", "isExtern", "kind", "fields"], [
			list([for (p in value.pack) str(p)]),
			fieldName(value.name),
			optionalString(value.doc),
			position(value.pos),
			value.meta == null ? ENull : list([for (m in value.meta) metadataEntry(m)]),
			value.params == null ? ENull : list([for (p in value.params) typeParamDecl(p)]),
			optionalBool(value.isExtern),
			typeDefKind(value.kind),
			list([for (f in value.fields) field(f)])
		]);
	}

	// --- syntax helpers -------------------------------------------------------------------------

	/**
		The constructor path for `haxe.macro.Expr.<owner>.<name>`: rooted (`_root_.haxe...`) when
		lowering for typing so no user name captures `haxe`, or bare `<name>` under `upstreamSpelling`
		to match Haxe 4.3.7's parser reification.
	**/
	public function enumPath(owner:String, name:String):HxExpr
		return upstreamSpelling ? EIdent(name) : HxRootedPath.expression(MODULE + "." + owner + "." + name, rooted);

	/** `haxe.macro.Expr.<owner>.<name>(args)`, or the bare constructor value when it has no payload. */
	function ctor(owner:String, name:String, args:Array<HxExpr>):HxExpr {
		final path = enumPath(owner, name);
		return args.length == 0 ? path : ECall(path, args);
	}

	static function record(names:Array<String>, values:Array<HxExpr>):HxExpr
		return EAnon(names, values);

	static function str(value:String):HxExpr
		return EString(value);

	static function bool(value:Bool):HxExpr
		return EBool(value);

	static function list(values:Array<HxExpr>):HxExpr
		return EArrayDecl(values);

	static function optionalString(value:Null<String>):HxExpr
		return value == null ? ENull : EString(value);

	static function optionalBool(value:Null<Bool>):HxExpr
		return value == null ? ENull : EBool(value);

	// --- splice placeholders --------------------------------------------------------------------

	function holeOf(name:Null<String>):Null<MacroReificationHole> {
		if (name == null || !StringTools.startsWith(name, MacroReificationLowering.HOLE_PREFIX))
			return null;
		final index = Std.parseInt(name.substr(MacroReificationLowering.HOLE_PREFIX.length));
		if (index == null || index < 0 || index >= holes.length)
			throw "macro reification: unknown splice placeholder `" + name + "`";
		return holes[index];
	}

	static function constantHoleName(definition:ExprDef):Null<String> {
		return switch definition {
			case EConst(CIdent(name)) if (StringTools.startsWith(name, MacroReificationLowering.HOLE_PREFIX)): name;
			case _: null;
		};
	}

	function arrayHolePayload(values:Array<Expr>):Null<HxExpr> {
		if (values.length != 1)
			return null;
		return switch holeOf(constantHoleName(values[0].expr)) {
			case ArrayHole(payload): payload;
			case _: null;
		};
	}

	// --- positions ------------------------------------------------------------------------------

	function position(value:Position):HxExpr {
		if (positionOverride != null)
			return positionOverride;
		final facts:hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition = cast value;
		final fields = record(["file", "min", "max"], [str(facts.file), EInt(facts.min), EInt(facts.max)]);
		if (upstreamSpelling)
			return fields;
		// A hinted cast names the destination without an inference variable; the backends emit the record itself.
		// The hint stays unrooted: a type hint is resolved only as a type, so no local, parameter, or
		// field can capture it, and Haxe has no lowercase type or alias that could stand for `haxe`.
		return ECast(fields, MODULE + ".Position");
	}

	function optionalPosition(value:Null<Position>):HxExpr
		return value == null ? ENull : position(value);

	// --- expressions ----------------------------------------------------------------------------

	function expr(value:Expr):HxExpr {
		final hole = holeOf(constantHoleName(value.expr));
		if (hole != null) {
			final at = position(value.pos);
			return switch hole {
				case ExpressionHole(payload): payload;
				case IdentifierHole(payload): exprRecord(ctor("ExprDef", "EConst", [ctor("Constant", "CIdent", [payload])]), at);
				case BlockHole(payload): exprRecord(ctor("ExprDef", "EBlock", [payload]), at);
				case ArrayHole(payload): exprRecord(ctor("ExprDef", "EArrayDecl", [payload]), at);
				case ValueHole(payload): valueSplice(payload, at, positionOverride != null);
				case PathHole(payload):
					if (upstreamSpelling) ECall(HxRootedPath.expression("haxe.macro.MacroStringTools.toFieldExpr", false),
						[payload]); else pathSplice(payload, at);
				case TypePathHole(_) | PositionHole(_) | ComplexTypeHole(_):
					throw "macro reification: a type, type path or position splice was written in expression position";
			};
		}
		switch value.expr {
			case EMeta(entry, inner) if (entry.name == ":pos" && entry.params != null && entry.params.length == 1):
				switch holeOf(constantHoleName(entry.params[0].expr)) {
					case PositionHole(payload):
						final previous = positionOverride;
						positionOverride = payload;
						final rewritten = expr(inner);
						positionOverride = previous;
						return rewritten;
					case null:
					case _:
						throw "macro reification: @:pos requires a position expression";
				}
			case _:
		}
		return exprRecord(exprDef(value.expr), position(value.pos));
	}

	static function exprRecord(definition:HxExpr, position:HxExpr):HxExpr
		return record(["expr", "pos"], [definition, position]);

	/**
		Lower `$p{parts}` to a self-contained target-neutral loop matching
		`haxe.macro.MacroStringTools.toFieldExpr(parts, pos)`: empty arrays evaluate to `null`,
		single elements build `EConst(CIdent(part))`, and longer chains fold left into
		`EField(..., Normal)` while evaluating both `parts` and `pos` once without pulling
		macro-only stdlib helpers (`MacroStringTools` / `Lambda.fold`) into target builds.
	**/
	function pathSplice(payload:HxExpr, at:HxExpr):HxExpr {
		final p = HxPos.unknown();
		final spliceId = nextPathSpliceId++;
		final suffix = spliceId == 0 ? "" : "_" + spliceId;
		final partsName = "__hxhx_p_parts" + suffix;
		final posName = "__hxhx_p_pos" + suffix;
		final exprName = "__hxhx_p_expr" + suffix;
		final idxName = "__hxhx_p_i" + suffix;
		final partName = "__hxhx_p_part" + suffix;
		final partsIdent = HxExpr.EIdent(partsName);
		final posIdent = HxExpr.EIdent(posName);
		final exprIdent = HxExpr.EIdent(exprName);
		final idxIdent = HxExpr.EIdent(idxName);
		final partIdent = HxExpr.EIdent(partName);
		final declParts = HxExpr.EVars([HxExpr.EVariableDeclaration(partsName, "", payload, p, true, false)]);
		final declPos = HxExpr.EVars([HxExpr.EVariableDeclaration(posName, "", at, p, true, false)]);
		final declExpr = HxExpr.EVars([
			HxExpr.EVariableDeclaration(exprName, "Null<haxe.macro.Expr>", HxExpr.ENull, p, false, false)
		]);
		final declIdx = HxExpr.EVars([HxExpr.EVariableDeclaration(idxName, "", HxExpr.EInt(0), p, false, false)]);
		final declPart = HxExpr.EVars([
			HxExpr.EVariableDeclaration(partName, "", HxExpr.EArrayAccess(partsIdent, idxIdent), p, true, false)
		]);
		final firstExpr = exprRecord(ctor("ExprDef", "EConst", [ctor("Constant", "CIdent", [partIdent])]), posIdent);
		final nextExpr = exprRecord(ctor("ExprDef", "EField", [exprIdent, partIdent, ctor("EFieldKind", "Normal", [])]), posIdent);
		final updateExpr = HxExpr.EBinop("=", exprIdent, HxExpr.ETernary(HxExpr.EBinop("==", exprIdent, HxExpr.ENull), firstExpr, nextExpr));
		final stepIdx = HxExpr.EBinop("=", idxIdent, HxExpr.EBinop("+", idxIdent, HxExpr.EInt(1)));
		final loop = HxExpr.EWhile(HxExpr.EBinop("<", idxIdent, HxExpr.EField(partsIdent, "length")), [declPart, updateExpr, stepIdx], true, p, Normal);
		return HxExpr.ESourceGroup([declParts, declPos, declExpr, declIdx, loop, exprIdent], p);
	}

	function optionalExpr(value:Null<Expr>):HxExpr
		return value == null ? ENull : expr(value);

	/** An argument, element, or block list; a sole `$a{}` splice contributes the payload array itself. */
	function exprs(values:Array<Expr>):HxExpr {
		final spliced = arrayHolePayload(values);
		return spliced != null ? spliced : list([for (value in values) expr(value)]);
	}

	function def(name:String, args:Array<HxExpr>):HxExpr
		return ctor("ExprDef", name, args);

	function exprDef(value:ExprDef):HxExpr {
		return switch value {
			case EConst(c): def("EConst", [constant(c)]);
			case EArray(e1, e2): def("EArray", [expr(e1), expr(e2)]);
			case EBinop(op, e1, e2): def("EBinop", [binop(op), expr(e1), expr(e2)]);
			case EField(e, field, kind): def("EField", [expr(e), fieldName(field), fieldKind(kind)]);
			case EParenthesis(e): def("EParenthesis", [expr(e)]);
			case EObjectDecl(fields): def("EObjectDecl", [list([for (field in fields) objectField(field)])]);
			case EArrayDecl(values): def("EArrayDecl", [exprs(values)]);
			case ECall(e, params): def("ECall", [expr(e), exprs(params)]);
			case ENew(t, params): def("ENew", [typePath(t), exprs(params)]);
			case EUnop(op, postFix, e): def("EUnop", [unop(op), bool(postFix), expr(e)]);
			case EVars(vars): def("EVars", [list([for (v in vars) variable(v)])]);
			case EFunction(kind, f): def("EFunction", [functionKind(kind), func(f)]);
			case EBlock(exprList): def("EBlock", [exprs(exprList)]);
			case EFor(it, e): def("EFor", [expr(it), expr(e)]);
			case EIf(econd, eif, eelse): def("EIf", [expr(econd), expr(eif), optionalExpr(eelse)]);
			case EWhile(econd, e, normalWhile): def("EWhile", [expr(econd), expr(e), bool(normalWhile)]);
			case ESwitch(e, cases, edef): def("ESwitch", [
					expr(e),
					list([for (c in cases) switchCase(c)]),
					edef == null || edef.expr == null ? ENull : expr(edef)
				]);
			case ETry(e, catches): def("ETry", [expr(e), list([for (c in catches) catchClause(c)])]);
			case EReturn(e): def("EReturn", [optionalExpr(e)]);
			case EBreak: def("EBreak", []);
			case EContinue: def("EContinue", []);
			case EUntyped(e): def("EUntyped", [expr(e)]);
			case EThrow(e): def("EThrow", [expr(e)]);
			case ECast(e, t): def("ECast", [expr(e), optionalType(t)]);
			case ETernary(econd, eif, eelse): def("ETernary", [expr(econd), expr(eif), expr(eelse)]);
			case ECheckType(e, t): def("ECheckType", [expr(e), type(t)]);
			case EMeta(s, e): def("EMeta", [metadataEntry(s), expr(e)]);
			case EIs(e, t): def("EIs", [expr(e), type(t)]);
			case EDisplay(_, _): throw "macro reification: display syntax cannot be quoted";
		};
	}

	/** `o.$name` and `var $vname` carry the authored name expression; any other name is its literal text. */
	function fieldName(field:String):HxExpr {
		if (StringTools.startsWith(field, MacroReificationLowering.FIELD_SPLICE_PREFIX))
			return EIdent(field.substr(MacroReificationLowering.FIELD_SPLICE_PREFIX.length));
		return str(field);
	}

	function constant(value:Constant):HxExpr {
		return switch value {
			case CInt(v, s): ctor("Constant", "CInt", [str(v), optionalString(s)]);
			case CFloat(f, s): ctor("Constant", "CFloat", [str(f), optionalString(s)]);
			case CString(s, kind): ctor("Constant", "CString", [str(s), kind == null ? ENull : stringKind(kind)]);
			case CIdent(s): ctor("Constant", "CIdent", [str(s)]);
			case CRegexp(r, opt): ctor("Constant", "CRegexp", [str(r), str(opt)]);
		};
	}

	function stringKind(value:StringLiteralKind):HxExpr {
		return switch value {
			case DoubleQuotes: ctor("StringLiteralKind", "DoubleQuotes", []);
			case SingleQuotes: ctor("StringLiteralKind", "SingleQuotes", []);
		};
	}

	function fieldKind(value:Null<EFieldKind>):HxExpr {
		return switch value {
			case null: ENull;
			case Normal: ctor("EFieldKind", "Normal", []);
			case Safe: ctor("EFieldKind", "Safe", []);
		};
	}

	function binop(value:Binop):HxExpr
		return HxMacroBinaryOperator.renderOperation(value, (name, args) -> ctor("Binop", name, args));

	function unop(value:Unop):HxExpr {
		final name = switch value {
			case OpIncrement: "OpIncrement";
			case OpDecrement: "OpDecrement";
			case OpNot: "OpNot";
			case OpNeg: "OpNeg";
			case OpNegBits: "OpNegBits";
			case OpSpread: "OpSpread";
		};
		return ctor("Unop", name, []);
	}

	function quoteStatus(value:Null<QuoteStatus>):HxExpr {
		return switch value {
			case null: ENull;
			case Unquoted: ctor("QuoteStatus", "Unquoted", []);
			case Quoted: ctor("QuoteStatus", "Quoted", []);
		};
	}

	function objectField(value:ObjectField):HxExpr
		return record(["field", "expr", "quotes"], [str(value.field), expr(value.expr), quoteStatus(value.quotes)]);

	/**
		Build the `haxe.macro.Var` record for one `EVars` declarator.

		Literal variable names emit string literals; spliced names (`macro var $vname = ...`,
		`macro final $vname = ...`) go through `fieldName` so they emit the authored identifier
		expression (`EIdent(vname)`) that supplies the variable name string at macro run time.
	**/
	function variable(value:Var):HxExpr {
		return record(["name", "namePos", "type", "expr", "isFinal", "isStatic", "meta"], [
			fieldName(value.name),
			optionalPosition(value.namePos),
			optionalType(value.type),
			optionalExpr(value.expr),
			optionalBool(value.isFinal),
			optionalBool(value.isStatic),
			optionalMetadata(value.meta)
		]);
	}

	function switchCase(value:Case):HxExpr
		return record(["values", "guard", "expr"], [
			list([for (v in value.values) expr(v)]),
			optionalExpr(value.guard),
			optionalExpr(value.expr)
		]);

	function catchClause(value:Catch):HxExpr
		return record(["name", "type", "expr"], [str(value.name), optionalType(value.type), expr(value.expr)]);

	function functionKind(value:Null<FunctionKind>):HxExpr {
		return switch value {
			case null: ENull;
			case FAnonymous: ctor("FunctionKind", "FAnonymous", []);
			case FArrow: ctor("FunctionKind", "FArrow", []);
			case FNamed(name, inlined): ctor("FunctionKind", "FNamed", [str(name), optionalBool(inlined)]);
		};
	}

	function func(value:Function):HxExpr {
		return record(["args", "ret", "expr", "params"], [
			list([for (arg in value.args) functionArg(arg)]),
			optionalType(value.ret),
			optionalExpr(value.expr),
			value.params == null ? (upstreamSpelling ? list([]) : ENull) : list([for (p in value.params) typeParamDecl(p)])
		]);
	}

	function functionArg(value:FunctionArg):HxExpr {
		if (upstreamSpelling) {
			// Upstream Haxe 4.3.7 `reification.ml` (`to_arg`) writes `name`, `opt`, `type`, and
			// includes `value` only when present; it omits `meta`.
			final names = ["name", "opt", "type"];
			final values:Array<HxExpr> = [str(value.name), optionalBool(value.opt), optionalType(value.type)];
			if (value.value != null) {
				names.push("value");
				values.push(expr(value.value));
			}
			return record(names, values);
		}
		return record(["name", "opt", "type", "value", "meta"], [
			str(value.name),
			optionalBool(value.opt),
			optionalType(value.type),
			optionalExpr(value.value),
			optionalMetadata(value.meta)
		]);
	}

	function metadataEntry(value:MetadataEntry):HxExpr {
		return record(["name", "params", "pos"], [
			str(value.name),
			value.params == null ? ENull : list([for (p in value.params) expr(p)]),
			position(value.pos)
		]);
	}

	function optionalMetadata(value:Null<Metadata>):HxExpr
		return value == null ? ENull : list([for (entry in value) metadataEntry(entry)]);

	function typeParamDecl(value:TypeParamDecl):HxExpr {
		if (upstreamSpelling) {
			// Upstream Haxe 4.3.7 `reification.ml` (`to_tparam_decl`) writes `name`, `constraints`
			// (null when empty), and `params` (`[]` when empty), omitting `defaultType` and `meta`.
			return record(["name", "constraints", "params"], [
				str(value.name),
				value.constraints == null || value.constraints.length == 0 ? ENull : list([for (c in value.constraints) type(c)]),
				value.params == null ? list([]) : list([for (p in value.params) typeParamDecl(p)])
			]);
		}
		return record(["name", "constraints", "defaultType", "params", "meta"], [
			str(value.name),
			value.constraints == null ? ENull : list([for (c in value.constraints) type(c)]),
			optionalType(value.defaultType),
			value.params == null ? ENull : list([for (p in value.params) typeParamDecl(p)]),
			optionalMetadata(value.meta)
		]);
	}

	// --- types ----------------------------------------------------------------------------------

	function optionalType(value:Null<ComplexType>):HxExpr
		return value == null ? ENull : type(value);

	function type(value:ComplexType):HxExpr {
		return switch value {
			case TPath(p) if (p.pack.length == 0
				&& (p.params == null || p.params.length == 0)
				&& p.sub == null
				&& isComplexTypeHole(p.name)):
				switch holeOf(typeHoleName(p.name)) {
					case ComplexTypeHole(payload): payload;
					case _: throw "macro reification: unexpected type hole";
				}
			case TPath(p): ctor("ComplexType", "TPath", [typePath(p)]);
			case TFunction(args, ret): ctor("ComplexType", "TFunction", [list([for (a in args) type(a)]), type(ret)]);
			case TAnonymous(fields): ctor("ComplexType", "TAnonymous", [list([for (f in fields) field(f)])]);
			case TParent(t): ctor("ComplexType", "TParent", [type(t)]);
			case TExtend(p, fields): ctor("ComplexType", "TExtend", [list([for (tp in p) typePath(tp)]), list([for (f in fields) field(f)])]);
			case TOptional(t): ctor("ComplexType", "TOptional", [type(t)]);
			case TNamed(n, t): ctor("ComplexType", "TNamed", [str(n), type(t)]);
			case TIntersection(tl): ctor("ComplexType", "TIntersection", [list([for (t in tl) type(t)])]);
		};
	}

	/** The hole name behind a type placeholder (`MacroReificationLowering.TYPE_HOLE_PREFIX`), or null. */
	static function typeHoleName(name:String):Null<String>
		return name != null
			&& StringTools.startsWith(name,
				MacroReificationLowering.TYPE_HOLE_PREFIX) ? MacroReificationLowering.HOLE_PREFIX +
				name.substr(MacroReificationLowering.TYPE_HOLE_PREFIX.length) : null;

	function isComplexTypeHole(name:String):Bool {
		final hole = typeHoleName(name);
		return hole != null && holeOf(hole) != null && holeOf(hole).match(ComplexTypeHole(_));
	}

	/**
		Render a `TypePath`, expanding a `$tp` splice either directly (when written without generic
		arguments, as in `new $tp()` or `extends $tp`) or as a record copying `pack`, `name`, and
		`sub` with the authored `params` (when written with generic arguments, as in `extends
		$tp<Int>` or `new $tp<$inner<T>>()` or `var x:$tp<Int>`), matching upstream Haxe 4.3.7.
	**/
	function typePath(value:TypePath):HxExpr {
		final directHole = holeOf(value.name);
		final parameterizedTypeHole = directHole == null
			&& value.pack.length == 0
			&& value.sub == null ? holeOf(typeHoleName(value.name)) : null;
		final hole = directHole != null ? directHole : parameterizedTypeHole;
		if (hole != null) {
			final payload = switch hole {
				case TypePathHole(expr) | ComplexTypeHole(expr): expr;
				case _: throw "macro reification: only a `TypePath` value can be spliced into a type path";
			};
			if (value.params == null || value.params.length == 0)
				return payload;
			final params = list([for (p in value.params) typeParam(p)]);
			return record(["pack", "name", "sub", "params"], [
				HxExpr.EField(payload, "pack"),
				HxExpr.EField(payload, "name"),
				HxExpr.EField(payload, "sub"),
				params
			]);
		}
		final names = ["pack", "name", "params"];
		final values:Array<HxExpr> = [
			list([for (p in value.pack) str(p)]),
			str(value.name),
			value.params == null ? ENull : list([for (p in value.params) typeParam(p)])
		];
		// Upstream writes `sub` only when the path names one (`src/syntax/reification.ml`, `to_tpath`).
		if (!upstreamSpelling || value.sub != null) {
			names.push("sub");
			values.push(optionalString(value.sub));
		}
		return record(names, values);
	}

	function typeParam(value:TypeParam):HxExpr {
		return switch value {
			case TPType(t): ctor("TypeParam", "TPType", [type(t)]);
			case TPExpr(e): ctor("TypeParam", "TPExpr", [expr(e)]);
		};
	}

	function classTypeParamDecl(value:TypeParamDecl):HxExpr {
		// Upstream Haxe 4.3.7 writes class `TypeDefinition.params` with all five fields in
		// `(name, params, meta, constraints, defaultType)` order and empty arrays instead of null.
		return record(["name", "params", "meta", "constraints", "defaultType"], [
			str(value.name),
			value.params == null ? list([]) : list([for (p in value.params) classTypeParamDecl(p)]),
			value.meta == null ? list([]) : list([for (m in value.meta) metadataEntry(m)]),
			value.constraints == null ? list([]) : list([for (c in value.constraints) type(c)]),
			optionalType(value.defaultType)
		]);
	}

	function typeDefKind(value:TypeDefKind):HxExpr {
		return switch value {
			case TDEnum: ctor("TypeDefKind", "TDEnum", []);
			case TDStructure: ctor("TypeDefKind", "TDStructure", []);
			case TDClass(superClass, interfaces, isInterface, isFinal, isAbstract):
				ctor("TypeDefKind", "TDClass", [
					superClass == null ? ENull : typePath(superClass),
					interfaces == null ? list([]) : list([for (iface in interfaces) typePath(iface)]),
					optionalBool(isInterface),
					optionalBool(isFinal),
					optionalBool(isAbstract)
				]);
			case TDAlias(t): ctor("TypeDefKind", "TDAlias", [type(t)]);
			case TDAbstract(tthis, flags, from, to):
				ctor("TypeDefKind", "TDAbstract", [
					optionalType(tthis),
					flags == null ? ENull : list([for (flag in flags) abstractFlag(flag)]),
					from == null ? ENull : list([for (t in from) type(t)]),
					to == null ? ENull : list([for (t in to) type(t)])
				]);
			case TDField(kind, access):
				ctor("TypeDefKind", "TDField", [
					fieldType(kind),
					access == null ? ENull : list([for (a in access) this.access(a)])
				]);
		};
	}

	function abstractFlag(value:AbstractFlag):HxExpr {
		return switch value {
			case AbEnum: ctor("AbstractFlag", "AbEnum", []);
			case AbFrom(ct): ctor("AbstractFlag", "AbFrom", [type(ct)]);
			case AbTo(ct): ctor("AbstractFlag", "AbTo", [type(ct)]);
		};
	}

	function field(value:Field):HxExpr {
		if (upstreamSpelling) {
			// Upstream omits `doc`, `access`, and `meta` when absent or empty on quoted fields.
			final names = ["name"];
			final values:Array<HxExpr> = [fieldName(value.name)];
			if (value.doc != null) {
				names.push("doc");
				values.push(str(value.doc));
			}
			if (value.access != null && value.access.length > 0) {
				names.push("access");
				values.push(list([for (a in value.access) access(a)]));
			}
			names.push("kind");
			values.push(fieldType(value.kind));
			names.push("pos");
			values.push(position(value.pos));
			if (value.meta != null && value.meta.length > 0) {
				names.push("meta");
				values.push(list([for (m in value.meta) metadataEntry(m)]));
			}
			return record(names, values);
		}
		return record(["name", "doc", "access", "kind", "pos", "meta"], [
			fieldName(value.name),
			optionalString(value.doc),
			value.access == null ? ENull : list([for (a in value.access) access(a)]),
			fieldType(value.kind),
			position(value.pos),
			optionalMetadata(value.meta)
		]);
	}

	function access(value:Access):HxExpr {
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
		return ctor("Access", name, []);
	}

	function fieldType(value:FieldType):HxExpr {
		return switch value {
			case FVar(t, e): ctor("FieldType", "FVar", [optionalType(t), optionalExpr(e)]);
			case FFun(f): ctor("FieldType", "FFun", [func(f)]);
			case FProp(get, set, t, e): ctor("FieldType", "FProp", [str(get), str(set), optionalType(t), optionalExpr(e)]);
		};
	}
}
