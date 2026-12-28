package wire;

import haxe.macro.Type;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter as Writer;

/** The stock writer paired with MacroTypedExprWire. Keep every switch exhaustive. */
class Expressions {
	final graph:Graph;

	public function new(graph:Graph)
		this.graph = graph;

	function variable(out:Writer, v:TVar):Void {
		out.int(v.id);
		out.string(v.name);
		graph.type(out, v.t);
		out.bool(v.capture);
		out.bool(v.isStatic);
		out.optionalMetadata(v.meta == null ? null : v.meta.get());
		if (v.extra == null)
			out.absent()
		else {
			graph.params(out, v.extra.params);
			graph.body(out, v.extra.expr);
		}
	}

	function field(out:Writer, a:FieldAccess):Void {
		out.string(a.getName());
		switch a {
			case FInstance(c, params, f):
				graph.cls(out, c);
				graph.types(out, params);
				graph.field(out, f.get());
			case FStatic(c, f):
				graph.cls(out, c);
				graph.field(out, f.get());
			case FAnon(f):
				graph.field(out, f.get());
			case FDynamic(name):
				out.string(name);
			case FClosure(owner, f):
				if (owner == null)
					out.absent()
				else {
					graph.cls(out, owner.c);
					graph.types(out, owner.params);
				}
				graph.field(out, f.get());
			case FEnum(e, f):
				graph.en(out, e);
				graph.constructor(out, f);
		}
	}

	function optional(out:Writer, e:Null<TypedExpr>):Void {
		if (e == null)
			out.absent()
		else
			write(out, e);
	}

	function list(out:Writer, items:Array<TypedExpr>):Void {
		out.count(items.length);
		for (item in items)
			write(out, item);
	}

	public function write(out:Writer, e:TypedExpr):Void {
		out.string(e.expr.getName());
		switch e.expr {
			case TConst(c):
				out.string(c.getName());
				switch c {
					case TInt(i): out.int(i);
					case TFloat(s) | TString(s): out.string(s);
					case TBool(b): out.bool(b);
					case TNull | TThis | TSuper:
				}
			case TLocal(v):
				variable(out, v);
			case TArray(a, i):
				write(out, a);
				write(out, i);
			case TBinop(op, a, b):
				out.binop(op);
				write(out, a);
				write(out, b);
			case TField(receiver, a):
				write(out, receiver);
				field(out, a);
			case TTypeExpr(m):
				graph.module(out, m);
			case TParenthesis(x) | TThrow(x) | TEnumIndex(x):
				write(out, x);
			case TObjectDecl(fields):
				out.count(fields.length);
				for (f in fields) {
					out.string(f.name);
					write(out, f.expr);
				}
			case TArrayDecl(items) | TBlock(items):
				list(out, items);
			case TCall(fn, args):
				write(out, fn);
				list(out, args);
			case TNew(c, params, args):
				graph.cls(out, c);
				graph.types(out, params);
				list(out, args);
			case TUnop(op, post, x):
				out.unop(op);
				out.bool(post);
				write(out, x);
			case TFunction(f):
				out.count(f.args.length);
				for (arg in f.args) {
					variable(out, arg.v);
					optional(out, arg.value);
				}
				graph.type(out, f.t);
				write(out, f.expr);
			case TVar(v, init):
				variable(out, v);
				optional(out, init);
			case TFor(v, it, body):
				variable(out, v);
				write(out, it);
				write(out, body);
			case TIf(cond, yes, no):
				write(out, cond);
				write(out, yes);
				optional(out, no);
			case TWhile(cond, body, normal):
				write(out, cond);
				write(out, body);
				out.bool(normal);
			case TSwitch(x, cases, other):
				write(out, x);
				out.count(cases.length);
				for (c in cases) {
					list(out, c.values);
					write(out, c.expr);
				}
				optional(out, other);
			case TTry(body, catches):
				write(out, body);
				out.count(catches.length);
				for (c in catches) {
					variable(out, c.v);
					write(out, c.expr);
				}
			case TReturn(x):
				optional(out, x);
			case TBreak | TContinue:
			case TCast(x, m):
				write(out, x);
				if (m == null)
					out.absent()
				else
					graph.module(out, m);
			case TMeta(meta, x):
				out.metadataEntry(meta);
				write(out, x);
			case TEnumParameter(x, f, index):
				write(out, x);
				graph.constructor(out, f);
				out.int(index);
			case TIdent(name):
				out.string(name);
		}
		out.position(e.pos);
		graph.type(out, e.t);
	}
}
