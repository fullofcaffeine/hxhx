package;

/** A nominal value without a source `toString` method. */
class DynamicStringBox {
	public final value:Int;

	public function new(value:Int) {
		this.value = value;
	}
}

class DynamicStringNamed {
	public final value:Int;

	public function new(value:Int) {
		this.value = value;
	}

	public function toString():String
		return "named:" + value;
}

class DynamicStringSubNamed extends DynamicStringNamed {
	public function new(value:Int) {
		super(value);
	}
}

interface DynamicStringToStringIface {
	public function toString():String;
}

class DynamicStringArgToString {
	public function new() {}

	public function toString(prefix:String):String
		return prefix + ":arg";
}

enum DynamicStringColor {
	Red;
	Blue(n:Int);
}

typedef DynamicStringOptAnon = Null<{a:Int}>;
abstract DynamicStringWrappedBox(DynamicStringBox) from DynamicStringBox {}
abstract DynamicStringWrappedNamed(DynamicStringNamed) from DynamicStringNamed {}
abstract DynamicStringWrappedAnon({a:Int}) from {a:Int} {}
abstract DynamicStringWrappedFn(Int->Int) from Int->Int {}
abstract DynamicStringWrappedNullBox(Null<DynamicStringBox>) from Null<DynamicStringBox> {}
abstract DynamicStringWrappedNullAnon(Null<{a:Int}>) from Null<{a:Int}> {}
abstract DynamicStringWrappedNullFn(Null<Int->Int>) from Null<Int->Int> {}
abstract DynamicStringWrappedEnum(DynamicStringColor) from DynamicStringColor {}
abstract DynamicStringWrappedNullBool(Null<Bool>) from Null<Bool> {}
abstract DynamicStringWrappedNullString(Null<String>) from Null<String> {}
abstract DynamicStringWrappedDyn(Dynamic) from Dynamic {}
