package hxhx.macro;

import haxe.macro.Expr;
import haxe.macro.ExprTools;

/** Remove stored handles before typing or importing syntax. Preserve metadata
	and type-level expressions, which ExprTools.map does not visit. A fresh
	walker owns each expansion so a failed or re-entrant call cannot share its
	active handles. */
class HxhxMacroInterpExpansion {
	final reopen:Expr->Expr;
	final active:Array<String> = [];
	var depth = 0;

	public function new(reopen:Expr->Expr)
		this.reopen = reopen;

	public function expr(e:Null<Expr>):Null<Expr> {
		if (e == null || e.expr == null)
			return e;
		if (++depth > 512)
			throw "Cyclic or deeply nested stored expression";
		final result:Expr = switch e.expr {
			case EMeta({name: ":storedTypedExpr"}, inner):
				final key = switch inner.expr {
					case EConst(CInt(id, _)): id;
					default: throw "Invalid stored expression";
				};
				if (active.contains(key) || active.length >= 80)
					throw "Cyclic or deeply nested stored expression";
				active.push(key);
				final expanded = expr(reopen(e));
				active.pop();
				expanded;
			case EMeta(m, child): {pos: e.pos, expr: EMeta(entry(m), expr(child))};
			case EFunction(kind, fn): {pos: e.pos, expr: EFunction(kind, func(fn))};
			case EVars(vars): {
					pos: e.pos,
					expr: EVars([
						for (v in vars)
							{
								name: v.name,
								type: complex(v.type),
								expr: expr(v.expr),
								isFinal: v.isFinal,
								isStatic: v.isStatic,
								meta: metadata(v.meta)
							}
					])
				};
			case ENew(p, args): {pos: e.pos, expr: ENew(path(p), args.map(expr))};
			case ECast(child, t): {pos: e.pos, expr: ECast(expr(child), complex(t))};
			case EIs(child, t): {pos: e.pos, expr: EIs(expr(child), complex(t))};
			case ECheckType(child, t): {pos: e.pos, expr: ECheckType(expr(child), complex(t))};
			case ETry(body, catches): {pos: e.pos, expr: ETry(expr(body), [for (c in catches) {name: c.name, type: complex(c.type), expr: expr(c.expr)}])};
			default: ExprTools.map(e, expr);
		};
		depth--;
		return result;
	}

	function entry(m:MetadataEntry):MetadataEntry
		return {name: m.name, pos: m.pos, params: m.params?.map(expr)};

	function metadata(meta:Metadata):Metadata
		return meta?.map(entry);

	public function path(p:TypePath):TypePath
		return {
			pack: p.pack,
			name: p.name,
			sub: p.sub,
			params: p.params == null ? null : [
				for (arg in p.params)
					switch arg {
						case TPType(t):
							TPType(complex(t));
						case TPExpr(e):
							TPExpr(expr(e));
					}
			]
		};

	public function complex(t:Null<ComplexType>):Null<ComplexType>
		return switch t {
			case null: null;
			case TPath(p): TPath(path(p));
			case TFunction(args, ret): TFunction(args.map(complex), complex(ret));
			case TAnonymous(fields): TAnonymous(fields.map(field));
			case TParent(inner): TParent(complex(inner));
			case TExtend(paths, fields): TExtend(paths.map(path), fields.map(field));
			case TOptional(inner): TOptional(complex(inner));
			case TNamed(name, inner): TNamed(name, complex(inner));
			case TIntersection(types): TIntersection(types.map(complex));
		}

	function parameter(p:TypeParamDecl):TypeParamDecl
		return {
			name: p.name,
			constraints: p.constraints?.map(complex),
			defaultType: complex(p.defaultType),
			params: p.params?.map(parameter),
			meta: metadata(p.meta)
		};

	function func(fn:Function):Function
		return {
			args: [
				for (a in fn.args)
					{
						name: a.name,
						opt: a.opt,
						type: complex(a.type),
						value: expr(a.value),
						meta: metadata(a.meta)
					}
			],
			ret: complex(fn.ret),
			expr: expr(fn.expr),
			params: fn.params?.map(parameter)
		};

	function fieldType(kind:FieldType):FieldType
		return switch kind {
			case FVar(t, e): FVar(complex(t), expr(e));
			case FFun(fn): FFun(func(fn));
			case FProp(get, set, t, e): FProp(get, set, complex(t), expr(e));
		}

	public function field(f:Field):Field
		return {
			name: f.name,
			kind: fieldType(f.kind),
			access: f.access,
			pos: f.pos,
			meta: metadata(f.meta),
			doc: f.doc
		};

	/** A module-level field carries its syntax in the kind itself. */
	public function typeDefinition(td:TypeDefinition):TypeDefinition {
		final kind:TypeDefKind = switch td.kind {
			case TDClass(base, interfaces, isInterface, isFinal, isAbstract):
				TDClass(base == null ? null : path(base), interfaces?.map(path), isInterface, isFinal, isAbstract);
			case TDAbstract(t, flags, from, to): TDAbstract(complex(t), flags, from?.map(complex), to?.map(complex));
			case TDField(k, access): TDField(fieldType(k), access);
			case TDAlias(t): TDAlias(complex(t));
			case TDStructure | TDEnum: td.kind;
		};
		return {
			pack: td.pack,
			name: td.name,
			doc: td.doc,
			pos: td.pos,
			meta: metadata(td.meta),
			params: td.params?.map(parameter),
			isExtern: td.isExtern,
			kind: kind,
			fields: td.fields.map(field)
		};
	}
}
