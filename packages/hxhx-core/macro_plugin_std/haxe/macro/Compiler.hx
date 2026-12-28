package haxe.macro;

import hxhxmacrohost.MacroContextWire;

/** Null-safety strictness mode matching Haxe 4.3.7 `haxe.macro.Compiler.NullSafetyMode`. */
enum abstract NullSafetyMode(String) {
	var Off = "Off";
	var Loose = "Loose";
	var Strict = "Strict";
	var StrictThreaded = "StrictThreaded";
}

/** Package access rule matching Haxe 4.3.7 `haxe.macro.Compiler.PackageRule`. */
enum PackageRule {
	Forbidden;
	Directory(path:String);
	Remap(path:String);
}

#if reflaxe_host
/** Metadata declarations carried in compiler options, independent of registration on the host. */
typedef MetadataDescription = {
	final metadata:String;
	final doc:String;
	final ?params:Array<String>;
	final ?targets:Array<haxe.display.Display.MetadataTarget>;
	final ?platforms:Array<haxe.display.Display.Platform>;
	final ?links:Array<String>;
}
#end

/**
	hxhx's `haxe.macro.Compiler` for project-macro plugins (`haxe_ocaml-9sj5p.7`).

	Why
	- Upstream's `haxe.macro.Compiler` delegates to the macro interpreter (`Context.load(...)`,
	  `std/haxe/macro/Compiler.hx`), which does not exist in native project-macro plugins.
	- Putting this clean-room class in `packages/hxhx-core/macro_plugin_std` ahead of the standard
	  library routes supported compiler mutations (`define`, `addClassPath`, `include`,
	  `addGlobalMetadata`, `emitOcamlModule`) through `hxhx-macro-context.v1` to the compiler's
	  `MacroState`, while unimplemented methods fail at plugin compile time instead of silently
	  falling back to no-ops.
**/
class Compiler {
	#if reflaxe_host
	/** A standalone compiler must read the active request's define, even on non-eval hosts. */
	public static function getDefine(key:String):Null<String> {
		return Context.definedValue(key);
	}
	#end

	/** Set compiler define `flag` to `value` (or `"1"` when omitted). */
	public static function define(flag:String, ?value:String):Void {
		MacroContextWire.readUnit(Context.callHost(MacroContextWire.requestCompilerDefine(flag, value)));
	}

	/** Add `path` to the compilation's classpath list. */
	public static function addClassPath(path:String):Void {
		MacroContextWire.readUnit(Context.callHost(MacroContextWire.requestCompilerAddClassPath(path)));
	}

	/**
		Include all `.hx` modules in package `pack` (or a single module path `pack`) in the compilation.

		Forwards `pack`, `rec`, `ignore`, `classPaths`, and `strict` across `hxhx-macro-context.v1`
		so the compiler enumerates matching modules on the active classpaths (or only `classPaths`
		when supplied) and raises a compile error when `strict` is true and nothing matches.
	**/
	public static function include(pack:String, ?rec:Bool = true, ?ignored:Array<String>, ?classPaths:Array<String>, strict:Bool = false):Void {
		MacroContextWire.readUnit(Context.callHost(MacroContextWire.requestCompilerInclude(pack, rec != false, ignored, classPaths, strict == true)));
	}

	/** Register a global metadata rule matching `pathFilter`. */
	public static function addGlobalMetadata(pathFilter:String, meta:String, recursive:Bool = true, toTypes:Bool = true, toFields:Bool = false):Void {
		MacroContextWire.readUnit(Context.callHost(MacroContextWire.requestCompilerAddGlobalMetadata(pathFilter, meta, recursive, toTypes, toFields)));
	}

	/** Queue raw OCaml module `name` with contents `source` (hxhx extension used by OCaml fixtures). */
	public static function emitOcamlModule(name:String, source:String):Void {
		MacroContextWire.readUnit(Context.callHost(MacroContextWire.requestCompilerEmitOcamlModule(name, source)));
	}
}
