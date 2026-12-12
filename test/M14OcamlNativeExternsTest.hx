import backend.ocaml.Stage3OcamlExternBindings;
import backend.ocaml.Stage3OcamlLocalNames;
import sys.io.File;
import sys.FileSystem;

/** Real host functions, immutable metadata, exact ownership, and pre-output rejection share one contract. */
class M14OcamlNativeExternsTest {
	static function require(value:Bool, message:String):Void {
		if (!value)
			throw message;
	}

	static function reject(action:Void->Void, diagnostic:String):Void {
		try {
			action();
		} catch (error:haxe.Exception) {
			require(error.message.indexOf(diagnostic) >= 0, "unexpected native binding rejection: " + error.message);
			return;
		}
		throw "missing native binding rejection: " + diagnostic;
	}

	static function typed(source:String):TypedModule
		return M14Stage3RuntimeFixture.typeMain({source: source, path: "Main.hx", root: "."});

	static function host(module:TypedModule):TypedClass
		return module.getTypedClasses().filter(owner -> owner.getSemanticInfo().getShortName() == "Host")[0];

	static function mainFunction(module:TypedModule):TypedBackendFunctionProjection
		return module.getBackendProjection().getClasses().filter(owner -> owner.requireSemanticFacts().getDeclaredName() == "Main")[0].getFunctions()[0];

	static function programSource(moduleName:String, memberName:String):String
		return '@:native("'
			+ moduleName
			+ '") extern class Host { @:native("'
			+ memberName
			+ '") public static function count(value:String):Int; } class Main { static function main():Void { Sys.println(Host.count("abc")); } }';

	/** Local typing needs no program index until an extern declaration requests a host binding. */
	static function localTyping():Void {
		final ordinary = TyperStage.typeModule(ParserStage.parse("class Main { static function main():Void { Sys.println(7); } }", "Main.hx"));
		final owner = ordinary.getBackendProjection().getClasses()[0];
		require(!owner.hasSemanticFacts(), "local typing fixture unexpectedly acquired a program index");
		require(!new Stage3OcamlExternBindings([ordinary]).ownsClass(owner), "ordinary class entered native extern admission");
		final executable = EmitterStage.emitToDir(MacroStage.expandProgram([ordinary], []), ".tmp/ocaml_native_extern_local_typing");
		M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: "7\n"});
		final unindexed = TyperStage.typeModule(ParserStage.parse(programSource("HxString", "length"), "Main.hx"));
		reject(() -> new Stage3OcamlExternBindings([unindexed]), "has no exact semantic facts for Host");
		Sys.println("OCAML_NATIVE_EXTERN_LOCAL_TYPING:PASS");
	}

	/** Metadata is frozen at indexing, while a new source version changes the derived semantic identity. */
	static function ownership():Void {
		final source = programSource("HxString", "length");
		final first = typed(source);
		final second = typed(source);
		final plan = new Stage3OcamlExternBindings([first]);
		final declaration = host(first).getSemanticInfo().getDeclarations()[0];
		require(plan.reference(declaration) == "(HxString.length : string -> int)", "host binding did not select its declaration metadata");
		reject(() -> plan.reference(host(second).getSemanticInfo().getDeclarations()[0]), "exact declaration");
		final fn = mainFunction(first);
		var call:Null<HxExpr> = null;
		TypedBackendSourceWalk.functionDeclaration(fn.getDeclaration(), expression -> {
			final decoded = TypedExactStaticCallSource.decode(expression);
			if (decoded != null && decoded.method == "count")
				call = expression;
		}, _ -> {});
		require(call != null, "fixture lost the exact native call");
		final names = new Stage3OcamlLocalNames(fn.getLocalCatalog(), false, value -> value);
		reject(() -> plan.renderCall(call, mainFunction(second), null, _ -> "unused", names), "foreign function projection");
		final copied:HxExpr = switch call {
			case ECall(callee, arguments): ECall(callee, arguments.copy());
			case _: throw "native fixture requires a call marker";
		};
		reject(() -> plan.renderCall(copied, fn, null, _ -> "unused", names), "exact typed call");
		final facts = new TypedBackendClassSemanticFacts(host(first).getSemanticInfo(), null, []);
		final original = facts.getCanonicalIdentity();
		final originalRevision = CompilerTypedModuleRevision.fromTypedModule(first).getCanonicalIdentity();
		for (revision in [
			typed(programSource("Stdlib.String", "length")),
			typed(programSource("HxString", "charAt"))
		]) {
			require(new TypedBackendClassSemanticFacts(host(revision).getSemanticInfo(), null, []).getCanonicalIdentity() != original,
				"native metadata change reused the old semantic facts");
			require(CompilerTypedModuleRevision.fromTypedModule(revision).getCanonicalIdentity() != originalRevision,
				"native metadata change reused the old program revision");
		}
		HxClassDecl.getMetadata(host(first).getSourceDeclaration()).push('@:native("Mutated")');
		HxFunctionDecl.getMetadata(declaration.getSourceDeclaration()).push('@:native("mutated")');
		declaration.getMetadata().push('@:native("also_mutated")');
		require(plan.reference(declaration) == "(HxString.length : string -> int)" && facts.getCanonicalIdentity() == original,
			"source metadata mutation changed an indexed native name");
		switch call {
			case ECall(_, arguments):
				arguments[arguments.length - 1] = EString("mutated");
			case _:
		}
		reject(() -> plan.renderCall(call, fn, null, _ -> "unused", names), "mutated");
		Sys.println("OCAML_NATIVE_EXTERN_OWNERSHIP:PASS");
	}

	/** Unsafe target text and unsupported representations fail before replacing the last output. */
	static function admission():Void {
		final root = ".tmp/ocaml_native_extern_rejection";
		FileSystem.createDirectory(root);
		File.saveContent(root + "/Main.ml", "previous native output\n");
		final entries = FileSystem.readDirectory(root).length;
		for (entry in [
			{source: programSource("HxString; bad", "length"), diagnostic: "literal module path"},
			{source: programSource("HxString", "length; bad"), diagnostic: "literal value name"},
			{source: programSource("HxString", "match"), diagnostic: "literal value name"},
			{
				source: 'class Box { public function new() {} } @:native("HxString") extern class Host { public static function count(value:Box):Int; } class Main { static function main():Void { Host.count(new Box()); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: '@:native("HxThread") extern class Host { public static function thread_create(cb:(?x:Int)->Void):Int; } class Main { static function main():Void { Host.thread_create(function(?x:Int) {}); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: '@:native("HxThread") extern class Host { public static function thread_create(cb:(...x:Int)->Void):Int; } class Main { static function main():Void { Host.thread_create(function(...x:Int) {}); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: 'typedef Rec = () -> Rec; @:native("Stdlib.Fun") extern class Host { @:native("id") public static function loop(cb:Rec):Int; } class Main { static function main():Void { var r:Rec = null; Host.loop(r); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: 'typedef RecArr = Array<RecArr>; @:native("Stdlib.Fun") extern class Host { @:native("id") public static function loop(items:RecArr):Int; } class Main { static function main():Void { var a:RecArr = []; Host.loop(a); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: 'class Box { public function new() {} } @:native("Stdlib.Fun") extern class Host { @:native("ignore") public static function run(cb:(Dynamic)->Void):Void; } class Main { static function main():Void { final cb:(Box)->Void = _ -> {}; Host.run(cb); } }',
				diagnostic: "unsupported OCaml value"
			},
			{
				source: '@:native("HxString") extern class Host { public static function count(?value:String):Int; } class Main { static function main():Void { Host.count("abc"); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: '@:native("HxString") extern class Host { public static function count(?value:Dynamic):Int; } class Main { static function main():Void { Host.count("abc"); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: '@:native("HxString") extern class Host { public static function count(value:Null<Dynamic>):Int; } class Main { static function main():Void { Host.count("abc"); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: '@:native("Stdlib.Fun") extern class Host { @:native("id") public static function value(value:Null<Float>):Float; } class Main { static function main():Void { Host.value(1.25); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: '@:native("Stdlib.Fun") extern class Host { @:native("id") public static function value(?value:Float):Float; } class Main { static function main():Void { Host.value(1.25); } }',
				diagnostic: "fixed native argument"
			},
			{
				source: '@:native("HxThread") extern class Host { public static function thread_read_message(block:Bool):Dynamic; } class Main { static function main():Void { var flag:Null<Bool> = true; Host.thread_read_message(flag); } }',
				diagnostic: "exact native argument carrier"
			},
			{
				source: '@:native("HxThread") extern class Host { public static function thread_create(job:()->Void):Int; } class Main { static function main():Void { var job:Null<()->Void> = null; Host.thread_create(job); } }',
				diagnostic: "exact native argument carrier"
			}
		]) {
			reject(() -> new backend.ocaml.OcamlTargetCore().emit(MacroStage.expandProgram([typed(entry.source)], []),
				new backend.BackendContext(root, null, "Main", false, HxDefineMap.fromRawDefines(["ocaml_profile=portable"]))),
				entry.diagnostic);
			require(File.getContent(root + "/Main.ml") == "previous native output\n" && FileSystem.readDirectory(root).length == entries,
				"rejected native binding changed output");
		}
		Sys.println("OCAML_NATIVE_EXTERN_ADMISSION:PASS");
	}

	/** Verify Dynamic, fixed function callback, and Null<Float>->Float extern ABIs at compile and native runtime. */
	static function extendedAbiRuntime():Void {
		final source = [
			'@:native("HxDynamic")',
			'extern class HostDyn {',
			'\tpublic static function toStdString(value:Dynamic):String;',
			'}',
			'@:native("Stdlib.Fun")',
			'extern class HostFun {',
			'\t@:native("id") public static function idStr(value:String):String;',
			'\t@:native("id") public static function nest(cb:(Int -> Int) -> Int):(Int -> Int) -> Int;',
			'\t@:native("const") public static function keepFirst(first:Int, cb:() -> Void):Int;',
			'}',
			'@:native("HxThread")',
			'extern class HostThread {',
			'\tpublic static function lock_create():Int;',
			'\tpublic static function lock_wait(handle:Int):Bool;',
			'\tpublic static function lock_wait_timeout(handle:Int, timeout:Float):Bool;',
			'\tpublic static function lock_release(handle:Int):Void;',
			'\tpublic static function deque_create():Int;',
			'\tpublic static function deque_add(handle:Int, value:Dynamic):Void;',
			'\tpublic static function deque_pop(handle:Int, block:Bool):Dynamic;',
			'\tpublic static function thread_create(job:() -> Void):Int;',
			'\tpublic static function thread_read_message(block:Bool):Dynamic;',
			'}',
			'class Box {',
			'\tfinal id:Int;',
			'\tpublic function new(id:Int) { this.id = id; }',
			'\tpublic function toString():String return "Box(" + id + ")";',
			'}',
			'class Holder<T> {',
			'\tfinal handle:Int;',
			'\tpublic function new() { handle = HostThread.deque_create(); }',
			'\tpublic function put(v:T):Void { HostThread.deque_add(handle, v); }',
			'\tpublic function take():Null<T> { return cast HostThread.deque_pop(handle, false); }',
			'}',
			'class Main {',
			'\tstatic var log:Array<String> = [];',
			'\tstatic function stepInt(tag:String, value:Int):Int { log.push(tag); return value; }',
			'\tstatic function stepNullableBool(tag:String, value:Null<Bool>):Null<Bool> { log.push(tag); return value; }',
			'\tstatic function stepFn(tag:String, value:() -> Int):() -> Int { log.push(tag); return value; }',
			'\tstatic function main():Void {',
			'\t\tSys.println(HostDyn.toStdString(true));',
			'\t\tSys.println(HostDyn.toStdString(false));',
			'\t\tSys.println(HostDyn.toStdString(null));',
			'\t\tSys.println(HostDyn.toStdString(42));',
			'\t\tSys.println(HostDyn.toStdString(1.5));',
			'\t\tSys.println(HostDyn.toStdString("hi"));',
			'\t\tSys.println(HostDyn.toStdString(new Box(7)));',
			'\t\tvar nb:Null<Bool> = null;',
			'\t\tSys.println(HostDyn.toStdString(nb));',
			'\t\tnb = true;',
			'\t\tSys.println(HostDyn.toStdString(nb));',
			'\t\tnb = false;',
			'\t\tSys.println(HostDyn.toStdString(nb));',
			'\t\tfinal holder = new Holder<String>();',
			'\t\tholder.put("generic-ok");',
			'\t\tSys.println(holder.take());',
			'\t\tSys.println(holder.take() == null);',
			'\t\tfinal lock = HostThread.lock_create();',
			'\t\tvar maybeTimeout:Null<Float> = 0.01;',
			'\t\tSys.println(HostThread.lock_wait_timeout(lock, maybeTimeout));',
			'\t\tSys.println(HostThread.lock_wait_timeout(lock, 0));',
			'\t\tvar dynTimeout:Dynamic = 0.01;',
			'\t\tSys.println(HostThread.lock_wait_timeout(lock, dynTimeout));',
			'\t\tvar emptyTimeout:Null<Float> = null;',
			'\t\ttry { HostThread.lock_wait_timeout(lock, emptyTimeout); Sys.println("missed"); } catch (e:String) { Sys.println(e); }',
			'\t\ttry { HostThread.lock_wait_timeout(lock, null); Sys.println("missed2"); } catch (e:String) { Sys.println(e); }',
			'\t\t// Non-ENull expressions typed as NullLiteral must keep their side effects.',
			'\t\tSys.println(HostDyn.toStdString({ log.push("dyn-null"); null; }));',
			'\t\tSys.println(HostFun.idStr({ log.push("str-null"); null; }) == null);',
			'\t\ttry { HostThread.lock_wait_timeout(lock, { log.push("float-null"); null; }); Sys.println("missed3"); } catch (e:String) { Sys.println(e); }',
			'\t\ttry { HostThread.lock_wait({ log.push("int-null"); null; }); Sys.println("missed4"); } catch (e:String) { Sys.println(e); }',
			'\t\ttry { HostThread.thread_read_message({ log.push("bool-null"); null; }); Sys.println("missed5"); } catch (e:String) { Sys.println(e); }',
			'\t\t// Left-to-right evaluation order with Null<Bool>->Dynamic and callback adaptation.',
			'\t\tfinal dq = HostThread.deque_create();',
			'\t\tHostThread.deque_add(stepInt("nb-arg0", dq), stepNullableBool("nb-arg1", true));',
			'\t\tSys.println(HostDyn.toStdString(HostThread.deque_pop(dq, false)));',
			'\t\tfinal kept = HostFun.keepFirst(stepInt("cb-arg0", 11), stepFn("cb-arg1", () -> 99));',
			'\t\tSys.println(kept);',
			'\t\tfinal nested = HostFun.nest(fn -> fn(6) + 1);',
			'\t\tSys.println(nested(x -> x * 2));',
			'\t\tSys.println(log.join(","));',
			'\t\tfinal done = HostThread.lock_create();',
			'\t\tfinal tid = HostThread.thread_create(() -> { HostThread.lock_release(done); });',
			'\t\tSys.println(tid > 0);',
			'\t\tSys.println(HostThread.lock_wait(done));',
			'\t\tfinal done2 = HostThread.lock_create();',
			'\t\tfinal returnsInt:() -> Int = () -> { HostThread.lock_release(done2); return 99; };',
			'\t\tfinal tid2 = HostThread.thread_create(returnsInt);',
			'\t\tSys.println(tid2 > 0);',
			'\t\tSys.println(HostThread.lock_wait(done2));',
			'\t}',
			'}'
		].join("\n") + "\n";

		final module = typed(source);
		final plan = new Stage3OcamlExternBindings([module]);
		final threadClass = module.getTypedClasses().filter(owner -> owner.getSemanticInfo().getShortName() == "HostThread")[0];
		final funClass = module.getTypedClasses().filter(owner -> owner.getSemanticInfo().getShortName() == "HostFun")[0];
		var checkedCreate = false;
		var checkedAdd = false;
		var checkedPop = false;
		var checkedNest = false;
		for (decl in threadClass.getSemanticInfo().getDeclarations()) {
			final name = decl.getSignature().getName();
			if (name == "thread_create") {
				require(plan.reference(decl) == "(HxThread.thread_create : (unit -> unit) -> int)", "unexpected thread_create ABI: " + plan.reference(decl));
				checkedCreate = true;
			} else if (name == "deque_add") {
				require(plan.reference(decl) == "(HxThread.deque_add : int -> Obj.t -> unit)", "unexpected deque_add ABI: " + plan.reference(decl));
				checkedAdd = true;
			} else if (name == "deque_pop") {
				require(plan.reference(decl) == "(HxThread.deque_pop : int -> bool -> Obj.t)", "unexpected deque_pop ABI: " + plan.reference(decl));
				checkedPop = true;
			}
		}
		for (decl in funClass.getSemanticInfo().getDeclarations()) {
			if (decl.getSignature().getName() == "nest") {
				require(plan.reference(decl) == "(Stdlib.Fun.id : ((int -> int) -> int) -> ((int -> int) -> int))",
					"unexpected nested callback ABI: " + plan.reference(decl));
				checkedNest = true;
			}
		}
		require(checkedCreate && checkedAdd && checkedPop && checkedNest, "extended ABI test missed expected HostThread/HostFun declarations");

		final output = ".tmp/ocaml_native_extern_extended_abi";
		final result = new backend.ocaml.OcamlTargetCore().emit(MacroStage.expandProgram([module], []),
			new backend.BackendContext(output, null, "Main", true, HxDefineMap.fromRawDefines(["ocaml_profile=portable"])));
		require(result.builtExecutable, "extended native ABI fixture was not built");
		final expected = [
			"true",
			"false",
			"null",
			"42",
			"1.5",
			"hi",
			"Box(7)",
			"null",
			"true",
			"false",
			"generic-ok",
			"true",
			"false",
			"false",
			"false",
			"Null Access",
			"Null Access",
			"null",
			"true",
			"Null Access",
			"Null Access",
			"Null Access",
			"true",
			"11",
			"13",
			"dyn-null,str-null,float-null,int-null,bool-null,nb-arg0,nb-arg1,cb-arg0,cb-arg1",
			"true",
			"true",
			"true",
			"true"
		].join("\n") + "\n";
		M14Stage3RuntimeFixture.observe({command: result.entryPath, arguments: [], expected: expected});
		Sys.println("OCAML_NATIVE_EXTERN_EXTENDED_ABI:PASS");
	}

	static function main():Void {
		localTyping();
		ownership();
		admission();
		extendedAbiRuntime();
		final root = "test/fixtures/ocaml_native_externs";
		final expected = File.getContent(root + "/expected.stdout");
		M14Stage3RuntimeFixture.observe({command: "node_modules/.bin/haxe", arguments: ["-cp", root, "--run", "Oracle"], expected: expected});
		final module = M14Stage3RuntimeFixture.typeMain({source: File.getContent(root + "/Main.hx"), path: root + "/Main.hx", root: root});
		final output = ".tmp/ocaml_native_externs";
		final result = new backend.ocaml.OcamlTargetCore().emit(MacroStage.expandProgram([module], []),
			new backend.BackendContext(output, null, "Main", true, HxDefineMap.fromRawDefines(["ocaml_profile=portable"])));
		require(result.builtExecutable, "native binding fixture was not built");
		M14Stage3RuntimeFixture.observe({command: result.entryPath, arguments: [], expected: expected});
		for (name in ["Main_HostString.ml", "Main_HostSys.ml", "Main_Nested.ml", "Main_HostStack.ml"])
			require(!FileSystem.exists(output + "/" + name), "native extern emitted a placeholder module: " + name);
		// This real export takes an extra unit argument. A wrong Haxe declaration
		// must be caught by the native checker before an erased println can hide it.
		final mismatch = ".tmp/ocaml_native_extern_abi";
		new backend.ocaml.OcamlTargetCore().emit(MacroStage.expandProgram([typed(programSource("HxString", "toUpperCase"))], []),
			new backend.BackendContext(mismatch, null, "Main", false, HxDefineMap.fromRawDefines(["ocaml_profile=portable"])));
		final timeout = Sys.systemName() == "Mac" ? "gtimeout" : "timeout";
		final check = new sys.io.Process(timeout, [
			"30",
			"ocamlc",
			"-I",
			output + "/runtime",
			"-I",
			output,
			"-c",
			mismatch + "/Main.ml"
		]);
		final stdout = check.stdout.readAll().toString();
		final stderr = check.stderr.readAll().toString();
		final code = check.exitCode();
		check.close();
		require(code != 0 && stdout == "" && stderr.indexOf("unit -> string") >= 0 && stderr.indexOf("int") >= 0,
			"native checker did not reject the false host signature: " + stderr);
		Sys.println("OCAML_NATIVE_EXTERN_RUNTIME:PASS");
	}
}
