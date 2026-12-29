package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpByteStreams.decode;
import hxhxmacrointerp.MacroInterpAccess.optionalInt;
import hxhxmacrointerp.MacroInterpBinary.range;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpOps.number;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

typedef ByteSource = MacroInterpByteStreams.ByteReader;
typedef ByteSink = MacroInterpByteStreams.ByteWriter;

function input(args:Array<Value>):Value {
	return switch args {
		case [VBytes(b, _)] | [VBytes(b, _), _] | [VBytes(b, _), _, _]:
			final rawStart = optionalInt(args[1]);
			final start:Int = rawStart != null ? rawStart : 0;
			final rawLength = optionalInt(args[2]);
			final length:Int = rawLength != null ? rawLength : b.length - start;
			range(b.length, start, length);
			VInput(new ByteSource(b, start, length));
		default: throw new Unsupported("Expected BytesInput source");
	}
}

function read(vm:VM, input:ByteSource, name:String, args:Array<Value>):Value {
	try
		return switch [name, args] {
			case ["get_position", []]: VInt(input.position);
			case ["set_position", [VInt(p)]]: VInt(input.seek(p));
			case ["get_length", []]: VInt(input.length);
			case ["set_bigEndian", [VBool(b)]]: VBool(input.bigEndian = b);
			case ["readLine", []]: VString(input.delimited(vm.spend, 10, true));
			case ["readUntil", [VInt(end)]]: VString(input.delimited(vm.spend, end, false));
			case ["readByte", []]: VInt(input.bytes.get(input.take(vm.spend, 1)));
			case ["readInt32", []]:
				final reader = new haxe.io.BytesInput(input.bytes, input.take(vm.spend, 4), 4);
				reader.bigEndian = input.bigEndian;
				VInt(reader.readInt32());
			case ["readBytes", [VBytes(dest, _), VInt(pos), VInt(len)]]:
				range(dest.length, pos, len);
				final start = input.take(vm.spend, len, true);
				dest.blit(pos, input.bytes, start, input.position - start);
				VInt(input.position - start);
			case [
				"readString",
				[VInt(len)] | [VInt(len), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [], _)]
			]:
				VString(decode(input.bytes, input.take(vm.spend, len), len, false));
			case ["readAll", [] | [VNull] | [VInt(_)]]:
				final n = input.remaining;
				bytesValue(input.bytes.sub(input.take(vm.spend, n), n));
			default: throw new Unsupported('Invalid BytesInput.$name call');
		} catch (e:haxe.io.Eof)
		throw ThrowSignal(VEof(e))
	catch (error:haxe.io.Error)
		throw ThrowSignal(MacroInterpTypeCodec.tag(error, []));
}

function write(vm:VM, output:ByteSink, name:String, args:Array<Value>):Value {
	final data = output.data;
	final buffer = output.buffer;
	switch [buffer, name, args] {
		case [_, "get_length", []]:
			return VInt(data.length);
		case [false, "set_bigEndian", [VBool(b)]]:
			return VBool(data.bigEndian = b);
		case [true, "addByte", [VInt(b)]] | [false, "writeByte", [VInt(b)]]:
			vm.spend(1);
			data.writeByte(b);
		case [true, "add", [VBytes(src, _)]]:
			vm.spend(src.length);
			data.writeBytes(src, 0, src.length);
		case [true, "addBytes", [VBytes(src, _), VInt(pos), VInt(len)]] | [false, "writeBytes", [VBytes(src, _), VInt(pos), VInt(len)]]:
			range(src.length, pos, len);
			vm.spend(len);
			final written = data.writeBytes(src, pos, len);
			if (!buffer)
				return VInt(written);
		case [
			true,
			"addString",
			[VString(s)] | [VString(s), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [], _)]
		] | [
			false,
			"writeString",
			[VString(s)] | [VString(s), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [], _)]
			]:
			vm.spend(s.length);
			data.writeString(s);
		case [true, "addInt32", [VInt(n)]] | [false, "writeInt32", [VInt(n)]]:
			vm.spend(4);
			data.writeInt32(n);
		case [true, "addFloat", [v]]:
			vm.spend(4);
			data.writeFloat(number(v));
		case [true, "addDouble", [v]]:
			vm.spend(8);
			data.writeDouble(number(v));
		case [_, "getBytes", []]:
			vm.spend(data.length);
			return bytesValue(output.detach());
		default:
			throw new Unsupported('Invalid byte writer call $name');
	}
	return VNull;
}
