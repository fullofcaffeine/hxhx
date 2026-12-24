/** A pure expression keeps strict validation active without requesting native types. */
class PureOrderCase {
	public static final value = 1;
	public static final other = 2;
}

/** The initializer is a real typed reflection call that strict validation must reject first. */
class StrictOrderCase {
	public static final value = Reflect.fields({value: 1});
}

/** An otherwise unused declaration makes inventory reads visible to the boundary fixture. */
enum InventoryOrderCase {
	Value;
}

/** Multi-field class checking exact violation parity across portable/atomic and strict modes. */
class MultiFieldParityCase {
	public static function firstNative():ocaml.SurfaceMarker {
		final value:ocaml.SurfaceMarker = null;
		return value;
	}

	public static function secondAtomic():haxe.atomic.SurfaceMarker {
		final value:haxe.atomic.SurfaceMarker = null;
		return value;
	}

	public static function thirdStrict():Int {
		final inferred = "a" + 1;
		var explicitDyn:Dynamic = inferred;
		final raw:Int = cast(untyped __ocaml__("1"));
		final reflected = Reflect.fields({v: explicitDyn});
		final resolved = Type.resolveClass("MultiFieldParityCase");
		return raw + reflected.length + (resolved == null ? 0 : 1);
	}
}

/** Proves inferred `Dynamic` locals without explicit `:Dynamic` annotations are not flagged as `dynamic_var`. */
class InferredDynamicOnlyCase {
	static function dynamicSource():Dynamic {
		return "ok";
	}

	public static function checkInferred():String {
		final inferredLocal = dynamicSource();
		return Std.string(inferredLocal);
	}
}
