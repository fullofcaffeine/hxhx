import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpEnv;
import hxhxmacrointerp.MacroInterpTypedExprCodec;
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.rejects;

/** Exercise the portable printer with mutable typed nodes on both runtimes.
	The compiler-side comparisons in ReifyTest use the original typed trees. */
@:access(M14MacroTypedExprInterpObjectsTest)
@:access(M14MacroTypedExprInterpBridgeTest)
class M14MacroTypedExprInterpPrinterTest {
	public static function run() {
		final vm = new MacroTypedExprInterp();
		function print(value:MacroInterpValue, pretty = false):String {
			final env = new MacroInterpEnv();
			env.bind(1, value);
			final call = Tree.builtin("haxe.macro.TypedExprTools", "toString", [Tree.local(1), Tree.node(TConst(TBool(pretty)))]);
			return switch vm.eval(call, env) {
				case VString(s): s;
				default: throw "expected text";
			}
		}
		function show(e:TypedExpr, pretty = false)
			return print(encodeTypedExpr(e), pretty);
		function named(name:String):Ref<ClassType> {
			final cls = Tree.cls(name);
			return {get: cls.get, toString: () -> name};
		}
		final int = TInst(named("Int"), []);
		function unary(t:Type)
			return TFun([{name: "", opt: false, t: t}], int);
		function literal(t:Type):TypedExpr
			return {expr: TConst(TNull), pos: Tree.num(1).pos, t: t};
		check(show(literal(unary(unary(int)))) == "[Const:(Int -> Int) -> Int] null", "nested function type");
		final fn = unary(int);
		for (part in [TMono(Tree.ref(fn)), TLazy(() -> fn), TLazy(() -> TMono(Tree.ref(fn)))]) {
			final nested = TFun([{name: "", opt: false, t: part}], part);
			check(show(literal(nested)) == "[Const:(Int -> Int) -> (Int -> Int)] null", "resolved function type");
		}
		final a = Tree.field("x");
		a.type = int;
		a.meta = {
			has: key -> key == ":optional",
			extract: _ -> [],
			get: () -> [],
			add: (_, _, _) -> {},
			remove: _ -> {}
		};
		function anon(fields:Array<ClassField>)
			return literal(TAnonymous(Tree.ref({fields: fields, status: AClosed})));
		check(show(anon([a])) == "[Const:{ ?x : Int }] null" && show(anon([])) == "[Const:{ }] null", "anonymous fields");
		final array = named("Array");
		final field = Tree.field("push");
		field.type = TFun([{name: "x", opt: false, t: TInst(named("Array.T"), [])}], int);
		final access = Tree.node(TField(Tree.local(2), FInstance(array, [int], Tree.ref(field))));
		access.t = TFun([{name: "x", opt: false, t: int}], int);
		check(StringTools.endsWith(show(access), "[FInstance:(x : Int) -> Int]\n\t\tArray<Int>\n\t\tpush:(x : Array.T) -> Int"),
			"declared type and applied owner");
		final str = Tree.str("a'b\"c\\d\n\r\t\x00\x08\x0b\x1f");
		final expected = "\"a'b\\\"c\\\\d\\n\\r\\t\\x00\\x08\\x0B\\x1F\"";
		check(show(str, true) == expected && show(str) == "[Const:Dynamic] " + expected, "quoted controls");
		final arg:haxe.macro.Expr = {expr: EConst(CString("a", SingleQuotes)), pos: str.pos};
		final meta = Tree.node(TMeta({name: ":ast", params: [arg], pos: str.pos}, Tree.num(1)));
		check(show(meta, true) == '@:ast("a") 1', "metadata parameter");
		final block = Tree.block([Tree.num(1), Tree.num(2)]);
		final branch = show(Tree.node(TIf(Tree.num(0), block, block)));
		for (tag in ["Then", "Else"])
			check(branch.indexOf("[" + tag + ":Dynamic] [Block:Dynamic]\n\t\t[Const:Dynamic] 1") >= 0, "branch layout " + tag);
		function mono():Type
			return TMono({get: () -> null, toString: () -> "<mono>"});
		final pair = encodeTypedExpr(literal(TInst(named("Pair"), [mono(), mono()])));
		for (_ in 0...2)
			check(print(pair) == "[Const:Pair<Unknown<0>, Unknown<1>>] null", "per-call mono numbering");
		// A mapper can reuse an existing type reference. Its number must be
		// stable even though a second reference also resolves to null.
		switch hxhxmacrointerp.MacroInterpTypedTools.member(pair, "t") {
			case VEnum(_, _, _, [_, VArray(args, _)], _):
				args.push(args[0]);
			default:
				throw "missing type parameters";
		}
		check(print(pair) == "[Const:Pair<Unknown<0>, Unknown<1>, Unknown<0>>] null", "shared mono reference");
		var sum = Tree.str("x");
		for (_ in 1...100)
			sum = Tree.node(TBinop(OpAdd, sum, Tree.str("x")));
		check(show(sum, true) == [for (_ in 0...100) '"x"'].join(" + ") && show(sum).split("[Const:").length == 101, "deep concatenation");
		final cycle = encodeTypedExpr(Tree.node(TParenthesis(Tree.num(1))));
		switch hxhxmacrointerp.MacroInterpTypedTools.member(cycle, "expr") {
			case VEnum(_, _, _, args, _):
				args[0] = cycle;
			default:
				throw "missing parenthesis";
		}
		rejects(() -> print(cycle));
	}
}
