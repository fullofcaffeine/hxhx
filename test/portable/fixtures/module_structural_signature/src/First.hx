/** A record passed across mutually dependent modules without changing its identity. */
typedef Item = {
	var value:Int;
	var ?label:String;
};

/** Extra fields make this an ordinary stored record, not a standard iterator pair. */
typedef Entry = {
	var key:Int;
	var value:Int;
	var label:String;
};

/** The recursive group must export the same carrier used by these function bodies. */
class First {
	/** Reflection erases the field type. The typed source fixes the element type. */
	public static function readEntries(source:{entries:Array<Entry>}):Array<Entry> {
		return checkedEntries(Reflect.field(source, "entries"));
	}

	static function checkedEntries(value:Dynamic):Array<Entry> {
		if (!Std.isOfType(value, Array))
			throw "missing entries";
		return value;
	}

	/** Arrays and nullable results preserve all fields and the original record identity. */
	public static function entries(values:Array<Entry>):Array<Entry> {
		return Second.entries(values);
	}

	public static function entry(value:Entry, present:Bool):Null<Entry> {
		return present ? value : null;
	}

	/** Nullable records keep the same reference across both recursive modules. */
	public static function maybe(item:Item, present:Bool):Null<Item> {
		return Second.maybe(item, present);
	}

	public static function hold(?item:Item):RecordHolder {
		return new RecordHolder(item);
	}

	public static function floatIdentity(value:Float):Float {
		return Second.floatIdentity(value);
	}

	public static function copy(item:Item):Item {
		return Second.copy(item);
	}

	public static function make(value:Int):Item {
		return {value: value};
	}

	public static function change(item:Item, value:Int):Void {
		item.value = value;
	}

	public static function withToken(item:Item, token:Token):Item {
		return make(item.value + token.values[0]);
	}

	/** Omitted and explicit null inputs allocate a group; supplied arrays keep their identity. */
	public static function scopes(item:Item, ?groups:Array<Array<Token>>):Array<Array<Token>> {
		return groups == null ? [[new Token(item.value)]] : Second.scopes(groups);
	}

	public static function identity(groups:Array<Array<Token>>):Array<Array<Token>> {
		return groups;
	}
}
