import utest.TestData.AccessoryName;

/**
	Verifies `case cast Array:` and `case cast haxe.ds.StringMap:` continue to work alongside
	ordinary class `static inline` constant switch patterns in the same module.
**/
class ClassValueCastAlongsideInline {
	static function kind(value:Dynamic):String {
		return switch (Type.getClass(value)) {
			case cast Array: "array";
			case cast haxe.ds.StringMap: "stringMap";
			case _: "other";
		};
	}

	static function lifecycle(name:String):String {
		return switch (name) {
			case AccessoryName.SETUP_NAME: "setup";
			case _: "plain";
		};
	}

	static function main():Void {
		Sys.println([kind([1]), kind(new haxe.ds.StringMap<Int>()), kind("x"), lifecycle("setup")].join(","));
	}
}
