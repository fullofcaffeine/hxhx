package pkg;

class Consts {
	public static inline var FORTY_TWO = 42;
	public static inline var NEG_SEVEN = -7;
	public static inline var FOLDED_INT = (10 + 5) | (1 << 4);
	public static inline var ALIAS_INT = FORTY_TWO;
	public static inline var HALF = 1.5;
	public static inline var NEG_FLOAT = -2.5;
	public static inline var FOLDED_FLOAT = 3 / 2;
	public static inline var COERCED_FLOAT:Float = 1;
	public static inline var YES = true;
	public static inline var NO = !true;
	public static inline var BASE_STR = "baseStr";
	public static inline var ALIAS_STR = BASE_STR;
	public static inline var NULL_STR:Null<String> = null;
	public static inline var IMPORTED_ONE = "imp1";
	public static inline var IMPORTED_ALIAS = "impAlias";
	public static inline var MODE_A = "a";
	public static inline var MODE_B = "b";

	private static inline var SECRET = "secret";
	public static var MUTABLE = "mut";
	public static final NON_INLINE_FINAL = "fin";
	public static var GETTER_PROP(get, never):String;

	static function get_GETTER_PROP():String
		return "prop";
}

class WildConsts {
	public static inline var WILD_A = "wa";
	public static inline final WILD_B = "wb";
}
