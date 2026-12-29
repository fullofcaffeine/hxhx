package hxhxmacrointerp;

import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpTypeCodec;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** One projection per read. Declaration references stay lazy, so a class
	initializer can mention its own class without expanding it again. */
function encodeTypedExpr(e:TypedExpr):Value
	return new TypedWriter().expr(e);

/** A live compiler attaches private identity to a local declaration. Only
	the adapter for the originating request may give that declaration back
	to storeTypedExpr. The standalone reader always rebuilds ordinary records. */
class CompilerLocals {
	final originals = new haxe.ds.IntMap<TVar>();

	public final writer:TypeWriter;

	public function new(?map:(Type, Type->Type) -> Type)
		writer = new TypeWriter(this, map);

	public function remember(v:TVar)
		originals.set(v.id, v);

	public function project(e:TypedExpr):Value
		return new TypedWriter(this).expr(e);

	public function read(v:Value):TypedExpr
		return new MacroInterpTypedExprReader(originals).expr(v);
}

private class TypedWriter {
	final syntax = new MacroInterpExprWriter();
	final traversal = new SyntaxTraversal();
	final variables = new ObjectMap<TVar, Value>();

	final locals:Null<CompilerLocals>;
	final writer:TypeWriter;

	public function new(?locals:CompilerLocals) {
		this.locals = locals;
		writer = locals?.writer ?? new TypeWriter();
	}

	/** Queue children before descending. This bounds the path even when
		the caller supplies a recursive expression outside a compiler. */
	public function expr(e:TypedExpr):Value {
		if (e == null || e.expr == null)
			throw new Unsupported("Missing typed expression");
		final fields:StringMap<Value> = ["pos" => encodePosition(e.pos), "t" => writer.encodeType(e.t)];
		traversal.schedule(() -> fields.set("expr", definition(e.expr)));
		return objectValue(fields);
	}

	function variable(v:TVar):Value {
		final known = variables.get(v);
		if (known != null)
			return known;
		final fields:StringMap<Value> = [
			"id" => VInt(v.id),
			"name" => VString(v.name),
			"t" => writer.encodeType(v.t),
			"capture" => VBool(v.capture),
			"meta" => encodeMeta(v.meta),
			"isStatic" => VBool(v.isStatic)
		];
		final result = objectValue(fields);
		variables.set(v, result);
		locals?.remember(v);
		fields.set("extra", writer.optional(v.extra, x -> objectValue(["params" => writer.parameters(x.params), "expr" => writer.optional(x.expr, expr)])));
		return result;
	}

	function func(f:TFunc):Value
		return objectValue([
			"args" => arrayValue([
				for (a in f.args)
					objectValue(["v" => variable(a.v), "value" => writer.optional(a.value, expr)])
			]),
			"t" => writer.encodeType(f.t),
			"expr" => expr(f.expr)
		]);

	function constant(c:TConstant):Value
		return tag(c, switch c {
			case TInt(i): [VInt(i)];
			case TFloat(s) | TString(s): [VString(s)];
			case TBool(b): [VBool(b)];
			case TThis | TSuper | TNull: [];
		});

	function access(a:FieldAccess):Value
		return tag(a, switch a {
			case FInstance(c, params, f): [writer.encodeClassRef(c), writer.types(params), writer.fieldRef(f)];
			case FStatic(c, f): [writer.encodeClassRef(c), writer.fieldRef(f)];
			case FAnon(f): [writer.fieldRef(f)];
			case FDynamic(name): [VString(name)];
			case FClosure(c, f): [
					writer.optional(c, x -> objectValue(["c" => writer.encodeClassRef(x.c), "params" => writer.types(x.params)])),
					writer.fieldRef(f)
				];
			case FEnum(e, f): [writer.reference(e, writer.encodeEnum, EnumRef(e)), writer.encodeEnumField(f)];
		});

	function list(es:Array<TypedExpr>):Value
		return arrayValue([for (e in es) expr(e)]);

	function definition(d:TypedExprDef):Value
		return tag(d, switch d {
			case TConst(c): [constant(c)];
			case TLocal(v): [variable(v)];
			case TArray(a, b): [expr(a), expr(b)];
			case TBinop(op, a, b): [syntax.binop(op), expr(a), expr(b)];
			case TField(e, a): [expr(e), access(a)];
			case TTypeExpr(m): [writer.encodeModuleType(m)];
			case TParenthesis(e) | TThrow(e) | TEnumIndex(e): [expr(e)];
			case TObjectDecl(fs): [
					arrayValue([for (f in fs) objectValue(["name" => VString(f.name), "expr" => expr(f.expr)])])
				];
			case TArrayDecl(es) | TBlock(es): [list(es)];
			case TCall(e, args): [expr(e), list(args)];
			case TNew(c, params, args): [writer.encodeClassRef(c), writer.types(params), list(args)];
			case TUnop(op, post, e): [syntax.unop(op), VBool(post), expr(e)];
			case TFunction(f): [func(f)];
			case TVar(v, e): [variable(v), writer.optional(e, expr)];
			case TFor(v, it, body): [variable(v), expr(it), expr(body)];
			case TIf(test, yes, no): [expr(test), expr(yes), writer.optional(no, expr)];
			case TWhile(test, body, normal): [expr(test), expr(body), VBool(normal)];
			case TSwitch(e, cases, other): [
					expr(e),
					arrayValue([
						for (c in cases)
							objectValue(["values" => list(c.values), "expr" => expr(c.expr)])
					]),
					writer.optional(other, expr)
				];
			case TTry(e, catches): [
					expr(e),
					arrayValue([for (c in catches) objectValue(["v" => variable(c.v), "expr" => expr(c.expr)])])
				];
			case TReturn(e): [writer.optional(e, expr)];
			case TBreak | TContinue: [];
			case TCast(e, m): [expr(e), writer.optional(m, writer.encodeModuleType)];
			case TMeta(m, e): [syntax.metadataEntry(m), expr(e)];
			case TEnumParameter(e, f, i): [expr(e), writer.encodeEnumField(f), VInt(i)];
			case TIdent(name): [VString(name)];
		});
}

/** Return a fresh compiler tree even if the VM has edited its projection. */
function decodeTypedExpr(value:Value):TypedExpr
	return new MacroInterpTypedExprReader().expr(value);
