import haxe.io.Path;
import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	Verify JavaScript core runtime type operands (`Int`, `Float`, `Bool`, `Dynamic`, `Class`, `Enum`)
	plus enum value runtime checks against upstream Haxe 4.3.7 (`haxe_ocaml-u1jvs`).

	Compiles the same fixture through upstream Haxe 4.3.7 (`haxe --js`) and `hxhx` `js-native`,
	runs both under `node --use-strict`, and asserts byte-for-byte stdout parity for:
	- Runtime type values (`Float === Number`, `Bool === Boolean`, distinct object markers for
	  `Int`, `Dynamic`, `Class`, `Enum`, and local-variable shadowing immunity).
	- Direct `x is T` checks with single-evaluation side-effect counting.
	- Static and dynamic `Std.isOfType(x, T)` / `js.Boot.__instanceof` checks across primitives,
	  boxed JS wrappers, edge floats (`-0.0`, `2.0`, `1.5`, Int32 bounds, `NaN`, `Infinity`),
	  classes, interfaces, native constructors (`String`, `Array`, `Date`), enums, enum values,
	  and `null`.
**/
class M14JsCoreRuntimeTypeAllTest {
	static function main():Void {
		final workDir = ".tmp/m14-js-core-runtime-type-all-" + Std.string(Math.floor(Sys.time() * 1000)) + "-" + Std.string(Std.random(1000000));
		try {
			FileSystem.createDirectory(workDir);
			final srcDir = Path.join([workDir, "src"]);
			FileSystem.createDirectory(srcDir);
			File.saveContent(Path.join([srcDir, "Main.hx"]), fixtureSource());

			final upstreamJs = Path.join([workDir, "upstream.js"]);
			runChecked(resolveUpstreamHaxe(), ["-cp", srcDir, "-main", "Main", "--js", upstreamJs]);
			final expected = runChecked("node", ["--use-strict", upstreamJs]);

			final outDir = Path.join([workDir, "candidate"]);
			final candidateJs = Path.join([outDir, "out.js"]);
			compileJs([
				"--hxhx-backend",
				"js-native",
				"--hxhx-no-run",
				"--hxhx-out",
				outDir,
				"-cp",
				srcDir,
				"-main",
				"Main",
				"--js",
				candidateJs
			]);
			final actual = runChecked("node", ["--use-strict", candidateJs]);
			if (actual != expected)
				throw "JS core runtime type parity mismatch:\n--- expected (upstream) ---\n" + expected + "\n--- actual (hxhx) ---\n" + actual;
		} catch (error:haxe.Exception) {
			cleanupDir(workDir);
			throw error;
		}
		cleanupDir(workDir);
		Sys.println("M14_JS_CORE_RUNTIME_TYPE_ALL:PASS");
	}

	static function fixtureSource():String {
		return [
			"interface MyIface {}",
			"class MyClass implements MyIface {",
			"\tpublic function new() {}",
			"}",
			"enum MyEnum {",
			"\tAlpha;",
			"\tBeta(n:Int);",
			"}",
			"enum OtherEnum {",
			"\tGamma;",
			"}",
			"class Main {",
			"\tstatic var evalCount = 0;",
			"\tstatic function emit(label:String, value:Dynamic):Void {",
			"\t\tjs.Browser.console.log(label + \"=\" + Std.string(value));",
			"\t}",
			"\tstatic function nextVal(v:Dynamic):Dynamic {",
			"\t\tevalCount++;",
			"\t\treturn v;",
			"\t}",
			"\tstatic function shadowInt(v:Dynamic, Int:Int):Bool return v is Int;",
			"\tstatic function shadowFloat(v:Dynamic, Float:Int):Bool return v is Float;",
			"\tstatic function shadowBool(v:Dynamic, Bool:Int):Bool return v is Bool;",
			"\tstatic function shadowDynamic(v:Dynamic, Dynamic:Int):Bool return v is Dynamic;",
			"\tstatic function shadowClass(v:Dynamic, Class:Int):Bool return v is Class;",
			"\tstatic function shadowEnum(v:Dynamic, Enum:Int):Bool return v is Enum;",
			"\tstatic function shadowTypeValues(Int:Int, Float:Int, Bool:Int, Dynamic:Int, Class:Int, Enum:Int):String {",
			"\t\tfinal tInt:Dynamic = Int;",
			"\t\treturn Std.string(tInt + Float + Bool + Dynamic + Class + Enum);",
			"\t}",
			"\tstatic function dynamicCheck(v:Dynamic, t:Dynamic):Bool {",
			"\t\treturn Std.isOfType(v, t);",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tfinal tInt:Dynamic = Int;",
			"\t\tfinal tFloat:Dynamic = Float;",
			"\t\tfinal tBool:Dynamic = Bool;",
			"\t\tfinal tDyn:Dynamic = Dynamic;",
			"\t\tfinal tCls:Dynamic = Class;",
			"\t\tfinal tEnm:Dynamic = Enum;",
			"\t\tfinal tStr:Dynamic = String;",
			"\t\tfinal tArr:Dynamic = Array;",
			"\t\temit(\"Float===Number\", js.Syntax.strictEq(tFloat, js.Syntax.code(\"Number\")));",
			"\t\temit(\"Bool===Boolean\", js.Syntax.strictEq(tBool, js.Syntax.code(\"Boolean\")));",
			"\t\temit(\"String===String\", js.Syntax.strictEq(tStr, js.Syntax.code(\"String\")));",
			"\t\temit(\"Array===Array\", js.Syntax.strictEq(tArr, js.Syntax.code(\"Array\")));",
			"\t\temit(\"typeof.Int\", js.Syntax.typeof(tInt));",
			"\t\temit(\"typeof.Dynamic\", js.Syntax.typeof(tDyn));",
			"\t\temit(\"typeof.Class\", js.Syntax.typeof(tCls));",
			"\t\temit(\"typeof.Enum\", js.Syntax.typeof(tEnm));",
			"\t\temit(\"Int===Int\", js.Syntax.strictEq(tInt, Int));",
			"\t\temit(\"Int!=Dyn\", !js.Syntax.strictEq(tInt, tDyn));",
			"\t\temit(\"Cls!=Enm\", !js.Syntax.strictEq(tCls, tEnm));",
			"\t\temit(\"Int!=Cls\", !js.Syntax.strictEq(tInt, tCls));",
			"\t\temit(\"Dyn!=Enm\", !js.Syntax.strictEq(tDyn, tEnm));",
			"\t\temit(\"shadowLocal\", shadowTypeValues(1, 2, 3, 4, 5, 6));",
			"\t\temit(\"shadowIs\", [shadowInt(42, 0), shadowFloat(1.5, 0), shadowBool(true, 0), shadowDynamic(0, 0), shadowClass(MyClass, 0), shadowEnum(MyEnum, 0)].join(\",\"));",
			"",
			"\t\t// Single-evaluation checks for `x is T` across all 6 core types + EnumDeclaration",
			"\t\tevalCount = 0;",
			"\t\tfinal single = [",
			"\t\t\tnextVal(7) is Int,",
			"\t\t\tnextVal(2.5) is Float,",
			"\t\t\tnextVal(false) is Bool,",
			"\t\t\tnextVal(\"\") is Dynamic,",
			"\t\t\tnextVal(MyClass) is Class,",
			"\t\t\tnextVal(MyEnum) is Enum,",
			"\t\t\tnextVal(MyEnum.Beta(3)) is MyEnum",
			"\t\t];",
			"\t\temit(\"singleEval\", single.join(\",\") + \"#\" + evalCount);",
			"",
			"\t\t// Numeric checks (direct `is`, static `Std.isOfType`, and dynamic `Std.isOfType`)",
			"\t\tfinal numCases:Array<{k:String, v:Dynamic}> = [",
			"\t\t\t{k: \"0\", v: 0},",
			"\t\t\t{k: \"-0.0\", v: -0.0},",
			"\t\t\t{k: \"2.0\", v: 2.0},",
			"\t\t\t{k: \"1.5\", v: 1.5},",
			"\t\t\t{k: \"maxI32\", v: 2147483647},",
			"\t\t\t{k: \"minI32\", v: -2147483648},",
			"\t\t\t{k: \"overI32\", v: 2147483648.0},",
			"\t\t\t{k: \"NaN\", v: Math.NaN},",
			"\t\t\t{k: \"Inf\", v: Math.POSITIVE_INFINITY},",
			"\t\t\t{k: \"boxedNum\", v: js.Syntax.code(\"new Number(1)\")},",
			"\t\t\t{k: \"str1\", v: \"1\"},",
			"\t\t\t{k: \"null\", v: null}",
			"\t\t];",
			"\t\tfor (c in numCases) {",
			"\t\t\temit(\"int:\" + c.k, (c.v is Int) + \"/\" + Std.isOfType(c.v, Int) + \"/\" + dynamicCheck(c.v, tInt));",
			"\t\t\temit(\"flt:\" + c.k, (c.v is Float) + \"/\" + Std.isOfType(c.v, Float) + \"/\" + dynamicCheck(c.v, tFloat));",
			"\t\t}",
			"",
			"\t\t// Bool & Dynamic checks",
			"\t\tfinal bdCases:Array<{k:String, v:Dynamic}> = [",
			"\t\t\t{k: \"true\", v: true},",
			"\t\t\t{k: \"false\", v: false},",
			"\t\t\t{k: \"boxedBool\", v: js.Syntax.code(\"new Boolean(true)\")},",
			"\t\t\t{k: \"0\", v: 0},",
			"\t\t\t{k: \"empty\", v: \"\"},",
			"\t\t\t{k: \"null\", v: null}",
			"\t\t];",
			"\t\tfor (c in bdCases) {",
			"\t\t\temit(\"bool:\" + c.k, (c.v is Bool) + \"/\" + Std.isOfType(c.v, Bool) + \"/\" + dynamicCheck(c.v, tBool));",
			"\t\t\temit(\"dyn:\" + c.k, (c.v is Dynamic) + \"/\" + Std.isOfType(c.v, Dynamic) + \"/\" + dynamicCheck(c.v, tDyn));",
			"\t\t}",
			"",
			"\t\t// Class, Enum, and specific EnumDeclaration checks",
			"\t\tfinal ceCases:Array<{k:String, v:Dynamic}> = [",
			"\t\t\t{k: \"MyClass\", v: MyClass},",
			"\t\t\t{k: \"MyIface\", v: MyIface},",
			"\t\t\t{k: \"MyEnum\", v: MyEnum},",
			"\t\t\t{k: \"OtherEnum\", v: OtherEnum},",
			"\t\t\t{k: \"inst\", v: new MyClass()},",
			"\t\t\t{k: \"alpha\", v: MyEnum.Alpha},",
			"\t\t\t{k: \"beta\", v: MyEnum.Beta(5)},",
			"\t\t\t{k: \"betaCtor\", v: MyEnum.Beta},",
			"\t\t\t{k: \"gamma\", v: OtherEnum.Gamma},",
			"\t\t\t{k: \"String\", v: String},",
			"\t\t\t{k: \"Array\", v: Array},",
			"\t\t\t{k: \"Date\", v: Date},",
			"\t\t\t{k: \"Int\", v: Int},",
			"\t\t\t{k: \"Float\", v: Float},",
			"\t\t\t{k: \"Bool\", v: Bool},",
			"\t\t\t{k: \"Dynamic\", v: Dynamic},",
			"\t\t\t{k: \"Class\", v: Class},",
			"\t\t\t{k: \"Enum\", v: Enum},",
			"\t\t\t{k: \"null\", v: null}",
			"\t\t];",
			"\t\tfor (c in ceCases) {",
			"\t\t\temit(\"cls:\" + c.k, (c.v is Class) + \"/\" + Std.isOfType(c.v, Class) + \"/\" + dynamicCheck(c.v, tCls));",
			"\t\t\temit(\"enm:\" + c.k, (c.v is Enum) + \"/\" + Std.isOfType(c.v, Enum) + \"/\" + dynamicCheck(c.v, tEnm));",
			"\t\t\temit(\"myEnm:\" + c.k, (c.v is MyEnum) + \"/\" + Std.isOfType(c.v, MyEnum) + \"/\" + dynamicCheck(c.v, MyEnum));",
			"\t\t}",
			"",
			"\t\t// Global String/Array replacement must not misclassify Replacement as Class or lose original Class identity",
			"\t\tfinal origStr:Dynamic = js.Syntax.code(\"String\");",
			"\t\tfinal fakeStr:Dynamic = js.Syntax.code(\"(function FakeString() {})\");",
			"\t\tjs.Syntax.code(\"globalThis.String = {0}\", fakeStr);",
			"\t\tfinal origA = origStr is Class;",
			"\t\tfinal origB = dynamicCheck(origStr, tCls);",
			"\t\tfinal fakeA = fakeStr is Class;",
			"\t\tfinal fakeB = dynamicCheck(fakeStr, tCls);",
			"\t\tjs.Syntax.code(\"globalThis.String = {0}\", origStr);",
			"\t\temit(\"replaceStr.origIsCls\", origA + \"/\" + origB);",
			"\t\temit(\"replaceStr.fakeIsCls\", fakeA + \"/\" + fakeB);",
			"\t\tfinal arrProtoObj:Dynamic = js.Syntax.code(\"Object.create(Array.prototype)\");",
			"\t\temit(\"arrProto\", (arrProtoObj is Array) + \"/\" + Std.isOfType(arrProtoObj, Array) + \"/\" + dynamicCheck(arrProtoObj, tArr));",
			"\t}",
			"}"
		].join("\n") + "\n";
	}

	static function compileJs(arguments:Array<String>):Void {
		final request = CompilationRequestContext.server(1);
		final code = Stage3Compiler.runRequest(arguments, request);
		final output = new StringBuf();
		for (event in request.output.events())
			output.add(event.text);
		request.close(code == 0);
		if (code != 0)
			throw "hxhx compile failed (" + arguments.join(" ") + "):\n" + output.toString();
	}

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

	static function cleanupDir(dir:String):Void {
		if (!FileSystem.exists(dir))
			return;
		for (entry in FileSystem.readDirectory(dir)) {
			final full = Path.join([dir, entry]);
			if (FileSystem.isDirectory(full))
				cleanupDir(full);
			else
				FileSystem.deleteFile(full);
		}
		FileSystem.deleteDirectory(dir);
	}
}
