import backend.BackendContext;
import backend.js.JsBackend;

/**
	Verify contextual Int/String enum-abstract comparisons, static fields holding enum-abstract
	values, and real `haxe.xml.Parser.parse` against upstream Haxe 4.3.7 under strict Node JS.
**/
class M14JsEnumAbstractComparisonTest {
	static final fixtureRoot = "test/fixtures/js_enum_abstract_comparison";

	public static function run():Void {
		final output = JsRuntimeFixture.reserveOutput();
		final configured = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		final haxeBin = configured == null ? "node_modules/.bin/haxe" : configured;
		@:privateAccess M14JsFunctionLiteralRuntimeTest.command(haxeBin, ["-cp", fixtureRoot, "-main", "Main", "-js", output + "/upstream.js"]);
		@:privateAccess M14JsFunctionLiteralRuntimeTest.command("node", ["--use-strict", output + "/upstream.js"]);
		Sys.println("JS_ENUM_ABSTRACT_COMPARISON_UPSTREAM:PASS");

		final loaded = JsSourceProgramFixture.load({
			sources: [
				for (path in ["Main.hx", "pk/Kinds.hx", "pk/Holder.hx", "other/Element.hx"])
					{path: path, source: sys.io.File.getContent(fixtureRoot + "/" + path)}
			],
			requiredModules: ["Xml", "haxe.xml.Parser"]
		});

		for (mode in ["full", "no"]) {
			final program = JsSourceProgramFixture.retain(loaded, mode);
			final script = output + "/candidate_" + mode + ".js";
			new JsBackend().emit(program, new BackendContext(output, script, "Main", false, HxDefineMap.fromRawDefines(["js=1", "js-es=5"])));
			final emitted = sys.io.File.getContent(script);
			if (emitted.indexOf('nodeType !== "Element"') >= 0
				|| emitted.indexOf('nodeType === "Element"') >= 0
				|| emitted.indexOf("nodeType !== HTMLElement") >= 0
				|| emitted.indexOf("nodeType === HTMLElement") >= 0)
				throw "emitted JS kept an unresolved XmlType.Element comparison in mode=" + mode + ": " + script;
			@:privateAccess M14JsFunctionLiteralRuntimeTest.command("node", ["--use-strict", script]);
			Sys.println("JS_ENUM_ABSTRACT_COMPARISON_RUNTIME:PASS " + mode);
		}

		@:privateAccess JsRuntimeFixture.removeOutput(output);
	}

	static function main():Void {
		run();
	}
}
