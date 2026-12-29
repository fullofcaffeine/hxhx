package hxhxmacrointerp;

import haxe.io.Bytes;
import haxe.crypto.Crc32;
import haxe.crypto.Adler32;
import haxe.crypto.Sha1;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroTypedExprInterp as VM;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** The two incremental Haxe checksums have no public clone operation.
	Copy just their accumulator words so snapshots never replay prior input. */
@:access(haxe.crypto.Crc32)
@:access(haxe.crypto.Adler32)
class MacroInterpChecksums {
	public static function copyCrc(source:Crc32):Crc32 {
		final target = new Crc32();
		target.crc = source.crc;
		return target;
	}

	public static function copyAdler(source:Adler32):Adler32 {
		final target = new Adler32();
		target.a1 = source.a1;
		target.a2 = source.a2;
		return target;
	}

	public static function method(vm:VM, v:Value, name:String, args:Array<Value>):Value {
		return switch args {
			case [VInt(i)] if (name == "byte"): switch v {
					case VCrc32(c):
						c.byte(i);
						VNull;
					default: throw new Unsupported('Invalid checksum method $name');
				}
			case []: switch v {
					case VCrc32(c) if (name == "get"): VInt(c.get());
					case VAdler32(a) if (name == "get"): VInt(a.get());
					case VAdler32(a) if (name == "toString"): VString(a.toString());
					default: throw new Unsupported('Invalid checksum method $name');
				}
			case [VAdler32(b)] if (name == "equals"): switch v {
					case VAdler32(a): VBool(a.equals(b));
					default: throw new Unsupported('Invalid checksum method $name');
				}
			case [VBytes(bytes, _), VInt(pos), VInt(len)] if (name == "update"):
				MacroInterpBinary.range(bytes.length, pos, len);
				vm.spend(len);
				switch v {
					case VCrc32(c): c.update(bytes, pos, len);
					case VAdler32(a): a.update(bytes, pos, len);
					default: throw new Unsupported("Expected checksum");
				}
				VNull;
			default: throw new Unsupported('Invalid checksum method $name');
		}
	}

	public static function invoke(vm:VM, key:String, args:Array<Value>):Value {
		return switch args {
			case [VString(s)] if (key == "haxe.crypto.Sha1.encode"):
				vm.spend(s.length);
				VString(Sha1.make(Bytes.ofString(s)).toHex());
			case [input] if (key == "haxe.crypto.Adler32.read"):
				final bytes = Bytes.alloc(4);
				final read:Value = MacroInterpAccess.read(vm, Field(input, "readByte"));
				for (i in 0...4) {
					vm.spend(1);
					bytes.set(i, MacroInterpOps.integer(vm.call(read, [])));
				}
				VAdler32(Adler32.read(new haxe.io.BytesInput(bytes)));
			case [VBytes(b, _)]:
				vm.spend(b.length);
				switch key {
					case "haxe.crypto.Crc32.make": VInt(Crc32.make(b));
					case "haxe.crypto.Adler32.make": VInt(Adler32.make(b));
					case "haxe.crypto.Sha1.make": bytesValue(Sha1.make(b));
					default: throw new Unsupported('Unsupported $key');
				}
			default: throw new Unsupported('Invalid $key');
		}
	}
}
