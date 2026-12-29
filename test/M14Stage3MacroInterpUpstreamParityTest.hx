using StringTools;

import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroInterpUnsupportedError;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroTypedExprInterp;
import sys.FileSystem;
import sys.io.File;

/** Original source programs exercise delayed macro method loading and execution
	through the public Stage3 request, including callbacks after the loader closes. */
class M14Stage3MacroInterpUpstreamParityTest {
	static final root = ".tmp/m14_stage3_macro_interp_upstream_parity";

	static function compile(?start:String):{code:Int, log:String} {
		final ctx = new CompilationRequestContext(0, true, false);
		final args = [
			"--cwd",
			root,
			"-cp",
			".",
			"-main",
			"Beacon",
			"--hxhx-macro-runtime=interp",
			"--hxhx-no-emit",
			"--hxhx-no-run",
			"--hxhx-out",
			"out"
		];
		if (start != null) {
			args.push("--macro");
			args.push(start);
		}
		final code = Stage3Compiler.runRequest(args, ctx);
		final log = [for (event in ctx.output.events()) event.text].join("");
		if (!ctx.close(code == 0))
			throw 'cleanup failed\n$log';
		return {code: code, log: log};
	}

	static function success(start:String, markers:Array<String>):Void {
		final result = compile(start);
		if (result.code != 0 || !result.log.contains("stage3=no_emit_ok"))
			throw result.log;
		for (marker in markers)
			if (!result.log.contains(marker))
				throw 'Missing $marker\n${result.log}';
	}

	/** Match a payload in a nested callback. Pass a warning and an info
		with the same text to catch constructor-only or payload-only filters. */
	static function diagnostics():Void {
		File.saveContent(root + "/Patrol.hx", 'import haxe.macro.Context;
			class Patrol {
				public static function install() {
					Context.warning("amber", Context.currentPos());
					Context.warning("violet", Context.currentPos());
					Context.info("violet", Context.currentPos());
					Context.filterMessages(item -> switch item {
						case Info("violet", _): false;
						default: true;
					});
					if (Context.getMessages().length != 2) throw "unexpected signal count";
					Context.onGenerate(function(types) {
						Context.filterMessages(function(signal) {
							return switch signal {
								case Warning("amber", _): true;
								default: false;
							}
						});
						if (Context.getMessages().length != 1) throw "late mask";
					});
				}
			}');
		success("Patrol.install()", ["macro_run[0]=ok", "hook_onGenerate[0]=ok"]);
	}

	/** Same constructor, different payloads, overlapping cases and alternatives.
		An explicit null case must not project a payload. */
	static function packets():Void {
		File.saveContent(root + "/Packet.hx", 'enum Packet {
			Point(x:Int, y:Int);
			Stamp(tag:String, urgent:Bool);
			Clear;
		}');
		File.saveContent(root + "/Reader.hx", 'class Reader {
			static function classify(packet:Packet):String {
				return switch packet {
					case Point(7, 9): "exact";
					case Point(7, _): "column";
					case Point(_, 9) | Stamp("sea", true): "group";
					case Stamp(_, false): "quiet";
					case Clear: "reset";
					case null: "empty";
					default: "other";
				}
			}
			static function required(input:Packet):String {
				return switch input {
					case Stamp("drop", _): "skip";
					default: "keep";
				}
			}
			static function parenthesized(item:Packet):String {
				return switch (item) {
					case Point(7, _): "paren";
					default: "other";
				}
			}
			static function withQuotedSwitch(item:Packet):String {
				final quoted = macro switch item {
					case Point(9, 9): "quoted";
					default: "quoted-other";
				};
				if (Type.enumConstructor(quoted.expr) != "ESwitch")
					throw "expected quoted switch";
				return switch (item) {
					case Point(7, _): "live";
					default: "miss";
				}
			}
			public static function noPacket():String return required(null);
			public static function run():String {
				var labels = [
					classify(Packet.Point(7, 9)), classify(Packet.Point(7, 0)),
					classify(Packet.Point(0, 9)), classify(Packet.Stamp("sea", true)),
					classify(Packet.Stamp("sky", true)), classify(Packet.Stamp("sea", false)),
					classify(Packet.Clear), classify(null),
					parenthesized(Packet.Point(7, 2)),
					withQuotedSwitch(Packet.Point(7, 2)),
					withQuotedSwitch(Packet.Point(9, 9))
				];
				return labels.join("/");
			}
		}');
		success("Reader.run()", ["macro_run[0]=exact/column/group/group/other/quiet/reset/empty/paren/live/miss"]);
		final missing = compile("Reader.noPacket()");
		if (missing.code != 2 || !missing.log.contains("Null Access"))
			throw 'Expected a missing enum diagnostic\n${missing.log}';
	}

	/** Inference of an unannotated helper runs while loading an inherited builder.
		Both the inferred body and the invoked method must use the VM splice path. */
	static function inherited():Void {
		File.saveContent(root + "/Base.hx", '@:autoBuild(Weaver.attach()) class Base {}');
		File.saveContent(root + "/Beacon.hx", "class Beacon extends Base { static function main() {} }");
		File.saveContent(root + "/Weaver.hx", 'import haxe.macro.Context;
			import haxe.macro.Expr;
			class Weaver {
				static function colors(names:Array<String>) return macro $$v{names};
				public static macro function attach():Array<Field> {
					final node:Expr = colors(["ink", "ash"]);
					if (Type.enumConstructor(node.expr) != "EArrayDecl") throw "missing shades";
					Context.onGenerate(function(_) {
						if (Type.enumParameters(node.expr)[0].length != 2) throw "wrong shade count";
					});
					return Context.getBuildFields();
				}
			}');
		success('define("shades")', ["macro_interp_build=loaded", "hook_onGenerate[0]=ok"]);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	static function environment():Void {
		final input = new haxe.ds.StringMap<String>();
		input.set("tone", "rose");
		final isolated = new hxhxmacrointerp.MacroInterpMemoryHost({environment: input});
		input.clear();
		isolated.environment().clear();
		if (isolated.getEnv("tone") != "rose" || new hxhxmacrointerp.MacroInterpMemoryHost().environment().keys().hasNext())
			throw "memory environment escaped";
		var reads = 0;
		final denied = new hxhxmacrointerp.MacroInterpHostAdapter({
			envSnapshot: () -> {
				reads++;
				throw new haxe.Exception("denied");
			}
		});
		if (denied.getEnv("tone") != null || denied.environment().keys().hasNext() || reads != 1)
			throw "restricted environment escaped";

		Sys.putEnv("HXHX_PARITY_COLOR", "indigo");
		File.saveContent(root + "/Palette.hx", 'class Palette {
			public static function read():String {
				var copy = Sys.environment();
				if (copy.get("HXHX_PARITY_COLOR") != "indigo") throw "missing color";
				copy.set("HXHX_PARITY_COLOR", "lime");
				if (Sys.getEnv("HXHX_PARITY_MISSING") != null) throw "missing key";
				return Sys.getEnv("HXHX_PARITY_COLOR") + "/" + Sys.environment().get("HXHX_PARITY_COLOR");
			}
		}');
		success("Palette.read()", ["macro_run[0]=indigo/indigo"]);
	}

	/** A request's working directory also applies inside a late macro callback.
		The caller keeps its own directory and the underlying bytes unchanged. */
	static function filesystem():Void {
		FileSystem.createDirectory(root + "/swatches");
		File.saveContent(root + "/swatches/thread", "loom");
		File.saveContent(root + "/Loom.hx", 'import sys.io.File;
			import sys.FileSystem;
			import haxe.macro.Context;
			class Loom {
				public static function sample():String {
					final dir = "swatches";
					final names = FileSystem.readDirectory(dir);
					if (names.length != 1) throw "wrong directory";
					final item = dir + "/" + names.pop();
					if (!FileSystem.isDirectory(dir) || FileSystem.isDirectory(item)) throw "wrong kind";
					if (!FileSystem.exists(item) || FileSystem.exists(dir + "/missing")) throw "bad lookup";
					final path = FileSystem.fullPath(item);
					if (path == item || FileSystem.fullPath("./" + item) != path) throw "not canonical";
					final data = File.getBytes(path);
					data.set(0, 0);
					Context.onGenerate(function(_) {
						if (File.getBytes(item).get(0) != 108 || FileSystem.readDirectory(dir).length != 1)
							throw "shared result";
					});
					return File.getContent(item);
				}
				public static function missing():String {
					try {
						File.getContent("swatches/missing");
					} catch (message:String) {
						return "caught";
					}
					throw "expected failure";
				}
				public static function write():Void {
					File.saveContent("swatches/thread", "changed");
				}
			}');
		success("Loom.sample()", ["macro_run[0]=loom", "hook_onGenerate[0]=ok"]);
		success("Loom.missing()", ["macro_run[0]=caught"]);
		final result = compile("Loom.write()");
		if (result.code != 2
			|| !result.log.contains("Unregistered static sys.io.File.saveContent")
			|| File.getContent(root + "/swatches/thread") != "loom")
			throw 'Unexpected write access\n${result.log}';
	}

	/** A project expression without CLI initializers can also read files
		and retain the computed value for a generation callback. */
	static function fileExpression():Void {
		FileSystem.createDirectory(root + "/arithmetic");
		File.saveContent(root + "/arithmetic/weight", "31");
		File.saveContent(root + "/Scale.hx", 'import haxe.macro.Context;
			class Scale {
				public static macro function read():haxe.macro.Expr {
					final folder = "arithmetic";
					final names = sys.FileSystem.readDirectory(folder);
					var total = 0;
					for (i in 0...names.length) {
						final path = folder + "/" + names[i];
						final value = sys.io.File.getContent(path);
						total += Std.parseInt(value);
					}
					Context.onGenerate(function(_) {
						if (total != 31) throw "wrong total";
					});
					return Context.parseInlineString(Std.string(total), Context.currentPos());
				}
			}');
		File.saveContent(root + "/Beacon.hx", 'class Beacon {
			static function main() {
				final result:Int = Scale.read();
				if (result != 31) throw "incorrect result";
			}
		}');
		success(null, ["macro_interp_expr=loaded", "expr_macros_expanded=1", "hook_onGenerate[0]=ok"]);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	/** Reject mutation at lookup, before even evaluating arguments. */
	static function forbiddenFiles():Void {
		function reject(owner:String, name:String):Void {
			try {
				hxhxmacrointerp.MacroInterpStdlib.lookup(owner, name);
			} catch (_:MacroInterpUnsupportedError) {
				return;
			}
			throw 'Unexpected registration $owner.$name';
		}
		for (name in ["rename", "createDirectory", "deleteFile", "deleteDirectory", "getBytes"])
			reject("sys.FileSystem", name);
		for (name in ["saveContent", "saveBytes", "write", "append", "update", "copy", "readDirectory"])
			reject("sys.io.File", name);
	}

	static function fileCall(vm:MacroTypedExprInterp, name:String, path:String):MacroInterpValue {
		final owner = name == "getBytes" || name == "getContent" ? "sys.io.File" : "sys.FileSystem";
		final fn = hxhxmacrointerp.MacroInterpStdlib.lookup(owner, name);
		return @:privateAccess vm.callback(fn, [VString(path)]);
	}

	/** Snapshot both sides of the virtual host boundary. No fallback to
		the real process directory is permitted, even for an existing path. */
	static function memoryFiles():Void {
		final source = haxe.io.Bytes.ofString("thread");
		final files = ["rack/b" => source, "rack/a" => haxe.io.Bytes.alloc(0)];
		final directories = ["rack/empty"];
		final memory = new MacroInterpMemoryHost({files: files, directories: directories});
		source.set(0, 0);
		files.clear();
		directories.resize(0);
		final view = memory.fileReads();
		view.readDirectory("rack").resize(0);
		view.getBytes("/rack/b").set(1, 0);
		if (view.readDirectory("rack/").join("/") != "a/b/empty"
			|| view.getContent("./rack/b") != "thread"
			|| view.fullPath("rack/empty/../b") != "/rack/b"
			|| !view.isDirectory("rack/empty")
			|| view.isDirectory("rack/a")
			|| view.readDirectory("rack/empty").length != 0
			|| !view.exists("rack/a"))
			throw "invalid virtual tree";
		final blank = new MacroInterpMemoryHost().fileReads();
		if (blank.exists(root + "/Beacon.hx") || blank.readDirectory(".").length != 0)
			throw "unexpected ambient files";

		final vm = new MacroTypedExprInterp(null, 9, 64, memory);
		for (op in ["getBytes", "getContent", "fullPath", "readDirectory"]) {
			try {
				fileCall(vm, op, op == "readDirectory" ? "rack" : "rack/b");
			} catch (_:hxhxmacrointerp.MacroInterpStepLimitError) {
				continue;
			}
			throw 'Missing result budget for $op';
		}
		if (!fileCall(vm, "exists", "rack/b").match(VBool(true)))
			throw "failure leaked into next entry";
	}

	/** A provider can reuse buffers or fail with a host exception. Expose
		neither its backing storage nor its private diagnostic to macro code. */
	static function fileProvider():Void {
		final listing = ["sample"];
		final data = haxe.io.Bytes.ofHex("ff0081");
		var calls = 0;
		final host = new hxhxmacrointerp.MacroInterpHostAdapter({
			fileReads: {
				exists: _ -> {
					calls++;
					return false;
				},
				isDirectory: _ -> false,
				fullPath: _ -> null,
				readDirectory: _ -> listing,
				getBytes: _ -> data,
				getContent: _ -> throw new haxe.Exception("private detail")
			}
		});
		final limited = new MacroTypedExprInterp(null, 3, 64, host);
		try {
			fileCall(limited, "exists", "long");
			throw "path cost was ignored";
		} catch (_:hxhxmacrointerp.MacroInterpStepLimitError) {}
		if (calls != 0)
			throw "over-budget path reached provider";
		final vm = new MacroTypedExprInterp(null, 100, 64, host);
		switch fileCall(vm, "getBytes", "in") {
			case VBytes(copy, _) if (copy.toHex() == "ff0081"):
				copy.set(0, 0);
			default:
				throw "invalid binary read";
		}
		switch fileCall(vm, "readDirectory", ".") {
			case VArray(items, _) if (items[0].match(VString("sample"))):
				items.pop();
			default:
				throw "invalid directory read";
		}
		if (data.get(0) != 255 || listing.length != 1)
			throw "mutable provider state escaped";
		for (op in ["getContent", "fullPath"]) {
			try {
				fileCall(vm, op, "in");
			} catch (signal:hxhxmacrointerp.MacroInterpControl) {
				switch signal.kind {
					case ThrowSignal(VString(msg)) if (msg.contains(op) && !msg.contains("private detail")):
						continue;
					default:
						throw signal;
				}
			}
			throw 'Expected a catchable failure for $op';
		}
		final unavailable = new hxhxmacrointerp.MacroInterpHostAdapter({});
		try {
			fileCall(new MacroTypedExprInterp(null, 100, 64, unavailable), "exists", ".");
		} catch (_:MacroInterpUnsupportedError) {
			return;
		}
		throw "missing capability should fail closed";
	}

	/** A large upper bound must stay lazy. The side effects detect repeated
		evaluation or reversed endpoints, even when the loop exits early. */
	static function intervals():Void {
		File.saveContent(root + "/Stride.hx", 'class Stride {
			public static function measure():String {
				var visits = 0;
				function edge(i:Int):Int {
					visits = visits * 10 + i;
					return i;
				}
				final seen = [];
				for (k in edge(2)...edge(5)) seen.push(k);
				for (k in 4...edge(1)) throw "descending";
				for (k in 0...100000000) {
					seen.push(k);
					break;
				}
				return seen.join(",") + "/" + visits;
			}
		}');
		success("Stride.measure()", ["macro_run[0]=2,3,4,0/251"]);
	}

	/** Multiple reads share one Stage3 entry budget. A macro may process
		more than a megabyte, but cannot intercept or reset that budget. */
	static function bulkReads():Void {
		File.saveBytes(root + "/block.bin", haxe.io.Bytes.alloc(256 * 1024));
		File.saveContent(root + "/Blocks.hx", 'import sys.io.File;
			class Blocks {
				public static function read(count:Int):String {
					var total = 0;
					try {
						for (i in 0...count) total += File.getBytes("block.bin").length;
					} catch (_:String) {
						return "caught";
					}
					return Std.string(total);
				}
			}');
		success("Blocks.read(5)", ["macro_run[0]=1310720"]);
		final over = compile("Blocks.read(8)");
		if (over.code != 2 || !over.log.contains("Exceeded 2000000 interpreter steps"))
			throw 'Read budget did not hold\n${over.log}';
	}

	/** The guard sees the case locals. A failed guard falls through, a
		missed constructor skips it and each call subject runs only once. */
	static function bindings():Void {
		File.saveContent(root + "/BoundPayload.hx", 'class BoundPayload {
			static var calls:Int = 0;
			static var checks:Int = 0;
			static function read(item:Packet):Packet { calls++; return item; }
			static function above(x:Int, y:Int):Bool { checks++; return x > y; }
			static function sum(item:Packet):Int {
				var x = 30;
				var result = switch (read(item)) {
					case Point(x, y) if (above(x, y)): x - y;
					case Point(x, y): x + y;
					case Stamp(tag, _) if (tag == "rain"): 5;
					default: 0;
				};
				return result + x;
			}
			public static function run():String {
				return [sum(Packet.Point(3, 4)), sum(Packet.Point(8, 1)), sum(Packet.Stamp("rain", false)), sum(Packet.Clear), calls, checks].join("/");
			}
		}');
		success("BoundPayload.run()", ["macro_run[0]=37/37/35/30/4/2"]);
		File.saveContent(root + "/Labels.hx", 'import haxe.macro.Expr;
			class Labels {
				static inline var LABEL = "wave";
				static function name(e:Expr):String {
					return switch e {
						case {expr: EConst(CIdent(key))}: key;
						default: "none";
					};
				}
				static function dotted(e:Expr):String {
					return switch e.expr {
						case EField(base, part) if (name(base) == LABEL): part;
						default: "none";
					};
				}
				static function bucket(data:Null<Array<String>>):String {
					return switch data {
						case null | []: "empty";
						case entries: switch entries[0] {
							case Labels.LABEL: "known";
							default: "unknown";
						}
					};
				}
				public static function run():String {
					var pos = haxe.macro.Context.currentPos();
					var item:Expr = {pos: pos, expr: EConst(CIdent("wave"))};
					final byKey = new Map<String,Expr>();
					byKey.set("tag", item);
					if (!byKey.exists("tag")) throw "lost entry";
					if (dotted({pos: pos, expr: EField(item, "foam")}) != "foam") throw "missing field";
					return [name(byKey.get("tag")), bucket([name(item)]), bucket([]), bucket(null), bucket(["ring"])].join("/");
				}
			}');
		success("Labels.run()", ["macro_run[0]=wave/known/empty/empty/unknown"]);
		File.saveContent(root + "/Guarded.hx", 'import haxe.macro.Context;
			class Guarded {
				public static function install() {
					Context.warning("sky", Context.currentPos());
					Context.filterMessages(line -> switch line {
						case Warning(msg, _) if (msg == "sky"): false;
						default: true;
					});
					if (Context.getMessages().length != 0) throw "guard did not run";
				}
			}');
		success("Guarded.install()", ["macro_run[0]=ok"]);
	}

	/** Stock 4.3.7 observes both the value and the order of side effects.
		A rejected guard keeps the computed result, even across alternatives.
		Separate payloads and separate calls must never share it. */
	static function extractors():Void {
		File.saveContent(root + "/Prism.hx", 'class Prism {
				static var notes = "";
				static function brighter(n:Int):Int { notes += "b" + n; return n + 1; }
				static function dimmer(n:Int):Int { notes += "d" + n; return n - 1; }
				static function reject(n:Int):Bool { notes += "r" + n; return false; }
				static function read(n:Int):Int { notes += "s"; return n; }
				static function score(n:Int):Int {
					var level = 50;
					final value = switch read(n) {
						case brighter(_) => 6: 11;
						case brighter(_) => level if (reject(level)): 12;
						case dimmer(_) => 7: 13;
						case original = (brighter(_) => level): original + level;
					};
					return level + value;
				}
				static function duo(item:Packet):Int {
					return switch item {
						case Point(brighter(_) => 2, 99): 99;
						case Point(brighter(_) => left, dimmer(_) => 6) if (reject(left)): 77;
						case Point(brighter(_) => left, brighter(_) => right): left * right;
						default: 0;
					}
				}
				static function select(n:Int):Int {
					return switch n {
						case (brighter(_) => picked) | (dimmer(_) => picked) if (reject(picked)): 44;
						case brighter(_) => dimmer(_) => picked: picked;
					}
				}
				static function scaled(n:Int):Int {
					final extra = 3;
					return switch n {
						case (_ + _ + extra) => product: product;
					}
				}
				public static function run():String {
					var scores = [score(5),score(8),score(2),duo(Packet.Clear),duo(Packet.Point(2,7)),select(4),scaled(6)];
					return scores.join("/") + "/" + notes;
				}
			}');
		success("Prism.run()", ["macro_run[0]=61/63/55/0/24/4/15/sb5sb8r9d8sb2r3d2d7b2r3b7b4r5d4r3d5"]);

		File.saveContent(root + "/Tint.hx", 'typedef Reading = { tag:String, points:Array<Int> };
			typedef Dial = { function sample():Reading; }
			enum Panel { Lit(sensor:Dial); Dark; }
			class Tint {
				static var count = 0;
				static function read(panel:Panel):Int {
					return switch panel {
						case Lit(_.sample() => {tag:"cold",points:[x]}): x;
						case Lit(_.sample() => {points:[v,w]}) if (v == w): w;
						case Lit(_.sample() => record): record.points[0];
						case Dark: -1;
					}
				}
				public static function run():String {
					var data:Reading = {tag:"warm",points:[9,5]};
					var sensor:Dial = {sample: function() {count++;return data;}};
					var result = [read(Dark),read(Lit(sensor))];
					data = {tag:"cold",points:[8]};
					result.push(read(Lit(sensor)));
					result.push(count);
					return result.join("/");
				}
			}');
		success("Tint.run()", ["macro_run[0]=-1/9/8/2"]);

		File.saveContent(root + "/Spectrum.hx", 'class Spectrum {
				static var journal = "";
				static function mark(x:Int):Int {journal += "m" + x; return x+1;}
				static function tag(x:Int):Int {journal += "t" + x; return x+2;}
				static function skip(x:Int):Bool {journal+="r"+x; return false;}
				static function row(v:{z:Int, a:Int}):Int {
					return switch v {
						case {z:tag(_) => 8, a:mark(_) => 3}: 100;
						case {z:tag(_) => n, a:mark(_) => m}: m+n;
					}
				}
				static function keep(v:Int):Int {
					return switch v {
						case (mark(_) => u) | (tag(_) => u) if (skip(u)): 55;
						case mark(_) => _: 9;
					}
				}
				static function loop():Int {
					var sum=0;
					for (n in 1...5) {
						switch n {
							case mark(_) => 2: continue;
							case mark(_) => 4: break;
							case mark(_) => amount: sum+=amount;
						}
					}
					return sum;
				}
				static function shade(s:Int):Int {
					var sum=0;
					var saved = function() return 0;
					switch s {
						case mark(_) => s if ({saved = function() return s; false;}): sum = 5;
						case tag(_) => s: sum=s;
					}
					return saved()*100 + sum*10 + s;
				}
				static function mute(n:Int):Int {
					return switch n { case tag(_) => _: 33; }
				}
				static function boxed(n:Int):Int {
					return switch n {
						case mark(_) => tag(_) => 0: 18;
						case 8 if (skip(n)): 9;
						case mark(_) => tag(_) => k: k;
					}
				}
				public static function run():String {
					var scores = [row({z:6,a:2}),row({z:5,a:3}),keep(7),loop(),shade(4),mute(1),boxed(8)];
					return scores.join("/") + "/" + journal;
				}
			}');
		success("Spectrum.run()", ["macro_run[0]=100/11/9/3/564/33/11/m2t6m3t5m7r8t7r9m1m2m3m4t4m8t9r8"]);

		// Qualification names the same method, but declarations inside
		// identical blocks introduce different local identities.
		File.saveContent(root + "/Hue.hx", 'class Hue {
				static var calls = 0;
				static function flash(x:Int):Int { calls++; return x; }
				static function plain(n:Int):Int {
					return switch n {
						case flash(_) => 0: 0;
						case Hue.flash(_) => x: x+calls;
					}
				}
				static function scoped(n:Int):Int {
					return switch n {
						case ({ var k = _; flash(k); }) => 0: 0;
						case ({ var k = _; flash(k); }) => x: x+calls;
					}
				}
				public static function run():String return plain(3) + "/" + scoped(5);
			}');
		success("Hue.run()", ["macro_run[0]=4/8"]);
	}

	/** No unresolved pattern may silently acquire wildcard behavior. */
	static function rejected():Void {
		File.saveContent(root + "/AmbiguousSubject.hx", 'class AmbiguousSubject {
			static function inspect(item:Packet):String {
				final first = switch untyped item {
					case Point(1, 1): "A";
					default: "B";
				};
				final second = switch item {
					case Point(9, 9): "C";
					default: "D";
				};
				return first + second;
			}
			public static function run():String return inspect(Packet.Point(1, 1));
		}');
		final ambiguous = compile("AmbiguousSubject.run()");
		if (ambiguous.code != 2 || !ambiguous.log.contains("Ambiguous macro switch subject item"))
			throw 'Expected an ambiguous subject diagnostic\n${ambiguous.log}';

		// A discarded result suppresses evaluation, never validation.
		File.saveContent(root + "/Incomplete.hx", 'class Incomplete {
			static function dormant(n:Int):Int {
				return switch n { case absent(_) => _: 1; }
			}
			public static function run():String return "entered";
		}');
		final incomplete = compile("Incomplete.run()");
		if (incomplete.code != 2 || !incomplete.log.contains("Incomplete.dormant") || !incomplete.log.contains("absent"))
			throw 'Expected an unresolved extractor in an uncalled method\n${incomplete.log}';
	}

	static function repeatedSubject():Void {
		File.saveContent(root + "/AmbiguousClassSplice.hx", 'import haxe.macro.Expr;
			class AmbiguousClassSplice {
				static function inspect(item:Packet):String {
					final td:TypeDefinition = macro class GeneratedTag {
						public static var tag = $$v{switch (item) {
							case Point(1, 1): "A";
							default: "B";
						}};
					};
					final tail = switch (item) {
						case Point(9, 9): "C";
						default: "D";
					};
					final init:Expr = Type.enumParameters(td.fields[0].kind)[1];
					final text:Constant = Type.enumParameters(init.expr)[0];
					return Type.enumParameters(text)[0] + tail;
				}
				public static function run():String return inspect(Packet.Point(1, 1));
			}');
		// The two typed cases now carry distinct identities across the splice.
		success("AmbiguousClassSplice.run()", ["macro_run[0]=AD"]);
	}

	/** A nested quotation needs actual constructor references and opaque
		positions. The explicit anchor overrides the source position. */
	static function quotations():Void {
		File.saveContent(root + "/Lens.hx", 'import haxe.macro.Expr;
			import haxe.macro.Context;
			class Lens {
				public static function check():String {
					var read:Expr = macro lantern.color;
					var parts = Type.enumParameters(read.expr);
					if (parts[1] != "color") throw "bad member";
					if (Context.getPosInfos(read.pos).file.indexOf("Lens.hx") < 0) throw "lost position";
					var anchor = Context.currentPos();
					var anchored:Expr = macro @:pos(anchor) lantern.dim(12);
					if (Context.getPosInfos(anchored.pos).file != Context.getPosInfos(anchor).file) throw "wrong anchor";
					return Type.enumConstructor(read.expr) + "/" + Type.enumConstructor(anchored.expr);
				}
			}');
		success("Lens.check()", ["macro_run[0]=EField/ECall"]);

		File.saveContent(root + "/Splices.hx", 'import haxe.macro.Expr;
			import haxe.macro.Context;
			class Splices {
				public static function check():String {
					var shades = ["cobalt", "mauve"];
					var shade:Null<String> = null;
					var anchor = Context.currentPos();
					var anchored:Expr = macro @:pos(anchor) lantern.dim($$v{shades}, $$v{shade});
					var args:Array<Expr> = Type.enumParameters(anchored.expr)[1];
					var items:Array<Expr> = Type.enumParameters(args[0].expr)[0];
					if (items.length != 2) throw "wrong color count";
					if (Context.getPosInfos(items[0].pos).file != Context.getPosInfos(anchor).file) throw "wrong anchor";
					var literal:Constant = Type.enumParameters(args[1].expr)[0];
					return Type.enumConstructor(args[0].expr) + "/" + Type.enumParameters(literal)[0];
				}
			}');
		success("Splices.check()", ["macro_run[0]=EArrayDecl/null"]);

		File.saveContent(root + "/ClassSplice.hx", 'import haxe.macro.Expr;
			class ClassSplice {
				static function make(item:Packet):String {
					final td:TypeDefinition = macro class GeneratedTag {
						public static var tag = $$v{switch (item) {
							case Point(1, 1): "hit";
							default: "miss";
						}};
					};
					final init:Expr = Type.enumParameters(td.fields[0].kind)[1];
					final literal:Constant = Type.enumParameters(init.expr)[0];
					return Type.enumParameters(literal)[0];
				}
				public static function run():String {
					return make(Packet.Point(1, 1)) + "/" + make(Packet.Point(9, 9));
				}
			}');
		success("ClassSplice.run()", ["macro_run[0]=hit/miss"]);
	}

	/** A stray arrow must fail before either operand can run, including
		when an ordinary array contains the malformed expression. */
	static function misplacedArrow():Void {
		function node(expr:haxe.macro.Type.TypedExprDef):haxe.macro.Type.TypedExpr
			return {expr: expr, t: TMono({get: () -> null, toString: () -> "unknown"}), pos: {file: "arrow", min: 0, max: 1}};
		final invalid = node(TConst(TThis));
		final arrow = node(TBinop(OpArrow, invalid, invalid));
		for (expression in [arrow, node(TArrayDecl([arrow]))]) {
			try {
				new MacroTypedExprInterp().eval(expression);
			} catch (error:MacroInterpUnsupportedError) {
				if (error.message.contains("OpArrow outside a map literal"))
					continue;
				throw error;
			}
			throw "Unexpected standalone arrow";
		}
	}

	/** Computed keys may repeat. Preserve every effect, identity for object
		keys and structural equality for enum keys. Only some maps splice. */
	static function maps():Void {
		File.saveContent(root + "/Catalog.hx", 'import haxe.macro.Context;
			import haxe.macro.Expr;
			enum Swatch { Tint(n:Int); Bare; }
			class Catalog {
				static var trail = "";
				static function note(n:Int):Int { trail += n; return n; }
				public static function sample():String {
					var m = [note(5) => note(2), note(7) => note(4), note(5) => note(9)];
					var k = {tone: 8};
					var p = [k => "reef", {tone: 8} => "cloud"];
					var s = ["reef" => 7, "clay" => 8];
					var q = [Swatch.Tint(6) => 3, Swatch.Bare => 5];
					var empty:Map<Int, String> = [];
					empty.set(11, "orchid");
					return trail + "/" + m[5] + "/" + s["clay"] + "/" + p[k] + "/" + p.exists({tone: 8})
						+ "/" + q[Swatch.Tint(6)] + "/" + empty[11];
				}
				public static function syntax():String {
					var pos = Context.currentPos();
					var paper = Context.makeExpr([{foil: [12 => ["salt" => 3]]} => "sea"], pos);
					return haxe.macro.ExprTools.toString(paper);
				}
				public static function invalid():String {
					var data = [Swatch.Bare => 8];
					try Context.makeExpr(data, Context.currentPos()) catch (message:String) return message;
					return "unexpected success";
				}
			}');
		success("Catalog.sample()", ["macro_run[0]=527459/9/8/reef/false/3/orchid"]);
		success("Catalog.syntax()", ['[{ foil : [12 => ["salt" => 3]] } => "sea"]']);
		success("Catalog.invalid()", ["macro_run[0]=Cannot convert [Bare => 8] to expr"]);

		// Constrained generic map keys specialize by Map @:to priority; recursive & parameterized aliases unwrap cleanly.
		File.saveContent(root + "/GenericMaps.hx", 'import haxe.macro.Context;
			enum Swatch2 { Tint(n:Int); }
			typedef Tree = Map<String, Tree>;
			typedef Table<K, V> = Map<K, V>;
			abstract TaggedKey<T>(T) from T to T {}
			class GenericMaps {
				static function lookupEnum<K:EnumValue>(a:K, b:K):String {
					var m = [a => 9];
					var err = try { Context.makeExpr(m, Context.currentPos()); "ok"; } catch (s:String) s;
					return Std.string(m[b]) + "|" + (err.indexOf("Cannot convert") >= 0);
				}
				static function lookupString<K:String>(a:K, b:K):Int {
					var m = [a => 4];
					return m[b];
				}
				static function lookupInt<K:Int>(a:K, b:K):Int {
					var m = [a => 7];
					return m[b];
				}
				public static function run():String {
					var slots:Tree = ["root" => []];
					slots["root"]["quartz"] = [];
					var table:Table<String, Int> = [];
					table["amber"] = 5;
					var nullable:Null<Map<String, Int>> = [];
					nullable["opal"] = 6;
					var tagged:TaggedKey<Int> = 3;
					var taggedMap = [tagged => "jade"];
					return lookupEnum(Swatch2.Tint(6), Swatch2.Tint(6))
						+ "/" + lookupString("sky", "sky")
						+ "/" + lookupInt(2, 2)
						+ "/" + Std.string(slots["root"].exists("quartz"))
						+ "/" + table["amber"]
						+ "/" + nullable["opal"]
						+ "/" + taggedMap[3];
				}
			}');
		success("GenericMaps.run()", ["macro_run[0]=9|true/4/7/true/5/6/jade"]);

		// Unconstrained generic map keys fail closed even in uncalled helper methods.
		File.saveContent(root + "/UnconstrainedMapKey.hx", 'class UnconstrainedMapKey {
			static function dormant<K>(k:K) return [k => "bad"];
			public static function sample():String return "entered";
		}');
		final unconstrained = compile("UnconstrainedMapKey.sample()");
		if (unconstrained.code != 2 || !unconstrained.log.contains("Unconstrained map key type parameter"))
			throw 'Expected unconstrained generic map key rejection\n${unconstrained.log}';

		// Duplicate null and this constant keys fail closed at load time.
		File.saveContent(root + "/DupNullKey.hx", 'class DupNullKey {
			public static function sample():String {
				var m:Map<Null<Int>, String> = [null => "sky", null => "sea"];
				return Std.string(m.exists(null));
			}
		}');
		final dupNull = compile("DupNullKey.sample()");
		if (dupNull.code != 2 || !dupNull.log.contains("Duplicate key"))
			throw 'Expected duplicate null key rejection\n${dupNull.log}';

		File.saveContent(root + "/DupThisKey.hx", 'class DupThisKey {
			public function new() {}
			function make():Map<DupThisKey, String> return [this => "sky", this => "sea"];
			public static function sample():String return Std.string(new DupThisKey().make().exists(null));
		}');
		final dupThis = compile("DupThisKey.sample()");
		if (dupThis.code != 2 || !dupThis.log.contains("Duplicate key"))
			throw 'Expected duplicate this key rejection\n${dupThis.log}';
	}

	/** Method binders belong to their declaration, even in a base class.
		An invalid body must still fail when the entry never calls it. */
	static function helpers():Void {
		File.saveContent(root + "/Prism.hx", 'class Prism {
				public function new() {}
				public function relay<T>(x:T):T { var stored:T = x; return stored; }
				public static function pass<T>(x:T):T return x;
				public static function check():String return pass("pearl");
			}');
		success("Prism.check()", ["macro_run[0]=pearl"]);
		File.saveContent(root + "/Spectrum.hx", 'class Spectrum extends Prism {
				public function new() { super(); }
				function say():String return relay("mint") + relay(6);
				public static function sample():String return new Spectrum().say() + Prism.pass("!");
			}');
		success("Spectrum.sample()", ["macro_run[0]=mint6!"]);
		File.saveContent(root + "/Defect.hx", 'class Defect {
			static function dormant<T>(item:T):T return missing(item);
			public static function sample():String return "entered";
		}');
		final invalid = compile("Defect.sample()");
		if (invalid.code != 2 || !invalid.log.contains("Defect.dormant") || !invalid.log.contains("missing"))
			throw invalid.log;
		File.saveContent(root + "/Anonymous.hx", 'class Anonymous {
			public static function sample():String {
				var duplicate = function<T>(x:T):T return x;
				return duplicate("plain");
			}
		}');
		final local = compile("Anonymous.sample()");
		if (local.code != 2 || !local.log.contains("unnamed local functions"))
			throw local.log;
	}

	/** Keep the trailing expression list distinct from a final Array<Expr>.
		A list copy owns its slots while the syntax and positions are shared. */
	static function variadicSyntax():Void {
		File.saveContent(root + "/Parcel.hx", 'import haxe.macro.Context;
			import haxe.macro.Expr;
			import haxe.macro.MacroStringTools;
			class Parcel {
				public static macro function wrap(head:Expr, ...tail:Expr):Expr {
					final first = tail.toArray();
					final second = tail.toArray();
					if (first == second || tail.length != 2 || first[0] != tail[0]) throw "rest identity";
					final original = tail[0];
					final bounds = Context.getPosInfos(original.pos);
					final sides = tail.append(head).prepend(head);
					first[0] = head;
					first.pop();
					if (second.length != 2 || second[0] != original || tail[0] != original) throw "aliased copy";
					if (sides.length != 4 || sides[0] != head || sides[3] != head || sides[1] != original) throw "rest ends";
					if (tail[2] != null || tail[-1] != null || Type.enumConstructor(tail[1].expr) != "EArrayDecl") throw "nested syntax";
					if (!MacroStringTools.isFormatExpr(original) || MacroStringTools.isFormatExpr(head)) throw "quote kind";
					final after = Context.getPosInfos(sides[1].pos);
					if (after.file != bounds.file || after.min != bounds.min || after.max != bounds.max || after.max - after.min != 7)
						throw "changed position";
					return macro 1;
				}
				public static macro function empty(items:haxe.Rest<Expr>):Expr {
					if (items.length != 0 || items.toArray().length != 0 || items[0] != null) throw "empty rest";
					return macro 2;
				}
				public static macro function collect(items:Array<Expr>):Expr {
					if (items.pop() == null || items.length != 1) throw "array tail";
					return macro 3;
				}
			}');
		File.saveContent(root + "/Beacon.hx", 'class Beacon {
			static function main() {
				Parcel.wrap("paper", \'stone\', [6,7]);
				Parcel.empty();
				Parcel.collect(1,2);
			}
		}');
		success(null, ["macro_interp_expr=loaded", "expr_macros_expanded=3"]);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	static function variadicHelpers():Void {
		File.saveContent(root + "/Route.hx", 'class Route {
			static function sequence<T>(prefix:T, ...tail:T):String {
				return tail.append(prefix).prepend(prefix).toArray().join(",");
			}
			public static function run():String {
				var n = 1;
				return sequence(n++, n++, n++, n++) + "/" + sequence(5);
			}
		}');
		success("Route.run()", ["macro_run[0]=1,2,3,4,1/5,5"]);
	}

	static function formatLiterals():Void {
		File.saveContent(root + "/Letter.hx", 'import haxe.macro.Context;
			import haxe.macro.MacroStringTools;
			import haxe.macro.Expr;
			class Letter {
				static final saved:Expr = macro \'hi $$x\';
				static function format(e:Expr):Bool return MacroStringTools.isFormatExpr(e);
				static function greet(s:String = \'stone\'):String return s;
				public static function run():String {
					final p = Context.currentPos();
					final x = "sea";
					if (!format(macro \'stone\') || !format(macro \'hi $$x\') || !format(saved)) throw "quote";
					if (format(macro "stone") || format(macro "hi $$x")) throw "double";
					if (!format(Context.parse("\'stone\'", p)) || !format(Context.parse("\'hi $$x\'", p))) throw "parse";
					if (!format(Context.parseInlineString("\'stone\'", p)) || !format(Context.parseInlineString("\'hi $$x\'", p))) throw "inline";
					if (format(Context.parse(\'"stone"\', p)) || format(Context.parseInlineString(\'"stone"\', p))) throw "control";
					switch (macro $$v{\'hi $$x\'}).expr {
						case EConst(CString("hi sea", _)):
						default: throw "splice interpolation";
					}
					return \'hi $$x\' + "/" + greet();
				}
			}');
		success("Letter.run()", ["macro_run[0]=hi sea/stone"]);
	}

	static function restAliases():Void {
		File.saveContent(root + "/Parcel.hx", 'import haxe.macro.Expr;
			typedef ExprRest = haxe.Rest<Expr>;
			class Parcel {
				public static macro function legacy(items:haxe.extern.Rest<Expr>):Expr {
					if (items.toArray().length != 2) throw "legacy rest";
					return items[0];
				}
				public static macro function custom(items:ExprRest):Expr {
					if (items.toArray().length != 2) throw "custom rest";
					return items[1];
				}
			}');
		File.saveContent(root + "/Beacon.hx", 'class Beacon {
			static function main() {
				Parcel.legacy(3, 5);
				Parcel.custom(3, 5);
			}
		}');
		success(null, ["expr_macros_expanded=2"]);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	static function restCalls():Void {
		File.saveContent(root + "/Bundle.hx", 'class Bundle {
			public var text:String;
			public function new(?label:String = "tag", ...nums:Int) {
				text = label + ":" + nums.toArray().join(",");
			}
			static function helper(?label:String = "tag", ...nums:Int):String {
				return label + ":" + nums.toArray().join(",");
			}
			static function relay(...tail:Int):String {
				var parts = "";
				for (i => v in tail) parts += i + "=" + v;
				return helper("a", ...tail) + "/" + new Bundle("b", ...tail).text + "/" + parts + "/" + tail.toString();
			}
			public static function run():String {
				var n = 3;
				var nums = [n++, n++];
				var r = haxe.Rest.of(nums);
				var s:haxe.Rest<Int> = [6, 7];
				var view:haxe.Rest<Int> = nums;
				nums[0] = 8;
				if (r[0] != 8 || view.toArray()[0] != 8 || s.toArray()[0] != 6) throw "Rest.of shares its array";
				nums[0] = 3;
				final callback = helper;
				if (callback(1) != "tag:1") throw "function binding";
				if (helper(null,1,2) != "tag:1,2" || new Bundle(null,1,2).text != "tag:1,2") throw "default";
				return helper(1) + "/" + new Bundle(2).text + "/" + relay(...nums) + "/" + helper("c", ...r)
					+ "/" + new Bundle("d", ...s).text + "/" + helper("e"+n++, ...[n++, n++]);
			}
		}');
		success("Bundle.run()", ["macro_run[0]=tag:1/tag:2/a:3,4/b:3,4/0=31=4/[3,4]/c:3,4/d:6,7/e5:6,7"]);
		File.saveContent(root + "/BrokenSpread.hx", 'class BrokenSpread {
			static function consume(...values:Int):Int return values.length;
			static function dormant():Int return consume(...missing);
			public static function run():String return "entered";
		}');
		final bad = compile("BrokenSpread.run()");
		if (bad.code != 2
			|| !bad.log.contains("BrokenSpread.dormant: No compatible method signature for consume")
			|| bad.log.contains("entered"))
			throw "Expected unresolved spread operand\n" + bad.log;
		File.saveContent(root + "/Overlap.hx", 'class Overlap {
			static function helper(?label = "tag", ...nums:Int) return label + ":" + nums.toArray().join(",");
			public static function run() return helper(1, 2);
		}');
		final overlap = compile("Overlap.run()");
		if (overlap.code != 2 || !overlap.log.contains("No compatible method signature for helper"))
			throw "Expected the first of two arguments to require a label\n" + overlap.log;
	}

	static function restValues():Void {
		File.saveContent(root + "/Publish.hx", 'import haxe.macro.Context;
			import haxe.macro.ExprTools;
			class Publish {
				static function data(...tail:Int):String {
					var node = macro $$v{tail};
					if (Context.signature(tail) != Context.signature([2, 5])) throw "signature";
					return haxe.Json.stringify(tail) + "/" + haxe.Serializer.run(tail) + "/" + ExprTools.toString(node)
						+ "/" + ExprTools.toString(Context.makeExpr(tail, Context.currentPos()));
				}
				public static function run():String return data(2, 5);
			}');
		success("Publish.run()", ["macro_run[0]=[2,5]/ai2i5h/[2, 5]/[2, 5]"]);
	}

	/** A language trace has no callable binding. Its arguments still need
		ordinary validation, even in methods that never run. */
	static function languageTrace():Void {
		File.saveContent(root + "/Chime.hx", 'import haxe.macro.Context;
			class Chime {
				public static function ring():String {
					var count = 4;
					trace("bronze", count++, count++);
					if (Context.getMessages().length != 0) throw "trace became a diagnostic";
					return Std.string(count);
				}
			}');
		success("Chime.ring()", ["Chime.hx:5: bronze,4,5", "macro_run[0]=6"]);
		for (statement in ["trace(missingTone)", "missingTone(1)", "trace()", "var captured = trace"]) {
			File.saveContent(root + "/Silent.hx", 'class Silent {
				static function unused():Void { $statement; }
				public static function ring():String return "entered";
			}');
			final invalid = compile("Silent.ring()");
			final name = statement.contains("missingTone") ? "missingTone" : "trace";
			if (invalid.code != 2 || !invalid.log.contains("Silent.unused") || !invalid.log.contains('unresolved name `$name`'))
				throw 'Expected unresolved $statement in a sibling method\n${invalid.log}';
		}
	}

	/** Only read() supplies the key for layers. It must see the record that
		shape() writes later in source order, before either map is allocated. */
	static function genericStorage():Void {
		File.saveContent(root + "/Weave.hx", 'import haxe.macro.Context;
			import haxe.macro.Expr;
			enum ThreadKey { Layer(n:Int); }
			class Weave {
				static final lengths = new Map();
				static final depths = new Map();
				static final cache = new Map();
				static final labels = new Map();
				static final layers = new Map();
				static function read(w:Int):Int {
					final row = depths[w];
					layers[row.layer] = row.depth;
					return row.depth;
				}
				public static macro function shape():ComplexType {
					final width = switch Context.getLocalType() {
						case TInst(_, args): args.length;
						default: -1;
					}
					if (!lengths.exists(width)) lengths[width] = fresh();
					final bin = lengths[width];
					bin.colors = ["indigo"];
					if (width != 2 || bin.colors[0] != "indigo") throw "missing";
					depths[width] = {depth: 7, layer: ThreadKey.Layer(width)};
					if (read(width) != 7) throw "early reader";
					if (!Std.isOfType(layers, haxe.ds.EnumValueMap)) throw "wrong enum storage";
					var count = 0;
					for (k in lengths.keys()) {
						if (k + 1 != 3 || k - 1 != 1) throw "non-integer key";
						count++;
					}
					if (count != 1 || !Std.isOfType(lengths, haxe.ds.IntMap) || Std.isOfType(lengths, haxe.ds.StringMap))
						throw "wrong integer storage";
					final first = {};
					final second = {};
					cache[first] = "one";
					cache[second] = "two";
					if (!Std.isOfType(cache, haxe.ds.ObjectMap)) throw "wrong object storage";
					if (cache[first] != "one" || cache[second] != "two") throw "lost key identity";
					labels["blue"] = width;
					if (labels["blue"] != 2 || !Std.isOfType(labels, haxe.ds.StringMap)) throw "wrong string storage";
					Context.onGenerate(function(_) {
						if (!lengths.exists(2)) throw "lost storage";
					});
					return macro : String;
				}
				static function fresh() return {colors: [], depth: 0};
			}');
		File.saveContent(root + "/Beacon.hx", 'class Beacon {
				static function main() { var sample:Ribbon<Int, String>; }
			}
			@:genericBuild(Weave.shape()) class Ribbon<Rest> {}');
		success(null, ["macro_interp_build=loaded", "hook_onGenerate[0]=ok"]);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
		File.saveContent(root + "/Loose.hx", 'class Loose {
			static function send(label:String):String return label;
			static function unused():String return send(unresolvedLabel);
			public static function run():String return "entered";
		}');
		final rejected = compile("Loose.run()");
		if (rejected.code != 2 || !rejected.log.contains("retained parameter: unknown -> primitive:String"))
			throw 'Expected an unproved argument to be rejected\n${rejected.log}';
	}

	/** Resolve catch filters while the loader still owns their type handles. */
	static function catchFilters():Void {
		File.saveContent(root + "/Filters.hx", 'import haxe.macro.Context;
			abstract Label(String) {}
			abstract Ticket(Int) {}
			abstract Seal<T>(T) {}
			class Filters {
				public static function run():String {
					var log = "";
					try Context.parse("var =", Context.currentPos()) catch (text:String) log = "wrong" catch (error:Any) {
						log = Type.getClassName(Type.getClass(error));
					}
					try throw "blue" catch (n:Ticket) log += "/wrong" catch (s:Label) log += "/label" catch (e:Any) log += "/wrong";
					try throw 7 catch (s:Label) log += "/wrong" catch (n:Ticket) log += "/ticket";
					try throw true catch (n:UInt) log += "/wrong" catch (b:Seal<Bool>) log += "/seal";
					try throw -2 catch (n:UInt) log += "/word";
					try throw null catch (n:Null<Int>) log += "/wrong" catch (e:Any) log += "/empty";
					return log;
				}
			}');
		success("Filters.run()", ["macro_run[0]=haxe.macro.Error/label/ticket/seal/word/empty"]);
	}

	/** Only physical slots and methods survive in the instance list. A
		repeated override appears once, and static fields stay on their owner. */
	static function fieldLists():Void {
		File.saveContent(root + "/Inventory.hx", 'class Shelf {
			public static var size = 4;
			public var stock:Int;
			public var tag(default,null):String;
			public var locked(default,never):Bool;
			@:isVar public var backed(get,never):Int;
			function get_backed():Int return backed;
			public var local(get,null):Int;
			function get_local():Int return local;
			public var total(get,never):Int;
			function get_total():Int return stock;
			public var price(get,set):Int;
			function get_price():Int return stock;
			function set_price(n:Int):Int return stock = n;
			public function new() {}
			public function read():Int return 1;
		}
		class Rack extends Shelf {
			var rack:Int;
			override public function read():Int return 2;
		}
		class Inventory extends Rack {
			public var code:String;
			override public function read():Int return 3;
			public static function run():String {
				if (Type.getInstanceFields(null) != null || Type.getClassFields(null) != null) throw "null class";
				var names = Type.getInstanceFields(Inventory);
				names.sort(function(a:String, b:String) return a < b ? -1 : a > b ? 1 : 0);
				return names.join(",") + "/" + Type.getClassFields(Inventory).join(",");
			}
		}');
		success("Inventory.run()", [
			"macro_run[0]=backed,code,get_backed,get_local,get_price,get_total,local,locked,rack,read,set_price,stock,tag/run"
		]);
	}

	/** Both views of a shared module see the caller. Only the target expands
		the calls, consuming the literal spelling before interpolation. */
	static function sharedLiterals():Void {
		File.saveContent(root + "/Beacon.hx", 'class Beacon {
			static function main() {
				inspect(\'rose$$shade\', [\'rose$$shade\'], {\'leaf$$shade\': \'rose$$shade\'});
				fold(\'rose$$shade\', [\'rose$$shade\'], {\'leaf$$shade\': \'rose$$shade\'});
			}
			static macro function inspect(x, parts, palette) {
				if (!x.expr.match(EConst(CString("rose$$shade", SingleQuotes)))) throw "scalar syntax";
				if (!parts.expr.match(EArrayDecl([{expr:EConst(CString("rose$$shade", SingleQuotes))}]))) throw "array syntax";
				if (!palette.expr.match(EObjectDecl([{field:"leaf$$shade",expr:{expr:EConst(CString("rose$$shade", SingleQuotes))}}]))) throw "object syntax";
				return macro true;
			}
			static macro function fold(x:String, parts:Array<String>, palette:{}) {
				if (x != "rose$$shade" || parts[0] != x || Reflect.field(palette, "leaf$$shade") != x) throw "literal values";
				return macro true;
			}
		}');
		success(null, ["expr_macros_expanded=2"]);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	/** A typed consumer needs the expansion's result, even though the
		interpreter indexes the instance macro as a static entry point. */
	static function sharedReceiver():Void {
		File.saveContent(root + "/Beacon.hx", 'abstract Ticket<T>(Int) {
			public function new(n:Int) this = n;
			public macro function label(receiver) {
				var kind = haxe.macro.Context.typeof(receiver);
				var text = haxe.macro.TypeTools.toString(kind);
				if (text != "Ticket<Bool>") throw text;
				return macro $$v{text};
			}
		}
		class Beacon {
			static function accept(text:String):String return text;
			static function main() {
				var item = new Ticket<Bool>(18);
				accept(item.label());
			}
		}');
		success(null, ["expr_macros_expanded=1"]);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	/** A nested call fails only if reached. Its type must still allow a
		consumer to use the result as a record or a callable in target code. */
	static function sharedResults():Void {
		File.saveContent(root + "/Beacon.hx", 'class Beacon {
			static macro function produce() return macro {stamp:() -> "etched"};
			static macro function provide() return macro (i:Int) -> i * 2;
			static function read(s:String) return s;
			static function twice(n:Int) return n;
			static function main() {
				final row = produce();
				read(row.stamp());
				twice(provide()(6));
			}
		}');
		success(null, ["expr_macros_expanded=2"]);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	/** Only the declaring module knows the result names. The executable
		copy must type the call as an unconstrained failure in both callers. */
	static function sharedResultScopes():Void {
		File.saveContent(root + "/ParcelMaker.hx", 'private typedef Parcel = { code:Int };
			class ParcelMaker {
				public static macro function pack():haxe.macro.Expr.ExprOf<Parcel> return macro {code: 4};
			}');
		File.saveContent(root + "/Dispatch.hx", 'class Dispatch {
			static macro function echo<T>(arg:haxe.macro.Expr.ExprOf<T>):haxe.macro.Expr.ExprOf<T> return arg;
			static function local():Int {
				final item = echo({code: 3});
				return item.code;
			}
			static function remote():Int {
				final item = ParcelMaker.pack();
				return item.code;
			}
			public static function check():String {
				var a = "missed";
				var b = "missed";
				try local() catch (e:String) a = e;
				try remote() catch (e:String) b = e;
				return a + "/" + b;
			}
		}');
		success("Dispatch.check()", ["macro_run[0]=macro-in-macro/macro-in-macro"]);
	}

	/** Aliases and repeated method reads keep identity even when the
		receiver has the same fields as a second, independent allocation. */
	static function referenceComparison():Void {
		File.saveContent(root + "/Badge.hx", "enum Badge { Marked(n:Int); }");
		File.saveContent(root + "/Ledger.hx", 'class Ledger {
			final code:Int;
			public function new(n:Int) code = n;
			public function read():Int return code;
			static function first():Int return 1;
			static function second():Int return 1;
			public static function check():String {
				final row = new Ledger(2);
				final other = new Ledger(2);
				final obj = {code: 2};
				final items = [1];
				final tag = Badge.Marked(6);
				final charAt = "a".charAt;
				return [
					Reflect.compare(row, other), Reflect.compare(row, row),
					Reflect.compare(row.read, other.read), Reflect.compare(row.read, row.read),
					Reflect.compare(obj, {code: 2}), Reflect.compare(obj, obj),
					Reflect.compare(items, [1]), Reflect.compare(items, items),
					Reflect.compare(tag, Badge.Marked(6)), Reflect.compare(tag, tag),
					Reflect.compare(first, second), Reflect.compare(first, first),
					Reflect.compare(Math.round, Math.round), Reflect.compare(charAt, charAt)
				].join("/");
			}
			public static function opaque():String return Std.string(Reflect.compare("a".charAt, "b".charAt));
		}');
		success("Ledger.check()", ["macro_run[0]=-1/0/-1/0/-1/0/-1/0/-1/0/-1/0/0/0"]);
		final result = compile("Ledger.opaque()");
		if (result.code != 2 || !result.log.contains("Opaque callback identity is unavailable"))
			throw 'Expected opaque callback diagnostic\n${result.log}';
	}

	static function sharedFailures():Void {
		for (body in [
			"var take = function(s:String) return s; take('snow$absent')" => "unresolved name `absent`",
			"take(unknown); trace('snow$absent')" => "unresolved name `absent`",
			"accept(73)" => "No compatible method signature for accept",
			"accept(other.label())" => "retained parameter"
		].keyValueIterator()) {
			File.saveContent(root
				+ "/Dual.hx", 'class Dual {
				static macro function take(x) return macro "ok";
				static function accept(s:String):String return s;
				static function unused() { '
				+ body.key
				+ '; }
				public static function enter():String return "entered";
			}');
			final invalid = compile("Dual.enter()");
			if (invalid.code != 2 || !invalid.log.contains("Dual.unused") || !invalid.log.contains(body.value))
				throw "Expected rejection of " + body.key + "\n" + invalid.log;
		}
		File.saveContent(root + "/Dual.hx", 'class Dual {
			static macro function take(x) return macro "ok";
			public static function enter():String {
				try take(throw "argument evaluated") catch (e:String) return e;
				return "missed";
			}
		}');
		success("Dual.enter()", ["macro_run[0]=macro-in-macro"]);
	}

	/** An abstract can expose multiple constructor signatures even when only
		one body can be emitted by the legacy backend. Check both arity bounds. */
	static function abstractConstructors():Void {
		File.saveContent(root + "/Bin.hx", 'abstract Bin<T>(Array<T>) {
			extern overload public inline function new(n:Int) this = [];
			extern overload public inline function new(n:Int, token:T):Bin<T> this = [token];
		}');
		File.saveContent(root + "/Factory.hx", 'class Factory {
			public static macro function make() return macro new Bin<String>(3, "iris");
		}');
		File.saveContent(root + "/Beacon.hx", 'class Beacon {
			static function main() {
				final first = new Bin<String>(8);
				final second = Factory.make();
			}
		}');
		final ok = compile();
		if (ok.code != 0 || !ok.log.contains("expr_macros_expanded=1") || !ok.log.contains("stage3=no_emit_ok"))
			throw ok.log;
		for (args in ["", '3, "iris", true']) {
			File.saveContent(root + "/Beacon.hx", 'class Beacon { static function main() { new Bin<String>($args); } }');
			final rejected = compile();
			if (rejected.code != 2 || !rejected.log.contains("Could not find a suitable overload"))
				throw 'Expected constructor overload rejection for ($args)\n${rejected.log}';
		}
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	/** Macro results still pass through generic call replay and property lowering. */
	static function expandedCalls():Void {
		File.saveContent(root + "/Labels.hx", 'class Labels {
			@:isVar public var tag(get, set):String;
			function get_tag() return tag;
			function set_tag(value) return tag = value.toLowerCase();
			public function new() tag = "B";
		}');
		File.saveContent(root + "/MakeLabels.hx", 'class MakeLabels {
			public static macro function make() return macro {
				final labels = new Labels();
				final empty = new haxe.ds.Vector(0);
				empty.map(function(item) { throw "empty"; return null; });
				final items = new haxe.ds.Vector(1);
				items[0] = 7;
				final marked = items.map(i -> labels.tag + i);
				marked[0];
			};
		}');
		File.saveContent(root + "/Beacon.hx", 'class Beacon { static function main() { final label:String = MakeLabels.make(); } }');
		final ok = compile();
		if (ok.code != 0 || !ok.log.contains("expr_macros_expanded=1") || !ok.log.contains("stage3=no_emit_ok"))
			throw ok.log;
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	/** A core name in an applied hint must resolve to the same identity as
		the parsed type, independently of whether its declaration was loaded. */
	static function standardArguments():Void {
		final scope:TyTypeDeclaration.TyTypeResolutionContext = {
			modulePath: "Sample",
			filePath: "Sample.hx",
			packagePath: "",
			directives: [],
			parameters: [],
			position: HxPos.unknown()
		};
		final catalog = new TyTypeDeclarationCatalog();
		function declare(path:String, owner:String):Void {
			catalog.add(new TyTypeDeclaration({
				canonicalName: path,
				visibility: Public,
				kind: Nominal(new TyNominalTypeId(path)),
				context: {
					modulePath: owner,
					packagePath: "",
					directives: [],
					parameters: [],
					filePath: owner + ".hx",
					position: scope.position
				}
			}));
		}
		declare("Array", "Array");
		function resolve(arg:String):TyType
			return new TyTypeUseResolution(catalog).resolve(TyType.fromHintText("Array<" + arg + ">"), scope).getType();
		for (name in ["Int", "Float", "Bool", "Void", "Null", "Dynamic"]) {
			final short = resolve(name == "Null" ? "Null<Int>" : name);
			for (loaded in [false, true]) {
				if (loaded)
					declare("StdTypes." + name, "StdTypes");
				for (prefix in ["StdTypes.", "std.StdTypes."]) {
					final qualified = resolve(prefix + name + (name == "Null" ? "<StdTypes.Int>" : ""));
					if (short.getSemanticKey() != qualified.getSemanticKey()
						|| TyAssignmentCompatibility.classify(short, qualified, Strict) != Compatible
						|| TyAssignmentCompatibility.classify(qualified, short, Strict) != Compatible)
						throw 'Core identity differs for $prefix$name (loaded=$loaded)';
				}
			}
		}
		scope.directives.push(HxModuleDirective.aliasImport("StdTypes.Int", "Whole"));
		if (resolve("Whole").getSemanticKey() != resolve("Int").getSemanticKey())
			throw "imported core type lost its identity";
		declare("custom.StdTypes.Int", "custom.StdTypes");
		scope.directives.push(HxModuleDirective.wildcardImport("custom"));
		final shadow = resolve("StdTypes.Int");
		if (shadow.getSemanticKey() != resolve("custom.StdTypes.Int").getSemanticKey()
			|| TyAssignmentCompatibility.classify(shadow, resolve("Int"), Strict) == Compatible
			|| resolve("std.StdTypes.Int").getSemanticKey() != resolve("Int").getSemanticKey())
			throw "a shadowed module must not replace the root core type";
		scope.directives.pop();
		if (!resolve("StdTypes.Single").hasUnresolvedComponent() || !resolve("Single").hasUnresolvedComponent())
			throw "Single must require a platform declaration";
		declare("StdTypes.Single", "StdTypes");
		if (resolve("Single").getSemanticKey() != resolve("StdTypes.Single").getSemanticKey())
			throw "Declared Single must resolve through StdTypes";
		declare("divergent.Int", "divergent.Int");
		for (other in [
			"divergent.Int",
			"StdTypes.Float",
			"StdTypes.Bool",
			"StdTypes.Single",
			"StdTypes.String"
		])
			if (TyAssignmentCompatibility.classify(resolve(other), resolve("Int"), Strict) == Compatible)
				throw 'Unexpected invariant array conversion to $other';
	}

	/** Exercise the fallback itself, including paths that a fully populated
		index would have resolved before asking for a constructor diagnostic. */
	static function constructorScope():Void {
		final path = "Capsule.hx";
		final parsed = ParserStage.parse("class Capsule { public function new() {} }", path);
		final index = TyperIndex.build([new ResolvedModule("Capsule", path, parsed)]);
		final context = new TyperContext(index, path, "Capsule", "", [], "Capsule");
		final types = new hxhx.macro.MacroTypeServices(context, null, path);
		final wire = new hxhxmacrohost.MacroTypeWire(_ -> throw "unexpected wire call");
		final views = new hxhx.macro.HxhxMacroInterpTypeViews(wire);
		types.interpreterTypes = {checkConstructor: (e, ctx) -> views.checkConstructor(e, ctx), abstractValue: t -> views.abstractValue(t)};
		final scope:hxhx.macro.MacroTypeServices.MacroConstructorScope = {
			context: context,
			parameters: [new TyTypeParameterId("method:Capsule#static#make", 0, "T")]
		};
		views.checkConstructor(macro new T(), scope);
		views.checkConstructor(macro new Capsule.Capsule(), scope);
		views.checkConstructor(macro untyped new MissingHull(), scope);
		final missing = macro new MissingHull();
		final failure = hxhxmacrohost.MacroContextWire.failureOf(types.typeof(missing));
		if (failure.kind != hxhxmacrohost.MacroContextWire.ERROR
			|| failure.message != "Type not found : MissingHull"
			|| failure.position == null
			|| failure.position.min != missing.pos.min
			|| failure.position.max != missing.pos.max)
			throw "expected a positioned constructor error on the wire";
	}

	/** A type value is a typedef of a statics record. Following its enclosing
		Class must leave it nested. A real abstract instance has different rules. */
	static function contextTypes():Void {
		File.saveContent(root + "/Parcel.hx", 'abstract Parcel<T>(Array<T>) {
			public inline function new(item:T) this = [item];
		}');
		File.saveContent(root + "/Inspect.hx", 'import haxe.macro.Context;
			import haxe.macro.TypeTools;
			import haxe.macro.Type;
			class Inspect {
				public static macro function inspect() {
					for (expr in [macro Type.getClass(new MissingHull()), macro new Array<MissingHull>()]) {
						var missing = false;
						try {
							Context.typeof(expr);
						} catch (e:haxe.macro.Expr.Error) {
							missing = e.message == "Type not found : MissingHull";
						}
						if (!missing) throw "expected missing constructor type";
					}
					var names = ["Abstract<Int>", "Abstract<Float>", "Abstract<Bool>"];
					var ordinal = 0;
					for (expr in [macro Type.getClass(Int), macro Type.getClass(Float), macro Type.getClass(Bool)]) {
						var t = Context.typeof(expr);
						for (item in [t, Context.follow(t), TypeTools.follow(t), Context.followWithAbstracts(t)]) {
							switch item {
								case TAbstract(owner, [TType(label, [])]):
									if (owner.get().name != "Class") throw "wrong owner";
									var name = label.get().name;
									if (name != names[ordinal] || TypeTools.toString(item) != "Class<" + name + ">") throw "wrong nested alias";
								case _: throw "lost nested alias";
							}
						}
						ordinal++;
					}
					final raw = Context.typeof(macro Int);
					final statics = Context.follow(raw);
					switch statics {
						case TAnonymous(record):
							switch record.get().status {
								case AAbstractStatics(owner):
									if (owner.get().name != "Int") throw "wrong statics owner";
								case _: throw "wrong statics";
							}
						case _: throw "expected statics";
					}
					if (Context.unify(statics, Context.follow(Context.typeof(macro Float)))
						|| Context.unify(Context.typeof(macro {a: 1}), statics)
						|| !Context.unify(statics, raw)) throw "lost abstract identity";
					final wrapped = TypeTools.map(Context.getType("Array"), _ -> statics);
					if (TypeTools.toString(wrapped) != "Array<{ AbstractStatics Int }>"
						|| TypeTools.toString(Context.follow(wrapped)) != "Array<{ AbstractStatics Int }>")
						throw "lost nested statics";
					final mono = Context.makeMonomorph();
					if (!Context.unify(mono, raw)) throw "cannot bind type value";
					final nullable = TypeTools.map(Context.getType("Null"), _ -> raw);
					if (TypeTools.toString(Context.follow(mono, true)) != "Abstract<Int>"
						|| TypeTools.toString(Context.follow(nullable, true)) != "Null<Abstract<Int>>")
						throw "follow once went too far";
					for (indirect in [mono, nullable])
						if (TypeTools.toString(Context.follow(indirect, false)) != "{ AbstractStatics Int }"
							|| TypeTools.toString(Context.followWithAbstracts(indirect, false)) != "{ AbstractStatics Int }")
							throw "follow stopped at statics alias";
					Context.typeof(macro new haxe.ds.Vector.Vector(3));
					Context.typeof(macro untyped new Parcel.Parcel<Bool>(true));
					final instance = Context.typeof(macro new Parcel<Bool>(false));
					if (TypeTools.toString(Context.follow(instance)) != "Parcel<Bool>"
						|| TypeTools.toString(TypeTools.follow(instance)) != "Parcel<Bool>"
						|| TypeTools.toString(Context.followWithAbstracts(instance)) != "Array<Bool>")
						throw "wrong abstract instance";
					return macro 42;
				}
			}');
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() { final value = Inspect.inspect(); } }");
		final ok = compile();
		if (ok.code != 0 || !ok.log.contains("stage3=no_emit_ok") || ok.log.contains("macro_context_unsupported="))
			throw ok.log;
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	/** Select by the receiver's target type and pass its syntax to the macro; ordinary later providers keep priority. */
	static function primitiveExtensions():Void {
		function program(directive:String, body:String, metadata:String = ""):Void {
			final dev = 'private class Device { $metadata public static macro function amplify(level:ExprOf<Int>) return macro ($$level * 7); }';
			final other = 'class Other { public static function amplify(level:Int) return "ordinary"; }';
			final mainCls = 'class Beacon { static function main() { #if !macro $body #end } function amplify() return 95; } function amplify() return 37;';
			File.saveContent(root + "/Beacon.hx", 'using Beacon.Device;\n$directive\n$dev\n$other\n$mainCls');
		}
		program("", "final volume:Int = 6.amplify();");
		success(null, ["expr_macros_expanded=1", "macro_interp_expr=loaded"]);
		program("using Beacon.Other;", "final label:String = 6.amplify();");
		success(null, ["expr_macros_expanded=0"]);
		for (entry in [
			{call: "false.amplify()", metadata: "", error: "Bool has no field amplify"},
			{call: "6.amplify()", metadata: "@:noUsing", error: "Int has no field amplify"},
			{call: "6.noSuchMethod()", metadata: "", error: "Int has no field noSuchMethod"}
		]) {
			program("", entry.call + ";", entry.metadata);
			final rejected = compile();
			if (rejected.code == 0 || !rejected.log.contains("expr_macros_expanded=0") || !rejected.log.contains(entry.error))
				throw "ineligible macro extension\n" + rejected.log;
		}
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	/** Check opted-out methods, visible extensions, open/partial generic receivers, Dynamic extensions, and callable fields through body replay. */
	static function ordinaryReceiverCalls():Void {
		final dynExt = 'class DynExt { public static function inspect(d:Dynamic):Int return 1; }';
		final reader = 'class Reader { public var isEof:()->Bool; public var trim:()->String; public function new() { isEof = () -> true; trim = () -> "kept"; } }';
		final main = 'class Beacon { static function read(c) return c.isEof(); static function unchecked() { untyped 6.isEof(); untyped 6.trim(); } '
			+ 'static function main() { final inferred:Bool = read({isEof: () -> true}); final hasOne:Bool = [].has(1); '
			+ 'final late:Dynamic = {isEof: () -> true, trim: () -> "dyn"}; late.isEof(); late.trim(); final tag:Int = late.inspect(); '
			+ 'final declared:Bool = new Reader().isEof(); final text:String = new Reader().trim(); } }';
		File.saveContent(root + "/Beacon.hx", 'using StringTools;\nusing Lambda;\nusing Beacon.DynExt;\n$dynExt\n$reader\n$main');
		final result = compile();
		if (result.code != 0 || !result.log.contains("stage3=no_emit_ok"))
			throw "ordinary calls under using\n" + result.log;
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
	}

	static function main():Void {
		FileSystem.createDirectory(root);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
		Sys.putEnv("PATH", "");
		ordinaryReceiverCalls();
		primitiveExtensions();
		abstractConstructors();
		expandedCalls();
		standardArguments();
		constructorScope();
		contextTypes();
		referenceComparison();
		sharedResultScopes();
		sharedLiterals();
		sharedReceiver();
		sharedResults();
		sharedFailures();
		catchFilters();
		fieldLists();
		languageTrace();
		genericStorage();
		formatLiterals();
		restCalls();
		restValues();
		restAliases();
		variadicSyntax();
		variadicHelpers();
		misplacedArrow();
		maps();
		helpers();
		forbiddenFiles();
		memoryFiles();
		fileProvider();
		filesystem();
		fileExpression();
		intervals();
		bulkReads();
		inherited();
		environment();
		diagnostics();
		packets();
		extractors();
		bindings();
		quotations();
		repeatedSubject();
		rejected();
		Sys.println("M14Stage3MacroInterpUpstreamParityTest OK");
	}
}
