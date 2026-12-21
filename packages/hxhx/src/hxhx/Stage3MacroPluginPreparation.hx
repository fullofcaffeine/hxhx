package hxhx;

import backend.ocaml.Stage3OcamlMacroPluginEntry as Entry;

/**
	A native project macro plugin exports the registered methods, even when
	their modules also contain ordinary target methods. Start from the actual
	registrations and keep their transitive dependencies before OCaml validation.
	Generated registration calls the wire and context APIs, and native handlers
	call haxe.Exception.caught and thrown outside the typed graph. Keep those
	bridge methods too. Ordinary builds keep their program.
**/
function prepare(program:MacroExpandedProgram, defines:haxe.ds.StringMap<String>):MacroExpandedProgram {
	final plugin = defines.get("ocaml_plugin_register_macro");
	if (defines.get("ocaml_dune_layout") != "plugin" || plugin == null || StringTools.trim(plugin).length == 0)
		return program;

	final keys = Entry.declarations(defines.get(Entry.DECLARATIONS_DEFINE))
		.concat(Entry.initDeclarations(defines.get(Entry.INIT_DECLARATIONS_DEFINE)))
		.concat(Entry.buildDeclarations(defines.get(Entry.BUILD_DECLARATIONS_DEFINE)))
		.concat(Entry.genericBuildDeclarations(defines.get(Entry.GENERIC_BUILD_DECLARATIONS_DEFINE)));
	final modules = program.getTypedModules();
	final exports = new haxe.ds.ObjectMap<HxFunctionDecl, String>();
	for (key in keys)
		exports.set(Entry.registeredSource(key, modules), key);
	final roots = TypedFeatureRoots.explicit(program);
	for (module in modules)
		for (owner in module.getTypedClasses()) {
			final name = owner.getSemanticInfo().getIdentity().getCanonicalName();
			// Type.typeof creates its enum in the native adapter, outside the typed call graph.
			if (name == backend.ocaml.Stage3OcamlReflectCalls.VALUE_TYPE_OWNER)
				roots.classes.push(owner);
			final bridge = name == Entry.PLUGIN_ENTRY_TYPE || name == Entry.CONTEXT_TYPE || name == "haxe.Exception";
			for (fn in owner.getFunctions()) {
				final source = fn.getAuthoredDeclaration();
				if (exports.remove(source) || bridge)
					roots.functions.push(fn);
			}
		}
	for (key in exports)
		throw "project macro registration has no typed body: " + key;
	final reachable = TypedFeatureMemberClosure.retain(roots);
	final retained = new TypedEmissionRetention({reachable: reachable, mode: "full"}).apply(program);
	return TyClosedGenericName.forPlugin(program, retained);
}
