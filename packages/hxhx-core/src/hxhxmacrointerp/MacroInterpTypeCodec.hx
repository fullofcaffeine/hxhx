package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpExprCodec.encodePosition;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Project the linked type vocabulary into VM data. Ref edges stay lazy so
	recursive classes do not expand their entire dependency graph at lookup.
	Constructor names and indices always come from the linked Haxe enums. */
function encodeType(t:Type):Value
	return project(t, 0);

private function project(t:Type, depth:Int):Value {
	if (depth > 80)
		throw new Unsupported("Cyclic or deeply nested macro type");
	function child(t:Type):Value
		return project(t, depth + 1);
	if (t == null)
		throw new Unsupported("Missing macro type");
	return tag(t, switch t {
		case TMono(r): [reference(r, v -> optional(v, encodeType))];
		case TEnum(r, params): [reference(r, encodeEnum), VArray(params.map(child))];
		case TInst(r, params): [encodeClassRef(r), VArray(params.map(child))];
		case TType(r, params): [reference(r, definition), VArray(params.map(child))];
		case TFun(args, ret):
			[
				VArray([
					for (a in args)
						VObject(["name" => VString(a.name), "opt" => VBool(a.opt), "t" => child(a.t)])
				]),
				child(ret)
			];
		case TAnonymous(r): [reference(r, anonymous)];
		case TDynamic(inner): [optional(inner, child)];
		case TLazy(f): [VBuiltin("TLazy", _ -> encodeType(f()))];
		case TAbstract(r, params): [reference(r, abstractType), VArray(params.map(child))];
	});
}

/** Module declarations have their own constructor indices and a single
	reference argument, even when the same declaration also appears in Type. */
function encodeModuleType(mt:ModuleType):Value {
	if (mt == null)
		throw new Unsupported("Missing module type");
	final ref = switch mt {
		case TClassDecl(r): encodeClassRef(r);
		case TEnumDecl(r): reference(r, encodeEnum);
		case TTypeDecl(r): reference(r, definition);
		case TAbstract(r): reference(r, abstractType);
	}
	return tag(mt, [ref]);
}

function encodeClassRef(r:Ref<ClassType>):Value
	return reference(r, encodeClass);

function reference<T>(r:Ref<T>, write:T->Value):Value {
	if (r == null)
		throw new Unsupported("Missing type reference");
	return VRef({get: () -> write(r.get()), toString: () -> r.toString()});
}

function tag(e:EnumValue, args:Array<Value>):Value
	return VEnum(Type.getEnumName(Type.getEnum(e)), e.getName(), e.getIndex(), args);

function optional<T>(x:Null<T>, write:T->Value):Value
	return x == null ? VNull : write(x);

function types(ts:Array<Type>):Value
	return VArray(ts.map(encodeType));

function parameters(params:Array<TypeParameter>):Value
	return VArray([
		for (p in params)
			VObject([
				"name" => VString(p.name),
				"t" => encodeType(p.t),
				"defaultType" => optional(p.defaultType, encodeType)
			])
	]);

/** Keep the host's capability live across repeated projections. Only decoded
	syntax crosses back through add, and reads encode fresh syntax trees. */
function encodeMeta(m:MetaAccess):Value
	return m == null ? VNull : VMeta(m);

private function base(t:BaseType):StringMap<Value> {
	return [
		"name" => VString(t.name),
		"pack" => VArray(t.pack.map(VString)),
		"module" => VString(t.module),
		"isExtern" => VBool(t.isExtern),
		"isPrivate" => VBool(t.isPrivate),
		"doc" => optional(t.doc, VString),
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
	data.set("from", VArray(t.from.map(conversion)));
	data.set("to", VArray(t.to.map(conversion)));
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
		case AEnumStatics(r): [reference(r, encodeEnum)];
		case AAbstractStatics(r): [reference(r, abstractType)];
	});
	return VObject(["fields" => fields(t.fields), "status" => status]);
}

function encodeEnumField(f:EnumField):Value
	return VObject([
		"name" => VString(f.name),
		"index" => VInt(f.index),
		"type" => encodeType(f.type),
		"params" => parameters(f.params),
		"doc" => optional(f.doc, VString),
		"pos" => encodePosition(f.pos),
		"meta" => encodeMeta(f.meta)
	]);

function encodeEnum(t:EnumType):Value {
	final data = base(t);
	final constructs = new StringMap<Value>();
	for (name => f in t.constructs)
		constructs.set(name, encodeEnumField(f));
	data.set("names", VArray(t.names.map(VString)));
	data.set("constructs", VStringMap(constructs));
	return VObject(data);
}

private function parent(link:{t:Ref<ClassType>, params:Array<Type>}):Value
	return VObject(["t" => encodeClassRef(link.t), "params" => types(link.params)]);

private function fields(fs:Array<ClassField>):Value
	return VArray(fs.map(encodeClassField));

function fieldRef(r:Ref<ClassField>):Value
	return reference(r, encodeClassField);

function encodeClass(t:ClassType):Value {
	final data = base(t);
	data.set("kind", tag(t.kind, switch t.kind {
		case KNormal | KGeneric | KMacroType | KGenericBuild: [];
		case KTypeParameter(ts): [types(ts)];
		case KModuleFields(path): [VString(path)];
		case KExpr(e): [MacroInterpExprCodec.encodeExpr(e)];
		case KGenericInstance(r, ts): [encodeClassRef(r), types(ts)];
		case KAbstractImpl(r): [reference(r, abstractType)];
	}));
	data.set("isInterface", VBool(t.isInterface));
	data.set("isFinal", VBool(t.isFinal));
	data.set("isAbstract", VBool(t.isAbstract));
	data.set("superClass", optional(t.superClass, parent));
	data.set("interfaces", VArray(t.interfaces.map(parent)));
	data.set("fields", reference(t.fields, fields));
	data.set("statics", reference(t.statics, fields));
	data.set("constructor", optional(t.constructor, fieldRef));
	data.set("init", optional(t.init, MacroInterpTypedExprCodec.encodeTypedExpr));
	data.set("overrides", VArray(t.overrides.map(fieldRef)));
	return VObject(data);
}

private function access(a:VarAccess):Value
	return tag(a, switch a {
		case AccRequire(r, msg): [VString(r), optional(msg, VString)];
		default: [];
	});

function encodeClassField(f:ClassField):Value {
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
		"doc" => optional(f.doc, VString),
		"meta" => encodeMeta(f.meta),
		"expr" => VNative("ClassField.expr", (_, args) -> {
			if (args.length != 0)
				throw new Unsupported("ClassField.expr takes no arguments");
			return optional(f.expr(), MacroInterpTypedExprCodec.encodeTypedExpr);
		}),
		"overloads" => reference(f.overloads, fields)
	]);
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
