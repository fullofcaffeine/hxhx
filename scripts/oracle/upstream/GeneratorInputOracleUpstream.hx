import haxe.macro.Context;

/** Stock Haxe supplies both the callback arguments and the reference values for direct type queries. */
class GeneratorInputOracleUpstream {
	public static function install(out:String, stdFile:String):Void {
		final snapshot = new GeneratorInputSnapshot();
		snapshot.install(() -> snapshot.inspect(Context.getType), () -> {
			sys.io.File.saveContent(stdFile, haxe.io.Path.directory(Context.resolvePath("StdTypes.hx")));
			snapshot.save(out);
		});
	}
}
