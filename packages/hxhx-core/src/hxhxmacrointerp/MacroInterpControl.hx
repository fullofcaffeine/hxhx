package hxhxmacrointerp;

/** Only ThrowSignal is visible to evaluated catch clauses. Loops and calls consume
	their own signals and propagate the rest, leaving interpreter errors untouched. */
enum MacroInterpControl {
	ReturnSignal(value:MacroInterpValue);
	BreakSignal;
	ContinueSignal;
	ThrowSignal(value:MacroInterpValue);
	Diagnostic(error:MacroInterpMacroError);
}
