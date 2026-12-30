using StringTools;

import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/** Exercise the actual Stage3 request, including macro discovery and late typing,
	with no toolchain on PATH. Repeat on the server to catch leaked VM state. */
class M14Stage3MacroInterpModeTest {
	static final root = ".tmp/m14_stage3_macro_interp";
	static final src = root + "/src";
	static final extra = root + "/extra";

	static function writeFixtures():Void {
		FileSystem.createDirectory(src + "/lazy");
		FileSystem.createDirectory(src + "/extras");
		File.saveContent(src + "/extras/Manual.hx", "package extras; class Manual {}");
		FileSystem.createDirectory(extra);
		FileSystem.createDirectory(root + "/haxe_libraries");
		File.saveContent(root + "/haxe_libraries/probe.hxml", "--macro Setup.library()\n");
		File.saveContent(root + "/haxe_libraries/indirect.hxml", "-lib absent_interp_dependency\n");
		File.saveContent(src + "/Included.hx", "class Included {}");
		File.saveContent(src + "/Setup.hx", 'import haxe.macro.Compiler;
			import haxe.macro.Context;
			import haxe.macro.Expr;
			import haxe.macro.Type.ClassType;
			import haxe.macro.Type.Ref;
			class Setup {
				static var counter:Int = 5;
				static function __init__():Void { counter++; }
				public static function library():String {
					Compiler.define("library");
					return "library";
				}
				public static function start(dir:String):String {
					if (!Context.defined("HXHX_SMOKE") || !Context.defined("cli") || !Context.defined("library")) throw "initialization order";
					Compiler.addClassPath(dir);
					Compiler.define("chained");
					Context.onAfterInitMacros(function() {
						if (!Context.defined("second")) throw "early callback";
						Compiler.define("ready");
					});
					Context.onTypeNotFound(function(name) {
						if (name != "Missing") return null;
						var pos = Context.currentPos();
						Context.defineType({pack:[], name:"Companion", pos:pos, kind:TypeDefKind.TDClass(), fields:[]});
						return null;
					});
					Context.onTypeNotFound(function(name) {
						if (name != "Missing") return null;
						var pos = Context.currentPos();
						return {pack:[], name:"Missing", pos:pos, kind:TypeDefKind.TDClass(), fields:[]};
					});
					Context.onAfterTyping(function(types) {
						var found = false;
						for (t in types) {
							if (Type.enumConstructor(t) == "TClassDecl") {
								var c:Ref<ClassType> = Type.enumParameters(t)[0];
								if (c.get().name == "Main") {
									for (f in c.get().statics.get()) if (f.name == "built") found = true;
								}
							}
						}
						if (!found) throw "built field missing";
						Compiler.define("typed");
					});
					Context.onGenerate(function(types) {
						var names:Array<String> = [];
						for (t in types) names.push(haxe.macro.TypeTools.toString(t));
						if (!Context.defined("typed")) throw "hook order";
						for (expected in ["Main", "Included", "extras.Manual", "Missing", "Companion", "Chosen", "Generated", "lazy.Lazy"])
							if (names.indexOf(expected) < 0) throw "missing " + expected;
						Compiler.define("generated");
					});
					Context.onAfterGenerate(function() {
						if (!Context.defined("generated") || !Context.defined("nested") || !Context.defined("late")) throw "incomplete";
					});
					return Std.string(counter++);
				}
				public static function count():String return Std.string(counter++);
			}');
		File.saveContent(extra + "/Second.hx", 'import haxe.macro.Compiler;
			#if (macro && eval && chained && cli)
			class Second {
				public static function init():String {
					Compiler.define("second");
					return Helper.read();
				}
			}
			#end');
		File.saveContent(extra + "/Signal.hx", 'enum Signal { Next; }');
		File.saveContent(extra + "/Label.hx", 'typedef Label = String;');
		File.saveContent(extra + "/Counter.hx", 'abstract Counter(Int) { public static function next():Label return Setup.count(); }');
		File.saveContent(extra + "/Helper.hx", 'class Helper {
			static var calls:Int = 0;
			static function __init__():Void { calls++; }
			public static function read():String {
				if (calls != 1 || Type.enumConstructor(Signal.Next) != "Next") throw "helper initialization";
				return Counter.next();
			}
		}');
		File.saveContent(src + "/Build.hx", 'import haxe.macro.Context;
			import haxe.macro.Expr;
			class Build {
				public static macro function add(name:String):Array<Field> {
					if (!Context.defined("ready")) throw "after init";
					var c = Context.getLocalClass().get();
					if (c.name != "Main") throw "wrong build target";
					var fields = Context.getBuildFields();
					if (fields.length == 0) throw "empty class";
					var p = Context.currentPos();
					c.meta.add(":changed", [], p);
					if (!c.meta.has(":changed")) throw "metadata";
					fields.push({name:name, access:[Access.APublic, Access.AStatic], pos:p,
						kind:FieldType.FVar(Context.toComplexType(Context.getType("Int")), Context.parse("31", p))});
					return fields;
				}
				public static macro function choose():ComplexType {
					var p = Context.currentPos();
					Context.defineType({pack:[], name:"Chosen", pos:p, kind:TypeDefKind.TDClass(), fields:[]});
					return Context.toComplexType(Context.getType("Chosen"));
				}
			}');
		File.saveContent(src + "/Base.hx", '@:autoBuild(Build.add("inherited")) class Base {}');
		File.saveContent(src + "/Choice.hx", '@:genericBuild(Build.choose()) class Choice<T> {}');
		File.saveContent(src + "/First.hx", 'import haxe.macro.Context;
			import haxe.macro.Expr;
			class First {
				static function checkScope() {
					if (Context.getLocalModule() != "Main") throw "lost hook module";
					var imports = Context.getLocalImports();
					if (imports.length != 1 || imports[0].path[0].name != "lazy") throw "lost hook imports";
					if (Context.getLocalClass().get().name != "Main") throw "lost hook class";
				}
				public static macro function run():Expr {
					Context.onAfterTyping(function(types) { checkScope(); });
					Context.onGenerate(function(types) { checkScope(); });
					var p = Context.currentPos();
					Context.defineModule("Generated", [{pack:[], name:"Generated", pos:p, kind:TypeDefKind.TDClass(),
						fields:[{name:"answer", pos:p, access:[Access.APublic,Access.AStatic],
							kind:FieldType.FVar(null,Context.parse("Nested.run()",p))}]}]);
					return Context.parse("17", p);
				}
			}');
		for (name in ["Nested", "Late"])
			File.saveContent(src + "/" + name + ".hx", 'import haxe.macro.Context;
				import haxe.macro.Compiler;
				class $name {
					public static macro function run():haxe.macro.Expr {
						if (Context.defined("${name.toLowerCase()}")) throw "repeated expression";
						Compiler.define("${name.toLowerCase()}");
						return Context.parse("23", Context.currentPos());
					}
				}');
		File.saveContent(src + "/lazy/Lazy.hx",
			'package lazy; import Late; class Lazy { public function new() {} public function value():Int return Late.run(); }');
		File.saveContent(src + "/Main.hx", 'import lazy.*;
			@:build(Build.add("built"))
			class Main extends Base {
				static var missing:Missing;
				static var choice:Choice<Int>;
				static function main() {
					var answer:Int = First.run();
					var direct:Int = Main.built;
					var inheritedValue:Int = Main.inherited;
					var instance = new Lazy();
					var late:Int = instance.value();
				}
			}');
	}

	static function compile(server:Bool):Void {
		final cache = root + "/plugins";
		final args = [
			"--cwd",
			root,
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"--hxhx-out",
			"out",
			"--hxhx-macro-cache",
			"plugins",
			"-cp",
			"src",
			"-lib",
			"probe",
			"-main",
			"Main",
			"--macro",
			"0",
			"--macro",
			"BuiltinMacros.smoke()",
			"--macro",
			'Compiler.define("cli")',
			"--macro",
			'Setup.start("extra")',
			"--macro",
			"Second.init()",
			"--macro",
			"Setup.count()",
			"--macro",
			'include("Included")',
			"--macro",
			'include("extras", false)',
			"--macro",
			'nullSafety("probe")',
			"--macro",
			'addGlobalMetadata("Included", "@:keep")',
			"--macro",
			'addMetadata("@:keep", "Main")',
			"--macro",
			"BuiltinMacros.registerHooks()"
		];
		if (!server)
			args.unshift("--hxhx-macro-runtime=interp");
		final ctx = server ? CompilationRequestContext.server(1) : new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest(args, ctx);
		final log = [for (event in ctx.output.events()) event.text].join("");
		ctx.close(code == 0);
		if (code != 0 || FileSystem.exists(cache) || log.indexOf("project_macro_") >= 0 || log.indexOf("macro_plugin_round") >= 0)
			throw log;
		for (marker in [
			"hxhx_macro_runtime_mode=interp",
			"lib_macro_run[0]=library",
			"macro_run[3]=6",
			"macro_run[4]=7",
			"macro_run[5]=8",
			"macro_interp_init=loaded",
			"macro_interp_build=loaded",
			"macro_interp_expr=loaded",
			"expr_macros_expanded=2",
			"hook_onTypeNotFound[1]=Missing",
			"hook_afterTyping[2]=ok",
			"hook_onGenerate[2]=ok",
			"hook_afterGenerate[0]=ok",
			"stage3=no_emit_ok"
		])
			if (!log.contains(marker))
				throw 'Missing $marker\n$log';
		if (log.lastIndexOf("macro_interp_expr=loaded") < log.indexOf("expr_macros_expanded=2"))
			throw 'Late.run was not discovered during typing\n$log';
	}

	static function request(main:String, options:Array<String>):{code:Int, log:String} {
		final ctx = new CompilationRequestContext(0, true, false);
		final args = [
			"--hxhx-macro-runtime=interp",
			"--cwd",
			root,
			"--hxhx-no-run",
			"-cp",
			"src",
			"-main",
			main
		];
		final code = Stage3Compiler.runRequest(args.concat(options), ctx);
		final log = [for (event in ctx.output.events()) event.text].join("");
		if (!ctx.close(code == 0))
			throw 'Request cleanup failed for $main\n$log';
		return {code: code, log: log};
	}

	/** The macro uses the common standard library even when the target has a JS overlay. */
	static function jsTarget():Void {
		File.saveContent(src + "/JsMain.hx", 'class JsMain { static function main() trace(Probe.read()); }');
		File.saveContent(src + "/Probe.hx", '#if macro
			import haxe.macro.Context;
			#end
			class Probe {
				public static macro function read():haxe.macro.Expr {
					var mode = #if js "bad" #else "macro-only" #end;
					#if (!macro || !eval || !sys || utf16 || ocaml || ocaml_output || ocaml_profile)
					throw "wrong macro platform";
					#end
					if (mode != "macro-only" || !Context.defined("js")) throw "target isolation";
					var regex = new EReg("^macro", "");
					if (!regex.match(mode) || StringTools.fastCodeAt(mode, 0) != 109) throw "macro stdlib";
					return Context.parse("314159", Context.currentPos());
				}
			}');
		final result = request("JsMain", ["--hxhx-backend", "js-native", "-js", "probe.js"]);
		if (result.code != 0
			|| !result.log.contains("expr_macros_expanded=1")
			|| !result.log.contains("stage3=ok")
			|| !File.getContent(root + "/probe.js").contains("314159"))
			throw 'Expected the macro result in the emitted JavaScript\n${result.log}';
	}

	/** A signature loads Later's header before its body is needed. Changing only
		the defines must cause that header to be parsed again. */
	static function defineOnly():Void {
		File.saveContent(src + "/Seed.hx", 'import haxe.macro.Compiler;
			class Seed {
				static function preload(value:Later):Void {}
				public static function start():Void { Compiler.define("FOO"); }
			}');
		File.saveContent(src + "/Later.hx", 'class Later {
			public static function read():String return #if FOO "fresh" #else "stale" #end;
		}');
		File.saveContent(src + "/Empty.hx", "class Empty { static function main() {} }");
		final result = request("Empty", ["--hxhx-no-emit", "--macro", "Seed.start()", "--macro", "Later.read()"]);
		if (result.code != 0 || !result.log.contains("macro_run[1]=fresh"))
			throw 'Expected a fresh header after Compiler.define\n${result.log}';
	}

	/** Loading can fail before dispatch. The target must still see a valid
		declaration so it selects the call and reports the failed expansion. */
	static function malformedOwner():Void {
		File.saveContent(src + "/BrokenMain.hx", 'class BrokenMain { static function main() { var n:Int = Broken.run(); } }');
		File.saveContent(src + "/Broken.hx", 'class Broken {
				public static macro function run():haxe.macro.Expr {
					#if macro
					return (;
					#else
					return null;
					#end
				}
			}');
		final result = request("BrokenMain", ["--hxhx-no-emit"]);
		if (result.code != 2
			|| !result.log.contains("expr_macros_unexecuted=1")
			|| !result.log.contains("expression macro Broken.run was not executed: parse_failed"))
			throw 'Expected a load diagnostic for Broken.run\n${result.log}';
	}

	/** A failed transitive macro batch must roll back completely so a repeat call
		surfaces the real error and an unrelated valid macro in the same pass still runs. */
	static function atomicExtendRollback():Void {
		File.saveContent(src + "/AtomicMain.hx", 'class AtomicMain {
			static function main() {
				var a:Int = Partial.run();
				var b:Int = Partial.run();
				var c:Int = GoodMacro.ok();
			}
		}');
		File.saveContent(src + "/BadHelper.hx", 'class BadHelper extends MissingMacroBase {
			public static function value():Int return 1;
		}');
		File.saveContent(src + "/Partial.hx",
			"class Partial {\n\tpublic static macro function run():haxe.macro.Expr {\n\t\tfinal n = BadHelper.value();\n\t\treturn macro $v{n};\n\t}\n}");
		File.saveContent(src + "/GoodMacro.hx", 'class GoodMacro {
			public static macro function ok():haxe.macro.Expr {
				return haxe.macro.Context.parse("7", haxe.macro.Context.currentPos());
			}
		}');
		final result = request("AtomicMain", ["--hxhx-no-emit"]);
		if (result.code != 2
			|| !result.log.contains("expr_macros_expanded=1")
			|| !result.log.contains("expr_macros_unexecuted=2")
			|| result.log.contains("Unregistered macro class")
			|| result.log.contains("Missing interpreted macro declaration Partial.run"))
			throw 'Expected atomic rollback on failed macro batch\n${result.log}';
	}

	static function macroInMacro():Void {
		File.saveContent(src + "/NestedMain.hx", 'class NestedMain { static function main() { var n:Int = Outer.run(); } }');
		File.saveContent(src + "/Outer.hx", 'class Outer {
			public static macro function run():haxe.macro.Expr return Inner.run();
		}');
		File.saveContent(src + "/Inner.hx", 'import haxe.macro.Context;
			class Inner {
				public static macro function run():haxe.macro.Expr return Context.parse("1", Context.currentPos());
			}');
		final result = request("NestedMain", ["--hxhx-no-emit"]);
		if (result.code != 2 || !result.log.contains("macro-in-macro: macro code cannot call Inner.run"))
			throw 'Expected a nested macro diagnostic\n${result.log}';
	}

	/** Even a transitive library lookup must stay inside the request. */
	static function missingDependency():Void {
		final ctx = CompilationRequestContext.server(2);
		final code = Stage3Compiler.runRequest([
			"--cwd",
			root,
			"--hxhx-no-run",
			"--hxhx-no-emit",
			"-cp",
			"src",
			"-main",
			"Main",
			"-lib",
			"indirect"
		], ctx);
		final log = [for (event in ctx.output.events()) event.text].join("");
		ctx.close(code == 0);
		if (code == 0 || !log.contains("haxe_libraries/absent_interp_dependency.hxml"))
			throw 'Expected a local library diagnostic\n$log';
	}

	static function conversions(main:String, expansions:Int, valid:Bool = true):Void {
		final result = request(main, ["--hxhx-no-emit"]);
		if (result.code != (valid ? 0 : 2)
			|| (!valid && !result.log.contains("type failed:"))
			|| !result.log.split("\n").contains('expr_macros_expanded=$expansions'))
			throw 'Expected $expansions conversions for $main (valid=$valid)\n${result.log}';
	}

	/** Input and result must agree on one instantiation before a macro gets to run. */
	static function conversionSignatures():Void {
		File.saveContent(src + "/Box.hx", 'import haxe.macro.Expr;
			abstract Box<F>(String) {
				public inline function new(s:String) this = s;
				@:from static macro function count(e:ExprOf<Bool>):ExprOf<Box<Int>> return macro new Box<Int>("count");
				@:from static macro function text(e:ExprOf<Bool>):ExprOf<Box<String>> return macro new Box<String>("text");
				@:from static macro function words<T:String>(e:ExprOf<Array<T>>):ExprOf<Box<T>> return macro new Box<String>("words");
				@:from static macro function many<T>(e:ExprOf<Array<T>>):ExprOf<Box<T>> return macro new Box<Int>("many");
				@:from static macro function parent(e:ExprOf<Plant>):ExprOf<Box<String>> return macro new Box<String>("parent");
				@:from static macro function record(e:ExprOf<{x:Int}>):ExprOf<Box<String>> return macro new Box<String>("record");
			}');
		File.saveContent(src + "/Plant.hx", "class Plant { public function new() {} }");
		function boxes(body:String, valid:Bool, count:Int):Void {
			File.saveContent(src + "/Boxes.hx", 'class Fern extends Plant {}
				abstract Flag(Bool) from Bool to Bool {}
				class Boxes {
					static function text(b:Box<String>) trace(b);
					static function number(b:Box<Int>) trace(b);
					static function main() { $body }
				}');
			conversions("Boxes", count, valid);
		}
		boxes('text(true); number(false); text(["a"]); number([2]); text(new Fern()); var pair = {x:1,y:2}; text(pair);', true, 6);
		boxes('text([1]);', false, 0);
		boxes('text({y:2});', false, 0);
		boxes('var flag:Flag = true; text(flag);', false, 0);
		File.saveContent(src + "/Badge.hx", 'import haxe.macro.Expr;
			abstract Badge(String) {
				public inline function new(s:String) this = s;
				@:from static macro function bad(e:Expr):ExprOf<Int> return macro new Badge("wrong");
			}');
		conversions("Raw", 0, false);
	}

	/** Generic helper parameters are still open when header and method casts compete. */
	static function conversionOrder():Void {
		for (entry in [
			{storage: "(F) from F", first: "", arg: "4"},
			{storage: "(Array<F>) from Array<F>", first: "", arg: "[4]"},
			{storage: "(String)", first: '@:from static function make<T>(a:Array<T>):Wrap<T> return cast "ordinary";', arg: "[4]"}
		]) {
			File.saveContent(src + "/Wrap.hx", 'abstract Wrap<F>${entry.storage} {
				${entry.first}
				@:from static macro function fallback(e:haxe.macro.Expr) throw "unexpected conversion";
			}');
			File.saveContent(src + "/Order.hx", 'class Order {
				static function keep<F>(w:Wrap<F>) trace(w);
				static function main() keep(${entry.arg});
			}');
			conversions("Order", 0);
		}
		File.saveContent(src + "/Wrap.hx", 'import haxe.macro.Expr;
			abstract Wrap<F>(String) {
				public inline function new(s:String) this = s;
				@:from static macro function first<T>(e:ExprOf<Array<T>>):ExprOf<Wrap<T>> return macro new Wrap<Int>("first");
				@:from static function second<T>(a:Array<T>):Wrap<T> return new Wrap("second");
				@:from static macro function fallback(e:Expr) throw "unexpected conversion";
			}');
		File.saveContent(src + "/Order.hx", 'abstract Ready(Wrap<Int>) from Wrap<Int> to Wrap<Int> {}
			class Order {
				static function keep<F>(w:Wrap<F>) trace(w);
				static function main() {
					var value:Ready = new Wrap<Int>("ready");
					keep(value); keep([4]);
				}
			}');
		conversions("Order", 1);
	}

	/** A conversion consumes syntax. Only expressions spliced into its result can run. */
	static function argumentMacros():Void {
		function badge(annotation:String, result:String, input:String = "Expr"):Void {
			File.saveContent(src + "/Badge.hx", 'import haxe.macro.Expr;
				abstract Badge(String) {
					public inline function new(mark:String) this = mark;
					$annotation static macro function tag(term:$input):ExprOf<Badge> {
						var label = haxe.macro.TypeTools.toString(haxe.macro.Context.typeof(term));
						return macro $result;
					}
				}');
		}
		badge("@:from", "new Badge($v{label})");
		File.saveContent(src + "/Existing.hx", 'typedef BadgeAlias = Badge;
			class Existing {
				static function save(b:Badge) trace(b);
				static function saveNullable(b:Null<Badge>) trace(b);
				static function main() {
					var n:Null<Badge> = new Badge("nullable");
					var a:BadgeAlias = new Badge("alias");
					save(n); save(a); saveNullable(n); saveNullable(a);
				}
			}');
		conversions("Existing", 0);
		File.saveContent(src + "/Empty.hx", 'class Empty {
			static function save(b:Badge) {}
			static function nothing():Void {}
			static function main() save(nothing());
		}');
		conversions("Empty", 0, false);
		File.saveContent(src + "/Store.hx", 'class Store {
			static function save(b:Badge):Void trace(b);
			static function sample():Bool { trace("discarded"); return false; }
			static function main() {
				var flags:Array<Bool> = [false,true];
				save(sample()); save(0.375); save(flags); save("raw"); save(new Badge("direct"));
			}
		}');
		final result = request("Store", ["--hxhx-backend", "js-native", "-js", "store.js"]);
		if (result.code != 0 || !result.log.contains("expr_macros_expanded=4"))
			throw 'Missing implicit conversions\n${result.log}';
		final js = File.getContent(root + "/store.js");
		if (js.contains(".sample(") || js.contains(".tag("))
			throw "A discarded operand or a conversion macro reached runtime";
		for (label in ["Bool", "Float", "Array<Bool>", "String", "direct"])
			if (!js.contains('"${label}"'))
				throw 'Missing label $label\n$js';
		File.saveContent(src + "/Raw.hx", 'class Raw {
			static function save(b:Badge):Void {}
			static function main() save("raw");
		}');
		badge("@:from", "{ $term; new Badge($v{label}); }");
		final reuse = request("Store", ["--hxhx-backend", "js-native", "-js", "reuse.js"]);
		if (reuse.code != 0 || File.getContent(root + "/reuse.js").split(".sample(").length != 2)
			throw 'Expected exactly one spliced call\n${reuse.log}';
		badge("", "new Badge($v{label})");
		conversions("Store", 0, false);
		conversions("Raw", 0, false);
		badge("@:from", "new Badge($v{label})", "ExprOf<Bool>");
		conversions("Raw", 0, false);
		badge("@:from", '"invalid"');
		conversions("Raw", 1, false);
		conversionSignatures();
		conversionOrder();
		function slots(query:String):Void {
			File.saveContent(src + "/Slots.hx", 'import haxe.macro.Context;
			abstract Slots(Int) {
				public inline function new(count:Int) this = count;
				@:from static macro function count(fn:haxe.macro.Expr) {
					var size = switch Context.follow($query) {
						case TFun(items, _): items.length;
						default: throw "callable required";
					};
					return macro new Slots($$v{size});
				}
			}');
		}
		slots("Context.typeof(fn)");
		File.saveContent(src + "/Survey.hx", 'class Survey {
			public function new() {}
			static function describe(n:Slots) trace(n);
			function run() {
				describe(run); describe(describe); describe(function(p,q,r) {});
			}
			static function main() new Survey().run();
		}');
		conversions("Survey", 3);
		function survey(method:String):Void {
			File.saveContent(src + "/Survey.hx", 'class Survey {
				static function describe(n:Slots) trace(n);
				function $method
				static function main() {}
			}');
			conversions("Survey", 1);
		}
		survey("run(x):Void { describe(run); }");
		survey("run() { var f = run; describe(f); }");
		slots("Context.typeExpr(fn).t");
		survey("run() { describe(run); }");
		function route(parameters:String):Void {
			File.saveContent(src + "/Route.hx", 'import haxe.macro.Context;
			import haxe.macro.Expr;
			import haxe.macro.Type;
			abstract Route<F>(Int) {
				public inline function new(n:Int) this = n;
				@:from static macro function connect(input:Expr) {
					var choice = Context.typeExpr(input);
					var parts = switch Context.follow(choice.t) {
						case TEnum(_, _): [];
						case TFun(fields, _): fields;
						default: throw "need variant";
					};
					switch Context.getExpectedType() {
						case TAbstract(_, [callback]):
							if (!Context.unify(callback, TFun($parameters, Context.typeof(macro (null:Void))))) throw "callback";
						default: throw "route expected";
					}
					return macro new Route($$v{parts.length});
				}
			}');
		}
		route("parts");
		File.saveContent(src + "/Parcel.hx", 'enum Parcel { Weight(kg:Float); Blank; }');
		function factory(body:String):Void {
			File.saveContent(src + "/Factory.hx", 'class Factory {
				static function pair<F>(key:Route<F>, act:F):Route<F> return key;
				static function main() {
					function number(f:Float):Void {}
					function none():Void {}
					$body
				}
			}');
		}
		factory("pair(Parcel.Weight,number); pair(Parcel.Blank,none);");
		conversions("Factory", 2);
		for (body in ["pair(Parcel.Weight,none);", "pair(Parcel.Blank,number);"]) {
			factory(body);
			conversions("Factory", 1, false);
		}
		route('[{name:"",opt:false,t:Context.typeof(macro (0.5:Float))}]');
		factory("pair(Parcel.Weight,number);");
		conversions("Factory", 1);
		factory("pair(Parcel.Weight,none);");
		conversions("Factory", 1, false);
		final unnamed = TyType.functionSignature([
			{
				name: "",
				type: TyType.fromHintText("Float"),
				isOptional: false,
				isRest: false,
				metadata: []
			}
		], TyType.fromHintText("Void"));
		if (unnamed.getDisplay() != "(Float)->Void" || unnamed.getCanonicalDisplay() != "(Float)->Void")
			throw "invalid unnamed callback hint";
	}

	static function main():Void {
		writeFixtures();
		Sys.putEnv("PATH", "");
		Sys.putEnv("HXHX_RUN_HAXELIB_MACROS", "1");
		Sys.putEnv("HXHX_MACRO_RUNTIME_MODE", "external-host");
		argumentMacros();
		jsTarget();
		defineOnly();
		malformedOwner();
		atomicExtendRollback();
		macroInMacro();
		compile(false);
		Sys.putEnv("HXHX_MACRO_RUNTIME_MODE", "interp");
		compile(true);
		missingDependency();
		Sys.println("M14Stage3MacroInterpModeTest OK");
	}
}
