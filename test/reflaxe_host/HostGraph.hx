import haxe.macro.Expr;
import haxe.macro.Type;

/**
	Rebuild the cyclic references of this two-declaration fixture. Fields and
	locals have stable identities, and bodies resolve only after both owners exist.
**/
class HostGraph {
	final locals:Map<Int, TVar> = [];
	final methods:Array<ClassField> = [];
	final names:Array<{type:Type, text:String}> = [];

	public final mainClass:ClassType;
	public var mainExpr:TypedExpr;
	public final resultEnum:EnumType;
	public final mainRef:Ref<ClassType>;
	public final resultRef:Ref<EnumType>;
	public final arrayRef:Ref<ClassType>;
	public final resultType:Type;
	public final classStatics:Type;
	public final enumStatics:Type;
	public final stringType:Type;
	public final intType:Type;
	public final voidType:Type;

	public function new() {
		mainClass = classRecord("Main", "sample.Main", methods);
		resultEnum = {
			name: "Result",
			pack: ["sample"],
			module: "sample.Result",
			pos: null,
			isPrivate: false,
			isExtern: false,
			params: [],
			meta: metadata(),
			doc: null,
			exclude: exclude,
			constructs: [],
			names: []
		};
		mainRef = ref(mainClass, mainClass.module);
		resultRef = ref(resultEnum, resultEnum.module);
		final arrayClass = classRecord("Array", "Array", []);
		final arrayParamClass = classRecord("T", "Array", []);
		arrayParamClass.kind = KTypeParameter([]);
		arrayClass.params = [{name: "T", t: TInst(ref(arrayParamClass, "Array.T"), [])}];
		arrayRef = ref(arrayClass, "Array");
		resultType = TEnum(resultRef, []);
		classStatics = TAnonymous(ref({fields: methods, status: AClassStatics(mainRef)}, "Class<sample.Main>"));
		enumStatics = TAnonymous(ref({fields: [], status: AEnumStatics(resultRef)}, "Enum<sample.Result>"));
		stringType = TInst(ref(classRecord("String", "String", []), "String"), []);
		intType = coreType("Int");
		voidType = coreType("Void");
	}

	public function program():Array<Type>
		return [TInst(mainRef, []), resultType];

	static function ref<T>(value:T, name:String):Ref<T>
		return {get: () -> value, toString: () -> name};

	static function exclude():Void
		throw "Unexpected fixture exclusion";

	static function metadata():MetaAccess {
		final entries:Metadata = [];
		return {
			get: () -> entries.copy(),
			has: name -> Lambda.exists(entries, e -> e.name == name),
			extract: name -> entries.filter(e -> e.name == name),
			add: (name, params, pos) -> entries.push({
				name: name,
				params: params,
				pos: pos
			}),
			remove: name -> {
				for (entry in entries.copy())
					if (entry.name == name)
						entries.remove(entry);
			}
		};
	}

	static function classRecord(name:String, module:String, statics:Array<ClassField>):ClassType {
		return {
			name: name,
			pack: module.split(".").slice(0, -1),
			module: module,
			pos: {min: 0, max: 0, file: "?"},
			isPrivate: false,
			isExtern: name == "String" || name == "Array",
			params: [],
			meta: metadata(),
			doc: null,
			exclude: exclude,
			kind: KNormal,
			isInterface: false,
			isFinal: false,
			isAbstract: false,
			superClass: null,
			interfaces: [],
			fields: ref([], "fields"),
			statics: ref(statics, "statics"),
			constructor: null,
			init: null,
			overrides: []
		};
	}

	static function coreType(name:String):Type {
		final decl:AbstractType = {
			name: name,
			pack: [],
			module: "StdTypes",
			pos: null,
			isPrivate: false,
			isExtern: false,
			params: [],
			meta: metadata(),
			doc: null,
			exclude: exclude,
			type: null,
			impl: null,
			binops: [],
			unops: [],
			from: [],
			to: [],
			array: [],
			resolve: null,
			resolveWrite: null
		};
		decl.meta.add(":coreType", [], decl.pos);
		decl.type = TAbstract(ref(decl, name), []);
		return decl.type;
	}

	public function local(id:Int, name:String, t:Type):TVar {
		if (!locals.exists(id))
			locals.set(id, {
				id: id,
				name: name,
				t: t,
				capture: false,
				extra: null,
				meta: metadata(),
				isStatic: false
			});
		return locals.get(id);
	}

	public function arrayType(elem:Type):Type
		return TInst(arrayRef, [elem]);

	static function cachedExpr(body:() -> TypedExpr):() -> TypedExpr {
		var cached:Null<TypedExpr> = null;
		return () -> {
			if (cached == null)
				cached = body();
			return cached;
		};
	}

	public function staticVar(name:String, pos:Position, isPublic:Bool, isFinal:Bool, type:Type, body:() -> TypedExpr):Void {
		methods.push({
			name: name,
			type: type,
			isPublic: isPublic,
			isExtern: false,
			isFinal: isFinal,
			isAbstract: false,
			params: [],
			meta: metadata(),
			kind: FVar(AccNormal, isFinal ? AccNever : AccNormal),
			expr: cachedExpr(body),
			pos: pos,
			doc: null,
			overloads: ref([], "overloads")
		});
	}

	public function method(name:String, pos:Position, isPublic:Bool, type:Type, body:() -> TypedExpr):Void {
		methods.push({
			name: name,
			type: type,
			isPublic: isPublic,
			isExtern: false,
			isFinal: false,
			isAbstract: false,
			params: [],
			meta: metadata(),
			kind: FMethod(MethNormal),
			expr: cachedExpr(body),
			pos: pos,
			doc: null,
			overloads: ref([], "overloads")
		});
	}

	public function methodRef(name:String):Ref<ClassField> {
		for (f in methods)
			if (f.name == name)
				return ref(f, name);
		throw 'Unknown fixture method $name';
	}

	public function named(type:Type, text:String):Type {
		names.push({type: type, text: text});
		return type;
	}

	public function typeToString(type:Type):String {
		switch type {
			case TInst(ref, []):
				return ref.toString();
			case TInst(ref, params):
				return ref.toString() + "<" + [for (p in params) typeToString(p)].join(", ") + ">";
			case TEnum(ref, []):
				return ref.toString();
			case TAbstract(ref, []):
				return ref.toString();
			case _:
		}
		for (item in names)
			if (item.type == type)
				return item.text;
		throw 'Uncaptured type $type';
	}

	/** The fixture uses top-level nominal types, including Array<T>. */
	public function toComplexType(type:Null<Type>):Null<ComplexType> {
		if (type == null)
			return null;
		return switch type {
			case TInst(ref, params):
				final owner = ref.get();
				TPath({
					pack: owner.pack.copy(),
					name: owner.name,
					params: [for (p in params) TPType(toComplexType(p))]
				});
			case TEnum(ref, []):
				final owner = ref.get();
				TPath({pack: owner.pack.copy(), name: owner.name});
			case TAbstract(ref, []):
				final owner = ref.get();
				TPath({pack: owner.pack.copy(), name: owner.name});
			case _: throw 'Unexpected syntax request for $type';
		}
	}

	public function addConstructor(name:String, index:Int, pos:Position, type:Type):Void {
		resultEnum.names.push(name);
		resultEnum.constructs.set(name, {
			name: name,
			type: type,
			pos: pos,
			meta: metadata(),
			index: index,
			doc: null,
			params: []
		});
	}
}
