package hxhxmacrointerp;

/** A positioned host failure. The VM only exposes a recoverable parser
	failure to macro code. Both reporting calls abort regardless of severity. */
class MacroInterpMacroError extends haxe.Exception {
	public final pos:MacroInterpPosInfos;
	public final fatal:Bool;

	public function new(message:String, pos:MacroInterpPosInfos, fatal:Bool) {
		super(message);
		this.pos = pos;
		this.fatal = fatal;
	}
}
