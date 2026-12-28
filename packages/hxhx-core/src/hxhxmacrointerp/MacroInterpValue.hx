package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type.TFunc;
import haxe.macro.Type.TypedExpr;

/** The backing instance is shared by aliases. Typed arithmetic allocates a
	fresh pair, while the inlined word assignments mutate the selected pair. */
typedef MacroInterpInt64Cell = {
	var high:Int;
	var low:Int;
}

/** Values shared by the evaluator and host callbacks. Closures retain their defining scope. */
enum MacroInterpValue {
	VNull;
	VBool(v:Bool);
	VInt(v:Int);
	VInt64(cell:MacroInterpInt64Cell);
	VDate(milliseconds:Float);
	VXml(xml:Xml);
	VXmlError(error:MacroInterpXml.ParseError);
	VCrc32(crc:haxe.crypto.Crc32);
	VAdler32(adler:haxe.crypto.Adler32);
	VFloat(v:Float);
	VString(v:String);
	VPosition(file:String, min:Int, max:Int);
	VMacroError(error:MacroInterpMacroError);
	VRef(ref:haxe.macro.Type.Ref<MacroInterpValue>);
	VMeta(access:haxe.macro.Type.MetaAccess);
	VArray(items:Array<MacroInterpValue>);

	/** Read-only view of variadic slots. Converting an array retains its backing storage. */
	VRest(items:Array<MacroInterpValue>);

	VClass(name:String);
	VEnumType(name:String);

	/** Only a wrapper made by a handler may restore a raw thrown payload. */
	VInstance(cls:MacroInterpClass, fields:StringMap<MacroInterpValue>, ?caught:Bool);

	VSuper(receiver:MacroInterpValue, base:MacroInterpClass);
	VBoundMethod(receiver:MacroInterpValue, owner:MacroInterpClass, fn:TFunc);
	VNative(name:String, impl:(MacroTypedExprInterp, Array<MacroInterpValue>) -> MacroInterpValue);
	VEReg(regex:MacroInterpRegex);
	VBytes(bytes:haxe.io.Bytes);
	VList(list:MacroInterpList);
	VVector(vector:MacroInterpVector);
	VStack(stack:MacroInterpStack);
	VCell(fields:StringMap<MacroInterpValue>);
	VTree(tree:MacroInterpTree);
	VSerializer(writer:MacroInterpSerializer);
	VUnserializer(reader:MacroInterpUnserializer);
	VInput(input:MacroInterpByteStreams.ByteReader);
	VOutput(output:MacroInterpByteStreams.ByteWriter);
	VEof(error:haxe.io.Eof);
	VStringBuf(buf:StringBuf);
	VPrinter(tab:String);
	VStringMap(map:StringMap<MacroInterpValue>);
	VIntMap(map:MacroInterpIntMap);
	VKeyMap(map:MacroInterpKeyMap);
	VObject(fields:StringMap<MacroInterpValue>);

	/** Delay a field-specific failure so unrelated declaration members remain readable. */
	VUnsupportedField(reason:String);

	VEnum(enumName:String, ctorName:String, index:Int, args:Array<MacroInterpValue>);
	VClosure(params:Array<{
		id:Int,
		name:String,
		defaultValue:Null<TypedExpr>,
		isRest:Bool
	}>, body:TypedExpr, env:MacroInterpEnv);
	VBuiltin(name:String, fn:(Array<MacroInterpValue>) -> MacroInterpValue);
}
