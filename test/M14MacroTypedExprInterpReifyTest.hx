import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpEnv;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpMemoryHost;
#if macro
import haxe.macro.Context;
#else
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.rejects;
import M14MacroTypedExprInterpBridgeTest.limited;
#end

/** A secondary type distinguishes the abstract's name from its module. */
abstract M14PrinterNumber(Int) {
	public static function one()
		return 1;
}

/** The compiler supplies real reification trees. Standalone assertions run
	inside the VM on both targets, including its budget and snapshot boundaries. */
@:access(M14MacroTypedExprInterpObjectsTest)
@:access(M14MacroTypedExprInterpBridgeTest)
class M14MacroTypedExprInterpReifyTest {
	#if eval
	static function splices(n:Int, name:String, item:Expr, items:Array<Expr>):Expr
		return macro {
			$v{n};
			$i{name};
			$e{item};
			[$a{items}];
			$b{items};
		};
	#end

	#if macro
	static function project(e:TypedExpr):Expr {
		return switch e.expr {
			case TFunction(fn):
				final ids = [for (a in fn.args) macro $v{a.v.id}];
				macro Tree.node(TFunction({
					args: [for (id in [$a{ids}]) {v: Tree.variable(id), value: null}],
					t: TDynamic(null),
					expr: $e{project(fn.expr)}
				}));
			case TReturn(x): macro Tree.node(TReturn($e{project(x)}));
			case TCast(x, null): macro Tree.node(TCast($e{project(x)}, null));
			case TConst(TNull): macro Tree.node(TConst(TNull));
			case TConst(TBool(b)): macro Tree.node(TConst(TBool($v{b})));
			case TIdent(name): macro Tree.node(TIdent($v{name}));
			case TCall(fn = {expr: TIdent(_)}, args): macro Tree.call($e{project(fn)}, [$a{args.map(project)}]);
			case TConst(TString(s)): macro Tree.str($v{s});
			case TConst(TInt(n)): macro Tree.num($v{n});
			case TLocal(v): macro Tree.local($v{v.id});
			case TObjectDecl(fields):
				final fs = [for (f in fields) macro {name: $v{f.name}, expr: $e{project(f.expr)}}];
				macro Tree.node(TObjectDecl([$a{fs}]));
			case TArrayDecl(items): macro Tree.node(TArrayDecl([$a{items.map(project)}]));
			case TCall({expr: TField(_, FStatic(owner, f))}, args):
				final name = hxhxmacrointerp.MacroInterpProgram.typeName(owner.get());
				macro Tree.builtin($v{name}, $v{f.get().name}, [$a{args.map(project)}]);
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
			default: throw "unexpected reification node " + e.expr.getName();
		}
	}
	#end

	/** Compile ordinary quotes on each target. For the macro-context form,
		ask the typer for the intrinsic call and substitute it at every source
		position before replaying the executable tree on both runtimes. */
	static macro function quotes():Expr {
		final cases = [];
		final p = Context.currentPos();
		function intrinsic(e:TypedExpr):TypedExpr {
			return switch e.expr {
				case TObjectDecl([
					{name: "file", expr: {expr: TConst(TString(file))}},
					{name: "min", expr: {expr: TConst(TInt(min))}},
					{name: "max", expr: {expr: TConst(TInt(max))}}
				]):
					Context.typeExpr(Context.parse("untyped $__mk_pos__(" + haxe.Json.stringify(file) + "," + min + "," + max + ")", p));
				default: haxe.macro.TypedExprTools.map(e, intrinsic);
			}
		}
		for (source in [
			"macro 1",
			"macro { var x = 1; x; }",
			"macro @:foo x",
			"macro class Foo { public var a:Int; }"
		]) {
			final typed = Context.typeExpr(Context.parse(source, p));
			final opaque = intrinsic(typed);
			if (haxe.macro.TypedExprTools.toString(opaque, true).indexOf("$__mk_pos__") < 0)
				throw "missing macro position call";
			cases.push(project(typed));
			cases.push(project(opaque));
		}
		return macro [$a{cases}];
	}

	/** Eval types the actual splices. Project the executable nodes into calls
		to the existing test builders so no compiler references have to cross
		processes. The Node invocation receives this fixture, never its result. */
	static macro function fixture():Expr {
		if (Context.defined("js")) {
			final source = Context.definedValue("m14_reified_body");
			if (source == null)
				throw "Compile via m14_macro_typed_expr_interp_test.hxml to supply the eval-typed body";
			return Context.parse(StringTools.urlDecode(source), Context.currentPos());
		}
		final field = Lambda.find(Context.getLocalClass().get().statics.get(), f -> f.name == "splices");
		final typed = field.expr();
		final args = [
			VInt(19),
			VString("entry"),
			encodeExpr(macro 7),
			VArray([encodeExpr(macro first), encodeExpr(macro second)])
		];
		switch typed.expr {
			case TFunction(fn):
				final env = new MacroInterpEnv();
				for (i => a in fn.args)
					env.bind(a.v.id, args[i]);
				verify(new MacroTypedExprInterp(null, 10000, 32, new MacroInterpMemoryHost()).eval(fn.expr, env));
			default:
				throw "expected a typed splice function";
		}
		final tree = project(typed);
		final source = StringTools.urlEncode(haxe.macro.ExprTools.toString(tree));
		return macro {portableSource = $v{source}; $tree;};
	}

	/** Exercise the forms emitted by each target's inliner, including the
		eval parser constructor and JavaScript's indexed byte storage. */
	static macro function authoredStdlib():Expr {
		final vm = new MacroTypedExprInterp();
		final replace = Context.typeExpr(macro new EReg("(a)", "g").replace("aba", "<$1>"));
		if (!vm.eval(replace).match(VString("<a>b<a>")))
			throw "typed EReg.replace";
		final alloc = Context.typeExpr(macro {
			final b = haxe.io.Bytes.alloc(4);
			b.set(5, 7);
			b.setInt32(0, 0x01020304);
			b.toHex();
		});
		if (!vm.eval(alloc).match(VString("04030201")))
			throw "typed Bytes.alloc";
		if (!vm.eval(Context.typeExpr(macro EReg.escape("a.b"))).match(VString("a\\.b")))
			throw "typed EReg.escape";
		final json = Context.typeExpr(macro haxe.Json.stringify(haxe.Json.parse('[true,{"x":42}]')));
		if (!vm.eval(json).match(VString('[true,{"x":42}]')))
			throw "typed Json";
		final binary = Context.typeExpr(macro {
			final b = haxe.io.Bytes.ofString("hello");
			b.set(0, 72);
			b.get(0) + "/" + b.toString() + "/" + haxe.crypto.Sha256.make(b).toHex();
		});
		final expected = "72/Hello/" + haxe.crypto.Sha256.make(haxe.io.Bytes.ofString("Hello")).toHex();
		if (!vm.eval(binary).equals(VString(expected)))
			throw "typed Bytes and digest";
		final regex = Context.typeExpr(macro new EReg("a", "g").map("aba", r -> r.matched(0).toUpperCase()));
		if (!vm.eval(regex).match(VString("AbA")))
			throw "typed regex callback";
		return macro null;
	}

	static macro function differential():Expr {
		if (!Context.defined("eval"))
			return macro null;
		final types = Context.getModule("haxe.xml.Access");
		final current = Context.getPosInfos(Context.currentPos());
		final host = new MacroInterpMemoryHost({
			pos: current,
			resolveType: (ct, pos) -> {
				if (pos.file != current.file || pos.min != current.min || pos.max != current.max)
					throw "complex type position";
				return hxhxmacrointerp.MacroInterpTypeCodec.encodeType(Context.resolveType(new hxhxmacrointerp.MacroInterpExprReader().complexType(ct),
					Context.makePosition(pos)));
			},
			modules: ["haxe.xml.Access" => types.map(hxhxmacrointerp.MacroInterpTypeCodec.encodeType)],
			typeExpr: e -> hxhxmacrointerp.MacroInterpTypedExprCodec.encodeTypedExpr(Context.typeExpr(decodeExpr(e))),
			parser: (s, p) -> encodeExpr(Context.parseInlineString(s, Context.makePosition(p)))
		});
		final vm = new MacroTypedExprInterp(null, 100000, 32, host);
		final xml = Context.typeExpr(macro {
			var found = "";
			for (t in haxe.macro.Context.getModule("haxe.xml.Access"))
				switch t {
					case TAbstract(r, _) if (r.get().name == "AttribAccess"):
						final a = r.get();
						found = a.resolve.name + "/" + a.resolveWrite.name;
					default: null;
				}
			found;
		});
		if (!vm.eval(xml).match(VString("resolve/_hx_set")))
			throw "missing AttribAccess resolver methods";
		final print = Context.typeExpr(macro function(ctx:{function typeExpr(e:haxe.macro.Expr):haxe.macro.Type.TypedExpr;},
				tools:{function toString(e:haxe.macro.Type.TypedExpr, pretty:Bool):String;}, e:haxe.macro.Expr,
				pretty:Bool) return tools.toString(ctx.typeExpr(e), pretty));
		function run(fn:TypedExpr, values:Array<MacroInterpValue>):MacroInterpValue {
			return switch fn.expr {
				case TFunction(f):
					final env = new MacroInterpEnv();
					for (i => a in f.args)
						env.bind(a.v.id, values[i]);
					vm.eval(f.expr, env);
				default: throw "expected differential function";
			}
		}
		for (input in [
			macro 1 + 2,
			macro "hi",
			macro "a'b\"c\\d\n\r\t\x00\x01\x0b\x1f",
			macro [1, 2].push(3),
			macro if (true) {
				1;
				2;
			} else {
				3;
				4;
			},
			macro {},
			macro [[], []],
			macro ["ab", "cd"],
			macro Math.abs(-2),
			macro "a".length,
			macro(1 + 2) * 3
		])
			for (pretty in [true, false]) {
				final expected = haxe.macro.TypedExprTools.toString(Context.typeExpr(input), pretty);
				final result = run(print, [
					VClass("haxe.macro.Context"),
					VClass("haxe.macro.TypedExprTools"),
					encodeExpr(input),
					VBool(pretty)
				]);
				if (!result.equals(VString(expected)))
					throw 'typed printer expected $expected, got $result';
			}
		// The exact same TVar IDs must reach both printers.
		final inspect = Context.typeExpr(macro function(tools:{function toString(e:haxe.macro.Type.TypedExpr, pretty:Bool):String;},
				e:haxe.macro.Type.TypedExpr, pretty:Bool) return tools.toString(e, pretty));
		final x = Context.typeExpr(macro 1);
		final enumRef = switch Context.getType("haxe.macro.Expr.Constant") {
			case TEnum(r, _): r;
			default: throw "expected Constant enum";
		}
		final cls = switch Context.getType("String") {
			case TInst(c, _): c;
			default: throw "expected String class";
		}
		final cases = [
			for (input in [
				macro {var j = 3; j + 4;},
				macro function(cb:(Int->Int)->Int, a:{?x:Int}, b:{}) return 1,
				macro function(x:Int) return switch (x) {
					case 1: 3;
					default: 5;
				},
				macro {var x = []; var y = []; x;},
				macro function(a:Int = 4) return a + 1,
				macro if (true) "hey" else "s",
				macro {var f = "a".indexOf; f;},
				macro({
					var a = new Array<Int>();
					a[0];
				}),
				macro {x: 1, y: "test"},
				macro {var a = true; !a;},
				macro {
					while (true)
						break;
				},
				macro try 1 catch (e:String) 2,
				macro try 1 catch (i:Int) 2 catch (s:String) 3,
				macro function(t:{function foo():Int;}) return t.foo,
				macro haxe.Int32,
				macro M14PrinterNumber.one(),
				macro haxe.macro.Expr.Constant.CIdent("x")
			])
				Context.typeExpr(input)
		];
		// Following the statics typedef exposes a different printed type.
		for (input in [macro haxe.Int32, macro Math, macro Int, macro haxe.macro.Expr.Constant])
			cases.push({expr: x.expr, t: Context.follow(Context.typeExpr(input).t), pos: x.pos});
		final voidType = Context.getType("Void");
		for (name in ["", "arg"])
			cases.push({expr: x.expr, t: TFun([{name: name, opt: false, t: voidType}], voidType), pos: x.pos});
		for (syntax in [
			"(null : ()->Void)",
			"(null : ()->Int)",
			"{ final y = 2; y; }",
			"{ static final y = 1; y; }",
			"v -> v + 1",
			"(a, b) -> { a; b; }",
			"cast(x, Int)",
			"new Map<String,Int>()",
			"function(a:Int, ?b:String) return a",
			"(null : {?field:Int, x:String})",
			"switch (x) {}"
		]) {
			final meta = {name: ":ast", params: [Context.parse(syntax, x.pos)], pos: x.pos};
			cases.push({expr: TMeta(meta, x), t: x.t, pos: x.pos});
		}
		for (d in [
			TEnumIndex(x),
			TEnumParameter(x, enumRef.get().constructs.get("CIdent"), 0),
			TCast(x, TClassDecl(cls)),
			TField(x, FDynamic("member")),
			TMeta({
				name: ":tag",
				params: [macro 1],
				pos: x.pos
			}, x),
			TSwitch(x, [{values: [x], expr: x}], x)
		])
			cases.push({expr: d, t: x.t, pos: x.pos});
		final children = Context.typeExpr(macro function(e:haxe.macro.Type.TypedExpr) {
			final names = [];
			haxe.macro.TypedExprTools.iter(e, c -> names.push(Type.enumConstructor(c.expr)));
			final copy = haxe.macro.TypedExprTools.map(e, c -> {
				names.push(Type.enumConstructor(c.expr));
				return c;
			});
			return names.join("/");
		});
		for (e in cases) {
			final encoded = hxhxmacrointerp.MacroInterpTypedExprCodec.encodeTypedExpr(e);
			final names = [];
			haxe.macro.TypedExprTools.iter(e, c -> names.push(c.expr.getName()));
			haxe.macro.TypedExprTools.map(e, c -> {
				names.push(c.expr.getName());
				return c;
			});
			if (!run(children, [encoded]).equals(VString(names.join("/"))))
				throw "typed child traversal order for " + e.expr.getName();
			for (pretty in [true, false]) {
				final expected = haxe.macro.TypedExprTools.toString(e, pretty);
				final result = run(inspect, [VClass("haxe.macro.TypedExprTools"), encoded, VBool(pretty)]);
				if (!result.equals(VString(expected)))
					throw 'typed printer expected $expected, got $result';
			}
		}
		final complex = Context.typeExpr(macro function(tools:{
			function toType(ct:haxe.macro.Expr.ComplexType):haxe.macro.Type;
			function toString(ct:haxe.macro.Expr.ComplexType):String;
		}, ct:haxe.macro.Expr.ComplexType) {
			return switch tools.toType(ct) {
				case TInst(r, _): tools.toString(ct) + "/" + r.get().name;
				default: "unexpected type";
			}
		});
		if (haxe.macro.ComplexTypeTools.toType(null) != null)
			throw "expected null type";
		final ct = macro :Array<String>;
		final expectedType = haxe.macro.ComplexTypeTools.toType(ct);
		final expectedName = switch expectedType {
			case TInst(r, _): r.get().name;
			default: throw "expected instance";
		}
		final result = run(complex, [
			VClass("haxe.macro.ComplexTypeTools"),
			new hxhxmacrointerp.MacroInterpExprWriter().complexType(ct)
		]);
		if (!result.equals(VString(haxe.macro.ComplexTypeTools.toString(ct) + "/" + expectedName)))
			throw "complex type tools";
		final fmt = Context.typeExpr(macro function(tools:{function formatString(s:String, p:haxe.macro.Expr.Position):haxe.macro.Expr;}, s:String,
				p:haxe.macro.Expr.Position) return tools.formatString(s, p));
		final pos = Context.makePosition({file: "format.hx", min: 12, max: 80});
		for (s in [
			"",
			"$x",
			"${x + 1}",
			"$$",
			"é$$hi$x!",
			"a$$b${x}",
			"🚀$$b${x}",
			"a$$b${x+1}",
			"a$$b${x}z$y",
			"é$$${x}$$${y}",
			"$x$y",
			"$2",
			"${{a:1}.a}",
			"it's $x",
			"$x isn't $y",
			"${~/\"/.match(x)}"
		]) {
			final expected = haxe.macro.MacroStringTools.formatString(s, pos);
			final actual = decodeExpr(run(fmt, [VClass("haxe.macro.MacroStringTools"), VString(s), encodePosition(pos)]));
			final printer = new haxe.macro.Printer();
			if (printer.printExprWithPositions(expected) != printer.printExprWithPositions(actual))
				throw 'format $s expected ${printer.printExprWithPositions(expected)}, got ${printer.printExprWithPositions(actual)}';
		}
		return macro null;
	}

	static function verify(value:MacroInterpValue) {
		final result = decodeExpr(value);
		switch result.expr {
			case EBlock([
				{expr: EConst(CInt("19", null))},
				{expr: EConst(CIdent("entry"))},
				{expr: EConst(CInt("7", null))},
				{expr: EArrayDecl(a)},
				{expr: EBlock(b)}
			]):
				for (items in [a, b])
					if (items.length != 2
						|| !items[0].expr.match(EConst(CIdent("first")))
						|| !items[1].expr.match(EConst(CIdent("second"))))
						throw "array or block splice mismatch";
			default:
				throw "reified syntax mismatch";
		}
	}

	#if !macro
	public static var portableSource(default, null):String;

	static function compiledQuotes() {
		final vm = new MacroTypedExprInterp();
		final inputs:Array<TypedExpr> = quotes();
		for (i => input in inputs) {
			final value = vm.eval(input);
			switch i >> 1 {
				case 0:
					check(decodeExpr(value).expr.match(EConst(CInt("1", null))), "integer quote");
				case 1:
					switch decodeExpr(value).expr {
						case EBlock([{expr: EVars([v])}, {expr: EConst(CIdent("x"))}]):
							check(v.name == "x"
								&& v.namePos.max == v.namePos.min + 1
								&& v.expr.expr.match(EConst(CInt("1", null))), "variable position");
						default: throw "variable quote";
					}
				case 2:
					switch decodeExpr(value).expr {
						case EMeta(m, {expr: EConst(CIdent("x"))}): check(m.name == ":foo" && m.pos.max > m.pos.min, "metadata position");
						default: throw "metadata quote";
					}
				case 3:
					final td = decodeTypeDefinition(value);
					final field = td.fields[0];
					check(td.name == "Foo" && field.name == "a" && td.pos.min < field.pos.min && field.pos.max < td.pos.max && field.access[0] == APublic,
						"class and field positions");
			}
		}
	}

	static function reify() {
		final fn:TypedExpr = fixture();
		final env = new MacroInterpEnv();
		final p = Tree.num(0).pos;
		function syntax(c:Constant)
			return encodeExpr({pos: p, expr: EConst(c)});
		env.bind(1, syntax(CInt("7")));
		env.bind(2, VArray([syntax(CIdent("first")), syntax(CIdent("second"))]));
		final call = Tree.call(fn, [Tree.num(19), Tree.str("entry"), Tree.local(1), Tree.local(2)]);
		verify(new MacroTypedExprInterp(null, 10000, 32, new MacroInterpMemoryHost()).eval(call, env));
	}

	static function json(method:String, args:Array<TypedExpr>)
		return Tree.builtin("haxe.Json", method, args);

	static function standard() {
		final vm = new MacroTypedExprInterp();
		final sample = '{"a":[true,null,-3,1.25,"hi\\n\\t\\u00e9\\ud83d\\ude80"]}';
		final parsed = json("parse", [Tree.str(sample)]);
		check(vm.eval(json("stringify", [parsed])).equals(VString('{"a":[true,null,-3,1.25,"hi\\n\\té🚀"]}')), "JSON escapes and unicode");
		function parse(s:String)
			return json("parse", [Tree.str(s)]);
		check(vm.eval(parse(" -42 ")).match(VInt(-42))
			&& vm.eval(parse("2e-1")).match(VFloat(0.2))
			&& vm.eval(parse("1e3")).match(VInt(1000)), "JSON numbers");
		check(vm.eval(parse("false")).match(VBool(false)) && vm.eval(parse("null")) == VNull, "JSON atoms");
		check(vm.eval(parse('"a\\/b\\\\c\\"d\\b\\f\\r"')).match(VString('a/b\\c"d\x08\x0c\r')), "JSON quoted characters");
		final nested = parse('{"z":{},"a":[-1,{"b":false}]}');
		final pretty = json("stringify", [nested, Tree.node(TConst(TNull)), Tree.str("  ")]);
		check(vm.eval(pretty).match(VString('{\n  "a": [\n    -1,\n    {\n      "b": false\n    }\n  ],\n  "z": {}\n}')), "pretty JSON");
		rejects(() -> vm.eval(json("stringify", [nested, Tree.fn([], Tree.num(1))])));
		for (bad in [
			"[1,]",
			"{",
			"01",
			"1.",
			"1e",
			"false true",
			'"\\x"',
			'"unfinished',
			'{"a":}',
			"null!"
		]) {
			final guarded = Tree.node(TTry(parse(bad), [{v: Tree.variable(8, TInst(Tree.cls("String"), [])), expr: Tree.str("caught")}]));
			check(vm.eval(guarded).match(VString("caught")), "JSON parse error " + bad);
		}
		rejects(() -> vm.eval(parse([for (_ in 0...600) "["].join(""))));
		limited(() -> new MacroTypedExprInterp(null, 10).eval(parsed));
	}

	static function typed() {
		final env = new MacroInterpEnv();
		final original = Tree.node(TBinop(OpAdd, Tree.num(1), Tree.num(2)));
		final raw = hxhxmacrointerp.MacroInterpTypedExprCodec.encodeTypedExpr(original);
		final input = encodeExpr({pos: original.pos, expr: EConst(CInt("3"))});
		env.bind(1, input);
		final host = new MacroInterpMemoryHost({
			typeExpr: e -> {
				check(e != input && decodeExpr(e).expr.match(EConst(CInt("3", null))), "typeExpr input");
				return raw;
			}
		});
		final vm = new MacroTypedExprInterp(null, 1000, 16, host);
		final query = Tree.builtin("haxe.macro.Context", "typeExpr", [Tree.local(1)]);
		rejects(() -> new MacroTypedExprInterp(null, 100, 8, new MacroInterpMemoryHost()).eval(query, env));
		final first = vm.eval(query, env);
		env.bind(2, first);
		final root = Tree.local(2);
		function tools(name:String, args:Array<TypedExpr>)
			return Tree.builtin("haxe.macro.TypedExprTools", name, args);
		function pretty(x:TypedExpr)
			return tools("toString", [x, Tree.node(TConst(TBool(true)))]);
		final seen = Tree.local(3);
		env.bind(3, VArray([]));
		final child = Tree.local(4);
		final callback = Tree.fn([4], Tree.method(seen, "push", [pretty(child)]));
		final iter = tools("iter", [root, callback]);
		check(vm.eval(iter, env) == VNull && vm.eval(seen, env).match(VArray([VString("1"), VString("2")])), "direct children in order");
		final replacement = hxhxmacrointerp.MacroInterpTypedExprCodec.encodeTypedExpr(Tree.num(9));
		env.bind(5, replacement);
		function replace(target:TypedExpr)
			return Tree.node(TBinop(OpAssign, Tree.get(target, "expr"), Tree.get(Tree.local(5), "expr")));
		final mapper = Tree.fn([4], Tree.node(TBlock([replace(child), child])));
		final mapped = tools("map", [root, mapper]);
		final modified = vm.eval(mapped, env);
		env.bind(6, modified);
		check(vm.eval(pretty(Tree.local(6)), env).match(VString("9 + 9")) && modified != first, "mapper output");
		check(vm.eval(pretty(root), env).match(VString("1 + 2")), "mapper did not mutate input");
		check(vm.eval(tools("toString", [root]), env).match(VString("[Binop:Dynamic]\n\t[Const:Dynamic] 1\n\t+\n\t[Const:Dynamic] 2")), "typed dump");
		for (call in [iter, mapped]) {
			limited(() -> new MacroTypedExprInterp(null, 8).eval(call, env));
			limited(() -> new MacroTypedExprInterp(null, 100, 1).eval(call, env));
		}
		final cls = Tree.cls("Visitor");
		cls.get().fields.get().push(Tree.field("identity", Tree.fn([4], child)));
		final program = new hxhxmacrointerp.MacroInterpProgram();
		program.registerClass(cls.get());
		final bound = Tree.get(Tree.node(TNew(cls, [], [])), "identity");
		final copy = tools("map", [root, bound]);
		check(new MacroTypedExprInterp(program).eval(pretty(copy), env).match(VString("1 + 2")), "bound mapper");
		limited(() -> new MacroTypedExprInterp(program, 100, 1).eval(copy, env));
		vm.eval(replace(root), env);
		check(vm.eval(pretty(query), env).match(VString("1 + 2")) && first != vm.eval(query, env), "typeExpr snapshot");
		final cycle = Tree.num(0);
		cycle.expr = TParenthesis(cycle);
		rejects(() -> hxhxmacrointerp.MacroInterpTypedExprCodec.encodeTypedExpr(cycle));
		final functionValue = hxhxmacrointerp.MacroInterpTypedExprCodec.encodeTypedExpr(Tree.fn([7], Tree.local(7)));
		env.bind(7, functionValue);
		check(vm.eval(pretty(Tree.local(7)), env).match(VString("function(v7:Dynamic) return v7")), "typed function and variable");
	}

	static function syntaxTools() {
		final env = new MacroInterpEnv();
		final pos = {file: "format", min: 3, max: 40};
		final ct:ComplexType = TPath({pack: [], name: "Array", params: [TPType(TPath({pack: [], name: "Int"}))]});
		final encoded = new hxhxmacrointerp.MacroInterpExprWriter().complexType(ct);
		final expected = hxhxmacrointerp.MacroInterpTypeCodec.encodeType(TInst(Tree.cls("Array"), []));
		final host = new MacroInterpMemoryHost({
			pos: pos,
			resolveType: (t, p) -> {
				check(t == encoded && p.file == pos.file && p.min == pos.min && p.max == pos.max, "current position for toType");
				return expected;
			},
			parser: (source, p) -> {
				check(source == "x+1" && p.min == 6 && p.max == 9, "braced interpolation parse");
				final value:Expr = {pos: p, expr: EBinop(OpAdd, {pos: p, expr: EConst(CIdent("x"))}, {pos: p, expr: EConst(CInt("1"))})};
				return encodeExpr(value);
			}
		});
		final vm = new MacroTypedExprInterp(null, 1000, 16, host);
		env.bind(1, encoded);
		env.bind(2, encodePosition(pos));
		function complex(name:String)
			return Tree.builtin("haxe.macro.ComplexTypeTools", name, [Tree.local(1)]);
		check(vm.eval(complex("toString"), env).equals(VString(haxe.macro.ComplexTypeTools.toString(ct))), "complex type printer");
		check(vm.eval(complex("toType"), env).match(VEnum(_, "TInst", _, _)), "complex type resolution");
		rejects(() -> new MacroTypedExprInterp().eval(complex("toType"), env));
		function strings(name:String, args:Array<TypedExpr>)
			return Tree.builtin("haxe.macro.MacroStringTools", name, args);
		for (pack in [[], ["a", "b"]]) {
			final parts = Tree.node(TArrayDecl(pack.map(Tree.str)));
			final dot = strings("toDotPath", [parts, Tree.str("Foo")]);
			check(vm.eval(dot, env).equals(VString(haxe.macro.MacroStringTools.toDotPath(pack, "Foo"))), "dot path");
			final field = vm.eval(strings("toFieldExpr", [parts, Tree.local(2)]), env);
			final ref = haxe.macro.MacroStringTools.toFieldExpr(pack, pos);
			check(ref == null ? field == VNull : haxe.macro.ExprTools.toString(decodeExpr(field)) == haxe.macro.ExprTools.toString(ref), "field path");
		}
		for (pair in [
			{s: "$x", out: '"" + x'},
			{s: "${x+1}", out: '"" + x + 1'},
			{s: "$$", out: '"$"'}
		]) {
			final result = vm.eval(strings("formatString", [Tree.str(pair.s), Tree.local(2)]), env);
			check(haxe.macro.ExprTools.toString(decodeExpr(result)) == pair.out, "interpolation " + pair.s);
		}
	}

	static function binary() {
		final vm = new MacroTypedExprInterp();
		final env = new MacroInterpEnv();
		final input = Tree.str("é🚀");
		final bytes = Tree.local(1);
		final value = vm.eval(Tree.builtin("haxe.io.Bytes", "ofString", [input]));
		env.bind(1, value);
		function method(name:String, args:Array<TypedExpr>)
			return Tree.method(bytes, name, args);
		final digest = "5db4d7b036b83313f6bf71b894e20df431c6641a66b76a9a34f09025568468d2";
		check(vm.eval(Tree.get(bytes, "length"), env).match(VInt(6)), "UTF-8 byte length");
		check(vm.eval(method("toHex", []), env).match(VString("c3a9f09f9a80")), "UTF-8 octets");
		check(vm.eval(Tree.builtin("haxe.crypto.Sha256", "encode", [input])).equals(VString(digest)), "UTF-8 SHA-256");
		final hashed = Tree.builtin("haxe.crypto.Sha256", "make", [bytes]);
		check(vm.eval(Tree.method(hashed, "toHex", []), env).equals(VString(digest)), "SHA-256 bytes");
		check(vm.eval(method("getString", [Tree.num(2), Tree.num(4)]), env).match(VString("🚀")), "byte range");
		final prefix = Tree.builtin("haxe.io.Bytes", "ofHex", [Tree.str("c3a9")]);
		final sub = method("sub", [Tree.num(0), Tree.num(2)]);
		check(vm.eval(Tree.method(sub, "compare", [prefix]), env).match(VInt(0)), "sub and compare");
		final smaller = Tree.builtin("haxe.io.Bytes", "ofHex", [Tree.str("01")]);
		check(vm.eval(method("compare", [smaller]), env).match(VInt(1)), "compare returns the eval ordering sign");
		final buffer = Tree.local(2);
		env.bind(2, vm.eval(Tree.builtin("haxe.io.Bytes", "alloc", [Tree.num(6)])));
		vm.eval(Tree.method(buffer, "blit", [Tree.num(0), bytes, Tree.num(0), Tree.num(6)]), env);
		final copy = hxhxmacrointerp.MacroInterpSnapshot.snapshotValue(value);
		vm.eval(method("set", [Tree.num(0), Tree.num(42)]), env);
		check(vm.eval(method("get", [Tree.num(0)]), env).match(VInt(42)), "set byte");
		for (v in [copy, vm.eval(buffer, env)]) {
			env.bind(3, v);
			check(vm.eval(Tree.method(Tree.local(3), "toString", []), env).match(VString("é🚀")), "independent byte storage");
		}
	}

	static function regex() {
		final vm = new MacroTypedExprInterp();
		final env = new MacroInterpEnv();
		final rx = Tree.local(1);
		final s = Tree.str("ab12cd34");
		final pattern = Tree.node(TNew(Tree.cls("EReg"), [], [Tree.str("([0-9]+)"), Tree.str("g")]));
		final value = vm.eval(pattern);
		env.bind(1, value);
		function call(name:String, args:Array<TypedExpr>)
			return Tree.method(rx, name, args);
		check(vm.eval(call("match", [s]), env).match(VBool(true)), "regexp match");
		final copy = hxhxmacrointerp.MacroInterpSnapshot.snapshotValue(value);
		env.bind(2, copy);
		check(vm.eval(Tree.method(Tree.local(2), "matchSub", [s, Tree.num(4), Tree.num(4)]), env).match(VBool(true)), "matchSub");
		check(vm.eval(Tree.method(Tree.local(2), "matched", [Tree.num(1)]), env).match(VString("34")), "snapshot capture");
		check(vm.eval(call("matched", [Tree.num(1)]), env).match(VString("12")), "isolated capture");
		check(vm.eval(call("matchedLeft", []), env).match(VString("ab")) && vm.eval(call("matchedRight", []), env).match(VString("cd34")),
			"matched boundaries");
		for (key in ["pos", "len"])
			check(vm.eval(Tree.get(call("matchedPos", []), key), env).match(VInt(2)), "matched " + key);
		check(vm.eval(call("split", [s]), env).match(VArray([VString("ab"), VString("cd"), VString("")])), "split");
		check(vm.eval(call("replace", [s, Tree.str("<$1>")]), env).match(VString("ab<12>cd<34>")), "replace");
		final cb = Tree.fn([4], Tree.node(TBinop(OpAdd, Tree.str("#"), Tree.method(Tree.local(4), "matched", [Tree.num(0)]))));
		final mapped = call("map", [s, cb]);
		check(vm.eval(mapped, env).match(VString("ab#12cd#34")), "regexp map closure");
		limited(() -> new MacroTypedExprInterp(null, 100, 1).eval(mapped, env));
		limited(() -> new MacroTypedExprInterp(null, 16).eval(mapped, env));
	}

	public static function run() {
		compiledQuotes();
		authoredStdlib();
		M14MacroTypedExprInterpParityTest.run();
		differential();
		reify();
		typed();
		syntaxTools();
		binary();
		regex();
		standard();
		trace("M14 reification, typed tools and stdlib passed");
	}
	#end
}
