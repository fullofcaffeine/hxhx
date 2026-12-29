package hxhxmacrointerp;

/** Recoverable syntax and type query failures become catchable macro values.
	Both diagnostic reporting calls abort the current macro invocation. */
class MacroInterpMacroError extends haxe.Exception {
	public var pos(get, never):MacroInterpPosInfos;
	public final fatal:Bool;
	public final text:MacroInterpValue;
	public var position:MacroInterpValue;

	/** The VM owns these values. A cause is independent of the nullable
		diagnostic array, whose identity and mutations survive repeated reads. */
	public var cause:MacroInterpValue = VNull;

	public var childErrors:MacroInterpValue = VNull;

	public function new(message:Null<String>, pos:Null<MacroInterpPosInfos>, fatal:Bool) {
		super(message);
		// A host exception may stringify null. Eval returns it unchanged.
		text = message == null ? VNull : VString(message);
		position = pos == null ? VNull : VPosition({file: pos.file, min: pos.min, max: pos.max});
		this.fatal = fatal;
	}

	/** Only an uncaught diagnostic needs concrete reporting offsets. */
	function get_pos():MacroInterpPosInfos
		return position.match(VNull) ? {file: "", min: -1, max: -1} : MacroInterpExprCodec.unpackPosition(position);
}
