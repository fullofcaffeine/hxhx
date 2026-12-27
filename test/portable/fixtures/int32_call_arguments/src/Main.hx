/** Ordinary methods exercise the conversion independently of standard hex formatting. */
class IntegerCalls {
	public static function describe(value:Int, ?extra:Int):String {
		return value + ":" + (extra == null ? "absent" : Std.string(extra));
	}
}

enum abstract Label(String) from String to String {
	var Word = "word";
}

/** Retained abstract and nullable argument types must preserve their underlying values. */
class Main {
	static function checkLabel(label:String, suffix:Null<String>, expected:Bool):Void {
		if (label != "word" || (suffix != null) != expected || (expected && suffix != "text"))
			throw "The argument conversion changed a string or its null sentinel";
	}

	static function main():Void {
		final label:Label = Label.Word;
		final present:Null<Null<String>> = "text";
		final missing:Null<Null<String>> = null;
		checkLabel(label, present, true);
		checkLabel("word", missing, false);
		final bits = haxe.io.FPHelper.doubleToI64(1.0);
		Sys.println(StringTools.hex(bits.high, 8) + StringTools.hex(bits.low, 8));
		final pair = haxe.Int64.make(-1, 7);
		Sys.println(IntegerCalls.describe(pair.high, pair.low));
		final word:haxe.Int32 = -2147483648;
		Sys.println(IntegerCalls.describe(word));
	}
}
