package sys.io;

import haxe.io.Bytes;
import js.lib.Uint8Array;

/** Synchronous file operations for the Node probe. A Buffer may share a larger backing store. */
class File {
	public static function getBytes(path:String):Bytes {
		final view = Fs.readFileSync(path);
		return Bytes.ofData(view.buffer.slice(view.byteOffset, view.byteOffset + view.byteLength));
	}

	public static function getContent(path:String):String
		return getBytes(path).toString();

	public static function saveContent(path:String, text:String):Void
		saveBytes(path, Bytes.ofString(text));

	public static function saveBytes(path:String, bytes:Bytes):Void
		Fs.writeFileSync(path, new Uint8Array(bytes.getData()));

	public static function append(path:String, binary:Bool = true):FileOutput
		throw 'Unexpected host telemetry at $path';
}

@:jsRequire("node:fs")
private extern class Fs {
	static function readFileSync(path:String):Uint8Array;
	static function writeFileSync(path:String, bytes:Uint8Array):Void;
}
