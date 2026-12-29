enum Parcel {
	Word(text:String);
	Wrap(inner:Parcel, size:Int);
	Empty;
}

/** Guard retries use the next matching source row, including overlapping constructor patterns. */
class Patterns {
	static function fail<T>():T
		throw "missing";

	public static function discard(which:Bool):Void {
		if (which)
			fail();
		else
			fail();
	}

	static function unpack(value:Parcel):String {
		return switch value {
			case Wrap(Word(text), 1) if (text.length > 2): "long:" + text;
			case Wrap(Word(text), _): text;
			case Empty | Word("none"): "missing";
			case _: "other";
		};
	}

	public static function parcels():String {
		return [
			unpack(Wrap(Word("pear"), 1)),
			unpack(Wrap(Word("a"), 1)),
			unpack(Wrap(Word("plum"), 2)),
			unpack(Word("none")),
			unpack(Empty),
			unpack(Wrap(Empty, 1))
		].join("/");
	}

	static function pair(left:Parcel, right:Parcel):Bool {
		return switch [left, right] {
			case [Empty, Empty] | [Word(_), Empty]: true;
			case [Word(a), Word(b)]: a == b;
			case _: false;
		};
	}

	public static function count(values:Null<Array<Int>>):Int {
		if (values == null)
			return 0;
		var result = 0;
		for (value in values) {
			if (value == 0)
				continue;
			if (pair(Word("x"), value == 1 ? Empty : Word("y")))
				result++;
		}
		return result;
	}

	public static function guarded(input:Int, enabled:Bool):Int {
		return switch input {
			case 1 | 2 if (enabled): input;
			case _:
				final saved = input + 10;
				saved;
		};
	}
}
