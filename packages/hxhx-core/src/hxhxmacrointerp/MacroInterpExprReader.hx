package hxhxmacrointerp;

import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpOps.boolean;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Validate mutable interpreter data before exposing it as syntax. Constructor
	identity, arity and payloads are checked independently. The recursive paths
	are bounded even for cyclic values, and charge the calling VM during dispatch. */
class MacroInterpExprReader {
	final vm:Null<MacroTypedExprInterp>;
	final sources:Null<ObjectMap<Expr, Value>>;
	final traversal = new SyntaxTraversal();

	public function new(?vm:MacroTypedExprInterp, ?sources:ObjectMap<Expr, Value>) {
		this.vm = vm;
		this.sources = sources;
	}

	function enter() {
		vm?.spend(1);
		traversal.enter();
	}

	extern inline function optional<T>(v:Value, read:Value->T):Null<T>
		return v == VNull ? null : read(v);

	extern inline function tag<T:EnumValue>(v:Value, kind:Enum<T>):{name:String, args:Array<Value>} {
		return checkedTag(v, Type.getEnumName(kind), Type.getEnumConstructs(kind));
	}

	function checkedTag(v:Value, expected:String, constructors:Array<String>):{name:String, args:Array<Value>} {
		if (v == null)
			throw new Unsupported("Missing " + expected);
		return switch v {
			case VEnum(owner, name, index, args, _) if (owner == expected && name != null && constructors[index] == name && args != null):
				// TDClass has the widest payload in the syntax vocabulary. Bound the
				// raw-null scan before matching the exact arity of each constructor.
				if (args.length > 5 || args.contains(null))
					throw new Unsupported("Invalid payload for " + name);
				{name: name, args: args};
			default: throw new Unsupported("Invalid constructor for " + expected);
		}
	}

	/** Only zero-argument constructors can be selected by index alone. */
	extern inline function atom<T:EnumValue>(v:Value, kind:Enum<T>, values:Array<T>):T {
		final t = tag(v, kind);
		var found:Null<T> = null;
		if (t.args.length == 0)
			for (value in values)
				if (value.getName() == t.name)
					found = value;
		return found ?? throw new Unsupported("Invalid arguments for " + t.name);
	}

	function list<T>(v:Value, read:Value->T):Array<T> {
		return switch v {
			case VArray(items, _) if (items != null):
				vm?.spend(items.length);
				[
					for (item in items)
						read(item ?? throw new Unsupported("Missing syntax element"))
				];
			default: throw new Unsupported("Expected syntax array");
		}
	}

	public function expr(v:Value):Expr {
		vm?.spend(1);
		final r = record(v, ["expr", "pos"]);
		final result:Expr = {expr: null, pos: decodePosition(member(r, "pos"))};
		traversal.schedule(() -> result.expr = exprDef(member(r, "expr")));
		sources?.set(result, v);
		return result;
	}

	public function exprDef(v:Value):ExprDef {
		final t = tag(v, ExprDef);
		return switch [t.name, t.args] {
			case ["EConst", [c]]: EConst(constant(c));
			case ["EArray", [a, b]]: EArray(expr(a), expr(b));
			case ["EBinop", [op, a, b]]: EBinop(binop(op), expr(a), expr(b));
			case ["EField", [e, f, k]]: EField(expr(e), text(f), optional(k, x -> atom(x, EFieldKind, Type.allEnums(EFieldKind))));
			case ["EParenthesis", [e]]: EParenthesis(expr(e));
			case ["EObjectDecl", [fields]]: EObjectDecl(list(fields, objectField));
			case ["EArrayDecl", [xs]]: EArrayDecl(list(xs, expr));
			case ["ECall", [fn, args]]: ECall(expr(fn), list(args, expr));
			case ["ENew", [path, args]]: ENew(typePath(path), list(args, expr));
			case ["EUnop", [op, post, e]]: EUnop(unop(op), boolean(post), expr(e));
			case ["EVars", [vars]]: EVars(list(vars, variable));
			case ["EFunction", [kind, f]]: EFunction(optional(kind, functionKind), func(f));
			case ["EBlock", [xs]]: EBlock(list(xs, expr));
			case ["EFor", [it, e]]: EFor(expr(it), expr(e));
			case ["EIf", [c, a, b]]: EIf(expr(c), expr(a), optional(b, expr));
			case ["EWhile", [c, b, normal]]: EWhile(expr(c), expr(b), boolean(normal));
			case ["ESwitch", [e, cases, fallback]]: ESwitch(expr(e), list(cases, branch), optional(fallback, switchDefault));
			case ["ETry", [e, catches]]: ETry(expr(e), list(catches, handler));
			case ["EReturn", [e]]: EReturn(optional(e, expr));
			case ["EBreak", []]: EBreak;
			case ["EContinue", []]: EContinue;
			case ["EUntyped", [e]]: EUntyped(expr(e));
			case ["EThrow", [e]]: EThrow(expr(e));
			case ["ECast", [e, ct]]: ECast(expr(e), optional(ct, complexType));
			case ["EDisplay", [e, k]]: EDisplay(expr(e), displayKind(k));
			case ["ETernary", [c, a, b]]: ETernary(expr(c), expr(a), expr(b));
			case ["ECheckType", [e, ct]]: ECheckType(expr(e), complexType(ct));
			case ["EMeta", [m, e]]: EMeta(metadataEntry(m), expr(e));
			case ["EIs", [e, ct]]: EIs(expr(e), complexType(ct));
			default: throw new Unsupported("Malformed ExprDef " + t.name);
		}
	}

	/** Recognize the empty default marker only in its dedicated enum slot. */
	function switchDefault(v:Value):Expr {
		final r = record(v, ["expr", "pos"]);
		if (member(r, "expr") == VNull)
			return {expr: null, pos: optional(member(r, "pos"), decodePosition)};
		return expr(v);
	}

	public function constant(v:Value):Constant {
		final t = tag(v, Constant);
		return switch [t.name, t.args] {
			case ["CInt", [n, s]]: CInt(text(n), optional(s, text));
			case ["CFloat", [n, s]]: CFloat(text(n), optional(s, text));
			case ["CString", [s, k]]: CString(text(s), optional(k, x -> atom(x, StringLiteralKind, Type.allEnums(StringLiteralKind))));
			case ["CIdent", [s]]: CIdent(text(s));
			case ["CRegexp", [r, opt]]: CRegexp(text(r), text(opt));
			default: throw new Unsupported("Malformed Constant " + t.name);
		}
	}

	public function binop(v:Value):Binop {
		enter();
		final t = tag(v, Binop);
		final result = switch [t.name, t.args] {
			case ["OpAssignOp", [inner]]: OpAssignOp(binop(inner));
			default: atom(v, Binop, Type.allEnums(Binop));
		}
		traversal.leave();
		return result;
	}

	public function unop(v:Value):Unop
		return atom(v, Unop, Type.allEnums(Unop));

	public function access(v:Value):Access
		return atom(v, Access, Type.allEnums(Access));

	function functionKind(v:Value):FunctionKind {
		final t = tag(v, FunctionKind);
		return switch [t.name, t.args] {
			case ["FNamed", [n, b]]: FNamed(text(n), optional(b, boolean));
			default: atom(v, FunctionKind, Type.allEnums(FunctionKind));
		}
	}

	function displayKind(v:Value):DisplayKind {
		final t = tag(v, DisplayKind);
		return switch [t.name, t.args] {
			case ["DKPattern", [b]]: DKPattern(boolean(b));
			default: atom(v, DisplayKind, Type.allEnums(DisplayKind));
		}
	}

	public function branch(v:Value):Case {
		final r = record(v, ["values", "guard", "expr"]);
		final c:Case = {values: list(member(r, "values"), expr)};
		if (r.exists("guard"))
			c.guard = optional(member(r, "guard"), expr);
		if (r.exists("expr"))
			c.expr = optional(member(r, "expr"), expr);
		return c;
	}

	public function handler(v:Value):Catch {
		final r = record(v, ["name", "type", "expr"]);
		final c:Catch = {name: text(member(r, "name")), expr: expr(member(r, "expr"))};
		if (r.exists("type"))
			c.type = optional(member(r, "type"), complexType);
		return c;
	}

	public function objectField(v:Value):ObjectField {
		final r = record(v, ["field", "expr", "quotes"]);
		final f:ObjectField = {field: text(member(r, "field")), expr: expr(member(r, "expr"))};
		if (r.exists("quotes"))
			f.quotes = optional(member(r, "quotes"), x -> atom(x, QuoteStatus, Type.allEnums(QuoteStatus)));
		return f;
	}

	public function variable(v:Value):Var {
		final r = record(v, ["name", "namePos", "type", "expr", "isFinal", "isStatic", "meta"]);
		final x:Var = {name: text(member(r, "name"))};
		if (r.exists("namePos"))
			x.namePos = optional(member(r, "namePos"), decodePosition);
		if (r.exists("type"))
			x.type = optional(member(r, "type"), complexType);
		if (r.exists("expr"))
			x.expr = optional(member(r, "expr"), expr);
		if (r.exists("isFinal"))
			x.isFinal = optional(member(r, "isFinal"), boolean);
		if (r.exists("isStatic"))
			x.isStatic = optional(member(r, "isStatic"), boolean);
		if (r.exists("meta"))
			x.meta = metadata(member(r, "meta"));
		return x;
	}

	public function complexType(v:Value):ComplexType {
		enter();
		final t = tag(v, ComplexType);
		final result = switch [t.name, t.args] {
			case ["TPath", [p]]: TPath(typePath(p));
			case ["TFunction", [args, ret]]: TFunction(list(args, complexType), complexType(ret));
			case ["TAnonymous", [fields]]: TAnonymous(list(fields, field));
			case ["TParent", [inner]]: TParent(complexType(inner));
			case ["TExtend", [paths, fields]]: TExtend(list(paths, typePath), list(fields, field));
			case ["TOptional", [inner]]: TOptional(complexType(inner));
			case ["TNamed", [n, inner]]: TNamed(text(n), complexType(inner));
			case ["TIntersection", [ts]]: TIntersection(list(ts, complexType));
			default: throw new Unsupported("Malformed ComplexType " + t.name);
		}
		traversal.leave();
		return result;
	}

	public function typePath(v:Value):TypePath {
		final r = record(v, ["pack", "name", "params", "sub"]);
		final p:TypePath = {pack: list(member(r, "pack"), text), name: text(member(r, "name"))};
		if (r.exists("params"))
			p.params = optional(member(r, "params"), x -> list(x, typeParam));
		if (r.exists("sub"))
			p.sub = optional(member(r, "sub"), text);
		return p;
	}

	function typeParam(v:Value):TypeParam {
		final t = tag(v, TypeParam);
		return switch [t.name, t.args] {
			case ["TPType", [ct]]: TPType(complexType(ct));
			case ["TPExpr", [e]]: TPExpr(expr(e));
			default: throw new Unsupported("Malformed TypeParam " + t.name);
		}
	}

	function declaration(v:Value):TypeParamDecl {
		enter();
		final r = record(v, ["name", "constraints", "defaultType", "params", "meta"]);
		final p:TypeParamDecl = {name: text(member(r, "name"))};
		if (r.exists("constraints"))
			p.constraints = optional(member(r, "constraints"), x -> list(x, complexType));
		if (r.exists("defaultType"))
			p.defaultType = optional(member(r, "defaultType"), complexType);
		if (r.exists("params"))
			p.params = optional(member(r, "params"), x -> list(x, declaration));
		if (r.exists("meta"))
			p.meta = metadata(member(r, "meta"));
		traversal.leave();
		return p;
	}

	public function func(v:Value):Function {
		final r = record(v, ["args", "ret", "expr", "params"]);
		final f:Function = {args: list(member(r, "args"), functionArg)};
		if (r.exists("ret"))
			f.ret = optional(member(r, "ret"), complexType);
		if (r.exists("expr"))
			f.expr = optional(member(r, "expr"), expr);
		if (r.exists("params"))
			f.params = optional(member(r, "params"), x -> list(x, declaration));
		return f;
	}

	public function functionArg(v:Value):FunctionArg {
		final r = record(v, ["name", "opt", "type", "value", "meta"]);
		final a:FunctionArg = {name: text(member(r, "name"))};
		if (r.exists("opt"))
			a.opt = optional(member(r, "opt"), boolean);
		if (r.exists("type"))
			a.type = optional(member(r, "type"), complexType);
		if (r.exists("value"))
			a.value = optional(member(r, "value"), expr);
		if (r.exists("meta"))
			a.meta = metadata(member(r, "meta"));
		return a;
	}

	function metadata(v:Value):Metadata
		return optional(v, x -> list(x, metadataEntry));

	public function metadataEntry(v:Value):MetadataEntry {
		final r = record(v, ["name", "params", "pos"]);
		final m:MetadataEntry = {name: text(member(r, "name")), pos: decodePosition(member(r, "pos"))};
		if (r.exists("params"))
			m.params = optional(member(r, "params"), x -> list(x, expr));
		return m;
	}

	public function importExpr(v:Value):ImportExpr {
		final r = record(v, ["path", "mode"]);
		final mode = member(r, "mode");
		final t = tag(mode, ImportMode);
		return {
			path: list(member(r, "path"), item -> {
				final part = record(item, ["name", "pos"]);
				return {name: text(member(part, "name")), pos: decodePosition(member(part, "pos"))};
			}),
			mode: switch [t.name, t.args] {
				case ["IAsName", [alias]]: IAsName(text(alias));
				default: atom(mode, ImportMode, Type.allEnums(ImportMode));
			}
		};
	}

	/** Decode the complete declaration before the host can register it. */
	public function typeDefinition(v:Value):TypeDefinition {
		final r = record(v, ["pack", "name", "doc", "pos", "meta", "params", "isExtern", "kind", "fields"]);
		final td:TypeDefinition = {
			pack: list(member(r, "pack"), text),
			name: text(member(r, "name")),
			pos: decodePosition(member(r, "pos")),
			kind: definitionKind(member(r, "kind")),
			fields: list(member(r, "fields"), field)
		};
		if (r.exists("doc"))
			td.doc = optional(member(r, "doc"), text);
		if (r.exists("meta"))
			td.meta = metadata(member(r, "meta"));
		if (r.exists("params"))
			td.params = optional(member(r, "params"), x -> list(x, declaration));
		if (r.exists("isExtern"))
			td.isExtern = optional(member(r, "isExtern"), boolean);
		return td;
	}

	function definitionKind(v:Value):TypeDefKind {
		final t = tag(v, TypeDefKind);
		return switch [t.name, t.args] {
			case ["TDClass", [base, interfaces, iface, fin, abs]]:
				TDClass(optional(base, typePath), optional(interfaces, x -> list(x, typePath)), optional(iface, boolean), optional(fin, boolean),
					optional(abs, boolean));
			case ["TDAlias", [ct]]: TDAlias(complexType(ct));
			case ["TDAbstract", [ct, flags, from, to]]:
				TDAbstract(optional(ct, complexType), optional(flags, x -> list(x, abstractFlag)), optional(from, x -> list(x, complexType)),
					optional(to, x -> list(x, complexType)));
			case ["TDField", [kind, modifiers]]: TDField(fieldType(kind), optional(modifiers, x -> list(x, access)));
			default: atom(v, TypeDefKind, Type.allEnums(TypeDefKind));
		}
	}

	function abstractFlag(v:Value):AbstractFlag {
		final t = tag(v, AbstractFlag);
		return switch [t.name, t.args] {
			case ["AbFrom", [ct]]: AbFrom(complexType(ct));
			case ["AbTo", [ct]]: AbTo(complexType(ct));
			default: atom(v, AbstractFlag, Type.allEnums(AbstractFlag));
		}
	}

	public function field(v:Value):Field {
		final r = record(v, ["name", "doc", "access", "kind", "pos", "meta"]);
		final f:Field = {name: text(member(r, "name")), pos: decodePosition(member(r, "pos")), kind: fieldType(member(r, "kind"))};
		if (r.exists("doc"))
			f.doc = optional(member(r, "doc"), text);
		if (r.exists("access"))
			f.access = optional(member(r, "access"), x -> list(x, access));
		if (r.exists("meta"))
			f.meta = metadata(member(r, "meta"));
		return f;
	}

	public function fieldType(v:Value):FieldType {
		final t = tag(v, FieldType);
		return switch [t.name, t.args] {
			case ["FVar", [ct, e]]: FVar(optional(ct, complexType), optional(e, expr));
			case ["FFun", [f]]: FFun(func(f));
			case ["FProp", [get, set, ct, e]]: FProp(text(get), text(set), optional(ct, complexType), optional(e, expr));
			default: throw new Unsupported("Malformed FieldType " + t.name);
		}
	}
}

/** A missing required member must never reach an enum match as host null. */
private function member(fields:StringMap<Value>, name:String):Value
	return fields.get(name) ?? throw new Unsupported("Missing syntax member " + name);

private function record(v:Value, names:Array<String>):StringMap<Value> {
	if (v == null)
		throw new Unsupported("Missing syntax object");
	return switch v {
		case VObject(fields, _) if (fields != null):
			for (name => value in fields)
				if (!names.contains(name) || value == null)
					throw new Unsupported("Unexpected syntax member " + name);
			fields;
		default: throw new Unsupported("Expected syntax object");
	}
}

private function text(v:Value):String {
	return switch v {
		case VString(s) if (s != null): s;
		default: throw new Unsupported("Expected syntax string");
	}
}
