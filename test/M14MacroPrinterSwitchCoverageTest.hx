import backend.BackendContext;
import backend.BackendRegistry;
import sys.FileSystem;
import sys.io.File;

/**
	Verify that upstream Haxe 4.3.7 `haxe.macro.Printer` passes typing, backend projection,
	and exhaustive-switch control lowering (covering Fix 2: instance method `opt` shadowed by
	pattern binder `case CRegexp(s, opt):`, and Fix 3: `Bool` payload exhaustiveness for
	`EUnop(op, true/false, e1)` and `EWhile(econd, e1, true/false)`).

	Also compiles and executes a `Printer`-shaped fixture through both native OCaml Stage3 emit
	and JS-native Stage3 emit, comparing observable output against upstream Haxe 4.3.7.
**/
class M14MacroPrinterSwitchCoverageTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function haxeCommand():String {
		final configured = Sys.getEnv("HAXE_BIN");
		if (configured != null && configured.length > 0)
			return configured;
		return FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function checkUpstreamPrinterLowering():Void {
		final stdRoot = M14Stage0StdPath.locate("4.3.7");
		final printerPath = haxe.io.Path.join([stdRoot, "haxe", "macro", "Printer.hx"]);
		require(FileSystem.exists(printerPath), "missing upstream std Printer.hx at " + printerPath);
		final defines = hxhx.Stage3SetupSupport.buildDefinesMap(["macro=1", "eval=1"], "ocaml", "ocaml-stage3");
		final rawSource = File.getContent(printerPath);
		final filteredSource = HxConditionalCompilation.filterSource(rawSource, defines);
		final printerModule = new ResolvedModule("haxe.macro.Printer", printerPath, ParserStage.parse(filteredSource, printerPath));
		final classPaths = hxhx.Stage3SetupSupport.projectClassPaths({
			explicitPaths: [],
			libraries: [],
			cwd: Sys.getCwd(),
			standardRoot: stdRoot,
			targetDefine: "ocaml"
		});
		final index = TyperIndex.buildHeaders([printerModule]);
		final loader = new ModuleLoader(classPaths, defines, index, null, true, null, null, MacroCompilationContext.standardMacroModulesOnly());
		loader.markResolvedAlready([printerModule]);
		final typed = TyperStage.typeResolvedModule(printerModule, index, loader, true);
		typed.getBackendProjection();
		var sawPrintConstant = false;
		var sawPrintExpr = false;
		var loweredCount = 0;
		for (cls in typed.getTypedClasses()) {
			for (fn in cls.getFunctions()) {
				final name = HxFunctionDecl.getName(fn.getSourceDeclaration());
				if (name == "printConstant")
					sawPrintConstant = true;
				if (name == "printExpr")
					sawPrintExpr = true;
				final lowered = TypedControlLowering.functionBody(fn);
				if (CompilerTypedTreeRevision.functionBody(lowered) != CompilerTypedTreeRevision.functionBody(TypedControlLowering.functionBody(lowered)))
					throw "repeated control lowering drifted on haxe.macro.Printer." + name;
				loweredCount++;
			}
		}
		require(sawPrintConstant, "upstream haxe.macro.Printer did not contain printConstant");
		require(sawPrintExpr, "upstream haxe.macro.Printer did not contain printExpr");
		require(loweredCount >= 20, "expected full haxe.macro.Printer method set, lowered " + loweredCount);
		Sys.println("M14_MACRO_PRINTER_UPSTREAM_LOWERING:PASS methods=" + loweredCount);
	}

	static function checkPrinterShapedStage3Emit():Void {
		final root = ".tmp/m14-macro-printer-switch-coverage";
		FileSystem.createDirectory(root);
		final path = root + "/Main.hx";
		final source = [
			'enum MiniConst {',
			'	CIdent(s:String);',
			'	CRegexp(r:String, opt:String);',
			'}',
			'enum MiniExpr {',
			'	EConst(c:MiniConst);',
			'	EUnop(op:String, postFix:Bool, arg:String);',
			'	EWhile(cond:String, body:String, normalWhile:Bool);',
			'}',
			'class MiniPrinter {',
			'	public function new() {}',
			'	function opt(v:Null<String>, prefix:String = ""):String {',
			'		return v == null ? "" : prefix + v;',
			'	}',
			'	public function printConstant(c:MiniConst):String {',
			'		return switch (c) {',
			'			case CIdent(s): s;',
			'			case CRegexp(r, opt): "~/" + r + "/" + opt;',
			'		};',
			'	}',
			'	public function printExpr(e:MiniExpr):String {',
			'		return switch (e) {',
			'			case EConst(c): printConstant(c);',
			'			case EUnop(op, true, arg): arg + op;',
			'			case EUnop(op, false, arg): op + arg;',
			'			case EWhile(cond, body, true): "while(" + cond + ") " + body;',
			'			case EWhile(cond, body, false): "do " + body + " while(" + cond + ")";',
			'		};',
			'	}',
			'	public function tagged(name:String, suffix:Null<String>):String {',
			'		return name + opt(suffix, ":");',
			'	}',
			'}',
			'class Main {',
			'	static function main():Void {',
			'		final p = new MiniPrinter();',
			'		Sys.println(p.printExpr(EConst(CRegexp("ab", "ig"))));',
			'		Sys.println(p.printExpr(EUnop("++", true, "x")));',
			'		Sys.println(p.printExpr(EUnop("!", false, "ok")));',
			'		Sys.println(p.printExpr(EWhile("c", "b", true)));',
			'		Sys.println(p.printExpr(EWhile("c", "b", false)));',
			'		Sys.println(p.tagged("id", "1"));',
			'	}',
			'}'
		].join("\n") + "\n";
		File.saveContent(path, source);
		final expected = "~/ab/ig\nx++\n!ok\nwhile(c) b\ndo b while(c)\nid:1\n";
		M14Stage3RuntimeFixture.observe({
			command: haxeCommand(),
			arguments: ["-cp", root, "--run", "Main"],
			expected: expected
		});
		Sys.println("M14_MACRO_PRINTER_SHAPED_UPSTREAM:PASS");

		final prepared = M14Stage3RuntimeFixture.prepareMain({source: source, path: path, root: root});
		final executable = EmitterStage.emitToDir(new MacroExpandedProgram([prepared], false), root + "/ocaml", true);
		M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: expected});
		Sys.println("M14_MACRO_PRINTER_SHAPED_OCAML:PASS");

		final jsResult = BackendRegistry.requireForTarget("js-native")
			.emit(MacroStage.expandProgram([prepared], []), new BackendContext(root + "/js", null, "Main", false, new haxe.ds.StringMap<String>()));
		M14Stage3RuntimeFixture.observe({command: "node", arguments: [jsResult.entryPath], expected: expected});
		Sys.println("M14_MACRO_PRINTER_SHAPED_JS:PASS");
	}

	static function main():Void {
		checkUpstreamPrinterLowering();
		checkPrinterShapedStage3Emit();
		Sys.println("M14_MACRO_PRINTER_SWITCH_COVERAGE:PASS");
	}
}
