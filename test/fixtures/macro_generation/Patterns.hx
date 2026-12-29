enum Parcel {
	Word(text:String);
	Wrap(inner:Parcel, size:Int);
	Empty;
	Batch(parts:Array<Parcel>);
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

	static function construct(local:Bool):Shipment {
		return local ? new Shipment({route: local ? Local : Remote("north"), service: Express}) : new Shipment({route: Direct, service: Standard});
	}

	static function nested(value:Null<Parcel>):String {
		return switch value {
			case Batch([Word("go"), Word(label)]) if (label.length > 1): label;
			case Word(label) | Wrap(Word(label), _): label;
			case _: "miss";
		};
	}

	static function flat(value:Null<Parcel>):Int {
		return switch value {
			case Wrap(_, n): n;
			case _: -1;
		};
	}

	static function complete(value:Null<Parcel>):Int {
		return switch value {
			case Wrap(_, n): n;
			case Empty | Word(_) | Batch(_): 0;
		};
	}

	static function overlap(a:Parcel, b:Parcel):String {
		return switch [a, b] {
			case [Word("x"), Empty]: "first";
			case [Word(_), Word(text)] | [Empty, Word(text)]: text;
			case _: "last";
		};
	}

	static function numbers(a:Int, b:Int):Int {
		return switch [a, b] {
			case [1, 3]: 4;
			case _: 0;
		};
	}

	static function capture(n:Null<Int>):Int {
		return switch n {
			case null: -1;
			case v = 3 if (v > 2): v;
			case x if (x == 0): 10;
			case _: 20;
		};
	}

	static function subject(xs:Array<Int>, log:Array<String>):Array<Int> {
		log.push("read");
		return xs;
	}

	static function reject(xs:Array<Int>, log:Array<String>):Bool {
		log.push("guard");
		xs[0] = 7;
		return false;
	}

	/** The guard mutates the original array after both elements were observed. */
	static function retry():String {
		final items = [1, 2];
		final log = new Array<String>();
		final got = switch subject(items, log) {
			case [n, 2] if (reject(items, log)): n + 1;
			case [m, 2]: m;
			case _: -1;
		};
		return log.join(",") + "=" + got + "/" + items[0];
	}

	public static function examples():String {
		final pair = Batch([Word("go"), Word("pear")]);
		return [
			nested(null),
			nested(pair),
			nested(Batch([Word("go")])),
			nested(Wrap(Word("a"), 1)),
			Std.string(flat(null)),
			Std.string(flat(Wrap(Empty, 4))),
			overlap(Word("x"), Empty),
			overlap(Word("b"), Word("c")),
			Std.string(numbers(1, 3)),
			Std.string(capture(null)),
			Std.string(capture(3)),
			Std.string(capture(0)),
			Std.string(capture(4)),
			Std.string(construct(true).order.route),
			Std.string(construct(false).order.service),
			retry(),
			Std.string(complete(Empty))
		].join("/");
	}
}
