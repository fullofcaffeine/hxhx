package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Class and enum identity includes private module namespaces supplied by the typer. */
function typeName(owner:BaseType):String {
	return owner.pack.concat([owner.name]).join(".");
}

/** Registration is explicit. Merely mentioning a type cannot authorize execution
	of its bodies. Static storage belongs to this program across evaluator entries. */
class MacroInterpProgram {
	final bindings = new StringMap<Value>();
	final classes = new StringMap<MacroInterpClass>();

	public function new() {}

	public function registerClass(source:ClassType):MacroInterpClass {
		final name = typeName(source);
		if (source.isInterface)
			throw new Unsupported('Unsupported interface $name');
		if (classes.exists(name))
			return classes.get(name);
		final base = source.superClass == null ? null : registerClass(source.superClass.t.get());
		final cls = new MacroInterpClass(source, base);
		classes.set(name, cls);
		return cls;
	}

	public function find(name:String):Null<MacroInterpClass>
		return classes.get(name);

	public function register(owner:BaseType, field:String, value:Value):Void {
		bindings.set(typeName(owner) + "." + field, value);
	}

	public function lookup(name:String, field:String):Value {
		final key = name + "." + field;
		final value = bindings.get(key) ?? find(name)?.statics.get(field);
		return value ?? MacroInterpStdlib.lookup(name, field);
	}

	public function construct(vm:MacroTypedExprInterp, name:String, args:Array<Value>):Value {
		return switch name {
			case "haxe.macro.Error": switch args {
					case [VString(message), pos] | [VString(message), pos, VNull]:
						VMacroError(new MacroInterpMacroError(message, MacroInterpExprCodec.unpackPosition(pos), false));
					default: throw new Unsupported("Expected a macro error message and position");
				}
			case "StringBuf": VStringBuf(new StringBuf());
			case "haxe.ds.StringMap": VStringMap(new StringMap());
			case "haxe.ds.IntMap": VIntMap(new haxe.ds.IntMap());
			case "Array": VArray([]);
			default:
				final cls = find(name);
				if (cls == null)
					throw new Unsupported('Unregistered TNew $name');
				cls.create(vm, args);
		}
	}
}
