import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.ExprTools;
import haxe.io.Bytes;
import hxhxmacrointerp.MacroInterpOps.equal;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpSession;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpEnv;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpTypeCodec;
import M14MacroTypedExprInterpCorpusModel as Model;
#if macro
import haxe.macro.Context;
import haxe.macro.Compiler;
import haxe.macro.TypeTools;
#else
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.limited;
import M14MacroTypedExprInterpBridgeTest.rejects;
import M14MacroTypedExprInterpObjectsTest as Tree;
#end

private class ConstrainedBox<T:String> {
	public var value:T;
}

/** Compare the same authored program before and after target optimization,
	then replay it with standalone compiler capabilities on eval and Node. */
@:access(M14MacroTypedExprInterpObjectsTest)
@:access(hxhxmacrointerp.MacroInterpSession)
class M14MacroTypedExprInterpApisTest {
	static inline final pack = "m14_macro_typed_expr_interp_apis";
	static inline final selected = pack + ".Selected";

	#if macro
	/** Exercise the real compiler directives in a package the program never
		imports. Restore the original destination before any generation runs. */
	public static function configure() {
		final original = Compiler.getOutput();
		Compiler.setOutput("test/M14MacroTypedExprInterpUnused.js");
		final changed = Compiler.getOutput();
		Compiler.setOutput(original);
		Compiler.addClassPath("test");
		if (Compiler.getOutput() != original || changed != "test/M14MacroTypedExprInterpUnused.js" || Context.getClassPath()[0] != "test/")
			throw "native compiler paths";
		Compiler.addMetadata("@:tag", selected, "name", true);
		Compiler.keep(null, [selected], false);
		Compiler.exclude(pack, false);
		Compiler.include(pack, true, [], ["test"], true);
		var included = false;
		Context.onAfterTyping(batch -> {
			for (t in batch)
				switch t {
					case TClassDecl(r) if (r.get().module == selected):
						final cls = r.get();
						included = !cls.isExtern && cls.meta.has(":keep") && TypeTools.findField(cls, "name", true).meta.has(":tag");
					default:
				}
		});
		Context.onAfterGenerate(() -> {
			if (!included || !TypeTools.getClass(Context.getType(selected)).isExtern)
				throw "native include, keep, field metadata and exclusion";
		});
	}
	#end

	public static function checkLibrary(session:MacroInterpSession) {
		function compare(name:String, native:String) {
			final actual = session.runInitMacro("M14MacroTypedExprInterpCorpusModel", name, []);
			if (!actual.equals(VString(native)))
				throw name + " expected " + native + " got " + actual;
		}
		compare("lists", Model.lists());
		compare("buffers", Model.buffers());
		compare("streams", Model.streams());
		compare("digest", Model.digest());
	}

	/** Native macros supply expectations even on targets without a compiler. */
	static macro function oracle():Expr {
		final lookup = [];
		Context.onTypeNotFound(name -> {
			if (name == "M14ApiProvided")
				lookup.push("first");
			return null;
		});
		Context.onTypeNotFound(name -> {
			if (name != "M14ApiProvided")
				return null;
			lookup.push("second");
			return macro class M14ApiProvided {};
		});
		Context.onTypeNotFound(name -> {
			if (name == "M14ApiProvided")
				lookup.push("third");
			return null;
		});
		final missing = try Context.resolvePath("m14-no-such-file") catch (s:String) s;
		final provided = TypeTools.getClass(Context.getType("M14ApiProvided")).name;
		final t = Context.getType("String");
		final params = TypeTools.getClass(Context.getType("Array")).params;
		final arg = params[0].t;
		final f = TFun([{name: "x", opt: true, t: arg}], TDynamic(arg));
		final anonymous = Context.typeof(macro {x: 1, y: false, z: "test"});
		final iterOrder = [], mapOrder = [];
		TypeTools.iter(anonymous, t -> iterOrder.push(t.getName()));
		TypeTools.map(anonymous, t -> {
			mapOrder.push(t.getName());
			return t;
		});
		final seen = [];
		TypeTools.iter(f, x -> seen.push(x.getName()));
		final subst = TypeTools.applyTypeParameters(f, params, [t]);
		final mapped = TypeTools.map(f, _ -> t);
		final mismatch = try {
			TypeTools.applyTypeParameters(f, params, []);
			"missed";
		} catch (s:String)
			s;
		final p = Context.makePosition({file: "Api.hx", min: 12, max: 40});
		final e = Context.parseInlineString("1 + 2", p);
		final handle = Context.storeTypedExpr(Context.typeExpr(e));
		final other = Context.storeExpr(e);
		for (h in [handle, other])
			if (!h.expr.match(EMeta({name: ":storedTypedExpr"}, {expr: EConst(CInt(_, _))}))
				|| TypeTools.toString(Context.typeof(h)) != "Int")
				throw "native storage";
		if (switch Context.makeMonomorph() {
				case TMono(r): r.get() != null;
				default: true;
			})
			throw "native monomorph";
		final resources = Bytes.ofString("data");
		final empty = try {
			Context.addResource("", resources);
			"missed";
		} catch (s:String)
			s;
		function invalid(path:String, ?field:String) {
			return try {
				Compiler.addMetadata("@:tag", path, field);
				"missed";
			} catch (s:String)
				s;
		}
		final badClass = invalid("bad-name.X");
		final badField = invalid(selected, "a.b");
		final badStart = invalid("1Bad");
		final emptyField = invalid(selected, "");
		Compiler.addMetadata("@:tag", "sample._C2\n", "name1\n");
		switch handle.expr {
			case EMeta(meta, _):
				meta.params = null;
				if (TypeTools.toString(Context.typeof(handle)) != "Int")
					throw "native handle without parameters";
			default:
				throw "missing stored metadata";
		}
		Context.addResource("m14_api", resources);
		final file = "M14MacroTypedExprInterpApisTest.hx";
		final path = Context.resolvePath(file);
		final shared = [1];
		return macro {
			empty: $v{empty},
			badClass: $v{badClass},
			badField: $v{badField},
			badStart: $v{badStart},
			emptyField: $v{emptyField},
			iterOrder: $v{iterOrder.join("/")},
			mapOrder: $v{mapOrder.join("/")},
			missing: $v{missing},
			lookup: $v{lookup.join("/")},
			provided: $v{provided},
			sigs: $v{
				[
					Context.signature(1),
					Context.signature([1, 2]),
					Context.signature({
						a: 1,
						b: "two"
					}),
					Context.signature(["é", "é"]),
					Context.signature(resources),
					Context.signature(OpAdd),
					Context.signature([shared, shared]),
					Context.signature(macro 1)
				]
			},
			seen: $v{seen.join("/")},
			mapped: $v{TypeTools.toString(mapped)},
			subst: $v{TypeTools.toString(subst)},
			mismatch: $v{mismatch},
			max: $v{Context.getPosInfos(e.pos).max},
			resource: $v{Context.getResources().get("m14_api").toHex()},
			file: $v{file},
			path: $v{path},
			module: $v{Context.getLocalModule()},
			method: $v{Context.getLocalMethod()}
		};
	}

	/** Keep the declaration's actual nominal identity when projecting its
		constrained type parameter to a runtime without compiler references. */
	static macro function constrained():Expr {
		final cls = TypeTools.getClass(Context.resolveType(macro :ConstrainedBox<String>, Context.currentPos()));
		final field = TypeTools.findField(cls, "value").type;
		final string = Context.getType("String");
		final expected = TypeTools.toString(TypeTools.applyTypeParameters(field, cls.params, [string]));
		final p = TypeTools.getClass(cls.params[0].t);
		if (!p.kind.match(KTypeParameter([_])) || expected != "String")
			throw "missing constrained parameter";
		final vm = new MacroTypedExprInterp();
		final apply = hxhxmacrointerp.MacroInterpStdlib.lookup("haxe.macro.TypeTools", "applyTypeParameters");
		final actual = @:privateAccess vm.callback(apply, [encodeType(field), parameters(cls.params), types([string])]);
		if (switch actual {
				case VEnum(_, "TInst", _, [VRef(r), _], _): r.toString() != expected;
				default: true;
			})
			throw "compiled constrained substitution";
		return macro {
			final decl = Tree.cls($v{p.name});
			decl.get().module = $v{p.module};
			decl.get().pack = $v{p.pack};
			decl.get().kind = KTypeParameter([M14MacroTypedExprInterpSessionFixture.stringType()]);
			TInst(decl, []);
		};
	}

	/** JS parses the same token strings differently. Ask the compiler's
		macro evaluator for the expected values on both targets. */
	static macro function literals():Expr {
		final p = Context.currentPos();
		final high:Int = ExprTools.getValue(macro 0x80000000);
		final full:Int = ExprTools.getValue(macro 0xffffffff);
		final meta:Int = ExprTools.getValue(macro @:meta 42);
		final text:String = ExprTools.getValue(macro untyped "ok");
		if (ExprTools.getValue({expr: EConst(CInt("9999999999")), pos: p}) != null
			|| !Math.isNaN(ExprTools.getValue({expr: EConst(CFloat("1e")), pos: p})))
			throw "unexpected compiler literal conversion";
		return macro {
			high: $v{high},
			full: $v{full},
			meta: $v{meta},
			text: $v{text}
		};
	}

	#if !macro
	static function invoke(vm:MacroTypedExprInterp, owner:String, name:String, args:Array<Value>):Value {
		final env = new MacroInterpEnv();
		final inputs = [
			for (i in 0...args.length) {
				env.bind(i, args[i]);
				Tree.local(i);
			}
		];
		return vm.eval(Tree.builtin("haxe.macro." + owner, name, inputs), env);
	}

	static function thrown(f:() -> Value):String {
		try
			f()
		catch (signal:hxhxmacrointerp.MacroInterpControl) {
			switch signal.kind {
				case ThrowSignal(VString(s)):
					return s;
				default:
					throw signal;
			}
		}
		throw "expected catchable string";
	}

	static function expressions() {
		final vm = new MacroTypedExprInterp();
		function value(e:Expr)
			return invoke(vm, "ExprTools", "getValue", [encodeExpr(e)]);
		final expected = literals();
		final pos = (macro 1).pos;
		check(value(macro 0xffffffff).equals(VInt(expected.full)), "full hex word");
		check(value(macro 0x80000000).equals(VInt(expected.high)), "signed hex word");
		check(value({expr: EConst(CInt("9999999999")), pos: pos}).match(VNull), "decimal overflow");
		check(switch value({expr: EConst(CFloat("1e")), pos: pos}) {
			case VFloat(f): Math.isNaN(f);
			default: false;
		}, "incomplete exponent");
		check(value(macro @:meta 42).equals(VInt(expected.meta)), "metadata constant");
		check(value(macro untyped "ok").equals(VString(expected.text)), "wrapped string");
		final cases = [
			macro 0x11,
			macro 1.25,
			macro "str",
			macro true,
			macro false,
			macro null,
			macro(-1),
			macro !false,
			macro ~4,
			macro 1 + 2,
			macro 3 - 2,
			macro 4 * 2,
			macro 1 / 4,
			macro 8 % 3,
			macro 1 << 3,
			macro - 1 >>> 1,
			macro - 5 >> 2,
			macro 4 | 1,
			macro 6 & 3,
			macro 7 ^ 3,
			macro 2 == 3,
			macro 1 != 2,
			macro 2 < 3,
			macro 4 <= 4,
			macro 1 > 2,
			macro 3 >= 4,
			macro true && false,
			macro false || true,
			macro "x" + 3,
			macro true ? 1 : absent,
			macro if (false) 0 else 1,
			macro [1, 2, 3]
		];
		for (e in cases) {
			final native = Std.string(ExprTools.getValue(e));
			final actual = hxhxmacrointerp.MacroInterpOps.render(value(e));
			check(actual == native, ExprTools.toString(e) + " got " + actual + " expected " + native);
		}
		final obj = macro {x: [false, true], y: "ok"};
		final native:{x:Array<Bool>, y:String} = ExprTools.getValue(obj);
		check(switch value(obj) {
			case VObject(m, _):
				m.get("x").match(VArray([VBool(false), VBool(true)], _))
				&& !native.x[0]
				&& native.x[1]
				&& m.get("y").equals(VString(native.y));
			default: false;
		}, "constant record");
		for (e in [
			macro missing,
			macro call(),
			macro true || missing,
			macro 1...3,
			macro if (true) 1
		]) {
			final error = try {
				ExprTools.getValue(e);
				"";
			} catch (s:String)
				s;
			final actual = thrown(() -> value(e));
			check(error != "" && actual == error, "unsupported literal " + actual + " vs " + error);
		}
		var calls = 0;
		final cb = VBuiltin("opt", a -> {
			calls++;
			return a[0];
		});
		final expr = encodeExpr(macro 4);
		for (name in ["opt", "opt2"]) {
			rejects(() -> invoke(vm, "ExprTools", name, [VNull, VInt(0)]));
			check(invoke(vm, "ExprTools", name, [VNull, cb]).match(VNull), name);
			check(equal(invoke(vm, "ExprTools", name, [expr, cb]), (name == "opt" ? expr : VNull)), name);
		}
		var nativeCalls = 0;
		final input = macro 4;
		final absent = @:privateAccess ExprTools.opt(input, _ -> null);
		check(absent == null
			&& invoke(vm, "ExprTools", "opt", [expr, VBuiltin("drop", _ -> VNull)]).match(VNull), "nullable callback result");
		rejects(() -> invoke(vm, "ExprTools", "opt", [expr, VBuiltin("bad", _ -> VInt(1))]));
		for (item in [null, input]) {
			@:privateAccess ExprTools.opt(item, e -> {
				nativeCalls++;
				return e;
			});
			@:privateAccess ExprTools.opt2(item, e -> {
				nativeCalls++;
			});
		}
		check(calls == nativeCalls, "optional expression callbacks");
		final env = new MacroInterpEnv();
		env.bind(1, encodeExpr(macro missing));
		final invokeValue = Tree.builtin("haxe.macro.ExprTools", "getValue", [Tree.local(1)]);
		final caught = Tree.node(TTry(invokeValue, [{v: Tree.variable(2, TInst(Tree.cls("String"), [])), expr: Tree.local(2)}]));
		check(switch vm.eval(caught, env) {
			case VString(s): StringTools.startsWith(s, "Unsupported expression:");
			default: false;
		}, "interpreted String handler");
	}

	public static function run() {
		expressions();
		final expected = oracle();
		final literal = Tree.num(3);
		literal.t = M14MacroTypedExprInterpSessionFixture.primitive("Int");
		final typed = hxhxmacrointerp.MacroInterpTypedExprCodec.encodeTypedExpr(literal);
		final inlineExpr = encodeExpr(macro 1 + 2);
		final source = ["base/"];
		final resource = Bytes.ofString("data");
		final host = new MacroInterpMemoryHost({
			localModule: expected.module,
			localMethod: expected.method,
			classPath: source,
			output: "in.js",
			resolvePath: file -> file == expected.file ? expected.path : null,
			inlineParser: (s, p) -> {
				check(s == "1 + 2" && p.min == 12, "inline parser inputs");
				final result = decodeExpr(inlineExpr);
				result.pos = haxe.macro.PositionTools.make({file: p.file, min: p.min, max: p.min + s.length});
				return encodeExpr(result);
			},
			typeExpr: e -> {
				check(ExprTools.toString(decodeExpr(e)) == "1 + 2", "storage input");
				return typed;
			}
		});
		final session = new MacroInterpSession(new hxhxmacrointerp.MacroInterpLoader([]), {makeHost: () -> host});
		final vm = session.vm;
		function ctx(name:String, ?a:Array<Value>)
			return invoke(vm, "Context", name, a ?? []);
		function compiler(name:String, ?a:Array<Value>)
			return invoke(vm, "Compiler", name, a ?? []);
		check(ctx("getLocalModule").equals(VString(expected.module))
			&& ctx("getLocalMethod").equals(expected.method == null ? VNull : VString(expected.method)),
			"local context");
		final parsed = ctx("parseInlineString", [VString("1 + 2"), VPosition({file: "Api.hx", min: 12, max: 40})]);
		check(haxe.macro.PositionTools.getInfos(decodeExpr(parsed).pos).max == expected.max, "inline positions");
		final a = ctx("storeExpr", [parsed]);
		final b = ctx("storeTypedExpr", [typed]);
		final noParams = decodeExpr(b);
		switch noParams.expr {
			case EMeta(meta, _):
				meta.params = null;
			default:
				throw "stored handle";
		}
		check(ctx("typeof", [encodeExpr(noParams)]).match(VEnum(_, "TAbstract", _, _, _)), "stored expression without parameters");
		check(ExprTools.toString(decodeExpr(a)) != ExprTools.toString(decodeExpr(b)), "fresh handles");
		hxhxmacrointerp.MacroInterpTypedTools.fields(typed).set("expr", VNull);
		for (handle in [a, b]) {
			check(decodeExpr(handle).expr.match(EMeta({name: ":storedTypedExpr"}, {expr: EConst(CInt(_, _))})), "stored handle");
			final data = ctx("typeExpr", [encodeExpr(decodeExpr(handle))]);
			hxhxmacrointerp.MacroInterpTypedTools.fields(data).set("expr", VNull);
			check(hxhxmacrointerp.MacroInterpTypedTools.definition(ctx("typeExpr", [handle])).name == "TConst", "fresh stored expression");
			check(ctx("typeof", [handle]).match(VEnum(_, "TAbstract", _, _, _)), "stored expression type");
		}
		switch [ctx("makeMonomorph"), ctx("makeMonomorph")] {
			case [VEnum(_, "TMono", _, [VRef(x)], _), VEnum(_, "TMono", _, [VRef(y)], _)]:
				check(x != y && x.get().match(VNull) && y.get().match(VNull), "fresh mono");
			default:
				throw "unbound mono";
		}
		final shared = arrayValue([VInt(1)]);
		final values:Array<Value> = [
			VInt(1),
			arrayValue([VInt(1), VInt(2)]),
			objectValue(["b" => VString("two"), "a" => VInt(1)]),
			arrayValue([VString("é"), VString("é")]),
			bytesValue(resource),
			tag(OpAdd, []),
			arrayValue([shared, shared]),
			encodeExpr(macro 1)
		];
		for (i in 0...values.length)
			check(ctx("signature", [values[i]]).equals(VString(expected.sigs[i])), "native signature " + i);
		final cycle:Array<Value> = [];
		cycle.push(arrayValue(cycle));
		rejects(() -> ctx("signature", [arrayValue(cycle)]));
		M14MacroTypedExprInterpSignatureTest.run(vm);
		check(thrown(() -> ctx("addResource", [VString(""), bytesValue(resource)])) == expected.empty
			&& !host.getResources().exists(""), "empty resource");
		check(thrown(() -> compiler("addMetadata", [VString("@:tag"), VString("bad-name.X")])) == expected.badClass, "invalid metadata class");
		check(thrown(() -> compiler("addMetadata", [VString("@:tag"), VString("1Bad")])) == expected.badStart, "metadata leading digit");
		check(thrown(() -> compiler("addMetadata", [VString("@:tag"), VString(selected), VString("")])) == expected.emptyField, "empty metadata field");
		check(thrown(() -> compiler("addMetadata", [VString("@:tag"), VString(selected), VString("a.b")])) == expected.badField
			&& host.addedMetadata.length == 0,
			"invalid metadata field");
		ctx("addResource", [VString("m14_api"), bytesValue(resource)]);
		resource.set(0, 0);
		function resourceBytes()
			return switch ctx("getResources") {
				case VStringMap(m, _): switch m.get("m14_api") {
						case VBytes(b, _): b;
						default: throw "resource bytes";
					}
				default: throw "resources";
			}
		resourceBytes().set(0, 255);
		check(resourceBytes().toHex() == expected.resource, "resource isolation");
		check(ctx("resolvePath", [VString(expected.file)]).equals(VString(expected.path)), "path lookup");
		check(thrown(() -> ctx("resolvePath", [VString("m14-no-such-file")])) == expected.missing, "missing file");
		source.push("stale");
		compiler("addClassPath", [VString("test")]);
		function paths()
			return switch ctx("getClassPath") {
				case VArray(xs, _): xs;
				default: throw "paths";
			}
		paths().resize(0);
		check(paths().length == 2 && paths()[0].match(VString("test/")), "class path precedence");
		check(compiler("getOutput").match(VString("in.js")), "configured output");
		compiler("setOutput", [VString("out.js")]);
		check(compiler("getOutput").match(VString("out.js")), "changed output");
		final pathsArg = [VString(selected)];
		compiler("keep", [VNull, arrayValue(pathsArg), VBool(false)]);
		compiler("keep", [VString("demo.B")]);
		compiler("exclude", [VString(pack), VBool(false)]);
		compiler("include", [
			VString(pack),
			VBool(true),
			arrayValue([]),
			arrayValue([VString("test")]),
			VBool(true)
		]);
		compiler("addMetadata", [VString("@:tag"), VString(selected), VString("name"), VBool(true)]);
		pathsArg.resize(0);
		check(host.keeps[0].paths[0] == selected && !host.keeps[0].recursive && host.keeps[1].path == "demo.B", "keep");
		check(host.excludes[0].pack == pack && !host.excludes[0].recursive, "exclude");
		compiler("include", [VString(pack)]);
		compiler("exclude", [VString(pack)]);
		check(host.includes[1].recursive && !host.includes[1].strict && host.excludes[1].recursive && host.keeps[1].recursive, "recursive defaults");
		final inc = host.includes[0];
		check(inc.pack == pack && inc.recursive && inc.ignore.length == 0 && inc.classPaths[0] == "test" && inc.strict, "include");
		final meta = host.addedMetadata[0];
		check(meta.meta == "@:tag" && meta.className == selected && meta.field == "name" && meta.isStatic, "target metadata");
		compiler("addMetadata", [VString("@:tag"), VString("sample._C2\n"), VString("name1\n")]);
		check(host.addedMetadata[1].field == "name1\n", "accepted metadata target preserves its final line feed");
		final missing = new MacroTypedExprInterp(null, 1000, 10, new MacroInterpMemoryHost());
		for (name in ["resolvePath", "parseInlineString", "storeExpr"])
			rejects(() -> invoke(missing, "Context", name, switch name {
				case "resolvePath": [VString("missing")];
				case "storeExpr": [parsed];
				default: [VString("x"), VPosition({file: "a", min: 0, max: 1})];
			}));
		rejects(() -> invoke(new MacroTypedExprInterp(), "Compiler", "getOutput", []));
		rejects(() -> invoke(missing, "Context", "getLocalModule", []));
		rejects(() -> ctx("onTypeNotFound", [VInt(1)]));
		rejects(() -> compiler("include", [VString("pkg"), VNull, arrayValue([VBool(true)])]));
		final calls = [];
		final td = encodeTypeDefinition(macro class M14ApiProvided {});
		ctx("onTypeNotFound", [
			VBuiltin("first", args -> {
				calls.push("first");
				return VNull;
			})
		]);
		ctx("onTypeNotFound", [
			VBuiltin("second", args -> {
				calls.push("second");
				return args[0].match(VString("M14ApiProvided")) ? td : VNull;
			})
		]);
		ctx("onTypeNotFound", [
			VBuiltin("third", args -> {
				calls.push("third");
				return VNull;
			})
		]);
		check(session.runTypeNotFound("M14ApiProvided").name == expected.provided
			&& calls.join("/") == expected.lookup, "first non-null definition");
		check(session.runTypeNotFound("Other") == null && calls.length == 5, "persistent lookup callbacks");
		final external = new MacroInterpSession(new hxhxmacrointerp.MacroInterpLoader([]));
		external.host.onTypeNotFound(_ -> td);
		check(external.runTypeNotFound("M14ApiProvided").name == expected.provided, "host-provided lookup");
		external.reset();
		check(external.runTypeNotFound("M14ApiProvided") == null, "lookup reset");
		final capped = new MacroInterpMemoryHost();
		for (_ in 0...4096)
			capped.onTypeNotFound(_ -> VNull);
		limited(() -> capped.onTypeNotFound(_ -> VNull));
		capped.fireTypeNotFound("A");
		limited(() -> capped.fireTypeNotFound("B"));
		testTypes(vm, expected.seen, expected.mapped, expected.subst, expected.mismatch, expected.iterOrder, expected.mapOrder);
		testCollections();
		trace("M14 macro APIs passed");
	}

	static function testTypes(vm:MacroTypedExprInterp, order:String, mapText:String, subText:String, arity:String, iterOrder:String, mapOrder:String) {
		function tools(name:String, args:Array<Value>)
			return invoke(vm, "TypeTools", name, args);
		final ref = Tree.cls("T");
		ref.get().kind = KTypeParameter([]);
		final param = TInst(ref, []);
		final string = encodeType(TInst(Tree.cls("String"), []));
		final params = parameters([{name: "T", t: param}]);
		final f = encodeType(TFun([{name: "x", opt: true, t: param}], TDynamic(param)));
		final seen = [];
		final visit = VBuiltin("visit", a -> {
			seen.push(switch a[0] {
				case VEnum(_, name, _, _, _): name;
				default: "nil";
			});
			return string;
		});
		function describe(t:Value):String {
			return switch t {
				case VEnum(_, "TInst", _, [VRef(r), _], _): switch r.get() {
						case VObject(m, _): hxhxmacrointerp.MacroInterpOps.render(m.get("name"));
						default: throw "bad type";
					};
				case VEnum(_, "TDynamic", _, [inner], _): "Dynamic<" + describe(inner) + ">";
				case VEnum(_, "TFun", _, [VArray([VObject(m, _)], _), ret], _):
					check(m.get("opt").match(VBool(true)) && m.get("name").match(VString("x")), "function argument");
					"(?x : " + describe(m.get("t")) + ") -> " + describe(ret);
				default: throw "unexpected type";
			}
		}
		tools("iter", [f, visit]);
		check(seen.join("/") == order, "type children");
		check(describe(tools("map", [f, visit])) == mapText, "type map");
		final sub = tools("applyTypeParameters", [f, params, arrayValue([string])]);
		check(describe(sub) == subText && describe(f) == "(?x : T) -> Dynamic<T>", "type substitution " + describe(sub));
		check(thrown(() -> tools("applyTypeParameters", [f, params, arrayValue([])])) == arity, "parameter arity");
		final lazy = encodeType(TLazy(() -> param));
		check(equal(tools("map", [lazy, visit]), string), "lazy child");
		final mono = encodeType(TMono(Tree.ref(param)));
		check(equal(tools("map", [mono, visit]), string), "bound mono");
		final open = encodeType(TMono(Tree.ref(null)));
		check(equal(tools("map", [open, visit]), open), "unbound mono");
		final constrainedParam = constrained();
		final bound = TMono(Tree.ref(constrainedParam));
		for (wrapped in [constrainedParam, TLazy(() -> constrainedParam), bound, TLazy(() -> bound)]) {
			final ps = parameters([{name: "T", t: wrapped}]);
			check(equal(tools("applyTypeParameters", [encodeType(constrainedParam), ps, arrayValue([string])]), string), "wrapped constrained parameter");
		}
		final deferred:Array<Value> = [];
		final loop = tag(TLazy(null), deferred);
		deferred.push(VBuiltin("cycle", _ -> loop));
		final cyclic = arrayValue([objectValue(["name" => VString("T"), "t" => loop])]);
		rejects(() -> tools("applyTypeParameters", [string, cyclic, arrayValue([string])]));
		final args:Array<Value> = [];
		final self = tag(TDynamic(null), args);
		args.push(self);
		seen.resize(0);
		tools("iter", [self, visit]);
		check(equal(tools("map", [self, visit]), self) && seen.length == 0, "recursive dynamic has no children");
		check(equal(tools("applyTypeParameters", [self, params, arrayValue([string])]), self), "recursive dynamic substitution");
		final other = Tree.cls("T");
		other.get().kind = KTypeParameter([]);
		other.get().pack = ["Elsewhere"];
		final shadow = encodeType(TInst(other, []));
		check(equal(tools("applyTypeParameters", [shadow, params, arrayValue([string])]), shadow), "parameter shadowing");
		final first = Tree.field("x");
		final second = Tree.field("y");
		final third = Tree.field("z");
		first.type = M14MacroTypedExprInterpSessionFixture.primitive("Int");
		second.type = M14MacroTypedExprInterpSessionFixture.primitive("Bool");
		third.type = param;
		final anon = encodeType(TAnonymous(Tree.ref({fields: [first, second, third], status: AClosed})));
		seen.resize(0);
		tools("iter", [anon, visit]);
		check(seen.join("/") == iterOrder, "anonymous iteration");
		seen.resize(0);
		final mapped = tools("map", [anon, visit]);
		check(seen.join("/") == mapOrder, "anonymous mapping order");
		function fieldTypes(t:Value):Array<Value> {
			final data = switch t {
				case VEnum(_, "TAnonymous", _, [VRef(r)], _): r.get();
				default: throw "anonymous type";
			};
			final fs = hxhxmacrointerp.MacroInterpTypedTools.member(data, "fields");
			return [
				for (field in hxhxmacrointerp.MacroInterpTypedTools.items(fs))
					hxhxmacrointerp.MacroInterpTypedTools.member(field, "type")
			];
		}
		check(fieldTypes(mapped).map(describe).join("/") == "String/String/String"
			&& describe(fieldTypes(anon)[2]) == "T", "anonymous fields");
		final abstractType = encodeType(first.type);
		check(!equal(tools("map", [abstractType, visit]), abstractType)
			&& equal(tools("map", [string, visit]), string), "empty parameters");
		seen.resize(0);
		tools("iter", [encodeType(TDynamic(null)), visit]);
		check(seen.join("/") == "nil", "null child");
		final nested = encodeType(TInst(Tree.cls("Container"), [param]));
		check(switch tools("applyTypeParameters", [nested, params, arrayValue([string])]) {
			case VEnum(_, "TInst", _, [_, VArray([v], _)], _): equal(v, string);
			default: false;
		}, "nominal type substitution");
		limited(() -> invoke(new MacroTypedExprInterp(null, 100, 1), "TypeTools", "map", [f, visit]));
		limited(() -> invoke(new MacroTypedExprInterp(null, 5), "TypeTools", "iter", [f, visit]));
	}

	static function testCollections() {
		final base = @:privateAccess new hxhxmacrointerp.MacroInterpClass("Hidden", null, null, true);
		rejects(() -> base.names(false));
		rejects(() -> base.names(true));
		final vm = new MacroTypedExprInterp();
		for (name in ["List", "StringMap", "IntMap", "ObjectMap", "EnumValueMap"]) {
			final miss = Tree.variable(1, TInst(Tree.cls("haxe.ds." + name), []));
			final hit = Tree.variable(2, TInst(Tree.cls("String"), []));
			final body = Tree.node(TThrow(Tree.str("ok")));
			final caught = Tree.node(TTry(body, [{v: miss, expr: Tree.str("wrong")}, {v: hit, expr: Tree.local(2)}]));
			check(vm.eval(caught).match(VString("ok")), name + " catch fallthrough");
		}
		final list = new hxhxmacrointerp.MacroInterpList();
		final data = Bytes.ofString("abc");
		list.add(bytesValue(data));
		final input = new hxhxmacrointerp.MacroInterpStreams.ByteSource(data, 1, 2);
		final out = new hxhxmacrointerp.MacroInterpStreams.ByteSink(false);
		out.data.writeByte(42);
		final copy = hxhxmacrointerp.MacroInterpSnapshot.snapshot([VInput(input), VList(list), VOutput(out)]);
		switch copy {
			case [VInput(i), VList(l), VOutput(o)]:
				i.bytes.set(1, 42);
				check(data.get(1) == 98 && l.first().match(VBytes(_, _)), "independent input");
				switch l.first() {
					case VBytes(b, _): check(b.get(1) == 42, "shared storage within snapshot");
					default: throw "bytes";
				}
				o.data.writeByte(5);
				check(o.data.length == 2 && out.data.length == 1 && out.data.getBytes().get(0) == 42, "independent writer");
			default:
				throw "stream snapshot";
		}
		final env = new MacroInterpEnv();
		env.bind(0, VList(list));
		for (_ in 0...100)
			list.add(VInt(1));
		for (method in ["map", "filter"]) {
			final expr = Tree.method(Tree.local(0), method, [Tree.fn([1], Tree.node(TConst(TBool(true))))]);
			limited(() -> new MacroTypedExprInterp(null, 50).eval(expr, env));
			limited(() -> new MacroTypedExprInterp(null, 1000, 1).eval(expr, env));
		}
	}
	#end
}
