#if !macro
import haxe.io.Bytes;
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpOps.equal;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpAccess;
import hxhxmacrointerp.MacroInterpControl;
import hxhxmacrointerp.MacroInterpEnv;
import hxhxmacrointerp.MacroInterpHostAdapter;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroInterpMacroError;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpSnapshot;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpTypedExprCodec;
import hxhxmacrointerp.MacroInterpTypedTools;
import hxhxmacrointerp.MacroTypedExprInterp as VM;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.limited;
import M14MacroTypedExprInterpBridgeTest.rejects;
import M14MacroTypedExprInterpObjectsTest as Tree;

/** These calls deliberately bypass typer inlining. They exercise the named
	API that an embedding compiler can emit, including errors and budgets. */
@:access(M14MacroTypedExprInterpObjectsTest)
@:access(hxhxmacrointerp.MacroTypedExprInterp)
class M14MacroTypedExprInterpCompilerContracts {
	static inline final context = "haxe.macro.Context";
	static inline final wide = "haxe.Int64";

	static function call(vm:VM, owner:String, name:String, args:Array<Value>):Value
		return vm.entry(() -> vm.call(vm.program.lookup(owner, name), args));

	static function scopes() {
		final host = new MacroInterpMemoryHost({localImports: [], localUsings: ["Base"]});
		final vm = new VM(null, 1000, 32, host);
		final arg = encodeExpr(macro 7);
		final typed = encodeTypedExpr(Tree.num(7));
		final handle = host.storeTypedExpr(typed);
		fields(typed).clear();
		fields(host.getTypedExpr(handle)).clear();
		check(decodeTypedExpr(call(vm, context, "getTypedExpr", [handle])).expr.match(TConst(TInt(7))), "stored value isolation");
		final env = new MacroInterpEnv();
		env.bind(1, arg);
		final invalid = Tree.builtin(context, "getTypedExpr", [Tree.local(1)]);
		final caught = Tree.node(TTry(invalid, [{v: Tree.variable(2), expr: Tree.str("caught")}]));
		check(vm.eval(caught, env).match(VString("caught")), "catch invalid handle");
		final other = new MacroInterpMemoryHost();
		env.bind(1, handle);
		check(new VM(null, 1000, 32, other).eval(caught, env).match(VString("caught")), "request-local handles");

		function restored() {
			check(host.getLocalImports().length == 0
				&& host.getLocalUsings().join(",") == "Base"
				&& host.getCallArguments() == null, "scope restore");
		}
		host.withCallArguments([arg], () -> {
			fields(host.getCallArguments()[0]).clear();
			check(decodeExpr(host.getCallArguments()[0]).expr.match(EConst(CInt("7", _))), "argument copy");
			return host.withCallArguments(null, () -> {
				check(host.getCallArguments() == null, "null call scope");
				return VNull;
			});
		});
		restored();
		final scope = [arrayValue([VString("demo.Row")]), arrayValue([VString("Extra")])];
		function inside():Void {
			check(host.getLocalUsings().join(",") == "Base,Extra" && host.getLocalImports().length == 1, "active using/import");
		}
		final ok = VBuiltin("scope", _ -> {
			inside();
			host.withImports(["demo.*"], [], () -> {
				check(host.getLocalImports().length == 2, "nested imports");
				return VNull;
			});
			inside();
			return VInt(7);
		});
		check(call(vm, context, "withImports", scope.concat([ok])).match(VInt(7)), "return value");
		restored();
		try {
			call(vm, context, "withImports", scope.concat([
				VBuiltin("fail", _ -> {
					inside();
					throw new haxe.Exception("leave");
				})
			]));
			throw "missing host exception";
		} catch (e:haxe.Exception)
			check(e.message == "leave", "host exception");
		restored();
		final ctx = Tree.builtin(context, "currentPos", []);
		final fail = Tree.fn([], Tree.builtin(context, "error", [Tree.str("abort"), ctx]));
		final diagnostic = Tree.builtin(context, "withImports", [
			Tree.node(TArrayDecl([Tree.str("demo.Row")])),
			Tree.node(TArrayDecl([Tree.str("Extra")])),
			fail
		]);
		try {
			vm.eval(diagnostic);
			throw "diagnostic continued";
		} catch (e:MacroInterpMacroError)
			check(e.message == "abort", "diagnostic");
		restored();

		final pos = host.currentPos();
		host.warning("one", pos);
		host.info("two", pos);
		final messages = host.getMessages();
		switch messages[0] {
			case VEnum(_, _, _, a, _):
				a.resize(0);
			default:
				throw "message";
		}
		messages.pop();
		check(host.getMessages()[0].match(VEnum("haxe.macro.Message", "Warning", 1, [VString("one"), VPosition(_)], _)), "message ownership");
		var n = 0;
		try {
			call(vm, context, "filterMessages", [
				VBuiltin("interrupt", _ -> {
					if (++n == 2)
						throw MacroInterpControl.ThrowSignal(VString("break"));
					return VBool(false);
				})
			]);
			throw "filter swallowed exception";
		} catch (signal:MacroInterpControl)
			check(signal.kind.match(ThrowSignal(VString("break"))), "filter throw");
		check(host.getMessages().length == 2, "partial filter");
		limited(() -> call(new VM(null, 1, 32, host), context, "filterMessages", [VBuiltin("keep", _ -> VBool(true))]));
		check(host.getMessages().length == 2, "filter step limit");
		call(vm, context, "filterMessages", [VBuiltin("keep", m -> VBool(m[0].match(VEnum(_, "Info", _, _, _))))]);
		check(host.getMessages().length == 1 && host.diagnostics.length == 2, "errors survive filtering");

		var active = false;
		var reported = false;
		final adapter = new MacroInterpHostAdapter({
			currentPos: () -> pos,
			getCallArguments: () -> [decodeExpr(arg)],
			withImports: (paths, usings, invoke) -> {
				active = true;
				invoke();
				active = false;
			},
			error: (s, p) -> {
				check(!active, "reported before scope restored");
				reported = true;
			}
		});
		check(adapter.withImports([], [], () -> VInt(5)).match(VInt(5)) && !active, "compiler scope returned");
		try
			adapter.withImports([], [], () -> throw "callback")
		catch (s:String)
			check(s == "callback" && !active, "compiler scope restored after throw");
		try
			new VM(null, 1000, 32, adapter).eval(diagnostic)
		catch (_:MacroInterpMacroError) {}
		check(reported && !active, "compiler diagnostic restoration");
		try
			adapter.withCallArguments([], () -> {
				throw "leave";
			})
		catch (s:String)
			check(s == "leave", "adapter scope throw");
		check(adapter.getCallArguments().length == 1, "adapter restored live arguments");
	}

	static function snapshots() {
		final root = Xml.parse("<r><a/></r>");
		final a = root.firstElement().firstChild();
		final vm = new VM();
		final input = vm.entry(() -> vm.program.construct(vm, "haxe.io.StringInput", [VString("abc")]));
		final crc = new haxe.crypto.Crc32();
		final adler = new haxe.crypto.Adler32();
		final copies = snapshot([VXml(a), VXml(root), VXml(a), input, input, VCrc32(crc), VAdler32(adler)]);
		switch copies {
			case [
				VXml(leaf),
				VXml(doc),
				VXml(alias),
				VInput(i),
				VInput(j),
				VCrc32(c),
				VAdler32(ad)
			]:
				leaf.nodeName = "b";
				check(leaf == alias && leaf.parent.parent == doc && doc.toString() == "<r><b/></r>" && a.nodeName == "a", "XML parents and aliases");
				i.seek(1);
				i.bytes.set(0, 0);
				check(j.position == 1 && i.stringInput && input.match(VInput(_)), "input alias");
				switch input {
					case VInput(src): check(src.position == 0 && src.bytes.toString() == "abc", "input copy");
					default: throw "input";
				}
				c.byte(1);
				ad.update(Bytes.ofString("x"), 0, 1);
				check(c.get() != crc.get() && ad.get() != adler.get(), "checksum isolation");
			default:
				throw "snapshot shape";
		}
		final numbers = new hxhxmacrointerp.MacroInterpIntMap();
		final table = intMapValue(numbers);
		numbers.set(19, table);
		numbers.set(18, VInt(1));
		switch vm.entry(() -> snapshotValue(table, vm)) {
			case v = VIntMap(copy, _):
				check(copy != numbers && equal(copy.get(19), v), "map cycle");
				numbers.remove(19);
				check(vm.entry(() -> arrayValue(hxhxmacrointerp.MacroInterpSerializer.integerKeys(vm, copy).map(VInt))).match(VArray([VInt(19), VInt(18)], _)),
					"map rank snapshot");
			default:
				throw "map";
		}
		final loop = Xml.createElement("loop");
		loop.addChild(loop);
		switch snapshotValue(VXml(loop)) {
			case VXml(copy):
				check(copy != loop && copy.firstChild() == copy, "cyclic clone");
			default:
				throw "cycle";
		}
		rejects(() -> call(vm, "haxe.xml.Printer", "print", [VXml(loop)]));
		final small = new VM(null, 3);
		limited(() -> call(small, "haxe.xml.Printer", "print", [VXml(root)]));
		limited(() -> small.entry(() -> snapshotValue(VXml(root), small)));
		final resources = new VM(null, 3, 32, new MacroInterpMemoryHost({resources: ["data" => Bytes.ofString("large")]}));
		limited(() -> call(resources, "haxe.Resource", "getBytes", [VString("data")]));
		limited(() -> call(small, "Xml", "parse", [VString("<root/>")]));
		limited(() -> call(small, "haxe.crypto.Sha1", "make", [bytesValue(Bytes.alloc(10))]));
		limited(() -> call(small, wide, "parseString", [VString("12345")]));
		limited(() -> call(small, "DateTools", "format", [dateValue(0.), VString("%Y-%m-%d")]));
	}

	static function throwsString(f:() -> Void, expected:String) {
		try
			f()
		catch (signal:MacroInterpControl) {
			check(signal.kind.equals(ThrowSignal(VString(expected))), expected + " got " + signal);
			return;
		}
		throw "Missing VM throw " + expected;
	}

	static function handles() {
		final adapter = new MacroInterpHostAdapter({getTypedExpr: _ -> throw "unexpected compiler call"});
		final input = macro 7;
		final pos = input.pos;
		for (expr in [
			input,
			{expr: EMeta({name: ":other", pos: pos}, input), pos: pos},
			{expr: EMeta({name: ":storedTypedExpr", params: [input], pos: pos}, input), pos: pos},
			{expr: EMeta({name: ":storedTypedExpr", pos: pos}, {expr: EConst(CInt("1", "i64")), pos: pos}), pos: pos},
			{expr: EMeta({name: ":storedTypedExpr", pos: pos}, {expr: EConst(CInt("abc", null)), pos: pos}), pos: pos},
			{expr: EMeta({name: ":storedTypedExpr", pos: pos}, {expr: EConst(CInt("01", null)), pos: pos}), pos: pos}
		])
			throwsString(() -> adapter.getTypedExpr(encodeExpr(expr)), "Invalid stored expression");
	}

	/** The input and each result may be mutated independently, including
		paths and enum arguments nested inside the four platform lists. */
	static function platformCopies() {
		final pc = hxhxmacrointerp.MacroInterpCompilerContext.evalPlatform();
		final path:TypePath = {name: "Entry", pack: ["app"]};
		final names = ["global"];
		pc.reservedTypePaths.push(path);
		pc.exceptions.nativeThrows.push(path);
		pc.exceptions.nativeCatches.push(path);
		pc.scoping.flags.push(ReserveNames(names));
		final host = new MacroInterpMemoryHost({
			configuration: {
				version: 4307,
				args: [],
				debug: false,
				verbose: false,
				foptimize: true,
				platform: Eval,
				platformConfig: pc,
				stdPath: [],
				mainClass: null,
				packageRules: []
			}
		});
		names.pop();
		path.pack.pop();
		pc.scoping.flags.pop();
		for (_ in 0...2) {
			final result = member(host.getConfiguration(), "platformConfig");
			final exceptions = member(result, "exceptions");
			for (list in [
				member(result, "reservedTypePaths"),
				member(exceptions, "nativeThrows"),
				member(exceptions, "nativeCatches")
			]) {
				final entry = items(list).pop();
				check(member(entry, "pack").match(VArray([VString("app")], _)), "platform path ownership");
			}
			switch items(member(member(result, "scoping"), "flags")).pop() {
				case VEnum("haxe.macro.VarScopingFlags", "ReserveNames", _, [VArray(values, _)], _):
					check(values.pop().match(VString("global")), "reserved name snapshot");
				default:
					throw "missing platform flag";
			}
		}
	}

	static function resourceLookup() {
		final data = ["one" => Bytes.ofString("x"), "other" => Bytes.alloc(1000)];
		final hosts:Array<hxhxmacrointerp.MacroInterpHostApi> = [
			new MacroInterpMemoryHost({resources: data}),
			new MacroInterpHostAdapter({getResources: () -> data}),
			new MacroInterpHostAdapter({getResource: data.get, getResources: () -> throw "read all resources"})
		];
		for (host in hosts) {
			final vm = new VM(null, 20, 32, host);
			function get(method:String, name:String)
				return call(vm, "haxe.Resource", method, [VString(name)]);
			switch get("getBytes", "one") {
				case VBytes(b, _):
					b.set(0, 0);
				default:
					throw "resource missing";
			}
			check(get("getString", "one").match(VString("x")) && get("getBytes", "missing").match(VNull), "single resource isolation");
			limited(() -> get("getBytes", "other"));
		}
	}

	static function xmlContracts() {
		final vm = new VM();
		rejects(() -> vm.program.lookup("haxe.xml.Printer", "parse"));
		rejects(() -> call(vm, "Xml", "print", [VXml(Xml.createDocument())]));
		rejects(() -> call(vm, "haxe.xml.Printer", "parse", [VString("<x/>")]));
		rejects(() -> call(vm, "haxe.xml.Parser", "createDocument", []));
		final text = Xml.createPCData("x");
		final doc = Xml.createDocument();
		final elementError = "Bad node type, expected Element but found PCData";
		final valueError = "Bad node type, unexpected Document";
		final childrenError = "Bad node type, expected Element or Document but found PCData";
		function invoke(name:String, args:Array<Value>) {
			vm.entry(() -> vm.call(hxhxmacrointerp.MacroInterpXml.field(vm, text, name), args));
		}
		throwsString(() -> hxhxmacrointerp.MacroInterpXml.field(vm, text, "nodeName"), elementError);
		throwsString(() -> hxhxmacrointerp.MacroInterpXml.write(text, "nodeName", VString("y")), elementError);
		throwsString(() -> hxhxmacrointerp.MacroInterpXml.field(vm, doc, "nodeValue"), valueError);
		throwsString(() -> hxhxmacrointerp.MacroInterpXml.write(doc, "nodeValue", VString("y")), valueError);
		for (name in ["get", "remove", "exists"])
			throwsString(() -> invoke(name, [VString("k")]), elementError);
		throwsString(() -> invoke("set", [VString("k"), VString("v")]), elementError);
		throwsString(() -> invoke("attributes", []), elementError);
		for (name in ["iterator", "elements", "firstChild", "firstElement"])
			throwsString(() -> invoke(name, []), childrenError);
		throwsString(() -> invoke("elementsNamed", [VString("a")]), childrenError);
		for (name in ["addChild", "removeChild"])
			throwsString(() -> invoke(name, [VXml(doc)]), childrenError);
		throwsString(() -> invoke("insertChild", [VXml(doc), VInt(0)]), childrenError);
	}

	static function dateBounds() {
		final vm = new VM();
		for (t in [100, -10]) {
			final input:Array<haxe.extern.EitherType<Date, Int>> = [Date.fromTime(t), -1, -1];
			final wire = haxe.Serializer.run(input);
			check(wire == 'av${t}i-1i-1h' && haxe.Serializer.run(haxe.Unserializer.run(wire)) == wire, "native date round trip");
			check(switch call(vm, "haxe.Unserializer", "run", [VString(wire)]) {
				case VArray([VDate(ms, _), VInt(-1), VInt(-1)], _): ms == t;
				default: false;
			}, "short date and negative integers");
		}
		for (t in [
			Math.NaN,
			Math.NEGATIVE_INFINITY,
			Math.POSITIVE_INFINITY,
			8640000000000001.,
			-8640000000000001.
		])
			throwsString(() -> call(vm, "Date", "fromTime", [VFloat(t)]), "Invalid date");
		for (t in [8640000000000000., -8640000000000000.])
			check(switch call(vm, "Date", "fromTime", [VFloat(t)]) {
				case VDate(ms, _): ms == t;
				default: false;
			}, "timestamp endpoint");
		function offset(t:Float):Value {
			final date = call(vm, "Date", "fromTime", [VFloat(t)]);
			return vm.entry(() -> vm.call(read(vm, Field(date, "getTimezoneOffset")), []));
		}
		// At midnight UTC on December 1, the local clock can still be on November 30.
		final early = -2211667200000.;
		final d = Date.fromTime(early);
		final hours = d.getHours() - (d.getDate() == 30 ? 24 : 0);
		final seconds = (hours * 60 + d.getMinutes()) * 60 + d.getSeconds();
		check(offset(early).equals(VInt(Std.int(-seconds / 60))), "pre-1900 timezone offset");
		for (t in [1700000000000., 1700000000987., -54321.])
			check(offset(t).equals(VInt(Date.fromTime(t).getTimezoneOffset())), 'timezone offset at $t');
		// Under TZ=UTC, -1234 ms truncates to time_t=-1 (1969-12-31 23:59:59 UTC), which makes
		// Haxe eval's Unix.mktime raise ERANGE; verify our VM handles it cleanly and matches 1970-01-01.
		check(offset(-1234.).equals(VInt(Date.fromTime(0.).getTimezoneOffset())), "timezone offset at -1234");

		throwsString(() -> vm.entry(() -> vm.program.construct(vm, "Date", [1900, -1, 1, 0, 0, 0].map(VInt))), "Invalid date");
		for (s in ["1900-01-00", "1800-01-01"])
			throwsString(() -> call(vm, "Date", "fromString", [VString(s)]), "Invalid date");
	}

	static function enumPaths() {
		final vm = new VM();
		for (name => module in [
			"Message" => "Context",
			"PackageRule" => "Compiler",
			"CapturePolicy" => "PlatformConfig",
			"VarScope" => "PlatformConfig",
			"VarScopingFlags" => "PlatformConfig"
		])
			check(vm.program.enumPath("haxe.macro." + name) == 'haxe.macro.$module.$name', name);
	}

	static function wordHelpers() {
		final vm = new VM();
		final owner = "haxe._Int32.Int32_Impl_";
		function expect(name:String, args:Array<Int>, want:Value)
			check(call(vm, owner, name, args.map(VInt)).equals(want), name);
		expect("_mul", [0x7fffffff, 0x7fffffff], VInt(1));
		expect("clamp", [0x80000000], VInt(0x80000000));
		expect("toFloat", [-1], VFloat(-1.));
		expect("andInt", [-1, 42], VInt(42));
		expect("orInt", [0x80000000, 1], VInt(0x80000001));
		expect("xorInt", [-1, 1], VInt(-2));
		for (name in ["shlInt", "intShl"])
			expect(name, [1, 63], VInt(0x80000000));
		for (name in ["shrInt", "intShr"])
			expect(name, [-2, 33], VInt(-1));
		for (name in ["ushrInt", "intUshr"]) {
			expect(name, [-1, 1], VInt(0x7fffffff));
			expect(name, [-1, 32], VInt(-1));
		}
	}

	static function wideValue(high:Int, low:Int):Value
		return VInt64({high: high, low: low});

	static function updates() {
		final vm = new VM();
		final x = call(vm, wide, "make", [VInt(0x7fffffff), VInt(-1)]);
		function words(v:Value, high:Int, low:Int)
			return call(vm, wide, "getHigh", [v]).equals(VInt(high)) && call(vm, wide, "getLow", [v]).equals(VInt(low));
		final old = call(vm, wide, "postIncrement", [x]);
		check(words(old, 0x7fffffff, -1) && words(x, 0x80000000, 0), "post increment carry");
		check(words(call(vm, wide, "preDecrement", [x]), 0x7fffffff, -1), "pre decrement borrow");
		check(words(call(vm, wide, "preIncrement", [x]), 0x80000000, 0), "pre increment carry");
		check(words(call(vm, wide, "postDecrement", [x]), 0x80000000, 0) && words(x, 0x7fffffff, -1), "post decrement borrow");
		final alias = switch x {
			case VInt64(cell): VInt64(cell);
			default: throw "expected Int64";
		}
		final pair = snapshot([x, alias]);
		call(vm, wide, "preIncrement", [pair[0]]);
		check(words(pair[1], 0x80000000, 0) && words(x, 0x7fffffff, -1), "wide snapshot alias");
		throwsString(() -> call(vm, wide, "intDiv", [VInt(0x80000000), wideValue(-1, -1)]), "Overflow");
	}

	static function scalars() {
		final vm = new VM(null, 5000, 64, new MacroInterpMemoryHost());
		function expect(owner:String, name:String, args:Array<Value>, want:Value) {
			final actual = call(vm, owner, name, args);
			check(switch [actual, want] {
				case [VInt64(a), VInt64(b)]: a.high == b.high && a.low == b.low;
				case [VDate(a, _), VDate(b, _)]: a == b;
				default: actual.equals(want);
			}, owner + "." + name + " expected " + want + " got " + actual);
		}
		final i32 = "haxe.Int32";
		final now = call(vm, "Date", "now", []);
		check(switch now {
			case VDate(ms, _): Math.isFinite(ms) && ms > 0;
			default: false;
		}, "wall clock");
		final compiler = "haxe.macro.Compiler";
		final bare = call(vm, compiler, "getConfiguration", []);
		check(member(bare, "version").match(VInt(4307)) && member(bare, "platform").match(VString("eval")), "default configuration");
		final x = wideValue(1, -1);
		final y = wideValue(0, 1);
		expect(wide, "make", [VInt(1), VInt(-1)], x);
		expect(wide, "add", [x, y], wideValue(2, 0));
		expect(wide, "sub", [x, y], wideValue(1, -2));
		expect(wide, "mul", [x, x], wideValue(-4, 1));
		expect(wide, "div", [x, VInt(2)], wideValue(0, -1));
		expect(wide, "mod", [x, VInt(2)], y);
		expect(wide, "ushr", [wideValue(-1, -1), VInt(33)], wideValue(0, 0x7fffffff));
		expect(wide, "shr", [wideValue(-1, 0), VInt(32)], wideValue(-1, -1));
		expect(wide, "shl", [y, VInt(63)], wideValue(0x80000000, 0));
		expect(wide, "neg", [x], wideValue(-2, 1));
		expect(wide, "and", [x, y], y);
		expect(wide, "or", [x, y], x);
		expect(wide, "xor", [x, y], wideValue(1, -2));
		expect(wide, "eq", [x, wideValue(1, -1)], VBool(true));
		expect(wide, "neq", [x, y], VBool(true));
		expect(wide, "toStr", [x], VString("8589934591"));
		expect(wide, "copy", [x], x);
		expect(wide, "isInt64", [x], VBool(true));
		expect(wide, "ofInt", [VInt(-1)], wideValue(-1, -1));
		expect(wide, "getHigh", [x], VInt(1));
		expect(wide, "getLow", [x], VInt(-1));
		expect(wide, "toInt", [y], VInt(1));
		expect(wide, "isZero", [y], VBool(false));
		expect(wide, "isNeg", [x], VBool(false));
		expect(i32, "mul", [VInt(0x7fffffff), VInt(0x7fffffff)], VInt(1));
		expect(i32, "add", [VInt(0x7fffffff), VInt(1)], VInt(0x80000000));
		expect(i32, "ushr", [VInt(-1), VInt(0)], VInt(-1));
		expect(i32, "div", [VInt(7), VInt(2)], VFloat(3.5));
		final fp = "haxe.io.FPHelper";
		expect(fp, "doubleToI64", [vm.program.lookup("Math", "NaN")], wideValue(0x7ff80000, 1));
		for (payload in [0, 123]) {
			final nan = call(vm, fp, "i64ToDouble", [VInt(payload), VInt(0x7ff80000)]);
			expect(fp, "doubleToI64", [nan], wideValue(0x7ff80000, payload));
		}
		expect("haxe.io.FPHelper", "doubleToI64", [VFloat(-0.)], wideValue(0x80000000, 0));
		expect("haxe.io.FPHelper", "floatToI32", [VFloat(-0.)], VInt(0x80000000));
		expect("DateTools", "makeUtc", [1970, 0, 1, 0, 0, 0].map(VInt), VFloat(0));
		expect("DateTools", "makeUtc", [2024, 1, 29, 12, 30, 0].map(VInt), VFloat(1709209800000.));
		final date = Date.fromString("2026-12-27 08:30:45");
		final v = dateValue(date.getTime());
		expect("haxe.Unserializer", "run", [VString("v" + date.toString())], v);
		expect("haxe.Unserializer", "run", [VString("cy20:haxe._Int64.___Int64y4:highi1y3:lowi-1g")], x);
		expect(context, "signature", [x], VString(haxe.crypto.Md5.encode("cy20:haxe._Int64.___Int64y4:highi1y3:lowi-1g")));
		expect(context, "signature", [v], VString(haxe.crypto.Md5.encode("v" + date.toString())));
		expect("haxe.Json", "stringify", [x], VString('{"high":1,"low":-1}'));
		expect("haxe.Json", "stringify", [v], VString('"' + date.toString() + '"'));
	}

	public static function run() {
		scopes();
		snapshots();
		handles();
		platformCopies();
		resourceLookup();
		xmlContracts();
		dateBounds();
		enumPaths();
		wordHelpers();
		updates();
		scalars();
		trace("M14 compiler scope, budget and value contracts passed");
	}
}
#end
