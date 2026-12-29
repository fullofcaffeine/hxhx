package hxhxmacrointerp;

import haxe.io.Bytes;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Request-owned capabilities. Results belong to the provider until the
	interpreter has charged for them and copied them into VM values. */
typedef MacroInterpFileReads = {
	final exists:String->Bool;
	final isDirectory:String->Bool;
	final fullPath:String->String;
	final readDirectory:String->Array<String>;
	final getContent:String->String;
	final getBytes:String->Bytes;
}

private enum FileReadOutcome {
	ReadFailed;
	ReadBool(value:Bool);
	ReadString(value:String);
	ReadNames(names:Array<String>);
	ReadBytes(bytes:Bytes);
}

/** Match the entire qualified owner and method at static lookup. No write
	or stream operation can be obtained, even as a first-class function. */
function lookup(owner:String, field:String):Value {
	final key = owner + "." + field;
	// Keep helper binding local so this cyclic module exposes only monomorphic signatures.
	// Only failures of the actual read become catchable macro exceptions; missing
	// capabilities and budget failures remain interpreter errors.
	function bind(read:(MacroInterpFileReads, String) -> FileReadOutcome):Value {
		return VNative(key, (vm, args) -> {
			final path = switch args {
				case [VString(p)]: p;
				default: throw new Unsupported('Expected one path for $key');
			}
			vm.spend(path.length);
			final host = vm.host ?? throw new Unsupported('$key requires a macro host');
			final files = host.fileReads();
			final outcome = try read(files, path) catch (_:haxe.Exception) ReadFailed;
			return switch outcome {
				case ReadFailed: throw ThrowSignal(VString('$key failed for "$path"'));
				case ReadBool(b): VBool(b);
				case ReadString(s): stringValue(vm, s);
				case ReadNames(names):
					vm.spend(names.length);
					arrayValue([for (name in names) stringValue(vm, name)]);
				case ReadBytes(bytes):
					vm.spend(bytes.length);
					bytesValue(bytes.sub(0, bytes.length));
			};
		});
	}
	return switch [owner.split("."), field] {
		case [["sys", "FileSystem"], "exists"]: bind((f, p) -> ReadBool(f.exists(p)));
		case [["sys", "FileSystem"], "isDirectory"]: bind((f, p) -> ReadBool(f.isDirectory(p)));
		case [["sys", "FileSystem"], "fullPath"]: bind((f, p) -> {
				final value = f.fullPath(p);
				return value == null ? ReadFailed : ReadString(value);
			});
		case [["sys", "FileSystem"], "readDirectory"]: bind((f, p) -> {
				final names = f.readDirectory(p);
				return names == null ? ReadFailed : ReadNames(names);
			});
		case [["sys", "io", "File"], "getContent"]: bind((f, p) -> {
				final value = f.getContent(p);
				return value == null ? ReadFailed : ReadString(value);
			});
		case [["sys", "io", "File"], "getBytes"]: bind((f, p) -> {
				final bytes = f.getBytes(p);
				return bytes == null ? ReadFailed : ReadBytes(bytes);
			});
		default: throw new Unsupported('Unregistered static $key');
	}
}

private function stringValue(vm:VM, s:String):Value {
	vm.spend(s.length);
	return VString(s);
}
