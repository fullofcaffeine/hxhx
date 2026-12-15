package reflaxe.ocaml.util;

/**
	Computes lowercase SHA-256 digests without the macro-evaluator allocation cost
	of `haxe.crypto.Sha256`.

	Why this helper exists:
	- Inside Haxe's macro evaluator, `haxe.crypto.Sha256.encode` expands each input
	  string into an integer array and emulates 32-bit addition in interpreted code.
	  Across thousands of lowered call, control, and representation records in large
	  programs such as `hxhx`, that allocation churn dominates OCaml major GC time.
	- Under `#if macro`, `reflaxe.lifecycle.MacroSha256.encode` produces the exact
	  same lowercase 64-character SHA-256 digest while processing one 64-byte block
	  at a time with native 32-bit evaluator bitwise operations.
	- Outside macro execution (such as unit fixtures running on non-macro targets),
	  this helper falls back to `haxe.crypto.Sha256.encode`.
**/
class OcamlSha256 {
	/** Returns the lowercase 64-character SHA-256 digest of `value`. **/
	public static inline function encode(value:String):String {
		#if macro
		return reflaxe.lifecycle.MacroSha256.encode(value);
		#else
		return haxe.crypto.Sha256.encode(value);
		#end
	}
}
