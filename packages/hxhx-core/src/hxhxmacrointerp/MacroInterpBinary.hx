package hxhxmacrointerp;

import haxe.io.Bytes;
import haxe.crypto.Sha256;
import haxe.crypto.Base64;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Resources are owned by the requesting compilation. Never hand the
	macro a mutable view into its resource table. */
function resource(vm:VM, name:String, args:Array<Value>):Value {
	final host = vm.host ?? throw new Unsupported("Resource requires a macro host");
	return switch args {
		case [] if (name == "listNames"):
			final names = [
				for (k in host.getResources(vm).keys()) {
					vm.spend(1);
					k;
				}
			];
			MacroInterpSerializer.sortStrings(vm, names);
			arrayValue(names.map(s -> VString(s)));
		case [VString(key)] if (name == "getString" || name == "getBytes"):
			final b = host.getResource(key, vm);
			b == null ? VNull : name == "getString" ? VString(wholeString(bytesValue(b), vm)) : bytesValue(b);
		default: throw new Unsupported('Invalid Resource.$name');
	}
}

/** Sha256.encode deliberately hashes portable UTF-8 from Bytes.ofString.
	Eval 4.3.7's string overload hashes different bytes for non-ASCII input. */
function invoke(vm:VM, key:String, args:Array<Value>):Value {
	return switch args {
		case [VBytes(b, _)] | [VBytes(b, _), _] if (key == "haxe.crypto.Base64.encode" || key == "haxe.crypto.Base64.urlEncode"):
			vm.spend(b.length);
			final url = key == "haxe.crypto.Base64.urlEncode";
			final pad = padding(args[1], !url);
			VString(url ? Base64.urlEncode(b, pad) : Base64.encode(b, pad));
		case [VString(s)] | [VString(s), _] if (key == "haxe.crypto.Base64.decode" || key == "haxe.crypto.Base64.urlDecode"):
			vm.spend(s.length);
			final url = key == "haxe.crypto.Base64.urlDecode";
			final pad = padding(args[1], !url);
			try bytesValue(url ? Base64.urlDecode(s, pad) : Base64.decode(s, pad)) catch (message:String) {
				throw MacroInterpControl.ThrowSignal(VString(message));
			}
		case [VBytes(b, _), VInt(i)] if (key == "haxe.io.Bytes.fastGet"): i < 0 || i >= b.length ? VNull : VInt(b.get(i));
		case [VInt(n)] if (key == "haxe.io.Bytes.alloc" && (n >= 0)):
			vm.spend(n);
			bytesValue(Bytes.alloc(n));
		case [VString(s)] | [VString(s), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [], _)] if (key == "haxe.io.Bytes.ofString"):
			vm.spend(s.length);
			bytesValue(Bytes.ofString(s));
		case [VString(s)] if (key == "haxe.io.Bytes.ofHex"):
			vm.spend(s.length);
			try bytesValue(Bytes.ofHex(s)) catch (message:String) {
				throw MacroInterpControl.ThrowSignal(VString(message));
			}
		case [VString(s)] if (key == "haxe.crypto.Md5.encode"):
			vm.spend(s.length);
			VString(haxe.crypto.Md5.make(Bytes.ofString(s)).toHex());
		case [VBytes(b, _)] if (key == "haxe.crypto.Md5.make"):
			vm.spend(b.length);
			bytesValue(haxe.crypto.Md5.make(b));
		case [VString(s)] if (key == "haxe.crypto.Sha256.encode"):
			vm.spend(s.length);
			VString(Sha256.make(Bytes.ofString(s)).toHex());
		case [VBytes(b, _)] if (key == "haxe.crypto.Sha256.make"):
			vm.spend(b.length);
			bytesValue(Sha256.make(b));
		default: throw new Unsupported('Invalid $key call');
	}
}

private function padding(v:Null<Value>, fallback:Bool):Bool
	return v == null || v.match(VNull) ? fallback : MacroInterpOps.boolean(v);

/** Validate before spending or calling a target API. The difference form
	also rejects a range whose end would overflow a signed integer. */
function range(length:Int, pos:Int, len:Int) {
	if (pos < 0 || len < 0 || pos > length - len)
		throw MacroInterpControl.ThrowSignal(MacroInterpTypeCodec.tag(haxe.io.Error.OutsideBounds, []));
}

/** Translate strict decoding errors at the VM boundary. */
function wholeString(value:Value, ?vm:VM):String {
	final b = switch value {
		case VBytes(bytes, _): bytes;
		default: throw new Unsupported("Expected Bytes");
	}
	vm?.spend(b.length);
	return try MacroInterpByteStreams.decode(b, 0, b.length, true) catch (message:String) throw MacroInterpControl.ThrowSignal(VString(message));
}

function method(vm:VM, receiver:Value, name:String, args:Array<Value>):Value {
	final b = switch receiver {
		case VBytes(bytes, _): bytes;
		default: throw new Unsupported("Expected Bytes");
	}
	return switch args {
		case [] if (name == "getData"): bytesValue(b);
		case [VInt(i)] if (name == "get"): i < 0 || i >= b.length ? VNull : VInt(b.get(i));
		case [VInt(i), VInt(v)] if (name == "set"):
			MacroInterpByteStreams.writeByte(b, i, v);
			VNull;
		case [VInt(pos), VInt(len)] if (name == "sub"):
			range(b.length, pos, len);
			vm.spend(len);
			bytesValue(b.sub(pos, len));
		case [VInt(pos), VBytes(source, _), VInt(start), VInt(len)] if (name == "blit"):
			range(b.length, pos, len);
			range(source.length, start, len);
			vm.spend(len);
			b.blit(pos, source, start, len);
			VNull;
		case [VInt(pos), VInt(len), VInt(v)] if (name == "fill"):
			range(b.length, pos, len);
			vm.spend(len);
			b.fill(pos, len, v);
			VNull;
		case [VInt(pos)] if (name == "getInt32"):
			range(b.length, pos, 4);
			VInt(b.getInt32(pos));
		case [VInt(pos), VInt(v)] if (name == "setInt32"):
			range(b.length, pos, 4);
			b.setInt32(pos, v);
			VNull;
		case [VBytes(other, _)] if (name == "compare"):
			vm.spend(Std.int(Math.min(b.length, other.length)));
			final order = b.compare(other);
			VInt(order > 0 ? 1 : order < 0 ? -1 : 0);
		case [VInt(pos), VInt(len)] | [VInt(pos), VInt(len), VNull | VEnum("haxe.io.Encoding", "UTF8", _, [], _)] if (name == "getString"):
			range(b.length, pos, len);
			vm.spend(len);
			VString(MacroInterpByteStreams.decode(b, pos, len, false));
		case [] if (name == "toString"): VString(wholeString(receiver, vm));
		case [] if (name == "toHex"):
			vm.spend(b.length);
			VString(b.toHex());
		default: throw new Unsupported('Invalid Bytes.$name call');
	}
}
