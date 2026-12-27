package hxhxmacrointerp;

import haxe.io.Bytes;
import haxe.io.BytesOutput;
import hxhxmacrointerp.MacroInterpAccess.optionalInt;
import hxhxmacrointerp.MacroInterpBinary.range;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpOps.number;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

function input(args:Array<Value>):Value {
	return switch args {
		case [VBytes(b)] | [VBytes(b), _] | [VBytes(b), _, _]:
			final start = optionalInt(args[1]) ?? 0;
			final length = optionalInt(args[2]) ?? b.length - start;
			range(b, start, length);
			VInput(new ByteSource(b, start, length));
		default: throw new Unsupported("Expected BytesInput source");
	}
}

/** The initial cursor is an absolute byte offset. Assigning position instead
	clamps it against length and resets the remaining count, even for a slice.
	Keep the original byte storage live until a host snapshot copies it. */
class ByteSource {
	public final bytes:Bytes;
	public final stringInput:Bool;
	public final length:Int;
	public var position(default, null):Int;
	public var bigEndian = false;

	var remaining:Int;

	public function new(bytes:Bytes, start:Int, length:Int, stringInput = false) {
		this.stringInput = stringInput;
		this.bytes = bytes;
		this.length = length;
		position = start;
		remaining = length;
	}

	public function copy(storage:Bytes):ByteSource {
		final result = new ByteSource(storage, position, length, stringInput);
		result.remaining = remaining;
		result.bigEndian = bigEndian;
		return result;
	}

	public function seek(pos:Int):Int {
		position = pos < 0 ? 0 : pos > length ? length : pos;
		remaining = length - position;
		return position;
	}

	/** A short exact read consumes the available prefix before throwing.
		Partial reads report the prefix length and only throw at end of input. */
	function take(vm:VM, count:Int, partial = false):Int {
		if (count < 0)
			throw ThrowSignal(MacroInterpTypeCodec.tag(haxe.io.Error.OutsideBounds, []));
		final start = position;
		final n = count > remaining ? remaining : count;
		vm.spend(n);
		remaining -= n;
		position += n;
		if (n < count && (!partial || n == 0))
			throw ThrowSignal(VEof(new haxe.io.Eof()));
		return start;
	}

	/** readLine accepts a final unterminated line. readUntil instead
		consumes the available prefix and raises Eof if the delimiter is absent. */
	function delimited(vm:VM, end:Int, line:Bool):Value {
		final start = position;
		while (remaining > 0) {
			final i = take(vm, 1);
			if (bytes.get(i) == end) {
				final stop = line && i > start && bytes.get(i - 1) == 13 ? i - 1 : i;
				return VString(MacroInterpBinary.decode(bytes, start, stop - start, false));
			}
		}
		if (!line || position == start)
			throw ThrowSignal(VEof(new haxe.io.Eof()));
		return VString(MacroInterpBinary.decode(bytes, start, position - start, false));
	}

	public function invoke(vm:VM, name:String, args:Array<Value>):Value {
		return switch [name, args] {
			case ["get_position", []]: VInt(position);
			case ["set_position", [VInt(p)]]: VInt(seek(p));
			case ["get_length", []]: VInt(length);
			case ["set_bigEndian", [VBool(b)]]: VBool(bigEndian = b);
			case ["readLine", []]: delimited(vm, 10, true);
			case ["readUntil", [VInt(end)]]: delimited(vm, end, false);
			case ["readByte", []]: VInt(bytes.get(take(vm, 1)));
			case ["readInt32", []]:
				final reader = new haxe.io.BytesInput(bytes, take(vm, 4), 4);
				reader.bigEndian = bigEndian;
				VInt(reader.readInt32());
			case ["readBytes", [VBytes(dest), VInt(pos), VInt(len)]]:
				range(dest, pos, len);
				final start = take(vm, len, true);
				dest.blit(pos, bytes, start, position - start);
				VInt(position - start);
			case [
				"readString",
				[VInt(len)] | [VInt(len), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [])]
			]:
				VString(MacroInterpBinary.decode(bytes, take(vm, len), len, false));
			case ["readAll", [] | [VNull] | [VInt(_)]]:
				final n = remaining;
				VBytes(bytes.sub(take(vm, n), n));
			default: throw new Unsupported('Invalid BytesInput.$name call');
		}
	}
}

/** Both writers use the portable Haxe binary encoders. Only BytesOutput
	exposes byte order. Rebuild the writer when taking a snapshot because
	getBytes transfers ownership of the native buffer on some targets. */
class ByteSink {
	public final buffer:Bool;
	public var data(default, null) = new BytesOutput();

	public function new(buffer:Bool)
		this.buffer = buffer;

	/** Hand out the old storage only after copying its contents into a
		fresh writer. Neither a live view nor a consumed buffer can leak back. */
	function detach():Bytes {
		final order = data.bigEndian;
		final bytes = data.getBytes();
		data = new BytesOutput();
		data.bigEndian = order;
		data.writeBytes(bytes, 0, bytes.length);
		return bytes;
	}

	public function copy():ByteSink {
		final result = new ByteSink(buffer);
		final bytes = detach();
		result.data.bigEndian = data.bigEndian;
		result.data.writeBytes(bytes, 0, bytes.length);
		return result;
	}

	public function invoke(vm:VM, name:String, args:Array<Value>):Value {
		switch [buffer, name, args] {
			case [_, "get_length", []]:
				return VInt(data.length);
			case [false, "set_bigEndian", [VBool(b)]]:
				return VBool(data.bigEndian = b);
			case [true, "addByte", [VInt(b)]] | [false, "writeByte", [VInt(b)]]:
				vm.spend(1);
				data.writeByte(b);
			case [true, "add", [VBytes(src)]]:
				vm.spend(src.length);
				data.writeBytes(src, 0, src.length);
			case [true, "addBytes", [VBytes(src), VInt(pos), VInt(len)]] | [false, "writeBytes", [VBytes(src), VInt(pos), VInt(len)]]:
				range(src, pos, len);
				vm.spend(len);
				final written = data.writeBytes(src, pos, len);
				if (!buffer)
					return VInt(written);
			case [
				true,
				"addString",
				[VString(s)] | [VString(s), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [])]
			] | [
				false,
				"writeString",
				[VString(s)] | [VString(s), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [])]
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
				return VBytes(detach());
			default:
				throw new Unsupported('Invalid byte writer call $name');
		}
		return VNull;
	}
}
