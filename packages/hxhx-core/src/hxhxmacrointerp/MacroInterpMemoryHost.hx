package hxhxmacrointerp;

import haxe.ds.StringMap;
import hxhxmacrointerp.MacroInterpSnapshot.snapshot;

typedef MacroInterpMemoryContext = {
	final ?pos:MacroInterpPosInfos;
	final ?localModule:String;
	final ?localMethod:String;
	final ?buildFields:Array<MacroInterpValue>;
	final ?parser:(String, MacroInterpPosInfos) -> MacroInterpValue;
}

enum abstract MacroInterpDiagnosticKind(String) to String {
	var Warning = "warning";
	var Info = "info";
	var Error = "error";
}

/** Standalone host for one compilation. Generation events take snapshots so
	registrations during a callback cannot extend the current dispatch loop.
	Persistent generation callbacks run first. Registration order is preserved
	within each group and each callback receives its own generation data. */
class MacroInterpMemoryHost implements MacroInterpHostApi {
	final flags = new StringMap<String>();
	final context:MacroInterpMemoryContext;
	final generators:Array<{cb:Array<MacroInterpValue>->Void, persistent:Bool}> = [];
	final after:Array<() -> Void> = [];

	public final diagnostics:Array<{kind:MacroInterpDiagnosticKind, message:String, pos:MacroInterpPosInfos}> = [];
	public final metadata:Array<{
		pathFilter:String,
		meta:String,
		recursive:Bool,
		toTypes:Bool,
		toFields:Bool
	}> = [];
	public var parser:Null<(String, MacroInterpPosInfos) -> MacroInterpValue>;

	public function new(?context:MacroInterpMemoryContext) {
		this.context = context ?? {};
		parser = this.context.parser;
	}

	static function canonical(name:String):String
		return StringTools.replace(name, "-", "_");

	public function defined(name:String):Bool
		return flags.exists(canonical(name));

	public function definedValue(name:String):Null<String>
		return flags.get(canonical(name));

	/** Lookups accept mixed separators. Enumeration exposes only the two
		uniform spellings, derived from the same current value. */
	public function getDefines():StringMap<String> {
		final result = flags.copy();
		for (key => value in flags)
			if (key.indexOf("_") >= 0)
				result.set(StringTools.replace(key, "_", "-"), value);
		return result;
	}

	public function define(flag:String, ?value:String):Void
		flags.set(canonical(flag), value ?? "1");

	public function currentPos():MacroInterpPosInfos
		return context.pos ?? {file: "", min: 0, max: 0};

	public function warning(msg:String, pos:MacroInterpPosInfos):Void
		diagnostics.push({kind: Warning, message: msg, pos: pos});

	public function info(msg:String, pos:MacroInterpPosInfos):Void
		diagnostics.push({kind: Info, message: msg, pos: pos});

	public function error(msg:String, pos:MacroInterpPosInfos):Void
		diagnostics.push({kind: Error, message: msg, pos: pos});

	public function fatalError(msg:String, pos:MacroInterpPosInfos):Void
		error(msg, pos);

	public function getLocalModule():String
		return context.localModule ?? "";

	public function getLocalMethod():Null<String>
		return context.localMethod;

	public function getBuildFields():Null<Array<MacroInterpValue>>
		return context.buildFields == null ? null : snapshot(context.buildFields);

	public function parse(expr:String, pos:MacroInterpPosInfos):MacroInterpValue {
		if (parser == null)
			throw new MacroInterpUnsupportedError("Context.parse requires a host parser");
		return parser(expr, pos);
	}

	public function addGlobalMetadata(pathFilter:String, meta:String, recursive:Bool, toTypes:Bool, toFields:Bool):Void
		metadata.push({
			pathFilter: pathFilter,
			meta: meta,
			recursive: recursive,
			toTypes: toTypes,
			toFields: toFields
		});

	public function onGenerate(cb:Array<MacroInterpValue>->Void, persistent:Bool):Void
		generators.push({cb: cb, persistent: persistent});

	public function onAfterGenerate(cb:() -> Void):Void
		after.push(cb);

	public function fireGenerate(types:Array<MacroInterpValue>):Void {
		final pending = generators.copy();
		for (persistent in [true, false])
			for (entry in pending)
				if (entry.persistent == persistent)
					entry.cb(snapshot(types));
	}

	public function fireAfterGenerate():Void {
		for (cb in after.copy())
			cb();
	}
}
