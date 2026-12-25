import backend.BackendContext;
import backend.BackendResource;
import backend.js.JsBackend;
import haxe.io.Bytes;
import sys.FileSystem;
import sys.io.File;

/**
	Verify Node.js runtime parity against upstream Haxe 4.3.7 (`haxe -js`) for:
	1. `--resource` / `haxe.Resource` (`listNames`, `getString`, `getBytes`, missing keys,
	   text, UTF-8, binary/non-UTF8 bytes, NUL bytes, empty payload, special names, empty set).
	2. Interface reflection metadata (`__interfaces__`, `__isInterface__`, no `__hx_interfaces`)
	   across `js.Boot.__implements`, `js.Boot.__interfLoop`, `js.Boot.__downcastCheck`,
	   `Std.isOfType`, `Std.downcast`, and `is` over direct, inherited, and extended chains.
	3. `haxe.Exception`, `haxe.ValueException`, `haxe.exceptions.*`, and custom exception
	   subclasses (`.message`, `.previous`, `.native`, `.toString()`).
 */
class M14JsResourcesAndRuntimeParityTest {
	static function upstreamHaxeCommand():String {
		final envCompiler = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		if (envCompiler != null && envCompiler.length > 0)
			return envCompiler;
		if (FileSystem.exists("node_modules/.bin/haxe"))
			return "node_modules/.bin/haxe";
		return "haxe";
	}

	static function runOrThrow(command:String, arguments:Array<String>, label:String):String {
		final observed = ObservedProcess.run(command, arguments, 60);
		if (!observed.succeeded())
			throw label + " failed (" + observed.status() + "):\n" + observed.stdout + observed.stderr;
		return observed.stdout;
	}

	static function removeTree(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				removeTree(path + "/" + entry);
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function runUpstreamParity(source:String, resourceFiles:Array<{file:String, name:String, bytes:Bytes}>, label:String):String {
		final outputDir = JsRuntimeFixture.reserveOutput();
		File.saveContent(outputDir + "/Main.hx", source);
		final resourceArgs = new Array<String>();
		for (res in resourceFiles) {
			final filePath = outputDir + "/" + res.file;
			File.saveBytes(filePath, res.bytes);
			resourceArgs.push("--resource");
			resourceArgs.push(filePath + "@" + res.name);
		}
		final upstreamJs = outputDir + "/upstream.js";
		final args = ["-cp", outputDir, "-main", "Main"].concat(resourceArgs).concat(["-js", upstreamJs]);
		runOrThrow(upstreamHaxeCommand(), args, label + " upstream haxe -js");
		final stdout = runOrThrow("node", [upstreamJs], label + " upstream node runtime");
		removeTree(outputDir);
		return stdout;
	}

	static function emitAndRunCandidate(program:MacroExpandedProgram, resources:Array<BackendResource>, label:String, ?inspectJs:String->Void):String {
		final outputDir = JsRuntimeFixture.reserveOutput();
		final candidateJs = outputDir + "/candidate.js";
		final context = new BackendContext(outputDir, candidateJs, "Main", false, HxDefineMap.fromRawDefines(["js=1", "js-es=5"]), resources);
		new JsBackend().emit(program, context);
		final jsContent = File.getContent(candidateJs);
		if (inspectJs != null)
			inspectJs(jsContent);
		final stdout = runOrThrow("node", [candidateJs], label + " candidate node runtime");
		removeTree(outputDir);
		return stdout;
	}

	static function combinedParityFixtureSource():String {
		return [
			'import haxe.Resource;',
			'interface IBase {}',
			'interface ISub extends IBase {}',
			'interface IOther {}',
			'class BaseImpl implements ISub {',
			'	public function new() {}',
			'}',
			'class ChildImpl extends BaseImpl implements IOther {',
			'	public function new() {',
			'		super();',
			'	}',
			'}',
			'class Plain {',
			'	public function new() {}',
			'}',
			'class CustomException extends haxe.Exception {',
			'	public final code:Int;',
			'	public function new(code:Int, msg:String, ?prev:haxe.Exception) {',
			'		super(msg, prev);',
			'		this.code = code;',
			'	}',
			'}',
			'class Main {',
			'	static function asObj(v:{}):{} return v;',
			'	static function checkDyn<S:{}>(v:Dynamic, c:Class<S>):String {',
			'		return Std.isOfType(v, c) + "/" + (Std.downcast(asObj(v), c) != null);',
			'	}',
			'	static function main():Void {',
			'		// 1. Resources',
			'		final names = Resource.listNames();',
			'		names.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));',
			'		js.Syntax.code("console.log({0})", "res.names:" + names.join("|"));',
			'		js.Syntax.code("console.log({0})", "res.text:" + Resource.getString("text"));',
			'		js.Syntax.code("console.log({0})", "res.utf8:" + Resource.getString("utf8"));',
			'		final emptyBytes = Resource.getBytes("empty");',
			'		js.Syntax.code("console.log({0})", "res.empty:" + Resource.getString("empty") + ":" + (emptyBytes == null ? -1 : emptyBytes.length));',
			'		final binBytes = Resource.getBytes("bin");',
			'		js.Syntax.code("console.log({0})", "res.bin:" + (binBytes == null ? "null" : binBytes.toHex()));',
			'		final nulBytes = Resource.getBytes("nul");',
			'		js.Syntax.code("console.log({0})", "res.nul:" + (nulBytes == null ? "null" : nulBytes.toHex()));',
			'		final oneBytes = Resource.getBytes("one");',
			'		js.Syntax.code("console.log({0})", "res.one:" + (oneBytes == null ? "null" : oneBytes.toHex()));',
			'		final twoBytes = Resource.getBytes("two");',
			'		js.Syntax.code("console.log({0})", "res.two:" + (twoBytes == null ? "null" : twoBytes.toHex()));',
			'		js.Syntax.code("console.log({0})", "res.special:" + Resource.getString("a/b\\"c\\\\d"));',
			'		js.Syntax.code("console.log({0})", "res.unicode:" + Resource.getString("dir/café/日本語"));',
			'		var emojiValue:Null<String> = null;',
			'		for (n in names) if (StringTools.startsWith(n, "dir/") && StringTools.endsWith(n, "/v")) emojiValue = Resource.getString(n);',
			'		js.Syntax.code("console.log({0})", "res.emoji:" + emojiValue);',
			'		js.Syntax.code("console.log({0})", "res.missing:" + (Resource.getString("missing") == null) + "," + (Resource.getBytes("missing") == null));',
			'',
			'		// 2. Interfaces metadata & runtime checks',
			'		final base = new BaseImpl();',
			'		final child = new ChildImpl();',
			'		final plain = new Plain();',
			'		final cIBase:Class<IBase> = IBase;',
			'		final cISub:Class<ISub> = ISub;',
			'		final cIOther:Class<IOther> = IOther;',
			'		final cBase:Class<BaseImpl> = BaseImpl;',
			'		js.Syntax.code("console.log({0})", "iface.isIface:" + (untyped IBase.__isInterface__ == true) + "," + (untyped ISub.__isInterface__ == true) + "," + (untyped BaseImpl.__isInterface__ == true) + "," + (untyped Plain.__isInterface__ == true));',
			'		js.Syntax.code("console.log({0})", "iface.isOp:" + (base is IBase) + "," + (base is ISub) + "," + (base is IOther) + "," + (child is IBase) + "," + (child is ISub) + "," + (child is IOther) + "," + (plain is IBase) + "," + (null is IBase));',
			'		js.Syntax.code("console.log({0})", "iface.isOfTypeStatic:" + Std.isOfType(base, IBase) + "," + Std.isOfType(base, ISub) + "," + Std.isOfType(base, IOther) + "," + Std.isOfType(child, IBase) + "," + Std.isOfType(child, ISub) + "," + Std.isOfType(child, IOther) + "," + Std.isOfType(plain, IBase) + "," + Std.isOfType(null, IBase));',
			'		js.Syntax.code("console.log({0})", "iface.downcastStatic:" + (Std.downcast(asObj(base), IBase) != null) + "," + (Std.downcast(asObj(base), ISub) != null) + "," + (Std.downcast(asObj(base), IOther) != null) + "," + (Std.downcast(asObj(child), IBase) != null) + "," + (Std.downcast(asObj(child), IOther) != null) + "," + (Std.downcast(asObj(plain), IBase) != null));',
			'		js.Syntax.code("console.log({0})", "iface.dyn:" + checkDyn(base, cIBase) + "," + checkDyn(base, cISub) + "," + checkDyn(base, cIOther) + "," + checkDyn(child, cIBase) + "," + checkDyn(child, cISub) + "," + checkDyn(child, cIOther) + "," + checkDyn(child, cBase) + "," + checkDyn(plain, cIBase) + "," + checkDyn(IBase, cIBase) + "," + checkDyn("hi", cIBase) + "," + checkDyn(null, cIBase));',
			'		@:privateAccess js.Syntax.code("console.log({0})", "iface.bootImpl:" + js.Boot.__implements(base, IBase) + "," + js.Boot.__implements(base, ISub) + "," + js.Boot.__implements(base, IOther) + "," + js.Boot.__implements(child, IBase) + "," + js.Boot.__implements(child, IOther) + "," + js.Boot.__implements(plain, IBase));',
			'		@:privateAccess js.Syntax.code("console.log({0})", "iface.interfLoop:" + js.Boot.__interfLoop(ISub, IBase) + "," + js.Boot.__interfLoop(ISub, ISub) + "," + js.Boot.__interfLoop(ISub, IOther) + "," + js.Boot.__interfLoop(IBase, IOther) + "," + js.Boot.__interfLoop(ChildImpl, IBase));',
			'',
			'		// 3. Exceptions',
			'		final e1 = new haxe.Exception("boom");',
			'		final e2 = new haxe.Exception("outer", e1);',
			'		final nativeSentinel = {tag: "native-sentinel"};',
			'		final e3 = new haxe.Exception("wrapped", e1, nativeSentinel);',
			'		final ve = new haxe.ValueException(42, e1);',
			'		final ce = new CustomException(404, "not found", e2);',
			'		final pe = new haxe.exceptions.PosException("posmsg", e1);',
			'		final ae = new haxe.exceptions.ArgumentException("argX", "bad arg", e1);',
			'		final aeDefault = new haxe.exceptions.ArgumentException("argY");',
			'		final ne = new haxe.exceptions.NotImplementedException("todo", e1);',
			'		final neDefault = new haxe.exceptions.NotImplementedException();',
			'		js.Syntax.code("console.log({0})", "exc1:" + e1.message + "|" + (e1.previous == null) + "|" + (e1.native == e1) + "|" + e1.toString());',
			'		js.Syntax.code("console.log({0})", "exc2:" + e2.message + "|" + (e2.previous == e1) + "|" + (e2.previous != null ? e2.previous.message : "none"));',
			'		js.Syntax.code("console.log({0})", "exc3:" + e3.message + "|" + (e3.previous == e1) + "|" + (e3.native == nativeSentinel) + "|" + (e3.native == e3));',
			'		js.Syntax.code("console.log({0})", "val:" + ve.message + "|" + ve.value + "|" + (ve.previous == e1));',
			'		js.Syntax.code("console.log({0})", "custom:" + ce.code + "|" + ce.message + "|" + (ce.previous == e2) + "|" + Std.isOfType(ce, haxe.Exception) + "|" + Std.isOfType(ce, CustomException));',
			'		js.Syntax.code("console.log({0})", "pos:" + pe.message + "|" + (pe.previous == e1) + "|" + (pe.posInfos != null) + "|" + (pe.toString().indexOf("posmsg in ") == 0));',
			'		js.Syntax.code("console.log({0})", "arg:" + ae.argument + "|" + ae.message + "|" + (ae.previous == e1) + "|" + aeDefault.argument + "|" + aeDefault.message);',
			'		js.Syntax.code("console.log({0})", "notimpl:" + ne.message + "|" + (ne.previous == e1) + "|" + neDefault.message);',
			'		var caughtMsg = "none";',
			'		try {',
			'			throw ce;',
			'		} catch (caught:haxe.Exception) {',
			'			caughtMsg = caught.message + "|" + (caught == ce);',
			'		}',
			'		js.Syntax.code("console.log({0})", "caught:" + caughtMsg);',
			'		js.Syntax.code("console.log({0})", "exc.hasStack:" + js.Syntax.code("({0}.stack != null)", e2));',
			'	}',
			'}'
		].join("\n") + "\n";
	}

	static function main():Void {
		final source = combinedParityFixtureSource();

		final binary = Bytes.alloc(8);
		binary.set(0, 0x00);
		binary.set(1, 0x01);
		binary.set(2, 0x7f);
		binary.set(3, 0x80);
		binary.set(4, 0xff);
		binary.set(5, 0xfe);
		binary.set(6, 0x41);
		binary.set(7, 0x0a);

		final withNul = Bytes.alloc(3);
		withNul.set(0, 0x41);
		withNul.set(1, 0x00);
		withNul.set(2, 0x42);

		final oneByte = Bytes.alloc(1);
		oneByte.set(0, 0x41);

		final twoBytes = Bytes.alloc(2);
		twoBytes.set(0, 0x41);
		twoBytes.set(1, 0x42);

		final resourceFiles = [
			{file: "text.txt", name: "text", bytes: Bytes.ofString('hello "world"\nline2\\slash')},
			{file: "utf8.txt", name: "utf8", bytes: Bytes.ofString("café 日本語 🚀")},
			{file: "empty.dat", name: "empty", bytes: Bytes.alloc(0)},
			{file: "bin.dat", name: "bin", bytes: binary},
			{file: "nul.dat", name: "nul", bytes: withNul},
			{file: "one.dat", name: "one", bytes: oneByte},
			{file: "two.dat", name: "two", bytes: twoBytes},
			{file: "special.txt", name: 'a/b"c\\d', bytes: Bytes.ofString("special-ok")},
			{file: "unicode.txt", name: "dir/café/日本語", bytes: Bytes.ofString("unicode-ok")},
			{file: "emoji.txt", name: "dir/🚀/v", bytes: Bytes.ofString("rocket-ok")}
		];
		final backendResources:Array<BackendResource> = [for (res in resourceFiles) {name: res.name, data: res.bytes}];

		final upstreamWithRes = runUpstreamParity(source, resourceFiles, "JS_RESOURCES_RUNTIME_WITH_RES");
		final upstreamEmptyRes = runUpstreamParity(source, [], "JS_RESOURCES_RUNTIME_EMPTY_RES");

		final loaded = JsSourceProgramFixture.load({
			sources: [{path: "Main.hx", source: source}],
			requiredModules: [
				"haxe.Resource",
				"haxe.crypto.Base64",
				"haxe.io.Bytes",
				"js.Boot",
				"haxe.Exception",
				"haxe.ValueException",
				"haxe.exceptions.PosException",
				"haxe.exceptions.ArgumentException",
				"haxe.exceptions.NotImplementedException"
			]
		});
		final retained = JsSourceProgramFixture.retain(loaded, "std");

		final candidateWithRes = emitAndRunCandidate(retained, backendResources, "JS_RESOURCES_RUNTIME_WITH_RES", function(js:String):Void {
			if (js.indexOf(".__hx_interfaces") >= 0)
				throw "emitted JS still contains retired .__hx_interfaces property";
			if (js.indexOf(".__interfaces__") < 0)
				throw "emitted JS is missing .__interfaces__ metadata";
			if (js.indexOf(".__isInterface__ = true") < 0)
				throw "emitted JS is missing .__isInterface__ = true metadata";
		});
		if (candidateWithRes != upstreamWithRes)
			throw "JS_RESOURCES_RUNTIME_WITH_RES differs from upstream:\n--- upstream ---\n"
				+ upstreamWithRes
				+ "--- candidate ---\n"
				+ candidateWithRes;
		Sys.println("JS_RESOURCES_RUNTIME_WITH_RES:PASS");

		final candidateEmptyRes = emitAndRunCandidate(retained, [], "JS_RESOURCES_RUNTIME_EMPTY_RES");
		if (candidateEmptyRes != upstreamEmptyRes)
			throw "JS_RESOURCES_RUNTIME_EMPTY_RES differs from upstream:\n--- upstream ---\n"
				+ upstreamEmptyRes
				+ "--- candidate ---\n"
				+ candidateEmptyRes;
		Sys.println("JS_RESOURCES_RUNTIME_EMPTY_RES:PASS");

		assertExceptionStackParity();
		assertResourceSupportBoundaries();
	}

	static function exceptionStackFixtureSource():String {
		return [
			'class Main {',
			'	static function main():Void {',
			'		final e1 = new haxe.Exception("boom");',
			'		final e2 = new haxe.Exception("outer", e1);',
			'		final nativeErr = new js.lib.Error("native-boom");',
			'		final e3 = new haxe.Exception("wrapped", e1, nativeErr);',
			'		final stack1 = e1.stack;',
			'		final stack2 = e2.stack;',
			'		final stack3 = e3.stack;',
			'		final keys:Array<String> = js.Syntax.code("Object.keys({0})", e2);',
			'		keys.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));',
			'		final stackDesc:Dynamic = js.Syntax.code("Object.getOwnPropertyDescriptor({0}, \\"__exceptionStack\\")", e2);',
			'		js.Syntax.code("console.log({0})", "excStack.meta:" + e1.message + "|" + (e2.previous == e1) + "|" + (e3.native == nativeErr));',
			'		js.Syntax.code("console.log({0})", "excStack.nonEmpty:" + (stack1.length > 0) + "," + (stack2.length > 0) + "," + (stack3.length > 0));',
			'		js.Syntax.code("console.log({0})", "excStack.details:" + (e1.details().indexOf("boom") >= 0) + "," + (e2.details().indexOf("outer") >= 0) + "," + (e2.details().indexOf("boom") >= 0));',
			'		js.Syntax.code("console.log({0})", "excStack.keys:" + keys.join(","));',
			'		js.Syntax.code("console.log({0})", "excStack.nonEnum:" + (stackDesc != null && stackDesc.enumerable == false));',
			'	}',
			'}'
		].join("\n") + "\n";
	}

	static function assertExceptionStackParity():Void {
		final source = exceptionStackFixtureSource();
		final upstream = runUpstreamParity(source, [], "JS_EXCEPTION_STACK_PARITY");
		final loaded = JsSourceProgramFixture.load({
			sources: [{path: "Main.hx", source: source}],
			requiredModules: ["haxe.Exception", "haxe.CallStack", "haxe.NativeStackTrace", "js.Boot"]
		});
		final retained = JsSourceProgramFixture.retain(loaded, "std");
		final candidate = emitAndRunCandidate(retained, [], "JS_EXCEPTION_STACK_PARITY");
		if (candidate != upstream)
			throw "JS_EXCEPTION_STACK_PARITY differs from upstream:\n--- upstream ---\n" + upstream + "--- candidate ---\n" + candidate;
		Sys.println("JS_EXCEPTION_STACK_PARITY:PASS");
	}

	static function assertRejects(action:Void->Void, expectedFragment:String, label:String):Void {
		try {
			action();
		} catch (error:haxe.Exception) {
			if (error.message.indexOf(expectedFragment) < 0)
				throw label + " threw unexpected message: " + error.message;
			return;
		}
		throw label + " unexpectedly succeeded (expected error containing: " + expectedFragment + ")";
	}

	static function assertResourceSupportBoundaries():Void {
		final oneByte = Bytes.alloc(1);
		oneByte.set(0, 0x41);
		if (backend.js.JsResourceSupport.encodeBase64(Bytes.alloc(0)) != "")
			throw "empty Base64 mismatch";
		if (backend.js.JsResourceSupport.encodeBase64(oneByte) != "QQ")
			throw "1-byte unpadded Base64 mismatch";
		final twoBytes = Bytes.alloc(2);
		twoBytes.set(0, 0x41);
		twoBytes.set(1, 0x42);
		if (backend.js.JsResourceSupport.encodeBase64(twoBytes) != "QUI")
			throw "2-byte unpadded Base64 mismatch";
		final threeBytes = Bytes.alloc(3);
		threeBytes.set(0, 0x41);
		threeBytes.set(1, 0x00);
		threeBytes.set(2, 0x42);
		if (backend.js.JsResourceSupport.encodeBase64(threeBytes) != "QQBC")
			throw "3-byte Base64 mismatch";

		// Non-BMP emoji escapes as ES5 UTF-16 surrogate pair
		final quotedEmoji = backend.js.JsResourceSupport.quoteJsString("a/🚀/b");
		if (quotedEmoji != '"a/\\uD83D\\uDE80/b"' && quotedEmoji != '"a/\\ud83d\\ude80/b"')
			throw "non-BMP JS string quoting mismatch: " + quotedEmoji;

		// Fail-closed duplicate and empty resource name checks
		assertRejects(() -> backend.js.JsResourceSupport.emitDefinition(new backend.js.JsWriter(),
			[{name: "dup", data: oneByte}, {name: "dup", data: twoBytes}]),
			"Duplicate resource name dup", "duplicate resource name");
		assertRejects(() -> backend.js.JsResourceSupport.emitDefinition(new backend.js.JsWriter(), [{name: "", data: oneByte}]), "non-empty name",
			"empty resource name");

		Sys.println("JS_RESOURCE_SUPPORT_BOUNDARIES:PASS");
	}
}
