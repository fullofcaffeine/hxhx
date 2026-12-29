package hxhxmacrointerp;

import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Encode the declared syntax fields. Enum tags come from the linked Haxe
	types, so an interpreter switch uses exactly the typer's constructor indices.
	Only map operations retain references to existing interpreted children. */
class MacroInterpExprWriter {
	final sources:Null<ObjectMap<Expr, Value>>;
	final traversal = new SyntaxTraversal();

	public function new(?sources:ObjectMap<Expr, Value>)
		this.sources = sources;

	extern inline function required<T>(v:T):T {
		if (v == null)
			throw new Unsupported("Missing required syntax value");
		return v;
	}

	function text(s:String):Value
		return VString(required(s));

	extern inline function tag(e:EnumValue, args:Array<Value>):Value
		return enumInstance(Type.getEnumName(Type.getEnum(required(e))), e.getName(), e.getIndex(), args);

	extern inline function atom(e:EnumValue):Value
		return tag(e, []);

	extern inline function optional<T>(v:Null<T>, write:T->Value):Value
		return v == null ? VNull : write(v);

	extern inline function list<T>(items:Array<T>, write:T->Value):Value
		return arrayValue([for (item in required(items)) write(required(item))]);

	extern inline function optionalList<T>(items:Null<Array<T>>, write:T->Value):Value
		return items == null ? VNull : list(items, write);

	public function expr(e:Expr):Value {
		required(e);
		final source = sources?.get(e);
		if (source != null)
			return source;
		final fields = new StringMap<Value>();
		fields.set("pos", encodePosition(e.pos));
		traversal.schedule(() -> fields.set("expr", exprDef(e.expr)));
		return objectValue(fields);
	}

	public function exprDef(def:ExprDef):Value {
		required(def);
		return tag(def, switch def {
			case EConst(c): [constant(c)];
			case EArray(a, b) | EFor(a, b): [expr(a), expr(b)];
			case EBinop(op, a, b): [binop(op), expr(a), expr(b)];
			case EField(e, f, k): [expr(e), text(f), optional(k, x -> atom(x))];
			case EParenthesis(e) | EUntyped(e) | EThrow(e): [expr(e)];
			case EObjectDecl(fields): [list(fields, objectField)];
			case EArrayDecl(xs) | EBlock(xs): [list(xs, expr)];
			case ECall(fn, args): [expr(fn), list(args, expr)];
			case ENew(t, args): [typePath(t), list(args, expr)];
			case EUnop(op, post, e): [unop(op), VBool(post), expr(e)];
			case EVars(vars): [list(vars, variable)];
			case EFunction(k, f): [optional(k, functionKind), func(f)];
			case EIf(c, a, b): [expr(c), expr(a), optional(b, expr)];
			case EWhile(c, b, normal): [expr(c), expr(b), VBool(normal)];
			case ESwitch(e, cases, fallback): [expr(e), list(cases, branch), optional(fallback, switchDefault)];
			case ETry(e, catches): [expr(e), list(catches, handler)];
			case EReturn(e): [optional(e, expr)];
			case EBreak | EContinue: [];
			case ECast(e, t): [expr(e), optional(t, complexType)];
			case EDisplay(e, k): [
					expr(e),
					switch required(k) {
						case DKPattern(outer):
							tag(k, [VBool(outer)]);
						default:
							atom(k);
					}
				];
			case ETernary(c, a, b): [expr(c), expr(a), expr(b)];
			case ECheckType(e, t) | EIs(e, t): [expr(e), complexType(t)];
			case EMeta(m, e): [metadataEntry(m), expr(e)];
		});
	}

	/** An empty default can retain its source span. A missing default is a
		separate null enum argument, handled by optional. */
	function switchDefault(e:Expr):Value
		return e.expr == null ? objectValue(["expr" => VNull, "pos" => optional(e.pos, encodePosition)]) : expr(e);

	public function constant(c:Constant):Value {
		return tag(c, switch required(c) {
			case CInt(v, s) | CFloat(v, s): [text(v), optional(s, text)];
			case CString(v, k): [text(v), optional(k, x -> atom(x))];
			case CIdent(v): [text(v)];
			case CRegexp(r, opt): [text(r), text(opt)];
		});
	}

	public function binop(op:Binop):Value {
		traversal.enter();
		final result = switch required(op) {
			case OpAssignOp(inner): tag(op, [binop(inner)]);
			default: atom(op);
		}
		traversal.leave();
		return result;
	}

	public function unop(op:Unop):Value
		return atom(op);

	public function access(a:Access):Value
		return atom(a);

	function functionKind(k:FunctionKind):Value {
		return switch k {
			case FNamed(n, b): tag(k, [text(n), optional(b, b -> VBool(b))]);
			case FAnonymous | FArrow: atom(k);
		}
	}

	public function branch(c:Case):Value
		return record([
			"values" => list(required(c).values, expr),
			"guard" => optional(c.guard, expr),
			"expr" => optional(c.expr, expr)
		]);

	public function handler(c:Catch):Value
		return record([
			"name" => text(required(c).name),
			"type" => optional(c.type, complexType),
			"expr" => expr(c.expr)
		]);

	public function objectField(f:ObjectField):Value
		return record([
			"field" => text(required(f).field),
			"expr" => expr(f.expr),
			"quotes" => optional(f.quotes, x -> atom(x))
		]);

	public function variable(v:Var):Value {
		required(v);
		return record([
			"name" => text(v.name),
			"namePos" => optional(v.namePos, encodePosition),
			"type" => optional(v.type, complexType),
			"expr" => optional(v.expr, expr),
			"isFinal" => optional(v.isFinal, b -> VBool(b)),
			"isStatic" => optional(v.isStatic, b -> VBool(b)),
			"meta" => metadata(v.meta)
		]);
	}

	public function complexType(t:ComplexType):Value {
		traversal.enter();
		final result = tag(t, switch required(t) {
			case TPath(p): [typePath(p)];
			case TFunction(args, ret): [list(args, complexType), complexType(ret)];
			case TAnonymous(fields): [list(fields, field)];
			case TParent(inner) | TOptional(inner): [complexType(inner)];
			case TExtend(paths, fields): [list(paths, typePath), list(fields, field)];
			case TNamed(n, inner): [text(n), complexType(inner)];
			case TIntersection(ts): [list(ts, complexType)];
		});
		traversal.leave();
		return result;
	}

	public function typePath(p:TypePath):Value {
		required(p);
		return record([
			"pack" => list(p.pack, text),
			"name" => text(p.name),
			"params" => optionalList(p.params, typeParam),
			"sub" => optional(p.sub, text)
		]);
	}

	function typeParam(t:TypeParam):Value {
		return switch required(t) {
			case TPType(inner): tag(t, [complexType(inner)]);
			case TPExpr(e): tag(t, [expr(e)]);
		}
	}

	function declaration(p:TypeParamDecl):Value {
		required(p);
		traversal.enter();
		final result = record([
			"name" => text(p.name),
			"constraints" => optionalList(p.constraints, complexType),
			"defaultType" => optional(p.defaultType, complexType),
			"params" => optionalList(p.params, declaration),
			"meta" => metadata(p.meta)
		]);
		traversal.leave();
		return result;
	}

	public function func(f:Function):Value {
		required(f);
		return record([
			"args" => list(f.args, functionArg),
			"ret" => optional(f.ret, complexType),
			"expr" => optional(f.expr, expr),
			"params" => optionalList(f.params, declaration)
		]);
	}

	public function functionArg(a:FunctionArg):Value {
		required(a);
		return record([
			"name" => text(a.name),
			"opt" => optional(a.opt, b -> VBool(b)),
			"type" => optional(a.type, complexType),
			"value" => optional(a.value, expr),
			"meta" => metadata(a.meta)
		]);
	}

	function metadata(m:Metadata):Value
		return optionalList(m, metadataEntry);

	public function metadataEntry(m:MetadataEntry):Value
		return record([
			"name" => text(required(m).name),
			"params" => optionalList(m.params, expr),
			"pos" => encodePosition(m.pos)
		]);

	public function importExpr(i:ImportExpr):Value {
		return record([
			"path" => list(required(i).path, part -> record(["name" => text(part.name), "pos" => encodePosition(part.pos)])),
			"mode" => switch required(i.mode) {
				case IAsName(alias): tag(i.mode, [text(alias)]);
				case INormal | IAll: atom(i.mode);
			}
		]);
	}

	public function typeDefinition(td:TypeDefinition):Value {
		required(td);
		return record([
			"pack" => list(td.pack, text),
			"name" => text(td.name),
			"pos" => encodePosition(td.pos),
			"doc" => optional(td.doc, text),
			"meta" => metadata(td.meta),
			"isExtern" => optional(td.isExtern, b -> VBool(b)),
			"params" => optionalList(td.params, declaration),
			"kind" => definitionKind(td.kind),
			"fields" => list(td.fields, field)
		]);
	}

	function definitionKind(k:TypeDefKind):Value {
		return tag(k, switch required(k) {
			case TDEnum | TDStructure: [];
			case TDClass(base, interfaces, iface, fin, abs):
				[
					optional(base, typePath),
					optionalList(interfaces, typePath),
					optional(iface, b -> VBool(b)),
					optional(fin, b -> VBool(b)),
					optional(abs, b -> VBool(b))
				];
			case TDAlias(ct): [complexType(ct)];
			case TDAbstract(ct, flags, from, to):
				[
					optional(ct, complexType),
					optionalList(flags, abstractFlag),
					optionalList(from, complexType),
					optionalList(to, complexType)
				];
			case TDField(kind, modifiers): [fieldType(kind), optionalList(modifiers, access)];
		});
	}

	function abstractFlag(f:AbstractFlag):Value {
		return switch f {
			case AbEnum: atom(f);
			case AbFrom(ct) | AbTo(ct): tag(f, [complexType(ct)]);
		}
	}

	public function field(f:Field):Value {
		required(f);
		return record([
			"name" => text(f.name),
			"doc" => optional(f.doc, text),
			"access" => optionalList(f.access, access),
			"kind" => fieldType(f.kind),
			"pos" => encodePosition(f.pos),
			"meta" => metadata(f.meta)
		]);
	}

	public function fieldType(k:FieldType):Value {
		return tag(k, switch required(k) {
			case FVar(t, e): [optional(t, complexType), optional(e, expr)];
			case FFun(f): [func(f)];
			case FProp(get, set, t, e): [text(get), text(set), optional(t, complexType), optional(e, expr)];
		});
	}
}

private function record(fields:StringMap<Value>):Value {
	// Omitted record members stay absent. Optional enum arguments retain
	// their slots so TEnumParameter can read a trailing null.
	for (key in [for (k => v in fields) if (v.match(VNull)) k])
		fields.remove(key);
	return objectValue(fields);
}
