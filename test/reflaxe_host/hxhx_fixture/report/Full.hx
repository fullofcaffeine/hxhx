package report;

import haxe.ds.IntMap;
import haxe.io.Bytes;

/** Exercise the standard library and the same inherited report without a generation filter. */
class Full {
	static function recover(value:String):String {
		try {
			throw new haxe.exceptions.NotImplementedException(value, null, null);
		} catch (error:haxe.Exception) {
			final wrapped:haxe.Exception = new haxe.ValueException(error.message);
			return wrapped.toString();
		}
	}

	static function main():Void {
		Main.run();
		final text = StringTools.trim("  data  ");
		final bytes = Bytes.ofString(text);
		final table = new IntMap<String>();
		final key = -3;
		final value = bytes.toString();
		table.set(key, value);
		Sys.println(recover(table.get(key)));
	}
}
