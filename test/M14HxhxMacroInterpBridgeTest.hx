import hxhx.ExprMacroDeclarationSelector.capture;
import hxhx.macro.ExprMacroDispatch;
import hxhx.macro.HxhxMacroInterpRunner;
import hxhx.macro.HxhxMacroInterpRuntime;
import hxhx.macro.HxhxMacroInterpHost;
import hxhxmacrointerp.MacroInterpTypedExprCodec.decodeTypedExpr;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeHandles;
import hxhx.macro.MacroCallTyper;
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpExprCodec.decodeExpr;
import hxhx.macro.MacroRuntimeSession.BuildMacroCallContext;

/** Drive project macros from source through the frontend, interpreter and compiler state. */
class M14HxhxMacroInterpBridgeTest {
	static function check(ok:Bool, message:String):Void {
		if (!ok)
			throw message;
	}

	static function clean():Void
		check(@:privateAccess MacroTypeHandles.activeDepth == 0, "leaked handle scope");

	static function module(path:String, source:String):ResolvedModule {
		final file = ".tmp/" + path.split(".").join("/") + ".hx";
		return new ResolvedModule(path, file, ParserStage.parse(source, file));
	}

	static final initSource = 'import haxe.macro.Compiler;
		import haxe.macro.Context;
		import haxe.macro.Expr;
		class InitMacros {
			static var hits:Int = 0;
			@:overload(function(f:Label->Void):Void {})
			static function send(f:String->Void):Void { f("north"); }
			public static function keyed():String {
				var value = "";
				send(e -> value = e["sky"]);
				return value;
			}
			public static function tick():String {
				hits++;
				var box = new Counter(hits);
				return Type.enumConstructor(Phase.Start) + box.read();
			}
			public static function setup(key:String, n:Int):Void {
				Compiler.define(key, Std.string(n));
				var p = Context.currentPos();
				Context.warning("drop", p);
				Context.info(key, p);
				if (Context.getMessages().length != 2) throw "message count";
				var index = 0;
				Context.filterMessages(function(message) { index++; return index == 2; });
				try {
					Context.filterMessages(function(message) {
						Context.warning("rollback", p);
						throw "predicate";
						return false;
					});
					throw "predicate did not throw";
				} catch (failure:String) {
					if (failure != "predicate" || Context.getMessages().length != 1) throw "rollback";
				}
				Context.registerModuleDependency("Target", "config.json");
				Compiler.addClassPath("generated");
				Compiler.addGlobalMetadata("Target", "@:keep");
				Compiler.include("haxe.io.Bytes");
				Compiler.emitOcamlModule("GeneratedCode", "let value = 42");
				Context.defineType({name:"Extra", pack:[], pos:p, kind:TypeDefKind.TDClass(), fields:[]});
				Context.defineModule("Generated", [{name:"Generated", pack:[], pos:p, kind:TypeDefKind.TDClass(), fields:[]}]);
				try {
					Context.defineModule("wrong.Path", [{name:"Path", pack:[], pos:p, kind:TypeDefKind.TDClass(), fields:[]}]);
					throw "invalid module accepted";
				} catch (msg:String) {
					if (msg.indexOf("macro context: invalid:") != 0) throw msg;
				}
				Context.onAfterTyping(function(types) { Compiler.define("typed", key); });
				Context.onGenerate(function(types) { Compiler.define("generated", Context.definedValue(key)); }, false);
				Context.onAfterGenerate(function() { Compiler.define("done", key); });
			}
		}
		abstract Label(String) { @:op([]) public function read(k:String):String return this + k; }
		enum Phase { Start; End; }
		class Counter {
			var delta:Int = 2;
			var value:Int;
			public function new(n:Int) { this.value = n; }
			public function read():Int return this.value + delta;
		}';

	static final buildSource = 'import haxe.macro.Expr;
		import haxe.macro.Context;
		import haxe.macro.TypeTools;
		class BuildMacros {
			public static macro function addTagged(name:String, n:Int):Array<Field> {
				var fields = Context.getBuildFields();
				var local = TypeTools.toString(Context.getLocalType());
				if (local != (name == "inherited" ? "Child" : "Target")) throw "wrong local";
				if (Context.getCallArguments() != null) throw "unexpected arguments";
				if (Context.definedValue("tier2") != Std.string(n)) return null;
				var p = Context.currentPos();
				var t = Context.toComplexType(Context.getType("Int"));
				var body = Context.parse("return " + Std.string(n), p);
				fields.push({name:name, access:[Access.APublic, Access.AStatic], pos:p, kind:FieldType.FFun({args:[], ret:t, expr:body})});
				return fields;
			}
		}';

	static final exprSource = 'import haxe.macro.Context;
		import haxe.macro.Expr;
		import haxe.macro.TypeTools;
		class ExprMacros {
			static var previous:Expr;
			public static macro function expand(x:Expr, ?omitted:Expr):Expr {
				if (omitted == null || haxe.macro.ExprTools.toString(omitted) != "null") throw "missing syntax";
				var t = Context.follow(Context.typeof(x));
				var typed = Context.typeExpr(x);
				var ct = Context.toComplexType(t);
				if (previous != null && TypeTools.toString(Context.typeExpr(previous).t) != "Int") throw "old handle";
				var stored = Context.storeTypedExpr(typed);
				previous = stored;
				var text = Context.storeExpr(Context.parse(\'"sample"\', x.pos));
				if (TypeTools.toString(Context.typeof(text)) != "String") throw "stored typeof";
				var reopened = Context.getTypedExpr(Context.typeExpr(stored));
				if (haxe.macro.ExprTools.toString(reopened) != "17") throw "retrieval";
				if (!Context.defined("tier2")) throw "define";
				if (Context.getDefines().get("tier2") != "42") throw "define map";
				if (Context.getClassPath().indexOf("generated") < 0) throw "class path";
				if (TypeTools.toString(Context.typeExpr(Context.storeExpr(x)).t) != "Int") throw "storage";
				if (TypeTools.toString(Context.getExpectedType()) != "Int") throw "expected type";
				if (!Context.unify(Context.makeMonomorph(), Context.followWithAbstracts(t))) throw "monomorph";
				if (!Context.unify(typed.t, Context.resolveType(ct, x.pos))) throw "unification";
				if (TypeTools.toString(t) != "Int") throw "type string";
				if (Context.getCallArguments().length != 1) throw "arguments";
				if (Context.getBuildFields() != null) throw "build fields leaked";
				var count = Context.getLocalImports().length;
				try {
					Context.withImports(["haxe.io.Bytes"], [], function() {
						Context.parseInlineString(")", x.pos);
						return x;
					});
					throw "expected a parse error";
				} catch (err:haxe.macro.Error) {
					if (err.pos == null || Context.getLocalImports().length != count) throw "failed parse scope";
				}
				var result = Context.withImports(["haxe.io.Bytes"], [], function() {
					if (Context.getLocalImports().length != count + 1) throw "missing import";
					return Context.parse("40 + 2", x.pos);
				});
				if (Context.getLocalImports().length != count) throw "leaked import";
				return result;
			}
			public static macro function fail(x:Expr):Expr {
				return Context.withImports(["haxe.io.Bytes"], [], function() {
					Context.error("bad arg", x.pos);
					return x;
				});
			}
		}';

	/** The portable adapter also accepts stored syntax handles directly.
		Check that a nested compiler call cannot steal its parent's refs. */
	static function checkHost(site:MacroCallTyper):Void {
		final host = new HxhxMacroInterpHost(["base"]);
		final call:hxhx.macro.HxhxMacroInterpHost.InterpCallSite = {file: site.context.getFilePath(), typer: site};
		final api = host.adapter;
		final key = host.invoke(call, () -> {
			final value = api.parse("64", api.currentPos());
			final typed = api.typeExpr(value);
			final handle = api.storeTypedExpr(typed);
			final outer = api.typeof(value);
			try {
				api.withImports(["haxe.io.Bytes"], [], () -> throw new haxe.Exception("stop"));
				throw "failure lost";
			} catch (error:haxe.Exception) {
				check(error.message == "stop" && api.getLocalImports().length == 0, "exception cleanup");
			}
			host.invoke(call, () -> api.getType("String"));
			check(api.typeToString(outer) == "Int", "outer handle invalid");
			check(api.getClassPath().join(",") == "generated,base", "added path precedes base");
			check(decodeTypedExpr(api.getTypedExpr(handle)).expr.match(TConst(TInt(64))), "stored handle");
			return handle;
		});
		clean();
		host.invoke(call, () -> {
			final recovered = api.getTypedExpr(key);
			check(api.typeToString(hxhxmacrointerp.MacroInterpTypedTools.member(recovered, "t")) == "Int", "stored type reference");
			check(decodeTypedExpr(recovered).expr.match(TConst(TInt(64))), "request storage");
			return true;
		});
		clean();
		final fatal = try {
			host.invoke(call, () -> {
				api.fatalError("stop", api.currentPos());
				return false;
			});
			throw "fatal error lost";
		} catch (error:TyperError)
			error.message;
		check(fatal == hxhx.macro.InProcMacroSession.reportedAt("stop", {file: call.file, min: 0, max: 0}, call.file).message, "fatal position");
		clean();
		final other = new HxhxMacroInterpHost([]);
		try {
			other.invoke(call, () -> other.adapter.getTypedExpr(key));
			throw "stored handle escaped";
		} catch (msg:String) {
			check(msg == "the macro failed: Invalid stored expression", "wrong storage error");
		}
		clean();
	}

	/** Cross the VM value codec twice, with a new compiler handle epoch on every entry. */
	static function storedCases(host:HxhxMacroInterpHost, call:InterpCallSite):Void {
		final api = host.adapter;
		function roundTrip(text:String, inspect:(haxe.macro.Type.TypedExpr, Expr) -> Void):Void {
			final handle = host.invoke(call, () -> api.storeTypedExpr(api.typeExpr(api.parse(text, api.currentPos()))));
			host.invoke(call, () -> {
				final value = api.typeExpr(handle);
				final tree = decodeTypedExpr(value);
				inspect(tree, decodeExpr(api.typedToExpr(value)));
				return true;
			});
		}
		function describe(t:haxe.macro.Type):String {
			final wire = @:privateAccess host.frame.wire;
			return wire.toString(wire.follow(t, false));
		}
		probe("quoted handles", () -> {
			host.invoke(call, () -> {
				final stored:Expr = decodeExpr(api.storeExpr(api.parse('"suffix"', api.currentPos())));
				final sum:Expr = macro $stored + "!";
				final items:Expr = macro [$stored];
				check(api.typeToString(api.typeof(hxhxmacrointerp.MacroInterpExprCodec.encodeExpr(sum))) == "String", "quoted sum");
				final typed = api.typeExpr(hxhxmacrointerp.MacroInterpExprCodec.encodeExpr(items));
				check(describe(decodeTypedExpr(typed).t) == "Array<String>", "quoted array");
				return true;
			});
		});
		probe("stored constructor", () -> roundTrip("new Box<String>()", (tree, syntax) -> {
			switch tree.expr {
				case TNew(c, [param], []):
					check(c.get().name == "Box" && describe(param) == "String", "constructor refs");
				default: throw "missing constructor";
			}
			check(syntax.expr.match(ENew({name: "Box", params: [TPType(TPath({name: "String"}))]}, [])), "constructor syntax");
		}));
		probe("static method", () -> roundTrip("Std.string(1)", (tree, syntax) -> {
			switch tree.expr {
				case TCall({expr: TField({expr: TTypeExpr(TClassDecl(owner))}, FStatic(c, cf))}, _):
					check(owner.get().name == "Std" && c.get().name == "Std" && cf.get().name == "string", "static refs");
					check(describe(cf.get().type).indexOf("String") >= 0, "method type");
				default: throw "missing method";
			}
			check(syntax.expr.match(ECall({expr: EField({expr: EConst(CIdent("Std"))}, "string")}, [{expr: EConst(CInt("1"))}])), "static syntax");
		}));
		probe("enum constructor", () -> roundTrip("Phase.Start", (tree, syntax) -> {
			switch tree.expr {
				case TField({expr: TTypeExpr(TEnumDecl(owner))}, FEnum(e, ef)):
					check(owner.get().name == "Phase" && e.get().name == "Phase" && describe(ef.type) == "Phase", "enum refs");
				default: throw "missing enum";
			}
			check(syntax.expr.match(EField({expr: EConst(CIdent("Phase"))}, "Start")), "enum syntax");
		}));
		probe("field references", () -> roundTrip('{plain:"a".length, closure:"b".charAt, record:({n:3}).n}', (tree, syntax) -> {
			switch tree.expr {
				case TObjectDecl([
					{expr: {expr: TField(_, FInstance(c, _, f))}},
					{expr: {expr: TField(_, FClosure({c: owner}, method))}},
					{expr: {expr: TField(_, FAnon(field))}}
				]):
					check(c.get().name == "String" && describe(f.get().type) == "Int", "instance");
					check(owner.get().name == "String" && describe(method.get().type).indexOf("String") >= 0, "closure");
					check(describe(field.get().type) == "Int", "anonymous");
				default: throw "missing field accesses";
			}
			check(syntax.expr.match(EObjectDecl([{quotes: Unquoted}, _, _])), "field quotes");
		}));
		probe("typed function and control flow", () -> {
			final handle = host.invoke(call, () -> {
				final seed = decodeTypedExpr(api.typeExpr(api.parse("7", api.currentPos())));
				final enumValue = decodeTypedExpr(api.typeExpr(api.parse("Phase.Start", api.currentPos())));
				function node(def:haxe.macro.Type.TypedExprDef):haxe.macro.Type.TypedExpr
					return {expr: def, pos: seed.pos, t: seed.t};
				final constructor = switch enumValue.expr {
					case TField(_, FEnum(_, ef)): ef;
					default: throw "enum field";
				};
				final local:haxe.macro.Type.TVar = {
					name: "k",
					id: 77,
					t: seed.t,
					capture: false,
					isStatic: false,
					meta: null,
					extra: {params: [{name: "P", t: enumValue.t, defaultType: seed.t}], expr: enumValue}
				};
				final sum = node(TBinop(OpAdd, seed, seed));
				final target = switch enumValue.expr {
					case TField({expr: TTypeExpr(m)}, _): m;
					default: throw "enum owner";
				};
				final body = node(TBlock([
					node(TVar(local, seed)),
					node(TFor(local, node(TArrayDecl([seed])), node(TContinue))),
					node(TWhile(seed, node(TBreak), false)),
					node(TSwitch(seed, [
						{
							values: [seed],
							expr: node(TEnumIndex(enumValue))
						}
					],
						node(TEnumParameter(enumValue, constructor, 0)))),
					node(TTry(node(TCast(seed, target)), [{v: local, expr: node(TLocal(local))}])),
					node(TObjectDecl([
						{name: "a-b", expr: seed},
						{name: "class", expr: seed},
						{name: "key", expr: seed}
					])),
					node(TBinop(OpMult, sum, seed)),
					node(TBinop(OpSub, seed, sum)),
					node(TUnop(OpNeg, false, sum))
				]));
				final fn = node(TFunction({args: [{v: local, value: node(TParenthesis(enumValue))}], t: seed.t, expr: body}));
				return api.storeTypedExpr(hxhxmacrointerp.MacroInterpTypedExprCodec.encodeTypedExpr(fn));
			});
			host.invoke(call, () -> {
				final value = api.typeExpr(handle);
				switch decodeTypedExpr(value).expr {
					case TFunction({args: [{v: v, value: {expr: TParenthesis({expr: TField(_, FEnum(r, ef))})}}], expr: {expr: TBlock(nodes)}}):
						check(r.get().name == "Phase" && describe(ef.type) == "Phase", "default refs");
						check(describe(v.extra.params[0].t) == "Phase"
							&& describe(v.extra.params[0].defaultType) == "Int", "local extra params");
						check(describe(v.extra.expr.t) == "Phase" && nodes[0].expr.match(TVar(_, _)), "extra expression");
						switch nodes[3].expr {
							case TSwitch(_, _, {expr: TEnumParameter(_, parameter, _)}): check(describe(parameter.type) == "Phase", "enum parameter");
							default: throw "switch shape";
						}
					default: throw "function shape";
				}
				switch decodeExpr(api.typedToExpr(value)).expr {
					case EFunction(FAnonymous, {args: [{value: {expr: EParenthesis(_)}}], expr: {expr: EBlock(nodes)}}):
						check(nodes[0].expr.match(EVars([{name: "k", type: TPath(_)}])), "var syntax");
						check(nodes[1].expr.match(EFor({expr: EBinop(OpIn, _, _)}, {expr: EContinue})), "for syntax");
						check(nodes[2].expr.match(EWhile(_, {expr: EBreak}, false)), "while syntax");
						check(nodes[3].expr.match(ESwitch(_, [{expr: {expr: ECall({expr: EField(_, "enumIndex")}, _)}}],
							{expr: EArray({expr: ECall({expr: EField(_, "enumParameters")}, _)}, _)})),
							"switch syntax");
						check(nodes[4].expr.match(ETry({expr: ECast(_, TPath({name: "Phase"}))}, [{name: "k"}])), "try syntax");
						check(nodes[5].expr.match(EObjectDecl([{quotes: Quoted}, {quotes: Quoted}, {quotes: Unquoted}])), "object syntax");
						check(nodes[6].expr.match(EBinop(OpMult, {expr: EParenthesis(_)}, _))
							&& nodes[7].expr.match(EBinop(OpSub, _, {expr: EParenthesis(_)}))
							&& nodes[8].expr.match(EUnop(OpNeg, false, {expr: EParenthesis(_)})),
							"operator precedence");
					default: throw "function syntax";
				}
				return true;
			});
		});
		probe("recursive handle", () -> {
			host.invoke(call, () -> {
				final id = @:privateAccess host.stored.length;
				final key = decodeTypedExpr(api.typeExpr(api.parse(Std.string(id), api.currentPos())));
				final loop:haxe.macro.Type.TypedExpr = {pos: key.pos, t: key.t, expr: TMeta({name: ":storedTypedExpr", pos: key.pos, params: []}, key)};
				final stored = api.storeTypedExpr(hxhxmacrointerp.MacroInterpTypedExprCodec.encodeTypedExpr(loop));
				fails(() -> host.expand(decodeExpr(stored)), "Cyclic or deeply nested stored expression");
				return true;
			});
		});
	}

	static final reviewSource = 'import haxe.macro.Context;
		import haxe.macro.Compiler;
		import haxe.macro.Expr;
		import haxe.macro.TypeTools;
		class BridgeCases {
			static var saved:Expr;
			public static function definitions():Void {
				var p = Context.currentPos();
				var x = Context.storeExpr(macro $$v{99});
				var y = Context.storeTypedExpr(Context.typeExpr(macro $$v{99}));
				Context.defineType({name:"StoredField", pack:[], pos:p, kind:TypeDefKind.TDClass(),
					fields:[{name:"n", pos:p, kind:FieldType.FVar(null, x)}]});
				Context.defineModule("StoredBody", [{name:"StoredBody", pack:[], pos:p, kind:TypeDefKind.TDClass(),
					fields:[{name:"read", pos:p, kind:FieldType.FFun({args:[], expr:{expr:ExprDef.EReturn(y), pos:p}})}]}]);
			}
			public static function resolveStored():String {
				var stored = Context.storeExpr(macro $$v{99});
				var ct = ComplexType.TPath({pack:[], name:"Sized", params:[TypeParam.TPExpr(stored)]});
				return TypeTools.toString(Context.resolveType(ct, Context.currentPos()));
			}
			public static macro function remember(x:Expr):Expr {
				saved = Context.storeTypedExpr(Context.typeExpr(x));
				return Context.parse("1",x.pos);
			}
			public static macro function reopen():Expr {
				var typed = Context.typeExpr(saved);
				if (TypeTools.toString(Context.follow(typed.t)) == "") throw "missing stored type";
				return Context.getTypedExpr(typed);
			}
			public static macro function stored(x:Expr):Expr return Context.storeExpr(x);
			public static macro function typed(x:Expr):Expr return Context.storeTypedExpr(Context.typeExpr(x));
			public static macro function syntax(x:Expr):Expr return Context.getTypedExpr(Context.typeExpr(x));
			public static macro function nested(x:Expr):Expr {
				var stored = Context.storeExpr(x);
				var prefix = "prefix";
				var suffix = Context.parse(\'"!"\', x.pos);
				var sum:Expr = {expr:ExprDef.EBinop(Binop.OpAdd, stored, suffix), pos:x.pos};
				var items:Expr = {expr:ExprDef.EArrayDecl([stored]), pos:x.pos};
				if (TypeTools.toString(Context.typeof(sum)) != "String") throw "nested typeof";
				if (TypeTools.toString(Context.typeof(items)) != "Array<String>") throw "nested array typeof";
				if (TypeTools.toString(Context.typeExpr(items).t) != "Array<String>") throw "nested typeExpr";
				return {expr:ExprDef.EBinop(Binop.OpAdd, Context.makeExpr(prefix, x.pos), stored), pos:x.pos};
			}
			public static macro function fields():Array<Field> {
				var x = Context.storeExpr(Context.parse("71", Context.currentPos()));
				var y = Context.storeTypedExpr(Context.typeExpr(Context.parse("93", Context.currentPos())));
				var p = Context.currentPos();
				return [
					{name:"v", pos:p, kind:FieldType.FVar(null, x)},
					{name:"f", pos:p, kind:FieldType.FFun({args:[{name:"arg", value:y}], expr:{expr:ExprDef.EReturn(x),pos:p}})},
					{name:"p", pos:p, kind:FieldType.FProp("default", "null", null, {expr:ExprDef.EBinop(Binop.OpAdd, y, x),pos:p})}
				];
			}
			public static macro function numeric(x:Float, y:Null<Float>, a:Array<Float>, b:Null<Array<Float>>):Expr {
				if (x*x != 1e10 || y*y != 1e10 || a[0]*a[0] != 1e10 || b[0]*b[0] != 1e10) throw "integer arithmetic";
				return macro $$v{x};
			}
			public static macro function numericField(x:Float):Array<Field> {
				if (x*x != 1e10) throw "integer arithmetic";
				return [{name:"n", pos:Context.currentPos(), kind:FieldType.FVar(null, macro $$v{x})}];
			}
			public static function reenter():Void {}
			public static macro function outer():Array<Field> {
				var cls = Context.getLocalClass();
				if (cls.get().name != "Target" || Context.getBuildFields()[0].name != "keep") throw "outer entry";
				BridgeCases.reenter();
				if (cls.get().name != "Target" || Context.getLocalClass().get().name != "Target") throw "outer class";
				return Context.getBuildFields();
			}
			public static macro function inner():Array<Field> {
				if (Context.getLocalClass().get().name != "Child") throw "inner build class";
				return Context.getBuildFields();
			}
			public static macro function inside():Expr {
				if (Context.getBuildFields() != null || Context.getLocalClass().get().name != "Caller") throw "inner expression scope";
				if (Context.getLocalMethod() != "run") throw "local method";
				return Context.parse("83",Context.currentPos());
			}
			public static function explode():Void throw new haxe.Exception("boom");
			public static macro function failBuild():Array<Field> throw "bad build";
			public static macro function failExpr():Expr throw "bad expression";
			public static function hooks():Void {
				Context.onGenerate(function(types) {
					Compiler.define("hookClass", TypeTools.toString(types[0]));
				});
			}
		}';

	static function fails(run:() -> Void, expected:String):Void {
		final message = try {
			run();
			null;
		} catch (s:String)
			s catch (e:haxe.Exception) e.message;
		check(message != null && message.indexOf(expected) >= 0, 'expected "$expected", received "$message"');
	}

	/** Keep failures independent so each target exercises all the bridge boundaries. */
	static final failures:Array<String> = [];

	static function probe(name:String, run:() -> Void):Void {
		try
			run()
		catch (s:String)
			failures.push(name + ": " + s)
		catch (e:TyperError)
			failures.push(name + ": " + e.message)
		catch (e:haxe.Exception)
			failures.push(name + ": " + e.message);
		clean();
	}

	static function loaderCases(paths:Array<String>):Void {
		function load(modules:Array<ResolvedModule>):HxhxMacroInterpRunner {
			final index = TyperIndex.buildHeaders(modules);
			final loader = new ModuleLoader(paths, new haxe.ds.StringMap<String>(), index, null, false, null, null,
				MacroCompilationContext.forMacroClassPaths([".tmp"], paths));
			loader.markResolvedAlready(modules);
			return new HxhxMacroInterpRunner(index, loader, modules.map(ResolvedModule.getModulePath), paths);
		}
		probe("enum default", () -> {
			final runner = load([
				module("Defaults", 'class Defaults {
				static function helper(p:Phase = Phase.Start):String return Type.enumConstructor(p);
				public static function run():String return Defaults.helper();
			} enum Phase { Start; End; }')
			]);
			check(runner.runInitDeclaration("Defaults.run", []) == "Start", "wrong enum");
		});
		// Class and method parameters can have the same spelling. The
		// function body's argument and result must use the method's ref.
		probe("method parameter identity", () -> {
			final runner = load([
				module("Pocket", "class Pocket<T> { public function keep<T>(input:T):T return input; }")
			]);
			final cls = @:privateAccess runner.program.classes.get("Pocket").get();
			final method = cls.fields.get()[0];
			switch [cls.params[0].t, method.params[0].t, method.expr().expr] {
				case [
					TInst(outer, []),
					TInst(inner, []),
					TFunction({args: [{v: {t: TInst(arg, [])}}], t: TInst(result, [])})
				]:
					check(inner != outer && inner == arg && inner == result, "lost method type parameter");
				default: throw "expected a generic method";
			}
		});
		probe("empty map alias", () -> {
			final runner = load([
				module("Tints", 'typedef Rack<T> = Map<String,T>;
				class Tints {
					public static function run():String {
						var slots:Rack<Int> = [];
						var written = slots["quartz"] = 11;
						return written + "/" + slots["quartz"];
					}
				}')
			]);
			check(runner.runInitDeclaration("Tints.run", []) == "11/11", "lost map key type");
		});
		probe("duplicate literal map key", () -> fails(() -> load([
			module("Repeats", 'class Repeats { static function dormant() return [7 => "sky", 7 => "sea"]; }')
		]), "Duplicate key"));
		probe("field namespaces", () -> {
			final runner = load([
				module("Slots", 'class Slots {
				var x:Int;
				static var x:Int = 2;
				public function new() {}
				public static function run():String return Std.string(Slots.x) + "/" + Std.string(new Slots().x);
			}')
			]);
			check(runner.runInitDeclaration("Slots.run", []) == "2/null", "initializer crossed field namespaces");
		});
		probe("backing field metadata", () -> {
			final runner = load([
				module("Gauge", 'class Gauge {
					@:isVar public var level(get,never):Int;
					function get_level():Int return level;
				}')
			]);
			final cls = @:privateAccess runner.program.classes.get("Gauge").get();
			final field = [for (f in cls.fields.get()) if (f.name == "level") f][0];
			check(field.meta.has(":isVar"), "missing backing field marker");
			@:privateAccess hxhx.macro.HxhxMacroInterpProgramLoader.restoreIsVar(field);
			check(field.meta.extract(":isVar").length == 1, "duplicate backing field marker");
		});
		probe("exception subclass", () -> {
			final runner = load([
				module("Errors", 'class Errors {
				public static function run():String {
					try { throw new MyError("handled"); } catch (e:MyError) { return e.message; }
				}
			} class MyError extends haxe.Exception { public function new(msg:String) { super(msg); } }')
			]);
			check(runner.runInitDeclaration("Errors.run", []) == "handled", "subclass message");
		});
		// Eval erases a catch class's parameters. Keep the concrete type on
		// the retrieved value and reject a specialized catch before execution.
		probe("specialized catch", () -> fails(() -> load([
			module("Specialized", 'class Specialized {
				public static function run() {
					try throw [1] catch (items:Array<Int>) return items.length;
				}
			}')
		]), "Unsupported catch type parameter"));
		probe("Any promotion evaluates each initializer once", () -> {
			final runner = load([
				module("Parcel", 'class Parcel {
					static var reads = 0;
					static function pull():Any {
						reads++;
						return reads == 1 ? "mint" : null;
					}
					public static function run():String {
						final first:String = pull();
						final last:String = pull();
						return first + "/" + (last == null) + "/" + reads;
					}
				}')
			]);
			check(runner.runInitDeclaration("Parcel.run", []) == "mint/true/2", "lost value or repeated read");
		});
		probe("cyclic returns and throws", () -> {
			final runner = load([
				module("Cycles", 'import haxe.ds.StringMap;
				class Cycles {
					public var self:Cycles;
					public var map:StringMap<Cycles>;
					public function new() { this.self = this; }
					static function instance():Cycles return new Cycles();
					static function mapping(c:Cycles):StringMap<Cycles> {
						c.map = new StringMap<Cycles>();
						c.map.set("self", c);
						return c.map;
					}
					static function error():MyError return new MyError("boom");
					public static function run():String {
						var c = Cycles.instance();
						try { throw c; } catch (e:Cycles) { if (e != c || e.self != c) throw "instance"; }
						var m = Cycles.mapping(c);
						try { throw m; } catch (e:StringMap<Any>) {
							final found:Cycles = e.get("self");
							if (e != m || found != c || found.map != m) throw "map";
						}
						var err = Cycles.error();
						try { throw err; } catch (e:MyError) { if (e != err) throw "error"; return e.message; }
					}
				}
				class MyError extends haxe.Exception { public function new(msg:String) { super(msg); } }')
			]);
			check(runner.runInitDeclaration("Cycles.run", []) == "boom", "cyclic exception");
		});
		probe("shadowed static initializer", () -> {
			final runner = load([module("Both", "class Both { static var x:Int = 2; var x:Int = 7; }")]);
			final cls = @:privateAccess runner.program.classes.get("Both").get();
			check(cls.statics.get()[0].expr().expr.match(TConst(TInt(2)))
				&& cls.fields.get()[0].expr().expr.match(TConst(TInt(7))), "mixed initializers");
		});
		probe("duplicate constructor", () -> fails(() -> load([
			module("Twice", "class Twice { public function new() {} public function new(n:Int) {} }")
		]), "Ambiguous macro declaration Twice.new"));
		// Public secondary types share a package namespace. Private types and
		// generated implementation classes have a module-local runtime name.
		function shared(pack:String, owner:String, visibility:String, kind:String):ResolvedModule {
			return module('$pack.$owner', 'package $pack;
				class $owner {
					public static function run():String return Stamp.read();
				}
				$visibility $kind {
					public static function read():String return "$owner";
				}');
		}
		for (kind in ["class Stamp", "abstract Stamp(Int)"]) {
			probe("private " + kind, () -> {
				final runner = load([
					shared("grove", "Pine", "private", kind),
					shared("grove", "Fir", "private", kind)
				]);
				for (owner in ["Pine", "Fir"]) {
					check(runner.runInitDeclaration('grove.$owner.run', []) == owner, "wrong private method");
					final name = kind == "class Stamp" ? "Stamp" : "Stamp_Impl_";
					check(@:privateAccess runner.program.classes.exists('grove._$owner.$name'), "missing private owner");
				}
			});
			probe("separate packages " + kind, () -> {
				final runner = load([shared("ridge", "Ash", "", kind), shared("dale", "Elm", "", kind)]);
				check(runner.runInitDeclaration("ridge.Ash.run", []) == "Ash"
					&& runner.runInitDeclaration("dale.Elm.run", []) == "Elm", "wrong public method");
			});
			probe("duplicate public " + kind,
				() -> fails(() -> load([shared("grove", "Pine", "", kind), shared("grove", "Fir", "", kind)]), "Duplicate macro type grove.Stamp"));
		}
		probe("private field-only abstracts", () -> {
			function fields(owner:String)
				return module('grove.$owner', 'package grove;
					private abstract Grove(String) { public static var name:String = "$owner"; }
					private enum abstract Kind(String) to String { var Tag = "tag-$owner"; }
					class $owner {
						public static function run():String return Grove.name + "/" + Kind.Tag;
					}');
			final runner = load([fields("Pine"), fields("Fir")]);
			for (owner in ["Pine", "Fir"])
				check(runner.runInitDeclaration('grove.$owner.run', []) == '$owner/tag-$owner', "wrong abstract fields");
		});
		probe("private typedefs", () -> {
			final runner = load([
				module("grove.Pine", "package grove; class Pine {} private typedef Stamp = Int;"),
				module("grove.Fir", "package grove; class Fir {} private typedef Stamp = String;")
			]);
			for (owner in ["Pine", "Fir"])
				check(@:privateAccess runner.program.declaringModules.get('grove._$owner.Stamp') == 'grove.$owner', "missing private typedef");
		});
		for (other in ["typedef Stamp = String;", "class Stamp {}"])
			probe("public typedef vs " + other, () -> fails(() -> load([
				module("grove.Pine", "package grove; class Pine {} typedef Stamp = Int;"),
				module("grove.Fir", 'package grove; class Fir {} $other')
			]), "Duplicate macro type grove.Stamp"));
		probe("typedef rollback", () -> {
			final runner = load([module("grove.Pine", "package grove; class Pine {} class Stamp {}")]);
			final next = module("grove.Fir", "package grove; typedef Leaf = String; typedef Stamp = Int;");
			final index = TyperIndex.buildHeaders([next]);
			final loader = new ModuleLoader(paths, new haxe.ds.StringMap<String>(), index, null, false);
			loader.markResolvedAlready([next]);
			fails(() -> runner.extend(index, loader, ["grove.Fir"], _ -> true), "Duplicate macro type grove.Stamp");
			final names = @:privateAccess runner.program.declaringModules;
			check(!names.exists("grove.Leaf") && names.get("grove.Stamp") == "grove.Pine", "leaked typedef reservation");
		});
		probe("repeated private declaration",
			() -> fails(() -> load([module("Forest", "class Forest {} private class Twig {} private class Twig {}")]), "Duplicate macro type"));
		probe("duplicate VM name", () -> fails(() -> load([
			module("First", "class First {} class Overlap {}"),
			module("Second", "class Second {} enum Overlap { One; }")
		]), "Duplicate macro type Overlap"));
	}

	/** A registered VM callback models compiler re-entry without emulating its build state. */
	static function bridgeCases(runner:HxhxMacroInterpRunner, site:MacroCallTyper, outer:BuildMacroCallContext, inner:BuildMacroCallContext):Void {
		final host = @:privateAccess runner.host;
		final call:InterpCallSite = {file: site.context.getFilePath(), typer: site};
		probe("stored definitions", () -> {
			runner.runInitDeclaration("BridgeCases.definitions", [], call.file, site);
			function defined(name:String):HxClassDecl {
				for (m in MacroState.listDefinedModules())
					if (ResolvedModule.getModulePath(m) == name)
						return HxModuleDecl.getMainClass(ResolvedModule.getParsed(m).getDecl());
				throw "missing " + name;
			}
			check(HxFieldDecl.getInit(HxClassDecl.getFields(defined("StoredField"))[0]).match(EInt(99)), "stored initializer");
			check(HxClassDecl.getFunctions(defined("StoredBody"))[0].getFirstReturnExpr().match(EInt(99)), "stored method");
		});
		probe("stored type parameter", () -> {
			final resolved = runner.runInitDeclaration("BridgeCases.resolveStored", [], call.file, site);
			check(resolved == "Sized<99>", resolved);
		});
		storedCases(host, call);
		function expand(text:String):ExprMacroDispatchResult {
			final selected = capture(HxParser.parseExprText("BridgeCases." + text), site.context, {visibility: Known([]), isStaticContext: true}, site.loader);
			return runner.expandSelected(new ExprMacroDispatchRequest(selected.getDeclaration(), selected.getArguments(), call.file, "Caller", site));
		}
		probe("stored across selected calls", () -> {
			function reopen(source:String):ExprMacroDispatchResult {
				check(expand('remember($source)').match(Expanded(EInt(1))), "store failed");
				return expand("reopen()");
			}
			check(reopen("new Box<String>()").match(Expanded(ENew(_, []))), "stored constructor");
			check(reopen("Std.string(1)").match(Expanded(ECall(EField(_, "string"), [EInt(1)]))), "stored call");
			check(reopen("Phase.Start").match(Expanded(EField(_, "Start"))), "stored enum");
		});
		probe("stored result", () -> check(expand("stored(71)").match(Expanded(EInt(71))), "lost value"));
		probe("static syntax", () -> check(expand("syntax(Std.string(1))").match(Expanded(ECall(EField(_, "string"), [EInt(1)]))), "lost call"));
		probe("enum syntax", () -> check(expand("syntax(Phase.Start)").match(Expanded(EField(_, "Start"))), "lost enum"));
		probe("typed result", () -> check(expand("typed(93)").match(Expanded(EInt(93))), "lost value"));
		probe("nested syntax", () -> check(expand('nested("suffix")').match(Expanded(EBinop("+", EString("prefix"), EString("suffix")))), "lost splice"));
		probe("stored build results", () -> {
			final fields = runner.runBuildDeclaration("BridgeCases.fields", [], outer);
			check(fields[0].kind.match(FVar(_, {expr: EConst(CInt("71"))})), "variable");
			check(fields[1].kind.match(FFun({args: [{value: {expr: EConst(CInt("93"))}}], expr: {expr: EReturn({expr: EConst(CInt("71"))})}})), "method");
			check(fields[2].kind.match(FProp(_, _, _, {expr: EBinop(OpAdd, {expr: EConst(CInt("93"))}, {expr: EConst(CInt("71"))})})), "property");
		});
		probe("float parameters", () -> check(expand("numeric(100000,100000,[100000],[100000])").match(Expanded(EFloat(100000.0))), "float splice"));
		probe("build float parameter", () -> {
			final fields = runner.runBuildDeclaration("BridgeCases.numericField", [EInt(100000)], outer);
			check(fields[0].kind.match(FVar(_, {expr: EConst(CFloat(_))})), "build float splice");
		});
		probe("re-entry", () -> {
			final cls = @:privateAccess runner.program.classes.get("BridgeCases").get();
			final program = @:privateAccess runner.session.program;
			var entered = false;
			program.register(cls, "reenter", VBuiltin("reenter", _ -> {
				check(expand("inside()").match(Expanded(EInt(83))), "inner expression");
				final fields = runner.runBuildDeclaration("BridgeCases.inner", [], inner);
				check(fields[0].name == "original", "inner fields");
				entered = true;
				return VNull;
			}));
			final fields = runner.runBuildDeclaration("BridgeCases.outer", [], outer);
			check(entered && fields[0].name == "keep", "outer fields");
		});
		probe("missing build target",
			() -> fails(() -> runner.runBuildDeclaration("BridgeCases.inner", [], {filePath: call.file, typer: site}), "No build target"));
		probe("init exception",
			() -> fails(() -> runner.runInitDeclaration("BridgeCases.explode", [], "config.hxml", site),
				"config.hxml: init macro BridgeCases.explode: the macro failed: boom"));
		probe("build failure",
			() -> fails(() -> runner.runBuildDeclaration("BridgeCases.failBuild", null, outer),
				outer.filePath + ": build macro BridgeCases.failBuild: the macro failed: bad build"));
		probe("expression failure",
			() -> fails(() -> expand("failExpr()"), call.file + ": expression macro BridgeCases.failExpr: the macro failed: bad expression"));
		probe("after init registration", () -> fails(() -> host.adapter.onAfterInitMacros(() -> {}), "Unsupported Context.onAfterInitMacros"));
		probe("missing type registration", () -> fails(() -> host.adapter.onTypeNotFound(_ -> VNull), "Unsupported Context.onTypeNotFound"));
		probe("class path order", () -> check(host.adapter.getClassPath()[0] == "generated", "added path should lead"));
		probe("field owner", () -> {
			final cls = outer.typer.buildTargetClass;
			final owner = new TyMacroCallSiteScope(FieldInitializer(HxClassDecl.getFields(cls)[0], cls), []);
			final caller:MacroCallTyper = {context: outer.typer.context, loader: site.loader, callSite: owner};
			host.invoke({file: outer.filePath, typer: caller}, () -> {
				check(host.adapter.getLocalMethod() == "keep", "missing field");
				return true;
			});
		});
		probe("hook epoch", () -> {
			runner.runInitDeclaration("BridgeCases.hooks", [], call.file, site);
			var moduleName = "";
			host.invoke(call, () -> {
				host.adapter.onAfterTyping(types -> switch hxhxmacrointerp.MacroInterpTypeReader.decodeModule(types[0]) {
					case TClassDecl(r): moduleName = r.get().name;
					default: throw "hook module";
				});
				return true;
			});
			final batch = host.invoke(call, () -> [@:privateAccess host.frame.wire.getType("Caller")]);
			runner.runHook("afterTyping", MacroState.listAfterTypingHookIds().pop(), batch);
			runner.runHook("onGenerate", MacroState.listOnGenerateHookIds().pop(), batch);
			check(MacroState.definedValue("hookClass") == "Caller" && moduleName == "Caller", "hook refs");
			runner.runHook("onGenerate", MacroState.listOnGenerateHookIds().pop(), wire -> [wire.getType("Target")]);
			check(MacroState.definedValue("hookClass") == "Target", "hook batch builder");
			final boxes = host.invoke(call, () -> {
				final wire = @:privateAccess host.frame.wire;
				return [
					wire.getType("Box"),
					wire.resolveType(macro :Box<String>, host.adapter.currentPos())
				];
			});
			for (i => box in boxes) {
				final declarations = HookBatch.declarations([box]);
				runner.runHook("afterTyping", MacroState.listAfterTypingHookIds().pop(), declarations);
				runner.runHook("onGenerate", MacroState.listOnGenerateHookIds().pop(), declarations);
				final actual = MacroState.definedValue("hookClass");
				check(moduleName == "Box" && actual == (i == 0 ? "Box<T>" : "Box<String>"), "hook refs " + actual);
			}
		});
	}

	static function main():Void {
		MacroState.reset();
		final init = module("InitMacros", initSource);
		final build = module("BuildMacros", buildSource);
		final expr = module("ExprMacros", exprSource);
		final target = module("Target", '@:build(BuildMacros.addTagged("answer", 42)) class Target { public var keep:Int; }');
		final auto = module("Auto", '@:autoBuild(BuildMacros.addTagged("inherited", 42)) class Auto {}');
		final child = module("Child", "class Child extends Auto { public var original:Int; }");
		final caller = module("Caller", "class Caller {
			static function run():Int return ExprMacros.expand(17);
			static function bad():Int return ExprMacros.fail(23);
			static function missing():Int return Other.skip(1);
		}");
		final other = module("Other", "class Other { public static macro function skip(x:haxe.macro.Expr):haxe.macro.Expr return x; }");
		final paths = [
			".tmp",
			"packages/hxhx-core/macro_plugin_std",
			"packages/hxhx-core/src",
			M14Stage0StdPath.locate()
		];
		loaderCases(paths);
		final modules = [
			init,
			build,
			expr,
			target,
			caller,
			other,
			auto,
			child,
			module("BridgeCases", reviewSource),
			module("Phase", "enum Phase { Start; End; }"),
			module("Sized", "class Sized<Const> {}"),
			module("Box", "class Box<T> { public function new() {} }")
		];
		final index = TyperIndex.buildHeaders(modules);
		final loader = new ModuleLoader(paths, new haxe.ds.StringMap<String>(), index, null, false, null, null,
			MacroCompilationContext.forMacroClassPaths([".tmp"], paths));
		loader.markResolvedAlready(modules);
		TyperStage.typeResolvedModule(target, index, loader);
		TyperStage.typeResolvedModule(child, index, loader);
		TyperStage.typeResolvedModule(caller, index, loader);
		function context(name:String):TyperContext
			return new TyperContext(index, ".tmp/" + name + ".hx", name, "", [], name, loader, []);
		final site:MacroCallTyper = {context: context("Caller"), loader: loader, expectedType: TyType.fromHintText("Int")};
		final runner = new HxhxMacroInterpRunner(index, loader, ["InitMacros", "BuildMacros", "ExprMacros", "BridgeCases"], paths);
		clean();
		runner.runInitDeclaration("InitMacros.setup", [EConst(CString("tier2")), EConst(CInt("42"))], "<--macro>", site);
		clean();
		check(MacroState.definedValue("tier2") == "42", "init define");
		final messages = MacroState.listMessages();
		check(messages.length == 1 && messages[0].msg == "tier2" && messages[0].kind == "info", "filtered messages");
		final deps = MacroState.listModuleDependencies();
		check(deps.length == 1 && deps[0].modulePath == "Target" && deps[0].externFile == "config.json", "dependency");
		check(MacroState.listDefinedModules().map(ResolvedModule.getModulePath).join(",") == "Extra,Generated", "defined modules");
		check(MacroState.listClassPaths().join(",") == "generated", "class path");
		check(MacroState.listGlobalMetadataRules().length == 1, "metadata");
		check(MacroState.listIncludedModules().indexOf("haxe.io.Bytes") >= 0, "include");
		check(MacroState.getOcamlModuleSource("GeneratedCode") == "let value = 42", "compiler extension");
		final runtime = HxhxMacroInterpRuntime.wrap(runner);
		check(runtime.run("InitMacros.keyed()") == "northsky", "unqualified overloaded callback lost its implementation");
		check(runtime.run("InitMacros.tick()") == "Start3", "enum, constructor and initializer");
		clean();
		check(runtime.run("InitMacros.tick()") == "Start4", "request static state");
		clean();
		check(MacroState.listAfterTypingHookIds().length == 1
			&& MacroState.listOnGenerateHookIds().length == 1
			&& MacroState.listOnGenerateHookIds(false).length == 1
			&& MacroState.listAfterGenerateHookIds().length == 1,
			"hook IDs");
		runtime.runHook("afterTyping", MacroState.listAfterTypingHookIds()[0]);
		clean();
		runtime.runHook("onGenerate", MacroState.listOnGenerateHookIds()[0]);
		clean();
		runtime.runHook("afterGenerate", MacroState.listAfterGenerateHookIds()[0]);
		clean();
		check(MacroState.definedValue("typed") == "tier2"
			&& MacroState.definedValue("generated") == "42"
			&& MacroState.definedValue("done") == "tier2",
			"hook capture");
		final targetClass = HxModuleDecl.getClasses(ResolvedModule.getParsed(target).getDecl())[0];
		final buildSite:hxhx.macro.MacroRuntimeSession.BuildMacroCallContext = {
			filePath: ResolvedModule.getFilePath(target),
			typer: {context: context("Target"), loader: loader, buildTargetClass: targetClass}
		};
		final direct = hxhx.BuildMacroPlanner.planClass(target, targetClass, index, null, null, paths).buildCalls;
		check(direct.length == 1 && !direct[0].fromAutoBuild, "direct build plan");
		final fields = runtime.runBuildDeclaration(direct[0].declarationKey, direct[0].arguments, buildSite);
		clean();
		check(runner.runBuildDeclaration("BuildMacros.addTagged", [HxParser.parseExprText('"skip"'), HxParser.parseExprText("0")], buildSite) == null,
			"retain fields");
		clean();
		check(fields.length == 2 && fields[0].name == "keep" && fields[1].name == "answer", "build fields");
		check(fields[1].access.join(",") == "APublic,AStatic", "build access");
		check(fields[1].kind.match(FFun({args: [], ret: TPath({pack: [], name: "StdTypes", sub: "Int"}), expr: {expr: EReturn({expr: EConst(CInt("42"))})}})),
			"build result");
		final childClass = HxModuleDecl.getMainClass(ResolvedModule.getParsed(child).getDecl());
		final inheritedCalls = hxhx.BuildMacroPlanner.planClass(child, childClass, index, null, null, paths).buildCalls;
		check(inheritedCalls.length == 1 && inheritedCalls[0].fromAutoBuild, "inherited build plan");
		final inherited = runner.runBuildDeclaration(inheritedCalls[0].declarationKey, inheritedCalls[0].arguments, {
			filePath: ResolvedModule.getFilePath(child),
			typer: {context: context("Child"), loader: loader, buildTargetClass: childClass}
		});
		clean();
		check(inherited.length == 2 && inherited[0].name == "original" && inherited[1].name == "inherited", "auto build fields");
		final functions = HxClassDecl.getFunctions(HxModuleDecl.getClasses(ResolvedModule.getParsed(caller).getDecl())[0]);
		function request(i:Int):ExprMacroDispatchRequest {
			final call = functions[i].getFirstReturnExpr();
			final selected = capture(call, site.context, {visibility: Known([]), isStaticContext: true}, loader);
			final range = switch call {
				case ECall(_, _, r): r;
				default: throw "expected call";
			}
			return new ExprMacroDispatchRequest(selected.getDeclaration(), selected.getArguments(), site.context.getFilePath(), "Caller", site, range);
		}
		check(runtime.expandSelected(request(0)).match(Expanded(EBinop("+", EInt(40), EInt(2)))), "expanded AST");
		clean();
		final bad = request(1);
		final diagnostic = try {
			runtime.expandSelected(bad);
			throw "missing error";
		} catch (e:TyperError)
			e.message;
		final arg = new MacroSyntaxExport(new MacroSyntaxPositions(bad.getFilePath())).argument(bad.getArguments()[0], 0);
		check(diagnostic == hxhx.macro.InProcMacroSession.reportedAt("bad arg", arg.pos, bad.getFilePath()).message, diagnostic);
		clean();
		check(runtime.expandSelected(request(2)).match(Unavailable(_)), "missing declaration");
		clean();
		check(runtime.expandSelected(request(0)).match(Expanded(EBinop("+", EInt(40), EInt(2)))), "reuse after error");
		clean();
		final callerClass = HxModuleDecl.getMainClass(ResolvedModule.getParsed(caller).getDecl());
		bridgeCases(runner, {context: site.context, loader: loader, callSite: new TyMacroCallSiteScope(Method(functions[0], callerClass, true), [])},
			buildSite, {
				filePath: ResolvedModule.getFilePath(child),
				typer: {context: context("Child"), loader: loader, buildTargetClass: childClass}
			});
		runtime.close();
		checkHost(site);
		final unavailable = module("NoBody", "extern class NoBody { public static function invoke():Void; }");
		final unsupported = try {
			new HxhxMacroInterpRunner(TyperIndex.build([unavailable]), null, ["NoBody"]);
			throw "missing method accepted";
		} catch (msg:String)
			msg;
		check(unsupported.indexOf("NoBody.invoke") >= 0, unsupported);
		clean();
		if (failures.length > 0)
			throw failures.join("\n");
		trace("M14_HXHX_MACRO_INTERP_BRIDGE:PASS");
	}
}
