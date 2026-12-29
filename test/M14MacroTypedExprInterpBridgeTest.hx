import haxe.macro.Expr;
import haxe.macro.ExprTools;
import haxe.macro.PositionTools;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpOps.equal;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpUnsupportedError;
import hxhxmacrointerp.MacroInterpStepLimitError;
import hxhxmacrointerp.MacroInterpMacroError;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroInterpPosInfos;
import hxhxmacrointerp.MacroInterpExprCodec;
#if macro
import haxe.macro.Context;
#else
import M14MacroTypedExprInterpObjectsTest as Tree;
#end

/** The typer supplies the nested switch, constructor calls and captured callbacks.
	The ordinary Haxe execution supplies an independent expected result. */
private class BridgeCases {
	public static function inspect():String {
		final pos = PositionTools.make({file: "sample", min: 3, max: 9});
		final i:Expr = {expr: EConst(CInt("7")), pos: pos};
		final s:Expr = {expr: EConst(CString("hi")), pos: pos};
		final id:Expr = {expr: EConst(CIdent("go")), pos: pos};
		final sum:Expr = {expr: EBinop(OpAdd, i, i), pos: pos};
		final call:Expr = {expr: ECall(id, [sum]), pos: pos};
		final block:Expr = {expr: EBlock([i, s, id, sum, call]), pos: pos};
		var result = "";
		ExprTools.iter(block, e -> {
			result += switch e.expr {
				case EConst(CInt(v) | CString(v) | CIdent(v)): v;
				case EBinop(OpAdd, a, b): ExprTools.toString(a) + ExprTools.toString(b);
				case ECall(f, args): ExprTools.toString(f) + args.length;
				default: "?";
			}
		});
		final mapped = ExprTools.map(block, e -> switch e.expr {
			case EConst(_): sum;
			default: e;
		});
		return switch mapped.expr {
			case EBlock(xs):
				final c = CInt("7");
				result
				+ "/"
				+ ExprTools.toString(xs[0])
				+ "/"
				+ Type.enumConstructor(c)
				+ "/"
				+ Type.enumIndex(c)
				+ "/"
				+ Type.enumParameters(c).length
				+ "/"
				+ Type.enumEq(c, CInt("7"));
			default: "bad block";
		}
	}
}

/** A host may finish reporting and return control to the bridge. */
private class ReturningHost extends MacroInterpMemoryHost {
	public final reports:Array<String> = [];

	override public function error(msg:String, pos:MacroInterpPosInfos):Void
		reports.push("error " + msg);

	override public function fatalError(msg:String, pos:MacroInterpPosInfos):Void
		reports.push("fatalError " + msg);
}

@:access(M14MacroTypedExprInterpObjectsTest)
class M14MacroTypedExprInterpBridgeTest {
	static macro function differential():Expr {
		final cls = switch Context.typeExpr(macro BridgeCases).expr {
			case TTypeExpr(TClassDecl(ref)): ref.get();
			default: throw "expected bridge class";
		}
		final vm = new MacroTypedExprInterp();
		final body = switch cls.statics.get()[0].expr().expr {
			case TFunction(fn): fn.expr;
			default: throw "missing body";
		};
		final actual = switch vm.eval(body) {
			case VString(s): s;
			default: throw "bridge result";
		}
		final original = macro sample(2 + 4);
		final decoded = decodeExpr(encodeExpr(original));
		final before = PositionTools.getInfos(original.pos);
		final after = PositionTools.getInfos(decoded.pos);
		if (ExprTools.toString(decoded) != ExprTools.toString(original)
			|| before.file != after.file
			|| before.min != after.min
			|| before.max != after.max)
			throw "macro position round trip";
		// Only the eval target exposes Context to the typer. Standalone host
		// tests below construct the same static calls on both targets.
		if (Context.defined("eval")) {
			final here = Context.getPosInfos(Context.currentPos());
			final host = new MacroInterpMemoryHost({pos: here});
			final version = Context.definedValue("haxe_ver");
			host.define("haxe_ver", version);
			final typed = Context.typeExpr(macro {
				final pos = haxe.macro.Context.currentPos();
				final info = haxe.macro.Context.getPosInfos(pos);
				if (haxe.macro.Context.defined("haxe_ver"))
					haxe.macro.Context.getDefines().get("haxe_ver")
					+ "/"
					+ info.file
					+ "/"
					+ info.min
				else
					"missing";
			});
			final expected = version + "/" + here.file + "/" + here.min;
			final observed = new MacroTypedExprInterp(null, 200, 8, host).eval(typed);
			if (!observed.equals(VString(expected)))
				throw "typed Context query differed from the compiler";
			final authoredThrow = Context.typeExpr(macro try {
				throw new haxe.macro.Error("from macro", haxe.macro.Context.currentPos());
			} catch (e:haxe.macro.Error) {
				e.message;
			});
			if (!new MacroTypedExprInterp(null, 200, 8, host).eval(authoredThrow).match(VString("from macro")))
				throw "user-thrown macro error";
		}
		return macro {
			final expected = BridgeCases.inspect();
			if (expected != $v{actual})
				throw "bridge differential " + expected + " versus " + $v{actual};
			expected;
		};
	}

	#if !macro
	static function context(name:String, args:Array<TypedExpr>)
		return Tree.builtin("haxe.macro.Context", name, args);

	static function compiler(name:String, args:Array<TypedExpr>)
		return Tree.builtin("haxe.macro.Compiler", name, args);

	static function tools(name:String, args:Array<TypedExpr>)
		return Tree.builtin("haxe.macro.ExprTools", name, args);

	public static function check(ok:Bool, label:String) {
		if (!ok)
			throw label;
	}

	public static function rejects(f:() -> Void) {
		try
			f()
		catch (_:MacroInterpUnsupportedError)
			return;
		throw "malformed macro operation accepted";
	}

	public static function limited(f:() -> Void) {
		try
			f()
		catch (_:MacroInterpStepLimitError)
			return;
		throw "callback escaped budget";
	}

	static function hostCases() {
		final p = {file: "Bridge.hx", min: 4, max: 27};
		final host = new MacroInterpMemoryHost({pos: p, localModule: "sample.Box", localMethod: "make"});
		final vm = new MacroTypedExprInterp(null, 10000, 64, host);
		final other = new MacroTypedExprInterp(null, 10000, 64, new MacroInterpMemoryHost());
		final key = Tree.str("bridge-mode");
		final defined = context("defined", [key]);
		rejects(() -> new MacroTypedExprInterp().eval(defined));
		rejects(() -> new MacroTypedExprInterp().eval(compiler("define", [key])));
		vm.eval(compiler("define", [key]));
		check(vm.eval(defined).match(VBool(true)) && other.eval(defined).match(VBool(false)), "host isolation");
		check(vm.eval(context("definedValue", [key])).match(VString("1")), "default flag value");
		vm.eval(compiler("define", [key, Tree.str("active")]));
		for (name in ["definedValues", "getDefines"]) {
			final map = context(name, []);
			check(vm.eval(Tree.method(map, "get", [key])).match(VString("active")), name);
			vm.eval(Tree.method(map, "clear", []));
		}
		check(host.definedValue("bridge_mode") == "active" && other.eval(context("definedValue", [key])).match(VNull), "define snapshots");
		vm.eval(compiler("define", [Tree.str("bridge_mode"), Tree.str("updated")]));
		for (spelling in ["bridge-mode", "bridge_mode"]) {
			final name = Tree.str(spelling);
			check(vm.eval(context("defined", [name])).match(VBool(true))
				&& vm.eval(context("definedValue", [name])).match(VString("updated"))
				&& vm.eval(Tree.method(context("getDefines", []), "get", [name])).match(VString("updated")),
				spelling);
		}
		host.define("one_two-three", "mixed");
		final flags = host.getDefines();
		check(host.defined("one-two_three")
			&& host.definedValue("one_two-three") == "mixed"
			&& flags.get("one-two-three") == "mixed"
			&& flags.get("one_two_three") == "mixed"
			&& !flags.exists("one_two-three"),
			"mixed define spelling");
		vm.eval(compiler("addGlobalMetadata", [Tree.str("sample"), Tree.str("@:demo")]));
		final meta = host.metadata[0];
		check(meta.pathFilter == "sample" && meta.meta == "@:demo" && meta.recursive && meta.toTypes && !meta.toFields, "metadata");
		final pos = context("currentPos", []);
		final infos = context("getPosInfos", [pos]);
		final copy = Tree.builtin("haxe.macro.PositionTools", "make", [infos]);
		final round = context("makePosition", [Tree.builtin("haxe.macro.PositionTools", "getInfos", [copy])]);
		check(vm.eval(round).match(VPosition({file: "Bridge.hx", min: 4, max: 27})), "position");
		rejects(() -> vm.eval(context("makePosition", [Tree.node(TObjectDecl([{name: "file", expr: key}]))])));
		rejects(() -> vm.eval(context("getPosInfos", [infos])));
		check(vm.eval(context("getLocalModule", [])).match(VString("sample.Box")), "module");
		check(vm.eval(context("getLocalMethod", [])).match(VString("make")), "method");
		check(other.eval(context("getLocalMethod", [])).match(VNull), "missing method");
		for (kind in ["warning", "info"])
			vm.eval(context(kind, [Tree.str(kind + " text"), round]));
		check(host.diagnostics.length == 2, "diagnostics");
		for (i in 0...2) {
			final d = host.diagnostics[i];
			final expected = i == 0 ? "warning" : "info";
			final location = unpackPosition(vm.eval(pos));
			check(d.kind == expected && d.message == expected + " text" && d.pos.file == location.file && d.pos.min == location.min
				&& d.pos.max == location.max,
				"diagnostic");
		}
		final parse = context("parse", [Tree.str("item"), pos]);
		rejects(() -> vm.eval(parse));
		host.parser = (_, _) -> VNull;
		rejects(() -> vm.eval(parse));
		host.parser = (s, p) -> encodeExpr({expr: EConst(CIdent(s)), pos: p});
		check(vm.eval(tools("toString", [parse])).match(VString("item")), "parser hook");
		check(decodeExpr(vm.eval(parse)).pos.max == 27, "parser position");
	}

	static function diagnosticCases() {
		final p = {file: "Bridge.hx", min: 4, max: 27};
		final pos = context("currentPos", []);
		final host = new MacroInterpMemoryHost({pos: p});
		final returning = new ReturningHost({pos: p});
		for (target in [host, returning]) {
			final vm = new MacroTypedExprInterp(null, 200, 8, target);
			for (kind in ["error", "fatalError"]) {
				final call = context(kind, [Tree.str("stop"), pos]);
				final mark = compiler("define", [Tree.str("continued")]);
				final handled = Tree.node(TTry(Tree.block([call, mark]), [{v: Tree.variable(1), expr: mark}]));
				try {
					vm.eval(handled);
					throw kind + " returned or was caught";
				} catch (e:MacroInterpMacroError) {
					check(e.fatal == (kind == "fatalError") && e.message == "stop" && e.pos.file == p.file && e.pos.min == p.min && e.pos.max == p.max
						&& !target.defined("continued"),
						kind);
				}
				if (target == host && kind == "error") {
					final d = host.diagnostics[0];
					check(host.diagnostics.length == 1 && d.kind == "error" && d.message == "stop" && d.pos.file == p.file && d.pos.min == p.min
						&& d.pos.max == p.max,
						"error recorded before abort");
				}
			}
		}
		check(returning.reports.join("/") == "error stop/fatalError stop", "both reporting hooks ran");

		final vm = new MacroTypedExprInterp(null, 200, 8, host);
		final cls = Tree.cls("haxe.macro.Error");
		final error = Tree.variable(1, TInst(cls, []));
		final e = Tree.local(1);
		final raised = Tree.node(TThrow(Tree.node(TNew(cls, [], [Tree.str("from macro"), pos]))));
		final caught = Tree.node(TTry(raised, [{v: error, expr: Tree.get(e, "message")}]));
		check(vm.eval(caught).match(VString("from macro")), "user-thrown macro error");
		function isError(x:TypedExpr)
			return Tree.builtin("Std", "isOfType", [x, Tree.node(TTypeExpr(TClassDecl(cls)))]);
		final inspect = Tree.node(TArrayDecl([
			Tree.get(e, "message"),
			isError(e),
			isError(Tree.str("ordinary")),
			Tree.builtin("Std", "string", [e]),
			Tree.builtin("Std", "string", [Tree.get(e, "pos")])
		]));
		host.parser = (_, where) -> throw new MacroInterpMacroError("Unexpected +", where, false);
		final parse = context("parse", [Tree.str("var +"), pos]);
		final rethrow = Tree.node(TTry(parse, [{v: error, expr: Tree.node(TThrow(e))}]));
		check(vm.eval(Tree.node(TTry(rethrow, [{v: error, expr: inspect}]))).match(VArray([
			VString("Unexpected +"),
			VBool(true),
			VBool(false),
			VString("Unexpected +"),
			VString("#pos(Bridge.hx:1: characters 5-28)")
		], _)), "typed parse failure and rethrow");
		final plain = Tree.node(TThrow(Tree.str("plain")));
		final next = Tree.node(TTry(plain, [
			{v: error, expr: Tree.str("wrong handler")},
			{v: Tree.variable(2), expr: Tree.local(2)}
		]));
		check(vm.eval(next).match(VString("plain")), "skip non-matching macro error filter");
		final where = Tree.builtin("Std", "string", [pos]);
		final point = new MacroInterpMemoryHost({pos: {file: "Point.hx", min: 0, max: 0}});
		final unknown = new MacroInterpMemoryHost({pos: {file: "", min: -1, max: -1}});
		check(new MacroTypedExprInterp(null, 100, 8, point).eval(where).match(VString("#pos(Point.hx:1: character 1)")), "point position");
		check(new MacroTypedExprInterp(null, 100, 8, unknown).eval(where).match(VString("#pos((unknown))")), "unknown position");
	}

	/** Build FEnum with the linked constructor's real identity and its optional
		argument slots. The VM itself must construct and destructure the payload. */
	static function constructor(sample:EnumValue, args:Array<TypedExpr>, optional = 0):TypedExpr {
		final owner = Type.getEnum(sample);
		final path = Type.getEnumName(owner).split(".");
		final name = path.pop();
		final pos = Tree.num(0).pos;
		final ref:Ref<EnumType> = Tree.ref({
			name: name,
			pack: path,
			module: "haxe.macro.Expr",
			pos: pos,
			isPrivate: false,
			isExtern: false,
			params: [],
			meta: null,
			doc: null,
			exclude: () -> {},
			constructs: new Map<String, EnumField>(),
			names: Type.getEnumConstructs(owner)
		});
		final params = [
			for (i in 0...args.length + optional)
				{name: "arg" + i, opt: i >= args.length, t: TDynamic(null)}
		];
		final result = TEnum(ref, []);
		final field:EnumField = {
			name: sample.getName(),
			index: sample.getIndex(),
			type: params.length == 0 ? result : TFun(params, result),
			pos: pos,
			meta: null,
			doc: null,
			params: []
		};
		ref.get().constructs.set(field.name, field);
		final fn = Tree.node(TField(Tree.node(TTypeExpr(TEnumDecl(ref))), FEnum(ref, field)));
		return params.length == 0 ? fn : Tree.call(fn, args);
	}

	static function buildCases() {
		final pos = {file: "Fields.hx", min: 3, max: 15};
		final original:Field = {
			name: "seed",
			kind: FVar(null),
			pos: pos,
			access: [APublic]
		};
		final stored = encodeField(original);
		final host = new MacroInterpMemoryHost({pos: pos, buildFields: [stored]});
		final vm = new MacroTypedExprInterp(null, 10000, 64, host);
		final fields = Tree.local(1);
		final first = Tree.node(TArray(fields, Tree.num(0)));
		final readFields = context("getBuildFields", []);
		check(new MacroTypedExprInterp(null, 100, 8, new MacroInterpMemoryHost()).eval(readFields).match(VNull), "outside a build macro");
		check(new MacroTypedExprInterp(null, 100, 8, new MacroInterpMemoryHost({buildFields: []})).eval(readFields).match(VArray([], _)),
			"build with no fields");
		vm.eval(Tree.block([
			Tree.let(1, readFields),
			Tree.node(TBinop(OpAssign, Tree.get(first, "name"), Tree.str("changed"))),
			Tree.method(Tree.get(first, "access"), "pop", [])
		]));
		switch vm.eval(readFields) {
			case VArray([fresh], _):
				for (value in [stored, fresh]) {
					final field = decodeField(value);
					check(field.name == "seed" && field.access.length == 1 && field.access[0] == APublic, "isolated build fields");
				}
			default:
				throw "missing build fields";
		}
		final generatedName = Tree.node(TBinop(OpAdd, Tree.get(first, "name"), Tree.str("Count")));
		final current = context("currentPos", []);
		final c = constructor(CInt("0"), [Tree.str("12")], 1);
		final def = constructor(EConst(CInt("0")), [c]);
		final init = Tree.node(TObjectDecl([{name: "expr", expr: def}, {name: "pos", expr: current}]));
		final kind = constructor(haxe.macro.Expr.FieldType.FVar(null), [Tree.node(TConst(TNull)), init]);
		final access = Tree.node(TArrayDecl([constructor(APublic, []), constructor(AStatic, [])]));
		final added = Tree.node(TObjectDecl([
			{name: "name", expr: generatedName},
			{name: "kind", expr: kind},
			{name: "pos", expr: current},
			{name: "access", expr: access}
		]));
		final body = Tree.block([
			Tree.let(1, context("getBuildFields", [])),
			Tree.method(fields, "push", [added]),
			fields
		]);
		switch vm.eval(Tree.call(Tree.fn([], body), [])) {
			case VArray([old, f], _):
				check(decodeField(old).name == "seed", "original field");
				final decoded = decodeField(f);
				check(decoded.name == "seedCount"
					&& decoded.kind.match(FVar(null, {expr: EConst(CInt("12", null))}))
					&& decoded.pos.file == "Fields.hx"
					&& decoded.access[0] == APublic
					&& decoded.access[1] == AStatic,
					"generated field");
			default:
				throw "build macro result";
		}
		check(host.getBuildFields().length == 1, "build array snapshot");
		check(vm.eval(Tree.builtin("Type", "enumParameters", [c])).match(VArray([VString("12"), VNull], _)), "enum padding");
		check(vm.eval(Tree.builtin("Type", "enumConstructor", [def])).match(VString("EConst")), "constructor");
		check(vm.eval(Tree.builtin("Type", "enumIndex", [def])).match(VInt(0)), "enum index");
		check(vm.eval(Tree.builtin("Type", "enumEq", [def, def])).match(VBool(true)), "recursive enum equality");
		// Run the lowered switch in the standalone VM as well as in the typer test.
		final constant = Tree.node(TEnumParameter(Tree.local(2), enumField(def), 0));
		final digits = Tree.node(TEnumParameter(constant, enumField(c), 0));
		final test = Tree.node(TEnumIndex(Tree.local(2)));
		final branch = {values: [Tree.num(EConst(CInt("0")).getIndex())], expr: digits};
		final read = Tree.block([Tree.let(2, def), Tree.node(TSwitch(test, [branch], Tree.str("missing")))]);
		check(vm.eval(read).match(VString("12")), "nested enum payload");
	}

	static function enumField(call:TypedExpr):EnumField {
		return switch call.expr {
			case TCall({expr: TField(_, FEnum(_, field))}, _): field;
			default: throw "expected enum constructor call";
		}
	}

	static function lifecycleCases() {
		final host = new MacroInterpMemoryHost();
		final vm = new MacroTypedExprInterp(null, 200, 8, host);
		final count = Tree.node(TBinop(OpAdd, Tree.str("n="), Tree.get(Tree.local(2), "length")));
		final generate = Tree.fn([2], compiler("define", [Tree.local(1), count]));
		final after = Tree.fn([], compiler("define", [Tree.str("last"), context("definedValue", [Tree.local(1)])]));
		vm.eval(Tree.block([
			Tree.let(1, Tree.str("types")),
			context("onGenerate", [generate, Tree.node(TConst(TBool(false)))]),
			context("onAfterGenerate", [after])
		]));
		check(!host.defined("types") && !host.defined("last"), "premature callbacks");
		host.fireGenerate([VInt(1), VInt(2)]);
		check(host.definedValue("types") == "n=2" && !host.defined("last"), "generation");
		host.fireAfterGenerate();
		check(host.definedValue("last") == "n=2", "after generation");
		for (name in ["onGenerate", "onAfterGenerate"]) {
			final bounded = new MacroInterpMemoryHost();
			final small = new MacroTypedExprInterp(null, 16, 4, bounded);
			final work = Tree.block([for (i in 0...32) Tree.num(i)]);
			small.eval(context(name, [Tree.fn(name == "onGenerate" ? [1] : [], work)]));
			if (name == "onGenerate")
				limited(() -> bounded.fireGenerate([]));
			else
				limited(() -> bounded.fireAfterGenerate());
		}
		final shallow = new MacroInterpMemoryHost();
		final one = new MacroTypedExprInterp(null, 100, 1, shallow);
		one.eval(context("onAfterGenerate", [Tree.fn([], Tree.call(Tree.fn([], Tree.num(1)), []))]));
		limited(() -> shallow.fireAfterGenerate());
		rejects(() -> vm.eval(context("onGenerate", [Tree.num(2)])));
	}

	static function generationCases() {
		final host = new MacroInterpMemoryHost();
		final vm = new MacroTypedExprInterp(null, 200, 8, host);
		final types = Tree.local(1);
		final first = Tree.node(TArray(types, Tree.num(0)));
		final names = Tree.get(first, "names");
		final name = Tree.node(TArray(names, Tree.num(0)));
		for (i in 0...4) {
			final record = Tree.node(TBinop(OpAdd, Tree.str(i + "/"), Tree.node(TBinop(OpAdd, name, Tree.get(types, "length")))));
			final cb = Tree.fn([1], Tree.block([
				context("info", [record, context("currentPos", [])]),
				Tree.node(TBinop(OpAssign, name, Tree.str("changed"))),
				Tree.method(types, "push", [Tree.num(2)])
			]));
			vm.eval(context("onGenerate", [cb, Tree.node(TConst(TBool(i % 2 == 1)))]));
		}
		final stored = [VString("seed")];
		final input = [objectValue(["names" => arrayValue(stored)])];
		host.fireGenerate(input);
		check([for (d in host.diagnostics) d.message].join(",") == "1/seed1,3/seed1,0/seed1,2/seed1", "generation order and isolation");
		check(input.length == 1 && stored[0].match(VString("seed")), "generation storage");

		// A recursive type can occur more than once in a generation event.
		final recursive = new MacroInterpMemoryHost();
		final args:Array<MacroInterpValue> = [];
		final node = enumInstance("Type", "Recursive", 0, args);
		args.push(node);
		var previous:Null<MacroInterpValue> = null;
		for (i in 0...2)
			recursive.onGenerate(types -> {
				switch types {
					case [first = VEnum(_, _, _, [child], _), second]:
						check(equal(first, second)
							&& equal(child, first)
							&& !equal(first, node)
							&& (previous == null || !equal(first, previous)),
							"local type references");
						previous = first;
					default: throw "recursive type snapshot";
				}
			}, true);
		recursive.fireGenerate([node, node]);
	}

	public static function run() {
		final result = differential();
		check(result == "7higo77go1/7 + 7/CInt/0/2/true", "cross-target expression result");
		diagnosticCases();
		hostCases();
		buildCases();
		lifecycleCases();
		generationCases();
		M14MacroTypedExprInterpSyntaxTest.run();
		trace("M14 macro bridge passed " + result);
	}
	#end
}
