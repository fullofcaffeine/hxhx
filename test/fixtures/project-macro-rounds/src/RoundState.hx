/** Shared macro-time static state across `Builder` and `Helper` (`haxe_ocaml-xc4n6`). */
class RoundState {
	#if macro
	public static var generation:Int = 0;
	#end
}
