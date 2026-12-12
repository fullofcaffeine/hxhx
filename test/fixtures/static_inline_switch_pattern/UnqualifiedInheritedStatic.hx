class BaseTag {
	public static inline var PUB_TAG = "pub";
}

/**
	Negative control verifying Haxe 4.3.7 parity: subclasses do NOT inherit static fields into
	unqualified switch-pattern scope (only qualified `BaseTag.PUB_TAG` resolves).
**/
class UnqualifiedInheritedStatic extends BaseTag {
	static function check(s:String):Int {
		return switch (s) {
			case PUB_TAG: 1;
			case _: 0;
		};
	}

	static function main():Void {
		check("pub");
	}
}
