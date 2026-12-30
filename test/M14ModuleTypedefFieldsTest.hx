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
		var count:Int = 2;
		final tag:String = "fruit";';

	public static function main():Void {
		sys.FileSystem.createDirectory(root + "/pkg");
		File.saveContent(root + "/Row.hx", row);
		File.saveContent(root + "/pkg/Row.hx", 'package pkg;' + row);
		File.saveContent(root + "/Link.hx", 'function pick():Int return 3;
			typedef Link = Tools;
			class Tools {public static function pick():String return "other"; public static function fallback():Int return 9;}');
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
		}}', "not compatible");
		for (entry in [
			{imports: "", body: 'var r = pkg.Row.duplicate({label:"ok"}); var n = pkg.Row.keep(3);', error: ""},
			{imports: "", body: 'var r = Row.again({label:"ok"}); Row.count = 4; var n = Row.count; var s = Row.tag;', error: ""},
			{imports: "", body: 'var copy:Row->Row = Row.duplicate; var r = copy({label:"ok"});', error: ""},
			{imports: "", body: 'var n = Link.pick(); var other:Int = Link.fallback();', error: ""},
			{imports: "import pkg.Row;", body: 'var r = duplicate({label:"ok"}); var n = count;', error: ""},
			{imports: "import pkg.Row;", body: 'var r = pkg.Row.duplicate({label:"ok"});', error: ""},
			{imports: "import pkg.Row.count as number;", body: 'var n = number;', error: ""},
			{imports: "import pkg.Row.duplicate;", body: 'var r = duplicate({label:"ok"});', error: ""},
			{imports: "import pkg.Row.duplicate as copy;", body: 'var r = copy({label:"ok"});', error: ""},
			{imports: "import pkg.Row as Item;", body: 'var r:Item = {label:"ok"}; var s = r.label;', error: ""},
			{imports: "import pkg.Row as Item;", body: 'var rows:Array<Item> = [for (v in [1]) duplicate({label:"bad"})];', error: "not compatible"},
			{imports: "", body: 'var Row = {duplicate:function(i:Int):Int return i}; var n = Row.duplicate(4);', error: ""},
			{imports: "", body: 'var r = Row.duplicate(7);', error: "No compatible"},
			{imports: "", body: 'var n = Row.hidden();', error: "not a value"},
			{imports: "", body: 'var n:Int = Row.duplicate({label:"ok"});', error: "should be Int"},
			{imports: "", body: 'var n:Array<Int> = [for (v in [1]) Row.duplicate({label:"ok"})];', error: "not compatible"},
			{imports: "", body: 'var n:Int = Row.keep("bad");', error: "not compatible"},
			{imports: "", body: 'var n:Int = Row.tag;', error: "should be Int"},
			{imports: "", body: 'var n:Array<Int> = [for (i in [1]) { final yes = i > 0; if (yes) Row.tag; }];', error: "not compatible"},
			{imports: "import pkg.Row;", body: 'var r = Row.duplicate({label:"bad"});', error: "not a value"},
			{imports: "import pkg.Row as Item;", body: 'var r = Item.duplicate({label:"bad"});', error: "not a value"}
		])
			check(entry.imports + 'class Main {static function main() {' + entry.body + '}}', entry.error);
		Sys.println("M14_MODULE_TYPEDEF_FIELDS:PASS");
	}

	static function check(source:String, error:String, exportCall:Bool = false):Void {
		final file = root + "/Main.hx";
		File.saveContent(file, source);
		final stock = ObservedProcess.run(Sys.getEnv("HAXE_INTERP") ?? "haxe", ["-cp", root, "-main", "Main", "--interp"]);
		if (error == "" ? !stock.succeeded() || stock.stdout != (exportCall ? "ok\n" : "") : stock.code != 1)
			throw source + stock.stderr + stock.stdout;
		final main = new ResolvedModule("Main", file, ParserStage.parse(source, file));
		final index = TyperIndex.buildHeaders([main]);
		final loader = new ModuleLoader([root, M14Stage0StdPath.locate()], new haxe.ds.StringMap<String>(), index);
		loader.markResolvedAlready([main]);
		final typed = try {
			TyperStage.typeResolvedModule(main, index, loader, true);
		} catch (failure:TyperError) {
			if (error == "" || failure.message.indexOf(error) < 0)
				throw failure;
			return;
		}
		if (error != "")
			throw "accepted " + source;
		typed.getBackendProjection();
		for (method in typed.getTypedClasses()[0].getFunctions())
			for (local in method.getEnvironment().getLocals()) {
				final type = local.getType();
				if (type.hasUnknownComponent()
					|| (local.getName() == "n" && type.getDisplay() != "Int")
					|| (local.getName() == "s" && type.getDisplay() != "String")
					|| (local.getName() == "r" && !TyAliasExpansion.reveal(type).isAnonymous()))
					throw source + type.getSemanticKey();
			}
		if (exportCall)
			checkExport(typed, index, loader, file);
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
