package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpCompilerRef.CompilerIdentity;
import hxhxmacrointerp.MacroInterpExprCodec.encodePosition;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Expand the linked enum metadata at each call site so no erased enum crosses the VM module boundary. */
extern inline function tag(e:EnumValue, args:Array<Value>):Value
	return VEnum(Type.getEnumName(Type.getEnum(e)), e.getName(), e.getIndex(), args);

/** Keep the host's capability live across repeated projections. Only decoded
	syntax crosses back through add, and reads encode fresh syntax trees. */
function encodeMeta(m:MetaAccess):Value {
	if (m == null)
		return VNull;
	function clone(entries:haxe.macro.Expr.Metadata):haxe.macro.Expr.Metadata {
		final writer = new MacroInterpExprWriter();
		final reader = new MacroInterpExprReader();
		return [for (entry in entries) reader.metadataEntry(writer.metadataEntry(entry))];
	}
	return VMeta({
		get: () -> clone(m.get()),
		extract: name -> clone(m.extract(name)),
		has: name -> m.has(name),
		remove: name -> m.remove(name),
		add: (name, args, pos) -> {
			final entry = clone([{name: name, params: args, pos: pos}])[0];
			m.add(name, entry.params, entry.pos);
		}
	});
}

function encodeType(t:Type):Value
	return new TypeWriter().encodeType(t);

function encodeModuleType(mt:ModuleType):Value
	return new TypeWriter().encodeModuleType(mt);

function encodeClassRef(r:Ref<ClassType>):Value
	return new TypeWriter().encodeClassRef(r);

function types(ts:Array<Type>):Value
	return new TypeWriter().types(ts);

function parameters(params:Array<TypeParameter>):Value
	return new TypeWriter().parameters(params);

/** Project the linked type vocabulary into VM data. Ref edges stay lazy so
	recursive classes do not expand their entire dependency graph at lookup.
	Constructor names and indices always come from the linked Haxe enums. */
class TypeWriter {
	final locals:Null<MacroInterpTypedExprCodec.CompilerLocals>;
	final map:Null<(Type, Type->Type) -> Type>;

	public function new(?locals:MacroInterpTypedExprCodec.CompilerLocals, ?map:(Type, Type->Type) -> Type) {
		this.locals = locals;
		this.map = map;
	}

	public extern inline function reference<T>(r:Ref<T>, write:T->Value, ?identity:CompilerIdentity):Value {
		if (r == null)
			throw new Unsupported("Missing type reference");
		return identity != null ? VRef(new MacroInterpCompilerRef(identity, () -> write(r.get()),
			() -> r.toString())) : VRef({get: () -> write(r.get()), toString: () -> r.toString()});
	}

	public extern inline function optional<T>(x:Null<T>, write:T->Value):Value
		return x == null ? VNull : write(x);

	/** Only the compiler can allocate its opaque anonymous references. Let
		it visit the fields directly because its callback order depends on the
		declaration, even when two fields have the same type. */
	function anonymousRef(r:Ref<AnonType>):Value {
		if (map == null)
			return reference(r, anonymous, AnonRef(r));
		function mapFields(transform:Value->Value):Value
			return encodeType(map(TAnonymous(r), t -> MacroInterpTypeReader.decodeType(transform(encodeType(t)))));
		return VRef(new MacroInterpCompilerRef(AnonRef(r), () -> anonymous(r.get()), () -> r.toString(), mapFields));
	}

	/** Deferred declarations use the same request's local identities as typeExpr. */
	public function typed(e:TypedExpr):Value
		return locals == null ? MacroInterpTypedExprCodec.encodeTypedExpr(e) : locals.project(e);

	public function encodeType(t:Type):Value
		return project(t, 0);

	private function project(t:Type, depth:Int):Value {
		if (depth > 80)
			throw new Unsupported("Cyclic or deeply nested macro type");
		function child(t:Type):Value
			return project(t, depth + 1);
		if (t == null)
			throw new Unsupported("Missing macro type");
		return tag(t, switch t {
			case TMono(r): [reference(r, v -> optional(v, encodeType), MonoRef(r))];
			case TEnum(r, params): [reference(r, encodeEnum, EnumRef(r)), VArray([for (p in params) child(p)])];
			case TInst(r, params): [encodeClassRef(r), VArray([for (p in params) child(p)])];
			case TType(r, params): [reference(r, definition, AliasRef(r)), VArray([for (p in params) child(p)])];
			case TFun(args, ret):
				[
					VArray([
						for (a in args)
							VObject(["name" => VString(a.name), "opt" => VBool(a.opt), "t" => child(a.t)])
					]),
					child(ret)
				];
			case TAnonymous(r): [anonymousRef(r)];
			case TDynamic(inner): [optional(inner, child)];
			case TLazy(f): [VBuiltin("TLazy", _ -> encodeType(f()))];
			case TAbstract(r, params): [reference(r, abstractType, AbstractRef(r)), VArray([for (p in params) child(p)])];
		});
	}

	/** Module declarations have their own constructor indices and a single
		reference argument, even when the same declaration also appears in Type. */
	public function encodeModuleType(mt:ModuleType):Value {
		if (mt == null)
			throw new Unsupported("Missing module type");
		final ref = switch mt {
			case TClassDecl(r): encodeClassRef(r);
			case TEnumDecl(r): reference(r, encodeEnum, EnumRef(r));
			case TTypeDecl(r): reference(r, definition, AliasRef(r));
			case TAbstract(r): reference(r, abstractType, AbstractRef(r));
		}
		return tag(mt, [ref]);
	}

	public function encodeClassRef(r:Ref<ClassType>):Value
		return reference(r, encodeClass, ClassRef(r));

	public function types(ts:Array<Type>):Value
		return VArray([for (t in ts) encodeType(t)]);

	public function parameters(params:Array<TypeParameter>):Value
		return VArray([
			for (p in params)
				VObject([
					"name" => VString(p.name),
					"t" => encodeType(p.t),
					"defaultType" => optional(p.defaultType, encodeType)
				])
		]);

	private function base(t:BaseType):StringMap<Value> {
		return [
			"name" => VString(t.name),
			"pack" => VArray(t.pack.map(s -> VString(s))),
			"module" => VString(t.module),
			"isExtern" => VBool(t.isExtern),
			"isPrivate" => VBool(t.isPrivate),
			"doc" => optional(t.doc, s -> VString(s)),
			"pos" => encodePosition(t.pos),
			"meta" => encodeMeta(t.meta),
			"exclude" => VNative("BaseType.exclude", (_, _) -> throw new Unsupported("BaseType.exclude requires host generation control")),
			"params" => parameters(t.params)
		];
	}

	private function definition(t:DefType):Value {
		final data = base(t);
		data.set("type", encodeType(t.type));
		return VObject(data);
	}

	/** Haxe 4.3.7 pairs each conversion type with its own nullable field.
		Direct conversions have no implementing class field. */
	private function conversion(c:{t:Type, field:Null<ClassField>}):Value
		return VObject(["t" => encodeType(c.t), "field" => optional(c.field, encodeClassField)]);

	private function abstractType(t:AbstractType):Value {
		final data = base(t);
		final writer = new MacroInterpExprWriter();
		data.set("type", encodeType(t.type));
		data.set("impl", optional(t.impl, encodeClassRef));
		data.set("from", VArray([for (c in t.from) conversion(c)]));
		data.set("to", VArray([for (c in t.to) conversion(c)]));
		data.set("binops", VArray([
			for (b in t.binops)
				VObject(["op" => writer.binop(b.op), "field" => encodeClassField(b.field)])
		]));
		data.set("unops", VArray([
			for (u in t.unops)
				VObject([
					"op" => writer.unop(u.op),
					"postFix" => VBool(u.postFix),
					"field" => encodeClassField(u.field)
				])
		]));
		data.set("array", fields(t.array));
		data.set("resolve", abstractResolver(t, t.resolve, "AbstractType.resolve"));
		data.set("resolveWrite", abstractResolver(t, t.resolveWrite, "AbstractType.resolveWrite"));
		return VObject(data);
	}

	/** Haxe 4.3.7 types `resolve` and `resolveWrite` as `Null<ClassField>`, but
		eval's macro runtime supplies a `Ref<ClassField>` object there whose
		`name` is absent and whose `Std.string` yields the static method name.
		Resolve that name against `t.impl.get().statics.get()` using the declared field type. */
	private function abstractResolver(t:AbstractType, field:Null<ClassField>, label:String):Value {
		if (field == null)
			return VNull;
		if (field.name != null)
			return encodeClassField(field);
		final methodName = Std.string(field);
		if (t.impl != null) {
			for (candidate in t.impl.get().statics.get())
				if (candidate.name == methodName)
					return encodeClassField(candidate);
		}
		return VUnsupportedField(label + " ref (" + methodName + ") could not be resolved on abstract impl");
	}

	private function anonymous(t:AnonType):Value {
		final status = tag(t.status, switch t.status {
			case AClosed | AOpened | AConst: [];
			case AExtend(r): [reference(r, types)];
			case AClassStatics(r): [encodeClassRef(r)];
			case AEnumStatics(r): [reference(r, encodeEnum, EnumRef(r))];
			case AAbstractStatics(r): [reference(r, abstractType, AbstractRef(r))];
		});
		return VObject(["fields" => fields(t.fields), "status" => status]);
	}

	public function encodeEnumField(f:EnumField):Value
		return VObject([
			"name" => VString(f.name),
			"index" => VInt(f.index),
			"type" => encodeType(f.type),
			"params" => parameters(f.params),
			"doc" => optional(f.doc, s -> VString(s)),
			"pos" => encodePosition(f.pos),
			"meta" => encodeMeta(f.meta)
		]);

	public function encodeEnum(t:EnumType):Value {
		final data = base(t);
		final constructs = new StringMap<Value>();
		for (name => f in t.constructs)
			constructs.set(name, encodeEnumField(f));
		data.set("names", VArray(t.names.map(s -> VString(s))));
		data.set("constructs", VStringMap(constructs));
		return VObject(data);
	}

	private function parent(link:{t:Ref<ClassType>, params:Array<Type>}):Value
		return VObject(["t" => encodeClassRef(link.t), "params" => types(link.params)]);

	private function fields(fs:Array<ClassField>):Value
		return VArray([for (f in fs) encodeClassField(f)]);

	public function fieldRef(r:Ref<ClassField>):Value
		return reference(r, encodeClassField, FieldRef(r));

	public function encodeClass(t:ClassType):Value {
		final data = base(t);
		data.set("kind", tag(t.kind, switch t.kind {
			case KNormal | KGeneric | KMacroType | KGenericBuild: [];
			case KTypeParameter(ts): [types(ts)];
			case KModuleFields(path): [VString(path)];
			case KExpr(e): [MacroInterpExprCodec.encodeExpr(e)];
			case KGenericInstance(r, ts): [encodeClassRef(r), types(ts)];
			case KAbstractImpl(r): [reference(r, abstractType, AbstractRef(r))];
		}));
		data.set("isInterface", VBool(t.isInterface));
		data.set("isFinal", VBool(t.isFinal));
		data.set("isAbstract", VBool(t.isAbstract));
		data.set("superClass", optional(t.superClass, parent));
		data.set("interfaces", VArray([for (link in t.interfaces) parent(link)]));
		data.set("fields", reference(t.fields, fields));
		data.set("statics", reference(t.statics, fields));
		data.set("constructor", optional(t.constructor, fieldRef));
		data.set("init", optional(t.init, typed));
		data.set("overrides", VArray([for (ov in t.overrides) fieldRef(ov)]));
		return VObject(data);
	}

	private function access(a:VarAccess):Value
		return tag(a, switch a {
			case AccRequire(r, msg): [VString(r), optional(msg, s -> VString(s))];
			default: [];
		});

	public function encodeClassField(f:ClassField):Value {
		final kind = tag(f.kind, switch f.kind {
			case FVar(read, write): [access(read), access(write)];
			case FMethod(k): [tag(k, [])];
		});
		return VObject([
			"name" => VString(f.name),
			"type" => encodeType(f.type),
			"params" => parameters(f.params),
			"kind" => kind,
			"isPublic" => VBool(f.isPublic),
			"isExtern" => VBool(f.isExtern),
			"isFinal" => VBool(f.isFinal),
			"isAbstract" => VBool(f.isAbstract),
			"pos" => encodePosition(f.pos),
			"doc" => optional(f.doc, s -> VString(s)),
			"meta" => encodeMeta(f.meta),
			"expr" => VNative("ClassField.expr", (_, args) -> {
				if (args.length != 0)
					throw new Unsupported("ClassField.expr takes no arguments");
				return optional(f.expr(), typed);
			}),
			"overloads" => reference(f.overloads, fields)
		]);
	}
}

/** Validate the outer constructor without following potentially cyclic refs. */
function requireType(t:Value):Value {
	if (t != null)
		switch t {
			case VEnum("haxe.macro.Type", name, index, payload)
				if (name != null
					&& Type.getEnumConstructs(haxe.macro.Type)[index] == name
					&& payload != null
					&& payload.length <= 2
					&& !payload.contains(null)):
				switch [name, payload] {
					case ["TInst" | "TEnum" | "TType" | "TAbstract", [VRef(_), VArray(_)]] | ["TMono" | "TAnonymous", [VRef(_)]] |
						["TFun", [VArray(_), VEnum(_, _, _, _)]] | ["TDynamic", [VNull | VEnum(_, _, _, _)]] | [
							"TLazy",
							[VNative(_, _) | VBuiltin(_, _) | VClosure(_, _, _) | VBoundMethod(_, _, _)]
						]: return t;
					default:
				}
			default:
		}
	throw new Unsupported("Invalid macro type");
}
