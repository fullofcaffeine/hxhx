package wire;

import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypeTools;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader as Reader;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter as Writer;

/** Typed stock references. A handle has one kind and is valid only while this peer is serving. */
private enum Record {
	Declaration(owner:ModuleType);
	Structure(ref:Ref<AnonType>);
	Binding(ref:Ref<Null<Type>>);
	Fields(ref:Ref<Array<ClassField>>);
	Body(expr:TypedExpr);
	Initializer(read:() -> Null<TypedExpr>);
}

/**
	Stock Haxe allocates new Ref wrappers even when looking up the same declaration
	twice. Intern nominal owners by qualified path and declaration site. Anonymous
	and inference refs have no nominal identity and must never alias by printed shape.
**/
class Graph {
	final records:Array<Record> = [];
	final owners:Map<String, Int> = [];
	final expressions:Expressions;

	public function new() {
		expressions = new Expressions(this);
	}

	function save(record:Record):Int {
		return records.push(record) - 1;
	}

	function lookup(id:Int):Record {
		if (id < 0 || id >= records.length)
			throw 'Unknown wire handle $id';
		return records[id];
	}

	function owner(out:Writer, decl:ModuleType, name:String):Void {
		var key = decl.getName() + "|" + name;
		// Method type parameters and private externs can share printed names.
		// Avoid materializing entire abstract operator tables here.
		switch decl {
			case TClassDecl(ref):
				final c = ref.get();
				final pos = Context.getPosInfos(c.pos);
				key += '|${c.module}|${pos.file}|${pos.min}|${pos.max}';
			case _:
		}
		if (!owners.exists(key))
			owners.set(key, save(Declaration(decl)));
		out.int(owners.get(key));
		out.string(name);
	}

	public function cls(out:Writer, ref:Ref<ClassType>):Void
		owner(out, TClassDecl(ref), ref.toString());

	public function en(out:Writer, ref:Ref<EnumType>):Void
		owner(out, TEnumDecl(ref), ref.toString());

	public function module(out:Writer, value:ModuleType):Void {
		out.string(value.getName());
		switch value {
			case TClassDecl(r):
				cls(out, r);
			case TEnumDecl(r):
				en(out, r);
			case TTypeDecl(r):
				owner(out, value, r.toString());
			case TAbstract(r):
				owner(out, value, r.toString());
		}
	}

	public function types(out:Writer, list:Array<Type>):Void {
		out.count(list.length);
		for (t in list)
			type(out, t);
	}

	public function type(out:Writer, t:Type):Void {
		switch t {
			case TLazy(force):
				type(out, force());
			case TMono(r):
				out.string("TMono");
				out.int(save(Binding(r)));
				out.string(r.toString());
			case TInst(r, args):
				out.string("TInst");
				cls(out, r);
				types(out, args);
			case TEnum(r, args):
				out.string("TEnum");
				en(out, r);
				types(out, args);
			case TType(r, args):
				out.string("TType");
				owner(out, TTypeDecl(r), r.toString());
				types(out, args);
			case TAbstract(r, args):
				out.string("TAbstract");
				owner(out, ModuleType.TAbstract(r), r.toString());
				types(out, args);
			case TAnonymous(r):
				out.string("TAnonymous");
				out.int(save(Structure(r)));
				out.string(r.toString());
			case TFun(args, ret):
				out.string("TFun");
				out.count(args.length);
				for (arg in args) {
					out.string(arg.name);
					out.bool(arg.opt);
					type(out, arg.t);
				}
				type(out, ret);
			case TDynamic(inner):
				out.string("TDynamic");
				optional(out, inner);
		}
	}

	function optional(out:Writer, t:Null<Type>):Void {
		if (t == null)
			out.absent()
		else
			type(out, t);
	}

	function inputs(reader:Reader):Array<Type>
		return [for (_ in 0...reader.count()) input(reader)];

	/** Rebuild the type sent back by MacroTypeWire, rejecting handles of a different kind. */
	public function input(reader:Reader):Type {
		final tag = reader.string();
		return switch tag {
			case "TDynamic": TDynamic(reader.absent() ? null : input(reader));
			case "TFun":
				final args = [
					for (_ in 0...reader.count()) {
						final name = reader.string();
						final opt = reader.bool();
						{name: name, opt: opt, t: input(reader)};
					}
				];
				TFun(args, input(reader));
			case "TMono" | "TInst" | "TEnum" | "TType" | "TAbstract" | "TAnonymous":
				final id = reader.int();
				switch [tag, lookup(id)] {
					case ["TMono", Binding(r)]: TMono(r);
					case ["TInst", Declaration(TClassDecl(r))]: TInst(r, inputs(reader));
					case ["TEnum", Declaration(TEnumDecl(r))]: TEnum(r, inputs(reader));
					case ["TType", Declaration(TTypeDecl(r))]: TType(r, inputs(reader));
					case ["TAbstract", Declaration(TAbstract(r))]: TAbstract(r, inputs(reader));
					case ["TAnonymous", Structure(r)]: TAnonymous(r);
					case _: throw 'Wrong wire handle $id for $tag';
				}
			case "TAnonymousInline":
				inlineAnon(reader);
			case _: throw 'Unsupported wire input type $tag';
		}
	}

	static function unwrapNull(t:Type):Type {
		return switch t {
			case TAbstract(ref, [inner]) if (ref.get().module == "StdTypes" && ref.get().name == "Null"): inner;
			case _: t;
		};
	}

	static function checkVarAccess(access:String, isWrite:Bool):String {
		return switch [isWrite, access] {
			case [_, "default" | "null" | "never"]: access;
			case [false, "get"]: access;
			case [true, "set"]: access;
			case _: throw 'Unsupported inline anonymous field access $access';
		};
	}

	/**
		Materialize a handleless `TAnonymousInline` payload as a real compiler `TAnonymous` ref.
		Field types are injected via fresh generic slots + `TypeTools.applyTypeParameters` so
		method/class type parameters, private types, and monomorphs survive `onAfterGenerate`.
	**/
	function inlineAnon(reader:Reader):Type {
		final pos = Context.currentPos();
		final fieldCount = reader.count();
		final slotTypes:Array<Type> = [];
		final typeParamDecls:Array<TypeParamDecl> = [];
		function slot(st:Type):ComplexType {
			final idx = slotTypes.length;
			final name = "__WireAnonP" + idx;
			slotTypes.push(st);
			typeParamDecls.push({name: name});
			return TPath({pack: [], name: name});
		}
		final fields:Array<Field> = [];
		for (_ in 0...fieldCount) {
			final name = reader.string();
			final rawType = input(reader);
			final isPublic = reader.bool();
			final isFinal = reader.bool();
			final isOptional = reader.bool();
			final metaCount = reader.count();
			final meta:Metadata = [];
			var hasOptionalMeta = false;
			for (_ in 0...metaCount) {
				final entry = reader.string();
				if (entry == ":optional")
					hasOptionalMeta = true;
				if (entry.length > 0)
					meta.push({name: entry, params: [], pos: pos});
			}
			if (isOptional && !hasOptionalMeta)
				meta.push({name: ":optional", params: [], pos: pos});
			final access:Array<Access> = [isPublic ? APublic : APrivate];
			final fieldType = isOptional ? unwrapNull(rawType) : rawType;
			final kindTag = reader.string();
			final kind:FieldType = switch kindTag {
				case "FVar":
					final readAcc = checkVarAccess(reader.string(), false);
					final writeAcc = checkVarAccess(reader.string(), true);
					if (isFinal && readAcc == "default" && writeAcc == "never") {
						access.push(AFinal);
						FVar(slot(fieldType), null);
					} else if (!isFinal && readAcc == "default" && writeAcc == "default") {
						FVar(slot(fieldType), null);
					} else {
						FProp(readAcc, writeAcc, slot(fieldType), null);
					}
				case "FMethod":
					switch Context.follow(fieldType) {
						case TFun(args, ret):
							FFun({
								args: [
									for (i in 0...args.length)
										{
											name: args[i].name.length > 0 ? args[i].name : "a" + i,
											opt: args[i].opt,
											type: slot(args[i].t),
											value: null
										}
								],
								ret: slot(ret),
								expr: null
							});
						case _:
							FVar(slot(fieldType), null);
					}
				case other:
					throw 'Unsupported inline anonymous field kind $other';
			};
			fields.push({
				name: name,
				access: access,
				kind: kind,
				pos: pos,
				meta: meta
			});
		}
		if (slotTypes.length == 0)
			return Context.resolveType(TAnonymous(fields), pos);
		final holder:Expr = {
			expr: EBlock([
				{
					expr: EFunction(FNamed("__wireAnon", false), {
						params: typeParamDecls,
						args: [],
						ret: TAnonymous(fields),
						expr: {expr: EReturn({expr: EConst(CIdent("null")), pos: pos}), pos: pos}
					}),
					pos: pos
				},
				{expr: EConst(CIdent("__wireAnon")), pos: pos}
			]),
			pos: pos
		};
		return switch Context.typeExpr(holder).expr {
			case TBlock([decl, _]):
				switch decl.expr {
					case TVar(v, _):
						final params = v.extra != null ? v.extra.params : [];
						switch v.t {
							case TFun(_, ret): TypeTools.applyTypeParameters(ret, params, slotTypes);
							case _: throw "Failed to materialize inline anonymous type";
						}
					case _: throw "Failed to materialize inline anonymous type";
				}
			case _: throw "Failed to materialize inline anonymous type";
		};
	}

	public function params(out:Writer, list:Array<TypeParameter>):Void {
		out.count(list.length);
		for (p in list) {
			out.string(p.name);
			type(out, p.t);
			optional(out, p.defaultType);
		}
	}

	function base(out:Writer, d:BaseType):Void {
		out.strings(d.pack);
		out.string(d.name);
		out.string(d.module);
		out.position(d.pos);
		out.bool(d.isPrivate);
		out.bool(d.isExtern);
		params(out, d.params);
		out.optionalMetadata(d.meta.get());
		out.optionalString(d.doc);
	}

	public function body(out:Writer, expr:Null<TypedExpr>):Void {
		if (expr == null)
			out.absent()
		else
			out.int(save(Body(expr)));
	}

	public function typed(out:Writer, expr:TypedExpr):Void
		expressions.write(out, expr);

	function fields(out:Writer, r:Ref<Array<ClassField>>):Void {
		out.int(save(Fields(r)));
		out.string(r.toString());
	}

	function access(out:Writer, a:VarAccess):Void {
		out.string(a.getName());
		switch a {
			case AccRequire(define, msg):
				out.string(define);
				out.optionalString(msg);
			case AccNormal | AccNo | AccNever | AccCall | AccInline | AccCtor | AccResolve:
		}
	}

	public function field(out:Writer, f:ClassField):Void {
		out.string(f.name);
		type(out, f.type);
		out.bool(f.isPublic);
		out.bool(f.isExtern);
		out.bool(f.isFinal);
		out.bool(f.isAbstract);
		params(out, f.params);
		out.optionalMetadata(f.meta.get());
		out.string(f.kind.getName());
		switch f.kind {
			case FMethod(k):
				out.string(k.getName());
			case FVar(read, write):
				access(out, read);
				access(out, write);
		}
		out.position(f.pos);
		out.optionalString(f.doc);
		if (f.overloads.get().length == 0)
			out.absent()
		else
			fields(out, f.overloads);
		out.string("method");
		out.int(save(Initializer(f.expr)));
	}

	public function constructor(out:Writer, f:EnumField):Void {
		out.string(f.name);
		type(out, f.type);
		out.position(f.pos);
		out.int(f.index);
		out.optionalMetadata(f.meta.get());
		out.optionalString(f.doc);
		params(out, f.params);
	}

	function application(out:Writer, app:{t:Ref<ClassType>, params:Array<Type>}):Void {
		cls(out, app.t);
		types(out, app.params);
	}

	function classRecord(out:Writer, c:ClassType):Void {
		base(out, c);
		out.string(c.kind.getName());
		switch c.kind {
			case KNormal | KGeneric | KMacroType | KGenericBuild:
			case KModuleFields(name):
				out.string(name);
			case KTypeParameter(constraints):
				types(out, constraints);
			case KAbstractImpl(r):
				owner(out, ModuleType.TAbstract(r), r.toString());
			case KExpr(e):
				out.expr(e);
			case KGenericInstance(r, args):
				cls(out, r);
				types(out, args);
		}
		out.bool(c.isInterface);
		out.bool(c.isFinal);
		out.bool(c.isAbstract);
		if (c.superClass == null)
			out.absent()
		else
			application(out, c.superClass);
		out.count(c.interfaces.length);
		for (i in c.interfaces)
			application(out, i);
		fields(out, c.fields);
		fields(out, c.statics);
		if (c.constructor == null)
			out.absent()
		else
			field(out, c.constructor.get());
		body(out, c.init);
		out.count(c.overrides.length);
		for (r in c.overrides)
			field(out, r.get());
	}

	function maybeField(out:Writer, f:Null<ClassField>):Void {
		if (f == null)
			out.absent()
		else
			field(out, f);
	}

	function abstractRecord(out:Writer, a:AbstractType):Void {
		base(out, a);
		type(out, a.type);
		if (a.impl == null)
			out.absent()
		else
			cls(out, a.impl);
		for (list in [a.from, a.to]) {
			out.count(list.length);
			for (item in list) {
				type(out, item.t);
				maybeField(out, item.field);
			}
		}
		out.count(a.binops.length);
		for (b in a.binops) {
			out.binop(b.op);
			field(out, b.field);
		}
		out.count(a.unops.length);
		for (u in a.unops) {
			out.unop(u.op);
			out.bool(u.postFix);
			field(out, u.field);
		}
		fieldList(out, a.array);
		maybeField(out, a.resolve);
		maybeField(out, a.resolveWrite);
	}

	function fieldList(out:Writer, list:Array<ClassField>):Void {
		out.count(list.length);
		for (f in list)
			field(out, f);
	}

	public function record(out:Writer, id:Int):Void {
		switch lookup(id) {
			case Declaration(TClassDecl(r)):
				out.string("class");
				classRecord(out, r.get());
			case Declaration(TEnumDecl(r)):
				out.string("enum");
				final e = r.get();
				base(out, e);
				out.count(e.names.length);
				for (n in e.names)
					constructor(out, e.constructs.get(n));
			case Declaration(TTypeDecl(r)):
				out.string("typedef");
				base(out, r.get());
				type(out, r.get().type);
			case Declaration(TAbstract(r)):
				out.string("abstract");
				abstractRecord(out, r.get());
			case Structure(r):
				out.string("anonymous");
				final a = r.get();
				fieldList(out, a.fields);
				out.string(a.status.getName());
				switch a.status {
					case AClosed | AOpened | AConst:
					case AExtend(bases): types(out, bases.get());
					case AClassStatics(c): cls(out, c);
					case AEnumStatics(e): en(out, e);
					case AAbstractStatics(ab): owner(out, ModuleType.TAbstract(ab), ab.toString());
				}
			case Fields(r):
				out.string("fields");
				fieldList(out, r.get());
			case Binding(r):
				out.string("mono");
				optional(out, r.get());
			case Body(e):
				out.string("method");
				expressions.write(out, e);
			case Initializer(read):
				out.string("method");
				final e = read();
				if (e == null)
					out.absent()
				else
					expressions.write(out, e);
		}
	}
}
