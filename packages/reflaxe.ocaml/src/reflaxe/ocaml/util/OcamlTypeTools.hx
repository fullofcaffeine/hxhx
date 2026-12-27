package reflaxe.ocaml.util;

#if (macro || reflaxe_host)
import haxe.macro.Expr.ComplexType;
import haxe.macro.Type;
import haxe.macro.Type.TypeParameter;
#end

/**
	Fast macro-time wrappers around `haxe.macro.TypeTools`.

	Why this boundary exists:
	- In Haxe 4.3.7 Eval, `haxe.macro.TypeTools.follow(t)` always crosses the
	  macro API FFI (`Context.follow` -> `MacroApi.decode_type` ->
	  `MacroApi.encode_type`), even when `t` is already a terminal constructor
	  (`TInst`, `TEnum`, `TFun`, `TAnonymous`, `TDynamic`, `TAbstract`) or a
	  zero-parameter typedef (`TType(ref, [])`).
	- On compiler-scale inputs with large anonymous-struct typedefs (such as
	  `hxhx`'s 32-field `CppRenderScope`), millions of redundant FFI round-trips
	  allocate gigabytes of short-lived Eval heap objects and push OCaml major
	  GC marking into a multi-gigabyte slowdown.
	- `OcamlTypeTools.follow` short-circuits terminal constructors (`TInst`,
	  `TEnum`, `TFun`, `TAnonymous`, `TDynamic`, non-`Null` `TAbstract`),
	  unwraps `Null<T>` via `ref.toString() == "Null"` without decoding the full
	  `AbstractType` record, and delegates `TType`, `once=true`, and deep chains
	  (`depth >= 64`) to `haxe.macro.TypeTools.follow` so typedef decoding stays
	  in compiled OCaml and semantics remain bit-for-bit identical to Haxe 4.3.7.
**/
class OcamlTypeTools {
	#if (macro || reflaxe_host)
	/** Follows `TLazy`, bound `TMono`, `Null<T>`, and `TType` aliases identically to `haxe.macro.TypeTools.follow`. */
	public static function follow(t:Type, ?once:Bool):Type {
		if (t == null)
			return t;
		if (once == true)
			return haxe.macro.TypeTools.follow(t, true);
		var current = t;
		var depth = 0;
		while (depth < 64) {
			switch (current) {
				case TLazy(resolve):
					current = resolve();
					depth += 1;
				case TMono(ref):
					final resolved = ref.get();
					if (resolved == null)
						return current;
					current = resolved;
					depth += 1;
				case TAbstract(ref, params) if (params.length == 1):
					if (ref.toString() == "Null") {
						current = params[0];
						depth += 1;
					} else {
						return current;
					}
				case TType(_, _):
					return haxe.macro.TypeTools.follow(current);
				case _:
					return current;
			}
		}
		return haxe.macro.TypeTools.follow(t);
	}

	/** Skips macro FFI type substitution when there are zero type parameters to apply. */
	public static inline function applyTypeParameters(t:Type, typeParams:Array<TypeParameter>, concreteTypes:Array<Type>):Type {
		return typeParams.length == 0 ? t : haxe.macro.TypeTools.applyTypeParameters(t, typeParams, concreteTypes);
	}

	/** Forwards to `haxe.macro.TypeTools.followWithAbstracts`. */
	public static inline function followWithAbstracts(t:Type, ?once:Bool):Type {
		return haxe.macro.TypeTools.followWithAbstracts(t, once);
	}

	/** Forwards to `haxe.macro.TypeTools.toString`. */
	public static inline function toString(t:Type):String {
		return haxe.macro.TypeTools.toString(t);
	}

	/** Forwards to `haxe.macro.TypeTools.toComplexType`. */
	public static inline function toComplexType(t:Null<Type>):Null<ComplexType> {
		return haxe.macro.TypeTools.toComplexType(t);
	}
	#end
}
