package hxhxmacrointerp;

import haxe.io.Bytes;
import haxe.io.BytesOutput;
import haxe.io.Eof;

function copyResource(bytes:Null<Bytes>, spend:Null<Int->Void>):Null<Bytes> {
	if (bytes == null)
		return null;
	final copy:Bytes = bytes;
	if (spend != null)
		spend(copy.length);
	final out:Bytes = copy.sub(0, copy.length);
	return out;
}

function writeByte(b:Bytes, i:Int, v:Int):Void {
	if (i >= 0 && i < b.length)
		b.set(i, v);
}

/** A sequence must fit in the requested slice. Restrict the second byte
	at the boundaries to exclude overlong forms, surrogate code points and
	values above U+10FFFF. Zero signals an invalid or incomplete sequence. */
private function utf8Width(b:Bytes, pos:Int, end:Int):Int {
	final lead = b.get(pos);
	if (lead < 0x80)
		return 1;
	final width = lead < 0xe0 ? 2 : lead < 0xf0 ? 3 : 4;
	if (lead < 0xc2 || lead > 0xf4 || end - pos < width)
		return 0;
	final second = b.get(pos + 1);
	final min = lead == 0xe0 ? 0xa0 : lead == 0xf0 ? 0x90 : 0x80;
	final max = lead == 0xed ? 0x9f : lead == 0xf4 ? 0x8f : 0xbf;
	if (second < min || second > max)
		return 0;
	for (j in 2...width)
		if ((b.get(pos + j) & 0xc0) != 0x80)
			return 0;
	return width;
}

/** Whole buffers require valid UTF-8. Lenient slices replace malformed
	bytes and split at embedded NULs so no host decoder truncates the text. */
function decode(b:Bytes, pos:Int, len:Int, strict:Bool):String {
	final out = new StringBuf();
	final end = pos + len;
	var i = pos;
	while (i < end) {
		final width = utf8Width(b, i, end);
		if (width == 0 && strict)
			throw "Invalid string";
		if (width == 0 || b.get(i) == 0) {
			out.add(b.getString(pos, i - pos));
			out.addChar(width == 0 ? 0xfffd : 0);
			pos = ++i;
		} else
			i += width;
	}
	out.add(b.getString(pos, end - pos));
	return out.toString();
}

/** The initial cursor is an absolute byte offset. Assigning position instead
	clamps it against length and resets the remaining count, even for a slice.
	Keep the original byte storage live until a host snapshot copies it. */
class ByteReader {
	public final bytes:Bytes;
	public final stringInput:Bool;
	public final length:Int;
	public var position(default, null):Int;
	public var bigEndian = false;

	public var remaining(default, null):Int;

	public function new(bytes:Bytes, start:Int, length:Int, stringInput = false) {
		this.stringInput = stringInput;
		this.bytes = bytes;
		this.length = length;
		position = start;
		remaining = length;
	}

	public function copy(storage:Bytes):ByteReader {
		final result = new ByteReader(storage, position, length, stringInput);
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
	public function take(spend:Int->Void, count:Int, partial = false):Int {
		if (count < 0)
			throw haxe.io.Error.OutsideBounds;
		final start = position;
		final n = count > remaining ? remaining : count;
		spend(n);
		remaining -= n;
		position += n;
		if (n < count && (!partial || n == 0))
			throw new Eof();
		return start;
	}

	/** readLine accepts a final unterminated line. readUntil instead
		consumes the available prefix and raises Eof if the delimiter is absent. */
	public function delimited(spend:Int->Void, end:Int, line:Bool):String {
		final start = position;
		while (remaining > 0) {
			final i = take(spend, 1);
			if (bytes.get(i) == end) {
				final stop = line && i > start && bytes.get(i - 1) == 13 ? i - 1 : i;
				return decode(bytes, start, stop - start, false);
			}
		}
		if (!line || position == start)
			throw new Eof();
		return decode(bytes, start, position - start, false);
	}
}

/** Both writers use the portable Haxe binary encoders. Only BytesOutput
	exposes byte order. Rebuild the writer when taking a snapshot because
	getBytes transfers ownership of the native buffer on some targets. */
class ByteWriter {
	public final buffer:Bool;
	public var data(default, null) = new BytesOutput();

	public function new(buffer:Bool)
		this.buffer = buffer;

	/** Hand out the old storage only after copying its contents into a
		fresh writer. Neither a live view nor a consumed buffer can leak back. */
	public function detach():Bytes {
		final order = data.bigEndian;
		final bytes = data.getBytes();
		data = new BytesOutput();
		data.bigEndian = order;
		data.writeBytes(bytes, 0, bytes.length);
		return bytes;
	}

	public function copy():ByteWriter {
		final result = new ByteWriter(buffer);
		final bytes = detach();
		result.data.bigEndian = data.bigEndian;
		result.data.writeBytes(bytes, 0, bytes.length);
		return result;
	}
}
