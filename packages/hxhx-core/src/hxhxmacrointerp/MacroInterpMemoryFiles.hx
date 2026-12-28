package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.io.Bytes;
import haxe.io.Path;

/** A virtual tree rooted at /. Snapshot the supplied bytes, including
	empty directories and implicit parents, without consulting host paths. */
function snapshot(files:Null<StringMap<Bytes>>, directories:Null<Array<String>>):MacroInterpFileReads {
	final data = new StringMap<Bytes>();
	final children = new StringMap<Array<String>>();
	children.set("/", []);
	function absolute(path:String):String {
		if (path == "")
			return "";
		final parts:Array<String> = [];
		for (part in StringTools.replace(path, "\\", "/").split("/"))
			switch part {
				case "" | ".":
				case "..":
					parts.pop();
				default:
					parts.push(part);
			}
		return "/" + parts.join("/");
	}

	function add(path:String, directory:Bool):Void {
		if (path == "" || data.exists(path) || (!directory && children.exists(path)))
			throw new haxe.Exception('Invalid virtual path "$path"');
		if (directory && children.exists(path))
			return;
		if (directory)
			children.set(path, []);
		final parent = Path.directory(path);
		final folder = parent == "" ? "/" : parent;
		add(folder, true);
		children.get(folder).push(Path.withoutDirectory(path));
	}
	for (dir in directories ?? [])
		add(absolute(dir), true);
	if (files != null)
		for (name => bytes in files) {
			final path = absolute(name);
			add(path, false);
			data.set(path, bytes.sub(0, bytes.length));
		}
	for (entries in children)
		entries.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);

	function exists(path:String):Bool
		return data.exists(absolute(path)) || children.exists(absolute(path));
	function bytes(path:String):Bytes
		return data.get(absolute(path)) ?? throw "Missing file";

	return {
		exists: exists,
		isDirectory: path -> children.exists(absolute(path)),
		fullPath: path -> exists(path) ? absolute(path) : throw "Missing path",
		readDirectory: path -> (children.get(absolute(path)) ?? throw "Missing directory").copy(),
		getContent: path -> bytes(path).toString(),
		getBytes: path -> {
			final b = bytes(path);
			return b.sub(0, b.length);
		}
	};
}
