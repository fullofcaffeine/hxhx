class Main {
	/** Haxe leaves both the inferred local and its unchecked return cast unresolved. */
	static function relay(value:Dynamic):Dynamic {
		final result = value;
		return cast result;
	}

	/** A reflective read infers an unbound local. A null check adds a nullable wrapper. */
	static function read(value:Dynamic, key:String):Dynamic {
		final result = Reflect.field(value, key);
		return result;
	}

	static function required(value:Dynamic, key:String):Dynamic {
		final result = Reflect.field(value, key);
		if (result == null)
			throw 'Missing field $key';
		return result;
	}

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
		Sys.println("relay="
			+ (relay(true) == true)
			+ ","
			+ (relay(true) == 1)
			+ ","
			+ (relay(null) == null)
			+ ","
			+ Std.string(relay("ok")));
		final record:Dynamic = {flag: true, number: 1};
		Sys.println("read="
			+ (required(record, "flag") == true)
			+ ","
			+ (read(record, "number") == true)
			+ ","
			+ (read(record, "missing") == null));
	}
}
