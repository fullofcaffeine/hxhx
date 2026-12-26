import haxe.io.Path;
import sys.io.File;
import sys.io.Process;

/**
	Upstream Haxe 4.3.7 JS parity test for `haxe.Exception.caught`/`thrown`/`.unwrap()`
	semantics under both `-dce std` and `-dce full` (`haxe_ocaml-c6ji5`).
**/
class M14JsExceptionSemanticsParityTest {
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

	static function assertParity(name:String, sources:Array<{path:String, source:String}>, dceMode:String, expectedSnippets:Array<String>):Void {
		final output = JsRuntimeFixture.reserveOutput();
		for (entry in sources) {
			final fullPath = Path.join([output, entry.path]);
			final dir = Path.directory(fullPath);
			if (!sys.FileSystem.exists(dir))
				sys.FileSystem.createDirectory(dir);
			File.saveContent(fullPath, entry.source);
		}
		final upstreamJs = Path.join([output, "upstream.js"]);
		runChecked(resolveUpstreamHaxe(), ["-cp", output, "-main", "Main", "-dce", dceMode, "-js", upstreamJs]);
		final upstreamStdout = runChecked("node", ["--use-strict", upstreamJs]);
		for (snippet in expectedSnippets) {
			if (upstreamStdout.indexOf(snippet) < 0)
				throw "upstream fixture (" + name + ") missing expected line: " + snippet + "\nGOT:\n" + upstreamStdout;
		}
		final program = JsSourceProgramFixture.build({
			sources: sources,
			requiredModules: ["haxe.Exception", "haxe.ValueException"],
			mode: dceMode
		});
		JsRuntimeFixture.assertProgramRuntime(program, "Main", upstreamStdout);
		@:privateAccess JsRuntimeFixture.removeOutput(output);
	}

	static function fullParitySource():String {
		return [
			"interface IMarker {",
			"	function tag():String;",
			"}",
			"",
			"class PlainObj implements IMarker {",
			"	public final label:String;",
			"	public function new(label:String) this.label = label;",
			"	public function tag():String return 'plain:' + label;",
			"}",
			"",
			"enum Kind {",
			"	Empty;",
			"	Tagged(code:Int);",
			"}",
			"",
			"typedef AliasKind = Kind;",
			"",
			"class CustomEx extends haxe.Exception {",
			"	public final code:Int;",
			"	public function new(msg:String, code:Int, ?native:Any) {",
			"		super(msg, null, native);",
			"		this.code = code;",
			"	}",
			"}",
			"",
			"abstract ExWrap(CustomEx) from CustomEx to CustomEx {",
			"	public inline function new(ex:CustomEx) this = ex;",
			"}",
			"",
			"abstract GenericExWrap<T>(T) from T to T {",
			"	public inline function new(value:T) this = value;",
			"}",
			"",
			"class Main {",
			"	static function log(s:String):Void {",
			"		js.Syntax.code('console.log({0})', s);",
			"	}",
			"",
			"	static function main():Void {",
			"		// 1. Primitive/ordinary/enum/null thrown -> caught by haxe.Exception (ValueException) and untyped catch",
			"		try { throw 'hello'; } catch (e:haxe.Exception) {",
			"			log('str.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + e.message + ':' + (cast e : haxe.ValueException).value);",
			"		}",
			"		try { throw 'untyped-hello'; } catch (e) {",
			"			log('str.untyped=' + Std.isOfType(e, haxe.ValueException) + ':' + e.message);",
			"		}",
			"		try { throw 42; } catch (e:haxe.Exception) {",
			"			log('int.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + (cast e : haxe.ValueException).value);",
			"		}",
			"		try { throw true; } catch (e:haxe.Exception) {",
			"			log('bool.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + (cast e : haxe.ValueException).value);",
			"		}",
			"		try { throw new PlainObj('p'); } catch (e:haxe.Exception) {",
			"			final ve = (cast e : haxe.ValueException);",
			"			log('plain.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + (cast ve.value : PlainObj).tag());",
			"		}",
			"		try { throw Kind.Tagged(9); } catch (e:haxe.Exception) {",
			"			log('enum.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + Std.string((cast e : haxe.ValueException).value));",
			"		}",
			"		try { throw null; } catch (e:haxe.Exception) {",
			"			log('null.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + ((cast e : haxe.ValueException).value == null));",
			"		}",
			"",
			"		// 2. Dynamic / Any catches must unwrap ValueException (not expose ValueException wrapper)",
			"		try { throw 'dyn-str'; } catch (e:Dynamic) {",
			"			log('str.dyn=' + Std.isOfType(e, String) + ':' + Std.isOfType(e, haxe.ValueException) + ':' + e);",
			"		}",
			"		try { throw 77; } catch (e:Any) {",
			"			log('int.any=' + (e == 77) + ':' + Std.isOfType(e, haxe.ValueException) + ':' + e);",
			"		}",
			"		try { throw null; } catch (e:Dynamic) {",
			"			log('null.dyn=' + (e == null) + ':' + Std.isOfType(e, haxe.ValueException));",
			"		}",
			"		try { throw new PlainObj('d'); } catch (e:Dynamic) {",
			"			log('plain.dyn=' + Std.isOfType(e, PlainObj) + ':' + Std.isOfType(e, haxe.ValueException));",
			"		}",
			"",
			"		// 3. Typed ordinary catches unwrap thrown values, explicit ValueException, interface, enum, typedef, Null<Int>",
			"		try { throw 'typed-s'; } catch (s:String) { log('typed.str=' + s); }",
			"		try { throw 99; } catch (n:Null<Int>) { log('typed.nullint=' + n); }",
			"		try { throw new PlainObj('i'); } catch (m:IMarker) { log('typed.iface=' + m.tag()); }",
			"		try { throw Kind.Tagged(5); } catch (k:AliasKind) { log('typed.enum=' + Std.string(k)); }",
			"		try { throw new haxe.ValueException('explicit-ve'); } catch (s:String) { log('ve.str=' + s); }",
			"		try { throw new haxe.ValueException('explicit-ve2'); } catch (ve:haxe.ValueException) { log('ve.ve=' + ve.value); }",
			"		try { throw null; } catch (n:Int) { log('wrong-int=' + n); } catch (d:Dynamic) { log('null.fallthrough=' + (d == null)); }",
			"",
			"		// 4. Native js.lib.Error",
			"		final rawErr = new js.lib.Error('raw-boom');",
			"		try { throw rawErr; } catch (err:js.lib.Error) {",
			"			log('err.err=' + (err == rawErr) + ':' + err.message);",
			"		}",
			"		try { throw rawErr; } catch (e:haxe.Exception) {",
			"			log('err.ex=' + e.message + ':' + (e.native == rawErr) + ':' + Std.isOfType(e.native, js.lib.Error));",
			"		}",
			"		try { throw rawErr; } catch (e:Dynamic) {",
			"			log('err.dyn=' + (e == rawErr) + ':' + Std.isOfType(e, js.lib.Error) + ':' + Std.isOfType(e, haxe.Exception));",
			"		}",
			"",
			"		// 5. Custom haxe.Exception subtype",
			"		final custom = new CustomEx('sub-msg', 7);",
			"		try { throw custom; } catch (c:CustomEx) {",
			"			log('custom.sub=' + (c == custom) + ':' + c.code);",
			"		}",
			"		try { throw custom; } catch (e:haxe.Exception) {",
			"			log('custom.ex=' + (e == custom) + ':' + e.message);",
			"		}",
			"		try { throw custom; } catch (e:Dynamic) {",
			"			log('custom.dyn=' + (e == custom));",
			"		}",
			"",
			"		// 6. Direct new haxe.Exception(..., sentinel) vs parenthesized vs non-new haxe.Exception variable",
			"		final sentinel = new PlainObj('sent');",
			"		try { throw new haxe.Exception('direct', null, sentinel); } catch (e:haxe.Exception) {",
			"			log('newex.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + e.message + ':' + (e.native == sentinel));",
			"		}",
			"		try { throw (new haxe.Exception('paren', null, sentinel)); } catch (e:haxe.Exception) {",
			"			log('parenex.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + e.message + ':' + (e.native == sentinel));",
			"		}",
			"		final exVar:haxe.Exception = new haxe.Exception('from-var', null, sentinel);",
			"		try { throw exVar; } catch (e:haxe.Exception) {",
			"			log('varex.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + ((cast e : haxe.ValueException).value == sentinel));",
			"		}",
			"		try { throw exVar; } catch (e:Dynamic) {",
			"			log('varex.dyn=' + (e == sentinel));",
			"		}",
			"",
			"		// 6b. Non-core abstract over CustomEx (with custom native) throws directly, plus js.lib.TypeError and package-shadowed root CustomEx",
			"		final wrappedCustom:ExWrap = new ExWrap(new CustomEx('wrap-msg', 11, sentinel));",
			"		try { throw wrappedCustom; } catch (e:haxe.Exception) {",
			"			log('abs.ex=' + Std.isOfType(e, CustomEx) + ':' + Std.isOfType(e, haxe.ValueException) + ':' + (e.native == sentinel));",
			"		}",
			"		final genWrappedCustom:GenericExWrap<CustomEx> = new GenericExWrap(new CustomEx('gwrap-msg', 12, sentinel));",
			"		try { throw genWrappedCustom; } catch (e:haxe.Exception) {",
			"			log('gabs.ex=' + Std.isOfType(e, CustomEx) + ':' + Std.isOfType(e, haxe.ValueException) + ':' + (e.native == sentinel));",
			"		}",
			"		final nestedWrappedCustom:GenericExWrap<GenericExWrap<CustomEx>> = new GenericExWrap(genWrappedCustom);",
			"		try { throw nestedWrappedCustom; } catch (e:haxe.Exception) {",
			"			log('ngabs.ex=' + Std.isOfType(e, CustomEx) + ':' + Std.isOfType(e, haxe.ValueException) + ':' + (e.native == sentinel));",
			"		}",
			"		final rawTypeErr = new js.lib.Error.TypeError('bad-type');",
			"		try { throw rawTypeErr; } catch (err:js.lib.Error) {",
			"			log('typeerr.err=' + (err == rawTypeErr) + ':' + err.message);",
			"		}",
			"		try { shadowed.Helper.throwRootCustom(new RootCustomEx('root-shadow', 13, sentinel)); } catch (e:haxe.Exception) {",
			"			log('shadow.ex=' + Std.isOfType(e, RootCustomEx) + ':' + Std.isOfType(e, haxe.ValueException) + ':' + (e.native == sentinel));",
			"		}",
			"",
			"		// 6c. Throws inside ternary, switch, expression block, cast, and checkType",
			"		try { final _ = true ? (throw 'tern') : 'ok'; } catch (e:haxe.Exception) { log('tern.ex=' + e.message); }",
			"		try { final _ = switch (1) { case 1: throw 'sw'; case _: 'ok'; }; } catch (e:haxe.Exception) { log('sw.ex=' + e.message); }",
			"		try { final _ = { final x = 'blk'; throw x; }; } catch (e:haxe.Exception) { log('blk.ex=' + e.message); }",
			"		try { throw (cast exVar : haxe.Exception); } catch (e:haxe.Exception) { log('castex.ex=' + Std.isOfType(e, haxe.ValueException)); }",
			"		try { throw (new haxe.Exception('chk', null, sentinel) : haxe.Exception); } catch (e:haxe.Exception) {",
			"			log('chkex.ex=' + Std.isOfType(e, haxe.ValueException));",
			"		}",
			"		try { throw (new haxe.Exception('dynchk', null, sentinel) : Dynamic); } catch (e:haxe.Exception) {",
			"			log('dynchk.ex=' + Std.isOfType(e, haxe.ValueException) + ':' + ((cast e : haxe.ValueException).value == sentinel));",
			"		}",
			"",
			"		// 7. Rethrowing inside catch (e:haxe.Exception) does not double-wrap ValueException and restores native Error",
			"		try {",
			"			try { throw 'rethrow-str'; } catch (e:haxe.Exception) { throw e; }",
			"		} catch (s:String) {",
			"			log('rethrow.str=' + s);",
			"		}",
			"		try {",
			"			try { throw 'rethrow-ve'; } catch (e:haxe.Exception) { throw e; }",
			"		} catch (ve:haxe.ValueException) {",
			"			log('rethrow.ve=' + ve.value);",
			"		}",
			"		try {",
			"			try { throw rawErr; } catch (e:haxe.Exception) { throw e; }",
			"		} catch (err:js.lib.Error) {",
			"			log('rethrow.err=' + (err == rawErr));",
			"		}",
			"",
			"		// 8. Unmatched rethrow and nested try/catch hygiene",
			"		try {",
			"			try { throw 'outer-val'; } catch (n:Int) { log('wrong:' + n); }",
			"		} catch (outer:String) {",
			"			var innerRes = '';",
			"			try { throw 123; } catch (inner:Int) { innerRes = 'i:' + inner; }",
			"			log('nested=' + outer + '|' + innerRes);",
			"		}",
			"",
			"		// 9. Expression-position try/catch, lambda try/catch (with outer-var shadowing), local-function try/catch, and captured loop catches",
			"		final exprRes = try { throw 'expr-s'; ''; } catch (e:haxe.Exception) { 'expr:' + Std.isOfType(e, haxe.ValueException) + ':' + e.message; };",
			"		log(exprRes);",
			"		var e = 'outer-before';",
			"		final fn = function() {",
			"			final before = e;",
			"			var caughtVal = '';",
			"			try { throw 41; } catch (e:Int) { caughtVal = 'inner:' + e; }",
			"			final after = e;",
			"			return 'lam-shadow:' + before + '|' + caughtVal + '|' + after;",
			"		};",
			"		log(fn());",
			"		final fnEx = function() {",
			"			try { throw 'lam-s'; } catch (e:haxe.Exception) { return 'lam:' + Std.isOfType(e, haxe.ValueException) + ':' + e.message; }",
			"			return 'miss';",
			"		};",
			"		log(fnEx());",
			"		function localFn():String {",
			"			try { throw 'lf-s'; } catch (e:haxe.Exception) { return 'lf:' + Std.isOfType(e, haxe.ValueException) + ':' + e.message; }",
			"			return 'miss';",
			"		}",
			"		log(localFn());",
			"		final captured:Array<Void->Int> = [];",
			"		for (i in 0...3) {",
			"			try { throw (i + 10); } catch (ce:Int) { captured.push(() -> ce); }",
			"		}",
			"		log('captured=' + captured[0]() + ',' + captured[1]() + ',' + captured[2]());",
			"	}",
			"}"
		].join("\n");
	}

	static function minimalDceFullSource():String {
		return [
			"class Main {",
			"	static function log(s:String):Void {",
			"		js.Syntax.code('console.log({0})', s);",
			"	}",
			"	static function fail():Void {",
			"		throw 'only-throw-and-dynamic';",
			"	}",
			"	static function main():Void {",
			"		try {",
			"			fail();",
			"		} catch (e:Dynamic) {",
			"			log('min=' + Std.isOfType(e, String) + ':' + e);",
			"		}",
			"	}",
			"}"
		].join("\n");
	}

	static function main():Void {
		final full = fullParitySource();
		final expectedFull = [
			"str.ex=true:hello:hello\n",
			"str.untyped=true:untyped-hello\n",
			"int.ex=true:42\n",
			"bool.ex=true:true\n",
			"plain.ex=true:plain:p\n",
			"enum.ex=true:Tagged(9)\n",
			"null.ex=true:true\n",
			"str.dyn=true:false:dyn-str\n",
			"int.any=true:false:77\n",
			"null.dyn=true:false\n",
			"plain.dyn=true:false\n",
			"typed.str=typed-s\n",
			"typed.nullint=99\n",
			"typed.iface=plain:i\n",
			"typed.enum=Tagged(5)\n",
			"ve.str=explicit-ve\n",
			"ve.ve=explicit-ve2\n",
			"null.fallthrough=true\n",
			"err.err=true:raw-boom\n",
			"err.ex=raw-boom:true:true\n",
			"err.dyn=true:true:false\n",
			"custom.sub=true:7\n",
			"custom.ex=true:sub-msg\n",
			"custom.dyn=true\n",
			"newex.ex=false:direct:true\n",
			"parenex.ex=false:paren:true\n",
			"varex.ex=true:true\n",
			"varex.dyn=true\n",
			"abs.ex=true:false:true\n",
			"gabs.ex=true:false:true\n",
			"ngabs.ex=true:false:true\n",
			"typeerr.err=true:bad-type\n",
			"shadow.ex=true:false:true\n",
			"tern.ex=tern\n",
			"sw.ex=sw\n",
			"blk.ex=blk\n",
			"castex.ex=true\n",
			"chkex.ex=false\n",
			"dynchk.ex=true:true\n",
			"rethrow.str=rethrow-str\n",
			"rethrow.ve=rethrow-ve\n",
			"rethrow.err=true\n",
			"nested=outer-val|i:123\n",
			"expr:true:expr-s\n",
			"lam-shadow:outer-before|inner:41|outer-before\n",
			"lam:true:lam-s\n",
			"lf:true:lf-s\n",
			"captured=10,11,12\n"
		];
		final rootCustomEx = [
			"class RootCustomEx extends haxe.Exception {",
			"	public final code:Int;",
			"	public function new(msg:String, code:Int, ?native:Any) {",
			"		super(msg, null, native);",
			"		this.code = code;",
			"	}",
			"}"
		].join("\n");
		final shadowedHelper = [
			"package shadowed;",
			"",
			"class RootCustomEx {",
			"	public function new() {}",
			"}",
			"",
			"class Helper {",
			"	public static function throwRootCustom(ex:std.RootCustomEx):Void {",
			"		throw ex;",
			"	}",
			"}"
		].join("\n");
		final fullSources = [
			{path: "RootCustomEx.hx", source: rootCustomEx},
			{path: "shadowed/Helper.hx", source: shadowedHelper},
			{path: "Main.hx", source: full}
		];
		assertParity("full-std", fullSources, "std", expectedFull);
		assertParity("full-dce", fullSources, "full", expectedFull);
		assertParity("minimal-dce-full", [{path: "Main.hx", source: minimalDceFullSource()}], "full", ["min=true:only-throw-and-dynamic\n"]);
		Sys.println("M14_JS_EXCEPTION_SEMANTICS_PARITY:PASS");
	}
}
