#if !macro
import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpOps.equal;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpTypeCodec;
import hxhxmacrointerp.MacroInterpEnv;
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.rejects;

/** Check declaration and deferred type projections on both eval and Node. */
@:access(M14MacroTypedExprInterpObjectsTest)
class M14MacroTypedExprInterpTypeCodecTest {
	static final p = {file: "types", min: 4, max: 8};

	static function context(name:String, args:Array<TypedExpr>)
		return Tree.builtin("haxe.macro.Context", name, args);

	static function tools(name:String, args:Array<TypedExpr>)
		return Tree.builtin("haxe.macro.TypeTools", name, args);

	static function typeShapes() {
		final leaf:Type = TDynamic(null);
		final enumInfo:EnumType = {
			name: "Choice",
			pack: ["demo"],
			module: "demo.Choice",
			pos: p,
			isPrivate: false,
			isExtern: false,
			params: [],
			meta: null,
			doc: null,
			exclude: () -> {},
			names: ["One"],
			constructs: new Map()
		};
		final choice:Type = TEnum(Tree.ref(enumInfo), []);
		enumInfo.constructs.set("One", {
			name: "One",
			index: 0,
			pos: p,
			meta: null,
			params: [],
			doc: null,
			type: choice
		});
		final alias:DefType = {
			name: "Alias",
			pack: [],
			module: "Alias",
			pos: p,
			isPrivate: false,
			isExtern: false,
			params: [],
			meta: null,
			doc: null,
			exclude: () -> {},
			type: choice
		};
		final abs:AbstractType = {
			name: "Handle",
			pack: [],
			module: "Handle",
			pos: p,
			isPrivate: false,
			isExtern: false,
			params: [],
			meta: null,
			doc: null,
			exclude: () -> {},
			type: choice,
			impl: null,
			binops: [
				{
					op: OpAdd,
					field: Tree.field("sum")
				}
			],
			unops: [{op: OpIncrement, postFix: true, field: Tree.field("increment")}],
			from: [{t: choice, field: Tree.field("parse")}, {t: leaf, field: null}],
			to: [{t: choice, field: Tree.field("format")}],
			array: [Tree.field("item")],
			resolve: Tree.field("read"),
			resolveWrite: Tree.field("write")
		};
		declarations(Tree.ref(enumInfo), Tree.ref(alias), Tree.ref(abs));
		final shapes:Array<Type> = [
			TMono(Tree.ref(leaf)),
			choice,
			TInst(Tree.cls("Box"), []),
			TType(Tree.ref(alias), []),
			TFun([{name: "x", opt: false, t: leaf}], choice),
			TAnonymous(Tree.ref({fields: [], status: AClosed})),
			leaf,
			TLazy(() -> choice),
			TAbstract(Tree.ref(abs), [])
		];
		final ts = shapes.map(encodeType);
		final host = new MacroInterpMemoryHost({
			modules: ["demo" => ts],
			follow: (v, once) -> {
				check(!once, "declaration requires full follow");
				return switch v {
					case VEnum(_, "TType" | "TLazy", _, _, _): ts[1];
					default: v;
				}
			},
			localClass: VNull,
			localType: VNull,
			expectedType: VNull
		});
		final vm = new MacroTypedExprInterp(null, 500, 8, host);
		switch vm.eval(context("getModule", [Tree.str("demo")])) {
			case VArray(types, _):
				for (i => t in types)
					switch t {
						case VEnum("haxe.macro.Type", name, index, _, _) if (name == shapes[i].getName() && index == shapes[i].getIndex()):
						default: throw "wrong type tag " + i;
					}
			default:
				throw "missing types";
		}
		for (name in ["getLocalClass", "getLocalType", "getExpectedType"])
			check(vm.eval(context(name, [])).match(VNull), "explicitly absent " + name);
		final env = new MacroInterpEnv();
		env.bind(1, ts[1]);
		final declaration = tools("getEnum", [Tree.local(1)]);
		final field = Tree.method(Tree.get(declaration, "constructs"), "get", [Tree.str("One")]);
		for (method in ["getClass", "getEnum"]) {
			check(vm.eval(tools(method, [Tree.node(TConst(TNull))])).match(VNull), method + " null");
			env.bind(2, method == "getClass" ? ts[1] : ts[2]);
			final wrong = Tree.node(TTry(tools(method, [Tree.local(2)]), [{v: Tree.variable(3, TInst(Tree.cls("String"), [])), expr: Tree.local(3)}]));
			check(vm.eval(wrong, env).equals(VString(method.substr(3) + " instance expected")), method + " wrong kind");
		}
		check(vm.eval(Tree.get(field, "index"), env).match(VInt(0)), "enum field");
		check(vm.eval(Tree.get(tools("getEnum", [Tree.get(field, "type")]), "name"), env).match(VString("Choice")), "recursive enum");
		for (i in [3, 7]) {
			env.bind(2, ts[i]);
			check(vm.eval(Tree.get(tools("getEnum", [Tree.local(2)]), "name"), env).match(VString("Choice")), "indirect enum");
		}
		final invalid = new MacroInterpMemoryHost({localType: enumInstance("haxe.macro.Type", "TInst", 0, [])});
		rejects(() -> new MacroTypedExprInterp(null, 100, 8, invalid).eval(context("getLocalType", [])));
		final children:Array<MacroInterpValue> = [];
		final node = arrayValue(children);
		final link = VRef({get: () -> node, toString: () -> "loop"});
		children.push(link);
		switch hxhxmacrointerp.MacroInterpSnapshot.snapshot([link, link, node]) {
			case [a = VRef(ref), b, c = VArray([child], _)]:
				check(equal(a, b) && equal(a, child) && !equal(c, node), "recursive reference identity");
				final first = ref.get();
				check(!equal(first, c) && !equal(first, ref.get()) && first.match(VArray([VRef(_)], _)), "fresh recursive dereference");
			default:
				throw "reference payload";
		}
	}

	/** Inspect the linked ModuleType tags and their lazy declaration payloads.
		Each initializer and method body must be a fresh typed tree. */
	static function declarations(choice:Ref<EnumType>, alias:Ref<DefType>, abs:Ref<AbstractType>) {
		final box = Tree.cls("Box");
		box.get().fields.get().push(Tree.field("empty"));
		box.get().fields.get().push(Tree.field("body", Tree.num(42)));
		final modules:Array<ModuleType> = [TClassDecl(box), TEnumDecl(choice), TTypeDecl(alias), TAbstract(abs)];
		final names = ["Box", "Choice", "Alias", "Handle"];
		final vm = new MacroTypedExprInterp();
		final env = new MacroInterpEnv();
		for (i => module in modules) {
			switch encodeModuleType(module) {
				case VEnum("haxe.macro.ModuleType", tag, index, [ref = VRef(_)], _) if (tag == module.getName() && index == i):
					env.bind(i, ref);
				default:
					throw "invalid module declaration " + i;
			}
			final declaration = Tree.method(Tree.local(i), "get", []);
			check(vm.eval(Tree.get(declaration, "name"), env).equals(VString(names[i])), names[i] + " declaration");
		}
		final a = Tree.method(Tree.local(3), "get", []);
		function entry(name:String, index = 0)
			return Tree.node(TArray(Tree.get(a, name), Tree.num(index)));
		function memberName(obj:TypedExpr)
			return Tree.get(obj, "name");
		final fromField = Tree.get(entry("from"), "field");
		final toField = Tree.get(entry("to"), "field");
		final members = Tree.node(TArrayDecl([
			memberName(fromField),
			memberName(toField),
			memberName(Tree.get(entry("binops"), "field")),
			memberName(Tree.get(entry("unops"), "field")),
			memberName(entry("array")),
			memberName(Tree.get(a, "resolve")),
			memberName(Tree.get(a, "resolveWrite"))
		]));
		check(vm.eval(Tree.method(members, "join", [Tree.str("/")]), env).match(VString("parse/format/sum/increment/item/read/write")), "abstract fields");
		for (key in ["from", "to"])
			check(vm.eval(Tree.get(entry(key), "t"), env).match(VEnum("haxe.macro.Type", "TEnum", _, _, _)), key + " type");
		check(vm.eval(Tree.get(entry("from", 1), "field"), env).match(VNull), "direct conversion");
		check(vm.eval(Tree.get(entry("binops"), "op"), env).match(VEnum("haxe.macro.Binop", "OpAdd", _, [], _)), "binary operator");
		check(vm.eval(Tree.get(entry("unops"), "op"), env).match(VEnum("haxe.macro.Unop", "OpIncrement", _, [], _))
			&& vm.eval(Tree.get(entry("unops"), "postFix"), env).match(VBool(true)),
			"postfix operator");

		final cls = Tree.method(Tree.local(0), "get", []);
		final init = Tree.get(cls, "init");
		final fields = Tree.method(Tree.get(cls, "fields"), "get", []);
		function expr(i:Int)
			return Tree.method(Tree.node(TArray(fields, Tree.num(i))), "expr", []);
		check(vm.eval(init, env).match(VNull) && vm.eval(expr(0), env).match(VNull), "absent expressions");
		box.get().init = Tree.num(1);
		check(vm.eval(memberName(cls), env).match(VString("Box")), "class with an initializer");
		for (item in [{read: init, number: 1}, {read: expr(1), number: 42}]) {
			for (_ in 0...2)
				switch vm.eval(item.read, env) {
					case VObject(fields, _):
						switch fields.get("expr") {
							case VEnum("haxe.macro.TypedExprDef", "TConst", _, [VEnum("haxe.macro.TConstant", "TInt", _, [VInt(n)], _)], _):
								check(n == item.number, "declaration expression value");
							default: throw "expected typed integer";
						}
						fields.clear();
					default:
						throw "missing typed expression";
				}
		}
	}

	static function lazySnapshots() {
		final vm = new MacroTypedExprInterp();
		final env = new MacroInterpEnv();
		final raw = encodeType(TFun([{name: "original", opt: false, t: TDynamic(null)}], TDynamic(null)));
		final lazy = TLazy(() -> TDynamic(null));
		for (thunk in [VNative("native", (_, _) -> raw), VBuiltin("builtin", _ -> raw)]) {
			final host = new MacroInterpMemoryHost({localType: enumInstance("haxe.macro.Type", "TLazy", lazy.getIndex(), [thunk])});
			switch host.getLocalType() {
				case VEnum(_, "TLazy", _, [fn], _):
					env.bind(1, fn);
				default:
					throw "missing lazy type";
			}
			final force = Tree.call(Tree.local(1), []);
			switch vm.eval(force, env) {
				case VEnum(_, "TFun", _, [VArray(args, _), _], _):
					env.bind(2, args[0]);
					vm.eval(Tree.node(TBinop(OpAssign, Tree.get(Tree.local(2), "name"), Tree.str("edited"))), env);
					args.pop();
				default:
					throw "missing lazy function";
			}
			for (value in [raw, vm.eval(force, env)])
				switch value {
					case VEnum(_, "TFun", _, [VArray([VObject(arg, _)], _), _], _) if (arg.get("name").match(VString("original"))):
					default:
						throw "lazy type leaked a mutable result";
				}
		}
		// Repeated host snapshots across VRef and TLazy must not nest wrappers.
		var repeatedRef = encodeType(TInst(Tree.cls("Loop"), []));
		var repeatedLazy = enumInstance("haxe.macro.Type", "TLazy", lazy.getIndex(), [VBuiltin("builtin", _ -> raw)]);
		final loopHost = new MacroInterpMemoryHost({follow: (v, _) -> v});
		for (_ in 0...1500) {
			repeatedRef = loopHost.follow(repeatedRef, false);
			repeatedLazy = loopHost.follow(repeatedLazy, false);
		}
		switch repeatedRef {
			case VEnum(_, "TInst", _, [VRef(r), _], _):
				check(r.get().match(VObject(_, _)), "1500x snapshotted VRef stays flat");
			default:
				throw "missing repeated VRef";
		}
		switch repeatedLazy {
			case VEnum(_, "TLazy", _, [fn], _):
				env.bind(3, fn);
				check(vm.eval(Tree.call(Tree.local(3), []), env).match(VEnum(_, "TFun", _, _, _)), "1500x snapshotted TLazy stays flat");
			default:
				throw "missing repeated TLazy";
		}
	}

	public static function run() {
		typeShapes();
		lazySnapshots();
	}
}
#end
