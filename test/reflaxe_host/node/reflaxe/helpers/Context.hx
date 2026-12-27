package reflaxe.helpers;

/**
	The pinned framework's JS context facade throws before requesting the main
	expression. Bind its host IO directly to plugin std, just as it does on eval.
**/
typedef Context = haxe.macro.Context;
