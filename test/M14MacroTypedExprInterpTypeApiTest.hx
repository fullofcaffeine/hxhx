import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpMacroError;
import hxhxmacrointerp.MacroInterpControl;
import hxhxmacrointerp.MacroInterpTypeCodec;
import hxhxmacrointerp.MacroInterpEnv;
#if macro
import haxe.macro.Context;
#end
#if !macro
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.rejects;
import M14MacroTypedExprInterpBridgeTest.limited;
#end

private typedef Id<T> = T;

private abstract ResolverSample(Int) from Int to Int {
	@:op(a.b)
	public function readField(name:String):String
		return name;

	@:op(a.b)
	public function writeField(name:String, value:String):String
		return name + "=" + value;
}

/** Exercise the same host operations and failure paths in eval and in standalone JS. */
@:access(M14MacroTypedExprInterpObjectsTest)
@:access(M14MacroTypedExprInterpSyntaxTest)
class M14MacroTypedExprInterpTypeApiTest {
	/** Have the real typer resolve Context, Ref, MetaAccess and the error filter.
		Context is eval-only. The standalone cases below also run under Node. */
	static macro function authored():Expr {
		// Macro-only methods are unavailable to the ordinary JS typer. Type
		// a function against their signatures, then bind its two parameters
		// to the VM's actual static namespaces on both compilation targets.
		final typed = Context.typeExpr(macro function(ctx:{
			function typeof(e:haxe.macro.Expr):haxe.macro.Type;
			function unify(a:haxe.macro.Type, b:haxe.macro.Type):Bool;
			function toComplexType(t:haxe.macro.Type):haxe.macro.Expr.ComplexType;
		}, tools:{
			function follow(t:haxe.macro.Type):haxe.macro.Type;
			function getClass(t:haxe.macro.Type):haxe.macro.Type.ClassType;
			function findField(c:haxe.macro.Type.ClassType, name:String):haxe.macro.Type.ClassField;
			function toString(t:haxe.macro.Type):String;
		}, e:haxe.macro.Expr) {
			final t = ctx.typeof(e);
			final followed = tools.follow(t);
			final field = tools.findField(tools.getClass(followed), "length");
			return if (ctx.unify(t, followed)) switch ctx.toComplexType(t) {
				case TPath(path): tools.toString(t) + "/" + path.name + "/" + field.name;
				default: "bad path";
			} else "mismatch";
		});
		final input = macro "ok";
		final string = Context.typeof(input);
		final host = new MacroInterpMemoryHost({
			typeof: e -> encodeType(Context.typeof(decodeExpr(e))),
			follow: (t, _) -> t,
			typeToString: t -> switch t {
				case VEnum(_, "TInst", _, [VRef(r), _], _): r.toString();
				default: throw "expected instance";
			},
			unify: (a, b) -> a.match(VEnum(_, "TInst", _, _, _)) && b.match(VEnum(_, "TInst", _, _, _)),
			toComplexType: _ -> new hxhxmacrointerp.MacroInterpExprWriter().complexType(Context.toComplexType(string))
		});
		final env = new MacroInterpEnv();
		final body = switch typed.expr {
			case TFunction(fn):
				env.bind(fn.args[0].v.id, VClass("haxe.macro.Context"));
				env.bind(fn.args[1].v.id, VClass("haxe.macro.TypeTools"));
				env.bind(fn.args[2].v.id, encodeExpr(input));
				fn.expr;
			default: throw "expected typed query function";
		}
		if (!new MacroTypedExprInterp(null, 10000, 32, host).eval(body, env).match(VString("String/String/length")))
			throw "typed type tools";
		// Feed actual applied types to the VM. Only the compiler knows how to
		// substitute the argument of Id or unwrap the nullable abstract.
		for (ct in [macro :Null<String>, macro :Id<String>]) {
			final applied = Context.resolveType(ct, Context.currentPos());
			final arg = encodeType(applied);
			final host = new MacroInterpMemoryHost({
				follow: (t, once) -> {
					if (once || t != arg)
						throw "expected full follow of the original type";
					return encodeType(Context.follow(applied));
				}
			});
			final lookup = Context.typeExpr(macro function(tools:{
				function getClass(t:haxe.macro.Type):haxe.macro.Type.ClassType;
			}, t:haxe.macro.Type) return tools.getClass(t).name);
			final vm = new MacroTypedExprInterp(null, 10000, 32, host);
			switch lookup.expr {
				case TFunction(fn):
					final env = new MacroInterpEnv();
					env.bind(fn.args[0].v.id, VClass("haxe.macro.TypeTools"));
					env.bind(fn.args[1].v.id, arg);
					if (!vm.eval(fn.expr, env).match(VString("String")))
						throw "applied type declaration";
				default:
					throw "expected declaration lookup";
			}
		}
		// Real Haxe 4.3.7 abstracts with @:op(a.b) field resolvers supply a
		// Ref<ClassField> at runtime in eval for resolve and resolveWrite.
		// Verify both a local read/write resolver abstract and stdlib Access.
		final resolverType = encodeType(Context.resolveType(macro :ResolverSample, Context.currentPos()));
		final resolverLookup = Context.typeExpr(macro function(t:haxe.macro.Type) {
			return switch t {
				case TAbstract(r, _):
					final a = r.get();
					a.name + "/" + a.resolve.name + "/" + a.resolveWrite.name;
				default:
					"bad";
			}
		});
		switch resolverLookup.expr {
			case TFunction(fn):
				final env = new MacroInterpEnv();
				env.bind(fn.args[0].v.id, resolverType);
				if (!new MacroTypedExprInterp(null, 10000, 32, host).eval(fn.expr, env).match(VString("ResolverSample/readField/writeField")))
					throw "abstract resolver encoding";
			default:
				throw "expected resolver lookup";
		}
		final xmlAccess = encodeType(Context.getType("haxe.xml.Access"));
		final xmlLookup = Context.typeExpr(macro function(t:haxe.macro.Type) {
			return switch t {
				case TAbstract(r, _): r.get().name;
				default: "bad";
			}
		});
		switch xmlLookup.expr {
			case TFunction(fn):
				final env = new MacroInterpEnv();
				env.bind(fn.args[0].v.id, xmlAccess);
				if (!new MacroTypedExprInterp(null, 10000, 32, host).eval(fn.expr, env).match(VString("Access")))
					throw "haxe.xml.Access abstract encoding";
			default:
				throw "expected xml access lookup";
		}
		if (Context.defined("eval")) {
			final pos = Context.currentPos();
			final cls = switch Context.getType("String") {
				case TInst(c, _): encodeClassRef(c);
				default: throw "expected String class";
			}
			final host = new MacroInterpMemoryHost({
				pos: Context.getPosInfos(pos),
				localClass: cls,
				buildFields: [encodeField({name: "item", kind: FVar(null), pos: pos})],
				typeof: e -> encodeType(Context.typeof(decodeExpr(e)))
			});
			final vm = new MacroTypedExprInterp(null, 10000, 32, host);
			final build = Context.typeExpr(macro {
				final cls = haxe.macro.Context.getLocalClass().get();
				final fields = haxe.macro.Context.getBuildFields();
				if (cls.fields.get().length > 0 && !cls.meta.has(":skip") && cls.meta.extract(":skip").length == 0)
					fields[0].name = cls.pack.join(".") + cls.name + fields[0].name;
				fields;
			});
			switch vm.eval(build) {
				case VArray([f], _) if (decodeField(f).name == "Stringitem"):
				default:
					throw "typed build body";
			}
			final query = Context.typeExpr(macro {
				final e:haxe.macro.Expr = {expr: EConst(CString("ok")), pos: haxe.macro.Context.currentPos()};
				switch haxe.macro.Context.typeof(e) {
					case TInst(c, _): c.get().name;
					default: "bad type";
				}
			});
			if (!vm.eval(query).match(VString("String")))
				throw "typed expression body";
			final definitions = Context.typeExpr(macro {
				final td:haxe.macro.Expr.TypeDefinition = {
					pack: ["sample"],
					name: "Box",
					kind: TDClass(),
					fields: [],
					pos: haxe.macro.Context.currentPos()
				};
				haxe.macro.Context.defineType(td);
				haxe.macro.Context.defineModule("sample.Box", [td]);
			});
			vm.eval(definitions);
			if (host.definedTypes[0].td.name != "Box"
				|| !host.definedModules[0].types[0].kind.match(TDClass(null, null, null, null, null)))
				throw "typed definition calls";
			final missing = Context.typeExpr(macro try {
				haxe.macro.Context.getType("Missing");
				"unexpected";
			} catch (e:haxe.macro.Error) {
				"wrong catch";
			} catch (e:String) {
				e;
			});
			if (!vm.eval(missing).match(VString("Type not found 'Missing'")))
				throw "typed lookup failure";
			final missingModule = Context.typeExpr(macro try {
				haxe.macro.Context.getModule("Missing");
				"unexpected";
			} catch (e:String) {
				"wrong catch";
			} catch (e:haxe.macro.Error) {
				Std.isOfType(e, haxe.macro.Error) ? e.toString() : "wrong type";
			});
			if (!vm.eval(missingModule).match(VString("Type not found : Missing")))
				throw "typed module failure";
			final current = Context.getLocalClass();
			final live = new MacroTypedExprInterp(null, 10000, 32, new MacroInterpMemoryHost({
				pos: Context.getPosInfos(pos),
				localClass: encodeClassRef(current)
			}));
			final mutate = Context.typeExpr(macro {
				final r = haxe.macro.Context.getLocalClass();
				final a = r.get();
				a.name = "changed";
				a.meta.add(":probe", [], haxe.macro.Context.currentPos());
				r.get().name != "changed" && haxe.macro.Context.getLocalClass().get().meta.has(":probe");});
			if (!live.eval(mutate).match(VBool(true)) || !current.get().meta.has(":probe"))
				throw "typed live metadata";
			live.eval(Context.typeExpr(macro haxe.macro.Context.getLocalClass().get().meta.remove(":probe")));
			if (current.get().meta.has(":probe"))
				throw "typed metadata removal";
		}
		return macro {};
	}

	#if !macro
	static final p = {file: "types", min: 4, max: 8};

	static function context(name:String, args:Array<TypedExpr>)
		return Tree.builtin("haxe.macro.Context", name, args);

	static function regressions() {
		final shared:Array<MacroInterpValue> = [];
		final tags = [
			for (a in [APublic, AStatic])
				enumInstance("haxe.macro.Access", a.getName(), a.getIndex(), shared)
		];
		final copy = hxhxmacrointerp.MacroInterpSnapshot.snapshot(tags);
		check(arrayValue(copy).match(VArray([VEnum(_, "APublic", _, [], _), VEnum(_, "AStatic", _, [], _)], _)), "shared empty arguments");

		final id:Expr = {expr: EConst(CIdent("x")), pos: p};
		final empty:Expr = {expr: ESwitch(id, [], {expr: null, pos: p}), pos: p};
		check(decodeExpr(encodeExpr(empty)).expr.match(ESwitch(_, [], {expr: null, pos: {min: 4}})), "positioned empty default");
		final host = new MacroInterpMemoryHost({pos: p, parser: (_, at) -> throw new MacroInterpMacroError("Unexpected +", at, false)});
		final err = Tree.variable(1, TInst(Tree.cls("haxe.macro.Error"), []));
		final parse = context("parse", [Tree.str("var +"), context("currentPos", [])]);
		final caught = Tree.node(TTry(parse, [{v: err, expr: Tree.method(Tree.local(1), "toString", [])}]));
		check(new MacroTypedExprInterp(null, 100, 8, host).eval(caught).match(VString("Unexpected +")), "macro error toString");

		final t = TPath({name: "X", pack: []});
		final writer = new hxhxmacrointerp.MacroInterpExprWriter();
		final leaf = writer.complexType(t);
		function tag(kind:EnumValue, args:Array<MacroInterpValue>)
			return enumInstance(Type.getEnumName(Type.getEnum(kind)), kind.getName(), kind.getIndex(), args);
		function nested(shape:Int, depth:Int) {
			var v = leaf;
			for (_ in 0...depth)
				v = switch shape {
					case 0: tag(ComplexType.TFunction([], t), [arrayValue([]), v]);
					case 1: tag(ComplexType.TFunction([], t), [arrayValue([v]), leaf]);
					case 2:
						final f = objectValue([
							"name" => VString("x"),
							"pos" => encodePosition(p),
							"kind" => tag(haxe.macro.Expr.FieldType.FVar(t), [v, VNull])
						]);
						tag(ComplexType.TAnonymous([]), [arrayValue([f])]);
					default:
						final path = objectValue([
							"name" => VString("Box"),
							"pack" => arrayValue([]),
							"params" => arrayValue([tag(TPType(t), [v])])
						]);
						tag(t, [path]);
				}
			return v;
		}
		for (shape in 0...4) {
			try {
				new hxhxmacrointerp.MacroInterpExprReader().complexType(nested(shape, 520));
				throw "deep type accepted";
			} catch (error:hxhxmacrointerp.MacroInterpUnsupportedError) {
				check(error.message == "Cyclic or deeply nested macro syntax", "specific type depth error");
			}
			// Leave the final call slot for the native reader at depth 64.
			final env = new MacroInterpEnv();
			env.bind(1, nested(shape, 100));
			var call = context("resolveType", [Tree.local(1), context("currentPos", [])]);
			for (_ in 0...63)
				call = Tree.call(Tree.fn([], call), []);
			try {
				new MacroTypedExprInterp(null, 10000, 64, host).eval(call, env);
				throw "deep type accepted at maximum call depth";
			} catch (error:hxhxmacrointerp.MacroInterpUnsupportedError) {
				check(error.message == "Cyclic or deeply nested macro syntax", "type limit at maximum call depth");
			}
		}
	}

	/** The compiler drains each phase in order. Only a reported, nonfatal error
		leaves sibling callbacks runnable. An uncaught throw escapes the phase. */
	static function generation() {
		final host = new MacroInterpMemoryHost();
		final log = [];
		host.onGenerate(_ -> {
			log.push("p");
			host.onGenerate(_ -> log.push("p2"), true);
			host.onGenerate(_ -> log.push("n2"), false);
		}, true);
		host.onGenerate(_ -> {
			log.push("n");
			host.onGenerate(_ -> log.push("too late"), true);
			host.onGenerate(_ -> log.push("n3"), false);
		}, false);
		host.onAfterGenerate(() -> {
			log.push("a");
			host.onAfterGenerate(() -> log.push("a2"));
		});
		host.fireGenerate([]);
		host.fireAfterGenerate();
		check(log.join("/") == "p/p2/n/n2/n3/a/a2", "phase-local callback registration");
		final failed = new MacroInterpMemoryHost();
		failed.onAfterGenerate(() -> throw "after generation ran following an earlier error");
		try {
			new MacroTypedExprInterp(null, 100, 8, failed).eval(context("error", [Tree.str("earlier"), context("currentPos", [])]));
			throw "expected error";
		} catch (e:MacroInterpMacroError) {
			check(!e.fatal && failed.diagnostics.length == 1, "error before generation");
		}
		failed.fireGenerate([]);
		failed.fireAfterGenerate();
		for (phase in ["onGenerate", "onAfterGenerate"]) {
			for (mode in ["error", "fatalError", "throw"]) {
				final h = new MacroInterpMemoryHost();
				final vm = new MacroTypedExprInterp(null, 100, 8, h);
				final fail = mode == "throw" ? Tree.node(TThrow(Tree.str("raised"))) : context(mode, [Tree.str("failed"), context("currentPos", [])]);
				vm.eval(context(phase, [Tree.fn(phase == "onGenerate" ? [1] : [], fail)]));
				var sibling = false;
				var after = false;
				h.onGenerate(_ -> sibling = true, false);
				h.onAfterGenerate(() -> after = true);
				var outcome = "done";
				try {
					h.fireGenerate([]);
					h.fireAfterGenerate();
				} catch (e:MacroInterpMacroError) {
					outcome = e.fatal ? "fatalError" : "error";
				} catch (signal:MacroInterpControl) {
					if (!signal.kind.match(ThrowSignal(VString("raised"))))
						throw signal;
					outcome = "throw";
				}
				check(outcome == (mode == "error" ? "done" : mode)
					&& sibling == (mode == "error" || phase == "onAfterGenerate")
					&& after == (mode == "error" && phase == "onAfterGenerate")
					&& h.diagnostics.length == (mode == "throw" ? 0 : 1),
					phase
					+ "/"
					+ mode);
			}
			final looping = new MacroInterpMemoryHost();
			function again()
				looping.onAfterGenerate(again);
			function generate(_:Array<MacroInterpValue>)
				looping.onGenerate(generate, true);
			if (phase == "onGenerate") {
				looping.onGenerate(generate, true);
				limited(() -> looping.fireGenerate([]));
			} else {
				looping.onAfterGenerate(again);
				limited(looping.fireAfterGenerate);
			}
		}
	}

	static function definitions() {
		final path:TypePath = {pack: ["demo"], name: "Base"};
		final ct = TPath(path);
		final field:Field = {
			name: "x",
			pos: p,
			kind: FVar(ct),
			access: [APublic, AStatic]
		};
		final kinds:Array<TypeDefKind> = [
			TDClass(path, [path], false, true, false),
			TDClass(),
			TDEnum,
			TDStructure,
			TDAlias(ct),
			TDAbstract(ct, [AbEnum, AbFrom(ct), AbTo(ct)], [ct], [ct]),
			TDField(field.kind, [AStatic])
		];
		final td:TypeDefinition = {
			pack: ["demo"],
			name: "Created",
			doc: "sample",
			pos: p,
			isExtern: false,
			meta: [{name: ":tag", pos: p}],
			params: [{name: "A", constraints: [ct]}],
			kind: TDEnum,
			fields: [field]
		};
		for (kind in kinds) {
			td.kind = kind;
			check(M14MacroTypedExprInterpSyntaxTest.sameSyntax(td, decodeTypeDefinition(encodeTypeDefinition(td))), kind.getName());
		}
		td.kind = TDClass();
		final host = new MacroInterpMemoryHost();
		final other = new MacroInterpMemoryHost();
		final vm = new MacroTypedExprInterp(null, 10000, 32, host);
		final env = new MacroInterpEnv();
		final writer = new hxhxmacrointerp.MacroInterpExprWriter();
		env.bind(1, encodeTypeDefinition(td));
		env.bind(2, writer.importExpr({path: [{name: "Base", pos: p}], mode: IAsName("B")}));
		env.bind(3, writer.typePath(path));
		vm.eval(context("defineType", [Tree.local(1), Tree.str("demo.Source")]), env);
		vm.eval(context("defineModule", [
			            Tree.str("demo.Generated"), Tree.node(TArrayDecl([Tree.local(1)])),
			Tree.node(TArrayDecl([Tree.local(2)])), Tree.node(TArrayDecl([Tree.local(3)]))
		]), env);
		vm.eval(Tree.node(TBinop(OpAssign, Tree.get(Tree.local(1), "name"), Tree.str("mutated"))), env);
		final d = host.definedTypes[0];
		final m = host.definedModules[0];
		check(d.moduleDependency == "demo.Source" && d.td.name == "Created" && d.td.fields[0].access[1] == AStatic, "type definition snapshot");
		check(m.modulePath == "demo.Generated"
			&& m.types[0].name == "Created"
			&& m.imports[0].mode.match(IAsName("B"))
			&& m.usings[0].name == "Base"
			&& other.definedModules.length == 0
			&& other.definedTypes.length == 0,
			"module snapshot");
		vm.eval(context("defineType", [Tree.local(1)]), env);
		vm.eval(context("defineModule", [Tree.str("demo.More"), Tree.node(TArrayDecl([]))]), env);
		check(host.definedTypes[1].moduleDependency == null
			&& host.definedModules[1].imports == null
			&& host.definedModules[1].usings == null,
			"optional dependencies");
		rejects(() -> vm.eval(context("defineType", [Tree.str("bad")])));
		rejects(() -> vm.eval(context("defineModule", [Tree.str("bad"), Tree.node(TArrayDecl([Tree.local(1), Tree.num(0)]))]), env));
		check(host.definedModules.length == 2 && host.definedTypes.length == 2, "atomic definitions");
	}

	static function tools(name:String, args:Array<TypedExpr>)
		return Tree.builtin("haxe.macro.TypeTools", name, args);

	static function queries() {
		final base = Tree.cls("Base");
		base.get().fields.get().push(Tree.field("inherited"));
		base.get().statics.get().push(Tree.field("inheritedStatic"));
		final cls = Tree.cls("Box", base);
		final c = cls.get();
		c.pack.push("demo");
		c.fields.get().push(Tree.field("value"));
		c.statics.get().push(Tree.field("make"));
		final meta:Metadata = [{name: ":tag", pos: p, params: [{expr: EConst(CInt("5")), pos: p}]}];
		c.meta = {
			get: () -> meta,
			has: key -> Lambda.exists(meta, entry -> entry.name == key),
			extract: key -> meta.filter(entry -> entry.name == key),
			add: (name, params, pos) -> meta.unshift({
				name: name,
				params: params,
				pos: pos
			}),
			remove: key -> {
				for (entry in meta.copy())
					if (entry.name == key)
						meta.remove(entry);
			}
		};
		final t = encodeType(TInst(cls, []));
		final writer = new hxhxmacrointerp.MacroInterpExprWriter();
		final ct = writer.complexType(TPath({pack: ["demo"], name: "Box"}));
		final e = encodeExpr({expr: EConst(CIdent("item")), pos: p});
		final log = [];
		final imports = [writer.importExpr({path: [{name: "Box", pos: p}], mode: INormal})];
		final host = new MacroInterpMemoryHost({
			pos: p,
			localClass: encodeClassRef(cls),
			localType: t,
			expectedType: t,
			localImports: imports,
			buildFields: [encodeField({name: "item", kind: FVar(null), pos: p})],
			localVars: ["item" => t],
			types: ["demo.Box" => t],
			modules: ["demo" => [t]],
			typeof: v -> decodeExpr(v).expr.match(EConst(CIdent("item"))) ? t : throw "wrong expression",
			resolveType: (v, pos) -> new hxhxmacrointerp.MacroInterpExprReader().complexType(v).match(TPath({
				name: "Box"
			})) && pos.min == 4 ? t : throw "wrong type",
			follow: (value, once) -> {
				log.push("f" + once);
				value;
			},
			followWithAbstracts: (value, once) -> {
				log.push("a" + once);
				value;
			},
			unify: (a, b) -> a.match(VEnum(_, "TInst", _, _, _)) && b.match(VEnum(_, "TInst", _, _, _)),
			toComplexType: _ -> ct,
			typeToString: v -> v.match(VEnum("haxe.macro.Type", "TInst", _, _, _)) ? "demo.Box" : throw "wrong argument"
		});
		final vm = new MacroTypedExprInterp(null, 10000, 32, host);
		final env = new MacroInterpEnv();
		env.bind(1, e);
		env.bind(2, ct);
		final local = context("getLocalClass", []);
		final get = Tree.method(local, "get", []);
		final name = Tree.str("demo.Box");
		final actual = context("typeof", [Tree.local(1)]);
		final expected = context("getExpectedType", []);
		final resolved = context("resolveType", [Tree.local(2), context("currentPos", [])]);
		final lookup = context("getType", [name]);
		final vars = context("getLocalVars", []);
		final module = context("getModule", [Tree.str("demo")]);
		final first = (xs:TypedExpr) -> Tree.node(TArray(xs, Tree.num(0)));
		final classOf = (value:TypedExpr) -> tools("getClass", [value]);
		for (source in [
			actual,
			expected,
			resolved,
			lookup,
			context("getLocalType", []),
			Tree.method(vars, "get", [Tree.str("item")]),
			first(module)
		]) {
			final box = classOf(source);
			check(vm.eval(Tree.get(box, "name"), env).match(VString("Box")), "class query");
			vm.eval(Tree.node(TBinop(OpAssign, Tree.get(box, "name"), Tree.str("changed"))), env);
			check(vm.eval(Tree.get(box, "name"), env).match(VString("Box")), "class snapshot");
		}
		check(vm.eval(Tree.method(local, "toString", [])).match(VString("fixture")), "ref printer");
		check(vm.eval(first(Tree.get(get, "pack"))).match(VString("demo")), "package");
		final fields = Tree.method(Tree.get(get, "fields"), "get", []);
		vm.eval(Tree.method(fields, "pop", []));
		check(vm.eval(Tree.get(first(fields), "name")).match(VString("value")), "fields snapshot");
		final m = Tree.get(Tree.local(3), "meta");
		final tag = Tree.str(":tag");
		final builtName = Tree.node(TBinop(OpAdd, Tree.get(Tree.local(3), "name"), Tree.get(first(Tree.method(m, "extract", [tag])), "name")));
		final rename = Tree.node(TBinop(OpAssign, Tree.get(first(Tree.local(4)), "name"), builtName));
		final build = Tree.block([
			Tree.let(3, get),
			Tree.let(4, context("getBuildFields", [])),
			Tree.node(TIf(Tree.method(m, "has", [tag]), rename, null)),
			Tree.local(4)
		]);
		switch vm.eval(Tree.call(Tree.fn([], build), [])) {
			case VArray([f], _):
				check(decodeField(f).name == "Box:tag" && decodeField(host.getBuildFields()[0]).name == "item", "modified build field");
			default:
				throw "missing build field";
		}
		final add = Tree.method(m, "add", [tag, Tree.node(TArrayDecl([])), context("currentPos", [])]);
		final latest = Tree.block([
			Tree.let(3, get),
			add,
			Tree.get(first(Tree.method(m, "extract", [tag])), "params")
		]);
		check(vm.eval(latest).match(VArray([], _)), "latest metadata first");
		final probe = Tree.str(":probe");
		final same = Tree.method(Tree.local(5), "get", []);
		final fresh = Tree.get(get, "meta");
		final inspect = Tree.block([
			Tree.let(5, local),
			Tree.let(3, same),
			Tree.node(TBinop(OpAssign, Tree.get(Tree.local(3), "name"), Tree.str("changed"))),
			Tree.method(Tree.get(Tree.local(3), "pack"), "pop", []),
			Tree.let(6, Tree.node(TArrayDecl([Tree.local(1)]))),
			Tree.method(m, "add", [probe, Tree.local(6), context("currentPos", [])]),
			Tree.method(Tree.local(6), "pop", []),
			Tree.let(4, Tree.method(m, "get", [])),
			Tree.node(TBinop(OpAssign, Tree.get(first(Tree.local(4)), "name"), Tree.str("edited"))),
			Tree.method(Tree.local(4), "shift", []),
			Tree.method(Tree.get(first(Tree.method(m, "extract", [probe])), "params"), "pop", []),
			Tree.node(TArrayDecl([
				Tree.get(same, "name"),
				first(Tree.get(same, "pack")),
				Tree.method(Tree.get(same, "meta"), "has", [probe]),
				Tree.method(fresh, "has", [probe]),
				Tree.get(first(Tree.method(fresh, "get", [])), "name"),
				Tree.get(Tree.get(first(Tree.method(fresh, "extract", [probe])), "params"), "length")
			]))
		]);
		check(vm.eval(inspect, env).match(VArray([
			VString("Box"),
			VString("demo"),
			VBool(true),
			VBool(true),
			VString(":probe"),
			VInt(1)
		], _)), "fresh snapshots share only live metadata");
		check(meta[0].name == ":probe" && meta[0].params[0].expr.match(EConst(CIdent("item"))), "host metadata");
		vm.eval(Tree.method(fresh, "remove", [probe]));
		check(vm.eval(Tree.method(fresh, "has", [probe])).match(VBool(false)) && meta[0].name == ":tag", "persistent metadata removal");
		vm.eval(Tree.method(fresh, "remove", [tag]));
		check(meta.length == 0 && vm.eval(Tree.method(fresh, "extract", [tag])).match(VArray([], _)), "remove all matching metadata");
		vm.eval(Tree.block([Tree.let(3, get), add]));
		check(log.length > 0 && Lambda.foreach(log, entry -> entry == "ffalse"), "getClass uses full follow");
		log.resize(0);
		final yes = Tree.node(TConst(TBool(true)));
		for (call in [context, tools]) {
			final followed = call("follow", [actual]);
			final withAbstracts = call("followWithAbstracts", [expected, yes]);
			check(vm.eval(call("unify", [followed, withAbstracts]), env).match(VBool(true)), "unification");
			final value = vm.eval(call("toComplexType", [actual]), env);
			check(new hxhxmacrointerp.MacroInterpExprReader().complexType(value).match(TPath({name: "Box"})), "conversion");
		}
		check(log.join("/") == "ffalse/atrue/ffalse/atrue", "follow defaults");
		final summary = Tree.node(TArrayDecl([
			tools("toString", [actual]),
			Tree.get(tools("findField", [classOf(actual), Tree.str("value")]), "name"),
			Tree.get(first(Tree.method(Tree.get(get, "meta"), "extract", [tag])), "name")
		]));
		final observed = switch vm.eval(Tree.method(summary, "join", [Tree.str("/")]), env) {
			case VString(s): s;
			default: throw "type summary";
		};
		check(observed == "demo.Box/value/:tag", "type rendering");
		for (n in ["value", "inherited", "make", "inheritedStatic"]) {
			final args = [classOf(actual), Tree.str(n)];
			if (n == "make" || n == "inheritedStatic")
				args.push(yes);
			check(vm.eval(Tree.get(tools("findField", args), "name"), env).equals(VString(n)), "field " + n);
		}
		check(vm.eval(tools("findField", [get, Tree.str("absent")])).match(VNull), "missing field");
		final localImports = context("getLocalImports", []);
		vm.eval(Tree.method(localImports, "pop", []));
		vm.eval(Tree.method(vars, "clear", []));
		vm.eval(Tree.method(module, "pop", []));
		check(vm.eval(Tree.get(first(Tree.get(first(localImports), "path")), "name")).match(VString("Box"))
			&& host.getLocalVars().exists("item")
			&& host.getModule("demo").length == 1,
			"collection snapshots");
		final err = Tree.cls("haxe.macro.Error");
		final caught = Tree.node(TTry(context("getType", [Tree.str("Missing")]), [
			{v: Tree.variable(5, TInst(err, [])), expr: Tree.str("wrong catch")},
			{v: Tree.variable(6, TInst(Tree.cls("String"), [])), expr: Tree.local(6)}
		]));
		check(vm.eval(caught).match(VString("Type not found 'Missing'")), "catchable missing type");
		final blank = new MacroInterpMemoryHost();
		for (method in [
			"getLocalClass",
			"getLocalType",
			"getExpectedType",
			"getLocalVars",
			"getLocalImports"
		])
			rejects(() -> new MacroTypedExprInterp(null, 100, 8, blank).eval(context(method, [])));
		final missingModule = Tree.node(TTry(context("getModule", [Tree.str("Missing")]), [
			{v: Tree.variable(6, TInst(Tree.cls("String"), [])), expr: Tree.str("wrong catch")},
			{
				v: Tree.variable(5, TInst(err, [])),
				expr: Tree.node(TArrayDecl([
					Tree.builtin("Std", "isOfType", [Tree.local(5), Tree.node(TTypeExpr(TClassDecl(err)))]),
					Tree.method(Tree.local(5), "toString", [])
				]))
			}
		]));
		check(vm.eval(missingModule).match(VArray([VBool(true), VString("Type not found : Missing")], _)), "missing module error");
		for (query in [
			() -> blank.typeof(e),
			() -> blank.follow(t, false),
			() -> blank.followWithAbstracts(t, false),
			() -> blank.resolveType(ct, p),
			() -> blank.toComplexType(t)
		])
			rejects(query);
		rejects(() -> blank.unify(t, t));
		rejects(() -> blank.typeToString(t));
		for (i in 0...50)
			c.fields.get().push(Tree.field("extra" + i));
		limited(() -> new MacroTypedExprInterp(null, 20, 8, host).eval(fields));
		limited(() -> new MacroTypedExprInterp(null, 75, 8, host).eval(tools("findField", [get, Tree.str("inherited")])));
		return observed;
	}

	public static function run() {
		M14MacroTypedExprInterpTypeCodecTest.run();
		final observed = queries();
		definitions();
		authored();
		regressions();
		generation();
		trace("M14 type API passed " + observed);
	}
	#end
}
