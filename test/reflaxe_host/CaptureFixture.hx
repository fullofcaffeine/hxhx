import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Printer;
import haxe.macro.Type;

/**
	Freeze just the sample package before Reflaxe preprocesses it. Refs, metadata
	accessors and delayed method bodies cannot travel as JSON. Reify constructors
	so both hosts type-check the input without copying OCaml or compiler handles.
**/
class CaptureFixture {
	public static function register():Void {
		Context.onGenerate(types -> {
			final declarations = [];
			for (t in types)
				switch t {
					case TInst(ref, _) if (ref.get().module == "sample.Main"):
						final c = ref.get();
						declarations.push(macro g.mainClass.pos = $v{Context.getPosInfos(c.pos)});
						for (f in c.statics.get()) {
							final body = expression(f.expr());
							switch f.kind {
								case FMethod(_):
									declarations.push(macro g.method($v{f.name}, $v{Context.getPosInfos(f.pos)}, $v{f.isPublic}, ${type(f.type)}, () -> $body));
								case FVar(_, _):
									declarations.push(macro g.staticVar($v{f.name}, $v{Context.getPosInfos(f.pos)}, $v{f.isPublic}, $v{f.isFinal},
										${type(f.type)}, () -> $body));
							}
						}
					case TEnum(ref, _) if (ref.get().module == "sample.Result"):
						final en = ref.get();
						declarations.push(macro g.resultEnum.pos = $v{Context.getPosInfos(en.pos)});
						for (name in en.names) {
							final f = en.constructs.get(name);
							declarations.push(macro g.addConstructor($v{name}, $v{f.index}, $v{Context.getPosInfos(f.pos)}, ${type(f.type)}));
						}
					case _:
				}
			final main = expression(Context.getMainExpr());
			final fixture = macro class Captured {
				public static function classPath():Array<String>
					return $v{Context.getClassPath()};

				public static function graph():HostGraph {
					final g = new HostGraph();
					$b{declarations};
					g.mainExpr = $main;
					return g;
				}
			};
			final source = "import haxe.macro.Type;\n" + new Printer().printTypeDefinition(fixture);
			sys.io.File.saveContent(Context.definedValue("host_fixture"), source);
		}, false);
	}

	static function type(t:Type):Expr {
		final node = switch t {
			case TAbstract(ref, []) if (ref.toString() == "Int"): macro g.intType;
			case TAbstract(ref, []) if (ref.toString() == "Void"): macro g.voidType;
			case TInst(ref, []) if (ref.toString() == "String"): macro g.stringType;
			case TInst(ref, [elem]) if (ref.toString() == "Array"): macro g.arrayType(${type(elem)});
			case TEnum(ref, []) if (ref.toString() == "sample.Result"): macro g.resultType;
			case TType(_, _): type(Context.follow(t));
			case TAnonymous(ref): switch ref.get().status {
					case AClassStatics(_): macro g.classStatics;
					case AEnumStatics(_): macro g.enumStatics;
					case _: throw "Unexpected anonymous type";
				}
			case TFun(args, ret):
				final inputs = [for (a in args) macro {name: $v{a.name}, opt: $v{a.opt}, t: ${type(a.t)}}];
				macro TFun($a{inputs}, ${type(ret)});
			case TDynamic(null): macro TDynamic(null);
			case _: throw 'Unexpected fixture type $t';
		}
		return macro g.named($node, $v{haxe.macro.TypeTools.toString(t)});
	}

	static function variable(v:TVar):Expr
		return macro g.local($v{v.id}, $v{v.name}, ${type(v.t)});

	static function expression(e:TypedExpr):Expr {
		final node = switch e.expr {
			case TFunction(f):
				final args = [for (a in f.args) macro {v: ${variable(a.v)}, value: null}];
				macro TFunction({args: $a{args}, t: ${type(f.t)}, expr: ${expression(f.expr)}});
			case TBlock(items):
				final body = macro $a{items.map(expression)};
				macro TBlock($body);
			case TReturn(value): macro TReturn(${expression(value)});
			case TLocal(v): macro TLocal(${variable(v)});
			case TVar(v, init): macro TVar(${variable(v)}, ${expression(init)});
			case TBinop(OpAdd, a, b): macro TBinop(OpAdd, ${expression(a)}, ${expression(b)});
			case TConst(TInt(i)): macro TConst(TInt($v{i}));
			case TConst(TString(s)): macro TConst(TString($v{s}));
			case TArrayDecl(items):
				final elems = macro $a{items.map(expression)};
				macro TArrayDecl($elems);
			case TCall(fn, args): macro TCall(${expression(fn)}, $a{args.map(expression)});
			case TTypeExpr(TClassDecl(_)): macro TTypeExpr(TClassDecl(g.mainRef));
			case TTypeExpr(TEnumDecl(_)): macro TTypeExpr(TEnumDecl(g.resultRef));
			case TField(owner, FStatic(_, field)): macro TField(${expression(owner)}, FStatic(g.mainRef, g.methodRef($v{field.get().name})));
			case TField(owner, FEnum(_, field)): macro TField(${expression(owner)}, FEnum(g.resultRef, g.resultEnum.constructs.get($v{field.name})));
			case _: throw 'Unexpected fixture expression ${e.expr.getName()}';
		}
		return macro {expr: $node, t: ${type(e.t)}, pos: $v{Context.getPosInfos(e.pos)}};
	}
}
