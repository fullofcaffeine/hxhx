import haxe.io.Path;
import sys.io.File;
import sys.io.Process;

/**
	Parser, typer, and upstream Haxe 4.3.7 JS parity test for module-level
	property accessors (`(get, set)`, `(get, never)`, `(default, set)`),
	module-field visibility/metadata (`@:isVar`, `private`, `inline`),
	semicolonless block/closure initializers, plain-import bare module field
	resolution/writes, and module-level `dynamic` functions (`haxe_ocaml-v8k69`).
**/
class M14ModuleFieldPropertiesTest {
	static function resolveUpstreamHaxe():String {
		final env = Sys.getEnv("HAXE_BIN");
		if (env != null && StringTools.trim(env).length > 0)
			return StringTools.trim(env);
		return "haxe";
	}

	static function runChecked(cmd:String, args:Array<String>):String {
		final process = new Process(cmd, args);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (code != 0)
			throw cmd + " " + args.join(" ") + " failed (" + code + "):\nSTDOUT:\n" + stdout + "\nSTDERR:\n" + stderr;
		return stdout;
	}

	static function assertTrue(condition:Bool, message:String):Void {
		if (!condition)
			throw "ASSERT FAILED: " + message;
	}

	static function defsSource():String {
		return [
			"package;",
			"",
			"@:isVar var label(get, set):String = 'a';",
			"function get_label():String return label + '!';",
			"function set_label(v:String):String return label = v;",
			"",
			"var computed(get, never):Int;",
			"function get_computed():Int return 42;",
			"",
			"var count(default, set):Int = 1;",
			"function set_count(v:Int):Int return count = v * 2;",
			"",
			"@:isVar private var hiddenProp(get, set):String = 'h';",
			"private function get_hiddenProp():String return hiddenProp;",
			"private function set_hiddenProp(v:String):String return hiddenProp = v;",
			"",
			"private var privVar:Int = 7;",
			"private final privFin:Int = 8;",
			"inline var INLINE_V = 10;",
			"inline final INLINE_F = 20;",
			"",
			"dynamic function dynAdd(x:Int):Int return x + 1;",
			"private dynamic function privDyn():String return 'pd';",
			"",
			"var noSemi = function(a:Int) { return a + 5; }",
			"var afterNoSemi:Int = 99;",
			"",
			"function acceptStr(s:String):String return '[' + s + ']';",
			"",
			"function runInternal():String {",
			"\tvar first = acceptStr(label);",
			"\tvar r = hiddenProp;",
			"\thiddenProp = 'h2';",
			"\tvar d1 = privDyn();",
			"\tprivDyn = () -> 'pd2';",
			"\treturn first + '|' + r + '|' + hiddenProp + '|' + privVar + '|' + privFin + '|' + d1 + '|' + privDyn() + '|' + noSemi(3) + '|' + afterNoSemi;",
			"}"
		].join("\n");
	}

	static function mixedSource():String {
		return [
			"package;",
			"",
			"@:isVar var modProp(get, set):String = 'm0';",
			"function get_modProp():String return modProp;",
			"function set_modProp(v:String):String return modProp = v;",
			"",
			"var inferredProp(default, set) = 'inf0';",
			"function set_inferredProp(v:String):String return inferredProp = v + '+';",
			"",
			"dynamic private function revDyn(x:Int):Int return x + 2;",
			"dynamic function bareDyn(x:Int):Int return x + 3;",
			"",
			"class Mixed {",
			"\tpublic static var CLASS_ONLY:Int = 55;",
			"\tpublic static function checkPriv():Int return revDyn(4);",
			"}"
		].join("\n");
	}

	static function mainSource():String {
		return [
			"package;",
			"import Defs;",
			"import Mixed;",
			"",
			"@:isVar var localProp(get, set):String = 'init';",
			"function get_localProp():String return localProp;",
			"function set_localProp(v:String):String return localProp = v + '*';",
			"",
			"dynamic function localDyn(v:String):String return 'L:' + v;",
			"",
			"class Main {",
			"\tstatic function log(s:String):Void {",
			"\t\tjs.Syntax.code('console.log({0})', s);",
			"\t}",
			"\tstatic function needStr(s:String):String return '<' + s + '>';",
			"\tstatic function main():Void {",
			"\t\tlog('p1=' + needStr(Defs.label) + ',' + needStr(label));",
			"\t\tDefs.label = 'b';",
			"\t\tlog('p2=' + needStr(label));",
			"\t\tlabel = 'c';",
			"\t\tlog('p3=' + needStr(Defs.label));",
			"\t\tlog('c=' + Defs.computed + ',' + computed);",
			"\t\tDefs.count = 5;",
			"\t\tcount += 3;",
			"\t\tlog('cnt=' + Defs.count + ',' + count);",
			"\t\tlog('inl=' + Defs.INLINE_V + ',' + Defs.INLINE_F + ',' + INLINE_V + ',' + INLINE_F);",
			"\t\tvar d1 = Defs.dynAdd(10);",
			"\t\tDefs.dynAdd = (x:Int) -> x * 10;",
			"\t\tlog('dyn=' + d1 + ',' + Defs.dynAdd(10) + ',' + dynAdd(3));",
			"\t\tlog('int=' + Defs.runInternal());",
			"\t\tmodProp = 'm1';",
			"\t\tinferredProp = 'inf1';",
			"\t\tvar b1 = bareDyn(10);",
			"\t\tbareDyn = (x:Int) -> x * 2;",
			"\t\tlog('mix=' + needStr(modProp) + '|' + needStr(inferredProp) + '|' + b1 + '|' + bareDyn(10) + '|' + Mixed.CLASS_ONLY + '|' + Mixed.checkPriv());",
			"\t\tvar lp1 = needStr(localProp);",
			"\t\tlocalProp = 'next';",
			"\t\tvar ld1 = localDyn(localProp);",
			"\t\tlocalDyn = (v:String) -> 'L2:' + v;",
			"\t\tlog('self=' + lp1 + '|' + localProp + '|' + ld1 + '|' + localDyn(localProp));",
			"\t}",
			"}"
		].join("\n");
	}

	static function findField(fields:Array<HxFieldDecl>, name:String):HxFieldDecl {
		for (field in fields)
			if (HxFieldDecl.getName(field) == name)
				return field;
		throw "missing parsed module field: " + name;
	}

	static function findFunction(functions:Array<HxFunctionDecl>, name:String):HxFunctionDecl {
		for (fn in functions)
			if (HxFunctionDecl.getName(fn) == name)
				return fn;
		throw "missing parsed module function: " + name;
	}

	static function hasMeta(metadata:Array<String>, expected:String):Bool {
		for (entry in metadata) {
			final trimmed = StringTools.trim(entry);
			if (trimmed == expected || trimmed == ":" + expected || trimmed == "@:" + expected || trimmed == "@" + expected)
				return true;
		}
		return false;
	}

	static function assertParserAst():Void {
		final parsed = new HxParser(defsSource()).parseModule("Defs");
		final mainClass = HxModuleDecl.getMainClass(parsed);
		final fields = HxClassDecl.getFields(mainClass);
		final functions = HxClassDecl.getFunctions(mainClass);

		final label = findField(fields, "label");
		assertTrue(HxFieldDecl.getVisibility(label) == HxVisibility.Public, "label visibility should default to Public");
		assertTrue(HxFieldDecl.getIsStatic(label), "label should be static");
		assertTrue(HxFieldDecl.getIsModuleLevel(label), "label should be marked module-level");
		assertTrue(HxFieldDecl.getPropertyGet(label) == "get", "label getter should be get, got: " + HxFieldDecl.getPropertyGet(label));
		assertTrue(HxFieldDecl.getPropertySet(label) == "set", "label setter should be set, got: " + HxFieldDecl.getPropertySet(label));
		assertTrue(StringTools.trim(HxFieldDecl.getTypeHint(label)) == "String", "label typeHint should be String, got: " + HxFieldDecl.getTypeHint(label));
		assertTrue(HxFieldDecl.getInit(label) != null, "label init should be preserved");
		assertTrue(hasMeta(HxFieldDecl.getMetadata(label), "isVar"), "label should keep @:isVar metadata");

		final computed = findField(fields, "computed");
		assertTrue(HxFieldDecl.getPropertyGet(computed) == "get", "computed getter should be get");
		assertTrue(HxFieldDecl.getPropertySet(computed) == "never", "computed setter should be never");
		assertTrue(StringTools.trim(HxFieldDecl.getTypeHint(computed)) == "Int", "computed typeHint should be Int");
		assertTrue(HxFieldDecl.getInit(computed) == null, "computed init should be null");

		final count = findField(fields, "count");
		assertTrue(HxFieldDecl.getPropertyGet(count) == "default", "count getter should be default");
		assertTrue(HxFieldDecl.getPropertySet(count) == "set", "count setter should be set");
		assertTrue(StringTools.trim(HxFieldDecl.getTypeHint(count)) == "Int", "count typeHint should be Int");
		assertTrue(HxFieldDecl.getInit(count) != null, "count init should be preserved");

		final hiddenProp = findField(fields, "hiddenProp");
		assertTrue(HxFieldDecl.getVisibility(hiddenProp) == HxVisibility.Private, "hiddenProp should preserve Private visibility");
		assertTrue(HxFieldDecl.getPropertyGet(hiddenProp) == "get", "hiddenProp getter should be get");
		assertTrue(HxFieldDecl.getPropertySet(hiddenProp) == "set", "hiddenProp setter should be set");
		assertTrue(hasMeta(HxFieldDecl.getMetadata(hiddenProp), "isVar"), "hiddenProp should preserve @:isVar");

		final privVar = findField(fields, "privVar");
		assertTrue(HxFieldDecl.getVisibility(privVar) == HxVisibility.Private, "privVar should preserve Private visibility");
		assertTrue(!HxFieldDecl.getIsFinal(privVar), "privVar should not be final");

		final privFin = findField(fields, "privFin");
		assertTrue(HxFieldDecl.getVisibility(privFin) == HxVisibility.Private, "privFin should preserve Private visibility");
		assertTrue(HxFieldDecl.getIsFinal(privFin), "privFin should be final");

		final inlineV = findField(fields, "INLINE_V");
		assertTrue(hasMeta(HxFieldDecl.getMetadata(inlineV), "inline"), "INLINE_V should preserve inline metadata");

		final inlineF = findField(fields, "INLINE_F");
		assertTrue(HxFieldDecl.getIsFinal(inlineF), "INLINE_F should be final");
		assertTrue(hasMeta(HxFieldDecl.getMetadata(inlineF), "inline"), "INLINE_F should preserve inline metadata");

		final noSemi = findField(fields, "noSemi");
		assertTrue(HxFieldDecl.getInit(noSemi) != null, "noSemi closure initializer should be preserved");
		final afterNoSemi = findField(fields, "afterNoSemi");
		assertTrue(StringTools.trim(HxFieldDecl.getTypeHint(afterNoSemi)) == "Int", "field after semicolonless closure initializer should parse");

		final dynAdd = findFunction(functions, "dynAdd");
		assertTrue(HxFunctionDecl.getVisibility(dynAdd) == HxVisibility.Public, "dynAdd visibility should be Public");
		assertTrue(hasMeta(HxFunctionDecl.getMetadata(dynAdd), "dynamic"), "dynAdd should preserve dynamic metadata");

		final privDyn = findFunction(functions, "privDyn");
		assertTrue(HxFunctionDecl.getVisibility(privDyn) == HxVisibility.Private, "privDyn should preserve Private visibility before dynamic");
		assertTrue(hasMeta(HxFunctionDecl.getMetadata(privDyn), "dynamic"), "privDyn should preserve dynamic metadata");

		final parsedMixed = new HxParser(mixedSource()).parseModule("Mixed");
		final mixedClass = HxModuleDecl.getMainClass(parsedMixed);
		final revDyn = findFunction(HxClassDecl.getFunctions(mixedClass), "revDyn");
		assertTrue(HxFunctionDecl.getVisibility(revDyn) == HxVisibility.Private, "revDyn should preserve Private visibility after dynamic");
		assertTrue(hasMeta(HxFunctionDecl.getMetadata(revDyn), "dynamic"), "revDyn should preserve dynamic metadata");
		final classOnly = findField(HxClassDecl.getFields(mixedClass), "CLASS_ONLY");
		assertTrue(!HxFieldDecl.getIsModuleLevel(classOnly), "ordinary class static field must not be marked module-level");

		final exported = hxhx.macro.MacroBuildFieldsExport.exportClass(mixedClass, "Mixed.hx");
		assertTrue(exported.length == 2, "Context.getBuildFields() must exclude module-level fields/functions, got: " + exported.length);

		final semiLess = new HxParser("var obj = { a: 1 }\nvar fn = function() {}\nclass AfterFn {}").parseModule("AfterFn");
		final semiFields = HxClassDecl.getFields(HxModuleDecl.getMainClass(semiLess));
		assertTrue(findField(semiFields, "obj") != null && findField(semiFields, "fn") != null,
			"semicolonless object/closure initializers before class must parse");

		var rejectedFinalProp = false;
		try {
			new HxParser("final bad(default, never):Int = 1;").parseModule("Bad");
		} catch (_:haxe.Exception) {
			rejectedFinalProp = true;
		}
		assertTrue(rejectedFinalProp, "final module field with property accessors must be rejected");
	}

	static function assertPlainImportVisibility():Void {
		final resolved = [
			new ResolvedModule("Defs", "Defs.hx", ParserStage.parse(defsSource(), "Defs.hx")),
			new ResolvedModule("Mixed", "Mixed.hx", ParserStage.parse(mixedSource(), "Mixed.hx")),
			new ResolvedModule("Caller", "Caller.hx", ParserStage.parse("class Caller {}", "Caller.hx"))
		];
		final index = TyperIndex.build(resolved);

		final defsImport = HxModuleDirective.normalImport("Defs");
		final mixedImport = HxModuleDirective.normalImport("Mixed");
		final plainCtx = new TyperContext(index, "Caller.hx", "Caller", "", [defsImport, mixedImport], "Caller", null, [
			new TyModuleDirective(defsImport, TypeImport, [for (p in index.getByModulePath("Defs")) p.getIdentity()]),
			new TyModuleDirective(mixedImport, TypeImport, [for (p in index.getByModulePath("Mixed")) p.getIdentity()])
		]);
		assertTrue(plainCtx.importedStaticField("label") != null, "plain module import should expose public module-level property");
		assertTrue(plainCtx.importedStaticField("privVar") == null, "plain module import must withhold private module-level field");
		assertTrue(plainCtx.importedStaticField("hiddenProp") == null, "plain module import must withhold private module-level property");
		assertTrue(plainCtx.importedStaticField("modProp") != null, "plain module import should expose module-level field even beside class Mixed");
		assertTrue(plainCtx.importedStaticField("CLASS_ONLY") == null, "plain module import must withhold class static field beside module fields");
		assertTrue(plainCtx.importedStaticMethod("dynAdd") != null, "plain module import should expose public dynamic module function");
		assertTrue(plainCtx.importedStaticMethod("privDyn") == null, "plain module import must withhold private dynamic module function");
		assertTrue(plainCtx.importedStaticMethod("revDyn") == null, "plain module import must withhold reversed-modifier private dynamic module function");

		final aliasImport = HxModuleDirective.aliasImport("Mixed", "M");
		final aliasCtx = new TyperContext(index, "Caller.hx", "Caller", "", [aliasImport], "Caller", null, [
			new TyModuleDirective(aliasImport, TypeImport, [for (p in index.getByModulePath("Mixed")) p.getIdentity()])
		]);
		assertTrue(aliasCtx.importedStaticField("modProp") == null, "alias module import must not expose module-level field as a bare name");
	}

	static function main():Void {
		assertParserAst();
		assertPlainImportVisibility();

		final defs = defsSource();
		final mixed = mixedSource();
		final entry = mainSource();
		final output = JsRuntimeFixture.reserveOutput();
		try {
			File.saveContent(Path.join([output, "Defs.hx"]), defs);
			File.saveContent(Path.join([output, "Mixed.hx"]), mixed);
			File.saveContent(Path.join([output, "Main.hx"]), entry);
			final upstreamJs = Path.join([output, "upstream.js"]);
			runChecked(resolveUpstreamHaxe(), ["-cp", output, "-main", "Main", "-dce", "full", "-js", upstreamJs]);
			final upstreamStdout = runChecked("node", ["--use-strict", upstreamJs]);
			final expectedLines = [
				"p1=<a!>,<a!>\n",
				"p2=<b!>\n",
				"p3=<c!>\n",
				"c=42,42\n",
				"cnt=26,26\n",
				"inl=10,20,10,20\n",
				"dyn=11,100,30\n",
				"int=[c!]|h|h2|7|8|pd|pd2|8|99\n",
				"mix=<m1>|<inf1+>|13|20|55|6\n",
				"self=<init>|next*|L:next*|L2:next*\n"
			];
			for (line in expectedLines) {
				if (upstreamStdout.indexOf(line) < 0)
					throw "upstream fixture missing expected line: " + line + "\nGOT:\n" + upstreamStdout;
			}
			final program = JsSourceProgramFixture.build({
				sources: [
					{path: "Defs.hx", source: defs},
					{path: "Mixed.hx", source: mixed},
					{path: "Main.hx", source: entry}
				],
				requiredModules: [],
				mode: "full"
			});
			JsRuntimeFixture.assertProgramRuntime(program, "Main", upstreamStdout, ["--use-strict"]);
			@:privateAccess JsRuntimeFixture.removeOutput(output);
		} catch (e:haxe.Exception) {
			@:privateAccess JsRuntimeFixture.removeOutput(output);
			throw e;
		}

		Sys.println("M14_MODULE_FIELD_PROPERTIES:PASS");
	}
}
