import backend.js.JsFunctionScope;
import backend.js.JsStmtEmitter;
import backend.js.JsWriter;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

/**
	F2-3 regression coverage: JS uninitialized local `var` null parity and typed
	statement/expression `catch (e:T)` condition lowering (class hierarchy,
	interfaces, enums, primitives, `null`, typedef aliases, `__init__`, and
	rethrow propagation).

	Runs the exact same Haxe fixture through upstream Haxe 4.3.7 (`haxe --js`)
	and `hxhx` `js-native` under `node --use-strict`, asserting byte-for-byte
	stdout parity.
**/
class M14JsCatchAndLocalInitTest {
	static function resolveUpstreamHaxe():String {
		final configured = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		if (configured != null && configured.length > 0)
			return configured;
		if (FileSystem.exists("node_modules/.bin/haxe"))
			return "node_modules/.bin/haxe";
		return "haxe";
	}

	static function runChecked(executable:String, arguments:Array<String>):String {
		final observed = ObservedProcess.run(executable, arguments, 60);
		if (!observed.succeeded())
			throw "command failed ("
				+ observed.status()
				+ "): "
				+ executable
				+ " "
				+ arguments.join(" ")
				+ "\n"
				+ observed.stdout
				+ observed.stderr;
		return observed.stdout;
	}

	static function assertContains(haystack:String, needle:String, label:String):Void {
		if (haystack == null || haystack.indexOf(needle) < 0)
			throw label + ": expected substring '" + needle + "' in:\n" + haystack;
	}

	static function assertNotContains(haystack:String, needle:String, label:String):Void {
		if (haystack != null && haystack.indexOf(needle) >= 0)
			throw label + ": unexpected substring '" + needle + "' in:\n" + haystack;
	}

	static function fixtureSources():Array<{path:String, source:String}> {
		final remoteCodeSource = ["package pkg;", "", "enum RemoteCode {", "\tEmpty;", "\tCode(n:Int);", "}"].join("\n");

		final mainSource = [
			"import haxe.Exception;",
			"import pkg.RemoteCode as AliasCode;",
			"",
			"interface IBase {}",
			"interface IChild extends IBase {}",
			"interface IOther {}",
			"",
			"class Base implements IBase {",
			"\tpublic function new() {}",
			"}",
			"",
			"class InheritedChild extends Base {",
			"\tpublic function new() {",
			"\t\tsuper();",
			"\t}",
			"}",
			"",
			"class SubChild extends Base implements IChild {",
			"\tpublic function new() {",
			"\t\tsuper();",
			"\t}",
			"}",
			"",
			"class DirectChildImpl implements IChild {",
			"\tpublic function new() {}",
			"}",
			"",
			"class Unrelated implements IOther {",
			"\tpublic function new() {}",
			"}",
			"",
			"class CustomException extends Exception {",
			"\tpublic final code:Int;",
			"",
			"\tpublic function new(code:Int, msg:String) {",
			"\t\tsuper(msg);",
			"\t\tthis.code = code;",
			"\t}",
			"}",
			"",
			"enum Color {",
			"\tRed;",
			"\tRgb(r:Int, g:Int, b:Int);",
			"}",
			"",
			"enum Shape {",
			"\tCircle(r:Int);",
			"}",
			"",
			"enum GenericBox<T> {",
			"\tFull(v:T);",
			"\tEmptyBox;",
			"}",
			"",
			"typedef AliasBase = Base;",
			"typedef AliasIBase = IBase;",
			"typedef AliasColor = Color;",
			"",
			"class InitProbe {",
			"\tpublic static var summary:String;",
			"",
			"\tstatic function __init__():Void {",
			"\t\tvar parts = [];",
			"\t\ttry {",
			"\t\t\tthrow Color.Red;",
			"\t\t} catch (e:Shape) {",
			"\t\t\tparts.push(\"bad-shape\");",
			"\t\t} catch (e:Color) {",
			"\t\t\tparts.push(\"init-color:\" + Std.string(e));",
			"\t\t}",
			"\t\ttry {",
			"\t\t\tthrow new DirectChildImpl();",
			"\t\t} catch (e:IBase) {",
			"\t\t\tparts.push(\"init-ibase\");",
			"\t\t}",
			"\t\tsummary = parts.join(\"|\");",
			"\t}",
			"}",
			"",
			"class Main {",
			"\tstatic function log(line:String):Void {",
			"\t\tjs.Browser.console.log(line);",
			"\t}",
			"",
			"\tstatic function eqNullInt(x:Null<Int>, y:Null<Int>):Bool {",
			"\t\treturn x == y;",
			"\t}",
			"",
			"\tstatic function neqNullInt(x:Null<Int>, y:Null<Int>):Bool {",
			"\t\treturn x != y;",
			"\t}",
			"",
			"\tstatic function throwAny(v:Dynamic):Void {",
			"\t\tthrow v;",
			"\t}",
			"",
			"\tstatic function testLocalInit():Void {",
			"\t\tvar b:Null<Int> = null;",
			"\t\tvar a:Null<Int>;",
			"\t\tfunction readA():Null<Int> return a;",
			"\t\tlog(\"local.int.init=\" + (readA() == b) + \":\" + (readA() != b) + \":\" + (readA() == null) + \":\" + (null == readA()) + \":\" + eqNullInt(readA(), b) + \":\" + neqNullInt(readA(), b));",
			"\t\ta = 17;",
			"\t\tlog(\"local.int.assigned=\" + (readA() == 17) + \":\" + (readA() == b));",
			"",
			"\t\tvar s:Null<String>;",
			"\t\tvar sNull:Null<String> = null;",
			"\t\tfunction readS():Null<String> return s;",
			"\t\tlog(\"local.str.init=\" + (readS() == sNull) + \":\" + (readS() != sNull) + \":\" + (readS() == null));",
			"",
			"\t\tvar d:Dynamic;",
			"\t\tfunction readD():Dynamic return d;",
			"\t\tlog(\"local.dyn.init=\" + (readD() == b) + \":\" + (readD() == null));",
			"",
			"\t\tvar loopParts = [];",
			"\t\tfor (i in 0...3) {",
			"\t\t\tvar lv:Null<Int>;",
			"\t\t\tvar readLv = function():Null<Int> return lv;",
			"\t\t\tif (i == 0) lv = 42;",
			"\t\t\tloopParts.push(Std.string(readLv()) + \":\" + (readLv() == b) + \":\" + (readLv() == null));",
			"\t\t}",
			"\t\tlog(\"local.loop=\" + loopParts.join(\",\"));",
			"",
			"\t\tvar sh:Null<Int> = 1;",
			"\t\t{",
			"\t\t\tvar sh:Null<Int>;",
			"\t\t\tfunction readSh():Null<Int> return sh;",
			"\t\t\tlog(\"local.shadow.inner.init=\" + (readSh() == b));",
			"\t\t\tsh = 2;",
			"\t\t\tlog(\"local.shadow.inner.after=\" + readSh());",
			"\t\t}",
			"\t\tlog(\"local.shadow.outer=\" + sh);",
			"\t}",
			"",
			"\tstatic function dispatchAll(v:Dynamic):String {",
			"\t\ttry {",
			"\t\t\tthrowAny(v);",
			"\t\t\treturn \"none\";",
			"\t\t} catch (e:SubChild) {",
			"\t\t\treturn \"SubChild\";",
			"\t\t} catch (e:IChild) {",
			"\t\t\treturn \"IChild\";",
			"\t\t} catch (e:Base) {",
			"\t\t\treturn \"Base\";",
			"\t\t} catch (e:IBase) {",
			"\t\t\treturn \"IBase\";",
			"\t\t} catch (e:IOther) {",
			"\t\t\treturn \"IOther\";",
			"\t\t} catch (e:Color) {",
			"\t\t\treturn switch (e) {",
			"\t\t\t\tcase Red: \"Color:Red\";",
			"\t\t\t\tcase Rgb(r, g, b): \"Color:Rgb(\" + r + \",\" + g + \",\" + b + \")\";",
			"\t\t\t};",
			"\t\t} catch (e:Shape) {",
			"\t\t\treturn \"Shape:\" + Std.string(e);",
			"\t\t} catch (e:GenericBox<Dynamic>) {",
			"\t\t\treturn \"GenericBox:\" + Std.string(e);",
			"\t\t} catch (e:AliasCode) {",
			"\t\t\treturn \"RemoteCode:\" + Std.string(e);",
			"\t\t} catch (e:Int) {",
			"\t\t\treturn \"Int:\" + e;",
			"\t\t} catch (e:Float) {",
			"\t\t\treturn \"Float:\" + e;",
			"\t\t} catch (e:Bool) {",
			"\t\t\treturn \"Bool:\" + e;",
			"\t\t} catch (e:String) {",
			"\t\t\treturn \"String:\" + e;",
			"\t\t} catch (e:Array<Dynamic>) {",
			"\t\t\treturn \"Array:\" + e.length;",
			"\t\t} catch (e:Dynamic) {",
			"\t\t\treturn e == null ? \"Dynamic:null\" : \"Dynamic:other\";",
			"\t\t}",
			"\t}",
			"",
			"\tstatic function dispatchExceptions(v:Exception):String {",
			"\t\ttry {",
			"\t\t\tthrow v;",
			"\t\t\treturn \"none\";",
			"\t\t} catch (e:CustomException) {",
			"\t\t\treturn \"CustomException:\" + e.code;",
			"\t\t} catch (e:Exception) {",
			"\t\t\treturn \"Exception\";",
			"\t\t}",
			"\t}",
			"",
			"\tstatic function dispatchIBaseOnly(v:Dynamic):String {",
			"\t\ttry {",
			"\t\t\tthrowAny(v);",
			"\t\t\treturn \"none\";",
			"\t\t} catch (e:IBase) {",
			"\t\t\treturn \"IBase\";",
			"\t\t} catch (e:Dynamic) {",
			"\t\t\treturn \"Other\";",
			"\t\t}",
			"\t}",
			"",
			"\tstatic function dispatchAliases(v:Dynamic):String {",
			"\t\ttry {",
			"\t\t\tthrowAny(v);",
			"\t\t\treturn \"none\";",
			"\t\t} catch (e:AliasBase) {",
			"\t\t\treturn \"AliasBase\";",
			"\t\t} catch (e:AliasIBase) {",
			"\t\t\treturn \"AliasIBase\";",
			"\t\t} catch (e:AliasColor) {",
			"\t\t\treturn \"AliasColor:\" + Std.string(e);",
			"\t\t} catch (e:Any) {",
			"\t\t\treturn \"Any:\" + Std.string(e);",
			"\t\t}",
			"\t}",
			"",
			"\tstatic function dispatchNullable(v:Dynamic):String {",
			"\t\ttry {",
			"\t\t\tthrowAny(v);",
			"\t\t\treturn \"none\";",
			"\t\t} catch (e:Null<Color>) {",
			"\t\t\treturn \"NullColor:\" + Std.string(e);",
			"\t\t} catch (e:Null<IBase>) {",
			"\t\t\treturn \"NullIBase\";",
			"\t\t} catch (e:Null<Int>) {",
			"\t\t\treturn \"NullInt:\" + e;",
			"\t\t} catch (e:Dynamic) {",
			"\t\t\treturn \"NullDyn:\" + Std.string(e);",
			"\t\t}",
			"\t}",
			"",
			"\tstatic function dispatchExprAndRethrow(v:Dynamic):String {",
			"\t\treturn try {",
			"\t\t\ttry {",
			"\t\t\t\tthrowAny(v);",
			"\t\t\t\t\"none\";",
			"\t\t\t} catch (e:Color) {",
			"\t\t\t\t\"inner-color:\" + Std.string(e);",
			"\t\t\t} catch (e:IChild) {",
			"\t\t\t\t\"inner-ichild\";",
			"\t\t\t}",
			"\t\t} catch (e:Shape) {",
			"\t\t\t\"outer-shape:\" + Std.string(e);",
			"\t\t} catch (e:IBase) {",
			"\t\t\t\"outer-ibase\";",
			"\t\t} catch (e:Dynamic) {",
			"\t\t\t\"outer-dyn:\" + Std.string(e);",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function main():Void {",
			"\t\ttestLocalInit();",
			"\t\tlog(\"init.probe=\" + InitProbe.summary);",
			"\t\tlog(\"all.SubChild=\" + dispatchAll(new SubChild()));",
			"\t\tlog(\"all.DirectChildImpl=\" + dispatchAll(new DirectChildImpl()));",
			"\t\tlog(\"all.InheritedChild=\" + dispatchAll(new InheritedChild()));",
			"\t\tlog(\"all.Base=\" + dispatchAll(new Base()));",
			"\t\tlog(\"all.Unrelated=\" + dispatchAll(new Unrelated()));",
			"\t\tlog(\"ibase.Base=\" + dispatchIBaseOnly(new Base()));",
			"\t\tlog(\"ibase.InheritedChild=\" + dispatchIBaseOnly(new InheritedChild()));",
			"\t\tlog(\"ibase.SubChild=\" + dispatchIBaseOnly(new SubChild()));",
			"\t\tlog(\"ibase.DirectChildImpl=\" + dispatchIBaseOnly(new DirectChildImpl()));",
			"\t\tlog(\"ibase.Unrelated=\" + dispatchIBaseOnly(new Unrelated()));",
			"\t\tlog(\"ibase.Null=\" + dispatchIBaseOnly(null));",
			"\t\tlog(\"all.ColorRed=\" + dispatchAll(Color.Red));",
			"\t\tlog(\"all.ColorRgb=\" + dispatchAll(Color.Rgb(10, 20, 30)));",
			"\t\tlog(\"all.ShapeCircle=\" + dispatchAll(Shape.Circle(9)));",
			"\t\tlog(\"all.GenericFull=\" + dispatchAll(GenericBox.Full(7)));",
			"\t\tlog(\"all.GenericEmpty=\" + dispatchAll(GenericBox.EmptyBox));",
			"\t\tlog(\"all.RemoteEmpty=\" + dispatchAll(AliasCode.Empty));",
			"\t\tlog(\"all.RemoteCode=\" + dispatchAll(AliasCode.Code(404)));",
			"\t\tlog(\"all.FakeEname=\" + dispatchAll({__ename__: \"Color\"}));",
			"\t\tlog(\"all.FakeObj=\" + dispatchAll({_hx_index: 0}));",
			"\t\tlog(\"ex.CustomEx=\" + dispatchExceptions(new CustomException(7, \"boom\")));",
			"\t\tlog(\"ex.BaseEx=\" + dispatchExceptions(new Exception(\"base\")));",
			"\t\tlog(\"all.Int42=\" + dispatchAll(42));",
			"\t\tlog(\"all.Int0=\" + dispatchAll(0));",
			"\t\tlog(\"all.Float3_5=\" + dispatchAll(3.5));",
			"\t\tlog(\"all.Float3_0=\" + dispatchAll(3.0));",
			"\t\tlog(\"all.FloatBig=\" + dispatchAll(1e12));",
			"\t\tlog(\"all.NaN=\" + dispatchAll(Math.NaN));",
			"\t\tlog(\"all.BoolTrue=\" + dispatchAll(true));",
			"\t\tlog(\"all.BoolFalse=\" + dispatchAll(false));",
			"\t\tlog(\"all.StrHi=\" + dispatchAll(\"hi\"));",
			"\t\tlog(\"all.StrEmpty=\" + dispatchAll(\"\"));",
			"\t\tlog(\"all.Array2=\" + dispatchAll([1, 2]));",
			"\t\tlog(\"all.Array0=\" + dispatchAll([]));",
			"\t\tlog(\"all.Null=\" + dispatchAll(null));",
			"\t\tlog(\"alias.InheritedChild=\" + dispatchAliases(new InheritedChild()));",
			"\t\tlog(\"alias.DirectChildImpl=\" + dispatchAliases(new DirectChildImpl()));",
			"\t\tlog(\"alias.ColorRed=\" + dispatchAliases(Color.Red));",
			"\t\tlog(\"alias.Null=\" + dispatchAliases(null));",
			"\t\tlog(\"nullable.Color=\" + dispatchNullable(Color.Red));",
			"\t\tlog(\"nullable.IBase=\" + dispatchNullable(new DirectChildImpl()));",
			"\t\tlog(\"nullable.Int=\" + dispatchNullable(5));",
			"\t\tlog(\"nullable.Null=\" + dispatchNullable(null));",
			"\t\tlog(\"expr.Color=\" + dispatchExprAndRethrow(Color.Red));",
			"\t\tlog(\"expr.DirectChildImpl=\" + dispatchExprAndRethrow(new DirectChildImpl()));",
			"\t\tlog(\"expr.Shape=\" + dispatchExprAndRethrow(Shape.Circle(5)));",
			"\t\tlog(\"expr.InheritedChild=\" + dispatchExprAndRethrow(new InheritedChild()));",
			"\t\tlog(\"expr.Null=\" + dispatchExprAndRethrow(null));",
			"\t}",
			"}"
		].join("\n");

		return [
			{path: "pkg/RemoteCode.hx", source: remoteCodeSource},
			{path: "Main.hx", source: mainSource}
		];
	}

	static function testDirectStmtEmitterContracts():Void {
		final pos = HxPos.unknown();
		final writer = new JsWriter();
		final scope = new JsFunctionScope(new haxe.ds.StringMap<String>());
		JsStmtEmitter.emitFunctionBody(writer, [
			SVar("a", "Null<Int>", null, pos),
			SVar("b", "Null<Int>", ENull, pos),
			SExpr(ECall(EField(EIdent("Sys"), "println"), [EBinop("==", EIdent("a"), EIdent("b"))]), pos),
			SForIn("i", ERange(EInt(0), EInt(3)), SBlock([
				SVar("x", "Null<Int>", null, pos),
				SIf(EBinop("==", EIdent("i"), EInt(0)), SExpr(EBinop("=", EIdent("x"), EInt(42)), pos), null, pos),
				SExpr(ECall(EField(EIdent("Sys"), "println"), [EBinop("==", EIdent("x"), EIdent("b"))]), pos)
			], pos), pos)
		], scope);
		final js = writer.toString();
		assertContains(js, "var a = null;", "uninitialized local var must initialize to null");
		assertContains(js, "var x = null;", "uninitialized loop-body local var must reset to null per iteration");
		assertNotContains(js, "var a;\n", "uninitialized local var must not remain undefined");
		assertNotContains(js, "var x;\n", "uninitialized loop-body local var must not remain undefined");

		final output = JsRuntimeFixture.reserveOutput();
		final script = output + "/direct.js";
		File.saveContent(script, js);
		final stdout = runChecked("node", ["--use-strict", script]);
		if (stdout != "true\nfalse\ntrue\ntrue\n")
			throw "direct uninitialized local var == null parity failed: got " + stdout;
		@:privateAccess JsRuntimeFixture.removeOutput(output);

		// Unresolved nominal catch type must still fail fast with explicit diagnostic.
		var failedFast = false;
		try {
			final errWriter = new JsWriter();
			final errScope = new JsFunctionScope(new haxe.ds.StringMap<String>());
			JsStmtEmitter.emitFunctionBody(errWriter, [
				STry(SBlock([], pos), [{name: "e", typeHint: "MissingType", body: SBlock([], pos)}], pos)
			], errScope);
		} catch (msg:String) {
			failedFast = msg.indexOf("JavaScript catch requires its resolved class owner: MissingType") >= 0;
		}
		if (!failedFast)
			throw "unresolved catch type must fail fast";
	}

	static function testEmittedCatchShapes(program:MacroExpandedProgram):Void {
		final output = JsRuntimeFixture.reserveOutput();
		final script = output + "/shape.js";
		new backend.js.JsBackend().emit(program, new backend.BackendContext(output, script, "Main", false, HxDefineMap.fromRawDefines(["js=1", "js-es=5"])));
		final emitted = File.getContent(script);
		assertContains(emitted, "__hx_cls_haxe_Exception.caught(__hx_err)", "typed catch must convert carrier through haxe.Exception.caught");
		assertContains(emitted, ".unwrap();", "ordinary catch must unwrap caught exception before matching");
		if (!~/__hx_is_nominal\(__hx_unwrapped_\d+, __hx_cls_IBase\)/.match(emitted))
			throw "interface catch must route unwrapped value through __hx_is_nominal";
		if (!~/__hx_is_nominal\(__hx_unwrapped_\d+, __hx_cls_Base\)/.match(emitted))
			throw "class catch must route unwrapped value through __hx_is_nominal";
		if (!~/\$hxEnums\[__hx_unwrapped_\d+\.__enum__\] === __hx_cls_Color/.match(emitted))
			throw "enum catch must check $hxEnums descriptor identity on unwrapped value";
		assertNotContains(emitted, "instanceof __hx_cls_Color", "enum catch must not emit instanceof");
		assertNotContains(emitted, "instanceof __hx_cls_Shape", "enum catch must not emit instanceof");
		assertNotContains(emitted, "instanceof __hx_cls_IBase", "interface catch must not emit raw instanceof");
		@:privateAccess JsRuntimeFixture.removeOutput(output);
	}

	static function main():Void {
		final sources = fixtureSources();
		final output = JsRuntimeFixture.reserveOutput();
		for (entry in sources) {
			final fullPath = Path.join([output, entry.path]);
			final dir = Path.directory(fullPath);
			if (!FileSystem.exists(dir))
				FileSystem.createDirectory(dir);
			File.saveContent(fullPath, entry.source);
		}

		final upstreamJs = Path.join([output, "upstream.js"]);
		runChecked(resolveUpstreamHaxe(), ["-cp", output, "-main", "Main", "-js", upstreamJs]);
		final upstreamStdout = runChecked("node", ["--use-strict", upstreamJs]);

		assertContains(upstreamStdout, "local.int.init=true:false:true:true:true:false\n", "upstream local init parity check");
		assertContains(upstreamStdout, "local.loop=42:false:false,null:true:true,null:true:true\n", "upstream loop local init parity check");
		assertContains(upstreamStdout, "init.probe=init-color:Red|init-ibase\n", "upstream __init__ catch check");
		assertContains(upstreamStdout, "ibase.InheritedChild=IBase\n", "upstream inherited interface catch check");
		assertContains(upstreamStdout, "ibase.DirectChildImpl=IBase\n", "upstream super-interface catch check");
		assertContains(upstreamStdout, "all.ColorRgb=Color:Rgb(10,20,30)\n", "upstream enum catch check");
		assertContains(upstreamStdout, "all.RemoteCode=RemoteCode:Code(404)\n", "upstream packaged/aliased enum catch check");
		assertContains(upstreamStdout, "ex.CustomEx=CustomException:7\n", "upstream Exception subclass catch check");
		assertContains(upstreamStdout, "ex.BaseEx=Exception\n", "upstream Exception base catch check");
		assertContains(upstreamStdout, "all.Int42=Int:42\n", "upstream Int catch check");
		assertContains(upstreamStdout, "all.Float3_5=Float:3.5\n", "upstream Float catch check");
		assertContains(upstreamStdout, "all.StrHi=String:hi\n", "upstream String catch check");
		assertContains(upstreamStdout, "all.Array2=Array:2\n", "upstream Array catch check");
		assertContains(upstreamStdout, "all.Null=Dynamic:null\n", "upstream null throw safety check");
		Sys.println("JS_CATCH_AND_LOCAL_INIT_UPSTREAM:PASS");

		final program = JsSourceProgramFixture.build({
			sources: sources,
			requiredModules: ["Std", "haxe.Exception"],
			mode: "no"
		});
		JsRuntimeFixture.assertProgramRuntime(program, "Main", upstreamStdout, ["--use-strict"]);
		Sys.println("JS_CATCH_AND_LOCAL_INIT_RUNTIME:PASS");

		testEmittedCatchShapes(program);
		testDirectStmtEmitterContracts();
		Sys.println("JS_CATCH_AND_LOCAL_INIT_CONTRACTS:PASS");

		@:privateAccess JsRuntimeFixture.removeOutput(output);
	}
}
