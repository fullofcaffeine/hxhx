package reflaxe.output;

/** The host probes build reports in memory. Eval needs a concrete method even for unused output paths. */
class OutputManager {
	public var outputDir(default, null):Null<String>;

	public function saveFile(path:String, content:String):Void {
		throw 'Unexpected host probe output: $path';
	}
}
