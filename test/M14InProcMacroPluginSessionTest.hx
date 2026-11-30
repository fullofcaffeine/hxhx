import hxhx.macro.InProcMacroSession;

/**
	One in-process compilation session has one active project-macro plugin, and a later load replaces
	it (haxe_ocaml-xc4n6).

	Loading a plugin clears the native registration table before Dynlink runs
	(`HxHxMacroModuleDynlink.load_and_capture`), and the session forgets the declarations of the
	earlier plugin first, so only the new plugin's declarations are callable. A project-macro pass
	that needs declarations the loaded plugin lacks reruns with one plugin for all of them.
**/
class M14InProcMacroPluginSessionTest {
	static function failureOf(action:Void->Void):String {
		try {
			action();
		} catch (error:String) {
			return error;
		}
		return "";
	}

	static function main():Void {
		final session = new InProcMacroSession();
		// Outside an OCaml-native compiler each load fails at the native loader; a second load replaces
		// the first instead of being refused.
		final first = failureOf(() -> session.loadNativeModule("first.cma", "fixture.first"));
		if (first.indexOf("OCaml-native") < 0)
			throw "first load did not reach the native loader: " + first;
		final second = failureOf(() -> session.loadNativeModule("second.cma", "fixture.second"));
		if (second.indexOf("OCaml-native") < 0)
			throw "a second plugin load did not reach the native loader: " + second;
		Sys.println("M14_INPROC_MACRO_PLUGIN_SESSION:PASS");
	}
}
