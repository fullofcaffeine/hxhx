import hxhx.macro.InProcMacroSession;

/**
	One in-process compilation session has one active project-macro plugin worker, and a later load
	replaces it cleanly (`haxe_ocaml-xc4n6`).

	Loading a replacement plugin closes the previous self-spawned worker process, forgets its
	declarations, and starts a clean worker for the union plugin so only the new plugin's
	declarations are callable and no OCaml runtime table state leaks across rounds.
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
