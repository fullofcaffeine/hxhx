/** Compare the original quotation cases using actual enum values from the public macro declarations. */
class M14JsMacroQuotationRuntimeTest {
	public static function run():Void {
		final root = "test/fixtures/js_macro_quotation";
		final output = JsRuntimeFixture.reserveOutput();
		final configured = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		@:privateAccess M14JsFunctionLiteralRuntimeTest.command(configured == null ? "node_modules/.bin/haxe" : configured, [
			"-cp",
			root,
			"-cp",
			root + "/support",
			"-main",
			"Main",
			"-js",
			output + "/upstream.js"
		]);
		@:privateAccess M14JsFunctionLiteralRuntimeTest.command("node", ["--use-strict", output + "/upstream.js"]);
		@:privateAccess JsRuntimeFixture.removeOutput(output);
		Sys.println("JS_MACRO_QUOTATION_UPSTREAM:PASS");
		final program = JsSourceProgramFixture.build({
			sources: [
				{path: "Main.hx", source: sys.io.File.getContent(root + "/Main.hx")},
				{path: "QuotationCases.hx", source: sys.io.File.getContent(root + "/support/QuotationCases.hx")}
			],
			requiredModules: ["haxe.macro.Expr"],
			mode: "full"
		});
		JsRuntimeFixture.assertProgramRuntime(program, "Main", "", ["--use-strict"]);
		Sys.println("JS_MACRO_QUOTATION_RUNTIME:PASS");
		checkNonPluginValueSpliceBoundary();
		Sys.println("JS_MACRO_QUOTATION_NON_PLUGIN_VALUE_SPLICE:PASS");
	}

	/**
		A non-plugin JavaScript target compile reaching a non-macro helper with `$v{}` on a
		`Null<T>` or `Array<T>` payload must fail with upstream's `Context.makeExpr` diagnostic
		instead of referencing the plugin-only `hxhxmacrohost.MacroReificationValues` module.
		A `macro function` on a runtime-reachable class still compiles because target builds omit
		macro bodies.
	**/
	static function checkNonPluginValueSpliceBoundary():Void {
		final helperCases = [
			{
				label: "JS non-plugin nullable $v{}",
				helper: "import haxe.macro.Expr;\nclass BuildHelper {\n\tpublic static function make(maybe:Null<Int>):Expr return macro $v{maybe};\n}\n",
				main: "class Main {\n\tstatic function main():Void { BuildHelper.make(1); }\n}\n"
			},
			{
				label: "JS non-plugin array $v{}",
				helper: "import haxe.macro.Expr;\nclass BuildHelper {\n\tpublic static function make(words:Array<String>):Expr return macro $v{words};\n}\n",
				main: "class Main {\n\tstatic function main():Void { BuildHelper.make([\"a\"]); }\n}\n"
			}
		];
		for (entry in helperCases) {
			final message = try {
				JsSourceProgramFixture.build({
					sources: [
						{path: "Main.hx", source: entry.main},
						{path: "BuildHelper.hx", source: entry.helper}
					],
					requiredModules: ["haxe.macro.Expr"],
					mode: "full"
				});
				"";
			} catch (error:TyperError) {
				error.toString();
			};
			if (message.indexOf("Class<haxe.macro.Context> has no field makeExpr") < 0)
				throw entry.label + ": expected upstream Context.makeExpr error, got `" + message + "`";
			if (message.indexOf("hxhxmacrohost.MacroReificationValues") >= 0)
				throw entry.label + ": diagnostic leaked internal support module `" + message + "`";
		}
		// A `macro function` using `$v{[1, 2]}` on a class whose runtime method is called from JS
		// has its macro body omitted, matching upstream Haxe 4.3.7 `-js`.
		final skipped = JsSourceProgramFixture.build({
			sources: [
				{
					path: "Main.hx",
					source: "class Main {\n\tstatic function main():Void {\n\t\tif (BuildHelper.label() != \"ok\") throw \"bad\";\n\t}\n}\n"
				},
				{
					path: "BuildHelper.hx",
					source: "import haxe.macro.Expr;\nclass BuildHelper {\n\tpublic static function label():String return \"ok\";\n\tpublic static macro function values():Expr return macro $v{[1, 2]};\n}\n"
				}
			],
			requiredModules: ["haxe.macro.Expr"],
			mode: "full"
		});
		JsRuntimeFixture.assertProgramRuntime(skipped, "Main", "", ["--use-strict"]);
	}

	static function main():Void {
		run();
	}
}
