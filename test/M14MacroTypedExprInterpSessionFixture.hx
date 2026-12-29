import haxe.macro.Expr;
import haxe.macro.Type;
#if macro
import haxe.macro.Context;
import hxhxmacrointerp.MacroInterpProgram.typeName;
#else
import M14MacroTypedExprInterpObjectsTest as Tree;
#end

/** Transfer executable typed nodes, never VM results, to both standalone
	runtimes. Rebuild only the declaration references used during execution. */
@:access(M14MacroTypedExprInterpObjectsTest)
class M14MacroTypedExprInterpSessionFixture {
	#if macro
	public static function expose():Array<Field> {
		final fields = Context.getBuildFields();
		for (field in fields)
			field.access.remove(AMacro);
		return fields;
	}

	static function runtimeType(t:Type):Expr {
		return switch Context.follow(t) {
			case TInst(c, _): macro TInst(Tree.cls($v{typeName(c.get())}), []);
			case TEnum(e, _): macro TEnum($e{enumRef(e.get())}, []);
			case TAbstract(a, [inner]) if (typeName(a.get()) == "Null"):
				macro M14MacroTypedExprInterpSessionFixture.primitive("Null", [$e{runtimeType(inner)}]);
			case TAbstract(a, _): macro M14MacroTypedExprInterpSessionFixture.primitive($v{typeName(a.get())});
			case TDynamic(_): macro TDynamic(null);
			default: throw "unexpected runtime type " + t.getName();
		}
	}

	static function binary(op:Binop):Expr {
		return switch op {
			case OpAssignOp(inner): macro haxe.macro.Expr.Binop.OpAssignOp($e{binary(inner)});
			default: macro $v{op};
		}
	}

	public static function project(e:TypedExpr):Expr {
		if (e == null)
			return macro null;
		return switch e.expr {
			case TFunction(fn):
				final args = [
					for (a in fn.args)
						macro {v: Tree.variable($v{a.v.id}, $e{restType(a.v.t)}), value: $e{project(a.value)}}
				];
				macro Tree.node(TFunction({
					args: [$a{args}],
					t: TDynamic(null),
					expr: $e{project(fn.expr)}
				}));
			case TReturn(x): macro Tree.node(TReturn($e{project(x)}));
			case TCast(x, null): macro Tree.node(TCast($e{project(x)}, null), $e{restType(e.t)});
			case TCast(x, TClassDecl(c)): macro Tree.node(TCast($e{project(x)}, TClassDecl(Tree.cls($v{typeName(c.get())}))));
			case TCast(x, TAbstract(a)):
				macro Tree.node(TCast($e{project(x)}, M14MacroTypedExprInterpSessionFixture.target($v{typeName(a.get())})));
			case TConst(TNull): macro Tree.node(TConst(TNull));
			case TConst(TBool(b)): macro Tree.node(TConst(TBool($v{b})));
			case TIdent(name): macro Tree.node(TIdent($v{name}));
			case TConst(TString(s)): macro Tree.str($v{s});
			case TConst(TInt(n)): macro Tree.num($v{n});
			case TConst(TFloat(s)): macro Tree.node(TConst(TFloat($v{s})));
			case TLocal(v): macro Tree.local($v{v.id});
			case TObjectDecl(fields):
				final fs = [for (f in fields) macro {name: $v{f.name}, expr: $e{project(f.expr)}}];
				macro Tree.node(TObjectDecl([$a{fs}]));
			case TArrayDecl(items): macro Tree.node(TArrayDecl([$a{items.map(project)}]));
			case TField(_, FEnum(owner, f)):
				final en = owner.get();
				macro M14MacroTypedExprInterpSessionFixture.enumMember($v{en.name}, $v{en.pack}, $v{en.module}, $e{constructor(f)});
			case TCall(fn, args): macro Tree.call($e{project(fn)}, [$a{args.map(project)}]);
			case TField(_, FStatic(owner, f)): macro Tree.staticField(Tree.cls($v{typeName(owner.get())}), $v{f.get().name});
			// Preserve the field owners used to recognize inlined JS map operations.
			case TField(base, FInstance(owner, _, f)) if (["haxe.ds.ObjectMap", "haxe.ds.IntMap", "haxe.ds.StringMap"].contains(typeName(owner.get()))):
				macro Tree.node(TField($e{project(base)}, FInstance(Tree.cls($v{typeName(owner.get())}), [], Tree.ref(Tree.field($v{f.get().name})))));
			case TField(base, FAnon(f)): macro Tree.node(TField($e{project(base)}, FAnon(Tree.ref(Tree.field($v{f.get().name})))));
			case TField(base, FInstance(_, _, f) | FClosure(_, f)): macro Tree.get($e{project(base)}, $v{f.get().name});
			case TField(base, FDynamic(name)): macro Tree.get($e{project(base)}, $v{name});
			case TNew(c, params, args) if (typeName(c.get()) == "haxe.ds._Map.Map_Impl_"):
				macro Tree.node(TNew(Tree.cls($v{typeName(c.get())}), [$a{params.map(runtimeType)}], [$a{args.map(project)}]));
			case TNew(c, _, args): macro Tree.node(TNew(Tree.cls($v{typeName(c.get())}), [], [$a{args.map(project)}]));
			case TConst(TThis): macro Tree.node(TConst(TThis));
			case TConst(TSuper): macro Tree.node(TConst(TSuper));
			case TParenthesis(x): macro Tree.node(TParenthesis($e{project(x)}));
			case TMeta(m, x): macro Tree.node(TMeta({name: $v{m.name}, pos: Tree.num(0).pos, params: []}, $e{project(x)}));
			case TVar(v, init): macro Tree.let($v{v.id}, $e{project(init)});
			case TBlock(xs): macro Tree.block([$a{xs.map(project)}]);
			case TArray(a, i): macro Tree.node(TArray($e{project(a)}, $e{project(i)}));
			case TBinop(op, a, b): macro Tree.node(TBinop($e{binary(op)}, $e{project(a)}, $e{project(b)}));
			case TUnop(op, post, x): macro Tree.node(TUnop($v{op}, $v{post}, $e{project(x)}));
			case TIf(cond, yes, no): macro Tree.node(TIf($e{project(cond)}, $e{project(yes)}, $e{project(no)}));
			case TTypeExpr(TClassDecl(c)): macro Tree.node(TTypeExpr(TClassDecl(Tree.cls($v{typeName(c.get())}))));
			case TTypeExpr(TAbstract(a)): macro Tree.node(TTypeExpr(M14MacroTypedExprInterpSessionFixture.target($v{typeName(a.get())})));
			case TTypeExpr(TEnumDecl(en)): macro Tree.node(TTypeExpr(TEnumDecl($e{enumRef(en.get())})));
			case TWhile(cond, body, normal): macro Tree.node(TWhile($e{project(cond)}, $e{project(body)}, $v{normal}));
			case TFor(v, it, body): macro Tree.node(TFor(Tree.variable($v{v.id}), $e{project(it)}, $e{project(body)}));
			case TBreak: macro Tree.node(TBreak);
			case TContinue: macro Tree.node(TContinue);
			case TEnumIndex(x): macro Tree.node(TEnumIndex($e{project(x)}));
			case TEnumParameter(x, field, index):
				macro Tree.node(TEnumParameter($e{project(x)}, $e{constructor(field)}, $v{index}));
			case TSwitch(x, cases, other):
				final branches = [
					for (c in cases)
						macro {values: [$a{c.values.map(project)}], expr: $e{project(c.expr)}}
				];
				macro Tree.node(TSwitch($e{project(x)}, [$a{branches}], $e{project(other)}));
			case TThrow(x): macro Tree.node(TThrow($e{project(x)}));
			case TTry(body, catches):
				final handlers = [
					for (c in catches)
						macro {v: Tree.variable($v{c.v.id}, $e{runtimeType(c.v.t)}), expr: $e{project(c.expr)}}
				];
				macro Tree.node(TTry($e{project(body)}, [$a{handlers}]));
			default: throw "unexpected fixture node " + haxe.macro.TypedExprTools.toString(e);
		}
	}

	static function restType(t:Type):Expr {
		return hxhxmacrointerp.MacroInterpTypes.isRest(t) ? macro M14MacroTypedExprInterpSessionFixture.primitive("haxe.Rest", [TDynamic(null)]) : macro null;
	}

	static function constructor(f:EnumField):Expr {
		final opts = switch f.type {
			case TFun(params, _): [for (p in params) p.opt];
			default: [];
		}
		return macro M14MacroTypedExprInterpSessionFixture.enumField($v{f.name}, $v{f.index}, $v{opts});
	}

	static function enumRef(en:EnumType):Expr {
		final fields = [for (name in en.names) constructor(en.constructs[name])];
		return macro M14MacroTypedExprInterpSessionFixture.enumDeclaration($v{en.name}, $v{en.pack}, $v{en.module}, [$a{fields}]);
	}

	static function declaration(c:ClassType):Expr {
		final base = c.superClass == null ? null : typeName(c.superClass.t.get());
		function field(f:ClassField):Expr {
			final kind = switch f.kind {
				case FMethod(method): macro FMethod($v{method});
				case FVar(read, write): macro FVar($v{read}, $v{write});
			}
			return macro M14MacroTypedExprInterpSessionFixture.member($v{f.name}, $e{project(f.expr())}, $kind, $v{f.meta.has(":isVar")});
		}
		final interfaces = [
			for (i in c.interfaces)
				macro {t: Tree.ref(classes.get($v{typeName(i.t.get())})), params: []}
		];
		final ctor = c.constructor == null ? macro null : field(c.constructor.get());
		return macro {
			final cls = classes.get($v{typeName(c)});
			cls.module = $v{c.module};
			cls.pack = $v{c.pack};
			cls.name = $v{c.name};
			cls.isInterface = $v{c.isInterface};
			cls.isExtern = $v{c.isExtern};
			cls.interfaces = [$a{interfaces}];
			if ($v{base} != null)
				cls.superClass = {t: Tree.ref(classes.get($v{base}) ?? Tree.cls($v{base}).get()), params: []};
			cls.fields = Tree.ref([$a{c.fields.get().map(field)}]);
			cls.statics = Tree.ref([$a{c.statics.get().map(field)}]);
			cls.constructor = $e{c.constructor == null ? macro null : macro Tree.ref($ctor)};
			cls.init = $e{project(c.init)};
		};
	}
	#end

	/** Context is available when typing for eval. Reuse that exact executable
		tree under Node through the existing test runner's compiler defines. */
	static macro function fixture(key:String):Expr {
		if (Context.defined("js")) {
			final source = Context.definedValue(key);
			if (source == null)
				throw "Compile via the M14 eval runner to supply the session program";
			return Context.parse(haxe.zip.Uncompress.run(haxe.crypto.Base64.decode(source)).toString(), Context.currentPos());
		}
		final owner = "M14MacroTypedExprInterpSessionMacros";
		final model = "M14MacroTypedExprInterpCorpusModel";
		final modules = switch key {
			case "m14_compiler_body": ["M14MacroTypedExprInterpCompilerModel", "M14MacroTypedExprInterpCompilerRow"];
			case "m14_corpus_body": [model, "M14MacroTypedExprInterpCorpusMacros"];
			case "m14_session_body": [owner];
			default: throw "Unknown typed fixture";
		}
		final types = [for (module in modules) for (t in Context.getModule(module)) t];
		// Execute the original compiler records before any transport.
		final loader = new hxhxmacrointerp.MacroInterpLoader(types);
		final vm = new hxhxmacrointerp.MacroInterpSession(loader);
		final corpus = key == "m14_corpus_body";
		if (key == "m14_compiler_body") {
			if (!vm.runInitMacro(modules[1], "expanded", []).match(VString("run:2026-12-27:4294967299:42")))
				throw "original compiler expansion";
		} else if (corpus) {
			M14MacroTypedExprInterpCorpusTest.checkModel(vm);
		} else {
			vm.runInitMacro(owner, "init", [VString("direct")]);
			vm.runAfterInitMacros();
			if (!vm.runInitMacro(owner, "exceptions", []).match(VString("boom/custom/40/positioned")))
				throw "original typed macro declarations";
			final arg = hxhxmacrointerp.MacroInterpExprCodec.encodeExpr(macro 42);
			final result = vm.runExprMacro(owner, "expand", [arg]);
			if (!result.expr.match(EBlock([_, {expr: EConst(CInt("50", _))}])))
				throw "original typed expression macro";
		}
		final owners = new Map<String, ClassType>();
		final declarations = [];
		for (t in types)
			switch t {
				case TInst(c, _):
					final name = typeName(c.get());
					owners.set(name, c.get());
					declarations.push(macro TInst(Tree.ref(classes.get($v{name})), []));
				case TEnum(e, _):
					declarations.push(macro TEnum($e{enumRef(e.get())}, []));
				case TAbstract(a, _) if (a.get().impl != null):
					final impl = a.get().impl.get();
					owners.set(typeName(impl), impl);
					declarations.push(macro implementation($v{typeName(a.get())}, classes.get($v{typeName(impl)})));
				default:
			}
		final names = [for (n in owners.keys()) n];
		names.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		final bodies = [for (n in names) declaration(owners[n])];
		if (corpus)
			declarations.push(macro stringType());
		final program = macro {
			final classes = [for (name in $v{names}) name => Tree.cls(name).get()];
			$b{bodies};
			([$a{declarations}] : Array<haxe.macro.Type>);
		};
		// Keep the replay below the command-line size limit as more modules are linked.
		final bytes = haxe.io.Bytes.ofString(haxe.macro.ExprTools.toString(program));
		final source = haxe.crypto.Base64.encode(haxe.zip.Compress.run(bytes, 6));
		return macro {portableSource.set($v{key}, $v{source}); $program;};
	}

	#if !macro
	public static final portableSource = new Map<String, String>();

	public static function member(name:String, body:TypedExpr, kind:haxe.macro.Type.FieldKind, isVar:Bool):ClassField {
		final f = Tree.field(name, body);
		f.kind = kind;
		if (isVar)
			f.meta = {
				has: key -> key == ":isVar",
				get: () -> [{name: ":isVar", params: [], pos: f.pos}],
				extract: key -> key == ":isVar" ? f.meta.get() : [],
				add: (_, _, _) -> throw "read-only fixture",
				remove: _ -> throw "read-only fixture"
			};
		return f;
	}

	/** Preserve the declaration's module and argument flags without constructing
		an enum in the native application or asking that target to link it. */
	public static function enumMember(name:String, pack:Array<String>, module:String, field:EnumField):TypedExpr {
		final owner = enumDeclaration(name, pack, module, [field]);
		return Tree.node(TField(Tree.node(TTypeExpr(TEnumDecl(owner))), FEnum(owner, field)));
	}

	public static function enumField(name:String, index:Int, optional:Array<Bool>):EnumField {
		final result = TDynamic(null);
		return {
			name: name,
			index: index,
			pos: Tree.num(0).pos,
			params: [],
			doc: null,
			meta: null,
			type: optional.length == 0 ? result : TFun([
				for (opt in optional)
					{
						name: "arg",
						opt: opt,
						t: result
					}
			], result)
		};
	}

	public static function enumDeclaration(name:String, pack:Array<String>, module:String, fields:Array<EnumField>):Ref<EnumType> {
		return Tree.ref(({
			name: name,
			pack: pack,
			module: module,
			params: [],
			pos: Tree.num(0).pos,
			meta: null,
			doc: null,
			isPrivate: false,
			isExtern: false,
			exclude: () -> {},
			names: fields.map(f -> f.name),
			constructs: [for (f in fields) f.name => f]
		} : EnumType));
	}

	static function implementation(name:String, impl:ClassType):Type {
		final ref = abstractRef(name);
		ref.get().impl = Tree.ref(impl);
		ref.get().module = impl.module;
		return TAbstract(ref, []);
	}

	public static function stringType():Type
		return TInst(Tree.cls("String"), []);

	public static function primitive(name:String, ?params:Array<Type>):Type {
		return TAbstract(abstractRef(name), params ?? []);
	}

	public static function target(name:String):ModuleType
		return TAbstract(abstractRef(name));

	static function abstractRef(name:String):Ref<AbstractType> {
		final info:AbstractType = {
			name: name,
			pack: [],
			module: name,
			pos: Tree.num(0).pos,
			isPrivate: false,
			isExtern: false,
			params: [],
			meta: null,
			doc: null,
			exclude: () -> {},
			type: TDynamic(null),
			impl: null,
			binops: [],
			unops: [],
			from: [],
			to: [],
			array: [],
			resolve: null,
			resolveWrite: null
		};
		return Tree.ref(info);
	}

	public static function types():Array<Type>
		return fixture("m14_session_body");

	public static function compiler():Array<Type>
		return fixture("m14_compiler_body");

	public static function corpus():Array<Type>
		return fixture("m14_corpus_body");
	#end
}
