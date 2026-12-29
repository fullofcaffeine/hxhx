#if !macro
import haxe.io.Bytes;
import haxe.macro.Type;
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpHostAdapter;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpTypeCodec;
import hxhxmacrointerp.MacroInterpTypedTools;
import hxhxmacrointerp.MacroInterpMacroError;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpSession;
import hxhxmacrointerp.MacroInterpLoader;
import hxhxmacrointerp.MacroInterpSnapshot;
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.rejects;
import M14MacroTypedExprInterpBridgeTest.limited;

/** Exercise both directions with mutable compiler-owned inputs on runtimes
	that have no active macro context. */
@:access(M14MacroTypedExprInterpObjectsTest)
@:access(hxhxmacrointerp.MacroTypedExprInterp)
class M14MacroTypedExprInterpAdapterTest {
	static function roundTrip() {
		final p = {file: "Bridge.hx", min: 3, max: 7};
		final source:Expr = {expr: EConst(CInt("42")), pos: p};
		final cls = Tree.cls("Cell");
		final t = TInst(cls, [TDynamic(null)]);
		final typed:TypedExpr = {expr: TBinop(OpAdd, Tree.num(2), Tree.num(3)), t: t, pos: p};
		final ct:ComplexType = TPath({pack: ["demo"], name: "Cell"});
		final field:Field = {name: "sample", kind: FVar(ct, source), pos: p};
		final td:TypeDefinition = {
			name: "Row",
			pack: ["demo"],
			pos: p,
			kind: TDClass(),
			fields: [field]
		};
		final imp:ImportExpr = {path: [{name: "Cell", pos: p}], mode: INormal};
		final saved:Map<String, Bytes> = [];
		final flags:Map<String, String> = [];
		final paths = ["src"];
		final directives = [];
		var output = "original";
		var definitions = 0;
		final host = new MacroInterpHostAdapter({
			define: (k, v) -> flags.set(k, v),
			defined: flags.exists,
			definedValue: flags.get,
			getDefines: () -> flags,
			currentPos: () -> p,
			getClassPath: () -> paths,
			resolvePath: f -> "src/" + f,
			addClassPath: path -> paths.push(path),
			setOutput: path -> output = path,
			getOutput: () -> output,
			getType: _ -> t,
			getModule: _ -> [t],
			getLocalType: () -> t,
			getLocalClass: () -> cls,
			getExpectedType: () -> null,
			getLocalModule: () -> "demo",
			getLocalMethod: () -> "run",
			getLocalVars: () -> ["x" => t],
			getLocalImports: () -> [imp],
			getBuildFields: () -> [field],
			parse: (_, pos) -> {
				pos.min = 8;
				return source;
			},
			parseInlineString: (_, pos) -> source,
			resolveType: (c, pos) -> {
				switch c {
					case TPath(path): path.pack.push("changed");
					default: throw "path";
				}
				return t;
			},
			typeToString: value -> switch value {
				case TInst(c, [_]): c.get().name;
				default: "wrong";
			},
			follow: (value, once) -> {
				switch value {
					case TInst(_, ts): ts.resize(0);
					default: throw "instance";
				}
				return value;
			},
			followWithAbstracts: (v, once) -> v,
			unify: (x, y) -> x.match(TInst(_, [_])) && y.match(TInst(_, [_])),
			toComplexType: _ -> ct,
			typeof: e -> {
				e.expr = EConst(CInt("7"));
				return t;
			},
			typeExpr: e -> typed,
			storeExpr: e -> {
				e.pos.min = 44;
				return source;
			},
			storeTypedExpr: e -> {
				check(e != typed && e.pos != typed.pos, "typed expression and position ownership");
				switch e.expr {
					case TBinop(OpAdd, left, {expr: TConst(TInt(3))}): left.expr = TBreak;
					default: throw "typed tree lost";
				}
				return source;
			},
			makeMonomorph: () -> TMono(Tree.ref(null)),
			defineType: (def, dep) -> {
				check(dep == "dep", "dependency");
				def.fields[0].name = "changed";
				definitions++;
			},
			defineModule: (path, types, imports, usings) -> {
				check(path == "m" && types[0].fields[0].name == "sample", "module field");
				imports[0].path.resize(0);
				usings[0].pack.push("changed");
				definitions++;
			},
			addResource: saved.set,
			getResources: () -> saved,
			keep: (_, ps, _) -> {
				ps.push("changed");
				directives.push("keep");
			},
			exclude: (_, _) -> directives.push("exclude"),
			include: (_, _, ignore, cp, _) -> {
				ignore.push("changed");
				cp.push("changed");
				directives.push("include");
			},
			addMetadata: (_, _, _, _) -> directives.push("meta"),
			addGlobalMetadata: (_, _, _, _, _) -> directives.push("global"),
			registerModuleDependency: (_, _) -> directives.push("dep"),
			info: (_, pos) -> {
				pos.min = 22;
				directives.push("info");
			},
			warning: (_, _) -> directives.push("warning")
		});
		host.define("mode", "ok");
		host.define("one-two_three");
		check(flags.get("one_two_three") == "1"
			&& host.defined("one-two-three")
			&& host.definedValue("one_two-three") == "1"
			&& host.getDefines().get("one-two-three") == "1",
			"define aliases and default");
		host.getDefines().clear();
		check(host.defined("mode") && host.definedValue("mode") == "ok", "defines");
		host.getClassPath().resize(0);
		host.addClassPath("lib");
		host.setOutput("new");
		check(host.getClassPath().join(",") == "src,lib" && host.resolvePath("a") == "src/a" && host.getOutput() == "new", "paths");
		final e = host.parse("42", p);
		final v = host.typeof(e);
		final copy = host.typeExpr(e);
		final result = host.storeTypedExpr(snapshotValue(copy));
		check(typed.expr.match(TBinop(_, {expr: TConst(TInt(2))}, _))
			&& decodeExpr(result).expr.match(EConst(CInt("42", _))), "typed child isolation");
		host.storeExpr(e);
		fields(result).clear();
		check(decodeExpr(e).pos.min == 3
			&& p.min == 3
			&& decodeExpr(host.parseInlineString("", p)).expr.match(EConst(CInt("42", _))), "syntax isolation");
		check(host.typeToString(v) == "Cell" && host.unify(host.getType("Cell"), host.getModule("m")[0]), "type projection");
		check(host.follow(v, true).match(VEnum(_, "TInst", _, [_, VArray([], _)], _))
			&& host.typeToString(v) == "Cell", "parameter ownership");
		final complex = host.toComplexType(host.followWithAbstracts(v, false));
		host.resolveType(complex, p);
		check(new hxhxmacrointerp.MacroInterpExprReader().complexType(complex).match(TPath({pack: ["demo"]})), "complex type ownership");
		check(host.makeMonomorph().match(VEnum(_, "TMono", _, _, _)) && host.getExpectedType().match(VNull), "optional types");
		check(host.typeToString(host.getLocalType()) == "Cell"
			&& host.typeToString(host.getLocalVars().get("x")) == "Cell"
			&& host.getLocalModule() == "demo"
			&& host.getLocalMethod() == "run",
			"locals");
		final ref = host.getLocalClass();
		switch ref {
			case VRef(r):
				fields(r.get()).set("name", VString("modified"));
				check(member(r.get(), "name").match(VString("Cell")) && cls.get().name == "Cell", "deferred class snapshots");
			default:
				throw "class ref";
		}
		final input = encodeTypeDefinition(td);
		final imports = host.getLocalImports();
		final usingPath = new hxhxmacrointerp.MacroInterpExprWriter().typePath({pack: ["demo"], name: "Cell"});
		host.defineType(input, "dep");
		host.defineModule("m", [input], imports, [usingPath]);
		check(definitions == 2
			&& decodeTypeDefinition(input).fields[0].name == "sample"
			&& items(member(imports[0], "path")).length == 1
			&& items(member(usingPath, "pack")).length == 1,
			"declaration snapshots");
		fields(host.getBuildFields()[0]).clear();
		check(decodeField(host.getBuildFields()[0]).name == "sample", "fresh build fields");
		try
			host.withBuildContext([], VNull, () -> {
				check(host.getBuildFields().length == 0 && host.getLocalClass().match(VNull), "temporary build");
				throw "leave";
			})
		catch (e:String)
			check(e == "leave", "build failure");
		check(host.getBuildFields().length == 1 && host.getLocalClass().match(VRef(_)), "restored build");
		final b = Bytes.ofString("abc");
		host.addResource("r", b);
		b.set(0, 0);
		host.getResources().get("r").set(1, 0);
		check(saved["r"].toString() == "abc", "resource boundaries");
		host.keep(null, paths, true);
		host.exclude("pkg", false);
		host.include("pkg", true, paths, paths, true);
		host.addMetadata("@:ok", "C", null, false);
		host.addGlobalMetadata("", "@:ok", true, true, false);
		host.registerModuleDependency("m", "dep");
		host.info("i", p);
		host.warning("w", p);
		check(paths.length == 2
			&& p.min == 3
			&& directives.join(",") == "keep,exclude,include,meta,global,dep,info,warning", "directive isolation");
		rejects(() -> new MacroInterpHostAdapter({}).getType("unknown"));
	}

	/** Stock 4.3.7 uses the third argument for the cause. The private
		diagnostic list is independently nullable, even on a caught error. */
	static function macroErrors() {
		final p = {file: "shed.hx", min: 2, max: 5};
		final branch = new Error("beam", p);
		final root = new Error("roof", p, branch);
		final leaf = new Error("nail", {file: "parts.hx", min: 9, max: 12});
		@:privateAccess root.childErrors = [branch, null, branch];
		@:privateAccess branch.childErrors = [leaf, root];
		@:privateAccess leaf.childErrors = [];
		final vm = new MacroTypedExprInterp(null, 500, 16, new MacroInterpHostAdapter({
			currentPos: () -> p,
			getType: _ -> throw new Error("wrapped", p, new haxe.Exception("cause")),
			typeof: _ -> throw root,
			typeExpr: _ -> throw root
		}));
		final cls = Tree.cls("haxe.macro.Error");
		final pos = Tree.builtin("haxe.macro.Context", "currentPos", []);
		final fresh = Tree.node(TNew(cls, [], [Tree.str("fresh"), pos]));
		final plain = Tree.node(TNew(Tree.cls("haxe.Exception"), [], [Tree.str("plain")]));
		function children(e:TypedExpr)
			return Tree.get(e, "childErrors");
		check(vm.eval(children(fresh)).match(VNull), "missing children");
		final e = Tree.local(1);
		final absent = Tree.node(TConst(TNull));
		check(vm.eval(Tree.block([
			Tree.let(1, Tree.node(TNew(cls, [], [absent, absent, absent]))),
			Tree.node(TArrayDecl([
				Tree.get(e, "message"),
				Tree.get(e, "pos"),
				Tree.method(e, "toString", []),
				Tree.builtin("Std", "string", [e]),
				children(e),
				Tree.get(e, "previous")
			]))
		])).match(VArray([VNull, VNull, VNull, VString("null"), VNull, VNull], _)), "explicit null error arguments");
		final caused = Tree.node(TNew(cls, [], [Tree.str("later"), pos, e]));
		check(vm.eval(Tree.block([Tree.let(1, plain), Tree.node(TBinop(OpEq, Tree.get(caused, "previous"), e))])).match(VBool(true)), "previous identity");
		// A host exception cannot be silently erased when importing a diagnostic.
		rejects(() -> vm.host.getType("Wrapped"));
		final items = Tree.node(TArrayDecl([absent, fresh]));
		rejects(() -> vm.eval(Tree.node(TNew(cls, [], [Tree.str("wrong"), pos, items]))));
		rejects(() -> vm.eval(Tree.get(fresh, "notAField")));
		rejects(() -> vm.eval(children(plain)));
		rejects(() -> vm.eval(Tree.get(plain, "notAField")));
		rejects(() -> vm.eval(Tree.node(TBinop(OpAssign, children(plain), items))));
		rejects(() -> vm.eval(Tree.node(TBinop(OpAssign, children(fresh), Tree.node(TArrayDecl([plain]))))));
		check(vm.eval(Tree.block([
			Tree.let(1, fresh),
			Tree.let(2, items),
			Tree.node(TBinop(OpAssign, children(e), Tree.local(2))),
			Tree.node(TArrayDecl([Tree.node(TBinop(OpEq, children(e), Tree.local(2))), children(e)]))
		])).match(VArray([VBool(true), VArray([VNull, VMacroError(_)], _)], _)), "assigned array identity and null child");
		final env = new hxhxmacrointerp.MacroInterpEnv();
		env.bind(2, encodeExpr({expr: EConst(CInt("8")), pos: p}));
		for (name in ["typeof", "typeExpr"]) {
			final query = Tree.builtin("haxe.macro.Context", name, [Tree.local(2)]);
			function first(error:TypedExpr)
				return Tree.node(TArray(children(error), Tree.num(0)));
			final child = first(e);
			final last = first(child);
			final inspect = Tree.node(TArrayDecl([
				Tree.get(e, "message"),
				Tree.method(child, "toString", []),
				Tree.get(last, "pos"),
				children(last),
				Tree.node(TBinop(OpEq, children(e), children(e))),
				children(e),
				Tree.node(TBinop(OpEq, e, Tree.node(TArray(children(child), Tree.num(1))))),
				Tree.node(TBinop(OpEq, child, Tree.node(TArray(children(e), Tree.num(2))))),
				Tree.node(TBinop(OpEq, child, Tree.get(e, "previous")))
			]));
			final caught = Tree.node(TTry(query, [{v: Tree.variable(1, TInst(cls, [])), expr: inspect}]));
			check(vm.eval(caught, env).match(VArray([
				VString("roof"),
				VString("beam"),
				VPosition({file: "parts.hx", min: 9, max: 12}),
				VArray([], _),
				VBool(true),
				VArray([VMacroError(_), VNull, VMacroError(_)], _),
				VBool(true),
				VBool(true),
				VBool(true)
			], _)), name);
		}
	}

	static function errors() {
		final p = {file: "call.hx", min: 1, max: 3};
		final diagnostics = [];
		final host = new MacroInterpHostAdapter({
			currentPos: () -> p,
			getType: _ -> null,
			getModule: _ -> null,
			define: (_, _) -> throw new haxe.macro.Error("define", p),
			getLocalModule: () -> throw new haxe.macro.Error("module", p),
			getLocalMethod: () -> throw "method",
			getLocalType: () -> throw new haxe.macro.Error("type", p),
			getLocalClass: () -> throw "class",
			getExpectedType: () -> throw "expected",
			getLocalImports: () -> throw new haxe.macro.Error("imports", p),
			getLocalVars: () -> throw "vars",
			getBuildFields: () -> throw new haxe.macro.Error("fields", p),
			addResource: (_, _) -> throw new haxe.macro.Error("resource", p),
			error: (msg, pos) -> diagnostics.push(msg),
			fatalError: (msg, pos) -> diagnostics.push(msg),
			parse: (_, pos) -> throw new haxe.macro.Error("syntax", pos)
		});
		final vm = new MacroTypedExprInterp(null, 10000, 64, host);
		function ctx(name:String, args:Array<TypedExpr>)
			return Tree.builtin("haxe.macro.Context", name, args);
		function attempt(body:TypedExpr)
			return vm.eval(Tree.node(TTry(body, [
				{v: Tree.variable(1, TInst(Tree.cls("String"), [])), expr: Tree.str("text")},
				{v: Tree.variable(2, TInst(Tree.cls("haxe.macro.Error"), [])), expr: Tree.str("macro")},
				{v: Tree.variable(3), expr: Tree.str("caught")}
			])));
		final pos = ctx("currentPos", []);
		check(attempt(ctx("getType", [Tree.str("Missing")])).match(VString("text")), "catch missing type");
		check(attempt(ctx("getModule", [Tree.str("Missing")])).match(VString("macro")), "catch missing module");
		check(attempt(ctx("parse", [Tree.str("?"), pos])).match(VString("macro")), "catch parse error");
		for (name in ["getLocalModule", "getLocalType", "getLocalImports", "getBuildFields"])
			check(attempt(ctx(name, [])).match(VString("macro")), name);
		for (name in ["getLocalClass", "getLocalMethod", "getLocalVars", "getExpectedType"])
			check(attempt(ctx(name, [])).match(VString("text")), name);
		check(attempt(Tree.builtin("haxe.macro.Compiler", "define", [Tree.str("k")])).match(VString("macro")), "define phase");
		final bytes = Tree.builtin("haxe.io.Bytes", "alloc", [Tree.num(0)]);
		check(attempt(ctx("addResource", [Tree.str(""), bytes])).match(VString("text")), "empty resource");
		check(attempt(ctx("addResource", [Tree.str("x"), bytes])).match(VString("macro")), "resource phase");
		for (name in ["error", "fatalError"]) {
			try {
				attempt(ctx(name, [Tree.str(name), pos]));
				throw "caught diagnostic";
			} catch (e:MacroInterpMacroError) {
				check(e.fatal == (name == "fatalError") && e.pos.min == 1, "diagnostic " + name);
			}
		}
		check(diagnostics.join(",") == "error,fatalError", "diagnostic callbacks");
	}

	static function projections() {
		final param = Tree.cls("T");
		param.get().kind = KTypeParameter([]);
		final field = Tree.field("x");
		field.type = TInst(param, []);
		final anon:Type = TAnonymous(Tree.ref({fields: [field], status: AClosed}));
		final string = TInst(Tree.cls("String"), []);
		function label(t:Type)
			return switch t {
				case TAnonymous(r): switch r.get().fields[0].type {
						case TInst(c, _): c.get().name;
						default: throw "field type";
					}
				case TInst(c, _): c.get().name;
				default: throw "unresolved type";
			}
		final host = new MacroInterpHostAdapter({
			getType: name -> name == "lazy" ? TLazy(() -> string) : anon,
			follow: (t, _) -> t,
			unify: (a, b) -> label(a) == label(b),
			typeToString: label,
			toComplexType: t -> TPath({
				pack: [],
				name: label(t)
			})
		});
		final vm = new MacroTypedExprInterp(null, 10000, 32, host);
		vm.eval(Tree.num(0));
		final original = host.getType("anon");
		final mapped = hxhxmacrointerp.MacroInterpTypeTraversal.visit(vm, original, VBuiltin("identity", args -> args[0]), true);
		final applied = hxhxmacrointerp.MacroInterpTypeTraversal.apply(vm, mapped, [objectValue(["t" => encodeType(field.type)])], [encodeType(string)]);
		check(host.typeToString(mapped) == "T" && host.typeToString(original) == "T", "identity field");
		for (value in [snapshotValue(applied), host.getType("lazy")]) {
			check(host.typeToString(host.follow(value, false)) == "String"
				&& host.unify(value, encodeType(string))
				&& new hxhxmacrointerp.MacroInterpExprReader().complexType(host.toComplexType(value)).match(TPath({
					name: "String"
				})), "mapped type");
		}
		// Both compiler references and plain standalone references must own
		// the callback's result before control returns to its caller.
		switch original {
			case VEnum(owner, "TAnonymous", index, [VRef(ref)], _):
				final plain = enumInstance(owner, "TAnonymous", index, [VRef(Tree.ref(ref.get()))]);
				for (input in [original, plain]) {
					final fn = encodeType(TFun([{name: "arg", opt: false, t: string}], string));
					function args(t:Value)
						return switch t {
							case VEnum(_, "TFun", _, [VArray(a, _), _], _): a;
							default: throw "expected function type";
						}
					final sharedArgs = args(fn);
					final result = hxhxmacrointerp.MacroInterpMacroApi.invoke(vm, "haxe.macro.TypeTools", "map", [input, VBuiltin("replace", _ -> fn)]);
					sharedArgs.resize(0);
					function readArgs()
						return switch result {
							case VEnum(_, "TAnonymous", _, [VRef(r)], _): args(member(items(member(r.get(), "fields"))[0], "type"));
							default: throw "expected mapped anonymous type";
						}
					check(readArgs().length == 1, "mapped arguments captured before caller mutation");
					readArgs().resize(0);
					check(readArgs().length == 1, "fresh mapped arguments on each read");
				}
			default:
				throw "expected anonymous type";
		}
	}

	static function limits() {
		final callbacks:Array<() -> Void> = [];
		final host = new MacroInterpHostAdapter({
			onAfterInitMacros: cb -> callbacks.push(cb),
			onAfterTyping: cb -> callbacks.push(() -> cb([])),
			onGenerate: (cb, _) -> callbacks.push(() -> cb([])),
			onAfterGenerate: cb -> callbacks.push(cb),
			onTypeNotFound: cb -> callbacks.push(() -> {
				cb("missing");
			})
		});
		var count = 0;
		for (i in 0...4096)
			switch i % 5 {
				case 0:
					host.onAfterInitMacros(() -> count++);
				case 1:
					host.onAfterTyping(_ -> count++);
				case 2:
					host.onGenerate(_ -> count++, false);
				case 3:
					host.onAfterGenerate(() -> count++);
				case _:
					host.onTypeNotFound(_ -> {
						count++;
						return VNull;
					});
			}
		limited(() -> host.onAfterInitMacros(() -> {}));
		for (cb in callbacks)
			cb();
		for (cb in callbacks.slice(0, 5))
			limited(cb);
		check(count == 4096, "external invocation limit");
		var external:() -> Void = null;
		final mixed = new MacroInterpHostAdapter({onAfterInitMacros: cb -> external = cb});
		mixed.onAfterInitMacros(() -> {});
		for (_ in 0...4095)
			mixed.onAfterGenerate(() -> {});
		limited(() -> mixed.onAfterGenerate(() -> {}));
		mixed.fireAfterGenerate();
		external();
		limited(external);
		for (fatal in [false, true]) {
			var generated = false;
			final p = Tree.num(0).pos;
			var vm:MacroTypedExprInterp = null;
			var adapter:MacroInterpHostAdapter = null;
			var reports = 0;
			function abort(msg:String, pos:Position) {
				reports++;
				check(!vm.inEntry && vm.callDepth == 0 && vm.initDepth == 0, "diagnostic must unwind before host abort");
				final cls = vm.program.find("FailInit");
				check(@:privateAccess cls.state.match(Uninitialized) && !cls.statics.exists("run"), "initializer rollback before host abort");
				check(@:privateAccess (!adapter.building && adapter.local.build == null), "build restored before host abort");
				if (fatal)
					throw "host abort";
			}
			var deferred:() -> Void = null;
			adapter = new MacroInterpHostAdapter({
				error: abort,
				fatalError: abort,
				currentPos: () -> p,
				onAfterInitMacros: cb -> deferred = cb
			});
			adapter.onAfterGenerate(() -> generated = true);
			final name = fatal ? "fatalError" : "error";
			final body = Tree.builtin("haxe.macro.Context", name, [Tree.str("failed"), Tree.builtin("haxe.macro.Context", "currentPos", [])]);
			final init = Tree.cls("FailInit");
			init.get().statics.get().push(Tree.field("run", Tree.fn([], Tree.num(1))));
			init.get().init = Tree.fn([], body);
			final build = Tree.cls("FailBuild");
			build.get().statics.get().push(Tree.field("run", Tree.fn([], body)));
			final session = new MacroInterpSession(new MacroInterpLoader([TInst(init, []), TInst(build, [])]), {
				makeHost: () -> adapter,
				maxSteps: 1000,
				maxCallDepth: 3
			});
			vm = @:privateAccess session.vm;
			function fails(invoke:() -> Void) {
				final before = reports;
				try {
					invoke();
					throw "diagnostic returned";
				} catch (e:MacroInterpMacroError)
					check(!fatal, "returned host")
				catch (s:String)
					check(fatal && s == "host abort", s);
				check(reports == before + 1, "exactly one diagnostic");
			}
			fails(() -> vm.eval(Tree.call(Tree.fn([], body), [])));
			fails(() -> session.runBuildMacro("FailBuild", "run", [], VNull));
			fails(() -> session.runBuildMacro("FailInit", "run", [], VNull));
			fails(() -> session.runInitMacro("FailInit", "run", []));
			fails(() -> session.runExprMacro("FailInit", "run", []));
			fails(() -> vm.eval(Tree.staticField(init, "run")));
			vm.eval(Tree.builtin("haxe.macro.Context", "onAfterInitMacros", [Tree.fn([], body)]));
			fails(deferred);
			adapter.fireAfterGenerate();
			check(!generated && vm.callDepth == 0, "failed generation");
			final nested = VNative("nested", (runtime, _) -> runtime.callback(VBuiltin("depth", _ -> VInt(runtime.callDepth)), []));
			check(vm.callback(nested, []).match(VInt(2)) && vm.callDepth == 0, "reentrant depth after error");
		}
	}

	static function events() {
		final order = [];
		var init:() -> Void = null;
		var after:() -> Void = null;
		var typing:Array<ModuleType>->Void = null;
		var generating:Array<Type>->Void = null;
		var miss:String->Null<TypeDefinition> = null;
		final host = new MacroInterpHostAdapter({
			onAfterInitMacros: cb -> init = cb,
			onAfterTyping: cb -> typing = cb,
			onAfterGenerate: cb -> after = cb,
			onGenerate: (cb, persistent) -> {
				check(!persistent, "generation flag");
				generating = cb;
			},
			onTypeNotFound: cb -> miss = cb
		});
		final cls = Tree.cls("Event");
		final td = encodeTypeDefinition({
			name: "Event",
			pack: [],
			kind: TDClass(),
			fields: [],
			pos: Tree.num(0).pos
		});
		host.onAfterInitMacros(() -> order.push("init"));
		host.onAfterTyping(batch -> {
			check(batch[0].match(VEnum(_, "TClassDecl", _, [VRef(_)], _)), "module callback");
			batch.resize(0);
			order.push("typing");
		});
		host.onGenerate(batch -> {
			switch batch[0] {
				case VEnum(_, "TInst", _, [_, VArray(a, _)], _): a.resize(0);
				default: throw "type callback";
			}
			order.push("generation");
		}, false);
		host.onAfterGenerate(() -> order.push("after"));
		host.onTypeNotFound(name -> name == "Event" ? td : VNull);
		check(miss("Other") == null, "type miss");
		miss("Event").fields.push({name: "x", pos: Tree.num(0).pos, kind: FVar(null, null)});
		check(miss("Event").fields.length == 0, "type definition callback isolation");
		final modules = [TClassDecl(cls)];
		final params = [TDynamic(null)];
		init();
		typing(modules);
		generating([TInst(cls, params)]);
		after();
		check(params.length == 1 && modules.length == 1 && order.join(",") == "init,typing,generation,after", "compiler lifecycle");
		final session = new MacroInterpSession(new MacroInterpLoader([]), {makeHost: () -> new MacroInterpHostAdapter({})});
		session.host.onAfterTyping(batch -> order.push("local"));
		session.runAfterTyping([]);
		check(order.pop() == "local", "session lifecycle");
	}

	public static function run() {
		roundTrip();
		projections();
		limits();
		macroErrors();
		errors();
		events();
		trace("M14 standalone compiler callbacks passed");
	}
}
#end
