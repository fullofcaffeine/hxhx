/** Repeated static calls provide distinct expressions with the same class surface. */
class BodySurfaceCases {
	public static function enumValue():OwnedSurfaceCases.PlainEnum<ocaml.SurfaceMarker> {
		final ordinary:OwnedSurfaceCases.PlainEnum<String> = OwnedSurfaceCases.PlainEnum.Value("value");
		final native:OwnedSurfaceCases.PlainEnum<ocaml.SurfaceMarker> = OwnedSurfaceCases.PlainEnum.Value(null);
		return ordinary == null ? native : native;
	}

	public static function nativeEnumValue():ocaml.SurfaceEnum<String>
		return ocaml.SurfaceEnum.Value("value");

	public static function first():Int
		return SurfaceOwner.ping() + SurfaceOwner.ping() + SurfaceOwner.ping();

	public static function second():Int
		return SurfaceOwner.ping() + SurfaceOwner.ping();

	public static function converted():Class<SurfaceOwner> {
		final owner:Class<SurfaceOwner> = SurfaceOwner;
		final nested = () -> SurfaceOwner;
		return nested() == owner ? SurfaceOwner : owner;
	}

	/** Repeated enum and abstract type-expression values exercise module-level reuse. */
	public static function moduleTypeExprs():Int {
		final e1 = OwnedSurfaceCases.PlainEnum.Value("a");
		final e2 = OwnedSurfaceCases.PlainEnum.Value("b");
		final a1 = OwnedSurfaceCases.PureAbstractStatics.value();
		final a2 = OwnedSurfaceCases.PureAbstractStatics.value();
		final n1 = OwnedSurfaceCases.NativeConstructors.Native(null);
		final n2 = OwnedSurfaceCases.NativeConstructors.Atomic(null);
		final na1 = OwnedSurfaceCases.NativeAbstractStatics.native();
		final na2 = OwnedSurfaceCases.NativeAbstractStatics.atomic();
		final b:Bool = e1 != null && e2 != null && n1 != null && n2 != null;
		final f:Float = (a1 + a2) * 1.0;
		final boxed:Null<Int> = na1 == null && na2 == null ? 1 : 0;
		return b && f >= 0.0 && boxed != null ? boxed : 0;
	}

	public static function noop():Void {}
}

/** Generic method whose name/param collide with `ocaml.SurfaceMarker`'s Ref.toString(). */
class CollidingParamCase {
	public static function ocaml<SurfaceMarker>(value:SurfaceMarker):SurfaceMarker {
		return value;
	}
}

/** Private members and inside/outside references must agree on the class-value surface. */
class SurfaceOwner {
	public static function ping():Int
		return 1;

	static function nativeMarker():ocaml.SurfaceMarker
		return null;

	public static function inside():Class<SurfaceOwner> {
		final owner:Class<SurfaceOwner> = SurfaceOwner;
		return ping() > 0 ? SurfaceOwner : owner;
	}
}
