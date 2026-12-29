import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpEnv;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroTypedExprInterp;
#if macro
import haxe.macro.Context;
import M14MacroTypedExprInterpSessionFixture.project;
#else
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.limited;
import M14MacroTypedExprInterpBridgeTest.rejects;
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpSessionFixture as Fixture;
import hxhxmacrointerp.MacroInterpTypes.catchType;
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

	/** Ask the macro host for eval's fields even when testing a Node VM.
		The JavaScript prototypes and the extern declarations differ from eval. */
	static macro function builtinFields():Expr {
		final cases = [];
		function include<T>(cls:Class<T>) {
			final path = Type.getClassName(cls);
			final instance = Type.getInstanceFields(cls);
			final statics = Type.getClassFields(cls);
			cases.push(macro {path: $v{path}, instance: $v{instance}, statics: $v{statics}});
		}
		include(String);
		include(Array);
		include(Date);
		include(haxe.io.Bytes);
		include(haxe.ds.StringMap);
		return macro [$a{cases}];
	}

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
	/** A nominal superclass link cannot supply fields. Even a child with
		known members must reject an incomplete instance listing. */
	static function missingFields() {
		final excluded = Tree.cls("ExcludedBase");
		excluded.get().fields.get().push(Tree.field("hidden"));
		final child = Tree.cls("Child", excluded);
		final error = Tree.cls("MyError", Tree.cls("haxe.Exception"));
		final program = new hxhxmacrointerp.MacroInterpProgram();
		for (cls in [child, error]) {
			cls.get().fields.get().push(Tree.field("own"));
			cls.get().statics.get().push(Tree.field("count"));
			program.registerClass(cls.get(), owner -> owner.name != "ExcludedBase");
		}
		final vm = new MacroTypedExprInterp(program);
		function fields(name:String, owner:Ref<ClassType>)
			return vm.eval(Tree.builtin("Type", name, [Tree.node(TTypeExpr(TClassDecl(owner)))]));
		for (base in [
			excluded,
			Tree.cls("haxe.Exception"),
			Tree.cls("haxe.ValueException"),
			Tree.cls("haxe.exceptions.PosException"),
			Tree.cls("haxe.exceptions.NotImplementedException")
		]) {
			rejects(() -> fields("getInstanceFields", base));
			rejects(() -> fields("getClassFields", base));
		}
		for (cls in [child, error]) {
			rejects(() -> fields("getInstanceFields", cls));
			check(fields("getClassFields", cls).match(VArray([VString("count")], _)), "statics are local to " + cls.get().name);
		}
	}

	/** Invalid filters never reach stock typed trees. Exercise the shapes
		that an independent loader can supply before catch dispatch. */
	static function catchFilters(vm:MacroTypedExprInterp) {
		final enumValue = Fixture.primitive("EnumValue");
		rejects(() -> catchType(enumValue));
		final predicate = Tree.node(TTypeExpr(Fixture.target("EnumValue")));
		check(vm.eval(Tree.builtin("Std", "isOfType", [typed(ExprDef.EBreak), predicate])).match(VBool(true)), "enum value predicate");
		final param = Tree.cls("T");
		param.get().kind = KTypeParameter([]);
		rejects(() -> catchType(TInst(param, [])));
		// A method type parameter can have the same path as a real exception.
		final collision = Tree.cls("Exception");
		collision.get().pack = ["haxe"];
		collision.get().kind = KTypeParameter([]);
		function handle(filter:Type) {
			final handler = {v: Tree.variable(1, filter), expr: Tree.local(1)};
			return vm.eval(Tree.node(TTry(Tree.node(TThrow(Tree.num(23))), [handler])));
		}
		rejects(() -> handle(TInst(collision, [])));
		final specialized = TDynamic(Fixture.stringType());
		rejects(() -> catchType(TInst(Tree.cls("Array"), [specialized])));
		final choice = Fixture.enumDeclaration("Choice", [], "Choice", []);
		rejects(() -> catchType(TEnum(choice, [specialized])));
		check(handle(specialized).match(VInt(23)), "top-level parameterized catch-all");
		final wrapped = Fixture.primitive("Null", [Fixture.primitive("Int")]);
		check(handle(TLazy(() -> TMono(Tree.ref(wrapped)))).match(VInt(23)), "deferred bound catch");
		var cycle:Type = null;
		cycle = TLazy(() -> cycle);
		rejects(() -> catchType(cycle));
	}

	/** Keep lowered calls under test even when an optimizer specializes them away. */
	static function reflection(vm:MacroTypedExprInterp) {
		function cls(name:String)
			return Tree.node(TTypeExpr(TClassDecl(Tree.cls(name))));
		final nil = Tree.node(TConst(TNull));
		final text = Tree.str("ok");
		final string = cls("String");
		final error = cls("haxe.macro.Error");
		for (name in ["getInstanceFields", "getClassFields"]) {
			for (value in [nil, text, Tree.num(1), Tree.node(TObjectDecl([])), Tree.node(TArrayDecl([]))])
				check(vm.eval(Tree.builtin("Type", name, [value])).match(VNull), name + " on a non-class");
			for (row in builtinFields()) {
				final expected = name == "getInstanceFields" ? row.instance : row.statics;
				final actual = vm.eval(Tree.builtin("Type", name, [cls(row.path)]));
				switch actual {
					case VArray(items, _):
						check(items.length == expected.length, name + " count for " + row.path);
						for (i => field in expected)
							check(items[i].equals(VString(field)), name + " for " + row.path + "." + field);
					default:
						throw "missing fields for " + row.path;
				}
			}
		}
		final getParent = Tree.call(Tree.node(TIdent("__define_feature__")), [Tree.str("Type.getSuperClass"), Tree.get(error, "__super__")]);
		check(vm.eval(getParent).match(VClass("haxe.Exception")), "inlined parent");
		check(vm.eval(Tree.builtin("js.Boot", "getClass", [text])).match(VClass("String")), "inlined class");
		for (name in ["js.Boot", "Std"]) {
			final predicate = name == "Std" ? "is" : "__downcastCheck";
			check(vm.eval(Tree.builtin(name, predicate, [text, string])).match(VBool(true)), predicate + " success");
			check(vm.eval(Tree.builtin(name, predicate, [nil, string])).match(VBool(false)), predicate + " null");
			check(vm.eval(Tree.builtin(name, predicate, [text, error])).match(VBool(false)), predicate + " mismatch");
		}
		check(vm.eval(Tree.builtin("Std", "instance", [text, string])).match(VString("ok")), "legacy downcast");
		check(vm.eval(Tree.builtin("Std", "instance", [text, error])).match(VNull), "legacy mismatch");
		check(vm.eval(Tree.builtin("js.Boot", "__cast", [text, string])).match(VString("ok")), "checked string");
		check(vm.eval(Tree.builtin("js.Boot", "__cast", [nil, string])).match(VNull), "checked null");
		final failed = Tree.builtin("js.Boot", "__cast", [text, error]);
		final handler = {v: Tree.variable(1, TInst(Tree.cls("String"), [])), expr: Tree.local(1)};
		check(vm.eval(Tree.node(TTry(failed, [handler]))).match(VString("Class cast error")), "catchable checked failure");
		for (path in [
			"String",
			"Array",
			"StringBuf",
			"EReg",
			"haxe.io.Bytes",
			"haxe.ds.StringMap",
			"haxe.ds.IntMap",
			"haxe.ds.ObjectMap",
			"haxe.ds.BalancedTree",
			"haxe.macro.Printer",
			"haxe.Exception"
		])
			check(vm.eval(Tree.builtin("Type", "getSuperClass", [cls(path)])).match(VNull), "VM root " + path);
		check(vm.eval(Tree.builtin("Type", "getSuperClass", [cls("haxe.ds.EnumValueMap")])).match(VClass("haxe.ds.BalancedTree")), "enum map parent");
		for (path in ["haxe.ValueException", "haxe.macro.Error"])
			check(vm.eval(Tree.builtin("Type", "getSuperClass", [cls(path)])).match(VClass("haxe.Exception")), "exception parent " + path);
		for (value in [nil, text, Tree.num(3), string, Tree.array([]), Tree.node(TObjectDecl([]))])
			check(vm.eval(Tree.builtin("Type", "getEnum", [value])).match(VNull), "non-enum");
	}

	static function rounding(vm:MacroTypedExprInterp) {
		function rounded(f:String)
			return Tree.builtin("Math", "fround", [Tree.node(TConst(TFloat(f)))]);
		for (f in ["-0.5", "-0.25", "-0.0"]) {
			final r = rounded(f);
			final integer = Tree.builtin("Math", "round", [Tree.node(TConst(TFloat(f)))]);
			check(vm.eval(integer).match(VInt(0)), "rounded integer " + f);
			check(vm.eval(Tree.builtin("Std", "string", [r])).match(VString("0")), "rounded text " + f);
			check(vm.eval(Tree.node(TBinop(OpDiv, Tree.num(1), r))).equals(VFloat(Math.POSITIVE_INFINITY)), "positive zero " + f);
		}
		check(vm.eval(typed(Math.round(-1.5))).match(VInt(-1)), "round negative tie");
		check(vm.eval(rounded("-2.5")).match(VFloat(-2)), "fround negative tie");
		for (s in ["4503599627370497.0", "-4503599627370497.0", "4294967297.25"])
			check(vm.eval(rounded(s)).equals(VFloat(Math.ffloor(Std.parseFloat(s)))), "large fround " + s);
		for (name in ["POSITIVE_INFINITY", "NEGATIVE_INFINITY", "NaN"]) {
			final value = Tree.staticField(Tree.cls("Math"), name);
			check(vm.eval(Tree.builtin("Math", "round", [value])).match(VInt(0)), "non-finite round " + name);
			final result = vm.eval(Tree.builtin("Math", "fround", [value]));
			check(switch result {
				case VFloat(f): name == "NaN" ? Math.isNaN(f) : result.equals(vm.eval(value));
				default: false;
			}, "non-finite fround " + name);
		}
	}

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
		for (name in ["lpad", "rpad"]) {
			function pad(padding:String, length:Int)
				return vm.eval(Tree.builtin("StringTools", name, [Tree.str("🚀"), Tree.str(padding), Tree.num(length)]));
			check(pad("", 0x7fffffff).match(VString("🚀")), "empty " + name);
			check(pad("x", 1).match(VString("🚀")) && pad("x", -1).match(VString("🚀")), "short " + name);
			check(pad("x", 3).equals(VString(name == "lpad" ? "xx🚀" : "🚀xx")), "code point " + name);
			check(pad("🌵z", 4).equals(VString(name == "lpad" ? "🌵z🌵z🚀" : "🚀🌵z🌵z")), "whole pattern " + name);
		}
		check(vm.eval(typed(StringTools.isSpace("🚀 ", 1))).match(VBool(true)), "space after non-BMP character");
		for (i in -1...10) {
			final s = Tree.str("\t\n\x0b\x0c\r 🚀 \u00a0");
			final actual = vm.eval(Tree.builtin("StringTools", "isSpace", [s, Tree.num(i)]));
			check(actual.equals(VBool((i >= 0 && i < 6) || i == 7)), "space at " + i);
		}
		check(vm.eval(typed(StringTools.replace("a🚀b", "", "-"))).match(VString("a-🚀-b")), "code point replacement");
		check(vm.eval(typed(StringTools.replace("🚀🚀x🚀", "🚀", "a"))).match(VString("aaxa")), "replace non-BMP matches");
		check(vm.eval(typed(StringTools.replace("", "", "-"))).match(VString("")), "empty input");
	}

	static function exceptions(vm:MacroTypedExprInterp) {
		check(vm.eval(typed(@:privateAccess new haxe.Exception("m", null, "nat").unwrap())).match(VString("nat")), "unwrap native");
		check(vm.eval(typed(@:privateAccess new haxe.ValueException(null, null, "nat").unwrap())).match(VNull), "unwrap null payload");
		// Eval prioritizes a later String handler in this mixed catch. The VM
		// keeps source order for boxed values, as observed on JS.
		check(vm.eval(typed(try throw "x" catch (e:haxe.ValueException) "boxed" catch (s:String) s)).match(VString("boxed")), "value handler first");
		check(vm.eval(typed(try throw 123 catch (e:haxe.ValueException) e.value)).match(VInt(123)), "boxed integer");
		check(vm.eval(typed(try throw ExprDef.EBreak catch (e:haxe.ValueException) e.value)).match(VEnum(_, "EBreak", _, [], _)), "boxed enum");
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
		check(vm.eval(typed(try throw 1 catch (i:Null<Int>) [20, 21][i] << i)).match(VInt(42)), "nullable integer");
		// Eval accepts an integral float as an index, but preserves its tag
		// through the handler. A shift still requires two integer operands.
		check(vm.eval(typed(try {
			try
				throw 1.0
			catch (i:Null<Int>)
				[20, 21][i] << i;
			"unexpected shift";
		} catch (s:String) s)).match(VString("Invalid operation: 21 << 1")), "nullable integral float");
		check(vm.eval(typed({
			final a = [];
			a.resize(cast(2.0, Int));
			a.length;
		})).match(VInt(2)), "checked integer size");
	}

	static function collections(vm:MacroTypedExprInterp) {
		for (name in ["fold", "foldi"]) {
			final fn = Tree.fn(name == "fold" ? [1, 2] : [1, 2, 3], Tree.local(2));
			for (items in [[], [1]])
				check(vm.eval(Tree.builtin("Lambda", name, [Tree.array(items), fn])).match(VNull), "omitted seed " + name);
		}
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
		])).match(VArray([VBool(true), VBool(false)], _)), "folded object key absence");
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
			check(result.match(VArray([VNull], _)), "missing value " + method);
		}
		for (kind in ["IntMap", "StringMap", "ObjectMap", "EnumValueMap"]) {
			final map = Tree.node(TNew(Tree.cls("haxe.ds." + kind), [], []));
			final iface = Tree.node(TTypeExpr(TClassDecl(Tree.cls("haxe.Constraints.IMap"))));
			check(vm.eval(Tree.builtin("Std", "isOfType", [map, iface])).match(VBool(true)), "IMap " + kind);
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
			check(result.match(VNull), "missing map value " + kind);
		}
	}

	static function cyclic(vm:MacroTypedExprInterp) {
		final env = new MacroInterpEnv();
		final args:Array<MacroInterpValue> = [];
		final key = enumInstance("Key", "Node", 0, args);
		args.push(key);
		env.bind(1, key);
		final x = Tree.local(1);
		limited(() -> vm.eval(Tree.builtin("Type", "enumEq", [x, x]), env));
		final items:Array<MacroInterpValue> = [];
		items.push(arrayValue(items));
		args[0] = arrayValue(items);
		limited(() -> vm.eval(Tree.block([
			Tree.let(2, Tree.node(TNew(Tree.cls("haxe.ds.EnumValueMap"), [], []))),
			Tree.method(Tree.local(2), "set", [x, Tree.num(1)]),
			Tree.method(Tree.local(2), "exists", [x])
		]), env));
	}

	public static function run() {
		final vm = new MacroTypedExprInterp();
		missingFields();
		catchFilters(vm);
		reflection(vm);
		rounding(vm);
		strings(vm);
		exceptions(vm);
		collections(vm);
		cyclic(vm);
		trace("M14 macro runtime boundary cases passed");
	}
	#end
}
