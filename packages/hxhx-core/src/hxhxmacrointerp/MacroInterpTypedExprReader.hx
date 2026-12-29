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
		return v == VNull ? null : expr(v);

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
				{name: text(member(p, "name")), t: decodeType(member(p, "t")), defaultType: t == VNull ? null : decodeType(t)};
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
			extra: extra == VNull ? null : {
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
			case VEnum("haxe.macro.TConstant", name, i, a) if (Type.getEnumConstructs(TConstant)[i] == name):
				switch [name, a] {
					case ["TInt", [VInt(n)]]: TInt(n);
					case ["TFloat", [VString(s)]]: TFloat(s);
					case ["TString", [VString(s)]]: TString(s);
					case ["TBool", [VBool(b)]]: TBool(b);
					case ["TThis", []]: TThis;
					case ["TSuper", []]: TSuper;
					case ["TNull", []]: TNull;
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
			doc: member(v, "doc") == VNull ? null : text(member(v, "doc"))
		};

	function types(v:Value):Array<Type>
		return [for (x in items(v)) decodeType(x)];

	function access(v:Value):FieldAccess
		return switch v {
			case VEnum("haxe.macro.FieldAccess", name, i, a) if (Type.getEnumConstructs(FieldAccess)[i] == name):
				switch [name, a] {
					case ["FInstance", [c, ts, f]]: FInstance(classRef(c), types(ts), fieldRef(f));
					case ["FStatic", [c, f]]: FStatic(classRef(c), fieldRef(f));
					case ["FAnon", [f]]: FAnon(fieldRef(f));
					case ["FDynamic", [VString(s)]]: FDynamic(s);
					case ["FClosure", [c, f]]: FClosure(c == VNull ? null : {c: classRef(member(c, "c")), params: types(member(c, "params"))}, fieldRef(f));
					case ["FEnum", [e, f]]: FEnum(enumRef(e), enumField(f));
					default: throw new Unsupported("Malformed field access");
				}
			default: throw new Unsupported("Expected field access");
		}

	function read(name:String, a:Array<Value>):TypedExprDef {
		function list(v:Value):Array<TypedExpr>
			return [for (x in items(v)) expr(x)];
		return switch [name, a] {
			case ["TConst", [c]]: TConst(constant(c));
			case ["TLocal", [v]]: TLocal(variable(v));
			case ["TArray", [x, y]]: TArray(expr(x), expr(y));
			case ["TBinop", [op, x, y]]: TBinop(syntax.binop(op), expr(x), expr(y));
			case ["TField", [e, f]]: TField(expr(e), access(f));
			case ["TTypeExpr", [m]]: TTypeExpr(decodeModule(m));
			case ["TParenthesis", [e]]: TParenthesis(expr(e));
			case ["TThrow", [e]]: TThrow(expr(e));
			case ["TEnumIndex", [e]]: TEnumIndex(expr(e));
			case ["TObjectDecl", [fs]]: TObjectDecl([
					for (f in items(fs))
						{name: text(member(f, "name")), expr: expr(member(f, "expr"))}
				]);
			case ["TArrayDecl", [es]]: TArrayDecl(list(es));
			case ["TBlock", [es]]: TBlock(list(es));
			case ["TCall", [fn, args]]: TCall(expr(fn), list(args));
			case ["TNew", [c, ts, args]]: TNew(classRef(c), types(ts), list(args));
			case ["TUnop", [op, VBool(post), e]]: TUnop(syntax.unop(op), post, expr(e));
			case ["TFunction", [f]]: TFunction(func(f));
			case ["TVar", [v, e]]: TVar(variable(v), opt(e));
			case ["TFor", [v, it, b]]: TFor(variable(v), expr(it), expr(b));
			case ["TIf", [test, yes, no]]: TIf(expr(test), expr(yes), opt(no));
			case ["TWhile", [test, b, VBool(normal)]]: TWhile(expr(test), expr(b), normal);
			case ["TSwitch", [e, cases, other]]: TSwitch(expr(e), [
					for (c in items(cases))
						{values: list(member(c, "values")), expr: expr(member(c, "expr"))}
				], opt(other));
			case ["TTry", [e, catches]]: TTry(expr(e), [
					for (c in items(catches))
						{v: variable(member(c, "v")), expr: expr(member(c, "expr"))}
				]);
			case ["TReturn", [e]]: TReturn(opt(e));
			case ["TBreak", []]: TBreak;
			case ["TContinue", []]: TContinue;
			case ["TCast", [e, m]]: TCast(expr(e), m == VNull ? null : decodeModule(m));
			case ["TMeta", [m, e]]: TMeta(syntax.metadataEntry(m), expr(e));
			case ["TEnumParameter", [e, f, VInt(i)]]: TEnumParameter(expr(e), enumField(f), i);
			case ["TIdent", [VString(s)]]: TIdent(s);
			default: throw new Unsupported("Malformed typed expression " + name);
		}
	}
}
