import hxhx.macro.MacroState;
import sys.io.File;

/**
	A project-macro rerun starts from the request state the first run started from
	(haxe_ocaml-xc4n6): `MacroState.captureRequest` copies every request field macros can change,
	and `restoreRequest` puts it back.

	1. The captured fields are exactly `MacroState`'s `request_reset_fields` in
	   `docs/00-project/NATIVE_SERVER_REQUEST_STATE_AUDIT.json`, so a new field cannot be missed.
	2. A capture taken before a run, restored after it, removes what the run added: a define, a
	   classpath, a resource, a hook, a message, a defined module, and a counted Context answer. The
	   same module can then be defined again without the duplicate error.
**/
class M14MacroStateRequestSnapshotTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function module(path:String):ResolvedModule {
		final source = "package spec; class " + path.split(".").pop() + " {}";
		return new ResolvedModule(path, "<defined>/" + path.split(".").join("/") + ".hx", ParserStage.parse(source, "<defined>"));
	}

	static function main():Void {
		final audit:Dynamic = haxe.Json.parse(File.getContent("docs/00-project/NATIVE_SERVER_REQUEST_STATE_AUDIT.json"));
		final entries:Array<Dynamic> = audit.entries;
		final entry = entries.filter(e -> e.path == "packages/hxhx/src/hxhx/macro/MacroState.hx")[0];
		final audited:Array<String> = entry.request_reset_fields;
		final captured = MacroState.capturedRequestFields();
		final missing = audited.filter(field -> captured.indexOf(field) < 0);
		final extra = captured.filter(field -> audited.indexOf(field) < 0);
		require(missing.length == 0 && extra.length == 0, "captured fields differ from the audit: missing "
			+ missing
			+ ", extra "
			+ extra);

		MacroState.reset();
		MacroState.setDefine("before", "1");
		MacroState.addClassPath("before/path");
		final snapshot = MacroState.captureRequest();

		// What a discarded run might leave behind.
		MacroState.setDefine("added", "2");
		MacroState.addClassPath("added/path");
		MacroState.addResource("added.txt", haxe.io.Bytes.ofString("x"));
		MacroState.registerHook("onGenerate", 7);
		MacroState.addMessage("info", "from the discarded run", {file: "f.hx", min: 0, max: 0});
		MacroState.defineModule(module("spec.TestRound"));
		MacroState.noteContextUnsupported();
		MacroState.noteTypedExprBodyPlaceholder();
		final discardedId = MacroState.internLocalTVarId("method:Discarded#local:0");

		MacroState.restoreRequest(snapshot);
		require(MacroState.defined("before") && !MacroState.defined("added"), "defines were not restored");
		require(MacroState.listClassPaths().join(",") == "before/path", "classpaths were not restored: " + MacroState.listClassPaths());
		require(MacroState.listResourceNames().length == 0, "resources were not restored");
		require(MacroState.listOnGenerateHookIds().length == 0, "hooks were not restored");
		require(MacroState.listMessages().length == 0, "messages were not restored");
		require(MacroState.drainDefinedModules().length == 0, "defined modules were not restored");
		require(MacroState.getContextUnsupported() == 0, "the unsupported-answer count was not restored");
		require(MacroState.getTypedExprBodyPlaceholders() == 0, "the typed-expr placeholder count was not restored");
		// Intern a fresh key first so a stale `localTVarIdsByKey` map entry cannot falsely return `discardedId`.
		require(MacroState.internLocalTVarId("method:FreshAfterRestore#local:0") == discardedId, "local TVar ID counter was not restored");
		require(MacroState.internLocalTVarId("method:Discarded#local:0") == discardedId + 1, "interned local TVar ID map was not restored");
		// The rerun defines the same module again; it must not be a duplicate.
		MacroState.defineModule(module("spec.TestRound"));
		require(MacroState.drainDefinedModules().length == 1, "the rerun could not define the module again");
		MacroState.reset();
		Sys.println("M14_MACRO_STATE_REQUEST_SNAPSHOT:PASS");
	}
}
