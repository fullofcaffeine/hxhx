package hxhxmacrointerp;

import haxe.io.Bytes;
import haxe.crypto.Sha256;
import haxe.crypto.Base64;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

function copyResource(bytes:Null<Bytes>, vm:Null<VM>):Null<Bytes> {
	if (bytes == null)
		return null;
	vm?.spend(bytes.length);
	return bytes.sub(0, bytes.length);
}

/** Resources are owned by the requesting compilation. Never hand the
	macro a mutable view into its resource table. */
function resource(vm:VM, name:String, args:Array<Value>):Value {
	final host = vm.host ?? throw new Unsupported("Resource requires a macro host");
	return switch [name, args] {
		case ["listNames", []]:
			final names = [
				for (k in host.getResources(vm).keys()) {
					vm.spend(1);
					k;
				}
			];
			MacroInterpSerializer.sortStrings(vm, names);
			VArray(names.map(s -> VString(s)));
		case ["getString" | "getBytes", [VString(key)]]:
			final b = host.getResource(key, vm);
			b == null ? VNull : name == "getString" ? VString(wholeString(b, vm)) : VBytes(b);
		default: throw new Unsupported('Invalid Resource.$name');
	}
}

/** Sha256.encode deliberately hashes portable UTF-8 from Bytes.ofString.
	Eval 4.3.7's string overload hashes different bytes for non-ASCII input. */
function invoke(vm:VM, key:String, args:Array<Value>):Value {
	return switch [key, args] {
		case [
			"haxe.crypto.Base64.encode" | "haxe.crypto.Base64.urlEncode",
			[VBytes(b)] | [VBytes(b), _]
		]:
			vm.spend(b.length);
			final url = key == "haxe.crypto.Base64.urlEncode";
			final pad = padding(args[1], !url);
			VString(url ? Base64.urlEncode(b, pad) : Base64.encode(b, pad));
		case [
			"haxe.crypto.Base64.decode" | "haxe.crypto.Base64.urlDecode",
			[VString(s)] | [VString(s), _]
		]:
			vm.spend(s.length);
			final url = key == "haxe.crypto.Base64.urlDecode";
			final pad = padding(args[1], !url);
			try VBytes(url ? Base64.urlDecode(s, pad) : Base64.decode(s, pad)) catch (message:String) {
				throw MacroInterpControl.ThrowSignal(VString(message));
			}
		case ["haxe.io.Bytes.fastGet", [VBytes(b), VInt(i)]]: readByte(b, i);
		case ["haxe.io.Bytes.alloc", [VInt(n)]] if (n >= 0):
			vm.spend(n);
			VBytes(Bytes.alloc(n));
		case [
			"haxe.io.Bytes.ofString",
			[VString(s)] | [VString(s), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [])]
		]:
			vm.spend(s.length);
			VBytes(Bytes.ofString(s));
		case ["haxe.io.Bytes.ofHex", [VString(s)]]:
			vm.spend(s.length);
			try VBytes(Bytes.ofHex(s)) catch (message:String) {
				throw MacroInterpControl.ThrowSignal(VString(message));
			}
		case ["haxe.crypto.Md5.encode", [VString(s)]]:
			vm.spend(s.length);
			VString(haxe.crypto.Md5.make(Bytes.ofString(s)).toHex());
		case ["haxe.crypto.Md5.make", [VBytes(b)]]:
			vm.spend(b.length);
			VBytes(haxe.crypto.Md5.make(b));
		case ["haxe.crypto.Sha256.encode", [VString(s)]]:
			vm.spend(s.length);
			VString(Sha256.make(Bytes.ofString(s)).toHex());
		case ["haxe.crypto.Sha256.make", [VBytes(b)]]:
			vm.spend(b.length);
			VBytes(Sha256.make(b));
		default: throw new Unsupported('Invalid $key call');
	}
}

private function padding(v:Null<Value>, fallback:Bool):Bool
	return v == null || v == VNull ? fallback : MacroInterpOps.boolean(v);

function readByte(b:Bytes, i:Int):Value
	return i < 0 || i >= b.length ? VNull : VInt(b.get(i));

function writeByte(b:Bytes, i:Int, v:Int):Void {
	if (i >= 0 && i < b.length)
		b.set(i, v);
}

/** Validate before spending or calling a target API. The difference form
	also rejects a range whose end would overflow a signed integer. */
function range(b:Bytes, pos:Int, len:Int) {
	if (pos < 0 || len < 0 || pos > b.length - len)
		throw MacroInterpControl.ThrowSignal(MacroInterpTypeCodec.tag(haxe.io.Error.OutsideBounds, []));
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
			throw MacroInterpControl.ThrowSignal(VString("Invalid string"));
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

function wholeString(b:Bytes, ?vm:VM):String {
	if (vm != null)
		vm.spend(b.length);
	return decode(b, 0, b.length, true);
}

function method(vm:VM, b:Bytes, name:String, args:Array<Value>):Value {
	return switch [name, args] {
		case ["getData", []]: VBytes(b);
		case ["get", [VInt(i)]]: readByte(b, i);
		case ["set", [VInt(i), VInt(v)]]:
			writeByte(b, i, v);
			VNull;
		case ["sub", [VInt(pos), VInt(len)]]:
			range(b, pos, len);
			vm.spend(len);
			VBytes(b.sub(pos, len));
		case ["blit", [VInt(pos), VBytes(source), VInt(start), VInt(len)]]:
			range(b, pos, len);
			range(source, start, len);
			vm.spend(len);
			b.blit(pos, source, start, len);
			VNull;
		case ["fill", [VInt(pos), VInt(len), VInt(v)]]:
			range(b, pos, len);
			vm.spend(len);
			b.fill(pos, len, v);
			VNull;
		case ["getInt32", [VInt(pos)]]:
			range(b, pos, 4);
			VInt(b.getInt32(pos));
		case ["setInt32", [VInt(pos), VInt(v)]]:
			range(b, pos, 4);
			b.setInt32(pos, v);
			VNull;
		case ["compare", [VBytes(other)]]:
			vm.spend(Std.int(Math.min(b.length, other.length)));
			final order = b.compare(other);
			VInt(order > 0 ? 1 : order < 0 ? -1 : 0);
		case [
			"getString",
			[VInt(pos), VInt(len)] | [VInt(pos), VInt(len), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [])]
		]:
			range(b, pos, len);
			vm.spend(len);
			VString(decode(b, pos, len, false));
		case ["toString", []]: VString(wholeString(b, vm));
		case ["toHex", []]:
			vm.spend(b.length);
			VString(b.toHex());
		default: throw new Unsupported('Invalid Bytes.$name call');
	}
}
