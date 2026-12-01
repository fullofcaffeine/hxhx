enum Shape {
	Rect(w:Int, h:Int);
	Dot;
	Circle(r:Float);
}

class Main {
	static function describe(s:Shape):String {
		return switch (s) {
			case Rect(w, h): "rect:" + w + "x" + h;
			case Dot: "dot";
			case Circle(r): "circle:" + r;
		};
	}

	static function main() {
		final e:Dynamic = Shape;
		final s:Dynamic = Type.createEnum(e, "Rect", [4, 5]);
		final d:Dynamic = Type.createEnumIndex(e, 1);
		final dByName:Dynamic = Type.createEnum(e, "Dot");
		final c:Dynamic = Type.createEnumIndex(e, 2, [3.5]);
		Sys.println("dyn_str=" + Std.string(s) + "|" + Std.string(d) + "|" + Std.string(c));
		Sys.println("dyn_ctor=" + Type.enumConstructor(s) + "|" + Type.enumConstructor(d) + "|" + Type.enumConstructor(c));
		Sys.println("dyn_enum=" + (Type.getEnum(s) == Shape) + "," + (Type.getEnum(d) == Shape) + "," + Type.getEnumName(Type.getEnum(s)));
		Sys.println("dyn_params=" + Type.enumParameters(s).join(",") + "|" + Type.enumParameters(d).length);
		final directRect:Dynamic = Rect(4, 5);
		final directDot:Dynamic = Dot;
		Sys.println("dyn_eq=" + Type.enumEq(s, directRect) + "," + (d == directDot) + "," + (d == dByName));

		final typedEnum:Enum<Shape> = Shape;
		final ctorName = "Rect";
		final ts:Shape = Type.createEnum(typedEnum, ctorName, [6, 7]);
		final td:Shape = Type.createEnumIndex(typedEnum, 1);
		final tc:Shape = Type.createEnumIndex(typedEnum, 2, [1.5]);
		Sys.println("typed=" + describe(ts) + "|" + describe(td) + "|" + describe(tc));

		final castFromDyn:Shape = cast s;
		Sys.println("cast_dyn=" + describe(castFromDyn));

		final ev:EnumValue = Type.createEnum(e, "Rect", [8, 9]);
		Sys.println("enum_val=" + Type.enumConstructor(ev) + "|" + Std.string(ev));
	}
}
