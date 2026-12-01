class Main {
	static function main() {
		#if ocaml
		final rawStr = cast untyped __ocaml__("\"hello\"");
		final rawStrForIs = cast untyped __ocaml__("\"world\"");
		final rawStrForTypeOf = cast untyped __ocaml__("\"typed\"");
		#else
		final rawStr:Dynamic = "hello";
		final rawStrForIs:Dynamic = "world";
		final rawStrForTypeOf:Dynamic = "typed";
		#end
		Sys.println("str=" + Std.string(rawStr));
		Sys.println("is_str=" + Std.isOfType(rawStrForIs, String));
		final kind = switch (Type.typeof(rawStrForTypeOf)) {
			case TClass(c): Type.getClassName(c);
			case other: Std.string(other);
		};
		Sys.println("typeof=" + kind);

		final m:Map<String, Dynamic> = ["flag" => true, "text" => "hello", "num" => 7];
		Sys.println("map_eq="
			+ (m.get("flag") == true)
			+ ","
			+ (m.get("flag") == 1)
			+ ","
			+ (m.get("text") == "hello")
			+ ","
			+ (m.get("num") == 7));
		Sys.println("map_str=" + Std.string(m.get("flag")) + "," + Std.string(m.get("text")));
	}
}
