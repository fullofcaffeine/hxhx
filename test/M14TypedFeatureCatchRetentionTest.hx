import haxe.io.Path;
import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	Verify that `TypedFeatureMemberClosure.retain` keeps nominal catch targets and
	`TypedCatchUse` dependencies alive under `-dce std` and `-dce full` (`haxe_ocaml-qrphj`).

	Why
	- `Stage3JsPreparation` defaults omitted `-dce` to `std`.
	- Standard library functions such as `haxe.NativeStackTrace.callStack` catch `haxe.Exception`
	  without constructing or reading `haxe.Exception` anywhere else.
	- When `TypedFeatureMemberClosure.retain` did not inspect `CatchVariable` bindings or
	  `TypedCatchUse` records on `Try` statements and `SourceTry`/`ControlTry` expressions,
	  `TypedEmissionRetention` dropped the caught class and JS emission failed with
	  `JavaScript catch requires its resolved class owner`.
**/
class M14TypedFeatureCatchRetentionTest {
	static function main():Void {
		final workDir = ".tmp/m14-typed-feature-catch-retention-"
			+ Std.string(Math.floor(Sys.time() * 1000))
			+ "-"
			+ Std.string(Std.random(1000000));
		try {
			FileSystem.createDirectory(workDir);
			checkDirectRetentionAndJsEmit(workDir);
			checkStdlibNativeStackTraceDefaultDce(workDir);
			checkExplicitTypedCatchUseRetention();
		} catch (error:haxe.Exception) {
			cleanupDir(workDir);
			throw error;
		}
		cleanupDir(workDir);
		Sys.println("M14_TYPED_FEATURE_CATCH_RETENTION:PASS");
	}

	static function checkDirectRetentionAndJsEmit(workDir:String):Void {
		final srcDir = Path.join([workDir, "direct"]);
		FileSystem.createDirectory(srcDir);
		final mainSource = [
			"interface UnusedIface {}",
			"class UnusedStmtErr {",
			"\tpublic function new() {}",
			"\tpublic function unusedHelper():String return \"UNUSED_HELPER_MARKER\";",
			"}",
			"class UnusedExprErr {",
			"\tpublic function new() {}",
			"}",
			"class UnusedLocalFnErr {",
			"\tpublic function new() {}",
			"}",
			"class UnusedAliasTarget {",
			"\tpublic function new() {}",
			"}",
			"typedef AliasErr = Null<UnusedAliasTarget>;",
			"enum UnusedEnum {",
			"\tTag;",
			"}",
			"class Main {",
			"\tstatic function stmtCatch():String {",
			"\t\ttry {",
			"\t\t\treturn \"stmt-ok\";",
			"\t\t} catch (e:UnusedStmtErr) {",
			"\t\t\treturn \"stmt-err\";",
			"\t\t} catch (e:AliasErr) {",
			"\t\t\treturn \"alias-err\";",
			"\t\t} catch (e:UnusedIface) {",
			"\t\t\treturn \"iface-err\";",
			"\t\t} catch (e:UnusedEnum) {",
			"\t\t\treturn \"enum-err\";",
			"\t\t} catch (e:Int) {",
			"\t\t\treturn \"int-err\";",
			"\t\t} catch (e:Float) {",
			"\t\t\treturn \"float-err\";",
			"\t\t} catch (e:Bool) {",
			"\t\t\treturn \"bool-err\";",
			"\t\t} catch (e:String) {",
			"\t\t\treturn \"str-err\";",
			"\t\t} catch (e:Array<Dynamic>) {",
			"\t\t\treturn \"arr-err\";",
			"\t\t} catch (e:Dynamic) {",
			"\t\t\treturn \"dyn-err\";",
			"\t\t}",
			"\t}",
			"\tstatic function exprCatch():String {",
			"\t\tfinal v = try {",
			"\t\t\t\"expr-ok\";",
			"\t\t} catch (e:UnusedExprErr) {",
			"\t\t\t\"expr-err\";",
			"\t\t};",
			"\t\treturn v;",
			"\t}",
			"\tstatic function anyCatch():String {",
			"\t\ttry {",
			"\t\t\treturn \"any-ok\";",
			"\t\t} catch (e:Any) {",
			"\t\t\treturn \"any-err\";",
			"\t\t}",
			"\t}",
			"\tstatic function localFnCatch():String {",
			"\t\tfinal run = function():String {",
			"\t\t\ttry {",
			"\t\t\t\treturn \"lambda-ok\";",
			"\t\t\t} catch (e:UnusedLocalFnErr) {",
			"\t\t\t\treturn \"lambda-err\";",
			"\t\t\t}",
			"\t\t};",
			"\t\treturn run();",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tjs.Browser.console.log(stmtCatch() + \":\" + exprCatch() + \":\" + localFnCatch() + \":\" + anyCatch());",
			"\t}",
			"}"
		].join("\n") + "\n";
		File.saveContent(Path.join([srcDir, "Main.hx"]), mainSource);

		final upstreamJs = Path.join([workDir, "direct-upstream.js"]);
		runChecked(resolveUpstreamHaxe(), ["-dce", "full", "-cp", srcDir, "-main", "Main", "--js", upstreamJs]);
		final expected = runChecked("node", ["--use-strict", upstreamJs]);

		final outDir = Path.join([workDir, "direct-js"]);
		final outJs = Path.join([outDir, "out.js"]);
		compileJs([
			"--hxhx-backend",
			"js-native",
			"--hxhx-no-run",
			"--hxhx-out",
			outDir,
			"-dce",
			"full",
			"-cp",
			srcDir,
			"-main",
			"Main",
			"--js",
			outJs
		]);
		final observed = runChecked("node", ["--use-strict", outJs]);
		if (observed != expected || StringTools.trim(observed) != "stmt-ok:expr-ok:lambda-ok:any-ok")
			throw "unexpected direct JS output:\nexpected:\n" + expected + "\nactual:\n" + observed;
		final emittedJs = File.getContent(outJs);
		if (emittedJs.indexOf(".__hx_name = \"UnusedLocalFnErr\";") < 0)
			throw "local-function catch target UnusedLocalFnErr was dropped from emitted JS under -dce full";
		if (emittedJs.indexOf("UNUSED_HELPER_MARKER") >= 0)
			throw "retaining catch target UnusedStmtErr unexpectedly over-retained unusedHelper under -dce full";
	}

	static function checkStdlibNativeStackTraceDefaultDce(workDir:String):Void {
		final srcDir = Path.join([workDir, "stack"]);
		FileSystem.createDirectory(srcDir);
		// Exercises stdlib `haxe.NativeStackTrace.callStack()`, which catches `haxe.Exception`
		// with an empty catch body while nothing else in the program references `haxe.Exception`.
		final mainSource = [
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal stack = haxe.NativeStackTrace.callStack();",
			"\t\tjs.Browser.console.log(stack != null ? \"stack-ok\" : \"stack-null\");",
			"\t}",
			"}"
		].join("\n") + "\n";
		File.saveContent(Path.join([srcDir, "Main.hx"]), mainSource);

		final upstreamJs = Path.join([workDir, "stack-upstream.js"]);
		runChecked(resolveUpstreamHaxe(), ["-cp", srcDir, "-main", "Main", "--js", upstreamJs]);
		final expected = runChecked("node", ["--use-strict", upstreamJs]);

		final outDir = Path.join([workDir, "stack-js"]);
		final outJs = Path.join([outDir, "out.js"]);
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
			outJs
		]);
		final actual = runChecked("node", ["--use-strict", outJs]);
		if (actual != expected)
			throw "NativeStackTrace.callStack() JS output differs from upstream:\nexpected:\n" + expected + "\nactual:\n" + actual;
	}

	static function checkExplicitTypedCatchUseRetention():Void {
		final anySource = "abstract Any(Dynamic) from Dynamic to Dynamic {}\n";
		final exceptionSource = [
			"package haxe;",
			"class Exception {",
			"\tpublic static function caught(value:Any):Exception return new Exception();",
			"\tpublic function new() {}",
			"}"
		].join("\n") + "\n";
		final valueExceptionSource = [
			"package haxe;",
			"class ValueException extends Exception {",
			"\tpublic var value(default, null):Any;",
			"\tpublic function new(value:Any) {",
			"\t\tsuper();",
			"\t\tthis.value = value;",
			"\t}",
			"}"
		].join("\n") + "\n";
		final entrySource = [
			"package haxe;",
			"class TargetErr {",
			"\tpublic function new() {}",
			"}",
			"class LambdaTargetErr {",
			"\tpublic function new() {}",
			"}",
			"class Entry {",
			"\tstatic function main():Void {",
			"\t\ttry {",
			"\t\t} catch (e:Exception) {",
			"\t\t}",
			"\t\ttry {",
			"\t\t} catch (v:TargetErr) {",
			"\t\t}",
			"\t\tfinal f = function():Int {",
			"\t\t\ttry {",
			"\t\t\t\treturn 1;",
			"\t\t\t} catch (lv:LambdaTargetErr) {",
			"\t\t\t\treturn 2;",
			"\t\t\t}",
			"\t\t};",
			"\t\tf();",
			"\t}",
			"}"
		].join("\n") + "\n";
		final anyResolved = new ResolvedModule("Any", "Any.hx", ParserStage.parse(anySource, "Any.hx"));
		final exceptionResolved = new ResolvedModule("haxe.Exception", "haxe/Exception.hx", ParserStage.parse(exceptionSource, "haxe/Exception.hx"));
		final valueExceptionResolved = new ResolvedModule("haxe.ValueException", "haxe/ValueException.hx",
			ParserStage.parse(valueExceptionSource, "haxe/ValueException.hx"));
		final resolved = new ResolvedModule("haxe.Entry", "haxe/Entry.hx", ParserStage.parse(entrySource, "haxe/Entry.hx"));
		final defines = new haxe.ds.StringMap<String>();
		defines.set("neko", "1");
		final modules = [anyResolved, exceptionResolved, valueExceptionResolved, resolved];
		final index = TyperIndex.build(modules);
		final loader = new ModuleLoader([], defines, index);
		loader.markResolvedAlready(modules);
		final typedAny = TyperStage.typeResolvedModule(anyResolved, index, loader, false);
		final typedException = TyperStage.typeResolvedModule(exceptionResolved, index, loader, false);
		final typedValueException = TyperStage.typeResolvedModule(valueExceptionResolved, index, loader, false);
		final typed = TyperStage.typeResolvedModule(resolved, index, loader, false);
		final program = new MacroExpandedProgram([typedAny, typedException, typedValueException, typed], false);
		var entryMain:Null<TypedFunction> = null;
		for (owner in typed.getTypedClasses())
			if (owner.getSemanticInfo().getIdentity().getCanonicalName() == "haxe.Entry")
				for (fn in owner.getFunctions())
					if (fn.getDeclaration().getSignature().getName() == "main")
						entryMain = fn;
		if (entryMain == null)
			throw "missing Entry.main";
		final reachable = TypedFeatureMemberClosure.retain({
			program: program,
			classes: [],
			functions: [entryMain],
			fields: []
		});
		var sawCaught = false;
		for (fn in reachable.functions)
			if (fn.getDeclaration().getOwner().getCanonicalName() == "haxe.Exception"
				&& fn.getDeclaration().getSignature().getName() == "caught")
				sawCaught = true;
		if (!sawCaught)
			throw "TypedFeatureMemberClosure.retain dropped TypedCatchUse conversion haxe.Exception.caught";
		var sawPayload = false;
		for (field in reachable.fields)
			if (field.getOwner().getCanonicalName() == "haxe.ValueException" && field.getName() == "value")
				sawPayload = true;
		if (!sawPayload)
			throw "TypedFeatureMemberClosure.retain dropped TypedCatchUse payload haxe.ValueException.value";
		var sawTarget = false;
		var sawLambdaTarget = false;
		for (owner in reachable.classes) {
			final name = owner.getSemanticInfo().getIdentity().getCanonicalName();
			if (name == "haxe.Entry.TargetErr")
				sawTarget = true;
			if (name == "haxe.Entry.LambdaTargetErr")
				sawLambdaTarget = true;
		}
		if (!sawTarget)
			throw "TypedFeatureMemberClosure.retain dropped TypedCatchUse target haxe.Entry.TargetErr";
		if (!sawLambdaTarget)
			throw "TypedFeatureMemberClosure.retain dropped local-function Lambda catch target haxe.Entry.LambdaTargetErr";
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
