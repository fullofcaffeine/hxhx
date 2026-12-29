package hxhxmacrointerp;

import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpTypeReader;
import hxhxmacrointerp.MacroInterpTypedTools;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Inverse of TypedWriter for storeTypedExpr. Queue recursive children and
	intern variable records per conversion. This preserves sharing inside the
	new tree without retaining the interpreted records or a previous request. */
class MacroInterpTypedExprReader {
	final syntax = new MacroInterpExprReader();
	final traversal = new SyntaxTraversal();
	final variables = new ObjectMap<StringMap<Value>, TVar>();

	final originals:Null<haxe.ds.IntMap<TVar>>;

	public function new(?originals:haxe.ds.IntMap<TVar>)
		this.originals = originals;

	public function expr(v:Value):TypedExpr {
		final d = definition(v);
		final result:TypedExpr = {t: decodeType(member(v, "t")), pos: decodePosition(member(v, "pos")), expr: null};
		traversal.schedule(() -> result.expr = read(d.name, d.args));
		return result;
	}

	function opt(v:Value):Null<TypedExpr>
		return v.match(VNull) ? null : expr(v);

	function metadata(v:Value):MetaAccess
		return switch v {
			case VNull: null;
			case VMeta(m): m;
			default: throw new Unsupported("Invalid metadata");
		}

	function params(v:Value):Array<TypeParameter>
		return [
			for (p in items(v)) {
				final t = member(p, "defaultType");
				{name: text(member(p, "name")), t: decodeType(member(p, "t")), defaultType: t.match(VNull) ? null : decodeType(t)};
			}
		];

	function variable(v:Value):TVar {
		final record = fields(v);
		final known = variables.get(record);
		if (known != null)
			return known;
		if (originals != null) {
			final source = originals.get(integer(member(v, "id")));
			if (source == null || source.name != text(member(v, "name")))
				throw new Unsupported("Unknown compiler local");
			return source;
		}
		final extra = member(v, "extra");
		final result:TVar = {
			name: text(member(v, "name")),
			id: integer(member(v, "id")),
			capture: boolean(member(v, "capture")),
			t: decodeType(member(v, "t")),
			meta: metadata(member(v, "meta")),
			isStatic: boolean(member(v, "isStatic")),
			extra: extra.match(VNull) ? null : {
				params: params(member(extra, "params")),
				expr: opt(member(extra, "expr"))
			}
		};
		variables.set(record, result);

		return result;
	}

	function func(v:Value):TFunc
		return {
			args: [
				for (a in items(member(v, "args")))
					{v: variable(member(a, "v")), value: opt(member(a, "value"))}
			],
			t: decodeType(member(v, "t")),
			expr: expr(member(v, "expr"))
		};

	function constant(v:Value):TConstant
		return switch v {
			case VEnum("haxe.macro.TConstant", name, i, a, _) if (Type.getEnumConstructs(TConstant)[i] == name):
				switch a {
					case [VInt(n)] if (name == "TInt"): TInt(n);
					case [VString(s)] if (name == "TFloat"): TFloat(s);
					case [VString(s)] if (name == "TString"): TString(s);
					case [VBool(b)] if (name == "TBool"): TBool(b);
					case [] if (name == "TThis"): TThis;
					case [] if (name == "TSuper"): TSuper;
					case [] if (name == "TNull"): TNull;
					default: throw new Unsupported("Malformed typed constant");
				}
			default: throw new Unsupported("Expected typed constant");
		}

	function enumField(v:Value):EnumField
		return {
			name: text(member(v, "name")),
			index: integer(member(v, "index")),
			type: decodeType(member(v, "type")),
			pos: decodePosition(member(v, "pos")),
			params: params(member(v, "params")),
			meta: metadata(member(v, "meta")),
			doc: member(v, "doc").match(VNull) ? null : text(member(v, "doc"))
		};

	function types(v:Value):Array<Type>
		return [for (x in items(v)) decodeType(x)];

	function access(v:Value):FieldAccess
		return switch v {
			case VEnum("haxe.macro.FieldAccess", name, i, a, _) if (Type.getEnumConstructs(FieldAccess)[i] == name):
				switch a {
					case [c, ts, f] if (name == "FInstance"): FInstance(classRef(c), types(ts), fieldRef(f));
					case [c, f] if (name == "FStatic"): FStatic(classRef(c), fieldRef(f));
					case [f] if (name == "FAnon"): FAnon(fieldRef(f));
					case [VString(s)] if (name == "FDynamic"): FDynamic(s);
					case [c, f] if (name == "FClosure"): FClosure(c.match(VNull) ? null : {c: classRef(member(c, "c")), params: types(member(c, "params"))},
							fieldRef(f));
					case [e, f] if (name == "FEnum"): FEnum(enumRef(e), enumField(f));
					default: throw new Unsupported("Malformed field access");
				}
			default: throw new Unsupported("Expected field access");
		}

	function read(name:String, a:Array<Value>):TypedExprDef {
		function list(v:Value):Array<TypedExpr>
			return [for (x in items(v)) expr(x)];
		return switch a {
			case [c] if (name == "TConst"): TConst(constant(c));
			case [v] if (name == "TLocal"): TLocal(variable(v));
			case [x, y] if (name == "TArray"): TArray(expr(x), expr(y));
			case [op, x, y] if (name == "TBinop"): TBinop(syntax.binop(op), expr(x), expr(y));
			case [e, f] if (name == "TField"): TField(expr(e), access(f));
			case [m] if (name == "TTypeExpr"): TTypeExpr(decodeModule(m));
			case [e] if (name == "TParenthesis"): TParenthesis(expr(e));
			case [e] if (name == "TThrow"): TThrow(expr(e));
			case [e] if (name == "TEnumIndex"): TEnumIndex(expr(e));
			case [fs] if (name == "TObjectDecl"): TObjectDecl([
					for (f in items(fs))
						{name: text(member(f, "name")), expr: expr(member(f, "expr"))}
				]);
			case [es] if (name == "TArrayDecl"): TArrayDecl(list(es));
			case [es] if (name == "TBlock"): TBlock(list(es));
			case [fn, args] if (name == "TCall"): TCall(expr(fn), list(args));
			case [c, ts, args] if (name == "TNew"): TNew(classRef(c), types(ts), list(args));
			case [op, VBool(post), e] if (name == "TUnop"): TUnop(syntax.unop(op), post, expr(e));
			case [f] if (name == "TFunction"): TFunction(func(f));
			case [v, e] if (name == "TVar"): TVar(variable(v), opt(e));
			case [v, it, b] if (name == "TFor"): TFor(variable(v), expr(it), expr(b));
			case [test, yes, no] if (name == "TIf"): TIf(expr(test), expr(yes), opt(no));
			case [test, b, VBool(normal)] if (name == "TWhile"): TWhile(expr(test), expr(b), normal);
			case [e, cases, other] if (name == "TSwitch"): TSwitch(expr(e), [
					for (c in items(cases))
						{values: list(member(c, "values")), expr: expr(member(c, "expr"))}
				], opt(other));
			case [e, catches] if (name == "TTry"): TTry(expr(e), [
					for (c in items(catches))
						{v: variable(member(c, "v")), expr: expr(member(c, "expr"))}
				]);
			case [e] if (name == "TReturn"): TReturn(opt(e));
			case [] if (name == "TBreak"): TBreak;
			case [] if (name == "TContinue"): TContinue;
			case [e, m] if (name == "TCast"): TCast(expr(e), m.match(VNull) ? null : decodeModule(m));
			case [m, e] if (name == "TMeta"): TMeta(syntax.metadataEntry(m), expr(e));
			case [e, f, VInt(i)] if (name == "TEnumParameter"): TEnumParameter(expr(e), enumField(f), i);
			case [VString(s)] if (name == "TIdent"): TIdent(s);
			default: throw new Unsupported("Malformed typed expression " + name);
		}
	}
}
