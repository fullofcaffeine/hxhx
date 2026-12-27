package hxhxmacrointerp;

/** Recoverable syntax and type query failures become catchable macro values.
	Both diagnostic reporting calls abort the current macro invocation. */
class MacroInterpMacroError extends haxe.Exception {
	public final pos:MacroInterpPosInfos;
	public final fatal:Bool;

	public function new(message:String, pos:MacroInterpPosInfos, fatal:Bool) {
		super(message);
		this.pos = pos;
		this.fatal = fatal;
	}
}
