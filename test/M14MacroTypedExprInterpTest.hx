import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpEnv;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroInterpStepLimitError;
import hxhxmacrointerp.MacroInterpUnsupportedError;
#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpControl;
import hxhxmacrointerp.MacroInterpProgram;
#elseif eval
import sys.FileSystem;
#end

private enum Parcel {
	Empty;
	Pair(label:String, count:Int);
}

private abstract TextKey(String) from String {}
private abstract NumberKey(Int) from Int {}
private abstract ParcelKey(Parcel) from Parcel to Parcel {}
private abstract ItemKey({id:Int}) from {id:Int} to {id:Int} {}
private abstract Wrapped<T>(T) {}
private abstract PathKey(haxe.io.Path) {}

/** Each case is both an ordinary Haxe function and the source of its own typed interpreter input. */
private class InterpCases {
	public static function valueCatches():String {
		final text = try throw "box" catch (e:haxe.ValueException) e.message;
		final number = try throw 123 catch (e:haxe.ValueException) e.message;
		final tag = try throw Parcel.Empty catch (e:haxe.ValueException) e.message;
		final caught = @:privateAccess haxe.Exception.caught("raw");
		final nativeValue = @:privateAccess haxe.Exception.thrown(caught);
		return [text, number, tag, Std.string(nativeValue)].join("/");
	}

	public static function abstractKeys():String {
		final text = new Map<TextKey, Int>();
		final numbers = new Map<NumberKey, Int>();
		final parcels = new Map<ParcelKey, Int>();
		final items = new Map<ItemKey, Int>();
		final key:ItemKey = {id: 1};
		text.set("k", 1);
		numbers.set(2, 2);
		parcels.set(Parcel.Pair("p", 3), 3);
		items.set(key, 4);
		return [
			text["k"],
			numbers[2],
			parcels[Parcel.Pair("p", 3)],
			items[key],
			items.exists({id: 1}) ? 1 : 0
		].join(",");
	}

	public static function clearMap():String {
		final key = {id: 1};
		final map = new haxe.ds.ObjectMap<{id:Int}, Int>();
		map.set(key, 1);
		map.clear();
		return Std.string(!map.exists(key));
	}

	public static function operators():String {
		var i = 5;
		var n = i++ + ++i * 2;
		n -= --i + i--;
		n %= 7;
		var b = ((~n & 31) ^ 4) | 1;
		return n + "/" + -i + "/" + (b << 2) + "/" + (b >> 1) + "/" + (-b >>> 3) + "/" + (n / 2 + 0.25);
	}

	public static function order():String {
		var i = 0;
		var a = i != 0 && ++i > 0;
		var b = i == 0 || i++ < 1;
		var c = !a && b && ++i >= 1 && i <= 1;
		return (c ? "yes" : "no") + i;
	}

	public static function capture():String {
		var next:Array<(?step:Int) -> Int> = [];
		var total = 0;
		var i = 0;
		while (i < 3) {
			var local = i++;
			next.push(function(step = 2) {
				local += step;
				return total += local;
			});
		}
		return next[0]() + "/" + next[1]() + "/" + next[0]() + "/" + total;
	}

	static function counter(n:Int):() -> Int {
		return function() return ++n;
	}

	public static function escape():String {
		var a = counter(3);
		var b = counter(11);
		var n = 0;
		while (true) {
			if (++n < 3)
				continue;
			break;
		}
		return a() + "/" + b() + "/" + a() + "/" + n;
	}

	public static function loops():String {
		var i = 0;
		var result = "";
		do {
			try {
				if (++i == 2)
					continue;
				if (i == 4)
					break;
				result += i;
			} catch (_) {
				return "caught loop signal";
			}
		} while (i < 6);
		while (i > 0) {
			try {
				if (--i == 2)
					return result + i;
			} catch (_) {
				return "caught return";
			}
		}
		return "miss";
	}

	static function describe(p:Parcel):String {
		return switch p {
			case Empty: "empty";
			case Pair(s, n): s + (n + 1);
		}
	}

	public static function patterns():String {
		var make = Parcel.Pair;
		return describe(Empty) + describe(make("items", 3));
	}

	static function raise(p:Parcel):Void {
		throw p;
	}

	public static function catches():String {
		var result = "";
		try {
			try
				raise(Pair("a", 5))
			catch (s:String)
				result += s;
		} catch (p:Parcel) {
			result += describe(p);
		}
		try
			throw 9
		catch (s:String)
			result += s
		catch (i:Int)
			result += i;
		try
			throw false
		catch (b:Bool)
			result += b;
		try
			throw "word"
		catch (s:String)
			result += s;
		try
			throw [7] // Haxe requires erased type parameters for a catch on the array itself.
		catch (_:Array<Dynamic>)
			result += "!";
		return result;
	}

	public static function uncaught():String {
		try
			throw "outside"
		catch (i:Int)
			return "wrong";
	}

	public static function storage():String {
		var obj = {n: 3, xs: [1, 2]};
		var push = obj.xs.push;
		var size = push(obj.n++);
		var i = 0;
		obj.xs[i++] += ++obj.n;
		var old = obj.xs[i]--;
		var s = obj.xs.slice(0, 2).join(":");
		return size + "/" + i + "/" + old + "/" + --obj.n + "/" + s + "/" + obj.xs.pop() + "/" + obj.xs.length;
	}

	public static function assignment():String {
		var cells = [{x: 2.5}, {x: 3.5}];
		var k = 0;
		cells[k++].x *= 2;
		cells[k] = {x: cells[0].x - 0.5};
		cells[0].x = ++cells[k].x;
		var y:Float;
		y = cells[0].x % 2.0;
		return switch k {
			case 2, 3: "miss";
			default: "x=" + cells[1].x + "/" + y;
		}
	}

	public static function strings():String {
		var s = "Room";
		var x:Null<String> = null;
		return s.charAt(0).toLowerCase() + s.substr(1, 2).toUpperCase() + s.length + s.indexOf("m") + (x == null) + x;
	}

	public static function omitted():String {
		var s = "hello";
		return [1, 2, 3].slice(1).join(",") + "/" + s.substring(2) + "/" + s.substr(2);
	}

	public static function grouped():String {
		var a = 1, b = 2;
		return "sum=" + (a + b);
	}

	public static function signedZero():String {
		var x = 0.0;
		return 1.0 / -x < 0 ? "negative" : "positive";
	}

	public static function wrapping():String {
		var x = 0x7fffffff;
		var y = 0x10000;
		var n = -1;
		return (x + 1) + "/" + (y * y) + "/" + (x * x) + "/" + (n >>> 0) + "/" + (n >>> 1) + "/" + ~0;
	}

	public static function nullAddition():String {
		var x:Null<String> = null;
		return x + 2;
	}

	public static function sparse():String {
		var a:Array<Null<Int>> = [];
		a[2] = 7;
		return a.join(",") + "/" + (a[1] == null) + "/" + (a[9] == null);
	}

	static function factorial(n:Int):Int {
		return n < 2 ? 1 : n * factorial(n - 1);
	}

	static function host(n:Int):Int {
		return n + 7;
	}

	public static function recursive():String {
		return "n=" + host(factorial(6));
	}

	public static function runaway():Void {
		try {
			while (true) {}
		} catch (_) {}
	}

	public static function unsupported():Void {
		try {
			new haxe.io.Path("unsupported");
		} catch (_) {}
	}
}

/** Evaluate real method bodies at macro time and compare against the same calls at run time.
	Keep thrown strings distinct from normal results, even when the text is identical. */
class M14MacroTypedExprInterpTest {
	static macro function differential():Expr {
		var owner = switch Context.typeExpr(macro InterpCases).expr {
			case TTypeExpr(TClassDecl(c)): c.get();
			default: throw "expected class";
		}
		var program = new MacroInterpProgram();
		var interp = new MacroTypedExprInterp(program);
		for (field in owner.statics.get()) {
			var value = field.name == "host" ? VBuiltin("host", args -> switch args {
				case [VInt(n)]: VInt(n + 7);
				default: throw "bad builtin arguments";
			}) : interp.eval(field.expr());
			program.register(owner, field.name, value);
		}
		var checks:Array<Expr> = [];
		var cases = [
			"valueCatches",
			"abstractKeys",
			"clearMap",
			"operators",
			"order",
			"capture",
			"escape",
			"loops",
			"patterns",
			"catches",
			"uncaught",
			"storage",
			"assignment",
			"strings",
			"omitted",
			"grouped",
			"signedZero",
			"recursive"
		];
		// Native JS coerces null to zero and joins array holes as empty strings.
		// Its numeric operators also differ from stock eval for 32-bit overflow.
		if (Context.defined("eval")) {
			cases.push("nullAddition");
			cases.push("sparse");
			cases.push("wrapping");
		}
		for (name in cases) {
			var call = macro InterpCases.$name();
			var typed = Context.typeExpr(call);
			var threw = false;
			var result = try interp.eval(typed) catch (signal:MacroInterpControl) {
				switch signal.kind {
					case ThrowSignal(v):
						threw = true;
						v;
					default: throw signal;
				}
			}
			var actual = switch result {
				case VString(s): s;
				default: throw 'unexpected result in $name';
			}
			checks.push(macro {
				var failed = false;
				var nativeValue = try $call catch (s:String) {
					failed = true;
					s;
				}
				if (failed != $v{threw} || nativeValue != $v{actual})
					throw $v{name} + " expected " + nativeValue + " but interpreter produced " + $v{actual};
			});
		}
		try {
			new MacroTypedExprInterp(program, 32).eval(Context.typeExpr(macro InterpCases.runaway()));
			throw "step limit escaped";
		} catch (e:MacroInterpStepLimitError) {}
		try {
			interp.eval(Context.typeExpr(macro InterpCases.unsupported()));
			throw "unsupported node escaped";
		} catch (e:MacroInterpUnsupportedError) {
			if (e.message.indexOf("TNew") < 0)
				throw e;
		}
		// An unsupported filter must stop dispatch before it binds a raw payload
		// or lets a later String handler silently consume the throw.
		final misrouted = [];
		function rejectCatch(name:String, expr:Expr) {
			try {
				interp.eval(Context.typeExpr(expr));
				misrouted.push(name);
			} catch (e:MacroInterpUnsupportedError) {
				if (e.message.indexOf(name) < 0)
					misrouted.push(name + " -> " + e.message);
			}
		}
		function expect(expr:Expr, expected:MacroInterpValue) {
			final actual = interp.eval(Context.typeExpr(expr));
			if (!actual.equals(expected))
				throw haxe.macro.ExprTools.toString(expr) + ' expected $expected, got $actual';
		}
		expect(macro try throw "x" catch (e:haxe.Exception) e.message, VString("x"));
		expect(macro try throw [7] catch (e) e.message, VString("[7]"));
		expect(macro try throw "x" catch (e:haxe.ValueException) "boxed" catch (s:String) s, VString("boxed"));
		expect(macro try throw 42 catch (e:Dynamic) e, VInt(42));
		// A catch-all keeps the thrown value, including null and explicit exception wrappers.
		for (value in [
			macro "ink",
			macro 17,
			macro 1.25,
			macro false,
			macro null,
			macro {
				n: 9
			},
			macro new StringBuf(),
			macro Parcel.Empty,
			macro new haxe.Exception("note"),
			macro new haxe.ValueException("inside")
		])
			expect(macro {
				final initial = $value;
				try
					throw initial
				catch (e:Any)
					e == initial;
			}, VBool(true));
		expect(macro try throw "sea" catch (s:TextKey) "first" catch (e:Any) "last", VString("first"));
		expect(macro try throw "sea" catch (p:ParcelKey) false catch (e:StringBuf) false catch (e:Any) true, VBool(true));
		expect(macro try throw Parcel.Empty catch (s:TextKey) false catch (p:ParcelKey) true, VBool(true));
		expect(macro try throw - 7 catch (e:UInt) e, VInt(-7));
		expect(macro try throw false catch (n:NumberKey) true catch (e:Wrapped<Bool>) false, VBool(false));
		expect(macro try throw null catch (n:Null<Int>) false catch (e:Any) e == null, VBool(true));
		expect(macro try throw 1.5 catch (n:UInt) false catch (e:Any) true, VBool(true));
		expect(macro try throw 2.0 catch (n:Int) Type.enumConstructor(Type.typeof(n)), VString("TFloat"));
		rejectCatch("haxe.io.Path", macro try throw "x" catch (p:PathKey) "path" catch (e:Any) "miss");
		// Stock typing erases abstracts on a catch variable. Exercise the
		// original declarations too, as supplied by the Stage3 loader.
		final array = switch Context.getType("Array") {
			case TInst(c, _): c;
			default: throw "expected array class";
		}
		final top = Context.getType("Any");
		final arrayFilter = hxhxmacrointerp.MacroInterpTypes.catchType(TInst(array, [top]));
		if (!arrayFilter.match(TInst(_, _)))
			throw "lost erased class filter";
		for (t in [
			Context.getType("Void"),
			TInst(array, [Context.getType("Int")]),
			Context.typeof(macro {key: 1})
		]) {
			try {
				hxhxmacrointerp.MacroInterpTypes.catchType(t);
				throw "invalid catch accepted";
			} catch (_:MacroInterpUnsupportedError) {}
		}
		switch top {
			case TAbstract(a, _):
				try {
					hxhxmacrointerp.MacroInterpTypes.typeValue(TAbstract(a));
					throw "catch erasure escaped into runtime conversions";
				} catch (_:MacroInterpUnsupportedError) {}
			default:
				throw "expected abstract top type";
		}
		expect(macro try throw false catch (s:String) true catch (b:Bool) b, VBool(false));
		expect(macro try throw 3.5 catch (i:Int) 0.0 catch (f:Float) f, VFloat(3.5));
		expect(macro try throw 3 catch (f:Float) f, VInt(3));
		expect(macro {
			final cause = new haxe.Exception("inner");
			final outer = new haxe.Exception("outer", cause);
			try
				throw outer
			catch (e:haxe.Exception) {
				e == outer
			&& e.previous == cause
			&& e.toString() == "outer"
			&& e.details().indexOf("Exception: inner") == 0
			&& e.details().indexOf("Next Exception: outer") > 0;
			}
		}, VBool(true));
		expect(macro {
			final e = @:privateAccess haxe.Exception.caught("caught");
			final nativeValue = @:privateAccess haxe.Exception.thrown(e);
			final boxed = @:privateAccess haxe.Exception.thrown(42);
			nativeValue == "caught"
			&& e.native == nativeValue
			&& e.message == "caught"
			&& e.previous == null
			&& Std.string(boxed) == "42";
		}, VBool(true));
		expect(macro try {
			try
				throw "again"
			catch (e:haxe.Exception)
				throw e;
		} catch (s:String)
			s, VString("again"));
		expect(macro {
			final m = ["a" => 1, "b" => 2];
			final im = [1 => "x"];
			m["a"] + m["b"] + im[1];
		}, VString("3x"));
		expect(macro {final key = {item: 7};
			final objects = new haxe.ds.ObjectMap<{item:Int}, String>();
			objects.set(key, "object");
			final enums = new haxe.ds.EnumValueMap<Parcel, String>();
			enums.set(Pair("a", 1), "enum");
			objects.get(key)
			+ "/"
			+ objects.exists({item: 7})
			+ "/"
			+ enums.get(Pair("a", 1))
			+ "/"
			+ enums.exists(Pair("b", 1));
		}, VString("object/false/enum/false"));
		expect(macro {
			final a = [2, 6, 1];
			a.resize(4);
			a[3] = 3;
			a.remove(6);
			a.sort((x, y) -> x - y);
			final s = "xxzyx";
			a.join(",") + String.fromCharCode(s.charCodeAt(2)) + s.lastIndexOf("x", 2);
		}, VString("1,2,3z1"));
		rejectCatch("haxe.io.Path", macro try throw "x" catch (e:haxe.io.Path) "path" catch (s:String) s);
		if (misrouted.length > 0)
			throw "misrouted unsupported catches " + misrouted.join(", ");
		checks.push(macro trace($v{cases.length} + " differential cases passed"));
		return macro $b{checks};
	}

	#if !macro
	static function node(expr:TypedExprDef):TypedExpr {
		return {expr: expr, pos: {file: "runtime", min: 0, max: 0}, t: TDynamic(null)};
	}

	static function variable(id:Int, ?type:Type):TVar {
		return {
			id: id,
			name: 'v$id',
			t: type ?? TDynamic(null),
			capture: false,
			extra: null,
			meta: null,
			isStatic: false
		};
	}

	static function int(i:Int):TypedExpr {
		return node(TConst(TInt(i)));
	}

	static function method(base:TypedExpr, name:String, args:Array<TypedExpr>):TypedExpr {
		return node(TCall(node(TField(base, FDynamic(name))), args));
	}

	static function closure(body:TypedExpr):TypedExpr {
		return node(TFunction({args: [], t: body.t, expr: body}));
	}

	static function expectLimit(interp:MacroTypedExprInterp, tree:TypedExpr):Void {
		try {
			interp.eval(tree);
			throw "expected interpreter limit";
		} catch (_:MacroInterpStepLimitError) {}
	}

	/** Build trees on the executing host. No compiler context or precomputed interpreter
		results are available here, even when the test is compiled to JavaScript. */
	static function runtime() {
		final interp = new MacroTypedExprInterp();
		final failures = [];
		function check(name:String, tree:TypedExpr, expected:MacroInterpValue, ?env:MacroInterpEnv) {
			try {
				final actual = interp.eval(tree, env);
				if (!actual.equals(expected))
					failures.push('$name expected $expected but got $actual');
			} catch (e:haxe.Exception) {
				failures.push('$name threw ${e.message}');
			}
		}

		final hello = node(TConst(TString("hello")));
		final array = node(TArrayDecl([int(1), int(2), int(3)]));
		final comma = node(TConst(TString(",")));
		for (end in [[], [node(TConst(TNull))]]) {
			final slice = method(array, "slice", [int(1)].concat(end));
			check("slice", method(slice, "join", [comma]), VString("2,3"));
			for (name in ["substring", "substr"])
				check(name, method(hello, name, [int(2)].concat(end)), VString("llo"));
			check("indexOf", method(hello, "indexOf", [node(TConst(TString("l")))].concat(end)), VInt(2));
		}
		check("zero end", method(hello, "substring", [int(2), int(0)]), VString("he"));
		check("zero length", method(hello, "substr", [int(2), int(0)]), VString(""));

		final a = variable(1);
		final b = variable(2);
		final x = node(TLocal(a));
		final y = node(TLocal(b));
		final declarations = node(TBlock([node(TVar(a, int(1))), node(TVar(b, int(2)))]));
		final merged = node(TMeta({name: ":mergeBlock", params: [], pos: declarations.pos}, declarations));
		check("merged locals", node(TBlock([merged, node(TBinop(OpAdd, x, y))])), VInt(3));
		check("ordinary block scope", node(TBlock([node(TVar(a, int(7))), declarations, x])), VInt(7));

		final max = int(0x7fffffff);
		final min = int(0x80000000);
		check("add", node(TBinop(OpAdd, max, int(1))), VInt(0x80000000));
		check("subtract", node(TBinop(OpSub, min, int(1))), VInt(0x7fffffff));
		check("multiply", node(TBinop(OpMult, int(0x10000), int(0x10000))), VInt(0));
		check("multiply low bits", node(TBinop(OpMult, max, max)), VInt(1));
		check("negate minimum", node(TUnop(OpNeg, false, min)), VInt(0x80000000));
		check("increment", node(TBlock([node(TVar(a, max)), node(TUnop(OpIncrement, false, x))])), VInt(0x80000000));
		check("decrement", node(TBlock([node(TVar(a, min)), node(TUnop(OpDecrement, true, x)), x])), VInt(0x7fffffff));
		check("unsigned shift zero", node(TBinop(OpUShr, int(-1), int(0))), VInt(-1));
		check("unsigned shift one", node(TBinop(OpUShr, int(-1), int(1))), VInt(0x7fffffff));
		check("left shift", node(TBinop(OpShl, int(1), int(31))), VInt(0x80000000));
		check("signed shift", node(TBinop(OpShr, min, int(31))), VInt(-1));
		check("and", node(TBinop(OpAnd, min, int(-1))), VInt(0x80000000));
		check("or", node(TBinop(OpOr, min, max)), VInt(-1));
		check("xor", node(TBinop(OpXor, max, int(-1))), VInt(0x80000000));
		check("complement", node(TUnop(OpNegBits, false, int(0))), VInt(-1));
		final zero = node(TVar(a, node(TConst(TFloat("0.0")))));
		final reciprocal = node(TBinop(OpDiv, node(TConst(TFloat("1.0"))), node(TUnop(OpNeg, false, x))));
		check("negative zero", node(TBlock([zero, reciprocal])), VFloat(Math.NEGATIVE_INFINITY));

		final increment = closure(node(TReturn(node(TUnop(OpIncrement, false, x)))));
		final loop = node(TWhile(node(TBinop(OpLt, x, int(3))), node(TCall(y, [])), true));
		check("loop and captured cell", node(TBlock([node(TVar(a, int(0))), node(TVar(b, increment)), loop, x])), VInt(3));
		final sum = node(TBinop(OpAdd, x, int(1)));
		final handler = node(TReturn(node(TCast(sum, null))));
		final guarded = node(TTry(node(TThrow(int(41))), [{v: a, expr: handler}]));
		check("catch and return", node(TCall(closure(guarded), [])), VInt(42));
		final unknown = variable(3, TLazy(() -> TMono({get: () -> null, toString: () -> "unbound"})));
		final filters = [{v: unknown, expr: int(0)}, {v: a, expr: x}];
		try {
			interp.eval(node(TTry(node(TThrow(int(41))), filters)));
			throw "unknown filter fell through to the next handler";
		} catch (_:MacroInterpUnsupportedError) {}
		check("body return", node(TBlock([node(TReturn(int(7))), int(0)])), VInt(7));
		check("bare return", node(TReturn(null)), VNull);

		final env = new MacroInterpEnv();
		env.bind(a.id, enumInstance("Parcel", "Pair", 1, [VString("items"), VInt(3)]));
		final branch = {values: [int(1)], expr: int(42)};
		check("enum switch", node(TSwitch(node(TEnumIndex(x)), [branch], int(0))), VInt(42), env);

		expectLimit(new MacroTypedExprInterp(null, 32), node(TWhile(node(TConst(TBool(true))), node(TBlock([])), true)));
		final recur = node(TCall(x, []));
		final runaway = node(TBlock([node(TVar(a, closure(node(TReturn(recur))))), recur]));
		expectLimit(interp, runaway);
		// Blocks and handlers add host frames. The interpreter must stop first
		// and the interpreted catch must never intercept the limit.
		final nested = node(TTry(node(TBlock([node(TReturn(recur))])), [{v: b, expr: int(0)}]));
		final guardedRecursion = closure(node(TBlock([nested])));
		expectLimit(interp, node(TBlock([node(TVar(a, guardedRecursion)), recur])));
		final shallow = new MacroTypedExprInterp(null, 1000, 1);
		final answer = node(TCall(closure(node(TReturn(int(42)))), []));
		expectLimit(shallow, node(TCall(closure(answer), [])));
		final throwCall = node(TCall(closure(node(TThrow(int(1)))), []));
		final recover = node(TTry(throwCall, [{v: a, expr: answer}]));
		if (!shallow.eval(node(TBlock([answer, recover, answer]))).match(VInt(42)))
			throw "call depth leaked after a return or throw";
		if (failures.length > 0)
			throw failures.join("\n");
	}

	#if eval
	/** Run the same runtime assertions under Node in the existing CI shard. */
	public static function runNode(mainClass:String) {
		final created = !FileSystem.exists(".tmp");
		final output = '.tmp/m14-macro-interp-${Std.random(0x7fffffff)}.js';
		function clean() {
			if (FileSystem.exists(output))
				FileSystem.deleteFile(output);
			if (created && FileSystem.exists(".tmp") && FileSystem.readDirectory(".tmp").length == 0)
				FileSystem.deleteDirectory(".tmp");
		}
		try {
			if (created)
				FileSystem.createDirectory(".tmp");
			final args = [
				"-cp",
				"test",
				"-cp",
				"packages/hxhx-core/src",
				"-main",
				mainClass,
				"-js",
				output
			];
			if (mainClass == "M14MacroTypedExprInterpTest") {
				args.push("--macro");
				args.push("M14MacroTypedExprInterpCorpusMacros.init()");
				args.push("-D");
				args.push("m14_reified_body=" + M14MacroTypedExprInterpReifyTest.portableSource);
				for (key => source in M14MacroTypedExprInterpSessionFixture.portableSource) {
					args.push("-D");
					args.push(key + "=" + source);
				}
			}
			if (Sys.command("haxe", args) != 0)
				throw "JavaScript compilation failed";
			if (Sys.command("node", [output]) != 0)
				throw "Node evaluator tests failed";
		} catch (e:haxe.Exception) {
			clean();
			throw e;
		}
		clean();
	}
	#end

	static function main() {
		runtime();
		M14MacroTypedExprInterpBridgeTest.run();
		M14MacroTypedExprInterpBridgeStdlibTest.run();
		M14MacroTypedExprInterpTypeApiTest.run();
		M14MacroTypedExprInterpReifyTest.run();
		M14MacroTypedExprInterpSessionTest.run();
		M14MacroTypedExprInterpCorpusTest.run();
		M14MacroTypedExprInterpCompilerCorpusTest.run();
		M14MacroTypedExprInterpApisTest.run();
		M14MacroTypedExprInterpBoundaryTest.run();
		differential();
		#if eval
		trace("M14 eval runtime passed");
		runNode("M14MacroTypedExprInterpTest");
		#elseif js
		trace("M14 Node runtime passed");
		#end
	}
	#end
}
