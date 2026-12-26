package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type.TypedExpr;

/** Values shared by the evaluator and host callbacks. Closures retain their defining scope. */
enum MacroInterpValue {
	VNull;
	VBool(v:Bool);
	VInt(v:Int);
	VFloat(v:Float);
	VString(v:String);
	VArray(items:Array<MacroInterpValue>);
	VObject(fields:StringMap<MacroInterpValue>);
	VEnum(enumName:String, ctorName:String, index:Int, args:Array<MacroInterpValue>);
	VClosure(params:Array<{id:Int, name:String, defaultValue:Null<TypedExpr>}>, body:TypedExpr, env:MacroInterpEnv);
	VBuiltin(name:String, fn:(Array<MacroInterpValue>) -> MacroInterpValue);
}
