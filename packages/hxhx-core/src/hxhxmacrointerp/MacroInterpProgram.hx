package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpValue;

/** Class and enum identity includes private module namespaces supplied by the typer. */
function typeName(owner:BaseType):String {
	return owner.pack.concat([owner.name]).join(".");
}

/** Explicit static bindings allow recursive calls without executing arbitrary host code. */
class MacroInterpProgram {
	final statics = new StringMap<MacroInterpValue>();

	public function new() {
		// The typer can insert Std.string even for ordinary string concatenation.
		statics.set("Std.string", VBuiltin("Std.string", args -> VString(MacroInterpOps.render(args[0]))));
		statics.set("HxOverrides.substr", VBuiltin("HxOverrides.substr", args -> switch args[0] {
			case VString(s): MacroInterpAccess.substr(s, args[1], args[2]);
			default: throw new MacroInterpUnsupportedError("Expected String receiver for substr");
		}));
	}

	public function register(owner:BaseType, field:String, value:MacroInterpValue):Void {
		statics.set(typeName(owner) + "." + field, value);
	}

	public function lookup(owner:BaseType, field:String):MacroInterpValue {
		final key = typeName(owner) + "." + field;
		final value = statics.get(key);
		if (value == null)
			throw new MacroInterpUnsupportedError('Unregistered static $key');
		return value;
	}
}
