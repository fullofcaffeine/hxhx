import hxhxmacrohost.MacroContextWire as Wire;

/** In-memory peer for the native call. All request encoding and decoding uses plugin std. */
class HostPeer {
	public static var values:Map<String, String> = [];
	public static final requests:Array<String> = [];
	public static var unavailable:Null<String>;

	public static function call(request:String):String {
		final input = Wire.openRequest(request);
		final reader = input.reader;
		final response = switch (input.name) {
			case Wire.DEFINED: Wire.respondBool(values.exists(reader.string()));
			case Wire.DEFINED_VALUE: Wire.respondOptionalString(values.get(reader.string()));
			case Wire.COMPILER_DEFINE:
				if (reader.string() != "target.threaded" || reader.optionalString() != "1" || values.exists("target.threaded"))
					throw "Unexpected host mutation";
				values.set("target.threaded", "1");
				Wire.respondUnit();
			case Wire.CURRENT_POS: Wire.respondPosition({file: "host probe", min: 0, max: 0});
			case Wire.GET_TYPE:
				final name = reader.string();
				requests.push(name);
				if (name == unavailable || (name != "sys.io.Stdio" && name != "haxe.ValueException")) {
					Wire.respondError(Wire.ERROR, "Type not found");
				} else {
					// Preparation only requires successful lookup. No declaration facts are available.
					final result = Wire.response();
					result.string("TDynamic");
					result.absent();
					result.toString();
				}
			case other: throw 'Unexpected host request $other';
		};
		reader.finish();
		return response;
	}
}
