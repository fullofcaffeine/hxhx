import hxhx.Stage3SetupSupport;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhx.macro.ProjectMacroPluginCache;
import hxhxmacrohost.MacroContextWire;

/**
	Verify target-platform define isolation for project-macro plugin compilation.

	Why
	- When `hxhx` compiles a non-OCaml target such as `--js bin/unit.js`, target-platform defines
	  like `js`, `js-es=6`, and `target.name=js` must stay visible to the calling compilation and
	  to macro calls via `haxe.macro.Context.defined(...)` over host RPC.
	- Those target defines must NOT be forwarded as `-D` flags to the child OCaml plugin compiler,
	  or OCaml-compiled plugin sources such as `haxe.io.BytesData` select the wrong target branch
	  (`js.lib.ArrayBuffer` instead of `Array<Int>`).
**/
class M14MacroPluginTargetDefineIsolationTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function main():Void {
		// 1. Target-platform defines are stripped while user defines, `sys`, and `ocaml` remain.
		final filtered = ProjectMacroPluginCache.pluginDefines([
			"js",
			"js=1",
			"js-es=6",
			"js_es=6",
			"js_classic",
			"js-unflatten",
			"js_enums_as_arrays",
			"cpp",
			"cppia",
			"java",
			"jvm",
			"cs",
			"python",
			"php",
			"php7",
			"lua",
			"hl",
			"neko",
			"flash",
			"flash11_2",
			"swf",
			"swf-version=12",
			"as3",
			"eval",
			"interp=1",
			"cross",
			"no-traces",
			"no_traces",
			"target.name=js",
			"target.atomics=1",
			"target.utf16=1",
			"utf16",
			"utf16=1",
			"foo=bar",
			"custom_flag",
			"sys=1",
			"ocaml=1",
			"my_js_flag=1",
			"flash_custom=yes"
		]);
		final expected = ["foo=bar", "custom_flag", "sys=1", "ocaml=1", "my_js_flag=1", "flash_custom=yes"];
		require(filtered.join("|") == expected.join("|"), "unexpected filtered plugin defines: " + filtered.join("|"));

		// 2. Cache keys ignore target-platform defines while still distinguishing user defines.
		function makeRequest(defines:Array<String>):ProjectMacroPluginRequest {
			return {
				declarations: ["Macros.tag"],
				initDeclarations: ["Macros.init"],
				hookRunner: true,
				macroClassPaths: ["/project/src"],
				classPaths: ["/project/src"],
				defines: defines,
				cwd: "/project",
				supportClassPath: "/repo/packages/hxhx-core/src",
				contextClassPath: "/repo/packages/hxhx-core/macro_plugin_std",
				runtimeSourceDirectories: [],
				cacheRoot: "/tmp/cache",
				compilerIdentity: "test-compiler",
				ocamlVersion: "5.2.0",
				compiler: {
					program: "hxhx",
					leadingArgs: ["--hxhx-stage3"]
				},
				dune: "dune",
				ocamlopt: "ocamlopt",
				artifactKind: "native",
				lockTimeoutSeconds: 10,
				buildTimeoutSeconds: 10,
				progress: _ -> {}
			};
		}
		final keyJs = ProjectMacroPluginCache.cacheKey(makeRequest(["js", "js-es=6", "target.name=js", "target.utf16=1", "utf16=1", "foo=bar"]), "rt-digest");
		final keyPlain = ProjectMacroPluginCache.cacheKey(makeRequest(["foo=bar"]), "rt-digest");
		final keyOtherUser = ProjectMacroPluginCache.cacheKey(makeRequest(["foo=baz"]), "rt-digest");
		require(keyJs == keyPlain, "target defines must not change the plugin cache key");
		require(keyOtherUser != keyPlain, "user defines must still change the plugin cache key");

		// 3. Calling compilation's Context RPC still observes `js`, `target.name`, and user defines.
		MacroState.reset();
		final allDefines = ["js", "foo=bar"];
		MacroState.seedFromCliDefines(allDefines);
		final definesMap = Stage3SetupSupport.buildDefinesMap(allDefines, "js", "js-native");
		MacroState.setCompilationDefines(definesMap);
		final services = MacroContextHostServices.forCall("Main.hx", null);
		require(MacroContextWire.readBool(MacroContextHostServices.handle(services, MacroContextWire.requestDefined("js"))),
			"Context.defined(\"js\") must remain true during a --js build");
		require(MacroContextWire.readOptionalString(MacroContextHostServices.handle(services, MacroContextWire.requestDefinedValue("target.name"))) == "js",
			"Context.definedValue(\"target.name\") must remain \"js\"");
		require(MacroContextWire.readBool(MacroContextHostServices.handle(services, MacroContextWire.requestDefined("utf16"))),
			"Context.defined(\"utf16\") must remain true during a --js build");
		require(MacroContextWire.readOptionalString(MacroContextHostServices.handle(services, MacroContextWire.requestDefinedValue("utf16"))) == "1",
			"Context.definedValue(\"utf16\") must remain \"1\"");
		require(MacroContextWire.readBool(MacroContextHostServices.handle(services, MacroContextWire.requestDefined("foo"))),
			"Context.defined(\"foo\") must remain true");
		require(MacroContextWire.readOptionalString(MacroContextHostServices.handle(services, MacroContextWire.requestDefinedValue("foo"))) == "bar",
			"Context.definedValue(\"foo\") must remain \"bar\"");
		require(!MacroContextWire.readBool(MacroContextHostServices.handle(services, MacroContextWire.requestDefined("neko"))),
			"Context.defined(\"neko\") must stay false for a --js build");
		MacroState.reset();

		Sys.println("M14_MACRO_PLUGIN_TARGET_DEFINE_ISOLATION:PASS");
	}
}
