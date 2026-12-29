import haxe.crypto.Base64;
import haxe.ds.*;
import haxe.io.Bytes;
import haxe.Rest;
import haxe.Serializer;
import haxe.Unserializer;
import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpLoader;
import hxhxmacrointerp.MacroInterpSession;
import hxhxmacrointerp.MacroInterpSnapshot;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpProgram;
import hxhxmacrointerp.MacroInterpAccess;
import hxhxmacrointerp.MacroInterpSerializer;
import hxhxmacrointerp.MacroInterpUnserializer;
#if macro
import haxe.macro.Context;
#else
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.rejects;
import M14MacroTypedExprInterpBridgeTest.limited;
#end

private enum Marker {
	Stop;
	Row(a:Array<Int>);
}

private class RecordBase {
	public var inherited:Int;

	public function new() {}
}

private class Record extends RecordBase {
	public var count:Int;
	public var unset:String;
	public var computed(get, never):Int;
	public var virtual(get, set):Int;
	@:isVar public var backed(get, set):Int = 17;

	public static var size(get, never):Int;
	@:isVar public static inline var constant:Int = 9;

	function get_computed()
		return count;

	function get_virtual()
		return count;

	function set_virtual(v:Int)
		return count = v;

	function get_backed()
		return backed;

	function set_backed(v:Int)
		return backed = v;

	static function get_size()
		return constant;

	public function read():Int
		return count;

	public function new(count:Int) {
		super();
		this.count = count;
	}
}

/** Each case supplies both the executable typed input and the independent native result. */
private class BridgeCases {
	/** Run the stock eval probe and replay its typed calls and answers on both hosts. */
	public static function ordering():String {
		final row = new Record(7);
		final other = new Record(7);
		final ref = {code: 2};
		final copy = {code: 2};
		final tag = Marker.Row([2]);
		return [
			Reflect.compare(-8, 12),
			Reflect.compare(7.5, 7.25),
			Reflect.compare(2.0, 2),
			Reflect.compare(-0.0, 0.0),
			Reflect.compare(Math.NaN, Math.NaN),
			Reflect.compare(0.0, Math.NaN),
			Reflect.compare(Math.POSITIVE_INFINITY, Math.NEGATIVE_INFINITY),
			Reflect.compare("\u{10000}", "\ue0ff"),
			Reflect.compare(false, true),
			Reflect.compare(null, null),
			Reflect.compare(null, ref),
			Reflect.compare(ref, null),
			Reflect.compare(tag, Marker.Stop),
			Reflect.compare(tag, Marker.Row([2])),
			Reflect.compare(tag, tag),
			Reflect.compare(ref, copy),
			Reflect.compare(ref, ref),
			Reflect.compare(row, other),
			Reflect.compare(row.read, row.read),
			Reflect.compare(row.read, other.read),
			Reflect.compare(Reflect.compare, Reflect.compare)
		].join("|");
	}

	public static function binary():String {
		final b = Bytes.ofHex("fbffffee");
		final err = try Base64.decode("!!").toHex() catch (e:String) e;
		return [
			Base64.encode(b),
			Base64.encode(b, false),
			Base64.urlEncode(b),
			Base64.urlEncode(b, true),
			Base64.decode(Base64.encode(b)).toHex(),
			Base64.urlDecode(Base64.urlEncode(b)).toHex(),
			Base64.urlDecode("-___7g==", true).toHex(),
			Base64.decode("+///7g", false).toHex(),
			err
		].join("|");
	}

	public static function vectors():String {
		final a = new Vector<Int>(4);
		final b = Vector.fromArrayCopy([1, 2, 3]);
		Vector.blit(b, 0, a, 1, 3);
		final alias = Vector.fromData(a.toData());
		alias[0] = 9;
		final c = a.copy();
		Vector.blit(a, 0, a, 1, 3);
		var total = 0;
		final d = c.map(x -> {
			total += x;
			return total;
		});
		var sum = 0;
		for (x in a)
			sum += x;
		return [
			a.join("-"),
			c.toArray().join("/"),
			d.join(","),
			Std.string(sum),
			Std.string(a.length),
			Std.string(a),
			Type.getClassName(Type.getClass(a)),
			Std.string(Type.resolveClass("haxe.ds.Vector") == null),
			Std.string(Type.resolveClass("eval.Vector") == null)
		].join("|");
	}

	public static function vectorBounds():String {
		final a = new Vector<Int>(2);
		a.set(0, 7);
		final empty = Std.string(a.get(-1) == null);
		final negative = try {
			a.set(-1, 9);
			Std.string(a.get(-1));
		} catch (e:String)
			e;
		return empty + "/" + negative + "/" + a.length + "/" + a.get(0);
	}

	public static function portable():String {
		final a:Array<Int> = [];
		final message = try {
			a[-1] = 1;
			"not thrown";
		} catch (e:String)
			e;
		final stack = new GenericStack<Int>();
		stack.add(1);
		return [
			Serializer.run(1.0),
			Serializer.run(0.0),
			Serializer.run(0),
			Serializer.run(1),
			Serializer.run("!~*? é"),
			Serializer.run({a: 1, b: 2, c: 3}),
			Std.string(new Unserializer("")),
			Std.string(stack.head),
			message,
			Std.string(Type.resolveClass("haxe.ds.Vector")),
			Std.string(Type.resolveClass("eval.Vector"))
		].join("|");
	}

	public static function pairs():String {
		final strings = new StringMap<Int>();
		final ints = new IntMap<Int>();
		final objects = new ObjectMap<{id:Int}, Int>();
		final enums = new EnumValueMap<Marker, Int>();
		strings.set("a", 1);
		ints.set(2, 3);
		objects.set({id: 4}, 5);
		enums.set(Stop, 6);
		final result = [];
		for (k => v in strings)
			result.push(k + v);
		for (k => v in ints)
			result.push(k + ":" + v);
		for (k => v in objects)
			result.push(k.id + ":" + v);
		for (k => v in enums)
			result.push(Std.string(k) + ":" + v);
		result.push(Type.getClassName(Type.getSuperClass(EnumValueMap)));
		result.push(Std.string(Std.isOfType(enums, BalancedTree)));
		final map:haxe.Constraints.IMap<Marker, Int> = enums;
		result.push(Std.string(Std.downcast(map, BalancedTree) == enums));
		return result.join("|");
	}

	public static function stacks():String {
		final s = new GenericStack<Int>();
		s.add(7);
		s.add(2);
		s.add(7);
		final top = s.head;
		final a = [for (v in s) v];
		final changed = s.remove(2);
		return [
			s.toString(),
			Std.string(changed),
			Std.string(s.remove(5)),
			Std.string(top.next.elt),
			Std.string(s.first()),
			Std.string(s.pop()),
			Std.string(s),
			Std.string(s.isEmpty()),
			a.join("-"),
			Type.getClassName(Type.getClass(top))
		].join("|");
	}

	public static function trees():String {
		final m = new BalancedTree<Int, String>();
		for (i in [4, 6, -1, 0, 2, 7, 1, 3])
			m.set(i, "v" + i);
		m.set(0, "z");
		final c = m.copy();
		final removed = m.remove(4);
		final pairs = [for (k => v in m) k + ":" + v];
		final keys = [for (k in m.keys()) k];
		final values = [for (v in m) v];
		final out = [
			m.toString(),
			Std.string(c),
			Std.string(m.exists(4)),
			Std.string(removed),
			m.get(0),
			pairs.join(","),
			keys.join(","),
			values.join(","),
			Std.string(Std.isOfType(m, haxe.Constraints.IMap))
		];
		m.clear();
		out.push(Std.string(m));
		return out.join("|");
	}

	public static function wires():String {
		final l = new List<String>();
		l.add("hi");
		l.add("hi");
		final m = new ObjectMap<{x:Int}, String>();
		m.set({x: 1}, "a");
		final strings = new StringMap<String>();
		strings.set("hi", "hi");
		strings.set("x", "y");
		final ints = new IntMap<String>();
		ints.set(4, "x");
		ints.set(-1, "z");
		final obj = {b: "b", a: 1};
		final rec = new Record(42);
		final values = [
			Serializer.run(null),
			Serializer.run(true),
			Serializer.run(false),
			Serializer.run(0),
			Serializer.run(-3),
			Serializer.run(-0.75),
			Serializer.run(1.0),
			Serializer.run(Math.NaN),
			Serializer.run(Math.POSITIVE_INFINITY),
			Serializer.run(Math.NEGATIVE_INFINITY),
			Serializer.run(["!~*? é", "!~*? é"]),
			Serializer.run([null, 1, null, null, null, 0, null]),
			Serializer.run(l),
			Serializer.run(Bytes.ofHex("fbffffee")),
			Serializer.run(obj),
			Serializer.run(strings),
			Serializer.run(ints),
			Serializer.run(m),
			Serializer.run(Row([1, 3])),
			Serializer.run(Record),
			Serializer.run(Marker),
			Serializer.run(rec)
		];
		final out = [];
		for (wire in values) {
			out.push(wire);
			out.push(Serializer.run(Unserializer.run(wire)));
		}
		final s = new Serializer();
		s.useCache = true;
		s.useEnumIndex = true;
		final arr = [7];
		final row = Row(arr);
		s.serialize(row);
		s.serialize(arr);
		s.serialize(row);
		s.serialize(Stop);
		s.serialize(Stop);
		final u = new Unserializer(s.toString());
		final r:Marker = u.unserialize();
		final a:Array<Int> = u.unserialize();
		final again:Marker = u.unserialize();
		a[0] = 5;
		out.push(s.toString());
		out.push(Std.string(r == again));
		out.push(Serializer.run(r));
		out.push(try Std.string(Unserializer.run("xy4:boom")) catch (e:String) e);
		return out.join("|");
	}

	public static function streams():String {
		final enc = new Serializer();
		enc.useCache = true;
		final record = new Record(43);
		final b = Bytes.ofString("abc");
		enc.serialize(record);
		enc.serialize(record);
		enc.serialize(b);
		enc.serialize(b);
		enc.serializeException("stop");
		final u = new Unserializer(enc.toString());
		final x:Record = u.unserialize();
		final y:Record = u.unserialize();
		final first:Bytes = u.unserialize();
		final second:Bytes = u.unserialize();
		final error = try Std.string(u.unserialize()) catch (e:String) e;
		final table = {
			name: "a",
			count: 1,
			foo: 2,
			id: 3,
			age: 4,
			bar: 5,
			data: 6,
			value: 7
		};
		return [
			Std.string(enc),
			Std.string(x == y),
			Std.string(x.count),
			Std.string(first == second),
			error,
			Serializer.run(table),
			Std.string(new Unserializer("n"))
		].join("|");
	}

	public static function identities():String {
		final s = new GenericStack<Int>();
		final u = new Unserializer("n");
		final m = new BalancedTree<String, Int>();
		m.set("y", 2);
		m.set("a", 1);
		final t = try throw "other" catch (e:Serializer) "wrong" catch (e:Unserializer) "wrong" catch (e:String) e;
		final hit = try throw u catch (e:Unserializer) Std.string(m);
		final w = new Serializer();
		final arr = [1, 2];
		// Widen Rest at the call boundary so inference cannot copy it to an Array.
		final rest = Rest.of(arr);
		final more = [
			Std.string(Reflect.compare(arr, (rest : Dynamic)) == 0 && (arr : Dynamic) == (rest : Dynamic)),
			Std.string(Type.getClass((rest : Dynamic)) == Array),
			Std.string(Std.isOfType(s, GenericStack)),
			Std.string(Std.isOfType(m, BalancedTree)),
			Std.string(Std.isOfType(w, Serializer)),
			Type.getClassName(Type.getClass(w)),
			Type.getClassName(Type.getClass(u)),
			Type.getClassName(Type.getClass(m)),
			Type.enumConstructor(Type.typeof(s)),
			Type.enumConstructor(Type.typeof(w)),
			Type.enumConstructor(Type.typeof(u)),
			Std.string(Type.resolveClass("haxe.ds.GenericStack") == GenericStack),
			Std.string(Type.resolveClass("haxe.ds.BalancedTree") == BalancedTree),
			Std.string(Type.resolveClass("haxe.Unserializer") == Unserializer),
			Std.string(Type.getSuperClass(Serializer) == null),
			Std.string(Type.getSuperClass(Unserializer) == null),
			Std.string(Type.getSuperClass(GenericStack) == null)
		];
		return [
			t,
			hit,
			more.join(","),
			Type.getClassName(Type.getClass(s)),
			Std.string(Type.getSuperClass(Type.getClass(m)) == null),
			Std.string(Std.isOfType(u, Unserializer)),
			Std.string(Type.resolveClass("haxe.Serializer") == Serializer),
			Std.string(Type.resolveClass("haxe.crypto.Base64") == Base64),
			Type.enumConstructor(Type.typeof(m))
		].join("|");
	}
}

@:access(hxhxmacrointerp.MacroTypedExprInterp)
@:access(M14MacroTypedExprInterpObjectsTest)
@:access(M14MacroTypedExprInterpSessionFixture)
class M14MacroTypedExprInterpBridgeStdlibTest {
	#if macro
	public static function init() {
		if (!Context.defined("eval"))
			return;
		final loader = new MacroInterpLoader(Context.getModule("M14MacroTypedExprInterpLive"));
		final session = new MacroInterpSession(loader, {makeHost: hxhxmacrointerp.MacroInterpHostAdapter.liveMacroContext});
		session.runInitMacro("M14MacroTypedExprInterpLive", "init", [VClass("haxe.macro.Compiler")]);
	}
	#end

	static macro function live():Expr {
		final loader = new MacroInterpLoader(Context.getModule("M14MacroTypedExprInterpLive"));
		final session = new MacroInterpSession(loader, {makeHost: hxhxmacrointerp.MacroInterpHostAdapter.liveMacroContext});
		final result = session.runExprMacro("M14MacroTypedExprInterpLive", "expand", [VClass("haxe.macro.TypeTools"), VClass("haxe.macro.ComplexTypeTools")]);
		if (Context.definedValue("m14_bridge_live") != "present")
			throw "Interpreted define did not reach the active compiler";
		return result;
	}

	static macro function cases():Expr {
		// Replay the eval typer's program and oracle strings together. Native
		// JavaScript erases vectors and the distinction between 1 and 1.0.
		final key = "m14_bridge_body";
		final replay = Context.definedValue(key);
		if (replay != null) {
			final source = haxe.zip.Uncompress.run(Base64.decode(replay)).toString();
			final expected = Context.definedValue("m14_bridge_results").split(":").map(s -> Base64.decode(s).toString());
			return macro {
				final expected = $v{expected};
				$e{Context.parse(source, Context.currentPos())};
			};
		}
		final types = Context.getModule("M14MacroTypedExprInterpBridgeStdlibTest");
		final bodies = [];
		final names = [];
		final decls = [];
		var path = "";
		for (t in types)
			switch t {
				case TInst(c, _) if (["BridgeCases", "Record", "RecordBase"].contains(c.get().name)):
					final n = hxhxmacrointerp.MacroInterpProgram.typeName(c.get());
					if (c.get().name == "BridgeCases")
						path = n;
					names.push(n);
					bodies.push(M14MacroTypedExprInterpSessionFixture.declaration(c.get()));
					decls.push(macro TInst(Tree.ref(classes.get($v{n})), []));
				case TEnum(en, _) if (en.get().name == "Marker"):
					decls.push(macro TEnum($e{M14MacroTypedExprInterpSessionFixture.enumRef(en.get())}, []));
				default:
			}
		final methods = [
			"ordering",
			"binary",
			"portable",
			"pairs",
			"vectors",
			"stacks",
			"trees",
			"wires",
			"streams",
			"identities",
			"vectorBounds"
		];
		final record = new Record(42);
		final program = macro {
			final classes = [for (n in $v{names}) n => Tree.cls(n).get()];
			$b{bodies};
			final session = new MacroInterpSession(new MacroInterpLoader([$a{decls}]));
			verifySlots(session, $v{Type.getClassName(Record)}, $v{Serializer.run(record)}, $v{Context.signature(record)});
			verify(session, $v{path}, $v{methods}, $i{"expected"});
		};
		final results = [for (n in methods) macro BridgeCases.$n()];
		final source = Base64.encode(haxe.zip.Compress.run(Bytes.ofString(haxe.macro.ExprTools.toString(program)), 6));
		return macro {
			final expected = [$a{results}];
			final replay = M14MacroTypedExprInterpSessionFixture.portableSource;
			replay.set($v{key}, $v{source});
			replay.set("m14_bridge_results", expected.map(s -> Base64.encode(Bytes.ofString(s))).join(":"));
			$program;
		};
	}

	#if !macro
	static function verify(session:MacroInterpSession, path:String, methods:Array<String>, expected:Array<String>) {
		final wire = "d1|d0|z|i1|y21:%21%7E%2A%3F%20%C3%A9|oy1:ci3y1:ai1y1:bi2g|haxe.Unserializer|haxe.ds.GenericCell"
			+ "|Negative array index: -1|Class<haxe.ds.Vector>|Class<eval.Vector>";
		check(expected[methods.indexOf("portable")] == wire, "eval wire contract");
		for (i => name in methods) {
			final actual = try session.runInitMacro(path, name, []) catch (error:haxe.Exception) throw name + " failed " + error.message;
			if (!equal(actual, VString(expected[i])))
				throw name + " expected " + expected[i] + " got " + render(actual);
		}
	}

	static function verifySlots(session:MacroInterpSession, path:String, wire:String, signature:String) {
		final vm = @:privateAccess session.vm;
		final record = Tree.node(TNew(Tree.cls(path), [], [Tree.num(42)]));
		final actual = vm.eval(Tree.builtin("haxe.Serializer", "run", [record]));
		check(equal(actual, VString(wire)), "physical fields expected " + wire + " got " + render(actual));
		final digest = vm.eval(Tree.builtin("haxe.macro.Context", "signature", [record]));
		check(equal(digest, VString(signature)), "instance signature expected " + signature + " got " + render(digest));
		final cls = session.program.find(path);
		final names = cls.names(false);
		check(!names.contains("computed") && !names.contains("virtual") && names.contains("backed"), "instance properties");
		check(!cls.statics.exists("size")
			&& !cls.names(true).contains("size")
			&& cls.statics.get("constant").match(VInt(9)), "static properties");
	}

	static function failure(run:() -> Value, expected:String) {
		try
			run()
		catch (e:hxhxmacrointerp.MacroInterpControl) {
			check(switch e.kind {
				case ThrowSignal(VString(s)): s == expected;
				default: false;
			}, 'expected "$expected" got $e');
			return;
		}
		throw "Missing wire error " + expected;
	}

	/** Eval's unordered result is negative in both directions. In particular
		neither a missing value nor a NaN belongs to a total ordering. */
	static function comparisons() {
		final vm = new MacroTypedExprInterp();
		final compare = vm.program.lookup("Reflect", "compare");
		function pair(left:Value, right:Value, forward:Int, reverse:Int) {
			function expect(a:Value, b:Value, expected:Int) {
				final result = vm.callback(compare, [a, b]);
				check(equal(result, VInt(expected)), 'compare ${a.getName()}/${b.getName()} expected $expected, got $result');
			}
			expect(left, right, forward);
			expect(right, left, reverse);
		}
		pair(VInt(0x80000000), VInt(0x7fffffff), -1, 1);
		pair(VInt(7), VInt(7), 0, 0);
		pair(VFloat(0.25), VFloat(0.125), 1, -1);
		pair(VInt(5), VFloat(4.99), 1, -1);
		pair(VInt(5), VFloat(5.0), 0, 0);
		pair(VFloat(0.0), VFloat(-0.0), 0, 0);
		final inf = VFloat(Math.POSITIVE_INFINITY);
		pair(VFloat(Math.NEGATIVE_INFINITY), inf, -1, 1);
		pair(inf, inf, 0, 0);
		final nan = VFloat(Math.NaN);
		for (other in [nan, VInt(0), inf])
			pair(nan, other, -1, -1);
		pair(VString(""), VString(""), 0, 0);
		pair(VString("sun"), VString("sunset"), -1, 1);
		pair(VString("Z"), VString("aa"), -1, 1);
		pair(VString("a\x00z"), VString("a\x00x"), 1, -1);
		pair(VString("\u{10000}"), VString("\ue0ff"), 1, -1);
		pair(VBool(false), VBool(true), -1, 1);
		pair(VBool(false), VBool(false), 0, 0);
		pair(VNull, VNull, 0, 0);
		for (other in [VInt(1), VBool(false), VString(""), objectValue(new StringMap())])
			pair(VNull, other, -1, -1);
		pair(VString("3"), VInt(3), -1, -1);
		pair(VBool(true), VInt(1), -1, -1);
		final tag = enumInstance("Badge", "Plain", 0, []);
		final marked = enumInstance("Badge", "Marked", 1, [VInt(6)]);
		pair(tag, enumInstance("Badge", "Plain", 0, []), 0, 0);
		pair(tag, enumInstance("Color", "Blue", 0, []), -1, -1);
		pair(tag, marked, -1, 1);
		pair(marked, enumInstance("Color", "Blue", 0, []), 1, -1);
		pair(marked, enumInstance("Badge", "Marked", 1, [VInt(6)]), -1, -1);
		function distinct(a:Value, b:Value) {
			check(equal(a, a) && !equal(a, b), 'reference identity for ${a.getName()}');
			pair(a, a, 0, 0);
			pair(a, b, -1, -1);
		}
		final args = [VInt(6)];
		final first = enumInstance("Badge", "Marked", 1, args);
		final second = enumInstance("Badge", "Marked", 1, args);
		distinct(first, second);
		final copies = snapshot([first, first, second]);
		pair(copies[0], copies[1], 0, 0);
		distinct(copies[0], copies[2]);
		distinct(dateValue(1.0), dateValue(1.0));
		distinct(VPosition({file: "a", min: 1, max: 2}), VPosition({file: "a", min: 1, max: 2}));
		distinct(printerValue("  "), printerValue("  "));
		distinct(bytesValue(Bytes.ofString("a")), bytesValue(Bytes.ofString("a")));
		distinct(VEReg(new hxhxmacrointerp.MacroInterpRegex("a", "")), VEReg(new hxhxmacrointerp.MacroInterpRegex("a", "")));
		distinct(stringMapValue(new StringMap()), stringMapValue(new StringMap()));
		distinct(intMapValue(new hxhxmacrointerp.MacroInterpIntMap()), intMapValue(new hxhxmacrointerp.MacroInterpIntMap()));
		distinct(arrayValue([compare]), arrayValue([compare]));
		distinct(objectValue(["fn" => compare]), objectValue(["fn" => compare]));
		final cls = vm.program.find("haxe.Exception");
		final instance = instanceValue(cls, new StringMap());
		final obj = objectValue(["row" => VInt(1)]);
		final items = arrayValue([VInt(1)]);
		final view = vm.callback(vm.program.lookup("haxe._Rest.Rest_Impl_", "of"), [items]);
		pair(items, view, 0, 0);
		distinct(items, restValue([VInt(1)]));
		final views = snapshot([items, view]);
		pair(views[0], views[1], 0, 0);
		for (alias in [marked, instance, obj, items, compare])
			pair(alias, alias, 0, 0);
		pair(instance, instanceValue(cls, new StringMap()), -1, -1);
		pair(obj, objectValue(["row" => VInt(1)]), -1, -1);
		pair(items, arrayValue([VInt(1)]), -1, -1);
		pair(VClass("Port"), VClass("Port"), 0, 0);
		pair(VClass("Port"), VClass("Dock"), -1, -1);
		pair(compare, vm.program.lookup("Reflect", "compare"), 0, 0);
		pair(vm.program.lookup("Math", "round"), vm.program.lookup("Math", "round"), 0, 0);
		final field = vm.program.lookup("Reflect", "field");
		pair(field, compare, -1, -1);
		final callback = VBuiltin("next", _ -> VInt(1));
		rejects(() -> vm.callback(compare, [callback, VBuiltin("next", _ -> VInt(1))]));
		final get = (_:Array<Value>) -> VInt(1);
		pair(VBuiltin("get", get), VBuiltin("get", get), 0, 0);
		final read = (_:MacroTypedExprInterp, _:Array<Value>) -> VInt(2);
		pair(VNative("read", read), VNative("read", read), 0, 0);
		rejects(() -> vm.callback(compare, [VNative("read", read), VNative("read", (_, _) -> VInt(2))]));
		check(vm.callback(field, [obj, VString("row")]).match(VInt(1)), "read stored field");
		check(vm.callback(field, [obj, VString("absent")]).match(VNull), "absent field");
		check(vm.callback(field, [VNull, VString("row")]).match(VNull), "absent receiver");
		check(vm.callback(field, [VNull, VNull]).match(VNull), "null receiver and field");
		rejects(() -> vm.callback(field, [objectValue(["row" => VUnsupportedField("hidden")]), VString("row")]));
		rejects(() -> vm.callback(field, [obj, VInt(0)]));
		rejects(() -> vm.callback(compare, [VNull]));
		rejects(() -> vm.callback(compare, [VNull, VNull, VNull]));
		rejects(() -> vm.callback(compare, [null, VNull]));
		rejects(() -> vm.callback(compare, [VUnsupportedField("hidden"), VNull]));
		limited(() -> new MacroTypedExprInterp(null, 3).callback(compare, [VString("harbor"), VString("harvest")]));
	}

	static function malformed() {
		final marker = M14MacroTypedExprInterpSessionFixture.enumDeclaration("Marker", [], "Marker", [
			M14MacroTypedExprInterpSessionFixture.enumField("Stop", 0, []),
			M14MacroTypedExprInterpSessionFixture.enumField("Row", 1, [false])
		]);
		final base = Tree.cls("Excluded");
		final sub = Tree.cls("Sub", base);
		final face = Tree.cls("Face");
		face.get().isInterface = true;
		final ext = Tree.cls("Ext");
		ext.get().isExtern = true;
		final program = new MacroInterpLoader([TEnum(marker, []), TInst(sub, []), TInst(face, []), TInst(ext, [])], t -> t.name != "Excluded").load();
		final vm = new MacroTypedExprInterp(program);
		vm.eval(Tree.num(0));
		function readWire(s:String)
			return new MacroInterpUnserializer(s).read(vm);
		for (wire => message in [
			"wy6:Markery4:Stop:1i9" => "Unexpected value VArray([9]), expected array",
			"wy6:Markery3:Row:0" => "Null Access",
			"wy6:Markery3:Row:2i1i2" => "Unexpected value VArray([1,2]), expected array",
			"jy6:Marker:7:0" => "Unknown enum index Marker@7",
			"Ay4:None" => "Class not found None",
			"By4:None" => "Enum not found None",
			"o" => "Invalid object",
			"cy3:Sub" => "Invalid object",
			"s" => "Invalid bytes length",
			"s4:abc" => "Invalid bytes length",
			"s4:+///" => "Invalid operation: null << 2",
			"s2:/w" => "Invalid operation: null << 2"
		])
			failure(() -> readWire(wire), message);
		for (path in ["Face", "Ext", "Excluded"]) {
			final msg = "Cannot construct " + path;
			failure(() -> readWire("cy" + path.length + ":" + path + "g"), msg);
			failure(() -> hxhxmacrointerp.MacroInterpReflection.invoke(vm, "createEmptyInstance", [VClass(path)]), msg);
		}
		check(switch readWire("d1e") {
			case VFloat(f): Math.isNaN(f);
			default: false;
		}, "incomplete exponent");
		check(switch readWire("s6:%:::7g") {
			case VBytes(b, _): b.toHex() == "fbffffee";
			default: false;
		}, "wire alphabet");
	}

	static function defaults() {
		final session = new MacroInterpSession(new MacroInterpLoader([]));
		final vm = new MacroTypedExprInterp(session.program);
		vm.eval(Tree.num(0));
		final owner = VClass("haxe.Serializer");
		final old = session.program.construct(vm, "haxe.Serializer", []);
		for (key in ["USE_CACHE", "USE_ENUM_INDEX"]) {
			check(read(vm, Field(owner, key)).match(VBool(false)), key);
			vm.write(Field(owner, key), VBool(true));
			check(read(vm, Field(owner, key)).match(VBool(true)), key);
		}
		final next = session.program.construct(vm, "haxe.Serializer", []);
		for (key in ["useCache", "useEnumIndex"])
			check(read(vm, Field(old, key)).match(VBool(false)) && read(vm, Field(next, key)).match(VBool(true)), "seed " + key);
		final a = arrayValue([]);
		final encoded = vm.call(read(vm, Field(owner, "run")), [
			arrayValue([
				VClass("String"),
				VClass("String"),
				VEnumType("Marker"),
				enumInstance("Marker", "Stop", 0, []),
				a,
				a
			])
		]);
		check(encoded.match(VString("aAy6:StringAR0By6:MarkerjR1:0:0ahr2h")), "wire cache " + render(encoded));
		session.reset();
		for (key in ["USE_CACHE", "USE_ENUM_INDEX"])
			check(session.program.lookup("haxe.Serializer", key).match(VBool(false)), "fresh " + key);
		for (prefix in ["", "URL_"]) {
			final alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789" + (prefix == "" ? "+/" : "-_");
			function constant(key:String)
				return session.program.lookup("haxe.crypto.Base64", prefix + key);
			check(equal(constant("CHARS"), VString(alphabet)), prefix + "CHARS");
			for (_ in 0...2)
				switch constant("BYTES") {
					case VBytes(b, _):
						check(b.toString() == alphabet, prefix + "BYTES copy");
						b.set(0, 0);
					default:
						throw "expected alphabet bytes";
				}
		}
		check(vm.call(session.program.lookup("haxe.ds.Vector", "fromData"), [VNull]).match(VNull), "null vector data");
	}

	static function iterators() {
		final vm = new MacroTypedExprInterp();
		vm.eval(Tree.num(0));
		final base = VClass("haxe.ds.BalancedTree");
		for (kind in ["StringMap", "IntMap", "ObjectMap", "EnumValueMap", "BalancedTree"]) {
			final m = vm.program.construct(vm, "haxe.ds." + kind, []);
			final key = switch kind {
				case "StringMap": VString("k");
				case "ObjectMap": objectValue(new StringMap());
				case "EnumValueMap": enumInstance("Marker", "Stop", 0, []);
				default: VInt(2);
			};
			if (kind == "EnumValueMap") {
				check(equal(hxhxmacrointerp.MacroInterpTypes.checked(m, base), m), "checked tree");
				check(equal(hxhxmacrointerp.MacroInterpTypes.catchValue(vm, TInst(Tree.cls("haxe.ds.BalancedTree"), []), m), m), "catch tree");
			}
			vm.call(read(vm, Field(m, "set")), [key, VInt(7)]);
			for (it in [
				vm.call(read(vm, Field(m, "keyValueIterator")), []),
				vm.program.construct(vm, "haxe.iterators.MapKeyValueIterator", [m])
			]) {
				final pair = vm.call(read(vm, Field(it, "next")), []);
				check(equal(read(vm, Field(pair, "key")), key)
					&& read(vm, Field(pair, "value")).match(VInt(7))
					&& vm.call(read(vm, Field(it, "hasNext")), []).match(VBool(false)),
					kind
					+ " pairs");
			}
		}
		final tree = new hxhxmacrointerp.MacroInterpTree();
		for (i in 0...25)
			tree.set(VInt(i), VInt(i));
		final small = new MacroTypedExprInterp(null, 10);
		for (name in ["keys", "iterator", "keyValueIterator", "copy", "toString"]) {
			small.eval(Tree.num(0));
			limited(() -> tree.invoke(small, name, []));
		}
	}

	static function state() {
		final program = new MacroInterpProgram();
		final vm = new MacroTypedExprInterp(program);
		vm.eval(Tree.num(0));
		function call(v:Value, name:String, ?args:Array<Value>)
			return vm.call(read(vm, Field(v, name)), args ?? []);
		final tree = program.construct(vm, "haxe.ds.BalancedTree", []);
		final stack = program.construct(vm, "haxe.ds.GenericStack", []);
		final vec = program.construct(vm, "eval.Vector", [VInt(2)]);
		call(stack, "add", [VInt(8)]);
		call(tree, "set", [VString("s"), stack]);
		call(vec, "set", [VInt(0), tree]);
		call(vec, "set", [VInt(1), VInt(4)]);
		call(vec, "set", [VInt(2), VInt(8)]);
		check(call(vec, "get", [VInt(2)]).match(VInt(8))
			&& read(vm, Field(vec, "length")).match(VInt(2)), "fixed vector length after sparse store");
		final cell = read(vm, Field(stack, "head"));
		final isolated = snapshot([vec, stack, cell, tree]);
		final it = call(isolated[0], "iterator");
		check(equal(call(it, "next"), isolated[3])
			&& equal(call(isolated[3], "get", [VString("s")]), isolated[1]), "snapshot container identity");
		vm.write(Field(isolated[2], "elt"), VInt(2));
		check(call(isolated[1], "pop").match(VInt(2)) && call(stack, "first").match(VInt(8)), "cell aliases");
		call(isolated[3], "clear");
		call(isolated[0], "set", [VInt(1), VInt(7)]);
		check(call(tree, "exists", [VString("s")]).match(VBool(true))
			&& call(vec, "get", [VInt(1)]).match(VInt(4)), "container isolation");
		for (pair in [
			{v: vec, path: "eval.Vector"},
			{v: tree, path: "haxe.ds.BalancedTree"},
			{v: stack, path: "haxe.ds.GenericStack"},
			{v: cell, path: "haxe.ds.GenericCell"},
			{v: VSerializer(new MacroInterpSerializer()), path: "haxe.Serializer"},
			{v: VUnserializer(new MacroInterpUnserializer("n")), path: "haxe.Unserializer"}
		]) {
			final cls = Tree.cls(pair.path);
			check(equal(hxhxmacrointerp.MacroInterpTypes.catchValue(vm, TInst(cls, []), pair.v), pair.v)
				&& hxhxmacrointerp.MacroInterpTypes.catchValue(vm, TInst(cls, []), VString("no")) == null,
				"nominal catch "
				+ pair.path);
		}
		final arr:Array<Value> = [];
		final graph = arrayValue(arr);
		arr.push(graph);
		final s = new MacroInterpSerializer();
		s.useCache = true;
		final wire = s.run(vm, graph);
		check(wire.match(VString("ar0h")), "cycle cache");
		final u = new MacroInterpUnserializer("ar0hr0");
		final first = u.read(vm);
		check(switch first {
			case VArray([v], _): equal(v, first);
			default: false;
		}, "decoder cycle");
		final isolatedStreams = snapshot([VSerializer(s), graph, VUnserializer(u), first]);
		check(equal(call(isolatedStreams[2], "unserialize"), isolatedStreams[3])
			&& equal(u.read(vm), first)
			&& !equal(isolatedStreams[3], first),
			"isolated read cache");
		call(isolatedStreams[0], "serialize", [isolatedStreams[1]]);
		check(render(isolatedStreams[0]) == "ar0hr0" && s.toString() == "ar0h", "isolated write cache");
		rejects(() -> new MacroInterpSerializer().run(vm, graph));
		rejects(() -> new MacroInterpUnserializer(StringTools.lpad("n", "a", 95)).read(vm));
		final small = new MacroTypedExprInterp(null, 25);
		small.eval(Tree.num(0));
		limited(() -> new MacroInterpUnserializer("au99999999h").read(small));
		final fn = small.eval(Tree.fn([1], Tree.block([for (i in 0...30) Tree.num(i)])));
		limited(() -> small.call(read(small, Field(vec, "map")), [fn]));
		for (input => expected in [
			"r0" => "Invalid reference",
			"R4" => "Invalid string reference",
			"cy4:Noneg" => "Class not found None",
			"wy4:Noney1:A:0" => "Enum not found None",
			"y4:a" => "Invalid string length"
		])
			failure(() -> new MacroInterpUnserializer(input).read(vm), expected);
	}

	public static function run() {
		#if eval
		final answer = live();
		check(answer == "String/Int/StdTypes.Int/present/true/42", "Live expression macro " + answer);
		trace("M14 live macro bridge passed " + answer);
		#end
		cases();
		comparisons();
		malformed();
		defaults();
		iterators();
		state();
		M14MacroTypedExprInterpAdapterTest.run();
		trace("M14 bridge stdlib passed");
	}
	#end
}
