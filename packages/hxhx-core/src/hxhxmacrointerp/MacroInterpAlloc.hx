package hxhxmacrointerp;

import haxe.ds.StringMap;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpValue.MacroInterpIdentity;

/** Allocate a fresh identity even if another value uses the same payload.
	A view of an existing array must instead pass its identity directly to VRest. */
inline function arrayValue(items:Array<Value>):Value
	return VArray(items, new MacroInterpIdentity());

inline function restValue(items:Array<Value>):Value
	return VRest(items, new MacroInterpIdentity());

inline function objectValue(fields:StringMap<Value>):Value
	return VObject(fields, new MacroInterpIdentity());

inline function instanceValue(cls:MacroInterpClass, fields:StringMap<Value>, ?caught:Bool):Value
	return VInstance(cls, fields, new MacroInterpIdentity(), caught);

inline function enumInstance(owner:String, name:String, index:Int, args:Array<Value>):Value
	return VEnum(owner, name, index, args, new MacroInterpIdentity());

inline function bytesValue(bytes:haxe.io.Bytes):Value
	return VBytes(bytes, new MacroInterpIdentity());

inline function dateValue(milliseconds:Float):Value
	return VDate(milliseconds, new MacroInterpIdentity());

inline function stringMapValue(map:StringMap<Value>):Value
	return VStringMap(map, new MacroInterpIdentity());

inline function intMapValue(map:MacroInterpIntMap):Value
	return VIntMap(map, new MacroInterpIdentity());

inline function bufferValue(buf:StringBuf):Value
	return VStringBuf(buf, new MacroInterpIdentity());

inline function printerValue(tab:String):Value
	return VPrinter(tab, new MacroInterpIdentity());
