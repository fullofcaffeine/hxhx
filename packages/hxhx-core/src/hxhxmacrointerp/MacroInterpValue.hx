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

/** Each allocation has a distinct token. Pattern matching sees the raw payload,
	while equality can compare identities without inspecting containers or callbacks. */
class MacroInterpIdentity {
	public function new() {}
}

/** Values shared by the evaluator and host callbacks. Closures retain their defining scope. */
enum MacroInterpValue {
	VNull;
	VBool(v:Bool);
	VInt(v:Int);
	VInt64(cell:MacroInterpInt64Cell);
	VDate(milliseconds:Float, id:MacroInterpIdentity);
	VXml(xml:Xml);
	VXmlError(error:MacroInterpXml.ParseError);
	VCrc32(crc:haxe.crypto.Crc32);
	VAdler32(adler:haxe.crypto.Adler32);
	VFloat(v:Float);
	VString(v:String);
	VPosition(pos:MacroInterpPosInfos);
	VMacroError(error:MacroInterpMacroError);
	VRef(ref:haxe.macro.Type.Ref<MacroInterpValue>);
	VMeta(access:haxe.macro.Type.MetaAccess);
	VArray(items:Array<MacroInterpValue>, id:MacroInterpIdentity);

	/** Read-only view of variadic slots. Converting an array retains its backing storage. */
	VRest(items:Array<MacroInterpValue>, id:MacroInterpIdentity);

	VClass(name:String);
	VEnumType(name:String);

	/** Only a wrapper made by a handler may restore a raw thrown payload. */
	VInstance(cls:MacroInterpClass, fields:StringMap<MacroInterpValue>, id:MacroInterpIdentity, ?caught:Bool);

	VSuper(receiver:MacroInterpValue, base:MacroInterpClass, id:MacroInterpIdentity);
	VBoundMethod(receiver:MacroInterpValue, owner:MacroInterpClass, fn:TFunc, id:MacroInterpIdentity);
	VNative(name:String, impl:(MacroTypedExprInterp, Array<MacroInterpValue>) -> MacroInterpValue);
	VEReg(regex:MacroInterpRegex);
	VBytes(bytes:haxe.io.Bytes, id:MacroInterpIdentity);
	VList(list:MacroInterpList);
	VVector(vector:MacroInterpVector);
	VStack(stack:MacroInterpStack);
	VCell(fields:StringMap<MacroInterpValue>, id:MacroInterpIdentity);
	VTree(tree:MacroInterpTree);
	VSerializer(writer:MacroInterpSerializer);
	VUnserializer(reader:MacroInterpUnserializer);
	VInput(input:MacroInterpByteStreams.ByteReader);
	VOutput(output:MacroInterpByteStreams.ByteWriter);
	VEof(error:haxe.io.Eof);
	VStringBuf(buf:StringBuf, id:MacroInterpIdentity);
	VPrinter(tab:String, id:MacroInterpIdentity);
	VStringMap(map:StringMap<MacroInterpValue>, id:MacroInterpIdentity);
	VIntMap(map:MacroInterpIntMap, id:MacroInterpIdentity);
	VKeyMap(map:MacroInterpKeyMap);
	VObject(fields:StringMap<MacroInterpValue>, id:MacroInterpIdentity);

	/** Delay a field-specific failure so unrelated declaration members remain readable. */
	VUnsupportedField(reason:String);

	VEnum(enumName:String, ctorName:String, index:Int, args:Array<MacroInterpValue>, id:MacroInterpIdentity);
	VClosure(params:Array<{
		id:Int,
		name:String,
		defaultValue:Null<TypedExpr>,
		isRest:Bool
	}>, body:TypedExpr, env:MacroInterpEnv, id:MacroInterpIdentity);
	VBuiltin(name:String, fn:(Array<MacroInterpValue>) -> MacroInterpValue);
}
