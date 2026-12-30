import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeHandles;
import hxhx.macro.MacroTypeServices;
import hxhxmacrohost.MacroTypeWire;
import sys.io.File;

/** A module can own values while its same-named type remains a structural alias. */
class M14ModuleTypedefFieldsTest {
	static final root = ".tmp/module_typedef_fields";
	static final row = 'typedef Row = {final label:String;}
		function duplicate(value:Row):Row return {label:value.label};
		function again(value:Row):Row return duplicate(value);
		function keep<T>(value:T):T return value;
		private function hidden():Int return 1;
		private var secret:Int = 5;
		extern inline overload function make(s:String):String return s;
		extern inline overload function make(i:Int):Int return i;
		var count:Int = 2;
		final tag:String = "fruit";';

	public static function main():Void {
		sys.FileSystem.createDirectory(root + "/pkg/sub");
		File.saveContent(root + "/Row.hx", row);
		File.saveContent(root
			+ "/pkg/Row.hx", 'package pkg;'
			+ row
			+ '
			class Helper {
				public static function run(v:Row):Row {
					count += hidden() + pkg.Row.hidden() + secret;
					final copy:Row->Row = duplicate;
					return duplicate(copy(v));
				}
			}');
		File.saveContent(root + "/Secret.hx", 'private typedef Secret = {final id:Int;} function ping():Int return 9;');
		File.saveContent(root + "/pkg/Vault.hx", 'package pkg; private typedef Vault = {final id:Int;} function ping():Int return 7;');
		File.saveContent(root + "/PrivateLink.hx", 'private function pick():Int return 4;
			typedef PrivateLink = PrivateTools;
			class PrivateTools {public static function pick():String return "other";}');
		File.saveContent(root + "/Link.hx", 'extern inline overload function pick(i:Int):Int return i;
			extern inline overload function pick(s:String):String return s;
			typedef Link = Tools;
			class Tools {public static function pick():String return "other"; public static function fallback():Int return 9;}');
		check('typedef Main = {final id:Int;}
			function f():String return "module";
			class Base {public var f:()->Int = () -> 7; public function new() {}}
			class Sub extends Base {public function read():Int return f();}
			function main() {if (new Sub().read() != 7) throw "wrong f";}', "");
		final lookup = 'class Main {static function main() {var r = Row.duplicate({label:"ok"}); var n = Vault.ping();}}';
		for (entry in [
			{prefix: "import pkg.*;", path: "Main"},
			{prefix: "package pkg.sub;", path: "pkg.sub.Main"}
		]) {
			final typed = check(entry.prefix + lookup, "", false, null, entry.path) ?? throw "missing " + entry.path;
			final statements = typed.getTypedClasses()[0].getFunctions()[0].getBody().getStatements();
			final owners = [
				for (statement in statements)
					statement.getExpressions()[0].getDeclaration()?.getModulePath()
			];
			if (owners.join(",") != "pkg.Row,pkg.Vault")
				throw entry.prefix + " selected " + owners;
		}
		check('class Main {
			final items:Array<Row>;
			public function new(input:{?rows:Array<Row>}) {
				items = input.rows == null ? [] : [for (v in input.rows) Row.duplicate(v)];
			}
			static function main() Sys.println(new Main({rows:[{label:"ok"}]}).items[0].label);
		}', "", true);
		check('class Main { static function bad():Int return Row.duplicate({label:"x"}); static function main() bad(); }', "should be Int");
		check('typedef Label = Row; class Main { static function main() {
			var rows:Array<Label> = [for (n in [1]) Label.duplicate({label:"x"})];
		}}', "not compatible", false, "Label is not a value");
		check('import pkg.Row as Item; class Main {static function main() {
			var rows:Array<Item> = [for (v in [1]) duplicate({label:"bad"})];
		}}', "not compatible", false, "Unknown identifier : duplicate");
		for (entry in [
			{imports: "", body: 'var r = std.Row.duplicate({label:"root"}); var n = Secret.ping();', error: ""},
			{imports: "", body: 'var s = pkg.Row.make("ok"); var r = pkg.Row.Helper.run({label:s});', error: ""},
			{imports: "", body: 'var n = @:privateAccess Row.hidden(); var p:Int = @:privateAccess PrivateLink.pick();', error: ""},
			{imports: "", body: 'var n = @:privateAccess Row.secret;', error: ""},
			{imports: "", body: 'var n = PrivateLink.pick();', error: "Cannot access private field pick"},
			{imports: "", body: 'var a = @:privateAccess Row.hidden(); var n = Row.hidden();', error: "Cannot access private field hidden"},
			{imports: "", body: 'var n = Row.secret;', error: "Cannot access private field secret"},
			{imports: "using pkg.Row;", body: 'var r = Row.duplicate({label:"bad"});', error: "not a value"},
			{imports: "using pkg.Row;", body: 'var r = pkg.Row.duplicate({label:"ok"});', error: ""},
			{imports: "", body: 'var r = pkg.Row.duplicate({label:"ok"}); var n = pkg.Row.keep(3);', error: ""},
			{imports: "", body: 'var r = Row.again({label:"ok"}); Row.count = 4; var n = Row.count; var s = Row.tag;', error: ""},
			{imports: "", body: 'var copy:Row->Row = Row.duplicate; var r = copy({label:"ok"});', error: ""},
			{imports: "", body: 'var n = Link.pick(1); var other:Int = Link.fallback();', error: ""},
			{imports: "import pkg.Row;", body: 'var r = duplicate({label:"ok"}); var n = count;', error: ""},
			{imports: "import pkg.Row;", body: 'var r = pkg.Row.duplicate({label:"ok"});', error: ""},
			{imports: "import pkg.Row.count as number;", body: 'var n = number;', error: ""},
			{imports: "import pkg.Row.duplicate;", body: 'var r = duplicate({label:"ok"});', error: ""},
			{imports: "import pkg.Row.duplicate as copy;", body: 'var r = copy({label:"ok"});', error: ""},
			{imports: "import pkg.Row as Item;", body: 'var r:Item = {label:"ok"}; var s = r.label;', error: ""},
			{imports: "", body: 'var Row = {duplicate:function(i:Int):Int return i}; var n = Row.duplicate(4);', error: ""},
			{imports: "", body: 'var r = Row.duplicate(7);', error: "No compatible"},
			{imports: "", body: 'var n = Row.hidden();', error: "Cannot access private field hidden"},
			{imports: "", body: 'var n:Int = Row.duplicate({label:"ok"});', error: "should be Int"},
			{imports: "", body: 'var n:Array<Int> = [for (v in [1]) Row.duplicate({label:"ok"})];', error: "not compatible"},
			{imports: "", body: 'var n:Int = Row.keep("bad");', error: "not compatible"},
			{imports: "", body: 'var n:Int = Row.tag;', error: "should be Int"},
			{imports: "", body: 'var n:Array<Int> = [for (i in [1]) { final yes = i > 0; if (yes) Row.tag; }];', error: "not compatible"},
			{imports: "import pkg.Row;", body: 'var r = Row.duplicate({label:"bad"});', error: "not a value"},
			{imports: "import pkg.Row as Item;", body: 'var r = Item.duplicate({label:"bad"});', error: "not a value"}
		])
			check(entry.imports + 'class Main {static function main() {' + entry.body + '}}', entry.error);
		checkSiblings();
		checkEntry();
		checkQualifiers();
		Sys.println("M14_MODULE_TYPEDEF_FIELDS:PASS");
	}

	/** Test short names without a root module masking the imported type in stock Haxe. */
	static function checkQualifiers():Void {
		final values = 'function ok(n:Int):Bool return n > 0; var count:Int = 2;';
		final guarded = 'class Main {static function main() {switch 2 {case n if (Rules.ok(n)): case _:}}}';
		for (decl in ["private class Rules {}", "private abstract Rules(Int) {}"]) {
			File.saveContent(root + "/Rules.hx", values + decl);
			check(guarded, "");
			sys.FileSystem.deleteFile(root + "/Rules.hx");
			File.saveContent(root + "/pkg/Rules.hx", "package pkg;" + values + decl);
			check("import pkg.*;" + guarded, "");
		}
		for (entry in [
			{decl: "abstract Rules(Int) {}", kind: "Abstract"},
			{decl: "interface Rules {}", kind: "Class"}
		]) {
			File.saveContent(root + "/pkg/Rules.hx", "package pkg;" + entry.decl + values);
			final error = entry.kind + "<pkg.Rules> has no field ";
			check('class Main {static function main() {var n = pkg.Rules.count; var valid = pkg.Rules.ok(n);}}', "");
			check('import pkg.Rules; class Main {static function main() Rules.ok(1);}', error + "ok");
			check('import pkg.Rules as Item; class Main {static function main() Item.ok(1);}', error + "ok");
			check('import pkg.Rules; class Main {static function main() {var x = Rules.count;}}', error + "count");
			check('import pkg.Rules as Item; class Main {static function main() {var x = Item.count;}}', error + "count");
		}
		final header = HxModuleDecl.getMainClass(ParserStage.parse('@:keep abstract Rules<T>(T) {}' + values, "Rules.hx").getDecl());
		if (HxClassDecl.getMetadata(header).indexOf("@:keep") < 0 || HxClassDecl.getTypeParameters(header).length != 1)
			throw "module fields displaced the authored abstract header";
		final local = values + 'private class Local {public static function positive(n:Int):Bool return Rules.ok(n);}
			function main() Local.positive(1);';
		check("package pkg;" + local, "", false, null, "pkg.Rules");
		check(local, "", false, null, "Rules");
		check("typedef Row = {final id:Int;}" + values + "function main() Row.ok(1);", "Row is not a value", false, null, "Row");
		check("import Card as Item; enum Card { Ace; }" + values + "function main() Item.ok(1);", "Enum<Card> has no field ok", false, null, "Card");
	}

	/** Constructors and module values share a spelling only when the qualifier names the module. */
	static function checkSiblings():Void {
		final card = 'enum Card { Ace; Rank(n:Int); }
			var count:Int = 7;
			private function hidden():Int return count;
			function create():Card return Rank(hidden());
			class Deck {public static function value():Card return create();}';
		File.saveContent(root + "/Card.hx", card);
		File.saveContent(root + "/pkg/Card.hx", "package pkg; " + card);
		File.saveContent(root + "/pkg/Rules.hx", 'package pkg;
			function ok(n:Int):Bool return n > 0;
			private class Local {public static function test():Bool return ok(1);}');
		for (entry in [
			{prefix: "import pkg.*;", path: "Main"},
			{prefix: "package pkg.sub;", path: "pkg.sub.Main"}
		])
			check(entry.prefix
				+ 'class Main {static function main() {
				var slot = Card.create(); var n = Card.count; var valid = Rules.ok(n);
			}}', "", false, null, entry.path);
		for (sibling in [
			"private class Local {}",
			"private enum Local { One; }",
			"private typedef Local = Int;",
			"private abstract Local(Int) {}",
			"class Other {}"
		]) {
			File.saveContent(root + "/Rules.hx", 'function ok(n:Int):Bool return n > 0; ' + sibling);
			check('class Main {static function main() {switch 2 {case n if (Rules.ok(n)): case _:}}}', "");
		}
		check('class Main {static function main() {var v = std.Card.create(); var w = Card.Rank(4); var a = Card.Ace; var n = @:privateAccess Card.hidden();}}',
			"");
		check('import pkg.Card; class Main {static function main() {var v = create(); var w = Card.Rank(count);}}', "");
		check('import pkg.Card.create as deal; class Main {static function main() {var v = deal();}}', "");
		File.saveContent(root + "/pkg/Piece.hx", "package pkg; " + StringTools.replace(card, "Card", "Piece"));
		check('import pkg.Piece; class Main {static function main() Piece.create();}', "has no field create");
		check('import pkg.Card as Item; class Main {static function main() Item.create();}', "has no field create");
		check('class Main {static function main() Card.hidden();}', "Cannot access private field hidden");
		check('class Main {static function main() {var n:Int = Card.create();}}', "should be Int");
		check('class Main {static function main() {var n:Int = pkg.Rules.ok(1);}}', "should be Int");
	}

	/** One standalone entry exercises both collection providers and calls through a sibling class. */
	static function checkEntry():Void {
		final file = root + "/Entry.hx";
		final source = 'typedef Entry = { final id:Int; }
			function main() {
				final src = [1 => 10, 2 => 20];
				final copy = [for (k => v in src) k => v];
				Sys.println(copy.get(2));
				Sys.println([for (i => v in [10, 20]) i + v].join(","));
				final guarded = [for (x in [1, 2]) { final keep = x > 1; if (keep) x => x * 10; }];
				Sys.println(guarded.get(2));
				Sys.println([for (x in [1, 2, 3]) (if (x > 1) x)].join(","));
				Sys.println([for (x in [1, 2]) { final keep = x > 1; (if (keep) x); }].join(","));
				Sys.println([for (x in [1, 2]) if (x == 1) continue else x].join(","));
				Sys.println([for (x in [1, 2]) { if (x == 1) continue; x; }].join(","));
				Sys.println([for (x in [1, 2]) if (x == 2) break else x].join(","));
				Sys.println([for (x in [1, 2]) if (x == 0) throw "bad" else x].join(","));
				Sys.println([for (x in [1, 2]) if (x == 0) return else x].join(","));
				final open = [for (x in [1]) []];
				Sys.println(open.length);
				Sys.println(@:privateAccess PrivateLink.pick());
				Sys.println(pkg.Row.Helper.run({label:pkg.Row.make("ok")}).label);
				Sys.println(pkg.Row.count);
				Sys.println(Link.pick(1));
				Sys.println(pkg.Card.create());
				Sys.println(pkg.Card.Deck.value());
				Sys.println(pkg.Rules.ok(2));
			}';
		File.saveContent(file, source);
		final stock = ObservedProcess.run(Sys.getEnv("HAXE_INTERP") ?? "haxe", ["-cp", root, "-main", "Entry", "--interp"]);
		if (!stock.succeeded() || stock.stdout != "20\n10,21\n20\n2,3\n2\n2\n2\n1\n1,2\n1,2\n1\n4\nok\n9\n1\nRank(7)\nRank(7)\ntrue\n")
			throw stock.stderr + stock.stdout;
		final entry = new ResolvedModule("Entry", file, ParserStage.parse(source, file));
		final index = TyperIndex.buildHeaders([entry]);
		final loader = new ModuleLoader([root, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready([entry]);
		final modules = [TyperStage.typeResolvedModule(entry, index, loader, true)];
		for (provider in ["pkg.Row", "Link", "PrivateLink", "pkg.Card", "pkg.Rules"]) {
			final module = index.getRegisteredModule(provider) ?? throw "missing " + provider;
			modules.push(TyperStage.typeResolvedModule(module, index, loader, true));
		}
		MacroState.reset();
		MacroState.setCompilationDefines(HxDefineMap.fromRawDefines(["target.name=cross"]));
		MacroTypeHandles.beginHookScope();
		final types = MacroTypeServices.forHooks(modules, index, loader);
		types.setGenerationPhase(true);
		types.bindGeneration(modules);
		final holder = index.moduleFields("Entry") ?? throw "missing Entry module fields";
		if (!types.mainDeclaration("Entry").getOwner().equals(holder.getIdentity()))
			throw "entry point lost its module holder";
		types.mainHandle("Entry");
		final services = MacroContextHostServices.forCall(file, null, null, [root], null, null, types);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
		final selected = [];
		function inspect(node:haxe.macro.Type.TypedExpr):Void {
			switch node.expr {
				case TFor(_, _, _):
					throw "lost key/value loop bindings";
				case TCall({expr: TField({expr: TTypeExpr(TClassDecl(receiver))}, FStatic(owner, method))}, _)
					if (method.get().name == "make" || method.get().name == "pick" || method.get().name == "create" || method.get().name == "ok"):
					if (receiver.get().name != owner.get().name)
						throw "overload receiver differs from owner";
					selected.push(owner.get().name);
				default:
			}
			haxe.macro.TypedExprTools.iter(node, inspect);
		}
		for (type in wire.hookTypes())
			switch type {
				case TInst(cls, _) if (cls.get().name == "Entry_Fields_"):
					for (method in cls.get().statics.get())
						if (method.name == "main")
							inspect(method.expr() ?? throw "missing entry body");
				default:
			}
		MacroState.reset();
		if (selected.join(",") != "PrivateLink_Fields_,Row_Fields_,Link_Fields_,Card_Fields_,Rules_Fields_")
			throw "wrong overload owners " + selected;
	}

	static function check(source:String, error:String, exportCall:Bool = false, ?stockError:String, modulePath:String = "Main"):Null<TypedModule> {
		final file = root + "/" + StringTools.replace(modulePath, ".", "/") + ".hx";
		File.saveContent(file, source);
		final stock = ObservedProcess.run(Sys.getEnv("HAXE_INTERP") ?? "haxe", ["-cp", root, "-main", modulePath, "--interp"]);
		final diagnostic = stockError ?? switch error {
			case "not compatible": "should be Int";
			case "No compatible": "Int should be Row";
			case _: error;
		};
		if (error == "" ? !stock.succeeded()
			|| stock.stdout != (exportCall ? "ok\n" : "") : stock.code != 1 || stock.stderr.indexOf(diagnostic) < 0)
			throw source + stock.stderr + stock.stdout;
		final main = new ResolvedModule(modulePath, file, ParserStage.parse(source, file));
		final index = TyperIndex.buildHeaders([main]);
		final loader = new ModuleLoader([root, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready([main]);
		final typed = try {
			TyperStage.typeResolvedModule(main, index, loader, true);
		} catch (failure:TyperError) {
			if (error == "" || failure.message.indexOf(error) < 0)
				throw failure;
			return null;
		}
		if (error != "")
			throw "accepted " + source;
		TypedPropertyLowering.lowerModules([typed], index)[0].getBackendProjection();
		for (method in typed.getTypedClasses()[0].getFunctions())
			for (local in method.getEnvironment().getLocals()) {
				final type = local.getType();
				if (type.hasUnknownComponent()
					|| (local.getName() == "n" && type.getDisplay() != "Int")
					|| (local.getName() == "s" && type.getDisplay() != "String")
					|| (local.getName() == "r" && !TyAliasExpansion.reveal(type).isAnonymous()))
					throw source + local.getName() + type.getSemanticKey();
			}
		if (exportCall)
			checkExport(typed, index, loader, file);
		return typed;
	}

	/** Both the receiver and the selected static must name the private module holder. */
	static function checkExport(typed:TypedModule, index:TyperIndex, loader:ModuleLoader, file:String):Void {
		MacroState.reset();
		MacroState.setCompilationDefines(HxDefineMap.fromRawDefines(["target.name=cross"]));
		MacroTypeHandles.beginHookScope();
		final provider = index.getRegisteredModule("Row") ?? throw "missing Row";
		final modules = [typed, TyperStage.typeResolvedModule(provider, index, loader, true)];
		final types = MacroTypeServices.forHooks(modules, index, loader);
		types.setGenerationPhase(true);
		types.bindGeneration(modules);
		final services = MacroContextHostServices.forCall(file, null, null, [root], null, null, types);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
		var calls = 0;
		var pushes = 0;
		function inspect(node:haxe.macro.Type.TypedExpr):Void {
			switch node.expr {
				case TFor(_, _, _):
					throw "cross generation retained a source array loop";
				case TCall({expr: TField(_, FInstance(owner, [_], member))}, [_]) if (owner.get().name == "Array" && member.get().name == "push"):
					pushes++;
				case TCall({expr: TField({expr: TTypeExpr(TClassDecl(receiver))}, FStatic(owner, member))}, [_]) if (member.get().name == "duplicate"):
					for (ref in [receiver, owner]) {
						final cls = ref.get();
						if (!cls.isPrivate || cls.name != "Row_Fields_" || cls.pack.join(".") != "_Row" || !cls.kind.match(KModuleFields("Row")))
							throw "wrong module owner " + cls.name;
					}
					calls++;
				default:
			}
			haxe.macro.TypedExprTools.iter(node, inspect);
		}
		for (type in wire.hookTypes())
			switch type {
				case TInst(cls, _) if (cls.get().name == "Main"):
					final ctor = cls.get().constructor ?? throw "missing constructor";
					inspect(ctor.get().expr() ?? throw "missing body");
				default:
			}
		MacroState.reset();
		if (calls != 1 || pushes != 1)
			throw "expected one exported module call and append, got " + calls + "/" + pushes;
	}
}
