import haxe.io.Path;
import sys.io.File;
import sys.io.Process;

/**
	Upstream Haxe 4.3.7 JS parity test for null-coalescing assignment (`??=`)
	typing, lazy RHS evaluation, control-valued RHS, properties, fields, arrays,
	and strict incompatibility diagnostics (`haxe_ocaml-jepge`).
**/
class M14NullCoalescingAssignTest {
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

	static function mainSource():String {
		return [
			"class Base {",
			"	public final tag:String;",
			"	public function new(tag:String) this.tag = tag;",
			"}",
			"",
			"class Sub extends Base {",
			"	public function new(tag:String) super('sub:' + tag);",
			"}",
			"",
			"class Holder {",
			"	public var val:Null<Int> = null;",
			"	public var prop(get, set):Null<String>;",
			"	var _prop:Null<String> = null;",
			"	public var calls:Int = 0;",
			"	public function new() {}",
			"	function get_prop():Null<String> return _prop;",
			"	function set_prop(v:Null<String>):Null<String> return _prop = v;",
			"	function nextLabel():String {",
			"		calls++;",
			"		return 'lbl#' + calls;",
			"	}",
			"	public function runInstance():String {",
			"		var local:Null<String> = null;",
			"		final a:String = local ??= nextLabel();",
			"		final b:String = local ??= nextLabel();",
			"		final c:String = (null : Null<String>) ?? nextLabel();",
			"		final p1:String = prop ??= 'p-init';",
			"		final p2:String = prop ??= 'p-skip';",
			"		final p3:String = prop ??= (throw 'prop-must-not-run');",
			"		final p4:String = prop ??= (if (calls >= 0) nextLabel() else 'unused');",
			"		return a + '|' + b + '|' + c + '|' + p1 + '|' + p2 + '|' + p3 + '|' + p4 + '|' + calls;",
			"	}",
			"}",
			"",
			"class Main {",
			"	static var staticVal:Null<Int> = null;",
			"",
			"	static function log(s:String):Void {",
			"		js.Syntax.code('console.log({0})', s);",
			"	}",
			"",
			"	static function eq<T>(a:T, b:T):Bool {",
			"		return a == b;",
			"	}",
			"",
			"	static function main():Void {",
			"		var x:Null<Int> = null;",
			"		var rhsCount = 0;",
			"		function makeFive():Int {",
			"			rhsCount++;",
			"			return 5;",
			"		}",
			"		final r1:Int = x ??= makeFive();",
			"		final r2:Int = x ??= makeFive();",
			"		log('local=' + r1 + ',' + r2 + ',' + x + ',' + rhsCount + ',' + eq(x ??= 99, 5));",
			"",
			"		var s = 'default';",
			"		log('nonnull=' + (s ??= 'other') + ',' + eq(s ??= 'x', 'default'));",
			"",
			"		final h = new Holder();",
			"		log('inst=' + h.runInstance());",
			"",
			"		final f1:Int = h.val ??= 17;",
			"		final f2:Int = h.val ??= 23;",
			"		log('field=' + f1 + ',' + f2 + ',' + h.val);",
			"",
			"		final st1:Int = staticVal ??= 31;",
			"		final st2:Int = staticVal ??= 32;",
			"		log('static=' + st1 + ',' + st2 + ',' + staticVal);",
			"",
			"		var arr:Null<Array<Int>> = null;",
			"		final a1:Array<Int> = arr ??= [];",
			"		a1.push(8);",
			"		final a2:Array<Int> = arr ??= [9];",
			"		var arrWide:Null<Array<Int>> = null;",
			"		final wide:Array<Dynamic> = (arrWide ??= []);",
			"		arrWide.push(12);",
			"		log('ctx=' + a2.length + ',' + a2[0] + ',' + wide.length + ',' + arrWide[0]);",
			"",
			"		var base:Null<Base> = null;",
			"		final b1:Base = base ??= new Sub('ok');",
			"		log('sub=' + b1.tag);",
			"",
			"		final slots:Array<Null<Int>> = [null, 4];",
			"		final sl0:Int = slots[0] ??= 40;",
			"		final sl1:Int = slots[1] ??= 99;",
			"		log('arr=' + sl0 + ',' + sl1 + ',' + slots[0] + ',' + slots[1]);",
			"",
			"		var c1:Null<Int> = null;",
			"		var c2:Null<Int> = null;",
			"		final ch:Int = c1 ??= c2 ??= 11;",
			"		log('chain=' + ch + ',' + c1 + ',' + c2);",
			"",
			"		var ctrl:Null<Int> = null;",
			"		final flag = true;",
			"		final cr1:Int = ctrl ??= (if (flag) 77 else 88);",
			"		final cr2:Int = ctrl ??= (throw 'must-not-run');",
			"		final h2 = new Holder();",
			"		final addrField:Int = (if (flag) h2 else h).val ??= 61;",
			"		final addrSlot:Int = slots[if (flag) 0 else 1] ??= 62;",
			"		var nullInit = null;",
			"		final ni:Int = nullInit ??= 55;",
			"		var dynInt:Int = 1;",
			"		dynInt ??= null;",
			"		log('ctrl=' + cr1 + ',' + cr2 + ',' + ctrl + '|' + addrField + ',' + h2.val + ',' + addrSlot + ',' + ni + ',' + nullInit + ',' + dynInt);",
			"",
			"		final fns:Array<Void->Int> = [];",
			"		for (i in 0...3) {",
			"			var cell:Null<Int> = null;",
			"			cell ??= (i + 10);",
			"			fns.push(() -> cell);",
			"		}",
			"		log('loop=' + fns[0]() + ',' + fns[1]() + ',' + fns[2]());",
			"	}",
			"}"
		].join("\n");
	}

	static function assertInvalidAssigns():Void {
		final cases = [
			{
				name: "scalar-mismatch",
				source: "class Main { static function main():Void { var x:Null<Int> = null; x ??= 'text'; } }",
				staticTarget: false,
				expectedNeedle: "not compatible"
			},
			{
				name: "supertype-widening",
				source: "class Base { public function new() {} } class Sub extends Base { public function new() super(); } class Main { static function main():Void { var s:Null<Sub> = null; s ??= new Base(); } }",
				staticTarget: false,
				expectedNeedle: "not compatible"
			},
			{
				name: "null-on-basic-static-target",
				source: "class Main { static function main():Void { var x:Int = 1; x ??= null; } }",
				staticTarget: true,
				expectedNeedle: "On static platforms, null can't be used as basic type Int"
			}
		];
		for (entry in cases) {
			final output = JsRuntimeFixture.reserveOutput();
			try {
				final path = Path.join([output, "Main.hx"]);
				File.saveContent(path, entry.source);
				final upstreamArgs = entry.staticTarget ? [
					"-cp",
					output,
					"-main",
					"Main",
					"--no-output",
					"-hl",
					Path.join([output, "unused.hl"])
				] : [
					"-cp",
					output,
					"-main",
					"Main",
					"--no-output",
					"-js",
					Path.join([output, "unused.js"])
					];
				final upstream = new Process(resolveUpstreamHaxe(), upstreamArgs);
				upstream.stdout.readAll();
				final errors = upstream.stderr.readAll().toString();
				final code = upstream.exitCode();
				upstream.close();
				if (code == 0 || (errors.indexOf("should be") < 0 && errors.indexOf("null can't be used as basic type") < 0))
					throw "upstream ??= rejection changed for " + entry.name + ": " + errors;
				final resolved = new ResolvedModule("Main", path, ParserStage.parse(entry.source, path));
				final args = hxhx.Stage1Compiler.Stage1Args.parse(["-main", "Main"], true);
				final index = TyperIndex.buildHeaders([resolved]);
				final defines = new haxe.ds.StringMap<String>();
				if (entry.staticTarget)
					defines.set("hl", "1");
				final loader = new ModuleLoader([hxhx.Stage1Compiler.Stage1Args.getStandardLibraryRoot(args)], defines, index, null, false);
				loader.markResolvedAlready([resolved]);
				var diagnostic = "";
				try {
					TyperStage.typeResolvedModule(resolved, index, loader);
				} catch (error:haxe.Exception) {
					diagnostic = error.message;
				}
				if (diagnostic.indexOf(entry.expectedNeedle) < 0)
					throw "hxhx failed to reject invalid ??= case ("
						+ entry.name
						+ "), expected '"
						+ entry.expectedNeedle
						+ "', got: "
						+ diagnostic;
				@:privateAccess JsRuntimeFixture.removeOutput(output);
			} catch (e:haxe.Exception) {
				@:privateAccess JsRuntimeFixture.removeOutput(output);
				throw e;
			}
		}
	}

	static function main():Void {
		final source = mainSource();
		final output = JsRuntimeFixture.reserveOutput();
		try {
			File.saveContent(Path.join([output, "Main.hx"]), source);
			final upstreamJs = Path.join([output, "upstream.js"]);
			runChecked(resolveUpstreamHaxe(), ["-cp", output, "-main", "Main", "-dce", "full", "-js", upstreamJs]);
			final upstreamStdout = runChecked("node", ["--use-strict", upstreamJs]);
			final expectedLines = [
				"local=5,5,5,1,true\n",
				"nonnull=default,true\n",
				"inst=lbl#1|lbl#1|lbl#2|p-init|p-init|p-init|p-init|2\n",
				"field=17,17,17\n",
				"static=31,31,31\n",
				"ctx=1,8,1,12\n",
				"sub=sub:ok\n",
				"arr=40,4,40,4\n",
				"chain=11,11,11\n",
				"ctrl=77,77,77|61,61,40,55,55,1\n",
				"loop=10,11,12\n"
			];
			for (line in expectedLines) {
				if (upstreamStdout.indexOf(line) < 0)
					throw "upstream fixture missing expected line: " + line + "\nGOT:\n" + upstreamStdout;
			}
			final program = JsSourceProgramFixture.build({
				sources: [{path: "Main.hx", source: source}],
				requiredModules: ["Array"],
				mode: "full"
			});
			JsRuntimeFixture.assertProgramRuntime(program, "Main", upstreamStdout, ["--use-strict"]);
			@:privateAccess JsRuntimeFixture.removeOutput(output);
		} catch (e:haxe.Exception) {
			@:privateAccess JsRuntimeFixture.removeOutput(output);
			throw e;
		}
		assertInvalidAssigns();
		Sys.println("M14_NULL_COALESCING_ASSIGN:PASS");
	}
}
