private class SubPos extends BasePos {
	public final extra:String;

	public function new(index:Int, line:Int, column:Int, extra:String) {
		super(index, line, column);
		this.extra = extra;
	}
}

private class OverrideSubPos extends BasePos {
	public final label:String;

	public function new(index:Int, line:Int, column:Int, label:String) {
		super(index, line, column);
		this.label = label;
	}

	override public function toString():String {
		return '$label@${line}:${column}';
	}
}

private class EmptySub extends EmptyBase {
	public final code:Int;

	public function new(tag:String, code:Int) {
		super(tag);
		this.code = code;
	}
}

private class NamedImpl implements INamed {
	final text:String;

	public function new(text:String) {
		this.text = text;
	}

	public function label():String {
		return text;
	}
}

class Factory {
	public static function makeDirect(index:Int, line:Int, column:Int, extra:String):BasePos {
		return new SubPos(index, line, column, extra);
	}

	public static function makeExplicit(flag:Bool):BasePos {
		if (flag)
			return new SubPos(2, 1, 2, "branch");
		return new OverrideSubPos(3, 2, 5, "ov");
	}

	public static function makeTernary(flag:Bool):BasePos {
		return flag ? new SubPos(4, 3, 6, "tern") : new BasePos(5, 4, 7);
	}

	public static function makeLocal():BasePos {
		final value:BasePos = new SubPos(6, 5, 8, "loc");
		return value;
	}

	public static function makeNullable(flag:Bool):Null<BasePos> {
		if (!flag)
			return null;
		return new SubPos(7, 6, 9, "opt");
	}

	public static function makeEmpty():EmptyBase {
		return new EmptySub("ok", 42);
	}

	public static function makeNamed(flag:Bool):INamed {
		if (flag)
			return new NamedImpl("early-iface");
		return new NamedImpl("tail-iface");
	}

	public static function makeViaClosure(flag:Bool):BasePos {
		final fn:Bool->BasePos = useSub -> {
			if (useSub)
				return new SubPos(8, 7, 10, "clo");
			return new OverrideSubPos(9, 8, 11, "cloOv");
		};
		return fn(flag);
	}

	public static function describe(pos:BasePos):String {
		final isSub = Std.isOfType(pos, SubPos);
		final down = Std.downcast(pos, SubPos);
		final extra = down != null ? down.extra : "-";
		return '${pos.getIndex()}:${pos.getLine()}:${pos.getColumn()}|${pos.toString()}|sub=$isSub|extra=$extra';
	}

	public static function describeEmpty(value:EmptyBase):String {
		final isSub = Std.isOfType(value, EmptySub);
		final down = Std.downcast(value, EmptySub);
		final code = down != null ? Std.string(down.code) : "-";
		return '${value.tag}|sub=$isSub|code=$code';
	}

	public static function passToArg():String {
		return describe(new SubPos(9, 3, 4, "arg"));
	}
}
