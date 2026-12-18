enum abstract Mime(String) {
	var Json = "application/json";
	var Text = "text/plain";
}

abstract Scheme(String) {
	public inline function new(value:String)
		this = value;
}

enum abstract Code(Int) {
	var NotFound = 404;
}

abstract Flag(Bool) {
	public inline function new(value:Bool)
		this = value;
}

abstract Ratio(Float) {
	public inline function new(value:Float)
		this = value;
}

enum abstract Toggle(Bool) {
	var On = true;
	var Off = false;
}

abstract Tagged<T>(T) from T to T {}

abstract Named(String) {
	public inline function new(value:String)
		this = value;

	public function toString():String
		return "named:" + this;
}

enum Color {
	Red;
	Blue(n:Int);
}

class Box {
	public final v:Int;

	public function new(v:Int)
		this.v = v;

	public function toString():String
		return "Box(" + v + ")";
}

class Plain {
	public final v:Int;

	public function new(v:Int)
		this.v = v;
}

typedef OptAnon = Null<{a:Int}>;
abstract WrappedBox(Box) from Box {}
abstract WrappedPlain(Plain) from Plain {}
abstract WrappedAnon({a:Int}) from {a:Int} {}
abstract WrappedFn(Int->Int) from Int->Int {}
abstract WrappedNullBox(Null<Box>) from Null<Box> {}
abstract WrappedNullPlain(Null<Plain>) from Null<Plain> {}
abstract WrappedNullAnon(Null<{a:Int}>) from Null<{a:Int}> {}
abstract WrappedNullFn(Null<Int->Int>) from Null<Int->Int> {}

abstract WrappedNullInt(Null<Int>) {
	public inline function new(value:Null<Int>)
		this = value;
}

abstract WrappedNullBool(Null<Bool>) {
	public inline function new(value:Null<Bool>)
		this = value;
}

abstract WrappedNullString(Null<String>) {
	public inline function new(value:Null<String>)
		this = value;
}

abstract WrappedEnum(Color) from Color {}
abstract WrappedNullEnum(Null<Color>) from Null<Color> {}
abstract WrappedAny(Any) from Any {}

class Main {
	static function main() {
		Sys.println("mime=" + Std.string(Json));
		Sys.println("scheme=" + Std.string(new Scheme("https")));
		Sys.println("code=" + Std.string(NotFound));
		Sys.println("flag=" + Std.string(new Flag(true)));
		Sys.println("ratio=" + Std.string(new Ratio(1.5)));
		final maybe:Null<Mime> = Text;
		Sys.println("nullable=" + Std.string(maybe));
		final missing:Null<Mime> = null;
		Sys.println("missing=" + Std.string(missing));
		final maybeCode:Null<Code> = NotFound;
		Sys.println("nullable code=" + Std.string(maybeCode));
		Sys.println("named=" + Std.string(new Named("x")));
		final on:Null<Toggle> = On;
		final off:Null<Toggle> = Off;
		Sys.println("toggle=" + Std.string(on) + "," + Std.string(off) + " interpolated=" + '$on');
		final flag:Null<Flag> = new Flag(false);
		Sys.println("nullable flag=" + Std.string(flag));
		final tagged:Tagged<Int> = 5;
		final taggedText:Tagged<String> = "five";
		Sys.println("tagged=" + Std.string(tagged) + "," + Std.string(taggedText));

		final nullBoxSome:Null<Box> = new Box(1);
		final nullBoxNone:Null<Box> = null;
		final nullPlainSome:Null<Plain> = new Plain(2);
		final nullPlainNone:Null<Plain> = null;
		Sys.println("nullClass=" + Std.string(nullBoxSome) + "," + nullBoxSome + "," + Std.string(nullBoxNone) + "," + nullBoxNone + ","
			+ Std.string(nullPlainSome) + "," + nullPlainSome + "," + Std.string(nullPlainNone) + "," + nullPlainNone);
		final nullAnonSome:Null<{a:Int}> = {a: 7};
		final nullAnonNone:Null<{a:Int}> = null;
		final optAnonSome:OptAnon = {a: 8};
		final optAnonNone:OptAnon = null;
		Sys.println("nullAnon=" + Std.string(nullAnonSome) + "," + nullAnonSome + "," + Std.string(nullAnonNone) + "," + nullAnonNone + ","
			+ Std.string(optAnonSome) + "," + optAnonSome + "," + Std.string(optAnonNone) + "," + optAnonNone);
		final fn:Int->Int = x -> x + 1;
		final fnText = Std.string(fn);
		final nullFnSome:Null<Int->Int> = fn;
		final nullFnNone:Null<Int->Int> = null;
		final nullFnSomeText = Std.string(nullFnSome);
		Sys.println("nullFn="
			+ (nullFnSomeText != "<unsupported>" && nullFnSomeText == fnText)
			+ ","
			+ (("v=" + nullFnSome) == ("v=" + fnText))
			+ ","
			+ Std.string(nullFnNone)
			+ ","
			+ nullFnNone);
		final wBox:WrappedBox = new Box(3);
		final wBoxNull:WrappedBox = null;
		final wPlain:WrappedPlain = new Plain(4);
		final wPlainNull:WrappedPlain = null;
		final wAnon:WrappedAnon = {a: 9};
		final wAnonNull:WrappedAnon = null;
		final wFn:WrappedFn = fn;
		final wFnText = Std.string(wFn);
		Sys.println("wrapped=" + Std.string(wBox) + "," + wBox + "," + Std.string(wBoxNull) + "," + Std.string(wPlain) + "," + Std.string(wPlainNull) + ","
			+ Std.string(wAnon) + "," + wAnon + "," + Std.string(wAnonNull) + "," + (wFnText != "<unsupported>" && wFnText == fnText) + ","
			+ (("v=" + wFn) == ("v=" + fnText)));
		final wNullBoxSome:WrappedNullBox = new Box(5);
		final wNullBoxNone:WrappedNullBox = null;
		final wNullPlainSome:WrappedNullPlain = new Plain(6);
		final wNullPlainNone:WrappedNullPlain = null;
		final wNullAnonSome:WrappedNullAnon = {a: 10};
		final wNullAnonNone:WrappedNullAnon = null;
		final wNullFnSome:WrappedNullFn = fn;
		final wNullFnNone:WrappedNullFn = null;
		Sys.println("wrappedNull=" + Std.string(wNullBoxSome) + "," + wNullBoxSome + "," + Std.string(wNullBoxNone) + "," + wNullBoxNone + ","
			+ Std.string(wNullPlainSome) + "," + Std.string(wNullPlainNone) + "," + Std.string(wNullAnonSome) + "," + Std.string(wNullAnonNone) + ","
			+ (Std.string(wNullFnSome) == fnText) + "," + Std.string(wNullFnNone) + "," + wNullFnNone);
		final wNullIntSome = new WrappedNullInt(11);
		final wNullIntNone = new WrappedNullInt(null);
		final wNullBoolSome = new WrappedNullBool(true);
		final wNullBoolNone = new WrappedNullBool(null);
		final wNullStrSome = new WrappedNullString("hi");
		final wNullStrNone = new WrappedNullString(null);
		final nWNullBoolSome:Null<WrappedNullBool> = wNullBoolSome;
		final nWNullBoolNone:Null<WrappedNullBool> = null;
		final nWNullStrSome:Null<WrappedNullString> = wNullStrSome;
		final nWNullStrNone:Null<WrappedNullString> = null;
		Sys.println("wrappedNullPrim=" + Std.string(wNullIntSome) + "," + Std.string(wNullIntNone) + "," + Std.string(wNullBoolSome) + ","
			+ Std.string(wNullBoolNone) + "," + Std.string(wNullStrSome) + "," + Std.string(wNullStrNone) + "," + Std.string(nWNullBoolSome) + ","
			+ Std.string(nWNullBoolNone) + "," + Std.string(nWNullStrSome) + "," + Std.string(nWNullStrNone));
		final wEnum:WrappedEnum = Blue(2);
		final wNullEnumSome:WrappedNullEnum = Red;
		final wNullEnumNone:WrappedNullEnum = null;
		final nWEnumBlue:Null<WrappedEnum> = wEnum;
		final nWEnumRed:Null<WrappedEnum> = (Red : WrappedEnum);
		final nWEnumNone:Null<WrappedEnum> = null;
		Sys.println("wrappedEnum=" + Std.string(wEnum) + "," + Std.string(wNullEnumSome) + "," + Std.string(wNullEnumNone) + "," + Std.string(nWEnumBlue)
			+ "," + Std.string(nWEnumRed) + "," + Std.string(nWEnumNone));
		final nWBoxSome:Null<WrappedBox> = wBox;
		final nWBoxNone:Null<WrappedBox> = null;
		final nWNullBoxSome:Null<WrappedNullBox> = wNullBoxSome;
		final nWNullBoxNone:Null<WrappedNullBox> = null;
		final nnBoxSome:Null<Null<Box>> = new Box(12);
		final nnBoxNone:Null<Null<Box>> = null;
		final nnColorSome:Null<Null<Color>> = Blue(9);
		final nnColorNone:Null<Null<Color>> = null;
		Sys.println("nestedNull=" + Std.string(nWBoxSome) + "," + Std.string(nWBoxNone) + "," + Std.string(nWNullBoxSome) + "," + Std.string(nWNullBoxNone)
			+ "," + Std.string(nnBoxSome) + "," + Std.string(nnBoxNone) + "," + Std.string(nnColorSome) + "," + Std.string(nnColorNone));
		final cls:Class<Box> = Box;
		final nClsSome:Null<Class<Box>> = Box;
		final nClsNone:Null<Class<Box>> = null;
		final enm:Enum<Color> = Color;
		final nEnmNone:Null<Enum<Color>> = null;
		final wAny:WrappedAny = ("any" : Any);
		final nAnySome:Null<Any> = "nany";
		final nAnyNone:Null<Any> = null;
		Sys.println("meta=" + Std.string(cls) + "," + Std.string(nClsSome) + "," + Std.string(nClsNone) + "," + Std.string(enm) + "," + Std.string(nEnmNone)
			+ "," + Std.string(wAny) + "," + Std.string(nAnySome) + "," + Std.string(nAnyNone));
	}
}
