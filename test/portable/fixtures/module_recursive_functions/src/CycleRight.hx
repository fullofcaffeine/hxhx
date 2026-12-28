enum abstract Label(String) to String {
	final Ready = "ready";
	final Busy = "busy";
	final Done = "done";
}

typedef Counter = {
	final count:Int;
}

typedef Request = {
	> Counter,
	final label:Label;
}

enum State {
	Active;
}

abstract Status(State) from State to State {}
abstract Names(Array<String>) from Array<String> to Array<String> {}

/** Returns through the original module path, including from outside the group. */
class CycleRight {
	public static function pick(request:Request):Null<Label> {
		return request.count > 0 ? request.label : null;
	}

	public static function status(value:Status):State {
		return value;
	}

	public static function names(values:Names):Array<String> {
		return values;
	}

	public static function value(n:Int):Int {
		if (n == 0)
			return 0;
		return CycleLeft.value(n - 1) + 1;
	}
}
