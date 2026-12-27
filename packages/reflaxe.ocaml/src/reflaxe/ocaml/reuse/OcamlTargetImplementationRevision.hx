package reflaxe.ocaml.reuse;

#if (macro || reflaxe_host)
import reflaxe.ocaml.util.OcamlSha256;
import haxe.io.BytesOutput;
import haxe.io.Path;
import haxe.macro.Context;
import sys.FileSystem;
import sys.io.File;

/**
	Computes the exact path-independent identity of the installed OCaml target.

	The reuse key must change when any target implementation source changes. A
	package version or manually maintained pipeline constant is not enough
	because either can remain unchanged during development. This inventory walks
	the installed `reflaxe/ocaml` source tree on every request and hashes sorted
	relative paths plus their complete bytes. Runtime sources have a separate
	manifest and revision.
**/
class OcamlTargetImplementationRevision {
	public static inline final MODEL = "reflaxe-ocaml-target-source-tree-v1";

	/** An unknown installation root must block exact source reuse. **/
	public static function current():Null<String> {
		// Only stock Context exposes resolvePath for the installed compiler source.
		#if macro
		final anchor = Context.resolvePath("reflaxe/ocaml/reuse/OcamlTargetImplementationRevision.hx");
		return sourceRevision(Path.normalize(Path.join([Path.directory(anchor), ".."])));
		#else
		return null;
		#end
	}

	static function sourceRevision(root:String):String {
		final paths = new Array<String>();
		collectSourcePaths(root, "", paths);
		paths.sort(Reflect.compare);
		if (paths.length == 0)
			throw "reflaxe.ocaml: target implementation source inventory is empty";

		final encoded = new BytesOutput();
		encoded.bigEndian = true;
		writeString(encoded, MODEL);
		encoded.writeInt32(paths.length);
		for (relative in paths) {
			final bytes = File.getBytes(Path.join([root, relative]));
			writeString(encoded, relative);
			encoded.writeInt32(bytes.length);
			encoded.write(bytes);
		}
		return "sha256:" + OcamlSha256.bytes(encoded.getBytes());
	}

	static function collectSourcePaths(root:String, relativeDirectory:String, result:Array<String>):Void {
		final directory = relativeDirectory.length == 0 ? root : Path.join([root, relativeDirectory]);
		final names = FileSystem.readDirectory(directory);
		names.sort(Reflect.compare);
		for (name in names) {
			final relative = relativeDirectory.length == 0 ? name : relativeDirectory + "/" + name;
			final absolute = Path.join([root, relative]);
			if (FileSystem.isDirectory(absolute)) {
				collectSourcePaths(root, relative, result);
			} else if (StringTools.endsWith(name, ".hx")) {
				result.push(StringTools.replace(relative, "\\", "/"));
			}
		}
	}

	static function writeString(output:BytesOutput, value:String):Void {
		final bytes = haxe.io.Bytes.ofString(value);
		output.writeInt32(bytes.length);
		output.write(bytes);
	}
}
#end
