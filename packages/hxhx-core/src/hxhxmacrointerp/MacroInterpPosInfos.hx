package hxhxmacrointerp;

/** Portable source offsets. Only the codec crosses into compiler positions. */
typedef MacroInterpPosInfos = {
	var file:String;
	var min:Int;
	var max:Int;
}
