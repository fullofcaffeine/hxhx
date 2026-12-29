package hxhxmacrointerp;

import haxe.io.Bytes;
import haxe.crypto.Sha256;
import haxe.crypto.Base64;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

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
			b == null ? VNull : name == "getString" ? VString(wholeString(VBytes(b), vm)) : VBytes(b);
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
		case ["haxe.io.Bytes.fastGet", [VBytes(b), VInt(i)]]: i < 0 || i >= b.length ? VNull : VInt(b.get(i));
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

/** Validate before spending or calling a target API. The difference form
	also rejects a range whose end would overflow a signed integer. */
function range(length:Int, pos:Int, len:Int) {
	if (pos < 0 || len < 0 || pos > length - len)
		throw MacroInterpControl.ThrowSignal(MacroInterpTypeCodec.tag(haxe.io.Error.OutsideBounds, []));
}

/** Translate strict decoding errors at the VM boundary. */
function wholeString(value:Value, ?vm:VM):String {
	final b = switch value {
		case VBytes(bytes): bytes;
		default: throw new Unsupported("Expected Bytes");
	}
	vm?.spend(b.length);
	return try MacroInterpByteStreams.decode(b, 0, b.length, true) catch (message:String) throw MacroInterpControl.ThrowSignal(VString(message));
}

function method(vm:VM, receiver:Value, name:String, args:Array<Value>):Value {
	final b = switch receiver {
		case VBytes(bytes): bytes;
		default: throw new Unsupported("Expected Bytes");
	}
	return switch [name, args] {
		case ["getData", []]: VBytes(b);
		case ["get", [VInt(i)]]: i < 0 || i >= b.length ? VNull : VInt(b.get(i));
		case ["set", [VInt(i), VInt(v)]]:
			MacroInterpByteStreams.writeByte(b, i, v);
			VNull;
		case ["sub", [VInt(pos), VInt(len)]]:
			range(b.length, pos, len);
			vm.spend(len);
			VBytes(b.sub(pos, len));
		case ["blit", [VInt(pos), VBytes(source), VInt(start), VInt(len)]]:
			range(b.length, pos, len);
			range(source.length, start, len);
			vm.spend(len);
			b.blit(pos, source, start, len);
			VNull;
		case ["fill", [VInt(pos), VInt(len), VInt(v)]]:
			range(b.length, pos, len);
			vm.spend(len);
			b.fill(pos, len, v);
			VNull;
		case ["getInt32", [VInt(pos)]]:
			range(b.length, pos, 4);
			VInt(b.getInt32(pos));
		case ["setInt32", [VInt(pos), VInt(v)]]:
			range(b.length, pos, 4);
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
			range(b.length, pos, len);
			vm.spend(len);
			VString(MacroInterpByteStreams.decode(b, pos, len, false));
		case ["toString", []]: VString(wholeString(receiver, vm));
		case ["toHex", []]:
			vm.spend(b.length);
			VString(b.toHex());
		default: throw new Unsupported('Invalid Bytes.$name call');
	}
}
