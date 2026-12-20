interface IShowable {
	public function label():String;
}

interface IWithToString {
	public function toString():String;
}

class Base implements IShowable implements IWithToString {
	public final id:Int;

	public function new(id:Int) {
		this.id = id;
	}

	public function label():String {
		return "Base#" + id;
	}

	public function toString():String {
		return "show(" + label() + ")";
	}
}

class Sub extends Base {
	public function new(id:Int) {
		super(id);
	}

	override public function label():String {
		return "Sub#" + id;
	}
}

class EmptySub extends Base {
	public function new(id:Int) {
		super(id);
	}
}

class GrandSub extends Sub {
	public function new(id:Int) {
		super(id);
	}

	override public function label():String {
		return "GrandSub#" + id;
	}
}

class OverrideSub extends Base {
	public function new(id:Int) {
		super(id);
	}

	override public function toString():String {
		return "override(" + super.toString() + ")";
	}
}

class GrandOverride extends OverrideSub {
	public function new(id:Int) {
		super(id);
	}
}

class PlainBase {
	public final id:Int;

	public function new(id:Int) {
		this.id = id;
	}
}

class PlainSub extends PlainBase {
	public function new(id:Int) {
		super(id);
	}
}

class SubAddsToString extends PlainBase {
	public function new(id:Int) {
		super(id);
	}

	public function toString():String {
		return "added#" + id;
	}
}

class StandaloneBox {
	public final id:Int;

	public function new(id:Int) {
		this.id = id;
	}

	public function toString():String {
		return "box#" + id;
	}
}

abstract WrappedBase(Base) from Base {}
abstract WrappedSub(Sub) from Sub {}

class Main {
	static function showBase(value:Base):String {
		return Std.string(value) + "|" + value;
	}

	static function showNullBase(value:Null<Base>):String {
		return Std.string(value) + "|" + value;
	}

	static function showDynamic(value:Dynamic):String {
		return Std.string(value) + "|" + value;
	}

	static function showIface(value:IShowable):String {
		return Std.string(value) + "|" + value;
	}

	static function showToStrIface(value:IWithToString):String {
		return Std.string(value) + "|" + value;
	}

	static function showPlainBase(value:PlainBase):String {
		return Std.string(value) + "|" + value;
	}

	static function main():Void {
		final base = new Base(1);
		final sub = new Sub(2);
		final emptySub = new EmptySub(20);
		final grand = new GrandSub(3);
		final ovr = new OverrideSub(4);
		final grandOvr = new GrandOverride(40);
		final plainBase = new PlainBase(5);
		final plainSub = new PlainSub(6);
		final subAdds = new SubAddsToString(7);
		final boxSome = new StandaloneBox(8);
		final boxNull:StandaloneBox = null;

		Sys.println("direct=" + Std.string(base) + "," + Std.string(sub) + "," + Std.string(emptySub) + "," + Std.string(grand) + "," + Std.string(ovr)
			+ "," + Std.string(grandOvr));
		Sys.println("interp=" + '$base,$sub,$emptySub,$grand,$ovr,$grandOvr');
		Sys.println("asBase=" + showBase(base) + "," + showBase(sub) + "," + showBase(emptySub) + "," + showBase(grand) + "," + showBase(ovr) + ","
			+ showBase(grandOvr) + "," + showBase(null));
		Sys.println("asNullBase=" + showNullBase(base) + "," + showNullBase(sub) + "," + showNullBase(grand) + "," + showNullBase(ovr) + ","
			+ showNullBase(grandOvr) + "," + showNullBase(null));
		final nullSubSome:Null<Sub> = sub;
		final nullSubNone:Null<Sub> = null;
		Sys.println("asNullSub=" + Std.string(nullSubSome) + "," + Std.string(nullSubNone));
		Sys.println("asDynamic=" + showDynamic(base) + "," + showDynamic(sub) + "," + showDynamic(emptySub) + "," + showDynamic(grand) + ","
			+ showDynamic(ovr) + "," + showDynamic(grandOvr));
		final mixed:Array<Dynamic> = [base, sub, emptySub, grand, ovr, grandOvr, subAdds, plainSub, null];
		Sys.println("arrayDyn=" + Std.string(mixed));
		Sys.println("asIface=" + showIface(base) + "," + showIface(sub) + "," + showIface(grand) + "," + showIface(ovr) + "," + showIface(grandOvr) + ","
			+ showIface(null));
		Sys.println("asToStrIface=" + showToStrIface(base) + "," + showToStrIface(sub) + "," + showToStrIface(grand) + "," + showToStrIface(ovr) + ","
			+ showToStrIface(grandOvr) + "," + showToStrIface(null));
		final wrappedBase:WrappedBase = sub;
		final wrappedSub:WrappedSub = sub;
		final wrappedSubNull:WrappedSub = null;
		Sys.println("wrapped=" + Std.string(wrappedBase) + "," + Std.string(wrappedSub) + "," + Std.string(wrappedSubNull));
		Sys.println("plain=" + showPlainBase(plainBase) + "," + showPlainBase(plainSub) + "," + showPlainBase(subAdds) + "," + Std.string(subAdds) + ","
			+ showDynamic(plainSub) + "," + showDynamic(subAdds));
		Sys.println("standalone=" + Std.string(boxSome) + "," + Std.string(boxNull));
		final ex = new haxe.ValueException("boom");
		final exAsBase:haxe.Exception = ex;
		final exAsDyn:Dynamic = ex;
		Sys.println("valueException=" + Std.string(ex) + "," + Std.string(exAsBase) + "," + Std.string(exAsDyn));
	}
}
