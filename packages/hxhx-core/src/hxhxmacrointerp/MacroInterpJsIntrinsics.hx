package hxhxmacrointerp;

import haxe.macro.Type.TypedExpr;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** JavaScript typing can inline a library call before onAfterTyping. Recognize
	only its typed operations. Neither host globals nor code evaluation are
	available to a program, even when the VM itself runs on JavaScript. */
function feature(vm:VM, env:MacroInterpEnv, name:String, expr:TypedExpr):Value {
	function reflect(method:String, arg:TypedExpr)
		return MacroInterpReflection.invoke(vm, method, [vm.run(arg, env)]);
	return switch [name, expr.expr] {
		case ["Type.resolveClass", TArray({expr: TIdent("$hxClasses")}, arg)]: reflect("resolveClass", arg);
		case ["Type.resolveEnum", TArray({expr: TIdent("$hxEnums")}, arg)]: reflect("resolveEnum", arg);
		case ["Type.getClassName", TField(arg, FDynamic("__name__"))]: reflect("getClassName", arg);
		case ["Type.getSuperClass", TField(arg, FDynamic("__super__"))]: reflect("getSuperClass", arg);
		case ["Type.getEnumName", TField(arg, FDynamic("__ename__"))]: reflect("getEnumName", arg);
		case [
			"Type.allEnums",
			TCall({expr: TField({expr: TField(arg, FDynamic("__empty_constructs__"))}, FAnon(f))}, [])
		] if (f.get().name == "slice"):
			reflect("allEnums", arg);
		default: throw new Unsupported('Unsupported inlined feature $name');
	}
}

function invoke(vm:VM, key:String, args:Array<Value>):Value {
	return switch [key, args] {
		case ["js.Boot.getClass", [v]]: MacroInterpTypes.classOf(v);
		case ["js.Boot.__cast", [v, t]]: MacroInterpTypes.checked(v, t);
		case [
			"js.Boot.__implements" | "js.Boot.__instanceof" | "js.Boot.__downcastCheck" | "js.Syntax.instanceof",
			[v, t]
		]:
			VBool(MacroInterpTypes.compatible(v, t));
		case ["js.Syntax.strictEq", [a, b]]: VBool(MacroInterpOps.equal(a, b));
		case ["js.Syntax.typeof", [v]]: VString(switch v {
				case VInt(_) | VFloat(_): "number";
				case VBool(_): "boolean";
				case VString(_): "string";
				case VClass(_) | VClosure(_, _, _) | VBoundMethod(_, _, _) | VBuiltin(_, _) | VNative(_, _): "function";
				default: "object";
			});
		case ["js.Syntax.construct", [VClass("Array"), VInt(length)]]:
			final items = [];
			MacroInterpCollections.resize(vm, items, length);
			VArray(items);
		case ["js.Syntax.code", [VString("parseFloat({0})"), s]]:
			vm.call(MacroInterpStdlib.lookup("Std", "parseFloat"), [s]);
		case ["js.Syntax.code", [VString("NaN")]]: VFloat(Math.NaN);
		case ["js.Syntax.code", [VString("Infinity")]]: VFloat(Math.POSITIVE_INFINITY);
		case ["js.Syntax.code", [VString(name = "isNaN" | "isFinite")]]: MacroInterpStdlib.lookup("Math", name);
		default: throw new Unsupported('Unsupported inlined operation $key');
	}
}
