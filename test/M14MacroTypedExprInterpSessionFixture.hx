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
@:access(M14MacroTypedExprInterpBridgeTest)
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
						macro {v: Tree.variable($v{a.v.id}), value: $e{project(a.value)}}
				];
				macro Tree.node(TFunction({
					args: [$a{args}],
					t: TDynamic(null),
					expr: $e{project(fn.expr)}
				}));
			case TReturn(x): macro Tree.node(TReturn($e{project(x)}));
			case TCast(x, null): macro Tree.node(TCast($e{project(x)}, null));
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
				final kind = owner.get();
				final ctor = kind.module.split(".").concat([kind.name, f.name]);
				macro M14MacroTypedExprInterpBridgeTest.constructor($p{ctor}, []);
			case TCall({expr: TField(_, FEnum(owner, f))}, args):
				final kind = owner.get();
				final ctor = kind.module.split(".").concat([kind.name, f.name]);
				final arity = switch f.type {
					case TFun(params, _): params.length;
					default: throw "expected constructor";
				};
				final empty = [for (_ in 0...arity) macro null];
				macro M14MacroTypedExprInterpBridgeTest.constructor($p{ctor}($a{empty}), [$a{args.map(project)}], $v{arity - args.length});
			case TCall(fn, args): macro Tree.call($e{project(fn)}, [$a{args.map(project)}]);
			case TField(_, FStatic(owner, f)): macro Tree.staticField(Tree.cls($v{typeName(owner.get())}), $v{f.get().name});
			// Preserve the field owners used to recognize inlined JS map operations.
			case TField(base, FInstance(owner, _, f)) if (typeName(owner.get()) == "haxe.ds.ObjectMap"):
				macro Tree.node(TField($e{project(base)}, FInstance(Tree.cls("haxe.ds.ObjectMap"), [], Tree.ref(Tree.field($v{f.get().name})))));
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

	static function declaration(c:ClassType):Expr {
		final base = c.superClass == null ? null : typeName(c.superClass.t.get());
		function field(f:ClassField):Expr
			return macro Tree.field($v{f.name}, $e{project(f.expr())});
		final ctor = c.constructor == null ? macro null : field(c.constructor.get());
		return macro {
			final cls = classes.get($v{typeName(c)});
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
	static macro function fixture():Expr {
		if (Context.defined("js")) {
			final source = Context.definedValue("m14_session_body");
			if (source == null)
				throw "Compile via the M14 eval runner to supply the session program";
			return Context.parse(StringTools.urlDecode(source), Context.currentPos());
		}
		final owners = [
			for (t in Context.getModule("M14MacroTypedExprInterpSessionMacros"))
				switch t {
					case TInst(c, _):
						c.get();
					default:
						throw "unexpected fixture declaration";
				}
		];
		final names = [for (c in owners) typeName(c)];
		// Exercise the compiler's declarations directly before rebuilding their
		// executable references for the two standalone runtimes.
		final vm = new hxhxmacrointerp.MacroInterpSession(owners);
		final owner = "M14MacroTypedExprInterpSessionMacros";
		vm.runInitMacro(owner, "init", [VString("direct")]);
		vm.runAfterInitMacros();
		if (!vm.runInitMacro(owner, "exceptions", []).match(VString("boom/custom/40/positioned")))
			throw "original typed macro declarations";
		final arg = hxhxmacrointerp.MacroInterpExprCodec.encodeExpr(macro 42);
		final result = vm.runExprMacro(owner, "expand", [arg]);
		if (!result.expr.match(EBlock([_, {expr: EConst(CInt("50", _))}])))
			throw "original typed expression macro";
		final bodies = owners.map(declaration);
		final program = macro {
			final classes = [for (name in $v{names}) name => Tree.cls(name).get()];
			$b{bodies};
			[for (name in $v{names}) classes.get(name)];
		};
		final source = StringTools.urlEncode(haxe.macro.ExprTools.toString(program));
		return macro {portableSource = $v{source}; $program;};
	}

	#if !macro
	public static var portableSource:String;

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

	public static function classes():Array<ClassType>
		return fixture();
	#end
}
