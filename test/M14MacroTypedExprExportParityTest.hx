import haxe.macro.Type;
import haxe.macro.Type.TypedExpr as MacroExpr;
#if !macro
import TypedExpr as CoreExpr;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroTypeWire;
#end

using StringTools;

/** Compare the methods generators see, including the wire decoder's binding identities. */
class M14MacroTypedExprExportParityTest {
	static final methods = [
		"lower",
		"negative",
		"lift",
		"shift",
		"main",
		"sample",
		"shadow",
		"first",
		"oneCaseDefault",
		"oneCaseVoid",
		"singleCtor",
		"allWithDefault",
		"duplicateArm",
		"pairMultiVar"
	];

	/** Compare the public type names. Stock Haxe represents Class<T> and Enum<T> receivers as typedefs. */
	static function typeName(type:haxe.macro.Type):String {
		return switch type {
			case TInst(c, _): c.get().name;
			case TEnum(c, _): c.get().name;
			case TAbstract(c, args): c.get().name + (args.length == 0 ? "" : "<" + args.map(typeName).join(",") + ">");
			case TType(c, _): c.get().name;
			case TFun(args, result): "(" + [for (arg in args) typeName(arg.t)].join(",") + ")->" + typeName(result);
			case other: Type.enumConstructor(other);
		};
	}

	/** Ignore the starting ID chosen by each compiler, keeping all declaration/read relationships. */
	static function snapshot(cls:ClassType):String {
		final fields = cls.fields.get().concat(cls.statics.get());
		final ids = new Map<Int, String>();
		final rows = [];
		#if !macro
		var lastId = 0;
		#end
		for (method in methods) {
			final field = fields.filter(f -> f.name == method)[0];
			if (field == null)
				throw "missing method " + method;
			var ordinal = 0;
			function variable(v:TVar, declare:Bool):String {
				if (declare) {
					if (ids.exists(v.id))
						throw 'duplicate id for $method.${v.name} and ${ids.get(v.id)}';
					#if !macro
					if (v.id <= lastId)
						throw "non-monotonic variable ID in " + method;
					lastId = v.id;
					#end
					ids.set(v.id, method + "." + ordinal++);
				}
				if (!ids.exists(v.id))
					throw "read before declaration " + v.name;
				return ids.get(v.id) + ":" + v.name + (v.capture ? "*" : "") + ":" + typeName(v.t);
			}
			function shape(e:MacroExpr):String {
				if (e == null)
					return "-";
				return "[" + typeName(e.t) + "]" + switch e.expr {
					case TFunction(fn): "fn(" + [for (arg in fn.args) variable(arg.v, true)].join(",") + ")" + shape(fn.expr);
					case TBlock(body): "{" + body.map(shape).join(";") + "}";
					case TReturn(value): "return " + shape(value);
					case TVar(v, value): "var " + variable(v, true) + "=" + shape(value);
					case TLocal(v): variable(v, false);
					case TBinop(op, a, b): Std.string(op) + "(" + shape(a) + "," + shape(b) + ")";
					case TConst(TInt(n)): Std.string(n);
					case TConst(TFloat(n)): n;
					case TUnop(op, postfix, value): Std.string(op) + "(" + postfix + "," + shape(value) + ")";
					case TConst(TString(s)): '"' + s + '"';
					case TIdent(name): "ident:" + name;
					case TIf(cond, thenExpr, elseExpr): "if(" + shape(cond) + "," + shape(thenExpr) + "," + shape(elseExpr) + ")";
					case TParenthesis(value): "(" + shape(value) + ")";
					case TMeta(meta, value): meta.name + " " + shape(value);
					case TSwitch(subject, cases, otherwise):
						final input = shape(subject);
						final arms = [for (c in cases) c.values.map(shape).join("|") + ":" + shape(c.expr)];
						"switch " + input + "[" + arms.join(",") + "]" + shape(otherwise);
					case TEnumIndex(value): "index(" + shape(value) + ")";
					case TEnumParameter(value, ctor, slot): 'payload(${shape(value)},${ctor.name},${ctor.index},$slot)';
					case TCall(target, args): shape(target) + "(" + args.map(shape).join(",") + ")";
					case TNew(c, _, args): "new " + c.get().name + "(" + args.map(shape).join(",") + ")";
					case TTypeExpr(TClassDecl(c)): c.get().name;
					case TTypeExpr(TEnumDecl(c)): c.get().name;
					case TField(receiver, FInstance(c, _, f)): shape(receiver) + ".instance:" + c.get().name + "." + f.get().name;
					case TField(receiver, FStatic(c, f)): shape(receiver) + ".static:" + c.get().name + "." + f.get().name;
					case TField(receiver, FEnum(c, f)): shape(receiver) + ".enum:" + c.get().name + "." + f.name;
					case other: throw "unexpected node in " + method + " " + Type.enumConstructor(other);
				};
			}
			rows.push(method + " " + shape(field.expr()));
		}
		return rows.join("\n");
	}

	#if macro
	public static function observe():Void {
		haxe.macro.Context.onGenerate(types -> {
			for (t in types)
				switch t {
					case TInst(c, _) if (c.get().name == "Main"): Sys.println(snapshot(c.get()));
					case _:
				}
		});
	}

	#else
	static function main():Void {
		final dir = "test/fixtures/macro_typed_expr_export";
		final stock = ObservedProcess.run("haxe", [
			"-cp",
			"test",
			"-cp",
			dir,
			"-main",
			"Main",
			"-dce",
			"no",
			"--macro",
			"M14MacroTypedExprExportParityTest.observe()",
			"--interp"
		]);
		final expected = StringTools.trim(stock.stdout);
		if (!stock.succeeded() || !expected.contains("payload(") || !expected.contains("index(") || !expected.contains(":input*")
			|| !expected.contains(":extra*"))
			throw stock.status() + stock.stderr + expected;

		MacroState.reset();
		final file = dir + "/Main.hx";
		final parsed = ParserStage.parse(sys.io.File.getContent(file), file);
		final resolved = new ResolvedModule("Main", file, parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		final loader = new ModuleLoader([M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([resolved]);
		final context = new TyperContext(index, file, "Main", "", [], "Main", loader, []);
		final services = MacroContextHostServices.forCall(file, null, {context: context, loader: loader, generationPhase: true});
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
		final cls = switch wire.getType("Main") {
			case TInst(c, _): c.get();
			case _: throw "missing Main";
		};
		checkForwarding(index.getByFullName("Main"));
		checkGenerationNegation(cls);
		final actual = snapshot(cls);
		if (actual != expected)
			throw "stock\n" + expected + "\nhxhx\n" + actual;
		checkRepeatedExprStableIds(cls);
		checkUntypedRawIdent(cls, wire);
		final guarded = cls.statics.get().filter(f -> f.name == "guarded")[0];
		try {
			guarded.expr();
			throw "accepted a guard without lowering its condition";
		} catch (error:String) {
			if (!error.contains("unsupported") || !error.contains("pattern"))
				throw error;
		}
		checkPreGeneratePhase(file, context, loader);
		MacroState.reset();
		checkCrossControl(file, context, loader);
		MacroState.reset();
		M14MacroGenerationTest.main();
		Sys.println("M14_MACRO_TYPED_EXPR_EXPORT_PARITY:PASS");
	}

	/** An unbraced loop still needs its own index scope. A cloned fallback cannot own the same local twice. */
	static function checkCrossControl(file:String, context:TyperContext, loader:ModuleLoader):Void {
		MacroState.setCompilationDefines(["target.name" => "cross"]);
		final services = MacroContextHostServices.forCall(file, null, {context: context, loader: loader, generationPhase: true});
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
		final fields = switch wire.getType("Main") {
			case TInst(c, _): c.get().statics.get();
			case _: throw "missing cross target Main";
		};
		function read(name:String):MacroExpr
			return fields.filter(f -> f.name == name)[0].expr();
		final loop = read("unbraced");
		if (!loop.expr.match(TFunction({
			expr: {
				expr: TBlock([
					{
						expr: TIf(_, {
							expr: TBlock([{expr: TVar(_, _)}, {expr: TVar(_, _)}, {expr: TWhile(_, _, _)}])
						}, _)
					}
				])
			}
		})))
			throw "unbraced indexed loop must expose its cursor, bound and while";
		for (name in ["guardedLocal", "pairLocal"]) {
			final ids = new Array<Int>();
			final reads = new Array<Int>();
			function inspect(node:MacroExpr):Void {
				switch node.expr {
					case TVar(v, _) if (v.name == "saved"):
						if (ids.contains(v.id))
							throw "duplicated a switch local in " + name;
						ids.push(v.id);
					case TLocal(v) if (v.name == "saved"):
						reads.push(v.id);
					default:
				}
				haxe.macro.TypedExprTools.iter(node, inspect);
			}
			inspect(read(name));
			if (ids.length != (name == "guardedLocal" ? 2 : 4) || ids.join(",") != reads.join(","))
				throw name + " lost fallback declarations or reads: " + ids + " / " + reads;
		}
	}

	/** The exporter must preserve the supplied grouping even when stock optimization can remove it. */
	static function checkGenerationNegation(cls:ClassType):Void {
		final field = cls.statics.get().filter(f -> f.name == "grouped")[0];
		switch field.expr().expr {
			case TFunction({
				expr: {
					expr: TBlock([
						{expr: TVar(_, {expr: TUnop(OpNeg, false, {expr: TParenthesis({expr: TLocal(_)})})})},
						{expr: TVar(_, {expr: TUnop(OpNeg, false, {expr: TParenthesis({expr: TBinop(OpAdd, _, _)})})})},
						{expr: TVar(_, {expr: TConst(TInt(-17))})},
						{expr: TVar(_, {expr: TConst(TInt(-17))})},
						{expr: TVar(_, {expr: TConst(TInt(minimum))})}
					])
				}
			}) if (minimum == -2147483647 - 1):
			case _:
				throw "Generation lost unary grouping or Int32 literal folding";
		}
	}

	/** Only direct, in-order local arguments can bypass the inliner's saves. */
	static function checkForwarding(owner:TyNominalInfo):Void {
		final decl = owner.declarationForSignature(owner.staticMethod("difference"));
		final t = decl.getSignature().getReturnType();
		final callee = CoreExpr.staticMethodRead("difference", decl, TyCallableSignature.fromDeclaration(decl).getFunctionType(), null, true);
		final saves = [];
		final reads = [];
		for (i in 0...2) {
			final name = "arg" + i;
			final arg = new TyLocalBinding(TyLocalId.forSourceDeclaration("caller", i, Parameter, name), name, t, Parameter);
			final save = new TyLocalBinding(TyLocalId.forCompilerTemporary("caller", "inline", i, name), name, t, CompilerTemporary);
			saves.push(CoreExpr.temporary(name, "Int", CoreExpr.localRead(name, t, null, arg), t, null, save));
			reads.push(CoreExpr.localRead(name, t, null, save));
		}
		function forwarded(a:CoreExpr, b:CoreExpr):Bool {
			final call = CoreExpr.call(callee, [a, b], decl, t, null);
			final block = CoreExpr.block(saves.concat([CoreExpr.block([call], t, null)]), t, null);
			return hxhx.macro.MacroGenerationExpressions.forwardedCall(block) != null;
		}
		if (!forwarded(reads[0], reads[1])
			|| forwarded(reads[1], reads[0])
			|| forwarded(CoreExpr.binary("+", reads[0], CoreExpr.intLiteral(1, t, null), t, null), reads[1]))
			throw "Unsafe inline argument forwarding";
	}

	/** Repeated `ClassField.expr()` reads must keep identical raw `TVar.id`s (including enum temporaries). */
	static function checkRepeatedExprStableIds(cls:ClassType):Void {
		function collectIds(e:Null<MacroExpr>, out:Array<String>):Void {
			if (e == null)
				return;
			switch e.expr {
				case TVar(v, init):
					out.push("decl:" + v.name + "#" + v.id);
					collectIds(init, out);
				case TLocal(v):
					out.push("ref:" + v.name + "#" + v.id);
				case TFunction(fn):
					for (arg in fn.args)
						out.push("arg:" + arg.v.name + "#" + arg.v.id);
					collectIds(fn.expr, out);
				case TBlock(el):
					for (child in el)
						collectIds(child, out);
				case TReturn(v):
					collectIds(v, out);
				case TSwitch(s, cases, def):
					collectIds(s, out);
					for (c in cases) {
						for (v in c.values)
							collectIds(v, out);
						collectIds(c.expr, out);
					}
					collectIds(def, out);
				case TIf(c, t, f):
					collectIds(c, out);
					collectIds(t, out);
					collectIds(f, out);
				case TParenthesis(x) | TMeta(_, x) | TEnumIndex(x) | TEnumParameter(x, _, _):
					collectIds(x, out);
				case TBinop(_, a, b):
					collectIds(a, out);
					collectIds(b, out);
				case TCall(t, args):
					collectIds(t, out);
					for (arg in args)
						collectIds(arg, out);
				case TField(r, _):
					collectIds(r, out);
				case _:
			}
		}
		for (name in ["lower", "sample"]) {
			final field = cls.fields.get().concat(cls.statics.get()).filter(f -> f.name == name)[0];
			final first = [];
			final second = [];
			collectIds(field.expr(), first);
			collectIds(field.expr(), second);
			if (first.length == 0 || first.join(",") != second.join(","))
				throw 'unstable TVar IDs across repeated expr() on $name: ${first.join(",")} vs ${second.join(",")}';
		}
	}

	/** Unknown names under `untyped` export as `TIdent` (required by `reflaxe.ocaml`'s `__ocaml__`). */
	static function checkUntypedRawIdent(cls:ClassType, wire:MacroTypeWire):Void {
		final rawMethod = cls.statics.get().filter(f -> f.name == "rawUntyped")[0];
		final typedMethod = rawMethod.expr();
		final okMethod = switch typedMethod.expr {
			case TFunction({
				expr: {
					expr: TBlock([
						{expr: TReturn({expr: TCall({expr: TIdent("__ocaml__")}, [{expr: TConst(TString("1"))}])})}
					])
				}
			}): true;
			case _: false;
		};
		if (!okMethod)
			throw "rawUntyped method lost TIdent(__ocaml__): " + Std.string(typedMethod);
		final typedCall = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro untyped __ocaml__("1"));
		final okCall = switch typedCall.expr {
			case TCall({expr: TIdent("__ocaml__")}, [{expr: TConst(TString("1"))}]): true;
			case _: false;
		};
		if (!okCall)
			throw "typeExpr(untyped __ocaml__) lost TIdent(__ocaml__): " + Std.string(typedCall);
	}

	/** `Context.typeExpr` and pre-generation `ClassField.expr()` must not apply `onGenerate` capture/block filters. */
	static function checkPreGeneratePhase(file:String, context:TyperContext, loader:ModuleLoader):Void {
		final snap = MacroState.captureRequest();
		final preServices = MacroContextHostServices.forCall(file, null, {context: context, loader: loader});
		final preWire = new MacroTypeWire(request -> MacroContextHostServices.handle(preServices, request), hxhxmacrohost.MacroTypedExprWire.method);
		final closureExpr = hxhxmacrohost.MacroTypedExprWire.typeExpr(preWire, macro {
			var x = 1;
			() -> x;
		});
		switch closureExpr.expr {
			case TBlock([{expr: TVar(v, _)}, {expr: TFunction(fn)}]):
				if (v.capture)
					throw "Context.typeExpr must not set TVar.capture=true before generation";
				switch fn.expr.expr {
					case TReturn({expr: TLocal(read)}) | TMeta({name: ":implicitReturn"}, {expr: TReturn({expr: TLocal(read)})})
						if (!read.capture && read.id == v.id):
					case other:
						throw "Context.typeExpr arrow body must stay unwrapped TReturn with capture=false, got " + Std.string(other);
				}
			case other:
				throw "unexpected Context.typeExpr closure shape: " + Std.string(other);
		}
		final preCls = switch preWire.getType("Main") {
			case TInst(c, _): c.get();
			case _: throw "missing Main in pre-generate check";
		};
		final preShift = preCls.statics.get().filter(f -> f.name == "shift")[0].expr();
		switch preShift.expr {
			case TFunction(fn):
				if (fn.args[0].v.capture)
					throw "pre-generation ClassField.expr() must not set TVar.capture=true";
			case other:
				throw "expected TFunction for shift, got " + Std.string(other);
		}
		final preShadow = preCls.statics.get().filter(f -> f.name == "shadow")[0].expr();
		switch preShadow.expr {
			case TFunction(fn):
				switch fn.expr.expr {
					case TReturn(_):
					case other:
						throw "pre-generation single-return method body must stay TReturn, got " + Std.string(other);
				}
			case other:
				throw "expected TFunction for shadow, got " + Std.string(other);
		}
		MacroState.restoreRequest(snap);
	}
	#end
}
