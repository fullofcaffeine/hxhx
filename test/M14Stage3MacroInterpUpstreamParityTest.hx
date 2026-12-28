using StringTools;

import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/** Original source programs exercise delayed macro method loading and execution
	through the public Stage3 request, including callbacks after the loader closes. */
class M14Stage3MacroInterpUpstreamParityTest {
	static final root = ".tmp/m14_stage3_macro_interp_upstream_parity";

	static function compile(start:String):{code:Int, log:String} {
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
			"out",
			"--macro",
			start
		];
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

	/** No unresolved pattern may silently acquire wildcard behavior. */
	static function rejected():Void {
		File.saveContent(root + "/Guarded.hx", 'import haxe.macro.Context;
			class Guarded {
				public static function install() {
					Context.filterMessages(line -> switch line {
						case Info(_, _) if (Context.defined("no_log")): false;
						default: true;
					});
				}
			}');
		final result = compile("Guarded.install()");
		if (result.code != 2 || !result.log.contains("Unsupported guarded macro pattern"))
			throw 'Expected a guarded case diagnostic\n${result.log}';

		File.saveContent(root + "/BoundPayload.hx", 'class BoundPayload {
			static function sum(item:Packet):Int {
				return switch (item) {
					case Point(x, y): x + y;
					default: 0;
				}
			}
			public static function run():Int return sum(Packet.Point(3, 4));
		}');
		final bound = compile("BoundPayload.run()");
		if (bound.code != 2 || !bound.log.contains("Unsupported macro payload pattern"))
			throw 'Expected a payload binding diagnostic\n${bound.log}';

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
					return td.name + tail;
				}
				public static function run():String return inspect(Packet.Point(1, 1));
			}');
		final ambiguousClass = compile("AmbiguousClassSplice.run()");
		if (ambiguousClass.code != 2 || !ambiguousClass.log.contains("Ambiguous macro switch subject item"))
			throw 'Expected an ambiguous class-splice subject diagnostic\n${ambiguousClass.log}';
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

	static function main():Void {
		FileSystem.createDirectory(root);
		File.saveContent(root + "/Beacon.hx", "class Beacon { static function main() {} }");
		Sys.putEnv("PATH", "");
		diagnostics();
		packets();
		quotations();
		rejected();
		Sys.println("M14Stage3MacroInterpUpstreamParityTest OK");
	}
}
