package sys;

/** Node filesystem boundary for Reflaxe's source inventory and output manager. */
class FileSystem {
	public static function exists(path:String):Bool
		return Fs.existsSync(path);

	public static function isDirectory(path:String):Bool
		return Fs.statSync(path).isDirectory();

	public static function readDirectory(path:String):Array<String>
		return Fs.readdirSync(path);

	public static function createDirectory(path:String):Void
		Fs.mkdirSync(path, {recursive: true});

	public static function deleteDirectory(path:String):Void
		Fs.rmdirSync(path);

	public static function deleteFile(path:String):Void
		Fs.unlinkSync(path);

	public static function rename(from:String, to:String):Void
		Fs.renameSync(from, to);

	public static function fullPath(path:String):String
		return Fs.realpathSync(path);

	public static function absolutePath(path:String):String
		return NodePath.resolve(path);
}

@:jsRequire("node:path")
private extern class NodePath {
	static function resolve(path:String):String;
}

@:jsRequire("node:fs")
private extern class Fs {
	static function existsSync(path:String):Bool;
	static function statSync(path:String):{function isDirectory():Bool;};
	static function readdirSync(path:String):Array<String>;
	static function mkdirSync(path:String, options:{recursive:Bool}):Void;
	static function rmdirSync(path:String):Void;
	static function unlinkSync(path:String):Void;
	static function renameSync(from:String, to:String):Void;
	static function realpathSync(path:String):String;
}
