package hxhxmacrointerp;

import haxe.macro.Type.TypedExpr;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** JavaScript typing can inline a library call before onAfterTyping. Recognize
	only its typed operations. Neither host globals nor code evaluation are
	available to a program, even when the VM itself runs on JavaScript. */
function feature(vm:VM, env:MacroInterpEnv, name:String, expr:TypedExpr):Value {
	function reflect(method:String, arg:TypedExpr)
		return MacroInterpReflection.invoke(vm, method, [vm.run(arg, env)]);
	return switch expr.expr {
		case TArray({expr: TIdent("$hxClasses")}, arg) if (name == "Type.resolveClass"): reflect("resolveClass", arg);
		case TArray({expr: TIdent("$hxEnums")}, arg) if (name == "Type.resolveEnum"): reflect("resolveEnum", arg);
		case TField(arg, FDynamic("__name__")) if (name == "Type.getClassName"): reflect("getClassName", arg);
		case TField(arg, FDynamic("__super__")) if (name == "Type.getSuperClass"): reflect("getSuperClass", arg);
		case TField(arg, FDynamic("__ename__")) if (name == "Type.getEnumName"): reflect("getEnumName", arg);
		case TCall({expr: TField({expr: TField(arg, FDynamic("__empty_constructs__"))}, FAnon(f))}, [])
			if (name == "Type.allEnums" && (f.get().name == "slice")):
			reflect("allEnums", arg);
		default: throw new Unsupported('Unsupported inlined feature $name');
	}
}

function invoke(vm:VM, key:String, args:Array<Value>):Value {
	return switch args {
		case [v] if (key == "js.Boot.getClass"): MacroInterpTypes.classOf(v);
		case [v, t] if (key == "js.Boot.__cast"): MacroInterpTypes.checked(v, t);
		case [v, t] if (key == "js.Boot.__implements" || key == "js.Boot.__instanceof" || key == "js.Boot.__downcastCheck" || key == "js.Syntax.instanceof"):
			VBool(MacroInterpTypes.compatible(v, t));
		case [a, b] if (key == "js.Syntax.strictEq"): VBool(MacroInterpOps.equal(a, b));
		case [v] if (key == "js.Syntax.typeof"): VString(switch v {
				case VInt(_) | VFloat(_): "number";
				case VBool(_): "boolean";
				case VString(_): "string";
				case VClass(_) | VClosure(_, _, _, _) | VBoundMethod(_, _, _, _) | VBuiltin(_, _) | VNative(_, _): "function";
				default: "object";
			});
		case [VClass("Array"), VInt(length)] if (key == "js.Syntax.construct"):
			final items = [];
			MacroInterpCollections.resize(vm, items, length);
			arrayValue(items);
		case [VString("parseFloat({0})"), s] if (key == "js.Syntax.code"):
			vm.call(MacroInterpStdlib.lookup("Std", "parseFloat"), [s]);
		case [VString("NaN")] if (key == "js.Syntax.code"): VFloat(Math.NaN);
		case [VString("Infinity")] if (key == "js.Syntax.code"): VFloat(Math.POSITIVE_INFINITY);
		case [VString(name = "isNaN" | "isFinite")] if (key == "js.Syntax.code"): MacroInterpStdlib.lookup("Math", name);
		default: throw new Unsupported('Unsupported inlined operation $key');
	}
}
