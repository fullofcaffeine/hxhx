import sys.FileSystem;
import sys.io.File;

/**
	Run both implementations in one macro VM so even compiler-owned anonymous
	references and lazy field types can be supplied to both sides unchanged.
	Only the plugin package and its Context binding differ in the temporary copy.
**/
class M14MacroTypeToolsParityTest {
	static function main():Void {
		final root = ".tmp/m14_type_tools_" + Date.now().getTime();
		final module = root + "/plugin/TypeTools.hx";
		final source = File.getContent("packages/hxhx-core/macro_plugin_std/haxe/macro/TypeTools.hx");
		FileSystem.createDirectory(root + "/plugin");
		File.saveContent(module, StringTools.replace(source, "package haxe.macro;", "package plugin; import TypeToolsParity.ProbeContext as Context;"));
		final code = Sys.command("haxe", [
			"-cp",
			"test/fixtures/macro_type_tools",
			"-cp",
			root,
			"-main",
			"TypeToolsParity",
			"--interp"
		]);
		FileSystem.deleteFile(module);
		FileSystem.deleteDirectory(root + "/plugin");
		FileSystem.deleteDirectory(root);
		if (code != 0)
			throw "TypeTools parity failed";
		Sys.println("M14_MACRO_TYPE_TOOLS_PARITY:PASS");
	}
}
