#if !macro
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroInterpEnv;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpExprCodec;
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.limited;
import M14MacroTypedExprInterpBridgeTest.rejects;

/** Exercise the syntax boundary on both eval and Node with authored Haxe trees. */
@:access(M14MacroTypedExprInterpObjectsTest)
class M14MacroTypedExprInterpSyntaxTest {
	static function tools(name:String, args:Array<haxe.macro.Type.TypedExpr>)
		return Tree.builtin("haxe.macro.ExprTools", name, args);

	static function traversalCases() {
		final pos = {file: "walk", min: 1, max: 4};
		final id:Expr = {expr: EConst(CIdent("show")), pos: pos};
		final arg:Expr = {expr: EConst(CInt("8")), pos: pos};
		final call:Expr = {expr: ECall(id, [arg]), pos: pos};
		final env = new MacroInterpEnv();
		final input = encodeExpr(call);
		env.bind(1, input);
		final seen = env.bind(2, VString(""));
		final append = Tree.node(TBinop(OpAssignOp(OpAdd), Tree.local(2), tools("toString", [Tree.local(3)])));
		final program = new hxhxmacrointerp.MacroInterpProgram();
		final visitor = Tree.cls("Visitor");
		visitor.get().fields.get().push(Tree.field("replace", Tree.fn([3], Tree.get(Tree.node(TConst(TThis)), "replacement"))));
		final cls = program.registerClass(visitor.get());
		final replacement = encodeExpr({expr: EConst(CString("new")), pos: pos});
		final receiver = instanceValue(cls, ["replacement" => replacement]);
		env.bind(4, cls.bind(receiver, "replace"));
		final vm = new MacroTypedExprInterp(program);
		final iter = tools("iter", [Tree.local(1), Tree.fn([3], append)]);
		vm.eval(iter, env);
		check(seen.value.match(VString("show8")), "iter order");
		final mapped = vm.eval(tools("map", [Tree.local(1), Tree.local(4)]), env);
		check(decodeExpr(mapped).expr.match(ECall({expr: EConst(CString("new"))}, [{expr: EConst(CString("new"))}])), "bound map callback");
		final change = Tree.node(TBinop(OpAssign, Tree.get(Tree.local(3), "pos"), Tree.local(5)));
		env.bind(5, VPosition({file: "changed", min: 10, max: 12}));
		vm.eval(tools("iter", [Tree.local(1), Tree.fn([3], change)]), env);
		check(decodeExpr(input).expr.match(ECall({pos: {file: "changed"}}, [{pos: {min: 10}}])), "iter reference identity");
		final identity = tools("map", [Tree.local(1), Tree.fn([3], Tree.local(3))]);
		check(sameSyntax(decodeExpr(vm.eval(identity, env)), decodeExpr(input)), "closure map");
		limited(() -> new MacroTypedExprInterp(null, 100, 1).eval(identity, env));
		final costly = Tree.block([for (i in 0...32) Tree.num(i)].concat([Tree.local(3)]));
		limited(() -> new MacroTypedExprInterp(null, 20).eval(tools("map", [Tree.local(1), Tree.fn([3], costly)]), env));
		rejects(() -> vm.eval(tools("map", [Tree.local(1), Tree.fn([3], Tree.num(3))]), env));
	}

	/** Construct the expected tree independently of the codec and ExprTools.
		Order is specified for iter. Map must replace each actual child exactly once. */
	static function traversalForms() {
		final pos = {file: "forms", min: 1, max: 2};
		function id(name:String):Expr
			return {expr: EConst(CIdent(name)), pos: pos};
		function forms(a:Expr, b:Expr, c:Expr, d:Expr):Array<{def:ExprDef, order:String}> {
			return [
				{def: EBlock([a, b]), order: "ab"},
				{def: ECall(a, [b, c]), order: "abc"},
				{def: EBinop(OpAdd, a, b), order: "ab"},
				{def: EIf(a, b, c), order: "abc"},
				{def: ESwitch(a, [{values: [b], guard: c, expr: d}], {expr: null, pos: null}), order: "abcd"},
				{def: ESwitch(a, [], b), order: "ab"},
				{def: ESwitch(a, [], null), order: "a"},
				{def: EVars([{name: "x", expr: a}, {name: "y"}]), order: "a"},
				{def: EFunction(FAnonymous, {args: [{name: "arg", value: a}], expr: b}), order: "ab"},
				{def: EFunction(FAnonymous, {args: [{name: "arg", value: a}]}), order: "a"},
				{def: EObjectDecl([{field: "k", expr: a}, {field: "v", expr: b}]), order: "ab"},
				{def: EArrayDecl([a, b]), order: "ab"}
			];
		}
		final vm = new MacroTypedExprInterp();
		final inputs = forms(id("a"), id("b"), id("c"), id("d"));
		final bodyless:Expr = {expr: EFunction(FAnonymous, {args: [], expr: null}), pos: pos};
		final emptyEnv = new MacroInterpEnv();
		emptyEnv.bind(1, encodeExpr(bodyless));
		final unexpected = Tree.fn([2], Tree.node(TThrow(Tree.str("visited absent function body"))));
		vm.eval(tools("iter", [Tree.local(1), unexpected]), emptyEnv);
		final empty = decodeExpr(vm.eval(tools("map", [Tree.local(1), unexpected]), emptyEnv));
		check(empty.expr.match(EFunction(FAnonymous, {args: [], expr: null})), "bodyless function");
		final replacement = id("replaced");
		final outputs = forms(replacement, replacement, replacement, replacement);
		for (i => item in inputs) {
			final original:Expr = {expr: item.def, pos: pos};
			final label = item.def.getName() + " " + item.order;
			final env = new MacroInterpEnv();
			final input = encodeExpr(original);
			check(sameSyntax(original, decodeExpr(input)), "round trip " + label);
			env.bind(1, input);
			final seen = env.bind(2, VString(""));
			final append = Tree.node(TBinop(OpAssignOp(OpAdd), Tree.local(2), tools("toString", [Tree.local(3)])));
			vm.eval(tools("iter", [Tree.local(1), Tree.fn([3], append)]), env);
			check(seen.value.equals(VString(item.order)), "iter " + label);
			seen.value = VString("");
			env.bind(4, encodeExpr(replacement));
			final replace = Tree.fn([3], Tree.block([append, Tree.local(4)]));
			final mapped = vm.eval(tools("map", [Tree.local(1), replace]), env);
			final expected:Expr = {expr: outputs[i].def, pos: pos};
			check(sameSyntax(expected, decodeExpr(mapped)), "map " + label);
			// The linked library may evaluate map arguments in a different order.
			final visited = switch seen.value {
				case VString(s): s.split("");
				default: throw "invalid map traversal";
			}
			visited.sort(Reflect.compare);
			check(visited.join("") == item.order, "map children " + label);
		}
	}

	/** Only this test inspects the heterogeneous fields and enum arguments of
		known, finite Haxe syntax trees. Check each runtime shape before descending
		so a codec that silently drops a field cannot also change the expectation. */
	static function sameSyntax(a:Dynamic, b:Dynamic):Bool {
		return switch [Type.typeof(a), Type.typeof(b)] {
			case [TObject, TObject]:
				final keys = Reflect.fields(a);
				if (keys.length != Reflect.fields(b).length)
					return false;
				for (key in keys)
					if (!Reflect.hasField(b, key) || !sameSyntax(Reflect.field(a, key), Reflect.field(b, key)))
						return false;
				true;
			case [TEnum(x), TEnum(y)]: x == y && Type.enumIndex(a) == Type.enumIndex(b) && sameSyntax(Type.enumParameters(a), Type.enumParameters(b));
			case [TClass(x), TClass(y)] if (x == Array && y == Array):
				if (a.length != b.length)
					return false;
				for (i in 0...a.length)
					if (!sameSyntax(a[i], b[i]))
						return false;
				true;
			default: a == b;
		}
	}

	static function codecCases() {
		final p = {file: "codec", min: 2, max: 7};
		final x:Expr = {expr: EConst(CIdent("x")), pos: p};
		final meta:MetadataEntry = {name: ":sample", params: [x], pos: p};
		final path:TypePath = {
			pack: ["sample"],
			name: "Box",
			sub: "Item",
			params: [TPExpr(x), TPType(TPath({pack: [], name: "Int"}))]
		};
		final t:ComplexType = TOptional(TPath(path));
		final f:Function = {
			args: [
				{
					name: "x",
					type: t,
					opt: false,
					meta: [meta],
					value: x
				}
			],
			ret: t,
			expr: x,
			params: [
				{
					name: "T",
					constraints: [t],
					defaultType: t,
					meta: [meta],
					params: [{name: "U"}]
				}
			]
		};
		final field:Field = {
			name: "work",
			doc: "doc",
			kind: FFun(f),
			meta: [meta],
			access: [APublic, AInline],
			pos: p
		};
		final decoded = decodeField(encodeField(field));
		check(sameSyntax(field, decoded), "complete function field");
		check(decoded.kind.match(FFun({args: [{name: "x", opt: false, meta: [{name: ":sample"}]}], params: [{name: "T", params: [{name: "U"}]}]}))
			&& decoded.doc == "doc"
			&& decoded.access[1] == AInline,
			"function field");
		final defs:Array<ExprDef> = [
			EConst(CString("it", SingleQuotes)),
			EConst(CInt("1", "i64")),
			EConst(CFloat("2.0", "f32")),
			EConst(CRegexp("x", "i")),
			EArray(x, x),
			EBinop(OpAssignOp(OpAdd), x, x),
			EField(x, "y", Safe),
			EParenthesis(x),
			EObjectDecl([
				{
					field: "a",
					expr: x,
					quotes: Quoted
				}
			]),
			EArrayDecl([x]),
			ECall(x, [x]),
			ENew(path, [x]),
			EUnop(OpNeg, false, x),
			EVars([
				{
					name: "n",
					namePos: p,
					type: t,
					expr: x,
					isStatic: true,
					isFinal: false,
					meta: [meta]
				}
			]),
			EFunction(FNamed("fn", false), f),
			EBlock([x]),
			EFor(x, x),
			EIf(x, x, null),
			EWhile(x, x, false),
			ESwitch(x, [{values: [x], guard: x, expr: x}], null),
			ETry(x, [{name: "e", type: t, expr: x}]),
			EReturn(),
			EBreak,
			EContinue,
			EUntyped(x),
			EThrow(x),
			ECast(x, null),
			EDisplay(x, DKPattern(true)),
			ETernary(x, x, x),
			ECheckType(x, t),
			EMeta(meta, x),
			EIs(x, t)
		];
		for (def in defs) {
			final original:Expr = {expr: def, pos: p};
			check(sameSyntax(original, decodeExpr(encodeExpr(original))), def.getName());
		}
		final types:Array<ComplexType> = [
			TNamed("n", t),
			TIntersection([t, t]),
			TAnonymous([field]),
			TExtend([path], [field]),
			TFunction([TParent(t)], t)
		];
		for (ct in types) {
			final original:Field = {name: "item", pos: p, kind: FProp("get", "never", ct, x)};
			check(sameSyntax(original, decodeField(encodeField(original))), ct.getName());
		}
		var chain = x;
		for (_ in 1...130)
			chain = {expr: EBinop(OpAdd, chain, x), pos: p};
		check(sameSyntax(chain, decodeExpr(encodeExpr(chain))), "130-term expression");
		var nested = x;
		for (_ in 1...512)
			nested = {expr: EParenthesis(nested), pos: p};
		final full = encodeExpr(nested);
		var inner = decodeExpr(full);
		for (_ in 1...512)
			inner = switch inner.expr {
				case EParenthesis(child): child;
				default: throw "missing nested expression";
			}
		check(sameSyntax(x, inner), "512-level expression");
		final deepField:Field = {name: "deep", kind: FVar(null, nested), pos: p};
		final host = new hxhxmacrointerp.MacroInterpMemoryHost({buildFields: [encodeField(deepField)]});
		check(decodeField(host.getBuildFields()[0]).kind.match(FVar(null, {expr: EParenthesis(_)})), "deep field snapshot");
		rejects(() -> encodeExpr({expr: EParenthesis(nested), pos: p}));
		final wrapper = enumInstance("haxe.macro.ExprDef", "EParenthesis", EParenthesis(x).getIndex(), [full]);
		rejects(() -> decodeExpr(objectValue(["expr" => wrapper, "pos" => encodePosition(p)])));
		final pos = encodePosition(p);
		rejects(() -> encodeExpr({expr: null, pos: null}));
		rejects(() -> decodeExpr(objectValue(["expr" => VNull, "pos" => VNull])));
		for (bad in [
			enumInstance("wrong", "EBreak", EBreak.getIndex(), []),      enumInstance("haxe.macro.ExprDef", "EBreak", 0, []),
			   enumInstance("haxe.macro.ExprDef", "EConst", 0, []), enumInstance("haxe.macro.ExprDef", "EConst", 0, [VInt(1)])
		])
			rejects(() -> decodeExpr(objectValue(["expr" => bad, "pos" => pos])));
		rejects(() -> decodeExpr(objectValue(["pos" => pos])));
		rejects(() -> decodeField(objectValue(["name" => VString("bad"), "pos" => pos])));
		rejects(() -> decodeExpr(objectValue(["expr" => VNull, "pos" => pos, "unknown" => VInt(5)])));
		final children:Array<MacroInterpValue> = [];
		final block = enumInstance("haxe.macro.ExprDef", "EBlock", EBlock([]).getIndex(), [arrayValue(children)]);
		final cycle = objectValue(["expr" => block, "pos" => pos]);
		children.push(cycle);
		rejects(() -> decodeExpr(cycle));
		final expressions:Array<Expr> = [];
		final recursive:Expr = {expr: EBlock(expressions), pos: p};
		expressions.push(recursive);
		rejects(() -> encodeExpr(recursive));
	}

	public static function run() {
		traversalCases();
		traversalForms();
		codecCases();
	}
}
#end
