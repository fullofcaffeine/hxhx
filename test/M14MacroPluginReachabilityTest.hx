import hxhx.Stage3MacroPluginPreparation.prepare;

/** Plugin registration is the only reference to the exported macro functions in generated code. */
class M14MacroPluginReachabilityTest {
	/** A single applied template has one descriptor. Two distinct instantiations cannot share it. */
	static function specializedName():Void {
		function plugin(extra:String):MacroExpandedProgram {
			final path = "Stamps.hx";
			final source = "enum Shade { Olive; } class Tag<A,B> {}"
				+ " @:generic private class Seal<L,R> { public function new() {} }"
				+ " class Stamps { static final sample:Seal<Shade,Tag<Shade,String>> = new Seal();"
				+ " public static function load():Void { final stamp = sample; "
				+ extra
				+ " } }";
			final resolved = new ResolvedModule("Stamps", path, ParserStage.parse(source, path));
			final typed = TyperStage.typeResolvedModule(resolved, TyperIndex.build([resolved]));
			final settings = new haxe.ds.StringMap<String>();
			settings.set("ocaml_dune_layout", "plugin");
			settings.set("ocaml_plugin_register_macro", "paint");
			settings.set("ocaml_plugin_init_macros", "Stamps.load");
			return prepare(new MacroExpandedProgram([typed], false), settings);
		}
		function name(program:MacroExpandedProgram):String {
			for (cls in program.getTypedModules()[0].getBackendProjection().getClasses()) {
				final facts = cls.requireSemanticFacts();
				if (facts.getClassIdentity() == "Stamps.Seal")
					return facts.requirePublicReflectionName();
			}
			throw "registered initializer lost the generic instance";
		}
		if (name(plugin("")) != "_Stamps.Seal_Shade_Tag_Shade_String")
			throw "generic instance lost its applied name";
		var rejected = false;
		try {
			name(plugin("final second = new Seal<Int,String>();"));
		} catch (error:String) {
			rejected = error.indexOf("multiple specializations") >= 0;
		}
		if (!rejected)
			throw "distinct generic instances silently shared a name";
	}

	public static function run():Void {
		specializedName();
		final path = "Ink.hx";
		final source = "class Ink extends Surface {"
			+ " public function dormant():Int return 7;"
			+ " static function targetOnly():Class<Ink> return Ink;"
			+ " static function helper():Int return 3;"
			+ " public static function select():Int return helper();"
			+ " @:keep static function preserved():Int return 1;"
			+ "} class Hook { public static function load():Void {} } @:keepSub class Surface {}";
		final resolved = new ResolvedModule("Ink", path, ParserStage.parse(source, path));
		final typed = TyperStage.typeResolvedModule(resolved, TyperIndex.build([resolved]));
		final program = new MacroExpandedProgram([typed], false);
		final settings = new haxe.ds.StringMap<String>();
		settings.set("ocaml_plugin_macro_declarations", "Ink.select");
		settings.set("ocaml_plugin_init_macros", "Ink.Hook.load");
		if (prepare(program, settings) != program)
			throw "a non-plugin request lost its target methods";
		settings.set("ocaml_plugin_register_macro", "paint");
		settings.set("ocaml_dune_layout", "plugin");
		final plugin = prepare(program, settings);
		final names = [
			for (owner in plugin.getTypedModules()[0].getTypedClasses())
				for (fn in owner.getFunctions())
					HxFunctionDecl.getName(fn.getSourceDeclaration())
		];
		names.sort((a, b) -> a == b ? 0 : a < b ? -1 : 1);
		if (names.join(",") != "helper,load,preserved,select")
			throw "wrong plugin methods: " + names;
		for (owner in plugin.getTypedModules()[0].getBackendProjection().getClasses())
			for (method in owner.requireSemanticFacts().copyMethods())
				if (method.name == "dormant" && method.hasBody)
					throw "a pruned method is still registered for native dispatch";
		if (typed.getTypedClasses()[0].getFunctions().length != 5)
			throw "selecting plugin methods changed the original request";
		// A referenced unsupported operand must still be rejected by the existing validator.
		settings.set("ocaml_plugin_macro_declarations", "Ink.targetOnly");
		final live = prepare(program, settings);
		var rejected = false;
		try {
			new backend.ocaml.Stage3OcamlRuntimeTypes(live.getTypedModules(), new backend.ocaml.Stage3OcamlClassStorage());
		} catch (error:String) {
			rejected = error.indexOf("first-class type values: runtime-nominal:Ink") >= 0;
		}
		if (!rejected)
			throw "a selected class value disappeared from runtime type validation";
		Sys.println("M14_MACRO_PLUGIN_REACHABILITY:PASS");
	}
}
