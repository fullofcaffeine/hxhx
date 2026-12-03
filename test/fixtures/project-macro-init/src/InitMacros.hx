import haxe.macro.Compiler;
import haxe.macro.Context;
import haxe.macro.Expr;

/**
	Project init macro fixture exercising CLI `--macro` execution and compiler hooks.

	- Receives constant `String` and `Int` arguments from `--macro InitMacros.init("alpha", 7)`.
	- Sets a define (`Compiler.define`) visible to conditional compilation in `Main`.
	- Defines a module (`Context.defineType`) during initialization (preserved across expr macro pass).
	- Records warnings and registers `onAfterTyping`, `onGenerate` (with `Context.filterMessages`
	  matching `enum Message`, as in upstream's Gate 1 Lite `Macro.hx`), and `onAfterGenerate`.
**/
class InitMacros {
	public static function init(label:String, count:Int):Void {
		Compiler.define("HXHX_INIT_FLAG", label + "_" + count);
		final pos = Context.currentPos();
		Context.defineType({
			pack: [],
			name: "InitGenerated",
			pos: pos,
			meta: [],
			params: [],
			isExtern: false,
			kind: TDClass(),
			fields: [
				{
					name: "describe",
					access: [APublic, AStatic],
					kind: FFun({
						args: [],
						ret: TPath({pack: [], name: "String"}),
						expr: {
							expr: EReturn({expr: EConst(CString("generated:" + label + ":" + count, DoubleQuotes)), pos: pos}),
							pos: pos
						}
					}),
					pos: pos
				}
			]
		});
		Context.warning("drop-me", pos);
		Context.warning("keep-me", pos);
		Context.onAfterTyping(function(_) {
			Context.warning("after-typing-drop", pos);
		});
		Context.onGenerate(function(_) {
			Context.filterMessages(msg -> switch msg {
				case Warning("drop-me", _): false;
				case Warning("after-typing-drop", _): false;
				case _: true;
			});
		});
		Context.onAfterGenerate(function() {
			var sawKeep = false;
			for (msg in Context.getMessages()) {
				switch msg {
					case Warning("keep-me", _):
						sawKeep = true;
					case Warning("drop-me", _):
						throw "filterMessages did not drop drop-me";
					case Warning("after-typing-drop", _):
						throw "filterMessages did not drop after-typing-drop";
					case _:
				}
			}
			if (!sawKeep)
				throw "expected keep-me warning after filterMessages";
		});
	}
}
