import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpEnv;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroTypedExprInterp;
#if macro
import haxe.macro.Context;
import M14MacroTypedExprInterpSessionFixture.project;
#else
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.limited;
import M14MacroTypedExprInterpObjectsTest as Tree;
#end

enum ArrayKey {
	Rows(items:Array<Array<Int>>);
}

/** Replay each target's own typed expressions in the standalone VM, including JS inlining. */
@:access(M14MacroTypedExprInterpObjectsTest)
@:access(M14MacroTypedExprInterpBridgeTest)
class M14MacroTypedExprInterpBoundaryTest {
	static macro function typed(e:Expr):Expr
		return project(Context.typeExpr(e));

	/** Macros execute on eval even when the VM under test runs in Node.
		This keeps the oracle in code points on both hosts. */
	static macro function searchCases():Expr {
		final cases = [];
		for (pair in [
			["aaab", "aab"],
			["$$${x}", "$${"],
			["😀aaab", "aab"],
			["😀a😀a", "😀a"],
			["aaaa", "aa"],
			["abc", ""],
			["", ""]
		]) {
			final s = pair[0], n = pair[1];
			for (i in [null, -20, -3, -1, 0, 1, 2, s.length, s.length + 2]) {
				final forward = i == null ? s.indexOf(n) : s.indexOf(n, i);
				final reverse = i == null ? s.lastIndexOf(n) : s.lastIndexOf(n, i);
				cases.push(macro {
					s: $v{s},
					n: $v{n},
					start: $v{i},
					forward: $v{forward},
					reverse: $v{reverse}
				});
			}
		}
		return macro [$a{cases}];
	}

	#if !macro
	static function strings(vm:MacroTypedExprInterp) {
		for (c in searchCases()) {
			final args = [Tree.str(c.n)];
			if (c.start != null)
				args.push(Tree.num(c.start));
			for (name in ["indexOf", "lastIndexOf"]) {
				final expected = name == "indexOf" ? c.forward : c.reverse;
				final result = vm.eval(Tree.method(Tree.str(c.s), name, args));
				check(result.equals(VInt(expected)), '${c.s}.$name(${c.n}, ${c.start}) expected $expected got $result');
			}
		}
		check(vm.eval(typed(haxe.io.Path.join([null, "src", "", "Main.hx"]))).match(VString("src/Main.hx")), "skip empty path segments");
		check(vm.eval(typed("hello".toString())).match(VString("hello")), "string toString");
		check(vm.eval(typed([1, 2, 3].toString())).match(VString("[1,2,3]")), "array toString");
	}

	static function exceptions(vm:MacroTypedExprInterp) {
		// Eval prioritizes a later String handler in this mixed catch. The VM
		// keeps source order for boxed values, as observed on JS.
		check(vm.eval(typed(try throw "x" catch (e:haxe.ValueException) "boxed" catch (s:String) s)).match(VString("boxed")), "value handler first");
		check(vm.eval(typed(try throw 123 catch (e:haxe.ValueException) e.value)).match(VInt(123)), "boxed integer");
		check(vm.eval(typed(try throw ExprDef.EBreak catch (e:haxe.ValueException) e.value)).match(VEnum(_, "EBreak", _, [])), "boxed enum");
		check(vm.eval(typed(try throw new haxe.Exception("ex") catch (e:haxe.ValueException) false catch (e:haxe.Exception) true)).match(VBool(true)),
			"ordinary exception");
		check(vm.eval(typed({
			final e = @:privateAccess haxe.Exception.caught("caught");
			final n = @:privateAccess haxe.Exception.thrown(e);
			e.native == "caught"
			&& n == "caught";
		})).match(VBool(true)), "caught native");
		check(vm.eval(typed(try {
			try
				throw 42
			catch (e:haxe.Exception)
				throw e;
		} catch (d:Dynamic) d)).match(VInt(42)), "raw rethrow into catch-all");
		check(vm.eval(typed({
			final e = new haxe.Exception(null);
			final other = new haxe.Exception("outer", e, "native");
			final wrapped = new haxe.ValueException("payload");
			e.message == null
			&& e.native == e
			&& other.previous == e
			&& other.native == "native"
			&& wrapped.native == wrapped;
		})).match(VBool(true)), "constructor native identity");
		check(vm.eval(typed(try throw new haxe.Exception("msg", null, "native") catch (e:haxe.Exception) e.message)).match(VString("msg")),
			"direct exception construction");
		check(vm.eval(typed({
			final e = new haxe.ValueException("payload", null, "external");
			final n = @:privateAccess haxe.Exception.thrown(e);
			e.native == "external"
			&& e.value == "payload"
			&& n == "external";
		})).match(VBool(true)), "explicit native wrapper");
		check(vm.eval(typed(try throw 65.0 catch (i:Int) String.fromCharCode(i))).match(VString("A")), "integral catch");
		check(vm.eval(typed(try throw "text" catch (s:Null<String>) s)).match(VString("text")), "nullable string");
		check(vm.eval(typed(try throw 1.0 catch (i:Null<Int>) [20, 21][i] << i)).match(VInt(42)), "nullable integer");
		check(vm.eval(typed({
			final a = [];
			a.resize(cast(2.0, Int));
			a.length;
		})).match(VInt(2)), "checked integer size");
	}

	static function collections(vm:MacroTypedExprInterp) {
		check(vm.eval(typed({
			final a = [1, 2, 3, 4];
			a.sort((x, y) -> {
				a.resize(0);
				return -1;
			});
			a.join(",");
		})).match(VString("4,3,2,1")), "sort after resize");
		check(vm.eval(typed({
			final a = [3, 1, 2];
			a.sort((x, y) -> {
				a.pop();
				return x - y;
			});
			a.join(",");
		})).match(VString("1,2,3")), "sort after pop");
		check(vm.eval(typed({
			final key = {x: 1};
			final m = new haxe.ds.ObjectMap<{x:Int}, Int>();
			m.set(key, 5);
			final before = m.exists(key);
			m.clear();
			before
			&& !m.exists(key)
			&& m.get(key) == null;
		})).match(VBool(true)), "object map clear");
		// The JS typer can fold !(entry != null) into entry == null.
		final owner = Tree.cls("haxe.ds.ObjectMap");
		final table = Tree.node(TField(Tree.local(1), FInstance(owner, [], Tree.ref(Tree.field("h")))));
		final keys = Tree.node(TField(table, FAnon(Tree.ref(Tree.field("__keys__")))));
		final entry = Tree.node(TArray(keys, Tree.get(Tree.local(2), "__id__")));
		final absent = Tree.node(TBinop(OpEq, entry, Tree.node(TConst(TNull))));
		check(vm.eval(Tree.block([
			Tree.let(1, Tree.node(TNew(owner, [], []))),
			Tree.let(2, Tree.node(TObjectDecl([]))),
			Tree.let(3, absent),
			Tree.method(Tree.local(1), "set", [Tree.local(2), Tree.num(5)]),
			Tree.node(TArrayDecl([Tree.local(3), absent]))
		])).match(VArray([VBool(true), VBool(false)])), "folded object key absence");
		check(vm.eval(typed({
			final exprs = new haxe.ds.EnumValueMap<ExprDef, Int>();
			exprs.set(EBlock([]), 5);
			final rows = new haxe.ds.EnumValueMap<ArrayKey, Int>();
			rows.set(Rows([[1, 2], []]), 7);
			exprs.get(EBlock([])) == 5
			&& rows.get(Rows([[1, 2], []])) == 7
			&& !rows.exists(Rows([[2, 1], []]));
		})).match(VBool(true)), "array enum keys");
		check(vm.eval(typed(Type.enumEq(ExprDef.EBlock([]), ExprDef.EBlock([])))).match(VBool(false)), "enumEq retains array identity");
		check(vm.eval(typed({
			final strings = new Map<Null<String>, Int>();
			final ints = new Map<Null<Int>, Int>();
			final enums = new Map<EnumValue, Int>();
			strings.set("s", 1);
			ints.set(1, 2);
			enums.set(ExprDef.EBlock([]), 3);
			strings["s"] + ints[1] + enums[ExprDef.EBlock([])];
		})).match(VInt(6)), "nullable and erased enum keys");
		for (method in ["push", "unshift", "insert"]) {
			final args = method == "insert" ? [Tree.num(0)] : [];
			final result = vm.eval(Tree.block([
				Tree.let(1, Tree.array([])),
				Tree.method(Tree.local(1), method, args),
				Tree.local(1)
			]));
			check(result.match(VArray([VNull])), "missing value " + method);
		}
		for (kind in ["IntMap", "StringMap", "ObjectMap", "EnumValueMap"]) {
			final key = switch kind {
				case "IntMap": Tree.num(1);
				case "StringMap": Tree.str("x");
				case "ObjectMap": Tree.node(TObjectDecl([]));
				default: typed(ExprDef.EBreak);
			}
			final m = Tree.local(1), k = Tree.local(2);
			final result = vm.eval(Tree.block([
				Tree.let(1, Tree.node(TNew(Tree.cls("haxe.ds." + kind), [], []))),
				Tree.let(2, key),
				Tree.method(m, "set", [k, Tree.num(1)]),
				Tree.method(m, "set", [k]),
				Tree.method(m, "get", [k])
			]));
			check(result == VNull, "missing map value " + kind);
		}
	}

	static function cyclic(vm:MacroTypedExprInterp) {
		final env = new MacroInterpEnv();
		final args:Array<MacroInterpValue> = [];
		final key = VEnum("Key", "Node", 0, args);
		args.push(key);
		env.bind(1, key);
		final x = Tree.local(1);
		limited(() -> vm.eval(Tree.builtin("Type", "enumEq", [x, x]), env));
		final items:Array<MacroInterpValue> = [];
		items.push(VArray(items));
		args[0] = VArray(items);
		limited(() -> vm.eval(Tree.block([
			Tree.let(2, Tree.node(TNew(Tree.cls("haxe.ds.EnumValueMap"), [], []))),
			Tree.method(Tree.local(2), "set", [x, Tree.num(1)]),
			Tree.method(Tree.local(2), "exists", [x])
		]), env));
	}

	public static function run() {
		final vm = new MacroTypedExprInterp();
		strings(vm);
		exceptions(vm);
		collections(vm);
		cyclic(vm);
		trace("M14 macro runtime boundary cases passed");
	}
	#end
}
