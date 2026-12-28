/** The fixture has no target library imports. Avoid invoking upstream compiler macros against the plugin Context. */
class CompilerBundledSourcesMacro {
	public static function files():Array<CompilerBundledSources.BundledSourceFile>
		return [];
}
