package hxhxmacrointerp;

/** Only ThrowSignal is visible to evaluated catch clauses. Loops and calls consume
	their own signals and propagate the rest, leaving interpreter errors untouched. */
enum MacroInterpControlKind {
	ReturnSignal(value:MacroInterpValue);
	BreakSignal;
	ContinueSignal;
	ThrowSignal(value:MacroInterpValue);
	Diagnostic(error:MacroInterpMacroError);
}

/** Throw a native exception with a fixed message so the host never formats
	a return value or walks cycles in a thrown interpreter object. */
final class MacroInterpControl extends haxe.Exception {
	public final kind:MacroInterpControlKind;

	public function new(kind:MacroInterpControlKind) {
		super("");
		this.kind = kind;
	}

	public static inline function ThrowSignal(value:MacroInterpValue):MacroInterpControl
		return new MacroInterpControl(MacroInterpControlKind.ThrowSignal(value));
}
