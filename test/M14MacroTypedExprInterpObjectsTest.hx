import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpProgram;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroInterpStepLimitError;
import hxhxmacrointerp.MacroInterpUnsupportedError;
import hxhxmacrointerp.MacroTypedExprInterp;
#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
#end

private class Seed {
	public static var total = start();

	static function start()
		return 4;

	public var amount = 2;

	public function new(n:Int)
		amount += n;

	public function score()
		return amount;

	public function toString()
		return "seed-" + amount;

	public function later()
		return () -> ++amount;
}

private class Stem extends Seed {
	public var factor = 3;

	public function new(n:Int)
		super(n + 1);

	public override function score()
		return factor * super.score();
}

private class Leaf extends Stem {
	public function new(n:Int)
		super(n);

	public override function score()
		return 7 + super.score();
}

private class EarlyWrite extends Seed {
	public static var seq = 0;

	static function tick()
		return seq++;

	public var first = tick();
	public var offset = 4;
	public var second = tick();
	public var seen:Int;

	public function new() {
		amount = 9;
		seen = offset;
		super(1);
	}
}

private class Cursor {
	var i = 0;

	public function new() {}

	public function hasNext()
		return i < 6;

	public function next()
		return i++;
}

private class Orchard {
	public function new() {}

	public function iterator()
		return new Cursor();
}

private enum Fruit {
	Pear;
	Plum(n:Int);
}

private class ObjectCases {
	public static function fieldOrder() {
		EarlyWrite.seq = 0;
		var item = new EarlyWrite();
		return item.first + ":" + item.second + "/" + item.seen + "/" + item.amount;
	}

	public static function dispatch() {
		var a:Seed = new Leaf(2);
		var b = new Leaf(2);
		var bound = a.score;
		var inc = a.later();
		if (bound != bound || bound == a.score || bound == b.score)
			return "identity";
		Seed.total += inc();
		return [bound(), b.score(), inc(), Seed.total, a.amount].join("/") + Std.string(a);
	}

	public static function iteration() {
		var calls = [];
		for (v in new Cursor()) {
			if (v == 1)
				continue;
			if (v == 4)
				break;
			calls.push(() -> v);
		}
		return calls.map(f -> f()).join(",");
	}

	public static function types() {
		var a:Seed = new Leaf(3);
		var b = cast(a, Stem);
		var result = Type.getClassName(Type.getSuperClass(Type.getClass(b)));
		if (Std.isOfType(a, Seed) && Std.downcast(a, Leaf) != null && Std.downcast(new Seed(1), Leaf) == null)
			result += "/ok";
		try {
			var other = cast(a, String);
			result += other;
		} catch (s:String) {
			result += "/caught";
		}
		return result;
	}

	public static function enums() {
		var f = Fruit.Plum(3);
		var e = Type.getEnum(cast(f, Fruit));
		return Type.getEnumName(e) + Type.enumConstructor(f) + Type.enumIndex(f) + Type.enumParameters(f).join(",") + Type.enumEq(f, Plum(3))
			+ Type.enumEq(f, Pear) + Std.isOfType(f, Fruit);
	}

	public static function standard() {
		var s = "  0x1f";
		var n = cast(3, Int);
		var f = cast(n, Float);
		var b = cast(true, Bool);
		if (n != f || !b)
			return "bad conversion";
		return Std.string(Std.parseInt(s)) + ":" + Std.parseInt("  -17xyz") + ":" + Std.parseInt("no") + ":" + Std.int(-1.8) + ":"
			+ Std.parseFloat(" 2.75x") + Std.isOfType(1, Float) + Std.isOfType("a", String) + Std.isOfType([1], Array) + Std.isOfType(true, Bool)
			+ Std.isOfType(3, Int);
	}

	public static function strings() {
		var s = " a.b ";
		return StringTools.trim(s) + StringTools.ltrim(s) + StringTools.rtrim(s) + StringTools.replace(s, ".", "!") + StringTools.hex(31, 4)
			+ StringTools.contains(s, ".") + StringTools.startsWith(s, " a") + StringTools.endsWith(s, "b ") + StringTools.isSpace(s, 0)
			+ StringTools.fastCodeAt(s, 1);
	}

	public static function iterators() {
		var i = 0;
		var it = {hasNext: () -> i < 4, next: () -> i++};
		var total = 0;
		for (k in it)
			total += k;
		return total + "/" + Lambda.count(new Orchard());
	}

	public static function maths() {
		var f = -2.6;
		return [
			Math.abs(f),
			Math.floor(f),
			Math.ceil(f),
			Math.round(f),
			Math.min(f, 1),
			Math.max(f, 2),
			Math.sqrt(9),
			Math.pow(2, 4)
		].join("/")
			+ Math.isNaN(Math.NaN)
			+ Math.isFinite(Math.POSITIVE_INFINITY)
			+ Math.isFinite(Math.NEGATIVE_INFINITY)
			+ (Math.PI > 3);
	}

	public static function lambdas() {
		var a = Lambda.map([1, 2, 3], n -> n * 2);
		var b = Lambda.filter(a, n -> n > 2);
		return Lambda.concat(b, Lambda.array(a)).join(",") + Lambda.has(b, 2) + Lambda.foreach(b, n -> n > 2) + Lambda.exists(b, n -> n == 6)
			+ Lambda.fold(a, (x, y) -> x + y, 5) + Lambda.count(a, x -> x == 2) + Lambda.count(a);
	}

	public static function buffers() {
		var b = new StringBuf();
		b.add(17);
		b.addChar(65);
		b.addSub("hello", 2);
		b.addSub("world", 1, 2);
		return b.toString() + b.length;
	}

	public static function maps() {
		var a = new haxe.ds.StringMap<Int>();
		a.set("x", 2);
		var b = a.copy();
		a.clear();
		var m = new haxe.ds.IntMap<String>();
		m.set(4, "ok");
		var n = m.copy();
		m.clear();
		return n.get(4) + b.get("x") + b.keys().next() + b.iterator().next() + n.keys().next() + n.iterator().next() + n.toString() + b.toString()
			+ b.remove("x") + n.remove(4) + a.exists("x") + m.exists(4);
	}

	public static function arrays() {
		var a = [2, 3, 2].copy().concat([4]);
		a.unshift(1);
		a.insert(1, 7);
		var s = a.shift() + "/" + a.indexOf(2) + "/" + a.lastIndexOf(2) + "/" + a.contains(4) + "/" + a.remove(7);
		a.reverse();
		s += a.splice(1, 1).join(",");
		a.sort((x, y) -> x - y);
		return s + a.filter(n -> n > 2).map(n -> n * 2).join(",");
	}
}

class M14MacroTypedExprInterpObjectsTest {
	static macro function differential():Expr {
		var program = new MacroInterpProgram();
		var interp = new MacroTypedExprInterp(program);
		var checks:Array<Expr> = [];
		for (c in [
			macro Seed,
			macro Stem,
			macro Leaf,
			macro EarlyWrite,
			macro Cursor,
			macro Orchard,
			macro ObjectCases
		]) {
			switch Context.typeExpr(c).expr {
				case TTypeExpr(TClassDecl(ref)):
					program.registerClass(ref.get());
				default:
					throw "expected class";
			}
		}
		for (name in [
			"dispatch",
			"fieldOrder",
			"iteration",
			"iterators",
			"types",
			"enums",
			"standard",
			"strings",
			"maths",
			"lambdas",
			"buffers",
			"maps",
			"arrays"
		]) {
			var source = macro ObjectCases.$name();
			var actual = switch interp.eval(Context.typeExpr(source)) {
				case VString(s): s;
				default: throw 'expected string in $name';
			}
			checks.push(macro {
				var expected = $source;
				if (expected != $v{actual})
					throw $v{name} + " expected " + expected + " got " + $v{actual};
			});
		}
		return macro $b{checks};
	}

	#if !macro
	/** Build real typed nodes on the executing host. The JavaScript run has no macro
		context, serialized interpreter results or dependency on compiler internals. */
	static function node(expr:TypedExprDef, ?t:Type):TypedExpr
		return {expr: expr, t: t ?? TDynamic(null), pos: {file: "objects", min: 0, max: 0}};

	static function ref<T>(x:T):Ref<T>
		return {get: () -> x, toString: () -> "fixture"};

	static function field(name:String, ?body:TypedExpr):ClassField {
		return {
			name: name,
			type: TDynamic(null),
			isPublic: true,
			isExtern: false,
			isFinal: false,
			isAbstract: false,
			params: [],
			meta: null,
			kind: body != null && body.expr.match(TFunction(_)) ? FMethod(MethNormal) : FVar(AccNormal, AccNormal),
			expr: () -> body,
			pos: node(TBreak).pos,
			doc: null,
			overloads: ref([])
		};
	}

	static function cls(name:String, ?base:Ref<ClassType>):Ref<ClassType> {
		return ref({
			name: name,
			pack: [],
			module: name,
			pos: node(TBreak).pos,
			isPrivate: false,
			isExtern: false,
			params: [],
			meta: null,
			doc: null,
			exclude: () -> {},
			kind: KNormal,
			isInterface: false,
			isFinal: false,
			isAbstract: false,
			superClass: base == null ? null : {
				t: base,
				params: []
			},
			interfaces: [],
			fields: ref([]),
			statics: ref([]),
			constructor: null,
			init: null,
			overrides: []
		});
	}

	static function variable(id:Int, ?t:Type):TVar
		return {
			id: id,
			name: 'v$id',
			t: t ?? TDynamic(null),
			capture: true,
			extra: null,
			meta: null,
			isStatic: false
		};

	static function local(id:Int)
		return node(TLocal(variable(id)));

	static function num(i:Int)
		return node(TConst(TInt(i)));

	static function str(s:String)
		return node(TConst(TString(s)));

	static function call(f:TypedExpr, args:Array<TypedExpr>)
		return node(TCall(f, args));

	static function get(x:TypedExpr, name:String)
		return node(TField(x, FDynamic(name)));

	static function method(x:TypedExpr, name:String, args:Array<TypedExpr>)
		return call(get(x, name), args);

	static function staticField(c:Ref<ClassType>, name:String)
		return node(TField(node(TTypeExpr(TClassDecl(c))), FStatic(c, ref(field(name)))));

	static function builtin(c:String, name:String, args:Array<TypedExpr>)
		return call(staticField(cls(c), name), args);

	static function fn(ids:Array<Int>, expr:TypedExpr)
		return node(TFunction({
			args: [for (i in ids) {v: variable(i), value: null}],
			t: expr.t,
			expr: node(TReturn(expr))
		}));

	static function let(id:Int, expr:TypedExpr)
		return node(TVar(variable(id), expr));

	static function array(xs:Array<Int>)
		return node(TArrayDecl(xs.map(num)));

	static function block(body:Array<TypedExpr>)
		return node(TBlock(body));

	final program = new MacroInterpProgram();
	final vm:MacroTypedExprInterp;

	function new() {
		vm = new MacroTypedExprInterp(program);
	}

	function check(label:String, expr:TypedExpr, expected:MacroInterpValue) {
		final actual = vm.eval(expr);
		if (actual == null || !actual.equals(expected))
			throw '$label expected $expected got $actual';
	}

	function throwingInitializer() {
		final owner = cls("Throwing");
		owner.get().statics.get().push(field("first", num(1)));
		owner.get().statics.get().push(field("value", node(TThrow(str("stop")))));
		final registered = program.registerClass(owner.get());
		final error = variable(1, TInst(cls("String"), []));
		final read = node(TTry(staticField(owner, "value"), [{v: error, expr: local(1)}]));
		check("caught initializer retries", node(TBinop(OpAdd, read, read)), VString("stopstop"));
		if (registered.statics.exists("first"))
			throw "partially initialized static survived a throw";
	}

	function limitedInitializer() {
		final owner = cls("Limited");
		final value = staticField(owner, "value");
		owner.get().statics.get().push(field("first", num(5)));
		owner.get().statics.get().push(field("value", node(TBinop(OpAdd, staticField(owner, "first"), num(1)))));
		final registered = program.registerClass(owner.get());
		try {
			new MacroTypedExprInterp(program, 3).eval(value);
			throw "missing initializer step limit";
		} catch (_:MacroInterpStepLimitError) {}
		if (registered.statics.exists("first"))
			throw "partially initialized static survived the step limit";
		check("retry after step limit", value, VInt(6));
	}

	function unsupportedInitializer() {
		final owner = cls("NeedsDependency"), dependency = cls("Dependency");
		owner.get().statics.get().push(field("value", num(3)));
		owner.get().statics.get().push(field("__init__", fn([], node(TNew(dependency, [], [])))));
		final registered = program.registerClass(owner.get());
		final value = staticField(owner, "value");
		try {
			vm.eval(value);
			throw "missing initializer error";
		} catch (_:MacroInterpUnsupportedError) {}
		if (registered.statics.exists("value") || registered.statics.exists("__init__"))
			throw "failed __init__ retained static slots";
		program.registerClass(dependency.get());
		check("retry after registering dependency", value, VInt(3));
	}

	function cyclicRollbackInitializer() {
		final cycleA = cls("CycleA"), cycleB = cls("CycleB");
		final bVal = staticField(cycleB, "b");
		final aVal = staticField(cycleA, "c");
		cycleA.get().statics.get().push(field("a", bVal));
		cycleA.get().statics.get().push(field("c", num(5)));
		cycleB.get().statics.get().push(field("b", aVal));
		final regA = program.registerClass(cycleA.get());
		final regB = program.registerClass(cycleB.get());
		try {
			new MacroTypedExprInterp(program, 3).eval(aVal);
			throw "missing cyclic step limit";
		} catch (_:MacroInterpStepLimitError) {}
		if (regA.statics.exists("a") || regB.statics.exists("b"))
			throw "cyclic failure left static slots populated";
		check("cyclic rollback recovers peer", bVal, VInt(5));

		final missingBody = cls("MissingStaticBody");
		missingBody.get().statics.get().push({
			name: "f",
			type: TDynamic(null),
			isPublic: true,
			isExtern: false,
			isFinal: false,
			isAbstract: false,
			params: [],
			meta: null,
			kind: FMethod(MethNormal),
			expr: () -> null,
			pos: node(TBreak).pos,
			doc: null,
			overloads: ref([])
		});
		program.registerClass(missingBody.get());
		final method = staticField(missingBody, "f");
		if (!vm.eval(method).match(VNative(_, _)))
			throw "missing method should be a deferred callable";
		try {
			vm.eval(call(method, []));
			throw "missing static body was accepted";
		} catch (e:MacroInterpUnsupportedError) {
			if (e.message != "Missing body for MissingStaticBody.f")
				throw e;
		}
	}

	function classCases() {
		final a = cls("A"), b = cls("B", a), c = cls("C", b);
		final self = node(TConst(TThis)), parent = node(TConst(TSuper));
		final score = staticField(a, "score");
		a.get().statics.get().push(field("before", score));
		a.get().statics.get().push(field("score", num(5)));
		a.get().init = node(TUnop(OpIncrement, false, score));
		b.get().statics.get().push(field("__init__", fn([], node(TUnop(OpIncrement, false, score)))));
		a.get().fields.get().push(field("n", num(1)));
		a.get().constructor = ref(field("new", fn([5], node(TBinop(OpAssignOp(OpAdd), get(self, "n"), local(5))))));
		a.get().fields.get().push(field("amount", fn([], get(self, "n"))));
		b.get().constructor = ref(field("new", fn([], block([node(TBinop(OpAssign, get(self, "n"), num(9))), call(parent, [num(2)])]))));
		b.get().fields.get().push(field("amount", fn([], node(TBinop(OpMult, method(parent, "amount", []), num(4))))));
		c.get().fields.get().push(field("amount", fn([], node(TBinop(OpAdd, method(parent, "amount", []), num(7))))));
		program.registerClass(c.get());
		if (program.find("A").statics.exists("score"))
			throw "eager initializer";
		check("static init", score, VInt(6));
		check("recursive read before assignment", staticField(a, "before"), VNull);
		check("once", node(TUnop(OpIncrement, false, score)), VInt(7));
		check("stored", score, VInt(7));

		final fresh = node(TNew(c, [], []));
		final bound = node(TField(local(1), FClosure(null, ref(field("amount")))));
		check("inherited constructor and bound super", block([let(1, fresh), let(2, bound), call(local(2), [])]), VInt(19));
		check("method identity", block([let(1, fresh), let(2, bound), node(TBinop(OpEq, local(2), local(2)))]), VBool(true));
		check("separate closures", block([let(1, fresh), node(TBinop(OpEq, bound, bound))]), VBool(false));
		check("checked base", method(node(TCast(fresh, TClassDecl(a))), "amount", []), VInt(19));
		check("failed conversion", node(TTry(node(TCast(str("x"), TClassDecl(c))), [{v: variable(1), expr: local(1)}])), VString("Class cast error"));
		check("subclass initializer ran once", score, VInt(8));
		check("type value", builtin("Std", "isOfType", [fresh, node(TTypeExpr(TClassDecl(b)))]), VBool(true));
		final actualClass = builtin("Type", "getClass", [fresh]);
		check("concrete class", actualClass, VClass("C"));
		check("direct superclass", builtin("Type", "getSuperClass", [actualClass]), VClass("B"));
		final ordered = cls("OrderedInits");
		final tick = staticField(ordered, "n");
		ordered.get().statics.get().push(field("n", num(0)));
		ordered.get().fields.get().push(field("first", node(TUnop(OpIncrement, true, tick))));
		ordered.get().fields.get().push(field("second", node(TUnop(OpIncrement, true, tick))));
		program.registerClass(ordered.get());
		check("reverse field init order", block([
			let(1, node(TNew(ordered, [], []))),
			node(TBinop(OpAdd, node(TBinop(OpMult, get(local(1), "first"), num(10))), get(local(1), "second")))
		]), VInt(10));
		check("root superclass", builtin("Type", "getSuperClass", [node(TTypeExpr(TClassDecl(a)))]), VNull);
		final missing = cls("Missing", a);
		try {
			vm.eval(builtin("Type", "getSuperClass", [node(TTypeExpr(TClassDecl(missing)))]));
			throw "unregistered class was treated as a root";
		} catch (e:MacroInterpUnsupportedError) {
			if (e.message != "Type.getSuperClass requires a registered class: Missing")
				throw e;
		}
	}

	function enumCases() {
		final fruit:Ref<EnumType> = ref({
			name: "Fruit",
			pack: [],
			module: "Fruit",
			pos: node(TBreak).pos,
			isPrivate: false,
			isExtern: false,
			params: [],
			meta: null,
			doc: null,
			exclude: () -> {},
			constructs: new Map<String, EnumField>(),
			names: ["Pear", "Plum"]
		});
		final result = TEnum(fruit, []);
		function constructor(index:Int, type:Type) {
			final name = fruit.get().names[index];
			final ctor:EnumField = {
				name: name,
				index: index,
				type: type,
				pos: node(TBreak).pos,
				meta: null,
				doc: null,
				params: []
			};
			fruit.get().constructs.set(name, ctor);
			return node(TField(node(TTypeExpr(TEnumDecl(fruit))), FEnum(fruit, ctor)));
		}
		final pear = constructor(0, result);
		final plum = constructor(1, TFun([{name: "n", opt: false, t: TDynamic(null)}], result));
		final value = call(plum, [num(8)]);
		check("enum index", builtin("Type", "enumIndex", [value]), VInt(1));
		check("enum constructor", builtin("Type", "enumConstructor", [value]), VString("Plum"));
		check("enum parameters", method(builtin("Type", "enumParameters", [value]), "join", [str(",")]), VString("8"));
		check("equal payload", builtin("Type", "enumEq", [value, call(plum, [num(8)])]), VBool(true));
		check("different payload", builtin("Type", "enumEq", [value, call(plum, [num(9)])]), VBool(false));
		check("different constructor", builtin("Type", "enumEq", [value, pear]), VBool(false));
	}

	function iteratorCases() {
		final cursor = node(TObjectDecl([
			{name: "hasNext", expr: fn([], node(TBinop(OpLt, local(1), num(6))))},
			{name: "next", expr: fn([], node(TUnop(OpIncrement, true, local(1))))}
		]));
		final orchard = cls("Orchard");
		orchard.get().fields.get().push(field("items", array([3, 1, 2, 4, 5])));
		orchard.get().fields.get().push(field("iterator", fn([], method(get(node(TConst(TThis)), "items"), "iterator", []))));
		program.registerClass(orchard.get());
		function collect(source:TypedExpr) {
			final body = block([
				node(TIf(node(TBinop(OpEq, local(2), num(1))), node(TContinue), null)),
				node(TIf(node(TBinop(OpEq, local(2), num(4))), node(TBreak), null)),
				method(local(3), "push", [local(2)])
			]);
			return block([
				let(1, num(0)),
				let(3, array([])),
				node(TFor(variable(2), source, body)),
				method(local(3), "join", [str(",")])
			]);
		}
		check("object iterator", collect(cursor), VString("0,2,3"));
		check("instance iterator", collect(node(TNew(orchard, [], []))), VString("3,2"));
		check("empty array", method(method(array([]), "iterator", []), "next", []), VNull);
	}

	function runtime() {
		throwingInitializer();
		limitedInitializer();
		unsupportedInitializer();
		cyclicRollbackInitializer();
		classCases();
		enumCases();
		iteratorCases();
		final nums = array([4, 2, 3]);
		final capture = method(local(1), "push", [fn([], local(2))]);
		final loop = node(TFor(variable(2), nums, capture));
		function readAt(i:Int)
			return call(node(TArray(local(1), num(i))), []);
		check("loop cells", block([let(1, array([])), loop, node(TBinop(OpSub, readAt(0), readAt(1)))]), VInt(2));
		final inc = fn([1], node(TBinop(OpAdd, local(1), num(1))));
		final cmp = fn([1, 2], node(TBinop(OpSub, local(1), local(2))));
		check("map", method(builtin("Lambda", "map", [nums, inc]), "join", [str(",")]), VString("5,3,4"));
		check("sort", block([
			let(3, nums),
			method(local(3), "sort", [cmp]),
			method(local(3), "join", [str("")])
		]), VString("234"));
		check("filter", method(method(nums, "filter", [fn([1], node(TBinop(OpGt, local(1), num(2))))]), "join", [str("")]), VString("43"));
		check("insert and slice", block([
			let(1, nums),
			method(local(1), "insert", [num(1), num(9)]),
			method(method(local(1), "slice", [num(1), num(3)]), "join", [str(",")])
		]), VString("9,2"));
		check("splice removes and returns", block([
			let(1, nums),
			let(2, method(local(1), "splice", [num(1), num(2)])),
			method(method(local(2), "concat", [local(1)]), "join", [str(",")])
		]), VString("2,3,4"));
		check("hex", builtin("Std", "parseInt", [str("  -0xF")]), VInt(-15));
		check("negative bound", method(nums, "lastIndexOf", [num(4), num(-5)]), VInt(0));
		check("resize null fill", block([
			let(1, nums),
			method(local(1), "resize", [num(2)]),
			method(local(1), "resize", [num(4)]),
			method(local(1), "join", [str("/")])
		]), VString("4/2/null/null"));
		final text = str("abcabc");
		check("reverse search", method(text, "lastIndexOf", [str("bc"), num(3)]), VInt(1));
		check("reverse negative", method(text, "lastIndexOf", [str("a"), num(-1)]), VInt(-1));
		check("relative forward", method(text, "indexOf", [str("a"), num(-5)]), VInt(3));
		check("relative length", method(text, "substr", [num(1), num(-1)]), VString("bcab"));
		check("code point", method(builtin("String", "fromCharCode", [num(128640)]), "charCodeAt", [num(0)]), VInt(128640));
		check("code point length", get(str("a🚀b"), "length"), VInt(3));
		check("simple uppercase", method(str("ßıÉé"), "toUpperCase", []), VString("ßIÉÉ"));
		check("simple lowercase", method(str("ÄÉé"), "toLowerCase", []), VString("äéé"));
		check("code point search", method(str("a🚀b"), "indexOf", [str("b")]), VInt(2));
		check("code point slice", method(str("a🚀b"), "substring", [num(1), num(2)]), VString("🚀"));
		check("split characters", method(method(str("a🚀b"), "split", [str("")]), "join", [str("/")]), VString("a/🚀/b"));
		final file = str("lib/Entry.hx");
		function path(name:String, args:Array<TypedExpr>)
			return builtin("haxe.io.Path", name, args);
		for (sample in [
			{name: "directory", expected: "lib"},
			{name: "withoutDirectory", expected: "Entry.hx"},
			{name: "withoutExtension", expected: "lib/Entry"},
			{name: "extension", expected: "hx"},
			{name: "addTrailingSlash", expected: "lib/Entry.hx/"}
		])
			check(sample.name, path(sample.name, [file]), VString(sample.expected));
		check("extension replace", path("withExtension", [file, str("js")]), VString("lib/Entry.js"));
		for (name in ["removeTrailingSlash", "removeTrailingSlashes"])
			check(name, path(name, [str("lib///")]), VString("lib"));
		check("absolute path", path("isAbsolute", [str("C:\\lib\\Entry.hx")]), VBool(true));
		check("normalize path", path("normalize", [str("./lib/../src/Entry.hx")]), VString("src/Entry.hx"));
		check("join paths", path("join", [node(TArrayDecl([str("src"), file]))]), VString("src/lib/Entry.hx"));
		check("malformed float", builtin("Math", "isNaN", [builtin("Std", "parseFloat", [str("1e")])]), VBool(true));
		check("float prefix", builtin("Std", "parseFloat", [str(" -1.5e+2px")]), VFloat(-150));
		check("decimal overflow", builtin("Std", "parseInt", [str("2147483648")]), VNull);
		check("high bits", builtin("Std", "parseInt", [str(" 0xffffffff")]), VInt(-1));
		check("invalid", builtin("Std", "parseInt", [str("0x?")]), VNull);
		check("wrap", builtin("Std", "int", [node(TConst(TFloat("4294967297.9")))]), VInt(1));
		check("trim", builtin("StringTools", "trim", [str(" abc ")]), VString("abc"));
		check("padded hex", builtin("StringTools", "hex", [num(31), num(4)]), VString("001F"));
		check("replace all", builtin("StringTools", "replace", [str("a.b.c"), str("."), str("-")]), VString("a-b-c"));
		check("pi", builtin("Std", "string", [staticField(cls("Math"), "PI")]), VString("3.14159265358979312"));
		check("division", builtin("Std", "string", [node(TBinop(OpDiv, num(1), num(3)))]), VString("0.333333333333333315"));
		check("exponent", builtin("Std", "string", [node(TConst(TFloat("0.00001")))]), VString("1e-05"));
		check("sqrt", builtin("Math", "sqrt", [num(16)]), VFloat(4));
		final fraction = node(TConst(TFloat("-2.6")));
		check("floor", builtin("Math", "floor", [fraction]), VInt(-3));
		check("ceil", builtin("Math", "ceil", [fraction]), VInt(-2));
		check("round", builtin("Math", "round", [fraction]), VInt(-3));
		check("min", builtin("Math", "min", [fraction, num(1)]), VFloat(-2.6));
		check("max", builtin("Math", "max", [fraction, num(1)]), VFloat(1));
		check("pow", builtin("Math", "pow", [num(2), num(4)]), VFloat(16));
		for (end in [[], [node(TConst(TNull))]]) {
			final sub = method(local(1), "addSub", [str("word"), num(1)].concat(end));
			check("addSub", block([
				let(1, node(TNew(cls("StringBuf"), [], []))),
				sub,
				method(local(1), "toString", [])
			]), VString("ord"));
			check("lastIndexOf", method(nums, "lastIndexOf", [num(3)].concat(end)), VInt(2));
			check("count", builtin("Lambda", "count", [nums].concat(end)), VInt(3));
		}
		for (name in ["StringMap", "IntMap"]) {
			final key = name == "IntMap" ? num(-4) : str("id");
			final map = node(TNew(cls("haxe.ds." + name), [], []));
			check(name + " exhausted keys", block([
				let(1, map),
				method(local(1), "set", [key, num(23)]),
				let(2, method(local(1), "keys", [])),
				method(local(2), "next", []),
				method(local(2), "next", [])
			]), VNull);
			check(name, block([
				let(1, map),
				method(local(1), "set", [key, num(23)]),
				let(2, method(local(1), "copy", [])),
				method(local(1), "clear", []),
				method(local(2), "get", [key])
			]), VInt(23));
		}

		final env = new hxhxmacrointerp.MacroInterpEnv();
		final identity = objectValue(["n" => VInt(1)]);
		final tag = enumInstance("Token", "Id", 0, [VInt(1)]);
		for (name in ["ObjectMap", "EnumValueMap"]) {
			final objectKeys = name == "ObjectMap";
			env.bind(5, objectKeys ? identity : tag);
			env.bind(6, objectKeys ? objectValue(["n" => VInt(1)]) : enumInstance("Token", "Id", 0, [VInt(1)]));
			final result = vm.eval(block([
				let(1, node(TNew(cls("haxe.ds." + name), [], []))),
				method(local(1), "set", [local(5), str("stored")]),
				let(2, method(local(1), "copy", [])),
				method(local(1), "clear", []),
				method(local(2), "get", [local(6)])
			]), env);
			if (!result.equals(objectKeys ? VNull : VString("stored")))
				throw "wrong key equality for " + name;
		}
		env.bind(7, arrayValue([for (i in 0...100) VInt(100 - i)]));
		function limit(expr:TypedExpr, steps:Int, depth = 64) {
			try {
				new MacroTypedExprInterp(program, steps, depth).eval(expr, env);
				throw "missing budget check";
			} catch (_:MacroInterpStepLimitError) {}
		}
		limit(builtin("Lambda", "count", [local(7)]), 20);
		limit(builtin("Std", "string", [local(7)]), 20);
		limit(method(local(7), "sort", [cmp]), 120);
		limit(method(nums, "sort", [cmp]), 100, 1);
		limit(method(nums, "resize", [num(0x7fffffff)]), 100);
		limit(method(str("abcdefghijklmnop"), "split", [str("")]), 10);
		limit(method(nums, "map", [inc]), 100, 1);
		limit(node(TFor(variable(1), local(7), block([]))), 130);
	}

	static function main() {
		new M14MacroTypedExprInterpObjectsTest().runtime();
		#if eval
		differential();
		trace("M14 objects differential passed");
		M14MacroTypedExprInterpTest.runNode("M14MacroTypedExprInterpObjectsTest");
		#elseif js
		trace("M14 objects Node runtime passed");
		#end
	}
	#end
}
