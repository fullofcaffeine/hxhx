import haxe.io.Path;
import hxhx.Stage3SetupSupport;
import sys.FileSystem;
import sys.io.File;

/**
	Verify that UTF-16 targets (`ocaml` and `js`) expose both `target.utf16` and `utf16` during
	Stage3 conditional compilation and typing (matching upstream Haxe 4.3.7, `haxe_ocaml-85w3z`).

	Why
	- Upstream Haxe 4.3.7 sets both `target.utf16=1` and `utf16=1` on UTF-16 targets (`js` and
	  `cross` / OCaml).
	- Standard library modules split across the two spellings: `UnicodeString` guards surrogate
	  helpers with `#if target.utf16`, while `StringTools` guards `utf16CodePointAt` and surrogate
	  constants with `#if utf16`.
	- When `target.utf16` was set without `utf16`, `UnicodeString` called a missing helper whose
	  result typed as `unknown` and failed `String.fromCharCode(c)` parameter checking.
**/
class M14Utf16TargetDefineTypingTest {
	static function main():Void {
		final std = stdRoot();
		final workDir = ".tmp/m14-utf16-target-define-typing-"
			+ Std.string(Math.floor(Sys.time() * 1000))
			+ "-"
			+ Std.string(Std.random(1000000));
		try {
			prepareSyntheticFixture(workDir);
			typeSyntheticSplit(workDir, "ocaml", "ocaml-native", [workDir, "packages/reflaxe.ocaml/std/ocaml/_std", std]);
			typeSyntheticSplit(workDir, "js", "js-native", [workDir, Path.join([std, "js", "_std"]), std]);
			typeUnicodeStringSmoke(workDir, "ocaml", "ocaml-native", [workDir, "packages/reflaxe.ocaml/std/ocaml/_std", std]);
			typeUnicodeStringSmoke(workDir, "js", "js-native", [workDir, Path.join([std, "js", "_std"]), std]);
		} catch (error:haxe.Exception) {
			cleanupDir(workDir);
			throw error;
		}
		cleanupDir(workDir);
		Sys.println("M14_UTF16_TARGET_DEFINE_TYPING:PASS");
	}

	static function prepareSyntheticFixture(workDir:String):Void {
		cleanupDir(workDir);
		FileSystem.createDirectory(workDir);
		File.saveContent(Path.join([workDir, "SplitUtf16Helper.hx"]), [
			"class SplitUtf16Helper {",
			"\t#if utf16",
			"\tstatic inline var SURROGATE_BASE = 0x10000;",
			"\tstatic inline function readCodePoint(text:String, index:Int):Int {",
			"\t\tfinal code = text.charCodeAt(index);",
			"\t\treturn code == null ? SURROGATE_BASE : code;",
			"\t}",
			"\t#end",
			"}"
		].join("\n") + "\n");
		File.saveContent(Path.join([workDir, "SplitUtf16Text.hx"]), [
			"@:access(SplitUtf16Helper)",
			"abstract SplitUtf16Text(String) from String to String {",
			"\tpublic inline function new(value:String) {",
			"\t\tthis = value;",
			"\t}",
			"\t#if target.utf16",
			"\tpublic function firstChar():String {",
			"\t\tfinal cp = SplitUtf16Helper.readCodePoint(this, 0);",
			"\t\treturn String.fromCharCode(cp);",
			"\t}",
			"\t#end",
			"}"
		].join("\n") + "\n");
		File.saveContent(Path.join([workDir, "SyntheticMain.hx"]), [
			"class SyntheticMain {",
			"\tstatic function main():Void {",
			"\t\tfinal text:SplitUtf16Text = \"ok\";",
			"\t\tfinal ch:String = text.firstChar();",
			"\t\ttrace(ch);",
			"\t}",
			"}"
		].join("\n") + "\n");
		File.saveContent(Path.join([workDir, "UnicodeSmokeMain.hx"]), [
			"class UnicodeSmokeMain {",
			"\tstatic function main():Void {",
			"\t\tfinal text:UnicodeString = \"ok\";",
			"\t\tfinal ch:String = text.charAt(0);",
			"\t\tfinal code:Null<Int> = text.charCodeAt(0);",
			"\t\ttrace(ch, code);",
			"\t}",
			"}"
		].join("\n") + "\n");
	}

	static function typeSyntheticSplit(workDir:String, targetDefine:String, backendId:String, classPaths:Array<String>):Void {
		typeModules([
			{name: "SplitUtf16Text", path: Path.join([workDir, "SplitUtf16Text.hx"])},
			{name: "SyntheticMain", path: Path.join([workDir, "SyntheticMain.hx"])}
		], targetDefine, backendId, classPaths);
	}

	static function typeUnicodeStringSmoke(workDir:String, targetDefine:String, backendId:String, classPaths:Array<String>):Void {
		final std = classPaths[classPaths.length - 1];
		typeModules([
			{name: "UnicodeString", path: Path.join([std, "UnicodeString.hx"])},
			{name: "UnicodeSmokeMain", path: Path.join([workDir, "UnicodeSmokeMain.hx"])}
		], targetDefine, backendId, classPaths);
	}

	static function typeModules(entries:Array<{name:String, path:String}>, targetDefine:String, backendId:String, classPaths:Array<String>):Void {
		final defines = Stage3SetupSupport.buildDefinesMap([], targetDefine, backendId);
		final resolved = new Array<ResolvedModule>();
		for (entry in entries) {
			final filtered = HxConditionalCompilation.filterSource(File.getContent(entry.path), defines);
			resolved.push(new ResolvedModule(entry.name, entry.path, ParserStage.parse(filtered, entry.path)));
		}
		final index = TyperIndex.buildHeaders(resolved);
		final loader = new ModuleLoader(classPaths, defines, index);
		loader.markResolvedAlready(resolved);
		for (module in resolved)
			TyperStage.typeResolvedModule(module, index, loader, true);
	}

	static function stdRoot():String {
		final configured = Sys.getEnv("HAXE_STD_PATH");
		if (configured != null && configured != "" && FileSystem.isDirectory(configured))
			return Path.removeTrailingSlashes(configured);
		final home = Sys.getEnv("HOME");
		if (home != null && home != "") {
			final lixManaged = Path.join([home, "haxe", "versions", "4.3.7", "std"]);
			if (FileSystem.isDirectory(lixManaged))
				return lixManaged;
		}
		throw "Could not locate the Haxe 4.3.7 standard library. Set HAXE_STD_PATH or install that version through Lix.";
	}

	static function cleanupDir(dir:String):Void {
		if (!FileSystem.exists(dir))
			return;
		for (entry in FileSystem.readDirectory(dir)) {
			final full = Path.join([dir, entry]);
			if (FileSystem.isDirectory(full))
				cleanupDir(full);
			else
				FileSystem.deleteFile(full);
		}
		FileSystem.deleteDirectory(dir);
	}
}
