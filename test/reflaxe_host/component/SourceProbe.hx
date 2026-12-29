import haxe.ds.StringMap;

/** Use real parser offsets for a multibyte prefix and a token on the next line. */
class SourceProbe {
	static function main():Void {
		final prefix = "// café\n";
		final source = prefix + "class Demo {}";
		final cursor = new HxSourceOffsetCursor(source);
		final start = cursor.advance(prefix.length);
		final end = cursor.advance(prefix.length + 5);
		final range = new HxSourceRange("Demo.hx", start, end);
		final table = new StringMap<HxSourceRange>();
		final key = "class";
		table.set(key, range);
		final format = (name:String) -> table.get(name).toString();
		final out = new StringBuf();
		out.add(format(key));
		out.add(" end=");
		out.add(cursor.advance(source.length));
		try {
			cursor.advance(0);
		} catch (message:String) {
			out.add("\n");
			out.add(message);
		}
		Sys.println(out.toString());
	}
}
